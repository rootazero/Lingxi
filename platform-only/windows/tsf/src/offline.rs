use lingxi_windows_offline_settings::{load, OfflineSettingsSnapshot};
use std::{
    path::PathBuf,
    sync::{Arc, Condvar, Mutex},
    thread::{self, JoinHandle},
    time::Duration,
};

const REFRESH_INTERVAL: Duration = Duration::from_millis(350);

/// Only owned, validated snapshot values cross into the COM apartment.
struct Shared {
    latest: OfflineSettingsSnapshot,
    stopped: bool,
}

pub(crate) struct Refresh {
    shared: Arc<(Mutex<Shared>, Condvar)>,
    worker: Option<JoinHandle<()>>,
    adopted: OfflineSettingsSnapshot,
}

impl Refresh {
    pub fn start(root: PathBuf, initial: OfflineSettingsSnapshot) -> std::io::Result<Self> {
        let shared = Arc::new((
            Mutex::new(Shared {
                latest: initial.clone(),
                stopped: false,
            }),
            Condvar::new(),
        ));
        let worker_state = Arc::clone(&shared);
        let worker = thread::Builder::new()
            .name("lingxi-offline-refresh".into())
            .spawn(move || {
                let (lock, ready) = &*worker_state;
                loop {
                    let Ok(state) = lock.lock() else { break };
                    let Ok((state, _)) =
                        ready.wait_timeout_while(state, REFRESH_INTERVAL, |state| !state.stopped)
                    else {
                        break;
                    };
                    if state.stopped {
                        break;
                    }
                    drop(state);

                    let Ok(next) = load(&root) else { continue };
                    let Ok(mut state) = lock.lock() else { break };
                    if state.stopped {
                        break;
                    }
                    if next.generation > state.latest.generation
                        && next.revoked_before >= state.latest.revoked_before
                    {
                        state.latest = next;
                    }
                }
            })?;
        Ok(Self {
            shared,
            worker: Some(worker),
            adopted: initial,
        })
    }

    pub fn options(&self) -> &lingxi_windows_offline_settings::OfflineOptions {
        &self.adopted.options
    }

    pub fn preview_options(&self) -> Option<lingxi_windows_offline_settings::OfflineOptions> {
        let state = self.shared.0.try_lock().ok()?;
        let latest = &state.latest;
        if latest.revoked_before > self.adopted.generation {
            return None;
        }
        if compatible(&self.adopted, latest) {
            Some(latest.options.clone())
        } else {
            Some(self.adopted.options.clone())
        }
    }

    /// Active compositions keep the values already adopted. At the next
    /// composition, adopt only a revision compatible with the loaded resources.
    pub fn admit_new_composition(&mut self) -> bool {
        let Ok(state) = self.shared.0.try_lock() else {
            return false;
        };
        let latest = &state.latest;
        // A later snapshot may select the same IDs again. Do not resurrect
        // resources from an activation that missed the intervening revocation.
        if latest.revoked_before > self.adopted.generation {
            return false;
        }
        if latest.generation > self.adopted.generation && compatible(&self.adopted, latest) {
            self.adopted = latest.clone();
        }
        true
    }

    pub fn stop(&mut self) {
        if let Some(worker) = self.worker.take() {
            let (lock, ready) = &*self.shared;
            lock.lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .stopped = true;
            ready.notify_one();
            let _ = worker.join();
        }
    }
}

fn compatible(loaded: &OfflineSettingsSnapshot, next: &OfflineSettingsSnapshot) -> bool {
    loaded.resources == next.resources
        && loaded.options.english == next.options.english
        && loaded.options.emoji == next.options.emoji
        && loaded.options.auxiliary.enabled == next.options.auxiliary.enabled
}

impl Drop for Refresh {
    fn drop(&mut self) {
        self.stop();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_windows_offline_settings::{
        OfflineOptions, OfflineResources, ResourceIdentity, VERSION,
    };

    fn snapshot() -> OfflineSettingsSnapshot {
        OfflineSettingsSnapshot {
            version: VERSION,
            generation: 1,
            revoked_before: 0,
            options: OfflineOptions::default(),
            resources: OfflineResources::default(),
        }
    }

    fn reader(initial: OfflineSettingsSnapshot) -> Refresh {
        Refresh {
            shared: Arc::new((
                Mutex::new(Shared {
                    latest: initial.clone(),
                    stopped: false,
                }),
                Condvar::new(),
            )),
            worker: None,
            adopted: initial,
        }
    }

    #[test]
    fn active_tip_adopts_option_only_on_next_composition() {
        let initial = snapshot();
        let mut refresh = reader(initial.clone());
        let mut update = initial;
        update.generation += 1;
        update.options.page_size = 5;

        refresh.shared.0.lock().unwrap().latest = update;
        assert_ne!(refresh.options().page_size, 5);
        assert_eq!(refresh.preview_options().unwrap().page_size, 5);
        assert!(refresh.admit_new_composition());
        assert_eq!(refresh.options().page_size, 5);
    }

    #[test]
    fn incompatible_resource_update_waits_for_activation_but_revocation_blocks_new_drafts() {
        let initial = snapshot();
        let mut refresh = reader(initial.clone());
        let mut update = initial;
        update.generation = 2;
        update.options.page_size = 5;
        update.resources.base = Some(ResourceIdentity {
            id: "base".into(),
            sha256: "a".repeat(64),
        });
        refresh.shared.0.lock().unwrap().latest = update.clone();
        assert!(refresh.admit_new_composition());
        assert_ne!(refresh.options().page_size, 5);

        update.generation = 3;
        update.revoked_before = 3;
        refresh.shared.0.lock().unwrap().latest = update.clone();
        assert!(refresh.preview_options().is_none());
        assert!(!refresh.admit_new_composition());

        let mut restored = snapshot();
        restored.generation = 4;
        restored.revoked_before = 3;
        refresh.shared.0.lock().unwrap().latest = restored;
        assert!(refresh.preview_options().is_none());
        assert!(!refresh.admit_new_composition());

        let mut reactivated = reader(update);
        assert!(reactivated.admit_new_composition());
        assert_eq!(reactivated.options().page_size, 5);
    }
}
