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
//!
//! Task 2e：本模块的五个 `extern "C"` 入口全部经 [`ffi_guard`] 保护，Rust panic 绝不
//! 能穿过 C ABI；受控 panic 统一返回 [`LxStatus::Internal`] 且不改写任何 out 指针。

use core::ptr;
use core::slice;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

#[cfg(test)]
use engine::MaintainOutcome;
use engine::{Base, Candidate, Engine, EngineConfig, Error, Frame, InputScheme, KeyEvent};
use learning::{FileLearner, LearnerConfig};

use crate::abi::{
    LX_ABI_VERSION, LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame, LxHostConfig,
    LxSliceRequest, LxSliceResult, LxStatus, LxViewRequest,
};
use crate::decode::{DecodedEvent, decode_event, decode_slice_request, decode_view_request};
use crate::frame::FrameStore;
use crate::slice::SliceStore;

/// 串行化 `ffi_guard` 期间的 process-global panic hook swap。
///
/// pgm 约束（Track A）：同一 host handle 由宿主单条串行队列驱动，guard 调用不会重叠；
/// 该 Mutex 只是防御意外的重入，并确保「取旧 hook → 装 no-op hook → catch_unwind →
/// 恢复旧 hook」这一窗口内不会与其他 guard 交错。锁被 poison（此前持锁的 guard 内
/// panic——闭包体已被完整捕获，正常不会发生）时取回内部 guard，避免把已 containment 的
/// panic 升级成二次 panic/UB。
static PANIC_HOOK_SERIAL: Mutex<()> = Mutex::new(());

/// 精确 view 激活后（set_view 换 tuple、AI 安装重排）展示层可见的候选上限；与 Swift 侧
/// `CandidateLayoutEngine.maximumCandidateWindow` 及契约 §11.3 的 view_limit=45 一致。
const EXACT_VIEW_LIMIT: u32 = 45;

/// 统一 panic containment 边界（spec Task 2e）。
///
/// **每个** Track A `extern "C"` 入口都必须经此包装：Rust panic 绝不允许穿越 C ABI。
/// 受控 panic 一律映射为调用方给的兜底值（入口均为 `LxStatus::Internal`，`destroy` 为
/// `()`），且**不**把 panic payload 写入 `error_detail`、日志或磁盘——`Err(_)` 被丢弃，
/// 只保留「发生了内部错误」这一事实。`AssertUnwindSafe` 是刻意的：ABI 入口以裸指针
/// 访问宿主状态，无法在类型层证明 `UnwindSafe`，但 panic 后我们只向外返回状态码、
/// 绝不继续触碰那份可能已不一致的状态。
///
/// 除丢弃 payload 外，本函数还在 `catch_unwind` 期间**抑制默认 panic hook**：默认 hook
/// 会把 panic message 打到 stderr，而 message 可能内嵌原始用户输入/PII（spec §9.2）。
/// 这里临时 `take_hook()` 并安装一个**不读取 payload、不写任何诊断**的 no-op hook，
/// 无论 `f` 正常返回还是 panic 一律在退出前恢复原 hook。hook 是 process-global 的，
/// swap 只在 [`PANIC_HOOK_SERIAL`] 串行窗口内发生，符合 Track A「同一 handle 串行调用」
/// 约束。注意：需要 panic containment 的构建不得启用 `panic = "abort"`——abort 会直接
/// 终止进程，`catch_unwind` 无法兜底。
pub(crate) fn ffi_guard<F, R>(f: F, on_panic: R) -> R
where
    F: FnOnce() -> R,
    R: Copy,
{
    let _serial = match PANIC_HOOK_SERIAL.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    };

    // 安装不读取 payload 的 no-op hook；恢复放在捕获之后，Ok/Err 两条路径都恢复。
    let previous_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(|_| {}));
    let outcome = catch_unwind(AssertUnwindSafe(f));
    std::panic::set_hook(previous_hook);

    match outcome {
        Ok(value) => value,
        Err(_) => on_panic,
    }
}

/// 测试专用 panic 注入钩子（仅 `#[cfg(test)]`）。
///
/// 这些项**不是** C ABI：无 `#[no_mangle]`、非 `extern "C"`、cbindgen 的显式 export
/// 列表不含，且只在本 crate 的 `cfg(test)` 构建里存在。集成测试编译的是非 `cfg(test)`
/// 的 rlib，生产 `staticlib` 同理，因此测试入口不会泄漏到生产 ABI。
#[cfg(test)]
mod panic_hook {
    use std::cell::Cell;

    // 当前线程要注入 panic 的入口点编号；`0` 表示关闭。用线程局部避免并行测试串扰。
    thread_local! {
        static POINT: Cell<u8> = const { Cell::new(0) };
    }

    pub(super) const CREATE: u8 = 1;
    pub(super) const PROCESS: u8 = 2;
    pub(super) const PERSIST: u8 = 3;
    pub(super) const MAINTAIN: u8 = 4;
    pub(super) const DESTROY: u8 = 5;

    /// 在当前线程的下一次 `point` 入口注入 panic。
    pub(super) fn arm(point: u8) {
        POINT.with(|p| p.set(point));
    }

    /// 取消注入。
    pub(super) fn disarm() {
        POINT.with(|p| p.set(0));
    }

    /// 若当前入口点被武装则 panic；该 panic 由入口的 [`super::ffi_guard`] 在边界内捕获。
    pub(super) fn hit(point: u8) {
        if POINT.with(Cell::get) == point {
            panic!("ffi test panic injection");
        }
    }
}

/// 不透明宿主句柄。C 侧只持有其指针，看不到内部布局；由 [`lx_host_create`] 分配、
/// [`lx_host_destroy`] 释放。内部实际类型是私有的 `LxHostInner`。
pub struct LxHost {
    _private: [u8; 0],
}

/// 句柄背后的真实状态。`engine` 已通过 `Engine::with_learner` 持有可选的学习器，
/// 因此这里**不再**单独保存 learner 字段。
pub(crate) struct LxHostInner {
    engine: Engine,
    l2_input: Option<l2::L2Input>,
    l2_overlay: Option<crate::ai_wire::l2_overlay::L2OverlayView>,
    store: FrameStore,
    session_id: u64,
    generation: u64,
    window_start: u32,
    highlight: u32,
    page_size: u32,
    /// 精确 view 的有效展示窗宽：0 表示未激活（按 `min(page_size, 45)`）；精确 view
    /// 激活后为 45，直到组成归零（Escape / Reset / 输入后按键为空）才复位为 0。
    view_limit: u32,
    /// 最近输入产生的组成展示字段，不保存候选 ID 或 commit。
    /// persist 不改组成；maintain 在组成非空时 Deferred，故导航可直接复用。
    preedit: Vec<engine::PreeditSegment>,
    truncated: bool,
    /// 完整候选快照；只在当前 engine 稳定段内复用。
    cached_candidate_snapshot: Option<Vec<Candidate>>,
    /// Task 4 切片查询独立 store；拥有切片文本与 `LxSliceResult`，下一次同 handle
    /// 调用开始前借用终止。
    slicestore: SliceStore,
    /// Task 4 切片 4a：AI host 状态（runtime + owned batch store）。同 handle 任何调用
    /// 开始时由 [`clear_ai_borrow`] 调用 [`crate::ai_host::AiHostState::invalidate`]；
    /// destroy 通过 `Box::from_raw` 统一 drop。
    pub(crate) ai: crate::ai_host::AiHostState,
    /// Task 4 切片 4c：已安装 AI 排序时 display 下标 → base（Engine）下标；`None` 为恒等。
    /// 与候选快照同生命周期，`invalidate_candidates` 一并清除。
    display_to_base: Option<Vec<u32>>,
    /// Task36：完整 mixed display cache cannot be interpreted through legacy base mapping.
    mixed_v2_active: bool,
    /// Task36：single host-side authorization slot for setView → UserNavigate.
    pending_navigation: Option<mixed_navigation::PendingNavigation>,
    /// Task3 non-public trusted display target table; stable IDs never equal tokens.
    trusted_targets: Vec<TrustedTarget>,
    #[cfg(test)]
    maintain_override: Option<Result<MaintainOutcome, LxStatus>>,
    #[cfg(test)]
    candidate_override: Option<Vec<Candidate>>,
    #[cfg(test)]
    candidate_materialization_count: usize,
}

mod l2;
mod mixed_navigation;
mod selection;
pub(crate) use selection::PreparedV2View;
use selection::{TrustedTarget, TrustedTargetKind};

impl LxHostInner {
    /// 丢弃当前候选快照。调用任何会触碰 engine / learner 的 mutator 前必须执行。
    /// 同时推进 host 所有的完整候选集身份（Task 4 切片 4b）。
    fn invalidate_candidates(&mut self) {
        self.invalidate_l2();
        self.cached_candidate_snapshot = None;
        // 同步丢弃上次切片查询的内部状态，避免旧 `*const LxSliceResult` 与新候选
        // 表的 generation 不一致；下一次 query 会按全量重填。
        self.slicestore.clear();
        self.ai.bump_candidate_revision();
        self.display_to_base = None;
        self.mixed_v2_active = false;
        self.pending_navigation = None;
        self.trusted_targets.clear();
    }

    /// 当前 host generation（旧 `LxFrame.generation` 的来源）。
    pub(crate) fn frame_generation(&self) -> u64 {
        self.generation
    }

    pub(crate) fn remaining_key_span(&self) -> u16 {
        u16::try_from(self.engine.keys().len()).unwrap_or(u16::MAX)
    }

    /// 是否已安装 AI 排序或完整 mixed publication。
    pub(crate) fn has_installed_order(&self) -> bool {
        self.mixed_v2_active || self.display_to_base.is_some()
    }

    pub(crate) fn mixed_v2_active(&self) -> bool {
        self.mixed_v2_active
    }

    /// 安装前置：完整候选表已物化、条数与 order 一致且尚未安装。
    pub(crate) fn install_ready(&mut self, count: usize) -> Result<bool, LxStatus> {
        self.ensure_candidates()?;
        let total = self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
        Ok(total == count && self.display_to_base.is_none())
    }

    /// 原子安装 display 顺序：快照按 display 重排，tuple 置 (0,0)、精确 view 窗宽 45
    /// （与 set_view 精确 view 同值）；不推进 generation（receipt 即当前 generation）。
    pub(crate) fn install_display_order(&mut self, bases: Vec<u32>) -> Result<(), LxStatus> {
        let all = self
            .cached_candidate_snapshot
            .as_ref()
            .ok_or(LxStatus::Internal)?;
        let reordered = bases
            .iter()
            .map(|base| all.get(*base as usize).cloned())
            .collect::<Option<Vec<_>>>()
            .ok_or(LxStatus::Internal)?;
        self.cached_candidate_snapshot = Some(reordered);
        self.display_to_base = Some(bases);
        self.slicestore.clear();
        self.window_start = 0;
        self.highlight = 0;
        self.view_limit = EXACT_VIEW_LIMIT;
        Ok(())
    }

    /// 发布失败终态撤销 host 安装视图；不触碰 Engine、已选片段或 preedit。
    /// 无已安装排序时保持当前用户导航与 generation 不变。
    pub(crate) fn discard_installed_order(&mut self) {
        if !self.has_installed_order() {
            return;
        }
        self.invalidate_candidates();
        self.generation = self.generation.wrapping_add(1);
        self.window_start = 0;
        self.highlight = 0;
    }

    /// Engine 正常键处理并发布帧；返回帧与 owned commit（Track A 与 4d ContinuationAccept
    /// 共用同一路径，保证 Select/Learner 语义一致）。
    fn handle_key(
        &mut self,
        key: KeyEvent,
        is_escape: bool,
    ) -> Result<(*const LxFrame, Option<String>), LxStatus> {
        let keys_before = self.engine.keys().to_vec();
        let segments_before = self.engine.segment_count();
        self.invalidate_candidates();
        self.generation = self.generation.wrapping_add(1);
        let engine_frame = self.engine.handle(key);
        self.preedit.clone_from(&engine_frame.preedit);
        self.truncated = engine_frame.truncated;
        if is_escape
            || keys_before != self.engine.keys()
            || segments_before != self.engine.segment_count()
        {
            self.window_start = 0;
            self.highlight = 0;
        }
        // 组成归零才退出精确 view；组成变化但非空时保留有效窗宽。
        if is_escape || self.engine.keys().is_empty() {
            self.view_limit = 0;
        }
        let frame = self.publish_frame(&engine_frame, self.window_limit())?;
        Ok((frame, engine_frame.commit))
    }

    /// 4d 选择前的非消费闸门：base 下标处仍是 anchor 绑定的候选（文本与 key_span）。
    pub(crate) fn base_candidate_matches(
        &mut self,
        base: u32,
        text: &str,
        key_span: u32,
    ) -> Result<bool, LxStatus> {
        self.ensure_candidates()?;
        let display = if self.mixed_v2_active {
            self.trusted_targets.iter().position(|target| {
                matches!(target.target, TrustedTargetKind::L1(candidate) if candidate == base)
            })
        } else {
            match &self.display_to_base {
                Some(bases) => bases.iter().position(|b| *b == base),
                None => Some(base as usize),
            }
        };
        let Some(all) = self.cached_candidate_snapshot.as_ref() else {
            return Err(LxStatus::Internal);
        };
        Ok(display
            .and_then(|index| all.get(index))
            .is_some_and(|candidate| {
                u32::from(candidate.key_span) == key_span
                    && self.engine.resolve(&candidate.text) == text
            }))
    }

    /// 4d：以 Engine base 下标做一次正常 Select（含 Learner），返回 owned 实际 commit。
    pub(crate) fn select_base(&mut self, base: u32) -> Result<Option<String>, LxStatus> {
        self.ensure_candidates()?;
        if self.mixed_v2_active
            && !self.trusted_targets.iter().any(|target| {
                matches!(target.target, TrustedTargetKind::L1(candidate) if candidate == base)
            })
        {
            return Err(LxStatus::StaleResult);
        }
        let total = self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
        if !self.mixed_v2_active && (base as usize) >= total {
            return Err(LxStatus::InvalidArgument);
        }
        self.handle_key(KeyEvent::Select(base), false)
            .map(|(_, commit)| commit)
    }

    /// 测试钩子：丢弃缓存并让下一次物化返回给定候选（构造 Engine 与快照分歧）。
    #[cfg(test)]
    pub(crate) fn override_candidates_for_test(&mut self, items: Vec<Candidate>) {
        self.invalidate_candidates();
        self.candidate_override = Some(items);
    }

    /// display 下标 → Engine base 下标；未安装为恒等。
    fn base_index(&self, display: u32) -> u32 {
        self.display_to_base
            .as_ref()
            .and_then(|bases| bases.get(display as usize).copied())
            .unwrap_or(display)
    }

    /// Task 4 切片 4b：Debounce wake 后以分离借用构造 CandidateChanged；完整候选表复用
    /// 已物化缓存，preedit 用已缓存的 owned 副本，不重算、不改 Engine。
    pub(crate) fn wake_change(&mut self, revision: u64) -> Result<ai::CandidateChanged, LxStatus> {
        self.ensure_candidates()?;
        let candidates = self
            .cached_candidate_snapshot
            .as_deref()
            .ok_or(LxStatus::Internal)?;
        let engine = &self.engine;
        crate::ai_host::wake::build_change(
            &self.preedit,
            candidates,
            |text| engine.resolve(text),
            revision,
            self.ai.stable_ids_mut(),
        )
    }

    /// 惰性物化完整候选表；同一稳定段内后续查询只复用这一份快照。
    fn ensure_candidates(&mut self) -> Result<(), LxStatus> {
        if self.cached_candidate_snapshot.is_none() {
            #[cfg(test)]
            let candidates = self
                .candidate_override
                .take()
                .unwrap_or_else(|| self.engine.candidates(0, usize::MAX));
            #[cfg(not(test))]
            let candidates = self.engine.candidates(0, usize::MAX);
            self.cached_candidate_snapshot = Some(candidates);
            #[cfg(test)]
            {
                self.candidate_materialization_count =
                    self.candidate_materialization_count.saturating_add(1);
            }
        }
        if self
            .cached_candidate_snapshot
            .as_ref()
            .is_some_and(|items| u32::try_from(items.len()).is_err())
        {
            return Err(LxStatus::Internal);
        }
        Ok(())
    }

    /// 当前有效展示窗宽：精确 view 激活时 45，否则 `min(page_size, 45)`。
    fn window_limit(&self) -> u32 {
        self.view_limit.max(self.page_size.min(45))
    }

    /// 取当前合法高亮，用于把 Space 映射成绝对 Select。
    fn current_selection(&mut self) -> Result<Option<u32>, LxStatus> {
        self.ensure_candidates()?;
        let Some(items) = self.cached_candidate_snapshot.as_ref() else {
            return Ok(None);
        };
        let total = items.len();
        if total == 0 || (self.highlight as usize) >= total {
            return Ok(None);
        }
        let limit = self.window_limit() as usize;
        let start = self.window_start as usize;
        let end = start.saturating_add(limit).min(total);
        if start <= self.highlight as usize && (self.highlight as usize) < end {
            Ok(Some(self.highlight))
        } else {
            Ok(None)
        }
    }

    /// 把给定帧按 FFI 分页窗口裁剪后发布，返回新帧指针。
    ///
    /// 展示层状态（`window_start` / `highlight` / `generation`）逐次写入帧头；候选内容
    /// 来自同一份完整候选列表 `Engine::candidates(0, usize::MAX)`（绝对下标空间）上的
    /// `[start, end)` 切片，`has_more` 表示切片之后是否仍有候选。其余引擎字段（preedit /
    /// commit / truncated / persist_hint）原样保留。非空候选时只把旧 publication 的
    /// `window_start` 钳到 `total - 1`；合法尾部起点不因当前展示窗口大小被拉回。
    ///
    /// 完整候选列表**只物化一次**：`total` 与窗口都从同一份 `all` 派生，绝不在同一个
    /// `publish_frame` 内二次调用 `Engine::candidates`（`candidate_list` 每次重算全表，
    /// 是热路径上的重复候选生成）。
    fn publish_frame(
        &mut self,
        engine_frame: &Frame,
        window_limit: u32,
    ) -> Result<*const LxFrame, LxStatus> {
        if window_limit == 0 {
            return Err(LxStatus::InvalidArgument);
        }
        self.ensure_candidates()?;
        let Some(all) = self.cached_candidate_snapshot.as_ref() else {
            return Err(LxStatus::Internal);
        };
        let total = all.len();
        u32::try_from(total).map_err(|_| LxStatus::Internal)?;
        let limit = window_limit as usize;
        let max_start = total.saturating_sub(1);
        let start = (self.window_start as usize).min(max_start);
        self.window_start = u32::try_from(start).map_err(|_| LxStatus::Internal)?;
        if total == 0 {
            self.window_start = 0;
            self.highlight = 0;
        }
        let end = start.saturating_add(limit).min(total);
        if total != 0
            && ((self.highlight as usize) < start
                || (self.highlight as usize) >= end
                || (self.highlight as usize) >= total)
        {
            self.highlight = self.window_start;
        }

        let mut frame = engine_frame.clone();
        frame.candidates = all[start..end].to_vec();
        frame.has_more = end < total;
        let engine = &self.engine;
        let store = &mut self.store;
        Ok(store.publish(
            &frame,
            self.session_id,
            self.generation,
            self.window_start,
            self.highlight,
            |text| engine.resolve(text).as_bytes().to_vec(),
        ))
    }

    /// 取当前引擎状态并发布纯展示帧；导航、维护与 refresh 不携带 commit。
    fn publish(&mut self) -> Result<*const LxFrame, LxStatus> {
        let engine_frame = Frame {
            preedit: self.preedit.clone(),
            truncated: self.truncated,
            persist_hint: self.engine.persist_hint(),
            ..Frame::default()
        };
        self.publish_frame(&engine_frame, self.window_limit())
    }

    /// `MoveSelection`：把相对增量作用到 `highlight`（绝对下标 [0,total-1]）。
    fn move_selection(&mut self, delta: i16) -> Result<bool, LxStatus> {
        self.ensure_candidates()?;
        let total = self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
        if total == 0 {
            let changed = self.highlight != 0 || self.window_start != 0;
            self.highlight = 0;
            self.window_start = 0;
            return Ok(changed);
        }
        let before = (self.window_start, self.highlight);
        let max = i64::try_from(total - 1).map_err(|_| LxStatus::Internal)?;
        self.highlight = (i64::from(self.highlight) + i64::from(delta)).clamp(0, max) as u32;

        let limit = self.window_limit();
        self.window_start = self.window_start.min(max as u32);
        // 窗内逐项移动保持 exact start；仅离开实际窗口时做最小滚动，不按页对齐。
        if self.highlight < self.window_start {
            self.window_start = self.highlight;
        } else if self.highlight - self.window_start >= limit {
            self.window_start = self.highlight - (limit - 1);
        }
        Ok(before != (self.window_start, self.highlight))
    }

    /// `MovePage`：把相对页增量作用到 `window_start`。
    fn move_page(&mut self, delta: i16) -> Result<bool, LxStatus> {
        self.ensure_candidates()?;
        let total = self.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
        if total == 0 {
            let changed = self.window_start != 0 || self.highlight != 0;
            self.window_start = 0;
            self.highlight = 0;
            return Ok(changed);
        }
        let before = (self.window_start, self.highlight);
        let max_start = i64::try_from(total - 1).map_err(|_| LxStatus::Internal)?;
        let step = i64::from(self.page_size) * i64::from(delta);
        // 页步长仍是配置值；合法尾部起点不因不足一页而回拉到 total-page。
        let start = i64::from(self.window_start).min(max_start);
        self.window_start = (start + step).clamp(0, max_start) as u32;

        let start = self.window_start as usize;
        let end = start
            .saturating_add(self.window_limit() as usize)
            .min(total);
        let highlight = self.highlight as usize;
        if highlight < start || highlight >= end {
            self.highlight = self.window_start;
        }
        Ok(before != (self.window_start, self.highlight))
    }
}

pub(crate) unsafe fn clear_slice_borrow(host: *mut LxHost) {
    if !host.is_null() {
        unsafe {
            (&mut *host.cast::<LxHostInner>()).slicestore.clear();
        }
    }
}

/// Task 4 切片 4a：终止上次的 AI borrowed batch。与 [`clear_slice_borrow`] 同位；在
/// Track A 五个 C ABI 入口（process / query / set_view / persist / maintain）及 AI
/// 三入口开头调用，使旧 `*const LxAiBatch` 借用在下一次进入前失效。
///
/// # Safety
/// `host` 由 `lx_host_create` 返回且未 `lx_host_destroy`（可为 null，函数 no-op）。
pub(crate) unsafe fn clear_ai_borrow(host: *mut LxHost) {
    if !host.is_null() {
        // SAFETY: host 合法且 non-null；cast 对齐（`Box<LxHostInner>` 的 alignment 即
        // LxHostInner 的 alignment，LxHost 是 zero-sized 占位）。
        unsafe {
            (&mut *host.cast::<LxHostInner>()).ai.invalidate();
        }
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

/// v1 `LxHostConfig` 视图（48 字节）：尾部没有 `jianpin_enabled`。
///
/// 只在 `size == 48` 时使用；**不得**把 48 字节的指针直接当 v2 读取尾部字段（会越界）。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
struct LxHostConfigV1 {
    size: u32,
    version: u32,
    dict_path: LxBytes,
    learn_dir: LxBytes,
    page_size: u32,
    scheme: u32,
}

const V1_SIZE: u32 = core::mem::size_of::<LxHostConfigV1>() as u32;
const V2_SIZE: u32 = core::mem::size_of::<LxHostConfig>() as u32;

// 布局冻结：v1 = 48、v2 = 56（`jianpin_enabled` 在偏移 48）。
const _: () = assert!(V1_SIZE == 48);
const _: () = assert!(V2_SIZE == 56);

/// 读取并校验 `lx_host_config`（`size` / `version` / `page_size` / `jianpin_enabled`）。
///
/// 版本化读取（settings UI Task 4，2026-10-18）：先只读偏移 0 的 `size`，再按**声明长度**
/// 选择视图：
/// - `size == 48` 读取 [`LxHostConfigV1`]（尾部没有 `jianpin_enabled`），要求
///   `version == LX_ABI_VERSION`；`jianpin_enabled` 取旧宿主语义 1（简拼开）。
/// - `size == 56` 读取公开 [`LxHostConfig`]，要求 `version == LX_HOST_CONFIG_VERSION`，
///   并校验偏移 48 的 `jianpin_enabled` 只取 0 / 1。
/// - 其余 `size`，或 `size` / `version` 不匹配 ⇒ `Err(InvalidArgument)`。
///
/// 任何路径都只按声明 `size` 读取，绝不读边界外内存；`size` 是调用方声明，本函数不据此
/// 推断缓冲区真实长度（调用方仍须保证可读）。
///
/// 返回值只是 Rust 侧的解码载体，**不是**归一化的 v2 视图：`size` / `version` 原样保留
/// 调用方声明的值（v1 返回 `48` / `LX_ABI_VERSION`），唯一被补齐的是 v1 缺失的
/// `jianpin_enabled = 1`。下游不得把返回值当作 56 字节的 v2 布局回写缓冲区，也不得越过
/// 声明 `size` 推断缓冲区真实长度。
///
/// # Safety
/// `config` 非空时必须指向一个 `LxHostConfig`（至少 `size` 字段可读）。
unsafe fn read_config(config: *const LxHostConfig) -> Result<LxHostConfig, LxStatus> {
    if config.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // 先只读 declared size，避免从可能更短的缓冲区整块读取。
    let declared = unsafe { ptr::read_unaligned(config.cast::<u32>()) };
    let cfg = match declared {
        size if size == V1_SIZE => {
            let version = unsafe { ptr::read_unaligned(config.cast::<u32>().add(1)) };
            if version != LX_ABI_VERSION {
                return Err(LxStatus::InvalidArgument);
            }
            let v1 = unsafe { ptr::read_unaligned(config.cast::<LxHostConfigV1>()) };
            LxHostConfig {
                size: v1.size,
                version: v1.version,
                dict_path: v1.dict_path,
                learn_dir: v1.learn_dir,
                page_size: v1.page_size,
                scheme: v1.scheme,
                // v1 没有尾部字段：旧宿主语义为简拼开。
                jianpin_enabled: 1,
            }
        }
        size if size == V2_SIZE => {
            let version = unsafe { ptr::read_unaligned(config.cast::<u32>().add(1)) };
            if version != LX_HOST_CONFIG_VERSION {
                return Err(LxStatus::InvalidArgument);
            }
            let v2 = unsafe { ptr::read_unaligned(config) };
            if v2.jianpin_enabled > 1 {
                return Err(LxStatus::InvalidArgument);
            }
            v2
        }
        _ => return Err(LxStatus::InvalidArgument),
    };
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
        DecodedEvent::Select { index, .. } => Some(KeyEvent::Select(index)),
        DecodedEvent::Escape { .. } => Some(KeyEvent::Escape),
        DecodedEvent::MoveSelection { .. }
        | DecodedEvent::MovePage { .. }
        | DecodedEvent::Reset { .. } => None,
    }
}

/// 建立宿主的实现体。返回待写入 `*out_host` 的句柄，或非 `OK` 状态。
///
/// `learn_dir` 为空 ⇒ 不启用 learner；否则用 [`FileLearner::open`] 建立学习器并交给
/// `Engine::with_learner`（引擎持有它，宿主不另存字段）。
///
/// # Safety
/// `config` 指向合法 `lx_host_config`（或 null）。
unsafe fn create_impl(config: *const LxHostConfig) -> Result<*mut LxHost, LxStatus> {
    #[cfg(test)]
    panic_hook::hit(panic_hook::CREATE);
    let cfg = unsafe { read_config(config) }?;
    let dict_path = match unsafe { read_optional_path(cfg.dict_path) }? {
        Some(path) => path,
        // 词库路径必填：空同样视为参数错误。
        None => return Err(LxStatus::InvalidArgument),
    };
    let learn_dir = unsafe { read_optional_path(cfg.learn_dir) }?;
    let scheme = scheme_from(cfg.scheme)?;

    let base = match Base::open(&dict_path) {
        Ok(base) => base,
        // 缺失/不可读的文件归为 NOT_FOUND；其余载入失败是内部错误。
        Err(Error::Io(_)) => return Err(LxStatus::NotFound),
        Err(_) => return Err(LxStatus::Internal),
    };
    let mut engine_config = EngineConfig::new(scheme);
    // settings UI Task 4：解码后的开关直接写入 EngineConfig，不在 `LxHostInner` 留镜像字段。
    engine_config.jianpin_enabled = cfg.jianpin_enabled != 0;
    let mut engine = Engine::new(base, engine_config);
    if let Some(dir) = learn_dir {
        engine = engine.with_learner(Box::new(FileLearner::open(&dir, LearnerConfig::default())));
    }

    let inner = LxHostInner {
        engine,
        l2_input: None,
        l2_overlay: None,
        store: FrameStore::new(),
        session_id: 0,
        generation: 0,
        window_start: 0,
        highlight: 0,
        page_size: cfg.page_size,
        view_limit: 0,
        preedit: Vec::new(),
        truncated: false,
        cached_candidate_snapshot: None,
        slicestore: SliceStore::new(),
        ai: crate::ai_host::AiHostState::new(),
        display_to_base: None,
        mixed_v2_active: false,
        pending_navigation: None,
        trusted_targets: Vec::new(),
        #[cfg(test)]
        maintain_override: None,
        #[cfg(test)]
        candidate_override: None,
        #[cfg(test)]
        candidate_materialization_count: 0,
    };
    Ok(Box::into_raw(Box::new(inner)).cast::<LxHost>())
}

/// 建立宿主。成功时写入 `*out_host`（唯一写入点）并返回 [`LxStatus::Ok`]。
///
/// panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
/// [`LxStatus::Internal`]，且**不**改写 `*out_host`。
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
    ffi_guard(
        || match unsafe { create_impl(config) } {
            Ok(handle) => {
                // 仅成功时才写入；`create_impl` panic 时本语句不会执行。
                unsafe { *out_host = handle };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `process` 实现体：处理一个事件，成功时返回新帧指针。
///
/// `Reset` 走 `Engine::reset()` + `FrameStore::clear()`（清 `last_commit` 记忆并复位帧，
/// spec §3.8）；`Escape` 走普通 `KeyEvent::Escape`（保留记忆）。导航事件在 FFI 层换算
/// 分页/高亮后回显当前帧。任何非 `Ok` 路径都不触碰宿主的已发布帧。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`event` 是合法 `lx_event`。
unsafe fn process_impl(
    host: *mut LxHost,
    event: *const LxEvent,
) -> Result<*const LxFrame, LxStatus> {
    #[cfg(test)]
    panic_hook::hit(panic_hook::PROCESS);
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let decoded = unsafe { decode_event(event) }.map_err(|error| error.status())?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };

    match decoded {
        DecodedEvent::Reset { .. } => {
            inner.invalidate_candidates();
            inner.generation = inner.generation.wrapping_add(1);
            inner.engine.reset();
            inner.preedit.clear();
            inner.truncated = false;
            inner.window_start = 0;
            inner.highlight = 0;
            inner.view_limit = 0;
            let generation = inner.generation;
            let session_id = inner.session_id;
            Ok(inner.store.clear_with(session_id, generation, 0, 0))
        }
        DecodedEvent::MoveSelection { delta, .. } => {
            if delta == 0 {
                return inner.publish();
            }
            if inner.move_selection(delta)? {
                inner.invalidate_l2();
                inner.generation = inner.generation.wrapping_add(1);
            }
            inner.publish()
        }
        DecodedEvent::MovePage { delta, .. } => {
            if inner.move_page(delta)? {
                inner.invalidate_l2();
                inner.generation = inner.generation.wrapping_add(1);
            }
            inner.publish()
        }
        DecodedEvent::Enter { .. } if inner.mixed_v2_active => Err(LxStatus::StaleResult),
        other => {
            let is_escape = matches!(other, DecodedEvent::Escape { .. });
            let key = match other {
                DecodedEvent::Space { .. } => {
                    if inner.mixed_v2_active {
                        return Err(LxStatus::StaleResult);
                    }
                    let selected = inner.current_selection()?.unwrap_or(0);
                    KeyEvent::Select(inner.base_index(selected))
                }
                DecodedEvent::Select { index, .. } => {
                    if inner.mixed_v2_active {
                        return Err(LxStatus::StaleResult);
                    }
                    // Task 4：FFI 层 SELECT 范围校验。`index >= total` 返回
                    // `InvalidArgument` 且**不**触碰任何 mutator——generation /
                    // 候选缓存 / engine 状态全部保持原样，调用者下一帧仍可比对。
                    // Engine 自身有 `checked_index` 兜底，但 FFI 必须在契约层显式区分
                    // "非法输入" 与 "合法但无 commit"；返回 INVALID_ARGUMENT 是
                    // 宿主在 navigation 修复路径上预期的明确错误。
                    inner.ensure_candidates()?;
                    let total = inner.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
                    if (index as usize) >= total {
                        return Err(LxStatus::InvalidArgument);
                    }
                    KeyEvent::Select(inner.base_index(index))
                }
                _ => key_event(other).ok_or(LxStatus::InvalidEvent)?,
            };
            inner.handle_key(key, is_escape).map(|(frame, _)| frame)
        }
    }
}

/// 处理一个事件，成功时把新帧指针写入 `*out_frame`。
///
/// panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
/// [`LxStatus::Internal`]，且**不**改写 `*out_frame`（调用者保留的上一有效帧保持不变）。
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
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { process_impl(host, event) } {
            Ok(frame) => {
                unsafe { *out_frame = frame };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// Task 4：`lx_host_query_slice` 的实现体（spec §3.2 / §3.3）。
///
/// 校验顺序：结构（`decode_slice_request`）→ generation → range。`start > total`
/// 拒绝，`start == total` 走 `SliceStore::query` 的精确空尾。**不**推进 generation、
/// 不触碰 `window_start` / `highlight`、不调用 `engine.handle`、不写 FrameGate、
/// 不向宿主写文档——纯只读切片。结果借用在下一次同 handle 调用开始前终止。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
/// `LxSliceRequest`（或 null）；`out_slice` 指向可写的 `*const LxSliceResult`。
unsafe fn query_impl(
    host: *mut LxHost,
    request: *const LxSliceRequest,
) -> Result<*const LxSliceResult, LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let req = unsafe { decode_slice_request(request) }.map_err(|error| error.status())?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if req.expected_generation != inner.generation {
        return Err(LxStatus::StaleResult);
    }
    // 候选完整表必须先物化；不写入 `cached_candidate_snapshot` 之外的任何状态。
    inner.ensure_candidates()?;
    let snapshot = inner.cached_candidate_snapshot.as_ref();
    let total = snapshot.map_or(0, Vec::len);
    // `start > total` 拒绝；`start == total` 由 `SliceStore` 走精确空尾。
    if (req.start as usize) > total {
        return Err(LxStatus::InvalidArgument);
    }
    // `ensure_candidates` 返回 `Ok` 后快照必须就位；理论上不可达，触达即
    // 引擎层不变量被破坏，回 `LxStatus::Internal`。
    let Some(all) = snapshot else {
        return Err(LxStatus::Internal);
    };
    let engine = &inner.engine;
    inner.slicestore.query(
        inner.session_id,
        inner.generation,
        all,
        req.start,
        req.limit,
        |text| engine.resolve(text).as_bytes().to_vec(),
    )
}

/// Task 4：只读候选切片查询。
///
/// 成功时把指向内部 [`LxSliceResult`] 的指针写入 `*out_slice`；失败时**不**写入
/// `out_slice`，调用者保留的上一有效切片 / 帧保持不变。返回值与同 handle 下一次
/// 调用开始前有效，借用终止后旧指针不得解引用。
///
/// panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
/// [`LxStatus::Internal`]，且**不**改写 `out_slice`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
/// `LxSliceRequest`（或 null）；`out_slice` 指向可写的 `*const LxSliceResult`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_query_slice(
    host: *mut LxHost,
    request: *const LxSliceRequest,
    out_slice: *mut *const LxSliceResult,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if out_slice.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { query_impl(host, request) } {
            Ok(slice) => {
                unsafe { *out_slice = slice };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// Task 4：`lx_host_set_view` 的实现体（spec §3.2 / §3.3）。
///
/// 校验顺序：结构（`decode_view_request`）→ generation → range。
/// - `total == 0` 仅接受 `(0, 0)`。
/// - `total > 0` 要求 `start < total` 且 `highlight ∈ [start, min(start + 45, total))`；
///   `start + 45` 使用 checked 算术防 u32 溢出。
///
/// 行为：不 clamp、不对齐、不调用 `engine.handle`、不写 FrameGate / 文档；
/// tuple `(start, highlight)` 与当前 `(window_start, highlight)` 不同时推进
/// generation 并将 `view_limit` 置 45（精确 view 激活）；同 tuple 不推进 generation、
/// 不动 `view_limit`。`view_limit` 的归零（Escape / Reset / 输入后按键为空）由
/// `process_impl` 维护。
/// commit 永远为空——set_view 不上屏，只切展示层。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
/// `LxViewRequest`（或 null）。
unsafe fn set_view_impl(
    host: *mut LxHost,
    request: *const LxViewRequest,
) -> Result<*const LxFrame, LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let req = unsafe { decode_view_request(request) }.map_err(|error| error.status())?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if req.expected_generation != inner.generation {
        return Err(LxStatus::StaleResult);
    }
    // 范围校验依赖真实 total；先惰性物化完整候选表。
    inner.ensure_candidates()?;
    let total = inner.cached_candidate_snapshot.as_ref().map_or(0, Vec::len);
    if total == 0 {
        if req.start != 0 || req.highlight != 0 {
            return Err(LxStatus::InvalidArgument);
        }
    } else {
        if (req.start as usize) >= total {
            return Err(LxStatus::InvalidArgument);
        }
        // `start + 45` 可能 u32 溢出；checked 失败时退化为 internal（实测不可达，
        // 物理内存上 u32::MAX 条候选进不来，但契约必须显式覆盖）。
        let end_u32 = req.start.checked_add(45).ok_or(LxStatus::Internal)?;
        let end = (end_u32 as usize).min(total);
        if req.highlight < req.start || (req.highlight as usize) >= end {
            return Err(LxStatus::InvalidArgument);
        }
    }
    let pending = inner.mixed_pending_for_view(&req)?;
    let tuple_changed = (inner.window_start, inner.highlight) != (req.start, req.highlight);
    if tuple_changed {
        inner.invalidate_l2();
        inner.generation = inner.generation.wrapping_add(1);
        // 精确 view 激活；组成归零时（Escape / Reset / 输入后按键为空）由 process_impl 复位。
        // 同 tuple 不推进 generation、也不动 view_limit，调用方拿到的展示层与请求前一致。
        inner.view_limit = EXACT_VIEW_LIMIT;
    }
    inner.window_start = req.start;
    inner.highlight = req.highlight;
    let frame = inner.publish()?;
    if let Some(mut pending) = pending {
        pending.frame_generation = inner.generation;
        inner.pending_navigation = Some(pending);
    }
    Ok(frame)
}

/// Task 4：精确视窗设置。成功时把新帧指针写入 `*out_frame`；失败时不写入。
///
/// panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
/// [`LxStatus::Internal`]，且**不**改写 `out_frame`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`request` 是合法
/// `LxViewRequest`（或 null）；`out_frame` 指向可写的 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_view(
    host: *mut LxHost,
    request: *const LxViewRequest,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { set_view_impl(host, request) } {
            Ok(frame) => {
                unsafe { *out_frame = frame };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `set_scheme` 实现体：安装新输入方案并发布新帧。
///
/// 与 [`Engine::set_scheme`] 同语义：同行为方案是真 no-op（保留 composition / 候选 /
/// generation，只把当前帧写入 FrameStore）；方案不同时清空未提交合成、保留 `last_commit` 与
/// 学习状态，并复位展示层导航（window / highlight / 精确 view）。
///
/// 返回值只用于区分成功 / 失败；帧已写入 `FrameStore`，但本入口不写 `out_frame`（ABI 约定
/// 为 `(host, scheme)` 两参）。宿主随后以 [`lx_host_current_frame`] 取回刚发布的帧；两步
/// 必须在同一 handle 上连续完成（见 [`lx_host_set_scheme`] 的取帧约定）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null（参数错误）。
unsafe fn set_scheme_impl(host: *mut LxHost, code: u32) -> Result<(), LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let scheme = scheme_from(code)?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if inner.engine.config().scheme.same_behavior(&scheme) {
        inner.publish()?;
        return Ok(());
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    let engine_frame = inner.engine.set_scheme(scheme);
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.publish_frame(&engine_frame, inner.window_limit())?;
    Ok(())
}

/// 切换输入方案（settings UI Task 4）。成功时把新帧写入 `FrameStore`。
///
/// `scheme` 编码：`0 = quanpin`、`1 = xiaohe`；其余值返回 [`LxStatus::InvalidArgument`]。
/// 失败不改写 `FrameStore`，也不改变 engine 已安装方案、候选与展示层状态；但本入口与其他
/// 入口一致，在参数校验**之前**无条件终止上一帧的 slice / AI 借用（`clear_slice_borrow` /
/// `clear_ai_borrow`），所以失败返回后之前取得的帧指针同样不再有效。
///
/// 取帧约定（调用方义务）：本入口只返回状态码，不发帧。需要渲染 setter 结果的宿主必须
/// 紧接着调用 [`lx_host_current_frame`]，且两次调用必须是同一 handle 上**连续**的
/// `lx_host_*` 调用：期间不得插入 `process` / `maintain` / 另一个 setter 或任何其它
/// `lx_host_*` 入口。违反该约定不会破坏内存安全（帧仍由 `FrameStore` 持有），但
/// [`lx_host_current_frame`] 返回的是插入调用之后的最新已发布帧，而不是本入口刚发布的
/// 那一帧。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_scheme(host: *mut LxHost, scheme: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { set_scheme_impl(host, scheme) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `set_jianpin` 实现体：切换简拼开关并把新帧写入 `FrameStore`。
///
/// 与 [`Engine::set_jianpin_enabled`] 同语义：值不变是真 no-op；值变化时清空未提交合成、
/// 保留 `last_commit` 与学习状态，并复位展示层导航。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null（参数错误）。
unsafe fn set_jianpin_impl(host: *mut LxHost, enabled: u32) -> Result<(), LxStatus> {
    if host.is_null() || enabled > 1 {
        return Err(LxStatus::InvalidArgument);
    }
    let enabled = enabled == 1;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if inner.engine.config().jianpin_enabled == enabled {
        inner.publish()?;
        return Ok(());
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    let engine_frame = inner.engine.set_jianpin_enabled(enabled);
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.publish_frame(&engine_frame, inner.window_limit())?;
    Ok(())
}

/// 切换简拼（settings UI Task 4）。`enabled` 只接受 `0` / `1`；其余值返回
/// [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`。
///
/// 失败不改变 engine 开关、候选与展示层状态，也不改写 `FrameStore`；但与其他入口一致，
/// 借用终止（`clear_slice_borrow` / `clear_ai_borrow`）发生在参数校验之前且无条件执行，
/// 因此失败返回后此前取得的帧指针不再有效。
///
/// 取帧约定与 [`lx_host_set_scheme`] 相同：成功后宿主必须在同一 handle 上连续调用
/// [`lx_host_current_frame`] 取回刚发布的帧，两次调用之间不得插入任何其它 `lx_host_*`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_jianpin(host: *mut LxHost, enabled: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { set_jianpin_impl(host, enabled) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `current_frame` 实现体：只读返回当前已发布帧指针。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null（返回参数错误）。
unsafe fn current_frame_impl(host: *mut LxHost) -> Result<*const LxFrame, LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    Ok(inner.store.current())
}

/// 只读当前帧（settings UI Task 6）：把 `FrameStore` 当前帧指针写入 `*out_frame`。
///
/// 不推进 `generation`、不物化候选、不运行维护逻辑，也不改写已发布帧内容，因此
/// [`lx_host_set_scheme`] / [`lx_host_set_jianpin`] 成功后宿主可立即取回刚发布的帧并渲染。
/// 返回值仍遵守同一 handle 的借用契约：只在下一次同一 handle 调用前有效，跨调用必须
/// 复制字节（包括 `LxBytes` 指向的文本）。
///
/// 调用方义务（与 setter 成对使用）：取 setter 刚发布的帧时，本入口必须紧接在
/// [`lx_host_set_scheme`] / [`lx_host_set_jianpin`] 之后、作为同一 handle 上连续的第二次
/// 调用；期间插入任何其它 `lx_host_*`（`process` / `maintain` / 另一个 setter 等）后，
/// 返回的就是插入调用之后的最新已发布帧。该违反不造成内存不安全，但 setter 结果会被
/// 静默替换。
///
/// 与其他入口一致，开始时无条件终止上一帧的 slice / AI 借用（`clear_slice_borrow` /
/// `clear_ai_borrow`）；`host` / `out_frame` 为 null 时返回 [`LxStatus::InvalidArgument`]
/// 且不改写 `*out_frame`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_frame` 指向可写的
/// `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_current_frame(
    host: *mut LxHost,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { current_frame_impl(host) } {
            Ok(frame) => {
                unsafe { *out_frame = frame };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `persist` 实现体：落盘学习层。失败返回 [`LxStatus::Internal`]（内存表照旧、脏标记
/// 保留，spec §8.3）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁；可为 null（返回参数错误）。
unsafe fn persist_impl(host: *mut LxHost) -> LxStatus {
    #[cfg(test)]
    panic_hook::hit(panic_hook::PERSIST);
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    match inner.engine.persist() {
        Ok(()) => LxStatus::Ok,
        Err(_) => LxStatus::Internal,
    }
}

/// 落盘学习层。panic containment（Task 2e）：受控 panic 返回 [`LxStatus::Internal`]。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁；可为 null（返回参数错误）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_persist(host: *mut LxHost) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(|| unsafe { persist_impl(host) }, LxStatus::Internal)
}

/// `maintain` 实现体：空闲维护，成功时返回新帧指针。`now_ms` 是 ABI 契约占位：引擎维护
/// 不读取时钟（本 crate 不读时钟）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁。
unsafe fn maintain_impl(host: *mut LxHost, now_ms: u64) -> Result<*const LxFrame, LxStatus> {
    #[cfg(test)]
    panic_hook::hit(panic_hook::MAINTAIN);
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // 记录契约参数：Track A 的维护不消费时间。
    let _ = now_ms;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    #[cfg(test)]
    let outcome = if let Some(outcome) = inner.maintain_override.take() {
        outcome
    } else {
        inner.engine.maintain().map_err(|_| LxStatus::Internal)
    }?;
    #[cfg(not(test))]
    let outcome = inner.engine.maintain().map_err(|_| LxStatus::Internal)?;
    let _ = outcome;
    inner.publish()
}

/// 空闲维护，成功时把新帧指针写入 `*out_frame`。
///
/// panic containment（Task 2e）：入口经 [`ffi_guard`] 包裹；受控 panic 返回
/// [`LxStatus::Internal`]，且**不**改写 `*out_frame`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未销毁；`out_frame` 指向可写的 `*const LxFrame`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_maintain(
    host: *mut LxHost,
    now_ms: u64,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { maintain_impl(host, now_ms) } {
            Ok(frame) => {
                unsafe { *out_frame = frame };
                LxStatus::Ok
            }
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `destroy` 实现体：释放宿主。`host` 为 null 时是 no-op。
///
/// # Safety
/// `host` 必须是 [`lx_host_create`] 返回的指针，且此前未被销毁（或为 null）。
unsafe fn destroy_impl(host: *mut LxHost) {
    #[cfg(test)]
    panic_hook::hit(panic_hook::DESTROY);
    if host.is_null() {
        return;
    }
    drop(unsafe { Box::from_raw(host.cast::<LxHostInner>()) });
}

/// 释放宿主。`host` 为 null 时是 no-op；调用后该指针不得再使用。
///
/// panic containment（Task 2e）：受控 panic 被 [`ffi_guard`] 在边界内食掉，退化为
/// no-op（句柄泄漏，但不 panic 穿过 C ABI）。
///
/// # Safety
/// `host` 必须是 [`lx_host_create`] 返回的指针，且此前未被销毁。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_destroy(host: *mut LxHost) {
    ffi_guard(|| unsafe { destroy_impl(host) }, ());
}

/// Task 2e panic containment 回归测试。
///
/// 用 `#[cfg(test)]` 的 [`panic_hook`] 在内部 helper 中注入 panic，证明：
/// 1. panic 不穿过 C ABI（进程不 abort），入口返回 [`LxStatus::Internal`]；
/// 2. `out_frame` / `out_host` 在 panic 路径**不被写入**，调用者保留的上一有效帧不被破坏；
/// 3. `destroy` 的 panic 被食掉，不 abort；
/// 4. 正常输入错误仍如实返回（不吞正常错误）。
#[cfg(test)]
mod tests {
    mod navigation_regressions;

    use super::*;
    use crate::abi::{LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION};
    use engine::testkit::SAMPLE_TSV;

    fn sample_dict() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.tsv");
        std::fs::write(&path, SAMPLE_TSV).unwrap();
        (dir, path)
    }

    fn lx_bytes(text: &str) -> LxBytes {
        LxBytes {
            ptr: text.as_ptr(),
            len: text.len() as u32,
            _pad: 0,
        }
    }

    fn empty_bytes() -> LxBytes {
        LxBytes {
            ptr: ptr::null(),
            len: 0,
            _pad: 0,
        }
    }

    fn config(dict: &Path, learn: Option<&Path>) -> LxHostConfig {
        LxHostConfig {
            size: core::mem::size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: lx_bytes(dict.to_str().unwrap()),
            learn_dir: match learn {
                Some(dir) => lx_bytes(dir.to_str().unwrap()),
                None => empty_bytes(),
            },
            page_size: 9,
            scheme: 0,
            jianpin_enabled: 1,
        }
    }

    fn event(kind: u32, arg0: u64) -> LxEvent {
        LxEvent {
            size: core::mem::size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: 0,
            arg0,
            arg1: 0,
        }
    }

    unsafe fn create_host(cfg: &LxHostConfig) -> *mut LxHost {
        let mut out: *mut LxHost = ptr::null_mut();
        let status = unsafe { lx_host_create(cfg, &mut out) };
        assert_eq!(status, LxStatus::Ok);
        assert!(!out.is_null());
        out
    }

    unsafe fn process(host: *mut LxHost, ev: &LxEvent) -> *const LxFrame {
        let mut out: *const LxFrame = ptr::null();
        let status = unsafe { lx_host_process(host, ev, &mut out) };
        assert_eq!(status, LxStatus::Ok);
        assert!(!out.is_null());
        out
    }

    unsafe fn feed(host: *mut LxHost, keys: &str) -> *const LxFrame {
        let mut last: *const LxFrame = ptr::null();
        for b in keys.bytes() {
            last = unsafe { process(host, &event(LX_EV_CHAR, u64::from(b))) };
        }
        last
    }

    /// 构造 v1（48 字节）config 视图；`dict` 的生命期必须覆盖创建调用。
    fn config_v1(dict: &Path, scheme: u32) -> LxHostConfigV1 {
        LxHostConfigV1 {
            size: V1_SIZE,
            version: LX_ABI_VERSION,
            dict_path: lx_bytes(dict.to_str().unwrap()),
            learn_dir: empty_bytes(),
            page_size: 9,
            scheme,
        }
    }

    /// 用 v1 指针创建宿主：ABI 只按声明 `size` 读取，`*const LxHostConfigV1 → *const
    /// LxHostConfig` 的 cast 不会诱导解码器读取偏移 48。
    unsafe fn create_host_v1(cfg: &LxHostConfigV1) -> *mut LxHost {
        let mut out: *mut LxHost = ptr::null_mut();
        let ptr = (cfg as *const LxHostConfigV1).cast::<LxHostConfig>();
        let status = unsafe { lx_host_create(ptr, &mut out) };
        assert_eq!(status, LxStatus::Ok);
        assert!(!out.is_null());
        out
    }

    /// 测试专用：读取宿主内 engine 的配置副本。
    unsafe fn engine_config(host: *mut LxHost) -> EngineConfig {
        unsafe { (*host.cast::<LxHostInner>()).engine.config().clone() }
    }

    /// `create` 的 panic 被隔离：返回 INTERNAL 且不改写 `out_host`。
    #[test]
    fn create_panic_is_contained_and_leaves_out_host_untouched() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        // 非空哨兵，证明 panic 路径不改写调用者的输出槽。
        let sentinel = core::ptr::NonNull::<LxHost>::dangling().as_ptr();
        let mut out: *mut LxHost = sentinel;

        panic_hook::arm(panic_hook::CREATE);
        let status = unsafe { lx_host_create(&cfg, &mut out) };
        panic_hook::disarm();

        assert_eq!(status, LxStatus::Internal, "受控 panic 必须映射为 INTERNAL");
        assert_eq!(out, sentinel, "panic 路径不得改写 out_host");

        // 取消注入后正常路径不受影响。
        let host = unsafe { create_host(&cfg) };
        unsafe { lx_host_destroy(host) };
    }

    /// `process` 的 panic 被隔离：不改写 `out_frame`，上一有效帧与宿主状态保持完好。
    #[test]
    fn process_panic_is_contained_and_preserves_last_frame() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };

        let last = unsafe { feed(host, "hao") };
        assert!(unsafe { (*last).candidate_count } > 0, "『hao』应有候选");

        // 调用者把 out_frame 预置为上一有效帧；panic 路径必须原样保留。
        // 失败调用结束旧借用，测试只比较指针槽，不再解引用旧 frame。
        let mut out: *const LxFrame = last;
        panic_hook::arm(panic_hook::PROCESS);
        let status = unsafe { lx_host_process(host, &event(LX_EV_CHAR, b'a' as u64), &mut out) };
        panic_hook::disarm();

        assert_eq!(status, LxStatus::Internal);
        assert_eq!(out, last, "panic 路径不得改写 out_frame");
        // 宿主仍可用：后续正常调用成功；旧指针不再被消费。
        let after = unsafe { process(host, &event(LX_EV_CHAR, b'o' as u64)) };
        assert!(!after.is_null());
        unsafe { lx_host_destroy(host) };
    }

    /// `maintain` 的 panic 被隔离：不改写 `out_frame`，上一有效帧保持完好。
    #[test]
    fn maintain_panic_is_contained_and_preserves_last_frame() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };

        let last = unsafe { feed(host, "hao") };
        assert!(!last.is_null());

        let mut out: *const LxFrame = last;
        panic_hook::arm(panic_hook::MAINTAIN);
        let status = unsafe { lx_host_maintain(host, 0, &mut out) };
        panic_hook::disarm();

        assert_eq!(status, LxStatus::Internal);
        assert_eq!(out, last, "panic 路径不得改写 out_frame");
        // 失败调用结束旧借用；不再解引用 last。

        // 正常 maintain 仍返回有效帧。
        let mut ok: *const LxFrame = ptr::null();
        assert_eq!(unsafe { lx_host_maintain(host, 0, &mut ok) }, LxStatus::Ok);
        assert!(!ok.is_null());
        unsafe { lx_host_destroy(host) };
    }

    /// `persist` 的 panic 被隔离：返回 INTERNAL；正常落盘路径不受影响。
    #[test]
    fn persist_panic_is_contained() {
        let (_dir, dict) = sample_dict();
        let learn = tempfile::tempdir().unwrap();
        let cfg = config(&dict, Some(learn.path()));
        let host = unsafe { create_host(&cfg) };

        panic_hook::arm(panic_hook::PERSIST);
        assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Internal);
        panic_hook::disarm();

        // 取消注入后正常落盘成功。
        assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
        unsafe { lx_host_destroy(host) };
    }

    /// `destroy` 的 panic 被隔离（不 abort），且句柄未被释放、仍可继续使用。
    #[test]
    fn destroy_panic_is_contained_and_host_survives() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };

        panic_hook::arm(panic_hook::DESTROY);
        // 若 panic 穿过 C ABI，这里会 abort 整个测试进程。
        unsafe { lx_host_destroy(host) };
        panic_hook::disarm();

        // panic 发生在 Box 释放之前 ⇒ 句柄仍有效，process 仍返回 OK。
        let frame = unsafe { process(host, &event(LX_EV_CHAR, b'n' as u64)) };
        assert!(!frame.is_null());
        unsafe { lx_host_destroy(host) };
    }

    /// 正常参数错误仍如实返回 INVALID_ARGUMENT（panic containment 不吞正常错误）。
    #[test]
    fn null_args_return_invalid_argument_without_panic() {
        let mut out_host: *mut LxHost = ptr::null_mut();
        let mut out_frame: *const LxFrame = ptr::null();
        let ev = event(LX_EV_CHAR, b'a' as u64);

        assert_eq!(
            unsafe { lx_host_create(ptr::null(), &mut out_host) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { lx_host_process(ptr::null_mut(), &ev, &mut out_frame) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { lx_host_process(ptr::null_mut(), &ev, ptr::null_mut()) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { lx_host_maintain(ptr::null_mut(), 0, &mut out_frame) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { lx_host_persist(ptr::null_mut()) },
            LxStatus::InvalidArgument
        );
        // destroy(null) 是 no-op，不得 panic。
        unsafe { lx_host_destroy(ptr::null_mut()) };
    }

    #[test]
    fn content_change_resets_navigation_before_publish() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };

        let typed = unsafe { feed(host, "hao") };
        assert!(unsafe { (*typed).candidate_count } > 1);
        let selected = unsafe { process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
        let selected = unsafe { &*selected };
        assert_eq!(selected.highlight, 0, "初始高亮应为第 0 项");
        let selected = unsafe {
            process(
                host,
                &LxEvent {
                    arg1: 1,
                    ..event(LX_EV_MOVE_SELECTION, 0)
                },
            )
        };
        let selected = unsafe { &*selected };
        assert_eq!(selected.highlight, 1);
        assert!(selected.generation > 0);

        let before = selected.generation;
        let changed = unsafe { process(host, &event(LX_EV_BACKSPACE, 0)) };
        let changed = unsafe { &*changed };
        assert_eq!(changed.window_start, 0, "内容变化后窗口必须复位");
        assert_eq!(changed.highlight, 0, "内容变化后高亮必须复位");
        assert_eq!(
            changed.generation,
            before + 1,
            "内容变化只应自增一次 generation"
        );

        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn mutator_invalidates_before_user_id_rebuild() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };
        {
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.ensure_candidates().unwrap();
            assert_eq!(inner.candidate_materialization_count, 1);
            assert!(inner.cached_candidate_snapshot.is_some());
            inner.maintain_override = Some(Ok(MaintainOutcome::Unchanged));
        }
        let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
        let frame = unsafe { maintain_impl(host, 0) }.unwrap();
        assert!(!frame.is_null());
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.generation, generation + 1);
        assert_eq!(inner.candidate_materialization_count, 2);
        assert!(inner.cached_candidate_snapshot.is_some());

        // A second ensure after the mutator reuses only the fresh full-table materialization,
        // never candidate IDs held by the previous publication.
        inner.ensure_candidates().unwrap();
        assert_eq!(inner.candidate_materialization_count, 2);
        unsafe { lx_host_destroy(host) };
    }

    // 原创拥有型候选只注入全表物化来源；仍走生产 invalidate / publisher 路径。
    fn owned_candidates(count: usize) -> Vec<Candidate> {
        (0..count)
            .map(|index| Candidate {
                text: engine::TextRef::Owned(format!("原创候选{index}")),
                key_span: 3,
                kind: engine::CandidateKind::Word,
            })
            .collect()
    }

    unsafe fn published_texts(frame: *const LxFrame) -> Vec<String> {
        let frame = unsafe { &*frame };
        if frame.candidate_count == 0 {
            return Vec::new();
        }
        // 指针只在当前成功发布的借用期读取，结果立即复制为拥有型文本。
        unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
            .iter()
            .map(|candidate| {
                let bytes = unsafe {
                    slice::from_raw_parts(candidate.text.ptr, candidate.text.len as usize)
                };
                String::from_utf8(bytes.to_vec()).unwrap()
            })
            .collect()
    }

    #[test]
    fn mutator_rematerializes_changed_tail_with_identical_visible_prefix() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.candidate_override = Some(owned_candidates(50));
        let before = inner.publish().unwrap();
        let prefix = unsafe { published_texts(before) };
        let generation = inner.generation;
        let count = inner.candidate_materialization_count;
        let mut changed = owned_candidates(51);
        changed[50].text = engine::TextRef::Owned("原创新尾项".into());
        inner.candidate_override = Some(changed);
        inner.maintain_override = Some(Ok(MaintainOutcome::Merged));

        let after = unsafe { maintain_impl(host, 0) }.unwrap();
        assert_eq!(unsafe { published_texts(after) }, prefix);
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.generation, generation + 1);
        assert_eq!(inner.candidate_materialization_count, count + 1);
        assert_eq!(inner.cached_candidate_snapshot.as_ref().unwrap().len(), 51);
        inner.window_start = 6;
        inner.highlight = 6;
        let tail = inner.publish_frame(&Frame::default(), 45).unwrap();
        assert_eq!(unsafe { (*tail).candidate_count }, 45);
        assert_eq!(unsafe { (*tail).has_more }, 0);
        assert_eq!(unsafe { published_texts(tail) }[44], "原创新尾项");
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn maintain_empty_table_repairs_navigation_and_advances_once() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.candidate_override = Some(owned_candidates(60));
        inner.window_start = 45;
        inner.highlight = 49;
        let before = inner.publish().unwrap();
        assert_eq!(unsafe { (*before).candidate_count }, 9);
        let generation = inner.generation;
        let count = inner.candidate_materialization_count;
        inner.candidate_override = Some(Vec::new());
        inner.maintain_override = Some(Ok(MaintainOutcome::Merged));

        let after = unsafe { maintain_impl(host, 0) }.unwrap();
        let after = unsafe { &*after };
        assert_eq!(
            (after.candidate_count, after.window_start, after.highlight),
            (0, 0, 0)
        );
        assert_eq!(after.generation, generation + 1);
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(inner.candidate_materialization_count, count + 1);
        assert!(inner.cached_candidate_snapshot.as_ref().unwrap().is_empty());
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn publisher_preserves_legal_tail_navigation_start() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.page_size = 45;
        inner.candidate_override = Some(owned_candidates(97));
        assert!(inner.move_page(2).unwrap());
        let legal_start = inner.window_start;
        assert_eq!(
            legal_start, 90,
            "页步长为 45；合法尾部 start 不得回拉到 total - 45"
        );
        let frame = inner.publish_frame(&Frame::default(), 45).unwrap();
        assert_eq!(unsafe { (*frame).window_start }, legal_start);
        assert_eq!(unsafe { (*frame).candidate_count }, 7);
        assert_eq!(unsafe { (*frame).highlight }, legal_start);
        assert_eq!(unsafe { (*frame).has_more }, 0);
        // §3.3 的 publisher 也须保留任意合法 exact start，而不是 45 对齐。
        inner.window_start = 90;
        inner.highlight = 96;
        let frame = inner.publish_frame(&Frame::default(), 45).unwrap();
        assert_eq!(unsafe { (*frame).window_start }, 90);
        assert_eq!(unsafe { (*frame).candidate_count }, 7);
        assert_eq!(unsafe { (*frame).highlight }, 96);
        unsafe { lx_host_destroy(host) };
    }

    /// 精确 view 激活后（T4 set_view 前以私有字段模拟），有效窗宽保持 45，
    /// 直到组成归零；旧 kind7 仍按配置 page_size 步进。
    #[test]
    fn exact_view_width_survives_refresh_until_composition_clears() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        unsafe { feed(host, "hao") };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.page_size, 9);
        inner.invalidate_candidates();
        inner.candidate_override = Some(owned_candidates(60));
        // 模拟一次成功的精确 45 窗：exact start=3、highlight=40（位于 45 窗内、9 窗外）。
        inner.view_limit = 45;
        inner.window_start = 3;
        inner.highlight = 40;
        inner.publish_frame(&Frame::default(), 45).unwrap();
        let generation = inner.generation;

        let refresh = unsafe { &*process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
        assert_eq!(
            (
                refresh.window_start,
                refresh.highlight,
                refresh.candidate_count,
                refresh.generation
            ),
            (3, 40, 45, generation),
            "refresh 不得把精确 45 窗缩回 page_size"
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.current_selection().unwrap(), Some(40));

        let moved = unsafe {
            &*process(
                host,
                &LxEvent {
                    arg1: 1,
                    ..event(LX_EV_MOVE_SELECTION, 0)
                },
            )
        };
        assert_eq!(
            (moved.window_start, moved.highlight, moved.candidate_count),
            (3, 41, 45),
            "45 窗内逐项移动不得按 page_size 滚动"
        );
        let paged = unsafe {
            &*process(
                host,
                &LxEvent {
                    arg1: 1,
                    ..event(LX_EV_MOVE_PAGE, 0)
                },
            )
        };
        assert_eq!(
            (paged.window_start, paged.highlight, paged.candidate_count),
            (12, 41, 45),
            "kind7 步长仍为配置 page_size，展示窗仍为 45"
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(
            inner.current_selection().unwrap(),
            Some(41),
            "Space 必须映射到绝对 highlight，而非 fallback 0"
        );

        // 组成归零后恢复配置 page_size。
        unsafe { process(host, &event(crate::abi::LX_EV_ESCAPE, 0)) };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert!(inner.engine.keys().is_empty());
        inner.invalidate_candidates();
        inner.candidate_override = Some(owned_candidates(60));
        let cleared = unsafe { &*inner.publish().unwrap() };
        assert_eq!(
            (
                cleared.window_start,
                cleared.highlight,
                cleared.candidate_count
            ),
            (0, 0, 9)
        );
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn page_size_one_caller_initially_shows_one_candidate() {
        let (_dir, dict) = sample_dict();
        let mut cfg = config(&dict, None);
        cfg.page_size = 1;
        let host = unsafe { create_host(&cfg) };
        let frame = unsafe { &*feed(host, "hao") };
        assert_eq!(frame.candidate_count, 1);
        assert_eq!(frame.has_more, 1);
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn publisher_repairs_illegal_highlight_into_current_window() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.candidate_override = Some(owned_candidates(97));
        for highlight in [0, 55, 97, u32::MAX] {
            inner.window_start = 10;
            inner.highlight = highlight;
            let frame = inner.publish_frame(&Frame::default(), 45).unwrap();
            let frame = unsafe { &*frame };
            assert_eq!(frame.window_start, 10);
            assert_eq!(frame.candidate_count, 45);
            assert_eq!(
                frame.highlight, 10,
                "旧非法 high={highlight} 必须修回实际窗内"
            );
        }
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn persist_normal_error_invalidates_cache_and_advances_once() {
        let (_dir, dict) = sample_dict();
        let learn = tempfile::tempdir().unwrap();
        let blocker = learn.path().join("blocked");
        let host = unsafe { create_host(&config(&dict, Some(&blocker))) };
        unsafe { feed(host, "hao") };
        unsafe { process(host, &event(crate::abi::LX_EV_SPACE, 0)) };
        unsafe { feed(host, "hao") };
        // 正常 I/O 错误：加载成功后把学习目录路径变成文件，不注入 panic。
        std::fs::write(&blocker, "阻止目录创建").unwrap();
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert!(inner.cached_candidate_snapshot.is_some());
        let generation = inner.generation;
        let count = inner.candidate_materialization_count;
        assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Internal);
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.generation, generation + 1);
        assert!(inner.cached_candidate_snapshot.is_none());
        assert_eq!(inner.candidate_materialization_count, count);
        let refreshed = inner.publish().unwrap();
        assert_eq!(unsafe { (*refreshed).generation }, generation + 1);
        assert_eq!(inner.candidate_materialization_count, count + 1);
        unsafe { lx_host_destroy(host) };
    }

    #[test]
    fn maintain_each_outcome_invalidates_cache_and_advances_once() {
        for outcome in [
            Ok(MaintainOutcome::Merged),
            Ok(MaintainOutcome::Deferred),
            Ok(MaintainOutcome::Unchanged),
            Err(LxStatus::Internal),
        ] {
            let (_dir, dict) = sample_dict();
            let host = unsafe { create_host(&config(&dict, None)) };
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.candidate_override = Some(owned_candidates(12));
            inner.publish().unwrap();
            let generation = inner.generation;
            let count = inner.candidate_materialization_count;
            inner.candidate_override = Some(owned_candidates(13));
            inner.maintain_override = Some(outcome);
            let mut out = ptr::null();
            let status = unsafe { lx_host_maintain(host, 0, &mut out) };
            assert_eq!(status, outcome.map_or_else(|error| error, |_| LxStatus::Ok));
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            assert_eq!(inner.generation, generation + 1, "outcome={outcome:?}");
            if outcome.is_err() {
                assert!(out.is_null());
                assert!(inner.cached_candidate_snapshot.is_none());
                assert_eq!(inner.candidate_materialization_count, count);
            } else {
                assert_eq!(unsafe { (*out).generation }, generation + 1);
                assert_eq!(inner.candidate_materialization_count, count + 1);
                assert_eq!(inner.cached_candidate_snapshot.as_ref().unwrap().len(), 13);
            }
            inner.publish().unwrap();
            assert_eq!(inner.generation, generation + 1);
            assert_eq!(inner.candidate_materialization_count, count + 1);
            assert_eq!(inner.cached_candidate_snapshot.as_ref().unwrap().len(), 13);
            unsafe { lx_host_destroy(host) };
        }
    }

    #[test]
    fn maintain_unchanged_preserves_navigation_and_generation() {
        let (_dir, dict) = sample_dict();
        let cfg = config(&dict, None);
        let host = unsafe { create_host(&cfg) };
        unsafe { feed(host, "hao") };
        let moved = unsafe {
            process(
                host,
                &LxEvent {
                    arg1: 1,
                    ..event(LX_EV_MOVE_SELECTION, 0)
                },
            )
        };
        let before = unsafe { &*moved };
        let expected = (before.generation, before.window_start, before.highlight);

        let maintained = unsafe { process(host, &event(LX_EV_MOVE_PAGE, 0)) };
        let maintained = unsafe { &*maintained };
        assert_eq!(
            (
                maintained.generation,
                maintained.window_start,
                maintained.highlight
            ),
            expected,
            "无变化事件不得改变导航或 generation"
        );
        let mut out = ptr::null();
        assert_eq!(
            unsafe { lx_host_maintain(host, 123, &mut out) },
            LxStatus::Ok
        );
        let maintained = unsafe { &*out };
        assert_eq!(
            (
                maintained.generation,
                maintained.window_start,
                maintained.highlight
            ),
            (expected.0 + 1, expected.1, expected.2),
            "maintain 即使 Unchanged 也必须恰好推进一次 generation"
        );

        unsafe { lx_host_destroy(host) };
    }

    // === settings UI Task 4：版本化 host config 与运行时开关 ===

    /// v1（48 字节、`version == LX_ABI_VERSION`）继续可用：只读声明前缀，尾部按旧语义
    /// 视为简拼开；创建出的引擎确实打开简拼。
    #[test]
    fn host_config_v1_default_jianpin_on() {
        let (_dir, dict) = sample_dict();
        let v1 = config_v1(&dict, 0);
        let decoded =
            unsafe { read_config((&v1 as *const LxHostConfigV1).cast::<LxHostConfig>()) }.unwrap();
        assert_eq!(decoded.size, V1_SIZE);
        assert_eq!(decoded.version, LX_ABI_VERSION);
        assert_eq!(decoded.jianpin_enabled, 1);

        let host = unsafe { create_host_v1(&v1) };
        assert!(unsafe { engine_config(host) }.jianpin_enabled);
        // 旧宿主语义可直接命中简拼：`nh` → 你好。
        let frame = unsafe { feed(host, "nh") };
        assert!(
            unsafe { published_texts(frame) }
                .iter()
                .any(|text| text == "你好"),
            "v1 配置必须保留简拼默认开"
        );
        unsafe { lx_host_destroy(host) };
    }

    /// v2（56 字节、`version == LX_HOST_CONFIG_VERSION`）读取偏移 48 的 `jianpin_enabled`，
    /// 并直接写入 `EngineConfig`（宿主不保存第二份状态）。
    #[test]
    fn host_config_v2_tail_field() {
        let (_dir, dict) = sample_dict();
        let mut cfg = config(&dict, None);
        cfg.jianpin_enabled = 0;
        let decoded = unsafe { read_config(&cfg) }.unwrap();
        assert_eq!(decoded.size, V2_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION);
        assert_eq!(decoded.jianpin_enabled, 0);

        let host = unsafe { create_host(&cfg) };
        assert!(!unsafe { engine_config(host) }.jianpin_enabled);
        let frame = unsafe { feed(host, "nh") };
        assert!(
            !unsafe { published_texts(frame) }
                .iter()
                .any(|text| text == "你好"),
            "v2 关闭简拼后 `nh` 不得命中简拼词"
        );
        unsafe { lx_host_destroy(host) };
    }

    /// 未知 / 过短 `size`、`size` 与 `version` 交叉不匹配、尾部字段非 0/1 全部拒绝；
    /// 拒绝发生在读取尾部之前。
    #[test]
    fn host_config_size_or_version_mismatch_rejected() {
        let (_dir, dict) = sample_dict();

        for size in [0u32, 4, 40, 47, 55, 64] {
            let mut cfg = config(&dict, None);
            cfg.size = size;
            assert_eq!(
                unsafe { read_config(&cfg) }.unwrap_err(),
                LxStatus::InvalidArgument,
                "size {size} 必须拒绝"
            );
        }

        // v2 size（56）配 v1 version（1）。
        let mut v1_version = config(&dict, None);
        v1_version.version = LX_ABI_VERSION;
        assert_eq!(
            unsafe { read_config(&v1_version) }.unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v1 size（48）配 v2 version（2）。
        let v1 = LxHostConfigV1 {
            version: LX_HOST_CONFIG_VERSION,
            ..config_v1(&dict, 0)
        };
        assert_eq!(
            unsafe { read_config((&v1 as *const LxHostConfigV1).cast::<LxHostConfig>()) }
                .unwrap_err(),
            LxStatus::InvalidArgument
        );

        // 空指针。
        assert_eq!(
            unsafe { read_config(ptr::null()) }.unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v2 尾部字段只接受 0 / 1。
        let mut bad_tail = config(&dict, None);
        bad_tail.jianpin_enabled = 2;
        assert_eq!(
            unsafe { read_config(&bad_tail) }.unwrap_err(),
            LxStatus::InvalidArgument
        );
    }

    /// v1 声明 48 字节时绝不读取偏移 48：用恰好 48 字节的缓冲区（无尾部槽位）解码，
    /// 只验证结果，不触碰缓冲区外内存（越界读属 UB，无法在安全测试里断言）。
    #[test]
    fn host_config_v1_declared_size_48_has_no_tail_slot() {
        let mut raw = [0u32; 12];
        raw[0] = V1_SIZE;
        raw[1] = LX_ABI_VERSION;
        raw[10] = 9; // page_size（偏移 40），过 read_config 的范围校验。
        let decoded = unsafe { read_config(raw.as_ptr().cast::<LxHostConfig>()) }.unwrap();
        assert_eq!(decoded.size, 48);
        assert_eq!(decoded.version, LX_ABI_VERSION);
        assert_eq!(decoded.jianpin_enabled, 1);
    }

    /// `lx_host_set_scheme`：同方案真 no-op；切换后走小鹤 edges；非法编码 / null 句柄
    /// 返回 `InvalidArgument` 且不改状态。
    #[test]
    fn set_scheme_ffi_roundtrip() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        assert_eq!(
            unsafe { engine_config(host) }.scheme.canonical_name(),
            Some("quanpin")
        );

        // 同方案：成功但不推进 generation。
        let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
        assert_eq!(unsafe { lx_host_set_scheme(host, 0) }, LxStatus::Ok);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation
        );

        assert_eq!(unsafe { lx_host_set_scheme(host, 1) }, LxStatus::Ok);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation.wrapping_add(1),
            "方案真实变化必须恰好推进一次 generation"
        );
        assert_eq!(
            unsafe { engine_config(host) }.scheme.canonical_name(),
            Some("xiaohe")
        );
        // 小鹤 `hc` → hao；全拼串 `hc` 无候选。
        let frame = unsafe { feed(host, "hc") };
        let texts = unsafe { published_texts(frame) };
        assert!(
            texts.iter().any(|text| text == "好"),
            "切换小鹤后 `hc` 应命中「好」：{texts:?}"
        );

        assert_eq!(
            unsafe { lx_host_set_scheme(host, 2) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { lx_host_set_scheme(ptr::null_mut(), 1) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { engine_config(host) }.scheme.canonical_name(),
            Some("xiaohe"),
            "失败调用不得改变已安装方案"
        );
        unsafe { lx_host_destroy(host) };
    }

    /// `lx_host_set_jianpin`：0/1 成功并实际影响 Abbrev 边；值不变为 no-op；其余值、
    /// null 句柄返回 `InvalidArgument` 且不改状态。
    #[test]
    fn set_jianpin_ffi_roundtrip() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        assert!(unsafe { engine_config(host) }.jianpin_enabled);
        let gen_before_disable = unsafe { (*host.cast::<LxHostInner>()).generation };

        assert_eq!(unsafe { lx_host_set_jianpin(host, 0) }, LxStatus::Ok);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            gen_before_disable.wrapping_add(1),
            "简拼真实翻转必须恰好推进一次 generation"
        );
        assert!(!unsafe { engine_config(host) }.jianpin_enabled);
        let frame = unsafe { feed(host, "nh") };
        assert!(
            !unsafe { published_texts(frame) }
                .iter()
                .any(|text| text == "你好"),
            "关闭简拼后 `nh` 不得命中「你好」"
        );

        // 值不变的 no-op 仍成功。
        assert_eq!(unsafe { lx_host_set_jianpin(host, 0) }, LxStatus::Ok);
        let gen_before_enable = unsafe { (*host.cast::<LxHostInner>()).generation };
        assert_eq!(unsafe { lx_host_set_jianpin(host, 1) }, LxStatus::Ok);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            gen_before_enable.wrapping_add(1),
            "重新开启简拼同样必须推进 generation"
        );
        assert!(unsafe { engine_config(host) }.jianpin_enabled);
        let frame = unsafe { feed(host, "nh") };
        assert!(
            unsafe { published_texts(frame) }
                .iter()
                .any(|text| text == "你好"),
            "重新开启简拼后 `nh` 应命中「你好」"
        );

        assert_eq!(
            unsafe { lx_host_set_jianpin(ptr::null_mut(), 0) },
            LxStatus::InvalidArgument
        );
        let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
        assert_eq!(
            unsafe { lx_host_set_jianpin(host, 2) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation
        );
        assert!(unsafe { engine_config(host) }.jianpin_enabled);
        unsafe { lx_host_destroy(host) };
    }

    /// `lx_host_current_frame`：只读返回当前已发布帧；不推进 generation、不重发布、
    /// 不触发维护，且对 null 参数 fail-closed 且不改写 `*out_frame`。
    #[test]
    fn current_frame_is_read_only_snapshot() {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let frame = unsafe { feed(host, "nh") };
        let published_generation = unsafe { (*frame).generation };
        let expected_texts = unsafe { published_texts(frame) };
        let generation = unsafe { (*host.cast::<LxHostInner>()).generation };

        let mut current: *const LxFrame = ptr::null();
        assert_eq!(
            unsafe { lx_host_current_frame(host, &mut current) },
            LxStatus::Ok
        );
        assert!(!current.is_null());
        assert_eq!(unsafe { (*current).generation }, published_generation);
        assert_eq!(unsafe { (*current).session_id }, unsafe {
            (*frame).session_id
        });
        assert_eq!(unsafe { published_texts(current) }, expected_texts);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation,
            "只读入口不得推进 generation"
        );

        // 再次读取返回同一指针：入口不发布、不复位、不重新物化候选。
        let mut again: *const LxFrame = ptr::null();
        assert_eq!(
            unsafe { lx_host_current_frame(host, &mut again) },
            LxStatus::Ok
        );
        assert_eq!(again, current);
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation
        );

        // null 参数：fail-closed 且不改写 `*out_frame`。
        let sentinel = current;
        let mut untouched: *const LxFrame = sentinel;
        assert_eq!(
            unsafe { lx_host_current_frame(ptr::null_mut(), &mut untouched) },
            LxStatus::InvalidArgument
        );
        assert_eq!(untouched, sentinel);
        assert_eq!(
            unsafe { lx_host_current_frame(host, ptr::null_mut()) },
            LxStatus::InvalidArgument
        );
        unsafe { lx_host_destroy(host) };
    }
}
