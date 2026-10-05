//! 学习常数的运行时值（spec §7.5、§8.3）：默认取 `constants.rs`，宿主在 `FileLearner::open` 时注入。
use crate::constants::{
    EXPLICIT_SELECTION_WEIGHT, HEAT_HALF_LIFE, MAX_COUNTS, MAX_TRANSITIONS, MAX_TRIGRAMS,
    MAX_USER_WORDS, PERSIST_EVERY_COMMITS, PERSONAL_K, PERSONAL_LAMBDA, PERSONAL_MU_CAP,
    TRIGRAM_DISCOUNT, USER_WORD_HIDE_HEAT, WEIGHT_CAP,
};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LearnerConfig {
    pub heat_half_life: f32,
    pub user_word_hide_heat: f32,
    pub weight_cap: f32,
    pub explicit_selection_weight: f32,
    pub persist_every_commits: u32,
    pub max_counts: usize,
    pub max_user_words: usize,
    pub max_transitions: usize,
    pub max_trigrams: usize,
    pub personal_k: f32,
    pub personal_mu_cap: f32,
    pub personal_lambda: f32,
    pub trigram_discount: f32,
}

impl Default for LearnerConfig {
    fn default() -> Self {
        LearnerConfig {
            heat_half_life: HEAT_HALF_LIFE,
            user_word_hide_heat: USER_WORD_HIDE_HEAT,
            weight_cap: WEIGHT_CAP,
            explicit_selection_weight: EXPLICIT_SELECTION_WEIGHT,
            persist_every_commits: PERSIST_EVERY_COMMITS,
            max_counts: MAX_COUNTS,
            max_user_words: MAX_USER_WORDS,
            max_transitions: MAX_TRANSITIONS,
            max_trigrams: MAX_TRIGRAMS,
            personal_k: PERSONAL_K,
            personal_mu_cap: PERSONAL_MU_CAP,
            personal_lambda: PERSONAL_LAMBDA,
            trigram_discount: TRIGRAM_DISCOUNT,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_follow_constants() {
        let c = LearnerConfig::default();
        assert_eq!(c.heat_half_life, 200.0);
        assert_eq!(c.user_word_hide_heat, 0.05);
        assert!((c.weight_cap - 65f32.ln()).abs() < 1e-5);
        assert_eq!(c.explicit_selection_weight, 2.0);
        assert_eq!(c.persist_every_commits, 10);
        assert_eq!(
            (
                c.max_counts,
                c.max_user_words,
                c.max_transitions,
                c.max_trigrams
            ),
            (50_000, 20_000, 100_000, 40_000)
        );
        assert_eq!((c.personal_k, c.personal_mu_cap), (8.0, 0.5));
        assert_eq!((c.personal_lambda, c.trigram_discount), (0.8, 0.75));
    }
}
