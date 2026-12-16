//! 运行时可调常数。默认值来自 `constants.rs`；`set` 承接 CLI `--tune 名=值`。
use pinyin::{EdgeOptions, FuzzyMask, FuzzyRule, InputScheme};

use crate::constants::{
    ABBREV_PENALTY, ABBREV_SPAN_CANDIDATES, BACKOFF_PENALTY, BEAM_WIDTH, CHARACTER_BACKOFF_PENALTY,
    COMPLETION_CANDIDATES, COMPLETION_MIN_SYLLABLES, CORRECTION_ENABLED, CORRECTION_PENALTY,
    FUZZY_PENALTY, MAX_CANDIDATES, MAX_KEYS, MAX_PATHS_PER_START, MAX_WORD_SYLLABLES,
    PARTIAL_PENALTY, PLACEHOLDER_SCORE, SPAN_CANDIDATES, USER_UNIGRAM_FLOOR, WHOLE_WORD_BONUS,
};
use crate::error::Error;

/// `set` 接受的名字，报错时原样列出。开关项（`correction_enabled`、`fuzzy_*`）取 0 或 1。
pub const TUNABLES: &str = "max_keys, max_candidates, max_paths_per_start, max_word_syllables, beam_width, span_candidates, abbrev_span_candidates, backoff_penalty, character_backoff_penalty, placeholder_score, user_unigram_floor, abbrev_penalty, partial_penalty, fuzzy_penalty, correction_penalty, completion_min_syllables, completion_candidates, whole_word_bonus, correction_enabled, joined_word_context, fuzzy_z_zh, fuzzy_c_ch, fuzzy_s_sh, fuzzy_n_l, fuzzy_f_h, fuzzy_r_l, fuzzy_an_ang, fuzzy_en_eng, fuzzy_in_ing, fuzzy_ian_iang, fuzzy_uan_uang";

#[derive(Clone, Debug, PartialEq)]
pub struct EngineConfig {
    pub scheme: InputScheme,
    pub max_keys: usize,
    pub max_candidates: usize,
    pub max_paths_per_start: usize,
    pub max_word_syllables: usize,
    pub beam_width: usize,
    pub span_candidates: usize,
    pub abbrev_span_candidates: usize,
    /// Missing word-transition fallback when no character model is available.
    pub backoff_penalty: f32,
    /// Missing character-transition penalty, independent of the word fallback.
    pub character_backoff_penalty: f32,
    pub placeholder_score: f32,
    /// 用户词一元分下限（spec §8.2）。
    pub user_unigram_floor: f32,
    pub whole_word_bonus: f32,
    pub abbrev_penalty: f32,
    pub partial_penalty: f32,
    pub fuzzy_penalty: f32,
    pub correction_penalty: f32,
    pub correction_enabled: bool,
    /// Lets a committed context word count the dictionary word it forms with the next candidate
    /// (有空|吗 → 有空吗) as transition evidence; on by default.
    pub joined_word_context: bool,
    /// 简拼开关（默认开）：关时全拼 DAG 不生成 `Abbrev`（声母简拼）边；`Partial` 与双拼末尾单键不受影响。
    pub jianpin_enabled: bool,
    /// 11 个 `fuzzy_*` 开关合成的掩码。
    pub fuzzy: FuzzyMask,
    pub completion_min_syllables: usize,
    pub completion_candidates: usize,
    /// Exact English and lowercase prefix completion candidates are enabled by default.
    pub english_candidates_enabled: bool,
    /// Emoji annotations are enabled independently by default.
    pub emoji_candidates_enabled: bool,
}

impl EngineConfig {
    pub fn new(scheme: InputScheme) -> EngineConfig {
        EngineConfig {
            scheme,
            max_keys: MAX_KEYS,
            max_candidates: MAX_CANDIDATES,
            max_paths_per_start: MAX_PATHS_PER_START,
            max_word_syllables: MAX_WORD_SYLLABLES,
            beam_width: BEAM_WIDTH,
            span_candidates: SPAN_CANDIDATES,
            abbrev_span_candidates: ABBREV_SPAN_CANDIDATES,
            backoff_penalty: BACKOFF_PENALTY,
            character_backoff_penalty: CHARACTER_BACKOFF_PENALTY,
            placeholder_score: PLACEHOLDER_SCORE,
            user_unigram_floor: USER_UNIGRAM_FLOOR,
            whole_word_bonus: WHOLE_WORD_BONUS,
            abbrev_penalty: ABBREV_PENALTY,
            partial_penalty: PARTIAL_PENALTY,
            fuzzy_penalty: FUZZY_PENALTY,
            correction_penalty: CORRECTION_PENALTY,
            correction_enabled: CORRECTION_ENABLED,
            joined_word_context: true,
            jianpin_enabled: true,
            fuzzy: FuzzyMask::NONE,
            completion_min_syllables: COMPLETION_MIN_SYLLABLES,
            completion_candidates: COMPLETION_CANDIDATES,
            english_candidates_enabled: true,
            emoji_candidates_enabled: true,
        }
    }

    /// 取边时的拼写扩展开关，传给 `InputScheme::edges_at`。
    pub fn edge_options(&self) -> EdgeOptions {
        EdgeOptions {
            fuzzy: self.fuzzy,
            correction: self.correction_enabled,
            abbrev: self.jianpin_enabled,
        }
    }

    /// 计数项必须 ≥ 1（`max_word_syllables` 还 ≤ 8），分数项必须有限，惩罚项还须 ≤ 0；开关取 0 或 1；
    /// 名字未知报错并列出合法名。失败时配置不变。
    pub fn set(&mut self, name: &str, value: &str) -> Result<(), Error> {
        if self.set_count(name, value)?
            || self.set_score(name, value)?
            || self.set_flag(name, value)?
        {
            return Ok(());
        }
        Err(Error::UnknownTunable {
            name: name.to_string(),
            valid: TUNABLES,
        })
    }

    fn set_count(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        let (slot, max) = match name {
            "max_keys" => (&mut self.max_keys, u16::MAX as usize),
            "max_candidates" => (&mut self.max_candidates, usize::MAX),
            "max_paths_per_start" => (&mut self.max_paths_per_start, usize::MAX),
            "max_word_syllables" => (&mut self.max_word_syllables, MAX_WORD_SYLLABLES),
            "beam_width" => (&mut self.beam_width, usize::MAX),
            "span_candidates" => (&mut self.span_candidates, usize::MAX),
            "abbrev_span_candidates" => (&mut self.abbrev_span_candidates, usize::MAX),
            "completion_min_syllables" => (&mut self.completion_min_syllables, usize::MAX),
            "completion_candidates" => (&mut self.completion_candidates, usize::MAX),
            _ => return Ok(false),
        };
        *slot = parse_count(name, value, max)?;
        Ok(true)
    }

    fn set_score(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        let slot = match name {
            "backoff_penalty" => &mut self.backoff_penalty,
            "character_backoff_penalty" => &mut self.character_backoff_penalty,
            "placeholder_score" => &mut self.placeholder_score,
            "user_unigram_floor" => &mut self.user_unigram_floor,
            "whole_word_bonus" => &mut self.whole_word_bonus,
            "abbrev_penalty" => &mut self.abbrev_penalty,
            "partial_penalty" => &mut self.partial_penalty,
            "fuzzy_penalty" => &mut self.fuzzy_penalty,
            "correction_penalty" => &mut self.correction_penalty,
            _ => return Ok(false),
        };
        *slot = parse_score(name, value)?;
        Ok(true)
    }

    fn set_flag(&mut self, name: &str, value: &str) -> Result<bool, Error> {
        if name == "correction_enabled" {
            self.correction_enabled = parse_flag(name, value)?;
            return Ok(true);
        }
        if name == "joined_word_context" {
            self.joined_word_context = parse_flag(name, value)?;
            return Ok(true);
        }
        let Some(rule) = name.strip_prefix("fuzzy_").and_then(FuzzyRule::by_name) else {
            return Ok(false);
        };
        self.fuzzy = self.fuzzy.with(rule, parse_flag(name, value)?);
        Ok(true)
    }
}

impl Default for EngineConfig {
    fn default() -> Self {
        EngineConfig::new(InputScheme::QuanPin)
    }
}

fn bad(name: &str, value: &str) -> Error {
    Error::BadTunable {
        name: name.to_string(),
        value: value.to_string(),
    }
}

fn parse_count(name: &str, value: &str, max: usize) -> Result<usize, Error> {
    value
        .parse::<usize>()
        .ok()
        .filter(|&v| (1..=max).contains(&v))
        .ok_or_else(|| bad(name, value))
}

fn parse_score(name: &str, value: &str) -> Result<f32, Error> {
    value
        .parse::<f32>()
        .ok()
        .filter(|v| {
            v.is_finite()
                && (!name.ends_with("_penalty") || *v <= 0.0)
                && (name != "whole_word_bonus" || *v >= 0.0)
        })
        .ok_or_else(|| bad(name, value))
}

fn parse_flag(name: &str, value: &str) -> Result<bool, Error> {
    match value {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err(bad(name, value)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pinyin::FUZZY_RULES;

    #[test]
    fn penalty_tuning_rejects_positive_without_mutation() {
        for name in [
            "backoff_penalty",
            "abbrev_penalty",
            "partial_penalty",
            "fuzzy_penalty",
            "correction_penalty",
        ] {
            let mut config = EngineConfig::default();
            for value in ["0.1", "NaN", "inf", "-inf"] {
                let before = config.clone();
                assert!(config.set(name, value).is_err(), "{name}={value}");
                assert_eq!(config, before);
            }
            for value in ["0", "-0", "-1"] {
                assert!(config.set(name, value).is_ok());
            }
        }
    }

    #[test]
    fn score_tuning_still_accepts_positive_finite() {
        let mut config = EngineConfig::default();
        for name in ["placeholder_score", "user_unigram_floor"] {
            assert!(config.set(name, "0.1").is_ok());
        }
    }

    #[test]
    fn defaults_follow_constants() {
        let config = EngineConfig::default();
        assert_eq!(config.scheme, InputScheme::QuanPin);
        assert_eq!(config.max_keys, 48);
        assert_eq!(config.max_candidates, 64);
        assert_eq!(config.max_paths_per_start, 64);
        assert_eq!(config.max_word_syllables, 8);
        assert_eq!(config.beam_width, 8);
        assert_eq!(config.span_candidates, 6);
        assert_eq!(config.abbrev_span_candidates, 20);
        assert_eq!(config.backoff_penalty, 0.0);
        assert_eq!(config.character_backoff_penalty, -4.0);
        assert_eq!(config.placeholder_score, -30.0);
        assert_eq!(config.user_unigram_floor, -8.0);
        assert_eq!(config.abbrev_penalty, -3.5);
        assert_eq!(config.fuzzy_penalty, -1.4);
        assert_eq!(config.partial_penalty, -3.0);
        assert_eq!(config.correction_penalty, -3.0);
        assert!(config.fuzzy.is_empty());
        assert_eq!(config.completion_min_syllables, 2);
        assert_eq!(config.completion_candidates, 4);
        assert!(config.english_candidates_enabled && config.emoji_candidates_enabled);
    }

    #[test]
    fn correction_defaults_on_and_can_be_explicitly_disabled() {
        for scheme in [
            InputScheme::QuanPin,
            InputScheme::by_name("xiaohe").unwrap(),
        ] {
            let mut config = EngineConfig::new(scheme);
            assert!(config.correction_enabled);
            assert!(config.edge_options().correction);
            config.set("correction_enabled", "0").unwrap();
            assert!(!config.correction_enabled);
            assert_eq!(config.edge_options(), EdgeOptions::PLAIN);
        }
        assert_eq!(crate::SelectionThreshold::default().get(), 2);
        assert!(crate::SelectionThreshold::try_from(0).unwrap().is_off());
        for value in 0..=4 {
            assert_eq!(
                crate::SelectionThreshold::try_from(value).unwrap().get(),
                value as u8
            );
        }
    }

    #[test]
    fn set_updates_counts_and_scores() {
        let mut config = EngineConfig::default();
        config.set("beam_width", "3").unwrap();
        config.set("backoff_penalty", "-2.5").unwrap();
        config.set("max_word_syllables", "4").unwrap();
        config.set("max_keys", "65535").unwrap();
        config.set("correction_penalty", "-6.9").unwrap();
        config.set("completion_candidates", "2").unwrap();
        config.set("user_unigram_floor", "-6.5").unwrap();
        assert_eq!(config.beam_width, 3);
        assert_eq!(config.backoff_penalty, -2.5);
        assert_eq!(config.max_word_syllables, 4);
        assert_eq!(config.max_keys, 65535);
        assert_eq!(config.correction_penalty, -6.9);
        assert_eq!(config.completion_candidates, 2);
        assert_eq!(config.user_unigram_floor, -6.5);
    }

    #[test]
    fn flags_take_zero_or_one_and_build_the_edge_options() {
        let mut config = EngineConfig::default();
        config.set("correction_enabled", "1").unwrap();
        assert!(config.edge_options().correction);
        config.set("correction_enabled", "0").unwrap();
        for rule in FUZZY_RULES {
            config.set(&format!("fuzzy_{}", rule.name()), "1").unwrap();
        }
        config.set("fuzzy_r_l", "0").unwrap();
        let options = config.edge_options();
        assert!(!options.correction);
        assert!(options.fuzzy.contains(FuzzyRule::ZZh) && !options.fuzzy.contains(FuzzyRule::RL));
        assert_eq!(options.fuzzy.bits().count_ones(), 10);
        for bad_value in ["2", "true", "", "-1"] {
            assert!(matches!(
                config.set("correction_enabled", bad_value),
                Err(Error::BadTunable { .. })
            ));
            assert!(matches!(
                config.set("fuzzy_z_zh", bad_value),
                Err(Error::BadTunable { .. })
            ));
        }
        assert!(matches!(
            config.set("fuzzy_zh_z", "1"),
            Err(Error::UnknownTunable { .. })
        ));
    }

    #[test]
    fn jianpin_flag_controls_edge_options() {
        let mut c = EngineConfig::new(InputScheme::QuanPin);
        assert!(c.edge_options().abbrev); // 默认开
        c.jianpin_enabled = false;
        assert!(!c.edge_options().abbrev);
    }

    #[test]
    fn set_rejects_unknown_zero_overflow_and_nan() {
        let mut config = EngineConfig::default();
        assert!(matches!(
            config.set("nope", "1"),
            Err(Error::UnknownTunable { .. })
        ));
        assert!(matches!(
            config.set("beam_width", "0"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("max_word_syllables", "9"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("placeholder_score", "nan"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("abbrev_penalty", "inf"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("span_candidates", "x"),
            Err(Error::BadTunable { .. })
        ));
        assert!(matches!(
            config.set("max_keys", "70000"),
            Err(Error::BadTunable { .. })
        ));
        assert_eq!(config, EngineConfig::default());
        let message = config.set("nope", "1").unwrap_err().to_string();
        assert!(message.contains("beam_width"), "{message}");
        assert!(message.contains("fuzzy_uan_uang"), "{message}");
        assert!(message.contains("correction_enabled"), "{message}");
        assert!(message.contains("user_unigram_floor"), "{message}");
    }
}
