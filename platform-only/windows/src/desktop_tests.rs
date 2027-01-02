use super::*;
use crate::dictionary_updates::DictionaryUpdater;
use crate::distribution::{sha256_file, Installation, InstalledRelease, ReleaseManifest};
use std::fs;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

#[test]
fn preferences_location_dispatch_validates_paths_and_propagates_opener_result() {
    let root = std::env::temp_dir().join(format!("lingxi-open-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let directory = root.join("中文 空格");
    let file = directory.join("config.json");
    let host = create_host(
        DesktopConfig::default(),
        root.join("missing.lx").display().to_string(),
        String::new(),
        root.join("learning").display().to_string(),
        file.display().to_string(),
    );
    for target in ["file", "../other"] {
        let error = dispatch_preferences_location(&host, target, |_, _| panic!("unexpected open"))
            .unwrap_err();
        if target == "file" {
            assert_eq!(error, "配置文件不存在");
        }
    }
    let mut calls = Vec::new();
    dispatch_preferences_location(&host, "directory", |path, select_file| {
        assert!(path.is_dir());
        calls.push((path.to_owned(), select_file));
        Ok(())
    })
    .unwrap();
    ConfigStore::at(file.clone()).save(&DesktopConfig::default()).unwrap();
    let result = dispatch_preferences_location(&host, "file", |path, select_file| {
        assert!(path.is_file());
        calls.push((path.to_owned(), select_file));
        Err("打开失败".into())
    });
    assert_eq!(result, Err("打开失败".into()));
    assert_eq!(calls, [(directory, false), (file, true)]);
    drop(host);
    fs::remove_dir_all(root).unwrap();
}

struct Cancellation(Arc<AtomicUsize>);
impl crate::ai::AiRequestCancellation for Cancellation {
    fn cancel(&self) -> Result<(), String> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }
    fn wait_for_completion(&self) -> Result<(), String> {
        Ok(())
    }
}

fn install_test_release(
    root: &Path,
    repository: &Path,
    resources: &ResourcePaths,
) -> InstalledRelease {
    let stage = root.join("dict/staging/test");
    fs::create_dir_all(&stage).unwrap();
    let mut manifest: ReleaseManifest = serde_json::from_slice(
        &fs::read(repository.join("distribution/fixtures/synthetic-v1/release/manifest.json"))
            .unwrap(),
    )
    .unwrap();
    manifest
        .resources
        .retain(|resource| matches!(resource.kind.as_str(), "base" | "extension" | "license"));
    manifest
        .default_resource_ids
        .retain(|id| manifest.resources.iter().any(|resource| &resource.id == id));
    let retained_ids: Vec<_> = manifest
        .resources
        .iter()
        .map(|resource| resource.id.clone())
        .collect();
    for resource in &mut manifest.resources {
        resource.dependencies.retain(|id| retained_ids.contains(id));
        let source = match resource.kind.as_str() {
            "base" => resources.base.clone(),
            "extension" => resources.domain.clone(),
            _ => repository
                .join("distribution/fixtures/synthetic-v1/release")
                .join(&resource.filename),
        };
        let target = stage.join(&resource.filename);
        fs::copy(source, &target).unwrap();
        resource.byte_length = fs::metadata(&target).unwrap().len();
        resource.sha256 = sha256_file(&target).unwrap();
    }
    let installation = Installation::new(root.join("dict"));
    let all = manifest.resources.iter().map(|r| r.id.clone()).collect();
    let release = installation.prepare(&stage, &manifest, &all).unwrap();
    installation.activate(&release).unwrap();
    release
}

#[test]
fn dictionary_adoption_preserves_owned_output_and_imported_selection_but_revokes_ai_identity() {
    let root =
        std::env::temp_dir().join(format!("lingxi-dictionary-adoption-{}", std::process::id()));
    fs::create_dir_all(&root).unwrap();
    let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = crate::test_resources::resources();
    let store = ConfigStore::at(root.join("config.json"));
    store.save(&DesktopConfig::default()).unwrap();
    let mut host = NativeHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources: resources.clone(),
            learning_dir: root.join("learning"),
            config: store,
        },
    );
    let imported = host
        .import_dictionary(crate::DictionaryRole::Base, &resources.base)
        .entry
        .unwrap();
    host.select_base_dictionary(&imported.id);
    for text in ["n", "i", "h", "a", "o", " ", "."] {
        host.process_key(DesktopKey {
            key: text.into(),
            text: text.into(),
            ..Default::default()
        });
        host.consume_commit();
    }
    let before = host.output_snapshot();
    assert!(!before.text.is_empty());
    let identity = host.ai_admission_identity();
    let proof = host.output_proof().unwrap();
    let signals = Arc::new(AtomicUsize::new(0));
    host.register_ai_cancellation(Box::new(Cancellation(signals.clone())))
        .unwrap();

    let release = install_test_release(&root, &repository, &resources);
    let updater = DictionaryUpdater::start(
        root.join("dict"),
        None,
        lingxi_dictionaries::validation::validate_dictionary_release,
    )
    .unwrap();
    let mut session = DictionaryUpdateSession {
        updater: Some(updater),
        active_id: None,
        revision: 0,
        failed_prepared: None,
        failed_active: None,
        error: None,
    };
    session.status(&mut host);
    let after = host.output_snapshot();
    assert_eq!(after.text, before.text);
    assert_eq!(after.revision, before.revision);
    assert_eq!(after.digest, before.digest);
    assert_eq!(after.can_undo, before.can_undo);
    assert!(after.spans.iter().all(|span| !span.trusted));
    assert_eq!(host.dictionary_library().effective_base_id, imported.id);
    assert!(host.ai_admission_identity().host_epoch > identity.host_epoch);
    assert!(host.ai_admission_identity().output_epoch > identity.output_epoch);
    assert_eq!(signals.load(Ordering::SeqCst), 1);
    assert!(host.read_output_proof(&proof).is_none());
    assert!(ResourcePaths::from_installed(&release).is_ok());
    let adopted = host.ai_admission_identity();
    session.status(&mut host);
    assert_eq!(
        host.ai_admission_identity(),
        adopted,
        "polling must not repeat adoption"
    );
    drop(session);
    drop(host);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn first_dictionary_install_restores_dictionary_mutation_and_learning_persistence() {
    let root = std::env::temp_dir().join(format!(
        "lingxi-first-dictionary-install-{}",
        std::process::id()
    ));
    fs::create_dir_all(&root).unwrap();
    let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = crate::test_resources::resources();
    let store = ConfigStore::at(root.join("config.json"));
    // One explicit pick must establish the preference this test persists.
    let config = DesktopConfig {
        selection_threshold: 1,
        ..DesktopConfig::default()
    };
    store.save(&config).unwrap();
    let mut host = NativeHost::failed(
        config.clone(),
        Some(store.clone()),
        "resourceError",
        "dictionary is not installed".to_owned(),
    );

    let release = install_test_release(&root, &repository, &resources);
    let updater = DictionaryUpdater::start(
        root.join("dict"),
        None,
        lingxi_dictionaries::validation::validate_dictionary_release,
    )
    .unwrap();
    let mut session = DictionaryUpdateSession {
        updater: Some(updater),
        active_id: None,
        revision: 0,
        failed_prepared: None,
        failed_active: None,
        error: None,
    };
    session.status(&mut host);
    assert!(host.info().is_ok());

    let imported = host.import_dictionary(crate::DictionaryRole::Base, &resources.base);
    let imported_id = imported.entry.as_ref().map(|entry| entry.id.clone());
    let selection = imported_id
        .as_deref()
        .map(|id| host.select_base_dictionary(id));
    for text in ["n", "i", "h", "a", "o"] {
        host.process_key(DesktopKey {
            key: text.into(),
            text: text.into(),
            ..Default::default()
        });
    }
    let before = host.snapshot();
    assert!(before.candidates.len() > 1);
    let learned = before.candidates[1].text.clone();
    host.move_selection(1);
    host.process_key(DesktopKey {
        key: " ".into(),
        text: " ".into(),
        ..Default::default()
    });
    host.consume_commit();
    host.persist().unwrap();

    let installed_resources = ResourcePaths::from_installed(&release).unwrap();
    let mut restarted = NativeHost::create(
        config.clone(),
        HostPaths {
            resources: installed_resources,
            learning_dir: store.learning_dir(),
            config: store,
        },
    );
    for text in ["n", "i", "h", "a", "o"] {
        restarted.process_key(DesktopKey {
            key: text.into(),
            text: text.into(),
            ..Default::default()
        });
    }
    let persisted_learning = restarted
        .snapshot()
        .candidates
        .first()
        .is_some_and(|candidate| candidate.text == learned);
    let dictionary_mutations = imported.error.is_none()
        && selection
            .as_ref()
            .is_some_and(|result| result.error.is_none());
    assert!(
        dictionary_mutations && persisted_learning,
        "dictionary mutations: import={:?}, selection={:?}; persisted learning: {persisted_learning}",
        imported.error,
        selection.as_ref().map(|result| &result.error)
    );

    drop(session);
    drop(restarted);
    drop(host);
    fs::remove_dir_all(root).unwrap();
}

/// Activates `manifest` with copies of the files `current` has installed.
fn install_copy(
    installation: &Installation,
    stage: &Path,
    current: &InstalledRelease,
    manifest: ReleaseManifest,
) -> InstalledRelease {
    fs::create_dir_all(stage).unwrap();
    let mut ids = std::collections::BTreeSet::new();
    for resource in &manifest.resources {
        let source = current.resource(&resource.id).unwrap();
        if source.exists() {
            fs::copy(source, stage.join(&resource.filename)).unwrap();
            ids.insert(resource.id.clone());
        }
    }
    let release = installation.prepare(stage, &manifest, &ids).unwrap();
    installation.activate(&release).unwrap();
    release
}

/// Puts a damaged file in place of `path` and returns where the original was moved. Windows
/// refuses to rewrite a file that a host has mapped (error 1224), but lets it be renamed.
fn damage(path: &Path) -> PathBuf {
    let original = move_aside(path);
    fs::write(path, "damaged").unwrap();
    original
}

fn repair(path: &Path, original: PathBuf) {
    move_aside(path);
    fs::rename(original, path).unwrap();
}

fn move_aside(path: &Path) -> PathBuf {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let aside = path.with_extension(format!("aside-{}", NEXT.fetch_add(1, Ordering::SeqCst)));
    fs::rename(path, &aside).unwrap();
    aside
}

#[test]
fn optional_table_changes_reload_the_host_only_when_input_is_idle() {
    use crate::dictionary_library::DictionaryLibrary;
    use crate::dictionary_updates::OptionalPhase;
    let root = std::env::temp_dir().join(format!("lingxi-optional-reload-{}", std::process::id()));
    let stage = root.join("dict/staging/test");
    fs::create_dir_all(&stage).unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../distribution/fixtures/synthetic-v3/release");
    let mut manifest: ReleaseManifest =
        serde_json::from_slice(&fs::read(source.join("manifest.json")).unwrap()).unwrap();
    let development = crate::test_resources::resources();
    let wanted = ["moqi".to_owned(), "wanxiang".to_owned()].into();
    let selected = manifest.expected_ids(&wanted);
    for resource in manifest
        .resources
        .iter_mut()
        .filter(|r| selected.contains(&r.id))
    {
        // The synthetic dictionaries are placeholders, which native validation rejects.
        let from = match resource.kind.as_str() {
            "base" | "extension" | "english" | "emoji" | "emoji_search" | "levels" => {
                development.base.with_file_name(&resource.filename)
            }
            _ => source.join(&resource.filename),
        };
        let target = stage.join(&resource.filename);
        fs::copy(from, &target).unwrap();
        resource.byte_length = fs::metadata(&target).unwrap().len();
        resource.sha256 = sha256_file(&target).unwrap();
    }
    let installation = Installation::new(root.join("dict"));
    let release = installation.prepare(&stage, &manifest, &selected).unwrap();
    installation.activate(&release).unwrap();
    installation.record_wanted(&wanted).unwrap();
    let store = ConfigStore::at(root.join("config.json"));
    store.save(&DesktopConfig::default()).unwrap();
    let resources =
        ResourcePaths::from_installed(&installation.active().unwrap().unwrap()).unwrap();
    let mut host = NativeHost::create(
        DesktopConfig::default(),
        HostPaths {
            resources: resources.clone(),
            learning_dir: root.join("learning"),
            config: store.clone(),
        },
    );
    if let Err(error) = host.info() {
        panic!("host: {}", error.message);
    }
    let updater = DictionaryUpdater::start(
        root.join("dict"),
        None,
        lingxi_dictionaries::validation::validate_dictionary_release,
    )
    .unwrap();
    let mut session = DictionaryUpdateSession {
        updater: Some(updater.clone()),
        active_id: updater.snapshot().active_release_id,
        revision: updater.resources_revision(),
        failed_prepared: None,
        failed_active: None,
        error: None,
    };
    let wait_for = |id: &str, phase: OptionalPhase| {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
        while !updater
            .snapshot()
            .optional_resources
            .iter()
            .any(|r| r.id == id && r.phase == phase)
        {
            assert!(
                std::time::Instant::now() < deadline,
                "{:?}",
                updater.snapshot()
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
    };
    let remove = |id: &str| {
        // A removal is only accepted once the start-up check has ended.
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
        while updater.snapshot().phase == "checking" {
            assert!(
                std::time::Instant::now() < deadline,
                "{:?}",
                updater.snapshot()
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        updater.remove_optional(id, &Default::default());
        wait_for(id, OptionalPhase::NotDownloaded);
    };
    let tables = |host: &NativeHost| -> Vec<String> {
        host.dictionary_library()
            .entries
            .into_iter()
            .filter(|entry| entry.id.starts_with("released-auxiliary-"))
            .map(|entry| entry.id)
            .collect()
    };
    let press = |host: &mut NativeHost, text: &str| {
        host.process_key(DesktopKey {
            key: text.into(),
            text: text.into(),
            ..Default::default()
        });
    };

    press(&mut host, "n");
    let composing = host.ai_admission_identity();
    remove("moqi");
    session.status(&mut host);
    assert_eq!(
        host.ai_admission_identity().host_epoch,
        composing.host_epoch
    );
    assert_eq!(tables(&host).len(), 2);

    press(&mut host, " ");
    host.consume_commit();
    session.status(&mut host);
    assert_eq!(tables(&host), ["released-auxiliary-wanxiang"]);
    let adopted = host.ai_admission_identity();
    session.status(&mut host);
    assert_eq!(
        host.ai_admission_identity(),
        adopted,
        "polling must not repeat adoption"
    );

    // A selected table that disappears only turns auxiliary codes off.
    DictionaryLibrary::open(&store, resources)
        .unwrap()
        .save_auxiliary_selection(Some("released-auxiliary-wanxiang"))
        .unwrap();
    remove("wanxiang");
    let message = |json: String| -> String {
        serde_json::from_str::<serde_json::Value>(&json).unwrap()["message"]
            .as_str()
            .unwrap_or_default()
            .to_owned()
    };
    let epoch = |host: &NativeHost| host.ai_admission_identity().host_epoch;
    let reloaded = message(session.status(&mut host));
    assert!(!reloaded.contains("词库重新载入失败"), "{reloaded}");
    assert!(epoch(&host) > adopted.host_epoch);
    assert_eq!(
        host.dictionary_library().auxiliary_error.as_deref(),
        Some("辅助码表尚未下载")
    );

    // A required file that goes bad makes the reload fail; it is tried once and reported.
    // Each time the file is repaired before the next poll, so a rebuild would succeed and show.
    let installed = installation.active().unwrap().unwrap();
    let base = installed.kind("base").unwrap();
    // There is no download server here: with the file back, the download only records it.
    fs::copy(source.join("moqi.tsv"), installed.resource("moqi").unwrap()).unwrap();
    updater.download_optional("moqi");
    wait_for("moqi", OptionalPhase::Installed);
    let before = epoch(&host);
    let original = damage(&base);
    let failed = message(session.status(&mut host));
    assert!(failed.contains("词库重新载入失败"), "{failed}");
    assert!(!failed.contains(root.to_str().unwrap()), "{failed}");
    repair(&base, original);
    assert_eq!(message(session.status(&mut host)), failed);
    assert_eq!(
        epoch(&host),
        before,
        "polling must not rebuild after a failure"
    );
    // A user action tries once more.
    let acted = message(session.command(&mut host, "cancel", false, false));
    assert!(!acted.contains("词库重新载入失败"), "{acted}");
    assert!(epoch(&host) > before);
    assert_eq!(tables(&host), ["released-auxiliary-moqi"]);

    // Another session activated a release that cannot be loaded here.
    let mut next_manifest = installed.manifest.clone();
    next_manifest.release_id = "2026.12.23.1".into();
    let stage = root.join("dict/staging/next");
    let second = install_copy(&installation, &stage, &installed, next_manifest);
    let next_base = second.kind("base").unwrap();
    let before = epoch(&host);
    let original = damage(&next_base);
    let failed = message(session.status(&mut host));
    assert!(failed.contains("词库重新载入失败"), "{failed}");
    repair(&next_base, original);
    assert_eq!(message(session.status(&mut host)), failed);
    assert_eq!(epoch(&host), before, "the same release must not be rebuilt");
    session.command(&mut host, "cancel", false, false);
    assert!(epoch(&host) > before);

    // A prepared release that cannot be loaded is also tried only once.
    updater.rollback();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while updater.prepared().is_none() {
        assert!(
            std::time::Instant::now() < deadline,
            "{:?}",
            updater.snapshot()
        );
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let before = epoch(&host);
    let original = damage(&base);
    let failed = message(session.status(&mut host));
    assert!(failed.contains("词库重新载入失败"), "{failed}");
    repair(&base, original);
    assert_eq!(message(session.status(&mut host)), failed);
    assert_eq!(
        epoch(&host),
        before,
        "the prepared release must not be rebuilt"
    );
    assert_eq!(
        updater.active().unwrap().unwrap().manifest.release_id,
        second.manifest.release_id
    );
    let acted = message(session.command(&mut host, "cancel", false, false));
    assert!(!acted.contains("词库重新载入失败"), "{acted}");
    assert!(epoch(&host) > before);
    assert_eq!(
        updater.active().unwrap().unwrap().manifest.release_id,
        installed.manifest.release_id
    );

    // Resources changed while a prepared release cannot be loaded: the current release is
    // loaded instead, and the prepared one stays held back and reported.
    let mut third_manifest = installed.manifest.clone();
    third_manifest.release_id = "2026.12.23.2".into();
    let stage = root.join("dict/staging/third");
    let third = install_copy(&installation, &stage, &installed, third_manifest);
    session.status(&mut host);
    updater.rollback();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while updater.prepared().is_none() {
        assert!(
            std::time::Instant::now() < deadline,
            "{:?}",
            updater.snapshot()
        );
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    session.revision = updater.resources_revision().wrapping_sub(1);
    let original = damage(&base);
    let failed = message(session.status(&mut host));
    assert!(failed.contains("词库重新载入失败"), "{failed}");
    repair(&base, original);
    let before = epoch(&host);
    assert_eq!(message(session.status(&mut host)), failed);
    let current = epoch(&host);
    assert!(current > before, "the current release is loaded");
    for _ in 0..2 {
        assert_eq!(message(session.status(&mut host)), failed);
    }
    assert_eq!(
        epoch(&host),
        current,
        "the prepared release must not be rebuilt"
    );
    assert_eq!(
        updater.active().unwrap().unwrap().manifest.release_id,
        third.manifest.release_id
    );
    // Another change to the resources tries the prepared release again.
    updater.remove_optional("moqi", &Default::default());
    wait_for("moqi", OptionalPhase::NotDownloaded);
    let retried = message(session.status(&mut host));
    assert!(!retried.contains("词库重新载入失败"), "{retried}");
    assert_eq!(
        updater.active().unwrap().unwrap().manifest.release_id,
        installed.manifest.release_id
    );

    // Downloading the selected table again brings it back and republishes it offline.
    let mut host = host.publish_offline_on_start();
    let published = || {
        lingxi_windows_offline_settings::load(&root)
            .unwrap()
            .resources
            .auxiliary
            .map(|table| table.identity.id)
    };
    assert_eq!(published(), None);
    fs::copy(
        source.join("wanxiang.tsv"),
        installed.resource("wanxiang").unwrap(),
    )
    .unwrap();
    updater.download_optional("wanxiang");
    wait_for("wanxiang", OptionalPhase::Installed);
    session.status(&mut host);
    let library = host.dictionary_library();
    assert_eq!(
        library.effective_auxiliary_id.as_deref(),
        Some("released-auxiliary-wanxiang")
    );
    assert_eq!(library.auxiliary_error, None);
    assert_eq!(published().as_deref(), Some("released-auxiliary-wanxiang"));

    // Repairing the selected imported table republishes it too.
    let mine = root.join("mine.tsv");
    fs::write(&mine, "你\tab\n").unwrap();
    let entry = host
        .import_auxiliary_dictionary(&mine, Default::default())
        .entry
        .unwrap();
    assert!(host.select_auxiliary_dictionary(Some(&entry.id)).saved);
    fs::remove_file(&entry.path).unwrap();
    host.refresh_offline_publication();
    assert_eq!(published(), None);
    let repaired = host.import_auxiliary_dictionary(&mine, Default::default());
    assert!(repaired.saved, "{:?}", repaired.error);
    assert_eq!(published(), Some(entry.id));

    // The page names resources by release id: a table in use stays, another one goes, and a
    // download selects nothing.
    let mut config = store.load().unwrap();
    config.auxiliary.show_annotations = true;
    store.save(&config).unwrap();
    host.reload_config();
    assert!(
        host.select_auxiliary_dictionary(Some("released-auxiliary-wanxiang"))
            .saved
    );
    let refused = session.resource_command(&mut host, "remove", "wanxiang");
    assert!(refused.contains("正在使用"), "{refused}");
    assert!(installed.resource("wanxiang").unwrap().exists());
    fs::copy(source.join("moqi.tsv"), installed.resource("moqi").unwrap()).unwrap();
    session.resource_command(&mut host, "download", "moqi");
    wait_for("moqi", OptionalPhase::Installed);
    session.status(&mut host);
    assert_eq!(
        host.dictionary_library().selected_auxiliary_id.as_deref(),
        Some("released-auxiliary-wanxiang")
    );
    session.resource_command(&mut host, "remove", "moqi");
    wait_for("moqi", OptionalPhase::NotDownloaded);
    assert!(!installed.resource("moqi").unwrap().exists());
    assert!(!session.license_text("wanxiang").is_empty());
    drop(session);
    drop(updater);
    drop(host);
    fs::remove_dir_all(root).unwrap();
}
