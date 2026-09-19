//! 把内存里的分节打包成 `.lx` 字节：Header、分节表、8 字节对齐的正文。
use std::path::Path;

use zerocopy::{Immutable, IntoBytes};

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

    pub fn write_to(&self, path: &Path) -> Result<(), Error> {
        std::fs::write(path, self.finish())?;
        Ok(())
    }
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
}
