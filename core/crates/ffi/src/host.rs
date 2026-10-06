//! Task 2d：宿主生命周期与粗粒度 `process` / `persist` / `maintain` / `destroy`。
//!
//! 本模块是 Track A 唯一的**有状态** C ABI 入口：`lx_host_create` 建立一个不透明宿主
//! 句柄（[`LxHost`]），把 `Engine`、拥有型 [`FrameStore`] 与 FFI 层的分页/高亮状态
//! 打包进 `LxHostInner`（`Box` 分配，句柄即裸指针）。分页与高亮**只**存在于 FFI 层
//! （spec §3.9）；`Space` / `Select` 沿用引擎既有的绝对下标语义，`MoveSelection` /
//! `MovePage` 在 FFI 层换算后驱动同一路径。
//!
//! 约定（spec §3.6）：非 `OK` 返回**上一有效帧**；宿主只消费 `OK`。任何失败都不得
//! 部分修改状态，`out_frame` / `out_host` 只在成功时写入。
//!
//! 本 crate 平台无关：不读时钟、不起线程、不设 timer（`core/CLAUDE.md` §6）。`now_ms`
//! 仅作为 ABI 契约占位，引擎维护不读取它。

use core::ptr;
use core::slice;
use std::path::{Path, PathBuf};

use engine::{Base, Engine, EngineConfig, Error, Frame, InputScheme, KeyEvent, MaintainOutcome};
use learning::{FileLearner, LearnerConfig};

use crate::abi::{
    LX_ABI_VERSION, LxBytes, LxEvent, LxFrame, LxHostConfig, LxStatus,
};
use crate::decode::{DecodedEvent, decode_event};
use crate::frame::FrameStore;

/// 不透明宿主句柄。C 侧只持有其指针，看不到内部布局；由 [`lx_host_create`] 分配、
/// [`lx_host_destroy`] 释放。内部实际类型是私有的 `LxHostInner`。
pub struct LxHost {
    _private: [u8; 0],
}

/// 句柄背后的真实状态。`engine` 已通过 `Engine::with_learner` 持有可选的学习器，
/// 因此这里**不再**单独保存 learner 字段。
struct LxHostInner {
    engine: Engine,
    store: FrameStore,
    session_id: u64,
    generation: u64,
    window_start: u32,
    highlight: u32,
    page_size: u32,
}

impl LxHostInner {
    /// 把给定帧按 FFI 分页窗口裁剪后发布，返回新帧指针。
    ///
    /// 展示层状态（`window_start` / `highlight` / `generation`）逐次写入帧头；候选内容
    /// 来自同一份完整候选列表 `Engine::candidates(0, usize::MAX)`（绝对下标空间）上的
    /// `[start, end)` 切片，`has_more` 表示切片之后是否仍有候选。其余引擎字段（preedit /
    /// commit / truncated / persist_hint）原样保留。`window_start` 超出可用窗口时钳到
    /// `total.saturating_sub(page_size)`（空候选时为 0）。
    ///
    /// 完整候选列表**只物化一次**：`total` 与窗口都从同一份 `all` 派生，绝不在同一个
    /// `publish_frame` 内二次调用 `Engine::candidates`（`candidate_list` 每次重算全表，
    /// 是热路径上的重复候选生成）。
    fn publish_frame(&mut self, engine_frame: &Frame) -> *const LxFrame {
        let all = self.engine.candidates(0, usize::MAX);
        let total = all.len();
        let max_start = total.saturating_sub(self.page_size as usize);
        let start = (self.window_start as usize).min(max_start);
        self.window_start = start as u32;
        // `start <= max_start <= total` 且 `page_size >= 1` ⇒ `start <= end <= total`，切片安全。
        let end = start.saturating_add(self.page_size as usize).min(total);

        let mut frame = engine_frame.clone();
        frame.candidates = all[start..end].to_vec();
        frame.has_more = end < total;

        // 显式拆分字段借用：闭包只捕获 `&self.engine`，不冲突 `&mut self.store`。
        let engine = &self.engine;
        let store = &mut self.store;
        store.publish(
            &frame,
            self.session_id,
            self.generation,
            self.window_start,
            self.highlight,
            |text| engine.resolve(text).as_bytes().to_vec(),
        )
    }

    /// 取当前引擎状态（`Engine::frame`）并按分页窗口发布。
    fn publish(&mut self) -> *const LxFrame {
        let engine_frame = self.engine.frame();
        self.publish_frame(&engine_frame)
    }

    /// 候选总数（绝对下标空间）。
    fn candidate_total(&self) -> usize {
        self.engine.candidates(0, usize::MAX).len()
    }

    /// `MoveSelection`：把相对增量作用到 `highlight`（绝对下标 [0,total-1]）。
    ///
    /// 返回是否真的改变了展示层状态：`delta == 0`、越界钳制到边界、空候选均为
    /// `false`（此时 `highlight` / `window_start` 复位为 0）。命中变化时若新
    /// `highlight` 离开当前窗口，`window_start` 对齐到该 highlight 所在页并钳到
    /// `max_start`，保证 highlight 始终落在窗口内。
    fn move_selection(&mut self, delta: i16) -> bool {
        let total = self.candidate_total();
        if total == 0 {
            let changed = self.highlight != 0 || self.window_start != 0;
            self.highlight = 0;
            self.window_start = 0;
            return changed;
        }
        let max = (total - 1) as i64;
        let next = (i64::from(self.highlight) + i64::from(delta)).clamp(0, max) as u32;
        if next == self.highlight {
            return false;
        }
        self.highlight = next;

        let page = self.page_size as usize;
        let start = (self.highlight as usize / page) * page;
        let max_start = total.saturating_sub(page);
        self.window_start = start.min(max_start) as u32;
        true
    }

    /// `MovePage`：把相对页增量作用到 `window_start`，返回是否真的改变了窗口。
    ///
    /// `delta * page_size` 累加到 `window_start` 后钳到 [0, max_start]（max_start =
    /// `total.saturating_sub(page_size)`）；`delta == 0`、越界钳制到原值、空候选均返回
    /// `false`（空候选复位 nav 为 0）。窗口改变后若 `highlight` 落到新窗口之外，
    /// 则将其拉回 `window_start`（绝对下标）。
    fn move_page(&mut self, delta: i16) -> bool {
        let total = self.candidate_total();
        if total == 0 {
            let changed = self.window_start != 0 || self.highlight != 0;
            self.window_start = 0;
            self.highlight = 0;
            return changed;
        }
        let page = self.page_size as usize;
        let max_start = total.saturating_sub(page);
        let step = i64::from(self.page_size) * i64::from(delta);
        let next = (i64::from(self.window_start) + step).clamp(0, max_start as i64) as u32;
        if next == self.window_start {
            return false;
        }
        self.window_start = next;

        let start = self.window_start as usize;
        let end = start.saturating_add(page) as u64;
        let highlight = self.highlight as u64;
        if highlight < start as u64 || highlight >= end {
            self.highlight = self.window_start;
        }
        true
    }
}

/// 把 `LxBytes` 读成绝对路径。
///
/// - `len == 0` ⇒ `Ok(None)`（未提供）。
/// - 空指针、非 UTF-8、含 NUL、非绝对路径 ⇒ `Err`。
///
/// # Safety
/// `bytes.ptr` 非空时必须指向 `bytes.len` 个可读字节，且在本调用期间有效。
unsafe fn read_optional_path(bytes: LxBytes) -> Result<Option<PathBuf>, LxStatus> {
    if bytes.len == 0 {
        return Ok(None);
    }
    if bytes.ptr.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let raw = unsafe { slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
    let text = core::str::from_utf8(raw).map_err(|_| LxStatus::InvalidUtf8)?;
    if text.as_bytes().contains(&0) {
        return Err(LxStatus::InvalidArgument);
    }
    let path = Path::new(text);
    if !path.is_absolute() {
        return Err(LxStatus::InvalidArgument);
    }
    Ok(Some(path.to_path_buf()))
}

/// 读取并校验 `lx_host_config`（`size` / `version` / `page_size`）。
///
/// # Safety
/// `config` 非空时必须指向一个 `LxHostConfig`（至少 `size` 字段可读）。
unsafe fn read_config(config: *const LxHostConfig) -> Result<LxHostConfig, LxStatus> {
    if config.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // 先只读 declared size，避免从可能更短的缓冲区整块读取。
    let declared = unsafe { ptr::read_unaligned(config.cast::<u32>()) };
    if declared != core::mem::size_of::<LxHostConfig>() as u32 {
        return Err(LxStatus::InvalidArgument);
    }
    let cfg = unsafe { ptr::read_unaligned(config) };
    if cfg.version != LX_ABI_VERSION {
        return Err(LxStatus::InvalidArgument);
    }
    if !(1..=64).contains(&cfg.page_size) {
        return Err(LxStatus::InvalidArgument);
    }
    Ok(cfg)
}

/// `scheme` 编码（spec §3.4）：`0 = quanpin`、`1 = xiaohe`。
fn scheme_from(code: u32) -> Result<InputScheme, LxStatus> {
    match code {
        0 => Ok(InputScheme::QuanPin),
        1 => InputScheme::by_name("xiaohe").ok_or(LxStatus::Internal),
        _ => Err(LxStatus::InvalidArgument),
    }
}

/// `DecodedEvent` → 引擎 `KeyEvent`；导航与 `Reset` 由 FFI 层直接处理，返回 `None`。
fn key_event(event: DecodedEvent) -> Option<KeyEvent> {
    match event {
        DecodedEvent::Char { ch, .. } => Some(KeyEvent::Char(ch)),
        DecodedEvent::Backspace { .. } => Some(KeyEvent::Backspace),
        DecodedEvent::Space { .. } => Some(KeyEvent::Space),
        DecodedEvent::Enter { .. } => Some(KeyEvent::Enter),
        DecodedEvent::Select { index, .. } => u16::try_from(index).ok().map(KeyEvent::Select),
        DecodedEvent::Escape { .. } => Some(KeyEvent::Escape),
        DecodedEvent::MoveSelection { .. }
        | DecodedEvent::MovePage { .. }
        | DecodedEvent::Reset { .. } => None,
    }
}

/// 建立宿主。成功时写入 `*out_host`（唯一写入点）并返回 [`LxStatus::Ok`]。
///
/// `learn_dir` 为空 ⇒ 不启用 learner；否则用 [`FileLearner::open`] 建立学习器并交给
/// `Engine::with_learner`（引擎持有它，宿主不另存字段）。
///
/// # Safety
/// `config` 指向合法 `lx_host_config`；`out_host` 指向可写的 `*mut LxHost`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_create(
    config: *const LxHostConfig,
    out_host: *mut *mut LxHost,
) -> LxStatus {
    if out_host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let cfg = match unsafe { read_config(config) } {
        Ok(cfg) => cfg,
        Err(status) => return status,
    };
    let dict_path = match unsafe { read_optional_path(cfg.dict_path) } {
        Ok(Some(path)) => path,
        // 词库路径必填：空与非法同样视为参数错误。
        Ok(None) => return LxStatus::InvalidArgument,
        Err(status) => return status,
    };
    let learn_dir = match unsafe { read_optional_path(cfg.learn_dir) } {
        Ok(dir) => dir,
        Err(status) => return status,
    };
    let scheme = match scheme_from(cfg.scheme) {
        Ok(scheme) => scheme,
        Err(status) => return status,
    };

    let base = match Base::open(&dict_path) {
        Ok(base) => base,
        // 缺失/不可读的文件归为 NOT_FOUND；其余载入失败是内部错误。
        Err(Error::Io(_)) => return LxStatus::NotFound,
        Err(_) => return LxStatus::Internal,
    };
    let mut engine = Engine::new(base, EngineConfig::new(scheme));
    if let Some(dir) = learn_dir {
        engine = engine.with_learner(Box::new(FileLearner::open(&dir, LearnerConfig::default())));
    }

    let inner = LxHostInner {
        engine,
        store: FrameStore::new(),
        session_id: 0,
        generation: 0,
        window_start: 0,
        highlight: 0,
        page_size: cfg.page_size,
    };
    let raw = Box::into_raw(Box::new(inner)).cast::<LxHost>();
    unsafe { *out_host = raw };
    LxStatus::Ok
}

/// 处理一个事件，成功时把新帧指针写入 `*out_frame`。
///
/// `Reset` 走 `Engine::reset()` + `FrameStore::clear()`（清 `last_commit` 记忆并复位帧，
/// spec §3.8）；`Escape` 走普通 `KeyEvent::Escape`（保留记忆）。导航事件在 FFI 层换算
/// 分页/高亮后回显当前帧。非 `Ok` 时不写入 `*out_frame`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`event` 是合法 `lx_event`；
/// `out_frame` 指向可写的 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_process(
    host: *mut LxHost,
    event: *const LxEvent,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    if host.is_null() || out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    let decoded = match unsafe { decode_event(event) } {
        Ok(decoded) => decoded,
        Err(error) => return error.status(),
    };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };

    let frame = match decoded {
        DecodedEvent::Reset { .. } => {
            // 合成 / 末词 / 剩余按键任一非空即视为状态变化；只有变化才自增 generation。
            let changed = inner.engine.frame() != Frame::default()
                || inner.engine.last_commit().is_some()
                || !inner.engine.keys().is_empty();
            inner.engine.reset();
            inner.window_start = 0;
            inner.highlight = 0;
            if changed {
                inner.generation = inner.generation.wrapping_add(1);
            }
            // 复位帧仍带当前 generation / session_id（正常 OK 空帧）。
            let generation = inner.generation;
            let session_id = inner.session_id;
            inner.store.clear_with(session_id, generation, 0, 0)
        }
        DecodedEvent::MoveSelection { delta, .. } => {
            if inner.move_selection(delta) {
                inner.generation = inner.generation.wrapping_add(1);
            }
            inner.publish()
        }
        DecodedEvent::MovePage { delta, .. } => {
            if inner.move_page(delta) {
                inner.generation = inner.generation.wrapping_add(1);
            }
            inner.publish()
        }
        other => match key_event(other) {
            Some(key) => {
                // 引擎帧逐字节比较：真正变化才自增 generation。
                let before = inner.engine.frame();
                let engine_frame = inner.engine.handle(key);
                if before != engine_frame {
                    inner.generation = inner.generation.wrapping_add(1);
                }
                inner.publish_frame(&engine_frame)
            }
            // `Select` 下标超出 `u16` 表达：越界，状态不变，回显当前帧（不自增 generation）。
            None => inner.publish(),
        },
    };
    unsafe { *out_frame = frame };
    LxStatus::Ok
}

/// 落盘学习层。失败返回 [`LxStatus::Internal`]（内存表照旧、脏标记保留，spec §8.3）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁；可为 null（返回参数错误）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_persist(host: *mut LxHost) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    match inner.engine.persist() {
        Ok(()) => LxStatus::Ok,
        Err(_) => LxStatus::Internal,
    }
}

/// 空闲维护，成功时把新帧指针写入 `*out_frame`。`now_ms` 是 ABI 契约占位：引擎维护
/// 不读取时钟（本 crate 不读时钟）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁；`out_frame` 指向可写的 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_maintain(
    host: *mut LxHost,
    now_ms: u64,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    if host.is_null() || out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    // 记录契约参数：Track A 的维护不消费时间。
    let _ = now_ms;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let outcome = match inner.engine.maintain() {
        Ok(outcome) => outcome,
        Err(_) => return LxStatus::Internal,
    };
    // 只有真的合并了用户词快照（`Merged`）才算状态变化。
    if outcome == MaintainOutcome::Merged {
        inner.generation = inner.generation.wrapping_add(1);
    }
    let frame = inner.publish();
    unsafe { *out_frame = frame };
    LxStatus::Ok
}

/// 释放宿主。`host` 为 null 时是 no-op；调用后该指针不得再使用。
///
/// # Safety
/// `host` 必须是 [`lx_host_create`] 返回的指针，且此前未被销毁。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_destroy(host: *mut LxHost) {
    if host.is_null() {
        return;
    }
    drop(unsafe { Box::from_raw(host.cast::<LxHostInner>()) });
}
