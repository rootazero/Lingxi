# iOS 输入模式和应用设置呈现契约

**2026-11-11 修订**：补充设置对齐计划 Task 7/8；以现有输入 v2 spec 和 UIKit adapter 为边界。

- 灵犀的 `.switchToLatin` 是实际中/英切换：先经 session 结清当前 raw，再切换自身 language 并重置字母层/大小写/held shift；不是系统输入法切换。设置行和帮助文案必须明确指向键盘上的“中/英”键，不能称 Globe 等价。
- `.globe` 保持 UIKit 系统输入模式操作，Shift 保持触屏大小写与锁定语义。macOS `inputModeSwitchKey` 值继续无损跨平台保存，但 iOS 尚未验证硬件事件能交付扩展，不声称已消费或被 Apple 全面禁止；不提供无实际消费者的可选控件。真机硬件交付试验是独立验收，不以注入测试冒充。
- `inputSettingsApply` 的现有 owner 只重新加载磁盘当前配置，不再次提交缓存快照。按钮及说明必须说“重新读取设置”，说明控件变更已保存且键盘下次激活读取。不能声称重复写入。
- 验证先行：实际 UIKit 标签/按钮文案无 Globe 等价或快照重写声明；触屏中/英往返和组合结清、Globe不编辑文本、Shift不切语言；其他字段事务保存保留 `inputModeSwitchKey`，重新读取动作不推进磁盘 revision。不新增事件监听器、引擎、配置字段或 UI 框架。
