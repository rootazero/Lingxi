//! 方案注册元数据（§9.5）：协议名 + 显示名。单一静态表，UI 与 CLI 都从这里读。
//!
//! 边界（2026-10-18，Task 1）：只登记 `quanpin` / `xiaohe` 两个有表的内建方案；
//! `ziranma` / `microsoft` / `sogou` 的编译表属 2026-10-02 专属计划，不在此登记。

/// 内建方案：(协议名, 显示名)。
pub const BUILTIN_NAMES: &[(&str, &str)] = &[("quanpin", "全拼"), ("xiaohe", "小鹤")];
