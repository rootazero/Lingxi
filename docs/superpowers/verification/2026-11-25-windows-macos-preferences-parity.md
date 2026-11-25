# Windows / macOS 设置对齐：验收记录

本记录区分 **源码及自动化验证** 与 **已安装产品的原生实测**。逐行范围见[设置对照矩阵](2026-11-25-windows-macos-preferences-matrix.md)。以下结果不代表视觉或功能已达到 1:1。

| 范围 | 已验证 | 未验证 / 平台差异 |
| --- | --- | --- |
| macOS 参考 | macOS 27.2.1 上正在运行的 `LingxiHost`（已装应用 0.1.0 build 1、ad-hoc）。通过系统输入菜单打开真实偏好设置；Accessibility 实测窗口 820×632（含系统标题栏）、左右滚动区 200×600 与 619×600；可逐个选择十个分类，顺序与矩阵一致。 | 已装应用未能追溯到源码对照提交；当时为浅色。SSH 捕获进程的屏幕录制预检返回 `false`，窗口截图失败；没有调整权限，也没有以 Windows 图或源码模拟替代。未做 VoiceOver 验收。 |
| NSH 桌面 | `nsh check` 和真实 Windows 原生十页导航/方案切换冒烟通过。此前专项实测默认/最小客户区分别为 820×600 / 780×540，单独验证过 Explorer 文件揭示与目录打开。Windows 宿主全量 340 通过、1 忽略；最新持久化代次专项通过。 | 尚无最终候选包在全部 DPI、主题、尺寸组合中的逐页截图和读屏结果。系统权限入口和原生标题栏保留各自平台行为。语音仅验证本地语音状态机和显式按钮；未打开实体麦克风，未宣称 Fn/Globe、全局按住录音或云端语音等效。 |
| Windows TSF | 离线快照独立测试 4 通过。TIP 27 个单测及真实 TSF 安全模式 COM 生命周期 1 项通过。已安装的新 DLL 在独立 Notepad 和 Edge 测试窗口实际映射；全拼 `nihao` 显示本进程的灵犀候选框，空格精确上屏 `你好`。Edge 合成密码框直接收到五个 ASCII 字母和一个空格，未出现候选。 | 外部应用冒烟不覆盖逐项设置、实体键盘或读屏。另测了合成按键到首次可见 L1；未采集 TIP 按键处理本身的百分位。TSF 不使用云、语音、历史、学习、剪贴板或目标上下文。 |

## 工作树证据

实现提交：`82481913`。150% 布局专项：`2e910d5c`。验收日志在 `.superpowers/sdd/2026-11-25-windows-macos-preferences-parity/` 下：`resume-macos-ax.log`、`resume-nsh-smoke.log`、`task9-host-all-v2.log`、`task9-durable-latest.log`、`task7-snapshot-final.log`、`resume-tsf-final.log`、`resume-tsf-payload.log`。

## 本机 QA 包

`%TEMP%/lingxi-local-qa-preferences-2e910d5c/lingxi-local-qa-setup.exe` SHA-256 `4E54C876A342F2D48C0CCE8777A0B07A0BAB55AE7C16DFCE0F8B447CEC4FB6E3`。外层、TIP DLL 和注册助手均使用同一临时签名证书 `93789742B69418CB525E9A754A2B0FDCEB52AA2F`（至 `2026-11-27T09:21:06Z`）；独立解包确认内嵌桌面、DLL 和注册助手与暂存文件哈希一致。`resume-desktop-package.log`、`resume-local-qa.log` 均为 `EXIT=0`。未保留私钥。此包不具备公开信任签名。

## 已安装 Windows 实测

- 本机全用户更新退出 `0`，安装器 `verify`、`activate-tsf`、`commit` 均为 `0`。注册版本 `c9c39ef8439f45239f8561e5c38a22df`，安装后的桌面、TIP DLL 和注册助手均匹配构建哈希。安装退出后已移除精确指纹的临时用户根；当前用户和机器根均无该证书。输入法列表和默认覆盖未变，无需重启。收据：`%TEMP%/lingxi-local-qa-preferences-2e910d5c/authorized-install-receipt-v3.log`、`setup-authorized.log`。
- 打开已安装桌面，发布版本 `1`、代次 `1`、全拼、每页 8 个候选。独立 Notepad（PID 2592）和 Edge（PID 8796）均映射该新 DLL。系统输入法切换后核对到字面预编辑 `nihao`、所属测试窗口的不激活候选框与空格上屏 `你好`。Edge 第一次试验实际是另一个输入法的预编辑，第二次切到灵犀才通过；没有把 DLL 映射单独当作当前输入法凭证。收据 `native-parity-apps-v2.log`，同目录 `Notepad-candidate.png`、`Edge-candidate.png`，两幅候选框均为 696×142 物理像素。Edge 密码目标保留原始输入，无候选框。另一轮从普通文本框的活动组合切换到已由 UIA 确认为只读的文本框，旧候选关闭；继续输入时只读值不变，也没有新候选（`native-parity-focus.log`）。

- 在隔离的 `%APPDATA%` 中，已安装的设置窗口实际保存竖排与显示拼音，快照由代次 1 增至 3；UI Automation 操作会切走 Edge 焦点，所以此轮只证明设置保存和快照发布。另一次让同一个 Edge 测试窗口保持前台、不切换输入法，并原子替换隔离快照（代次 1→2）。已安装的 TIP 在下一次组合将候选框从 696×142 转为 126×572，截图含 `nihao` 拼音栏；回车只提交原始 `nihao`。两轮证据分别记录在 `native-parity-refresh.log` 和 `native-parity-refresh-v3.log`，截图为 `Edge-refresh-vertical.png`；未改真实用户设置。另一次保持同一 Edge 进程前台，使用隔离快照从全拼切换到小鹤双拼、每页 5 项、竖排并显示拼音。下一轮 `nihc` 的回车精确提交 `nihc`，空格精确上屏 `你好`；候选框为 126×377。收据 `native-parity-shuangpin.log`，截图 `Edge-xiaohe-vertical.png`。此项不代表其他双拼方案或所有设置和资源的热刷新均得到实机验证。

- 在另一个隔离根中，保持 Edge 及其普通文本框前台。已打开组合后模拟撤销已加载的扩展词库（快照代次 1→2），当前组合仍可用回车精确提交原码 `nihao`；下一轮 `nihao` 加空格直接通过，无候选框。仍是同一个已安装 DLL。复测中切出再切回灵犀后，同一 Edge 进程（PID 12252）使用代次 2 的仅基础词库配置，恢复候选与空格精确上屏 `你好`。收据：`native-parity-revocation.log`、`native-parity-reactivation.log`。此测试不代替真实桌面词库操作，也不验证新扩展资源的内容。
- 已安装 Windows 设置窗口在 192 DPI（200%）通过 UI Automation 逐个调用十个分类按钮，每页标题均可读取。收据：`installed-preferences-uia.log`。这是辅助功能树取证，不是 Narrator 读屏测验。Windows 原生开发宿主还通过了紧凑行的键盘及指针操作测试（`final-native-keyboard.log`）。明暗主题在 780×540 和 820×600 的测试只通过了无头夹具（`final-fixture-theme.log`）；该夹具需要模拟宿主处理器，NSH 不支持用原生目标运行该用例，故不计作实拍证据。

## 首次候选可见延迟

在本机已安装候选 DLL 上，从合成 `N` 按键注入开始，到前台测试窗口所属的不激活候选 HWND 首次被轮询为可见。每个应用预热 4 次、计入 60 次，每次核对预编辑 `n` 并按 Esc 清空。该指标不等于实体键盘到实际屏幕像素延迟，也不单独衡量 TIP 按键处理耗时。

| 应用 | 样本 | P50 (ms) | P95 (ms) | P99 (ms) |
| --- | ---: | ---: | ---: | ---: |
| Notepad | 60 | 6.80 | 9.23 | 10.21 |
| Edge | 60 | 5.55 | 7.14 | 7.59 |

两组样本的首次候选可见 P95 都低于 20 ms；不外推至其他键盘、应用或 DPI，也不据此判定 5 ms 的按键处理指标。收据：`native-parity-latency-v2.log`、`Notepad-visible-l1-ms.txt`、`Edge-visible-l1-ms.txt`。

## 未关闭的验收门槛

- Windows：尚需真实应用逐项离线资源和设置覆盖，以及主题/DPI 组合、实体键盘、读屏与 TIP 按键处理百分位。当前包是本机 QA 包，不是公开发行包。
- macOS：需可捕获窗口的授权会话，提供可回溯版本的真实参考截图，补齐主题、尺寸、比例、键盘和读屏对照。此轮只完成实机 Accessibility 布局和导航取证。
