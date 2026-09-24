//! `FileLearner`（spec §8.3）：`Learner` 的实现。文件 I/O 只在 `open`（加载入口，永不失败）与
//! `persist`（唯一落盘入口）。不读时钟、不起线程；何时落盘由宿主看 `persist_hint` 决定。
use std::path::{Path, PathBuf};

use lingxi_engine::{Commit, Dictionary, LearnError, Learner};

use crate::config::LearnerConfig;
use crate::tables::{TableSizes, Tables};
use crate::tsv::read::{LoadReport, load};
use crate::tsv::write::{render, write_all};

pub struct FileLearner {
    dir: PathBuf,
    config: LearnerConfig,
    tables: Tables,
    report: LoadReport,
    /// 自上次 `persist` 调用起的上屏数。
    since_persist: u32,
}

impl FileLearner {
    /// 加载入口：读 `dir` 下三个 TSV（不存在即空表）；坏行、坏文件、超容量都只记进 `load_report`。
    /// `persist_every_commits` 夹到 ≥ 1：为 0 时打开即提示落盘、每次上屏都提示，没有意义。
    pub fn open(dir: &Path, config: LearnerConfig) -> FileLearner {
        let config = LearnerConfig {
            persist_every_commits: config.persist_every_commits.max(1),
            ..config
        };
        let (rows, mut report) = load(dir);
        let (tables, dropped) = Tables::from_rows(rows, &config);
        report.dropped_entries = report.dropped_entries.saturating_add(dropped);
        FileLearner {
            dir: dir.to_path_buf(),
            config,
            tables,
            report,
            since_persist: 0,
        }
    }

    /// 加载问题。`dropped_entries` = 加载时超容量丢弃的条数 + 每次**成功**落盘时写前校验丢弃的条数；
    /// 写前被丢的条目仍留在内存表里，所以同一条在之后每次成功落盘都会再计一次（它确实又一次没写进
    /// 文件）。失败的落盘不累加：那次什么都没写成。
    pub fn load_report(&self) -> &LoadReport {
        &self.report
    }

    pub fn table_sizes(&self) -> TableSizes {
        self.tables.sizes()
    }

    /// 逻辑 tick（每次 `on_commit` 加一，随数据落盘）。
    pub fn tick(&self) -> u32 {
        self.tables.tick()
    }
}

impl Learner for FileLearner {
    fn user_words(&self) -> Option<&Dictionary> {
        self.tables.user_words()
    }

    fn user_words_epoch(&self) -> u32 {
        self.tables.epoch()
    }

    fn weight(&self, text: &str) -> f32 {
        self.tables.weight(text, &self.config)
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        self.tables.personal_log_prob(context, word, &self.config)
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.tables.apply(commit, &self.config);
        self.since_persist = self.since_persist.saturating_add(1);
    }

    fn persist_hint(&self) -> bool {
        self.since_persist >= self.config.persist_every_commits
    }

    /// 标记待重建（不重建）→ 渲染并原子写三个文件 → 写成功才累加写前丢弃数、压缩驻留表。失败只返回
    /// 错误，内存表照旧；上屏计数不论成败清零（spec §8.3）。
    fn persist(&mut self) -> Result<(), LearnError> {
        self.since_persist = 0;
        self.tables.mark_pending_rebuild(&self.config);
        let rendered = render(&self.tables.to_rows());
        write_all(&self.dir, &rendered)?;
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(rendered.dropped);
        self.tables.compact_if_bloated();
        Ok(())
    }

    fn rebuild_if_pending(&mut self) {
        self.tables.rebuild_if_pending(&self.config);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tsv::{CountRow, Rows};
    use lingxi_engine::{CommittedSegment, JoinedWord, SegmentSource, syllable_id};

    fn haode() -> Commit {
        let seg = |text: &str| CommittedSegment {
            text: text.into(),
            syllables: vec![syllable_id(if text == "豪" { "hao" } else { "de" }).unwrap()],
            source: SegmentSource::Static(0),
            selected: true,
        };
        Commit {
            segments: vec![seg("豪"), seg("的")],
            context: Some("我".into()),
            joined: Some(JoinedWord {
                text: "豪的".into(),
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                exists: false,
            }),
        }
    }

    #[test]
    fn a_missing_directory_starts_empty() {
        let root = tempfile::tempdir().unwrap();
        let learner = FileLearner::open(&root.path().join("none"), LearnerConfig::default());
        assert_eq!(learner.table_sizes(), TableSizes::default());
        assert_eq!(learner.load_report(), &LoadReport::default());
        assert!(learner.user_words().is_none());
        assert_eq!((learner.user_words_epoch(), learner.tick()), (0, 0));
        assert!(!learner.persist_hint());
    }

    #[test]
    fn persist_then_reopen_round_trips() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("learn");
        let config = LearnerConfig::default();
        let mut learner = FileLearner::open(&dir, config);
        learner.on_commit(&haode());
        learner.on_commit(&haode());
        learner.persist().unwrap();
        let reopened = FileLearner::open(&dir, config);
        assert_eq!(reopened.table_sizes(), learner.table_sizes());
        assert_eq!(reopened.tick(), 2);
        assert_eq!(reopened.load_report(), &LoadReport::default());
        let texts: Vec<&str> = reopened
            .user_words()
            .unwrap()
            .entries()
            .map(|e| e.text)
            .collect();
        assert_eq!(texts, ["豪的"]);
        for text in ["豪", "的", "豪的", "我"] {
            assert_eq!(reopened.weight(text), learner.weight(text), "{text}");
        }
        assert_eq!(
            reopened.personal_log_prob(&["我"], "豪"),
            learner.personal_log_prob(&["我"], "豪")
        );
        assert!(reopened.personal_log_prob(&["我"], "豪").is_some());
    }

    #[test]
    fn sentence_start_transitions_survive_persist_and_reopen() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path().join("learn");
        let config = LearnerConfig::default();
        let mut learner = FileLearner::open(&dir, config);
        let at_start = Commit {
            context: None,
            ..haode()
        };
        learner.on_commit(&at_start);
        learner.on_commit(&at_start);
        learner.persist().unwrap();
        let ngram = std::fs::read_to_string(dir.join("ngram.tsv")).unwrap();
        assert!(ngram.lines().any(|line| line == "<s>\t豪\t2"), "{ngram}");
        let reopened = FileLearner::open(&dir, config);
        assert_eq!(reopened.load_report(), &LoadReport::default());
        let start = [lingxi_engine::SENTENCE_START];
        assert!(learner.personal_log_prob(&start, "豪").is_some());
        assert_eq!(
            reopened.personal_log_prob(&start, "豪"),
            learner.personal_log_prob(&start, "豪")
        );
    }

    #[test]
    fn the_hint_counts_commits_and_clears_on_every_persist_even_failed_ones() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("file");
        std::fs::write(&blocker, "x").unwrap();
        let config = LearnerConfig {
            persist_every_commits: 2,
            ..LearnerConfig::default()
        };
        let mut learner = FileLearner::open(&blocker, config);
        learner.on_commit(&haode());
        assert!(!learner.persist_hint());
        learner.on_commit(&haode());
        assert!(learner.persist_hint());
        let err = learner.persist().unwrap_err();
        assert!(matches!(err, LearnError::Persist { .. }));
        assert!(!learner.persist_hint());
        // 内存表照旧，用户文件没被动
        assert_eq!(learner.table_sizes().user_words, 1);
        assert_eq!(std::fs::read_to_string(&blocker).unwrap(), "x");
    }

    #[test]
    fn persist_marks_and_the_rebuild_waits_until_asked() {
        let root = tempfile::tempdir().unwrap();
        let config = LearnerConfig {
            heat_half_life: 1.0,
            ..LearnerConfig::default()
        };
        let mut learner = FileLearner::open(root.path(), config);
        learner.on_commit(&haode());
        let empty = Commit {
            segments: Vec::new(),
            context: None,
            joined: None,
        };
        for _ in 0..6 {
            learner.on_commit(&empty);
        }
        learner.persist().unwrap();
        assert!(learner.user_words().is_some(), "persist never rebuilds");
        let epoch = learner.user_words_epoch();
        learner.rebuild_if_pending();
        assert!(learner.user_words().is_none());
        assert_eq!(learner.user_words_epoch(), epoch + 1);
    }

    #[test]
    fn a_zero_persist_interval_is_clamped_to_one() {
        let root = tempfile::tempdir().unwrap();
        let config = LearnerConfig {
            persist_every_commits: 0,
            ..LearnerConfig::default()
        };
        let mut learner = FileLearner::open(root.path(), config);
        assert!(!learner.persist_hint(), "nothing to save right after open");
        learner.on_commit(&haode());
        assert!(learner.persist_hint());
    }

    #[test]
    fn entries_over_capacity_at_load_are_counted_in_the_report() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(
            root.path().join("counts.tsv"),
            "# lingxi-learning v1 tick=1\n甲\t1\t1\n乙\t1\t1\n丙\t1\t1\n",
        )
        .unwrap();
        let config = LearnerConfig {
            max_counts: 1,
            ..LearnerConfig::default()
        };
        let learner = FileLearner::open(root.path(), config);
        assert_eq!(learner.table_sizes().counts, 1);
        assert_eq!(learner.load_report().dropped_entries, 2);
    }

    /// 一条写前校验必丢的计数（热度 NaN；加载与上屏都进不来，只能直接建表）。
    fn with_unwritable_count(learner: &mut FileLearner) {
        let rows = Rows {
            tick: 1,
            counts: vec![CountRow {
                text: "坏".into(),
                heat: f32::NAN,
                last_tick: 1,
            }],
            ..Rows::default()
        };
        learner.tables = Tables::from_rows(rows, &learner.config).0;
    }

    #[test]
    fn write_time_drops_count_only_when_the_write_succeeds() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("file");
        std::fs::write(&blocker, "x").unwrap();
        let mut failing = FileLearner::open(&blocker, LearnerConfig::default());
        with_unwritable_count(&mut failing);
        assert!(failing.persist().is_err());
        assert_eq!(failing.load_report().dropped_entries, 0);

        let mut learner = FileLearner::open(&root.path().join("ok"), LearnerConfig::default());
        with_unwritable_count(&mut learner);
        learner.persist().unwrap();
        assert_eq!(learner.load_report().dropped_entries, 1);
        learner.persist().unwrap();
        assert_eq!(learner.load_report().dropped_entries, 2, "still in memory");
    }

    #[test]
    fn a_failed_persist_does_not_compact_the_interner() {
        let root = tempfile::tempdir().unwrap();
        let blocker = root.path().join("file");
        std::fs::write(&blocker, "x").unwrap();
        let config = LearnerConfig {
            max_counts: 10,
            ..LearnerConfig::default()
        };
        // 句首先接一个 `Raw` 段打断链：否则每条都记 `<s> → 词i`，这些文本保持活跃，驻留表不臃肿
        let raw = CommittedSegment {
            text: "x".into(),
            syllables: Vec::new(),
            source: SegmentSource::Raw,
            selected: false,
        };
        let bloat = |learner: &mut FileLearner| {
            for i in 0..1500 {
                let seg = CommittedSegment {
                    text: format!("词{i}"),
                    syllables: Vec::new(),
                    source: SegmentSource::Static(0),
                    selected: true,
                };
                learner.on_commit(&Commit {
                    segments: vec![raw.clone(), seg],
                    context: None,
                    joined: None,
                });
            }
        };
        let mut failing = FileLearner::open(&blocker, config);
        bloat(&mut failing);
        assert!(failing.persist().is_err());
        assert!(failing.tables.compact_if_bloated(), "still bloated");

        let mut learner = FileLearner::open(&root.path().join("ok"), config);
        bloat(&mut learner);
        learner.persist().unwrap();
        assert!(!learner.tables.compact_if_bloated(), "already compacted");
    }

    #[test]
    fn corrupt_files_are_reported_on_open() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("words.tsv"), "garbage\n").unwrap();
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report().corrupt_files, ["words.tsv"]);
        assert!(root.path().join("words.tsv.corrupt").exists());
    }
}
