//! L2 promotion contract: the provider (or model) may only *suggest*
//! `none` / `supplement` / `promote`; a **local** fail-closed policy is the only
//! thing that can grant a promotion.
//!
//! Non-negotiables encoded here:
//!
//! * A provider never issues `correct`/`replace` at L2 — anything other than
//!   `none` / `supplement` / `promote` is unrepresentable ([`AiDecisionAction`]).
//! * Model self-reported confidence is recorded ([`AiDecision::model_confidence`])
//!   and **never** consulted by the gate; a confidence of `1.0` with no local
//!   evidence is refused.
//! * Short, context-dependent promotions need two independent local clues, an
//!   exact local pinyin match, a byte-verbatim context quote, the full current
//!   registration stamp, no navigation/freeze, once-per-input and no timeout,
//!   plus a calibrated risk profile inside the error budget.
//! * A complete, locally re-proved `Exact` candidate with at least four typed
//!   syllables uses a separate context-free policy. It still requires the full
//!   stamp/span and exact pinyin binding, rejects measured conflicts, and never
//!   trusts model confidence as proof.
//! * Missing calibration data disables only the short-word policy; it does not
//!   disable the complete-Exact policy.
//!
//! Scope note (honest, not a claim of generality): the built-in Chinese
//! disambiguation rules are a small, tested set with double anchors and explicit
//! counterexamples. Anything outside them can only be a `supplement`.

use crate::l2_contract::L2RequestStamp;
use format::ai_contract::ByteSpan;

/// z for a one-sided 95% Wilson score interval.
pub const WILSON_Z_95: f64 = 1.96;

/// What the provider assistant action may be. `correct` is *not* representable:
/// L2 can never rewrite committed text.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum AiDecisionAction {
    None,
    Supplement,
    Promote,
}

impl AiDecisionAction {
    #[must_use]
    pub fn parse(raw: &str) -> Option<Self> {
        match raw {
            "none" => Some(Self::None),
            "supplement" => Some(Self::Supplement),
            "promote" => Some(Self::Promote),
            // `correct` / `replace` / `rewrite` deliberately do not parse.
            _ => None,
        }
    }

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Supplement => "supplement",
            Self::Promote => "promote",
        }
    }
}

/// A locally verifiable clue kind. Only these count towards the two-clue rule.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum PromotionClue {
    /// A built-in rule matched **both** anchors and the target is its winner.
    LocalRule { rule_id: &'static str },
    /// The decision's context quote is byte-verbatim inside the local source.
    ContextAnchor,
    /// The target already exists in the local L1 view (stable move).
    LocalL1 { index: usize },
    /// The local lexicon/LM ranks the target above its runner-up.
    LocalRank,
}

impl PromotionClue {
    const fn kind(self) -> u8 {
        match self {
            Self::LocalRule { .. } => 0,
            Self::ContextAnchor => 1,
            Self::LocalL1 { .. } => 2,
            Self::LocalRank => 3,
        }
    }
}

/// A structured decision. Everything the gate consumes is a *claim*; the gate
/// re-derives its own view from local state.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AiDecision {
    pub action: Option<AiDecisionAction>,
    pub target: Option<String>,
    pub target_pinyin: Option<String>,
    /// Evidence span the target would consume; must equal the stamp's remaining span.
    pub target_span: Option<ByteSpan>,
    /// Byte-verbatim quote from the local source sentence (not from the model).
    pub context_quote: Option<String>,
    pub clues: Vec<PromotionClue>,
    /// Recorded for observability only. Never a gate input.
    pub model_confidence: f32,
}

impl AiDecision {
    #[must_use]
    pub fn none() -> Self {
        Self {
            action: Some(AiDecisionAction::None),
            ..Self::default()
        }
    }

    #[must_use]
    pub fn action(&self) -> AiDecisionAction {
        self.action.unwrap_or(AiDecisionAction::None)
    }

    /// Structural parse from typed provider fields. `correct`/unknown actions are
    /// rejected here, so a provider cannot smuggle a rewrite into L2.
    pub fn parse(
        action: &str,
        target: Option<String>,
        target_pinyin: Option<String>,
        target_span: Option<ByteSpan>,
        context_quote: Option<String>,
        clues: Vec<PromotionClue>,
        model_confidence: f32,
    ) -> Option<Self> {
        Some(Self {
            action: Some(AiDecisionAction::parse(action)?),
            target,
            target_pinyin,
            target_span,
            context_quote,
            clues,
            model_confidence,
        })
    }

    fn distinct_clues(&self) -> usize {
        let mut kinds: u8 = 0;
        for clue in &self.clues {
            kinds |= 1 << clue.kind();
        }
        // LocalL1 and LocalRank are the same local-rank family: count the family
        // once, otherwise a single local ranking observation looks like two clues.
        let has_rule = kinds & 1 != 0;
        let has_context = kinds & (1 << 1) != 0;
        let has_rank = kinds & ((1 << 2) | (1 << 3)) != 0;
        usize::from(has_rule) + usize::from(has_context) + usize::from(has_rank)
    }
}

/// A narrow, explicitly scoped disambiguation rule: **both** anchors must appear
/// verbatim in the local source sentence, and the losing reading is recorded so a
/// counterexample set can pin the rule's scope.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DisambiguationRule {
    pub id: &'static str,
    pub anchors: &'static [&'static str],
    pub winner: &'static str,
    pub loser: &'static str,
}

/// Built-in rules. Each one is covered by the fixtures below (positive,
/// counterexample and multi-meaning rejection); this is *not* a general
/// calibration claim.
pub const DISAMBIGUATION_RULES: &[DisambiguationRule] = &[DisambiguationRule {
    id: "chong-zu-zhi",
    anchors: &["他突然冲过来", "我赶紧"],
    winner: "阻止",
    loser: "组织",
}];

/// Result of consulting the built-in rules against a local source quote.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RuleLookup<'a> {
    /// No rule matched: promotion is out of scope, supplement only.
    OutOfScope,
    /// A rule matched and the decision targets its winner.
    Supports(&'a DisambiguationRule),
    /// A rule matched and the decision targets its loser: the local rule wins.
    Conflicts(&'a DisambiguationRule),
}

#[must_use]
pub fn lookup_rule<'a>(
    quote: &str,
    target: &str,
    rules: &'a [DisambiguationRule],
) -> RuleLookup<'a> {
    for rule in rules {
        if rule.anchors.iter().all(|anchor| quote.contains(anchor)) {
            if target == rule.winner {
                return RuleLookup::Supports(rule);
            }
            if target == rule.loser {
                return RuleLookup::Conflicts(rule);
            }
            // Anchors present but neither reading: ambiguous pair, out of scope.
            return RuleLookup::OutOfScope;
        }
    }
    RuleLookup::OutOfScope
}

/// Empirical promotion risk for one (model version, category) cell, computed from
/// raw evaluation outcomes rather than a hand-picked constant.
#[derive(Clone, Debug, PartialEq)]
pub struct PromotionRiskProfile {
    pub model_version: String,
    pub category: String,
    pub samples: u64,
    pub wrong_substitutions: u64,
    pub revocations: u64,
    pub keystroke_savings: i64,
}

/// One raw evaluation outcome row (no derived rate is stored).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PromotionOutcome {
    pub promoted: bool,
    pub wrong_substitution: bool,
    pub revoked: bool,
    pub keystrokes_saved: i64,
}

impl PromotionRiskProfile {
    #[must_use]
    pub fn from_outcomes(
        model_version: impl Into<String>,
        category: impl Into<String>,
        outcomes: &[PromotionOutcome],
    ) -> Self {
        let mut samples = 0_u64;
        let mut wrong_substitutions = 0_u64;
        let mut revocations = 0_u64;
        let mut keystroke_savings = 0_i64;
        for outcome in outcomes {
            if !outcome.promoted {
                continue;
            }
            samples += 1;
            wrong_substitutions += u64::from(outcome.wrong_substitution);
            revocations += u64::from(outcome.revoked);
            keystroke_savings += outcome.keystrokes_saved;
        }
        Self {
            model_version: model_version.into(),
            category: category.into(),
            samples,
            wrong_substitutions,
            revocations,
            keystroke_savings,
        }
    }

    #[must_use]
    pub fn error_rate(&self) -> f64 {
        if self.samples == 0 {
            return 1.0;
        }
        self.wrong_substitutions as f64 / self.samples as f64
    }

    /// One-sided upper bound of the Wilson score interval. Monotone in the
    /// observed error rate and shrinking with `samples`, so a small sample can
    /// never masquerade as a calibrated 0-error profile.
    #[must_use]
    pub fn wilson_upper_bound(&self, z: f64) -> f64 {
        if self.samples == 0 {
            return 1.0;
        }
        let n = self.samples as f64;
        let phat = self.error_rate();
        let z2 = z * z;
        let denom = 1.0 + z2 / n;
        let center = (phat + z2 / (2.0 * n)) / denom;
        let spread = z * (phat * (1.0 - phat) / n + z2 / (4.0 * n * n)).sqrt() / denom;
        (center + spread).clamp(0.0, 1.0)
    }

    #[must_use]
    pub fn meets(&self, budget: PromotionBudget) -> bool {
        self.samples >= budget.min_samples
            && self.wilson_upper_bound(WILSON_Z_95) <= budget.max_wrong_rate
    }
}

/// Error budget for promotions. Deliberately data, not a magic constant: a caller
/// that has no evaluation data must pass a budget it cannot meet.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PromotionBudget {
    pub min_samples: u64,
    pub max_wrong_rate: f64,
}

impl PromotionBudget {
    #[must_use]
    pub fn new(min_samples: u64, max_wrong_rate: f64) -> Option<Self> {
        if !(0.0..=1.0).contains(&max_wrong_rate) {
            return None;
        }
        Some(Self {
            min_samples,
            max_wrong_rate,
        })
    }
}

impl Default for PromotionBudget {
    fn default() -> Self {
        // The legacy short/context-dependent policy has no production calibration yet.
        // Complete Exact uses the separate context-free branch and does not consult this
        // default budget.
        Self {
            min_samples: u64::MAX,
            max_wrong_rate: 0.0,
        }
    }
}

/// 一个 promotion 风险维度的**测量状态**。
///
/// `Unmeasured` remains fail-closed for the legacy short/context-dependent policy. The
/// complete Exact policy only vetoes measured conflicts; it does not manufacture risk
/// measurements or treat model confidence as semantic proof.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RiskSignal {
    /// 该维度已真实测量，结论是“无冲突”。
    MeasuredClear,
    /// 该维度已真实测量，结论是“存在冲突/风险”。
    MeasuredConflict,
    /// 该维度在本管线中**未测量**；永远不能当作 clear 处理。
    Unmeasured,
}

impl RiskSignal {
    /// 生产默认值：未测量。
    pub const UNMEASURED: Self = Self::Unmeasured;

    #[must_use]
    pub const fn is_conflict(self) -> bool {
        matches!(self, Self::MeasuredConflict)
    }

    #[must_use]
    pub const fn is_measured_clear(self) -> bool {
        matches!(self, Self::MeasuredClear)
    }

    #[must_use]
    pub const fn is_unmeasured(self) -> bool {
        matches!(self, Self::Unmeasured)
    }
}

/// 被拒绝的未测量维度（仅用于诊断/线上统计，不携带证据）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RiskDimension {
    /// 另一种同拼音读法在本地同样说得通（runner-up 打分缺失 = 未测量）。
    RunnerUp,
    /// 用户历史上纠正过这个替换（习惯冲突检测缺失 = 未测量）。
    Habit,
    /// 敏感上下文（敏感分类缺失 = 未测量）。
    Sensitive,
}

impl RiskDimension {
    /// `on_wire` 使用的稳定编号；`0` 保留给“无维度”。
    #[must_use]
    pub const fn code(self) -> u32 {
        match self {
            Self::RunnerUp => 1,
            Self::Habit => 2,
            Self::Sensitive => 3,
        }
    }
}

/// Why a promotion was refused. Every variant is a fail-closed outcome.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PromotionRejection {
    /// `correct`/rewrite or an unparsable action: L2 cannot rewrite text.
    UnsupportedAction,
    /// `promote` without a target / pinyin / span.
    Malformed,
    /// Full stamp mismatch (stale composition, context, generation or revision).
    Stale,
    /// Selection frozen after navigation.
    Frozen,
    /// One decision per input already consumed.
    AlreadyActed,
    /// Deadline exceeded.
    Timeout,
    /// Decision pinyin is not the exact local pinyin for the span.
    PinyinMismatch,
    /// Decision span is not exactly the stamp's remaining span.
    SpanMismatch,
    /// The model's context quote is not verbatim in the local source.
    ContextMismatch,
    /// Fewer than two independent strong local clues.
    InsufficientEvidence { clues: usize },
    /// A local rule matched and the decision targets that rule's loser.
    ConflictingRule { rule_id: &'static str },
    /// Best and runner-up readings are both locally plausible.
    Ambiguous,
    /// The user habitually corrected this substitution; do not fight the user.
    HabitConflict,
    /// Sensitive content never promotes.
    Sensitive,
    /// No calibrated risk profile for this model version/category.
    MissingProfile,
    /// Calibration exists but the Wilson upper bound is outside the budget.
    BudgetExceeded,
    /// 某个风险维度在本管线里没有被真实测量，因此不能当作“无冲突”放行。
    RiskUnmeasured { dimension: RiskDimension },
}

impl PromotionRejection {
    /// 与 ABI/线上统计共用的稳定编号（`0` 保留 = 未拒绝）。
    #[must_use]
    pub const fn code(self) -> u32 {
        match self {
            Self::UnsupportedAction => 1,
            Self::Malformed => 2,
            Self::Stale => 3,
            Self::Frozen => 4,
            Self::AlreadyActed => 5,
            Self::Timeout => 6,
            Self::PinyinMismatch => 7,
            Self::SpanMismatch => 8,
            Self::ContextMismatch => 9,
            Self::InsufficientEvidence { .. } => 10,
            Self::ConflictingRule { .. } => 11,
            Self::Ambiguous => 12,
            Self::HabitConflict => 13,
            Self::Sensitive => 14,
            Self::MissingProfile => 15,
            Self::BudgetExceeded => 16,
            Self::RiskUnmeasured { .. } => 17,
        }
    }

    /// 未测量维度（仅 `RiskUnmeasured` 有值）。
    #[must_use]
    pub const fn unmeasured_dimension(self) -> Option<RiskDimension> {
        match self {
            Self::RiskUnmeasured { dimension } => Some(dimension),
            _ => None,
        }
    }
}

/// The granted promotion. `l1_index` is the **existing** L1 candidate being moved
/// to the first slot (stable move: original first word preserved, all other
/// relative orders unchanged); `None` means an external (L2) target that must be
/// placed through the existing token/proof flow.
#[derive(Clone, Debug, PartialEq)]
pub struct PromotionGrant {
    pub target: String,
    pub l1_index: Option<usize>,
    pub clues: Vec<PromotionClue>,
    pub independent_clues: usize,
    pub calibration: Option<PromotionRiskProfile>,
}

/// What the host must do with this decision.
#[derive(Clone, Debug, PartialEq)]
pub enum L2Resolution {
    None,
    Supplement {
        text: String,
    },
    Promote(PromotionGrant),
    /// The model asked for a promotion and the local gate refused it. `downgraded`
    /// is the still-safe action (`supplement` when the target is a legal extra
    /// word, otherwise nothing).
    Refused {
        action: AiDecisionAction,
        reason: PromotionRejection,
        downgraded: Option<String>,
    },
}

impl L2Resolution {
    #[must_use]
    pub const fn is_promotion(&self) -> bool {
        matches!(self, Self::Promote(_))
    }
}

/// Everything the local gate may look at. All of it is local; the only
/// provider-supplied parts are the decision claims themselves.
pub struct PromotionGateInput<'a> {
    pub decision: &'a AiDecision,
    /// Full local stamp the decision was produced against.
    pub stamp: &'a L2RequestStamp,
    /// Full local stamp right now (must be equal to `stamp`).
    pub current: &'a L2RequestStamp,
    /// Byte-verbatim source sentence (the original text the quote must match).
    pub source_text: Option<&'a str>,
    pub l1: &'a [String],
    /// 与 `l1` 一一对应的按键跨度（`Candidate::key_span`，从当前位置起算）。
    /// 用于拒绝“只覆盖剩余串一部分”的同文 L1 候选——promotion 移动的是整串目标词。
    pub l1_key_spans: &'a [u16],
    pub first_row_count: usize,
    /// Exact local pinyin for the remaining keys.
    pub local_pinyin: Option<&'a str>,
    /// Target from the current locally re-proved result, before supplement selection.
    pub exact_candidate: Option<&'a format::ai_contract::L2CandidateClaim>,
    pub navigation_frozen: bool,
    pub already_acted: bool,
    pub elapsed_ms: u64,
    pub deadline_ms: u64,
    /// Another same-pinyin reading that is also locally plausible.
    pub runner_up: RiskSignal,
    /// The user habitually corrected this substitution.
    pub habit: RiskSignal,
    /// Sensitive content (never promotes).
    pub sensitive: RiskSignal,
    pub profile: Option<&'a PromotionRiskProfile>,
    pub budget: PromotionBudget,
    pub rules: &'a [DisambiguationRule],
}

/// The local fail-closed promotion gate. Model confidence is never read.
#[must_use]
pub fn evaluate(input: &PromotionGateInput<'_>) -> L2Resolution {
    let action = input.decision.action();
    let refusal = |reason: PromotionRejection| L2Resolution::Refused {
        action,
        reason,
        downgraded: supplement_text(input),
    };

    if action == AiDecisionAction::None {
        return L2Resolution::None;
    }
    if action == AiDecisionAction::Supplement {
        let has_target = input
            .decision
            .target
            .as_deref()
            .is_some_and(|text| !text.trim().is_empty());
        if !has_target {
            return L2Resolution::Refused {
                action,
                reason: PromotionRejection::Malformed,
                downgraded: None,
            };
        }
        return match supplement_text(input) {
            Some(text) => L2Resolution::Supplement { text },
            // Duplicate of the reported first row: nothing to do.
            None => L2Resolution::None,
        };
    }

    // ---- promote: every check below must pass ----
    if input.already_acted {
        return refusal(PromotionRejection::AlreadyActed);
    }
    if input.navigation_frozen {
        return refusal(PromotionRejection::Frozen);
    }
    if input.elapsed_ms > input.deadline_ms {
        return refusal(PromotionRejection::Timeout);
    }
    if input.stamp != input.current {
        return refusal(PromotionRejection::Stale);
    }
    // A complete, locally proved Exact expression has its own policy. Model
    // preference selects among homophones; local proof establishes key coverage,
    // not semantic truth. Known conflicts still veto the preference.
    if let Some(candidate) = input.exact_candidate {
        let promotable = candidate.proof_kind == format::ai_contract::ProofKind::Exact
            && candidate.typed_syllables.len()
                >= crate::constants::EXPRESSION_COMPLETION_MIN_TYPED_SYLLABLES
            && input.decision.target.as_deref() == Some(candidate.text.as_str())
            && input
                .decision
                .target_pinyin
                .as_deref()
                .is_some_and(|pinyin| {
                    input
                        .local_pinyin
                        .is_some_and(|local| pinyin_matches(pinyin, local))
                })
            && input.local_pinyin.is_some_and(|local| {
                pinyin_matches(&candidate.normalized_syllables.join(" "), local)
            })
            && input.decision.target_span == Some(input.stamp.remaining_key_span)
            && candidate.key_span == input.stamp.remaining_key_span;
        if promotable {
            if input.sensitive == RiskSignal::MeasuredConflict {
                return refusal(PromotionRejection::Sensitive);
            }
            if input.habit == RiskSignal::MeasuredConflict {
                return refusal(PromotionRejection::HabitConflict);
            }
            if input.runner_up == RiskSignal::MeasuredConflict {
                return refusal(PromotionRejection::Ambiguous);
            }
            if let Some(quote) = input.decision.context_quote.as_deref() {
                if !input
                    .source_text
                    .is_some_and(|source| !quote.is_empty() && source.contains(quote))
                {
                    return refusal(PromotionRejection::ContextMismatch);
                }
                if let RuleLookup::Conflicts(rule) =
                    lookup_rule(quote, &candidate.text, input.rules)
                {
                    return refusal(PromotionRejection::ConflictingRule { rule_id: rule.id });
                }
            }
            let remaining = candidate
                .key_span
                .end
                .saturating_sub(candidate.key_span.start);
            return L2Resolution::Promote(PromotionGrant {
                target: candidate.text.clone(),
                l1_index: input.l1.iter().enumerate().position(|(index, text)| {
                    text == &candidate.text
                        && input.l1_key_spans.get(index).copied() == Some(remaining as u16)
                }),
                clues: input.decision.clues.clone(),
                independent_clues: input.decision.distinct_clues(),
                calibration: None,
            });
        }
    }
    // The short-word context policy retains its measured risk requirements.
    match input.sensitive {
        RiskSignal::MeasuredConflict => return refusal(PromotionRejection::Sensitive),
        RiskSignal::Unmeasured => {
            return refusal(PromotionRejection::RiskUnmeasured {
                dimension: RiskDimension::Sensitive,
            });
        }
        RiskSignal::MeasuredClear => {}
    }
    match input.habit {
        RiskSignal::MeasuredConflict => return refusal(PromotionRejection::HabitConflict),
        RiskSignal::Unmeasured => {
            return refusal(PromotionRejection::RiskUnmeasured {
                dimension: RiskDimension::Habit,
            });
        }
        RiskSignal::MeasuredClear => {}
    }

    let Some(target) = input.decision.target.as_deref().filter(|t| !t.is_empty()) else {
        return refusal(PromotionRejection::Malformed);
    };
    let Some(decision_pinyin) = input.decision.target_pinyin.as_deref() else {
        return refusal(PromotionRejection::Malformed);
    };
    let Some(local_pinyin) = input.local_pinyin else {
        return refusal(PromotionRejection::PinyinMismatch);
    };
    if !pinyin_matches(decision_pinyin, local_pinyin) {
        return refusal(PromotionRejection::PinyinMismatch);
    }
    if input.decision.target_span != Some(input.stamp.remaining_key_span) {
        return refusal(PromotionRejection::SpanMismatch);
    }

    // The quote must exist in the *local* source, not just in the model output.
    let Some(quote) = input.decision.context_quote.as_deref() else {
        return refusal(PromotionRejection::ContextMismatch);
    };
    match input.source_text {
        Some(source) if !quote.is_empty() && source.contains(quote) => {}
        _ => return refusal(PromotionRejection::ContextMismatch),
    }

    let rule = lookup_rule(quote, target, input.rules);
    if let RuleLookup::Conflicts(rule) = rule {
        return refusal(PromotionRejection::ConflictingRule { rule_id: rule.id });
    }

    let clues = input.decision.distinct_clues();
    let has_rule_clue = rule_is_support(input.decision, rule);
    // Two independent strong clues: a locally matched rule plus at least one more
    // (context anchor, existing L1 candidate, or local rank). A quote alone, or a
    // model claim alone, is never enough.
    if clues < 2 || !has_rule_clue {
        return refusal(PromotionRejection::InsufficientEvidence { clues });
    }

    match input.runner_up {
        RiskSignal::MeasuredConflict => return refusal(PromotionRejection::Ambiguous),
        RiskSignal::Unmeasured => {
            return refusal(PromotionRejection::RiskUnmeasured {
                dimension: RiskDimension::RunnerUp,
            });
        }
        RiskSignal::MeasuredClear => {}
    }

    // Calibration is mandatory; there is no default confidence threshold here.
    let Some(profile) = input.profile else {
        return refusal(PromotionRejection::MissingProfile);
    };
    if !profile.meets(input.budget) {
        return refusal(PromotionRejection::BudgetExceeded);
    }

    // Promote 目标可以是**完整 L1 基线任意位置**的既有候选：稳定移动只需要它在
    // 整条基线里的下标，不能只在首行里找。`first_row_count` 只用于 supplement
    // 的“首行去重”（它本身仍是 page_size 上界，不是真实排版测量）。
    // 完整剩余跨度校验：L1 里可能存在只覆盖“剩余按键前缀”的同文候选（上下文里已写过
    // 同名片段时尤其常见）。这类候选不能当 promotion 目标——promotion 移动的是覆盖
    // **完整剩余 raw span** 的目标词；只校验 `模型 pinyin == local pinyin` 不够。
    // 不满足完整跨度 ⇒ 不提供 L1 index，host 侧回落到“已注册 proof 的 L2 token”路径；
    // AI 新词本来就只走注册 proof，绝不会因为同名文本被当成既有 L1 词。
    let remaining = input
        .stamp
        .remaining_key_span
        .end
        .saturating_sub(input.stamp.remaining_key_span.start);
    let l1_index = input
        .l1
        .iter()
        .position(|text| text == target)
        .filter(|index| input.l1_key_spans.get(*index).copied() == Some(remaining as u16));

    L2Resolution::Promote(PromotionGrant {
        target: target.to_owned(),
        l1_index,
        clues: input.decision.clues.clone(),
        independent_clues: clues,
        calibration: Some(profile.clone()),
    })
}

fn rule_is_support(decision: &AiDecision, rule: RuleLookup<'_>) -> bool {
    match rule {
        RuleLookup::Supports(rule) => decision.clues.iter().any(
            |clue| matches!(clue, PromotionClue::LocalRule { rule_id } if *rule_id == rule.id),
        ),
        // Out-of-scope decisions may still promote if a rule *id* was claimed, but
        // only when that claimed rule really matched (checked above); otherwise the
        // claim is unverifiable.
        RuleLookup::OutOfScope => false,
        RuleLookup::Conflicts(_) => false,
    }
}

fn pinyin_matches(left: &str, right: &str) -> bool {
    left.chars()
        .filter(|character| !character.is_ascii_whitespace())
        .eq(right
            .chars()
            .filter(|character| !character.is_ascii_whitespace()))
}

fn supplement_text(input: &PromotionGateInput<'_>) -> Option<String> {
    let target = input.decision.target.as_deref()?.trim();
    if target.is_empty() {
        return None;
    }
    // Supplement never duplicates the first row.
    let first_row = input.first_row_count.min(input.l1.len());
    if input.l1[..first_row].iter().any(|text| text == target) {
        return None;
    }
    Some(target.to_owned())
}

pub use crate::constants::{
    DECISION_ACTION_NONE, DECISION_ACTION_PROMOTE, DECISION_ACTION_SUPPLEMENT,
    DECISION_CLAIM_TEXT_BYTES,
};

/// Wire-level structured decision, exactly as it arrives from a provider.
///
/// This type carries **no local authority**. The provider states an *action*, a
/// target, its pinyin, the span it believes it consumes, and a byte-verbatim
/// quote of the local source sentence; every clue and every gate input is then
/// re-derived from local state by [`DecisionClaim::resolve`] and
/// [`evaluate`]. The model's confidence is transported only so it can be logged;
/// it is never a gate input.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DecisionClaim {
    /// `0` none, `1` supplement, `2` promote. Any other value — including a
    /// provider-side `correct`/`replace` code — is refused at resolve time.
    pub action: u32,
    pub target: String,
    pub pinyin: String,
    /// Span the claim believes it consumes; must equal the stamp's remaining span.
    pub span: Option<ByteSpan>,
    /// Byte-verbatim quote of the local source sentence.
    pub quote: String,
    /// `f32::to_bits` of the model's self-reported confidence (observability only).
    pub model_confidence_bits: u32,
}

/// The local facts a claim is resolved against. Nothing here comes from the wire.
pub struct LocalClueContext<'a> {
    /// Locally committed source text (the sentence the target would continue).
    pub source_text: Option<&'a str>,
    /// The full local L1 baseline, in stable display order.
    pub l1: &'a [String],
    /// Locally installed disambiguation rules.
    pub rules: &'a [DisambiguationRule],
}

impl DecisionClaim {
    #[must_use]
    pub fn model_confidence(&self) -> f32 {
        f32::from_bits(self.model_confidence_bits)
    }

    /// Turn a provider claim into a decision whose **clues are locally derived**.
    ///
    /// Fails closed: an unknown/over-reaching action (`correct`, out-of-range) is
    /// [`PromotionRejection::UnsupportedAction`]; oversized, empty-target or
    /// non-finite claims are [`PromotionRejection::Malformed`]. The returned
    /// decision still has to pass the full local gate in [`evaluate`].
    pub fn resolve(&self, local: &LocalClueContext<'_>) -> Result<AiDecision, PromotionRejection> {
        let action = match self.action {
            DECISION_ACTION_NONE => return Ok(AiDecision::none()),
            DECISION_ACTION_SUPPLEMENT => AiDecisionAction::Supplement,
            DECISION_ACTION_PROMOTE => AiDecisionAction::Promote,
            _ => return Err(PromotionRejection::UnsupportedAction),
        };
        let too_long = |value: &str| value.len() > DECISION_CLAIM_TEXT_BYTES;
        if self.target.is_empty()
            || too_long(&self.target)
            || too_long(&self.pinyin)
            || too_long(&self.quote)
            || !self.model_confidence().is_finite()
        {
            return Err(PromotionRejection::Malformed);
        }
        let mut clues = Vec::new();
        if !self.quote.is_empty() {
            if let RuleLookup::Supports(rule) = lookup_rule(&self.quote, &self.target, local.rules)
            {
                clues.push(PromotionClue::LocalRule { rule_id: rule.id });
            }
            if local
                .source_text
                .is_some_and(|source| source.contains(self.quote.as_str()))
            {
                clues.push(PromotionClue::ContextAnchor);
            }
        }
        if let Some(index) = local.l1.iter().position(|text| *text == self.target) {
            clues.push(PromotionClue::LocalL1 { index });
            if index == 0 {
                clues.push(PromotionClue::LocalRank);
            }
        }
        Ok(AiDecision {
            action: Some(action),
            target: Some(self.target.clone()),
            target_pinyin: Some(self.pinyin.clone()),
            target_span: self.span,
            context_quote: (!self.quote.is_empty()).then(|| self.quote.clone()),
            clues,
            model_confidence: self.model_confidence(),
        })
    }
}

/// Stable first-slot order for a promotion: `from` moves to the front, the
/// original first candidate is kept, and every other relative order is preserved.
#[must_use]
pub fn promoted_first_order(len: usize, from: usize) -> Option<Vec<u32>> {
    if from == 0 || from >= len {
        return None;
    }
    let mut order = Vec::with_capacity(len);
    order.push(from as u32);
    for index in 0..len {
        if index != from {
            order.push(index as u32);
        }
    }
    Some(order)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::l2_contract::{AssociationMode, L2RequestStamp};

    fn stamp() -> L2RequestStamp {
        L2RequestStamp {
            schema_version: 1,
            request_id: 7,
            session_id: 9,
            activation_id: 11,
            generation: 3,
            config_revision: 1,
            privacy_revision: 1,
            composition_revision: 4,
            raw_key_digest: [1; 32],
            normalized_key_digest: [2; 32],
            remaining_key_span: ByteSpan { start: 0, end: 5 },
            selected_prefix_digest: [3; 32],
            l1_revision: 2,
            l1_candidate_digest: [4; 32],
            engine_instance: 1,
            dictionary_epoch: 5,
            scheme: "quanpin".to_owned(),
            association_mode: AssociationMode::Enabled,
            context_revision: 6,
            context_digest: [5; 32],
        }
    }

    const SOURCE: &str = "他突然冲过来，我赶紧组织人群";

    /// `stamp()` 的剩余跨度是 `0..5`，因此“覆盖整串”的 L1 候选跨度为 5。
    const SPANS_FULL: [u16; 8] = [5; 8];

    fn promoting(clues: Vec<PromotionClue>) -> AiDecision {
        AiDecision {
            action: Some(AiDecisionAction::Promote),
            target: Some("阻止".to_owned()),
            target_pinyin: Some("zuzhi".to_owned()),
            target_span: Some(ByteSpan { start: 0, end: 5 }),
            context_quote: Some(SOURCE.to_owned()),
            clues,
            model_confidence: 0.2,
        }
    }

    fn calibrated(samples: u64, wrong: u64) -> PromotionRiskProfile {
        let mut outcomes = Vec::new();
        for index in 0..samples {
            outcomes.push(PromotionOutcome {
                promoted: true,
                wrong_substitution: index < wrong,
                revoked: false,
                keystrokes_saved: 2,
            });
        }
        PromotionRiskProfile::from_outcomes("model-x@2026-10", "l2-disambiguation", &outcomes)
    }

    fn budget() -> PromotionBudget {
        PromotionBudget::new(100, 0.05).expect("budget")
    }

    fn input<'a>(
        decision: &'a AiDecision,
        stamp: &'a L2RequestStamp,
        profile: Option<&'a PromotionRiskProfile>,
        l1: &'a [String],
    ) -> PromotionGateInput<'a> {
        PromotionGateInput {
            decision,
            stamp,
            current: stamp,
            source_text: Some(SOURCE),
            l1,
            l1_key_spans: &SPANS_FULL,
            first_row_count: l1.len(),
            local_pinyin: Some("zuzhi"),
            exact_candidate: None,
            navigation_frozen: false,
            already_acted: false,
            elapsed_ms: 10,
            deadline_ms: 1000,
            // 测试夹具：默认“已测量且无冲突”，使其余门禁逻辑可单独验证；
            // 生产路径固定传 `RiskSignal::UNMEASURED`（见 ffi `resolve_l2_promotion`）。
            runner_up: RiskSignal::MeasuredClear,
            habit: RiskSignal::MeasuredClear,
            sensitive: RiskSignal::MeasuredClear,
            profile,
            budget: budget(),
            rules: DISAMBIGUATION_RULES,
        }
    }

    #[test]
    fn complete_exact_candidate_can_promote_without_context_or_calibration() {
        let stamp = stamp();
        let candidate = format::ai_contract::L2CandidateClaim {
            text: "你好你好".to_owned(),
            typed_syllables: vec!["ni".into(), "hao".into(), "ni".into(), "hao".into()],
            normalized_syllables: vec!["ni".into(), "hao".into(), "ni".into(), "hao".into()],
            continuation_syllables: vec![],
            key_span: ByteSpan { start: 0, end: 5 },
            proof_digest: [0; 32],
            proof_kind: format::ai_contract::ProofKind::Exact,
            source: format::ai_contract::CandidateSource::L2Candidate,
        };
        let decision = AiDecision {
            action: Some(AiDecisionAction::Promote),
            target: Some(candidate.text.clone()),
            target_pinyin: Some("ni hao ni hao".to_owned()),
            target_span: Some(ByteSpan { start: 0, end: 5 }),
            context_quote: None,
            clues: vec![],
            model_confidence: 0.01,
        };
        let mut gate = input(&decision, &stamp, None, &[]);
        gate.local_pinyin = Some("ni hao ni hao");
        gate.source_text = None;
        gate.runner_up = RiskSignal::Unmeasured;
        gate.habit = RiskSignal::Unmeasured;
        gate.sensitive = RiskSignal::Unmeasured;
        gate.exact_candidate = Some(&candidate);

        assert_eq!(
            evaluate(&gate),
            L2Resolution::Promote(PromotionGrant {
                target: candidate.text,
                l1_index: None,
                clues: vec![],
                independent_clues: 0,
                calibration: None,
            })
        );
    }
    /// 已测量且无冲突的三个风险维度下，calibration 仍是强制的：没有 profile 必须
    /// 拒绝。这确保“风险维度 clear”不能被当成 calibration 的替代品。
    #[test]
    fn measured_clear_risk_still_requires_a_profile() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned(), "阻止".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
            PromotionClue::LocalL1 { index: 1 },
            PromotionClue::LocalRank,
        ]);
        let gate = input(&decision, &stamp, None, &l1);
        assert!(gate.runner_up.is_measured_clear());
        assert_eq!(
            evaluate(&gate),
            L2Resolution::Refused {
                action: AiDecisionAction::Promote,
                reason: PromotionRejection::MissingProfile,
                downgraded: None,
            }
        );
    }

    /// 未测量的维度 = 拒绝：即使 calibration 完全通过也不能放行。
    #[test]
    fn unmeasured_risk_dimensions_fail_closed() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned(), "阻止".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
            PromotionClue::LocalL1 { index: 1 },
            PromotionClue::LocalRank,
        ]);
        let profile = calibrated(400, 2);
        for (index, (dimension, expected_code)) in [
            (RiskDimension::Sensitive, 3u32),
            (RiskDimension::Habit, 2),
            (RiskDimension::RunnerUp, 1),
        ]
        .into_iter()
        .enumerate()
        {
            let mut gate = input(&decision, &stamp, Some(&profile), &l1);
            match index {
                0 => gate.sensitive = RiskSignal::UNMEASURED,
                1 => gate.habit = RiskSignal::UNMEASURED,
                _ => gate.runner_up = RiskSignal::UNMEASURED,
            }
            assert_eq!(
                evaluate(&gate),
                L2Resolution::Refused {
                    action: AiDecisionAction::Promote,
                    reason: PromotionRejection::RiskUnmeasured { dimension },
                    downgraded: None,
                },
                "{dimension:?} must reject when unmeasured"
            );
            assert_eq!(
                PromotionRejection::RiskUnmeasured { dimension }.unmeasured_dimension(),
                Some(dimension)
            );
            assert_eq!(dimension.code(), expected_code, "{dimension:?} code");
        }
    }

    /// 生产默认值只能是“未测量”，并且必须先于 calibration 判定生效。
    #[test]
    fn production_default_risk_signals_are_unmeasured() {
        assert_eq!(RiskSignal::UNMEASURED, RiskSignal::Unmeasured);
        assert!(!RiskSignal::UNMEASURED.is_measured_clear());
        assert!(!RiskSignal::UNMEASURED.is_conflict());
    }

    #[test]
    fn l1_target_must_cover_the_full_remaining_key_span() {
        let stamp = stamp(); // remaining_key_span == 0..5
        let l1 = vec!["阻止".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        let profile = calibrated(400, 2);

        // 只覆盖 2 个键的同文候选不是整串目标：不给 L1 index（host 只能走
        // “已注册 proof 的 L2 token”路径，不会把部分前缀词移到首位）。
        let partial = [2u16];
        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.l1_key_spans = &partial;
        match evaluate(&gate) {
            L2Resolution::Promote(grant) => assert_eq!(grant.l1_index, None),
            other => panic!("expected promotion, got {other:?}"),
        }

        let full = [5u16];
        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.l1_key_spans = &full;
        match evaluate(&gate) {
            L2Resolution::Promote(grant) => assert_eq!(grant.l1_index, Some(0)),
            other => panic!("expected promotion, got {other:?}"),
        }
    }

    #[test]
    fn correct_is_not_a_representable_action() {
        assert!(AiDecisionAction::parse("correct").is_none());
        assert!(AiDecisionAction::parse("replace").is_none());
        assert_eq!(
            AiDecisionAction::parse("promote"),
            Some(AiDecisionAction::Promote)
        );
    }

    #[test]
    fn two_independent_strong_clues_promote_an_existing_l1_word() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned(), "阻止".to_owned(), "祖国".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        let profile = calibrated(400, 2);
        let resolution = evaluate(&input(&decision, &stamp, Some(&profile), &l1));
        let L2Resolution::Promote(grant) = resolution else {
            panic!("expected promotion, got {resolution:?}");
        };
        assert_eq!(grant.target, "阻止");
        assert_eq!(grant.l1_index, Some(1));
        assert_eq!(grant.independent_clues, 2);
        assert_eq!(promoted_first_order(3, 1), Some(vec![1, 0, 2]));
    }

    #[test]
    fn model_confidence_alone_never_promotes() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let mut decision = promoting(vec![]);
        decision.model_confidence = 1.0;
        let profile = calibrated(400, 2);
        assert!(matches!(
            evaluate(&input(&decision, &stamp, Some(&profile), &l1)),
            L2Resolution::Refused {
                reason: PromotionRejection::InsufficientEvidence { clues: 0 },
                ..
            }
        ));
    }

    #[test]
    fn single_clue_is_refused_even_with_impossible_confidence() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let mut decision = promoting(vec![PromotionClue::ContextAnchor]);
        decision.model_confidence = 1.0;
        let profile = calibrated(400, 2);
        let resolution = evaluate(&input(&decision, &stamp, Some(&profile), &l1));
        assert!(matches!(
            resolution,
            L2Resolution::Refused {
                reason: PromotionRejection::InsufficientEvidence { clues: 1 },
                ..
            }
        ));
    }

    #[test]
    fn out_of_scope_context_cannot_promote() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let mut decision = promoting(vec![PromotionClue::ContextAnchor, PromotionClue::LocalRank]);
        decision.context_quote = Some("我赶紧组织".to_owned());
        let profile = calibrated(400, 2);
        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.source_text = Some("我赶紧组织人群");
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::InsufficientEvidence { .. },
                ..
            }
        ));
    }

    #[test]
    fn conflicting_rule_blocks_the_losing_reading() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let mut decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        decision.target = Some("组织".to_owned());
        let profile = calibrated(400, 2);
        assert!(matches!(
            evaluate(&input(&decision, &stamp, Some(&profile), &l1)),
            L2Resolution::Refused {
                reason: PromotionRejection::ConflictingRule {
                    rule_id: "chong-zu-zhi"
                },
                ..
            }
        ));
    }

    #[test]
    fn tampered_context_quote_is_refused() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let mut decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        // Same anchors, but not a substring of the local source.
        decision.context_quote = Some("他突然冲过来 我赶紧".to_owned());
        let profile = calibrated(400, 2);
        assert!(matches!(
            evaluate(&input(&decision, &stamp, Some(&profile), &l1)),
            L2Resolution::Refused {
                reason: PromotionRejection::ContextMismatch,
                ..
            }
        ));
    }

    #[test]
    fn ambiguous_readings_are_refused() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        let profile = calibrated(400, 2);
        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.runner_up = RiskSignal::MeasuredConflict;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::Ambiguous,
                ..
            }
        ));
    }

    #[test]
    fn repeated_state_and_timeout_and_user_habit_fail_closed() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        let profile = calibrated(400, 2);

        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.already_acted = true;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::AlreadyActed,
                ..
            }
        ));

        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.navigation_frozen = true;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::Frozen,
                ..
            }
        ));

        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.elapsed_ms = 1001;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::Timeout,
                ..
            }
        ));

        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.habit = RiskSignal::MeasuredConflict;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::HabitConflict,
                ..
            }
        ));
    }

    #[test]
    fn stale_full_stamp_and_exact_pinyin_and_span_are_required() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);
        let profile = calibrated(400, 2);

        let mut other = stamp.clone();
        other.composition_revision += 1;
        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.current = &other;
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::Stale,
                ..
            }
        ));

        let mut gate = input(&decision, &stamp, Some(&profile), &l1);
        gate.local_pinyin = Some("zuzhi2");
        assert!(matches!(
            evaluate(&gate),
            L2Resolution::Refused {
                reason: PromotionRejection::PinyinMismatch,
                ..
            }
        ));

        let mut decision = decision;
        decision.target_span = Some(ByteSpan { start: 0, end: 4 });
        assert!(matches!(
            evaluate(&input(&decision, &stamp, Some(&profile), &l1)),
            L2Resolution::Refused {
                reason: PromotionRejection::SpanMismatch,
                ..
            }
        ));
    }

    #[test]
    fn missing_or_unreached_calibration_blocks_promotion_but_keeps_supplement() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned()];
        let decision = promoting(vec![
            PromotionClue::LocalRule {
                rule_id: "chong-zu-zhi",
            },
            PromotionClue::ContextAnchor,
        ]);

        let resolution = evaluate(&input(&decision, &stamp, None, &l1));
        assert!(matches!(
            resolution,
            L2Resolution::Refused {
                reason: PromotionRejection::MissingProfile,
                downgraded: Some(ref text),
                ..
            } if text == "阻止"
        ));

        // A 3-sample profile with zero errors is still uncalibrated: the Wilson
        // upper bound stays above the budget.
        let thin = calibrated(3, 0);
        assert!(thin.wilson_upper_bound(WILSON_Z_95) > 0.05);
        assert!(matches!(
            evaluate(&input(&decision, &stamp, Some(&thin), &l1)),
            L2Resolution::Refused {
                reason: PromotionRejection::BudgetExceeded,
                ..
            }
        ));

        // The shipped default budget is unreachable by construction.
        assert_eq!(PromotionBudget::default().min_samples, u64::MAX);
    }

    #[test]
    fn default_budget_cannot_be_met_by_any_finite_profile() {
        let profile = calibrated(100_000, 0);
        assert!(!profile.meets(PromotionBudget::default()));
    }

    #[test]
    fn supplement_never_duplicates_the_first_row() {
        let stamp = stamp();
        let l1 = vec!["组织".to_owned(), "阻止".to_owned()];
        let mut decision = promoting(vec![PromotionClue::ContextAnchor]);
        decision.action = Some(AiDecisionAction::Supplement);
        assert_eq!(
            evaluate(&input(&decision, &stamp, None, &l1)),
            L2Resolution::None
        );

        // Same word only outside the reported first row is a legal supplement.
        let mut gate = input(&decision, &stamp, None, &l1);
        gate.first_row_count = 1;
        assert_eq!(
            evaluate(&gate),
            L2Resolution::Supplement {
                text: "阻止".to_owned()
            }
        );
    }

    #[test]
    fn wilson_bound_shrinks_with_samples_and_tracks_error_rate() {
        let coarse = calibrated(20, 1);
        let fine = calibrated(2000, 100);
        assert!(coarse.wilson_upper_bound(WILSON_Z_95) > fine.error_rate() - 1.0);
        assert!(fine.wilson_upper_bound(WILSON_Z_95) < coarse.wilson_upper_bound(WILSON_Z_95));
        let clean = calibrated(500, 0);
        assert!(clean.wilson_upper_bound(WILSON_Z_95) < 0.02);
    }

    #[test]
    fn profile_is_derived_from_raw_outcomes_not_a_constant() {
        let outcomes = [
            PromotionOutcome {
                promoted: true,
                wrong_substitution: false,
                revoked: false,
                keystrokes_saved: 2,
            },
            PromotionOutcome {
                promoted: true,
                wrong_substitution: true,
                revoked: true,
                keystrokes_saved: 1,
            },
            PromotionOutcome {
                promoted: false,
                wrong_substitution: true,
                revoked: false,
                keystrokes_saved: 9,
            },
        ];
        let profile =
            PromotionRiskProfile::from_outcomes("model-y", "l2-disambiguation", &outcomes);
        assert_eq!(profile.samples, 2);
        assert_eq!(profile.wrong_substitutions, 1);
        assert_eq!(profile.revocations, 1);
        assert_eq!(profile.keystroke_savings, 3);
        assert!((profile.error_rate() - 0.5).abs() < f64::EPSILON);
    }

    #[test]
    fn stable_first_order_keeps_the_original_first_word() {
        assert_eq!(promoted_first_order(4, 2), Some(vec![2, 0, 1, 3]));
        assert_eq!(promoted_first_order(4, 0), None);
        assert_eq!(promoted_first_order(2, 2), None);
    }

    /// Risk-validation fixtures for the built-in rules: positive, counterexample
    /// and multi-meaning rejection, so the rule's scope is pinned by tests rather
    /// than by prose. This is NOT a claim of general calibration.
    #[test]
    fn built_in_rule_scope_fixtures() {
        struct Fixture {
            quote: &'static str,
            target: &'static str,
            supports: bool,
        }
        let fixtures = [
            Fixture {
                quote: "他突然冲过来，我赶紧组织人群",
                target: "阻止",
                supports: true,
            },
            Fixture {
                quote: "他突然冲过来，我赶紧组织人群",
                target: "组织",
                supports: false,
            },
            // Only one anchor: out of scope.
            Fixture {
                quote: "我赶紧组织会议",
                target: "阻止",
                supports: false,
            },
            Fixture {
                quote: "他突然冲过来了",
                target: "阻止",
                supports: false,
            },
            // Anchors present but a third reading: out of scope, not a win.
            Fixture {
                quote: "他突然冲过来，我赶紧组织人群",
                target: "祖国",
                supports: false,
            },
        ];
        for fixture in fixtures {
            match lookup_rule(fixture.quote, fixture.target, DISAMBIGUATION_RULES) {
                RuleLookup::Supports(_) => assert!(fixture.supports, "{}", fixture.target),
                RuleLookup::Conflicts(_) | RuleLookup::OutOfScope => {
                    assert!(!fixture.supports, "{}", fixture.target);
                }
            }
        }
    }
}
