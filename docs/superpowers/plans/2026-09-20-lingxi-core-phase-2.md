# 灵犀核心引擎 计划 2（分期 2：数据生产）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付 `tools/corpus`（Python 语料流水线）、`tools/lx-build`（Rust 导入、统计、打包）与 `lingxi-lm` 读取端，在本机真跑出 `seed.lx`（≤ 8MB）与 `base.lx`（≤ 40MB）及构建报告；`lingxi query nihao --dict data/out/base.lx` 首选「你好」。

**Architecture:** 语料在 Python 里下载、繁转简、切句、留出后落成纯文本；`lx-build` 把 rime-ice / pinyin-data / phrase-pinyin-data 导成五列 `vocab.tsv`（文本、音节、权重、读音先验、flags），用一元最大概率切词两遍统计文本级一元二元，打包时按读音先验把计数拆到词槽、与 rime 权重伪计数融合成 `SLOT` 的一元概率，再把二元插值量化成 `BOFF`/`BSUC`/`SSUC`，`META` 写第一节。新 crate `lingxi-lm` 只读这三节（CSR 二分），`Base` 在打开 `.lx` 时顺带装上它，引擎本身不用它（计划 3）。

**Tech Stack:** Rust 1.96.0（edition 2024）；新 crate `lingxi-lm`（依赖只有 lingxi-format、thiserror、zerocopy）与 `tools/lx-build`（clap 4、rayon 1.12、foldhash 0.2）；Python ≥ 3.12 由 uv 管理（huggingface_hub 1.32.0、pyarrow 25.0.1、opencc 1.4.2、pytest 9.1.1）；GNU make。

**Spec:** `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`（2026-09-20 修订版；本计划覆盖 §5.3 的 lingxi-lm 与 tools、§6.1 META、§6.2 全部分节的写入侧、§6.4 的读取端、§9 全部、§11.1 中 lingxi-lm 与数据工具的测试、§12 分期 2）

## Global Constraints

- Rust stable 1.96.0，edition 2024，`rust-toolchain.toml` 钉版本；许可 `MIT OR Apache-2.0`。
- 引擎及其依赖不调用任何系统 API、不联网；文件 I/O 只出现在明确的加载与落盘入口。
- 热路径依赖白名单：`memmap2`、`zerocopy`、`thiserror`、`foldhash`、`log`（门面）。`serde` 只准出现在 `tools/` 与 `lingxi-cli`（本计划不引入 serde）；`tokio` 不进任何引擎 crate；`rayon` 只准在 `tools/`。新建的 `lingxi-lm` 是引擎 crate，依赖只有 `lingxi-format`、`thiserror`、`zerocopy`。
- `unsafe` 只允许出现在 `lingxi-format` 的视图代码，每处注明不变量；其余 crate（含 `lingxi-lm`、`lx-build`）`#![forbid(unsafe_code)]`。
- 非测试代码禁 `unwrap`/`expect`（clippy `unwrap_used`、`expect_used` 拒绝）；测试模块用 `#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]` 放开；集成测试文件顶部 `#![allow(clippy::unwrap_used, clippy::expect_used)]`。
- 每个源文件 200–400 行，上限 800；函数 50 行内；嵌套不超过 4 层。
- 引擎对外接口按值返回新对象，不暴露内部可变引用。按键处理永不 panic、永不返回错误。
- 测试覆盖率 ≥ 80%（`cargo llvm-cov --workspace --fail-under-lines 80`，workspace 含 `tools/lx-build`）。
- **不引入 GPL 代码。rime-ice 的 `dict.yaml` 只能被 `lx-build import-rime` 在运行时读取；任何测试固定件、样例、注释、文档都不得复制 rime-ice 的词条、注释或权重，固定件全部自造。** pinyin-data / phrase-pinyin-data（MIT）、LCCC（MIT）可以在测试里出现少量自造的同格式行，但不复制其文件内容。
- 数据文件不入库：`data/` 与 `*.lx` 已在 `.gitignore`（`assets/**/*.lx` 例外，本计划不往 `assets/` 放 `.lx`）。入库的只有 `assets/licenses/`、`docs/data/`。
- 版本钉死（写进 `tools/corpus/sources.toml`，不得改动）：rime-ice `158d8a218b974383336d4e2e7c919affc570d410`；pinyin-data `923b108dc5d45dee061324c011b478fb649f8b73`；phrase-pinyin-data `cee0ed6e6e4898580cafd2bd5e3723e20b214aa0`；HF 数据集 `wikimedia/wikipedia` revision `b04c8d1ceb2f5cd4588862100d08de323dccfbaa` 目录 `20231101.zh`（6 个 parquet）；HF 数据集 `silver/lccc` revision `5bd582fa28cd7143f2f9c852e08e23089d677c44`（`lccc_base_{train,valid,test}.jsonl.gz`）。
- 网络只在 Task 17（抓许可文本）与 Task 18（真实构建）使用；CI 不下载语料、不跑真实构建，只跑固定件测试。
- 提交信息 `<type>: <description>`，type ∈ feat/fix/refactor/docs/test/chore/perf/ci；**不加任何署名行**（用户全局规则）。每个任务结束前 `cargo fmt --all` 与 `cargo clippy --all-targets --all-features -- -D warnings` 必须干净；Python 任务结束前 `uv run --project tools/corpus pytest -q` 必须通过。
- 所有命令在仓库根 `/Volumes/TBU/Workspace/Resonance/lingxi-core` 执行。

---

## 文件结构

```
lingxi-core/
├── Cargo.toml                          members 加 tools/lx-build；workspace deps 加 lingxi-lm、rayon、foldhash
├── Makefile                            download / corpus / vocab / counts / seed / base / keys / all / check
├── crates/lingxi-format/src/
│   ├── writer.rs                       write_to 临时文件名唯一（pid + 计数器）
│   └── meta.rs                         Meta 扩展：Source{name,version,license}、params
├── crates/lingxi-lm/                   新 crate：只读语言模型
│   ├── Cargo.toml
│   └── src/{lib,error,record,tables,model}.rs
│       record.rs   Successor(6B)、TAG_BOFF/BSUC/SSUC
│       tables.rs   LmTables：from_rows（排序、去重、量化）、write
│       model.rs    LanguageModel：from_container（校验）、bigram、start_bigram、successors
├── crates/lingxi-dict/src/
│   ├── entry.rs                        ScoredEntry
│   ├── record.rs                       FLAG_INFERRED / FLAG_AMBIGUOUS
│   ├── build.rs                        from_scored；from_entries 变成包装
│   └── dictionary.rs                   flags(id)、entries() 迭代器
├── crates/lingxi-engine/src/base.rs    Base.lm: Option<LanguageModel>
├── crates/lingxi-engine/src/error.rs   Lm、LmWordCount
├── crates/lingxi-cli/                  删 pack；测试改用 Dictionary::save
├── crates/lingxi-pinyin/src/shuangpin/scheme.rs   Scheme::encode
├── tools/lx-build/
│   ├── Cargo.toml
│   ├── src/main.rs                     clap 子命令分发
│   ├── src/error.rs                    Error、Result、read_to_string / write_bytes
│   ├── src/reading.rs                  声调归一、ü→v、音节 id
│   ├── src/vocab.rs                    VocabEntry、五列 TSV 读写、assign_priors
│   ├── src/rime.rs                     dict.yaml 头与正文解析、import_tables、段过滤
│   ├── src/infer.rs                    CharTable（5% 规则）、PhraseTable、infer
│   ├── src/seed.rs                     kTGHZ2013 / kMandarin_8105 / pinyin.txt 解析
│   ├── src/segment.rs                  Lexicon、一元最大概率切词、Token
│   ├── src/counts.rs                   Counts 合并、TSV 读写
│   ├── src/score.rs                    先验拆分、伪计数、多音阈值、裁剪 → ScoredEntry
│   ├── src/lm_build.rs                 二元拆分、剪枝、插值 → LmTables
│   ├── src/hash.rs                     流式 FNV-1a（构建 id）
│   ├── src/report.rs                   report.md 与 NOTICE 渲染
│   ├── src/commands/{mod,import_tsv,import_rime,import_seed,count,keys,pack,report}.rs
│   └── tests/{fixtures/*, cli.rs}      自造固定件 + 二进制集成测试
├── tools/corpus/
│   ├── pyproject.toml  sources.toml  README.md
│   ├── lingxi_corpus/{__init__,sources,download,clean,heldout,cli}.py
│   └── tests/{test_clean,test_heldout,test_sources}.py
├── assets/licenses/{pinyin-data,phrase-pinyin-data,lccc,wikipedia,rime-ice}/{LICENSE,SOURCE.md}
├── docs/data/base-lx-recipe.md         合规包：复现步骤
├── docs/data/reports/                  真实构建的 report.md 副本
└── .github/workflows/ci.yml            加 uv + pytest
```

数据目录（gitignore）：

```
data/raw/{wikipedia,lccc,rime-ice,pinyin-data,phrase-pinyin-data}/
data/corpus/{wiki.all.txt,lccc.all.txt,wiki.txt,lccc.txt,heldout-wiki.txt,heldout-lccc.txt,heldout-wiki.tsv,heldout-lccc.tsv}
data/generated/{vocab-base.tsv,vocab-seed.tsv,import-base.md,import-seed.md,counts/base/{unigram,bigram}.tsv,counts/seed/{unigram,bigram}.tsv,report-base.md,report-seed.md}
data/out/{seed.lx,base.lx,NOTICE-seed.txt,NOTICE-base.txt}
```

`vocab.tsv` 格式（所有导入器的输出、`count`/`keys`/`pack` 的输入）：首行 `# lx-build vocab v1`，之后每行五列 `文本 \t 音节名（空格分隔）\t 权重 \t 读音先验（小数）\t flags（整数）`。同一文本的多个读音各占一行，先验之和为 1。

---

### Task 1: `lingxi-format` 跟进：临时文件名唯一、`Meta` 扩展

**Files:**
- Modify: `crates/lingxi-format/src/writer.rs`
- Modify: `crates/lingxi-format/src/meta.rs`
- Modify: `crates/lingxi-format/src/lib.rs`（`pub use meta::{Meta, Source, META_TAG};`）

**Interfaces:**
- Consumes: 现有 `Writer::write_to`、`Meta::to_toml`、`quote`。
- Produces: `Meta { name, license, attribution, entries: u64, build_id: u64, params: Vec<(String, String)>, sources: Vec<Source> }`；`Source { name, version, license }`；`Meta::to_toml(&self) -> String`；`META_TAG`。`write_to` 行为不变，只是临时文件名变为 `<文件名>.<pid>.<序号>.tmp`。

- [ ] **Step 1: 写失败测试**

在 `crates/lingxi-format/src/writer.rs` 的 `mod tests` 里加：

```rust
    #[test]
    fn tmp_paths_are_unique_per_call() {
        let a = sibling_tmp_path(Path::new("/x/y.lx")).unwrap();
        let b = sibling_tmp_path(Path::new("/x/y.lx")).unwrap();
        assert_ne!(a, b);
        assert_eq!(a.parent(), Some(Path::new("/x")));
        assert!(a.to_str().unwrap().starts_with("/x/y.lx."), "{}", a.display());
        assert!(a.extension().is_some_and(|e| e == "tmp"));
    }
```

若 `write_to_replaces_whole_file_no_leftover_tmp` 断言的是固定名 `w.lx.tmp`，改成「目录里没有任何以 `.tmp` 结尾的文件」：

```rust
        let leftovers: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .filter(|n| n.ends_with(".tmp"))
            .collect();
        assert!(leftovers.is_empty(), "{leftovers:?}");
```

把 `crates/lingxi-format/src/meta.rs` 的 `mod tests` 整个替换为：

```rust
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
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lingxi-format`
Expected: 编译失败（`Source` 不存在、`Meta` 没有 `params` 字段、`sibling_tmp_path` 返回固定名）。

- [ ] **Step 3: 实现**

`writer.rs` 里替换 `sibling_tmp_path`：

```rust
use std::sync::atomic::{AtomicU64, Ordering};

static TMP_SERIAL: AtomicU64 = AtomicU64::new(0);

/// `path` 同目录下的临时文件路径：`<文件名>.<pid>.<序号>.tmp`。
/// pid 区分并发进程，序号区分同进程内对同一目标的并发写；
/// `path` 没有文件名（如以 `..`/`/` 结尾）或文件名不是 UTF-8 时报错。
fn sibling_tmp_path(path: &Path) -> Result<PathBuf, Error> {
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| {
            Error::Io(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "write_to: path has no UTF-8 file name",
            ))
        })?;
    let serial = TMP_SERIAL.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    Ok(path.with_file_name(format!("{name}.{pid}.{serial}.tmp")))
}
```

`meta.rs` 的结构体与 `to_toml` 替换为：

```rust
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
```

`quote` 保持不变。`lib.rs` 加 `pub use meta::{META_TAG, Meta, Source};`。

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lingxi-format && cargo clippy -p lingxi-format --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-format
git commit -m "feat(format): 临时文件名唯一，META 记来源版本与构建参数"
```

---

### Task 2: `lingxi-lm`：记录、表构建与只读模型

**Files:**
- Create: `crates/lingxi-lm/Cargo.toml`
- Create: `crates/lingxi-lm/src/lib.rs`
- Create: `crates/lingxi-lm/src/error.rs`
- Create: `crates/lingxi-lm/src/record.rs`
- Create: `crates/lingxi-lm/src/tables.rs`
- Create: `crates/lingxi-lm/src/model.rs`
- Modify: `Cargo.toml`（workspace deps 加 `lingxi-lm = { path = "crates/lingxi-lm" }`；members 已是 `crates/*`）

**Interfaces:**
- Consumes: `lingxi_format::{Container, Kind, Table, Writer, Tag, le::{U16, U32}, quant::{encode_logp, decode_logp}}`。
- Produces:
  - `record::{Successor { next: U32, logp_q: U16 }, TAG_BOFF, TAG_BSUC, TAG_SSUC}`
  - `tables::LmTables { offsets: Vec<U32>, successors: Vec<Successor>, start: Vec<Successor> }`；`LmTables::from_rows(rows: Vec<Vec<(u32, f32)>>, start: Vec<(u32, f32)>) -> Result<LmTables, Error>`；`LmTables::write(&self, &mut Writer)`；`LmTables::word_count(&self) -> usize`
  - `model::LanguageModel`；`LanguageModel::from_container(Arc<Container>) -> Result<LanguageModel, Error>`；`from_tables(LmTables) -> LanguageModel`；`word_count(&self) -> usize`；`pair_count(&self) -> usize`；`bigram(&self, prev: u32, next: u32) -> Option<f32>`；`start_bigram(&self, next: u32) -> Option<f32>`；`successors(&self, prev: Option<u32>, limit: usize) -> Vec<(u32, f32)>`
  - `Error::{Format, WrongKind(u16), EmptyOffsets, BadOffset { index, value, len }, BadRow { row, msg }}`

- [ ] **Step 1: crate 骨架**

`crates/lingxi-lm/Cargo.toml`：

```toml
[package]
name = "lingxi-lm"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "词级 bigram 语言模型：CSR 只读视图"

[lints]
workspace = true

[dependencies]
lingxi-format.workspace = true
thiserror.workspace = true
zerocopy.workspace = true
```

根 `Cargo.toml` 的 `[workspace.dependencies]` 加一行 `lingxi-lm = { path = "crates/lingxi-lm" }`。

`crates/lingxi-lm/src/lib.rs`：

```rust
//! 词级 bigram 语言模型的只读视图：`BOFF` 偏移、`BSUC` 后继、`SSUC` 句首后继。
//! 只依赖 lingxi-format；词 id 就是词库槽下标，本 crate 不知道词文本。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

pub mod error;
pub mod model;
pub mod record;
pub mod tables;

pub use error::Error;
pub use model::LanguageModel;
pub use record::{Successor, TAG_BOFF, TAG_BSUC, TAG_SSUC};
pub use tables::LmTables;
```

`crates/lingxi-lm/src/error.rs`：

```rust
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
    #[error("expected a Kind::Base container, found kind {0}")]
    WrongKind(u16),
    #[error("BOFF is empty; it must hold word_count + 1 offsets")]
    EmptyOffsets,
    #[error("BOFF[{index}] = {value} is not monotone or exceeds BSUC length {len}")]
    BadOffset { index: usize, value: u32, len: usize },
    #[error("row {row}: {msg}")]
    BadRow { row: usize, msg: String },
}
```

`crates/lingxi-lm/src/record.rs`：

```rust
//! 磁盘记录。Successor 6 字节无填充；`BOFF` 是 U32 数组，长度 = 词数 + 1。
use lingxi_format::Tag;
use lingxi_format::le::{U16, U32};
use zerocopy::{FromBytes, Immutable, IntoBytes, KnownLayout, Unaligned};

pub const TAG_BOFF: Tag = *b"BOFF";
pub const TAG_BSUC: Tag = *b"BSUC";
pub const TAG_SSUC: Tag = *b"SSUC";

#[derive(
    FromBytes,
    IntoBytes,
    Immutable,
    KnownLayout,
    Unaligned,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
)]
#[repr(C)]
pub struct Successor {
    pub next: U32,
    pub logp_q: U16,
}

const _: () = assert!(std::mem::size_of::<Successor>() == 6);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn successor_is_six_bytes_little_endian() {
        let s = Successor {
            next: U32::new(0x0102_0304),
            logp_q: U16::new(0x0506),
        };
        assert_eq!(s.as_bytes(), &[0x04, 0x03, 0x02, 0x01, 0x06, 0x05]);
    }
}
```

- [ ] **Step 2: 写失败测试（tables 与 model）**

`crates/lingxi-lm/src/tables.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_format::quant::decode_logp;

    #[test]
    fn rows_are_sorted_by_next_and_quantised() {
        let tables = LmTables::from_rows(
            vec![vec![(2, -1.0), (0, -0.5)], vec![], vec![(1, -3.0)]],
            vec![(2, -0.25)],
        )
        .unwrap();
        assert_eq!(tables.word_count(), 3);
        let offsets: Vec<u32> = tables.offsets.iter().map(|o| o.get()).collect();
        assert_eq!(offsets, vec![0, 2, 2, 3]);
        let nexts: Vec<u32> = tables.successors.iter().map(|s| s.next.get()).collect();
        assert_eq!(nexts, vec![0, 2, 1]);
        assert!((decode_logp(tables.successors[0].logp_q.get()) + 0.5).abs() < 0.001);
        assert_eq!(tables.start.len(), 1);
        assert_eq!(tables.start[0].next.get(), 2);
    }

    #[test]
    fn duplicate_next_keeps_the_larger_logp() {
        let tables = LmTables::from_rows(vec![vec![(5, -4.0), (5, -1.0)]], vec![]).unwrap();
        assert_eq!(tables.successors.len(), 1);
        assert!((decode_logp(tables.successors[0].logp_q.get()) + 1.0).abs() < 0.001);
    }

    #[test]
    fn rejects_nan_and_next_out_of_range() {
        assert!(matches!(
            LmTables::from_rows(vec![vec![(0, f32::NAN)]], vec![]),
            Err(Error::BadRow { row: 0, .. })
        ));
        assert!(matches!(
            LmTables::from_rows(vec![vec![(7, -1.0)]], vec![]),
            Err(Error::BadRow { row: 0, .. })
        ));
        assert!(matches!(
            LmTables::from_rows(vec![vec![]], vec![(3, -1.0)]),
            Err(Error::BadRow { row: usize::MAX, .. })
        ));
    }
}
```

`crates/lingxi-lm/src/model.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::tables::LmTables;
    use lingxi_format::le::{U16, U32};
    use lingxi_format::{Container, Kind, Writer};

    fn tables() -> LmTables {
        // 词 0..3；0 → {1: -0.5, 2: -2.0}，1 → {}，2 → {0: -1.0}；<s> → {0: -0.3, 2: -1.5}
        LmTables::from_rows(
            vec![vec![(1, -0.5), (2, -2.0)], vec![], vec![(0, -1.0)]],
            vec![(0, -0.3), (2, -1.5)],
        )
        .unwrap()
    }

    fn container(kind: Kind, tables: &LmTables) -> Arc<Container> {
        let mut writer = Writer::new(kind, 1, 0);
        tables.write(&mut writer);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    fn near(actual: Option<f32>, expected: f32) -> bool {
        actual.is_some_and(|v| (v - expected).abs() < 0.001)
    }

    #[test]
    fn mapped_and_owned_agree() {
        let owned = LanguageModel::from_tables(tables());
        let mapped = LanguageModel::from_container(container(Kind::Base, &tables())).unwrap();
        for model in [&owned, &mapped] {
            assert_eq!(model.word_count(), 3);
            assert_eq!(model.pair_count(), 3);
            assert!(near(model.bigram(0, 1), -0.5));
            assert!(near(model.bigram(0, 2), -2.0));
            assert!(near(model.bigram(2, 0), -1.0));
            assert_eq!(model.bigram(1, 0), None);
            assert_eq!(model.bigram(0, 0), None);
            assert_eq!(model.bigram(9, 0), None);
            assert!(near(model.start_bigram(0), -0.3));
            assert_eq!(model.start_bigram(1), None);
        }
    }

    #[test]
    fn successors_are_ranked_and_limited() {
        let model = LanguageModel::from_tables(tables());
        let top = model.successors(Some(0), 5);
        assert_eq!(top.len(), 2);
        assert_eq!(top[0].0, 1);
        assert_eq!(top[1].0, 2);
        assert_eq!(model.successors(Some(0), 1).len(), 1);
        assert!(model.successors(Some(1), 5).is_empty());
        assert!(model.successors(Some(42), 5).is_empty());
        let start = model.successors(None, 5);
        assert_eq!(start.iter().map(|s| s.0).collect::<Vec<_>>(), vec![0, 2]);
    }

    #[test]
    fn rejects_wrong_kind_and_bad_offsets() {
        assert!(matches!(
            LanguageModel::from_container(container(Kind::Learning, &tables())),
            Err(Error::WrongKind(2))
        ));
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer
            .add_table(TAG_BOFF, &[U32::new(0), U32::new(5)])
            .add_table(TAG_BSUC, &tables().successors)
            .add_table(TAG_SSUC, &tables().start);
        let bad = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(bad),
            Err(Error::BadOffset { index: 1, value: 5, len: 3 })
        ));
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer
            .add_table::<U32>(TAG_BOFF, &[])
            .add_table(TAG_BSUC, &tables().successors)
            .add_table(TAG_SSUC, &tables().start);
        let empty = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(empty),
            Err(Error::EmptyOffsets)
        ));
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer.add_table(TAG_BOFF, &[U32::new(0)]);
        let missing = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(missing),
            Err(Error::Format(lingxi_format::Error::MissingSection(TAG_BSUC)))
        ));
    }

    #[test]
    fn unsorted_row_on_disk_does_not_panic() {
        // 磁盘数据不可信：段内乱序只会查不到，不会 panic。
        let mut writer = Writer::new(Kind::Base, 1, 0);
        let row = [
            Successor { next: U32::new(9), logp_q: U16::new(1) },
            Successor { next: U32::new(1), logp_q: U16::new(1) },
        ];
        writer
            .add_table(TAG_BOFF, &[U32::new(0), U32::new(2)])
            .add_table(TAG_BSUC, &row)
            .add_table::<Successor>(TAG_SSUC, &[]);
        let model =
            LanguageModel::from_container(Arc::new(Container::from_vec(writer.finish()).unwrap()))
                .unwrap();
        let _ = model.bigram(0, 1);
        let _ = model.bigram(0, 9);
        assert_eq!(model.successors(Some(0), 10).len(), 2);
    }
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cargo test -p lingxi-lm`
Expected: 编译失败（`LmTables`、`LanguageModel` 未定义）。

- [ ] **Step 4: 实现 tables.rs**

```rust
//! 内存里的语言模型表：从行列表构建（排序、去重、量化）并写进 `.lx`。
use lingxi_format::Writer;
use lingxi_format::le::{U16, U32};
use lingxi_format::quant::encode_logp;

use crate::error::Error;
use crate::record::{Successor, TAG_BOFF, TAG_BSUC, TAG_SSUC};

pub struct LmTables {
    /// 长度 = 词数 + 1；`offsets[v]..offsets[v+1]` 是词 v 的后继段。
    pub offsets: Vec<U32>,
    pub successors: Vec<Successor>,
    /// 句首 `<s>` 的后继段，按 `next` 升序。
    pub start: Vec<Successor>,
}

impl LmTables {
    /// `rows[v]` 是词 v 的 `(next, logp)` 列表，顺序任意；同 `next` 重复取最大 logp。
    /// `start` 是 `<s>` 的后继。`next` 必须小于词数，logp 不能是 NaN。
    pub fn from_rows(rows: Vec<Vec<(u32, f32)>>, start: Vec<(u32, f32)>) -> Result<LmTables, Error> {
        let word_count = rows.len();
        let mut offsets = Vec::with_capacity(word_count + 1);
        let mut successors = Vec::new();
        offsets.push(U32::new(0));
        for (row_index, row) in rows.into_iter().enumerate() {
            successors.extend(encode_row(row, row_index, word_count)?);
            let end = u32::try_from(successors.len()).map_err(|_| Error::BadRow {
                row: row_index,
                msg: "more than u32::MAX successors".into(),
            })?;
            offsets.push(U32::new(end));
        }
        let start = encode_row(start, usize::MAX, word_count)?;
        Ok(LmTables {
            offsets,
            successors,
            start,
        })
    }

    pub fn word_count(&self) -> usize {
        self.offsets.len().saturating_sub(1)
    }

    pub fn write(&self, writer: &mut Writer) {
        writer
            .add_table(TAG_BOFF, &self.offsets)
            .add_table(TAG_BSUC, &self.successors)
            .add_table(TAG_SSUC, &self.start);
    }
}

/// 按 `next` 升序、同 `next` 按 logp 降序排好后去重，只留每个 `next` 的第一条。
fn encode_row(mut row: Vec<(u32, f32)>, row_index: usize, word_count: usize) -> Result<Vec<Successor>, Error> {
    for &(next, logp) in &row {
        if logp.is_nan() {
            return Err(Error::BadRow {
                row: row_index,
                msg: format!("logp for next {next} is NaN"),
            });
        }
        if next as usize >= word_count {
            return Err(Error::BadRow {
                row: row_index,
                msg: format!("next {next} is not below word count {word_count}"),
            });
        }
    }
    row.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.total_cmp(&a.1)));
    row.dedup_by_key(|entry| entry.0);
    Ok(row
        .into_iter()
        .map(|(next, logp)| Successor {
            next: U32::new(next),
            logp_q: U16::new(encode_logp(logp)),
        })
        .collect())
}
```

- [ ] **Step 5: 实现 model.rs**

```rust
//! 只读语言模型：`Owned`（从表构建，测试与工具用）与 `Mapped`（mmap）同一套查询代码。
use std::sync::Arc;

use lingxi_format::le::U32;
use lingxi_format::quant::decode_logp;
use lingxi_format::{Container, Kind, Table};

use crate::error::Error;
use crate::record::{Successor, TAG_BOFF, TAG_BSUC, TAG_SSUC};
use crate::tables::LmTables;

pub struct LanguageModel {
    offsets: Table<U32>,
    successors: Table<Successor>,
    start: Table<Successor>,
}

impl LanguageModel {
    pub fn from_tables(tables: LmTables) -> LanguageModel {
        LanguageModel {
            offsets: Table::owned(tables.offsets),
            successors: Table::owned(tables.successors),
            start: Table::owned(tables.start),
        }
    }

    /// 校验种类、三节存在、`BOFF` 非空且单调不减且末值等于 `BSUC` 长度。
    /// 不扫描 `BSUC` 段内是否有序：那会在打开时触碰整节；乱序只导致查不到，不会 panic。
    pub fn from_container(container: Arc<Container>) -> Result<LanguageModel, Error> {
        let kind = container.header().kind();
        if kind != Kind::Base {
            return Err(Error::WrongKind(kind.as_u16()));
        }
        let model = LanguageModel {
            offsets: Table::mapped(Arc::clone(&container), TAG_BOFF)?,
            successors: Table::mapped(Arc::clone(&container), TAG_BSUC)?,
            start: Table::mapped(container, TAG_SSUC)?,
        };
        model.validate_offsets()?;
        Ok(model)
    }

    fn validate_offsets(&self) -> Result<(), Error> {
        let len = self.successors.len();
        let mut previous = 0u32;
        if self.offsets.is_empty() {
            return Err(Error::EmptyOffsets);
        }
        for (index, offset) in self.offsets.iter().enumerate() {
            let value = offset.get();
            if value < previous || value as usize > len {
                return Err(Error::BadOffset { index, value, len });
            }
            previous = value;
        }
        if previous as usize != len {
            return Err(Error::BadOffset {
                index: self.offsets.len() - 1,
                value: previous,
                len,
            });
        }
        Ok(())
    }

    pub fn word_count(&self) -> usize {
        self.offsets.len().saturating_sub(1)
    }

    pub fn pair_count(&self) -> usize {
        self.successors.len()
    }

    /// 词 `prev` 的后继段；`prev` 越界返回空切片。
    fn row(&self, prev: u32) -> &[Successor] {
        let index = prev as usize;
        let start = self.offsets.get(index).map(|o| o.get() as usize);
        let end = self.offsets.get(index + 1).map(|o| o.get() as usize);
        match (start, end) {
            (Some(start), Some(end)) if start <= end => self.successors.get(start..end).unwrap_or(&[]),
            _ => &[],
        }
    }

    pub fn bigram(&self, prev: u32, next: u32) -> Option<f32> {
        lookup(self.row(prev), next)
    }

    pub fn start_bigram(&self, next: u32) -> Option<f32> {
        lookup(&self.start, next)
    }

    /// 前 `limit` 条后继，按概率降序、同概率按 id 升序；`prev = None` 是句首。
    pub fn successors(&self, prev: Option<u32>, limit: usize) -> Vec<(u32, f32)> {
        let row = match prev {
            Some(prev) => self.row(prev),
            None => &self.start,
        };
        let mut out: Vec<(u32, f32)> = row
            .iter()
            .map(|s| (s.next.get(), decode_logp(s.logp_q.get())))
            .collect();
        out.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        out.truncate(limit);
        out
    }
}

fn lookup(row: &[Successor], next: u32) -> Option<f32> {
    let index = row.binary_search_by_key(&next, |s| s.next.get()).ok()?;
    row.get(index).map(|s| decode_logp(s.logp_q.get()))
}
```

- [ ] **Step 6: 运行测试确认通过**

Run: `cargo test -p lingxi-lm && cargo clippy -p lingxi-lm --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 7: 提交**

```bash
git add Cargo.toml Cargo.lock crates/lingxi-lm
git commit -m "feat(lm): 语言模型记录、表构建与 CSR 只读查询"
```

---

### Task 3: `lingxi-dict`：`ScoredEntry`、`from_scored`、flags 与 `entries()`

**Files:**
- Modify: `crates/lingxi-dict/src/entry.rs`
- Modify: `crates/lingxi-dict/src/record.rs`
- Modify: `crates/lingxi-dict/src/build.rs`
- Modify: `crates/lingxi-dict/src/dictionary.rs`
- Modify: `crates/lingxi-dict/src/lib.rs`

**Interfaces:**
- Consumes: 现有 `Entry`、`Dictionary::from_entries`、`Slot`、`KeyIndex`。
- Produces:
  - `entry::ScoredEntry { syllables: Vec<u16>, text: String, logp: f32, flags: u8 }`
  - `record::{FLAG_INFERRED: u8 = 0b01, FLAG_AMBIGUOUS: u8 = 0b10}`
  - `Dictionary::from_scored(Vec<ScoredEntry>) -> Result<Dictionary, Error>`（键按音节 id 序列字典序；同键内按 logp 降序、再按文本；同键同文本只留 logp 最大的一条）；`from_entries` 改为把权重换算成 logp 后调用 `from_scored`，行为不变。
  - `Dictionary::flags(&self, id: WordId) -> Option<u8>`
  - `Dictionary::entries(&self) -> impl Iterator<Item = DictEntry<'_>>`，`DictEntry<'a> { id: WordId, key: &'a [U16], text: &'a str, logp: f32, flags: u8 }`，按 id 升序。

- [ ] **Step 1: 写失败测试**

`build.rs` 的 `mod tests` 加：

```rust
    #[test]
    fn from_scored_orders_by_logp_and_keeps_flags() {
        let dict = Dictionary::from_scored(vec![
            ScoredEntry { syllables: vec![119], text: "号".into(), logp: -3.0, flags: 0 },
            ScoredEntry { syllables: vec![119], text: "好".into(), logp: -1.0, flags: FLAG_INFERRED },
            ScoredEntry { syllables: vec![119], text: "好".into(), logp: -5.0, flags: 0 },
            ScoredEntry { syllables: vec![63], text: "的".into(), logp: -0.5, flags: FLAG_AMBIGUOUS },
        ])
        .unwrap();
        assert_eq!(dict.len(), 3);
        assert_eq!(dict.text(0), Some("的"));
        assert_eq!(dict.text(1), Some("好"));
        assert_eq!(dict.text(2), Some("号"));
        assert_eq!(dict.flags(0), Some(FLAG_AMBIGUOUS));
        assert_eq!(dict.flags(1), Some(FLAG_INFERRED));
        assert_eq!(dict.flags(9), None);
        assert!((dict.logp(1).unwrap() + 1.0).abs() < 0.001);
    }

    #[test]
    fn from_scored_rejects_nan() {
        assert!(matches!(
            Dictionary::from_scored(vec![ScoredEntry {
                syllables: vec![1],
                text: "x".into(),
                logp: f32::NAN,
                flags: 0
            }]),
            Err(Error::InvalidEntry(_))
        ));
    }
```

`dictionary.rs` 加 `mod tests`：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;

    #[test]
    fn entries_walk_every_slot_in_id_order() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
        ])
        .unwrap();
        let walked: Vec<(u32, Vec<u16>, &str)> = dict
            .entries()
            .map(|e| (e.id, e.key.iter().map(|s| s.get()).collect(), e.text))
            .collect();
        assert_eq!(
            walked,
            vec![
                (0, vec![119], "好"),
                (1, vec![119], "号"),
                (2, vec![119, 63], "好的"),
            ]
        );
        assert!(dict.entries().all(|e| e.flags == 0 && e.logp < 0.0));
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lingxi-dict`
Expected: 编译失败。

- [ ] **Step 3: 实现**

`entry.rs` 加：

```rust
/// 已经算好对数概率的条目：`lx-build pack` 的输出、`from_scored` 的输入。
#[derive(Clone, Debug, PartialEq)]
pub struct ScoredEntry {
    pub syllables: Vec<u16>,
    pub text: String,
    pub logp: f32,
    pub flags: u8,
}
```

`record.rs` 在 `MAX_TEXT_BYTES` 后加：

```rust
/// `Slot.flags` bit0：读音由字表推得（如无注音的条目）。
pub const FLAG_INFERRED: u8 = 0b01;
/// `Slot.flags` bit1：推音时含多音字且未被短语表覆盖。
pub const FLAG_AMBIGUOUS: u8 = 0b10;
```

`build.rs` 改写 `from_entries` 与 `push_group`（`Tables` 其余不变）：

```rust
use crate::entry::{Entry, ScoredEntry};

impl Dictionary {
    /// 键按音节 id 序列字典序，同键内按权重降序；同键同文本只保留权重最高的一条。
    /// 一元对数概率 = ln(weight / 全部权重之和)，权重 0 按 1 计。
    pub fn from_entries(entries: Vec<Entry>) -> Result<Dictionary, Error> {
        if entries.is_empty() {
            return Err(Error::Empty);
        }
        let total: f64 = entries.iter().map(|e| f64::from(e.weight.max(1))).sum();
        let scored = entries
            .into_iter()
            .map(|e| ScoredEntry {
                logp: (f64::from(e.weight.max(1)) / total).ln() as f32,
                syllables: e.syllables,
                text: e.text,
                flags: 0,
            })
            .collect();
        Dictionary::from_scored(scored)
    }

    /// 键按音节 id 序列字典序，同键内按 logp 降序再按文本；同键同文本只留 logp 最大的一条。
    pub fn from_scored(mut entries: Vec<ScoredEntry>) -> Result<Dictionary, Error> {
        if entries.is_empty() {
            return Err(Error::Empty);
        }
        validate(&entries)?;
        entries.sort_by(|a, b| {
            a.syllables
                .cmp(&b.syllables)
                .then(b.logp.total_cmp(&a.logp))
                .then(a.text.cmp(&b.text))
        });
        let mut tables = Tables::default();
        let mut start = 0;
        while start < entries.len() {
            let end = group_end(&entries, start);
            tables.push_group(&entries[start..end])?;
            start = end;
        }
        Ok(tables.finish())
    }
}

fn validate(entries: &[ScoredEntry]) -> Result<(), Error> {
    for entry in entries {
        let bad = entry.syllables.is_empty()
            || entry.syllables.len() > MAX_SYLLABLES
            || entry.text.is_empty()
            || entry.text.len() > MAX_TEXT_BYTES
            || entry.logp.is_nan();
        if bad {
            return Err(Error::InvalidEntry(entry.text.clone()));
        }
    }
    Ok(())
}

fn group_end(entries: &[ScoredEntry], start: usize) -> usize {
    let key = &entries[start].syllables;
    start
        + entries[start..]
            .iter()
            .take_while(|e| &e.syllables == key)
            .count()
}
```

`push_group` 改为：

```rust
    fn push_group(&mut self, group: &[ScoredEntry]) -> Result<(), Error> {
        let key_off = checked_u32(self.keys.len(), "key_off")?;
        self.keys
            .extend(group[0].syllables.iter().map(|&s| U16::new(s)));
        let first_slot_idx = self.slots.len();
        let first_slot = checked_u32(first_slot_idx, "first_slot")?;
        let mut seen: HashSet<&str> = HashSet::new();
        for entry in group.iter().filter(|e| seen.insert(e.text.as_str())) {
            let text_off = checked_u32(self.text.len(), "text_off")?;
            self.slots.push(Slot {
                text_off,
                text_len: entry.text.len() as u8,
                flags: entry.flags,
                logp_q: U16::new(encode_logp(entry.logp)),
            });
            self.text.push_str(&entry.text);
        }
        let slot_count = checked_u16(self.slots.len() - first_slot_idx, "slot_count")?;
        self.index.push(KeyIndex {
            key_off,
            key_len: group[0].syllables.len() as u8,
            first_slot,
            slot_count,
        });
        Ok(())
    }
```

`InvalidEntry` 的错误文案补上「或 logp 为 NaN」。

`dictionary.rs` 加：

```rust
use crate::record::KeyIndex;

/// `entries()` 走出的一条：键是磁盘上的小端 U16 切片。
#[derive(Clone, Copy, Debug)]
pub struct DictEntry<'a> {
    pub id: WordId,
    pub key: &'a [U16],
    pub text: &'a str,
    pub logp: f32,
    pub flags: u8,
}

impl Dictionary {
    pub fn flags(&self, id: WordId) -> Option<u8> {
        self.slots.get(id as usize).map(|slot| slot.flags)
    }

    /// 按 id 升序走过所有词槽，每条带上它的键。记录字段来自磁盘，越界的条目跳过。
    pub fn entries(&self) -> impl Iterator<Item = DictEntry<'_>> {
        self.index.iter().flat_map(move |entry| {
            let key = self.key_slice(entry).unwrap_or(&[]);
            let first = entry.first_slot.get();
            let count = u32::from(entry.slot_count.get());
            (first..first.saturating_add(count)).filter_map(move |id| {
                Some(DictEntry {
                    id,
                    key,
                    text: self.text(id)?,
                    logp: self.logp(id)?,
                    flags: self.flags(id)?,
                })
            })
        })
    }

    fn key_slice(&self, entry: &KeyIndex) -> Option<&[U16]> {
        let start = entry.key_off.get() as usize;
        let end = start.checked_add(usize::from(entry.key_len))?;
        self.keys.get(start..end)
    }
}
```

`lib.rs` 的导出加 `pub use dictionary::DictEntry; pub use entry::ScoredEntry; pub use record::{FLAG_AMBIGUOUS, FLAG_INFERRED};`。

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lingxi-dict && cargo clippy -p lingxi-dict --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿；`lookup_prop` 属性测试不受影响。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-dict
git commit -m "feat(dict): from_scored 直收对数概率与 flags，entries 迭代器"
```

---
### Task 4: `Base.lm`、引擎错误，`lingxi-cli` 删 `pack`

**Files:**
- Modify: `crates/lingxi-engine/Cargo.toml`（deps 加 `lingxi-lm.workspace = true`、`lingxi-format.workspace = true`）
- Modify: `crates/lingxi-engine/src/base.rs`
- Modify: `crates/lingxi-engine/src/error.rs`
- Modify: `crates/lingxi-cli/src/main.rs`、`crates/lingxi-cli/src/commands/mod.rs`
- Delete: `crates/lingxi-cli/src/commands/pack.rs`
- Modify: `crates/lingxi-cli/Cargo.toml`（`lingxi-dict` 从 `[dependencies]` 移到 `[dev-dependencies]`）
- Modify: `crates/lingxi-cli/tests/cli.rs`

**Interfaces:**
- Consumes: Task 2 的 `LanguageModel::{from_container, word_count}`、`TAG_BOFF`；`lingxi_format::Container`；`Dictionary::from_container`。
- Produces: `Base { pub dict: Dictionary, pub lm: Option<LanguageModel> }`；`Base::open` 打开 `.lx` 时若有 `BOFF` 节就装上语言模型并校验词数一致；`Error::Lm(lingxi_lm::Error)`、`Error::LmWordCount { lm: usize, dict: usize }`。`lingxi` 只剩 `query`。

- [ ] **Step 1: 写失败测试**

`base.rs` 的 `mod tests` 加：

```rust
    use lingxi_format::{Kind, Writer};
    use lingxi_lm::LmTables;
    use lingxi_pinyin::TABLE_HASH;

    fn lx_with_lm(dir: &Path, rows: usize) -> std::path::PathBuf {
        let dict = Base::from_tsv(SAMPLE).unwrap().dict;
        let tables = LmTables::from_rows(vec![Vec::new(); rows], Vec::new()).unwrap();
        let mut writer = Writer::new(Kind::Base, 7, TABLE_HASH);
        dict.write(&mut writer);
        tables.write(&mut writer);
        let path = dir.join("with-lm.lx");
        writer.write_to(&path).unwrap();
        path
    }

    #[test]
    fn lx_without_lm_sections_has_no_model() {
        let dir = tempfile::tempdir().unwrap();
        let lx = dir.path().join("d.lx");
        Base::from_tsv(SAMPLE).unwrap().dict.save(&lx, 1).unwrap();
        let base = Base::open(&lx).unwrap();
        assert!(base.lm.is_none());
        assert!(Base::from_tsv(SAMPLE).unwrap().lm.is_none());
    }

    #[test]
    fn lx_with_lm_sections_loads_model() {
        let dir = tempfile::tempdir().unwrap();
        let base = Base::open(&lx_with_lm(dir.path(), 44)).unwrap();
        assert_eq!(base.lm.as_ref().map(|lm| lm.word_count()), Some(44));
    }

    #[test]
    fn lm_word_count_must_match_dictionary() {
        let dir = tempfile::tempdir().unwrap();
        assert!(matches!(
            Base::open(&lx_with_lm(dir.path(), 3)),
            Err(Error::LmWordCount { lm: 3, dict: 44 })
        ));
    }
```

`crates/lingxi-cli/tests/cli.rs`：把 `pack_then_query_lx` 改为

```rust
#[test]
fn query_reads_packed_lx() {
    let dir = tempfile::tempdir().unwrap();
    let lx = dir.path().join("sample.lx");
    let src = std::fs::read_to_string(sample()).unwrap();
    lingxi_dict::Dictionary::parse_tsv(&src)
        .unwrap()
        .save(&lx, 1)
        .unwrap();
    let output = lingxi(&["query", "nihao", "--dict", lx.to_str().unwrap()]);
    assert!(output.status.success());
    assert!(stdout(&output).contains("1. 你好  [5 keys]\n"));
}
```

`help_succeeds_and_lists_subcommands` 里 `assert!(text.contains("pack"))` 改为 `assert!(!text.contains("pack"), "{text}")`。

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lingxi-engine -p lingxi-cli`
Expected: 编译失败（`Base` 无 `lm`、`Error::LmWordCount` 不存在）；CLI help 测试失败。

- [ ] **Step 3: 实现**

`crates/lingxi-engine/src/error.rs`：

```rust
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error(transparent)]
    Lm(#[from] lingxi_lm::Error),
    #[error("language model has {lm} words but dictionary has {dict}")]
    LmWordCount { lm: usize, dict: usize },
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
}
```

`crates/lingxi-engine/src/base.rs`：

```rust
//! 基础数据：词库，加可选的语言模型。引擎一次只持有一份，宿主换数据时重建引擎。
//! 本计划只装载语言模型，不使用它；整句转换在计划 3。
use std::path::Path;
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::Container;
use lingxi_lm::{LanguageModel, TAG_BOFF};

use crate::error::Error;

pub struct Base {
    pub dict: Dictionary,
    pub lm: Option<LanguageModel>,
}

impl Base {
    pub fn from_tsv(src: &str) -> Result<Base, Error> {
        Ok(Base::from_dictionary(Dictionary::parse_tsv(src)?))
    }

    pub fn from_dictionary(dict: Dictionary) -> Base {
        Base { dict, lm: None }
    }

    /// `.tsv` 解析进内存；其他扩展名按 `.lx` mmap 打开，有 `BOFF` 节就装上语言模型。
    pub fn open(path: &Path) -> Result<Base, Error> {
        let is_tsv = path.extension().and_then(|ext| ext.to_str()) == Some("tsv");
        if is_tsv {
            let src = std::fs::read_to_string(path)?;
            return Base::from_tsv(&src);
        }
        let container = Arc::new(Container::open(path).map_err(lingxi_dict::Error::from)?);
        let dict = Dictionary::from_container(Arc::clone(&container))?;
        let lm = if container.section(TAG_BOFF).is_some() {
            let lm = LanguageModel::from_container(container)?;
            if lm.word_count() != dict.len() {
                return Err(Error::LmWordCount {
                    lm: lm.word_count(),
                    dict: dict.len(),
                });
            }
            Some(lm)
        } else {
            None
        };
        Ok(Base { dict, lm })
    }
}
```

`missing_files_are_errors` 里 `.lx` 分支仍期望 `Error::Dict(_)`（`Container::open` 的 io 错误经 `lingxi_dict::Error::from` 包装），保持不变。

`lingxi-cli`：删除 `commands/pack.rs`；`commands/mod.rs` 只留 `pub mod query;`；`main.rs` 删 `Pack` 变体与分支，顶部注释改为「查询。评测与基准在计划 3，打包见 tools/lx-build」；`Cargo.toml` 把 `lingxi-dict.workspace = true` 移到 `[dev-dependencies]`。

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿；`lingxi query hcde --scheme xiaohe` 仍输出「好的」。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-engine crates/lingxi-cli
git commit -m "feat(engine): Base 装载语言模型并校验词数；cli 移除 pack"
```

---

### Task 5: `lingxi-pinyin`：`Scheme::encode`（音节 → 双拼两键）

**Files:**
- Modify: `crates/lingxi-pinyin/src/shuangpin/scheme.rs`

**Interfaces:**
- Consumes: `Scheme` 的三张表、`syllable(id)`、`syllable_id`、`decode_pair`。
- Produces: `Scheme::encode(&self, id: u16) -> Option<[u8; 2]>`。`lx-build keys` 用它生成小鹤按键。已知取舍：`lo` 编成 `lo`，解码回来是 `luo`（表注释已记录）。

- [ ] **Step 1: 写失败测试**

`scheme.rs` 的 `mod tests`（没有就新建）加：

```rust
    use crate::shuangpin::xiaohe::XIAOHE;
    use crate::syllable::{SYLLABLE_COUNT, syllable_id};

    #[test]
    fn encode_round_trips_every_syllable_except_lo() {
        let lo = syllable_id("lo").unwrap();
        for id in 0..SYLLABLE_COUNT as u16 {
            let keys = XIAOHE.encode(id).unwrap_or_else(|| panic!("no keys for id {id}"));
            let decoded = XIAOHE.decode_pair(keys[0], keys[1]);
            if id == lo {
                assert_eq!(keys, *b"lo");
                assert_eq!(decoded, syllable_id("luo"));
            } else {
                assert_eq!(decoded, Some(id), "id {id} keys {keys:?}");
            }
        }
    }

    #[test]
    fn encode_examples() {
        let cases = [
            ("hao", *b"hc"),
            ("zhong", *b"vs"),
            ("chi", *b"ii"),
            ("lve", *b"lt"),
            ("lv", *b"lv"),
            ("ang", *b"ah"),
            ("a", *b"aa"),
            ("er", *b"er"),
            ("xiong", *b"xs"),
            ("kuai", *b"kk"),
        ];
        for (name, keys) in cases {
            assert_eq!(XIAOHE.encode(syllable_id(name).unwrap()), Some(keys), "{name}");
        }
        assert_eq!(XIAOHE.encode(9999), None);
    }
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lingxi-pinyin encode`
Expected: 编译失败（无 `encode`）。

- [ ] **Step 3: 实现**

在 `impl Scheme` 里加：

```rust
    /// 音节 id → 两键。零声母查 `zero_initial` 反表；否则声母键（`zh/ch/sh` 查
    /// `initial_keys`，单字母声母是它自己）加韵母键（`final_keys` 里含该韵母的键）。
    pub fn encode(&self, id: u16) -> Option<[u8; 2]> {
        let name = syllable(id)?;
        if let Some((keys, _)) = self.zero_initial.iter().find(|(_, text)| *text == name) {
            return Some(*keys);
        }
        let (initial, final_) = split_initial(name)?;
        let first = self
            .initial_keys
            .iter()
            .find(|(_, text)| *text == initial)
            .map(|(key, _)| *key)
            .or_else(|| (initial.len() == 1).then(|| initial.as_bytes()[0]))?;
        let second = self
            .final_keys
            .iter()
            .find(|(_, finals)| finals.contains(&final_))
            .map(|(key, _)| *key)?;
        Some([first, second])
    }
```

文件底部加：

```rust
/// 把音节拆成声母与韵母：`zh/ch/sh` 两字母，其余单辅音；元音开头的音节不在这里处理。
fn split_initial(name: &str) -> Option<(&str, &str)> {
    for two in ["zh", "ch", "sh"] {
        if let Some(rest) = name.strip_prefix(two) {
            return Some((two, rest));
        }
    }
    let first = name.get(..1)?;
    if !is_initial(first) {
        return None;
    }
    Some((first, name.get(1..)?))
}
```

`use crate::syllable::{is_initial, prefix_range, syllable, syllable_id};`。

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lingxi-pinyin && cargo clippy -p lingxi-pinyin --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 5: 提交**

```bash
git add crates/lingxi-pinyin
git commit -m "feat(pinyin): Scheme::encode 音节到双拼两键"
```

---

### Task 6: `tools/lx-build` 骨架：错误、读音归一、`vocab.tsv`、`import-tsv`

**Files:**
- Create: `tools/lx-build/Cargo.toml`
- Create: `tools/lx-build/src/main.rs`
- Create: `tools/lx-build/src/error.rs`
- Create: `tools/lx-build/src/reading.rs`
- Create: `tools/lx-build/src/vocab.rs`
- Create: `tools/lx-build/src/commands/mod.rs`
- Create: `tools/lx-build/src/commands/import_tsv.rs`
- Create: `tools/lx-build/tests/cli.rs`
- Modify: `Cargo.toml`（members 加 `"tools/lx-build"`；workspace deps 加 `rayon = "1.12"`、`foldhash = "0.2"`）

**Interfaces:**
- Consumes: `lingxi_pinyin::{syllable_id, syllable}`、`lingxi_dict::{FLAG_INFERRED, FLAG_AMBIGUOUS, MAX_SYLLABLES, MAX_TEXT_BYTES}`。
- Produces:
  - `error::{Error, Result, read_to_string(&Path) -> Result<String>, write_bytes(&Path, &[u8]) -> Result<()>}`
  - `reading::{normalize_syllable(&str) -> Option<String>, syllable_ids(&str) -> std::result::Result<Vec<u16>, String>}`
  - `vocab::{VocabEntry { text: String, syllables: Vec<u16>, weight: u32, prior: f32, flags: u8 }, write_vocab(&Path, &[VocabEntry]) -> Result<()>, read_vocab(&Path) -> Result<Vec<VocabEntry>>, syllable_names(&[u16]) -> String, assign_priors(&mut [VocabEntry]), Dropped { unmappable, too_long }, check_entry(&str, &[u16]) -> Option<DropReason>}`
  - 二进制 `lx-build import-tsv --input <tsv> --out <vocab.tsv>`

- [ ] **Step 1: 骨架与依赖**

根 `Cargo.toml`：

```toml
[workspace]
resolver = "3"
members = ["crates/*", "tools/lx-build"]
```

`[workspace.dependencies]` 加：

```toml
rayon = "1.12"
foldhash = "0.2"
```

`tools/lx-build/Cargo.toml`：

```toml
[package]
name = "lx-build"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true
description = "数据生产：Rime / 读音表导入、语料统计、打包 .lx"

[[bin]]
name = "lx-build"
path = "src/main.rs"

[lints]
workspace = true

[dependencies]
clap.workspace = true
thiserror.workspace = true
rayon.workspace = true
foldhash.workspace = true
lingxi-format.workspace = true
lingxi-pinyin.workspace = true
lingxi-dict.workspace = true
lingxi-lm.workspace = true

[dev-dependencies]
tempfile.workspace = true
```

`tools/lx-build/src/error.rs`：

```rust
//! 工具层错误：带路径的 io、带行号的解析、各引擎 crate 的错误透传。
use std::path::{Path, PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{file}:{line}: {msg}")]
    Parse {
        file: PathBuf,
        line: usize,
        msg: String,
    },
    #[error("{0}")]
    Invalid(String),
    #[error(transparent)]
    Dict(#[from] lingxi_dict::Error),
    #[error(transparent)]
    Format(#[from] lingxi_format::Error),
    #[error(transparent)]
    Lm(#[from] lingxi_lm::Error),
}

pub type Result<T> = std::result::Result<T, Error>;

pub fn io_error(path: &Path, source: std::io::Error) -> Error {
    Error::Io {
        path: path.to_path_buf(),
        source,
    }
}

pub fn parse_error(file: &Path, line: usize, msg: impl Into<String>) -> Error {
    Error::Parse {
        file: file.to_path_buf(),
        line,
        msg: msg.into(),
    }
}

pub fn read_to_string(path: &Path) -> Result<String> {
    std::fs::read_to_string(path).map_err(|e| io_error(path, e))
}

pub fn write_bytes(path: &Path, bytes: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| io_error(parent, e))?;
    }
    std::fs::write(path, bytes).map_err(|e| io_error(path, e))
}
```

`tools/lx-build/src/commands/mod.rs`：

```rust
pub mod import_tsv;
```

`tools/lx-build/src/main.rs`：

```rust
//! lx-build：数据生产命令行。子命令随任务逐个加入。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod commands;
mod error;
mod reading;
mod vocab;

use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(name = "lx-build", about = "灵犀数据生产：导入、统计、打包", version)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// 计划 1 的三列 TSV（文本、注音、权重）→ vocab.tsv
    ImportTsv {
        #[arg(long)]
        input: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::ImportTsv { input, out } => commands::import_tsv::run(&input, &out),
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

- [ ] **Step 2: 写失败测试（reading、vocab、import-tsv）**

`tools/lx-build/src/reading.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_tones_and_maps_umlaut() {
        assert_eq!(normalize_syllable("zhōng").as_deref(), Some("zhong"));
        assert_eq!(normalize_syllable("lǜ").as_deref(), Some("lv"));
        assert_eq!(normalize_syllable("nüè").as_deref(), Some("nve"));
        assert_eq!(normalize_syllable("Ér").as_deref(), Some("er"));
        assert_eq!(normalize_syllable("hao").as_deref(), Some("hao"));
        assert_eq!(normalize_syllable("ê").as_deref(), Some("e"));
        assert_eq!(normalize_syllable("m̀"), None); // 组合附加符号
        assert_eq!(normalize_syllable("hao1"), None);
        assert_eq!(normalize_syllable(""), None);
    }

    #[test]
    fn syllable_ids_accept_toned_and_plain() {
        assert_eq!(syllable_ids("hǎo de").unwrap(), vec![119, 63]);
        assert_eq!(syllable_ids("hao  de ").unwrap(), vec![119, 63]);
        assert_eq!(syllable_ids("hao xx"), Err("xx".to_string()));
        assert_eq!(syllable_ids("ń"), Err("n".to_string()));
        assert!(syllable_ids("").unwrap().is_empty());
    }
}
```

`tools/lx-build/src/vocab.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn entry(text: &str, pinyin: &str, weight: u32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior: 0.0,
            flags: 0,
        }
    }

    #[test]
    fn priors_are_weight_shares_per_text() {
        let mut entries = vec![
            entry("的", "de", 9900),
            entry("的", "di", 100),
            entry("好", "hao", 5),
            VocabEntry {
                prior: 0.25,
                flags: FLAG_INFERRED,
                ..entry("推", "tui", 100)
            },
        ];
        assign_priors(&mut entries);
        assert!((entries[0].prior - 0.99).abs() < 1e-6);
        assert!((entries[1].prior - 0.01).abs() < 1e-6);
        assert!((entries[2].prior - 1.0).abs() < 1e-6);
        assert!((entries[3].prior - 0.25).abs() < 1e-6); // 推音条目保留自己的先验
    }

    #[test]
    fn zero_weights_share_evenly() {
        let mut entries = vec![entry("长", "chang", 0), entry("长", "zhang", 0)];
        assign_priors(&mut entries);
        assert!((entries[0].prior - 0.5).abs() < 1e-6);
    }

    #[test]
    fn tsv_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("v.tsv");
        let mut entries = vec![entry("好的", "hao de", 9000), entry("的", "di", 100)];
        entries[1].flags = FLAG_AMBIGUOUS;
        assign_priors(&mut entries);
        write_vocab(&path, &entries).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("# lx-build vocab v1\n"), "{text}");
        assert!(text.contains("好的\thao de\t9000\t1.000000\t0\n"), "{text}");
        assert!(text.contains("的\tdi\t100\t1.000000\t2\n"), "{text}");
        assert_eq!(read_vocab(&path).unwrap(), entries);
    }

    #[test]
    fn read_rejects_bad_rows() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bad.tsv");
        std::fs::write(&path, "# lx-build vocab v1\n好\thao\tx\t1\t0\n").unwrap();
        assert!(matches!(read_vocab(&path), Err(Error::Parse { line: 2, .. })));
        std::fs::write(&path, "好\thao\t1\t1\t0\n").unwrap();
        assert!(matches!(read_vocab(&path), Err(Error::Parse { line: 1, .. })));
    }

    #[test]
    fn check_entry_flags_long_and_empty() {
        assert_eq!(check_entry("好", &[119]), None);
        assert_eq!(check_entry("", &[119]), Some(DropReason::Empty));
        assert_eq!(check_entry("好", &[]), Some(DropReason::Empty));
        assert_eq!(check_entry("好", &[1; 9]), Some(DropReason::TooLong));
        assert_eq!(check_entry(&"好".repeat(90), &[1; 8]), Some(DropReason::TooLong));
    }
}
```

`tools/lx-build/tests/cli.rs`：

```rust
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::PathBuf;
use std::process::{Command, Output};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn lx_build(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

#[test]
fn import_tsv_writes_vocab_with_priors() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let sample = root().join("assets/sample/sample.tsv");
    let output = lx_build(&[
        "import-tsv",
        "--input",
        sample.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    assert!(stdout(&output).contains("44 entries"), "{}", stdout(&output));
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("好的\thao de\t9000\t1.000000\t0\n"), "{text}");
}

#[test]
fn import_tsv_rejects_bad_input() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("bad.tsv");
    std::fs::write(&input, "你\tzzz\n").unwrap();
    let output = lx_build(&[
        "import-tsv",
        "--input",
        input.to_str().unwrap(),
        "--out",
        dir.path().join("v.tsv").to_str().unwrap(),
    ]);
    assert!(!output.status.success());
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 4: 实现 reading.rs**

```rust
//! 读音归一：去声调、`ü → v`、小写，再查音节表。任何映射不到的字符让整个音节失败。
use lingxi_pinyin::syllable_id;

/// 一个带声调的字母 → 无声调小写字母；ASCII 字母原样；其余 None。
fn plain_letter(ch: char) -> Option<char> {
    Some(match ch {
        'a'..='z' => ch,
        'A'..='Z' => ch.to_ascii_lowercase(),
        'ā' | 'á' | 'ǎ' | 'à' | 'Ā' | 'Á' | 'Ǎ' | 'À' => 'a',
        'ē' | 'é' | 'ě' | 'è' | 'ê' | 'ế' | 'ề' | 'Ē' | 'É' | 'Ě' | 'È' | 'Ê' => 'e',
        'ī' | 'í' | 'ǐ' | 'ì' | 'Ī' | 'Í' | 'Ǐ' | 'Ì' => 'i',
        'ō' | 'ó' | 'ǒ' | 'ò' | 'Ō' | 'Ó' | 'Ǒ' | 'Ò' => 'o',
        'ū' | 'ú' | 'ǔ' | 'ù' | 'Ū' | 'Ú' | 'Ǔ' | 'Ù' => 'u',
        'ü' | 'ǖ' | 'ǘ' | 'ǚ' | 'ǜ' | 'Ü' | 'Ǖ' | 'Ǘ' | 'Ǚ' | 'Ǜ' => 'v',
        'ń' | 'ň' | 'ǹ' => 'n',
        'ḿ' => 'm',
        _ => return None,
    })
}

/// 整个音节归一；空串或含无法映射的字符（数字、组合附加符号、标点）返回 None。
pub fn normalize_syllable(raw: &str) -> Option<String> {
    if raw.is_empty() {
        return None;
    }
    raw.chars().map(plain_letter).collect()
}

/// 空白分隔的注音 → 音节 id；第一个不认识的音节作为错误值返回（已归一）。
pub fn syllable_ids(pinyin: &str) -> std::result::Result<Vec<u16>, String> {
    pinyin
        .split_whitespace()
        .map(|raw| {
            let plain = normalize_syllable(raw).ok_or_else(|| raw.to_string())?;
            syllable_id(&plain).ok_or(plain)
        })
        .collect()
}
```

- [ ] **Step 5: 实现 vocab.rs**

```rust
//! 五列 `vocab.tsv`：文本、音节名、权重、读音先验、flags。所有导入器写它，count/keys/pack 读它。
use std::path::Path;

use foldhash::HashMap;
use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED, MAX_SYLLABLES, MAX_TEXT_BYTES};
use lingxi_pinyin::syllable;

use crate::error::{Error, Result, parse_error, read_to_string, write_bytes};
use crate::reading::syllable_ids;

pub const HEADER: &str = "# lx-build vocab v1";

#[derive(Clone, Debug, PartialEq)]
pub struct VocabEntry {
    pub text: String,
    pub syllables: Vec<u16>,
    pub weight: u32,
    /// 同一文本各读音的先验，之和为 1。
    pub prior: f32,
    pub flags: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DropReason {
    Empty,
    TooLong,
}

/// 各导入器共用的丢弃计数。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Dropped {
    pub unmappable: usize,
    pub too_long: usize,
}

/// 词库能收的条目：文本非空且 ≤ 255 字节，音节 1..=8 个。
pub fn check_entry(text: &str, syllables: &[u16]) -> Option<DropReason> {
    if text.is_empty() || syllables.is_empty() {
        return Some(DropReason::Empty);
    }
    if text.len() > MAX_TEXT_BYTES || syllables.len() > MAX_SYLLABLES {
        return Some(DropReason::TooLong);
    }
    None
}

pub fn syllable_names(ids: &[u16]) -> String {
    ids.iter()
        .map(|&id| syllable(id).unwrap_or("?"))
        .collect::<Vec<_>>()
        .join(" ")
}

/// 没打 `FLAG_INFERRED` 的条目按同文本的权重占比算先验（权重全 0 时均分）；
/// 推音条目的先验由推音过程给定，这里不动。
pub fn assign_priors(entries: &mut [VocabEntry]) {
    let mut totals: HashMap<&str, (u64, u32)> = HashMap::default();
    for entry in entries.iter().filter(|e| e.flags & FLAG_INFERRED == 0) {
        let slot = totals.entry(entry.text.as_str()).or_insert((0, 0));
        slot.0 += u64::from(entry.weight);
        slot.1 += 1;
    }
    let priors: Vec<f32> = entries
        .iter()
        .map(|entry| match totals.get(entry.text.as_str()) {
            _ if entry.flags & FLAG_INFERRED != 0 => entry.prior,
            Some(&(total, _)) if total > 0 => entry.weight as f32 / total as f32,
            Some(&(_, count)) => 1.0 / count as f32,
            None => entry.prior,
        })
        .collect();
    for (entry, prior) in entries.iter_mut().zip(priors) {
        entry.prior = prior;
    }
}

pub fn write_vocab(path: &Path, entries: &[VocabEntry]) -> Result<()> {
    let mut out = String::with_capacity(entries.len() * 24 + HEADER.len() + 1);
    out.push_str(HEADER);
    out.push('\n');
    for entry in entries {
        out.push_str(&format!(
            "{}\t{}\t{}\t{:.6}\t{}\n",
            entry.text,
            syllable_names(&entry.syllables),
            entry.weight,
            entry.prior,
            entry.flags
        ));
    }
    write_bytes(path, out.as_bytes())
}

pub fn read_vocab(path: &Path) -> Result<Vec<VocabEntry>> {
    let src = read_to_string(path)?;
    let mut lines = src.lines().enumerate();
    match lines.next() {
        Some((_, first)) if first == HEADER => {}
        _ => return Err(parse_error(path, 1, format!("expected header `{HEADER}`"))),
    }
    let mut entries = Vec::new();
    for (index, line) in lines {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        entries.push(parse_row(line).map_err(|msg| parse_error(path, index + 1, msg))?);
    }
    Ok(entries)
}

fn parse_row(line: &str) -> std::result::Result<VocabEntry, String> {
    let mut cols = line.split('\t');
    let text = cols.next().ok_or("missing text")?.to_string();
    let syllables = syllable_ids(cols.next().ok_or("missing syllables")?)
        .map_err(|s| format!("unknown syllable `{s}`"))?;
    let weight = cols
        .next()
        .ok_or("missing weight")?
        .parse()
        .map_err(|_| "bad weight".to_string())?;
    let prior = cols
        .next()
        .ok_or("missing prior")?
        .parse()
        .map_err(|_| "bad prior".to_string())?;
    let flags: u8 = cols
        .next()
        .ok_or("missing flags")?
        .parse()
        .map_err(|_| "bad flags".to_string())?;
    if flags & !(FLAG_INFERRED | FLAG_AMBIGUOUS) != 0 {
        return Err(format!("unknown flag bits in {flags}"));
    }
    if let Some(reason) = check_entry(&text, &syllables) {
        return Err(format!("{reason:?}"));
    }
    Ok(VocabEntry {
        text,
        syllables,
        weight,
        prior,
        flags,
    })
}
```

- [ ] **Step 6: 实现 import-tsv**

`tools/lx-build/src/commands/import_tsv.rs`：

```rust
//! `import-tsv`：计划 1 的三列 TSV → vocab.tsv。先验按同文本权重占比。
use std::path::Path;

use lingxi_dict::tsv::parse_tsv;

use crate::error::{Result, read_to_string};
use crate::vocab::{VocabEntry, assign_priors, write_vocab};

pub fn run(input: &Path, out: &Path) -> Result<()> {
    let src = read_to_string(input)?;
    let mut entries: Vec<VocabEntry> = parse_tsv(&src)?
        .into_iter()
        .map(|e| VocabEntry {
            text: e.text,
            syllables: e.syllables,
            weight: e.weight,
            prior: 1.0,
            flags: 0,
        })
        .collect();
    assign_priors(&mut entries);
    write_vocab(out, &entries)?;
    println!("wrote {} entries to {}", entries.len(), out.display());
    Ok(())
}
```

- [ ] **Step 7: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 8: 提交**

```bash
git add Cargo.toml Cargo.lock tools/lx-build
git commit -m "feat(lx-build): 骨架、读音归一、vocab.tsv 与 import-tsv"
```

---
### Task 7: Rime `dict.yaml` 解析与 `import-rime`（有注音的行）

**Files:**
- Create: `tools/lx-build/src/rime.rs`
- Create: `tools/lx-build/src/commands/import_rime.rs`
- Create: `tools/lx-build/src/report.rs`（导入报告渲染；Task 15 再加打包报告）
- Modify: `tools/lx-build/src/main.rs`（加 `mod rime; mod report;` 与 `ImportRime` 子命令）
- Modify: `tools/lx-build/src/commands/mod.rs`
- Create: `tools/lx-build/tests/fixtures/mini.dict.yaml`、`tools/lx-build/tests/fixtures/sub.dict.yaml`（自造）
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: Task 6 的 `reading::syllable_ids`、`vocab::*`、`error::*`。
- Produces:
  - `rime::{Column, RimeHeader { name, version, columns: Vec<Column>, import_tables: Vec<String> }, RimeRow { line, text, code: Option<String>, weight: Option<u32> }, RimeDict { path, header, rows }, parse_dict(&Path, &str, Option<&str>) -> Result<(RimeHeader, Vec<RimeRow>)>, load_with_imports(&Path, Option<&str>) -> Result<Vec<RimeDict>>}`
  - `commands::import_rime::{DictSpec { path, section }, DictSpec::parse(&str), Options { dicts, out, report, ...（Task 8 加推音表） }, run(&Options) -> Result<()>}`
  - `report::{FileStats, render_import_report(&[(String, FileStats)], &[String]) -> String}`
  - 二进制 `lx-build import-rime --dict <path>[:<段名>] ... --out <vocab.tsv> [--report <md>]`

- [ ] **Step 1: 自造固定件**

`tools/lx-build/tests/fixtures/mini.dict.yaml`（内容全部自造，不是 rime-ice 的）：

```
# 自造的迷你 Rime 词典，只用于 lx-build 测试。
# encoding: utf-8
---
name: mini
version: "2026.01"
sort: by_weight
import_tables:
  - sub    # 子表先于本表
...
##### 常用
好	hao	9000
好的	hao de	8000
的	de	9500
的	di	100
长	chang	500
长	zhang	500
大	da	3000
了	le	4000
了	liao	20
##### 无注音
长大
好了
好X
```

`tools/lx-build/tests/fixtures/sub.dict.yaml`（默认三列；声明 `columns` 的写法由单元测试覆盖）：

```
---
name: sub
version: "2026.01"
...
好	hao	1
你好	ni hao	7000
```

- [ ] **Step 2: 写失败测试**

`tools/lx-build/src/rime.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    const MINI: &str = include_str!("../tests/fixtures/mini.dict.yaml");

    fn parse(only: Option<&str>) -> (RimeHeader, Vec<RimeRow>) {
        parse_dict(Path::new("mini.dict.yaml"), MINI, only).unwrap()
    }

    #[test]
    fn parses_header_and_rows() {
        let (header, rows) = parse(None);
        assert_eq!(header.name, "mini");
        assert_eq!(header.version, "2026.01");
        assert!(header.columns.is_empty());
        assert_eq!(header.import_tables, vec!["sub".to_string()]);
        assert_eq!(rows.len(), 12);
        assert_eq!(
            rows[1],
            RimeRow {
                line: 12,
                text: "好的".into(),
                code: Some("hao de".into()),
                weight: Some(8000)
            }
        );
        assert_eq!(rows[9].text, "长大");
        assert_eq!(rows[9].code, None);
        assert_eq!(rows[9].weight, None);
    }

    #[test]
    fn section_filter_keeps_only_that_section() {
        let (_, rows) = parse(Some("无注音"));
        assert_eq!(
            rows.iter().map(|r| r.text.as_str()).collect::<Vec<_>>(),
            vec!["长大", "好了", "好X"]
        );
        assert!(parse(Some("没有这段")).1.is_empty());
    }

    #[test]
    fn declared_columns_reorder_fields() {
        let src = "---\nname: t\ncolumns:\n  - text\n  - weight\n...\n好\t1\n你好\t7000\n只有文本\n";
        let (header, rows) = parse_dict(Path::new("t"), src, None).unwrap();
        assert_eq!(header.columns, vec![Column::Text, Column::Weight]);
        assert_eq!(rows[0].weight, Some(1));
        assert_eq!(rows[0].code, None);
        assert_eq!(rows[2].weight, None);
    }

    #[test]
    fn bad_weight_and_missing_header_are_errors() {
        assert!(matches!(
            parse_dict(Path::new("t"), "---\nname: t\n...\n好\thao\tabc\n", None),
            Err(Error::Parse { line: 4, .. })
        ));
        assert!(matches!(
            parse_dict(Path::new("t"), "好\thao\t1\n", None),
            Err(Error::Parse { line: 1, .. })
        ));
        assert!(matches!(
            parse_dict(Path::new("t"), "---\nname: t\n", None),
            Err(Error::Parse { .. })
        ));
    }

    #[test]
    fn imports_are_loaded_first_in_order() {
        let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let dicts = load_with_imports(&fixtures.join("mini.dict.yaml"), None).unwrap();
        assert_eq!(dicts.len(), 2);
        assert_eq!(dicts[0].header.name, "sub");
        assert_eq!(dicts[1].header.name, "mini");
        assert_eq!(dicts[0].rows.len(), 2);
    }

    #[test]
    fn import_cycles_are_rejected() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.dict.yaml"), "---\nname: a\nimport_tables:\n  - b\n...\n").unwrap();
        std::fs::write(dir.path().join("b.dict.yaml"), "---\nname: b\nimport_tables:\n  - a\n...\n").unwrap();
        assert!(matches!(
            load_with_imports(&dir.path().join("a.dict.yaml"), None),
            Err(Error::Invalid(_))
        ));
    }
}
```

`tools/lx-build/tests/cli.rs` 加：

```rust
fn fixture(name: &str) -> String {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
        .to_str()
        .unwrap()
        .to_string()
}

#[test]
fn import_rime_merges_files_first_wins_and_reports() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let report = dir.path().join("import.md");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--out",
        out.to_str().unwrap(),
        "--report",
        report.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = std::fs::read_to_string(&out).unwrap();
    // sub 先导入：好 hao 权重 1 先到，mini 里的 9000 是重复，丢弃。
    assert!(text.contains("好\thao\t1\t1.000000\t0\n"), "{text}");
    assert!(text.contains("你好\tni hao\t7000\t1.000000\t0\n"), "{text}");
    assert!(text.contains("的\tde\t9500\t0.989583\t0\n"), "{text}");
    assert!(text.contains("的\tdi\t100\t0.010417\t0\n"), "{text}");
    assert!(!text.contains("长大"), "{text}"); // 没给推音表，无注音行丢弃
    let md = std::fs::read_to_string(&report).unwrap();
    assert!(md.contains("| sub |"), "{md}");
    assert!(md.contains("| mini |"), "{md}");
    assert!(md.contains("no_code"), "{md}");
}

#[test]
fn import_rime_section_filter() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let spec = format!("{}:常用", fixture("mini.dict.yaml"));
    let output = lx_build(&["import-rime", "--dict", &spec, "--out", out.to_str().unwrap()]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("好的\thao de\t8000"), "{text}");
    assert!(!text.contains("你好"), "{text}"); // 段过滤对导入的子表同样生效：sub 没有该段
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 4: 实现 rime.rs**

```rust
//! Rime `dict.yaml`：头是 `---` 与 `...` 之间的 YAML 子集（name / version / sort / columns /
//! import_tables），正文按制表符分列。自写解析，不引 YAML 库；只认 rime-ice 用到的写法。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use crate::error::{Error, Result, parse_error, read_to_string};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Column {
    Text,
    Code,
    Weight,
}

const DEFAULT_COLUMNS: [Column; 3] = [Column::Text, Column::Code, Column::Weight];

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RimeHeader {
    pub name: String,
    pub version: String,
    /// 空表示默认的 `text, code, weight`。
    pub columns: Vec<Column>,
    pub import_tables: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RimeRow {
    pub line: usize,
    pub text: String,
    pub code: Option<String>,
    pub weight: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RimeDict {
    pub path: PathBuf,
    pub header: RimeHeader,
    pub rows: Vec<RimeRow>,
}

/// 解析一个文件。`only_section` 给定时只保留 `##### <段名>` 之后、下一个 `#####` 之前的行。
pub fn parse_dict(path: &Path, src: &str, only_section: Option<&str>) -> Result<(RimeHeader, Vec<RimeRow>)> {
    let mut lines = src.lines().enumerate().map(|(i, l)| (i + 1, l.trim_end()));
    // 头之前只允许注释与空行。
    loop {
        match lines.next() {
            None => return Err(parse_error(path, 1, "missing `---` header")),
            Some((_, "---")) => break,
            Some((_, line)) if line.is_empty() || line.starts_with('#') => continue,
            Some((number, _)) => {
                return Err(parse_error(path, number, "expected `---` before dictionary body"));
            }
        }
    }
    let header = parse_header(path, &mut lines)?;
    let rows = parse_body(path, &header, lines, only_section)?;
    Ok((header, rows))
}

fn parse_header<'a>(path: &Path, lines: &mut impl Iterator<Item = (usize, &'a str)>) -> Result<RimeHeader> {
    let mut header = RimeHeader::default();
    let mut list_key: Option<String> = None;
    let mut last_line = 0;
    for (number, raw) in lines.by_ref() {
        last_line = number;
        let line = strip_comment(raw);
        if line.trim() == "..." {
            return Ok(header);
        }
        if line.trim().is_empty() {
            continue;
        }
        if let Some(item) = line.trim_start().strip_prefix("- ") {
            match list_key.as_deref() {
                Some("columns") => header.columns.push(parse_column(path, number, item.trim())?),
                Some("import_tables") => header.import_tables.push(item.trim().to_string()),
                _ => {}
            }
            continue;
        }
        let (key, value) = line
            .split_once(':')
            .ok_or_else(|| parse_error(path, number, "expected `key: value` in header"))?;
        let value = unquote(value.trim());
        list_key = value.is_empty().then(|| key.trim().to_string());
        match key.trim() {
            "name" => header.name = value,
            "version" => header.version = value,
            _ => {}
        }
    }
    Err(parse_error(path, last_line.max(1), "header not closed with `...`"))
}

fn parse_column(path: &Path, line: usize, item: &str) -> Result<Column> {
    match item {
        "text" => Ok(Column::Text),
        "code" => Ok(Column::Code),
        "weight" => Ok(Column::Weight),
        other => Err(parse_error(path, line, format!("unknown column `{other}`"))),
    }
}

fn parse_body<'a>(
    path: &Path,
    header: &RimeHeader,
    lines: impl Iterator<Item = (usize, &'a str)>,
    only_section: Option<&str>,
) -> Result<Vec<RimeRow>> {
    let columns: &[Column] = if header.columns.is_empty() { &DEFAULT_COLUMNS } else { &header.columns };
    let mut rows = Vec::new();
    let mut in_wanted_section = only_section.is_none();
    for (number, line) in lines {
        if let Some(heading) = line.strip_prefix("#####") {
            in_wanted_section = only_section.is_none_or(|wanted| heading.trim() == wanted);
            continue;
        }
        if line.is_empty() || line.starts_with('#') || !in_wanted_section {
            continue;
        }
        if let Some(row) = parse_row(path, number, line, columns)? {
            rows.push(row);
        }
    }
    Ok(rows)
}

fn parse_row(path: &Path, number: usize, line: &str, columns: &[Column]) -> Result<Option<RimeRow>> {
    let mut row = RimeRow {
        line: number,
        text: String::new(),
        code: None,
        weight: None,
    };
    for (column, field) in columns.iter().zip(line.split('\t')) {
        let field = field.trim();
        match column {
            Column::Text => row.text = field.to_string(),
            Column::Code if !field.is_empty() => row.code = Some(field.to_string()),
            Column::Weight if !field.is_empty() => {
                row.weight = Some(field.parse().map_err(|_| {
                    parse_error(path, number, format!("bad weight `{field}`"))
                })?);
            }
            _ => {}
        }
    }
    Ok((!row.text.is_empty()).then_some(row))
}

/// 去掉 ` #` 之后的注释（YAML 要求 `#` 前有空白）。
fn strip_comment(line: &str) -> &str {
    match line.find(" #") {
        Some(index) => &line[..index],
        None => line.strip_prefix('#').map_or(line, |_| ""),
    }
}

fn unquote(value: &str) -> String {
    value
        .strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .unwrap_or(value)
        .to_string()
}

/// 先按 `import_tables` 顺序递归装入子表（相对本文件目录，补 `.dict.yaml`），再放本表。
/// 段过滤对每个文件同样生效。循环导入或深度超过 8 报错。
pub fn load_with_imports(path: &Path, only_section: Option<&str>) -> Result<Vec<RimeDict>> {
    let mut out = Vec::new();
    let mut visiting = HashSet::new();
    load_into(path, only_section, &mut out, &mut visiting, 0)?;
    Ok(out)
}

fn load_into(
    path: &Path,
    only_section: Option<&str>,
    out: &mut Vec<RimeDict>,
    visiting: &mut HashSet<PathBuf>,
    depth: usize,
) -> Result<()> {
    let key = path.to_path_buf();
    if depth > 8 || !visiting.insert(key.clone()) {
        return Err(Error::Invalid(format!("import cycle or depth > 8 at {}", path.display())));
    }
    let src = read_to_string(path)?;
    let (header, rows) = parse_dict(path, &src, only_section)?;
    let dir = path.parent().unwrap_or(Path::new("."));
    for table in &header.import_tables {
        let child = dir.join(format!("{table}.dict.yaml"));
        load_into(&child, only_section, out, visiting, depth + 1)?;
    }
    visiting.remove(&key);
    out.push(RimeDict {
        path: key,
        header,
        rows,
    });
    Ok(())
}
```

- [ ] **Step 5: 实现 report.rs（导入部分）与 import_rime.rs**

`tools/lx-build/src/report.rs`：

```rust
//! 报告渲染：导入报告（本任务）与打包报告（Task 15）。纯字符串拼接，不引模板库。

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FileStats {
    pub rows: usize,
    pub kept: usize,
    pub no_code: usize,
    pub unmappable: usize,
    pub too_long: usize,
    pub duplicates: usize,
    pub inferred: usize,
    pub ambiguous: usize,
    pub unknown_char: usize,
}

pub fn render_import_report(files: &[(String, FileStats)], samples: &[String]) -> String {
    let mut out = String::from("# lx-build import report\n\n");
    out.push_str("| file | rows | kept | no_code | unmappable | too_long | duplicates | inferred | ambiguous | unknown_char |\n");
    out.push_str("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n");
    let mut total = FileStats::default();
    for (name, s) in files {
        out.push_str(&format!(
            "| {name} | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
            s.rows, s.kept, s.no_code, s.unmappable, s.too_long, s.duplicates, s.inferred, s.ambiguous, s.unknown_char
        ));
        total.rows += s.rows;
        total.kept += s.kept;
        total.no_code += s.no_code;
        total.unmappable += s.unmappable;
        total.too_long += s.too_long;
        total.duplicates += s.duplicates;
        total.inferred += s.inferred;
        total.ambiguous += s.ambiguous;
        total.unknown_char += s.unknown_char;
    }
    out.push_str(&format!(
        "| **total** | {} | {} | {} | {} | {} | {} | {} | {} | {} |\n",
        total.rows, total.kept, total.no_code, total.unmappable, total.too_long, total.duplicates, total.inferred, total.ambiguous, total.unknown_char
    ));
    if !samples.is_empty() {
        out.push_str("\n## dropped samples\n\n");
        for sample in samples {
            out.push_str(&format!("- {sample}\n"));
        }
    }
    out
}
```

`tools/lx-build/src/commands/import_rime.rs`：

```rust
//! `import-rime`：若干 Rime 词典（含 import_tables）→ vocab.tsv。
//! 同 (文本, 读音) 首次出现的权重生效；无注音的行在 Task 8 接推音，本任务先丢弃计数。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use crate::error::{Result, write_bytes};
use crate::reading::syllable_ids;
use crate::report::{FileStats, render_import_report};
use crate::rime::{RimeDict, RimeRow, load_with_imports};
use crate::vocab::{DropReason, VocabEntry, assign_priors, check_entry, write_vocab};

pub const DEFAULT_WEIGHT: u32 = 100;
const MAX_SAMPLES: usize = 40;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DictSpec {
    pub path: PathBuf,
    pub section: Option<String>,
}

impl DictSpec {
    /// `path[:段名]`；段名里不能有 `/`，所以最后一个冒号后面若含 `/` 就当作纯路径。
    pub fn parse(arg: &str) -> DictSpec {
        if let Some((path, section)) = arg.rsplit_once(':')
            && !section.contains('/')
            && !section.is_empty()
        {
            return DictSpec {
                path: PathBuf::from(path),
                section: Some(section.to_string()),
            };
        }
        DictSpec {
            path: PathBuf::from(arg),
            section: None,
        }
    }
}

pub struct Options {
    pub dicts: Vec<DictSpec>,
    pub out: PathBuf,
    pub report: Option<PathBuf>,
}

#[derive(Default)]
pub struct Importer {
    pub entries: Vec<VocabEntry>,
    seen: HashSet<(String, Vec<u16>)>,
    texts: HashSet<String>,
    pub files: Vec<(String, FileStats)>,
    pub samples: Vec<String>,
}

impl Importer {
    pub fn import_dict(&mut self, dict: &RimeDict) {
        let mut stats = FileStats::default();
        for row in &dict.rows {
            stats.rows += 1;
            self.import_row(dict, row, &mut stats);
        }
        self.files.push((dict.header.name.clone(), stats));
    }

    fn import_row(&mut self, dict: &RimeDict, row: &RimeRow, stats: &mut FileStats) {
        let Some(code) = &row.code else {
            stats.no_code += 1;
            return;
        };
        let syllables = match syllable_ids(code) {
            Ok(ids) => ids,
            Err(bad) => {
                stats.unmappable += 1;
                self.sample(dict, row, &format!("unmappable syllable `{bad}`"));
                return;
            }
        };
        self.push(row.text.clone(), syllables, row.weight.unwrap_or(DEFAULT_WEIGHT), 1.0, 0, dict, row, stats);
    }

    /// 长度检查、同键去重后收入；返回是否收下。
    #[allow(clippy::too_many_arguments)]
    pub fn push(
        &mut self,
        text: String,
        syllables: Vec<u16>,
        weight: u32,
        prior: f32,
        flags: u8,
        dict: &RimeDict,
        row: &RimeRow,
        stats: &mut FileStats,
    ) -> bool {
        match check_entry(&text, &syllables) {
            Some(DropReason::TooLong) => {
                stats.too_long += 1;
                self.sample(dict, row, "too long");
                return false;
            }
            Some(DropReason::Empty) => return false,
            None => {}
        }
        if !self.seen.insert((text.clone(), syllables.clone())) {
            stats.duplicates += 1;
            return false;
        }
        stats.kept += 1;
        self.texts.insert(text.clone());
        self.entries.push(VocabEntry {
            text,
            syllables,
            weight,
            prior,
            flags,
        });
        true
    }

    pub fn has_text(&self, text: &str) -> bool {
        self.texts.contains(text)
    }

    fn sample(&mut self, dict: &RimeDict, row: &RimeRow, why: &str) {
        if self.samples.len() < MAX_SAMPLES {
            self.samples.push(format!("{}:{} `{}`: {why}", dict.path.display(), row.line, row.text));
        }
    }
}

pub fn run(options: &Options) -> Result<()> {
    let mut importer = Importer::default();
    for spec in &options.dicts {
        for dict in load_with_imports(&spec.path, spec.section.as_deref())? {
            importer.import_dict(&dict);
        }
    }
    finish(importer, &options.out, options.report.as_deref())
}

pub fn finish(mut importer: Importer, out: &Path, report: Option<&Path>) -> Result<()> {
    assign_priors(&mut importer.entries);
    write_vocab(out, &importer.entries)?;
    let md = render_import_report(&importer.files, &importer.samples);
    if let Some(report) = report {
        write_bytes(report, md.as_bytes())?;
    }
    println!("wrote {} entries to {}", importer.entries.len(), out.display());
    print!("{md}");
    Ok(())
}
```

`main.rs` 加：

```rust
    /// Rime dict.yaml（含 import_tables）→ vocab.tsv；`--dict 路径[:段名]` 可重复，先到先得
    ImportRime {
        #[arg(long = "dict", required = true)]
        dicts: Vec<String>,
        #[arg(long)]
        out: PathBuf,
        #[arg(long)]
        report: Option<PathBuf>,
    },
```

分发：

```rust
        Command::ImportRime { dicts, out, report } => {
            commands::import_rime::run(&commands::import_rime::Options {
                dicts: dicts.iter().map(|d| commands::import_rime::DictSpec::parse(d)).collect(),
                out,
                report,
            })
        }
```

- [ ] **Step 6: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。`的` 的先验 9500/9600 = 0.989583。

- [ ] **Step 7: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): Rime dict.yaml 解析、import_tables 与 import-rime"
```

---

### Task 8: 读音推导：字表（5% 规则）、短语表、笛卡尔积与先验

**Files:**
- Create: `tools/lx-build/src/infer.rs`
- Modify: `tools/lx-build/src/commands/import_rime.rs`
- Modify: `tools/lx-build/src/main.rs`
- Create: `tools/lx-build/tests/fixtures/chars.txt`（pinyin-data 格式，自造）
- Create: `tools/lx-build/tests/fixtures/phrases.txt`（phrase-pinyin-data 格式，自造）
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: `rime::RimeDict`、`reading::{normalize_syllable, syllable_ids}`、`lingxi_dict::{FLAG_INFERRED, FLAG_AMBIGUOUS}`。
- Produces:
  - `infer::{CharTable, PhraseTable, Inferred { readings: Vec<(Vec<u16>, f32)>, flags: u8 }, infer(&str, &CharTable, Option<&PhraseTable>) -> Option<Inferred>, parse_codepoint_line(&str) -> Option<(char, Vec<String>)>, MIN_READING_SHARE: f32 = 0.05, MAX_PRODUCT: usize = 32}`
  - `CharTable::from_weighted(impl IntoIterator<Item = (char, u16, u32)>) -> CharTable`；`CharTable::from_rime(&RimeDict) -> CharTable`；`CharTable::add_fallback(&mut self, &Path) -> Result<usize>`；`CharTable::get(&self, char) -> Option<&[(u16, f32)]>`；`CharTable::len(&self)`
  - `PhraseTable::load(&Path) -> Result<PhraseTable>`；`PhraseTable::get(&self, &str) -> Option<&[Vec<u16>]>`；`PhraseTable::len(&self)`
  - `import-rime` 新选项 `--char-table <rime 字表>`、`--char-fallback <pinyin-data pinyin.txt>`、`--phrases <phrase-pinyin-data pinyin.txt>`

- [ ] **Step 1: 固定件**

`tools/lx-build/tests/fixtures/chars.txt`（自造，格式同 pinyin-data）：

```
# 自造字表，测试用
U+597D: hǎo,hào  # 好
U+957F: cháng,zhǎng  # 长
U+5927: dà  # 大
U+4E86: le,liǎo  # 了
U+7684: de,dí  # 的
U+4F60: nǐ  # 你
U+9AD8: gāo  # 高
```

`tools/lx-build/tests/fixtures/phrases.txt`（自造，格式同 phrase-pinyin-data）：

```
# 自造短语表，测试用
长大: zhǎng dà
好了: hǎo le  # 尾注释
你好: nǐ hǎo
```

- [ ] **Step 2: 写失败测试**

`tools/lx-build/src/infer.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};
    use lingxi_pinyin::syllable_id;

    fn id(name: &str) -> u16 {
        syllable_id(name).unwrap()
    }

    fn chars() -> CharTable {
        CharTable::from_weighted([
            ('的', id("de"), 9900),
            ('的', id("di"), 100),
            ('长', id("chang"), 50),
            ('长', id("zhang"), 50),
            ('大', id("da"), 100),
            ('好', id("hao"), 100),
            ('了', id("le"), 1000),
            ('了', id("liao"), 10),
            ('零', id("ling"), 0),
        ])
    }

    #[test]
    fn five_percent_rule_and_priors() {
        let table = chars();
        assert_eq!(table.len(), 6);
        assert_eq!(table.get('的'), Some(&[(id("de"), 1.0)][..]));
        let chang = table.get('长').unwrap();
        assert_eq!(chang.len(), 2);
        assert!((chang[0].1 - 0.5).abs() < 1e-6);
        assert_eq!(table.get('了').unwrap().len(), 1);
        assert_eq!(table.get('零'), Some(&[(id("ling"), 1.0)][..])); // 权重 0 按 1 计
        assert_eq!(table.get('X'), None);
    }

    #[test]
    fn infers_products_phrases_and_unknowns() {
        let table = chars();
        let inferred = infer("长大", &table, None).unwrap();
        assert_eq!(inferred.flags, FLAG_INFERRED | FLAG_AMBIGUOUS);
        assert_eq!(inferred.readings.len(), 2);
        assert!((inferred.readings[0].1 - 0.5).abs() < 1e-6);
        assert_eq!(inferred.readings[0].0, vec![id("chang"), id("da")]);

        let single = infer("好了", &table, None).unwrap();
        assert_eq!(single.flags, FLAG_INFERRED);
        assert_eq!(single.readings, vec![(vec![id("hao"), id("le")], 1.0)]);

        assert!(infer("好X", &table, None).is_none());
        assert!(infer("", &table, None).is_none());
    }

    #[test]
    fn phrase_table_overrides_product() {
        let table = chars();
        let fixtures = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let phrases = PhraseTable::load(&fixtures.join("phrases.txt")).unwrap();
        assert_eq!(phrases.len(), 3);
        let inferred = infer("长大", &table, Some(&phrases)).unwrap();
        assert_eq!(inferred.flags, FLAG_INFERRED);
        assert_eq!(inferred.readings, vec![(vec![id("zhang"), id("da")], 1.0)]);
        assert_eq!(phrases.get("好了"), Some(&[vec![id("hao"), id("le")]][..]));
    }

    #[test]
    fn product_is_capped_and_renormalised() {
        let table = CharTable::from_weighted((0..8).flat_map(|i| {
            let ch = char::from_u32(0x4E00 + i).unwrap();
            [(ch, id("a"), 100), (ch, id("e"), 100)]
        }));
        let text: String = (0..8).map(|i| char::from_u32(0x4E00 + i).unwrap()).collect();
        let inferred = infer(&text, &table, None).unwrap();
        assert_eq!(inferred.readings.len(), MAX_PRODUCT);
        let total: f32 = inferred.readings.iter().map(|r| r.1).sum();
        assert!((total - 1.0).abs() < 1e-4);
    }

    #[test]
    fn fallback_file_adds_only_missing_chars() {
        let mut table = chars();
        let fixtures = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let added = table.add_fallback(&fixtures.join("chars.txt")).unwrap();
        assert_eq!(added, 2); // 你、高
        assert_eq!(table.get('的').unwrap().len(), 1); // 已有的不覆盖
        assert_eq!(table.get('你'), Some(&[(id("ni"), 1.0)][..]));
    }

    #[test]
    fn parses_codepoint_lines() {
        assert_eq!(
            parse_codepoint_line("U+957F: cháng,zhǎng  # 长"),
            Some(('长', vec!["chang".to_string(), "zhang".to_string()]))
        );
        assert_eq!(parse_codepoint_line("# comment"), None);
        assert_eq!(parse_codepoint_line("U+ZZZZ: a"), None);
    }
}
```

`tools/lx-build/tests/cli.rs` 加：

```rust
#[test]
fn import_rime_infers_readings_for_rows_without_code() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("vocab.tsv");
    let output = lx_build(&[
        "import-rime",
        "--dict",
        &fixture("mini.dict.yaml"),
        "--char-table",
        &fixture("mini.dict.yaml"),
        "--char-fallback",
        &fixture("chars.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("长大\tzhang da\t100\t1.000000\t1\n"), "{text}"); // 短语表覆盖
    assert!(text.contains("好了\thao le\t100\t1.000000\t1\n"), "{text}");
    assert!(!text.contains("好X"), "{text}"); // 未知字
    let report = stdout(&output);
    assert!(report.contains("unknown_char"), "{report}");
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 4: 实现 infer.rs**

```rust
//! 无注音词的读音推导：短语表优先；否则按字取权重 ≥ 最高读音 5% 的读音做笛卡尔积，
//! 先验按各字权重乘积归一化，积大于 1 的打 AMBIGUOUS。
use std::path::Path;

use foldhash::HashMap;
use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::reading::{normalize_syllable, syllable_ids};
use crate::rime::RimeDict;

/// Rime 的规则：多音字里权重低于最高读音 5% 的读音不参与自动注音。
pub const MIN_READING_SHARE: f32 = 0.05;
/// 笛卡尔积的上限；超过时只留先验最高的这么多条。
pub const MAX_PRODUCT: usize = 32;

#[derive(Default)]
pub struct CharTable {
    readings: HashMap<char, Vec<(u16, f32)>>,
}

impl CharTable {
    /// 同字同读音重复取最大权重；权重 0 按 1 计；套 5% 规则后先验按权重占比。
    pub fn from_weighted(rows: impl IntoIterator<Item = (char, u16, u32)>) -> CharTable {
        let mut raw: HashMap<char, Vec<(u16, u32)>> = HashMap::default();
        for (ch, syllable, weight) in rows {
            let list = raw.entry(ch).or_default();
            match list.iter_mut().find(|(s, _)| *s == syllable) {
                Some(existing) => existing.1 = existing.1.max(weight.max(1)),
                None => list.push((syllable, weight.max(1))),
            }
        }
        let readings = raw
            .into_iter()
            .map(|(ch, list)| (ch, finish_char(list)))
            .collect();
        CharTable { readings }
    }

    /// 从 Rime 字表（单字、有注音、有权重）建表。
    pub fn from_rime(dict: &RimeDict) -> CharTable {
        CharTable::from_weighted(dict.rows.iter().filter_map(|row| {
            let mut chars = row.text.chars();
            let ch = chars.next()?;
            if chars.next().is_some() {
                return None;
            }
            let ids = syllable_ids(row.code.as_deref()?).ok()?;
            match ids.as_slice() {
                [single] => Some((ch, *single, row.weight.unwrap_or(1))),
                _ => None,
            }
        }))
    }

    /// pinyin-data 格式（`U+4E00: yī,yí  # 一`）只补表里没有的字，各读音先验均分；返回补入的字数。
    pub fn add_fallback(&mut self, path: &Path) -> Result<usize> {
        let src = read_to_string(path)?;
        let mut added = 0;
        for line in src.lines() {
            let Some((ch, names)) = parse_codepoint_line(line) else {
                continue;
            };
            if self.readings.contains_key(&ch) {
                continue;
            }
            let ids: Vec<u16> = names.iter().filter_map(|n| syllable_id(n)).collect();
            if ids.is_empty() {
                continue;
            }
            let share = 1.0 / ids.len() as f32;
            self.readings.insert(ch, ids.into_iter().map(|id| (id, share)).collect());
            added += 1;
        }
        Ok(added)
    }

    pub fn get(&self, ch: char) -> Option<&[(u16, f32)]> {
        self.readings.get(&ch).map(Vec::as_slice)
    }

    /// 以 `self` 为准，只并入 `other` 里 `self` 没有的字。
    pub fn merge(mut self, other: CharTable) -> CharTable {
        for (ch, readings) in other.readings {
            self.readings.entry(ch).or_insert(readings);
        }
        self
    }

    pub fn len(&self) -> usize {
        self.readings.len()
    }

    pub fn is_empty(&self) -> bool {
        self.readings.is_empty()
    }
}

fn finish_char(mut list: Vec<(u16, u32)>) -> Vec<(u16, f32)> {
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    let top = list.first().map_or(1, |(_, w)| *w) as f32;
    let kept: Vec<(u16, u32)> = list
        .into_iter()
        .filter(|(_, w)| *w as f32 >= top * MIN_READING_SHARE)
        .collect();
    let total: f32 = kept.iter().map(|(_, w)| *w as f32).sum();
    kept.into_iter().map(|(id, w)| (id, w as f32 / total)).collect()
}

/// `U+957F: cháng,zhǎng  # 长` → ('长', ["chang", "zhang"])；注释行与坏行 None。
pub fn parse_codepoint_line(line: &str) -> Option<(char, Vec<String>)> {
    let line = line.split('#').next()?.trim();
    let (code, readings) = line.split_once(':')?;
    let value = u32::from_str_radix(code.trim().strip_prefix("U+")?, 16).ok()?;
    let ch = char::from_u32(value)?;
    let names = readings
        .split(',')
        .filter_map(|r| normalize_syllable(r.trim()))
        .collect::<Vec<_>>();
    (!names.is_empty()).then_some((ch, names))
}

#[derive(Default)]
pub struct PhraseTable {
    map: HashMap<String, Vec<Vec<u16>>>,
}

impl PhraseTable {
    /// phrase-pinyin-data 格式：`中国: zhōng guó`，`#` 后是注释，同一词多行是多个读音。
    /// 音节数与字数不等、含未知音节的行跳过。
    pub fn load(path: &Path) -> Result<PhraseTable> {
        let src = read_to_string(path)?;
        let mut map: HashMap<String, Vec<Vec<u16>>> = HashMap::default();
        for line in src.lines() {
            let line = line.split('#').next().unwrap_or("").trim();
            let Some((phrase, pinyin)) = line.split_once(':') else {
                continue;
            };
            let phrase = phrase.trim();
            let Ok(ids) = syllable_ids(pinyin) else {
                continue;
            };
            if ids.len() != phrase.chars().count() {
                continue;
            }
            let list = map.entry(phrase.to_string()).or_default();
            if !list.contains(&ids) {
                list.push(ids);
            }
        }
        Ok(PhraseTable { map })
    }

    pub fn get(&self, text: &str) -> Option<&[Vec<u16>]> {
        self.map.get(text).map(Vec::as_slice)
    }

    pub fn len(&self) -> usize {
        self.map.len()
    }

    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }
}

pub struct Inferred {
    pub readings: Vec<(Vec<u16>, f32)>,
    pub flags: u8,
}

/// 推导 `text` 的读音；任一字不在字表且短语表也没有时返回 None。
pub fn infer(text: &str, chars: &CharTable, phrases: Option<&PhraseTable>) -> Option<Inferred> {
    if text.is_empty() {
        return None;
    }
    if let Some(list) = phrases.and_then(|p| p.get(text)) {
        let share = 1.0 / list.len() as f32;
        return Some(Inferred {
            readings: list.iter().map(|ids| (ids.clone(), share)).collect(),
            flags: FLAG_INFERRED,
        });
    }
    let mut combos: Vec<(Vec<u16>, f32)> = vec![(Vec::new(), 1.0)];
    for ch in text.chars() {
        let options = chars.get(ch)?;
        let mut next = Vec::with_capacity(combos.len() * options.len());
        for (prefix, prior) in &combos {
            for (id, share) in options {
                let mut ids = prefix.clone();
                ids.push(*id);
                next.push((ids, prior * share));
            }
        }
        if next.len() > MAX_PRODUCT {
            next.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
            next.truncate(MAX_PRODUCT);
        }
        combos = next;
    }
    let total: f32 = combos.iter().map(|c| c.1).sum();
    for combo in &mut combos {
        combo.1 /= total;
    }
    let flags = FLAG_INFERRED | if combos.len() > 1 { FLAG_AMBIGUOUS } else { 0 };
    Some(Inferred {
        readings: combos,
        flags,
    })
}
```

- [ ] **Step 5: 接进 import-rime**

`import_rime.rs`：`Options` 加

```rust
    pub char_table: Option<PathBuf>,
    pub char_fallback: Option<PathBuf>,
    pub phrases: Option<PathBuf>,
```

`Importer` 加字段 `chars: Option<CharTable>, phrases: Option<PhraseTable>`，`run` 里在导入前构造：

```rust
    let mut importer = Importer::default();
    if let Some(path) = &options.char_table {
        let dict = load_with_imports(path, None)?;
        let mut table = CharTable::default();
        for d in &dict {
            table = table.merge(CharTable::from_rime(d));
        }
        if let Some(fallback) = &options.char_fallback {
            let added = table.add_fallback(fallback)?;
            println!("char table: {} chars ({added} from fallback)", table.len());
        }
        importer.chars = Some(table);
    }
    if let Some(path) = &options.phrases {
        importer.phrases = Some(PhraseTable::load(path)?);
    }
```

`import_row` 的 `no_code` 分支改为：

```rust
        let Some(code) = &row.code else {
            self.import_without_code(dict, row, stats);
            return;
        };
```

```rust
    fn import_without_code(&mut self, dict: &RimeDict, row: &RimeRow, stats: &mut FileStats) {
        let Some(chars) = &self.chars else {
            stats.no_code += 1;
            return;
        };
        if self.has_text(&row.text) {
            stats.duplicates += 1;
            return;
        }
        let Some(inferred) = infer(&row.text, chars, self.phrases.as_ref()) else {
            stats.unknown_char += 1;
            self.sample(dict, row, "unknown char");
            return;
        };
        let weight = row.weight.unwrap_or(DEFAULT_WEIGHT);
        let ambiguous = inferred.flags & FLAG_AMBIGUOUS != 0;
        let mut kept_any = false;
        for (syllables, prior) in inferred.readings {
            kept_any |= self.push(row.text.clone(), syllables, weight, prior, inferred.flags, dict, row, stats);
        }
        if kept_any {
            stats.inferred += 1;
            stats.ambiguous += usize::from(ambiguous);
        }
    }
```

注意 `push` 里 `stats.kept += 1` 按读音计，`inferred` 按词计。借用检查：`infer` 需要 `&self.chars` 与 `&mut self` 同时存在，把 `chars`/`phrases` 先 `take()` 出来再放回，或者把两张表放在 `Importer` 外由 `run` 持有、通过参数传给 `import_dict(&mut self, dict, tables: &Tables)`。选后者：

```rust
#[derive(Default)]
pub struct Tables {
    pub chars: Option<CharTable>,
    pub phrases: Option<PhraseTable>,
}
```

`import_dict(&mut self, dict: &RimeDict, tables: &Tables)`、`import_row(..., tables)`、`import_without_code(..., tables)`。

`main.rs` 的 `ImportRime` 加三个 `Option<PathBuf>` 参数 `char_table`、`char_fallback`、`phrases`，透传进 `Options`。

- [ ] **Step 6: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 7: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): 字表 5% 规则、短语表与无注音词读音推导"
```

---

### Task 9: `import-seed`：pinyin-data 字表与 phrase-pinyin-data 短语

**Files:**
- Create: `tools/lx-build/src/seed.rs`
- Create: `tools/lx-build/src/commands/import_seed.rs`
- Modify: `tools/lx-build/src/main.rs`、`tools/lx-build/src/commands/mod.rs`
- Create: `tools/lx-build/tests/fixtures/primary.txt`（自造）
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: `infer::parse_codepoint_line`、`vocab::*`、`reading::syllable_ids`。
- Produces:
  - `seed::{SeedStats { chars, char_readings, phrases, phrase_readings, unmappable, mismatch, too_long }, build_seed(tghz: &Path, primary: &Path, phrases: &Path, primary_prior: f32) -> Result<(Vec<VocabEntry>, SeedStats)>}`
  - 二进制 `lx-build import-seed --tghz <kTGHZ2013.txt> --primary <kMandarin_8105.txt> --phrases <pinyin.txt> --out <vocab.tsv> [--primary-prior 0.8]`

- [ ] **Step 1: 固定件**

`tools/lx-build/tests/fixtures/primary.txt`（自造，格式同 kMandarin_8105.txt）：

```
# 自造主读音表
U+957F: zhǎng  # 长
U+4E86: le  # 了
U+7684: de  # 的
U+597D: hǎo  # 好
U+5927: dà  # 大
```

- [ ] **Step 2: 写失败测试**

`tools/lx-build/src/seed.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn fixtures() -> std::path::PathBuf {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
    }

    fn find<'a>(entries: &'a [VocabEntry], text: &str, name: &str) -> &'a VocabEntry {
        let ids = crate::reading::syllable_ids(name).unwrap();
        entries
            .iter()
            .find(|e| e.text == text && e.syllables == ids)
            .unwrap_or_else(|| panic!("{text} {name}"))
    }

    #[test]
    fn chars_get_primary_prior_and_phrases_share() {
        let (entries, stats) = build_seed(
            &fixtures().join("chars.txt"),
            &fixtures().join("primary.txt"),
            &fixtures().join("phrases.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(stats.chars, 7);
        assert_eq!(stats.char_readings, 11);
        assert_eq!(stats.phrases, 3);
        assert_eq!(stats.phrase_readings, 3);
        assert!((find(&entries, "长", "zhang").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "长", "chang").prior - 0.2).abs() < 1e-6);
        assert!((find(&entries, "的", "de").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "的", "di").prior - 0.2).abs() < 1e-6);
        assert!((find(&entries, "你", "ni").prior - 1.0).abs() < 1e-6); // 无主读音、单读音
        assert!((find(&entries, "长大", "zhang da").prior - 1.0).abs() < 1e-6);
        assert!(entries.iter().all(|e| e.weight == 100 && e.flags == 0));
        assert_eq!(entries.len(), 14);
    }

    #[test]
    fn primary_missing_from_reading_list_is_added_in_front() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("t.txt"), "U+4E00: yī  # 一\n").unwrap();
        std::fs::write(dir.path().join("p.txt"), "U+4E00: yāo  # 一\n").unwrap();
        std::fs::write(dir.path().join("ph.txt"), "").unwrap();
        let (entries, _) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 2);
        assert!((find(&entries, "一", "yao").prior - 0.8).abs() < 1e-6);
        assert!((find(&entries, "一", "yi").prior - 0.2).abs() < 1e-6);
    }

    #[test]
    fn unmappable_and_mismatched_are_counted() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("t.txt"), "U+5417: ma,ḿ  # 吗\nU+55EF: ńg  # 嗯\n").unwrap();
        std::fs::write(dir.path().join("p.txt"), "").unwrap();
        std::fs::write(dir.path().join("ph.txt"), "阿Q: ā q\n吗吗: ma\n").unwrap();
        let (entries, stats) = build_seed(
            &dir.path().join("t.txt"),
            &dir.path().join("p.txt"),
            &dir.path().join("ph.txt"),
            0.8,
        )
        .unwrap();
        assert_eq!(entries.len(), 1); // 吗 ma
        assert_eq!(stats.unmappable, 3); // ḿ、ńg、q
        assert_eq!(stats.mismatch, 1);
    }
}
```

`tools/lx-build/tests/cli.rs` 加：

```rust
#[test]
fn import_seed_writes_vocab() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("seed.tsv");
    let output = lx_build(&[
        "import-seed",
        "--tghz",
        &fixture("chars.txt"),
        "--primary",
        &fixture("primary.txt"),
        "--phrases",
        &fixture("phrases.txt"),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = std::fs::read_to_string(&out).unwrap();
    assert!(text.contains("长\tzhang\t100\t0.800000\t0\n"), "{text}");
    assert!(text.contains("你好\tni hao\t100\t1.000000\t0\n"), "{text}");
    assert!(stdout(&output).contains("chars: 7"), "{}", stdout(&output));
}
```

- [ ] **Step 3: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 4: 实现 seed.rs**

```rust
//! seed.lx 的词表：pinyin-data 的 kTGHZ2013（8105 字全读音）、kMandarin_8105（主读音）
//! 与 phrase-pinyin-data 的 pinyin.txt（短语）。权重一律 100，先验：主读音 `primary_prior`、其余均分。
use std::path::Path;

use foldhash::HashMap;
use lingxi_pinyin::syllable_id;

use crate::error::{Result, read_to_string};
use crate::infer::parse_codepoint_line;
use crate::reading::syllable_ids;
use crate::vocab::{DropReason, VocabEntry, check_entry};

pub const SEED_WEIGHT: u32 = 100;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SeedStats {
    pub chars: usize,
    pub char_readings: usize,
    pub phrases: usize,
    pub phrase_readings: usize,
    pub unmappable: usize,
    pub mismatch: usize,
    pub too_long: usize,
}

pub fn build_seed(
    tghz: &Path,
    primary: &Path,
    phrases: &Path,
    primary_prior: f32,
) -> Result<(Vec<VocabEntry>, SeedStats)> {
    let mut stats = SeedStats::default();
    let primaries = load_primaries(primary, &mut stats)?;
    let mut entries = Vec::new();
    for line in read_to_string(tghz)?.lines() {
        let Some((ch, names)) = parse_codepoint_line(line) else {
            continue;
        };
        let mut ids = Vec::new();
        for name in &names {
            match syllable_id(name) {
                Some(id) if !ids.contains(&id) => ids.push(id),
                Some(_) => {}
                None => stats.unmappable += 1,
            }
        }
        if let Some(&first) = primaries.get(&ch) {
            ids.retain(|&id| id != first);
            ids.insert(0, first);
        }
        if ids.is_empty() {
            continue;
        }
        stats.chars += 1;
        push_char(&mut entries, ch, &ids, primaries.contains_key(&ch), primary_prior, &mut stats);
    }
    push_phrases(&mut entries, phrases, &mut stats)?;
    Ok((entries, stats))
}

fn load_primaries(path: &Path, stats: &mut SeedStats) -> Result<HashMap<char, u16>> {
    let mut map = HashMap::default();
    for line in read_to_string(path)?.lines() {
        let Some((ch, names)) = parse_codepoint_line(line) else {
            continue;
        };
        match names.first().and_then(|n| syllable_id(n)) {
            Some(id) => {
                map.insert(ch, id);
            }
            None => stats.unmappable += 1,
        }
    }
    Ok(map)
}

fn push_char(
    entries: &mut Vec<VocabEntry>,
    ch: char,
    ids: &[u16],
    has_primary: bool,
    primary_prior: f32,
    stats: &mut SeedStats,
) {
    let count = ids.len();
    for (index, &id) in ids.iter().enumerate() {
        let prior = if count == 1 {
            1.0
        } else if !has_primary {
            1.0 / count as f32
        } else if index == 0 {
            primary_prior
        } else {
            (1.0 - primary_prior) / (count - 1) as f32
        };
        stats.char_readings += 1;
        entries.push(VocabEntry {
            text: ch.to_string(),
            syllables: vec![id],
            weight: SEED_WEIGHT,
            prior,
            flags: 0,
        });
    }
}

fn push_phrases(entries: &mut Vec<VocabEntry>, path: &Path, stats: &mut SeedStats) -> Result<()> {
    let mut grouped: Vec<(String, Vec<Vec<u16>>)> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::default();
    for line in read_to_string(path)?.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        let Some((phrase, pinyin)) = line.split_once(':') else {
            continue;
        };
        let phrase = phrase.trim();
        let ids = match syllable_ids(pinyin) {
            Ok(ids) => ids,
            Err(_) => {
                stats.unmappable += 1;
                continue;
            }
        };
        if ids.len() != phrase.chars().count() {
            stats.mismatch += 1;
            continue;
        }
        if check_entry(phrase, &ids) == Some(DropReason::TooLong) {
            stats.too_long += 1;
            continue;
        }
        let slot = *index.entry(phrase.to_string()).or_insert_with(|| {
            grouped.push((phrase.to_string(), Vec::new()));
            grouped.len() - 1
        });
        if !grouped[slot].1.contains(&ids) {
            grouped[slot].1.push(ids);
        }
    }
    for (phrase, readings) in grouped {
        stats.phrases += 1;
        let share = 1.0 / readings.len() as f32;
        for ids in readings {
            stats.phrase_readings += 1;
            entries.push(VocabEntry {
                text: phrase.clone(),
                syllables: ids,
                weight: SEED_WEIGHT,
                prior: share,
                flags: 0,
            });
        }
    }
    Ok(())
}
```

`tools/lx-build/src/commands/import_seed.rs`：

```rust
//! `import-seed`：pinyin-data + phrase-pinyin-data → vocab-seed.tsv。
use std::path::Path;

use crate::error::Result;
use crate::seed::build_seed;
use crate::vocab::write_vocab;

pub fn run(tghz: &Path, primary: &Path, phrases: &Path, out: &Path, primary_prior: f32) -> Result<()> {
    let (entries, stats) = build_seed(tghz, primary, phrases, primary_prior)?;
    write_vocab(out, &entries)?;
    println!(
        "wrote {} entries to {}\nchars: {} ({} readings), phrases: {} ({} readings), unmappable: {}, mismatch: {}, too_long: {}",
        entries.len(),
        out.display(),
        stats.chars,
        stats.char_readings,
        stats.phrases,
        stats.phrase_readings,
        stats.unmappable,
        stats.mismatch,
        stats.too_long
    );
    Ok(())
}
```

`main.rs` 加 `mod seed;` 与：

```rust
    /// pinyin-data 字表 + phrase-pinyin-data 短语 → vocab-seed.tsv
    ImportSeed {
        #[arg(long)]
        tghz: PathBuf,
        #[arg(long)]
        primary: PathBuf,
        #[arg(long)]
        phrases: PathBuf,
        #[arg(long)]
        out: PathBuf,
        #[arg(long, default_value_t = 0.8)]
        primary_prior: f32,
    },
```

- [ ] **Step 5: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 6: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): import-seed 读 pinyin-data 与 phrase-pinyin-data"
```

---
### Task 10: `segment.rs`：词表与一元最大概率切词

**Files:**
- Create: `tools/lx-build/src/segment.rs`
- Modify: `tools/lx-build/src/main.rs`（`mod segment;`）

**Interfaces:**
- Consumes: `vocab::VocabEntry`、`foldhash::HashMap`。
- Produces:
  - `segment::{Token<'a> { Word(&'a str), Break }, Lexicon, MAX_WORD_CHARS: usize = 8}`
  - `Lexicon::new(impl IntoIterator<Item = (String, f32)>) -> Lexicon`（文本级对数概率；同文本重复取后者）
  - `Lexicon::from_weights(&[VocabEntry]) -> Lexicon`（文本的概率 = Σ 权重(0 按 1) / 总和）
  - `Lexicon::from_counts(&[VocabEntry], &HashMap<String, u64>, kappa: f32) -> Lexicon`（`c_eff(文本) = 计数 + κ·Σ权重/平均权重`）
  - `Lexicon::id_of(&self, &str) -> Option<u32>`；`text_of(&self, u32) -> Option<&str>`；`len(&self)`；`is_empty(&self)`
  - `Lexicon::segment<'a>(&self, &'a str) -> Vec<Token<'a>>`：只有单字本身在词表里的字才算「认识」；不认识的字是 `Break`，连续的 `Break` 合并成一个；认识的连续段内做 Viterbi，每个起点最多看以该字开头的最长词那么多字。

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/segment.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn lexicon() -> Lexicon {
        Lexicon::new(
            [
                ("我", -3.0),
                ("们", -4.0),
                ("我们", -2.0),
                ("是", -2.5),
                ("学", -4.0),
                ("生", -4.5),
                ("学生", -3.0),
                ("学生会", -6.0),
                ("会", -3.5),
                ("长江大桥", -5.0), // 「长」没有单字条目：这个词永远切不出来
            ]
            .map(|(t, p)| (t.to_string(), p)),
        )
    }

    fn words<'a>(tokens: &[Token<'a>]) -> Vec<&'a str> {
        tokens
            .iter()
            .map(|t| match t {
                Token::Word(w) => *w,
                Token::Break => "|",
            })
            .collect()
    }

    #[test]
    fn picks_the_most_probable_path() {
        let lex = lexicon();
        assert_eq!(words(&lex.segment("我们是学生")), vec!["我们", "是", "学生"]);
        assert_eq!(words(&lex.segment("我们是学生会")), vec!["我们", "是", "学生会"]);
        assert_eq!(words(&lex.segment("学生学生")), vec!["学生", "学生"]);
    }

    #[test]
    fn unknown_chars_break_the_sentence() {
        let lex = lexicon();
        assert_eq!(words(&lex.segment("我们，是学生")), vec!["我们", "|", "是", "学生"]);
        assert_eq!(words(&lex.segment("我们X，是")), vec!["我们", "|", "是"]);
        assert_eq!(words(&lex.segment("，。")), vec!["|"]);
        assert!(lex.segment("").is_empty());
        assert_eq!(words(&lex.segment("长江大桥")), vec!["|"]);
    }

    #[test]
    fn ids_are_stable_and_texts_resolve() {
        let lex = lexicon();
        assert_eq!(lex.len(), 10);
        let id = lex.id_of("学生").unwrap();
        assert_eq!(lex.text_of(id), Some("学生"));
        assert_eq!(lex.id_of("不在"), None);
        assert_eq!(lex.text_of(99), None);
    }

    fn entry(text: &str, pinyin: &str, weight: u32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior: 1.0,
            flags: 0,
        }
    }

    #[test]
    fn from_weights_sums_readings_of_one_text() {
        let vocab = vec![
            entry("长", "chang", 30),
            entry("长", "zhang", 30),
            entry("大", "da", 40),
            entry("零", "ling", 0),
        ];
        let lex = Lexicon::from_weights(&vocab);
        assert_eq!(lex.len(), 3);
        let chang = lex.logp("长").unwrap();
        let da = lex.logp("大").unwrap();
        assert!((chang - (60.0_f32 / 101.0).ln()).abs() < 1e-5);
        assert!((da - (40.0_f32 / 101.0).ln()).abs() < 1e-5);
        assert!((lex.logp("零").unwrap() - (1.0_f32 / 101.0).ln()).abs() < 1e-5);
    }

    #[test]
    fn from_counts_adds_pseudo_counts() {
        let vocab = vec![entry("好", "hao", 100), entry("的", "de", 300)];
        let mut counts = HashMap::default();
        counts.insert("好".to_string(), 10u64);
        // 平均权重 200：好 = 10 + 1·100/200 = 10.5；的 = 0 + 1·300/200 = 1.5
        let lex = Lexicon::from_counts(&vocab, &counts, 1.0);
        assert!((lex.logp("好").unwrap() - (10.5_f32 / 12.0).ln()).abs() < 1e-5);
        assert!((lex.logp("的").unwrap() - (1.5_f32 / 12.0).ln()).abs() < 1e-5);
    }
}
```

（测试用到 `Lexicon::logp(&self, &str) -> Option<f32>`，一并实现。）

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build segment`
Expected: 编译失败。

- [ ] **Step 3: 实现**

```rust
//! 一元最大概率切词：词表给每个文本一个对数概率，Viterbi 选总分最高的切分。
//! 单字不在词表里的字是边界（`Token::Break`），二元不跨越它。
use foldhash::HashMap;

use crate::vocab::VocabEntry;

pub const MAX_WORD_CHARS: usize = 8;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Token<'a> {
    Word(&'a str),
    Break,
}

pub struct Lexicon {
    /// 文本 → (id, 对数概率)。
    words: HashMap<Box<str>, (u32, f32)>,
    texts: Vec<Box<str>>,
    /// 以该字开头的最长词的字数；只收单字本身在词表里的字。
    max_len: HashMap<char, u8>,
}

impl Lexicon {
    pub fn new(words: impl IntoIterator<Item = (String, f32)>) -> Lexicon {
        let mut map: HashMap<Box<str>, (u32, f32)> = HashMap::default();
        let mut texts: Vec<Box<str>> = Vec::new();
        for (text, logp) in words {
            match map.get_mut(text.as_str()) {
                Some(slot) => slot.1 = logp,
                None => {
                    let id = texts.len() as u32;
                    texts.push(text.clone().into_boxed_str());
                    map.insert(text.into_boxed_str(), (id, logp));
                }
            }
        }
        let mut max_len: HashMap<char, u8> = HashMap::default();
        for text in &texts {
            let mut chars = text.chars();
            if let (Some(first), None) = (chars.next(), chars.next()) {
                max_len.insert(first, 1);
            }
        }
        for text in &texts {
            let count = text.chars().count().min(MAX_WORD_CHARS) as u8;
            if let Some(first) = text.chars().next()
                && let Some(len) = max_len.get_mut(&first)
            {
                *len = (*len).max(count);
            }
        }
        Lexicon {
            words: map,
            texts,
            max_len,
        }
    }

    /// 文本的概率 = 该文本所有读音权重之和（0 按 1）/ 全表权重之和。
    pub fn from_weights(vocab: &[VocabEntry]) -> Lexicon {
        let sums = weight_sums(vocab);
        let total: f64 = sums.values().sum();
        Lexicon::new(
            sums.into_iter()
                .map(|(text, sum)| (text, (sum / total).ln() as f32)),
        )
    }

    /// `c_eff(文本) = 语料计数 + κ·Σ权重/平均权重`，平均权重按 vocab 条目算。
    pub fn from_counts(vocab: &[VocabEntry], counts: &HashMap<String, u64>, kappa: f32) -> Lexicon {
        let mean = vocab.iter().map(|e| f64::from(e.weight)).sum::<f64>() / vocab.len().max(1) as f64;
        let sums = weight_sums(vocab);
        let effective: Vec<(String, f64)> = sums
            .into_iter()
            .map(|(text, sum)| {
                let count = counts.get(&text).copied().unwrap_or(0) as f64;
                let pseudo = f64::from(kappa) * sum / mean.max(1.0);
                (text, count + pseudo)
            })
            .collect();
        let total: f64 = effective.iter().map(|(_, c)| c).sum();
        Lexicon::new(
            effective
                .into_iter()
                .map(|(text, c)| (text, (c / total).ln() as f32)),
        )
    }

    pub fn id_of(&self, text: &str) -> Option<u32> {
        self.words.get(text).map(|(id, _)| *id)
    }

    pub fn logp(&self, text: &str) -> Option<f32> {
        self.words.get(text).map(|(_, logp)| *logp)
    }

    pub fn text_of(&self, id: u32) -> Option<&str> {
        self.texts.get(id as usize).map(|t| &**t)
    }

    pub fn len(&self) -> usize {
        self.texts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.texts.is_empty()
    }

    pub fn segment<'a>(&self, sentence: &'a str) -> Vec<Token<'a>> {
        let mut out = Vec::new();
        let mut run_start: Option<usize> = None;
        for (offset, ch) in sentence.char_indices() {
            if self.max_len.contains_key(&ch) {
                run_start.get_or_insert(offset);
                continue;
            }
            if let Some(start) = run_start.take() {
                self.segment_run(&sentence[start..offset], &mut out);
            }
            if !matches!(out.last(), Some(Token::Break)) {
                out.push(Token::Break);
            }
        }
        if let Some(start) = run_start {
            self.segment_run(&sentence[start..], &mut out);
        }
        out
    }

    /// `run` 里每个字都有单字条目，所以 Viterbi 总能走到末尾。
    fn segment_run<'a>(&self, run: &'a str, out: &mut Vec<Token<'a>>) {
        let bounds: Vec<usize> = run
            .char_indices()
            .map(|(i, _)| i)
            .chain(std::iter::once(run.len()))
            .collect();
        let chars: Vec<char> = run.chars().collect();
        let n = chars.len();
        let mut best: Vec<(f32, usize)> = vec![(f32::NEG_INFINITY, 0); n + 1];
        best[0] = (0.0, 0);
        for i in 0..n {
            let (score, _) = best[i];
            if score == f32::NEG_INFINITY {
                continue;
            }
            let reach = usize::from(self.max_len.get(&chars[i]).copied().unwrap_or(1)).min(n - i);
            for len in 1..=reach {
                let piece = &run[bounds[i]..bounds[i + len]];
                if let Some(&(_, logp)) = self.words.get(piece) {
                    let candidate = score + logp;
                    if candidate > best[i + len].0 {
                        best[i + len] = (candidate, i);
                    }
                }
            }
        }
        let mut pieces = Vec::new();
        let mut end = n;
        while end > 0 {
            let start = best[end].1;
            if start >= end {
                break;
            }
            pieces.push(Token::Word(&run[bounds[start]..bounds[end]]));
            end = start;
        }
        pieces.reverse();
        out.extend(pieces);
    }
}

/// 同文本各读音的权重之和（0 按 1）。
fn weight_sums(vocab: &[VocabEntry]) -> HashMap<String, f64> {
    let mut sums: HashMap<String, f64> = HashMap::default();
    for entry in vocab {
        *sums.entry(entry.text.clone()).or_insert(0.0) += f64::from(entry.weight.max(1));
    }
    sums
}
```

（`from_weights` 测试里的总和：30+30+40+1 = 101。`HashMap` 迭代顺序不定，所以 `Lexicon::new` 的 id 只在同一次运行内稳定，`count` 输出用文本不用 id。）

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lx-build segment && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 5: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): 词表与一元最大概率切词"
```

---

### Task 11: `counts.rs` 与 `count` 子命令（两遍、分块并行）

**Files:**
- Create: `tools/lx-build/src/counts.rs`
- Create: `tools/lx-build/src/commands/count.rs`
- Modify: `tools/lx-build/src/main.rs`、`tools/lx-build/src/commands/mod.rs`
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: `segment::{Lexicon, Token}`、`vocab::read_vocab`、`rayon::prelude::*`。
- Produces:
  - `counts::{START: &str = "<s>", Counts { unigram: HashMap<u32, u64>, bigram: HashMap<(u32, u32), u32>, start: HashMap<u32, u32>, sentences: u64, tokens: u64, breaks: u64 }}`
  - `Counts::add_sentence(&mut self, &Lexicon, &str, with_bigram: bool)`；`Counts::merge(self, Counts) -> Counts`
  - `counts::{write_unigram(&Path, &Lexicon, &Counts) -> Result<()>, write_bigram(&Path, &Lexicon, &Counts, min: u32) -> Result<()>, read_unigram(&Path) -> Result<HashMap<String, u64>>, for_each_bigram(&Path, impl FnMut(&str, &str, u32) -> Result<()>) -> Result<()>}`
  - `unigram.tsv`：`文本 \t 次数`，按次数降序、同次数按文本；`bigram.tsv`：`前词 \t 后词 \t 次数`，`<s>` 行在前（次数降序、文本），再按前词文本、次数降序、后词文本；只写次数 ≥ `min` 的对（拆分只会让次数变小，所以预剪不改变最终结果）。排序只用文本与次数，不用 id：文本 id 随哈希表迭代顺序变，而输出必须逐字节可复现（`pack` 的构建 id 由这些文件的字节决定）。
  - 二进制 `lx-build count --vocab <vocab.tsv> --corpus <txt>... --out <dir> [--passes 2] [--kappa 1] [--min-bigram 3] [--chunk-lines 200000]`

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/counts.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    fn lexicon() -> Lexicon {
        Lexicon::new(
            [("你", -4.0), ("好", -4.0), ("你好", -2.0), ("的", -1.0), ("了", -1.5), ("长大", -3.0)]
                .map(|(t, p)| (t.to_string(), p)),
        )
    }

    fn id(lex: &Lexicon, text: &str) -> u32 {
        lex.id_of(text).unwrap()
    }

    #[test]
    fn counts_unigram_bigram_and_start() {
        let lex = lexicon();
        let mut counts = Counts::default();
        counts.add_sentence(&lex, "你好的", true);
        counts.add_sentence(&lex, "你好的", true);
        counts.add_sentence(&lex, "，长大了，你好", true);
        counts.add_sentence(&lex, "", true);
        assert_eq!(counts.sentences, 3);
        assert_eq!(counts.tokens, 7);
        assert_eq!(counts.breaks, 1); // 句首的逗号不算断开
        assert_eq!(counts.unigram[&id(&lex, "你好")], 3);
        assert_eq!(counts.unigram[&id(&lex, "的")], 2);
        assert_eq!(counts.bigram[&(id(&lex, "你好"), id(&lex, "的"))], 2);
        assert_eq!(counts.bigram[&(id(&lex, "长大"), id(&lex, "了"))], 1);
        assert_eq!(counts.bigram.get(&(id(&lex, "了"), id(&lex, "你好"))), None); // 不跨 Break
        assert_eq!(counts.start[&id(&lex, "你好")], 2);
        assert_eq!(counts.start[&id(&lex, "长大")], 1);
    }

    #[test]
    fn without_bigram_only_unigram_is_counted() {
        let lex = lexicon();
        let mut counts = Counts::default();
        counts.add_sentence(&lex, "你好的", false);
        assert_eq!(counts.unigram.len(), 2);
        assert!(counts.bigram.is_empty());
        assert!(counts.start.is_empty());
    }

    #[test]
    fn merge_adds_everything() {
        let lex = lexicon();
        let mut a = Counts::default();
        a.add_sentence(&lex, "你好的", true);
        let mut b = Counts::default();
        b.add_sentence(&lex, "你好的", true);
        let merged = a.merge(b);
        assert_eq!(merged.sentences, 2);
        assert_eq!(merged.unigram[&id(&lex, "你好")], 2);
        assert_eq!(merged.bigram[&(id(&lex, "你好"), id(&lex, "的"))], 2);
        assert_eq!(merged.start[&id(&lex, "你好")], 2);
    }

    #[test]
    fn tsv_round_trip_with_min_and_order() {
        let lex = lexicon();
        let mut counts = Counts::default();
        for _ in 0..3 {
            counts.add_sentence(&lex, "你好的", true);
        }
        counts.add_sentence(&lex, "长大了", true);
        let dir = tempfile::tempdir().unwrap();
        let uni = dir.path().join("unigram.tsv");
        let bi = dir.path().join("bigram.tsv");
        write_unigram(&uni, &lex, &counts).unwrap();
        write_bigram(&bi, &lex, &counts, 2).unwrap();
        let text = std::fs::read_to_string(&uni).unwrap();
        // 同次数按文本字节序：你 (U+4F60) < 的 (U+7684)；顺序不依赖 id。
        assert!(text.starts_with("你好\t3\n的\t3\n"), "{text}");
        assert!(text.contains("长大\t1\n"));
        let read = read_unigram(&uni).unwrap();
        assert_eq!(read["你好"], 3);
        let text = std::fs::read_to_string(&bi).unwrap();
        assert_eq!(text, "<s>\t你好\t3\n你好\t的\t3\n"); // 长大→了 只有 1 次，被 min 2 挡住
        let mut rows = Vec::new();
        for_each_bigram(&bi, |prev, next, count| {
            rows.push((prev.to_string(), next.to_string(), count));
            Ok(())
        })
        .unwrap();
        assert_eq!(rows[0], (START.to_string(), "你好".to_string(), 3));
        assert_eq!(rows.len(), 2);
    }

    #[test]
    fn bad_count_files_are_parse_errors() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("u.tsv");
        std::fs::write(&path, "你好\tx\n").unwrap();
        assert!(matches!(read_unigram(&path), Err(Error::Parse { line: 1, .. })));
        std::fs::write(&path, "你好\n").unwrap();
        assert!(matches!(
            for_each_bigram(&path, |_, _, _| Ok(())),
            Err(Error::Parse { line: 1, .. })
        ));
    }
}
```

`tools/lx-build/tests/cli.rs` 加（后面的 `keys`、`pack` 测试复用这两个 helper）：

```rust
/// 自造的小词库（计划 1 的三列格式）→ vocab.tsv，返回 vocab 路径。
fn tiny_vocab(dir: &std::path::Path) -> PathBuf {
    let tsv = dir.join("tiny.tsv");
    std::fs::write(
        &tsv,
        "你\tni\t100\n好\thao\t100\n你好\tni hao\t500\n的\tde\t900\n了\tle\t800\n长\tchang\t50\n长\tzhang\t50\n大\tda\t100\n长大\tzhang da\t300\n",
    )
    .unwrap();
    let vocab = dir.join("vocab.tsv");
    let output = lx_build(&["import-tsv", "--input", tsv.to_str().unwrap(), "--out", vocab.to_str().unwrap()]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    vocab
}

fn tiny_corpus(dir: &std::path::Path) -> PathBuf {
    let corpus = dir.join("corpus.txt");
    std::fs::write(&corpus, "你好的\n你好的\n长大了，你好\n").unwrap();
    corpus
}

#[test]
fn count_writes_unigram_and_bigram_tsv() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let corpus = tiny_corpus(dir.path());
    let out = dir.path().join("counts");
    let output = lx_build(&[
        "count",
        "--vocab",
        vocab.to_str().unwrap(),
        "--corpus",
        corpus.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
        "--min-bigram",
        "1",
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let uni = std::fs::read_to_string(out.join("unigram.tsv")).unwrap();
    assert!(uni.contains("你好\t3\n"), "{uni}");
    assert!(uni.contains("长大\t1\n"), "{uni}");
    let bi = std::fs::read_to_string(out.join("bigram.tsv")).unwrap();
    assert!(bi.contains("<s>\t你好\t2\n"), "{bi}");
    assert!(bi.contains("你好\t的\t2\n"), "{bi}");
    assert!(bi.contains("长大\t了\t1\n"), "{bi}");
    let text = stdout(&output);
    assert!(text.contains("pass 2"), "{text}");
    assert!(text.contains("sentences: 3"), "{text}");
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 3: 实现 counts.rs**

```rust
//! 语料计数：文本 id 上的一元、二元、句首；可合并；TSV 读写。
use std::io::{BufRead, BufReader};
use std::path::Path;

use foldhash::HashMap;

use crate::error::{Error, Result, io_error, parse_error, read_to_string, write_bytes};
use crate::segment::{Lexicon, Token};

pub const START: &str = "<s>";

#[derive(Default)]
pub struct Counts {
    pub unigram: HashMap<u32, u64>,
    pub bigram: HashMap<(u32, u32), u32>,
    pub start: HashMap<u32, u32>,
    pub sentences: u64,
    pub tokens: u64,
    pub breaks: u64,
}

impl Counts {
    /// 切词后计数。第一个词是句首后继；`Break` 断开二元但不算新句首。
    pub fn add_sentence(&mut self, lexicon: &Lexicon, sentence: &str, with_bigram: bool) {
        let mut prev: Option<u32> = None;
        let mut at_start = true;
        let mut any = false;
        for token in lexicon.segment(sentence) {
            match token {
                Token::Break => {
                    if any {
                        self.breaks += 1;
                    }
                    prev = None;
                }
                Token::Word(word) => {
                    let Some(id) = lexicon.id_of(word) else {
                        continue;
                    };
                    any = true;
                    self.tokens += 1;
                    *self.unigram.entry(id).or_insert(0) += 1;
                    if with_bigram {
                        if at_start {
                            *self.start.entry(id).or_insert(0) += 1;
                        } else if let Some(prev) = prev {
                            *self.bigram.entry((prev, id)).or_insert(0) += 1;
                        }
                    }
                    at_start = false;
                    prev = Some(id);
                }
            }
        }
        if any {
            self.sentences += 1;
        }
    }

    pub fn merge(mut self, other: Counts) -> Counts {
        for (id, count) in other.unigram {
            *self.unigram.entry(id).or_insert(0) += count;
        }
        for (pair, count) in other.bigram {
            *self.bigram.entry(pair).or_insert(0) += count;
        }
        for (id, count) in other.start {
            *self.start.entry(id).or_insert(0) += count;
        }
        self.sentences += other.sentences;
        self.tokens += other.tokens;
        self.breaks += other.breaks;
        self
    }
}

/// 输出顺序只看文本与次数，不看 id：id 随哈希表迭代顺序变，文件必须逐字节可复现。
pub fn write_unigram(path: &Path, lexicon: &Lexicon, counts: &Counts) -> Result<()> {
    let mut rows: Vec<(&str, u64)> = counts
        .unigram
        .iter()
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?, c)))
        .collect();
    rows.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let mut out = String::new();
    for (text, count) in rows {
        out.push_str(&format!("{text}\t{count}\n"));
    }
    write_bytes(path, out.as_bytes())
}

pub fn write_bigram(path: &Path, lexicon: &Lexicon, counts: &Counts, min: u32) -> Result<()> {
    let mut out = String::new();
    let mut start: Vec<(&str, u32)> = counts
        .start
        .iter()
        .filter(|(_, &c)| c >= min)
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?, c)))
        .collect();
    start.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    for (text, count) in start {
        out.push_str(&format!("{START}\t{text}\t{count}\n"));
    }
    let mut rows: Vec<(&str, &str, u32)> = counts
        .bigram
        .iter()
        .filter(|(_, &c)| c >= min)
        .filter_map(|(&(prev, next), &c)| Some((lexicon.text_of(prev)?, lexicon.text_of(next)?, c)))
        .collect();
    rows.sort_by(|a, b| a.0.cmp(b.0).then(b.2.cmp(&a.2)).then(a.1.cmp(b.1)));
    for (prev, next, count) in rows {
        out.push_str(&format!("{prev}\t{next}\t{count}\n"));
    }
    write_bytes(path, out.as_bytes())
}

pub fn read_unigram(path: &Path) -> Result<HashMap<String, u64>> {
    let src = read_to_string(path)?;
    let mut map = HashMap::default();
    for (index, line) in src.lines().enumerate() {
        if line.is_empty() {
            continue;
        }
        let (text, count) = line
            .split_once('\t')
            .ok_or_else(|| parse_error(path, index + 1, "expected `text<TAB>count`"))?;
        let count: u64 = count
            .parse()
            .map_err(|_| parse_error(path, index + 1, format!("bad count `{count}`")))?;
        map.insert(text.to_string(), count);
    }
    Ok(map)
}

/// 流式读 bigram.tsv；文件可能上 GB，不整体读进内存。
pub fn for_each_bigram(path: &Path, mut f: impl FnMut(&str, &str, u32) -> Result<()>) -> Result<()> {
    let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    for (index, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| io_error(path, e))?;
        if line.is_empty() {
            continue;
        }
        let mut cols = line.split('\t');
        let (Some(prev), Some(next), Some(count)) = (cols.next(), cols.next(), cols.next()) else {
            return Err(parse_error(path, index + 1, "expected `prev<TAB>next<TAB>count`"));
        };
        let count: u32 = count
            .parse()
            .map_err(|_| parse_error(path, index + 1, format!("bad count `{count}`")))?;
        f(prev, next, count)?;
    }
    Ok(())
}
```

（测试模块用到 `Error`，import 写成 `use crate::error::{Error, Result, io_error, parse_error, read_to_string, write_bytes};`。）

- [ ] **Step 4: 实现 count 命令**

`tools/lx-build/src/commands/count.rs`：

```rust
//! `count`：两遍一元最大概率切词统计。第一遍用权重先验切，第二遍用第一遍的一元计数切。
//! 语料按行分块，块内 rayon 并行、块间顺序合并，内存峰值 = 全局表 + 一块的局部表。
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};

use foldhash::HashMap;
use rayon::prelude::*;

use crate::counts::{Counts, write_bigram, write_unigram};
use crate::error::{Result, io_error};
use crate::segment::Lexicon;
use crate::vocab::read_vocab;

pub struct Options {
    pub vocab: PathBuf,
    pub corpora: Vec<PathBuf>,
    pub out: PathBuf,
    pub passes: usize,
    pub kappa: f32,
    pub min_bigram: u32,
    pub chunk_lines: usize,
}

pub fn run(options: &Options) -> Result<()> {
    let vocab = read_vocab(&options.vocab)?;
    let passes = options.passes.max(1);
    let mut lexicon = Lexicon::from_weights(&vocab);
    let mut counts = Counts::default();
    for pass in 1..=passes {
        let with_bigram = pass == passes;
        counts = run_pass(&lexicon, &options.corpora, with_bigram, options.chunk_lines)?;
        println!(
            "pass {pass}: sentences: {}, tokens: {}, breaks: {}, unigram types: {}",
            counts.sentences,
            counts.tokens,
            counts.breaks,
            counts.unigram.len()
        );
        if pass < passes {
            lexicon = Lexicon::from_counts(&vocab, &text_counts(&lexicon, &counts), options.kappa);
        }
    }
    write_unigram(&options.out.join("unigram.tsv"), &lexicon, &counts)?;
    write_bigram(&options.out.join("bigram.tsv"), &lexicon, &counts, options.min_bigram)?;
    println!(
        "wrote {} unigram rows and {} bigram pairs (>= {}) to {}",
        counts.unigram.len(),
        counts.bigram.values().filter(|&&c| c >= options.min_bigram).count(),
        options.min_bigram,
        options.out.display()
    );
    Ok(())
}

fn text_counts(lexicon: &Lexicon, counts: &Counts) -> HashMap<String, u64> {
    counts
        .unigram
        .iter()
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?.to_string(), c)))
        .collect()
}

fn run_pass(lexicon: &Lexicon, corpora: &[PathBuf], with_bigram: bool, chunk_lines: usize) -> Result<Counts> {
    let mut total = Counts::default();
    for path in corpora {
        let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
        let mut reader = BufReader::new(file).lines();
        loop {
            let mut chunk = Vec::with_capacity(chunk_lines.max(1));
            for line in reader.by_ref().take(chunk_lines.max(1)) {
                chunk.push(line.map_err(|e| io_error(path, e))?);
            }
            if chunk.is_empty() {
                break;
            }
            let part = count_chunk(lexicon, &chunk, with_bigram);
            total = total.merge(part);
            eprintln!("{}: {} sentences so far", path.display(), total.sentences);
        }
    }
    Ok(total)
}

fn count_chunk(lexicon: &Lexicon, chunk: &[String], with_bigram: bool) -> Counts {
    chunk
        .par_iter()
        .fold(Counts::default, |mut counts, line| {
            counts.add_sentence(lexicon, line, with_bigram);
            counts
        })
        .reduce(Counts::default, Counts::merge)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chunk_counting_matches_sequential() {
        let lexicon = Lexicon::new([("你好", -1.0), ("的", -1.0)].map(|(t, p)| (t.to_string(), p)));
        let lines: Vec<String> = (0..1000).map(|_| "你好的".to_string()).collect();
        let parallel = count_chunk(&lexicon, &lines, true);
        let mut sequential = Counts::default();
        for line in &lines {
            sequential.add_sentence(&lexicon, line, true);
        }
        assert_eq!(parallel.sentences, sequential.sentences);
        assert_eq!(parallel.unigram, sequential.unigram);
        assert_eq!(parallel.bigram, sequential.bigram);
        assert_eq!(parallel.start, sequential.start);
    }

    #[test]
    fn run_pass_reads_all_files_in_chunks() {
        let dir = tempfile::tempdir().unwrap();
        let a = dir.path().join("a.txt");
        let b = dir.path().join("b.txt");
        std::fs::write(&a, "你好的\n你好的\n你好的\n").unwrap();
        std::fs::write(&b, "你好\n").unwrap();
        let lexicon = Lexicon::new([("你好", -1.0), ("的", -1.0)].map(|(t, p)| (t.to_string(), p)));
        let counts = run_pass(&lexicon, &[a, b], true, 2).unwrap();
        assert_eq!(counts.sentences, 4);
        assert_eq!(counts.unigram[&lexicon.id_of("你好").unwrap()], 4);
        assert_eq!(counts.bigram[&(lexicon.id_of("你好").unwrap(), lexicon.id_of("的").unwrap())], 3);
    }
}
```

（`use crate::vocab::read_vocab;` 即可，`VocabEntry` 不用导入。）

`main.rs` 加 `mod counts;` 与：

```rust
    /// 语料统计：两遍一元最大概率切词 → unigram.tsv / bigram.tsv
    Count {
        #[arg(long)]
        vocab: PathBuf,
        #[arg(long = "corpus", required = true)]
        corpora: Vec<PathBuf>,
        #[arg(long)]
        out: PathBuf,
        #[arg(long, default_value_t = 2)]
        passes: usize,
        #[arg(long, default_value_t = 1.0)]
        kappa: f32,
        #[arg(long, default_value_t = 3)]
        min_bigram: u32,
        #[arg(long, default_value_t = 200_000)]
        chunk_lines: usize,
    },
```

分发到 `commands::count::run(&commands::count::Options { ... })`。

- [ ] **Step 5: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 6: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): count 两遍切词统计，分块并行"
```

---

### Task 12: `keys`：给留出集生成全拼与小鹤按键

**Files:**
- Create: `tools/lx-build/src/commands/keys.rs`
- Modify: `tools/lx-build/src/main.rs`、`tools/lx-build/src/commands/mod.rs`
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: `segment::{Lexicon, Token}`、`counts::read_unigram`、`vocab::read_vocab`、`lingxi_pinyin::{syllable, shuangpin::xiaohe::XIAOHE}`、Task 5 的 `Scheme::encode`。
- Produces:
  - `commands::keys::{Options { vocab, unigram: Option<PathBuf>, kappa, input, out }, run(&Options) -> Result<()>, best_readings(&[VocabEntry]) -> HashMap<String, Vec<u16>>, keys_for(&Lexicon, &HashMap<String, Vec<u16>>, &str) -> Option<(String, String)>}`
  - 输入每行第一列是句子（其余列忽略）；输出三列 `句子 \t 全拼按键 \t 小鹤按键`；含 `Break`（切不开或有不认识的字）的句子丢弃并计数。多音字词取先验最高的读音（并列取文件里先出现的）。
  - 二进制 `lx-build keys --vocab <vocab.tsv> [--unigram <unigram.tsv>] [--kappa 1] --input <txt|tsv> --out <tsv>`

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/commands/keys.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use crate::vocab::VocabEntry;

    fn entry(text: &str, pinyin: &str, prior: f32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight: 100,
            prior,
            flags: 0,
        }
    }

    #[test]
    fn best_reading_is_the_highest_prior_first_seen() {
        let vocab = vec![
            entry("长", "chang", 0.5),
            entry("长", "zhang", 0.5),
            entry("的", "di", 0.1),
            entry("的", "de", 0.9),
            entry("你好", "ni hao", 1.0),
        ];
        let best = best_readings(&vocab);
        assert_eq!(best["长"], crate::reading::syllable_ids("chang").unwrap());
        assert_eq!(best["的"], crate::reading::syllable_ids("de").unwrap());
        let lexicon = Lexicon::from_weights(&vocab);
        assert_eq!(
            keys_for(&lexicon, &best, "你好的"),
            Some(("nihaode".to_string(), "nihcde".to_string()))
        );
        assert_eq!(
            keys_for(&lexicon, &best, "长的"),
            Some(("changde".to_string(), "ihde".to_string()))
        );
        assert_eq!(keys_for(&lexicon, &best, "你好，的"), None);
        assert_eq!(keys_for(&lexicon, &best, "X"), None);
        assert_eq!(keys_for(&lexicon, &best, ""), None);
    }
}
```

`tools/lx-build/tests/cli.rs` 加：

```rust
#[test]
fn keys_adds_quanpin_and_xiaohe_columns() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let input = dir.path().join("heldout.txt");
    std::fs::write(&input, "你好的\nX\n你好，的\n长大了\textra\n").unwrap();
    let out = dir.path().join("heldout.tsv");
    let output = lx_build(&[
        "keys",
        "--vocab",
        vocab.to_str().unwrap(),
        "--input",
        input.to_str().unwrap(),
        "--out",
        out.to_str().unwrap(),
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let text = std::fs::read_to_string(&out).unwrap();
    assert_eq!(text, "你好的\tnihaode\tnihcde\n长大了\tzhangdale\tvhdale\n");
    assert!(stdout(&output).contains("kept: 2, dropped: 2"), "{}", stdout(&output));
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build keys`
Expected: 编译失败。

- [ ] **Step 3: 实现**

```rust
//! `keys`：留出集句子 → 全拼按键与小鹤按键。同一切词器、读音先验最高的读音。
use std::path::PathBuf;

use foldhash::HashMap;
use lingxi_pinyin::shuangpin::xiaohe::XIAOHE;
use lingxi_pinyin::syllable;

use crate::counts::read_unigram;
use crate::error::{Result, read_to_string, write_bytes};
use crate::segment::{Lexicon, Token};
use crate::vocab::{VocabEntry, read_vocab};

pub struct Options {
    pub vocab: PathBuf,
    pub unigram: Option<PathBuf>,
    pub kappa: f32,
    pub input: PathBuf,
    pub out: PathBuf,
}

/// 每个文本先验最高的读音；并列取先出现的。
pub fn best_readings(vocab: &[VocabEntry]) -> HashMap<String, Vec<u16>> {
    let mut best: HashMap<String, (f32, Vec<u16>)> = HashMap::default();
    for entry in vocab {
        match best.get(&entry.text) {
            Some((prior, _)) if *prior >= entry.prior => {}
            _ => {
                best.insert(entry.text.clone(), (entry.prior, entry.syllables.clone()));
            }
        }
    }
    best.into_iter().map(|(t, (_, ids))| (t, ids)).collect()
}

/// 句子 → (全拼按键, 小鹤按键)；切不开（含 Break）或为空返回 None。
pub fn keys_for(lexicon: &Lexicon, best: &HashMap<String, Vec<u16>>, sentence: &str) -> Option<(String, String)> {
    let tokens = lexicon.segment(sentence);
    if tokens.is_empty() {
        return None;
    }
    let mut quanpin = String::new();
    let mut xiaohe = String::new();
    for token in tokens {
        let Token::Word(word) = token else {
            return None;
        };
        for &id in best.get(word)? {
            quanpin.push_str(syllable(id)?);
            let pair = XIAOHE.encode(id)?;
            xiaohe.push(char::from(pair[0]));
            xiaohe.push(char::from(pair[1]));
        }
    }
    Some((quanpin, xiaohe))
}

pub fn run(options: &Options) -> Result<()> {
    let vocab = read_vocab(&options.vocab)?;
    let lexicon = match &options.unigram {
        Some(path) => Lexicon::from_counts(&vocab, &read_unigram(path)?, options.kappa),
        None => Lexicon::from_weights(&vocab),
    };
    let best = best_readings(&vocab);
    let (mut kept, mut dropped) = (0usize, 0usize);
    let mut out = String::new();
    for line in read_to_string(&options.input)?.lines() {
        let sentence = line.split('\t').next().unwrap_or("").trim();
        if sentence.is_empty() {
            continue;
        }
        match keys_for(&lexicon, &best, sentence) {
            Some((quanpin, xiaohe)) => {
                kept += 1;
                out.push_str(&format!("{sentence}\t{quanpin}\t{xiaohe}\n"));
            }
            None => dropped += 1,
        }
    }
    write_bytes(&options.out, out.as_bytes())?;
    println!("kept: {kept}, dropped: {dropped}, wrote {}", options.out.display());
    Ok(())
}
```

`main.rs` 加：

```rust
    /// 留出集加两列：全拼按键、小鹤按键
    Keys {
        #[arg(long)]
        vocab: PathBuf,
        #[arg(long)]
        unigram: Option<PathBuf>,
        #[arg(long, default_value_t = 1.0)]
        kappa: f32,
        #[arg(long)]
        input: PathBuf,
        #[arg(long)]
        out: PathBuf,
    },
```

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。`长大了` 的小鹤：zhang → `vh`，da → `da`，le → `le`。

- [ ] **Step 5: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): keys 为留出集生成全拼与小鹤按键"
```

---
### Task 13: `score.rs`：先验拆分、伪计数融合、多音阈值与裁剪

**Files:**
- Create: `tools/lx-build/src/score.rs`
- Modify: `tools/lx-build/src/main.rs`（`mod score;`）

**Interfaces:**
- Consumes: `vocab::VocabEntry`、`lingxi_dict::{ScoredEntry, FLAG_AMBIGUOUS}`。
- Produces:
  - `score::{ScoreParams { kappa: f32, ambiguous_min_count: u64, max_entries: usize }, ScoreStats { input, dropped_ambiguous, pruned, kept, zero_count, total_c_eff: f64 }, Scored { entries: Vec<ScoredEntry>, priors: HashMap<(String, Vec<u16>), f32>, stats: ScoreStats }, score(Vec<VocabEntry>, &HashMap<String, u64>, &ScoreParams) -> Scored}`
  - 规则（spec §9.2）：`c_eff = c(文本)·先验 + κ·weight/mean_weight`；`AMBIGUOUS` 且 `c(文本) < ambiguous_min_count` 的条目丢弃；1–2 字词全留，≥ 3 字按 `c_eff` 降序保留到总数 ≤ `max_entries`；`logp = ln(c_eff / Σc_eff)`（Σ 只算保留的）。

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/score.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_dict::{FLAG_AMBIGUOUS, FLAG_INFERRED};

    fn entry(text: &str, pinyin: &str, weight: u32, prior: f32, flags: u8) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior,
            flags,
        }
    }

    fn counts(pairs: &[(&str, u64)]) -> HashMap<String, u64> {
        pairs.iter().map(|(t, c)| (t.to_string(), *c)).collect()
    }

    fn params() -> ScoreParams {
        ScoreParams {
            kappa: 1.0,
            ambiguous_min_count: 5,
            max_entries: 1000,
        }
    }

    fn logp_of(scored: &Scored, text: &str, pinyin: &str) -> f32 {
        let ids = crate::reading::syllable_ids(pinyin).unwrap();
        scored
            .entries
            .iter()
            .find(|e| e.text == text && e.syllables == ids)
            .map(|e| e.logp)
            .unwrap_or_else(|| panic!("{text} {pinyin}"))
    }

    #[test]
    fn splits_counts_by_prior_and_adds_pseudo_counts() {
        // 平均权重 = (900 + 100 + 200) / 3 = 400
        let vocab = vec![
            entry("的", "de", 900, 0.9, 0),
            entry("的", "di", 100, 0.1, 0),
            entry("好", "hao", 200, 1.0, 0),
        ];
        let scored = score(vocab, &counts(&[("的", 1000)]), &params());
        // 的 de: 900 + 900/400 = 902.25；的 di: 100 + 0.25 = 100.25；好: 0 + 0.5 = 0.5
        let total = 902.25 + 100.25 + 0.5;
        assert!((logp_of(&scored, "的", "de") - (902.25_f32 / total).ln()).abs() < 1e-4);
        assert!((logp_of(&scored, "的", "di") - (100.25_f32 / total).ln()).abs() < 1e-4);
        assert!((logp_of(&scored, "好", "hao") - (0.5_f32 / total).ln()).abs() < 1e-4);
        assert_eq!(scored.stats.kept, 3);
        assert_eq!(scored.stats.zero_count, 1);
        assert!((scored.stats.total_c_eff - f64::from(total)).abs() < 1e-3);
        assert_eq!(scored.priors[&("的".to_string(), crate::reading::syllable_ids("di").unwrap())], 0.1);
    }

    #[test]
    fn ambiguous_rare_words_are_dropped() {
        let vocab = vec![
            entry("长大", "chang da", 100, 0.5, FLAG_INFERRED | FLAG_AMBIGUOUS),
            entry("长大", "zhang da", 100, 0.5, FLAG_INFERRED | FLAG_AMBIGUOUS),
            entry("好了", "hao le", 100, 1.0, FLAG_INFERRED),
            entry("大", "da", 100, 1.0, 0),
        ];
        let scored = score(vocab, &counts(&[("长大", 4), ("好了", 0)]), &params());
        assert_eq!(scored.stats.dropped_ambiguous, 2);
        assert_eq!(scored.entries.len(), 2);
        assert!(scored.entries.iter().all(|e| e.text != "长大"));
        assert_eq!(scored.entries.iter().find(|e| e.text == "好了").unwrap().flags, FLAG_INFERRED);
    }

    #[test]
    fn pruning_keeps_short_words_and_top_long_words() {
        let mut vocab = vec![entry("大", "da", 1, 1.0, 0), entry("你好", "ni hao", 1, 1.0, 0)];
        for i in 0..5 {
            let text = format!("长词{}", char::from_u32(0x4E00 + i).unwrap());
            vocab.push(entry(&text, "chang ci yi", 10 * (i + 1), 1.0, 0));
        }
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 4,
            },
        );
        assert_eq!(scored.stats.pruned, 3);
        assert_eq!(scored.entries.len(), 4);
        let texts: Vec<&str> = scored.entries.iter().map(|e| e.text.as_str()).collect();
        assert!(texts.contains(&"大") && texts.contains(&"你好"));
        assert!(texts.iter().any(|t| t.ends_with('\u{4E04}'))); // 权重 50
        assert!(texts.iter().any(|t| t.ends_with('\u{4E03}'))); // 权重 40
        assert!(!texts.iter().any(|t| t.ends_with('\u{4E00}')));
    }

    #[test]
    fn max_entries_below_short_words_keeps_all_short_words() {
        let vocab = vec![entry("大", "da", 1, 1.0, 0), entry("小", "xiao", 1, 1.0, 0)];
        let scored = score(
            vocab,
            &counts(&[]),
            &ScoreParams {
                kappa: 1.0,
                ambiguous_min_count: 5,
                max_entries: 1,
            },
        );
        assert_eq!(scored.entries.len(), 2);
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build score`
Expected: 编译失败。

- [ ] **Step 3: 实现**

```rust
//! 把文本级语料计数落到读音槽：乘先验、加 rime 权重伪计数、多音阈值、裁剪，得到每槽 logp。
use foldhash::HashMap;
use lingxi_dict::{FLAG_AMBIGUOUS, ScoredEntry};

use crate::vocab::VocabEntry;

pub struct ScoreParams {
    pub kappa: f32,
    pub ambiguous_min_count: u64,
    pub max_entries: usize,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ScoreStats {
    pub input: usize,
    pub dropped_ambiguous: usize,
    pub pruned: usize,
    pub kept: usize,
    /// 语料计数为 0 的保留条目数（只靠伪计数）。
    pub zero_count: usize,
    pub total_c_eff: f64,
}

pub struct Scored {
    pub entries: Vec<ScoredEntry>,
    /// (文本, 音节) → 先验，打包二元时按它拆分。
    pub priors: HashMap<(String, Vec<u16>), f32>,
    pub stats: ScoreStats,
}

struct Effective {
    entry: VocabEntry,
    c_eff: f64,
    zero: bool,
}

pub fn score(vocab: Vec<VocabEntry>, counts: &HashMap<String, u64>, params: &ScoreParams) -> Scored {
    let mut stats = ScoreStats {
        input: vocab.len(),
        ..ScoreStats::default()
    };
    let mean = vocab.iter().map(|e| f64::from(e.weight)).sum::<f64>() / vocab.len().max(1) as f64;
    let mut effective = Vec::with_capacity(vocab.len());
    for entry in vocab {
        let count = counts.get(&entry.text).copied().unwrap_or(0);
        if entry.flags & FLAG_AMBIGUOUS != 0 && count < params.ambiguous_min_count {
            stats.dropped_ambiguous += 1;
            continue;
        }
        let pseudo = f64::from(params.kappa) * f64::from(entry.weight) / mean.max(1.0);
        let c_eff = count as f64 * f64::from(entry.prior) + pseudo;
        effective.push(Effective {
            entry,
            c_eff,
            zero: count == 0,
        });
    }
    let kept = prune(effective, params.max_entries, &mut stats);
    finish(kept, &mut stats)
}

/// 1–2 字词全留；≥ 3 字按 c_eff 降序补到总数上限。
fn prune(effective: Vec<Effective>, max_entries: usize, stats: &mut ScoreStats) -> Vec<Effective> {
    let (short, mut long): (Vec<Effective>, Vec<Effective>) = effective
        .into_iter()
        .partition(|e| e.entry.text.chars().count() <= 2);
    long.sort_by(|a, b| b.c_eff.total_cmp(&a.c_eff).then(a.entry.text.cmp(&b.entry.text)));
    let room = max_entries.saturating_sub(short.len());
    stats.pruned = long.len().saturating_sub(room);
    long.truncate(room);
    let mut kept = short;
    kept.extend(long);
    kept
}

fn finish(kept: Vec<Effective>, stats: &mut ScoreStats) -> Scored {
    let total: f64 = kept.iter().map(|e| e.c_eff).sum();
    stats.total_c_eff = total;
    stats.kept = kept.len();
    stats.zero_count = kept.iter().filter(|e| e.zero).count();
    let mut priors = HashMap::default();
    let entries = kept
        .into_iter()
        .map(|e| {
            priors.insert((e.entry.text.clone(), e.entry.syllables.clone()), e.entry.prior);
            ScoredEntry {
                syllables: e.entry.syllables,
                text: e.entry.text,
                logp: (e.c_eff / total).ln() as f32,
                flags: e.entry.flags,
            }
        })
        .collect();
    Scored {
        entries,
        priors,
        stats: *stats,
    }
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lx-build score && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 5: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): 计数落槽、伪计数融合与词条裁剪"
```

---

### Task 14: `lm_build.rs`：二元拆分、剪枝、插值 → `LmTables`

**Files:**
- Create: `tools/lx-build/src/lm_build.rs`
- Modify: `tools/lx-build/src/main.rs`（`mod lm_build;`）

**Interfaces:**
- Consumes: `counts::{for_each_bigram, START}`、`lingxi_lm::LmTables`、`lingxi_dict::{Dictionary, WordId}`。
- Produces:
  - `lm_build::{LmParams { lambda: f32, min_bigram: u32, max_successors: usize }, LmStats { text_pairs: u64, split_pairs: u64, pruned_min: u64, pruned_cap: u64, kept_pairs: u64, rows_with_successors: usize, start_pairs: usize, unknown_text: u64 }, SlotMap, slot_map(&Dictionary, &HashMap<(String, Vec<u16>), f32>) -> SlotMap, build_lm(&Path, &SlotMap, &[f32], &LmParams) -> Result<(LmTables, LmStats)>}`
  - `SlotMap = HashMap<String, Vec<(WordId, f32)>>`：文本 → 该文本各槽 (id, 先验)。
  - 规则（spec §6.4、§9.2）：`c(v_槽 → w_槽) = c(v → w)·先验(v)·先验(w)`；拆分后 `< min_bigram` 丢弃；每前词按次数留前 `max_successors`；`P(w|v) = λ·c(v,w)/Σ_w c(v,·) + (1−λ)·P(w)`，`Σ` 是该行剪枝前（但过了最小次数）的总和；`P(w)` 来自槽的一元 logp；`<s>` 行同理写进 `SSUC`。

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/lm_build.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_dict::ScoredEntry;
    use lingxi_lm::LanguageModel;

    fn ids(pinyin: &str) -> Vec<u16> {
        crate::reading::syllable_ids(pinyin).unwrap()
    }

    fn dict() -> Dictionary {
        Dictionary::from_scored(vec![
            ScoredEntry { syllables: ids("de"), text: "的".into(), logp: (0.5_f32).ln(), flags: 0 },
            ScoredEntry { syllables: ids("di"), text: "的".into(), logp: (0.05_f32).ln(), flags: 0 },
            ScoredEntry { syllables: ids("hao"), text: "好".into(), logp: (0.25_f32).ln(), flags: 0 },
            ScoredEntry { syllables: ids("ni hao"), text: "你好".into(), logp: (0.2_f32).ln(), flags: 0 },
        ])
        .unwrap()
    }

    fn priors() -> HashMap<(String, Vec<u16>), f32> {
        [
            (("的".to_string(), ids("de")), 0.9),
            (("的".to_string(), ids("di")), 0.1),
            (("好".to_string(), ids("hao")), 1.0),
            (("你好".to_string(), ids("ni hao")), 1.0),
        ]
        .into_iter()
        .collect()
    }

    fn write_bigrams(dir: &std::path::Path, rows: &str) -> std::path::PathBuf {
        let path = dir.join("bigram.tsv");
        std::fs::write(&path, rows).unwrap();
        path
    }

    fn unigram_logp(dict: &Dictionary) -> Vec<f32> {
        (0..dict.len() as u32).map(|id| dict.logp(id).unwrap()).collect()
    }

    #[test]
    fn slot_map_groups_slots_by_text_with_priors() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        assert_eq!(map.len(), 3);
        let de = &map["的"];
        assert_eq!(de.len(), 2);
        let id_de = dict.entries().find(|e| e.text == "的" && e.key.len() == 1 && e.key[0].get() == ids("de")[0]).unwrap().id;
        assert!(de.iter().any(|(id, p)| *id == id_de && (*p - 0.9).abs() < 1e-6));
    }

    #[test]
    fn splits_prunes_interpolates_and_writes_start_row() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        let dir = tempfile::tempdir().unwrap();
        // 你好→的 100；好→的 20；<s>→你好 50；未知词 X 忽略
        let path = write_bigrams(dir.path(), "<s>\t你好\t50\n你好\t的\t100\n好\t的\t20\n好\tX\t9\n");
        let params = LmParams { lambda: 0.8, min_bigram: 3, max_successors: 512 };
        let (tables, stats) = build_lm(&path, &map, &unigram_logp(&dict), &params).unwrap();
        assert_eq!(stats.text_pairs, 4); // 含未知词那行
        assert_eq!(stats.unknown_text, 1);
        // <s>→你好 1 条；你好→的 拆成 de 90、di 10；好→的 拆成 de 18、di 2（2 < 3 被剪）
        assert_eq!(stats.split_pairs, 5);
        assert_eq!(stats.pruned_min, 1);
        assert_eq!(stats.kept_pairs, 3);
        assert_eq!(stats.start_pairs, 1);
        let model = LanguageModel::from_tables(tables);
        let nihao = dict.entries().find(|e| e.text == "你好").unwrap().id;
        let de = dict.entries().find(|e| e.text == "的" && e.key[0].get() == ids("de")[0]).unwrap().id;
        let di = dict.entries().find(|e| e.text == "的" && e.key[0].get() == ids("di")[0]).unwrap().id;
        let hao = dict.entries().find(|e| e.text == "好").unwrap().id;
        // P(de|你好) = 0.8·90/100 + 0.2·0.5 = 0.82；P(di|你好) = 0.8·10/100 + 0.2·0.05 = 0.09
        assert!((model.bigram(nihao, de).unwrap() - 0.82_f32.ln()).abs() < 0.002);
        assert!((model.bigram(nihao, di).unwrap() - 0.09_f32.ln()).abs() < 0.002);
        // 好 行：只剩 de 18，行总和按过了最小次数的 18 算 → 0.8·1 + 0.2·0.5 = 0.9
        assert!((model.bigram(hao, de).unwrap() - 0.9_f32.ln()).abs() < 0.002);
        assert_eq!(model.bigram(hao, di), None);
        assert!((model.start_bigram(nihao).unwrap() - (0.8 + 0.2 * 0.2_f32).ln()).abs() < 0.002);
    }

    #[test]
    fn successor_cap_keeps_the_most_frequent() {
        let dict = dict();
        let map = slot_map(&dict, &priors());
        let dir = tempfile::tempdir().unwrap();
        let path = write_bigrams(dir.path(), "你好\t的\t100\n你好\t好\t30\n你好\t你好\t5\n");
        let params = LmParams { lambda: 0.8, min_bigram: 1, max_successors: 2 };
        let (tables, stats) = build_lm(&path, &map, &unigram_logp(&dict), &params).unwrap();
        assert_eq!(stats.pruned_cap, 2); // de 90、hao 30 留下；di 10、你好 5 被砍
        let model = LanguageModel::from_tables(tables);
        let nihao = dict.entries().find(|e| e.text == "你好").unwrap().id;
        assert_eq!(model.successors(Some(nihao), 10).len(), 2);
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build lm_build`
Expected: 编译失败。

- [ ] **Step 3: 实现**

```rust
//! 文本级二元计数 → 槽级 CSR：按读音先验拆分、最小次数、每行上限、JM 插值。
use std::path::Path;

use foldhash::HashMap;
use lingxi_dict::{Dictionary, WordId};
use lingxi_lm::LmTables;

use crate::counts::{START, for_each_bigram};
use crate::error::Result;

pub struct LmParams {
    pub lambda: f32,
    pub min_bigram: u32,
    pub max_successors: usize,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LmStats {
    pub text_pairs: u64,
    pub split_pairs: u64,
    pub pruned_min: u64,
    pub pruned_cap: u64,
    pub kept_pairs: u64,
    pub rows_with_successors: usize,
    pub start_pairs: usize,
    pub unknown_text: u64,
}

pub type SlotMap = HashMap<String, Vec<(WordId, f32)>>;

/// 文本 → 各槽 (id, 先验)。词库里有而 `priors` 里没有的条目先验按 1。
pub fn slot_map(dict: &Dictionary, priors: &HashMap<(String, Vec<u16>), f32>) -> SlotMap {
    let mut map: SlotMap = HashMap::default();
    for entry in dict.entries() {
        let key: Vec<u16> = entry.key.iter().map(|s| s.get()).collect();
        let prior = priors
            .get(&(entry.text.to_string(), key))
            .copied()
            .unwrap_or(1.0);
        map.entry(entry.text.to_string())
            .or_default()
            .push((entry.id, prior));
    }
    map
}

/// 流式读 bigram.tsv，累积每个前槽的 (后槽, 拆分后次数)，再剪枝、插值。
pub fn build_lm(path: &Path, slots: &SlotMap, unigram_logp: &[f32], params: &LmParams) -> Result<(LmTables, LmStats)> {
    let mut stats = LmStats::default();
    let mut rows: Vec<Vec<(u32, f64)>> = vec![Vec::new(); unigram_logp.len()];
    let mut start: Vec<(u32, f64)> = Vec::new();
    for_each_bigram(path, |prev, next, count| {
        stats.text_pairs += 1;
        let Some(nexts) = slots.get(next) else {
            stats.unknown_text += 1;
            return Ok(());
        };
        if prev == START {
            split_into(&mut start, 1.0, nexts, count, params.min_bigram, &mut stats);
            return Ok(());
        }
        let Some(prevs) = slots.get(prev) else {
            stats.unknown_text += 1;
            return Ok(());
        };
        for &(prev_id, prev_prior) in prevs {
            if let Some(row) = rows.get_mut(prev_id as usize) {
                split_into(row, prev_prior, nexts, count, params.min_bigram, &mut stats);
            }
        }
        Ok(())
    })?;
    let mut encoded = Vec::with_capacity(rows.len());
    for row in rows {
        let done = finish_row(row, unigram_logp, params, &mut stats);
        stats.rows_with_successors += usize::from(!done.is_empty());
        stats.kept_pairs += done.len() as u64;
        encoded.push(done);
    }
    let start = finish_row(start, unigram_logp, params, &mut stats);
    stats.start_pairs = start.len();
    Ok((LmTables::from_rows(encoded, start)?, stats))
}

fn split_into(row: &mut Vec<(u32, f64)>, prev_prior: f32, nexts: &[(WordId, f32)], count: u32, min: u32, stats: &mut LmStats) {
    for &(next_id, next_prior) in nexts {
        stats.split_pairs += 1;
        let c = f64::from(count) * f64::from(prev_prior) * f64::from(next_prior);
        if c < f64::from(min) {
            stats.pruned_min += 1;
            continue;
        }
        row.push((next_id, c));
    }
}

/// 按次数降序截到上限，再插值：`P = λ·c/Σc + (1−λ)·P(w)`。
fn finish_row(mut row: Vec<(u32, f64)>, unigram_logp: &[f32], params: &LmParams, stats: &mut LmStats) -> Vec<(u32, f32)> {
    if row.is_empty() {
        return Vec::new();
    }
    let total: f64 = row.iter().map(|(_, c)| c).sum();
    row.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    if row.len() > params.max_successors {
        stats.pruned_cap += (row.len() - params.max_successors) as u64;
        row.truncate(params.max_successors);
    }
    let lambda = f64::from(params.lambda);
    row.into_iter()
        .map(|(next, c)| {
            let unigram = unigram_logp
                .get(next as usize)
                .map_or(0.0, |&logp| f64::from(logp).exp());
            let p = lambda * c / total + (1.0 - lambda) * unigram;
            (next, p.ln() as f32)
        })
        .collect()
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: `cargo test -p lx-build lm_build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。

- [ ] **Step 5: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): 二元拆分、剪枝与插值构建语言模型表"
```

---

### Task 15: `pack` 与 `report` 子命令、构建 id、报告与 NOTICE

**Files:**
- Create: `tools/lx-build/src/hash.rs`
- Modify: `tools/lx-build/src/report.rs`（加打包报告与 NOTICE 渲染）
- Create: `tools/lx-build/src/commands/pack.rs`
- Create: `tools/lx-build/src/commands/report.rs`
- Modify: `tools/lx-build/src/main.rs`、`tools/lx-build/src/commands/mod.rs`
- Modify: `tools/lx-build/tests/cli.rs`

**Interfaces:**
- Consumes: Task 13 `score`、Task 14 `build_lm`/`slot_map`、`lingxi_dict::Dictionary::{from_scored, write, from_container}`、`lingxi_lm::{LmTables, LanguageModel}`、`lingxi_format::{Writer, Container, Kind, Meta, Source, META_TAG}`、`lingxi_pinyin::TABLE_HASH`。
- Produces:
  - `hash::Fnv1a { new(), update(&mut self, &[u8]), finish(&self) -> u64 }`；`hash::hash_file(&Path, &mut Fnv1a) -> Result<()>`
  - `report::{PackReport { name, build_id, file_size, sections: Vec<(String, usize)>, score: ScoreStats, lm: LmStats, params: Vec<(String, String)>, sources: Vec<Source>, probes: Vec<(String, Vec<(String, f32)>)> }, render_pack_report(&PackReport) -> String, render_notice(&Meta) -> String}`
  - `commands::pack::{Options { vocab, counts_dir, out, name, license, attribution, sources: Vec<String>（`name=version=license`）, report: Option<PathBuf>, notice: Option<PathBuf>, probes: Vec<String>, lambda, kappa, min_bigram, max_successors, max_entries, ambiguous_min_count }, run(&Options) -> Result<()>}`
  - `commands::report::run(path: &Path, word: Option<&str>, top: usize) -> Result<()>`
  - 二进制 `lx-build pack --vocab <vocab.tsv> --counts <dir> --out <x.lx> --name <n> --license <SPDX> [--attribution <s>] [--source n=v=l ...] [--report <md>] [--notice <txt>] [--probe 词 ...] [--lambda 0.8] [--kappa 1] [--min-bigram 3] [--max-successors 512] [--max-entries 600000] [--ambiguous-min-count 5]`；`lx-build report <x.lx> [--word 我] [--top 10]`
  - 分节顺序：`META, SYLL, KEYS, KIDX, SLOT, TEXT, BOFF, BSUC, SSUC`；`build_id` = FNV-1a(vocab 文件字节 ‖ unigram.tsv 字节 ‖ bigram.tsv 字节 ‖ 参数字符串)。

- [ ] **Step 1: 写失败测试**

`tools/lx-build/src/hash.rs`（先只放测试）：

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_reference_vectors_incrementally() {
        let mut h = Fnv1a::new();
        assert_eq!(h.finish(), 0xcbf2_9ce4_8422_2325);
        h.update(b"a");
        assert_eq!(h.finish(), 0xaf63_dc4c_8601_ec8c);
        let mut split = Fnv1a::new();
        split.update(b"foo");
        split.update(b"bar");
        let mut whole = Fnv1a::new();
        whole.update(b"foobar");
        assert_eq!(split.finish(), whole.finish());
    }

    #[test]
    fn hashes_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("f");
        std::fs::write(&path, b"a").unwrap();
        let mut h = Fnv1a::new();
        hash_file(&path, &mut h).unwrap();
        assert_eq!(h.finish(), 0xaf63_dc4c_8601_ec8c);
        assert!(hash_file(&dir.path().join("missing"), &mut h).is_err());
    }
}
```

`tools/lx-build/tests/cli.rs` 加（复用 `tiny_vocab`/`tiny_corpus`）：

```rust
fn pack_tiny(dir: &std::path::Path) -> PathBuf {
    let vocab = tiny_vocab(dir);
    let corpus = tiny_corpus(dir);
    let counts = dir.join("counts");
    let output = lx_build(&[
        "count", "--vocab", vocab.to_str().unwrap(), "--corpus", corpus.to_str().unwrap(),
        "--out", counts.to_str().unwrap(), "--min-bigram", "1",
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let out = dir.join("tiny.lx");
    let output = lx_build(&[
        "pack",
        "--vocab", vocab.to_str().unwrap(),
        "--counts", counts.to_str().unwrap(),
        "--out", out.to_str().unwrap(),
        "--name", "tiny",
        "--license", "MIT",
        "--attribution", "lx-build tests",
        "--source", "tiny=1=MIT",
        "--report", dir.join("report.md").to_str().unwrap(),
        "--notice", dir.join("NOTICE").to_str().unwrap(),
        "--probe", "你好",
        "--min-bigram", "1",
    ]);
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    out
}

#[test]
fn pack_writes_lx_with_meta_dict_and_lm() {
    let dir = tempfile::tempdir().unwrap();
    let lx = pack_tiny(dir.path());
    let container = lingxi_format::Container::open(&lx).unwrap();
    let tags: Vec<String> = container
        .sections()
        .iter()
        .map(|s| String::from_utf8_lossy(&s.tag).into_owned())
        .collect();
    assert_eq!(tags, ["META", "SYLL", "KEYS", "KIDX", "SLOT", "TEXT", "BOFF", "BSUC", "SSUC"]);
    let meta = std::str::from_utf8(container.section(*b"META").unwrap()).unwrap();
    assert!(meta.contains("name = \"tiny\"\n"), "{meta}");
    assert!(meta.contains("\"lambda\" = \"0.8\"\n"), "{meta}");
    assert!(meta.contains("[[sources]]\nname = \"tiny\"\nversion = \"1\"\nlicense = \"MIT\"\n"), "{meta}");
    let base = lingxi_engine::Base::open(&lx).unwrap();
    assert_eq!(base.dict.len(), 9);
    let lm = base.lm.unwrap();
    assert_eq!(lm.word_count(), 9);
    let nihao = base.dict.entries().find(|e| e.text == "你好").unwrap().id;
    let de = base.dict.entries().find(|e| e.text == "的").unwrap().id;
    assert!(lm.bigram(nihao, de).is_some());
    assert!(lm.start_bigram(nihao).is_some());
    let report = std::fs::read_to_string(dir.path().join("report.md")).unwrap();
    assert!(report.contains("| META |"), "{report}");
    assert!(report.contains("你好"), "{report}");
    let notice = std::fs::read_to_string(dir.path().join("NOTICE")).unwrap();
    assert!(notice.contains("tiny 1 (MIT)"), "{notice}");
}

#[test]
fn pack_is_deterministic_and_query_reads_it() {
    let dir = tempfile::tempdir().unwrap();
    let first = std::fs::read(pack_tiny(dir.path())).unwrap();
    let dir2 = tempfile::tempdir().unwrap();
    let second = std::fs::read(pack_tiny(dir2.path())).unwrap();
    assert_eq!(first, second);
    let lingxi = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .arg("report")
        .arg(dir.path().join("tiny.lx"))
        .args(["--word", "你好", "--top", "3"])
        .output()
        .unwrap();
    assert!(lingxi.status.success(), "{}", String::from_utf8_lossy(&lingxi.stderr));
    let text = stdout(&lingxi);
    assert!(text.contains("name = \"tiny\""), "{text}");
    assert!(text.contains("的"), "{text}");
}

#[test]
fn pack_refuses_missing_counts() {
    let dir = tempfile::tempdir().unwrap();
    let vocab = tiny_vocab(dir.path());
    let output = lx_build(&[
        "pack", "--vocab", vocab.to_str().unwrap(), "--counts", dir.path().join("nope").to_str().unwrap(),
        "--out", dir.path().join("x.lx").to_str().unwrap(), "--name", "x", "--license", "MIT",
    ]);
    assert!(!output.status.success());
}
```

`tools/lx-build/Cargo.toml` 的 `[dev-dependencies]` 加 `lingxi-engine.workspace = true`（集成测试用 `Base::open` 读回）。

- [ ] **Step 2: 运行测试确认失败**

Run: `cargo test -p lx-build`
Expected: 编译失败。

- [ ] **Step 3: 实现 hash.rs**

```rust
//! 流式 FNV-1a 64：构建 id 由输入文件与参数决定，同输入同参数同 id。
use std::io::Read;
use std::path::Path;

use crate::error::{Result, io_error};

pub struct Fnv1a(u64);

impl Default for Fnv1a {
    fn default() -> Self {
        Fnv1a::new()
    }
}

impl Fnv1a {
    pub fn new() -> Fnv1a {
        Fnv1a(0xcbf2_9ce4_8422_2325)
    }

    pub fn update(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.0 ^= u64::from(byte);
            self.0 = self.0.wrapping_mul(0x0100_0000_01b3);
        }
    }

    pub fn finish(&self) -> u64 {
        self.0
    }
}

pub fn hash_file(path: &Path, hasher: &mut Fnv1a) -> Result<()> {
    let mut file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buf).map_err(|e| io_error(path, e))?;
        if n == 0 {
            return Ok(());
        }
        hasher.update(&buf[..n]);
    }
}
```

- [ ] **Step 4: report.rs 加打包报告与 NOTICE**

```rust
use lingxi_format::{Meta, Source};

use crate::lm_build::LmStats;
use crate::score::ScoreStats;

pub struct PackReport {
    pub name: String,
    pub build_id: u64,
    pub file_size: usize,
    pub sections: Vec<(String, usize)>,
    pub score: ScoreStats,
    pub lm: LmStats,
    pub params: Vec<(String, String)>,
    pub sources: Vec<Source>,
    /// 探针词 → 前几条后继 (文本, logp)。
    pub probes: Vec<(String, Vec<(String, f32)>)>,
}

pub fn render_pack_report(r: &PackReport) -> String {
    let mut out = format!("# {} build report\n\nbuild_id: `{:#018x}`  \nfile size: {} bytes\n\n", r.name, r.build_id, r.file_size);
    out.push_str("## sections\n\n| section | bytes |\n|---|---:|\n");
    for (tag, len) in &r.sections {
        out.push_str(&format!("| {tag} | {len} |\n"));
    }
    out.push_str("\n## dictionary\n\n");
    out.push_str(&format!(
        "- input entries: {}\n- dropped ambiguous (count below threshold): {}\n- pruned long words: {}\n- kept entries: {}\n- kept with zero corpus count: {}\n- total c_eff: {:.1}\n",
        r.score.input, r.score.dropped_ambiguous, r.score.pruned, r.score.kept, r.score.zero_count, r.score.total_c_eff
    ));
    out.push_str("\n## language model\n\n");
    out.push_str(&format!(
        "- text pairs read: {}\n- unknown text pairs: {}\n- pairs after prior split: {}\n- pruned below min count: {}\n- pruned by per-row cap: {}\n- kept pairs: {}\n- rows with successors: {}\n- start pairs: {}\n- replica ratio (split / text): {:.3}\n",
        r.lm.text_pairs, r.lm.unknown_text, r.lm.split_pairs, r.lm.pruned_min, r.lm.pruned_cap, r.lm.kept_pairs, r.lm.rows_with_successors, r.lm.start_pairs,
        r.lm.split_pairs as f64 / r.lm.text_pairs.max(1) as f64
    ));
    out.push_str("\n## params\n\n");
    for (k, v) in &r.params {
        out.push_str(&format!("- {k} = {v}\n"));
    }
    out.push_str("\n## sources\n\n");
    for s in &r.sources {
        out.push_str(&format!("- {} {} ({})\n", s.name, s.version, s.license));
    }
    out.push_str("\n## probes\n\n");
    for (word, successors) in &r.probes {
        let list: Vec<String> = successors.iter().map(|(t, p)| format!("{t} ({p:.2})")).collect();
        out.push_str(&format!("- {word} → {}\n", list.join(", ")));
    }
    out
}

pub fn render_notice(meta: &Meta) -> String {
    let mut out = format!("{}\nLicense: {}\n{}\n\nThis file was built by lx-build from:\n", meta.name, meta.license, meta.attribution);
    for s in &meta.sources {
        out.push_str(&format!("- {} {} ({})\n", s.name, s.version, s.license));
    }
    out
}
```

- [ ] **Step 5: 实现 pack 命令**

`tools/lx-build/src/commands/pack.rs`：

```rust
//! `pack`：vocab.tsv + counts/ → .lx（META 第一节，词库五节，语言模型三节）+ report.md + NOTICE。
use std::path::{Path, PathBuf};
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::{Container, Kind, META_TAG, Meta, Source, Writer};
use lingxi_lm::LanguageModel;
use lingxi_pinyin::TABLE_HASH;

use crate::counts::read_unigram;
use crate::error::{Error, Result, write_bytes};
use crate::hash::{Fnv1a, hash_file};
use crate::lm_build::{LmParams, build_lm, slot_map};
use crate::report::{PackReport, render_notice, render_pack_report};
use crate::score::{ScoreParams, score};
use crate::vocab::read_vocab;

pub struct Options {
    pub vocab: PathBuf,
    pub counts_dir: PathBuf,
    pub out: PathBuf,
    pub name: String,
    pub license: String,
    pub attribution: String,
    pub sources: Vec<String>,
    pub report: Option<PathBuf>,
    pub notice: Option<PathBuf>,
    pub probes: Vec<String>,
    pub lambda: f32,
    pub kappa: f32,
    pub min_bigram: u32,
    pub max_successors: usize,
    pub max_entries: usize,
    pub ambiguous_min_count: u64,
}

impl Options {
    fn params(&self) -> Vec<(String, String)> {
        vec![
            ("lambda".into(), format!("{}", self.lambda)),
            ("kappa".into(), format!("{}", self.kappa)),
            ("min_bigram".into(), self.min_bigram.to_string()),
            ("max_successors".into(), self.max_successors.to_string()),
            ("max_entries".into(), self.max_entries.to_string()),
            ("ambiguous_min_count".into(), self.ambiguous_min_count.to_string()),
            ("quant_range_nats".into(), "[-20, 0]".into()),
            ("syllable_hash".into(), format!("{TABLE_HASH:#018x}")),
        ]
    }

    fn sources(&self) -> Result<Vec<Source>> {
        self.sources
            .iter()
            .map(|raw| {
                let mut parts = raw.splitn(3, '=');
                match (parts.next(), parts.next(), parts.next()) {
                    (Some(name), Some(version), Some(license)) => Ok(Source {
                        name: name.into(),
                        version: version.into(),
                        license: license.into(),
                    }),
                    _ => Err(Error::Invalid(format!("--source expects name=version=license, got `{raw}`"))),
                }
            })
            .collect()
    }
}

pub fn run(options: &Options) -> Result<()> {
    let unigram_path = options.counts_dir.join("unigram.tsv");
    let bigram_path = options.counts_dir.join("bigram.tsv");
    let params = options.params();
    let build_id = build_id(&options.vocab, &unigram_path, &bigram_path, &params)?;

    let vocab = read_vocab(&options.vocab)?;
    let counts = read_unigram(&unigram_path)?;
    let scored = score(
        vocab,
        &counts,
        &ScoreParams {
            kappa: options.kappa,
            ambiguous_min_count: options.ambiguous_min_count,
            max_entries: options.max_entries,
        },
    );
    let dict = Dictionary::from_scored(scored.entries)?;
    let unigram_logp: Vec<f32> = (0..dict.len() as u32).filter_map(|id| dict.logp(id)).collect();
    let slots = slot_map(&dict, &scored.priors);
    let (tables, lm_stats) = build_lm(
        &bigram_path,
        &slots,
        &unigram_logp,
        &LmParams {
            lambda: options.lambda,
            min_bigram: options.min_bigram,
            max_successors: options.max_successors,
        },
    )?;

    let meta = Meta {
        name: options.name.clone(),
        license: options.license.clone(),
        attribution: options.attribution.clone(),
        entries: dict.len() as u64,
        build_id,
        params: params.clone(),
        sources: options.sources()?,
    };
    let mut writer = Writer::new(Kind::Base, build_id, TABLE_HASH);
    writer.add_text(META_TAG, &meta.to_toml());
    dict.write(&mut writer);
    tables.write(&mut writer);
    let bytes = writer.finish();
    writer.write_to(&options.out)?;

    let report = describe(&options.name, build_id, bytes, &scored.stats, lm_stats, params, &meta, &options.probes)?;
    let md = render_pack_report(&report);
    if let Some(path) = &options.report {
        write_bytes(path, md.as_bytes())?;
    }
    if let Some(path) = &options.notice {
        write_bytes(path, render_notice(&meta).as_bytes())?;
    }
    println!("wrote {} ({} bytes, {} entries, {} pairs) build id {build_id:#018x}", options.out.display(), report.file_size, dict.len(), lm_stats.kept_pairs);
    print!("{md}");
    Ok(())
}

fn build_id(vocab: &Path, unigram: &Path, bigram: &Path, params: &[(String, String)]) -> Result<u64> {
    let mut hasher = Fnv1a::new();
    hash_file(vocab, &mut hasher)?;
    hash_file(unigram, &mut hasher)?;
    hash_file(bigram, &mut hasher)?;
    for (k, v) in params {
        hasher.update(k.as_bytes());
        hasher.update(b"=");
        hasher.update(v.as_bytes());
        hasher.update(b"\n");
    }
    Ok(hasher.finish())
}

/// 把刚写出的字节重新打开，读回分节体积与探针后继，保证报告描述的是文件里的东西。
#[allow(clippy::too_many_arguments)]
fn describe(
    name: &str,
    build_id: u64,
    bytes: Vec<u8>,
    score: &crate::score::ScoreStats,
    lm: crate::lm_build::LmStats,
    params: Vec<(String, String)>,
    meta: &Meta,
    probes: &[String],
) -> Result<PackReport> {
    let file_size = bytes.len();
    let container = Arc::new(Container::from_vec(bytes)?);
    let sections = container
        .sections()
        .iter()
        .map(|s| (String::from_utf8_lossy(&s.tag).into_owned(), s.len.get() as usize))
        .collect();
    let dict = Dictionary::from_container(Arc::clone(&container))?;
    let model = LanguageModel::from_container(container)?;
    let probes = probes
        .iter()
        .map(|word| {
            let ids: Vec<u32> = dict.entries().filter(|e| e.text == word).map(|e| e.id).collect();
            let mut successors: Vec<(String, f32)> = ids
                .iter()
                .flat_map(|&id| model.successors(Some(id), 10))
                .filter_map(|(next, logp)| Some((dict.text(next)?.to_string(), logp)))
                .collect();
            successors.sort_by(|a, b| b.1.total_cmp(&a.1));
            successors.dedup_by(|a, b| a.0 == b.0);
            successors.truncate(10);
            (word.clone(), successors)
        })
        .collect();
    Ok(PackReport {
        name: name.to_string(),
        build_id,
        file_size,
        sections,
        score: *score,
        lm,
        params,
        sources: meta.sources.clone(),
        probes,
    })
}
```

`tools/lx-build/src/commands/report.rs`：

```rust
//! `report`：读回一个 .lx，打印 META、分节体积、词数、二元对数与某词的后继。
use std::path::Path;
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::{Container, META_TAG};
use lingxi_lm::{LanguageModel, TAG_BOFF};

use crate::error::Result;

pub fn run(path: &Path, word: Option<&str>, top: usize) -> Result<()> {
    let container = Arc::new(Container::open(path)?);
    if let Some(meta) = container.section(META_TAG) {
        println!("{}", String::from_utf8_lossy(meta));
    }
    println!("sections:");
    for s in container.sections() {
        println!("  {} {} bytes", String::from_utf8_lossy(&s.tag), s.len.get());
    }
    let dict = Dictionary::from_container(Arc::clone(&container))?;
    println!("entries: {}, keys: {}", dict.len(), dict.key_count());
    if container.section(TAG_BOFF).is_none() {
        println!("no language model sections");
        return Ok(());
    }
    let model = LanguageModel::from_container(container)?;
    println!("lm words: {}, pairs: {}", model.word_count(), model.pair_count());
    if let Some(word) = word {
        for entry in dict.entries().filter(|e| e.text == word) {
            println!("{word} (id {}, logp {:.3}):", entry.id, entry.logp);
            for (next, logp) in model.successors(Some(entry.id), top) {
                println!("  {} {:.3}", dict.text(next).unwrap_or("?"), logp);
            }
        }
    }
    Ok(())
}
```

`main.rs` 加 `mod hash;`（`score`、`lm_build` 已在 Task 13/14 加）与两个子命令：

```rust
    /// vocab.tsv + counts/ → .lx（META、词库、语言模型）与报告
    Pack {
        #[arg(long)]
        vocab: PathBuf,
        #[arg(long)]
        counts: PathBuf,
        #[arg(long)]
        out: PathBuf,
        #[arg(long)]
        name: String,
        #[arg(long)]
        license: String,
        #[arg(long, default_value = "")]
        attribution: String,
        /// name=version=license，可重复
        #[arg(long = "source")]
        sources: Vec<String>,
        #[arg(long)]
        report: Option<PathBuf>,
        #[arg(long)]
        notice: Option<PathBuf>,
        /// 报告里打印这些词的后继
        #[arg(long = "probe")]
        probes: Vec<String>,
        #[arg(long, default_value_t = 0.8)]
        lambda: f32,
        #[arg(long, default_value_t = 1.0)]
        kappa: f32,
        #[arg(long, default_value_t = 3)]
        min_bigram: u32,
        #[arg(long, default_value_t = 512)]
        max_successors: usize,
        #[arg(long, default_value_t = 600_000)]
        max_entries: usize,
        #[arg(long, default_value_t = 5)]
        ambiguous_min_count: u64,
    },
    /// 读回一个 .lx 打印 META、分节与某词的后继
    Report {
        path: PathBuf,
        #[arg(long)]
        word: Option<String>,
        #[arg(long, default_value_t = 10)]
        top: usize,
    },
```

- [ ] **Step 6: 运行测试确认通过**

Run: `cargo test -p lx-build && cargo clippy -p lx-build --all-targets -- -D warnings && cargo fmt --all --check`
Expected: 全绿。`pack_writes_lx_with_meta_dict_and_lm` 里词数 9 = tiny 词库 9 条（长 有两个读音各一条）。

- [ ] **Step 7: 提交**

```bash
git add tools/lx-build
git commit -m "feat(lx-build): pack 打包 META、词库与语言模型，report 读回"
```

---
### Task 16: `tools/corpus`：下载、清洗、留出（Python，uv）

**Files:**
- Create: `tools/corpus/pyproject.toml`
- Create: `tools/corpus/sources.toml`
- Create: `tools/corpus/README.md`
- Create: `tools/corpus/lingxi_corpus/__init__.py`（空文件）
- Create: `tools/corpus/lingxi_corpus/sources.py`
- Create: `tools/corpus/lingxi_corpus/download.py`
- Create: `tools/corpus/lingxi_corpus/clean.py`
- Create: `tools/corpus/lingxi_corpus/heldout.py`
- Create: `tools/corpus/lingxi_corpus/cli.py`
- Create: `tools/corpus/tests/test_sources.py`、`tools/corpus/tests/test_clean.py`、`tools/corpus/tests/test_heldout.py`
- Modify: `.gitignore`（加 `tools/corpus/.venv/`、`__pycache__/`、`.pytest_cache/`）

**Interfaces:**
- Consumes: 无 Rust 接口；输出纯文本给 `lx-build count`/`keys`。
- Produces:
  - `sources.py`: `Source(name, kind: "hf" | "git", repo_or_url, revision, files: list[str], license: str)`；`load_sources(path) -> list[Source]`
  - `download.py`: `download_all(sources, raw_dir) -> None`（HF 文件按 revision 下载到 `raw_dir/<name>/<filename>`；git 仓库浅取指定 commit 到 `raw_dir/<name>`，已在该 commit 则跳过）
  - `clean.py`: `iter_wiki_texts(paths, limit) -> Iterator[str]`；`iter_lccc_texts(paths, limit) -> Iterator[str]`；`sentences(text, t2s) -> Iterator[str]`；`is_good(sentence) -> bool`（4–200 字，CJK 占比 ≥ 0.8）；`clean(texts, out_path, t2s) -> CleanStats(docs, sentences, duplicates)`
  - `heldout.py`: `is_heldout(sentence) -> bool`（blake2b 8 字节整数 % 100 == 0）；`clauses(sentence) -> list[str]`（按非 CJK 字符切开，保留 4–40 字）；`split(all_path, train_path, heldout_path, cap=20000) -> SplitStats(train, heldout_sentences, heldout_clauses)`
  - `cli.py`: `python -m lingxi_corpus.cli download --sources <toml> --raw <dir>`；`clean-wiki --raw <dir> --out <txt> [--limit N]`；`clean-lccc --raw <dir> --out <txt> [--limit N]`；`heldout --input <txt> --train <txt> --heldout <txt> [--cap 20000]`

- [ ] **Step 1: 项目文件**

`tools/corpus/pyproject.toml`：

```toml
[project]
name = "lingxi-corpus"
version = "0.1.0"
description = "灵犀语料流水线：下载、繁转简、切句、留出"
requires-python = ">=3.12"
dependencies = [
    "huggingface_hub==1.32.0",
    "pyarrow==25.0.1",
    "opencc==1.4.2",
]

[dependency-groups]
dev = ["pytest==9.1.1"]

[tool.uv]
package = false

[tool.pytest.ini_options]
testpaths = ["tests"]
pythonpath = ["."]
```

`tools/corpus/sources.toml`（版本钉死，见 Global Constraints）：

```toml
# 所有外部数据的固定版本。改动这里等于换数据集，必须同时改 docs/data/base-lx-recipe.md。

[wikipedia]
kind = "hf"
repo = "wikimedia/wikipedia"
revision = "b04c8d1ceb2f5cd4588862100d08de323dccfbaa"
files = [
    "20231101.zh/train-00000-of-00006.parquet",
    "20231101.zh/train-00001-of-00006.parquet",
    "20231101.zh/train-00002-of-00006.parquet",
    "20231101.zh/train-00003-of-00006.parquet",
    "20231101.zh/train-00004-of-00006.parquet",
    "20231101.zh/train-00005-of-00006.parquet",
]
license = "CC-BY-SA-3.0 AND GFDL-1.3-or-later"

[lccc]
kind = "hf"
repo = "silver/lccc"
revision = "5bd582fa28cd7143f2f9c852e08e23089d677c44"
files = ["lccc_base_train.jsonl.gz", "lccc_base_valid.jsonl.gz", "lccc_base_test.jsonl.gz"]
license = "MIT"

[rime-ice]
kind = "git"
url = "https://github.com/iDvel/rime-ice.git"
revision = "158d8a218b974383336d4e2e7c919affc570d410"
files = []
license = "GPL-3.0-only"

[pinyin-data]
kind = "git"
url = "https://github.com/mozillazg/pinyin-data.git"
revision = "923b108dc5d45dee061324c011b478fb649f8b73"
files = []
license = "MIT"

[phrase-pinyin-data]
kind = "git"
url = "https://github.com/mozillazg/phrase-pinyin-data.git"
revision = "cee0ed6e6e4898580cafd2bd5e3723e20b214aa0"
files = []
license = "MIT"
```

`tools/corpus/README.md`：

```markdown
# lingxi-corpus

语料流水线：下载（HF 数据集按 revision、git 仓库按 commit）、OpenCC 繁转简、切句、过滤、去重、留出。
只产出纯文本；切词、统计、打包在 `tools/lx-build`。入口是仓库根的 `Makefile`。

```bash
uv run --directory tools/corpus pytest -q
uv run --directory tools/corpus python -m lingxi_corpus.cli download --sources sources.toml --raw ../../data/raw
```

`sources.toml` 是唯一的版本来源；改它就是换数据。
```

- [ ] **Step 2: 写失败测试**

`tools/corpus/tests/test_sources.py`：

```python
from pathlib import Path

from lingxi_corpus.sources import load_sources

ROOT = Path(__file__).resolve().parents[1]


def test_pinned_sources_are_present():
    sources = {s.name: s for s in load_sources(ROOT / "sources.toml")}
    assert set(sources) == {"wikipedia", "lccc", "rime-ice", "pinyin-data", "phrase-pinyin-data"}
    assert sources["wikipedia"].revision == "b04c8d1ceb2f5cd4588862100d08de323dccfbaa"
    assert len(sources["wikipedia"].files) == 6
    assert sources["lccc"].revision == "5bd582fa28cd7143f2f9c852e08e23089d677c44"
    assert sources["rime-ice"].revision == "158d8a218b974383336d4e2e7c919affc570d410"
    assert sources["rime-ice"].kind == "git"
    assert sources["rime-ice"].license == "GPL-3.0-only"


def test_unknown_kind_is_rejected(tmp_path):
    bad = tmp_path / "s.toml"
    bad.write_text('[x]\nkind = "ftp"\nrepo = "a"\nrevision = "b"\nfiles = []\nlicense = "MIT"\n')
    try:
        load_sources(bad)
    except ValueError as e:
        assert "ftp" in str(e)
    else:
        raise AssertionError("expected ValueError")
```

`tools/corpus/tests/test_clean.py`：

```python
import gzip
import json

import pyarrow as pa
import pyarrow.parquet as pq

from lingxi_corpus.clean import clean, is_good, iter_lccc_texts, iter_wiki_texts, sentences


def fake_t2s(text: str) -> str:
    for old, new in (("這", "这"), ("體", "体"), ("話", "话"), ("嗎", "吗")):
        text = text.replace(old, new)
    return text


def test_is_good_filters_length_and_cjk_ratio():
    assert is_good("今天天气不错")
    assert not is_good("短句")
    assert not is_good("中" * 201)
    assert not is_good("abcdef中文")  # 2/8 CJK
    assert not is_good("中文占比够高abc")  # 6/9 < 0.8
    assert is_good("中文占比够高的句子啊a")  # 10/11


def test_sentences_split_convert_and_filter():
    got = list(sentences("這是繁體。第二句話！短；第三句嗎？", fake_t2s))
    assert got == ["这是繁体", "第二句话", "第三句吗"]


def test_wiki_parquet_iteration_respects_limit(tmp_path):
    table = pa.table({"id": ["1", "2", "3"], "text": ["甲", "乙", "丙"]})
    path = tmp_path / "part.parquet"
    pq.write_table(table, path)
    assert list(iter_wiki_texts([path], limit=None)) == ["甲", "乙", "丙"]
    assert list(iter_wiki_texts([path, path], limit=4)) == ["甲", "乙", "丙", "甲"]


def test_lccc_lines_are_dialogs_with_spaced_chars(tmp_path):
    path = tmp_path / "d.jsonl.gz"
    with gzip.open(path, "wt", encoding="utf-8") as f:
        f.write(json.dumps(["你 好 呀", "吃 了 吗 ？ 3 1 万"]) + "\n")
        f.write(json.dumps(["第 二 段"]) + "\n")
    assert list(iter_lccc_texts([path], limit=None)) == ["你好呀", "吃了吗？31万", "第二段"]
    assert list(iter_lccc_texts([path], limit=1)) == ["你好呀", "吃了吗？31万"]


def test_clean_dedupes_and_counts(tmp_path):
    out = tmp_path / "out.txt"
    stats = clean(["這是繁體。這是繁體。今天天气不错！", "今天天气不错。"], out, fake_t2s)
    assert out.read_text(encoding="utf-8") == "这是繁体\n今天天气不错\n"
    assert stats.docs == 2
    assert stats.sentences == 2
    assert stats.duplicates == 2
```

`tools/corpus/tests/test_heldout.py`：

```python
from lingxi_corpus.heldout import clauses, is_heldout, split


def test_is_heldout_is_deterministic_and_roughly_one_percent():
    assert is_heldout("固定句子") == is_heldout("固定句子")
    hits = sum(is_heldout(f"第{i}句测试") for i in range(20000))
    assert 100 <= hits <= 300


def test_clauses_split_on_non_cjk_and_keep_4_to_40_chars():
    assert clauses("今天天气，真不错啊abc我们去公园") == ["今天天气", "真不错啊", "我们去公园"]
    assert clauses("短，句") == []
    assert clauses("长" * 41) == []
    assert clauses("正好四字") == ["正好四字"]


def test_split_writes_train_and_capped_heldout(tmp_path):
    src = tmp_path / "all.txt"
    lines = [f"第{i}句测试句子" for i in range(3000)]
    src.write_text("\n".join(lines) + "\n", encoding="utf-8")
    train = tmp_path / "train.txt"
    held = tmp_path / "heldout.txt"
    stats = split(src, train, held, cap=5)
    train_lines = train.read_text(encoding="utf-8").splitlines()
    held_lines = held.read_text(encoding="utf-8").splitlines()
    assert len(train_lines) + stats.heldout_sentences == 3000
    assert stats.heldout_sentences >= 5
    assert len(held_lines) == 5
    assert stats.heldout_clauses == 5
    assert not set(held_lines) & set(train_lines)
```

- [ ] **Step 3: 运行测试确认失败**

Run: `uv run --directory tools/corpus pytest -q`
Expected: `ModuleNotFoundError: lingxi_corpus`。

- [ ] **Step 4: 实现**

`tools/corpus/lingxi_corpus/sources.py`：

```python
"""sources.toml：所有外部数据的固定版本。"""

from __future__ import annotations

import tomllib
from dataclasses import dataclass
from pathlib import Path

KINDS = ("hf", "git")


@dataclass(frozen=True)
class Source:
    name: str
    kind: str
    repo_or_url: str
    revision: str
    files: tuple[str, ...]
    license: str


def load_sources(path: Path) -> list[Source]:
    data = tomllib.loads(Path(path).read_text(encoding="utf-8"))
    sources = []
    for name, entry in data.items():
        kind = entry["kind"]
        if kind not in KINDS:
            raise ValueError(f"{name}: unknown kind {kind!r}, expected one of {KINDS}")
        sources.append(
            Source(
                name=name,
                kind=kind,
                repo_or_url=entry["repo"] if kind == "hf" else entry["url"],
                revision=entry["revision"],
                files=tuple(entry["files"]),
                license=entry["license"],
            )
        )
    return sources
```

`tools/corpus/lingxi_corpus/download.py`：

```python
"""下载：HF 数据集文件按 revision，git 仓库浅取指定 commit。已存在且版本一致则跳过。"""

from __future__ import annotations

import subprocess
from pathlib import Path

from huggingface_hub import hf_hub_download

from .sources import Source

STAMP = ".lingxi-revision"


def download_all(sources: list[Source], raw_dir: Path) -> None:
    for source in sources:
        target = Path(raw_dir) / source.name
        if source.kind == "hf":
            _download_hf(source, target)
        else:
            _fetch_git(source, target)


def _download_hf(source: Source, target: Path) -> None:
    target.mkdir(parents=True, exist_ok=True)
    for filename in source.files:
        if (target / filename).exists():
            print(f"{source.name}: {filename} exists, skip")
            continue
        print(f"{source.name}: downloading {filename} @ {source.revision[:12]}")
        hf_hub_download(
            repo_id=source.repo_or_url,
            filename=filename,
            repo_type="dataset",
            revision=source.revision,
            local_dir=target,
        )


def _fetch_git(source: Source, target: Path) -> None:
    stamp = target / STAMP
    if stamp.exists() and stamp.read_text().strip() == source.revision:
        print(f"{source.name}: at {source.revision[:12]}, skip")
        return
    target.mkdir(parents=True, exist_ok=True)
    if not (target / ".git").exists():
        _git(target, "init", "-q")
    print(f"{source.name}: fetching {source.revision[:12]}")
    _git(target, "fetch", "-q", "--depth", "1", source.repo_or_url, source.revision)
    _git(target, "checkout", "-q", "--force", "FETCH_HEAD")
    stamp.write_text(source.revision + "\n")


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(cwd), *args], check=True)
```

`tools/corpus/lingxi_corpus/clean.py`：

```python
"""清洗：读 parquet / jsonl.gz，繁转简，切句，过滤，去重，一行一句。"""

from __future__ import annotations

import gzip
import json
import re
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from pathlib import Path

import pyarrow.parquet as pq

CJK = re.compile(r"[㐀-䶿一-鿿]")
SPLIT = re.compile(r"[。！？；\n]")
MIN_CHARS = 4
MAX_CHARS = 200
MIN_CJK_RATIO = 0.8


@dataclass
class CleanStats:
    docs: int = 0
    sentences: int = 0
    duplicates: int = 0


def is_good(sentence: str) -> bool:
    n = len(sentence)
    if n < MIN_CHARS or n > MAX_CHARS:
        return False
    return len(CJK.findall(sentence)) / n >= MIN_CJK_RATIO


def sentences(text: str, t2s: Callable[[str], str]) -> Iterator[str]:
    for piece in SPLIT.split(t2s(text)):
        piece = piece.strip()
        if piece and is_good(piece):
            yield piece


def iter_wiki_texts(paths: Iterable[Path], limit: int | None) -> Iterator[str]:
    seen = 0
    for path in paths:
        for batch in pq.ParquetFile(path).iter_batches(columns=["text"], batch_size=1024):
            for text in batch.column("text").to_pylist():
                if limit is not None and seen >= limit:
                    return
                seen += 1
                yield text


def iter_lccc_texts(paths: Iterable[Path], limit: int | None) -> Iterator[str]:
    """每行一段对话（JSON 数组），每句字与字之间有空格；去掉全部空白。"""
    seen = 0
    for path in paths:
        with gzip.open(path, "rt", encoding="utf-8") as f:
            for line in f:
                if limit is not None and seen >= limit:
                    return
                seen += 1
                for utterance in json.loads(line):
                    yield "".join(utterance.split())


def clean(texts: Iterable[str], out_path: Path, t2s: Callable[[str], str]) -> CleanStats:
    stats = CleanStats()
    seen: set[int] = set()
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as out:
        for text in texts:
            stats.docs += 1
            for sentence in sentences(text, t2s):
                key = hash(sentence)
                if key in seen:
                    stats.duplicates += 1
                    continue
                seen.add(key)
                stats.sentences += 1
                out.write(sentence + "\n")
    return stats


def opencc_t2s() -> Callable[[str], str]:
    import opencc

    return opencc.OpenCC("t2s").convert
```

`tools/corpus/lingxi_corpus/heldout.py`：

```python
"""留出：按句子哈希取 1%，从训练集剔除；留出句按非 CJK 字符切成 4–40 字的短句给评测。"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from pathlib import Path

NON_CJK = re.compile(r"[^㐀-䶿一-鿿]+")
MIN_CLAUSE = 4
MAX_CLAUSE = 40
HELDOUT_MOD = 100


@dataclass
class SplitStats:
    train: int = 0
    heldout_sentences: int = 0
    heldout_clauses: int = 0


def is_heldout(sentence: str) -> bool:
    digest = hashlib.blake2b(sentence.encode("utf-8"), digest_size=8).digest()
    return int.from_bytes(digest, "big") % HELDOUT_MOD == 0


def clauses(sentence: str) -> list[str]:
    return [c for c in NON_CJK.split(sentence) if MIN_CLAUSE <= len(c) <= MAX_CLAUSE]


def split(all_path: Path, train_path: Path, heldout_path: Path, cap: int = 20000) -> SplitStats:
    stats = SplitStats()
    train_path = Path(train_path)
    heldout_path = Path(heldout_path)
    train_path.parent.mkdir(parents=True, exist_ok=True)
    heldout_path.parent.mkdir(parents=True, exist_ok=True)
    with (
        Path(all_path).open("r", encoding="utf-8") as src,
        train_path.open("w", encoding="utf-8") as train,
        heldout_path.open("w", encoding="utf-8") as held,
    ):
        for line in src:
            sentence = line.rstrip("\n")
            if not sentence:
                continue
            if not is_heldout(sentence):
                stats.train += 1
                train.write(sentence + "\n")
                continue
            stats.heldout_sentences += 1
            for clause in clauses(sentence):
                if stats.heldout_clauses >= cap:
                    break
                stats.heldout_clauses += 1
                held.write(clause + "\n")
    return stats
```

`tools/corpus/lingxi_corpus/cli.py`：

```python
"""命令行入口：download / clean-wiki / clean-lccc / heldout。"""

from __future__ import annotations

import argparse
from pathlib import Path

from .clean import clean, iter_lccc_texts, iter_wiki_texts, opencc_t2s
from .download import download_all
from .heldout import split
from .sources import load_sources


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="lingxi-corpus")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("download")
    p.add_argument("--sources", type=Path, required=True)
    p.add_argument("--raw", type=Path, required=True)

    for name in ("clean-wiki", "clean-lccc"):
        p = sub.add_parser(name)
        p.add_argument("--raw", type=Path, required=True)
        p.add_argument("--out", type=Path, required=True)
        p.add_argument("--limit", type=int, default=None)

    p = sub.add_parser("heldout")
    p.add_argument("--input", type=Path, required=True)
    p.add_argument("--train", type=Path, required=True)
    p.add_argument("--heldout", type=Path, required=True)
    p.add_argument("--cap", type=int, default=20000)

    args = parser.parse_args(argv)
    if args.command == "download":
        download_all(load_sources(args.sources), args.raw)
    elif args.command == "clean-wiki":
        paths = sorted((args.raw / "wikipedia").rglob("*.parquet"))
        stats = clean(iter_wiki_texts(paths, args.limit), args.out, opencc_t2s())
        print(f"wiki: {stats}")
    elif args.command == "clean-lccc":
        paths = sorted((args.raw / "lccc").glob("*.jsonl.gz"))
        stats = clean(iter_lccc_texts(paths, args.limit), args.out, opencc_t2s())
        print(f"lccc: {stats}")
    elif args.command == "heldout":
        print(f"heldout: {split(args.input, args.train, args.heldout, args.cap)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
```

`.gitignore` 追加：

```
tools/corpus/.venv/
__pycache__/
.pytest_cache/
```

- [ ] **Step 5: 运行测试确认通过**

Run: `uv run --directory tools/corpus pytest -q`
Expected: 全部通过（首次运行 uv 会创建 `.venv` 并安装钉死的依赖，需要网络；`opencc` 与 `pyarrow` 有 macOS arm64 轮子）。再跑 `uv run --directory tools/corpus python -m lingxi_corpus.cli --help` 确认入口可用。

- [ ] **Step 6: 提交**

```bash
git add .gitignore tools/corpus
git commit -m "feat(corpus): 下载、繁转简切句、留出的 Python 流水线"
```

---

### Task 17: `Makefile`、许可材料、构建配方、CI 与文档

**Files:**
- Create: `Makefile`
- Create: `assets/licenses/pinyin-data/{LICENSE,SOURCE.md}`、`assets/licenses/phrase-pinyin-data/{LICENSE,SOURCE.md}`、`assets/licenses/lccc/SOURCE.md`（若能拿到 LICENSE 文件也放进来）、`assets/licenses/wikipedia/{LICENSE-CC-BY-SA-3.0.txt,SOURCE.md}`、`assets/licenses/rime-ice/SOURCE.md`（GPL 全文在 Task 18 下载后从 `data/raw/rime-ice/LICENSE` 复制为 `assets/licenses/rime-ice/LICENSE`）
- Create: `docs/data/base-lx-recipe.md`
- Modify: `.github/workflows/ci.yml`
- Modify: `README.md`、`CLAUDE.md`

**Interfaces:**
- Consumes: Task 6–16 的所有子命令与 Python 入口。
- Produces: `make download | corpus | vocab | counts | seed | base | keys | all | check`，`LIMIT=N` 只取前 N 篇/段做开发迭代。

- [ ] **Step 1: Makefile**

```make
# 数据生产流水线。全部产物在 data/（gitignore）。用法：make all；开发迭代：make all LIMIT=3000
DATA    ?= data
RAW     := $(DATA)/raw
CORPUS  := $(DATA)/corpus
GEN     := $(DATA)/generated
OUT     := $(DATA)/out
LIMIT   ?=
LIMIT_FLAG := $(if $(LIMIT),--limit $(LIMIT),)

PY      := uv run --directory tools/corpus python -m lingxi_corpus.cli
LXB     := cargo run --release -q -p lx-build --
LINGXI  := cargo run --release -q -p lingxi-cli --
# $(PY) 的工作目录是 tools/corpus，所以这个路径相对它；其余路径相对仓库根。
SOURCES := sources.toml
RIME    := $(RAW)/rime-ice
PYD     := $(RAW)/pinyin-data
PHR     := $(RAW)/phrase-pinyin-data

# 与 sources.toml 一致；写进 META 与 NOTICE。
V_RIME  := 158d8a21
V_PYD   := 923b108d
V_PHR   := cee0ed6e
V_WIKI  := 20231101.zh@b04c8d1c
V_LCCC  := base@5bd582fa

.PHONY: all download corpus vocab counts seed base keys check clean-data

all: seed base keys check

download:
	$(PY) download --sources $(SOURCES) --raw ../../$(RAW)

corpus: download
	$(PY) clean-wiki --raw ../../$(RAW) --out ../../$(CORPUS)/wiki.all.txt $(LIMIT_FLAG)
	$(PY) clean-lccc --raw ../../$(RAW) --out ../../$(CORPUS)/lccc.all.txt $(LIMIT_FLAG)
	$(PY) heldout --input ../../$(CORPUS)/wiki.all.txt --train ../../$(CORPUS)/wiki.txt --heldout ../../$(CORPUS)/heldout-wiki.txt
	$(PY) heldout --input ../../$(CORPUS)/lccc.all.txt --train ../../$(CORPUS)/lccc.txt --heldout ../../$(CORPUS)/heldout-lccc.txt

vocab: download
	$(LXB) import-rime \
	  --dict $(RIME)/cn_dicts/8105.dict.yaml \
	  --dict $(RIME)/cn_dicts/base.dict.yaml \
	  --dict $(RIME)/cn_dicts/ext.dict.yaml \
	  --dict $(RIME)/cn_dicts/tencent.dict.yaml \
	  --dict "$(RIME)/cn_dicts/others.dict.yaml:叠字" \
	  --char-table $(RIME)/cn_dicts/8105.dict.yaml \
	  --char-fallback $(PYD)/pinyin.txt \
	  --phrases $(PHR)/pinyin.txt \
	  --out $(GEN)/vocab-base.tsv --report $(GEN)/import-base.md
	$(LXB) import-seed --tghz $(PYD)/kTGHZ2013.txt --primary $(PYD)/kMandarin_8105.txt \
	  --phrases $(PHR)/pinyin.txt --out $(GEN)/vocab-seed.tsv

counts: corpus vocab
	$(LXB) count --vocab $(GEN)/vocab-base.tsv --corpus $(CORPUS)/wiki.txt --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/base
	$(LXB) count --vocab $(GEN)/vocab-seed.tsv --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/seed

seed: counts
	$(LXB) pack --vocab $(GEN)/vocab-seed.tsv --counts $(GEN)/counts/seed --out $(OUT)/seed.lx \
	  --name seed --license "MIT AND Unicode-3.0" \
	  --attribution "lingxi seed.lx: pinyin-data (Unihan kTGHZ2013 / kMandarin_8105), phrase-pinyin-data, language model from LCCC-base" \
	  --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "LCCC=$(V_LCCC)=MIT" \
	  --report $(GEN)/report-seed.md --notice $(OUT)/NOTICE-seed.txt --probe 我 --probe 你 --probe 好

base: counts
	$(LXB) pack --vocab $(GEN)/vocab-base.tsv --counts $(GEN)/counts/base --out $(OUT)/base.lx \
	  --name base --license GPL-3.0-only \
	  --attribution "lingxi base.lx: rime-ice dictionaries (GPL-3.0-only), readings from pinyin-data / phrase-pinyin-data, language model from Chinese Wikipedia and LCCC-base" \
	  --source "rime-ice=$(V_RIME)=GPL-3.0-only" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" \
	  --source "wikipedia-zh=$(V_WIKI)=CC-BY-SA-3.0" --source "LCCC=$(V_LCCC)=MIT" \
	  --report $(GEN)/report-base.md --notice $(OUT)/NOTICE-base.txt --probe 我 --probe 你 --probe 好 --probe 的

keys: counts
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(CORPUS)/heldout-wiki.txt --out $(CORPUS)/heldout-wiki.tsv
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(CORPUS)/heldout-lccc.txt --out $(CORPUS)/heldout-lccc.tsv

check:
	@seed=$$(wc -c < $(OUT)/seed.lx); base=$$(wc -c < $(OUT)/base.lx); \
	echo "seed.lx $$seed bytes, base.lx $$base bytes"; \
	test $$seed -le 8388608 || { echo "FAIL: seed.lx over 8MB"; exit 1; }; \
	test $$base -le 41943040 || echo "WARN: base.lx over 40MB (spec allows up to 60MB pending eval)"; \
	test $$base -le 62914560 || { echo "FAIL: base.lx over 60MB"; exit 1; }
	$(LINGXI) query nihao --dict $(OUT)/base.lx --limit 3
	$(LINGXI) query hcde --scheme xiaohe --dict $(OUT)/base.lx --limit 3
	$(LXB) report $(OUT)/base.lx --word 我 --top 10

clean-data:
	rm -rf $(CORPUS) $(GEN) $(OUT)
```

（`$(PY)` 用 `--directory tools/corpus` 切了工作目录，所以给 Python 的路径加 `../../`、`--sources` 直接是 `sources.toml`；给 Rust 的路径按仓库根。Tab 缩进是 make 的硬要求。）

- [ ] **Step 2: 许可材料**

用 `curl` 从钉死的 commit 取许可文本（这是本任务唯一的联网）：

```bash
mkdir -p assets/licenses/{pinyin-data,phrase-pinyin-data,lccc,wikipedia,rime-ice}
curl -fsSL https://raw.githubusercontent.com/mozillazg/pinyin-data/923b108dc5d45dee061324c011b478fb649f8b73/LICENSE -o assets/licenses/pinyin-data/LICENSE
curl -fsSL https://raw.githubusercontent.com/mozillazg/phrase-pinyin-data/cee0ed6e6e4898580cafd2bd5e3723e20b214aa0/LICENSE -o assets/licenses/phrase-pinyin-data/LICENSE
curl -fsSL https://creativecommons.org/licenses/by-sa/3.0/legalcode.txt -o assets/licenses/wikipedia/LICENSE-CC-BY-SA-3.0.txt
curl -fsSL https://raw.githubusercontent.com/thu-coai/CDial-GPT/master/LICENSE -o assets/licenses/lccc/LICENSE || echo "CDial-GPT has no LICENSE file at this path; record that in SOURCE.md"
head -3 assets/licenses/pinyin-data/LICENSE assets/licenses/phrase-pinyin-data/LICENSE
```

每个目录的 `SOURCE.md` 按这个模板写（实际值来自 `sources.toml` 与 curl 结果，不要编造版权行）：

```markdown
# <来源名>

- 上游：<URL>
- 钉死版本：<commit / revision>
- 许可：<SPDX>（依据：仓库 LICENSE 文件 / HF 数据集卡 `license:` 字段）
- 取用范围：<哪些文件、用于 seed.lx 还是 base.lx、以何种形式进入（词条 / 读音 / 统计计数）>
- 说明：<已知的来源风险或备注>
```

必须写清的事实：
- `pinyin-data`：MIT；`kTGHZ2013.txt`、`kMandarin_8105.txt` 来自 Unihan（Unicode 许可，SPDX `Unicode-3.0`），`pinyin.txt` 只用于 base.lx 的字表回退。
- `phrase-pinyin-data`：MIT；只用 `pinyin.txt`；**不用** `large_pinyin.txt`（含 CC-BY-SA 的 CC-CEDICT）。
- `lccc`：HF 数据集卡（`silver/lccc` 与 `thu-coai/lccc`）声明 `license: mit`；上游 https://github.com/thu-coai/CDial-GPT；只进入统计计数；若 curl 没拿到 LICENSE 文件，如实写「未找到独立 LICENSE 文件，依据数据集卡」。
- `wikipedia`：CC-BY-SA-3.0 与 GFDL 双许可；只进入 base.lx 的统计计数；base.lx 以 GPL-3.0-only 分发（CC-BY-SA 3.0 → GPLv3 单向相容仅对 4.0 成立，3.0 文本本身不复制进产物，只有词频统计），NOTICE 里署名维基百科贡献者。
- `rime-ice`：GPL-3.0-only；commit `158d8a21…`；取 `cn_dicts/{8105,base,ext,tencent}` 与 `others` 的「叠字」段；上游「华宇野风系统词库」来源不清（spec §13），base.lx 不进安装包、只走下载。

- [ ] **Step 3: 构建配方 `docs/data/base-lx-recipe.md`**

```markdown
# base.lx / seed.lx 构建配方

本文是 spec §9.4 要求的合规包：任何人按这里的步骤能从钉死的输入复现同一个 `build_id`。

## 前置
- Rust 1.96.0（`rust-toolchain.toml`），`cargo build --release -p lx-build`
- uv ≥ 0.12，Python ≥ 3.12（uv 自动装）
- 网络：huggingface.co 与 github.com；约 2.1GB 下载
- 磁盘约 15GB，内存 16GB 以上（`count` 峰值见 report）

## 步骤
1. `make download` —— 版本全部来自 `tools/corpus/sources.toml`
2. `make corpus` —— 繁转简、切句、去重、留出 1%
3. `make vocab` —— rime-ice → `vocab-base.tsv`；pinyin-data + phrase-pinyin-data → `vocab-seed.tsv`
4. `make counts` —— 两遍一元最大概率切词统计
5. `make seed base keys` —— 打包与留出集按键
6. `make check` —— 体积门禁与冒烟查询

`make all` 串起 5 与 6；`make all LIMIT=3000` 只取前 3000 篇/段做流水线自检（产物不能分发）。

## 产物
- `data/out/seed.lx`（随 App 打包，MIT AND Unicode-3.0）与 `data/out/NOTICE-seed.txt`
- `data/out/base.lx`（GPL-3.0-only，**不进 App Store 包**，宿主首启下载）与 `data/out/NOTICE-base.txt`
- `data/generated/report-{seed,base}.md`（副本入库到 `docs/data/reports/`）
- `data/corpus/heldout-{wiki,lccc}.tsv`（评测集，分期 3 用）

## 分发规则
- base.lx 与 NOTICE-base.txt 必须一起分发；下载页要链接本仓库（含配方与 rime-ice 的 GPL 全文）。
- 改 `sources.toml`、`Makefile` 参数或 lx-build 算法都会改变 `build_id`；报告里的 `build_id` 与 `.lx` Header 一致。

## 参数
见 spec 附录 B；Makefile 使用 lx-build 的默认值：λ 0.8、κ 1、二元最小次数 3、每前词最多 512 后继、词条上限 60 万、多音字最小计数 5、切词 2 遍、留出每集 2 万句。
```

- [ ] **Step 4: CI、README、CLAUDE.md**

`.github/workflows/ci.yml` 在 `cargo audit` 之后加：

```yaml
      - uses: astral-sh/setup-uv@v6
      - run: uv run --directory tools/corpus pytest -q
```

`README.md`：crate 列表加 `lingxi-lm`（只读语言模型）与 `tools/lx-build`、`tools/corpus`；加一节「数据生产」：`make all` 与 `docs/data/base-lx-recipe.md` 的链接；「计划 2 交付」一句。

`CLAUDE.md`：硬约束加一条「测试固定件、样例、注释不得复制 rime-ice 内容；GPL 数据只经 `lx-build import-rime` 运行时读取」；常用命令加 `make all LIMIT=3000` 与 `uv run --directory tools/corpus pytest -q`。

- [ ] **Step 5: 验证**

Run:

```bash
make -n all | head -20
cargo test --workspace
uv run --directory tools/corpus pytest -q
ls assets/licenses/*/
```

Expected: `make -n` 打印正确展开的命令（路径、`../../` 前缀、`--source` 值）；测试全绿；每个许可目录至少有 `SOURCE.md`。

- [ ] **Step 6: 提交**

```bash
git add Makefile assets/licenses docs/data/base-lx-recipe.md .github/workflows/ci.yml README.md CLAUDE.md
git commit -m "chore: 数据流水线 Makefile、许可材料、构建配方与 CI"
```

---

### Task 18: 真实构建与验收

**Files:**
- Create: `assets/licenses/rime-ice/LICENSE`（从 `data/raw/rime-ice/LICENSE` 复制，GPL-3.0 全文）
- Create: `docs/data/reports/<日期>-seed.md`、`docs/data/reports/<日期>-base.md`、`docs/data/reports/<日期>-import-base.md`
- Modify: `README.md`（真实体积与条数）
- 产物（不入库）：`data/out/{seed.lx,base.lx,NOTICE-*.txt}`、`data/corpus/heldout-*.tsv`

**Interfaces:**
- Consumes: 全部前置任务。
- Produces: 验收证据。本任务联网、耗时（下载约 2.1GB，全量清洗与统计估计 30–90 分钟）。

- [ ] **Step 1: 小规模自检**

```bash
cargo build --release -p lx-build -p lingxi-cli
make download
make all LIMIT=3000
```

Expected: 每一步成功；`make check` 打印体积并跑通两条查询（小规模下的候选顺序不作要求）。任何一步失败先修工具再继续——修复按 fix/feat 单独提交。

- [ ] **Step 2: 全量构建**

```bash
make clean-data
time make all 2>&1 | tee data/generated/build.log
cp data/raw/rime-ice/LICENSE assets/licenses/rime-ice/LICENSE
```

Expected：
- `seed.lx ≤ 8MB`。
- `base.lx ≤ 40MB`；若在 40–60MB 之间，记录并接受（spec §6.5 允许，评测后再定）；若超过 60MB，先把 `base` 目标的 `--max-successors` 降到 256 重建，仍超再把 `--max-entries` 降到 500000，每次都记录到报告副本里。
- `lingxi query nihao --dict data/out/base.lx` 首选「你好」；`hcde --scheme xiaohe` 首选「好的」（后者是期望，不是门禁：不满足就记入报告，留给分期 3 的排序调参）。
- `lx-build report data/out/base.lx --word 我` 的前 10 后继含「们」「的」「是」中至少两个。
- `data/corpus/heldout-wiki.tsv` 与 `heldout-lccc.tsv` 各接近 2 万行，`keys` 的 dropped 比例 < 5%。

- [ ] **Step 3: 报告入库**

```bash
mkdir -p docs/data/reports
d=$(date +%Y-%m-%d)
cp data/generated/report-seed.md docs/data/reports/$d-seed.md
cp data/generated/report-base.md docs/data/reports/$d-base.md
cp data/generated/import-base.md docs/data/reports/$d-import-base.md
```

在 `docs/data/reports/$d-base.md` 末尾追加一节「验收」：耗时（`time` 输出）、`count` 峰值内存（`/usr/bin/time -l` 的 `maximum resident set size`，可单独重跑 `make counts` 取得）、三条冒烟查询的实际输出、`keys` 的 kept/dropped、与 spec §6.5 估算的对比（词条数、二元对数、体积）。

`README.md` 写上真实数字：seed/base 的条数、二元对数、体积。

- [ ] **Step 4: 全部门禁**

```bash
cargo fmt --all --check
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
uv run --directory tools/corpus pytest -q
find crates tools -name '*.rs' | xargs wc -l | sort -n | tail -5
```

Expected: 全绿；最长文件 ≤ 400 行（上限 800）。禁止运行 `xcode-select --install` 或任何系统级安装。

- [ ] **Step 5: 提交**

```bash
git add assets/licenses/rime-ice/LICENSE docs/data/reports README.md
git commit -m "docs: 真实构建报告与验收数字"
```

---

## 计划自审记录

**Spec 覆盖**：§5.3 `lingxi-lm`/tools → Task 2、6–15；§6.1 META 第一节 → Task 1、15；§6.2 全部分节含 SSUC 与 flags → Task 2、3、15；§6.4 读取端 → Task 2、4；§9.1 两份数据 → Task 9、17、18；§9.2 每一条 → 子命令 Task 6–15，读音推导 Task 8，先验 Task 6/8/9/13，切词 Task 10–11，一元融合 Task 13，剪枝 Task 13–14，报告与 NOTICE Task 15；§9.3 → Task 16–17；§9.4 → Task 17–18；§11.1 lingxi-lm 与数据工具测试 → 各任务；§12 分期 2 → Task 18。未覆盖且刻意留给后续：`lingxi-cli eval/bench`（分期 3）、`hand-200.tsv`（分期 3）。

**占位扫描**：无 TBD/TODO；每个代码步骤都有完整代码；Task 17 的 SOURCE.md 是模板加必须写清的事实清单，不是占位。

**类型一致性**：`VocabEntry` 五字段贯穿 Task 6–15；`ScoredEntry`（Task 3）被 Task 13/15 使用；`LmTables::from_rows(Vec<Vec<(u32, f32)>>, Vec<(u32, f32)>)`（Task 2）被 Task 14 使用；`slot_map` 的 `HashMap<(String, Vec<u16>), f32>` 与 `Scored.priors` 同型；`Lexicon::{from_weights, from_counts, segment, id_of, text_of}` 在 Task 10 定义、11/12 使用；`Scheme::encode` 在 Task 5 定义、12 使用；`Base.lm` 在 Task 4 定义、15 的集成测试使用；`Meta { params, sources }` 在 Task 1 定义、15 使用。

**已知取舍**（执行时不要「修复」）：
- `count` 的 `bigram.tsv` 只写次数 ≥ 3 的对：拆分只会让次数变小，最终结果不变。
- `LanguageModel::from_container` 不扫描 `BSUC` 段内有序性，乱序只导致查不到。
- 单字不在词表里的字在切词时是 `Break`，含这类字的多字词永远切不出来（报告的 `breaks` 数能看出规模）。
- `Lexicon` 的 id 每次运行不同，所以所有输出文件按文本排序，不按 id。
- `xiaohe` 的 `lo` 编成 `lo` 但解码回 `luo`。
