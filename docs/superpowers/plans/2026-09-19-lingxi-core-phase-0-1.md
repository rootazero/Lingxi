# 灵犀核心引擎 计划 1（分期 0 + 1）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 建起 `lingxi-core` workspace，交付 `.lx` 容器、拼音音节层（全拼 + 小鹤双拼）、mmap 词库与查询、最小引擎（前缀候选）和命令行，在样例词库上把小鹤 `hcde` 打出「好的」。

**Architecture:** 五个 crate 单向依赖：`lingxi-format`（容器与零拷贝视图）→ `lingxi-pinyin`（音节表、DAG 边、双拼解码）→ `lingxi-dict`（排序键数组上的区间收窄查询）→ `lingxi-engine`（音节路径枚举、前缀候选、Frame）→ `lingxi-cli`。本计划不含语言模型与整句转换（计划 3）、学习（计划 4）、数据生产（计划 2）；但 `KeyEvent`/`Frame`/`Candidate`/`TextRef` 等公共类型在这里一次定型，后续计划只扩展不改名。

**Tech Stack:** Rust 1.96.0（edition 2024）、zerocopy 0.8（derive）、memmap2 0.9、thiserror 2、clap 4（仅 CLI）、proptest 1.11 与 assert_cmd 2（仅测试）、cargo-llvm-cov、cargo-audit。

**Spec:** `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`（本计划覆盖第 5、6、7.1–7.3、7.5、10、11 节里分期 0 与 1 的部分）

## Global Constraints

- Rust stable 1.96.0，edition 2024，`rust-toolchain.toml` 钉版本；许可 `MIT OR Apache-2.0`。
- 引擎及其依赖不调用任何系统 API、不联网；文件 I/O 只出现在明确的加载与落盘入口。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`（门面）。`serde` 只准出现在 `tools/` 与 `lingxi-cli`；`tokio` 不进任何引擎 crate；`rayon` 只准在 `tools/`。
- `unsafe` 只允许出现在 `lingxi-format` 的视图代码，每处注明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）；测试模块用 `#![cfg_attr(test, allow(...))]` 放开。
- 每个源文件 200–400 行，上限 800；函数 50 行内；嵌套不超过 4 层。
- 引擎对外接口按值返回新对象，不暴露内部可变引用。按键处理永不 panic、永不返回错误。
- 测试覆盖率 ≥ 80%（`cargo llvm-cov --fail-under-lines 80`）。
- 不引入 GPL 代码；本计划不接触任何 rime-ice 数据文件。
- 提交信息 `<type>: <description>`，type ∈ feat/fix/refactor/docs/test/chore/perf/ci；**不加任何署名行**（用户全局规则）。每个任务结束前 `cargo fmt --all` 与 `cargo clippy --all-targets -- -D warnings` 必须干净。
- 所有命令在仓库根 `/Volumes/TBU/Workspace/Resonance/lingxi-core` 执行。

---

## 文件结构

```
lingxi-core/
├── Cargo.toml                         workspace：成员、共享依赖版本、lint 配置
├── rust-toolchain.toml                钉 1.96.0，含 rustfmt/clippy/llvm-tools，iOS target
├── .gitignore  LICENSE-MIT  LICENSE-APACHE  README.md  CLAUDE.md
├── .github/workflows/ci.yml           fmt / clippy / test / llvm-cov / audit / iOS check
├── assets/sample/sample.tsv           44 条手写样例词库（测试与 CLI 演示）
├── crates/lingxi-format/src/
│   ├── lib.rs        导出；本 crate 唯一允许 unsafe
│   ├── le.rs         小端无对齐整数别名 U16/U32/U64
│   ├── error.rs      Error / Tag
│   ├── layout/{mod,kind,header,section}.rs   Kind、32 字节 Header、24 字节 SectionEntry
│   ├── container.rs  Container：Vec 或 mmap 后端、分节表校验、按 tag 取字节
│   ├── writer.rs     Writer：分节 8 字节对齐打包
│   ├── view/{mod,table,text}.rs   Table<T> / Text：Owned 与 Mapped 两种后端
│   ├── quant.rs      对数概率 u16 量化
│   └── meta.rs       META 节的 TOML 渲染（引擎不解析）
├── crates/lingxi-pinyin/src/
│   ├── lib.rs        #![forbid(unsafe_code)]
│   ├── syllable.rs   414 音节表、id 与前缀区间、TABLE_HASH、声母表
│   ├── spec.rs       SyllableSpec / Edge
│   ├── quanpin.rs    全拼 DAG 边（撇号折进前一音节）
│   ├── shuangpin/{mod,scheme,xiaohe}.rs   表驱动 Scheme、小鹤表、双拼边
│   └── scheme.rs     InputScheme 枚举：edges_at / placeholder_len / by_name
├── crates/lingxi-dict/src/
│   ├── lib.rs  error.rs
│   ├── record.rs     KeyIndex(11B) / Slot(8B) / WordId / 分节 tag
│   ├── entry.rs      Entry 与注音解析
│   ├── dictionary.rs Dictionary 结构、按 id 取词
│   ├── build.rs      from_entries：排序、去重、logp、构表
│   ├── tsv.rs        TSV 导入
│   ├── lookup.rs     按位置区间收窄 + 线性扫描
│   └── lx.rs         写入 / 从容器打开 / 音节表哈希校验
├── crates/lingxi-engine/src/
│   ├── lib.rs  error.rs  constants.rs  config.rs
│   ├── types.rs      KeyEvent / Frame / PreeditSegment / Candidate / TextRef / CandidateKind
│   ├── base.rs       Base：按扩展名打开 .tsv 或 .lx
│   ├── dag.rs        paths_from：从起点枚举音节路径
│   ├── candidates/{mod,prefix}.rs   前缀候选排序与去重
│   ├── preedit.rs    按最优路径分组 preedit
│   └── engine.rs     Engine：handle / frame / candidates / reset / resolve
├── crates/lingxi-dict/tests/lookup_prop.rs      查询与暴力过滤一致的属性测试
├── crates/lingxi-engine/tests/golden.rs         样例词库端到端
├── crates/lingxi-engine/tests/engine_prop.rs    任意事件流不 panic
├── crates/lingxi-cli/tests/cli.rs               二进制集成测试
└── crates/lingxi-cli/src/{main.rs, commands/{mod,query,pack}.rs}   二进制名 lingxi
```

---

### Task 1: workspace 骨架、CI 与 `.lx` Header

**Files:**
- Create: `Cargo.toml`, `rust-toolchain.toml`, `.gitignore`, `LICENSE-MIT`, `LICENSE-APACHE`, `README.md`, `CLAUDE.md`, `.github/workflows/ci.yml`
- Create: `crates/lingxi-format/Cargo.toml`, `crates/lingxi-format/src/lib.rs`, `src/le.rs`, `src/error.rs`, `src/layout/mod.rs`, `src/layout/kind.rs`, `src/layout/header.rs`

**Interfaces:**
- Produces: `lingxi_format::le::{U16, U32, U64}`；`lingxi_format::{Error, Tag}`；`Kind::{Base, Learning}` 与 `Kind::from_u16(u16) -> Option<Kind>`、`Kind::as_u16(self) -> u16`；`Header { magic, version, kind, section_count, build_id, syllable_hash }`、`Header::new(Kind, u32, u64, u64)`、`Header::parse(&[u8]) -> Result<Header, Error>`、`Header::kind(&self) -> Kind`；常量 `MAGIC`、`FORMAT_VERSION = 1`、`HEADER_LEN = 32`。

- [ ] **Step 1: 建 workspace 与配置文件**

`Cargo.toml`：

```toml
[workspace]
resolver = "3"
members = ["crates/*"]

[workspace.package]
version = "0.1.0"
edition = "2024"
rust-version = "1.96"
license = "MIT OR Apache-2.0"

[workspace.dependencies]
lingxi-format = { path = "crates/lingxi-format" }
lingxi-pinyin = { path = "crates/lingxi-pinyin" }
lingxi-dict = { path = "crates/lingxi-dict" }
lingxi-engine = { path = "crates/lingxi-engine" }
thiserror = "2.0"
zerocopy = { version = "0.8", features = ["derive"] }
memmap2 = "0.9"
proptest = "1.11"
clap = { version = "4.5", features = ["derive"] }
assert_cmd = "2.0"
tempfile = "3"

[workspace.lints.clippy]
all = { level = "warn", priority = -1 }
unwrap_used = "deny"
expect_used = "deny"

[profile.release]
lto = "thin"
codegen-units = 1
```

`rust-toolchain.toml`：

```toml
[toolchain]
channel = "1.96.0"
components = ["rustfmt", "clippy", "llvm-tools-preview"]
targets = ["aarch64-apple-ios"]
```

`.gitignore`：

```
/target
/data/
*.lx
!assets/**/*.lx
.DS_Store
```

`LICENSE-MIT`：

```
MIT License

Copyright (c) 2026 Lingxi contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

`LICENSE-APACHE`：标准 Apache-2.0 全文，从本机 cargo 缓存复制：

```bash
cp "$(ls -d ~/.cargo/registry/src/*/memmap2-0.9.*/ | head -1)LICENSE-APACHE" LICENSE-APACHE
head -3 LICENSE-APACHE   # 应显示 "Apache License / Version 2.0, January 2004"
```

`README.md`：

```markdown
# lingxi-core

灵犀（Resonance）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼到候选词。

- 设计：`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`
- 计划：`docs/superpowers/plans/`

```bash
cargo test --workspace
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
```

许可：MIT OR Apache-2.0。
```

`CLAUDE.md`：

```markdown
# lingxi-core

灵犀中文输入法的核心引擎，平台无关的 Rust workspace。设计见 `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`，计划见 `docs/superpowers/plans/`。

## 硬约束
- 引擎 crate（lingxi-format / pinyin / dict / lm / engine / learning）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进引擎；rayon 只准在 tools/。
- unsafe 只允许在 lingxi-format，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
- 非测试代码禁 unwrap/expect（clippy deny）。
- 文件 200–400 行、上限 800；函数 50 行内；嵌套 ≤ 4 层。
- 引擎对外接口按值返回新对象；按键处理永不 panic、永不返回错误。
- 覆盖率 ≥ 80%。
- 不引入 GPL 代码；GPL 数据只能经 lx-build 导入器进入可下载的 base.lx。

## 常用命令
```bash
cargo test --workspace
cargo clippy --all-targets -- -D warnings
cargo fmt --all
cargo llvm-cov --workspace --fail-under-lines 80
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
cargo check -p lingxi-engine --target aarch64-apple-ios
```

## 提交
`<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci。不加署名行。交流用中文，标识符用英文。
```

`.github/workflows/ci.yml`：

```yaml
name: ci
on:
  push:
    branches: [main]
  pull_request:
jobs:
  check:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install toolchain from rust-toolchain.toml
        run: rustup toolchain install 1.96.0 --profile minimal --component rustfmt,clippy,llvm-tools-preview --target aarch64-apple-ios
      - uses: taiki-e/install-action@v2
        with:
          tool: cargo-llvm-cov,cargo-audit
      - run: cargo fmt --all --check
      - run: cargo clippy --all-targets --all-features -- -D warnings
      - run: cargo test --workspace
      - run: cargo llvm-cov --workspace --fail-under-lines 80
      - run: cargo audit
      - run: cargo check -p lingxi-engine --target aarch64-apple-ios
```

- [ ] **Step 2: 建 `lingxi-format` crate 骨架（不含 Header）**

`crates/lingxi-format/Cargo.toml`：

```toml
[package]
name = "lingxi-format"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = ".lx 数据容器：mmap 读、零拷贝视图、写入器"

[lints]
workspace = true

[dependencies]
thiserror.workspace = true
zerocopy.workspace = true
memmap2.workspace = true

[dev-dependencies]
tempfile.workspace = true
```

`crates/lingxi-format/src/lib.rs`：

```rust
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
```

`crates/lingxi-format/src/le.rs`：

```rust
//! 小端无对齐整数别名。所有磁盘结构体只用这些类型，保证结构体无填充、任意偏移可读。
use zerocopy::byteorder::LittleEndian;

pub type U16 = zerocopy::byteorder::U16<LittleEndian>;
pub type U32 = zerocopy::byteorder::U32<LittleEndian>;
pub type U64 = zerocopy::byteorder::U64<LittleEndian>;
```

`crates/lingxi-format/src/error.rs`：

```rust
//! 容器层错误。加载路径全部返回 `Result`；按键路径不经过这里。

/// 分节标签，四个 ASCII 字节。
pub type Tag = [u8; 4];

fn tag_display(tag: &Tag) -> String {
    String::from_utf8_lossy(tag).into_owned()
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("bad magic; not a .lx file")]
    BadMagic,
    #[error("unsupported format version {0}")]
    UnsupportedVersion(u16),
    #[error("unknown container kind {0}")]
    UnknownKind(u16),
    #[error("file too small: {0} bytes")]
    TooSmall(usize),
    #[error("section {} lies outside the file", tag_display(.0))]
    SectionOutOfBounds(Tag),
    #[error("section {} is not 8-byte aligned", tag_display(.0))]
    Misaligned(Tag),
    #[error("section {} missing", tag_display(.0))]
    MissingSection(Tag),
    #[error("section {} has {len} bytes, not a multiple of {elem}", tag_display(.tag))]
    BadTableSize { tag: Tag, len: usize, elem: usize },
    #[error("section {} is not valid UTF-8", tag_display(.0))]
    BadUtf8(Tag),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
```

`crates/lingxi-format/src/layout/mod.rs`：

```rust
//! 磁盘布局：Header 与分节表。所有结构体 `repr(C)`、无填充、小端。
pub mod header;
pub mod kind;
```

`crates/lingxi-format/src/layout/kind.rs`：

```rust
/// 容器种类，写在 Header 里。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u16)]
pub enum Kind {
    /// 基础数据：词库 + 语言模型（seed.lx / base.lx）。
    Base = 1,
    /// 预留给学习数据的二进制形式。
    Learning = 2,
}

impl Kind {
    pub fn from_u16(value: u16) -> Option<Kind> {
        match value {
            1 => Some(Kind::Base),
            2 => Some(Kind::Learning),
            _ => None,
        }
    }

    pub fn as_u16(self) -> u16 {
        self as u16
    }
}

#[cfg(test)]
mod tests {
    use super::Kind;

    #[test]
    fn round_trips_known_kinds() {
        assert_eq!(Kind::from_u16(Kind::Base.as_u16()), Some(Kind::Base));
        assert_eq!(Kind::from_u16(Kind::Learning.as_u16()), Some(Kind::Learning));
        assert_eq!(Kind::from_u16(0), None);
        assert_eq!(Kind::from_u16(9), None);
    }
}
```

- [ ] **Step 3: 写 Header 的失败测试**

`crates/lingxi-format/src/layout/header.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use zerocopy::IntoBytes;

    #[test]
    fn header_is_32_bytes() {
        assert_eq!(std::mem::size_of::<Header>(), HEADER_LEN);
    }

    #[test]
    fn round_trips() {
        let header = Header::new(Kind::Base, 3, 7, 9);
        let parsed = Header::parse(header.as_bytes()).unwrap();
        assert_eq!(parsed, header);
        assert_eq!(parsed.kind(), Kind::Base);
        assert_eq!(parsed.section_count.get(), 3);
        assert_eq!(parsed.build_id.get(), 7);
        assert_eq!(parsed.syllable_hash.get(), 9);
    }

    #[test]
    fn rejects_bad_magic() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.magic = *b"NOTLINGX";
        assert!(matches!(Header::parse(header.as_bytes()), Err(Error::BadMagic)));
    }

    #[test]
    fn rejects_unknown_version() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.version = U16::new(2);
        assert!(matches!(Header::parse(header.as_bytes()), Err(Error::UnsupportedVersion(2))));
    }

    #[test]
    fn rejects_unknown_kind() {
        let mut header = Header::new(Kind::Base, 0, 0, 0);
        header.kind = U16::new(9);
        assert!(matches!(Header::parse(header.as_bytes()), Err(Error::UnknownKind(9))));
    }

    #[test]
    fn rejects_short_input() {
        assert!(matches!(Header::parse(&[0u8; 10]), Err(Error::TooSmall(10))));
    }
}
```

- [ ] **Step 4: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-format`
Expected: 编译错误，`Header`、`HEADER_LEN` 未定义。

- [ ] **Step 5: 实现 Header**

在 `header.rs` 测试模块上方加入：

```rust
//! 32 字节文件头。
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

use crate::error::Error;
use crate::layout::kind::Kind;
use crate::le::{U16, U32, U64};

pub const MAGIC: [u8; 8] = *b"LINGXI\0\0";
pub const FORMAT_VERSION: u16 = 1;
pub const HEADER_LEN: usize = 32;

#[derive(FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Header {
    pub magic: [u8; 8],
    pub version: U16,
    pub kind: U16,
    pub section_count: U32,
    pub build_id: U64,
    /// `lingxi-pinyin` 静态音节表的 FNV-1a 哈希；不匹配的文件拒绝加载。
    pub syllable_hash: U64,
}

const _: () = assert!(std::mem::size_of::<Header>() == HEADER_LEN);

impl Header {
    pub fn new(kind: Kind, section_count: u32, build_id: u64, syllable_hash: u64) -> Header {
        Header {
            magic: MAGIC,
            version: U16::new(FORMAT_VERSION),
            kind: U16::new(kind.as_u16()),
            section_count: U32::new(section_count),
            build_id: U64::new(build_id),
            syllable_hash: U64::new(syllable_hash),
        }
    }

    /// 从文件开头解析并校验魔数、版本、种类；返回 32 字节的拷贝。
    pub fn parse(bytes: &[u8]) -> Result<Header, Error> {
        let head = bytes.get(..HEADER_LEN).ok_or(Error::TooSmall(bytes.len()))?;
        let header = Header::read_from_bytes(head).map_err(|_| Error::TooSmall(bytes.len()))?;
        if header.magic != MAGIC {
            return Err(Error::BadMagic);
        }
        let version = header.version.get();
        if version != FORMAT_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = header.kind.get();
        Kind::from_u16(kind).ok_or(Error::UnknownKind(kind))?;
        Ok(header)
    }

    /// 只在 `parse` 或 `new` 之后调用，种类必然合法；兜底值不会被触达。
    pub fn kind(&self) -> Kind {
        Kind::from_u16(self.kind.get()).unwrap_or(Kind::Base)
    }
}
```

- [ ] **Step 6: 运行测试，确认通过**

Run: `cargo test -p lingxi-format`
Expected: 7 个测试通过（kind 1 个，header 6 个）。

- [ ] **Step 7: 格式化、lint，提交**

```bash
cargo fmt --all
cargo clippy --all-targets -- -D warnings
git add -A
git commit -m "chore: workspace 骨架、CI 与 .lx Header"
```

---

### Task 2: 分节表与 Container

**Files:**
- Create: `crates/lingxi-format/src/layout/section.rs`, `crates/lingxi-format/src/container.rs`
- Modify: `crates/lingxi-format/src/layout/mod.rs`（加 `pub mod section;`），`crates/lingxi-format/src/lib.rs`（加 `pub mod container;` 与 `pub use container::Container; pub use layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};`）

**Interfaces:**
- Consumes: Task 1 的 `Header`、`Error`、`Tag`、`le`。
- Produces: `SectionEntry { tag, reserved, offset: U64, len: U64 }`、`SectionEntry::new(Tag, u64, u64)`、`SECTION_ENTRY_LEN = 24`、`ALIGN = 8`；`Container::from_vec(Vec<u8>) -> Result<Container, Error>`、`Container::open(&Path) -> Result<Container, Error>`、`header(&self) -> &Header`、`bytes(&self) -> &[u8]`、`sections(&self) -> &[SectionEntry]`、`section_range(&self, Tag) -> Option<Range<usize>>`、`section(&self, Tag) -> Option<&[u8]>`、`require(&self, Tag) -> Result<&[u8], Error>`。

- [ ] **Step 1: 写 SectionEntry 与失败测试**

`crates/lingxi-format/src/layout/section.rs`：

```rust
//! 分节表条目：24 字节，正文偏移 8 字节对齐。
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

use crate::error::Tag;
use crate::le::U64;

pub const SECTION_ENTRY_LEN: usize = 24;
pub const ALIGN: usize = 8;

#[derive(FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct SectionEntry {
    pub tag: Tag,
    pub reserved: [u8; 4],
    pub offset: U64,
    pub len: U64,
}

const _: () = assert!(std::mem::size_of::<SectionEntry>() == SECTION_ENTRY_LEN);

impl SectionEntry {
    pub fn new(tag: Tag, offset: u64, len: u64) -> SectionEntry {
        SectionEntry { tag, reserved: [0; 4], offset: U64::new(offset), len: U64::new(len) }
    }
}
```

`crates/lingxi-format/src/container.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use zerocopy::IntoBytes;

    /// 手工拼一个文件：Header + 分节表 + 从 `body_at` 开始的正文。
    fn buffer(entries: &[(Tag, u64, u64)], body: &[u8], body_at: usize) -> Vec<u8> {
        let header = Header::new(Kind::Base, entries.len() as u32, 1, 2);
        let mut out = header.as_bytes().to_vec();
        for (tag, offset, len) in entries {
            out.extend_from_slice(SectionEntry::new(*tag, *offset, *len).as_bytes());
        }
        out.resize(body_at, 0);
        out.extend_from_slice(body);
        out
    }

    #[test]
    fn reads_section_by_tag() {
        let container = Container::from_vec(buffer(&[(*b"TEST", 56, 5)], b"hello", 56)).unwrap();
        assert_eq!(container.section(*b"TEST"), Some(&b"hello"[..]));
        assert_eq!(container.section_range(*b"TEST"), Some(56..61));
        assert_eq!(container.header().build_id.get(), 1);
        assert_eq!(container.sections().len(), 1);
        assert_eq!(container.section(*b"NOPE"), None);
        assert!(matches!(container.require(*b"NOPE"), Err(Error::MissingSection(_))));
    }

    #[test]
    fn rejects_section_past_end_of_file() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 56, 50)], b"hello", 56));
        assert!(matches!(result, Err(Error::SectionOutOfBounds(tag)) if &tag == b"TEST"));
    }

    #[test]
    fn rejects_section_overlapping_table() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 32, 8)], b"hello", 56));
        assert!(matches!(result, Err(Error::SectionOutOfBounds(_))));
    }

    #[test]
    fn rejects_misaligned_section() {
        let result = Container::from_vec(buffer(&[(*b"TEST", 60, 1)], b"hellohello", 56));
        assert!(matches!(result, Err(Error::Misaligned(_))));
    }

    #[test]
    fn rejects_truncated_section_table() {
        let mut bytes = buffer(&[(*b"TEST", 56, 5)], b"hello", 56);
        bytes[12..16].copy_from_slice(&2u32.to_le_bytes()); // section_count 在偏移 12；改成 2，但表只有一条
        bytes.truncate(61);
        assert!(matches!(Container::from_vec(bytes), Err(Error::TooSmall(_))));
    }

    #[test]
    fn opens_file_with_mmap() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("t.lx");
        std::fs::write(&path, buffer(&[(*b"TEST", 56, 5)], b"hello", 56)).unwrap();
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"TEST"), Some(&b"hello"[..]));
    }

    #[test]
    fn open_reports_io_error() {
        assert!(matches!(Container::open(std::path::Path::new("/nonexistent/x.lx")), Err(Error::Io(_))));
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-format container`
Expected: 编译错误，`Container` 未定义。

- [ ] **Step 3: 实现 Container**

在 `container.rs` 测试模块上方加入：

```rust
//! 容器：Vec 或 mmap 两种后端，打开时校验 Header 与分节表，之后按 tag 取字节切片。
use std::ops::Range;
use std::path::Path;

use memmap2::Mmap;
use zerocopy::FromBytes;

use crate::error::{Error, Tag};
use crate::layout::header::{HEADER_LEN, Header};
use crate::layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};

enum Bytes {
    Owned(Vec<u8>),
    Mapped(Mmap),
}

impl Bytes {
    fn as_slice(&self) -> &[u8] {
        match self {
            Bytes::Owned(vec) => vec,
            Bytes::Mapped(map) => map,
        }
    }
}

pub struct Container {
    bytes: Bytes,
    header: Header,
    sections: Vec<SectionEntry>,
}

impl Container {
    pub fn from_vec(bytes: Vec<u8>) -> Result<Container, Error> {
        Container::build(Bytes::Owned(bytes))
    }

    /// 只读映射整个文件。
    pub fn open(path: &Path) -> Result<Container, Error> {
        let file = std::fs::File::open(path)?;
        // SAFETY: 只读映射。数据文件只会被整体替换（写临时文件再 rename），
        // 从不就地修改，因此映射期间内容不会变化（spec 6.1）。
        let map = unsafe { Mmap::map(&file)? };
        Container::build(Bytes::Mapped(map))
    }

    fn build(bytes: Bytes) -> Result<Container, Error> {
        let header = Header::parse(bytes.as_slice())?;
        let count = usize::try_from(header.section_count.get()).map_err(|_| Error::TooSmall(0))?;
        let sections = parse_sections(bytes.as_slice(), count)?;
        Ok(Container { bytes, header, sections })
    }

    pub fn header(&self) -> &Header {
        &self.header
    }

    pub fn bytes(&self) -> &[u8] {
        self.bytes.as_slice()
    }

    pub fn sections(&self) -> &[SectionEntry] {
        &self.sections
    }

    /// 分节在文件里的字节范围；构造时已校验在界内。
    pub fn section_range(&self, tag: Tag) -> Option<Range<usize>> {
        let entry = self.sections.iter().find(|entry| entry.tag == tag)?;
        let start = usize::try_from(entry.offset.get()).ok()?;
        let len = usize::try_from(entry.len.get()).ok()?;
        Some(start..start + len)
    }

    pub fn section(&self, tag: Tag) -> Option<&[u8]> {
        self.section_range(tag).map(|range| &self.bytes()[range])
    }

    pub fn require(&self, tag: Tag) -> Result<&[u8], Error> {
        self.section(tag).ok_or(Error::MissingSection(tag))
    }
}

fn parse_sections(data: &[u8], count: usize) -> Result<Vec<SectionEntry>, Error> {
    let table_end = HEADER_LEN + count * SECTION_ENTRY_LEN;
    let table = data.get(HEADER_LEN..table_end).ok_or(Error::TooSmall(data.len()))?;
    let entries = <[SectionEntry]>::ref_from_bytes(table).map_err(|_| Error::TooSmall(data.len()))?;
    for entry in entries {
        validate_entry(entry, data.len(), table_end)?;
    }
    Ok(entries.to_vec())
}

fn validate_entry(entry: &SectionEntry, file_len: usize, table_end: usize) -> Result<(), Error> {
    let out_of_bounds = Error::SectionOutOfBounds(entry.tag);
    let start = usize::try_from(entry.offset.get()).map_err(|_| Error::SectionOutOfBounds(entry.tag))?;
    let len = usize::try_from(entry.len.get()).map_err(|_| Error::SectionOutOfBounds(entry.tag))?;
    let end = start.checked_add(len).ok_or(out_of_bounds)?;
    if start < table_end || end > file_len {
        return Err(Error::SectionOutOfBounds(entry.tag));
    }
    if start % ALIGN != 0 {
        return Err(Error::Misaligned(entry.tag));
    }
    Ok(())
}
```

并在 `layout/mod.rs` 加 `pub mod section;`，在 `lib.rs` 加：

```rust
pub mod container;
pub use container::Container;
pub use layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-format`
Expected: 全部通过（含 container 7 个）。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(format): 分节表与 Container 加载校验"
```

---

### Task 3: Writer 与写读往返

**Files:**
- Create: `crates/lingxi-format/src/writer.rs`
- Modify: `crates/lingxi-format/src/lib.rs`（加 `pub mod writer; pub use writer::Writer;`）

**Interfaces:**
- Consumes: Task 1–2 的 `Header`、`SectionEntry`、`Container`、`Kind`。
- Produces: `Writer::new(Kind, build_id: u64, syllable_hash: u64) -> Writer`；`add_bytes(&mut self, Tag, Vec<u8>) -> &mut Self`；`add_text(&mut self, Tag, &str) -> &mut Self`；`add_table<T: IntoBytes + Immutable>(&mut self, Tag, &[T]) -> &mut Self`；`finish(&self) -> Vec<u8>`；`write_to(&self, &Path) -> Result<(), Error>`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-format/src/writer.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::Container;
    use crate::layout::kind::Kind;
    use crate::layout::section::SectionEntry;
    use zerocopy::IntoBytes;

    #[test]
    fn lays_sections_out_8_byte_aligned() {
        let mut writer = Writer::new(Kind::Base, 42, 7);
        writer.add_bytes(*b"AAAA", vec![1, 2, 3, 4, 5]).add_text(*b"BBBB", "xyz");
        let bytes = writer.finish();
        assert_eq!(bytes.len(), 91); // 32 + 2*24 = 80; AAAA 80..85; BBBB 88..91
        let container = Container::from_vec(bytes).unwrap();
        let sections = container.sections();
        assert_eq!(sections[0].offset.get(), 80);
        assert_eq!(sections[1].offset.get(), 88);
        assert_eq!(container.section(*b"AAAA"), Some(&[1u8, 2, 3, 4, 5][..]));
        assert_eq!(container.section(*b"BBBB"), Some(&b"xyz"[..]));
        assert_eq!(container.header().build_id.get(), 42);
        assert_eq!(container.header().syllable_hash.get(), 7);
    }

    #[test]
    fn add_table_round_trips_records() {
        let items = [SectionEntry::new(*b"abcd", 1, 2), SectionEntry::new(*b"efgh", 3, 4)];
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_table(*b"TBL0", &items);
        let container = Container::from_vec(writer.finish()).unwrap();
        assert_eq!(container.section(*b"TBL0"), Some(items.as_bytes()));
    }

    #[test]
    fn empty_writer_is_a_valid_file() {
        let container = Container::from_vec(Writer::new(Kind::Learning, 0, 0).finish()).unwrap();
        assert!(container.sections().is_empty());
        assert_eq!(container.header().kind(), Kind::Learning);
    }

    #[test]
    fn write_to_then_open() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("w.lx");
        let mut writer = Writer::new(Kind::Base, 1, 1);
        writer.add_text(*b"META", "name = \"x\"\n");
        writer.write_to(&path).unwrap();
        let container = Container::open(&path).unwrap();
        assert_eq!(container.section(*b"META"), Some(&b"name = \"x\"\n"[..]));
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-format writer`
Expected: 编译错误，`Writer` 未定义。

- [ ] **Step 3: 实现 Writer**

在 `writer.rs` 测试模块上方加入：

```rust
//! 把内存里的分节打包成 `.lx` 字节：Header、分节表、8 字节对齐的正文。
use std::path::Path;

use zerocopy::{Immutable, IntoBytes};

use crate::error::{Error, Tag};
use crate::layout::header::{HEADER_LEN, Header};
use crate::layout::kind::Kind;
use crate::layout::section::{ALIGN, SECTION_ENTRY_LEN, SectionEntry};

pub struct Writer {
    kind: Kind,
    build_id: u64,
    syllable_hash: u64,
    sections: Vec<(Tag, Vec<u8>)>,
}

impl Writer {
    pub fn new(kind: Kind, build_id: u64, syllable_hash: u64) -> Writer {
        Writer { kind, build_id, syllable_hash, sections: Vec::new() }
    }

    pub fn add_bytes(&mut self, tag: Tag, bytes: Vec<u8>) -> &mut Self {
        self.sections.push((tag, bytes));
        self
    }

    pub fn add_text(&mut self, tag: Tag, text: &str) -> &mut Self {
        self.add_bytes(tag, text.as_bytes().to_vec())
    }

    pub fn add_table<T: IntoBytes + Immutable>(&mut self, tag: Tag, items: &[T]) -> &mut Self {
        self.add_bytes(tag, items.as_bytes().to_vec())
    }

    pub fn finish(&self) -> Vec<u8> {
        let count = self.sections.len();
        let header = Header::new(self.kind, count as u32, self.build_id, self.syllable_hash);
        let table_end = HEADER_LEN + count * SECTION_ENTRY_LEN;
        let mut out = header.as_bytes().to_vec();
        out.resize(table_end, 0);
        let mut entries = Vec::with_capacity(count);
        for (tag, body) in &self.sections {
            let start = align_up(out.len(), ALIGN);
            out.resize(start, 0);
            out.extend_from_slice(body);
            entries.push(SectionEntry::new(*tag, start as u64, body.len() as u64));
        }
        out[HEADER_LEN..table_end].copy_from_slice(entries.as_bytes());
        out
    }

    pub fn write_to(&self, path: &Path) -> Result<(), Error> {
        std::fs::write(path, self.finish())?;
        Ok(())
    }
}

fn align_up(value: usize, align: usize) -> usize {
    value.div_ceil(align) * align
}
```

`lib.rs` 加 `pub mod writer;` 与 `pub use writer::Writer;`。

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-format`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(format): Writer 打包与写读往返"
```

---
### Task 4: 零拷贝视图 `Table<T>` / `Text`、量化与 META

**Files:**
- Create: `crates/lingxi-format/src/view/mod.rs`, `src/view/table.rs`, `src/view/text.rs`, `src/quant.rs`, `src/meta.rs`
- Modify: `crates/lingxi-format/src/lib.rs`

**Interfaces:**
- Consumes: Task 2–3 的 `Container`、`Writer`、`Error`、`Tag`。
- Produces: `Table<T>::{owned(Vec<T>), mapped(Arc<Container>, Tag) -> Result<Table<T>, Error>, as_slice(&self) -> &[T]}` 且 `Deref<Target = [T]>`（`T: FromBytes + Immutable + KnownLayout + Unaligned`）；`Text::{owned(String), mapped(Arc<Container>, Tag) -> Result<Text, Error>, as_str(&self) -> &str}` 且 `Deref<Target = str>`；`quant::{LOGP_MIN = -20.0, encode_logp(f32) -> u16, decode_logp(u16) -> f32}`；`meta::{META_TAG, Meta { name, license, attribution, sources, entries, build_id }, Meta::to_toml(&self) -> String}`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-format/src/view/mod.rs`：

```rust
//! 零拷贝视图：`Owned` 来自解析或构建，`Mapped` 来自容器分节；使用方不区分。
pub mod table;
pub mod text;
```

`crates/lingxi-format/src/view/table.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use crate::le::U32;
    use crate::writer::Writer;
    use zerocopy::IntoBytes;

    fn container_with(tag: Tag, bytes: Vec<u8>) -> Arc<Container> {
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_bytes(tag, bytes);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    #[test]
    fn owned_and_mapped_agree() {
        let values = vec![U32::new(1), U32::new(2), U32::new(3)];
        let container = container_with(*b"NUMS", values.as_bytes().to_vec());
        let mapped = Table::<U32>::mapped(container, *b"NUMS").unwrap();
        let owned = Table::owned(values);
        assert_eq!(&*owned, &*mapped);
        assert_eq!(mapped.len(), 3);
        assert_eq!(mapped[1].get(), 2);
    }

    #[test]
    fn rejects_size_not_multiple_of_element() {
        let container = container_with(*b"NUMS", vec![0; 5]);
        let result = Table::<U32>::mapped(container, *b"NUMS");
        assert!(matches!(result, Err(Error::BadTableSize { len: 5, elem: 4, .. })));
    }

    #[test]
    fn rejects_missing_section() {
        let container = container_with(*b"NUMS", vec![0; 4]);
        assert!(matches!(Table::<U32>::mapped(container, *b"NOPE"), Err(Error::MissingSection(_))));
    }

    #[test]
    fn empty_section_is_empty_table() {
        let container = container_with(*b"NUMS", Vec::new());
        assert!(Table::<U32>::mapped(container, *b"NUMS").unwrap().is_empty());
    }
}
```

`crates/lingxi-format/src/view/text.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::kind::Kind;
    use crate::writer::Writer;

    fn container_with(tag: Tag, bytes: Vec<u8>) -> Arc<Container> {
        let mut writer = Writer::new(Kind::Base, 0, 0);
        writer.add_bytes(tag, bytes);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    #[test]
    fn mapped_text_reads_back() {
        let container = container_with(*b"TEXT", "你好，lingxi".as_bytes().to_vec());
        let text = Text::mapped(container, *b"TEXT").unwrap();
        assert_eq!(&*text, "你好，lingxi");
        assert_eq!(text.get(0..6), Some("你好"));
    }

    #[test]
    fn owned_text_derefs() {
        assert_eq!(&*Text::owned("abc".to_string()), "abc");
    }

    #[test]
    fn rejects_invalid_utf8() {
        let container = container_with(*b"TEXT", vec![0xff, 0xfe]);
        assert!(matches!(Text::mapped(container, *b"TEXT"), Err(Error::BadUtf8(_))));
    }

    #[test]
    fn rejects_missing_section() {
        let container = container_with(*b"TEXT", Vec::new());
        assert!(matches!(Text::mapped(container, *b"NOPE"), Err(Error::MissingSection(_))));
    }
}
```

`crates/lingxi-format/src/quant.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_within_one_step() {
        for logp in [-19.9_f32, -10.0, -3.14, -0.5, 0.0] {
            let decoded = decode_logp(encode_logp(logp));
            assert!((decoded - logp).abs() < 0.001, "{logp} -> {decoded}");
        }
    }

    #[test]
    fn clamps_out_of_range() {
        assert_eq!(encode_logp(-100.0), 0);
        assert_eq!(encode_logp(5.0), u16::MAX);
        assert_eq!(decode_logp(0), LOGP_MIN);
        assert_eq!(decode_logp(u16::MAX), 0.0);
    }

    #[test]
    fn is_monotone() {
        assert!(encode_logp(-5.0) < encode_logp(-1.0));
        assert!(encode_logp(-1.0) < encode_logp(-0.1));
    }
}
```

`crates/lingxi-format/src/meta.rs`（先只放测试）：

```rust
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
```

- [ ] **Step 2: 运行测试，确认编译失败**

先在 `lib.rs` 加：

```rust
pub mod meta;
pub mod quant;
pub mod view;

pub use view::table::Table;
pub use view::text::Text;
```

Run: `cargo test -p lingxi-format`
Expected: 编译错误，`Table`、`Text`、`encode_logp`、`Meta` 未定义。

- [ ] **Step 3: 实现视图、量化与 META**

`table.rs` 测试模块上方：

```rust
//! `Table<T>`：定长记录的切片视图。
use std::ops::{Deref, Range};
use std::sync::Arc;

use zerocopy::{FromBytes, Immutable, KnownLayout, Unaligned};

use crate::container::Container;
use crate::error::{Error, Tag};

pub enum Table<T> {
    Owned(Vec<T>),
    Mapped { container: Arc<Container>, range: Range<usize> },
}

impl<T: FromBytes + Immutable + KnownLayout + Unaligned> Table<T> {
    pub fn owned(items: Vec<T>) -> Table<T> {
        Table::Owned(items)
    }

    /// 校验分节长度是元素大小的整数倍；之后 `as_slice` 不会失败。
    pub fn mapped(container: Arc<Container>, tag: Tag) -> Result<Table<T>, Error> {
        let range = container.section_range(tag).ok_or(Error::MissingSection(tag))?;
        let elem = std::mem::size_of::<T>();
        if elem == 0 || range.len() % elem != 0 {
            return Err(Error::BadTableSize { tag, len: range.len(), elem });
        }
        Ok(Table::Mapped { container, range })
    }

    pub fn as_slice(&self) -> &[T] {
        match self {
            Table::Owned(items) => items,
            // 构造时已校验长度，且 T 无对齐要求，转换不可能失败；空切片只是类型上的兜底。
            Table::Mapped { container, range } => {
                <[T]>::ref_from_bytes(&container.bytes()[range.clone()]).unwrap_or(&[])
            }
        }
    }
}

impl<T: FromBytes + Immutable + KnownLayout + Unaligned> Deref for Table<T> {
    type Target = [T];

    fn deref(&self) -> &[T] {
        self.as_slice()
    }
}
```

`text.rs` 测试模块上方：

```rust
//! `Text`：UTF-8 arena 的 `str` 视图。Mapped 只在构造时校验一次，之后免检。
use std::ops::{Deref, Range};
use std::sync::Arc;

use crate::container::Container;
use crate::error::{Error, Tag};

pub enum Text {
    Owned(String),
    Mapped { container: Arc<Container>, range: Range<usize> },
}

impl Text {
    pub fn owned(text: String) -> Text {
        Text::Owned(text)
    }

    pub fn mapped(container: Arc<Container>, tag: Tag) -> Result<Text, Error> {
        let range = container.section_range(tag).ok_or(Error::MissingSection(tag))?;
        std::str::from_utf8(&container.bytes()[range.clone()]).map_err(|_| Error::BadUtf8(tag))?;
        Ok(Text::Mapped { container, range })
    }

    pub fn as_str(&self) -> &str {
        match self {
            Text::Owned(text) => text,
            Text::Mapped { container, range } => {
                let bytes = &container.bytes()[range.clone()];
                // SAFETY: `mapped` 构造时已整体校验过 UTF-8；映射只读，数据文件只整体替换、
                // 从不就地修改，所以内容与校验时一致。
                unsafe { std::str::from_utf8_unchecked(bytes) }
            }
        }
    }
}

impl Deref for Text {
    type Target = str;

    fn deref(&self) -> &str {
        self.as_str()
    }
}
```

`quant.rs` 测试模块上方：

```rust
//! 对数概率量化：u16 覆盖 [LOGP_MIN, 0] 奈特，步长约 0.0003。
pub const LOGP_MIN: f32 = -20.0;
const STEPS: f32 = u16::MAX as f32;

pub fn encode_logp(logp: f32) -> u16 {
    let clamped = logp.clamp(LOGP_MIN, 0.0);
    ((clamped - LOGP_MIN) / (0.0 - LOGP_MIN) * STEPS).round() as u16
}

pub fn decode_logp(q: u16) -> f32 {
    LOGP_MIN + f32::from(q) / STEPS * (0.0 - LOGP_MIN)
}
```

`meta.rs` 测试模块上方：

```rust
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
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-format`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(format): Table/Text 零拷贝视图、量化与 META"
```

---
### Task 5: `lingxi-pinyin` 音节表

**Files:**
- Create: `crates/lingxi-pinyin/Cargo.toml`, `crates/lingxi-pinyin/src/lib.rs`, `crates/lingxi-pinyin/src/syllable.rs`

**Interfaces:**
- Produces: `SYLLABLES: [&str; 414]`（字母序，下标即 id）、`SYLLABLE_COUNT = 414`、`INITIALS: [&str; 23]`、`TABLE_HASH: u64 = 0x1409_9500_b496_da8d`；`syllable_id(&str) -> Option<u16>`、`syllable(u16) -> Option<&'static str>`、`prefix_range(&str) -> Option<(u16, u16)>`（闭区间）、`is_initial(&str) -> bool`、`table_text() -> String`、`table_hash() -> u64`。

- [ ] **Step 1: 建 crate 骨架与失败测试**

`crates/lingxi-pinyin/Cargo.toml`：

```toml
[package]
name = "lingxi-pinyin"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "拼音层：音节表、全拼 DAG 边、双拼解码"

[lints]
workspace = true

[dependencies]
```

`crates/lingxi-pinyin/src/lib.rs`：

```rust
//! 拼音层：音节表、全拼 DAG 边、双拼解码。平台无关，零依赖。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod syllable;

pub use syllable::{
    INITIALS, SYLLABLE_COUNT, SYLLABLES, TABLE_HASH, is_initial, prefix_range, syllable, syllable_id,
    table_hash, table_text,
};
```

`crates/lingxi-pinyin/src/syllable.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn table_is_sorted_and_unique() {
        assert_eq!(SYLLABLES.len(), SYLLABLE_COUNT);
        for pair in SYLLABLES.windows(2) {
            assert!(pair[0] < pair[1], "{} >= {}", pair[0], pair[1]);
        }
    }

    #[test]
    fn known_ids() {
        assert_eq!(syllable_id("a"), Some(0));
        assert_eq!(syllable_id("de"), Some(63));
        assert_eq!(syllable_id("hao"), Some(119));
        assert_eq!(syllable_id("ni"), Some(221));
        assert_eq!(syllable_id("zuo"), Some(413));
        assert_eq!(syllable_id("lve"), Some(192));
        assert_eq!(syllable_id("lue"), None);
        assert_eq!(syllable_id(""), None);
        assert_eq!(syllable(119), Some("hao"));
        assert_eq!(syllable(414), None);
    }

    #[test]
    fn prefix_ranges_are_contiguous() {
        assert_eq!(prefix_range("h"), Some((115, 133)));
        assert_eq!(prefix_range("ha"), Some((115, 119)));
        assert_eq!(prefix_range("hao"), Some((119, 119)));
        assert_eq!(prefix_range("zh"), Some((386, 405)));
        assert_eq!(prefix_range("z"), Some((377, 413)));
        assert_eq!(prefix_range("x"), Some((348, 361)));
        assert_eq!(prefix_range("xian"), Some((350, 351)));
        assert_eq!(prefix_range("i"), None);
        assert_eq!(prefix_range(""), None);
    }

    #[test]
    fn hash_is_pinned() {
        assert_eq!(table_hash(), TABLE_HASH);
        assert!(table_text().starts_with("a\nai\nan\n"));
        assert!(table_text().ends_with("zuo\n"));
    }

    #[test]
    fn initials() {
        assert!(is_initial("zh"));
        assert!(is_initial("w"));
        assert!(!is_initial("a"));
        assert!(!is_initial("i"));
        assert_eq!(INITIALS.len(), 23);
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-pinyin`
Expected: 编译错误，`SYLLABLES` 等未定义。

- [ ] **Step 3: 实现音节表**

在 `syllable.rs` 测试模块上方加入（音节表 414 条按字母序，逐字照抄，不得增删）：

```rust
//! 无声调音节表：按字母序排列，下标即音节 id。字母序让同声母、同前缀的音节 id 连续，
//! 于是简拼「h」和半音节「ha」都能表示为一个 id 闭区间。
//! 含口语音节 biang、cei、den、fiao、kei、lo、nou、rua、tei、yo、zhei；ü 一律写 v（lv、nve）。

pub const SYLLABLE_COUNT: usize = 414;

pub const SYLLABLES: [&str; SYLLABLE_COUNT] = [
    "a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben",
    "beng", "bi", "bian", "biang", "biao", "bie", "bin", "bing", "bo", "bu", "ca", "cai",
    "can", "cang", "cao", "ce", "cei", "cen", "ceng", "cha", "chai", "chan", "chang", "chao",
    "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui",
    "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo", "da", "dai",
    "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die",
    "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo", "e", "ei", "en",
    "eng", "er", "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
    "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu",
    "gua", "guai", "guan", "guang", "gui", "gun", "guo", "ha", "hai", "han", "hang", "hao",
    "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui",
    "hun", "huo", "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu",
    "ju", "juan", "jue", "jun", "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken",
    "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo", "la",
    "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao",
    "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv",
    "lve", "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian",
    "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu", "na", "nai", "nan", "nang",
    "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning",
    "niu", "nong", "nou", "nu", "nuan", "nuo", "nv", "nve", "o", "ou", "pa", "pai",
    "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping",
    "po", "pou", "pu", "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong",
    "qiu", "qu", "quan", "que", "qun", "ran", "rang", "rao", "re", "ren", "reng", "ri",
    "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo", "sa", "sai", "san", "sang",
    "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen",
    "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si",
    "song", "sou", "su", "suan", "sui", "sun", "suo", "ta", "tai", "tan", "tang", "tao",
    "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan",
    "tui", "tun", "tuo", "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
    "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan",
    "xue", "xun", "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong",
    "you", "yu", "yuan", "yue", "yun", "za", "zai", "zan", "zang", "zao", "ze", "zei",
    "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi",
    "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong",
    "zou", "zu", "zuan", "zui", "zun", "zuo",
];

/// 声母表；`y`、`w` 作为拼写声母计入，供简拼使用。
pub const INITIALS: [&str; 23] = [
    "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "j", "q", "x", "zh", "ch", "sh", "r", "z",
    "c", "s", "y", "w",
];

/// `table_hash()` 的钉死值；`.lx` Header 的 `syllable_hash` 必须等于它。
pub const TABLE_HASH: u64 = 0x1409_9500_b496_da8d;

pub fn syllable_id(text: &str) -> Option<u16> {
    SYLLABLES.binary_search(&text).ok().map(|index| index as u16)
}

pub fn syllable(id: u16) -> Option<&'static str> {
    SYLLABLES.get(usize::from(id)).copied()
}

pub fn is_initial(text: &str) -> bool {
    INITIALS.contains(&text)
}

/// 以 `prefix` 开头的所有音节的 id 闭区间；没有则 None。
pub fn prefix_range(prefix: &str) -> Option<(u16, u16)> {
    if prefix.is_empty() {
        return None;
    }
    let lo = SYLLABLES.partition_point(|s| *s < prefix);
    let hi = SYLLABLES.partition_point(|s| *s < prefix || s.starts_with(prefix));
    (lo < hi).then(|| (lo as u16, (hi - 1) as u16))
}

/// 音节表的文本形式，每行一个，写进 `.lx` 的 `SYLL` 节给人看。
pub fn table_text() -> String {
    let mut out = String::with_capacity(SYLLABLE_COUNT * 5);
    for syllable in SYLLABLES {
        out.push_str(syllable);
        out.push('\n');
    }
    out
}

/// FNV-1a 64 位哈希，输入是 `table_text()` 的字节。
pub fn table_hash() -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in table_text().bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-pinyin`
Expected: 5 个测试通过。若 `hash_is_pinned` 失败，说明音节表抄错了，逐条对照修正，不要改 `TABLE_HASH`。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(pinyin): 414 音节表、id 区间与表哈希"
```

---

### Task 6: `SyllableSpec`、`Edge` 与全拼 DAG 边

**Files:**
- Create: `crates/lingxi-pinyin/src/spec.rs`, `crates/lingxi-pinyin/src/quanpin.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs`

**Interfaces:**
- Consumes: Task 5。
- Produces: `SyllableSpec { lo: u16, hi: u16, full: bool }` 与 `SyllableSpec::{SEPARATOR, exact(u16), range(u16, u16), is_exact(&self), is_separator(&self), contains(&self, u16)}`；`Edge { len: u8, spec: SyllableSpec }`；`quanpin::{MAX_SYLLABLE_LEN = 6, SEPARATOR_KEY = b'\'', edges_at(&[u8], usize) -> Vec<Edge>}`。

- [ ] **Step 1: 写类型与失败测试**

`crates/lingxi-pinyin/src/spec.rs`：

```rust
//! 一个位置上允许的音节集合，以及 DAG 的边。

/// 音节 id 闭区间；完整音节 `lo == hi && full`。简拼「h」与半音节「ha」都是区间。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SyllableSpec {
    pub lo: u16,
    pub hi: u16,
    pub full: bool,
}

impl SyllableSpec {
    /// 只出现在边上的哨兵：撇号等分隔符，消耗按键但不是音节。
    pub const SEPARATOR: SyllableSpec = SyllableSpec { lo: u16::MAX, hi: u16::MAX, full: true };

    pub fn exact(id: u16) -> SyllableSpec {
        SyllableSpec { lo: id, hi: id, full: true }
    }

    pub fn range(lo: u16, hi: u16) -> SyllableSpec {
        SyllableSpec { lo, hi, full: false }
    }

    pub fn is_exact(&self) -> bool {
        self.full && self.lo == self.hi
    }

    pub fn is_separator(&self) -> bool {
        *self == SyllableSpec::SEPARATOR
    }

    pub fn contains(&self, id: u16) -> bool {
        self.lo <= id && id <= self.hi
    }
}

/// 从某个按键偏移出发、消耗 `len` 个键、读出 `spec` 的一条边。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Edge {
    pub len: u8,
    pub spec: SyllableSpec,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spec_predicates() {
        assert!(SyllableSpec::exact(3).is_exact());
        assert!(!SyllableSpec::range(3, 5).is_exact());
        assert!(SyllableSpec::SEPARATOR.is_separator());
        assert!(!SyllableSpec::exact(3).is_separator());
        assert!(SyllableSpec::range(3, 5).contains(5));
        assert!(!SyllableSpec::range(3, 5).contains(6));
    }
}
```

`crates/lingxi-pinyin/src/quanpin.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{prefix_range, syllable_id};

    fn exact(text: &str, len: u8) -> Edge {
        Edge { len, spec: SyllableSpec::exact(syllable_id(text).unwrap()) }
    }

    fn range(prefix: &str, len: u8) -> Edge {
        let (lo, hi) = prefix_range(prefix).unwrap();
        Edge { len, spec: SyllableSpec::range(lo, hi) }
    }

    #[test]
    fn full_syllables_in_the_middle_have_no_partial_edge() {
        assert_eq!(edges_at(b"hao", 0), vec![exact("hao", 3), exact("ha", 2), range("h", 1)]);
        assert_eq!(
            edges_at(b"zhang", 0),
            vec![exact("zhang", 5), exact("zhan", 4), exact("zha", 3), range("zh", 2), range("z", 1)]
        );
    }

    #[test]
    fn partial_syllable_only_at_end() {
        assert_eq!(edges_at(b"ha", 0), vec![exact("ha", 2), range("ha", 2), range("h", 1)]);
        assert_eq!(
            edges_at(b"xian", 0),
            vec![exact("xian", 4), range("xian", 4), exact("xia", 3), exact("xi", 2), range("x", 1)]
        );
    }

    #[test]
    fn initial_abbreviation_anywhere() {
        assert_eq!(edges_at(b"nh", 0), vec![range("n", 1)]);
        assert_eq!(edges_at(b"nh", 1), vec![range("h", 1)]);
    }

    #[test]
    fn apostrophe_folds_into_previous_syllable() {
        assert_eq!(edges_at(b"xi'an", 0), vec![exact("xi", 3), range("x", 1)]);
        assert_eq!(edges_at(b"xi'an", 2), vec![Edge { len: 1, spec: SyllableSpec::SEPARATOR }]);
        assert_eq!(edges_at(b"xi'an", 3), vec![exact("an", 2), range("an", 2), exact("a", 1)]);
    }

    #[test]
    fn invalid_or_exhausted_input_has_no_edges() {
        assert!(edges_at(b"iu", 0).is_empty());
        assert!(edges_at(b"", 0).is_empty());
        assert!(edges_at(b"hao", 3).is_empty());
        assert!(edges_at(b"H", 0).is_empty());
        assert!(edges_at(b"h1", 1).is_empty());
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

`lib.rs` 加 `pub mod quanpin; pub mod spec;` 与 `pub use spec::{Edge, SyllableSpec};`。

Run: `cargo test -p lingxi-pinyin`
Expected: 编译错误，`edges_at` 未定义。

- [ ] **Step 3: 实现全拼边**

`quanpin.rs` 测试模块上方：

```rust
//! 全拼 DAG 边：从某个按键偏移出发，能读出哪些完整音节、简拼声母、末尾半音节。
//! 撇号是强制分隔：紧跟在音节后面的撇号折进该音节的边长里，所以 DAG 通常看不到分隔边；
//! 只有开头或连续的撇号才产生 `SEPARATOR` 边。
use crate::spec::{Edge, SyllableSpec};
use crate::syllable::{is_initial, prefix_range, syllable_id};

pub const MAX_SYLLABLE_LEN: usize = 6;
pub const SEPARATOR_KEY: u8 = b'\'';

/// 从 `at` 出发的所有边，长的在前。`at` 越界或该处不是小写字母时返回空。
pub fn edges_at(keys: &[u8], at: usize) -> Vec<Edge> {
    let Some(&first) = keys.get(at) else {
        return Vec::new();
    };
    if first == SEPARATOR_KEY {
        return vec![Edge { len: 1, spec: SyllableSpec::SEPARATOR }];
    }
    let max_len = MAX_SYLLABLE_LEN.min(keys.len() - at);
    let mut edges = Vec::new();
    for len in (1..=max_len).rev() {
        let slice = &keys[at..at + len];
        if !slice.iter().all(u8::is_ascii_lowercase) {
            continue;
        }
        let Ok(text) = std::str::from_utf8(slice) else {
            continue;
        };
        let trailing_separator = keys.get(at + len) == Some(&SEPARATOR_KEY);
        let consumed = len + usize::from(trailing_separator);
        let at_end = at + len == keys.len();
        push_edges(&mut edges, text, consumed as u8, at_end);
    }
    edges
}

/// 完整音节总是一条边；比完整音节更宽的前缀区间只在「末尾半音节」或「声母简拼」时成边。
fn push_edges(edges: &mut Vec<Edge>, text: &str, len: u8, at_end: bool) {
    let exact = syllable_id(text);
    if let Some(id) = exact {
        edges.push(Edge { len, spec: SyllableSpec::exact(id) });
    }
    let Some((lo, hi)) = prefix_range(text) else {
        return;
    };
    let wider_than_exact = exact.is_none_or(|id| lo != id || hi != id);
    if wider_than_exact && (at_end || is_initial(text)) {
        edges.push(Edge { len, spec: SyllableSpec::range(lo, hi) });
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-pinyin`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(pinyin): SyllableSpec 与全拼 DAG 边"
```

---

### Task 7: 小鹤双拼与 `InputScheme`

**Files:**
- Create: `crates/lingxi-pinyin/src/shuangpin/mod.rs`, `src/shuangpin/scheme.rs`, `src/shuangpin/xiaohe.rs`, `src/scheme.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs`

**Interfaces:**
- Consumes: Task 5–6。
- Produces: `shuangpin::Scheme { name, initial_keys, final_keys, zero_initial }` 与 `Scheme::{initial_for(u8) -> Option<&'static str>, finals_for(u8) -> &'static [&'static str], decode_pair(u8, u8) -> Option<u16>, decode_single(u8) -> Option<SyllableSpec>}`；`shuangpin::xiaohe::XIAOHE: Scheme`（static）；`shuangpin::edges_at(&Scheme, &[u8], usize) -> Vec<Edge>`；`InputScheme::{QuanPin, ShuangPin(&'static Scheme)}` 与 `InputScheme::{by_name(&str) -> Option<InputScheme>, name(&self) -> &'static str, edges_at(&self, &[u8], usize) -> Vec<Edge>, placeholder_len(&self, &[u8], usize) -> usize}`，`InputScheme: Default(QuanPin) + PartialEq(按名字) + Copy`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-pinyin/src/shuangpin/xiaohe.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::XIAOHE;
    use crate::spec::SyllableSpec;
    use crate::syllable::{SYLLABLES, syllable};

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        XIAOHE.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn decodes_common_pairs() {
        let cases = [
            ("hc", "hao"), ("de", "de"), ("ni", "ni"), ("hd", "hai"), ("vs", "zhong"), ("go", "guo"),
            ("ii", "chi"), ("uu", "shu"), ("vv", "zhui"), ("lv", "lv"), ("nt", "nve"), ("jt", "jue"),
            ("xs", "xiong"), ("ds", "dong"), ("kk", "kuai"), ("bk", "bing"), ("gl", "guang"),
            ("ql", "qiang"), ("gx", "gua"), ("jx", "jia"), ("lo", "luo"), ("bo", "bo"), ("wo", "wo"),
            ("yo", "yo"), ("yy", "yun"), ("yr", "yuan"), ("wf", "wen"), ("aa", "a"), ("oo", "o"),
            ("ee", "e"), ("ai", "ai"), ("an", "an"), ("ah", "ang"), ("ao", "ao"), ("ei", "ei"),
            ("en", "en"), ("eg", "eng"), ("er", "er"), ("ou", "ou"), ("bl", "biang"), ("fn", "fiao"),
            ("ix", "chua"), ("rx", "rua"), ("vw", "zhei"),
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    #[test]
    fn rejects_impossible_pairs() {
        assert_eq!(decode("iq"), None); // ch + iu
        assert_eq!(decode("yv"), None); // y + ui / v
        assert_eq!(decode("ab"), None); // 零声母表里没有 ab
        assert_eq!(XIAOHE.decode_pair(b'1', b'a'), None);
    }

    #[test]
    fn single_key_gives_initial_range() {
        assert_eq!(XIAOHE.decode_single(b'd'), Some(SyllableSpec::range(58, 80)));
        assert_eq!(XIAOHE.decode_single(b'v'), Some(SyllableSpec::range(386, 405)));
        assert_eq!(XIAOHE.decode_single(b'i'), Some(SyllableSpec::range(31, 49)));
        assert_eq!(XIAOHE.decode_single(b'a'), Some(SyllableSpec::range(0, 4)));
        assert_eq!(XIAOHE.decode_single(b'1'), None);
    }

    #[test]
    fn only_lo_is_unreachable() {
        let mut reachable = std::collections::BTreeSet::new();
        for first in b'a'..=b'z' {
            for second in b'a'..=b'z' {
                if let Some(id) = XIAOHE.decode_pair(first, second) {
                    reachable.insert(id);
                }
            }
        }
        let missing: Vec<&str> = SYLLABLES
            .iter()
            .enumerate()
            .filter(|(index, _)| !reachable.contains(&(*index as u16)))
            .map(|(_, syllable)| *syllable)
            .collect();
        assert_eq!(missing, vec!["lo"], "小鹤里 lo 被 luo 遮蔽，是方案本身的取舍");
    }
}
```

`crates/lingxi-pinyin/src/shuangpin/mod.rs`（先只放测试；模块声明见 Step 3）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::syllable::{prefix_range, syllable_id};
    use super::xiaohe::XIAOHE;

    fn exact(text: &str) -> Edge {
        Edge { len: 2, spec: SyllableSpec::exact(syllable_id(text).unwrap()) }
    }

    #[test]
    fn pairs_become_two_key_edges() {
        assert_eq!(edges_at(&XIAOHE, b"hcde", 0), vec![exact("hao")]);
        assert_eq!(edges_at(&XIAOHE, b"hcde", 2), vec![exact("de")]);
        assert!(edges_at(&XIAOHE, b"hcde", 4).is_empty());
    }

    #[test]
    fn trailing_key_is_a_partial_edge() {
        let (lo, hi) = prefix_range("d").unwrap();
        assert_eq!(edges_at(&XIAOHE, b"hcd", 2), vec![Edge { len: 1, spec: SyllableSpec::range(lo, hi) }]);
    }

    #[test]
    fn invalid_pair_has_no_edge() {
        assert!(edges_at(&XIAOHE, b"iq", 0).is_empty());
        assert!(edges_at(&XIAOHE, b"1a", 0).is_empty());
    }
}
```

`crates/lingxi-pinyin/src/scheme.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_names() {
        assert_eq!(InputScheme::by_name("quanpin"), Some(InputScheme::QuanPin));
        assert_eq!(InputScheme::by_name("xiaohe").map(|s| s.name()), Some("xiaohe"));
        assert_eq!(InputScheme::by_name("nope"), None);
        assert_eq!(InputScheme::default(), InputScheme::QuanPin);
        assert_eq!(InputScheme::QuanPin.name(), "quanpin");
    }

    #[test]
    fn delegates_edges() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(xiaohe.edges_at(b"hc", 0).len(), 1);
        assert_eq!(xiaohe.edges_at(b"hc", 0)[0].len, 2);
        assert_eq!(InputScheme::QuanPin.edges_at(b"hao", 0).len(), 3);
    }

    #[test]
    fn placeholder_lengths() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(InputScheme::QuanPin.placeholder_len(b"iu", 0), 1);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 0), 2);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 2), 1);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 3), 1);
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

`lib.rs` 加 `pub mod scheme; pub mod shuangpin;` 与 `pub use scheme::InputScheme; pub use shuangpin::Scheme;`。

Run: `cargo test -p lingxi-pinyin`
Expected: 编译错误。

- [ ] **Step 3: 实现方案表、小鹤表与 InputScheme**

`shuangpin/mod.rs` 测试模块上方：

```rust
//! 双拼：两键一音节，表驱动。解码结果与全拼同为 `Edge`，下游不知道双拼存在。
pub mod scheme;
pub mod xiaohe;

pub use scheme::Scheme;

use crate::spec::{Edge, SyllableSpec};

/// 从 `at` 出发的边：`at` 与 `at + 1` 都有键则解码一对，只剩一键则是半音节。
pub fn edges_at(scheme: &Scheme, keys: &[u8], at: usize) -> Vec<Edge> {
    match (keys.get(at), keys.get(at + 1)) {
        (Some(&first), Some(&second)) => scheme
            .decode_pair(first, second)
            .map(|id| vec![Edge { len: 2, spec: SyllableSpec::exact(id) }])
            .unwrap_or_default(),
        (Some(&first), None) => scheme
            .decode_single(first)
            .map(|spec| vec![Edge { len: 1, spec }])
            .unwrap_or_default(),
        _ => Vec::new(),
    }
}
```

`shuangpin/scheme.rs`：

```rust
//! 表驱动的双拼方案。加一个方案只是加一张表。
use crate::spec::SyllableSpec;
use crate::syllable::{is_initial, prefix_range, syllable_id};

#[derive(Debug)]
pub struct Scheme {
    pub name: &'static str,
    /// 特殊声母键（如小鹤 v → zh）。未列出的辅音键就是它自己。
    pub initial_keys: &'static [(u8, &'static str)],
    /// 韵母键：一键可对应多个韵母，按优先级排列，用音节表过滤出唯一合法的。
    pub final_keys: &'static [(u8, &'static [&'static str])],
    /// 零声母音节：两键直接对应音节。
    pub zero_initial: &'static [([u8; 2], &'static str)],
}

impl Scheme {
    pub fn initial_for(&self, key: u8) -> Option<&'static str> {
        if let Some((_, initial)) = self.initial_keys.iter().find(|(k, _)| *k == key) {
            return Some(*initial);
        }
        let text = ascii_str(key)?;
        is_initial(text).then_some(text)
    }

    pub fn finals_for(&self, key: u8) -> &'static [&'static str] {
        self.final_keys.iter().find(|(k, _)| *k == key).map_or(&[], |(_, finals)| *finals)
    }

    /// 两键 → 音节 id。先查零声母表，再按声母 + 韵母候选顺序取第一个合法音节。
    pub fn decode_pair(&self, first: u8, second: u8) -> Option<u16> {
        if let Some((_, text)) = self.zero_initial.iter().find(|(pair, _)| *pair == [first, second]) {
            return syllable_id(text);
        }
        let initial = self.initial_for(first)?;
        self.finals_for(second).iter().find_map(|final_| concat_syllable(initial, final_))
    }

    /// 末尾单键：声母（或零声母元音）对应的音节 id 区间。
    pub fn decode_single(&self, key: u8) -> Option<SyllableSpec> {
        let prefix = match key {
            b'a' | b'o' | b'e' => ascii_str(key)?,
            _ => self.initial_for(key)?,
        };
        prefix_range(prefix).map(|(lo, hi)| SyllableSpec::range(lo, hi))
    }
}

fn ascii_str(key: u8) -> Option<&'static str> {
    const LETTERS: &str = "abcdefghijklmnopqrstuvwxyz";
    let index = usize::from(key.checked_sub(b'a')?);
    LETTERS.get(index..index + 1)
}

/// 用栈上缓冲拼接声母与韵母再查表，不分配。
fn concat_syllable(initial: &str, final_: &str) -> Option<u16> {
    let mut buf = [0u8; 8];
    let total = initial.len() + final_.len();
    if total > buf.len() {
        return None;
    }
    buf[..initial.len()].copy_from_slice(initial.as_bytes());
    buf[initial.len()..total].copy_from_slice(final_.as_bytes());
    std::str::from_utf8(&buf[..total]).ok().and_then(syllable_id)
}
```

`shuangpin/xiaohe.rs` 测试模块上方（映射是公开方案事实，见 spec 附录 A）：

```rust
//! 小鹤双拼。`v` 键同时是声母 zh 与韵母 ui/ü，`o` 键是 uo/o，一键多韵母靠音节表过滤。
//! 已知取舍：`lo` 被 `luo` 遮蔽，无法输入。
use super::scheme::Scheme;

pub static XIAOHE: Scheme = Scheme {
    name: "xiaohe",
    initial_keys: &[(b'v', "zh"), (b'i', "ch"), (b'u', "sh")],
    final_keys: &[
        (b'q', &["iu"]),
        (b'w', &["ei"]),
        (b'e', &["e"]),
        (b'r', &["uan"]),
        (b't', &["ue", "ve"]),
        (b'y', &["un"]),
        (b'u', &["u"]),
        (b'i', &["i"]),
        (b'o', &["uo", "o"]),
        (b'p', &["ie"]),
        (b'a', &["a"]),
        (b's', &["ong", "iong"]),
        (b'd', &["ai"]),
        (b'f', &["en"]),
        (b'g', &["eng"]),
        (b'h', &["ang"]),
        (b'j', &["an"]),
        (b'k', &["ing", "uai"]),
        (b'l', &["iang", "uang"]),
        (b'z', &["ou"]),
        (b'x', &["ia", "ua"]),
        (b'c', &["ao"]),
        (b'v', &["ui", "v"]),
        (b'b', &["in"]),
        (b'n', &["iao"]),
        (b'm', &["ian"]),
    ],
    zero_initial: &[
        (*b"aa", "a"),
        (*b"oo", "o"),
        (*b"ee", "e"),
        (*b"ai", "ai"),
        (*b"an", "an"),
        (*b"ah", "ang"),
        (*b"ao", "ao"),
        (*b"ei", "ei"),
        (*b"en", "en"),
        (*b"eg", "eng"),
        (*b"er", "er"),
        (*b"ou", "ou"),
    ],
};
```

`scheme.rs` 测试模块上方：

```rust
//! 输入方案：全拼或某个双拼方案。引擎只通过这里取边。
use crate::quanpin;
use crate::shuangpin::{self, Scheme, xiaohe::XIAOHE};
use crate::spec::Edge;

#[derive(Clone, Copy, Debug)]
pub enum InputScheme {
    QuanPin,
    ShuangPin(&'static Scheme),
}

impl InputScheme {
    pub fn by_name(name: &str) -> Option<InputScheme> {
        match name {
            "quanpin" => Some(InputScheme::QuanPin),
            "xiaohe" => Some(InputScheme::ShuangPin(&XIAOHE)),
            _ => None,
        }
    }

    pub fn name(&self) -> &'static str {
        match self {
            InputScheme::QuanPin => "quanpin",
            InputScheme::ShuangPin(scheme) => scheme.name,
        }
    }

    pub fn edges_at(&self, keys: &[u8], at: usize) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at),
            InputScheme::ShuangPin(scheme) => shuangpin::edges_at(scheme, keys, at),
        }
    }

    /// 无法解释的按键要占多少个键：全拼一个，双拼一对（末尾只剩一个则一个）。
    pub fn placeholder_len(&self, keys: &[u8], at: usize) -> usize {
        let remaining = keys.len().saturating_sub(at);
        match self {
            InputScheme::QuanPin => 1,
            InputScheme::ShuangPin(_) => remaining.clamp(1, 2),
        }
    }
}

impl PartialEq for InputScheme {
    fn eq(&self, other: &Self) -> bool {
        self.name() == other.name()
    }
}

impl Eq for InputScheme {}

impl Default for InputScheme {
    fn default() -> Self {
        InputScheme::QuanPin
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-pinyin`
Expected: 全部通过，含 `only_lo_is_unreachable`。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(pinyin): 小鹤双拼解码与 InputScheme"
```

---
### Task 8: `lingxi-dict` 记录、构建与 TSV 导入，样例词库

**Files:**
- Create: `crates/lingxi-dict/Cargo.toml`, `src/lib.rs`, `src/error.rs`, `src/record.rs`, `src/entry.rs`, `src/dictionary.rs`, `src/build.rs`, `src/tsv.rs`
- Create: `assets/sample/sample.tsv`

**Interfaces:**
- Consumes: `lingxi_format::{Table, Text, Tag, le::{U16, U32}, quant::{encode_logp, decode_logp}}`；`lingxi_pinyin::syllable_id`。
- Produces: `WordId = u32`、`MAX_SYLLABLES = 8`、`MAX_TEXT_BYTES = 255`、`TAG_SYLL/TAG_KEYS/TAG_KIDX/TAG_SLOT/TAG_TEXT`；`KeyIndex { key_off: U32, key_len: u8, first_slot: U32, slot_count: U16 }`、`Slot { text_off: U32, text_len: u8, flags: u8, logp_q: U16 }`；`Entry { syllables: Vec<u16>, text: String, weight: u32 }`、`Entry::new(&str, &str, u32) -> Result<Entry, Error>`、`entry::parse_pinyin(&str) -> Result<Vec<u16>, Error>`；`Dictionary::{from_entries(Vec<Entry>) -> Result<Dictionary, Error>, parse_tsv(&str) -> Result<Dictionary, Error>, len, is_empty, key_count, text(WordId) -> Option<&str>, logp(WordId) -> Option<f32>, word(WordId) -> Option<WordRef>}`、`WordRef { id, text, logp }`；`tsv::parse_tsv(&str) -> Result<Vec<Entry>, Error>`；`Error::{InvalidSyllable(String), Parse { line, msg }, InvalidEntry(String), Empty, SyllableTableMismatch { file, engine }, Format(lingxi_format::Error)}`。

- [ ] **Step 1: 建 crate 骨架、样例词库与失败测试**

`crates/lingxi-dict/Cargo.toml`：

```toml
[package]
name = "lingxi-dict"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "词库：排序音节键上的区间收窄查询，TSV 或 .lx"

[lints]
workspace = true

[dependencies]
lingxi-format.workspace = true
lingxi-pinyin.workspace = true
thiserror.workspace = true
zerocopy.workspace = true

[dev-dependencies]
proptest.workspace = true
tempfile.workspace = true
```

`crates/lingxi-dict/src/lib.rs`：

```rust
//! 词库：排序音节键数组上的区间收窄查询，Owned（解析）与 Mapped（mmap）同一套代码。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod build;
pub mod dictionary;
pub mod entry;
pub mod error;
pub mod record;
pub mod tsv;

pub use dictionary::{Dictionary, WordRef};
pub use entry::Entry;
pub use error::Error;
pub use record::{KeyIndex, MAX_SYLLABLES, MAX_TEXT_BYTES, Slot, WordId};
```

`crates/lingxi-dict/src/error.rs`：

```rust
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("unknown syllable `{0}`")]
    InvalidSyllable(String),
    #[error("line {line}: {msg}")]
    Parse { line: usize, msg: String },
    #[error("entry `{0}` is invalid: empty text, text over 255 bytes, or 0 / over 8 syllables")]
    InvalidEntry(String),
    #[error("dictionary has no entries")]
    Empty,
    #[error("syllable table mismatch: file has {file:#x}, engine has {engine:#x}")]
    SyllableTableMismatch { file: u64, engine: u64 },
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
}
```

`crates/lingxi-dict/src/record.rs`：

```rust
//! 磁盘记录。KeyIndex 11 字节、Slot 8 字节，均无填充；槽下标即词 id。
use lingxi_format::Tag;
use lingxi_format::le::{U16, U32};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub type WordId = u32;
pub const MAX_SYLLABLES: usize = 8;
pub const MAX_TEXT_BYTES: usize = 255;

pub const TAG_SYLL: Tag = *b"SYLL";
pub const TAG_KEYS: Tag = *b"KEYS";
pub const TAG_KIDX: Tag = *b"KIDX";
pub const TAG_SLOT: Tag = *b"SLOT";
pub const TAG_TEXT: Tag = *b"TEXT";

#[derive(FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(C)]
pub struct KeyIndex {
    pub key_off: U32,
    pub key_len: u8,
    pub first_slot: U32,
    pub slot_count: U16,
}

#[derive(FromBytes, IntoBytes, Immutable, KnownLayout, Unaligned, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(C)]
pub struct Slot {
    pub text_off: U32,
    pub text_len: u8,
    pub flags: u8,
    pub logp_q: U16,
}

const _: () = assert!(std::mem::size_of::<KeyIndex>() == 11);
const _: () = assert!(std::mem::size_of::<Slot>() == 8);
```

`crates/lingxi-dict/src/entry.rs`：

```rust
//! 构建输入：一条词、它的音节 id 序列、相对权重。
use lingxi_pinyin::syllable_id;

use crate::error::Error;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    pub syllables: Vec<u16>,
    pub text: String,
    pub weight: u32,
}

impl Entry {
    pub fn new(text: &str, pinyin: &str, weight: u32) -> Result<Entry, Error> {
        Ok(Entry { syllables: parse_pinyin(pinyin)?, text: text.to_string(), weight })
    }
}

/// 空格分隔的音节串 → id 序列；任何一个音节不认识就整体失败。
pub fn parse_pinyin(pinyin: &str) -> Result<Vec<u16>, Error> {
    pinyin
        .split_whitespace()
        .map(|s| syllable_id(s).ok_or_else(|| Error::InvalidSyllable(s.to_string())))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_pinyin() {
        assert_eq!(parse_pinyin("hao de").unwrap(), vec![119, 63]);
        assert_eq!(parse_pinyin("  ni  ").unwrap(), vec![221]);
        assert!(parse_pinyin("").unwrap().is_empty());
        assert!(matches!(parse_pinyin("hao xx"), Err(Error::InvalidSyllable(s)) if s == "xx"));
    }
}
```

`crates/lingxi-dict/src/dictionary.rs`：

```rust
//! 词库结构与按 id 取词。查询在 `lookup.rs`（Task 9），构建在 `build.rs`。
use lingxi_format::le::U16;
use lingxi_format::quant::decode_logp;
use lingxi_format::{Table, Text};

use crate::record::{KeyIndex, Slot, WordId};

pub struct Dictionary {
    pub(crate) keys: Table<U16>,
    pub(crate) index: Table<KeyIndex>,
    pub(crate) slots: Table<Slot>,
    pub(crate) text: Text,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WordRef<'a> {
    pub id: WordId,
    pub text: &'a str,
    pub logp: f32,
}

impl Dictionary {
    pub fn len(&self) -> usize {
        self.slots.len()
    }

    pub fn is_empty(&self) -> bool {
        self.slots.is_empty()
    }

    pub fn key_count(&self) -> usize {
        self.index.len()
    }

    pub fn text(&self, id: WordId) -> Option<&str> {
        let slot = self.slots.get(id as usize)?;
        let start = slot.text_off.get() as usize;
        self.text.get(start..start + usize::from(slot.text_len))
    }

    pub fn logp(&self, id: WordId) -> Option<f32> {
        self.slots.get(id as usize).map(|slot| decode_logp(slot.logp_q.get()))
    }

    pub fn word(&self, id: WordId) -> Option<WordRef<'_>> {
        Some(WordRef { id, text: self.text(id)?, logp: self.logp(id)? })
    }

    /// 键 `entry` 第 `pos` 个音节；键更短时为 None。
    pub(crate) fn key_syllable(&self, entry: &KeyIndex, pos: usize) -> Option<u16> {
        if pos >= usize::from(entry.key_len) {
            return None;
        }
        self.keys.get(entry.key_off.get() as usize + pos).map(|s| s.get())
    }
}
```

`assets/sample/sample.tsv`（44 条；制表符分隔：文本、注音、权重）：

```
# 灵犀样例词库：只用于测试与 CLI 演示，不是产品词库。
# 列：文本 \t 注音（空格分隔音节，ü 写 v）\t 相对权重
好的	hao de	9000
好得	hao de	300
好	hao	8000
号	hao	2000
豪	hao	500
浩	hao	400
耗	hao	300
的	de	9000
得	de	3000
地	de	1500
你好	ni hao	9500
你	ni	9000
泥	ni	300
我	wo	9500
是	shi	9500
中国	zhong guo	8000
中	zhong	5000
国	guo	4000
西安	xi an	3000
先	xian	4000
线	xian	1500
西	xi	3000
安	an	2500
想	xiang	3500
北京	bei jing	6000
银行	yin hang	5000
行	xing	4000
行	hang	800
银	yin	600
谢谢	xie xie	7000
再见	zai jian	6000
输入法	shu ru fa	4000
输入	shu ru	3000
键盘	jian pan	3000
灵犀	ling xi	1000
啊	a	3000
哦	o	2000
鹅	e	500
爱	ai	3000
昂	ang	200
儿	er	1000
绿	lv	800
略	lve	600
好好	hao hao	1000
```

用真实制表符分隔，不要用空格。写完用 `awk -F'\t' 'NF!=3 && !/^#/' assets/sample/sample.tsv` 检查应无输出。

`crates/lingxi-dict/src/build.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;

    fn entries() -> Vec<Entry> {
        vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("的", "de", 9000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
            Entry::new("好", "hao", 1).unwrap(), // 同键同文本，保留权重高的
        ]
    }

    #[test]
    fn sorts_keys_then_slots_by_weight() {
        let dict = Dictionary::from_entries(entries()).unwrap();
        assert_eq!(dict.len(), 4);
        assert_eq!(dict.key_count(), 3); // [de] < [hao] < [hao de]
        assert_eq!(dict.text(0), Some("的"));
        assert_eq!(dict.text(1), Some("好"));
        assert_eq!(dict.text(2), Some("号"));
        assert_eq!(dict.text(3), Some("好的"));
        assert_eq!(dict.text(4), None);
        assert!(dict.logp(1).unwrap() > dict.logp(2).unwrap());
        assert_eq!(dict.word(3).unwrap().text, "好的");
        assert_eq!(dict.word(9), None);
    }

    #[test]
    fn logp_is_normalised_over_total_weight() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 3).unwrap(),
            Entry::new("号", "hao", 1).unwrap(),
        ])
        .unwrap();
        assert!((dict.logp(0).unwrap() - 0.75_f32.ln()).abs() < 0.001);
        assert!((dict.logp(1).unwrap() - 0.25_f32.ln()).abs() < 0.001);
    }

    #[test]
    fn rejects_empty_and_invalid_entries() {
        assert!(matches!(Dictionary::from_entries(vec![]), Err(Error::Empty)));
        let too_many = Entry { syllables: vec![0; 9], text: "x".into(), weight: 1 };
        assert!(matches!(Dictionary::from_entries(vec![too_many]), Err(Error::InvalidEntry(_))));
        let no_syllables = Entry { syllables: vec![], text: "x".into(), weight: 1 };
        assert!(matches!(Dictionary::from_entries(vec![no_syllables]), Err(Error::InvalidEntry(_))));
        let empty_text = Entry { syllables: vec![0], text: String::new(), weight: 1 };
        assert!(matches!(Dictionary::from_entries(vec![empty_text]), Err(Error::InvalidEntry(_))));
    }
}
```

`crates/lingxi-dict/src/tsv.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    #[test]
    fn parses_sample_dictionary() {
        let dict = Dictionary::parse_tsv(SAMPLE).unwrap();
        assert_eq!(dict.len(), 44);
        assert_eq!(dict.text(0), Some("啊")); // 键 [a] 排最前
    }

    #[test]
    fn default_weight_comments_and_blank_lines() {
        let entries = parse_tsv("# 注释\n\n你\tni\n").unwrap();
        assert_eq!(entries, vec![Entry { syllables: vec![221], text: "你".into(), weight: 100 }]);
    }

    #[test]
    fn reports_line_numbers() {
        assert!(matches!(parse_tsv("你\tni\n好\tzzz\t1\n"), Err(Error::Parse { line: 2, .. })));
        assert!(matches!(parse_tsv("你\n"), Err(Error::Parse { line: 1, .. })));
        assert!(matches!(parse_tsv("你\tni\tabc\n"), Err(Error::Parse { line: 1, .. })));
        assert!(matches!(parse_tsv("\tni\n"), Err(Error::Parse { line: 1, .. })));
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-dict`
Expected: 编译错误，`from_entries`、`parse_tsv` 未定义。

- [ ] **Step 3: 实现构建与 TSV 导入**

`build.rs` 测试模块上方：

```rust
//! 从条目构建 Owned 词库：排序、同键去重、一元概率、构表。
use std::collections::HashSet;

use lingxi_format::le::{U16, U32};
use lingxi_format::quant::encode_logp;
use lingxi_format::{Table, Text};

use crate::dictionary::Dictionary;
use crate::entry::Entry;
use crate::error::Error;
use crate::record::{KeyIndex, MAX_SYLLABLES, MAX_TEXT_BYTES, Slot};

impl Dictionary {
    /// 键按音节 id 序列字典序，同键内按权重降序；同键同文本只保留权重最高的一条。
    /// 一元对数概率 = ln(weight / 全部权重之和)，权重 0 按 1 计。
    pub fn from_entries(mut entries: Vec<Entry>) -> Result<Dictionary, Error> {
        if entries.is_empty() {
            return Err(Error::Empty);
        }
        validate(&entries)?;
        entries.sort_by(|a, b| {
            a.syllables.cmp(&b.syllables).then(b.weight.cmp(&a.weight)).then(a.text.cmp(&b.text))
        });
        let total: f64 = entries.iter().map(|e| f64::from(e.weight.max(1))).sum();
        let mut tables = Tables::default();
        let mut start = 0;
        while start < entries.len() {
            let end = group_end(&entries, start);
            tables.push_group(&entries[start..end], total);
            start = end;
        }
        Ok(tables.finish())
    }
}

fn validate(entries: &[Entry]) -> Result<(), Error> {
    for entry in entries {
        let bad = entry.syllables.is_empty()
            || entry.syllables.len() > MAX_SYLLABLES
            || entry.text.is_empty()
            || entry.text.len() > MAX_TEXT_BYTES;
        if bad {
            return Err(Error::InvalidEntry(entry.text.clone()));
        }
    }
    Ok(())
}

/// `start` 所在键组的结束下标（不含）；`entries` 已排序。
fn group_end(entries: &[Entry], start: usize) -> usize {
    let key = &entries[start].syllables;
    start + entries[start..].iter().take_while(|e| &e.syllables == key).count()
}

#[derive(Default)]
struct Tables {
    keys: Vec<U16>,
    index: Vec<KeyIndex>,
    slots: Vec<Slot>,
    text: String,
}

impl Tables {
    fn push_group(&mut self, group: &[Entry], total: f64) {
        let key_off = self.keys.len();
        self.keys.extend(group[0].syllables.iter().map(|&s| U16::new(s)));
        let first_slot = self.slots.len();
        let mut seen: HashSet<&str> = HashSet::new();
        for entry in group.iter().filter(|e| seen.insert(e.text.as_str())) {
            let logp = (f64::from(entry.weight.max(1)) / total).ln() as f32;
            self.slots.push(Slot {
                text_off: U32::new(self.text.len() as u32),
                text_len: entry.text.len() as u8,
                flags: 0,
                logp_q: U16::new(encode_logp(logp)),
            });
            self.text.push_str(&entry.text);
        }
        self.index.push(KeyIndex {
            key_off: U32::new(key_off as u32),
            key_len: group[0].syllables.len() as u8,
            first_slot: U32::new(first_slot as u32),
            slot_count: U16::new((self.slots.len() - first_slot) as u16),
        });
    }

    fn finish(self) -> Dictionary {
        Dictionary {
            keys: Table::owned(self.keys),
            index: Table::owned(self.index),
            slots: Table::owned(self.slots),
            text: Text::owned(self.text),
        }
    }
}
```

`tsv.rs` 测试模块上方：

```rust
//! TSV 导入：`文本 \t 注音 \t 权重`，`#` 开头是注释，权重缺省 100。
use crate::dictionary::Dictionary;
use crate::entry::{Entry, parse_pinyin};
use crate::error::Error;

pub const DEFAULT_WEIGHT: u32 = 100;

pub fn parse_tsv(src: &str) -> Result<Vec<Entry>, Error> {
    let mut entries = Vec::new();
    for (index, raw) in src.lines().enumerate() {
        let line = raw.trim_end();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        entries.push(parse_line(line).map_err(|msg| Error::Parse { line: index + 1, msg })?);
    }
    Ok(entries)
}

fn parse_line(line: &str) -> Result<Entry, String> {
    let mut columns = line.split('\t');
    let text = columns.next().filter(|t| !t.is_empty()).ok_or("missing text")?;
    let pinyin = columns.next().ok_or("missing pinyin")?;
    let weight = match columns.next() {
        None | Some("") => DEFAULT_WEIGHT,
        Some(raw) => raw.parse().map_err(|_| format!("bad weight `{raw}`"))?,
    };
    let syllables = parse_pinyin(pinyin).map_err(|e| e.to_string())?;
    Ok(Entry { syllables, text: text.to_string(), weight })
}

impl Dictionary {
    pub fn parse_tsv(src: &str) -> Result<Dictionary, Error> {
        Dictionary::from_entries(parse_tsv(src)?)
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-dict`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(dict): 记录布局、构建、TSV 导入与样例词库"
```

---

### Task 9: 按位置区间收窄查询

**Files:**
- Create: `crates/lingxi-dict/src/lookup.rs`, `crates/lingxi-dict/tests/lookup_prop.rs`
- Modify: `crates/lingxi-dict/src/lib.rs`（加 `pub mod lookup;`）

**Interfaces:**
- Consumes: Task 8 的 `Dictionary`、`key_syllable`；`lingxi_pinyin::SyllableSpec`。
- Produces: `Dictionary::lookup(&self, &[SyllableSpec]) -> Vec<WordId>`（键长恰等于 `specs.len()`、逐位置落在区间内；顺序：键序，键内按概率降序）；`lookup::LINEAR_SCAN_LIMIT = 48`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-dict/src/lookup.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::{prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn sample() -> Dictionary {
        Dictionary::parse_tsv(SAMPLE).unwrap()
    }

    fn texts(dict: &Dictionary, ids: &[WordId]) -> Vec<&str> {
        ids.iter().map(|&id| dict.text(id).unwrap()).collect()
    }

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    #[test]
    fn exact_key_returns_slots_by_frequency() {
        let dict = sample();
        assert_eq!(texts(&dict, &dict.lookup(&[exact("hao"), exact("de")])), vec!["好的", "好得"]);
        assert_eq!(texts(&dict, &dict.lookup(&[exact("hao")])), vec!["好", "号", "豪", "浩", "耗"]);
    }

    #[test]
    fn range_at_first_position_walks_blocks() {
        let dict = sample();
        assert_eq!(texts(&dict, &dict.lookup(&[range("h"), exact("de")])), vec!["好的", "好得"]);
        assert_eq!(texts(&dict, &dict.lookup(&[range("x")])), vec!["西", "先", "线", "想", "行"]);
    }

    #[test]
    fn range_at_later_position() {
        let dict = sample();
        assert_eq!(texts(&dict, &dict.lookup(&[exact("hao"), range("d")])), vec!["好的", "好得"]);
        assert_eq!(texts(&dict, &dict.lookup(&[range("n"), range("h")])), vec!["你好"]);
    }

    #[test]
    fn key_length_must_match_exactly() {
        let dict = sample();
        assert!(dict.lookup(&[exact("hao"), exact("de"), exact("de")]).is_empty());
        assert_eq!(texts(&dict, &dict.lookup(&[exact("ni")])), vec!["你", "泥"]);
        assert!(dict.lookup(&[exact("zuo")]).is_empty());
    }

    #[test]
    fn empty_or_separator_specs_yield_nothing() {
        let dict = sample();
        assert!(dict.lookup(&[]).is_empty());
        assert!(dict.lookup(&[SyllableSpec::SEPARATOR]).is_empty());
        assert!(dict.lookup(&[exact("hao"), SyllableSpec::SEPARATOR]).is_empty());
    }
}
```

`crates/lingxi-dict/tests/lookup_prop.rs`：

```rust
//! 查询结果必须与暴力过滤一致：随机小词库、随机区间，覆盖线性扫描与分块收窄两条路径。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_dict::{Dictionary, Entry, WordId};
use lingxi_pinyin::SyllableSpec;
use proptest::prelude::*;

fn entry_strategy() -> impl Strategy<Value = (Vec<u16>, u32)> {
    (prop::collection::vec(0u16..30, 1..=4), 1u32..1000)
}

fn spec_strategy() -> impl Strategy<Value = SyllableSpec> {
    (0u16..30, 0u16..30, any::<bool>()).prop_map(|(a, b, full)| {
        let (lo, hi) = (a.min(b), a.max(b));
        if full { SyllableSpec::exact(lo) } else { SyllableSpec::range(lo, hi) }
    })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn lookup_matches_brute_force(
        raw in prop::collection::vec(entry_strategy(), 1..200),
        specs in prop::collection::vec(spec_strategy(), 1..=4),
    ) {
        let entries: Vec<Entry> = raw
            .iter()
            .enumerate()
            .map(|(i, (syllables, weight))| Entry { syllables: syllables.clone(), text: format!("w{i}"), weight: *weight })
            .collect();
        let dict = Dictionary::from_entries(entries.clone()).unwrap();
        let mut expected: Vec<String> = entries
            .iter()
            .filter(|e| e.syllables.len() == specs.len() && e.syllables.iter().zip(&specs).all(|(s, spec)| spec.contains(*s)))
            .map(|e| e.text.clone())
            .collect();
        let mut actual: Vec<String> = dict
            .lookup(&specs)
            .iter()
            .map(|&id: &WordId| dict.text(id).unwrap().to_string())
            .collect();
        expected.sort();
        actual.sort();
        prop_assert_eq!(actual, expected);
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

`lib.rs` 加 `pub mod lookup;`。

Run: `cargo test -p lingxi-dict`
Expected: 编译错误，`lookup` 未定义。

- [ ] **Step 3: 实现查询**

`lookup.rs` 测试模块上方：

```rust
//! 查询：键按音节 id 序列排序，所以「前面位置固定」的键在当前位置上有序，可以二分收窄。
//! 位置是区间时，按实际出现的音节分块，每块递归；剩余条数很少时改线性比对。
use std::ops::Range;

use lingxi_pinyin::SyllableSpec;

use crate::dictionary::Dictionary;
use crate::record::{KeyIndex, WordId};

pub const LINEAR_SCAN_LIMIT: usize = 48;

impl Dictionary {
    /// 键长恰好等于 `specs.len()` 且每个位置落在对应区间内的所有词 id。
    /// 顺序：键的字典序，同键内按概率降序。
    pub fn lookup(&self, specs: &[SyllableSpec]) -> Vec<WordId> {
        let mut out = Vec::new();
        if specs.is_empty() || specs.iter().any(SyllableSpec::is_separator) {
            return out;
        }
        self.narrow(0..self.index.len(), 0, specs, &mut out);
        out
    }

    fn narrow(&self, range: Range<usize>, pos: usize, specs: &[SyllableSpec], out: &mut Vec<WordId>) {
        if range.is_empty() {
            return;
        }
        if pos == specs.len() || range.len() <= LINEAR_SCAN_LIMIT {
            self.scan(range, pos, specs, out);
            return;
        }
        let spec = specs[pos];
        let block = &self.index[range.clone()];
        let mut cursor = range.start + block.partition_point(|k| self.key_syllable(k, pos).is_none_or(|s| s < spec.lo));
        while cursor < range.end {
            let Some(current) = self.key_syllable(&self.index[cursor], pos) else {
                break;
            };
            if current > spec.hi {
                break;
            }
            let same = &self.index[cursor..range.end];
            let block_end = cursor + same.partition_point(|k| self.key_syllable(k, pos) == Some(current));
            self.narrow(cursor..block_end, pos + 1, specs, out);
            cursor = block_end;
        }
    }

    fn scan(&self, range: Range<usize>, pos: usize, specs: &[SyllableSpec], out: &mut Vec<WordId>) {
        for entry in &self.index[range] {
            if usize::from(entry.key_len) != specs.len() {
                continue;
            }
            if (pos..specs.len()).all(|p| self.matches_at(entry, p, specs[p])) {
                let first = entry.first_slot.get();
                out.extend(first..first + u32::from(entry.slot_count.get()));
            }
        }
    }

    fn matches_at(&self, entry: &KeyIndex, pos: usize, spec: SyllableSpec) -> bool {
        self.key_syllable(entry, pos).is_some_and(|s| spec.contains(s))
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-dict`
Expected: 全部通过，含 256 例属性测试。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(dict): 按位置区间收窄查询与属性测试"
```

---

### Task 10: 词库写入 `.lx` 与 mmap 打开

**Files:**
- Create: `crates/lingxi-dict/src/lx.rs`
- Modify: `crates/lingxi-dict/src/lib.rs`（加 `pub mod lx;`）

**Interfaces:**
- Consumes: `lingxi_format::{Container, Writer, Kind}`；`lingxi_pinyin::{TABLE_HASH, table_text}`。
- Produces: `Dictionary::{write(&self, &mut Writer), to_lx_bytes(&self, build_id: u64) -> Vec<u8>, from_container(Arc<Container>) -> Result<Dictionary, Error>, open(&Path) -> Result<Dictionary, Error>, save(&self, &Path, build_id: u64) -> Result<(), Error>}`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-dict/src/lx.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::record::WordId;
    use lingxi_pinyin::{SyllableSpec, prefix_range, syllable_id};

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn sample() -> Dictionary {
        Dictionary::parse_tsv(SAMPLE).unwrap()
    }

    fn texts(dict: &Dictionary, ids: &[WordId]) -> Vec<String> {
        ids.iter().map(|&id| dict.text(id).unwrap().to_string()).collect()
    }

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    #[test]
    fn owned_and_mapped_lookups_agree() {
        let owned = sample();
        let container = Arc::new(Container::from_vec(owned.to_lx_bytes(7)).unwrap());
        assert_eq!(container.header().build_id.get(), 7);
        assert_eq!(container.section(TAG_SYLL), Some(table_text().as_bytes()));
        let mapped = Dictionary::from_container(container).unwrap();
        assert_eq!(mapped.len(), owned.len());
        for specs in [vec![exact("hao"), exact("de")], vec![range("x")], vec![exact("ni")], vec![range("h"), range("d")]] {
            assert_eq!(texts(&mapped, &mapped.lookup(&specs)), texts(&owned, &owned.lookup(&specs)));
        }
        assert_eq!(mapped.logp(3), owned.logp(3));
    }

    #[test]
    fn save_then_open_with_mmap() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.lx");
        let owned = sample();
        owned.save(&path, 9).unwrap();
        let opened = Dictionary::open(&path).unwrap();
        assert_eq!(opened.len(), 44);
        assert_eq!(texts(&opened, &opened.lookup(&[exact("hao"), exact("de")])), vec!["好的", "好得"]);
    }

    #[test]
    fn rejects_foreign_syllable_table() {
        let mut writer = Writer::new(Kind::Base, 0, 12345);
        sample().write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        let result = Dictionary::from_container(container);
        assert!(matches!(result, Err(Error::SyllableTableMismatch { file: 12345, .. })));
    }

    #[test]
    fn rejects_missing_sections() {
        let container = Arc::new(Container::from_vec(Writer::new(Kind::Base, 0, TABLE_HASH).finish()).unwrap());
        let result = Dictionary::from_container(container);
        assert!(matches!(result, Err(Error::Format(lingxi_format::Error::MissingSection(_)))));
    }

    #[test]
    fn open_missing_file_is_io_error() {
        let result = Dictionary::open(Path::new("/nonexistent/x.lx"));
        assert!(matches!(result, Err(Error::Format(lingxi_format::Error::Io(_)))));
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

`lib.rs` 加 `pub mod lx;`。

Run: `cargo test -p lingxi-dict lx`
Expected: 编译错误，`to_lx_bytes` 等未定义。

- [ ] **Step 3: 实现写入与打开**

`lx.rs` 测试模块上方：

```rust
//! 词库与 `.lx` 容器的互转。打开时校验音节表哈希，不一致直接拒绝。
use std::path::Path;
use std::sync::Arc;

use lingxi_format::{Container, Kind, Table, Text, Writer};
use lingxi_pinyin::{TABLE_HASH, table_text};

use crate::dictionary::Dictionary;
use crate::error::Error;
use crate::record::{TAG_KEYS, TAG_KIDX, TAG_SLOT, TAG_SYLL, TAG_TEXT};

impl Dictionary {
    /// 把五个词库分节写进 `writer`；调用方决定 Header 里的构建 id 与哈希。
    pub fn write(&self, writer: &mut Writer) {
        writer
            .add_text(TAG_SYLL, &table_text())
            .add_table(TAG_KEYS, &self.keys)
            .add_table(TAG_KIDX, &self.index)
            .add_table(TAG_SLOT, &self.slots)
            .add_text(TAG_TEXT, &self.text);
    }

    pub fn to_lx_bytes(&self, build_id: u64) -> Vec<u8> {
        let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
        self.write(&mut writer);
        writer.finish()
    }

    pub fn from_container(container: Arc<Container>) -> Result<Dictionary, Error> {
        let file = container.header().syllable_hash.get();
        if file != TABLE_HASH {
            return Err(Error::SyllableTableMismatch { file, engine: TABLE_HASH });
        }
        Ok(Dictionary {
            keys: Table::mapped(Arc::clone(&container), TAG_KEYS)?,
            index: Table::mapped(Arc::clone(&container), TAG_KIDX)?,
            slots: Table::mapped(Arc::clone(&container), TAG_SLOT)?,
            text: Text::mapped(container, TAG_TEXT)?,
        })
    }

    pub fn open(path: &Path) -> Result<Dictionary, Error> {
        Dictionary::from_container(Arc::new(Container::open(path)?))
    }

    pub fn save(&self, path: &Path, build_id: u64) -> Result<(), Error> {
        std::fs::write(path, self.to_lx_bytes(build_id)).map_err(lingxi_format::Error::from)?;
        Ok(())
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-dict`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(dict): 写入 .lx 与 mmap 打开，音节表哈希校验"
```

---
### Task 11: `lingxi-engine` 公共类型、配置与 `Base`

**Files:**
- Create: `crates/lingxi-engine/Cargo.toml`, `src/lib.rs`, `src/error.rs`, `src/constants.rs`, `src/config.rs`, `src/types.rs`, `src/base.rs`

**Interfaces:**
- Consumes: `lingxi_dict::Dictionary`、`lingxi_pinyin::InputScheme`。
- Produces: `KeyEvent::{Char(u8), Backspace, Space, Enter, Select(u16), Escape}`；`PreeditKind::{Committed, Pending, Raw}`、`PreeditSegment { text: String, kind }`；`TextRef::{Static { word_id: u32 }, Owned(String)}`；`CandidateKind::{Sentence, Word, Char, Raw}`、`Candidate { text: TextRef, key_span: u16, kind }`；`Frame { preedit, candidates, commit: Option<String>, has_more: bool, truncated: bool }`（`Default`）；`constants::{MAX_KEYS = 48, MAX_CANDIDATES = 64, MAX_PATHS_PER_START = 64, MAX_WORD_SYLLABLES = 8}`；`EngineConfig { scheme, max_keys, max_candidates, max_paths_per_start, max_word_syllables }`、`EngineConfig::new(InputScheme)`、`Default`；`Base { dict: Dictionary }`、`Base::{from_tsv(&str), from_dictionary(Dictionary), open(&Path)}`；`Error::{Dict(lingxi_dict::Error), Io(std::io::Error)}`。

- [ ] **Step 1: 建 crate 与失败测试**

`crates/lingxi-engine/Cargo.toml`：

```toml
[package]
name = "lingxi-engine"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "引擎门面：按键到候选"

[lints]
workspace = true

[dependencies]
lingxi-dict.workspace = true
lingxi-format.workspace = true
lingxi-pinyin.workspace = true
thiserror.workspace = true

[dev-dependencies]
proptest.workspace = true
tempfile.workspace = true
```

`crates/lingxi-engine/src/lib.rs`（Task 12 再加 dag / candidates / preedit / engine）：

```rust
//! 引擎门面：按键 → Frame。平台无关；本计划只实现前缀候选，整句与上屏在后续计划。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod base;
pub mod config;
pub mod constants;
pub mod error;
pub mod types;

pub use base::Base;
pub use config::EngineConfig;
pub use error::Error;
pub use lingxi_pinyin::InputScheme;
pub use types::{Candidate, CandidateKind, Frame, KeyEvent, PreeditKind, PreeditSegment, TextRef};
```

`crates/lingxi-engine/src/error.rs`：

```rust
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
```

`crates/lingxi-engine/src/constants.rs`：

```rust
//! 可调常数的默认值（spec 附录 B 里本计划涉及的部分）。运行时值在 `EngineConfig`。
pub const MAX_KEYS: usize = 48;
pub const MAX_CANDIDATES: usize = 64;
pub const MAX_PATHS_PER_START: usize = 64;
pub const MAX_WORD_SYLLABLES: usize = 8;
```

`crates/lingxi-engine/src/types.rs`：

```rust
//! 引擎对外的公共类型。后续计划只扩展，不改名。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyEvent {
    Char(u8),
    Backspace,
    Space,
    Enter,
    Select(u16),
    Escape,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PreeditKind {
    /// 本次合成里已经上屏的段（计划 3 起使用）。
    Committed,
    /// 按最优候选的音节边界分组的按键。
    Pending,
    /// 没有任何候选能解释的按键，原样显示。
    Raw,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PreeditSegment {
    pub text: String,
    pub kind: PreeditKind,
}

/// 候选文本：词库词只传 id，供 FFI 零拷贝；合成出来的整句是新字符串。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TextRef {
    Static { word_id: u32 },
    Owned(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CandidateKind {
    Sentence,
    Word,
    Char,
    Raw,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Candidate {
    pub text: TextRef,
    /// 该候选覆盖的按键数（从当前起点算）。
    pub key_span: u16,
    pub kind: CandidateKind,
}

/// 每次事件后按值返回的新快照。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Frame {
    pub preedit: Vec<PreeditSegment>,
    pub candidates: Vec<Candidate>,
    pub commit: Option<String>,
    pub has_more: bool,
    /// 按键数已达上限，后续字符被丢弃。
    pub truncated: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_frame_is_empty() {
        let frame = Frame::default();
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        assert_eq!(frame.commit, None);
        assert!(!frame.has_more && !frame.truncated);
    }

    #[test]
    fn text_ref_equality() {
        assert_eq!(TextRef::Static { word_id: 3 }, TextRef::Static { word_id: 3 });
        assert_ne!(TextRef::Static { word_id: 3 }, TextRef::Owned("x".into()));
    }
}
```

`crates/lingxi-engine/src/config.rs`：

```rust
use lingxi_pinyin::InputScheme;

use crate::constants::{MAX_CANDIDATES, MAX_KEYS, MAX_PATHS_PER_START, MAX_WORD_SYLLABLES};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct EngineConfig {
    pub scheme: InputScheme,
    pub max_keys: usize,
    pub max_candidates: usize,
    pub max_paths_per_start: usize,
    pub max_word_syllables: usize,
}

impl EngineConfig {
    pub fn new(scheme: InputScheme) -> EngineConfig {
        EngineConfig {
            scheme,
            max_keys: MAX_KEYS,
            max_candidates: MAX_CANDIDATES,
            max_paths_per_start: MAX_PATHS_PER_START,
            max_word_syllables: MAX_WORD_SYLLABLES,
        }
    }
}

impl Default for EngineConfig {
    fn default() -> Self {
        EngineConfig::new(InputScheme::QuanPin)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_follow_constants() {
        let config = EngineConfig::default();
        assert_eq!(config.scheme, InputScheme::QuanPin);
        assert_eq!(config.max_keys, 48);
        assert_eq!(config.max_candidates, 64);
        assert_eq!(config.max_paths_per_start, 64);
        assert_eq!(config.max_word_syllables, 8);
    }
}
```

`crates/lingxi-engine/src/base.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    #[test]
    fn loads_tsv_from_str() {
        assert_eq!(Base::from_tsv(SAMPLE).unwrap().dict.len(), 44);
    }

    #[test]
    fn opens_tsv_and_lx_by_extension() {
        let dir = tempfile::tempdir().unwrap();
        let tsv = dir.path().join("d.tsv");
        std::fs::write(&tsv, SAMPLE).unwrap();
        assert_eq!(Base::open(&tsv).unwrap().dict.len(), 44);

        let lx = dir.path().join("d.lx");
        Base::from_tsv(SAMPLE).unwrap().dict.save(&lx, 1).unwrap();
        assert_eq!(Base::open(&lx).unwrap().dict.len(), 44);
    }

    #[test]
    fn missing_files_are_errors() {
        assert!(matches!(Base::open(Path::new("/nonexistent/d.tsv")), Err(Error::Io(_))));
        assert!(matches!(Base::open(Path::new("/nonexistent/d.lx")), Err(Error::Dict(_))));
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

Run: `cargo test -p lingxi-engine`
Expected: 编译错误，`Base` 未定义。

- [ ] **Step 3: 实现 Base**

`base.rs` 测试模块上方：

```rust
//! 基础数据。计划 3 加语言模型字段；引擎一次只持有一份，宿主换数据时重建引擎。
use std::path::Path;

use lingxi_dict::Dictionary;

use crate::error::Error;

pub struct Base {
    pub dict: Dictionary,
}

impl Base {
    pub fn from_tsv(src: &str) -> Result<Base, Error> {
        Ok(Base { dict: Dictionary::parse_tsv(src)? })
    }

    pub fn from_dictionary(dict: Dictionary) -> Base {
        Base { dict }
    }

    /// `.tsv` 解析进内存；其他扩展名按 `.lx` mmap 打开。
    pub fn open(path: &Path) -> Result<Base, Error> {
        let is_tsv = path.extension().and_then(|ext| ext.to_str()) == Some("tsv");
        if is_tsv {
            let src = std::fs::read_to_string(path)?;
            return Base::from_tsv(&src);
        }
        Ok(Base { dict: Dictionary::open(path)? })
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(engine): 公共类型、配置与 Base"
```

---

### Task 12: 音节路径、前缀候选、preedit 与 `Engine`

**Files:**
- Create: `crates/lingxi-engine/src/dag.rs`, `src/candidates/mod.rs`, `src/candidates/prefix.rs`, `src/preedit.rs`, `src/engine.rs`, `crates/lingxi-engine/tests/golden.rs`, `crates/lingxi-engine/tests/engine_prop.rs`
- Modify: `crates/lingxi-engine/src/lib.rs`

**Interfaces:**
- Consumes: Task 11 全部；`lingxi_pinyin::{InputScheme, SyllableSpec, quanpin::SEPARATOR_KEY}`；`Dictionary::{lookup, logp, text}`。
- Produces: `dag::{SpanPath { specs: Vec<SyllableSpec>, bounds: Vec<usize> }, SpanPath::key_end(&self) -> usize, paths_from(InputScheme, &[u8], start: usize, max_syllables: usize, cap: usize) -> Vec<SpanPath>}`；`candidates::prefix::{Ranked { word_id, key_span, syllables, logp, bounds }, rank(&Dictionary, InputScheme, &[u8], &EngineConfig) -> Vec<Ranked>}`；`preedit::build_preedit(&[u8], Option<&Ranked>) -> Vec<PreeditSegment>`；`Engine::{new(Base, EngineConfig), handle(&mut self, KeyEvent) -> Frame, frame(&self) -> Frame, candidates(&self, offset, limit) -> Vec<Candidate>, reset(&mut self), resolve<'a>(&'a self, &'a TextRef) -> &'a str, keys(&self) -> &[u8], config(&self) -> &EngineConfig}`。

- [ ] **Step 1: 写失败测试**

`crates/lingxi-engine/src/dag.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::{prefix_range, syllable_id};

    fn exact(text: &str) -> SyllableSpec {
        SyllableSpec::exact(syllable_id(text).unwrap())
    }

    fn range(prefix: &str) -> SyllableSpec {
        let (lo, hi) = prefix_range(prefix).unwrap();
        SyllableSpec::range(lo, hi)
    }

    fn xiaohe() -> InputScheme {
        InputScheme::by_name("xiaohe").unwrap()
    }

    #[test]
    fn xiaohe_is_a_chain() {
        let paths = paths_from(xiaohe(), b"hcde", 0, 8, 64);
        assert_eq!(
            paths,
            vec![
                SpanPath { specs: vec![exact("hao")], bounds: vec![2] },
                SpanPath { specs: vec![exact("hao"), exact("de")], bounds: vec![2, 4] },
            ]
        );
        assert_eq!(paths[1].key_end(), 4);
    }

    #[test]
    fn quanpin_enumerates_ambiguous_splits() {
        let paths = paths_from(InputScheme::QuanPin, b"nihao", 0, 8, 64);
        assert_eq!(paths.len(), 11);
        assert_eq!(paths[0], SpanPath { specs: vec![exact("ni")], bounds: vec![2] });
        assert!(paths.contains(&SpanPath { specs: vec![exact("ni"), exact("hao")], bounds: vec![2, 5] }));
        assert!(paths.contains(&SpanPath { specs: vec![exact("ni"), range("h"), exact("ao")], bounds: vec![2, 3, 5] }));
        assert!(paths.contains(&SpanPath { specs: vec![range("n")], bounds: vec![1] }));
        assert!(paths.iter().all(|p| p.key_end() <= 5));
    }

    #[test]
    fn respects_cap_and_max_syllables() {
        assert_eq!(paths_from(InputScheme::QuanPin, b"hao", 0, 8, 2).len(), 2);
        let short = paths_from(InputScheme::QuanPin, b"aaaa", 0, 2, 64);
        assert!(!short.is_empty());
        assert!(short.iter().all(|p| p.specs.len() <= 2));
    }

    #[test]
    fn leading_separator_is_consumed_without_a_syllable() {
        let paths = paths_from(InputScheme::QuanPin, b"'a", 0, 8, 64);
        assert_eq!(paths.len(), 2);
        assert!(paths.iter().all(|p| p.key_end() == 2 && p.specs.len() == 1));
    }

    #[test]
    fn nothing_from_invalid_start() {
        assert!(paths_from(InputScheme::QuanPin, b"iu", 0, 8, 64).is_empty());
        assert!(paths_from(InputScheme::QuanPin, b"", 0, 8, 64).is_empty());
        assert!(paths_from(xiaohe(), b"iq", 0, 8, 64).is_empty());
    }
}
```

`crates/lingxi-engine/src/candidates/mod.rs`：

```rust
//! 候选组装。本计划只有前缀候选；整句候选在计划 3 加进来。
pub mod prefix;
```

`crates/lingxi-engine/src/candidates/prefix.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;

    const SAMPLE: &str = include_str!("../../../../assets/sample/sample.tsv");

    fn ranked(scheme: &str, keys: &[u8]) -> (Base, Vec<Ranked>) {
        let base = Base::from_tsv(SAMPLE).unwrap();
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let ranked = rank(&base.dict, config.scheme, keys, &config);
        (base, ranked)
    }

    fn texts(base: &Base, ranked: &[Ranked]) -> Vec<&str> {
        ranked.iter().map(|r| base.dict.text(r.word_id).unwrap()).collect()
    }

    #[test]
    fn longest_cover_first_then_probability() {
        let (base, ranked) = ranked("xiaohe", b"hcde");
        assert_eq!(texts(&base, &ranked), vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]);
        assert_eq!(ranked[0].key_span, 4);
        assert_eq!(ranked[0].syllables, 2);
        assert_eq!(ranked[0].bounds, vec![2, 4]);
        assert_eq!(ranked[2].key_span, 2);
    }

    #[test]
    fn dedupes_by_text_keeping_longest_cover() {
        let (base, ranked) = ranked("quanpin", b"nihao");
        assert_eq!(texts(&base, &ranked), vec!["你好", "你", "泥"]);
        assert_eq!(ranked[1].key_span, 2);
    }

    #[test]
    fn ambiguous_split_is_ranked_by_probability() {
        let (base, ranked) = ranked("quanpin", b"xian");
        assert_eq!(texts(&base, &ranked), vec!["先", "想", "西安", "线", "西", "行"]);
        assert_eq!(ranked[2].syllables, 2);
    }

    #[test]
    fn no_candidates_for_unreadable_keys() {
        let (_, ranked) = ranked("quanpin", b"iu");
        assert!(ranked.is_empty());
    }
}
```

`crates/lingxi-engine/src/preedit.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn top(bounds: Vec<usize>) -> Ranked {
        Ranked { word_id: 0, key_span: bounds.last().copied().unwrap_or(0), syllables: bounds.len(), logp: 0.0, bounds }
    }

    fn texts(segments: &[PreeditSegment]) -> Vec<(&str, PreeditKind)> {
        segments.iter().map(|s| (s.text.as_str(), s.kind)).collect()
    }

    #[test]
    fn groups_keys_by_syllable_bounds() {
        let segments = build_preedit(b"hcde", Some(&top(vec![2, 4])));
        assert_eq!(texts(&segments), vec![("hc", PreeditKind::Pending), ("de", PreeditKind::Pending)]);
    }

    #[test]
    fn uncovered_tail_is_raw() {
        let segments = build_preedit(b"hcdx", Some(&top(vec![2])));
        assert_eq!(texts(&segments), vec![("hc", PreeditKind::Pending), ("dx", PreeditKind::Raw)]);
    }

    #[test]
    fn no_candidate_means_all_raw() {
        assert_eq!(texts(&build_preedit(b"abc", None)), vec![("abc", PreeditKind::Raw)]);
        assert!(build_preedit(b"", None).is_empty());
    }
}
```

`crates/lingxi-engine/src/engine.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::InputScheme;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn engine() -> Engine {
        Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()))
    }

    #[test]
    fn ignores_keys_outside_the_alphabet() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        engine.handle(KeyEvent::Char(b'1'));
        engine.handle(KeyEvent::Char(b'H'));
        engine.handle(KeyEvent::Char(b' '));
        assert_eq!(engine.keys(), b"h");
    }

    #[test]
    fn truncates_at_max_keys_and_recovers_on_backspace() {
        let mut engine = engine();
        let mut frame = Frame::default();
        for _ in 0..49 {
            frame = engine.handle(KeyEvent::Char(b'a'));
        }
        assert!(frame.truncated);
        assert_eq!(engine.keys().len(), 48);
        let frame = engine.handle(KeyEvent::Backspace);
        assert!(!frame.truncated);
        assert_eq!(engine.keys().len(), 47);
    }

    #[test]
    fn escape_and_reset_clear_everything() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        let frame = engine.handle(KeyEvent::Escape);
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        engine.handle(KeyEvent::Char(b'h'));
        engine.reset();
        assert!(engine.keys().is_empty());
    }

    #[test]
    fn unsupported_events_echo_current_state() {
        let mut engine = engine();
        let before = engine.handle(KeyEvent::Char(b'h'));
        assert_eq!(engine.handle(KeyEvent::Space), before);
        assert_eq!(engine.handle(KeyEvent::Enter), before);
        assert_eq!(engine.handle(KeyEvent::Select(0)), before);
    }

    #[test]
    fn resolves_owned_and_static_text() {
        let engine = engine();
        assert_eq!(engine.resolve(&TextRef::Owned("x".into())), "x");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0 }), "啊");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 9999 }), "");
    }
}
```

`crates/lingxi-engine/tests/golden.rs`：

```rust
//! 样例词库上的端到端黄金用例（spec 11.1）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::{Base, CandidateKind, Engine, EngineConfig, Frame, InputScheme, KeyEvent, PreeditKind};

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn engine(scheme: &str) -> Engine {
    Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::new(InputScheme::by_name(scheme).unwrap()))
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts<'a>(engine: &'a Engine, frame: &'a Frame) -> Vec<&'a str> {
    frame.candidates.iter().map(|c| engine.resolve(&c.text)).collect()
}

fn preedit(frame: &Frame) -> Vec<&str> {
    frame.preedit.iter().map(|s| s.text.as_str()).collect()
}

#[test]
fn xiaohe_hcde_gives_haode() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hcde");
    let texts = texts(&engine, &frame);
    assert_eq!(&texts[..2], ["好的", "好得"]);
    assert!(texts.contains(&"好"));
    assert_eq!(frame.candidates[0].key_span, 4);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(preedit(&frame), ["hc", "de"]);
    assert!(frame.preedit.iter().all(|s| s.kind == PreeditKind::Pending));
    assert!(!frame.has_more && !frame.truncated && frame.commit.is_none());
}

#[test]
fn quanpin_nihao() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "nihao");
    assert_eq!(texts(&engine, &frame), ["你好", "你", "泥"]);
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(preedit(&frame), ["ni", "hao"]);
}

#[test]
fn quanpin_xian_keeps_both_splits() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xian");
    let texts = texts(&engine, &frame);
    assert_eq!(texts[0], "先");
    assert!(texts.contains(&"西安"));
    assert!(texts.contains(&"想"));
    let xian = frame.candidates.iter().find(|c| engine.resolve(&c.text) == "西安").unwrap();
    assert_eq!(xian.key_span, 4);
    assert_eq!(xian.kind, CandidateKind::Word);
}

#[test]
fn apostrophe_forces_the_split() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "xi'an");
    assert_eq!(texts(&engine, &frame)[0], "西安");
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(preedit(&frame), ["xi'", "an"]);
}

#[test]
fn backspace_keeps_partial_matches() {
    let mut engine = engine("xiaohe");
    type_keys(&mut engine, "hcde");
    let frame = engine.handle(KeyEvent::Backspace);
    assert_eq!(texts(&engine, &frame)[0], "好的");
    assert_eq!(frame.candidates[0].key_span, 3);
    assert_eq!(preedit(&frame), ["hc", "d"]);
}

#[test]
fn single_syllable_candidates_are_chars() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    assert_eq!(texts(&engine, &frame), ["好", "号", "豪", "浩", "耗"]);
    assert!(frame.candidates.iter().all(|c| c.kind == CandidateKind::Char));
}

#[test]
fn paging_returns_the_same_order() {
    let mut engine = engine("xiaohe");
    let frame = type_keys(&mut engine, "hc");
    let page = engine.candidates(1, 2);
    assert_eq!(page, frame.candidates[1..3].to_vec());
    assert!(engine.candidates(10, 5).is_empty());
}

#[test]
fn unreadable_keys_show_raw_preedit() {
    let mut engine = engine("quanpin");
    let frame = type_keys(&mut engine, "iu");
    assert!(frame.candidates.is_empty());
    assert_eq!(frame.preedit, vec![lingxi_engine::PreeditSegment { text: "iu".into(), kind: PreeditKind::Raw }]);
}
```

`crates/lingxi-engine/tests/engine_prop.rs`：

```rust
//! 任意事件流不 panic，且 preedit 长度恒等于按键数、候选覆盖不超过按键数。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use proptest::prelude::*;

const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

fn event() -> impl Strategy<Value = KeyEvent> {
    prop_oneof![
        any::<u8>().prop_map(KeyEvent::Char),
        Just(KeyEvent::Backspace),
        Just(KeyEvent::Escape),
        Just(KeyEvent::Space),
        Just(KeyEvent::Enter),
        (0u16..8).prop_map(KeyEvent::Select),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn never_panics_and_keeps_invariants(events in prop::collection::vec(event(), 0..80), xiaohe in any::<bool>()) {
        let scheme = if xiaohe { InputScheme::by_name("xiaohe").unwrap() } else { InputScheme::QuanPin };
        let mut engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::new(scheme));
        for event in events {
            let frame = engine.handle(event);
            let preedit_len: usize = frame.preedit.iter().map(|s| s.text.len()).sum();
            prop_assert_eq!(preedit_len, engine.keys().len());
            prop_assert!(engine.keys().len() <= 48);
            prop_assert!(frame.candidates.len() <= 64);
            prop_assert!(frame.candidates.iter().all(|c| usize::from(c.key_span) <= engine.keys().len()));
        }
    }
}
```

- [ ] **Step 2: 运行测试，确认编译失败**

`lib.rs` 加：

```rust
pub mod candidates;
pub mod dag;
pub mod engine;
pub mod preedit;

pub use engine::Engine;
```

Run: `cargo test -p lingxi-engine`
Expected: 编译错误，`paths_from`、`rank`、`build_preedit`、`Engine` 未定义。

- [ ] **Step 3: 实现路径枚举、前缀候选、preedit 与 Engine**

`dag.rs` 测试模块上方：

```rust
//! 从某个按键偏移出发枚举音节路径，也就是词图的格子。全拼靠 DAG 边表达切分歧义，
//! 双拼退化成一条链。计划 3 的整句转换从所有偏移调用它。
use lingxi_pinyin::{InputScheme, SyllableSpec};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpanPath {
    pub specs: Vec<SyllableSpec>,
    /// 每个音节结束后的按键偏移（含折进去的撇号）。
    pub bounds: Vec<usize>,
}

impl SpanPath {
    pub fn key_end(&self) -> usize {
        self.bounds.last().copied().unwrap_or(0)
    }
}

/// 从 `start` 出发、最多 `max_syllables` 个音节的所有路径，长音节优先，最多 `cap` 条。
pub fn paths_from(scheme: InputScheme, keys: &[u8], start: usize, max_syllables: usize, cap: usize) -> Vec<SpanPath> {
    let mut walker = Walker { scheme, keys, max_syllables, cap, specs: Vec::new(), bounds: Vec::new(), out: Vec::new() };
    walker.walk(start, true);
    walker.out
}

struct Walker<'a> {
    scheme: InputScheme,
    keys: &'a [u8],
    max_syllables: usize,
    cap: usize,
    specs: Vec<SyllableSpec>,
    bounds: Vec<usize>,
    out: Vec<SpanPath>,
}

impl Walker<'_> {
    fn walk(&mut self, at: usize, record: bool) {
        if self.out.len() >= self.cap {
            return;
        }
        if record && !self.specs.is_empty() {
            self.out.push(SpanPath { specs: self.specs.clone(), bounds: self.bounds.clone() });
        }
        if self.specs.len() >= self.max_syllables {
            return;
        }
        for edge in self.scheme.edges_at(self.keys, at) {
            let next = at + usize::from(edge.len);
            if edge.spec.is_separator() {
                self.walk(next, false);
                continue;
            }
            self.specs.push(edge.spec);
            self.bounds.push(next);
            self.walk(next, true);
            self.specs.pop();
            self.bounds.pop();
        }
    }
}
```

`candidates/prefix.rs` 测试模块上方：

```rust
//! 前缀候选：从起点 0 出发的所有格子查词，按覆盖长度、概率排序，按文本去重。
use std::collections::HashSet;

use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::InputScheme;

use crate::config::EngineConfig;
use crate::dag::paths_from;

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    pub logp: f32,
    pub bounds: Vec<usize>,
}

pub fn rank(dict: &Dictionary, scheme: InputScheme, keys: &[u8], config: &EngineConfig) -> Vec<Ranked> {
    let mut ranked = Vec::new();
    for path in paths_from(scheme, keys, 0, config.max_word_syllables, config.max_paths_per_start) {
        for word_id in dict.lookup(&path.specs) {
            if let Some(logp) = dict.logp(word_id) {
                ranked.push(Ranked {
                    word_id,
                    key_span: path.key_end(),
                    syllables: path.specs.len(),
                    logp,
                    bounds: path.bounds.clone(),
                });
            }
        }
    }
    ranked.sort_by(|a, b| {
        b.key_span.cmp(&a.key_span).then(b.logp.total_cmp(&a.logp)).then(a.word_id.cmp(&b.word_id))
    });
    dedupe_by_text(dict, ranked)
}

fn dedupe_by_text(dict: &Dictionary, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked.into_iter().filter(|r| dict.text(r.word_id).is_some_and(|text| seen.insert(text))).collect()
}
```

`preedit.rs` 测试模块上方：

```rust
//! preedit：按最优候选的音节边界把按键分组；没被覆盖的尾巴原样作为 Raw 段。
use crate::candidates::prefix::Ranked;
use crate::types::{PreeditKind, PreeditSegment};

pub fn build_preedit(keys: &[u8], top: Option<&Ranked>) -> Vec<PreeditSegment> {
    let bounds = top.map_or(&[][..], |r| r.bounds.as_slice());
    let mut segments = Vec::new();
    let mut prev = 0;
    for &end in bounds {
        segments.push(segment(&keys[prev..end], PreeditKind::Pending));
        prev = end;
    }
    if prev < keys.len() {
        segments.push(segment(&keys[prev..], PreeditKind::Raw));
    }
    segments
}

fn segment(keys: &[u8], kind: PreeditKind) -> PreeditSegment {
    PreeditSegment { text: String::from_utf8_lossy(keys).into_owned(), kind }
}
```

`engine.rs` 测试模块上方：

```rust
//! 引擎门面。本计划只实现按键累积与前缀候选；上屏、整句、联想在后续计划接入同一个状态机。
use lingxi_pinyin::quanpin::SEPARATOR_KEY;

use crate::base::Base;
use crate::candidates::prefix::{Ranked, rank};
use crate::config::EngineConfig;
use crate::preedit::build_preedit;
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    base: Base,
    config: EngineConfig,
    keys: Vec<u8>,
    truncated: bool,
}

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine { base, config, keys: Vec::new(), truncated: false }
    }

    pub fn config(&self) -> &EngineConfig {
        &self.config
    }

    pub fn keys(&self) -> &[u8] {
        &self.keys
    }

    /// 永不 panic、永不失败：非法键忽略，超长丢弃并标记 `truncated`。
    pub fn handle(&mut self, event: KeyEvent) -> Frame {
        match event {
            KeyEvent::Char(key) => self.push_key(key),
            KeyEvent::Backspace => {
                self.keys.pop();
                self.truncated = false;
            }
            KeyEvent::Escape => self.reset(),
            // 选词与上屏在计划 3 实现；现在只回显当前状态。
            KeyEvent::Space | KeyEvent::Enter | KeyEvent::Select(_) => {}
        }
        self.frame()
    }

    fn push_key(&mut self, key: u8) {
        if !(key.is_ascii_lowercase() || key == SEPARATOR_KEY) {
            return;
        }
        if self.keys.len() >= self.config.max_keys {
            self.truncated = true;
            return;
        }
        self.keys.push(key);
    }

    pub fn reset(&mut self) {
        self.keys.clear();
        self.truncated = false;
    }

    pub fn frame(&self) -> Frame {
        let ranked = self.ranked();
        let preedit = build_preedit(&self.keys, ranked.first());
        let has_more = ranked.len() > self.config.max_candidates;
        let candidates = ranked.iter().take(self.config.max_candidates).map(to_candidate).collect();
        Frame { preedit, candidates, commit: None, has_more, truncated: self.truncated }
    }

    /// 展开面板分页。每次重算；缓存留给计划 3 的 SpanCache。
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate> {
        self.ranked().iter().skip(offset).take(limit).map(to_candidate).collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.base.dict.text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    fn ranked(&self) -> Vec<Ranked> {
        rank(&self.base.dict, self.config.scheme, &self.keys, &self.config)
    }
}

fn to_candidate(ranked: &Ranked) -> Candidate {
    let kind = if ranked.syllables == 1 { CandidateKind::Char } else { CandidateKind::Word };
    Candidate { text: TextRef::Static { word_id: ranked.word_id }, key_span: ranked.key_span as u16, kind }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-engine`
Expected: 全部通过，含 8 个黄金用例与属性测试。

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(engine): 音节路径、前缀候选与 Engine 门面"
```

---
### Task 13: `lingxi-cli`：`query` 与 `pack`

**Files:**
- Create: `crates/lingxi-cli/Cargo.toml`, `src/main.rs`, `src/commands/mod.rs`, `src/commands/query.rs`, `src/commands/pack.rs`, `crates/lingxi-cli/tests/cli.rs`

**Interfaces:**
- Consumes: `lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent}`；`lingxi_dict::Dictionary::{parse_tsv, save, len, key_count}`。
- Produces: 二进制 `lingxi`；`lingxi query <keys> [--dict PATH] [--scheme quanpin|xiaohe] [--limit N]`；`lingxi pack --tsv PATH --out PATH`；`commands::query::render(&Engine, &Frame, usize) -> String`；`commands::pack::fnv1a(&[u8]) -> u64`。

- [ ] **Step 1: 建 crate 与失败测试**

`crates/lingxi-cli/Cargo.toml`：

```toml
[package]
name = "lingxi-cli"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "灵犀核心引擎命令行：查询、打包"

[[bin]]
name = "lingxi"
path = "src/main.rs"

[lints]
workspace = true

[dependencies]
clap.workspace = true
lingxi-dict.workspace = true
lingxi-engine.workspace = true

[dev-dependencies]
tempfile.workspace = true
```

`crates/lingxi-cli/tests/cli.rs`（用 Cargo 注入的 `CARGO_BIN_EXE_lingxi` 找二进制，不需要 assert_cmd）：

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn sample() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../assets/sample/sample.tsv")
}

fn lingxi(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lingxi")).args(args).output().unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

#[test]
fn query_xiaohe_prints_haode_first() {
    let dict = sample();
    let output = lingxi(&["query", "hcde", "--scheme", "xiaohe", "--dict", dict.to_str().unwrap()]);
    assert!(output.status.success());
    let text = stdout(&output);
    assert!(text.starts_with("preedit: hc de\n"), "{text}");
    assert!(text.contains("1. 好的  [4 keys]\n"), "{text}");
    assert!(text.contains("2. 好得  [4 keys]\n"), "{text}");
}

#[test]
fn pack_then_query_lx() {
    let dir = tempfile::tempdir().unwrap();
    let lx = dir.path().join("sample.lx");
    let dict = sample();
    let packed = lingxi(&["pack", "--tsv", dict.to_str().unwrap(), "--out", lx.to_str().unwrap()]);
    assert!(packed.status.success(), "{}", String::from_utf8_lossy(&packed.stderr));
    assert!(stdout(&packed).contains("wrote 44 entries"));
    let output = lingxi(&["query", "nihao", "--dict", lx.to_str().unwrap()]);
    assert!(output.status.success());
    assert!(stdout(&output).contains("1. 你好  [5 keys]\n"));
}

#[test]
fn limit_truncates_and_marks_more() {
    let dict = sample();
    let output = lingxi(&["query", "hc", "--scheme", "xiaohe", "--limit", "2", "--dict", dict.to_str().unwrap()]);
    let text = stdout(&output);
    assert!(text.contains("2. 号  [2 keys]\n...\n"), "{text}");
    assert!(!text.contains("3. "));
}

#[test]
fn unknown_scheme_and_missing_dict_fail() {
    let dict = sample();
    assert!(!lingxi(&["query", "a", "--scheme", "nope", "--dict", dict.to_str().unwrap()]).status.success());
    assert!(!lingxi(&["query", "a", "--dict", "/nonexistent/d.tsv"]).status.success());
}

#[test]
fn unreadable_keys_report_no_candidates() {
    let dict = sample();
    let output = lingxi(&["query", "iu", "--dict", dict.to_str().unwrap()]);
    assert!(stdout(&output).contains("(no candidates)\n"));
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run: `cargo test -p lingxi-cli`
Expected: 编译错误，二进制不存在（`CARGO_BIN_EXE_lingxi` 未定义）。

- [ ] **Step 3: 实现命令行**

`crates/lingxi-cli/src/main.rs`：

```rust
//! 灵犀核心引擎命令行：查询、打包。评测与基准在计划 3。
#![forbid(unsafe_code)]

mod commands;

use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(name = "lingxi", about = "灵犀核心引擎命令行", version)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// 查询按键序列的候选
    Query {
        /// 按键序列，如 hcde 或 nihao
        keys: String,
        /// 词库：.tsv 解析进内存，其他扩展名按 .lx 映射
        #[arg(long, default_value = "assets/sample/sample.tsv")]
        dict: PathBuf,
        /// quanpin 或 xiaohe
        #[arg(long, default_value = "quanpin")]
        scheme: String,
        /// 最多打印几条候选
        #[arg(long, default_value_t = 10)]
        limit: usize,
    },
    /// 把 TSV 词库打包成 .lx
    Pack {
        #[arg(long)]
        tsv: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::Query { keys, dict, scheme, limit } => commands::query::run(&keys, &dict, &scheme, limit),
        Command::Pack { tsv, out } => commands::pack::run(&tsv, &out),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
```

`crates/lingxi-cli/src/commands/mod.rs`：

```rust
pub mod pack;
pub mod query;

pub type CommandResult = Result<(), Box<dyn std::error::Error>>;
```

`crates/lingxi-cli/src/commands/query.rs`：

```rust
//! `lingxi query`：把按键逐个喂给引擎，打印最后一帧。
use std::path::Path;

use lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};

use super::CommandResult;

pub fn run(keys: &str, dict: &Path, scheme: &str, limit: usize) -> CommandResult {
    let scheme = InputScheme::by_name(scheme)
        .ok_or_else(|| format!("unknown scheme `{scheme}`; use quanpin or xiaohe"))?;
    let base = Base::open(dict)?;
    let mut engine = Engine::new(base, EngineConfig::new(scheme));
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    print!("{}", render(&engine, &frame, limit));
    Ok(())
}

pub fn render(engine: &Engine, frame: &Frame, limit: usize) -> String {
    let preedit: Vec<&str> = frame.preedit.iter().map(|s| s.text.as_str()).collect();
    let mut out = format!("preedit: {}\n", preedit.join(" "));
    if frame.candidates.is_empty() {
        out.push_str("(no candidates)\n");
    }
    for (index, candidate) in frame.candidates.iter().take(limit).enumerate() {
        out.push_str(&format!("{}. {}  [{} keys]\n", index + 1, engine.resolve(&candidate.text), candidate.key_span));
    }
    if frame.candidates.len() > limit || frame.has_more {
        out.push_str("...\n");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../../assets/sample/sample.tsv");

    #[test]
    fn renders_numbered_candidates() {
        let mut engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()));
        let mut frame = Frame::default();
        for key in b"hcde" {
            frame = engine.handle(KeyEvent::Char(*key));
        }
        let text = render(&engine, &frame, 2);
        assert_eq!(text, "preedit: hc de\n1. 好的  [4 keys]\n2. 好得  [4 keys]\n...\n");
    }

    #[test]
    fn renders_empty_frame() {
        let engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::default());
        assert_eq!(render(&engine, &Frame::default(), 5), "preedit: \n(no candidates)\n");
    }
}
```

`crates/lingxi-cli/src/commands/pack.rs`：

```rust
//! `lingxi pack`：TSV → .lx，构建 id 取 TSV 内容的 FNV-1a。真正的 lx-build 在计划 2。
use std::path::Path;

use lingxi_dict::Dictionary;

use super::CommandResult;

pub fn run(tsv: &Path, out: &Path) -> CommandResult {
    let src = std::fs::read_to_string(tsv)?;
    let dict = Dictionary::parse_tsv(&src)?;
    let build_id = fnv1a(src.as_bytes());
    dict.save(out, build_id)?;
    println!(
        "wrote {} entries ({} keys) to {} with build id {build_id:#018x}",
        dict.len(),
        dict.key_count(),
        out.display()
    );
    Ok(())
}

pub fn fnv1a(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for &byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fnv1a_matches_reference_vectors() {
        assert_eq!(fnv1a(b""), 0xcbf2_9ce4_8422_2325);
        assert_eq!(fnv1a(b"a"), 0xaf63_dc4c_8601_ec8c);
    }

    #[test]
    fn pack_rejects_bad_tsv() {
        let dir = tempfile::tempdir().unwrap();
        let tsv = dir.path().join("bad.tsv");
        std::fs::write(&tsv, "你\tzzz\n").unwrap();
        assert!(run(&tsv, &dir.path().join("out.lx")).is_err());
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run: `cargo test -p lingxi-cli`
Expected: 5 个集成测试与 4 个单元测试通过。再手动跑一次：

```bash
cargo run -q -p lingxi-cli -- query hcde --scheme xiaohe
```

Expected 输出：

```
preedit: hc de
1. 好的  [4 keys]
2. 好得  [4 keys]
3. 好  [2 keys]
4. 号  [2 keys]
5. 豪  [2 keys]
6. 浩  [2 keys]
7. 耗  [2 keys]
```

- [ ] **Step 5: 格式化、lint，提交**

```bash
cargo fmt --all && cargo clippy --all-targets -- -D warnings
git add -A && git commit -m "feat(cli): query 与 pack 子命令"
```

---

### Task 14: 验收门禁：覆盖率、审计、iOS 交叉检查、文件规模

**Files:**
- Modify: 视门禁结果补测试；`README.md`

**Interfaces:**
- Consumes: 全部前序任务。
- Produces: 本地跑通 CI 的全部步骤；覆盖率 ≥ 80%；无文件超 800 行。

- [ ] **Step 1: 安装门禁工具（一次性）**

```bash
cargo install cargo-llvm-cov cargo-audit --locked
rustup target add aarch64-apple-ios   # rust-toolchain.toml 已声明，通常已装；重复执行无害
```

- [ ] **Step 2: 跑格式、lint、测试**

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
```

Expected: 三条全部成功。任何失败先修再往下。

- [ ] **Step 3: 跑覆盖率**

```bash
cargo llvm-cov --workspace --fail-under-lines 80
cargo llvm-cov --workspace --summary-only
```

Expected: 总行覆盖 ≥ 80%。若不足，看 `--summary-only` 里覆盖最低的文件。最可能的缺口与对应补法：
- `lingxi-format/src/error.rs` 的 Display：在 `error.rs` 加测试，逐个变体 `format!("{}", err)` 断言包含关键字（如 `Error::Misaligned(*b"TEST")` 的字符串含 `"TEST"` 与 `"aligned"`）。
- `lingxi-cli/src/main.rs` 的 `main`：集成测试已覆盖 `query`/`pack` 两条分支；`--help` 再加一个集成测试 `lingxi(&["--help"])` 断言成功。
- `lingxi-engine/src/engine.rs` 的 `config()`：在 `engine.rs` 测试里加 `assert_eq!(engine.config().max_keys, 48)`。

补完重跑到 ≥ 80% 为止。

- [ ] **Step 4: 审计与 iOS 交叉检查**

```bash
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
```

Expected: `cargo audit` 无 vulnerability（warning 级别的 unmaintained 允许，记录在提交信息里）；iOS `check` 成功。若 iOS 缺 SDK 报错 `xcrun: error`，先 `xcode-select --install`。

- [ ] **Step 5: 文件规模与 unsafe 检查**

```bash
find crates -name '*.rs' | xargs wc -l | sort -n | tail -5
grep -rn "unsafe" crates --include='*.rs' | grep -v "forbid(unsafe_code)"
```

Expected: 没有文件超过 800 行（`syllable.rs` 约 120 行，最长应是 `lookup.rs` 或 `engine.rs`，都在 400 行内）；`unsafe` 只出现在 `lingxi-format/src/container.rs` 与 `lingxi-format/src/view/text.rs` 各一处，且每处上方有 `// SAFETY:` 注释。

- [ ] **Step 6: 更新 README 并提交**

在 `README.md` 末尾追加：

```markdown
## 开发门禁

```bash
cargo fmt --all --check
cargo clippy --all-targets -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
```

计划 1 交付：`.lx` 容器、全拼与小鹤双拼音节层、mmap 词库查询、前缀候选引擎、`lingxi query` / `lingxi pack`。整句转换、学习与数据生产见后续计划。
```

```bash
git add -A && git commit -m "chore: 验收门禁通过，补 README"
```

---

## 计划自审记录

**Spec 覆盖（本计划范围内）**
- 5.1 仓库与命名、5.2 硬约束、5.3 crate 结构（format / pinyin / dict / engine / cli）→ Task 1、5、8、11、13；`lingxi-lm`、`lingxi-learning`、`tools/` 属计划 2–4。
- 6.1 容器 → Task 1–4；6.2 词库五节布局与「槽下标即词 id」→ Task 8、10；`BOFF`/`BSUC` 属计划 3；6.3 查询语义 → Task 9；6.5/6.6 体积与内存 → 计划 2、5。
- 7.1 输入前端（全拼 DAG 边、撇号、小鹤表驱动、半音节）→ Task 6–7；7.2 词图与束搜索 → 计划 3（Task 12 的 `paths_from` 是它的格子枚举）；7.3 候选组装第 2、3 条 → Task 12（第 1 条整句在计划 3）；7.4 上屏 → 计划 3；7.5 API：`Engine::new/handle/candidates/reset`、`KeyEvent`、`Frame`、`Candidate`、`TextRef` → Task 11–12，`predictions` 与 `with_learner` 分别在计划 3、4。
- 10 错误处理（加载路径 `Result`、按键路径不 panic、`unsafe` 只在 format、禁 unwrap、`log` 门面）→ Task 1、2、4、12；本计划没有日志调用，`log` 依赖到计划 4 落盘时再加。
- 11.1 测试（format / pinyin / dict / engine 单元、黄金用例、属性测试、CI）→ 各任务 + Task 14；11.2 评测 `eval`/`bench` → 计划 3。
- 12 分期 0、1 → 本计划。

**与 spec 的有意偏离**（已同步进 spec 或在此声明）
- 音节表哈希放 Header 而非 META（spec 6.1 已改）。
- 「音节 trie」用 414 条排序表加二分实现，语义相同、代码更少；spec 5.3 的措辞保留，不构成接口差异。
- 撇号折进前一音节的边长，DAG 只在开头或连续撇号时看到 `SEPARATOR` 边；spec 7.1「撇号强制边界」的语义不变。
- `Base` 在本计划只有 `dict` 字段；计划 3 加 `lm`。`Engine::new(Base, EngineConfig)` 签名不变。
- `Engine::candidates` 每次重算，`SpanCache` 与增量束在计划 3 一起做。

**类型一致性核对**
- `SyllableSpec { lo, hi, full }`、`Edge { len: u8, spec }`：Task 6 定义，Task 7、9、12 使用一致。
- `Dictionary::lookup(&[SyllableSpec]) -> Vec<WordId>`：Task 9 定义，Task 10、12 使用一致。
- `Ranked { word_id, key_span: usize, syllables, logp, bounds }`：Task 12 内定义与使用一致；`Candidate.key_span: u16` 在 `to_candidate` 处转换。
- `Base::open(&Path)`：Task 11 定义，Task 13 传 `&PathBuf` 自动解引用。
- `Writer::add_table(&mut self, Tag, &[T])`：Task 3 定义；Task 10 传 `&self.keys`（`Table<U16>`）靠 Deref 强转为 `&[U16]`。

**已知留白（不是占位，是明确不做）**
- 本计划不装 `foldhash`、`log`：没有使用点。
- CLI `query` 用 `--dict` 的默认相对路径只在仓库根目录下可用；测试里传绝对路径。
