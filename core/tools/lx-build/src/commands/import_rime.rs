//! `import-rime`：若干 Rime 词典（含 import_tables）→ vocab.tsv。
//! 同 (文本, 读音) 首次出现的权重生效；无注音的行按字表/短语表推音，都没有的丢弃计数。
use std::collections::HashSet;
use std::convert::Infallible;
use std::path::{Path, PathBuf};
use std::str::FromStr;

use clap::Args;
use lingxi_dict::FLAG_AMBIGUOUS;
use lingxi_format::SENTENCE_START;

use crate::error::{Result, write_bytes};
use crate::infer::{CharTable, PhraseTable, infer};
use crate::primary::{Primaries, TieStats, break_ties};
use crate::reading::syllable_ids;
use crate::report::{FileStats, render_dropped_samples, render_import_report};
use crate::rime::{RimeDict, RimeRow, load_with_imports};
use crate::vocab::{DropReason, VocabEntry, assign_priors, check_entry, write_vocab};

pub const DEFAULT_WEIGHT: u32 = 100;
const MAX_SAMPLES: usize = 40;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DictSpec {
    pub path: PathBuf,
    pub section: Option<String>,
}

impl DictSpec {
    /// `path[:段名]`；段名里不能有 `/`，所以最后一个冒号后面若含 `/` 就当作纯路径。
    pub fn parse(arg: &str) -> DictSpec {
        if let Some((path, section)) = arg.rsplit_once(':')
            && !section.contains('/')
            && !section.is_empty()
        {
            return DictSpec {
                path: PathBuf::from(path),
                section: Some(section.to_string()),
            };
        }
        DictSpec {
            path: PathBuf::from(arg),
            section: None,
        }
    }
}

/// `DictSpec::parse` 从不失败，所以 clap 用它做 `--dict` 的值解析时错误类型是 `Infallible`。
impl FromStr for DictSpec {
    type Err = Infallible;

    fn from_str(arg: &str) -> std::result::Result<Self, Self::Err> {
        Ok(DictSpec::parse(arg))
    }
}

#[derive(Args)]
pub struct Options {
    /// `--dict 路径[:段名]` 可重复，先到先得
    #[arg(long = "dict", required = true)]
    pub dicts: Vec<DictSpec>,
    #[arg(long)]
    pub out: PathBuf,
    #[arg(long)]
    pub report: Option<PathBuf>,
    /// 建字表用的 Rime 字表（单字词条），给无注音词推音
    #[arg(long)]
    pub char_table: Option<PathBuf>,
    /// 补字表用的 pinyin-data 格式文件，只补字表里没有的字
    #[arg(long)]
    pub char_fallback: Option<PathBuf>,
    /// phrase-pinyin-data 格式的短语表，推音时优先于按字笛卡尔积
    #[arg(long)]
    pub phrases: Option<PathBuf>,
    /// 掉行样例（原文可能含 rime-ice 的词条/注释）落盘到这个路径；不给就不落盘，
    /// `--report` 的输出里也永远不出现样例
    #[arg(long)]
    pub samples: Option<PathBuf>,
    /// kMandarin_8105 格式的主读音表：并列最高先验的读音按每字主读音匹配位数打破平局
    #[arg(long)]
    pub primary: Option<PathBuf>,
    /// 平局修正时唯一胜出的读音拿到的份额，其余并列读音均分剩下的
    #[arg(long, default_value_t = crate::primary::DEFAULT_SHARE)]
    pub primary_share: f32,
}

/// 无注音词推音用到的两张表；`run` 装好后按引用传给每个导入步骤。
#[derive(Default)]
pub struct Tables {
    pub chars: Option<CharTable>,
    pub phrases: Option<PhraseTable>,
    pub primaries: Option<Primaries>,
}

#[derive(Default)]
pub struct Importer {
    pub entries: Vec<VocabEntry>,
    seen: HashSet<(String, Vec<u16>)>,
    texts: HashSet<String>,
    pub files: Vec<(String, FileStats)>,
    pub samples: Vec<String>,
}

impl Importer {
    pub fn import_dict(&mut self, dict: &RimeDict, tables: &Tables) {
        let mut stats = FileStats::default();
        for row in &dict.rows {
            stats.rows += 1;
            self.import_row(dict, row, tables, &mut stats);
        }
        self.files.push((dict.header.name.clone(), stats));
    }

    fn import_row(
        &mut self,
        dict: &RimeDict,
        row: &RimeRow,
        tables: &Tables,
        stats: &mut FileStats,
    ) {
        if row.text == SENTENCE_START {
            stats.reserved_text += 1;
            return;
        }
        let Some(code) = &row.code else {
            self.import_without_code(dict, row, tables, stats);
            return;
        };
        let syllables = match syllable_ids(code) {
            Ok(ids) => ids,
            Err(bad) => {
                stats.unmappable += 1;
                self.sample(dict, row, &format!("unmappable syllable `{bad}`"));
                return;
            }
        };
        self.push(
            row.text.clone(),
            syllables,
            row.weight.unwrap_or(DEFAULT_WEIGHT),
            1.0,
            0,
            dict,
            row,
            stats,
        );
    }

    /// 没有注音的行：字表都没有就丢弃计数；否则短语表优先、其次按字笛卡尔积推音。
    fn import_without_code(
        &mut self,
        dict: &RimeDict,
        row: &RimeRow,
        tables: &Tables,
        stats: &mut FileStats,
    ) {
        let Some(chars) = &tables.chars else {
            stats.no_code += 1;
            return;
        };
        if self.has_text(&row.text) {
            stats.duplicates += 1;
            return;
        }
        let Some(inferred) = infer(&row.text, chars, tables.phrases.as_ref()) else {
            stats.unknown_char += 1;
            self.sample(dict, row, "unknown char");
            return;
        };
        let weight = row.weight.unwrap_or(DEFAULT_WEIGHT);
        let ambiguous = inferred.flags & FLAG_AMBIGUOUS != 0;
        let mut kept_any = false;
        for (syllables, prior) in inferred.readings {
            kept_any |= self.push(
                row.text.clone(),
                syllables,
                weight,
                prior,
                inferred.flags,
                dict,
                row,
                stats,
            );
        }
        if kept_any {
            stats.inferred += 1;
            stats.ambiguous += usize::from(ambiguous);
        }
    }

    /// 长度检查、同键去重后收入；返回是否收下。
    #[allow(clippy::too_many_arguments)]
    pub fn push(
        &mut self,
        text: String,
        syllables: Vec<u16>,
        weight: u32,
        prior: f32,
        flags: u8,
        dict: &RimeDict,
        row: &RimeRow,
        stats: &mut FileStats,
    ) -> bool {
        match check_entry(&text, &syllables) {
            Some(DropReason::TooLong) => {
                stats.too_long += 1;
                self.sample(dict, row, "too long");
                return false;
            }
            Some(DropReason::ReservedText) => {
                stats.reserved_text += 1;
                return false;
            }
            Some(DropReason::Empty) => return false,
            None => {}
        }
        if !self.seen.insert((text.clone(), syllables.clone())) {
            stats.duplicates += 1;
            return false;
        }
        stats.kept += 1;
        self.texts.insert(text.clone());
        self.entries.push(VocabEntry {
            text,
            syllables,
            weight,
            prior,
            flags,
        });
        true
    }

    /// 推音前用它判断某文本是否已有注音条目，避免给已注音的词再补一份推音条目。
    pub fn has_text(&self, text: &str) -> bool {
        self.texts.contains(text)
    }

    fn sample(&mut self, dict: &RimeDict, row: &RimeRow, why: &str) {
        if self.samples.len() < MAX_SAMPLES {
            self.samples.push(format!(
                "{}:{} `{}`: {why}",
                dict.path.display(),
                row.line,
                row.text
            ));
        }
    }
}

pub fn run(options: &Options) -> Result<()> {
    let mut importer = Importer::default();
    let tables = load_tables(options)?;
    for spec in &options.dicts {
        for dict in load_with_imports(&spec.path, spec.section.as_deref())? {
            importer.import_dict(&dict, &tables);
        }
    }
    finish(
        importer,
        &tables,
        options.primary_share,
        &options.out,
        options.report.as_deref(),
        options.samples.as_deref(),
    )
}

/// `--char-table`（可选叠加 `--char-fallback`）、`--phrases`、`--primary` 都不给时，
/// 三张表都留空，无注音行照旧全部丢弃计数，先验也不做平局修正。
fn load_tables(options: &Options) -> Result<Tables> {
    let mut tables = Tables::default();
    if let Some(path) = &options.char_table {
        let dicts = load_with_imports(path, None)?;
        let mut table = CharTable::default();
        for dict in &dicts {
            table = table.merge(CharTable::from_rime(dict));
        }
        if let Some(fallback) = &options.char_fallback {
            let added = table.add_fallback(fallback)?;
            println!("char table: {} chars ({added} from fallback)", table.len());
        }
        tables.chars = Some(table);
    }
    if let Some(path) = &options.phrases {
        let table = PhraseTable::load(path)?;
        println!("phrase table: {} phrases", table.len());
        tables.phrases = Some(table);
    }
    if let Some(path) = &options.primary {
        let (primaries, unmappable) = Primaries::load(path)?;
        println!(
            "primary table: {} chars ({unmappable} unmappable)",
            primaries.len()
        );
        tables.primaries = Some(primaries);
    }
    Ok(tables)
}

pub fn finish(
    mut importer: Importer,
    tables: &Tables,
    primary_share: f32,
    out: &Path,
    report: Option<&Path>,
    samples: Option<&Path>,
) -> Result<()> {
    assign_priors(&mut importer.entries);
    let ties: Option<TieStats> = tables
        .primaries
        .as_ref()
        .map(|primaries| break_ties(&mut importer.entries, primaries, primary_share));
    write_vocab(out, &importer.entries)?;
    let md = render_import_report(&importer.files, ties.as_ref());
    if let Some(report) = report {
        write_bytes(report, md.as_bytes())?;
    }
    if let Some(samples_path) = samples {
        let kept = ties.as_ref().map_or(&[][..], |t| t.kept_samples.as_slice());
        write_bytes(
            samples_path,
            render_dropped_samples(&importer.samples, kept).as_bytes(),
        )?;
    }
    println!(
        "wrote {} entries to {}",
        importer.entries.len(),
        out.display()
    );
    print!("{md}");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rime::RimeHeader;

    #[test]
    fn push_reserved_text_counts_once() {
        let row = RimeRow {
            line: 4,
            text: "<s>".into(),
            code: Some("hao".into()),
            weight: Some(100),
        };
        let dict = RimeDict {
            path: "original.dict.yaml".into(),
            header: RimeHeader::default(),
            rows: vec![row.clone()],
        };
        let mut importer = Importer::default();
        let mut stats = FileStats::default();
        assert!(!importer.push(
            row.text.clone(),
            syllable_ids("hao").unwrap(),
            100,
            1.0,
            0,
            &dict,
            &row,
            &mut stats
        ));
        assert_eq!(
            stats,
            FileStats {
                reserved_text: 1,
                ..FileStats::default()
            }
        );
        assert!(importer.entries.is_empty());
        assert!(!importer.has_text("<s>"));
    }
}
