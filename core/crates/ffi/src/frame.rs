//! Track A 帧快照存储：把 `engine::Frame` 的拥有型文本拷贝进内部 `scratch`，
//! 再以 [`LxFrame`] 的只读裸指针视图交给宿主（Task 2c）。
//!
//! 所有权与生命周期：
//! - 所有文本 bytes（preedit、candidate、commit）先整体 `extend_from_slice` 进
//!   `self.scratch`，**全部拷贝完成后**才回填指针；因此指针形成后 `scratch` 不再增长，
//!   已发布视图在「下一次同一 handle 调用」前一直有效。
//! - 返回的 `*const LxFrame` 指向 `self.frame`，生命周期与 `self` 绑定；宿主跨调用
//!   保存必须复制字节。
//! - `FrameStore` 及其方法为 plain `pub`，**只为 Rust 内部集成测试/组合**提供；
//!   它们不是 `extern "C"`、无 `#[no_mangle]`，cbindgen 的显式 export 列表不含本类型，
//!   因此 C ABI 头文件不会暴露它们。
//!
//! 展示层字段由调用方（Task 2d 的 `LxHostInner`）持有并逐次传入：
//! - `generation` / `window_start` / `highlight` 由 `publish` 参数写入，**不再 hardcode 0**；
//! - `error_stage` / `error_code` / `error_flags` / `error_detail` 正常发布时清 0（无错误）。
//!
//! 整数溢出策略：本模块不使用 `unwrap`/`expect`。所有 `usize → u32` 走 checked 转换；
//! 一旦溢出（现实中不可达，向量总长受内存限制），`publish` 不 panic，而是发布一个
//! **可检测的非 `OK`** 错误帧：保留 `session_id`，`error_stage = LX_STAGE_FRAME`、
//! `error_code = LxStatus::Internal`、`error_flags = 0`，其余计数/指针/文本全空。
//! `clear` 仍返回正常 `OK` 复位帧（不是错误）。

use core::ptr;

use engine::{CandidateKind, Frame, PreeditKind, TextRef};

use crate::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION,
    LX_CAND_KIND_EMOJI, LX_CAND_KIND_RAW, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD,
    LX_CAND_SOURCE_OWNED, LX_CAND_SOURCE_STATIC, LX_PREEDIT_KIND_COMMITTED,
    LX_PREEDIT_KIND_PENDING, LX_PREEDIT_KIND_RAW, LX_STAGE_FRAME, LxBytes, LxCandidate, LxFrame,
    LxPinyinChoice, LxPreedit, LxStatus,
};

/// 空字节表示：`ptr == NULL, len == 0`（ABI 约定）。
const EMPTY_BYTES: LxBytes = LxBytes {
    ptr: ptr::null(),
    len: 0,
    _pad: 0,
};

/// 引擎 `PreeditKind` → `LX_PREEDIT_KIND_*`。
const fn preedit_kind(kind: PreeditKind) -> u32 {
    match kind {
        PreeditKind::Committed => LX_PREEDIT_KIND_COMMITTED,
        PreeditKind::Pending => LX_PREEDIT_KIND_PENDING,
        PreeditKind::Raw => LX_PREEDIT_KIND_RAW,
    }
}

/// 引擎 `CandidateKind` → `LX_CAND_KIND_*`。
const fn candidate_kind(kind: CandidateKind) -> u32 {
    match kind {
        CandidateKind::Wubi86 => crate::abi::LX_CAND_KIND_WUBI86,
        CandidateKind::Sentence => LX_CAND_KIND_SENTENCE,
        CandidateKind::Word => LX_CAND_KIND_WORD,
        CandidateKind::Char => LX_CAND_KIND_CHAR,
        CandidateKind::English => LX_CAND_KIND_WORD,
        CandidateKind::Raw => LX_CAND_KIND_RAW,
        CandidateKind::Completion => LX_CAND_KIND_COMPLETION,
        CandidateKind::Utility { .. } => crate::abi::LX_CAND_KIND_UTILITY,
        CandidateKind::Emoji => LX_CAND_KIND_EMOJI,
        CandidateKind::PersonalExpression { .. } => crate::abi::LX_CAND_KIND_PERSONAL_EXPRESSION,
    }
}

fn candidate_flags(kind: CandidateKind) -> u32 {
    u32::from(matches!(kind, CandidateKind::English)) * LX_CAND_FLAG_ENGLISH
}

/// 一个自洽的空帧（全零计数、空指针、`LxStatus::Ok`）。
const fn empty_frame(session_id: u64) -> LxFrame {
    LxFrame {
        size: core::mem::size_of::<LxFrame>() as u32,
        version: LX_ABI_VERSION,
        generation: 0,
        session_id,
        preedit_ptr: ptr::null(),
        preedit_count: 0,
        has_more: 0,
        candidates_ptr: ptr::null(),
        candidate_count: 0,
        window_start: 0,
        highlight: 0,
        truncated: 0,
        commit: EMPTY_BYTES,
        persist_hint: 0,
        error_stage: 0,
        error_code: LxStatus::Ok as u32,
        error_flags: 0,
        error_detail: EMPTY_BYTES,
        candidate_abi_version: crate::abi::LX_CANDIDATE_ABI_VERSION,
        candidate_stride: core::mem::size_of::<LxCandidate>() as u32,
        pinyin_choices_ptr: ptr::null(),
        pinyin_choices_count: 0,
        pinyin_choices_stride: core::mem::size_of::<LxPinyinChoice>() as u32,
    }
}

/// 一个可检测的内部错误帧：保留 `session_id`，其余计数/指针/文本全空。
///
/// 用于 `publish` 在计数/长度无法用 `u32` 表示时的安全降级——宿主可据
/// `error_code != LxStatus::Ok` 判定失败，绝不会把降级帧误读为正常空帧。
const fn internal_error_frame(session_id: u64) -> LxFrame {
    let mut frame = empty_frame(session_id);
    frame.error_stage = LX_STAGE_FRAME;
    frame.error_code = LxStatus::Internal as u32;
    frame.error_flags = 0;
    frame
}

/// 从**已冻结**的 `scratch` 生成借用视图。
///
/// 不变量：调用方保证 `offset + len <= scratch.len()`；`scratch` 此后不再增长
/// （因此返回指针在下次 `publish`/`clear` 前有效）。`len == 0` 或 `len` 无法用
/// `u32` 表示时返回空表示（不 panic、不越界切片）。
fn bytes_view(scratch: &[u8], offset: usize, len: usize) -> LxBytes {
    let Ok(len32) = u32::try_from(len) else {
        return EMPTY_BYTES;
    };
    if len32 == 0 {
        return EMPTY_BYTES;
    }
    LxBytes {
        // 安全切片索引：offset+len 由内部布局不变量保证在界内。
        ptr: scratch[offset..offset + len].as_ptr(),
        len: len32,
        _pad: 0,
    }
}

/// 拥有型帧快照存储。
///
/// 见模块文档：`pub` 仅为 Rust 内部测试/组合用途，不进入 C ABI。
pub struct FrameStore {
    /// 拥有所有文本 bytes；`LxFrame` 的指针指向此缓冲。
    scratch: Vec<u8>,
    /// preedit 视图（`text` 指向 `scratch`）。
    preedit_segments: Vec<LxPreedit>,
    /// candidate 视图（`text` 指向 `scratch`）。
    candidates: Vec<LxCandidate>,
    pinyin_choices: Vec<LxPinyinChoice>,
    /// 宿主可见的帧头（其指针字段指向上述缓冲）。
    frame: LxFrame,
}

impl FrameStore {
    /// 新建空存储。
    pub fn new() -> Self {
        Self {
            scratch: Vec::new(),
            preedit_segments: Vec::new(),
            candidates: Vec::new(),
            pinyin_choices: Vec::new(),
            frame: empty_frame(0),
        }
    }

    /// 确认延迟学习后只更新提示，保持当前帧代次和借用数据不变。
    pub(crate) fn set_persist_hint(&mut self, hint: bool) {
        self.frame.persist_hint = u32::from(hint);
    }

    /// 当前帧指针（只读）。
    ///
    /// 不改变 `FrameStore` 任何状态（不重排、不发布、不复位）；返回值遵循与
    /// [`Self::publish`] 相同的有效期——下一次同一 `store` 的发布/复位前有效，跨调用
    /// 保存必须复制字节。
    pub fn current(&self) -> *const LxFrame {
        ptr::addr_of!(self.frame)
    }

    /// 空存储是否处于 `OK` 状态（供测试区分「正常空帧」与「内部错误帧」）。
    #[cfg(test)]
    fn is_ok(&self) -> bool {
        self.frame.error_code == LxStatus::Ok as u32
    }

    /// 发布一帧：拥有 `engine_frame` 的全部文本并返回指向内部 `LxFrame` 的指针。
    ///
    /// `generation` / `window_start` / `highlight` 为宿主（Task 2d `LxHostInner`）
    /// 持有的展示层状态，逐次写入帧头；不再 hardcode 0。
    ///
    /// `resolve` 把 [`TextRef`] 解析为**拥有型** bytes（Task 2d 传入
    /// `|t| engine.resolve(t).as_bytes().to_vec()`）；`Static` 与 `Owned` 都经此解析。
    /// 之所以返回 `Vec<u8>` 而非 `&str`：`Engine::resolve<'a>(&'a self, &'a TextRef)` 把
    /// self 与 text 的生命期绑定在一起，捕获 engine 的闭包无法满足 `Fn(&TextRef) -> &str`
    /// 所需的 HRTB；让 resolver 交出拥有型 bytes 后闭包参数生命期无歧义，可如实编译。
    /// 返回值只在下一次同 `store` 调用前有效。
    ///
    /// 若内部计数/长度溢出 `u32`（现实中不可达），不 panic，改为发布一个
    /// **可检测的非 `OK`** 内部错误帧（见 [`internal_error_frame`]）。
    pub fn publish<R>(
        &mut self,
        engine_frame: &Frame,
        session_id: u64,
        generation: u64,
        window_start: u32,
        highlight: u32,
        resolve: R,
    ) -> *const LxFrame
    where
        R: Fn(&TextRef) -> Vec<u8>,
    {
        match self.try_publish(
            engine_frame,
            session_id,
            generation,
            window_start,
            highlight,
            resolve,
        ) {
            Some(frame) => frame,
            None => self.publish_internal_error(session_id),
        }
    }

    /// 复位为正常（`OK`）空帧：计数 0、指针 null、`session_id` / `generation` /
    /// `window_start` / `highlight` 清 0，并返回新帧指针。**不是错误帧**。
    ///
    /// 返回 `*const LxFrame` 而非 `()`：Stacked Borrows 下 `&mut self` 调用会使此前
    /// `publish`/`clear` 返回的指针失效，若让测试经旧指针观测复位状态即为 UB（Miri 已实证）。
    /// 返回复位后指针使调用方能在同一有效期契约内观测 `count=0 / null pointers`。
    /// 返回指针与 [`Self::publish`] 遵循同一有效期（下次同 `store` 调用前）。
    pub fn clear(&mut self) -> *const LxFrame {
        self.clear_with(0, 0, 0, 0)
    }

    /// 复位为正常（`OK`）空帧，但写入调用方提供的展示层 metadata：`session_id` /
    /// `generation` / `window_start` / `highlight` 逐项写入，计数 0、指针 null、无错误。
    /// **不是错误帧**。Task 2d 的 `Reset` 路径用它发布「复位后仍带当前 generation 的
    /// 正常空帧」——旧 [`Self::clear`] 恒写 0，无法表达复位后自增的 generation。
    ///
    /// 返回值有效期与 [`Self::publish`] 相同（下次同 `store` 调用前）。
    pub fn clear_with(
        &mut self,
        session_id: u64,
        generation: u64,
        window_start: u32,
        highlight: u32,
    ) -> *const LxFrame {
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();
        self.pinyin_choices.clear();
        let mut frame = empty_frame(session_id);
        frame.generation = generation;
        frame.window_start = window_start;
        frame.highlight = highlight;
        self.frame = frame;
        ptr::addr_of!(self.frame)
    }

    /// 发布可检测的内部错误帧（保留 `session_id`），返回其指针。
    fn publish_internal_error(&mut self, session_id: u64) -> *const LxFrame {
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();
        self.pinyin_choices.clear();
        self.frame = internal_error_frame(session_id);
        ptr::addr_of!(self.frame)
    }

    /// 尝试发布；计数/长度无法用 `u32` 表示时返回 `None`。
    fn try_publish<R>(
        &mut self,
        engine_frame: &Frame,
        session_id: u64,
        generation: u64,
        window_start: u32,
        highlight: u32,
        resolve: R,
    ) -> Option<*const LxFrame>
    where
        R: Fn(&TextRef) -> Vec<u8>,
    {
        // 第一步：清空旧状态，随后先把**全部** bytes 拷进 scratch 并记录 (offset, len)。
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();
        self.pinyin_choices.clear();

        let mut preedit_spans: Vec<(usize, usize)> = Vec::with_capacity(engine_frame.preedit.len());
        for segment in &engine_frame.preedit {
            let offset = self.scratch.len();
            self.scratch.extend_from_slice(segment.text.as_bytes());
            preedit_spans.push((offset, self.scratch.len() - offset));
            self.preedit_segments.push(LxPreedit {
                text: EMPTY_BYTES,
                kind: preedit_kind(segment.kind),
                _pad: 0,
            });
        }

        let mut candidate_spans: Vec<(usize, usize)> =
            Vec::with_capacity(engine_frame.candidates.len());
        for candidate in &engine_frame.candidates {
            let source = match &candidate.text {
                TextRef::Static { .. } => LX_CAND_SOURCE_STATIC,
                TextRef::Owned(_) => LX_CAND_SOURCE_OWNED,
            };
            let text = resolve(&candidate.text);
            let offset = self.scratch.len();
            self.scratch.extend_from_slice(&text);
            candidate_spans.push((offset, self.scratch.len() - offset));
            self.candidates.push(LxCandidate {
                text: EMPTY_BYTES,
                key_span: u32::from(candidate.key_span),
                kind: candidate_kind(candidate.kind),
                source,
                flags: candidate_flags(candidate.kind),
            });
        }

        let mut pinyin_spans: Vec<(usize, usize)> =
            Vec::with_capacity(engine_frame.pinyin_choices.len());
        for choice in &engine_frame.pinyin_choices {
            let offset = self.scratch.len();
            self.scratch.extend_from_slice(choice.text.as_bytes());
            pinyin_spans.push((offset, self.scratch.len() - offset));
            self.pinyin_choices.push(LxPinyinChoice {
                text: EMPTY_BYTES,
                key_span: u32::from(choice.key_span),
                _pad: 0,
            });
        }

        let commit_offset = self.scratch.len();
        let commit = engine_frame.commit.as_deref();
        if let Some(text) = commit {
            self.scratch.extend_from_slice(text.as_bytes());
        }
        let commit_len = self.scratch.len() - commit_offset;

        // 第二步：所有拷贝完成后冻结计数；任一计数无法用 u32 表示即安全降级。
        let preedit_count = u32::try_from(self.preedit_segments.len()).ok()?;
        let candidate_count = u32::try_from(self.candidates.len()).ok()?;
        // scratch 总长可 u32 表示 ⇒ 所有子偏移/长度均可 u32 表示。
        u32::try_from(self.scratch.len()).ok()?;

        // 第三步：scratch 不再增长，回填指针。
        for (segment, &(offset, len)) in self.preedit_segments.iter_mut().zip(preedit_spans.iter())
        {
            segment.text = bytes_view(&self.scratch, offset, len);
        }
        for (candidate, &(offset, len)) in self.candidates.iter_mut().zip(candidate_spans.iter()) {
            candidate.text = bytes_view(&self.scratch, offset, len);
        }
        for (choice, &(offset, len)) in self.pinyin_choices.iter_mut().zip(pinyin_spans.iter()) {
            choice.text = bytes_view(&self.scratch, offset, len);
        }
        let commit_bytes = bytes_view(&self.scratch, commit_offset, commit_len);

        self.frame = LxFrame {
            size: core::mem::size_of::<LxFrame>() as u32,
            version: LX_ABI_VERSION,
            generation,
            session_id,
            preedit_ptr: if self.preedit_segments.is_empty() {
                ptr::null()
            } else {
                self.preedit_segments.as_ptr()
            },
            preedit_count,
            has_more: u32::from(engine_frame.has_more),
            candidates_ptr: if self.candidates.is_empty() {
                ptr::null()
            } else {
                self.candidates.as_ptr()
            },
            candidate_count,
            window_start,
            highlight,
            truncated: u32::from(engine_frame.truncated),
            commit: commit_bytes,
            persist_hint: u32::from(engine_frame.persist_hint),
            error_stage: 0,
            error_code: LxStatus::Ok as u32,
            error_flags: 0,
            error_detail: EMPTY_BYTES,
            candidate_abi_version: crate::abi::LX_CANDIDATE_ABI_VERSION,
            candidate_stride: core::mem::size_of::<LxCandidate>() as u32,
            pinyin_choices_ptr: if self.pinyin_choices.is_empty() {
                ptr::null()
            } else {
                self.pinyin_choices.as_ptr()
            },
            pinyin_choices_count: self.pinyin_choices.len() as u32,
            pinyin_choices_stride: core::mem::size_of::<LxPinyinChoice>() as u32,
        };

        Some(ptr::addr_of!(self.frame))
    }
}

impl Default for FrameStore {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    // 仅测试需要：生产路径不引用 `LX_STAGE_NONE`（正常帧直接写 0），
    // 放在此处以避免非 test 构建的 unused import。
    use crate::abi::LX_STAGE_NONE;

    #[test]
    fn bytes_view_degrades_on_overflow() {
        // len 无法用 u32 表示 → 空表示，不 panic、不切越界。
        let empty = bytes_view(&[], 0, usize::MAX);
        assert!(empty.ptr.is_null());
        assert_eq!(empty.len, 0);
    }

    #[test]
    fn bytes_view_empty_is_null() {
        let view = bytes_view(b"abc", 1, 0);
        assert!(view.ptr.is_null());
        assert_eq!(view.len, 0);
    }

    #[test]
    fn bytes_view_points_at_slice() {
        let buf = b"hello";
        let view = bytes_view(buf, 1, 3);
        assert!(!view.ptr.is_null());
        assert_eq!(view.len, 3);
        let read = unsafe { core::slice::from_raw_parts(view.ptr, view.len as usize) };
        assert_eq!(read, b"ell");
    }

    #[test]
    fn internal_error_frame_is_detectable_non_ok() {
        let frame = internal_error_frame(9);
        assert_eq!(frame.session_id, 9);
        assert_eq!(frame.error_stage, LX_STAGE_FRAME);
        assert_eq!(frame.error_code, LxStatus::Internal as u32);
        assert_eq!(frame.error_flags, 0);
        assert_eq!(frame.preedit_count, 0);
        assert_eq!(frame.candidate_count, 0);
        assert!(frame.preedit_ptr.is_null());
        assert!(frame.candidates_ptr.is_null());
        assert!(frame.commit.ptr.is_null());
        assert_eq!(frame.commit.len, 0);
        assert!(frame.error_detail.ptr.is_null());
        assert_eq!(frame.error_detail.len, 0);
    }

    #[test]
    fn publish_internal_error_helper_sets_non_ok() {
        let mut store = FrameStore::new();
        // 模拟 try_publish 溢出后 publish 走的安全降级路径。
        let ptr = store.publish_internal_error(77);
        let lx = unsafe { &*ptr };
        assert_eq!(lx.session_id, 77);
        assert_eq!(lx.error_stage, LX_STAGE_FRAME);
        assert_eq!(lx.error_code, LxStatus::Internal as u32);
        assert_eq!(lx.error_flags, 0);
        assert_eq!(lx.preedit_count, 0);
        assert_eq!(lx.candidate_count, 0);
        assert!(lx.preedit_ptr.is_null());
        assert!(lx.candidates_ptr.is_null());
        assert!(lx.commit.ptr.is_null());
        assert!(!store.is_ok());
    }

    #[test]
    fn english_candidate_sets_english_flag_and_word_kind() {
        let mut store = FrameStore::new();
        let frame = Frame {
            candidates: vec![engine::Candidate {
                text: TextRef::Owned("Application".to_owned()),
                key_span: 11,
                kind: CandidateKind::English,
            }],
            ..Frame::default()
        };
        let lx = unsafe {
            &*store.publish(&frame, 1, 1, 0, 0, |text| match text {
                TextRef::Owned(text) => text.as_bytes().to_vec(),
                TextRef::Static { .. } => Vec::new(),
            })
        };
        let candidate = unsafe { &*lx.candidates_ptr };
        assert_eq!(candidate.kind, crate::abi::LX_CAND_KIND_WORD);
        assert_eq!(candidate.flags, crate::abi::LX_CAND_FLAG_ENGLISH);
    }

    #[test]
    fn normal_empty_publish_is_ok_not_internal() {
        // 正常空帧（无溢出）不得误报 internal。
        let mut store = FrameStore::new();
        let frame = Frame::default();
        let lx = unsafe { &*store.publish(&frame, 5, 0, 0, 0, |_| Vec::new()) };
        assert_eq!(lx.error_code, LxStatus::Ok as u32);
        assert_eq!(lx.error_stage, LX_STAGE_NONE);
        assert_eq!(lx.error_flags, 0);
        assert!(store.is_ok());
    }

    #[test]
    fn clear_is_ok_reset_frame() {
        let mut store = FrameStore::new();
        let frame = Frame::default();
        let _ = store.publish(&frame, 5, 0, 0, 0, |_| Vec::new());
        let lx = unsafe { &*store.clear() };
        assert_eq!(lx.error_code, LxStatus::Ok as u32);
        assert_eq!(lx.error_stage, LX_STAGE_NONE);
        assert_eq!(lx.session_id, 0);
        assert!(store.is_ok());
    }

    #[test]
    fn clear_with_writes_metadata_and_is_ok_empty() {
        let mut store = FrameStore::new();
        let frame = Frame::default();
        let _ = store.publish(&frame, 5, 0, 7, 3, |_| Vec::new());

        let lx = unsafe { &*store.clear_with(11, 42, 0, 0) };
        assert_eq!(lx.error_code, LxStatus::Ok as u32);
        assert_eq!(lx.error_stage, LX_STAGE_NONE);
        assert_eq!(lx.session_id, 11);
        assert_eq!(lx.generation, 42);
        assert_eq!(lx.window_start, 0);
        assert_eq!(lx.highlight, 0);
        assert_eq!(lx.preedit_count, 0);
        assert_eq!(lx.candidate_count, 0);
        assert!(lx.preedit_ptr.is_null());
        assert!(lx.candidates_ptr.is_null());
        assert!(store.is_ok());
    }

    #[test]
    fn generation_window_and_highlight_are_written() {
        let mut store = FrameStore::new();
        let frame = Frame::default();
        let lx = unsafe { &*store.publish(&frame, 3, 42, 9, 2, |_| Vec::new()) };
        assert_eq!(lx.generation, 42);
        assert_eq!(lx.window_start, 9);
        assert_eq!(lx.highlight, 2);
    }
}
