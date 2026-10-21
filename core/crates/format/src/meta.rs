//! `META` 节：给人和工具看的 TOML；引擎不解析它。
use crate::error::Tag;

pub const META_TAG: Tag = *b"META";

/// 一个数据来源：名字、钉死的版本（commit / revision）、SPDX 许可。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Source {
    pub name: String,
    pub version: String,
    pub license: String,
}

/// META 解析错误：只描述手写 TOML 子集里出错的位置，不做通用 TOML 校验。
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum MetaError {
    #[error("line {line}: expected `key = value`, got `{text}`")]
    BadLine { line: usize, text: String },
    #[error("line {line}: unterminated string")]
    UnterminatedString { line: usize },
    #[error("line {line}: bad escape `\\{escape}`")]
    BadEscape { line: usize, escape: char },
    #[error("line {line}: bad unicode escape `\\u{hex}`")]
    BadUnicode { line: usize, hex: String },
    #[error("line {line}: `{key}` expects a number, got `{value}`")]
    BadNumber {
        line: usize,
        key: String,
        value: String,
    },
    #[error("line {line}: garbage after value: `{rest}`")]
    TrailingGarbage { line: usize, rest: String },
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Meta {
    pub name: String,
    /// 中文显示名（如「基础词库」）；旧文件没有这一项时为 `None`。
    pub display_name: Option<String>,
    /// 一行中文描述；旧文件没有这一项时为 `None`。
    pub description: Option<String>,
    pub license: String,
    pub attribution: String,
    pub entries: u64,
    pub build_id: u64,
    /// 构建参数，键值都按字符串写，顺序保留；键一律加引号，免去裸键合法性校验。
    pub params: Vec<(String, String)>,
    pub sources: Vec<Source>,
}

/// META 里可省略的字符串字段：`None` 与空串都按「没写」处理，输出时整行省略。
fn optional(value: &Option<String>) -> Option<&str> {
    value.as_deref().filter(|text| !text.is_empty())
}

impl Meta {
    pub fn to_toml(&self) -> String {
        let mut out = format!("name = {}\n", quote(&self.name));
        for (key, value) in [
            ("display_name", optional(&self.display_name)),
            ("description", optional(&self.description)),
        ] {
            if let Some(value) = value {
                out.push_str(&format!("{key} = {}\n", quote(value)));
            }
        }
        out.push_str(&format!(
            "license = {}\nattribution = {}\nentries = {}\nbuild_id = {}\n",
            quote(&self.license),
            quote(&self.attribution),
            self.entries,
            quote(&format!("{:#018x}", self.build_id)),
        ));
        out.push_str("\n[params]\n");
        for (key, value) in &self.params {
            out.push_str(&format!("{} = {}\n", quote(key), quote(value)));
        }
        for source in &self.sources {
            out.push_str(&format!(
                "\n[[sources]]\nname = {}\nversion = {}\nlicense = {}\n",
                quote(&source.name),
                quote(&source.version),
                quote(&source.license),
            ));
        }
        out
    }

    /// 解析 `to_toml` 写出的那一份子集：顶层标量、`[params]`、`[[sources]]`。
    ///
    /// 认识的顶层键只有 name/display_name/description/license/attribution/entries/
    /// build_id，其余（未来新增的）一律忽略——旧版本读新文件不会因为多一个键就失败，
    /// 新版本读没有 display_name/description 的旧文件也照样解析。
    pub fn from_toml(text: &str) -> Result<Meta, MetaError> {
        let mut meta = Meta::default();
        let mut table = Table::Root;
        for (index, raw) in text.lines().enumerate() {
            let line_no = index + 1;
            let line = raw.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            match line {
                "[params]" => {
                    table = Table::Params;
                    continue;
                }
                "[[sources]]" => {
                    meta.sources.push(Source::default());
                    table = Table::Sources;
                    continue;
                }
                _ => {}
            }
            let Some((key, value)) = line.split_once('=') else {
                return Err(MetaError::BadLine {
                    line: line_no,
                    text: line.to_string(),
                });
            };
            let key = unquote_key(key.trim());
            let value = parse_value(value.trim(), line_no)?;
            match table {
                Table::Root => set_root(&mut meta, &key, &value, line_no)?,
                Table::Params => meta.params.push((key, value)),
                Table::Sources => {
                    let Some(source) = meta.sources.last_mut() else {
                        return Err(MetaError::BadLine {
                            line: line_no,
                            text: line.to_string(),
                        });
                    };
                    match key.as_str() {
                        "name" => source.name = value,
                        "version" => source.version = value,
                        "license" => source.license = value,
                        _ => {}
                    }
                }
            }
        }
        Ok(meta)
    }
}

#[derive(Clone, Copy)]
enum Table {
    Root,
    Params,
    Sources,
}

/// 顶层键赋值；`entries`/`build_id` 要数字，其余按字符串。未知键直接忽略。
fn set_root(meta: &mut Meta, key: &str, value: &str, line: usize) -> Result<(), MetaError> {
    let number = |value: &str| -> Result<u64, MetaError> { parse_number(key, value, line) };
    match key {
        "name" => meta.name = value.to_string(),
        "display_name" => meta.display_name = Some(value.to_string()),
        "description" => meta.description = Some(value.to_string()),
        "license" => meta.license = value.to_string(),
        "attribution" => meta.attribution = value.to_string(),
        "entries" => meta.entries = number(value)?,
        "build_id" => meta.build_id = parse_build_id(value, line)?,
        _ => {}
    }
    Ok(())
}

/// `build_id` 写成带引号的 `"0x…"`，所以这里要能同时吃裸数字与带引号的十六进制。
fn parse_build_id(value: &str, line: usize) -> Result<u64, MetaError> {
    let value = value.trim();
    match value.strip_prefix("0x") {
        Some(hex) => u64::from_str_radix(hex, 16).map_err(|_| MetaError::BadNumber {
            line,
            key: "build_id".into(),
            value: value.into(),
        }),
        None => parse_number("build_id", value, line),
    }
}

fn parse_number(key: &str, value: &str, line: usize) -> Result<u64, MetaError> {
    value.parse().map_err(|_| MetaError::BadNumber {
        line,
        key: key.into(),
        value: value.into(),
    })
}

/// 键可以是裸键或 `quote` 写出的带引号键；带引号时才需要解转义。
fn unquote_key(key: &str) -> String {
    if !key.starts_with('"') {
        return key.to_string();
    }
    // 键的转义极少出现；解不出来就原样保留，别为了一个键名让整份 META 失败。
    match parse_quoted(key, 0) {
        Ok((text, rest)) if rest.trim().is_empty() => text,
        _ => key.to_string(),
    }
}

/// 值：带引号就解转义，否则原样返回（数字、裸字符串）。
fn parse_value(raw: &str, line: usize) -> Result<String, MetaError> {
    if !raw.starts_with('"') {
        return Ok(raw.to_string());
    }
    let (text, rest) = parse_quoted(raw, line)?;
    let rest = rest.trim();
    if !rest.is_empty() && !rest.starts_with('#') {
        return Err(MetaError::TrailingGarbage {
            line,
            rest: rest.to_string(),
        });
    }
    Ok(text)
}

/// 读一个带引号的字符串，返回解转义后的内容与剩余文本。
fn parse_quoted(rest: &str, line: usize) -> Result<(String, &str), MetaError> {
    let rest = rest
        .strip_prefix('"')
        .ok_or(MetaError::UnterminatedString { line })?;
    let mut out = String::with_capacity(rest.len());
    let mut chars = rest.char_indices();
    while let Some((index, ch)) = chars.next() {
        match ch {
            '"' => return Ok((out, &rest[index + 1..])),
            '\\' => {
                let Some((_, escape)) = chars.next() else {
                    return Err(MetaError::UnterminatedString { line });
                };
                match escape {
                    '\\' => out.push('\\'),
                    '"' => out.push('"'),
                    'n' => out.push('\n'),
                    'r' => out.push('\r'),
                    't' => out.push('\t'),
                    'u' => out.push(parse_unicode(&mut chars, line)?),
                    other => {
                        return Err(MetaError::BadEscape {
                            line,
                            escape: other,
                        });
                    }
                }
            }
            ch => out.push(ch),
        }
    }
    Err(MetaError::UnterminatedString { line })
}

fn parse_unicode(chars: &mut std::str::CharIndices<'_>, line: usize) -> Result<char, MetaError> {
    let mut hex = String::with_capacity(4);
    for _ in 0..4 {
        let Some((_, digit)) = chars.next() else {
            return Err(MetaError::UnterminatedString { line });
        };
        hex.push(digit);
    }
    let code = u32::from_str_radix(&hex, 16).map_err(|_| MetaError::BadUnicode {
        line,
        hex: hex.clone(),
    })?;
    char::from_u32(code).ok_or(MetaError::BadUnicode { line, hex })
}

/// TOML basic-string quoting: escapes `\`, `"`, and the whitespace/control
/// escapes TOML defines by name; any other control character (including
/// DEL) is illegal raw inside a basic string, so it becomes `\uXXXX`.
fn quote(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    for ch in text.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 || c == '\u{7f}' => {
                out.push_str(&format!("\\u{:04X}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Meta {
        Meta {
            name: "sample".into(),
            display_name: Some("基础词库".into()),
            description: Some("常用单字与高频词".into()),
            license: "MIT".into(),
            attribution: "say \"hi\" \\ bye".into(),
            entries: 3,
            build_id: 0x1f,
            params: vec![
                ("lambda".into(), "0.8".into()),
                ("min bigram".into(), "3".into()),
            ],
            sources: vec![Source {
                name: "a".into(),
                version: "v1".into(),
                license: "MIT".into(),
            }],
        }
    }

    #[test]
    fn renders_valid_toml_with_escapes() {
        let toml = sample().to_toml();
        assert!(
            toml.starts_with(
                "name = \"sample\"\ndisplay_name = \"基础词库\"\ndescription = \"常用单字与高频词\"\nlicense = \"MIT\"\n"
            ),
            "{toml}"
        );
        assert!(toml.contains("attribution = \"say \\\"hi\\\" \\\\ bye\"\n"));
        assert!(toml.contains("entries = 3\n"));
        assert!(toml.contains("build_id = \"0x000000000000001f\"\n"));
        assert!(
            toml.contains("\n[params]\n\"lambda\" = \"0.8\"\n\"min bigram\" = \"3\"\n"),
            "{toml}"
        );
        assert!(
            toml.contains("\n[[sources]]\nname = \"a\"\nversion = \"v1\"\nlicense = \"MIT\"\n"),
            "{toml}"
        );
    }

    #[test]
    fn empty_meta_has_params_table_and_no_sources() {
        let toml = Meta::default().to_toml();
        assert!(toml.ends_with("\n[params]\n"), "{toml}");
        assert!(!toml.contains("[[sources]]"));
    }

    #[test]
    fn escapes_control_characters_in_strings() {
        let meta = Meta {
            attribution: "line1\nline2\ttab\"quote\\slash\u{1}ctrl".into(),
            ..Meta::default()
        };
        let toml = meta.to_toml();
        // 五个顶层字段 + 空行 + [params]：原始换行泄漏会多出一行。
        assert_eq!(toml.lines().count(), 7, "{toml}");
        let line = toml
            .lines()
            .find(|line| line.starts_with("attribution = "))
            .unwrap();
        assert!(line.contains("\\n"), "{line}");
        assert!(line.contains("\\t"), "{line}");
        assert!(line.contains("\\\""), "{line}");
        assert!(line.contains("\\\\"), "{line}");
        assert!(line.contains("\\u0001"), "{line}");
    }

    #[test]
    fn quotes_param_keys_and_source_fields() {
        let meta = Meta {
            params: vec![("k\"ey".into(), "v".into())],
            sources: vec![Source {
                name: "n\\m".into(),
                ..Source::default()
            }],
            ..Meta::default()
        };
        let toml = meta.to_toml();
        assert!(toml.contains("\"k\\\"ey\" = \"v\"\n"), "{toml}");
        assert!(toml.contains("name = \"n\\\\m\"\n"), "{toml}");
    }

    /// 有无 display_name/description 都必须能读回：旧文件（没有这两项）照样解析，
    /// 且解出的字段与写进去的一致。
    #[test]
    fn round_trips_through_toml() {
        let meta = sample();
        assert_eq!(Meta::from_toml(&meta.to_toml()).unwrap(), meta);
        let old = Meta {
            display_name: None,
            description: None,
            ..sample()
        };
        let text = old.to_toml();
        assert!(!text.contains("display_name"), "{text}");
        assert!(!text.contains("description"), "{text}");
        let parsed = Meta::from_toml(&text).unwrap();
        assert_eq!(parsed.display_name, None);
        assert_eq!(parsed.description, None);
        assert_eq!(parsed, old);
    }

    #[test]
    fn empty_optional_fields_are_omitted() {
        let meta = Meta {
            display_name: Some(String::new()),
            description: Some(String::new()),
            ..Meta::default()
        };
        let text = meta.to_toml();
        assert!(!text.contains("display_name"), "{text}");
        assert!(!text.contains("description"), "{text}");
    }

    #[test]
    fn parser_ignores_unknown_keys_and_rejects_broken_lines() {
        let text = "name = \"x\"\nfuture_key = \"whatever\"\n\n[params]\n\"a\" = \"b\"\n";
        let meta = Meta::from_toml(text).unwrap();
        assert_eq!(meta.name, "x");
        assert_eq!(meta.params, vec![("a".into(), "b".into())]);
        assert!(matches!(
            Meta::from_toml("name\n"),
            Err(MetaError::BadLine { line: 1, .. })
        ));
        assert!(matches!(
            Meta::from_toml("name = \"x\n"),
            Err(MetaError::UnterminatedString { line: 1 })
        ));
        assert!(matches!(
            Meta::from_toml("entries = many\n"),
            Err(MetaError::BadNumber { line: 1, .. })
        ));
        assert!(matches!(
            Meta::from_toml("name = \"x\" junk\n"),
            Err(MetaError::TrailingGarbage { line: 1, .. })
        ));
    }
}
