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
            kick_promotion(&host, &target);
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
            let status = if mode == 2 {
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
