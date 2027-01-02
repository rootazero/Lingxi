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
use std::ffi::CString;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use dict::distribution::{
    DistributionAdapter, FileIdentity, ImportedResource, VerificationReceipt,
};
use dict::manifest::LexiconKind;
use dict::wubi::Wubi86Table;
#[cfg(test)]
use engine::MaintainOutcome;
use engine::{Base, Candidate, Engine, EngineConfig, Error, Frame, InputScheme, KeyEvent};
use learning::{FileLearner, LearnerConfig};
use pinyin::FuzzyMask;
use statistics::{EnglishCommitKind, StatisticsDate, UsageDelta};

use crate::abi::{
    LX_ABI_VERSION, LX_DICTIONARY_INFO_VERSION, LX_FUZZY_MASK_ALL, LX_HOST_CONFIG_VERSION,
    LX_HOST_CONFIG_VERSION_V2, LX_HOST_CONFIG_VERSION_V3, LX_HOST_CONFIG_VERSION_V4,
    LX_LEARNING_STATISTICS_VERSION, LX_MAX_CANDIDATES_LIMIT, LX_PAGE_SIZE_LIMIT,
    LX_SCHEME_INFO_VERSION, LX_SETTINGS_RESTART_REQUIRED, LX_SETTINGS_RUNTIME_MUTABLE,
    LX_SETTINGS_VERSION, LxBytes, LxDictionaryInfo, LxEvent, LxFrame, LxHostConfig,
    LxHostDistributionV1, LxHostSettings, LxLearningStatistics, LxSchemeInfo, LxSliceRequest,
    LxSliceResult, LxStatus, LxViewRequest,
};
use crate::decode::{DecodedEvent, decode_event, decode_slice_request, decode_view_request};
use crate::frame::FrameStore;
use crate::slice::SliceStore;

type PanicHook = Box<dyn Fn(&std::panic::PanicHookInfo<'_>) + Send + Sync + 'static>;

struct SavedPanicHook {
    active: usize,
    previous: std::sync::Arc<PanicHook>,
}

/// 串行化 `ffi_guard` 期间的 process-global panic hook swap。
///
/// pgm 约束（Track A）：同一 host handle 由宿主单条串行队列驱动，guard 调用不会重叠；
/// 该 Mutex 只是防御意外的重入，并确保「取旧 hook → 装 no-op hook → catch_unwind →
/// 恢复旧 hook」这一窗口内不会与其他 guard 交错。锁被 poison（此前持锁的 guard 内
/// panic——闭包体已被完整捕获，正常不会发生）时取回内部 guard，避免把已 containment 的
/// panic 升级成二次 panic/UB。
/// The same lock serializes saved hook ownership transitions, never the saved read itself.
static PANIC_HOOK_SERIAL: Mutex<Option<SavedPanicHook>> = Mutex::new(None);

thread_local! {
    static SUPPRESS_FFI_PANIC: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

fn with_thread_panic_suppressed<F, R>(f: F, on_panic: R) -> R
where
    F: FnOnce() -> R,
    R: Copy,
{
    let previous = SUPPRESS_FFI_PANIC.with(|flag| flag.replace(true));
    let value = catch_unwind(AssertUnwindSafe(f)).unwrap_or(on_panic);
    SUPPRESS_FFI_PANIC.with(|flag| flag.set(previous));
    value
}

fn saved_ffi_guard<F, R>(f: F, on_panic: R) -> R
where
    F: FnOnce() -> R,
    R: Copy,
{
    {
        let mut state = PANIC_HOOK_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(saved) = state.as_mut() {
            saved.active += 1;
        } else {
            let previous = std::sync::Arc::new(std::panic::take_hook());
            let original = previous.clone();
            std::panic::set_hook(Box::new(move |info| {
                if !SUPPRESS_FFI_PANIC
                    .try_with(|flag| flag.get())
                    .unwrap_or(false)
                {
                    original(info);
                }
            }));
            *state = Some(SavedPanicHook {
                active: 1,
                previous,
            });
        }
    }

    let value = with_thread_panic_suppressed(f, on_panic);

    let mut state = PANIC_HOOK_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(saved) = state.as_mut() {
        saved.active -= 1;
        if saved.active == 0
            && let Some(saved) = state.take()
        {
            // take_hook waits for in-flight callbacks; dropping the dispatcher releases its Arc.
            drop(std::panic::take_hook());
            let previous: PanicHook = match std::sync::Arc::try_unwrap(saved.previous) {
                Ok(previous) => previous,
                // Another library could have taken the installed dispatcher and kept it alive.
                Err(previous) => Box::new(move |info| previous(info)),
            };
            std::panic::set_hook(previous);
        }
    }
    value
}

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
    let serial = match PANIC_HOOK_SERIAL.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    };

    // A live saved call can panic concurrently. Swapping via take_hook would temporarily
    // expose the default hook, so keep the dispatcher installed and suppress on this thread.
    if serial.is_some() {
        return with_thread_panic_suppressed(f, on_panic);
    }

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

const LX_HANDLE_KIND_KEYBOARD: u64 = 0x4c58_484f_5354_3131;

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LxHandleHeader {
    pub(crate) kind: u64,
}

/// 不透明宿主句柄。C 侧只持有其指针，看不到内部布局；由 [`lx_host_create`] 分配、
/// [`lx_host_destroy`] 释放。内部实际类型是私有的 `LxHostInner`。
pub struct LxHost {
    _private: [u8; 0],
}

/// 句柄背后的真实状态。`engine` 已通过 `Engine::with_learner` 持有可选的学习器，
/// 因此这里**不再**单独保存 learner 字段。
#[repr(C)]
pub(crate) struct LxHostInner {
    pub(crate) header: LxHandleHeader,
    pub(crate) engine: Engine,
    /// 当前 active source 的绝对路径（legacy 模式为基础词库文件，catalog 模式为 catalog root）。
    /// CString 堆缓冲稳定，供 `lx_host_dictionary_info` 借用。
    source_path: CString,
    wubi86_identity: Option<Wubi86Identity>,
    /// 创建时是否启用了 learner（只影响查询结果，学习器本身由 engine 持有）。
    has_learner: bool,
    l2_input: Option<l2::L2Input>,
    #[cfg(test)]
    local_context_profile_approved: Option<bool>,
    l2_overlay: Option<crate::ai_wire::l2_overlay::L2OverlayView>,
    /// 展示拼音 owned 借用缓冲（`lx_host_display_pinyin`）；只与 `display_pinyin_generation`
    /// 相同 generation 时复用，不改任何结构体尺寸/布局。
    display_pinyin_scratch: Vec<u8>,
    display_pinyin_generation: Option<u64>,
    /// Promoted view handed to Swift (see `host::l2::PromotedL2View`).
    promoted_l2: Option<l2::PromotedL2View>,
    /// Structured AI decision for the pending L2 request (a claim, not authority).
    l2_claim: Option<l2::PendingL2Claim>,
    /// UI-reported first-row candidate count, bound to the generation it was
    /// measured for. Pure display metric: never reorders candidates, never bumps
    /// the generation, cleared by `invalidate_candidates`.
    reported_first_row: Option<(u64, u32)>,
    l2_decision_consumed: bool,
    /// Calibration + budget for promotion; absent/unreached = promotion refused.
    promotion_calibration: Option<ai::PromotionRiskProfile>,
    promotion_budget: ai::PromotionBudget,
    promotion_rules: Vec<ai::DisambiguationRule>,
    pub(crate) statistics: statistics::StatisticsStore,
    pub(crate) statistics_day: statistics::DayKey,
    deferred_statistics: Option<DeferredStatistics>,
    selection_usage: Option<DeferredStatistics>,
    pub(crate) exposure_generation: u64,
    pub(crate) exposed_words: std::collections::BTreeSet<String>,
    store: FrameStore,
    auxiliary: auxiliary::AuxiliaryStore,
    session_id: u64,
    pub(crate) generation: u64,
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
    /// L2 promotion 的**唯一**展示投影表（`None` = 走原始 L1 基线）。
    /// 它不写 `display_to_base` / `mixed_v2_active`，因此 L2 注册与 mixed_v2 语义不变。
    l2_projection: Option<l2_promotion::L2PromotionProjection>,
    /// 最近发布的帧是否使用提升槽位。撤销投影不代表宿主已刷新。
    published_projection: bool,
    /// 已被 gate 授予、尚未 apply 的 promotion（每输入最多 apply 一次）。
    l2_pending_promotion: Option<l2_promotion::PendingPromotion>,
    /// 投影 `display_revision` 单调计数器（0 = 从未分配，永不复用）。
    projection_revision_floor: u64,
    /// 投影槽位 opaque stable id 单调计数器（0 = 从未分配，永不复用）。
    projection_stable_id_floor: u64,
    /// promotion readiness / snapshot 的 owned wire 借用缓冲；下一次同 handle 调用或
    /// 下一次编码都会覆盖它（与 `display_pinyin_scratch` 同一借用规范）。
    projection_scratch: Vec<u8>,
    /// 宿主注入的最近事件时间（`now_ms`），仅用于投影超时判定。
    last_event_ms: u64,
    expression_output_generation: Option<u64>,
    /// 导航 epoch：任何导航（即使没有改变高亮）都递增，冻结迟到的 apply。
    navigation_epoch: u64,
    /// 风险维度测量状态。生产恒为 `Unmeasured`（= 拒绝），只有测试构造的已验证
    /// 证据才会改成 `MeasuredClear`；没有任何公开 API 能把它放开。
    promotion_risk_runner_up: ai::RiskSignal,
    promotion_risk_habit: ai::RiskSignal,
    promotion_risk_sensitive: ai::RiskSignal,
    /// Unified utility session state; it is additive to the legacy keyboard frame state.
    pub(crate) utilities: engine::utilities::UtilitySession,
    pub(crate) utilities_frame: crate::utilities_abi::LxUtilitiesFrameV1,
    pub(crate) utilities_payload: Vec<u8>,
    #[cfg(test)]
    maintain_override: Option<Result<MaintainOutcome, LxStatus>>,
    #[cfg(test)]
    candidate_override: Option<Vec<Candidate>>,
    #[cfg(test)]
    candidate_materialization_count: usize,
}

pub mod auxiliary;
mod l2;
mod local_context_score;
mod local_decode;
pub mod resources;
pub(crate) mod selection_intent;
pub use selection_intent::{
    lx_host_finish_selection, lx_host_process_deferred, lx_host_process_with_selection_intent,
    lx_host_select_wubi_checked_deferred, lx_host_set_selection_threshold,
};
pub(crate) mod l2_promotion;
pub(crate) mod l2_promotion_apply;
mod mixed_navigation;
mod selection;
pub(crate) use selection::PreparedV2View;
use selection::{TrustedTarget, TrustedTargetKind};

struct DeferredStatistics {
    day: statistics::DayKey,
    usage: Option<(u64, UsageDelta)>,
}

impl LxHostInner {
    pub(crate) fn is_wubi86(&self) -> bool {
        self.engine.active_scheme() == &engine::EngineScheme::Wubi86
    }

    /// 丢弃当前候选快照。调用任何会触碰 engine / learner 的 mutator 前必须执行。
    /// 同时推进 host 所有的完整候选集身份（Task 4 切片 4b）。
    fn invalidate_candidates(&mut self) {
        self.cancel_pending_selection();
        self.invalidate_l2();
        // 首行是“本 frame 的展示度量”，与候选表同寿命：新 frame/失效即清空。
        self.reported_first_row = None;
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
        self.handle_key_with_intent(key, is_escape, engine::SelectionIntent::Passive)
    }

    fn handle_key_with_intent(
        &mut self,
        key: KeyEvent,
        is_escape: bool,
        intent: engine::SelectionIntent,
    ) -> Result<(*const LxFrame, Option<String>), LxStatus> {
        if self.is_wubi86()
            && matches!(key, KeyEvent::Char(ch) if !self.engine.keys().is_empty() && (ch == b'z' || self.engine.keys().len() >= 4))
        {
            return self.publish().map(|frame| (frame, None));
        }
        let keys_before = self.engine.keys().to_vec();
        let segments_before = self.engine.segment_count();
        let auxiliary_before = self.engine.auxiliary_snapshot();
        self.invalidate_candidates();
        self.generation = self.generation.wrapping_add(1);
        if matches!(
            key,
            KeyEvent::Char(_) | KeyEvent::Backspace | KeyEvent::Escape | KeyEvent::Enter
        ) {
            self.engine.set_utility_candidates(Vec::new(), None);
        }
        let mut engine_frame = self.engine.handle_with_all_candidates(key, intent);
        let context = engine::utilities::UtilityContext {
            now_ms: self.last_event_ms,
            target_token: self.utilities.target_token(),
            secure: false,
        };
        if self.engine.active_scheme() != &engine::EngineScheme::Wubi86
            && self.engine.auxiliary_snapshot().code.is_empty()
        {
            self.utilities.finish_input(&mut self.engine, context);
            self.utilities.apply_inline_candidates(&mut engine_frame);
        }
        self.finish_key_transaction(
            engine_frame,
            &keys_before,
            segments_before,
            &auxiliary_before,
            is_escape,
        )
    }

    fn finish_key_transaction(
        &mut self,
        mut engine_frame: Frame,
        keys_before: &[u8],
        segments_before: usize,
        auxiliary_before: &engine::AuxiliarySnapshot,
        is_escape: bool,
    ) -> Result<(*const LxFrame, Option<String>), LxStatus> {
        let candidates = std::mem::take(&mut engine_frame.candidates);
        #[cfg(test)]
        let candidates = self.candidate_override.take().unwrap_or(candidates);
        self.cache_candidates(candidates);
        self.preedit.clone_from(&engine_frame.preedit);
        self.truncated = engine_frame.truncated;
        if is_escape
            || keys_before != self.engine.keys()
            || segments_before != self.engine.segment_count()
            || auxiliary_before != &self.engine.auxiliary_snapshot()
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
        if self.is_wubi86() {
            return Ok(false);
        }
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
        if self.is_wubi86() {
            return Err(LxStatus::StaleResult);
        }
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
            self.cache_candidates(candidates);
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

    /// Reuse the full list already computed by the key transaction, or materialize on demand.
    fn cache_candidates(&mut self, candidates: Vec<Candidate>) {
        self.cached_candidate_snapshot = Some(candidates);
        #[cfg(test)]
        {
            self.candidate_materialization_count =
                self.candidate_materialization_count.saturating_add(1);
        }
    }

    /// 当前有效展示窗宽：精确 view 激活时 45，否则 `min(page_size, 45)`。
    fn window_limit(&self) -> u32 {
        self.view_limit.max(self.page_size.min(45))
    }

    /// 取当前合法高亮，用于把 Space 映射成绝对 Select。
    fn current_selection(&mut self) -> Result<Option<u32>, LxStatus> {
        let total = self.display_total()?;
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
    /// 来自同一份完整候选列表（绝对下标空间）上的 `[start, end)` 切片；按键事务直接移入
    /// 该列表，只有尚未物化时才调用 `Engine::candidates`。`has_more` 表示切片之后是否仍有候选。
    /// 其余引擎字段（preedit /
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
        // 星标不改变候选表、分页或高亮。
        let total = self.display_total()?;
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

        if engine_frame.commit.is_some() {
            self.expression_output_generation = engine_frame
                .confirmed_expression
                .as_ref()
                .map(|_| self.generation);
        }
        let mut frame = engine_frame.clone();
        if let Some(usage) = frame.usage.take() {
            if let Some(transaction) = self.deferred_statistics.as_mut() {
                transaction.usage = Some((self.generation, usage));
            } else if self.statistics_day != 0 {
                self.statistics.record_usage(self.statistics_day, usage);
            }
        }
        frame.candidates = self.display_window(0, total)?;
        self.auxiliary.freeze(
            &self.engine,
            &frame,
            self.generation,
            self.window_start,
            (end - start) as u32,
        );
        frame.candidates = frame.candidates.drain(start..end).collect();
        frame.has_more = end < total;
        let engine = &self.engine;
        let store = &mut self.store;
        self.published_projection = self.l2_projection.is_some();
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
        let total = self.display_total()?;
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
        let total = self.display_total()?;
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

unsafe fn read_text(bytes: LxBytes) -> Result<String, LxStatus> {
    if bytes.len == 0 {
        return Ok(String::new());
    }
    if bytes.ptr.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let raw = unsafe { slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
    let text = core::str::from_utf8(raw).map_err(|_| LxStatus::InvalidUtf8)?;
    if text.as_bytes().contains(&0) {
        return Err(LxStatus::InvalidArgument);
    }
    Ok(text.to_owned())
}

#[derive(PartialEq, Eq)]
struct Wubi86Identity {
    id: String,
    sha256: String,
}

struct DistributionSnapshot {
    snapshot: dict::catalog::LexiconSnapshot,
    root: PathBuf,
    base_path: PathBuf,
    sidecars: Vec<(u32, PathBuf)>,
    wubi86: Option<(Wubi86Identity, Arc<Wubi86Table>)>,
}

unsafe fn distribution_snapshot(
    input: *const LxHostDistributionV1,
) -> Result<DistributionSnapshot, LxStatus> {
    if input.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let input = unsafe { &*input };
    if input.version != 1
        || input.size != std::mem::size_of::<LxHostDistributionV1>() as u32
        || input.imported_selection_ids.count > 4096
        || input.imported_count > 4096
        || input.receipts_count > 8192
        || input.sidecars_count > 64
    {
        return Err(LxStatus::InvalidArgument);
    }
    let root =
        unsafe { read_optional_path(input.distribution_root) }?.ok_or(LxStatus::InvalidArgument)?;
    let active = unsafe { read_text(input.active_release_id) }?;
    let active_ref = (!active.is_empty()).then_some(active.as_str());
    let manifest = match input.manifest_bytes.len {
        0 if active_ref.is_none() => &[][..],
        0 => return Err(LxStatus::InvalidArgument),
        _ if input.manifest_bytes.ptr.is_null() => return Err(LxStatus::InvalidArgument),
        // The caller keeps this non-null buffer readable for the call.
        len => unsafe { slice::from_raw_parts(input.manifest_bytes.ptr, len as usize) },
    };
    let previous = unsafe { read_text(input.previous_release_id) }?;
    let previous_ref = (!previous.is_empty()).then_some(previous.as_str());
    let selection = if input.imported_selection_ids.count == 0 {
        Vec::new()
    } else if input.imported_selection_ids.ptr.is_null() {
        return Err(LxStatus::InvalidArgument);
    } else {
        unsafe {
            slice::from_raw_parts(
                input.imported_selection_ids.ptr,
                input.imported_selection_ids.count as usize,
            )
        }
        .iter()
        .map(|value| unsafe { read_text(*value) })
        .collect::<Result<_, _>>()?
    };
    let imported_raw = if input.imported_count == 0 {
        &[][..]
    } else {
        if input.imported.is_null() {
            return Err(LxStatus::InvalidArgument);
        }
        unsafe { slice::from_raw_parts(input.imported, input.imported_count as usize) }
    };
    let receipts_raw = if input.receipts_count == 0 {
        &[][..]
    } else {
        if input.receipts.is_null() {
            return Err(LxStatus::InvalidArgument);
        }
        unsafe { slice::from_raw_parts(input.receipts, input.receipts_count as usize) }
    };
    let mut receipts = Vec::with_capacity(receipts_raw.len());
    for receipt in receipts_raw {
        let release = unsafe { read_text(receipt.release_id) }?;
        receipts.push(VerificationReceipt {
            resource_id: unsafe { read_text(receipt.resource_id) }?,
            release_id: (!release.is_empty()).then_some(release),
            relative_path: unsafe { read_text(receipt.relative_path) }?,
            byte_length: receipt.byte_length,
            sha256: unsafe { read_text(receipt.sha256) }?,
            file_identity: FileIdentity {
                modified_seconds: receipt.modified_seconds,
                modified_nanoseconds: receipt.modified_nanoseconds,
            },
        });
    }
    let mut imported = Vec::with_capacity(imported_raw.len());
    for value in imported_raw {
        let kind_name = match value.kind {
            0 => "base",
            1 => "domain",
            2 => "user",
            3 => "code_table",
            _ => return Err(LxStatus::InvalidArgument),
        };
        let receipt = &value.receipt;
        let release = unsafe { read_text(receipt.release_id) }?;
        imported.push(ImportedResource {
            id: unsafe { read_text(value.id) }?,
            kind: LexiconKind::parse(kind_name).ok_or(LxStatus::InvalidArgument)?,
            path: unsafe { read_optional_path(value.path) }?.ok_or(LxStatus::InvalidArgument)?,
            byte_length: value.byte_length,
            entry_count: value.entry_count,
            receipt: VerificationReceipt {
                resource_id: unsafe { read_text(receipt.resource_id) }?,
                release_id: (!release.is_empty()).then_some(release),
                relative_path: unsafe { read_text(receipt.relative_path) }?,
                byte_length: receipt.byte_length,
                sha256: unsafe { read_text(receipt.sha256) }?,
                file_identity: FileIdentity {
                    modified_seconds: receipt.modified_seconds,
                    modified_nanoseconds: receipt.modified_nanoseconds,
                },
            },
        });
    }
    let sidecars = if input.sidecars_count == 0 {
        &[][..]
    } else {
        if input.sidecars.is_null() {
            return Err(LxStatus::InvalidArgument);
        }
        unsafe { slice::from_raw_parts(input.sidecars, input.sidecars_count as usize) }
    };
    let mut selected_sidecars = Vec::new();
    let mut selected_wubi = None;
    let mut excluded_extensions = Vec::new();
    let mut singleton_roles = std::collections::BTreeSet::new();
    for sidecar in sidecars {
        let id = unsafe { read_text(sidecar.resource_id) }?;
        let path = unsafe { read_optional_path(sidecar.path) }?.ok_or(LxStatus::InvalidArgument)?;
        if sidecar.role == crate::abi::LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION {
            excluded_extensions.push((id, path));
            continue;
        }
        if !matches!(sidecar.role, 2 | 3 | resources::LX_RESOURCE_KIND_WUBI86) {
            return Err(LxStatus::InvalidArgument);
        }
        if !singleton_roles.insert(sidecar.role) {
            return Err(LxStatus::InvalidArgument);
        }
        if sidecar.role == resources::LX_RESOURCE_KIND_WUBI86 {
            selected_wubi = Some((id, path));
            continue;
        }
        if !path.is_file() {
            return Err(LxStatus::NotFound);
        }
        selected_sidecars.push((sidecar.role, path));
    }
    let selected_ids: std::collections::BTreeSet<_> =
        selection.iter().map(String::as_str).collect();
    let imported_ids: std::collections::BTreeSet<_> =
        imported.iter().map(|item| item.id.as_str()).collect();
    if selected_ids.len() != selection.len()
        || selected_ids.iter().any(|id| !imported_ids.contains(id))
    {
        return Err(LxStatus::InvalidArgument);
    }
    let (snapshot, diagnostics) = dict::distribution::build_snapshot_with_extension_exclusions(
        &root,
        manifest,
        active_ref,
        &selection,
        &imported,
        &receipts,
        &excluded_extensions,
    )
    .map_err(|_| LxStatus::Internal)?;
    let official_wubi = if selected_wubi.is_some() {
        DistributionAdapter {
            root: &root,
            manifest_bytes: manifest,
            active_release_id: active_ref,
            previous_release_id: previous_ref,
            imported_selection_ids: &selection,
            imported: &imported,
            receipts: &receipts,
        }
        .wubi86_resource()
        .map_err(|_| LxStatus::InvalidArgument)?
    } else {
        None
    };
    let wubi86 = match (official_wubi, selected_wubi) {
        (None, None) => None,
        (Some(official), Some((id, path))) if id == official.id && path == official.path => {
            let table = Wubi86Table::open(&path)
                .ok()
                .filter(|table| !table.is_empty())
                .ok_or(LxStatus::InvalidArgument)?;
            let identity = Wubi86Identity {
                id,
                sha256: official.sha256,
            };
            Some((identity, Arc::new(table)))
        }
        _ => return Err(LxStatus::InvalidArgument),
    };
    for diagnostic in diagnostics {
        use std::io::Write;
        let _ = writeln!(
            std::io::stderr().lock(),
            "Skipping dictionary extension {diagnostic}"
        );
    }
    let base_path = snapshot
        .enabled()
        .find(|manifest| manifest.kind == LexiconKind::Base)
        .and_then(|manifest| snapshot.payload_path(&manifest.id))
        .map(Path::to_path_buf)
        .ok_or(LxStatus::InvalidArgument)?;
    Ok(DistributionSnapshot {
        snapshot,
        root,
        base_path,
        sidecars: selected_sidecars,
        wubi86,
    })
}

///
/// 只在 `size == 48` 时使用；**不得**把 48 字节的指针直接当 v2/v3 读取尾部字段（会越界）。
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

/// v2 `LxHostConfig` 视图（56 字节）：尾部到 `jianpin_enabled` 为止。
///
/// 只在 `size == 56` 时使用；**不得**把 56 字节的指针直接当 v3 读取偏移 52 之后的字段。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
struct LxHostConfigV2 {
    size: u32,
    version: u32,
    dict_path: LxBytes,
    learn_dir: LxBytes,
    page_size: u32,
    scheme: u32,
    jianpin_enabled: u32,
}

/// v3 `LxHostConfig` 视图（72 字节）：英语路径尚未进入 ABI。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
struct LxHostConfigV3 {
    size: u32,
    version: u32,
    dict_path: LxBytes,
    learn_dir: LxBytes,
    page_size: u32,
    scheme: u32,
    jianpin_enabled: u32,
    max_candidates: u32,
    fuzzy_mask: u32,
    reserved0: u32,
    reserved1: u32,
}

/// v4 `LxHostConfig` 视图（88 字节）：尾部到 `english_path` 为止，emoji 字段尚未进入 ABI。
///
/// 只在 `size == 88` 时使用；**不得**把 88 字节的指针直接当 v5 读取偏移 88 之后的字段。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
struct LxHostConfigV4 {
    size: u32,
    version: u32,
    dict_path: LxBytes,
    learn_dir: LxBytes,
    page_size: u32,
    scheme: u32,
    jianpin_enabled: u32,
    max_candidates: u32,
    fuzzy_mask: u32,
    reserved0: u32,
    reserved1: u32,
    english_path: LxBytes,
}

const V1_SIZE: u32 = core::mem::size_of::<LxHostConfigV1>() as u32;
const V2_SIZE: u32 = core::mem::size_of::<LxHostConfigV2>() as u32;
const V3_SIZE: u32 = core::mem::size_of::<LxHostConfigV3>() as u32;
const V4_SIZE: u32 = core::mem::size_of::<LxHostConfigV4>() as u32;
const V5_SIZE: u32 = core::mem::size_of::<LxHostConfig>() as u32;

// 布局冻结：v1 = 48、v2 = 56（`jianpin_enabled` 在偏移 48）、v3 = 72（`max_candidates`
// 在偏移 52、`fuzzy_mask` 在 56、两个保留字段在 60 / 64）、v4 = 88（`english_path`
// 在偏移 72）、v5 = 112（`emoji_path` 在 88、两个本地候选开关在 104 / 108）。
const _: () = assert!(V1_SIZE == 48);
const _: () = assert!(V2_SIZE == 56);
const _: () = assert!(V3_SIZE == 72);
const _: () = assert!(V4_SIZE == 88);
const _: () = assert!(V5_SIZE == 112);

/// v1 / v2 缺失字段的引擎默认值：与 `EngineConfig::new` 的 `max_candidates` 一致。
const DEFAULT_MAX_CANDIDATES: u32 = LX_MAX_CANDIDATES_LIMIT;

/// 旧版本缺失的可选路径：空 [`LxBytes`]。
const EMPTY_PATH: LxBytes = LxBytes {
    ptr: ptr::null(),
    len: 0,
    _pad: 0,
};

/// 读取并校验 `lx_host_config`（`size` / `version` / `page_size` / `scheme` /
/// `jianpin_enabled` / `max_candidates` / `fuzzy_mask` / 保留位 / 本地候选开关）。
///
/// 版本化读取（settings UI Task 4，2026-10-18；Task 6 v3，2026-10-21；v4 英语接缝，2026-10-24；
/// v5 emoji 与本地候选开关，2026-10-29）：先只读偏移 0 的 `size`，再按**声明长度**选择视图：
/// - `size == 48` 读取 [`LxHostConfigV1`]，要求 `version == LX_ABI_VERSION`；
///   `jianpin_enabled` 取旧宿主语义 1（简拼开），`max_candidates` 取引擎默认 64，
///   `fuzzy_mask` 取 0。
/// - `size == 56` 读取 [`LxHostConfigV2`]，要求 `version == LX_HOST_CONFIG_VERSION_V2`；
///   `max_candidates` 取引擎默认 64，`fuzzy_mask` 取 0。
/// - `size == 72` 读取私有 [`LxHostConfigV3`]，要求 `version == LX_HOST_CONFIG_VERSION_V3`，
///   并校验 `max_candidates ∈ 1..=64`、`fuzzy_mask & !LX_FUZZY_MASK_ALL == 0`、两个保留
///   字段为 0；`english_path` 归一为空。
/// - `size == 88` 读取私有 [`LxHostConfigV4`]，要求 `version == LX_HOST_CONFIG_VERSION_V4`，
///   并执行同样的尾部校验。
/// - `size == 112` 读取公开 [`LxHostConfig`]，要求 `version == LX_HOST_CONFIG_VERSION`，
///   两个本地候选开关只接受 0 / 1。
/// - v1–v4 没有 `emoji_path` 与本地候选开关：路径归一为空，两个开关取 1（默认开）。
/// - 其余 `size`，或 `size` / `version` 不匹配 ⇒ `Err(InvalidArgument)`。
///
/// 任何路径都只按声明 `size` 读取，绝不读边界外内存；`size` 是调用方声明，本函数不据此
/// 推断缓冲区真实长度（调用方仍须保证可读）。路径字节由 [`read_optional_path`] 在创建时
/// 校验；非法 `emoji_path` 只禁用 emoji，不在这里拒绝整个配置。
///
/// 返回值只是 Rust 侧的解码载体，**不是**归一化的 v5 视图：`size` / `version` 原样保留
/// 调用方声明的值（v1 返回 `48` / `LX_ABI_VERSION`，v4 返回 `88` /
/// `LX_HOST_CONFIG_VERSION_V4`，v5 返回 `112` / `LX_HOST_CONFIG_VERSION`），
/// 被补齐的只有缺失字段。下游不得把返回值当作 112 字节的 v5 布局回写缓冲区，也不得越过
/// 声明 `size` 推断缓冲区真实长度。
/// # Safety
/// `config` 非空时必须指向一个 `LxHostConfig`（至少 `size` 字段可读）。
unsafe fn read_config(config: *const LxHostConfig) -> Result<LxHostConfig, LxStatus> {
    if config.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // 先只读 declared size，避免从可能更短的缓冲区整块读取。
    let declared = unsafe { ptr::read_unaligned(config.cast::<u32>()) };
    let expected_version = match declared {
        V1_SIZE => LX_ABI_VERSION,
        V2_SIZE => LX_HOST_CONFIG_VERSION_V2,
        V3_SIZE => LX_HOST_CONFIG_VERSION_V3,
        V4_SIZE => LX_HOST_CONFIG_VERSION_V4,
        V5_SIZE => LX_HOST_CONFIG_VERSION,
        _ => return Err(LxStatus::InvalidArgument),
    };
    if unsafe { ptr::read_unaligned(config.cast::<u32>().add(1)) } != expected_version {
        return Err(LxStatus::InvalidArgument);
    }
    let cfg = match declared {
        V1_SIZE => {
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
                max_candidates: DEFAULT_MAX_CANDIDATES,
                fuzzy_mask: 0,
                reserved0: 0,
                reserved1: 0,
                english_path: EMPTY_PATH,
                emoji_path: EMPTY_PATH,
                english_candidates_enabled: 1,
                emoji_candidates_enabled: 1,
            }
        }
        V2_SIZE => {
            let v2 = unsafe { ptr::read_unaligned(config.cast::<LxHostConfigV2>()) };
            LxHostConfig {
                size: v2.size,
                version: v2.version,
                dict_path: v2.dict_path,
                learn_dir: v2.learn_dir,
                page_size: v2.page_size,
                scheme: v2.scheme,
                jianpin_enabled: v2.jianpin_enabled,
                max_candidates: DEFAULT_MAX_CANDIDATES,
                fuzzy_mask: 0,
                reserved0: 0,
                reserved1: 0,
                english_path: EMPTY_PATH,
                emoji_path: EMPTY_PATH,
                english_candidates_enabled: 1,
                emoji_candidates_enabled: 1,
            }
        }
        V3_SIZE => {
            let v3 = unsafe { ptr::read_unaligned(config.cast::<LxHostConfigV3>()) };
            LxHostConfig {
                size: v3.size,
                version: v3.version,
                dict_path: v3.dict_path,
                learn_dir: v3.learn_dir,
                page_size: v3.page_size,
                scheme: v3.scheme,
                jianpin_enabled: v3.jianpin_enabled,
                max_candidates: v3.max_candidates,
                fuzzy_mask: v3.fuzzy_mask,
                reserved0: v3.reserved0,
                reserved1: v3.reserved1,
                english_path: EMPTY_PATH,
                emoji_path: EMPTY_PATH,
                english_candidates_enabled: 1,
                emoji_candidates_enabled: 1,
            }
        }
        V4_SIZE => {
            let v4 = unsafe { ptr::read_unaligned(config.cast::<LxHostConfigV4>()) };
            LxHostConfig {
                size: v4.size,
                version: v4.version,
                dict_path: v4.dict_path,
                learn_dir: v4.learn_dir,
                page_size: v4.page_size,
                scheme: v4.scheme,
                jianpin_enabled: v4.jianpin_enabled,
                max_candidates: v4.max_candidates,
                fuzzy_mask: v4.fuzzy_mask,
                reserved0: v4.reserved0,
                reserved1: v4.reserved1,
                english_path: v4.english_path,
                // v4 宿主没有 emoji 字段：旧语义为两个本地候选都开、无 emoji 资源。
                emoji_path: EMPTY_PATH,
                english_candidates_enabled: 1,
                emoji_candidates_enabled: 1,
            }
        }
        // 首个 match 已排除其余 size：这里只剩 v5（112 字节）。
        _ => unsafe { ptr::read_unaligned(config) },
    };
    if !(1..=LX_PAGE_SIZE_LIMIT).contains(&cfg.page_size)
        || cfg.jianpin_enabled > 1
        || !(1..=LX_MAX_CANDIDATES_LIMIT).contains(&cfg.max_candidates)
        || cfg.fuzzy_mask & !LX_FUZZY_MASK_ALL != 0
        || cfg.reserved0 != 0
        || cfg.reserved1 != 0
        || cfg.english_candidates_enabled > 1
        || cfg.emoji_candidates_enabled > 1
    {
        return Err(LxStatus::InvalidArgument);
    }
    Ok(cfg)
}

/// `u32` 位图 → 引擎 [`FuzzyMask`]；调用方已保证未定义位为 0。
fn fuzzy_mask_from_bits(bits: u32) -> FuzzyMask {
    pinyin::FUZZY_RULES
        .into_iter()
        .fold(FuzzyMask::NONE, |mask, rule| {
            mask.with(rule, bits & (1 << rule as u32) != 0)
        })
}

/// 引擎 [`FuzzyMask`] → `u32` 位图（`LxHostSettings.fuzzy_mask` 的唯一编码）。
fn fuzzy_mask_bits(mask: FuzzyMask) -> u32 {
    pinyin::FUZZY_RULES.into_iter().fold(0, |bits, rule| {
        bits | (u32::from(mask.contains(rule)) << rule as u32)
    })
}

/// `scheme` 编码（spec §3.4，与 settings UI 的固定顺序一致）：
/// `0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、`4 = sogou`、
/// `5 = abc`、`6 = jiajia`、`7 = ziguang`、`8 = ninekey`；其余值返回 `InvalidArgument`。
///
/// 编码是独立、append-only 的宿主 ABI，不得跟随 UI 展示顺序重排；真正的方案解析仍由
/// pinyin 的协议名表决定（`InputScheme::by_name`），新增方案必须追加到此数组末尾。
const SCHEME_NAMES: [&str; 9] = [
    "quanpin",
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
    "ninekey",
];
fn scheme_from(code: u32) -> Result<InputScheme, LxStatus> {
    let name = usize::try_from(code)
        .ok()
        .and_then(|index| SCHEME_NAMES.get(index))
        .ok_or(LxStatus::InvalidArgument)?;
    InputScheme::by_name(name).ok_or(LxStatus::Internal)
}

/// `InputScheme` → 冻结编码（[`scheme_from`] 的逆）。
///
/// `InputScheme` 的实现保证可返回自身协议名（`canonical_name`），而协议名一定在
/// [`SCHEME_NAMES`] 里；仍以安全阀形式给出 `0`（quanpin）作为不可能路径的兜底，避免
/// 在任何情况下 panic 穿过 ABI。
fn scheme_code(scheme: InputScheme) -> u32 {
    scheme
        .canonical_name()
        .and_then(|name| SCHEME_NAMES.iter().position(|known| *known == name))
        .and_then(|index| u32::try_from(index).ok())
        .unwrap_or(0)
}

/// `DecodedEvent` → 引擎 `KeyEvent`；导航与 `Reset` 由 FFI 层直接处理，返回 `None`。
fn key_event(event: DecodedEvent) -> Option<KeyEvent> {
    match event {
        DecodedEvent::Char { ch, .. } => Some(KeyEvent::Char(ch)),
        DecodedEvent::Digit { digit, .. } => Some(KeyEvent::Digit(digit)),
        DecodedEvent::SelectPinyin { index, .. } => Some(KeyEvent::SelectPinyin(index)),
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

/// 事件携带的宿主注入时间（`now_ms`）；导航/按键共用同一来源。
fn event_now_ms(event: &DecodedEvent) -> u64 {
    match event {
        DecodedEvent::Char { now_ms, .. }
        | DecodedEvent::Digit { now_ms, .. }
        | DecodedEvent::SelectPinyin { now_ms, .. }
        | DecodedEvent::Backspace { now_ms }
        | DecodedEvent::Space { now_ms }
        | DecodedEvent::Enter { now_ms }
        | DecodedEvent::Select { now_ms, .. }
        | DecodedEvent::MoveSelection { now_ms, .. }
        | DecodedEvent::MovePage { now_ms, .. }
        | DecodedEvent::Escape { now_ms }
        | DecodedEvent::Reset { now_ms } => *now_ms,
    }
}

/// 建立宿主的实现体（无领域词典）。返回待写入 `*out_host` 的句柄，或非 `OK` 状态。
///
/// 等价于 [`create_impl_with_domain`] 传 `None`：`lx_host_create` 的既有行为与 ABI
/// （v1–v4 配置）保持不变。
///
/// # Safety
/// `config` 指向合法 `lx_host_config`（或 null）。
unsafe fn create_impl(config: *const LxHostConfig) -> Result<*mut LxHost, LxStatus> {
    unsafe { create_impl_with_domain(config, None) }
}

/// 建立宿主的实现体，可选挂上独立领域词典。
///
/// `learn_dir` 为空 ⇒ 不启用 learner；否则用 [`FileLearner::open`] 建立学习器并交给
/// `Engine::with_learner`（引擎持有它，宿主不另存字段）。
///
/// `domain` 为 `None` ⇒ 只加载 base（与旧入口完全一致）；`Some(path)` ⇒ 走
/// [`Base::open_with_domain`]，领域词典只贡献词条、不装语言模型。路径已由调用方校验
/// 为绝对路径，这里只做「是否存在」的检查，把缺失归为 `NOT_FOUND`（与 base 的
/// `Error::Io` 映射一致）。
///
/// # Safety
/// `config` 指向合法 `lx_host_config`（或 null）；`domain` 已由 `read_optional_path` 校验。
unsafe fn create_impl_with_domain(
    config: *const LxHostConfig,
    domain: Option<&Path>,
) -> Result<*mut LxHost, LxStatus> {
    #[cfg(test)]
    panic_hook::hit(panic_hook::CREATE);
    let cfg = unsafe { read_config(config) }?;
    let dict_path = match unsafe { read_optional_path(cfg.dict_path) }? {
        Some(path) => path,
        // 词库路径必填：空同样视为参数错误。
        None => return Err(LxStatus::InvalidArgument),
    };
    let learn_dir = unsafe { read_optional_path(cfg.learn_dir) }?;
    // v4 carries the optional English resource path. EnglishIndex is fail-closed: a missing
    // or malformed English resource becomes an empty layer and never blocks Chinese creation.
    let english_path = unsafe { read_optional_path(cfg.english_path) }?;
    // v5 emoji is optional decoration: an unusable path (null, non-UTF-8, NUL, relative) only
    // disables emoji and never rejects the Chinese/English host.
    let emoji_path = unsafe { read_optional_path(cfg.emoji_path) }.ok().flatten();
    if cfg.scheme == crate::abi::LX_SCHEME_WUBI86 {
        return Err(LxStatus::NotFound);
    }
    let scheme = scheme_from(cfg.scheme)?;
    let has_learner = learn_dir.is_some();
    // 词库路径在 v2 起已通过 `read_optional_path` 校验为 UTF-8 且不含 NUL，故 `CString::new`
    // 只会在内部布局异常时失败（保守返回参数错误）。
    let dict_path_c = match CString::new(dict_path.to_string_lossy().as_bytes()) {
        Ok(path) => path,
        Err(_) => return Err(LxStatus::InvalidArgument),
    };

    let domain_paths = domain
        .into_iter()
        .flat_map(|path| {
            path.to_string_lossy()
                .split('\n')
                .map(PathBuf::from)
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    // 领域词典缺失按「词库不可用」上报，而不是悄悄退化成纯 base：宿主显式传了路径，
    // 静默忽略会让用户以为领域词已生效。
    if domain_paths.iter().any(|path| !path.is_file()) {
        return Err(LxStatus::NotFound);
    }
    let domain_refs = domain_paths
        .iter()
        .map(PathBuf::as_path)
        .collect::<Vec<_>>();
    let mut base = match Base::open_with_domains(&dict_path, &domain_refs) {
        Ok(base) => base,
        // 缺失/不可读的文件归为 NOT_FOUND；其余载入失败是内部错误。
        Err(Error::Io(_)) => return Err(LxStatus::NotFound),
        Err(_) => return Err(LxStatus::Internal),
    };
    if let Some(path) = english_path.as_deref() {
        base = base.with_english_path(path);
    }
    // EmojiIndex is fail-closed too: missing or malformed resources leave emoji disabled.
    if let Some(path) = emoji_path.as_deref() {
        base = base.with_emoji_path(path);
    }
    let mut engine_config = EngineConfig::new(scheme);
    // settings UI Task 4 / Task 6：解码后的开关直接写入 EngineConfig，不在 `LxHostInner`
    // 留镜像字段；`max_candidates` / `fuzzy` 同理（默认值已由 `EngineConfig::new` 给出）。
    engine_config.jianpin_enabled = cfg.jianpin_enabled != 0;
    engine_config.max_candidates = cfg.max_candidates as usize;
    engine_config.fuzzy = fuzzy_mask_from_bits(cfg.fuzzy_mask);
    engine_config.english_candidates_enabled = cfg.english_candidates_enabled != 0;
    engine_config.emoji_candidates_enabled = cfg.emoji_candidates_enabled != 0;
    let mut engine = Engine::new(base, engine_config);
    if let Some(ref dir) = learn_dir {
        engine = engine.with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    }

    let inner = LxHostInner {
        header: LxHandleHeader {
            kind: LX_HANDLE_KIND_KEYBOARD,
        },
        engine,
        source_path: dict_path_c,
        wubi86_identity: None,
        has_learner,
        l2_input: None,
        #[cfg(test)]
        local_context_profile_approved: None,
        l2_overlay: None,
        display_pinyin_scratch: Vec::new(),
        auxiliary: auxiliary::AuxiliaryStore::default(),
        display_pinyin_generation: None,
        promoted_l2: None,
        l2_claim: None,
        reported_first_row: None,
        l2_decision_consumed: false,
        promotion_calibration: None,
        promotion_budget: ai::PromotionBudget::default(),
        promotion_rules: ai::DISAMBIGUATION_RULES.to_vec(),
        statistics: learn_dir.as_deref().filter(|dir| dir.is_dir()).map_or_else(
            || statistics::StatisticsStore::in_memory(None),
            |dir| {
                let levels = english_path
                    .as_deref()
                    .map(|p| p.with_file_name("levels-en.tsv"));
                statistics::StatisticsStore::open(dir, levels.as_deref())
            },
        ),
        statistics_day: 0,
        deferred_statistics: None,
        selection_usage: None,
        exposure_generation: u64::MAX,
        exposed_words: std::collections::BTreeSet::new(),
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
        l2_projection: None,
        published_projection: false,
        l2_pending_promotion: None,
        projection_revision_floor: 0,
        projection_stable_id_floor: 0,
        projection_scratch: Vec::new(),
        last_event_ms: 0,
        expression_output_generation: None,
        navigation_epoch: 0,
        promotion_risk_runner_up: ai::RiskSignal::UNMEASURED,
        promotion_risk_habit: ai::RiskSignal::UNMEASURED,
        promotion_risk_sensitive: ai::RiskSignal::UNMEASURED,
        utilities: engine::utilities::UtilitySession::new(),
        utilities_frame: crate::utilities_abi::LxUtilitiesFrameV1 {
            version: crate::utilities_abi::LX_UTILITIES_VERSION,
            struct_size: core::mem::size_of::<crate::utilities_abi::LxUtilitiesFrameV1>() as u32,
            revision: 0,
            frame: core::ptr::null(),
            payload: core::ptr::null(),
            payload_len: 0,
            reserved: 0,
        },
        utilities_payload: Vec::new(),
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

/// 建立宿主并挂上可选领域词典（additive 入口，`lx_host_create` 的 ABI/行为不变）。
///
/// `domain_path.len == 0` ⇒ 与 [`lx_host_create`] 完全等价（`ptr` 可为 NULL）。非空时按
/// [`Base::open_with_domain`] 加载独立 `domain.lx`：只贡献词条，不读 `BOFF`/`BSUC`/
/// `SSUC`，也不得伪装成 base 语言模型。
///
/// 校验：空指针 / 非 UTF-8 / 含 NUL / 非绝对路径 ⇒ `INVALID_ARGUMENT`；文件不存在 ⇒
/// `NOT_FOUND`；不是合法 `.lx` ⇒ `INTERNAL_ERROR`。成功时写入 `*out_host`（唯一写入点）。
///
/// # Safety
/// `config` 指向合法 `lx_host_config`（或 null）；`domain_path` 非空时必须指向
/// `domain_path.len` 个可读字节且在本调用期间有效；`out_host` 指向可写的 `*mut LxHost`。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_create_with_domain(
    config: *const LxHostConfig,
    domain_path: LxBytes,
    out_host: *mut *mut LxHost,
) -> LxStatus {
    if out_host.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            // 路径校验在 guard 内进行：`read_optional_path` 会解引用宿主指针。
            let domain = match unsafe { read_optional_path(domain_path) } {
                Ok(domain) => domain,
                Err(status) => return status,
            };
            match unsafe { create_impl_with_domain(config, domain.as_deref()) } {
                Ok(handle) => {
                    // 仅成功时才写入；panic 时本语句不会执行。
                    unsafe { *out_host = handle };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// Refresh the running host from an enabled lexicon catalog.
///
/// The root is an independent absolute UTF-8 path. It does not reinterpret the legacy
/// `LxHostConfig.dict_path`, which remains a base dictionary file path. A changed catalog
/// adoption invalidates all host candidate and projection state, publishes one new frame, and
/// reports the catalog root through `lx_host_dictionary_info`. Same-content adoption is a no-op.
/// Catalog I/O failures map to [`LxStatus::NotFound`]; invalid snapshots map to
/// [`LxStatus::Internal`].
///
/// # Safety
/// `host` must be a live handle returned by [`lx_host_create`] and not yet destroyed. When
/// non-empty, `catalog_root.ptr` must point to `catalog_root.len` readable bytes for this call.
unsafe fn reload_distribution_impl(
    host: *mut LxHost,
    input: *const LxHostDistributionV1,
) -> Result<*const LxFrame, LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let DistributionSnapshot {
        snapshot,
        root,
        base_path,
        sidecars,
        wubi86,
    } = unsafe { distribution_snapshot(input) }?;
    let english_path = sidecars
        .iter()
        .find(|(role, _)| *role == 2)
        .map(|(_, path)| path.as_path());
    let emoji_path = sidecars
        .iter()
        .find(|(role, _)| *role == 3)
        .map(|(_, path)| path.as_path());
    let source_path = CString::new(base_path.to_string_lossy().as_bytes())
        .map_err(|_| LxStatus::InvalidArgument)?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let unchanged_wubi = wubi86.as_ref().is_some_and(|(identity, table)| {
        inner.wubi86_identity.as_ref() == Some(identity) && inner.engine.has_same_wubi86_rows(table)
    });
    let preserve_wubi_frame = inner.is_wubi86() && unchanged_wubi;
    inner
        .engine
        .reload_snapshot_with_sidecars(
            &root,
            &snapshot,
            english_path,
            emoji_path,
            preserve_wubi_frame,
        )
        .map_err(|error| match error {
            Error::InvalidSidecar(_) => LxStatus::InvalidArgument,
            error if error.is_io() => LxStatus::NotFound,
            _ => LxStatus::Internal,
        })?;
    inner.source_path = source_path;
    if preserve_wubi_frame {
        return Ok(inner.store.current());
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    if inner.is_wubi86() {
        let _ = inner.ai.runtime.invalidate_l3_auto();
        crate::translation_utilities::invalidate_mode(inner, inner.last_event_ms);
        inner.utilities.invalidate_input_mode();
    }
    let (identity, table) = wubi86.unzip();
    inner.wubi86_identity = identity;
    let engine_frame = inner.engine.replace_wubi86_table(table);
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.publish_frame(&engine_frame, inner.window_limit())
}

/// Versioned distribution-backed creation. Platform-owned metadata is borrowed for this call.
///
/// # Safety
/// `config` must satisfy the requirements of [`lx_host_create`]. When non-null,
/// `distribution` must point to a readable [`LxHostDistributionV1`] with all
/// nested pointers valid for the declared lengths/counts for this call, and
/// `out_host` must point to writable handle storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_create_v1(
    config: *const LxHostConfig,
    distribution: *const LxHostDistributionV1,
    out_host: *mut *mut LxHost,
) -> LxStatus {
    if out_host.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || match unsafe { create_impl(config) } {
            Ok(host) => match unsafe { reload_distribution_impl(host, distribution) } {
                Ok(_) => {
                    unsafe { *out_host = host };
                    LxStatus::Ok
                }
                Err(status) => {
                    unsafe { drop(Box::from_raw(host.cast::<LxHostInner>())) };
                    status
                }
            },
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// Versioned distribution-backed reload. Failed validation/open leaves the current host intact.
///
/// # Safety
/// `host` must be null or a live, exclusively accessed host handle. When non-null,
/// `distribution` and its nested pointers must satisfy the requirements of [`lx_host_create_v1`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_reload_v1(
    host: *mut LxHost,
    distribution: *const LxHostDistributionV1,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { reload_distribution_impl(host, distribution) } {
            Ok(_) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// Refresh the running host from an enabled lexicon catalog.
unsafe fn reload_catalog_impl(
    host: *mut LxHost,
    catalog_root: LxBytes,
) -> Result<*const LxFrame, LxStatus> {
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let root = unsafe { read_optional_path(catalog_root) }?.ok_or(LxStatus::InvalidArgument)?;
    let source_path =
        CString::new(root.to_string_lossy().as_bytes()).map_err(|_| LxStatus::InvalidArgument)?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let revision_before = inner.engine.l2_registration_stamp().composition_revision;
    let engine_frame = match inner.engine.reload_catalog(&root) {
        Ok(frame) => frame,
        Err(error) => {
            return Err(if error.is_io() {
                LxStatus::NotFound
            } else {
                LxStatus::Internal
            });
        }
    };
    if inner.engine.l2_registration_stamp().composition_revision == revision_before {
        return Ok(inner.store.current());
    }

    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.source_path = source_path;
    inner.publish_frame(&engine_frame, inner.window_limit())
}

/// Refresh the running host from an enabled lexicon catalog.
///
/// This additive entry point leaves all legacy creation APIs and `LxHostConfig` versions
/// unchanged. Failed refreshes do not publish a frame or update dictionary information.
///
/// # Safety
/// `host` must be a live handle returned by [`lx_host_create`] and not yet destroyed. When
/// non-empty, `catalog_root.ptr` must point to `catalog_root.len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_reload_catalog(
    host: *mut LxHost,
    catalog_root: LxBytes,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { reload_catalog_impl(host, catalog_root) } {
            Ok(_) => LxStatus::Ok,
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
    intent: engine::SelectionIntent,
) -> Result<*const LxFrame, LxStatus> {
    #[cfg(test)]
    panic_hook::hit(panic_hook::PROCESS);
    if host.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let decoded = unsafe { decode_event(event) }.map_err(|error| error.status())?;
    // SAFETY: the handle was checked above and is exclusively owned for this call.
    process_decoded(unsafe { &mut *host.cast::<LxHostInner>() }, decoded, intent)
}

fn process_decoded(
    inner: &mut LxHostInner,
    decoded: DecodedEvent,
    intent: engine::SelectionIntent,
) -> Result<*const LxFrame, LxStatus> {
    if intent == engine::SelectionIntent::Explicit
        && !matches!(
            decoded,
            DecodedEvent::Select { .. }
                | DecodedEvent::Space { .. }
                | DecodedEvent::SelectPinyin { .. }
        )
    {
        return Err(LxStatus::InvalidArgument);
    }
    // Reject invalid identities before advancing expression time or revoking the
    // previous write. A revoked projection still gets its existing L1-only refresh.
    let revoked_projection = inner.published_projection && !inner.projection_active();
    match decoded {
        DecodedEvent::Select { index, .. } if !revoked_projection => {
            if inner.is_wubi86() || inner.mixed_v2_active {
                return Err(LxStatus::StaleResult);
            }
            if index as usize >= inner.display_total()? {
                return Err(LxStatus::InvalidArgument);
            }
        }
        DecodedEvent::SelectPinyin { index, .. } => {
            // SAFETY: The store owns the current frame for this exclusive host call.
            if index >= unsafe { (*inner.store.current()).pinyin_choices_count } {
                return Err(LxStatus::InvalidArgument);
            }
        }
        DecodedEvent::Space { .. } if !revoked_projection && inner.mixed_v2_active => {
            return Err(LxStatus::StaleResult);
        }
        DecodedEvent::Enter { .. } if inner.mixed_v2_active => return Err(LxStatus::StaleResult),
        _ => {}
    }
    inner.cancel_pending_selection();
    // 宿主注入的时间仅供投影超时判定；Rust 层不读时钟。
    inner.last_event_ms = event_now_ms(&decoded);
    inner.engine.advance_expression_time(inner.last_event_ms);
    inner.expression_output_generation = None;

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
            inner.published_projection = false;
            let frame = inner.store.clear_with(session_id, generation, 0, 0);
            // 复位帧同样是「当前代」的发布结果：侧视图必须冻结本次复位的空辅助段状态
            // （空码、零行、当前 generation、当前 flags），否则同代 `auxiliary_view`
            // 会以旧侧视图的 generation 判定为 stale。
            inner
                .auxiliary
                .freeze(&inner.engine, &Frame::default(), generation, 0, 0);
            Ok(frame)
        }
        DecodedEvent::Space { .. }
        | DecodedEvent::Select { .. }
        | DecodedEvent::MoveSelection { delta: 0, .. }
            if revoked_projection =>
        {
            // 旧槽位不再有效。只重发 L1，不按旧下标选词，也不冻结刚派发的后续请求。
            inner.publish()
        }
        DecodedEvent::MoveSelection { delta, .. } => {
            // 任意导航都冻结迟到的 apply（即使本次没有真正移动）。
            inner.utilities.freeze_inline();
            inner.navigation_epoch = inner.navigation_epoch.wrapping_add(1);
            inner.freeze_pending_l2();
            if delta == 0 {
                return inner.publish();
            }
            if inner.move_selection(delta)? {
                inner.generation = inner.generation.wrapping_add(1);
                // Navigation changes only the view. Retain published targets, but leave
                // in-flight deliveries bound to their old frame/navigation epoch.
                inner.rebind_projection_generation();
            }
            inner.publish()
        }
        DecodedEvent::MovePage { delta, .. } => {
            inner.utilities.freeze_inline();
            inner.navigation_epoch = inner.navigation_epoch.wrapping_add(1);
            inner.freeze_pending_l2();
            if inner.move_page(delta)? {
                inner.generation = inner.generation.wrapping_add(1);
                inner.rebind_projection_generation();
            }
            inner.publish()
        }
        other => {
            let is_escape = matches!(other, DecodedEvent::Escape { .. });
            let key = match other {
                DecodedEvent::Space { .. } => {
                    let selected = inner.current_selection()?.unwrap_or(0);
                    let index = inner.base_index(selected);
                    if !inner.engine.can_confirm_candidate(index) {
                        return inner.publish();
                    }
                    KeyEvent::Select(index)
                }
                DecodedEvent::Select { index, .. } => {
                    if inner.projection_active() {
                        let target = inner.selection_target(index)?;
                        return inner.commit_target_with_intent(target, intent);
                    }
                    KeyEvent::Select(inner.base_index(index))
                }
                DecodedEvent::Digit { digit, .. } if inner.is_wubi86() => {
                    let Some(slot @ 0..=8) = digit.checked_sub(b'1') else {
                        return inner.publish();
                    };
                    let index = inner.window_start + u32::from(slot);
                    if u32::from(slot) >= inner.window_limit()
                        || index as usize >= inner.display_total()?
                    {
                        return inner.publish();
                    }
                    KeyEvent::Select(inner.base_index(index))
                }
                DecodedEvent::SelectPinyin { index, .. } => KeyEvent::SelectPinyin(index),
                _ => key_event(other).ok_or(LxStatus::InvalidEvent)?,
            };
            inner
                .handle_key_with_intent(key, is_escape, intent)
                .map(|(frame, _)| frame)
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
    // SAFETY: Forward the unchanged legacy pointer/lifetime contract; legacy actions are passive.
    unsafe { lx_host_process_with_selection_intent(host, event, 0, out_frame) }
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
        |text| engine.resolve(text).as_bytes(),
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
    // 范围校验依赖真实展示层 total：已安装 L2 投影时主表可能是 L1 基线 + 1，
    // 必须按投影槽位数校验（`display_total` 内部负责物化完整候选表），
    // 否则末槽 start/highlight 会被无理由拒绝。
    let total = inner.display_total()?;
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
    // 任意 view 请求（含同 tuple）都算一次导航：冻结迟到的 apply。
    inner.navigation_epoch = inner.navigation_epoch.wrapping_add(1);
    inner.freeze_pending_l2();
    if tuple_changed {
        inner.generation = inner.generation.wrapping_add(1);
        inner.rebind_projection_generation();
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
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let wubi = code == crate::abi::LX_SCHEME_WUBI86;
    let scheme = if wubi {
        if !inner.engine.wubi86_ready() {
            return Err(LxStatus::NotFound);
        }
        None
    } else {
        Some(scheme_from(code)?)
    };
    if match (inner.engine.active_scheme(), &scheme) {
        (engine::EngineScheme::Wubi86, None) => true,
        (engine::EngineScheme::Phonetic(current), Some(scheme)) => current.same_behavior(scheme),
        _ => false,
    } {
        inner.publish()?;
        return Ok(());
    }
    if inner.is_wubi86() || wubi {
        let _ = inner.ai.runtime.invalidate_l3_auto();
        crate::translation_utilities::invalidate_mode(inner, inner.last_event_ms);
        inner.utilities.invalidate_input_mode();
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    let engine_frame = if let Some(scheme) = scheme {
        inner.engine.set_scheme(scheme)
    } else {
        inner.engine.set_wubi86().map_err(|_| LxStatus::NotFound)?
    };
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
/// `scheme` 编码：`0 = quanpin`、`1 = xiaohe`、`2 = ziranma`、`3 = microsoft`、
/// `4 = sogou`、`5 = abc`、`6 = jiajia`、`7 = ziguang`、`8 = ninekey`、`9 = wubi86`。
/// `9` 在未装入码表时返回 [`LxStatus::NotFound`]；未知值返回
/// [`LxStatus::InvalidArgument`]。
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

/// Reports whether this host has a validated Wubi 86 table (0 or 1).
/// Like other host calls, this terminates outstanding frame slice and AI borrows.
///
/// # Safety
/// `host` must be null or a live handle. `out_ready` must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_wubi86_ready(host: *mut LxHost, out_ready: *mut u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() || out_ready.is_null() {
                return LxStatus::InvalidArgument;
            }
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            unsafe { out_ready.write(u32::from(inner.engine.wubi86_ready())) };
            LxStatus::Ok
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

/// `set_page_size` 实现体：修改每页候选数并发布按新窗口切分的帧。
///
/// 只影响 FFI 展示层（[`LxHostInner::window_limit`]），不改 engine 配置、不重建候选，因此
/// 不调用 `invalidate_candidates`；展示导航（window / highlight / 精确 view）复位到首屏。
/// 值不变是真 no-op（仍重发当前帧）。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null。
unsafe fn set_page_size_impl(host: *mut LxHost, page_size: u32) -> Result<(), LxStatus> {
    if host.is_null() || !(1..=LX_PAGE_SIZE_LIMIT).contains(&page_size) {
        return Err(LxStatus::InvalidArgument);
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if inner.page_size == page_size {
        inner.publish()?;
        return Ok(());
    }
    inner.page_size = page_size;
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.generation = inner.generation.wrapping_add(1);
    inner.publish()?;
    Ok(())
}

/// 修改每页候选数（settings UI Task 6，2026-10-21）。`page_size` 有效范围 `1..=64`；
/// 超出范围或 `host` 为 null 返回 [`LxStatus::InvalidArgument`] 且不改状态。
///
/// 成功时把重切窗口后的帧写入 `FrameStore`，取帧约定与 [`lx_host_set_scheme`] 相同。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_page_size(host: *mut LxHost, page_size: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { set_page_size_impl(host, page_size) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `set_max_candidates` 实现体：修改候选总数上限并发布新帧。
///
/// 与 [`Engine::set_max_candidates`] 同语义：值不变是真 no-op；值变化时清空未提交合成、
/// 保留 `last_commit` 与学习状态，并复位展示层导航。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null。
unsafe fn set_max_candidates_impl(host: *mut LxHost, max: u32) -> Result<(), LxStatus> {
    if host.is_null() || !(1..=LX_MAX_CANDIDATES_LIMIT).contains(&max) {
        return Err(LxStatus::InvalidArgument);
    }
    let max = max as usize;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if inner.engine.config().max_candidates == max {
        inner.publish()?;
        return Ok(());
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    let engine_frame = inner.engine.set_max_candidates(max);
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.publish_frame(&engine_frame, inner.window_limit())?;
    Ok(())
}

/// 修改候选总数上限（settings UI Task 6）。有效范围 `1..=64`；其余值、null 句柄返回
/// [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`，取帧约定同
/// [`lx_host_set_scheme`]。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_max_candidates(host: *mut LxHost, max: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { set_max_candidates_impl(host, max) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `set_fuzzy_mask` 实现体：安装模糊音位掩码并发布新帧。
///
/// 位序由 `pinyin::FUZZY_RULES` 定义（见 `LX_FUZZY_*`）；未定义位置为 1 视为参数错误。
/// 与 [`Engine::set_fuzzy_mask`] 同语义：值不变是真 no-op；值变化时清空未提交合成。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；可为 null。
unsafe fn set_fuzzy_mask_impl(host: *mut LxHost, mask: u32) -> Result<(), LxStatus> {
    if host.is_null() || mask & !LX_FUZZY_MASK_ALL != 0 {
        return Err(LxStatus::InvalidArgument);
    }
    let fuzzy = fuzzy_mask_from_bits(mask);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if inner.engine.config().fuzzy == fuzzy {
        inner.publish()?;
        return Ok(());
    }
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    let engine_frame = inner.engine.set_fuzzy_mask(fuzzy);
    inner.preedit.clone_from(&engine_frame.preedit);
    inner.truncated = engine_frame.truncated;
    inner.window_start = 0;
    inner.highlight = 0;
    inner.view_limit = 0;
    inner.publish_frame(&engine_frame, inner.window_limit())?;
    Ok(())
}

/// 修改模糊音掩码（settings UI Task 6）。`mask` 只能包含 `LX_FUZZY_*` 定义的位；未定义位、
/// null 句柄返回 [`LxStatus::InvalidArgument`]。成功时把新帧写入 `FrameStore`，取帧约定同
/// [`lx_host_set_scheme`]。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_fuzzy_mask(host: *mut LxHost, mask: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || match unsafe { set_fuzzy_mask_impl(host, mask) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// 学习开关（settings UI Task 6）。`enabled` 只接受 `0` / `1`。
///
/// 拼音系及空合成不改变帧。五笔合成中切换时重排并推进 generation，旧候选身份失效；
/// 如需重绘，紧接着读取 `lx_host_current_frame`。值不变仍为成功 no-op。null 句柄或非法值返回
/// [`LxStatus::InvalidArgument`] 且不改状态。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_learning_enabled(host: *mut LxHost, enabled: u32) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() || enabled > 1 {
                return LxStatus::InvalidArgument;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let enabled = enabled == 1;
            let refresh = inner.is_wubi86()
                && !inner.preedit.is_empty()
                && inner.engine.learning_enabled() != enabled;
            if !enabled {
                inner.cancel_pending_selection();
            }
            inner.engine.set_learning(enabled);
            inner.statistics.set_enabled(enabled);
            if refresh {
                inner.invalidate_candidates();
                inner.generation = inner.generation.wrapping_add(1);
                inner.window_start = 0;
                inner.highlight = 0;
                inner.view_limit = 0;
                if let Err(status) = inner.publish() {
                    return status;
                }
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// 校验调用方提供的输出缓冲区头（`size` / `version`），成功返回 `()`。
///
/// 约定（F5）：调用方先写 `size = sizeof(T)`、`version = LX_*_VERSION`；不匹配即
/// [`LxStatus::InvalidArgument`]，且**不写入任何字段**。
unsafe fn check_out_header(
    out: *const u32,
    expected_size: u32,
    expected_version: u32,
) -> Result<(), LxStatus> {
    if out.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let size = unsafe { ptr::read_unaligned(out) };
    let version = unsafe { ptr::read_unaligned(out.add(1)) };
    if size != expected_size || version != expected_version {
        return Err(LxStatus::InvalidArgument);
    }
    Ok(())
}

/// 读当前运行时设置快照（settings UI Task 6）。只读、不推进 generation、不重发布帧。
///
/// `out_settings` 必须非空，且 `size == sizeof(LxHostSettings)`（48）、
/// `version == LX_SETTINGS_VERSION`；否则返回 [`LxStatus::InvalidArgument`] 且不写入。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_settings` 指向可写缓冲区。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_settings(
    host: *mut LxHost,
    out_settings: *mut LxHostSettings,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let expected = core::mem::size_of::<LxHostSettings>() as u32;
            if let Err(status) = unsafe {
                check_out_header(out_settings.cast::<u32>(), expected, LX_SETTINGS_VERSION)
            } {
                return status;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let config = inner.engine.config();
            let settings = LxHostSettings {
                size: expected,
                version: LX_SETTINGS_VERSION,
                scheme: match inner.engine.active_scheme() {
                    engine::EngineScheme::Wubi86 => crate::abi::LX_SCHEME_WUBI86,
                    engine::EngineScheme::Phonetic(scheme) => scheme_code(scheme.clone()),
                },
                jianpin_enabled: u32::from(config.jianpin_enabled),
                page_size: inner.page_size,
                max_candidates: u32::try_from(config.max_candidates)
                    .unwrap_or(LX_MAX_CANDIDATES_LIMIT),
                fuzzy_mask: fuzzy_mask_bits(config.fuzzy),
                learning_enabled: u32::from(inner.engine.learning_enabled()),
                runtime_mutable_mask: LX_SETTINGS_RUNTIME_MUTABLE,
                restart_required_mask: LX_SETTINGS_RESTART_REQUIRED,
                reserved0: 0,
                reserved1: 0,
            };
            unsafe { ptr::write_unaligned(out_settings, settings) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// 读学习统计快照（settings UI Task 6）。只读、无副作用、不落盘、不推进 generation。
///
/// `out_statistics` 必须非空，且 `size == sizeof(LxLearningStatistics)`（48）、
/// `version == LX_LEARNING_STATISTICS_VERSION`；否则返回 [`LxStatus::InvalidArgument`]
/// 且不写入。计数字段饱和到 `u32::MAX`，不回绕。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_statistics` 指向可写缓冲区。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_learning_statistics(
    host: *mut LxHost,
    out_statistics: *mut LxLearningStatistics,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let expected = core::mem::size_of::<LxLearningStatistics>() as u32;
            if let Err(status) = unsafe {
                check_out_header(
                    out_statistics.cast::<u32>(),
                    expected,
                    LX_LEARNING_STATISTICS_VERSION,
                )
            } {
                return status;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let stats = inner.engine.learning_statistics();
            let statistics = LxLearningStatistics {
                size: expected,
                version: LX_LEARNING_STATISTICS_VERSION,
                learning_enabled: u32::from(stats.enabled),
                statistics_clear_pending: u32::from(stats.statistics_clear_pending),
                user_words: stats.user_words,
                counts: stats.counts,
                ngrams: stats.ngrams,
                tick: stats.tick,
                dropped_entries: stats.dropped_entries,
                skipped_lines: stats.skipped_lines,
                blocked_files: stats.blocked_files,
                corrupt_files: stats.corrupt_files,
            };
            unsafe { ptr::write_unaligned(out_statistics, statistics) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// 读基础词库信息（settings UI Task 6）。只读、无副作用、不推进 generation。
///
/// `out_info.dict_path` 是**借用的 active source path**：legacy 模式为基础词库文件路径；成功
/// adoption catalog 后为当前 catalog root。仅在当前调用返回后、同一 handle 下一次任意调用开始前
/// 有效；宿主必须在此期间复制 `len` 字节。`out_info` 的 `size` / `version` 必须为
/// `sizeof(LxDictionaryInfo)`（40）/ `LX_DICTIONARY_INFO_VERSION`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_info` 指向可写缓冲区。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_dictionary_info(
    host: *mut LxHost,
    out_info: *mut LxDictionaryInfo,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let expected = core::mem::size_of::<LxDictionaryInfo>() as u32;
            if let Err(status) = unsafe {
                check_out_header(out_info.cast::<u32>(), expected, LX_DICTIONARY_INFO_VERSION)
            } {
                return status;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let bytes = inner.source_path.as_bytes();
            let info = LxDictionaryInfo {
                size: expected,
                version: LX_DICTIONARY_INFO_VERSION,
                entry_count: u32::try_from(inner.engine.dictionary_entry_count())
                    .unwrap_or(u32::MAX),
                key_count: u32::try_from(inner.engine.dictionary_key_count()).unwrap_or(u32::MAX),
                has_language_model: u32::from(inner.engine.has_language_model()),
                has_learner: u32::from(inner.has_learner),
                dict_path: LxBytes {
                    ptr: bytes.as_ptr(),
                    len: u32::try_from(bytes.len()).unwrap_or(u32::MAX),
                    _pad: 0,
                },
            };
            unsafe { ptr::write_unaligned(out_info, info) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// 读某个输入方案的静态元数据（settings UI Task 6 的多输入法支持）。只读、幂等。
///
/// `code` 必须是 `0..=8`（与 `LxHostConfig.scheme` 同一冻结顺序）；否则返回
/// [`LxStatus::InvalidArgument`]。`out_info.protocol_key` 指向静态字节，存活期与进程一致，
/// 宿主可长期保存；`size` / `version` 必须为 `sizeof(LxSchemeInfo)`（32）/
/// `LX_SCHEME_INFO_VERSION`。
///
/// 注意：本入口不依赖 `host`，但保留 `host` 参数以便与其它入口共享借用终止语义；`host`
/// 为 null 时返回 [`LxStatus::InvalidArgument`]。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_info` 指向可写缓冲区。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_scheme_info(
    host: *mut LxHost,
    code: u32,
    out_info: *mut LxSchemeInfo,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let index = usize::try_from(code)
                .ok()
                .filter(|index| *index <= SCHEME_NAMES.len())
                .ok_or(LxStatus::InvalidArgument);
            let index = match index {
                Ok(index) => index,
                Err(status) => return status,
            };
            let expected = core::mem::size_of::<LxSchemeInfo>() as u32;
            if let Err(status) = unsafe {
                check_out_header(out_info.cast::<u32>(), expected, LX_SCHEME_INFO_VERSION)
            } {
                return status;
            }
            let name = SCHEME_NAMES
                .get(index)
                .copied()
                .unwrap_or("wubi86")
                .as_bytes();
            let info = LxSchemeInfo {
                size: expected,
                version: LX_SCHEME_INFO_VERSION,
                code,
                reserved0: 0,
                protocol_key: LxBytes {
                    ptr: name.as_ptr(),
                    len: u32::try_from(name.len()).unwrap_or(u32::MAX),
                    _pad: 0,
                },
            };
            unsafe { ptr::write_unaligned(out_info, info) };
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// `can_accept_input_key` 实现体：只读询问 Engine 这个键当前能否进入合成。
///
/// 不推进 `generation`、不改合成/词图/候选，也不写 `FrameStore`。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out` 可写。
unsafe fn can_accept_input_key_impl(
    host: *mut LxHost,
    key: u8,
    out: *mut u8,
) -> Result<(), LxStatus> {
    if host.is_null() || out.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    let accepted = inner.engine.can_accept_input_key(key);
    // SAFETY: `out` 已校验非 null；单字节写入不跨越借用生命周期。
    unsafe { out.write(u8::from(accepted)) };
    Ok(())
}

/// 只读询问「这个键当前能否进入合成」（Track A host 入口，键路由的唯一判据）。
///
/// Track A 自身不排队按键：宿主在把可打印字符交给 [`lx_host_process`] **之前**先调用本
/// 入口，只有 `*out == 1` 时才投递。典型场景是 `;`：它只在用到它的双拼方案里、且正落在
/// 一个未配对的首键之后时才属于输入法，否则宿主必须按普通中文标点处理。
///
/// 语义固定：
/// * 返回 [`LxStatus::Ok`] 时 `*out` 为 `0` 或 `1`（`1` = 该键现在可进入合成）；
/// * `*out` 在**任何**返回值下都先被清零，失败后不残留旧值；
/// * `host` 或 `out` 为 null ⇒ [`LxStatus::InvalidArgument`]；
/// * **只读**：不推进 `generation`、不改合成 / 词图 / 候选 / 展示层，也不写 `FrameStore`；
///   与其它入口一致，仍会无条件终止上一帧的 slice / AI 借用。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out` 指向可写的 `uint8_t`
/// （或 null）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_can_accept_input_key(
    host: *mut LxHost,
    key: u8,
    out: *mut u8,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    // 输出先清零：任何失败路径都不得让调用者读到上一次的旧结果。
    if !out.is_null() {
        unsafe { out.write(0) };
    }
    ffi_guard(
        || match unsafe { can_accept_input_key_impl(host, key, out) } {
            Ok(()) => LxStatus::Ok,
            Err(status) => status,
        },
        LxStatus::Internal,
    )
}

/// `clear_learning_statistics` 实现体：清除学习统计与上下文，**保留用户词条**。
///
/// 组合进行中（引擎侧 `MaintainOutcome::Deferred`）⇒ `InvalidArgument` 且不做任何修改。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_frame` 可写。
unsafe fn clear_learning_statistics_impl(
    host: *mut LxHost,
    out_frame: *mut *const LxFrame,
) -> Result<*const LxFrame, LxStatus> {
    use engine::MaintainOutcome;
    if host.is_null() || out_frame.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let outcome = inner
        .engine
        .clear_learning_statistics()
        .map_err(|_| LxStatus::Internal);
    let outcome = match outcome {
        Ok(outcome) => outcome,
        Err(status) => {
            // Engine 可能已经落了「清理中」标记并同步了 learner epoch：内部缓存必须跟着
            // 失效，绝不回填旧热度；但失败不虚报成功，也**不发布**新帧。
            if inner.engine.learning_statistics().statistics_clear_pending {
                inner.invalidate_candidates();
                inner.generation = inner.generation.wrapping_add(1);
            }
            return Err(status);
        }
    };
    if outcome == MaintainOutcome::Deferred {
        // 活跃组合：引擎未做任何修改，宿主也不得有任何副作用。
        return Err(LxStatus::InvalidArgument);
    }
    // 上下文 / 待应用 AI 状态一起丢弃（复用既有 reset 取消 / 上下文 seam）：
    // 迟到的 L2 result、待应用 promotion、投影与 stable id 都不再有效。
    inner.expression_output_generation = None;
    inner.invalidate_l2();
    inner.ai.invalidate();
    inner.invalidate_candidates();
    inner.generation = inner.generation.wrapping_add(1);
    inner.publish()
}

/// Clear durable personal expressions and recent expression memory, preserving
/// legacy user words, statistics outside this table, dictionaries and settings.
/// Active composition returns InvalidArgument; a learner error preserves state.
///
/// # Safety
/// `host` must be live; `out_frame` must be writable (or null, which is rejected).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_clear_personal_expressions(
    host: *mut LxHost,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if !out_frame.is_null() {
        unsafe { out_frame.write(ptr::null()) };
    }
    ffi_guard(
        || {
            if host.is_null() || out_frame.is_null() {
                return LxStatus::InvalidArgument;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            match inner.engine.clear_personal_expressions() {
                Err(_) => return LxStatus::Internal,
                Ok(engine::MaintainOutcome::Deferred) => return LxStatus::InvalidArgument,
                Ok(_) => {}
            }
            inner.expression_output_generation = None;
            inner.invalidate_l2();
            inner.ai.invalidate();
            inner.invalidate_candidates();
            inner.generation = inner.generation.wrapping_add(1);
            match inner.publish() {
                Ok(frame) => {
                    unsafe { out_frame.write(frame) };
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// 清除学习统计与上下文（键盘 v2）：只清统计 / 末词 / 短期上下文，**保留用户词条**。
///
/// 语义固定：
/// * 组合进行中 ⇒ [`LxStatus::InvalidArgument`]，且不改任何状态（不是“延迟执行”）；
/// * 成功 ⇒ 清掉最后上屏记忆、学习器的 counts / ngram 统计与 AI 的短期上下文 /
///   待应用状态，用户词条（words）与 L1 / 学习开关配置保持不变；
/// * 成功时把新帧写入 `FrameStore` 并返回该帧（取帧约定与其它发帧入口一致：只在同一
///   handle 的下一次调用前有效）；
/// * `*out_frame` 在**任何**返回值下都先被置为 null，失败后不残留旧指针；
/// * learner IO 失败 ⇒ 如实返回 [`LxStatus::Internal`]，不发布新帧；标记写入前失败
///   保留可用记忆与候选身份，标记写入后失败则同步失效内部缓存，后续继续清理统计；
/// * `host` / `out_frame` 为 null ⇒ [`LxStatus::InvalidArgument`]。
///
/// # Safety
/// `host` 由 [`lx_host_create`] 返回且未 [`lx_host_destroy`]；`out_frame` 指向可写的
/// `*const LxFrame`（或 null）。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_clear_learning_statistics(
    host: *mut LxHost,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    if !out_frame.is_null() {
        unsafe { out_frame.write(ptr::null()) };
    }
    ffi_guard(
        || match unsafe { clear_learning_statistics_impl(host, out_frame) } {
            Ok(frame) => {
                unsafe { *out_frame = frame };
                LxStatus::Ok
            }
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

/// Set UTC days since Unix epoch for learning; zero is valid.
/// An active composition keeps its previous learning date until it becomes idle.
///
/// # Safety
/// `host` must be a live pointer returned by [`lx_host_create`] and not yet destroyed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_learning_day(host: *mut LxHost, day: u32) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            unsafe {
                (*host.cast::<LxHostInner>()).engine.set_learning_day(day);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Select an explicit statistics levels table without altering the dictionary ABI.
/// An empty path clears the table; an unreadable/invalid table is unavailable.
///
/// # Safety
/// `host` must be null or a live, exclusively accessed handle. Nonempty `path`
/// must point to readable bytes for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_statistics_levels_path(
    host: *mut LxHost,
    path: LxBytes,
) -> LxStatus {
    unsafe { clear_slice_borrow(host) };
    unsafe { clear_ai_borrow(host) };
    ffi_guard(
        || {
            if host.is_null() {
                return LxStatus::InvalidArgument;
            }
            let path = match unsafe { read_optional_path(path) } {
                Ok(path) => path,
                Err(status) => return status,
            };
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner.statistics.set_levels_path(path.as_deref());
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Set the local statistics day used for recording; zero pauses collection.
///
/// # Safety
/// `host` must be a live pointer returned by [`lx_host_create`] and not yet destroyed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_set_statistics_day(host: *mut LxHost, day: u32) -> LxStatus {
    if host.is_null() || (day != 0 && !valid_statistics_day(day)) {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            unsafe {
                (*host.cast::<LxHostInner>()).statistics_day = day;
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Return the native absolute indices carrying an AI star in this frame.
///
/// # Safety
/// The pointer must refer to a live host exclusively accessed by the caller.
pub unsafe fn current_l2_marked_indices(host: *mut LxHost) -> Vec<u32> {
    // SAFETY: the caller owns a live handle for this read.
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    let Some(projection) = inner
        .l2_projection
        .as_ref()
        .filter(|p| p.frame_generation == inner.generation)
    else {
        return Vec::new();
    };
    projection
        .slots
        .iter()
        .enumerate()
        .filter_map(|(index, slot)| slot.ai_promoted.then_some(index as u32))
        .collect()
}

/// Copy the current L2 overlay for a Rust host. In-flight requests are never returned.
///
/// # Safety
/// The pointer must refer to a live host exclusively accessed by the caller.
pub unsafe fn current_l2_overlay(
    host: *mut LxHost,
) -> Option<crate::ai_wire::l2_overlay::L2OverlayView> {
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    inner
        .l2_overlay
        .as_ref()
        .filter(|view| view.frame_generation == inner.generation)
        .cloned()
}

/// Stage Core's segmented usage until a Rust host verifies its owned output receipt.
/// Existing C hosts keep their automatic per-frame accounting.
///
/// # Safety
/// The pointer must refer to a live host exclusively accessed by the caller.
pub unsafe fn begin_deferred_statistics(host: *mut LxHost, day: u32) {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.deferred_statistics =
        valid_statistics_day(day).then_some(DeferredStatistics { day, usage: None });
}

/// Consume the staged usage once, recording it only for a verified generation.
///
/// # Safety
/// The pointer must refer to a live host exclusively accessed by the caller.
pub unsafe fn finish_deferred_statistics(host: *mut LxHost, verified_generation: Option<u64>) {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    if let Some(DeferredStatistics {
        day,
        usage: Some((generation, usage)),
    }) = inner.deferred_statistics.take()
        && verified_generation == Some(generation)
    {
        inner.statistics.record_usage(day, usage);
    }
}

fn valid_statistics_day(day: u32) -> bool {
    let y = day / 10000;
    let m = (day / 100) % 100;
    let d = day % 100;
    if !(1..=9999).contains(&y) || !(1..=12).contains(&m) || d == 0 {
        return false;
    }
    let leap = y.is_multiple_of(4) && (!y.is_multiple_of(100) || y.is_multiple_of(400));
    let max = match m {
        2 if leap => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    };
    d <= max
}

fn statistics_windows(day: u32) -> (u32, u32) {
    fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
        let y = y - i64::from(m <= 2);
        let era = (if y >= 0 { y } else { y - 399 }) / 400;
        let yoe = y - era * 400;
        let mp = m + if m > 2 { -3 } else { 9 };
        let doy = (153 * mp + 2) / 5 + d - 1;
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        era * 146097 + doe - 719468
    }
    fn civil_from_days(z: i64) -> (i64, i64, i64) {
        let z = z + 719468;
        let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
        let doe = z - era * 146097;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        let y = yoe + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = mp + if mp < 10 { 3 } else { -9 };
        (y + i64::from(m <= 2), m, d)
    }
    let y = i64::from(day / 10000);
    let m = i64::from((day / 100) % 100);
    let d = i64::from(day % 100);
    let ordinal = days_from_civil(y, m, d);
    let key = |offset: i64| {
        let (y, m, d) = civil_from_days(ordinal + offset);
        (y as u32) * 10000 + (m as u32) * 100 + d as u32
    };
    let weekday_monday_zero = (ordinal + 3).rem_euclid(7);
    (key(-6), key(-weekday_monday_zero))
}

unsafe fn read_text_borrowed(bytes: LxBytes) -> Result<&'static str, LxStatus> {
    if bytes.len == 0 {
        return Ok("");
    }
    if bytes.ptr.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    let raw = unsafe { slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
    core::str::from_utf8(raw).map_err(|_| LxStatus::InvalidUtf8)
}

/// Record an English candidate exposure for the supplied generation.
///
/// # Safety
/// `host` must be a live pointer returned by [`lx_host_create`]; `word` must
/// describe a valid UTF-8 byte slice for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_record_english_exposure(
    host: *mut LxHost,
    generation: u64,
    word: LxBytes,
) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            if inner.statistics_day == 0 {
                return LxStatus::Ok;
            }
            if inner.exposure_generation != generation {
                inner.exposure_generation = generation;
                inner.exposed_words.clear();
            }
            let text = match unsafe { read_text_borrowed(word) } {
                Ok(x) => x,
                Err(e) => return e,
            };
            if inner.exposed_words.insert(text.to_ascii_lowercase()) {
                inner.statistics.record_exposure(inner.statistics_day, text);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

pub(crate) unsafe fn observe_expression_output_impl(
    host: *mut LxHost,
    receipt_id: u64,
    expected_generation: u64,
    field_scope: u64,
    now_ms: u64,
    verified: u32,
) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let Some(pending) = inner.expression_output_generation.take() else {
        // An already-consumed acknowledgement has no new output to admit or invalidate.
        return if verified > 1 {
            LxStatus::InvalidArgument
        } else {
            LxStatus::Ok
        };
    };
    if verified != 1
        || field_scope == 0
        || receipt_id == 0
        || pending != expected_generation
        || inner.generation != expected_generation
        || now_ms < inner.last_event_ms
        || now_ms.saturating_sub(inner.last_event_ms) >= engine::constants::EXPRESSION_MEMORY_TTL_MS
    {
        inner.engine.clear_expression_memory();
        inner.invalidate_candidates();
        return if verified > 1 {
            LxStatus::InvalidArgument
        } else {
            LxStatus::Ok
        };
    }
    inner
        .engine
        .observe_expression_output(receipt_id, field_scope, now_ms);
    inner.invalidate_candidates();
    LxStatus::Ok
}

pub(crate) unsafe fn clear_expression_memory_impl(host: *mut LxHost) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.expression_output_generation = None;
    inner.engine.clear_expression_memory();
    inner.invalidate_candidates();
    LxStatus::Ok
}

/// Record text inserted by a direct host commit path.
///
/// # Safety
/// `host` must be a live pointer returned by [`lx_host_create`]; `text` must
/// describe a valid UTF-8 byte slice for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_record_text_commit(
    host: *mut LxHost,
    text: LxBytes,
    kind: u32,
) -> LxStatus {
    if host.is_null() {
        return LxStatus::InvalidArgument;
    }
    let commit_kind = match kind {
        0 => EnglishCommitKind::Candidate,
        1 => EnglishCommitKind::Direct,
        _ => return LxStatus::InvalidArgument,
    };
    ffi_guard(
        || {
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let text = match unsafe { read_text_borrowed(text) } {
                Ok(x) => x,
                Err(e) => return e,
            };
            if inner.statistics_day != 0 {
                inner.statistics.record_usage(
                    inner.statistics_day,
                    UsageDelta::from_text(text, commit_kind),
                );
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Copy the current statistics snapshot into a caller-owned ABI structure.
///
/// # Safety
/// `host` must be a live pointer returned by [`lx_host_create`], and `out` must
/// point to writable storage for [`crate::abi::LxStatisticsSummary`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_statistics(
    host: *mut LxHost,
    out: *mut crate::abi::LxStatisticsSummary,
) -> LxStatus {
    if host.is_null() || !unsafe { valid_statistics_output(out) } {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            let value = if inner.statistics_day == 0 {
                statistics_output()
            } else {
                pack_statistics(
                    &inner.statistics,
                    inner.statistics_day,
                    inner.statistics.persistence_available(),
                    true,
                    true,
                )
            };
            unsafe {
                out.write_unaligned(value);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

/// Read live statistics for an explicit date without changing the recording date.
///
/// # Safety
/// `host` must be a valid, exclusively accessed host. `out` must point to writable
/// summary storage with initialized size/version; `sections_out` must point to
/// writable, non-overlapping storage for a `uint32_t`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_statistics_at(
    host: *mut LxHost,
    day: u32,
    out: *mut crate::abi::LxStatisticsSummary,
    sections_out: *mut u32,
) -> LxStatus {
    if host.is_null()
        || sections_out.is_null()
        || !valid_statistics_day(day)
        || !unsafe { valid_statistics_output(out) }
    {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            let inner = unsafe { &*host.cast::<LxHostInner>() };
            unsafe {
                write_statistics_sections(&inner.statistics, day, out, sections_out);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

#[cfg(test)]
thread_local! {
    static BEFORE_SAVED_READ: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        const { std::cell::RefCell::new(None) };
}

/// Read saved statistics without opening a host or creating files.
///
/// # Safety
/// Nonempty byte slices must point to readable storage. `out` and
/// `sections_out` follow the same requirements as in `lx_host_statistics_at`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_statistics_read_saved(
    learn_dir: LxBytes,
    levels_path: LxBytes,
    day: u32,
    out: *mut crate::abi::LxStatisticsSummary,
    sections_out: *mut u32,
) -> LxStatus {
    if sections_out.is_null()
        || !valid_statistics_day(day)
        || !unsafe { valid_statistics_output(out) }
    {
        return LxStatus::InvalidArgument;
    }
    saved_ffi_guard(
        || {
            let directory = match unsafe { read_optional_path(learn_dir) } {
                Ok(Some(path)) => path,
                Ok(None) => return LxStatus::InvalidArgument,
                Err(status) => return status,
            };
            let levels = match unsafe { read_optional_path(levels_path) } {
                Ok(path) => path,
                Err(status) => return status,
            };
            #[cfg(test)]
            if let Some(before_read) = BEFORE_SAVED_READ.with(|slot| slot.take()) {
                before_read();
            }
            let store = statistics::StatisticsStore::open_read_only(&directory, levels.as_deref());
            unsafe {
                write_statistics_sections(&store, day, out, sections_out);
            }
            LxStatus::Ok
        },
        LxStatus::Internal,
    )
}

fn statistics_output() -> crate::abi::LxStatisticsSummary {
    crate::abi::LxStatisticsSummary {
        size: core::mem::size_of::<crate::abi::LxStatisticsSummary>() as u32,
        version: crate::abi::LX_STATISTICS_VERSION,
        ..Default::default()
    }
}

unsafe fn valid_statistics_output(out: *mut crate::abi::LxStatisticsSummary) -> bool {
    !out.is_null()
        && unsafe {
            (&raw const (*out).size).read_unaligned()
                == core::mem::size_of::<crate::abi::LxStatisticsSummary>() as u32
                && (&raw const (*out).version).read_unaligned() == crate::abi::LX_STATISTICS_VERSION
        }
}

unsafe fn write_statistics_sections(
    store: &statistics::StatisticsStore,
    day: u32,
    out: *mut crate::abi::LxStatisticsSummary,
    sections_out: *mut u32,
) {
    let availability = store.snapshot_availability();
    let mask = (u32::from(availability.usage) * crate::abi::LX_STATISTICS_SECTION_USAGE)
        | (u32::from(availability.vocabulary) * crate::abi::LX_STATISTICS_SECTION_VOCABULARY);
    let value = pack_statistics(
        store,
        day,
        mask != 0,
        availability.usage,
        availability.vocabulary,
    );
    unsafe {
        out.write_unaligned(value);
        sections_out.write_unaligned(mask);
    }
}

fn pack_statistics(
    store: &statistics::StatisticsStore,
    day: u32,
    available: bool,
    usage: bool,
    vocabulary: bool,
) -> crate::abi::LxStatisticsSummary {
    let mut value = statistics_output();
    value.available = u32::from(available);
    if !usage && !vocabulary {
        return value;
    }
    let (rolling_week_start, current_week_start) = statistics_windows(day);
    let summary = store.summary(StatisticsDate {
        today: day,
        rolling_week_start,
        current_week_start,
    });
    if usage {
        value.usage.today = crate::abi::LxUsageCounts {
            hanzi: summary.usage.today.hanzi,
            chinese_words: summary.usage.today.chinese_words,
            english_words: summary.usage.today.english_words,
            commits: summary.usage.today.commits,
        };
        value.usage.recent_7_days = crate::abi::LxUsageCounts {
            hanzi: summary.usage.recent_7_days.hanzi,
            chinese_words: summary.usage.recent_7_days.chinese_words,
            english_words: summary.usage.recent_7_days.english_words,
            commits: summary.usage.recent_7_days.commits,
        };
        value.usage.total = crate::abi::LxUsageCounts {
            hanzi: summary.usage.total.hanzi,
            chinese_words: summary.usage.total.chinese_words,
            english_words: summary.usage.total.english_words,
            commits: summary.usage.total.commits,
        };
        value.usage.active_days = summary.usage.active_days;
        value.usage.first_day = summary.usage.first_day.unwrap_or(0);
    }
    if vocabulary {
        value.levels_available = u32::from(summary.vocabulary.levels_available);
        value.vocabulary.seen = summary.vocabulary.seen;
        value.vocabulary.familiar = summary.vocabulary.familiar;
        value.vocabulary.committed = summary.vocabulary.committed;
        value.vocabulary.used = summary.vocabulary.used;
        value.vocabulary.new_this_week = summary.vocabulary.new_this_week;
        for (dst, src) in value
            .vocabulary
            .levels
            .iter_mut()
            .zip(summary.vocabulary.levels.iter())
        {
            let bytes = src.level.as_bytes();
            dst.level = [
                bytes.first().copied().unwrap_or(0),
                bytes.get(1).copied().unwrap_or(0),
            ];
            dst.total = src.total;
            dst.seen = src.seen;
            dst.familiar = src.familiar;
            dst.committed = src.committed;
        }
    }
    value
}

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
    let engine_result = inner.engine.persist();
    let stats_result = if inner.statistics.persistence_available() {
        inner.statistics.persist()
    } else {
        Ok(())
    };
    if engine_result.is_ok() && stats_result.is_ok() {
        LxStatus::Ok
    } else {
        LxStatus::Internal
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
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine.advance_expression_time(now_ms);
    inner.expression_output_generation = None;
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
///
/// Process one versioned utility command and publish an owned utility payload.
///
/// The JSON bytes are decoded once at the ABI boundary. Utility selections return a
/// commit plan only; this entry never inserts text into the target application.
unsafe fn utilities_process_impl(
    host: *mut LxHost,
    command: *const u8,
    command_len: u32,
    out_frame: *mut *const crate::utilities_abi::LxUtilitiesFrameV1,
) -> Result<(), LxStatus> {
    if host.is_null()
        || out_frame.is_null()
        || command_len == 0
        || command_len as usize > crate::utilities_abi::MAX_COMMAND_BYTES
    {
        return Err(LxStatus::InvalidArgument);
    }
    if command.is_null() {
        return Err(LxStatus::InvalidArgument);
    }
    // SAFETY: the caller supplies a readable command buffer for command_len bytes.
    let bytes = unsafe { core::slice::from_raw_parts(command, command_len as usize) };
    let decoded = crate::utilities_abi::decode_command(bytes)?;
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    use engine::utilities::UtilityEvent;
    let translation_command = matches!(decoded.event, UtilityEvent::Translation(_));
    let translation_active = inner.utilities.translation_active();
    if inner.is_wubi86()
        && !translation_command
        && !(translation_active
            && matches!(
                decoded.event,
                UtilityEvent::TargetChanged(_)
                    | UtilityEvent::PrivacyChanged(_)
                    | UtilityEvent::CommitApplied { .. }
            ))
        && !matches!(
            decoded.event,
            UtilityEvent::Input { .. }
                | UtilityEvent::Move(_)
                | UtilityEvent::Page(_)
                | UtilityEvent::FormatCommit { .. }
        )
    {
        return Err(LxStatus::InvalidArgument);
    }
    if translation_command || translation_active {
        let keys_before = inner.engine.keys().to_vec();
        let segments_before = inner.engine.segment_count();
        let auxiliary_before = inner.engine.auxiliary_snapshot();
        if let Some((utility, commit, effects)) = crate::translation_utilities::run(inner, decoded)?
        {
            inner.invalidate_candidates();
            let frame_ptr = inner
                .finish_key_transaction(
                    inner.engine.frame(),
                    &keys_before,
                    segments_before,
                    &auxiliary_before,
                    false,
                )?
                .0;
            let bytes = crate::utilities_abi::encode_frame(&utility, commit.as_ref())?;
            let mut payload: serde_json::Value =
                serde_json::from_slice(&bytes).map_err(|_| LxStatus::Internal)?;
            payload["translation_effects"] = serde_json::Value::Array(effects);
            inner.utilities_payload =
                serde_json::to_vec(&payload).map_err(|_| LxStatus::Internal)?;
            inner.utilities_frame = crate::utilities_abi::LxUtilitiesFrameV1 {
                version: crate::utilities_abi::LX_UTILITIES_VERSION,
                struct_size: core::mem::size_of::<crate::utilities_abi::LxUtilitiesFrameV1>()
                    as u32,
                revision: utility.revision,
                frame: frame_ptr,
                payload: inner.utilities_payload.as_ptr(),
                payload_len: inner
                    .utilities_payload
                    .len()
                    .try_into()
                    .map_err(|_| LxStatus::Internal)?,
                reserved: 0,
            };
            // SAFETY: out_frame was checked above and points to caller-owned output storage.
            unsafe { *out_frame = core::ptr::addr_of!(inner.utilities_frame) };
            return Ok(());
        }
        return Err(LxStatus::Internal);
    }
    let context = engine::utilities::UtilityContext {
        now_ms: decoded.now_ms,
        target_token: decoded.target_token,
        secure: decoded.secure,
    };
    let normal_input = match &decoded.event {
        engine::utilities::UtilityEvent::Input {
            event,
            selection_intent,
        } if inner.is_wubi86()
            || decoded.secure
            || (!inner.utilities.is_toolbar_shortcut(&inner.engine, *event)
                && !inner
                    .utilities
                    .handles_calculator_input(&inner.engine, *event)) =>
        {
            let now_ms = decoded.now_ms;
            let event = match *event {
                KeyEvent::Char(ch) => DecodedEvent::Char { ch, now_ms },
                KeyEvent::Backspace => DecodedEvent::Backspace { now_ms },
                KeyEvent::Space => DecodedEvent::Space { now_ms },
                KeyEvent::Enter => DecodedEvent::Enter { now_ms },
                KeyEvent::Select(index) => DecodedEvent::Select { index, now_ms },
                KeyEvent::Digit(digit) => DecodedEvent::Digit { digit, now_ms },
                KeyEvent::SelectPinyin(index) => DecodedEvent::SelectPinyin { index, now_ms },
                KeyEvent::Escape => DecodedEvent::Escape { now_ms },
            };
            Some((event, *selection_intent))
        }
        engine::utilities::UtilityEvent::Move(delta)
            if inner.is_wubi86() || inner.utilities.is_inline() =>
        {
            Some((
                DecodedEvent::MoveSelection {
                    delta: (*delta).try_into().map_err(|_| LxStatus::InvalidArgument)?,
                    now_ms: decoded.now_ms,
                },
                engine::SelectionIntent::Passive,
            ))
        }
        engine::utilities::UtilityEvent::Page(delta)
            if inner.is_wubi86() || inner.utilities.is_inline() =>
        {
            Some((
                DecodedEvent::MovePage {
                    delta: (*delta).try_into().map_err(|_| LxStatus::InvalidArgument)?,
                    now_ms: decoded.now_ms,
                },
                engine::SelectionIntent::Passive,
            ))
        }
        _ => None,
    };
    let (utility, commit, frame_ptr) = if let Some((event, intent)) = normal_input {
        inner.utilities.set_context(context);
        let previous_plan = inner.utilities.pending_plan().map(|plan| plan.id);
        let frame = process_decoded(inner, event, intent)?;
        let commit = inner
            .utilities
            .pending_plan()
            .filter(|plan| Some(plan.id) != previous_plan)
            .cloned();
        (inner.utilities.frame_snapshot(), commit, frame)
    } else {
        let is_input = matches!(
            &decoded.event,
            engine::utilities::UtilityEvent::Input { .. }
        );
        let keys_before = inner.engine.keys().to_vec();
        let segments_before = inner.engine.segment_count();
        let auxiliary_before = inner.engine.auxiliary_snapshot();
        if is_input {
            inner.last_event_ms = decoded.now_ms;
            inner.engine.advance_expression_time(decoded.now_ms);
            inner.expression_output_generation = None;
            inner.invalidate_candidates();
            inner.generation = inner.generation.wrapping_add(1);
        }
        // Only the clock path can prove an unchanged projection without L1 recall.
        // Focus and secure transitions still take the full utility transaction.
        let clock_changed = match &decoded.event {
            UtilityEvent::DateTime(snapshot) => {
                inner
                    .utilities
                    .process_host_clock(&mut inner.engine, snapshot, context)
            }
            _ => None,
        };
        let (update, changed) = if let Some(changed) = clock_changed {
            (
                engine::utilities::UtilityUpdate {
                    utility: inner.utilities.frame_snapshot(),
                    ..Default::default()
                },
                changed,
            )
        } else {
            let before = (!is_input).then(|| inner.engine.candidates(0, usize::MAX));
            let update = inner
                .utilities
                .process(&mut inner.engine, decoded.event, context);
            (
                update,
                before.is_some_and(|old| old != inner.engine.candidates(0, usize::MAX)),
            )
        };
        let frame = if is_input {
            inner
                .finish_key_transaction(
                    update.frame,
                    &keys_before,
                    segments_before,
                    &auxiliary_before,
                    false,
                )?
                .0
        } else if changed {
            inner.invalidate_candidates();
            inner.generation = inner.generation.wrapping_add(1);
            inner
                .finish_key_transaction(
                    inner.engine.frame(),
                    &keys_before,
                    segments_before,
                    &auxiliary_before,
                    false,
                )?
                .0
        } else {
            let current = inner.store.current();
            // SAFETY: the pointer refers to the live frame owned by this store.
            if unsafe { (*current).generation } == inner.generation {
                current
            } else {
                // Persist can invalidate the published frame without replacing it.
                // Refresh from current state without replaying the previous commit.
                inner.publish()?
            }
        };
        (update.utility, update.commit, frame)
    };
    inner.utilities_payload = crate::utilities_abi::encode_frame(&utility, commit.as_ref())?;
    inner.utilities_frame = crate::utilities_abi::LxUtilitiesFrameV1 {
        version: crate::utilities_abi::LX_UTILITIES_VERSION,
        struct_size: core::mem::size_of::<crate::utilities_abi::LxUtilitiesFrameV1>() as u32,
        revision: utility.revision,
        frame: frame_ptr,
        payload: inner.utilities_payload.as_ptr(),
        payload_len: u32::try_from(inner.utilities_payload.len())
            .map_err(|_| LxStatus::Internal)?,
        reserved: 0,
    };
    unsafe { *out_frame = core::ptr::addr_of!(inner.utilities_frame) };
    Ok(())
}

/// Versioned deterministic utility command entry point.
///
/// # Safety
/// `host` and `out_frame` are live writable pointers owned by the caller. When
/// `command_len > 0`, `command` points to `command_len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_utilities_v1(
    host: *mut LxHost,
    command: *const u8,
    command_len: u32,
    out_frame: *mut *const crate::utilities_abi::LxUtilitiesFrameV1,
) -> LxStatus {
    // SAFETY: Same borrowed-view invalidation contract as the legacy host entries.
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    if host.is_null() || out_frame.is_null() {
        return LxStatus::InvalidArgument;
    }
    ffi_guard(
        || {
            unsafe { utilities_process_impl(host, command, command_len, out_frame) }
                .map_or_else(|status| status, |_| LxStatus::Ok)
        },
        LxStatus::Internal,
    )
}

/// Process a utility input command with deferred selection learning. Finish nonzero
/// tokens after verifying the document write. Use `lx_host_utilities_v1` for
/// formatting or other queries while the receipt is pending.
/// # Safety
/// Same as `lx_host_utilities_v1`, plus a disjoint writable token output.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_utilities_v1_deferred(
    host: *mut LxHost,
    command: *const u8,
    command_len: u32,
    out_frame: *mut *const crate::utilities_abi::LxUtilitiesFrameV1,
    out_token: *mut u64,
) -> LxStatus {
    // SAFETY: Both calls share the documented host and pointer contract.
    unsafe {
        selection_intent::deferred_entry(host, out_frame, out_token, || {
            lx_host_utilities_v1(host, command, command_len, out_frame)
        })
    }
}

#[cfg(test)]
mod tests {
    mod auxiliary;
    mod candidate_materialization;
    mod navigation_regressions;
    mod nine_key;
    mod statistics_tests;
    mod wubi;

    use super::*;
    use crate::abi::{
        LX_EV_BACKSPACE, LX_EV_CHAR, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_SPACE,
        LX_FUZZY_IN_ING, LX_FUZZY_Z_ZH,
    };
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
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: empty_bytes(),
            emoji_path: empty_bytes(),
            english_candidates_enabled: 1,
            emoji_candidates_enabled: 1,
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

    #[test]
    fn deferred_checked_wubi_requires_privacy_and_verified_output() {
        let (dir, dict) = sample_dict();
        let learn = dir.path().join("learning");
        std::fs::create_dir(&learn).unwrap();
        let row = dict::wubi::Wubi86Row {
            code: "abcd".into(),
            text: "示例".into(),
            weight: 1,
        };
        let bytes = dict::wubi::Wubi86Table::encode(&[row], 1).unwrap();
        let table = dict::wubi::Wubi86Table::from_bytes(bytes).unwrap();
        // SAFETY: The fixture owns the handle and all output buffers, with no outstanding
        // borrows during host calls. Each iteration snapshots the current frame identity.
        unsafe {
            let host = create_host(&config(&dict, Some(&learn)));
            let inner = &mut *host.cast::<LxHostInner>();
            inner
                .engine
                .replace_wubi86_table(Some(std::sync::Arc::new(table)));
            inner.engine.set_wubi86().unwrap();
            for (allow, accepted) in [(1, 0), (0, 1), (1, 1)] {
                let frame = *feed(host, "abcd");
                let mut out = ptr::null();
                let mut token = 0;
                let status = lx_host_select_wubi_checked_deferred(
                    host,
                    frame.session_id,
                    frame.generation,
                    0,
                    allow,
                    &mut out,
                    &mut token,
                );
                assert_eq!(status, LxStatus::Ok);
                assert_ne!(token, 0);
                assert_eq!(
                    lx_host_finish_selection(host, token, accepted),
                    LxStatus::Ok
                );
                assert_eq!(lx_host_persist(host), LxStatus::Ok);
                let rows = learning::tsv::read::load(&learn).0;
                assert_eq!(rows.wubi86.len(), (allow * accepted) as usize);
                assert!(rows.preferences.is_empty());
            }
            lx_host_destroy(host);
        }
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

    fn config_v2(dict: &Path, jianpin_enabled: u32) -> LxHostConfigV2 {
        LxHostConfigV2 {
            size: V2_SIZE,
            version: LX_HOST_CONFIG_VERSION_V2,
            dict_path: lx_bytes(dict.to_str().unwrap()),
            learn_dir: empty_bytes(),
            page_size: 9,
            scheme: 0,
            jianpin_enabled,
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

    /// v2（56 字节、`version == LX_HOST_CONFIG_VERSION_V2`）读取偏移 48 的
    /// `jianpin_enabled`，并直接写入 `EngineConfig`（宿主不保存第二份状态）；v2 没有
    /// `max_candidates` / `fuzzy_mask`，按引擎默认补齐。
    #[test]
    fn host_config_v2_tail_field() {
        let (_dir, dict) = sample_dict();
        let v2 = config_v2(&dict, 0);
        let decoded =
            unsafe { read_config((&v2 as *const LxHostConfigV2).cast::<LxHostConfig>()) }.unwrap();
        assert_eq!(decoded.size, V2_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION_V2);
        assert_eq!(decoded.jianpin_enabled, 0);
        assert_eq!(decoded.max_candidates, DEFAULT_MAX_CANDIDATES);
        assert_eq!(decoded.fuzzy_mask, 0);

        let mut out: *mut LxHost = ptr::null_mut();
        let status = unsafe {
            lx_host_create(
                (&v2 as *const LxHostConfigV2).cast::<LxHostConfig>(),
                &mut out,
            )
        };
        assert_eq!(status, LxStatus::Ok);
        let host = out;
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

    /// 当前 v5（112 字节、`version == LX_HOST_CONFIG_VERSION`）尾部字段：`max_candidates` /
    /// `fuzzy_mask` / `english_path`，保留字段必须为 0，越界 / 未定义模糊位必须拒绝。
    #[test]
    fn host_config_current_tail_fields() {
        let (_dir, dict) = sample_dict();
        let english = b"/tmp/english-words.tsv";
        let mut cfg = config(&dict, None);
        cfg.english_path = LxBytes {
            ptr: english.as_ptr(),
            len: english.len() as u32,
            _pad: 0,
        };
        cfg.max_candidates = 17;
        cfg.fuzzy_mask = LX_FUZZY_Z_ZH | LX_FUZZY_IN_ING;
        let decoded = unsafe { read_config(&cfg) }.unwrap();
        assert_eq!(decoded.size, V5_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION);
        assert_eq!(decoded.english_path.len, english.len() as u32);
        assert_eq!(decoded.max_candidates, 17);
        assert_eq!(decoded.fuzzy_mask, LX_FUZZY_Z_ZH | LX_FUZZY_IN_ING);

        // 保留字段必须为 0；非零值（含高位全 1）必须拒绝。
        for reserved in [1u32, u32::MAX] {
            let mut bad = cfg;
            bad.reserved0 = reserved;
            assert_eq!(
                unsafe { read_config(&bad) }.unwrap_err(),
                LxStatus::InvalidArgument,
                "reserved0 = {reserved} 必须拒绝"
            );
            let mut bad = cfg;
            bad.reserved1 = reserved;
            assert_eq!(
                unsafe { read_config(&bad) }.unwrap_err(),
                LxStatus::InvalidArgument,
                "reserved1 = {reserved} 必须拒绝"
            );
        }

        // max_candidates 超出 1..=64。
        for max in [0u32, LX_MAX_CANDIDATES_LIMIT + 1] {
            let mut bad = cfg;
            bad.max_candidates = max;
            assert_eq!(
                unsafe { read_config(&bad) }.unwrap_err(),
                LxStatus::InvalidArgument,
                "max_candidates = {max} 必须拒绝"
            );
        }

        // fuzzy_mask 未定义位。
        let mut bad = cfg;
        bad.fuzzy_mask |= 1 << 20;
        assert_eq!(
            unsafe { read_config(&bad) }.unwrap_err(),
            LxStatus::InvalidArgument
        );
    }

    /// v3 旧宿主没有 `english_path`，归一后的当前载体必须显式为空。
    #[test]
    fn host_config_v3_english_path_defaults_empty() {
        let (_dir, dict) = sample_dict();
        let v3 = LxHostConfigV3 {
            size: V3_SIZE,
            version: LX_HOST_CONFIG_VERSION_V3,
            dict_path: LxBytes {
                ptr: dict.to_str().unwrap().as_ptr(),
                len: dict.to_str().unwrap().len() as u32,
                _pad: 0,
            },
            learn_dir: empty_bytes(),
            page_size: 9,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: DEFAULT_MAX_CANDIDATES,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
        };
        let decoded = unsafe { read_config((&v3 as *const LxHostConfigV3).cast()) }.unwrap();
        assert_eq!(decoded.size, V3_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION_V3);
        assert_eq!(decoded.english_path.len, 0);
        assert!(decoded.english_path.ptr.is_null());
        assert!(decoded.emoji_path.ptr.is_null());
        assert_eq!(
            (
                decoded.english_candidates_enabled,
                decoded.emoji_candidates_enabled
            ),
            (1, 1)
        );
    }

    /// v4 旧宿主（88 字节）只到 `english_path`：解码器不得读取 v5 尾部；`emoji_path` 归一为
    /// 空，两个本地候选开关取默认开。缓冲区故意只有 88 字节，再在其后放置非法哨兵值，
    /// 证明尾部来自默认值而不是相邻内存。
    #[test]
    fn host_config_v4_bytes_default_emoji_and_toggles() {
        let (_dir, dict) = sample_dict();
        let english = b"/tmp/english-words.tsv";
        #[repr(C)]
        struct Padded {
            v4: LxHostConfigV4,
            poison: [u32; 6],
        }
        let padded = Padded {
            v4: LxHostConfigV4 {
                size: V4_SIZE,
                version: LX_HOST_CONFIG_VERSION_V4,
                dict_path: lx_bytes(dict.to_str().unwrap()),
                learn_dir: empty_bytes(),
                page_size: 9,
                scheme: 0,
                jianpin_enabled: 1,
                max_candidates: 17,
                fuzzy_mask: 0,
                reserved0: 0,
                reserved1: 0,
                english_path: LxBytes {
                    ptr: english.as_ptr(),
                    len: english.len() as u32,
                    _pad: 0,
                },
            },
            poison: [u32::MAX; 6],
        };
        let decoded =
            unsafe { read_config((&padded as *const Padded).cast::<LxHostConfig>()) }.unwrap();
        assert_eq!(decoded.size, V4_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION_V4);
        assert_eq!(decoded.max_candidates, 17);
        assert_eq!(decoded.english_path.len, english.len() as u32);
        assert!(decoded.emoji_path.ptr.is_null());
        assert_eq!(decoded.emoji_path.len, 0);
        assert_eq!(
            (
                decoded.english_candidates_enabled,
                decoded.emoji_candidates_enabled
            ),
            (1, 1)
        );

        // 真实创建路径同样默认两个开关为开。
        let v4 = LxHostConfigV4 {
            english_path: empty_bytes(),
            ..padded.v4
        };
        let mut out: *mut LxHost = ptr::null_mut();
        assert_eq!(
            unsafe { lx_host_create((&v4 as *const LxHostConfigV4).cast(), &mut out) },
            LxStatus::Ok
        );
        let created = unsafe { engine_config(out) };
        assert!(created.english_candidates_enabled && created.emoji_candidates_enabled);
        unsafe { lx_host_destroy(out) };

        // v4 size 配 v5 version、v5 size 配 v4 version 都必须拒绝。
        let bad = LxHostConfigV4 {
            version: LX_HOST_CONFIG_VERSION,
            ..v4
        };
        assert_eq!(
            unsafe { read_config((&bad as *const LxHostConfigV4).cast()) }.unwrap_err(),
            LxStatus::InvalidArgument
        );
        let mut bad = config(&dict, None);
        bad.version = LX_HOST_CONFIG_VERSION_V4;
        assert_eq!(
            unsafe { read_config(&bad) }.unwrap_err(),
            LxStatus::InvalidArgument
        );
    }

    /// v5（112 字节）传入的 false 开关必须原样保留，不得被默认 true 覆盖；开关只接受 0 / 1；
    /// 两个开关直接写入 `EngineConfig`。
    #[test]
    fn host_config_v5_preserves_false_toggles() {
        let (_dir, dict) = sample_dict();
        let emoji = b"/tmp/emoji-annotations.tsv";
        let mut cfg = config(&dict, None);
        cfg.emoji_path = LxBytes {
            ptr: emoji.as_ptr(),
            len: emoji.len() as u32,
            _pad: 0,
        };
        cfg.english_candidates_enabled = 0;
        cfg.emoji_candidates_enabled = 0;
        let decoded = unsafe { read_config(&cfg) }.unwrap();
        assert_eq!(decoded.size, V5_SIZE);
        assert_eq!(decoded.version, LX_HOST_CONFIG_VERSION);
        assert_eq!(decoded.emoji_path.len, emoji.len() as u32);
        assert_eq!(
            (
                decoded.english_candidates_enabled,
                decoded.emoji_candidates_enabled
            ),
            (0, 0)
        );

        for (english, emoji) in [(0, 1), (1, 0), (0, 0)] {
            let mut cfg = config(&dict, None);
            cfg.english_candidates_enabled = english;
            cfg.emoji_candidates_enabled = emoji;
            let host = unsafe { create_host(&cfg) };
            let created = unsafe { engine_config(host) };
            assert_eq!(
                (
                    created.english_candidates_enabled,
                    created.emoji_candidates_enabled
                ),
                (english != 0, emoji != 0)
            );
            unsafe { lx_host_destroy(host) };
        }

        for invalid in [2u32, u32::MAX] {
            let mut bad = config(&dict, None);
            bad.english_candidates_enabled = invalid;
            assert_eq!(
                unsafe { read_config(&bad) }.unwrap_err(),
                LxStatus::InvalidArgument
            );
            let mut bad = config(&dict, None);
            bad.emoji_candidates_enabled = invalid;
            assert_eq!(
                unsafe { read_config(&bad) }.unwrap_err(),
                LxStatus::InvalidArgument
            );
        }
    }

    /// 未知 / 过短 `size`、`size` 与 `version` 交叉不匹配、尾部字段非 0/1 全部拒绝；
    /// 拒绝发生在读取尾部之前。
    #[test]
    fn host_config_size_or_version_mismatch_rejected() {
        let (_dir, dict) = sample_dict();

        for size in [0u32, 4, 40, 47, 55, 64, 96, 104, 120] {
            let mut cfg = config(&dict, None);
            cfg.size = size;
            assert_eq!(
                unsafe { read_config(&cfg) }.unwrap_err(),
                LxStatus::InvalidArgument,
                "size {size} 必须拒绝"
            );
        }

        // v5 size（112）配 v1 version（1）。
        let mut v1_version = config(&dict, None);
        v1_version.version = LX_ABI_VERSION;
        assert_eq!(
            unsafe { read_config(&v1_version) }.unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v1 size（48）配 v5 version（5）。
        let v1 = LxHostConfigV1 {
            version: LX_HOST_CONFIG_VERSION,
            ..config_v1(&dict, 0)
        };
        assert_eq!(
            unsafe { read_config((&v1 as *const LxHostConfigV1).cast::<LxHostConfig>()) }
                .unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v2 size（56）配 v1 version（1）。
        let v2 = LxHostConfigV2 {
            version: LX_ABI_VERSION,
            ..config_v2(&dict, 1)
        };
        assert_eq!(
            unsafe { read_config((&v2 as *const LxHostConfigV2).cast::<LxHostConfig>()) }
                .unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v2 size（56）配 v5 version（5）。
        let v2 = LxHostConfigV2 {
            version: LX_HOST_CONFIG_VERSION,
            ..config_v2(&dict, 1)
        };
        assert_eq!(
            unsafe { read_config((&v2 as *const LxHostConfigV2).cast::<LxHostConfig>()) }
                .unwrap_err(),
            LxStatus::InvalidArgument
        );

        // 空指针。
        assert_eq!(
            unsafe { read_config(ptr::null()) }.unwrap_err(),
            LxStatus::InvalidArgument
        );

        // v2 尾部字段只接受 0 / 1。
        let bad_tail = config_v2(&dict, 2);
        assert_eq!(
            unsafe { read_config((&bad_tail as *const LxHostConfigV2).cast::<LxHostConfig>()) }
                .unwrap_err(),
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

    #[test]
    fn scheme_numeric_abi_is_exact() {
        const EXPECTED: [&str; 9] = [
            "quanpin",
            "xiaohe",
            "ziranma",
            "microsoft",
            "sogou",
            "abc",
            "jiajia",
            "ziguang",
            "ninekey",
        ];
        assert_eq!(SCHEME_NAMES, EXPECTED);
        for (code, name) in EXPECTED.into_iter().enumerate() {
            let scheme = scheme_from(code as u32).unwrap();
            assert_eq!(scheme.canonical_name(), Some(name));
            assert_eq!(scheme_code(scheme), code as u32);
        }
        assert_eq!(scheme_from(9), Err(LxStatus::InvalidArgument));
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

        assert_eq!(unsafe { lx_host_set_scheme(host, 8) }, LxStatus::Ok);
        assert_eq!(
            unsafe { lx_host_set_scheme(host, u32::MAX) },
            LxStatus::InvalidArgument,
            "编码表只有 0–8，其余一律拒绝（2 现在是 ziranma，不再是非法值）"
        );
        assert_eq!(
            unsafe { lx_host_set_scheme(ptr::null_mut(), 1) },
            LxStatus::InvalidArgument
        );
        assert_eq!(
            unsafe { engine_config(host) }.scheme.canonical_name(),
            Some("ninekey"),
            "失败调用不得改变已安装方案"
        );
        unsafe { lx_host_destroy(host) };
    }

    /// 七套内置双拼在 FFI 编码表里都是真实方案：`0 = quanpin`、`1..=7` 为双拼。
    ///
    /// 每套方案覆盖三件事：创建期编码直接生效、运行时切换、**用该方案自己的原码**
    /// 输入 `hao` 并提交原词。原码不是硬编码常量，而是从方案表反查 —— 否则把某套
    /// 键盘布局的假设写死在测试里，只会验证测试自己。
    #[test]
    fn double_pinyin_scheme_codes_are_all_real() {
        const SCHEMES: [(u32, &str); 7] = [
            (1, "xiaohe"),
            (2, "ziranma"),
            (3, "microsoft"),
            (4, "sogou"),
            (5, "abc"),
            (6, "jiajia"),
            (7, "ziguang"),
        ];

        fn raw_keys(name: &str, syllable: &str) -> [u8; 2] {
            let id = pinyin::syllable_id(syllable).expect("合法音节");
            pinyin::shuangpin::table_for_name(name)
                .expect("内置方案表")
                .encode(id)
                .expect("该方案可编码的音节")
        }

        /// 取帧里的上屏文本（UTF-8），用于断言“原码提交了原词”。
        unsafe fn commit_text(frame: *const LxFrame) -> String {
            let frame = unsafe { &*frame };
            if frame.commit.len == 0 {
                return String::new();
            }
            let bytes =
                unsafe { slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
            core::str::from_utf8(bytes).unwrap().to_owned()
        }

        // 编码表：0..=8 全部解析到真实 `InputScheme`，9 起一律非法。
        let mut expected = vec![(0u32, "quanpin")];
        expected.extend(SCHEMES);
        expected.push((8, "ninekey"));
        for (code, name) in &expected {
            assert_eq!(
                scheme_from(*code)
                    .unwrap_or_else(|_| panic!("code {code} 必须可解析"))
                    .canonical_name(),
                Some(*name)
            );
        }
        for code in [9u32, u32::MAX] {
            assert_eq!(
                scheme_from(code).err(),
                Some(LxStatus::InvalidArgument),
                "code {code} 必须越界拒绝"
            );
        }

        let (_dir, dict) = sample_dict();

        // create + display + 原码提交：每套方案一个全新 host。
        for (code, name) in SCHEMES {
            let mut cfg = config(&dict, None);
            cfg.scheme = code;
            let host = unsafe { create_host(&cfg) };
            assert_eq!(
                unsafe { engine_config(host) }.scheme.canonical_name(),
                Some(name),
                "创建期 scheme={code} 必须真的装成 {name}"
            );
            let raw = raw_keys(name, "hao");
            let keys = core::str::from_utf8(&raw).expect("原码是 ASCII 键");
            let frame = unsafe { feed(host, keys) };
            let texts = unsafe { published_texts(frame) };
            assert!(
                texts.iter().any(|text| text == "好"),
                "{name} 的原码 {keys:?} 必须命中「好」：{texts:?}"
            );
            // Space = 选中首候选，走正常提交路径（不是测试专用捷径）。
            let frame = unsafe { process(host, &event(LX_EV_SPACE, 0)) };
            assert_eq!(
                unsafe { (*frame).preedit_count },
                0,
                "{name} 提交后组合区清空"
            );
            assert_eq!(unsafe { commit_text(frame) }, "好", "{name} 原码提交原词");
            unsafe { lx_host_destroy(host) };
        }

        // switch：同一个 host 上逐个切换，真实变化恰好推进一次 generation；
        // 重复设置同一编码是 no-op；切走以后旧方案的原码立刻失效（stale）。
        let host = unsafe { create_host(&config(&dict, None)) };
        for (code, name) in SCHEMES {
            let before = unsafe { (*host.cast::<LxHostInner>()).generation };
            assert_eq!(unsafe { lx_host_set_scheme(host, code) }, LxStatus::Ok);
            let switched = unsafe { (*host.cast::<LxHostInner>()).generation };
            assert_eq!(
                switched,
                before.wrapping_add(1),
                "{name} 切换必须恰好推进一次 generation"
            );
            assert_eq!(
                unsafe { engine_config(host) }.scheme.canonical_name(),
                Some(name)
            );
            assert_eq!(unsafe { lx_host_set_scheme(host, code) }, LxStatus::Ok);
            assert_eq!(
                unsafe { (*host.cast::<LxHostInner>()).generation },
                switched,
                "同方案重复设置是 no-op"
            );
            // 该方案自己的原码此刻必须成立。
            let raw = raw_keys(name, "hao");
            let keys = core::str::from_utf8(&raw).expect("原码是 ASCII 键");
            let frame = unsafe { feed(host, keys) };
            assert!(
                unsafe { published_texts(frame) }
                    .iter()
                    .any(|text| text == "好"),
                "{name} 切换后原码 {keys:?} 必须命中「好」"
            );
            // 清掉组合区，进入下一轮。
            let frame = unsafe { process(host, &event(LX_EV_SPACE, 0)) };
            assert_eq!(unsafe { (*frame).preedit_count }, 0);
        }
        // stale 规则：切换方案时正在进行的组合必须被丢弃（旧布局的按键不能带进
        // 新方案，否则 `m;` 这类对会在错误的表里被解释）。
        let frame = unsafe { feed(host, "m") };
        assert_eq!(unsafe { (*frame).preedit_count }, 1);
        assert_eq!(unsafe { lx_host_set_scheme(host, 0) }, LxStatus::Ok);
        let after = unsafe { &*host.cast::<LxHostInner>() };
        assert!(after.preedit.is_empty(), "切换方案后旧组合不得残留");
        assert_eq!(
            after
                .cached_candidate_snapshot
                .as_ref()
                .map_or(0, |snapshot| snapshot.len()),
            0,
            "切换方案后旧方案的候选不得残留"
        );
        unsafe { lx_host_destroy(host) };
    }

    /// `lx_host_can_accept_input_key`：只读询问，绝不推进状态。
    ///
    /// 这是 Swift 在把 `;` 交给输入法**之前**的唯一判据：`;` 只在用到它的双拼方案里、
    /// 且正落在一个未配对首键之后才属于输入法，否则必须按普通中文标点处理。
    #[test]
    fn can_accept_input_key_is_readonly_and_fails_closed() {
        let (_dir, dict) = sample_dict();

        // 1) 参数校验：null 句柄 / null 输出都拒绝；输出在任何失败路径都先清零。
        let mut out: u8 = 255;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(ptr::null_mut(), b';', &mut out) },
            LxStatus::InvalidArgument
        );
        assert_eq!(out, 0, "失败不得残留调用者旧值");
        let host = unsafe { create_host(&config(&dict, None)) };
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b';', ptr::null_mut()) },
            LxStatus::InvalidArgument
        );

        // 2) 全拼：`;` 从来不属于输入法。
        let mut out: u8 = 255;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b';', &mut out) },
            LxStatus::Ok
        );
        assert_eq!(out, 0);
        unsafe { lx_host_destroy(host) };

        // 3) 用分号的方案（microsoft）：空组合时 0，首键之后 1；且全程只读。
        let mut cfg = config(&dict, None);
        cfg.scheme = 3;
        let host = unsafe { create_host(&cfg) };
        let mut out: u8 = 255;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b';', &mut out) },
            LxStatus::Ok
        );
        assert_eq!(out, 0, "没有首键可配对时 `;` 不是输入法键");
        let frame = unsafe { feed(host, "m") };
        let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
        let preedit = unsafe { (*frame).preedit_count };
        let candidates = unsafe { (*frame).candidate_count };
        let mut out: u8 = 0;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b';', &mut out) },
            LxStatus::Ok
        );
        assert_eq!(out, 1, "microsoft 的 `m;` 是一个合法双拼对");
        // 只读：generation / 组合区 / 候选 / 帧指针都没被动过。
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).generation },
            generation,
            "询问不得推进 generation"
        );
        let after = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(after.preedit.len(), preedit as usize);
        assert_eq!(
            after
                .cached_candidate_snapshot
                .as_ref()
                .map_or(0, |snapshot| snapshot.len()),
            candidates as usize
        );
        // 普通字符键依然是输入法键。
        let mut out: u8 = 0;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b'a', &mut out) },
            LxStatus::Ok
        );
        assert_eq!(out, 1);
        unsafe { lx_host_destroy(host) };

        // 4) 声明了 `;` 之外布局的方案（ziranma 不用分号）：首键之后仍然 0。
        let mut cfg = config(&dict, None);
        cfg.scheme = 2;
        let host = unsafe { create_host(&cfg) };
        let _ = unsafe { feed(host, "m") };
        let mut out: u8 = 255;
        assert_eq!(
            unsafe { lx_host_can_accept_input_key(host, b';', &mut out) },
            LxStatus::Ok
        );
        assert_eq!(out, 0, "ziranma 不用分号，`;` 必须留给宿主当标点");
        unsafe { lx_host_destroy(host) };
    }

    /// 把 directory 下的文件读成 `(相对路径, 字节数)` 快照，用于证明「清统计不动词条」。
    fn dir_snapshot(root: &Path) -> Vec<(String, u64)> {
        let mut out = Vec::new();
        let mut stack = vec![root.to_path_buf()];
        while let Some(dir) = stack.pop() {
            let Ok(entries) = std::fs::read_dir(&dir) else {
                continue;
            };
            for entry in entries.flatten() {
                let path = entry.path();
                if path.is_dir() {
                    stack.push(path);
                } else if let Ok(meta) = entry.metadata() {
                    let rel = path
                        .strip_prefix(root)
                        .unwrap_or(&path)
                        .to_string_lossy()
                        .into_owned();
                    out.push((rel, meta.len()));
                }
            }
        }
        out.sort();
        out
    }

    /// `lx_host_clear_learning_statistics`：清统计 / 上下文，但**不动用户词条**。
    ///
    /// 三条硬约束：组合进行中拒绝且零副作用；`*out_frame` 任何失败路径都先置 null；
    /// 词条文件在这个入口之后逐字节不变（统计文件可以变）。
    #[test]
    fn clear_learning_statistics_keeps_user_words_and_fails_closed() {
        let (_dict_dir, dict) = sample_dict();
        let learn = tempfile::tempdir().unwrap();

        // 参数校验：null 句柄 / null 输出都拒绝；输出先置 null。
        let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };
        let mut frame: *const LxFrame = ptr::dangling();
        assert_eq!(
            unsafe { lx_host_clear_learning_statistics(ptr::null_mut(), &mut frame) },
            LxStatus::InvalidArgument
        );
        assert!(frame.is_null(), "失败不得残留调用者旧指针");
        assert_eq!(
            unsafe { lx_host_clear_learning_statistics(host, ptr::null_mut()) },
            LxStatus::InvalidArgument
        );

        // 组合进行中：Deferred ⇒ InvalidArgument，且 generation / 组合 / 缓存全不动。
        let _ = unsafe { feed(host, "hao") };
        let before = unsafe { (*host.cast::<LxHostInner>()).generation };
        let mut frame: *const LxFrame = ptr::dangling();
        assert_eq!(
            unsafe { lx_host_clear_learning_statistics(host, &mut frame) },
            LxStatus::InvalidArgument
        );
        assert!(frame.is_null());
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(inner.generation, before, "被拒绝时不得推进 generation");
        assert!(!inner.preedit.is_empty(), "活跃组合必须原样保留");
        let _ = inner;

        // 提交一个词并落盘，得到真实的词条 / 统计文件。
        let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };
        assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
        let words_before = dir_snapshot(learn.path());
        let candidates_before = unsafe { (*host.cast::<LxHostInner>()).engine.candidates(0, 16) };

        // 空闲时清除：成功、发新帧、推进一次 generation。
        let before = unsafe { (*host.cast::<LxHostInner>()).generation };
        let mut frame: *const LxFrame = ptr::null();
        assert_eq!(
            unsafe { lx_host_clear_learning_statistics(host, &mut frame) },
            LxStatus::Ok
        );
        assert!(!frame.is_null(), "成功必须返回新帧");
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(inner.generation, before.wrapping_add(1));
        assert!(
            inner.engine.last_commit().is_none(),
            "末词记忆（上下文）必须被清掉"
        );
        // 用户词条与 L1 候选集合不受影响。
        let candidates_after = inner.engine.candidates(0, 16);
        assert_eq!(
            candidates_after.len(),
            candidates_before.len(),
            "清统计不得删掉候选/词条"
        );

        // 词条文件逐字节不变（统计文件可以变，这里只要求“不被删除、不被截断”）。
        let words_after = dir_snapshot(learn.path());
        let word_entries: Vec<_> = words_before
            .iter()
            .filter(|(path, _)| path.contains("word"))
            .cloned()
            .collect();
        for entry in &word_entries {
            assert!(
                words_after.iter().any(|after| after == entry),
                "词条文件 {entry:?} 必须原样保留：清统计不是删词"
            );
        }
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

/// Shared staleness/bounds check for the checked Wubi select entries: the row must
/// still belong to the frame the caller originated from (same session + generation)
/// and the display index must still be in range. Returns the Engine base index.
fn validated_wubi_select_index(
    inner: &mut LxHostInner,
    session_id: u64,
    generation: u64,
    index: u32,
) -> Result<u32, LxStatus> {
    if !inner.is_wubi86() || inner.session_id != session_id || inner.generation != generation {
        return Err(LxStatus::StaleResult);
    }
    match inner.display_total() {
        Ok(total) if (index as usize) < total => (),
        _ => return Err(LxStatus::InvalidArgument),
    }
    Ok(inner.base_index(index))
}

/// Select a Wubi row only from its originating published frame.
///
/// This entry never feeds the learner: it dispatches through the engine's raw
/// `Select` path, same as the legacy `LX_EV_SPACE` / `LX_EV_DIGIT` events, none of
/// which carry a privacy decision for the resolved candidate text. Use
/// `lx_host_select_wubi_checked_learnable` for a selection that may be learned.
/// # Safety
/// `host` must be a live handle and `out_frame` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_wubi_checked(
    host: *mut LxHost,
    session_id: u64,
    generation: u64,
    index: u32,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if host.is_null() || out_frame.is_null() {
                return LxStatus::InvalidArgument;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let base = match validated_wubi_select_index(inner, session_id, generation, index) {
                Ok(base) => base,
                Err(status) => return status,
            };
            match inner.handle_key(KeyEvent::Select(base), false) {
                Ok((frame, _)) => {
                    unsafe {
                        *out_frame = frame;
                    }
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}

/// Select a Wubi row only from its originating published frame, with an explicit
/// per-call learning override.
///
/// `allow_learning == 0` commits the resolved candidate text without feeding the
/// learner for this single selection, regardless of the engine's global learning
/// switch (`lx_host_set_learning_enabled`): it never flips that switch and never
/// republishes a frame for it, so no other session/app observes a pause. Host
/// callers use this when the identity-bound candidate text at `index` (read from
/// the same originating frame used for staleness checking) matches the local
/// privacy policy's sensitive-content rules.
///
/// Staleness / bounds checking is identical to `lx_host_select_wubi_checked`: a
/// session/generation mismatch or an out-of-range index is rejected rather than
/// silently reused.
/// # Safety
/// `host` must be a live handle and `out_frame` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lx_host_select_wubi_checked_learnable(
    host: *mut LxHost,
    session_id: u64,
    generation: u64,
    index: u32,
    allow_learning: u32,
    out_frame: *mut *const LxFrame,
) -> LxStatus {
    unsafe {
        clear_slice_borrow(host);
        clear_ai_borrow(host);
    }
    ffi_guard(
        || {
            if host.is_null() || out_frame.is_null() || allow_learning > 1 {
                return LxStatus::InvalidArgument;
            }
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            let base = match validated_wubi_select_index(inner, session_id, generation, index) {
                Ok(base) => base,
                Err(status) => return status,
            };
            let keys_before = inner.engine.keys().to_vec();
            let segments_before = inner.engine.segment_count();
            let auxiliary_before = inner.engine.auxiliary_snapshot();
            inner.invalidate_candidates();
            inner.generation = inner.generation.wrapping_add(1);
            let engine_frame =
                inner
                    .engine
                    .select_wubi86_checked(base as usize, usize::MAX, allow_learning == 1);
            match inner.finish_key_transaction(
                engine_frame,
                &keys_before,
                segments_before,
                &auxiliary_before,
                false,
            ) {
                Ok((frame, _)) => {
                    unsafe {
                        *out_frame = frame;
                    }
                    LxStatus::Ok
                }
                Err(status) => status,
            }
        },
        LxStatus::Internal,
    )
}
