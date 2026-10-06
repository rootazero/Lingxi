//! 容器层错误。加载路径全部返回 `Result`；按键路径不经过这里。

/// 分节标签，四个 ASCII 字节。
pub type Tag = [u8; 4];

fn tag_display(tag: &Tag) -> String {
    String::from_utf8_lossy(tag).into_owned()
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("bad magic; not a .lx file")]
    BadMagic,
    #[error("unsupported format version {0}")]
    UnsupportedVersion(u16),
    #[error("unknown container kind {0}")]
    UnknownKind(u16),
    #[error("file too small: {0} bytes")]
    TooSmall(usize),
    #[error("section {} lies outside the file", tag_display(.0))]
    SectionOutOfBounds(Tag),
    #[error("section {} is not 8-byte aligned", tag_display(.0))]
    Misaligned(Tag),
    #[error("section {} missing", tag_display(.0))]
    MissingSection(Tag),
    #[error("section {} has {len} bytes, not a multiple of {elem}", tag_display(.tag))]
    BadTableSize { tag: Tag, len: usize, elem: usize },
    #[error("section {} is not valid UTF-8", tag_display(.0))]
    BadUtf8(Tag),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bad_magic_display() {
        assert_eq!(Error::BadMagic.to_string(), "bad magic; not a .lx file");
    }

    #[test]
    fn unsupported_version_display_includes_value() {
        let msg = Error::UnsupportedVersion(7).to_string();
        assert!(msg.contains('7'), "{msg}");
        assert!(msg.contains("version"), "{msg}");
    }

    #[test]
    fn unknown_kind_display_includes_value() {
        let msg = Error::UnknownKind(9).to_string();
        assert!(msg.contains('9'), "{msg}");
        assert!(msg.contains("kind"), "{msg}");
    }

    #[test]
    fn too_small_display_includes_byte_count() {
        let msg = Error::TooSmall(3).to_string();
        assert!(msg.contains('3'), "{msg}");
        assert!(msg.contains("small"), "{msg}");
    }

    #[test]
    fn section_out_of_bounds_display_includes_tag() {
        let msg = Error::SectionOutOfBounds(*b"TEST").to_string();
        assert!(msg.contains("TEST"), "{msg}");
        assert!(msg.contains("outside"), "{msg}");
    }

    #[test]
    fn misaligned_display_includes_tag() {
        let msg = Error::Misaligned(*b"TEST").to_string();
        assert!(msg.contains("TEST"), "{msg}");
        assert!(msg.contains("aligned"), "{msg}");
    }

    #[test]
    fn missing_section_display_includes_tag() {
        let msg = Error::MissingSection(*b"TEST").to_string();
        assert!(msg.contains("TEST"), "{msg}");
        assert!(msg.contains("missing"), "{msg}");
    }

    #[test]
    fn bad_table_size_display_includes_all_fields() {
        let msg = Error::BadTableSize {
            tag: *b"TEST",
            len: 10,
            elem: 3,
        }
        .to_string();
        assert!(msg.contains("TEST"), "{msg}");
        assert!(msg.contains("10"), "{msg}");
        assert!(msg.contains('3'), "{msg}");
    }

    #[test]
    fn bad_utf8_display_includes_tag() {
        let msg = Error::BadUtf8(*b"TEST").to_string();
        assert!(msg.contains("TEST"), "{msg}");
        assert!(msg.contains("UTF-8"), "{msg}");
    }

    #[test]
    fn io_display_wraps_inner_error() {
        let io_err = std::io::Error::other("disk exploded");
        let msg = Error::from(io_err).to_string();
        assert!(msg.contains("io:"), "{msg}");
        assert!(msg.contains("disk exploded"), "{msg}");
    }

    #[test]
    fn tag_display_handles_non_utf8_bytes() {
        // 非法 UTF-8 字节也不应 panic，走 lossy 转换。
        let msg = Error::MissingSection([0xff, 0xfe, b'A', b'B']).to_string();
        assert!(msg.contains("missing"), "{msg}");
    }
}
