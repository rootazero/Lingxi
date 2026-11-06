//! Guard the real key transaction against regenerating its complete candidate table.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use super::*;
use std::{cell::Cell, rc::Rc};

struct PreferenceReads(Rc<Cell<usize>>);
impl engine::Learner for PreferenceReads {
    fn user_words(&self) -> Option<&dyn engine::lexicon::UserLexicon> {
        None
    }
    fn user_words_epoch(&self) -> u32 {
        0
    }
    fn weight(&self, _: &str) -> f32 {
        0.0
    }
    fn personal_log_prob(&self, _: &[&str], _: &str) -> Option<(f32, f32)> {
        None
    }
    fn on_commit(&mut self, _: &engine::Commit) {}
    fn persist_hint(&self) -> bool {
        false
    }
    fn selection_preferences(&self, _: &[Vec<u16>]) -> Vec<engine::SelectionPreference> {
        self.0.set(self.0.get() + 1);
        Vec::new()
    }
}

#[test]
fn key_transaction_generates_one_complete_candidate_table() {
    let (_dir, dictionary) = sample_dict();
    let cfg = config(&dictionary, None);
    // SAFETY: The fixture owns its local config/host and serializes all access.
    let host = unsafe { create_host(&cfg) };
    let reads = Rc::new(Cell::new(0));
    let engine_config = engine::EngineConfig {
        max_candidates: 1,
        ..Default::default()
    };
    // SAFETY: No borrowed frame is retained across this test-owned engine replacement.
    unsafe { &mut *host.cast::<LxHostInner>() }.engine = engine::Engine::new(
        engine::Base::from_tsv(SAMPLE_TSV).unwrap(),
        engine_config.clone(),
    )
    .with_learner(Box::new(PreferenceReads(Rc::clone(&reads))));
    let mut reference =
        engine::Engine::new(engine::Base::from_tsv(SAMPLE_TSV).unwrap(), engine_config);
    for key in b"ni" {
        reads.set(0);
        // SAFETY: Exclusive live handle; the frame is consumed before the next host call.
        let frame = unsafe { process(host, &event(LX_EV_CHAR, u64::from(*key))) };
        // The canonical preference query is part of each real evidence evaluation. Counting
        // it observes the duplicate work without adding test counters to production Engine.
        assert!(
            reads.get() <= 1,
            "one key must not evaluate the candidate evidence twice: {} queries",
            reads.get()
        );
        reference.handle(engine::KeyEvent::Char(*key));
        let expected = reference.candidates(0, usize::MAX);
        // SAFETY: No FFI call or borrowed frame is active while inspecting the owned cache.
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.cached_candidate_snapshot.as_ref().unwrap(), &expected);
        assert!(
            expected.len() > 1,
            "must preserve more than Engine's one-item Frame limit"
        );
        // SAFETY: Latest frame remains valid until the next mutating handle call.
        assert_eq!(
            unsafe { (*frame).candidate_count as usize },
            expected.len().min(cfg.page_size as usize)
        );
        let reads_before_lookup = reads.get();
        inner.ensure_candidates().unwrap();
        assert_eq!(
            reads.get(),
            reads_before_lookup,
            "reading the published table must not regenerate it"
        );
    }
    // SAFETY: The test is finished and retains no borrowed frame pointers.
    unsafe { lx_host_destroy(host) };
}
