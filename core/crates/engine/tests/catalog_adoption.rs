#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::Path;

use dict::{LexiconCatalog, LexiconId, LexiconKind, LexiconManifest, LexiconSnapshot};
use engine::testkit::FakeLearner;
use engine::{Base, CandidateKind, Engine, EngineConfig, Error, InputScheme, KeyEvent};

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
    let entry_count = dict::tsv::parse_tsv(text)
        .map(|entries| entries.len())
        .unwrap_or(0);
    let manifest_json = manifest(id, kind, file_name).to_json_string().replace(
        "\"entry_count\": 0",
        &format!("\"entry_count\": {entry_count}"),
    );
    fs::write(dir.join("manifest.json"), manifest_json).unwrap();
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
fn explicit_snapshot_loads_selected_extensions_and_skips_damaged_lx() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let resources = root.join("releases/v1/resources");
    fs::create_dir_all(&resources).unwrap();
    let definitions = [
        ("base", LexiconKind::Base, "base.lx", BASE_TSV),
        ("domain-a", LexiconKind::Domain, "a.lx", "甲词\tjia ci\t9\n"),
        ("domain-b", LexiconKind::Domain, "b.lx", "乙词\tyi ci\t9\n"),
        (
            "user",
            LexiconKind::User,
            "user.lx",
            "用户词\tyong hu ci\t9\n",
        ),
        (
            "unused",
            LexiconKind::User,
            "unused.lx",
            "未选词\twei xuan ci\t9\n",
        ),
        (
            "code",
            LexiconKind::CodeTable,
            "code.lx",
            "码表词\tma biao ci\t9\n",
        ),
        (
            "broken",
            LexiconKind::Domain,
            "broken.lx",
            "坏词\thuai ci\t9\n",
        ),
    ];
    let entries = definitions
        .into_iter()
        .map(|(id, kind, file, text)| {
            let path = resources.join(file);
            dict::Dictionary::parse_tsv(text)
                .unwrap()
                .save(&path, 1)
                .unwrap();
            (
                manifest(id, kind, file),
                dict::PayloadFingerprint::default(),
                path,
            )
        })
        .collect();
    let base_dict = dict::Dictionary::parse_tsv(BASE_TSV).unwrap();
    let mut writer = format::Writer::new(format::Kind::Base, 7, pinyin::TABLE_HASH);
    base_dict.write(&mut writer);
    lm::LmTables::from_rows(vec![Vec::new(); base_dict.len()], Vec::new())
        .unwrap()
        .write(&mut writer);
    writer.write_to(&resources.join("base.lx")).unwrap();
    fs::write(resources.join("broken.lx"), b"broken").unwrap();
    let enabled = ["base", "domain-a", "domain-b", "user", "code", "broken"]
        .into_iter()
        .map(|id| LexiconId::parse(id).unwrap())
        .collect();
    let snapshot = LexiconSnapshot::with_payload_paths(1, entries, enabled).unwrap();
    let base = Base::open_snapshot(root, &snapshot).unwrap();
    assert_eq!(
        base.lm.as_ref().map(|lm| lm.word_count()),
        Some(base_dict.len())
    );
    let words: Vec<_> = base
        .domain
        .as_ref()
        .unwrap()
        .entries()
        .map(|e| e.text.to_owned())
        .collect();
    for word in ["甲词", "乙词", "用户词"] {
        assert!(words.contains(&word.to_owned()));
    }
    for word in ["未选词", "码表词", "坏词"] {
        assert!(!words.contains(&word.to_owned()));
    }
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.reload_snapshot(root, &snapshot).unwrap();
    type_keys(&mut engine, b"jiaci");
    assert!(texts(&engine).iter().any(|word| word == "甲词"));
}

#[test]
fn damaged_explicit_base_preserves_engine_and_sidecars() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let path = root.join("damaged.lx");
    fs::write(&path, b"damaged").unwrap();
    let snapshot = LexiconSnapshot::with_payload_paths(
        1,
        vec![(
            manifest("base", LexiconKind::Base, "base.lx"),
            dict::PayloadFingerprint::default(),
            path,
        )],
        vec![LexiconId::parse("base").unwrap()],
    )
    .unwrap();
    let english = engine::english::EnglishIndex::from_bytes(
        format!(
            "{}\nhao\thao\t1\tmeasured\ttest\ttest\n",
            engine::english::ENGLISH_RESOURCE_HEADER
        )
        .as_bytes(),
    )
    .unwrap();
    let emoji = engine::emoji::EmojiIndex::parse(&format!(
        "{}\n好\t👌\n",
        engine::emoji::EMOJI_RESOURCE_HEADER
    ))
    .unwrap();
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV)
            .unwrap()
            .with_english(english)
            .with_emoji(emoji),
        EngineConfig::new(InputScheme::QuanPin),
    );
    type_keys(&mut engine, b"hao");
    let before = engine.frame();
    let words = texts(&engine);
    assert!(engine.reload_snapshot(root, &snapshot).is_err());
    assert_eq!(engine.frame(), before);
    assert_eq!(texts(&engine), words);
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::English)
    );
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::Emoji)
    );
}

#[test]
fn explicit_extensions_merge_by_logp_and_stable_ties() {
    let temp = tempfile::tempdir().unwrap();
    let root = temp.path();
    let key = vec![engine::syllable_id("hao").unwrap()];
    let make = |text: &str, logp: f32, flags| dict::ScoredEntry {
        syllables: key.clone(),
        text: text.to_owned(),
        logp,
        flags,
    };
    let base_path = root.join("base.lx");
    dict::Dictionary::parse_tsv(BASE_TSV)
        .unwrap()
        .save(&base_path, 1)
        .unwrap();
    let a = root.join("a.lx");
    let b = root.join("b.lx");
    dict::Dictionary::from_scored(vec![make("好", -2.0, 1), make("号", -1.0, 3)])
        .unwrap()
        .save(&a, 1)
        .unwrap();
    dict::Dictionary::from_scored(vec![make("好", -0.5, 2), make("号", -1.0, 4)])
        .unwrap()
        .save(&b, 1)
        .unwrap();
    let entries = [
        ("base", LexiconKind::Base, base_path),
        ("a", LexiconKind::Domain, a),
        ("b", LexiconKind::Domain, b),
    ]
    .into_iter()
    .map(|(id, kind, path)| {
        (
            manifest(id, kind, "data.lx"),
            dict::PayloadFingerprint::default(),
            path,
        )
    })
    .collect();
    let enabled = ["base", "a", "b"]
        .into_iter()
        .map(|id| LexiconId::parse(id).unwrap())
        .collect();
    let snapshot = LexiconSnapshot::with_payload_paths(1, entries, enabled).unwrap();
    let base = Base::open_snapshot(root, &snapshot).unwrap();
    let entries: Vec<_> = base.domain.as_ref().unwrap().entries().collect();
    assert_eq!(entries.len(), 2);
    assert_eq!(
        entries
            .iter()
            .find(|entry| entry.text == "好")
            .unwrap()
            .flags,
        2
    );
    assert_eq!(
        entries
            .iter()
            .find(|entry| entry.text == "号")
            .unwrap()
            .flags,
        3
    );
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
    write_lexicon(
        temp.path(),
        "domain-two",
        LexiconKind::Domain,
        "domain-two.lx",
        "另词\tling ci\t9000\n",
    );
    let base = manifest("base", LexiconKind::Base, "base.tsv");
    let domain = manifest("domain", LexiconKind::Domain, "domain.lx");
    let domain_two = manifest("domain-two", LexiconKind::Domain, "domain-two.lx");
    let first = snapshot(
        vec![base.clone(), domain.clone(), domain_two.clone()],
        &["base", "domain", "domain-two"],
    );
    let second = LexiconSnapshot::new(
        2,
        vec![base, domain, domain_two],
        vec![
            LexiconId::parse("base").unwrap(),
            LexiconId::parse("domain").unwrap(),
            LexiconId::parse("domain-two").unwrap(),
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
    engine.reset();
    type_keys(&mut engine, b"lingci");
    assert!(texts(&engine).iter().any(|text| text == "另词"));
    let before_noop = engine.frame();
    let before_noop_revision = engine.l2_registration_stamp().composition_revision;
    engine.reload_snapshot(temp.path(), &second).unwrap();
    assert_eq!(engine.frame().preedit, before_noop.preedit);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_noop_revision
    );

    let changed = LexiconSnapshot::new(
        3,
        vec![
            manifest("base", LexiconKind::Base, "base.tsv"),
            manifest("domain", LexiconKind::Domain, "domain.lx"),
            manifest("domain-two", LexiconKind::Domain, "domain-two.lx"),
        ],
        vec![LexiconId::parse("base").unwrap()],
    )
    .unwrap();
    engine.reload_snapshot(temp.path(), &changed).unwrap();
    assert!(engine.frame().preedit.is_empty());
    type_keys(&mut engine, b"yuci");
    assert!(!texts(&engine).iter().any(|text| text == "域词"));

    let reenabled = snapshot(
        vec![
            manifest("base", LexiconKind::Base, "base.tsv"),
            manifest("domain", LexiconKind::Domain, "domain.lx"),
            manifest("domain-two", LexiconKind::Domain, "domain-two.lx"),
        ],
        &["base", "domain", "domain-two"],
    );
    engine.reload_snapshot(temp.path(), &reenabled).unwrap();
    type_keys(&mut engine, b"yuci");
    assert!(texts(&engine).iter().any(|text| text == "域词"));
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
    let valid = snapshot(
        vec![manifest("base", LexiconKind::Base, "base.tsv")],
        &["base"],
    );
    engine.reload_snapshot(temp.path(), &valid).unwrap();
    type_keys(&mut engine, b"ni");
    let before = engine.frame();
    let before_revision = engine.l2_registration_stamp().composition_revision;

    let no_base = snapshot(
        vec![manifest("domain", LexiconKind::Domain, "domain.tsv")],
        &["domain"],
    );
    assert!(matches!(
        engine.reload_snapshot(temp.path(), &no_base),
        Err(Error::InvalidSnapshot(_))
    ));
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );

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
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );

    let missing = snapshot(
        vec![manifest("missing", LexiconKind::Base, "missing.tsv")],
        &["missing"],
    );
    assert!(engine.reload_snapshot(temp.path(), &missing).is_err());
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );

    let missing_domain = snapshot(
        vec![
            manifest("base", LexiconKind::Base, "base.tsv"),
            manifest("missing-domain", LexiconKind::Domain, "missing-domain.lx"),
        ],
        &["base", "missing-domain"],
    );
    assert!(
        engine
            .reload_snapshot(temp.path(), &missing_domain)
            .is_err()
    );
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );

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
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );
}

#[test]
fn explicit_snapshot_skips_bad_extension_with_identity_and_cause() {
    let temp = tempfile::tempdir().unwrap();
    let base_path = temp.path().join("base.tsv");
    let good_path = temp.path().join("good.lx");
    let bad_path = temp.path().join("bad.lx");
    fs::write(&base_path, BASE_TSV).unwrap();
    dict::Dictionary::parse_tsv("域词\tyu ci\t9000\n")
        .unwrap()
        .save(&good_path, 1)
        .unwrap();
    fs::write(&bad_path, b"not a dictionary").unwrap();
    let manifests = vec![
        manifest("base", LexiconKind::Base, "base.tsv"),
        manifest("healthy-extension", LexiconKind::Domain, "good.lx"),
        manifest("broken-extension", LexiconKind::Domain, "bad.lx"),
    ];
    let snapshot = LexiconSnapshot::with_payload_paths(
        1,
        vec![
            (manifests[0].clone(), Default::default(), base_path),
            (manifests[1].clone(), Default::default(), good_path),
            (manifests[2].clone(), Default::default(), bad_path),
        ],
        vec![
            LexiconId::parse("base").unwrap(),
            LexiconId::parse("healthy-extension").unwrap(),
            LexiconId::parse("broken-extension").unwrap(),
        ],
    )
    .unwrap();
    let (base, diagnostics) = Base::open_snapshot_with_diagnostics(temp.path(), &snapshot).unwrap();
    assert!(base.domain.is_some());
    assert!(diagnostics.iter().any(|message| {
        message.contains("broken-extension") && message.contains("failed to open extension payload")
    }));
}

#[test]
fn official_bin_payloads_load_and_report_damaged_extension_by_original_id() {
    let temp = tempfile::tempdir().unwrap();
    let mut receipts = Vec::new();
    let mut resources = Vec::new();
    let release = "2026.11.18.1";
    let sha = "0".repeat(64);
    for (id, kind, category, filename) in [
        ("base", "base", "base", "base.bin"),
        ("good", "extension", "extensions", "extension.bin"),
        ("Broken", "extension", "extensions", "broken.bin"),
    ] {
        let relative = format!("{category}/official/{release}/{filename}");
        let path = temp.path().join(&relative);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        dict::Dictionary::parse_tsv(BASE_TSV)
            .unwrap()
            .save(&path, 1)
            .unwrap();
        let meta = fs::metadata(&path).unwrap();
        let len = meta.len();
        let modified = meta
            .modified()
            .unwrap()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap();
        receipts.push(dict::VerificationReceipt {
            resource_id: id.into(),
            release_id: Some(release.into()),
            relative_path: relative,
            byte_length: len,
            sha256: sha.clone(),
            file_identity: dict::FileIdentity {
                modified_seconds: modified.as_secs(),
                modified_nanoseconds: modified.subsec_nanos(),
            },
        });
        resources.push(format!(r#"{{"id":"{id}","kind":"{kind}","filename":"{filename}","byte_length":{len},"sha256":"{sha}"}}"#));
    }
    let manifest = format!(
        r#"{{"schema_version":1,"release_id":"{release}","resources":[{}]}}"#,
        resources.join(",")
    );
    let snapshot = dict::build_snapshot(
        temp.path(),
        manifest.as_bytes(),
        Some(release),
        None,
        &[],
        &[],
        &receipts,
    )
    .unwrap();
    assert_eq!(snapshot.enabled().count(), 3);
    fs::write(temp.path().join(&receipts[2].relative_path), b"bad").unwrap();
    let (base, diagnostics) = Base::open_snapshot_with_diagnostics(temp.path(), &snapshot).unwrap();
    assert!(base.domain.is_some());
    assert_eq!(
        diagnostics,
        ["Broken: failed to open extension payload: file too small: 3 bytes"]
    );
}

#[test]
fn reload_catalog_adopts_catalog_and_same_content_is_a_noop() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    write_lexicon(
        temp.path(),
        "domain",
        LexiconKind::Domain,
        "domain.lx",
        "域词\tyu ci\t9000\n",
    );
    let mut catalog = LexiconCatalog::new(temp.path()).unwrap();
    catalog.enable(&LexiconId::parse("base").unwrap()).unwrap();
    catalog
        .enable(&LexiconId::parse("domain").unwrap())
        .unwrap();

    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.reload_catalog(temp.path()).unwrap();
    type_keys(&mut engine, b"yuci");
    assert!(texts(&engine).iter().any(|text| text == "域词"));

    let before = engine.frame();
    let before_revision = engine.l2_registration_stamp().composition_revision;
    let returned = engine.reload_catalog(temp.path()).unwrap();
    assert_eq!(returned, before);
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );
}

#[test]
fn reload_catalog_failure_preserves_engine_state() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    let mut catalog = LexiconCatalog::new(temp.path()).unwrap();
    catalog.enable(&LexiconId::parse("base").unwrap()).unwrap();

    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    engine.reload_catalog(temp.path()).unwrap();
    type_keys(&mut engine, b"ni");
    let before = engine.frame();
    let before_revision = engine.l2_registration_stamp().composition_revision;

    let missing = tempfile::tempdir().unwrap().keep();
    let error = engine.reload_catalog(&missing).unwrap_err();
    assert!(matches!(error, Error::InvalidSnapshot(_)));
    assert_eq!(engine.frame(), before);
    assert_eq!(
        engine.l2_registration_stamp().composition_revision,
        before_revision
    );
}

#[test]
fn catalog_snapshot_round_trips_into_engine() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    write_lexicon(
        temp.path(),
        "domain",
        LexiconKind::Domain,
        "domain.lx",
        "域词\tyu ci\t9000\n",
    );
    let mut catalog = LexiconCatalog::new(temp.path()).unwrap();
    catalog.enable(&LexiconId::parse("base").unwrap()).unwrap();
    catalog
        .enable(&LexiconId::parse("domain").unwrap())
        .unwrap();
    let snapshot = catalog.snapshot();
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    );

    engine
        .reload_snapshot(catalog.root(), snapshot.as_ref())
        .unwrap();
    type_keys(&mut engine, b"yuci");
    assert!(texts(&engine).iter().any(|text| text == "域词"));
}

#[test]
fn snapshot_reload_preserves_host_english_and_emoji_resources() {
    let temp = tempfile::tempdir().unwrap();
    write_lexicon(temp.path(), "base", LexiconKind::Base, "base.tsv", BASE_TSV);
    let snapshot = snapshot(
        vec![manifest("base", LexiconKind::Base, "base.tsv")],
        &["base"],
    );
    let english = engine::english::EnglishIndex::from_bytes(
        format!(
            "{}\nhao\thao\t1\tmeasured\ttest\ttest\n",
            engine::english::ENGLISH_RESOURCE_HEADER
        )
        .as_bytes(),
    )
    .unwrap();
    let emoji = engine::emoji::EmojiIndex::parse(&format!(
        "{}\n好\t👌\n",
        engine::emoji::EMOJI_RESOURCE_HEADER
    ))
    .unwrap();
    let mut engine = Engine::new(
        Base::from_tsv(BASE_TSV)
            .unwrap()
            .with_english(english)
            .with_emoji(emoji),
        EngineConfig::new(InputScheme::QuanPin),
    );
    type_keys(&mut engine, b"hao");
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|candidate| candidate.kind == CandidateKind::English)
    );
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|candidate| candidate.kind == CandidateKind::Emoji)
    );

    engine.reload_snapshot(temp.path(), &snapshot).unwrap();
    type_keys(&mut engine, b"hao");
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|candidate| candidate.kind == CandidateKind::English)
    );
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|candidate| candidate.kind == CandidateKind::Emoji)
    );
}

#[test]
fn base_snapshot_reports_missing_payload() {
    let temp = tempfile::tempdir().unwrap();
    let manifest = manifest("base", LexiconKind::Base, "base.tsv");
    let snapshot = snapshot(vec![manifest], &["base"]);
    let error = match Base::open_snapshot(temp.path(), &snapshot) {
        Ok(_) => panic!("missing base payload must fail"),
        Err(error) => error,
    };
    assert!(matches!(error, Error::Io(_) | Error::Dict(_)));
}
