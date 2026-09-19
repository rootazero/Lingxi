//! 词库与 `.lx` 容器的互转。打开时校验音节表哈希，不一致直接拒绝。
use std::path::Path;
use std::sync::Arc;

use lingxi_format::{Container, Kind, Table, Text, Writer};
use lingxi_pinyin::{TABLE_HASH, table_text};

use crate::dictionary::Dictionary;
use crate::error::Error;
use crate::record::{TAG_KEYS, TAG_KIDX, TAG_SLOT, TAG_SYLL, TAG_TEXT};

impl Dictionary {
    /// 把五个词库分节写进 `writer`；调用方决定 Header 里的构建 id 与哈希。
    pub fn write(&self, writer: &mut Writer) {
        writer
            .add_text(TAG_SYLL, &table_text())
            .add_table(TAG_KEYS, &self.keys)
            .add_table(TAG_KIDX, &self.index)
            .add_table(TAG_SLOT, &self.slots)
            .add_text(TAG_TEXT, &self.text);
    }

    pub fn to_lx_bytes(&self, build_id: u64) -> Vec<u8> {
        let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
        self.write(&mut writer);
        writer.finish()
    }

    pub fn from_container(container: Arc<Container>) -> Result<Dictionary, Error> {
        let file = container.header().syllable_hash.get();
        if file != TABLE_HASH {
            return Err(Error::SyllableTableMismatch {
                file,
                engine: TABLE_HASH,
            });
        }
        let kind = container.header().kind();
        if kind != Kind::Base {
            return Err(Error::WrongKind(kind.as_u16()));
        }
        Ok(Dictionary {
            keys: Table::mapped(Arc::clone(&container), TAG_KEYS)?,
            index: Table::mapped(Arc::clone(&container), TAG_KIDX)?,
            slots: Table::mapped(Arc::clone(&container), TAG_SLOT)?,
            text: Text::mapped(container, TAG_TEXT)?,
        })
    }

    pub fn open(path: &Path) -> Result<Dictionary, Error> {
        Dictionary::from_container(Arc::new(Container::open(path)?))
    }

    pub fn save(&self, path: &Path, build_id: u64) -> Result<(), Error> {
        let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
        self.write(&mut writer);
        writer.write_to(path)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::record::WordId;
    use lingxi_pinyin::{SyllableSpec, prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn sample() -> Dictionary {
        Dictionary::parse_tsv(SAMPLE).unwrap()
    }

    fn texts(dict: &Dictionary, ids: &[WordId]) -> Vec<String> {
        ids.iter()
            .map(|&id| dict.text(id).unwrap().to_string())
            .collect()
    }

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    #[test]
    fn owned_and_mapped_lookups_agree() {
        let owned = sample();
        let container = Arc::new(Container::from_vec(owned.to_lx_bytes(7)).unwrap());
        assert_eq!(container.header().build_id.get(), 7);
        assert_eq!(container.section(TAG_SYLL), Some(table_text().as_bytes()));
        let mapped = Dictionary::from_container(container).unwrap();
        assert_eq!(mapped.len(), owned.len());
        for specs in [
            vec![exact("hao"), exact("de")],
            vec![range("x")],
            vec![exact("ni")],
            vec![range("h"), range("d")],
        ] {
            assert_eq!(
                texts(&mapped, &mapped.lookup(&specs)),
                texts(&owned, &owned.lookup(&specs))
            );
        }
        assert_eq!(mapped.logp(3), owned.logp(3));
    }

    #[test]
    fn save_then_open_with_mmap() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.lx");
        let owned = sample();
        owned.save(&path, 9).unwrap();
        let opened = Dictionary::open(&path).unwrap();
        assert_eq!(opened.len(), 44);
        assert_eq!(
            texts(&opened, &opened.lookup(&[exact("hao"), exact("de")])),
            vec!["好的", "好得"]
        );
    }

    #[test]
    fn rejects_foreign_syllable_table() {
        let mut writer = Writer::new(Kind::Base, 0, 12345);
        sample().write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        let result = Dictionary::from_container(container);
        assert!(matches!(
            result,
            Err(Error::SyllableTableMismatch { file: 12345, .. })
        ));
    }

    #[test]
    fn rejects_non_base_kind() {
        let mut writer = Writer::new(Kind::Learning, 0, TABLE_HASH);
        sample().write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        let result = Dictionary::from_container(container);
        assert!(matches!(result, Err(Error::WrongKind(2))));
    }

    #[test]
    fn rejects_missing_sections() {
        let container =
            Arc::new(Container::from_vec(Writer::new(Kind::Base, 0, TABLE_HASH).finish()).unwrap());
        let result = Dictionary::from_container(container);
        assert!(matches!(
            result,
            Err(Error::Format(lingxi_format::Error::MissingSection(_)))
        ));
    }

    #[test]
    fn open_missing_file_is_io_error() {
        let result = Dictionary::open(Path::new("/nonexistent/x.lx"));
        assert!(matches!(
            result,
            Err(Error::Format(lingxi_format::Error::Io(_)))
        ));
    }
}
