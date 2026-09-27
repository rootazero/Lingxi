//! `FileLearner`（spec §8.3）：`Learner` 的实现。文件 I/O 只在 `open`（加载入口，永不失败）与
//! `persist`（唯一落盘入口）。不读时钟、不起线程；何时落盘由宿主看 `persist_hint` 决定。
use std::path::{Path, PathBuf};

use lingxi_engine::{Commit, LearnError, Learner};

use crate::config::LearnerConfig;
use crate::tables::{TableSizes, Tables};
#[cfg(test)]
use crate::tsv::Rows;
use crate::tsv::read::{LoadReport, load_into};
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
        let mut tables = Tables::default();
        let mut report = load_into(dir, |row| tables.accept_load_row(row));
        report.dropped_entries = report
            .dropped_entries
            .saturating_add(tables.finish_load(&config));
        FileLearner {
            dir: dir.to_path_buf(),
            config,
            tables,
            report,
            since_persist: 0,
        }
    }

    #[cfg(test)]
    fn from_loaded(dir: &Path, config: LearnerConfig, rows: Rows, mut report: LoadReport) -> Self {
        let config = LearnerConfig {
            persist_every_commits: config.persist_every_commits.max(1),
            ..config
        };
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
    fn user_words(&self) -> Option<&dyn lingxi_engine::UserLexicon> {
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

    /// 加载保护预检 → 标记待可见性变更（不合并快照）→ 渲染并原子写三个文件 → 写成功才累加写前丢弃数。失败只返回
    /// 错误，内存表照旧；上屏计数不论成败清零（spec §8.3）。
    fn persist(&mut self) -> Result<(), LearnError> {
        self.since_persist = 0;
        if !self.report.blocked_files.is_empty() {
            return Err(LearnError::LoadBlocked {
                files: self
                    .report
                    .blocked_files
                    .iter()
                    .map(|b| b.file.clone())
                    .collect(),
            });
        }
        self.tables.mark_pending_rebuild(&self.config);
        let rendered = render(&self.tables.to_rows());
        write_all(&self.dir, &rendered)?;
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(rendered.dropped);
        Ok(())
    }

    /// 调用者须保证合成为空；维护只改变内存快照，不解除加载保护。
    fn maintain(&mut self) -> Result<bool, LearnError> {
        self.tables
            .maintain_snapshot(&self.config)
            .map_err(LearnError::Build)
    }

    fn rebuild_if_pending(&mut self) {
        self.tables.rebuild_if_pending(&self.config);
    }
}

#[cfg(test)]
mod tests;
