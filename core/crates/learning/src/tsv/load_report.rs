//! 加载诊断：成功隔离与仍需保护的原文件分开记录，不保存学习正文。
use std::io::ErrorKind;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LoadReport {
    pub skipped_lines: u32,
    pub dropped_entries: u32,
    /// 发现「清理学习统计进行中」标记：本次计数表与个人 n-gram 一律按空表加载，
    /// 下一次成功落盘会重写这两张表并删除标记。
    pub statistics_clear_pending: bool,
    /// 已成功改名隔离的原文件名。
    pub corrupt_files: Vec<String>,
    /// 任一条存在时，本次 learner 生命周期内禁止保存所有表。
    pub blocked_files: Vec<LoadBlock>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoadBlock {
    pub file: String,
    pub reason: LoadBlockReason,
    pub detail: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LoadBlockReason {
    Read(ErrorKind),
    UnsupportedVersion(String),
    Quarantine(ErrorKind),
}

impl LoadReport {
    pub(crate) fn block(&mut self, file: &str, reason: LoadBlockReason, detail: String) {
        self.blocked_files.push(LoadBlock {
            file: file.into(),
            reason,
            detail,
        });
    }
}
