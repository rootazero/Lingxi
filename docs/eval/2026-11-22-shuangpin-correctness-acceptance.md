# 双拼正确性验收记录（Task 9）

日期：2026-11-23
自动化起点：`1f408e83`
自动化 lint 修复：`5bfeda72` (`fix(core): satisfy strict clippy checks`)
Windows 测试修复：`2e17c744` (`test(windows): gate platform-specific transport tests`)

> **2026-11-23 更新：** 真实安装版 IME 已完成组合显示、键盘选择、原始回车、Escape 后重启及输入反例检查。VoiceOver 字幕确认横排高亮切换；候选首次呈现播报、竖排高亮播报和实际朗读去重仍未验证。见 §8–9。

## 1. 自动化结果总览

| 检查 | 实际结果 |
|---|---|
| `memory_pressure` | PASS；执行时 system-wide memory free 为 51% |
| `cargo fmt --all --check` | PASS（lint 修复后再次执行） |
| `cargo clippy --all-targets --all-features -- -D warnings` | 初次 FAIL，修复分支引入的 lint 后 PASS |
| `cargo test --workspace` | PASS；174 个 test result，合计 2518 passed / 0 failed / 11 ignored |
| `cargo test --manifest-path platform-only/windows/Cargo.toml` | 修复前 **FAIL（E0432）**；修复后在 macOS 上，默认和优化测试 profile 均 **PASS：231 passed / 0 failed / 0 ignored**。见 §3、§9 |
| `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai` | 修复后 **PASS：8 passed / 0 failed / 0 ignored**（默认 profile） |
| `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1` | PASS；23 passed / 0 failed，405.68 s |
| macOS `swift test --filter FrameGateTests` | PASS；两个 XCTest bundle 共 13 tests，另有 3 个 Swift Testing tests 通过 |
| macOS `swift test --filter FFIBridgeTests` | PASS；43 XCTest tests，0 failed，8 个既有环境 skip；另有 1 个 Swift Testing test 通过 |

本轮没有因为聚焦 macOS 测试通过而扩大到完整 macOS suite：分支未改共享测试 fixture，两个聚焦 suite 也未暴露需要扩大验证的耦合失败。

## 2. Rust Step 1：实际命令与结果

从仓库根目录依次执行：

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo test --manifest-path platform-only/windows/Cargo.toml
```

### 2.1 初次 clippy RED 与修复

初次 clippy 检出本分支引入的问题：

- `core/crates/pinyin/src/shuangpin/mod.rs`：两处 `expect_used`。
- `core/crates/ffi/examples/installed_dictionary_latency.rs`：`format_in_format_args`、`collapsible_if` 与两处 `unnecessary_map_or`。

`5bfeda72` 将内部 `ShuangpinUnit::consumed` 直接表示为 `u8`，在显示偏移处使用无截断的 `usize::from`，并对探针做等价 lint 修复。随后原命令通过。既有 workspace 行为测试与探针 smoke 均通过；未改变双拼解码、显示拼音、上屏或性能门禁语义。

### 2.2 Workspace tests

`cargo test --workspace` 最终通过：174 个 `test result` 均为 `ok`，合计 **2518 passed / 0 failed / 11 ignored**。11 个 ignored 均为既有显式资源或长时间实测门槛，不是本轮新增失败：

- 完整 release 词典/辅助码：`production_auxiliary_latency_percentiles`、`production_correct_input_and_edit_recall`、`production_sentence_first`、`productive_probes_enter_the_first_l1_page_and_commit_exactly`。
- release/长耗时性能：`navigation_perf`、`real_ffi_navigation_measurement`、`host::local_context_score::tests::offline_local_validation_and_apply_distribution`、`formal_resource_engine_key_latency`。
- 显式容量或合成输入：`dated_full_capacity_records_migration_and_warm_path_percentiles`、`full_capacity_churn_records_index_and_resident_high_water`、`parameter_matrix_pack_smoke`。

## 3. Windows manifest 在 macOS：修复前后结果

修复前完整命令在编译 `tests/host_ai.rs` 时退出 101：

```text
error[E0432]: unresolved import `lingxi_windows::transport`
  --> tests/host_ai.rs:330:25

note: found an item that was configured out
  --> src/lib.rs:18:9
  #[cfg(windows)]
  pub mod transport;
```

该失败不是本分支引入：

- `main...1f408e83` 未修改 `platform-only/windows/tests/host_ai.rs`、`platform-only/windows/src/lib.rs` 或依赖 manifest。
- 在独立临时 worktree 的 `main` (`9b95bf37`) 上执行 `cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai --no-run`，得到相同 `E0432`。临时 worktree 已删除。
- `2e17c744` 只给 `ai_change_waits_for_real_blocked_loopback_owner_to_complete` 加 `#[cfg(windows)]`，并把该用例独用的 imports 移入函数。其他 `host_ai` 测试仍在 macOS 运行。

在 `5e84ec05` 的独立 worktree 上执行 `cargo test --manifest-path platform-only/windows/Cargo.toml --lib ai::tests::cloud_`，另复现两项既有测试断言失败（退出 101）：有效授权在 macOS 因无云端传输而返回 `ProviderUnavailable`，旧测试却要求成功；含反斜杠的端点断言也错误地把 Windows 原生解析规则施加到非 Windows 的配置解析器。`2e17c744` 按平台断言正确的授权结果并精确校验拒绝原因，只限定反斜杠和百分号编码两条原生解析用例，保留跨平台端点和密钥校验。

首次编译通过后的整套重跑在 `host_output` 发现另一项断言失败（退出 101；默认测试 profile 下单独执行同一用例也失败）：`failed_l3_config_save_preserves_previous_runtime_gate` 在 `tests/host_output.rs:377` 要求 macOS 存在本地传输。修复后该用例在 Windows 仍要求准入成功，在 macOS 要求 `ProviderUnavailable`，并在保存失败后验证仍返回同一结果且配置没有变化。没有修改生产代码。

在修复前，为覆盖本分支实际修改的 Windows L1 路径，另外执行：

```bash
cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1
```

结果：**23 passed / 0 failed / 0 ignored，405.68 s**。长耗时来自真实词典的 CPU-bound 测试，不按挂起处理。

修复后先用默认 profile 跑聚焦测试：`--test host_ai` 8 passed（0.02 s），`--test host_output failed_l3_config_save_preserves_previous_runtime_gate -- --exact` 1 passed（9.27 s）；均无失败或 ignored。随后在 macOS 完整运行：

```bash
CARGO_PROFILE_TEST_OPT_LEVEL=2 cargo test --manifest-path platform-only/windows/Cargo.toml
```

退出 0；16 个 test result，合计 **231 passed / 0 failed / 0 ignored / 0 filtered out**（各测试目标用时合计 182.83 s）。该设置只改变测试 profile 的优化级别，不筛选测试；Windows 原生传输用例与 `host_provider` 不在 macOS 编译，不能计为通过。日志：`/tmp/task9-child-windows-opt.log`。默认 profile 完整重跑的最终结果见 §9。既有 `PrivacyFact` 和 `Path` 未使用 import warning 未导致失败。

## 4. macOS Step 2：实际命令与结果

从 `apple/macos` 执行：

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness/apple/macos
swift test --filter FrameGateTests
swift test --filter FFIBridgeTests
```

- `FrameGateTests`：`FrameGateTests.xctest` 6 tests 与 `BridgeTests.xctest` 7 tests 均通过；同一命令末尾的 Swift Testing run 另有 3 tests 通过，0 failed。
- `FFIBridgeTests`：43 XCTest tests，0 failed，8 skipped；同一命令末尾的 Swift Testing run 另有 1 test 通过。
- 8 个 skip 均为未设置 `LINGXI_T7_DICT` 的既有真实 FFI 环境门槛：`CandidateSliceFFITests` 3 个、`L2PromotionFFITests` 3 个、`StatisticsFFITests` 2 个。它们不是通过，也未被计入通过数。

## 5. 探针修复后的行为 smoke

这不是新一轮延迟测量，只验证 lint 修复没有破坏探针协议：

```bash
cargo build --release -p ffi --example installed_dictionary_latency
python3 core/crates/ffi/examples/installed_dictionary_latency_smoke.py \
  core/target/release/examples/installed_dictionary_latency \
  "$HOME/Library/Application Support/Lingxi/dict/base/official/2026.11.17.1/base.lx"
```

实际输出：

```text
PASS empty filter: nonzero exit, zero OP records, no DONE ok
PASS default matrix: 57 OP records with operation-specific metadata
PASS Xiaohe batch64: 3 query records, ns_per_call, query_batch=64
```

## 6. 既有性能证据索引（本轮未重跑性能门禁）

- `docs/eval/2026-11-22-shuangpin-correctness-performance.md`：Task 1 基线/A/A 与 Task 8 原始 19 操作结果；原始门禁 18/19 通过，Xiaohe 单次首页查询的一 tick 结果仍保留为 FAIL，未被擦除。
- `docs/eval/task8-analysis-output.txt`：原始分析输出。
- `.superpowers/sdd/2026-11-22-shuangpin-correctness-spine/task-8-report.md`：完整测量历史及 batch-64 修复实验。Xiaohe `l1_first_page_query` 的 batch-64 P95 为 Main 218 ns、Branch 225 ns，回归 +3.211009%，低于 5% 相对门禁且远低于 20 ms 绝对预算；该 PASS **只适用于这一操作**，不重批其他 18 项。
- `.gstack/baseline/batch64-*`：同一 harness 的 A/A、七轮 Main/Branch 原始记录及分析文件。

Task 9 没有产生新的七轮性能数据，不声称所有性能门禁重新通过，也不以 smoke 替代性能验收。

## 7. Step 4：范围审计

对 `main...HEAD` 审核文件清单和代码 diff：

```bash
git diff --name-status main...HEAD
git diff --name-only main...HEAD -- \
  ':(glob)**/Cargo.toml' ':(glob)**/Cargo.lock' \
  ':(glob)**/Package.swift' ':(glob)**/Package.resolved'
git diff -U0 main...HEAD -- . ':(exclude)docs/**' ':(exclude).superpowers/**'
```

结论：

- 无 `gb2017` / GB/T 34947 实现，无 Custom 方案，无 mixed decoding，无新增 UI，无新增依赖 manifest 或 lockfile 改动，无无关 AI 生产代码改动。
- macOS 改动包括 `apple/macos/Sources/InputController/InputController.swift` 的双拼显示/原始按键行为，以及 `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`、`apple/macos/Sources/CandidatePanelController/CandidatePanelChrome.swift` 的候选面板 AX 子元素保留、播报请求和去重，另有对应测试。未新增候选 UI，未改变焦点或面板呈现方式。
- `core/crates/engine/src/engine/l2/tests.rs` 仅是既有 L2 测试适配，不是 AI 功能扩展。
- **GB/T 34947-2017 仍单独 BLOCKED**：必须取得可读取、可独立测试的权威完整映射后另行修订规范；本分支不实现、不猜测映射。

## 8. 手工验收矩阵状态

- **已观察**：小鹤 `ni'hc` 显示 `ni'hao`；横排候选可用方向键导航并以空格选择 `你好`；Enter 原样上屏 `ni'hc`；Escape 后可重新组合。空组合 apostrophe、全拼 apostrophe、period 和 slash 反例均已检查，见 §9。
- **部分验证**：VoiceOver 字幕确认横排左右高亮切换，TextEdit 保持输入焦点；未捕获候选首次呈现播报，未可靠捕获竖排高亮播报，亦未验证实际朗读去重。

## 9. 真实安装版验收补记（2026-11-23）

在 `f30887f9` 上从本 worktree 构建并安装到用户输入法目录，安装后的 IME bundle 校验 **PASS**。在真实 TextEdit 会话中启用小鹤双拼和 VoiceOver，以键盘验证：

| 操作 | 观察结果 | 本地证据 |
|---|---|---|
| 输入 `ni'hc` 后按右方向键 | VoiceOver 字幕显示 `2 你号` | `.gstack/baseline/acceptance/vo-element-right.png` |
| 按左方向键 | VoiceOver 字幕显示 `1 你好` | `.gstack/baseline/acceptance/vo-element-left.png` |
| 按空格 | TextEdit 上屏 `你好` | `.gstack/baseline/acceptance/vo-element-selected.png` |
| 在新文稿中再次输入 `ni'hc` 后按回车 | TextEdit 原样上屏 `ni'hc` | `.gstack/baseline/acceptance/vo-element-raw.png` |

文本输入焦点始终留在 TextEdit。外部 AX 客户端能读取六个候选标签及各自的 `AXSelected` 状态；树快照见 `.gstack/baseline/acceptance/lingxi-ax-retained.txt`。这些证据为本地忽略文件，未提交。

`7561d5b` 让候选面板保留发布的 AX 子元素，使外部 AX 客户端可读；`f30887f` 将 `.announcementRequested` 的发布对象从面板改为当前选中的候选 AX 元素。`CollapsedPanelVisualTests.testVisibleHighlightedCandidateAnnouncesItsAccessibilityLabelOnce` 验证控制器发出请求的时机、标签和去重，不验证 macOS 是否将请求传达给 VoiceOver。真实 VoiceOver 字幕确认了左右切换时的传达；**未捕获候选首次呈现时的播报**，也不据此判定首次播报或实际朗读去重通过。

### 后续回归与真实输入反例

`91e0ffdc15c7978855b7591b11ec0cd2afc52828` 按包含候选序号的标签去重，不再依赖 AX 子元素身份，修复竖排同帧分两次发布（先确定可见索引，再绑定选择快照）时的重复请求。`CollapsedPanelVisualTests.testVerticalSelectionSnapshotBindingDoesNotRepeatCandidateAnnouncement`：RED 请求 `['2 原创', '2 原创']`，GREEN 仅请求一次 `2 原创`。`swift test --package-path apple/macos --filter PanelGeometryTests`：236 项、1 skipped、0 failed；`swift test --package-path apple/macos --filter TrackBTests.InputControllerV2UITests`：24 passed、0 failed。这些测试验证通知请求，不验证实际朗读。

最新的真实 worktree IME 会话临时启用竖排偏好。以下截图路径均相对于 `.gstack/baseline/acceptance/`（本地忽略，未提交）：

| 操作 | 观察结果 | 本地证据 |
|---|---|---|
| 小鹤输入 `ni'hc` | 显示 `ni'hao`，候选竖排 | `final-vo-vertical-pre.png` |
| 按 Escape，再输入 `ni'hc` | 可重新组合并显示候选 | `final-escape-restart.png` |
| 在空组合按 apostrophe | 插入既有智能标点 `‘` | `final-empty-apostrophe.png` |
| 输入 `ni.x` | 保持混合 ASCII，无中文候选 | `final-period.png` |
| 输入 `ni/x` | 保持混合 ASCII，无中文候选 | `final-slash.png` |
| 临时切到全拼，输入 `ni'hc` | 保持原始混合 ASCII，无中文候选 | `final-quanpin-apostrophe.png` |
| 另一次小鹤输入 `ni'hc` 后按 Enter | 原样上屏 `ni'hc` | 最新会话观察；前一轮截图为 `vo-element-raw.png` |

竖排会话未可靠捕获高亮变更播报。验收后将 `inputScheme` 恢复为 `xiaohe`，删除临时方向偏好键（默认横排），关闭 VoiceOver，仅保留原系统输入法。

Windows manifest 在 macOS 上的默认 `cargo test --manifest-path platform-only/windows/Cargo.toml` 已结束，退出 0，**231 passed / 0 failed / 0 ignored**，日志 `/tmp/task9-child-windows-default.log`；`CARGO_PROFILE_TEST_OPT_LEVEL=2` 的完整测试同为 **231 passed / 0 failed / 0 ignored**，日志 `/tmp/task9-child-windows-opt.log`。两者均不替代 Windows 原生验证；**未在实体 Windows 硬件上测试**。**GB/T 34947-2017 官方完整映射仍是阻塞项，本分支未实现。**
