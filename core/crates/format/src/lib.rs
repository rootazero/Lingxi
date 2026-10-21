//! `.lx` 数据容器：mmap 只读、零拷贝视图、写入器。
//!
//! 本 crate 是引擎里唯一允许 `unsafe` 的地方（mmap 与 UTF-8 免检视图），
//! 每处 `unsafe` 都必须写明不变量。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod ai_contract;
pub mod commit_contract;
pub mod constants;
pub mod container;
pub mod error;
pub mod layout;
pub mod le;
pub mod meta;
pub mod parse_proof;
pub mod quant;
pub mod symbols;
pub mod view;
pub mod writer;

pub use ai_contract::{L2RegistrationStamp, RawL2Candidate, ValidatedL2Candidate};
pub use container::Container;
pub use error::{Error, Tag};
pub use layout::header::{FORMAT_VERSION, HEADER_LEN, Header, MAGIC};
pub use layout::kind::Kind;
pub use layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};
pub use meta::{META_TAG, Meta, MetaError, Source};
pub use symbols::SENTENCE_START;
pub use view::table::Table;
pub use view::text::Text;
pub use writer::Writer;
