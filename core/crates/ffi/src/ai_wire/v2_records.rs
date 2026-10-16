//! schema2 新字段的有界读写；原嵌套record仍用原Reader/Writer。
use super::{WireError, reader::Reader, writer::Writer};
use ai::*;

impl Reader<'_> {
    pub(super) fn receipt(&mut self) -> Result<InstallReceipt, WireError> {
        let value = InstallReceipt {
            prepared_request_id: self.u64()?,
            publication_revision: self.u64()?,
            frame_generation: self.u64()?,
        };
        value.validate()?;
        Ok(value)
    }
    pub(super) fn model_v2(&mut self) -> Result<ModelIdentity, WireError> {
        let value = ModelIdentity {
            provider_revision: self.string(128)?,
            model_revision: self.string(128)?,
            prompt_revision: self.string(128)?,
        };
        value.validate()?;
        Ok(value)
    }
    pub(super) fn config_v2(&mut self) -> Result<L2ConfigV2, WireError> {
        let value = L2ConfigV2 {
            config_revision: self.u64()?,
            capability_revision: self.u64()?,
            ai_enabled: self.bool_v2()?,
            mode: self.enumeration(L2ProviderMode::from_wire)?,
            continuation_enabled: self.bool_v2()?,
            tail_slots: self.u32()?,
            cloud_policy: self.u32()?,
            consent_revision: self.u64()?,
            cloud_ready: self.bool_v2()?,
            local_model_identity: self.optional_v2(Self::model_v2)?,
        };
        value.validate()?;
        Ok(value)
    }
    pub(super) fn request_config_v2(&mut self) -> Result<RequestConfigV2, WireError> {
        let value = RequestConfigV2 {
            mode: self.enumeration(L2ProviderMode::from_wire)?,
            config_revision: self.u64()?,
            capability_revision: self.u64()?,
            local_model_identity: self.optional_v2(Self::model_v2)?,
        };
        value.validate()?;
        Ok(value)
    }
    pub(super) fn bool_v2(&mut self) -> Result<bool, WireError> {
        match self.u32()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(WireError::Tag),
        }
    }
    pub(super) fn witness_v2(&mut self) -> Result<KeyboardWitness, WireError> {
        let value = KeyboardWitness {
            original_keys: self.bytes_v2(4096)?,
            scheme: self.u32()?,
            selected_prefix: self.string(1024)?,
        };
        value.validate()?;
        Ok(value)
    }
    fn edit_v2(&mut self) -> Result<KeyboardEditV2, WireError> {
        let value = KeyboardEditV2 {
            at: self.u32()?,
            from: self.optional_v2(Self::u32)?,
            to: self.optional_v2(Self::u32)?,
        };
        value.validate_shape()?;
        Ok(value)
    }
    pub(super) fn proposal_v2(&mut self) -> Result<KeyboardCorrectionProposal, WireError> {
        let original_keys = self.bytes_v2(4096)?;
        let corrected_keys = self.bytes_v2(4096)?;
        let text = self.string(1024)?;
        let count = self.count(32, 4)?;
        let mut syllables = Vec::with_capacity(count);
        for _ in 0..count {
            syllables.push(u16::try_from(self.u32()?).map_err(|_| WireError::Overflow)?);
        }
        let count = self.count(2, 12)?;
        let mut edits = Vec::with_capacity(count);
        for _ in 0..count {
            edits.push(self.edit_v2()?);
        }
        let value = KeyboardCorrectionProposal {
            original_keys,
            corrected_keys,
            text,
            syllables,
            edits,
            confidence_bps: self.u32()?,
        };
        value.validate_shape()?;
        Ok(value)
    }
    pub(super) fn proposals_v2(&mut self) -> Result<Vec<KeyboardCorrectionProposal>, WireError> {
        let count = self.count(2, 24)?;
        let mut values = Vec::with_capacity(count);
        for _ in 0..count {
            let value = self.proposal_v2()?;
            // 结构错误在读取时整包拒绝；可读但语义无效的单项不影响合法 rank。
            if value.validate().is_ok() {
                values.push(value);
            }
        }
        Ok(values)
    }
    pub(super) fn display_v2(&mut self) -> Result<DisplayCandidate, WireError> {
        let stable_id = self.u64()?;
        let text = self.string(1024)?;
        let source = self.enumeration(DisplaySource::from_wire)?;
        let target = match self.u32()? {
            0 => DisplayTarget::L1 {
                base_index: self.u32()?,
            },
            1 => DisplayTarget::Correction { token: self.u64()? },
            _ => return Err(WireError::Tag),
        };
        let value = DisplayCandidate {
            stable_id,
            text,
            source,
            target,
        };
        value.validate()?;
        Ok(value)
    }
    pub(super) fn display_order_v2(&mut self) -> Result<DisplayOrderV2, WireError> {
        let display_revision = self.u64()?;
        let geometry_revision = self.u64()?;
        let first_page_count = self.u32()?;
        let tail_slots = self.u32()?;
        let count = self.count(514, 24)?;
        let mut candidates = Vec::with_capacity(count);
        for _ in 0..count {
            candidates.push(self.display_v2()?);
        }
        let value = DisplayOrderV2 {
            display_revision,
            geometry_revision,
            first_page_count,
            tail_slots,
            candidates,
        };
        value.validate()?;
        Ok(value)
    }
}
impl Writer {
    pub(super) fn model_v2(&mut self, value: &ModelIdentity) -> Result<(), WireError> {
        self.string(&value.provider_revision)?;
        self.string(&value.model_revision)?;
        self.string(&value.prompt_revision)
    }
    pub(super) fn config_v2(&mut self, value: &L2ConfigV2) -> Result<(), WireError> {
        self.u64(value.config_revision)?;
        self.u64(value.capability_revision)?;
        self.u32(u32::from(value.ai_enabled))?;
        self.u32(value.mode.wire_value())?;
        self.u32(u32::from(value.continuation_enabled))?;
        self.u32(value.tail_slots)?;
        self.u32(value.cloud_policy)?;
        self.u64(value.consent_revision)?;
        self.u32(u32::from(value.cloud_ready))?;
        self.optional_v2(&value.local_model_identity, Self::model_v2)
    }
    pub(super) fn request_config_v2(&mut self, value: &RequestConfigV2) -> Result<(), WireError> {
        self.u32(value.mode.wire_value())?;
        self.u64(value.config_revision)?;
        self.u64(value.capability_revision)?;
        self.optional_v2(&value.local_model_identity, Self::model_v2)
    }
    pub(super) fn witness_v2(&mut self, value: &KeyboardWitness) -> Result<(), WireError> {
        self.bytes_v2(&value.original_keys)?;
        self.u32(value.scheme)?;
        self.string(&value.selected_prefix)
    }
    fn edit_v2(&mut self, value: &KeyboardEditV2) -> Result<(), WireError> {
        self.u32(value.at)?;
        self.optional_v2(&value.from, |w, v| w.u32(*v))?;
        self.optional_v2(&value.to, |w, v| w.u32(*v))
    }
    pub(super) fn proposal_v2(
        &mut self,
        value: &KeyboardCorrectionProposal,
    ) -> Result<(), WireError> {
        self.bytes_v2(&value.original_keys)?;
        self.bytes_v2(&value.corrected_keys)?;
        self.string(&value.text)?;
        self.count(value.syllables.len())?;
        for syllable in &value.syllables {
            self.u32(u32::from(*syllable))?;
        }
        self.count(value.edits.len())?;
        for edit in &value.edits {
            self.edit_v2(edit)?;
        }
        self.u32(value.confidence_bps)
    }
    pub(super) fn proposals_v2(
        &mut self,
        values: &[KeyboardCorrectionProposal],
    ) -> Result<(), WireError> {
        self.count(values.len())?;
        for item in values {
            self.proposal_v2(item)?;
        }
        Ok(())
    }
    fn display_v2(&mut self, value: &DisplayCandidate) -> Result<(), WireError> {
        self.u64(value.stable_id)?;
        self.string(&value.text)?;
        self.u32(value.source.wire_value())?;
        match value.target {
            DisplayTarget::L1 { base_index } => {
                self.u32(0)?;
                self.u32(base_index)
            }
            DisplayTarget::Correction { token } => {
                self.u32(1)?;
                self.u64(token)
            }
        }
    }
    pub(super) fn display_order_v2(&mut self, value: &DisplayOrderV2) -> Result<(), WireError> {
        self.u64(value.display_revision)?;
        self.u64(value.geometry_revision)?;
        self.u32(value.first_page_count)?;
        self.u32(value.tail_slots)?;
        self.count(value.candidates.len())?;
        for candidate in &value.candidates {
            self.display_v2(candidate)?;
        }
        Ok(())
    }
}
