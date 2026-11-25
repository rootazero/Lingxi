#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::{FakeLearner, sample_base_with_lm};
use engine::{Engine, EngineConfig, KeyEvent, SelectionIntent};
#[test]
fn translation_draft_never_commits_or_learns() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine =
        Engine::new(sample_base_with_lm(), EngineConfig::default()).with_learner(Box::new(learner));
    for key in b"nihao" {
        engine.handle_for_draft(KeyEvent::Char(*key), SelectionIntent::Passive);
    }
    let draft = engine.handle_for_draft(KeyEvent::Space, SelectionIntent::Explicit);
    assert!(draft.frame.commit.is_none());
    assert!(draft.accepted.is_some());
    assert!(draft.frame.usage.is_none());
    assert!(draft.frame.confirmed_expression.is_none());
    assert!(log.commits().is_empty());
    assert!(!engine.persist_hint());
}

#[test]
fn scalar_edits_preview_and_mode_boundaries() {
    use engine::utilities::translation::*;
    let mut draft = TranslationDraft::default();
    draft
        .change_source_mode(TranslationSourceMode::DirectForeign)
        .unwrap();
    draft
        .apply_edit(DraftEdit {
            expected_source_revision: 1,
            start_scalar: 0,
            end_scalar: 0,
            replacement: "can é😀".into(),
        })
        .unwrap();
    assert_eq!(draft.request_text(None).as_deref(), Some("can é😀"));
    let original = draft.clone();
    assert_eq!(
        draft.apply_edit(DraftEdit {
            expected_source_revision: 1,
            start_scalar: 0,
            end_scalar: 0,
            replacement: "x".into()
        }),
        Err(DraftEditError::StaleRevision)
    );
    assert_eq!(draft, original);
    draft
        .apply_edit(DraftEdit {
            expected_source_revision: 2,
            start_scalar: 5,
            end_scalar: 6,
            replacement: "!".into(),
        })
        .unwrap();
    assert_eq!(draft.text, "can é!");
    draft.pending_pinyin = "ni".into();
    assert_eq!(
        draft.change_source_mode(TranslationSourceMode::ChinesePinyin),
        Err(DraftEditError::PendingPinyin)
    );
    assert_eq!(draft.request_text(None), None);
    assert_eq!(draft.request_text(Some("你")).as_deref(), Some("can é!你"));
    assert_eq!(draft.text, "can é!");
    draft.pending_pinyin.clear();
    draft
        .apply_edit(DraftEdit {
            expected_source_revision: 3,
            start_scalar: 0,
            end_scalar: 6,
            replacement: "界".repeat(4096),
        })
        .unwrap();
    let original = draft.clone();
    assert_eq!(
        draft.apply_edit(DraftEdit {
            expected_source_revision: 4,
            start_scalar: 0,
            end_scalar: 0,
            replacement: "x".into()
        }),
        Err(DraftEditError::TooLong)
    );
    assert_eq!(draft, original);
}

#[test]
fn ordinary_selection_still_learns_and_raw_enter_commits() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine =
        Engine::new(sample_base_with_lm(), EngineConfig::default()).with_learner(Box::new(learner));
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    assert!(engine.handle(KeyEvent::Space).commit.is_some());
    assert_eq!(log.commits().len(), 1);
    engine.handle(KeyEvent::Char(b'n'));
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("n"));
}

#[test]
fn partial_selection_uses_same_segments_and_temporary_full_preview() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine =
        Engine::new(sample_base_with_lm(), EngineConfig::default()).with_learner(Box::new(learner));
    for key in b"nihao" {
        engine.handle_for_draft(KeyEvent::Char(*key), SelectionIntent::Passive);
    }
    let candidates = engine.candidates(0, usize::MAX);
    let at = candidates
        .iter()
        .position(|c| c.key_span < 5 && c.key_span > 0)
        .unwrap();
    let partial = engine.handle_for_draft(KeyEvent::Select(at as u32), SelectionIntent::Explicit);
    assert!(partial.accepted.is_none());
    assert!(partial.frame.commit.is_none());
    let preview = engine.complete_draft_preview().unwrap();
    assert!(!preview.is_empty());
    let complete = engine.handle_for_draft(KeyEvent::Space, SelectionIntent::Explicit);
    assert_eq!(complete.accepted, Some(preview));
    assert!(complete.frame.commit.is_none());
    assert!(log.commits().is_empty());
    assert_eq!(log.persists(), 0);
}

#[test]
fn focus_suspend_restores_explicit_partial_pinyin_selection() {
    use engine::utilities::{TranslationCommand, UtilityContext, UtilityEvent, UtilitySession};
    let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
    let mut session = UtilitySession::new();
    let context = |target| UtilityContext {
        target_token: target,
        ..UtilityContext::default()
    };
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(7),
    );
    for key in b"nihao" {
        session.process(
            &mut engine,
            UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
                KeyEvent::Char(*key),
                SelectionIntent::Passive,
            )),
            context(7),
        );
    }
    let at = engine
        .candidates(0, usize::MAX)
        .iter()
        .position(|c| c.key_span < 5 && c.key_span > 0)
        .unwrap();
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
            KeyEvent::Select(at as u32),
            SelectionIntent::Explicit,
        )),
        context(7),
    );
    let preview = engine.complete_draft_preview().unwrap();
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(8),
    );
    assert!(engine.keys().is_empty());
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(7),
    );
    assert_eq!(engine.complete_draft_preview(), Some(preview.clone()));
    assert!(session.translation_snapshot().unwrap().draft.suspended);
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Resume),
        context(7),
    );
    let result = session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
            KeyEvent::Space,
            SelectionIntent::Explicit,
        )),
        context(7),
    );
    assert_eq!(result.utility.translation.unwrap().draft.text, preview);
    assert!(result.frame.commit.is_none());
}

#[test]
fn wubi_boundary_drops_real_suspended_partial_selection() {
    use engine::utilities::{TranslationCommand, UtilityContext, UtilityEvent, UtilitySession};
    let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
    let mut session = UtilitySession::new();
    let context = |target| UtilityContext {
        target_token: target,
        ..UtilityContext::default()
    };
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(7),
    );
    for key in b"nihao" {
        session.process(
            &mut engine,
            UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
                KeyEvent::Char(*key),
                SelectionIntent::Passive,
            )),
            context(7),
        );
    }
    let at = engine
        .candidates(0, usize::MAX)
        .iter()
        .position(|c| c.key_span < 5 && c.key_span > 0)
        .unwrap();
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
            KeyEvent::Select(at as u32),
            SelectionIntent::Explicit,
        )),
        context(7),
    );
    assert!(engine.complete_draft_preview().is_some());
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(8),
    );
    assert!(engine.keys().is_empty());
    session.invalidate_input_mode();
    let row = dict::wubi::Wubi86Row {
        code: "v".into(),
        text: "形".into(),
        weight: 1,
    };
    let table =
        dict::wubi::Wubi86Table::from_bytes(dict::wubi::Wubi86Table::encode(&[row], 1).unwrap())
            .unwrap();
    engine.replace_wubi86_table(Some(std::sync::Arc::new(table)));
    engine.set_wubi86().unwrap();
    engine.set_scheme(engine::InputScheme::QuanPin);
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(7),
    );
    assert!(engine.complete_draft_preview().is_none());
    assert!(!session.translation_snapshot().unwrap().draft.suspended);
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Resume),
        context(7),
    );
    let result = session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::ConfirmPinyin(
            KeyEvent::Space,
            SelectionIntent::Explicit,
        )),
        context(7),
    );
    assert!(result.utility.translation.unwrap().draft.text.is_empty());
    assert!(engine.keys().is_empty());
    assert_eq!(engine.segment_count(), 0);
    assert!(result.commit.is_none());
    session.process(
        &mut engine,
        UtilityEvent::PrivacyChanged(true),
        UtilityContext {
            secure: true,
            ..context(7)
        },
    );
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        UtilityContext {
            secure: true,
            ..context(7)
        },
    );
    session.process(&mut engine, UtilityEvent::PrivacyChanged(false), context(7));
    session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Enter),
        context(7),
    );
    let resumed = session.process(
        &mut engine,
        UtilityEvent::Translation(TranslationCommand::Resume),
        context(7),
    );
    assert!(engine.keys().is_empty());
    assert_eq!(engine.segment_count(), 0);
    assert!(engine.complete_draft_preview().is_none());
    assert!(resumed.commit.is_none());
    assert!(resumed.utility.translation.unwrap().draft.text.is_empty());
    assert!(result.frame.commit.is_none());
}
