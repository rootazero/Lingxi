use lingxi_pinyin::InputScheme;

use crate::constants::{MAX_CANDIDATES, MAX_KEYS, MAX_PATHS_PER_START, MAX_WORD_SYLLABLES};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct EngineConfig {
    pub scheme: InputScheme,
    pub max_keys: usize,
    pub max_candidates: usize,
    pub max_paths_per_start: usize,
    pub max_word_syllables: usize,
}

impl EngineConfig {
    pub fn new(scheme: InputScheme) -> EngineConfig {
        EngineConfig {
            scheme,
            max_keys: MAX_KEYS,
            max_candidates: MAX_CANDIDATES,
            max_paths_per_start: MAX_PATHS_PER_START,
            max_word_syllables: MAX_WORD_SYLLABLES,
        }
    }
}

impl Default for EngineConfig {
    fn default() -> Self {
        EngineConfig::new(InputScheme::QuanPin)
    }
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
    }
}
