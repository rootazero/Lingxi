# Windows NSH macOS Settings Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 Windows NSH 设置整理为五个与 macOS 对应的真实分类，并完成主动选词调频次数的配置、选词意图、引擎生效和持久化闭环。

**Architecture:** 复用 `platform-only/windows` 的 ConfigStore/WindowsHost/FfiHost、既有选择意图和阈值 C ABI、NSH mixed module 与真实 production Preferences。macOS 只作语义参照；`DesktopSettings` 增加一个字段，其他 host/snapshot 方法与数据语义不变。设置内分类仅是 UI 状态，不新增设置服务或通用表单框架。

**Tech Stack:** NSH 0.5.0 TSX/Rust mixed app、现有 Rust ffi/serde/serde_json、Windows PowerShell；不新增依赖。

**Spec:** `docs/superpowers/specs/2026-11-14-nsh-macos-settings-parity-design.md`（本轮提案；使用配套 prompt 开始下一会话时确认此范围，发现事实冲突先修设计）。

## Global Constraints

- 从干净、已包含 `b165d3d44bf2c5b8cc046e90e8a283927b40e80a` 及本计划文档提交的本地 `main` 建隔离 worktree；建议短分支 `nsh-settings-parity`。本仓基线是 `main`，不照搬无关仓库的 `origin/dev` 规则。
- macOS 源码为只读参照；不修改 `core/`、公开 C ABI、共享词库格式或平台依赖方向，不添加运行时或测试依赖。
- 分类 ID 固定为 `general`、`candidateWindow`、`chineseInput`、`fuzzy`、`dictionary`；只有真实功能页，无空页和假开关。
- `selection_threshold: u32` 磁盘键为 `selection_threshold`，默认 1，允许 1、2、3、4；缺字段或已成功解码的越界无符号整数归一为 1。负数、字符串、null 等沿用现有配置错误路径。
- `DesktopConfigObject`/TS `DesktopSettings` 增加 `selectionThreshold`，双向转换完整，`contract_version()` 改为 `"2"`；不手改 `.nsh` 生成声明。
- `DesktopHost` 现有方法、`DesktopSnapshot`、`SettingsResult`、绝对候选索引、raw/display pinyin、错误快照和一次性 commit 消费不变；L1 保持同步。
- setter 只影响下一次组合，不发布帧、不推进 generation，不为 UI 重建 handle；配置及真实 host 回值是设置界面事实源。
- 未知字段继续保留；不改变凭据明文 config.json 存储规则，不读取/展示用户真实 key，不引入系统凭据服务。
- 本批不做 macOS 修改、TSF/系统注册/跨 App 输入、IPC、Linux/Android、AI/L2/L3/L4/语音/剪贴板/账户、词库管理/统计、英文/Emoji 资源接入、中英文/标点模式、安装/签名/更新、presentation 延迟修复。
- 仓外证据目录 `C:/Temp/lingxi-nsh-settings-parity-20261114/`；不提交生成包、词库、学习数据或 `.nsh` 产物。
- 前序像素 P95 `63.6063 / 33.0539 / 32.2648 ms` 与 `external_boundary_confirmed` 保留；≤20 ms 仍未达标，不以本批设置工作改写结论。
- 不 push，不自动合并或删除实施分支/worktree；每个任务按审查结果提交 conventional commit。

## Review Focus

- 老 `config.json` 缺新字段或含别的平台字段：默认值正确且保存不丢字段；Task 1 覆盖。
- 导航后输入/错误/设置切换造成 intent 泄漏：后续普通 Space 不应被记成主动选择；Task 1 真实宿主覆盖。
- 正在组合时改变阈值或写盘失败：当前帧不被伪刷新，已生效值和已保存值仍可区分；Tasks 1–2 覆盖。
- 切分类引起失焦、重复保存或隐形控件响应：导航零 host 变更调用、只激活当前页、设置键不进入工作台；Task 3 覆盖。
- 窄窗口/200% DPI/长路径/错误文本：内容可访问且不遮挡操作；Task 3 自动化加 Task 4 打包实测覆盖。

---

## 工作地图与顺序

| 文件 | 职责/变更 |
| --- | --- |
| `platform-only/windows/src/types.rs`、`src/config.rs` | 新阈值配置、默认与归一化、兼容旧配置 |
| `platform-only/windows/src/ffi_host.rs`、`src/host.rs` | 复用既有 ABI 接阈值、选词 intent 和失败处理 |
| `platform-only/windows/tests/config.rs`、`tests/host_l1.rs` | 真实配置/引擎和组合状态测试；复用已有隔离临时目录与串行锁 |
| `nsh/desktop/src/lib.rs`、`native.ts` | 新 settings 字段的 typed 映射、contract version 2 |
| `nsh/desktop/Workbench.fixture.tsx`、`native.test.ts`、`workbenchController.test.ts`、`Workbench.test.tsx` | 完整 settings fixture、native 与控制器回归 |
| `nsh/desktop/Preferences.tsx`、`Preferences.test.tsx` | 新阈值控件、五分类和响应式表单，测试真实组件 |
| `platform-only/windows/README.md` | 可用设置、契约与限制 |
| `docs/superpowers/verification/2026-11-14-nsh-macos-settings-parity.md` | 新包验证和剩余差距；不覆盖历史验证记录 |

顺序 Task 1 → Task 2 → Task 3 → Task 4。第一项是完整 Rust 行为单位；第二项暴露可工作的设置；第三项整理 UI；第四项是打包后的交付闸门。每项新鲜审查通过才继续。报告写入实施 worktree 的 `.superpowers/sdd/2026-11-14-nsh-macos-settings-parity/`。

下一会话先读 `AGENTS.md`、`CLAUDE.md`、spec 和本计划，检查 `git status --short`、`git log -3 --oneline`、`git worktree list`。不得假定 `origin/main` 已包含本地合并；不为追远端而重置本地成果。构建前核对官方 `core/data/out/base.lx`/`domain.lx`，按现有 staging 规则准备忽略资源。

### Task 1: 接通真实阈值与主动选词行为

**Files:**
- Modify: `platform-only/windows/src/types.rs`
- Modify: `platform-only/windows/src/config.rs`
- Modify: `platform-only/windows/src/ffi_host.rs`
- Modify: `platform-only/windows/src/host.rs`
- Test: `platform-only/windows/tests/config.rs`
- Test: `platform-only/windows/tests/host_l1.rs`

**Interfaces:**
- Consumes: `DesktopConfig`、`WindowsHost::process_key(DesktopKey) -> DesktopSnapshot`、`select(u32)`、`move_selection(i16)`、`move_page(i16)`、`apply_settings(DesktopSettings) -> SettingsResult`、`reload_config() -> SettingsResult`。
- Consumes: `lx_host_set_selection_threshold(host, threshold)`、`lx_host_process_with_selection_intent(host, event, intent, out_frame)`；参照 `apple/macos/Sources/HostSupport/SelectionIntent.swift`、`InputController.swift` 的 `process` 和 `core/crates/ffi/tests/selection_intent.rs`，不改这些文件。
- Produces: `DesktopConfig.selection_threshold: u32`，默认 1；所有既有公共方法签名不变，阈值和组合内导航状态仅由现有宿主拥有。

- [ ] **Step 1: 为配置兼容写失败测试。** `selection_threshold_defaults_and_round_trips` 检查缺字段是 1、1/2/3/4 均保存回读；`invalid_selection_threshold_preserves_config_policy` 检查 0/5/u32::MAX 归一为 1，负数/字符串/null 报配置错误且不重写原文件；在已有 unknown-field 测试加入嵌套未知字段（使用合成数据，不使用真实凭据）。核心断言：`assert_eq!(loaded.selection_threshold, 1)`，合法值循环回读等于输入，未知 JSON 值完全保留。
- [ ] **Step 2: 从 `platform-only/windows` 运行 `cargo test --test config`。** 记录测试因字段缺失/行为缺失失败，不把资源或环境错误当预期红灯。
- [ ] **Step 3: 实现字段、默认和归一化。** 保留 `ConfigStore::{load,save,reload}` 签名与原子写入方式，不写第二份 JSON 存储层。
- [ ] **Step 4: 写真实宿主失败测试。** 使用已有 TestDir/锁，构造可重复的真实候选及学习目录；验证默认 Space 无主动投票，数字/点击首项及非首项有投票，导航后 Space 有投票，编辑/取消/错误后 Space 无残留投票。实际读取临时持久化的 preference 记录及 pending/established 状态，或观察对应真实引擎排序；不得只 mock FFI 参数。以共享 FFI 测试的 `好/豪 + hao` 样例作参考，可用测试自有 TSV 和真实域词库创建 host，保持正式官方资源测试。
- [ ] **Step 5: 补充阈值/失败回归测试。** `threshold_change_is_latched_at_next_composition`：阈值 2 时开始组合，改为 1 不改变 generation/raw/candidates/highlight，本组合一次主动选择仍 pending，下一组合按新阈值变 established；测试 1–4 各在指定主动次数建立偏好。覆盖学习暂停、非法候选索引、已生效但未保存、设置失败保留旧配置，以及一次性 commit。沿用实际持久化格式，禁止复制偏好计算算法。
- [ ] **Step 6: 运行 `cargo test --test host_l1`，确认新增行为未实现时失败。** 若 fixture 无法稳定定位目标词，先修测试输入，不扩大到修改共享引擎。
- [ ] **Step 7: 在现有 FfiHost/WindowsHost 实现 spec §5。** 创建/apply/reload 调用阈值 setter，adapter 保存最后成功值以处理 rollback（`LxHostSettings` 无阈值 getter）；`FfiHost::process` 使用 intent ABI，统一 Select、Space 和导航入口。组合导航事实仅放私有状态，逐项执行清理表；不把 intent 绑到候选下标，不增加公开 snapshot 字段，不重建 handle，不在按键路径写配置。
- [ ] **Step 8: 从 `platform-only/windows` 运行 `cargo test --all-targets`，所有测试通过。** 报告真实测试数与日志位置，检查非法调用无学习副作用。
- [ ] **Step 9: 审查并提交。** `git diff --check`；确认无 `core/` 和公共 ABI 改动；提交 `feat(windows): align explicit selection learning settings`。报告写入 `task-1-report.md`。

### Task 2: 将阈值暴露到 NSH 完整设置链路

**Files:**
- Modify: `nsh/desktop/src/lib.rs`
- Modify: `nsh/desktop/native.ts`
- Modify: `nsh/desktop/Preferences.tsx`
- Modify: `nsh/desktop/Workbench.fixture.tsx`
- Test: `nsh/desktop/native.test.ts`
- Test: `nsh/desktop/Preferences.test.tsx`
- Test/Modify for complete settings literals: `nsh/desktop/workbenchController.test.ts`、`nsh/desktop/Workbench.test.tsx`

**Interfaces:**
- Consumes: Task 1 `DesktopConfig.selection_threshold: u32` 及既有 host `settings/applySettings/reloadConfig` 返回。
- Produces: Rust `DesktopConfigObject.selection_threshold: u32` ↔ TS `DesktopSettings.selectionThreshold: number`；`contractVersion() === "2"`；`Preferences` props 的结构和 `onApply(settings: DesktopSettings)` 调用方式不变。

- [ ] **Step 1: 写失败测试。** native integration 验证 contractVersion 为 `"2"`，阈值构造/`settings()` 往返；真实 Preferences fixture 显示 1–4 次、点击只提交一次，host 回传不同阈值时显示回值。示例断言：`expect(applied[0].data).toMatchObject({ settings: { selectionThreshold: 3 } })`，回值 2 时显示“主动选词调频次数：2 次”，不显示请求值 3。
- [ ] **Step 2: 在实施 worktree 根运行 `"C:/Users/zou/AppData/Local/nsh/bin/nsh.exe" test "$PWD/nsh/desktop"`，确认字段/控件缺失的红灯。** 路径使用当前 worktree，不能检查主工作区的旧源文件。
- [ ] **Step 3: 加字段和双向转换，更新所有完整 settings 字面量与 fixture。** `contract_version()` 从 `"1"` 改 `"2"`；测试中暂停学习以避免污染真实用户目录。不得编辑 `.nsh` 生成类型。
- [ ] **Step 4: 在当前真实 Preferences 中加阈值 1/2/3/4 次控件及“修改后从下一次组合开始生效”说明。** 保持即时 apply、host 回值、重新读取和错误反馈机制，不引入另一个 draft/settings store，不把阈值错误混同磁盘保存失败。
- [ ] **Step 5: 测试重读后的阈值显示、已生效但未保存反馈、坏配置保留旧值、组合中 apply 的快照和 rawInput 不变。** 延用 fixture 的返回覆盖机制；实际引擎 latch 行为由 Task 1 证明。
- [ ] **Step 6: 运行 `"C:/Users/zou/AppData/Local/nsh/bin/nsh.exe" check "$PWD/nsh/desktop"` 和同路径 `test`，通过后审查提交 `feat(nsh): expose selection learning threshold`。** 报告 `task-2-report.md` 记录新契约及完整转换检查。

### Task 3: 设置五分类与窄窗口表单

**Files:**
- Modify: `nsh/desktop/Preferences.tsx`
- Test: `nsh/desktop/Preferences.test.tsx`
- Test/Modify fixture only as needed: `nsh/desktop/Workbench.fixture.tsx`、`nsh/desktop/Workbench.test.tsx`

**Interfaces:**
- Consumes: Task 2 完整 `DesktopSettings`、现有 `DesktopInfo | null`，既有 `Preferences` props 与 `theme.ts`。
- Produces: 五个稳定分类 ID 和“设置分类：<名称>”可访问标签；默认 general；页面内保存/reload 不改变分类，重新进入设置回 general。不新增 native 方法或持久化 UI 导航状态。

- [ ] **Step 1: 把原单页断言改为真实导航测试。** 分别进入五页验证 spec §3 表格的全部控件/只读值；八方案、十一 fuzzy bit、候选布局/宽度和拼音显示仍受测。不得保留“所有页文字同时可见”的旧测试假设。
- [ ] **Step 2: 加副作用失败测试。** 切全部分类后 `applySettings/reloadConfig` 调用计数均为 0；隐藏页控件不可激活；重新进入回通用；保存/reload 留当前页；保存失败信息跨页可见；点击/键盘分类导航不改变 composition/rawInput/commit。分类不能被当成候选导航。
- [ ] **Step 3: 用上述 NSH `test` 命令确认红灯。** 若要试布局 API，先在现有 fixture 做局部可逆实验，验证 NSH 0.5.0 支持后再落入 production，不添加依赖。
- [ ] **Step 4: 整理真实 Preferences。** 分类与内容在一个局部 UI 状态下切换。宽屏左栏/右滚动页；窄屏顶部换行按钮/单列内容；只抽出真正复用的表单行。主题复用 `activeTheme()` 语义值；不抽象通用 schema/form engine，不改 Workbench 输入状态机。
- [ ] **Step 5: 增加 1000×800、640×800 的组件测试，使用长路径与多行错误。** 断言各页控件可见、可操作、slider 结束拖动只提交一次且值随 host 回读；验证 Tab/键盘激活与当前分类选中状态。使用 NSH 支持的定位/滚动/键盘 API；无能力的焦点与 DPI 验证留到 Task 4 并明确标注，不能伪造通过。
- [ ] **Step 6: 跑 NSH check/test，检查新增设置不出现 AI/TSF/语音/剪贴板假控件、不丢词库失败提示；`git diff --check`。** 提交 `feat(nsh): organize supported preferences categories`，报告 `task-3-report.md`。

### Task 4: 打包回归、证据和交付

**Files:**
- Modify: `platform-only/windows/README.md`
- Create: `docs/superpowers/verification/2026-11-14-nsh-macos-settings-parity.md`
- Report only: `.superpowers/sdd/2026-11-14-nsh-macos-settings-parity/task-4-report.md` 与 `final-report.md`
- Evidence only: `C:/Temp/lingxi-nsh-settings-parity-20261114/`

**Interfaces:**
- Consumes: Tasks 1–3 经审查的 production 代码、测试、实际构建产物与手测证据。
- Produces: 明确区分源码验证、headless、真实包交互、历史性能和未验证环境的交付报告。

- [ ] **Step 1: 运行最终校验。** 从 `platform-only/windows` 执行 `cargo test --all-targets`；从 worktree 根执行 NSH `check "$PWD/nsh/desktop"`、`test "$PWD/nsh/desktop"`；保存日志与退出码。此仓使用这些 Rust/NSH 检查，不套用其他仓库的 Bun 脚本。
- [ ] **Step 2: 从 worktree 根执行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows.ps1`。** 核验官方 base.lx/domain.lx 来源、包内资源哈希及 exe SHA-256。缺资源时按既有脚本准备，不造空词库，不提交二进制。
- [ ] **Step 3: 运行打包 exe，以进程局部 APPDATA 隔离手测。** 用 PowerShell `System.Diagnostics.ProcessStartInfo.EnvironmentVariables["APPDATA"]` 将被启动 exe 的 APPDATA 指向证据目录下的 `appdata/`，沿现有 ConfigStore 规则生成 `Lingxi/config.json` 与 `Lingxi/learning`；不要设置系统/用户全局环境变量，不读取真实用户凭据。验证五类、1–4 值重启保持、重读、host 错误、1000×800/640×800/当前 200% DPI、键盘导航与长文本；每个行为记录步骤、结果和截图路径。每次测试重启仍使用同一子进程环境；保存失败测试限隔离目录，测试后恢复隔离文件的可用状态。
- [ ] **Step 4: 回归工作台。** 八方案至少 headless 覆盖并手测全拼/小鹤；双拼 Enter 提交 raw_input；数字/点击及导航 Space；候选翻页绝对索引；横/竖排；错误快照；commit 一次消费；学习暂停/恢复。真实学习票据主要由 Task 1 临时目录证明，不能从视觉成功推断。
- [ ] **Step 5: 从 `platform-only/windows` 执行 `cargo run --release --example l1_perf`，保存 P50/P95/P99/max 和源码/资源身份。** 此例不含 NSH 渲染，不能替代像素结果。像素探针不作为本批必跑检查；如因回归疑点需要重测，严格按 spec §6 的原协议另列三轮，不覆盖前序基线，不声称已解决 ≤20 ms 闸门。
- [ ] **Step 6: 写验证记录与 README。** 列可用五类、阈值与主动/被动行为、contract version 2、包/资源哈希、命令/计数、截图、已知环境局限和下一批差距。保留前序 presentation 验证文档，不用新文档篡改历史。
- [ ] **Step 7: 最终全分支审查。** 检查 `main...HEAD`、生成资源和凭据未入 Git、macOS/core/ABI 未改、所有未完成手测如实标注。修正发现后做相应针对验证；有未解决缺陷或必验项目未做时报告不完整，不标 fully complete。
- [ ] **Step 8: 提交 `docs(windows): record macos settings parity verification`。** `git status --short` 干净；最终回复含完成状态、所有任务提交、功能结果、测试证据、剩余差距、`final-report.md` 路径；不 push/merge/delete，等待用户下一轮指令。

## 计划自审记录

- Spec §2 的本批/后续边界由 Tasks 3–4 落实；未把十页或全部 macOS 功能误写为本批目标。
- Spec §§4–5 由 Tasks 1–2 落实，阈值字段在磁盘、Rust、NSH、TS、fixture 中同名映射；明确 getter 缺失与 next-composition latch。
- Spec §3 UI/焦点/窄屏由 Task 3 加 Task 4 证明；不把缺失的自动化 API 当已验证能力。
- Review Focus 五类均有归属；共享引擎、公开 ABI 和 presentation 优化均无实施步骤。
- 本轮只编写文档；上述 checkbox 均为下一会话待执行，不因既有 32/52 测试通过而勾选。
