//! 真实引擎的加载保护、生命周期恢复与两种输入方案学习往返。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::testkit::sample_base_with_lm;
use lingxi_engine::{
    Commit, CommittedSegment, Engine, EngineConfig, InputScheme, KeyEvent, LearnError, Learner,
    SegmentSource, syllable_id,
};
use lingxi_learning::{FileLearner, LearnerConfig};
use std::{collections::BTreeMap, ffi::OsString, path::Path};

fn snapshot(dir: &Path) -> BTreeMap<OsString, Vec<u8>> {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            assert!(e.file_type().unwrap().is_file());
            (e.file_name(), std::fs::read(e.path()).unwrap())
        })
        .collect()
}

fn engine(dir: &Path, scheme: &str) -> Engine {
    let learner = FileLearner::open(dir, LearnerConfig::default());
    Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    )
    .with_learner(Box::new(learner))
}

fn type_keys(engine: &mut Engine, keys: &str) {
    for key in keys.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
}

#[test]
fn engine_blocked_persist_preserves_directory() {
    for name in ["words.tsv", "counts.tsv", "ngram.tsv"] {
        let dir = tempfile::tempdir().unwrap();
        lingxi_learning::testkit::write_sample_tables(dir.path());
        std::fs::write(
            dir.path().join(name),
            "# lingxi-learning v2 tick=99\nprivate\n",
        )
        .unwrap();
        std::fs::write(dir.path().join("counts.tsv.tmp"), "temporary").unwrap();
        std::fs::write(dir.path().join("words.tsv.corrupt"), "backup").unwrap();
        let before = snapshot(dir.path());
        let mut engine = engine(dir.path(), "quanpin");
        type_keys(&mut engine, "nihao");
        assert!(engine.handle(KeyEvent::Space).commit.is_some());
        engine.reset();
        assert!(engine.persist_hint());
        assert!(
            matches!(engine.persist(), Err(lingxi_engine::Error::Learning(LearnError::LoadBlocked { files })) if files == [name])
        );
        assert_eq!(snapshot(dir.path()), before);
        engine.reset();
        assert!(engine.persist_hint());
    }
}

fn commit() -> Commit {
    Commit {
        context: None,
        joined: None,
        segments: vec![CommittedSegment {
            text: "豪".into(),
            syllables: vec![syllable_id("hao").unwrap()],
            selected: true,
            source: SegmentSource::Sentence,
        }],
    }
}

#[test]
fn old_instance_stays_blocked_new_instance_reloads() {
    let dir = tempfile::tempdir().unwrap();
    lingxi_learning::testkit::write_sample_tables(dir.path());
    let path = dir.path().join("counts.tsv");
    let original = std::fs::read(&path).unwrap();
    std::fs::write(&path, "# lingxi-learning v2\n").unwrap();
    let mut old = FileLearner::open(dir.path(), LearnerConfig::default());
    old.on_commit(&commit());
    assert!(old.weight("豪") > 0.0);
    std::fs::write(&path, original).unwrap();
    let before = snapshot(dir.path());
    assert!(matches!(old.persist(), Err(LearnError::LoadBlocked { .. })));
    assert_eq!(snapshot(dir.path()), before);
    let mut new = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(new.load_report().blocked_files.is_empty());
    assert_eq!(new.weight("豪"), 0.0);
    assert!(new.weight("好哒") > 0.0);
    new.on_commit(&commit());
    new.persist().unwrap();
    let reopened = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(reopened.weight("豪") > 0.0);
    assert!(reopened.load_report().blocked_files.is_empty());
}

#[test]
fn healthy_learning_roundtrip_supports_both_schemes() {
    for (scheme, keys) in [("quanpin", "hao"), ("xiaohe", "hc")] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = engine(dir.path(), scheme);
        for _ in 0..10 {
            e.reset();
            type_keys(&mut e, keys);
            let frame = e.frame();
            let i = frame
                .candidates
                .iter()
                .position(|c| e.resolve(&c.text) == "豪")
                .unwrap();
            assert_eq!(
                e.handle(KeyEvent::Select(i.try_into().unwrap()))
                    .commit
                    .as_deref(),
                Some("豪")
            );
        }
        e.persist().unwrap();
        assert!(
            FileLearner::open(dir.path(), LearnerConfig::default())
                .load_report()
                .blocked_files
                .is_empty()
        );
        let mut reopened = engine(dir.path(), scheme);
        type_keys(&mut reopened, keys);
        let frame = reopened.frame();
        assert_eq!(
            reopened.resolve(&frame.candidates[0].text),
            "豪",
            "{scheme}"
        );
    }
}

#[test]
fn blocked_persist_keeps_delta_visible_and_disk_untouched() {
    for name in ["words.tsv", "counts.tsv", "ngram.tsv"] {
        let dir = tempfile::tempdir().unwrap();
        lingxi_learning::testkit::write_sample_tables(dir.path());
        std::fs::write(
            dir.path().join(name),
            "# lingxi-learning v2 tick=99\nprivate\n",
        )
        .unwrap();
        for file in ["words.tsv.tmp", "counts.tsv.tmp", "ngram.tsv.tmp"] {
            std::fs::write(dir.path().join(file), "temporary").unwrap();
        }
        let before = snapshot(dir.path());
        let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
        learner.on_commit(&Commit {
            joined: Some(lingxi_engine::JoinedWord {
                text: "豪的".into(),
                syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
                exists: false,
            }),
            ..commit()
        });
        let key = [syllable_id("hao").unwrap(), syllable_id("de").unwrap()];
        let id = learner.user_words().unwrap().find(&key, "豪的").unwrap();
        assert_ne!(id & lingxi_engine::lexicon::DELTA_USER_TAG, 0);
        let epoch = learner.user_words_epoch();
        assert!(
            matches!(learner.persist(), Err(LearnError::LoadBlocked { files }) if files == [name])
        );
        assert_eq!(learner.user_words_epoch(), epoch);
        assert_eq!(learner.user_words().unwrap().text(id), Some("豪的"));
        assert_eq!(snapshot(dir.path()), before);
        assert!(learner.maintain().unwrap());
        assert_eq!(snapshot(dir.path()), before);
        assert!(learner.user_words().unwrap().find(&key, "豪的").is_some());
        assert!(
            matches!(learner.persist(), Err(LearnError::LoadBlocked { files }) if files == [name])
        );
        assert_eq!(snapshot(dir.path()), before);
    }
}
