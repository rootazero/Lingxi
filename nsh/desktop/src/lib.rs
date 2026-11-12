use lingxi_windows::{
    DesktopConfig, DesktopKey, DesktopSnapshot, FuzzyConfig, HostPaths, ResourcePaths, WindowsHost,
};
use nsh_core::prelude::*;
use std::path::PathBuf;

#[module]
struct Native;

#[module(flat)]
impl Native {
    /// Returns the desktop native contract version.
    pub fn contract_version() -> String {
        "1".to_owned()
    }

    /// Returns absolute dictionary paths for this development checkout.
    pub fn development_dictionary_paths() -> DictionaryPathsObject {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../core/data/out");
        DictionaryPathsObject {
            base_path: root.join("base.lx").to_string_lossy().into_owned(),
            domain_path: root.join("domain.lx").to_string_lossy().into_owned(),
            app_path: PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .to_string_lossy()
                .into_owned(),
        }
    }
}

/// Absolute base and domain dictionary paths.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DictionaryPathsObject {
    pub base_path: String,
    pub domain_path: String,
    pub app_path: String,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopConfigObject {
    pub input_scheme: String,
    pub jianpin_enabled: bool,
    pub fuzzy_mask: u32,
    pub page_size: u32,
    pub learning_paused: bool,
    pub candidate_orientation: String,
    pub candidate_horizontal_width: u32,
    pub show_pinyin_in_candidates: bool,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopKeyObject {
    pub key: String,
    pub text: String,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct PreeditObject {
    pub text: String,
    pub kind: u32,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct CandidateObject {
    pub text: String,
    pub key_span: u32,
    pub kind: u32,
    pub source: u32,
    pub flags: u32,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct DesktopSnapshotObject {
    pub status: String,
    pub preedit: Vec<PreeditObject>,
    pub display_pinyin: String,
    pub raw_input: String,
    pub candidates: Vec<CandidateObject>,
    pub window_start: u32,
    pub highlight: u32,
    pub has_more: bool,
    pub commit: String,
    pub error: String,
}

/// A serial, owned Lingxi L1 engine host.
#[class]
pub struct DesktopHost {
    host: WindowsHost,
}

#[class]
impl DesktopHost {
    /// Creates a host; failures are returned through its snapshot status.
    pub fn new(
        config: DesktopConfigObject,
        base_path: String,
        domain_path: String,
        learning_dir: String,
    ) -> Self {
        let paths = HostPaths {
            resources: ResourcePaths {
                base: PathBuf::from(base_path),
                domain: PathBuf::from(domain_path),
            },
            learning_dir: PathBuf::from(learning_dir),
        };
        Self {
            host: WindowsHost::create(config.into(), paths),
        }
    }

    /// Processes one normalized desktop key.
    pub fn process_key(&mut self, key: DesktopKeyObject) -> DesktopSnapshotObject {
        self.host.process_key(key.into()).into()
    }

    /// Returns an owned snapshot of the last valid frame.
    pub fn snapshot(&mut self) -> DesktopSnapshotObject {
        self.host.snapshot().into()
    }

    /// Consumes the pending commit at most once.
    pub fn consume_commit(&mut self) -> String {
        self.host.consume_commit()
    }

    /// Persists learning and returns an error string on failure.
    pub fn persist(&mut self) -> String {
        self.host
            .persist()
            .err()
            .map(|error| error.to_string())
            .unwrap_or_default()
    }
}

impl From<DesktopConfigObject> for DesktopConfig {
    fn from(config: DesktopConfigObject) -> Self {
        Self {
            input_scheme: config.input_scheme,
            jianpin_enabled: config.jianpin_enabled,
            fuzzy: fuzzy_config(config.fuzzy_mask),
            page_size: u8::try_from(config.page_size).unwrap_or(u8::MAX),
            learning_paused: config.learning_paused,
            candidate_orientation: config.candidate_orientation,
            candidate_horizontal_width: config.candidate_horizontal_width,
            show_pinyin_in_candidates: config.show_pinyin_in_candidates,
            ..Self::default()
        }
    }
}

fn fuzzy_config(mask: u32) -> FuzzyConfig {
    FuzzyConfig {
        fuzzy_z_zh: mask & (1 << 0) != 0,
        fuzzy_c_ch: mask & (1 << 1) != 0,
        fuzzy_s_sh: mask & (1 << 2) != 0,
        fuzzy_n_l: mask & (1 << 3) != 0,
        fuzzy_f_h: mask & (1 << 4) != 0,
        fuzzy_r_l: mask & (1 << 5) != 0,
        fuzzy_an_ang: mask & (1 << 6) != 0,
        fuzzy_en_eng: mask & (1 << 7) != 0,
        fuzzy_in_ing: mask & (1 << 8) != 0,
        fuzzy_ian_iang: mask & (1 << 9) != 0,
        fuzzy_uan_uang: mask & (1 << 10) != 0,
    }
}

impl From<DesktopKeyObject> for DesktopKey {
    fn from(key: DesktopKeyObject) -> Self {
        Self {
            key: key.key,
            text: key.text,
            shift: key.shift,
            ctrl: key.ctrl,
            alt: key.alt,
        }
    }
}

impl From<DesktopSnapshot> for DesktopSnapshotObject {
    fn from(snapshot: DesktopSnapshot) -> Self {
        Self {
            status: snapshot.status,
            preedit: snapshot
                .preedit
                .into_iter()
                .map(|item| PreeditObject {
                    text: item.text,
                    kind: item.kind,
                })
                .collect(),
            display_pinyin: snapshot.display_pinyin,
            raw_input: snapshot.raw_input,
            candidates: snapshot
                .candidates
                .into_iter()
                .map(|candidate| CandidateObject {
                    text: candidate.text,
                    key_span: candidate.key_span,
                    kind: candidate.kind,
                    source: candidate.source,
                    flags: candidate.flags,
                })
                .collect(),
            window_start: snapshot.window_start,
            highlight: snapshot.highlight,
            has_more: snapshot.has_more,
            commit: snapshot.commit,
            error: snapshot.error,
        }
    }
}

#[native_module("lingxi-desktop/native")]
fn native(registry: &mut Registry) {
    registry.module::<Native>().class::<DesktopHost>();
}
