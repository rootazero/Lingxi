//! `FileLearner`（spec §8.3）：`Learner` 的实现。文件 I/O 只在 `open`（加载入口，永不失败）与
//! `persist` 与显式清理入口。不读时钟、不起线程；何时落盘由宿主看 `persist_hint` 决定。
use std::path::{Path, PathBuf};

use engine::{Commit, LearnError, Learner, LearningStatistics};

use crate::config::LearnerConfig;
use crate::tables::{TableSizes, Tables};
#[cfg(test)]
use crate::tsv::Rows;
use crate::tsv::generation::{load_into, persist};
use crate::tsv::read::LoadReport;
use crate::tsv::write::write_atomic;
#[cfg(test)]
use crate::tsv::write::{render, write_all};
#[cfg(test)]
use crate::tsv::{COUNTS_FILE, NGRAM_FILE, header};
use crate::tsv::{STATISTICS_CLEAR_FILE, statistics_clear_marker};

pub struct FileLearner {
    dir: PathBuf,
    config: LearnerConfig,
    tables: Tables,
    report: LoadReport,
    /// 自上次 `persist` 调用起的上屏数。
    since_persist: u32,
    /// Unpublished durable changes. Opening forces one publication for migration.
    needs_persist: bool,
    /// 磁盘上有未收尾的「清理学习统计」标记：本实例的内存统计已按空表加载，
    /// 成功落盘后删标记。
    clear_pending: bool,
}

impl FileLearner {
    /// Bounded four-row view shared with short alias lookup.
    pub fn personal_expressions(&self, syllables: &[u16]) -> Vec<engine::PersonalExpression> {
        self.tables.personal_expressions(syllables)
    }

    /// 加载入口：读活动代（兼容旧版根目录 TSV）；坏行、坏文件、超容量都只记进 `load_report`。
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
            clear_pending: report.statistics_clear_pending,
            report,
            since_persist: 0,
            needs_persist: true,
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
            clear_pending: report.statistics_clear_pending,
            report,
            since_persist: 0,
            needs_persist: true,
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

    /// 清除学习统计（个人热度与个人 n-gram），**不**删用户词条：`words.tsv`、词条文本、读音、建词
    /// tick 与墓碑都保留，逻辑 tick 也不回退（否则留下词条的建词 tick 年龄会失真）。
    ///
    /// 四个 TSV 各自原子、整体不原子，所以清理统计需要单文件仲裁：
    /// 1. 原子写 `statistics.clear` 标记；这一步失败则内存与磁盘都不动。
    /// 2. 清内存统计（不可失败）。标记已落盘，读到的统计一律按空表算，所以旧文件不会被读回来，
    ///    下一次 `persist` 也只会从空统计重建。
    /// 3. 原子写空的 `counts.tsv` 与 `ngram.tsv`，并写回保留正文/读音但统计归零的表达源表。
    /// 4. 删标记。
    ///
    /// 2–4 任何一步失败都留下标记并返回错误：磁盘上即使还有旧的统计文件，读取方按标记看到的是
    /// 空表，不会出现「counts 已空、ngram 还是旧的」这种混合状态，也不会把旧统计复活；之后一次
    /// `persist` 或再次 `clear_statistics` 会收尾。加载时被阻止保存（`LoadBlocked`）的实例直接
    /// 拒绝清理，不覆盖读不了的数据。
    ///
    /// 返回值：这次是否真的清掉了内存里的统计（幂等：本来没有统计时 `Ok(false)`）。
    pub fn clear_statistics(&mut self) -> Result<bool, LearnError> {
        self.since_persist = 0;
        self.refuse_when_load_blocked()?;
        let had_statistics = self.tables.has_statistics();
        if !had_statistics && !self.clear_pending {
            return Ok(false);
        }
        write_atomic(
            &self.dir,
            STATISTICS_CLEAR_FILE,
            &statistics_clear_marker(self.tables.tick()),
        )?;
        self.clear_pending = true;
        self.needs_persist = true;
        self.tables.clear_statistics();
        let dropped = persist(&self.dir, &self.tables.to_dated_rows())?;
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(dropped);
        remove_clear_marker(&self.dir)?;
        self.clear_pending = false;
        self.needs_persist = dropped > 0;
        Ok(had_statistics)
    }

    fn mark_commit(&mut self) {
        self.needs_persist = true;
        self.since_persist = self.since_persist.saturating_add(1);
    }

    /// 加载没完成时不允许覆盖磁盘数据（与 `persist` 同一道闸）。
    fn refuse_when_load_blocked(&self) -> Result<(), LearnError> {
        if self.report.blocked_files.is_empty() {
            return Ok(());
        }
        Err(LearnError::LoadBlocked {
            files: self
                .report
                .blocked_files
                .iter()
                .map(|b| b.file.clone())
                .collect(),
        })
    }
}

impl Learner for FileLearner {
    fn set_day(&mut self, day: u32) {
        self.needs_persist |= self.tables.set_day(day, self.config.heat_half_life);
    }
    fn selection_preferences(&self, readings: &[Vec<u16>]) -> Vec<engine::SelectionPreference> {
        self.tables.selection_preferences(readings)
    }

    fn on_active_selections(&mut self, selections: &[engine::ActiveSelection]) {
        self.needs_persist |= selections.len() == 1;
        self.tables.on_active_selections(selections);
    }

    fn personal_expression_index(&self) -> Option<&dyn engine::PersonalExpressionIndex> {
        Some(self.tables.personal_expression_index())
    }

    fn clear_personal_expressions(&mut self) -> Result<bool, LearnError> {
        self.refuse_when_load_blocked()?;
        let mut rows = self.tables.to_dated_rows();
        rows.expressions.clear();
        rows.dated_expressions.clear();
        let dropped = persist(&self.dir, &rows)?;
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(dropped);
        self.needs_persist = dropped > 0;
        Ok(self.tables.clear_personal_expressions())
    }

    fn user_words(&self) -> Option<&dyn engine::UserLexicon> {
        self.tables.user_words()
    }

    fn user_words_epoch(&self) -> u32 {
        self.tables.epoch()
    }

    fn weight(&self, text: &str) -> f32 {
        self.tables.weight(text, &self.config)
    }

    fn wubi86_weight(&self, code: &str, text: &str) -> u32 {
        self.tables.wubi86.get(code, text)
    }

    fn record_wubi86(&mut self, code: &str, text: &str) -> Result<(), LearnError> {
        if self.tables.wubi86.record(code, text) {
            self.needs_persist = true;
            self.since_persist = self.since_persist.saturating_add(1);
        }
        Ok(())
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        self.tables.personal_log_prob(context, word, &self.config)
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.tables.apply(commit, &self.config);
        self.mark_commit();
    }

    fn on_expression_commit(
        &mut self,
        commit: &Commit,
        has_base: &dyn Fn(&engine::PersonalExpression) -> bool,
    ) {
        self.tables
            .apply_with_admission(commit, &self.config, Some(has_base));
        self.mark_commit();
    }

    fn on_ordinary_commit(&mut self, commit: &Commit) {
        self.tables.apply_with_admission(commit, &self.config, None);
        self.mark_commit();
    }

    fn persist_hint(&self) -> bool {
        self.since_persist >= self.config.persist_every_commits
    }

    /// 学习统计只读快照（settings UI Task 6，2026-10-21）：直接投影内存表尺寸与加载
    /// 报告，不做 I/O、不推进 tick、不改变任何表。`enabled` 由引擎填，这里恒为默认值。
    fn statistics(&self) -> Option<LearningStatistics> {
        let sizes = self.tables.sizes();
        let report = &self.report;
        Some(LearningStatistics {
            enabled: false,
            user_words: saturate(sizes.user_words),
            counts: saturate(sizes.counts),
            ngrams: saturate(sizes.ngrams),
            tick: self.tables.tick(),
            dropped_entries: report.dropped_entries,
            skipped_lines: report.skipped_lines,
            statistics_clear_pending: self.clear_pending,
            blocked_files: saturate(report.blocked_files.len()),
            corrupt_files: saturate(report.corrupt_files.len()),
        })
    }

    /// 转给同名的固有方法（清理语义与失败保证见那里）。
    fn clear_statistics(&mut self) -> Result<bool, LearnError> {
        FileLearner::clear_statistics(self)
    }

    /// 加载保护预检 → 标记待可见性变更（不合并快照）→ 原子发布完整学习代。
    /// 无未保存变更时复用成功发布；失败保留待保存状态。上屏计数不论成败清零（spec §8.3）。
    fn persist(&mut self) -> Result<(), LearnError> {
        self.since_persist = 0;
        self.refuse_when_load_blocked()?;
        if !self.needs_persist && !self.clear_pending {
            return Ok(());
        }
        self.tables.mark_pending_rebuild(&self.config);
        let dropped = persist(&self.dir, &self.tables.to_dated_rows())?;
        // 统计表与表达源刚按内存（加载标记时统计归零）重写完毕，现在才能删标记；删不掉就报错，
        // 标记留着让读取方继续按空表看，不出现半清状态。
        if self.clear_pending {
            remove_clear_marker(&self.dir)?;
            self.clear_pending = false;
        }
        self.report.dropped_entries = self.report.dropped_entries.saturating_add(dropped);
        self.needs_persist = dropped > 0;
        Ok(())
    }

    /// 调用者须保证合成为空；维护只改变内存快照，不解除加载保护。
    fn maintain(&mut self) -> Result<bool, LearnError> {
        let changed = self
            .tables
            .maintain_snapshot(&self.config)
            .map_err(LearnError::Build)?;
        self.needs_persist |= changed;
        Ok(changed)
    }

    fn rebuild_if_pending(&mut self) {
        self.tables.rebuild_if_pending(&self.config);
    }
}

#[cfg(test)]
mod tests;

/// 计数饱和到 `u32`：设置页度量不因超大表回绕。
fn saturate(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

/// 删除「清理进行中」标记；本来就不存在也算成功（收尾幂等）。
fn remove_clear_marker(dir: &Path) -> Result<(), LearnError> {
    let path = dir.join(STATISTICS_CLEAR_FILE);
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(source) => Err(LearnError::Persist {
            file: path.display().to_string(),
            source,
        }),
    }
}
