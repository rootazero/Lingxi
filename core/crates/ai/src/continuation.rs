//! 与普通候选生命周期隔离的 AI 续写输出。

use crate::{Generation, Source};

/// 独立于普通候选列表的续写对象。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Continuation {
    /// 生成该续写的输入 generation。
    pub generation: Generation,
    /// Provider 返回的续写文本。
    pub text: String,
    /// 触发续写的输入源。
    pub source: Source,
    /// 宿主是否应展示该续写。
    pub visible: bool,
}

impl Continuation {
    #[must_use]
    pub const fn new(generation: Generation, text: String, source: Source) -> Self {
        Self {
            generation,
            text,
            source,
            visible: true,
        }
    }

    pub(crate) fn hide(&mut self) -> bool {
        if !self.visible {
            return false;
        }
        self.visible = false;
        true
    }
}
