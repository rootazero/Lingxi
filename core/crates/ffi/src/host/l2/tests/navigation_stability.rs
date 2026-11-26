//! Same-composition navigation must not revoke an already published supplement.
use super::*;

#[test]
fn published_overlay_survives_navigation_without_weakening_stale_generation_checks() {
    for exact_view in [false, true] {
        let (host, dir) = Host::with_learning("hao");
        let request = host.prepare();
        let result = host.result(&request, L2_ONLY_WORD);
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        let (before, token, registration) = {
            let inner = host.inner();
            (
                inner.generation,
                inner.l2_overlay.as_ref().unwrap().token_ids[0],
                inner.engine.l2_registration_stamp(),
            )
        };
        let mut frame = ptr::null();
        // SAFETY: The fixture exclusively owns the live handle and all local ABI pointers.
        let status = if exact_view {
            let view = crate::LxViewRequest {
                size: size_of::<crate::LxViewRequest>() as u32,
                version: crate::LX_ABI_VERSION,
                expected_generation: before,
                start: 0,
                highlight: 1,
                flags: 0,
                reserved0: 0,
            };
            unsafe { crate::host::lx_host_set_view(host.0, &view, &mut frame) }
        } else {
            let event = crate::LxEvent {
                size: size_of::<crate::LxEvent>() as u32,
                version: crate::LX_ABI_VERSION,
                kind: crate::LX_EV_MOVE_SELECTION,
                flags: 0,
                now_ms: 1,
                arg0: 0,
                arg1: 1,
            };
            unsafe { crate::host::lx_host_process(host.0, &event, &mut frame) }
        };
        assert_eq!(status, LxStatus::Ok);
        let current = host.inner().generation;
        assert!(current > before);
        assert_eq!(host.inner().engine.l2_registration_stamp(), registration);
        let (generation, tokens) = {
            let inner = host.inner();
            let view = inner
                .l2_overlay
                .as_ref()
                .expect("navigation revoked an unchanged-input L2 overlay");
            (view.frame_generation, view.token_ids.clone())
        };
        assert_eq!((generation, tokens), (current, vec![token]));
        // An old UI payload is still stale, despite the retained canonical token.
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0, token, before, 1, &mut frame,
                )
            },
            LxStatus::StaleResult
        );
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0, token, current, 1, &mut frame,
                )
            },
            LxStatus::Ok
        );
        let after_commit = host.inner().generation;
        assert_ne!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0,
                    token,
                    after_commit,
                    1,
                    &mut frame,
                )
            },
            LxStatus::Ok,
            "a committed token cannot be replayed even at the current generation"
        );
        host.inner().engine.persist().unwrap();
        let rows = learning::tsv::read::load(&dir.path().join("learning"))
            .0
            .preferences;
        assert_eq!(rows.len(), 1);
        assert_eq!((rows[0].text.as_str(), rows[0].count), (L2_ONLY_WORD, 1));
    }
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
        let event = crate::LxEvent {
            size: size_of::<crate::LxEvent>() as u32,
            version: crate::LX_ABI_VERSION,
            kind: crate::LX_EV_MOVE_SELECTION,
            flags: 0,
            now_ms: 1,
            arg0: 0,
            arg1: delta,
        };
        let mut frame = ptr::null();
        // SAFETY: Exclusive test handle and live fixed-layout local arguments.
        assert_eq!(
            unsafe { crate::host::lx_host_process(host.0, &event, &mut frame) },
            LxStatus::Ok
        );
        assert!(host.inner().l2_input.is_none());
        assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().publish().is_ok());
    }
}
