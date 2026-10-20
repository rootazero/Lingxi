//! Focused production delivery tests; no baseline Cloud tests are modified.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use super::*;
use crate::abi::{LX_HOST_CONFIG_VERSION, LxBytes, LxHostConfig};
use crate::ai_abi::{LxAiBatch, LxAiEvent, LxAiResult, lx_host_ai_deliver, lx_host_ai_process};
use crate::host::{LxHost, create_impl};
use ai::l2_contract::{AssociationMode, L2ProviderRequest, L2RequestStamp, context_digest};
use core::{mem::size_of, ptr};

struct Host(*mut LxHost);
impl Host {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("sample.tsv");
        std::fs::write(&path, engine::testkit::SAMPLE_TSV).unwrap();
        let path = path.to_str().unwrap();
        let cfg = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(path.as_bytes()),
            learn_dir: bytes(&[]),
            page_size: 2,
            scheme: 0,
            jianpin_enabled: 1,
        };
        let host = Self(unsafe { create_impl(&cfg).unwrap() });
        let inner = host.inner();
        inner.engine.set_commit_target(
            format::commit_contract::DocumentAnchor {
                document_id: digest(b"document"),
                document_revision: 1,
                target_prefix_utf8_digest: digest(b"prefix"),
                target_suffix_utf8_digest: digest(b"suffix"),
            },
            format::commit_contract::CursorAnchor {
                document_id: digest(b"document"),
                utf16_offset: 0,
                selection_empty: true,
                surrounding_utf8_digest: digest(b"surrounding"),
            },
        );
        for key in b"hao" {
            inner.engine.handle(engine::KeyEvent::Char(*key));
        }
        inner.ensure_candidates().unwrap();
        host
    }
    fn inner(&self) -> &mut LxHostInner {
        // Test fixture exclusively owns the handle and never retains this borrow across ABI calls.
        unsafe { &mut *self.0.cast::<LxHostInner>() }
    }
    fn envelope(&self) -> crate::ai_wire::L2DispatchEnvelope {
        let inner = self.inner();
        let local = inner.engine.l2_registration_stamp();
        let stamp = L2RequestStamp {
            schema_version: 1,
            request_id: 1,
            session_id: 1,
            activation_id: 1,
            generation: local.generation,
            config_revision: 1,
            privacy_revision: 1,
            composition_revision: local.composition_revision,
            raw_key_digest: local.raw_key_digest,
            normalized_key_digest: local.normalized_key_digest,
            remaining_key_span: local.remaining_key_span,
            selected_prefix_digest: digest(b""),
            l1_revision: 1,
            l1_candidate_digest: [1; 32],
            engine_instance: local.engine_instance,
            dictionary_epoch: local.dictionary_epoch,
            scheme: local.scheme.clone(),
            association_mode: AssociationMode::DisabledWithoutContext,
            context_revision: local.context_revision,
            context_digest: context_digest(None).unwrap(),
        };
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: local.scheme,
            normalized_pinyin: "hao".into(),
            selected_prefix: String::new(),
            remaining_key_digest: local.normalized_key_digest,
            association_mode: AssociationMode::DisabledWithoutContext,
            context: None,
            l1_preview: vec![],
        };
        crate::ai_wire::L2DispatchEnvelope {
            privacy: 0,
            stamp,
            payload,
        }
    }
    fn prepare(&self) -> L2RequestStamp {
        self.dispatch(self.envelope()).stamp
    }
    fn dispatch(
        &self,
        envelope: crate::ai_wire::L2DispatchEnvelope,
    ) -> crate::ai_wire::L2RequestEnvelope {
        let payload = crate::ai_wire::encode_l2_dispatch(&envelope).unwrap();
        let mut event = LxAiEvent {
            size: size_of::<LxAiEvent>() as u32,
            version: 1,
            identity: self.inner().ai.last_identity(),
            kind: 27,
            flags: 0,
            now_ms: 0,
            payload: bytes(&payload),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_process(self.0, &event, &mut batch) },
            LxStatus::Ok
        );
        let effect = unsafe { &*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
        assert_eq!(effect.kind, crate::ai_wire::l2_timer::L2_WAKE_KIND);
        let wake_bytes =
            unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) }
                .to_vec();
        let wake = crate::ai_wire::l2_timer::decode_l2_wake(&wake_bytes).unwrap();
        event.kind = crate::ai_wire::l2_timer::L2_TIMER_KIND;
        event.identity.generation = wake.generation;
        event.now_ms = wake.deadline_ms;
        event.payload = bytes(&wake_bytes);
        assert_eq!(
            unsafe { lx_host_ai_process(self.0, &event, &mut batch) },
            LxStatus::Ok
        );
        assert_eq!(unsafe { (*batch).effect_count }, 1);
        let effect = unsafe { &*(*batch).effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
        assert_eq!(effect.kind, 27);
        let request =
            unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
        crate::ai_wire::decode_l2_request(request).unwrap()
    }
    fn result(&self, stamp: &L2RequestStamp, word: &str) -> L2Result {
        let raw = L2ProviderResponse {
            words: vec![L2ProviderWord {
                text: word.into(),
                pinyin: "hao".into(),
                evidence: None,
            }],
            associations: vec![],
        };
        raw.validate_locally(stamp, stamp, None, &[], |c, s| {
            self.inner().engine.prove_l2_candidate(c, s).ok()
        })
        .unwrap()
        .as_result()
        .clone()
    }
    fn deliver(&self, result: &L2Result) -> (LxStatus, *const LxAiBatch) {
        let payload = crate::ai_wire::encode_l2_result(result).unwrap();
        let mut identity = self.inner().ai.last_identity();
        identity.generation = result.request.generation;
        identity.request_id = result.request.request_id;
        let result = LxAiResult {
            size: size_of::<LxAiResult>() as u32,
            version: 1,
            identity,
            status: 1,
            kind: 5,
            error_code: 0,
            payload: bytes(&payload),
            proof: bytes(&[]),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        let status = unsafe { lx_host_ai_deliver(self.0, &result, 110, &mut batch) };
        (status, batch)
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        // create_impl bypasses the public ABI live-handle counter.
        unsafe { drop(Box::from_raw(self.0.cast::<LxHostInner>())) };
    }
}
fn bytes(value: &[u8]) -> LxBytes {
    LxBytes {
        ptr: if value.is_empty() {
            ptr::null()
        } else {
            value.as_ptr()
        },
        len: value.len() as u32,
        _pad: 0,
    }
}

#[test]
fn valid_delivery_publishes_owned_overlay_and_selectable_engine_token() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, "浩");
    assert_eq!(result.replacement_candidates.len(), 1);
    let (status, batch) = host.deliver(&result);
    assert_eq!(status, LxStatus::Ok);
    let batch = unsafe { &*batch };
    assert_eq!(batch.effect_count, 1);
    let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    assert_eq!(effect.kind, crate::ai_wire::l2_overlay::L2_OVERLAY_KIND);
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    assert_eq!(view.l1_prefix, vec![0]);
    assert_eq!(view.displaced_l1, vec![1]);
    assert_eq!(view.append_index, 1);
    assert_eq!(view.result.replacement_candidates[0].text, "浩");
    assert_eq!(view.token_ids.len(), 1);
    assert!(
        host.inner()
            .engine
            .preview_l2_candidate(view.token_ids[0])
            .is_ok()
    );
    assert_eq!(host.inner().l2_overlay.as_ref(), Some(&view));
    assert_eq!(
        host.deliver(&result).0,
        LxStatus::StaleResult,
        "callback is consume-once"
    );
    // 重放只丢弃回调，不得撤销已经发布的合法 L2。
    assert_eq!(host.inner().l2_overlay.as_ref(), Some(&view));
    assert!(
        host.inner()
            .engine
            .preview_l2_candidate(view.token_ids[0])
            .is_ok()
    );
}

#[test]
fn stale_highlight_and_capacity_fail_closed_but_l1_remains_publishable() {
    for failure in 0..4 {
        let host = Host::new();
        let stamp = host.prepare();
        let result = host.result(&stamp, "浩");
        match failure {
            0 => {
                host.inner().generation += 1;
            }
            1 => {
                host.inner().highlight = 1;
            }
            2 => {
                host.inner().page_size = 0;
            }
            _ => {
                host.inner().window_start = 2;
            }
        }
        let (status, _) = host.deliver(&result);
        assert_eq!(status, LxStatus::StaleResult, "L2 failure falls back to L1");
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().l2_input.is_none());
        host.inner().page_size = 2;
        host.inner().window_start = 0;
        let frame = host.inner().publish().unwrap();
        assert!(unsafe { (*frame).candidate_count } > 0);
    }
}

#[test]
fn forged_wire_value_cannot_cross_local_validation() {
    let host = Host::new();
    let stamp = host.prepare();
    let mut result = host.result(&stamp, "浩");
    let mut claim = (*result.replacement_candidates[0]).clone();
    claim.text = "猫".into();
    claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
    result.replacement_candidates[0] = format::ValidatedL2Candidate::from_wire(claim).unwrap();
    assert!(
        result.validate_against(&stamp).is_ok(),
        "wire equality is not provenance"
    );
    // The compatibility writer strips proof fields; Engine rejects the forged
    // raw word after local reading validation and the ABI reports stale.
    assert_eq!(host.deliver(&result).0, LxStatus::StaleResult);
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().publish().is_ok());
}

#[test]
fn dispatch_rebuilds_preview_from_local_l1_not_wire_values() {
    let host = Host::new();
    let mut envelope = host.envelope();
    let forged = BoundedLocalCandidate {
        text: "猫".into(),
        normalized_syllables: vec!["mao".into()],
        key_span: envelope.stamp.remaining_key_span,
        source_digest: [7; 32],
    };
    envelope.payload.l1_preview = vec![forged.clone()];
    let provider_pinyin = envelope.payload.normalized_pinyin.clone();
    let expected: Vec<String> = host
        .inner()
        .l2_snapshot()
        .unwrap()
        .candidates()
        .iter()
        .take(format::constants::L1_PREVIEW_MAX_ITEMS)
        .map(|c| c.text().to_owned())
        .collect();
    let request = host.dispatch(envelope);
    assert_eq!(request.payload.normalized_pinyin, provider_pinyin);
    assert_eq!(request.payload.context, None);
    let preview = request.payload.l1_preview;
    assert!(!preview.is_empty());
    assert!(preview.len() <= format::constants::L1_PREVIEW_MAX_ITEMS);
    for local in preview {
        assert_ne!(local, forged);
        assert!(expected.contains(&local.text));
        assert_eq!(local.key_span, request.stamp.remaining_key_span);
        assert_eq!(local.normalized_syllables, vec!["hao"]);
        assert_ne!(local.source_digest, [7; 32]);
        assert_ne!(local.source_digest, [0; 32]);
    }
}

#[test]
fn bounded_batch_failure_discards_registration_and_keeps_l1_batch() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = host.result(&stamp, "浩");
    let identity = host.inner().ai.last_identity();
    let mut effect_identity = crate::ai_host::from_lx_identity(identity);
    effect_identity.session_id = 1;
    effect_identity.generation = 1;
    effect_identity.client_token = 3;
    effect_identity.activation_token = 4;
    effect_identity.input_epoch = 5;
    effect_identity.anchor_revision = 1;
    let effect = ai::TrackBCEffect {
        identity: effect_identity,
        payload: ai::TrackBCEffectPayload::HideContinuation {
            reason: ai::Reason::Stale,
            anchor_revision: 1,
        },
    };
    host.inner()
        .ai
        .batch
        .publish(vec![effect.clone(); ai::TRACK_BC_EFFECT_COUNT], identity)
        .unwrap();
    assert!(host.inner().publish_l2_result(result).is_err());
    assert!(host.inner().l2_input.is_none());
    assert!(host.inner().l2_overlay.is_none());
    let batch = unsafe { &*host.inner().ai.batch.snapshot(identity) };
    assert_eq!(batch.effect_count as usize, ai::TRACK_BC_EFFECT_COUNT);
    assert!(host.inner().publish().is_ok());

    // A later small batch retains owned L1 payloads when a valid overlay is appended.
    let stamp = host.prepare();
    let result = host.result(&stamp, "浩");
    let expected = crate::ai_wire::encode_track_bc_effect(&effect).unwrap();
    host.inner()
        .ai
        .batch
        .publish(vec![effect], identity)
        .unwrap();
    assert!(host.inner().publish_l2_result(result).is_ok());
    let batch = unsafe { &*host.inner().ai.batch.snapshot(identity) };
    assert_eq!(batch.effect_count, 2);
    let first = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    let preserved =
        unsafe { core::slice::from_raw_parts(first.payload.ptr, first.payload.len as usize) };
    assert_eq!(preserved, expected.as_slice());
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());
}

#[test]
fn install_and_publish_errors_discard_all_new_engine_tokens() {
    for fail_install in [true, false] {
        let host = Host::new();
        let stamp = host.prepare();
        let result = host.result(&stamp, "浩");
        let registered = std::cell::RefCell::new(Vec::new());
        let outcome = publish_l2(
            &mut host.inner().engine,
            &result,
            &stamp,
            |ids| {
                registered.replace(ids.to_vec());
                if fail_install {
                    Err(PublicationError::Install)
                } else {
                    Ok(())
                }
            },
            || Err(PublicationError::Publish),
        );
        assert!(outcome.is_err());
        assert!(!registered.borrow().is_empty());
        for token in registered.borrow().iter() {
            assert!(host.inner().engine.preview_l2_candidate(*token).is_err());
        }
        assert!(host.inner().l2_overlay.is_none());
        assert!(host.inner().publish().is_ok());
    }
}

#[test]
fn overlay_codec_rejects_bad_tokens_indices_and_unbounded_or_trailing_data() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(host.deliver(&host.result(&stamp, "浩")).0, LxStatus::Ok);
    let view = host.inner().l2_overlay.clone().unwrap();
    use crate::ai_wire::l2_overlay::{decode_l2_overlay, encode_l2_overlay};
    let encoded = encode_l2_overlay(&view).unwrap();
    assert!(decode_l2_overlay(&encoded[..encoded.len() - 1]).is_err());
    let mut trailing = encoded;
    trailing.extend_from_slice(&[0; 4]);
    assert!(decode_l2_overlay(&trailing).is_err());
    for failure in 0..5 {
        let mut invalid = view.clone();
        match failure {
            0 => invalid.token_ids[0] = 0,
            1 => invalid.token_ids = vec![1, 1, 2],
            2 => invalid.displaced_l1[0] = 9,
            3 => invalid.append_index = 0,
            _ => invalid.l1_prefix = vec![0; ai::MAX_CANDIDATE_ITEMS + 1],
        }
        assert!(encode_l2_overlay(&invalid).is_err());
    }
}

#[test]
fn key_reset_navigation_and_view_changes_revoke_published_tokens() {
    use crate::abi::*;
    for kind in [
        LX_EV_CHAR,
        LX_EV_RESET,
        LX_EV_MOVE_SELECTION,
        LX_EV_MOVE_PAGE,
        0,
    ] {
        let host = Host::new();
        let stamp = host.prepare();
        assert_eq!(host.deliver(&host.result(&stamp, "浩")).0, LxStatus::Ok);
        let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
        let mut frame = ptr::null();
        let status = if kind == 0 {
            let view = LxViewRequest {
                size: size_of::<LxViewRequest>() as u32,
                version: LX_ABI_VERSION,
                expected_generation: host.inner().generation,
                start: 0,
                highlight: 1,
                flags: 0,
                reserved0: 0,
            };
            unsafe { crate::host::lx_host_set_view(host.0, &view, &mut frame) }
        } else {
            let event = LxEvent {
                size: size_of::<LxEvent>() as u32,
                version: LX_ABI_VERSION,
                kind,
                flags: 0,
                now_ms: 800,
                arg0: if kind == LX_EV_CHAR { b'a' as u64 } else { 0 },
                arg1: if kind == LX_EV_MOVE_SELECTION || kind == LX_EV_MOVE_PAGE {
                    1
                } else {
                    0
                },
            };
            unsafe { crate::host::lx_host_process(host.0, &event, &mut frame) }
        };
        assert_eq!(status, LxStatus::Ok);
        assert!(host.inner().l2_overlay.is_none(), "kind={kind}");
        assert!(
            host.inner().engine.preview_l2_candidate(token).is_err(),
            "kind={kind}"
        );
    }
}

#[test]
fn legacy_config_preserves_l2_until_installed_geometry_is_revoked() {
    let host = Host::new();
    let mut identity = host.inner().ai.last_identity();
    identity.session_id = 1;
    identity.generation = host.inner().engine.l2_registration_stamp().generation;
    identity.client_token = 3;
    identity.activation_token = 1;
    identity.input_epoch = 1;
    let activate = ai::TrackBCEvent {
        identity: crate::ai_host::from_lx_identity(identity),
        now_ms: 0,
        flags: 0,
        payload: ai::TrackBCEventPayload::Activate {
            activation_token: identity.activation_token,
            client_token: identity.client_token,
            session_id: identity.session_id,
        },
    };
    activate.validate().unwrap();
    host.inner().ai.runtime.process_track_bc(activate, 0);
    host.inner().ai.set_last_identity(identity);
    let stamp = host.prepare();
    let mut config = ai::L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: ai::L2ProviderMode::Local,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: 0,
        consent_revision: 1,
        cloud_ready: false,
        local_model_identity: None,
    };
    let configure = |config: &ai::L2ConfigV2| {
        let payload = crate::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(
            config.clone(),
        ))
        .unwrap();
        let event = LxAiEvent {
            size: size_of::<LxAiEvent>() as u32,
            version: 1,
            identity,
            kind: 21,
            flags: 0,
            now_ms: 750,
            payload: bytes(&payload),
            reserved0: 0,
            reserved1: 0,
        };
        let mut batch = ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_process(host.0, &event, &mut batch) },
            LxStatus::Ok
        );
        assert_eq!(host.inner().ai.runtime.track_b_v2_config(), Some(config));
    };
    configure(&config);
    assert_eq!(
        host.inner().l2_input.as_ref().unwrap().input.request(),
        &stamp
    );
    assert_eq!(host.deliver(&host.result(&stamp, "浩")).0, LxStatus::Ok);
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    config.config_revision += 1;
    config.continuation_enabled = true;
    configure(&config);
    assert!(host.inner().l2_overlay.is_some());
    assert!(host.inner().engine.preview_l2_candidate(token).is_ok());

    // A real installed-view revocation still takes the shared geometry invalidation path.
    let total = host
        .inner()
        .cached_candidate_snapshot
        .as_ref()
        .unwrap()
        .len();
    host.inner()
        .install_display_order((0..total as u32).collect())
        .unwrap();
    config.config_revision += 1;
    configure(&config);
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().engine.preview_l2_candidate(token).is_err());
}

#[test]
fn normal_candidate_invalidation_discards_published_overlay_tokens() {
    let host = Host::new();
    let stamp = host.prepare();
    assert_eq!(host.deliver(&host.result(&stamp, "浩")).0, LxStatus::Ok);
    let token = host.inner().l2_overlay.as_ref().unwrap().token_ids[0];
    host.inner().invalidate_candidates();
    assert!(host.inner().l2_overlay.is_none());
    assert!(host.inner().engine.preview_l2_candidate(token).is_err());
}
