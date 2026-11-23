# Windows TSF 紧凑候选窗：本机验证

验证日期：2026-11-23。本轮只验证 Windows x64 本机和独立测试身份，不是发布验收。测试 DLL 关闭 `local-diagnostic`，绘制代码来自 `6a2b0260`；为避免与正常安装冲突，隔离构建只替换 TSF 服务 CLSID，登记另一个测试 profile。

## 构建和真实宿主

- `cargo fmt --manifest-path platform-only/windows/tsf/Cargo.toml -- --check`、`cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked`（18 单元 + 1 COM 集成）及 `cargo build --manifest-path platform-only/windows/tsf/Cargo.toml --locked --release` 均通过。
- 隔离签名 DLL SHA-256 为 `1A93C23F8FA38F5FAD9F06920BC4F2FDAC99A3D9B7C4EA9F5EFDCE27C5072AE3`，临时证书指纹 `16B58E7898C13218E5C999A12872C7EDA41718DE`，注册前核验 Authenticode 状态为 `Valid`。仅追加测试输入法，不改默认覆盖；正常安装未参与注册。
- **记事本与 Edge 本地普通文本框**：通过 Win+Space 切换，证实隔离 DLL 映射到目标进程；`nihao` 内联，所属 `STATIC` 候选窗实际绘制九项。截图证实 Tab 将蓝底从 `1 你好` 移到 `2 你号`，宿主保持焦点；Esc 清掉组合并隐藏候选；Space 和数字 `1` 分别只上屏一次 `你好`，Enter 原样上屏 `nihao`。Edge 合成密码框五个 ASCII 字母和空格原样直通，未见候选。
- **保留失败记录**：Edge 第一次切换没有得到预期候选/上屏（内联 `ni'ha'o`，结果 `你哈o`）；第二次上屏 `你好` 但找不到隔离候选窗；第三次同时满足窗口和上屏证明。不把 DLL 已映射当作输入法当前激活的证据。
- 真实屏幕候选截图为 1005×77，仅裁切候选窗范围：`%TEMP%/lingxi-popup-c494fa26/{Notepad-before.png,Notepad-tab.png,Edge-before.png,Edge-tab.png}`。同目录 `product-account.log`、`product-machine.log` 保留成功和失败。第一次签名命令因 Windows PowerShell 没有 `Cert:` provider 未进入注册，改用 PowerShell 7 签名并提权，账户测试仍使用 Windows PowerShell 的 UI Automation。

## 专用窗口与响应数据

- 专用 Win32 前台测试窗口以 96 DPI 呈现九项含长词的合成快照，另用 160 像素宽工作区重排后切换高亮；验证前台身份未变，1×1 无效工作区报错并隐藏，之后关闭/重开正常。复验锚在真实主屏右下时窗口向上翻转并钳到右边，实移光标到候选上未夺焦；切换到专用第二窗后重绘会隐藏，回到原窗可重开。测试用例和原始输出在隔离 worktree 的 `.superpowers/sdd/2026-11-23-windows-tsf-candidate-popup/{native-fixture.rs,native-fixture.log,native-fixture-edge.log}`。
- 已预热的测试窗口直接从 `CandidatePopup::present` 调用前测至同步 `UpdateWindow` 返回，初测 100 个样本，P50/P95/P99 为 **2.154 / 6.067 / 7.273 ms**；贴边复验另 100 样本为 **2.164 / 6.152 / 6.534 ms**。没有测按键回调或从按键到帧首次可见，不与 `5 ms` / `20 ms` 验收线比较。
- 专用窗口另外用真实 `ITfThreadMgr` 注册 `ITfUIElementSink`：拒绝 `BeginUIElement` 时未呈现；先允许并呈现，再在 `UpdateUIElement` 中调用 `Show(false)` 时即隐藏、没有重开，两轮分别收到一次 `EndUIElement`。夹具需在允许分支显式写回 `TRUE`；保留首次未明确允许而返回 `E_NOTIMPL` 的记录。原始记录同上目录的 `native-sink-final.log` 和 `native-sink-explicit-allow.log`。
- 尚未完成：实测暗色/高对比/读屏与副屏、原生窗口跨屏切 DPI、真实宿主已显示候选时的 Alt+Tab 及 Win+Space 切走再切回，以及各 100 份按键进入/返回和输入到画面首次可见的端到端样本。纯布局测试覆盖 96/144/192 DPI、负坐标、翻转/钳位和窄区序号保留，不替代实机验收。

## 清理

发起账户原输入法列表和默认覆盖对比一致；测试用户 TIP、机器 COM/CTF TIP 及精确临时根信任均已消失。已有记事本进程仍映射测试 DLL，未关闭其中其他标签或重启机器；只将隔离 `C:/Program Files/Lingxi Candidate QA c494fa26/product-signed.dll` 和其目录登记为下次 Windows 重启时删除，已回读两条记录。签名证书文件已从该目录移除。清理日志：`%TEMP%/lingxi-popup-c494fa26/cleanup-elevated-retry.log`。正常安装目录 `C:/Program Files/lingxi/tsf` 未写入。
