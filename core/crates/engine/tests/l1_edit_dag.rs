//! One-edit recall uses original key coordinates and preserves the normal DAG.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::dag::{SpanPath, paths_from, paths_from_with_budget};
use engine::lattice::Lattice;
use engine::learner::Learner;
use engine::scorer::{Context, Scorer};
use engine::testkit::{FakeLearner, user_dictionary};
use engine::{Base, Engine, EngineConfig, KeyEvent};
use pinyin::correction::CorrectionBudget;
use pinyin::{EdgeOptions, InputScheme, SyllableSpec, syllable_id};

fn paths(keys: &[u8], correction: bool) -> Vec<SpanPath> {
    paths_from(
        InputScheme::QuanPin,
        &EdgeOptions {
            correction,
            ..EdgeOptions::PLAIN
        },
        keys,
        0,
        8,
        64,
    )
}

fn specs(reading: &[&str]) -> Vec<SyllableSpec> {
    reading
        .iter()
        .map(|text| SyllableSpec::exact(syllable_id(text).unwrap()))
        .collect()
}

#[test]
fn full_pinyin_one_edit_families() {
    for raw in [
        b"zhognguo".as_slice(),
        b"zhobgguo",
        b"zhongguoo",
        b"zhonguo",
    ] {
        let paths = paths(raw, true);
        let path = paths.iter().find(|path| {
            path.specs == specs(&["zhong", "guo"])
                && path.key_end() == raw.len()
                && path.spelling.correction == 1
        });
        let path = path.unwrap_or_else(|| panic!("missing zhong guo for {raw:?}"));
        assert_eq!(path.spelling.abbrev, 0);
        assert_eq!(path.spelling.partial, 0);
        assert_eq!(path.spelling.fuzzy, 0);
        assert_eq!(path.bounds.last(), Some(&raw.len()));
        assert!(path.bounds.windows(2).all(|pair| pair[0] < pair[1]));
    }
}

#[test]
fn cross_syllable_swap_is_atomic() {
    // Synthetic reading an + o: the n/o swap straddles the syllable boundary.
    let paths = paths(b"aon", true);
    assert!(paths.iter().any(|path| {
        path.specs == specs(&["an", "o"]) && path.bounds == [2, 3] && path.spelling.correction == 1
    }));
    assert!(!paths.iter().any(|path| {
        path.specs == specs(&["an"]) && path.bounds == [2] && path.spelling.correction == 1
    }));
}

#[test]
fn enabling_correction_keeps_normal_paths_and_bounds() {
    for raw in [b"zhongguo".as_slice(), b"xian", b"ni'hao", b"aon"] {
        let normal = paths(raw, false);
        let enabled = paths(raw, true);
        assert_eq!(
            normal,
            enabled
                .iter()
                .filter(|path| path.spelling.correction == 0)
                .cloned()
                .collect::<Vec<_>>()
        );
        assert!(enabled.len() <= 128);
    }
}

fn ranking_base() -> Base {
    Base::from_dictionary(user_dictionary(&[
        ("你", "ni"),
        ("高", "gao"),
        ("楼", "lou"),
    ]))
}

fn learned_alternative() -> FakeLearner {
    FakeLearner {
        user: Some(user_dictionary(&[("好", "hao")])),
        weights: [("好".to_owned(), 32.0)].into_iter().collect(),
        ..FakeLearner::default()
    }
}

#[test]
fn shared_endpoint_budget_keeps_a_later_corrected_word() {
    let base = engine::testkit::sample_base_with_lm();
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = true;
    let keys = b"woaiveijing";
    let scorer = Scorer::for_engine(&base, None, &config);
    let lexicon = scorer.lexicon();
    let expected = specs(&["bei", "jing"]);
    let words = lexicon.lookup(&expected, config.span_candidates);
    let arcs = engine::lattice::arcs::arcs_into(&lexicon, &config, keys, keys.len());
    assert!(arcs.iter().any(|arc| {
        arc.start == 4
            && arc.spelling.correction == 1
            && arc.word.is_some_and(|word| words.contains(&word))
    }));
}

#[test]
fn missing_key_word_prefix_keeps_its_whole_raw_span() {
    let base = Base::from_dictionary(user_dictionary(&[
        ("中国", "zhong guo"),
        ("中", "zhong"),
        ("国", "guo"),
        ("吗", "ma"),
    ]));
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = true;
    let scorer = Scorer::for_engine(&base, None, &config);
    let lexicon = scorer.lexicon();
    let words = lexicon.lookup(&specs(&["zhong", "guo"]), config.span_candidates);
    let keys = b"zhonguo";
    let arcs = engine::lattice::arcs::arcs_into(&lexicon, &config, keys, keys.len());
    assert!(arcs.iter().any(|arc| {
        arc.start == 0
            && arc.end == keys.len()
            && arc.spelling.correction == 1
            && arc.word.is_some_and(|word| words.contains(&word))
    }));
    let mut engine = Engine::new(base, config);
    for &key in b"zhonguoma" {
        engine.handle(KeyEvent::Char(key));
    }
    let frame = engine.frame();
    let candidate = frame
        .candidates
        .iter()
        .find(|candidate| engine.resolve(&candidate.text) == "中国")
        .unwrap();
    assert_eq!(usize::from(candidate.key_span), keys.len());
}
#[test]
fn default_correction_preserves_exact_partial_selection() {
    let mut engine = Engine::new(
        engine::testkit::sample_base_with_lm(),
        EngineConfig::default(),
    );
    for &key in b"nihao" {
        engine.handle(KeyEvent::Char(key));
    }
    let frame = engine.frame();
    let choice = frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "你" && candidate.key_span == 2);
    assert!(
        choice.is_some(),
        "{:?}",
        frame
            .candidates
            .iter()
            .map(|candidate| (engine.resolve(&candidate.text), candidate.key_span))
            .collect::<Vec<_>>()
    );
    engine.handle(KeyEvent::Select(choice.unwrap() as u32));
    assert_eq!(engine.keys(), b"hao");
}

fn built(
    base: &Base,
    config: &EngineConfig,
    keys: &[u8],
    learner: Option<&dyn Learner>,
) -> Lattice {
    let mut lattice = Lattice::new(Context::Start);
    lattice.rebuild(
        &Scorer::for_engine(base, learner, config),
        config,
        keys,
        Context::Start,
    );
    lattice
}

#[test]
fn correction_cannot_evict_clean_beam() {
    let base = ranking_base();
    let learner = learned_alternative();
    for width in [1, 2, 8] {
        let mut config = EngineConfig::new(InputScheme::QuanPin);
        config.beam_width = width;
        config.correction_enabled = false;
        let clean = built(&base, &config, b"nigaolou", Some(&learner));
        config.correction_enabled = true;
        let enabled = built(&base, &config, b"nigaolou", Some(&learner));
        let normal = enabled
            .best_traces(usize::MAX)
            .into_iter()
            .filter(|trace| trace.arcs.iter().all(|arc| arc.spelling.correction == 0))
            .collect::<Vec<_>>();
        assert_eq!(normal, clean.best_traces(usize::MAX), "beam width {width}");
    }
}

#[test]
fn correct_input_first_is_stable() {
    for keys in ["gao", "nigao", "nigaolou"] {
        let candidates = |correction| {
            let mut config = EngineConfig::new(InputScheme::QuanPin);
            config.beam_width = 1;
            config.correction_enabled = correction;
            let mut engine =
                Engine::new(ranking_base(), config).with_learner(Box::new(learned_alternative()));
            for key in keys.bytes() {
                engine.handle(KeyEvent::Char(key));
            }
            let frame = engine.frame();
            frame
                .candidates
                .iter()
                .map(|candidate| engine.resolve(&candidate.text).to_owned())
                .collect::<Vec<_>>()
        };
        let clean = candidates(false);
        let enabled = candidates(true);
        assert_eq!(enabled.first(), clean.first(), "{keys}: {enabled:?}");
        assert_eq!(
            enabled
                .into_iter()
                .filter(|text| clean.contains(text))
                .collect::<Vec<_>>(),
            clean,
            "{keys}"
        );
    }
}

#[test]
fn two_corrected_words_do_not_form_sentence() {
    let base = Base::from_dictionary(user_dictionary(&[("好", "hao"), ("的", "de")]));
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = true;
    let single = built(&base, &config, b"gaode", None);
    assert!(single.best_traces(usize::MAX).iter().any(|trace| {
        trace
            .arcs
            .iter()
            .map(|arc| arc.word.and_then(|id| base.dict.text(id)).unwrap_or(""))
            .collect::<String>()
            == "好的"
    }));
    let twice = built(&base, &config, b"gaofe", None);
    assert!(twice.best_traces(usize::MAX).iter().all(|trace| {
        trace
            .arcs
            .iter()
            .map(|arc| u16::from(arc.spelling.correction))
            .sum::<u16>()
            <= 1
    }));
}

#[test]
fn corrected_user_word_does_not_become_exact() {
    let base = ranking_base();
    let learner = learned_alternative();
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = true;
    let scorer = Scorer::for_engine(&base, Some(&learner), &config);
    let ranked = engine::candidates::prefix::rank(&scorer, &config, b"gao", Context::Start);
    let corrected = ranked
        .iter()
        .find(|ranked| scorer.lexicon().text(ranked.word_id) == Some("好"))
        .unwrap();
    assert!(!corrected.exact && !corrected.user_first());
    assert_eq!(corrected.key_span, 3);
}

#[test]
fn endpoint_budget_survives_multiple_root_calls() {
    let mut budget = CorrectionBudget::default();
    let options = EdgeOptions {
        correction: true,
        ..EdgeOptions::PLAIN
    };
    for _ in 0..64 {
        paths_from_with_budget(
            InputScheme::QuanPin,
            &options,
            b"zhognguo",
            0,
            8,
            64,
            &mut budget,
        );
        if budget.is_exhausted() {
            break;
        }
    }
    assert!(budget.is_exhausted());
    assert_eq!(
        paths_from_with_budget(
            InputScheme::QuanPin,
            &options,
            b"nihaoma",
            0,
            8,
            64,
            &mut budget
        ),
        paths(b"nihaoma", false)
    );
}

#[test]
fn correction_retains_the_following_exact_syllable() {
    assert!(paths(b"qeiyu", true).iter().any(|path| {
        path.specs == specs(&["wei", "yu"]) && path.key_end() == 5 && path.spelling.correction == 1
    }));
    for (raw, reading) in [
        (b"ahiqiao".as_slice(), ["shi", "qiao"]),
        (b"zinfan".as_slice(), ["xin", "fan"]),
    ] {
        assert!(
            paths(raw, true).iter().any(|path| {
                path.specs == specs(&reading)
                    && path.key_end() == raw.len()
                    && path.spelling.correction == 1
            }),
            "{raw:?}"
        );
    }
    let base = Base::from_tsv("微雨\twei yu\t100\n").unwrap();
    let config = EngineConfig::default();
    let mut engine = Engine::new(base, config);
    for key in b"qeiyu" {
        engine.handle(KeyEvent::Char(*key));
    }
    assert_eq!(engine.resolve(&engine.frame().candidates[0].text), "微雨");
    assert_eq!(
        engine
            .explain()
            .chosen
            .iter()
            .map(|arc| arc.text.as_str())
            .collect::<String>(),
        "微雨"
    );
}

#[test]
fn apostrophe_blocks_cross_boundary_edits() {
    let paths = paths(b"ao'n", true);
    assert!(!paths.iter().any(|path| {
        path.specs == specs(&["an", "o"]) && path.key_end() == 4 && path.spelling.correction == 1
    }));
}
