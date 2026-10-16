//! Mixed-view navigation authorization kept separate from the large Track A host module.
use ai::TrackBCIdentity;

#[derive(Clone, Copy)]
pub(crate) struct PendingNavigation {
    pub(crate) identity: TrackBCIdentity,
    pub(crate) display_revision: u64,
    pub(crate) geometry_revision: u64,
    pub(crate) stable_id: u64,
    pub(crate) window_start: u32,
    pub(crate) highlight: u32,
    pub(crate) frame_generation: u64,
}

impl PendingNavigation {
    pub(crate) fn new(
        identity: TrackBCIdentity,
        display_revision: u64,
        geometry_revision: u64,
        stable_id: u64,
        window_start: u32,
        highlight: u32,
        frame_generation: u64,
    ) -> Self {
        Self {
            identity,
            display_revision,
            geometry_revision,
            stable_id,
            window_start,
            highlight,
            frame_generation,
        }
    }
}
