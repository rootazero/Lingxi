//! Local Workbench L1 history. Callers must prove eligibility before enqueueing text.
//! No methods here accept a path supplied by UI or expose stored text to the bridge.

use crate::config::replace_file;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::PathBuf,
    sync::atomic::{AtomicU64, Ordering},
};

const SECONDS_PER_DAY: u64 = 86_400;
const MIB: usize = 1024 * 1024;
const MAX_FILE_BYTES: usize = 50 * MIB;
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct WorkbenchHistorySettings {
    pub enabled: bool,
    pub ttl_days: u16,
    pub max_records: u16,
    pub max_mib: u8,
}

impl Default for WorkbenchHistorySettings {
    fn default() -> Self {
        Self {
            enabled: false,
            ttl_days: 30,
            max_records: 1000,
            max_mib: 10,
        }
    }
}

impl WorkbenchHistorySettings {
    pub(crate) fn normalize(&mut self) {
        let defaults = Self::default();
        if ![7, 14, 30, 60, 90].contains(&self.ttl_days) {
            self.ttl_days = defaults.ttl_days;
        }
        if ![100, 500, 1000, 2000, 5000].contains(&self.max_records) {
            self.max_records = defaults.max_records;
        }
        if ![1, 5, 10, 25, 50].contains(&self.max_mib) {
            self.max_mib = defaults.max_mib;
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct WorkbenchHistoryStatus {
    pub record_count: u32,
    pub byte_count: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Record {
    saved_at: u64,
    text: String,
}

pub(crate) struct WorkbenchHistory {
    root: PathBuf,
    pending: Vec<Record>,
    pending_bytes: usize,
}

impl WorkbenchHistory {
    pub(crate) fn new(root: PathBuf) -> Self {
        Self {
            root,
            pending: Vec::new(),
            pending_bytes: 0,
        }
    }

    /// Keep the commit path free of disk operations. Only the persistence path
    /// and explicit history actions may write the history file.
    pub(crate) fn enqueue(&mut self, text: &str, now: u64, limits: WorkbenchHistorySettings) {
        if text.is_empty() || text.len() > usize::from(limits.max_mib) * MIB {
            return;
        }
        self.pending_bytes += text.len();
        self.pending.push(Record {
            saved_at: now,
            text: text.to_owned(),
        });
        while self.pending.len() > usize::from(limits.max_records)
            || self.pending_bytes > usize::from(limits.max_mib) * MIB
        {
            self.pending_bytes -= self.pending.remove(0).text.len();
        }
    }

    pub(crate) fn has_pending(&self) -> bool {
        !self.pending.is_empty()
    }

    pub(crate) fn discard_pending(&mut self) {
        self.pending.clear();
        self.pending_bytes = 0;
    }

    /// Merge under a short exclusive file lock so concurrent desktop hosts do
    /// not clobber one another. Failed writes keep pending items intact for retry.
    pub(crate) fn flush(
        &mut self,
        now: u64,
        limits: WorkbenchHistorySettings,
    ) -> io::Result<WorkbenchHistoryStatus> {
        let path = self.root.join("workbench-history-v1.jsonl");
        if self.pending.is_empty() && !path.try_exists()? {
            return Ok(WorkbenchHistoryStatus::default());
        }
        let _lock = self.lock()?;
        let previous = match File::open(&path) {
            Ok(file) => {
                let mut bytes = Vec::new();
                file.take((MAX_FILE_BYTES + 1) as u64)
                    .read_to_end(&mut bytes)?;
                if bytes.len() > MAX_FILE_BYTES {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "输入历史超过安全读取上限",
                    ));
                }
                bytes
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Vec::new(),
            Err(error) => return Err(error),
        };
        let mut records: Vec<Record> = serde_json::Deserializer::from_slice(&previous)
            .into_iter::<Record>()
            .collect::<Result<_, _>>()
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "输入历史格式无效"))?;
        records.extend(self.pending.iter().cloned());
        let cutoff = now.saturating_sub(u64::from(limits.ttl_days) * SECONDS_PER_DAY);
        records.retain(|record| record.saved_at > cutoff && record.saved_at <= now);
        records.sort_by_key(|record| record.saved_at);

        let max_bytes = usize::from(limits.max_mib) * MIB;
        let mut byte_count = 0;
        let mut retained = Vec::new();
        for record in records.iter().rev().take(usize::from(limits.max_records)) {
            let mut line = serde_json::to_vec(record).map_err(io::Error::other)?;
            line.push(b'\n');
            if line.len() > max_bytes {
                continue;
            }
            if byte_count + line.len() > max_bytes {
                break;
            }
            byte_count += line.len();
            retained.push(line);
        }
        let mut next = Vec::with_capacity(byte_count);
        for line in retained.iter().rev() {
            next.extend_from_slice(line);
        }
        if next != previous {
            if next.is_empty() {
                remove_if_present(&path)?;
            } else {
                let sequence = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
                let temp = self.root.join(format!(
                    ".workbench-history.{}.{}.tmp",
                    std::process::id(),
                    sequence
                ));
                let mut file = OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(&temp)?;
                let written = file.write_all(&next).and_then(|()| file.sync_all());
                drop(file);
                if let Err(error) = written.and_then(|()| replace_file(&temp, &path)) {
                    let _ = fs::remove_file(&temp);
                    return Err(error);
                }
            }
        }
        self.discard_pending();
        Ok(WorkbenchHistoryStatus {
            record_count: retained.len() as u32,
            byte_count: byte_count as u32,
        })
    }

    pub(crate) fn clear(&mut self) -> io::Result<()> {
        let _lock = self.lock()?;
        remove_if_present(&self.root.join("workbench-history-v1.jsonl"))?;
        self.discard_pending();
        Ok(())
    }

    fn lock(&self) -> io::Result<File> {
        fs::create_dir_all(&self.root)?;
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(self.root.join("workbench-history-v1.lock"))?;
        file.try_lock().map_err(|error| match error {
            std::fs::TryLockError::WouldBlock => {
                io::Error::new(io::ErrorKind::WouldBlock, "输入历史正由另一个工作台使用")
            }
            std::fs::TryLockError::Error(error) => error,
        })?;
        Ok(file)
    }
}

fn remove_if_present(path: &std::path::Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn history_retention_applies_limits_and_reports_clear_failure() {
        let nonce = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!(
            "lingxi-workbench-history-{}-{nonce}",
            std::process::id()
        ));
        struct Cleanup(PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = Cleanup(root.clone());
        let path = root.join("workbench-history-v1.jsonl");
        let limits = WorkbenchHistorySettings {
            enabled: true,
            ttl_days: 7,
            max_records: 100,
            max_mib: 1,
        };
        let now = 10 * SECONDS_PER_DAY;
        let mut history = WorkbenchHistory::new(root.clone());
        history.enqueue("过期", now - 7 * SECONDS_PER_DAY, limits);
        history.enqueue("今日", now, limits);
        assert!(!path.exists(), "committing must not write on the key path");
        let status = history.flush(now, limits).unwrap();
        assert_eq!(status.record_count, 1);
        assert_eq!(u64::from(status.byte_count), path.metadata().unwrap().len());
        assert!(!fs::read_to_string(&path).unwrap().contains("过期"));

        let mut history = WorkbenchHistory::new(root.clone());
        assert_eq!(history.flush(now, limits).unwrap(), status);
        for _ in 0..101 {
            history.enqueue("词", now, limits);
        }
        assert_eq!(history.flush(now, limits).unwrap().record_count, 100);
        for _ in 0..4 {
            history.enqueue(&"词".repeat(100_000), now, limits);
        }
        assert!(history.flush(now, limits).unwrap().byte_count <= MIB as u32);

        let competing_owner = history.lock().unwrap();
        assert_eq!(
            history.clear().unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
        assert!(path.exists());
        drop(competing_owner);
        fs::write(&path, "malformed canary").unwrap();
        assert_eq!(
            history.flush(now, limits).unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
        assert_eq!(fs::read_to_string(&path).unwrap(), "malformed canary");
        history.clear().unwrap();
        assert!(!path.exists());
    }
}
