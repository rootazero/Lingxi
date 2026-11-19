//! 词库运行时目录：已验证资源的不可变快照，加上导入 / 启用 / 禁用 / 隔离删除。
//!
//! 这一层只管理“哪些资源存在、哪些启用、当前 generation 是多少”。它不直接替换
//! `engine::Engine` 的 base；`Engine::reload_catalog` 负责把这里发现的不可变快照采纳到
//! 运行中的引擎。这里的 API 只承诺文件系统与快照的一致性，不承诺调用方已经完成运行时切换。

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use crate::distribution::OfficialProvenance;
use crate::manifest::{
    LEXICON_MANIFEST_FILE, LexiconId, LexiconManifest, MAX_MANIFEST_BYTES, ManifestError,
};
use crate::payload::{copy_lexicon, remove_dir_all_quiet, verify_payload};

pub use crate::payload::PayloadFingerprint;

/// 启用状态文件名（位于 catalog 根目录，隐藏文件）；每行一个词库 id。
///
/// 该文件是 *advisory* 状态：损坏、超限、不是普通文件时按“没有任何词库被启用”处理，
/// 而不是让整个 catalog 无法打开。真正的 I/O 故障仍然报错。
pub const ENABLED_STATE_FILE: &str = ".enabled";
/// 状态文件字节上限；超过即按空状态处理。
pub const MAX_STATE_BYTES: u64 = 64 * 1024;
/// payload 大小上限，`.lx` 与 `.tsv` 统一为 64 MiB（v1 兼容原 TSV 上限）。
pub const MAX_PAYLOAD_BYTES: u64 = 64 * 1024 * 1024;
/// 隔离区目录名；被移除的词库先 rename 到这里，不直接删除。
pub const TRASH_DIR_NAME: &str = ".trash";
const STAGING_PREFIX: &str = ".staging-";
const ENABLED_TEMP_PREFIX: &str = ".enabled-tmp-";
/// 单次扫描接受的词库目录上限，避免无界内存与上限不明的宿主压力。
pub const MAX_LEXICONS: usize = 256;

/// catalog 操作错误。清单数据错误原样透传。
#[derive(Debug, thiserror::Error)]
pub enum CatalogError {
    #[error(transparent)]
    Manifest(#[from] ManifestError),
    #[error("lexicon catalog I/O `{path}`: {source}")]
    Io {
        path: String,
        #[source]
        source: std::io::Error,
    },
    #[error("lexicon `{0}` is not installed")]
    UnknownId(String),
    #[error("lexicon `{0}` is already installed")]
    Duplicate(String),
    #[error("lexicon `{0}` is already enabled")]
    AlreadyEnabled(String),
    #[error("lexicon `{0}` is not enabled")]
    NotEnabled(String),
    #[error("source `{path}` is not a usable lexicon directory: {reason}")]
    InvalidSource { path: String, reason: &'static str },
    #[error("lexicon payload `{path}` is invalid: {reason}")]
    Payload { path: String, reason: String },
    #[error("invalid lexicon snapshot: {0}")]
    Snapshot(String),
    #[error("too many lexicons under `{path}` (limit {limit})")]
    TooMany { path: String, limit: usize },
}

pub(crate) fn io_error(path: impl AsRef<Path>) -> impl FnOnce(std::io::Error) -> CatalogError {
    let path = path.as_ref().display().to_string();
    move |source| CatalogError::Io { path, source }
}

/// 扫描时被拒绝的目录；只出现在 `discover` / `reload` 报告里，不进入快照。
#[derive(Debug)]
pub struct RejectedLexicon {
    pub path: PathBuf,
    pub error: CatalogError,
}

impl RejectedLexicon {
    pub fn reason(&self) -> String {
        self.error.to_string()
    }
}

/// 一次目录扫描的结果。
#[derive(Debug, Default)]
pub struct Discovery {
    pub manifests: Vec<LexiconManifest>,
    /// 与 `manifests` 一一对应、按 id 升序的 payload 指纹。
    pub fingerprints: Vec<PayloadFingerprint>,
    pub rejected: Vec<RejectedLexicon>,
}

/// 不可变的词库集合快照。generation 从 1 开始，每次目录变更 +1。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LexiconSnapshot {
    generation: u64,
    manifests: Vec<LexiconManifest>,
    /// 与 `manifests` 对齐的 payload 指纹；为空表示调用方没有提供指纹。
    fingerprints: Vec<PayloadFingerprint>,
    /// 与 `manifests` 对齐的显式 payload 路径；旧平面快照为空并沿用 root/id/file_name 推导。
    payload_paths: Vec<PathBuf>,
    official_provenance: BTreeMap<LexiconId, OfficialProvenance>,
    enabled_ids: Vec<LexiconId>,
}

impl LexiconSnapshot {
    /// 按 id 排序、拒绝重复；不在 manifests 里的 enabled id 会被丢弃。
    pub fn new(
        generation: u64,
        manifests: Vec<LexiconManifest>,
        enabled_ids: Vec<LexiconId>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        LexiconSnapshot::build(generation, manifests, enabled_ids, Vec::new(), Vec::new())
    }

    /// 带 payload 指纹的快照；`entries` 与 `fingerprints` 一一对应。
    pub fn with_payloads(
        generation: u64,
        entries: Vec<(LexiconManifest, PayloadFingerprint)>,
        enabled_ids: Vec<LexiconId>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        let (manifests, fingerprints): (Vec<_>, Vec<_>) = entries.into_iter().unzip();
        LexiconSnapshot::build(generation, manifests, enabled_ids, fingerprints, Vec::new())
    }

    /// 构造带显式 payload 路径的快照；路径必须已由分发 adapter 校验。
    pub fn with_payload_paths(
        generation: u64,
        entries: Vec<(LexiconManifest, PayloadFingerprint, PathBuf)>,
        enabled_ids: Vec<LexiconId>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        let (manifests, rest): (Vec<_>, Vec<_>) = entries
            .into_iter()
            .map(|(manifest, fingerprint, path)| ((manifest, fingerprint), path))
            .unzip();
        let (manifests, fingerprints): (Vec<_>, Vec<_>) = manifests.into_iter().unzip();
        LexiconSnapshot::build(generation, manifests, enabled_ids, fingerprints, rest)
    }

    fn build(
        generation: u64,
        mut manifests: Vec<LexiconManifest>,
        mut enabled_ids: Vec<LexiconId>,
        mut fingerprints: Vec<PayloadFingerprint>,
        mut payload_paths: Vec<PathBuf>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        if generation == 0 {
            return Err(CatalogError::Snapshot("generation must start at 1".into()));
        }
        if manifests.len() > MAX_LEXICONS {
            return Err(CatalogError::Snapshot("too many manifests".into()));
        }
        if !fingerprints.is_empty() && fingerprints.len() != manifests.len() {
            return Err(CatalogError::Snapshot(
                "payload fingerprint count mismatch".into(),
            ));
        }
        // 公开字段可以绕过解析器直接构造；快照是最后一道校验，不能信任字段。
        for manifest in &manifests {
            manifest.validate_for_snapshot()?;
        }
        if !payload_paths.is_empty() && payload_paths.len() != manifests.len() {
            return Err(CatalogError::Snapshot("payload path count mismatch".into()));
        }
        // Keep paths aligned while sorting manifests by stable ID.
        let paths_provided = !payload_paths.is_empty();
        let mut indexed: Vec<(LexiconManifest, Option<PayloadFingerprint>, Option<PathBuf>)> =
            manifests
                .drain(..)
                .zip(
                    fingerprints
                        .drain(..)
                        .map(Some)
                        .chain(std::iter::repeat(None)),
                )
                .zip(
                    payload_paths
                        .drain(..)
                        .map(Some)
                        .chain(std::iter::repeat(None)),
                )
                .map(|((manifest, fingerprint), path)| (manifest, fingerprint, path))
                .collect();
        indexed.sort_by(|left, right| left.0.id.cmp(&right.0.id));
        manifests = indexed
            .iter()
            .map(|(manifest, _, _)| manifest.clone())
            .collect();
        if manifests.windows(2).any(|pair| pair[0].id == pair[1].id) {
            return Err(CatalogError::Snapshot("duplicate lexicon id".into()));
        }
        fingerprints = indexed
            .iter()
            .filter_map(|(_, fingerprint, _)| *fingerprint)
            .collect();
        payload_paths = if paths_provided {
            indexed
                .into_iter()
                .map(|(_, _, path)| match path {
                    Some(path) => path,
                    None => unreachable!("payload path count checked"),
                })
                .collect()
        } else {
            Vec::new()
        };
        enabled_ids.sort();
        enabled_ids.dedup();
        enabled_ids.retain(|id| manifests.binary_search_by(|m| m.id.cmp(id)).is_ok());
        Ok(LexiconSnapshot {
            generation,
            manifests,
            fingerprints,
            payload_paths,
            official_provenance: BTreeMap::new(),
            enabled_ids,
        })
    }

    pub(crate) fn with_official_provenance(
        mut self,
        provenance: BTreeMap<LexiconId, OfficialProvenance>,
    ) -> Self {
        self.official_provenance = provenance;
        self
    }

    /// Release-level provenance for an adopted official resource; absent for flat or imported entries.
    pub fn official_provenance(&self, id: &LexiconId) -> Option<&OfficialProvenance> {
        self.official_provenance.get(id)
    }

    pub fn same_content(&self, other: &LexiconSnapshot) -> bool {
        self.manifests == other.manifests
            && self.fingerprints == other.fingerprints
            && self.payload_paths == other.payload_paths
            && self.official_provenance == other.official_provenance
            && self.enabled_ids == other.enabled_ids
    }

    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// 全部已安装词库，按 id 升序。
    pub fn list(&self) -> &[LexiconManifest] {
        &self.manifests
    }

    /// 与 `list()` 对齐的 payload 指纹；未提供指纹时为空。
    pub fn fingerprints(&self) -> &[PayloadFingerprint] {
        &self.fingerprints
    }

    /// 已启用词库，按 id 升序。
    pub fn enabled(&self) -> impl Iterator<Item = &LexiconManifest> + '_ {
        self.manifests
            .iter()
            .filter(|manifest| self.is_enabled(&manifest.id))
    }

    pub fn enabled_ids(&self) -> &[LexiconId] {
        &self.enabled_ids
    }

    pub fn is_enabled(&self, id: &LexiconId) -> bool {
        self.enabled_ids.binary_search(id).is_ok()
    }

    /// 某个词库的 payload 指纹；未提供指纹时返回 `None`。
    pub fn fingerprint(&self, id: &LexiconId) -> Option<PayloadFingerprint> {
        self.manifests
            .binary_search_by(|manifest| manifest.id.cmp(id))
            .ok()
            .and_then(|index| self.fingerprints.get(index).copied())
    }

    /// 显式 payload 路径；旧平面快照返回 `None`。
    pub fn payload_path(&self, id: &LexiconId) -> Option<&Path> {
        self.manifests
            .binary_search_by(|manifest| manifest.id.cmp(id))
            .ok()
            .and_then(|index| self.payload_paths.get(index))
            .map(PathBuf::as_path)
    }

    pub fn get(&self, id: &LexiconId) -> Option<&LexiconManifest> {
        self.manifests
            .binary_search_by(|manifest| manifest.id.cmp(id))
            .ok()
            .and_then(|index| self.manifests.get(index))
    }
}

/// 导入回执。`sha256_verified` 当前恒为 false：v1 只记录清单声明值，不计算哈希。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ImportReceipt {
    pub id: LexiconId,
    pub generation: u64,
    pub path: PathBuf,
    pub entry_count: u32,
    pub declared_sha256: Option<String>,
    pub sha256_verified: bool,
}

/// 移除回执：目录被 rename 到隔离区，可人工恢复。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemovalReceipt {
    pub id: LexiconId,
    pub generation: u64,
    pub quarantined_to: PathBuf,
}

/// reload 报告。`reload()` 会重建目录快照（manifest + payload 指纹 + 启用集合），
/// 但**永不**替换正在运行的 Engine：它只通过 `changed` / `engine_rebuild_required`
/// 告知宿主是否需要自己重建 Engine。
///
/// `changed` 表示快照内容（manifest 列表、payload 指纹、启用集合，忽略 generation）
/// 是否变化。无变化时 generation 保持不变，宿主无需重建 Engine。
#[derive(Debug)]
pub struct ReloadResult {
    pub generation: u64,
    pub installed: usize,
    pub enabled: usize,
    pub rejected: Vec<RejectedLexicon>,
    pub changed: bool,
    pub engine_rebuild_required: bool,
}

/// 词库目录。root 下每个 `<id>/` 子目录是一份词库资源。
pub struct LexiconCatalog {
    root: PathBuf,
    snapshot: Arc<LexiconSnapshot>,
}

impl LexiconCatalog {
    /// 打开（或首次创建）目录并产生 generation = 1 的快照。root 不存在时为空快照。
    pub fn new(root: impl Into<PathBuf>) -> Result<LexiconCatalog, CatalogError> {
        let root = root.into();
        let discovery = scan(&root)?;
        let enabled = read_enabled(&root)?;
        let entries = pair_entries(discovery.manifests, discovery.fingerprints)?;
        let snapshot = LexiconSnapshot::with_payloads(1, entries, enabled)?;
        Ok(LexiconCatalog {
            root,
            snapshot: Arc::new(snapshot),
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// 当前快照；调用方持有 `Arc` 期间不会被后续变更影响。
    pub fn snapshot(&self) -> Arc<LexiconSnapshot> {
        Arc::clone(&self.snapshot)
    }

    pub fn generation(&self) -> u64 {
        self.snapshot.generation()
    }

    /// 只读扫描，不改变快照与 generation。
    pub fn discover(&self) -> Result<Discovery, CatalogError> {
        scan(&self.root)
    }

    /// 导入一个词库目录：校验 manifest 与 payload，复制到临时目录后原子 rename。
    ///
    /// `id` 为 `Some` 时覆盖清单 id（仍受同一限制）。导入不会自动启用。
    /// 失败时不会留下目标目录或 staging 目录，快照与 generation 保持不变。
    pub fn import(
        &mut self,
        source_dir: &Path,
        id: Option<LexiconId>,
    ) -> Result<ImportReceipt, CatalogError> {
        ensure_real_dir(source_dir)?;
        let manifest = match id {
            Some(id) => read_manifest(source_dir)?.with_id(id)?,
            None => read_manifest(source_dir)?,
        };
        let source_data = manifest.data_path(source_dir);
        // 源侧初验：尽早给出可读错误，避免为坏源创建 staging。
        verify_payload(&manifest, &source_data)?;

        fs::create_dir_all(&self.root).map_err(io_error(&self.root))?;
        let final_dir = self.root.join(manifest.id.as_str());
        if path_exists(&final_dir)? {
            return Err(CatalogError::Duplicate(manifest.id.to_string()));
        }
        // staging 副本是最终提交的内容，必须再验一次，回执才与磁盘一致。
        let (staging, fingerprint) = self.stage(&manifest, &source_data)?;
        let mut entries = self.snapshot_entries();
        entries.push((manifest.clone(), fingerprint));
        let candidate = match self.candidate_entries(entries, self.snapshot.enabled_ids().to_vec())
        {
            Ok(candidate) => candidate,
            Err(error) => {
                remove_dir_all_quiet(&staging);
                return Err(error);
            }
        };
        if let Err(source) = fs::rename(&staging, &final_dir) {
            remove_dir_all_quiet(&staging);
            return Err(io_error(&final_dir)(source));
        }
        let generation = self.adopt(candidate);
        Ok(ImportReceipt {
            id: manifest.id,
            generation,
            path: final_dir,
            entry_count: manifest.entry_count,
            declared_sha256: manifest.sha256,
            sha256_verified: false,
        })
    }

    /// 启用已安装词库；状态落盘后重建快照，generation +1。
    ///
    /// 候选快照在写盘前构造，写盘失败时旧的快照与磁盘状态都保持不变。
    pub fn enable(&mut self, id: &LexiconId) -> Result<u64, CatalogError> {
        if self.snapshot.get(id).is_none() {
            return Err(CatalogError::UnknownId(id.to_string()));
        }
        if self.snapshot.is_enabled(id) {
            return Err(CatalogError::AlreadyEnabled(id.to_string()));
        }
        let mut ids: Vec<LexiconId> = self.snapshot.enabled_ids().to_vec();
        ids.push(id.clone());
        let candidate = self.candidate(self.snapshot.list().to_vec(), ids)?;
        self.write_enabled(candidate.enabled_ids())?;
        Ok(self.adopt(candidate))
    }

    /// 禁用；状态落盘后重建快照，generation +1。
    pub fn disable(&mut self, id: &LexiconId) -> Result<u64, CatalogError> {
        if self.snapshot.get(id).is_none() {
            return Err(CatalogError::UnknownId(id.to_string()));
        }
        if !self.snapshot.is_enabled(id) {
            return Err(CatalogError::NotEnabled(id.to_string()));
        }
        let ids: Vec<LexiconId> = self
            .snapshot
            .enabled_ids()
            .iter()
            .filter(|enabled| *enabled != id)
            .cloned()
            .collect();
        let candidate = self.candidate(self.snapshot.list().to_vec(), ids)?;
        self.write_enabled(candidate.enabled_ids())?;
        Ok(self.adopt(candidate))
    }

    /// 隔离删除：目录 rename 到 `.trash/`，不直接删数据。
    ///
    /// 只要 `<root>/<id>` 是真实目录（不是符号链接）就隔离，即使该目录在扫描时已被
    /// rejected——损坏的词库必须能被移除后重新导入。状态写盘失败时尽力把目录 rename
    /// 回原位；返回 `Err` 时快照不变。
    pub fn remove(&mut self, id: &LexiconId) -> Result<RemovalReceipt, CatalogError> {
        let dir = self.root.join(id.as_str());
        let on_disk = match fs::symlink_metadata(&dir) {
            Ok(meta) => meta.file_type().is_dir(),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
            Err(source) => return Err(io_error(&dir)(source)),
        };
        if !on_disk && self.snapshot.get(id).is_none() {
            return Err(CatalogError::UnknownId(id.to_string()));
        }
        let mut manifests = self.snapshot.list().to_vec();
        manifests.retain(|manifest| &manifest.id != id);
        let ids: Vec<LexiconId> = self
            .snapshot
            .enabled_ids()
            .iter()
            .filter(|enabled| *enabled != id)
            .cloned()
            .collect();
        let candidate = self.candidate(manifests, ids)?;

        let trash = self.root.join(TRASH_DIR_NAME);
        fs::create_dir_all(&trash).map_err(io_error(&trash))?;
        let target = unique_child(&trash, "", id.as_str())?;
        fs::rename(&dir, &target).map_err(io_error(&dir))?;
        if let Err(error) = self.write_enabled(candidate.enabled_ids()) {
            // 尽力回滚；回滚本身失败时只能报告原始错误，但快照仍是旧的。
            let _ = fs::rename(&target, &dir);
            return Err(error);
        }
        // 目录存在但在快照外（rejected）时内容没有变化，generation 不推进。
        let generation = if self.snapshot.same_content(&candidate) {
            self.snapshot.generation()
        } else {
            self.adopt(candidate)
        };
        Ok(RemovalReceipt {
            id: id.clone(),
            generation,
            quarantined_to: target,
        })
    }

    /// 重新扫描目录；只有内容变化时才推进 generation。
    ///
    /// 内容相等（忽略 generation）时保留旧快照与 generation，`changed` 为 false，
    /// 宿主据此跳过 Engine 重建。
    pub fn reload(&mut self) -> Result<ReloadResult, CatalogError> {
        let discovery = scan(&self.root)?;
        let enabled = read_enabled(&self.root)?;
        let entries = pair_entries(discovery.manifests, discovery.fingerprints)?;
        let candidate = self.candidate_entries(entries, enabled)?;
        let changed = !self.snapshot.same_content(&candidate);
        let installed = candidate.list().len();
        let enabled = candidate.enabled_ids().len();
        let generation = if changed {
            self.adopt(candidate)
        } else {
            self.snapshot.generation()
        };
        Ok(ReloadResult {
            generation,
            installed,
            enabled,
            rejected: discovery.rejected,
            changed,
            engine_rebuild_required: changed,
        })
    }

    /// 用当前快照 + generation +1 构造候选；不触碰磁盘。已安装词库的 payload 指纹
    /// 原样保留，因此 enable/disable 不会伪造“payload 变化”。
    fn candidate(
        &self,
        manifests: Vec<LexiconManifest>,
        enabled: Vec<LexiconId>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        self.candidate_entries(self.entries_for(manifests), enabled)
    }

    fn candidate_entries(
        &self,
        entries: Vec<(LexiconManifest, PayloadFingerprint)>,
        enabled: Vec<LexiconId>,
    ) -> Result<LexiconSnapshot, CatalogError> {
        let generation = self
            .snapshot
            .generation()
            .checked_add(1)
            .ok_or(CatalogError::Snapshot("generation overflow".into()))?;
        LexiconSnapshot::with_payloads(generation, entries, enabled)
    }

    /// 当前快照的全部 (manifest, 指纹) 对。
    fn snapshot_entries(&self) -> Vec<(LexiconManifest, PayloadFingerprint)> {
        self.entries_for(self.snapshot.list().to_vec())
    }

    /// 给定 manifest 列表，按 id 从当前快照取回指纹。
    fn entries_for(
        &self,
        manifests: Vec<LexiconManifest>,
    ) -> Vec<(LexiconManifest, PayloadFingerprint)> {
        manifests
            .into_iter()
            .map(|manifest| {
                let fingerprint = self.snapshot.fingerprint(&manifest.id).unwrap_or_default();
                (manifest, fingerprint)
            })
            .collect()
    }

    /// 安装候选快照并返回其 generation。
    fn adopt(&mut self, snapshot: LexiconSnapshot) -> u64 {
        let generation = snapshot.generation();
        self.snapshot = Arc::new(snapshot);
        generation
    }

    /// 把源词库复制到 staging 并校验**副本**，返回 staging 与副本指纹；不提交。
    fn stage(
        &self,
        manifest: &LexiconManifest,
        source_data: &Path,
    ) -> Result<(PathBuf, PayloadFingerprint), CatalogError> {
        let staging = unique_child(&self.root, STAGING_PREFIX, manifest.id.as_str())?;
        fs::create_dir(&staging).map_err(io_error(&staging))?;
        let staged = copy_lexicon(&staging, manifest, source_data)
            .and_then(|()| verify_payload(manifest, &manifest.data_path(&staging)));
        match staged {
            Ok(fingerprint) => Ok((staging, fingerprint)),
            Err(error) => {
                remove_dir_all_quiet(&staging);
                Err(error)
            }
        }
    }

    /// 原子替换状态文件；失败时清理临时文件，旧状态保持有效。
    ///
    /// 临时文件写完 `sync_all()` 后才 rename；rename 后尽力对 root 目录 `sync_all()`，
    /// 让目录项在支持的平台上落盘。目录 fsync 不受支持时忽略（不是数据库级持久化）。
    fn write_enabled(&self, ids: &[LexiconId]) -> Result<(), CatalogError> {
        let mut text = String::new();
        for id in ids {
            text.push_str(id.as_str());
            text.push('\n');
        }
        let temp = unique_child(&self.root, ENABLED_TEMP_PREFIX, "state")?;
        let written = fs::File::create(&temp).and_then(|mut file| {
            file.write_all(text.as_bytes())?;
            file.sync_all()
        });
        if let Err(source) = written {
            let _ = fs::remove_file(&temp);
            return Err(io_error(&temp)(source));
        }
        let target = self.root.join(ENABLED_STATE_FILE);
        if let Err(source) = fs::rename(&temp, &target) {
            let _ = fs::remove_file(&temp);
            return Err(io_error(&target)(source));
        }
        if let Ok(dir) = fs::File::open(&self.root) {
            let _ = dir.sync_all();
        }
        Ok(())
    }
}

/// 把 discover 的结果对齐成 `(manifest, 指纹)`；长度不匹配说明内部逻辑错误。
fn pair_entries(
    manifests: Vec<LexiconManifest>,
    fingerprints: Vec<PayloadFingerprint>,
) -> Result<Vec<(LexiconManifest, PayloadFingerprint)>, CatalogError> {
    if manifests.len() != fingerprints.len() {
        return Err(CatalogError::Snapshot(
            "discovery payload fingerprint count mismatch".into(),
        ));
    }
    Ok(manifests.into_iter().zip(fingerprints).collect())
}

fn ensure_real_dir(dir: &Path) -> Result<(), CatalogError> {
    let meta = fs::symlink_metadata(dir).map_err(io_error(dir))?;
    if !meta.file_type().is_dir() {
        return Err(CatalogError::InvalidSource {
            path: dir.display().to_string(),
            reason: "source must be a directory (symlinks are rejected)",
        });
    }
    Ok(())
}

fn read_manifest(dir: &Path) -> Result<LexiconManifest, CatalogError> {
    let path = dir.join(LEXICON_MANIFEST_FILE);
    let meta = fs::symlink_metadata(&path).map_err(io_error(&path))?;
    if !meta.file_type().is_file() {
        return Err(CatalogError::InvalidSource {
            path: path.display().to_string(),
            reason: "manifest.json must be a regular file",
        });
    }
    if meta.len() > MAX_MANIFEST_BYTES as u64 {
        return Err(CatalogError::Manifest(ManifestError::TooLarge {
            len: usize::try_from(meta.len()).unwrap_or(usize::MAX),
            limit: MAX_MANIFEST_BYTES,
        }));
    }
    let bytes = fs::read(&path).map_err(io_error(&path))?;
    let text =
        String::from_utf8(bytes).map_err(|_| CatalogError::Manifest(ManifestError::NotUtf8))?;
    Ok(LexiconManifest::parse(&text)?)
}

fn scan(root: &Path) -> Result<Discovery, CatalogError> {
    let mut discovery = Discovery::default();
    if !path_exists(root)? {
        return Ok(discovery);
    }
    let mut dirs = collect_dirs(root, &mut discovery)?;
    dirs.sort_by(|left, right| left.0.cmp(&right.0));
    // 超限时只保留前 MAX_LEXICONS 个，其余进入 rejected：目录再多也不能让 catalog 打不开。
    for (_, path) in dirs.split_off(dirs.len().min(MAX_LEXICONS)) {
        discovery.rejected.push(RejectedLexicon {
            path: path.clone(),
            error: CatalogError::TooMany {
                path: path.display().to_string(),
                limit: MAX_LEXICONS,
            },
        });
    }
    for (name, path) in dirs {
        match load_lexicon(&path, &name) {
            Ok((manifest, fingerprint)) => {
                discovery.manifests.push(manifest);
                discovery.fingerprints.push(fingerprint);
            }
            Err(error) => discovery.rejected.push(RejectedLexicon { path, error }),
        }
    }
    Ok(discovery)
}

/// 收集 root 下的候选词库目录（非隐藏、非符号链接），其余条目记录为 rejected。
fn collect_dirs(
    root: &Path,
    discovery: &mut Discovery,
) -> Result<Vec<(String, PathBuf)>, CatalogError> {
    let entries = fs::read_dir(root).map_err(io_error(root))?;
    let mut dirs: Vec<(String, PathBuf)> = Vec::new();
    for entry in entries {
        let entry = entry.map_err(io_error(root))?;
        let path = entry.path();
        let name = match entry.file_name().into_string() {
            Ok(name) => name,
            Err(_) => {
                discovery.rejected.push(RejectedLexicon {
                    path: path.clone(),
                    error: CatalogError::InvalidSource {
                        path: path.display().to_string(),
                        reason: "lexicon directory name is not valid UTF-8",
                    },
                });
                continue;
            }
        };
        let file_type = match entry.file_type() {
            Ok(file_type) => file_type,
            Err(source) => return Err(io_error(&path)(source)),
        };
        if file_type.is_symlink() {
            discovery.rejected.push(RejectedLexicon {
                path,
                error: CatalogError::InvalidSource {
                    path: name,
                    reason: "lexicon entries must not be symlinks",
                },
            });
            continue;
        }
        if file_type.is_dir() && !name.starts_with('.') {
            dirs.push((name, path));
        }
    }
    Ok(dirs)
}

fn load_lexicon(
    dir: &Path,
    dir_name: &str,
) -> Result<(LexiconManifest, PayloadFingerprint), CatalogError> {
    let manifest = read_manifest(dir)?;
    if manifest.id.as_str() != dir_name {
        return Err(CatalogError::InvalidSource {
            path: dir.display().to_string(),
            reason: "manifest id must match the directory name",
        });
    }
    let fingerprint = verify_payload(&manifest, &manifest.data_path(dir))?;
    Ok((manifest, fingerprint))
}

/// 读取 advisory 启用状态。缺失 / 非普通文件 / 超限 / 非 UTF-8 都按空状态处理；
/// 非法 id 行被忽略，避免用户数据错误永久锁死 catalog。真正的 I/O 故障仍然报错。
fn read_enabled(root: &Path) -> Result<Vec<LexiconId>, CatalogError> {
    let path = root.join(ENABLED_STATE_FILE);
    let meta = match fs::symlink_metadata(&path) {
        Ok(meta) => meta,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(source) => return Err(io_error(&path)(source)),
    };
    if !meta.file_type().is_file() || meta.len() > MAX_STATE_BYTES {
        return Ok(Vec::new());
    }
    let bytes = match fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(source) => return Err(io_error(&path)(source)),
    };
    let Ok(text) = String::from_utf8(bytes) else {
        return Ok(Vec::new());
    };
    let mut ids = BTreeSet::new();
    for line in text.lines() {
        let Ok(id) = LexiconId::parse(line.trim()) else {
            continue;
        };
        ids.insert(id);
        if ids.len() >= MAX_LEXICONS {
            break;
        }
    }
    Ok(ids.into_iter().collect())
}

/// `symlink_metadata` 版存在性判断：只有 `NotFound` 表示不存在，其它错误上抛。
fn path_exists(path: &Path) -> Result<bool, CatalogError> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(source) => Err(io_error(path)(source)),
    }
}

fn unique_child(dir: &Path, prefix: &str, stem: &str) -> Result<PathBuf, CatalogError> {
    for attempt in 0..1024u32 {
        let name = if attempt == 0 {
            format!("{prefix}{stem}")
        } else if prefix.is_empty() {
            format!("{stem}.{attempt}")
        } else {
            format!("{prefix}{stem}.{attempt}")
        };
        let candidate = dir.join(name);
        match fs::symlink_metadata(&candidate) {
            Ok(_) => continue,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(candidate);
            }
            Err(source) => return Err(io_error(&candidate)(source)),
        }
    }
    Err(CatalogError::Snapshot("no free quarantine name".into()))
}
