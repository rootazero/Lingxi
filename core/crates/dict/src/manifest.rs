//! 运行时词库清单（`manifest.json`）：手写受限 JSON，不依赖 serde。
//!
//! v1 只接受扁平对象，值只能是字符串或非负整数。未知字段、重复字段、缺失字段、
//! NUL / 控制字符、路径穿越、绝对路径、超长字符串与整数溢出一律拒绝。字段顺序在
//! 解析时无关，在 `to_json_string` 输出时固定，便于比对与审计。

use std::collections::BTreeMap;
use std::fmt;
use std::path::{Component, Path, PathBuf};

/// 当前词库清单 schema 版本；未知版本一律拒绝。
pub const LEXICON_MANIFEST_SCHEMA_VERSION: u32 = 1;
/// 清单文件名，位于每个词库目录根部。
pub const LEXICON_MANIFEST_FILE: &str = "manifest.json";

/// 清单文件本体上限；清单只放小字段，超出即视为损坏。
pub const MAX_MANIFEST_BYTES: usize = 64 * 1024;

const MAX_ID_BYTES: usize = 64;
const MAX_NAME_BYTES: usize = 256;
const MAX_LICENSE_BYTES: usize = 256;
const MAX_ATTRIBUTION_BYTES: usize = 1024;
const MAX_SOURCE_BYTES: usize = 1024;
const MAX_REVISION_BYTES: usize = 128;
const MAX_DATA_VERSION_BYTES: usize = 64;
const MAX_FILE_NAME_BYTES: usize = 128;

/// 清单解析与校验错误。全部是数据错误，不包含 I/O。
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ManifestError {
    #[error("manifest is {len} bytes, limit is {limit}")]
    TooLarge { len: usize, limit: usize },
    #[error("manifest is not valid UTF-8")]
    NotUtf8,
    #[error("manifest is not a JSON object")]
    NotObject,
    #[error("manifest syntax error at byte {offset}: {msg}")]
    Syntax { offset: usize, msg: &'static str },
    #[error("unknown manifest schema version {found}, expected {expected}")]
    UnknownSchema { found: u32, expected: u32 },
    #[error("duplicate manifest field `{0}`")]
    DuplicateField(String),
    #[error("missing manifest field `{0}`")]
    MissingField(&'static str),
    #[error("unknown manifest field `{0}`")]
    UnknownField(String),
    #[error("field `{field}` must be an integer")]
    ExpectedInteger { field: &'static str },
    #[error("field `{field}` must be a string")]
    ExpectedString { field: &'static str },
    #[error("field `{field}` is invalid: {reason}")]
    InvalidField {
        field: &'static str,
        reason: &'static str,
    },
    #[error("field `{field}` is longer than {limit} bytes")]
    FieldTooLong { field: &'static str, limit: usize },
    #[error("field `{field}` value {value} does not fit u32")]
    IntegerOverflow { field: &'static str, value: u64 },
    #[error("lexicon id `{0}` is invalid")]
    InvalidId(String),
}

/// 词库来源；决定 provenance 语义与宿主展示分组。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum LexiconOrigin {
    /// 随应用安装包发布。
    Bundled,
    /// 用户导入。
    UserInstalled,
    /// 学习层生成。
    Learned,
}

impl LexiconOrigin {
    pub fn as_str(self) -> &'static str {
        match self {
            LexiconOrigin::Bundled => "bundled",
            LexiconOrigin::UserInstalled => "user_installed",
            LexiconOrigin::Learned => "learned",
        }
    }

    pub fn parse(raw: &str) -> Option<LexiconOrigin> {
        match raw {
            "bundled" => Some(LexiconOrigin::Bundled),
            "user_installed" => Some(LexiconOrigin::UserInstalled),
            "learned" => Some(LexiconOrigin::Learned),
            _ => None,
        }
    }
}

/// 词库种类；v1 只是标签，不影响加载路径。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum LexiconKind {
    /// 基础词库（base / seed）。
    Base,
    /// 领域补充词库。
    Domain,
    /// 用户词。
    User,
    /// 码表类词库。
    CodeTable,
}

impl LexiconKind {
    pub fn as_str(self) -> &'static str {
        match self {
            LexiconKind::Base => "base",
            LexiconKind::Domain => "domain",
            LexiconKind::User => "user",
            LexiconKind::CodeTable => "code_table",
        }
    }

    pub fn parse(raw: &str) -> Option<LexiconKind> {
        match raw {
            "base" => Some(LexiconKind::Base),
            "domain" => Some(LexiconKind::Domain),
            "user" => Some(LexiconKind::User),
            "code_table" => Some(LexiconKind::CodeTable),
            _ => None,
        }
    }
}

/// 稳定、受限的 ASCII 词库标识：小写字母 / 数字 / `_ - .`，首字符为字母或数字。
///
/// 该约束排除路径分隔符、`..`、绝对路径与前缀，因此可以直接作为目录名使用。
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct LexiconId(String);

impl LexiconId {
    pub fn parse(raw: &str) -> Result<LexiconId, ManifestError> {
        let invalid = || ManifestError::InvalidId(raw.to_string());
        if raw.is_empty() || raw.len() > MAX_ID_BYTES {
            return Err(invalid());
        }
        let bytes = raw.as_bytes();
        let first = bytes.first().copied().ok_or_else(invalid)?;
        if !first.is_ascii_alphanumeric() {
            return Err(invalid());
        }
        let allowed = bytes.iter().all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'_' | b'-' | b'.')
        });
        if !allowed || raw.contains("..") {
            return Err(invalid());
        }
        Ok(LexiconId(raw.to_string()))
    }

    /// Maps a release-v1 resource ID while keeping flat-manifest IDs parseable.
    /// Invalid publisher IDs use a precomputed bounded namespace ID; the original remains in
    /// `OfficialProvenance`.
    pub(crate) fn from_release_id(
        raw: &str,
        generated: Option<&LexiconId>,
    ) -> Result<Self, ManifestError> {
        match Self::parse(raw) {
            Ok(id) => Ok(id),
            Err(error) => generated.cloned().ok_or(error),
        }
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for LexiconId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// 一份词库的运行时清单。字段全部来自 `manifest.json`，构造后应视为只读。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LexiconManifest {
    pub schema_version: u32,
    pub id: LexiconId,
    pub kind: LexiconKind,
    pub origin: LexiconOrigin,
    pub name: String,
    pub license: String,
    pub attribution: String,
    pub source: String,
    pub source_revision: String,
    pub data_version: String,
    /// 清单声明的 SHA-256（64 位小写十六进制）；`None` 表示未声明，当前不校验。
    pub sha256: Option<String>,
    pub entry_count: u32,
    /// 同一目录内的数据文件名（单层、`.lx` 或 `.tsv`），不允许越出词库目录。
    pub file_name: String,
}

impl LexiconManifest {
    /// 解析并校验一份 `manifest.json` 文本。
    pub fn parse(text: &str) -> Result<LexiconManifest, ManifestError> {
        if text.len() > MAX_MANIFEST_BYTES {
            return Err(ManifestError::TooLarge {
                len: text.len(),
                limit: MAX_MANIFEST_BYTES,
            });
        }
        if !text.trim_start().starts_with('{') {
            return Err(ManifestError::NotObject);
        }
        let mut parser = JsonParser::new(text);
        let fields = parser.parse_flat_object()?;
        parser.finish()?;
        LexiconManifest::from_fields(fields)
    }

    /// 序列化为固定字段顺序的 JSON 文本，可被 `parse` 原样读回。
    pub fn to_json_string(&self) -> String {
        let mut out = String::with_capacity(512);
        out.push_str("{\n");
        out.push_str("  \"schema_version\": ");
        out.push_str(&self.schema_version.to_string());
        out.push_str(",\n  \"id\": ");
        push_json_string(&mut out, self.id.as_str());
        out.push_str(",\n  \"kind\": ");
        push_json_string(&mut out, self.kind.as_str());
        out.push_str(",\n  \"origin\": ");
        push_json_string(&mut out, self.origin.as_str());
        out.push_str(",\n  \"name\": ");
        push_json_string(&mut out, &self.name);
        out.push_str(",\n  \"license\": ");
        push_json_string(&mut out, &self.license);
        out.push_str(",\n  \"attribution\": ");
        push_json_string(&mut out, &self.attribution);
        out.push_str(",\n  \"source\": ");
        push_json_string(&mut out, &self.source);
        out.push_str(",\n  \"source_revision\": ");
        push_json_string(&mut out, &self.source_revision);
        out.push_str(",\n  \"data_version\": ");
        push_json_string(&mut out, &self.data_version);
        out.push_str(",\n  \"sha256\": ");
        push_json_string(&mut out, self.sha256.as_deref().unwrap_or(""));
        out.push_str(",\n  \"entry_count\": ");
        out.push_str(&self.entry_count.to_string());
        out.push_str(",\n  \"file_name\": ");
        push_json_string(&mut out, &self.file_name);
        out.push_str("\n}\n");
        out
    }

    /// 校验全部字段约束；`parse` 与导入路径都会调用。
    pub fn validate(&self) -> Result<(), ManifestError> {
        self.validate_with_license_limit(true)
    }

    /// Snapshot validation permits release-v1 publisher metadata to retain its full license
    /// provenance. Flat manifests keep the historical 256-byte limit through `validate`.
    pub(crate) fn validate_for_snapshot(&self) -> Result<(), ManifestError> {
        self.validate_with_license_limit(self.origin != LexiconOrigin::Bundled)
    }

    fn validate_with_license_limit(&self, limit_license: bool) -> Result<(), ManifestError> {
        if self.schema_version != LEXICON_MANIFEST_SCHEMA_VERSION {
            return Err(ManifestError::UnknownSchema {
                found: self.schema_version,
                expected: LEXICON_MANIFEST_SCHEMA_VERSION,
            });
        }
        validate_text("name", &self.name, MAX_NAME_BYTES, false)?;
        validate_text(
            "license",
            &self.license,
            if limit_license {
                MAX_LICENSE_BYTES
            } else {
                usize::MAX
            },
            false,
        )?;
        validate_text(
            "attribution",
            &self.attribution,
            MAX_ATTRIBUTION_BYTES,
            true,
        )?;
        validate_text("source", &self.source, MAX_SOURCE_BYTES, true)?;
        validate_text(
            "source_revision",
            &self.source_revision,
            MAX_REVISION_BYTES,
            true,
        )?;
        validate_text(
            "data_version",
            &self.data_version,
            MAX_DATA_VERSION_BYTES,
            false,
        )?;
        if !self
            .data_version
            .bytes()
            .all(|byte| byte.is_ascii_graphic())
        {
            return Err(ManifestError::InvalidField {
                field: "data_version",
                reason: "must be printable ASCII",
            });
        }
        if let Some(sha256) = &self.sha256 {
            let hex = sha256.len() == 64
                && sha256
                    .bytes()
                    .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'));
            if !hex {
                return Err(ManifestError::InvalidField {
                    field: "sha256",
                    reason: "must be 64 lowercase hex characters or empty",
                });
            }
        }
        validate_file_name(&self.file_name)?;
        Ok(())
    }

    /// 换一个 id 后重新校验；用于导入时由宿主指定目录名。
    pub fn with_id(&self, id: LexiconId) -> Result<LexiconManifest, ManifestError> {
        let mut manifest = self.clone();
        manifest.id = id;
        manifest.validate()?;
        Ok(manifest)
    }

    /// 数据文件路径；`file_name` 已由校验保证是单层相对文件名。
    pub fn data_path(&self, lexicon_dir: &Path) -> PathBuf {
        lexicon_dir.join(&self.file_name)
    }

    fn from_fields(
        mut fields: BTreeMap<String, JsonField>,
    ) -> Result<LexiconManifest, ManifestError> {
        let schema = take_int(&mut fields, "schema_version")?;
        let schema_version = u32::try_from(schema).map_err(|_| ManifestError::IntegerOverflow {
            field: "schema_version",
            value: schema,
        })?;
        if schema_version != LEXICON_MANIFEST_SCHEMA_VERSION {
            return Err(ManifestError::UnknownSchema {
                found: schema_version,
                expected: LEXICON_MANIFEST_SCHEMA_VERSION,
            });
        }
        let id = LexiconId::parse(&take_string(&mut fields, "id")?)?;
        let kind = LexiconKind::parse(&take_string(&mut fields, "kind")?).ok_or(
            ManifestError::InvalidField {
                field: "kind",
                reason: "unknown lexicon kind",
            },
        )?;
        let origin = LexiconOrigin::parse(&take_string(&mut fields, "origin")?).ok_or(
            ManifestError::InvalidField {
                field: "origin",
                reason: "unknown lexicon origin",
            },
        )?;
        let name = take_string(&mut fields, "name")?;
        let license = take_string(&mut fields, "license")?;
        let attribution = take_string(&mut fields, "attribution")?;
        let source = take_string(&mut fields, "source")?;
        let source_revision = take_string(&mut fields, "source_revision")?;
        let data_version = take_string(&mut fields, "data_version")?;
        let sha256 = take_string(&mut fields, "sha256")?;
        let sha256 = if sha256.is_empty() {
            None
        } else {
            Some(sha256)
        };
        let entry_count = take_int(&mut fields, "entry_count")?;
        let entry_count =
            u32::try_from(entry_count).map_err(|_| ManifestError::IntegerOverflow {
                field: "entry_count",
                value: entry_count,
            })?;
        let file_name = take_string(&mut fields, "file_name")?;
        if let Some(unknown) = fields.keys().next() {
            return Err(ManifestError::UnknownField(unknown.clone()));
        }
        let manifest = LexiconManifest {
            schema_version,
            id,
            kind,
            origin,
            name,
            license,
            attribution,
            source,
            source_revision,
            data_version,
            sha256,
            entry_count,
            file_name,
        };
        manifest.validate()?;
        Ok(manifest)
    }
}

fn validate_text(
    field: &'static str,
    value: &str,
    limit: usize,
    allow_empty: bool,
) -> Result<(), ManifestError> {
    if value.is_empty() && !allow_empty {
        return Err(ManifestError::InvalidField {
            field,
            reason: "must not be empty",
        });
    }
    if value.len() > limit {
        return Err(ManifestError::FieldTooLong { field, limit });
    }
    if value.chars().any(char::is_control) {
        return Err(ManifestError::InvalidField {
            field,
            reason: "must not contain control characters (including NUL)",
        });
    }
    Ok(())
}

fn validate_file_name(file_name: &str) -> Result<(), ManifestError> {
    if file_name.is_empty() {
        return Err(ManifestError::InvalidField {
            field: "file_name",
            reason: "must not be empty",
        });
    }
    if file_name.len() > MAX_FILE_NAME_BYTES {
        return Err(ManifestError::FieldTooLong {
            field: "file_name",
            limit: MAX_FILE_NAME_BYTES,
        });
    }
    let mut components = Path::new(file_name).components();
    match (components.next(), components.next()) {
        (Some(Component::Normal(_)), None) => {}
        _ => {
            return Err(ManifestError::InvalidField {
                field: "file_name",
                reason: "must be a single relative file name",
            });
        }
    }
    if file_name.starts_with('.') {
        return Err(ManifestError::InvalidField {
            field: "file_name",
            reason: "must not be a hidden file",
        });
    }
    let allowed = file_name
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.'));
    if !allowed {
        return Err(ManifestError::InvalidField {
            field: "file_name",
            reason: "only ASCII letters, digits, `_`, `-` and `.` are allowed",
        });
    }
    match Path::new(file_name)
        .extension()
        .and_then(|ext| ext.to_str())
    {
        Some("lx") | Some("tsv") => Ok(()),
        _ => Err(ManifestError::InvalidField {
            field: "file_name",
            reason: "must end with .lx or .tsv",
        }),
    }
}

fn push_json_string(out: &mut String, value: &str) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            ch if ch.is_control() => {
                out.push_str(&format!("\\u{:04x}", ch as u32));
            }
            ch => out.push(ch),
        }
    }
    out.push('"');
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum JsonField {
    Text(String),
    Int(u64),
}

fn take_string(
    fields: &mut BTreeMap<String, JsonField>,
    field: &'static str,
) -> Result<String, ManifestError> {
    match fields.remove(field) {
        Some(JsonField::Text(text)) => Ok(text),
        Some(JsonField::Int(_)) => Err(ManifestError::ExpectedString { field }),
        None => Err(ManifestError::MissingField(field)),
    }
}

fn take_int(
    fields: &mut BTreeMap<String, JsonField>,
    field: &'static str,
) -> Result<u64, ManifestError> {
    match fields.remove(field) {
        Some(JsonField::Int(value)) => Ok(value),
        Some(JsonField::Text(_)) => Err(ManifestError::ExpectedInteger { field }),
        None => Err(ManifestError::MissingField(field)),
    }
}

struct JsonParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonParser<'a> {
    fn new(src: &'a str) -> JsonParser<'a> {
        JsonParser {
            bytes: src.as_bytes(),
            pos: 0,
        }
    }

    fn parse_flat_object(&mut self) -> Result<BTreeMap<String, JsonField>, ManifestError> {
        self.skip_ws();
        self.expect(b'{')?;
        let mut fields = BTreeMap::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(fields);
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            self.expect(b':')?;
            self.skip_ws();
            let value = self.parse_value()?;
            if fields.insert(key.clone(), value).is_some() {
                return Err(ManifestError::DuplicateField(key));
            }
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(fields);
                }
                _ => return Err(self.syntax("expected `,` or `}`")),
            }
        }
    }

    fn finish(&mut self) -> Result<(), ManifestError> {
        self.skip_ws();
        if self.pos != self.bytes.len() {
            return Err(self.syntax("trailing characters after object"));
        }
        Ok(())
    }

    fn parse_value(&mut self) -> Result<JsonField, ManifestError> {
        match self.peek() {
            Some(b'"') => Ok(JsonField::Text(self.parse_string()?)),
            Some(byte) if byte.is_ascii_digit() => Ok(JsonField::Int(self.parse_uint()?)),
            _ => Err(self.syntax("value must be a string or non-negative integer")),
        }
    }

    fn parse_string(&mut self) -> Result<String, ManifestError> {
        self.expect(b'"')?;
        let mut out: Vec<u8> = Vec::new();
        loop {
            let byte = match self.peek() {
                Some(byte) => byte,
                None => return Err(self.syntax("unterminated string")),
            };
            self.pos += 1;
            match byte {
                b'"' => {
                    return String::from_utf8(out)
                        .map_err(|_| self.syntax("string is not valid UTF-8"));
                }
                b'\\' => {
                    let escape = match self.peek() {
                        Some(escape) => escape,
                        None => return Err(self.syntax("unterminated escape")),
                    };
                    self.pos += 1;
                    match escape {
                        b'"' => out.push(b'"'),
                        b'\\' => out.push(b'\\'),
                        b'/' => out.push(b'/'),
                        b'n' => out.push(b'\n'),
                        b'r' => out.push(b'\r'),
                        b't' => out.push(b'\t'),
                        b'b' => out.push(0x08),
                        b'f' => out.push(0x0c),
                        _ => return Err(self.syntax("unsupported escape sequence")),
                    }
                }
                byte if byte < 0x20 => {
                    return Err(self.syntax("control character in string"));
                }
                byte => out.push(byte),
            }
        }
    }

    fn parse_uint(&mut self) -> Result<u64, ManifestError> {
        let start = self.pos;
        let mut value: u64 = 0;
        while let Some(byte) = self.peek() {
            if !byte.is_ascii_digit() {
                break;
            }
            self.pos += 1;
            value = value
                .checked_mul(10)
                .and_then(|value| value.checked_add(u64::from(byte - b'0')))
                .ok_or(ManifestError::Syntax {
                    offset: start,
                    msg: "integer is too large",
                })?;
        }
        Ok(value)
    }

    fn skip_ws(&mut self) {
        while let Some(byte) = self.peek() {
            if matches!(byte, b' ' | b'\t' | b'\n' | b'\r') {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn expect(&mut self, expected: u8) -> Result<(), ManifestError> {
        if self.peek() == Some(expected) {
            self.pos += 1;
            Ok(())
        } else {
            Err(self.syntax("unexpected token"))
        }
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn syntax(&self, msg: &'static str) -> ManifestError {
        ManifestError::Syntax {
            offset: self.pos,
            msg,
        }
    }
}
