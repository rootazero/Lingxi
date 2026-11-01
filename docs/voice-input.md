# Voice input

灵犀的语音输入是独立的 Voice Host 模块。它负责一次语音 take 的状态、音频生命周期、Apple Speech 结果和最终输出；它不经过 L1 拼音、双拼、候选、组合文本或中文学习，也不依赖键盘输入模式。当前版本仍集成在灵犀输入法中，模块边界保留了未来抽成独立 typeless 类应用的可能性。

## 用户流程

在灵犀输入法的文本框中按住 Fn/Globe 开始说话，松开完成；Esc 取消。偏好设置 → 语音输入 → 按住快捷键可录制带修饰键的组合，也可恢复默认 Fn/Globe。录制期间暂停语音快捷键监听，避免将设置按键当成录音指令。

设置页显示快捷键监听状态。全局监听依赖辅助功能权限；灵犀目前使用 ad-hoc 签名，重新构建安装后签名变化，已有授权可能失效（已实际观测到辅助功能授权失效）。默认 Fn/Globe 因此还会通过输入法自身的修饰键事件触发：只要灵犀是当前输入法，即使全局监听未授权也能按住 Fn/Globe 说话，Esc 取消。自定义组合键仍需全局监听：在辅助功能中移除并重新添加“灵犀”，切回灵犀输入法后点“重试快捷键”。麦克风和语音识别权限单独显示，首次开始语音输入时由系统弹窗请求。监听中断可点“重试快捷键”，也可从输入法菜单的 Voice Input… 开始。如果 Fn/Globe 同时触发系统功能，可在系统设置 → 键盘中将该键设为“不执行任何操作”，或改用组合键。

更新后若仍显示旧设置页，请退出旧宿主再重新选择灵犀，或注销后重新登录；只替换磁盘 App 不会更新已经运行的进程。同一账户避免同时保留系统目录和用户目录的安装副本。

用户选择一个 Locale 后开始语音输入。面板显示准备、录音、预览和终稿状态。预览只更新语音面板；终稿在确认发布后只提交一次。当前 IMK 输出适配器的 `accepted` 表示目标输入客户端接受了提交调用，不表示文本已经通过 readback 在目标应用中可见。IMK 无返回值时不会自动重试，因此实际应用中的焦点、富文本和目标客户端行为仍需要单独验证。

停止会让音频队列排空，等待识别器处理尾部音频，然后发布终稿。取消会使当前 take 失效，丢弃迟到的音频和识别结果，并且不产生输出。重新开始会创建新的 take 身份；旧 take 的回调不能修改新 take 的状态。

## 语言和离线模型

Locale 是用户明确选择的 Apple Speech Locale。当前固定 replay 覆盖 `zh-CN`、`en-US` 和 `fr-FR`，其音频夹具是合成音调，只验证 WAV 解码、48 kHz 立体声到 16 kHz 单声道的传输和队列边界，不验证语音识别准确率。真实 Apple Speech 测试不会默认运行，只有设置 `LINGXI_VOICE_LIVE_TEST=1` 才会启用。

识别使用 Apple SpeechAnalyzer/SpeechTranscriber 原生 Provider。默认 replay 不需要麦克风、权限、网络或 Apple 模型。真实测试先检查现有权限和对应模型是否为 `ready`；缺少任一条件时明确跳过，不弹权限请求，也不下载模型。产品运行时的模型准备状态和系统安装动作由 Apple Speech 模型控制器报告，用户应在开始使用某个 Locale 前完成系统模型安装。

## 权限

首次使用需要 macOS 麦克风权限和语音识别权限。应用 bundle 声明 `NSMicrophoneUsageDescription` 与 `NSSpeechRecognitionUsageDescription`，并在签名中携带 `com.apple.security.device.audio-input` 与 `com.apple.security.personal-information.speech-recognition`。构建门禁会检查源 plist、entitlements 文件和签名后 bundle 的实际内容；缺失、空字符串、错误类型或错误的 entitlement 值都会失败。

拒绝或撤销权限时，语音 take 不能进入可用的录音/识别流程。权限门禁独立于键盘输入，语音失败不应阻断 L1 键盘输入。

## 精炼和终稿

识别终稿首先形成 raw 文本。之后可以请求精炼，复用键盘输入的统一 AI 路由选择本地 Provider 或用户配置且通过安全门禁的第三方云端 Provider。云端只处理完整 transcript 的文本精炼，不承担云端 ASR；精炼不可用、超时或失败时回退到 raw 文本。语音设置只保存语音开关、Locale、快捷键和界面状态，不复制统一配置中的 endpoint、model 或 API key，也不自动引入 Voice Track B continuation。

当前集成验证覆盖了精炼执行器的虚拟 750 ms deadline 和 raw fallback 计时。真实 Rust bridge 的精炼链路现在区分 Rust runtime generation 与 Swift `VoiceTake` identity：`VoiceEffectExecutor` 以 request ID 和当前 take ID 验证请求，runtime generation 只用于 Rust provider 请求的匹配。Rust 在携带 pending provider request 的 refinement acknowledgement 上返回非 terminal 帧；refined delivery 完成后才发布一次终稿。精炼失败或超时仍回退到 raw 文本。

## 隐私

默认 replay 夹具不含录音、个人信息、凭据或第三方音频。生产音频只在 Swift 音频管线中转换并送入 Apple Speech Provider；Voice Host 不把音频送入云端 ASR。语音文本只在当前 take 的预览、终稿和已授权的输出/精炼路径中流转。取消会丢弃当前 take 的未发布结果。目标应用的可见性仍由 IMK 客户端决定，`accepted` 不能被解释为目标应用已读回文本。

## 当前边界和后续验证

本版本的默认测试证明的是确定性传输和状态机行为：三种 Locale、preview/stable/final/accepted、stop drain、cancel no output、old-take isolation，以及 20 次完成后的对象释放观察。fake ASR、debug SwiftPM、无网络环境下的性能观测为：executor timeout n=20，P50/P95/P99 为 3.035/3.081/3.122 ms；preview→overlay n=20 为 0.081/0.114/0.180 ms；stop→raw accepted n=20 为 2.283/2.694/3.165 ms；warm start n=19 为 0.535/1.042/1.042 ms；cold start n=1 为 8.105 ms；release observation n=20 为 8.704/9.837/88.559 ms。release observation 和 RSS/CPU 高水位只是观测，不能证明无泄漏或达到产品门槛。

仍需在真实受支持的 macOS 环境中验证不同麦克风、静音、短句、长句、停顿、权限撤销、模型安装/取消、应用焦点、富文本和多个目标应用的实际可见性。未来独立 App 可以复用 Voice Host、Apple Provider、模型准备和输出端口；当前 IMK 适配器、输入法生命周期和语音面板仍属于 Lingxi 集成层。
