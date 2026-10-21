# Lingxi Bug 调查报告 (2026-10-21)

## 概述

用户报告了4个bug，经过代码分析和qingjian参考实现对比，已定位3个bug的root cause，1个需要实测验证。

---

## Bug 1: 每页候选数设置无效

### 症状
用户在设置UI中修改每页候选数，但实际输入时候选数量没有改变。

### Root Cause
`apple/macos/Sources/InputController/PreferencesWindowController.swift:109-111`:
```swift
if let bridge = InputController.active?.bridge, bridge.runtimeCapabilities.pageSize {
    _ = try bridge.setPageSize(UInt32(pageSize))
    appliedNow = true
}
```

**问题**: `InputController.active`在输入法未激活时为`nil`，导致：
1. 设置保存到`config.json` ✓
2. FFI调用`bridge.setPageSize`被跳过 ✗
3. 设置要等下次激活才生效

### 修复方案

**方案A (推荐)**: 改为立即应用 + 持久化，不依赖active状态
```swift
// 1. 先持久化
var updated = try configStore.load()
updated.candidatesPageSize = pageSize
try configStore.save(updated)

// 2. 如果有active的controller，立即应用
if let bridge = InputController.active?.bridge, bridge.runtimeCapabilities.pageSize {
    _ = try bridge.setPageSize(UInt32(pageSize))
}

// 3. 显示反馈
configStatusLabel.stringValue = "已保存，\(appliedNow ? "立即生效" : "下次激活后生效")"
```

**方案B**: 提示用户需要重新激活
- 不推荐，用户体验差

### 验收标准
1. 打开设置窗口，输入法未激活
2. 修改每页候选数为3
3. 激活输入法，输入"nihao"
4. 验证候选框每页显示3个候选词

---

## Bug 2: 词库管理无功能

### 症状
设置UI词库管理页面空白，没有导入导出入口，没有已有词库选择框。

### Root Cause
`apple/macos/Sources/InputController/PreferencesWindowController.swift:318-321`:
```swift
private func setupLexiconManagementTab() {
    // TODO: 实现词库管理功能
    // 当前未实现
}
```

**这不是bug，是缺失功能**。

### 需求规格

根据Lingxi词库架构：
1. **基础词库**: 必须有且只有一个
2. **扩展词库**: 可以选择多个

#### UI设计
```
┌─ 基础词库 ────────────────────────────────┐
│ 当前: lingxi-base-v1.dict                 │
│ [导出...] [替换...]                       │
└──────────────────────────────────────────┘

┌─ 扩展词库 ────────────────────────────────┐
│ ☑ tech-terms.dict                        │
│ ☑ names.dict                             │
│ ☐ medical.dict                           │
│ [添加...] [移除] [导出所选...]            │
└──────────────────────────────────────────┘
```

#### 功能需求
- 基础词库导出: 导出当前基础词库到文件
- 基础词库替换: 导入新的基础词库（验证格式后替换）
- 扩展词库添加: 导入扩展词库（可多选）
- 扩展词库移除: 从列表中移除（不删除文件）
- 扩展词库启用/停用: 通过checkbox控制
- 导出所选扩展词库: 导出选中的扩展词库

### 优先级
**P2** - 这是增强功能，不是bug修复。先修复其他3个bug。

---

## Bug 3: 翻页键无效

### 症状
输入后无法通过 `]` 键展开翻页，也不能通过 `[` 键收笼翻页。

### 代码分析

#### 键位映射 (正确)
`apple/macos/Sources/Keyboard/KeyEventNormalizer.swift`:
- `leftBracket` (keyCode 33, `[`) → `.candidateExpand`
- `rightBracket` (keyCode 30, `]`) → `.candidateCollapse`

#### 事件路由 (正确)
`apple/macos/Sources/InputController/InputController.swift`:
```swift
case .candidateExpand: return navigate(.moveExpand(nowMs: nowMs))
case .candidateCollapse: return navigate(.moveCollapse(nowMs: nowMs))
```

#### 面板处理 (正确)
`apple/macos/Sources/CandidatePanelController/CandidatePanelController+Navigation.swift`:
```swift
case .expand: panel.expandCandidates()
case .collapse: panel.collapseCandidates()
```

### 规范对照
`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md §6.1`:
- `[` (leftBracket) = 展开
- `]` (rightBracket) = 收起

**用户报告与规范冲突**: 用户说"`]`无法展开"，但规范定义`]`=收起，`[`=展开。

### 可能的问题
1. **用户理解错误**: 用户可能记反了键位
2. **expand/collapse功能本身有bug**: `panel.expandCandidates()`/`collapseCandidates()`可能未正确实现
3. **候选数不足无法翻页**: 如果候选总数≤每页数量，翻页键应该没有效果

### 验收测试计划
```swift
// 测试用例 1: 基本展开/收起
1. 输入 "zhong" (应该有很多候选)
2. 验证初始状态为收起 (只显示首行)
3. 按 `[` → 验证展开显示多行
4. 按 `]` → 验证收起回到单行

// 测试用例 2: 候选不足时
1. 输入 "a" (候选可能很少)
2. 按 `[` → 应该没有变化或显示所有候选
3. 按 `]` → 应该收起

// 测试用例 3: 翻页与展开组合
1. 输入 "zhong"
2. 按 `[` 展开
3. 按 `-` (或其他翻页键) → 验证翻页正常
4. 按 `]` 收起 → 验证回到首行
```

### 优先级
**P1** - 需要实测验证，如果确实有问题则是关键功能bug。

---

## Bug 4: 输入框显示不稳定

### 症状
输入框有时候会消失，尤其是：
1. 输入第一个字不显示
2. Caps Lock切换后偶尔消失

用户进一步澄清: **输入一个字的字母已经全了，但还是不显示，必须输入第二个字才开始显示**。

### Root Cause Analysis

#### 已修复的问题 (Part 1)
`apple/macos/Sources/InputController/InputController.swift` `displayCandidates`方法原有逻辑:
```swift
guard showsComposition, !frame.candidates.isEmpty else {
    panel.hide()
    return
}
```

**问题**: 只检查candidates，不检查preedit，导致有拼音但无候选时面板隐藏。

**修复 (已应用)**:
```swift
let hasContent = !frame.candidates.isEmpty 
    || !frame.markedText.isEmpty 
    || !frame.panelEchoText.isEmpty
guard showsComposition, hasContent else {
    panel.hide()
    return
}
```

参考qingjian (`/Volumes/TBU4/Github/qingjian/apps/macos/src/candidates/frame.rs`):
```rust
pub fn is_empty(&self) -> bool {
    self.rows.is_empty() && self.preedit.is_none() && self.trailing().is_none()
}
```

qingjian只有在**候选、preedit、trailing都为空**时才隐藏面板。

#### 尚未解决的问题 (Part 2): "第一个字不显示"

**症状详细分析**: 用户报告"输入第一个字的拼音已经完整(如'ni')，但候选框不显示，必须输入第二个字(如继续输入'hao')才显示"。

**两个可能的root cause**:

##### 假设A: Generation未推进导致Frame未被消费

`apple/macos/Sources/InputController/InputController.swift` `process`方法:
```swift
let frame = hostContext.sync { () -> FrameSnapshot? in
    guard let frame = bridge?.process(semantic) else { return nil }
    if frame.error != nil {
        resetEngineOnHostQueue(nowMs: nowMs)
        return nil
    }
    return frame
}
guard let frame else { return false }

let changed = hostContext.sync { frameGate.shouldConsume(frame) }
guard changed else { return false }  // <-- 如果generation未推进，这里就return了！

let receipt = apply(frame: frame, client: client, enterConfirmed: isEnter)
```

`apple/macos/Sources/RustHostBridge/FrameGate.swift`:
```swift
public mutating func shouldConsume(_ frame: FrameSnapshot) -> Bool {
    if frame.error != nil {
        reset()
        return false
    }
    if frame.generation == lastGeneration {  // <-- 如果generation相同，不消费
        return false
    }
    lastGeneration = frame.generation
    return true
}
```

**问题场景**:
1. `activateServer` → `resetEngineOnHostQueue` → `bridge.process(.reset)` → 返回generation=N
2. `frameGate.reset(to: frame)` → 设置`lastGeneration = N`
3. 用户输入第一个字符 → `bridge.process(.char('n'))` → 如果返回generation=N (未推进)
4. `frameGate.shouldConsume` → 检查`frame.generation == lastGeneration` → 返回`false`
5. `process`方法在`guard changed else { return false }`处直接返回
6. **Frame根本没有被apply，displayCandidates没有被调用，面板不显示**

**Rust测试验证**:
`core/crates/ffi/tests/host.rs`:
```rust
#[test]
fn reset_empty_state_still_advances_generation_once() {
    // Reset DOES advance generation
    assert_eq!(reset.generation, generation + 1);
}
```

所以Reset会推进generation，但问题是：**第一个字符输入后generation是否推进**？

需要验证的场景:
```
Initial state: generation = G₀
Reset: generation = G₁ (推进了)
Char 'n': generation = G₂? (应该推进，但可能有bug导致没推进)
```

如果第一个字符的generation停留在G₁，那就会被`shouldConsume`拒绝。

##### 假设B: 首字符Frame内容为空

即使Frame被apply了，如果:
- `candidates.isEmpty` = true (单个'n'可能还不足以生成候选)
- `markedText.isEmpty` = true (displayPinyin为空？)
- `panelEchoText.isEmpty` = true (没有committed段？)

那我的修复仍然会hide panel。

需要检查`FrameSnapshot`的各个字段在首字符输入后的实际值:
- `preedit: [PreeditSegment]` - 应该包含"n"的segment
- `displayPinyin: String?` - 应该是"n"
- `markedText` (计算属性) - 应该是"n"
- `panelEchoText` (计算属性) - 应该是"n"
- `candidates: [CandidateItem]` - 可能为空

### 诊断方案

添加详细日志来确定是假设A还是假设B:

```swift
// 在 process 方法中添加
NSLog("[Lingxi DEBUG] process: semantic=%@, generation=%llu, lastGeneration=%@", 
      String(describing: semantic), 
      frame.generation, 
      String(describing: frameGate.trackedGeneration))

let changed = hostContext.sync { frameGate.shouldConsume(frame) }
NSLog("[Lingxi DEBUG] shouldConsume: changed=%d, candidates=%d, markedText='%@', panelEchoText='%@'",
      changed, frame.candidates.count, frame.markedText, frame.panelEchoText)

guard changed else { 
    NSLog("[Lingxi DEBUG] Frame NOT consumed - generation unchanged")
    return false 
}
```

### 临时workaround (如果是假设A)

如果确认是generation未推进的问题，可以临时workaround:

```swift
// 在 shouldConsume 中特殊处理首字符
public mutating func shouldConsume(_ frame: FrameSnapshot) -> Bool {
    if frame.error != nil {
        reset()
        return false
    }
    
    // 特殊情况: 如果frame有实际内容(preedit/candidates)但generation未推进，
    // 可能是首字符输入，仍然消费
    let hasActualContent = !frame.preedit.isEmpty || frame.candidates.count > 0
    if frame.generation == lastGeneration && hasActualContent {
        // 仍然更新generation，但允许消费
        lastGeneration = frame.generation
        return true
    }
    
    if frame.generation == lastGeneration {
        return false
    }
    lastGeneration = frame.generation
    return true
}
```

**但这个workaround有风险**: 可能会重复消费同一个frame。更好的做法是修复Rust core让generation正确推进。

### 验收标准

测试场景1: 首字符显示
```
1. 确保输入法未激活
2. 切换到需要输入的应用
3. 激活输入法
4. 输入单个字母 'n'
5. ✓ 候选框应立即显示，显示 "n" 和任何匹配的候选(如果有)
6. 继续输入 'i'
7. ✓ 候选框更新显示 "ni" 和相应候选
```

测试场景2: 无候选时显示拼音
```
1. 输入无法匹配的组合如 "xyz"
2. ✓ 候选框仍然显示，显示 "xyz" (即使没有候选词)
```

测试场景3: Caps Lock切换
```
1. 输入 "ni" (小写)
2. ✓ 候选框显示
3. 按 Caps Lock
4. 输入 "HAO" (大写)
5. ✓ 候选框应该保持显示或根据输入模式正确更新
6. 再按 Caps Lock
7. 输入 "ma" (小写)
8. ✓ 候选框正常显示
```

### 优先级
**P0** - 关键功能bug，严重影响用户体验。

---

## 修复优先级总结

1. **P0: Bug 4 (输入框显示不稳定)** - 立即修复
   - Part 1: 已修复 (hasContent检查)
   - Part 2: 需要诊断generation推进问题
   
2. **P1: Bug 3 (翻页键无效)** - 需要实测验证

3. **P1: Bug 1 (每页候选数设置无效)** - Root cause已定位，修复简单

4. **P2: Bug 2 (词库管理无功能)** - 新功能开发，优先级最低

---

## 下一步行动

### 立即 (Bug 4 Part 2 诊断)
1. 添加详细日志到`process`方法
2. 编译安装带日志的版本
3. 实测输入第一个字符，查看日志:
   - generation是否推进
   - frame内容是否为空
4. 根据日志确定是假设A还是假设B
5. 实施针对性修复

### 短期 (Bug 1 & Bug 3)
1. 修复Bug 1的即时生效问题
2. 实测Bug 3的翻页键功能
3. 如果Bug 3确实有问题，定位`expandCandidates`/`collapseCandidates`实现

### 长期 (Bug 2)
1. 设计词库管理UI
2. 实现词库导入/导出/管理功能
3. 测试多词库组合场景

---

## 参考

### 代码路径
- InputController: `apple/macos/Sources/InputController/InputController.swift`
- FrameGate: `apple/macos/Sources/RustHostBridge/FrameGate.swift`
- FrameSnapshot: `apple/macos/Sources/RustHostBridge/FrameSnapshot.swift`
- PreferencesWindowController: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- KeyEventNormalizer: `apple/macos/Sources/Keyboard/KeyEventNormalizer.swift`
- CandidatePanelController: `apple/macos/Sources/CandidatePanelController/`

### 规范文档
- v2.0 Spec: `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`
- 1018 Spec: `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`

### 参考实现
- qingjian: `/Volumes/TBU4/Github/qingjian`
  - Candidates window: `apps/macos/src/candidates/window.rs`
  - Frame: `apps/macos/src/candidates/frame.rs`

---

## 变更日志

- 2026-10-21: 初始调查完成
  - Bug 1: Root cause定位完成
  - Bug 2: 确认为缺失功能
  - Bug 3: 代码检查完成，等待实测
  - Bug 4 Part 1: 已修复hasContent检查
  - Bug 4 Part 2: 确定需要generation推进诊断
