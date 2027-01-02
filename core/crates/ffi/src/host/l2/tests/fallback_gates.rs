use super::*;
use crate::ai_abi::{LX_AI_L2_UNAVAILABLE, lx_host_ai_manual_l2};

fn cloud_wake(host: &Host, context: bool) -> WireEffect {
    let mut id = activate_local_l2(host, 2);
    let mut config = host.inner().ai.runtime.track_b_v2_config().unwrap().clone();
    config.config_revision += 1;
    config.mode = ai::L2ProviderMode::Cloud;
    config.cloud_ready = true;
    config.cloud_policy = 2;
    configure_v2(host, crate::ai_host::to_lx_identity(id), &config);
    if context {
        host.inner().engine.set_l2_context_revision(1);
        establish_owned_context(host, id, "昨晚她把");
        id.context_revision = 1;
    }
    id.generation += 1;
    id.input_epoch += 1;
    let (status, effects) = process_wire_effects(
        host,
        crate::ai_host::to_lx_identity(id),
        1,
        1100,
        &wire_key_input_payload(id.generation),
    );
    assert_eq!(status, LxStatus::Ok);
    effects.into_iter().find(|e| e.kind == 1).unwrap()
}

fn fire(host: &Host, wake: &WireEffect) -> Vec<WireEffect> {
    let (status, effects) = process_wire_effects(
        host,
        wake.identity,
        7,
        wake.arg1,
        &wire_debounce_payload(wake.arg1, wire_timer_token(&wake.payload)),
    );
    assert_eq!(status, LxStatus::Ok);
    effects
}

#[test]
fn auxiliary_wubi_and_installed_order_block_both_triggers() {
    use dict::wubi::{Wubi86Row, Wubi86Table};
    for gate in ["auxiliary", "wubi", "order"] {
        let host = Host::new();
        let inner = host.inner();
        match gate {
            "auxiliary" => {
                inner.engine.set_auxiliary_index(Some(
                    engine::AuxiliaryIndex::parse("好\th\n", engine::AuxiliaryWordRule::None)
                        .unwrap(),
                ));
                inner
                    .engine
                    .configure_auxiliary(engine::AuxiliaryConfig {
                        enabled: true,
                        ..Default::default()
                    })
                    .unwrap();
                inner.engine.handle(engine::KeyEvent::Char(b';'));
                assert!(inner.engine.auxiliary_snapshot().active);
            }
            "wubi" => {
                let bytes = Wubi86Table::encode(
                    &[Wubi86Row {
                        code: "a".into(),
                        text: "甲".into(),
                        weight: 1,
                    }],
                    1,
                )
                .unwrap();
                inner
                    .engine
                    .replace_wubi86_table(Some(Wubi86Table::from_bytes(bytes).unwrap().into()));
                inner.engine.set_wubi86().unwrap();
                inner.engine.handle(engine::KeyEvent::Char(b'a'));
                assert!(inner.is_wubi86());
            }
            _ => {}
        }
        let wake = cloud_wake(&host, false);
        if gate == "order" {
            let inner = host.inner();
            let count = inner.cached_candidate_snapshot.as_ref().unwrap().len();
            inner
                .install_display_order((0..count as u32).rev().collect())
                .unwrap();
            assert!(inner.has_installed_order());
        }
        let mut action = u32::MAX;
        let mut batch = ptr::null();
        let result =
            unsafe { lx_host_ai_manual_l2(host.0, &wake.identity, 1101, &mut action, &mut batch) };
        assert_eq!(result, LxStatus::Ok);
        assert_eq!(action, LX_AI_L2_UNAVAILABLE, "{gate}");
        assert_eq!(unsafe { (*batch).effect_count }, 0);
        assert!(
            fire(&host, &wake)
                .iter()
                .all(|e| e.kind != crate::ai_wire::L2_REQUEST_KIND),
            "{gate}"
        );
    }
}

#[test]
fn first_short_cloud_request_accepts_a_context_sentence() {
    let host = Host::with_dictionary(
        "tafade",
        "她\tta\t100\n发\tfa\t100\n的\tde\t100\n信\txin\t100\n息\txi\t100\n",
    );
    let wake = cloud_wake(&host, true);
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 1).unwrap();
    let effects = fire(&host, &wake);
    let request = effects
        .iter()
        .find(|e| e.kind == crate::ai_wire::L2_REQUEST_KIND)
        .unwrap();
    let envelope = crate::ai_wire::decode_l2_request(&request.payload).unwrap();
    assert!(envelope.payload.timing_eligible);
    assert!(envelope.payload.context.is_some());
    let result = sentence_result(envelope.stamp);
    assert_eq!(
        host.deliver_with_identity_at(&result, request.identity, wake.arg1 + 1)
            .0,
        LxStatus::Ok
    );
    let overlay = host.inner().l2_overlay.as_ref().unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
}

#[test]
fn manual_without_pinyin_preserves_debounce() {
    let host = Host::new();
    let wake = cloud_wake(&host, false);
    // Temporarily remove pinyin without advancing the retained cohort or its input stamp.
    let empty = Host::new();
    empty.inner().engine.reset();
    std::mem::swap(&mut host.inner().engine, &mut empty.inner().engine);
    assert!(host.inner().engine.l2_request_pinyin().is_none());
    let mut action = u32::MAX;
    let mut batch = ptr::null();
    let status =
        unsafe { lx_host_ai_manual_l2(host.0, &wake.identity, 1101, &mut action, &mut batch) };
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(action, LX_AI_L2_UNAVAILABLE);
    assert_eq!(unsafe { (*batch).effect_count }, 0);
    std::mem::swap(&mut host.inner().engine, &mut empty.inner().engine);
    assert_eq!(
        fire(&host, &wake)
            .iter()
            .filter(|e| e.kind == crate::ai_wire::L2_REQUEST_KIND)
            .count(),
        1
    );
}

#[test]
fn manual_lookup_reuses_a_full_page_supplement_without_moving_space() {
    let host = Host::new();
    let wake = cloud_wake(&host, false);
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    let numbered_before = projected_texts(&host);
    assert!(numbered_before.len() >= host.inner().page_size as usize);
    let space_before = host.inner().current_selection().unwrap();
    let mut action = 0;
    let mut batch = ptr::null();
    let manual = |now, action: &mut u32, batch: &mut _| unsafe {
        lx_host_ai_manual_l2(host.0, &wake.identity, now, action, batch)
    };
    assert_eq!(manual(1101, &mut action, &mut batch), LxStatus::Ok);
    assert_eq!(action, crate::ai_abi::LX_AI_L2_DISPATCHED);
    let effects = unsafe { copy_wire_effects(batch) };
    let request = effects
        .iter()
        .find(|e| e.kind == crate::ai_wire::L2_REQUEST_KIND)
        .unwrap();
    let stamp = crate::ai_wire::decode_l2_request(&request.payload)
        .unwrap()
        .stamp;
    let result = host.result(&stamp, L2_ONLY_WORD);
    assert_eq!(
        host.deliver_with_identity_at(&result, request.identity, 1102)
            .0,
        LxStatus::Ok
    );
    let token = host.inner().overlay_token_ids()[0];
    assert_eq!(manual(1103, &mut action, &mut batch), LxStatus::Ok);
    assert_eq!(action, crate::ai_abi::LX_AI_L2_DISPLAYED);
    assert_eq!(unsafe { (*batch).effect_count }, 0);
    assert_eq!(
        host.deliver_with_identity_at(&result, request.identity, 1104)
            .0,
        LxStatus::StaleResult
    );
    let numbered_after = projected_texts(&host);
    let space_after = host.inner().current_selection().unwrap();
    assert_eq!(numbered_after, numbered_before);
    assert_eq!(space_after, space_before);
    let mut frame = ptr::null();
    let select = |out: &mut _| unsafe {
        crate::ai_abi::lx_host_select_l2_candidate_with_intent(host.0, token, generation, 1, out)
    };
    assert_eq!(select(&mut frame), LxStatus::Ok);
    assert_eq!(
        host.inner().engine.last_commit().unwrap().text,
        L2_ONLY_WORD
    );
    assert_eq!(select(&mut frame), LxStatus::StaleResult);
}
