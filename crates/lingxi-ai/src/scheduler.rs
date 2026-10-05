//! 宿主时间与 generation 驱动的 AI 调度纯状态机。

use std::collections::HashMap;

use crate::constants::{
    DEFAULT_COMMITTED_MERGE_MS, DEFAULT_TRACK_B_DEBOUNCE_MS, DEFAULT_TRACK_C_DEBOUNCE_MS,
    DEFAULT_VOICE_DEBOUNCE_MS,
};
use crate::privacy::{PrivacyPolicy, RouteDecision};
use crate::route::{Route, route};
use crate::{
    AiError, Continuation, Generation, Intent, IntentKind, PrivacyContext, ProviderRequest,
    ProviderResult, ProviderStatus, RequestId, RequestPrivacy, Source, Track,
};

/// Scheduler 的固定初始预算。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SchedulerConfig {
    voice_debounce_ms: u64,
    committed_merge_ms: u64,
    track_b_debounce_ms: u64,
    track_c_debounce_ms: u64,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            voice_debounce_ms: DEFAULT_VOICE_DEBOUNCE_MS,
            committed_merge_ms: DEFAULT_COMMITTED_MERGE_MS,
            track_b_debounce_ms: DEFAULT_TRACK_B_DEBOUNCE_MS,
            track_c_debounce_ms: DEFAULT_TRACK_C_DEBOUNCE_MS,
        }
    }
}

impl SchedulerConfig {
    #[must_use]
    pub const fn voice_debounce_ms(self) -> u64 {
        self.voice_debounce_ms
    }

    #[must_use]
    pub const fn committed_merge_ms(self) -> u64 {
        self.committed_merge_ms
    }

    #[must_use]
    pub const fn track_b_debounce_ms(self) -> u64 {
        self.track_b_debounce_ms
    }

    #[must_use]
    pub const fn track_c_debounce_ms(self) -> u64 {
        self.track_c_debounce_ms
    }
}

/// 宿主执行或展示的调度效果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SchedulerEffect {
    WakeAt {
        generation: Generation,
        deadline_ms: u64,
    },
    ProviderRequest(ProviderRequest),
    FinalReady {
        generation: Generation,
        text: String,
    },
    Continuation(Continuation),
    Cancel {
        request_id: RequestId,
        generation: Generation,
    },
    Noop {
        generation: Generation,
    },
}

/// 单线程、无时钟和无异步运行时的调度状态机。
#[derive(Debug)]
pub(crate) struct Scheduler {
    config: SchedulerConfig,
    generation: Generation,
    next_request_id: RequestId,
    track_b: Option<ScheduledRequest>,
    track_c: Option<ScheduledRequest>,
}

impl Scheduler {
    #[must_use]
    pub(crate) fn new(config: SchedulerConfig) -> Self {
        Self {
            config,
            generation: Generation::new(0),
            next_request_id: RequestId::new(1),
            track_b: None,
            track_c: None,
        }
    }

    /// 使用输入到达时的宿主时间和上游 generation 路由 Intent。
    pub(crate) fn dispatch_at(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
        privacy: RequestPrivacy,
    ) -> Vec<SchedulerEffect> {
        if generation <= self.generation {
            return vec![self.noop()];
        }
        let route = route(&intent, self.config);
        if matches!(route, Route::TrackB { .. }) && self.track_c.is_some() {
            return vec![self.noop()];
        }
        self.generation = generation;

        match route {
            Route::TrackA => self.invalidate_all(),
            Route::TrackB { debounce_ms } => {
                self.schedule_track_b(intent, generation, now_ms, debounce_ms, privacy)
            }
            Route::TrackC { debounce_ms } => {
                self.schedule_track_c(intent, generation, now_ms, debounce_ms, privacy)
            }
        }
    }

    /// 接收宿主 timer；早到、已失效和重复 timer 均无副作用。
    pub(crate) fn timer_fired(
        &mut self,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        if generation != self.generation {
            return vec![self.noop()];
        }

        if let Some(scheduled) = self.track_c.as_mut()
            && scheduled.generation == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        if let Some(scheduled) = self.track_b.as_mut()
            && scheduled.generation == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        vec![self.noop()]
    }

    #[must_use]
    pub(crate) const fn current_generation(&self) -> Generation {
        self.generation
    }

    fn schedule_track_b(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
        debounce_ms: u64,
        privacy: RequestPrivacy,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_track_b();
        if self.track_c.is_some() {
            effects.push(self.noop());
            return effects;
        }

        let scheduled =
            self.scheduled_request(intent, generation, Track::B, now_ms, debounce_ms, privacy);
        effects.push(scheduled.wake_effect());
        self.track_b = Some(scheduled);
        effects
    }

    fn schedule_track_c(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
        debounce_ms: u64,
        privacy: RequestPrivacy,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_track_c();
        let scheduled =
            self.scheduled_request(intent, generation, Track::C, now_ms, debounce_ms, privacy);
        effects.push(scheduled.wake_effect());
        self.track_c = Some(scheduled);
        effects
    }

    fn scheduled_request(
        &mut self,
        intent: Intent,
        generation: Generation,
        track: Track,
        now_ms: u64,
        debounce_ms: u64,
        privacy: RequestPrivacy,
    ) -> ScheduledRequest {
        ScheduledRequest {
            request_id: self.take_request_id(),
            generation,
            track,
            intent,
            privacy,
            deadline_ms: now_ms.saturating_add(debounce_ms),
            issued: false,
        }
    }

    fn invalidate_all(&mut self) -> Vec<SchedulerEffect> {
        let effects = self.cancel_all();
        if effects.is_empty() {
            vec![self.noop()]
        } else {
            effects
        }
    }

    fn cancel_all(&mut self) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_track_b();
        if let Some(scheduled) = self.track_c.take()
            && let Some(cancel) = scheduled.cancel_effect()
        {
            effects.push(cancel);
        }
        effects
    }

    fn cancel_track_b(&mut self) -> Vec<SchedulerEffect> {
        self.track_b
            .take()
            .and_then(ScheduledRequest::cancel_effect)
            .into_iter()
            .collect()
    }

    fn cancel_track_c(&mut self) -> Vec<SchedulerEffect> {
        self.track_c
            .take()
            .and_then(ScheduledRequest::cancel_effect)
            .into_iter()
            .collect()
    }

    fn take_request_id(&mut self) -> RequestId {
        let request_id = self.next_request_id;
        self.next_request_id = RequestId::new(request_id.get().saturating_add(1));
        request_id
    }

    const fn noop(&self) -> SchedulerEffect {
        SchedulerEffect::Noop {
            generation: self.generation,
        }
    }
}

/// Scheduler 与 Provider request registry 的宿主侧组合门面。
///
/// 托管 PrivacyContext；任何进入 `dispatch_at` 的 Intent 必须先经过
/// `PrivacyPolicy::route` 才进入 Scheduler。这是 PrivacyPolicy 的执行点——
/// 外部代码不能绕过它直接构造 ProviderRequest。
#[derive(Debug)]
pub struct AiRuntime {
    scheduler: Scheduler,
    requests: HashMap<RequestId, RequestRecord>,
    continuation: Option<Continuation>,
    privacy_context: PrivacyContext,
}

impl Default for AiRuntime {
    fn default() -> Self {
        Self::new(SchedulerConfig::default())
    }
}

impl AiRuntime {
    #[must_use]
    pub fn new(config: SchedulerConfig) -> Self {
        Self {
            scheduler: Scheduler::new(config),
            requests: HashMap::new(),
            continuation: None,
            privacy_context: PrivacyContext::local_only(),
        }
    }

    /// 设置 PrivacyContext；返回 self 以便链式构造。
    /// 后续 `dispatch_at` 调用使用新上下文。
    #[must_use]
    pub fn with_privacy_context(mut self, context: PrivacyContext) -> Self {
        self.privacy_context = context;
        self
    }

    /// 运行时更新 PrivacyContext；适用于焦点切换、断网等场景。
    pub fn set_privacy_context(&mut self, context: PrivacyContext) {
        self.privacy_context = context;
    }

    /// 当前 PrivacyContext；主要用于调试与检测。
    #[must_use]
    pub const fn privacy_context(&self) -> PrivacyContext {
        self.privacy_context
    }

    /// 派发 Intent；先经 `PrivacyPolicy` 路由，Rejected 直接无副作用丢弃。
    pub fn dispatch_at(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        // PrivacyPolicy 是 AI 调度必经的门：任何 Intent 都先经路由，
        // 不允许外部代码绕过。
        let (intent, privacy) = match self.route_privacy(intent) {
            Some(routed) => routed,
            None => {
                // 被隐私策略拒绝：发出 Noop，不推进 scheduler generation。
                // 下一个合法 Intent 会自然推进 generation。
                return vec![SchedulerEffect::Noop {
                    generation: self.scheduler.current_generation(),
                }];
            }
        };
        let previous_generation = self.scheduler.current_generation();
        let effects = self
            .scheduler
            .dispatch_at(intent, generation, now_ms, privacy);
        self.finish_scheduler_step(effects, previous_generation)
    }

    pub fn timer_fired(&mut self, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect> {
        let effects = self.scheduler.timer_fired(generation, now_ms);
        self.record_effects(&effects);
        effects
    }

    /// 验证并应用一个 Provider 结果。
    ///
    /// 未知 request 返回 not-found；取消、完成、旧 generation 或错误 identity
    /// 均不能更新可见状态。Track C 失败退化为原始输入文本。
    pub fn deliver(&mut self, result: ProviderResult) -> Result<Vec<SchedulerEffect>, AiError> {
        let request_id = result.request_id();
        let Some(record) = self.requests.get(&request_id) else {
            return Err(AiError::ProviderRequestNotFound {
                request_id: request_id.get(),
            });
        };
        if record.status != RequestStatus::Active
            || result.generation() != record.request.generation()
            || result.track() != record.request.track()
            || record.request.generation() != self.scheduler.current_generation()
        {
            return Err(AiError::ProviderResultStale {
                request_id: request_id.get(),
            });
        }
        let request = record.request.clone();
        if let Some(record) = self.requests.get_mut(&request_id) {
            record.status = RequestStatus::Completed;
        }
        self.apply_provider_output(request, result.into_status())
    }

    #[must_use]
    pub fn continuation(&self) -> Option<&Continuation> {
        self.continuation.as_ref()
    }

    #[must_use]
    pub const fn current_generation(&self) -> Generation {
        self.scheduler.current_generation()
    }

    /// 应用 PrivacyPolicy；不修改 scheduler 状态。
    ///
    /// - `Rejected`：返回 `None`；调用方应发出 Noop，不推进 scheduler generation。
    /// - `CloudProcessing { sanitized_text }`：返回脱敏后的 Intent。
    /// - `LocalEntry | LocalProcessing`：原样返回 Intent。
    fn route_privacy(&self, intent: Intent) -> Option<(Intent, RequestPrivacy)> {
        match PrivacyPolicy::route(&self.privacy_context, &intent) {
            RouteDecision::Rejected { .. } => None,
            RouteDecision::CloudProcessing { sanitized_text } => Some((
                rewrite_intent_text(intent, sanitized_text),
                RequestPrivacy::CloudAllowed,
            )),
            RouteDecision::LocalEntry { .. } | RouteDecision::LocalProcessing { .. } => {
                Some((intent, RequestPrivacy::LocalOnly))
            }
        }
    }

    fn finish_scheduler_step(
        &mut self,
        mut effects: Vec<SchedulerEffect>,
        previous_generation: Generation,
    ) -> Vec<SchedulerEffect> {
        self.record_effects(&effects);
        if self.scheduler.current_generation() != previous_generation {
            self.hide_continuation(&mut effects);
        }
        effects
    }

    fn record_effects(&mut self, effects: &[SchedulerEffect]) {
        for effect in effects {
            match effect {
                SchedulerEffect::ProviderRequest(request) => {
                    self.requests.insert(
                        request.request_id(),
                        RequestRecord {
                            request: request.clone(),
                            status: RequestStatus::Active,
                        },
                    );
                }
                SchedulerEffect::Cancel { request_id, .. } => {
                    if let Some(record) = self.requests.get_mut(request_id) {
                        record.status = RequestStatus::Cancelled;
                    }
                }
                _ => {}
            }
        }
    }

    fn hide_continuation(&mut self, effects: &mut Vec<SchedulerEffect>) {
        if let Some(continuation) = self.continuation.as_mut()
            && continuation.hide()
        {
            effects.push(SchedulerEffect::Continuation(continuation.clone()));
        }
    }

    fn apply_provider_output(
        &mut self,
        request: ProviderRequest,
        status: ProviderStatus,
    ) -> Result<Vec<SchedulerEffect>, AiError> {
        match (request.track(), status) {
            (Track::B, ProviderStatus::Succeeded(text)) => {
                let continuation = Continuation::new(request.generation(), text, request.source());
                self.continuation = Some(continuation.clone());
                Ok(vec![SchedulerEffect::Continuation(continuation)])
            }
            (Track::C, ProviderStatus::Succeeded(text)) => Ok(vec![SchedulerEffect::FinalReady {
                generation: request.generation(),
                text,
            }]),
            (Track::C, ProviderStatus::Failed(_) | ProviderStatus::TimedOut) => {
                Ok(vec![SchedulerEffect::FinalReady {
                    generation: request.generation(),
                    text: request.input().to_owned(),
                }])
            }
            (Track::B, ProviderStatus::Failed(_) | ProviderStatus::TimedOut) => Ok(Vec::new()),
        }
    }
}

#[derive(Debug, Clone)]
struct RequestRecord {
    request: ProviderRequest,
    status: RequestStatus,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RequestStatus {
    Active,
    Cancelled,
    Completed,
}

#[derive(Debug)]
struct ScheduledRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
    intent: Intent,
    privacy: RequestPrivacy,
    deadline_ms: u64,
    issued: bool,
}

impl ScheduledRequest {
    fn wake_effect(&self) -> SchedulerEffect {
        SchedulerEffect::WakeAt {
            generation: self.generation,
            deadline_ms: self.deadline_ms,
        }
    }

    fn cancel_effect(self) -> Option<SchedulerEffect> {
        self.issued.then_some(SchedulerEffect::Cancel {
            request_id: self.request_id,
            generation: self.generation,
        })
    }

    fn fire(&mut self, now_ms: u64, current_generation: Generation) -> Vec<SchedulerEffect> {
        if self.issued || now_ms < self.deadline_ms {
            return vec![SchedulerEffect::Noop {
                generation: current_generation,
            }];
        }

        self.issued = true;
        let (source, input) = intent_parts(&self.intent);
        let request = ProviderRequest::new(
            self.request_id,
            self.generation,
            self.track,
            source,
            intent_kind(&self.intent),
            input.to_owned(),
            self.privacy,
        );
        vec![SchedulerEffect::ProviderRequest(request)]
    }
}

fn intent_parts(intent: &Intent) -> (Source, &str) {
    match intent {
        Intent::TextEntry { source, text } | Intent::Rewrite { source, text } => (*source, text),
        Intent::Action { source, command } => (*source, command),
    }
}

const fn intent_kind(intent: &Intent) -> IntentKind {
    match intent {
        Intent::TextEntry { .. } => IntentKind::TextEntry,
        Intent::Rewrite { .. } => IntentKind::Rewrite,
        Intent::Action { .. } => IntentKind::Action,
    }
}

/// 用脱敏后的文本替换 Intent 的输入；只命中携带用户内容的 Rewrite / Action。
/// TextEntry 不携带可脱敏的隐私相关字段（spec §7 路由为 LocalEntry）。
fn rewrite_intent_text(intent: Intent, sanitized: String) -> Intent {
    match intent {
        Intent::Rewrite { source, .. } => Intent::Rewrite {
            source,
            text: sanitized,
        },
        Intent::Action { source, .. } => Intent::Action {
            source,
            command: sanitized,
        },
        // PrivacyPolicy 已保证此分支不会出现；保留兜底。
        other => other,
    }
}
