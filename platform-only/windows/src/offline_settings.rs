use crate::{dictionary_library::DictionaryLibrary, ConfigStore, DesktopConfig, ResourcePaths};
use lingxi_windows_offline_settings::{
    AuxiliaryOptions, CandidateOrientation, ChinesePunctuation, EnglishPunctuation, InputScheme,
    ModeSwitchKey, OfflineOptions, OfflineResources, OfflineSettingsSnapshot, PagingKeys,
    Publisher, ResourceIdentity, VERSION,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OfflinePublication {
    Unavailable,
    Published(u64),
    Failed,
}

fn options(config: &DesktopConfig, l2_replacement_slots: u8) -> OfflineOptions {
    OfflineOptions {
        scheme: match config.input_scheme.as_str() {
            "xiaohe" => InputScheme::Xiaohe,
            "ziranma" => InputScheme::Ziranma,
            "microsoft" => InputScheme::Microsoft,
            "sogou" => InputScheme::Sogou,
            "abc" => InputScheme::Abc,
            "jiajia" => InputScheme::Jiajia,
            "ziguang" => InputScheme::Ziguang,
            _ => InputScheme::Quanpin,
        },
        mode_switch_key: match config.input_mode_switch_key.as_str() {
            "control" => ModeSwitchKey::Control,
            "capsLock" => ModeSwitchKey::CapsLock,
            "disabled" => ModeSwitchKey::Disabled,
            _ => ModeSwitchKey::Shift,
        },
        chinese_punctuation: if config.chinese_punctuation_mode == "halfwidth" {
            ChinesePunctuation::Halfwidth
        } else {
            ChinesePunctuation::Fullwidth
        },
        english_punctuation: if config.english_punctuation_mode == "fullwidth" {
            EnglishPunctuation::Fullwidth
        } else {
            EnglishPunctuation::Halfwidth
        },
        smart_punctuation: config.smart_punctuation_enabled,
        jianpin: config.jianpin_enabled,
        fuzzy_mask: crate::ffi_host::fuzzy_mask(config),
        paging_keys: match config.paging_keys {
            crate::types::PagingKeys::Both => PagingKeys::Both,
            crate::types::PagingKeys::MinusEquals => PagingKeys::MinusEquals,
            crate::types::PagingKeys::Brackets => PagingKeys::Brackets,
            crate::types::PagingKeys::ArrowsOnly => PagingKeys::ArrowsOnly,
        },
        page_size: config.page_size,
        l2_replacement_slots,
        show_pinyin: config.show_pinyin_in_candidates,
        candidate_orientation: if config.candidate_orientation == "vertical" {
            CandidateOrientation::Vertical
        } else {
            CandidateOrientation::Horizontal
        },
        horizontal_width: config.candidate_horizontal_width,
        english: config.english_candidates_enabled,
        emoji: config.emoji_candidates_enabled,
        auxiliary: AuxiliaryOptions {
            enabled: config.auxiliary.enabled,
            trigger: char::from(config.auxiliary.trigger_byte()),
            show_annotations: config.auxiliary.show_annotations,
            keep_empty: config.auxiliary.keep_empty,
        },
    }
}

/// Read only durable values under the publication lock. A stale window can
/// request a retry, but cannot publish values retained in its own UI or engine.
pub(crate) fn reconcile(
    publisher: &Publisher<'_>,
    store: &ConfigStore,
    paths: &ResourcePaths,
) -> Result<u64, String> {
    let config = store.load().map_err(|error| error.to_string())?;
    // A second desktop instance may have activated another official release.
    // Resolve the durable pointer, not a resource set cached in this window.
    let installation = crate::distribution::Installation::new(store.directory().join("dict"));
    let resources = match installation.active()? {
        Some(release) => ResourcePaths::from_installed(&release)?,
        None => paths.clone(),
    };
    let library = DictionaryLibrary::open(store, resources).map_err(|error| error.to_string())?;
    let resources = library.offline_resources()?;
    // A malformed AI section cannot prevent an offline L1 publication.
    let slots = store.load_ai().map_or(2, |ai| ai.replacement_slots);
    let options = options(&config, slots);
    let previous = publisher.current().map_err(|error| error.to_string())?;
    if let Some(current) = previous.as_ref().filter(|current| current.options == options && current.resources == resources) {
        return Ok(current.generation);
    }
    let generation = previous
        .as_ref()
        .map_or(Some(1), |current| current.generation.checked_add(1))
        .ok_or_else(|| "系统输入法配置代次耗尽".to_owned())?;
    let revoked_before = previous.as_ref().map_or(0, |current| {
        if revokes(current, &options, &resources) {
            generation
        } else {
            current.revoked_before
        }
    });
    publisher
        .publish(&OfflineSettingsSnapshot {
            version: VERSION,
            generation,
            options,
            resources,
            revoked_before,
        })
        .map_err(|error| error.to_string())?;
    Ok(generation)
}

fn revokes(
    previous: &OfflineSettingsSnapshot,
    next: &OfflineOptions,
    resources: &OfflineResources,
) -> bool {
    let identity_changed_in_place =
        |old: Option<&ResourceIdentity>, new: Option<&ResourceIdentity>| {
            old.is_some_and(|old| {
                new.is_none_or(|new| new.id == old.id && new.sha256 != old.sha256)
            })
        };
    identity_changed_in_place(previous.resources.base.as_ref(), resources.base.as_ref())
        || previous
            .resources
            .extensions
            .iter()
            .any(|old| !resources.extensions.contains(old))
        || (previous.options.auxiliary.enabled
            && (!next.auxiliary.enabled
                || previous
                    .resources
                    .auxiliary
                    .as_ref()
                    .is_some_and(|old| resources.auxiliary.as_ref() != Some(old))))
        || (previous.options.english
            && (!next.english
                || identity_changed_in_place(
                    previous.resources.english.as_ref(),
                    resources.english.as_ref(),
                )))
        || (previous.options.emoji
            && (!next.emoji
                || identity_changed_in_place(
                    previous.resources.emoji.as_ref(),
                    resources.emoji.as_ref(),
                )))
}

pub(crate) fn identity(id: &str, sha256: &str) -> ResourceIdentity {
    ResourceIdentity {
        id: id.to_owned(),
        sha256: sha256.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::resources::OptionalResourcePath;
    use std::fs;

    #[test]
    fn retry_publishes_latest_saved_generation_without_keys_or_paths() {
        let root = std::env::temp_dir().join(format!(
            "lingxi-offline-retry-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&root).unwrap();
        struct Cleanup(std::path::PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = Cleanup(root.clone());

        let base = root.join("sensitive-source-base.lx");
        let domain = root.join("sensitive-source-domain.lx");
        for (path, tsv) in [(&base, "你\tni\t100\n"), (&domain, "好\thao\t100\n")] {
            engine::Dictionary::parse_tsv(tsv).unwrap().save(path, 1).unwrap();
        }
        let paths = ResourcePaths {
            base,
            domain,
            english: OptionalResourcePath { path: None, error: String::new() },
            emoji: OptionalResourcePath { path: None, error: String::new() },
            emoji_search: None,
            statistics_levels: None,
            auxiliary: Vec::new(),
            auxiliary_errors: Default::default(),
            extensions: Vec::new(),
            extension_errors: Default::default(),
        };
        let store = ConfigStore::at(root.join("config.json"));
        fs::write(
            root.join("config.json"),
            r#"{"cloudApiKey":"TRANSPORT_SECRET"}"#,
        )
        .unwrap();
        let publish_latest = || {
            let publisher = Publisher::lock(&root).unwrap();
            reconcile(&publisher, &store, &paths).unwrap()
        };
        assert_eq!(publish_latest(), 1);
        let mut config = store.load().unwrap();
        config.page_size = 5;
        store.save(&config).unwrap();
        store.save_candidate_count("l2_replacement_slots", 1).unwrap();
        config.page_size = 6;
        store.save(&config).unwrap();

        assert_eq!(publish_latest(), 2);
        let snapshot = lingxi_windows_offline_settings::load(&root).unwrap();
        assert_eq!(snapshot.options.page_size, 6);
        assert_eq!(publish_latest(), 2);
        let document = fs::read_to_string(root.join("offline-settings-v1.json")).unwrap();
        assert_eq!(serde_json::from_str::<serde_json::Value>(&document).unwrap()["options"]["l2ReplacementSlots"], 1);
        for secret in ["cloudApiKey", "TRANSPORT_SECRET", "sensitive-source-"] {
            assert!(!document.contains(secret));
        }
    }

    #[test]
    fn an_unusable_table_is_left_out_and_the_published_one_is_revoked() {
        let root = std::env::temp_dir().join(format!(
            "lingxi-offline-auxiliary-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&root).unwrap();
        struct Cleanup(std::path::PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = Cleanup(root.clone());

        let base = root.join("base.lx");
        let domain = root.join("domain.lx");
        for (path, tsv) in [(&base, "你\tni\t100\n"), (&domain, "好\thao\t100\n")] {
            engine::Dictionary::parse_tsv(tsv)
                .unwrap()
                .save(path, 1)
                .unwrap();
        }
        let paths = ResourcePaths {
            base,
            domain,
            english: OptionalResourcePath {
                path: None,
                error: String::new(),
            },
            emoji: OptionalResourcePath {
                path: None,
                error: String::new(),
            },
            emoji_search: None,
            statistics_levels: None,
            auxiliary: Vec::new(),
            auxiliary_errors: Default::default(),
            extensions: Vec::new(),
            extension_errors: Default::default(),
        };
        let store = ConfigStore::at(root.join("config.json"));
        let mut config = crate::DesktopConfig::default();
        config.auxiliary.enabled = true;
        store.save(&config).unwrap();
        let source = root.join("mine.tsv");
        fs::write(&source, "你\tab\n").unwrap();
        let mut library = DictionaryLibrary::open(&store, paths.clone()).unwrap();
        let id = library
            .import_auxiliary(&source, Default::default())
            .unwrap()
            .id;
        library.save_auxiliary_selection(Some(&id)).unwrap();
        let publish_latest = || {
            let publisher = Publisher::lock(&root).unwrap();
            reconcile(&publisher, &store, &paths).unwrap();
            lingxi_windows_offline_settings::load(&root).unwrap()
        };
        assert!(publish_latest().resources.auxiliary.is_some());

        fs::remove_file(library.auxiliary_path(&id).unwrap()).unwrap();
        let snapshot = publish_latest();
        assert_eq!(snapshot.resources.auxiliary, None);
        assert!(snapshot.resources.base.is_some());
        assert_eq!(snapshot.revoked_before, snapshot.generation);
    }
}
