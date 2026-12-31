//! Bounded AI observation never truncates the authoritative native L1 baseline.
use super::*;

const TARGET: &str = "星湾来客";
const KEYS: &str = "xingwanlaike";
const READING: &str = "xing wan lai ke";

fn large_host() -> Host {
    // Original synthetic words, not entries copied from a production dictionary.
    let mut dictionary = format!("{TARGET}\t{READING}\t1\n");
    for index in 0..ai::MAX_CANDIDATE_ITEMS + 16 {
        let last = char::from_u32(0x4e00 + index as u32).unwrap();
        dictionary.push_str(&format!("星湾来{last}\t{READING}\t1000\n"));
    }
    let host = Host::with_dictionary(KEYS, &dictionary);
    let baseline = projected_texts(&host);
    assert!(baseline.len() > ai::MAX_CANDIDATE_ITEMS);
    assert!(baseline.iter().position(|text| text == TARGET).unwrap() >= ai::MAX_CANDIDATE_ITEMS);
    host
}

fn prepare(host: &Host, promote: bool) -> L2Result {
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = READING.into();
    let stamp = host.dispatch(envelope).stamp;
    host.inner()
        .set_first_row_count(host.inner().generation, 2)
        .unwrap();
    let response = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: TARGET.into(),
            pinyin: READING.into(),
            model_confidence_bps: 9000,
            evidence: None,
        }],
        associations: vec![],
        sentence_candidate: None,
        decision: promote.then(|| promote_claim(&stamp, TARGET, READING, "")),
    };
    response
        .validate_locally(&stamp, &stamp, None, &[], |claim, registration| {
            host.inner()
                .engine
                .prove_l2_candidate(claim, registration)
                .ok()
        })
        .unwrap()
        .as_result()
        .clone()
}

#[test]
fn large_l1_snapshot_is_bounded_without_changing_native_candidates() {
    let host = large_host();
    let baseline = projected_texts(&host);
    let snapshot = host.inner().l2_snapshot().unwrap();
    assert_eq!(snapshot.candidates().len(), ai::MAX_CANDIDATE_ITEMS);
    let observed: Vec<_> = snapshot
        .candidates()
        .iter()
        .map(|item| item.text())
        .collect();
    assert_eq!(observed, baseline[..ai::MAX_CANDIDATE_ITEMS]);
    assert_eq!(projected_texts(&host), baseline);
}

#[test]
fn large_l1_publishes_selectable_supplement_and_compact_full_length() {
    let host = large_host();
    // Only a genuinely absent word receives a supplement token.
    let inner = host.inner();
    let candidates = inner
        .engine
        .candidates(0, usize::MAX)
        .into_iter()
        .filter(|c| inner.engine.resolve(&c.text) != TARGET)
        .collect();
    inner.override_candidates_for_test(candidates);
    let baseline = projected_texts(&host);
    let result = prepare(&host, false);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let inner = host.inner();
    let view = inner.l2_overlay.as_ref().unwrap();
    assert_eq!(
        view.l1_prefix,
        (0..ai::MAX_CANDIDATE_ITEMS as u32).collect::<Vec<_>>()
    );
    assert!(view.displaced_l1.is_empty());
    assert_eq!(view.append_index as usize, baseline.len());
    let encoded = crate::ai_wire::l2_overlay::encode_l2_overlay(view).unwrap();
    assert_eq!(
        crate::ai_wire::l2_overlay::decode_l2_overlay(&encoded).unwrap(),
        *view
    );
    let token = view.token_ids[0];
    assert_eq!(projected_texts(&host), baseline);
    let frame = host
        .inner()
        .select_l2_candidate_with_intent(
            token,
            host.inner().generation,
            engine::SelectionIntent::Passive,
        )
        .unwrap();
    // SAFETY: This test owns the host and consumes the latest frame before any mutation.
    let bytes =
        unsafe { core::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize) };
    assert_eq!(std::str::from_utf8(bytes).unwrap(), TARGET);
}

#[test]
fn large_l1_marks_deep_native_target_once_and_commits_the_same_word() {
    let host = large_host();
    let baseline = projected_texts(&host);
    let target_index = baseline.iter().position(|text| text == TARGET).unwrap();
    let result = prepare(&host, true);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    assert_eq!(
        host.inner().promoted_l2.as_ref().unwrap().l1_index,
        Some(target_index as u32)
    );
    assert!(
        host.inner().overlay_token_ids().is_empty(),
        "deep native target is not a new L2 token"
    );
    apply_pending(&host);
    assert_eq!(projected_texts(&host), baseline);
    let inner = host.inner();
    assert!(inner.l2_projection.as_ref().unwrap().slots[target_index].ai_promoted);
    let target = inner.selection_target(target_index as u32).unwrap();
    let frame = inner
        .commit_target_with_intent(target, engine::SelectionIntent::Passive)
        .unwrap();
    // SAFETY: Test-owned host; no call occurs while reading the returned frame.
    let bytes =
        unsafe { core::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize) };
    assert_eq!(std::str::from_utf8(bytes).unwrap(), TARGET);
}

#[test]
fn large_l1_tail_change_rejects_old_result_even_when_observation_digest_matches() {
    let host = large_host();
    let result = prepare(&host, false);
    let before = snapshot_digest(&host.inner().l2_snapshot().unwrap());
    let inner = host.inner();
    let mut changed = inner.cached_candidate_snapshot.clone().unwrap();
    let len = changed.len();
    changed.swap(len - 2, len - 1);
    inner.override_candidates_for_test(changed);
    inner.ensure_candidates().unwrap();
    assert_eq!(snapshot_digest(&inner.l2_snapshot().unwrap()), before);
    assert_ne!(
        inner.ai.candidate_revision(),
        Some(result.request.l1_revision)
    );
    assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
    assert!(host.inner().l2_overlay.is_none());
}
