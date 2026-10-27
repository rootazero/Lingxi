# 灵犀 macOS 按键延迟长跑失败修复 Prompt

请在当前仓库继续修复正式 250 轮 UI 延迟测量的长跑功能失败，并在修复后重新完成性能验证。

这是新的实施会话交接文档。请先阅读仓库规则和相关设计，再创建新的隔离 worktree；不要直接在 `main` 上修改。

## 当前状态

- 仓库：`/Volumes/TBU/Workspace/Lingxi`
- 当前唯一工作分支：`main`
- 当前 HEAD：`088c6cfb58090db45fc13cb3779bab9b572ce2df`，提交信息：`fix(macos): disable candidate trace by default`
- 当前没有其它开发 worktree 或本地开发分支。
- `main` 已包含此前的性能优化：默认关闭 `CandidatePanelDebugTrace`，只有 `LINGXI_CANDIDATE_PANEL_TRACE=1` 时才进行同步文件 trace；关闭时使用 `@autoclosure` 避免字符串插值和 I/O。
- 性能验证记录：`docs/superpowers/plans/2026-10-27-key-handler-latency-optimization-verification.md`
- 原始性能计划：`docs/superpowers/plans/2026-10-27-key-handler-latency-optimization-prompt.md`

不要回退 `088c6cf` 的 trace 优化，除非新的对照实验明确证明它造成了功能回归；如果需要回退或调整，必须保留证据并说明因果关系。

## 已确认的问题

正式测试：

```sh
swift test -c release --package-path apple/macos --filter MixedInputUILatencyTests
```

使用：

- 全拼/小鹤 × 横排/竖排 × 7 个输入，共 28 组。
- 每组 25 次预热 + 250 次采样。
- pageSize=8，横排宽度 420。
- 正式 `seed.lx` 与 `english-words.tsv`。
- AI 无 provider，学习暂停，独立临时配置和学习目录。
- 测量边界保持现有 `handler_ms`、`appkit_draw_submit_ms`、首次候选和 terminal 定义。

优化后的 250 轮运行能够生成全部 28 组报告，但在长时间重复组合后出现功能失败：

- 多次触发 `MixedInputUILatencyTests.swift:66` 的 `XCTAssertTrue(consumed)`。
- 末尾小鹤 `nihc` 的候选变为 `"net"`，而预期为 `"你好"`。
- 最近一次运行共 6,938 个断言失败，耗时约 199.9 秒。
- 报告仍然包含全部 28 组，因此这些延迟数字必须整体视为无效，不能用于正式 after 对照。
- 另有独立运行在 `MixedInputUILatencyTests.swift:61` 因 `panel.listView.window == nil` 失败；一次 trace-enabled 隔离运行也因没有 `NSWindow` 在首个样本前失败。
- 优化后的 100 轮功能回归通过；两个原始 250 轮 baseline 在旧代码上通过。这说明问题可能是长跑状态泄漏、AppKit 窗口生命周期/测试环境问题，也可能是 trace 移除改变了时序后暴露出的生产竞态，不能预先假定是哪一种。

已知有效的短测结果和完整失败记录见验证文档；不要把失败报告当作性能证据。

## 先读这些文件

1. `AGENTS.md`、`CLAUDE.md`、`core/CLAUDE.md`。
2. `docs/superpowers/plans/2026-10-27-key-handler-latency-optimization-prompt.md`。
3. `docs/superpowers/plans/2026-10-27-key-handler-latency-optimization-verification.md`。
4. `apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift`。
5. `apple/macos/Sources/InputController/InputController.swift`，重点是 `handle`、`process`、`apply`、escape/reset、候选展示和 generation/revision 处理。
6. `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`，重点是 `show`、`hide`、`present`、窗口创建/销毁、`currentFrame` 和可见候选索引。
7. `apple/macos/Sources/CandidatePanelController/CandidatePanelMeasurement.swift` 与 `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`。
8. `apple/macos/Sources/HostSupport/HostExecutionContext.swift`、`RustHostBridge`/`RustHostBridgeFFI`，确认队列同步和跨组合状态边界。
9. 混输候选设计与键盘输入 v2 规范，确认不能破坏现有中文优先、英文 raw-key fallback、候选身份和学习语义。

## 首要目标：先确定失败属于哪一类

不要先修改生产代码或放宽测试断言。先建立最小可复现和对照矩阵，至少区分：

1. **测试/环境问题**
   - AppKit 测试进程是否稳定拥有 `NSApplication.shared`、`NSScreen.main` 和 panel window。
   - 失败是否只发生在连续 28 组、每组 275 次组合后。
   - 是否与 Swift XCTest 进程复用、autorelease 资源积累、panel hide/show 生命周期或窗口释放有关。

2. **现有状态机问题**
   - 每次 escape/reset 后，`InputController`、Rust bridge、候选 panel、visible indices、generation、display revision 和 activation 是否完全回到新组合所需状态。
   - 失败后 `handle` 为什么返回 false：是事件未消费、候选为空、旧 frame 被拒绝，还是 panel/engine 状态已经错位。
   - 失败时实际的 `raw_input`、decoded pinyin、candidate frame revision、candidate identity、selected index、visible absolute indices 和当前 panel window 状态。测试输入是合成数据，可以记录这些诊断字段，但禁止记录真实用户输入或凭据。

3. **trace 优化引入的时序回归**
   - 在同一环境、同一 release FFI、同一资源 SHA 下，对比：
     - 当前默认 trace disabled；
     - `LINGXI_CANDIDATE_PANEL_TRACE=1`；
     - 临时 checkout 到父提交 `7af8f6b` 的原始 trace 行为。
   - trace-enabled 运行如果遇到 `NSWindow` 缺失，先修复/重置测试 AppKit 环境并记录原因，不能把启动失败当作因果证据。
   - 不要用 trace 的额外延迟来掩盖竞态；trace-on 仅用于隔离实验。

## 诊断要求

增加临时、轻量、内存中的诊断统计或测试诊断输出，测完再落盘。不要在每个按键中写文件。诊断至少要能回答：

- 失败发生在哪个 scheme/orientation/word/round/key index。
- `handle` 的返回值和当前 `panel.currentFrame` 是否为空。
- escape 前后 raw input、decoded pinyin、候选 frame generation/revision 是否按预期变化。
- Rust process 调用是否返回空、旧结果或错误结果；queue sync 是否正常返回。
- `CandidatePanelController` 的 window 是否存在、是否可见、当前 frame 是否与 controller 的 candidate revision 对齐。
- `show`、`hide`、`refresh`、`present`、`visibleAbsoluteIndices` 的调用次数和最后一次状态。
- 是否存在晚到的旧候选/旧 layout 结果覆盖新组合。
- 是否存在字符串、候选或学习状态跨 word/跨 orientation 泄漏。

诊断结束后删除临时计数器和调试输出，或保留一个明确 opt-in 且默认关闭的测试诊断开关；不要引入通用日志框架。

## 重要修复边界

- 不得通过删除断言、缩短 250 轮、减少输入集合、每次失败自动重建并隐藏失败、忽略 `consumed == false`、强制把错误候选改成预期值来制造通过。
- 如果根因只在测试 harness，修复 harness 必须保持正式测量边界和真实生产调用路径；说明为什么修复不会掩盖生产状态问题。
- 如果根因在生产状态机，修复必须保持：中文明确候选优先、raw-key 英语 fallback、candidate identity、generation/revision、候选冻结、学习隔离、跨页导航和 AppKit 主线程约束。
- 不要一开始重写 Rust、FFI、AI、排序、学习或并发模型。
- 不要把同步 AppKit 工作简单 dispatch 到下一轮来降低 `handler_ms`；不能用丢帧或异步错序换取数字。
- 不要把正式 250 轮测试改成只测 100 轮作为验收。

## 实施顺序

1. 创建隔离 worktree，记录 HEAD、资源 SHA、release FFI archive SHA 和 macOS/AppKit 环境。
2. 先重现当前失败，并保存失败日志、完整报告和失败位置。
3. 为当前代码添加最小诊断，确定第一处状态偏离；不要凭猜测修改。
4. 用父提交 `7af8f6b`、当前 trace disabled、当前 trace enabled 做最小对照；所有运行使用独立输出目录。
5. 每次只实现一个根因修复；完成后先跑相关功能测试和 100 轮短测，再跑 250 轮。
6. 如果修复了生产代码，增加有意义的回归测试，覆盖 reset 后重新输入、跨 word/orientation、候选 frame revision 和 stale result 丢弃。
7. 清理临时诊断代码或恢复为默认关闭的 opt-in 诊断。
8. 重新执行至少两轮完整 after 250 测量；两轮必须全部 28 组通过功能断言，才能使用其延迟数据。
9. 更新新的验证记录，包含根因、关键 diff、失败与修复前后数据、完整逐组 P50/P95/P99、资源身份、命令、提交身份和未测项。

## 验收标准

功能验收：

- 两轮完整 250 轮测试均无 XCTest 失败。
- 28 组均完成，`consumed` 全部为 true。
- 全拼/小鹤横竖排均保持候选语义。
- `app`、`net`、`application`、`wall` 的英文 raw-key 候选仍正确。
- 全拼 `can`、`an` 和全拼/小鹤 `nihao`/`nihc` 的中文候选仍符合当前设计。
- reset、候选 frame、generation/revision、visible indices、panel window 状态无跨组合泄漏。

性能验收：

- 正式矩阵每组 `handler_ms` P95 ≤ 5 ms。
- 首次候选 `appkit_draw_submit_ms` P95 ≤ 20 ms。
- 每组报告 P50/P95/P99，并报告每轮最差组；不得只报平均值。
- 不把外部 IMK IPC、系统事件分发或物理显示扫描冒充为已验证内容。
- 如仍未达到目标，必须如实报告实际数据，不降低目标或宣布性能验收通过。

检查要求：

```sh
swift test -c release --package-path apple/macos --filter CandidateNavigationTests
swift test -c release --package-path apple/macos --filter PanelGeometryTests
swift test -c release --package-path apple/macos --filter TrackBTests
swift test -c release --package-path apple/macos --filter TrackCTests
swift test -c release --package-path apple/macos --filter FFIBridgeTests
```

按实际改动补充测试，并遵守仓库规定的 Swift、Rust、格式、Clippy 和完整检查命令。Rust 构建必须使用仓库的 cargo lock/guard；Swift 必须显式链接当前 worktree 构建的 release FFI archive，不能拿旧二进制验证新代码。

交付时说明：完成内容、根因证据、关键 diff、所有实际测试结果、完整性能表、未解决风险、worktree/分支状态和最终提交 SHA。
