//! `META` 节：给人和工具看的 TOML；引擎不解析它。
use crate::error::Tag;

pub const META_TAG: Tag = *b"META";

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Meta {
    pub name: String,
    pub license: String,
    pub attribution: String,
    pub sources: Vec<String>,
    pub entries: u64,
    pub build_id: u64,
}

impl Meta {
    pub fn to_toml(&self) -> String {
        let sources: Vec<String> = self.sources.iter().map(|s| quote(s)).collect();
        format!(
            "name = {}\nlicense = {}\nattribution = {}\nentries = {}\nbuild_id = {}\nsources = [{}]\n",
            quote(&self.name),
            quote(&self.license),
            quote(&self.attribution),
            self.entries,
            quote(&format!("{:#018x}", self.build_id)),
            sources.join(", "),
        )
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

    #[test]
    fn renders_valid_toml_with_escapes() {
        let meta = Meta {
            name: "sample".into(),
            license: "MIT".into(),
            attribution: "say \"hi\" \\ bye".into(),
            sources: vec!["a".into(), "b".into()],
            entries: 3,
            build_id: 0x1f,
        };
        let toml = meta.to_toml();
        assert!(toml.contains("name = \"sample\"\n"), "{toml}");
        assert!(toml.contains("license = \"MIT\"\n"));
        assert!(toml.contains("attribution = \"say \\\"hi\\\" \\\\ bye\"\n"));
        assert!(toml.contains("entries = 3\n"));
        assert!(toml.contains("build_id = \"0x000000000000001f\"\n"));
        assert!(toml.contains("sources = [\"a\", \"b\"]\n"));
    }

    #[test]
    fn empty_sources_render_as_empty_array() {
        assert!(Meta::default().to_toml().contains("sources = []\n"));
    }

    #[test]
    fn escapes_control_characters_in_strings() {
        let meta = Meta {
            attribution: "line1\nline2\ttab\"quote\\slash\u{1}ctrl".into(),
            ..Meta::default()
        };
        let toml = meta.to_toml();
        // A raw newline leaking through would split this into 7 lines instead of 6
        // (one per field, `to_toml`'s fixed template), proving nothing escaped got
        // through as a literal line break inside the quoted value.
        assert_eq!(toml.lines().count(), 6, "{toml}");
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
}
