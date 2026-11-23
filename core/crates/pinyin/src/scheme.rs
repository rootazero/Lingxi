//! 输入方案：全拼或某个双拼方案。引擎只通过这里取边。
//!
//! 边界（2026-10-20，阶段 B）：内建双拼覆盖小鹤 / 自然码 / 微软 / 搜狗 / 智能 ABC / 拼音加加 /
//! 紫光共 7 个方案；键位表与通用解码在 [`crate::shuangpin`]，本模块只做方案身份、名字解析与
//! 委托。`SchemeFingerprint`、`Custom` 变体与 readings/generation JSON v2 仍属 2026-10-02
//! 专属计划，不在此实现。
//!
//! 含 `;` 键的方案（微软 / 搜狗 / 紫光）在库内只是**合法键位**：能否真的收到 `;` 按键由宿主
//! 决定，本 crate 不断言端到端可用。
use std::borrow::Cow;

use crate::quanpin;
use crate::shuangpin::{self, abc, jiajia, microsoft, sogou, xiaohe, ziguang, ziranma};
use crate::spec::{Edge, EdgeOptions};
use crate::syllable::syllable;

/// 内建双拼的静态元数据。协议名、显示名与键位表只在这里定义一次。
#[derive(Clone, Copy, Debug)]
pub struct DoublePinyinDescriptor {
    pub name: &'static str,
    pub label: &'static str,
    pub table: &'static shuangpin::Scheme,
}

/// 内建双拼方案。每个值都对应 [`crate::shuangpin::BUILTIN_TABLES`] 里的一张表。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum BuiltinDoublePinyin {
    Xiaohe,
    Ziranma,
    Microsoft,
    Sogou,
    Abc,
    Jiajia,
    Ziguang,
}

impl BuiltinDoublePinyin {
    /// 全部内建方案，顺序与 [`crate::shuangpin::BUILTIN_TABLES`] 一致。
    pub const ALL: [Self; 7] = [
        Self::Xiaohe,
        Self::Ziranma,
        Self::Microsoft,
        Self::Sogou,
        Self::Abc,
        Self::Jiajia,
        Self::Ziguang,
    ];

    /// 该方案的唯一静态元数据；穷尽匹配避免名称、显示名和表发生漂移。
    pub const fn descriptor(self) -> DoublePinyinDescriptor {
        match self {
            Self::Xiaohe => DoublePinyinDescriptor {
                name: "xiaohe",
                label: "小鹤",
                table: &xiaohe::XIAOHE,
            },
            Self::Ziranma => DoublePinyinDescriptor {
                name: "ziranma",
                label: "自然码",
                table: &ziranma::ZIRANMA,
            },
            Self::Microsoft => DoublePinyinDescriptor {
                name: "microsoft",
                label: "微软",
                table: &microsoft::MICROSOFT,
            },
            Self::Sogou => DoublePinyinDescriptor {
                name: "sogou",
                label: "搜狗",
                table: &sogou::SOGOU,
            },
            Self::Abc => DoublePinyinDescriptor {
                name: "abc",
                label: "智能ABC",
                table: &abc::ABC,
            },
            Self::Jiajia => DoublePinyinDescriptor {
                name: "jiajia",
                label: "拼音加加",
                table: &jiajia::JIAJIA,
            },
            Self::Ziguang => DoublePinyinDescriptor {
                name: "ziguang",
                label: "紫光",
                table: &ziguang::ZIGUANG,
            },
        }
    }

    /// 协议名，与 [`crate::shuangpin::BUILTIN_TABLES`] 的注册名一致。
    pub fn canonical_name(self) -> &'static str {
        self.descriptor().name
    }

    /// 协议名 → 内建方案；未知名返回 `None`。
    pub fn from_name(name: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|which| which.canonical_name() == name)
    }

    /// 该方案的键位表。穷尽匹配，不留「表和名字对不上」的运行期分支。
    pub fn table(self) -> &'static shuangpin::Scheme {
        self.descriptor().table
    }
}

/// 双拼方案的内部表示。`Custom` 变体留待 2026-10-02 专属计划。
#[derive(Clone, Debug, PartialEq, Eq)]
enum Repr {
    Builtin(BuiltinDoublePinyin),
}

/// 双拼方案句柄。
#[derive(Clone, Debug)]
pub struct DoublePinyinScheme(Repr);

impl DoublePinyinScheme {
    /// 内建方案句柄。所有内建方案都有表，故恒为 `Some`；返回值类型保留 `Option` 以便将来
    /// 引入需要外部资源的 `Custom` 方案时不破坏调用方。
    pub fn builtin(which: BuiltinDoublePinyin) -> Option<Self> {
        Some(DoublePinyinScheme(Repr::Builtin(which)))
    }

    /// 两份句柄是否等价（同一内建方案）。
    pub fn same_behavior(&self, other: &Self) -> bool {
        self.0 == other.0
    }

    fn table(&self) -> &'static shuangpin::Scheme {
        match self.0 {
            Repr::Builtin(which) => which.table(),
        }
    }

    /// 协议名，即 [`crate::shuangpin::BUILTIN_TABLES`] 的注册名。
    fn canonical_name(&self) -> Option<&'static str> {
        Some(match self.0 {
            Repr::Builtin(which) => which.canonical_name(),
        })
    }

    /// 协议标识（传给宿主 / wire 的字符串）。
    fn protocol_key(&self) -> Cow<'static, str> {
        Cow::Borrowed(self.canonical_name().unwrap_or(""))
    }

    /// 该方案是否用到 `;` 键（宿主需要据此决定是否把分号交给输入法）。
    pub fn uses_semicolon(&self) -> bool {
        self.table().uses_semicolon()
    }

    fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        shuangpin::edges_at(self.table(), keys, at, options)
    }

    /// 音节 id → 两键（供 bench-learning 等离线工具编码）。
    pub fn encode(&self, id: u16) -> Option<[u8; 2]> {
        self.table().encode(id)
    }

    /// 原始按键 → 显示拼音（仅供显示，**不参与上屏**）。完整的一对键解码成标准拼音后
    /// 无空格拼接；末尾落单的键与无法解码的键对一律保留原始字母，不猜测、不伪造。
    fn display_pinyin(&self, keys: &[u8]) -> String {
        display_pinyin(self.table(), keys)
    }
}

/// 显示用的按键解码：顺序消费共享双拼单元。完整键对写标准拼音并保留其尾部分隔符；
/// 独立分隔符、落单键与无法解码的键对原样保留。只影响显示，上屏仍走原始按键。
fn display_pinyin(table: &shuangpin::Scheme, keys: &[u8]) -> String {
    let mut out = String::with_capacity(keys.len() * 2);
    let mut offset = 0;
    while let Some(unit) = shuangpin::unit_at(table, keys, offset) {
        offset += match unit {
            shuangpin::ShuangpinUnit::Pair { id, consumed, .. } => {
                if let Some(text) = syllable(id) {
                    out.push_str(text);
                }
                if consumed == 3 {
                    out.push('\'');
                }
                usize::from(consumed)
            }
            shuangpin::ShuangpinUnit::Separator { raw } => {
                out.push('\'');
                raw.len()
            }
            shuangpin::ShuangpinUnit::Single { raw, .. }
            | shuangpin::ShuangpinUnit::Invalid { raw, .. } => {
                out.push_str(&String::from_utf8_lossy(raw));
                raw.len()
            }
        };
    }
    out
}

#[derive(Clone, Debug, Default)]
pub enum InputScheme {
    #[default]
    QuanPin,
    DoublePinyin(DoublePinyinScheme),
    NineKey,
}

impl InputScheme {
    /// 协议名 → 方案。`quanpin` 与全部内建双拼；未知名返回 `None`（不 panic）。
    pub fn by_name(name: &str) -> Option<InputScheme> {
        if name == "ninekey" {
            return Some(InputScheme::NineKey);
        }
        if name == "quanpin" {
            return Some(InputScheme::QuanPin);
        }
        BuiltinDoublePinyin::from_name(name)
            .and_then(DoublePinyinScheme::builtin)
            .map(InputScheme::DoublePinyin)
    }

    /// 协议名。
    pub fn canonical_name(&self) -> Option<&'static str> {
        match self {
            InputScheme::QuanPin => Some("quanpin"),
            InputScheme::NineKey => Some("ninekey"),
            InputScheme::DoublePinyin(scheme) => scheme.canonical_name(),
        }
    }

    /// 协议标识：传给宿主 / wire 的字符串。有表的内建返回借用。
    pub fn protocol_key(&self) -> Cow<'static, str> {
        match self {
            InputScheme::QuanPin => Cow::Borrowed("quanpin"),
            InputScheme::NineKey => Cow::Borrowed("ninekey"),
            InputScheme::DoublePinyin(scheme) => scheme.protocol_key(),
        }
    }

    /// 两份方案是否等价（身份）。全拼只等于全拼，双拼按内建身份。
    pub fn same_behavior(&self, other: &Self) -> bool {
        match (self, other) {
            (InputScheme::QuanPin, InputScheme::QuanPin)
            | (InputScheme::NineKey, InputScheme::NineKey) => true,
            (InputScheme::DoublePinyin(a), InputScheme::DoublePinyin(b)) => a.same_behavior(b),
            _ => false,
        }
    }

    pub fn edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin => quanpin::edges_at(keys, at, options),
            InputScheme::NineKey => crate::nine_key::edges_at(keys, at, options),
            InputScheme::DoublePinyin(scheme) => scheme.edges_at(keys, at, options),
        }
    }

    /// 双拼零中文候选回退取边；全拼不启用该回退。
    pub fn shuangpin_fallback_edges_at(&self, keys: &[u8], at: usize) -> Vec<Edge> {
        match self {
            InputScheme::QuanPin | InputScheme::NineKey => Vec::new(),
            InputScheme::DoublePinyin(scheme) => {
                shuangpin::fallback_edges_at(scheme.table(), keys, at)
            }
        }
    }

    /// 原始按键 → 显示拼音：只影响显示，上屏仍用原始按键（`Engine::enter` 不读它）。
    /// 全拼原样返回（输入即拼音）；双拼按 [`DoublePinyinScheme::display_pinyin`] 解码。
    pub fn display_pinyin(&self, keys: &[u8]) -> String {
        match self {
            InputScheme::QuanPin | InputScheme::NineKey => {
                String::from_utf8_lossy(keys).into_owned()
            }
            InputScheme::DoublePinyin(scheme) => scheme.display_pinyin(keys),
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
    fn descriptors_match_existing_scheme_accessors() {
        let labels = [
            "小鹤",
            "自然码",
            "微软",
            "搜狗",
            "智能ABC",
            "拼音加加",
            "紫光",
        ];
        for (which, label) in BuiltinDoublePinyin::ALL.into_iter().zip(labels) {
            let descriptor = which.descriptor();
            assert_eq!(descriptor.name, which.canonical_name());
            assert_eq!(descriptor.label, label);
            assert!(core::ptr::eq(descriptor.table, which.table()));
        }
    }

    #[test]
    fn resolves_names() {
        assert_eq!(InputScheme::by_name("quanpin"), Some(InputScheme::QuanPin));
        for which in BuiltinDoublePinyin::ALL {
            let name = which.canonical_name();
            let scheme =
                InputScheme::by_name(name).unwrap_or_else(|| panic!("{name} 未注册到 by_name"));
            assert_eq!(scheme.canonical_name(), Some(name));
            assert_eq!(scheme.protocol_key(), name);
            // 注册名与键位表自带的名字必须一致，否则 host 侧会按错表解码。
            assert_eq!(which.table().name, name);
            assert_eq!(BuiltinDoublePinyin::from_name(name), Some(which));
        }
        assert_eq!(BuiltinDoublePinyin::from_name("quanpin"), None);
        assert_eq!(InputScheme::by_name("nope"), None);
        assert_eq!(InputScheme::by_name(""), None);
        assert_eq!(InputScheme::by_name("Xiaohe"), None); // 名字大小写敏感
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
        assert_ne!(q, x);
        assert!(q.same_behavior(&q));
        assert!(!q.same_behavior(&x));
    }

    #[test]
    fn partial_eq_matches_identity_not_name() {
        // 身份比较必须区分不同方案，且不能因两者共享某个字符串而错误相等。
        let all: Vec<InputScheme> = BuiltinDoublePinyin::ALL
            .iter()
            .map(|which| InputScheme::DoublePinyin(DoublePinyinScheme::builtin(*which).unwrap()))
            .collect();
        for (i, a) in all.iter().enumerate() {
            assert_eq!(a, &a.clone());
            assert!(a.same_behavior(a));
            for b in all.iter().skip(i + 1) {
                assert_ne!(a, b, "{:?} == {:?}", a.canonical_name(), b.canonical_name());
                assert!(!a.same_behavior(b));
            }
        }
    }

    #[test]
    fn only_semicolon_schemes_declare_the_semicolon_key() {
        let semicolon: Vec<&str> = BuiltinDoublePinyin::ALL
            .iter()
            .filter(|which| which.table().uses_semicolon())
            .map(|which| which.canonical_name())
            .collect();
        assert_eq!(semicolon, vec!["microsoft", "sogou", "ziguang"]);
        for which in BuiltinDoublePinyin::ALL {
            let scheme = InputScheme::by_name(which.canonical_name()).unwrap();
            let InputScheme::DoublePinyin(handle) = &scheme else {
                unreachable!()
            };
            assert_eq!(handle.uses_semicolon(), which.table().uses_semicolon());
        }
    }

    #[test]
    fn display_pinyin_decodes_only_complete_pairs() {
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        // 官方小鹤：uu = shu、ru = ru、fa = fa，故 uurufa 显示 shurufa。
        assert_eq!(xiaohe.display_pinyin(b"uurufa"), "shurufa");
        assert_eq!(xiaohe.display_pinyin(b"hcde"), "haode");
        // 奇数末尾保留原字母，不补全。
        assert_eq!(xiaohe.display_pinyin(b"uuruf"), "shuruf");
        assert_eq!(xiaohe.display_pinyin(b"u"), "u");
        // 无法解码的键对保留原始按键，不伪造。
        assert_eq!(xiaohe.display_pinyin(b"uuaq"), "shuaq");
        assert_eq!(xiaohe.display_pinyin(b""), "");
        // 全拼：输入即拼音。
        assert_eq!(InputScheme::QuanPin.display_pinyin(b"shurufa"), "shurufa");
        assert_eq!(InputScheme::QuanPin.display_pinyin(b"ni'hao"), "ni'hao");
    }

    #[test]
    fn display_pinyin_covers_every_builtin_scheme() {
        let cases = [
            ("xiaohe", "hcde", "haode"),
            ("ziranma", "hkde", "haode"),
            ("microsoft", "hkm;", "haoming"),
            ("sogou", "hkm;", "haoming"),
            ("abc", "hkni", "haoni"),
            ("jiajia", "hdni", "haoni"),
            ("ziguang", "hqni", "haoni"),
        ];
        for (name, keys, expected) in cases {
            let scheme = InputScheme::by_name(name).unwrap();
            assert_eq!(scheme.display_pinyin(keys.as_bytes()), expected, "{name}");
        }
        // 未登记 `;` 的方案把分号当普通按键原样显示，不猜测。
        let xiaohe = InputScheme::by_name("xiaohe").unwrap();
        assert_eq!(xiaohe.display_pinyin(b";;"), ";;");
        assert_eq!(xiaohe.display_pinyin(b"h;"), "h;");
        // 登记了 `;` 只是键位合法；非法的 `;;` 仍原样保留。
        let microsoft = InputScheme::by_name("microsoft").unwrap();
        assert_eq!(microsoft.display_pinyin(b";;"), ";;");
        assert_eq!(microsoft.display_pinyin(b"m;"), "ming");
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
