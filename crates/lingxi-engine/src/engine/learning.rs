//! 学习接线（spec §7.4、§7.5、§8.1）：挂 learner、学习开关、全覆盖上屏的回调与合成清空后的收尾。
use super::Engine;
use crate::commit::{LastWord, joined_word};
use crate::learner::{Commit, CommittedSegment, Learner};

impl Engine {
    /// 挂上学习层（spec §7.5）。不挂时引擎行为与分期 3.5 逐字节相同。
    pub fn with_learner(mut self, learner: Box<dyn Learner>) -> Engine {
        self.learner = Some(learner);
        self.relattice();
        self
    }

    /// 学习开关（默认开）。关时不调 `on_commit`、不推进 tick，用户词仍可查；宿主在密码框与安全
    /// 输入场景关闭，离开后恢复（spec §7.5 宿主契约）。
    pub fn set_learning(&mut self, enabled: bool) {
        self.learning = enabled;
    }

    /// 全覆盖上屏的收尾：清空合成、记住末词，学习开启且挂了 learner 时以 `Commit` 回调
    /// （`context` 是本次之前的末词文本，`joined` 由引擎按建词规则填），再收尾。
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
        }
        self.settle();
    }

    /// 合成刚清空后的收尾：重放空词图（Task 9 在此前加上推迟的重建与末词重解析）。
    pub(super) fn settle(&mut self) {
        self.relattice();
    }
}
