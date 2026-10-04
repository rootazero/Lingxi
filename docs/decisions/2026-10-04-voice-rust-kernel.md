# 2026-10-04 语音 Rust 内核决定

- 状态：设计已在对话中逐节确认；书面 spec 待用户审阅
- 详细规格：`../superpowers/specs/2026-10-04-lingxi-ai-design.md`（2026-10-04 修订）

## 背景

语音输入的准确性与速度依赖平台侧采音和识别，而跨平台一致的会话语义、取消与过期隔离、降级和资源上限可以在 Rust 中用纯状态机证明。现有 `lingxi-ai` 已有语音 session、Scheduler 与 Provider 的初版实现，但存在会话与 request 记录无界增长、Track C 失败回退到脱敏文本、partial 拼接语义依赖宿主、错误以自由字符串承载等问题。

本轮在三个候选中选择 C：

- A：遵守既有顺序，先做 `lingxi-ffi` 与宿主，语音只预留契约；
- B：调整子项目顺序，同时实现 Rust 语音核心、FFI 与宿主；
- **C：只做公开 Rust 语音文本编排内核**，宿主与 FFI 另立子项目。

选 C 的理由：最符合微内核与平台无关原则；在 FFI 与宿主契约冻结前不同时改动两层；不改变项目既有子项目顺序。

## 决定

| # | 分岔 | 决定 | 理由 |
|---|---|---|---|
| V1 | 本轮范围 | 只做 Rust 语音文本编排内核；不做 PCM、VAD、ASR、Swift/macOS、FFI ABI、Engine 外部文本提交、学习接线 | 识别必然在平台侧；Rust 只负责可验证的状态与契约 |
| V2 | 音频 | Rust 不接收 PCM，只接收识别文本、生命周期事件和音频进度元数据 | 不持有音频即无音频队列与长生命周期缓存，资源上限只需约束文本与请求 |
| V3 | 模块位置 | 放在现有 `lingxi-ai` 的 `voice/` 模块，不新建 crate；容量常量集中在 `constants.rs` | 复用既有 Scheduler、Generation、隐私与 Provider 基础设施 |
| V4 | 依赖方向 | `lingxi-ai` 不依赖 `lingxi-engine`，Engine 也不依赖 `lingxi-ai`；组合在后续 `lingxi-ffi` 或宿主组合层 | 编排层不持有引擎生命周期，避免循环依赖，可独立测试 |
| V5 | 入口 | 单入口 `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame`；删除 `dispatch_session_at` | 宿主不再自行拼接会话与调度两步调用，状态推进只有一处 |
| V6 | Hypothesis | 完整当前假设：每条 partial 是从会话开始的全文，必须以当前 Committed 为前缀，否则 `Dropped(HypothesisDiverged)`，不回退已确认文本 | 符合主流流式 ASR 回调；宿主更薄；Rust 可校验；丢失的 partial 可由下一条恢复 |
| V7 | Committed | 稳定前缀单调增长；回退为 `Rejected(CommittedRegression)`，状态不变 | 已确认文本不能被后来的事件悄悄改写 |
| V8 | 并发会话 | 只允许一个活动会话；第二个 `Start` 为 `Rejected(SessionBusy)`，不自动取消旧会话 | 生命周期明确，避免新会话隐式抢占旧会话的请求和结果 |
| V9 | 结果分类 | `Applied` / `Dropped(reason)` / `Rejected(error)`；会话失败用 `VoiceFailure { stage, code, recoverable }` | 竞态、契约违规和真实失败分开，可逐一断言 |
| V10 | Final 来源 | `FinalText.origin ∈ Recognized / PreviewFallback / Refined / RefineFallback` | 组合层据来源决定是否视为确认文本与是否学习 |
| V11 | Finalizing 超时 | 有 preview 则 `PreviewFallback` 完成；无 preview 则 `Failed(Recognition, final_timeout)`；截止时间不顺延 | 不伪造成功，也不让会话无限等待 |
| V12 | Track C 回退 | 失败时回退 request 记录中保存的原始 final，不用脱敏后的 request 文本 | 脱敏文本可能含 `[REDACTED]`，不能作为最终输入 |
| V13 | 隐私切换 | `set_privacy_context` 返回 `VoiceFrame`；会话进行中进入安全输入时取消整个会话 | 安全输入场景不保留此前的语音上下文 |
| V14 | 容量 | 活动会话 1、文本 8192 字节、failure code 64 字节、Track B/C pending 各 1（最新替换）、墓碑 1、request 记录只留活动项、单帧 effects ≤ 4；超限为结构化 `Backpressure`，不截断、不静默丢弃生命周期事件 | 状态有界，长时间运行容器不增长 |
| V15 | 时间与运行时 | 时间只来自宿主注入的 `now_ms`；不读时钟、不起线程、不设 timer；不引入 `tokio`、`rayon` 或任何新增依赖 | 遵守 Rust 层既有硬约束 |
| V16 | Speech Provider | 删除 Rust 侧 `SpeechProvider` trait 与 `ProviderKind::Speech`，识别结果经 `VoiceInput` 进入 | Rust 侧没有需要实现的语音 Provider 接缝，保留即为死抽象 |
| V17 | 统计 | 固定大小、不含用户文本的 `VoiceStats` 与终态 `SessionSummary`，时间由 `now_ms` 计算 | 首次 preview 延迟、Finish→Final 延迟、降级与背压次数可回放 |

## 留给后续

- Engine 外部已确认文本提交接口（不得把语音文本伪装成 `KeyEvent`）；
- 语音 final 的学习语义；
- `VoiceInput` / `VoiceFrame` 的 C ABI 布局（`lingxi-ffi` spec）；
- 宿主侧采音、VAD、识别与文本注入；
- `lingxi-core/CLAUDE.md` 中 `lingxi-ai`「依赖 engine」的描述与 V4 不一致，Rust 侧 `SpeechProvider` 的上层表述与 V16 不一致，在 spec 批准后单独修订。
