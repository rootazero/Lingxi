#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiError, AiRuntime, Generation, Intent, LanguageModelProvider, MockProvider,
    ProviderCapabilities, ProviderRequest, ProviderResult, RequestId, SchedulerConfig,
    SchedulerEffect, Source, Track,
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

fn success(request: &ProviderRequest, output: &str) -> ProviderResult {
    ProviderResult::new(
        request.request_id(),
        request.generation(),
        Ok(output.to_owned()),
    )
}

#[test]
fn unknown_duplicate_and_cancelled_requests_are_distinguished() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let unknown = ProviderResult::new(
        RequestId::new(999),
        Generation::new(1),
        Ok("未知".to_owned()),
    );
    assert_eq!(
        runtime.deliver(unknown).unwrap_err(),
        AiError::ProviderRequestNotFound { request_id: 999 }
    );

    let request = issue(&mut runtime, text_entry(Source::Voice, "今天"), 1, 1_000);
    runtime.deliver(success(&request, "下雨")).unwrap();
    assert_eq!(
        runtime.deliver(success(&request, "重复")).unwrap_err(),
        AiError::ProviderResultStale {
            request_id: request.request_id().get(),
        }
    );

    let cancelled = issue(&mut runtime, text_entry(Source::Voice, "旧输入"), 2, 2_000);
    runtime.dispatch_at(text_entry(Source::Keyboard, " "), Generation::new(3), 2_100);
    assert_eq!(
        runtime
            .deliver(success(&cancelled, "不应出现"))
            .unwrap_err(),
        AiError::ProviderResultStale {
            request_id: cancelled.request_id().get(),
        }
    );
}

#[test]
fn generation_must_match_before_visible_state_changes() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(&mut runtime, text_entry(Source::Voice, "天气"), 10, 3_000);

    let wrong_generation = ProviderResult::new(
        request.request_id(),
        Generation::new(request.generation().get() + 1),
        Ok("错误 generation".to_owned()),
    );
    assert_eq!(
        runtime.deliver(wrong_generation).unwrap_err(),
        AiError::ProviderResultStale {
            request_id: request.request_id().get(),
        }
    );
    assert!(runtime.continuation().is_none());

    let effects = runtime.deliver(success(&request, "今天有雨")).unwrap();
    let continuation = runtime
        .continuation()
        .expect("matching result should expose a continuation");
    assert_eq!(continuation.generation, request.generation());
    assert_eq!(continuation.text, "今天有雨");
    assert_eq!(continuation.source, Source::Voice);
    assert!(continuation.visible);
    assert_eq!(
        effects,
        vec![SchedulerEffect::Continuation(continuation.clone())]
    );
}

#[test]
fn continuation_is_independent_output_and_space_never_accepts_it() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(&mut runtime, text_entry(Source::Voice, "今天"), 20, 4_000);
    let delivered = runtime.deliver(success(&request, "去公园吧")).unwrap();

    assert!(matches!(
        delivered.as_slice(),
        [SchedulerEffect::Continuation(continuation)]
            if continuation.visible && continuation.text == "去公园吧"
    ));
    assert!(
        !delivered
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
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue(
        &mut runtime,
        rewrite(Source::Voice, "未经精炼的原始 final"),
        30,
        5_000,
    );
    let provider_error = AiError::ProviderFailed {
        provider: "language_model",
        code: "model_unavailable".to_owned(),
    };

    let effects = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Err(provider_error),
        ))
        .unwrap();

    assert_eq!(
        effects,
        vec![SchedulerEffect::FinalReady {
            generation: request.generation(),
            text: "未经精炼的原始 final".to_owned(),
        }]
    );
    assert!(runtime.continuation().is_none());
}

#[test]
fn provider_request_and_result_keep_generation_and_request_id() {
    let request = ProviderRequest::new(
        RequestId::new(100),
        Generation::new(11),
        Track::B,
        Source::Voice,
        "候选重排".to_owned(),
    );

    assert_eq!(request.request_id(), RequestId::new(100));
    assert_eq!(request.generation(), Generation::new(11));
    assert_eq!(request.track(), Track::B);
    assert_eq!(request.source(), Source::Voice);
    assert_eq!(request.input(), "候选重排");

    let result = ProviderResult::new(
        request.request_id(),
        request.generation(),
        Ok("结果".to_owned()),
    );

    assert_eq!(result.request_id(), request.request_id());
    assert_eq!(result.generation(), request.generation());
    assert_eq!(result.output().unwrap(), "结果");
}

#[test]
fn mock_provider_exposes_synchronous_structured_seam() {
    let capabilities = ProviderCapabilities::new(true, true);
    let request = ProviderRequest::new(
        RequestId::new(7),
        Generation::new(8),
        Track::B,
        Source::Clipboard,
        "输入".to_owned(),
    );
    let mut provider = MockProvider::new(capabilities, Ok("输出".to_owned()));

    assert!(LanguageModelProvider::capabilities(&provider).supports(Track::B));
    let language_result = LanguageModelProvider::process(&mut provider, &request);
    assert_eq!(language_result.output().unwrap(), "输出");
}
