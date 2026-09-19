//! 输入方案：全拼或某个双拼方案。引擎只通过这里取边。
use crate::quanpin;
use crate::shuangpin::{self, Scheme, xiaohe::XIAOHE};
use crate::spec::Edge;

#[derive(Clone, Copy, Debug, Default)]
pub enum InputScheme {
    #[default]
    QuanPin,
    ShuangPin(&'static Scheme),
}

impl InputScheme {
    pub fn by_name(name: &str) -> Option<InputScheme> {
        match name {
            "quanpin" => Some(InputScheme::QuanPin),
            "xiaohe" => Some(InputScheme::ShuangPin(&XIAOHE)),
            _ => None,
        }
    }

    pub fn name(&self) -> &'static str {
        match self {
            InputScheme::QuanPin => "quanpin",
            InputScheme::ShuangPin(scheme) => scheme.name,
        }
    }

    pub fn edges_at(&self, keys: &[u8], at: usize) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at),
            InputScheme::ShuangPin(scheme) => shuangpin::edges_at(scheme, keys, at),
        }
    }

    /// 无法解释的按键要占多少个键：全拼一个，双拼一对（末尾只剩一个则一个）。
    pub fn placeholder_len(&self, keys: &[u8], at: usize) -> usize {
        let remaining = keys.len().saturating_sub(at);
        match self {
            InputScheme::QuanPin => 1,
            InputScheme::ShuangPin(_) => remaining.clamp(1, 2),
        }
    }
}

impl PartialEq for InputScheme {
    fn eq(&self, other: &Self) -> bool {
        self.name() == other.name()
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
            InputScheme::by_name("xiaohe").map(|s| s.name()),
            Some("xiaohe")
        );
        assert_eq!(InputScheme::by_name("nope"), None);
        assert_eq!(InputScheme::default(), InputScheme::QuanPin);
        assert_eq!(InputScheme::QuanPin.name(), "quanpin");
    }

    #[test]
    fn delegates_edges() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(xiaohe.edges_at(b"hc", 0).len(), 1);
        assert_eq!(xiaohe.edges_at(b"hc", 0)[0].len, 2);
        assert_eq!(InputScheme::QuanPin.edges_at(b"hao", 0).len(), 3);
    }

    #[test]
    fn placeholder_lengths() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(InputScheme::QuanPin.placeholder_len(b"iu", 0), 1);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 0), 2);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 2), 1);
        assert_eq!(xiaohe.placeholder_len(b"iqx", 3), 1);
    }
}
