//! 学习接线（spec §7.4、§7.5、§8.1、§8.3）：挂 learner、学习开关、全覆盖上屏的回调、落盘委托与
//! 落盘提示、合成清空后的可见性同步、显式快照维护与末词重解析。引擎自身不做文件 I/O。
use super::Engine;
use crate::commit::{LastWord, confirmed_expression, joined_word};
use crate::error::Error;
use crate::learner::{
    Commit, CommittedSegment, Learner, LearningStatistics, MaintainOutcome, SegmentSource,
};
use crate::lexicon::is_user;
use statistics::{EnglishCommitKind, UsageDelta};

pub(super) fn usage_delta(
    segments: &[CommittedSegment],
    english_kind: EnglishCommitKind,
) -> UsageDelta {
    let mut delta = UsageDelta::default();
    for segment in segments {
        let part = UsageDelta::from_text(
            &segment.text,
            if segment.source == SegmentSource::English {
                english_kind
            } else {
                EnglishCommitKind::Direct
            },
        );
        delta.usage.hanzi = delta.usage.hanzi.saturating_add(part.usage.hanzi);
        delta.usage.english_words = delta
            .usage
            .english_words
            .saturating_add(part.usage.english_words);
        if part.usage.hanzi > 0 {
            delta.usage.chinese_words = delta.usage.chinese_words.saturating_add(1);
        }
        delta.english.extend(part.english);
    }
    if segments.iter().any(|s| !s.text.is_empty()) {
        delta.usage.commits = 1;
    }
    delta
}

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, mut learner: Box<dyn Learner>) -> Engine {
        if self.composition.is_empty()
            && let Some(day) = self.learning_day
        {
            learner.set_day(day);
        }
        // Replacement can change the dictionary even when the new numeric epoch matches.
        self.clear_expression_memory();
        self.advance_revision();
        self.user_epoch = learner.user_words_epoch();
        self.learner = Some(learner);
        self.relattice();
        self
    }

    /// Set UTC days since Unix epoch without changing an active composition's ranking.
    pub fn set_learning_day(&mut self, day: u32) {
        let day = self.learning_day.map_or(day, |previous| previous.max(day));
        if self.learning_day == Some(day) {
            return;
        }
        self.learning_day = Some(day);
        if self.composition.is_empty() && self.sync_learner() {
            self.relattice();
        }
    }

    /// 学习开关（默认开）。关时不调 `on_commit`、不推进 tick，用户词仍可查；宿主在密码框与安全
    /// 输入场景关闭，离开后恢复（spec §7.5 宿主契约）。
    pub fn set_learning(&mut self, enabled: bool) {
        if !enabled {
            self.clear_expression_memory();
        }
        let changed = self.learning != enabled;
        self.learning = enabled;
        if changed && self.is_wubi86() && !self.keys().is_empty() {
            self.refresh_wubi86();
            self.advance_revision();
        }
    }

    /// 学习统计快照（settings UI Task 6，2026-10-21）：只读、无副作用、不落盘。
    ///
    /// `enabled` 始终来自引擎自己的学习开关；其余字段来自 `Learner::statistics`，
    /// 没有 learner 或实现不提供统计时全为 0（不凭空造数）。
    pub fn learning_statistics(&self) -> LearningStatistics {
        let mut statistics = self
            .learner
            .as_ref()
            .and_then(|learner| learner.statistics())
            .unwrap_or_default();
        statistics.enabled = self.learning;
        statistics
    }

    /// `learner.persist_hint() || reset_pending`，与 `Frame.persist_hint` 同值。宿主切换上下文调
    /// `reset()` 后查它，为真即调 `persist()`。
    pub fn persist_hint(&self) -> bool {
        self.reset_pending || self.learner.as_ref().is_some_and(|l| l.persist_hint())
    }

    /// 唯一落盘入口（spec §8.3），不属于 Track A：宿主只在空闲或停用时调。委托 `Learner::persist`；
    /// 无 learner 时 `Ok(())`。失败只返回错误，内存表照旧、`dirty` 保持；`reset_pending` 不论成败清零。
    /// 返回时合成为空就应用推迟的可见性变更，否则等合成清空；不合并快照；只有 epoch 真的变了才重放
    /// 空词图（上下文与用户词典都没变时重放是白做）。
    pub fn persist(&mut self) -> Result<(), Error> {
        let Some(learner) = self.learner.as_mut() else {
            return Ok(());
        };
        let result = learner.persist();
        self.reset_pending = false;
        if result.is_ok() {
            self.dirty = false;
        }
        if self.composition.is_empty() && self.sync_learner() {
            self.relattice();
        }
        result.map_err(Error::Learning)
    }

    /// 宿主在空闲或停用时显式合并用户词快照，不读时钟、不做文件 I/O。
    /// 合成非空时不调用 learner；成功后按 epoch 重解析末词，必要时重放空词图。
    /// 不清理脏标记，也不代替 `persist`。
    pub fn maintain(&mut self) -> Result<MaintainOutcome, Error> {
        // 维护窗口顺带回收已失效的纠错登记项（键入路径只推进 revision）。
        self.reclaim_corrections();
        if !self.composition.is_empty() {
            return Ok(MaintainOutcome::Deferred);
        }
        let Some(learner) = self.learner.as_mut() else {
            return Ok(MaintainOutcome::Unchanged);
        };
        let merged = learner.maintain()?;
        if self.sync_learner() {
            self.relattice();
        }
        Ok(if merged {
            MaintainOutcome::Merged
        } else {
            MaintainOutcome::Unchanged
        })
    }

    /// 清除学习统计（个人热度与个人 n-gram），保留用户词条、读音、墓碑与逻辑 tick。
    ///
    /// - 合成非空时返回 `Deferred`，且**完全不改动**引擎与 learner：不清 `last_commit`、
    ///   不动词图、不叫 learner（不在半句中间改权重/丢残句），调用方等合成清空后重试。
    /// - 无 learner 时返回 `Unchanged`。
    /// - 成功清到统计（或 epoch 因此变了）返回 `Merged`，其余 `Unchanged`。
    ///
    /// 仅在合成已空、真正执行清除时，才同时清掉本会话的短期上下文（`last_commit`），否则清完
    /// 之后的第一句还接着旧 n-gram 的前文。上下文是词图的一部分（`relattice` 把 `context()` 交给
    /// `Lattice::rebuild`，而增量 `push_key` 只沿用上一次建图的 context），所以置空后必须重放空
    /// 词图，否则下一个键的增量起点仍是旧前文。不碰 `dirty` 与待持久化用户词，也不代替 `persist`。
    pub fn clear_learning_statistics(&mut self) -> Result<MaintainOutcome, Error> {
        if !self.composition.is_empty() {
            // 真正的 Deferred：合成进行中时零改动，连纠错回收都不做。
            return Ok(MaintainOutcome::Deferred);
        }
        let cleared = match self.learner.as_mut() {
            Some(learner) => learner.clear_statistics(),
            None => Ok(false),
        };
        // A post-marker failure can already have changed the learner epoch. Keep that
        // baseline synchronization, while a pre-marker error preserves usable context.
        let epoch_changed = self.sync_learner();
        if cleared.is_ok() || epoch_changed {
            self.last_commit = None;
            if cleared.is_ok() {
                self.clear_expression_memory();
            }
            self.reclaim_corrections();
            self.relattice();
        }
        let cleared = cleared.map_err(Error::Learning)?;
        Ok(if cleared || epoch_changed {
            MaintainOutcome::Merged
        } else {
            MaintainOutcome::Unchanged
        })
    }

    /// Clear only personal expressions; the learner must commit its empty file before
    /// changing memory. Refusal and errors preserve the current expression identities.
    pub fn clear_personal_expressions(&mut self) -> Result<MaintainOutcome, Error> {
        if !self.composition.is_empty() {
            return Ok(MaintainOutcome::Deferred);
        }
        let cleared = match self.learner.as_mut() {
            Some(learner) => learner.clear_personal_expressions()?,
            None => false,
        };
        let epoch_changed = self.sync_learner();
        self.clear_expression_memory();
        self.reclaim_corrections();
        self.relattice();
        Ok(if cleared || epoch_changed {
            MaintainOutcome::Merged
        } else {
            MaintainOutcome::Unchanged
        })
    }

    /// 全覆盖上屏的收尾：清空合成、记住末词，学习开启且挂了 learner 时以 `Commit` 回调
    /// （`context` 是本次之前的末词文本，`joined` 由引擎按建词规则填）并记脏，再收尾。
    pub(super) fn finish_commit(
        &mut self,
        segments: Vec<CommittedSegment>,
        last: Option<LastWord>,
        active_selection: Option<crate::ActiveSelection>,
    ) {
        if self.draft_destination {
            self.composition.clear();
            self.relattice();
            return;
        }
        self.pending_usage = Some(usage_delta(&segments, EnglishCommitKind::Candidate));
        self.pending_confirmed_expression =
            self.finish_commit_gated(segments, last, true, active_selection);
    }

    /// 同 [`Self::finish_commit`]，但 `allow_learning == false` 时跳过学习回调
    /// 与脏标记：合成清空、末词、`settle` 等 Track A 收尾照旧。L2 候选默认走这条路径，
    /// 只有宿主显式上报用户学习开关（且引擎学习本身开启）才允许把 AI 词写进学习层。
    pub(super) fn finish_commit_gated(
        &mut self,
        segments: Vec<CommittedSegment>,
        last: Option<LastWord>,
        allow_learning: bool,
        active_selection: Option<crate::ActiveSelection>,
    ) -> Option<crate::ConfirmedExpression> {
        if self.draft_destination {
            self.composition.clear();
            self.relattice();
            return None;
        }
        let confirmed = (allow_learning && self.learning)
            .then(|| confirmed_expression(&segments))
            .flatten();
        if confirmed.is_none() {
            self.clear_expression_memory();
        }
        self.expression_memory.pending = confirmed.clone();
        let context = self.last_commit.as_ref().map(|w| w.text.clone());
        let active_selections: Vec<_> = self
            .composition
            .segments
            .iter()
            .filter_map(|segment| segment.active_selection.clone())
            .chain(active_selection)
            .collect();
        // 只有分段、L2 和私有表达可收录。普通整句拆出的 Sentence 段没有 selected 标记。
        let record_expression = !self.composition.segments.is_empty()
            || matches!(segments.as_slice(), [segment] if segment.source == SegmentSource::L2Candidate
                || (segment.source == SegmentSource::Sentence && segment.selected));
        self.composition.clear();
        self.last_commit = last;
        if allow_learning && self.learning && self.learner.is_some() {
            let joined = joined_word(&segments, &self.lexicon());
            let commit = Commit {
                segments,
                context,
                joined,
                confirmed: confirmed.clone(),
            };
            if let Some(learner) = self.learner.as_mut() {
                if record_expression {
                    learner.on_commit(&commit);
                } else {
                    learner.on_ordinary_commit(&commit);
                }
                learner.on_active_selections(&active_selections);
            }
            self.dirty = true;
        }
        self.settle();
        confirmed
    }

    /// 合成刚清空后的收尾：应用 learner 推迟的轻量可见性变更，epoch 变了就重解析末词 id，
    /// 再重放空词图（上下文可能变了）。
    pub(super) fn settle(&mut self) {
        if self.is_wubi86() && self.composition.is_empty() {
            self.wubi86.candidates.clear();
        }
        self.sync_learner();
        self.relattice();
    }

    /// 应用推迟的可见性变更；返回 epoch 是否变了（变了才重解析末词）。
    fn sync_learner(&mut self) -> bool {
        let Some(learner) = self.learner.as_mut() else {
            return false;
        };
        if let Some(day) = self.learning_day {
            learner.set_day(day);
        }
        learner.rebuild_if_pending();
        let epoch = learner.user_words_epoch();
        if epoch == self.user_epoch {
            return false;
        }
        self.user_epoch = epoch;
        self.advance_revision();
        let last = self.last_commit.take();
        self.last_commit = last.and_then(|last| self.re_resolve(last));
        true
    }

    /// 用户词 id 在隐藏、槽复用或合并后可能失效：按规范音节与文本在两本词典里重新找；base 词 id 稳定，原样保留。
    /// `find` 先查 base：用户词若已同音同字进了 base（换了更大的基座），末词改指 base id（同形
    /// 优先 base）。两本都找不到（用户词被逐出或隐藏）时末词为 `None`，下次从句首起算。
    fn re_resolve(&self, last: LastWord) -> Option<LastWord> {
        if !is_user(last.id) {
            return Some(last);
        }
        let id = self.lexicon().find(&last.syllables, &last.text)?;
        Some(LastWord { id, ..last })
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::rc::Rc;

    use dict::Dictionary;
    use pinyin::InputScheme;

    use crate::learner::{
        Commit, CommittedSegment, LearnError, Learner, MaintainOutcome, SegmentSource,
    };
    use crate::lexicon::UserLexicon;
    use crate::scorer::Context;
    use crate::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
    use crate::{Base, Engine, EngineConfig, Frame, KeyEvent};

    #[test]
    fn learning_day_is_deferred_until_idle() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default())
            .with_learner(Box::new(ClearFake::new(&obs, 0)));
        engine.set_learning_day(20_000);
        assert_eq!(obs.borrow().days.last(), Some(&20_000));
        engine.handle(KeyEvent::Char(b'n'));
        engine.handle(KeyEvent::Char(b'i'));
        let revision = engine.revision;
        let epoch = engine.user_epoch;
        engine.set_learning_day(20_030);
        engine.set_learning_day(20_010);
        assert_eq!(obs.borrow().days.last(), Some(&20_000));
        assert_eq!(engine.revision, revision);
        assert_eq!(engine.user_epoch, epoch);
        assert_eq!(engine.keys(), b"ni");
        engine.reset();
        assert_eq!(obs.borrow().days.last(), Some(&20_030));
    }

    #[test]
    fn learning_day_reaches_a_replacement_learner_without_advancing_commit() {
        let first = Rc::new(RefCell::new(Obs::default()));
        let second = Rc::new(RefCell::new(Obs::default()));
        let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::default())
            .with_learner(Box::new(ClearFake::new(&first, 0)));
        engine.set_learning_day(0);
        let engine = engine.with_learner(Box::new(ClearFake::new(&second, 0)));
        assert_eq!(second.borrow().days.last(), Some(&0));
        assert!(first.borrow().commits.is_empty());
        assert!(second.borrow().commits.is_empty());
        assert!(!engine.persist_hint());
    }

    #[test]
    fn emoji_usage_is_not_learned_or_counted_as_a_commit() {
        let delta = super::usage_delta(
            &[CommittedSegment {
                text: "👌".into(),
                syllables: Vec::new(),
                source: SegmentSource::Raw,
                selected: true,
            }],
            statistics::EnglishCommitKind::Candidate,
        );
        assert_eq!(delta.usage.commits, 1);
        assert_eq!(delta.usage.hanzi, 0);
        assert_eq!(delta.usage.chinese_words, 0);
        assert_eq!(delta.usage.english_words, 0);
        assert!(delta.english.is_empty());
    }

    #[test]
    fn usage_mixed_sources_preserve_english_kinds_at_commit_boundary() {
        let segments = vec![
            CommittedSegment {
                text: "你".into(),
                syllables: vec![],
                source: SegmentSource::Static(1),
                selected: true,
            },
            CommittedSegment {
                text: "App".into(),
                syllables: vec![],
                source: SegmentSource::English,
                selected: true,
            },
            CommittedSegment {
                text: "raw-word".into(),
                syllables: vec![],
                source: SegmentSource::Raw,
                selected: false,
            },
        ];
        let delta = super::usage_delta(&segments, statistics::EnglishCommitKind::Candidate);
        assert_eq!(delta.usage.commits, 1);
        assert_eq!(delta.usage.chinese_words, 1);
        assert_eq!(
            delta.english[0].kind,
            statistics::EnglishCommitKind::Candidate
        );
        assert_eq!(delta.english[1].kind, statistics::EnglishCommitKind::Direct);
    }
    #[derive(Default)]
    struct Obs {
        days: Vec<u32>,
        commits: Vec<Commit>,
        clears: u32,
        persists: u32,
        /// 最近一次 `clear_statistics` 返回后内存里还剩多少条统计 / 用户词条。
        weights_left: usize,
        bigrams_left: usize,
        words_left: usize,
        /// 那次调用时学到的逻辑 tick（清统计不许回拨它）。
        tick_at_clear: u32,
    }

    /// 可清除的假学习层：统计（weights / bigrams）与用户词条分开放，便于断言「清统计不动词条」。
    struct ClearFake {
        user: Option<Dictionary>,
        epoch: u32,
        tick: u32,
        weights: HashMap<String, f32>,
        bigrams: HashMap<(String, String), (f32, f32)>,
        obs: Rc<RefCell<Obs>>,
        /// 0 = 成功；1 = 已清内存并落标记后报错；2 = 什么都没动就报错。
        fail_clear: u8,
        pending: bool,
    }

    impl ClearFake {
        fn new(obs: &Rc<RefCell<Obs>>, fail_clear: u8) -> ClearFake {
            ClearFake {
                user: Some(user_dictionary(&[("豪的", "hao de")])),
                epoch: 1,
                tick: 0,
                weights: HashMap::from([("豪".into(), 1.5), ("的".into(), 0.5)]),
                bigrams: HashMap::from([(("豪".into(), "的".into()), (0.0, 0.5))]),
                obs: Rc::clone(obs),
                fail_clear,
                pending: false,
            }
        }
    }

    impl Learner for ClearFake {
        fn set_day(&mut self, day: u32) {
            self.obs.borrow_mut().days.push(day);
        }

        fn user_words(&self) -> Option<&dyn UserLexicon> {
            self.user.as_ref().map(|dict| dict as &dyn UserLexicon)
        }

        fn user_words_epoch(&self) -> u32 {
            self.epoch
        }

        fn weight(&self, text: &str) -> f32 {
            self.weights.get(text).copied().unwrap_or(0.0)
        }

        fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
            let prev = context.last()?;
            self.bigrams
                .get(&(prev.to_string(), word.to_string()))
                .copied()
        }

        fn on_commit(&mut self, commit: &Commit) {
            self.tick += 1;
            self.pending = true;
            self.obs.borrow_mut().commits.push(commit.clone());
        }

        fn persist_hint(&self) -> bool {
            self.pending
        }

        fn persist(&mut self) -> Result<(), LearnError> {
            self.obs.borrow_mut().persists += 1;
            self.pending = false;
            Ok(())
        }

        fn clear_statistics(&mut self) -> Result<bool, LearnError> {
            {
                let mut obs = self.obs.borrow_mut();
                obs.clears += 1;
                obs.tick_at_clear = self.tick;
            }
            // 2 = 标记都没写成：内存与磁盘都不动，直接报错。
            if self.fail_clear == 2 {
                let mut obs = self.obs.borrow_mut();
                obs.weights_left = self.weights.len();
                obs.bigrams_left = self.bigrams.len();
                obs.words_left = usize::from(self.user.is_some());
                return Err(LearnError::Io(std::io::Error::other("marker write failed")));
            }
            // 1 = 与真实实现一样：标记已落、内存统计已清，之后的写失败。
            let had = !self.weights.is_empty() || !self.bigrams.is_empty();
            self.weights.clear();
            self.bigrams.clear();
            if had {
                self.epoch += 1;
            }
            {
                let mut obs = self.obs.borrow_mut();
                obs.weights_left = self.weights.len();
                obs.bigrams_left = self.bigrams.len();
                obs.words_left = usize::from(self.user.is_some());
            }
            if self.fail_clear == 1 {
                return Err(LearnError::Persist {
                    file: "statistics.clear".into(),
                    source: std::io::Error::other("io"),
                });
            }
            Ok(had)
        }
    }

    fn engine_with(obs: &Rc<RefCell<Obs>>, fail_clear: u8) -> Engine {
        Engine::new(
            sample_base_with_lm(),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(ClearFake::new(obs, fail_clear)))
    }

    fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
        let mut frame = Frame::default();
        for &key in keys.as_bytes() {
            frame = engine.handle(KeyEvent::Char(key));
        }
        frame
    }

    /// 提交当前第 0 位候选。
    fn select_first(engine: &mut Engine) -> String {
        engine
            .handle(KeyEvent::Select(0))
            .commit
            .expect("select commits")
    }

    /// 合成状态快照：键数、已上屏文本、preedit 文本、候选文本。
    fn view(engine: &Engine) -> (usize, String, Vec<String>, Vec<String>) {
        let frame = engine.frame();
        (
            engine.composition.total_keys(),
            engine.composition.committed_text(),
            frame.preedit.iter().map(|s| s.text.clone()).collect(),
            frame
                .candidates
                .iter()
                .map(|c| engine.resolve(&c.text).to_string())
                .collect(),
        )
    }

    fn weight_of(engine: &Engine, text: &str) -> f32 {
        engine.learner.as_ref().map_or(0.0, |l| l.weight(text))
    }

    fn logp_of(engine: &Engine, context: &[&str], word: &str) -> Option<(f32, f32)> {
        engine
            .learner
            .as_ref()
            .and_then(|l| l.personal_log_prob(context, word))
    }

    #[test]
    fn clear_defers_while_composing_and_keeps_the_raw() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = engine_with(&obs, 0);
        // 先上屏一次留下前文，再起一个新合成：Deferred 时连前文都不许动。
        type_keys(&mut engine, "haode");
        select_first(&mut engine);
        type_keys(&mut engine, "de");
        let before = view(&engine);
        assert!(before.0 > 0 && !before.2.is_empty());

        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Deferred
        );
        let obs = obs.borrow();
        assert_eq!(obs.clears, 0, "合成非空时不叫 learner");
        drop(obs);
        assert_eq!(view(&engine), before, "合成、preedit 与候选一字不动");
        assert!(weight_of(&engine, "豪") > 0.0, "统计也没被动过");
        assert!(engine.last_commit.is_some(), "Deferred 连前文都不动");
        assert_eq!(engine.context(), Context::Start);
    }

    #[test]
    fn clear_without_a_learner_is_unchanged() {
        let mut engine = Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::new(InputScheme::QuanPin),
        );
        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Unchanged
        );
    }

    #[test]
    fn clear_drops_statistics_but_keeps_user_words_and_never_rewinds_the_tick() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = engine_with(&obs, 0);
        // 先学一次，让 tick 有个非零值。
        type_keys(&mut engine, "haode");
        select_first(&mut engine);

        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Merged
        );
        {
            let obs = obs.borrow();
            assert_eq!(obs.clears, 1);
            assert_eq!((obs.weights_left, obs.bigrams_left), (0, 0), "统计清空");
            assert_eq!(obs.words_left, 1, "用户词条保留");
            assert_eq!(obs.tick_at_clear, 1, "tick 不回拨");
        }
        assert_eq!(weight_of(&engine, "豪"), 0.0);
        assert!(logp_of(&engine, &["豪"], "的").is_none());

        // 用户词仍然可打：候选里还有它。
        let frame = type_keys(&mut engine, "haode");
        assert!(
            frame
                .candidates
                .iter()
                .any(|c| engine.resolve(&c.text) == "豪的"),
            "用户词条没有被清掉"
        );

        // 重复调用幂等：内存里没有统计也照旧成功，不报错、不再动 tick。
        engine.handle(KeyEvent::Escape);
        assert!(engine.composition.is_empty());
        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Unchanged,
            "已经没有统计可清"
        );
        assert_eq!(obs.borrow().clears, 2);
        assert_eq!(obs.borrow().tick_at_clear, 1);
    }

    #[test]
    fn clear_forgets_the_session_context_after_a_commit() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = engine_with(&obs, 0);
        type_keys(&mut engine, "haode");
        select_first(&mut engine);
        assert_eq!(obs.borrow().commits.len(), 1, "上屏先学一次");

        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Merged
        );
        type_keys(&mut engine, "haode");
        select_first(&mut engine);

        let obs = obs.borrow();
        assert_eq!(obs.commits.len(), 2);
        assert_eq!(
            obs.commits[1].context, None,
            "清完以后第一句不再接旧 n-gram 的前文"
        );
    }

    #[test]
    fn a_failed_clear_that_already_dropped_memory_statistics_still_syncs_the_epoch() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = engine_with(&obs, 1);
        // 先留下待持久化的用户词（一次上屏置脏）。
        type_keys(&mut engine, "haode");
        select_first(&mut engine);
        let hint_before = engine.persist_hint();
        assert!(hint_before);

        let err = engine.clear_learning_statistics().unwrap_err();
        assert!(
            matches!(err, crate::Error::Learning(LearnError::Persist { .. })),
            "{err}"
        );
        {
            let obs = obs.borrow();
            assert_eq!(obs.clears, 1);
            assert_eq!((obs.weights_left, obs.bigrams_left), (0, 0), "内存统计已清");
            assert_eq!(obs.words_left, 1, "用户词条还在");
            assert_eq!(obs.tick_at_clear, 1);
        }
        // epoch 已同步：旧热度视图不会在失败路径上复活。
        assert_eq!(weight_of(&engine, "豪"), 0.0);
        assert!(logp_of(&engine, &["豪"], "的").is_none());
        assert_eq!(engine.persist_hint(), hint_before, "待持久化用户词没被丢掉");

        // 清统计不代替 persist：该落的盘照旧要落。
        engine.persist().unwrap();
        assert_eq!(obs.borrow().persists, 1);
    }

    #[test]
    fn a_failed_clear_without_any_mutation_leaves_statistics_untouched() {
        let obs = Rc::new(RefCell::new(Obs::default()));
        let mut engine = engine_with(&obs, 2);
        let err = engine.clear_learning_statistics().unwrap_err();
        assert!(
            matches!(err, crate::Error::Learning(LearnError::Io(_))),
            "{err}"
        );
        {
            let obs = obs.borrow();
            assert_eq!(obs.clears, 1);
            assert_eq!(
                (obs.weights_left, obs.bigrams_left, obs.words_left),
                (2, 1, 1),
                "统计与词条都原样"
            );
        }
        assert!(weight_of(&engine, "豪") > 0.0);
        assert!(logp_of(&engine, &["豪"], "的").is_some());
    }

    #[test]
    fn a_learner_without_clear_support_reports_unsupported() {
        let mut engine = Engine::new(
            sample_base_with_lm(),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(FakeLearner::default()));
        let err = engine.clear_learning_statistics().unwrap_err();
        assert!(
            matches!(&err, crate::Error::Learning(LearnError::Io(e)) if e.kind() == std::io::ErrorKind::Unsupported),
            "{err}"
        );
    }

    #[test]
    fn clear_without_a_learner_rebuilds_the_lattice_so_the_next_key_starts_fresh() {
        let mut engine = Engine::new(
            sample_base_with_lm(),
            EngineConfig::new(InputScheme::QuanPin),
        );
        type_keys(&mut engine, "haode");
        select_first(&mut engine);
        assert!(engine.last_commit.is_some(), "上屏后引擎记着前文");
        assert_eq!(engine.context(), Context::Start);
        assert_eq!(engine.lattice.context(), Context::Start);

        assert_eq!(
            engine.clear_learning_statistics().unwrap(),
            MaintainOutcome::Unchanged
        );
        assert!(engine.last_commit.is_none());
        assert_eq!(engine.context(), Context::Start);
        assert_eq!(
            engine.lattice.context(),
            Context::Start,
            "词图必须一起重放，否则下一个键的增量起点还是旧前文"
        );

        // 下一个键走增量建图：候选必须等于全新引擎在句首起算的结果。
        type_keys(&mut engine, "de");
        let mut fresh = Engine::new(
            sample_base_with_lm(),
            EngineConfig::new(InputScheme::QuanPin),
        );
        type_keys(&mut fresh, "de");
        assert_eq!(view(&engine), view(&fresh), "与全新引擎逐候选一致");
    }
}
