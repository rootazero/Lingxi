//! 基础数据。计划 3 加语言模型字段；引擎一次只持有一份，宿主换数据时重建引擎。
use std::path::Path;

use lingxi_dict::Dictionary;

use crate::error::Error;

pub struct Base {
    pub dict: Dictionary,
}

impl Base {
    pub fn from_tsv(src: &str) -> Result<Base, Error> {
        Ok(Base {
            dict: Dictionary::parse_tsv(src)?,
        })
    }

    pub fn from_dictionary(dict: Dictionary) -> Base {
        Base { dict }
    }

    /// `.tsv` 解析进内存；其他扩展名按 `.lx` mmap 打开。
    pub fn open(path: &Path) -> Result<Base, Error> {
        let is_tsv = path.extension().and_then(|ext| ext.to_str()) == Some("tsv");
        if is_tsv {
            let src = std::fs::read_to_string(path)?;
            return Base::from_tsv(&src);
        }
        Ok(Base {
            dict: Dictionary::open(path)?,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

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
}
