//! `Table<T>`：定长记录的切片视图。
use std::ops::{Deref, Range};
use std::sync::Arc;

use zerocopy::{FromBytes, Immutable, KnownLayout, Unaligned};

use crate::container::Container;
use crate::error::{Error, Tag};

/// 公开的门面：内部后端（`Owned`/`Mapped`）不对外暴露，安全代码无法绕过
/// `mapped` 的长度校验直接构造出一个长度不是元素整数倍的 `Mapped`。
pub struct Table<T>(TableInner<T>);

enum TableInner<T> {
    Owned(Vec<T>),
    Mapped {
        container: Arc<Container>,
        range: Range<usize>,
    },
}

impl<T: FromBytes + Immutable + KnownLayout + Unaligned> Table<T> {
    pub fn owned(items: Vec<T>) -> Table<T> {
        Table(TableInner::Owned(items))
    }

    /// 校验分节长度是元素大小的整数倍；之后 `as_slice` 不会失败。
    pub fn mapped(container: Arc<Container>, tag: Tag) -> Result<Table<T>, Error> {
        let range = container
            .section_range(tag)
            .ok_or(Error::MissingSection(tag))?;
        let elem = std::mem::size_of::<T>();
        if elem == 0 || range.len() % elem != 0 {
            return Err(Error::BadTableSize {
                tag,
                len: range.len(),
                elem,
            });
        }
        Ok(Table(TableInner::Mapped { container, range }))
    }

    pub fn as_slice(&self) -> &[T] {
        match &self.0 {
            TableInner::Owned(items) => items,
            // 构造时已校验长度，且 T 无对齐要求，转换不可能失败；空切片只是类型上的兜底。
            TableInner::Mapped { container, range } => {
                <[T]>::ref_from_bytes(&container.bytes()[range.clone()]).unwrap_or(&[])
            }
        }
    }
}

impl<T: FromBytes + Immutable + KnownLayout + Unaligned> Deref for Table<T> {
    type Target = [T];

    fn deref(&self) -> &[T] {
        self.as_slice()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use crate::le::U32;
    use crate::writer::Writer;
    use zerocopy::IntoBytes;

    fn container_with(tag: Tag, bytes: Vec<u8>) -> Arc<Container> {
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_bytes(tag, bytes);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    #[test]
    fn owned_and_mapped_agree() {
        let values = vec![U32::new(1), U32::new(2), U32::new(3)];
        let container = container_with(*b"NUMS", values.as_bytes().to_vec());
        let mapped = Table::<U32>::mapped(container, *b"NUMS").unwrap();
        let owned = Table::owned(values);
        assert_eq!(&*owned, &*mapped);
        assert_eq!(mapped.len(), 3);
        assert_eq!(mapped[1].get(), 2);
    }

    #[test]
    fn rejects_size_not_multiple_of_element() {
        let container = container_with(*b"NUMS", vec![0; 5]);
        let result = Table::<U32>::mapped(container, *b"NUMS");
        assert!(matches!(
            result,
            Err(Error::BadTableSize {
                len: 5,
                elem: 4,
                ..
            })
        ));
    }

    #[test]
    fn rejects_missing_section() {
        let container = container_with(*b"NUMS", vec![0; 4]);
        assert!(matches!(
            Table::<U32>::mapped(container, *b"NOPE"),
            Err(Error::MissingSection(_))
        ));
    }

    #[test]
    fn empty_section_is_empty_table() {
        let container = container_with(*b"NUMS", Vec::new());
        assert!(
            Table::<U32>::mapped(container, *b"NUMS")
                .unwrap()
                .is_empty()
        );
    }
}
