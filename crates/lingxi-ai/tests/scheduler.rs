#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    Generation, Intent, ProviderRequest, Scheduler, SchedulerConfig, SchedulerEffect, Source, Track,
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
