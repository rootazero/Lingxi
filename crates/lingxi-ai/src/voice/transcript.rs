//! 管理 committed 稳定前缀与 hypothesis 预测文本。
//!
//! 无 generation 感知；generation 由调用方按返回的 `changed: bool` 推进。

use super::types::{DropReason, VoiceRejection};

/// 管理 committed 稳定前缀与 hypothesis 预测文本。
///
/// 无 generation 感知；generation 由调用方按返回的 `changed: bool` 推进。
// ALLOW_TRANSITIONAL: Task 6 (Session) will call every method here; remove this
// allow attribute when `voice/session.rs` first calls any Transcript method.
#[allow(dead_code)]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Transcript {
    /// 稳定committed前缀。空串代表会话开始。
    committed: String,
    /// 最近一次有效假设；失效时为 None。
    hypothesis: Option<String>,
}

// ALLOW_TRANSITIONAL: impl block-level allow suppresses method dead_code;
// remove when voice/session.rs first calls any Transcript method (Task 6).
#[allow(dead_code)]
impl Transcript {
    /// 创建新的空白 transcript，会话开始时 committed 为空串。
    #[inline]
    #[must_use]
    pub(crate) fn new() -> Self {
        Self {
            committed: String::new(),
            hypothesis: None,
        }
    }

    /// committed 稳定前缀（空串代表会话开始）。
    #[inline]
    #[must_use]
    pub(crate) fn committed(&self) -> &str {
        &self.committed
    }

    /// 当前预览文本：有效 hypothesis 优先，否则等于 committed。
    #[inline]
    #[must_use]
    pub(crate) fn preview(&self) -> &str {
        self.hypothesis
            .as_deref()
            .unwrap_or(&self.committed)
    }

    /// 尝试推进 committed 前缀。
    ///
    /// - 等于旧值：`Ok(false)`（幂等，不算变化，不推进 generation）。
    /// - 以旧 committed 为前缀（严格增长）：更新 committed；
    ///   若 hypothesis 不再以新 committed 为前缀则清除，返回 `Ok(true)`；
    ///   否则保留 hypothesis，返回 `Ok(preview 是否实际变化)`。
    /// - 不以旧 committed 为前缀：`Err(CommittedRegression)`，零副作用。
    pub(crate) fn apply_committed(&mut self, text: String) -> Result<bool, VoiceRejection> {
        // 幂等：不变化
        if text == self.committed {
            return Ok(false);
        }
        // 回归：不以旧前缀为前缀
        if !text.starts_with(&self.committed) {
            return Err(VoiceRejection::CommittedRegression);
        }
        // 严格增长：更新 committed
        let old_preview = self.preview().to_owned();
        self.committed = text.clone();

        // hypothesis 有效当且仅当 committed 是 hypothesis 的前缀（hypothesis extends committed）。
        // 若 hypothesis 不再以此为前缀则清除，返回 Ok(true)。
        if self
            .hypothesis
            .as_ref()
            .is_some_and(|h| !h.starts_with(&text))
        {
            self.hypothesis = None;
            return Ok(true);
        }

        // hypothesis 仍有效；preview 是否实际变化
        let changed = self.preview() != old_preview;
        Ok(changed)
    }

    /// 尝试更新 hypothesis。
    ///
    /// - 以当前 committed 为前缀：更新 hypothesis，返回 `Ok(preview 是否变化)`。
    /// - 不以当前 committed 为前缀：`Err(HypothesisDiverged)`，零副作用。
    pub(crate) fn apply_hypothesis(&mut self, text: String) -> Result<bool, DropReason> {
        if !text.starts_with(&self.committed) {
            return Err(DropReason::HypothesisDiverged);
        }
        let old_preview = self.preview().to_owned();
        self.hypothesis = Some(text);
        let changed = self.preview() != old_preview;
        Ok(changed)
    }

    /// 清除 hypothesis（进入 Finalizing 时调用）。返回 preview 是否实际变化。
    pub(crate) fn clear_hypothesis(&mut self) -> bool {
        let old_preview = self.preview().to_owned();
        self.hypothesis = None;
        self.preview() != old_preview
    }

    /// 消费 transcript，返回 (committed, hypothesis)；终态后调用以释放内存。
    #[inline]
    #[must_use]
    pub(crate) fn into_parts(self) -> (String, Option<String>) {
        (self.committed, self.hypothesis)
    }
}

impl Default for Transcript {
    #[inline]
    fn default() -> Self {
        Self::new()
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Unit tests — inline, access pub(crate) fields
// ─────────────────────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::Transcript;
    use crate::voice::types::{DropReason, VoiceRejection};

    #[test]
    fn committed_equal_sequence_is_noop() {
        let mut t = Transcript::new();
        assert_eq!(t.committed(), "");
        assert_eq!(t.preview(), "");

        // apply same empty string -> Ok(false), unchanged
        let result = t.apply_committed(String::new());
        assert_eq!(result, Ok(false));
        assert_eq!(t.committed(), "");
        assert_eq!(t.preview(), "");

        // apply "hello" then same "hello" -> Ok(false)
        t.apply_committed("hello".to_string()).unwrap();
        let result = t.apply_committed("hello".to_string());
        assert_eq!(result, Ok(false));
        assert_eq!(t.committed(), "hello");
        assert_eq!(t.preview(), "hello");
    }

    #[test]
    fn committed_regression_yields_err() {
        let mut t = Transcript::new();
        t.apply_committed("hello".to_string()).unwrap();

        // "world" does not start with "hello"
        let result = t.apply_committed("world".to_string());
        assert_eq!(result, Err(VoiceRejection::CommittedRegression));
        // zero副作用：committed stays "hello"
        assert_eq!(t.committed(), "hello");
        assert_eq!(t.preview(), "hello");
    }

    #[test]
    fn committed_growth_beyond_hypothesis_prefix_clears_it() {
        // hypothesis "hello world" is valid for committed "hello" (starts-with check).
        // When committed grows to "hello!" -- "hello world" no longer starts with "hello!"
        // -> hypothesis diverged, cleared, preview falls back to committed "hello!".
        let mut t = Transcript::new();
        t.apply_committed("hello".to_string()).unwrap();
        t.apply_hypothesis("hello world".to_string()).unwrap();
        assert_eq!(t.preview(), "hello world");

        let changed = t.apply_committed("hello!".to_string()).unwrap();
        assert!(changed); // preview changed from "hello world" to "hello!"
        assert_eq!(t.preview(), "hello!");
        assert_eq!(t.hypothesis, None);
    }

    #[test]
    fn committed_growth_invalidates_diverged_hypothesis_falls_back_preview() {
        let mut t = Transcript::new();
        t.apply_committed("hello".to_string()).unwrap();

        // hypothesis "hello world"
        t.apply_hypothesis("hello world".to_string()).unwrap();
        assert_eq!(t.preview(), "hello world");

        // grow to "hello!" -- "hello!" starts with "hello" but "hello world" does NOT start with "hello!"
        let changed = t.apply_committed("hello!".to_string()).unwrap();
        assert!(changed);
        assert_eq!(t.committed(), "hello!");
        assert_eq!(t.hypothesis, None);
        assert_eq!(t.preview(), "hello!"); // fell back to committed
    }

    #[test]
    fn hypothesis_without_committed_prefix_yields_err_hypothesis_diverged() {
        let mut t = Transcript::new();
        t.apply_committed("hello".to_string()).unwrap();

        // "world" does not start with "hello" -> HypothesisDiverged
        let result = t.apply_hypothesis("world".to_string());
        assert_eq!(result, Err(DropReason::HypothesisDiverged));
        assert_eq!(t.preview(), "hello"); // unchanged
        assert_eq!(t.hypothesis, None);
    }

    #[test]
    fn hypothesis_with_committed_prefix_updates_preview() {
        let mut t = Transcript::new();
        assert_eq!(t.preview(), "");

        // set hypothesis "hi there" (starts with "" = true)
        let changed = t.apply_hypothesis("hi there".to_string()).unwrap();
        assert!(changed);
        assert_eq!(t.preview(), "hi there");

        // apply same hypothesis again -> no change
        let changed = t.apply_hypothesis("hi there".to_string()).unwrap();
        assert!(!changed);
        assert_eq!(t.preview(), "hi there");

        // grow committed from "" to "hi" -- hypothesis "hi there" starts with "hi", so preserved
        let changed = t.apply_committed("hi".to_string()).unwrap();
        assert!(!changed); // preview stays "hi there" (hypothesis not cleared)
        assert_eq!(t.preview(), "hi there");
        assert_eq!(t.hypothesis.as_deref(), Some("hi there"));

        // new hypothesis "hi world"
        let changed = t.apply_hypothesis("hi world".to_string()).unwrap();
        assert!(changed); // preview changed from "hi" to "hi world"
        assert_eq!(t.preview(), "hi world");
    }

    /// Committed 严格增长时，合法 hypothesis（仍以此 committed 为前缀）保留，
    /// preview 不变，返回 Ok(false)，不推进 generation。
    /// 这是 brief 点名的独立场景，与 hypothesis_with_committed_prefix_updates_preview
    /// 中顺带断言的行为不同：本测试显式覆盖 committed 增长 + hypothesis 已存在的状态。
    #[test]
    fn committed_strict_growth_updates_and_preserves_valid_hypothesis() {
        let mut t = Transcript::new();
        // committed = "hello", hypothesis = "hello world"
        t.apply_committed("hello".to_string()).unwrap();
        t.apply_hypothesis("hello world".to_string()).unwrap();
        assert_eq!(t.preview(), "hello world");

        // committed 严格增长到 "hello "（空格）—— hypothesis "hello world" 仍以此为前缀
        let changed = t.apply_committed("hello ".to_string()).unwrap();
        assert!(!changed, "preview unchanged, hypothesis preserved");
        assert_eq!(t.committed(), "hello ");
        assert_eq!(t.hypothesis.as_deref(), Some("hello world"));
        assert_eq!(t.preview(), "hello world");
    }

    /// Committed regression 保留已有的合法 hypothesis 与 preview（零副作用）。
    /// 即使 committed 回归失败，hypothesis 与 preview 均不受影响。
    #[test]
    fn committed_regression_preserves_hypothesis_and_preview() {
        let mut t = Transcript::new();
        t.apply_committed("hello world".to_string()).unwrap();
        t.apply_hypothesis("hello world foo".to_string()).unwrap();
        assert_eq!(t.preview(), "hello world foo");
        assert!(t.hypothesis.is_some());

        // Regression: "hello" does not start with "hello world"
        let result = t.apply_committed("hello".to_string());
        assert_eq!(result, Err(VoiceRejection::CommittedRegression));
        // Zero副作用：hypothesis 和 preview 均不变
        assert_eq!(t.committed(), "hello world");
        assert_eq!(t.hypothesis.as_deref(), Some("hello world foo"));
        assert_eq!(t.preview(), "hello world foo");
    }

    /// Hypothesis diverged 保留已有的 hypothesis 与 preview（零副作用）。
    /// 即使 hypothesis 分叉失败，旧 hypothesis 与 preview 均不受影响。
    #[test]
    fn hypothesis_diverged_preserves_prior_hypothesis_and_preview() {
        let mut t = Transcript::new();
        t.apply_committed("hello".to_string()).unwrap();
        t.apply_hypothesis("hello world".to_string()).unwrap();
        assert_eq!(t.preview(), "hello world");
        let prior_hypothesis = t.hypothesis.clone();

        // Hypothesis diverged: "unrelated" does not start with "hello"
        let result = t.apply_hypothesis("unrelated".to_string());
        assert_eq!(result, Err(DropReason::HypothesisDiverged));
        // Zero副作用：旧 hypothesis 与 preview 均不变
        assert_eq!(t.hypothesis, prior_hypothesis);
        assert_eq!(t.preview(), "hello world");
    }

    /// 首次 hypothesis 文本恰好等于当前 committed，返回 Ok(false)，preview 不变。
    /// 调用方不应因此推进 generation。
    #[test]
    fn first_hypothesis_equals_committed_returns_false_preview_unchanged() {
        let mut t = Transcript::new();
        assert_eq!(t.preview(), "");

        // First hypothesis is exactly the empty committed
        let changed = t.apply_hypothesis(String::new()).unwrap();
        assert!(!changed, "preview unchanged (empty == empty)");
        assert_eq!(t.preview(), "");

        // Grow committed then set hypothesis to exactly that committed
        t.apply_committed("hello".to_string()).unwrap();
        let changed = t.apply_hypothesis("hello".to_string()).unwrap();
        assert!(!changed, "hypothesis == committed, preview unchanged");
        assert_eq!(t.preview(), "hello");
    }

    #[test]
    fn same_hypothesis_resent_returns_ok_false() {
        let mut t = Transcript::new();
        t.apply_hypothesis("testing".to_string()).unwrap();
        assert_eq!(t.preview(), "testing");

        let changed = t.apply_hypothesis("testing".to_string()).unwrap();
        assert!(!changed);
        assert_eq!(t.preview(), "testing");
    }

    #[test]
    fn clear_hypothesis_returns_true_when_preview_was_hypothesis() {
        let mut t = Transcript::new();
        t.apply_hypothesis("to be cleared".to_string()).unwrap();
        assert_eq!(t.preview(), "to be cleared");

        let changed = t.clear_hypothesis();
        assert!(changed);
        assert_eq!(t.preview(), ""); // back to empty committed
        assert_eq!(t.hypothesis, None);
    }

    #[test]
    fn clear_hypothesis_returns_false_when_preview_was_already_committed() {
        let mut t = Transcript::new();
        t.apply_committed("final text".to_string()).unwrap();
        assert_eq!(t.preview(), "final text");
        // no hypothesis set -> preview already equals committed

        let changed = t.clear_hypothesis();
        assert!(!changed);
        assert_eq!(t.preview(), "final text");
    }

    #[test]
    fn into_parts_consumes_and_returns_inner_state() {
        let mut t = Transcript::new();
        t.apply_committed("consumed".to_string()).unwrap();
        t.apply_hypothesis("consumed hyp".to_string()).unwrap();

        let (committed, hypothesis) = t.into_parts();
        assert_eq!(committed, "consumed");
        assert_eq!(hypothesis, Some("consumed hyp".to_string()));
    }
}
