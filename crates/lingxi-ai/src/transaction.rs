//! Edit Transaction 状态机。
//!
//! spec §8：第一版只允许修改本输入法最近产生、且事务记录明确边界的文本段。
//! 事务校验 generation、目标 session、光标（anchor / head）；任一不匹配均原子拒绝。
//! 禁止读取整篇宿主文档做 diff，禁止部分 Provider 输出直接写入永久文档，禁止旧事务覆盖新输入。
//! 每个事务最多一次最终应用；applied / cancelled / rejected / stale 之后不接受新 apply。

use crate::{AiError, Generation, SessionId};

/// Edit Transaction 唯一标识。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TransactionId(u64);

impl TransactionId {
    #[must_use]
    pub const fn new(value: u64) -> Self {
        Self(value)
    }

    #[must_use]
    pub const fn get(self) -> u64 {
        self.0
    }
}

/// 文本光标位置：行号 + 列号；与具体宿主文本模型解耦。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Cursor {
    line: u32,
    column: u32,
}

impl Cursor {
    #[must_use]
    pub const fn new(line: u32, column: u32) -> Self {
        Self { line, column }
    }

    #[must_use]
    pub const fn line(&self) -> u32 {
        self.line
    }

    #[must_use]
    pub const fn column(&self) -> u32 {
        self.column
    }
}

/// 待应用的 Edit Transaction：宿主已记录 IME 产生的文本段范围与 session。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingTransaction {
    transaction_id: TransactionId,
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
}

impl PendingTransaction {
    /// 记录一个新事务；调用方负责保证 anchor < head 在同一文本段内。
    #[must_use]
    pub const fn begin(
        transaction_id: TransactionId,
        generation: Generation,
        session: SessionId,
        anchor: Cursor,
        head: Cursor,
    ) -> Self {
        Self {
            transaction_id,
            generation,
            session,
            anchor,
            head,
        }
    }

    /// 装入事务状态机。
    #[must_use]
    pub const fn into_pending(self) -> EditTransaction {
        EditTransaction::Pending(self)
    }

    #[must_use]
    pub const fn transaction_id(&self) -> TransactionId {
        self.transaction_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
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

/// 已应用的 Edit：原子事务产出，仅作宿主结果回报。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppliedEdit {
    transaction_id: TransactionId,
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
    text: String,
}

impl AppliedEdit {
    #[must_use]
    pub const fn transaction_id(&self) -> TransactionId {
        self.transaction_id
    }

    #[must_use]
    pub const fn generation(&self) -> Generation {
        self.generation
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

    #[must_use]
    pub fn text(&self) -> &str {
        self.text.as_str()
    }
}

/// 宿主传入的当前目标快照：用来与事务记录的目标做严格比对。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TargetSnapshot {
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
}

impl TargetSnapshot {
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

/// Edit Transaction 状态机。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EditTransaction {
    Pending(PendingTransaction),
    Applied(AppliedEdit),
    Cancelled {
        transaction_id: TransactionId,
        generation: Generation,
    },
    Rejected {
        transaction_id: TransactionId,
        generation: Generation,
        reason: &'static str,
    },
    Stale {
        transaction_id: TransactionId,
        generation: Generation,
    },
}

impl EditTransaction {
    /// 原子校验并应用 Provider/host 提供的文本。
    ///
    /// 验证顺序：
    /// 1. 事务状态必须是 `Pending`；否则返回 `EditTransactionStale`（状态不变）。
    /// 2. generation 必须与 `current_generation` 一致；否则变到 `Rejected` 并返回
    ///    `EditTransactionStale`（代码 `edit_transaction_stale`）。
    /// 3. session 必须与 `target.session()` 一致；否则变到 `Rejected` 并返回
    ///    `EditTransactionRejected`（reason = `session_mismatch`）。
    /// 4. anchor 必须与 `target.anchor()` 一致；reason = `anchor_mismatch`。
    /// 5. head 必须与 `target.head()` 一致；reason = `head_mismatch`。
    ///
    /// 所有验证失败都是原子的：状态机跳到 `Rejected`，原 `PendingTransaction` 被消费，
    /// 调用方拿到 `AiError`。任意终态上重复 `apply` 不会修改事务状态，仅返回 stale 错误。
    pub fn apply(
        &mut self,
        result: &str,
        current_generation: Generation,
        target: &TargetSnapshot,
    ) -> Result<AppliedEdit, AiError> {
        // 终态上的 apply 不改变事务状态；只返回 stale 错误。
        if !self.is_pending() {
            // 从只读借中获取 id；不修改状态。
            let terminal_id = match &*self {
                Self::Applied(a) => a.transaction_id(),
                Self::Cancelled { transaction_id, .. } => *transaction_id,
                Self::Rejected { transaction_id, .. } => *transaction_id,
                Self::Stale { transaction_id, .. } => *transaction_id,
                Self::Pending(_) => unreachable!("checked is_pending above"),
            };
            return Err(AiError::EditTransactionStale {
                transaction_id: terminal_id.get(),
            });
        }

        let pending = match &*self {
            Self::Pending(pending) => pending.clone(),
            // is_pending 已是 false，跳过了。
            _ => unreachable!("checked is_pending above"),
        };

        if pending.generation() != current_generation {
            let id = pending.transaction_id();
            *self = Self::Rejected {
                transaction_id: id,
                generation: pending.generation(),
                reason: "generation_stale",
            };
            return Err(AiError::EditTransactionStale {
                transaction_id: id.get(),
            });
        }

        if pending.session() != target.session() {
            return Err(Self::reject(self, pending, "session_mismatch"));
        }
        if pending.anchor() != target.anchor() {
            return Err(Self::reject(self, pending, "anchor_mismatch"));
        }
        if pending.head() != target.head() {
            return Err(Self::reject(self, pending, "head_mismatch"));
        }

        let applied = AppliedEdit {
            transaction_id: pending.transaction_id(),
            generation: pending.generation(),
            session: pending.session(),
            anchor: pending.anchor(),
            head: pending.head(),
            text: result.to_owned(),
        };
        *self = Self::Applied(applied.clone());
        Ok(applied)
    }

    /// 取消一个 Pending 事务；非 Pending 返回 false。
    pub fn cancel(&mut self) -> bool {
        match self {
            Self::Pending(pending) => {
                let id = pending.transaction_id();
                let generation = pending.generation();
                *self = Self::Cancelled {
                    transaction_id: id,
                    generation,
                };
                true
            }
            _ => false,
        }
    }

    #[must_use]
    pub const fn is_pending(&self) -> bool {
        matches!(self, Self::Pending(_))
    }

    #[must_use]
    pub const fn is_applied(&self) -> bool {
        matches!(self, Self::Applied(_))
    }

    #[must_use]
    pub const fn is_cancelled(&self) -> bool {
        matches!(self, Self::Cancelled { .. })
    }

    #[must_use]
    pub const fn is_rejected(&self) -> bool {
        matches!(self, Self::Rejected { .. })
    }

    fn reject(slot: &mut Self, pending: PendingTransaction, reason: &'static str) -> AiError {
        let id = pending.transaction_id();
        *slot = Self::Rejected {
            transaction_id: id,
            generation: pending.generation(),
            reason,
        };
        AiError::EditTransactionRejected {
            transaction_id: id.get(),
            reason,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pending(
        id: u64,
        generation: u64,
        session: u64,
        anchor: Cursor,
        head: Cursor,
    ) -> EditTransaction {
        PendingTransaction::begin(
            TransactionId::new(id),
            Generation::new(generation),
            SessionId::new(session),
            anchor,
            head,
        )
        .into_pending()
    }

    #[test]
    fn transition_to_applied_records_text() {
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 4);
        let mut tx = pending(1, 1, 1, anchor, head);
        let target = TargetSnapshot::new(SessionId::new(1), anchor, head);
        let applied = tx.apply("新", Generation::new(1), &target).unwrap();
        assert_eq!(applied.text(), "新");
        assert!(tx.is_applied());
    }

    #[test]
    fn cancel_is_idempotent_and_terminal() {
        let anchor = Cursor::new(0, 0);
        let head = Cursor::new(0, 1);
        let mut tx = pending(2, 1, 1, anchor, head);
        assert!(tx.cancel());
        assert!(tx.is_cancelled());
        assert!(!tx.cancel());
    }
}
