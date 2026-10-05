//! 键盘/剪贴板 Scheduler 与语音会话的单线程组合运行时。

mod voice;

use std::collections::HashMap;

use crate::privacy::{PrivacyPolicy, RouteDecision};
use crate::scheduler::Scheduler;
use crate::voice::session::SessionStore;
use crate::{
    AiError, Continuation, Generation, Intent, PrivacyContext, ProviderRequest, ProviderResult,
    ProviderStatus, RequestId, RequestPrivacy, SchedulerConfig, SchedulerEffect, Track,
};

/// Scheduler、Provider request 记录与单活动语音会话的组合门面。
#[derive(Debug)]
pub struct AiRuntime {
    pub(crate) generation: Generation,
    last_dispatch_key: Generation,
    pub(crate) scheduler: Scheduler,
    pub(crate) session_store: SessionStore,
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
            generation: Generation::new(0),
            last_dispatch_key: Generation::new(0),
            scheduler: Scheduler::new(config),
            session_store: SessionStore::new(),
            requests: HashMap::new(),
            continuation: None,
            privacy_context: PrivacyContext::local_only(),
        }
    }

    /// 设置 PrivacyContext；返回 self 以便链式构造。
    #[must_use]
    pub fn with_privacy_context(mut self, context: PrivacyContext) -> Self {
        self.privacy_context = context;
        self
    }

    /// 运行时更新 PrivacyContext；Task 11 将改为返回结构化语音帧。
    pub fn set_privacy_context(&mut self, context: PrivacyContext) {
        self.privacy_context = context;
    }

    #[must_use]
    pub const fn privacy_context(&self) -> PrivacyContext {
        self.privacy_context
    }

    /// 派发非语音生命周期 Intent；隐私策略是 Scheduler 的必经入口。
    ///
    /// 宿主传入的 `generation` 只用于调度去重。Scheduler 接受新调度时使用
    /// runtime 统一推进后的 generation，避免语音路径已推进后复用旧值。
    pub fn dispatch_at(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let (intent, privacy) = match self.route_privacy(intent) {
            Some(routed) => routed,
            None => return vec![self.scheduler_noop()],
        };
        if generation <= self.last_dispatch_key {
            return vec![self.scheduler_noop()];
        }

        let previous = self.scheduler.current_generation();
        let next_generation = Generation::new(self.generation.get().saturating_add(1)).max(generation);
        let effects =
            self.scheduler
                .dispatch_at(intent, next_generation, now_ms, privacy);
        if self.scheduler.current_generation() != previous {
            self.last_dispatch_key = generation;
        }
        self.finish_scheduler_step(effects, previous)
    }

    pub fn timer_fired(&mut self, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect> {
        let effects = self.scheduler.timer_fired(generation, now_ms);
        self.record_effects(&effects);
        effects
    }

    /// 验证并应用一个 Provider 结果。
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
        self.generation
    }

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
        previous: Generation,
    ) -> Vec<SchedulerEffect> {
        self.record_effects(&effects);
        let current = self.scheduler.current_generation();
        if current != previous {
            self.generation = self.generation.max(current);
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

    const fn scheduler_noop(&self) -> SchedulerEffect {
        SchedulerEffect::Noop {
            generation: self.scheduler.current_generation(),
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
        other => other,
    }
}
