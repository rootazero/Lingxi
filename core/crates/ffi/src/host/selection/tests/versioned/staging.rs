//! 真实 Engine / Scheduler / writer 的 host-only preview/finalize；无网络、无模型。
use super::*;
use crate::ai_host::AiBatchStore;
use crate::ai_host::versioned::{finalize_v2, finalize_v2_with_batch, preview_v2};

#[derive(Debug, PartialEq)]
struct View {
    candidates: Option<Vec<engine::Candidate>>,
    bases: Option<Vec<u32>>,
    targets: Vec<(TrackBCIdentity, u64, u64, u64, bool, u64)>,
    effects: Vec<(TrackBCIdentity, TrackBEffectV2)>,
    identity: TrackBCIdentity,
    geometry: (u32, u32, u32),
}
fn view(inner: &mut LxHostInner) -> View {
    let batch = inner.ai.batch.snapshot(inner.ai.last_identity());
    View {
        candidates: inner.cached_candidate_snapshot.clone(),
        bases: inner.display_to_base.clone(),
        targets: inner
            .trusted_targets
            .iter()
            .map(|t| {
                let (correction, value) = match t.target {
                    TrustedTargetKind::L1(base) => (false, u64::from(base)),
                    TrustedTargetKind::Correction(token) => (true, token.id()),
                };
                (
                    t.identity,
                    t.display_revision,
                    t.geometry_revision,
                    t.stable_id,
                    correction,
                    value,
                )
            })
            .collect(),
        effects: v2_effects(batch),
        identity: from_lx_identity(inner.ai.last_identity()),
        geometry: (inner.window_start, inner.highlight, inner.view_limit),
    }
}
fn with_prepared(test: impl FnOnce(&mut LxHostInner, TrackBCIdentity, OrderInstallV2, &LearnLog)) {
    let (host, log) = super::super::setup();
    let (id, install) = prepare(host, true);
    // setup 返回唯一有效 handle；测试串行借用，最后只销毁一次。
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    test(inner, id, install, &log);
    unsafe { lx_host_destroy(host) };
}
fn assert_full_capacity(inner: &mut LxHostInner) {
    let evidence = inner
        .prepare_keyboard_correction(&super::super::proposal())
        .unwrap();
    assert_eq!(
        inner
            .install_v2_tokens(vec![evidence.clone(), evidence])
            .unwrap()
            .len(),
        2
    );
}
fn assert_l1_preserved(install: &OrderInstallV2, order: &DisplayOrderV2) {
    let actual = order
        .candidates
        .iter()
        .filter_map(|c| match c.target {
            DisplayTarget::L1 { .. } => Some(c.stable_id),
            _ => None,
        })
        .collect::<Vec<_>>();
    assert_eq!(actual, install.prepared.order.ids);
}

#[test]
fn public_preview_and_finalize_events_use_v2_dispatch_and_keep_preview_token_free() {
    let (host, log) = super::super::setup();
    let (id, install) = prepare(host, true);
    let before = {
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        view(inner)
    };
    let preview = DisplayPreviewV2 {
        include_corrections: true,
        install: install.clone(),
    };
    let preview_bytes = crate::ai_wire::encode_display_preview_v2(&preview).unwrap();
    let output = super::process(host, id, 25, &preview_bytes, 302);
    let (ready_id, TrackBEffectV2::DisplayPreviewReady(ready)) = &output[0] else {
        panic!()
    };
    assert_eq!(*ready_id, id);
    assert!(
        ready
            .candidates
            .iter()
            .any(|c| c.source == DisplaySource::Correction)
    );
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let after_preview = view(inner);
    assert_eq!(after_preview.candidates, before.candidates);
    assert_eq!(after_preview.bases, before.bases);
    assert_eq!(after_preview.targets, before.targets);
    assert_eq!(after_preview.identity, before.identity);
    assert_eq!(after_preview.geometry, before.geometry);
    assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));
    let mut malformed_preview = super::super::event(super::to_lx_identity(id), &preview_bytes);
    malformed_preview.kind = 25;
    malformed_preview.version = 2;
    let mut invalid_batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host, &malformed_preview, &mut invalid_batch) },
        crate::LxStatus::InvalidArgument
    );
    assert!(invalid_batch.is_null());
    assert!(log.commits().is_empty());

    let finalize = DisplayFinalizeV2 {
        preview_revision: ready.preview_revision,
        prepared_request_id: ready.prepared_request_id,
        prepared_publication_revision: ready.prepared_publication_revision,
        geometry_revision: ready.geometry_revision,
        first_page_count: ready.first_page_count,
    };
    let finalize_bytes = crate::ai_wire::encode_display_finalize_v2(&finalize).unwrap();
    let mut malformed_finalize = super::super::event(super::to_lx_identity(id), &finalize_bytes);
    malformed_finalize.kind = 26;
    malformed_finalize.version = 2;
    let mut invalid_batch = core::ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host, &malformed_finalize, &mut invalid_batch) },
        crate::LxStatus::InvalidArgument
    );
    assert!(invalid_batch.is_null());
    let _output = super::process(host, id, 26, &finalize_bytes, 303);
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn public_preview_without_corrections_keeps_full_prepared_order_and_installs_only_l1() {
    let (host, log) = super::super::setup();
    let (id, install) = prepare(host, true);
    let preview = DisplayPreviewV2 {
        include_corrections: false,
        install: install.clone(),
    };
    let output = super::process(
        host,
        id,
        25,
        &crate::ai_wire::encode_display_preview_v2(&preview).unwrap(),
        302,
    );
    let (ready_id, TrackBEffectV2::DisplayPreviewReady(ready)) = &output[0] else {
        panic!()
    };
    assert_eq!(*ready_id, id);
    assert!(!ready.include_corrections);
    assert!(
        ready
            .candidates
            .iter()
            .all(|c| c.source == DisplaySource::L1)
    );
    assert_eq!(ready.candidates.len(), install.prepared.order.ids.len());
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));

    let finalize = DisplayFinalizeV2 {
        preview_revision: ready.preview_revision,
        prepared_request_id: ready.prepared_request_id,
        prepared_publication_revision: ready.prepared_publication_revision,
        geometry_revision: ready.geometry_revision,
        first_page_count: ready.first_page_count,
    };
    let _output = super::process(
        host,
        id,
        26,
        &crate::ai_wire::encode_display_finalize_v2(&finalize).unwrap(),
        303,
    );
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert!(
        inner
            .trusted_targets
            .iter()
            .all(|target| matches!(target.target, TrustedTargetKind::L1(_)))
    );
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn preview_keeps_engine_view_and_prepared_without_occupying_token_capacity() {
    with_prepared(|inner, id, install, log| {
        let before = view(inner);
        let order = preview_v2(inner, id, &install, 302).unwrap();
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));
        assert!(log.commits().is_empty());
        assert_l1_preserved(&install, &order);
        assert_full_capacity(inner);
        // 探针已占满容量，finalize 拒绝且保留旧 view/prepared。
        assert!(finalize_v2(inner, id, &install, &order, 302).is_err());
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));
    });
}

#[test]
fn three_different_p_remerges_keep_prepared_and_stable_ids_then_install_once() {
    with_prepared(|inner, id, mut install, log| {
        assert!(install.prepared.order.ids.len() >= 2);
        let before = view(inner);
        let mut correction = None;
        let mut last = None;
        for p in [1, 2, 3] {
            install.first_page_count = p;
            let order = preview_v2(inner, id, &install, 302).unwrap();
            assert_eq!(order.first_page_count, p);
            assert_l1_preserved(&install, &order);
            let stable_id = order
                .candidates
                .iter()
                .find(|c| c.source == DisplaySource::Correction)
                .unwrap()
                .stable_id;
            assert_eq!(*correction.get_or_insert(stable_id), stable_id);
            assert_eq!(view(inner), before);
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));
            last = Some(order);
        }
        assert_install_once(inner, id, &install, &last.unwrap(), log);
    });
}

fn appearance(order: &DisplayOrderV2) -> Vec<(&str, u64, DisplaySource)> {
    order
        .candidates
        .iter()
        .map(|c| (c.text.as_str(), c.stable_id, c.source))
        .collect()
}

fn assert_install_once(
    inner: &mut LxHostInner,
    id: TrackBCIdentity,
    install: &OrderInstallV2,
    preview: &DisplayOrderV2,
    log: &LearnLog,
) {
    finalize_v2(inner, id, install, preview, 303).unwrap();
    assert!(!inner.ai.runtime.track_b_v2_prepared(id, install, 303));
    assert!(log.commits().is_empty());
    let installed = view(inner);
    assert_eq!(installed.effects.len(), 1);
    let (installed_id, TrackBEffectV2::RankInstalled(result)) = &installed.effects[0] else {
        panic!()
    };
    assert_eq!(
        result.receipt.publication_revision,
        id.publication_revision + 1
    );
    assert_eq!(appearance(&result.order), appearance(preview));
    let item = result
        .order
        .candidates
        .iter()
        .find(|c| c.source == DisplaySource::Correction)
        .unwrap();
    let DisplayTarget::Correction { token } = item.target else {
        panic!()
    };
    assert_ne!(token, item.stable_id);
    assert!(finalize_v2(inner, id, install, preview, 303).is_err());
    assert_eq!(view(inner), installed);
    let selection = SelectionRecordV2 {
        identity: *installed_id,
        display_revision: result.order.display_revision,
        geometry_revision: result.order.geometry_revision,
        stable_id: item.stable_id,
    };
    inner
        .select_trusted_with_intent(selection, engine::SelectionIntent::Passive)
        .unwrap();
    assert_eq!(log.commits().len(), 1);
    assert!(
        inner
            .select_trusted_with_intent(selection, engine::SelectionIntent::Passive)
            .is_err()
    );
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn preview_rejects_forged_identity_p_geometry_and_order_source_without_installing() {
    for case in 0..9 {
        with_prepared(|inner, id, install, log| {
            let before = view(inner);
            let mut bad_id = id;
            let mut bad = install.clone();
            match case {
                0 => bad_id.generation += 1,
                1 => bad_id.frame_generation += 1,
                2 => bad_id.candidate_revision += 1,
                3 => bad.prepared_request_id += 1,
                4 => bad.prepared_publication_revision += 1,
                5 => bad.first_page_count = 0,
                6 => bad.first_page_count = 515,
                7 => bad.geometry_revision = 0,
                _ => bad.prepared.order.ids.reverse(),
            }
            assert!(preview_v2(inner, bad_id, &bad, 302).is_err(), "case {case}");
            assert_eq!(view(inner), before);
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 302));
            assert!(log.commits().is_empty());
            assert_full_capacity(inner);
        });
    }
}

#[test]
fn same_numeric_identity_cannot_transfer_staging_between_hosts() {
    with_prepared(|source, source_id, source_install, _| {
        let order = preview_v2(source, source_id, &source_install, 302).unwrap();
        with_prepared(|target, target_id, target_install, _| {
            assert_eq!(source_id, target_id);
            assert_eq!(source_install, target_install);
            let before = view(target);
            crate::ai_host::versioned::move_preview_for_test(source, target);
            assert!(finalize_v2(target, target_id, &target_install, &order, 303).is_err());
            assert_eq!(view(target), before);
            assert!(
                target
                    .ai
                    .runtime
                    .track_b_v2_prepared(target_id, &target_install, 303)
            );
            assert_full_capacity(target);
        });
        assert!(
            source
                .ai
                .runtime
                .track_b_v2_prepared(source_id, &source_install, 303)
        );
        assert_full_capacity(source);
    });
}

#[test]
fn newer_geometry_invalidates_old_preview_and_backwards_geometry_is_rejected() {
    with_prepared(|inner, id, mut install, _| {
        let old_install = install.clone();
        let old = preview_v2(inner, id, &install, 302).unwrap();
        install.geometry_revision += 1;
        let new = preview_v2(inner, id, &install, 303).unwrap();
        assert!(finalize_v2(inner, id, &old_install, &old, 303).is_err());
        // 失败显式清 staging；需重新 preview 才能 finalize。
        assert!(finalize_v2(inner, id, &install, &new, 303).is_err());
        preview_v2(inner, id, &install, 303).unwrap();
        assert!(preview_v2(inner, id, &old_install, 304).is_err());
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 304));
        assert_full_capacity(inner);
    });
}

#[test]
fn finalize_rechecks_identity_p_geometry_order_and_source_before_registering() {
    for case in 0..8 {
        with_prepared(|inner, id, install, _| {
            let before = view(inner);
            let mut order = preview_v2(inner, id, &install, 302).unwrap();
            let mut bad_id = id;
            let mut bad = install.clone();
            match case {
                0 => bad_id.generation += 1,
                1 => bad.prepared_publication_revision += 1,
                2 => bad.first_page_count = if bad.first_page_count == 1 { 2 } else { 1 },
                3 => bad.geometry_revision += 1,
                4 => order.candidates.reverse(),
                5 => order.candidates[0].text.push('改'),
                6 => bad.prepared.corrections[0].confidence_bps -= 1,
                _ => order.display_revision += 1,
            }
            assert!(
                finalize_v2(inner, bad_id, &bad, &order, 303).is_err(),
                "case {case}"
            );
            assert_eq!(view(inner), before);
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 303));
            assert_full_capacity(inner);
        });
    }
}

#[test]
fn finalize_writer_failure_after_token_issuance_has_no_invisible_registered_token() {
    with_prepared(|inner, id, install, log| {
        inner.install_trusted_for_test(
            SelectionRecordV2 {
                identity: id,
                display_revision: id.publication_revision,
                geometry_revision: 8,
                stable_id: 1001,
            },
            TrustedTargetKind::L1(0),
        );
        let before = view(inner);
        let order = preview_v2(inner, id, &install, 302).unwrap();
        let mut reached_encoder = false;
        let result =
            finalize_v2_with_batch(inner, id, &install, &order, 303, |stamp, receipt, order| {
                reached_encoder = true;
                assert!(order.candidates.iter().any(
                    |c| matches!(c.target, DisplayTarget::Correction { token } if token != u64::MAX)
                ));
                rejected_batch(stamp, receipt, order)
            });
        assert!(reached_encoder);
        assert!(result.is_err());
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 303));
        assert!(finalize_v2(inner, id, &install, &order, 303).is_err());
        // 未消费 prepared；重新预览/真实编码后可安装，且只能 commit 一次。
        let order = preview_v2(inner, id, &install, 304).unwrap();
        finalize_v2(inner, id, &install, &order, 304).unwrap();
        // 若失败路径留下一个 invisible token，此时再装一个就会超过两槽容量。
        let evidence = inner
            .prepare_keyboard_correction(&super::super::proposal())
            .unwrap();
        assert_eq!(inner.install_v2_tokens(vec![evidence]).unwrap().len(), 1);
        assert!(log.commits().is_empty());
    });
}

// 真实 writer 的领域前置验证拒绝；不是假成功的编码 mock。
fn rejected_batch(
    stamp: TrackBCIdentity,
    receipt: InstallReceipt,
    order: &DisplayOrderV2,
) -> Result<AiBatchStore, LxStatus> {
    let mut invalid = order.clone();
    invalid.geometry_revision = 0;
    let mut batch = AiBatchStore::new();
    batch.publish_mixed(
        vec![],
        vec![(
            stamp,
            TrackBEffectV2::RankInstalled(RankInstalledV2 {
                receipt,
                order: invalid,
            }),
        )],
        to_lx_identity(stamp),
    )?;
    Ok(batch)
}

#[test]
fn finalize_rejects_runtime_config_host_revision_and_clock_changes() {
    for case in 0..6 {
        with_prepared(|inner, id, install, log| {
            let order = preview_v2(inner, id, &install, 302).unwrap();
            match case {
                0 => {
                    let mut config = inner.ai.runtime.track_b_v2_config().unwrap().clone();
                    config.config_revision += 1;
                    inner.ai.runtime.process_track_b_v2(
                        id,
                        TrackBEventV2::ConfigChanged(config),
                        303,
                    );
                }
                1 => inner.ai.bump_candidate_revision(),
                2 => inner.generation += 1,
                3 => inner.ai.invalidate_v2_preview(),
                4 => {
                    inner.engine.handle(engine::KeyEvent::Backspace);
                }
                _ => {}
            }
            let before = view(inner);
            let now = if case == 5 { 301 } else { 303 };
            assert!(
                finalize_v2(inner, id, &install, &order, now).is_err(),
                "case {case}"
            );
            assert_eq!(view(inner), before);
            assert!(log.commits().is_empty());
        });
    }
}
