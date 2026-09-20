//! `pack`：vocab.tsv + counts/ → .lx（META 第一节，词库五节，语言模型三节）+ report.md + NOTICE。
use std::path::{Path, PathBuf};
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::{Container, Kind, META_TAG, Meta, Source, Writer};
use lingxi_lm::LanguageModel;
use lingxi_pinyin::TABLE_HASH;

use crate::counts::read_unigram;
use crate::error::{Error, Result, write_bytes};
use crate::hash::{Fnv1a, hash_file};
use crate::lm_build::{LmParams, build_lm, slot_map};
use crate::report::{PackReport, render_notice, render_pack_report};
use crate::score::{ScoreParams, score};
use crate::vocab::read_vocab;

pub struct Options {
    pub vocab: PathBuf,
    pub counts_dir: PathBuf,
    pub out: PathBuf,
    pub name: String,
    pub license: String,
    pub attribution: String,
    pub sources: Vec<String>,
    pub report: Option<PathBuf>,
    pub notice: Option<PathBuf>,
    pub probes: Vec<String>,
    pub lambda: f32,
    pub kappa: f32,
    pub min_bigram: u32,
    pub max_successors: usize,
    pub max_entries: usize,
    pub ambiguous_min_count: u64,
}

impl Options {
    fn params(&self) -> Vec<(String, String)> {
        vec![
            ("lambda".into(), format!("{}", self.lambda)),
            ("kappa".into(), format!("{}", self.kappa)),
            ("min_bigram".into(), self.min_bigram.to_string()),
            ("max_successors".into(), self.max_successors.to_string()),
            ("max_entries".into(), self.max_entries.to_string()),
            (
                "ambiguous_min_count".into(),
                self.ambiguous_min_count.to_string(),
            ),
            ("quant_range_nats".into(), "[-20, 0]".into()),
            ("syllable_hash".into(), format!("{TABLE_HASH:#018x}")),
        ]
    }

    fn sources(&self) -> Result<Vec<Source>> {
        self.sources
            .iter()
            .map(|raw| {
                let mut parts = raw.splitn(3, '=');
                match (parts.next(), parts.next(), parts.next()) {
                    (Some(name), Some(version), Some(license)) => Ok(Source {
                        name: name.into(),
                        version: version.into(),
                        license: license.into(),
                    }),
                    _ => Err(Error::Invalid(format!(
                        "--source expects name=version=license, got `{raw}`"
                    ))),
                }
            })
            .collect()
    }
}

pub fn run(options: &Options) -> Result<()> {
    let unigram_path = options.counts_dir.join("unigram.tsv");
    let bigram_path = options.counts_dir.join("bigram.tsv");
    let params = options.params();
    let build_id = build_id(&options.vocab, &unigram_path, &bigram_path, &params)?;

    let vocab = read_vocab(&options.vocab)?;
    let counts = read_unigram(&unigram_path)?;
    let scored = score(
        vocab,
        &counts,
        &ScoreParams {
            kappa: options.kappa,
            ambiguous_min_count: options.ambiguous_min_count,
            max_entries: options.max_entries,
        },
    );
    let dict = Dictionary::from_scored(scored.entries)?;
    let unigram_logp: Vec<f32> = (0..dict.len() as u32)
        .filter_map(|id| dict.logp(id))
        .collect();
    let slots = slot_map(&dict, &scored.priors);
    let (tables, lm_stats) = build_lm(
        &bigram_path,
        &slots,
        &unigram_logp,
        &LmParams {
            lambda: options.lambda,
            min_bigram: options.min_bigram,
            max_successors: options.max_successors,
        },
    )?;

    let meta = Meta {
        name: options.name.clone(),
        license: options.license.clone(),
        attribution: options.attribution.clone(),
        entries: dict.len() as u64,
        build_id,
        params: params.clone(),
        sources: options.sources()?,
    };
    let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
    writer.add_text(META_TAG, &meta.to_toml());
    dict.write(&mut writer);
    tables.write(&mut writer);
    let bytes = writer.finish();
    writer.write_to(&options.out)?;

    let report = describe(
        &options.name,
        build_id,
        bytes,
        &scored.stats,
        lm_stats,
        params,
        &meta,
        &options.probes,
    )?;
    let md = render_pack_report(&report);
    if let Some(path) = &options.report {
        write_bytes(path, md.as_bytes())?;
    }
    if let Some(path) = &options.notice {
        write_bytes(path, render_notice(&meta).as_bytes())?;
    }
    println!(
        "wrote {} ({} bytes, {} entries, {} pairs) build id {build_id:#018x}",
        options.out.display(),
        report.file_size,
        dict.len(),
        lm_stats.kept_pairs
    );
    print!("{md}");
    Ok(())
}

/// 构建 id = vocab 字节 ‖ unigram 字节 ‖ bigram 字节 ‖ 参数字符串；同输入同参数同 id。
fn build_id(
    vocab: &Path,
    unigram: &Path,
    bigram: &Path,
    params: &[(String, String)],
) -> Result<u64> {
    let mut hasher = Fnv1a::new();
    hash_file(vocab, &mut hasher)?;
    hash_file(unigram, &mut hasher)?;
    hash_file(bigram, &mut hasher)?;
    for (k, v) in params {
        hasher.update(k.as_bytes());
        hasher.update(b"=");
        hasher.update(v.as_bytes());
        hasher.update(b"\n");
    }
    Ok(hasher.finish())
}

/// 把刚写出的字节重新打开，读回分节体积与探针后继，保证报告描述的是文件里的东西。
#[allow(clippy::too_many_arguments)]
fn describe(
    name: &str,
    build_id: u64,
    bytes: Vec<u8>,
    score: &crate::score::ScoreStats,
    lm: crate::lm_build::LmStats,
    params: Vec<(String, String)>,
    meta: &Meta,
    probes: &[String],
) -> Result<PackReport> {
    let file_size = bytes.len();
    let container = Arc::new(Container::from_vec(bytes)?);
    let sections = container
        .sections()
        .iter()
        .map(|s| {
            (
                String::from_utf8_lossy(&s.tag).into_owned(),
                s.len.get() as usize,
            )
        })
        .collect();
    let dict = Dictionary::from_container(Arc::clone(&container))?;
    let model = LanguageModel::from_container(container)?;
    let probes = probes
        .iter()
        .map(|word| probe(&dict, &model, word))
        .collect();
    Ok(PackReport {
        name: name.to_string(),
        build_id,
        file_size,
        sections,
        score: *score,
        lm,
        params,
        sources: meta.sources.clone(),
        probes,
    })
}

/// 一个探针词的前十条后继（跨它所有读音合并），按概率降序、去掉重复文本。
fn probe(dict: &Dictionary, model: &LanguageModel, word: &str) -> (String, Vec<(String, f32)>) {
    let ids: Vec<u32> = dict
        .entries()
        .filter(|e| e.text == word)
        .map(|e| e.id)
        .collect();
    let mut successors: Vec<(String, f32)> = ids
        .iter()
        .flat_map(|&id| model.successors(Some(id), 10))
        .filter_map(|(next, logp)| Some((dict.text(next)?.to_string(), logp)))
        .collect();
    successors.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    successors.dedup_by(|a, b| a.0 == b.0);
    successors.truncate(10);
    (word.to_string(), successors)
}
