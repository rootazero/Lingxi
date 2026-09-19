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
