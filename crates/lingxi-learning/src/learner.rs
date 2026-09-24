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
    pub fn open(dir: &Path, config: LearnerConfig) -> FileLearner {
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

    /// 加载问题；落盘时写前校验丢弃的条目也累加在 `dropped_entries`。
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

    /// 标记待重建（不重建）→ 渲染并原子写三个文件 → 写成功才压缩驻留表。失败只返回错误，内存表照旧；
    /// 上屏计数不论成败清零（spec §8.3）。
    fn persist(&mut self) -> Result<(), LearnError> {
        self.since_persist = 0;
        self.tables.mark_pending_rebuild(&self.config);
        let rendered = render(&self.tables.to_rows());
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(rendered.dropped);
        let result = write_all(&self.dir, &rendered);
        if result.is_ok() {
            self.tables.compact_if_bloated();
        }
        result
    }

    fn rebuild_if_pending(&mut self) {
        self.tables.rebuild_if_pending(&self.config);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
    fn corrupt_files_are_reported_on_open() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("words.tsv"), "garbage\n").unwrap();
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report().corrupt_files, ["words.tsv"]);
        assert!(root.path().join("words.tsv.corrupt").exists());
    }
}
