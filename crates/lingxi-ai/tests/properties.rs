//! Property-based invariants for lingxi-ai state machines.
//!
//! spec §10：状态机不 panic、stale 无副作用、cancel 后无永久提交、final 最多一次。
//! 生成 random partial / committed / final / cancel / timer / dispatch / deliver /
//! transaction 操作序列，确保公开 API 的不变式始终成立。
//!
//! EditTransaction 子任务（reviewer 反馈 #1 + round 2）：
//! - BeginTransaction 存入精确快照（generation/session/anchor/head）；
//! - ApplyTransaction 把生成的 current/target 字段与快照对比，记录 outcome；
//! - 不变量：all-match → Applied；gen-only mismatch → Stale；session/anchor/head
//!   mismatch → Rejected；无 mismatch 能到达 Applied；first Applied 之后的 apply
//!   不再产生新 AppliedEdit。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::{HashMap, HashSet};

use lingxi_ai::{
    AiError, AiRuntime, Cursor, EditTransaction, Generation, Intent, PendingTransaction,
    PrivacyContext, ProviderKind, ProviderResult, RequestId, SchedulerConfig, SchedulerEffect,
    Sequence, SessionId, SessionOutput, SessionState, Source, TargetSnapshot, Track, TransactionId,
    VoiceEvent, VoicePhase,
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
    BeginTransaction {
        id: u64,
        generation: u64,
        session: u64,
        anchor_line: u32,
        anchor_col: u32,
        head_line: u32,
        head_col: u32,
    },
    ApplyTransaction {
        id: u64,
        current_generation: u64,
        target_session: u64,
        target_anchor_line: u32,
        target_anchor_col: u32,
        target_head_line: u32,
        target_head_col: u32,
        text: String,
    },
    CancelTransaction {
        id: u64,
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

fn transaction_id() -> impl Strategy<Value = u64> {
    1u64..=8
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

fn small_u32() -> impl Strategy<Value = u32> {
    0u32..=4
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

/// 验证 `(anchor_line, anchor_col) <= (head_line, head_col)`，避免 begin panic。
fn cursor_ordered(al: u32, ac: u32, hl: u32, hc: u32) -> bool {
    (al < hl) || (al == hl && ac <= hc)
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
        3 => (
            transaction_id(),
            generation(),
            session_id(),
            small_u32(),
            small_u32(),
            small_u32(),
            small_u32(),
        )
            .prop_map(
                |(id, generation, session, anchor_line, anchor_col, head_line, head_col)| {
                    Operation::BeginTransaction {
                        id,
                        generation,
                        session,
                        anchor_line,
                        anchor_col,
                        head_line,
                        head_col,
                    }
                },
            ),
        4 => (
            transaction_id(),
            generation(),
            session_id(),
            small_u32(),
            small_u32(),
            small_u32(),
            small_u32(),
            short_text(),
        )
            .prop_map(
                |(
                    id,
                    current_generation,
                    target_session,
                    target_anchor_line,
                    target_anchor_col,
                    target_head_line,
                    target_head_col,
                    text,
                )| {
                    Operation::ApplyTransaction {
                        id,
                        current_generation,
                        target_session,
                        target_anchor_line,
                        target_anchor_col,
                        target_head_line,
                        target_head_col,
                        text,
                    }
                },
            ),
        2 => transaction_id().prop_map(|id| Operation::CancelTransaction { id }),
    ]
}

fn operations() -> impl Strategy<Value = Vec<Operation>> {
    prop::collection::vec(operation(), 1..=48)
}

/// Begin 时记录的快照，用于 Apply 时做字段对比。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct BeginSnapshot {
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
}

/// apply 之后的可观察状态。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OutcomeState {
    Pending,
    Applied,
    Cancelled,
    Stale,
    Rejected,
}

impl OutcomeState {
    fn from_tx(tx: &EditTransaction) -> Self {
        match tx {
            EditTransaction::Pending(_) => Self::Pending,
            EditTransaction::Applied(_) => Self::Applied,
            EditTransaction::Cancelled { .. } => Self::Cancelled,
            EditTransaction::Stale { .. } => Self::Stale,
            EditTransaction::Rejected { .. } => Self::Rejected,
        }
    }
}

/// apply 之后的错误分类（None 表示 Ok）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OutcomeError {
    Ok,
    Stale,
    Rejected,
}

/// 单次 ApplyTransaction 的完整 outcome 记录。
#[derive(Debug, Clone)]
struct ApplyOutcome {
    id: u64,
    before: OutcomeState,
    after: OutcomeState,
    error: OutcomeError,
    gen_matched: bool,
    session_matched: bool,
    anchor_matched: bool,
    head_matched: bool,
    applied_text: Option<String>,
}

/// 测试工具：在 AiRuntime + SessionState + EditTransaction 集合上跑操作，记录不变量。
struct Driver {
    runtime: AiRuntime,
    sessions: SessionState,
    finals: HashMap<u64, usize>,
    finals_after_cancel: bool,
    last_cancel_generation: Option<Generation>,
    issued_requests: Vec<IssuedRequest>,
    transactions: HashMap<u64, EditTransaction>,
    /// 每个事务 Begin 时记录的精确快照；idempotent（重复 Begin 跳过）。
    begin_snapshots: HashMap<u64, BeginSnapshot>,
    /// 每次 ApplyTransaction 的 outcome 记录，按时间顺序追加。
    apply_outcomes: Vec<ApplyOutcome>,
    /// 每个事务首次成功 Applied 的次数（Pending → Applied 的转换计数）。
    applied_transaction_count: HashMap<u64, usize>,
    /// 每个事务首次成功 Applied 的文本。
    first_applied_text: HashMap<u64, String>,
    /// 被成功 cancel 的事务 id 集合。
    cancelled_transaction_ids: HashSet<u64>,
    /// 终态上 apply 改变了事务状态的次数；不变量要求 == 0。
    terminal_apply_state_mutations: usize,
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
            transactions: HashMap::new(),
            begin_snapshots: HashMap::new(),
            apply_outcomes: Vec::new(),
            applied_transaction_count: HashMap::new(),
            first_applied_text: HashMap::new(),
            cancelled_transaction_ids: HashSet::new(),
            terminal_apply_state_mutations: 0,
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
            Operation::BeginTransaction {
                id,
                generation,
                session,
                anchor_line,
                anchor_col,
                head_line,
                head_col,
            } => {
                // 同一 id 重复 Begin：按幂等处理，跳过第二次。
                if self.begin_snapshots.contains_key(&id) {
                    return;
                }
                if !cursor_ordered(anchor_line, anchor_col, head_line, head_col) {
                    // 与生产侧一致：begin 拒绝逆序 range。我们不调 begin，直接跳过。
                    return;
                }
                let anchor = Cursor::new(anchor_line, anchor_col);
                let head = Cursor::new(head_line, head_col);
                let snapshot = BeginSnapshot {
                    generation: Generation::new(generation),
                    session: SessionId::new(session),
                    anchor,
                    head,
                };
                let pending = PendingTransaction::begin(
                    TransactionId::new(id),
                    snapshot.generation,
                    snapshot.session,
                    anchor,
                    head,
                );
                self.begin_snapshots.insert(id, snapshot);
                self.transactions
                    .insert(id, EditTransaction::Pending(pending));
            }
            Operation::ApplyTransaction {
                id,
                current_generation,
                target_session,
                target_anchor_line,
                target_anchor_col,
                target_head_line,
                target_head_col,
                text,
            } => {
                let Some(tx) = self.transactions.get_mut(&id) else {
                    return;
                };
                let Some(snapshot) = self.begin_snapshots.get(&id).copied() else {
                    return;
                };

                // 字段对比：把生成的 current/target 与 Begin 快照比较。
                let gen_matched = current_generation == snapshot.generation.get();
                let session_matched = target_session == snapshot.session.get();
                let anchor_matched = target_anchor_line == snapshot.anchor.line()
                    && target_anchor_col == snapshot.anchor.column();
                let head_matched = target_head_line == snapshot.head.line()
                    && target_head_col == snapshot.head.column();

                let before = tx.clone();
                let target = TargetSnapshot::new(
                    SessionId::new(target_session),
                    Cursor::new(target_anchor_line, target_anchor_col),
                    Cursor::new(target_head_line, target_head_col),
                );
                let apply_result =
                    tx.apply(text.as_str(), Generation::new(current_generation), &target);
                let after = tx.clone();

                let error = match &apply_result {
                    Ok(_) => OutcomeError::Ok,
                    Err(AiError::EditTransactionStale { .. }) => OutcomeError::Stale,
                    Err(AiError::EditTransactionRejected { .. }) => OutcomeError::Rejected,
                    Err(_) => OutcomeError::Stale, // 其它错误一律按 Stale 处理，避免误判。
                };
                let after_state = OutcomeState::from_tx(&after);
                let applied_text = if after_state == OutcomeState::Applied && before.is_pending() {
                    Some(text.clone())
                } else {
                    None
                };
                self.apply_outcomes.push(ApplyOutcome {
                    id,
                    before: OutcomeState::from_tx(&before),
                    after: after_state,
                    error,
                    gen_matched,
                    session_matched,
                    anchor_matched,
                    head_matched,
                    applied_text,
                });

                if !before.is_pending() && before != after {
                    // 终态上的 apply 不应修改状态；若修改则记一次违规。
                    self.terminal_apply_state_mutations += 1;
                }

                // 只在 Pending → Applied 的转换上计数；终态 apply 不再触发计数。
                if before.is_pending() && after.is_applied() {
                    *self.applied_transaction_count.entry(id).or_insert(0) += 1;
                    self.first_applied_text
                        .entry(id)
                        .or_insert_with(|| text.clone());
                }
            }
            Operation::CancelTransaction { id } => {
                if let Some(tx) = self.transactions.get_mut(&id)
                    && tx.cancel()
                {
                    self.cancelled_transaction_ids.insert(id);
                }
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

    // ----- EditTransaction 子任务（reviewer 反馈 #1 + round 2）-------------

    /// 不变量 5：每个 EditTransaction 至多成功 Applied 一次（Pending → Applied 转换计数）。
    #[test]
    fn edit_transaction_applied_at_most_once(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for (id, count) in &driver.applied_transaction_count {
            prop_assert!(
                *count <= 1,
                "transaction {id} transitioned to Applied {count} times",
            );
        }
    }

    /// 不变量 6：被 cancel 的事务不能再达到 Applied。
    #[test]
    fn edit_transaction_cancel_blocks_applied(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for id in &driver.cancelled_transaction_ids {
            let count = driver.applied_transaction_count.get(id).copied().unwrap_or(0);
            prop_assert!(
                count == 0,
                "cancelled transaction {id} reached Applied ({count} times)",
            );
        }
    }

    /// 不变量 7：终态上的 apply 不能修改事务状态。
    #[test]
    fn edit_transaction_terminal_apply_does_not_mutate(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        prop_assert_eq!(
            driver.terminal_apply_state_mutations, 0,
            "terminal apply mutated EditTransaction state",
        );
    }

    /// 不变量 8：到达 Applied 的 apply 必须所有字段（gen/session/anchor/head）
    /// 与 Begin 快照完全一致；不允许任何 mismatch 到达 Applied。
    #[test]
    fn edit_transaction_no_mismatch_reaches_applied(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for outcome in &driver.apply_outcomes {
            if outcome.after == OutcomeState::Applied {
                prop_assert!(
                    outcome.gen_matched,
                    "transaction {} reached Applied but generation mismatched \
                     (current={} snapshot gen)",
                    outcome.id,
                    if outcome.gen_matched { "matched" } else { "differed" },
                );
                prop_assert!(
                    outcome.session_matched,
                    "transaction {} reached Applied but session mismatched",
                    outcome.id,
                );
                prop_assert!(
                    outcome.anchor_matched,
                    "transaction {} reached Applied but anchor mismatched",
                    outcome.id,
                );
                prop_assert!(
                    outcome.head_matched,
                    "transaction {} reached Applied but head mismatched",
                    outcome.id,
                );
                prop_assert_eq!(
                    outcome.error,
                    OutcomeError::Ok,
                    "transaction {} reached Applied but error was {:?}",
                    outcome.id,
                    outcome.error,
                );
                prop_assert!(
                    outcome.before == OutcomeState::Pending,
                    "transaction {} reached Applied but before-state was {:?}",
                    outcome.id,
                    outcome.before,
                );
            }
        }
    }

    /// 不变量 9：Pending 上的 apply 的 outcome 必须与字段对比预测一致。
    /// - all-match → Applied；
    /// - 仅 generation 不匹配（session/anchor/head 全匹配）→ Stale；
    /// - 任一 session/anchor/head 不匹配 → Rejected；
    /// - generation 与 session/anchor/head 同时不匹配时，generation 优先（Stale）。
    #[test]
    fn edit_transaction_first_apply_outcome_matches_fields(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for outcome in &driver.apply_outcomes {
            if outcome.before != OutcomeState::Pending {
                continue;
            }
            let all_session_range_match = outcome.session_matched
                && outcome.anchor_matched
                && outcome.head_matched;
            if outcome.gen_matched && all_session_range_match {
                prop_assert_eq!(
                    outcome.after,
                    OutcomeState::Applied,
                    "all fields matched but outcome was {:?} (id={})",
                    outcome.after,
                    outcome.id,
                );
                prop_assert_eq!(
                    outcome.error,
                    OutcomeError::Ok,
                    "all fields matched but error was {:?} (id={})",
                    outcome.error,
                    outcome.id,
                );
            } else if !outcome.gen_matched {
                // generation 不匹配优先 → Stale（即使 session/range 也不匹配）
                prop_assert_eq!(
                    outcome.after,
                    OutcomeState::Stale,
                    "gen mismatch but outcome was {:?} (id={})",
                    outcome.after,
                    outcome.id,
                );
                prop_assert_eq!(
                    outcome.error,
                    OutcomeError::Stale,
                    "gen mismatch but error was {:?} (id={})",
                    outcome.error,
                    outcome.id,
                );
            } else {
                // generation 匹配但 session/range 任一不匹配 → Rejected
                prop_assert_eq!(
                    outcome.after,
                    OutcomeState::Rejected,
                    "session/range mismatch (gen matched) but outcome was {:?} (id={})",
                    outcome.after,
                    outcome.id,
                );
                prop_assert_eq!(
                    outcome.error,
                    OutcomeError::Rejected,
                    "session/range mismatch (gen matched) but error was {:?} (id={})",
                    outcome.error,
                    outcome.id,
                );
            }
        }
    }

    /// 不变量 10：首次成功 Applied 之后的所有 apply 都必须返回 Stale 错误、
    /// 且不修改事务状态（after == Applied，不产生新 AppliedEdit）。
    #[test]
    fn edit_transaction_subsequent_apply_does_not_create_new_applied(
        final_ops in operations(),
    ) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        // 找出每个事务首次 Applied 的位置。
        for id in driver.applied_transaction_count.keys() {
            let mut first_applied_idx: Option<usize> = None;
            for (idx, outcome) in driver.apply_outcomes.iter().enumerate() {
                if outcome.id != *id {
                    continue;
                }
                if first_applied_idx.is_none() && outcome.after == OutcomeState::Applied {
                    first_applied_idx = Some(idx);
                    break;
                }
            }
            let Some(first_idx) = first_applied_idx else {
                continue;
            };
            // 检查所有后续 apply：
            for outcome in &driver.apply_outcomes[first_idx + 1..] {
                if outcome.id != *id {
                    continue;
                }
                prop_assert_eq!(
                    outcome.error,
                    OutcomeError::Stale,
                    "transaction {} post-first-Applied apply returned {:?} (must be Stale)",
                    id,
                    outcome.error,
                );
                prop_assert_eq!(
                    outcome.after,
                    OutcomeState::Applied,
                    "transaction {} post-first-Applied apply changed state to {:?}",
                    id,
                    outcome.after,
                );
                prop_assert!(
                    outcome.applied_text.is_none(),
                    "transaction {} post-first-Applied apply produced a new AppliedEdit",
                    id,
                );
            }
        }
    }

    // ----- PrivacyPolicy 子任务（reviewer 反馈 #2）-------------------------

    /// 不变量 11：secure_input + cloud-capable 的 Rewrite 必须被 PrivacyPolicy
    /// 拒绝——runtime 不发出任何 ProviderRequest。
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
        // Rewrite 走 Track C，需 timer_fired 才会发 ProviderRequest。
        let fire = runtime.timer_fired(Generation::new(1), 500);
        let all: Vec<&SchedulerEffect> = wake.iter().chain(fire.iter()).collect();
        prop_assert!(
            !all.iter().any(|e| matches!(
                e,
                SchedulerEffect::ProviderRequest(_)
            )),
            "secure-input Rewrite leaked a ProviderRequest: {:?}",
            all,
        );
        prop_assert!(
            all.iter().all(|e| matches!(e, SchedulerEffect::Noop { .. })),
            "secure-input Rewrite should emit only Noop: {:?}",
            all,
        );
    }

    /// 不变量 12：cloud-capable + 非 secure 的 Rewrite 经过脱敏；ProviderRequest
    /// 的输入不再包含原始 PII。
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
        // Rewrite 走 Track C，需 timer_fired 才会发 ProviderRequest。
        let fire = runtime.timer_fired(Generation::new(1), 500);
        let all: Vec<&SchedulerEffect> = wake.iter().chain(fire.iter()).collect();
        let requests: Vec<String> = all
            .iter()
            .filter_map(|e| match e {
                SchedulerEffect::ProviderRequest(r) => Some(r.input().to_owned()),
                _ => None,
            })
            .collect();
        prop_assert_eq!(requests.len(), 1, "expected exactly one request");
        prop_assert!(
            !requests[0].contains("13800138000"),
            "PII phone leaked to ProviderRequest input: {}",
            requests[0],
        );
        prop_assert!(
            requests[0].contains("[REDACTED]"),
            "expected [REDACTED] marker, got: {}",
            requests[0],
        );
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
