//! `.lx` 数据容器：mmap 只读、零拷贝视图、写入器。
//!
//! 本 crate 是引擎里唯一允许 `unsafe` 的地方（mmap 与 UTF-8 免检视图），
//! 每处 `unsafe` 都必须写明不变量。
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod error;
pub mod layout;
pub mod le;

pub use error::{Error, Tag};
pub use layout::header::{FORMAT_VERSION, HEADER_LEN, Header, MAGIC};
pub use layout::kind::Kind;
