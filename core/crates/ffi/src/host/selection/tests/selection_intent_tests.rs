//! Real trusted L1/correction records carry the action's intent through the C boundary.
use super::*;

#[test]
fn v2_selection_intent_reaches_both_trusted_target_domains_once() {
    for correction in [false, true] {
        for (mode, accepted, votes) in [
            (0, None, 0),
            (1, None, 1),
            (2, None, 0),
            (1, Some(0), 0),
            (1, Some(1), 1),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let (host, _log) = setup();
            {
                let inner = unsafe { &mut *host.cast::<LxHostInner>() };
                inner.engine = correction_engine("quanpin").with_learner(Box::new(
                    learning::FileLearner::open(dir.path(), learning::LearnerConfig::default()),
                ));
                inner
                    .engine
                    .set_selection_threshold(engine::SelectionThreshold::try_from(2).unwrap());
                for key in if correction { b"nihap" } else { b"nihao" } {
                    inner
                        .handle_key(engine::KeyEvent::Char(*key), false)
                        .unwrap();
                }
            }
            let (identity, payload) = install(host, correction);
            let ev = event(identity, &payload);
            let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
            let mut frame = core::ptr::null();
            assert_eq!(
                unsafe {
                    crate::ai_abi::lx_host_select_candidate_v2_with_intent(
                        host, &ev, 99, &mut frame,
                    )
                },
                LxStatus::InvalidArgument
            );
            assert_eq!(
                unsafe { (*host.cast::<LxHostInner>()).generation },
                generation
            );
            if let Some(accepted) = accepted {
                let mut token = 0;
                // SAFETY: The fixture owns the handle, event payload and disjoint outputs.
                let status = unsafe {
                    crate::lx_host_select_candidate_v2_deferred(
                        host, &ev, mode, &mut frame, &mut token,
                    )
                };
                assert_eq!(status, LxStatus::Ok);
                assert!(!frame.is_null());
                assert_eq!(
                    unsafe {
                        (*host.cast::<LxHostInner>())
                            .engine
                            .learning_statistics()
                            .tick
                    },
                    0
                );
                // The consumed trusted payload can no longer select, but its rejection
                // must leave the separate write acknowledgement available.
                let mut stale = token;
                let replay = unsafe {
                    crate::lx_host_select_candidate_v2_deferred(
                        host, &ev, mode, &mut frame, &mut stale,
                    )
                };
                assert_eq!(replay, LxStatus::StaleResult);
                assert!(frame.is_null());
                assert_eq!(stale, 0);
                assert_eq!(
                    unsafe { crate::lx_host_finish_selection(host, token, accepted) },
                    LxStatus::Ok
                );
            } else if mode == 2 {
                let mut copied = output(host);
                assert_eq!(
                    unsafe { lx_host_select_candidate_v2(host, &ev, &mut copied) },
                    LxStatus::Ok
                );
            } else {
                assert_eq!(
                    unsafe {
                        crate::ai_abi::lx_host_select_candidate_v2_with_intent(
                            host, &ev, mode, &mut frame,
                        )
                    },
                    LxStatus::Ok
                );
                assert!(!frame.is_null());
            }
            assert_eq!(
                unsafe {
                    crate::ai_abi::lx_host_select_candidate_v2_with_intent(host, &ev, 1, &mut frame)
                },
                LxStatus::StaleResult
            );
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.engine.persist().unwrap();
            let (rows, report) = learning::tsv::read::load(dir.path());
            assert!(report.blocked_files.is_empty());
            assert_eq!(rows.preferences.len(), votes);
            if votes == 1 {
                assert_eq!(rows.preferences[0].text, "你好");
                assert_eq!(rows.preferences[0].count, 1);
                assert_eq!(
                    rows.preferences[0].syllables,
                    vec![
                        engine::syllable_id("ni").unwrap(),
                        engine::syllable_id("hao").unwrap()
                    ]
                );
            }
            unsafe { lx_host_destroy(host) };
        }
    }
}
