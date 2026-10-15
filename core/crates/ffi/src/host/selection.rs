//! 本地可信目标解析；正常安装/原子发布由 Task4 接入。
use super::{LxFrame, LxHostInner, LxStatus};
use ai::SelectionRecordV2;
use engine::correction::CorrectionToken;

// Task4 才构造生产映射；Task3 通过模块内 helper 验证真实两类目标。
#[cfg_attr(not(test), allow(dead_code))]
#[derive(Clone, Copy)]
pub(super) enum TrustedTargetKind {
    L1(u32),
    Correction(CorrectionToken),
}

pub(super) struct TrustedTarget {
    identity: ai::TrackBCIdentity,
    display_revision: u64,
    geometry_revision: u64,
    stable_id: u64,
    target: TrustedTargetKind,
}

impl LxHostInner {
    /// 只转换有界领域字段；读音、重放、词典与实例绑定仍由真实 Engine 核验。
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn prepare_keyboard_correction(
        &self,
        proposal: &ai::KeyboardCorrectionProposal,
    ) -> Result<engine::correction::PreparedCorrection, engine::correction::CorrectionError> {
        use engine::correction::{CorrectionError, CorrectionProposal, KeyboardEdit};
        proposal
            .validate_shape()
            .map_err(|_| CorrectionError::Capacity)?;
        proposal.validate().map_err(|_| CorrectionError::Edit)?;
        let edits = proposal
            .edits
            .iter()
            .map(|edit| {
                Ok(KeyboardEdit {
                    at: u16::try_from(edit.at).map_err(|_| CorrectionError::Capacity)?,
                    from: edit
                        .from
                        .map(u8::try_from)
                        .transpose()
                        .map_err(|_| CorrectionError::Capacity)?,
                    to: edit
                        .to
                        .map(u8::try_from)
                        .transpose()
                        .map_err(|_| CorrectionError::Capacity)?,
                })
            })
            .collect::<Result<Vec<_>, CorrectionError>>()?;
        self.engine.prepare_correction(&CorrectionProposal {
            original_keys: proposal.original_keys.clone(),
            corrected_keys: proposal.corrected_keys.clone(),
            text: proposal.text.clone(),
            syllables: proposal.syllables.clone(),
            edits,
        })
    }

    /// 不从 wire 的 token 数字重建对象；只消费 Rust 持有的真实 Engine 凭据。
    pub(crate) fn select_trusted(
        &mut self,
        selection: SelectionRecordV2,
    ) -> Result<*const LxFrame, LxStatus> {
        let target = self
            .trusted_targets
            .iter()
            .find(|target| {
                target.identity == selection.identity
                    && target.identity.frame_generation == self.generation
                    && Some(target.identity.candidate_revision) == self.ai.candidate_revision()
                    && target.display_revision == selection.display_revision
                    && target.geometry_revision == selection.geometry_revision
                    && target.stable_id == selection.stable_id
            })
            .map(|target| target.target)
            .ok_or(LxStatus::StaleResult)?;
        match target {
            TrustedTargetKind::L1(base) => self
                .handle_key(engine::KeyEvent::Select(base), false)
                .map(|(frame, _)| frame),
            TrustedTargetKind::Correction(token) => {
                self.invalidate_candidates();
                self.generation = self.generation.wrapping_add(1);
                let frame = self.engine.select_correction(token);
                self.preedit.clone_from(&frame.preedit);
                self.truncated = frame.truncated;
                self.window_start = 0;
                self.highlight = 0;
                if self.engine.keys().is_empty() {
                    self.view_limit = 0;
                }
                self.publish_frame(&frame, self.window_limit())
            }
        }
    }

    /// 仅供模块单测装入本地目标；没有公开注册/文本注入 API。
    #[cfg(test)]
    fn install_trusted_for_test(
        &mut self,
        selection: SelectionRecordV2,
        target: TrustedTargetKind,
    ) {
        self.trusted_targets.push(TrustedTarget {
            identity: selection.identity,
            display_revision: selection.display_revision,
            geometry_revision: selection.geometry_revision,
            stable_id: selection.stable_id,
            target,
        });
    }
}

#[cfg(test)]
mod tests;
