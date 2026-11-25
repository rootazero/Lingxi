//! 容器：Vec 或 mmap 两种后端，打开时校验 Header 与分节表，之后按 tag 取字节切片。
use std::ops::Range;
use std::path::Path;

use memmap2::Mmap;
use zerocopy::FromBytes;

use crate::error::{Error, Tag};
use crate::layout::header::{HEADER_LEN, Header};
use crate::layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};

enum Bytes {
    Owned(Vec<u8>),
    Mapped(Mmap),
}

impl Bytes {
    fn as_slice(&self) -> &[u8] {
        match self {
            Bytes::Owned(vec) => vec,
            Bytes::Mapped(map) => map,
        }
    }
}

pub struct Container {
    bytes: Bytes,
    header: Header,
    sections: Vec<SectionEntry>,
}

impl Container {
    pub fn from_vec(bytes: Vec<u8>) -> Result<Container, Error> {
        Self::from_vec_checked(bytes, |_, _| Ok(()))
    }

    /// Validate the parsed header and file length before reading the section directory.
    pub fn from_vec_checked<E: From<Error>>(
        bytes: Vec<u8>,
        check: impl FnOnce(&Header, usize) -> Result<(), E>,
    ) -> Result<Self, E> {
        Self::build(Bytes::Owned(bytes), check)
    }

    /// 只读映射整个文件。
    pub fn open(path: &Path) -> Result<Container, Error> {
        Self::open_checked(path, |_, _| Ok(()))
    }

    /// Like `open`, but checks the header of the same mapping before reading its directory.
    pub fn open_checked<E: From<Error>>(
        path: &Path,
        check: impl FnOnce(&Header, usize) -> Result<(), E>,
    ) -> Result<Self, E> {
        let file = std::fs::File::open(path).map_err(Error::from)?;
        // SAFETY: 只读映射。数据文件只会被整体替换（写临时文件再 rename），
        // 从不就地修改，因此映射期间内容不会变化（spec 6.1）。
        let map = unsafe { Mmap::map(&file).map_err(Error::from)? };
        Self::build(Bytes::Mapped(map), check)
    }

    fn build<E: From<Error>>(
        bytes: Bytes,
        check: impl FnOnce(&Header, usize) -> Result<(), E>,
    ) -> Result<Self, E> {
        let header = Header::parse(bytes.as_slice())?;
        check(&header, bytes.as_slice().len())?;
        let count = usize::try_from(header.section_count.get()).map_err(|_| Error::TooSmall(0))?;
        let sections = parse_sections(bytes.as_slice(), count)?;
        Ok(Container {
            bytes,
            header,
            sections,
        })
    }

    pub fn header(&self) -> &Header {
        &self.header
    }

    pub fn bytes(&self) -> &[u8] {
        self.bytes.as_slice()
    }

    pub fn sections(&self) -> &[SectionEntry] {
        &self.sections
    }

    /// 分节在文件里的字节范围；构造时已校验在界内。
    pub fn section_range(&self, tag: Tag) -> Option<Range<usize>> {
        let entry = self.sections.iter().find(|entry| entry.tag == tag)?;
        let start = usize::try_from(entry.offset.get()).ok()?;
        let len = usize::try_from(entry.len.get()).ok()?;
        Some(start..start + len)
    }

    pub fn section(&self, tag: Tag) -> Option<&[u8]> {
        self.section_range(tag).map(|range| &self.bytes()[range])
    }

    pub fn require(&self, tag: Tag) -> Result<&[u8], Error> {
        self.section(tag).ok_or(Error::MissingSection(tag))
    }
}

fn parse_sections(data: &[u8], count: usize) -> Result<Vec<SectionEntry>, Error> {
    let table_len = count
        .checked_mul(SECTION_ENTRY_LEN)
        .ok_or(Error::TooSmall(data.len()))?;
    let table_end = HEADER_LEN
        .checked_add(table_len)
        .ok_or(Error::TooSmall(data.len()))?;
    let table = data
        .get(HEADER_LEN..table_end)
        .ok_or(Error::TooSmall(data.len()))?;
    let entries =
        <[SectionEntry]>::ref_from_bytes(table).map_err(|_| Error::TooSmall(data.len()))?;
    for entry in entries {
        validate_entry(entry, data.len(), table_end)?;
    }
    Ok(entries.to_vec())
}

fn validate_entry(entry: &SectionEntry, file_len: usize, table_end: usize) -> Result<(), Error> {
    let out_of_bounds = Error::SectionOutOfBounds(entry.tag);
    let start =
        usize::try_from(entry.offset.get()).map_err(|_| Error::SectionOutOfBounds(entry.tag))?;
    let len = usize::try_from(entry.len.get()).map_err(|_| Error::SectionOutOfBounds(entry.tag))?;
    let end = start.checked_add(len).ok_or(out_of_bounds)?;
    if start < table_end || end > file_len {
        return Err(Error::SectionOutOfBounds(entry.tag));
    }
    if start % ALIGN != 0 {
        return Err(Error::Misaligned(entry.tag));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use zerocopy::IntoBytes;

    /// 手工拼一个文件：Header + 分节表 + 从 `body_at` 开始的正文。
    fn buffer(entries: &[(Tag, u64, u64)], body: &[u8], body_at: usize) -> Vec<u8> {
        let header = Header::new(Kind::Base, entries.len() as u32, 1, 2);
        let mut out = header.as_bytes().to_vec();
        for (tag, offset, len) in entries {
            out.extend_from_slice(SectionEntry::new(*tag, *offset, *len).as_bytes());
        }
        out.resize(body_at, 0);
        out.extend_from_slice(body);
        out
    }

    #[test]
    fn reads_section_by_tag() {
        let container = Container::from_vec(buffer(&[(*b"TEST", 56, 5)], b"hello", 56)).unwrap();
        assert_eq!(container.section(*b"TEST"), Some(&b"hello"[..]));
        assert_eq!(container.section_range(*b"TEST"), Some(56..61));
        assert_eq!(container.header().build_id.get(), 1);
        assert_eq!(container.sections().len(), 1);
        assert_eq!(container.section(*b"NOPE"), None);
        assert!(matches!(
            container.require(*b"NOPE"),
            Err(Error::MissingSection(_))
        ));
    }

    #[test]
    fn rejects_section_past_end_of_file() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 56, 50)], b"hello", 56));
        assert!(matches!(result, Err(Error::SectionOutOfBounds(tag)) if &tag == b"TEST"));
    }

    #[test]
    fn rejects_section_overlapping_table() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 32, 8)], b"hello", 56));
        assert!(matches!(result, Err(Error::SectionOutOfBounds(_))));
    }

    #[test]
    fn rejects_misaligned_section() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 60, 1)], b"hellohello", 56));
        assert!(matches!(result, Err(Error::Misaligned(_))));
    }

    #[test]
    fn rejects_truncated_section_table() {
        let mut bytes = buffer(&[(*b"TEST", 56, 5)], b"hello", 56);
        bytes[12..16].copy_from_slice(&2u32.to_le_bytes()); // section_count 在偏移 12；改成 2，但表只有一条
        bytes.truncate(61);
        assert!(matches!(
            Container::from_vec(bytes),
            Err(Error::TooSmall(_))
        ));
    }

    #[test]
    fn rejects_huge_section_count_without_panicking() {
        // `section_count` 接近 u32::MAX：`count * SECTION_ENTRY_LEN` 在 32 位 usize
        // 上会溢出，必须返回 Err 而不是 panic 或静默 wrap 出一个错误的 table_end。
        let mut bytes = buffer(&[(*b"TEST", 56, 5)], b"hello", 56);
        bytes[12..16].copy_from_slice(&(u32::MAX - 1).to_le_bytes()); // section_count 偏移 12
        assert!(matches!(
            Container::from_vec(bytes),
            Err(Error::TooSmall(_))
        ));
    }

    #[test]
    fn opens_file_with_mmap() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("t.lx");
        std::fs::write(&path, buffer(&[(*b"TEST", 56, 5)], b"hello", 56)).unwrap();
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"TEST"), Some(&b"hello"[..]));
    }

    #[test]
    fn open_reports_io_error() {
        assert!(matches!(
            Container::open(std::path::Path::new("/nonexistent/x.lx")),
            Err(Error::Io(_))
        ));
    }
}
