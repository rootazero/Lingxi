//! V2 仅包装既有 B/C 调度状态；不引入 Engine、时钟或第二套请求配额。
#[path = "track_bc_retired.rs"]
mod retired;
use super::{AiRuntime, TrackBCState};
use crate::track_bc::*;
use crate::{
    CandidateChangedV2, ContinuationRequestV2, KeyboardCorrectionProposal, KeyboardWitness,
    L2ConfigV2, L2ProviderMode, RankPreparedV2, RankRequestV2, RequestConfigV2, SchedulerEffect,
    TrackBEffectV2, TrackBEventV2,
};

#[derive(Debug, Default)]
pub(super) struct VersionedState {
    pub(super) config: Option<L2ConfigV2>,
    retired: Option<retired::RetiredVersion>,
    witness: Option<KeyboardWitness>,
    own_context: bool,
    corrections: Vec<KeyboardCorrectionProposal>,
    prepared: Option<(TrackBCIdentity, RankPreparedV2)>,
    effects: Vec<(TrackBCIdentity, TrackBEffectV2)>,
}
impl VersionedState {
    pub(super) fn clear_publication(&mut self) {
        self.witness = None;
        self.corrections.clear();
        self.prepared = None;
        self.effects.clear();
    }
    fn request_config(&self) -> Option<RequestConfigV2> {
        let config = self.config.as_ref()?;
        Some(RequestConfigV2 {
            mode: config.mode,
            config_revision: config.config_revision,
            capability_revision: config.capability_revision,
            local_model_identity: config.local_model_identity.clone(),
        })
    }
}
impl AiRuntime {
    /// V2 宿主事件；沿用旧 runtime 的目标身份及注入时间闸门。
    pub fn process_track_b_v2(
        &mut self,
        id: TrackBCIdentity,
        payload: TrackBEventV2,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        if id.validate().is_err()
            || payload.validate().is_err()
            || !self.track_bc.same_host(id)
            || now < self.track_bc.last_now_ms
        {
            crate::ai_probe!(
                "[probe] process_track_b_v2 REJECT id_valid={} payload_valid={} same_host={} monotonic={} now={} last_now={}",
                id.validate().is_ok(),
                payload.validate().is_ok(),
                self.track_bc.same_host(id),
                now >= self.track_bc.last_now_ms,
                now,
                self.track_bc.last_now_ms,
            );
            return Vec::new();
        }
        let mut l3_effects = if matches!(&payload, TrackBEventV2::ConfigChanged(c) if self.track_bc.v2.config.as_ref() != Some(c))
        {
            self.invalidate_l3_auto()
        } else {
            vec![]
        };
        self.track_bc.last_now_ms = now;
        self.track_bc.maintain_version();
        let effects = match payload {
            TrackBEventV2::ConfigChanged(config) => self.track_bc.configure_v2(config),
            TrackBEventV2::CandidateChanged(change) => self.track_bc.candidates_v2(id, change, now),
            // Engine 安装和选择归 host；不能在纯调度层接收未经核验的 token。
            _ => Vec::new(),
        };
        l3_effects.extend(self.track_bc.version_effects(effects));
        l3_effects
    }
    /// 提取拥有型 V2 effects；host 统一写入现有 borrowed batch。
    pub fn take_track_b_v2_effects(&mut self) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
        std::mem::take(&mut self.track_bc.v2.effects)
    }
    pub fn track_b_v2_config(&self) -> Option<&L2ConfigV2> {
        self.track_bc.v2.config.as_ref()
    }
    /// 只读预检；预览与最终安装都不能提前消费 prepared。
    pub fn track_b_v2_prepared(
        &self,
        id: TrackBCIdentity,
        install: &crate::OrderInstallV2,
        now: u64,
    ) -> bool {
        install.validate().is_ok()
            && now >= self.track_bc.last_now_ms
            && self.track_bc.same_host(id)
            && self
                .track_bc
                .cohort
                .as_ref()
                .is_some_and(|c| now < c.cap_ms)
            && id.request_id == install.prepared_request_id
            && id.publication_revision == install.prepared_publication_revision
            && id.publication_revision.checked_add(1).is_some()
            && self
                .track_bc
                .v2
                .prepared
                .as_ref()
                .is_some_and(|(stamp, p)| *stamp == id && p == &install.prepared)
            && self
                .track_bc
                .prepared
                .as_ref()
                .is_some_and(|(stamp, p)| *stamp == id && p == &install.prepared.order)
    }
}
impl AiRuntime {
    /// 宿主专用安装临界区：借用阻止重入；prepare 的错误保留原 prepared/view。
    /// 闭包必须在返回 Ok 前完成所有可失败工作；Ok 后仅有无分配的状态移动。
    pub fn with_track_b_v2_install<T, E>(
        &mut self,
        id: TrackBCIdentity,
        install: &crate::OrderInstallV2,
        now: u64,
        prepare: impl FnOnce() -> Result<T, E>,
    ) -> Option<Result<T, E>> {
        let event = TrackBCEvent {
            identity: id,
            now_ms: now,
            flags: 0,
            payload: TrackBCEventPayload::OrderInstall {
                order: install.prepared.order.clone(),
                prepared_request_id: install.prepared_request_id,
                prepared_publication_revision: install.prepared_publication_revision,
            },
        };
        if !self.track_b_v2_prepared(id, install, now) || !self.accepts_track_bc_event(&event, now)
        {
            return None;
        }
        let publication_revision = id.publication_revision.checked_add(1)?;
        let anchor = install.prepared.order.anchor.clone();
        Some(prepare().inspect(|_| {
            let state = &mut self.track_bc;
            state.last_now_ms = now;
            state.prepared = None;
            state.v2.prepared = None;
            state.installed = Some(TrackBCIdentity {
                publication_revision,
                ..id
            });
            if let Some(cohort) = state.cohort.as_mut() {
                cohort.identity.publication_revision = publication_revision;
                cohort.anchor = anchor;
            }
        }))
    }
}

impl TrackBCState {
    fn configure_v2(&mut self, config: L2ConfigV2) -> Vec<SchedulerEffect> {
        if self.v2.config.as_ref() == Some(&config) {
            crate::ai_probe!(
                "[probe] configure_v2 SKIP identical revision={} capability={}",
                config.config_revision,
                config.capability_revision,
            );
            return Vec::new();
        }
        let old_revision = self.v2.config.as_ref().map(|c| c.config_revision);
        let old_capability = self.v2.config.as_ref().map(|c| c.capability_revision);
        let mut effects = self.invalidate(CancelKind::Config, Reason::Config);
        let monotonic = self.v2.config.as_ref().is_none_or(|old| {
            config.config_revision > old.config_revision
                && config.capability_revision >= old.capability_revision
        });
        let enabled = monotonic
            && config.ai_enabled
            && config.config_revision < u64::MAX
            && config.capability_revision < u64::MAX
            && match config.mode {
                L2ProviderMode::Local => true,
                L2ProviderMode::Cloud => {
                    config.cloud_ready
                        && config.consent_revision > 0
                        && config.cloud_policy != CloudPolicy::Disabled.wire_value()
                }
            };
        self.local_enabled = enabled;
        self.continuation_enabled = enabled && config.continuation_enabled;
        self.config_revision = config.config_revision;
        self.capability_revision = config.capability_revision;
        self.cloud_policy =
            CloudPolicy::from_wire(config.cloud_policy).unwrap_or(CloudPolicy::Disabled);
        self.v2.config = Some(config);
        crate::ai_probe!(
            "[probe] configure_v2 APPLY monotonic={} enabled={} ai_enabled={} mode={:?} cloud_ready={} consent_revision={} cloud_policy={} old_revision={:?} old_capability={:?} new_revision={} new_capability={} local_enabled={} continuation_enabled={}",
            monotonic,
            enabled,
            self.v2.config.as_ref().is_some_and(|c| c.ai_enabled),
            self.v2.config.as_ref().map(|c| c.mode),
            self.v2.config.as_ref().is_some_and(|c| c.cloud_ready),
            self.v2
                .config
                .as_ref()
                .map(|c| c.consent_revision)
                .unwrap_or(0),
            self.v2.config.as_ref().map(|c| c.cloud_policy).unwrap_or(0),
            old_revision,
            old_capability,
            self.config_revision,
            self.capability_revision,
            self.local_enabled,
            self.continuation_enabled,
        );
        // 已经过时的配置只能关闭，不能重新启动请求。
        if !monotonic {
            effects.extend(self.invalidate(CancelKind::Config, Reason::Config));
        }
        effects
    }
    fn candidates_v2(
        &mut self,
        id: TrackBCIdentity,
        change: CandidateChangedV2,
        now: u64,
    ) -> Vec<SchedulerEffect> {
        let valid = self
            .cohort
            .as_ref()
            .is_some_and(|c| c.awake && !c.started && c.identity == id && now < c.cap_ms);
        if !valid {
            return Vec::new();
        }
        if change.change.owned_bytes() > crate::constants::V2_VERSION_BYTES {
            return Vec::new();
        }
        self.v2.witness = change.witness;
        // 键入 witness 只证明组字，不能替代宿主 selection/readback/commit proof。
        if !self.v2.own_context || !self.local_enabled || self.secure {
            if let Some(c) = self.cohort.as_mut() {
                c.started = true;
                c.continued = true;
            }
            return Vec::new();
        }
        self.candidates(id, change.change, now)
    }
    pub(super) fn version_lifecycle(&mut self, payload: &TrackBCEventPayload) {
        if self.v2.config.is_none() {
            return;
        }
        if matches!(
            payload,
            TrackBCEventPayload::Timer { .. } | TrackBCEventPayload::ConfigChanged { .. }
        ) {
            self.maintain_version();
        }
        match payload {
            TrackBCEventPayload::Activate { .. }
            | TrackBCEventPayload::Deactivate { .. }
            | TrackBCEventPayload::Reset { .. }
            | TrackBCEventPayload::SecureChanged { secure: true }
            | TrackBCEventPayload::UserNavigate { .. } => self.v2.own_context = false,
            TrackBCEventPayload::ContextChanged { context, .. } if context.segments.is_empty() => {
                self.v2.own_context = false;
            }
            TrackBCEventPayload::L1Commit {
                kind,
                outcome,
                proof,
                ..
            } => {
                self.v2.own_context = *kind == CommitKind::OwnCommit
                    && *outcome == CommitOutcome::Success
                    && proof
                        .as_ref()
                        .is_some_and(|p| p.validate().is_ok() && !p.original.is_empty());
            }
            _ => {}
        }
    }
    pub(in crate::runtime) fn v2_enabled(&self) -> bool {
        self.v2.config.is_some()
    }
    pub(in crate::runtime) fn v2_last_now(&self) -> u64 {
        self.last_now_ms
    }
    pub(in crate::runtime) fn record_v2_now(&mut self, now: u64) {
        if self.v2_enabled() {
            self.last_now_ms = now;
        }
    }
    pub(in crate::runtime) fn version_context_eligible(&self) -> bool {
        self.v2.config.is_none() || self.v2.own_context
    }
    pub(super) fn version_context_change(
        &mut self,
        payload: &TrackBCEventPayload,
    ) -> Vec<SchedulerEffect> {
        if self.v2.config.is_some() && matches!(payload, TrackBCEventPayload::ContextChanged { .. })
        {
            return self.invalidate(CancelKind::Generation, Reason::Stale);
        }
        Vec::new()
    }
    pub(super) fn normalize_v2_result(
        &mut self,
        mut result: TrackBCProviderResult,
        now: u64,
    ) -> TrackBCProviderResult {
        if self.v2.config.is_none()
            || result.validate().is_err()
            || now < self.last_now_ms
            || !self.pending.as_ref().is_some_and(|p| {
                p.identity == result.identity && p.kind == TrackBCKind::Rank && now < p.deadline_ms
            })
            || self.cohort.as_ref().is_none_or(|c| now >= c.cap_ms)
        {
            return result;
        }
        let Some(crate::TrackBCProviderOutput::SuccessRankWithCorrections(value)) = &result.output
        else {
            return result;
        };
        let frozen = self
            .cohort
            .as_ref()
            .and_then(|c| c.snapshot.as_ref())
            .map(|s| s.candidates.iter().map(|c| c.stable_id).collect::<Vec<_>>());
        let Some(ids) = frozen.and_then(|f| value.normalized_rank(&f).ok()) else {
            return result;
        };
        self.v2.corrections = value
            .corrections
            .iter()
            .filter(|p| {
                p.validate().is_ok()
                    && self
                        .v2
                        .witness
                        .as_ref()
                        .is_some_and(|w| p.original_keys == w.original_keys)
            })
            .cloned()
            .collect();
        result.output = Some(crate::TrackBCProviderOutput::SuccessRank { order: ids });
        result
    }
    pub(super) fn version_effects(
        &mut self,
        effects: Vec<SchedulerEffect>,
    ) -> Vec<SchedulerEffect> {
        let Some(config) = self.v2.request_config() else {
            return effects;
        };
        let mut legacy = Vec::new();
        for effect in effects {
            let SchedulerEffect::TrackBC(e) = &effect else {
                legacy.push(effect);
                continue;
            };
            let next = match &e.payload {
                TrackBCEffectPayload::RankRequest { request, .. } => {
                    Some(TrackBEffectV2::RankRequest(RankRequestV2 {
                        request: request.clone(),
                        config: config.clone(),
                        witness: self.v2.witness.clone(),
                    }))
                }
                TrackBCEffectPayload::ContinuationRequest { request, .. } => {
                    Some(TrackBEffectV2::ContinuationRequest(ContinuationRequestV2 {
                        request: request.clone(),
                        config: config.clone(),
                    }))
                }
                TrackBCEffectPayload::RankPrepared { order, .. } => {
                    let prepared = RankPreparedV2 {
                        order: order.clone(),
                        corrections: std::mem::take(&mut self.v2.corrections),
                    };
                    self.v2.prepared = Some((e.identity, prepared.clone()));
                    Some(TrackBEffectV2::RankPrepared(prepared))
                }
                _ => None,
            };
            if let Some(next) = next {
                self.v2.effects.push((e.identity, next));
            } else {
                legacy.push(effect);
            }
        }
        legacy
    }
}
