#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiError, AiRuntime, DeliveryOutcome, DropReason, FailureCode, FinalOrigin, FinalText,
    Generation, Intent, IntentKind, LanguageModelProvider, MockProvider, PrivacyContext,
    ProviderCapabilities, ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus,
    ProviderUsage, RequestId, RequestPrivacy, SchedulerConfig, SchedulerEffect, Source, Track,
    VoiceOutcome,
};

fn text_entry(source: Source, text: &str) -> Intent {
    Intent::TextEntry {
        source,
        text: text.to_owned(),
    }
}

fn rewrite(source: Source, text: &str) -> Intent {
    Intent::Rewrite {
        source,
        text: text.to_owned(),
    }
}

fn issue(runtime: &mut AiRuntime, intent: Intent, generation: u64, now_ms: u64) -> ProviderRequest {
    let scheduled = runtime.dispatch_at(intent, Generation::new(generation), now_ms);
    let (request_generation, deadline_ms) = scheduled
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("dispatch should schedule a wake");

    runtime
        .timer_fired(request_generation, deadline_ms)
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("timer should issue a provider request")
}

/// Extracts (generation, deadline_ms) from a WakeAt effect.
fn wake(effects: &[SchedulerEffect]) -> (Generation, u64) {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("effects must contain WakeAt")
}

/// Extracts the ProviderRequest from a timer_fired result.
fn request(effects: &[SchedulerEffect]) -> &ProviderRequest {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(req) => Some(req),
            _ => None,
        })
        .expect("effects must contain ProviderRequest")
}

fn success(request: &ProviderRequest, output: &str) -> ProviderResult {
    ProviderResult::new(
        request.request_id(),
        request.generation(),
        request.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text(output.to_owned())),
        ProviderUsage::default(),
    )
}

#[test]
fn unknown_duplicate_and_cancelled_requests_are_distinguished() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let unknown = ProviderResult::new(
        RequestId::new(999),
        Generation::new(1),
        Track::B,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("未知".to_owned())),
        ProviderUsage::default(),
    );
    assert_eq!(
        runtime.deliver(unknown).unwrap_err(),
        AiError::ProviderRequestNotFound { request_id: 999 }
    );

    let request = issue(
        &mut runtime,
        text_entry(Source::Clipboard, "今天"),
        1,
        1_000,
    );
    runtime.deliver(success(&request, "下雨")).unwrap();
    // D8: completed record removed; dup deliver → NotFound
    assert_eq!(
        runtime.deliver(success(&request, "重复")).unwrap_err(),
        AiError::ProviderRequestNotFound {
            request_id: request.request_id().get(),
        }
    );

    let cancelled = issue(
        &mut runtime,
        text_entry(Source::Clipboard, "旧输入"),
        2,
        2_000,
    );
    runtime.dispatch_at(text_entry(Source::Keyboard, " "), Generation::new(3), 2_100);
    // D8: Cancel effect removes record synchronously; cancelled request → NotFound
    assert_eq!(
        runtime
            .deliver(success(&cancelled, "不应出现"))
            .unwrap_err(),
        AiError::ProviderRequestNotFound {
            request_id: cancelled.request_id().get(),
        }
    );
}

#[test]
fn generation_must_match_before_visible_state_changes() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(
        &mut runtime,
        text_entry(Source::Clipboard, "天气"),
        10,
        3_000,
    );

    let wrong_generation = ProviderResult::new(
        request.request_id(),
        Generation::new(request.generation().get() + 1),
        request.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("错误 generation".to_owned())),
        ProviderUsage::default(),
    );
    // D8: generation mismatch → Ok(Dropped(StaleGeneration))，零副作用
    let delivery = runtime.deliver(wrong_generation).unwrap();
    assert!(
        matches!(
            delivery.outcome,
            DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleGeneration))
        ),
        "got {:?}",
        delivery.outcome
    );
    assert!(
        delivery.effects.is_empty(),
        "StaleGeneration must have no effects"
    );
    assert!(runtime.continuation().is_none());

    // An older generation on the same registry record is also a structured
    // drop. The record and scheduler slot must remain available.
    let old_generation = ProviderResult::new(
        request.request_id(),
        Generation::new(request.generation().get().saturating_sub(1)),
        request.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("旧 generation".to_owned())),
        ProviderUsage::default(),
    );
    let stale = runtime
        .deliver(old_generation)
        .expect("old generation must be dropped");
    assert!(matches!(
        stale.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleGeneration))
    ));
    assert!(stale.effects.is_empty());

    let delivery = runtime.deliver(success(&request, "今天有雨")).unwrap();
    let continuation = runtime
        .continuation()
        .expect("matching result should expose a continuation");
    assert_eq!(continuation.generation, request.generation());
    assert_eq!(continuation.text, "今天有雨");
    assert_eq!(continuation.source, Source::Clipboard);
    assert!(continuation.visible);
    assert_eq!(
        delivery.effects,
        vec![SchedulerEffect::Continuation(continuation.clone())]
    );
}

#[test]
fn voice_track_b_delivery_survives_later_voice_generation_change() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(
        &mut runtime,
        text_entry(Source::Clipboard, "语音预览"),
        7,
        1_000,
    );

    runtime.apply_voice(ai::VoiceInput::new(
        ai::SessionId::new(7),
        ai::Sequence::new(1),
        2_000,
        ai::VoicePayload::Start,
    ));

    let delivery = runtime
        .deliver(success(&request, "语音结果"))
        .expect("matching registry record must accept result");
    assert!(matches!(
        delivery.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Applied)
    ));
    assert_eq!(
        runtime.continuation().expect("voice Track B output").text,
        "语音结果"
    );
}

#[test]
fn continuation_is_independent_output_and_space_never_accepts_it() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(
        &mut runtime,
        text_entry(Source::Clipboard, "今天"),
        20,
        4_000,
    );
    let delivery = runtime.deliver(success(&request, "去公园吧")).unwrap();

    assert!(matches!(
        delivery.effects.as_slice(),
        [SchedulerEffect::Continuation(continuation)]
            if continuation.visible && continuation.text == "去公园吧"
    ));
    assert!(
        !delivery
            .effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::FinalReady { .. }))
    );

    let space = runtime.dispatch_at(
        text_entry(Source::Keyboard, " "),
        Generation::new(21),
        4_100,
    );
    assert!(
        !space
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::FinalReady { .. }))
    );
    let hidden = runtime
        .continuation()
        .expect("hidden continuation remains an independent UI object");
    assert_eq!(hidden.text, "去公园吧");
    assert!(!hidden.visible);
    assert!(space.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::Continuation(continuation)
            if !continuation.visible && continuation.text == "去公园吧"
    )));
}

#[test]
fn provider_failure_keeps_the_original_explicit_final() {
    // Rewrite with allow_cloud=true → Track C CloudProcessing → actual provider request issued
    let ctx = PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: false,
    };
    let mut runtime = AiRuntime::new(SchedulerConfig::default()).with_privacy_context(ctx);
    let request = issue(
        &mut runtime,
        rewrite(Source::Keyboard, "未经精炼的原始 final"),
        30,
        5_000,
    );
    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            ProviderStatus::Failed(FailureCode::new("model_error")),
            None,
            ProviderUsage::default(),
        ))
        .unwrap();

    assert_eq!(
        delivery.effects,
        vec![SchedulerEffect::FinalReady {
            generation: request.generation(),
            final_text: FinalText {
                text: "未经精炼的原始 final".to_owned(),
                origin: FinalOrigin::RefineFallback,
            },
        }]
    );
    assert!(runtime.continuation().is_none());
}

#[test]
fn requests_carry_intent_kind_and_privacy() {
    let cloud = PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    };
    let mut runtime = AiRuntime::default().with_privacy_context(cloud);
    let request = issue(&mut runtime, rewrite(Source::Voice, "回 13800000000"), 1, 0);
    assert_eq!(request.track(), Track::C);
    assert_eq!(request.source(), Source::Voice);
    assert_eq!(request.intent(), Some(IntentKind::Rewrite));
    assert_eq!(request.privacy(), RequestPrivacy::CloudAllowed);
    assert!(!request.input().unwrap().contains("13800000000"));

    let mut local = AiRuntime::default();
    let request = issue(&mut local, text_entry(Source::Clipboard, "剪贴"), 1, 0);
    assert_eq!(
        (request.track(), request.intent().unwrap()),
        (Track::B, IntentKind::TextEntry)
    );
    assert_eq!(request.privacy(), RequestPrivacy::LocalOnly);
    assert_eq!(request.input(), Some("剪贴"));
}

#[test]
fn result_with_wrong_track_cannot_change_state() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    let wrong = ProviderResult::new(
        request.request_id(),
        request.generation(),
        Track::B,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("改写".into())),
        ProviderUsage::default(),
    );
    assert_eq!(
        runtime.deliver(wrong).unwrap_err(),
        AiError::ProviderResultStale {
            request_id: request.request_id().get(),
        }
    );
    // Registry, continuation, and final are all unchanged after the stale result.
    assert!(runtime.continuation().is_none());
    let right = ProviderResult::new(
        request.request_id(),
        request.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("改写".into())),
        ProviderUsage::default(),
    );
    assert!(runtime.deliver(right).is_ok());
}

#[test]
fn mock_provider_echoes_identity_and_structured_status() {
    let mut runtime = AiRuntime::default();
    let request = issue(&mut runtime, rewrite(Source::Keyboard, "abc"), 1, 0);
    let caps = ProviderCapabilities::new(false, true);
    let mut mock = MockProvider::new(caps, ProviderOutput::Text("echo".into()));
    let result = mock.process(&request);
    assert_eq!(
        (result.request_id(), result.generation(), result.track()),
        (request.request_id(), request.generation(), Track::C)
    );
    assert_eq!(result.status(), &ProviderStatus::Succeeded);
    assert_eq!(result.output(), Some(&ProviderOutput::Text("echo".into())));
    assert_eq!(result.usage().input_units, 3);
    assert_eq!(result.usage().output_units, 0);
    // Capabilities are preserved on the mock after processing.
    assert_eq!(mock.capabilities(), ProviderCapabilities::new(false, true));
}

// ─── Task 9: RequestRegistry + Delivery ───────────────────────────────────

#[test]
fn deliver_reclaims_request_record_on_completion() {
    let mut runtime = AiRuntime::default();
    let req = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    let result = ProviderResult::new(
        req.request_id(),
        req.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("改写后".into())),
        ProviderUsage::default(),
    );
    let delivery = runtime.deliver(result).expect("must succeed");
    assert!(matches!(
        delivery.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Applied)
    ));
    // 同一 request_id 再次 deliver → ProviderRequestNotFound
    let dup = ProviderResult::new(
        req.request_id(),
        req.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("二次".into())),
        ProviderUsage::default(),
    );
    assert!(matches!(
        runtime.deliver(dup),
        Err(AiError::ProviderRequestNotFound { request_id: _ })
    ));
}

#[test]
fn deliver_stale_generation_returns_dropped_not_err() {
    let mut runtime = AiRuntime::default();
    let req = issue(&mut runtime, rewrite(Source::Keyboard, "原文"), 1, 0);
    // generation 不匹配
    let result = ProviderResult::new(
        req.request_id(),
        Generation::new(req.generation().get() + 5),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("新".into())),
        ProviderUsage::default(),
    );
    let delivery = runtime
        .deliver(result)
        .expect("stale gen must return Ok(Dropped)");
    assert!(
        matches!(
            delivery.outcome,
            DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleGeneration))
        ),
        "got {:?}",
        delivery.outcome
    );
}

#[test]
fn registry_rejects_insertion_beyond_track_capacity() {
    // MAX_TRACK_C_PENDING = 1；第二条 Track C 替换 slot，前一条被 Cancel
    let mut runtime = AiRuntime::default();
    let e1 = runtime.dispatch_at(rewrite(Source::Keyboard, "第一"), Generation::new(1), 0);
    let (g1, d1) = wake(&e1);
    let req1 = request(&runtime.timer_fired(g1, d1)).clone();
    // dispatch_at(第二) 触发 Cancel effect，record_effects 处理后移除 req1
    let e2 = runtime.dispatch_at(rewrite(Source::Keyboard, "第二"), Generation::new(2), 50);
    assert!(
        e2.iter()
            .any(|e| matches!(e, SchedulerEffect::Cancel { .. }))
    );
    // 以被取消的 req1 deliver → ProviderRequestNotFound（已由 Cancel effect 回收）
    let r1 = ProviderResult::new(
        req1.request_id(),
        req1.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("x".into())),
        ProviderUsage::default(),
    );
    assert!(matches!(
        runtime.deliver(r1),
        Err(AiError::ProviderRequestNotFound { request_id: _ })
    ));
}

#[test]
fn request_identity_reclaims_registry_and_slot_on_success_failure_timeout_and_cancel() {
    // Track B capacity = 1：Succeeded / Failed / TimedOut / Cancel 各回收后，新请求可重新进入 slot
    for (label, status, output) in [
        (
            "succeeded",
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("out".into())),
        ),
        (
            "failed",
            ProviderStatus::Failed(FailureCode::new("err")),
            None,
        ),
        ("timed_out", ProviderStatus::TimedOut, None),
    ] {
        let mut runtime = AiRuntime::default();
        let req = issue(&mut runtime, text_entry(Source::Clipboard, "in"), 1, 0);
        let delivery = runtime
            .deliver(ProviderResult::new(
                req.request_id(),
                req.generation(),
                Track::B,
                status,
                output,
                ProviderUsage::default(),
            ))
            .expect("ok");
        match label {
            "succeeded" => assert!(matches!(
                delivery.outcome,
                DeliveryOutcome::Voice(VoiceOutcome::Applied)
            )),
            "failed" => assert!(matches!(
                delivery.outcome,
                DeliveryOutcome::Voice(VoiceOutcome::ProviderFailed)
            )),
            "timed_out" => assert!(matches!(
                delivery.outcome,
                DeliveryOutcome::Voice(VoiceOutcome::ProviderTimedOut)
            )),
            _ => unreachable!(),
        }
        // 同一 request_id 再次 deliver → NotFound（record 已由 deliver 回收，无 active session）
        let dup = ProviderResult::new(
            req.request_id(),
            req.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("dup".into())),
            ProviderUsage::default(),
        );
        assert!(
            matches!(
                runtime.deliver(dup),
                Err(AiError::ProviderRequestNotFound { request_id: _ })
            ),
            "{label}: dup deliver must be NotFound"
        );
        // 同 track 新请求可重新进入 slot
        let req2 = issue(&mut runtime, text_entry(Source::Clipboard, "new"), 2, 200);
        let dup2 = ProviderResult::new(
            req2.request_id(),
            req2.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("ok".into())),
            ProviderUsage::default(),
        );
        assert!(
            runtime.deliver(dup2).is_ok(),
            "{label}: new request in same slot must succeed"
        );
    }

    // Cancel 路径：Keyboard TextEntry → TrackA invalidate_all 清除 B，session 被清空，
    // record 被 Cancel effect 移除，再次 deliver → NotFound（无 active session）
    let mut runtime = AiRuntime::default();
    let req = issue(&mut runtime, text_entry(Source::Clipboard, "in"), 1, 0);
    runtime.dispatch_at(text_entry(Source::Keyboard, " "), Generation::new(2), 100);
    let dup = ProviderResult::new(
        req.request_id(),
        req.generation(),
        Track::B,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("x".into())),
        ProviderUsage::default(),
    );
    assert!(matches!(
        runtime.deliver(dup),
        Err(AiError::ProviderRequestNotFound { request_id: _ })
    ));
    let req2 = issue(&mut runtime, text_entry(Source::Clipboard, "new"), 3, 300);
    let dup2 = ProviderResult::new(
        req2.request_id(),
        req2.generation(),
        Track::B,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("ok".into())),
        ProviderUsage::default(),
    );
    assert!(runtime.deliver(dup2).is_ok());
}

#[test]
fn reclaiming_old_request_identity_preserves_replacement_slot() {
    // 旧 request 迟到终态不得清除 request_id 不同的替代 slot
    let mut runtime = AiRuntime::default();
    // 第一条 Track C
    let e1 = runtime.dispatch_at(rewrite(Source::Keyboard, "旧"), Generation::new(1), 0);
    let (g1, d1) = wake(&e1);
    runtime.timer_fired(g1, d1); // issues req1
    // dispatch_at 替换 req1：Cancel effect 处理后 registry 移除 req1
    let e2 = runtime.dispatch_at(rewrite(Source::Keyboard, "新"), Generation::new(2), 50);
    let (g2, d2) = wake(&e2);
    runtime.timer_fired(g2, d2); // issues req2, req1 already cancelled
    let req2 = runtime
        .active_requests()
        .find(|r| r.track() == Track::C)
        .expect("req2 must be in registry")
        .clone();
    // An older generation on the replacement identity is a structured drop;
    // it must not clear the replacement slot.
    let old = ProviderResult::new(
        req2.request_id(),
        Generation::new(req2.generation().get().saturating_sub(1)),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("旧结果".into())),
        ProviderUsage::default(),
    );
    let stale = runtime
        .deliver(old)
        .expect("old generation must be dropped");
    assert!(matches!(
        stale.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleGeneration))
    ));

    // req2 remains deliverable after the stale result.
    let new_result = ProviderResult::new(
        req2.request_id(),
        req2.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("新结果".into())),
        ProviderUsage::default(),
    );
    let delivery = runtime
        .deliver(new_result)
        .expect("req2 must still be deliverable");
    assert!(matches!(
        delivery.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Applied)
    ));
}

#[test]
fn track_c_completion_allows_track_b_to_schedule() {
    // Track C 发出并完成后，TextEntry Track B dispatch 必须再次产出 WakeAt
    let mut runtime = AiRuntime::default();
    // 发出第一条 Track C
    let e_c1 = runtime.dispatch_at(rewrite(Source::Keyboard, "C请求"), Generation::new(1), 0);
    let (g_c1, d_c1) = wake(&e_c1);
    runtime
        .timer_fired(g_c1, d_c1)
        .into_iter()
        .find_map(|e| match e {
            SchedulerEffect::ProviderRequest(req) => Some(req),
            _ => None,
        })
        .expect("first timer_fired must issue req_c1");

    // 第二条 Track C 替换第一条（dispatch_at 处理 Cancel effect 并移除 req_c1）
    let e_c2 = runtime.dispatch_at(rewrite(Source::Keyboard, "C请求2"), Generation::new(2), 50);
    let (g_c2, d_c2) = wake(&e_c2);
    let req_c2 = runtime
        .timer_fired(g_c2, d_c2)
        .into_iter()
        .find_map(|e| match e {
            SchedulerEffect::ProviderRequest(req) => Some(req),
            _ => None,
        })
        .expect("second timer_fired must issue req_c2");

    // The replacement remains active; an older generation on its identity is
    // a structured stale drop rather than NotFound.
    let r1 = ProviderResult::new(
        req_c2.request_id(),
        Generation::new(req_c2.generation().get().saturating_sub(1)),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("旧结果".into())),
        ProviderUsage::default(),
    );
    assert!(matches!(
        runtime
            .deliver(r1)
            .expect("old generation must be dropped")
            .outcome,
        DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleGeneration))
    ));

    // Track C completion
    runtime
        .deliver(ProviderResult::new(
            req_c2.request_id(),
            req_c2.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("C完成".into())),
            ProviderUsage::default(),
        ))
        .expect("C deliver must succeed");

    // 现在 Track B 可以调度
    let e_b = runtime.dispatch_at(
        text_entry(Source::Clipboard, "B请求"),
        Generation::new(3),
        200,
    );
    assert!(
        e_b.iter()
            .any(|e| matches!(e, SchedulerEffect::WakeAt { .. })),
        "Track B must be schedulable after Track C completion"
    );
    let (g_b, d_b) = wake(&e_b);
    let fired_b = runtime.timer_fired(g_b, d_b);
    let req_b = request(&fired_b);
    assert_eq!(req_b.track(), Track::B);
}

#[test]
fn track_b_failed_is_structured_delivery_outcome() {
    let mut runtime = AiRuntime::default();
    let req = issue(&mut runtime, text_entry(Source::Clipboard, "in"), 1, 0);
    let delivery = runtime
        .deliver(ProviderResult::new(
            req.request_id(),
            req.generation(),
            Track::B,
            ProviderStatus::Failed(FailureCode::new("model_err")),
            None,
            ProviderUsage::default(),
        ))
        .expect("deliver must succeed");
    assert!(
        matches!(
            delivery.outcome,
            DeliveryOutcome::Voice(VoiceOutcome::ProviderFailed)
        ),
        "got {:?}",
        delivery.outcome
    );
    assert!(
        delivery.effects.is_empty(),
        "Failed Track B must have no effects"
    );
}

#[test]
fn track_b_timed_out_is_structured_delivery_outcome() {
    let mut runtime = AiRuntime::default();
    let req = issue(&mut runtime, text_entry(Source::Clipboard, "in"), 1, 0);
    let delivery = runtime
        .deliver(ProviderResult::new(
            req.request_id(),
            req.generation(),
            Track::B,
            ProviderStatus::TimedOut,
            None,
            ProviderUsage::default(),
        ))
        .expect("deliver must succeed");
    assert!(
        matches!(
            delivery.outcome,
            DeliveryOutcome::Voice(VoiceOutcome::ProviderTimedOut)
        ),
        "got {:?}",
        delivery.outcome
    );
    assert!(
        delivery.effects.is_empty(),
        "TimedOut Track B must have no effects"
    );
}
