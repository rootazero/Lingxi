//! Blocking HTTPS and hashing live on one platform worker, never in key processing.
use crate::distribution::{
    atomic_json, read_json, sha256, Channel, Installation, InstalledRelease, ReleaseManifest,
    Resource, Result, UpdatePolicy,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender},
        Arc, Mutex,
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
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
    /// The installed files are still being verified, so `optional_resources` is not filled yet.
    pub resources_pending: bool,
    /// Every optional resource of the installed release, in manifest order.
    pub optional_resources: Vec<OptionalResourceState>,
    /// Wanted resources of the installed release that the offered release no longer publishes.
    pub dropped_resource_ids: Vec<String>,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum OptionalPhase {
    NotDownloaded,
    Queued,
    Downloading,
    Installed,
    Failed,
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OptionalResourceState {
    pub id: String,
    pub kind: String,
    /// Size of the resource and whatever it needs beyond the required set.
    pub byte_length: u64,
    pub phase: OptionalPhase,
    /// Removing it would change something: it has files beyond the required set, usable or
    /// not, or it is still wanted although they are gone.
    pub removable: bool,
    /// Why the last download or removal of this resource did not happen.
    pub message: Option<String>,
    pub name: String,
    pub record_count: Option<u64>,
    pub source: Option<String>,
    /// Bytes received by the download that is running for this resource.
    pub downloaded_bytes: u64,
    /// Why this resource cannot be downloaded at all.
    pub unavailable_reason: Option<String>,
}

const NOT_CONFIGURED: &str = "尚未配置官方词库更新地址";
const NO_DICTIONARY: &str = "词库尚未安装，请先完成基础词库下载";
const NOT_OPTIONAL: &str = "当前词库版本不提供这个可选资源";
const REQUIRED_DAMAGED: &str = "基础词库文件缺失或损坏，请先检查更新完成修复";
const IN_USE: &str = "正在使用，请先停用或改选其他项再删除";
const INVALID_OPTIONAL: &str = "下载的内容无法使用，请重试或更新 App";
const DAMAGED_OPTIONAL: &str = "文件缺失或损坏，请重新下载";
const INVALID_METADATA: &str = "码表说明缺失或无效，请更新词库或 App";
const BUSY_REMOVAL: &str = "正在下载或检查更新，请稍后再删除";
const NO_LICENSE: &str = "无法读取许可证文件，请检查更新完成修复";
/// Hosts list the names next to it.
const MORE_DROPPED: &str = "这次更新会去掉的词库有变化，请核对后再次安装。";
const CANCELLED: &str = "Dictionary update cancelled";
const NETWORK: &str = "Dictionary network: ";
const VALIDATION: &str = "Dictionary validation: ";

/// Errors arrive as text, so the system's code is read from its end. It comes before the network
/// check because a failed write can surface through the download.
fn out_of_space(raw: &str) -> bool {
    // Disk full, then quota (Unix) or full on an open handle (Windows).
    let codes: [u32; 2] = if cfg!(windows) { [112, 39] } else { [28, 122] };
    codes
        .iter()
        .any(|code| raw.contains(&format!("(os error {code})")))
}

/// The raw cause goes to the log. The user gets Chinese text without local paths.
pub fn user_message(raw: &str) -> String {
    eprintln!("Dictionary update: {raw}");
    for known in [
        NOT_CONFIGURED,
        NO_DICTIONARY,
        NOT_OPTIONAL,
        REQUIRED_DAMAGED,
        IN_USE,
        INVALID_OPTIONAL,
        INVALID_METADATA,
        NO_LICENSE,
    ] {
        if raw == known {
            return known.into();
        }
    }
    if let Some(status) = raw.strip_prefix("Dictionary server HTTP ") {
        return format!("词库服务器返回错误（HTTP {status}），请稍后重试");
    }
    let message = if raw == CANCELLED {
        "已取消下载"
    } else if out_of_space(raw) {
        "磁盘空间不足，请清理后重试"
    } else if raw.starts_with(NETWORK) {
        "网络连接失败，请检查网络后重试"
    } else if raw.starts_with("Dictionary size/hash mismatch")
        || raw.starts_with("Dictionary manifest SHA-256")
        || raw.starts_with("Dictionary exceeds declared size")
    {
        "下载内容校验失败，请重试"
    } else if raw.starts_with(VALIDATION) {
        "词库格式校验未通过，请重试或更新 App"
    } else if raw.starts_with("Unsupported optional resource list") {
        "可选词库列表由更新版本的灵犀保存，请先更新 App"
    } else if raw.starts_with("Dictionary removal failed") {
        "删除失败，请稍后重试"
    } else {
        "词库操作失败，请稍后重试"
    };
    message.into()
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
struct Prepared {
    release: InstalledRelease,
    rollback: bool,
    /// An automatic update never drops a wanted resource.
    automatic: bool,
}
struct Download {
    id: String,
    cancelled: Arc<AtomicBool>,
    downloaded_bytes: u64,
}
/// The last download or removal of a resource that did not happen.
struct Notice {
    download_failed: bool,
    message: String,
}
struct Shared {
    view: UpdateSnapshot,
    prepared: Option<Prepared>,
    queued: VecDeque<String>,
    running: Option<Download>,
    /// Checks, installs and rollbacks that were requested and have not finished.
    operations: usize,
    /// Cancels the newest of them.
    operation_cancelled: Arc<AtomicBool>,
    /// The worker has a command in hand. Cleared together with the state it publishes.
    busy: bool,
    notices: BTreeMap<String, Notice>,
    /// Counts changes to the installed optional resources, so hosts know to reload.
    revision: u64,
}
impl Shared {
    /// The token for a new check, install or rollback, or `None` when one is already pending.
    /// A request made while the pending one is being cancelled is a new request.
    fn begin_operation(&mut self) -> Option<Arc<AtomicBool>> {
        if self.operations > 0 && !self.operation_cancelled.load(Ordering::Relaxed) {
            return None;
        }
        self.operations += 1;
        self.operation_cancelled = Arc::default();
        Some(self.operation_cancelled.clone())
    }
    fn idle(&self) -> bool {
        !self.busy && self.operations == 0 && self.running.is_none() && self.queued.is_empty()
    }
}
enum Operation {
    Check,
    Install(BTreeSet<String>),
    Rollback,
}
enum Command {
    Run(Operation, Arc<AtomicBool>),
    /// Runs the next queued optional download.
    Optional,
    /// Removes an optional resource; the sender is answered once that is published.
    Remove(String, BTreeSet<String>, Sender<()>),
    /// The host activated a prepared release.
    Activated,
    Policy(bool, bool),
    Ignore,
    Stop,
}
struct Handle {
    worker: Mutex<Option<thread::JoinHandle<()>>>,
    shared: Arc<Mutex<Shared>>,
    tx: Sender<Command>,
    stopping: Arc<AtomicBool>,
    installation: Installation,
}
impl Drop for Handle {
    fn drop(&mut self) {
        self.stopping.store(true, Ordering::Relaxed);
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
        let updater = Self::open(root, channel_url, validate)?;
        updater.check(false);
        Ok(updater)
    }
    /// Like `start`, without the check that may be due at once.
    pub fn open(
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
                resources_pending: true,
                active_release_id: installation.active_id()?,
                can_rollback: installation.has_previous()?,
                policy: persistent.policy.clone(),
                ..UpdateSnapshot::default()
            },
            prepared: None,
            queued: VecDeque::new(),
            running: None,
            operations: 0,
            operation_cancelled: Arc::default(),
            busy: false,
            notices: BTreeMap::new(),
            revision: 0,
        }));
        let stopping = Arc::new(AtomicBool::new(false));
        let (tx, rx) = mpsc::channel();
        let worker = Worker {
            _staging_lock: lock_staging(&root),
            installation: installation.clone(),
            channel_url: channel_url.clone(),
            persistent,
            shared: shared.clone(),
            cancelled: Arc::default(),
            stopping: stopping.clone(),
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
        Ok(Self {
            handle: Arc::new(Handle {
                worker: Mutex::new(Some(worker)),
                shared,
                tx,
                stopping,
                installation,
            }),
        })
    }
    pub fn snapshot(&self) -> UpdateSnapshot {
        let shared = self.shared();
        let mut view = shared.view.clone();
        for item in &mut view.optional_resources {
            match &shared.running {
                Some(download) if download.id == item.id => {
                    item.phase = OptionalPhase::Downloading;
                    item.downloaded_bytes = download.downloaded_bytes;
                    item.message = None;
                }
                _ if shared.queued.contains(&item.id) => {
                    item.phase = OptionalPhase::Queued;
                    item.message = None;
                }
                _ => {
                    if let Some(notice) = shared.notices.get(&item.id) {
                        if notice.download_failed {
                            item.phase = OptionalPhase::Failed;
                        }
                        item.message = Some(notice.message.clone());
                    }
                }
            }
        }
        // A terminal phase also means persisted policy and coalescing ownership are complete.
        if shared.operations > 0 && !matches!(view.phase.as_str(), "checking" | "downloading") {
            view.phase = "checking".into();
        }
        view
    }
    fn shared(&self) -> std::sync::MutexGuard<'_, Shared> {
        self.handle.shared.lock().unwrap_or_else(|e| e.into_inner())
    }
    pub fn check(&self, manual: bool) {
        if !manual && !self.snapshot().policy.should_check(now(), false) {
            return;
        }
        self.operation(Operation::Check);
    }
    fn operation(&self, operation: Operation) {
        let mut shared = self.shared();
        let Some(cancelled) = shared.begin_operation() else {
            return;
        };
        if self
            .handle
            .tx
            .send(Command::Run(operation, cancelled))
            .is_err()
        {
            shared.operations -= 1;
        }
    }
    /// `confirmed_dropped` are the wanted resources the user was shown as going away. Nothing
    /// else may be dropped, even when the list grew while the question was open.
    pub fn install(&self, confirmed_dropped: &BTreeSet<String>) {
        self.operation(Operation::Install(confirmed_dropped.clone()));
    }
    /// Adds one optional resource to the installed release. A failure is reported on that
    /// resource only. Downloads wait behind the running work; a repeated request is queued once.
    pub fn download_optional(&self, id: &str) {
        let mut shared = self.shared();
        let running = shared.running.as_ref().is_some_and(|download| {
            download.id == id && !download.cancelled.load(Ordering::Relaxed)
        });
        if running || shared.queued.iter().any(|queued| queued == id) {
            return;
        }
        shared.queued.push_back(id.to_owned());
        let _ = self.handle.tx.send(Command::Optional);
    }
    /// Stops the download of one optional resource, whether it is running or waiting.
    pub fn cancel_optional(&self, id: &str) {
        let mut shared = self.shared();
        shared.queued.retain(|queued| queued != id);
        if let Some(download) = shared.running.as_ref().filter(|d| d.id == id) {
            download.cancelled.store(true, Ordering::Relaxed);
        }
    }
    /// Removes a downloaded optional resource. `active_ids` are the resource IDs in use; they
    /// and their dependencies stay. It is accepted only while no other work is pending and has
    /// happened when this returns, so nothing can select the resource in between.
    pub fn remove_optional(&self, id: &str, active_ids: &BTreeSet<String>) {
        let (done, finished) = mpsc::channel();
        {
            let mut shared = self.shared();
            if !shared.idle() {
                shared.notices.insert(
                    id.to_owned(),
                    Notice {
                        download_failed: false,
                        message: BUSY_REMOVAL.into(),
                    },
                );
                return;
            }
            shared.busy = true;
            let command = Command::Remove(id.to_owned(), active_ids.clone(), done);
            if self.handle.tx.send(command).is_err() {
                shared.busy = false;
                return;
            }
        }
        let _ = finished.recv();
    }
    /// The license texts that come with one optional resource.
    pub fn license_text(&self, id: &str) -> Result<String> {
        let release = self.handle.installation.active()?.ok_or(NO_DICTIONARY)?;
        let manifest = &release.manifest;
        if !manifest.optional_resources().any(|r| r.id == id) {
            return Err(NOT_OPTIONAL.into());
        }
        let own = manifest.closure([&id.to_owned()]);
        let texts = manifest
            .resources
            .iter()
            .filter(|r| r.kind == "license" && own.contains(&r.id))
            .map(|r| {
                release
                    .intact(r)
                    .and_then(|()| fs::read_to_string(release.path(r)).map_err(|e| e.to_string()))
            })
            .collect::<Result<Vec<_>>>()
            .map_err(|error| {
                eprintln!("Dictionary license: {error}");
                NO_LICENSE.to_owned()
            })?;
        if texts.is_empty() {
            return Err(NO_LICENSE.into());
        }
        Ok(texts.join("\n\n"))
    }
    pub fn rollback(&self) {
        self.operation(Operation::Rollback);
    }
    /// Stops the work in progress and nothing that waits behind it.
    pub fn cancel(&self) {
        let shared = self.shared();
        match &shared.running {
            Some(download) => download.cancelled.store(true, Ordering::Relaxed),
            None => shared.operation_cancelled.store(true, Ordering::Relaxed),
        }
    }
    pub fn set_policy(&self, checks: bool, install: bool) {
        let view = self.snapshot();
        if !install && view.policy.automatic_install && view.phase == "downloading" {
            self.cancel();
        }
        let _ = self.handle.tx.send(Command::Policy(checks, install));
    }
    pub fn ignore(&self) {
        let _ = self.handle.tx.send(Command::Ignore);
    }
    /// Small record publication only. The caller must first build its replacement host at an idle boundary.
    pub fn activate_prepared(&self) -> Result<Option<InstalledRelease>> {
        let mut shared = self.shared();
        // A running download may still have to be added to the prepared release.
        if shared.operations > 0
            || shared.view.phase != "readyToActivate"
            || shared.running.is_some()
        {
            return Ok(None);
        }
        let Some(prepared) = shared.prepared.as_ref() else {
            return Ok(None);
        };
        if prepared.rollback {
            self.handle
                .installation
                .rollback_prepared(&prepared.release)?;
        } else {
            self.handle.installation.activate(&prepared.release)?;
        }
        let release = prepared.release.clone();
        shared.prepared = None;
        shared.view.phase = "current".into();
        shared.view.active_release_id = Some(release.manifest.release_id.clone());
        shared.view.available_release_id = None;
        shared.view.active_withdrawn = false;
        shared.view.can_rollback = self.handle.installation.has_previous()?;
        shared.view.message = None;
        shared.view.dropped_resource_ids.clear();
        let _ = self.handle.tx.send(Command::Activated);
        Ok(Some(release))
    }
    pub fn prepared(&self) -> Option<InstalledRelease> {
        let shared = self.shared();
        if shared.operations > 0
            || shared.view.phase != "readyToActivate"
            || shared.running.is_some()
        {
            return None;
        }
        shared.prepared.as_ref().map(|p| p.release.clone())
    }
    pub fn active(&self) -> Result<Option<InstalledRelease>> {
        self.handle.installation.active()
    }
    /// Reads only the activation record, for callers that poll.
    pub fn active_release_id(&self) -> Result<Option<String>> {
        self.handle.installation.active_id()
    }
    pub fn resources_revision(&self) -> u64 {
        self.shared().revision
    }
}
/// Removes what killed downloads left behind, unless another program has the same root open. The
/// returned lock is shared by all of them. Without it nothing is removed, and downloads still work.
fn lock_staging(root: &Path) -> Option<File> {
    fs::create_dir_all(root).ok()?;
    let lock = File::create(root.join(".staging.lock")).ok()?;
    if lock.try_lock().is_ok() {
        for entry in fs::read_dir(root.join("staging"))
            .into_iter()
            .flatten()
            .flatten()
        {
            if entry.file_name().to_string_lossy().starts_with("download-") {
                let _ = fs::remove_dir_all(entry.path());
            }
        }
        lock.unlock().ok()?;
    }
    lock.lock_shared().ok()?;
    Some(lock)
}
struct Worker {
    /// Tells other programs that the staged downloads may be in use.
    _staging_lock: Option<File>,
    installation: Installation,
    channel_url: Option<String>,
    persistent: Persistent,
    shared: Arc<Mutex<Shared>>,
    /// Cancels the work in hand.
    cancelled: Arc<AtomicBool>,
    stopping: Arc<AtomicBool>,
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
        // Verifying installed files hashes them, so it happens here and not while polling.
        self.refresh(None);
        loop {
            let command = match rx.recv_timeout(Duration::from_secs(5)) {
                Ok(Command::Stop) | Err(RecvTimeoutError::Disconnected) => return,
                Ok(command) => command,
                Err(RecvTimeoutError::Timeout) => {
                    if !self.persistent.policy.should_check(now(), false) {
                        continue;
                    }
                    let mut shared = self.shared.lock().unwrap_or_else(|e| e.into_inner());
                    // A removal that was just accepted goes first.
                    match (!shared.busy).then(|| shared.begin_operation()).flatten() {
                        Some(cancelled) => Command::Run(Operation::Check, cancelled),
                        None => continue,
                    }
                }
            };
            // Queued work must not delay shutdown.
            if self.stopping.load(Ordering::Relaxed) {
                return;
            }
            self.update(|s| s.busy = true);
            self.cancelled = Arc::default();
            let mut operation = false;
            let mut changed = false;
            let mut answer = None;
            let result = match command {
                Command::Run(requested, cancelled) => {
                    operation = true;
                    self.cancelled = cancelled;
                    match requested {
                        Operation::Check => self.check(),
                        Operation::Install(confirmed) => self.install_listed(&confirmed),
                        Operation::Rollback => self.rollback(),
                    }
                }
                Command::Optional => {
                    changed = self.run_optional();
                    Ok(())
                }
                Command::Remove(id, active_ids, done) => {
                    changed = self.run_removal(&id, &active_ids);
                    answer = Some(done);
                    Ok(())
                }
                Command::Activated => {
                    self.update(|s| s.notices.clear());
                    Ok(())
                }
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
            // Stopping is not an outcome to record.
            if self.stopping.load(Ordering::Relaxed) {
                return;
            }
            if let Err(message) = result {
                // What the user cancelled is not a failing network, so it is not retried early.
                let message = if self.cancelled.load(Ordering::Relaxed) {
                    self.persistent.policy.postponed(now());
                    self.retry_after = None;
                    user_message(CANCELLED)
                } else {
                    self.persistent
                        .policy
                        .failed(now(), self.retry_after.take());
                    user_message(&message)
                };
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
            self.refresh(Some((operation, changed)));
            if let Some(done) = answer {
                let _ = done.send(());
            }
        }
    }
    /// Asks again after 1, 2 and 4 seconds while the server is briefly unavailable. No try starts
    /// later than 10 seconds after the first, so a slow timeout is not repeated.
    fn response(
        &mut self,
        url: &str,
        conditional: bool,
    ) -> Result<ureq::http::Response<ureq::Body>> {
        let start = Instant::now();
        for delay in [1, 2, 4] {
            self.retry_after = None;
            let (error, brief) = match self.request(url, conditional) {
                Ok(response) => return Ok(response),
                Err(failure) => failure,
            };
            let wait = Duration::from_secs(self.retry_after.unwrap_or(0).max(delay));
            if !brief || start.elapsed().saturating_add(wait) > Duration::from_secs(10) {
                return Err(error);
            }
            let resume = Instant::now() + wait;
            while Instant::now() < resume {
                self.check_cancelled()?;
                thread::sleep(Duration::from_millis(50));
            }
        }
        self.retry_after = None;
        self.request(url, conditional).map_err(|(error, _)| error)
    }
    /// One try. A failure also says whether it may pass within seconds.
    fn request(
        &mut self,
        url: &str,
        conditional: bool,
    ) -> std::result::Result<ureq::http::Response<ureq::Body>, (String, bool)> {
        let mut request = self.agent.get(url);
        if conditional {
            if let Some(etag) = &self.persistent.etag {
                request = request.header("If-None-Match", etag);
            } else if let Some(modified) = &self.persistent.last_modified {
                request = request.header("If-Modified-Since", modified);
            }
        }
        let response = request.call().map_err(|e| {
            let offline = matches!(e, ureq::Error::HostNotFound);
            (format!("{NETWORK}{e}"), !offline)
        })?;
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
            return Err((
                format!("Dictionary server HTTP {status}"),
                (502..=504).contains(&status),
            ));
        }
        Ok(response)
    }
    fn check(&mut self) -> Result<()> {
        let url = self.channel_url.clone().ok_or(NOT_CONFIGURED)?;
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
                .map_err(|e| format!("{NETWORK}{e}"))?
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
        let (wanted, list_problem) = self.wanted_ids();
        let result = if let Some(entry) = entry {
            let installed = active
                .as_ref()
                .filter(|r| r.manifest.release_id == entry.release_id);
            // The current release is offered again while something it should hold is damaged.
            if installed.is_some_and(|r| {
                self.installation
                    .missing(&r.manifest, &r.manifest.expected_ids(&wanted))
                    .is_empty()
            }) {
                self.update(|s| s.view.phase = "current".into());
                Ok(())
            } else if installed.is_none()
                && (self.installation.blocked()?.contains(&entry.release_id)
                    || !withdrawn
                        && self.persistent.policy.ignored_release_id.as_ref()
                            == Some(&entry.release_id))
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
                        .map_err(|e| format!("{NETWORK}{e}"))?;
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
                // Losing a wanted resource needs the user's confirmation.
                if active.is_none()
                    || self.persistent.policy.automatic_install && self.dropped_ids().is_empty()
                {
                    self.install(active.is_some())
                } else {
                    Ok(())
                }
            }
        } else {
            // Only a release that is still offered can need a newer program.
            let offered = channel
                .releases
                .iter()
                .any(|entry| !channel.withdrawn_release_ids.contains(&entry.release_id));
            let message = if offered {
                "没有兼容词库；请检查 App 更新"
            } else if withdrawn {
                "已安装的词库版本已被撤回，暂时没有可替换的版本"
            } else {
                "暂时没有可用的词库版本，请稍后重试"
            };
            self.update(|s| {
                s.view.phase = "incompatible".into();
                s.view.message = Some(message.into());
            });
            Ok(())
        };
        result?;
        if let Some(problem) = list_problem {
            let message = user_message(&problem);
            self.update(|s| {
                s.view.message.get_or_insert(message);
            });
        }
        self.persistent.channel = Some(body);
        self.persistent.policy.succeeded(now(), now() % 7201);
        self.save()
    }
    fn check_cancelled(&self) -> Result<()> {
        if self.cancelled.load(Ordering::Relaxed) || self.stopping.load(Ordering::Relaxed) {
            Err(CANCELLED.into())
        } else {
            Ok(())
        }
    }
    /// The wanted list, or what the installed release holds when there is no list. A list this
    /// version cannot read also carries what is installed, and says why.
    fn wanted_ids(&self) -> (BTreeSet<String>, Option<String>) {
        let installed = || match self.installation.active() {
            Ok(Some(active)) => self.installation.installed_optional_ids(&active),
            _ => BTreeSet::new(),
        };
        match self.installation.recorded_wanted() {
            Ok(Some(wanted)) => (wanted, None),
            Ok(None) => (installed(), None),
            Err(problem) => (installed(), Some(problem)),
        }
    }
    fn dropped_ids(&self) -> Vec<String> {
        let (Some(available), Ok(Some(active))) = (&self.available, self.installation.active())
        else {
            return Vec::new();
        };
        let has = |manifest: &ReleaseManifest, id: &String| {
            manifest.resources.iter().any(|r| &r.id == id)
        };
        self.wanted_ids()
            .0
            .into_iter()
            .filter(|id| has(&active.manifest, id) && !has(available, id))
            .collect()
    }
    fn optional_states(&self) -> Vec<OptionalResourceState> {
        let Ok(Some(active)) = self.installation.active() else {
            return Vec::new();
        };
        let manifest = &active.manifest;
        let required = manifest.required_ids();
        let wanted = self.wanted_ids().0;
        let mut auxiliary_position = 0;
        manifest
            .optional_resources()
            .map(|optional| {
                let own = manifest.closure([&optional.id]);
                let parts: Vec<_> = manifest
                    .resources
                    .iter()
                    .filter(|r| own.contains(&r.id) && !required.contains(&r.id))
                    .collect();
                let listed = wanted.contains(&optional.id);
                let present = parts
                    .iter()
                    .any(|r| active.path(r).symlink_metadata().is_ok());
                let intact = parts.iter().all(|r| {
                    active.intact(r).is_ok()
                        && crate::validation::validate_resource(&active, r).is_ok()
                });
                let (phase, message) = if intact && listed {
                    (OptionalPhase::Installed, None)
                } else if !intact && present {
                    (OptionalPhase::Failed, Some(DAMAGED_OPTIONAL.to_owned()))
                } else {
                    (OptionalPhase::NotDownloaded, None)
                };
                let mut state = OptionalResourceState {
                    id: optional.id.clone(),
                    kind: optional.kind.clone(),
                    byte_length: parts.iter().map(|r| r.byte_length).sum(),
                    phase,
                    removable: present || listed,
                    message,
                    name: Path::new(&optional.filename)
                        .file_stem()
                        .map(|stem| stem.to_string_lossy().into_owned())
                        .unwrap_or_else(|| optional.id.clone()),
                    record_count: None,
                    source: None,
                    downloaded_bytes: 0,
                    unavailable_reason: None,
                };
                if optional.kind == "auxiliary" {
                    auxiliary_position += 1;
                    match crate::validation::auxiliary_description(&active, optional) {
                        Ok(description) => {
                            state.name = description.display_name;
                            state.record_count = Some(description.record_counts.usable);
                            state.source = description.source;
                        }
                        Err(error) => {
                            eprintln!("Auxiliary table {}: {error}", optional.id);
                            // Numbered so that several unreadable rows stay distinguishable.
                            state.name = format!("未知辅助码表 {auxiliary_position}");
                            state.unavailable_reason = Some(INVALID_METADATA.to_owned());
                        }
                    }
                }
                state
            })
            .collect()
    }
    /// Rebuilds what the snapshot takes from disk. `finished` is the command this ends, as
    /// (was a check, install or rollback; changed the installed resources), so that both are
    /// published together.
    fn refresh(&self, finished: Option<(bool, bool)>) {
        let states = self.optional_states();
        let dropped = self.dropped_ids();
        let total = self.available.as_ref().map(|manifest| {
            let ids = manifest.expected_ids(&self.wanted_ids().0);
            total_bytes(&self.installation.missing(manifest, &ids))
        });
        self.update(|s| {
            s.view.resources_pending = false;
            s.view.optional_resources = states;
            s.view.dropped_resource_ids = dropped;
            if s.view.phase == "available" {
                if let Some(total) = total {
                    s.view.total_bytes = total;
                }
            }
            let Some((operation, changed)) = finished else {
                return;
            };
            s.running = None;
            s.revision += u64::from(changed);
            s.operations -= usize::from(operation);
            s.busy = false;
            if s.queued.is_empty() && s.operations == 0 {
                s.notices.retain(|_, notice| notice.message != BUSY_REMOVAL);
            }
        });
    }
    fn stage(&self) -> Result<PathBuf> {
        let stage = self
            .installation
            .root
            .join("staging")
            .join(format!("download-{}", std::process::id()));
        if stage.exists() {
            fs::remove_dir_all(&stage).map_err(|e| e.to_string())?;
        }
        fs::create_dir_all(&stage).map_err(|e| e.to_string())?;
        Ok(stage)
    }
    fn fetch(
        &mut self,
        resource: &Resource,
        stage: &Path,
        mut progress: impl FnMut(&Self, u64),
    ) -> Result<()> {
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
            let count = reader
                .read(&mut buffer)
                .map_err(|e| format!("{NETWORK}{e}"))?;
            if count == 0 {
                break;
            }
            size += count as u64;
            if size > resource.byte_length {
                return Err("Dictionary exceeds declared size".into());
            }
            file.write_all(&buffer[..count])
                .map_err(|e| e.to_string())?;
            progress(self, count as u64);
        }
        file.sync_all().map_err(|e| e.to_string())
    }
    fn validate_release(&self, release: &InstalledRelease) -> Result<()> {
        (self.validate)(release).map_err(|e| format!("{VALIDATION}{e}"))
    }
    /// A user's install, unless what it would drop has grown since they asked for it.
    fn install_listed(&mut self, confirmed: &BTreeSet<String>) -> Result<()> {
        if !self.dropped_ids().iter().all(|id| confirmed.contains(id)) {
            self.offer_again(Some(MORE_DROPPED.into()));
            return Ok(());
        }
        self.install(false)
    }
    /// Discards the prepared release, leaving the update available.
    fn offer_again(&self, message: Option<String>) {
        // The list of dropped resources is what the user confirms, so it changes with the phase.
        let dropped = self.dropped_ids();
        self.update(|s| {
            s.prepared = None;
            s.view.phase = "available".into();
            s.view.message = message;
            s.view.dropped_resource_ids = dropped;
        });
    }
    fn install(&mut self, automatic: bool) -> Result<()> {
        let manifest = self
            .available
            .clone()
            .ok_or("No compatible dictionary update available")?;
        let stage = self.stage()?;
        let ids = manifest.expected_ids(&self.wanted_ids().0);
        let missing = self.installation.missing(&manifest, &ids);
        let total = total_bytes(&missing);
        self.update(|s| {
            s.prepared = None;
            s.view.phase = "downloading".into();
            s.view.message = None;
            s.view.downloaded_bytes = 0;
            s.view.total_bytes = total;
        });
        let result = (|| {
            for resource in &missing {
                self.fetch(resource, &stage, |worker, count| {
                    worker.update(|s| s.view.downloaded_bytes += count)
                })?;
            }
            self.check_cancelled()?;
            let installed = self.installation.prepare(&stage, &manifest, &ids)?;
            self.validate_release(&installed)?;
            self.check_cancelled()?;
            self.update(|s| {
                s.prepared = Some(Prepared {
                    release: installed,
                    rollback: false,
                    automatic,
                });
                s.view.phase = "readyToActivate".into();
            });
            Ok(())
        })();
        let _ = fs::remove_dir_all(stage);
        result
    }
    /// True when this changed what is installed.
    fn run_optional(&mut self) -> bool {
        let id = {
            let mut shared = self.shared.lock().unwrap_or_else(|e| e.into_inner());
            let Some(id) = shared.queued.pop_front() else {
                return false;
            };
            shared.notices.remove(&id);
            shared.running = Some(Download {
                id: id.clone(),
                cancelled: self.cancelled.clone(),
                downloaded_bytes: 0,
            });
            id
        };
        let changed = match self.download_optional(&id) {
            Ok(changed) => changed,
            Err(error) => {
                // A cancelled download is not a failure of the resource.
                if !self.cancelled.load(Ordering::Relaxed) {
                    self.notice(&id, true, &error);
                }
                false
            }
        };
        if changed {
            self.extend_prepared(&id);
        }
        // A server delay asked of this job must not postpone the next update check.
        self.retry_after = None;
        changed
    }
    /// True when this changed what is installed.
    fn run_removal(&mut self, id: &str, active_ids: &BTreeSet<String>) -> bool {
        self.update(|s| {
            s.notices.remove(id);
        });
        self.remove_optional(id, active_ids)
            .unwrap_or_else(|error| {
                self.notice(id, false, &error);
                false
            })
    }
    fn notice(&self, id: &str, download_failed: bool, error: &str) {
        let message = user_message(error);
        self.update(|s| {
            s.notices.insert(
                id.to_owned(),
                Notice {
                    download_failed,
                    message,
                },
            );
        });
    }
    /// True when this changed what is installed.
    fn download_optional(&mut self, id: &str) -> Result<bool> {
        let active = self.installation.active()?.ok_or(NO_DICTIONARY)?;
        let manifest = &active.manifest;
        if !manifest.optional_resources().any(|r| r.id == id) {
            return Err(NOT_OPTIONAL.into());
        }
        let id = id.to_owned();
        let only = BTreeSet::from([id.clone()]);
        // Fails before any request when this version cannot read the list.
        let recorded = self.installation.recorded_wanted()?;
        let wanted = self.installation.wanted()?;
        let required = manifest.required_ids();
        let closure = manifest.closure([&id]);
        let own = |id: &String| -> BTreeSet<String> {
            manifest
                .closure([id])
                .difference(&required)
                .cloned()
                .collect()
        };
        if manifest
            .resources
            .iter()
            .filter(|r| r.id == id && r.kind == "auxiliary")
            .any(|r| crate::validation::auxiliary_description(&active, r).is_err())
        {
            return Err(INVALID_METADATA.into());
        }
        // Matching the checksum is not enough to call a resource installed.
        let usable = || {
            manifest
                .resources
                .iter()
                .filter(|r| own(&id).contains(&r.id))
                .all(|r| crate::validation::validate_resource(&active, r).is_ok())
        };
        let present = self.installation.missing(manifest, &closure).is_empty();
        if wanted.contains(&id) && present && usable() {
            if recorded.is_some_and(|list| list.contains(&id)) {
                return Ok(false);
            }
            // Without a list, installed files count as wanted only until something is recorded.
            self.installation.record_wanted(&only)?;
            return Ok(true);
        }
        if !self.installation.missing(manifest, &required).is_empty() {
            return Err(REQUIRED_DAMAGED.into());
        }
        // A file that has the right checksum and the wrong format is fetched again.
        if present && !usable() {
            self.installation.delete(&active, &own(&id))?;
        }
        // Another damaged resource must not block this one; it keeps its own state.
        let mut kept: BTreeSet<_> = wanted
            .iter()
            .filter(|other| self.installation.missing(manifest, &own(other)).is_empty())
            .cloned()
            .collect();
        kept.insert(id.clone());
        let ids = manifest.expected_ids(&kept);
        let stage = self.stage()?;
        let installed = (|| {
            for resource in self.installation.missing(manifest, &closure) {
                self.fetch(&resource, &stage, |worker, count| {
                    worker.update(|s| {
                        if let Some(download) = &mut s.running {
                            download.downloaded_bytes += count;
                        }
                    })
                })?;
            }
            self.check_cancelled()?;
            self.installation.prepare(&stage, manifest, &ids)
        })();
        let _ = fs::remove_dir_all(&stage);
        let installed = installed?;
        let new = own(&id);
        for resource in manifest.resources.iter().filter(|r| new.contains(&r.id)) {
            if let Err(error) = crate::validation::validate_resource(&installed, resource) {
                eprintln!("Dictionary update: {error}");
                self.installation.delete(&installed, &new)?;
                return Err(INVALID_OPTIONAL.into());
            }
        }
        // Files first, then the list.
        self.installation.record_wanted(&only)?;
        Ok(true)
    }
    fn remove_optional(&mut self, id: &str, active_ids: &BTreeSet<String>) -> Result<bool> {
        let active = self.installation.active()?.ok_or(NO_DICTIONARY)?;
        if !active.manifest.optional_resources().any(|r| r.id == id) {
            return Err(NOT_OPTIONAL.into());
        }
        if active.manifest.closure(active_ids).contains(id) {
            return Err(IN_USE.into());
        }
        if !self.installation.remove_optional(id)? {
            return Ok(false);
        }
        self.forget_prepared(&active, id)?;
        Ok(true)
    }
    /// A prepared update must not bring back a removed resource.
    fn forget_prepared(&self, active: &InstalledRelease, id: &str) -> Result<()> {
        let wanted = self.installation.wanted()?;
        let mut shared = self.shared.lock().unwrap_or_else(|e| e.into_inner());
        let Some(prepared) = shared.prepared.as_mut().filter(|p| !p.rollback) else {
            return Ok(());
        };
        let release = &mut prepared.release;
        let unused: BTreeSet<_> = release
            .manifest
            .closure([&id.to_owned()])
            .difference(&release.manifest.expected_ids(&wanted))
            .cloned()
            .collect();
        release.expected.retain(|id| !unused.contains(id));
        if release.manifest.release_id != active.manifest.release_id {
            // The removal is done; a copy that cannot be deleted is only logged.
            if let Err(error) = self.installation.delete(release, &unused) {
                eprintln!("Dictionary update: {error}");
            }
        }
        Ok(())
    }
    /// A prepared update must also hold what was downloaded after it was prepared.
    fn extend_prepared(&mut self, id: &str) {
        let (mut release, automatic) = {
            let shared = self.shared.lock().unwrap_or_else(|e| e.into_inner());
            match shared.prepared.as_ref().filter(|p| !p.rollback) {
                Some(p) => (p.release.clone(), p.automatic),
                None => return,
            }
        };
        // Whoever asked for this update never saw the new resource listed as dropped.
        let drops_download = !release.manifest.resources.iter().any(|r| r.id == id);
        if drops_download || automatic && !self.dropped_ids().is_empty() {
            self.offer_again(drops_download.then(|| MORE_DROPPED.to_owned()));
            return;
        }
        let result = (|| {
            let manifest = release.manifest.clone();
            if Some(&manifest.release_id) == self.installation.active_id()?.as_ref() {
                // A prepared repair shares the installed files, which now include the download.
                release.expected.extend(manifest.closure([&id.to_owned()]));
                return Ok(release);
            }
            let ids = manifest.expected_ids(&self.wanted_ids().0);
            let stage = self.stage()?;
            let updated = (|| {
                for resource in self.installation.missing(&manifest, &ids) {
                    self.fetch(&resource, &stage, |_, _| {})?;
                }
                let updated = self.installation.prepare(&stage, &manifest, &ids)?;
                self.validate_release(&updated)?;
                Ok::<_, String>(updated)
            })();
            let _ = fs::remove_dir_all(&stage);
            updated
        })();
        match result {
            Ok(release) => self.update(|s| {
                s.prepared = Some(Prepared {
                    release,
                    rollback: false,
                    automatic,
                })
            }),
            Err(error) => self.offer_again(Some(user_message(&error))),
        }
    }
    fn rollback(&mut self) -> Result<()> {
        let installed = self
            .installation
            .previous()?
            .ok_or("No previous dictionary version")?;
        installed.verify()?;
        self.validate_release(&installed)?;
        self.update(|s| {
            s.notices.clear();
            s.view.phase = "readyToActivate".into();
            s.prepared = Some(Prepared {
                release: installed,
                rollback: true,
                automatic: false,
            });
        });
        Ok(())
    }
}
fn total_bytes(resources: &[Resource]) -> u64 {
    resources.iter().map(|r| r.byte_length).sum()
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_full_disk_is_named_even_when_the_download_reports_it() {
        let code = if cfg!(windows) { 112 } else { 28 };
        let cause = std::io::Error::from_raw_os_error(code).to_string();
        for raw in [cause.clone(), format!("{NETWORK}io: {cause}")] {
            assert_eq!(user_message(&raw), "磁盘空间不足，请清理后重试");
        }
        let refused = format!("{NETWORK}io: Connection refused (os error 111)");
        assert_eq!(user_message(&refused), "网络连接失败，请检查网络后重试");
    }

    #[test]
    fn a_killed_download_is_removed_unless_another_program_may_be_using_it() {
        let root = std::env::temp_dir().join(format!("lingxi-staging-{}", std::process::id()));
        let staging = root.join("staging");
        let open = || DictionaryUpdater::open(root.clone(), None, |_| Ok(())).unwrap();
        let leave = |name: &str| {
            let folder = staging.join(name);
            fs::create_dir_all(&folder).unwrap();
            fs::write(folder.join("base.lx"), b"half").unwrap();
            folder
        };
        let killed = leave("download-1");
        let unrelated = leave("import-1");
        let first = open();
        assert!(!killed.exists());
        assert!(unrelated.exists());

        let in_use = leave("download-2");
        let second = open();
        assert!(in_use.exists());
        drop(first);
        drop(open());
        assert!(in_use.exists(), "the second program is still running");
        drop(second);
        drop(open());
        assert!(!in_use.exists());
        fs::remove_dir_all(root).unwrap();
    }
}
