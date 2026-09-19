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

fn quote(text: &str) -> String {
    format!("\"{}\"", text.replace('\\', "\\\\").replace('"', "\\\""))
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
}
