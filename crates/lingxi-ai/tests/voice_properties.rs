//! 语音内核的属性不变量与确定性长序列回放。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiRuntime, DropReason, FailureCode, Generation, Intent, PrivacyContext, Sequence, SessionId,
    Source, VoiceFailure, VoiceInput, VoiceOutcome, VoicePayload, VoiceStage, VoiceStats,
};
use proptest::prelude::*;
use proptest::strategy::ValueTree;
use proptest::test_runner::{Config, RngAlgorithm, TestRng, TestRunner};

fn arb_session_id() -> impl Strategy<Value = SessionId> {
    (1_u64..=10).prop_map(SessionId::from)
}

fn arb_sequence() -> impl Strategy<Value = Sequence> {
    (1_u64..=20).prop_map(Sequence::from)
}

fn arb_text() -> impl Strategy<Value = String> {
    prop_oneof![
        6 => proptest::string::string_regex("[\x00-\x7F]{0,100}").unwrap(),
        4 => proptest::string::string_regex("[\u{4e00}-\u{9fff}]{0,20}").unwrap(),
        2 => Just(String::new()),
        1 => Just("a".repeat(8193)),
    ]
}

prop_compose! {
    fn arb_payload()(
        tag in 0_u8..=12,
        text in arb_text(),
        frames in 0_u32..=1000,
        dropped in 0_u32..=1000,
        generation in (0_u64..=50).prop_map(Generation::new),
    ) -> VoicePayload {
        match tag {
            0 => VoicePayload::Start,
            1 => VoicePayload::Ready,
            2 => VoicePayload::AudioProgress {
                frames,
                dropped_frames: dropped.min(frames),
            },
            3 => VoicePayload::AudioProgress {
                frames,
                dropped_frames: frames.saturating_add(1),
            },
            4 => VoicePayload::Hypothesis(text),
            5 => VoicePayload::Committed(text),
            6 => VoicePayload::Finish,
            7 => VoicePayload::Final(text),
            8 => VoicePayload::Cancel,
            9 => VoicePayload::Fail(VoiceFailure::new(
                VoiceStage::Host,
                FailureCode::new("prop_error"),
                true,
            )),
            10 => VoicePayload::Fail(VoiceFailure::new(
                VoiceStage::Host,
                FailureCode::new(String::new()),
                false,
            )),
            11 => VoicePayload::TimerFired { generation },
            12 => VoicePayload::Dispose,
            _ => unreachable!("tag strategy is bounded to 0..=12"),
        }
    }
}

prop_compose! {
    fn arb_voice_input()(
        session_id in arb_session_id(),
        sequence in arb_sequence(),
        now_ms in 0_u64..=100_000,
        payload in arb_payload(),
    ) -> VoiceInput {
        VoiceInput {
            session_id,
            sequence,
            now_ms,
            payload,
        }
    }
}

#[derive(Debug)]
enum InterleavedInput {
    Voice(VoiceInput),
    Keyboard {
        host_generation: Generation,
        now_ms: u64,
        text: String,
    },
}

fn arb_interleaved_input() -> impl Strategy<Value = InterleavedInput> {
    prop_oneof![
        3 => arb_voice_input().prop_map(InterleavedInput::Voice),
        1 => (
            (1_u64..=100).prop_map(Generation::new),
            0_u64..=100_000,
            arb_text(),
        )
            .prop_map(|(host_generation, now_ms, text)| InterleavedInput::Keyboard {
                host_generation,
                now_ms,
                text,
            }),
    ]
}

fn apply_outcome_is_voice_lifecycle(outcome: VoiceOutcome) -> bool {
    matches!(
        outcome,
        VoiceOutcome::Applied | VoiceOutcome::Dropped(_) | VoiceOutcome::Rejected(_)
    )
}

fn stats_are_monotone(previous: VoiceStats, current: VoiceStats) -> bool {
    current.sessions_started >= previous.sessions_started
        && current.sessions_completed >= previous.sessions_completed
        && current.sessions_cancelled >= previous.sessions_cancelled
        && current.sessions_failed >= previous.sessions_failed
        && current.hypotheses_applied >= previous.hypotheses_applied
        && current.hypotheses_diverged >= previous.hypotheses_diverged
        && current.duplicates_dropped >= previous.duplicates_dropped
        && current.stale_dropped >= previous.stale_dropped
        && current.backpressure_rejections >= previous.backpressure_rejections
        && current.provider_requests >= previous.provider_requests
        && current.provider_cancels >= previous.provider_cancels
        && current.provider_failures >= previous.provider_failures
        && current.provider_timeouts >= previous.provider_timeouts
        && current.privacy_blocked >= previous.privacy_blocked
        && current.finals_recognized >= previous.finals_recognized
        && current.finals_preview_fallback >= previous.finals_preview_fallback
        && current.finals_refined >= previous.finals_refined
        && current.refine_fallbacks >= previous.refine_fallbacks
        && current.audio_frames >= previous.audio_frames
        && current.audio_frames_dropped >= previous.audio_frames_dropped
        && current.peak_active_requests >= previous.peak_active_requests
}

fn is_stale_drop(outcome: VoiceOutcome) -> bool {
    matches!(
        outcome,
        VoiceOutcome::Dropped(
            DropReason::StaleSession
                | DropReason::StaleGeneration
                | DropReason::StaleResult
                | DropReason::AfterTerminal
                | DropReason::TimerEarlyOrStale
        )
    )
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 2000,
        ..ProptestConfig::default()
    })]

    #[test]
    fn apply_voice_never_panics_on_arbitrary_input(
        inputs in prop::collection::vec(arb_voice_input(), 1..=20),
    ) {
        let mut runtime = AiRuntime::default();
        for input in inputs {
            let _ = runtime.apply_voice(input);
        }
    }

    #[test]
    fn apply_voice_outcome_stays_within_lifecycle_variants(
        inputs in prop::collection::vec(arb_voice_input(), 1..=20),
    ) {
        let mut runtime = AiRuntime::default();
        for input in inputs {
            let frame = runtime.apply_voice(input);
            prop_assert!(
                apply_outcome_is_voice_lifecycle(frame.outcome),
                "apply_voice returned non-lifecycle outcome: {:?}",
                frame.outcome,
            );
        }
    }

    #[test]
    fn terminal_state_is_never_also_active(
        inputs in prop::collection::vec(arb_voice_input(), 1..=20),
    ) {
        let mut runtime = AiRuntime::default();
        for input in inputs {
            let frame = runtime.apply_voice(input);
            prop_assert!(
                !frame.state.is_terminal() || !frame.state.is_active(),
                "terminal state {:?} must not be active",
                frame.state,
            );
        }
    }

    #[test]
    fn generation_is_monotone_under_voice_and_keyboard_interleaving(
        inputs in prop::collection::vec(arb_interleaved_input(), 1..=30),
    ) {
        let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
            allow_cloud: true,
            secure_input: false,
            full_access: true,
        });
        for input in inputs {
            let previous = runtime.current_generation();
            let voice_frame_generation = match input {
                InterleavedInput::Voice(input) => {
                    Some(runtime.apply_voice(input).generation)
                }
                InterleavedInput::Keyboard {
                    host_generation,
                    now_ms,
                    text,
                } => {
                    let _ = runtime.dispatch_at(
                        Intent::Rewrite {
                            source: Source::Keyboard,
                            text,
                        },
                        host_generation,
                        now_ms,
                    );
                    None
                }
            };
            let current = runtime.current_generation();
            prop_assert!(
                current >= previous,
                "generation decreased: {:?} < {:?}",
                current,
                previous,
            );
            if let Some(frame_generation) = voice_frame_generation {
                prop_assert_eq!(frame_generation, current);
            }
        }
    }

    #[test]
    fn every_voice_stats_counter_is_monotone(
        inputs in prop::collection::vec(arb_voice_input(), 1..=30),
    ) {
        let mut runtime = AiRuntime::default();
        let mut previous = runtime.voice_stats();
        for input in inputs {
            let _ = runtime.apply_voice(input);
            let current = runtime.voice_stats();
            prop_assert!(
                stats_are_monotone(previous, current),
                "voice stats decreased: previous={:?}, current={:?}",
                previous,
                current,
            );
            previous = current;
        }
    }
}

/// 固定 ChaCha 种子逐条生成并回放 100000 个事件，避免保存巨大输入向量。
#[test]
fn replay_100000_voice_events_is_reproducible_and_consistent() {
    let config = Config::default();
    let rng = TestRng::from_seed(RngAlgorithm::ChaCha, &[0x4c; 32]);
    let mut runner = TestRunner::new_with_rng(config, rng);
    let strategy = arb_voice_input();
    let mut runtime = AiRuntime::default();
    let mut duplicate_drops = 0_u64;
    let mut stale_drops = 0_u64;
    let mut backpressure_rejections = 0_u64;

    for _ in 0..100_000 {
        let input = strategy
            .new_tree(&mut runner)
            .expect("fixed strategy must generate a value")
            .current();
        let frame = runtime.apply_voice(input);
        assert!(apply_outcome_is_voice_lifecycle(frame.outcome));
        assert!(!frame.state.is_terminal() || !frame.state.is_active());
        match frame.outcome {
            VoiceOutcome::Dropped(DropReason::DuplicateSequence) => {
                duplicate_drops = duplicate_drops.saturating_add(1);
            }
            outcome if is_stale_drop(outcome) => {
                stale_drops = stale_drops.saturating_add(1);
            }
            VoiceOutcome::Rejected(lingxi_ai::VoiceRejection::Backpressure { .. }) => {
                backpressure_rejections = backpressure_rejections.saturating_add(1);
            }
            _ => {}
        }
    }

    let stats = runtime.voice_stats();
    let terminal_sessions = stats
        .sessions_completed
        .saturating_add(stats.sessions_cancelled)
        .saturating_add(stats.sessions_failed);
    assert!(terminal_sessions <= stats.sessions_started);
    assert_eq!(stats.duplicates_dropped, duplicate_drops);
    assert_eq!(stats.stale_dropped, stale_drops);
    assert_eq!(stats.backpressure_rejections, backpressure_rejections);

    // Provider 精炼结果不属于这次仅 apply_voice 的回放；不要把 refine_fallbacks
    // 与会话级 FinalOrigin 计数混为同一口径。
    let session_finals = stats
        .finals_recognized
        .saturating_add(stats.finals_preview_fallback);
    assert!(session_finals <= stats.sessions_completed);
}
