# Task 3: 收起态原生近似视觉收尾报告

**日期**: 2026-10-11  
**状态**: ✅ 完成  
**工作树**: `Lingxi-nav-bundle-closeout` @ `impl/macos-nav-bundle-closeout`

## 执行摘要

完成 Task 3 收尾：修复测试字体不匹配导致的 27 个失败，验证所有 PanelGeometryTests 和 NavigationTests 全绿（195 tests, 0 failures）。

## 问题根因

`StableNumberColumnTotalTests` 使用 `view.theme.font`（16pt 候选字体）计算编号列预期宽度，但生产实现已在 Task 3 中切换为 `view.theme.numberFont`（9pt 等宽数字），导致：
- Expected: 16pt font → ~16 像素宽
- Actual: 9pt digits-only font → ~12 像素宽
- 27 个断言失败

## 修复范围

### 修改文件
`apple/macos/Tests/PanelGeometryTests/StableNumberColumnTotalTests.swift`
- Line 42: `let font = view.theme.numberFont`（原为 `view.theme.font`）
- Line 77: `font: view.theme.numberFont`
- Line 96: `font: view.theme.numberFont`
- Line 99: 保持 `view.theme.font`（候选文本宽度断言正确使用候选字体）

### 审查其他测试
- ✅ `PerRowNumberingTests.swift`: 已正确使用 `view.theme.numberFont`
- ✅ `CollapsedPanelVisualTests.swift`: 已验证 `numberFont.pointSize == 9` 且无句点
- ✅ `StableNumberMetricsTests.swift`: 无字体相关断言

## 验证结果

```
PanelGeometryTests: 131 tests, 0 failures (0.129s)
NavigationTests: 64 tests, 0 failures (34.598s)
Total: 195 tests, 0 failures
```

输出已保存至 `.local/native-ui-task-3/green-final.log`。

## 契约符合性

Task 3 生产实现：
- ✅ 编号使用 9pt 等宽数字字体（`CandidateTheme.numberFont`）
- ✅ 无句点后缀（`StableNumberMetrics.label(absolute:)` 返回纯数字）
- ✅ 收起态尺寸 398×29
- ✅ 主题角色符合原生近似（§10.2–§10.3）
- ✅ 行内 / 页内 1–9 固定编号

测试现已与生产契约完全对齐，无需弱化任何断言。

## 后续步骤

1. Stage 所有 Task 3 相关修改（产品 + 测试 + report + ledger）
2. Commit: `feat: draw native-like collapsed candidate panel`
3. 验证 `git status` 完全 clean
