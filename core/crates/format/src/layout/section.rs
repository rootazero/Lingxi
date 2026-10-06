//! 分节表条目：24 字节，正文偏移 8 字节对齐。
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

use crate::error::Tag;
use crate::le::U64;

pub const SECTION_ENTRY_LEN: usize = 24;
pub const ALIGN: usize = 8;

#[derive(
    FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, PartialEq, Eq,
)]
#[repr(C)]
pub struct SectionEntry {
    pub tag: Tag,
    pub reserved: [u8; 4],
    pub offset: U64,
    pub len: U64,
}

const _: () = assert!(std::mem::size_of::<SectionEntry>() == SECTION_ENTRY_LEN);

impl SectionEntry {
    pub fn new(tag: Tag, offset: u64, len: u64) -> SectionEntry {
        SectionEntry {
            tag,
            reserved: [0; 4],
            offset: U64::new(offset),
            len: U64::new(len),
        }
    }
}
