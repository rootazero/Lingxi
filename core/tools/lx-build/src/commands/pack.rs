//! `pack`：vocab.tsv + counts/ → .lx（META 第一节，词库五节，语言模型三节）+ report.md + NOTICE。
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use clap::Args;
use dict::Dictionary;
use foldhash::HashMap;
use format::{Container, Kind, META_TAG, Meta, Source, Writer};
use lm::{LanguageModel, LmTables};
use pinyin::TABLE_HASH;

use crate::counts::read_unigram;
use crate::error::{Error, Result, write_bytes};
use crate::hash::{Fnv1a, hash_file};
use crate::lm_build::{LmParams, LmStats, build_lm, slot_map};
use crate::report::{PackReport, render_notice, render_pack_report};
use crate::score::{ScoreParams, ScoreStats, Scored, score};
use crate::vocab::read_vocab;

mod retained_vocab;

#[derive(Args)]
pub struct Options {
    #[arg(long)]
    pub vocab: PathBuf,
    // `value_name` 保住 `--help` 里原来的 `<COUNTS>` 占位符——不加的话 clap 会从字段名
    // `counts_dir` 派生出 `<COUNTS_DIR>`，跟改动前的 `--help` 输出不一致。
    #[arg(long = "counts", value_name = "COUNTS")]
    pub counts_dir: PathBuf,
    #[arg(long)]
    pub out: PathBuf,
    #[arg(long)]
    pub name: String,
    /// META 里的中文显示名（如「基础词库」「类别词库」「大而全词库」）。
    #[arg(long)]
    pub display_name: Option<String>,
    /// META 里的一行中文描述。
    #[arg(long)]
    pub description: Option<String>,
    #[arg(long)]
    pub license: String,
    #[arg(long, default_value = "")]
    pub attribution: String,
    /// name=version=license，可重复
    #[arg(long = "source")]
    pub sources: Vec<String>,
    #[arg(long)]
    pub report: Option<PathBuf>,
    #[arg(long)]
    pub notice: Option<PathBuf>,
    /// 从本次筛选结果导出五列冻结词表，不影响 .lx 输出。
    #[arg(long)]
    pub retained_vocab_out: Option<PathBuf>,
    /// 报告里打印这些词的后继
    #[arg(long = "probe")]
    pub probes: Vec<String>,
    #[arg(long, default_value_t = 0.8)]
    pub lambda: f32,
    #[arg(long, default_value_t = 100.0)]
    pub kappa: f32,
    #[arg(long, default_value_t = 3)]
    pub min_bigram: u32,
    #[arg(long, default_value_t = 512)]
    pub max_successors: usize,
    /// 最大词条数；0 = 不裁剪（不设上限，≤2 字词 / 基础层词 / 类别词都不裁）
    #[arg(long, default_value_t = 600_000)]
    pub max_entries: usize,
    #[arg(long, default_value_t = 150)]
    pub ambiguous_min_count: u64,
    /// 类别词（`FLAG_CATEGORY`）的原始语料单字计数门槛，低于它就从词库丢掉；0 = 关闭。
    #[arg(long, default_value_t = 0)]
    pub min_category_count: u64,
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
            (
                "min_category_count".into(),
                self.min_category_count.to_string(),
            ),
            ("quant_range_nats".into(), "[-20, 0]".into()),
            ("syllable_hash".into(), format!("{TABLE_HASH:#018x}")),
        ]
    }

    /// `--source name=version=license` → `Source`；格式错就立刻报错，不等着白读
    /// vocab/counts。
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
    // 先校验 --source，格式不对立刻失败，不去碰 vocab/counts 文件。
    let sources = options.sources()?;
    let unigram_path = options.counts_dir.join("unigram.tsv");
    let bigram_path = options.counts_dir.join("bigram.tsv");
    let params = options.params();
    let build_id = build_id(&options.vocab, &unigram_path, &bigram_path, &params)?;

    let scored = score_vocab(options, &unigram_path)?;
    if let Some(path) = &options.retained_vocab_out {
        let mut other_paths = vec![
            options.vocab.as_path(),
            options.out.as_path(),
            unigram_path.as_path(),
            bigram_path.as_path(),
        ];
        other_paths.extend(options.report.as_deref());
        other_paths.extend(options.notice.as_deref());
        retained_vocab::reject_alias(path, &other_paths)?;
        retained_vocab::write(&options.vocab, path, &scored)?;
    }
    let dict = Dictionary::from_scored(scored.entries)?;
    let (tables, lm_stats) = build_language_model(options, &dict, &scored.priors, &bigram_path)?;

    let meta = build_meta(
        options,
        dict.len() as u64,
        build_id,
        params.clone(),
        sources,
    );
    let bytes = write_lx(&dict, &tables, &meta, build_id, &options.out)?;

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
    let md = write_report_files(options, &report, &meta)?;
    print_summary(
        options,
        &report,
        dict.len(),
        lm_stats.kept_pairs,
        build_id,
        &md,
    );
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

/// 读 vocab.tsv 与 unigram.tsv、打分，得到词条、先验与统计。
fn score_vocab(options: &Options, unigram_path: &Path) -> Result<Scored> {
    let vocab = read_vocab(&options.vocab)?;
    let counts = read_unigram(unigram_path)?;
    Ok(score(
        vocab,
        &counts,
        &ScoreParams {
            kappa: options.kappa,
            ambiguous_min_count: options.ambiguous_min_count,
            max_entries: options.max_entries,
            min_category_count: options.min_category_count,
        },
    ))
}

/// 一元对数概率 → 槽映射 → 读 bigram.tsv 构建语言模型表。
fn build_language_model(
    options: &Options,
    dict: &Dictionary,
    priors: &HashMap<(String, Vec<u16>), f32>,
    bigram_path: &Path,
) -> Result<(LmTables, LmStats)> {
    // `filter_map` 会在某个 id 缺 logp 时悄悄跳过它，让后面所有 id 的下标错位一格；
    // 收进 `Option<Vec<_>>` 能让这种情况在这里就报错，而不是在后面查表时读到错的词。
    let unigram_logp: Vec<f32> = (0..dict.len() as u32)
        .map(|id| dict.logp(id))
        .collect::<Option<Vec<f32>>>()
        .ok_or_else(|| Error::Invalid("dictionary slot without logp".to_string()))?;
    let slots = slot_map(dict, priors);
    build_lm(
        bigram_path,
        &slots,
        &unigram_logp,
        &LmParams {
            lambda: options.lambda,
            min_bigram: options.min_bigram,
            max_successors: options.max_successors,
        },
    )
}

fn build_meta(
    options: &Options,
    entries: u64,
    build_id: u64,
    params: Vec<(String, String)>,
    sources: Vec<Source>,
) -> Meta {
    Meta {
        name: options.name.clone(),
        display_name: options.display_name.clone(),
        description: options.description.clone(),
        license: options.license.clone(),
        attribution: options.attribution.clone(),
        entries,
        build_id,
        params,
        sources,
    }
}

/// META 第一节，词库五节，语言模型三节；写盘后把序列化好的字节交回去，供报告读回用。
fn write_lx(
    dict: &Dictionary,
    tables: &LmTables,
    meta: &Meta,
    build_id: u64,
    out: &Path,
) -> Result<Vec<u8>> {
    let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
    writer.add_text(META_TAG, &meta.to_toml());
    dict.write(&mut writer);
    tables.write(&mut writer);
    let bytes = writer.finish();
    writer.write_to(out)?;
    Ok(bytes)
}

/// 按 `--report`/`--notice` 写文件；返回渲染好的报告文本供调用方打印到 stdout。
fn write_report_files(options: &Options, report: &PackReport, meta: &Meta) -> Result<String> {
    let md = render_pack_report(report);
    if let Some(path) = &options.report {
        write_bytes(path, md.as_bytes())?;
    }
    if let Some(path) = &options.notice {
        write_bytes(path, render_notice(meta).as_bytes())?;
    }
    Ok(md)
}

fn print_summary(
    options: &Options,
    report: &PackReport,
    entries: usize,
    pairs: u64,
    build_id: u64,
    md: &str,
) {
    println!(
        "wrote {} ({} bytes, {} entries, {} pairs) build id {build_id:#018x}",
        options.out.display(),
        report.file_size,
        entries,
        pairs
    );
    print!("{md}");
}

/// 把刚写出的字节重新打开，读回分节体积与探针后继，保证报告描述的是文件里的东西。
#[allow(clippy::too_many_arguments)]
fn describe(
    name: &str,
    build_id: u64,
    bytes: Vec<u8>,
    score: &ScoreStats,
    lm: LmStats,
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

/// 一个探针词的前十条后继（跨它所有读音合并），按概率降序；同一后继文本只留概率最高的一条
/// （`sort_by` 只保证顺序，去重必须按文本查重复，不能只看相邻项——不同读音的后继可能不相邻）。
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
    let mut seen: HashSet<String> = HashSet::new();
    successors.retain(|(text, _)| seen.insert(text.clone()));
    successors.truncate(10);
    (word.to_string(), successors)
}

#[cfg(test)]
mod tests {
    use super::*;
    use dict::ScoredEntry;

    fn ids(pinyin: &str) -> Vec<u16> {
        crate::reading::syllable_ids(pinyin).unwrap()
    }

    /// 「你」的两个读音都指向「好」，但概率不同：去重必须留概率更高的一条，而不是随便哪条。
    #[test]
    fn probe_keeps_the_higher_logp_when_two_readings_share_a_successor_text() {
        let dict = Dictionary::from_scored(vec![
            ScoredEntry {
                syllables: ids("ni"),
                text: "你".into(),
                logp: 0.5_f32.ln(),
                flags: 0,
            },
            ScoredEntry {
                syllables: ids("hao"),
                text: "你".into(),
                logp: 0.3_f32.ln(),
                flags: 0,
            },
            ScoredEntry {
                syllables: ids("le"),
                text: "好".into(),
                logp: 0.2_f32.ln(),
                flags: 0,
            },
        ])
        .unwrap();
        let ni_a = dict
            .entries()
            .find(|e| e.text == "你" && e.key[0].get() == ids("ni")[0])
            .unwrap()
            .id;
        let ni_b = dict
            .entries()
            .find(|e| e.text == "你" && e.key[0].get() == ids("hao")[0])
            .unwrap()
            .id;
        let hao = dict.entries().find(|e| e.text == "好").unwrap().id;
        let mut rows = vec![Vec::new(); dict.len()];
        rows[ni_a as usize] = vec![(hao, -0.2_f32)]; // 更高的概率（logp 更大）
        rows[ni_b as usize] = vec![(hao, -1.5_f32)]; // 更低的概率
        let tables = LmTables::from_rows(rows, Vec::new()).unwrap();
        let model = LanguageModel::from_tables(tables);

        let (word, successors) = probe(&dict, &model, "你");
        assert_eq!(word, "你");
        assert_eq!(successors.len(), 1);
        assert_eq!(successors[0].0, "好");
        // logp 经过 LmTables 的量化编码再解码，不是逐位相等，用容差比较。
        assert!(
            (successors[0].1 - (-0.2_f32)).abs() < 0.005,
            "{successors:?}"
        );
    }

    #[test]
    fn probe_returns_empty_for_a_word_with_no_readings() {
        let dict = Dictionary::from_scored(vec![ScoredEntry {
            syllables: ids("hao"),
            text: "好".into(),
            logp: 0.0,
            flags: 0,
        }])
        .unwrap();
        let tables = LmTables::from_rows(vec![Vec::new()], Vec::new()).unwrap();
        let model = LanguageModel::from_tables(tables);
        let (word, successors) = probe(&dict, &model, "你");
        assert_eq!(word, "你");
        assert!(successors.is_empty());
    }
}
