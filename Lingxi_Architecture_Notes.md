# 灵犀 (Lingxi) 中文输入法架构笔记

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 本笔记保留历史架构背景；其中 L2 重排/独立 Continuation 与 L3 仅显式触发的旧三层语义已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` 覆盖。当前实现以该 spec 为准；不冲突的 Rust/Swift 边界、隐私和输入法职责继续有效。

2026-09-23 修订 §一、§二、§三、§四、§五，依据 `docs/superpowers/specs/2026-09-23-direction-revision-design.md`；铁律以 `CLAUDE.md` 为准，本文是展开说明。

2026-10-06 修订（单仓库迁移）：仓库以 MIT 许可整体公开（2026-12-25 修订）；Rust workspace 在 `core/`，内部 crate 采用短名，平台目录不再是公开边界。

## 一、 核心定位与商业策略
*   **现代系统锁定**：放弃历史包袱，仅支持现代苹果系统生态（如 iOS 16+），以全面释放 Swift 6 严格并发检查（Strict Concurrency）和现代内存管理的潜力。
*   **整体开源与官方服务**：以 MIT 许可整体公开 Rust 核心与平台宿主代码，自证隐私安全并建立技术声誉（2026-12-25 修订）。官方签名发行、更新支持和 Lingxi Cloud 负责商业化，不再依靠闭源 UI 的 Open Core 分界。
*   **商业闭环与双模架构**：基础买断版提供极速本地引擎、原生 UI 与端侧 AI；Pro 订阅版提供云端意图预测与知识代理服务；同时提供 cloud（自带 API 密钥）模式供极客选择。

## 二、 极致性能的前端渲染与触控引擎 (Swift 端)
iOS 扩展内存上限因设备而异且苹果无固定承诺，以真机 `phys_footprint` profiling 控峰值；在此约束下放弃系统 UI 控件，采用纯数学计算与 GPU 加速。
*   **按键降维**：键盘是一块单一画布，将按键定义为轻量级 `struct`（包含 `renderFrame` 和 `hitFrame`），在初始化时一次性计算好布局。
*   **原始触控路由**：开启多点触控，通过接管 `touchesBegan/Moved/Ended`，以 `UITouch` 内存地址为 ID，追踪手指生命周期与滑动平移。
*   **二级热区补偿 (Fat-Finger)**：先通过 `contains` 进行快速命中；若未命中，计算触摸点到各按键中心点的欧式距离，路由给最近按键，实现极速盲打容错。
*   **AI 动态热区变形**：底层引擎预测后续可能输入的字符，Swift 在内存中静默放大这些高概率字符的物理感知热区，视觉保持克制。
*   **原生放大气泡**：弃用 `draw(_:)` 重绘，使用 `UIBezierPath` 绘制气泡，交由硬件加速的 `CAShapeLayer` 渲染，开启硬件栅格化 (`shouldRasterize`)，并严格设定阴影路径 (`shadowPath`) 避免离屏渲染开销。
*   **全局对象池**：内存中仅维持 1-2 个气泡实例，滑动时通过 `CATransaction` 关闭隐式动画，直接平移坐标和更新文本，实现 120Hz 下的无缝状态复用。

## 三、 高性能双层词库与 C ABI 桥接 (Rust 核心)
Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时；两者之间只有一条极窄的 C ABI。
*   **单一 C ABI 边界**：`ffi` 用 cbindgen 导出少量粗粒度函数——一次 `process(event)` 在 Rust 内完成解析、状态更新、查词、候选生成与排序后返回整帧；固定布局 struct、UTF-8 字节切片、opaque handle；Swift 提供方的异步结果用 `deliver(generation, bytes)` 推回。不做细粒度逐候选调用，不做复杂对象自动映射。Rust 不认识任何 Apple 类型。
*   **Zero-Copy 热路径**：Rust 核心将底层 mmap 的内存基地址传给 Swift。高频查词时，Rust 仅返回带有偏移量（Offset）和长度（Length）的轻量 Token（`TextRef::Static { word_id }`）。Swift 通过 `String(bytesNoCopy:)` 直接读取，实现 O(1) 内存分配。
*   **静态与动态词库解耦**：
    *   **静态基座层**：使用 mmap 映射只读的二进制核心词库（`.lx`，覆盖 95% 场景），零内存分配。
    *   **动态增量层**：引擎单线程持有用户词与个人 n-gram 的内存表；落盘线程只收不可变快照，防抖后以 TSV 原子写入（引擎 spec §8）。
*   **无感自生长融合**：查词时在内存中对两层结果进行零拷贝合并重排；用户上屏选词时自动更新动态权重，彻底抛弃让用户手动导入词库的落后体验。

## 四、 AI 编排与隐私合规架构
AI 不取代输入引擎，而是编排输入引擎；Rust 编排、Swift 传输。
*   **三层**：L1 确定性输入引擎（Rust，永不依赖 AI）；L2 只在当前拼音和有界上屏上下文证明通过后，把准确词汇放入首行尾槽并在候选区上方提供独立联想；L3 在 macOS 句界后对 Lingxi 自产句执行严格错别字替换，iOS 键盘扩展 v1 关闭 L3 自动纠错。
*   **三轨**：Track A 实时（同步本地，AI 永不进入）；Track B 候选/联想预测（异步，结果带 generation，过期即弃）；Track C 句界后自动纠错（独立 correction generation 和自产句 proof）。`ai` 的 Scheduler 是唯一调度点，负责 debounce、取消、预算与模型路由。
*   **Intent Bus**：键盘、语音、剪贴板三个输入源统一为 Intent，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。纠错与改写只经 Edit Transaction 回退本输入法产生的文本段，不 diff 整篇文档。
*   **Provider 抽象**：业务层只认 `LanguageModelProvider` / `SpeechProvider`；Apple Foundation Models、Core ML、云端 LLM 都是 Swift 侧的实现，经 FFI 回调进 Rust；不锁定任何模型版本。
*   **零弹窗上下文回复**：利用 `UIPasteboard.general.hasStrings` 仅嗅探剪贴板状态，不读取内容，从而避免触发系统警告。UI 呈现微小的「帮我回复」提示，诱导用户主动点击（iOS 16+ 采用 `UIPasteControl` 按钮实现无弹窗安全读取）。
*   **快捷指令模式**：引入 CLI 哲学，使用 `/润色`、`/翻译` 等前缀直接唤起大模型进行文本重构，云端模型驱动的快捷指令是订阅制核心价值，端侧可用时走端侧；它是显式意图入口之一，不是按钮集合。
*   **数据隔离与零知识计费**：
    *   **客户端拦截**：遇密码框强制断网；本地正则脱敏 PII 敏感信息（在 `ai` 内、出 FFI 前完成）；本地 VAD（在 Swift 采音侧）切除静音避免无效云端请求。
    *   **临时鉴权**：通过极短生命周期的 Session Token 发起请求，不携带用户身份主键。
    *   **纯内存推理**：API 网关与推理容器关闭日志落地，数据随连接断开释放，仅向账本服务广播 Token 消耗量等元数据进行盲盒扣费。

## 五、 多端语音输入路由策略
识别是平台提供方，Rust 只管听写文本之后的意图与表达。
*   **macOS 端**：Lingxi Voice 完整体验——Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达）。无扩展沙盒限制，是完整 AI 语音的实验场。
*   **iOS 键盘扩展**：无麦克风权限。系统听写按钮 → 文本变化检测 → AI 精炼（Track C）。不重复系统听写。
*   **iOS 主 App**：同 macOS 完整体验。
*   **云端语音**：只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码。
*   作废（2026-09-23）：Rust 内集成端侧识别、iOS 键盘扩展内借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。

## 六、 开源 UI 复刻参考指南
不引入任何第三方依赖以保障底层资源，但可通过分析开源库提取原生视觉规范。
*   **数据字典提取**：参考 `KeyboardKit`，提取系统键盘在不同屏幕尺寸下的布局参数、边距、间距以及深浅模式的精准 Hex 色值常量。
*   **纯代码拓扑借鉴**：参考 `TastyImitationKeyboard`，借鉴其基于纯数学坐标推导的触控点补偿算法与气泡 `UIBezierPath` 连续圆角实现思路。
*   **开发验证**：利用截图叠加与半透明度对比（Pixel-Matching），以像素级精度手工调校界面，确保视觉感受与原生完美重合。
