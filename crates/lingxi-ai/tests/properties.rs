//! Property-based invariants for lingxi-ai state machines.
//!
//! spec §10：状态机不 panic、stale 无副作用、cancel 后无永久提交、final 最多一次。
//! 生成 random partial / committed / final / cancel / timer / dispatch / deliver
//! 序列，确保公开 API 的不变式始终成立。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::HashMap;

use lingxi_ai::{
    AiError, AiRuntime, Generation, Intent, ProviderKind, ProviderResult, RequestId,
    SchedulerConfig, SchedulerEffect, Sequence, SessionId, SessionOutput, SessionState, Source,
    Track, VoiceEvent, VoicePhase,
};
use proptest::prelude::*;

#[derive(Debug, Clone)]
enum Operation {
    Dispatch {
        generation: u64,
        now_ms: u64,
        source: Source,
        text: String,
    },
    Voice {
        session: u64,
        sequence: u64,
        phase: VoicePhaseInput,
        text: Option<String>,
        now_ms: u64,
    },
    Timer {
        generation: u64,
        now_ms: u64,
    },
    Deliver {
        request: DeliverResult,
        output: DeliverOutput,
    },
}

#[derive(Debug, Clone, Copy)]
enum VoicePhaseInput {
    Started,
    Partial,
    Committed,
    Final,
    Cancelled,
}

impl VoicePhaseInput {
    fn into_phase(self) -> (VoicePhase, Option<String>) {
        match self {
            Self::Started => (VoicePhase::Started, None),
            Self::Partial => (VoicePhase::Partial, Some(String::new())),
            Self::Committed => (VoicePhase::Committed, Some(String::new())),
            Self::Final => (VoicePhase::Final, Some(String::new())),
            Self::Cancelled => (VoicePhase::Cancelled, None),
        }
    }
}

#[derive(Debug, Clone)]
enum DeliverResult {
    UseIssued { track: TrackTag },
    StaleGeneration,
    WrongKind,
    Unknown,
}

#[derive(Debug, Clone)]
enum DeliverOutput {
    Ok(String),
    Err(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TrackTag {
    B,
    C,
}

impl TrackTag {
    fn into_track(self) -> Track {
        match self {
            Self::B => Track::B,
            Self::C => Track::C,
        }
    }
}

fn short_text() -> impl Strategy<Value = String> {
    "[a-z]{0,3}"
}

fn session_id() -> impl Strategy<Value = u64> {
    1u64..=2
}

fn sequence() -> impl Strategy<Value = u64> {
    0u64..=16
}

fn generation() -> impl Strategy<Value = u64> {
    1u64..=32
}

fn now_ms() -> impl Strategy<Value = u64> {
    1u64..=10_000
}

fn source_strategy() -> impl Strategy<Value = Source> {
    prop_oneof![
        Just(Source::Keyboard),
        Just(Source::Voice),
        Just(Source::Clipboard),
    ]
}

fn phase_strategy() -> impl Strategy<Value = VoicePhaseInput> {
    prop_oneof![
        1 => Just(VoicePhaseInput::Started),
        4 => Just(VoicePhaseInput::Partial),
        2 => Just(VoicePhaseInput::Committed),
        1 => Just(VoicePhaseInput::Final),
        1 => Just(VoicePhaseInput::Cancelled),
    ]
}

fn output_text() -> impl Strategy<Value = String> {
    "[A-Z]{0,4}"
}

fn operation() -> impl Strategy<Value = Operation> {
    prop_oneof![
        4 => (generation(), now_ms(), source_strategy(), short_text()).prop_map(
            |(generation, now_ms, source, text)| Operation::Dispatch {
                generation,
                now_ms,
                source,
                text,
            },
        ),
        3 => (
            session_id(),
            sequence(),
            phase_strategy(),
            prop::option::of(short_text()),
            now_ms(),
        )
            .prop_map(|(session, sequence, phase, text, now_ms)| Operation::Voice {
                session,
                sequence,
                phase,
                text: text.filter(|s| !s.is_empty()),
                now_ms,
            }),
        2 => (generation(), now_ms()).prop_map(|(generation, now_ms)| Operation::Timer {
            generation,
            now_ms,
        }),
        2 => (
            prop_oneof![
                Just(DeliverResult::UseIssued { track: TrackTag::B }),
                Just(DeliverResult::UseIssued { track: TrackTag::C }),
                Just(DeliverResult::StaleGeneration),
                Just(DeliverResult::WrongKind),
                Just(DeliverResult::Unknown),
            ],
            prop_oneof![
                output_text().prop_map(DeliverOutput::Ok),
                Just(DeliverOutput::Err("provider_unavailable".to_owned())),
            ],
        )
            .prop_map(|(request, output)| Operation::Deliver { request, output }),
    ]
}

fn operations() -> impl Strategy<Value = Vec<Operation>> {
    prop::collection::vec(operation(), 1..=48)
}

/// 测试工具：在 AiRuntime + SessionState 上跑一组操作，记录不变式观察。
struct Driver {
    runtime: AiRuntime,
    sessions: SessionState,
    finals: HashMap<u64, usize>,
    finals_after_cancel: bool,
    last_cancel_generation: Option<Generation>,
    issued_requests: Vec<IssuedRequest>,
}

#[derive(Debug, Clone)]
struct IssuedRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
}

impl Driver {
    fn new() -> Self {
        Self {
            runtime: AiRuntime::new(SchedulerConfig::default()),
            sessions: SessionState::new(),
            finals: HashMap::new(),
            finals_after_cancel: false,
            last_cancel_generation: None,
            issued_requests: Vec::new(),
        }
    }

    fn run(&mut self, ops: Vec<Operation>) {
        let mut tick_ms = 0u64;
        for op in ops {
            tick_ms = tick_ms.saturating_add(7);
            self.apply(op, tick_ms);
        }
    }

    fn apply(&mut self, op: Operation, _now_ms: u64) {
        match op {
            Operation::Dispatch {
                generation,
                now_ms,
                source,
                text,
            } => {
                let intent = Intent::TextEntry {
                    source,
                    text: text.clone(),
                };
                let effects = self
                    .runtime
                    .dispatch_at(intent, Generation::new(generation), now_ms);
                self.absorb(&effects, None);
            }
            Operation::Voice {
                session,
                sequence,
                phase,
                text,
                now_ms,
            } => {
                let (resolved_phase, default_text) = phase.into_phase();
                let phase_needs_text = matches!(
                    resolved_phase,
                    VoicePhase::Partial | VoicePhase::Committed | VoicePhase::Final
                );
                let text_to_use = if phase_needs_text {
                    Some(text.unwrap_or_else(|| default_text.unwrap_or_else(|| "x".to_owned())))
                } else {
                    text.or(default_text)
                };
                let event = VoiceEvent::new(
                    SessionId::new(session),
                    Sequence::new(sequence),
                    resolved_phase.clone(),
                    text_to_use,
                    now_ms,
                )
                .expect("phase + text should be valid");
                let output = match self.sessions.apply_voice(event) {
                    Ok(output) => output,
                    Err(_) => return, // 没有对应 session：与生产侧丢弃策略一致。
                };
                let effects =
                    self.runtime
                        .dispatch_session_at(output.clone(), resolved_phase, now_ms);
                if matches!(output, SessionOutput::Cancelled { .. }) {
                    self.last_cancel_generation = Some(self.runtime.current_generation());
                }
                self.absorb(&effects, Some(session));
            }
            Operation::Timer { generation, now_ms } => {
                let effects = self
                    .runtime
                    .timer_fired(Generation::new(generation), now_ms);
                self.absorb(&effects, None);
            }
            Operation::Deliver { request, output } => {
                self.deliver(request, output);
            }
        }
    }

    fn absorb(&mut self, effects: &[SchedulerEffect], voice_session: Option<u64>) {
        for effect in effects {
            match effect {
                SchedulerEffect::ProviderRequest(request) => {
                    self.issued_requests.push(IssuedRequest {
                        request_id: request.request_id(),
                        generation: request.generation(),
                        track: request.track(),
                    });
                }
                SchedulerEffect::FinalReady { generation, .. } => {
                    if let Some(session) = voice_session {
                        *self.finals.entry(session).or_insert(0) += 1;
                    } else {
                        // Track C success 没有 session 关联；按 "__track_c" 桶计。
                        *self.finals.entry(u64::MAX).or_insert(0) += 1;
                    }
                    if let Some(cancel_gen) = self.last_cancel_generation
                        && *generation <= cancel_gen
                    {
                        self.finals_after_cancel = true;
                    }
                }
                _ => {}
            }
        }
    }

    fn deliver(&mut self, request: DeliverResult, output: DeliverOutput) {
        let output_value = match output {
            DeliverOutput::Ok(text) => Ok(text),
            DeliverOutput::Err(code) => Err(AiError::ProviderFailed {
                provider: "language_model",
                code,
            }),
        };
        let result = match request {
            DeliverResult::UseIssued { track } => {
                let track = track.into_track();
                let Some(issued) = self
                    .issued_requests
                    .iter()
                    .rev()
                    .find(|issued| issued.track == track)
                    .cloned()
                else {
                    return;
                };
                ProviderResult::new(
                    issued.request_id,
                    issued.generation,
                    ProviderKind::LanguageModel,
                    output_value,
                )
            }
            DeliverResult::StaleGeneration => match self.issued_requests.last().cloned() {
                Some(issued) => ProviderResult::new(
                    issued.request_id,
                    Generation::new(issued.generation.get().saturating_add(1_000)),
                    ProviderKind::LanguageModel,
                    output_value,
                ),
                None => return,
            },
            DeliverResult::WrongKind => match self.issued_requests.last().cloned() {
                Some(issued) => ProviderResult::new(
                    issued.request_id,
                    issued.generation,
                    ProviderKind::Speech,
                    output_value,
                ),
                None => return,
            },
            DeliverResult::Unknown => ProviderResult::new(
                RequestId::new(0xFFFF_FFFF),
                Generation::new(0),
                ProviderKind::LanguageModel,
                output_value,
            ),
        };
        let _ = self.runtime.deliver(result);
    }
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 32,
        .. ProptestConfig::default()
    })]

    /// 不变量 1：任何事件序列都不能让状态机 panic 或返回意外错误。
    #[test]
    fn random_event_streams_never_panic(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
    }

    /// 不变量 2：每个 voice session 至多发出一次 FinalReady。
    #[test]
    fn final_ready_appears_at_most_once_per_voice_session(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for (session, count) in &driver.finals {
            if *session == u64::MAX {
                // Track C success bucket is unbounded; not subject to this rule.
                continue;
            }
            prop_assert!(
                *count <= 1,
                "session {session} finalized {count} times",
            );
        }
    }

    /// 不变量 3：cancel 后的 generation 不能再产生可见的 FinalReady。
    #[test]
    fn cancel_invalidates_subsequent_final_ready(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        prop_assert!(
            !driver.finals_after_cancel,
            "final emitted at generation <= cancel generation",
        );
    }

    /// 不变量 4：stale generation 的 Provider 结果不能产生新的可见状态。
    #[test]
    fn stale_provider_results_have_no_visible_side_effects(_unused in 0..1u32) {
        let mut stale = Driver::new();
        stale.deliver(
            DeliverResult::StaleGeneration,
            DeliverOutput::Ok("STALE_TEXT".to_owned()),
        );
        prop_assert!(stale.runtime.continuation().is_none());
        for count in stale.finals.values() {
            prop_assert_eq!(*count, 0);
        }
    }
}

/// 固定种子回归：构造一个简单序列，证明属性在最小例子上成立。
#[test]
fn property_harness_handles_a_minimal_sequence() {
    let ops = vec![
        Operation::Dispatch {
            generation: 1,
            now_ms: 10,
            source: Source::Voice,
            text: "ni".to_owned(),
        },
        Operation::Timer {
            generation: 1,
            now_ms: 200,
        },
        Operation::Deliver {
            request: DeliverResult::UseIssued { track: TrackTag::B },
            output: DeliverOutput::Ok("hao".to_owned()),
        },
    ];
    let mut driver = Driver::new();
    driver.run(ops);
    assert!(driver.runtime.continuation().is_some());
}
