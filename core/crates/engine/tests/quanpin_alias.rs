//! Full-pinyin aliases share canonical readings without rewriting the user's keys.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::lattice::Lattice;
use engine::scorer::{Context, Scorer};
use engine::testkit::user_dictionary;
use engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind};

fn base() -> Base {
    Base::from_dictionary(user_dictionary(&[
        ("略", "lve"),
        ("虐", "nve"),
        ("好", "hao"),
        ("虐略", "nve lve"),
        ("略好", "lve hao"),
    ]))
}

fn config() -> EngineConfig {
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = false;
    config
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    for &key in keys.as_bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    engine.frame()
}

#[test]
fn umlaut_alias_candidates_use_canonical_dictionary_readings() {
    for (raw, canonical, text) in [
        ("lue", "lve", "略"),
        ("nue", "nve", "虐"),
        ("nuelue", "nvelve", "虐略"),
        ("lue'hao", "lve'hao", "略好"),
    ] {
        for keys in [raw, canonical] {
            let mut engine = Engine::new(base(), config());
            let frame = type_keys(&mut engine, keys);
            let index = frame
                .candidates
                .iter()
                .position(|candidate| {
                    engine.resolve(&candidate.text) == text
                        && usize::from(candidate.key_span) == keys.len()
                })
                .unwrap_or_else(|| panic!("{keys} missing {text}"));
            assert_eq!(
                engine
                    .handle(KeyEvent::Select(index as u32))
                    .commit
                    .as_deref(),
                Some(text)
            );
        }
    }
}

#[test]
fn umlaut_alias_keeps_raw_preedit_display_and_enter() {
    for raw in ["lue", "nue", "nuelue", "lue'hao"] {
        let mut engine = Engine::new(base(), config());
        let frame = type_keys(&mut engine, raw);
        assert_eq!(engine.keys(), raw.as_bytes());
        assert_eq!(engine.display_pinyin(), raw);
        assert_eq!(
            frame
                .preedit
                .iter()
                .map(|segment| segment.text.as_str())
                .collect::<String>(),
            raw
        );
        assert_eq!(engine.handle(KeyEvent::Enter).commit.as_deref(), Some(raw));
    }
}

#[test]
fn umlaut_alias_l2_requests_and_strict_proofs_use_standard_spelling() {
    for (raw, text, reading) in [
        ("lue", "略", "lve"),
        ("nue", "虐", "nve"),
        ("nuelue", "虐略", "nve lve"),
        ("lue'hao", "略好", "lve hao"),
    ] {
        let mut engine = Engine::new(base(), config());
        type_keys(&mut engine, raw);
        assert_eq!(engine.l2_request_pinyin().as_deref(), Some(reading));
        let stamp = engine.l2_registration_stamp();
        let mut claim = L2CandidateClaim {
            text: text.into(),
            typed_syllables: reading.split(' ').map(str::to_owned).collect(),
            normalized_syllables: reading.split(' ').map(str::to_owned).collect(),
            continuation_syllables: Vec::new(),
            key_span: stamp.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&stamp);
        assert!(
            engine.prove_l2_candidate_strict(&claim, &stamp).is_ok(),
            "{raw}"
        );
        claim.normalized_syllables[0] = if raw.starts_with('l') { "lue" } else { "nue" }.into();
        claim.proof_digest = claim.digest_for(&stamp);
        assert!(engine.prove_l2_candidate_strict(&claim, &stamp).is_err());
    }
}

#[test]
fn umlaut_alias_incremental_lattice_matches_rebuild_and_backspace() {
    let base = base();
    let config = config();
    let scorer = Scorer::for_base(&base, &config);
    for raw in [b"lue".as_slice(), b"nue", b"nuelue", b"lue'hao", b"nu'e"] {
        let mut incremental = Lattice::new(Context::Start);
        for end in 1..=raw.len() {
            incremental.push_key(&scorer, &config, &raw[..end]);
            let mut rebuilt = Lattice::new(Context::Start);
            rebuilt.rebuild(&scorer, &config, &raw[..end], Context::Start);
            assert_eq!(incremental, rebuilt, "{raw:?} prefix {end}");
        }
        incremental.pop_key();
        incremental.push_key(&scorer, &config, raw);
        let mut rebuilt = Lattice::new(Context::Start);
        rebuilt.rebuild(&scorer, &config, raw, Context::Start);
        assert_eq!(incremental, rebuilt, "{raw:?} after backspace and retype");
    }
}
