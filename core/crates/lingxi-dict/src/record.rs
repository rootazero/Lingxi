//! 磁盘记录。KeyIndex 11 字节、Slot 8 字节，均无填充；槽下标即词 id。
use lingxi_format::Tag;
use lingxi_format::le::{U16, U32};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub type WordId = u32;
pub const MAX_SYLLABLES: usize = 8;
pub const MAX_TEXT_BYTES: usize = 255;

/// `Slot.flags` bit0：读音由字表推得（如无注音的条目）。
pub const FLAG_INFERRED: u8 = 0b01;
/// `Slot.flags` bit1：推音时含多音字且未被短语表覆盖。
pub const FLAG_AMBIGUOUS: u8 = 0b10;

pub const TAG_SYLL: Tag = *b"SYLL";
pub const TAG_KEYS: Tag = *b"KEYS";
pub const TAG_KIDX: Tag = *b"KIDX";
pub const TAG_SLOT: Tag = *b"SLOT";
pub const TAG_TEXT: Tag = *b"TEXT";

#[derive(
    FromBytes,
    IntoBytes,
    Immutable,
    KnownLayout,
    Unaligned,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
)]
#[repr(C)]
pub struct KeyIndex {
    pub key_off: U32,
    pub key_len: u8,
    pub first_slot: U32,
    pub slot_count: U16,
}

#[derive(
    FromBytes,
    IntoBytes,
    Immutable,
    KnownLayout,
    Unaligned,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
)]
#[repr(C)]
pub struct Slot {
    pub text_off: U32,
    pub text_len: u8,
    pub flags: u8,
    pub logp_q: U16,
}

const _: () = assert!(std::mem::size_of::<KeyIndex>() == 11);
const _: () = assert!(std::mem::size_of::<Slot>() == 8);
