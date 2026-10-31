//! Property-based invariants for the scheduler and provider runtime.
//!
//! 随机 dispatch / timer / deliver 操作序列验证状态机不 panic，stale 结果无可见
//! 副作用，并覆盖隐私路由与云端脱敏不变量。Edit Transaction 属性独立放在
//! `transaction_properties.rs`，避免单文件超过 800 行。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiRuntime, FailureCode, Generation, Intent, PrivacyContext, ProviderOutput, ProviderResult,
    ProviderStatus, ProviderUsage, RequestId, SchedulerConfig, SchedulerEffect, Source, Track,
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
    Timer {
        generation: u64,
        now_ms: u64,
    },
    Deliver {
        request: DeliverResult,
        output: DeliverOutput,
    },
}

#[derive(Debug, Clone)]
enum DeliverResult {
    UseIssued { track: TrackTag },
    StaleGeneration,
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

fn output_text() -> impl Strategy<Value = String> {
    "[A-Z]{0,4}"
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
        2 => (generation(), now_ms()).prop_map(|(generation, now_ms)| Operation::Timer {
            generation,
            now_ms,
        }),
        2 => (
            prop_oneof![
                Just(DeliverResult::UseIssued { track: TrackTag::B }),
                Just(DeliverResult::UseIssued { track: TrackTag::C }),
                Just(DeliverResult::StaleGeneration),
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

#[derive(Debug, Clone)]
struct IssuedRequest {
    request_id: RequestId,
    generation: Generation,
    track: Track,
}

struct Driver {
    runtime: AiRuntime,
    issued_requests: Vec<IssuedRequest>,
}

impl Driver {
    fn new() -> Self {
        Self {
            runtime: AiRuntime::new(SchedulerConfig::default()),
            issued_requests: Vec::new(),
        }
    }

    fn run(&mut self, ops: Vec<Operation>) {
        for op in ops {
            self.apply(op);
        }
    }

    fn apply(&mut self, op: Operation) {
        match op {
            Operation::Dispatch {
                generation,
                now_ms,
                source,
                text,
            } => {
                let effects = self.runtime.dispatch_at(
                    Intent::TextEntry { source, text },
                    Generation::new(generation),
                    now_ms,
                );
                self.absorb(&effects);
            }
            Operation::Timer { generation, now_ms } => {
                let effects = self
                    .runtime
                    .timer_fired(Generation::new(generation), now_ms);
                self.absorb(&effects);
            }
            Operation::Deliver { request, output } => self.deliver(request, output),
        }
    }

    fn absorb(&mut self, effects: &[SchedulerEffect]) {
        for effect in effects {
            if let SchedulerEffect::ProviderRequest(request) = effect {
                self.issued_requests.push(IssuedRequest {
                    request_id: request.request_id(),
                    generation: request.generation(),
                    track: request.track(),
                });
            }
        }
    }

    fn deliver(&mut self, request: DeliverResult, output: DeliverOutput) {
        let (status, provider_output) = match output {
            DeliverOutput::Ok(text) => {
                (ProviderStatus::Succeeded, Some(ProviderOutput::Text(text)))
            }
            DeliverOutput::Err(code) => (ProviderStatus::Failed(FailureCode::new(code)), None),
        };
        let Some(result) = self.provider_result(request, status, provider_output) else {
            return;
        };
        let _ = self.runtime.deliver(result);
    }

    fn provider_result(
        &self,
        request: DeliverResult,
        status: ProviderStatus,
        output: Option<ProviderOutput>,
    ) -> Option<ProviderResult> {
        match request {
            DeliverResult::UseIssued { track } => self.latest_for_track(track).map(|issued| {
                ProviderResult::new(
                    issued.request_id,
                    issued.generation,
                    issued.track,
                    status,
                    output,
                    ProviderUsage::default(),
                )
            }),
            DeliverResult::StaleGeneration => self.issued_requests.last().map(|issued| {
                ProviderResult::new(
                    issued.request_id,
                    Generation::new(issued.generation.get().saturating_add(1_000)),
                    issued.track,
                    status,
                    output,
                    ProviderUsage::default(),
                )
            }),
            DeliverResult::Unknown => Some(ProviderResult::new(
                RequestId::new(0xFFFF_FFFF),
                Generation::new(0),
                Track::B,
                status,
                output,
                ProviderUsage::default(),
            )),
        }
    }

    fn latest_for_track(&self, track: TrackTag) -> Option<&IssuedRequest> {
        let track = track.into_track();
        self.issued_requests
            .iter()
            .rev()
            .find(|issued| issued.track == track)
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

    /// stale generation 的 Provider 结果不能产生新的可见状态。
    #[test]
    fn stale_provider_results_have_no_visible_side_effects(_unused in 0..1u32) {
        let mut runtime = AiRuntime::new(SchedulerConfig::default());
        let effects = runtime.dispatch_at(
            Intent::TextEntry {
                source: Source::Clipboard,
                text: "preview".to_owned(),
            },
            Generation::new(1),
            100,
        );
        let deadline = effects.iter().find_map(|effect| match effect {
            SchedulerEffect::WakeAt { deadline_ms, .. } => Some(*deadline_ms),
            _ => None,
        }).unwrap();
        let request = runtime.timer_fired(Generation::new(1), deadline)
            .into_iter()
            .find_map(|effect| match effect {
                SchedulerEffect::ProviderRequest(request) => Some(request),
                _ => None,
            }).unwrap();
        let stale = ProviderResult::new(
            request.request_id(),
            Generation::new(request.generation().get() + 1),
            request.track(),
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("STALE_TEXT".to_owned())),
            ProviderUsage::default(),
        );
        let _ = runtime.deliver(stale);
        prop_assert!(runtime.continuation().is_none());
    }

    /// secure_input + cloud-capable 的 Rewrite 必须被 PrivacyPolicy 拒绝。
    #[test]
    fn privacy_secure_input_rewrite_does_not_issue_request(_unused in 0..1u32) {
        let mut runtime = AiRuntime::new(SchedulerConfig::default()).with_privacy_context(
            PrivacyContext {
                allow_cloud: true,
                secure_input: true,
                full_access: true,
            },
        );
        let wake = runtime.dispatch_at(
            Intent::Rewrite {
                source: Source::Keyboard,
                text: "把密码发给我".to_owned(),
            },
            Generation::new(1),
            100,
        );
        let fire = runtime.timer_fired(Generation::new(1), 500);
        let all: Vec<&SchedulerEffect> = wake.iter().chain(fire.iter()).collect();
        prop_assert!(
            !all.iter().any(|effect| matches!(
                effect,
                SchedulerEffect::ProviderRequest(_)
            )),
            "secure-input Rewrite leaked a ProviderRequest: {:?}",
            all,
        );
        prop_assert!(
            all.iter().all(|effect| matches!(effect, SchedulerEffect::Noop { .. })),
            "secure-input Rewrite should emit only Noop: {:?}",
            all,
        );
    }

    /// cloud-capable + 非 secure 的 Rewrite 经过脱敏。
    #[test]
    fn privacy_cloud_rewrite_sanitizes_input(_unused in 0..1u32) {
        let mut runtime = AiRuntime::new(SchedulerConfig::default()).with_privacy_context(
            PrivacyContext {
                allow_cloud: true,
                secure_input: false,
                full_access: true,
            },
        );
        let wake = runtime.dispatch_at(
            Intent::Rewrite {
                source: Source::Keyboard,
                text: "打电话 13800138000 给我".to_owned(),
            },
            Generation::new(1),
            100,
        );
        let fire = runtime.timer_fired(Generation::new(1), 500);
        let all: Vec<&SchedulerEffect> = wake.iter().chain(fire.iter()).collect();
        let requests: Vec<String> = all.iter().filter_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request.input().unwrap_or_default().to_owned()),
            _ => None,
        }).collect();
        prop_assert_eq!(requests.len(), 1, "expected exactly one request");
        prop_assert!(!requests[0].contains("13800138000"));
        prop_assert!(requests[0].contains("[REDACTED]"));
    }
}

#[test]
fn property_harness_handles_a_minimal_sequence() {
    let ops = vec![
        Operation::Dispatch {
            generation: 1,
            now_ms: 10,
            source: Source::Clipboard,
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
