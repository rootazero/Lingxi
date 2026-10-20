//! 方案注册元数据（§9.5）：协议名 + 显示名。单一静态表，UI 与 CLI 都从这里读。
//!
//! 顺序即 UI 展示顺序；前两项（`quanpin` / `xiaohe`）保持历史位置不变，新方案一律追加，
//! 避免已有偏好 / 指纹按索引读到别的方案。表本身的键位与合法键集以
//! [`crate::shuangpin::BUILTIN_TABLES`] 为准，这里只登记名字。
//!
//! 含 `;` 键的方案（微软 / 搜狗 / 紫光）只是可用方案之一：本表不表示宿主已经会送分号。

/// 内建方案：(协议名, 显示名)。
pub const BUILTIN_NAMES: &[(&str, &str)] = &[
    ("quanpin", "全拼"),
    ("xiaohe", "小鹤"),
    ("ziranma", "自然码"),
    ("microsoft", "微软"),
    ("sogou", "搜狗"),
    ("abc", "智能ABC"),
    ("jiajia", "拼音加加"),
    ("ziguang", "紫光"),
];

#[cfg(test)]
mod tests {
    use super::BUILTIN_NAMES;
    use crate::scheme::{BuiltinDoublePinyin, InputScheme};

    #[test]
    fn names_resolve_to_schemes_and_back() {
        // 前两项是历史顺序，不得移动。
        assert_eq!(BUILTIN_NAMES[0].0, "quanpin");
        assert_eq!(BUILTIN_NAMES[1].0, "xiaohe");
        for (name, label) in BUILTIN_NAMES {
            assert!(!label.is_empty(), "{name} 缺显示名");
            let scheme =
                InputScheme::by_name(name).unwrap_or_else(|| panic!("{name} 登记了但没有可用方案"));
            assert_eq!(scheme.canonical_name(), Some(*name));
        }
        // 每个内建双拼都必须出现在注册表里，否则 UI 永远选不到。
        for which in BuiltinDoublePinyin::ALL {
            assert!(
                BUILTIN_NAMES
                    .iter()
                    .any(|(name, _)| *name == which.canonical_name()),
                "{} 未登记到 BUILTIN_NAMES",
                which.canonical_name()
            );
        }
        assert_eq!(BUILTIN_NAMES.len(), 1 + BuiltinDoublePinyin::ALL.len());
    }
}
