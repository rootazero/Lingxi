use engine::{Base, Engine, EngineConfig, KeyEvent};
use lingxi_windows_offline_settings::{InputScheme, OfflineOptions};

pub(crate) struct LocalPinyin(Engine);

/// What an open auxiliary segment returns to when it is left.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Segment {
    pub pinyin: Vec<u8>,
    /// The first candidate for the pinyin without the segment's filter.
    pub first: Option<String>,
}

#[derive(Default)]
pub(crate) struct CandidateState {
    /// The keys the engine kept: a repeated trigger or an overlong code is dropped.
    pub raw: Vec<u8>,
    pub words: Vec<String>,
    pub annotations: Vec<Option<String>>,
    pub pinyin: String,
    pub auxiliary_trigger: Option<u8>,
    pub segment: Option<Segment>,
    pub accepts_semicolon: bool,
}

impl LocalPinyin {
    pub fn new(base: Base) -> Self {
        let mut engine = Engine::new(base, EngineConfig::default());
        engine.set_learning(false);
        Self(engine)
    }

    /// The current frame is read-only evidence for a locally verified L2 result.
    pub fn proof_engine(&self) -> &Engine {
        &self.0
    }

    pub fn clear_frame(&mut self) {
        self.0.reset();
    }

    pub fn load_auxiliary(&mut self, index: engine::AuxiliaryIndex) {
        self.0.set_auxiliary_index(Some(index));
    }

    pub fn configure(&mut self, options: &OfflineOptions) {
        let name = match options.scheme {
            InputScheme::Quanpin => "quanpin",
            InputScheme::Xiaohe => "xiaohe",
            InputScheme::Ziranma => "ziranma",
            InputScheme::Microsoft => "microsoft",
            InputScheme::Sogou => "sogou",
            InputScheme::Abc => "abc",
            InputScheme::Jiajia => "jiajia",
            InputScheme::Ziguang => "ziguang",
        };
        self.0
            .set_scheme(engine::InputScheme::by_name(name).expect("known Core scheme"));
        self.0.set_jianpin_enabled(options.jianpin);
        let mut mask = pinyin::FuzzyMask::NONE;
        for rule in pinyin::FUZZY_RULES {
            mask = mask.with(rule, options.fuzzy_mask & u32::from(rule.bit()) != 0);
        }
        self.0.set_fuzzy_mask(mask);
        self.0
            .configure_auxiliary(engine::AuxiliaryConfig {
                enabled: options.auxiliary.enabled,
                trigger: options.auxiliary.trigger as u8,
                show_annotations: options.auxiliary.show_annotations,
                keep_empty: options.auxiliary.keep_empty,
            })
            .expect("trigger validated by the snapshot reader");
    }

    #[cfg(test)]
    pub fn learning_enabled(&self) -> bool {
        self.0.learning_enabled()
    }

    #[cfg(test)]
    pub fn candidates(&mut self, raw: &[u8]) -> Vec<String> {
        self.candidates_for(raw).words
    }

    pub fn candidates_for(&mut self, raw: &[u8]) -> CandidateState {
        // The host owns the durable composition decision. This engine keeps
        // no previous composition, selection, or user-learning state.
        self.0.reset();
        if raw.is_empty() {
            return CandidateState::default();
        }
        let mut frame = self.0.frame();
        for &key in raw {
            frame = self.0.handle(KeyEvent::Char(key));
        }
        let auxiliary = self.0.auxiliary_snapshot();
        let pinyin = self.0.keys().to_vec();
        let covered_len = pinyin.len();
        let words: Vec<_> = frame
            .candidates
            .iter()
            .filter(|item| usize::from(item.key_span) == covered_len)
            .map(|item| self.0.resolve(&item.text).to_owned())
            .collect();
        let annotations = words
            .iter()
            .map(|word| self.0.auxiliary_annotation(word))
            .collect();
        let kept = if auxiliary.active {
            let mut kept = pinyin.clone();
            kept.push(auxiliary.trigger);
            kept.extend_from_slice(auxiliary.code.as_bytes());
            kept
        } else {
            raw.to_vec()
        };
        let mut state = CandidateState {
            raw: kept,
            words,
            annotations,
            pinyin: self.0.display_pinyin(),
            auxiliary_trigger: (auxiliary.enabled
                && auxiliary.available
                && self.0.can_accept_input_key(auxiliary.trigger))
            .then_some(auxiliary.trigger),
            segment: None,
            accepts_semicolon: self.0.can_accept_input_key(b';'),
        };
        if auxiliary.active {
            let plain = self.0.handle(KeyEvent::Escape);
            let first = plain
                .candidates
                .iter()
                .find(|item| usize::from(item.key_span) == covered_len)
                .map(|item| self.0.resolve(&item.text).to_owned());
            state.segment = Some(Segment { pinyin, first });
        }
        state
    }
}
