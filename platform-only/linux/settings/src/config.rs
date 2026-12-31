//! fcitx5 returns the RawConfig value tree and a separate list of type descriptions.
use gio::glib::{Variant, variant::ToVariant};
use std::collections::BTreeMap;

pub type Tree = BTreeMap<String, Variant>;
type OptionDescription = (String, String, String, Variant, Tree);
pub type Reply = (Variant, Vec<(String, Vec<OptionDescription>)>);

#[derive(Clone, Debug, PartialEq, Default)]
pub struct Config {
    pub values: Tree,
    pub fields: BTreeMap<String, Field>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Field {
    pub label: String,
    pub value: String,
    pub choices: Vec<(String, String)>,
    pub kind: Kind,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    Shortcut,
    Path,
    Switch,
    Trigger,
    Table,
    Unknown,
}

impl Field {
    pub fn editable(&self) -> bool {
        self.kind != Kind::Unknown && (self.kind != Kind::Table || !self.choices.is_empty())
    }

    pub fn encode(&self, value: &str) -> Result<Variant, String> {
        match self.kind {
            Kind::Shortcut => {
                let mut keys = Tree::new();
                for (index, key) in value.lines().enumerate() {
                    if key.trim().is_empty() || key.trim() != key {
                        return Err("每行填写一个快捷键，清空全部可禁用快捷键".into());
                    }
                    keys.insert(index.to_string(), key.to_variant());
                }
                Ok(keys.to_variant())
            }
            Kind::Trigger if !valid_trigger(value) => Err(INVALID_TRIGGER.into()),
            Kind::Switch if !matches!(value, "True" | "False") => Err("启用状态无效".into()),
            Kind::Table if !self.choices.iter().any(|(id, _)| id == value) => {
                Err("码表列表已变化，请重新选择".into())
            }
            Kind::Unknown => Err("配置类型已变化，请重新读取".into()),
            _ => Ok(value.to_variant()),
        }
    }
}

pub const INVALID_TRIGGER: &str = "触发键须是一个 ASCII 标点，且不能是 '";

pub fn valid_trigger(value: &str) -> bool {
    matches!(value.as_bytes(), [byte] if byte.is_ascii_punctuation() && *byte != b'\'')
}

// GLib's map decoder assumes every child of a container is a dictionary entry.
fn tree(value: &Variant) -> Option<Tree> {
    if !value.is::<Tree>() {
        return None;
    }
    value.get::<Tree>()
}

// RawConfig lists are dictionaries indexed by decimal strings, not arrays.
fn numbered(value: &Variant) -> Option<Vec<String>> {
    let map = tree(value)?;
    (0..map.len())
        .map(|n| map.get(&n.to_string())?.get::<String>())
        .collect()
}

// An empty List|Key can come back as a RawConfig leaf.
fn shortcuts(value: &Variant) -> Option<Vec<String>> {
    if value.is::<String>() && value.str() == Some("") {
        return Some(Vec::new());
    }
    numbered(value)
}

fn choices(properties: &Tree, selected: &str) -> Option<Vec<(String, String)>> {
    let Some(ids) = properties.get("Enum") else {
        return Some(Vec::new());
    };
    let ids = numbered(ids)?;
    let labels = match properties.get("EnumI18n") {
        Some(labels) => numbered(labels)?,
        None => Vec::new(),
    };
    let mut result = Vec::new();
    for (index, id) in ids.into_iter().enumerate() {
        let label = labels.get(index).unwrap_or(&id).clone();
        result.push((id, label));
    }
    if !result.is_empty() && !result.iter().any(|(id, _)| id == selected) {
        result.push((selected.to_owned(), format!("{selected}（缺失）")));
    }
    Some(result)
}

pub fn decode(body: &Variant) -> Result<Config, String> {
    let invalid = "无法识别 fcitx5 的配置说明，请使用 fcitx5-configtool";
    if !body.is::<Reply>() {
        return Err(invalid.into());
    }
    let (raw, groups) = body.get::<Reply>().ok_or(invalid)?;
    let values = tree(&raw).ok_or(invalid)?;
    let (_, options) = groups
        .into_iter()
        .find(|(_, options)| options.iter().any(|option| option.0 == "VoiceKey"))
        .ok_or(invalid)?;
    let mut fields = BTreeMap::new();
    for (key, ty, label, default, properties) in options {
        let raw = values.get(&key).unwrap_or(&default);
        let kind = match (key.as_str(), ty.as_str()) {
            ("VoiceKey", "List|Key") => Kind::Shortcut,
            ("VoiceHelper", "String") => Kind::Path,
            ("AuxiliaryEnabled", "Boolean") => Kind::Switch,
            ("AuxiliaryTrigger", "String") => Kind::Trigger,
            ("AuxiliaryTable", "String") => Kind::Table,
            _ => Kind::Unknown,
        };
        let value = match kind {
            Kind::Shortcut => shortcuts(raw).ok_or(invalid)?.join("\n"),
            Kind::Unknown => raw.str().unwrap_or("不支持的类型").to_owned(),
            _ => raw.get::<String>().ok_or(invalid)?,
        };
        let choices = if kind == Kind::Table {
            choices(&properties, &value).ok_or(invalid)?
        } else {
            Vec::new()
        };
        if fields
            .insert(
                key,
                Field {
                    label,
                    value,
                    choices,
                    kind,
                },
            )
            .is_some()
        {
            return Err(invalid.into());
        }
    }
    if ![
        "VoiceKey",
        "VoiceHelper",
        "AuxiliaryEnabled",
        "AuxiliaryTrigger",
        "AuxiliaryTable",
    ]
    .iter()
    .all(|key| fields.contains_key(*key))
    {
        return Err(invalid.into());
    }
    Ok(Config { values, fields })
}

impl Config {
    pub fn matches(&self, expected: &Tree) -> bool {
        self.values.len() == expected.len()
            && expected.iter().all(|(key, value)| {
                self.values.get(key).is_some_and(|actual| {
                    if self
                        .fields
                        .get(key)
                        .is_some_and(|field| field.kind == Kind::Shortcut)
                    {
                        shortcuts(value).is_some_and(|keys| shortcuts(actual) == Some(keys))
                    } else {
                        actual == value
                    }
                })
            })
    }

    pub fn warning(&self) -> Option<&'static str> {
        if self.fields.get("AuxiliaryEnabled")?.value != "True" {
            return None;
        }
        if !valid_trigger(&self.fields.get("AuxiliaryTrigger")?.value) {
            return Some("触发键无效，辅助码无法使用");
        }
        let table = self.fields.get("AuxiliaryTable")?;
        if table.value.is_empty() {
            return Some("未选择码表，辅助码无法使用");
        }
        let unavailable = table.choices.iter().any(|(id, label)| {
            id == &table.value && (label.ends_with("（未下载）") || label.ends_with("（缺失）"))
        });
        if unavailable {
            Some("码表缺失或未下载，辅助码暂不可用")
        } else {
            Some("这里只能核对配置，无法确认码表是否已生效")
        }
    }
}
