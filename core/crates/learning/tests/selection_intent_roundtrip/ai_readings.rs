use super::*;
use format::ai_contract::ProofKind;

#[test]
fn continuation_is_selectable_but_never_learned() {
    for kind in [ProofKind::BoundedContinuation, ProofKind::ContextSentence] {
        check_non_learning_tail(kind, "浩耗", "hao", &["hao"]);
    }
}

#[test]
fn exact_keys_with_an_unknown_character_cannot_teach_a_reading() {
    check_non_learning_tail(ProofKind::Exact, "浩倪", "haohao", &["hao"; 2]);
}

#[test]
fn deferred_continuation_never_authorizes_expression_observation() {
    for accepted in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = ai_tail_engine(dir.path());
        type_keys(&mut e, "hao");
        let token = l2_token(
            &mut e,
            "浩耗",
            &["hao"; 2],
            ProofKind::BoundedContinuation,
            &["hao"],
        );
        e.begin_deferred_selection();
        let frame = e
            .select_l2_candidate_with_intent(token, true, SelectionIntent::Explicit)
            .unwrap();
        assert_eq!(frame.commit.as_deref(), Some("浩耗"));
        assert!(frame.confirmed_expression.is_none());
        let receipt = e.end_deferred_selection(Some(1));
        assert!(!e.finish_deferred_selection(receipt, 1, accepted).unwrap());
        assert!(rows(&mut e, dir.path()).is_empty());
        let saved = learning::tsv::read::load(dir.path()).0;
        assert_eq!(saved.tick, u32::from(accepted));
        assert!(saved.expressions.is_empty());
    }
}

fn commit_tail(e: &mut Engine, token: u64, preview: bool, expected: &str) {
    if preview {
        let p = e.preview_l2_candidate(token).unwrap();
        assert_eq!(p.selected_text(), expected);
        let confirm = |e: &mut Engine, success| {
            e.confirm_commit_with_intent(p.clone(), receipt(&p, success), SelectionIntent::Explicit)
        };
        assert!(confirm(e, false).is_err());
        assert_eq!(e.learning_statistics().counts, 0);
        confirm(e, true).unwrap();
    } else {
        let frame = e
            .select_l2_candidate_with_intent(token, true, SelectionIntent::Explicit)
            .unwrap();
        assert_eq!(frame.commit.as_deref(), Some(expected));
    }
}

fn check_non_learning_tail(kind: ProofKind, text: &str, keys: &str, typed: &[&str]) {
    for locked in [true, false] {
        for preview in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            let mut e = ai_tail_engine(dir.path());
            target_for_preview(&mut e);
            let expected = if locked {
                type_keys(&mut e, "hao");
                format!("豪{text}")
            } else {
                text.to_owned()
            };
            type_keys(&mut e, keys);
            if locked {
                assert!(
                    select(&mut e, "豪", 3, SelectionIntent::Explicit)
                        .commit
                        .is_none()
                );
            }
            let token = l2_token(&mut e, text, &["hao"; 2], kind, typed);
            commit_tail(&mut e, token, preview, &expected);
            assert!(rows(&mut e, dir.path()).is_empty());
            let saved = learning::tsv::read::load(dir.path()).0;
            assert_eq!(saved.tick, 1);
            assert!(saved.expressions.is_empty(), "{expected} preview={preview}");
            assert!(saved.words.is_empty());
            let stamp = e.l2_registration_stamp();
            e.observe_expression_output(1, 1, 1);
            assert_eq!(
                e.l2_registration_stamp(),
                stamp,
                "unverified pending expression"
            );
            let mut reopened = ai_tail_engine(dir.path());
            type_keys(&mut reopened, if locked { "haohaohao" } else { "haohao" });
            assert!(
                !reopened
                    .candidates(0, 100)
                    .iter()
                    .any(|c| reopened.resolve(&c.text) == expected)
            );
        }
    }
}

#[test]
fn corrected_and_completed_entries_use_the_locally_proved_final_reading() {
    for (kind, keys, typed, text, reading) in [
        (
            ProofKind::Correction,
            "woan",
            &["wo", "an"][..],
            "我昂",
            &["wo", "ang"][..],
        ),
        (
            ProofKind::ExpressionCompletion,
            "woaihao",
            &["wo", "ai", "hao"],
            "我爱好书",
            &["wo", "ai", "hao", "shu"],
        ),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let mut config = EngineConfig::default();
        config.fuzzy = config.fuzzy.with(engine::FuzzyRule::AnAng, true);
        let mut e = Engine::new(
            Base::from_tsv("我昂\two ang\t100\n我\two\t10\n爱\tai\t10\n昂\tang\t10\n好\thao\t10\n书\tshu\t10\n")
                .unwrap(),
            config,
        )
        .with_learner(Box::new(FileLearner::open(
            dir.path(),
            LearnerConfig::default(),
        )));
        type_keys(&mut e, keys);
        let token = l2_token(&mut e, text, reading, kind, typed);
        e.select_l2_candidate_with_intent(token, true, SelectionIntent::Explicit)
            .unwrap();
        let votes = rows(&mut e, dir.path());
        if kind == ProofKind::Correction {
            assert_eq!(votes.len(), 1);
            assert_vote(&votes[0], text, reading, PreferenceRole::Pending);
            continue;
        }
        assert!(votes.is_empty());
        let saved = learning::tsv::read::load(dir.path()).0;
        assert_eq!(saved.expressions.len(), 1);
        assert_eq!(saved.expressions[0].text, text);
        let expected: Vec<_> = reading
            .iter()
            .map(|s| engine::syllable_id(s).unwrap())
            .collect();
        assert_eq!(saved.expressions[0].syllables, expected);
    }
}
