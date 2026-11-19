//! 基础数据：词库，加可选的领域词典与语言模型。引擎一次只持有一份，宿主换数据时重建引擎。
//! 语言模型在此加载后参与整句转换打分；无语言模型时引擎按一元链退化。
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use dict::{Dictionary, LexiconKind, LexiconSnapshot};
use format::Container;
use lm::{LanguageModel, TAG_BOFF};

use crate::emoji::{EmojiIndex, EmojiResourceError};
use crate::english::EnglishIndex;
use crate::error::Error;

pub struct Base {
    pub dict: Dictionary,
    /// 可选领域词典（独立 `domain.lx`，`max_entries=0` / `max_successors=0`）：
    /// 只贡献词条，不装语言模型；词 id 由 `Lexicon` 打 [`crate::lexicon::DOMAIN_WORD_TAG`]。
    pub domain: Option<Dictionary>,
    pub lm: Option<LanguageModel>,
    /// Optional immutable exact English resource. A failed host load is represented by
    /// an empty index and therefore never affects the Chinese dictionary path.
    pub english: Option<EnglishIndex>,
    /// Optional immutable exact emoji annotation resource.
    pub emoji: Option<EmojiIndex>,
    pub(crate) emoji_error: Option<EmojiResourceError>,
}

impl Base {
    pub fn from_tsv(src: &str) -> Result<Base, Error> {
        Ok(Base::from_dictionary(Dictionary::parse_tsv(src)?))
    }

    pub fn from_dictionary(dict: Dictionary) -> Base {
        Base {
            dict,
            domain: None,
            lm: None,
            english: None,
            emoji: None,
            emoji_error: None,
        }
    }

    /// 挂上领域词典；链式调用保持 `from_dictionary` / `from_tsv` 的既有签名。
    pub fn with_domain(mut self, domain: Dictionary) -> Base {
        self.domain = Some(domain);
        self
    }

    /// Attach the already parsed English index used by exact candidate assembly.
    pub fn with_english(mut self, english: EnglishIndex) -> Base {
        self.english = Some(english);
        self
    }

    /// Attach an English resource using its fail-closed loader.
    pub fn with_english_path(mut self, path: &Path) -> Base {
        self.english = Some(EnglishIndex::open(path));
        self
    }

    /// The emoji load/parse error, if the resource failed closed.
    pub fn emoji_error(&self) -> Option<&EmojiResourceError> {
        self.emoji_error.as_ref()
    }

    /// Attach an emoji resource using its fail-closed loader.
    pub fn with_emoji_path(mut self, path: &Path) -> Base {
        match fs::read(path)
            .map_err(|source| EmojiResourceError::Io {
                path: path.display().to_string(),
                source,
            })
            .and_then(|bytes| EmojiIndex::parse_bytes(&bytes))
        {
            Ok(emoji) => {
                self.emoji = Some(emoji);
                self.emoji_error = None;
            }
            Err(error) => {
                self.emoji = None;
                self.emoji_error = Some(error);
            }
        }
        self
    }

    /// Attach an already parsed immutable emoji index.
    pub fn with_emoji(mut self, emoji: EmojiIndex) -> Base {
        self.emoji = Some(emoji);
        self.emoji_error = None;
        self
    }

    /// Load one base and selected extensions, retaining diagnostics for optional extension failures.
    pub fn open_snapshot_with_diagnostics(
        root: &Path,
        snapshot: &LexiconSnapshot,
    ) -> Result<(Base, Vec<String>), Error> {
        let enabled: Vec<_> = snapshot.enabled().collect();
        let bases: Vec<_> = enabled
            .iter()
            .filter(|manifest| manifest.kind == LexiconKind::Base)
            .collect();
        if bases.is_empty() {
            return Err(Error::InvalidSnapshot(
                "exactly one base lexicon must be enabled",
            ));
        }
        if bases.len() > 1 {
            return Err(Error::InvalidSnapshot("multiple base lexicons are enabled"));
        }
        let base_manifest = bases[0];
        let explicit = snapshot.payload_path(&base_manifest.id).is_some();
        let path_for = |manifest: &dict::LexiconManifest| {
            snapshot
                .payload_path(&manifest.id)
                .map(Path::to_path_buf)
                .unwrap_or_else(|| manifest.data_path(&root.join(manifest.id.as_str())))
        };
        if !explicit {
            let domain_paths: Vec<_> = enabled
                .iter()
                .filter(|manifest| manifest.kind == LexiconKind::Domain)
                .map(|manifest| path_for(manifest))
                .collect();
            let domain_refs: Vec<&Path> = domain_paths.iter().map(PathBuf::as_path).collect();
            return Base::open_with_domains(&path_for(base_manifest), &domain_refs)
                .map(|base| (base, Vec::new()));
        }
        let path = path_for(base_manifest);
        let mut base = if snapshot.official_provenance(&base_manifest.id).is_some() {
            Base::open_lx_base(&path)?
        } else {
            Base::open_base(&path)?
        };
        let mut diagnostics = Vec::new();
        let dictionaries: Vec<_> = enabled
            .iter()
            .filter(|manifest| matches!(manifest.kind, LexiconKind::Domain | LexiconKind::User))
            .filter_map(|manifest| {
                let path = path_for(manifest);
                let official = snapshot.official_provenance(&manifest.id);
                if official.is_none() && path.extension().and_then(|ext| ext.to_str()) != Some("lx")
                {
                    return None;
                }
                match Dictionary::open(&path) {
                    Ok(dictionary) => Some(dictionary),
                    Err(error) => {
                        let id = official.map_or(manifest.id.as_str(), |p| p.resource_id.as_str());
                        diagnostics
                            .push(format!("{id}: failed to open extension payload: {error}"));
                        None
                    }
                }
            })
            .collect();
        if !dictionaries.is_empty() {
            base.domain = Some(Dictionary::merge(dictionaries)?);
        }
        Ok((base, diagnostics))
    }

    /// Load one base and the selected supported extensions from a catalog snapshot.
    pub fn open_snapshot(root: &Path, snapshot: &LexiconSnapshot) -> Result<Base, Error> {
        Self::open_snapshot_with_diagnostics(root, snapshot).map(|(base, _)| base)
    }

    /// `.tsv` 解析进内存；其他扩展名按 `.lx` mmap 打开，有 `BOFF` 节就装上语言模型。
    pub fn open(path: &Path) -> Result<Base, Error> {
        Base::open_with_domain(path, None)
    }

    /// 同时打开 base 与可选的多份领域词典。
    pub fn open_with_domains(path: &Path, domains: &[&Path]) -> Result<Base, Error> {
        let mut base = Base::open_base(path)?;
        if !domains.is_empty() {
            let dictionaries = domains
                .iter()
                .map(|domain_path| Dictionary::open(domain_path))
                .collect::<Result<Vec<_>, _>>()?;
            base.domain = Some(Dictionary::merge(dictionaries)?);
        }
        Ok(base)
    }

    /// 同时打开 base 与可选领域词典。
    ///
    /// 领域词典按普通 `Dictionary` 加载，**不**读 `BOFF`/`BSUC`/`SSUC`：它的产物用
    /// `--max-successors 0` 构建，不携带可用的转移统计，也不得伪装成 base 语言模型。
    pub fn open_with_domain(path: &Path, domain: Option<&Path>) -> Result<Base, Error> {
        let domains = domain.into_iter().collect::<Vec<_>>();
        Base::open_with_domains(path, &domains)
    }

    fn open_base(path: &Path) -> Result<Base, Error> {
        if path.extension().and_then(|ext| ext.to_str()) == Some("tsv") {
            use std::io::{BufRead, BufReader, Read};

            // Legacy path-only callers may supply either plain TSV or a published LX named *.tsv.
            let mut reader = BufReader::new(fs::File::open(path)?);
            if !reader.fill_buf()?.starts_with(&format::MAGIC) {
                let mut src = String::new();
                reader.read_to_string(&mut src)?;
                return Base::from_tsv(&src);
            }
        }
        Base::open_lx_base(path)
    }

    fn open_lx_base(path: &Path) -> Result<Base, Error> {
        let container = Arc::new(Container::open(path).map_err(dict::Error::from)?);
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
        Ok(Base {
            dict,
            domain: None,
            lm,
            english: None,
            emoji: None,
            emoji_error: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dict::Entry;
    use format::{Kind, Writer};
    use lm::LmTables;
    use pinyin::TABLE_HASH;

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
        assert_eq!(Base::from_tsv(SAMPLE).unwrap().dict.len(), 54);
    }

    #[test]
    fn loads_emoji_resource_fail_closed() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("emoji.tsv");
        std::fs::write(&path, "# lingxi-emoji-resource-v1 word emoji\nok\t👌\n").unwrap();
        let base = Base::from_tsv(SAMPLE).unwrap().with_emoji_path(&path);
        assert_eq!(
            base.emoji.as_ref().and_then(|index| index.lookup("ok")),
            Some("👌")
        );
        assert!(base.emoji_error().is_none());

        std::fs::write(&path, "# wrong\nok\t👌\n").unwrap();
        let base = Base::from_tsv(SAMPLE).unwrap().with_emoji_path(&path);
        assert!(base.emoji.is_none());
        assert!(matches!(
            base.emoji_error(),
            Some(EmojiResourceError::MissingHeader { .. })
        ));

        let base = Base::from_tsv(SAMPLE)
            .unwrap()
            .with_emoji_path(Path::new("/nonexistent/emoji.tsv"));
        assert!(base.emoji.is_none());
        assert!(matches!(
            base.emoji_error(),
            Some(EmojiResourceError::Io { .. })
        ));
    }

    #[test]
    fn opens_tsv_and_lx_by_extension() {
        let dir = tempfile::tempdir().unwrap();
        let tsv = dir.path().join("d.tsv");
        std::fs::write(&tsv, SAMPLE).unwrap();
        assert_eq!(Base::open(&tsv).unwrap().dict.len(), 54);

        let lx = dir.path().join("d.lx");
        Base::from_tsv(SAMPLE).unwrap().dict.save(&lx, 1).unwrap();
        assert_eq!(Base::open(&lx).unwrap().dict.len(), 54);

        // A pre-receipt host has only a path, even for a published LX named like a text file.
        std::fs::rename(lx, &tsv).unwrap();
        assert_eq!(Base::open(&tsv).unwrap().dict.len(), 54);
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
    fn opens_multiple_domain_dictionaries() {
        let dir = tempfile::tempdir().unwrap();
        let base_path = dir.path().join("base.lx");
        Base::from_tsv(SAMPLE)
            .unwrap()
            .dict
            .save(&base_path, 1)
            .unwrap();
        let first_path = dir.path().join("first.lx");
        Dictionary::from_entries(vec![Entry::new("好", "hao", 2).unwrap()])
            .unwrap()
            .save(&first_path, 1)
            .unwrap();
        let second_path = dir.path().join("second.lx");
        Dictionary::from_entries(vec![Entry::new("号", "hao", 2).unwrap()])
            .unwrap()
            .save(&second_path, 1)
            .unwrap();

        let base =
            Base::open_with_domains(&base_path, &[first_path.as_path(), second_path.as_path()])
                .unwrap();
        assert_eq!(base.domain.as_ref().map(Dictionary::len), Some(2));
    }

    #[test]
    fn lx_with_lm_sections_loads_model() {
        let dir = tempfile::tempdir().unwrap();
        let base = Base::open(&lx_with_lm(dir.path(), 54)).unwrap();
        assert_eq!(base.lm.as_ref().map(|lm| lm.word_count()), Some(54));
    }

    #[test]
    fn lm_word_count_must_match_dictionary() {
        let dir = tempfile::tempdir().unwrap();
        assert!(matches!(
            Base::open(&lx_with_lm(dir.path(), 3)),
            Err(Error::LmWordCount { lm: 3, dict: 54 })
        ));
    }
}
