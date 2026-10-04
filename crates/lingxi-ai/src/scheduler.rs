//! 宿主时间与 generation 驱动的 AI 调度纯状态机。

use std::collections::HashMap;

use crate::privacy::{PrivacyPolicy, RouteDecision};
use crate::route::{Route, route};
use crate::{
    AiError, Continuation, Generation, Intent, PrivacyContext, ProviderKind, ProviderRequest,
    ProviderResult, RequestId, SessionOutput, Source, Track, VoicePhase,
};

const DEFAULT_VOICE_DEBOUNCE_MS: u64 = 75;
const DEFAULT_COMMITTED_MERGE_MS: u64 = 125;
const DEFAULT_TRACK_B_DEBOUNCE_MS: u64 = 100;
const DEFAULT_TRACK_C_DEBOUNCE_MS: u64 = 300;
const DEFAULT_TRACK_C_MAX_IN_FLIGHT: usize = 2;

/// Scheduler 的固定初始预算。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SchedulerConfig {
    voice_debounce_ms: u64,
    committed_merge_ms: u64,
    track_b_debounce_ms: u64,
    track_c_debounce_ms: u64,
    track_c_max_in_flight: usize,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            voice_debounce_ms: DEFAULT_VOICE_DEBOUNCE_MS,
            committed_merge_ms: DEFAULT_COMMITTED_MERGE_MS,
            track_b_debounce_ms: DEFAULT_TRACK_B_DEBOUNCE_MS,
            track_c_debounce_ms: DEFAULT_TRACK_C_DEBOUNCE_MS,
            track_c_max_in_flight: DEFAULT_TRACK_C_MAX_IN_FLIGHT,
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

    #[must_use]
    pub const fn track_c_max_in_flight(self) -> usize {
        self.track_c_max_in_flight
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
    Preview {
        generation: Generation,
        text: String,
    },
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
pub struct Scheduler {
    config: SchedulerConfig,
    generation: Generation,
    last_session_generation: Generation,
    next_request_id: RequestId,
    track_b: Option<ScheduledRequest>,
    track_c: Vec<ScheduledRequest>,
}

impl Scheduler {
    #[must_use]
    pub fn new(config: SchedulerConfig) -> Self {
        Self {
            config,
            generation: Generation::new(0),
            last_session_generation: Generation::new(0),
            next_request_id: RequestId::new(1),
            track_b: None,
            track_c: Vec::new(),
        }
    }

    /// 使用输入到达时的宿主时间和上游 generation 路由 Intent。
    pub fn dispatch_at(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        if generation <= self.generation {
            return vec![self.noop()];
        }
        let route = route(&intent, self.config);
        if matches!(route, Route::TrackB { .. }) && !self.track_c.is_empty() {
            return vec![self.noop()];
        }
        self.generation = generation;

        match route {
            Route::TrackA => self.invalidate_all(),
            Route::TrackB { debounce_ms } => {
                self.schedule_track_b(intent, generation, now_ms, debounce_ms)
            }
            Route::TrackC { debounce_ms } => {
                self.schedule_track_c(intent, generation, now_ms, debounce_ms)
            }
        }
    }

    /// 把 Task 2 session 输出、原语音阶段和同一事件的宿主时间送入 Scheduler。
    ///
    /// Session generation 用于源内去重；若键盘等外部事件已推进全局 generation，
    /// Scheduler 会把新的 session generation 单调映射到下一个全局 generation。
    pub fn dispatch_session_at(
        &mut self,
        output: SessionOutput,
        phase: VoicePhase,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let source_generation = output.generation();
        if source_generation <= self.last_session_generation {
            return vec![self.noop()];
        }
        self.last_session_generation = source_generation;

        match output {
            SessionOutput::PreviewChanged { text, .. } if !self.track_c.is_empty() => vec![
                SchedulerEffect::Preview {
                    generation: self.generation,
                    text,
                },
                self.noop(),
            ],
            SessionOutput::PreviewChanged { text, .. } => {
                let generation = self.advance_session_generation(source_generation);
                self.schedule_voice_preview(generation, phase, text, now_ms)
            }
            SessionOutput::Noop { .. }
            | SessionOutput::Cancelled { .. }
            | SessionOutput::Failed { .. } => {
                self.advance_session_generation(source_generation);
                self.invalidate_all()
            }
            SessionOutput::FinalReady { text, .. } => {
                let generation = self.advance_session_generation(source_generation);
                let mut effects = self.cancel_all();
                effects.push(SchedulerEffect::FinalReady { generation, text });
                effects
            }
        }
    }

    /// 接收宿主 timer；早到、已失效和重复 timer 均无副作用。
    pub fn timer_fired(&mut self, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect> {
        if generation != self.generation {
            return vec![self.noop()];
        }

        if let Some(scheduled) = self
            .track_c
            .iter_mut()
            .find(|scheduled| scheduled.request.generation() == generation)
        {
            return scheduled.fire(now_ms, self.generation);
        }

        if let Some(scheduled) = self.track_b.as_mut()
            && scheduled.request.generation() == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        vec![self.noop()]
    }

    #[must_use]
    pub const fn current_generation(&self) -> Generation {
        self.generation
    }

    fn schedule_voice_preview(
        &mut self,
        generation: Generation,
        phase: VoicePhase,
        text: String,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let preview = SchedulerEffect::Preview {
            generation,
            text: text.clone(),
        };
        let debounce_ms = match phase {
            VoicePhase::Partial => self.config.voice_debounce_ms(),
            VoicePhase::Committed => self.config.committed_merge_ms(),
            _ => {
                let mut effects = self.invalidate_all();
                effects.insert(0, preview);
                return effects;
            }
        };
        let intent = Intent::TextEntry {
            source: Source::Voice,
            text,
        };
        let mut effects = self.schedule_track_b(intent, generation, now_ms, debounce_ms);
        effects.insert(0, preview);
        effects
    }

    fn schedule_track_b(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
        debounce_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_track_b();
        if !self.track_c.is_empty() {
            effects.push(self.noop());
            return effects;
        }

        let scheduled = self.scheduled_request(intent, generation, Track::B, now_ms, debounce_ms);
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
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_all();
        if self.track_c.len() >= self.config.track_c_max_in_flight() {
            effects.push(self.noop());
            return effects;
        }

        let scheduled = self.scheduled_request(intent, generation, Track::C, now_ms, debounce_ms);
        effects.push(scheduled.wake_effect());
        self.track_c.push(scheduled);
        effects
    }

    fn scheduled_request(
        &mut self,
        intent: Intent,
        generation: Generation,
        track: Track,
        now_ms: u64,
        debounce_ms: u64,
    ) -> ScheduledRequest {
        let (source, input) = intent_parts(intent);
        let request_id = self.take_request_id();
        let request = ProviderRequest::new(
            request_id,
            generation,
            track,
            ProviderKind::LanguageModel,
            source,
            input,
        );
        ScheduledRequest {
            request,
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
        effects.extend(
            self.track_c
                .drain(..)
                .filter_map(ScheduledRequest::cancel_effect),
        );
        effects
    }

    fn cancel_track_b(&mut self) -> Vec<SchedulerEffect> {
        self.track_b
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

    fn advance_session_generation(&mut self, source_generation: Generation) -> Generation {
        self.generation = Generation::new(
            self.generation
                .get()
                .saturating_add(1)
                .max(source_generation.get()),
        );
        self.generation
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
        let intent = match self.apply_privacy_policy(intent) {
            Some(intent) => intent,
            None => {
                // 被隐私策略拒绝：发出 Noop，不推进 scheduler generation。
                // 下一个合法 Intent 会自然推进 generation。
                return vec![SchedulerEffect::Noop {
                    generation: self.scheduler.current_generation(),
                }];
            }
        };
        let previous_generation = self.scheduler.current_generation();
        let effects = self.scheduler.dispatch_at(intent, generation, now_ms);
        self.finish_scheduler_step(effects, previous_generation)
    }

    pub fn dispatch_session_at(
        &mut self,
        output: SessionOutput,
        phase: VoicePhase,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let previous_generation = self.scheduler.current_generation();
        let effects = self.scheduler.dispatch_session_at(output, phase, now_ms);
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
            || record.request.generation() != self.scheduler.current_generation()
        {
            return Err(AiError::ProviderResultStale {
                request_id: request_id.get(),
            });
        }
        if result.provider_kind() != record.request.provider_kind() {
            return Err(AiError::ProviderKindMismatch {
                request_id: request_id.get(),
                expected: record.request.provider_kind().name(),
                actual: result.provider_kind().name(),
            });
        }

        let request = record.request.clone();
        if let Some(record) = self.requests.get_mut(&request_id) {
            record.status = RequestStatus::Completed;
        }
        self.apply_provider_output(request, result.into_output())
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
    fn apply_privacy_policy(&self, intent: Intent) -> Option<Intent> {
        match PrivacyPolicy::route(&self.privacy_context, &intent) {
            RouteDecision::Rejected { .. } => None,
            RouteDecision::CloudProcessing { sanitized_text } => {
                Some(rewrite_intent_text(intent, sanitized_text))
            }
            RouteDecision::LocalEntry { .. } | RouteDecision::LocalProcessing { .. } => {
                Some(intent)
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
        output: Result<String, AiError>,
    ) -> Result<Vec<SchedulerEffect>, AiError> {
        match (request.track(), output) {
            (Track::B, Ok(text)) => {
                let continuation = Continuation::new(request.generation(), text, request.source());
                self.continuation = Some(continuation.clone());
                Ok(vec![SchedulerEffect::Continuation(continuation)])
            }
            (Track::C, Ok(text)) => Ok(vec![SchedulerEffect::FinalReady {
                generation: request.generation(),
                text,
            }]),
            (Track::C, Err(_)) => Ok(vec![SchedulerEffect::FinalReady {
                generation: request.generation(),
                text: request.input().to_owned(),
            }]),
            (Track::B, Err(error)) => Err(error),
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
    request: ProviderRequest,
    deadline_ms: u64,
    issued: bool,
}

impl ScheduledRequest {
    fn wake_effect(&self) -> SchedulerEffect {
        SchedulerEffect::WakeAt {
            generation: self.request.generation(),
            deadline_ms: self.deadline_ms,
        }
    }

    fn cancel_effect(self) -> Option<SchedulerEffect> {
        self.issued.then(|| SchedulerEffect::Cancel {
            request_id: self.request.request_id(),
            generation: self.request.generation(),
        })
    }

    fn fire(&mut self, now_ms: u64, current_generation: Generation) -> Vec<SchedulerEffect> {
        if self.issued || now_ms < self.deadline_ms {
            return vec![SchedulerEffect::Noop {
                generation: current_generation,
            }];
        }

        self.issued = true;
        vec![SchedulerEffect::ProviderRequest(self.request.clone())]
    }
}

fn intent_parts(intent: Intent) -> (Source, String) {
    match intent {
        Intent::TextEntry { source, text } | Intent::Rewrite { source, text } => (source, text),
        Intent::Action { source, command } => (source, command),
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
