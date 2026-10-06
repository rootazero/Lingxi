//! 输入方案：全拼或某个双拼方案。引擎只通过这里取边。
use crate::quanpin;
use crate::shuangpin::{self, Scheme, xiaohe::XIAOHE};
use crate::spec::{Edge, EdgeOptions};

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

    pub fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at, options),
            InputScheme::ShuangPin(scheme) => shuangpin::edges_at(scheme, keys, at, options),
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
