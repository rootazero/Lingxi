pub mod ai;
#[cfg(any(windows, test))]
pub mod cloud_check;
pub mod config;
pub mod desktop;
pub mod dictionary_library;
mod endpoint;
mod ffi_host;
pub mod host;
pub mod input;
mod l2;
mod output;
pub mod offline_settings;
#[cfg(windows)]
pub mod provider;
pub mod resources;
#[cfg(any(windows, test))]
mod response_read;
#[cfg(windows)]
pub mod rewrite;
#[cfg(test)]
mod test_resources;
#[cfg(windows)]
pub mod transport;
pub mod types;
#[cfg(windows)]
pub mod voice;
mod workbench_history;

pub use lingxi_dictionaries::{distribution, updates as dictionary_updates};
pub use workbench_history::{WorkbenchHistorySettings, WorkbenchHistoryStatus};
pub use config::{ConfigError, ConfigStore};
pub use dictionary_library::{
    AuxiliaryImportOptions, AuxiliaryRule,
    DictionaryCatalog, DictionaryEntry, DictionaryLibrary, DictionaryLibraryError,
    DictionaryLibrarySnapshot, DictionaryRole,
};
pub use host::{
    HostError, HostPaths, L3AutomaticAdmissionPermit, L3ProviderRequestError, WindowsHost,
};
pub use input::{InputMode, InputPhase, InputState, WindowInput};
pub use output::{OutputCorrectionError, OutputCorrectionPreview, OutputProof, OutputProofSource};
pub use resources::{
    OptionalResourcePath, ResourceError, ResourceFileManifest, ResourceManifest, ResourcePaths,
};
pub use types::{
    VoicePreferences,
    AuxiliarySettings,
    CandidateItem, DesktopConfig, DesktopInfo, DesktopKey, DesktopSettings, DesktopSnapshot,
    DictionaryOperationResult, FuzzyConfig, LearningOperationResult, LearningStatistics,
    OutputSnapshot, OutputSource, OutputSpan, PreeditItem, SettingsResult,
    SupplementalSourceStatus, SupplementalSources,
};
