//! 磁盘记录。Successor 6 字节无填充；`BOFF` 是 U32 数组，长度 = 词数 + 1。
use format::Tag;
use format::le::{U16, U32, U64};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub const TAG_BOFF: Tag = *b"BOFF";
pub const TAG_BSUC: Tag = *b"BSUC";
pub const TAG_SSUC: Tag = *b"SSUC";
pub const TAG_CHST: Tag = *b"CHST";
pub const TAG_CHSI: Tag = *b"CHSI";
pub const TAG_CHBI: Tag = *b"CHBI";
pub const TAG_CHBH: Tag = *b"CHBH";
pub const TAG_CHTR: Tag = *b"CHTR";
pub const TAG_CHTO: Tag = *b"CHTO";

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
pub struct CharStart {
    pub codepoint: U32,
    pub backoff_q: U16,
}

const _: () = assert!(std::mem::size_of::<CharStart>() == 6);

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
pub struct CharPair {
    pub previous: U32,
    pub next: U32,
    pub backoff_q: U16,
}

const _: () = assert!(std::mem::size_of::<CharPair>() == 10);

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
pub struct CharTriple {
    pub key: U64,
    pub backoff_q: U16,
}

const _: () = assert!(std::mem::size_of::<CharTriple>() == 10);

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
pub struct Successor {
    pub next: U32,
    pub logp_q: U16,
}

const _: () = assert!(std::mem::size_of::<Successor>() == 6);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn successor_is_six_bytes_little_endian() {
        let s = Successor {
            next: U32::new(0x0102_0304),
            logp_q: U16::new(0x0506),
        };
        assert_eq!(s.as_bytes(), &[0x04, 0x03, 0x02, 0x01, 0x06, 0x05]);
    }
}
