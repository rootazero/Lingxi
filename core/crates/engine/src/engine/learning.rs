//! 学习接线（spec §7.4、§7.5、§8.1、§8.3）：挂 learner、学习开关、全覆盖上屏的回调、落盘委托与
//! 落盘提示、合成清空后的可见性同步、显式快照维护与末词重解析。引擎自身不做文件 I/O。
use super::Engine;
use crate::commit::{LastWord, joined_word};
use crate::error::Error;
use crate::learner::{Commit, CommittedSegment, Learner, MaintainOutcome};
use crate::lexicon::is_user;

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, learner: Box<dyn Learner>) -> Engine {
        // Replacement can change the dictionary even when the new numeric epoch matches.
        self.advance_revision();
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

    /// 合成刚清空后的收尾：应用 learner 推迟的轻量可见性变更，epoch 变了就重解析末词 id，
    /// 再重放空词图（上下文可能变了）。
    pub(super) fn settle(&mut self) {
        self.sync_learner();
        self.relattice();
    }

    /// 应用推迟的可见性变更；返回 epoch 是否变了（变了才重解析末词）。
    fn sync_learner(&mut self) -> bool {
        let Some(learner) = self.learner.as_mut() else {
            return false;
        };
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
