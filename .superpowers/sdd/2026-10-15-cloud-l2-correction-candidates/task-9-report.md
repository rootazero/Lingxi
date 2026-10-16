# Task 9 实施报告：部分完成，发布链受阻

## 状态与范围

- 工作树：`/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`，分支 `feat/cloud-l2`，起点 `601cde5`。
- **Task 9 未完成，不能视为可上线的纠错候选发布功能。** 本提交保留已验证的身份/视觉子集，并显式阻断 AI display index 误走旧 Select。提交标题使用用户指定标题，不代表完整验收通过。
- 已先审查并修复上轮两个 partial 文件；没有 reset/discard，也未改 Task 8 的 Provider、设置或隐私实现。
- 未修改 Rust、ABI、spec/shared-contract；无 merge/push、依赖安装、真实 Cloud/FM/网络调用。

## 已实现

### 1. 不透明稳定身份与统一校验

`apple/macos/Sources/HostSupport/CandidateSelectionPayload.swift`：

- payload 与可见快照绑定 `displayRevision`、每个显示绝对下标对应的 `stableID`；完整 AI 构造器为 failable，要求 publication 非零、集合非空、下标唯一、映射全覆盖、stableID 非零且一对一、highlight 可见、correction 来源属于可见集。提供编号行时还要求完整覆盖与每行至多 9 项。
- 旧初始化入口只生成无 AI 快照/载荷；完整 AI payload 不能缺失 stableID。`accepts` 同时比较 activation、handle、generation、candidate/layout/display revision、显示位置和 stableID，旧载荷无法匹配 AI 帧。
- 删除 partial 中按高位推断 correction token 的假设。`correctionIndices` 必须由安装结果的显式 source 提供。低位 ID 也能是 correction，高位 ID 也能是普通 L1。
- 编号绑定与收起视口保留身份/来源，不降级重建成 L1 快照；不完整编号行拒绝选择，不造空槽。

`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`：

- mouse-down 捕获 payload，mouse-up 对当前可见集、落点和完整身份重新校验；替换后相同位置不能选中新词。
- mouse 与 AX 经面板同一 `dispatchSelection` 校验；数字与 Space 可从同一快照派生完全相同的 payload。已有收起裁剪调用保留身份的新 narrowing 接口。

`apple/macos/Sources/InputController/InputController.swift`：

- 现有宿主事务改用 `visible.accepts`；AI 的 Space/Enter/显式选择与鼠标/AX/数字共用 payload 校验。
- **没有伪称已接通 V2 trusted selection。** 由于尚无 owned V2 publication producer，AI payload 当前安全拒绝，不触发提交/学习、不回退到旧 `.select(index:)`。仅无 AI 路径继续原 Select。普通字符/删除路径不新增快照布局查询。

### 2. 原生星光已接入列表绘制与 AX

`apple/macos/Sources/CandidatePanelController/CorrectionAccent.swift`：

- 原生 `NSBezierPath` vector path，外接边长精确为候选字号 × 0.9；文字前间距 4pt。
- 未选中为 `NSColor.controlAccentColor`，选中为主题对比前景；不使用客户端品牌强调色、第三方控件、位图或编号字符。
- 几何接口保留原 hit rect、文字高度和编号列；pt 几何不随 Retina 比例变化。
- 含 correction 的当前快照各行一致预留 leading，仅 correction 行绘制；rank-only 不留 leading、不绘星光。AX 保留编号和原文，并单独追加“AI 纠错候选”。Continuation 独立视图未加入星光代码。
- 非 viewport 布局计入 leading 宽度；**横排既有 viewport/行链宽度的发布前重测仍随下述 publication 阻塞，不能假装已经接通。**

## 真实 blocker 与未完成项

### A. 缺少不消费 prepared 的 Rust 合并预览

`core/crates/ffi/src/ai_host/versioned.rs` 的实际 `install_v2`（约 53–99 行）在同一次 `OrderInstallV2` 内：

1. 验证当前 prepared/identity，并调用私有 `prepare_order`；
2. `install_v2_tokens` 注册 Engine token；
3. `advance_install` 消费 prepared 状态；
4. `commit_v2_view` 提交显示映射，然后发 `RankInstalledV2`。

私有 `prepare_order`（约 169 行起）才会调用 Rust `merge_display_order` 并使用 `first_page_count`。当前公开协议没有只返回合并结果、不注册 token/不消费 prepared/不提交视图的预览入口。因此不能安全地对同一个 prepared 执行 brief 要求的最多 3 轮“Rust 合并 → Swift 测量 → 回传 P”，也不能在震荡后重用它安装合法 rank-only。把安装当 dry-run 会真实改变 Rust 状态；Swift 自行模拟合并则违反 brief。两者都没有做。

需要后续先裁决并批准不消费式 preview/finalize 或等价契约，再实现本轮未完成部分；不能静默扩大 Task 9 去改 Task 3/ABI。

### B. Swift 尚无完整 V2 effect/publication 管线

现有 `AIWireCodec` 解码仍是旧 effect 1–15；V2 的 16–19 在常量/DTO 层存在，但没有完整连接到 `TrackBCoordinator` 的解码、install、文本/身份/布局 owned publication、OrderPublished 确认与导航。现有 `RustAIHostBridge.selectDisplayCandidate` 入口确实存在，但没有可安全授信的当前 V2 publication stamp，不能凭 UI snapshot 构造授信身份直接调用。

本轮没有伪造第二套 Swift 状态机，没有在 Swift 删 L1/截断 correction。以下仍未完成：

- OrderInstallV2 → RankInstalledV2 → 原 OrderPublished 的生产发布链；
- 非按键阶段 3 轮几何收敛、震荡/超限/身份变化的合法 rank-only 回退；
- V2 实际统一选择与真实 Engine commit/学习；
- 尾槽挤出 L1 后仍可翻页选择的端到端测试、容量不足的真实合并测试；
- 纠错抢首隐藏旧 Continuation 的 production 接线。

现有 UI 测试只证明 payload/绘制/派发，不冒充上述 Rust 发布与选择功能已完成。

## 实际验证

全部命令在工作树执行，环境为：

```sh
export LINGXI_FFI_ARCHIVE=/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl/core/target/release/libffi.a
swift build --package-path apple/macos
swift test --package-path apple/macos --filter CorrectionSelectionTests
swift test --package-path apple/macos --filter CorrectionAccentTests
swift test --package-path apple/macos --filter NavigationTests
swift test --package-path apple/macos --filter PanelGeometryTests
swift test --package-path apple/macos --filter TrackBTests
swift test --package-path apple/macos --filter FrameGateTests
```

| 检查 | 最终实际结果 |
| --- | --- |
| swift build | exit 0 |
| CorrectionSelectionTests | 6 项，0 失败 |
| CorrectionAccentTests | 4 项，0 失败 |
| NavigationTests | 72 项，0 失败 |
| PanelGeometryTests | 164 项，1 项跳过，0 失败 |
| TrackBTests | 44 项，1 项跳过，0 失败 |
| FrameGateTests | 7 项，0 失败 |

新增 selection 测试覆盖显式来源（含高位普通 ID/低位 correction ID）、AI 构造拒绝缺失/重复映射、所有 stale 身份字段、旧 payload 拒绝、收起/编号绑定、真实面板 stale mouse-up 与旧 AX、四种来源解析同一 payload。新增 accent 测试覆盖 leading/行高/hit rect、普通候选 AX 无标识、浅深/选中态颜色、1×/2×离屏 vector 实际填充与路径边界。固定件为原创文本。

RED 记录：初次编译先暴露旧 partial 的 `.pi` 类型歧义；纠正后新增测试因缺少 `correctionGeometry`/`showsCorrectionAccent` 失败，然后实现并 GREEN。最终日志为 `/tmp/lingxi-task9-final-*.log`，未提交运行日志。

跳过项：PanelRenderHarnessTests 需要用户本地提供 `LINGXI_UI_RENDER_SPEC`；TrackB 的原生 Apple Foundation Models 质量测试需要 `LINGXI_NATIVE_FM_QUALITY=1` 和用户单独授权，本轮未启用。没有执行真实 Cloud/FM、真实输入客户端交互、系统截图像素对照、Rust 重编译/全量测试、性能测量或端到端学习验证。运行过 `git diff --check`，最终提交前再次检查；提交后的 clean status 在交付时另行验证。

## 后续安全续接点

保留本提交的 failable 身份模型、显式 source、绘制与 UI 测试；先解决 A，再补 B。仅在 owned V2 publication 完整匹配当前宿主/FFI 身份后，才能替换 InputController 的 AI 拒绝分支，调用已有 trusted `selectDisplayCandidate`。在此前不能声称 Task 9 已完成或允许真实纠错候选发布。
