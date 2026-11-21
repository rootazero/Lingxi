use super::*;
use crate::dictionary_updates::DictionaryUpdater;
use crate::distribution::{Installation, ReleaseManifest, sha256_file};
use std::fs;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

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

#[test]
fn dictionary_adoption_preserves_owned_output_and_imported_selection_but_revokes_ai_identity() {
    let root =
        std::env::temp_dir().join(format!("lingxi-dictionary-adoption-{}", std::process::id()));
    fs::create_dir_all(&root).unwrap();
    let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let resources = ResourcePaths::resolve_development(&repository).unwrap();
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

    let stage = root.join("dict/staging/test");
    fs::create_dir_all(&stage).unwrap();
    let mut manifest: ReleaseManifest = serde_json::from_slice(
        &fs::read(repository.join("distribution/fixtures/synthetic-v1/release/manifest.json"))
            .unwrap(),
    )
    .unwrap();
    manifest
        .resources
        .retain(|r| matches!(r.kind.as_str(), "base" | "extension" | "license"));
    manifest
        .default_resource_ids
        .retain(|id| manifest.resources.iter().any(|r| &r.id == id));
    let retained_ids: Vec<_> = manifest.resources.iter().map(|r| r.id.clone()).collect();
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
        fs::copy(&source, &target).unwrap();
        resource.byte_length = fs::metadata(&target).unwrap().len();
        resource.sha256 = sha256_file(&target).unwrap();
    }
    let installation = Installation::new(root.join("dict"));
    let release = installation.prepare(&stage, &manifest).unwrap();
    installation.activate(&release).unwrap();
    let updater = DictionaryUpdater::start(
        installation.root.clone(),
        None,
        crate::ffi_host::validate_dictionary_release,
    )
    .unwrap();
    let mut session = DictionaryUpdateSession {
        updater: Some(updater),
        active_id: None,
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
