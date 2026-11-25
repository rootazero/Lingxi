#![allow(clippy::unwrap_used)]
use dict::wubi::{Wubi86Row, Wubi86Table};
use engine::{Engine, EngineConfig, InputScheme, KeyEvent, testkit};
use std::sync::Arc;

#[test]
fn wubi_enter_commits_raw_after_overflow() {
    let mut engine = Engine::new(
        testkit::sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    assert!(engine.set_wubi86().is_err());
    let rows = [Wubi86Row {
        code: "abcd".into(),
        text: "示例".into(),
        weight: 1,
    }];
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    engine.replace_wubi86_table(Some(Arc::new(table)));
    engine.set_wubi86().unwrap();
    for key in b"abcd" {
        engine.handle(KeyEvent::Char(*key));
    }
    let frame = engine.frame();
    assert!(frame.pinyin_choices.is_empty());
    assert_eq!(frame.candidates[0].key_span, 4);
    for key in b"ez" {
        let next = engine.handle(KeyEvent::Char(*key));
        assert_eq!(next.preedit, frame.preedit);
        assert_eq!(next.candidates, frame.candidates);
        assert_eq!(next.commit, None);
    }
    assert_eq!(
        engine.handle(KeyEvent::Enter).commit.as_deref(),
        Some("abcd")
    );
}

fn row(code: &str, text: &str, weight: u32) -> Wubi86Row {
    Wubi86Row {
        code: code.into(),
        text: text.into(),
        weight,
    }
}

fn snapshot(rows: &[Wubi86Row]) -> Arc<Wubi86Table> {
    Arc::new(Wubi86Table::from_bytes(Wubi86Table::encode(rows, 1).unwrap()).unwrap())
}

fn engine() -> Engine {
    Engine::new(
        testkit::sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    )
}

fn feed(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

#[test]
fn wubi_prefix_dedup_precedes_cap() {
    let mut engine = engine();
    let mut rows = vec![row("a", "先", 0)];
    for i in 0..70 {
        let code =
            String::from_utf8(vec![b'a', b'a' + (i / 25) as u8, b'a' + (i % 25) as u8]).unwrap();
        rows.push(row(&code, "同", 200 - i));
        rows.push(row(
            &code,
            &format!("字{}", char::from_u32(0x4e00 + i).unwrap()),
            130 - i,
        ));
    }
    engine.replace_wubi86_table(Some(snapshot(&rows)));
    engine.set_wubi86().unwrap();
    feed(&mut engine, b"a");
    let all = engine.candidates(0, 128);
    let visible = all
        .iter()
        .map(|c| engine.resolve(&c.text))
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(visible.len(), 64);
    assert_eq!(engine.resolve(&all[0].text), "先");
    assert!(
        all.iter()
            .all(|c| c.key_span == 1 && c.kind == engine::CandidateKind::Wubi86)
    );
}

#[test]
fn wubi_keys_and_selection() {
    let mut engine = engine();
    let table = snapshot(&[
        row("a", "先", 0),
        row("a", "後", 999),
        row("ab", "低", 1),
        row("ab", "高", 2),
    ]);
    engine.replace_wubi86_table(Some(table.clone()));
    engine.set_wubi86().unwrap();
    feed(&mut engine, b"ab");
    assert_eq!(
        engine.replace_wubi86_table(Some(table)).preedit[0].text,
        "ab"
    );
    assert_eq!(
        engine.handle(KeyEvent::Digit(b'2')).commit.as_deref(),
        Some("低")
    );
    feed(&mut engine, b"ab");
    assert_eq!(engine.handle(KeyEvent::Backspace).preedit[0].text, "a");
    assert_eq!(engine.handle(KeyEvent::Space).commit.as_deref(), Some("先"));
    feed(&mut engine, b"y");
    assert_eq!(engine.handle(KeyEvent::Space).commit, None);
    assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some("y"));
    feed(&mut engine, b"a");
    assert!(engine.handle(KeyEvent::Escape).preedit.is_empty());
    feed(&mut engine, b"a");
    let frame = engine.replace_wubi86_table(Some(snapshot(&[row("a", "新", 1)])));
    assert_eq!(frame.commit, None);
    assert_eq!(engine.handle(KeyEvent::Select(0)).commit, None);
    engine.replace_wubi86_table(None);
    assert_eq!(
        engine.active_scheme(),
        &engine::EngineScheme::Phonetic(InputScheme::QuanPin)
    );
}

#[test]
fn wubi_has_no_phonetic_proof() {
    use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind};
    let mut engine = engine();
    feed(&mut engine, b"ni");
    let original = engine
        .resolve(&engine.frame().candidates[0].text)
        .to_owned();
    let phonetic_stamp = engine.l2_registration_stamp();
    engine.replace_wubi86_table(Some(snapshot(&[row("ni", "形碼", 1)])));
    engine.set_wubi86().unwrap();
    feed(&mut engine, b"ni");
    for stamp in [phonetic_stamp, engine.l2_registration_stamp()] {
        let mut claim = L2CandidateClaim {
            text: "你".into(),
            typed_syllables: vec!["ni".into()],
            normalized_syllables: vec!["ni".into()],
            continuation_syllables: vec![],
            key_span: stamp.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&stamp);
        assert!(engine.prove_l2_candidate_strict(&claim, &stamp).is_err());
        assert!(engine.register_l2_candidates(&[], &stamp).is_err());
    }
    assert!(engine.l2_request_pinyin().is_none());
    assert_eq!(engine.display_pinyin(), "ni"); // Presentation only; not a phonetic proof.
    let selected = engine.handle(KeyEvent::Space);
    assert_eq!(selected.commit.as_deref(), Some("形碼"));
    assert!(selected.confirmed_expression.is_none());
    assert!(engine.last_commit().is_none());
    engine.set_scheme(InputScheme::QuanPin);
    feed(&mut engine, b"ni");
    assert_eq!(engine.resolve(&engine.frame().candidates[0].text), original);
}
