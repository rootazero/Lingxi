//! lingxi-ai — AI 编排运行时的公共领域类型层。
//!
//! # 定位
//!
//! 本 crate 是宿主侧 AI 编排运行时的**纯 Rust 领域类型层**：
//!
//! - 不解析文本，不直接调用模型，不接触音频、平台 API、网络或系统时钟。
//! - 所有动作由宿主驱动；本 crate 只暴露按值消费的纯状态机与 trait 边界。
//!
//! 引擎、词库、候选生成属于 `lingxi-engine`；本 crate 只在 Track A（键盘
//! 实时上屏）之外的 Track B / Track C 路径上出现。
//!
//! # 公共领域抽象
//!
//! - `Intent`：统一三种输入源的入口。`Source` ∈ {`Keyboard`, `Voice`,
//!   `Clipboard`}；`Intent` ∈ {`TextEntry`, `Rewrite`, `Action`}。语音
//!   `Source::Voice` 携带的是平台识别后的字符串，不是音频。
//! - `Generation`：每次输入状态变化（按键、语音新阶段、剪贴板更新）单调
//!   推进；Provider 结果带 generation，不等于当前 generation 一律视为 stale，
//!   **丢弃且永不渲染**。
//! - `PrivacyContext` + `PrivacyPolicy`：根据密码框 / 断网 / Full Access
//!   决定隐私路径；`CloudProcessing` 在送入 Scheduler 之前必须经过
//!   `sanitize_for_cloud` 替换输入文本。
//! - `AiRuntime`：封装 crate 内 Scheduler 的单线程、无时钟纯状态机。输出
//!   `SchedulerEffect`，由宿主解释：`WakeAt` → 启动 timer，
//!   `ProviderRequest` → 调用 Provider，`FinalReady` /
//!   `Continuation` → 展示或上屏，`Cancel` → 取消进行中的 Provider 请求，
//!   `Noop` → 不动。
//! - `EditTransaction` / `PendingTransaction`：改写 / 纠错的原子事务，校验
//!   generation / session / anchor / head；任一不匹配都跳到对应终态
//!   （`Stale` / `Rejected`），原 `PendingTransaction` 被消费且永不复活。
//!
//! # 核心不变量
//!
//! - **纯状态机**：所有类型都是值类型或 `&mut self` 状态机；不创建线程，
//!   不 `tokio::spawn`，不持锁，不持有音频缓冲，不读系统时钟。
//! - **时间由宿主注入**：`now_ms` 是 `u64` 单调时间戳（毫秒），由宿主从
//!   `mach_absolute_time` / `clock_gettime` 等单调时钟拿到的值传入；
//!   本 crate 不调任何时钟 API，不起 timer，不设定时器。Scheduler 的
//!   `WakeAt { deadline_ms }` 是给宿主看的"何时唤醒"建议，由宿主拥有
//!   timer 资源并通过 `timer_fired` 回调推进。
//! - **Generation 单调推进**：调度层的 generation 与宿主侧"输入状态是否
//!   变化"绑定；任何意图推进 generation 的入口（dispatch / session
//!   finalised / cancellation）都必须单调。
//! - **Intent 三源**：键盘文本、语音文本（已识别）、剪贴板内容统一走同一
//!   `Intent` 通道；不同 source 走不同 Track（`Keyboard TextEntry` 走
//!   Track A，本 crate 不处理）。
//! - **不调模型实现**：`LanguageModelProvider` 是
//!   `pub` trait；本 crate 只提供 `MockProvider` 这一**仅测试**的确定性
//!   实现。宿主（Core ML、Foundation Models、云端 API 等）必须自行实现
//!   trait 后注入 runtime；本 crate 不写死任何模型版本。
//! - **Track A 不在本 crate**：键盘 `TextEntry` 的即时上屏由宿主 L1 引擎
//!   负责；Scheduler 在该路径上产生 `Noop`，不调任何 Provider。
//! - **隐私门禁必经**：`AiRuntime::dispatch_at` 强制先经 `PrivacyPolicy::route`；
//!   `Rejected` 不推进 scheduler generation；`CloudProcessing` 在送入
//!   Scheduler 前用 `sanitize_for_cloud` 替换 Intent 的输入文本。本 crate
//!   不保存完整云端响应或完整宿主文档。
//! - **不引入 Apple / PCM / 网络 / 线程 / 时钟依赖**：`unsafe_code` 全
//!   crate 禁止；`Lingxi_Architecture_Notes.md §六` 列出的 Rust 白名单
//!   在本 crate 同样生效（`tokio` / `reqwest` / `cpal` 等一律不进）。
//!
//! # 模块可见性
//!
//! 所有实现模块（`continuation` / `error` / `privacy` / `provider` /
//! `route` / `scheduler` / `session` / `transaction` / `types`）是**私有**
//! 的。宿主只通过下方 `pub use` 列出的根路径拿到类型，不要试图从子模块
//! 导入——子模块属于实现细节，未来重构不受语义化版本约束。
//!
//! # 测试 seam
//!
//! `MockProvider` 仅用于纯 Rust 集成测试和宿主接缝验证；它**不**是可注册
//! 的生产 Provider。生产 Provider 必须由宿主按 trait 自行实现。
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

mod constants;
mod continuation;
mod error;
mod privacy;
mod provider;
mod registry;
mod route;
mod runtime;
mod scheduler;
mod transaction;
mod types;
mod voice;

pub use constants::{
    MAX_FAILURE_CODE_BYTES, MAX_VOICE_EFFECTS, MAX_VOICE_TEXT_BYTES, VOICE_FINAL_TIMEOUT_MS,
};
pub use continuation::Continuation;
pub use error::AiError;
pub use privacy::{PrivacyPolicy, RejectReason, RouteDecision, sanitize_for_cloud};
pub use provider::{LanguageModelProvider, MockProvider, ProviderCapabilities};

pub use runtime::AiRuntime;
pub use runtime::deliver::Delivery;
pub use scheduler::{SchedulerConfig, SchedulerEffect};
pub use transaction::{
    AppliedEdit, Cursor, EditTransaction, PendingTransaction, TargetSnapshot, TransactionId,
};
pub use types::{
    Generation, Intent, IntentKind, PrivacyContext, ProviderRequest, ProviderResult,
    ProviderStatus, ProviderUsage, RequestId, RequestPrivacy, Sequence, SessionId, Source, Track,
};

// voice module — public types
pub use voice::normalize_final;
pub use voice::{
    DropReason, FailureCode, FinalOrigin, FinalText, SessionSummary, VoiceEffect, VoiceFailure,
    VoiceFrame, VoiceInput, VoiceOutcome, VoicePayload, VoiceRejection, VoiceResource, VoiceStage,
    VoiceState, VoiceStats,
};
