//! Auxiliary configuration, snapshots and entry admission for the engine.
use pinyin::{EdgeOptions, SpellingKind};

use crate::Engine;
use crate::auxiliary::{AuxiliaryConfig, AuxiliaryIndex};

// Only immutable L1 evidence is frozen. Personal-expression tokens and selection
// evidence are rebuilt for the current revision, and utilities remain live.
#[derive(Clone)]
pub(super) struct FrozenCandidates {
    pub sentences: Vec<crate::candidates::sentence::Sentence>,
    pub pool: Vec<crate::candidates::prefix::Ranked>,
    pub candidates: Vec<crate::candidates::evidence::CandidateEvidence>,
}

impl Engine {
    /// 配置辅助码开关 / 引导符；非法引导符返回错误。配置变化会清除当前辅助段（不清拼音）。
    pub fn configure_auxiliary(
        &mut self,
        config: AuxiliaryConfig,
    ) -> Result<(), crate::AuxiliaryError> {
        if !crate::auxiliary::is_valid_trigger(config.trigger) {
            return Err(crate::AuxiliaryError::InvalidTrigger);
        }
        if self.aux_config == config {
            return Ok(());
        }
        self.aux_config = config;
        self.auxiliary_candidates = None;
        self.auxiliary.clear();
        self.advance_revision();
        Ok(())
    }

    /// 挂载 / 卸载辅助码表；表切换清除当前辅助段（保留拼音候选）。
    pub fn set_auxiliary_index(&mut self, index: Option<AuxiliaryIndex>) {
        self.auxiliary_index = index;
        self.auxiliary_candidates = None;
        self.auxiliary.clear();
        self.advance_revision();
    }

    /// 辅助段只读快照（宿主渲染独立 `;code` 段用）。
    pub fn auxiliary_snapshot(&self) -> crate::AuxiliarySnapshot {
        crate::AuxiliarySnapshot {
            enabled: self.aux_config.enabled,
            available: self.auxiliary_index.is_some(),
            active: self.auxiliary.is_active(),
            trigger: self.aux_config.trigger,
            code: self.auxiliary.code_string(),
            show_annotations: self.aux_config.show_annotations,
            keep_empty: self.aux_config.keep_empty,
        }
    }

    /// 候选码注释：辅助态展示实际匹配前缀的码；非辅助态只在 `show_annotations` 下展示首个规范码。
    pub fn auxiliary_annotation(&self, text: &str) -> Option<String> {
        if !self.auxiliary.is_active() && !self.aux_config.show_annotations {
            return None;
        }
        let index = self.auxiliary_index.as_ref()?;
        crate::auxiliary::filter::annotation(index, text, self.auxiliary.code())
    }

    /// 清除辅助段；状态真的变了才推进 revision。
    pub(super) fn clear_auxiliary(&mut self) {
        self.auxiliary_candidates = None;
        if self.auxiliary.clear() {
            self.advance_revision();
        }
    }

    /// 引导符能否触发进入辅助段：启用 + 有表 + 未在辅助段 + 非工具态 + 拼音非空且可证明为完整精确音节。
    pub(super) fn auxiliary_can_enter(&self) -> bool {
        self.aux_config.enabled
            && self.auxiliary_index.is_some()
            && !self.auxiliary.is_active()
            && self.utility_raw.is_none()
            && !self.composition.is_empty()
            && self.has_complete_exact_syllables()
    }

    /// 现有拼音是否存在「完整且全部精确」的音节路径（含撇号分隔）；全拼缩写 / 半音节 / 模糊 / 纠错都非证明。
    fn has_complete_exact_syllables(&self) -> bool {
        let keys = &self.composition.keys;
        if keys.is_empty() {
            return false;
        }
        // Admission proves reachability; candidate enumeration quotas cannot disprove it.
        let mut reachable = vec![false; keys.len() + 1];
        reachable[0] = true;
        for at in 0..keys.len() {
            if !reachable[at] {
                continue;
            }
            for edge in self.config.scheme.edges_at(keys, at, &EdgeOptions::PLAIN) {
                let end = at + usize::from(edge.len);
                if edge.spec.is_separator() {
                    if end < keys.len() {
                        reachable[end] = true;
                    }
                    continue;
                }
                if edge.kind == SpellingKind::Exact && edge.spec.is_exact() {
                    reachable[end] = true;
                }
            }
        }
        reachable[keys.len()]
    }
}
