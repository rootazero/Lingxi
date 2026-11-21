//! 拼音层：音节表、全拼 DAG 边、双拼解码。平台无关，零依赖。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod correction;
pub mod fuzzy;
pub mod keyboard;
pub mod nine_key;
pub mod quanpin;
pub mod registry;
pub mod scheme;
pub mod shuangpin;
pub mod spec;
pub mod syllable;

pub use fuzzy::{FUZZY_RULES, FuzzyMask, FuzzyRule, fuzzy_of};
pub use scheme::{BuiltinDoublePinyin, DoublePinyinScheme, InputScheme};
pub use shuangpin::Scheme;
pub use spec::{Edge, EdgeOptions, SpellingKind, SyllableSpec};
pub use syllable::{
    INITIALS, SYLLABLE_COUNT, SYLLABLES, TABLE_HASH, is_initial, prefix_range, syllable,
    syllable_id, table_hash, table_text,
};
