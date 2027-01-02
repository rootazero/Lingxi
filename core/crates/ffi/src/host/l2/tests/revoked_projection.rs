use super::*;
use crate::host::{DecodedEvent, process_decoded};

const DICT: &str = "好好好\thao hao hao\t10000\n号号号\thao hao hao\t5000\n浩浩浩\thao hao hao\t10\n好\thao\t100\n浩\thao\t10\n号\thao\t20\n";
const TARGET: &str = "浩浩浩";

fn promoted_host(token: bool) -> Host {
    let host = Host::with_dictionary("haohaohao", DICT);
    if token {
        let inner = host.inner();
        let baseline = inner
            .engine
            .candidates(0, usize::MAX)
            .into_iter()
            .take_while(|c| inner.engine.resolve(&c.text) != TARGET)
            .collect();
        inner.override_candidates_for_test(baseline);
        inner.ensure_candidates().unwrap();
    }
    let baseline = baseline_texts(&host);
    assert_eq!(baseline[0], "好好好");
    assert_eq!(baseline.iter().any(|s| s == TARGET), !token, "{baseline:?}");
    host
}

fn install(host: &Host, request: &DispatchedL2Request) {
    assert_eq!(deliver_promotion(host, request, 950), LxStatus::Ok);
    if host.inner().promotion_pending() {
        apply_pending(host);
    } else {
        host.inner().publish().unwrap();
    }
    assert_eq!(highlighted(host), "好好好");
}

fn deliver_promotion(host: &Host, request: &DispatchedL2Request, now_ms: u64) -> LxStatus {
    let stamp = &request.stamp;
    let pinyin = "hao hao hao";
    let response = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: TARGET.into(),
            pinyin: pinyin.into(),
            model_confidence_bps: 0,
            evidence: None,
        }],
        associations: vec![],
        sentence_candidate: None,
        decision: Some(promote_claim(stamp, TARGET, pinyin, "")),
    };
    let validated = response
        .validate_locally(stamp, stamp, None, &[], |c, s| {
            host.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap();
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    host.deliver_with_identity_at(validated.as_result(), request.identity, now_ms)
        .0
}

fn highlighted(host: &Host) -> String {
    // SAFETY: Copy the current frame's visible selection before the next host call.
    unsafe {
        let frame = &*host.inner().store.current();
        let index = frame.highlight - frame.window_start;
        assert!(index < frame.candidate_count);
        let text = (*frame.candidates_ptr.add(index as usize)).text;
        String::from_utf8(std::slice::from_raw_parts(text.ptr, text.len as usize).to_vec()).unwrap()
    }
}

fn process(host: &Host, event: DecodedEvent) -> String {
    let frame = process_decoded(host.inner(), event, engine::SelectionIntent::Passive).unwrap();
    // SAFETY: No intervening call can invalidate the returned frame or its commit.
    unsafe {
        let text = (*frame).commit;
        if text.len == 0 {
            return String::new();
        }
        String::from_utf8(std::slice::from_raw_parts(text.ptr, text.len as usize).to_vec()).unwrap()
    }
}

fn verify_stale_selection(token: bool, event: impl FnOnce(u32) -> DecodedEvent) {
    let host = promoted_host(token);
    let count = baseline_texts(&host).len();
    let identity = activate_local_l2(&host, 2);
    let (key, request, follow) = dispatch_initial_local_l2(&host, identity);
    install(&host, &request);
    assert_eq!(projected_texts(&host).len(), count);
    dispatch_follow_up(&host, key, &request, follow);
    assert!(!host.inner().projection_active());
    assert_eq!(highlighted(&host), "好好好");
    assert_eq!(process(&host, event(count as u32)), "");
    let restored = highlighted(&host);
    assert_eq!(restored, "好好好");
    assert_eq!(
        process(&host, DecodedEvent::Space { now_ms: 1302 }),
        restored
    );
}

#[test]
fn space_after_follow_up_refreshes_before_commit() {
    verify_stale_selection(false, |_| DecodedEvent::Space { now_ms: 1301 });
}

#[test]
fn click_after_follow_up_refreshes_before_commit() {
    verify_stale_selection(false, |_| DecodedEvent::Select {
        index: 0,
        now_ms: 1301,
    });
}

#[test]
fn expired_supplement_cannot_commit_after_follow_up() {
    let host = promoted_host(true);
    let (key, request, follow) = dispatch_initial_local_l2(&host, activate_local_l2(&host, 2));
    install(&host, &request);
    let token = host.inner().overlay_token_ids()[0];
    dispatch_follow_up(&host, key, &request, follow);
    let inner = host.inner();
    assert_eq!(
        inner.select_l2_candidate_with_intent(
            token,
            inner.generation,
            engine::SelectionIntent::Explicit
        ),
        Err(LxStatus::StaleResult)
    );
    assert!(inner.engine.last_commit().is_none());
}

#[test]
fn still_published_promotion_is_selectable() {
    for token in [false, true] {
        for event in [
            DecodedEvent::Space { now_ms: 951 },
            DecodedEvent::Select {
                index: 0,
                now_ms: 951,
            },
        ] {
            let host = promoted_host(token);
            let (_, request, _) = dispatch_initial_local_l2(&host, activate_local_l2(&host, 2));
            install(&host, &request);
            let shown = highlighted(&host);
            assert_eq!(process(&host, event), shown);
        }
    }
}

fn verify_restored_target(token: bool, delta: i16) {
    let host = promoted_host(token);
    let baseline = baseline_texts(&host);
    let (_, request, _) = dispatch_initial_local_l2(&host, activate_local_l2(&host, 2));
    install(&host, &request);
    let navigate = |delta| DecodedEvent::MoveSelection { delta, now_ms: 960 };
    assert_eq!(process(&host, navigate(delta)), "");
    let selected = highlighted(&host);
    let expected = if delta == 0 { &baseline[0] } else { &selected };
    if delta == 1 {
        assert_eq!(expected, &baseline[1]);
    }
    let old_start = host.inner().window_start;
    host.inner().clear_l2_projection();
    assert_eq!(process(&host, navigate(0)), "");
    assert_eq!(highlighted(&host), *expected);
    let base = baseline.iter().position(|text| text == expected).unwrap() as u32;
    assert_eq!(host.inner().window_start, old_start.min(base));
    assert_eq!(
        process(&host, DecodedEvent::Space { now_ms: 970 }),
        *expected
    );
}

#[test]
fn revoked_l1_keeps_navigated_target() {
    verify_restored_target(false, 1);
    verify_restored_target(false, 2);
}

#[test]
fn revoked_token_keeps_navigated_target() {
    verify_restored_target(true, 1);
    verify_restored_target(true, 2);
}

#[test]
fn revoked_first_slot_returns_to_baseline_default() {
    verify_restored_target(false, 0);
    verify_restored_target(true, 0);
}

#[test]
fn zero_delta_republishes_revoked_view_without_cancelling_follow_up() {
    let host = promoted_host(false);
    let (key, request, follow) = dispatch_initial_local_l2(&host, activate_local_l2(&host, 2));
    install(&host, &request);
    // Set up a navigated view without emitting the separate user navigation event
    // that would already have cancelled the scheduled follow-up.
    host.inner().page_size = 3;
    assert!(host.inner().move_selection(2).unwrap());
    host.inner().publish().unwrap();
    let target = highlighted(&host);
    assert_eq!(target, TARGET);
    let second = dispatch_follow_up(&host, key, &request, follow);
    let generation = host.inner().generation;
    let epoch = host.inner().navigation_epoch;
    assert_eq!(
        process(
            &host,
            DecodedEvent::MoveSelection {
                delta: 0,
                now_ms: 1301
            }
        ),
        ""
    );
    assert_eq!(host.inner().generation, generation);
    assert_eq!(highlighted(&host), target);
    assert_eq!(deliver_promotion(&host, &second, 1320), LxStatus::Ok);
    apply_pending(&host);
    assert_eq!(highlighted(&host), target);
    assert_eq!(host.inner().navigation_epoch, epoch);
}

#[test]
fn zero_delta_without_revocation_still_cancels_follow_up() {
    let host = promoted_host(false);
    let (_, _, second) = dispatch_local_l2_follow_up(&host, activate_local_l2(&host, 2));
    assert_eq!(
        process(
            &host,
            DecodedEvent::MoveSelection {
                delta: 0,
                now_ms: 1301
            }
        ),
        ""
    );
    assert_eq!(
        deliver_promotion(&host, &second, 1320),
        LxStatus::StaleResult
    );
    assert!(!host.inner().promotion_pending());
}
