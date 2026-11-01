//! English selections must not enter Chinese learning, including mixed commits.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;

use engine::testkit::user_dictionary;
use engine::{
    Base, CandidateKind, Commit, CommittedSegment, Engine, EngineConfig, EnglishIndex, Frame,
    InputScheme, KeyEvent, SegmentSource, syllable_id,
};
use learning::tables::Tables;
use learning::tsv::{Rows, read};
use learning::{FileLearner, LearnerConfig};

fn segment(text: &str, reading: Option<&str>, source: SegmentSource) -> CommittedSegment {
    CommittedSegment {
        text: text.into(),
        syllables: reading
            .into_iter()
            .map(|s| syllable_id(s).unwrap())
            .collect(),
        source,
        selected: true,
    }
}

fn assert_no_english(rows: &Rows) {
    assert!(rows.words.iter().all(|row| !row.text.contains("app")));
    assert!(rows.counts.iter().all(|row| row.text != "app"));
    assert!(
        rows.ngrams
            .iter()
            .all(|row| { row.word != "app" && row.context.iter().all(|text| text != "app") })
    );
}

#[test]
fn english_segments_do_not_enter_chinese_tables() {
    let mut tables = Tables::default();
    for _ in 0..20 {
        tables.apply(
            &Commit {
                segments: vec![segment("app", None, SegmentSource::English)],
                context: None,
                confirmed: None,
                joined: None,
            },
            &LearnerConfig::default(),
        );
    }
    let rows = tables.to_rows();
    assert_eq!(rows.tick, 20);
    assert_no_english(&rows);
    assert!(rows.counts.is_empty());
    assert!(rows.ngrams.is_empty());
}

#[test]
fn english_breaks_the_ngram_chain_without_discarding_chinese() {
    let mut tables = Tables::default();
    tables.apply(
        &Commit {
            segments: vec![
                segment("我", Some("wo"), SegmentSource::Static(0)),
                segment("app", None, SegmentSource::English),
                segment("好", Some("hao"), SegmentSource::Static(1)),
                segment("你", Some("ni"), SegmentSource::Static(2)),
            ],
            context: None,
            confirmed: None,
            joined: None,
        },
        &LearnerConfig::default(),
    );
    let rows = tables.to_rows();
    assert_no_english(&rows);
    for word in ["我", "好", "你"] {
        assert!(rows.counts.iter().any(|row| row.text == word));
    }
    assert!(
        !rows
            .ngrams
            .iter()
            .any(|row| { row.context == ["我"] && row.word == "好" })
    );
    assert!(
        rows.ngrams
            .iter()
            .any(|row| { row.context == ["好"] && row.word == "你" })
    );
}

fn engine_on(dir: &Path, scheme: &str) -> Engine {
    let resource = format!(
        "{}\napp\tapp\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let base = Base::from_dictionary(user_dictionary(&[("我", "wo")]))
        .with_english(EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
    Engine::new(
        base,
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
    .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}

fn type_keys(engine: &mut Engine, keys: &str) {
    for key in keys.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
}

fn select(engine: &mut Engine, text: &str, kind: CandidateKind) -> Frame {
    let index = engine
        .frame()
        .candidates
        .iter()
        .position(|c| c.kind == kind && engine.resolve(&c.text) == text)
        .unwrap();
    engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()))
}

fn persisted(dir: &Path) -> Rows {
    let (rows, report) = read::load(dir);
    assert!(report.blocked_files.is_empty());
    assert!(report.corrupt_files.is_empty());
    assert_eq!(report.skipped_lines, 0);
    rows
}

#[test]
fn selected_chinese_then_english_persists_only_chinese() {
    for scheme in ["quanpin", "xiaohe"] {
        let dir = tempfile::tempdir().unwrap();
        let mut engine = engine_on(dir.path(), scheme);
        type_keys(&mut engine, "woapp");
        assert!(
            select(&mut engine, "我", CandidateKind::Char)
                .commit
                .is_none()
        );
        assert_eq!(
            select(&mut engine, "app", CandidateKind::English)
                .commit
                .as_deref(),
            Some("我app")
        );
        for _ in 0..20 {
            type_keys(&mut engine, "app");
            assert_eq!(
                select(&mut engine, "app", CandidateKind::English)
                    .commit
                    .as_deref(),
                Some("app")
            );
        }
        engine.persist().unwrap();
        let before = persisted(dir.path());
        assert_no_english(&before);
        assert!(before.words.is_empty(), "no cross-language joined word");
        let chinese = before.counts.iter().find(|row| row.text == "我").unwrap();
        assert_eq!(before.counts.len(), 1);
        drop(engine);

        let mut reopened = engine_on(dir.path(), scheme);
        type_keys(&mut reopened, "wo");
        let frame = reopened.frame();
        assert_eq!(reopened.resolve(&frame.candidates[0].text), "我");
        assert_eq!(
            reopened.handle(KeyEvent::Space).commit.as_deref(),
            Some("我")
        );
        reopened.persist().unwrap();
        let after = persisted(dir.path());
        assert_no_english(&after);
        let learned = after.counts.iter().find(|row| row.text == "我").unwrap();
        assert!(learned.last_tick > chinese.last_tick);
        assert!(learned.heat > chinese.heat);
    }
}
