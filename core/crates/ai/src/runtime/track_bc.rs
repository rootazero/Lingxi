//! Track B/C 的宿主时间驱动状态机；物理 Provider 槽位不由 Rust 管理。
#[path = "track_bc_v2.rs"]
mod v2;
use super::AiRuntime;
use crate::L2ProviderMode;
use crate::SchedulerEffect;
use crate::constants::{
    DEFAULT_TRACK_B_DEBOUNCE_MS, L2_CLOUD_DEBOUNCE_MS, TRACK_BC_CLOUD_COHORT_TIMEOUT_MS,
    TRACK_BC_CLOUD_REQUEST_TIMEOUT_MS, TRACK_BC_COHORT_TIMEOUT_MS, TRACK_BC_REQUEST_TIMEOUT_MS,
    TRACK_BC_REWRITE_SYSTEM, TRACK_BC_REWRITE_TIMEOUT_MS,
};
use crate::track_bc::*;

#[derive(Debug)]
pub(super) struct TrackBCState {
    v2: v2::VersionedState,
    current: Option<TrackBCIdentity>,
    last_now_ms: u64,
    next_token: u64,
    local_enabled: bool,
    continuation_enabled: bool,
    pub(super) secure: bool,
    pub(super) config_revision: u64,
    pub(super) capability_revision: u64,
    cloud_policy: CloudPolicy,
    pub(super) context: ContextRecord,
    pub(super) cohort: Option<Cohort>,
    pub(super) pending: Option<Pending>,
    pub(super) prepared: Option<(TrackBCIdentity, CandidateOrder)>,
    installed: Option<TrackBCIdentity>,
    pub(super) ready: Option<(TrackBCIdentity, ContinuationRecord)>,
    preview: Option<(TrackBCIdentity, CPreviewTarget)>,
    pub(super) rewrite: Option<(TrackBCIdentity, RewritePreviewResult)>,
    pub(super) rewrite_target: Option<CPreviewTarget>,
    owned: Option<(TrackBCIdentity, CommitProof)>,
}

#[derive(Debug)]
pub(super) struct Cohort {
    identity: TrackBCIdentity,
    pub(super) cap_ms: u64,
    wake_ms: u64,
    wake_token: u64,
    awake: bool,
    started: bool,
    pub(super) continued: bool,
    pub(super) snapshot: Option<FullSnapshot>,
    pub(super) anchor: Option<FullSpanAnchor>,
    /// 记录 cohort 创建时间（首次输入时），用于计算停顿时长
    created_ms: u64,
    /// Token for the optional 500ms follow-up wake (short stable inputs only)
    follow_up_token: Option<u64>,
}

#[derive(Debug)]
pub(super) struct Pending {
    pub(super) identity: TrackBCIdentity,
    pub(super) kind: TrackBCKind,
    pub(super) deadline_ms: u64,
    pub(super) timer_token: u64,
}

impl Default for TrackBCState {
    fn default() -> Self {
        Self {
            v2: v2::VersionedState::default(),
            current: None,
            last_now_ms: 0,
            next_token: 1,
            local_enabled: false,
            continuation_enabled: false,
            secure: false,
            config_revision: 0,
            capability_revision: 0,
            cloud_policy: CloudPolicy::Disabled,
            context: ContextRecord {
                segments: Vec::new(),
            },
            cohort: None,
            pending: None,
            prepared: None,
            installed: None,
            ready: None,
            preview: None,
            rewrite: None,
            rewrite_target: None,
            owned: None,
        }
    }
}

pub(super) fn effect(identity: TrackBCIdentity, payload: TrackBCEffectPayload) -> SchedulerEffect {
    SchedulerEffect::TrackBC(TrackBCEffect { identity, payload })
}

fn base(mut id: TrackBCIdentity) -> TrackBCIdentity {
    id.request_id = 0;
    id.cohort_id = 0;
    id.transaction_id = 0;
    id.apply_nonce = 0;
    id
}

impl AiRuntime {
    /// 处理宿主事件；时间仅来自调用参数，不读取时钟。
    pub fn process_track_bc(&mut self, event: TrackBCEvent, now_ms: u64) -> Vec<SchedulerEffect> {
        let invalidate_l3 = self.track_bc.accepts_event(&event, now_ms)
            && matches!(
                event.payload,
                TrackBCEventPayload::Activate { .. }
                    | TrackBCEventPayload::Deactivate { .. }
                    | TrackBCEventPayload::SecureChanged { .. }
                    | TrackBCEventPayload::ContextChanged { .. }
                    | TrackBCEventPayload::ConfigChanged { .. }
                    | TrackBCEventPayload::Reset { .. }
            );
        let mut l3_effects = if invalidate_l3 {
            self.invalidate_l3_auto()
        } else {
            vec![]
        };
        let effects = self.track_bc.process(event, now_ms);
        l3_effects.extend(self.track_bc.version_effects(effects));
        l3_effects
    }

    /// Prepare only input against accepted TrackBC state, not a caller's legacy echo.
    /// The serial caller must process the returned event before any other runtime mutation.
    /// L1 frame and Engine/scheduler revisions do not participate in this generation.
    pub fn prepare_track_bc_input(
        &self,
        mut event: TrackBCEvent,
    ) -> Result<TrackBCEvent, TrackBCInputError> {
        if !matches!(
            event.payload,
            TrackBCEventPayload::KeyInput { .. } | TrackBCEventPayload::Delete { .. }
        ) || event.validate().is_err()
        {
            return Err(TrackBCInputError::Invalid);
        }
        let current = self.track_bc.current.ok_or(TrackBCInputError::Stale)?;
        if !self.track_bc.same_host(event.identity)
            || event.identity.input_epoch != current.input_epoch
            || event.now_ms < self.track_bc.last_now_ms
        {
            return Err(TrackBCInputError::Stale);
        }
        let generation = current
            .generation
            .checked_add(1)
            .ok_or(TrackBCInputError::Exhausted)?;
        event.identity.generation = generation;
        if let TrackBCEventPayload::KeyInput {
            metadata_generation,
            ..
        } = &mut event.payload
        {
            *metadata_generation = generation;
        }
        if !self.accepts_track_bc_event(&event, event.now_ms) {
            return Err(TrackBCInputError::Stale);
        }
        Ok(event)
    }

    /// 与处理入口共用的接收闸门；供宿主在事件被接收时同步撤销安装状态。
    pub fn accepts_track_bc_event(&self, event: &TrackBCEvent, now_ms: u64) -> bool {
        self.track_bc.accepts_event(event, now_ms)
    }

    /// 使用物理 callback 时间校验 retained request 与 deadline。
    pub fn deliver_track_bc(
        &mut self,
        result: TrackBCProviderResult,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let result = self.track_bc.normalize_v2_result(result, now_ms);
        let effects = self.track_bc.deliver(result, now_ms);
        self.track_bc.version_effects(effects)
    }

    /// Consume the host wake after the production path has successfully issued L2.
    /// The initial wake is one-shot; only an ineligible short cohort may arm one exact
    /// follow-up token, which is consumed by the later timer before it becomes awake again.
    pub fn consume_track_bc_wake(
        &mut self,
        identity: TrackBCIdentity,
        now_ms: u64,
        arm_follow_up: bool,
    ) -> Vec<SchedulerEffect> {
        let effects = self.track_bc.consume_wake(identity, now_ms, arm_follow_up);
        self.track_bc.version_effects(effects)
    }

    /// A manual lookup echoes the retained debounce identity, including its host-owned
    /// candidate revision. It may retry after the automatic timer budget has elapsed.
    pub fn accepts_manual_l2(&self, id: TrackBCIdentity, now_ms: u64) -> bool {
        let state = &self.track_bc;
        !state.secure
            && state.local_enabled
            && now_ms >= state.last_now_ms
            && state.cohort.as_ref().is_some_and(|c| c.identity == id)
    }

    /// Only an issued manual request or a matching provider failure ends automatic wakes.
    pub fn take_manual_l2_wake(&mut self, id: TrackBCIdentity, now_ms: u64) -> bool {
        if !self.accepts_manual_l2(id, now_ms) {
            return false;
        }
        let state = &mut self.track_bc;
        let Some(cohort) = state.cohort.as_mut() else {
            return false;
        };
        state.last_now_ms = now_ms;
        cohort.started = true;
        cohort.awake = false;
        cohort.wake_token = 0;
        cohort.follow_up_token = None;
        true
    }

    /// 当前 cohort 是否已 awake 且未 started（即宿主应在 wake 成功后提交快照）。
    /// 存在唯一的这种 cohort；不存在则返回 None。
    pub fn track_bc_awaiting_snapshot(&self) -> Option<TrackBCIdentity> {
        let cohort = self.track_bc.cohort.as_ref()?;
        if cohort.awake && !cohort.started {
            Some(cohort.identity)
        } else {
            None
        }
    }

    /// 返回当前 cohort 的创建时间（用于计算停顿时长）
    pub fn track_bc_cohort_created_ms(&self) -> Option<u64> {
        self.track_bc.cohort.as_ref().map(|c| c.created_ms)
    }
}

impl TrackBCState {
    pub(super) fn token(&mut self) -> Option<u64> {
        let token = self.next_token;
        self.next_token = token.checked_add(1)?;
        Some(token)
    }

    fn accepts_event(&self, event: &TrackBCEvent, now: u64) -> bool {
        let clock_ok = event.now_ms == now;
        let monotonic_ok = now >= self.last_now_ms;
        let valid_ok = event.validate().is_ok();
        let host_ok = matches!(event.payload, TrackBCEventPayload::Activate { .. })
            || self.same_host(event.identity);
        let accepted = clock_ok && monotonic_ok && valid_ok && host_ok;
        if !accepted {
            crate::ai_probe!(
                "[probe] accepts_event REJECT kind={} clock_ok={} monotonic_ok={} valid_ok={} host_ok={} event_now={} now={} last_now={} gen={} cur_gen={:?} act={} cur_act={:?} client={} cur_client={:?} local_enabled={} secure={} config_revision={}",
                event.wire_tag(),
                clock_ok,
                monotonic_ok,
                valid_ok,
                host_ok,
                event.now_ms,
                now,
                self.last_now_ms,
                event.identity.generation,
                self.current.map(|c| c.generation),
                event.identity.activation_token,
                self.current.map(|c| c.activation_token),
                event.identity.client_token,
                self.current.map(|c| c.client_token),
                self.local_enabled,
                self.secure,
                self.config_revision,
            );
        }
        accepted
    }

    fn process(&mut self, event: TrackBCEvent, now: u64) -> Vec<SchedulerEffect> {
        if !self.accepts_event(&event, now) {
            return Vec::new();
        }
        self.version_lifecycle(&event.payload);
        // CandidateChanged 是 wake 的快照输入，不自行推进逻辑时间。
        if !matches!(event.payload, TrackBCEventPayload::CandidateChanged(_)) {
            self.last_now_ms = now;
        }
        let mut effects = self.version_context_change(&event.payload);
        effects.extend(self.route(event.identity, event.payload, now));
        effects
    }

    fn same_host(&self, id: TrackBCIdentity) -> bool {
        self.current.is_some_and(|current| {
            current.session_id == id.session_id
                && current.activation_token == id.activation_token
                && current.client_token == id.client_token
        })
    }

    fn route(
        &mut self,
        id: TrackBCIdentity,
        payload: TrackBCEventPayload,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        match payload {
            TrackBCEventPayload::Activate { .. } => self.activate(id),
            TrackBCEventPayload::KeyInput { .. } | TrackBCEventPayload::Delete { .. } => {
                self.input(id, now)
            }
            TrackBCEventPayload::Timer {
                timer_kind,
                deadline_ms,
                timer_token,
            } => self.timer(id, timer_kind, deadline_ms, timer_token, now),
            TrackBCEventPayload::CandidateChanged(change) => self.candidates(id, change, now),
            TrackBCEventPayload::OrderInstall { order, .. } => self.install(id, order, now),
            TrackBCEventPayload::OrderPublished { .. } => self.published(id, now),
            TrackBCEventPayload::Cancel { cancel_kind, .. } => self.cancel_request(id, cancel_kind),
            TrackBCEventPayload::RewritePreview { target } => self.begin_preview(id, target),
            TrackBCEventPayload::RewriteConfirm {
                confirm_nonce,
                confirmed_redacted,
                config_revision,
                ..
            } => self.confirm(id, confirm_nonce, confirmed_redacted, config_revision, now),
            TrackBCEventPayload::ContinuationAccept { anchor, suffix, .. } => {
                self.accept(id, anchor, suffix)
            }
            TrackBCEventPayload::ContinuationDismiss { .. } => self.dismiss(id),
            TrackBCEventPayload::RewriteApply {
                result_revision,
                intent,
                ..
            } => self.apply_rewrite(id, result_revision, intent),
            other => self.lifecycle(id, other, now),
        }
    }

    fn activate(&mut self, id: TrackBCIdentity) -> Vec<SchedulerEffect> {
        let effects = self.invalidate(CancelKind::Deactivate, Reason::Deactivate);
        self.current = Some(base(id));
        self.context.segments.clear();
        self.owned = None;
        effects
    }

    fn invalidate(&mut self, kind: CancelKind, reason: Reason) -> Vec<SchedulerEffect> {
        let mut effects = Vec::new();
        if let Some(pending) = self.pending.take() {
            effects.push(effect(
                pending.identity,
                TrackBCEffectPayload::CancelRequest {
                    cancel_kind: kind,
                    request_id: pending.identity.request_id,
                    cancel: CancelRecord { reason: kind },
                },
            ));
        }
        if let Some((id, _)) = self.ready.as_ref() {
            effects.push(effect(
                *id,
                TrackBCEffectPayload::HideContinuation {
                    reason,
                    anchor_revision: id.anchor_revision,
                },
            ));
        }
        self.retire_version();
        self.ready = None;
        self.v2.clear_publication();
        self.cohort = None;
        self.prepared = None;
        self.installed = None;
        self.preview = None;
        self.rewrite = None;
        self.rewrite_target = None;
        effects
    }

    fn input(&mut self, id: TrackBCIdentity, now: u64) -> Vec<SchedulerEffect> {
        crate::ai_probe!(
            "[probe] input ENTER gen={} cur_gen={:?} local_enabled={} secure={} config_revision={}",
            id.generation,
            self.current.map(|c| c.generation),
            self.local_enabled,
            self.secure,
            self.config_revision,
        );
        if self
            .current
            .is_none_or(|current| id.generation <= current.generation)
        {
            crate::ai_probe!(
                "[probe] input BAIL generation-stale gen={} cur_gen={:?}",
                id.generation,
                self.current.map(|c| c.generation),
            );
            return Vec::new();
        }
        let mut effects = self.invalidate(CancelKind::Generation, Reason::Stale);
        self.current = Some(base(id));
        self.owned = None;
        if self.secure || !self.local_enabled {
            crate::ai_probe!(
                "[probe] input BAIL gate secure={} local_enabled={}",
                self.secure,
                self.local_enabled,
            );
            return effects;
        }
        let (Some(cap), Some(wake)) = (
            now.checked_add(self.cohort_timeout_ms()),
            now.checked_add(self.debounce_ms()),
        ) else {
            return effects;
        };
        let (Some(cohort_id), Some(wake_token)) = (self.token(), self.token()) else {
            return effects;
        };
        let identity = TrackBCIdentity {
            cohort_id,
            ..base(id)
        };
        self.cohort = Some(Cohort {
            identity,
            cap_ms: cap,
            wake_ms: wake,
            wake_token,
            awake: false,
            started: false,
            continued: false,
            snapshot: None,
            anchor: None,
            created_ms: now,
            follow_up_token: None,
        });
        effects.push(effect(
            identity,
            TrackBCEffectPayload::RankWake {
                timer_kind: TimerKind::Debounce,
                deadline_ms: wake,
                timer_token: wake_token,
            },
        ));
        crate::ai_probe!(
            "[probe] input OK -> RankWake wake_ms={} cap_ms={} effects={}",
            wake,
            cap,
            effects.len(),
        );
        effects
    }

    fn consume_wake(
        &mut self,
        id: TrackBCIdentity,
        now: u64,
        arm_follow_up: bool,
    ) -> Vec<SchedulerEffect> {
        if self.secure || !self.local_enabled {
            return Vec::new();
        }
        let Some(cohort) = self.cohort.as_mut() else {
            return Vec::new();
        };
        if !cohort.awake
            || cohort.started
            || base(cohort.identity) != base(id)
            || id.cohort_id != cohort.identity.cohort_id
            || now >= cohort.cap_ms
        {
            return Vec::new();
        }
        cohort.awake = false;
        cohort.started = true;
        if !arm_follow_up {
            return Vec::new();
        }
        let Some(follow_up_deadline) = cohort
            .created_ms
            .checked_add(crate::constants::L2_FOLLOW_UP_WAKE_MS)
        else {
            return Vec::new();
        };
        if follow_up_deadline <= now || follow_up_deadline >= cohort.cap_ms {
            return Vec::new();
        }
        let cohort_id = cohort.identity;
        let Some(follow_up_token) = self.token() else {
            return Vec::new();
        };
        let Some(cohort) = self.cohort.as_mut() else {
            return Vec::new();
        };
        cohort.follow_up_token = Some(follow_up_token);
        vec![effect(
            cohort_id,
            TrackBCEffectPayload::RankWake {
                timer_kind: TimerKind::Debounce,
                deadline_ms: follow_up_deadline,
                timer_token: follow_up_token,
            },
        )]
    }

    fn timer(
        &mut self,
        id: TrackBCIdentity,
        kind: TimerKind,
        deadline: u64,
        token: u64,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if kind == TimerKind::Debounce {
            let Some(cohort) = self.cohort.as_mut() else {
                return Vec::new();
            };
            if base(cohort.identity) != base(id)
                || id.cohort_id != cohort.identity.cohort_id
                || now >= cohort.cap_ms
            {
                return Vec::new();
            }
            if cohort.wake_token == token
                && cohort.wake_ms == deadline
                && !cohort.awake
                && !cohort.started
                && now >= deadline
            {
                cohort.wake_token = 0;
                cohort.awake = true;
                return Vec::new();
            }
            if cohort.follow_up_token == Some(token)
                && deadline
                    == cohort
                        .created_ms
                        .saturating_add(crate::constants::L2_FOLLOW_UP_WAKE_MS)
                && cohort.started
                && !cohort.awake
                && now >= deadline
            {
                cohort.follow_up_token = None;
                cohort.awake = true;
                cohort.started = false;
            }
            return Vec::new();
        }
        if self.pending.as_ref().is_none_or(|p| {
            p.identity != id
                || p.timer_token != token
                || p.deadline_ms != deadline
                || deadline_kind(p.kind) != kind
                || now < deadline
        }) {
            return Vec::new();
        }
        let mut effects = self.cancel_pending(CancelKind::Deadline);
        if kind == TimerKind::RankDeadline {
            effects.extend(self.continue_b(now));
        } else {
            self.cohort = None;
            self.rewrite_target = None;
        }
        effects
    }

    fn cancel_pending(&mut self, kind: CancelKind) -> Vec<SchedulerEffect> {
        self.pending
            .take()
            .map(|p| {
                effect(
                    p.identity,
                    TrackBCEffectPayload::CancelRequest {
                        cancel_kind: kind,
                        request_id: p.identity.request_id,
                        cancel: CancelRecord { reason: kind },
                    },
                )
            })
            .into_iter()
            .collect()
    }

    fn cancel_request(&mut self, id: TrackBCIdentity, kind: CancelKind) -> Vec<SchedulerEffect> {
        if self.pending.as_ref().is_none_or(|p| p.identity != id) {
            return Vec::new();
        }
        self.invalidate(kind, Reason::Stale)
    }

    fn candidates(
        &mut self,
        id: TrackBCIdentity,
        change: CandidateChangedRecord,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if !self.version_context_eligible()
            || (self.v2_enabled() && change.owned_bytes() > crate::constants::V2_VERSION_BYTES)
        {
            return Vec::new();
        }
        let Some(cohort) = self.cohort.as_mut() else {
            return Vec::new();
        };
        if !cohort.awake
            || cohort.started
            || base(cohort.identity) != base(id)
            || id.cohort_id != cohort.identity.cohort_id
            || now >= cohort.cap_ms
        {
            return Vec::new();
        }
        cohort.started = true;
        cohort.anchor = change.anchor;
        cohort.snapshot = change.snapshot;
        let Some(snapshot) = cohort.snapshot.clone() else {
            return self.continue_b(now);
        };
        let stamp = cohort.identity;
        let cap = cohort.cap_ms;
        let Some(pending) = self.register(stamp, TrackBCKind::Rank, now, cap) else {
            return Vec::new();
        };
        let request = RankProviderRequest {
            snapshot,
            context: self.context.clone(),
        };
        let output = effect(
            pending.identity,
            TrackBCEffectPayload::RankRequest {
                track: 2,
                request_id: pending.identity.request_id,
                request,
            },
        );
        self.issue(pending, output)
    }

    fn register(
        &mut self,
        stamp: TrackBCIdentity,
        kind: TrackBCKind,
        now: u64,
        cap: u64,
    ) -> Option<Pending> {
        if self.pending.is_some() || self.secure || now >= cap {
            return None;
        }
        let timeout = if kind == TrackBCKind::Rewrite {
            TRACK_BC_REWRITE_TIMEOUT_MS
        } else {
            self.request_timeout_ms()
        };
        let deadline_ms = now.checked_add(timeout)?.min(cap);
        let identity = TrackBCIdentity {
            request_id: self.token()?,
            ..stamp
        };
        identity.validate_request(kind).ok()?;
        Some(Pending {
            identity,
            kind,
            deadline_ms,
            timer_token: self.token()?,
        })
    }

    /// 当前 L2 模式是否为 Cloud（未推送 V2 配置时按 Local 预算）。
    fn is_cloud_mode(&self) -> bool {
        self.v2
            .config
            .as_ref()
            .is_some_and(|c| c.mode == L2ProviderMode::Cloud)
    }

    /// 击键后到发请求的防抖：Cloud 每次请求有真实成本，防抖更长。
    fn debounce_ms(&self) -> u64 {
        if self.is_cloud_mode() {
            L2_CLOUD_DEBOUNCE_MS
        } else {
            DEFAULT_TRACK_B_DEBOUNCE_MS
        }
    }

    /// rank / continuation 单次时限：Cloud 与 Local 预算不同。
    fn request_timeout_ms(&self) -> u64 {
        if self.is_cloud_mode() {
            TRACK_BC_CLOUD_REQUEST_TIMEOUT_MS
        } else {
            TRACK_BC_REQUEST_TIMEOUT_MS
        }
    }

    /// cohort 上限：Cloud 与 Local 预算不同。
    fn cohort_timeout_ms(&self) -> u64 {
        if self.is_cloud_mode() {
            TRACK_BC_CLOUD_COHORT_TIMEOUT_MS
        } else {
            TRACK_BC_COHORT_TIMEOUT_MS
        }
    }

    fn issue(&mut self, pending: Pending, output: SchedulerEffect) -> Vec<SchedulerEffect> {
        let wake = effect(
            pending.identity,
            TrackBCEffectPayload::RankWake {
                timer_kind: deadline_kind(pending.kind),
                deadline_ms: pending.deadline_ms,
                timer_token: pending.timer_token,
            },
        );
        self.pending = Some(pending);
        vec![output, wake]
    }

    pub(super) fn continue_b(&mut self, now: u64) -> Vec<SchedulerEffect> {
        if !self.version_context_eligible()
            || !self.continuation_enabled
            || !self.local_enabled
            || self.secure
            || self.prepared.is_some()
            || self.installed.is_some()
        {
            return Vec::new();
        }
        let Some(cohort) = self.cohort.as_mut() else {
            return Vec::new();
        };
        if cohort.continued || now >= cohort.cap_ms {
            return Vec::new();
        }
        cohort.continued = true;
        let Some(anchor) = cohort.anchor.clone() else {
            return Vec::new();
        };
        let stamp = cohort.identity;
        let cap = cohort.cap_ms;
        let Some(pending) = self.register(stamp, TrackBCKind::Continuation, now, cap) else {
            return Vec::new();
        };
        let request = ContinuationProviderRequest {
            anchor,
            context: self.context.clone(),
        };
        let output = effect(
            pending.identity,
            TrackBCEffectPayload::ContinuationRequest {
                track: 2,
                request_id: pending.identity.request_id,
                request,
            },
        );
        self.issue(pending, output)
    }

    fn install(
        &mut self,
        id: TrackBCIdentity,
        order: CandidateOrder,
        _now: u64,
    ) -> Vec<SchedulerEffect> {
        let Some((prepared_id, prepared)) = self.prepared.take() else {
            return Vec::new();
        };
        if prepared_id != id || prepared != order {
            self.prepared = Some((prepared_id, prepared));
            return Vec::new();
        }
        let Some(publication_revision) = id.publication_revision.checked_add(1) else {
            return Vec::new();
        };
        let installed_id = TrackBCIdentity {
            publication_revision,
            ..id
        };
        let receipt = InstallReceipt {
            prepared_request_id: id.request_id,
            publication_revision,
            frame_generation: id.frame_generation,
        };
        self.installed = Some(installed_id);
        if let Some(cohort) = self.cohort.as_mut() {
            cohort.identity.publication_revision = publication_revision;
            // 已安装 order 的首选即当前发布锚点；续写只锚定它。
            cohort.anchor = order.anchor.clone();
        }
        vec![effect(
            installed_id,
            TrackBCEffectPayload::RankInstalled {
                order_count: order.ids.len() as u32,
                publication_revision,
                receipt,
            },
        )]
    }

    fn published(&mut self, id: TrackBCIdentity, now: u64) -> Vec<SchedulerEffect> {
        if self.installed != Some(id) {
            return Vec::new();
        }
        self.installed = None;
        self.continue_b(now)
    }

    fn begin_preview(
        &mut self,
        id: TrackBCIdentity,
        mut target: CPreviewTarget,
    ) -> Vec<SchedulerEffect> {
        if target.validate().is_err() || self.secure || !self.local_enabled {
            return Vec::new();
        }
        let mut effects = self.invalidate(CancelKind::Config, Reason::Config);
        let (Some(transaction_id), Some(confirm_nonce)) = (self.token(), self.token()) else {
            return effects;
        };
        target.confirm_nonce = confirm_nonce;
        let preview_id = TrackBCIdentity {
            transaction_id,
            ..base(id)
        };
        self.preview = Some((preview_id, target.clone()));
        effects.push(effect(
            preview_id,
            TrackBCEffectPayload::RewritePreview {
                transaction_id,
                target,
            },
        ));
        effects
    }

    fn confirm(
        &mut self,
        id: TrackBCIdentity,
        nonce: u64,
        redacted: String,
        revision: u64,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        let Some((preview_id, target)) = self.preview.take() else {
            return Vec::new();
        };
        if preview_id.transaction_id != id.transaction_id
            || preview_id
                != (TrackBCIdentity {
                    transaction_id: id.transaction_id,
                    ..base(id)
                })
            || target.confirm_nonce != nonce
            || target.config_revision != revision
            || target.redacted != redacted
        {
            self.preview = Some((preview_id, target));
            return Vec::new();
        }
        self.rewrite_target = Some(target.clone());
        let Some(pending) = self.register(preview_id, TrackBCKind::Rewrite, now, u64::MAX) else {
            return Vec::new();
        };
        let send = RewriteSend {
            system: TRACK_BC_REWRITE_SYSTEM.into(),
            redacted,
            config_revision: revision,
        };
        let output = effect(
            pending.identity,
            TrackBCEffectPayload::RewriteRequest {
                transaction_id: pending.identity.transaction_id,
                send,
            },
        );
        self.issue(pending, output)
    }

    fn accept(
        &mut self,
        id: TrackBCIdentity,
        anchor: FullSpanAnchor,
        suffix: String,
    ) -> Vec<SchedulerEffect> {
        let Some((ready_id, continuation)) = self.ready.take() else {
            return Vec::new();
        };
        if ready_id != id || continuation.anchor != anchor || continuation.suffix != suffix {
            self.ready = Some((ready_id, continuation));
            return Vec::new();
        }
        let apply = ContinuationApply {
            anchor,
            suffix,
            continuation_nonce: ready_id.apply_nonce,
        };
        vec![effect(
            ready_id,
            TrackBCEffectPayload::ApplyDecision {
                publication_mode: PublicationMode::Continuation,
                consumed_nonce: ready_id.apply_nonce,
                payload: ApplyDecision::Continuation(apply),
            },
        )]
    }

    fn dismiss(&mut self, id: TrackBCIdentity) -> Vec<SchedulerEffect> {
        if self
            .ready
            .as_ref()
            .is_some_and(|(ready_id, _)| *ready_id == id)
        {
            self.ready = None;
        }
        Vec::new()
    }

    fn apply_rewrite(
        &mut self,
        id: TrackBCIdentity,
        result_revision: u64,
        intent: OrderIntent,
    ) -> Vec<SchedulerEffect> {
        let Some((rewrite_id, preview)) = self.rewrite.take() else {
            return Vec::new();
        };
        if rewrite_id != id || preview.result_revision != result_revision {
            self.rewrite = Some((rewrite_id, preview));
            return Vec::new();
        }
        let Some(target) = self.rewrite_target.take() else {
            return Vec::new();
        };
        // Lead 假设：拒绝上屏也消费 nonce；复制永不授权文档写入。
        let apply_mode = match (intent, preview.apply_mode) {
            (OrderIntent::Apply, RewriteApplyMode::CopyOnly) => return Vec::new(),
            (OrderIntent::Apply, RewriteApplyMode::OwnedApply) => RewriteApplyMode::OwnedApply,
            (OrderIntent::Copy, _) => RewriteApplyMode::CopyOnly,
        };
        let permit = ApplyPermit {
            result: preview.result,
            selected_range: target.selected_range,
            proof: target.proof,
            result_revision,
            apply_nonce: rewrite_id.apply_nonce,
            apply_mode,
        };
        vec![effect(
            rewrite_id,
            TrackBCEffectPayload::ApplyDecision {
                publication_mode: PublicationMode::Rewrite,
                consumed_nonce: rewrite_id.apply_nonce,
                payload: ApplyDecision::Rewrite(permit),
            },
        )]
    }

    fn configure(&mut self, payload: TrackBCEventPayload) -> Vec<SchedulerEffect> {
        if let TrackBCEventPayload::ConfigChanged {
            config_revision,
            provider_capability_revision,
            local_enabled,
            continuation_enabled,
            cloud_policy,
        } = payload
        {
            let old_policy = self.cloud_policy;
            self.config_revision = config_revision;
            self.capability_revision = provider_capability_revision;
            self.local_enabled = local_enabled;
            self.continuation_enabled = continuation_enabled;
            self.cloud_policy = cloud_policy;
            // 策略改变撤销在途请求（例如 Cloud → Local 切换）。
            if old_policy != cloud_policy {
                return self.invalidate(CancelKind::Config, Reason::Stale);
            }
        }
        Vec::new()
    }

    fn lifecycle(
        &mut self,
        id: TrackBCIdentity,
        payload: TrackBCEventPayload,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        match payload {
            config @ TrackBCEventPayload::ConfigChanged { .. } => self.configure(config),
            TrackBCEventPayload::ContextChanged { context, .. } => {
                self.context = context;
                Vec::new()
            }
            TrackBCEventPayload::SecureChanged { secure } => {
                self.secure = secure;
                if secure {
                    self.invalidate(CancelKind::Secure, Reason::Secure)
                } else {
                    Vec::new()
                }
            }
            TrackBCEventPayload::Reset { reason } => self.invalidate(CancelKind::User, reason),
            TrackBCEventPayload::Deactivate { .. } => {
                let effects = self.invalidate(CancelKind::Deactivate, Reason::Deactivate);
                self.current = None;
                effects
            }
            TrackBCEventPayload::L1Commit { proof, .. } => {
                self.owned = proof.map(|proof| (id, proof));
                Vec::new()
            }
            TrackBCEventPayload::UserNavigate { .. } => {
                self.invalidate(CancelKind::Generation, Reason::Stale)
            }
            _ => {
                let _ = now;
                Vec::new()
            }
        }
    }
}

fn deadline_kind(kind: TrackBCKind) -> TimerKind {
    match kind {
        TrackBCKind::Rank => TimerKind::RankDeadline,
        TrackBCKind::Continuation => TimerKind::ContDeadline,
        TrackBCKind::Rewrite => TimerKind::CDeadline,
    }
}
