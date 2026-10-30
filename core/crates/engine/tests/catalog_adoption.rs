#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};

use dict::{LexiconId, LexiconKind, LexiconManifest, LexiconSnapshot};
use engine::testkit::FakeLearner;
use engine::{Base, Engine, EngineConfig, Error, InputScheme, KeyEvent};

const BASE_TSV: &str = include_str!("../../../assets/sample/sample.tsv");

fn manifest(id: &str, kind: LexiconKind, file_name: &str) -> LexiconManifest {
    let kind = kind.as_str();
    LexiconManifest::parse(&format!(
        r#"{{
  "schema_version": 1,
  "id": "{id}",
  "kind": "{kind}",
  "origin": "user_installed",
  "name": "{id}",
  "license": "MIT",
  "attribution": "test",
  "source": "test",
  "source_revision": "1",
  "data_version": "1",
  "sha256": "",
  "entry_count": 0,
  "file_name": "{file_name}"
}}"#
    ))
    .unwrap()
}

fn write_lexicon(root: &Path, id: &str, kind: LexiconKind, file_name: &str, text: &str) {
    let dir = root.join(id);
    fs::create_dir_all(&dir).unwrap();
    fs::write(
        dir.join("manifest.json"),
        manifest(id, kind, file_name).to_json_string(),
    )
    .unwrap();
    let path = dir.join(file_name);
    if file_name.ends_with(".lx") {
        dict::Dictionary::parse_tsv(text)
            .unwrap()
            .save(&path, 1)
            .unwrap();
    } else {
        fs::write(path, text).unwrap();
    }
}

fn snapshot(manifests: Vec<LexiconManifest>, enabled: &[&str]) -> LexiconSnapshot {
    LexiconSnapshot::new(
        1,
        manifests,
        enabled
            .iter()
            .map(|id| LexiconId::parse(id).unwrap())
            .collect(),
    )
    .unwrap()
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn texts(engine: &Engine) -> Vec<String> {
    engine
        .frame()
        .candidates
        .iter()
        .map(|candidate| engine.resolve(&candidate.text).to_string())
        .collect()
}

#[test]
fn adopts_base_domains_and_same_content_is_a_noop() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    write_lexicon(
        temp.path(),
        "domain",
        LexiconKind::Domain,
        "domain.lx",
        "域词\tyu ci\t9000\n",
    );
    let base = manifest("base", LexiconKind::Base, "base.tsv");
    let domain = manifest("domain", LexiconKind::Domain, "domain.lx");
    let first = snapshot(vec![base.clone(), domain.clone()], &["base", "domain"]);
    let second = LexiconSnapshot::new(
        2,
        vec![base, domain],
        vec![
            LexiconId::parse("base").unwrap(),
            LexiconId::parse("domain").unwrap(),
        ],
    )
    .unwrap();
    let mut learner = FakeLearner {
        hint: true,
        ..FakeLearner::default()
    };
    learner.user = Some(dict::Dictionary::parse_tsv(BASE_TSV).unwrap());
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner));
    engine.set_max_candidates(3);
    type_keys(&mut engine, b"ni");

    engine.reload_snapshot(temp.path(), &first).unwrap();
    assert!(engine.frame().preedit.is_empty());
    assert_eq!(engine.config().max_candidates, 3);
    assert!(engine.persist_hint());

    type_keys(&mut engine, b"yuci");
    assert!(texts(&engine).iter().any(|text| text == "域词"));
    let before_noop = engine.frame();
    engine.reload_snapshot(temp.path(), &second).unwrap();
    assert_eq!(engine.frame().preedit, before_noop.preedit);

    let changed = LexiconSnapshot::new(
        3,
        vec![
            manifest("base", LexiconKind::Base, "base.tsv"),
            manifest("domain", LexiconKind::Domain, "domain.lx"),
        ],
        vec![LexiconId::parse("base").unwrap()],
    )
    .unwrap();
    engine.reload_snapshot(temp.path(), &changed).unwrap();
    assert!(engine.frame().preedit.is_empty());
}

#[test]
fn rejects_invalid_snapshot_without_mutating_engine() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    type_keys(&mut engine, b"ni");
    let before = engine.frame();

    let no_base = snapshot(
        vec![manifest("domain", LexiconKind::Domain, "domain.tsv")],
        &["domain"],
    );
    assert!(matches!(
        engine.reload_snapshot(temp.path(), &no_base),
        Err(Error::InvalidSnapshot(_))
    ));
    assert_eq!(engine.frame().preedit, before.preedit);

    write_lexicon(
        temp.path(),
        "base-two",
        LexiconKind::Base,
        "base-two.tsv",
        BASE_TSV,
    );
    let multiple = snapshot(
        vec![
            manifest("base", LexiconKind::Base, "base.tsv"),
            manifest("base-two", LexiconKind::Base, "base-two.tsv"),
        ],
        &["base", "base-two"],
    );
    assert!(matches!(
        engine.reload_snapshot(temp.path(), &multiple),
        Err(Error::InvalidSnapshot(_))
    ));
    assert_eq!(engine.frame().preedit, before.preedit);

    let missing = snapshot(
        vec![manifest("missing", LexiconKind::Base, "missing.tsv")],
        &["missing"],
    );
    assert!(engine.reload_snapshot(temp.path(), &missing).is_err());
    assert_eq!(engine.frame().preedit, before.preedit);

    write_lexicon(
        temp.path(),
        "broken",
        LexiconKind::Base,
        "broken.tsv",
        "not a dictionary",
    );
    let malformed = snapshot(
        vec![manifest("broken", LexiconKind::Base, "broken.tsv")],
        &["broken"],
    );
    assert!(engine.reload_snapshot(temp.path(), &malformed).is_err());
    assert_eq!(engine.frame().preedit, before.preedit);
}

#[test]
fn base_snapshot_requires_the_manifest_path_under_root() {
    let temp = tempfile::tempdir().unwrap();
    let manifest = manifest("base", LexiconKind::Base, "base.tsv");
    let snapshot = snapshot(vec![manifest], &["base"]);
    let error = match Base::open_snapshot(temp.path(), &snapshot) {
        Ok(_) => panic!("missing base payload must fail"),
        Err(error) => error,
    };
    assert!(matches!(error, Error::Io(_) | Error::Dict(_)));
}

#[allow(dead_code)]
fn _keep_path_import_used(_: PathBuf) {}
