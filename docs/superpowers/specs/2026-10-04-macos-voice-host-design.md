# Lingxi macOS Voice Host 设计规格：语音输入二期宿主

> 2026-10-06 修订（单仓库迁移）：当前路径与 crate 名统一为 `core/` workspace 和短名；平台命令从单仓库根执行，Rust 命令先 `cd core`。算法 / API、原始提交与测量身份不变，历史文档文件名保留。

- 状态：设计稿，待用户审阅
- 日期：2026-10-04
- 范围：单仓库的 macOS Swift 宿主，未来落在 `apple/`；不进入 Rust workspace `core/`，本次迁移不创建空目录。

## 1. 目标与边界

macOS 是 Lingxi Voice 的第一个完整实验场。宿主负责 IMK 生命周期、麦克风权限、音频采集、VAD、ASR Provider、模型预热、timer、网络传输、Swift UI 和目标应用上屏；Rust 通过唯一 `ffi` 边界负责识别后文本的 Intent、Scheduler、Generation、隐私策略、精炼和 Edit Transaction。

宿主不把音频或 Apple 类型传给 Rust，不直接调用 `engine`，不绕过 FFI 写文档。iOS 键盘扩展不是本规格的目标，不复用 macOS 事件层。

## 2. 宿主数据流

```text
IMK / 用户触发
  → session/take 创建
  → 音频采集
  → 本地 VAD / 分段
  → SpeechProvider partial/committed/final
  → FFI process(VoiceEvent)
  → 消费 Frame 与 Provider request
  → Swift 执行模型/网络 Provider
  → FFI deliver(request_id, generation, result)
  → 宿主按 Frame 做预览、原子提交或 fallback
```

Swift 维护实际 timer；所有事件带宿主单调时间 `now_ms`。Swift 可使用 Apple 系统识别、Core ML/Whisper 或云端 Provider，但业务层只通过宿主内部 `SpeechProvider` 抽象连接，不把具体模型名称写入 Rust。

## 3. Session/Take 生命周期

每次录音创建唯一 `session_id` 和本地 `take`。取消顺序固定为：

1. 调用 FFI 让 Rust 取消当前 session 并推进 generation；
2. 先从宿主当前 take 槽位移除旧 take；
3. 停止接收新的音频回调；
4. abort Provider；
5. 丢弃 PCM chunk、partial 和待发送请求；
6. 等待 capture stop/provider cleanup；
7. 清除临时预览；
8. 释放 take 后才允许启动新 session。

任何异步回调都必须校验 `session_id + take identity + generation`；旧回调不得写入新会话。物理取消失败时，Rust 的逻辑 stale 校验仍是最终防线。

状态至少包括 `idle`、`preparing`、`recording`、`recognizing`、`finalizing`、`completed`、`cancelled`、`failed`，并记录阶段化错误。

## 4. 音频、VAD 与 Provider

Swift 侧采用增量 PCM 缓冲，按样本而非 timer 漂移形成推理 chunk；chunk 大小和模型要求由 Provider 配置。必须有最大音频缓存和队列预算，超载时报告 `Backpressure` 并结束或降级当前会话，不允许无限增长。

VAD 不得只暴露 bool。内部结果区分 `speech`、`nonSpeech`、`unknown(reason)`，unknown 原因至少包括 invalid input、warmup、model failure、over budget、cancelled、disabled。连续 VAD 失败不得被伪装成静音。

Provider API 明确区分：

- `partial`：可替换预览；
- `committed`：稳定前缀；
- `final`：flush/reset 后的最终文本。

ASR 结束后，batch 和 streaming final 必须走同一 finalizer（trim、中文规范化、标点/格式策略）。原始识别文本与规范化文本均应可在诊断/测试上下文区分，不能让 partial 直接覆盖 final。

可借鉴 LocalAgreement 或等价稳定化策略，但阈值必须通过固定音频重放测量，不直接复制参考项目默认值。

## 5. 预热、速度与资源

用户开始录音前允许 `prepare()` 预热模型；模型准备和 UI/权限检查可并行，但取消必须可中断。每次会话记录：prepare requested/ready、capture started、first audio、first partial、first committed、final received、refinement requested/received、frame returned、host commit。

初始目标：首 partial ≤ 300ms；正常 partial 间隔 50–200ms；final 到原始文本可提交 ≤ 200ms。Track A 单键 p99 ≤ 5ms 必须独立测量。所有阈值需在目标 Mac 设备用固定 replay 和真实端到端测试回填，不以单次演示替代。

资源测试记录音频/Provider 队列峰值、模型加载后内存、CPU、长会话增长、取消清理时间和静默后端。推荐先采用有界 buffer、有限并发和 silent watchdog，再基于实测调整。

## 6. 隐私、权限与降级

密码框和安全输入场景强制阻断云端语音/精炼；本地 VAD 在上云前切除静音；网络 Provider 只接收经过 Rust/宿主约定脱敏的数据。Rust 不联网，Swift 负责传输和极短生命周期 session token。

麦克风权限拒绝、Full Access 限制、断网、模型缺失或 Provider 失败时，宿主必须展示阶段化状态并保留可用的 L1 输入。精炼失败优先提交原始 final；不能让 AI 失败阻断基本输入。

## 7. 上屏与流式兼容

宿主根据目标应用能力选择：支持时显示可撤换临时预览或流式插入；不支持时使用 final 一次性提交 fallback。partial 不应被误认为已写入永久文档。最终写入必须依赖当前 generation、session、目标应用和 Edit Transaction 边界。

目标应用切换、输入焦点变化或宿主销毁都视为旧 session 失效事件；必须先失效再清理。

## 8. 测试与验收

Swift 单元/集成测试覆盖：权限、prepare 取消、capture start/stop、route 变化、partial/final、VAD unknown、队列超载、Provider 静默、网络失败、快速取消重录、迟到回调、目标应用切换、流式插入与一次性 fallback、Frame 复制和 Rust 下一次调用。

端到端固定场景覆盖：短句、长句、中英文混合、噪声、句间停顿、连续口述、取消、重录、断网、密码框、Full Access、精炼失败和宿主上屏失败。

验收硬条件：旧 generation 污染为 0；取消后永久提交为 0；音频和请求队列有界；L1 回归通过；没有重复 finalizer、旧 session 旁路或未解释死代码；所有新增指标可由 replay 或真实 Mac 测量复现。

## 9. 明确不做

本规格不实现 iOS 键盘扩展录音；不在 Rust 引入 whisper.cpp、Core ML、SFSpeechRecognizer、tokio 或网络；不从宿主读取整篇文档做 diff；不引入第三方 UI 依赖；不把参考项目代码复制进 Lingxi。

## 10. 实施前置

必须先完成并审定公开 `ffi` 与 `ai` spec，随后由 `writing-plans` 生成实现计划。Swift 宿主实现应在独立 worktree 中，并以已冻结的 ABI 和 mock Provider 测试作为入口。
