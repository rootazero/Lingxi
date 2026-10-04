#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    Generation, Intent, ProviderRequest, Scheduler, SchedulerConfig, SchedulerEffect, Sequence,
    SessionId, SessionOutput, SessionState, Source, Track, VoiceEvent, VoicePhase,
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

fn voice_event(
    session_id: SessionId,
    sequence: u64,
    phase: VoicePhase,
    text: Option<&str>,
    now_ms: u64,
) -> VoiceEvent {
    VoiceEvent::new(
        session_id,
        Sequence::new(sequence),
        phase,
        text.map(str::to_owned),
        now_ms,
    )
    .unwrap()
}

fn apply_voice(
    session: &mut SessionState,
    scheduler: &mut Scheduler,
    event: VoiceEvent,
) -> (SessionOutput, Vec<SchedulerEffect>) {
    let phase = event.phase().clone();
    let now_ms = event.now_ms();
    let output = session.apply_voice(event).unwrap();
    let effects = scheduler.dispatch_session_at(output.clone(), phase, now_ms);
    (output, effects)
}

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
        .expect("effects should contain a wake deadline")
}

fn request(effects: &[SchedulerEffect]) -> &ProviderRequest {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("effects should contain a provider request")
}

fn has_request(effects: &[SchedulerEffect]) -> bool {
    effects
        .iter()
        .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_)))
}

fn has_wake(effects: &[SchedulerEffect]) -> bool {
    effects
        .iter()
        .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }))
}

#[test]
fn default_config_uses_the_fixed_initial_windows_and_limit() {
    let config = SchedulerConfig::default();

    assert!((50..=100).contains(&config.voice_debounce_ms()));
    assert!((100..=150).contains(&config.committed_merge_ms()));
    assert!((50..=150).contains(&config.track_b_debounce_ms()));
    assert!((200..=500).contains(&config.track_c_debounce_ms()));
    assert!(config.track_c_max_in_flight() > 0);
}

#[test]
fn multiple_partials_use_each_real_arrival_time_without_a_timer_side_channel() {
    let config = SchedulerConfig::default();
    let mut session = SessionState::new();
    let mut scheduler = Scheduler::new(config);
    let session_id = SessionId::new(10);

    apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 1, VoicePhase::Started, None, 1_000),
    );
    let (first_output, first) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 2, VoicePhase::Partial, Some("今"), 1_010),
    );
    let (first_generation, first_deadline) = wake(&first);
    assert_eq!(first_generation, first_output.generation());
    assert_eq!(first_deadline, 1_010 + config.voice_debounce_ms());

    let (second_output, second) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 3, VoicePhase::Partial, Some("今天"), 1_030),
    );
    let (second_generation, second_deadline) = wake(&second);
    assert_eq!(second_generation, second_output.generation());
    assert_eq!(second_deadline, 1_030 + config.voice_debounce_ms());

    assert!(!has_request(
        &scheduler.timer_fired(first_generation, first_deadline)
    ));
    assert!(!has_request(
        &scheduler.timer_fired(second_generation, second_deadline - 1)
    ));
    let ready = scheduler.timer_fired(second_generation, second_deadline);
    assert_eq!(request(&ready).input(), "今天");
}

#[test]
fn committed_voice_update_uses_the_committed_merge_window() {
    let config = SchedulerConfig::default();
    let mut session = SessionState::new();
    let mut scheduler = Scheduler::new(config);
    let session_id = SessionId::new(11);

    apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 1, VoicePhase::Started, None, 2_000),
    );
    let (output, effects) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 2, VoicePhase::Committed, Some("今天"), 2_040),
    );
    let (generation, deadline) = wake(&effects);

    assert_eq!(generation, output.generation());
    assert_eq!(deadline, 2_040 + config.committed_merge_ms());
    assert!(!has_request(
        &scheduler.timer_fired(generation, deadline - 1)
    ));
    let ready = scheduler.timer_fired(generation, deadline);
    assert_eq!(request(&ready).track(), Track::B);
    assert_eq!(request(&ready).input(), "今天");
}

#[test]
fn keyboard_track_a_propagates_generation_and_invalidates_pending_track_b() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());
    let pending = scheduler.dispatch_at(
        text_entry(Source::Voice, "待失效"),
        Generation::new(7),
        3_000,
    );
    let (old_generation, old_deadline) = wake(&pending);

    let track_a = scheduler.dispatch_at(
        text_entry(Source::Keyboard, "nihao"),
        Generation::new(8),
        3_010,
    );

    assert_eq!(scheduler.current_generation(), Generation::new(8));
    assert!(!has_wake(&track_a));
    assert!(!has_request(
        &scheduler.timer_fired(old_generation, old_deadline + 100)
    ));
}

#[test]
fn session_generation_is_rebased_after_keyboard_track_a_changes_global_generation() {
    let mut session = SessionState::new();
    let mut scheduler = Scheduler::new(SchedulerConfig::default());
    let session_id = SessionId::new(13);

    apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 1, VoicePhase::Started, None, 3_500),
    );
    let (partial_output, _) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 2, VoicePhase::Partial, Some("输入中"), 3_510),
    );
    assert_eq!(partial_output.generation(), Generation::new(2));

    scheduler.dispatch_at(
        text_entry(Source::Keyboard, "keyboard"),
        Generation::new(3),
        3_520,
    );
    let (cancelled_output, _) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 3, VoicePhase::Cancelled, None, 3_530),
    );

    assert_eq!(cancelled_output.generation(), Generation::new(3));
    assert_eq!(scheduler.current_generation(), Generation::new(4));
}

#[test]
fn voice_cancel_and_failure_propagate_generation_and_cancel_provider_work() {
    for terminal_phase in [
        VoicePhase::Cancelled,
        VoicePhase::Failed {
            code: "asr_timeout".to_owned(),
        },
    ] {
        let config = SchedulerConfig::default();
        let mut session = SessionState::new();
        let mut scheduler = Scheduler::new(config);
        let session_id = SessionId::new(12);

        apply_voice(
            &mut session,
            &mut scheduler,
            voice_event(session_id, 1, VoicePhase::Started, None, 4_000),
        );
        let (_, pending) = apply_voice(
            &mut session,
            &mut scheduler,
            voice_event(session_id, 2, VoicePhase::Partial, Some("旧文本"), 4_010),
        );
        let (old_generation, deadline) = wake(&pending);
        let issued = scheduler.timer_fired(old_generation, deadline);
        let old_request = request(&issued).clone();

        let (terminal_output, terminal_effects) = apply_voice(
            &mut session,
            &mut scheduler,
            voice_event(session_id, 3, terminal_phase, None, 4_100),
        );

        assert_eq!(scheduler.current_generation(), terminal_output.generation());
        assert!(terminal_effects.iter().any(|effect| {
            matches!(
                effect,
                SchedulerEffect::Cancel {
                    request_id,
                    generation,
                } if *request_id == old_request.request_id()
                    && *generation == old_request.generation()
            )
        }));
        assert!(!has_request(
            &scheduler.timer_fired(old_generation, deadline + 1_000)
        ));
    }
}

#[test]
fn early_late_and_duplicate_timers_emit_at_most_one_request() {
    let config = SchedulerConfig::default();
    let mut scheduler = Scheduler::new(config);
    let scheduled =
        scheduler.dispatch_at(text_entry(Source::Voice, "天气"), Generation::new(1), 5_000);
    let (generation, deadline_ms) = wake(&scheduled);
    assert_eq!(deadline_ms, 5_000 + config.voice_debounce_ms());

    assert!(!has_request(
        &scheduler.timer_fired(generation, deadline_ms - 1)
    ));
    let late = scheduler.timer_fired(generation, deadline_ms + 25);
    assert_eq!(request(&late).generation(), generation);
    assert!(!has_request(
        &scheduler.timer_fired(generation, deadline_ms + 50)
    ));
}

#[test]
fn only_explicit_intents_route_to_track_c() {
    let config = SchedulerConfig::default();

    let mut voice_scheduler = Scheduler::new(config);
    let voice = voice_scheduler.dispatch_at(
        text_entry(Source::Voice, "普通听写"),
        Generation::new(1),
        6_000,
    );
    let (voice_generation, voice_deadline) = wake(&voice);
    assert_eq!(
        request(&voice_scheduler.timer_fired(voice_generation, voice_deadline)).track(),
        Track::B
    );

    let mut rewrite_scheduler = Scheduler::new(config);
    let explicit =
        rewrite_scheduler.dispatch_at(rewrite(Source::Voice, "请润色"), Generation::new(1), 6_100);
    let (explicit_generation, explicit_deadline) = wake(&explicit);
    assert_eq!(
        request(&rewrite_scheduler.timer_fired(explicit_generation, explicit_deadline)).track(),
        Track::C
    );

    let mut action_scheduler = Scheduler::new(config);
    let action = action_scheduler.dispatch_at(
        Intent::Action {
            source: Source::Clipboard,
            command: "translate".to_owned(),
        },
        Generation::new(1),
        6_200,
    );
    let (action_generation, action_deadline) = wake(&action);
    assert_eq!(
        request(&action_scheduler.timer_fired(action_generation, action_deadline)).track(),
        Track::C
    );
}

#[test]
fn explicit_track_c_outranks_later_replaceable_track_b_without_generation_change() {
    let config = SchedulerConfig::default();
    let mut scheduler = Scheduler::new(config);

    let explicit =
        scheduler.dispatch_at(rewrite(Source::Voice, "请改写"), Generation::new(20), 7_000);
    let (track_c_generation, track_c_deadline) = wake(&explicit);

    let later_track_b = scheduler.dispatch_at(
        text_entry(Source::Voice, "新的 partial"),
        Generation::new(21),
        7_050,
    );
    assert_eq!(
        later_track_b,
        vec![SchedulerEffect::Noop {
            generation: Generation::new(20),
        }]
    );
    assert_eq!(scheduler.current_generation(), Generation::new(20));

    let track_c_ready = scheduler.timer_fired(track_c_generation, track_c_deadline);
    let track_c_request = request(&track_c_ready);
    assert_eq!(track_c_request.generation(), scheduler.current_generation());
    assert_eq!(track_c_request.track(), Track::C);
    assert_eq!(track_c_request.input(), "请改写");
}

#[test]
fn session_track_b_preview_does_not_advance_or_invalidate_active_track_c() {
    let mut session = SessionState::new();
    let mut scheduler = Scheduler::new(SchedulerConfig::default());
    let session_id = SessionId::new(14);

    apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 1, VoicePhase::Started, None, 7_500),
    );
    apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 2, VoicePhase::Partial, Some("初始文本"), 7_510),
    );
    let explicit = scheduler.dispatch_at(
        rewrite(Source::Voice, "显式任务"),
        Generation::new(20),
        7_520,
    );
    let (track_c_generation, track_c_deadline) = wake(&explicit);

    let (_, later_track_b) = apply_voice(
        &mut session,
        &mut scheduler,
        voice_event(session_id, 3, VoicePhase::Partial, Some("后到文本"), 7_530),
    );

    assert!(!has_wake(&later_track_b));
    assert_eq!(scheduler.current_generation(), Generation::new(20));
    assert_eq!(
        request(&scheduler.timer_fired(track_c_generation, track_c_deadline)).input(),
        "显式任务"
    );
}

#[test]
fn superseded_track_c_is_cancelled_reclaimed_and_cannot_fire() {
    let config = SchedulerConfig::default();
    let mut scheduler = Scheduler::new(config);

    let stale = scheduler.dispatch_at(
        rewrite(Source::Keyboard, "旧任务"),
        Generation::new(30),
        8_000,
    );
    let (stale_generation, stale_deadline) = wake(&stale);

    let replacement = scheduler.dispatch_at(
        rewrite(Source::Keyboard, "新任务一"),
        Generation::new(31),
        8_010,
    );
    let (replacement_generation, replacement_deadline) = wake(&replacement);
    assert!(!has_request(
        &scheduler.timer_fired(stale_generation, stale_deadline)
    ));

    let issued = scheduler.timer_fired(replacement_generation, replacement_deadline);
    let issued_request = request(&issued).clone();
    let latest = scheduler.dispatch_at(
        rewrite(Source::Keyboard, "新任务二"),
        Generation::new(32),
        replacement_deadline + 10,
    );
    assert!(latest.iter().any(|effect| {
        matches!(
            effect,
            SchedulerEffect::Cancel {
                request_id,
                generation,
            } if *request_id == issued_request.request_id()
                && *generation == issued_request.generation()
        )
    }));
    let (latest_generation, latest_deadline) = wake(&latest);
    assert!(!has_request(
        &scheduler.timer_fired(replacement_generation, latest_deadline)
    ));
    assert_eq!(
        request(&scheduler.timer_fired(latest_generation, latest_deadline)).input(),
        "新任务二"
    );
}

#[test]
fn repeated_track_c_supersession_does_not_exhaust_capacity() {
    let config = SchedulerConfig::default();
    let rounds = config.track_c_max_in_flight() + 3;
    let mut scheduler = Scheduler::new(config);
    let mut previous = None;

    for index in 0..rounds {
        let effects = scheduler.dispatch_at(
            rewrite(Source::Keyboard, &format!("任务 {index}")),
            Generation::new(index as u64 + 1),
            9_000 + index as u64,
        );
        let current = wake(&effects);
        if let Some((old_generation, old_deadline)) = previous {
            assert!(!has_request(
                &scheduler.timer_fired(old_generation, old_deadline)
            ));
        }
        previous = Some(current);
    }

    let (latest_generation, latest_deadline) = previous.expect("at least one Track C request");
    assert_eq!(
        request(&scheduler.timer_fired(latest_generation, latest_deadline)).input(),
        format!("任务 {}", rounds - 1)
    );
}

#[test]
fn a_new_track_b_generation_cancels_and_replaces_an_issued_request() {
    let config = SchedulerConfig::default();
    let mut scheduler = Scheduler::new(config);

    let first = scheduler.dispatch_at(
        text_entry(Source::Voice, "第一版"),
        Generation::new(40),
        10_000,
    );
    let (first_generation, first_deadline) = wake(&first);
    let first_ready = scheduler.timer_fired(first_generation, first_deadline);
    let first_request = request(&first_ready).clone();

    let replacement = scheduler.dispatch_at(
        text_entry(Source::Voice, "第二版"),
        Generation::new(41),
        10_050,
    );
    assert!(replacement.iter().any(|effect| {
        matches!(
            effect,
            SchedulerEffect::Cancel {
                request_id,
                generation,
            } if *request_id == first_request.request_id()
                && *generation == first_request.generation()
        )
    }));
    let (replacement_generation, replacement_deadline) = wake(&replacement);
    assert_eq!(replacement_deadline, 10_050 + config.voice_debounce_ms());

    let replacement_ready = scheduler.timer_fired(replacement_generation, replacement_deadline);
    let replacement_request = request(&replacement_ready);
    assert_ne!(replacement_request.request_id(), first_request.request_id());
    assert_eq!(replacement_request.input(), "第二版");
}
