//! 宿主时间与 generation 驱动的 AI 调度纯状态机。

use crate::route::{Route, route};
use crate::{
    Generation, Intent, ProviderKind, ProviderRequest, RequestId, SessionOutput, Source, Track,
    VoicePhase,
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
