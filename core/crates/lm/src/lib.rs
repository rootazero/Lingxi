//! 词级 bigram 语言模型的只读视图：`BOFF` 偏移、`BSUC` 后继、`SSUC` 句首后继。
//! 只依赖 format；词 id 就是词库槽下标，本 crate 不知道词文本。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod character;
pub mod error;
pub mod model;
pub mod record;
pub mod tables;

pub use character::{CharTables, CharacterModel};
pub use error::Error;
pub use model::LanguageModel;
pub use record::{
    Successor, TAG_BOFF, TAG_BSUC, TAG_CHBH, TAG_CHBI, TAG_CHSI, TAG_CHST, TAG_CHTO, TAG_CHTR,
    TAG_SSUC,
};
pub use tables::LmTables;
