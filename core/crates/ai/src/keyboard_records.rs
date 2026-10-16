//! B v2 新记录；复用旧嵌套 DTO，不提前实现 Scheduler 状态流。
use crate::{
    CandidateChangedRecord, CandidateOrder, ContinuationProviderRequest, DisplayOrderV2,
    DisplaySource, InstallReceipt, KeyboardCorrectionProposal, KeyboardWitness, L2ProviderMode,
    ModelIdentity, RankProviderRequest, TrackBCError,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RequestConfigV2 {
    pub mode: L2ProviderMode,
    pub config_revision: u64,
    pub capability_revision: u64,
    pub local_model_identity: Option<ModelIdentity>,
}
impl RequestConfigV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.config_revision == 0 || self.capability_revision == 0 {
            return Err(TrackBCError::Identity);
        }
        if let Some(model) = &self.local_model_identity {
            model.validate()?;
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateChangedV2 {
    pub change: CandidateChangedRecord,
    pub witness: Option<KeyboardWitness>,
}
impl CandidateChangedV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.change.validate()?;
        if let Some(witness) = &self.witness {
            witness.validate()?;
            if self
                .change
                .snapshot
                .as_ref()
                .is_some_and(|s| s.phonetic.as_bytes() != witness.original_keys)
            {
                return Err(TrackBCError::Field);
            }
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RankRequestV2 {
    pub request: RankProviderRequest,
    pub config: RequestConfigV2,
    pub witness: Option<KeyboardWitness>,
}
impl RankRequestV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.request.snapshot.validate()?;
        self.request.context.validate()?;
        self.config.validate()?;
        if let Some(witness) = &self.witness {
            witness.validate()?;
            if self.request.snapshot.phonetic.as_bytes() != witness.original_keys {
                return Err(TrackBCError::Field);
            }
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuationRequestV2 {
    pub request: ContinuationProviderRequest,
    pub config: RequestConfigV2,
}
impl ContinuationRequestV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.request.anchor.validate()?;
        self.request.context.validate()?;
        self.config.validate()
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RankPreparedV2 {
    pub order: CandidateOrder,
    pub corrections: Vec<KeyboardCorrectionProposal>,
}
impl RankPreparedV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.order.validate()?;
        if self.corrections.len() > crate::keyboard_correction::MAX_CORRECTIONS {
            return Err(TrackBCError::Budget);
        }
        for item in &self.corrections {
            item.validate()?;
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrderInstallV2 {
    pub prepared_request_id: u64,
    pub prepared_publication_revision: u64,
    pub geometry_revision: u64,
    pub first_page_count: u32,
    pub prepared: RankPreparedV2,
}
impl OrderInstallV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.prepared.validate()?;
        if self.prepared_request_id == 0
            || self.prepared_publication_revision == 0
            || self.geometry_revision == 0
            || self.first_page_count == 0
            || self.first_page_count as usize
                > self.prepared.order.ids.len() + self.prepared.corrections.len()
        {
            return Err(TrackBCError::Field);
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisplayPreviewV2 {
    pub include_corrections: bool,
    pub install: OrderInstallV2,
}
impl DisplayPreviewV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.install.validate()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayFinalizeV2 {
    pub preview_revision: u64,
    pub prepared_request_id: u64,
    pub prepared_publication_revision: u64,
    pub geometry_revision: u64,
    pub first_page_count: u32,
}
impl DisplayFinalizeV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.preview_revision == 0
            || self.prepared_request_id == 0
            || self.prepared_publication_revision == 0
            || self.geometry_revision == 0
            || self.first_page_count == 0
        {
            return Err(TrackBCError::Field);
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisplayPreviewCandidateV2 {
    pub stable_id: u64,
    pub source: DisplaySource,
    pub text: String,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DisplayPreviewReadyV2 {
    pub preview_revision: u64,
    pub prepared_request_id: u64,
    pub prepared_publication_revision: u64,
    pub display_revision: u64,
    pub geometry_revision: u64,
    pub first_page_count: u32,
    pub tail_slots: u32,
    pub include_corrections: bool,
    pub candidates: Vec<DisplayPreviewCandidateV2>,
}
impl DisplayPreviewReadyV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.preview_revision == 0
            || self.prepared_request_id == 0
            || self.prepared_publication_revision == 0
            || self.display_revision == 0
            || self.geometry_revision == 0
            || self.first_page_count == 0
            || !(1..=2).contains(&self.tail_slots)
            || self.candidates.is_empty()
            || self.first_page_count as usize > self.candidates.len()
            || self.candidates.len() > crate::keyboard_correction::MAX_DISPLAY_ITEMS
        {
            return Err(TrackBCError::Field);
        }
        for (index, c) in self.candidates.iter().enumerate() {
            if c.stable_id == 0
                || c.text.is_empty()
                || c.text.len() > 1024
                || c.text.as_bytes().contains(&0)
                || c.source.wire_value() > 1
                || (!self.include_corrections && c.source == DisplaySource::Correction)
                || self.candidates[..index]
                    .iter()
                    .any(|old| old.stable_id == c.stable_id)
            {
                return Err(TrackBCError::Field);
            }
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RankInstalledV2 {
    pub receipt: InstallReceipt,
    pub order: DisplayOrderV2,
}
impl RankInstalledV2 {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        self.receipt.validate()?;
        self.order.validate()?;
        if self.receipt.publication_revision != self.order.display_revision {
            return Err(TrackBCError::Identity);
        }
        Ok(())
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackBEventV2 {
    ConfigChanged(crate::L2ConfigV2),
    CandidateChanged(CandidateChangedV2),
    OrderInstall(OrderInstallV2),
    SelectCandidate(crate::SelectionRecordV2),
    DisplayPreview(DisplayPreviewV2),
    DisplayFinalize(DisplayFinalizeV2),
}
impl TrackBEventV2 {
    pub fn wire_tag(&self) -> u32 {
        match self {
            Self::ConfigChanged(_) => 21,
            Self::CandidateChanged(_) => 22,
            Self::OrderInstall(_) => 23,
            Self::SelectCandidate(_) => 24,
            Self::DisplayPreview(_) => 25,
            Self::DisplayFinalize(_) => 26,
        }
    }
    pub fn validate(&self) -> Result<(), TrackBCError> {
        match self {
            Self::ConfigChanged(v) => v.validate(),
            Self::CandidateChanged(v) => v.validate(),
            Self::OrderInstall(v) => v.validate(),
            Self::SelectCandidate(v) => v.validate(),
            Self::DisplayPreview(v) => v.validate(),
            Self::DisplayFinalize(v) => v.validate(),
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TrackBEffectV2 {
    RankRequest(RankRequestV2),
    RankPrepared(RankPreparedV2),
    RankInstalled(RankInstalledV2),
    ContinuationRequest(ContinuationRequestV2),
    DisplayPreviewReady(DisplayPreviewReadyV2),
}
impl TrackBEffectV2 {
    pub fn wire_tag(&self) -> u32 {
        match self {
            Self::RankRequest(_) => 16,
            Self::RankPrepared(_) => 17,
            Self::RankInstalled(_) => 18,
            Self::ContinuationRequest(_) => 19,
            Self::DisplayPreviewReady(_) => 20,
        }
    }
    pub fn validate(&self) -> Result<(), TrackBCError> {
        match self {
            Self::RankRequest(v) => v.validate(),
            Self::RankPrepared(v) => v.validate(),
            Self::RankInstalled(v) => v.validate(),
            Self::ContinuationRequest(v) => v.validate(),
            Self::DisplayPreviewReady(v) => v.validate(),
        }
    }
}
