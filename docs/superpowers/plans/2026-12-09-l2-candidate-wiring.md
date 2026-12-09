# L2 候选连线实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** 确认「施害者」从合法云端建议到 macOS 可选候选的各阶段，并修复可复现的连线错误。

**Architecture:** 使用现有 Rust Host FFI 测试、Swift provider 注入和候选面板回归。以受控回包隔离模型生成、Rust 证明及宿主所有权。

**Tech Stack:** Rust、Cargo、Swift、XCTest、macOS。

**Spec:** [多源词库覆盖与候选连线设计](../specs/2026-12-09-dictionary-coverage-l2-design.md)

## 全局约束

- 第二线独立 worktree。只写 FFI L2、相关 engine/ai 模块和 macOS L2。资源组、打包与评测工具属于第一线。
- 每次 Cargo 使用 `apple/Scripts/cargo-guarded.sh`，等待项目 4 GiB 内存门槛。相邻工作合并后再编译。只使用合成上下文和可控 provider。
- L1 永远独立。现有权限、脱敏、读音证明、请求身份、候选冻结、尾槽和选中语义均保留。没有可信的日志或真实模型回包时不归因截图中的 L2 缺失。

## 审阅重点

- L1 缺整词但单字读音齐全，合法建议应可通过。任务 1 验证正例。
- 已知字读音不符时，实际云端 Exact 路径应拒绝。任务 1 同时记录云端 Exact 的未知字兼容行为，以及本地重排严格证明的不同要求。
- 同词已在 L1 首行时去重，保留 L1 顺序和可选性。任务 1 验证重复。
- 续输、用户选中与授权撤销会使旧回包无效。任务 1 用已有生命周期覆盖并确认补词场景。
- Token 已登记但不可选，或页面宽度使尾槽星标丢失。任务 2 验证投影与选择。

### Task 1: Rust 调度到发布

**文件归属**：`core/crates/ffi/tests/cloud_l2_end_to_end.rs` 及现有测试支持，生产代码只在复现后定位修改。

- [ ] 用现有 `typed_cloud_with`、合成字词和 fake timer。增补 `cloud_l2_exact_missing_word_survives_tail_publication`，断言 L1 无目标，`shihaizhe` 发出 `shi hai zhe`，单字读音为 `施/shi`、`害/hai`、`者/zhe`。注入带原请求 stamp 的 exact suggestion。断言登记、发布、L1 顺序、补充槽、一次选择上屏。使用手写权重和用户给出的报障词。
- [ ] 换已知错误读音、首行已有同词和晚回包，复用邻近生命周期测试。记录未知字在云端 Exact 和本地重排严格证明中的现行差异。区分唤醒失败、请求未出、proof rejection 与 overlay 不可见。用 `apple/Scripts/cargo-guarded.sh cargo test --locked -p ffi --test cloud_l2_end_to_end` 跑目标及全文件。确认默认本地 scorer 的输入上限与实际故障配置可确认的边界。
- [ ] 仅在回放出现真实缺陷时修复最窄 owner。重新运行目标及全文件测试，保持所有 L1 候选可用。将发布失败原因和可确认的阶段记录给集成线。

### Task 2: macOS 显示与选择

**文件归属**：`apple/macos/Tests/PanelGeometryTests/L2SupplementOverflowTests.swift`、`apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift`、`apple/macos/Tests/AIHostBridgeTests/CloudL2WireCodecTests.swift`。生产 owner 入口为 `AIL2ProviderDispatcher` 和 `TrackBCoordinator`。

- [ ] 核对现有 wire/注入路径能否表达任务 1 同一合法补词。如果既有回归未覆盖这一组合，将 exact 补词送入现有 fake provider / FFI seam 并复用面板测试断言星标、当前 token、尾槽和选择上屏。分别模拟窄页、无效旧 token 和新组成开始。
- [ ] 在 `apple/macos` 执行 `swift test --filter 'CloudL2WireCodecTests|L2SupplementOverflowTests|L2SelectionPanelTests'`，并按仓库已有依赖准备步骤链接 Rust FFI。报告是完整自动化回放还是仅分段证明，记录设备或真实 provider 方面的未验证项。
- [ ] 复核 root cause 与更改的接口，运行 `git diff --check`，提交最小补丁。向第一线交付提交 ID、文件清单、跑过的命令、结果与恰当的现有行为证据。
