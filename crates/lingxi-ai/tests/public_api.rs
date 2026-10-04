//! Root-only public API smoke tests.
//!
//! 用例只走 `lingxi_ai::...` 根路径，不依赖任何私有模块路径；目的是验证：
//!
//! 1. 宿主实际需要的全部根导出确实存在（重新 export 未漏）。
//! 2. 关键构造器、访问器与状态机入口方法签名可用。
//! 3. 几条核心契约确实由本 crate 强制（键盘 Track A 不产生 AI effect、
//!    旧 generation 被静默丢弃、PrivacyPolicy 在 `AiRuntime` 入口处必经）。
//!
//! 这些不是属性测试，也不是私有模块的负面覆盖——只是宿主上线前的最低
//! 编译/契约门禁，避免"重新 export 漏掉某个类型"导致下游宿主无法升级。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiError, AiRuntime, AppliedEdit, Continuation, Cursor, EditTransaction, Generation, Intent,
    LanguageModelProvider, MockProvider, PendingTransaction, PrivacyContext, PrivacyPolicy,
    ProviderCapabilities, ProviderKind, ProviderRequest, ProviderResult, RejectReason, RequestId,
    RouteDecision, Scheduler, SchedulerConfig, SchedulerEffect, Sequence, SessionId, SessionOutput,
    SessionState, Source, SpeechProvider, TargetSnapshot, Track, TransactionId, VoiceEvent,
    VoicePhase, sanitize_for_cloud,
};

// --- 标识类型 -----------------------------------------------------------

#[test]
fn identifier_types_round_trip_through_new_and_get() {
    assert_eq!(Generation::new(7).get(), 7);
    assert_eq!(SessionId::new(11).get(), 11);
    assert_eq!(Sequence::new(13).get(), 13);
    assert_eq!(RequestId::new(17).get(), 17);
    assert_eq!(TransactionId::new(19).get(), 19);
}

// --- 枚举与纯数据 -------------------------------------------------------

#[test]
fn source_track_and_provider_kind_expose_expected_variants() {
    let sources = [Source::Keyboard, Source::Voice, Source::Clipboard];
    assert_eq!(sources.len(), 3);

    assert_eq!(Track::B, Track::B);
    assert_eq!(Track::C, Track::C);
    assert_ne!(Track::B, Track::C);

    assert_eq!(ProviderKind::LanguageModel.name(), "language_model");
    assert_eq!(ProviderKind::Speech.name(), "speech");
}

// --- Intent 三源构造在根路径可用 ---------------------------------------

#[test]
fn intent_three_source_variants_construct_at_root() {
    let _text_entry = Intent::TextEntry {
        source: Source::Keyboard,
        text: "候选上屏".to_owned(),
    };
    let _rewrite = Intent::Rewrite {
        source: Source::Voice,
        text: "请润色这句话".to_owned(),
    };
    let _action = Intent::Action {
        source: Source::Clipboard,
        command: "/reply".to_owned(),
    };
}

// --- VoiceEvent → SessionState → SessionOutput ---------------------------

#[test]
fn voice_event_round_trips_through_session_state() {
    let mut state = SessionState::new();
    let started = state
        .apply_voice(
            VoiceEvent::new(
                SessionId::new(1),
                Sequence::new(1),
                VoicePhase::Started,
                None,
                10,
            )
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(started, SessionOutput::Noop { .. }));

    let preview = state
        .apply_voice(
            VoiceEvent::new(
                SessionId::new(1),
                Sequence::new(2),
                VoicePhase::Partial,
                Some("今".to_owned()),
                20,
            )
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(preview, SessionOutput::PreviewChanged { .. }));

    let final_output = state
        .apply_voice(
            VoiceEvent::new(
                SessionId::new(1),
                Sequence::new(3),
                VoicePhase::Final,
                Some("今天".to_owned()),
                30,
            )
            .unwrap(),
        )
        .unwrap();
    match final_output {
        SessionOutput::FinalReady { text, .. } => assert_eq!(text, "今天"),
        other => panic!("expected FinalReady, got {other:?}"),
    }
}

#[test]
fn voice_event_rejects_text_required_phase_without_text() {
    let error = VoiceEvent::new(
        SessionId::new(2),
        Sequence::new(1),
        VoicePhase::Partial,
        None,
        5,
    )
    .expect_err("partial phase must require text");
    assert_eq!(error.code(), "voice_event_missing_text");
}

// --- ProviderRequest / ProviderResult -----------------------------------

#[test]
fn provider_request_and_result_carry_generation_and_track() {
    let request = ProviderRequest::new(
        RequestId::new(100),
        Generation::new(2),
        Track::B,
        ProviderKind::LanguageModel,
        Source::Voice,
        "input".to_owned(),
    );
    let result = ProviderResult::new(
        request.request_id(),
        request.generation(),
        request.provider_kind(),
        Ok("output".to_owned()),
    );
    assert_eq!(result.request_id(), request.request_id());
    assert_eq!(result.generation(), request.generation());
    assert_eq!(result.provider_kind(), ProviderKind::LanguageModel);
    assert_eq!(result.output().unwrap(), "output");
}

// --- MockProvider：仅测试 seam，两个 trait 都实现 -------------------------

#[test]
fn mock_provider_satisfies_both_provider_traits() {
    let capabilities = ProviderCapabilities::new(true, true);
    let mut mock = MockProvider::new(capabilities, Ok("mock-output".to_owned()));

    fn accepts_lm(_: &dyn LanguageModelProvider) {}
    fn accepts_speech(_: &dyn SpeechProvider) {}

    // 同一个值同时实现两个 trait，证明 trait 边界在根路径上可见。
    accepts_lm(&mock);
    accepts_speech(&mock);

    let request = ProviderRequest::new(
        RequestId::new(1),
        Generation::new(1),
        Track::B,
        ProviderKind::LanguageModel,
        Source::Voice,
        "x".to_owned(),
    );
    // UFCS 形式调用 process，避免 trait 方法歧义。
    let lm_result = <MockProvider as LanguageModelProvider>::process(&mut mock, &request);
    let speech_result = <MockProvider as SpeechProvider>::process(&mut mock, &request);
    assert_eq!(lm_result.output().unwrap(), "mock-output");
    assert_eq!(speech_result.output().unwrap(), "mock-output");
    assert!(capabilities.supports(Track::B));
    assert!(capabilities.supports(Track::C));
}

// --- Continuation：与候选生命周期隔离 ----------------------------------

#[test]
fn continuation_is_visible_at_root_and_holds_generation() {
    let continuation = Continuation::new(Generation::new(3), "续写文本".to_owned(), Source::Voice);
    assert_eq!(continuation.generation, Generation::new(3));
    assert_eq!(continuation.text, "续写文本");
    assert_eq!(continuation.source, Source::Voice);
    assert!(continuation.visible);
}

// --- PrivacyPolicy 与 sanitize_for_cloud --------------------------------

#[test]
fn privacy_policy_local_only_routes_rewrite_to_local_processing() {
    let context = PrivacyContext::local_only();
    let intent = Intent::Rewrite {
        source: Source::Keyboard,
        text: "原文".to_owned(),
    };
    let decision = PrivacyPolicy::route(&context, &intent);
    assert!(matches!(decision, RouteDecision::LocalProcessing { .. }));
    assert!(decision.allows_ai());
    assert!(!decision.allows_cloud());
}

#[test]
fn privacy_policy_secure_input_blocks_cloud_rewrite() {
    let context = PrivacyContext {
        allow_cloud: true,
        secure_input: true,
        full_access: true,
    };
    let intent = Intent::Rewrite {
        source: Source::Voice,
        text: "secret".to_owned(),
    };
    let decision = PrivacyPolicy::route(&context, &intent);
    assert!(matches!(
        decision,
        RouteDecision::Rejected {
            reason: RejectReason::SecureInputForbidsCloud,
        }
    ));
}

#[test]
fn sanitize_for_cloud_redacts_cn_phone_at_root() {
    assert_eq!(sanitize_for_cloud("电话 13800138000"), "电话 [REDACTED]");
    // 同步覆盖 PrivacyPolicy 的 wrapper，确认两个入口等价。
    assert_eq!(
        PrivacyPolicy::sanitize_for_cloud("ID 11010519491231002X"),
        "ID [REDACTED]",
    );
}

// --- Scheduler / AiRuntime：纯状态机入口 -------------------------------

#[test]
fn scheduler_defaults_and_runtime_wire_privacy_context() {
    let config = SchedulerConfig::default();
    let scheduler = Scheduler::new(config);
    // Scheduler 初始 generation = 0；本 crate 不在构造时读时钟。
    assert_eq!(scheduler.current_generation(), Generation::new(0));
    // 默认 debounce 与并发上限必须经配置可读，便于宿主调试。
    assert!(config.track_b_debounce_ms() > 0);
    assert!(config.track_c_debounce_ms() > 0);
    assert!(config.track_c_max_in_flight() > 0);

    let runtime = AiRuntime::default().with_privacy_context(PrivacyContext::local_only());
    assert!(!runtime.privacy_context().allow_cloud);
    assert_eq!(runtime.current_generation(), Generation::new(0));
}

#[test]
fn runtime_rejects_keyboard_text_entry_without_ai_effect() {
    // 键盘 TextEntry 走 Track A，本 crate 不生成 AI effect。
    let mut runtime = AiRuntime::default();
    let effects = runtime.dispatch_at(
        Intent::TextEntry {
            source: Source::Keyboard,
            text: "ping".to_owned(),
        },
        Generation::new(1),
        1,
    );
    assert!(
        effects
            .iter()
            .all(|effect| matches!(effect, SchedulerEffect::Noop { .. })),
        "Track A keyboard text must produce no AI effect, got {effects:?}"
    );
}

#[test]
fn runtime_rejects_secure_input_cloud_rewrite_without_ai_effect() {
    // 走 AiRuntime::dispatch_at 入口：secure_input + cloud-capable + Rewrite
    // 必须被 PrivacyPolicy::route 拒绝，且不能推进 scheduler generation、
    // 不能产生 ProviderRequest / WakeAt / Continuation / Preview / FinalReady。
    // 这条用例覆盖顶部注释"PrivacyPolicy 在 AiRuntime 入口处必经"的真实执行点。
    let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: true,
        full_access: true,
    });
    let initial_generation = runtime.current_generation();

    let effects = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Voice,
            text: "secret".to_owned(),
        },
        Generation::new(7),
        42,
    );

    // 唯一允许的 effect 是 Noop，且 Noop 的 generation 必须是 scheduler
    // 当前的 generation（=拒绝前的 generation），而非调度时传入的 7。
    // 这条断言同时区分了"被 PrivacyPolicy 拒绝"和"被 Scheduler 当作
    // 旧 generation 静默丢弃"——后者会让 Noop 的 generation 也是 0，
    // 但 scheduler generation 会被推到 7（见 stale_generation_drop 测试）。
    assert_eq!(
        effects.as_slice(),
        [SchedulerEffect::Noop {
            generation: initial_generation,
        }],
        "secure_input + cloud rewrite must emit exactly one Noop at current scheduler generation, got {effects:?}"
    );

    // 拒绝路径不推进 scheduler generation：传入 generation=7 不能落地到
    // runtime 上，否则 PrivacyPolicy 就被绕过了。
    assert_eq!(
        runtime.current_generation(),
        initial_generation,
        "rejection must not advance scheduler generation"
    );
}

// --- EditTransaction：原子事务状态机 -----------------------------------

#[test]
fn edit_transaction_apply_round_trip() {
    let anchor = Cursor::new(0, 0);
    let head = Cursor::new(0, 4);
    let mut tx: EditTransaction = PendingTransaction::begin(
        TransactionId::new(1),
        Generation::new(1),
        SessionId::new(1),
        anchor,
        head,
    )
    .into_pending();
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);
    let applied: AppliedEdit = tx.apply("新", Generation::new(1), &target).unwrap();
    assert_eq!(applied.text(), "新");
    assert!(tx.is_applied());
}

#[test]
fn edit_transaction_stale_and_rejected_terminal_states() {
    let anchor = Cursor::new(0, 0);
    let head = Cursor::new(0, 1);

    // generation 不匹配 → Stale 终态。
    let mut tx = PendingTransaction::begin(
        TransactionId::new(2),
        Generation::new(5),
        SessionId::new(1),
        anchor,
        head,
    )
    .into_pending();
    let wrong_generation = TargetSnapshot::new(SessionId::new(1), anchor, head);
    let stale_err = tx
        .apply("x", Generation::new(99), &wrong_generation)
        .expect_err("generation mismatch must error");
    assert_eq!(stale_err.code(), "edit_transaction_stale");
    assert!(tx.is_stale());

    // session 不匹配 → Rejected 终态。
    let mut tx = PendingTransaction::begin(
        TransactionId::new(3),
        Generation::new(1),
        SessionId::new(1),
        anchor,
        head,
    )
    .into_pending();
    let wrong_session = TargetSnapshot::new(SessionId::new(2), anchor, head);
    let rejected_err = tx
        .apply("y", Generation::new(1), &wrong_session)
        .expect_err("session mismatch must error");
    assert_eq!(rejected_err.code(), "edit_transaction_rejected");
    assert!(tx.is_rejected());
}

// --- Generation 单调推进：旧 generation 静默丢弃 -----------------------

#[test]
fn stale_generation_drop_is_a_silent_noop() {
    // 首条云端能接受的 Rewrite 把 generation 推到 5。
    let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    });
    let first = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "hello".to_owned(),
        },
        Generation::new(5),
        10,
    );
    assert!(
        first
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. })),
        "first dispatch should arm a wake effect, got {first:?}"
    );
    let current = runtime.current_generation();
    assert_eq!(current, Generation::new(5));

    // 旧 generation 必须被丢弃，且不推进 scheduler generation。
    let stale = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "stale".to_owned(),
        },
        Generation::new(3),
        20,
    );
    assert!(matches!(
        stale.as_slice(),
        [SchedulerEffect::Noop { generation }] if *generation == current
    ));
}

// --- AiError 错误码稳定性 --------------------------------------------

#[test]
fn ai_error_codes_match_documented_stable_strings() {
    let cases: [(AiError, &str); 3] = [
        (
            AiError::VoiceEventMissingText { phase: "partial" },
            "voice_event_missing_text",
        ),
        (AiError::VoiceEventMissingCode, "voice_event_missing_code"),
        (
            AiError::EditTransactionStale { transaction_id: 1 },
            "edit_transaction_stale",
        ),
    ];
    for (error, expected) in cases {
        assert_eq!(error.code(), expected);
    }
}
