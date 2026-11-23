# Windows TSF 紧凑候选窗 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用贴近 macOS 信息层级的原生圆角候选条替代粗略估宽的 Windows TSF 文本条，不改变输入行为。

**Architecture:** 在 Windows TIP 内拆分可测的屏幕像素布局与 Win32 绘制，复用现有候选生命周期和 TSF UIElement。候选数据仍由 `Draft` 持有；呈现快照不参与提交。可独立于 NSH 设置计划开发和体验。

**Tech Stack:** Windows x64 / Rust、`windows = "=0.62.2"`、Win32 GDI 与 TSF、开发签名本机验证。

**Spec:** [`docs/superpowers/specs/2026-11-23-windows-settings-tsf-visual-refinement-design.md`](../specs/2026-11-23-windows-settings-tsf-visual-refinement-design.md)，§1、§3、§4 候选窗及响应。

## Global Constraints

- 只改 `platform-only/windows/tsf/` 候选呈现。保持现有最多九项/一个 UIElement 页、编号、Next/Previous、数字/Space/Enter/Esc、目标和隐私门禁。不引入 NSH、网络、鼠标选词或展开。
- 保持不夺焦、宿主显示许可、原有错误回收和 COM 生命周期；不持有任何跨 TSF 重入不安全的可变借用。构建不启用 `local-diagnostic` 的测试产物，诊断产物只用于单独测量。
- 在 `using-git-worktrees` 创建的隔离 worktree 中写代码，以下命令从其根执行。真实验证在当前 Windows 机器执行，不覆盖用户正在使用的安装、默认输入法或用户数据；涉及注册和临时信任时按已有许可仅改动本次测试项。
- 共享引擎/API 和产品配置不变；可以在现有 windows crate 添加绘制必需的 Win32 feature。不得宣称正式签名、公开发布或干净账户首装已通过。

## Review Focus

1. 窄工作区 / 九项长词：序号和选中态都可辨；显示截断不改提交值；过小则走现有错误路径。
2. 高 DPI / 副屏负坐标 / 屏幕边缘：内容与定位使用同一像素空间，不越界，不侵入输入焦点。
3. 宿主重入或新前台出现：过期窗口不再显示，清理只作用于本轮窗口。
4. 浅/深/高对比颜色变化：高亮与序号仍可读，无静态写死的浅底黑字。
5. 渲染失败 / 重复切换输入法：不二次提交；已销毁窗口不会触发访问释放状态的回调。

### Task 1: 有界候选布局

**Files:** Create `platform-only/windows/tsf/src/candidate_layout.rs`；Modify `platform-only/windows/tsf/src/lib.rs` 注册模块；Test `platform-only/windows/tsf/src/candidate_tests.rs`。

**Interfaces:** 新增 `pub(crate) fn layout_candidate_popup(cells: &[CellMeasure], anchor: RECT, work: RECT, dpi: u32) -> Option<PopupLayout>`。`CellMeasure { ordinal_width: i32, word_width: i32, height: i32 }` 为已测屏幕像素。`PopupLayout { bounds: RECT, cells: Vec<CellLayout> }`；`CellLayout { bounds: RECT, ordinal: RECT, word: RECT }` 三个矩形均为弹窗客户区本地坐标。`cells[i]` 对应 `Draft.candidates[i]`，不含实词及选择/提交逻辑。

- [ ] **写布局红测。** `popup_layout_fits_only_measured_content`：单行六项时末格到右边只有外侧内边距，无整屏空白。`popup_layout_preserves_nine_numbered_cells_when_narrow`：九个超长实测宽项在允许换行的窄区，得到九个按输入顺序的不重叠区域，每项编号矩形至少覆盖实测宽，词矩形非负。`popup_layout_flips_clamps_and_scales`：96/144/192 DPI，负坐标工作区，底边不足则弹窗在锚点上方，右边夹紧；零/负区域、极窄或极矮无法容纳九个标号时返回 `None`。
- [ ] **运行红测。** `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked popup_layout_`；先提供返回 `None` 的类型兼容占位实现，确认正例断言失败。
- [ ] **实施布局。** `layout_candidate_popup` 按 DPI 把名义尺寸换算成像素，从外侧留白 4、格内左右留白各 6、序号词间隙 4、格间距 2 的 96 DPI 起点实现。先检查完整横排是否适配，再按可容纳的列数压缩词宽并换行，始终给实测编号和格内间隙留足空间，不用隐藏候选解决溢出。试选能容纳所有行的列数，优先保留自然宽度；不可能则 `None`。用有效工作区和客户区高度做上下贴靠和钳制；边缘情况下选择可用空间更大的一侧，再夹在工作区内。
- [ ] **运行绿测并提交。** `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked popup_layout_` 全通过；显式暂存布局文件、测试和模块入口，提交 `test: pin Windows TSF candidate geometry`。

### Task 2: 替换 Win32 弹窗呈现

**Files:** Modify `platform-only/windows/tsf/src/candidate.rs`、`platform-only/windows/tsf/src/lib.rs`、`platform-only/windows/tsf/Cargo.toml`（如需 Win32 API feature）；Create `platform-only/windows/tsf/src/candidate_popup.rs`；Test `platform-only/windows/tsf/src/candidate_tests.rs`、`platform-only/windows/tsf/tests/com_lifecycle.rs`（仅在现有 harness 可安全覆盖新分支时扩展）。

**Interfaces:** `CandidatePopup::new(owner: HWND) -> windows_core::Result<Self>`、`present(&self, draft: &Draft, anchor: RECT, work: RECT, dpi: u32) -> windows_core::Result<()>`、`hide(&self)`；`Drop` 解绑窗口回调并销毁窗口。调用 Task 1 的 `layout_candidate_popup`。保留 `Candidates::start`、`Candidates::show`、`Candidates::hide` 签名和 `List` UIElement 接口。在需要时用私有 `hwnd(&self) -> HWND` 做同线程几何核对，不向宿主暴露额外接口。

- [ ] **写回归并确认红测。** `candidate_popup_keeps_highlight_and_ordinal_from_draft`：`Draft` 有九项且 `highlighted == 8`，呈现快照九项仍按原序且只第九项选中；完整 UTF-16 词传入文本绘制，省略只由词区域裁剪承担。替换原 `candidate_line` 测试的版面断言，不删除既有键序列或 COM 数据测试。`cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked candidate`，确认新呈现缺失导致失败。沿用 COM 测试夹具验证宿主拒绝显示时窗不出现、`EndUIElement` 恰好一次；如果夹具不能安全生成前台切换、绘制错误或销毁中的重入，则在 Task 3 的专用本机测试窗覆盖这些路径，不改变产品接口只为注入。
- [ ] **实施原生绘制。** 在 `CandidatePopup` 内保留所属窗口和 `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW`。复用 `STATIC` 并在同线程用 Win32 subclass 提供 `WM_PAINT`，不要用文本标题承载候选；清理 `WM_NCDESTROY` 和失败创建路径，窗口回调状态先解绑后释放，避免悬挂到可卸载 DLL。按实际字体和 DPI 用原生文本 API 测量序号、词文和行高，再按同一字体绘制；字号起点词文 16、序号 11（96 DPI）。使用 Windows UI 字体及 CJK 回退，绘制圆角外壳/蓝底当前项和细边界，可双缓冲但不动画。词区省略不截断底层字符串。浅/深色按实际可获得的 Windows 主题，开启高对比则优先使用系统画刷/前景；在系统外观变化、呈现或 DPI 变化时刷新，禁止为识别主题修改宿主进程全局设置。
- [ ] **接回原生命周期。** `List` 持有 `CandidatePopup`；保留 `BeginUIElement` / `UpdateUIElement` / `EndUIElement` 顺序及前台和允许显示的两次验证，借用在系统调用前释放。使用锚点所在工作区与候选窗的有效 DPI，兼容旧宿主缩放情形，不改宿主进程 DPI awareness。渲染/几何失败立即隐藏旧数据并返回现有错误路径；异步重绘只绘制当次允许呈现的快照，`WM_MOUSEACTIVATE` 不激活、不建鼠标提交路径。发布新区域和快照后重绘，不产生旧内容闪现。用现有状态收尾，不修改 `runtime.rs` 的提交/撤销策略。
- [ ] **运行 Windows 回归并提交。** `cargo fmt --manifest-path platform-only/windows/tsf/Cargo.toml -- --check` 和 `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml --locked` 通过；新快照、键序列、COM 生命周期均通过。显式暂存 TSF 文件并提交 `feat: render compact Windows TSF candidate popup`。

### Task 3: 本机宿主验收

**Files:** Create `docs/superpowers/verification/2026-11-23-windows-tsf-candidate-popup-local.md`，仅记录实际执行的命令、产物/截图路径、数据和缺口。

**Interfaces:** 消费 Task 2 的 Windows DLL。复用[已验证的本机开发签名与隔离安装流程](../verification/2026-11-22-windows-tsf-local.md)和[TSF 验证计划](2026-11-22-windows-tsf-validation.md)；不是公开发包任务。

- [ ] **构建并建立基线。** `cargo build --manifest-path platform-only/windows/tsf/Cargo.toml --locked --release`；准备本机可信开发签名与已有独立词库。记录 DLL SHA-256、签名、原机器 profile/账户列表及默认输入法；先确认不会覆盖现有安装。正常打包若缺公开词库 HTTPS 渠道，只可用隔离本机测试产物，不把渠道占位值打入商业发布包。
- [ ] **验证合成输入。** 在真实记事本和 Edge 本地普通文本框，各记录 `nihao` 内联、完整候选窗与 Tab 既有高亮移动，分别验证数字、Space 精确上屏一次、Enter 原样和 Esc 取消。验证失焦/Win+Space 后窗关闭，切回重开正常；合成密码框字母空格直通且无候选。验证 Alt+Tab 与鼠标经过不挪走焦点、不产生候选提交。截图覆盖实测工作区/贴边、长词、缩放、浅/深、高对比；若无法覆盖副屏或读屏留缺口，不伪造数据。专用本机测试窗另核对宿主在 UIElement 更新期间撤销显示许可、旧几何失败与关闭/重开后重绘：窗口不重新出现，不多写提交，不留下本轮回调；在失败时保留原始日志，不用成功重试掩盖。
- [ ] **记录响应分位数。** 用专用本机测试窗和单调时间戳分别捕捉按键进入/返回和首次真实可见候选；以确定性合成键测各 100 次有效样本，分开报告 P50/P95/P99 和采样方法。P95 目标分别 `≤ 5 ms`、`≤ 20 ms`；注明诊断开销，不把收到 UI 通知当成可见帧，不把单次目测写成数字。记录词库预热/冷启动条件。只有实际达标才报告通过。
- [ ] **清理并归档。** 只清理本次批准的隔离测试文件、注册和临时信任，比较恢复后列表/默认值；编写证据与未通过项，`git add -- docs/superpowers/verification/2026-11-23-windows-tsf-candidate-popup-local.md`，提交 `docs: verify Windows TSF candidate popup locally`。未达门槛的项目不标通过。
