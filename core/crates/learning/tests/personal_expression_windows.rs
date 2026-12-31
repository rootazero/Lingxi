//! Window cost is checked with row and registry counts, never timing thresholds.
#![allow(clippy::unwrap_used)]
use engine::{Base, Engine, EngineConfig, KeyEvent, SelectionIntent, SelectionThreshold};
use learning::{FileLearner, LearnerConfig, testkit::take_expression_rows};
use std::path::Path;

const KEYS: &str = "haohaohaohaohaohao";
fn word(i: usize) -> String {
    (0..6)
        .map(|bit| ['浩', '豪', '号', '耗'][(i >> (2 * bit)) & 3])
        .collect()
}
fn fixture() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let mut rows = String::from("# learning v1 tick=1\n");
    for i in 0..4096 {
        rows.push_str(&format!("hao hao hao hao hao hao\t{}\t1\t1\n", word(i)));
    }
    std::fs::write(dir.path().join("expressions-v1.tsv"), rows).unwrap();
    dir
}
fn ready(dir: &Path) -> Engine {
    let learner = FileLearner::open(dir, LearnerConfig::default());
    assert_eq!(learner.load_report().dropped_entries, 0);
    let config = EngineConfig {
        max_candidates: 1,
        ..Default::default()
    };
    let mut e = Engine::new(Base::from_tsv("好\thao\t100000\n").unwrap(), config)
        .with_learner(Box::new(learner));
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    for key in KEYS.bytes() {
        take_expression_rows();
        e.handle(KeyEvent::Char(key));
    }
    e
}
#[test]
fn full_bucket_window_work_is_bounded() {
    let dir = fixture();
    let mut e = ready(dir.path());
    let startup = (take_expression_rows(), e.registered_expression_count());
    assert_eq!(startup, (2, 1));
    assert!(e.frame().has_more);
    assert_eq!(take_expression_rows(), 2);
    for (offset, limit, expected_new) in [(0, 1, 0), (0, 9, 7), (90, 9, 9), (4088, 9, 9)] {
        let old = e.registered_expression_count();
        let page = e.candidates(offset, limit);
        let counts = (
            take_expression_rows(),
            e.registered_expression_count() - old,
        );
        assert!(
            counts.0 <= limit + 1 && counts.1 == expected_new,
            "window {offset} {counts:?}"
        );
        for (at, c) in page.iter().enumerate() {
            let index = offset + at;
            let expected = if index == 0 {
                "好".repeat(6)
            } else {
                word(index - 1)
            };
            assert_eq!(e.resolve(&c.text), expected);
        }
        assert_eq!(page.len(), limit);
    }
    let before = e.registered_expression_count();
    let identity = e.l1_candidate_identity(4096).unwrap();
    assert_eq!(identity.text, word(4095));
    assert_eq!(e.registered_expression_count(), before);
    assert!(take_expression_rows() <= 2);
    assert_eq!(
        e.handle_with_selection_intent(KeyEvent::Select(4096), SelectionIntent::Explicit)
            .commit,
        Some(word(4095))
    );
    assert!(take_expression_rows() <= 9);
    e.persist().unwrap();
    let e = ready(dir.path());
    assert!(take_expression_rows() <= 3);
    assert_eq!(e.registered_expression_count(), 1);
    assert_eq!(e.resolve(&e.candidates(0, 1)[0].text), word(4095));
    assert!(take_expression_rows() <= 2);
    assert_eq!(e.registered_expression_count(), 1);
    assert_eq!(e.resolve(&e.candidates(4096, 1)[0].text), word(4094));
    assert!(take_expression_rows() <= 9);
}

fn assert_all_pages(e: &Engine) {
    let all = e.candidates(0, usize::MAX);
    for width in [1, 3, 9] {
        for offset in (0..all.len()).step_by(width) {
            assert_eq!(
                e.candidates(offset, width),
                all[offset..(offset + width).min(all.len())]
            );
        }
    }
    assert!(e.candidates(all.len(), 1).is_empty());
    assert!(e.candidates(usize::MAX, 1).is_empty());
    assert!(e.candidates(0, 0).is_empty());
}

#[test]
fn mixed_readings_static_duplicates_and_auxiliary_filter_share_page_order() {
    use engine::{AuxiliaryConfig, AuxiliaryIndex, AuxiliaryWordRule};
    let dir = tempfile::tempdir().unwrap();
    let words = [
        ("xi an hao", "西安浩"),
        ("xian hao", "鲜耗"),
        ("xi an hao", "夕安好"),
        ("xian hao", "先好"),
        ("xian hao", "显浩"),
        ("xi an hao", "希安豪"),
        ("xian hao", "鲜号"),
        ("xi an hao", "熙安好"),
    ];
    let mut rows = String::from("# learning v1 tick=1\n");
    for (key, text) in words {
        rows.push_str(&format!("{key}\t{text}\t1\t1\n"));
    }
    std::fs::write(dir.path().join("expressions-v1.tsv"), rows).unwrap();
    let mut e = Engine::new(
        Base::from_tsv("先\txian\t100\n好\thao\t100\n先好\txian hao\t10000\n").unwrap(),
        EngineConfig::default(),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_auxiliary_index(Some(
        AuxiliaryIndex::parse("显浩\tns\n熙安好\tns\n鲜号\tns\n", AuxiliaryWordRule::None).unwrap(),
    ));
    e.configure_auxiliary(AuxiliaryConfig {
        enabled: true,
        ..Default::default()
    })
    .unwrap();
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    for key in b"xianhao" {
        e.handle(KeyEvent::Char(*key));
    }
    assert_all_pages(&e);
    assert_eq!(
        e.handle_with_selection_intent(KeyEvent::Select(7), SelectionIntent::Explicit)
            .commit
            .as_deref(),
        Some("熙安好")
    );
    for key in b"xianhao" {
        e.handle(KeyEvent::Char(*key));
    }
    assert_all_pages(&e);
    assert_eq!(e.resolve(&e.candidates(0, 1)[0].text), "熙安好");
    for key in b";n" {
        e.handle(KeyEvent::Char(*key));
    }
    assert_all_pages(&e);
    let filtered = e.candidates(0, usize::MAX);
    assert_eq!(
        filtered
            .iter()
            .map(|c| e.resolve(&c.text))
            .collect::<Vec<_>>(),
        ["熙安好", "显浩", "鲜号"]
    );
}

fn mixed_engine(dir: Option<&Path>) -> Engine {
    let mut tsv = String::from("好\thao\t100000\n");
    for i in (0..4096).step_by(2) {
        tsv.push_str(&format!(
            "{}\thao hao hao hao hao hao\t{}\n",
            word(i),
            5000 - i
        ));
    }
    let mut engine = Engine::new(
        Base::from_tsv(&tsv).unwrap(),
        EngineConfig {
            max_candidates: 1,
            ..Default::default()
        },
    );
    if let Some(dir) = dir {
        engine = engine.with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    }
    engine.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    for key in KEYS.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    engine
}

#[test]
fn mixed_full_bucket_excludes_existing_static_identities_before_seeking() {
    let dir = fixture();
    let mut e = mixed_engine(Some(dir.path()));
    take_expression_rows();
    e.take_expression_constructions();
    let old = e.registered_expression_count();
    let page = e.candidates(2048, 1);
    let counts = (
        take_expression_rows(),
        e.take_expression_constructions(),
        e.registered_expression_count() - old,
    );
    assert_eq!(e.resolve(&page[0].text), word(4095));
    assert!(
        counts.0 <= 2 && counts.1 <= 2 && counts.2 == 1,
        "deep window reads, constructions, registrations {counts:?}"
    );
    let base = mixed_engine(None).candidates(0, usize::MAX);
    assert_mixed_order(&e, &page, &base);
    assert_eq!(
        e.handle_with_selection_intent(KeyEvent::Select(2048), SelectionIntent::Explicit)
            .commit,
        Some(word(4095))
    );
    e.persist().unwrap();
    let mut e = mixed_engine(Some(dir.path()));
    assert_eq!(e.resolve(&e.candidates(0, 1)[0].text), word(4095));
    assert_eq!(e.candidates(2049, 1)[0], base[1]);
    let original = e.resolve(&base[1].text).to_owned();
    assert!(matches!(base[1].text, engine::TextRef::Static { .. }));
    assert_eq!(
        e.handle_with_selection_intent(KeyEvent::Select(2049), SelectionIntent::Explicit)
            .commit,
        Some(original)
    );
    e.persist().unwrap();
    let e = mixed_engine(Some(dir.path()));
    take_expression_rows();
    e.take_expression_constructions();
    assert_eq!(e.candidates(0, 1)[0], base[1]);
    assert_eq!(e.resolve(&e.candidates(1, 1)[0].text), word(4095));
    assert!(take_expression_rows() <= 5);
    assert!(e.take_expression_constructions() <= 5);
}

fn assert_mixed_order(e: &Engine, page: &[engine::Candidate], base: &[engine::Candidate]) {
    let all = e.candidates(0, usize::MAX);
    assert_eq!(&all[2048..2049], page);
    assert_eq!(all.len(), base.len() + 2048);
    assert_eq!(all[0], base[0]);
    assert_eq!(all[2049..], base[1..]);
    for (i, candidate) in all[1..=2048].iter().enumerate() {
        assert_eq!(e.resolve(&candidate.text), word(2 * i + 1));
        assert!(matches!(
            candidate.kind,
            engine::CandidateKind::PersonalExpression { .. }
        ));
    }
}
