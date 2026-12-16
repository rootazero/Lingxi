//! 学习层的评测接线（spec §11.2）：`--learner` 挂载已有目录（从不落盘）；`--learn` 三步学习回归
//! （冷评 → 教师强制教学并落盘 → 挂载只读再评）。
use std::path::{Path, PathBuf};

use engine::{Commit, Learner, Lexicon, joined_word};
use learning::{FileLearner, LearnerConfig, TableSizes};

use super::{Options, Setup, evaluate, finish, limited, report};
use crate::commands::CommandResult;

/// 挂载的学习目录。
pub(super) struct Mount {
    dir: PathBuf,
    learner: FileLearner,
    learning: bool,
}

pub(super) fn mount(dir: &Path, learning: bool, config: LearnerConfig) -> Mount {
    Mount {
        dir: dir.to_path_buf(),
        learner: FileLearner::open(dir, config),
        learning,
    }
}

impl Mount {
    /// 报告头部的一行：目录、学习开关、各表条目数与加载问题。
    pub fn note(&self) -> String {
        let report = self.learner.load_report();
        let blocked = if report.blocked_files.is_empty() {
            String::new()
        } else {
            let files = report
                .blocked_files
                .iter()
                .map(|b| format!("{}: {:?} ({})", b.file, b.reason, b.detail))
                .collect::<Vec<_>>()
                .join("; ");
            format!(
                "；学习保存受阻 [{files}]；本会话学习未保存，需重新加载，内存新增学习不自动合并"
            )
        };
        format!(
            "learner: `{}`（learning {}；{}；加载：跳过 {} 行、丢弃 {} 条、损坏文件 [{}]{blocked}）",
            self.dir.display(),
            if self.learning { "on" } else { "off" },
            sizes_text(self.learner.table_sizes()),
            report.skipped_lines,
            report.dropped_entries,
            report.corrupt_files.join(", ")
        )
    }

    pub fn into_learner(self) -> (Box<dyn Learner>, bool) {
        let learner: Box<dyn Learner> = Box::new(self.learner);
        (learner, self.learning)
    }
}

pub(super) fn sizes_text(sizes: TableSizes) -> String {
    format!(
        "用户词 {}、计数 {}、n-gram {}",
        sizes.user_words, sizes.counts, sizes.ngrams
    )
}

/// `--learn` 三步（spec §11.2，裁决 R8）。
pub(super) fn run(options: &Options, setup: &Setup, dir: &Path) -> CommandResult {
    prepare_dir(dir)?;
    let first = evaluate(options, setup, None)?;
    let taught = teach(options, setup, dir)?;
    let learner = FileLearner::open(dir, setup.learner_config);
    let sizes = sizes_text(learner.table_sizes());
    let boxed: Box<dyn Learner> = Box::new(learner);
    let second = evaluate(options, setup, Some((boxed, false)))?;
    let section = report::learn_section(&first.stats, &second.stats, taught.len(), &sizes);
    let mut notes = vec![
        format!(
            "learn: `{}`（第一遍冷评；第二遍挂载学习目录、学习关闭；本报告的指标是第二遍）",
            dir.display()
        ),
        format!(
            "learner-config: personal_k={} personal_mu_cap={}",
            setup.learner_config.personal_k, setup.learner_config.personal_mu_cap
        ),
        teaching_note(&taught),
    ];
    notes.extend(super::domain_note(options, setup));
    super::json_report::write(
        options,
        setup,
        &[("cold", &first), ("learned", &second)],
        Some(&taught),
        &notes,
    )?;
    finish(options, setup, &second, &notes, &section)?;
    println!(
        "{}",
        report::learn_summary(&first.stats, &second.stats, &sizes)
    );
    Ok(())
}

/// 学习回归要从空表教起：目录不存在就建，存在但非空（或不是目录）在评测开始前报错。否则会在旧表
/// 上继续学，第二遍分数被抬高且不告警。
fn prepare_dir(dir: &Path) -> CommandResult {
    match std::fs::read_dir(dir).map(|mut entries| entries.next().is_none()) {
        Ok(true) => Ok(()),
        Ok(false) => Err(format!(
            "--learn needs an empty or missing directory; `{}` is not empty",
            dir.display()
        )
        .into()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            std::fs::create_dir_all(dir)?;
            Ok(())
        }
        Err(err) => Err(format!("--learn `{}`: {err}", dir.display()).into()),
    }
}

/// 教学（教师强制）：每句参考文本按 base 词库最长匹配切段、全部当显式点选，`joined` 按引擎同一规则
/// 经 `Lexicon`（base + 正在长出来的用户词典）填，逐句喂 `on_commit`；最后落盘。返回教学句数。
/// 每句 `context = None`、句间不带前文：学习层把它当句首，每句都记 `<s> → 首段` 与
/// `<s> 首段 → 次段`（spec §11.2，2026-09-24 修订（分期 4，句首上下文））。
fn teach(
    options: &Options,
    setup: &Setup,
    dir: &Path,
) -> Result<Vec<TeachingRecord>, Box<dyn std::error::Error>> {
    let base = super::super::base::open_with_extensions(
        &options.dict,
        options.domain.as_deref(),
        &options.extensions,
    )?;
    let teacher = super::teaching::Teacher::new(&base.dict, base.domain.as_ref());
    let mut learner = FileLearner::open(dir, setup.learner_config);
    let mut taught = Vec::new();
    let max_keys = setup.config.max_keys;
    for case in limited(setup, options.limit).filter(|c| c.keys.len() <= max_keys) {
        let outcome = teacher.resolve(
            &case.sentence,
            &case.keys,
            case.canonical.as_ref(),
            setup.config.scheme.clone(),
        );
        let segments = outcome.segments;
        let joined = joined_word(
            &segments,
            &Lexicon::with_domain(&base.dict, base.domain.as_ref(), learner.user_words()),
        );
        learner.on_commit(&Commit {
            segments,
            context: None,
            confirmed: None,
            joined,
        });
        taught.push(TeachingRecord {
            data_row: case.data_row,
            category: outcome.category,
            segments: outcome.details,
        });
    }
    learner.persist()?;
    Ok(taught)
}

#[derive(serde::Serialize)]
pub(super) struct TeachingRecord {
    pub data_row: usize,
    pub category: super::teaching::TeachingCategory,
    pub segments: Vec<super::teaching::SegmentTeaching>,
}

fn teaching_note(records: &[TeachingRecord]) -> String {
    use super::teaching::TeachingCategory::*;
    let count = |category| records.iter().filter(|r| r.category == category).count();
    format!(
        "teaching: aligned {} raw {} unmatched {} ambiguous {}",
        count(Aligned),
        count(Raw),
        count(Unmatched),
        count(Ambiguous)
    )
}
