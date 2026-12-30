//! V2 宿主事务：preview 不安装，finalize 的全部可失败工作先于 token 登记。
use super::{AiBatchStore, to_lx_identity};
use crate::{
    LxStatus,
    host::{LxHostInner, PreparedV2View},
};
use ai::{
    DisplayCandidate, DisplaySource, DisplayTarget, InstallReceipt, OrderInstallV2,
    RankInstalledV2, SchedulerEffect, TrackBCEvent, TrackBCEventPayload, TrackBCIdentity,
    TrackBEffectV2, TrackBEventV2,
};
use engine::correction::{CorrectionToken, PreparedCorrection};
use std::sync::Arc;

pub(super) fn process(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    event: TrackBEventV2,
    now: u64,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    match event {
        TrackBEventV2::ConfigChanged(config) => {
            let guard = TrackBCEvent {
                identity: id,
                now_ms: now,
                flags: 0,
                payload: TrackBCEventPayload::SecureChanged { secure: false },
            };
            if !inner.ai.runtime.accepts_track_bc_event(&guard, now) {
                return Ok(vec![]);
            }
            let previous = inner.ai.runtime.track_b_v2_config();
            let changed = previous != Some(&config);
            // A provider change can retain the same host identity and L1 frame.
            // Revoke its request and selections before accepting any late callback.
            if changed
                && previous.is_some_and(|old| {
                    old.mode != config.mode
                        || !config.ai_enabled
                        || old.mode == ai::L2ProviderMode::Cloud
                        || old.local_model_identity != config.local_model_identity
                })
            {
                inner.invalidate_l2();
            }
            let effects =
                inner
                    .ai
                    .runtime
                    .process_track_b_v2(id, TrackBEventV2::ConfigChanged(config), now);
            if changed {
                // Revoking an installed view invalidates L2 through candidate geometry.
                // A legacy local preference alone need not revoke the independent L2 view.
                inner.revoke_v2_view();
                inner.ai.published_v2 = None;
                inner.ai.frozen_v2 = None;
            }
            Ok(effects)
        }
        TrackBEventV2::OrderInstall(install) => {
            // 旧事件仍只执行一次安装；绝不把它当作 preview 协议。
            if !fresh(inner, id, &install, now) {
                return Ok(vec![]);
            }
            let order = preview_v2(inner, id, &install, now)?;
            finalize_v2(inner, id, &install, &order, now)?;
            Ok(vec![])
        }
        TrackBEventV2::DisplayFinalize(finalize) => {
            finalize_v2_staged(inner, id, finalize, now)?;
            Ok(vec![])
        }
        _ => Err(LxStatus::InvalidArgument),
    }
}

struct Additions {
    candidates: Vec<DisplayCandidate>,
    prepared: Vec<PreparedCorrection>,
}

/// 唯一 host-owned staging 槽；占位 target 从不进入 batch、可信表或 Engine registry。
pub(crate) struct DisplayPreviewV2 {
    valid: bool,
    now_ms: u64,
    owner: Arc<()>,
    identity: TrackBCIdentity,
    config: ai::L2ConfigV2,
    include_corrections: bool,
    preview_revision: u64,
    install: OrderInstallV2,
    order: ai::DisplayOrderV2,
    additions: Additions,
    bases: Vec<u32>,
    l1: Vec<engine::Candidate>,
}

impl DisplayPreviewV2 {
    pub(super) fn invalidate(&mut self) {
        self.valid = false;
    }

    fn matches_source(
        &self,
        inner: &LxHostInner,
        id: TrackBCIdentity,
        install: &OrderInstallV2,
        config: &ai::L2ConfigV2,
        include_corrections: bool,
    ) -> bool {
        self.valid
            && Arc::ptr_eq(&self.owner, &inner.ai.preview_owner)
            && self.identity == id
            && &self.config == config
            && self.install.prepared == install.prepared
            && self.include_corrections == include_corrections
    }

    fn validate(
        &self,
        inner: &LxHostInner,
        id: TrackBCIdentity,
        install: &OrderInstallV2,
        order: &ai::DisplayOrderV2,
        now: u64,
    ) -> Result<(), LxStatus> {
        if !self.matches_source(inner, id, install, &self.config, self.include_corrections)
            || &self.install != install
            || &self.order != order
            || inner.ai.runtime.track_b_v2_config() != Some(&self.config)
            || now < self.now_ms
            || !fresh(inner, id, install, now)
            || inner
                .ai
                .display_bases(id.candidate_revision, &install.prepared.order.ids)
                .as_ref()
                != Some(&self.bases)
            || inner.prepare_v2_l1(&self.bases).as_ref() != Some(&self.l1)
            || merge_order(inner, install, &self.additions, self.config.tail_slots)? != self.order
        {
            return Err(LxStatus::StaleResult);
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) fn move_preview_for_test(source: &mut LxHostInner, target: &mut LxHostInner) {
    target.ai.staged_v2 = source.ai.staged_v2.take();
}

fn fresh(inner: &LxHostInner, id: TrackBCIdentity, install: &OrderInstallV2, now: u64) -> bool {
    id.validate().is_ok()
        && inner.frame_generation() == id.frame_generation
        && inner.ai.candidate_revision() == Some(id.candidate_revision)
        && inner.ai.runtime.track_b_v2_prepared(id, install, now)
        && preview_fits_budget(inner)
}

fn preview_fits_budget(inner: &LxHostInner) -> bool {
    let (_, versions, runtime_bytes) = inner.ai.runtime.track_b_v2_resource_usage();
    let frozen_bytes = inner
        .ai
        .frozen_v2
        .as_ref()
        .map_or(0, ai::FullSnapshot::owned_bytes);
    // prepared 活跃版本 + frozen + batch + 唯一 staging ≤4；wake 先回收旧 staging。
    // 额外预留 4MiB：完整 order/L1 副本、prepared 证据、返回测量表和 finalize 编码暂存。
    // 各输入仍受 512/2/514 与单版本 512KiB 门禁，不把 staging 藏在 registry 账外。
    let reserved = 4 * ai::TRACK_BC_INPUT_BYTES;
    versions <= 1
        && runtime_bytes
            .saturating_add(frozen_bytes)
            .saturating_add(inner.ai.batch.owned_bytes())
            .saturating_add(reserved)
            <= ai::TRACK_BC_OWNED_BYTES
}

/// host-only Rust merge；返回 owned 测量表，不产生 Engine token，不消费 Scheduler prepared。
/// 同一 source 的后续 P/geometry 重算保留 correction stable ID；失败显式撤销 staging。
pub(crate) fn preview_v2(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
    now: u64,
) -> Result<ai::DisplayOrderV2, LxStatus> {
    preview_v2_with_policy(inner, id, install, true, now)
}

pub(crate) fn preview_v2_with_policy(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
    include_corrections: bool,
    now: u64,
) -> Result<ai::DisplayOrderV2, LxStatus> {
    let previous = inner.ai.staged_v2.take();
    if !fresh(inner, id, install, now) {
        return Err(LxStatus::StaleResult);
    }
    let config = inner
        .ai
        .runtime
        .track_b_v2_config()
        .cloned()
        .ok_or(LxStatus::StaleResult)?;
    let bases = inner
        .ai
        .display_bases(id.candidate_revision, &install.prepared.order.ids)
        .ok_or(LxStatus::StaleResult)?;
    let l1 = inner.prepare_v2_l1(&bases).ok_or(LxStatus::StaleResult)?;
    let additions = match previous {
        Some(stage) if stage.matches_source(inner, id, install, &config, include_corrections) => {
            if now < stage.now_ms || install.geometry_revision < stage.install.geometry_revision {
                return Err(LxStatus::StaleResult);
            }
            stage.additions
        }
        _ if !include_corrections => Additions {
            candidates: vec![],
            prepared: vec![],
        },
        _ => prepare_additions(
            inner,
            &sorted_proposals(&install.prepared.corrections),
            config.tail_slots as usize,
        )?,
    };
    let order = merge_order(inner, install, &additions, config.tail_slots)?;
    inner.ai.staged_v2 = Some(DisplayPreviewV2 {
        valid: true,
        now_ms: now,
        owner: inner.ai.preview_owner.clone(),
        identity: id,
        config,
        include_corrections,
        preview_revision: inner
            .ai
            .allocate_preview_revision()
            .ok_or(LxStatus::StaleResult)?,
        install: install.clone(),
        order: order.clone(),
        additions,
        bases,
        l1,
    });
    Ok(order)
}

pub(crate) fn preview_ready(
    inner: &LxHostInner,
    install: &OrderInstallV2,
    order: &ai::DisplayOrderV2,
    include_corrections: bool,
) -> Result<ai::DisplayPreviewReadyV2, LxStatus> {
    let stage = inner.ai.staged_v2.as_ref().ok_or(LxStatus::StaleResult)?;
    if stage.install != *install
        || stage.order != *order
        || stage.include_corrections != include_corrections
    {
        return Err(LxStatus::StaleResult);
    }
    let candidates = order
        .candidates
        .iter()
        .map(|c| ai::DisplayPreviewCandidateV2 {
            stable_id: c.stable_id,
            source: c.source,
            text: c.text.clone(),
        })
        .collect();
    let value = ai::DisplayPreviewReadyV2 {
        preview_revision: stage.preview_revision,
        prepared_request_id: install.prepared_request_id,
        prepared_publication_revision: install.prepared_publication_revision,
        display_revision: order.display_revision,
        geometry_revision: order.geometry_revision,
        first_page_count: order.first_page_count,
        tail_slots: order.tail_slots,
        include_corrections,
        candidates,
    };
    value.validate().map_err(|_| LxStatus::Internal)?;
    Ok(value)
}

pub(crate) fn finalize_v2_staged(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    finalize: ai::DisplayFinalizeV2,
    now: u64,
) -> Result<(), LxStatus> {
    finalize.validate().map_err(|_| LxStatus::InvalidArgument)?;
    let stage = inner.ai.staged_v2.as_ref().ok_or(LxStatus::StaleResult)?;
    if stage.preview_revision != finalize.preview_revision
        || stage.install.prepared_request_id != finalize.prepared_request_id
        || stage.install.prepared_publication_revision != finalize.prepared_publication_revision
        || stage.install.geometry_revision != finalize.geometry_revision
        || stage.install.first_page_count != finalize.first_page_count
    {
        return Err(LxStatus::StaleResult);
    }
    let install = stage.install.clone();
    let order = stage.order.clone();
    finalize_v2_with_batch(inner, id, &install, &order, now, prepared_batch)
}

/// 只接受最新 preview 的完整输入与完整输出；任何失败只撤 staging，不动旧 view/prepared。
pub(crate) fn finalize_v2(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
    order: &ai::DisplayOrderV2,
    now: u64,
) -> Result<(), LxStatus> {
    finalize_v2_with_batch(inner, id, install, order, now, prepared_batch)
}

/// 将 batch 编码作为独立 prepare 步骤；测试可注入真实 writer 拒绝，验证登记前的回滚。
pub(crate) fn finalize_v2_with_batch(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
    order: &ai::DisplayOrderV2,
    now: u64,
    encode: impl FnOnce(
        TrackBCIdentity,
        InstallReceipt,
        &ai::DisplayOrderV2,
    ) -> Result<AiBatchStore, LxStatus>,
) -> Result<(), LxStatus> {
    let stage = inner.ai.staged_v2.take().ok_or(LxStatus::StaleResult)?;
    stage.validate(inner, id, install, order, now)?;
    let installed_id = TrackBCIdentity {
        publication_revision: stage.order.display_revision,
        ..id
    };
    let receipt = InstallReceipt {
        prepared_request_id: id.request_id,
        publication_revision: stage.order.display_revision,
        frame_generation: id.frame_generation,
    };
    let mut order = stage.order;
    let stable_ids = order
        .candidates
        .iter()
        .map(|c| c.stable_id)
        .collect::<Vec<_>>();
    let remaining_key_span = inner.remaining_key_span();
    let (batch, view) =
        inner.register_v2_install(id, install, now, stage.additions.prepared, |transaction| {
            transaction
                .exclude_token_ids(&stable_ids)
                .map_err(|_| LxStatus::StaleResult)?;
            let tokens = transaction.tokens();
            bind_tokens(&mut order, tokens)?;
            let batch = encode(installed_id, receipt, &order)?;
            let view = PreparedV2View::new(
                installed_id,
                &order,
                stage.bases,
                stage.l1,
                tokens,
                remaining_key_span,
            )?;
            Ok((batch, view))
        })?;
    // 临界区已同时登记 token/消费 prepared。以下只有 owned 移动，无编码/分配/Result。
    inner.commit_v2_view(view);
    inner.ai.batch = batch;
    inner.ai.prebuilt_v2 = true;
    inner.ai.published_v2 = Some(installed_id);
    inner.ai.set_last_identity(to_lx_identity(installed_id));
    Ok(())
}

fn bind_tokens(order: &mut ai::DisplayOrderV2, tokens: &[CorrectionToken]) -> Result<(), LxStatus> {
    let mut pairs = tokens.iter();
    for candidate in &mut order.candidates {
        if let DisplayTarget::Correction { .. } = candidate.target {
            let token = pairs.next().ok_or(LxStatus::Internal)?;
            candidate.target = DisplayTarget::Correction { token: token.id() };
        }
    }
    if pairs.next().is_some() {
        return Err(LxStatus::Internal);
    }
    order.validate().map_err(|_| LxStatus::InvalidArgument)
}

fn prepared_batch(
    id: TrackBCIdentity,
    receipt: InstallReceipt,
    order: &ai::DisplayOrderV2,
) -> Result<AiBatchStore, LxStatus> {
    let mut batch = AiBatchStore::new();
    batch.publish_mixed(
        vec![],
        vec![(
            id,
            TrackBEffectV2::RankInstalled(RankInstalledV2 {
                receipt,
                order: order.clone(),
            }),
        )],
        to_lx_identity(id),
    )?;
    Ok(batch)
}

fn merge_order(
    inner: &LxHostInner,
    install: &OrderInstallV2,
    additions: &Additions,
    slots: u32,
) -> Result<ai::DisplayOrderV2, LxStatus> {
    let frozen = inner.ai.frozen_v2.as_ref().ok_or(LxStatus::StaleResult)?;
    let mut order = ai::track_bc::merge_display_order(
        &frozen.candidates,
        &install.prepared.order.ids,
        &additions.candidates,
        install.first_page_count as usize,
        slots as u8,
    )
    .map_err(|_| LxStatus::InvalidArgument)?;
    if order.first_page_count != install.first_page_count {
        return Err(LxStatus::InvalidArgument);
    }
    order.display_revision = install
        .prepared_publication_revision
        .checked_add(1)
        .ok_or(LxStatus::StaleResult)?;
    order.geometry_revision = install.geometry_revision;
    order.validate().map_err(|_| LxStatus::InvalidArgument)?;
    Ok(order)
}

fn sorted_proposals(
    source: &[ai::KeyboardCorrectionProposal],
) -> Vec<ai::KeyboardCorrectionProposal> {
    let mut proposals = source.to_vec();
    proposals.sort_by(|a, b| {
        a.edits
            .len()
            .cmp(&b.edits.len())
            .then(b.confidence_bps.cmp(&a.confidence_bps))
            .then(a.text.as_bytes().cmp(b.text.as_bytes()))
            .then(a.syllables.cmp(&b.syllables))
    });
    proposals.dedup_by(|a, b| {
        a.text == b.text && a.original_keys == b.original_keys && a.syllables == b.syllables
    });
    proposals
}

fn prepare_additions(
    inner: &mut LxHostInner,
    proposals: &[ai::KeyboardCorrectionProposal],
    slots: usize,
) -> Result<Additions, LxStatus> {
    let mut additions = Additions {
        candidates: vec![],
        prepared: vec![],
    };
    for proposal in proposals {
        if additions.prepared.len() >= slots {
            break;
        }
        let Ok(item) = inner.prepare_keyboard_correction(proposal) else {
            continue;
        };
        let stable_id = inner
            .ai
            .stable_ids_mut()
            .take()
            .ok_or(LxStatus::StaleResult)?;
        let placeholder = u64::MAX - additions.prepared.len() as u64;
        additions.candidates.push(DisplayCandidate {
            stable_id,
            text: proposal.text.clone(),
            source: DisplaySource::Correction,
            target: DisplayTarget::Correction { token: placeholder },
        });
        additions.prepared.push(item);
    }
    Ok(additions)
}
