use engine::{Base, Engine, EngineConfig, KeyEvent};

pub(crate) struct LocalPinyin(Engine);

impl LocalPinyin {
    pub fn new(base: Base) -> Self {
        let mut engine = Engine::new(base, EngineConfig::default());
        engine.set_learning(false);
        Self(engine)
    }

    #[cfg(test)]
    pub fn learning_enabled(&self) -> bool {
        self.0.learning_enabled()
    }

    pub fn candidates(&mut self, raw: &[u8]) -> Vec<String> {
        // The host owns the durable composition decision. This engine keeps
        // no previous composition, selection, or user-learning state.
        self.0.reset();
        if raw.is_empty() {
            return Vec::new();
        }
        let mut frame = self.0.frame();
        for &key in raw {
            frame = self.0.handle(KeyEvent::Char(key));
        }
        let candidates = frame
            .candidates
            .iter()
            .filter(|item| usize::from(item.key_span) == raw.len())
            .take(9)
            .map(|item| self.0.resolve(&item.text).to_owned())
            .collect();
        self.0.reset();
        candidates
    }
}
