//! 宿主时间驱动的 AI 调度纯状态机。

use crate::route::{Route, route};
use crate::{Generation, Intent, ProviderKind, ProviderRequest, RequestId, Source, Track};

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
    next_request_id: RequestId,
    observed_now_ms: u64,
    track_b: Option<ScheduledRequest>,
    track_c: Vec<ScheduledRequest>,
}

impl Scheduler {
    #[must_use]
    pub fn new(config: SchedulerConfig) -> Self {
        Self {
            config,
            generation: Generation::new(0),
            next_request_id: RequestId::new(1),
            observed_now_ms: 0,
            track_b: None,
            track_c: Vec::new(),
        }
    }

    /// 路由一个 Intent；Track A 只返回 `Noop`，永不创建 AI 工作。
    pub fn dispatch(&mut self, intent: Intent) -> Vec<SchedulerEffect> {
        match route(&intent, self.config) {
            Route::TrackA => vec![self.noop()],
            Route::TrackB { debounce_ms } => self.schedule_track_b(intent, debounce_ms),
            Route::TrackC { debounce_ms } => self.schedule_track_c(intent, debounce_ms),
        }
    }

    /// 接收宿主 timer；早到、过期和重复 timer 均无副作用。
    pub fn timer_fired(&mut self, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect> {
        self.observed_now_ms = self.observed_now_ms.max(now_ms);
        if generation != self.generation {
            return vec![self.noop()];
        }

        if let Some(scheduled) = self.track_b.as_mut()
            && scheduled.request.generation() == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        if let Some(scheduled) = self
            .track_c
            .iter_mut()
            .find(|scheduled| scheduled.request.generation() == generation)
        {
            return scheduled.fire(now_ms, self.generation);
        }

        vec![self.noop()]
    }

    fn schedule_track_b(&mut self, intent: Intent, debounce_ms: u64) -> Vec<SchedulerEffect> {
        let cancel = self
            .track_b
            .take()
            .and_then(ScheduledRequest::cancel_effect);
        self.bump_generation();
        let scheduled = self.scheduled_request(intent, Track::B, debounce_ms);
        let wake = scheduled.wake_effect();
        self.track_b = Some(scheduled);

        cancel.into_iter().chain([wake]).collect()
    }

    fn schedule_track_c(&mut self, intent: Intent, debounce_ms: u64) -> Vec<SchedulerEffect> {
        if self.track_c.len() >= self.config.track_c_max_in_flight() {
            return vec![self.noop()];
        }

        let cancel = self
            .track_b
            .take()
            .and_then(ScheduledRequest::cancel_effect);
        self.bump_generation();
        let scheduled = self.scheduled_request(intent, Track::C, debounce_ms);
        let wake = scheduled.wake_effect();
        self.track_c.push(scheduled);

        cancel.into_iter().chain([wake]).collect()
    }

    fn scheduled_request(
        &mut self,
        intent: Intent,
        track: Track,
        debounce_ms: u64,
    ) -> ScheduledRequest {
        let (source, input) = intent_parts(intent);
        let request_id = self.take_request_id();
        let request = ProviderRequest::new(
            request_id,
            self.generation,
            track,
            ProviderKind::LanguageModel,
            source,
            input,
        );
        ScheduledRequest {
            request,
            deadline_ms: self.observed_now_ms.saturating_add(debounce_ms),
            issued: false,
        }
    }

    fn take_request_id(&mut self) -> RequestId {
        let request_id = self.next_request_id;
        self.next_request_id = RequestId::new(request_id.get().saturating_add(1));
        request_id
    }

    fn bump_generation(&mut self) {
        self.generation = Generation::new(self.generation.get().saturating_add(1));
    }

    const fn noop(&self) -> SchedulerEffect {
        SchedulerEffect::Noop {
            generation: self.generation,
        }
    }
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
