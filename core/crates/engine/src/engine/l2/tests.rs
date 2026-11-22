//! Inspect physical cleanup as well as the public stale-selection gate.
use super::*;
use crate::base::Base;
use crate::config::EngineConfig;
use crate::{KeyEvent, testkit::correction_engine};
use pinyin::{FuzzyMask, FuzzyRule, InputScheme};

fn fuzzy_engine(mask: FuzzyMask) -> Engine {
    let dictionary = crate::testkit::user_dictionary(&[("星", "xing")]);
    let mut engine = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.set_fuzzy_mask(mask);
    engine
}

fn correction_claim(
    engine: &Engine,
    text: &str,
    typed_syllable: &str,
    normalized_syllable: &str,
) -> (format::ai_contract::L2CandidateClaim, L2RegistrationStamp) {
    let stamp = engine.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: text.into(),
        typed_syllables: vec![typed_syllable.into()],
        normalized_syllables: vec![normalized_syllable.into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Correction,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    (claim, stamp)
}

fn type_xin(engine: &mut Engine) {
    for key in b"xin" {
        engine.handle(KeyEvent::Char(*key));
    }
}

fn registered() -> (Engine, L2RegistrationStamp, u64) {
    registered_engine(correction_engine("quanpin"))
}

fn registered_engine(mut engine: Engine) -> (Engine, L2RegistrationStamp, u64) {
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "你好".into(),
        typed_syllables: vec!["ni".into(), "hao".into()],
        normalized_syllables: vec!["ni".into(), "hao".into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = engine.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = engine.register_l2_candidates(&[candidate], &stamp).unwrap();
    engine.publish_l2_candidates(&stamp, &ids).unwrap();
    (engine, stamp, ids[0])
}

#[test]
fn correction_accepts_enabled_in_ing_rule() {
    let mut engine = fuzzy_engine(FuzzyMask::NONE.with(FuzzyRule::InIng, true));
    type_xin(&mut engine);
    let (claim, stamp) = correction_claim(&engine, "星", "xin", "xing");

    assert!(engine.prove_l2_candidate(&claim, &stamp).is_ok());
}

#[test]
fn correction_rejects_disabled_in_ing_rule() {
    let mut engine = fuzzy_engine(FuzzyMask::NONE);
    type_xin(&mut engine);
    let (claim, stamp) = correction_claim(&engine, "星", "xin", "xing");

    assert!(engine.prove_l2_candidate(&claim, &stamp).is_err());
}

#[test]
fn correction_rejects_non_fuzzy_substitution() {
    let mut engine = fuzzy_engine(FuzzyMask::NONE.with(FuzzyRule::AnAng, true));
    type_xin(&mut engine);
    let (claim, stamp) = correction_claim(&engine, "星", "xin", "xing");

    assert!(engine.prove_l2_candidate(&claim, &stamp).is_err());
}

fn shuangpin_exact_claim(
    engine: &Engine,
    text: &str,
    syllables: &[&str],
) -> (L2CandidateClaim, L2RegistrationStamp) {
    let stamp = engine.l2_registration_stamp();
    let syllables: Vec<String> = syllables.iter().map(|s| (*s).into()).collect();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: syllables.clone(),
        normalized_syllables: syllables,
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    (claim, stamp)
}

#[test]
fn shuangpin_exact_proof_absorbs_one_trailing_separator_without_adding_a_syllable() {
    let mut engine = correction_engine("xiaohe");
    for key in b"ni'" {
        engine.handle(KeyEvent::Char(*key));
    }
    let (claim, stamp) = shuangpin_exact_claim(&engine, "你", &["ni"]);

    let proof = engine.prove_l2_candidate(&claim, &stamp).unwrap();
    assert_eq!(proof.syllable_path.len(), 1);
    assert_eq!(proof.syllable_path[0].syllable, "ni");
    assert_eq!(proof.syllable_path[0].key_span, stamp.remaining_key_span);
    assert_eq!(stamp.remaining_key_span.start, 0);
    assert_eq!(stamp.remaining_key_span.end, 3);
}

#[test]
fn shuangpin_exact_proof_rejects_an_unmatched_repeated_separator() {
    let mut engine = correction_engine("xiaohe");
    for key in b"ni''hc" {
        engine.handle(KeyEvent::Char(*key));
    }
    let (claim, stamp) = shuangpin_exact_claim(&engine, "你好", &["ni", "hao"]);

    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
}

#[test]
fn shuangpin_fuzzy_and_corrected_edges_cannot_become_exact_proofs() {
    let mut fuzzy = correction_engine("xiaohe");
    fuzzy.set_fuzzy_mask(FuzzyMask::NONE.with(FuzzyRule::InIng, true));
    for key in b"xb" {
        fuzzy.handle(KeyEvent::Char(*key));
    }
    let fuzzy_edges = fuzzy
        .config()
        .scheme
        .edges_at(b"xb", 0, &fuzzy.config().edge_options());
    assert!(
        fuzzy_edges.iter().any(|edge| {
            edge.kind == pinyin::SpellingKind::Fuzzy
                && edge.spec.lo == pinyin::syllable_id("xing").unwrap()
        }),
        "premise: xb has a fuzzy xing edge: {fuzzy_edges:?}"
    );
    let (claim, stamp) = shuangpin_exact_claim(&fuzzy, "龘", &["xing"]);
    assert_eq!(
        fuzzy.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );

    let mut corrected = correction_engine("xiaohe");
    for key in b"ap" {
        corrected.handle(KeyEvent::Char(*key));
    }
    let corrected_edges =
        corrected
            .config()
            .scheme
            .edges_at(b"ap", 0, &corrected.config().edge_options());
    assert!(
        corrected_edges.iter().any(|edge| {
            edge.kind == pinyin::SpellingKind::Correction
                && edge.spec.lo == pinyin::syllable_id("ao").unwrap()
        }),
        "premise: ap has a corrected ao edge: {corrected_edges:?}"
    );
    let (claim, stamp) = shuangpin_exact_claim(&corrected, "龘", &["ao"]);
    assert_eq!(
        corrected.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
}

#[test]
fn stale_rollback_reclaims_entries_instead_of_only_hiding_them() {
    let (mut engine, stamp, token) = registered();
    engine.handle(KeyEvent::Backspace);
    assert!(engine.validate_l2_stamp(&stamp).is_err());
    assert_eq!(
        engine.ai_commits.entries.len(),
        1,
        "stale memory is lazily reclaimed off Track A"
    );
    engine.discard_l2_candidates(&stamp).unwrap();
    assert!(engine.ai_commits.entries.is_empty());
    assert!(engine.preview_l2_candidate(token).is_err());
}

#[test]
fn reset_eagerly_reclaims_the_registration_not_just_its_revision() {
    let (mut engine, _, _) = registered();
    engine.reset();
    assert!(engine.ai_commits.entries.is_empty());
    assert!(engine.ai_commits.associations.is_empty());
    assert!(engine.ai_commits.target.is_none());
}

/// L2 选择必须走与 L1 相同的 `finish_commit`：普通候选提交、一次性 token、
/// 默认不把 AI 词持久写进 L1 学习层。
#[test]
fn select_l2_candidate_commits_once_and_does_not_learn_by_default() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, stamp, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert!(engine.validate_l2_stamp(&stamp).is_ok());

    let frame = engine.select_l2_candidate(token).unwrap();
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(
        frame.preedit.is_empty(),
        "composition is consumed by commit"
    );
    assert!(frame.candidates.is_empty());
    assert!(engine.keys() == b"", "keys consumed");
    assert!(
        log.commits().is_empty(),
        "AI candidate is never written to the learning layer by default"
    );

    // 已消费：重复选择失败闭合，且不再产生第二次提交。
    assert_eq!(
        engine.select_l2_candidate(token).unwrap_err(),
        crate::L2TokenError::Unknown
    );
    assert!(log.commits().is_empty());
}

/// 只有显式用户学习开关（且全局 learning 仍开启）才允许把 AI 词写入学习层。
#[test]
fn select_l2_candidate_learns_only_on_explicit_opt_in() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert!(
        engine
            .select_l2_candidate_with_learning(token, true)
            .is_ok()
    );
    assert_eq!(log.commits().len(), 1, "explicit opt-in records one commit");
    assert_eq!(log.commits()[0].segments.len(), 1);
    assert_eq!(
        log.commits()[0].segments[0].source,
        crate::SegmentSource::L2Candidate
    );

    // 全局 learning 关闭时，显式开关也不得学习。
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    engine.set_learning(false);
    assert!(
        engine
            .select_l2_candidate_with_learning(token, true)
            .is_ok()
    );
    assert!(log.commits().is_empty());
}

/// 过期 stamp / 未知 token：无提交、无学习、不清注册表（token 仍可能被正确重试）。
#[test]
fn select_l2_candidate_fails_closed_without_commit_or_learning() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert_eq!(
        engine.select_l2_candidate(token + 1).unwrap_err(),
        crate::L2TokenError::Unknown
    );
    engine.handle(KeyEvent::Backspace);
    assert_eq!(
        engine.select_l2_candidate(token).unwrap_err(),
        crate::L2TokenError::Stale
    );
    assert!(log.commits().is_empty());
    assert_eq!(
        engine.ai_commits.entries.len(),
        1,
        "failed select keeps registry"
    );
}

// ---- 领域词典（独立 `domain.lx`）里才有的专名 ------------------------------------

/// 只存在于领域词典的专名，以及它的规范读音。`correction_engine` 的 base 里既没有这个
/// 词，也没有它的整条音节链候选。
const DOMAIN_WORD: (&str, &str) = ("渊海子平", "yuan hai zi ping");
const DOMAIN_KEYS: &[u8] = b"yuanhaiziping";
const DOMAIN_SYLLABLES: &[&str] = &["yuan", "hai", "zi", "ping"];

/// 与 `correction_engine` 相同的 base，额外挂上只含 [`DOMAIN_WORD`] 的领域词典。
fn domain_engine() -> Engine {
    let base = Base::from_tsv(crate::testkit::CORRECTION_TSV)
        .expect("correction fixture parses")
        .with_domain(crate::testkit::user_dictionary(&[DOMAIN_WORD]));
    Engine::new(
        base,
        EngineConfig::new(InputScheme::by_name("quanpin").expect("known scheme")),
    )
}

/// 键入领域词全拼后按当前 stamp 构造一份 exact 声明（摘要与 `key_span` 与 stamp 一致）。
fn domain_claim(stamp: &L2RegistrationStamp, text: &str) -> format::ai_contract::L2CandidateClaim {
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: text.into(),
        typed_syllables: DOMAIN_SYLLABLES.iter().map(|s| (*s).into()).collect(),
        normalized_syllables: DOMAIN_SYLLABLES.iter().map(|s| (*s).into()).collect(),
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(stamp);
    claim
}

fn type_domain_keys(engine: &mut Engine) -> L2RegistrationStamp {
    for key in DOMAIN_KEYS {
        engine.handle(KeyEvent::Char(*key));
    }
    engine.l2_registration_stamp()
}

/// 领域词典是本地读音证明的合法来源：exact 全 span + 领域词读音即可证明并上屏，
/// 不需要该词同时出现在 base 里。
#[test]
fn domain_only_word_proves_publishes_and_commits() {
    let mut engine = domain_engine();
    let stamp = type_domain_keys(&mut engine);

    // 词确实只在领域词典里：L1 候选已经能给出它。
    let frame = engine.frame();
    assert!(
        frame
            .candidates
            .iter()
            .any(|candidate| engine.resolve(&candidate.text) == DOMAIN_WORD.0),
        "domain word should be an L1 candidate: {:?}",
        frame
            .candidates
            .iter()
            .map(|c| engine.resolve(&c.text))
            .collect::<Vec<_>>()
    );

    let claim = domain_claim(&stamp, DOMAIN_WORD.0);
    let proof = engine
        .prove_l2_candidate(&claim, &stamp)
        .expect("domain-only word has a local exact reading");
    assert_eq!(proof.candidate_readings.len(), 1);
    assert_eq!(proof.candidate_readings[0].text, DOMAIN_WORD.0);
    assert_eq!(
        proof
            .syllable_path
            .iter()
            .map(|span| span.syllable.as_str())
            .collect::<Vec<_>>(),
        DOMAIN_SYLLABLES,
        "proof must cover the whole remaining key span exactly"
    );

    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof)
        .expect("proof validates against the stamp");
    let ids = engine
        .register_l2_candidates(&[candidate], &stamp)
        .expect("domain reading is accepted at registration");
    engine
        .publish_l2_candidates(&stamp, &ids)
        .expect("published batch is selectable");

    let frame = engine
        .select_l2_candidate(ids[0])
        .expect("published domain token commits");
    assert_eq!(frame.commit.as_deref(), Some(DOMAIN_WORD.0));
    assert!(frame.preedit.is_empty(), "composition is consumed");
    assert!(engine.keys().is_empty(), "keys are consumed");
    assert!(
        engine.ai_commits.entries.is_empty(),
        "token is consumed after commit"
    );
}

/// 词库外的 AI 候选只要完整覆盖当前输入拼音，就可以进入 L2；这正是补词库短板的用途。
#[test]
fn out_of_dictionary_candidate_with_exact_coverage_is_selectable() {
    let mut engine = correction_engine("quanpin");
    let stamp = type_domain_keys(&mut engine);
    let claim = domain_claim(&stamp, DOMAIN_WORD.0);
    let proof = engine
        .prove_l2_candidate(&claim, &stamp)
        .expect("词库外候选仍可由完整输入拼音证明");
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof)
        .expect("exact coverage proof validates");
    let ids = engine
        .register_l2_candidates(&[candidate], &stamp)
        .expect("registration accepts an OOV AI candidate");
    engine.publish_l2_candidates(&stamp, &ids).unwrap();
    let frame = engine
        .select_l2_candidate(ids[0])
        .expect("published OOV AI candidate commits");
    assert_eq!(frame.commit.as_deref(), Some(DOMAIN_WORD.0));
    assert!(frame.preedit.is_empty());
}

#[test]
fn bounded_continuation_accepts_oov_composition_with_proven_prefix_and_suffix() {
    let mut engine = domain_engine();
    let stamp = type_domain_keys(&mut engine);
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "渊海子平你好".into(),
        typed_syllables: DOMAIN_SYLLABLES.iter().map(|s| (*s).into()).collect(),
        normalized_syllables: DOMAIN_SYLLABLES
            .iter()
            .copied()
            .chain(["ni", "hao"])
            .map(Into::into)
            .collect(),
        continuation_syllables: vec!["ni".into(), "hao".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::BoundedContinuation,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);

    engine
        .prove_l2_candidate(&claim, &stamp)
        .expect("a proven prefix and suffix can form an out-of-dictionary L2 phrase");
}
/// 词库不再参与准入，但错误音节顺序仍必须被当前 raw key 的 exact path 拒绝。
#[test]
fn mismatched_syllables_still_fail_exact_coverage() {
    let mut engine = domain_engine();
    let stamp = type_domain_keys(&mut engine);
    let mut claim = domain_claim(&stamp, DOMAIN_WORD.0);
    claim.normalized_syllables[3] = "qing".into();
    claim.proof_digest = claim.digest_for(&stamp);

    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
    assert!(engine.ai_commits.entries.is_empty());
}

fn exact_reading_claim(
    rows: &[(&str, &str)],
    text: &str,
    syllables: &[&str],
) -> Result<Vec<u16>, crate::L2TokenError> {
    let mut engine = Engine::new(
        Base::from_dictionary(crate::testkit::user_dictionary(rows)),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for key in syllables.concat().bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: text.into(),
        typed_syllables: syllables.iter().map(|s| (*s).into()).collect(),
        normalized_syllables: syllables.iter().map(|s| (*s).into()).collect(),
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    engine.validate_l2_exact_coverage(&claim, &stamp)
}

const READING_ROWS: &[(&str, &str)] = &[
    ("你", "ni"),
    ("好", "hao"),
    ("甲", "jia"),
    ("乙", "yi"),
    ("丙", "bing"),
    ("丁", "ding"),
    ("戊", "wu"),
    ("己", "ji"),
    ("庚", "geng"),
    ("辛", "xin"),
];

/// Known per-character readings prove an OOV phrase; one wrong known reading rejects it.
#[test]
fn exact_reading_proof_keeps_known_match_and_known_mismatch_rules() {
    assert!(exact_reading_claim(READING_ROWS, "你好", &["ni", "hao"]).is_ok());
    assert_eq!(
        exact_reading_claim(READING_ROWS, "好你", &["ni", "hao"]).err(),
        Some(crate::L2TokenError::Reading)
    );
}

fn strict_exact_fixture(
    rows: &[(&str, &str)],
    text: &str,
) -> (Engine, L2CandidateClaim, L2RegistrationStamp) {
    let mut engine = Engine::new(
        Base::from_dictionary(crate::testkit::user_dictionary(rows)),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: vec!["ni".into(), "hao".into()],
        normalized_syllables: vec!["ni".into(), "hao".into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    (engine, claim, stamp)
}

#[test]
fn strict_exact_reading_requires_positive_word_or_every_character_without_changing_legacy() {
    for (rows, text, legacy, strict) in [
        (READING_ROWS, "你好", true, true),
        (&[("你好", "ni hao")][..], "你好", true, true),
        (READING_ROWS, "好龘", true, false),
        (READING_ROWS, "你龘", true, false),
        (READING_ROWS, "龘龘", true, false),
        (READING_ROWS, "好你", false, false),
    ] {
        let (engine, claim, stamp) = strict_exact_fixture(rows, text);
        assert_eq!(
            engine.prove_l2_candidate(&claim, &stamp).is_ok(),
            legacy,
            "legacy {text}"
        );
        assert_eq!(
            engine.prove_l2_candidate_strict(&claim, &stamp).is_ok(),
            strict,
            "strict {text}"
        );
        assert!(engine.ai_commits.entries.is_empty());
    }
}

#[test]
fn strict_exact_reading_still_requires_current_full_span_and_exact_kind() {
    for mutation in 0..3 {
        let (mut engine, mut claim, stamp) = strict_exact_fixture(READING_ROWS, "你好");
        match mutation {
            0 => claim.key_span.end -= 1,
            1 => {
                engine.handle(KeyEvent::Char(b'a'));
            }
            _ => claim.proof_kind = ProofKind::Correction,
        }
        claim.proof_digest = claim.digest_for(&stamp);
        assert!(engine.prove_l2_candidate_strict(&claim, &stamp).is_err());
        assert!(engine.ai_commits.entries.is_empty());
    }
}

/// Any locally unknown character keeps the OOV allowance, even beside a mismatched one.
#[test]
fn exact_reading_proof_keeps_unknown_character_allowance() {
    assert!(exact_reading_claim(READING_ROWS, "你龘", &["ni", "hao"]).is_ok());
    assert!(exact_reading_claim(READING_ROWS, "好龘", &["ni", "hao"]).is_ok());
    assert!(exact_reading_claim(READING_ROWS, "龘龘", &["hao", "hao"]).is_ok());
}

/// Repeated and distinct known characters with wrong declared readings are each found,
/// and the exact key path still rejects a reading the raw keys do not cover.
#[test]
fn exact_reading_proof_rejects_repeated_and_distinct_known_mismatches() {
    let hao = ["hao"; 16];
    assert_eq!(
        exact_reading_claim(READING_ROWS, &"甲".repeat(16), &hao).err(),
        Some(crate::L2TokenError::Reading)
    );
    assert_eq!(
        exact_reading_claim(READING_ROWS, "甲乙丙丁戊己庚辛甲乙丙丁戊己庚辛", &hao).err(),
        Some(crate::L2TokenError::Reading)
    );
    assert!(exact_reading_claim(READING_ROWS, "甲乙丙丁戊己庚辛甲乙丙丁戊己庚龘", &hao).is_ok());
    let mut engine = Engine::new(
        Base::from_dictionary(crate::testkit::user_dictionary(READING_ROWS)),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut partial = format::ai_contract::L2CandidateClaim {
        text: "你".into(),
        typed_syllables: vec!["ni".into()],
        normalized_syllables: vec!["ni".into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    partial.proof_digest = partial.digest_for(&stamp);
    assert_eq!(
        engine.validate_l2_exact_coverage(&partial, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
}

/// A known reading that exists only in the domain dictionary still counts as local.
#[test]
fn exact_reading_proof_counts_domain_only_character_readings() {
    let base = Base::from_dictionary(crate::testkit::user_dictionary(&[("好", "hao")]))
        .with_domain(crate::testkit::user_dictionary(&[("甲", "jia")]));
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
    for key in b"haohao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "好甲".into(),
        typed_syllables: vec!["hao".into(), "hao".into()],
        normalized_syllables: vec!["hao".into(), "hao".into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    assert_eq!(
        engine.validate_l2_exact_coverage(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
}

// ---- 固定表达补全：逐字单字读音校验 ------------------------------------------------

fn expression_engine(rows: &[(&str, &str)]) -> Engine {
    Engine::new(
        Base::from_dictionary(crate::testkit::user_dictionary(rows)),
        EngineConfig::new(InputScheme::QuanPin),
    )
}

fn type_expression_keys(engine: &mut Engine, keys: &[u8]) -> L2RegistrationStamp {
    for key in keys {
        engine.handle(KeyEvent::Char(*key));
    }
    engine.l2_registration_stamp()
}

fn expression_completion_claim(
    stamp: &L2RegistrationStamp,
    text: &str,
    typed: &[&str],
    continuation: &[&str],
) -> format::ai_contract::L2CandidateClaim {
    let typed_syllables: Vec<String> = typed.iter().map(|s| (*s).into()).collect();
    let normalized_syllables = typed_syllables
        .iter()
        .cloned()
        .chain(continuation.iter().map(|s| (*s).into()))
        .collect();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: text.into(),
        typed_syllables,
        normalized_syllables,
        continuation_syllables: continuation.iter().map(|s| (*s).into()).collect(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::ExpressionCompletion,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(stamp);
    claim
}

#[test]
fn expression_completion_accepts_all_known_character_readings() {
    let mut engine = expression_engine(&[
        ("床", "chuang"),
        ("前", "qian"),
        ("明", "ming"),
        ("月", "yue"),
        ("光", "guang"),
    ]);
    let stamp = type_expression_keys(&mut engine, b"chuangqianmingyue");
    let claim = expression_completion_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
    );
    engine
        .prove_l2_candidate(&claim, &stamp)
        .expect("every character has its declared single-character reading");
}

#[test]
fn expression_completion_rejects_character_with_no_lexicon_reading() {
    let mut engine =
        expression_engine(&[("罕", "han"), ("见", "jian"), ("字", "zi"), ("了", "le")]);
    let stamp = type_expression_keys(&mut engine, b"qihanjianzi");
    let claim =
        expression_completion_claim(&stamp, "㐀罕见字了", &["qi", "han", "jian", "zi"], &["le"]);
    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading),
        "one character without a local reading rejects the whole completion"
    );
}

#[test]
fn expression_completion_rejects_known_character_with_wrong_reading() {
    let mut engine = expression_engine(&[
        ("床", "chuang"),
        ("前", "qian"),
        ("明", "ming"),
        ("月", "yue"),
        ("光", "guang"),
    ]);
    let stamp = type_expression_keys(&mut engine, b"qianqianmingyue");
    let claim = expression_completion_claim(
        &stamp,
        "床前明月光",
        &["qian", "qian", "ming", "yue"],
        &["guang"],
    );
    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading)
    );
}

/// 17 字补全超过学习层单词上限：选择仍要整体提交，但不能产生确认表达。
#[test]
fn expression_completion_selects_and_learns_without_a_confirmed_expression() {
    let learner = crate::testkit::FakeLearner::default();
    let mut engine = expression_engine(&[
        ("床", "chuang"),
        ("前", "qian"),
        ("明", "ming"),
        ("月", "yue"),
        ("光", "guang"),
        ("疑", "yi"),
        ("是", "shi"),
        ("地", "di"),
        ("上", "shang"),
        ("霜", "shuang"),
        ("举", "ju"),
        ("头", "tou"),
        ("望", "wang"),
        ("低", "di"),
    ])
    .with_learner(Box::new(learner));
    engine.set_learning(true);
    let stamp = type_expression_keys(&mut engine, b"chuangqianmingyue");
    let text = "床前明月光疑是地上霜举头望明月低头";
    assert_eq!(text.chars().count(), 17);
    let claim = expression_completion_claim(
        &stamp,
        text,
        &["chuang", "qian", "ming", "yue"],
        &[
            "guang", "yi", "shi", "di", "shang", "shuang", "ju", "tou", "wang", "ming", "yue",
            "di", "tou",
        ],
    );
    let proof = engine.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = engine.register_l2_candidates(&[candidate], &stamp).unwrap();
    engine.publish_l2_candidates(&stamp, &ids).unwrap();

    let frame = engine
        .select_l2_candidate_with_learning(ids[0], true)
        .unwrap();
    assert_eq!(frame.commit.as_deref(), Some(text));
    assert_eq!(
        frame.confirmed_expression, None,
        "a 17-character completion never becomes a confirmed expression"
    );
    assert!(
        engine.ai_commits.entries.is_empty(),
        "token is consumed once"
    );
}

#[test]
fn expression_completion_rejects_wrong_reading_only_in_the_continuation() {
    let mut engine = expression_engine(&[
        ("床", "chuang"),
        ("前", "qian"),
        ("明", "ming"),
        ("月", "yue"),
        ("光", "guang"),
    ]);
    let stamp = type_expression_keys(&mut engine, b"chuangqianmingyue");
    let claim = expression_completion_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guan"],
    );
    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading),
        "the typed prefix is correct; only the appended 光 reading is wrong"
    );
}

#[test]
fn expression_completion_rejects_known_word_without_single_character_readings() {
    let mut engine = expression_engine(&[
        ("好人好事多", "hao ren hao shi duo"),
        ("好", "hao"),
        ("人", "ren"),
        ("事", "shi"),
    ]);
    let stamp = type_expression_keys(&mut engine, b"haorenhaoshi");
    let ids = ["hao", "ren", "hao", "shi", "duo"]
        .map(|s| pinyin::syllable_id(s).unwrap())
        .to_vec();
    assert!(
        engine.lexicon().find(&ids, "好人好事多").is_some(),
        "premise: the whole text is a lexicon word with exactly this reading"
    );
    assert!(
        engine
            .lexicon()
            .find(&[pinyin::syllable_id("duo").unwrap()], "多")
            .is_none(),
        "premise: 多 has no single-character reading"
    );
    let claim = expression_completion_claim(
        &stamp,
        "好人好事多",
        &["hao", "ren", "hao", "shi"],
        &["duo"],
    );
    assert_eq!(
        engine.prove_l2_candidate(&claim, &stamp).err(),
        Some(crate::L2TokenError::Reading),
        "a whole-text lexicon word cannot substitute for per-character proof"
    );
}
