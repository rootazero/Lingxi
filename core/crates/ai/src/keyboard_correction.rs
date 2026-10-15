//! Cloud L2 的有界 DTO；Provider 声明不能成为本地信任证据。
use crate::{CloudPolicy, MAX_REORDER_IDS, TrackBCError, TrackBCIdentity};

pub use crate::constants::{
    MAX_CORRECTION_SYLLABLES, MAX_CORRECTIONS, MAX_DISPLAY_ITEMS, MAX_KEY_BYTES,
    MAX_KEYBOARD_CORRECTION_TEXT_BYTES as MAX_CORRECTION_TEXT_BYTES, MAX_MODEL_IDENTITY_BYTES,
    V2_SCHEMA,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum L2ProviderMode {
    Local,
    Cloud,
}
impl L2ProviderMode {
    pub const fn wire_value(self) -> u32 {
        match self {
            Self::Local => 0,
            Self::Cloud => 1,
        }
    }
    pub const fn from_wire(value: u32) -> Option<Self> {
        match value {
            0 => Some(Self::Local),
            1 => Some(Self::Cloud),
            _ => None,
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelIdentity {
    pub provider_revision: String,
    pub model_revision: String,
    pub prompt_revision: String,
}
impl ModelIdentity {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        for value in [
            &self.provider_revision,
            &self.model_revision,
            &self.prompt_revision,
        ] {
            if value.is_empty()
                || value.len() > MAX_MODEL_IDENTITY_BYTES
                || value.as_bytes().contains(&0)
            {
                return Err(TrackBCError::Field);
            }
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct L2ConfigV2 {
    pub config_revision: u64,
    pub capability_revision: u64,
    pub ai_enabled: bool,
    pub mode: L2ProviderMode,
    pub continuation_enabled: bool,
    pub tail_slots: u32,
    pub cloud_policy: u32,
    pub consent_revision: u64,
    pub cloud_ready: bool,
    pub local_model_identity: Option<ModelIdentity>,
}
impl L2ConfigV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.config_revision == 0
            || self.capability_revision == 0
            || !(1..=2).contains(&self.tail_slots)
            || CloudPolicy::from_wire(self.cloud_policy).is_none()
        {
            return Err(TrackBCError::Field);
        }
        if let Some(identity) = &self.local_model_identity {
            identity.validate()?;
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyboardWitness {
    pub original_keys: Vec<u8>,
    pub selected_prefix: String,
    pub scheme: u32,
}
impl KeyboardWitness {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.original_keys.len() > MAX_KEY_BYTES
            || !self.original_keys.iter().all(u8::is_ascii_lowercase)
            || self.selected_prefix.len() > MAX_CORRECTION_TEXT_BYTES
            || self.selected_prefix.as_bytes().contains(&0)
            || self.scheme > 1
        {
            return Err(TrackBCError::Field);
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyboardEditV2 {
    pub at: u32,
    pub from: Option<u32>,
    pub to: Option<u32>,
}
impl KeyboardEditV2 {
    pub fn validate_shape(&self) -> Result<(), TrackBCError> {
        if u16::try_from(self.at).is_err()
            || self.from.is_some_and(|v| u8::try_from(v).is_err())
            || self.to.is_some_and(|v| u8::try_from(v).is_err())
        {
            return Err(TrackBCError::LegacyWidth);
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyboardCorrectionProposal {
    pub original_keys: Vec<u8>,
    pub corrected_keys: Vec<u8>,
    pub text: String,
    pub syllables: Vec<u16>,
    pub edits: Vec<KeyboardEditV2>,
    pub confidence_bps: u32,
}
impl KeyboardCorrectionProposal {
    /// 只验证结构。Engine 在准备阶段核验重放/读音/词典；语义坏项不能损坏合法rank。
    pub fn validate_shape(&self) -> Result<(), TrackBCError> {
        if self.original_keys.len() > MAX_KEY_BYTES
            || self.corrected_keys.len() > MAX_KEY_BYTES
            || self.text.len() > MAX_CORRECTION_TEXT_BYTES
            || self.syllables.len() > MAX_CORRECTION_SYLLABLES
            || self.edits.len() > MAX_CORRECTIONS
        {
            return Err(TrackBCError::Budget);
        }
        for edit in &self.edits {
            edit.validate_shape()?;
        }
        Ok(())
    }
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.validate_shape()?;
        if self.confidence_bps > 10_000
            || self.edits.is_empty()
            || self.syllables.is_empty()
            || self.original_keys.is_empty()
            || self.corrected_keys.is_empty()
            || !self.original_keys.iter().all(u8::is_ascii_lowercase)
            || !self.corrected_keys.iter().all(u8::is_ascii_lowercase)
            || self.text.is_empty()
            || self.text.as_bytes().contains(&0)
        {
            return Err(TrackBCError::Field);
        }
        Ok(())
    }
    pub fn owned_bytes(&self) -> Option<usize> {
        self.original_keys
            .capacity()
            .checked_add(self.corrected_keys.capacity())?
            .checked_add(self.text.capacity())?
            .checked_add(self.syllables.capacity().checked_mul(size_of::<u16>())?)?
            .checked_add(
                self.edits
                    .capacity()
                    .checked_mul(size_of::<KeyboardEditV2>())?,
            )
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RankWithCorrections {
    pub rank: Option<Vec<u64>>,
    pub corrections: Vec<KeyboardCorrectionProposal>,
}
impl RankWithCorrections {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.corrections.len() > MAX_CORRECTIONS {
            return Err(TrackBCError::Budget);
        }
        if let Some(ids) = &self.rank {
            validate_ids(ids)?;
        }
        for item in &self.corrections {
            item.validate_shape()?;
        }
        if self
            .owned_bytes()
            .is_none_or(|bytes| bytes > crate::TRACK_BC_OWNED_BYTES)
        {
            return Err(TrackBCError::Budget);
        }
        Ok(())
    }
    /// None 使用冻结原序；Some 必须完整覆盖原表，不能默认补齐缺项。
    pub fn normalized_rank(&self, frozen: &[u64]) -> Result<Vec<u64>, TrackBCError> {
        self.validate()?;
        validate_ids(frozen)?;
        let ids = self.rank.as_deref().unwrap_or(frozen);
        if ids.len() != frozen.len() || ids.iter().any(|id| !frozen.contains(id)) {
            return Err(TrackBCError::Permutation);
        }
        Ok(ids.to_vec())
    }
    pub fn owned_bytes(&self) -> Option<usize> {
        let ids = self
            .rank
            .as_ref()
            .map_or(Some(0), |v| v.capacity().checked_mul(size_of::<u64>()))?;
        self.corrections.iter().try_fold(
            ids.checked_add(
                self.corrections
                    .capacity()
                    .checked_mul(size_of::<KeyboardCorrectionProposal>())?,
            )?,
            |sum, item| sum.checked_add(item.owned_bytes()?),
        )
    }
}
/// 将完整 L1 排列与已通过本地证据门的末尾纠错合并；不改写 L1 身份。
pub fn merge_display_order(
    l1: &[crate::TrackCandidate],
    ranked_ids: &[u64],
    corrections: &[DisplayCandidate],
    first_page_count: usize,
    tail_slots: u8,
) -> Result<DisplayOrderV2, TrackBCError> {
    validate_ids(ranked_ids)?;
    if first_page_count == 0 || !(1..=2).contains(&tail_slots) || l1.len() != ranked_ids.len() {
        return Err(TrackBCError::Permutation);
    }
    let mut candidates = ranked_l1(l1, ranked_ids)?;
    let mut additions: Vec<DisplayCandidate> = Vec::new();
    for item in corrections {
        item.validate()?;
        if !matches!(item.target, DisplayTarget::Correction { .. }) {
            return Err(TrackBCError::Field);
        }
        if candidates
            .iter()
            .chain(additions.iter())
            .any(|old| old.stable_id == item.stable_id || old.target == item.target)
        {
            continue;
        }
        if additions.len() < usize::from(tail_slots) {
            additions.push(item.clone());
        }
    }
    let page = first_page_count.min(candidates.len() + additions.len());
    let at = page.saturating_sub(additions.len()).min(candidates.len());
    candidates.splice(at..at, additions);
    let order = DisplayOrderV2 {
        display_revision: 1,
        geometry_revision: 1,
        first_page_count: page as u32,
        tail_slots: u32::from(tail_slots),
        candidates,
    };
    order.validate()?;
    Ok(order)
}

fn ranked_l1(
    l1: &[crate::TrackCandidate],
    ids: &[u64],
) -> Result<Vec<DisplayCandidate>, TrackBCError> {
    ids.iter()
        .map(|id| {
            let item = l1
                .iter()
                .find(|item| item.stable_id == *id)
                .ok_or(TrackBCError::Permutation)?;
            Ok(DisplayCandidate {
                stable_id: *id,
                text: item.text.clone(),
                source: DisplaySource::L1,
                target: DisplayTarget::L1 {
                    base_index: item.base_index,
                },
            })
        })
        .collect()
}

/// 本地标定层专用：参数是匹配当前版本 profile 的 Wilson 下界，不是 Provider 建议分。
/// wire 没有该参数；生产宿主在 Task10 提供有效 profile 以前只调用末尾合并入口。
/// 单个可选身份保证最多一项抢首，其余纠错和完整 L1 保持原相对顺序。
pub fn merge_calibrated_display_order(
    l1: &[crate::TrackCandidate],
    ranked_ids: &[u64],
    corrections: &[DisplayCandidate],
    first_page_count: usize,
    tail_slots: u8,
    calibrated: Option<(u64, u32)>,
) -> Result<DisplayOrderV2, TrackBCError> {
    let mut order = merge_display_order(l1, ranked_ids, corrections, first_page_count, tail_slots)?;
    if let Some((id, score)) = calibrated
        && (crate::constants::CORRECTION_TOP1_BPS..=u32::from(crate::constants::MAX_CONFIDENCE_BPS))
            .contains(&score)
        && let Some(index) = order
            .candidates
            .iter()
            .position(|c| c.stable_id == id && c.source == DisplaySource::Correction)
    {
        let candidate = order.candidates.remove(index);
        order.candidates.insert(0, candidate);
    }
    order.validate()?;
    Ok(order)
}

pub(crate) fn validate_ids(ids: &[u64]) -> Result<(), TrackBCError> {
    if ids.is_empty() || ids.len() > MAX_REORDER_IDS {
        return Err(TrackBCError::Budget);
    }
    if ids
        .iter()
        .enumerate()
        .any(|(i, id)| *id == 0 || ids[..i].contains(id))
    {
        return Err(TrackBCError::Permutation);
    }
    Ok(())
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplaySource {
    L1,
    Correction,
}
impl DisplaySource {
    pub const fn wire_value(self) -> u32 {
        match self {
            Self::L1 => 0,
            Self::Correction => 1,
        }
    }
    pub const fn from_wire(value: u32) -> Option<Self> {
        match value {
            0 => Some(Self::L1),
            1 => Some(Self::Correction),
            _ => None,
        }
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplayTarget {
    L1 { base_index: u32 },
    Correction { token: u64 },
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisplayCandidate {
    pub stable_id: u64,
    pub text: String,
    pub source: DisplaySource,
    pub target: DisplayTarget,
}
impl DisplayCandidate {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.stable_id == 0
            || self.text.is_empty()
            || self.text.len() > MAX_CORRECTION_TEXT_BYTES
            || self.text.as_bytes().contains(&0)
        {
            return Err(TrackBCError::Field);
        }
        match self.target {
            DisplayTarget::L1 { base_index } if base_index >= MAX_REORDER_IDS as u32 => {
                Err(TrackBCError::Field)
            }
            DisplayTarget::Correction { token }
                if self.source != DisplaySource::Correction
                    || token == 0
                    || token == self.stable_id =>
            {
                Err(TrackBCError::Field)
            }
            _ => Ok(()),
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisplayOrderV2 {
    pub display_revision: u64,
    pub geometry_revision: u64,
    pub first_page_count: u32,
    pub tail_slots: u32,
    pub candidates: Vec<DisplayCandidate>,
}
impl DisplayOrderV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.display_revision == 0
            || self.geometry_revision == 0
            || !(1..=2).contains(&self.tail_slots)
            || self.candidates.is_empty()
            || self.candidates.len() > MAX_DISPLAY_ITEMS
            || self.first_page_count == 0
            || self.first_page_count as usize > self.candidates.len()
        {
            return Err(TrackBCError::Field);
        }
        let mut l1 = 0;
        let mut corrections = 0;
        for (index, candidate) in self.candidates.iter().enumerate() {
            candidate.validate()?;
            if self.candidates[..index]
                .iter()
                .any(|old| old.stable_id == candidate.stable_id || old.target == candidate.target)
            {
                return Err(TrackBCError::Permutation);
            }
            match candidate.target {
                DisplayTarget::L1 { .. } => l1 += 1,
                DisplayTarget::Correction { .. } => corrections += 1,
            }
        }
        if l1 > MAX_REORDER_IDS || corrections > self.tail_slots as usize {
            return Err(TrackBCError::Budget);
        }
        Ok(())
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SelectionRecordV2 {
    pub identity: TrackBCIdentity,
    pub display_revision: u64,
    pub geometry_revision: u64,
    pub stable_id: u64,
}
impl SelectionRecordV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.identity.validate()?;
        if self.display_revision == 0 || self.geometry_revision == 0 || self.stable_id == 0 {
            return Err(TrackBCError::Field);
        }
        Ok(())
    }
}
