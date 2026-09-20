//! 把内存里的分节打包成 `.lx` 字节：Header、分节表、8 字节对齐的正文。
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use zerocopy::{Immutable, IntoBytes};

static TMP_SERIAL: AtomicU64 = AtomicU64::new(0);

use crate::error::{Error, Tag};
use crate::layout::header::{HEADER_LEN, Header};
use crate::layout::kind::Kind;
use crate::layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};

pub struct Writer {
    kind: Kind,
    build_id: u64,
    syllable_hash: u64,
    sections: Vec<(Tag, Vec<u8>)>,
}

impl Writer {
    pub fn new(kind: Kind, build_id: u64, syllable_hash: u64) -> Writer {
        Writer {
            kind,
            build_id,
            syllable_hash,
            sections: Vec::new(),
        }
    }

    pub fn add_bytes(&mut self, tag: Tag, bytes: Vec<u8>) -> &mut Self {
        self.sections.push((tag, bytes));
        self
    }

    pub fn add_text(&mut self, tag: Tag, text: &str) -> &mut Self {
        self.add_bytes(tag, text.as_bytes().to_vec())
    }

    pub fn add_table<T: IntoBytes + Immutable>(&mut self, tag: Tag, items: &[T]) -> &mut Self {
        self.add_bytes(tag, items.as_bytes().to_vec())
    }

    pub fn finish(&self) -> Vec<u8> {
        let count = self.sections.len();
        let header = Header::new(self.kind, count as u32, self.build_id, self.syllable_hash);
        let table_end = HEADER_LEN + count * SECTION_ENTRY_LEN;
        let mut out = header.as_bytes().to_vec();
        out.resize(table_end, 0);
        let mut entries = Vec::with_capacity(count);
        for (tag, body) in &self.sections {
            let start = align_up(out.len(), ALIGN);
            out.resize(start, 0);
            out.extend_from_slice(body);
            entries.push(SectionEntry::new(*tag, start as u64, body.len() as u64));
        }
        out[HEADER_LEN..table_end].copy_from_slice(entries.as_bytes());
        out
    }

    /// 写临时文件再 rename 到 `path`：mmap 只读打开时要求数据文件只整体替换、
    /// 从不就地修改（container.rs 的 SAFETY 注释），`fs::write` 直接截断原文件
    /// 打破了这个前提，改用这条路径。
    pub fn write_to(&self, path: &Path) -> Result<(), Error> {
        let tmp = sibling_tmp_path(path)?;
        let result = write_then_rename(&tmp, path, self.finish());
        if result.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        result
    }
}

/// `path` 同目录下的临时文件路径：`<文件名>.<pid>.<序号>.tmp`。
/// pid 区分并发进程，序号区分同进程内对同一目标的并发写；
/// `path` 没有文件名（如以 `..`/`/` 结尾）或文件名不是 UTF-8 时报错。
fn sibling_tmp_path(path: &Path) -> Result<PathBuf, Error> {
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| {
            Error::Io(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "write_to: path has no UTF-8 file name",
            ))
        })?;
    let serial = TMP_SERIAL.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    Ok(path.with_file_name(format!("{name}.{pid}.{serial}.tmp")))
}

fn write_then_rename(tmp: &Path, path: &Path, bytes: Vec<u8>) -> Result<(), Error> {
    std::fs::write(tmp, bytes)?;
    std::fs::rename(tmp, path)?;
    Ok(())
}

fn align_up(value: usize, align: usize) -> usize {
    value.div_ceil(align) * align
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Container;
    use crate::layout::kind::Kind;
    use crate::layout::section::SectionEntry;
    use zerocopy::IntoBytes;

    #[test]
    fn lays_sections_out_8_byte_aligned() {
        let mut writer = Writer::new(Kind::Base, 42, 7);
        writer
            .add_bytes(*b"AAAA", vec![1, 2, 3, 4, 5])
            .add_text(*b"BBBB", "xyz");
        let bytes = writer.finish();
        assert_eq!(bytes.len(), 91); // 32 + 2*24 = 80; AAAA 80..85; BBBB 88..91
        let container = Container::from_vec(bytes).unwrap();
        let sections = container.sections();
        assert_eq!(sections[0].offset.get(), 80);
        assert_eq!(sections[1].offset.get(), 88);
        assert_eq!(container.section(*b"AAAA"), Some(&[1u8, 2, 3, 4, 5][..]));
        assert_eq!(container.section(*b"BBBB"), Some(&b"xyz"[..]));
        assert_eq!(container.header().build_id.get(), 42);
        assert_eq!(container.header().syllable_hash.get(), 7);
    }

    #[test]
    fn add_table_round_trips_records() {
        let items = [
            SectionEntry::new(*b"abcd", 1, 2),
            SectionEntry::new(*b"efgh", 3, 4),
        ];
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_table(*b"TBL0", &items);
        let container = Container::from_vec(writer.finish()).unwrap();
        assert_eq!(container.section(*b"TBL0"), Some(items.as_bytes()));
    }

    #[test]
    fn empty_writer_is_a_valid_file() {
        let container = Container::from_vec(Writer::new(Kind::Learning, 0, 0).finish()).unwrap();
        assert!(container.sections().is_empty());
        assert_eq!(container.header().kind(), Kind::Learning);
    }

    #[test]
    fn write_to_then_open() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("w.lx");
        let mut writer = Writer::new(Kind::Base, 1, 1);
        writer.add_text(*b"META", "name = \"x\"\n");
        writer.write_to(&path).unwrap();
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"META"), Some(&b"name = \"x\"\n"[..]));
    }

    #[test]
    fn tmp_paths_are_unique_per_call() {
        let a = sibling_tmp_path(Path::new("/x/y.lx")).unwrap();
        let b = sibling_tmp_path(Path::new("/x/y.lx")).unwrap();
        assert_ne!(a, b);
        assert_eq!(a.parent(), Some(Path::new("/x")));
        assert!(
            a.to_str().unwrap().starts_with("/x/y.lx."),
            "{}",
            a.display()
        );
        assert!(a.extension().is_some_and(|e| e == "tmp"));
    }

    #[test]
    fn write_to_replaces_whole_file_no_leftover_tmp() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("w.lx");

        let mut first = Writer::new(Kind::Base, 1, 1);
        first.add_text(*b"META", "v1");
        first.write_to(&path).unwrap();

        let entry_names = || -> Vec<String> {
            std::fs::read_dir(dir.path())
                .unwrap()
                .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
                .collect()
        };
        assert_eq!(entry_names(), vec!["w.lx".to_string()]);
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"META"), Some(&b"v1"[..]));

        // 第二次 write_to 覆盖同一路径：目录里依旧只有目标文件，内容是新写入的。
        let mut second = Writer::new(Kind::Base, 2, 2);
        second.add_text(*b"META", "v2-longer");
        second.write_to(&path).unwrap();

        assert_eq!(entry_names(), vec!["w.lx".to_string()]);
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"META"), Some(&b"v2-longer"[..]));
    }

    #[test]
    fn write_to_cleans_leftover_tmp() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("w.lx");

        let mut writer = Writer::new(Kind::Base, 1, 1);
        writer.add_text(*b"META", "data");
        writer.write_to(&path).unwrap();

        let leftovers: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|n| n.ends_with(".tmp"))
            .collect();
        assert!(leftovers.is_empty(), "{leftovers:?}");
    }

    #[test]
    fn write_to_rejects_path_without_file_name() {
        let writer = Writer::new(Kind::Base, 0, 0);
        let result = writer.write_to(Path::new("/"));
        assert!(
            matches!(result, Err(Error::Io(e)) if e.kind() == std::io::ErrorKind::InvalidInput)
        );
    }
}
