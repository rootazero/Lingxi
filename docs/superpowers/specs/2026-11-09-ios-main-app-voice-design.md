# iOS 主 App 语音实现边界

**2026-11-09 实施细化。** 落实已批准的设置功能对齐计划 Task6；不新增语音聊天产品、不改键盘架构。6c0 本机精炼合同评审通过后才实施。本稿的技术/默认值是构建者选择，必须在测试/评审中核验。

## 目标与平台边界

主 App 有真实语音输入、语言/模型状态与显式下载、权限、取消和可选终稿精炼；键盘扩展只解释系统听写/主 App 边界，永不录音。默认关闭的配置不触发权限、捕获、下载或推理。Rust 只处理文字/状态/调度；所有音频、Speech SDK、URLSession、UI/应用生命周期留在 Swift 各自 owner。

ASR 选用现有 macOS 实现已经使用的 on-device SpeechTranscriber/SpeechAnalyzer 与 AssetInventory（OS26）。复用其音频格式校准、时段聚合、模型库存/下载和错误语义；不引第三方模型库、不悄悄走旧 SFSpeechRecognizer 的服务器回退。设备/语言/模型不可用是实际 provider 状态，不能写成“整个 iOS 语音无法实现”。没有现成官方音频 endpoint 时不声称实现云端音频上传。

## 结构与序列

- Foundation-only LingxiVoiceContracts 仍只含 DTO/wire/协议/纯文本规则；不要加入 UIKit/AVFAudio/Speech。
- 新 iOS 主 App voice runtime/driver target 依赖既有 IOSVoiceEngine、IOSShared 配置和这些合同。SDK/AVAudioSession 是 iOS platform-only；新产品只接主 App，不接键盘扩展。纯 VoiceRefinementPolicy 若共享，机械提取并保留 macOS 导出，不复制另一套规则。
- Swift 主 actor runtime 接受可注入的 permissions/model inventory/audio/speech/refiner/clock/live environment/output target。注入缝是硬件边界和现有独立概念，不建设通用框架。默认真实实现要编译进 App，测试不用实际设备/模型/网络。
- start 只来自用户操作：检查启用/当前前台/非安全目标，获取必要麦克风权限（不在 init/viewLoad 提示），要求已安装的语言模型，再创建/配置原生会话并启动采音/识别。开始听写不会暗中安装模型；只有显式下载动作调用 AssetInventory 安装。
- 使用独立宿主 take counter，按6b合同跨同一 bridge 生命周期单调增长；不使用 native generation 代替。每次异步返回检查 epoch/take/当前配置/前台与目标。
- 实际 Speech partial/stable/final 驱动原生 VoiceInput；Rust wake/deadline 由注入的同域单调毫秒时钟触发。预览独立于用户文档，不能反复插入 partial。原生终稿/精炼/fallback 只能最终发布一次。
- finish 停采音并等待受限 finalization，不提前用 secure.closed 杀死允许中的收尾。cancel/安全输入/禁用/场景离开/身份变化先同步关闭状态和原生隐私，再物理停止音频/识别/推理/网络；迟到返回零输出。权限对话框/后台异步必须重新检查当前状态，不能授权返回后在后台自动开麦。

## 音频与模型

正确配置 main-App AVAudioSession；请求麦克风只随真实用户 start，权限拒绝不捕获。按真实设备格式及 SpeechAnalyzer.bestAvailableAudioFormat 校准，不假定16kHz。tap 的借用 buffer 在离开 callback 前拥有化/转换，以有界流交给识别 actor；取消要真正 stop/remove tap/finish stream。复用已有格式/重叠时间段聚合算法，避免重复 final 与无界积压。

模型查询只读可用语言/安装状态；下载由用户按钮授权，状态和 stale locale 请求受 epoch 保护。系统托管的安装若没有可物理取消 API，应如实说明，不能伪造取消成功；这不改变采音/AI请求必须物理取消的责任。

## 可选精炼与隐私

ASR 本机，不依赖云 key/完全访问。精炼只有 voiceRefinementEnabled 与相应 AI/隐私/可用性门允许才做；失效/超时/模型不可用保持原始终稿，不阻塞听写或键盘 L1。

Local 只使用真实 FoundationModels-only refiner，不能在失败时上云。使用6c0真实 LocalOnly请求、known-local能力与已审核 native映射；原生/宿主 generation 保持区分。无物理取消API的本机推理保留占用槽到真正返回，旧结果丢弃，不能通过重建逻辑 owner 叠加推理。

语音终稿精炼遵循统一 provider；provider=Cloud 时实现真实文字精炼，只发送文字，不发送音频：
- 使用既有官方 HTTPS origin/model/明文 config.json key与有界无重定向 transport，不能伪造 L2 envelope/scope来复用。
- 独立 Voice consent：origin、非零policyRevision、granted和精确 `cloud-voice-refine-v1:transcript`；L2组合授权不覆盖语音。保存endpoint/key或启用语音不自动授予许可。
- 最终 LIVE scene/secure/config/take/request/privacy/consent检查，必须紧邻 key读取和 physical start，中间无未验证 await/actor hop。关闭、配置切换或保存失败时 admission维持关闭，物理取消旧请求；保存成功才发布新快照。
- 原生 LocalOnly请求永不交给Cloud；用户选Cloud但无法处理LocalOnly时保留原始听写，不自动换本机模型。
- 本地脱敏先于发送；若 native/Swift脱敏改变与原始终稿绑定的证据，保守跳过该次Cloud精炼，避免掩码被写回/原文丢失。任何模型结果再经过现有纯文本VoiceRefinementPolicy，失败回原文。
- 只包含目的model/固定system+locale+获准有界transcript/options；无native身份、凭据、任意文档上下文。复用现有byte上限（transcript4096UTF8、响应64KiB，请求明确上限），可选精炼总预算有界，Local默认750ms，Cloud最多2s。responseSpeed可用现有输出预算，不新增未消费档位。

本段授权/传输只有真正 owner 实现时才增加配置/控制；本机听写不能因Cloud未配置而被禁用。

## 最小主 App 界面与配置

独立可进入的语音页：启用/语言、真实模型与权限状态、显式下载、开始/结束/取消、预览状态与可编辑终稿。Cloud精炼如提供则显示独立目的/字段/用途/数据保留授权，配置页保持统一key/endpoint，不做第二credential store。全分类设置入口仍为Task7，复用此功能页。

成功状态按现有10/15/20/30秒（默认15）消退，不删UITextView已提交文字。全局Fn快捷键/AppKit浮窗没有可用的iOS等价owner时只解释，不放假开关。

输出只到当前主App拥有的目标。输出take/epoch/目标token/编辑revision/前台及安全条件必须在一次主actor写入前实时匹配；用户移动/编辑/离开时不写错位置。只经一个输出入口插入原生确认的终稿，不能直接写provider.text或伪造外部文档readback；未插入结果可保留预览供用户主动复制。无自动剪贴板读取/发送，也不启用键盘扩展自动L3。

## 测试与验收

测试先行：实际native桥接/调度/结果投递 + 注入权限/音频/识别/模型库存/精炼/clock + main-App目标writer，证明许可/模型拒绝、开始/收尾/超时、取消/迟到/locale切换、已知本机/Cloud门、一次输出、文档变更拒绝和状态消退不删文字。音频格式/owned buffer/有界流用原始合成PCM离线测试，不录音。Cloud用受控URL loader，零真实凭据/网络。

SDK边界真实实现编译并链接主App；不应把iOS音频产品链接到keyboard extension。普通Swift value tests保持可注入/无Rust archive要求；原生和Xcode App/FFI测试明确链接真实archive。运行相关Rust、共享、iOS普通/原生、Xcode和macOS兼容回归/独立评审，报告所有skips/历史非绿限制。覆盖率目标不代替真实硬件、模型推理、下载、云服务/签名AppGroup验收；未做这些就明确列出，不能声明性能或识别准确率达标。
