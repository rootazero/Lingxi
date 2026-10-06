//! `Text`：UTF-8 arena 的 `str` 视图。Mapped 只在构造时校验一次，之后免检。
use std::ops::{Deref, Range};
use std::sync::Arc;

use crate::container::Container;
use crate::error::{Error, Tag};

/// 公开的门面：内部后端（`Owned`/`Mapped`）不对外暴露，安全代码无法绕过
/// `mapped` 的 UTF-8 校验直接构造出一个未经校验的 `Mapped`。
pub struct Text(TextInner);

enum TextInner {
    Owned(String),
    Mapped {
        container: Arc<Container>,
        range: Range<usize>,
    },
}

impl Text {
    pub fn owned(text: String) -> Text {
        Text(TextInner::Owned(text))
    }

    pub fn mapped(container: Arc<Container>, tag: Tag) -> Result<Text, Error> {
        let range = container
            .section_range(tag)
            .ok_or(Error::MissingSection(tag))?;
        std::str::from_utf8(&container.bytes()[range.clone()]).map_err(|_| Error::BadUtf8(tag))?;
        Ok(Text(TextInner::Mapped { container, range }))
    }

    pub fn as_str(&self) -> &str {
        match &self.0 {
            TextInner::Owned(text) => text,
            TextInner::Mapped { container, range } => {
                let bytes = &container.bytes()[range.clone()];
                // SAFETY: `TextInner::Mapped` 是私有变体，唯一的构造入口是
                // `Text::mapped`，它已经对 `container.bytes()[range]` 整体做过一次
                // UTF-8 校验才把值存进去；外部代码没有办法绕过这个校验直接拿到一个
                // `TextInner::Mapped`。`Container` 一旦构造完成就不可变——mmap 以只读
                // 方式打开，`.lx` 文件也只整体替换（写临时文件再 rename），从不就地
                // 修改（container.rs 的 `Container::open`）——所以 `range` 处的字节
                // 与校验时完全一致，`from_utf8_unchecked` 不会读到非法 UTF-8。
                unsafe { std::str::from_utf8_unchecked(bytes) }
            }
        }
    }
}

impl Deref for Text {
    type Target = str;

    fn deref(&self) -> &str {
        self.as_str()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use crate::writer::Writer;

    fn container_with(tag: Tag, bytes: Vec<u8>) -> Arc<Container> {
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_bytes(tag, bytes);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    #[test]
    fn mapped_text_reads_back() {
        let container = container_with(*b"TEXT", "你好，lingxi".as_bytes().to_vec());
        let text = Text::mapped(container, *b"TEXT").unwrap();
        assert_eq!(&*text, "你好，lingxi");
        assert_eq!(text.get(0..6), Some("你好"));
    }

    #[test]
    fn owned_text_derefs() {
        assert_eq!(&*Text::owned("abc".to_string()), "abc");
    }

    #[test]
    fn rejects_invalid_utf8() {
        let container = container_with(*b"TEXT", vec![0xff, 0xfe]);
        assert!(matches!(
            Text::mapped(container, *b"TEXT"),
            Err(Error::BadUtf8(_))
        ));
    }

    #[test]
    fn rejects_missing_section() {
        let container = container_with(*b"TEXT", Vec::new());
        assert!(matches!(
            Text::mapped(container, *b"NOPE"),
            Err(Error::MissingSection(_))
        ));
    }
}
