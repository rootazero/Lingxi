//! 未登记 guard 的 drop / 重签 / 容量与 Arc 身份回归。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::correction::{CorrectionError, CorrectionProposal, KeyboardEdit};
use engine::testkit::correction_engine;
use engine::{Engine, KeyEvent, syllable_id};

fn setup() -> (Engine, CorrectionProposal) {
    let mut engine = correction_engine("quanpin");
    for &key in b"nihap" {
        engine.handle(KeyEvent::Char(key));
    }
    let proposal = CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![syllable_id("ni").unwrap(), syllable_id("hao").unwrap()],
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    };
    (engine, proposal)
}

#[test]
fn dropped_stage_has_no_selectable_token_and_keeps_full_capacity() {
    let (mut engine, proposal) = setup();
    let prepared = engine.prepare_correction(&proposal).unwrap();
    let before = engine.frame();
    let unregistered = {
        let stage = engine.stage_corrections(vec![prepared.clone()]).unwrap();
        stage.tokens()[0]
    };
    assert_eq!(engine.select_correction(unregistered), before);
    let installed = engine
        .install_corrections(vec![prepared.clone(), prepared])
        .unwrap();
    assert!(
        installed
            .iter()
            .all(|token| token.id() != unregistered.id())
    );
    assert_eq!(
        engine.select_correction(installed[0]).commit.as_deref(),
        Some("你好")
    );
}

#[test]
fn exclude_display_id_before_commit_keeps_old_unregistered_token_unselectable() {
    let (mut engine, proposal) = setup();
    let prepared = engine.prepare_correction(&proposal).unwrap();
    let mut stage = engine.stage_corrections(vec![prepared]).unwrap();
    let old = stage.tokens()[0];
    stage.exclude_token_ids(&[old.id()]).unwrap();
    assert_ne!(stage.tokens()[0], old);
    let installed = stage.commit();
    assert!(engine.select_correction(old).commit.is_none());
    assert_eq!(
        engine.select_correction(installed[0]).commit.as_deref(),
        Some("你好")
    );
}

#[test]
fn stage_retains_instance_arc_and_revision_guards() {
    let (first, proposal) = setup();
    let foreign = first.prepare_correction(&proposal).unwrap();
    let (mut second, _) = setup();
    assert!(matches!(
        second.stage_corrections(vec![foreign]),
        Err(CorrectionError::Binding)
    ));
    let stale = second.prepare_correction(&proposal).unwrap();
    second.handle(KeyEvent::Backspace);
    assert!(matches!(
        second.stage_corrections(vec![stale]),
        Err(CorrectionError::Stale)
    ));
}
