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
//! Track A 当前阶段字段 fallback（不自行新增 `Engine` 字段）：
//! - `generation` 固定写 0：由后续 host session/process 负责；
//! - `window_start` / `highlight` 固定写 0：由后续 `LxHostInner` 导航状态负责；
//! - `error_stage` / `error_code` / `error_flags` / `error_detail` 清 0（无错误）。
//!
//! 整数溢出策略：本模块不使用 `unwrap`/`expect`。所有 `usize → u32` 走 checked 转换；
//! 一旦溢出（现实中不可达，向量总长受内存限制），`publish` 不 panic，而是发布一个
//! 确定的空安全帧（全零计数 / 空指针），保证 ABI 视图始终自洽。

use core::ptr;

use engine::{CandidateKind, Frame, PreeditKind, TextRef};

use crate::abi::{
    LX_ABI_VERSION, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION, LX_CAND_KIND_RAW,
    LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD, LX_CAND_SOURCE_OWNED, LX_CAND_SOURCE_STATIC,
    LX_PREEDIT_KIND_COMMITTED, LX_PREEDIT_KIND_PENDING, LX_PREEDIT_KIND_RAW, LxBytes,
    LxCandidate, LxFrame, LxPreedit, LxStatus,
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
        CandidateKind::Sentence => LX_CAND_KIND_SENTENCE,
        CandidateKind::Word => LX_CAND_KIND_WORD,
        CandidateKind::Char => LX_CAND_KIND_CHAR,
        CandidateKind::Raw => LX_CAND_KIND_RAW,
        CandidateKind::Completion => LX_CAND_KIND_COMPLETION,
    }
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
    }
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
            frame: empty_frame(0),
        }
    }

    /// 发布一帧：拥有 `engine_frame` 的全部文本并返回指向内部 `LxFrame` 的指针。
    ///
    /// `resolve` 把 [`TextRef`] 解析为文本（Task 2d 传入 `|t| engine.resolve(t)`）；
    /// `Static` 与 `Owned` 都经此解析。返回值只在下一次同 `store` 调用前有效。
    ///
    /// 若内部计数/长度溢出 `u32`（现实中不可达），不 panic，改为发布确定空安全帧。
    pub fn publish<R>(&mut self, engine_frame: &Frame, session_id: u64, resolve: R) -> *const LxFrame
    where
        R: Fn(&TextRef) -> &str,
    {
        match self.try_publish(engine_frame, session_id, resolve) {
            Some(frame) => frame,
            None => self.publish_empty(session_id),
        }
    }

    /// 复位为确定空帧：计数 0、指针 null、`session_id` 清 0，并返回新帧指针。
    ///
    /// 应在下一次 `process` 前调用；返回指针与 [`Self::publish`] 遵循同一有效期
    /// （下次同 `store` 调用前）。调用 `clear` 会使此前 `publish` 返回的指针失效。
    pub fn clear(&mut self) -> *const LxFrame {
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();
        self.frame = empty_frame(0);
        ptr::addr_of!(self.frame)
    }

    /// 发布空安全帧并返回其指针。
    fn publish_empty(&mut self, session_id: u64) -> *const LxFrame {
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();
        self.frame = empty_frame(session_id);
        ptr::addr_of!(self.frame)
    }

    /// 尝试发布；计数/长度无法用 `u32` 表示时返回 `None`。
    fn try_publish<R>(
        &mut self,
        engine_frame: &Frame,
        session_id: u64,
        resolve: R,
    ) -> Option<*const LxFrame>
    where
        R: Fn(&TextRef) -> &str,
    {
        // 第一步：清空旧状态，随后先把**全部** bytes 拷进 scratch 并记录 (offset, len)。
        self.scratch.clear();
        self.preedit_segments.clear();
        self.candidates.clear();

        let mut preedit_spans: Vec<(usize, usize)> =
            Vec::with_capacity(engine_frame.preedit.len());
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
            self.scratch.extend_from_slice(text.as_bytes());
            candidate_spans.push((offset, self.scratch.len() - offset));
            self.candidates.push(LxCandidate {
                text: EMPTY_BYTES,
                key_span: u32::from(candidate.key_span),
                kind: candidate_kind(candidate.kind),
                source,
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
        let commit_bytes = bytes_view(&self.scratch, commit_offset, commit_len);

        self.frame = LxFrame {
            size: core::mem::size_of::<LxFrame>() as u32,
            version: LX_ABI_VERSION,
            generation: 0,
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
            window_start: 0,
            highlight: 0,
            truncated: u32::from(engine_frame.truncated),
            commit: commit_bytes,
            persist_hint: u32::from(engine_frame.persist_hint),
            error_stage: 0,
            error_code: LxStatus::Ok as u32,
            error_flags: 0,
            error_detail: EMPTY_BYTES,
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
}
