# Lingxi 单仓库与内部命名统一设计

- 日期：2026-10-06
- 状态：用户已批准设计，进入迁移实施
- 范围：仓库边界、Rust workspace 路径、Cargo/Rust crate 命名与文档治理
- 不包含：Swift UI 功能、云端 AI 功能、FFI 语义重设计、产品功能重构

## 1. 目标

Lingxi 是一个完整产品。当前父仓库 `Lingxi/` 与独立 Rust 仓库 `lingxi-core/` 的分离源于旧的 Open Core 方案：Rust 核心公开，平台 UI 私有。新的产品决策是代码最终全部开源，当前只因项目尚未成熟而暂时私有；官方签名发行、更新支持和 Lingxi Cloud 负责商业化。

本次迁移解决历史仓库边界与产品边界不一致的问题：

- 只保留一个 Git 仓库，根仓库命名为 `Lingxi`。
- Rust workspace 作为根仓库中的 `core/` 子目录。
- 内部目录、Cargo package 名和 Rust crate 名不再重复 `lingxi-` 前缀。
- 保留已完成 Rust 代码和两仓库的可追溯历史。
- 当前仍只做本地迁移，不 push、不公开、不删除旧远端。

## 2. 目标结构

```text
Lingxi/
├── .git/
├── CLAUDE.md
├── README.md
├── docs/
├── core/
│   ├── Cargo.toml
│   ├── crates/
│   │   ├── engine/
│   │   ├── ai/
│   │   ├── format/
│   │   ├── pinyin/
│   │   ├── dict/
│   │   ├── lm/
│   │   ├── learning/
│   │   └── ffi/
│   ├── tools/
│   ├── docs/
│   ├── assets/
│   └── CLAUDE.md
├── apple/
└── ...
```

`apple/` 只作为未来 Swift 宿主的预留边界，本次不创建空目录，也不把 Swift 伪装成 Cargo workspace member。Cargo workspace 继续由 `core/Cargo.toml` 管理。

命名映射：

| 旧名称 | 新名称 |
|---|---|
| `lingxi-core/` | `core/` |
| `crates/lingxi-engine/` | `core/crates/engine/` |
| `crates/lingxi-ai/` | `core/crates/ai/` |
| `crates/lingxi-format/` | `core/crates/format/` |
| `crates/lingxi-pinyin/` | `core/crates/pinyin/` |
| `crates/lingxi-dict/` | `core/crates/dict/` |
| `crates/lingxi-lm/` | `core/crates/lm/` |
| `crates/lingxi-learning/` | `core/crates/learning/` |
| 规划中的 `crates/lingxi-ffi/` | `core/crates/ffi/` |

Cargo package 名和 Rust crate 名同步采用短名，例如 `engine` 与 `use engine::...`。本项目尚未对外发布稳定 crate API，现在完成重命名的迁移成本最低；公开发布前再改会产生外部依赖迁移成本。

## 3. 历史迁移

父仓库与 Rust 仓库没有共同祖先，不能用普通 fast-forward 合并。迁移必须保留两侧历史：

1. 在父仓库的独立迁移 worktree 中操作。
2. 导入 Rust 仓库目标分支的完整历史到 `core/` 路径，不复制文件后重新初始化 Git，也不 squash 掉 Rust 历史。
3. 目标 Rust 内容以已经完成验证的 `feat/voice-rust-kernel` 为准，避免回退已完成的语音内核。
4. 保存 Rust `main`、设计分支和相关 tag 的可追溯引用；过时 linked worktree 不作为普通源码复制。
5. 迁移完成并通过本地验收后，删除旧 `rootazero/lingxi-core` 远端；迁移期间保留本地来源 remote、原始 refs 和归档记录，确保删除前历史已导入目标仓库。

迁移提交只在新的父仓库分支 `refactor/unify-lingxi-repository` 中产生。父仓库原 `main` 不直接修改。

## 4. 文档和治理

根 `CLAUDE.md` 改为描述单仓库和未来公开治理，不再把目录边界当作开源边界。删除或改写：

- 父私有仓库与子公开仓库的旧边界说明。
- `lingxi-core/` 独立 `.git`、不嵌套、不做 submodule 的旧规则。
- `lingxi-core/` 整体忽略规则的旧前提。
- “其外全部私有”的旧 Open Core 表述。

`core/CLAUDE.md` 改为自包含的 Rust 子系统工程约束，不再依赖父目录私有 `../CLAUDE.md` 才能理解公开代码。所有路径引用按新布局更新：

- `lingxi-core/...` 文件路径改为 `core/...`。
- `lingxi-engine`、`lingxi-ai` 等包路径改为短名。
- 概念名称使用“Lingxi Rust core”或“Rust core”，不把旧目录名当作仓库名。
- 删除本机绝对路径；命令从仓库根通过 `--manifest-path core/Cargo.toml` 或在 `core/` 内执行。

未来公开前，整个 Git 历史、分支、tag、生成物、外部数据和敏感资料都必须按公开发布清单复核。当前私有阶段仍不得提交密钥、用户数据、token 或不可公开的运行记录。

## 5. 许可证和数据边界

本次不改变现有 Rust 代码的 MIT OR Apache-2.0 许可，不改变第三方数据的独立许可证。迁移中继续遵守：

- 不引入 GPL 代码。
- rime-ice 数据只通过既有导入流程使用，不提交原始词库、受限固定件或二进制 `.lx`。
- `data/`、`target/` 和生成的 `.lx` 继续忽略。
- 合并前后扫描 Git 历史与当前文件，避免把生成物或私有材料带入目标树。

## 6. 验收标准

迁移完成后必须满足：

1. 目标 worktree 只有一个顶层 `.git`，不存在嵌套 `core/.git`。
2. `core/Cargo.toml` 的 workspace members、package 路径、依赖和 Rust import 全部指向新短名。
3. `cargo metadata --manifest-path core/Cargo.toml --no-deps` 成功，且 workspace package 名不再以 `lingxi-` 开头。
4. 文档、脚本、Makefile 和 CI 不再引用旧的独立仓库路径或本机绝对路径。
5. `git diff --check`、格式检查、workspace 测试、clippy 和适用的 iOS target check 通过；所有 Cargo 命令遵守项目资源门禁并串行执行。
6. Git 历史能够追溯父仓库和 Rust 仓库的原始提交，迁移不是无历史复制。
7. 旧命名只允许出现在历史说明、迁移记录或必要的外部来源说明中，不得继续作为当前构建入口或目录名称。
8. 迁移分支工作树干净，并有明确的迁移提交。

## 7. 不在本次范围内的后续工作

- 不在本次迁移中实现 Swift 宿主或云端 AI。
- 不提升 Cargo workspace 到仓库根。
- 不改变 Rust crate 的算法、运行时边界或 FFI 契约。
- 不删除旧远端、旧分支或旧 worktree 的历史，清理在迁移验收后另行执行；旧 `rootazero/lingxi-core` 远端的删除是本次用户已批准的迁移收尾动作。
- 不在本次本地提交中公开 GitHub 仓库或推送远端。

## 8. 内部文件与 Python 模块命名收口（2026-10-06 修订）

用户新增批准：当前 tracked 子文件名和内部工程目录不再含 `lingxi`。根产品文档 `Lingxi_Architecture_Notes.md` 和根仓库名称 `Lingxi` 保留，不借路径重命名去除产品品牌。

- 当前 spec / plan 文件名去除 `lingxi-`，覆盖 `core/docs/` 和根 `docs/`；隐藏 SDD 工程记录目录采用 `2026-10-04-ai-voice-kernel/`。
- Python 工具采用 `core/tools/corpus/corpus/` 与 `core/tools/experiments/experiments/`；模块入口、imports、package 配置、锁文件、Makefile 和现行文档同步更新。
- 以 `git mv` 保留当前重命名关系，不重写旧提交中的路径。历史正文可以记录旧路径，但不能作为现行链接、命令或 import。
- 历史证据 JSON 的原始 argv / SHA 与构建收据 schema 的固定 `tool` 数据标识保留；它们不是当前模块入口。CLI 产品二进制和宿主共同资源锁不在本次源文件路径改名范围内。
- 命名收口阶段只静态核对并暂存；最终验收阶段按资源门禁执行 Cargo 与 Python 门禁，记录结果后提交。两个阶段都不 push、不操作远端，也不删除已有内容。
