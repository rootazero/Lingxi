//! Real Engine -> FileLearner admission; a successful commit is the only vote boundary.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, Learner, SelectionIntent,
    SelectionThreshold,
};
use learning::preferences::{PreferenceRole, PreferenceRow};
use learning::{FileLearner, LearnerConfig};
use std::path::Path;

fn engine(dir: &Path, scheme: &str) -> Engine {
    let mut engine = Engine::new(engine::testkit::sample_base_with_lm(), {
        let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        config.correction_enabled = false;
        config
    })
    .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    engine.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    engine
}
fn type_keys(e: &mut Engine, keys: &str) {
    for key in keys.bytes() {
        e.handle(KeyEvent::Char(key));
    }
}
fn select(e: &mut Engine, text: &str, span: usize, intent: SelectionIntent) -> engine::Frame {
    let index = e
        .candidates(0, 100)
        .iter()
        .position(|c| e.resolve(&c.text) == text && usize::from(c.key_span) == span)
        .expect(text);
    e.handle_with_selection_intent(KeyEvent::Select(index as u32), intent)
}
fn rows(e: &mut Engine, dir: &Path) -> Vec<PreferenceRow> {
    e.persist().unwrap();
    let (rows, report) = learning::tsv::read::load(dir);
    assert!(report.blocked_files.is_empty());
    assert_eq!(report.skipped_lines, 0);
    rows.preferences
}
fn assert_vote(row: &PreferenceRow, text: &str, reading: &[&str], role: PreferenceRole) {
    assert_eq!(row.text, text);
    assert_eq!(
        row.syllables,
        reading
            .iter()
            .map(|s| engine::syllable_id(s).unwrap())
            .collect::<Vec<_>>()
    );
    assert_eq!(row.role, role);
}

#[test]
fn explicit_select_votes_once() {
    for (scheme, keys) in [("quanpin", "hao"), ("xiaohe", "hc")] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = engine(dir.path(), scheme);
        type_keys(&mut e, keys);
        assert_eq!(
            select(&mut e, "豪", keys.len(), SelectionIntent::Explicit)
                .commit
                .as_deref(),
            Some("豪")
        );
        let saved = rows(&mut e, dir.path());
        assert_eq!(saved.len(), 1);
        assert_vote(&saved[0], "豪", &["hao"], PreferenceRole::Pending);
        assert_eq!(saved[0].count, 1);
        assert_eq!(saved[0].last_explicit_tick, 1);
    }
}

#[test]
fn passive_space_preserves_the_reading_and_stats_without_an_alias_or_vote() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "nihao");
    let frame = e.handle(KeyEvent::Space);
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(rows(&mut e, dir.path()).is_empty());
    let l = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(l.tick(), 1);
    let reading = [
        engine::syllable_id("ni").unwrap(),
        engine::syllable_id("hao").unwrap(),
    ];
    assert_eq!(frame.confirmed_expression.unwrap().syllables, reading);
    assert!(l.weight("你好") > 0.0);
    assert!(l.personal_expressions(&reading).is_empty());
}

#[test]
fn sentence_vote_is_not_per_internal_segment() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "woaibeijing");
    assert_eq!(
        select(&mut e, "我爱北京", 11, SelectionIntent::Explicit)
            .commit
            .as_deref(),
        Some("我爱北京")
    );
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(
        &saved[0],
        "我爱北京",
        &["wo", "ai", "bei", "jing"],
        PreferenceRole::Pending,
    );
}

#[test]
fn partial_explicit_then_passive_tail_does_not_vote_for_the_part() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "nihao");
    assert!(
        select(&mut e, "你", 2, SelectionIntent::Explicit)
            .commit
            .is_none()
    );
    assert!(
        rows(&mut e, dir.path()).is_empty(),
        "partial choice is not committed yet"
    );
    assert_eq!(e.handle(KeyEvent::Space).commit.as_deref(), Some("你好"));
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(
        &saved[0],
        "你好",
        &["ni", "hao"],
        PreferenceRole::Established,
    );
}

#[test]
fn restore_or_cancel_partial_discards_vote() {
    for restore in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = engine(dir.path(), "quanpin");
        type_keys(&mut e, "nihao");
        select(&mut e, "你", 2, SelectionIntent::Explicit);
        if restore {
            for _ in 0..4 {
                e.handle(KeyEvent::Backspace);
            }
            assert_eq!(e.keys(), b"ni");
            assert!(e.handle(KeyEvent::Space).commit.is_some());
        } else {
            e.handle(KeyEvent::Escape);
        }
        assert!(rows(&mut e, dir.path()).is_empty());
    }
}

#[test]
fn raw_enter_discards_uncommitted_preference_evidence() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "nihao");
    select(&mut e, "你", 2, SelectionIntent::Explicit);
    assert_eq!(
        e.handle_with_selection_intent(KeyEvent::Enter, SelectionIntent::Explicit)
            .commit
            .as_deref(),
        Some("你hao")
    );
    assert!(rows(&mut e, dir.path()).is_empty());
    assert_eq!(
        FileLearner::open(dir.path(), LearnerConfig::default()).tick(),
        0
    );
}

#[test]
fn paused_learning_does_not_vote() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "hao");
    e.set_learning(false);
    assert!(
        select(&mut e, "豪", 3, SelectionIntent::Explicit)
            .commit
            .is_some()
    );
    assert!(rows(&mut e, dir.path()).is_empty());
    assert_eq!(
        FileLearner::open(dir.path(), LearnerConfig::default()).tick(),
        0
    );
}

#[test]
fn invalid_or_legacy_select_does_not_admit_explicit_vote() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "hao");
    assert!(
        e.handle_with_selection_intent(KeyEvent::Select(u32::MAX), SelectionIntent::Explicit)
            .commit
            .is_none()
    );
    assert!(e.handle(KeyEvent::Select(0)).commit.is_some());
    assert!(rows(&mut e, dir.path()).is_empty());
}

#[test]
fn threshold_is_captured_per_composition_and_schemes_share_votes() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "hao");
    let before = e.frame();
    let stamp = e.l2_registration_stamp();
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    assert_eq!(e.frame(), before);
    assert_eq!(e.l2_registration_stamp(), stamp);
    select(&mut e, "豪", 3, SelectionIntent::Explicit);
    assert_eq!(
        rows(&mut e, dir.path())[0].role,
        PreferenceRole::Pending,
        "current input retains N=2"
    );
    e.set_scheme(InputScheme::by_name("xiaohe").unwrap());
    type_keys(&mut e, "hc");
    select(&mut e, "豪", 2, SelectionIntent::Explicit);
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(&saved[0], "豪", &["hao"], PreferenceRole::Established);
    assert_eq!(saved[0].established_tick, 2);
}

#[test]
fn deleting_last_key_starts_a_new_threshold_capture() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "h");
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    e.handle(KeyEvent::Backspace);
    type_keys(&mut e, "hao");
    select(&mut e, "豪", 3, SelectionIntent::Explicit);
    assert_eq!(
        rows(&mut e, dir.path())[0].role,
        PreferenceRole::Established
    );
}

#[test]
fn exact_alternative_readings_use_the_current_competition_round() {
    for (keys, text, expected_round) in [("xian", "先", 4), ("xi'an", "西安", 0)] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("selection-preferences-v1.tsv"),
            "# learning v1 tick=4\nxian\t先\tP\t0\t0\t2\t2\nxi an\t西安\tP\t0\t0\t4\t4\n",
        )
        .unwrap();
        let dict = engine::testkit::user_dictionary(&[("先", "xian"), ("西安", "xi an")]);
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.correction_enabled = false;
        let mut e = Engine::new(Base::from_dictionary(dict), config).with_learner(Box::new(
            FileLearner::open(dir.path(), LearnerConfig::default()),
        ));
        e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
        type_keys(&mut e, keys);
        select(&mut e, text, keys.len(), SelectionIntent::Explicit);
        let saved = rows(&mut e, dir.path());
        let pending = saved.iter().find(|r| r.role == PreferenceRole::Pending);
        if expected_round == 0 {
            assert!(
                pending.is_none(),
                "explicit separator reselects the current legal winner"
            );
        } else {
            assert_eq!(pending.unwrap().round_tick, expected_round);
        }
    }
}

fn l2_token(
    e: &mut Engine,
    text: &str,
    names: &[&str],
    kind: format::ai_contract::ProofKind,
    typed: &[&str],
) -> u64 {
    let stamp = e.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: text.into(),
        typed_syllables: typed.iter().map(|s| s.to_string()).collect(),
        normalized_syllables: names.iter().map(|s| s.to_string()).collect(),
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: kind,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = e.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = e.register_l2_candidates(&[candidate], &stamp).unwrap();
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    ids[0]
}

#[test]
fn l2_token_admits_one_vote_only_when_learning_is_allowed() {
    for learn in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = engine(dir.path(), "quanpin");
        type_keys(&mut e, "nihao");
        let token = l2_token(
            &mut e,
            "你好",
            &["ni", "hao"],
            format::ai_contract::ProofKind::Exact,
            &["ni", "hao"],
        );
        assert!(
            e.select_l2_candidate_with_intent(u64::MAX, learn, SelectionIntent::Explicit)
                .is_err()
        );
        assert_eq!(
            e.select_l2_candidate_with_intent(token, learn, SelectionIntent::Explicit)
                .unwrap()
                .commit
                .as_deref(),
            Some("你好")
        );
        assert!(
            e.select_l2_candidate_with_intent(token, learn, SelectionIntent::Explicit)
                .is_err()
        );
        let saved = rows(&mut e, dir.path());
        assert_eq!(saved.len(), usize::from(learn));
        if learn {
            assert_vote(&saved[0], "你好", &["ni", "hao"], PreferenceRole::Pending);
        }
    }
}

#[test]
fn long_completion_votes_for_final_reading_not_typed_prefix() {
    let dir = tempfile::tempdir().unwrap();
    let dictionary = engine::testkit::user_dictionary(&[("豪", "hao"), ("豪豪啊", "hao hao a")]);
    let mut e = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    type_keys(&mut e, "haohao");
    let span = e
        .candidates(0, 100)
        .iter()
        .find(|c| c.kind == CandidateKind::Completion && e.resolve(&c.text) == "豪豪啊")
        .unwrap()
        .key_span;
    select(
        &mut e,
        "豪豪啊",
        usize::from(span),
        SelectionIntent::Explicit,
    );
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(
        &saved[0],
        "豪豪啊",
        &["hao", "hao", "a"],
        PreferenceRole::Pending,
    );
    assert_eq!(saved[0].round_tick, 0);
}

#[test]
fn personal_expression_vote_keeps_its_canonical_identity() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("expressions-v1.tsv"),
        "# learning v1 tick=4\nhao hao\t豪豪\t3\t4\n",
    )
    .unwrap();
    let mut e = engine(dir.path(), "quanpin");
    type_keys(&mut e, "haohao");
    assert!(
        e.candidates(0, 100)
            .iter()
            .any(|c| e.resolve(&c.text) == "豪豪"
                && matches!(c.kind, CandidateKind::PersonalExpression { .. }))
    );
    select(&mut e, "豪豪", 6, SelectionIntent::Explicit);
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(&saved[0], "豪豪", &["hao", "hao"], PreferenceRole::Pending);
}

#[test]
fn correction_votes_for_normalized_reading_and_consumes_once() {
    use engine::correction::{CorrectionProposal, KeyboardEdit};
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine::testkit::correction_engine("quanpin").with_learner(Box::new(
        FileLearner::open(dir.path(), LearnerConfig::default()),
    ));
    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    type_keys(&mut e, "nihap");
    let proposal = CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![
            engine::syllable_id("ni").unwrap(),
            engine::syllable_id("hao").unwrap(),
        ],
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    };
    let prepared = e.prepare_correction(&proposal).unwrap();
    let token = e.install_corrections(vec![prepared]).unwrap()[0];
    assert_eq!(
        e.select_correction_with_intent(token, SelectionIntent::Explicit)
            .commit
            .as_deref(),
        Some("你好")
    );
    assert!(
        e.select_correction_with_intent(token, SelectionIntent::Explicit)
            .commit
            .is_none()
    );
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(&saved[0], "你好", &["ni", "hao"], PreferenceRole::Pending);
}

fn target_for_preview(e: &mut Engine) {
    set_document(e, b"doc");
}
fn set_document(e: &mut Engine, name: &[u8]) {
    use format::ai_contract::digest;
    use format::commit_contract::{CursorAnchor, DocumentAnchor};
    e.set_commit_target(
        DocumentAnchor {
            document_id: digest(name),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b""),
            target_suffix_utf8_digest: digest(b""),
        },
        CursorAnchor {
            document_id: digest(name),
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b""),
        },
    );
}
fn receipt(
    p: &engine::PreparedCommit,
    success: bool,
) -> format::commit_contract::AtomicCommitReceipt {
    use format::commit_contract::{AtomicCommitReceipt, Utf16Range};
    let start = p.cursor_anchor().utf16_offset;
    let end = start + p.selected_text().encode_utf16().count() as u64;
    AtomicCommitReceipt {
        prepared_id: p.id(),
        source: p.source(),
        preflight_digest: p.preflight_digest(),
        committed_text_digest: format::ai_contract::digest(p.selected_text().as_bytes()),
        committed_utf16_range: Utf16Range { start, end },
        l1_segment_range: Utf16Range { start, end },
        association_segment_range: None,
        document_anchor: p.document_anchor().clone(),
        cursor_anchor: p.cursor_anchor().clone(),
        commit_sequence: 1,
        host_succeeded: success,
    }
}

#[test]
fn atomic_confirm_votes_only_after_valid_successful_receipt() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    target_for_preview(&mut e);
    type_keys(&mut e, "nihao");
    let prepared = e
        .preview_default_commit(e.composition_snapshot().unwrap())
        .unwrap();
    assert!(
        e.confirm_commit_with_intent(
            prepared.clone(),
            receipt(&prepared, false),
            SelectionIntent::Explicit
        )
        .is_err()
    );
    assert!(rows(&mut e, dir.path()).is_empty());
    let result = e
        .confirm_commit_with_intent(
            prepared.clone(),
            receipt(&prepared, true),
            SelectionIntent::Explicit,
        )
        .unwrap();
    assert!(result.learner_event.is_some());
    assert!(
        e.confirm_commit_with_intent(
            prepared.clone(),
            receipt(&prepared, true),
            SelectionIntent::Explicit
        )
        .is_err()
    );
    let saved = rows(&mut e, dir.path());
    assert_eq!(saved.len(), 1);
    assert_vote(&saved[0], "你好", &["ni", "hao"], PreferenceRole::Pending);
}

#[test]
fn non_chinese_and_overlength_choices_never_create_preference_rows() {
    let dir = tempfile::tempdir().unwrap();
    let dict = engine::testkit::user_dictionary(&[("你", "ni")]);
    let resource = format!(
        "{}\napp\tApp\t9000\tmeasured\ttest\tenglish",
        engine::english::ENGLISH_RESOURCE_HEADER
    );
    let english = engine::english::EnglishIndex::from_bytes(resource.as_bytes()).unwrap();
    let mut e = Engine::new(
        Base::from_dictionary(dict).with_english(english),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    type_keys(&mut e, "app");
    assert!(
        select(&mut e, "app", 3, SelectionIntent::Explicit)
            .commit
            .is_some()
    );
    assert!(rows(&mut e, dir.path()).is_empty());
    e.reset();
    type_keys(&mut e, &"ni".repeat(17));
    assert!(
        e.handle_with_selection_intent(KeyEvent::Select(0), SelectionIntent::Explicit)
            .commit
            .is_some()
    );
    assert!(rows(&mut e, dir.path()).is_empty());
    type_keys(&mut e, &"ni".repeat(17));
    assert!(
        select(&mut e, "你", 2, SelectionIntent::Explicit)
            .commit
            .is_none()
    );
    assert_eq!(e.handle(KeyEvent::Space).commit, Some("你".repeat(17)));
    assert!(rows(&mut e, dir.path()).is_empty());
    assert!(
        learning::tsv::read::load(dir.path())
            .0
            .expressions
            .is_empty()
    );
}

#[test]
fn lowering_threshold_waits_for_next_active_vote_and_retains_only_four_previous_winners() {
    let dir = tempfile::tempdir().unwrap();
    let dict = engine::testkit::user_dictionary(&[
        ("好", "hao"),
        ("豪", "hao"),
        ("浩", "hao"),
        ("号", "hao"),
        ("郝", "hao"),
        ("皓", "hao"),
    ]);
    let mut e = Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_selection_threshold(SelectionThreshold::try_from(4).unwrap());
    type_keys(&mut e, "hao");
    select(&mut e, "好", 3, SelectionIntent::Explicit);
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "hao");
    assert_eq!(e.current_selection_preference(), None);
    e.handle(KeyEvent::Space);
    assert_eq!(rows(&mut e, dir.path())[0].role, PreferenceRole::Pending);
    for text in ["好", "豪", "浩", "号", "郝", "皓", "号"] {
        type_keys(&mut e, "hao");
        select(&mut e, text, 3, SelectionIntent::Explicit);
    }
    e.persist().unwrap();
    let learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let saved = learner.selection_preferences(&[vec![engine::syllable_id("hao").unwrap()]]);
    let texts: Vec<_> = saved.iter().map(|p| p.target.text.as_str()).collect();
    assert_eq!(texts, ["号", "皓", "郝", "浩", "豪"]);
}

#[test]
fn malformed_multiple_selections_leave_the_single_vote_intact_after_reload() {
    let dir = tempfile::tempdir().unwrap();
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    let key = vec![engine::syllable_id("hao").unwrap()];
    let selection = |text: &str| engine::ActiveSelection {
        target: engine::SelectionTarget {
            syllables: key.clone(),
            text: text.into(),
        },
        context: engine::SelectionContext {
            readings: vec![key.clone()],
            winner: None,
            round_tick: 0,
        },
        threshold: SelectionThreshold::try_from(2).unwrap(),
    };
    learner.on_active_selections(&[selection("豪")]);
    for pair in [["豪", "好"], ["好", "豪"], ["豪", "豪"]] {
        learner.on_active_selections(&pair.map(selection));
    }
    learner.persist().unwrap();
    let mut reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert_eq!(reopened.tick(), 1);
    assert!(
        reopened
            .selection_preferences(std::slice::from_ref(&key))
            .is_empty()
    );
    reopened.on_active_selections(&[selection("豪")]);
    assert_eq!(reopened.selection_preferences(&[key])[0].target.text, "豪");
}

#[test]
fn prefix_from_another_document_cannot_create_a_whole_choice() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), "quanpin");
    target_for_preview(&mut e);
    type_keys(&mut e, "haohao");
    assert!(
        select(&mut e, "豪", 3, SelectionIntent::Explicit)
            .commit
            .is_none()
    );
    set_document(&mut e, b"another document");
    e.handle(KeyEvent::Space);
    assert!(rows(&mut e, dir.path()).is_empty());
    assert!(
        learning::tsv::read::load(dir.path())
            .0
            .expressions
            .is_empty()
    );
}

fn prepare_ai_tail(e: &mut Engine) -> engine::PreparedCommit {
    use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind};
    let stamp = e.l2_registration_stamp();
    let mut claim = L2CandidateClaim {
        text: "浩耗".into(),
        typed_syllables: vec!["hao".into(); 2],
        normalized_syllables: vec!["hao".into(); 2],
        continuation_syllables: vec![],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::Exact,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = e.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = e.register_l2_candidates(&[candidate], &stamp).unwrap();
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    e.preview_l2_candidate(ids[0]).unwrap()
}

fn ai_tail_engine(dir: &Path) -> Engine {
    Engine::new(
        Base::from_tsv("好\thao\t100000\n号\thao\t500\n浩\thao\t10\n豪\thao\t5\n耗\thao\t1\n")
            .unwrap(),
        EngineConfig::default(),
    )
    .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}

#[test]
fn locked_prefix_with_ai_tail_requires_one_successful_receipt_for_only_the_whole() {
    for threshold in [0, 4] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = ai_tail_engine(dir.path());
        target_for_preview(&mut e);
        e.set_selection_threshold(SelectionThreshold::try_from(threshold).unwrap());
        type_keys(&mut e, "haohaohao");
        assert!(
            select(&mut e, "豪", 3, SelectionIntent::Explicit)
                .commit
                .is_none()
        );
        let prepared = prepare_ai_tail(&mut e);
        assert_eq!(prepared.selected_text(), "豪浩耗");
        let confirm = |e: &mut Engine, success| {
            e.confirm_commit_with_intent(
                prepared.clone(),
                receipt(&prepared, success),
                SelectionIntent::Explicit,
            )
        };
        assert!(confirm(&mut e, false).is_err());
        assert!(rows(&mut e, dir.path()).is_empty());
        assert!(
            learning::tsv::read::load(dir.path())
                .0
                .expressions
                .is_empty()
        );
        confirm(&mut e, true).unwrap();
        assert!(confirm(&mut e, true).is_err());
        let saved = rows(&mut e, dir.path());
        assert_eq!(saved.len(), usize::from(threshold != 0));
        if threshold != 0 {
            assert_vote(
                &saved[0],
                "豪浩耗",
                &["hao"; 3],
                PreferenceRole::Established,
            );
        }
        let stored = learning::tsv::read::load(dir.path()).0.expressions;
        assert_eq!(stored.len(), 1);
        assert_eq!(stored[0].text, "豪浩耗");
        let mut reopened = ai_tail_engine(dir.path());
        type_keys(&mut reopened, "haohaohao");
        assert_eq!(
            reopened.resolve(&reopened.candidates(0, 2)[usize::from(threshold == 0)].text),
            "豪浩耗"
        );
    }
}
