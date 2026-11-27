# Windows Workbench L2 追加布局 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 工作台收到 L2.A 后保留原 L1 首行；只扩展 AI 槽或另设补充行，不挪动 L1。

**Architecture:** `layoutCandidates` 先计算纯 L1；追加布局仅装箱已验证 AI 槽，并返回额外行和面板宽度。工作台沿用现有 generation、token 和 L2.B 提交/渲染契约；本计划不依赖 TSF 改造。

**Tech Stack:** NSH/TypeScript、现有 Windows 桌面 Rust 桥（仅布局几何所需）、NSH mounted/native tests。

**Spec:** [`2026-11-25-windows-tsf-candidate-layout-local-l2-design.md`](../specs/2026-11-25-windows-tsf-candidate-layout-local-l2-design.md) 的 L2 摆放与 Workbench 适用条款。

## Global Constraints

- 横排收起基于纯 L1 行，右侧最多 2 个带星标的 L2；宽度只扩到工作台实际可用边界，放不下的 AI 独立一行。展开与竖排不把 AI 混进 L1 行。
- 不改变工作台已有 L2 权限、provider、持久化、模型、正常 L1 分页、L2.B 的 token 路由或其他平台代码。已验证的 L2.B 可以改变 L1 显示顺序，但 L2.A 追加不得额外改变任何 L1 项。
- 用项目已验证的 `nsh` 绝对路径，从仓库根执行命令；每次提交先 `git diff --check`，只暂存相关文件。

## Review Focus

- 两个 AI 在窄窗口只剩部分空间：已有 L1 坐标、数字和首行统计保持不变（任务 1）。
- 面板宽度被运行时调整：重新装箱不得转移正在使用的 token 或提交到旧 generation（任务 2）。
- AI 到达晚于展开或翻页：保留 L1 可见性及已有授权行为（任务 2）。
- 竖排 8 项后两个补充槽，不能让原最后一项消失（任务 1、2）。
- 键盘与读屏能找到 AI、读出星标语义，但不得改写 L1 数字（任务 2、3）。

---

### Task 1: 建立可测的纯追加布局

**Files:** `nsh/desktop/candidate/{candidate-layout.ts,candidate-layout.test.ts}`。

**Interfaces:** 新增 `appendCandidateSupplements(input: CandidateSupplementInput): CandidateSupplementLayout`。输入含 `baseline: CandidateLayoutResult`、`supplements: readonly CandidateLayoutItem[]`（负索引 namespace）、`orientation: CandidateOrientation`、`expanded: boolean`、`maxPanelWidth: number`；返回 `panelWidth: number`、`rows: readonly CandidateLayoutRow[]`（原 L1 行，允许追加 AI 到第一行尾，不动原 cell）、`supplementRow?: CandidateLayoutRow`。保持 `layoutCandidates` 纯 L1。

- [ ] 写 `supplements_preserve_original_cells_ordinals_and_measured_widths`：对宽面板、恰好只放一个 AI 和两个都溢出的预算断言 L1 cell 前缀逐项相同、扩宽 `<= maxPanelWidth`、AI 顺序及唯一性不变；计算右边 chevron 预留后再判定。加入零项、AI 单项超宽、竖排原 8 行与展开原 5 行全部保留的断言。
- [ ] `nsh test nsh/desktop/candidate/candidate-layout.test.ts`；先用临时透传 baseline 的新入口复现红测，缺符号不是最终红测证据。
- [ ] 实现独立追加：收起横排从真实首行已占宽度起，再预留固定 tail control 与 gap；把最大可放的 AI 连续前缀接在 L1 后，余下按原顺序放在 L1 底部的独立行；单个过宽补充只在自己区域截断，剩余空间不足显示可用词格时省略，绝不改变 L1 几何。展开/竖排直接走同一独立行预算。
- [ ] 重跑测试与 `nsh check nsh/desktop`；提交 `feat: calculate Workbench supplements without displacing L1`。

### Task 2: 接到真实 Workbench 与候选交互

**Files:** `nsh/desktop/{CandidateView.tsx,Workbench.tsx,CandidateView.fixture.tsx,CandidateView.test.tsx,Workbench.test.tsx}`；若当前 NSH 不提供已验证的内容宽度观测，用 `nsh/desktop/src/{lib.rs,window_input.rs}`、`nsh/desktop/native.ts` 的现有自有窗口桥增加仅含数值的几何读取。

**Interfaces:** 给 `CandidateView` 增加 `availablePanelWidth?: number`；该值为当前工作台候选容器的可用 DIP（窗口内容减真实横向 inset），重算依赖其变化。若可用宽度小于配置宽度，先裁纯 L1 基线，加入 AI 后不得再改变该基线。保持 `onFirstRow(generation: number, count: number)`、`onSelect(index: number)` 与 `onSelectAi(token: string, generation: number)` 不变。没有可靠宽度时按纯 L1 宽度追加，不猜 800 或屏幕宽。

- [ ] 写 `ai_delivery_keeps_pure_l1_row_count_numbers_and_original_click_targets`、`resize_and_generation_change_never_select_an_old_ai_token`：挂载对比发送 AI 前后 L1 的编号、顺序及 `onFirstRow` 值；缩窄后只有 AI 转行，再换 generation/后页时旧按钮不提交；当前 AI 只走其 token。验证展开、竖排、零/一/二个补充和刷新后的辅助文字。使用 NSH 的焦点/按键测试确认焦点可按显示顺序到达 AI 按钮、Space 激活按钮，候选区外仍按原工作台键路由。
- [ ] `nsh test nsh/desktop/CandidateView.test.tsx` 与 `nsh test nsh/desktop/Workbench.test.tsx`；旧视图应在首行 L1 丢失、竖排插队或溢出预算失败。
- [ ] 让 `CandidateView` 先产生纯 L1 布局，调用任务 1 算法；移除 AI 的 prefix shrink、共享压缩和竖排中段插入。`canExpand` 使用 L1 可达数量，不受 AI 行计数影响；chevron 跟随扩宽后右缘。星标和读屏名称保持可见语义、全部按钮按显示顺序组装。保留现有 L1-only 展开可达性机制，以相同基线校验 0–2 个 AI；不为 AI 分配 L1 数字快捷键。
- [ ] 把真实容器布局预算传入：优先使用当前 NSH 已支持的窗口尺寸事件；若不存在，验证同进程自有 HWND 后取客户区/DPI，仅在 resize / DPI 变化刷新，不由键输入同步查询。不更改其他平台和 provider。尚无可靠窗口预算时守住纯 L1 宽度，原生工作台交付前必须测出动态预算路径。
- [ ] `nsh check nsh/desktop`、`nsh test nsh/desktop`；若加入 Rust 几何桥，同时运行 `cargo test --manifest-path nsh/desktop/Cargo.toml --locked`。提交 `fix: append Windows Workbench L2 after the measured L1 row`。

### Task 3: 验证真实 NSH 工作台

**Files:** `nsh/desktop/NativeUi.test.tsx`，`docs/superpowers/verification/2026-11-25-windows-workbench-l2-presentation.md`。

**Interfaces:** 套用实际 CandidateView fixture 和工作台原生打包路径；证据不要当作系统 TIP 验收。

- [ ] 补 `native_candidate_supplement_overflow_keeps_l1_accessible`：窄宽下比较 L1 可访问项集合和首行几何，AI 名称、焦点顺序、Space 与点击走 token；条件不满足时失败而非只截图。`nsh test nsh/desktop/NativeUi.test.tsx --target windows` 需当地实际 Windows backend。
- [ ] 在原生工作台缩放窗口，记录横排收起、展开、竖排的 0/1/2 个补充、普通选择和旧 token 无效；检查已置换候选星标及其原首选仍可达。若使用合成输入，注明仅为呈现测试，不报告模型效果。
- [ ] 按真实观测写收据，分别列 headless、native test 和人工/真实窗口验证，不以 headless 顶替可访问性；提交 `test: verify Windows Workbench supplement layout natively`。
