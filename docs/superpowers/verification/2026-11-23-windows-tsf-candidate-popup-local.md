# Windows TSF 紧凑候选窗：本机验证

验证日期：2026-11-23。本轮只验证 Windows x64 本机和独立测试身份，不是发布验收。初测绘制代码来自 `6a2b0260`；为避免与正常安装冲突，隔离签名版本使用单独的 TSF 服务 CLSID 和 profile，关闭 `local-diagnostic`。后续复验纳入 `5f593aed` 的窄屏修复，计时探针只存在于独立临时源码中。

## 构建和真实宿主

- `cargo fmt --manifest-path platform-only/windows/tsf/Cargo.toml -- --check`、`cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked`（18 单元 + 1 COM 集成）及 `cargo build --manifest-path platform-only/windows/tsf/Cargo.toml --locked --release` 均通过。
- 隔离签名 DLL SHA-256 为 `1A93C23F8FA38F5FAD9F06920BC4F2FDAC99A3D9B7C4EA9F5EFDCE27C5072AE3`，临时证书指纹 `16B58E7898C13218E5C999A12872C7EDA41718DE`，注册前核验 Authenticode 状态为 `Valid`。仅追加测试输入法，不改默认覆盖；正常安装未参与注册。
- **记事本与 Edge 本地普通文本框**：通过 Win+Space 切换，证实隔离 DLL 映射到目标进程；`nihao` 内联，所属 `STATIC` 候选窗实际绘制九项。截图证实 Tab 将蓝底从 `1 你好` 移到 `2 你号`，宿主保持焦点；Esc 清掉组合并隐藏候选；Space 和数字 `1` 分别只上屏一次 `你好`，Enter 原样上屏 `nihao`。Edge 合成密码框五个 ASCII 字母和空格原样直通，未见候选。
- **保留失败记录**：Edge 第一次切换没有得到预期候选/上屏（内联 `ni'ha'o`，结果 `你哈o`）；第二次上屏 `你好` 但找不到隔离候选窗；第三次同时满足窗口和上屏证明。不把 DLL 已映射当作输入法当前激活的证据。
- 真实屏幕候选截图为 1005×77，仅裁切候选窗范围：`%TEMP%/lingxi-popup-c494fa26/{Notepad-before.png,Notepad-tab.png,Edge-before.png,Edge-tab.png}`。同目录 `product-account.log`、`product-machine.log` 保留成功和失败。第一次签名命令因 Windows PowerShell 没有 `Cert:` provider 未进入注册，改用 PowerShell 7 签名并提权，账户测试仍使用 Windows PowerShell 的 UI Automation。

## 专用窗口与响应数据

- 专用 Win32 前台测试窗口以 96 DPI 呈现九项含长词的合成快照，另用 160 像素宽工作区重排后切换高亮；验证前台身份未变；旧版在 1×1 工作区报错并隐藏。`5f593aed` 将无可用布局改为仅隐藏、不中断组合，新增回归测试覆盖测量返回和长词换行。夹具中关闭/重开正常。复验锚在真实主屏右下时窗口向上翻转并钳到右边，实移光标到候选上未夺焦；切换到专用第二窗后重绘会隐藏，回到原窗可重开。测试用例和原始输出在隔离 worktree 的 `.superpowers/sdd/2026-11-23-windows-tsf-candidate-popup/{native-fixture.rs,native-fixture.log,native-fixture-edge.log}`。
- 已预热的测试窗口直接从 `CandidatePopup::present` 调用前测至同步 `UpdateWindow` 返回，初测 100 个样本，P50/P95/P99 为 **2.154 / 6.067 / 7.273 ms**；贴边复验另 100 样本为 **2.164 / 6.152 / 6.534 ms**。没有测按键回调或从按键到帧首次可见，不与 `5 ms` / `20 ms` 验收线比较。
- 专用窗口另外用真实 `ITfThreadMgr` 注册 `ITfUIElementSink`：拒绝 `BeginUIElement` 时未呈现；先允许并呈现，再在 `UpdateUIElement` 中调用 `Show(false)` 时即隐藏、没有重开，两轮分别收到一次 `EndUIElement`。夹具需在允许分支显式写回 `TRUE`；保留首次未明确允许而返回 `E_NOTIMPL` 的记录。原始记录同上目录的 `native-sink-final.log` 和 `native-sink-explicit-allow.log`。
## 修复后复验与性能门槛

- 独立实现审查发现无可用布局会结束组合、窄区可能将词压到不可读；两条新增回归先失败，`5f593aed` 修复后通过，独立复审确认无阻塞代码问题。最终 Rust 单元 20 项、COM 集成 1 项、常规 release 构建、`nsh check nsh/desktop` 和 NSH 全套 175 项测试通过。
- **Edge 实际焦点**：候选已经可见后，Alt+Tab 离开即隐藏，回来不会重放旧候选；Win+Space 切走候选即隐藏，宿主保持焦点，切回后新按键可重新出候选。另复验 Space、数字 `1` 精确一次、Enter 原样和合成密码框直通。
- 在本机 RDP 单屏会话的 Edge 本地合成普通文本框，每轮从空字段注入首键 `n`，候选出现后 Esc 复位。快速屏幕探针只扫描由隔离宿主拥有的候选窗、发现足量高亮像素即停止；测量包含桌面屏幕采集/轮询开销，不能视为物理显示器光学延迟。回调独立量 `OnKeyDown` 函数进入到返回，记录写入在样本外；未取得可配对的 `OnTestKeyDown` 样本。

| 端点 | 样本 | P50 / P95 / P99（ms） | 结论 |
| --- | ---: | ---: | --- |
| 当前 `OnKeyDown` 进入 → 返回 | 100 | 8.684 / 11.850 / 13.165 | 不通过 P95 ≤ 5 ms |
| 当前首键注入 → 屏幕采到候选 | 100 | 58.125 / 59.783 / 60.184 | 未达到 P95 ≤ 20 ms |
| 基线 `414108ed` 首键注入 → 屏幕采到旧候选 | 100 | 48.783 / 56.919 / 65.288 | 同一会话下也超过 20 ms；旧窗用文字像素判据、新窗用高亮像素判据，不据此归因差值 |

- 全窗像素扫描初测三轮的当前 P95 在 117.457–118.358 ms；缩短扫描耗时后仍未通过，未以绘制夹具或全窗扫描值替代上表。快速探针的原始数据：`%TEMP%/lingxi-popup-88ca6ef0fast/{visible-ms.csv,callback.csv,product-account.log}`，基线：`%TEMP%/lingxi-popup-88ca6ef0basefast/visible-ms.csv`。复验未取得可比较的基线回调序列。
- **仍未通过验收**：除了上述延迟门槛，尚无 TSF 实机深色、高对比、读屏及跨屏 DPI 结论。当前会话只有一个 RDP 显示设备；纯布局用例覆盖 96/144/192 DPI、负坐标、翻转/钳位和窄区序号保留，不代替跨屏验证。空闲期间收到 DPI 变更时，旧候选会先隐藏，需等下一次按键或 TSF 布局通知重新呈现。

## 首键分段复测

在同一台单屏 RDP 会话和 Edge 合成字段，用同一套探针同时记录旧窗和新窗的回调。每轮 100 次 `OnKeyDown`、200 次 `Candidates::show`。前一次基线因失焦未采得数据，重试的 100 次通过逐次前台、无旧窗和出现所属候选窗检查，但在结束时未通过空文本检查；这轮用于定位回调差异，不作为通过验收的基线。百分位按各段独立计算，不相加。

| 版本 | `OnKeyDown` P50 / P95 / P99（ms） | 引擎计划 P95（ms） | `Candidates::show` P95（ms） | 首键至屏幕采到候选 P95（ms） |
| --- | ---: | ---: | ---: | ---: |
| 基线 `414108ed` | 4.050 / 5.798 / 7.406 | 1.673 | 1.340 | 51.728 |
| 当前 `5f593aed` | 8.601 / 11.230 / 12.621 | 1.679 | 5.157 | 56.360 |
| 当前，仅试验将同步 `UpdateWindow` 留给消息循环 | 5.639 / 7.118 / 8.596 | 1.977 | 2.709 | 53.064 |

引擎计划分布接近；新增开销集中在候选呈现。当前 100 个首键均在写会话和后续布局刷新各呈现一次，两个阶段都承担呈现成本。只去掉同步绘制能降低回调时间，但仍超过 5 ms，屏幕采集也未达到 20 ms；该试验的 Alt+Tab 返回和合成密码焦点检查没有通过，未将变体纳入产品。基线和新窗屏幕探针仍以各自的像素特征识别窗口，不能把屏幕采集差值全部归因于代码。

另试验仅在候选内容、选中态、锚点、工作区及 DPI 完全一致时复用已显示帧。首次未能确保 Edge 的测试焦点及空字段，重试仍未在隔离字段复现内联组合，未得到有效延迟样本；不将此视为优化效果或产品回归，未合入。

分段原始记录：`%TEMP%/lingxi-popup-phase-{current,baseline2,queued}/{callback.csv,visible-ms.csv,product-account.log}`；复用试验保留 `phase-reuse` 和 `phase-reuse2` 的 `product-account.log`。探针和汇总日志位于 `.superpowers/sdd/2026-11-23-windows-tsf-candidate-popup/`。本轮未改变产品代码、系统主题或读屏设置。

## 清理

发起账户原输入法列表和默认覆盖对比一致；测试用户 TIP、机器 COM/CTF TIP 及精确临时根信任均已消失。已有记事本进程仍映射测试 DLL，未关闭其中其他标签或重启机器；只将隔离 `C:/Program Files/Lingxi Candidate QA c494fa26/product-signed.dll` 和其目录登记为下次 Windows 重启时删除，已回读两条记录。签名证书文件已从该目录移除。清理日志：`%TEMP%/lingxi-popup-c494fa26/cleanup-elevated-retry.log`。复验各轮也移除了测试注册及精确临时信任；Edge 最终计时轮文件已移除，早期三轮被宿主保留的隔离 DLL 及其目录已单独排队重启清理（`.superpowers/sdd/2026-11-23-windows-tsf-candidate-popup/latency-qa-cleanup.log`）。分段复测各轮没有保留测试注册或信任，六个临时安装目录均已移除（同目录 `phase-*-host.log` 和 `phase-cleanup.log`）。正常安装目录 `C:/Program Files/lingxi/tsf` 未写入，复验前后 DLL SHA-256 一致。
