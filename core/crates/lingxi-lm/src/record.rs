//! 磁盘记录。Successor 6 字节无填充；`BOFF` 是 U32 数组，长度 = 词数 + 1。
use lingxi_format::Tag;
use lingxi_format::le::{U16, U32};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub const TAG_BOFF: Tag = *b"BOFF";
pub const TAG_BSUC: Tag = *b"BSUC";
pub const TAG_SSUC: Tag = *b"SSUC";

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
