//! 辅助段输入状态机：独立于拼音 `Composition` 的「是否活跃 + 已输码」。
//!
//! 只保存辅助码本身（小写 `a–z`，最多 `AUX_CODE_MAX_LEN`）；拼音组合键与词图完全不动。
//! 所有变更返回「是否真的变了」，调用方据此决定是否 `advance_revision`。

use crate::constants::AUX_CODE_MAX_LEN;

#[derive(Clone, Debug, Default)]
pub(crate) struct AuxiliaryState {
    active: bool,
    code: Vec<u8>,
}

impl AuxiliaryState {
    pub(crate) fn is_active(&self) -> bool {
        self.active
    }

    /// 当前码（非活跃态恒为空）。
    pub(crate) fn code(&self) -> &[u8] {
        &self.code
    }

    /// 当前码的显示文本（非活跃态恒为空串）。
    pub(crate) fn code_string(&self) -> String {
        String::from_utf8_lossy(&self.code).into_owned()
    }

    /// 进入空辅助段（活跃、码清空）。
    pub(crate) fn enter(&mut self) {
        self.active = true;
        self.code.clear();
    }

    /// 追加一码；非小写字母忽略，达到码长上限不增长（键仍被消费）。
    pub(crate) fn push(&mut self, key: u8) -> bool {
        if !key.is_ascii_lowercase() || self.code.len() >= AUX_CODE_MAX_LEN {
            return false;
        }
        self.code.push(key);
        true
    }

    /// 删除末码；码空则退出辅助段（不删拼音）。`keep_empty=false` 时删到空码即退出。
    pub(crate) fn backspace(&mut self, keep_empty: bool) -> bool {
        if self.code.is_empty() {
            if self.active {
                self.active = false;
                return true;
            }
            return false;
        }
        self.code.pop();
        if self.code.is_empty() && !keep_empty {
            self.active = false;
        }
        true
    }

    /// 清除辅助态（活跃变非活跃、码清空）。
    pub(crate) fn clear(&mut self) -> bool {
        if self.active || !self.code.is_empty() {
            self.active = false;
            self.code.clear();
            return true;
        }
        false
    }
}
