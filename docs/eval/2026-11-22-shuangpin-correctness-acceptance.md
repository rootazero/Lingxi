# 双拼正确性验收记录（Task 9）

日期：2026-11-23
自动化起点：`1f408e83`
自动化 lint 修复：`5bfeda72` (`fix(core): satisfy strict clippy checks`)
Windows 测试修复：`2e17c744` (`test(windows): gate platform-specific transport tests`)

> **状态：BLOCKED。** 本文只记录自动化验证、范围审计和既有性能证据索引；真实安装版 IME、VoiceOver 与纯键盘验收未执行，Task 9 不能视为完成，也不能据此声称可访问性验收通过。

## 1. 自动化结果总览

| 检查 | 实际结果 |
|---|---|
| `memory_pressure` | PASS；执行时 system-wide memory free 为 51% |
| `cargo fmt --all --check` | PASS（lint 修复后再次执行） |
| `cargo clippy --all-targets --all-features -- -D warnings` | 初次 FAIL，修复分支引入的 lint 后 PASS |
| `cargo test --workspace` | PASS；174 个 test result，合计 2518 passed / 0 failed / 11 ignored |
| `cargo test --manifest-path platform-only/windows/Cargo.toml` | 修复前 **FAIL（E0432）**；修复后 macOS 完整测试以 `CARGO_PROFILE_TEST_OPT_LEVEL=2` **PASS：231 passed / 0 failed / 0 ignored**。默认 profile 的修复后重跑尚无最终结果，详见 §3 |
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

退出 0；16 个 test result，合计 **231 passed / 0 failed / 0 ignored / 0 filtered out**（各测试目标用时合计 182.83 s）。该设置只改变测试 profile 的优化级别，不筛选测试；Windows 原生传输用例与 `host_provider` 不在 macOS 编译，不能计为通过。日志：`/tmp/task9-child-windows-opt.log`。默认 profile 也启动了同一完整命令（`/tmp/task9-child-windows-default.log`），截至记录时仍在运行，不记为通过。既有 `PrivacyFact` 和 `Path` 未使用 import warning 未导致失败。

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
- macOS 改动限于既有 `InputController` 的显示/原始按键行为与既有测试；未新增候选 UI。
- `core/crates/engine/src/engine/l2/tests.rs` 仅是既有 L2 测试适配，不是 AI 功能扩展。
- **GB/T 34947-2017 仍单独 BLOCKED**：必须取得可读取、可独立测试的权威完整映射后另行修订规范；本分支不实现、不猜测映射。

## 8. **BLOCKED：真实 IME + VoiceOver + 纯键盘手工验收**

本轮是自动化子任务，明确未安装/运行此 worktree 的真实 macOS IME，未开启 VoiceOver，也没有真实键盘-only 会话的观察记录。因此当前缺少的不是模拟测试，而是**真实安装会话与辅助功能实测证据**。以下项目全部保持 BLOCKED：

1. 在真实安装版 IME 中启用 Xiaohe，输入 `ni'hc`，确认显示 `ni'hao`，只用键盘导航并选择 `你好`。
2. 重复输入后按 Enter，确认上屏原始 `ni'hc`。
3. 检查 Escape 后空组合 apostrophe，以及 QuanPin、period、slash 反例。
4. 记录 VoiceOver 实际朗读内容、焦点行为、是否重复朗读和纯键盘候选选择过程。

未获得上述证据前，不得把 Task 9 标为完成，不得声称真实 IME 或 VoiceOver 验收通过。后续人工证据应回填本文，而不是以单元测试结果替代。
