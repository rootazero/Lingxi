//! `import-rime`：若干 Rime 词典（含 import_tables）→ vocab.tsv。
//! 同 (文本, 读音) 首次出现的权重生效；无注音的行在 Task 8 接推音，本任务先丢弃计数。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use crate::error::{Result, write_bytes};
use crate::reading::syllable_ids;
use crate::report::{FileStats, render_import_report};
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

pub struct Options {
    pub dicts: Vec<DictSpec>,
    pub out: PathBuf,
    pub report: Option<PathBuf>,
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
    pub fn import_dict(&mut self, dict: &RimeDict) {
        let mut stats = FileStats::default();
        for row in &dict.rows {
            stats.rows += 1;
            self.import_row(dict, row, &mut stats);
        }
        self.files.push((dict.header.name.clone(), stats));
    }

    fn import_row(&mut self, dict: &RimeDict, row: &RimeRow, stats: &mut FileStats) {
        let Some(code) = &row.code else {
            stats.no_code += 1;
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

    /// Task 8 的推音表用它判断某文本是否已有注音条目，本任务先不调用。
    #[allow(dead_code)]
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
    for spec in &options.dicts {
        for dict in load_with_imports(&spec.path, spec.section.as_deref())? {
            importer.import_dict(&dict);
        }
    }
    finish(importer, &options.out, options.report.as_deref())
}

pub fn finish(mut importer: Importer, out: &Path, report: Option<&Path>) -> Result<()> {
    assign_priors(&mut importer.entries);
    write_vocab(out, &importer.entries)?;
    let md = render_import_report(&importer.files, &importer.samples);
    if let Some(report) = report {
        write_bytes(report, md.as_bytes())?;
    }
    println!(
        "wrote {} entries to {}",
        importer.entries.len(),
        out.display()
    );
    print!("{md}");
    Ok(())
}
