//! New protocol orchestration only. Not connected to legacy rank/continuation Scheduler.
use ai::l2_contract::{L2RequestStamp, L2Result};
use engine::Engine;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PublicationError {
    Contract,
    Engine,
    Install,
    Publish,
}

/// Sole cross-crate register -> overlay install -> publish coordinator.
/// Callbacks must be synchronous on the same host queue and must not re-enter Engine.
/// On any failure no selectable token remains; caller removes its failed overlay.
pub fn publish_l2(
    engine: &mut Engine,
    result: &L2Result,
    current: &L2RequestStamp,
    install: impl FnOnce(&[u64]) -> Result<(), PublicationError>,
    publish: impl FnOnce() -> Result<(), PublicationError>,
) -> Result<Vec<u64>, PublicationError> {
    result
        .validate_against(current)
        .map_err(|_| PublicationError::Contract)?;
    let stamp = result.request.registration_stamp();
    let ids = engine
        .register_l2_candidates(&result.replacement_candidates, &stamp)
        .map_err(|_| PublicationError::Engine)?;
    let outcome = install(&ids).and_then(|()| publish()).and_then(|()| {
        if ids.is_empty() {
            Ok(())
        } else {
            engine
                .publish_l2_candidates(&stamp, &ids)
                .map_err(|_| PublicationError::Engine)
        }
    });
    if let Err(error) = outcome {
        if !ids.is_empty() {
            let _ = engine.discard_l2_candidates(&stamp);
        }
        return Err(error);
    }
    Ok(ids)
}
