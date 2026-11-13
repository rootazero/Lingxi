# Windows NSH 与 macOS 功能及设置 UI 对齐：第一批设计

- 日期：2026-11-14
- 状态：下一会话实施提案；本轮仅规划，未改产品代码。
- 基线：本地 `main` 已快进合并 `b165d3d44bf2c5b8cc046e90e8a283927b40e80a`。
- 关联：[实施计划](../plans/2026-11-14-nsh-macos-settings-parity.md)、[启动 prompt](../plans/2026-11-14-nsh-macos-settings-parity-session-prompt.md)。
- 上游：`AGENTS.md`、`CLAUDE.md`、`docs/architecture/platform-boundary.md`、`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`。

## 1. 目标与选择

继续 Windows NSH 桌面工作，以 macOS 的功能语义、设置分类和反馈方式为参照。第一批交付五类可用设置导航，并补齐“主动选词调频次数”的真实引擎链路；保留当前 L1 工作台和候选交互。这里的对齐不是修改 macOS，也不意味着 Windows 已成为系统输入法。

考虑过三个范围：一次移植 macOS 全部设置、仅整理设置外观、分类 UI 加一项完整的 L1 功能。本提案选择第三项。完整移植会同时引入系统输入法、平台输入状态、词库资源、AI/语音与隐私授权等多个子系统；纯外观整理无法验证新增设置与运行时是否一致。分批推进的代价是两端在一段时间内仍有明确功能差距，之后每批都必须补充能力证据和测试。

## 2. 当前事实与差距

以下 macOS 事实来自源码核对，不是本机运行 macOS UI 的验证结果。`PreferencesCategories.swift` 的目录注释存在历史内容，具体可用性须同时看窗口控制器、配置和运行路径，不能只读 item catalogue。

| 能力 | macOS 事实源 | Windows NSH 当前状态 | 本批决定 |
| --- | --- | --- | --- |
| 设置分类 | `apple/macos/Sources/InputController/PreferencesCategories.swift` 定义通用、候选窗口、中文输入、模糊音、云服务、语音输入、词库、统计、高级、关于 | `nsh/desktop/Preferences.tsx` 是单个长滚动页 | 仅提供五个有真实内容的分类，按 macOS 相对顺序排列 |
| L1 基础设置 | `LingxiConfiguration.swift`、`PreferencesWindowController.swift` | 已有八套方案、简拼、11 条模糊音、每页 5–8 个、学习暂停 | 全部保留，按分类迁移，不重写引擎逻辑 |
| 主动选词调频次数 | `LingxiConfiguration.selectionThresholdOptions = [1, 2, 3, 4]`，默认 1；窗口有“主动选词调频次数”控件 | `DesktopConfig` 没有字段；`FfiHost` 未接阈值 setter，事件使用旧 `lx_host_process` | 接现有阈值及 intent ABI，配置、应用、回读、重启均可验证 |
| 主动/被动确认 | `apple/macos/Sources/HostSupport/SelectionIntent.swift` 与 `InputController.swift` 的 `process` 管线 | 数字和点击可选词，但未把主动意图传入引擎 | 数字/点击为 explicit；普通 Space 为 passive；有效导航后的 Space 为 explicit |
| 候选显示 | macOS 有拼音显示；主题/布局能力须看实际平台实现 | 已有横/竖排、宽度 280–800、拼音显示和浅/深色语义 | 保留 Windows 已有能力，不为追求表面一致删功能 |
| 英文/Emoji 候选 | macOS 有配置及真实运行路径 | `ffi_host.rs` 的资源路径为空，两项 enabled 为 0 | 后续独立批次：先确定共享资源装载和创建/重建策略，本批不加开关 |
| 中英文/标点/快捷键 | macOS 有平台按键归一化和标点配置 | Windows 目前是工作台按键事件，不是 TSF 宿主 | 后续独立设计；本批不移植 Shift/Caps Lock、标点状态机 |
| 词库 | macOS 已有管理路径，不能沿用旧“导入不可用”注释作结论 | 只读展示路径、词条/键数、模型/学习器、方案 | 本批集中到词库页，保留真实只读性质 |
| 学习统计、清理和词库管理 | macOS 有对应入口与运行路径，实施前还需逐项审计 | Windows 尚无这些 UI/native 操作 | 后续独立批次，不添加占位动作 |
| AI/L2/L3/L4、语音、剪贴板 | macOS 有平台适配和独立隐私/授权边界 | 未接 Windows 产品运行路径 | 后续另立 spec，不添加配置即代表可用的假入口 |
| 高级/关于 | macOS 有文件操作和版本信息 | 尚无对应的完整 native 操作/产品元数据页 | 本批不创建空页，不把 contractVersion 当产品版本 |

后续顺序建议：完成本批 → 英文/Emoji 资源与运行行为 → 中文输入模式/标点/平台键语义 → 词库及学习管理 → 另行决定 TSF 和 AI/语音范围。这个顺序是路线建议，不是本计划的实施授权。

## 3. 设置 UI 行为

五个分类使用稳定 ID：`general`（通用）、`candidateWindow`（候选窗口）、`chineseInput`（中文输入）、`fuzzy`（模糊音）、`dictionary`（词库）。默认进入通用。分类选择只是界面状态，不写入 `config.json`，不调用 `applySettings` 或重复读取词库。离开设置并重新进入时回到通用；在设置内保存/重新读取配置时保留当前分类。

| 分类 | 真实内容 |
| --- | --- |
| 通用 | 每页候选数 5/6/7/8；暂停学习；主动选词调频次数 1/2/3/4 次；提示“修改后从下一次组合开始生效” |
| 候选窗口 | 横/竖排、横向宽度 280–800、候选中显示拼音 |
| 中文输入 | 八套现有输入方案、简拼；用用户可读名称，稳定协议 code 保留在测试和辅助标签中 |
| 模糊音 | 6 条声母、5 条韵母，原 bit 映射不变 |
| 词库 | 当前真实路径、词条/键数、模型/学习器状态、实际方案；读取失败如实显示 |

页顶保留“重新读取配置”“返回工作台”，保存/加载错误反馈始终可见，不因切页消失。值始终来自 host 返回的 `SettingsResult.settings`，不做乐观成功反馈；“已生效但未保存”仍与运行值区分。

宽窗口采用左侧分类、右侧滚动表单；窄窗口采用顶部可换行的分类按钮、下方单列滚动表单。以现有 NSH 控件和 `theme.ts` 语义 token 实现，不能依赖网页 DOM/CSS 或照搬 AppKit 24pt/520pt 常量。在 1000×800 和 640×800 窗口及本机 200% DPI 验证导航、控件、长路径与错误文本可访问、无横向裁切；横向宽度 slider 宽度适应容器，不能继续固定 400 导致窄屏溢出。NSH 的布局/焦点能力若与预期不符，先用最小 fixture 验证支持的 API，再调整，不引入新框架。

保留键盘激活和可访问性标签；分类使用如“设置分类：通用”的唯一标签并提供选中状态。切页后隐藏页控件不应仍被命中。设置点击不得进入工作台的 L1 按键处理，也不得把分类选择当候选导航。可以在现有 `Preferences.tsx` 内组织小型页面组件；只抽出复用的表单行，不创建通用配置驱动表单框架。

## 4. 配置及 native 边界

- `platform-only/windows/src/types.rs` 的 `DesktopConfig` 增加 `selection_threshold: u32`，磁盘键正是 `selection_threshold`，默认 1。允许值 1、2、3、4；缺字段或已成功解码的越界无符号整数归一为 1。负数、字符串、null 等不符合 u32 的已知字段仍沿用现有配置错误路径，不静默重写坏文件。
- 未知字段继续保留；保存沿用现有原子写入。不得因为本批工作清除 `cloudApiKey` 等其他平台/后续能力字段，也不得在日志、截图或测试输出中展示真实凭据。
- NSH `DesktopConfigObject` 与 TS `DesktopSettings` 增加 `selectionThreshold: number`（Rust 字段 `selection_threshold: u32`），更新双向转换、fixture、完整 settings 对象和测试。
- mixed module `contract_version()` 从 `"1"` 升至 `"2"`，显式记录新增必需 settings 字段；TS/native 必须一起构建。版本号不是应用版本。
- `DesktopHost` 现有方法、`DesktopSnapshot`、`SettingsResult`、candidate index 语义不变；`DesktopSettings` 只增加上述字段。不要手改 `.nsh` 生成声明。
- macOS 源码为只读参照；不修改 `core/`、公开 C ABI、共享词库格式或平台依赖方向，不添加运行时或测试依赖。

## 5. 引擎行为与失败处理

使用既有 `lx_host_set_selection_threshold` 和 `lx_host_process_with_selection_intent`；其契约见 `core/crates/ffi/include/lingxi_track_a.h` 与 `core/crates/ffi/src/host/selection_intent.rs`。setter 只影响下一次组合，不发布帧、不推进 generation。不要重建 handle 或刷新候选来模拟即时生效。

`FfiHost` 在创建、apply、reload 路径设置阈值，并记住最后成功设置的值：`LxHostSettings` 没有该字段，不能捏造 getter 回读值。其他设置失败时，恢复原阈值并保持原已生效配置；磁盘写入失败则保持当前已生效设置，沿用“已生效但未保存”及学习写入保护。没有配置变更时不得每次按键重设阈值。

选词意图属于宿主当前组合的短暂事实，不能写入候选、Snapshot、配置或 durable 数据：

1. 数字选词、候选点击（包括第一候选）使用 explicit；`select(index)` 保留绝对索引。
2. 未经过候选导航的 Space 使用 passive，不能因高亮下标不是零就推断 explicit。
3. 当前组合有候选时，成功的方向键/Tab/翻页或相应 UI 导航记为已导航；随后 Space 使用 explicit。`moveSelection`、`movePage` 与按键入口共用该规则。
4. Char、Backspace、Escape、Enter、Select、Space 后清掉旧导航事实；没有候选、失败的导航和设置导致组合重置时也不能留下旧事实。只改主题/宽度或单独改下次生效的阈值不重置当前组合。
5. 错误或非法索引不能产生学习投票、重复提交或影响之后的被动 Space；重复输入使用新组合事实。
6. 暂停学习、现有学习落盘失败保护继续优先；阈值不绕过这些门。

测试必须看真实引擎结果或真实临时目录中的持久化偏好，不以 spy 看到一个参数就声称调频完成。复用 `core/crates/ffi/tests/selection_intent.rs` 的行为样例与临时词库思路，但不复制生产算法、不修改共享引擎测试以迁就宿主。

## 6. 验证与性能边界

必验：老配置默认及未知字段保存；1–4 往返；坏配置保留；数字/点击/普通 Space/导航 Space；编辑和失败后的 intent 清理；阈值 mid-composition 更新不改当前帧、下一组合生效；暂停学习和写失败；五页及切页无副作用；host 回值和错误反馈；八方案/十一 fuzzy/候选布局/原始双拼回车/绝对索引/一次消费 commit 回归。

包验收使用 `nsh/desktop/scripts/build-windows.ps1` 和既有官方 base.lx/domain.lx；真机/VM 截图、原始日志、包哈希放仓外 `C:/Temp/lingxi-nsh-settings-parity-20261114/`。检查命令从实施 worktree 运行，NSH 参数指向该 worktree 的 `nsh/desktop`。

前序像素探针 P95 为 **63.6063 / 33.0539 / 32.2648 ms**，结果是 `external_boundary_confirmed`，首候选可见 P95 ≤20 ms 仍未达标。本批不修改 presentation/runtime，也不重复归因至某个驱动或 OS。如果重测，必须另列新包与新环境，沿用 release、20 warmups、201 samples、同步 `SendWait('n')` 前开始计时、固定 1×1 GDI 像素和三轮原始结果，不覆盖旧基线，不声称历史值是本批新包测量。

## 7. 完成条件与非目标

完成条件：新增设置确实控制 explicit 学习；五分类的所有已有控件可用；自动化与打包手测证据齐备；差距表和验证记录准确；代码在独立 worktree/短分支完成并经审查。若 NSH 不支持必需控件交互或真实引擎行为与上述已知 ABI 冲突，提供最小复现并报告阻塞，不用假 UI 宣布完成。

本批不做 macOS 修改、Windows TSF/系统注册/跨 App 输入、IPC、Linux/Android、AI/L2/L3/L4/语音/剪贴板/账户、词库管理和统计、英文/Emoji 资源接入、中英文/标点模式、安装/签名/更新、presentation 延迟修复；不改凭据存储方式，不提交生成包/词库/学习数据，不 push、不自动合并/删除实施分支。
