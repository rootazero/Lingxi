# 灵犀按键处理延迟优化：新会话实施 Prompt

> 将本文交给新的实施会话执行。本文件是任务交接与候选优化路线，不是已经验证的根因结论，也不表示异步架构变更已获批准。

## 任务

你负责优化灵犀 macOS 输入法的按键同步路径。在保持现有输入、候选排序、布局、选择身份与学习语义的前提下，让目标设备上 `InputController.handle` 的 P95 ≤ 5 ms，并守住首次候选的显示响应。

先校准测量、定位耗时，再实施最小有效修改；不要直接预设“Rust 太慢”或“加缓存就能解决”。遵循仓库已有 spec → 计划 → 实施流程。完成实现、回归、独立审查及性能对照，交付可审查的提交与验证记录。

## 仓库与已有状态

- 仓库：`/Volumes/TBU/Workspace/Lingxi`。
- 本交接时主线：`main`，`890a67f7d3eb1d5804e3bd7ff62515c684816cb5`。启动时重新检查 HEAD、工作区和其它并行任务；不要回退后来新增的工作。
- 先前混输开发分支/worktree 已删除；本次从当前 `main` 创建新的隔离 worktree，短分支名可用 `key-latency`。本仓库以 `main` 为本任务基线，不采用环境通用的 `origin/dev`。
- 本 prompt 可能尚未提交；在建立 worktree 前读取并保留它，不要清理主工作区中的文档或用户改动。
- 已安装的输入法来自上述干净提交，已重启加载；新工作会话不能把“已有安装包”当作新改动的验证结果。

先读：

1. `AGENTS.md`、`CLAUDE.md`、`core/CLAUDE.md`。
2. `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`，重点 §2.7、§8、§10.1。
3. `docs/superpowers/specs/2026-10-27-mixed-input-ranking-design.md`。
4. `docs/superpowers/plans/2026-10-27-main-integration-verification.md`。
5. `apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift`。

先前基线：Rust 1,747 passed / 3 ignored，Swift 1,436 项 / 0 failures / 13 skipped，Python 96 passed，行覆盖率 93.25%；全仓格式、严格 Clippy、iOS engine 检查、15 项安装事务测试通过。完整 audit 的联网 yanked 查询超时，不是本次性能实现的已知编译故障。

## 已核实的性能事实

旧测量环境为 Apple M3 Max / 36 GiB / macOS 27.0.1（26A434），Swift release 显式链接当前 release Rust FFI archive。

矩阵：全拼/小鹤 × 横排/竖排 × 7 个输入，共 28 组；pageSize=8，横排宽度 420；正式 bundle 的 `seed.lx` + `english-words.tsv`；AI 无 provider，学习暂停，配置和学习目录隔离。每组 25 次组合预热、250 次采样，共 7,000 次组合、30,500 个计入样本的按键。

下面是**各组对应分位数的最大值**，不是合并样本的全局分位数：

| 指标，ms | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| `handler_ms` | 3.953 | 9.283 | 11.141 |
| `appkit_draw_submit_ms` | 8.145 | 14.353 | 15.818 |
| `first_candidate_draw_submit_ms` | 11.407 | 14.560 | 20.115 |
| `terminal_draw_submit_ms` | 12.018 | 15.483 | 16.304 |

最差 handler P95 是小鹤/竖排/`app`，原值 9.283333 ms；小鹤/横排/`app` 为 9.239500 ms；小鹤/横排/`application` 为 8.953542 ms。

本地证据目录：`.superpowers/sdd/2026-10-27-main-integration/`。这是旧主工作区中被忽略的本地产物，新 worktree 不会自动包含它；需要时从主工作区绝对路径只读访问。

- `ui-latency.json`：28 组统计、样本数、资源 SHA-256；**只保存分位数，没有逐键原始耗时**。
- `ui-latency.log`、28 张 `ui-*.png`：执行日志和真实候选视图快照。
- `ui-production-sample.txt`：曾附加约 2 秒的采样调用栈。
- `stress45/`：早期非生产 45 项页大小的调试结果，不能用于正式前后比较。

计时边界必须读探针源码确认：

- `handler_ms` = 进入 `InputController.handle` 前 → 返回；包括其同步候选布局和显示调用。
- `appkit_draw_submit_ms` 额外包含该键之后的 `window.displayIfNeeded()` 与 `CATransaction.flush()`。
- 首次候选指标取每次组合首个非空候选；terminal 指标取完整单词的最后一键。
- 客户端是无 I/O 的 `IMKTextInput`。本测量不含外部 app/IMK IPC、系统事件分发或物理显示扫描。
- 旧正式测量中短时附加了采样器，可能扰动分位数。因此旧值是有效的超预算警报，**不能直接视为无扰动根因基线**，必须先干净复测。

## 优先核查的代码与候选优化路线

以下实现事实已核对，耗时贡献仍需新测量确认。优先从前两项开始，后续按归因结果决定是否需要。

### 1. 临时调试日志进入生产同步热路径

`apple/macos/Sources/HostSupport/CandidatePanelDebugTrace.swift:9` 的 `write(_:)` 没有开关：每次调用先构造字符串，再 `NSLock`，检查文件、打开 `/tmp/lingxi-candidate-panel.log`、seek、write、close，首次创建还走 atomic write。

`InputController.swift` 的 `displayCandidates` 及候选面板 show 等路径反复调用它。旧 sample 也能看到文件打开、写入和关闭。

优先量化每键调用次数、总时间和锁等待。若移除这项负担，产品默认应关闭临时 trace，显式诊断时才启用；关闭时连字符串插值也不应执行。可以选择删除已完成使命的临时日志，或最小的惰性开关；不要为此新建通用日志框架，也不要仅在 benchmark 中关闭日志来美化成绩。诊断启用时仍不得记录用户文本或凭据。

### 2. 竖排路径连续执行两次完整 show

`apple/macos/Sources/InputController/InputController.swift:3392` 附近：

1. `panel.show(frame:cursorRect:targetScreen:)`；
2. 读取 `panel.visibleAbsoluteIndices`，生成 `visibleSnapshot`；
3. 再 `panel.show(..., visible: visible)`。

`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:685` 的兼容 show 每次都进入 `present`；`present` 会重建主题、`refresh`、定位、前置窗口、上报布局；`refresh` 又执行 `measuredSize()` 等。

优先确认能否“准备一次真实布局 → 生成同一帧的选择快照 → 一次发布/展示”，减少重复工作。**不能简单删第一次 show**：`visibleAbsoluteIndices` 依赖实际布局，编号/鼠标/AX/提交身份必须继续绑定真实可见集合；布局上报和 generation 推进也须保留原语义。

### 3. CoreText 测宽与导航重复工作

- `apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift:184`：`cellWidth` 每次 `CTFontCreateWithName`、构造 attributed string、`CTLineCreateWithAttributedString`、测宽。
- `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift:488`：`extendChainForward` 查询最多 `maximumCandidateWindow` 的切片并测量；该上限是 45，不等于实际显示 45 项。
- 同文件 `reconcile`/最终 viewport 构建可能再次调用 `buildLayoutItems`。
- `apple/macos/Sources/CandidatePanelController/CandidatePanelMeasurement.swift` 的首页测量及 `makeNavigationMeasurement` 也值得核对。

旧 sample 支持这些函数实际位于同步路径，不能据此声称它们占整体耗时的某个百分比。

若前两项后仍有明确热点，再考虑复用字体、同帧测宽结果、稳定编号度量，或在保持行边界正确的前提下减少不必要的 lookahead。缓存必须有界、有清晰所有者和失效条件；正文纯测宽至少考虑文本/真实字体/字号/整形参数，合成 cell/布局结果还要考虑编号列、星标留白、scale、宽度、方向、收展及 revision。不要把无关维度全塞入每一种 key，也不能只凭候选文本或 absoluteIndex 跨帧复用几何/身份。先解释缓存命中收益，再引入复杂度。

### 4. 其余仅按证据处理

`apple/macos/Sources/HostSupport/HostExecutionContext.swift`、`RustHostBridge`/`RustHostBridgeFFI`、`InputController.handle`/`process`/`apply` 的 queue sync、FFI、marked text、光标与屏幕查询。如果实际瓶颈在 Rust 解码才下探引擎。不要一开始重写 AI、排序、学习、ABI 或并发模型；AppKit 仍留在主线程，Host 串行所有权不能破坏。

## 实施顺序

1. **建立可比基线。** 独立 worktree，release Swift + 明确来源的 release FFI，同资源 SHA、布局和页大小。无采样器、无并发构建/测试。原矩阵至少独立运行两轮；保留两轮逐组结果，不能挑最好的一轮。原版缺省日志状态照实保留并记录。
2. **分段归因。** 另开诊断运行，在 handle 内区分事件处理、host queue 等待、引擎/FFI、marked text/光标、导航测量、panel 准备/布局/展示。记录每键调用次数、测宽数、querySlice/setView 次数、show/refresh 次数、trace I/O。用轻量内存采样/缓冲统计，测完再落盘；嵌套阶段不要重复计算，P95 不能相加/相减来推导阶段耗时。
3. **每次只实现一个有证据的改进。** 先日志，再重复 show，再考虑测量复用；完成一项就做功能回归与短测，有收益才继续。三次无实质进展时停止机械重试，重新归因。若干净基线本已稳定达标，说明旧数据受何种因素影响，不为追求改动量重构。
4. **正式前后对照。** 停用采样器与临时计时细分，保持相同测量边界；优化版也至少两轮。若临界或波动大，用额外轮次说明稳定性，报告所有结果。每个按键保留测试文本、位置、阶段耗时等原始样本供复核，仅限本测试的合成输入；用户真实输入不可落日志。
5. **功能与静态检查、独立审查。** 完成后更新设计/计划/验证记录，提交小而可解释的变更。交付优化前后逐组 P50/P95/P99、环境/版本/资源身份、改动收益、仍未达标的项。

不要通过减少候选数、缩小显示页、换更小词库、丢掉首次按键、隐藏慢样本、改变预热/输入集合，或把绘制简单 dispatch 到下一轮来“实现”5 ms。也不要把强制同步 flush 塞进产品按键路径。若有证据必须改成异步发布，先单独设计事件顺序、候选冻结和失效规则，得到该变更的批准后再实施，同时守住真实显示延迟。

## 不可回退的行为与验收

- 保持混输规则：全跨度/完整/全 Exact 的真实中文词条 > raw-key 精确英语 > 其余有效 L1；没有明确中文时 `app/net/application/wall` 首位为资源对应英文（`wall` 的正式显示为 `Wall`）。中文 `can/an/nihao` 的现有明确词条仍优先；小鹤 `nihc` 仍为“你好”。
- 不能恢复自动 Word+Raw 字母汉字拼接；合法词库混合词仍有效；英文不进入中文学习、不跨英语串接中文 n-gram。
- 覆盖横/竖、收起/展开、上下/左右/Tab/数字/鼠标/AX、跨页与最后一页、首次展开、主题/字体/缩放/屏幕宽度变化、快速键入/退格/重置、切换 client/方案以及晚到 AI 结果。
- 若优化缓存/发布，测试旧 generation、candidate/layout/display revision、activation、handle identity 失效，确保测宽结果可复用不等于旧选择身份可复用。显示文本、编号、命中框、AX 和真正提交候选始终一致。
- **性能完成条件：**正式矩阵所有组 handler P95 ≤ 5 ms；首次候选 AppKit 绘制提交 P95 ≤ 20 ms；同时报告每组 P50/P95/P99及整矩阵最差组，各轮皆可复现；末键、导航与首次显示不得用可重复的退化换取 handler 数字。该 20 ms 指标只是现有绘制提交代理，不能冒充外部 IMK/物理显示验收。
- 另测冷启动/新组合和长时间高频输入，尤其检查有界缓存内存；如有真实较大词库，可只读补充测量并单列，与 seed 基线分开。冷启动不混入暖态统计；没有实际外部 IMK 证据就明确未验证，不伪称系统级性能完全通过。
- 先跑相关 `NavigationTests`、`PanelGeometryTests`、`TrackBTests`、`TrackCTests`、FFI 及测量测试，按实际改动补有意义的回归；最终跑完整 Swift release 测试及仓库要求的门禁。Rust 改动必须补相应真实实现测试，不复制实现造测试。

Cargo 命令遵守 `core/CLAUDE.md` 的锁/内存 guard；现有 `/tmp/lingxi-cargo-dual-wrap.sh` 实际用 `/tmp/lingxi-cargo.lock` 与 `/tmp/lingxi-cargo-build.lock` 两把锁，再进入 `/tmp/lingxi-cargo-guard.sh`。临时脚本不存在时按仓库规范恢复，不能裸跑或并行抢占。Swift 必须显式链接本次 worktree 构建的 archive，避免拿旧二进制测新代码。

## 可复现入口

下面命令从**新 worktree 根目录**执行。先在 guard 下构建 release `ffi`，目标目录明确为该 worktree 的 `core/target`；再执行 Swift。资源可能只在主工作区存在，须传真实绝对路径并核对 SHA，不能悄悄换固定件。

```sh
mkdir -p .superpowers/sdd/key-latency/baseline-run1

LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a" \
LINGXI_UI_PERF=1 \
LINGXI_UI_PERF_DICT="/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx" \
LINGXI_UI_PERF_ENGLISH="/Volumes/TBU/Workspace/Lingxi/core/data/out/english-words.tsv" \
LINGXI_UI_PERF_REPORT="$PWD/.superpowers/sdd/key-latency/baseline-run1/ui-latency.json" \
LINGXI_UI_PERF_SAMPLES=250 \
swift test -c release --package-path apple/macos --filter MixedInputUILatencyTests
```

为 baseline-run2、after-run1、after-run2 使用独立输出目录。改进探针时保持原有统计字段和口径，新增 per-key/stage 数据，不覆盖旧证据。实际可执行文件、archive 和资源均须与记录的提交/SHA 对应。

最终输出：根因证据和各改动收益、关键 diff、功能/门禁结果、完整逐组 before/after 表、未测或未达标项、可复现命令与提交身份。达到目标必须有数据；未达到就如实报告，不降低目标或宣布整个性能验收通过。
