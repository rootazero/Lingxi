//! 输入方案：全拼或某个双拼方案。引擎只通过这里取边。
//!
//! 边界（2026-10-18，Task 1）：本模块只落地 `quanpin` / `xiaohe` 两个内建方案的元数据与身份；
//! `by_name` / `canonical_name` / `protocol_key` 只覆盖这两个值。`ziranma` / `microsoft` / `sogou`
//! 的编译表、编译器、`SchemeFingerprint`、`Custom` 变体与 readings/generation JSON v2
//! 属 2026-10-02 专属计划，不在此实现。
use std::borrow::Cow;

use crate::quanpin;
use crate::shuangpin::{self, xiaohe::XIAOHE};
use crate::spec::{Edge, EdgeOptions};

/// 内建双拼方案（仅元数据 / 身份；本任务只有 `Xiaohe` 有表）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum BuiltinDoublePinyin {
    Xiaohe,
    Ziranma,
    Microsoft,
    Sogou,
}

/// 双拼方案的内部表示。`Custom` 变体留待 2026-10-02 专属计划。
#[derive(Clone, Debug, PartialEq, Eq)]
enum Repr {
    Builtin(BuiltinDoublePinyin),
}

/// 双拼方案句柄：本任务只有 `Builtin(Xiaohe)` 可构造（`builtin` 对其余返回 `None`）。
#[derive(Clone, Debug)]
pub struct DoublePinyinScheme(Repr);

impl DoublePinyinScheme {
    /// 内建方案句柄；本任务只有 `Xiaohe` 有表，其余三值为 `None`。
    pub fn builtin(which: BuiltinDoublePinyin) -> Option<Self> {
        match which {
            BuiltinDoublePinyin::Xiaohe => Some(DoublePinyinScheme(Repr::Builtin(which))),
            _ => None,
        }
    }

    /// 两份句柄是否等价（同一内建方案）。
    pub fn same_behavior(&self, other: &Self) -> bool {
        self.0 == other.0
    }

    /// 协议名（有表才返回 `Some`）；其余内建与 custom 返回 `None`。
    fn canonical_name(&self) -> Option<&'static str> {
        match self.0 {
            Repr::Builtin(BuiltinDoublePinyin::Xiaohe) => Some("xiaohe"),
            Repr::Builtin(_) => None,
        }
    }

    /// 协议标识（传给宿主 / wire 的字符串）。有表的内建返回借用；其余（本任务不可达）为空串。
    fn protocol_key(&self) -> Cow<'static, str> {
        match self.0 {
            Repr::Builtin(BuiltinDoublePinyin::Xiaohe) => Cow::Borrowed("xiaohe"),
            Repr::Builtin(_) => Cow::Borrowed(""),
        }
    }

    fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self.0 {
            Repr::Builtin(BuiltinDoublePinyin::Xiaohe) => {
                shuangpin::edges_at(&XIAOHE, keys, at, options)
            }
            Repr::Builtin(_) => Vec::new(),
        }
    }

    /// 音节 id → 两键（供 bench-learning 等离线工具编码）。有表的内建委托给 `XIAOHE`。
    pub fn encode(&self, id: u16) -> Option<[u8; 2]> {
        match self.0 {
            Repr::Builtin(BuiltinDoublePinyin::Xiaohe) => XIAOHE.encode(id),
            Repr::Builtin(_) => None,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub enum InputScheme {
    #[default]
    QuanPin,
    DoublePinyin(DoublePinyinScheme),
}

impl InputScheme {
    pub fn by_name(name: &str) -> Option<InputScheme> {
        match name {
            "quanpin" => Some(InputScheme::QuanPin),
            "xiaohe" => DoublePinyinScheme::builtin(BuiltinDoublePinyin::Xiaohe)
                .map(InputScheme::DoublePinyin),
            _ => None,
        }
    }

    /// 协议名（有表才返回 `Some`）；本任务只覆盖 `quanpin` / `xiaohe`。
    pub fn canonical_name(&self) -> Option<&'static str> {
        match self {
            InputScheme::QuanPin => Some("quanpin"),
            InputScheme::DoublePinyin(scheme) => scheme.canonical_name(),
        }
    }

    /// 协议标识：传给宿主 / wire 的字符串。有表的内建返回借用。
    pub fn protocol_key(&self) -> Cow<'static, str> {
        match self {
            InputScheme::QuanPin => Cow::Borrowed("quanpin"),
            InputScheme::DoublePinyin(scheme) => scheme.protocol_key(),
        }
    }

    /// 两份方案是否等价（身份）。全拼只等于全拼，双拼按内建身份。
    pub fn same_behavior(&self, other: &Self) -> bool {
        match (self, other) {
            (InputScheme::QuanPin, InputScheme::QuanPin) => true,
            (InputScheme::DoublePinyin(a), InputScheme::DoublePinyin(b)) => a.same_behavior(b),
            _ => false,
        }
    }

    pub fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at, options),
            InputScheme::DoublePinyin(scheme) => scheme.edges_at(keys, at, options),
        }
    }
}

impl PartialEq for InputScheme {
    fn eq(&self, other: &Self) -> bool {
        // 身份比较与 `same_behavior` 同源，不得退回 `canonical_name()` 比较：
        // 否则未来两个 canonical_name 都为 None 的方案会错误相等。
        self.same_behavior(other)
    }
}

impl Eq for InputScheme {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_names() {
        assert_eq!(InputScheme::by_name("quanpin"), Some(InputScheme::QuanPin));
        assert_eq!(
            InputScheme::by_name("xiaohe").and_then(|s| s.canonical_name()),
            Some("xiaohe")
        );
        assert_eq!(InputScheme::by_name("nope"), None);
        assert_eq!(InputScheme::by_name("ziranma"), None);
        assert_eq!(InputScheme::default(), InputScheme::QuanPin);
        assert_eq!(InputScheme::QuanPin.canonical_name(), Some("quanpin"));
    }

    #[test]
    fn metadata_and_identity() {
        let q = InputScheme::by_name("quanpin").unwrap();
        let x = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(q.canonical_name(), Some("quanpin"));
        assert_eq!(q.protocol_key(), "quanpin");
        assert_eq!(x.canonical_name(), Some("xiaohe"));
        assert_eq!(x.protocol_key(), "xiaohe");
        assert_eq!(InputScheme::by_name("ziranma"), None);
        assert_ne!(q, x);
        assert!(q.same_behavior(&q));
        assert!(!q.same_behavior(&x));
    }

    #[test]
    fn partial_eq_matches_identity_not_name() {
        // 两个本任务尚无表的内建方案：canonical_name 都为 None，但身份必须不同。
        // PartialEq 若退回 name 比较，None == None 会错误相等。
        let a = InputScheme::DoublePinyin(DoublePinyinScheme(Repr::Builtin(
            BuiltinDoublePinyin::Ziranma,
        )));
        let b = InputScheme::DoublePinyin(DoublePinyinScheme(Repr::Builtin(
            BuiltinDoublePinyin::Microsoft,
        )));
        assert_eq!(a.canonical_name(), None);
        assert_eq!(b.canonical_name(), None);
        assert_ne!(a, b);
        assert!(!a.same_behavior(&b));
        assert_eq!(a, a.clone());
    }

    #[test]
    fn delegates_edges() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        let plain = EdgeOptions::PLAIN;
        assert_eq!(xiaohe.edges_at(b"hc", 0, &plain).len(), 1);
        assert_eq!(xiaohe.edges_at(b"hc", 0, &plain)[0].len, 2);
        assert_eq!(InputScheme::QuanPin.edges_at(b"hao", 0, &plain).len(), 3);
        let corrected = EdgeOptions {
            correction: true,
            ..plain
        };
        assert!(InputScheme::QuanPin.edges_at(b"hap", 0, &corrected).len() > 2);
    }
}
