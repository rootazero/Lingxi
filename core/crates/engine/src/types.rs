//! 引擎对外的公共类型。后续计划只扩展，不改名。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyEvent {
    /// ASCII letters; digits are literal only while composing (unlike `Digit`).
    Char(u8),
    /// ASCII digit 2..9; ASCII 1 inserts a spelling boundary. Other bytes are ignored.
    Digit(u8),
    /// Index in the current frame; host identity/generation validation belongs to FFI.
    SelectPinyin(u32),
    Backspace,
    Space,
    Enter,
    Select(u32),
    Escape,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PreeditKind {
    /// 本次合成里已经上屏的段（计划 3 起使用）。
    Committed,
    /// 按最优候选的音节边界分组的按键。
    Pending,
    /// 没有任何候选能解释的按键，原样显示。
    Raw,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PreeditSegment {
    pub text: String,
    pub kind: PreeditKind,
}

/// 候选文本：词库词只传 id，供 FFI 零拷贝；合成出来的整句是新字符串。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TextRef {
    Static { word_id: u32 },
    Owned(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CandidateKind {
    /// Engine-owned local expression identity; the token never crosses the C ABI.
    PersonalExpression {
        token_id: u64,
    },
    Wubi86,
    Sentence,
    Word,
    Char,
    Raw,
    /// Exact candidate loaded from the optional EnglishIndex resource.
    English,
    /// Emoji from the first complete L1 source, inserted in the third available slot.
    Emoji,
    /// 词补全（spec §7.3）：以当前输入为前缀的更长词，覆盖全部剩余键，只作候选。
    Completion,
    /// Opaque single-use utility identity; never enters the Chinese learner.
    Utility {
        token: u64,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Candidate {
    pub text: TextRef,
    /// 该候选覆盖的按键数（从当前起点算）。
    pub key_span: u16,
    pub kind: CandidateKind,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PinyinChoice {
    pub text: String,
    pub key_span: u16,
}

/// 每次事件后按值返回的新快照。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Frame {
    pub preedit: Vec<PreeditSegment>,
    pub pinyin_choices: Vec<PinyinChoice>,
    pub candidates: Vec<Candidate>,
    /// `Some` means this event emitted a host commit; `None` preserves the
    /// prepared candidate state for an explicit confirmation path.
    pub commit: Option<String>,
    /// 仅伴随本事件实际上屏的完整表达；不进入 C 帧正文。
    pub confirmed_expression: Option<crate::ConfirmedExpression>,
    /// Usage emitted by this event's host commit, if any.
    pub usage: Option<statistics::UsageDelta>,
    pub has_more: bool,
    /// 按键数已达上限，后续字符被丢弃。
    pub truncated: bool,
    /// 宿主看到为真就在下一个空闲点调 `Engine::persist()`（spec §7.5、§8.3）；
    /// = `Engine::persist_hint()`。
    pub persist_hint: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_frame_is_empty() {
        let frame = Frame::default();
        assert!(frame.preedit.is_empty() && frame.candidates.is_empty());
        assert_eq!(frame.commit, None);
        assert_eq!(frame.usage, None);
        assert!(!frame.has_more && !frame.truncated && !frame.persist_hint);
    }

    #[test]
    fn text_ref_equality() {
        assert_eq!(
            TextRef::Static { word_id: 3 },
            TextRef::Static { word_id: 3 }
        );
        assert_ne!(TextRef::Static { word_id: 3 }, TextRef::Owned("x".into()));
    }
}
