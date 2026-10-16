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
fn preview_keeps_engine_view_and_prepared_without_occupying_token_capacity() {
    with_prepared(|inner, id, install, log| {
        let before = view(inner);
        let order = preview_v2(inner, id, &install, 102).unwrap();
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 102));
        assert!(log.commits().is_empty());
        assert_l1_preserved(&install, &order);
        assert_full_capacity(inner);
        // 探针已占满容量，finalize 拒绝且保留旧 view/prepared。
        assert!(finalize_v2(inner, id, &install, &order, 102).is_err());
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 102));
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
            let order = preview_v2(inner, id, &install, 102).unwrap();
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
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 102));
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
    finalize_v2(inner, id, install, preview, 103).unwrap();
    assert!(!inner.ai.runtime.track_b_v2_prepared(id, install, 103));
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
    assert!(finalize_v2(inner, id, install, preview, 103).is_err());
    assert_eq!(view(inner), installed);
    let selection = SelectionRecordV2 {
        identity: *installed_id,
        display_revision: result.order.display_revision,
        geometry_revision: result.order.geometry_revision,
        stable_id: item.stable_id,
    };
    inner.select_trusted(selection).unwrap();
    assert_eq!(log.commits().len(), 1);
    assert!(inner.select_trusted(selection).is_err());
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
            assert!(preview_v2(inner, bad_id, &bad, 102).is_err(), "case {case}");
            assert_eq!(view(inner), before);
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 102));
            assert!(log.commits().is_empty());
            assert_full_capacity(inner);
        });
    }
}

#[test]
fn same_numeric_identity_cannot_transfer_staging_between_hosts() {
    with_prepared(|source, source_id, source_install, _| {
        let order = preview_v2(source, source_id, &source_install, 102).unwrap();
        with_prepared(|target, target_id, target_install, _| {
            assert_eq!(source_id, target_id);
            assert_eq!(source_install, target_install);
            let before = view(target);
            crate::ai_host::versioned::move_preview_for_test(source, target);
            assert!(finalize_v2(target, target_id, &target_install, &order, 103).is_err());
            assert_eq!(view(target), before);
            assert!(
                target
                    .ai
                    .runtime
                    .track_b_v2_prepared(target_id, &target_install, 103)
            );
            assert_full_capacity(target);
        });
        assert!(
            source
                .ai
                .runtime
                .track_b_v2_prepared(source_id, &source_install, 103)
        );
        assert_full_capacity(source);
    });
}

#[test]
fn newer_geometry_invalidates_old_preview_and_backwards_geometry_is_rejected() {
    with_prepared(|inner, id, mut install, _| {
        let old_install = install.clone();
        let old = preview_v2(inner, id, &install, 102).unwrap();
        install.geometry_revision += 1;
        let new = preview_v2(inner, id, &install, 103).unwrap();
        assert!(finalize_v2(inner, id, &old_install, &old, 103).is_err());
        // 失败显式清 staging；需重新 preview 才能 finalize。
        assert!(finalize_v2(inner, id, &install, &new, 103).is_err());
        preview_v2(inner, id, &install, 103).unwrap();
        assert!(preview_v2(inner, id, &old_install, 104).is_err());
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 104));
        assert_full_capacity(inner);
    });
}

#[test]
fn finalize_rechecks_identity_p_geometry_order_and_source_before_registering() {
    for case in 0..8 {
        with_prepared(|inner, id, install, _| {
            let before = view(inner);
            let mut order = preview_v2(inner, id, &install, 102).unwrap();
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
                finalize_v2(inner, bad_id, &bad, &order, 103).is_err(),
                "case {case}"
            );
            assert_eq!(view(inner), before);
            assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 103));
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
        let order = preview_v2(inner, id, &install, 102).unwrap();
        let mut reached_encoder = false;
        let result =
            finalize_v2_with_batch(inner, id, &install, &order, 103, |stamp, receipt, order| {
                reached_encoder = true;
                assert!(order.candidates.iter().any(
                    |c| matches!(c.target, DisplayTarget::Correction { token } if token != u64::MAX)
                ));
                rejected_batch(stamp, receipt, order)
            });
        assert!(reached_encoder);
        assert!(result.is_err());
        assert_eq!(view(inner), before);
        assert!(inner.ai.runtime.track_b_v2_prepared(id, &install, 103));
        assert!(finalize_v2(inner, id, &install, &order, 103).is_err());
        // 未消费 prepared；重新预览/真实编码后可安装，且只能 commit 一次。
        let order = preview_v2(inner, id, &install, 104).unwrap();
        finalize_v2(inner, id, &install, &order, 104).unwrap();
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
            let order = preview_v2(inner, id, &install, 102).unwrap();
            match case {
                0 => {
                    let mut config = inner.ai.runtime.track_b_v2_config().unwrap().clone();
                    config.config_revision += 1;
                    inner.ai.runtime.process_track_b_v2(
                        id,
                        TrackBEventV2::ConfigChanged(config),
                        103,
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
            let now = if case == 5 { 101 } else { 103 };
            assert!(
                finalize_v2(inner, id, &install, &order, now).is_err(),
                "case {case}"
            );
            assert_eq!(view(inner), before);
            assert!(log.commits().is_empty());
        });
    }
}
