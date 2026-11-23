# Windows NSH 紧凑偏好设置本机核验

环境：Windows 单屏 RDP，NSH 0.6.0，测试用 `DesktopHost` 加载真实 Rust 引擎和独立词库。使用专用测试配置，不更改正常安装或正常配置。

- 原生 Windows 窗口测试了 640 和 1000 宽度下的浅色、深色，以及下拉关闭和展开。键盘 Tab、Space、Enter、方向键和 Escape，以及鼠标，均可操作数量选择。不以截图代替读屏验证。截图在隔离 worktree 的 `.superpowers/sdd/2026-11-23-nsh-preferences-compact-rows/{light,dark}-{640,1000}{,-open}.png`。
- 原生 UI Automation 树确认两个选择器是 ComboBox，有展开/折叠状态，列表项暴露是否选中，暂停学习暴露 Toggle 状态。初测当前值只出现在单独的文本节点，不在聚焦的 ComboBox 名称或 ValuePattern 中。修复后名称包含当前值（如「每页候选数：8 个」）；提交 5 个后，对应名称更新为「每页候选数：5 个」。键盘和指针无需操作额外控件，界面没有新增重复文案。
- 复验通过 `nsh check nsh/desktop`、完整 Preferences 42 个用例、完整 Workbench 25 个用例，以及一个独立真实 Windows 窗口 UIA 场景。原生检查分别记录 `observer-app-green.log` 和 `observe-uia-green.log`，完整套件见同目录 `uia-preferences.log`、`uia-workbench.log`。修复前回归用例因 ComboBox 的可访问名称没有当前值而失败（`uia-label-red.log`）。
- UIA 是对可访问性协议的验证，不是对 Narrator 实际播报的验收。本轮未更改系统高对比或读屏设置。
