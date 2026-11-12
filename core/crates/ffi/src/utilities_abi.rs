use engine::{
    SelectionIntent,
    utilities::{DateTimeSnapshot, ToolItem, ToolKind, UtilityConfig, UtilityEvent},
};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

pub const LX_UTILITIES_VERSION: u32 = 1;
pub(crate) const MAX_COMMAND_BYTES: usize = 8 * 1024 * 1024;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct LxUtilitiesFrameV1 {
    pub version: u32,
    pub struct_size: u32,
    pub revision: u64,
    pub frame: *const crate::abi::LxFrame,
    pub payload: *const u8,
    pub payload_len: u32,
    pub reserved: u32,
}

#[derive(Debug, Deserialize)]
struct Envelope {
    version: u32,
    command: String,
    #[serde(default)]
    now_ms: u64,
    #[serde(default)]
    target_token: u64,
    #[serde(default)]
    secure: bool,
    #[serde(default)]
    payload: Value,
}

#[derive(Debug)]
pub(crate) struct DecodedUtilityCommand {
    pub event: UtilityEvent,
    pub command: String,
    pub payload: Value,
    pub now_ms: u64,
    pub target_token: u64,
    pub secure: bool,
}

pub(crate) fn decode_command(bytes: &[u8]) -> Result<DecodedUtilityCommand, crate::abi::LxStatus> {
    if bytes.is_empty() || bytes.len() > MAX_COMMAND_BYTES {
        return Err(crate::abi::LxStatus::InvalidArgument);
    }
    let envelope: Envelope =
        serde_json::from_slice(bytes).map_err(|_| crate::abi::LxStatus::InvalidArgument)?;
    if envelope.version != LX_UTILITIES_VERSION {
        return Err(crate::abi::LxStatus::InvalidArgument);
    }
    let event = decode_event(&envelope.command, envelope.payload.clone())
        .map_err(|_| crate::abi::LxStatus::InvalidArgument)?;
    Ok(DecodedUtilityCommand {
        event,
        command: envelope.command,
        payload: envelope.payload,
        now_ms: envelope.now_ms,
        target_token: envelope.target_token,
        secure: envelope.secure,
    })
}

fn decode_event(command: &str, payload: Value) -> Result<UtilityEvent, ()> {
    let object = payload.as_object();
    if command.starts_with("translation_") {
        return crate::translation_utilities::decode(command, &payload);
    }
    match command {
        "configure" => Ok(UtilityEvent::Configure(UtilityConfig {
            dates_enabled: bool_field(object, "dates_enabled")?,
            v_shortcuts_enabled: bool_field(object, "v_shortcuts_enabled")?,
        })),
        "input" => {
            let event = key_event(object)?;
            let selection_intent = selection_intent(object)?;
            if selection_intent == SelectionIntent::Explicit
                && !matches!(event, engine::KeyEvent::Space | engine::KeyEvent::Select(_))
            {
                return Err(());
            }
            Ok(UtilityEvent::Input {
                event,
                selection_intent,
            })
        }
        "open" => {
            let kind = string_field(object, "kind")?;
            Ok(UtilityEvent::Open(tool_kind(&kind)?))
        }
        "close" => Ok(UtilityEvent::Close),
        "search" => Ok(UtilityEvent::Search(string_field(object, "query")?)),
        "move" => Ok(UtilityEvent::Move(i32_field(object, "delta")?)),
        "page" => Ok(UtilityEvent::Page(i32_field(object, "delta")?)),
        "freeze" => Ok(UtilityEvent::Freeze),
        "refresh" => Ok(UtilityEvent::Refresh),
        "datetime" => Ok(UtilityEvent::DateTime(DateTimeSnapshot {
            year: i32_field(object, "year")?,
            month: u8_field(object, "month")?,
            day: u8_field(object, "day")?,
            weekday: u8_field(object, "weekday")?,
            hour: u8_field(object, "hour")?,
            minute: u8_field(object, "minute")?,
            second: u8_field(object, "second")?,
            timezone: string_field(object, "timezone")?,
        })),
        "format_commit" => {
            let text = string_field(object, "text")?;
            if text.len() > 16 * 1024 || text.chars().count() > 16 * 1024 {
                return Err(());
            }
            let policy = match string_field(object, "policy")?.as_str() {
                "eligible" => engine::utilities::FormatPolicy::Eligible,
                "raw" => engine::utilities::FormatPolicy::PreserveRaw,
                "preserve" => engine::utilities::FormatPolicy::PreserveAsciiStructure,
                _ => return Err(()),
            };
            let optional = |key: &str| -> Result<Option<String>, ()> {
                match object.and_then(|o| o.get(key)) {
                    None | Some(Value::Null) => Ok(None),
                    Some(Value::String(v)) if v.len() <= 64 => Ok(Some(v.clone())),
                    _ => Err(()),
                }
            };
            Ok(UtilityEvent::FormatCommit {
                text,
                han_latin: bool_field(object, "han_latin")?,
                han_digit: bool_field(object, "han_digit")?,
                left: optional("left")?,
                right: optional("right")?,
                policy,
            })
        }
        "load_emoji_search" => Ok(UtilityEvent::LoadEmojiSearch(string_field(
            object, "resource",
        )?)),
        "begin_catalog_search" => Ok(UtilityEvent::BeginCatalogSearch {
            search_id: u64_field(object, "search_id")?,
            catalog_revision: u64_field(object, "catalog_revision")?,
            query: string_field(object, "query")?,
        }),
        "search_catalog_batch" => {
            let values = value_field(object, "items")?.as_array().ok_or(())?;
            if values.len() > 50 {
                return Err(());
            }
            let items = values
                .iter()
                .map(|value| {
                    let optional = |key: &str| match value.get(key) {
                        None | Some(Value::Null) => Ok(None),
                        Some(Value::String(s)) => Ok(Some(s.clone())),
                        _ => Err(()),
                    };
                    Ok(engine::utilities::CatalogItem {
                        item: item_from_payload(value)?,
                        abbreviation: optional("abbreviation")?,
                        name: optional("name")?,
                    })
                })
                .collect::<Result<Vec<_>, ()>>()?;
            Ok(UtilityEvent::SearchCatalogBatch {
                search_id: u64_field(object, "search_id")?,
                items,
                complete: bool_field(object, "complete")?,
            })
        }
        "replace_items" => {
            let items = object
                .and_then(|object| object.get("items"))
                .and_then(Value::as_array)
                .ok_or(())?
                .iter()
                .map(item_from_payload)
                .collect::<Result<Vec<_>, _>>()?;
            match (
                object.and_then(|o| o.get("search_id")),
                object.and_then(|o| o.get("catalog_revision")),
            ) {
                (None, None) => Ok(UtilityEvent::ReplaceItems(items)),
                (Some(_), Some(_)) => Ok(UtilityEvent::ReplaceCatalogItems {
                    search_id: u64_field(object, "search_id")?,
                    catalog_revision: u64_field(object, "catalog_revision")?,
                    items,
                }),
                _ => Err(()),
            }
        }
        "select" => Ok(UtilityEvent::Select(
            engine::utilities::ToolToken::from_raw(u64_field(object, "token")?),
        )),
        "commit_applied" => Ok(UtilityEvent::CommitApplied {
            plan_id: u64_field(object, "plan_id")?,
            applied: bool_field(object, "applied")?,
        }),
        "target_changed" => Ok(UtilityEvent::TargetChanged(u64_field(
            object,
            "target_token",
        )?)),
        "privacy_changed" => Ok(UtilityEvent::PrivacyChanged(bool_field(object, "secure")?)),
        _ => Err(()),
    }
}

fn selection_intent(object: Option<&Map<String, Value>>) -> Result<SelectionIntent, ()> {
    match object.and_then(|object| object.get("selection_intent")) {
        None => Ok(SelectionIntent::Passive),
        Some(Value::String(value)) if value == "passive" => Ok(SelectionIntent::Passive),
        Some(Value::String(value)) if value == "explicit" => Ok(SelectionIntent::Explicit),
        _ => Err(()),
    }
}
fn tool_kind(value: &str) -> Result<ToolKind, ()> {
    match value {
        "emoji" => Ok(ToolKind::Emoji),
        "symbol" => Ok(ToolKind::Symbol),
        "clipboard" => Ok(ToolKind::Clipboard),
        "phrase" => Ok(ToolKind::Phrase),
        "calculator" => Ok(ToolKind::Calculator),
        "datetime" => Ok(ToolKind::DateTime),
        _ => Err(()),
    }
}

pub(crate) fn key_event(object: Option<&Map<String, Value>>) -> Result<engine::KeyEvent, ()> {
    match string_field(object, "event")?.as_str() {
        "backspace" => Ok(engine::KeyEvent::Backspace),
        "space" => Ok(engine::KeyEvent::Space),
        "enter" => Ok(engine::KeyEvent::Enter),
        "escape" => Ok(engine::KeyEvent::Escape),
        "char" => {
            let value = u8_field(object, "value")?;
            if !(0x20..=0x7e).contains(&value) {
                return Err(());
            }
            Ok(engine::KeyEvent::Char(value))
        }
        "select" => Ok(engine::KeyEvent::Select(
            u64_field(object, "index")?.try_into().map_err(|_| ())?,
        )),
        _ => Err(()),
    }
}

fn value_field<'a>(object: Option<&'a Map<String, Value>>, name: &str) -> Result<&'a Value, ()> {
    object.and_then(|object| object.get(name)).ok_or(())
}

fn string_field(object: Option<&Map<String, Value>>, name: &str) -> Result<String, ()> {
    value_field(object, name)?
        .as_str()
        .map(str::to_owned)
        .ok_or(())
}

fn bool_field(object: Option<&Map<String, Value>>, name: &str) -> Result<bool, ()> {
    value_field(object, name)?.as_bool().ok_or(())
}

fn u64_field(object: Option<&Map<String, Value>>, name: &str) -> Result<u64, ()> {
    value_field(object, name)?.as_u64().ok_or(())
}

fn u8_field(object: Option<&Map<String, Value>>, name: &str) -> Result<u8, ()> {
    u64_field(object, name)?.try_into().map_err(|_| ())
}

fn i32_field(object: Option<&Map<String, Value>>, name: &str) -> Result<i32, ()> {
    value_field(object, name)?
        .as_i64()
        .and_then(|value| value.try_into().ok())
        .ok_or(())
}

#[derive(Serialize)]
struct FramePayload<'a> {
    version: u32,
    revision: u64,
    mode: &'a str,
    query: &'a str,
    items: Vec<ItemPayload<'a>>,
    selected_index: Option<usize>,
    has_more: bool,
    notice: Option<&'a str>,
    requested_item_ids: &'a [String],
    commit_plan: Option<CommitPayload<'a>>,
    translation: Option<Value>,
    formatted: Option<FormattedPayload<'a>>,
}

#[derive(Serialize)]
struct FormattedPayload<'a> {
    text: &'a str,
    utf16_len: usize,
    inserted_prefix: bool,
    inserted_suffix: bool,
}

#[derive(Serialize)]
struct ItemPayload<'a> {
    id: &'a str,
    label: &'a str,
    text: &'a str,
    kind: &'a str,
    token: u64,
    snapshot_revision: u64,
}

#[derive(Serialize)]
struct CommitPayload<'a> {
    id: u64,
    target_token: u64,
    text: &'a str,
    origin: &'a str,
    format: &'a str,
}

pub(crate) fn encode_frame(
    utility: &engine::utilities::UtilityFrame,
    commit: Option<&engine::utilities::CommitPlan>,
) -> Result<Vec<u8>, crate::abi::LxStatus> {
    let payload = FramePayload {
        version: 1,
        revision: utility.revision,
        mode: match utility.mode {
            engine::utilities::UtilityMode::Closed => "closed",
            engine::utilities::UtilityMode::Tool => "tool",
            engine::utilities::UtilityMode::Translation => "translation",
        },
        query: &utility.query,
        items: utility
            .items
            .iter()
            .map(|item| ItemPayload {
                id: &item.item.id,
                label: &item.item.label,
                text: &item.item.text,
                kind: match item.item.kind {
                    ToolKind::Emoji => "emoji",
                    ToolKind::Symbol => "symbol",
                    ToolKind::Clipboard => "clipboard",
                    ToolKind::Phrase => "phrase",
                    ToolKind::Calculator => "calculator",
                    ToolKind::DateTime => "datetime",
                },
                token: item.token.get(),
                snapshot_revision: item.snapshot_revision,
            })
            .collect(),
        selected_index: utility.selected_index,
        has_more: utility.has_more,
        notice: utility.notice.as_deref(),
        requested_item_ids: &utility.requested_item_ids,
        commit_plan: commit.map(|plan| CommitPayload {
            id: plan.id,
            target_token: plan.target_token,
            text: &plan.text,
            origin: match plan.origin {
                engine::utilities::CommitOrigin::L1 => "l1",
                engine::utilities::CommitOrigin::L2 => "l2",
                engine::utilities::CommitOrigin::EnglishDirect => "english_direct",
                engine::utilities::CommitOrigin::Emoji => "emoji",
                engine::utilities::CommitOrigin::Symbol => "symbol",
                engine::utilities::CommitOrigin::DateTime => "datetime",
                engine::utilities::CommitOrigin::Calculator => "calculator",
                engine::utilities::CommitOrigin::Number => "number",
                engine::utilities::CommitOrigin::Phrase => "phrase",
                engine::utilities::CommitOrigin::Clipboard => "clipboard",
                engine::utilities::CommitOrigin::Translation => "translation",
                engine::utilities::CommitOrigin::Raw => "raw",
            },
            format: match plan.format {
                engine::utilities::FormatPolicy::Eligible => "eligible",
                engine::utilities::FormatPolicy::PreserveRaw => "preserve_raw",
                engine::utilities::FormatPolicy::PreserveAsciiStructure => {
                    "preserve_ascii_structure"
                }
            },
        }),
        translation: utility
            .translation
            .as_ref()
            .map(crate::translation_utilities::snapshot),
        formatted: utility.formatted.as_ref().map(|value| FormattedPayload {
            text: &value.text,
            utf16_len: value.utf16_len,
            inserted_prefix: value.inserted_prefix,
            inserted_suffix: value.inserted_suffix,
        }),
    };
    serde_json::to_vec(&payload).map_err(|_| crate::abi::LxStatus::Internal)
}

pub(crate) fn item_from_payload(value: &Value) -> Result<ToolItem, ()> {
    let object = value.as_object();
    let kind = object
        .and_then(|o| o.get("category").or_else(|| o.get("kind")))
        .and_then(Value::as_str)
        .ok_or(())?;
    Ok(ToolItem {
        id: string_field(object, "id")?,
        label: string_field(object, "label")?,
        text: string_field(object, "text")?,
        kind: tool_kind(kind)?,
    })
}
