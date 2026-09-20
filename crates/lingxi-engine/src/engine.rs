//! 引擎门面。本计划只实现按键累积与前缀候选；上屏、整句、联想在后续计划接入同一个状态机。
use lingxi_pinyin::quanpin::SEPARATOR_KEY;

use crate::base::Base;
use crate::candidates::prefix::{Ranked, rank};
use crate::config::EngineConfig;
use crate::preedit::build_preedit;
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    base: Base,
    config: EngineConfig,
    keys: Vec<u8>,
    truncated: bool,
}

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine {
            base,
            config,
            keys: Vec::new(),
            truncated: false,
        }
    }

    pub fn config(&self) -> &EngineConfig {
        &self.config
    }

    pub fn keys(&self) -> &[u8] {
        &self.keys
    }

    /// 永不 panic、永不失败：非法键忽略，超长丢弃并标记 `truncated`。
    pub fn handle(&mut self, event: KeyEvent) -> Frame {
        match event {
            KeyEvent::Char(key) => self.push_key(key),
            KeyEvent::Backspace => {
                self.keys.pop();
                self.truncated = false;
            }
            KeyEvent::Escape => self.reset(),
            // 选词与上屏在计划 3 实现；现在只回显当前状态。
            KeyEvent::Space | KeyEvent::Enter | KeyEvent::Select(_) => {}
        }
        self.frame()
    }

    fn push_key(&mut self, key: u8) {
        if !(key.is_ascii_lowercase() || key == SEPARATOR_KEY) {
            return;
        }
        if self.keys.len() >= self.config.max_keys {
            self.truncated = true;
            return;
        }
        self.keys.push(key);
    }

    pub fn reset(&mut self) {
        self.keys.clear();
        self.truncated = false;
    }

    pub fn frame(&self) -> Frame {
        let ranked = self.ranked();
        let preedit = build_preedit(&self.keys, ranked.first());
        let has_more = ranked.len() > self.config.max_candidates;
        let candidates = ranked
            .iter()
            .take(self.config.max_candidates)
            .map(to_candidate)
            .collect();
        Frame {
            preedit,
            candidates,
            commit: None,
            has_more,
            truncated: self.truncated,
        }
    }

    /// 展开面板分页。每次重算；缓存留给计划 3 的 SpanCache。
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate> {
        self.ranked()
            .iter()
            .skip(offset)
            .take(limit)
            .map(to_candidate)
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.base.dict.text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    fn ranked(&self) -> Vec<Ranked> {
        rank(
            &self.base,
            &self.config,
            &self.keys,
            crate::scorer::Context::Start,
        )
    }
}

fn to_candidate(ranked: &Ranked) -> Candidate {
    let kind = if ranked.syllables == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    };
    Candidate {
        text: TextRef::Static {
            word_id: ranked.word_id,
        },
        key_span: ranked.key_span as u16,
        kind,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_pinyin::InputScheme;

    const SAMPLE: &str = include_str!("../../../assets/sample/sample.tsv");

    fn engine() -> Engine {
        Engine::new(
            Base::from_tsv(SAMPLE).unwrap(),
            EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
        )
    }

    #[test]
    fn config_reflects_engine_config_defaults() {
        let engine = engine();
        assert_eq!(engine.config().max_keys, 48);
    }

    #[test]
    fn ignores_keys_outside_the_alphabet() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        engine.handle(KeyEvent::Char(b'1'));
        engine.handle(KeyEvent::Char(b'H'));
        engine.handle(KeyEvent::Char(b' '));
        assert_eq!(engine.keys(), b"h");
    }

    #[test]
    fn truncates_at_max_keys_and_recovers_on_backspace() {
        let mut engine = engine();
        let mut frame = Frame::default();
        for _ in 0..49 {
            frame = engine.handle(KeyEvent::Char(b'a'));
        }
        assert!(frame.truncated);
        assert_eq!(engine.keys().len(), 48);
        let frame = engine.handle(KeyEvent::Backspace);
        assert!(!frame.truncated);
        assert_eq!(engine.keys().len(), 47);
    }

    #[test]
    fn escape_and_reset_clear_everything() {
        let mut engine = engine();
        engine.handle(KeyEvent::Char(b'h'));
        let frame = engine.handle(KeyEvent::Escape);
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        engine.handle(KeyEvent::Char(b'h'));
        engine.reset();
        assert!(engine.keys().is_empty());
    }

    #[test]
    fn unsupported_events_echo_current_state() {
        let mut engine = engine();
        let before = engine.handle(KeyEvent::Char(b'h'));
        assert_eq!(engine.handle(KeyEvent::Space), before);
        assert_eq!(engine.handle(KeyEvent::Enter), before);
        assert_eq!(engine.handle(KeyEvent::Select(0)), before);
    }

    #[test]
    fn resolves_owned_and_static_text() {
        let engine = engine();
        assert_eq!(engine.resolve(&TextRef::Owned("x".into())), "x");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0 }), "啊");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 9999 }), "");
    }
}
