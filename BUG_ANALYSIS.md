# Lingxi Bug Analysis 2026-10-21

## Bug 1: 每页候选数设置无效

### Root Cause
`PreferencesWindowController.pageSizeChanged` 中：
```swift
if let bridge = InputController.active?.bridge, bridge.runtimeCapabilities.pageSize {
    _ = try bridge.setPageSize(UInt32(pageSize))
    appliedNow = true
}
```

如果用户在输入法未激活时修改设置，`InputController.active` 为 `nil`，导致 FFI 调用不会执行。设置保存到 `config.json` 但不即时生效，要等下次激活才生效。

### 修复方案
1. **方案A（推荐）**：即使 `InputController.active` 为 nil，也调用 FFI（通过其他方式获取 bridge）
2. **方案B**：在 UI 提示用户"设置将在下次激活时生效"
3. **方案C**：检测到 active 为 nil 时，延迟应用直到下次激活

### 验证方法
1. 退出输入法或切换到其他输入法
2. 打开 Lingxi 设置，修改每页候选数
3. 切换回 Lingxi 输入法
4. 输入拼音，检查候选数是否立即生效

---

## Bug 2: 词库管理无功能

### Root Cause
这不是 bug，是**未实现的功能**。代码中明确标记：
```swift
// 词库管理：基础 / 扩展词库移除，扩展词库新增 + 排序。
// 当前未实现，文案标记「此项暂未接入 Runtime」。
```

### 需要实现的功能
1. 基础词库选择（有且只有一个）
2. 扩展词库管理（可选择多个）
3. 导入导出功能（分基础/扩展分别进行）
4. 词库列表显示与排序

### 实现优先级
中优先级。属于增强功能，不影响核心输入。

---

## Bug 3: 翻页键无效

### Root Cause Investigation
代码逻辑**看起来正确**：

1. **键位映射**（KeyEventNormalizer.swift）：
   - `[` (leftBracket, keyCode 33) → `.candidateExpand`
   - `]` (rightBracket, keyCode 30) → `.candidateCollapse`

2. **规范符合**（2026-10-20-keyboard-input-v2-spec.md）：
   - `[` 展开横向候选框
   - `]` 收拢横向候选框

3. **事件路由**（正确）：
   - `.candidateExpand` → `.panel(.expand)` → `panel.expandCandidates()`
   - `.candidateCollapse` → `.panel(.collapse)` → `panel.collapseCandidates()`

### 可能原因
1. 用户误解：认为 `]` 应该展开（与规范相反）
2. 实际按键未触发事件
3. `expandCandidates()` / `collapseCandidates()` 实现有问题

### 验证方法
需要实测输入法，添加日志验证：
1. 按 `[` 和 `]` 时是否触发 KeyEventNormalizer
2. `.candidateExpand` / `.candidateCollapse` 是否正确路由
3. `expandCandidates()` / `collapseCandidates()` 是否被调用
4. 候选框是否真的展开/收起

---

## Bug 4: 输入框显示不稳定 ⭐ **ROOT CAUSE FOUND**

### Root Cause
`InputController.displayCandidates` 中：
```swift
guard showsComposition, !frame.candidates.isEmpty else {
    MainActor.assumeIsolated { panel.hide() }
    return
}
```

**问题**：只要 `candidates.isEmpty`（没有候选词），候选框就会隐藏，**即使有拼音输入**。

用户输入某些字母组合时，如果词库无法匹配出候选词，候选框就会消失，用户看不到自己输入了什么。

### 对比 qingjian 实现

qingjian 的逻辑（`apps/macos/src/candidates/window.rs`）：
```rust
pub fn show(&mut self, frame: Frame, anchor: NSRect) {
    if frame.is_empty() {
        self.hide();
        return;
    }
    // ...
}

pub fn is_empty(&self) -> bool {
    self.rows.is_empty()      // 没有候选行
    && self.preedit.is_none() // 没有拼音预编辑
    && self.trailing().is_none() // 没有尾随文本
}
```

**关键差异**：qingjian 即使没有候选词，只要有 `preedit`（拼音输入），候选框仍然会显示。

### Lingxi 数据结构

`FrameSnapshot` 包含：
- `preedit: [PreeditSegment]` - 预编辑段数组
- `markedText: String` - 计算属性，从 preedit 提取 Pending/Raw 段
- `panelEchoText: String` - 面板回显文本
- `candidates: [CandidateItem]` - 候选词数组

### 修复方案

**修改 `displayCandidates` 的显示条件：**

```swift
// 修复前
guard showsComposition, !frame.candidates.isEmpty else {
    panel.hide()
    return
}

// 修复后
let hasContent = !frame.candidates.isEmpty || !frame.markedText.isEmpty
guard showsComposition, hasContent else {
    panel.hide()
    return
}
```

或更精确（三重检查，类似 qingjian）：
```swift
let hasContent = !frame.candidates.isEmpty 
    || !frame.markedText.isEmpty 
    || !frame.panelEchoText.isEmpty
```

### 验证方法
1. 输入不完整或无效的拼音组合（如 "xyz", "qwer"）
2. 检查候选框是否仍然显示（显示输入的拼音，即使没有候选词）
3. 输入 Caps Lock 切换前后，候选框是否稳定显示
4. 输入第一个字符时，候选框是否立即显示

---

## 修复优先级

1. **Bug 4（输入框显示不稳定）**：⭐⭐⭐ 最高优先级
   - 影响基本输入体验
   - Root cause 已明确
   - 修复简单（改一行条件判断）

2. **Bug 1（每页候选数设置无效）**：⭐⭐ 高优先级
   - 影响用户配置体验
   - Root cause 已明确
   - 需要设计修复方案

3. **Bug 3（翻页键无效）**：⭐ 中优先级
   - 代码逻辑看起来正确
   - 需要实测验证是否真的有问题
   - 可能是用户误解

4. **Bug 2（词库管理无功能）**：低优先级
   - 这是缺失功能，不是 bug
   - 实现工作量大
   - 不影响核心输入

---

## 下一步行动

1. **立即修复 Bug 4**：修改 `displayCandidates` 显示条件
2. **测试验证**：运行测试并实际测试输入法
3. **修复 Bug 1**：设计并实现延迟应用或其他方案
4. **验证 Bug 3**：添加日志，实测翻页键行为
5. **规划 Bug 2**：作为未来功能增强项
