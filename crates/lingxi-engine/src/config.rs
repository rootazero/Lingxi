//! 运行时可调常数。默认值来自 `constants.rs`；`set` 承接 CLI `--tune 名=值`。
use lingxi_pinyin::InputScheme;

use crate::constants::{
    ABBREV_SPAN_CANDIDATES, BACKOFF_PENALTY, BEAM_WIDTH, MAX_CANDIDATES, MAX_KEYS,
    MAX_PATHS_PER_START, MAX_WORD_SYLLABLES, PLACEHOLDER_SCORE, SPAN_CANDIDATES,
};
use crate::error::Error;

/// `set` 接受的名字，报错时原样列出。
pub const TUNABLES: &str = "max_keys, max_candidates, max_paths_per_start, max_word_syllables, beam_width, span_candidates, abbrev_span_candidates, backoff_penalty, placeholder_score";

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EngineConfig {
    pub scheme: InputScheme,
    pub max_keys: usize,
    pub max_candidates: usize,
    pub max_paths_per_start: usize,
    pub max_word_syllables: usize,
    pub beam_width: usize,
    pub span_candidates: usize,
    pub abbrev_span_candidates: usize,
    pub backoff_penalty: f32,
    pub placeholder_score: f32,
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
            placeholder_score: PLACEHOLDER_SCORE,
        }
    }

    /// 计数项必须 ≥ 1（`max_word_syllables` 还 ≤ 8），分数项必须有限；名字未知报错并列出合法名。
    pub fn set(&mut self, name: &str, value: &str) -> Result<(), Error> {
        match name {
            "max_keys" => self.max_keys = parse_count(name, value, u16::MAX as usize)?,
            "max_candidates" => self.max_candidates = parse_count(name, value, usize::MAX)?,
            "max_paths_per_start" => {
                self.max_paths_per_start = parse_count(name, value, usize::MAX)?;
            }
            "max_word_syllables" => {
                self.max_word_syllables = parse_count(name, value, MAX_WORD_SYLLABLES)?;
            }
            "beam_width" => self.beam_width = parse_count(name, value, usize::MAX)?,
            "span_candidates" => self.span_candidates = parse_count(name, value, usize::MAX)?,
            "abbrev_span_candidates" => {
                self.abbrev_span_candidates = parse_count(name, value, usize::MAX)?;
            }
            "backoff_penalty" => self.backoff_penalty = parse_score(name, value)?,
            "placeholder_score" => self.placeholder_score = parse_score(name, value)?,
            _ => {
                return Err(Error::UnknownTunable {
                    name: name.to_string(),
                    valid: TUNABLES,
                });
            }
        }
        Ok(())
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
        .filter(|v| v.is_finite())
        .ok_or_else(|| bad(name, value))
}

#[cfg(test)]
mod tests {
    use super::*;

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
        assert_eq!(config.backoff_penalty, -4.0);
        assert_eq!(config.placeholder_score, -30.0);
    }

    #[test]
    fn set_updates_counts_and_scores() {
        let mut config = EngineConfig::default();
        config.set("beam_width", "3").unwrap();
        config.set("backoff_penalty", "-2.5").unwrap();
        config.set("max_word_syllables", "4").unwrap();
        config.set("max_keys", "65535").unwrap();
        assert_eq!(config.beam_width, 3);
        assert_eq!(config.backoff_penalty, -2.5);
        assert_eq!(config.max_word_syllables, 4);
        assert_eq!(config.max_keys, 65535);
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
    }
}
