//! Published tokens and projection slots use their existing identity gates before voting.
use super::*;

fn saved_preferences(
    host: &Host,
    dir: &std::path::Path,
) -> Vec<learning::preferences::PreferenceRow> {
    host.inner().engine.persist().unwrap();
    learning::tsv::read::load(&dir.join("learning"))
        .0
        .preferences
}

#[test]
fn published_l2_selection_intent_votes_once_and_legacy_is_passive() {
    for mode in [0, 1, 2] {
        let (host, dir) = Host::with_learning("hao");
        let stamp = host.prepare();
        let result = host.result(&stamp, L2_ONLY_WORD);
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
        let generation = host.inner().generation;
        let mut out = ptr::null();
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0,
                    token,
                    generation + 1,
                    1,
                    &mut out,
                )
            },
            LxStatus::StaleResult
        );
        assert_eq!(host.inner().generation, generation);
        let status = if mode == 2 {
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate(host.0, token, generation, &mut out)
            }
        } else {
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0, token, generation, mode, &mut out,
                )
            }
        };
        assert_eq!(status, LxStatus::Ok);
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0,
                    token,
                    generation + 1,
                    1,
                    &mut out,
                )
            },
            LxStatus::StaleResult
        );
        let rows = saved_preferences(&host, dir.path());
        assert_eq!(rows.len(), usize::from(mode == 1));
        if mode == 1 {
            assert_eq!(rows[0].text, L2_ONLY_WORD);
            assert_eq!(rows[0].count, 1);
        }
    }
}

#[test]
fn projection_selection_carries_intent_for_l1_and_l2_targets() {
    for is_token in [false, true] {
        for mode in [0, 1, 2] {
            let (host, dir) = Host::with_learning("hao");
            let target = if is_token {
                L2_ONLY_WORD.to_owned()
            } else {
                second_l1_text(&host)
            };
            kick_promotion(&host, &second_l1_text(&host));
            apply_pending(&host);
            let generation = host.inner().generation;
            let (revision, stable) = {
                let inner = host.inner();
                let projection = inner.l2_projection.as_ref().unwrap();
                let slot = projection.slots.iter().find(|s| s.ai_promoted).unwrap();
                (projection.display_revision, slot.stable_id)
            };
            let mut out = ptr::null();
            assert_eq!(
                unsafe {
                    crate::ai_abi::lx_host_select_l2_promotion_target_with_intent(
                        host.0,
                        generation,
                        revision + 1,
                        stable,
                        1,
                        &mut out,
                    )
                },
                LxStatus::StaleResult
            );
            assert_eq!(host.inner().generation, generation);
            let token = host.inner().overlay_token_ids()[0];
            let status = if is_token {
                unsafe {
                    if mode == 2 {
                        crate::ai_abi::lx_host_select_l2_candidate(
                            host.0, token, generation, &mut out,
                        )
                    } else {
                        crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                            host.0, token, generation, mode, &mut out,
                        )
                    }
                }
            } else if mode == 2 {
                unsafe {
                    crate::ai_abi::lx_host_select_l2_promotion_target(
                        host.0, generation, revision, stable, &mut out,
                    )
                }
            } else {
                unsafe {
                    crate::ai_abi::lx_host_select_l2_promotion_target_with_intent(
                        host.0, generation, revision, stable, mode, &mut out,
                    )
                }
            };
            assert_eq!(status, LxStatus::Ok);
            assert_eq!(
                unsafe {
                    crate::ai_abi::lx_host_select_l2_promotion_target_with_intent(
                        host.0,
                        generation + 1,
                        revision,
                        stable,
                        1,
                        &mut out,
                    )
                },
                LxStatus::StaleResult
            );
            let rows = saved_preferences(&host, dir.path());
            assert_eq!(rows.len(), usize::from(mode == 1), "token={is_token}");
            if mode == 1 {
                assert_eq!(rows[0].text, target);
                assert_eq!(rows[0].count, 1);
            }
        }
    }
}

const DICTIONARY: &str = "好\thao\t100000\n号\thao\t500\n浩\thao\t10\n豪\thao\t5\n耗\thao\t1\n";

fn publish_new_word(host: &Host) -> u64 {
    publish_supplement(host, "hao hao", "浩耗")
}

fn publish_supplement(host: &Host, reading: &str, word: &str) -> u64 {
    let mut request = host.envelope();
    request.payload.normalized_pinyin = reading.into();
    let stamp = host.dispatch(request).stamp;
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    let raw = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: word.into(),
            pinyin: reading.into(),
            model_confidence_bps: 0,
            evidence: None,
        }],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    };
    let result = raw
        .validate_locally(&stamp, &stamp, None, &[], |c, s| {
            host.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap();
    assert_eq!(host.deliver(result.as_result()).0, LxStatus::Ok);
    host.inner().l2_overlay.as_ref().unwrap().token_ids[0]
}

fn reopen_without_ai(dir: &std::path::Path, threshold: u32) -> (engine::Engine, Option<usize>) {
    let learner =
        learning::FileLearner::open(&dir.join("learning"), learning::LearnerConfig::default());
    let mut e = engine::Engine::new(
        engine::Base::from_tsv(DICTIONARY).unwrap(),
        engine::EngineConfig::default(),
    )
    .with_learner(Box::new(learner));
    e.set_selection_threshold(engine::SelectionThreshold::try_from(threshold).unwrap());
    for b in b"haohao" {
        e.handle(engine::KeyEvent::Char(*b));
    }
    let at = e
        .candidates(0, usize::MAX)
        .iter()
        .position(|c| e.resolve(&c.text) == "浩耗");
    (e, at)
}

#[test]
fn new_ai_entry_needs_later_votes() {
    let (host, dir) = Host::with_dictionary_inner("haohao", DICTIONARY, true);
    let token = publish_new_word(&host);
    let generation = host.inner().generation;
    let mut out = ptr::null();
    assert_eq!(
        unsafe {
            crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                host.0, token, generation, 1, &mut out,
            )
        },
        LxStatus::Ok
    );
    host.inner().engine.persist().unwrap();
    drop(host);
    let mut ranks = Vec::new();
    for _ in 0..3 {
        let (mut e, at) = reopen_without_ai(dir.path(), 2);
        let at = at.unwrap();
        ranks.push(at);
        if ranks.len() < 3 {
            assert_eq!(
                e.handle_with_selection_intent(
                    engine::KeyEvent::Select(at as u32),
                    engine::SelectionIntent::Explicit
                )
                .commit
                .as_deref(),
                Some("浩耗")
            );
            e.persist().unwrap();
        }
    }
    assert_eq!(ranks, [1, 1, 0]);
}

#[test]
fn new_ai_entry_requires_explicit_learning_even_when_promotion_is_paused() {
    for (intent, enabled, threshold) in [(0, true, 2), (1, false, 2), (1, true, 0), (1, true, 1)] {
        let (host, dir) = Host::with_dictionary_inner("haohao", DICTIONARY, true);
        let e = &mut host.inner().engine;
        e.reset();
        e.set_selection_threshold(engine::SelectionThreshold::try_from(threshold).unwrap());
        e.set_learning(enabled);
        for b in b"haohao" {
            e.handle(engine::KeyEvent::Char(*b));
        }
        let token = publish_new_word(&host);
        let generation = host.inner().generation;
        let mut out = ptr::null();
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_with_intent(
                    host.0, token, generation, intent, &mut out,
                )
            },
            LxStatus::Ok
        );
        assert!(saved_preferences(&host, dir.path()).is_empty());
        let rows = learning::tsv::read::load(&dir.path().join("learning")).0;
        let admitted = enabled && intent == 1;
        assert_eq!(rows.expressions.len(), usize::from(admitted));
        drop(host);
        let (mut reopened, at) = reopen_without_ai(dir.path(), threshold);
        assert_eq!(at, admitted.then_some(1));
        if let Some(at) = at {
            assert_eq!(
                reopened
                    .handle_with_selection_intent(
                        engine::KeyEvent::Select(at as u32),
                        engine::SelectionIntent::Explicit
                    )
                    .commit
                    .as_deref(),
                Some("浩耗")
            );
            reopened.persist().unwrap();
            assert_eq!(
                reopen_without_ai(dir.path(), 2).1,
                Some(usize::from(threshold == 0))
            );
        }
    }
}

#[test]
fn deferred_l2_token_is_consumed_before_learning_and_cannot_authorize_the_write() {
    for accepted in [0, 1] {
        let (host, _dir) = Host::with_learning("hao");
        let stamp = host.prepare();
        assert_eq!(
            host.deliver(&host.result(&stamp, L2_ONLY_WORD)).0,
            LxStatus::Ok
        );
        let token = host.inner().overlay_token_ids()[0];
        let generation = host.inner().generation;
        let mut out = ptr::null();
        let mut receipt = 0;
        // SAFETY: The fixture owns the live handle and both disjoint outputs.
        assert_eq!(
            unsafe {
                crate::ai_abi::lx_host_select_l2_candidate_deferred(
                    host.0,
                    token,
                    generation,
                    1,
                    &mut out,
                    &mut receipt,
                )
            },
            LxStatus::Ok
        );
        assert_ne!(receipt, 0);
        assert_eq!(host.inner().engine.learning_statistics().counts, 0);
        assert!(host.inner().engine.last_commit().is_none());
        assert!(host.inner().engine.preview_l2_candidate(token).is_err());
        let mut stale = receipt;
        // SAFETY: Replay the original identity with separate writable outputs.
        let replay = unsafe {
            crate::lx_host_select_l2_candidate_deferred(
                host.0, token, generation, 1, &mut out, &mut stale,
            )
        };
        assert_eq!(replay, LxStatus::StaleResult);
        assert!(out.is_null());
        assert_eq!(stale, 0);
        let finish = |id| unsafe { crate::host::lx_host_finish_selection(host.0, id, accepted) };
        assert_eq!(finish(token), LxStatus::StaleResult);
        assert_eq!(finish(receipt), LxStatus::Ok);
        assert_eq!(finish(receipt), LxStatus::StaleResult);
        assert_eq!(host.inner().engine.learning_statistics().counts, accepted);
        assert_eq!(host.inner().engine.last_commit().is_some(), accepted == 1);
    }
}

fn write_new_supplement(
    keys: &str,
    reading: &str,
    word: &str,
    accepted: u32,
) -> learning::tsv::Rows {
    let (host, dir) = Host::with_learning(keys);
    let candidate = publish_supplement(&host, reading, word);
    let generation = host.inner().generation;
    let mut frame = ptr::null();
    let mut receipt = 0;
    // SAFETY: The fixture owns the live handle and both disjoint outputs.
    assert_eq!(
        unsafe {
            crate::lx_host_select_l2_candidate_deferred(
                host.0,
                candidate,
                generation,
                1,
                &mut frame,
                &mut receipt,
            )
        },
        LxStatus::Ok
    );
    // A locally proven character can be absent from the fixture lexicon, so its text
    // must be checked on the frame, independently of the engine's last dictionary word.
    let commit = unsafe { (*frame).commit };
    assert_eq!(
        unsafe { std::slice::from_raw_parts(commit.ptr, commit.len as usize) },
        word.as_bytes()
    );
    assert_eq!(
        unsafe { crate::host::lx_host_finish_selection(host.0, receipt, accepted) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { crate::host::lx_host_persist(host.0) },
        LxStatus::Ok
    );
    learning::tsv::read::load(&dir.path().join("learning")).0
}

#[test]
fn unknown_character_cannot_authorize_an_unproved_reading_after_deferred_commit() {
    for text in ["好倪", "倪浩"] {
        let rows = write_new_supplement("nihao", "ni hao", text, 1);
        assert_eq!(rows.tick, 1);
        assert!(rows.counts.iter().any(|row| row.text == text));
        assert!(rows.preferences.is_empty());
        assert!(rows.words.is_empty());
        assert!(rows.expressions.is_empty(), "{text}");
        assert!(rows.dated_expressions.is_empty());
    }
}

#[test]
fn new_single_character_supplement_has_no_first_vote_or_personal_phrase() {
    let rows = write_new_supplement("ni", "ni", "倪", 1);
    assert_eq!(rows.tick, 1);
    assert!(rows.counts.iter().any(|row| row.text == "倪"));
    assert!(rows.words.is_empty());
    assert!(rows.preferences.is_empty());
    assert!(rows.expressions.is_empty());
    assert!(rows.dated_expressions.is_empty());
}

#[test]
fn new_ai_phrase_is_admitted_only_after_a_verified_write_and_does_not_vote() {
    for accepted in [0, 1] {
        let rows = write_new_supplement("nihao", "ni hao", "泥耗", accepted);
        assert_eq!(rows.tick, accepted);
        assert!(rows.preferences.is_empty());
        assert_eq!(rows.expressions.len(), accepted as usize);
        if accepted == 1 {
            assert_eq!(rows.expressions[0].text, "泥耗");
        }
    }
}

#[test]
fn deactivation_and_secure_input_revoke_a_pending_write_without_another_key() {
    for secure in [false, true] {
        let (host, _dir) = Host::with_learning("hao");
        let identity = activate_local_l2(&host, 2);
        let (key_identity, _, _) = dispatch_local_l2_follow_up(&host, identity);
        let event = crate::LxEvent {
            size: size_of::<crate::LxEvent>() as u32,
            version: crate::LX_ABI_VERSION,
            kind: crate::LX_EV_SPACE,
            flags: 0,
            now_ms: 1300,
            arg0: 0,
            arg1: 0,
        };
        let mut out = ptr::null();
        let mut token = 0;
        // SAFETY: The live fixture and local ABI outputs are exclusively owned here.
        assert_eq!(
            unsafe {
                crate::host::lx_host_process_deferred(host.0, &event, 1, &mut out, &mut token)
            },
            LxStatus::Ok
        );
        assert_ne!(token, 0);
        let mut deactivate = 1u32.to_le_bytes().to_vec();
        deactivate.extend_from_slice(&key_identity.activation_token.to_le_bytes());
        deactivate.extend_from_slice(&4u32.to_le_bytes());
        let (kind, payload) = if secure {
            (11, wire_secure_payload())
        } else {
            (10, deactivate)
        };
        assert_eq!(
            process_wire_effects(
                &host,
                crate::ai_host::to_lx_identity(key_identity),
                kind,
                1350,
                &payload
            )
            .0,
            LxStatus::Ok
        );
        assert_eq!(
            unsafe { crate::host::lx_host_finish_selection(host.0, token, 1) },
            LxStatus::StaleResult
        );
        assert_eq!(host.inner().engine.learning_statistics().tick, 0);
    }
}

#[test]
fn deferred_starred_l1_selection_still_votes_as_an_ordinary_candidate() {
    let (host, dir) = Host::with_learning("hao");
    let target = second_l1_text(&host);
    kick_promotion(&host, &target);
    apply_pending(&host);
    let generation = host.inner().generation;
    let (revision, stable) = {
        let projection = host.inner().l2_projection.as_ref().unwrap();
        let slot = projection.slots.iter().find(|s| s.ai_promoted).unwrap();
        (projection.display_revision, slot.stable_id)
    };
    let mut frame = ptr::null();
    let mut receipt = 0;
    // SAFETY: No projection borrow crosses this call, and the outputs are disjoint.
    let status = unsafe {
        crate::lx_host_select_l2_promotion_target_deferred(
            host.0,
            generation,
            revision,
            stable,
            1,
            &mut frame,
            &mut receipt,
        )
    };
    assert_eq!(status, LxStatus::Ok);
    // kick_promotion committed one source word to establish context.
    assert_eq!(host.inner().engine.learning_statistics().tick, 1);
    assert_eq!(
        unsafe { crate::lx_host_finish_selection(host.0, receipt, 1) },
        LxStatus::Ok
    );
    assert_eq!(host.inner().engine.learning_statistics().tick, 2);
    let rows = saved_preferences(&host, dir.path());
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, target);
    assert_eq!(rows[0].count, 1);
}
