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

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Meta {
    pub name: String,
    pub license: String,
    pub attribution: String,
    pub entries: u64,
    pub build_id: u64,
    /// 构建参数，键值都按字符串写，顺序保留；键一律加引号，免去裸键合法性校验。
    pub params: Vec<(String, String)>,
    pub sources: Vec<Source>,
}

impl Meta {
    pub fn to_toml(&self) -> String {
        let mut out = format!(
            "name = {}\nlicense = {}\nattribution = {}\nentries = {}\nbuild_id = {}\n",
            quote(&self.name),
            quote(&self.license),
            quote(&self.attribution),
            self.entries,
            quote(&format!("{:#018x}", self.build_id)),
        );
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
            toml.starts_with("name = \"sample\"\nlicense = \"MIT\"\n"),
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
}
