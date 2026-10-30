# Lingxi FFI Host Catalog Runtime Wiring 实施计划

日期：2026-10-30
状态：待下一会话执行前审阅
基线：`origin/main` = `9b0e3cd`
当前实现分支：`engine-overhaul`
上一阶段 HEAD：`a0fe802`

## Goal

把上一阶段已经完成的 `LexiconCatalog → LexiconSnapshot → Base → Engine` adoption 能力接入实际 FFI host，使一个运行中的 `LxHost` 可以通过新的 additive refresh API 重新读取 catalog root，并在成功后发布新的 host frame。

本计划解决的具体断点是：`Engine::reload_snapshot` 已存在并有完整 core 测试，但 `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core/crates/ffi/src/host.rs:990-1060` 仍只接受基础词库路径和 domain 路径，生产 FFI host 没有 caller 使用 catalog snapshot adoption。

默认范围只包含已有 host 的 refresh。初始阶段从 catalog root 创建 host 需要新的 ABI/config 设计，单列为后续任务；本计划不改变旧 create ABI。

## Architecture

### 现状

- `LxHostConfig` 当前为 v5、size 112；v1–v5 解码和 offsets 已冻结。
- `lx_host_create` 与 `lx_host_create_with_domain` 通过 `dict_path`、domain paths 调用 `Base::open_with_domains`。
- `LxHostInner` 持有 `Engine`、`dict_path: CString`、host generation，以及 L2、AI、候选、切片、display order、mixed navigation 和 trusted target 状态。
- `invalidate_candidates()` 是现有统一失效入口，负责 `invalidate_l2`、candidate snapshot、slice store、AI candidate revision、display order、mixed view、navigation 和 trusted targets。
- `publish()` / `publish_frame()` 已有现成 frame 借用、分页和 generation 处理。
- `LxDictionaryInfo.dict_path` 当前借用 `LxHostInner.dict_path`。

### 目标链路

```text
LxBytes catalog_root
        │
        ▼
FFI path validation
        │
        ▼
lx_host_reload_catalog
        │
        ▼
Engine::reload_catalog(root)
        │
        ├── LexiconCatalog::new(root)
        ├── catalog.snapshot()
        └── Engine::reload_snapshot(root, snapshot)
                │
                ├── fallible Base construction
                ├── preserve host English/Emoji resources
                └── atomic Engine replacement
        │
        ▼
LxHostInner cache invalidation + source path update
        │
        ▼
new host generation + publish current frame
```

### 推荐接口

在核对现有 FFI 命名后，采用与下列契约等价的 additive API：

```rust
pub fn Engine::reload_catalog(
    &mut self,
    root: &Path,
) -> Result<Frame, engine::Error>

pub unsafe extern "C" fn lx_host_reload_catalog(
    host: *mut LxHost,
    catalog_root: LxBytes,
) -> LxStatus
```

`lx_host_reload_catalog` 返回状态；成功后调用方通过既有 `lx_host_current_frame` 获取当前 frame。这样不改变 `LxFrame` 的 ABI，也复用已有借用生命周期。

`Engine::reload_catalog` 是薄 convenience wrapper，不替换现有的显式 `reload_snapshot(root, snapshot)`，也不把 catalog 生命周期放入按键热路径。FFI 不需要新增对 `dict` crate 的直接 runtime 依赖。

### Active source path

增加明确的 host source-path 状态，建议采用：

- legacy mode：`LxDictionaryInfo.dict_path` 继续返回基础词库文件路径；
- catalog mode：返回当前 catalog root；
- 两者均由稳定的 `CString` 所有，不能借用调用方传入的 `LxBytes`。

如果现有 Swift/UI 契约不允许 `dict_path` 在 catalog mode 返回目录，必须在实现前改为新增 source-kind/path 契约；不得静默返回已经失效的旧基础词库路径。

## Scope

### Goals

- 增加 Engine catalog wrapper 和 typed catalog error mapping。
- 增加 additive FFI refresh API，不改 v1–v5 config、不改旧 create API。
- 串接 host 成功刷新后的全部状态失效、generation、frame publication 和 dictionary info。
- 证明刷新失败不会半更新 Engine 或 host。
- 通过 ABI layout、Rust FFI、真实 catalog、host lifecycle 和 end-to-end 测试。
- 更新 cbindgen 头文件和 API 文档。

### Non-goals

- 不实现 `lx_host_create_with_catalog`。
- 不把 catalog root 加入旧 `LxHostConfig`，不改变 `dict_path` 的 legacy 输入语义。
- 不修改 `.lx` 格式、词库 enable state 格式、学习数据、候选排序、L2/L3 行为或 AI wire 格式。
- 不增加后台同步、线程、异步 runtime、网络或时钟依赖。
- 不删除现有 public exports 或重写 host 生命周期。

### Anti-goals

- 不能在 FFI 入口开始时先清空可恢复的 host cache，再发现 catalog 无效。
- 不能只清 `cached_candidate_snapshot` 而遗留 L2 registrations、AI revision、display mapping、mixed view、navigation target 或 slice store。
- 不能把失败返回当成成功后再由宿主自行恢复；Rust API 必须保证失败原子性。
- 不能复用旧 `dict_path` 字段承载 catalog root。

## Constraints

- 所有代码只改当前 `engine-overhaul` worktree。
- 依赖方向保持现有结构；优先让 Engine wrapper 使用其已有 dict 依赖，避免 FFI 直接新增 dict runtime 依赖。
- FFI path 输入必须是绝对、UTF-8、非 NUL 路径；拒绝 null/空/相对/非法 UTF-8/含 NUL。
- `LexiconCatalog::new` 的 discovery/rejected/invalid snapshot 错误必须映射到稳定的 `LxStatus`，同时保留可诊断 detail 的既有错误机制。
- 任何新增 C ABI 入口必须有 `#[no_mangle]`、header 声明、cbindgen 输出、layout/invalid-input 测试和借用生命周期文档。
- 成功刷新仍保留 Engine 的 English/Emoji resources、learner 和 config；commit target 因旧 frame 失效而清除，宿主必须重新设置。
- catalog refresh 是显式调用，不在普通按键事件中扫描磁盘。

## Implementation tasks

### 1. Freeze the API and status contract

先读取并核对：

- `core/crates/ffi/src/abi.rs`
- `core/crates/ffi/src/host.rs`
- `core/crates/ffi/include/lingxi_track_a.h`
- `core/crates/ffi/tests/layout.rs`
- `core/crates/ffi/tests/host.rs`
- `core/crates/ffi/tests/host_domain.rs`
- `core/crates/engine/src/error.rs`
- `core/crates/dict/src/catalog.rs`

在实现前记录以下具体决定：

- refresh-only 是否作为本轮唯一范围；默认是。
- `LxDictionaryInfo.dict_path` catalog mode 的 active source 语义。
- refresh API 是 status-only + `lx_host_current_frame`，默认采用该方案。
- catalog errors 如何归入现有 `LxStatus`，detail 如何可见。
- host generation 是否每次成功内容变化只递增一次；same-content no-op 是否保持不变。

如果任何决定需要改变旧 ABI layout、旧 config 字段语义或初始 create 行为，停止并另写设计变更，不直接实现。

### 2. Add Engine catalog wrapper

修改范围预计：

- `core/crates/engine/src/engine.rs`
- `core/crates/engine/src/error.rs`
- 相关 engine tests

实现薄 wrapper：

1. `LexiconCatalog::new(root)`。
2. 取得 snapshot Arc。
3. 调用已有 `reload_snapshot(root, snapshot.as_ref())`。
4. 将 catalog error 映射为 typed Engine error。
5. 保证 catalog 打开失败和 Base 构建失败均不改变 Engine。

为 wrapper 增加测试：

- real catalog root with enabled base/domain；
- no base / multiple base / malformed payload；
- same fingerprint no-op；
- changed fingerprint increments once；
- learner/config/English/Emoji preservation。

### 3. Add host catalog source state and path validation

修改范围预计：

- `core/crates/ffi/src/host.rs`
- 必要时 `core/crates/ffi/src/decode.rs` 或现有 path helper

新增独立的 catalog source state，不复用旧 `dict_path` 输入字段作为目录：

- legacy mode 保留原基础词库 CString；
- catalog mode 成功后保存经过验证的 catalog root CString；
- `lx_host_dictionary_info` 使用统一 helper 返回当前 active source path。

路径校验必须在任何 Engine/host 状态变更前完成。输入失败只返回 `InvalidArgument` 或现有等价 status，并保持当前 frame/cache/source path。

### 4. Implement additive FFI refresh entry point

修改范围预计：

- `core/crates/ffi/src/host.rs`
- `core/crates/ffi/src/lib.rs`（若 export module 需要）
- `core/crates/ffi/include/lingxi_track_a.h`
- cbindgen config/generated header

成功路径的严格顺序：

1. 清理本次调用开始前必须失效的 borrowed output pointers，遵循现有 FFI 规则。
2. 校验 host、`LxBytes` header、路径编码和路径语义。
3. 调用 `engine.reload_catalog(root)`；在成功返回前不调用 `invalidate_candidates()`，不推进 host generation，不修改 source path。
4. Engine 成功后调用 `invalidate_candidates()`，清除旧 L2/AI/projection/navigation/slice 状态。
5. 更新 `preedit`、`truncated` 和 active source path。
6. 对成功的内容变化推进 host generation 一次；same-content no-op 保持既有 generation 语义并仍发布一致 frame。
7. 复用现有 `publish()` / `publish_frame()`，使 `lx_host_current_frame` 可立即读取新状态。

如果 `Engine::reload_catalog` 返回错误，除了本次 borrowed pointer 按 FFI 生命周期失效外，所有可观察的 host state 必须保持原值。

### 5. Add ABI and end-to-end tests

新增或扩展：

- `core/crates/ffi/tests/layout.rs`
- `core/crates/ffi/tests/host.rs`
- `core/crates/ffi/tests/host_domain.rs`
- 必要时 `core/crates/ffi/tests/catalog_refresh.rs`
- `core/crates/engine/tests/catalog_adoption.rs`

至少覆盖：

- v1–v5 `LxHostConfig` size/offset/version tests unchanged；
- new symbol header declaration and status contract；
- null host、null/empty root、relative root、invalid UTF-8、NUL path；
- real catalog with one base and multiple domains；
- changed domain visible after refresh；
- disabled domain disappears and re-enabled domain returns；
- same-content refresh does not advance Engine/host generation unnecessarily；
- failed discovery/invalid snapshot/missing payload preserves old frame, generation, preedit, source path, candidates, L2 state, AI state, navigation and trusted targets；
- successful refresh invalidates old candidate slice pointers and L2/AI/display projections；
- old `lx_host_create` and `lx_host_create_with_domain` tests remain unchanged and pass；
- `lx_host_dictionary_info` reports the documented active source path;
- learner/config/English/Emoji behavior survives refresh；
- after refresh, an old commit target is rejected/absent and a freshly set target works.

Test fixtures must write valid catalog manifests with correct `entry_count`, payload type and enabled state. Do not reuse a fixture with `entry_count: 0` for a real `LexiconCatalog::new` test unless the payload is empty by contract.

### 6. Regenerate headers and verify public surface

Use the repository’s documented cbindgen command from `core/crates/ffi/cbindgen.toml`. Verify:

- only the intended additive function appears;
- `LxHostConfig` and all existing structs retain size/offsets;
- generated header has correct comments and no unrelated churn;
- existing macOS build/header checks still pass.

Do not hand-edit generated C declarations if cbindgen is the source of truth.

### 7. Final validation and review

From the worktree root, with the memory guard required by project instructions:

```bash
cargo fmt --manifest-path /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/Cargo.toml --all -- --check
cargo test --manifest-path /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/Cargo.toml -p engine --test catalog_adoption
cargo test --manifest-path /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/Cargo.toml -p ffi --test layout --test host --test host_domain
cargo clippy --manifest-path /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/Cargo.toml --workspace --all-targets --all-features -- -D warnings
cargo test --manifest-path /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/Cargo.toml --workspace
git -C /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul diff --check
```

The final review must inspect:

- ABI compatibility and generated header diff;
- Engine/host failure atomicity;
- all cache invalidation paths;
- dictionary-info source semantics;
- no accidental use of old `dict_path` as catalog root;
- no ordinary key-path catalog scanning;
- no new runtime dependency or async machinery.

## Expected files

Likely files, subject to implementation evidence:

- `core/crates/engine/src/engine.rs`
- `core/crates/engine/src/error.rs`
- `core/crates/engine/tests/catalog_adoption.rs`
- `core/crates/ffi/src/host.rs`
- `core/crates/ffi/src/decode.rs` or existing path validation helper
- `core/crates/ffi/src/lib.rs`
- `core/crates/ffi/include/lingxi_track_a.h`
- `core/crates/ffi/tests/catalog_refresh.rs`
- `core/crates/ffi/tests/layout.rs`
- `core/crates/ffi/tests/host.rs`
- `core/crates/ffi/tests/host_domain.rs`
- `core/crates/ffi/cbindgen.toml` only if required
- this plan’s execution ledger

Do not modify `LxHostConfig` or old create functions unless a separately approved design explicitly expands this scope.

## Risks and rollback

- **Path semantics risk:** keep catalog root in separate source state and make dictionary info semantics explicit.
- **Partial host mutation:** call Engine wrapper before host cache invalidation and source update; add failure-state snapshots to tests.
- **Stale AI/navigation state:** route all success invalidation through `invalidate_candidates()` and test every projection family.
- **ABI drift:** additive function only; regenerate cbindgen header and run layout tests.
- **Initial catalog creation scope creep:** stop and create a separate design if initial host creation is required.

Rollback is by commit: revert the additive Engine wrapper, host refresh entry point, generated header, and tests without touching old config/create behavior.

## Deliverables

- One or more conventional commits implementing refresh-only catalog host wiring.
- Updated generated header and API documentation.
- Focused and full verification results.
- Independent review result.
- Explicit note that initial catalog-root host creation remains a separate follow-up unless separately approved.
