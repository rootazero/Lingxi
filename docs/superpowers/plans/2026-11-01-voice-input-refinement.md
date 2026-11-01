# Voice Input Refinement Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 macOS 上交付完整可用的灵犀语音输入：可配置按住说话、简洁光标处胶囊、整段识别与本地/第三方 AI 精修、一次上屏及原设置窗口内的语音页，同时保持共享核心可替换平台 Provider。

**Architecture:** 保留独立 `LingxiVoiceHost` 的 take 状态机与 Provider 边界。流式 ASR 只产生内部 transcript；停止后由 `VoiceRefining` 路由选择本地或共享云端文本模型，终稿只提交一次。`InputController` 负责 CloudAI、IMK、AppKit 和 Preferences 组合，不让共享 Host 依赖这些平台模块。UI 与快捷键先以纯值 reducer 建模，再由 macOS 适配器驱动。

**Tech Stack:** Rust workspace/FFI、Swift 6 strict concurrency、SwiftPM、AppKit、InputMethodKit、AVAudioEngine、Apple SpeechAnalyzer/SpeechTranscriber、Foundation Models、既有 CloudAI/HostSupport。

**Design:** `docs/superpowers/specs/2026-11-01-voice-input-refinement-design.md`

## Global Constraints

- 只修改当前 worktree/分支；每个完成任务独立提交，合入前统一验收。
- macOS 完整交付；共享核心不引用 AppKit、IMK、CloudAI 或 Windows/Linux 专有 API，不声称本次跨平台可运行。
- 先连线既有能力，再清理确定不可达的旧 Voice Track B；不扩写不相关键盘 L1–L3。
- ASR 永远可独立工作；AI 关闭、无 key、门禁拒绝、错误、取消或超时均不阻塞 raw final 输出，取消除外——取消不上屏。
- 本地模型不可用回退 raw，**不得静默上传云端**。云端请求只发送当前完整 transcript，不发送音频、剪贴板、相邻上下文或历史。
- 复用 `LingxiConfigurationStore`、CloudAI 白名单/ephemeral transport 和 config.json 明文凭据规则；禁止新增 keychain、第二份 API key 或供应商网络栈。
- 语音精修不复用 L3 consent；设置页明确说明当前云端目的地会收到整段 transcript。
- 胶囊不显示实时转写，不伪造 Thinking/Searching；波形只来自实际音量，定位锚点在本次 take 内固定。
- 默认按住 Fn/Globe；自定义普通键必须带修饰键。快捷键监听不得改变普通键盘输入、组合键或既有 Fn 规则。
- 所有任务遵循 TDD；真实测试失败不得声称通过。测试从 `core` 或 `apple/macos` 包目录运行，不从仓库根运行。
- 两条实施线仅在共享契约稳定后并行：A=Rust/Host/精修路由，B=设置/快捷键/胶囊。`VoicePipeline.swift` 和 Preferences 集成由主 agent 串行收口，避免并发写同一文件。

## Review Focus

1. 云端门禁在触网前完成，配置切换、secure input、目标切换、取消及迟到响应不能泄漏或上屏。
2. 本地 750ms 与云端 8s 预算共用同一 effect 生命周期，不能出现双 timer、双 completion 或永久等待。
3. 自定义快捷键的按下/释放状态、event tap 被系统禁用、设置录制期间暂停全局触发及权限失败。
4. 光标坐标转换、多屏、窗口切换与固定锚点；失败只影响 UI 位置，不影响 transcript。
5. 删除 Rust Track B 后 final-only Track C 仍可用，preview 不触发 provider。
6. 设置迁移保留旧 locale/refinement，主 Preferences 与菜单不再各持一套窗口/状态。

---

### Task 1: 固化语音设置与快捷键值语义

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceTypes.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceHotkey.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceHotkeyTests.swift`
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift`

**Interfaces:**
```swift
struct VoiceHotkey: Codable, Equatable, Sendable {
    var keyCode: UInt16
    var modifiers: UInt64
    static let functionGlobe: VoiceHotkey
}

struct VoiceSettings: Equatable, Sendable {
    var enabled: Bool
    var selectedLocaleIdentifier: String
    var refinementEnabled: Bool
    var overlayPlacement: VoiceOverlayPlacement
    var hotkey: VoiceHotkey
}
```

- [ ] 先写失败测试：旧 JSON 仅含 locale/refinement 时迁移为 enabled=true、cursorPreferred、Fn/Globe；新设置 round-trip；无修饰普通键被拒绝，Fn/Globe 与带修饰组合可用。
- [ ] 用纯值类型实现快捷键验证、显示名称所需的中性数据和按住状态 reducer：完整组合按下→start，释放任一必需键→stop，重复 flags/key 事件不重复 start。
- [ ] 保持存储只含语音专属字段，不读取或复制 CloudAI 配置。
- [ ] 运行 `cd apple/macos && swift test --filter VoiceHotkeyTests && swift test --filter VoiceSettingsStoreTests`。
- [ ] 提交：`feat(voice): add configurable hotkey settings`

### Task 2: 清除 Voice Track B 残留并验证 final-only 管线

**Files:**
- Modify: `core/crates/ai/src/runtime/voice.rs`
- Modify or remove only confirmed dead modules: `core/crates/ai/src/runtime/track_bc.rs`, `core/crates/ai/src/runtime/track_bc_continuation.rs`
- Modify: `core/crates/ai/tests/voice_runtime.rs`, `core/crates/ai/tests/voice_tracks.rs`, `core/crates/ai/tests/voice_cancellation.rs`
- Check only: `core/crates/ai-ffi/src/voice_ffi.rs`

- [ ] 先用现有 public API 写失败回归：preview/最终前的内部 transcript 不产生 LLM request；stop 后恰好一次 Track C；取消和迟到结果不发布终稿。
- [ ] 删除 preview→continuation 的活路径及其只服务该路径的状态/测试；保留 final-only Track C、generation 和 FFI 契约。若符号仍被公开 FFI 使用，先修调用者再删，不做机械删除。
- [ ] 运行 `cd core && cargo test -p ai --test voice_runtime --test voice_tracks --test voice_cancellation`，再运行 `cargo test --workspace`。
- [ ] 提交：`refactor(voice): remove preview continuation pipeline`

### Task 3: 让精修预算随 Provider 路由变化

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/SpeechProvider.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift`
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceEffectExecutorTests.swift`
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceHostTests.swift`

**Interfaces:**
```swift
protocol VoiceRefining: Sendable {
    var timeout: Duration { get }
    func refine(text: String, locale: Locale, requestID: UUID) async throws -> String
}
```

- [ ] 写失败测试：本地路由使用既有 750ms；云端路由使用 8s；慢本地/云端分别 raw fallback；取消立即完成一次；旧 request/timer 结果不能完成新 take。
- [ ] 将 timeout 从 executor 固定构造参数改为当前 refiner/effect 的预算；只保留一个竞争 timer 和一个结果所有权边界，不叠加第二套超时。
- [ ] 保持空 transcript 跳过精修，空精修结果、错误、取消均走既有 raw/terminal 语义。
- [ ] 运行 `cd apple/macos && swift test --filter VoiceEffectExecutorTests && swift test --filter VoiceHostTests`。
- [ ] 提交：`feat(voice): route refinement deadlines by provider`

### Task 4: 抽取共享精修约束并接通第三方 AI

**Files:**
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceRefinementPolicy.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/FoundationVoiceRefinementProvider.swift`
- Create: `apple/macos/Sources/InputController/VoiceRefinementRouter.swift`
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`（主 agent 集成时）
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceRefinementPolicyTests.swift`
- Create: `apple/macos/Tests/VoiceHostWiringTests/VoiceRefinementRouterTests.swift`

**Interfaces:**
```swift
enum VoiceRefinementPolicy {
    static let cloudTimeout: Duration = .seconds(8)
    static func validated(_ candidate: String, raw: String, locale: Locale) throws -> String
}

@MainActor
final class VoiceRefinementRouter: VoiceRefining {
    // nonisolated timeout 读取加锁的本地/云端预算快照；refine 跳转到 MainActor。
    // 不把整个 VoiceRefining 协议隔离到 MainActor。
}
```

- [ ] 先写约束失败测试：混写保留原语言内容、不翻译、不追加回答/标题/指令；空文本、错误 locale/请求归属、未知敏感模式和无意义改写有明确结果。
- [ ] 将现有 `FoundationVoiceRefinementProvider` 的约束复用到共享 policy，Foundation provider 与云端路由都调用同一约束，避免两套 prompt/validator 漂移。
- [ ] 在 InputController 层用 `CloudAIConfiguration`、统一配置 revision、`CloudRewriteTransport.start(...)` 和 voice-specific gate 实现云端 `VoiceRefining`。门禁必须覆盖：语音开关、refinement 开关、AI 总开关、provider=cloud、稳定 config revision、secure input、原始目标仍有效、request/take 未取消。
- [ ] 用 continuation 包装现有 callback transport；Task 取消必须取消 `CloudRewriteTask`，late completion 只能 resume 一次。复用 HTTPS 白名单、4096-byte 输入上限、ephemeral session 和 config.json key。
- [ ] 写 fake transport/clock 测试：无 key、AI 关闭、secure input、配置改变、目标改变、超时、断网、迟到响应均不触网或不上屏；允许时只发送 transcript。
- [ ] 运行 `cd apple/macos && swift test --filter VoiceRefinementPolicyTests && swift test --filter VoiceRefinementRouterTests`。
- [ ] 提交：`feat(voice): connect shared cloud refinement`

### Task 5: 接入全局可配置快捷键与权限失败状态

**Files:**
- Create: `apple/macos/Sources/InputController/VoiceHotkeyMonitor.swift`
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`（主 agent 集成时）
- Create: `apple/macos/Tests/VoiceHostWiringTests/VoiceHotkeyMonitorTests.swift`
- Modify: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`

- [ ] 先写 reducer/adapter 失败测试：Fn press/release、自定义组合、重复按键、Esc、事件乱序、设置变更、tap 被禁用/恢复、无权限均产生确定的 start/stop/cancel/status。
- [ ] 用 macOS event tap 适配器监听 flagsChanged/keyDown/keyUp；只消费当前有效语音快捷键和活动 take 的 Esc，其他事件原样返回。监听生命周期随 VoicePipeline 启停，不在 deinit 之外遗留 run-loop source。
- [ ] 权限不可用时保留菜单开始/停止，界面显示可操作的权限说明；event tap 被系统禁用后停止当前 take 并允许重建，不能卡住在“正在录音”。
- [ ] 设置录制快捷键时暂停全局触发，保存/取消后恢复；活动 take 期间不允许热替换绑定。
- [ ] 运行 `cd apple/macos && swift test --filter VoiceHotkeyMonitorTests && swift test --filter VoiceHostWiringTests`。
- [ ] 提交：`feat(voice): connect configurable global hotkey`

### Task 6: 用真实状态驱动简洁光标胶囊

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceEnvironment.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/AudioCapture.swift`
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`（主 agent 集成时）
- Modify: `apple/macos/Sources/LingxiVoiceIMK/IMKVoiceEnvironment.swift`
- Modify: `apple/macos/Tests/LingxiVoiceIMKTests/IMKVoiceEnvironmentTests.swift`
- Modify test conformers: `apple/macos/Tests/LingxiVoiceHostTests/VoiceHostTests.swift`, `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`（或给锚点要求提供默认 nil 实现）
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`
- Create if needed: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift`

- [ ] 先写纯布局/状态测试：preparing/listening/stopping/refining/failed、0/59/60 秒格式、波形有界采样、光标上方/下方/屏幕边界、多屏可见 frame、固定锚点与 bottom-center fallback。
- [ ] 将旧 420×180 工具面板改为无标题非关键胶囊：取消、实际音量波形、时长、停止/确认；只显示阶段与可操作错误，不显示 partial/final 文本。保留 `VoiceOverlayPresentation` 默认 normal 的生产语义，所有 UI 测试显式 offscreen/headless，禁止测试窗口闪到用户屏幕。
- [ ] 扩展 `VoiceEnvironment` 提供平台无关锚点值；IMK adapter 在 start 时从 `cursorRect(for:)` 转换一次屏幕坐标，take 内固定。设置可选 cursorPreferred/bottomCenter，拿不到锚点时仅位置回退。
- [ ] 音量采样来自实际 capture callback，经 MainActor 限频更新；不得增加第二路音频采集、无界数组或普通按键后台任务。
- [ ] 保持 VoiceHost 不 import AppKit/IMK；取消、停止和设置动作仍走既有 pipeline/host。
- [ ] 运行 `cd apple/macos && swift test --filter VoiceOverlay && swift test --filter IMKVoiceEnvironmentTests`。
- [ ] 提交：`feat(voice): replace recording panel with cursor capsule`

### Task 7: 把语音设置整合进主 Preferences

**Files:**
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`（主 agent）
- Modify: `apple/macos/Sources/LingxiVoiceHost/SpeechModelController.swift` only if its existing locale/status API needs a UI-facing projection
- Modify: `apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift`
- Modify: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`

- [ ] 先写失败测试：voice category 名称/identifier/itemIdentifiers 唯一；页面可被选中和刷新；菜单打开主窗口的 voice 页；不再创建独立 Voice Settings utility window。
- [ ] 新页包含：启用语音、按住快捷键录制/恢复默认、胶囊位置、识别语言、模型状态与既有下载动作、AI 精修开关、当前本地/云端路由摘要和隐私说明、打开云端 AI 设置入口。
- [ ] 语言列表来自 SpeechTranscriber 实际支持/canonical locale 与状态查询，不再硬编码七国语言；下载沿用 `SpeechModelController` 状态机。
- [ ] 云 endpoint/model/key 只显示/编辑统一配置，不复制到 voice-settings.json；未来 Lingxi 官方 API 只新增同一路由 Provider/allowlist 配置。
- [ ] 给 PreferencesWindowController 增加选择指定 category 的公开入口；VoicePipeline 菜单和权限/模型错误统一调用它。
- [ ] 运行 `cd apple/macos && swift test --filter PreferencesSidebarTests && swift test --filter VoiceHostWiringTests`。
- [ ] 提交：`feat(voice): integrate voice preferences`

### Task 8: 集成生命周期、清理孤立 UI 并做端到端验收

**Files:**
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift` only for activation/deactivation or menu wiring gaps
- Modify: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`
- Modify: `docs/voice-input.md`
- Verify: `apple/macos/scripts/*voice*`, `apple/macos/Tests/TrackBTests/VoiceReleaseMetadataTests.swift`

- [ ] 主 agent 合并两条线后先跑完整 focused tests，解决接口/actor/存储契约冲突，再写端到端失败测试。
- [ ] 验证真实生产 composition：Fn/custom hotkey→permissions/model→ASR→local/cloud refinement→IMK 一次 insert；activate 换 client 取消旧 take；deactivate/cancel 清 audio/provider/network/timer/overlay。
- [ ] 删除独立设置窗、旧 overlay 文案/预览状态和确定无调用的类型；不以注释保留死代码。
- [ ] 运行 `cd core && cargo fmt --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace`。
- [ ] 运行 `cd apple/macos && swift test`；若系统 secure-input 环境导致既有 L1 测试降级，记录为环境阻塞，不能写成全绿。
- [ ] 运行既有 voice replay、release/build/install gates；更新 `docs/voice-input.md` 的实际命令、云端隐私和限制。
- [ ] 在真实 macOS 场景验证并记录：麦克风/语音识别权限、中文和英文模型、Fn 与自定义快捷键、取消/重复开始、目标切换、多屏、第三方 AI 成功与断网回退、raw 撤销。固定 WAV 只证明状态/传输，不证明 ASR 准确率。
- [ ] 按 P50/P95/P99 记录热启动、final→raw、final→云端精修；未经实测不声称达到性能目标。
- [ ] 提交：`fix(voice): complete end-to-end input wiring`

## Execution Order

1. 主 agent 先验收 Task 1 的共享设置/hotkey 契约。
2. 线 A：Task 2 → Task 3 → Task 4；线 B：Task 5 → Task 6 → Task 7。两线不得同时修改 `VoicePipeline.swift`，仅提交各自独立模块和测试。
3. 主 agent 串行完成 `VoicePipeline`/Preferences/InputController 组合，执行 Task 8。
4. 独立 reviewer 按 Review Focus 复审；发现的问题回到对应任务修复，不通过叠加适配层绕过根因。
