//! lingxi-ai 的结构化错误。

use thiserror::Error;

/// AI 编排层公共错误。
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum AiError {
    /// Provider request_id 从未由当前 runtime 发出。
    #[error("provider request {request_id} was not found")]
    ProviderRequestNotFound { request_id: u64 },
    /// Provider 结果已完成、已取消、generation 过期或与登记值不符。
    #[error("provider result for request {request_id} is stale")]
    ProviderResultStale { request_id: u64 },
    /// Provider 返回失败。
    #[error("provider {provider} failed: {code}")]
    ProviderFailed {
        provider: &'static str,
        code: String,
    },
    /// Edit Transaction 的 generation 已过期或事务已不在 Pending。
    #[error("edit transaction {transaction_id} is stale")]
    EditTransactionStale { transaction_id: u64 },
    /// Edit Transaction 校验失败：session / anchor / head 与记录不符。
    #[error("edit transaction {transaction_id} rejected: {reason}")]
    EditTransactionRejected {
        transaction_id: u64,
        reason: &'static str,
    },
}

impl AiError {
    /// 稳定的机器可读错误码。
    #[must_use]
    pub fn code(&self) -> &str {
        match self {
            Self::ProviderRequestNotFound { .. } => "provider_request_not_found",
            Self::ProviderResultStale { .. } => "provider_result_stale",
            Self::ProviderFailed { code, .. } => code.as_str(),
            Self::EditTransactionStale { .. } => "edit_transaction_stale",
            Self::EditTransactionRejected { .. } => "edit_transaction_rejected",
        }
    }
}
