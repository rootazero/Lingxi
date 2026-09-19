//! `Text`：UTF-8 arena 的 `str` 视图。Mapped 只在构造时校验一次，之后免检。
use std::ops::{Deref, Range};
use std::sync::Arc;

use crate::container::Container;
use crate::error::{Error, Tag};

pub enum Text {
    Owned(String),
    Mapped {
        container: Arc<Container>,
        range: Range<usize>,
    },
}

impl Text {
    pub fn owned(text: String) -> Text {
        Text::Owned(text)
    }

    pub fn mapped(container: Arc<Container>, tag: Tag) -> Result<Text, Error> {
        let range = container
            .section_range(tag)
            .ok_or(Error::MissingSection(tag))?;
        std::str::from_utf8(&container.bytes()[range.clone()]).map_err(|_| Error::BadUtf8(tag))?;
        Ok(Text::Mapped { container, range })
    }

    pub fn as_str(&self) -> &str {
        match self {
            Text::Owned(text) => text,
            Text::Mapped { container, range } => {
                let bytes = &container.bytes()[range.clone()];
                // SAFETY: `mapped` 构造时已整体校验过 UTF-8；映射只读，数据文件只整体替换、
                // 从不就地修改，所以内容与校验时一致。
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
