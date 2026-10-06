//! 有界输入上下文：`ContextBuffer`、只读快照 `ContextWindow` 与输入边界信号。
//!
//! `ContextBuffer` 只保存最近有限窗口（4096 UTF-8 字节、最多 64 段），超限时
//! 按完整段淘汰最旧段，绝不截断任何单段。`ContextWindow` 是随请求传递的
//! owned 只读副本，请求建立后 Buffer 的变化不会修改已发出的快照。
//!
//! 本模块只做内存操作：不落盘、不记录用户文本、不读取系统时钟。所有时间由
//! 宿主通过 `BoundarySignal::now_ms` 原样注入并保留。

use crate::constants::{MAX_CONTEXT_BYTES, MAX_CONTEXT_SEGMENT_BYTES, MAX_CONTEXT_SEGMENTS};
use crate::{Cursor, Generation, SessionId, Source};

/// 上下文版本：每次 `append` / `clear` 递增，用于让旧 provider 结果失效。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ContextRevision(u64);

impl ContextRevision {
    #[must_use]
    pub const fn new(value: u64) -> Self {
        Self(value)
    }

    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }

    /// 推进到下一个版本；饱和于 `u64::MAX`，不 panic。
    #[must_use]
    pub const fn next(self) -> Self {
        Self(self.0.saturating_add(1))
    }
}

impl Default for ContextRevision {
    fn default() -> Self {
        Self(0)
    }
}

/// 一段已确认进入上下文的上屏文本及其来源。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContextSegment {
    pub text: String,
    pub source: Source,
    pub generation: Generation,
}

impl ContextSegment {
    #[must_use]
    pub const fn new(text: String, source: Source, generation: Generation) -> Self {
        Self {
            text,
            source,
            generation,
        }
    }

    /// 单段占用的 UTF-8 字节数。
    #[must_use]
    pub fn bytes(&self) -> usize {
        self.text.len()
    }
}

/// 请求建立时从 `ContextBuffer` 克隆出的只读、已裁剪快照。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContextWindow {
    revision: ContextRevision,
    segments: Vec<ContextSegment>,
    bytes: usize,
}

impl ContextWindow {
    #[must_use]
    pub const fn revision(&self) -> ContextRevision {
        self.revision
    }

    #[must_use]
    pub const fn bytes(&self) -> usize {
        self.bytes
    }

    #[must_use]
    pub fn segments(&self) -> &[ContextSegment] {
        &self.segments
    }
}

/// 输入边界的结构化种类；宿主报告，Rust 不猜测宿主全文。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum BoundaryKind {
    CandidateCommit,
    Punctuation,
    QuietPeriod,
    SendAction,
    FocusChange,
    ExplicitCorrection,
}

/// 边界指向的文本目标：本输入法记录的最近文本段。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TextTarget {
    pub session: SessionId,
    pub anchor: Cursor,
    pub head: Cursor,
}

impl TextTarget {
    #[must_use]
    pub const fn new(session: SessionId, anchor: Cursor, head: Cursor) -> Self {
        Self {
            session,
            anchor,
            head,
        }
    }

    #[must_use]
    pub const fn session(&self) -> SessionId {
        self.session
    }

    #[must_use]
    pub const fn anchor(&self) -> Cursor {
        self.anchor
    }

    #[must_use]
    pub const fn head(&self) -> Cursor {
        self.head
    }
}
/// 宿主注入的输入边界事件；时间原样保留，不做任何时钟读取。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BoundarySignal {
    kind: BoundaryKind,
    now_ms: u64,
    target: TextTarget,
    explicit: bool,
}

impl BoundarySignal {
    #[must_use]
    pub const fn new(kind: BoundaryKind, now_ms: u64, target: TextTarget, explicit: bool) -> Self {
        Self {
            kind,
            now_ms,
            target,
            explicit,
        }
    }

    #[must_use]
    pub const fn kind(&self) -> BoundaryKind {
        self.kind
    }

    /// 宿主注入的时间戳，原样返回，不做任何转换。
    #[must_use]
    pub const fn now_ms(&self) -> u64 {
        self.now_ms
    }

    #[must_use]
    pub const fn target(&self) -> TextTarget {
        self.target
    }

    #[must_use]
    pub const fn explicit(&self) -> bool {
        self.explicit
    }
}

/// 清空上下文的原因，用于 `ContextBuffer::clear` 推进 revision。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ContextClearReason {
    SessionEnd,
    FocusChange,
    SecureInput,
    UserReset,
}

/// 上下文操作的容量错误；Buffer 状态在错误路径保持不变。
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ContextError {
    #[error("context segment of {bytes} bytes exceeds the {limit} byte segment limit")]
    SegmentTooLarge { bytes: usize, limit: usize },
}

/// 有界上下文缓冲区：按完整段淘汰，不截断单段。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContextBuffer {
    session_id: SessionId,
    revision: ContextRevision,
    segments: Vec<ContextSegment>,
    bytes: usize,
    last_clear_reason: Option<ContextClearReason>,
}

impl ContextBuffer {
    #[must_use]
    pub const fn new(session_id: SessionId) -> Self {
        Self {
            session_id,
            revision: ContextRevision::new(0),
            segments: Vec::new(),
            bytes: 0,
            last_clear_reason: None,
        }
    }

    #[must_use]
    pub const fn session_id(&self) -> SessionId {
        self.session_id
    }

    #[must_use]
    pub const fn revision(&self) -> ContextRevision {
        self.revision
    }

    #[must_use]
    pub fn bytes(&self) -> usize {
        self.bytes
    }

    #[must_use]
    pub fn segments(&self) -> &[ContextSegment] {
        &self.segments
    }

    #[must_use]
    pub const fn last_clear_reason(&self) -> Option<ContextClearReason> {
        self.last_clear_reason
    }

    /// 追加一段并推进 revision。
    ///
    /// 单段超过 `MAX_CONTEXT_SEGMENT_BYTES` 时返回结构化错误，Buffer 与
    /// revision 保持不变；否则按完整段淘汰最旧段，且最新段始终保留。
    pub fn append(&mut self, segment: ContextSegment) -> Result<ContextRevision, ContextError> {
        let bytes = segment.bytes();
        if bytes > MAX_CONTEXT_SEGMENT_BYTES {
            return Err(ContextError::SegmentTooLarge {
                bytes,
                limit: MAX_CONTEXT_SEGMENT_BYTES,
            });
        }

        self.bytes += bytes;
        self.segments.push(segment);
        self.evict_to_limits();
        self.revision = self.revision.next();
        Ok(self.revision)
    }

    /// 按完整段淘汰：至少保留最新段，超出字节或段数上限时丢弃最旧段。
    fn evict_to_limits(&mut self) {
        while self.segments.len() > 1
            && (self.bytes > MAX_CONTEXT_BYTES || self.segments.len() > MAX_CONTEXT_SEGMENTS)
        {
            let removed = self.segments.remove(0);
            self.bytes -= removed.bytes();
        }
    }

    /// 清空上下文并推进 revision；保留清空原因。
    pub fn clear(&mut self, reason: ContextClearReason) -> ContextRevision {
        self.segments.clear();
        self.bytes = 0;
        self.last_clear_reason = Some(reason);
        self.revision = self.revision.next();
        self.revision
    }

    /// 生成与 Buffer 解耦的 owned 只读快照。
    #[must_use]
    pub fn snapshot(&self) -> ContextWindow {
        ContextWindow {
            revision: self.revision,
            segments: self.segments.clone(),
            bytes: self.bytes,
        }
    }
}
