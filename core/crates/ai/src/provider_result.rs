//! Provider 输出合同；schema2 的 kind4 仍是 Rank operation。
use crate::{TrackBCError, TrackBCIdentity, TrackBCKind, TrackBCPhysicalStatus};
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackBCProviderOutput {
    SuccessRank { order: Vec<u64> },
    SuccessRankWithCorrections(crate::RankWithCorrections),
    SuccessContinuation { suffix: String },
    SuccessRewrite { result: String },
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackBCProviderResult {
    pub identity: TrackBCIdentity,
    pub status: TrackBCPhysicalStatus,
    pub kind: TrackBCKind,
    pub error_code: u64,
    pub payload_error_code: u64,
    pub flags: u32,
    pub proof: Vec<u8>,
    pub output: Option<TrackBCProviderOutput>,
}

impl TrackBCProviderResult {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.identity.validate_request(self.kind)?;
        if self.flags != 0 {
            return Err(TrackBCError::Flags);
        }
        if !self.proof.is_empty() || self.error_code != self.payload_error_code {
            return Err(TrackBCError::Result);
        }
        match (self.status, &self.output, self.error_code) {
            (TrackBCPhysicalStatus::Success, Some(output), 0) => self.validate_output(output),
            (TrackBCPhysicalStatus::Failure, None, 1..=5)
            | (TrackBCPhysicalStatus::Cancelled, None, 6) => Ok(()),
            _ => Err(TrackBCError::Result),
        }
    }

    fn validate_output(&self, output: &TrackBCProviderOutput) -> Result<(), TrackBCError> {
        let owned = match output {
            TrackBCProviderOutput::SuccessRank { order } => {
                order.capacity().checked_mul(std::mem::size_of::<u64>())
            }
            TrackBCProviderOutput::SuccessRankWithCorrections(value) => value.owned_bytes(),
            TrackBCProviderOutput::SuccessContinuation { suffix } => Some(suffix.capacity()),
            TrackBCProviderOutput::SuccessRewrite { result } => Some(result.capacity()),
        };
        if owned.is_none_or(|bytes| bytes > crate::constants::TRACK_BC_OWNED_BYTES) {
            return Err(TrackBCError::Budget);
        }
        match (self.kind, output) {
            (TrackBCKind::Rank, TrackBCProviderOutput::SuccessRank { order }) => {
                if order.is_empty() || order.len() > crate::constants::MAX_REORDER_IDS {
                    return Err(TrackBCError::Permutation);
                }
                for (index, id) in order.iter().enumerate() {
                    if *id == 0 || order[..index].contains(id) {
                        return Err(TrackBCError::Permutation);
                    }
                }
                Ok(())
            }
            (TrackBCKind::Rank, TrackBCProviderOutput::SuccessRankWithCorrections(value)) => {
                value.validate()
            }
            (TrackBCKind::Continuation, TrackBCProviderOutput::SuccessContinuation { suffix })
                if suffix.len() <= crate::constants::MAX_CONTINUATION_BYTES =>
            {
                Ok(())
            }
            (TrackBCKind::Rewrite, TrackBCProviderOutput::SuccessRewrite { result })
                if crate::transaction::valid_c_text(result) =>
            {
                Ok(())
            }
            _ => Err(TrackBCError::Result),
        }
    }

    pub fn validate_retained(
        &self,
        stamp: TrackBCIdentity,
        kind: TrackBCKind,
    ) -> Result<(), TrackBCError> {
        if self.identity != stamp || self.kind != kind {
            return Err(TrackBCError::Identity);
        }
        self.validate()
    }

    pub fn validate_reserved(&self, reserved0: u64, reserved1: u64) -> Result<(), TrackBCError> {
        if reserved0 != 0 || reserved1 != 0 {
            return Err(TrackBCError::Field);
        }
        self.validate()
    }
}
