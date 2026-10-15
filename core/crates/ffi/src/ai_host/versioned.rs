//! V2 的宿主安装事务：证据准备、完整排列与 batch 门禁先于任何可见状态变更。
use super::{AiBatchStore, to_lx_identity};
use crate::{LxStatus, host::LxHostInner};
use ai::{
    DisplayCandidate, DisplaySource, DisplayTarget, InstallReceipt, OrderInstallV2,
    RankInstalledV2, SchedulerEffect, TrackBCEvent, TrackBCEventPayload, TrackBCIdentity,
    TrackBEffectV2, TrackBEventV2,
};
use engine::correction::{CorrectionToken, PreparedCorrection};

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
            let changed = inner.ai.runtime.track_b_v2_config() != Some(&config);
            let effects =
                inner
                    .ai
                    .runtime
                    .process_track_b_v2(id, TrackBEventV2::ConfigChanged(config), now);
            if changed {
                inner.revoke_v2_view();
                inner.ai.published_v2 = None;
                inner.ai.frozen_v2 = None;
            }
            Ok(effects)
        }
        TrackBEventV2::OrderInstall(install) => install_v2(inner, id, install, now),
        // CandidateChanged 只由 wake 构建，选择只走专用 ABI。
        _ => Err(LxStatus::InvalidArgument),
    }
}

struct Additions {
    candidates: Vec<DisplayCandidate>,
    prepared: Vec<PreparedCorrection>,
    alternates: Vec<u64>,
}

fn install_v2(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: OrderInstallV2,
    now: u64,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    if inner.frame_generation() != id.frame_generation
        || inner.ai.candidate_revision() != Some(id.candidate_revision)
        || !inner.ai.runtime.track_b_v2_prepared(id, &install, now)
    {
        return Ok(vec![]);
    }
    let Some(bases) = inner
        .ai
        .display_bases(id.candidate_revision, &install.prepared.order.ids)
    else {
        return Ok(vec![]);
    };
    let Some(l1) = inner.prepare_v2_l1(&bases) else {
        return Ok(vec![]);
    };
    let (mut order, additions) = prepare_order(inner, &install)?;
    let installed_id = TrackBCIdentity {
        publication_revision: order.display_revision,
        ..id
    };
    let receipt = InstallReceipt {
        prepared_request_id: id.request_id,
        publication_revision: order.display_revision,
        frame_generation: id.frame_generation,
    };
    // 固定宽度 token 先用占位值通过全部结构及 batch 容量门，再调用 Engine 原子安装。
    let mut batch = prepared_batch(installed_id, &receipt, &order)?;
    let tokens = inner.install_v2_tokens(additions.prepared)?;
    bind_tokens(&mut order, &tokens, &additions.alternates);
    // 这里只替换有界 u64，字节长度不变；全部可能失败路径仍在视图提交之前。
    fill_batch(&mut batch, installed_id, &receipt, &order)?;
    if !advance_install(inner, id, install.prepared.order, now) {
        return Ok(vec![]);
    }
    inner.commit_v2_view(installed_id, &order, bases, l1, &tokens);
    inner.ai.batch = batch;
    inner.ai.prebuilt_v2 = true;
    inner.ai.published_v2 = Some(installed_id);
    inner.ai.set_last_identity(to_lx_identity(installed_id));
    Ok(vec![])
}

fn bind_tokens(order: &mut ai::DisplayOrderV2, tokens: &[CorrectionToken], alternates: &[u64]) {
    let mut index = 0;
    for candidate in &mut order.candidates {
        if let DisplayTarget::Correction { .. } = candidate.target {
            let token = tokens[index];
            if token.id() == candidate.stable_id {
                candidate.stable_id = alternates[index];
            }
            candidate.target = DisplayTarget::Correction { token: token.id() };
            index += 1;
        }
    }
}

fn advance_install(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    order: ai::CandidateOrder,
    now: u64,
) -> bool {
    let effects = inner.ai.runtime.process_track_bc(
        TrackBCEvent {
            identity: id,
            now_ms: now,
            flags: 0,
            payload: TrackBCEventPayload::OrderInstall {
                order,
                prepared_request_id: id.request_id,
                prepared_publication_revision: id.publication_revision,
            },
        },
        now,
    );
    effects.iter().any(|e| {
        matches!(e, SchedulerEffect::TrackBC(e)
        if matches!(e.payload, ai::TrackBCEffectPayload::RankInstalled {..}))
    })
}

fn prepared_batch(
    id: TrackBCIdentity,
    receipt: &InstallReceipt,
    order: &ai::DisplayOrderV2,
) -> Result<AiBatchStore, LxStatus> {
    let mut batch = AiBatchStore::new();
    fill_batch(&mut batch, id, receipt, order)?;
    Ok(batch)
}

fn fill_batch(
    batch: &mut AiBatchStore,
    id: TrackBCIdentity,
    receipt: &InstallReceipt,
    order: &ai::DisplayOrderV2,
) -> Result<(), LxStatus> {
    batch.publish_mixed(
        vec![],
        vec![(
            id,
            TrackBEffectV2::RankInstalled(RankInstalledV2 {
                receipt: receipt.clone(),
                order: order.clone(),
            }),
        )],
        to_lx_identity(id),
    )
}

fn prepare_order(
    inner: &mut LxHostInner,
    install: &OrderInstallV2,
) -> Result<(ai::DisplayOrderV2, Additions), LxStatus> {
    let slots = inner
        .ai
        .runtime
        .track_b_v2_config()
        .ok_or(LxStatus::StaleResult)?
        .tail_slots;
    let proposals = sorted_proposals(&install.prepared.corrections);
    let additions = prepare_additions(inner, &proposals, slots as usize)?;
    let frozen = inner.ai.frozen_v2.as_ref().ok_or(LxStatus::StaleResult)?;
    let mut order = ai::track_bc::merge_display_order(
        &frozen.candidates,
        &install.prepared.order.ids,
        &additions.candidates,
        install.first_page_count as usize,
        slots as u8,
    )
    .map_err(|_| LxStatus::InvalidArgument)?;
    order.display_revision = install
        .prepared_publication_revision
        .checked_add(1)
        .ok_or(LxStatus::StaleResult)?;
    order.geometry_revision = install.geometry_revision;
    Ok((order, additions))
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
        alternates: vec![],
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
        let alternate = inner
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
        additions.alternates.push(alternate);
    }
    Ok(additions)
}
