//! Same-composition navigation must not revoke an already published supplement.
use super::*;

fn move_view(host: &Host, kind: u32, delta: u64, now_ms: u64) -> crate::LxFrame {
    let event = crate::LxEvent {
        size: size_of::<crate::LxEvent>() as u32,
        version: crate::LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms,
        arg0: 0,
        arg1: delta,
    };
    let mut frame = ptr::null();
    // SAFETY: The fixture exclusively owns the live handle and all local ABI pointers.
    assert_eq!(
        unsafe { crate::host::lx_host_process(host.0, &event, &mut frame) },
        LxStatus::Ok
    );
    // Only the scalar frame fields are used across ABI calls.
    unsafe { *frame }
}

fn promotion_snapshot(host: &Host, generation: u64) -> Vec<u8> {
    let mut out = bytes(&[]);
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_l2_promotion_snapshot(host.0, generation, &mut out) },
        LxStatus::Ok
    );
    unsafe { std::slice::from_raw_parts(out.ptr, out.len as usize) }.to_vec()
}

#[test]
fn late_result_preserves_frozen_selection_and_current_owner() {
    for a_first in [true, false] {
        let (host, dir) = Host::with_learning("hao");
        let source = committed_source(&host);
        hide_l2_only_words(&host);
        let identity = activate_local_l2(&host, 2);
        let (_, a, b) = dispatch_local_l2_follow_up(&host, identity);
        let before = host.inner().generation;
        assert_eq!(
            unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, before, 2) },
            LxStatus::Ok
        );
        let stale = host.result(&a, SECOND_L2_ONLY_WORD);
        let current = host.result_with(
            &b,
            L2_ONLY_WORD,
            Some(promote_claim(&b, L2_ONLY_WORD, "hao", &source)),
        );
        assert_eq!(stale.replacement_candidates.len(), 1);
        let anchor = Box::leak(source.into_boxed_str());
        host.inner().set_l2_promotion_calibration_measured(
            calibrated_profile(),
            ai::PromotionBudget::new(100, 0.05).unwrap(),
            vec![test_rule(anchor, L2_ONLY_WORD)],
        );
        if a_first {
            let (status, batch) = host.deliver_at(&stale, 1310);
            assert_eq!(status, LxStatus::StaleResult);
            assert!(batch.is_null(), "stale A must not publish effects");
            assert!(host.inner().l2_overlay.is_none());
            assert!(!host.inner().promotion_pending());
        }
        // Do not wait for A: the current request can immediately publish and mount B.
        assert_eq!(host.deliver_at(&current, 1320).0, LxStatus::Ok);
        let overlay = host
            .inner()
            .l2_overlay
            .clone()
            .expect("B publishes its token");
        assert_eq!(overlay.result.request, b);
        let token = overlay.token_ids[0];
        let mut frame = ptr::null();
        let (revision, stable_id) = pending_ids(&host);
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_apply_l2_promotion(
                    host.0, before, revision, stable_id, &mut frame,
                )
            },
            LxStatus::Ok
        );
        let order = projected_texts(&host);
        assert_eq!(order.first().map(String::as_str), Some(L2_ONLY_WORD));
        let installed = host.inner().l2_promotion_snapshot(before).unwrap();
        assert_eq!(
            installed.slots[0].target,
            crate::host::l2_promotion::SlotTarget::L2Token { token_id: token }
        );

        let nav = if a_first {
            move_view(&host, crate::LX_EV_MOVE_SELECTION, 1, 1330)
        } else {
            let page = move_view(&host, crate::LX_EV_MOVE_PAGE, 1, 1330);
            assert!(page.window_start > 0);
            let request = crate::LxViewRequest {
                size: size_of::<crate::LxViewRequest>() as u32,
                version: crate::LX_ABI_VERSION,
                expected_generation: page.generation,
                start: 0,
                highlight: 1,
                flags: 0,
                reserved0: 0,
            };
            assert_eq!(
                unsafe { crate::host::lx_host_set_view(host.0, &request, &mut frame) },
                LxStatus::Ok
            );
            unsafe { *frame }
        };
        assert_eq!(nav.highlight, 1);
        assert!(nav.generation > before);
        assert_eq!(
            host.inner().engine.l2_registration_stamp(),
            b.registration_stamp()
        );
        let rebound = host.inner().l2_promotion_snapshot(nav.generation).unwrap();
        assert_eq!(rebound.frame_generation, nav.generation);
        assert_eq!(rebound.display_revision, revision);
        assert_eq!(rebound.promoted_stable_id, stable_id);
        assert_eq!(rebound.stamp, b);
        assert_eq!(rebound.slots, installed.slots);
        let mut expected_overlay = overlay;
        expected_overlay.frame_generation = nav.generation;
        assert_eq!(host.inner().l2_overlay.as_ref(), Some(&expected_overlay));

        let snapshot = promotion_snapshot(&host, nav.generation);
        if !a_first {
            let (status, batch) = host.deliver_at(&stale, 1340);
            assert_eq!(status, LxStatus::StaleResult);
            assert!(batch.is_null(), "stale A must not publish effects");
        }
        assert_eq!(promotion_snapshot(&host, nav.generation), snapshot);
        assert_eq!(host.inner().l2_overlay.as_ref(), Some(&expected_overlay));
        assert_eq!(projected_texts(&host), order);
        assert_eq!(
            unsafe { crate::host::lx_host_current_frame(host.0, &mut frame) },
            LxStatus::Ok
        );
        let rendered = unsafe { &*frame };
        assert_eq!(
            (
                rendered.generation,
                rendered.window_start,
                rendered.highlight
            ),
            (nav.generation, nav.window_start, nav.highlight)
        );

        // The original UI payload is stale despite the retained canonical token.
        let select = |generation, out| unsafe {
            crate::ai_abi::lx_host_select_l2_promotion_target_with_intent(
                host.0, generation, revision, stable_id, 1, out,
            )
        };
        assert_eq!(select(before, &mut frame), LxStatus::StaleResult);
        assert_eq!(select(nav.generation, &mut frame), LxStatus::Ok);
        let commit = unsafe { (*frame).commit };
        assert_eq!(
            unsafe { std::slice::from_raw_parts(commit.ptr, commit.len as usize) },
            L2_ONLY_WORD.as_bytes()
        );
        let after_commit = host.inner().generation;
        assert_eq!(select(after_commit, &mut frame), LxStatus::StaleResult);
        host.inner().engine.persist().unwrap();
        let rows = learning::tsv::read::load(&dir.path().join("learning"))
            .0
            .preferences;
        assert_eq!(rows.len(), 1);
        assert_eq!((rows[0].text.as_str(), rows[0].count), (L2_ONLY_WORD, 1));
    }
}

#[test]
fn unpromoted_supplement_can_be_selected_after_public_navigation() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let before = host.inner().generation;
    let token = host.inner().overlay_token_ids()[0];
    assert!(!host.inner().promotion_pending());
    let nav = move_view(&host, crate::LX_EV_MOVE_SELECTION, 1, 120);
    assert!(nav.generation > before);
    let select = |generation, out| unsafe {
        crate::ai_abi::lx_host_select_l2_candidate_with_intent(host.0, token, generation, 1, out)
    };
    let mut frame = ptr::null();
    assert_eq!(select(before, &mut frame), LxStatus::StaleResult);
    assert_eq!(select(nav.generation, &mut frame), LxStatus::Ok);
    assert_eq!(
        host.inner().engine.last_commit().unwrap().text,
        L2_ONLY_WORD
    );
}
#[test]
fn public_focus_exit_revokes_published_token_at_current_generation() {
    let host = Host::new();
    let identity = activate_local_l2(&host, 2);
    let (key_identity, _, stamp) = dispatch_local_l2_follow_up(&host, identity);
    let generation = host.inner().generation;
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_set_first_row_count(host.0, generation, 2) },
        LxStatus::Ok
    );
    assert_eq!(
        host.deliver_at(&host.result(&stamp, L2_ONLY_WORD), 1320).0,
        LxStatus::Ok
    );
    let token = host.inner().overlay_token_ids()[0];
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());

    let mut deactivate = 1u32.to_le_bytes().to_vec();
    deactivate.extend_from_slice(&key_identity.activation_token.to_le_bytes());
    deactivate.extend_from_slice(&4u32.to_le_bytes()); // Reason::Deactivate
    assert_eq!(
        process_wire_effects(
            &host,
            crate::ai_host::to_lx_identity(key_identity),
            10,
            1350,
            &deactivate
        )
        .0,
        LxStatus::Ok
    );
    // Runtime rejection can also return Ok with an empty batch. Revocation of the
    // mounted overlay and its Engine token proves the lifecycle event was accepted.
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().engine.preview_l2_candidate(token).is_err());
    let mut frame = ptr::null();
    assert_eq!(
        unsafe { crate::host::lx_host_current_frame(host.0, &mut frame) },
        LxStatus::Ok
    );
    let current = unsafe { (*frame).generation };
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                host.0, token, current, 1, &mut frame,
            )
        },
        LxStatus::StaleResult
    );
}

#[test]
fn public_scheme_change_revokes_published_token_at_current_generation() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(
        host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
        LxStatus::Ok
    );
    let before = host.inner().generation;
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    assert_eq!(
        unsafe { crate::host::lx_host_set_scheme(host.0, 1) },
        LxStatus::Ok
    );
    let current = host.inner().generation;
    assert!(current > before);
    assert!(host.inner().l2_overlay.is_none());
    let mut frame = ptr::null();
    assert_ne!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                host.0, token, current, 1, &mut frame,
            )
        },
        LxStatus::Ok
    );
}

#[test]
fn navigation_freezes_late_delivery_even_when_the_view_tuple_does_not_change() {
    for delta in [0, 1] {
        let host = Host::new();
        let request = host.prepare();
        let result = host.result(&request, L2_ONLY_WORD);
        move_view(&host, crate::LX_EV_MOVE_SELECTION, delta, 1);
        assert!(host.inner().l2_input.is_none());
        assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().publish().is_ok());
    }
}

#[test]
fn late_apply_after_navigation_is_frozen() {
    use crate::ai_wire::l2_promotion_wire::{FLAG_INSTALLED, FLAG_PENDING, decode_readiness};
    let host = Host::new();
    kick_promotion(&host, L2_ONLY_WORD);
    let before = host.inner().generation;
    let (revision, stable_id) = pending_ids(&host);
    let nav = move_view(&host, crate::LX_EV_MOVE_SELECTION, 0, 1);
    assert_eq!(
        nav.generation, before,
        "a same-view interaction still freezes readiness"
    );
    let mut out = bytes(&[]);
    assert_eq!(
        unsafe { crate::ai_abi::lx_host_l2_promotion_readiness(host.0, nav.generation, &mut out) },
        LxStatus::Ok
    );
    let readiness =
        decode_readiness(unsafe { std::slice::from_raw_parts(out.ptr, out.len as usize) }).unwrap();
    assert_ne!(readiness.flags & FLAG_PENDING, 0);
    assert_eq!(readiness.flags & FLAG_INSTALLED, 0);
    assert_eq!(readiness.rejection, ai::PromotionRejection::Frozen.code());
    assert_eq!(
        (readiness.display_revision, readiness.stable_id),
        (revision, stable_id)
    );
    let mut frame = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_apply_l2_promotion(
                host.0,
                nav.generation,
                revision,
                stable_id,
                &mut frame,
            )
        },
        LxStatus::StaleResult
    );
    assert!(host.inner().l2_projection.is_none());
}
