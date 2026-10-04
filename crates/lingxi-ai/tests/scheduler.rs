#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    Generation, Intent, RequestId, Scheduler, SchedulerConfig, SchedulerEffect, Source, Track,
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

fn request(effects: &[SchedulerEffect]) -> &lingxi_ai::ProviderRequest {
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
fn keyboard_track_a_never_creates_or_schedules_ai_work() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());

    let effects = scheduler.dispatch(text_entry(Source::Keyboard, "nihao"));

    assert_eq!(
        effects,
        vec![SchedulerEffect::Noop {
            generation: Generation::new(0),
        }]
    );
    assert!(!has_request(&effects));
}

#[test]
fn voice_partials_are_debounced_and_latest_text_replaces_pending_work() {
    let config = SchedulerConfig::default();
    let voice_delay = config.voice_debounce_ms();
    let mut scheduler = Scheduler::new(config);

    let first = scheduler.dispatch(text_entry(Source::Voice, "今"));
    let (first_generation, first_deadline) = wake(&first);
    assert_eq!(first_deadline, voice_delay);

    let early = scheduler.timer_fired(first_generation, 20);
    assert!(!has_request(&early));

    let second = scheduler.dispatch(text_entry(Source::Voice, "今天"));
    let (second_generation, second_deadline) = wake(&second);
    assert!(second_generation > first_generation);
    assert_eq!(second_deadline, 20 + voice_delay);

    let stale = scheduler.timer_fired(first_generation, first_deadline + 1_000);
    assert!(!has_request(&stale));

    let ready = scheduler.timer_fired(second_generation, second_deadline);
    let ready_request = request(&ready);
    assert_eq!(ready_request.track(), Track::B);
    assert_eq!(ready_request.input(), "今天");
}

#[test]
fn early_late_and_duplicate_timers_emit_at_most_one_request() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());
    let scheduled = scheduler.dispatch(text_entry(Source::Voice, "天气"));
    let (generation, deadline_ms) = wake(&scheduled);

    let early = scheduler.timer_fired(generation, deadline_ms.saturating_sub(1));
    assert!(!has_request(&early));

    let late = scheduler.timer_fired(generation, deadline_ms + 25);
    let late_request = request(&late);
    assert_eq!(late_request.generation(), generation);

    let duplicate = scheduler.timer_fired(generation, deadline_ms + 50);
    assert!(!has_request(&duplicate));
}

#[test]
fn only_explicit_intents_route_to_track_c() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());

    let voice = scheduler.dispatch(text_entry(Source::Voice, "普通听写"));
    let (voice_generation, voice_deadline) = wake(&voice);
    assert_eq!(
        request(&scheduler.timer_fired(voice_generation, voice_deadline)).track(),
        Track::B
    );

    let explicit = scheduler.dispatch(rewrite(Source::Voice, "请润色"));
    let (explicit_generation, explicit_deadline) = wake(&explicit);
    assert_eq!(
        request(&scheduler.timer_fired(explicit_generation, explicit_deadline)).track(),
        Track::C
    );

    let action = scheduler.dispatch(Intent::Action {
        source: Source::Clipboard,
        command: "translate".to_owned(),
    });
    let (action_generation, action_deadline) = wake(&action);
    assert_eq!(
        request(&scheduler.timer_fired(action_generation, action_deadline)).track(),
        Track::C
    );
}

#[test]
fn stale_track_c_timer_does_not_issue_after_a_new_generation() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());

    let old = scheduler.dispatch(rewrite(Source::Voice, "旧任务"));
    let (old_generation, old_deadline) = wake(&old);
    let current = scheduler.dispatch(rewrite(Source::Voice, "新任务"));
    let (current_generation, current_deadline) = wake(&current);

    let stale = scheduler.timer_fired(old_generation, old_deadline + 1_000);
    assert!(!has_request(&stale));

    let ready = scheduler.timer_fired(current_generation, current_deadline);
    assert_eq!(request(&ready).input(), "新任务");
}

#[test]
fn a_new_generation_logically_cancels_and_replaces_track_b_request() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());

    let first = scheduler.dispatch(text_entry(Source::Voice, "第一版"));
    let (first_generation, first_deadline) = wake(&first);
    let first_ready = scheduler.timer_fired(first_generation, first_deadline);
    let first_request_id = request(&first_ready).request_id();

    let replacement = scheduler.dispatch(text_entry(Source::Voice, "第二版"));
    assert!(replacement.iter().any(|effect| {
        matches!(
            effect,
            SchedulerEffect::Cancel {
                request_id,
                generation,
            } if *request_id == first_request_id && *generation == first_generation
        )
    }));
    let (replacement_generation, replacement_deadline) = wake(&replacement);

    let duplicate_old_timer = scheduler.timer_fired(first_generation, replacement_deadline + 100);
    assert!(!has_request(&duplicate_old_timer));

    let replacement_ready = scheduler.timer_fired(replacement_generation, replacement_deadline);
    let replacement_request = request(&replacement_ready);
    assert_ne!(replacement_request.request_id(), first_request_id);
    assert_eq!(replacement_request.input(), "第二版");
}

#[test]
fn track_c_has_an_explicit_concurrency_limit() {
    let config = SchedulerConfig::default();
    let limit = config.track_c_max_in_flight();
    let mut scheduler = Scheduler::new(config);

    for index in 0..limit {
        let effects = scheduler.dispatch(rewrite(Source::Keyboard, &format!("任务 {index}")));
        let (generation, deadline) = wake(&effects);
        assert_eq!(
            request(&scheduler.timer_fired(generation, deadline)).track(),
            Track::C
        );
    }

    let overflow = scheduler.dispatch(rewrite(Source::Keyboard, "超限任务"));
    assert_eq!(
        overflow,
        vec![SchedulerEffect::Noop {
            generation: Generation::new(limit as u64),
        }]
    );
}

#[test]
fn cancellation_effect_keeps_original_request_identity() {
    let mut scheduler = Scheduler::new(SchedulerConfig::default());
    let first = scheduler.dispatch(text_entry(Source::Voice, "旧内容"));
    let (generation, deadline) = wake(&first);
    let issued = scheduler.timer_fired(generation, deadline);
    let id = request(&issued).request_id();

    let replaced = scheduler.dispatch(text_entry(Source::Voice, "新内容"));

    assert!(replaced.contains(&SchedulerEffect::Cancel {
        request_id: RequestId::new(id.get()),
        generation,
    }));
}
