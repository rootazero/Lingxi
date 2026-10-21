# Lingxi Bug Investigation Summary
*Generated: 2026-10-21*

## Reported Issues

### Bug 1: 设置UI每页候选数选择无效
**User report**: 在设置UI中修改每页候选数后，实际输入时候选数没有变化。

**Investigation findings**:
- Code flow: PreferencesWindowController.pageSizeChanged → updateConfiguration → configStore.save → bridge.setPageSize
- Config file: `~/Library/Application Support/Lingxi/config.json` contains `"page_size": 6` (not default 45)
- FFI capabilities: `runtimeCapabilities()` returns `true` for `pageSize` (static linkage, commit 67873b7)
- Rust implementation: `lx_host_set_page_size` is exported and correctly implements range check (1..=64), state update, and publish
- Unit tests: PreferencesBindingTests passes (19 tests, 0 failures)

**Root cause hypothesis**:
1. Either the FFI call `bridge.setPageSize` is not actually invoked (despite capabilities=true)
2. Or the page size change is applied to the host but not reflected in actual candidate display
3. Or there's a timing issue where the page size is reset after being set

**Next steps**:
- Add logging/breakpoints to verify `bridge.setPageSize` is called and returns OK
- Test with actual input to verify candidate count changes
- Check if host recreation (activation switch) picks up the saved page_size value

---

### Bug 2: 词库管理无管理功能
**User report**: 设置UI词库管理页没有导入导出入口，没有已有词库选择框。

**Investigation findings**:
- PreferencesWindowController.swift line 174: "词库管理（导入 / 切换 / 删除）当前未实现"
- This is explicitly marked as NOT IMPLEMENTED in code

**Status**: This is a **missing feature**, not a bug. Implementation requires:
- 基础词库管理：必须有且只有一个基础词库
- 扩展词库管理：可以选择多个扩展词库
- 导入导出功能：分基础词库和扩展词库分别进行
- UI controls: 词库选择框、导入/导出按钮、词库列表

---

### Bug 3: 翻页键行为与预期不符
**User report**: "输入后无法通过`]`键展开翻页，也不能通过`[`键收笼翻页"

**Investigation findings**:
- Specification (v2 spec docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md):
  - `[` (leftBracket) → 展开横向候选框；已展开时向下翻页
  - `]` (rightBracket) → 收拢横向候选框；已收拢时按状态规则向上翻页
- Code implementation (KeyEventNormalizer.swift):
  - `leftBracket` (keyCode 33) → `.candidateExpand`
  - `rightBracket` (keyCode 30) → `.candidateCollapse`
- PreferencesWindowController UI text: "`[` 展开 / `]` 收起"

**Root cause**: User expectation is **inverted** from spec. User thinks `]` should expand, but spec says `[` expands.

**Actual problem to investigate**: User says "无法通过`]`键展开翻页" — this might mean:
1. User misunderstood which key should expand (expects `]` but spec says `[`)
2. OR: Neither `[` nor `]` is working at all (event not handled)
3. OR: The expand/collapse action itself doesn't work (no visual change)

**Next steps**:
- Test actual input: verify `[` triggers expand and `]` triggers collapse
- Check if expand/collapse visual behavior works correctly
- Verify keyboard events are properly routed to KeyEventNormalizer

---

### Bug 4: 输入框显示不稳定
**User report**: "输入框显示不稳定，有时候会消失，尤其是输入第一个字不显示，或者在capslock切换后会偶尔消失"

**Investigation findings**:
- Candidate panel visibility is managed by CandidatePanelController
- V2 publication flow: trackBPublishV2 validates geometry, frame, and publishes to panel
- Caps Lock: May trigger input mode switch or composition state changes

**Root cause hypothesis**:
- Race condition in panel show/hide logic
- Caps Lock switching causes composition reset that hides panel
- First keystroke composition state not properly established
- Panel visibility tied to composition state but state machine has gaps

**Next steps**:
- Review CandidatePanelController show/hide logic
- Check Caps Lock handling in InputController
- Add logging for panel visibility state transitions
- Test: type first character, switch Caps Lock, observe panel visibility

---

## Priority

1. **Bug 1** (High): Core functionality — page size setting not working affects usability
2. **Bug 4** (High): Core functionality — unstable candidate panel is critical UX issue
3. **Bug 3** (Medium): Needs verification — may be user misunderstanding or actual handler issue
4. **Bug 2** (Low): Feature request, not a bug

## Recommended Approach

1. Add comprehensive logging to page size change flow (Bug 1)
2. Add logging to candidate panel visibility logic (Bug 4)
3. Perform real input testing with logging enabled
4. Based on logs, identify and fix root causes
5. Bug 3: Verify keyboard event handling works, update UI text if needed
6. Bug 2: Create feature request ticket, not part of this bugfix session
