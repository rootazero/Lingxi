//! 学习层的评测接线（spec §11.2）：`--learner` 挂载已有目录（从不落盘）。`--learn` 的三步学习回归
//! 在 Task 22 加入本文件。
use std::path::{Path, PathBuf};

use lingxi_engine::Learner;
use lingxi_learning::{FileLearner, LearnerConfig, TableSizes};

/// 挂载的学习目录。
pub(super) struct Mount {
    dir: PathBuf,
    learner: FileLearner,
    learning: bool,
}

pub(super) fn mount(dir: &Path, learning: bool) -> Mount {
    Mount {
        dir: dir.to_path_buf(),
        learner: FileLearner::open(dir, LearnerConfig::default()),
        learning,
    }
}

impl Mount {
    /// 报告头部的一行：目录、学习开关、各表条目数与加载问题。
    pub fn note(&self) -> String {
        let report = self.learner.load_report();
        format!(
            "learner: `{}`（learning {}；{}；加载：跳过 {} 行、丢弃 {} 条、损坏文件 [{}]）",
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
