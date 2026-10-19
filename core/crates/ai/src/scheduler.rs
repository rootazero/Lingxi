//! 宿主时间与 generation 驱动的 AI 调度纯状态机。

use crate::constants::{
    DEFAULT_TRACK_B_DEBOUNCE_MS, DEFAULT_TRACK_C_DEBOUNCE_MS, DEFAULT_VOICE_DEBOUNCE_MS,
    L2_CLOUD_DEBOUNCE_MS, L2_CLOUD_REQUEST_DEADLINE_MS, L2_LOCAL_DEBOUNCE_MS,
    L2_LOCAL_REQUEST_DEADLINE_MS,
};
use crate::correction::CorrectionInput;
use crate::l2_contract::L2Result;
use crate::route::{Route, route};
use crate::voice::FinalText;
use crate::{
    CandidateRankingInput, CompositionRevision, ContextRevision, Continuation, Generation, Intent,
    IntentKind, L2Privacy, L2RankingInput, ProviderOperation, ProviderRequest, RequestId,
    RequestPrivacy, Source, Track,
};

#[path = "scheduler/l3_auto.rs"]
mod l3_auto;
use l3_auto::L3AutoSlot;
pub use l3_auto::{L3AutoEffect, L3AutoProviderMode};

/// Scheduler 的固定初始预算。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SchedulerConfig {
    voice_debounce_ms: u64,
    track_b_debounce_ms: u64,
    track_c_debounce_ms: u64,
    /// L2 击键防抖 (Local): 击键后到发请求的最短等待。
    l2_local_debounce_ms: u64,
    /// L2 一次 provider 往返窗口 (Local): 包含 debounce。
    l2_local_request_deadline_ms: u64,
    /// L2 击键防抖 (Cloud): 每次请求有真实 token 成本。
    l2_cloud_debounce_ms: u64,
    /// L2 一次 provider 往返窗口 (Cloud): 包含 debounce。
    l2_cloud_request_deadline_ms: u64,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            voice_debounce_ms: DEFAULT_VOICE_DEBOUNCE_MS,
            track_b_debounce_ms: DEFAULT_TRACK_B_DEBOUNCE_MS,
            track_c_debounce_ms: DEFAULT_TRACK_C_DEBOUNCE_MS,
            l2_local_debounce_ms: L2_LOCAL_DEBOUNCE_MS,
            l2_local_request_deadline_ms: L2_LOCAL_REQUEST_DEADLINE_MS,
            l2_cloud_debounce_ms: L2_CLOUD_DEBOUNCE_MS,
            l2_cloud_request_deadline_ms: L2_CLOUD_REQUEST_DEADLINE_MS,
        }
    }
}

impl SchedulerConfig {
    #[must_use]
    pub const fn voice_debounce_ms(self) -> u64 {
        self.voice_debounce_ms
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
    pub const fn l2_local_debounce_ms(self) -> u64 {
        self.l2_local_debounce_ms
    }

    #[must_use]
    pub const fn l2_local_request_deadline_ms(self) -> u64 {
        self.l2_local_request_deadline_ms
    }

    #[must_use]
    pub const fn l2_cloud_debounce_ms(self) -> u64 {
        self.l2_cloud_debounce_ms
    }

    #[must_use]
    pub const fn l2_cloud_request_deadline_ms(self) -> u64 {
        self.l2_cloud_request_deadline_ms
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
        final_text: FinalText,
    },
    Continuation(Continuation),
    Cancel {
        request_id: RequestId,
        generation: Generation,
    },
    /// 候选重排的结构化结果：只携带快照身份与排列索引。
    ///
    /// 该 effect 只属于候选通道，绝不等价于 `VoiceEffect`，也不计入 `VoiceStats`。
    CandidateReordered {
        generation: Generation,
        composition_revision: CompositionRevision,
        context_revision: ContextRevision,
        ordered_indices: Vec<usize>,
    },
    CorrectionSuggestion(crate::CorrectionSuggestion),
    /// Track B/C 领域效果；不进入旧语音效果或统计通道。
    TrackBC(crate::TrackBCEffect),
    /// L2 (Task 2) 异步 overlay 请求 effect：单一时刻只允许一个 L2 request；host 收到后
    /// 调用 `AiRuntime::deliver_l2` 关闭。生成时已校验 stamp + provider request。
    L2Request {
        request_id: RequestId,
        generation: Generation,
        deadline_ms: u64,
        payload: L2RankingInput,
        privacy: L2Privacy,
    },
    /// L2 通过本地 stamp/shape binding 的结果投递 effect；Engine 仍独立重验候选 proof。
    L2Result {
        generation: Generation,
        request_id: RequestId,
        result: L2Result,
    },
    /// 自动整句 typo-only 请求族；不进入旧 explicit Rewrite 管线。
    L3Auto(L3AutoEffect),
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
    /// 语音专用 Track B 槽位，不与键盘 `track_b` 共用。
    voice_track_b: Option<ScheduledRequest>,
    /// 候选重排专用 Track B 槽位；同一时刻最多一个候选请求。
    candidate: Option<ScheduledCandidate>,
    correction: Option<ScheduledCorrection>,
    /// L2 (Task 2) 单一槽位：一次 debounce + 一次 provider 往返；deadline 从 enqueue 绝对计算。
    l2: Option<ScheduledL2>,
    l3_auto: Option<L3AutoSlot>,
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
            voice_track_b: None,
            candidate: None,
            correction: None,
            l2: None,
            l3_auto: None,
        }
    }

    /// 调度语音 Track B 防抖唤醒；Track C 待处理时不调度。
    pub(crate) fn schedule_voice_track_b(
        &mut self,
        generation: Generation,
        now_ms: u64,
        intent: Intent,
        privacy: RequestPrivacy,
    ) -> Option<SchedulerEffect> {
        if self.track_c.is_some() {
            return None;
        }
        let scheduled = ScheduledRequest {
            request_id: self.take_request_id(),
            generation,
            track: Track::B,
            intent,
            privacy,
            deadline_ms: now_ms.saturating_add(self.config.voice_debounce_ms()),
            issued: false,
        };
        let wake = scheduled.wake_effect();
        self.voice_track_b = Some(scheduled);
        Some(wake)
    }

    /// 在截止时间到达后发出匹配的语音 Track B 请求，并保留 identity 供回收。
    pub(crate) fn fire_voice_track_b(
        &mut self,
        generation: Generation,
        now_ms: u64,
        cloud_allowed: bool,
    ) -> Option<SchedulerEffect> {
        if slot_is_blocked(&self.voice_track_b, generation, cloud_allowed) {
            self.voice_track_b = None;
            return None;
        }
        let scheduled = self.voice_track_b.as_mut()?;
        if scheduled.generation != generation || scheduled.issued || now_ms < scheduled.deadline_ms
        {
            return None;
        }
        scheduled.issued = true;
        let (source, input) = intent_parts(&scheduled.intent);
        Some(SchedulerEffect::ProviderRequest(ProviderRequest::text(
            scheduled.request_id,
            scheduled.generation,
            Track::B,
            source,
            intent_kind(&scheduled.intent),
            input.to_owned(),
            scheduled.privacy,
        )))
    }

    /// 取消语音 Track B 槽位；只为已发请求返回取消效果。
    pub(crate) fn cancel_voice_track_b(&mut self) -> Option<SchedulerEffect> {
        self.voice_track_b
            .take()
            .and_then(ScheduledRequest::cancel_effect)
    }

    /// 调度候选重排的 Track B 防抖唤醒。
    ///
    /// 同一时刻最多一个候选请求：新快照先取消旧槽位。语音 Track B 占用时，
    /// 候选请求退回 L1，不再发出新的唤醒；候选永远只走本地 provider。
    pub(crate) fn schedule_candidate(
        &mut self,
        generation: Generation,
        now_ms: u64,
        input: CandidateRankingInput,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_candidate();
        if self.voice_track_b.is_some() {
            effects.push(self.noop());
            return effects;
        }
        let scheduled = ScheduledCandidate {
            request_id: self.take_request_id(),
            generation,
            privacy: RequestPrivacy::LocalOnly,
            deadline_ms: now_ms.saturating_add(self.config.track_b_debounce_ms()),
            issued: false,
            input,
        };
        effects.push(scheduled.wake_effect());
        if generation > self.generation {
            self.generation = generation;
        }
        self.candidate = Some(scheduled);
        effects
    }

    pub(crate) fn schedule_correction(
        &mut self,
        generation: Generation,
        now_ms: u64,
        input: CorrectionInput,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_correction();
        let scheduled = ScheduledCorrection {
            request_id: self.take_request_id(),
            generation,
            deadline_ms: now_ms.saturating_add(self.config.track_b_debounce_ms()),
            issued: false,
            input,
        };
        effects.push(scheduled.wake_effect());
        self.correction = Some(scheduled);
        if generation > self.generation {
            self.generation = generation;
        }
        effects
    }

    /// L2 (Task 2) 调度：单一槽位；新 dispatch 替换旧槽位并取消已发出的旧请求。
    /// 沿用既有 `WakeAt` ABI；总 deadline = enqueue + budget (Local 750, Cloud 8000)。
    /// `cloud_allowed=false` 且 mode=Cloud 时，wake 仍发出但 fire 阶段 fail-closed。
    pub(crate) fn schedule_l2(
        &mut self,
        generation: Generation,
        now_ms: u64,
        input: L2RankingInput,
        privacy: L2Privacy,
    ) -> Vec<SchedulerEffect> {
        if input.validate().is_err() || input.request().generation != generation.get() {
            return vec![self.noop()];
        }
        let mut effects: Vec<SchedulerEffect> = Vec::new();
        if let Some(cancel) = self.cancel_l2() {
            effects.push(cancel);
        }
        let budget = match privacy {
            L2Privacy::Local => self
                .config
                .l2_local_debounce_ms()
                .saturating_add(self.config.l2_local_request_deadline_ms()),
            L2Privacy::Cloud => self
                .config
                .l2_cloud_debounce_ms()
                .saturating_add(self.config.l2_cloud_request_deadline_ms()),
        };
        let deadline_ms = now_ms.saturating_add(budget);
        let request_id = self.take_request_id();
        let mut stamp = input.request().clone();
        stamp.request_id = request_id.get();
        let input = L2RankingInput::new(stamp, input.payload().clone());
        let debounce = match privacy {
            L2Privacy::Local => self.config.l2_local_debounce_ms(),
            L2Privacy::Cloud => self.config.l2_cloud_debounce_ms(),
        };
        let scheduled = ScheduledL2 {
            request_id,
            generation,
            privacy,
            wake_ms: now_ms.saturating_add(debounce),
            deadline_ms,
            issued: false,
            input,
        };
        effects.push(scheduled.wake_effect());
        self.l2 = Some(scheduled);
        if generation > self.generation {
            self.generation = generation;
        }
        effects
    }

    /// L2 fire：宿主 timer 到达 deadline 时调用；旧 generation/已发出/过 deadline
    /// 或 mode=Cloud 但 cloud_allowed=false 均不产生 effect。
    /// 一次 dispatch 只发出一次 L2Request（one-shot）；`issued` 守卫后续 timer。
    pub(crate) fn fire_l2(
        &mut self,
        generation: Generation,
        now_ms: u64,
        cloud_allowed: bool,
    ) -> Vec<SchedulerEffect> {
        let Some(scheduled) = self.l2.as_mut() else {
            return Vec::new();
        };
        if scheduled.generation != generation
            || scheduled.issued
            || now_ms < scheduled.wake_ms
            || now_ms >= scheduled.deadline_ms
            || (scheduled.privacy == L2Privacy::Cloud && !cloud_allowed)
        {
            return Vec::new();
        }
        scheduled.issued = true;
        vec![scheduled.request_effect()]
    }

    pub(crate) fn issue_l2_ready(
        &mut self,
        now_ms: u64,
        input: L2RankingInput,
        privacy: L2Privacy,
    ) -> Vec<SchedulerEffect> {
        let debounce = match privacy {
            L2Privacy::Local => self.config.l2_local_debounce_ms(),
            L2Privacy::Cloud => self.config.l2_cloud_debounce_ms(),
        };
        let generation = Generation::new(input.request().generation);
        let mut effects =
            self.schedule_l2(generation, now_ms.saturating_sub(debounce), input, privacy);
        effects.retain(|e| !matches!(e, SchedulerEffect::WakeAt { .. }));
        effects.extend(self.fire_l2(generation, now_ms, true));
        effects
    }

    /// L2 取消：仅当已 issued 时返回 Cancel effect；否则只是丢弃槽位。
    pub(crate) fn cancel_l2(&mut self) -> Option<SchedulerEffect> {
        self.l2.take().and_then(ScheduledL2::cancel_effect)
    }

    /// 当前 L2 槽位 (仅供 runtime `deliver_l2` 验证身份/过期使用)。
    pub(crate) fn l2_slot(&self) -> Option<ScheduledL2View<'_>> {
        self.l2.as_ref().map(ScheduledL2View::new)
    }

    /// 当前 L2 槽位中的输入；与 `l2_slot` 一一对应。
    pub(crate) fn l2_input(&self) -> Option<&L2RankingInput> {
        self.l2.as_ref().map(|s| &s.input)
    }

    /// 若 Track C 已占用，则先取消旧请求再以最新请求替换。
    pub(crate) fn issue_voice_track_c(
        &mut self,
        generation: Generation,
        intent: Intent,
        privacy: RequestPrivacy,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.cancel_track_c();
        let request_id = self.take_request_id();
        let (source, input) = intent_parts(&intent);
        let request = ProviderRequest::text(
            request_id,
            generation,
            Track::C,
            source,
            intent_kind(&intent),
            input.to_owned(),
            privacy,
        );
        self.track_c = Some(ScheduledRequest {
            request_id,
            generation,
            track: Track::C,
            intent,
            privacy,
            deadline_ms: 0,
            issued: true,
        });
        effects.push(SchedulerEffect::ProviderRequest(request));
        effects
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
        cloud_allowed: bool,
    ) -> Vec<SchedulerEffect> {
        if generation != self.generation {
            return vec![self.noop()];
        }

        if slot_is_blocked(&self.track_c, generation, cloud_allowed) {
            self.track_c = None;
            return Vec::new();
        }
        if let Some(scheduled) = self.track_c.as_mut()
            && scheduled.generation == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        if slot_is_blocked(&self.track_b, generation, cloud_allowed) {
            self.track_b = None;
            return Vec::new();
        }
        if let Some(scheduled) = self.track_b.as_mut()
            && scheduled.generation == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        if let Some(scheduled) = self.correction.as_mut()
            && scheduled.generation == generation
        {
            return scheduled.fire(now_ms, self.generation);
        }

        // 同代际可同时唤醒 L2 与既有候选槽，任一不能吞掉另一条 timer。
        let mut l2_effects = self.fire_l2(generation, now_ms, cloud_allowed);

        if self.voice_track_b.is_some() {
            if self
                .candidate
                .as_ref()
                .is_some_and(|scheduled| scheduled.generation == generation)
            {
                self.candidate = None;
            }
        } else if let Some(scheduled) = self.candidate.as_mut()
            && scheduled.generation == generation
        {
            l2_effects.extend(scheduled.fire(now_ms, self.generation));
        }
        if !l2_effects.is_empty() {
            return l2_effects;
        }

        if cloud_allowed {
            vec![self.noop()]
        } else {
            Vec::new()
        }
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
        if let Some(cancel) = self.cancel_l2() {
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

    fn cancel_correction(&mut self) -> Vec<SchedulerEffect> {
        self.correction
            .take()
            .and_then(ScheduledCorrection::cancel_effect)
            .into_iter()
            .collect()
    }
    fn cancel_candidate(&mut self) -> Vec<SchedulerEffect> {
        self.candidate
            .take()
            .and_then(ScheduledCandidate::cancel_effect)
            .into_iter()
            .collect()
    }

    /// 静默移除全部 CloudAllowed 槽位；取消效果由 registry 中的 issued 记录产生。
    pub(crate) fn discard_cloud_allowed_slots(&mut self) {
        discard_cloud_slot(&mut self.track_b);
        discard_cloud_slot(&mut self.voice_track_b);
        discard_cloud_slot(&mut self.track_c);
        if self
            .l2
            .as_ref()
            .is_some_and(|scheduled| scheduled.privacy == L2Privacy::Cloud)
        {
            self.l2 = None;
        }
    }

    /// 回收与已发请求 identity 匹配的调度槽位；未匹配时幂等无操作。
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
        if let Some(ref req) = self.voice_track_b
            && req.request_id == request_id
        {
            self.voice_track_b = None;
        }
        if let Some(ref req) = self.correction
            && req.request_id == request_id
        {
            self.correction = None;
        }
        if let Some(ref req) = self.l2
            && req.request_id == request_id
        {
            self.l2 = None;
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
        let request = ProviderRequest::text(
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

#[derive(Debug)]
struct ScheduledCandidate {
    request_id: RequestId,
    generation: Generation,
    privacy: RequestPrivacy,
    deadline_ms: u64,
    issued: bool,
    input: CandidateRankingInput,
}

impl ScheduledCandidate {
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
        let input = self.input.clone();
        let context = input.context().clone();
        let request = ProviderRequest::new(
            self.request_id,
            self.generation,
            Track::B,
            Source::Keyboard,
            self.privacy,
            ProviderOperation::CandidateRanking(input),
            context,
        );
        vec![SchedulerEffect::ProviderRequest(request)]
    }
}

#[derive(Debug)]
struct ScheduledCorrection {
    request_id: RequestId,
    generation: Generation,
    deadline_ms: u64,
    issued: bool,
    input: CorrectionInput,
}

impl ScheduledCorrection {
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
        let context = self.input.context().clone();
        let request = ProviderRequest::new(
            self.request_id,
            self.generation,
            Track::B,
            Source::Keyboard,
            self.input.privacy(),
            ProviderOperation::Correction(self.input.clone()),
            context,
        );
        vec![SchedulerEffect::ProviderRequest(request)]
    }
}
fn slot_is_blocked(
    slot: &Option<ScheduledRequest>,
    generation: Generation,
    cloud_allowed: bool,
) -> bool {
    slot.as_ref().is_some_and(|scheduled| {
        scheduled.generation == generation
            && scheduled.privacy == RequestPrivacy::CloudAllowed
            && !cloud_allowed
    })
}

/// L2 (Task 2) 槽位：单一 owner；deadline 从 enqueue 绝对计算。
#[derive(Debug)]
struct ScheduledL2 {
    request_id: RequestId,
    generation: Generation,
    privacy: L2Privacy,
    wake_ms: u64,
    deadline_ms: u64,
    issued: bool,
    input: L2RankingInput,
}

/// 只读视图：仅暴露 deliver_l2 需要的字段；不可绕过 `issued` 守卫。
#[derive(Debug, Clone, Copy)]
pub(crate) struct ScheduledL2View<'a> {
    inner: &'a ScheduledL2,
}
impl<'a> ScheduledL2View<'a> {
    const fn new(inner: &'a ScheduledL2) -> Self {
        Self { inner }
    }
    #[must_use]
    pub(crate) fn request_id(&self) -> RequestId {
        self.inner.request_id
    }
    #[must_use]
    pub(crate) fn generation(&self) -> Generation {
        self.inner.generation
    }
    #[must_use]
    pub(crate) fn issued(&self) -> bool {
        self.inner.issued
    }
}

impl ScheduledL2 {
    fn wake_effect(&self) -> SchedulerEffect {
        SchedulerEffect::WakeAt {
            generation: self.generation,
            deadline_ms: self.wake_ms,
        }
    }

    fn request_effect(&self) -> SchedulerEffect {
        SchedulerEffect::L2Request {
            request_id: self.request_id,
            generation: self.generation,
            deadline_ms: self.deadline_ms,
            payload: self.input.clone(),
            privacy: self.privacy,
        }
    }

    fn cancel_effect(self) -> Option<SchedulerEffect> {
        self.issued.then_some(SchedulerEffect::Cancel {
            request_id: self.request_id,
            generation: self.generation,
        })
    }
}

fn discard_cloud_slot(slot: &mut Option<ScheduledRequest>) {
    if slot
        .as_ref()
        .is_some_and(|scheduled| scheduled.privacy == RequestPrivacy::CloudAllowed)
    {
        *slot = None;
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
