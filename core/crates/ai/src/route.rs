//! Intent 到调度轨道的纯路由。

use crate::{Intent, Source};

use super::scheduler::SchedulerConfig;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Route {
    TrackA,
    TrackB { debounce_ms: u64 },
    TrackC { debounce_ms: u64 },
}

pub(crate) const fn route(intent: &Intent, config: SchedulerConfig) -> Route {
    match intent {
        Intent::TextEntry {
            source: Source::Keyboard,
            ..
        } => Route::TrackA,
        Intent::TextEntry {
            source: Source::Voice,
            ..
        } => Route::TrackB {
            debounce_ms: config.voice_debounce_ms(),
        },
        Intent::TextEntry {
            source: Source::Clipboard,
            ..
        } => Route::TrackB {
            debounce_ms: config.track_b_debounce_ms(),
        },
        Intent::Rewrite { .. } | Intent::Action { .. } => Route::TrackC {
            debounce_ms: config.track_c_debounce_ms(),
        },
    }
}
