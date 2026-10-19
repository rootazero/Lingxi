//! Frozen LXR1 namespace. Legacy ABI stays intact; never sniff a legacy body as
//! a tail-candidate/association. Header is [schema=1, LE "LXR1", closed tag].
use super::*;
use ContractTag::*;
use format::constants::*;

pub const CONTRACT_MAGIC: u32 = 0x3152584c;
/// Record overhead budgets are distinct from domain text/owned limits.
const HEADER_BYTES: usize = 12;
const STAMP_BYTES: usize = 512;
const IDENTITY_BYTES: usize = COMMIT_TEXT_BYTES + 256;
const RECEIPT_BYTES: usize = 512;
const PREPARED_BYTES: usize = COMMIT_TEXT_BYTES + 4 * COMMIT_READING_MAX_SYLLABLES + 512;
const L3_PROVIDER_BYTES: usize = L3_TEXT_BYTES + 256;
const L3_HOST_BYTES: usize = 2 * L3_TEXT_BYTES + 2048;
const L3_LEDGER_BYTES: usize = 4 * L3_TEXT_BYTES + LEDGER_MAX_SPANS * 8 + 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum ContractTag {
    RequestStamp = 101,
    CandidateClaim = 102,
    LocalL2Result = 103,
    L2ProviderRequest = 104,
    L3ProviderResponse = 105,
    L3ProviderRequest = 106,
    CandidateIdentity = 107,
    AssociationIdentity = 108,
    CommitReceipt = 109,
    PreparedCommit = 110,
    L2ProviderResponse = 111,
    // Task 6 host-only records. Fields are the canonical ai::l3_host_records
    // types of the same names, in declaration order; u64 ids/ranges, 32-byte
    // digests, length-prefixed UTF-8, u32 bool/presence/count, <=32 span ids.
    // No decoder may mint opaque ledger proof/context/validated correction.
    L3RequestBinding = 120,
    L3CorrectionResult = 121,
    HostReadbackWindow = 122,
    HostRangeProof = 123,
    ProducedSpanProof = 124,
    L3ValidationContext = 125,
    ValidatedL3Correction = 126,
    AtomicReplaceRequest = 127,
    AtomicReplaceReceipt = 128,
    L3TransactionReceipt = 129,
    L3UndoContext = 130,
    UndoReceipt = 131,
    // 唯一 canonical ledger 的宿主成功后事实；不属于 Provider namespace。
    ObservedSuccessfulCommit = 132,
    ProducedSpanInvalidation = 133,
    L3AutoConfig = 134,
    L3AutoTimer = 135,
    L3AutoDelivery = 136,
    L3AutoDispatch = 137,
}
impl ContractTag {
    pub fn byte_cap(self) -> usize {
        match self {
            Self::RequestStamp => STAMP_BYTES,
            Self::CandidateClaim => 512,
            Self::LocalL2Result | Self::L2ProviderRequest => L2_OWNED_BYTES,
            Self::L2ProviderResponse => PROVIDER_RESPONSE_BYTES,
            Self::L3ProviderRequest | Self::L3ProviderResponse => L3_PROVIDER_BYTES,
            Self::CandidateIdentity => IDENTITY_BYTES,
            Self::AssociationIdentity => 256,
            Self::CommitReceipt => RECEIPT_BYTES,
            Self::PreparedCommit => PREPARED_BYTES,
            Self::L3TransactionReceipt | Self::UndoReceipt => L3_LEDGER_BYTES,
            _ => L3_HOST_BYTES,
        }
    }
    pub fn is_provider(self) -> bool {
        matches!(
            self,
            Self::L2ProviderRequest
                | Self::L2ProviderResponse
                | Self::L3ProviderRequest
                | Self::L3ProviderResponse
        )
    }
    pub fn is_deferred(self) -> bool {
        matches!(self as u32, 120..=131)
    }
}
/// Classify only; successful classification does NOT validate or trust a body.
/// Concrete decoders check exact length and semantics. Deferred host tags are
/// recognized but rejected rather than silently interpreted as Provider records.
pub fn contract_tag(bytes: &[u8]) -> Result<ContractTag, WireError> {
    let mut r = Reader::new(bytes)?;
    if r.u32()? != CONTRACT_MAGIC {
        return Err(WireError::Tag);
    }
    let tag = match r.u32()? {
        101 => RequestStamp,
        102 => CandidateClaim,
        103 => LocalL2Result,
        104 => L2ProviderRequest,
        105 => L3ProviderResponse,
        106 => L3ProviderRequest,
        107 => CandidateIdentity,
        108 => AssociationIdentity,
        109 => CommitReceipt,
        110 => PreparedCommit,
        111 => L2ProviderResponse,
        120 => L3RequestBinding,
        121 => L3CorrectionResult,
        122 => HostReadbackWindow,
        123 => HostRangeProof,
        124 => ProducedSpanProof,
        125 => L3ValidationContext,
        126 => ValidatedL3Correction,
        127 => AtomicReplaceRequest,
        128 => AtomicReplaceReceipt,
        129 => L3TransactionReceipt,
        130 => L3UndoContext,
        131 => UndoReceipt,
        132 => ObservedSuccessfulCommit,
        133 => ProducedSpanInvalidation,
        134 => L3AutoConfig,
        135 => L3AutoTimer,
        136 => L3AutoDelivery,
        137 => L3AutoDispatch,
        _ => return Err(WireError::Tag),
    };
    if bytes.len() > tag.byte_cap() {
        return Err(WireError::Capacity);
    }
    if tag.is_deferred() {
        return Err(WireError::Tag);
    }
    if bytes.len() < HEADER_BYTES {
        return Err(WireError::Truncated);
    }
    Ok(tag)
}
