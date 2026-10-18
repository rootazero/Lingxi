# 设置 UI 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 macOS Track A 宿主里把散落的偏好收敛为「config.json 单一非敏感事实源 + Keychain API Key」+ NSSourceList 分类侧栏 UI，并让「输入方案切换 / 简拼开关 / 中英文标点」经 FFI 与受控入口（`Engine::set_scheme` / `lx_host_set_scheme` / `lx_host_set_jianpin`）生效，全程保持 AI 关闭 / 断网时仍是完整 L1 输入法。

**Architecture:** 分两条推进轨道。Rust 轨道先落地 2026-10-02 核心规范里本设置面唯一依赖的最小表面（方案元数据 `canonical_name`/`protocol_key`、`InputScheme::QuanPin | DoublePinyin(DoublePinyinScheme)`、`Engine::set_scheme`），再落地简拼开关（`EngineConfig.jianpin_enabled` + `EdgeOptions.abbrev`）与 `LxHostConfig` 版本化尾部字段 + 两个新 FFI 入口；Swift 轨道并行做 config.json/Keychain 收敛，再依次做侧栏骨架、方案/简拼下发、P4 标点。两条轨道只在 Task 6（FFI 镜像）处汇合。

**Tech Stack:** Rust（`core/` workspace：`pinyin`/`engine`/`ffi`，cbindgen 导出 C ABI）；Swift 6（macOS，AppKit，SPM 包 `apple/macos/Package.swift`）；`LingxiConfiguration`（Codable JSON）+ Keychain（`kSecClassGenericPassword`）。

**Spec:** `docs/superpowers/specs/2026-10-18-settings-ui-design.md`（本计划实现的规范）；前置核心语义依据 `docs/superpowers/specs/2026-10-02-multiple-double-pinyin-custom-mapping-design.md`（仅落地其 §2 类型模型、§8 切换、§9.5 注册元数据的子集，见 Task 1 边界）。

## Global Constraints

- 工作树 `/Volumes/TBU4/Workspace/Lingxi-settings-ui`，分支 `feat/settings-ui-r1`，HEAD `0682c18e91d5a3e6fd2419cb992c68b1134b37f4`；只在 `docs/superpowers/plans/` 之外改动 `core/` 与 `apple/` 源码，实施在 git worktree 内做、`--ff-only` 合回 main。
- Rust 全部 crate 不联网、不读时钟、不起线程、不调系统 API；`tokio` 不进任何 crate；unsafe 只在 `format` 与 `ffi`。
- Track A 单键 p99 ≤ 5ms、完全本地同步；AI 永不进入按键同步路径；方案切换 / 简拼 / 运行快照应用只由设置操作显式触发，不进入 `handle(_:)` 热路径。
- `Engine::set_scheme(&mut self, scheme: InputScheme) -> Frame` 当前在 main **尚不存在**，必须由 Task 2 实现，不得当作已存在引用。`CloudL2Gatekeeper`（`apple/macos/Sources/CloudAI/CloudL2Gatekeeper.swift`）是当前唯一存在的 gate 类型；**不存在** `CloudL2DirectGatekeeper` 类型，本计划任何任务不得引用或假设它。
- 禁止新增 `InputScheme::Jianpin` 或任何新方案枚举变体；简拼只做全拼 `Abbrev` 边开关。
- API Key 不进 config.json、不进日志 / 环境 / 正文 / 仓库 / 测试输出；`Authorization` 同禁。密码框 / 安全输入场景禁止触发网络类配置变更；「保存配置」不自动授权。
- 命名与文案用中文，标识符用英文；不新增英文产品名。
- 每任务提交 `<type>: <description>`（type ∈ feat/fix/refactor/docs/test/chore），不加署名行。

## Review Focus

1. **简拼关闭的边界**：输入声母单键（如 `h`）应消失 `Abbrev` 边，但同键的半音节 `Partial`（如 `ha` 作 `hang` 前缀）与双拼末尾单键仍存在。→ Task 3 测试 `jianpin_disabled_suppresses_abbrev_keeps_partial` 钉住。
2. **方案切换不丢上下文**：全拼↔小鹤切换后 `last_commit`、Learner、tick 保留，未上屏 composition 清空，行为相同方案切换是真 no-op（`config.scheme` 身份不变）。→ Task 2 测试 `set_scheme_clears_composition_keeps_context` 钉住。
3. **`LxHostConfig` 版本/大小兼容**：size 48/version 1 旧调用方缺 `jianpin_enabled` 时默认开启；size 56/version 2 读尾部字段；未知版本、过小 size、字段未完整包含返回结构化 `LxStatus::InvalidArgument`，不 panic、不读声明边界外。→ Task 4 测试 `host_config_v1_default_jianpin_on` 钉住。
4. **API Key 单一落点**：迁移后 config.json 不含明文 key，Keychain 是唯一凭据来源，`CloudAISettingsStore.save` 写 Keychain 不写 JSON，测试输出 / 日志不出现秘密。→ Task 5 测试 `cloudApiKey_lives_only_in_keychain` 钉住。
5. **P4 标点宽度**：中文模式中文标点默认全角、ASCII 字母与数字始终半角；英文模式标点半角；`Ctrl+.` 只切换当前模式的标点宽度。→ Task 9 测试 `chinese_punctuation_fullwidth_ascii_halfwidth` 钉住。

---

### Task 0: 修复已知 Swift 测试基线并建立安全测试隔离（前置 chore）

**Files:**
- Rewrite: `apple/macos/Tests/CloudAISafetyTests/CloudL2DirectGatekeeperTests.swift`（改测当前极简 `CloudL2Facts` / `CloudL2Gatekeeper`）
- Delete: `apple/macos/Tests/CloudAISafetyTests/CloudL2DirectGatekeeperRefreshTests.swift`（测试已移除的富门禁 API）
- Delete: `apple/macos/Tests/CloudAISafetyTests/CloudL2DirectProviderTests.swift`（当前 provider 的行为由 `AIProviderTests/CloudL2ProviderTests.swift` 覆盖）
- Delete: `apple/macos/Tests/CloudAISafetyTests/CloudL2DirectTransportTests.swift`（当前 transport 的行为由 `CloudAITests/CloudL2TransportTests.swift` 覆盖）
- Modify: `apple/macos/Tests/TrackBTests/CloudL2DirectTestSupport.swift`（`CloudL2DirectConsentPolicy` → `CloudL2ConsentPolicy`）
- Modify: `apple/macos/Tests/TrackBTests/CloudL2DirectSettingsTests.swift`（同上）
- Modify: `apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift`（同上）
- Modify: `apple/macos/Tests/CloudAITests/CloudL2DirectCodecTests.swift`（`CloudL2DirectConfiguration` → 当前 `CloudL2Configuration`）
- Modify: `apple/macos/Tests/TrackBTests/CloudL2DirectIntegrationTests.swift`（移除已删除的 `pendingCount` 断言，保留请求/取消的可观察断言）
- Modify: `apple/macos/Tests/TrackBTests/CloudL2DirectOwnCommitTests.swift`（同上）

**Interfaces:**
- 当前生产 gate 只有 `CloudL2Facts(aiEnabled:secureInputActive:mode:)`、`CloudL2Gatekeeper()`、`update(facts:configuration:)`、`isAdmissible()`、`register(stamp:config:deadlineMs:)`、`invalidateAll()`；不得恢复或假设 `nowMs`、`initialFacts`、`pendingCount`、`complete`、`resume` 等已删除富 API。
- 将测试中已不存在的 `CloudL2DirectGatekeeper`、`CloudL2DirectFacts`、`CloudL2DirectConfiguration`、`CloudL2DirectTransport`、`CloudL2DirectProvider`、`CloudL2DirectConsentPolicy` 及其旧构造/方法引用移除；codec 测试使用现有 `CloudL2Configuration`；集成测试不再读取已删除的 gate pending registry。
- 本任务只清理过时测试和测试符号，不改变 Cloud L2 生产逻辑；保留现有 `CloudL2ProviderTests`、`CloudL2TransportTests` 的生产覆盖。

- [ ] **Step 1: 写/更新基线检查**：`rg -n "CloudL2DirectGatekeeper|CloudL2DirectFacts|CloudL2DirectConfiguration|CloudL2DirectTransport|CloudL2DirectProvider|CloudL2DirectConsentPolicy|pendingCount|resume\(task:|complete\(" apple/macos/Tests` 只允许命中文件名/注释，不得剩旧 Swift 类型或旧富 API 引用；`CloudL2Direct` 文件名可保留历史命名。
- [ ] **Step 2: 写失败测试**：在 `CloudL2DirectGatekeeperTests.swift` 使用当前三字段 facts，覆盖默认关闭、cloud + AI enabled + 非安全输入开启、secure/local/AI off 关闭，并断言 `register` 与 `isAdmissible`。
- [ ] **Step 3: 实现** 重写当前 gate 测试、删除仅测移除 API 的文件、替换现有 consent policy 名称、更新 codec/config/integration 测试对当前类型和可观察行为的断言；不触碰 Sources。
- [ ] **Step 4: 运行确认**：`cd apple/macos && swift build` 必须 PASS；执行 `swift test --filter CloudL2GatekeeperTests`，若被 `L2SettingsStoreTests` 的 Task 5 前置失败阻塞，记录精确错误并由 Task 5/10 重跑全量；不得访问真实 API endpoint。
- [ ] **Step 5: 提交**

```bash
git add -A apple/macos/Tests/CloudAISafetyTests apple/macos/Tests/CloudAITests/CloudL2DirectCodecTests.swift apple/macos/Tests/TrackBTests/CloudL2DirectTestSupport.swift apple/macos/Tests/TrackBTests/CloudL2DirectSettingsTests.swift apple/macos/Tests/TrackBTests/CloudL2DirectIntegrationTests.swift apple/macos/Tests/TrackBTests/CloudL2DirectOwnCommitTests.swift apple/macos/Tests/TrackBTests/L2ConfigIntegrationTests.swift
git commit -m "fix(test): align Cloud L2 safety tests with current gate"
```

---

### Task 1: 方案元数据与 `InputScheme` 类型演进（Rust）

**Files:**
- Modify: `core/crates/pinyin/src/scheme.rs`（重写 `InputScheme` + 新增 `DoublePinyinScheme` / `BuiltinDoublePinyin`）
- Create: `core/crates/pinyin/src/registry.rs`（§9.5 单一注册元数据表）
- Modify: `core/crates/pinyin/src/lib.rs`（`pub use scheme::{InputScheme, DoublePinyinScheme, BuiltinDoublePinyin}; pub mod registry;`）
- Modify: all current `InputScheme::ShuangPin` / `.name()` / `EngineConfig` construction call sites found by `rg -n "InputScheme::ShuangPin|\.name\(\)|EngineConfig \{" core --glob '*.rs'`（至少包括 `core/crates/engine/src/{engine.rs,correction.rs,config.rs,lattice/arcs.rs}`, `core/crates/ffi/src/host/selection.rs`, `core/crates/cli/src/commands/eval/{json_report.rs,report.rs}`, `core/crates/learning/tests/engine_roundtrip.rs`）；`InputScheme` 失去 `Copy` 后同步改为显式 `clone()`/借用，所有 `EdgeOptions` 和 `EngineConfig` 字面量补齐新字段。
- Test: `core/crates/pinyin/src/scheme.rs`（模块内 `#[cfg(test)]`）

**Interfaces:**
- Consumes: 现有 `core/crates/pinyin/src/shuangpin::{Scheme, xiaohe::XIAOHE}` 作为小鹤内建行为来源（本任务**不**引入编译器/指纹/Custom，见下方边界）。
- Produces:
  - `pub enum InputScheme { QuanPin, DoublePinyin(DoublePinyinScheme) }`（`#[derive(Clone, Debug)]` + `Default`，**失去 `Copy`**，手写 `PartialEq`/`Eq` 按身份比较）
  - `pub struct DoublePinyinScheme(Repr)`（`#[derive(Clone, Debug)]`；`Repr::Builtin(BuiltinDoublePinyin)`，`Custom` 变体留待 2026-10-02 专属计划）
  - `pub enum BuiltinDoublePinyin { Xiaohe, Ziranma, Microsoft, Sogou }`（`#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)] #[non_exhaustive]`；本任务只有 `Xiaohe` 有表）
  - `impl DoublePinyinScheme { pub fn builtin(which: BuiltinDoublePinyin) -> Option<Self>; pub fn same_behavior(&self, other: &Self) -> bool; }`（`builtin(Xiaohe)` 为 `Some`，其余三值为 `None`）
  - `impl InputScheme { ... }` 的现有 `name()` 调用迁移：删除 `name()` 后，协议标识使用 `canonical_name().unwrap_or(...)` 或 `protocol_key()`；`PreparedCorrection.scheme` 不得继续声明为 `&'static str` 并接收 `Cow`，改为 `String`，在 `prepare` 处使用 `protocol_key().into_owned()`，`is_fresh(&self, revision: u64, scheme: &str, user_epoch: u32)` 比较字符串。
  - `core/crates/engine/src/lattice/arcs.rs`、`core/crates/engine/src/candidates/prefix.rs` 中按值接收 scheme 的 helper 要改为借用或对 `config.scheme` 显式 `clone()`；`EngineConfig` 不能继续 `derive(Copy)`，所有需要复制方案的地方显式 clone。

**边界（必须写入注释）**：本任务只落地 quanpin/xiaohe 两个内建方案的元数据与身份；`by_name`/`canonical_name`/`protocol_key` 只覆盖 `quanpin`/`xiaohe`。ziranma/microsoft/sogou 的编译表、编译器、`SchemeFingerprint`、`Custom`、readings/generation JSON v2、eval/bench 矩阵属 2026-10-02 专属计划，不在此实现。UI 的「自然码灰显占位」用 Swift 侧静态目录列表，不依赖 `by_name("ziranma")` 返回 `Some`。

- [ ] **Step 1: 写失败测试**（`core/crates/pinyin/src/scheme.rs`）

```rust
#[test]
fn metadata_and_identity() {
    let q = InputScheme::by_name("quanpin").unwrap();
    let x = InputScheme::by_name("xiaohe").unwrap();
    assert_eq!(q.canonical_name(), Some("quanpin"));
    assert_eq!(q.protocol_key(), "quanpin");
    assert_eq!(x.canonical_name(), Some("xiaohe"));
    assert_eq!(x.protocol_key(), "xiaohe");
    assert_eq!(InputScheme::by_name("ziranma"), None); // 占位，本计划无表
    assert_ne!(q, x);
    assert!(q.same_behavior(&q));
    assert!(!q.same_behavior(&x));
}

#[test]
fn delegates_edges() {
    let x = InputScheme::by_name("xiaohe").unwrap();
    let plain = EdgeOptions::PLAIN;
    assert_eq!(x.edges_at(b"hc", 0, &plain).len(), 1);
    assert_eq!(InputScheme::QuanPin.edges_at(b"hao", 0, &plain).len(), 3);
}
```

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p pinyin --lib metadata_and_identity`
Expected: FAIL（`canonical_name`/`protocol_key`/`same_behavior` 不存在）

- [ ] **Step 3: 实现 `InputScheme`/`DoublePinyinScheme`/`registry`**

`registry.rs` 提供静态元数据：`pub const BUILTIN_NAMES: &[(&str, &str)] = &[("quanpin", "全拼"), ("xiaohe", "小鹤")]`（协议名 + 显示名）。`DoublePinyinScheme::builtin(Xiaohe)` 返回包 `shuangpin::xiaohe::XIAOHE` 的句柄；`edges_at` 的 `DoublePinyin` 分支复用现有 `shuangpin::edges_at(&XIAOHE, ...)`。身份 `PartialEq` 按 `canonical_name()` 相等判定。实现过程中必须同步修复所有 `InputScheme` 失去 `Copy` 后的借用/clone 编译错误和所有 `EdgeOptions`/`EngineConfig` 字面量；不得只改 `scheme.rs`。

- [ ] **Step 4: 运行确认通过**

Run: `cargo test -p pinyin --lib && cargo test -p engine --lib && cargo test -p ffi --lib && cargo test -p cli --lib`
Expected: PASS；必须覆盖 `InputScheme` 失去 `Copy`、`ShuangPin` 改名、所有 `.name()` 调用点和 `PreparedCorrection.scheme` 的编译迁移，不得只运行 pinyin。

- [ ] **Step 5: 提交**

```bash
git add core/crates/pinyin/src core/crates/engine/src core/crates/engine/tests core/crates/ffi/src/host/selection.rs core/crates/cli/src/commands/eval core/crates/cli/src/commands/bench_learning.rs core/crates/learning/tests/engine_roundtrip.rs
git commit -m "feat(pinyin): introduce scheme metadata and DoublePinyinScheme type model"
```

---

### Task 2: `Engine::set_scheme` 切换入口（Rust）

**Files:**
- Modify: `core/crates/engine/src/engine.rs`（新增 `set_scheme`；`Engine::new` 之后）
- Test: `core/crates/engine/src/engine.rs`（模块内 `#[cfg(test)]`）

**Interfaces:**
- Consumes: Task 1 的 `InputScheme::same_behavior`、`Engine::frame`、`self.config.scheme`、`self.composition`、`self.lattice`、`self.last_commit`。
- Produces: `impl Engine { pub fn set_scheme(&mut self, scheme: InputScheme) -> Frame; }`

语义（2026-10-02 §8，逐条实现）：`same_behavior` 为真 → 丢弃入参、保留 `config.scheme` 原句柄与全部状态、返回 `self.frame()`（真 no-op）。否则：① 安装 `config.scheme = scheme`；② 清空整个未提交 composition（复用 `Escape` 的「清 composition、不清 `last_commit`」路径）及其派生 lattice / preedit / candidates；③ 保留 `last_commit`、`base`、`learner`、`dirty`、`reset_pending`、tick；④ 重建空 lattice，返回空帧（`preedit`/`candidates` 空、`commit: None`、`persist_hint` 同 `persist_hint()`）。**禁止**调用 `reset()`（会清 `last_commit`）；不调 `on_commit`、不推进 tick、不自动上屏、不把旧按键按新方案重解释。

- [ ] **Step 1: 写失败测试**

```rust
#[test]
fn set_scheme_noop_same_scheme() {
    let mut e = engine_with_base();
    let before = e.config().scheme.clone();
    let f1 = e.frame();
    let f2 = e.set_scheme(InputScheme::QuanPin); // 同行为
    assert_eq!(f1.preedit, f2.preedit);
    assert_eq!(e.config().scheme, before); // 身份不变
}

#[test]
fn set_scheme_clears_composition_keeps_context() {
    let mut e = engine_with_base();
    e.handle(KeyEvent::Char(b'h')).into_iter().for_each(drop); // 进入 composition
    // 模拟上屏置 last_commit 后继续输入
    // 断言切换后 composition 清空、last_commit 保留、tick 不变
}
```

（`engine_with_base()` 用 `testkit` 既有助手；`set_scheme_clears_composition_keeps_context` 内对 `last_commit`/`tick` 的精确断言由实现者按现有 `LastWord`/`tick` 暴露方式写全。）

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p engine --lib set_scheme`
Expected: FAIL（`set_scheme` 不存在）

- [ ] **Step 3: 实现 `Engine::set_scheme(&mut self, scheme: InputScheme) -> Frame`**

- [ ] **Step 4: 运行确认通过**

Run: `cargo test -p engine --lib`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add core/crates/engine/src/engine.rs
git commit -m "feat(engine): add Engine::set_scheme switching entry preserving context"
```

---

### Task 3: 简拼开关（`jianpin_enabled` + `EdgeOptions.abbrev`）（Rust）

**Files:**
- Modify: `core/crates/pinyin/src/spec.rs:74-79`（`EdgeOptions` 加 `pub abbrev: bool`）
- Modify: `core/crates/engine/src/dag.rs`、`core/crates/engine/src/lattice/{arcs.rs,mod.rs}`、`core/crates/pinyin/src/{quanpin.rs,shuangpin/mod.rs,fuzzy/tests.rs}` 及 `rg -n "EdgeOptions \{" core --glob '*.rs'` 找到的其他字面量（补 `abbrev`，显式保持既有调用语义）
- Modify: `core/crates/pinyin/src/quanpin.rs:96-104`（`push_edges` 抑制 `Abbrev`）
- Modify: `core/crates/engine/src/config.rs`（`EngineConfig` 加 `pub jianpin_enabled: bool`；`new` 默认 `true`；`edge_options()` 设 `abbrev`）
- Modify: `core/crates/engine/src/engine.rs`（加 `set_jianpin_enabled`）
- Test: `core/crates/pinyin/src/quanpin.rs` + `core/crates/engine/src/config.rs`

**Interfaces:**
- Consumes: 现有 `EdgeOptions::PLAIN`、`SpellingKind::{Abbrev, Partial}`、`is_initial`。
- Produces:
  - `pub struct EdgeOptions { pub fuzzy: FuzzyMask, pub correction: bool, pub abbrev: bool }`；`PLAIN = { fuzzy: NONE, correction: false, abbrev: true }`
  - `pub struct EngineConfig { ..., pub jianpin_enabled: bool, ... }`（`new` 默认 `true`）；`edge_options()` 返回 `abbrev: self.jianpin_enabled`
  - `impl Engine { pub fn set_jianpin_enabled(&mut self, enabled: bool) -> Frame; }`（置 flag；值变化时按 Task 2 的「清 composition、保 context」路径失效未上屏组合；值不变为 no-op 返回 `frame()`）

作用域（§8，已确认不可扩大）：关闭只禁止**全拼** DAG 生成 `Abbrev`（声母简拼）边；`Partial`（末尾半音节）边保留；双拼末尾单键走 `shuangpin::edges_at`，本开关不影响。不改变 `abbrev_penalty`/`abbrev_span_candidates`（仍作 `--tune` 调参项）。

- [ ] **Step 1: 写失败测试**（`quanpin.rs`）

```rust
#[test]
fn jianpin_disabled_suppresses_abbrev_keeps_partial() {
    let off = EdgeOptions { abbrev: false, ..EdgeOptions::PLAIN };
    // "hao": Exact(hao)+Exact(ha)+Abbrev(h)；关闭后 Abbrev(h) 消失，Exact 保留
    assert_eq!(
        edges_at(b"hao", 0, &off),
        vec![exact("hao", 3), exact("ha", 2)]
    );
    // 末尾半音节 Partial 仍保留（"xia" 作 "xiang" 前缀）
    let partial_edges = edges_at(b"xia", 0, &off);
    assert!(partial_edges.iter().any(|e| e.kind == SpellingKind::Partial));
}
```

`engine/config.rs`：

```rust
#[test]
fn jianpin_flag_controls_edge_options() {
    let mut c = EngineConfig::new(InputScheme::QuanPin);
    assert!(c.edge_options().abbrev); // 默认开
    c.jianpin_enabled = false;
    assert!(!c.edge_options().abbrev);
}
```

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p pinyin --lib jianpin` 与 `cargo test -p engine --lib jianpin`
Expected: FAIL（`EdgeOptions` 无 `abbrev` 字段）

- [ ] **Step 3: 实现**：先将 `quanpin::push_edges` 签名扩展为接收 `options: &EdgeOptions`，由 `edges_at`/测试 helper 透传；在 `kind == SpellingKind::Abbrev && !options.abbrev` 时不 push（`Partial` 分支不受影响）；`EngineConfig` 字段 + `edge_options()`；`Engine::set_jianpin_enabled`。同步更新 `rg -n "EdgeOptions \{" core --glob '*.rs'` 的所有字面量，明确双拼默认 `abbrev` 仍为 true。

- [ ] **Step 4: 运行确认通过**

Run: `cargo test -p pinyin --lib` 与 `cargo test -p engine --lib`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add core/crates/pinyin/src/spec.rs core/crates/pinyin/src/quanpin.rs core/crates/engine/src/config.rs core/crates/engine/src/engine.rs
git commit -m "feat(engine): add jianpin_enabled switch gating quanpin Abbrev edges"
```

---

### Task 4: `LxHostConfig` v2 + `lx_host_set_scheme` / `lx_host_set_jianpin`（Rust FFI）

**Files:**
- Modify: `core/crates/ffi/src/abi.rs:258-273`（`LxHostConfig` 加尾部字段；新增 `LX_HOST_CONFIG_VERSION`）
- Modify: `core/crates/ffi/src/host.rs`（`read_config` 版本化；不新增 `LxHostInner.jianpin_enabled` 镜像字段，创建时直接把解码后的值写入 `EngineConfig`；两个新 `extern "C"` 入口）
- Regenerate: `core/crates/ffi/include/lingxi_track_a.h`（cbindgen 输出，提交生成物）
- Test: `core/crates/ffi/src/host.rs`（`#[cfg(test)]`）与 `core/crates/ffi/tests/`（若有 versioned 测试目录则同步）

**Interfaces:**
- Consumes: Task 2 `Engine::set_scheme`、Task 3 `EngineConfig.jianpin_enabled` / `Engine::set_jianpin_enabled`、现有 `scheme_from`、`LxHostInner`、`ffi_guard`。
- Produces:
  - `pub const LX_HOST_CONFIG_VERSION: u32 = 2;`（`LX_ABI_VERSION` 继续服务 `LxEvent`/`LxFrame`/`LxSliceRequest`/`LxViewRequest`，二者独立）
  - `pub struct LxHostConfig { pub size: u32, pub version: u32, pub dict_path: LxBytes, pub learn_dir: LxBytes, pub page_size: u32, pub scheme: u32, pub jianpin_enabled: u32 }`（新 size = 56，`jianpin_enabled` 偏移 48，0/1）
  - `read_config`：先只读取固定前缀 `size`/`version`，再按 size 分支到独立的 `#[repr(C)] LxHostConfigV1`（48 字节）或 `LxHostConfigV2`（56 字节）视图；禁止在 size==48 时把指针直接转换为 v2 并读取尾部。size==48 → 要求 `version == LX_ABI_VERSION`(1)，`jianpin_enabled` 默认 1；size==56 → 要求 `version == LX_HOST_CONFIG_VERSION`(2)，读偏移 48 字段；其余 size 或 version/size 不匹配 → `Err(LxStatus::InvalidArgument)`；只按声明 size 读，不读边界外。
  - `#[unsafe(no_mangle)] pub unsafe extern "C" fn lx_host_set_scheme(host: *mut LxHost, scheme: u32) -> LxStatus;`
  - `#[unsafe(no_mangle)] pub unsafe extern "C" fn lx_host_set_jianpin(host: *mut LxHost, enabled: u32) -> LxStatus;`
  - 两入口均经 `ffi_guard`，失败返回非 `OK` 且不改写帧；成功时把 `Engine::set_scheme`/`set_jianpin_enabled` 返回帧写入 `FrameStore`。

- [ ] **Step 1: 写失败测试**（`host.rs` `#[cfg(test)]`）

```rust
#[test]
fn host_config_v1_default_jianpin_on() {
    // 构造 size=48/version=1 的旧 struct 视图，read_config 后 jianpin_enabled == 1
}
#[test]
fn host_config_v2_tail_field() {
    // size=56/version=2，jianpin_enabled=0 读回 0
}
#[test]
fn host_config_size_mismatch_rejected() {
    // size=40 或 size=56/version=1 → InvalidArgument
}
#[test]
fn set_scheme_ffi_roundtrip() {
    // create → lx_host_set_scheme(host, 1) == Ok，随后 process 走小鹤 edges
}
```

- [ ] **Step 2: 运行确认失败**

Run: `cargo test -p ffi --lib host_config_ && cargo test -p ffi --lib set_scheme_ffi_roundtrip`
Expected: FAIL（新增字段 / 版本化视图 / 入口均不存在）

- [ ] **Step 3: 实现** `LxHostConfig` 字段 + 版本常量 + `read_config` 分支 + `create_impl` 直接设置 `EngineConfig.jianpin_enabled`（不在 `LxHostInner` 保存第二份状态）+ 两个入口。

显式重新生成 C 头（`cargo build` 不会自动运行 cbindgen；`core/crates/ffi/` 没有 `build.rs`）：

```bash
cd core
cbindgen --config crates/ffi/cbindgen.toml --crate ffi --output crates/ffi/include/lingxi_track_a.h
```

- [ ] **Step 4: 运行确认通过**

Run: `cargo build -p ffi --release && cargo test -p ffi --lib && cargo test -p ffi --test host`
Expected: PASS；先执行上面的 cbindgen 命令后，`core/crates/ffi/include/lingxi_track_a.h` 已更新（含 `jianpin_enabled` 字段与 `LX_HOST_CONFIG_VERSION 2`、`lx_host_set_scheme`、`lx_host_set_jianpin` 声明）。

- [ ] **Step 5: 提交**

```bash
git add core/crates/ffi/src/abi.rs core/crates/ffi/src/host.rs core/crates/ffi/include/lingxi_track_a.h
git commit -m "feat(ffi): add LxHostConfig v2 jianpin tail field and set_scheme/set_jianpin entries"
```

---

### Task 5: config.json 单一事实源 + API Key Keychain 迁移（Swift）

**Files:**
- Modify: `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`（删 `cloudApiKey`/`cloudApiKeyConfigured`，增 `inputScheme`/`jianpinEnabled`/`chinesePunctuationMode`/`englishPunctuationMode`）
- Modify: `apple/macos/Sources/CloudAI/CloudAI.swift:140-186`（`CloudAISettingsStore` 改走 Keychain）
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift:20-66`（从 config.json 的 `showPinyinInCandidates` 读写 `CandidateLayoutPreferences.showPinyinInPanel`；首次迁移）
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`（`togglePinyin` 与 `readStoredValue` 均改写/读取 config.json）
- Modify: `apple/macos/Sources/InputController/InputController.swift:90-101`（`loadConfiguration` 读新字段并应用到标点模式）
- Test: `apple/macos/Tests/HostSupportTests/`（新增 `LingxiConfigurationTests.swift`）、`apple/macos/Tests/CloudAITests/`（`CloudAISettingsStoreTests.swift`）、`apple/macos/Tests/PanelGeometryTests/CandidateLayoutPreferencesTests.swift`

**Interfaces:**
- Consumes: `LingxiConfigurationStore.shared`（`load()`/`save(_:)`/`saveApiKey`/`loadApiKey`/`deleteApiKey`）、`L2ConsentRecord`。
- Produces（`LingxiConfiguration` 字段变化）：
  - 删除：`cloudApiKey` 属性、`CodingKeys.cloudApiKey`、`init(from:)` 中对 `cloudApiKey` 的解码和 `cloudApiKeyConfigured` 计算属性；旧 JSON 的秘密字段由一次性读取/删除迁移处理，不再重新编码。
  - 新增：`public var inputScheme: String = "quanpin"`（`quanpin`/`xiaohe`）、`public var jianpinEnabled: Bool = true`、`public var chinesePunctuationMode: String = "fullwidth"`、`public var englishPunctuationMode: String = "halfwidth"`（存 `PunctuationMode` 的 rawValue，decode 时未知值回落默认）。
  - `CloudAISettingsStore.load()` 的 `apiKey` 通过统一凭据服务读取 Keychain（本计划采用 `LingxiConfigurationStore.loadApiKey()` 作为唯一实现）；`save(_:)` 改为「非空 key 写 `saveApiKey`，不写 config.cloudApiKey；空 key 调 `deleteApiKey`」，`apiKeyConfigured` 语义由 `loadApiKey() != nil` 派生。
  - Keychain 测试必须注入测试专用 account/service 或使用 fake；不得删除/覆盖生产账号，测试结束必须清理。
  - 迁移：`CandidateLayoutPreferences` 读取时若 config.json 无 `showPinyinInCandidates` 而 `UserDefaults` 有 `showPinyinKey`，读一次、写 config.json、`removeObject(forKey:)` 删除旧键。

- [ ] **Step 1: 写失败测试**：先为 `CloudAISettingsStore` 注入测试专用 Keychain account/service，或在 test double 中隔离 Keychain；测试不得使用生产账号 `com.lingxi.inputmethod.cloud-api-key`。

```swift
func testCloudApiKeyLivesOnlyInKeychain() throws {
    let store = makeIsolatedConfigurationStoreAndKeychain()
    defer { try? store.deleteApiKey() }
    try store.saveApiKey("secret-key")
    let cfg = try store.load()
    let data = try JSONEncoder().encode(cfg)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret-key"))
    XCTAssertEqual(store.loadApiKey(), "secret-key")
}
```

- [ ] **Step 2: 运行确认失败**

Run: `swift test --filter LingxiConfigurationTests`（在 `apple/macos` 下）
Expected: FAIL（`inputScheme`/`jianpinEnabled` 不存在）

- [ ] **Step 3: 实现** 上述字段与迁移；`CloudAISettingsStore`/`CandidateLayoutPreferences`/`PreferencesWindowController.togglePinyin`/`InputController.loadConfiguration` 改接。

- [ ] **Step 4: 运行确认通过**

Run: `swift test --filter 'LingxiConfigurationTests|CloudAISettingsStoreTests|CandidateLayoutPreferencesTests'`
Expected: PASS（`showPinyinInCandidates` 迁移后仍能显示/隐藏；Keychain 读写不落 JSON；测试使用隔离 account 并清理）

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/HostSupport/LingxiConfiguration.swift apple/macos/Sources/CloudAI/CloudAI.swift apple/macos/Sources/CandidatePanelController/CandidateLayout.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Sources/InputController/InputController.swift apple/macos/Tests/
git commit -m "refactor(config): unify non-sensitive config in config.json and move API key to Keychain"
```

---

### Task 6: FFI 镜像 + `setScheme`/`setJianpin` backend 方法（Swift）

**Files:**
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift`（加 `jianpinEnabled`）
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:41-57`（构造 v2 `LxHostConfig` + 两个方法）
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift:16-30`（`HostBackend` 协议 + `RustHostBridge` 包装）
- Test: `apple/macos/Tests/BridgeTests/`（新增 `HostConfigSchemeTests.swift`）

**Interfaces:**
- Consumes: Task 4 生成的 C 头（`LxHostConfig` 含 `jianpin_enabled`、`LX_HOST_CONFIG_VERSION`、`lx_host_set_scheme`、`lx_host_set_jianpin`）。
- Produces:
  - `public struct HostConfig { ..., public var jianpinEnabled: Bool }`（`init` 默认 `true`；`installedBundle()` 保持 `scheme: HostConfig.schemeQuanpin`、`pageSize: 45`）
  - `protocol HostBackend { ..., func setScheme(_ scheme: UInt32) throws -> FrameSnapshot; func setJianpin(_ enabled: Bool) throws -> FrameSnapshot }`；同时在 `public extension HostBackend` 中提供默认 fail-closed 实现：两方法均抛 `BridgeError.from(status: .internalError, stage: .abi)`，避免现有 fake backend 全部同时破坏。
  - `RustFFIBackend.setScheme` 调 `lx_host_set_scheme(handle, scheme)`，成功后调新增的只读 `lx_host_current_frame(handle, &frame)` 并立即深拷贝；`setJianpin` 同理。纯读取入口不推进 generation 或维护逻辑，避免用 `lx_host_maintain` 取得帧而引入额外状态变化；`RustHostBridge` 加同签名包装（`performOnQueue`）。

- [ ] **Step 1: 写失败测试**（`HostConfigSchemeTests.swift`）

```swift
func testInstalledBundleDefaultsJianpinOn() {
    let cfg = HostConfig.installedBundle()
    XCTAssertTrue(cfg.jianpinEnabled)
    XCTAssertEqual(cfg.scheme, HostConfig.schemeQuanpin)
}
```

- [ ] **Step 2: 运行确认失败**

Run: `swift test --filter HostConfigSchemeTests`
Expected: FAIL（`jianpinEnabled` 不存在）

- [ ] **Step 3: 实现** 上述字段与两方法（协议 + FFI backend + wrapper）。

- [ ] **Step 4: 运行确认通过**

Run: `swift test --filter 'HostConfigSchemeTests|BridgeTests'`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/RustHostBridge/HostConfig.swift apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift apple/macos/Sources/RustHostBridge/RustHostBridge.swift apple/macos/Tests/BridgeTests/
git commit -m "feat(bridge): mirror LxHostConfig v2 and add setScheme/setJianpin backend methods"
```

---

### Task 7: NSSplitView/NSSourceList 分类侧栏骨架（Swift）

**Files:**
- Create: `apple/macos/Sources/InputController/PreferencesCategories.swift`（分类 + 页面项 + 目录项 id 映射）
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`（单列 `NSStackView` → `NSSplitView` + `NSSourceList`(NSTableView) 侧栏 + 内容 `NSView` 切换）
- Test: `apple/macos/Tests/TrackBTests/`（新增 `PreferencesSidebarTests.swift`，与 InputController 测试共用现有 Track B harness）

**Interfaces:**
- Consumes: Task 5 迁移后的控件回填（`readStoredValue` 已改读 config.json）。
- Produces:
  - `enum PreferencesCategory: CaseIterable { case general, chineseEnglish, ai, cloud, privacy }`（各含 `displayName` 与 `itemIdentifiers: [String]`）
  - `enum SchemeCatalogItem { case quanpin, xiaohe, ziranmaPlaceholder }`（`ziranmaPlaceholder` 灰显；`id` 映射 `quanpin`/`xiaohe`/`ziranma`，均取 Rust `protocol_key()` 语义，不硬编码数字）
  - `PreferencesWindowController` 保持现有 `showWindow()`/`windowWillClose` 的 LSUIElement 激活策略切换逻辑不变；窗口尺寸由 600×560 改为侧栏 + 内容两栏（宽度实现者可裁决）。

- [ ] **Step 1: 写失败测试**（`PreferencesSidebarTests.swift`）

```swift
func testSchemeCatalogItemIDs() {
    XCTAssertEqual(SchemeCatalogItem.quanpin.id, "quanpin")
    XCTAssertEqual(SchemeCatalogItem.xiaohe.id, "xiaohe")
    XCTAssertEqual(SchemeCatalogItem.ziranmaPlaceholder.id, "ziranma")
    XCTAssertTrue(SchemeCatalogItem.ziranmaPlaceholder.isPlaceholder)
}

func testCategoryItemCoverage() {
    // 每个 category 的 itemIdentifiers 非空且不含空串
    for c in PreferencesCategory.allCases {
        XCTAssertFalse(c.itemIdentifiers.isEmpty)
    }
}
```

- [ ] **Step 2: 运行确认失败**

Run: `swift test --filter PreferencesSidebarTests`
Expected: FAIL（`PreferencesCategory`/`SchemeCatalogItem` 不存在）

- [ ] **Step 3: 实现** 分类枚举 + 侧栏重构（把现有 pinyin/L2/cloud 三块迁入对应页）。

- [ ] **Step 4: 运行确认通过**

Run: `swift test --filter PreferencesSidebarTests`
Expected: PASS；编译通过（`swift build`）。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/InputController/PreferencesCategories.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/
git commit -m "feat(ui): replace single-column form with categorized sidebar"
```

---

### Task 8: 方案目录 + 简拼开关 UI + `applySettings` 单一入口（Swift）

**Files:**
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`（「通用」页加方案 popup + 简拼 checkbox）
- Modify: `apple/macos/Sources/InputController/InputController.swift`（加 `applySettings(_:)` 单一入口）
- Test: `apple/macos/Tests/TrackBTests/`（新增 `InputControllerApplySettingsTests.swift`）

**Interfaces:**
- Consumes: Task 6 `HostBackend.setScheme(_:)`/`setJianpin(_:)`、Task 5 新配置字段 `inputScheme`/`jianpinEnabled`、Task 7 侧栏页。
- Produces:
  - `public func applySettings(scheme: String, jianpin: Bool, ...) throws`（`InputController`）：① `closeDirectL2()` 关 gate + 物理取消在途（沿用既有 `CloudL2Gatekeeper`/dispatcher）；② `configStore.save` 写 `inputScheme`/`jianpinEnabled`；③ 全部成功后才 `bridge.setScheme(Self.schemeCode(for: scheme))` 与 `bridge.setJianpin(jianpin)`；④ 递增 `l2ConfigRevision`/`l2CapabilityRevision` 并重建运行快照；部分失败保持 gate 关闭 + L1，抛错提示，不假称原子回滚。
  - `static func schemeCode(for scheme: String) -> UInt32`（`"quanpin" → HostConfig.schemeQuanpin(0)`、`"xiaohe" → HostConfig.schemeXiaohe(1)`，未知抛 `CloudSettingsApplyError.invalidConfiguration`）。
  - `InputController` / backend 的单一入口调用 gate close + cancel、保存配置和 FFI 入口；部分失败保持 gate 关闭 + L1，抛错提示，不假称原子回滚。
  - Task 6 为 `HostBackend` 的 `setScheme`/`setJianpin` 提供默认 fail-closed 实现（与现有 `aiProcess` 等默认扩展一致），因此既有 fake backend 无需同时修改；真实 `RustFFIBackend` 覆盖这两个方法。

- [ ] **Step 1: 写失败测试**（`InputControllerApplySettingsTests.swift`）

```swift
func testSchemeCodeMapping() {
    XCTAssertEqual(InputController.schemeCode(for: "quanpin"), 0)
    XCTAssertEqual(InputController.schemeCode(for: "xiaohe"), 1)
    XCTAssertThrowsError(try InputController.schemeCodeThrowing(for: "ziranma"))
}

func testApplySettingsPersistsBeforePublish() throws {
    // 注入临时 config store + fake backend；断言 setScheme/setJianpin 只在 save 成功后调用
}
```

- [ ] **Step 2: 运行确认失败**

Run: `swift test --filter InputControllerApplySettingsTests`
Expected: FAIL（`schemeCode`/`applySettings` 不存在）

- [ ] **Step 3: 实现** 上述方法 + UI 控件。

- [ ] **Step 4: 运行确认通过**

Run: `swift test --filter InputControllerApplySettingsTests`
Expected: PASS；切换后 `last_commit`/Learner 保留（复用 Task 2 引擎语义，Swift 侧断言不销毁 host、不重载词典）。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/InputController/InputController.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/
git commit -m "feat(ui): wire scheme and jianpin settings through single applySettings entry"
```

---

### Task 9: 中英文切换 + P4 标点规则（Swift）

**Files:**
- Modify: `apple/macos/Sources/InputController/InputController.swift:60-101`（标点模式持久化 + 中文模式宽度转换）
- Modify: `apple/macos/Sources/InputController/CharacterWidthConverter.swift`（中文标点宽度映射，ASCII 字母数字半角）
- Modify: `apple/macos/Sources/InputController/InputMode.swift`（`PunctuationMode` rawValue 供 config 存取）
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`（「中英文」页切换键 popup + 两份标点模式控件）
- Test: `apple/macos/Tests/TrackBTests/`（新增 `PunctuationWidthTests.swift`）

**Interfaces:**
- Consumes: Task 5 `chinesePunctuationMode`/`englishPunctuationMode`/`inputModeSwitchKey` 配置字段。
- Produces:
  - `public enum PunctuationMode: String, Codable { case fullwidth, halfwidth }`（补 rawValue）
  - `CharacterWidthConverter.punctuation(_:mode:) -> String`：只转换中文/英文标点；ASCII 字母 `A-Za-z` 与数字 `0-9` 恒半角。中文模式把 ASCII `, . ! ? ; : ( )` 与对应全角符号按 `PunctuationMode` 映射；英文模式只允许标点按模式切换，不能调用会把字母数字整体转全角的 `toFullwidth`。
  - `InputController.handle` 中文模式：可打印字符先走 `CharacterWidthConverter` 按 `chinesePunctuationMode` 处理（中文标点默认全角），ASCII 字母数字保持半角后进入 Rust；`Ctrl+.` 仍调 `togglePunctuationMode()`（只切当前模式）。
  - `loadConfiguration` 从 config 恢复两份标点模式与切换键。

- [ ] **Step 1: 写失败测试**（`PunctuationWidthTests.swift`）

```swift
func testChinesePunctuationFullwidthAsciiHalfwidth() {
    XCTAssertEqual(
        CharacterWidthConverter.punctuation("你好, world 123。", mode: .fullwidth),
        "你好， world 123。"  // ASCII 逗号在中文模式转中文全角；ASCII 字母数字保持半角
    )
}

func testEnglishPunctuationHalfwidth() {
    XCTAssertEqual(
        CharacterWidthConverter.punctuation("Hello, world.", mode: .halfwidth),
        "Hello, world."
    )
}
```

（全角句号 `。`/逗号 `，` 的确切字符由实现者按中文标点映射表填写；测试断言值与映射表一致。）

- [ ] **Step 2: 运行确认失败**

Run: `swift test --filter PunctuationWidthTests`
Expected: FAIL（`CharacterWidthConverter.punctuation` 不存在）

- [ ] **Step 3: 实现** 标点映射 + 中文模式转换接线 + UI 控件。

- [ ] **Step 4: 运行确认通过**

Run: `swift test --filter 'PunctuationWidthTests'`
Expected: PASS；中文模式中 ASCII 逗号/句号等标点按映射转全角，但 ASCII 字母数字保持半角；英文模式即使选择全角标点，字母数字仍保持半角；`Ctrl+.` 切换当前模式宽度不回归。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/InputController/InputController.swift apple/macos/Sources/InputController/CharacterWidthConverter.swift apple/macos/Sources/InputController/InputMode.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/
git commit -m "feat(input): implement P4 punctuation width rules and switch-key UI"
```

---

### Task 10: 端到端与最终验收

**Files:**
- Create: `apple/macos/Tests/` 一个端到端用例（`SettingsEndToEndTests.swift`，复用既有 fake backend harness）
- Modify: `docs/superpowers/specs/2026-10-18-settings-ui-design.md`（§13 验收指标回填实测结果，标「2026-10-18 实施」；若实测有偏差先改 spec 再改代码）

**Interfaces:**
- Consumes: 全部前置任务产物。

- [ ] **Step 1: 写端到端失败测试**：构造临时 config.json + fake backend，走「加载默认 → 应用方案 xiaohe + 关简拼 → 断言 config.json 内容、backend 收到 `setScheme(1)`/`setJianpin(false)`、候选窗显示拼音迁移仍生效」。

- [ ] **Step 2: 运行确认失败**，**Step 3: 实现/补齐**，**Step 4: 运行确认通过**（同前模式）。

- [ ] **Step 5: 全量验证（§13 指标 1–5）**

```bash
cd core && cargo fmt --all --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test --workspace
cd ../apple/macos && swift build && swift test
# 在仓库根目录执行；脚本路径相对于根目录
bash apple/macos/Scripts/verify-navigation-bundle.sh --require-signature
```

Expected: 全绿；关闭简拼后声母单键 `Abbrev` golden case 不再生成该边、`Partial` 仍存在；全拼↔小鹤切换保留 `last_commit`/Learner；`defaults read` 无设置值、API Key 只在 Keychain；AI 关闭 / 断网 L1 与设置 UI 完整可用。

- [ ] **Step 6: 提交**

```bash
git add -A
git commit -m "test(e2e): add settings end-to-end and record acceptance results"
```

---

## 跨任务依赖与并行约束

- **严格顺序（不可并行）**：`Task 0` 先修复 Swift 测试基线；随后 `Task 1 → Task 2 → Task 3 → Task 4`（Rust 轨道，先后共享 `engine/config.rs`、`engine/engine.rs`、`pinyin/spec.rs`、`pinyin/quanpin.rs`、`ffi` 文件）。Swift 代码轨道为 `Task 0 → Task 5`，`Task 6` 必须等待 Task 4 的头文件并在任何 Swift `swift test` 前完成；随后 `Task 7 → Task 8 → Task 9`（共享 `PreferencesWindowController.swift` / `InputController.swift`）。`Task 10` 依赖全部。
- **可并行**：Task 1–4 Rust 轨道可与 Task 5 的 Swift 配置代码编写并行；Task 5 的 Swift 测试必须等 Task 6 完成后执行，因为 Task 4 的新 C 头会暂时使现有 `RustFFIBackend` 构造不编译。Task 6 完成后才能开始 Task 7 的侧栏编译验证。
- **不得并行**：任何两任务只要共享同一文件（`PreferencesWindowController.swift` 被 Task 5/7/8/9 共享，`InputController.swift` 被 Task 5/8/9 共享，`engine.rs`/`config.rs` 被 Task 1/2/3 共享）就必须串行。
- **关键前置声明**：Task 2 的 `Engine::set_scheme`、Task 4 的 `lx_host_set_scheme`/`lx_host_set_jianpin`、Task 3 的 `jianpin_enabled` 在本计划开始前 **均不存在于 main**，任何下游任务不得在它们未落地前引用。Task 0 完成后，测试文件名仍可含 `Direct`，但 Swift 类型引用必须全部是现有 `CloudL2Gatekeeper`；不得创建 `CloudL2DirectGatekeeper`。
