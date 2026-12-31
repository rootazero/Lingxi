//! Personal preference veto is independent of model calibration and L2.A admission.
use super::*;

const HABIT: &str = "星湾来客";
const MODEL: &str = "兴湾来客";
const KEYS: &str = "xingwanlaike";
const READING: &str = "xing wan lai ke";
const DICTIONARY: &str = "星湾来客\txing wan lai ke\t1000\n兴湾来客\txing wan lai ke\t1\n星\txing\t100\n兴\txing\t10\n湾\twan\t100\n来\tlai\t100\n客\tke\t100\n啊\ta\t100\n";

fn prepared(votes: usize, target: &str, extended: bool) -> (Host, tempfile::TempDir, L2Result) {
    prepared_with_context(votes, target, extended, None)
}

fn prepared_with_context(
    votes: usize,
    target: &str,
    extended: bool,
    context: Option<&str>,
) -> (Host, tempfile::TempDir, L2Result) {
    let (host, dir) = Host::with_dictionary_inner("", DICTIONARY, true);
    let inner = host.inner();
    for _ in 0..votes {
        for key in KEYS.bytes() {
            inner.engine.handle(engine::KeyEvent::Char(key));
        }
        let index = inner
            .engine
            .candidates(0, usize::MAX)
            .iter()
            .position(|candidate| inner.engine.resolve(&candidate.text) == HABIT)
            .unwrap();
        inner.engine.handle_with_selection_intent(
            engine::KeyEvent::Select(index as u32),
            engine::SelectionIntent::Explicit,
        );
    }
    inner.engine.reset();
    if let Some(context) = context {
        for key in context.bytes() {
            inner.engine.handle(engine::KeyEvent::Char(key));
        }
        inner.engine.handle(engine::KeyEvent::Space);
    }
    let keys = if extended {
        format!("{KEYS}a")
    } else {
        KEYS.into()
    };
    let reading = if extended {
        format!("{READING} a")
    } else {
        READING.into()
    };
    for key in keys.bytes() {
        inner.engine.handle(engine::KeyEvent::Char(key));
    }
    inner.invalidate_candidates();
    // Model a bounded L1 recall without inventing dictionary/reading proof for the target.
    let baseline = inner
        .engine
        .candidates(0, usize::MAX)
        .into_iter()
        .filter(|candidate| inner.engine.resolve(&candidate.text) != target || target == HABIT)
        .collect();
    inner.override_candidates_for_test(baseline);
    inner.ensure_candidates().unwrap();
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = reading.clone();
    let stamp = host.dispatch(envelope).stamp;
    let row_count = host.inner().display_total().unwrap().min(2) as u32;
    let generation = host.inner().generation;
    host.inner()
        .set_first_row_count(generation, row_count)
        .unwrap();
    let raw = L2ProviderResponse {
        words: vec![L2ProviderWord {
            text: target.into(),
            pinyin: reading.clone(),
            model_confidence_bps: 9000,
            evidence: None,
        }],
        associations: vec![],
        sentence_candidate: None,
        decision: Some(promote_claim(&stamp, target, &reading, "")),
    };
    let result = raw
        .validate_locally(&stamp, &stamp, None, &[], |claim, registration| {
            host.inner()
                .engine
                .prove_l2_candidate(claim, registration)
                .ok()
        })
        .unwrap()
        .as_result()
        .clone();
    (host, dir, result)
}

#[test]
fn late_ai_preserves_numbered_targets() {
    for spare in [0, 1] {
        let (host, _dir, result) = prepared(0, MODEL, false);
        let numbered_before = projected_texts(&host);
        assert_eq!(numbered_before[0], HABIT);
        let inner = host.inner();
        inner.page_size = numbered_before.len() as u32 + spare;
        inner
            .set_first_row_count(inner.generation, numbered_before.len() as u32)
            .unwrap();
        let space_before = inner.selection_target(inner.highlight).unwrap();
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        if host.inner().promotion_pending() {
            apply_pending(&host);
        }
        let numbered_after = projected_texts(&host);
        let inner = host.inner();
        let space_after = inner.selection_target(inner.highlight).unwrap();
        assert_eq!(numbered_after, numbered_before);
        assert_eq!(space_after, space_before);
        let generation = inner.generation;
        let token = inner.l2_overlay.as_ref().unwrap().token_ids[0];
        inner
            .select_l2_candidate_with_intent(token, generation, engine::SelectionIntent::Explicit)
            .unwrap();
        assert_eq!(inner.engine.last_commit().unwrap().text, MODEL);
        assert_eq!(
            inner.select_l2_candidate_with_intent(
                token,
                generation,
                engine::SelectionIntent::Explicit
            ),
            Err(LxStatus::StaleResult)
        );
    }
}

#[test]
fn late_ai_stars_existing_words_in_place_without_selection_tokens() {
    let host = Host::new();
    let numbered_before = projected_texts(&host);
    let space_before = host.inner().selection_target(0).unwrap();
    let stamp = host.prepare();
    let result = host.result_with_words(&stamp, &[&numbered_before[1], &numbered_before[0]], None);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    assert!(host.inner().overlay_token_ids().is_empty());
    assert!(host.inner().promotion_pending());
    apply_pending(&host);
    let numbered_after = projected_texts(&host);
    let space_after = host.inner().selection_target(0).unwrap();
    assert_eq!(numbered_after, numbered_before);
    assert_eq!(space_after, space_before);
    assert_eq!(
        unsafe { crate::host::current_l2_marked_indices(host.0) },
        [0, 1]
    );
    let projection = host.inner().l2_projection.as_ref().unwrap();
    for (index, slot) in projection.slots.iter().enumerate() {
        assert_eq!(slot.ai_promoted, index < 2);
        assert!(slot.target.is_l1(index as u32));
    }
}

#[test]
fn empty_l1_keeps_space_unmapped_and_allows_explicit_supplement() {
    let host = Host::new();
    host.inner().override_candidates_for_test(vec![]);
    let stamp = host.prepare_without_first_row_count();
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 0).unwrap();
    let numbered_before = projected_texts(&host);
    let space_before = host.inner().current_selection().unwrap();
    assert_eq!(space_before, None);
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let numbered_after = projected_texts(&host);
    let space_after = host.inner().current_selection().unwrap();
    assert_eq!(numbered_after, numbered_before);
    assert_eq!(space_after, space_before);
    let token = host.inner().overlay_token_ids()[0];
    host.inner()
        .select_l2_candidate_with_intent(token, generation, engine::SelectionIntent::Explicit)
        .unwrap();
    assert_eq!(
        host.inner().engine.last_commit().unwrap().text,
        L2_ONLY_WORD
    );
}

#[test]
fn selection_preference_veto_keeps_habit_first_and_model_target_selectable_as_supplement() {
    let (host, _dir, result) = prepared(2, MODEL, false);
    assert_eq!(
        host.inner()
            .engine
            .current_selection_preference()
            .unwrap()
            .target
            .text,
        HABIT
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    assert!(
        host.inner().l2_pending_promotion.is_none(),
        "a qualified habit must veto conflicting promotion"
    );
    assert!(host.inner().promoted_l2.is_none());
    let (generation, token) = {
        let inner = host.inner();
        let candidate = inner.engine.candidates(0, 1).remove(0);
        assert_eq!(inner.engine.resolve(&candidate.text), HABIT);
        let view = inner.l2_overlay.as_ref().expect("L2.A remains available");
        assert_eq!(view.result.replacement_candidates[0].text, MODEL);
        assert_eq!(view.token_ids.len(), 1);
        (inner.generation, view.token_ids[0])
    };
    host.inner()
        .select_l2_candidate_with_intent(token, generation, engine::SelectionIntent::Explicit)
        .unwrap();
    host.inner().engine.persist().unwrap();
    let rows = learning::tsv::read::load(&_dir.path().join("learning"))
        .0
        .preferences;
    assert!(
        rows.iter().any(|row| row.text == HABIT
            && row.role == learning::preferences::PreferenceRole::Established)
    );
    assert!(rows.iter().any(|row| row.text == MODEL
        && row.role == learning::preferences::PreferenceRole::Pending
        && row.count == 1));
}

#[test]
fn selection_preference_is_not_overridden_by_different_committed_contexts() {
    for context in [None, Some("a")] {
        let (host, _dir, result) = prepared_with_context(2, MODEL, false, context);
        assert_eq!(
            host.inner()
                .engine
                .current_selection_preference()
                .unwrap()
                .target
                .text,
            HABIT
        );
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        assert!(host.inner().l2_pending_promotion.is_none());
        assert_eq!(baseline_texts(&host)[0], HABIT);
    }
}

#[test]
fn selection_preference_absent_or_pending_keeps_complete_exact_in_supplements() {
    for votes in [0, 1] {
        let (host, _dir, result) = prepared(votes, MODEL, false);
        assert!(host.inner().engine.current_selection_preference().is_none());
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        assert!(!host.inner().promotion_pending());
        assert_eq!(projected_texts(&host)[0], HABIT);
        assert_eq!(host.inner().overlay_token_ids().len(), 1);
    }
}

#[test]
fn selection_preference_matching_model_target_is_not_moved_again() {
    let (host, _dir, result) = prepared(2, HABIT, false);
    let baseline = baseline_texts(&host);
    assert_eq!(baseline[0], HABIT);
    assert_eq!(result.replacement_candidates.len(), 1);
    assert_eq!(result.replacement_candidates[0].text, HABIT);
    let (status, batch) = host.deliver(&result);
    assert_eq!(status, LxStatus::Ok);
    let batch = unsafe { &*batch };
    assert_eq!(batch.effect_count, 1, "success must acknowledge completion");
    let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    assert_eq!(effect.kind, crate::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    assert!(view.token_ids.is_empty());
    assert!(view.result.replacement_candidates.is_empty());
    assert_eq!(
        view.l1_prefix,
        (0..baseline.len() as u32).collect::<Vec<_>>()
    );
    assert!(view.displaced_l1.is_empty());
    apply_pending(&host);
    assert!(host.inner().l2_projection.as_ref().unwrap().slots[0].ai_promoted);
    assert!(host.inner().l2_overlay.is_none(), "no overlay is published");
    assert!(
        host.inner().l2_input.is_none(),
        "pending request is cleared"
    );
    assert_eq!(baseline_texts(&host), baseline);
    assert_eq!(projected_texts(&host), baseline);
}

#[test]
fn selection_preference_for_a_shorter_reading_does_not_veto_a_longer_input() {
    let target = format!("{MODEL}啊");
    let (host, _dir, result) = prepared(2, &target, true);
    assert!(host.inner().engine.current_selection_preference().is_none());
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    assert!(!host.inner().promotion_pending());
    assert_eq!(
        host.inner()
            .l2_overlay
            .as_ref()
            .unwrap()
            .result
            .replacement_candidates[0]
            .text,
        target
    );
}

#[test]
fn selection_preference_is_rechecked_before_applying_a_staged_token_target() {
    let (host, _dir, result) = prepared(2, MODEL, false);
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    // A controlled internal staged target exercises apply's independent guard, not model grant admission.
    let inner = host.inner();
    let token_id = inner.overlay_token_ids()[0];
    inner.l2_pending_promotion = Some(crate::host::l2_promotion::PendingPromotion {
        marked_indices: vec![],
        display_revision: 1,
        stable_id: 1,
        frame_generation: inner.generation,
        navigation_epoch: inner.navigation_epoch,
        expires_at_ms: 0,
        stamp: result.request.clone(),
        target: crate::host::l2_promotion::SlotTarget::L2Token { token_id },
    });
    let generation = inner.generation;
    let readiness = inner.l2_promotion_readiness(generation).unwrap();
    assert_eq!(
        readiness.rejection,
        ai::PromotionRejection::HabitConflict.code()
    );
    assert!(inner.apply_l2_promotion(generation, 1, 1).is_err());
    assert!(inner.l2_projection.is_none());
}
