//! 32 字节文件头。
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

use crate::error::Error;
use crate::layout::kind::Kind;
use crate::le::{U16, U32, U64};

pub const MAGIC: [u8; 8] = *b"LINGXI\0\0";
pub const FORMAT_VERSION: u16 = 1;
pub const HEADER_LEN: usize = 32;

#[derive(
    FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, PartialEq, Eq,
)]
#[repr(C)]
pub struct Header {
    pub magic: [u8; 8],
    pub version: U16,
    pub kind: U16,
    pub section_count: U32,
    pub build_id: U64,
    /// `lingxi-pinyin` 静态音节表的 FNV-1a 哈希；不匹配的文件拒绝加载。
    pub syllable_hash: U64,
}

const _: () = assert!(std::mem::size_of::<Header>() == HEADER_LEN);

impl Header {
    pub fn new(kind: Kind, section_count: u32, build_id: u64, syllable_hash: u64) -> Header {
        Header {
            magic: MAGIC,
            version: U16::new(FORMAT_VERSION),
            kind: U16::new(kind.as_u16()),
            section_count: U32::new(section_count),
            build_id: U64::new(build_id),
            syllable_hash: U64::new(syllable_hash),
        }
    }

    /// 从文件开头解析并校验魔数、版本、种类；返回 32 字节的拷贝。
    pub fn parse(bytes: &[u8]) -> Result<Header, Error> {
        let head = bytes
            .get(..HEADER_LEN)
            .ok_or(Error::TooSmall(bytes.len()))?;
        let header = Header::read_from_bytes(head).map_err(|_| Error::TooSmall(bytes.len()))?;
        if header.magic != MAGIC {
            return Err(Error::BadMagic);
        }
        let version = header.version.get();
        if version != FORMAT_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = header.kind.get();
        Kind::from_u16(kind).ok_or(Error::UnknownKind(kind))?;
        Ok(header)
    }

    /// 只在 `parse` 或 `new` 之后调用，种类必然合法；兜底值不会被触达。
    pub fn kind(&self) -> Kind {
        Kind::from_u16(self.kind.get()).unwrap_or(Kind::Base)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zerocopy::IntoBytes;

    #[test]
    fn header_is_32_bytes() {
        assert_eq!(std::mem::size_of::<Header>(), HEADER_LEN);
    }

    #[test]
    fn round_trips() {
        let header = Header::new(Kind::Base, 3, 7, 9);
        let parsed = Header::parse(header.as_bytes()).unwrap();
        assert_eq!(parsed, header);
        assert_eq!(parsed.kind(), Kind::Base);
        assert_eq!(parsed.section_count.get(), 3);
        assert_eq!(parsed.build_id.get(), 7);
        assert_eq!(parsed.syllable_hash.get(), 9);
    }

    #[test]
    fn rejects_bad_magic() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.magic = *b"NOTLINGX";
        assert!(matches!(
            Header::parse(header.as_bytes()),
            Err(Error::BadMagic)
        ));
    }

    #[test]
    fn rejects_unknown_version() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.version = U16::new(2);
        assert!(matches!(
            Header::parse(header.as_bytes()),
            Err(Error::UnsupportedVersion(2))
        ));
    }

    #[test]
    fn rejects_unknown_kind() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.kind = U16::new(9);
        assert!(matches!(
            Header::parse(header.as_bytes()),
            Err(Error::UnknownKind(9))
        ));
        header.kind = U16::new(2);
        assert!(matches!(
            Header::parse(header.as_bytes()),
            Err(Error::UnknownKind(2))
        ));
    }

    #[test]
    fn rejects_short_input() {
        assert!(matches!(
            Header::parse(&[0u8; 10]),
            Err(Error::TooSmall(10))
        ));
    }
}
