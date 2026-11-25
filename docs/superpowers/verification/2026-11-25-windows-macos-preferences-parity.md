# Windows / macOS 设置对齐：验收记录

本记录区分 **源码及自动化验证** 与 **已安装产品的原生实测**。逐行范围见[设置对照矩阵](2026-11-25-windows-macos-preferences-matrix.md)。以下结果不代表视觉或功能已达到 1:1。

| 范围 | 已验证 | 未验证 / 平台差异 |
| --- | --- | --- |
| macOS 参考 | macOS 27.2.1 上正在运行的 `LingxiHost`（已装应用 0.1.0 build 1、ad-hoc）。通过系统输入菜单打开真实偏好设置；Accessibility 实测窗口 820×632（含系统标题栏）、左右滚动区 200×600 与 619×600；可逐个选择十个分类，顺序与矩阵一致。 | 已装应用未能追溯到源码对照提交；当时为浅色。SSH 捕获进程的屏幕录制预检返回 `false`，窗口截图失败；没有调整权限，也没有以 Windows 图或源码模拟替代。未做 VoiceOver 验收。 |
| NSH 桌面 | `nsh check` 和真实 Windows 原生十页导航/方案切换冒烟通过。此前专项实测默认/最小客户区分别为 820×600 / 780×540，单独验证过 Explorer 文件揭示与目录打开。Windows 宿主全量 340 通过、1 忽略；最新持久化代次专项通过。 | 尚无最终候选包在全部 DPI、主题、尺寸组合中的逐页截图和读屏结果。系统权限入口和原生标题栏保留各自平台行为。语音仅验证本地语音状态机和显式按钮；未打开实体麦克风，未宣称 Fn/Globe、全局按住录音或云端语音等效。 |
| Windows TSF | 离线快照独立测试 4 通过。TIP 27 个单测及真实 TSF 安全模式 COM 生命周期 1 项通过。覆盖工作台持久化后发布、配置与资源采用时点、撤销隔离、七种双拼原码回车、分页选词、候选框 150% 缩放几何与拼音标题、扩展资源接入 Core、私有词库摘要匹配。 | 安全模式 COM 测试不是外部应用中文上屏。尚无新候选 DLL 在 Notepad 和 Edge 的实际加载和合成输入回执，无实体键盘/读屏验收；按键处理与首次可见 L1 的 P50/P95/P99 尚未采集，不宣称达到预算。TSF 不使用云、语音、历史、学习、剪贴板或目标上下文。 |

## 工作树证据

实现提交：`82481913`。150% 布局专项：`2e910d5c`。验收日志在 `.superpowers/sdd/2026-11-25-windows-macos-preferences-parity/` 下：`resume-macos-ax.log`、`resume-nsh-smoke.log`、`task9-host-all-v2.log`、`task9-durable-latest.log`、`task7-snapshot-final.log`、`resume-tsf-final.log`、`resume-tsf-payload.log`。

## 本机 QA 包

`%TEMP%/lingxi-local-qa-preferences-2e910d5c/lingxi-local-qa-setup.exe` SHA-256 `4E54C876A342F2D48C0CCE8777A0B07A0BAB55AE7C16DFCE0F8B447CEC4FB6E3`。外层、TIP DLL 和注册助手均使用同一临时签名证书 `93789742B69418CB525E9A754A2B0FDCEB52AA2F`（至 `2026-11-27T09:21:06Z`）；独立解包确认内嵌桌面、DLL 和注册助手与暂存文件哈希一致。`resume-desktop-package.log`、`resume-local-qa.log` 均为 `EXIT=0`。证书未导入信任库，未保留私钥，未启动安装。此包不具备公开信任签名。

## 未关闭的验收门槛

- Windows：只有得到对此证书及既有全用户安装范围的明确授权，才可临时导入当前用户信任、运行安装及验证 Notepad/Edge。期间不改系统默认输入法，不将 QA 签名当正式签名。
- macOS：需可捕获窗口的授权会话，提供可回溯版本的真实参考截图，补齐主题、尺寸、比例、键盘和读屏对照。此轮只完成实机 Accessibility 布局和导航取证。
