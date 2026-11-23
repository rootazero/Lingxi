# NSH 偏好设置紧凑表单 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 Windows NSH 通用页改为可键盘操作的紧凑设置行，减少重复状态，不改变设置能力与保存行为。

**Architecture:** 修改现有 `Preferences.tsx`，复用已绑定的主题、设置状态和 `applySettings(next: DesktopSettings)`；测试复用直接挂载偏好设置和工作台的 fixture。不依赖 TSF 计划。

**Tech Stack:** TypeScript/TSX、NSH `=0.6.0`、NSH test、Windows 原生运行。

**Spec:** [`docs/superpowers/specs/2026-11-23-windows-settings-tsf-visual-refinement-design.md`](../specs/2026-11-23-windows-settings-tsf-visual-refinement-design.md)，§1、§2、§4 偏好设置。

## Global Constraints

- Windows 标题栏与现有八个分类、顺序不变；具体控件改造限通用页，其他页只沿用共同标题/主题，不重新组织。
- 每页候选 `5–8` 个；主动选词调频 `1–4` 次；只提交用户合法选择，展示现有 host 返回的状态。
- 不改 config 字段、工作台候选 UI、typed host、授权/错误流程或系统 TSF 设置。NSH 固定 `0.6.0`。
- 使用 `using-git-worktrees` 隔离代码实施；以下命令由 worktree 根运行。不把 headless 或夹具截图当原生结果。

## Review Focus

1. host 返回不同值：选择 `3` 次只应用一次，返回 `2` 时展示 `2 次`。
2. 写失败或启动只读：遵守 fixture 既有行为，不显示虚假的成功状态。
3. 光标浏览选项、Esc 和原值：都不提交；关闭后键盘焦点可继续移动。
4. 窄窗重排或主题变化：分类、实际值和错误可见且不重置。
5. 暂停学习状态：可经名称与 on/off 状态读出，不靠重复文本或仅靠颜色。

### Task 1: 通用页紧凑设置行

**Files:** Modify `nsh/desktop/Preferences.tsx`；Test `nsh/desktop/Preferences.test.tsx`、`nsh/desktop/Workbench.test.tsx`。保留 `nsh/desktop/theme.ts` / `nsh/shared/theme.ts` 已有语义角色；只在确实缺少必要主题角色时增加。

**Interfaces:** 消费 `DesktopSettings` 的 `pageSize`、`selectionThreshold`、`learningPaused`，复用现有 `applySettings(next: DesktopSettings)`。新增 `GeneralNumberChoice(field: { label: string; value: number; values: readonly number[]; unit: "个" | "次"; onPick: (value: number) => void }): JSX.Element`，仅在 `generalPage()` 使用。保留 `SettingsSwitch`、`choiceButton` 的其他调用。

- [ ] **核对基线。** `nsh check nsh/desktop`、`nsh test nsh/desktop/Preferences.test.tsx`、`nsh test nsh/desktop/Workbench.test.tsx`；记录真实 Windows 命令、版本和失败，不将旧失败算本任务完成。
- [ ] **写红测。** 扩展现有通用页/保存路径测试：`general settings show compact choices and one learning label` 断言闭合时显示 `每页候选数`/`8 个` 与 `主动选词调频次数`/`1 次`，未展示所有选项，没有 `暂停学习：否`；打开选择器后 5–8 个、1–4 次分别全部可选，Escape 与选择当前值的 apply 计数为 0。保留 `selection threshold submits once and renders the host-returned value` 的 `count: 1`、写入 `3`、返回并显示 `2`；更新 `pageSize` 和暂停学习的失败断言，而不是删掉旧覆盖。窄/宽夹具保留当前分类与值，错误不会随重排或配色消失。
- [ ] **运行红测。** `nsh test nsh/desktop/Preferences.test.tsx`；确认是紧凑控件与新展示缺失导致失败，而非测试编译失败。
- [ ] **实施。** `generalPage()` 排成「候选」「学习」两组，沿用主题正文 13–14、组标题约 14、约 12 的行距；窄窗 `<760` 宽排不下时堆叠标签和控件，滚动行为不变。用 `nsh/base` 的受控 `Select`（`items` 的 `value/title`、`value`、`onChange`、`accessibilityLabel`，不启用清除），将字符串只映射回 `values` 内的非当前值。保留下次组合生效提示、实际 AI 状态与失败消息。「暂停学习」的可见标签/开关沿用当前 handler，去掉重复是/否。如果 Windows 0.6.0 的 Select 无法通过下面的采用门，记录复现，改用一个可聚焦的展开按钮加行内原有可访问选项；Esc 关闭、切页卸载、关闭后焦点返回按钮，不同时保留两套运行时选择逻辑。
- [ ] **验证 & 原生采用门。** `nsh check nsh/desktop`、`nsh test nsh/desktop`、`nsh test nsh/desktop/Preferences.test.tsx --target windows`。在实际 NSH 窗口以 Tab/方向键/Enter/Escape、鼠标操作两组合法边界值、暂停学习、分类和缩放；读屏核对名称/值/选中或 on/off；浅/深、宽/窄保存截图并检查无溢出。用隔离配置运行，不覆盖用户真实配置；模拟保存失败保留原契约。无法测的项明确记录为未验，不以组件断言代替实际读屏或窗口结果。
- [ ] **提交。** `git add -- nsh/desktop/Preferences.tsx nsh/desktop/Preferences.test.tsx nsh/desktop/Workbench.test.tsx`（如用到附加主题文件，显式追加）并 `git commit -m "feat: compact Windows preferences controls"`。记录截图与测试结果，按范围只合回已验证改动。
