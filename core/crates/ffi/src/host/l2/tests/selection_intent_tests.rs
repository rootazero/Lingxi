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
    let mut request = host.envelope();
    request.payload.normalized_pinyin = "hao hao".into();
    let stamp = host.dispatch(request).stamp;
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    let raw = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: "浩耗".into(),
            pinyin: "hao hao".into(),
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
