//! Task 4 切片 4d：ContinuationAccept 的唯一 ffi 动作。
//!
//! 顺序（契约 §4.1、§11.3）：选择前非消费闸门（候选集身份未变、anchor 候选仍在原 base
//! 位置）→ runtime 消费 nonce（未知/重复/失活在此拒绝，不做任何选择）→ Engine 正常 Select
//! 恰一次（含 Learner）→ owned 实际 commit 与 anchor.expected_commit 逐字节相等才发布
//! ApplyDecision。Mismatch：不发布（零平台写）、不重选、不再学习；suffix 从不进入 Engine。
use ai::{
    ApplyDecision, SchedulerEffect, TrackBCEffect, TrackBCEffectPayload, TrackBCEvent,
    TrackBCEventPayload,
};

use crate::LxStatus;
use crate::host::LxHostInner;

pub(crate) fn accept(
    inner: &mut LxHostInner,
    event: TrackBCEvent,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    let TrackBCEventPayload::ContinuationAccept { anchor, .. } = &event.payload else {
        return Err(LxStatus::Internal);
    };
    let base = anchor.candidate.base_index;
    let expected = anchor.expected_commit.clone();
    let current = inner.ai.candidate_revision() == Some(event.identity.candidate_revision);
    if !current
        || !inner.base_candidate_matches(base, &anchor.candidate.text, anchor.candidate.key_span)?
    {
        return Ok(Vec::new());
    }
    let now_ms = event.now_ms;
    let mut effects = inner.ai.runtime.process_track_bc(event, now_ms);
    let Some(at) = effects.iter().position(is_continuation_decision) else {
        return Ok(effects);
    };
    // nonce 已被 runtime 消费；以下选择恰一次，失败也不重试。
    let commit = inner.select_base(base)?;
    if commit.as_deref() != Some(expected.as_str()) {
        // 实际 commit 已由 Engine 产生，但不等于预期：不发布，Swift 零平台写。
        effects.remove(at);
    }
    // 相等时 decision 中的 anchor.expected_commit 与实际 owned commit 逐字节相同。
    Ok(effects)
}

fn is_continuation_decision(effect: &SchedulerEffect) -> bool {
    matches!(
        effect,
        SchedulerEffect::TrackBC(TrackBCEffect {
            payload: TrackBCEffectPayload::ApplyDecision {
                payload: ApplyDecision::Continuation(_),
                ..
            },
            ..
        })
    )
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;
    use crate::abi::LxHostConfig;
    use crate::abi::{
        LX_ABI_VERSION, LX_EV_CHAR, LX_EV_MOVE_SELECTION, LX_HOST_CONFIG_VERSION,
        LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent, LxFrame,
    };
    use crate::ai_host::wake;
    use crate::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_process};
    use ai::{
        CloudPolicy, ContinuationRecord, KeyMutationKind, TimerKind, TrackBCIdentity, TrackBCKind,
        TrackBCPhysicalStatus, TrackBCProviderOutput, TrackBCProviderResult,
    };
    use engine::{Candidate, CandidateKind, TextRef};

    fn bytes(text: &str) -> LxBytes {
        LxBytes {
            ptr: text.as_ptr(),
            len: u32::try_from(text.len()).unwrap(),
            _pad: 0,
        }
    }

    fn create(dict: &str) -> *mut LxHost {
        let config = LxHostConfig {
            size: u32::try_from(core::mem::size_of::<LxHostConfig>()).unwrap(),
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(dict),
            learn_dir: LxBytes {
                ptr: core::ptr::null(),
                len: 0,
                _pad: 0,
            },
            page_size: 5,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: LxBytes {
                ptr: core::ptr::null(),
                len: 0,
                _pad: 0,
            },
            emoji_path: LxBytes {
                ptr: core::ptr::null(),
                len: 0,
                _pad: 0,
            },
            english_candidates_enabled: 1,
            emoji_candidates_enabled: 1,
        };
        let mut host = core::ptr::null_mut();
        assert_eq!(unsafe { lx_host_create(&config, &mut host) }, LxStatus::Ok);
        host
    }

    fn track_a(host: *mut LxHost, kind: u32, arg0: u64) -> *const LxFrame {
        let event = LxEvent {
            size: u32::try_from(core::mem::size_of::<LxEvent>()).unwrap(),
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: 0,
            arg0,
            arg1: 0,
        };
        let mut frame = core::ptr::null();
        assert_eq!(
            unsafe { lx_host_process(host, &event, &mut frame) },
            LxStatus::Ok
        );
        frame
    }

    fn track_bc(effects: Vec<SchedulerEffect>) -> Vec<TrackBCEffect> {
        effects
            .into_iter()
            .filter_map(|effect| match effect {
                SchedulerEffect::TrackBC(effect) => Some(effect),
                _ => None,
            })
            .collect()
    }

    fn send(
        inner: &mut LxHostInner,
        identity: TrackBCIdentity,
        now: u64,
        payload: TrackBCEventPayload,
    ) -> Vec<TrackBCEffect> {
        let event = TrackBCEvent {
            identity,
            now_ms: now,
            flags: 0,
            payload,
        };
        track_bc(inner.ai.runtime.process_track_bc(event, now))
    }

    fn lifecycle(inner: &mut LxHostInner) -> TrackBCIdentity {
        let base = TrackBCIdentity {
            session_id: 1,
            generation: 1,
            request_id: 0,
            cohort_id: 0,
            client_token: 3,
            activation_token: 4,
            input_epoch: 1,
            composition_revision: 0,
            context_revision: 0,
            candidate_revision: 0,
            publication_revision: 0,
            anchor_revision: 0,
            frame_generation: 0,
            transaction_id: 0,
            apply_nonce: 0,
        };
        let activate = TrackBCEventPayload::Activate {
            activation_token: 4,
            client_token: 3,
            session_id: 1,
        };
        send(inner, base, 0, activate);
        let config = TrackBCEventPayload::ConfigChanged {
            config_revision: 1,
            provider_capability_revision: 1,
            local_enabled: true,
            continuation_enabled: true,
            cloud_policy: CloudPolicy::MockOnly,
        };
        send(inner, base, 0, config);
        base
    }

    fn result(
        identity: TrackBCIdentity,
        kind: TrackBCKind,
        output: Option<TrackBCProviderOutput>,
    ) -> TrackBCProviderResult {
        let (status, code) = match output {
            Some(_) => (TrackBCPhysicalStatus::Success, 0),
            None => (TrackBCPhysicalStatus::Failure, 1),
        };
        TrackBCProviderResult {
            identity,
            status,
            kind,
            error_code: code,
            payload_error_code: code,
            flags: 0,
            proof: Vec::new(),
            output,
        }
    }

    /// KeyInput → wake（snapshot 来自分歧的候选）→ rank 失败 → 续写成功 → ContinuationReady。
    fn ready(
        inner: &mut LxHostInner,
        base: TrackBCIdentity,
    ) -> (TrackBCIdentity, ContinuationRecord) {
        let input = TrackBCIdentity {
            generation: 2,
            input_epoch: 2,
            composition_revision: 1,
            publication_revision: 1,
            anchor_revision: 1,
            frame_generation: inner.frame_generation(),
            candidate_revision: inner.ai.candidate_revision().unwrap(),
            ..base
        };
        let key = TrackBCEventPayload::KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: 2,
        };
        let wake_effect = send(inner, input, 50, key).remove(0);
        let TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } = wake_effect.payload
        else {
            panic!("debounce wake");
        };
        let timer = TrackBCEventPayload::Timer {
            timer_kind: TimerKind::Debounce,
            deadline_ms,
            timer_token,
        };
        send(inner, wake_effect.identity, deadline_ms, timer);
        let cohort = inner.ai.runtime.track_bc_awaiting_snapshot().unwrap();
        let request = track_bc(wake::wake(inner, cohort, deadline_ms).unwrap()).remove(0);
        let failed = result(request.identity, TrackBCKind::Rank, None);
        let cont = track_bc(inner.ai.runtime.deliver_track_bc(failed, 200)).remove(0);
        let suffix = TrackBCProviderOutput::SuccessContinuation {
            suffix: "吗".into(),
        };
        let success = result(cont.identity, TrackBCKind::Continuation, Some(suffix));
        let ready = track_bc(inner.ai.runtime.deliver_track_bc(success, 300)).remove(0);
        let TrackBCEffectPayload::ContinuationReady { continuation, .. } = ready.payload else {
            panic!("continuation ready");
        };
        (ready.identity, continuation)
    }

    #[test]
    fn mismatched_actual_commit_selects_once_and_publishes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let dict = dir.path().join("sample.tsv");
        std::fs::write(&dict, engine::testkit::SAMPLE_TSV).unwrap();
        let host = create(dict.to_str().unwrap());
        track_a(host, LX_EV_CHAR, u64::from(b'n'));
        track_a(host, LX_EV_CHAR, u64::from(b'i'));
        // SAFETY: host 由 lx_host_create 返回，测试内串行使用。
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        // 快照（anchor）看到「假」，Engine 自身的 base 0 是「你」：实际 commit 必然不等。
        inner.override_candidates_for_test(vec![Candidate {
            text: TextRef::Owned("假".into()),
            key_span: 2,
            kind: CandidateKind::Word,
        }]);
        let base = lifecycle(inner);
        let (identity, record) = ready(inner, base);
        assert_eq!(record.anchor.expected_commit, "假");
        let accept_event = || TrackBCEvent {
            identity,
            now_ms: 400,
            flags: 0,
            payload: TrackBCEventPayload::ContinuationAccept {
                continuation_nonce: record.continuation_nonce,
                anchor: record.anchor.clone(),
                suffix: record.suffix.clone(),
            },
        };
        let effects = accept(inner, accept_event()).unwrap();
        assert!(
            !effects.iter().any(is_continuation_decision),
            "Mismatch 不发布"
        );
        let frame = track_a(host, LX_EV_MOVE_SELECTION, 0);
        let generation = unsafe { (*frame).generation };
        assert_eq!(
            unsafe { (*frame).preedit_count },
            0,
            "Engine 正常选择恰一次已结束组成"
        );
        let again = accept(unsafe { &mut *host.cast::<LxHostInner>() }, accept_event()).unwrap();
        assert!(again.is_empty(), "nonce 已消费，不重选、不重试");
        let frame = track_a(host, LX_EV_MOVE_SELECTION, 0);
        assert_eq!(
            unsafe { (*frame).generation },
            generation,
            "无第二次 Engine 选择"
        );
        unsafe { lx_host_destroy(host) };
    }
}
