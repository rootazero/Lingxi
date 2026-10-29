//! English remains L1-only and must not become a Chinese AI anchor.
use super::*;

fn mixed_host(keys: &str) -> Host {
    let host = Host::with_keys("");
    let resource = format!(
        "{}\nan\tan\t9000\tmeasured\ttest\tenglish\napp\tapp\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let base = engine::Base::from_tsv("安\tan\t9000\n案\tan\t8000\n岸\tan\t7000\n按\tan\t6000\n暗\tan\t5000\n鞍\tan\t4000\n庵\tan\t3000\n氨\tan\t2000\n俺\tan\t1000\n胺\tan\t500\n我\two\t400\n的\tde\t300\n").unwrap()
        .with_english(engine::EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
    host.inner().engine = engine::Engine::new(base, engine::EngineConfig::default());
    host.inner().invalidate_candidates();
    for key in keys.bytes() {
        host.inner()
            .handle_key(engine::KeyEvent::Char(key), false)
            .unwrap();
    }
    host
}

#[test]
fn english_at_front_or_after_full_chinese_page_is_not_an_ai_anchor() {
    for keys in ["app", "an"] {
        let host = mixed_host(keys);
        let inner = host.inner();
        let all = inner.engine.candidates(0, usize::MAX);
        let english_index = all
            .iter()
            .position(|candidate| candidate.kind == engine::CandidateKind::English)
            .unwrap();
        let snapshot = inner.l2_snapshot().unwrap();
        assert_eq!(snapshot.candidates().len(), all.len());
        let english = &snapshot.candidates()[english_index];
        assert_eq!(english.text(), keys);
        assert_eq!(english.kind(), ai::CandidateKind::Raw);
        for candidate in snapshot.candidates() {
            let index = candidate.id().get() as usize - 1;
            assert_eq!(inner.engine.resolve(&all[index].text), candidate.text());
        }
        let mut envelope = host.envelope();
        envelope.payload.normalized_pinyin = "an".into();
        let bound = host.inner().bind_l2_dispatch(envelope).unwrap();
        assert!(bound.payload().l1_preview.iter().all(|c| c.text != keys));
    }
}

fn continuation_available(keys: &str, target: &str, pinyin: &str, normalized: &str) -> bool {
    let host = mixed_host(keys);
    let snapshot = host.inner().l2_snapshot().unwrap();
    let stamp = host.envelope().stamp;
    let claim = ai::DecisionClaim {
        action: ai::DECISION_ACTION_SUPPLEMENT,
        target: target.into(),
        pinyin: pinyin.into(),
        span: Some(stamp.remaining_key_span),
        quote: target.into(),
        model_confidence_bits: 0,
    };
    let context = ai::ContextRecord {
        segments: vec![ai::TrackBCContextSegment {
            segment_id: 1,
            text: target.into(),
        }],
    };
    host.inner()
        .build_l2_continuation_candidate(&stamp, &snapshot, &claim, normalized, 2, Some(&context))
        .is_some()
}

#[test]
fn english_is_not_a_continuation_anchor() {
    assert!(!continuation_available(
        "app",
        "app的",
        "a pi pi de",
        "a pi pi"
    ));
    assert!(continuation_available("an", "安的", "an de", "an"));
}

fn promotion_host(emoji: bool) -> Host {
    let host = Host::with_keys("");
    let resource = format!(
        "{}\nanhao\tanhao\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let base = engine::Base::from_tsv("安\tan\t9000\n案\tan\t8000\n好\thao\t7000\n")
        .unwrap()
        .with_english(engine::EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
    let base = if emoji {
        let rows = format!("{}\nanhao\t🙂", engine::EMOJI_RESOURCE_HEADER);
        base.with_emoji(engine::EmojiIndex::parse(&rows).unwrap())
    } else {
        base
    };
    host.inner().engine = engine::Engine::new(base, engine::EngineConfig::default());
    host.inner().invalidate_candidates();
    for key in b"hao" {
        host.inner()
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    host.inner().select_base(0).unwrap();
    for key in b"anhao" {
        host.inner()
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    host
}

#[test]
fn english_before_a_promoted_chinese_word_preserves_its_baseline_index() {
    promoted_chinese_word_preserves_its_baseline_index(false);
}

#[test]
fn english_and_emoji_before_a_promoted_chinese_word_preserve_its_baseline_index() {
    promoted_chinese_word_preserves_its_baseline_index(true);
}

fn promoted_chinese_word_preserves_its_baseline_index(emoji: bool) {
    let host = promotion_host(emoji);
    let inner = host.inner();
    assert_eq!(inner.engine.last_commit().unwrap().text, "好");
    let baseline = inner.engine.candidates(0, usize::MAX);
    let english_index = baseline
        .iter()
        .position(|candidate| candidate.kind == engine::CandidateKind::English)
        .unwrap();
    assert_eq!(baseline[english_index].kind, engine::CandidateKind::English);
    assert_eq!(
        baseline[english_index + 1].kind == engine::CandidateKind::Emoji,
        emoji,
        "emoji follows its English source only when the resource is loaded"
    );
    let snapshot = inner.l2_snapshot().unwrap();
    assert_eq!(snapshot.candidates().len(), baseline.len());
    let index = baseline
        .iter()
        .position(|c| inner.engine.resolve(&c.text) == "安好")
        .unwrap();
    assert!(index < baseline.len());
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = "an hao".into();
    let stamp = host.dispatch(envelope).stamp;
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    let claim = promote_claim(&stamp, "安好", "anhao", "好");
    let result = host.empty_result_with(&stamp, Some(claim));
    host.inner().set_l2_promotion_calibration_measured(
        calibrated_profile(),
        ai::PromotionBudget::new(100, 0.05).unwrap(),
        vec![test_rule("好", "安好")],
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let inner = host.inner();
    assert_eq!(
        inner.promoted_l2(inner.generation).unwrap().l1_index,
        Some(index as u32)
    );
    apply_pending(&host);
    assert_eq!(projected_texts(&host)[0], "安好");
    let inner = host.inner();
    let generation = inner.generation;
    let projection = inner.l2_projection.as_ref().unwrap();
    let revision = projection.display_revision;
    let stable_id = projection.slots[0].stable_id;
    let frame = inner
        .select_projection_target(generation, revision, stable_id)
        .unwrap();
    let frame = unsafe { &*frame };
    let committed =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(committed, "安好".as_bytes());
}

#[test]
fn old_ai_response_cannot_change_a_new_english_selection() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, L2_ONLY_WORD);
    host.inner()
        .handle_key(engine::KeyEvent::Escape, false)
        .unwrap();
    let resource = format!(
        "{}\napp\tapp\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let base = engine::Base::from_tsv(engine::testkit::SAMPLE_TSV)
        .unwrap()
        .with_english(engine::EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
    host.inner().engine = engine::Engine::new(base, engine::EngineConfig::default());
    for key in b"app" {
        host.inner()
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    let before = host.inner().engine.candidates(0, usize::MAX);
    assert_eq!(before[0].kind, engine::CandidateKind::English);
    assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
    assert_eq!(host.inner().engine.candidates(0, usize::MAX), before);
    let frame = host
        .inner()
        .handle_key(engine::KeyEvent::Space, false)
        .unwrap()
        .0;
    let frame = unsafe { &*frame };
    let committed =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(committed, b"app");
}

fn emoji_host(keys: &str) -> Host {
    let host = Host::with_keys("");
    let rows = format!("{}\n安\t🏠", engine::EMOJI_RESOURCE_HEADER);
    let base = engine::Base::from_tsv("安\tan\t9000\n案\tan\t8000\n的\tde\t300\n")
        .unwrap()
        .with_emoji(engine::EmojiIndex::parse(&rows).unwrap());
    host.inner().engine = engine::Engine::new(base, engine::EngineConfig::default());
    host.inner().invalidate_candidates();
    for key in keys.bytes() {
        host.inner()
            .handle_key(engine::KeyEvent::Char(key), false)
            .unwrap();
    }
    host
}

#[test]
fn emoji_is_raw_in_the_l2_baseline_and_never_previewed_or_anchored() {
    let host = emoji_host("an");
    let inner = host.inner();
    let all = inner.engine.candidates(0, usize::MAX);
    assert_eq!(all[1].kind, engine::CandidateKind::Emoji);
    let snapshot = inner.l2_snapshot().unwrap();
    assert_eq!(snapshot.candidates().len(), all.len());
    let emoji = &snapshot.candidates()[1];
    assert_eq!(emoji.text(), "🏠");
    assert_eq!(emoji.kind(), ai::CandidateKind::Raw);
    for (index, candidate) in snapshot.candidates().iter().enumerate() {
        assert_eq!(candidate.id().get() as usize - 1, index);
        assert_eq!(usize::from(candidate.base_rank()), index);
        assert_eq!(inner.engine.resolve(&all[index].text), candidate.text());
    }
    // Chinese neighbours keep their own kind; only emoji is downgraded to Raw.
    assert_ne!(snapshot.candidates()[0].kind(), ai::CandidateKind::Raw);
    assert_ne!(snapshot.candidates()[2].kind(), ai::CandidateKind::Raw);
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = "an".into();
    let bound = host.inner().bind_l2_dispatch(envelope).unwrap();
    assert!(bound.payload().l1_preview.iter().all(|c| c.text != "🏠"));
    assert!(bound.payload().l1_preview.iter().any(|c| c.text == "安"));
}
