//! Track B/C 的纯领域合同；不执行调度、网络或平台写回。
pub use crate::candidate::{
    Candidate, CandidateChanged, CandidateChangedRecord, CandidateKind, CandidateOrder,
    FullSnapshot, FullSpanAnchor, TrackCandidate, Utf16Span,
};
use crate::constants::*;
pub use crate::keyboard_correction::{merge_calibrated_display_order, merge_display_order};
use crate::transaction::valid_c_text;
pub use crate::transaction::{
    ApplyPermit, CPreviewTarget, CommitProof, ContinuationApply, ContinuationRecord,
    RewritePreviewResult, RewriteSend,
};
pub use crate::types::{
    ApplyDecision, CancelKind, CloudPolicy, CommitKind, CommitOutcome, ContextRecord,
    ContextSegment, ContinuationProviderRequest, DropReason, InstallReceipt, KeyMutationKind,
    NavKind, OrderIntent, ProofSource, PublicationMode, RankProviderRequest, Reason,
    RewriteApplyMode, TimerKind, TrackBCError, TrackBCErrorCode, TrackBCIdentity, TrackBCKind,
    TrackBCPhysicalStatus, TrackBCProviderOutput, TrackBCProviderResult,
};
use crate::types::{
    continuation_identity, idle_identity, request_identity, require, rewrite_identity,
    timer_identity,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackBCEventPayload {
    KeyInput {
        key: KeyMutationKind,
        metadata_generation: u64,
    },
    Delete {
        count: u32,
    },
    L1Commit {
        kind: CommitKind,
        outcome: CommitOutcome,
        segment_id: u64,
        proof: Option<CommitProof>,
    },
    UserNavigate {
        display_index: u32,
        stable_id: Option<u64>,
        navigation_kind: NavKind,
    },
    CandidateChanged(CandidateChangedRecord),
    ContextChanged {
        context_revision: u64,
        context: ContextRecord,
    },
    Timer {
        timer_kind: TimerKind,
        deadline_ms: u64,
        timer_token: u64,
    },
    OrderInstall {
        order: CandidateOrder,
        prepared_request_id: u64,
        prepared_publication_revision: u64,
    },
    Activate {
        activation_token: u64,
        client_token: u64,
        session_id: u64,
    },
    Deactivate {
        activation_token: u64,
        reason: Reason,
    },
    SecureChanged {
        secure: bool,
    },
    ConfigChanged {
        config_revision: u64,
        provider_capability_revision: u64,
        local_enabled: bool,
        continuation_enabled: bool,
        cloud_policy: CloudPolicy,
    },
    Cancel {
        request_id: u64,
        cancel_kind: CancelKind,
    },
    RewritePreview {
        target: CPreviewTarget,
    },
    RewriteConfirm {
        transaction_id: u64,
        confirm_nonce: u64,
        confirmed_redacted: String,
        config_revision: u64,
    },
    RewriteApply {
        transaction_id: u64,
        apply_nonce: u64,
        result_revision: u64,
        intent: OrderIntent,
    },
    ContinuationAccept {
        continuation_nonce: u64,
        anchor: FullSpanAnchor,
        suffix: String,
    },
    ContinuationDismiss {
        continuation_nonce: u64,
    },
    Reset {
        reason: Reason,
    },
    OrderPublished {
        prepared_request_id: u64,
        publication_revision: u64,
        frame_generation: u64,
        geometry_revision: u64,
    },
}

impl TrackBCEventPayload {
    pub const fn wire_tag(&self) -> u32 {
        match self {
            Self::KeyInput { .. } => 1,
            Self::Delete { .. } => 2,
            Self::L1Commit { .. } => 3,
            Self::UserNavigate { .. } => 4,
            Self::CandidateChanged(_) => 5,
            Self::ContextChanged { .. } => 6,
            Self::Timer { .. } => 7,
            Self::OrderInstall { .. } => 8,
            Self::Activate { .. } => 9,
            Self::Deactivate { .. } => 10,
            Self::SecureChanged { .. } => 11,
            Self::ConfigChanged { .. } => 12,
            Self::Cancel { .. } => 13,
            Self::RewritePreview { .. } => 14,
            Self::RewriteConfirm { .. } => 15,
            Self::RewriteApply { .. } => 16,
            Self::ContinuationAccept { .. } => 17,
            Self::ContinuationDismiss { .. } => 18,
            Self::Reset { .. } => 19,
            Self::OrderPublished { .. } => 20,
        }
    }
}

/// Refusals at the Core-owned input admission boundary. Empty effects are not a refusal.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrackBCInputError {
    Invalid,
    Stale,
    Exhausted,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackBCEvent {
    pub identity: TrackBCIdentity,
    pub now_ms: u64,
    pub flags: u32,
    pub payload: TrackBCEventPayload,
}
impl TrackBCEvent {
    pub const fn wire_tag(&self) -> u32 {
        self.payload.wire_tag()
    }

    /// retained stamp 由本地 registry 提供；不推进行为或消费 nonce。
    pub fn validate_retained(&self, stamp: TrackBCIdentity) -> Result<(), TrackBCError> {
        require(self.identity == stamp, TrackBCError::Identity)?;
        self.validate()
    }

    pub fn validate_reserved(&self, reserved0: u64, reserved1: u64) -> Result<(), TrackBCError> {
        require(reserved0 == 0 && reserved1 == 0, TrackBCError::Field)?;
        self.validate()
    }

    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.identity.validate()?;
        require(self.flags == 0, TrackBCError::Flags)?;
        self.validate_payload()
    }

    fn validate_payload(&self) -> Result<(), TrackBCError> {
        let id = self.identity;
        match &self.payload {
            TrackBCEventPayload::KeyInput {
                metadata_generation,
                ..
            } => {
                require(
                    *metadata_generation == id.generation,
                    TrackBCError::Identity,
                )?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::Delete { count } => {
                require((1..=MAX_DELETE_COUNT).contains(count), TrackBCError::Field)?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::L1Commit {
                kind,
                outcome,
                segment_id,
                proof,
            } => {
                require(*segment_id != 0, TrackBCError::Proof)?;
                match (outcome, proof) {
                    (CommitOutcome::Success, Some(proof)) => {
                        proof.validate()?;
                        require(proof.segment_id == *segment_id, TrackBCError::Proof)?;
                    }
                    (
                        CommitOutcome::Success | CommitOutcome::Failure | CommitOutcome::Unknown,
                        None,
                    ) => {}
                    (CommitOutcome::Failure | CommitOutcome::Unknown, Some(_)) => {
                        return Err(TrackBCError::Proof);
                    }
                }
                match kind {
                    CommitKind::OwnCommit => idle_identity(id)?,
                    CommitKind::ContinuationPublication => {
                        continuation_identity(id, id.apply_nonce)?
                    }
                    CommitKind::CPublication => {
                        rewrite_identity(id, id.transaction_id, id.apply_nonce)?
                    }
                }
            }
            TrackBCEventPayload::UserNavigate { stable_id, .. } => {
                require(
                    !stable_id.is_some_and(|value| value == 0),
                    TrackBCError::Field,
                )?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::CandidateChanged(change) => {
                change.validate()?;
                require(
                    id.candidate_revision == change.candidate_revision,
                    TrackBCError::Identity,
                )?;
                require(
                    id.transaction_id == 0 && id.apply_nonce == 0,
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEventPayload::ContextChanged {
                context_revision,
                context,
            } => {
                require(
                    *context_revision != 0 && *context_revision == id.context_revision,
                    TrackBCError::Identity,
                )?;
                context.validate()?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::Timer {
                timer_kind,
                deadline_ms,
                timer_token,
            } => {
                require(*timer_token != 0, TrackBCError::Nonce)?;
                // 迟到 Timer 合法；是否登记、单调和到期由 T2 状态机检查。
                require(self.now_ms >= *deadline_ms, TrackBCError::Field)?;
                timer_identity(id, *timer_kind)?;
            }
            TrackBCEventPayload::OrderInstall {
                order,
                prepared_request_id,
                prepared_publication_revision,
            } => {
                id.validate_request(TrackBCKind::Rank)?;
                order.validate()?;
                require(
                    *prepared_request_id == id.request_id
                        && *prepared_publication_revision != 0
                        && *prepared_publication_revision == id.publication_revision,
                    TrackBCError::Identity,
                )?;
                prepared_publication_revision
                    .checked_add(1)
                    .ok_or(TrackBCError::Field)?;
            }
            TrackBCEventPayload::Activate {
                activation_token,
                client_token,
                session_id,
            } => {
                require(
                    *activation_token == id.activation_token
                        && *client_token == id.client_token
                        && *session_id == id.session_id,
                    TrackBCError::Identity,
                )?;
                require(
                    id.request_id == 0 && id.cohort_id == 0,
                    TrackBCError::Identity,
                )?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::Deactivate {
                activation_token, ..
            } => {
                require(
                    *activation_token == id.activation_token,
                    TrackBCError::Identity,
                )?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::SecureChanged { .. } => idle_identity(id)?,
            TrackBCEventPayload::ConfigChanged {
                config_revision,
                provider_capability_revision,
                ..
            } => {
                require(
                    *config_revision != 0 && *provider_capability_revision != 0,
                    TrackBCError::Field,
                )?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::Cancel { request_id, .. } => {
                require(
                    *request_id != 0 && *request_id == id.request_id,
                    TrackBCError::Identity,
                )?;
                request_identity(id)?;
            }
            TrackBCEventPayload::RewritePreview { target } => {
                target.validate()?;
                require(target.confirm_nonce == 0, TrackBCError::Nonce)?;
                idle_identity(id)?;
            }
            TrackBCEventPayload::RewriteConfirm {
                transaction_id,
                confirm_nonce,
                confirmed_redacted,
                config_revision,
            } => {
                rewrite_identity(id, *transaction_id, 0)?;
                require(*confirm_nonce != 0, TrackBCError::Nonce)?;
                require(
                    *config_revision != 0 && valid_c_text(confirmed_redacted),
                    TrackBCError::Field,
                )?;
            }
            TrackBCEventPayload::RewriteApply {
                transaction_id,
                apply_nonce,
                result_revision,
                ..
            } => {
                rewrite_identity(id, *transaction_id, *apply_nonce)?;
                require(
                    *apply_nonce != 0 && *result_revision != 0,
                    TrackBCError::Nonce,
                )?;
            }
            TrackBCEventPayload::ContinuationAccept {
                continuation_nonce,
                anchor,
                suffix,
            } => {
                continuation_identity(id, *continuation_nonce)?;
                anchor.validate()?;
                require(suffix.len() <= MAX_CONTINUATION_BYTES, TrackBCError::Budget)?;
            }
            TrackBCEventPayload::ContinuationDismiss { continuation_nonce } => {
                continuation_identity(id, *continuation_nonce)?
            }
            // A provider refusal may echo an issued L2 request. The host checks the
            // complete identity before allowing it to retire that single request.
            TrackBCEventPayload::Reset {
                reason: Reason::ProviderFailure,
            } if id.request_id != 0 => {
                require(
                    id.cohort_id != 0 && id.transaction_id == 0 && id.apply_nonce == 0,
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEventPayload::Reset { .. } => idle_identity(id)?,
            TrackBCEventPayload::OrderPublished {
                prepared_request_id,
                publication_revision,
                frame_generation,
                geometry_revision,
            } => {
                id.validate_request(TrackBCKind::Rank)?;
                require(
                    *prepared_request_id == id.request_id
                        && *publication_revision != 0
                        && *publication_revision == id.publication_revision
                        && *frame_generation != 0
                        && *frame_generation == id.frame_generation
                        && *geometry_revision != 0,
                    TrackBCError::Identity,
                )?;
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CancelRecord {
    pub reason: CancelKind,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BusyRecord {
    pub reason: Reason,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnavailableRecord {
    pub reason: Reason,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StaleRecord {
    pub reason: Reason,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmptyPayload {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackBCEffectPayload {
    RankWake {
        timer_kind: TimerKind,
        deadline_ms: u64,
        timer_token: u64,
    },
    RankRequest {
        track: u32,
        request_id: u64,
        request: RankProviderRequest,
    },
    RankPrepared {
        order_count: u32,
        publication_revision: u64,
        order: CandidateOrder,
    },
    RankInstalled {
        order_count: u32,
        publication_revision: u64,
        receipt: InstallReceipt,
    },
    ContinuationRequest {
        track: u32,
        request_id: u64,
        request: ContinuationProviderRequest,
    },
    ContinuationReady {
        text_bytes: u32,
        anchor_revision: u64,
        continuation: ContinuationRecord,
    },
    HideContinuation {
        reason: Reason,
        anchor_revision: u64,
    },
    CancelRequest {
        cancel_kind: CancelKind,
        request_id: u64,
        cancel: CancelRecord,
    },
    LocalBusy {
        slot: u32,
        request_id: u64,
        busy: BusyRecord,
    },
    LocalUnavailable {
        provider: u32,
        capability_revision: u64,
        unavailable: UnavailableRecord,
    },
    StaleDropped {
        drop_reason: DropReason,
        request_id: u64,
        stale: StaleRecord,
    },
    RewritePreview {
        transaction_id: u64,
        target: CPreviewTarget,
    },
    RewriteResult {
        transaction_id: u64,
        preview: RewritePreviewResult,
    },
    ApplyDecision {
        publication_mode: PublicationMode,
        consumed_nonce: u64,
        payload: ApplyDecision,
    },
    RewriteRequest {
        transaction_id: u64,
        send: RewriteSend,
    },
}
impl TrackBCEffectPayload {
    pub const fn wire_tag(&self) -> u32 {
        match self {
            Self::RankWake { .. } => 1,
            Self::RankRequest { .. } => 2,
            Self::RankPrepared { .. } => 3,
            Self::RankInstalled { .. } => 4,
            Self::ContinuationRequest { .. } => 5,
            Self::ContinuationReady { .. } => 6,
            Self::HideContinuation { .. } => 7,
            Self::CancelRequest { .. } => 8,
            Self::LocalBusy { .. } => 9,
            Self::LocalUnavailable { .. } => 10,
            Self::StaleDropped { .. } => 11,
            Self::RewritePreview { .. } => 12,
            Self::RewriteResult { .. } => 13,
            Self::ApplyDecision { .. } => 14,
            Self::RewriteRequest { .. } => 15,
        }
    }

    pub fn arguments(&self) -> Result<(u32, u64), TrackBCError> {
        Ok(match self {
            Self::RankWake {
                timer_kind,
                deadline_ms,
                ..
            } => (timer_kind.wire_value(), *deadline_ms),
            Self::RankRequest {
                track, request_id, ..
            }
            | Self::ContinuationRequest {
                track, request_id, ..
            } => (*track, *request_id),
            Self::RankPrepared {
                order_count,
                publication_revision,
                ..
            }
            | Self::RankInstalled {
                order_count,
                publication_revision,
                ..
            } => (*order_count, *publication_revision),
            Self::ContinuationReady {
                text_bytes,
                anchor_revision,
                ..
            } => (*text_bytes, *anchor_revision),
            Self::HideContinuation {
                reason,
                anchor_revision,
            } => (reason.wire_value(), *anchor_revision),
            Self::CancelRequest {
                cancel_kind,
                request_id,
                ..
            } => (cancel_kind.wire_value(), *request_id),
            Self::LocalBusy {
                slot, request_id, ..
            } => (*slot, *request_id),
            Self::LocalUnavailable {
                provider,
                capability_revision,
                ..
            } => (*provider, *capability_revision),
            Self::StaleDropped {
                drop_reason,
                request_id,
                ..
            } => (drop_reason.wire_value(), *request_id),
            Self::RewritePreview { transaction_id, .. }
            | Self::RewriteResult { transaction_id, .. }
            | Self::RewriteRequest { transaction_id, .. } => (0, *transaction_id),
            Self::ApplyDecision {
                publication_mode,
                consumed_nonce,
                ..
            } => (publication_mode.wire_value(), *consumed_nonce),
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackBCEffect {
    pub identity: TrackBCIdentity,
    pub payload: TrackBCEffectPayload,
}
impl TrackBCEffect {
    pub const fn wire_tag(&self) -> u32 {
        self.payload.wire_tag()
    }

    pub fn validate_arguments(&self, arg0: u32, arg1: u64) -> Result<(), TrackBCError> {
        require(
            self.payload.arguments()? == (arg0, arg1),
            TrackBCError::Field,
        )?;
        self.validate()
    }

    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.identity.validate()?;
        self.validate_payload()
    }

    fn validate_payload(&self) -> Result<(), TrackBCError> {
        let id = self.identity;
        match &self.payload {
            TrackBCEffectPayload::RankWake {
                timer_kind,
                timer_token,
                ..
            } => {
                require(*timer_token != 0, TrackBCError::Nonce)?;
                timer_identity(id, *timer_kind)?;
            }
            TrackBCEffectPayload::RankRequest {
                track,
                request_id,
                request,
            } => {
                id.validate_request(TrackBCKind::Rank)?;
                require(
                    *track == 2 && *request_id == id.request_id,
                    TrackBCError::Identity,
                )?;
                request.snapshot.validate()?;
                request.context.validate()?;
            }
            TrackBCEffectPayload::RankPrepared {
                order_count,
                publication_revision,
                order,
            } => {
                id.validate_request(TrackBCKind::Rank)?;
                order.validate()?;
                require(
                    usize::try_from(*order_count).ok() == Some(order.ids.len())
                        && *publication_revision != 0
                        && *publication_revision == id.publication_revision,
                    TrackBCError::Identity,
                )?;
                publication_revision
                    .checked_add(1)
                    .ok_or(TrackBCError::Field)?;
            }
            TrackBCEffectPayload::RankInstalled {
                order_count,
                publication_revision,
                receipt,
            } => {
                id.validate_request(TrackBCKind::Rank)?;
                receipt.validate()?;
                require(
                    *order_count > 0
                        && *order_count <= MAX_CANDIDATE_ITEMS as u32
                        && *publication_revision == receipt.publication_revision
                        && *publication_revision == id.publication_revision
                        && receipt.prepared_request_id == id.request_id
                        && receipt.frame_generation == id.frame_generation,
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEffectPayload::ContinuationRequest {
                track,
                request_id,
                request,
            } => {
                id.validate_request(TrackBCKind::Continuation)?;
                require(
                    *track == 2 && *request_id == id.request_id && id.anchor_revision != 0,
                    TrackBCError::Identity,
                )?;
                request.anchor.validate()?;
                request.context.validate()?;
            }
            TrackBCEffectPayload::ContinuationReady {
                text_bytes,
                anchor_revision,
                continuation,
            } => {
                continuation.validate()?;
                continuation_identity(id, continuation.continuation_nonce)?;
                require(
                    *anchor_revision == id.anchor_revision
                        && usize::try_from(*text_bytes).ok() == Some(continuation.suffix.len()),
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEffectPayload::HideContinuation {
                anchor_revision, ..
            } => {
                require(
                    *anchor_revision != 0
                        && *anchor_revision == id.anchor_revision
                        && id.transaction_id == 0,
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEffectPayload::CancelRequest {
                cancel_kind,
                request_id,
                cancel,
            } => {
                request_identity(id)?;
                require(
                    *request_id == id.request_id && *cancel_kind == cancel.reason,
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEffectPayload::LocalBusy {
                slot,
                request_id,
                busy,
            } => {
                request_identity(id)?;
                require(
                    *slot == 1 && *request_id == id.request_id && busy.reason == Reason::Busy,
                    TrackBCError::Field,
                )?;
            }
            TrackBCEffectPayload::LocalUnavailable {
                provider,
                capability_revision,
                unavailable,
            } => {
                require(
                    *provider == 1
                        && *capability_revision != 0
                        && unavailable.reason == Reason::Unavailable,
                    TrackBCError::Field,
                )?;
            }
            TrackBCEffectPayload::StaleDropped {
                drop_reason,
                request_id,
                stale,
            } => {
                require(
                    *request_id != 0
                        && *request_id == id.request_id
                        && drop_reason.wire_value() == stale.reason.wire_value(),
                    TrackBCError::Identity,
                )?;
            }
            TrackBCEffectPayload::RewritePreview {
                transaction_id,
                target,
            } => {
                rewrite_identity(id, *transaction_id, 0)?;
                target.validate()?;
                require(target.confirm_nonce != 0, TrackBCError::Nonce)?;
            }
            TrackBCEffectPayload::RewriteResult {
                transaction_id,
                preview,
            } => {
                rewrite_identity(id, *transaction_id, preview.apply_nonce)?;
                preview.validate()?;
            }
            TrackBCEffectPayload::ApplyDecision {
                publication_mode,
                consumed_nonce,
                payload,
            } => match (publication_mode, payload) {
                (PublicationMode::Continuation, ApplyDecision::Continuation(value)) => {
                    value.validate()?;
                    continuation_identity(id, *consumed_nonce)?;
                    require(
                        *consumed_nonce == value.continuation_nonce,
                        TrackBCError::Nonce,
                    )?;
                }
                (PublicationMode::Rewrite, ApplyDecision::Rewrite(value)) => {
                    value.validate()?;
                    rewrite_identity(id, id.transaction_id, *consumed_nonce)?;
                    require(
                        *consumed_nonce != 0 && *consumed_nonce == value.apply_nonce,
                        TrackBCError::Nonce,
                    )?;
                }
                _ => return Err(TrackBCError::Field),
            },
            TrackBCEffectPayload::RewriteRequest {
                transaction_id,
                send,
            } => {
                id.validate_request(TrackBCKind::Rewrite)?;
                require(*transaction_id == id.transaction_id, TrackBCError::Identity)?;
                send.validate()?;
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct TrackBCBudget {
    pub input_bytes: usize,
    pub result_bytes: usize,
    pub effect_bytes: usize,
    pub batch_bytes: usize,
    pub effect_count: usize,
    pub owned_bytes: usize,
}
impl TrackBCBudget {
    pub fn validate(self) -> Result<(), TrackBCError> {
        require(
            self.input_bytes <= TRACK_BC_INPUT_BYTES
                && self.result_bytes <= TRACK_BC_RESULT_BYTES
                && self.effect_bytes <= TRACK_BC_EFFECT_BYTES
                && self.batch_bytes <= TRACK_BC_BATCH_BYTES
                && self.effect_count <= TRACK_BC_EFFECT_COUNT
                && self.owned_bytes <= TRACK_BC_OWNED_BYTES,
            TrackBCError::Budget,
        )
    }
}
