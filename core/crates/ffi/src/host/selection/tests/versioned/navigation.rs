//! Task36 mixed publication/navigation regression tests.
use super::*;
use crate::abi::LxViewRequest;
use crate::ai_abi::{LxAiBatch, lx_host_ai_process, lx_host_ai_snapshot};
use crate::host::lx_host_set_view;
use ai::NavKind;

fn navigate_wire(display_index: u32, stable_id: Option<u64>, kind: NavKind) -> Vec<u8> {
    let mut bytes = 1u32.to_le_bytes().to_vec();
    bytes.extend(display_index.to_le_bytes());
    bytes.push(u8::from(stable_id.is_some()));
    if let Some(stable_id) = stable_id {
        bytes.extend(stable_id.to_le_bytes());
    }
    bytes.extend(kind.wire_value().to_le_bytes());
    bytes
}

fn navigate_status(
    host: *mut LxHost,
    identity: TrackBCIdentity,
    payload: &[u8],
    now_ms: u64,
) -> LxStatus {
    let mut event = super::event(crate::ai_host::to_lx_identity(identity), payload);
    event.kind = 4;
    event.now_ms = now_ms;
    let mut batch = core::ptr::null();
    let decoded = crate::ai_wire::decode_track_bc_event(&event, unsafe {
        core::slice::from_raw_parts(event.payload.ptr, event.payload.len as usize)
    });
    assert!(
        decoded.is_ok(),
        "navigation identity={identity:?} wire decode: {:?}",
        decoded.err()
    );
    unsafe { lx_host_ai_process(host, &event, &mut batch) }
}

/// 兄弟 helper：保留 `navigate_status` 的所有契约，并把 `out_batch` 头指针回传给
/// 观察者；用于验证被拒绝事件确实把 `*out_batch` 保留为 NULL、合法事件返回非空。
fn navigate_with_batch(
    host: *mut LxHost,
    identity: TrackBCIdentity,
    payload: &[u8],
    now_ms: u64,
) -> (LxStatus, *const LxAiBatch) {
    let mut event = super::event(crate::ai_host::to_lx_identity(identity), payload);
    event.kind = 4;
    event.now_ms = now_ms;
    let mut batch = core::ptr::null();
    let decoded = crate::ai_wire::decode_track_bc_event(&event, unsafe {
        core::slice::from_raw_parts(event.payload.ptr, event.payload.len as usize)
    });
    assert!(
        decoded.is_ok(),
        "navigation identity={identity:?} wire decode: {:?}",
        decoded.err()
    );
    let status = unsafe { lx_host_ai_process(host, &event, &mut batch) };
    (status, batch)
}

fn navigation_identity(host: *mut LxHost, mut identity: TrackBCIdentity) -> TrackBCIdentity {
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    identity.generation += 1;
    identity.input_epoch += 1;
    identity.frame_generation = inner.generation;
    identity.request_id = 0;
    identity.cohort_id = 0;
    identity.transaction_id = 0;
    identity.apply_nonce = 0;
    identity
}

fn install_and_stage_tail(
    host: *mut LxHost,
) -> (TrackBCIdentity, u32, u64, u64, Vec<TrackBCIdentity>) {
    let (id, prepared) = prepare(host, true);
    let output = install(host, id, &prepared);
    let (installed_id, TrackBEffectV2::RankInstalled(installed)) = &output[0] else {
        panic!()
    };
    let installed_id = *installed_id;
    let total = installed.order.candidates.len() as u32;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let trusted_identity = inner
        .trusted_targets
        .iter()
        .map(|target| target.identity)
        .collect();
    let stable_id = inner.trusted_targets[(total - 1) as usize].stable_id;
    let expected_generation = inner.generation;
    let request = LxViewRequest {
        size: core::mem::size_of::<LxViewRequest>() as u32,
        version: crate::abi::LX_ABI_VERSION,
        start: total - 1,
        highlight: total - 1,
        expected_generation,
        flags: 0,
        reserved0: 0,
    };
    let mut frame = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_set_view(host, &request, &mut frame) },
        LxStatus::Ok
    );
    let generation = unsafe { &*host.cast::<LxHostInner>() }.generation;
    (
        installed_id,
        total - 1,
        stable_id,
        generation,
        trusted_identity,
    )
}

#[test]
fn installed_mixed_view_uses_full_order_for_real_frame_and_set_view() {
    let (host, log) = super::super::setup();
    let (id, prepared) = prepare(host, true);
    let output = install(host, id, &prepared);
    let (installed_id, TrackBEffectV2::RankInstalled(installed)) = &output[0] else {
        panic!()
    };
    assert!(installed.order.candidates.len() > prepared.prepared.order.ids.len());

    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert_eq!(
        inner.cached_candidate_snapshot.as_ref().unwrap().len(),
        installed.order.candidates.len(),
        "the real host frame must expose the complete mixed order"
    );
    assert!(inner.display_to_base.is_none());

    let total = installed.order.candidates.len() as u32;
    let request = LxViewRequest {
        size: core::mem::size_of::<LxViewRequest>() as u32,
        version: crate::abi::LX_ABI_VERSION,
        start: total - 1,
        highlight: total - 1,
        expected_generation: inner.generation,
        flags: 0,
        reserved0: 0,
    };
    let mut frame = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_set_view(host, &request, &mut frame) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { (*frame).window_start }, total - 1);
    assert_eq!(unsafe { (*frame).candidate_count }, 1);
    assert_eq!(unsafe { (*frame).has_more }, 0);
    assert!(log.commits().is_empty());
    let _ = installed_id;
    unsafe { lx_host_destroy(host) };
}

#[test]
fn mixed_navigation_accepts_real_stable_id_and_consumes_pending_once() {
    let (host, log) = super::super::setup();
    let (identity, index, stable_id, _, before) = install_and_stage_tail(host);
    let navigation_id = navigation_identity(host, identity);
    let payload = navigate_wire(index, Some(stable_id), NavKind::Keyboard);
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 400),
        LxStatus::Ok
    );
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert!(inner.pending_navigation.is_none());
    assert_eq!(
        inner.cached_candidate_snapshot.as_ref().unwrap().len(),
        before.len()
    );
    assert!(
        inner
            .trusted_targets
            .iter()
            .all(|target| target.identity.generation == identity.generation + 1)
    );
    assert!(log.commits().is_empty());
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 401),
        LxStatus::StaleResult
    );
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn mixed_navigation_rejects_missing_wrong_and_stale_identity_without_mutation() {
    for (name, _stable_id, mutate) in [
        ("missing", None, 0u8),
        ("wrong stable id", Some(1), 0),
        ("wrong display index", Some(0), 1),
    ] {
        let (host, log) = super::super::setup();
        let (identity, index, real_stable_id, generation, before) = install_and_stage_tail(host);
        let stable_id = if name == "wrong stable id" {
            Some(real_stable_id.wrapping_add(1))
        } else if name == "missing" {
            None
        } else {
            Some(real_stable_id)
        };
        let display_index = if mutate == 1 {
            index.saturating_sub(1)
        } else {
            index
        };
        let payload = navigate_wire(display_index, stable_id, NavKind::Keyboard);
        let navigation_id = navigation_identity(host, identity);
        assert_eq!(
            navigate_status(host, navigation_id, &payload, 400),
            LxStatus::StaleResult,
            "{name}"
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert!(inner.pending_navigation.is_some(), "{name}");
        assert_eq!(inner.generation, generation, "{name}");
        assert_eq!(
            inner.cached_candidate_snapshot.as_ref().unwrap().len(),
            before.len(),
            "{name}"
        );
        assert!(log.commits().is_empty(), "{name}");
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn mixed_navigation_rejects_window_identity_and_revision_replay() {
    let (host, log) = super::super::setup();
    let (identity, index, stable_id, generation, _) = install_and_stage_tail(host);
    let navigation_id = navigation_identity(host, identity);
    let payload = navigate_wire(index, Some(stable_id), NavKind::Keyboard);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.window_start = inner.window_start.saturating_add(1);
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 400),
        LxStatus::StaleResult
    );
    inner.window_start = index;
    inner.trusted_targets[0].display_revision += 1;
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 401),
        LxStatus::StaleResult
    );
    inner.trusted_targets[0].display_revision -= 1;
    inner.trusted_targets[0].geometry_revision += 1;
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 402),
        LxStatus::StaleResult
    );
    let mut wrong_identity = navigation_id;
    wrong_identity.generation += 1;
    inner.trusted_targets[0].geometry_revision -= 1;
    assert_eq!(
        navigate_status(host, wrong_identity, &payload, 403),
        LxStatus::StaleResult
    );
    assert_eq!(inner.generation, generation);
    assert!(inner.pending_navigation.is_some());
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}

/// 验证当前未提交 production pollution fix：被拒绝的 mixed UserNavigate 不得
/// 把 `AiHostState.last_identity` 覆盖为拒绝事件自身的 `event_ref.identity`，
/// `*out_batch` 保持 NULL，pending 不被消费，host generation 不变，snapshot
/// header 仍指向 pre-call 的 `last_identity`。
#[test]
fn mixed_navigation_rejected_event_does_not_pollute_last_identity_or_snapshot() {
    struct Case {
        name: &'static str,
        stable_offset: u64,
        display_offset: i64,
        identity_generation_bump: u64,
    }
    let cases = [
        Case {
            name: "wrong stable id",
            stable_offset: 1,
            display_offset: 0,
            identity_generation_bump: 0,
        },
        Case {
            name: "wrong display index",
            stable_offset: 0,
            display_offset: -1,
            identity_generation_bump: 0,
        },
        Case {
            name: "wrong identity generation",
            stable_offset: 0,
            display_offset: 0,
            identity_generation_bump: 7,
        },
    ];
    for case in &cases {
        let (host, log) = super::super::setup();
        let (identity, index, real_stable_id, _generation, before) = install_and_stage_tail(host);
        let snapshot_before = {
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            (inner.ai.last_identity(), inner.generation, before.len())
        };
        let mut navigation_id = navigation_identity(host, identity);
        // validate_mixed_navigation 将事件 identity 与 pending 推导的完整 idle
        // identity 比较；因此 generation 偏离也是独立拒绝轴。
        navigation_id.generation += case.identity_generation_bump;
        let stable_id = if case.stable_offset == 0 {
            Some(real_stable_id)
        } else {
            Some(real_stable_id.wrapping_add(case.stable_offset))
        };
        let display_index = if case.display_offset < 0 {
            index.saturating_sub(1)
        } else {
            index
        };
        let payload = navigate_wire(display_index, stable_id, NavKind::Keyboard);
        let (status, batch) = navigate_with_batch(host, navigation_id, &payload, 400);
        assert_eq!(
            status,
            LxStatus::StaleResult,
            "{name}: rejected mixed UserNavigate must surface as StaleResult",
            name = case.name
        );
        assert!(
            batch.is_null(),
            "{name}: out_batch must stay null when run_event returns Err",
            name = case.name
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(
            inner.ai.last_identity(),
            snapshot_before.0,
            "{name}: last_identity must not be polluted by rejected event",
            name = case.name
        );
        assert_eq!(
            inner.generation,
            snapshot_before.1,
            "{name}: host generation must not advance on rejection",
            name = case.name
        );
        assert_eq!(
            inner.cached_candidate_snapshot.as_ref().unwrap().len(),
            snapshot_before.2,
            "{name}: candidate snapshot length must be preserved",
            name = case.name
        );
        assert!(
            inner.pending_navigation.is_some(),
            "{name}: pending must remain installed",
            name = case.name
        );
        assert!(
            log.commits().is_empty(),
            "{name}: no commit on rejection",
            name = case.name
        );
        // snapshot 入口先使上次 borrowed batch 失效，随后写当前 last_identity
        // 进 header；拒绝事件后 last_identity 未变，header 必须等于 pre-call 值。
        let mut snapshot_batch: *const LxAiBatch = core::ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_snapshot(host, &mut snapshot_batch) },
            LxStatus::Ok,
            "{name}: snapshot must succeed",
            name = case.name
        );
        assert!(!snapshot_batch.is_null(), "{}: snapshot batch", case.name);
        let snapshot_header = unsafe { &*snapshot_batch };
        assert_eq!(
            snapshot_header.identity,
            snapshot_before.0,
            "{name}: snapshot header identity must reflect unchanged last_identity",
            name = case.name
        );
        assert_eq!(
            snapshot_header.effect_count,
            0,
            "{name}: snapshot header must carry zero effects",
            name = case.name
        );
        unsafe { lx_host_destroy(host) };
    }
}

/// 拒绝路径之后，pending 仍在；随后合法事件必须能成功消费 pending 并把
/// `last_identity` 推进到 `to_lx_identity(next)`，且 `*out_batch` 非空。
#[test]
fn mixed_navigation_recovery_after_rejection_updates_last_identity() {
    let (host, log) = super::super::setup();
    let (identity, index, real_stable_id, generation, _) = install_and_stage_tail(host);
    let snapshot_before = {
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        (
            inner.ai.last_identity(),
            inner.generation,
            inner.trusted_targets[0].identity,
        )
    };
    let navigation_id = navigation_identity(host, identity);
    // 第一次：错 stable id，被拒绝；out_batch 留空，last_identity 不被污染。
    let bad_payload = navigate_wire(
        index,
        Some(real_stable_id.wrapping_add(1)),
        NavKind::Keyboard,
    );
    let (bad_status, bad_batch) = navigate_with_batch(host, navigation_id, &bad_payload, 400);
    assert_eq!(bad_status, LxStatus::StaleResult);
    assert!(bad_batch.is_null());
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    assert_eq!(inner.ai.last_identity(), snapshot_before.0);
    assert_eq!(inner.generation, generation);
    assert!(inner.pending_navigation.is_some());
    assert!(log.commits().is_empty());
    // 第二次：合法 event，pending 消费、trusted_targets 推进、batch 非空、
    // last_identity 由 process_impl 使用 run_event 显式返回的完整 next 身份写入。
    let good_payload = navigate_wire(index, Some(real_stable_id), NavKind::Keyboard);
    let (good_status, good_batch) = navigate_with_batch(host, navigation_id, &good_payload, 401);
    assert_eq!(good_status, LxStatus::Ok);
    assert!(!good_batch.is_null());
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    let after = inner.ai.last_identity();
    assert_ne!(
        after, snapshot_before.0,
        "valid mixed navigation must advance last_identity"
    );
    assert_eq!(
        after.generation,
        snapshot_before.2.generation + 1,
        "valid mixed navigation must bump generation by exactly one"
    );
    assert_eq!(
        after.input_epoch,
        snapshot_before.2.input_epoch + 1,
        "valid mixed navigation must bump input_epoch by exactly one"
    );
    assert!(inner.pending_navigation.is_none());
    assert!(
        inner
            .trusted_targets
            .iter()
            .all(|target| target.identity == crate::ai_host::from_lx_identity(after))
    );
    assert!(log.commits().is_empty());
    let mut expected = snapshot_before.2;
    expected.generation += 1;
    expected.input_epoch += 1;
    expected.frame_generation = snapshot_before.1;
    assert_eq!(after, crate::ai_host::to_lx_identity(expected));
    // 成功路径保留 publication 字段；不能被清零这些字段的 incoming idle
    // identity 覆盖。这与前一次拒绝是否污染是两个独立断言。
    assert_ne!(after, crate::ai_host::to_lx_identity(navigation_id));
    assert_eq!(unsafe { (*good_batch).identity }, after);
    // snapshot 头必须等于当前 last_identity。
    let mut snapshot_batch: *const LxAiBatch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_snapshot(host, &mut snapshot_batch) },
        LxStatus::Ok
    );
    let snapshot_header = unsafe { &*snapshot_batch };
    assert_eq!(snapshot_header.identity, after);
    assert_eq!(snapshot_header.effect_count, 0);
    unsafe { lx_host_destroy(host) };
}

/// 过期 OrderPublished 经真实 C 入口预置完整 next 身份但保留 pending；随后
/// 合法导航即使再次产出相同身份，也不能被 incoming idle 身份覆盖。
#[test]
fn mixed_navigation_retains_full_identity_when_last_identity_already_equals_next() {
    let (host, log) = super::super::setup();
    let (identity, index, stable_id, generation, before) = install_and_stage_tail(host);
    let navigation_id = navigation_identity(host, identity);
    let mut next = identity;
    next.generation += 1;
    next.input_epoch += 1;
    next.frame_generation = generation;
    let expected = crate::ai_host::to_lx_identity(next);
    assert_ne!(expected, crate::ai_host::to_lx_identity(navigation_id));

    // 旧 publication ack 的 wire 合法，但当前 mixed 安装不属于旧 installed order；
    // host 闸门返回 Ok(empty)，不消费 pending，却会记录事件携带的完整 next。
    let mut published = 1u32.to_le_bytes().to_vec();
    published.extend(next.request_id.to_le_bytes());
    published.extend(next.publication_revision.to_le_bytes());
    published.extend(next.frame_generation.to_le_bytes());
    published.extend(9u64.to_le_bytes());
    let mut event = super::event(expected, &published);
    event.kind = 20;
    event.now_ms = 199;
    let mut published_batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host, &event, &mut published_batch) },
        LxStatus::Ok
    );
    assert!(!published_batch.is_null());
    assert_eq!(unsafe { (*published_batch).effect_count }, 0);
    assert_eq!(unsafe { (*published_batch).identity }, expected);
    {
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(inner.ai.last_identity(), expected);
        assert!(inner.pending_navigation.is_some());
        assert_eq!(inner.generation, generation);
    }

    let payload = navigate_wire(index, Some(stable_id), NavKind::Keyboard);
    let (status, batch) = navigate_with_batch(host, navigation_id, &payload, 400);
    assert_eq!(status, LxStatus::Ok);
    assert!(!batch.is_null());
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    assert_eq!(inner.ai.last_identity(), expected);
    assert_eq!(unsafe { (*batch).identity }, expected);
    assert_eq!(inner.ai.published_v2(), Some(next));
    assert!(inner.pending_navigation.is_none());
    assert_eq!(
        inner.cached_candidate_snapshot.as_ref().unwrap().len(),
        before.len()
    );
    assert!(
        inner
            .trusted_targets
            .iter()
            .all(|target| target.identity == next)
    );
    assert!(log.commits().is_empty());
    let mut snapshot_batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_snapshot(host, &mut snapshot_batch) },
        LxStatus::Ok
    );
    assert!(!snapshot_batch.is_null());
    assert_eq!(unsafe { (*snapshot_batch).identity }, expected);
    assert_eq!(unsafe { (*snapshot_batch).effect_count }, 0);
    unsafe { lx_host_destroy(host) };
}

/// 合法 mixed UserNavigate 的成功路径：run_event 返回完整 next 身份，
/// process_impl 显式写入 `last_identity`，不用 `event_ref.identity` 覆盖它。
/// 验证合法路径产出的 `out_batch` 非空、pending 被消费、trusted identity
/// 推进到 next generation、snapshot header 反映新 last_identity。
#[test]
fn mixed_navigation_valid_event_updates_last_identity_via_run_event_path() {
    let (host, _) = super::super::setup();
    let (identity, index, stable_id, generation, _) = install_and_stage_tail(host);
    let navigation_id = navigation_identity(host, identity);
    let initial = {
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        (inner.ai.last_identity(), inner.trusted_targets[0].identity)
    };
    let payload = navigate_wire(index, Some(stable_id), NavKind::Keyboard);
    let (status, batch) = navigate_with_batch(host, navigation_id, &payload, 400);
    assert_eq!(status, LxStatus::Ok);
    assert!(!batch.is_null());
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    assert_ne!(
        inner.ai.last_identity(),
        initial.0,
        "valid navigation must update last_identity"
    );
    let after = inner.ai.last_identity();
    let mut expected = initial.1;
    expected.generation += 1;
    expected.input_epoch += 1;
    expected.frame_generation = generation;
    assert_eq!(after, crate::ai_host::to_lx_identity(expected));
    assert_ne!(
        after,
        crate::ai_host::to_lx_identity(navigation_id),
        "successful run_event identity must not be overwritten by incoming idle identity"
    );
    assert_eq!(unsafe { (*batch).identity }, after);
    assert_eq!(
        after.generation,
        initial.1.generation + 1,
        "valid navigation must bump trusted generation by exactly one"
    );
    assert_eq!(
        after.input_epoch,
        initial.1.input_epoch + 1,
        "valid navigation must bump trusted input_epoch by exactly one"
    );
    assert!(
        inner
            .trusted_targets
            .iter()
            .all(|target| target.identity == expected)
    );
    assert!(inner.pending_navigation.is_none());
    let mut snapshot_batch: *const LxAiBatch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_snapshot(host, &mut snapshot_batch) },
        LxStatus::Ok
    );
    let snapshot_header = unsafe { &*snapshot_batch };
    assert_eq!(snapshot_header.identity, after);
    assert_eq!(snapshot_header.effect_count, 0);
    unsafe { lx_host_destroy(host) };
}
