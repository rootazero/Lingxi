# 灵犀（Lingxi）

意图感知输入系统：L1 确定性输入引擎始终离线可用，AI 只编排输入引擎；Swift 掌握平台，Rust 掌握语言引擎与编排状态机。

单仓库当前整体私有，成熟后整体公开。官方签名发行、更新支持与 Lingxi Cloud 负责商业化；目录分工不再代表公开边界。公开前须复核整个 Git 历史、第三方许可与敏感材料。

## 布局

- `core/`：Rust workspace，`core/Cargo.toml` 不提升到根。
- `core/crates/{engine,ai,format,pinyin,dict,lm,learning,cli}/`：短名 Cargo package / Rust crate；CLI 二进制仍叫 `lingxi`。
- `core/crates/ffi/`：未来唯一 C ABI 边界，尚未实现，不创建空目录。
- `core/tools/`、`core/assets/`、`core/docs/`：离线工具、受许可约束的数据样例与 Rust 文档。
- `docs/`：平台、仓库治理、决定与研究文档。
- `apple/`：未来 Swift 宿主边界，尚未落地，不创建空目录。

## 开发

Rust 规则与命令见 [core/CLAUDE.md](core/CLAUDE.md)，子系统说明见 [core/README.md](core/README.md)。命令先 `cd core`；也可从根使用 `cargo ... --manifest-path core/Cargo.toml`，但数据路径需相应调整。每条本地 Cargo 命令（含 fmt）遵守共同排他锁与 4 GiB 内存门槛，检查方式及清缓存规则见 Rust 工程规则。本轮迁移不运行 Cargo。

CI 位于根 `.github/workflows/ci.yml`，其命令工作目录为 `core/`。`core/target/`、`core/data/` 与 `.lx` 产物不入库；旧 linked worktree 与外部真实数据不复制进来。

当前治理以 [CLAUDE.md](CLAUDE.md) 和 [单仓库设计](docs/superpowers/specs/2026-10-06-monorepo-unification-design.md) 为准。历史命名与测量记录保留原始身份；本轮重命名与历史核对见 [迁移台账](docs/decisions/2026-10-06-repository-unification-rename.md)。Rust 代码继续采用 MIT OR Apache-2.0（许可全文在 `core/`）；第三方数据按各来源独立许可管理。
