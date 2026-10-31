//! Root-only public API smoke tests.
//!
//! 用例只走 `ai::...` 根路径，不依赖任何私有模块路径；目的是验证：
//!
//! 1. 宿主实际需要的全部根导出确实存在（重新 export 未漏）。
//! 2. 关键构造器、访问器与状态机入口方法签名可用。
//! 3. 几条核心契约确实由本 crate 强制（键盘 Track A 不产生 AI effect、
//!    旧 generation 被静默丢弃、PrivacyPolicy 在 `AiRuntime` 入口处必经）。
//!
//! 这些不是属性测试，也不是私有模块的负面覆盖——只是宿主上线前的最低
//! 编译/契约门禁，避免"重新 export 漏掉某个类型"导致下游宿主无法升级。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiError, AiRuntime, AppliedEdit, BoundaryKind, BoundarySignal, CandidateDigest, CandidateId,
    CandidateItem, CandidateKind, CandidateSnapshot, CompositionRevision, Confidence,
    ContextBuffer, ContextRevision, ContextSegment, ContextWindow, Continuation, Cursor, Delivery,
    DeliveryOutcome, EditTransaction, FailureCode, FinalOrigin, FinalText, Generation, Intent,
    IntentKind, LanguageModelProvider, MAX_CANDIDATE_ITEMS, MAX_CONTEXT_BYTES,
    MAX_CONTEXT_SEGMENTS, MAX_FAILURE_CODE_BYTES, MAX_VOICE_EFFECTS, MAX_VOICE_TEXT_BYTES,
    MockProvider, PendingTransaction, PrivacyContext, PrivacyPolicy, ProviderCapabilities,
    ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage, RejectReason,
    RequestId, RequestPrivacy, RouteDecision, SchedulerConfig, SchedulerEffect, Sequence,
    SessionId, SessionSummary, Source, TargetSnapshot, Track, TransactionId,
    VOICE_FINAL_TIMEOUT_MS, VoiceEffect, VoiceFailure, VoiceFrame, VoiceInput, VoiceOutcome,
    VoicePayload, VoiceRejection, VoiceResource, VoiceStage, VoiceState, VoiceStats,
    normalize_final, sanitize_for_cloud,
};

// --- 标识类型 -----------------------------------------------------------

#[test]
fn identifier_types_round_trip_through_new_and_get() {
    assert_eq!(Generation::new(7).get(), 7);
    assert_eq!(SessionId::new(11).get(), 11);
    assert_eq!(Sequence::new(13).get(), 13);
    assert_eq!(RequestId::new(17).get(), 17);
    assert_eq!(CandidateId::new(23).get(), 23);
    assert_eq!(CandidateDigest::new(29).get(), 29);
    assert_eq!(CompositionRevision::new(31).get(), 31);
    assert_eq!(Confidence::new(10_000).unwrap().get(), 10_000);
    assert_eq!(TransactionId::new(19).get(), 19);
}

#[test]
fn candidate_and_context_contracts_construct_at_root() {
    let item = CandidateItem::new(
        CandidateId::new(1),
        "你好".to_owned(),
        2,
        CandidateKind::Word,
        0,
    );
    let snapshot = CandidateSnapshot::new(
        Generation::new(1),
        CompositionRevision::new(1),
        ContextRevision::new(0),
        "nihao".to_owned(),
        vec![item],
    )
    .unwrap();
    assert_eq!(snapshot.candidates().len(), 1);

    let mut context = ContextBuffer::new(SessionId::new(1));
    context
        .append(ContextSegment::new(
            "你好".to_owned(),
            Source::Keyboard,
            Generation::new(1),
        ))
        .unwrap();
    let window: ContextWindow = context.snapshot();
    assert_eq!(window.bytes(), "你好".len());
    let signal = BoundarySignal::new(
        BoundaryKind::QuietPeriod,
        123,
        ai::TextTarget::new(SessionId::new(1), Cursor::new(0, 0), Cursor::new(0, 2)),
        false,
    );
    assert_eq!(signal.now_ms(), 123);
    assert_eq!(window.revision(), ContextRevision::new(1));
    assert_eq!(MAX_CANDIDATE_ITEMS, 512);
    assert_eq!(MAX_CONTEXT_BYTES, 4096);
    assert_eq!(MAX_CONTEXT_SEGMENTS, 64);
}

// --- 枚举与纯数据 -------------------------------------------------------

#[test]
fn source_and_track_expose_expected_variants() {
    let sources = [Source::Keyboard, Source::Voice, Source::Clipboard];
    assert_eq!(sources.len(), 3);

    assert_eq!(Track::B, Track::B);
    assert_eq!(Track::C, Track::C);
    assert_ne!(Track::B, Track::C);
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

// --- ProviderRequest / ProviderResult -----------------------------------

fn issue(runtime: &mut AiRuntime, intent: Intent, generation: u64) -> ProviderRequest {
    let scheduled = runtime.dispatch_at(intent, Generation::new(generation), 0);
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

#[test]
fn provider_request_and_result_carry_structured_contract() {
    let mut runtime = AiRuntime::default();
    let request = issue(
        &mut runtime,
        Intent::TextEntry {
            source: Source::Clipboard,
            text: "input".to_owned(),
        },
        2,
    );
    assert_eq!(request.intent(), Some(IntentKind::TextEntry));
    assert_eq!(request.privacy(), RequestPrivacy::LocalOnly);

    let result = ProviderResult::new(
        request.request_id(),
        request.generation(),
        request.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("output".to_owned())),
        ProviderUsage::default(),
    );
    assert_eq!(result.request_id(), request.request_id());
    assert_eq!(result.generation(), request.generation());
    assert_eq!(result.track(), request.track());
    assert_eq!(result.status(), &ProviderStatus::Succeeded);
    assert_eq!(
        result.output(),
        Some(&ProviderOutput::Text("output".to_owned()))
    );
}

// --- MockProvider：仅测试 seam ------------------------------------------

#[test]
fn mock_provider_satisfies_language_model_provider_trait() {
    let capabilities = ProviderCapabilities::new(true, true);
    let mut mock = MockProvider::new(capabilities, ProviderOutput::Text("mock-output".to_owned()));

    fn accepts_lm(_: &dyn LanguageModelProvider) {}
    accepts_lm(&mock);

    let mut runtime = AiRuntime::default();
    let request = issue(
        &mut runtime,
        Intent::TextEntry {
            source: Source::Clipboard,
            text: "x".to_owned(),
        },
        1,
    );
    let result = <MockProvider as LanguageModelProvider>::process(&mut mock, &request);
    assert_eq!(result.status(), &ProviderStatus::Succeeded);
    assert_eq!(
        result.output(),
        Some(&ProviderOutput::Text("mock-output".to_owned()))
    );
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
fn runtime_defaults_and_wires_privacy_context() {
    let config = SchedulerConfig::default();
    let runtime = AiRuntime::new(config);
    // Runtime 初始 generation = 0；本 crate 不在构造时读时钟。
    assert_eq!(runtime.current_generation(), Generation::new(0));
    // 默认 debounce 与并发上限必须经配置可读，便于宿主调试。
    assert!(config.track_b_debounce_ms() > 0);
    assert!(config.track_c_debounce_ms() > 0);
    // Track C is a single-slot design (MAX_TRACK_C_PENDING = 1).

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
    // 不能产生 ProviderRequest / WakeAt / Continuation / FinalReady。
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
    let cases: [(AiError, &str); 2] = [
        (
            AiError::EditTransactionStale { transaction_id: 1 },
            "edit_transaction_stale",
        ),
        (
            AiError::EditTransactionRejected {
                transaction_id: 2,
                reason: "session_mismatch",
            },
            "edit_transaction_rejected",
        ),
    ];
    for (error, expected) in cases {
        assert_eq!(error.code(), expected);
    }
}

// --- Voice Track C：失败 / 超时 → 回退原始手机号文本 --------------------

#[test]
fn cloud_track_c_failed_and_timed_out_fallback_to_original_phone_text() {
    let original = "电话 13800138000";
    let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    });
    runtime.apply_voice(VoiceInput::new(
        SessionId::new(1),
        Sequence::new(1),
        0,
        VoicePayload::Start,
    ));
    runtime.apply_voice(VoiceInput::new(
        SessionId::new(1),
        Sequence::new(2),
        1,
        VoicePayload::Final(original.to_owned()),
    ));
    let request = runtime
        .request_voice_refinement(original.to_owned(), SessionId::new(1), "und".to_owned())
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit voice refinement must issue Track C request");
    assert_eq!(request.input(), Some("电话 [REDACTED]"));

    let failed = ProviderResult::new(
        request.request_id(),
        request.generation(),
        Track::C,
        ProviderStatus::Failed(FailureCode::new("network_error")),
        None,
        ProviderUsage::default(),
    );
    let delivery = runtime
        .deliver(failed)
        .expect("failed delivery must succeed");
    assert!(matches!(
        delivery.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::ProviderFailed)
    ));
    let final_text = delivery
        .effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::FinalReady { final_text, .. } => Some(final_text),
            _ => None,
        })
        .expect("failed Track C must emit fallback");
    assert_eq!(final_text.text, original);
    assert_eq!(final_text.origin, FinalOrigin::RefineFallback);

    let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    });
    runtime.apply_voice(VoiceInput::new(
        SessionId::new(2),
        Sequence::new(1),
        0,
        VoicePayload::Start,
    ));
    runtime.apply_voice(VoiceInput::new(
        SessionId::new(2),
        Sequence::new(2),
        1,
        VoicePayload::Final(original.to_owned()),
    ));
    let request = runtime
        .request_voice_refinement(original.to_owned(), SessionId::new(2), "und".to_owned())
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit voice refinement must issue Track C request");
    let timed_out = ProviderResult::new(
        request.request_id(),
        request.generation(),
        Track::C,
        ProviderStatus::TimedOut,
        None,
        ProviderUsage::default(),
    );
    let delivery = runtime
        .deliver(timed_out)
        .expect("timeout delivery must succeed");
    assert!(matches!(
        delivery.outcome,
        DeliveryOutcome::Voice(VoiceOutcome::ProviderTimedOut)
    ));
    let final_text = delivery
        .effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::FinalReady { final_text, .. } => Some(final_text),
            _ => None,
        })
        .expect("timed out Track C must emit fallback");
    assert_eq!(final_text.text, original);
    assert_eq!(final_text.origin, FinalOrigin::RefineFallback);
}

#[test]
fn all_voice_frame_fields_are_accessible() {
    let frame = VoiceFrame {
        session_id: None,
        generation: Generation::new(1),
        state: VoiceState::Idle,
        preview: None,
        final_text: None,
        raw_text: None,
        effects: Vec::new(),
        outcome: VoiceOutcome::Applied,
        summary: None,
    };
    let _ = (
        frame.session_id,
        frame.generation,
        frame.state,
        frame.preview,
        frame.final_text,
        frame.raw_text,
        frame.effects,
        frame.outcome,
        frame.summary,
    );
}

#[test]
fn voice_stats_is_copy_and_default() {
    let stats = VoiceStats::default();
    let copy = stats;
    let _again = stats;
    assert_eq!(copy.sessions_started, 0);
}

#[test]
fn apply_voice_signature_matches_spec() {
    fn accepts(_: fn(&mut AiRuntime, VoiceInput) -> VoiceFrame) {}
    accepts(AiRuntime::apply_voice);
}

#[test]
fn set_privacy_context_signature_matches_voice_frame_contract() {
    fn accepts(_: fn(&mut AiRuntime, PrivacyContext) -> VoiceFrame) {}
    accepts(AiRuntime::set_privacy_context);

    let mut runtime = AiRuntime::default();
    let frame = runtime.set_privacy_context(PrivacyContext::local_only());
    assert_eq!(frame.state, VoiceState::Idle);
    assert_eq!(frame.outcome, VoiceOutcome::Applied);
    assert!(frame.effects.is_empty());
}
#[test]
fn privacy_frame_summary_is_only_emitted_when_voice_enters_terminal_state() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(VoiceInput::new(
        SessionId::new(9),
        Sequence::new(1),
        0,
        VoicePayload::Start,
    ));

    let secure = PrivacyContext {
        allow_cloud: false,
        secure_input: true,
        full_access: false,
    };
    let terminal = runtime.set_privacy_context(secure);
    assert!(terminal.summary.is_some());

    let repeated = runtime.set_privacy_context(secure);
    assert!(repeated.summary.is_none());

    runtime.set_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    });
    let request = issue(
        &mut runtime,
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "键盘改写".to_owned(),
        },
        2,
    );
    assert_eq!(request.source(), Source::Keyboard);
    let cancelled = runtime.set_privacy_context(secure);
    assert!(
        cancelled
            .effects
            .iter()
            .any(|effect| matches!(effect, VoiceEffect::CancelRequest { .. }))
    );
    assert!(cancelled.summary.is_none());
}

#[test]
fn public_voice_types_implement_debug_and_clone() {
    fn assert_debug_clone<T: std::fmt::Debug + Clone>() {}
    assert_debug_clone::<VoiceInput>();
    assert_debug_clone::<VoicePayload>();
    assert_debug_clone::<VoiceFrame>();
    assert_debug_clone::<VoiceEffect>();
    assert_debug_clone::<VoiceState>();
    assert_debug_clone::<VoiceFailure>();
    assert_debug_clone::<VoiceOutcome>();
    assert_debug_clone::<FinalText>();
    assert_debug_clone::<VoiceRejection>();
    assert_debug_clone::<VoiceResource>();
    assert_debug_clone::<VoiceStage>();
    assert_debug_clone::<SessionSummary>();
    assert_debug_clone::<ProviderRequest>();
    assert_debug_clone::<ProviderResult>();
    assert_debug_clone::<Delivery>();
}

#[test]
fn exported_voice_constants_and_normalizer_are_available() {
    assert_eq!(MAX_FAILURE_CODE_BYTES, 64);
    assert_eq!(MAX_VOICE_EFFECTS, 4);
    assert_eq!(MAX_VOICE_TEXT_BYTES, 8192);
    assert_eq!(VOICE_FINAL_TIMEOUT_MS, 2000);
    assert_eq!(normalize_final("  hello  "), "hello");
}
