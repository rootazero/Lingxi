//! 学习接线（spec §7.4、§7.5、§8.1、§8.3）：挂 learner、学习开关、全覆盖上屏的回调、落盘委托与
//! 落盘提示、合成清空后的推迟重建与末词重解析。引擎自身不做文件 I/O。
use super::Engine;
use crate::commit::{LastWord, joined_word};
use crate::error::Error;
use crate::learner::{Commit, CommittedSegment, Learner};
use crate::lexicon::is_user;

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, learner: Box<dyn Learner>) -> Engine {
        self.user_epoch = learner.user_words_epoch();
        self.learner = Some(learner);
        self.relattice();
        self
    }

    /// 学习开关（默认开）。关时不调 `on_commit`、不推进 tick，用户词仍可查；宿主在密码框与安全
    /// 输入场景关闭，离开后恢复（spec §7.5 宿主契约）。
    pub fn set_learning(&mut self, enabled: bool) {
        self.learning = enabled;
    }

    /// `learner.persist_hint() || reset_pending`，与 `Frame.persist_hint` 同值。宿主切换上下文调
    /// `reset()` 后查它，为真即调 `persist()`。
    pub fn persist_hint(&self) -> bool {
        self.reset_pending || self.learner.as_ref().is_some_and(|l| l.persist_hint())
    }

    /// 唯一落盘入口（spec §8.3），不属于 Track A：宿主只在空闲或停用时调。委托 `Learner::persist`；
    /// 无 learner 时 `Ok(())`。失败只返回错误，内存表照旧、`dirty` 保持；`reset_pending` 不论成败清零。
    /// 返回时合成为空就立即执行推迟的用户词典重建，否则等合成清空。
    pub fn persist(&mut self) -> Result<(), Error> {
        let Some(learner) = self.learner.as_mut() else {
            return Ok(());
        };
        let result = learner.persist();
        self.reset_pending = false;
        if result.is_ok() {
            self.dirty = false;
        }
        if self.composition.is_empty() {
            self.settle();
        }
        result.map_err(Error::Learning)
    }

    /// 全覆盖上屏的收尾：清空合成、记住末词，学习开启且挂了 learner 时以 `Commit` 回调
    /// （`context` 是本次之前的末词文本，`joined` 由引擎按建词规则填）并记脏，再收尾。
    pub(super) fn finish_commit(
        &mut self,
        segments: Vec<CommittedSegment>,
        last: Option<LastWord>,
    ) {
        let context = self.last_commit.as_ref().map(|w| w.text.clone());
        self.composition.clear();
        self.last_commit = last;
        if self.learning && self.learner.is_some() {
            let joined = joined_word(&segments, &self.lexicon());
            let commit = Commit {
                segments,
                context,
                joined,
            };
            if let Some(learner) = self.learner.as_mut() {
                learner.on_commit(&commit);
            }
            self.dirty = true;
        }
        self.settle();
    }

    /// 合成刚清空后的收尾：执行 learner 推迟的用户词典重建，epoch 变了就重解析末词 id，
    /// 再重放空词图（上下文可能变了）。
    pub(super) fn settle(&mut self) {
        self.sync_learner();
        self.relattice();
    }

    fn sync_learner(&mut self) {
        let Some(learner) = self.learner.as_mut() else {
            return;
        };
        learner.rebuild_if_pending();
        let epoch = learner.user_words_epoch();
        if epoch == self.user_epoch {
            return;
        }
        self.user_epoch = epoch;
        let last = self.last_commit.take();
        self.last_commit = last.and_then(|last| self.re_resolve(last));
    }

    /// 用户词 id 在重建后失效：按规范音节与文本在两本词典里重新找；base 词 id 稳定，原样保留。
    fn re_resolve(&self, last: LastWord) -> Option<LastWord> {
        if !is_user(last.id) {
            return Some(last);
        }
        let id = self.lexicon().find(&last.syllables, &last.text)?;
        Some(LastWord { id, ..last })
    }
}
