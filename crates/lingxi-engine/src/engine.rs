//! 引擎门面：事件 → 合成状态 → 词图 → 候选/preedit → `Frame`。按键路径永不 panic、永不
//! 返回错误：非法键忽略，越界选择回显，上下文变化整体重放。
use lingxi_dict::WordId;

use crate::base::Base;
use crate::candidates::assemble::assemble;
use crate::candidates::completion::completions;
use crate::candidates::prefix::{merge, rank};
use crate::candidates::sentence::{Sentence, sentences};
use crate::composition::{Composition, Push};
use crate::config::EngineConfig;
use crate::constants::{EXPLAIN_LOSERS, SENTENCE_ALTERNATIVES};
use crate::lattice::Lattice;
use crate::lexicon::Lexicon;
use crate::preedit::build_preedit;
use crate::scorer::{Context, Scorer};
use crate::types::{Candidate, CandidateKind, Frame, KeyEvent, TextRef};

pub struct Engine {
    base: Base,
    config: EngineConfig,
    composition: Composition,
    lattice: Lattice,
    /// 上一次上屏的末词，作为下一次合成的首词上下文；`reset()` 清空。
    last_commit_word: Option<WordId>,
}

impl Engine {
    pub fn new(base: Base, config: EngineConfig) -> Engine {
        Engine {
            base,
            config,
            composition: Composition::default(),
            lattice: Lattice::new(Context::Start),
            last_commit_word: None,
        }
    }

    pub fn config(&self) -> &EngineConfig {
        &self.config
    }

    /// 剩余（未上屏）按键。
    pub fn keys(&self) -> &[u8] {
        &self.composition.keys
    }

    /// 本次合成里已上屏的段数。
    pub fn segment_count(&self) -> usize {
        self.composition.segments.len()
    }

    pub fn handle(&mut self, event: KeyEvent) -> Frame {
        let commit = match event {
            KeyEvent::Char(key) => {
                self.push_key(key);
                None
            }
            KeyEvent::Backspace => {
                self.backspace();
                None
            }
            KeyEvent::Escape => {
                self.composition.clear();
                self.relattice();
                None
            }
            KeyEvent::Space => self.select(0),
            KeyEvent::Select(index) => self.select(usize::from(index)),
            KeyEvent::Enter => self.enter(),
        };
        let mut frame = self.frame();
        frame.commit = commit;
        frame
    }

    pub fn reset(&mut self) {
        self.composition.clear();
        self.last_commit_word = None;
        self.relattice();
    }

    pub fn frame(&self) -> Frame {
        let (sentences, candidates) = self.candidate_list();
        // preedit 跟候选首位的整句走（空格上屏的就是它）
        let preedit = build_preedit(&self.composition, sentences.first());
        let has_more = candidates.len() > self.config.max_candidates;
        Frame {
            preedit,
            candidates: candidates
                .into_iter()
                .take(self.config.max_candidates)
                .collect(),
            commit: None,
            has_more,
            truncated: self.composition.truncated,
        }
    }

    /// 展开面板分页：每次重算全表再切片（缓存留给分期 5）。
    pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate> {
        self.candidate_list()
            .1
            .into_iter()
            .skip(offset)
            .take(limit)
            .collect()
    }

    /// 当前上下文词的 bigram 后继；无语言模型或无上下文词为空。何时展示由宿主决定。
    pub fn predictions(&self, limit: usize) -> Vec<Candidate> {
        let (Some(lm), Some(word)) = (self.base.lm.as_ref(), self.context_word()) else {
            return Vec::new();
        };
        let lexicon = self.lexicon();
        lm.successors(Some(word), limit)
            .into_iter()
            .filter(|(word_id, _)| (*word_id as usize) < self.base.dict.len())
            .map(|(word_id, _)| Candidate {
                text: TextRef::Static { word_id },
                key_span: 0,
                kind: kind_of(&lexicon, word_id),
            })
            .collect()
    }

    pub fn resolve<'a>(&'a self, text: &'a TextRef) -> &'a str {
        match text {
            TextRef::Static { word_id } => self.lexicon().text(*word_id).unwrap_or(""),
            TextRef::Owned(owned) => owned,
        }
    }

    /// base 与用户两本词典的统一视图（Task 8 起带上 learner 的用户词典）。
    pub(crate) fn lexicon(&self) -> Lexicon<'_> {
        Lexicon::new(&self.base.dict, None)
    }

    /// 计分器：词图、前缀候选、补全与 explain 共用。
    pub(crate) fn scorer(&self) -> Scorer<'_> {
        Scorer::for_base(&self.base, &self.config)
    }

    /// 中选路径的逐弧分数拆解与落选整句；没有键时为空。
    pub fn explain(&self) -> crate::explain::Explain {
        crate::explain::explain(
            &self.lattice,
            &self.scorer(),
            &self.composition.keys,
            SENTENCE_ALTERNATIVES,
            EXPLAIN_LOSERS,
        )
    }

    fn candidate_list(&self) -> (Vec<Sentence>, Vec<Candidate>) {
        let scorer = self.scorer();
        let lexicon = scorer.lexicon();
        let keys = &self.composition.keys;
        let sentences = sentences(&self.lattice, &lexicon, keys, SENTENCE_ALTERNATIVES);
        // R2：前缀词与补全合池，按统一归并键一次排序
        let mut pool = rank(&scorer, &self.config, keys, self.context());
        pool.extend(completions(&self.lattice, &scorer, &self.config));
        let candidates = assemble(&sentences, &merge(pool, &lexicon), &lexicon);
        (sentences, candidates)
    }

    fn context_word(&self) -> Option<WordId> {
        self.composition.last_word().or(self.last_commit_word)
    }

    fn context(&self) -> Context {
        self.context_word().map_or(Context::Start, Context::Word)
    }

    fn relattice(&mut self) {
        let ctx = self.context();
        let scorer = Scorer::for_base(&self.base, &self.config);
        self.lattice
            .rebuild(&scorer, &self.config, &self.composition.keys, ctx);
    }

    fn push_key(&mut self, key: u8) {
        if self.composition.push_key(key, self.config.max_keys) == Push::Pushed {
            let scorer = Scorer::for_base(&self.base, &self.config);
            self.lattice
                .push_key(&scorer, &self.config, &self.composition.keys);
        }
    }

    fn backspace(&mut self) {
        if self.composition.pop_key() {
            self.lattice.pop_key();
        } else if self.composition.restore_segment() {
            self.relattice();
        }
    }

    /// 越界回显；全覆盖候选上屏；部分候选追加成段并以其为上下文重放。
    fn select(&mut self, index: usize) -> Option<String> {
        let (sentences, candidates) = self.candidate_list();
        let candidate = candidates.get(index)?;
        let text = self.resolve(&candidate.text).to_string();
        let span = usize::from(candidate.key_span);
        // 整句候选按文本去重，所以 Owned 候选唯一对应一条整句：取它自己的末词
        let last_word = match &candidate.text {
            TextRef::Static { word_id } => Some(*word_id),
            TextRef::Owned(owned) => sentences
                .iter()
                .find(|s| s.text == *owned)
                .and_then(|s| s.last_word),
        };
        // 补全候选按「覆盖全部剩余键」上屏（spec §7.4），末词是补全词本身
        if span >= self.composition.keys.len() {
            let commit = self.composition.committed_text() + &text;
            self.last_commit_word = last_word;
            // 分期 4：此处调用 Learner::on_commit(segments, context)。
            self.composition.clear();
            self.relattice();
            return Some(commit);
        }
        self.composition.commit_partial(text, last_word, span);
        self.relattice();
        None
    }

    /// 已上屏段文本 + 剩余原始字母；合成为空回显。
    fn enter(&mut self) -> Option<String> {
        if self.composition.is_empty() {
            return None;
        }
        let raw = String::from_utf8_lossy(&self.composition.keys).into_owned();
        let commit = self.composition.committed_text() + &raw;
        self.last_commit_word = if self.composition.keys.is_empty() {
            self.composition.last_word()
        } else {
            None
        };
        self.composition.clear();
        self.relattice();
        Some(commit)
    }
}

fn kind_of(lexicon: &Lexicon<'_>, word_id: WordId) -> CandidateKind {
    if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;
    use lingxi_pinyin::InputScheme;

    fn engine() -> Engine {
        Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
        )
    }

    #[test]
    fn ignores_keys_outside_the_alphabet() {
        let mut engine = engine();
        for key in [b'h', b'1', b'H', b' '] {
            engine.handle(KeyEvent::Char(key));
        }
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
    fn resolves_owned_and_static_text() {
        let engine = engine();
        assert_eq!(engine.resolve(&TextRef::Owned("x".into())), "x");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 0 }), "啊");
        assert_eq!(engine.resolve(&TextRef::Static { word_id: 9999 }), "");
        assert_eq!(
            engine.resolve(&TextRef::Static {
                word_id: 0x8000_0000
            }),
            ""
        );
    }

    #[test]
    fn config_is_exposed() {
        assert_eq!(engine().config().max_keys, 48);
    }
}
