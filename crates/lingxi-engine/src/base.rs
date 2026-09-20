//! 基础数据：词库，加可选的语言模型。引擎一次只持有一份，宿主换数据时重建引擎。
//! 语言模型在此加载后参与整句转换打分；无语言模型时引擎按一元链退化。
use std::path::Path;
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::Container;
use lingxi_lm::{LanguageModel, TAG_BOFF};

use crate::error::Error;

pub struct Base {
    pub dict: Dictionary,
    pub lm: Option<LanguageModel>,
}

impl Base {
    pub fn from_tsv(src: &str) -> Result<Base, Error> {
        Ok(Base::from_dictionary(Dictionary::parse_tsv(src)?))
    }

    pub fn from_dictionary(dict: Dictionary) -> Base {
        Base { dict, lm: None }
    }

    /// `.tsv` 解析进内存；其他扩展名按 `.lx` mmap 打开，有 `BOFF` 节就装上语言模型。
    pub fn open(path: &Path) -> Result<Base, Error> {
        let is_tsv = path.extension().and_then(|ext| ext.to_str()) == Some("tsv");
        if is_tsv {
            let src = std::fs::read_to_string(path)?;
            return Base::from_tsv(&src);
        }
        let container = Arc::new(Container::open(path).map_err(lingxi_dict::Error::from)?);
        let dict = Dictionary::from_container(Arc::clone(&container))?;
        let lm = if container.section(TAG_BOFF).is_some() {
            let lm = LanguageModel::from_container(container)?;
            if lm.word_count() != dict.len() {
                return Err(Error::LmWordCount {
                    lm: lm.word_count(),
                    dict: dict.len(),
                });
            }
            Some(lm)
        } else {
            None
        };
        Ok(Base { dict, lm })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_format::{Kind, Writer};
    use lingxi_lm::LmTables;
    use lingxi_pinyin::TABLE_HASH;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn lx_with_lm(dir: &Path, rows: usize) -> std::path::PathBuf {
        let dict = Base::from_tsv(SAMPLE).unwrap().dict;
        let tables = LmTables::from_rows(vec![Vec::new(); rows], Vec::new()).unwrap();
        let mut writer = Writer::new(Kind::Base, 7, TABLE_HASH);
        dict.write(&mut writer);
        tables.write(&mut writer);
        let path = dir.join("with-lm.lx");
        writer.write_to(&path).unwrap();
        path
    }

    #[test]
    fn loads_tsv_from_str() {
        assert_eq!(Base::from_tsv(SAMPLE).unwrap().dict.len(), 44);
    }

    #[test]
    fn opens_tsv_and_lx_by_extension() {
        let dir = tempfile::tempdir().unwrap();
        let tsv = dir.path().join("d.tsv");
        std::fs::write(&tsv, SAMPLE).unwrap();
        assert_eq!(Base::open(&tsv).unwrap().dict.len(), 44);

        let lx = dir.path().join("d.lx");
        Base::from_tsv(SAMPLE).unwrap().dict.save(&lx, 1).unwrap();
        assert_eq!(Base::open(&lx).unwrap().dict.len(), 44);
    }

    #[test]
    fn missing_files_are_errors() {
        assert!(matches!(
            Base::open(Path::new("/nonexistent/d.tsv")),
            Err(Error::Io(_))
        ));
        assert!(matches!(
            Base::open(Path::new("/nonexistent/d.lx")),
            Err(Error::Dict(_))
        ));
    }

    #[test]
    fn lx_without_lm_sections_has_no_model() {
        let dir = tempfile::tempdir().unwrap();
        let lx = dir.path().join("d.lx");
        Base::from_tsv(SAMPLE).unwrap().dict.save(&lx, 1).unwrap();
        let base = Base::open(&lx).unwrap();
        assert!(base.lm.is_none());
        assert!(Base::from_tsv(SAMPLE).unwrap().lm.is_none());
    }

    #[test]
    fn lx_with_lm_sections_loads_model() {
        let dir = tempfile::tempdir().unwrap();
        let base = Base::open(&lx_with_lm(dir.path(), 44)).unwrap();
        assert_eq!(base.lm.as_ref().map(|lm| lm.word_count()), Some(44));
    }

    #[test]
    fn lm_word_count_must_match_dictionary() {
        let dir = tempfile::tempdir().unwrap();
        assert!(matches!(
            Base::open(&lx_with_lm(dir.path(), 3)),
            Err(Error::LmWordCount { lm: 3, dict: 44 })
        ));
    }
}
