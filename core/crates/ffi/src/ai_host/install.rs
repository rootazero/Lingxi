//! Task 4 切片 4c：OrderInstall 原子安装与 OrderPublished 闸门。
//!
//! 安装闸门：host generation 与完整候选集身份仍等于 prepared stamp（用户导航或候选集
//! 变化则不安装、不重置 tuple），order 必须恰好映射 wake 全表。闸门通过才交给 runtime；
//! runtime 回 `RankInstalled` 才在同一同步段原子换序并置 (0,0)/view_limit=45，不推进
//! generation，故 receipt 的 frame_generation 即安装后的真实 generation（契约 §5、§11.3；
//! 裁决见 `docs/decisions/2026-10-12-macos-track-bc-t4-scope-exception.md`「补充：4c」）。
use ai::{SchedulerEffect, TrackBCEffect, TrackBCEffectPayload, TrackBCEvent, TrackBCEventPayload};

use crate::LxStatus;
use crate::host::LxHostInner;

/// `OrderInstall`：闸门不通过返回空 effects（Swift 继续当前 L1 视图）。
pub(crate) fn install(
    inner: &mut LxHostInner,
    event: TrackBCEvent,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    let TrackBCEventPayload::OrderInstall { order, .. } = &event.payload else {
        return Err(LxStatus::Internal);
    };
    let id = event.identity;
    if inner.frame_generation() != id.frame_generation
        || inner.ai.candidate_revision() != Some(id.candidate_revision)
    {
        return Ok(Vec::new());
    }
    let Some(bases) = inner.ai.display_bases(id.candidate_revision, &order.ids) else {
        return Ok(Vec::new());
    };
    if !inner.install_ready(bases.len())? {
        return Ok(Vec::new());
    }
    let now_ms = event.now_ms;
    let effects = inner.ai.runtime.process_track_bc(event, now_ms);
    if effects.iter().any(is_installed) {
        inner.install_display_order(bases)?;
    }
    Ok(effects)
}

/// `OrderPublished`：只有 host 确已安装、且 ack 的帧仍是当前帧时才交给 runtime。
pub(crate) fn published(
    inner: &mut LxHostInner,
    event: TrackBCEvent,
) -> Result<Vec<SchedulerEffect>, LxStatus> {
    let TrackBCEventPayload::OrderPublished {
        frame_generation, ..
    } = event.payload
    else {
        return Err(LxStatus::Internal);
    };
    if !inner.has_installed_order() || inner.frame_generation() != frame_generation {
        return Ok(Vec::new());
    }
    let now_ms = event.now_ms;
    Ok(inner.ai.runtime.process_track_bc(event, now_ms))
}

fn is_installed(effect: &SchedulerEffect) -> bool {
    matches!(
        effect,
        SchedulerEffect::TrackBC(TrackBCEffect {
            payload: TrackBCEffectPayload::RankInstalled { .. },
            ..
        })
    )
}
