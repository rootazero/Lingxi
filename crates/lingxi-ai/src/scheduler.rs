//! 宿主时间与 generation 驱动的 AI 调度纯状态机。

use crate::constants::{
    DEFAULT_COMMITTED_MERGE_MS, DEFAULT_TRACK_B_DEBOUNCE_MS, DEFAULT_TRACK_C_DEBOUNCE_MS,
    DEFAULT_VOICE_DEBOUNCE_MS,
};
use crate::route::{Route, route};
use crate::{
    Continuation, Generation, Intent, IntentKind, ProviderRequest, RequestId, RequestPrivacy,
    Source, Track,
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

    /// Reclaims the scheduler slot whose issued request matches the given identity.
    /// Idempotent: if no slot matches, this is a no-op.
    pub(crate) fn reclaim_request(&mut self, request_id: RequestId) {
        if let Some(ref req) = self.track_b
            && req.request_id == request_id
        {
            self.track_b = None;
        }
        if let Some(ref req) = self.track_c
            && req.request_id == request_id
        {
            self.track_c = None;
        }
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
    #[allow(dead_code)]
    pub(crate) fn request_id(&self) -> RequestId {
        self.request_id
    }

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
