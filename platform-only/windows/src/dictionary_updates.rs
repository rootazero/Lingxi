//! Blocking HTTPS and hashing live on one platform worker, never in key processing.
use crate::distribution::{
    atomic_json, read_json, sha256, Channel, Installation, InstalledRelease, ReleaseManifest,
    Result, UpdatePolicy,
};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File},
    io::{Read, Write},
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender},
        Arc, Mutex,
    },
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct UpdateSnapshot {
    pub phase: String,
    pub active_release_id: Option<String>,
    pub available_release_id: Option<String>,
    pub downloaded_bytes: u64,
    pub total_bytes: u64,
    pub policy: UpdatePolicy,
    pub message: Option<String>,
    pub active_withdrawn: bool,
    pub can_rollback: bool,
    pub last_http_status: Option<u16>,
    pub completed_checks: u64,
}
#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Persistent {
    policy: UpdatePolicy,
    etag: Option<String>,
    last_modified: Option<String>,
    channel: Option<String>,
    manifest_hash: Option<String>,
    manifest: Option<ReleaseManifest>,
}
struct Shared {
    view: UpdateSnapshot,
    prepared: Option<(InstalledRelease, bool)>,
}
enum Command {
    Check,
    Install,
    Policy(bool, bool),
    Ignore,
    Rollback,
    Stop,
}
struct Handle {
    worker: Mutex<Option<thread::JoinHandle<()>>>,
    shared: Arc<Mutex<Shared>>,
    tx: Sender<Command>,
    cancelled: Arc<AtomicBool>,
    operating: Arc<AtomicBool>,
    installation: Installation,
}
impl Drop for Handle {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
        let _ = self.tx.send(Command::Stop);
        if let Ok(worker) = self.worker.get_mut() {
            if let Some(worker) = worker.take() {
                let _ = worker.join();
            }
        }
    }
}
#[derive(Clone)]
pub struct DictionaryUpdater {
    handle: Arc<Handle>,
}
impl DictionaryUpdater {
    pub fn start(
        root: PathBuf,
        channel_url: Option<String>,
        validate: fn(&InstalledRelease) -> Result<()>,
    ) -> Result<Self> {
        if channel_url
            .as_ref()
            .is_some_and(|url| !crate::distribution::valid_url(url))
        {
            return Err("Dictionary channel must use HTTPS".into());
        }
        let installation = Installation::new(root.clone());
        let persistent: Persistent = read_json(&root.join("update-state.json"))?;
        let shared = Arc::new(Mutex::new(Shared {
            view: UpdateSnapshot {
                phase: "idle".into(),
                active_release_id: installation.active()?.map(|r| r.manifest.release_id),
                can_rollback: installation.previous()?.is_some(),
                policy: persistent.policy.clone(),
                ..UpdateSnapshot::default()
            },
            prepared: None,
        }));
        let cancelled = Arc::new(AtomicBool::new(false));
        let operating = Arc::new(AtomicBool::new(false));
        let (tx, rx) = mpsc::channel();
        let worker = Worker {
            installation: installation.clone(),
            channel_url: channel_url.clone(),
            persistent,
            shared: shared.clone(),
            cancelled: cancelled.clone(),
            operating: operating.clone(),
            available: None,
            agent: ureq::Agent::config_builder()
                .http_status_as_error(false)
                .https_only(
                    channel_url
                        .as_ref()
                        .is_none_or(|url| url.starts_with("https://")),
                )
                // Bound stalled I/O so cancellation/shutdown never waits for the complete download budget.
                .timeout_resolve(Some(Duration::from_secs(10)))
                .timeout_connect(Some(Duration::from_secs(10)))
                .timeout_recv_response(Some(Duration::from_secs(15)))
                .timeout_per_read(Some(Duration::from_secs(5)))
                .timeout_global(Some(Duration::from_secs(900)))
                .build()
                .into(),
            validate,
            retry_after: None,
        };
        let worker = thread::Builder::new()
            .name("dictionary-updates".into())
            .spawn(move || worker.run(rx))
            .map_err(|e| e.to_string())?;
        let updater = Self {
            handle: Arc::new(Handle {
                worker: Mutex::new(Some(worker)),
                shared,
                tx,
                cancelled,
                operating,
                installation,
            }),
        };
        updater.check(false);
        Ok(updater)
    }
    pub fn snapshot(&self) -> UpdateSnapshot {
        let mut view = self
            .handle
            .shared
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .view
            .clone();
        // A terminal phase also means persisted policy and coalescing ownership are complete.
        if self.handle.operating.load(Ordering::Relaxed)
            && !matches!(view.phase.as_str(), "checking" | "downloading")
        {
            view.phase = "checking".into();
        }
        view
    }
    pub fn check(&self, manual: bool) {
        if !manual && !self.snapshot().policy.should_check(now(), false) {
            return;
        }
        self.operation(Command::Check);
    }
    fn operation(&self, command: Command) {
        if self.handle.operating.swap(true, Ordering::Relaxed) {
            return;
        }
        self.handle.cancelled.store(false, Ordering::Relaxed);
        if self.handle.tx.send(command).is_err() {
            self.handle.operating.store(false, Ordering::Relaxed);
        }
    }
    pub fn install(&self) {
        self.operation(Command::Install);
    }
    pub fn rollback(&self) {
        self.operation(Command::Rollback);
    }
    pub fn cancel(&self) {
        self.handle.cancelled.store(true, Ordering::Relaxed);
    }
    pub fn set_policy(&self, checks: bool, install: bool) {
        if !install && self.snapshot().policy.automatic_install {
            self.cancel();
        }
        let _ = self.handle.tx.send(Command::Policy(checks, install));
    }
    pub fn ignore(&self) {
        let _ = self.handle.tx.send(Command::Ignore);
    }
    /// Small record publication only. The caller must first build its replacement host at an idle boundary.
    pub fn activate_prepared(&self) -> Result<Option<InstalledRelease>> {
        if self.handle.operating.load(Ordering::Relaxed) {
            return Ok(None);
        }
        let mut shared = self.handle.shared.lock().unwrap_or_else(|e| e.into_inner());
        if shared.view.phase != "readyToActivate" {
            return Ok(None);
        }
        let Some((release, rollback)) = shared.prepared.as_ref() else {
            return Ok(None);
        };
        if *rollback {
            self.handle.installation.rollback_prepared(release)?;
        } else {
            self.handle.installation.activate(release)?;
        }
        let release = release.clone();
        shared.prepared = None;
        shared.view.phase = "current".into();
        shared.view.active_release_id = Some(release.manifest.release_id.clone());
        shared.view.available_release_id = None;
        shared.view.active_withdrawn = false;
        shared.view.can_rollback = self.handle.installation.previous()?.is_some();
        shared.view.message = None;
        Ok(Some(release))
    }
    pub fn prepared(&self) -> Option<InstalledRelease> {
        if self.handle.operating.load(Ordering::Relaxed) {
            return None;
        }
        let shared = self.handle.shared.lock().unwrap_or_else(|e| e.into_inner());
        if shared.view.phase != "readyToActivate" {
            return None;
        }
        shared.prepared.as_ref().map(|(release, _)| release.clone())
    }
    pub fn active(&self) -> Result<Option<InstalledRelease>> {
        self.handle.installation.active()
    }
}
struct Worker {
    installation: Installation,
    channel_url: Option<String>,
    persistent: Persistent,
    shared: Arc<Mutex<Shared>>,
    cancelled: Arc<AtomicBool>,
    operating: Arc<AtomicBool>,
    available: Option<ReleaseManifest>,
    agent: ureq::Agent,
    validate: fn(&InstalledRelease) -> Result<()>,
    retry_after: Option<u64>,
}
impl Worker {
    fn update(&self, f: impl FnOnce(&mut Shared)) {
        f(&mut self.shared.lock().unwrap_or_else(|e| e.into_inner()));
    }
    fn save(&self) -> Result<()> {
        atomic_json(
            &self.installation.root.join("update-state.json"),
            &self.persistent,
        )
    }
    fn run(mut self, rx: Receiver<Command>) {
        loop {
            let command = match rx.recv_timeout(Duration::from_secs(5)) {
                Ok(Command::Stop) | Err(RecvTimeoutError::Disconnected) => return,
                Ok(command) => command,
                Err(RecvTimeoutError::Timeout) => {
                    if !self.persistent.policy.should_check(now(), false)
                        || self.operating.swap(true, Ordering::Relaxed)
                    {
                        continue;
                    }
                    self.cancelled.store(false, Ordering::Relaxed);
                    Command::Check
                }
            };
            let operation = matches!(
                command,
                Command::Check | Command::Install | Command::Rollback
            );
            let result = match command {
                Command::Check => self.check(),
                Command::Install => self.install(),
                Command::Rollback => self.rollback(),
                Command::Policy(checks, install) => {
                    self.persistent.policy.automatic_checks = checks;
                    self.persistent.policy.automatic_install = install;
                    self.save()
                }
                Command::Ignore => {
                    let view = self
                        .shared
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .view
                        .clone();
                    self.persistent.policy.ignored_release_id = view.available_release_id;
                    if !view.active_withdrawn {
                        self.available = None;
                        self.update(|s| {
                            s.view.phase = "current".into();
                            s.view.available_release_id = None;
                        });
                    }
                    self.save()
                }
                Command::Stop => return,
            };
            if let Err(message) = result {
                self.persistent
                    .policy
                    .failed(now(), self.retry_after.take());
                let policy = self.persistent.policy.clone();
                self.update(|s| {
                    s.view.phase = "failed".into();
                    s.view.message = Some(message);
                    s.view.policy = policy;
                });
                let _ = self.save();
            }
            let policy = self.persistent.policy.clone();
            self.update(|s| s.view.policy = policy);
            if operation {
                self.operating.store(false, Ordering::Relaxed);
            }
        }
    }
    fn response(
        &mut self,
        url: &str,
        conditional: bool,
    ) -> Result<ureq::http::Response<ureq::Body>> {
        let mut request = self.agent.get(url);
        if conditional {
            if let Some(etag) = &self.persistent.etag {
                request = request.header("If-None-Match", etag);
            } else if let Some(modified) = &self.persistent.last_modified {
                request = request.header("If-Modified-Since", modified);
            }
        }
        let response = request.call().map_err(|e| e.to_string())?;
        let status = response.status().as_u16();
        self.update(|s| s.view.last_http_status = Some(status));
        if status != 200 && status != 304 {
            self.retry_after = response
                .headers()
                .get("Retry-After")
                .and_then(|v| v.to_str().ok())
                .and_then(|v| {
                    v.parse().ok().or_else(|| {
                        httpdate::parse_http_date(v).ok().and_then(|date| {
                            date.duration_since(SystemTime::now())
                                .ok()
                                .map(|d| d.as_secs())
                        })
                    })
                });
            return Err(format!("Dictionary server HTTP {status}"));
        }
        Ok(response)
    }
    fn check(&mut self) -> Result<()> {
        let url = self.channel_url.clone().ok_or("尚未配置官方词库更新地址")?;
        self.persistent.policy.last_attempt = Some(now());
        self.retry_after = None;
        self.save()?;
        self.update(|s| {
            s.view.phase = "checking".into();
            s.view.message = None;
        });
        let mut response = self.response(&url, true)?;
        let modified = response.status().as_u16() != 304;
        let etag = response
            .headers()
            .get("ETag")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let last_modified = response
            .headers()
            .get("Last-Modified")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let body = if !modified {
            self.persistent
                .channel
                .clone()
                .ok_or("304 response without cached channel")?
        } else {
            response
                .body_mut()
                .read_to_string()
                .map_err(|e| e.to_string())?
        };
        self.check_cancelled()?;
        let channel: Channel = serde_json::from_str(&body).map_err(|e| e.to_string())?;
        let entry = channel.compatible_release()?;
        if modified {
            self.persistent.etag = etag;
            self.persistent.last_modified = last_modified;
        }
        self.persistent.channel = Some(body.clone());
        let active = self.installation.active()?;
        let withdrawn = active.as_ref().is_some_and(|r| {
            channel
                .withdrawn_release_ids
                .contains(&r.manifest.release_id)
        });
        self.update(|s| {
            s.view.active_withdrawn = withdrawn;
            s.view.completed_checks += 1;
            s.prepared = None;
            s.view.available_release_id = None;
        });
        self.available = None;
        let result = if let Some(entry) = entry {
            if active
                .as_ref()
                .is_some_and(|r| r.manifest.release_id == entry.release_id)
            {
                self.update(|s| s.view.phase = "current".into());
                Ok(())
            } else if self.installation.blocked()?.contains(&entry.release_id)
                || !withdrawn
                    && self.persistent.policy.ignored_release_id.as_ref() == Some(&entry.release_id)
            {
                self.update(|s| s.view.phase = "current".into());
                Ok(())
            } else {
                let manifest = if self.persistent.manifest_hash.as_ref()
                    == Some(&entry.manifest_sha256)
                {
                    self.persistent
                        .manifest
                        .clone()
                        .ok_or("Missing cached dictionary manifest")?
                } else {
                    let mut response = self.response(&entry.manifest_url, false)?;
                    if response.status().as_u16() != 200 {
                        return Err("Unexpected dictionary manifest status".into());
                    }
                    let bytes = response
                        .body_mut()
                        .read_to_vec()
                        .map_err(|e| e.to_string())?;
                    if sha256(&bytes) != entry.manifest_sha256 {
                        return Err("Dictionary manifest SHA-256 mismatch".into());
                    }
                    serde_json::from_slice::<ReleaseManifest>(&bytes).map_err(|e| e.to_string())?
                };
                manifest.validate()?;
                if manifest.release_id != entry.release_id
                    || manifest.capabilities != entry.capabilities
                {
                    return Err("Dictionary manifest identity mismatch".into());
                }
                self.persistent.manifest_hash = Some(entry.manifest_sha256);
                self.persistent.manifest = Some(manifest.clone());
                let id = manifest.release_id.clone();
                self.available = Some(manifest);
                self.update(|s| {
                    s.view.phase = "available".into();
                    s.view.available_release_id = Some(id);
                });
                if active.is_none() || self.persistent.policy.automatic_install {
                    self.install()
                } else {
                    Ok(())
                }
            }
        } else {
            self.update(|s| {
                s.view.phase = "incompatible".into();
                s.view.message = Some("没有兼容词库；请检查 App 更新".into());
            });
            Ok(())
        };
        result?;
        self.persistent.channel = Some(body);
        self.persistent.policy.succeeded(now(), now() % 7201);
        self.save()
    }
    fn check_cancelled(&self) -> Result<()> {
        if self.cancelled.load(Ordering::Relaxed) {
            Err("Dictionary update cancelled".into())
        } else {
            Ok(())
        }
    }
    fn install(&mut self) -> Result<()> {
        let manifest = self
            .available
            .clone()
            .ok_or("No compatible dictionary update available")?;
        let stage = self
            .installation
            .root
            .join("staging")
            .join(format!("download-{}", std::process::id()));
        if stage.exists() {
            fs::remove_dir_all(&stage).map_err(|e| e.to_string())?;
        }
        fs::create_dir_all(&stage).map_err(|e| e.to_string())?;
        let total = manifest.resources.iter().map(|r| r.byte_length).sum();
        self.update(|s| {
            s.view.phase = "downloading".into();
            s.view.message = None;
            s.view.downloaded_bytes = 0;
            s.view.total_bytes = total;
        });
        let result = (|| {
            let mut downloaded = 0;
            for resource in &manifest.resources {
                self.check_cancelled()?;
                let mut response = self.response(&resource.url, false)?;
                if response.status().as_u16() != 200 {
                    return Err("Unexpected dictionary download status".into());
                }
                let mut file = File::create(stage.join(&resource.filename)).map_err(|e| {
                    format!(
                        "Cannot create staged {} in {}: {e}",
                        resource.filename,
                        stage.display()
                    )
                })?;
                let mut reader = response.body_mut().as_reader();
                let mut buffer = vec![0; 1024 * 1024];
                let mut size = 0;
                loop {
                    self.check_cancelled()?;
                    let count = reader.read(&mut buffer).map_err(|e| e.to_string())?;
                    if count == 0 {
                        break;
                    }
                    size += count as u64;
                    if size > resource.byte_length {
                        return Err("Dictionary exceeds declared size".into());
                    }
                    file.write_all(&buffer[..count])
                        .map_err(|e| e.to_string())?;
                    downloaded += count as u64;
                    self.update(|s| s.view.downloaded_bytes = downloaded);
                }
                file.sync_all().map_err(|e| e.to_string())?;
            }
            self.check_cancelled()?;
            let installed = self.installation.prepare(&stage, &manifest)?;
            (self.validate)(&installed)?;
            self.check_cancelled()?;
            self.update(|s| {
                s.prepared = Some((installed, false));
                s.view.phase = "readyToActivate".into();
            });
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_dir_all(stage);
        }
        result
    }
    fn rollback(&mut self) -> Result<()> {
        let installed = self
            .installation
            .previous()?
            .ok_or("No previous dictionary version")?;
        installed.verify()?;
        (self.validate)(&installed)?;
        self.update(|s| {
            s.view.phase = "readyToActivate".into();
            s.prepared = Some((installed, true));
        });
        Ok(())
    }
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}
