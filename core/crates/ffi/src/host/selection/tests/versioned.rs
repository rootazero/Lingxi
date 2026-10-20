//! 真实 native process → wake → deliver → install → select；无网络、无模型。
use super::*;
mod navigation;
mod staging;
use crate::ai_abi::{LxAiBatch, LxAiEffect, LxAiResult, lx_host_ai_deliver, lx_host_ai_process};
use crate::ai_host::{from_lx_identity, to_lx_identity};
use ai::*;

fn process(
    host: *mut LxHost,
    id: TrackBCIdentity,
    kind: u32,
    payload: &[u8],
    now: u64,
) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    let mut event = super::event(to_lx_identity(id), payload);
    event.kind = kind;
    event.now_ms = now;
    let mut batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host, &event, &mut batch) },
        LxStatus::Ok
    );
    v2_effects(batch)
}
fn send(
    host: *mut LxHost,
    id: TrackBCIdentity,
    payload: TrackBCEventPayload,
    now: u64,
) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    let e = TrackBCEvent {
        identity: id,
        now_ms: now,
        flags: 0,
        payload,
    };
    let mut bytes = 1u32.to_le_bytes().to_vec();
    match &e.payload {
        TrackBCEventPayload::Activate {
            activation_token,
            client_token,
            session_id,
        } => {
            bytes.extend(activation_token.to_le_bytes());
            bytes.extend(client_token.to_le_bytes());
            bytes.extend(session_id.to_le_bytes());
        }
        TrackBCEventPayload::KeyInput {
            key,
            metadata_generation,
        } => {
            bytes.extend(key.wire_value().to_le_bytes());
            bytes.extend(metadata_generation.to_le_bytes());
        }
        TrackBCEventPayload::Timer {
            timer_kind,
            deadline_ms,
            timer_token,
        } => {
            bytes.extend(timer_kind.wire_value().to_le_bytes());
            bytes.extend(deadline_ms.to_le_bytes());
            bytes.extend(timer_token.to_le_bytes());
        }
        TrackBCEventPayload::L1Commit { .. } => {
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.ai.runtime.process_track_bc(e, now);
            return vec![];
        }
        _ => panic!("仅编码本测试使用的旧事件"),
    }
    process(host, id, e.wire_tag(), &bytes, now)
}
fn v2_effects(batch: *const LxAiBatch) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    let batch = unsafe { &*batch };
    if batch.effect_count == 0 {
        return vec![];
    }
    let effects = unsafe {
        core::slice::from_raw_parts(
            batch.effects.ptr.cast::<LxAiEffect>(),
            batch.effect_count as usize,
        )
    };
    effects
        .iter()
        .filter(|e| e.kind >= 16)
        .map(|e| {
            let bytes =
                unsafe { core::slice::from_raw_parts(e.payload.ptr, e.payload.len as usize) };
            (
                from_lx_identity(e.identity),
                crate::ai_wire::decode_track_b_effect_v2(e.kind, bytes).unwrap(),
            )
        })
        .collect()
}
/// 这些用例验证 selection / staging，不验证 egress：显式 Local 模式下 wake 走进程内
/// typed CandidateChanged(witness)→RankRequest/versioned correction 链；cloud_policy
/// 保持 MockOnly，任何转云路径都必须被拒绝。
fn config() -> L2ConfigV2 {
    L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 1,
        cloud_policy: CloudPolicy::MockOnly.wire_value(),
        consent_revision: 1,
        cloud_ready: true,
        local_model_identity: Some(ModelIdentity {
            provider_revision: "local-test-provider".into(),
            model_revision: "local-test-model".into(),
            prompt_revision: "local-test-prompt".into(),
        }),
    }
}
/// 读取本轮 debounce 已发布的真实 wake（不猜 token），按其真实 kind/deadline/token 送
/// Timer，返回 Timer 之后新发布的 v2 effects。
fn debounce_wake(host: *mut LxHost, now: u64) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    // wake token 为 runtime 的首个单调 token；仍取真实已发布 effect，不猜测 request ID。
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let batch = inner.ai.batch.snapshot(inner.ai.last_identity());
    let batch = unsafe { &*batch };
    let effects = unsafe {
        core::slice::from_raw_parts(
            batch.effects.ptr.cast::<LxAiEffect>(),
            batch.effect_count as usize,
        )
    };
    let wake = effects.iter().find(|e| e.kind == 1).unwrap();
    let bytes = unsafe { core::slice::from_raw_parts(wake.payload.ptr, wake.payload.len as usize) };
    let timer_kind = TimerKind::from_wire(wake.arg0).unwrap();
    let deadline_ms = wake.arg1;
    let timer_token = u64::from_le_bytes(bytes[4..12].try_into().unwrap());
    // Timer 必须不早于 deadline 送达（TrackBCEvent::validate_payload 要求 now >= deadline），
    // 但也必须保持时间单调；二者取最大值即真实到期时刻。
    send(
        host,
        from_lx_identity(wake.identity),
        TrackBCEventPayload::Timer {
            timer_kind,
            deadline_ms,
            timer_token,
        },
        deadline_ms.max(now),
    )
}
/// 按 `stamp_ingest` / `idle_identity` 约定送一次按键：请求/事务字段必须清零，
/// candidate_revision 必须为 0（由 host 注入当前候选集身份）。
fn key_input(host: *mut LxHost, id: TrackBCIdentity, now: u64) {
    let ingest = TrackBCIdentity {
        generation: id.generation + 1,
        request_id: 0,
        cohort_id: 0,
        transaction_id: 0,
        apply_nonce: 0,
        candidate_revision: 0,
        ..id
    };
    send(
        host,
        ingest,
        TrackBCEventPayload::KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: ingest.generation,
        },
        now,
    );
}
fn begin(host: *mut LxHost) -> (TrackBCIdentity, RankRequestV2) {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let mut id = from_lx_identity(super::identity(inner));
    id.request_id = 0;
    id.cohort_id = 0;
    send(
        host,
        id,
        TrackBCEventPayload::Activate {
            activation_token: id.activation_token,
            client_token: id.client_token,
            session_id: id.session_id,
        },
        0,
    );
    // 这些用例验证 selection / staging，不验证 egress：显式 Local 模式下 wake 走进程内
    // typed RankRequest/versioned correction 链；cloud_policy 保持 MockOnly，任何
    // 转云路径都必须被拒绝。
    let cfg = config();
    process(
        host,
        id,
        21,
        &crate::ai_wire::encode_config_changed_v2(&cfg).unwrap(),
        0,
    );
    let proof = CommitProof {
        segment_id: 1,
        source: ProofSource::OwnCommit,
        range: Utf16Span {
            location: 0,
            length: 1,
        },
        original: "前".into(),
        expected_replacement_range: Utf16Span {
            location: 0,
            length: 1,
        },
    };
    send(
        host,
        id,
        TrackBCEventPayload::L1Commit {
            kind: CommitKind::OwnCommit,
            outcome: CommitOutcome::Success,
            segment_id: 1,
            proof: Some(proof),
        },
        0,
    );
    id.generation += 1;
    let mut ingest = id;
    ingest.candidate_revision = 0;
    send(
        host,
        ingest,
        TrackBCEventPayload::KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: id.generation,
        },
        0,
    );
    // wake token 为 runtime 的首个单调 token；仍取真实已发布 effect，不猜测 request ID。
    let output = debounce_wake(host, 300);
    let (id, TrackBEffectV2::RankRequest(request)) = output[0].clone() else {
        panic!()
    };
    (id, request)
}

/// 回归：Local 模式走进程内 typed 链 —— debounce wake 产生携带 Local config 与
/// 键入 witness 的 RankRequest，而不是任何云 dispatch。
#[test]
fn local_config_wake_emits_typed_rank_request_without_cloud() {
    let (host, _) = super::setup();
    let (id, request) = begin(host);
    assert_eq!(request.config.mode, L2ProviderMode::Local);
    assert_eq!(
        request
            .config
            .local_model_identity
            .as_ref()
            .map(|m| m.model_revision.as_str()),
        Some("local-test-model")
    );
    assert!(
        request.witness.is_some(),
        "键入 witness 进入 typed RankRequest"
    );
    assert!(request.request.snapshot.candidates.len() > 1);
    // 下一次按键仍走同一进程内链，不会因存在 v2 config 而改走云。
    key_input(host, id, 400);
    let output = debounce_wake(host, 401);
    let [(_, TrackBEffectV2::RankRequest(second))] = output.as_slice() else {
        panic!("expected one typed RankRequest, got {output:?}")
    };
    assert_eq!(second.config.mode, L2ProviderMode::Local);
    unsafe { lx_host_destroy(host) };
}

/// 回归：Cloud + MockOnly 下 wake 必须零外发（既有 cloud gate 拒绝），且不回退成本地
/// typed RankRequest —— 严格拒绝零外发是本轮保留的决策。
#[test]
fn cloud_mock_only_config_wake_emits_nothing() {
    let (host, _) = super::setup();
    let (id, _) = begin(host);
    let mut cloud = config();
    cloud.config_revision = 2;
    cloud.mode = L2ProviderMode::Cloud;
    // Config/Activate 等非输入事件必须使用 idle 身份（request/cohort 清零），否则
    // `accepts_track_bc_event` 会静默忽略，配置不会生效。
    let idle = TrackBCIdentity {
        request_id: 0,
        cohort_id: 0,
        transaction_id: 0,
        apply_nonce: 0,
        ..id
    };
    process(
        host,
        idle,
        21,
        &crate::ai_wire::encode_config_changed_v2(&cloud).unwrap(),
        350,
    );
    key_input(host, id, 400);
    let output = debounce_wake(host, 401);
    assert!(
        output.is_empty(),
        "Cloud+MockOnly 必须零 v2 effect: {output:?}"
    );
    unsafe { lx_host_destroy(host) };
}
fn prepare(host: *mut LxHost, valid: bool) -> (TrackBCIdentity, OrderInstallV2) {
    let (id, request) = begin(host);
    let mut p = super::proposal();
    if !valid {
        p.text = "不在词典".into();
    }
    let domain = TrackBCProviderResult {
        identity: id,
        status: TrackBCPhysicalStatus::Success,
        kind: TrackBCKind::Rank,
        error_code: 0,
        payload_error_code: 0,
        flags: 0,
        proof: vec![],
        output: Some(TrackBCProviderOutput::SuccessRankWithCorrections(
            RankWithCorrections {
                rank: Some(
                    request
                        .request
                        .snapshot
                        .candidates
                        .iter()
                        .map(|c| c.stable_id)
                        .rev()
                        .collect(),
                ),
                corrections: vec![p],
            },
        )),
    };
    let bytes = crate::ai_wire::encode_result_v2(&domain).unwrap();
    let result = LxAiResult {
        size: size_of::<LxAiResult>() as u32,
        version: 1,
        identity: to_lx_identity(id),
        kind: 4,
        status: 0,
        error_code: 0,
        payload: LxBytes {
            ptr: bytes.as_ptr(),
            len: bytes.len() as u32,
            _pad: 0,
        },
        proof: LxBytes {
            ptr: core::ptr::null(),
            len: 0,
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_deliver(host, &result, 301, &mut batch) },
        LxStatus::Ok
    );
    let TrackBEffectV2::RankPrepared(prepared) = v2_effects(batch)[0].1.clone() else {
        panic!()
    };
    (
        id,
        OrderInstallV2 {
            prepared_request_id: id.request_id,
            prepared_publication_revision: id.publication_revision,
            geometry_revision: 9,
            first_page_count: prepared.order.ids.len().min(4) as u32,
            prepared,
        },
    )
}
fn install(
    host: *mut LxHost,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    process(
        host,
        id,
        23,
        &crate::ai_wire::encode_order_install_v2(install).unwrap(),
        302,
    )
}
#[test]
fn v2_publishes_real_token_selects_and_learns_once() {
    let (host, log) = super::setup();
    let (id, prepared) = prepare(host, true);
    let output = install(host, id, &prepared);
    let (installed_id, TrackBEffectV2::RankInstalled(installed)) = &output[0] else {
        panic!()
    };
    assert_eq!(installed_id.candidate_revision, id.candidate_revision);
    assert_eq!(
        installed.order.candidates.len(),
        prepared.prepared.order.ids.len() + 1
    );
    let item = installed
        .order
        .candidates
        .iter()
        .find(|c| c.source == DisplaySource::Correction)
        .unwrap();
    let DisplayTarget::Correction { token } = item.target else {
        panic!()
    };
    assert_ne!(token, item.stable_id);
    assert!(log.commits().is_empty());
    let selection = SelectionRecordV2 {
        identity: *installed_id,
        display_revision: installed.order.display_revision,
        geometry_revision: 9,
        stable_id: item.stable_id,
    };
    let bytes = crate::ai_wire::encode_selection_v2(&selection).unwrap();
    let event = super::event(to_lx_identity(*installed_id), &bytes);
    let mut out = super::output(host);
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &event, &mut out) },
        LxStatus::Ok
    );
    assert_eq!(log.commits().len(), 1);
    assert_eq!(log.commits()[0].segments[0].text, "你好");
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &event, &mut out) },
        LxStatus::StaleResult
    );
    assert_eq!(log.commits().len(), 1);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn v2_retirement_keeps_bounded_frozen_and_batch_until_maintenance() {
    let (host, _) = super::setup();
    let (id, prepared) = prepare(host, true);
    install(host, id, &prepared);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let frozen_bytes = inner.ai.frozen_v2_bytes();
    let batch_bytes = inner.ai.batch.owned_bytes();
    assert!(frozen_bytes > 0 && batch_bytes > 0);
    inner.ai.batch.invalidate();
    let stamp = TrackBCIdentity {
        request_id: 0,
        cohort_id: 0,
        ..id
    };
    let e = TrackBCEvent {
        identity: stamp,
        now_ms: 303,
        flags: 0,
        payload: TrackBCEventPayload::SecureChanged { secure: true },
    };
    inner.ai.runtime.process_track_bc(e, 303);
    inner.revoke_v2_view();
    let (registries, versions, runtime_bytes) = inner.ai.runtime.track_b_v2_resource_usage();
    assert_eq!(registries, 0);
    assert!(inner.trusted_targets.is_empty());
    assert_eq!(inner.ai.batch.owned_bytes(), batch_bytes);
    assert_eq!(inner.ai.frozen_v2_bytes(), frozen_bytes);
    // runtime active/retired 两槽 + host frozen 一槽 + borrowed batch 一槽。
    assert!(versions + 2 <= 4);
    assert!(runtime_bytes + frozen_bytes + batch_bytes <= ai::TRACK_BC_OWNED_BYTES);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn v2_failed_publication_keeps_l1_snapshot_mapping_and_registry() {
    let (host, log) = super::setup();
    let (id, mut prepared) = prepare(host, true);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let before = inner.cached_candidate_snapshot.clone();
    prepared.prepared.order.ids.reverse();
    assert!(install(host, id, &prepared).is_empty());
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert_eq!(inner.cached_candidate_snapshot, before);
    assert!(inner.display_to_base.is_none());
    assert!(inner.trusted_targets.is_empty());
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}
#[test]
fn v2_invalid_engine_reading_drops_only_correction_and_l1_remains_selectable() {
    let (host, log) = super::setup();
    let (id, prepared) = prepare(host, false);
    let output = install(host, id, &prepared);
    let (id, TrackBEffectV2::RankInstalled(installed)) = &output[0] else {
        panic!()
    };
    assert!(
        installed
            .order
            .candidates
            .iter()
            .all(|c| c.source == DisplaySource::L1)
    );
    assert_eq!(
        installed.order.candidates.len(),
        prepared.prepared.order.ids.len()
    );
    let first = &installed.order.candidates[0];
    let selection = SelectionRecordV2 {
        identity: *id,
        display_revision: installed.order.display_revision,
        geometry_revision: 9,
        stable_id: first.stable_id,
    };
    let bytes = crate::ai_wire::encode_selection_v2(&selection).unwrap();
    let mut out = super::output(host);
    assert_eq!(
        unsafe {
            lx_host_select_candidate_v2(host, &super::event(to_lx_identity(*id), &bytes), &mut out)
        },
        LxStatus::Ok
    );
    assert!(log.commits().len() <= 1);
    unsafe { lx_host_destroy(host) };
}
