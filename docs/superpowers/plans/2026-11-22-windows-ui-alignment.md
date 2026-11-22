# Windows NSH UI 对齐：Windows 克制版 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** 在不改变输入、AI、资源及保存契约的前提下，将 Windows 候选区与偏好设置实施为用户批准的 Windows 克制版。

**Architecture:** 保持 Workbench/controller/native 的状态与副作用所有权，CandidateView 负责呈现，纯布局模块负责宽度预算，Preferences 负责已有能力的分类与分组。先建立可响应的语义主题和可测布局，再做候选整合、设置迁页与原生交互打磨；真正复用的纯主题放中立目录，Android 不复用桌面窗口入口。这使改造可逐步回归，但不会获得逐像素 macOS 复刻或现成的 Android IME 容器。

**Tech Stack:** NSH TSX / `nsh/base` / 固定 NSH 0.6.0、`nsh/test`、现有 Rust Windows host 与 Cargo；无新依赖。

**Spec:** `docs/superpowers/specs/2026-11-22-windows-ui-alignment-design.md`（2026-11-22 用户已批准）。执行时同时阅读 `CLAUDE.md`、`AGENTS.md`、`docs/architecture/platform-boundary.md` 及键盘 v2.0 规范。

## Global Constraints

- 当前 `nsh.json` 与 Cargo 均固定 **0.6.0**；不为本轮升级 NSH，不编辑 `.nsh/` 生成文件。
- 外圆角约 **8–10**、单元圆角约 **4–6**；侧栏选中浅色块与约 **3** 宽蓝色起始边标，不能只有颜色变化。
- 候选宽度 **280–800**；横排折叠 **1** 行、展开最多 **5** 行，L1 竖排最多 **9** 行；现有竖排 AI 分支继续保留全部 L1，不能误用九行限制裁掉被挤出的 L1。
- 八分类顺序固定：`general`、`candidateWindow`、`chineseInput`、`fuzzy`、`cloud`、`voice`、`dictionary`、`statistics`。不加高级、关于、隐私模式等空页或虚构能力。
- 普通设置合法值保持：每页 **5/6/7/8** 个，主动选词调频 **1/2/3/4** 次；八套方案、十一条模糊音映射与其余已有设置完整保留。
- 宽窗侧栏约 **180–200**、正文最大宽约 **600–680**；小于 **760** 使用顶部可换行分类与单列字段。原生验收窗口 **1000×800**、**640×800**，可用缩放 **100/150/200%**。
- 正常文字（含序号）目标对比度至少 **4.5:1**，关键控件边界/状态至少 **3:1**；不宣称未实测的系统强制色支持。
- L1 选择用绝对索引；AI 用当前 generation 的 token；AI 前 baseline 使用相同宽度预算。保留原 L1 次序、原首项、L2.B 标记及 displaced L1；不改键盘、学习与 Enter 原始编码提交语义。
- API key 仅进入现有 `config.json` 流程；保持 write-only UI 与 keep/replace/clear。云端保存先关发送，全部持久化成功后才开放，不把失败改成“已生效但未保存”。不向报告、截图、fixture 或日志放真实密钥。
- 不改 `core/`、C ABI、native 磁盘字段、词库独立分发、macOS、TSF、跨应用输入或 Linux/Android 实现。Windows/Linux 继续使用同一桌面代码；中立主题只依赖纯数据，不导入 desktop/native、Workbench 或窗口服务。
- 无麦克风 VM 的硬件语音项仍记“未测”，不豁免实体键盘、读屏或其他验收。性能未测不声称达标；若声称达标，必须按既有规范记录 P50/P95/P99。

## Review Focus

1. **280 宽、两 AI、长词/Emoji：**首选仍有可读空间、尾控件不盖字，AI 不挤掉原 L1；Task 2 的宽度/保序测试与 Task 3 的真实 CandidateView 测试钉住。
2. **重绘与新组合交错：**同 generation 改宽/换主题保持展开，新 generation 折叠，旧 AI token 不可选；Task 3 的 generation 与主题切换测试钉住。
3. **危险动作确认后切页或更新状态：**旧确认不得清理；迁到统计后两种清理仍独立；Task 4 的确认失效测试钉住。
4. **AI 草稿未存、失败后切页与输入法组合 Enter：**不隐式保存/授权、不回显密钥、不丢关键错误；Task 4 的草稿/失败测试及 Task 5 的 compose 测试钉住。
5. **窄窗切页、主题变化与后台语音：**隐藏控件退出命中，选择/焦点可发现，导航不触发录音/取消/重读；Task 4 的副作用测试与 Task 5 的原生键盘/动态主题验收钉住。

---

## 文件与责任地图

| 文件 | 动作与唯一责任 |
| --- | --- |
| `nsh/shared/theme.ts` | 新建；纯语义角色、浅/深色 palette 与 scheme 选择。真实消费者是候选区和设置，不放任何平台 API。 |
| `nsh/desktop/theme.ts`、`nsh/desktop/theme.test.ts` | 保留桌面主题入口与候选 metrics，转发纯主题；补完整性、回退、对比测试。 |
| `nsh/desktop/candidate/candidate-layout.ts`、`nsh/desktop/candidate/candidate-layout.test.ts` | 首行尾控件预算与可达性；不读 host，不改变索引。 |
| `nsh/desktop/CandidateView.tsx` | 整合拼音、翻页、尾部展开及 AI 显示预算，呈现真实组件。 |
| `nsh/desktop/CandidateView.fixture.tsx`、`nsh/desktop/CandidateView.test.tsx` | 新建；真实 CandidateView 的可重复状态 fixture 和交互测试，兼作原生最小验证入口。 |
| `nsh/desktop/Workbench.tsx`、`nsh/desktop/Workbench.test.tsx` | 移除外置拼音标签、提供原有显示回退与只读语音 props；保留全部运行/保存/捕获所有权。 |
| `nsh/desktop/Preferences.tsx`、`nsh/desktop/Preferences.test.tsx` | 八分类、已有页面迁移、B 分组与响应式、导航/字段可访问性。只在现有大文件内按页保持清楚边界，不另造页面注册框架。 |
| `nsh/desktop/Workbench.fixture.tsx`、`nsh/desktop/voiceWorkbench.test.tsx` | 最小扩充现有外部 host 观测，证明设置导航不调用语音操作；保持生产 Workbench 测试。 |
| `docs/superpowers/plans/2026-11-22-windows-ui-alignment.md` | 执行勾选与证据索引；日志、密钥、包、截图均不放仓内。 |

不预建 Android adapter、capability registry 或通用表单库。只有出现第二个真实表单消费者才提取字段组件；本计划只提取已被多处消费的纯主题。

## 执行准备与命令约定

- [x] 用户审阅本计划并选择执行方式后，加载对应执行 skill 与 using-git-worktrees；遵循 `CLAUDE.md` 的本仓分支/worktree 规则。先核对当前分支、远端与默认分支，不套用其他仓库的 `origin/dev` 假设。分支建议 `windows-ui-alignment`。
- [x] 当前设计与本计划可能尚未提交；建立 worktree 前明确以文档提交或精确复制带入批准版本，不遗失、不提交其他人的变更。记录执行起始 commit。
- [x] PowerShell 中从开发 worktree 根设置 `$nsh = Join-Path $env:LOCALAPPDATA 'nsh\bin\nsh.exe'`，确认 `& $nsh --version` 是 0.6.0。命令中的 `nsh/desktop` 均相对于此根。
- [x] 基线运行 `& $nsh check nsh/desktop`、`& $nsh test nsh/desktop`；失败先记录/定位，不把既有失败归因于新测试，也不在失败状态宣称完成。

本轮已核对 CLI：`nsh test [OPTIONS] [PATH]` 支持 `--filter`、`--target windows`、`--junit`；项目有 Rust 时测试可能先运行 Cargo。默认 headless 不等于原生通过。`nsh check` 包含项目 Cargo 与 TypeScript 检查，不使用 Bun/tsc 替代。

## Task 1: 建立中立语义主题与可响应消费

**Files:**
- Create: `nsh/shared/theme.ts`
- Modify: `nsh/desktop/theme.ts`、`nsh/desktop/CandidateView.tsx`、`nsh/desktop/Preferences.tsx`、`nsh/desktop/Workbench.tsx`
- Test: `nsh/desktop/theme.test.ts`、`nsh/desktop/Preferences.test.tsx`

**Interfaces:**
- 保留 `themeForScheme(scheme: string | null | undefined): SemanticCandidateTheme`、`activeTheme(): SemanticCandidateTheme`、现有 palette 与 token 导出名；纯 exports 移入 shared，再从 desktop/theme 显式具名转发，避免改动未知消费者。
- 在现有九角色之外增加实际消费角色：`settingsBackground`、`settingsText`、`settingsSecondaryText`、`navigationBackground`、`navigationSelectedBackground`、`navigationSelectedText`、`navigationIndicator`、`controlBorder`、`focusRing`、`statusText`。两 palette 必须全量提供。
- 组件使用 `computed(activeTheme)` 并在响应式样式中读取 `theme()`，不是创建时的 `const theme = activeTheme()`；派生 `textStyle`/`secondaryStyle` 也不得捕获静态 palette。
- `candidateMetrics.cornerRadius = 9`，新增 `cellCornerRadius = 5`、`tailControlWidth = 32`；字体 16、序号 8.5、rowHeight 28、pillHeight 24 与既有 insets 保持。新 metrics 供 Tasks 2–3 消费，不再用 pillHeight/2 当单元圆角。

- [x] **Step 1: 写失败测试。** 在 theme 测试中增加 `semantic palettes cover settings roles and meet contrast targets`；测试内局部 `contrastRatio(foreground: string, background: string): number` 按 WCAG sRGB 相对亮度计算，不调用生产中的重复算法。断言两 palette 的正文/序号/高亮序号/设置次要文案 ≥4.5，focusRing、navigationIndicator、controlBorder 对实际相邻底色 ≥3；弱分组 divider 不冒充关键控件边界。保留 unknown scheme 回退 light 的现有测试。

```ts
expect(candidateMetrics.cornerRadius).toBe(9);
expect(candidateMetrics.cellCornerRadius).toBe(5);
expect(candidateMetrics.tailControlWidth).toBe(32);
// 每个主题分别检查 normal、selected、settings 三种实际文字组合。
expect(contrastRatio(theme.selectionText, theme.selectionBackground) >= 4.5).toBe(true);
expect(contrastRatio(theme.navigationIndicator, theme.navigationSelectedBackground) >= 3).toBe(true);
```

在 `Preferences.test.tsx` 添加 `mounted Preferences responds to system color scheme without losing category`：使用既有 fixture，切到词库，记录生产容器 `testID="preferences-surface"` 的 `viewStyle`，`await app.setColorScheme("dark")` 后背景应改变，词库内容与分类不变；切回 light 应还原。`viewStyle().backgroundColor` 规范化为 `#rrggbbaa`，不要误与六位值直比，也不要用截图冒充断言。

- [x] **Step 2: 运行红测。** `& $nsh test nsh/desktop/theme.test.ts`；`& $nsh test nsh/desktop/Preferences.test.tsx --filter 'mounted Preferences responds'`。预期缺角色/metrics 或挂载后背景不变导致失败；先确认不是 fixture/构建错误。
- [x] **Step 3: 实现以上主题接口并改三个真实消费者。** shared 只含数据与纯选择；桌面 activeTheme 保留 NSH `colorScheme()`。选取满足对比的 B 色值，不保留不达标的旧深色蓝底白字组合。此任务只换语义消费，不做页面迁移；既有布局不得先改变。
- [x] **Step 4: 运行绿测。** 上述两个命令与 `& $nsh check nsh/desktop` 均通过；检查 shared 的 import 为空或纯数据依赖，没有 desktop/window/host。记录当前 NSH 后端实际动态更新结果，缺能力先报告局部复现，不静默升级。
- [x] **Step 5: 提交。** 显式暂存本任务所列文件，`git commit -m "refactor(nsh): introduce reactive semantic UI themes"`。

## Task 2: 让首行尾控件成为真实布局预算

**Files:** Modify/Test `nsh/desktop/candidate/candidate-layout.ts`、`nsh/desktop/candidate/candidate-layout.test.ts`。

**Interfaces:**
- 扩展 `CandidateLayoutInput` 为 `readonly firstRowTrailingWidth?: number`；默认 0 保持所有旧调用语义。只对横排首行扣预算，后续行与竖排不扣；非有限/负数按 0，上限须保证首格仍可布局。
- `layoutCandidates(input: CandidateLayoutInput): CandidateLayoutResult` 原返回不变。`CandidateLayoutCell.availableTextWidth` 永远有限非负；绝对索引不改，输入不变异。
- Task 3 的 baseline 和 AI 布局统一传 `candidateMetrics.tailControlWidth`。固定预留这一小块，避免箭头出现/消失改变 baseline 产生反馈；没有箭头时为空白，不绘制伪操作。

- [x] **Step 1: 写失败测试。** 新增以下两个精确测试，使用现有构造 item 的习惯：
  - `first-row tail reservation changes only horizontal first row`：给绝对索引 20…27、measuredWidth=50，宽280、预算32；折叠首行比零预算少一格；展开的第二行恢复全宽；竖排与零预算结果相同。
  - `tail reservation preserves finite widths order and reachable originals`：280/800、空/一/八项、一个超长词、0/NaN/负/Infinity 预算；横排展开与竖排都不重复/乱序索引，输入未变；每个 cell 的非负有限文字宽+26 单元保留+4 间距之和不超过该行可用宽。八项在当前页展开可达；极长词按既有显示截断不丢原 item。

```ts
const collapsed = layoutCandidates({ items, orientation: "horizontal", expanded: false,
  panelWidth: 280, firstRowTrailingWidth: 32 });
expect(collapsed.rows[0].cells.map(cell => cell.absoluteIndex)).toEqual([20, 21]);
const expanded = layoutCandidates({ items, orientation: "horizontal", expanded: true,
  panelWidth: 280, firstRowTrailingWidth: 32 });
expect(expanded.rows.flatMap(row => row.cells.map(cell => cell.absoluteIndex)))
  .toEqual([20, 21, 22, 23, 24, 25, 26, 27]);
```

上例 `items` 为八个 measuredWidth=50 的实际 fixture；原 26 保留和4间距不变，首行 265.5−32=233.5，三格需要 3×76+2×4=236，因此有预留时两格、无预留时三格。若 Task 1 微调 insets 需先保持此处预算数学与设计一致，不能随意改断言掩盖溢出。

- [x] **Step 2: 运行红测。** `& $nsh test nsh/desktop/candidate/candidate-layout.test.ts`；预期新属性尚未处理导致首行仍有三格，不接受仅类型错误作为完整红测证据。
- [x] **Step 3: 实现新输入预算。** 在现有逐行布局内部根据 row index 使用可用宽与最大文字宽；不重写排序、不新增 native 测量、不移动纯布局目录。
- [x] **Step 4: 运行绿测。** 同命令，包含现有 exact-fit、NaN、竖排、高亮输入不变异测试全部通过。
- [x] **Step 5: 提交。** `git add nsh/desktop/candidate/candidate-layout.ts nsh/desktop/candidate/candidate-layout.test.ts`；`git commit -m "fix(nsh): reserve candidate tail control space"`。

## Task 3: 实施集成拼音与克制候选条

**Files:**
- Create: `nsh/desktop/CandidateView.fixture.tsx`、`nsh/desktop/CandidateView.test.tsx`
- Modify: `nsh/desktop/CandidateView.tsx`、`nsh/desktop/Workbench.tsx`、`nsh/desktop/Workbench.test.tsx`

**Interfaces:**
- CandidateView 原 props 与回调保留，新增 `preeditText: string`（必需）；Workbench 在原 `editingText(snapshot())` 语义下传 `snapshot().displayPinyin || editingText(snapshot())`。删除外置“拼音：…”块；不改 rawInput 或任何键盘/commit 路径。
- 保持 `onSelect(index: number): void`、`onPage(delta: number): void`、`onSelectAi(token: string, generation: number): void`、`onFirstRow(generation: number, count: number): void`。
- 图标辅助标签固定“上一页”“下一页”“展开更多候选”“收起候选”；前页 disabled 条件 windowStart≤0，后页 disabled 条件 !hasMore。展开按钮暴露 expanded；候选正文标签必须包含完整文本，不因可视截断丢信息。
- fixture 使用真实 CandidateView 与 signal 保存 snapshot/settings/AI，通过 `host.params` 注入初值，使用 `host.post` 观测 `select`、`page`、`selectAi`、`firstRow`；测试专用按钮“更新候选代次”“设置过期 AI”“缩窄候选宽度”只修改 typed fixture 数据。不要向产品添测试按钮，不复制候选算法。

- [x] **Step 1: 写真实组件红测。** 新文件按 `nsh/test` 既有模式 `open("./CandidateView.fixture.tsx", { platform: "windows", host: ... })`，每个 app 结束 dispose。添加以下测试与断言：

| 测试名 | fixture / 必须断言 |
| --- | --- |
| `preedit and paging are integrated without empty chrome` | 有候选时 preedit 完整出现且不含“拼音：”；showPinyin=false 无拼音但翻页可见；零候选无候选框，Workbench 原错误仍显示；首/末页 enabled 状态正确。 |
| `tail expansion stays local and resets only for a new generation` | 280宽八 L1，点击展开后所有八文本可达，无 page/select post；同代缩窄和 setColorScheme 后仍显示收起；更新 generation 后折叠。一个短候选/竖排无无效展开按钮。 |
| `candidate actions preserve absolute indices and AI token ownership` | windowStart=5 的首候选点击 select=5；首页两 AI 点击仅 selectAi(token,generation)，旧代 AI 不渲染/不可点；不乐观改变 host 高亮。 |
| `two AI long words fit at 280 and keep displaced L1 reachable` | 280宽、长首选、长AI/Emoji、0/1/2 AI；展开后原始八 L1 仍全部按序可达，baseline firstRow 与同宽无AI相同；更新过期AI不改变 baseline；首选文字预算>0且尾控件不覆盖。几何最后一项在原生截图另验。 |
| `mounted candidate theme changes without losing expansion` | `testID="candidate-surface"` 的背景随 setColorScheme 改变，同代展开不丢；普通/高亮序号均使用对应可读色。 |

```ts
await app.press("展开更多候选");
expect(app.shows("收起候选")).toBe(true);
expect(app.host.posts().filter(post => post.name === "page" || post.name === "select")).toEqual([]);
await app.setColorScheme("dark");
expect(app.shows("收起候选")).toBe(true);
await app.press("更新候选代次");
expect(app.shows("展开更多候选")).toBe(true);
```

同步修改 Workbench 已有三条 preedit 断言为 `ni hao`、`pending-segments`、`raw-segments`，并断言旧前缀不出现；必须保留 Pending/Raw 与 rawInput 不同的原 fixture。已有 page-two、AI token、竖排 displaced L1 测试保留，不仅改文案让它们消失。

- [x] **Step 2: 运行红测。** `& $nsh test nsh/desktop/CandidateView.test.tsx`、`& $nsh test nsh/desktop/Workbench.test.tsx`；确认失败对应新交互，而非 fixture 未绑定 host。
- [x] **Step 3: 实现候选 chrome 与生命周期。** 直接消费 Task 1/2 接口；展开由 generation effect 复位，不在 theme/width effect 复位。只有折叠布局确实隐藏内容或正在展开才画横排尾按钮；固定预算但无空容器。去掉硬编码 `40 + rows*rowHeight`，按实际辅助行/控制行与 rows 计算或内容自适应，避免隐藏拼音留下空白。

AI 横排预算先扣 insets、32尾控件与每格26保留/4间距，再保证首选至少有可辨文字空间；对两个 AI 分配剩余显示宽度，不能继续固定两格各96导致首选宽归零。只截显示，不截 token/text。展开时，对后续长 L1 单元的**显示总宽**上限取 `(整行可用宽−4)/2`，确保后续行至少容纳两项；首行给首选与1–2个AI同时分配有限非零文字空间。这样最坏八 L1+两 AI 仍能在五行内可达，不靠增加第六行或隐藏原候选绕过约束；单 AI、无 AI 同样测试。baseline 仍使用未插 AI 的相同尾控件预算，不以 AI 布局结果反推。原始 L1 保序，竖排保留现有“八 L1 + 最多两 AI”可达逻辑。L2.B 星标也占真实显示预算，不能漏量导致尾部溢出。

- [x] **Step 4: 运行绿测与局部原生实验。** 上述两文件全部通过；运行 `& $nsh test nsh/desktop/CandidateView.test.tsx --target windows` 验证按钮、展开、主题原生支持。backend 如不支持测试入口或动态主题，记录具体失败并暂停相关完成判定，不用 headless 成绩顶替。
- [x] **Step 5: 提交。** 显式暂存上述五文件；`git commit -m "feat(nsh): align the Windows candidate strip"`。

## Task 4: 迁移已有设置到八分类并保持副作用边界

**Files:** Modify/Test `nsh/desktop/Preferences.tsx`、`nsh/desktop/Preferences.test.tsx`、`nsh/desktop/Workbench.tsx`、`nsh/desktop/Workbench.fixture.tsx`、`nsh/desktop/voiceWorkbench.test.tsx`。

**Interfaces:**
- `PreferenceCategory` 扩展到 Global Constraints 的八值，分类标签保持“通用/候选窗口/中文输入/模糊音/云服务/语音输入/词库/统计”。现有 typed callbacks 不改签名。
- Preferences 新增展示 prop `voice: VoiceState`，Workbench 传 `voice={voice()}`。不增加 onStartVoice/onCancelVoice 或 native protocol。只显示 language、availability、stage 的人类可读状态及 error；不在设置页放 partial/finalText 或可插入的复制版控件。
- AI 原 `aiSettingsSection` 从 chineseInputPage 移到 cloudPage，标题“AI 与云服务”；学习统计和两个清理流程从 general 移到 statistics。其余字段留在原语义分类。
- 保留 `ConfirmationRequest` 的 kind/category/epoch/stateKey 与 `isCurrentConfirmation` 全比较；迁页后的实际 category 是 statistics。AI draft 与所有 save/consent 所有权继续在 Workbench/controller。

- [x] **Step 1: 先写/更新红测。** 原 `openPreferences`/`calls` helper 继续使用，新增语音 host post 观测仅在 fixture 外部边界记录方法名，不记录文本或真实密钥。完成以下断言：
  - `eight settings categories expose only existing capabilities`：八个分类均可点，只有当前页挂载；云服务有AI标题而中文输入不再有；统计有两种清理而通用没有；不出现高级/关于/隐私开关。
  - `AI drafts survive navigation without save consent or secret echo`：输入替换密钥和未保存 endpoint，离开再返回仍保留草稿；configureAi/授权调用数不增加，切页不能重读；已有保存错误在其他八页仍能看到，文本中不出现测试替换密钥。
  - `statistics confirmations expire on navigation and state changes`：两个动作分别走确认，统计→词库→统计后旧确认不可用；请求后 settings/library/operation/learning 变化也不可用；清统计不清个人表达，反向亦然。
  - `voice page is read only and category navigation preserves the reported state`：fixture 可注入既有 VoiceState 的 capturing/failed/completed（带ticket）状态；打开设置后记录一次基线，切语音/其他页不增加 start/finish/cancel/close/confirm 调用，展示人类可读状态与availability/error，不产生插入。另保留现有真实 Workbench 的开始→结束→预览→显式插入回归。**打开设置/转移窗口焦点仍走既有 native focus_lost 边界**；若该边界使语音结果失效，不为本测试恢复旧ticket、绕过安全门或承诺跨焦点保留录音。这里保证的是类别导航只读，不改变原窗口生命周期。
  - 所有旧 `Chinese input exposes ... AI` 与“five categories”测试改到 cloud/八分类，但不删实际断言；保持 keep/replace/clear、exact-purpose/origin 授权、失败发送关闭等生产 native 测试。

```ts
await app.press("设置分类：云服务");
expect(app.texts()).toContain("AI 与云服务");
const before = calls(app, "configureAi").length;
await app.press("设置分类：统计");
await app.press("设置分类：云服务");
expect(calls(app, "configureAi").length).toBe(before);
expect(calls(app, "reloadConfig").length).toBe(0);
```

统计确认测试从现有 destructive confirmations 测试改写真实动作/标签，不新增与产品不同的假确认控件。失败反馈测试继续区分普通资源“已生效但未保存”与AI发送关闭，不能统一成一个状态。

- [x] **Step 2: 运行红测。** `& $nsh test nsh/desktop/Preferences.test.tsx`、`& $nsh test nsh/desktop/voiceWorkbench.test.tsx`。预期缺分类/错误页归属/缺只读状态失败。
- [x] **Step 3: 实施页面迁移与 voice prop。** 不复制 aiSettingsSection、确认状态或语音控制器；导航只改本地 category，并维持已有确认失效、capture release/remount、重新进入设置生命周期。关键保存错误保持页外可见。
- [x] **Step 4: 运行绿测。** 上述两文件以及 `& $nsh test nsh/desktop/Workbench.test.tsx`、`& $nsh test nsh/desktop/workbenchController.test.ts` 全部通过；检查八套方案、十一 fuzzy、5–8与1–4合法值、字典更新/待采用显示的已有测试未被漏跑。
- [x] **Step 5: 提交。** 显式暂存上述五文件；`git commit -m "feat(nsh): organize preferences into eight categories"`。

## Task 5: 完成 B 设置布局、原生控件与焦点验收

**Files:** Modify/Test `nsh/desktop/Preferences.tsx`、`nsh/desktop/Preferences.test.tsx`；仅在实际遇到字段主题缺口时调整 `nsh/shared/theme.ts` 和对应 theme 测试，不新增未使用 token。

**Interfaces:**
- 使用 Task 1 语义主题，侧栏选中块+3宽起始边标、正常文字，分类 `accessibilityState={{ selected: ... }}`；保留系统焦点或提供 focusStyle，不用 selectionBackground 充当全部设置语义。
- 宽侧栏采用192、正文最大宽640作为设计区间内起点；断点仍 `<760`。窄窗顶部分类换行、字段纵向，长错误/路径换行，滚动内容不盖关闭/重读操作。
- 八套方案控件首选现有 `nsh/base` Select：`items: { value: string; title: string }[]`、受控 `value`，`onChange(event: { value: string | null }): void`；只有非null有效现有 code 才走原 `onApply`。页面可见 label 和 accessibilityLabel “输入方案”，禁用 cleanable；保持 `schemeCode`、typed host回值与单次提交。
- 若原生 Select 无法完成键盘选择/选中朗读，**不采用它**，保留既有八个可访问选择按钮，记录最小复现与理由。不同时维护两套运行时可切换实现，不升级 NSH。宽度继续 Slider；2–5项继续可见选项。

- [x] **Step 1: 写交互/布局红测。** 扩充现有窄/宽、切页、合法值测试，不复制实现：
  - `restraint settings keep eight categories usable across the 760 breakpoint`：1000、760、759、640宽，八分类均可操作；切页后原页保存/确认控件不再 shows、不可按；配置与组合不变，返回正确页。`setViewport` 改宽不重置当前页。
  - `scheme choice commits once and displays the host returned scheme`：八套 code 全覆盖；选一个方案仅一 typed apply，returnedSettings 指向另一个则展示后者；null不提交。采用 Select 后以该控件的真实键盘操作测试，不只直接调用回调；若回退按钮，保留现有按钮测试和原生键盘证据。
  - `IME composition Enter in an AI draft never saves or grants`：在云服务可见输入框用 `app.compose(selector, text)`，再模拟其组合内 Enter；configureAi/consent计数不增加。headless compose 不能表达组合内按键时保留“不自动submit”的组件测试，并将组合内 Enter 标为原生必验，不能伪造覆盖。
  - `theme and category navigation preserve values and pending errors`：浅/深动态切换与长路径/多行保存错误在640、1000均可发现；分类与草稿保留。可见 label 不靠 placeholder，图标有标签，禁用翻页可由 `app.enabled` 验证。

- [x] **Step 2: 运行红测。** `& $nsh test nsh/desktop/Preferences.test.tsx`。失败必须对应本任务的新断言；不为截图尺寸制造不稳定像素 golden。
- [x] **Step 3: 实施分组、留白、导航与控件。** 保留 production 组件的 Switch/Slider/Button 行为，表单正文13–14、页标题22、组标题14、行距12、组距24作为起点。样式对象使用响应式主题，不新增DOM/CSS/媒体查询。隐藏页卸载；焦点使用当前后端可验证的原生行为，必要时移至新页标题/首控件，不加全局键盘监听。
- [x] **Step 4: 运行绿测与原生采用门。** `& $nsh check nsh/desktop`、`& $nsh test nsh/desktop/Preferences.test.tsx`，再 `& $nsh test nsh/desktop/Preferences.test.tsx --target windows`。以生产 Workbench fixture 验证 Select（或回退按钮）的 Tab/箭头/Enter/Escape、选中状态、切页后焦点；后台语音不因导航改变。读屏/系统高对比若不可用明确留未测，不能由生成类型推断支持。
- [x] **Step 5: 提交。** 显式暂存本任务文件；`git commit -m "feat(nsh): apply restrained adaptive preferences styling"`。

## 集成验证与交付门（不是新增功能任务）

- [ ] 运行 `& $nsh check nsh/desktop` 与 `& $nsh test nsh/desktop`，保留完整日志于仓外；应覆盖 theme、layout、Preferences、Workbench、voice、DictionaryUpdates、native、workbenchController，不能只报告过滤子集。
- [ ] 从 `platform-only/windows` 包目录执行 `cargo test --all-targets`，确认真实 host/AI发送门/字典采用的既有回归通过；不从根运行其他仓库的 Bun 测试，不因只改UI省略既有native契约。
- [ ] 准备隔离测试配置/下载资源，不覆盖用户真实 `config.json`。打真包前使用已发布的 HTTPS `LINGXI_DICTIONARY_CHANNEL_URL`，从 worktree 根执行 `& ./nsh/desktop/scripts/build-windows.ps1`。此脚本无参数，缺真实渠道会明确报错；缺渠道时记“打包阻塞”，不得填假URL或内置词库绕过。
- [ ] 预期包 `nsh/desktop/.nsh/out/lingxi-desktop/lingxi-desktop.exe`。在仓外证据目录记录 commit、NSH/OS版本、`Get-FileHash -Algorithm SHA256`、渠道/资源版本（无凭据）、日志与截图路径。包资源校验必须由脚本通过，不因能打开窗口就跳过。
- [ ] 真包按 **1000×800、640×800**、可用 **100/150/200%** 缩放分别操作：横/竖、首/中/末页、展开/收起、长候选/Emoji/两AI、八分类、长路径与错误换行、浅/深切换；尾箭头不盖字、选中/禁用/焦点可辨。尺寸是逻辑窗口目标，截图像素不得直接当CSS/逻辑坐标。
- [ ] 键盘实际走 Tab/数字/Space/Enter/Shift/Caps Lock、双拼 raw Enter 与主动选词学习；云端关闭/离线时 L1 可用。fixture 可验证故障状态，但真实AI调用只有既有授权/隔离凭据充分时才运行，不在此计划索取或写入密钥。
- [ ] 读屏检查分类selected、尾按钮expanded/disabled、Select选中/关闭后的焦点、隐藏页不遍历；系统高对比与实体键盘分别记录。无环境则各项写“未测/阻塞”，不得整体称原生验收通过。VM真人语音/麦克风保留本轮既有豁免，但语音页不产生副作用的自动化仍必跑。
- [ ] 按选择的执行方式做独立审查：Native 为所有任务完成后一个新上下文的强模型整分支 review；Subagent-driven 为每任务实施/审查及末尾整分支 review。失败修复后重跑所涉与整体回归，不以审查替代测试。
- [ ] 更新本计划勾选与证据索引，列明失败、未测、回退控件理由、未修改平台/协议/配置；用户未授权发布、推送、合并，本轮不执行这些动作。

## 计划自审记录

- 设计 §§5–6 对应 Tasks 1–3；§7 对应 Tasks 4–5；§8 中立主题与无宿主依赖约束对应 Task 1/文件地图；§9 原生采用门在 Tasks 3/5；§10 全量回归与真包证据在交付门。
- 五个 Review Focus 均有明确拥有者和测试；样稿十分类、隐私开关、数字输入框未进入产品任务。复核了280宽预算（50字宽才构成三格到两格的边界）；八个长L1加两AI通过显示宽度分配在五行内保留，不增加行数。语音只读测试不覆盖或削弱既有窗口失焦撤销。
- 已核对生成类型中的 Select onChange、setColorScheme、setViewport、compose、enabled、viewStyle；不假定有DOM、焦点树查询或矩形查询API。viewStyle只提供背景/透明度，几何、读屏与真实焦点留原生验收。
- 签名一致：CandidateView 的 preeditText 由 Workbench 提供；voice 只读prop使用既有 VoiceState；layout新增firstRowTrailingWidth默认0；activeTheme保持签名但消费变响应式。
- 计划是待执行要求，不是已通过的测试报告。当前只完成文档规划；产品实现、原生实验、打包与上述验收尚未运行。
