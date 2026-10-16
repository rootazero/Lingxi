//! Task36 mixed publication/navigation regression tests.
use super::*;
use crate::abi::LxViewRequest;
use crate::ai_abi::lx_host_ai_process;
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
        navigate_status(host, navigation_id, &payload, 200),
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
        navigate_status(host, navigation_id, &payload, 201),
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
            navigate_status(host, navigation_id, &payload, 200),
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
        navigate_status(host, navigation_id, &payload, 200),
        LxStatus::StaleResult
    );
    inner.window_start = index;
    inner.trusted_targets[0].display_revision += 1;
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 201),
        LxStatus::StaleResult
    );
    inner.trusted_targets[0].display_revision -= 1;
    inner.trusted_targets[0].geometry_revision += 1;
    assert_eq!(
        navigate_status(host, navigation_id, &payload, 202),
        LxStatus::StaleResult
    );
    let mut wrong_identity = navigation_id;
    wrong_identity.generation += 1;
    inner.trusted_targets[0].geometry_revision -= 1;
    assert_eq!(
        navigate_status(host, wrong_identity, &payload, 203),
        LxStatus::StaleResult
    );
    assert_eq!(inner.generation, generation);
    assert!(inner.pending_navigation.is_some());
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}
