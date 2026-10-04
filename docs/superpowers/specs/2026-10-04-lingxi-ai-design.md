# Lingxi AI 设计规格：语音文本编排与表达

- 状态：设计稿，待用户审阅
- 日期：2026-10-04
- 范围：`lingxi-core` 公开 Rust 纯状态机

## 1. 目标与边界

`lingxi-ai` 接收键盘、语音文本和剪贴板 Intent，负责 Generation、Scheduler、隐私策略、Provider request/result、Continuation 和 Edit Transaction。它不采集音频、不实现 VAD/ASR、不联网、不持有 Apple 类型、不启动线程或 timer；所有时间由宿主通过 `now_ms` 注入。

`lingxi-engine` 仍是 L1 确定性引擎，不认识语音、Provider 或 AI，不在按键同步路径调用本 crate。AI 失败、断网或关闭时，L1 仍须完整工作。

## 2. Intent 与语音事件

统一输入源：`Keyboard`、`Voice`、`Clipboard`。语音会话由 `session_id` 标识，事件阶段为 `Started`、`Partial`、`Committed`、`Final`、`Cancelled`、`Failed`。

事件至少包含：`session_id`、`sequence`、文本（若有）、宿主注入 `now_ms`；失败事件携带结构化 stage/code/recoverable。Rust 持有必要文本副本，不持有音频。

语义约束：

- `Partial` 可替换、可显示，不得学习、永久提交或创建不可逆事务；
- `Committed` 是 ASR 稳定前缀，可进入轻量处理，但仍不自动等于宿主最终上屏；
- `Final` 结束会话，允许统一 finalizer、事务、学习和最终提交；
- `Cancelled` 先使当前 generation 失效；
- `Failed` 按错误策略降级或结束会话；
- 同一 session 的旧 sequence、未知 session 和错误阶段事件不得污染当前状态。

## 3. Generation

Generation 由 `lingxi-ai` 单调递增。输入状态变化、取消、显式新 Intent 和会影响可见结果的调度变更都可推进 generation；具体推进点必须在实现 API 中固定并测试。

所有异步 request/result、Continuation、Edit Transaction 和返回的 AI frame 带 generation。结果只有在 request 存在、generation 匹配、事务未取消、光标/目标仍匹配时才可产生副作用；否则返回 stale 并保持状态不变。

不变量：旧结果不能更新 UI、宿主文档、学习数据或创建新 request；取消后的结果不能产生永久副作用。

## 4. Scheduler

Scheduler 是唯一 AI 调度点，职责为合并 partial、debounce、取消/失效、优先级、Track 路由、隐私判断和生成 Provider request。它是事件驱动的纯状态机：不等待、不读系统时钟、不创建 timer。

需要延迟时输出 `WakeAt { generation, deadline_ms }`；Swift 持有 timer，之后发送 `TimerFired { generation, now_ms }`。Scheduler 重新验证 generation 和 deadline，早到或重复 timer 不产生 request。

初始预算：语音轻量处理 50–100ms，committed 合并 100–150ms，普通 Track B 50–150ms，显式 Track C 200–500ms 的防抖/排队预算。真实设备测量后可调整，但不得破坏 Track A 隔离。

同一 generation 最多保留一个可替换的 Track B pending request；Track C 具有明确并发上限。Provider 无法物理取消时使用逻辑失效。

## 5. Track 路由

### Track A

`KeyEvent → lingxi-engine → Frame`。不进入 Scheduler，不调用 Provider，不等待 AI。语音处理不得锁住或延迟 Track A。

### Track B

本地、异步、可替换：partial/committed 的轻量规范化、上下文整理、候选重排和 Continuation。结果可更新 UI，但不能覆盖已提交文本、混入普通候选、触发 Track C 或影响下一键同步返回。

### Track C

仅由用户显式意图触发：改写、纠错、翻译、回复、语音精炼和 Agent 操作。普通键盘输入和语音 partial 不能隐式触发 Track C。第一版语音精炼失败时优先保留原始 final 文本。

Continuation 是独立对象，不能进入普通候选列表；空格永不接受 Continuation。

## 6. Provider 抽象

业务层只依赖抽象请求和结果：

```text
ProviderRequest {
    request_id,
    generation,
    track,
    intent,
    text,
    context,
    privacy,
}

ProviderResult {
    request_id,
    generation,
    status,
    output,
    usage,
}
```

`SpeechProvider` 语义只描述识别文本如何进入系统，不接收 PCM；实际 ASR、VAD、Apple 系统识别、Core ML 和云端实现属于 Swift。`LanguageModelProvider` 只定义文本处理能力，不写死模型版本。第一版 mock Provider 用于纯 Rust 测试。

Provider trait 的线程约束、是否 `Send`、payload 编码和错误枚举须在实现前的 API 评审中固定；默认设计为单线程宿主驱动对象，不引入 tokio。

## 7. 隐私与降级

安全输入/密码框禁止云端请求；断网或 Full Access 不可用时保留 L1，并只使用明确可用的本地能力；显式云端操作必须先经过本地脱敏，网络传输由 Swift 完成。Rust 不保存完整云端响应或完整宿主文档。

Provider、Refinement、网络或 AI 失败时：原始 final 优先于精炼结果，L1 优先于所有增强能力。错误不得让 Engine 或宿主基本输入失效。

## 8. Edit Transaction

第一版只允许修改本输入法最近产生、且事务记录明确边界的文本段。事务验证：generation、目标 session、光标和目标范围均匹配；否则原子丢弃。禁止读取整篇宿主文档做 diff，禁止部分 Provider 输出直接写入永久文档，禁止旧事务覆盖新输入。

事务状态至少包括 `Pending`、`Applied`、`Cancelled`、`Rejected`、`Stale`；每个事务最多一次最终应用。

## 9. 错误处理

错误阶段至少区分 `Capture`、`VAD`、`ModelPreparation`、`Recognition`、`Backpressure`、`Provider`、`Refinement`、`Transaction` 和 `Host`。Rust 负责可验证的状态与降级；平台错误细节由 Swift 展示。

单个 Provider 失败可按宿主策略重试，但 Rust 不创建重试线程；连续失败、超载或静默由宿主报告结构化事件，Scheduler 结束/降级当前 request。任何“无输出”状态不能静默等同成功。

## 10. 测试与不变量

纯 Rust 测试必须覆盖：partial debounce 和合并；committed 稳定前缀；final 一次性结束；乱序/重复 sequence；取消隔离；generation 过期丢弃；Timer 早到/晚到/重复；Track A 不产生 request；Track C 只由显式 Intent 触发；Continuation 独立；隐私路由；Provider 超载；原始 final 降级；Edit Transaction 边界。

Property tests 随机生成 partial/final/cancel/timer/deliver 序列，验证：stale 无副作用、cancel 后无永久提交、Track A 不调用 AI、final 最多一次最终提交、状态机不 panic。

## 11. 实施顺序

先以不联网 mock Provider 实现状态机和测试，再通过已审定的 `lingxi-ffi` 接入 Swift；不得先在 Engine 里加入语音旁路。真实 macOS SpeechProvider、模型选型和 UI 属于私有宿主 spec。
