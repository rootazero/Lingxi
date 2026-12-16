# Mobile keyboard gestures Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** 实现两端七项操作和方案 A。

**Architecture:** 触摸层负责按下、滑动、抬手和取消，输入层负责选词、编辑和大小写，宿主设置沿既有存储路径传递。

**Tech Stack:** UIKit / Swift、Android IME / Kotlin

**Spec:** docs/superpowers/specs/2026-12-16-mobile-keyboard-gestures.md

## Global Constraints

Shift 双击 300 ms，双空格同一时限。两个开关默认开。不保存输入内容。

## Review Focus

- 选词后空格不替换候选。
- 失焦取消退格。
- 滑出键盘取消临时层。
- 组合拖动不上屏。
- 邮箱禁用自动大写和双空格替换。

### Task 1 Android
- [x] 在 app/src/test/java/dev/lingxi/android 添加状态与上述边界测试，用 ./gradlew :app:testDebugUnitTest 验证失败。
- [x] 在 KeyboardView.kt、KeyboardLayout.kt 和 LingxiInputMethodService.kt 接入触摸、Shift、文本编辑和取消，在 SettingsActivity.kt 加入两个布尔开关。
- [x] 运行 :app:testDebugUnitTest :app:assembleDebug，审阅差异并提交。

### Task 2 iOS
- [x] 在 apple/ios/Tests/LingxiKeyboardTests 和布局测试中锁定上述边界，运行 swift test 验证失败。
- [x] KeyboardRootView 路由长按和滑动，KeyboardInteractionRouter 处理大小写和临时层，KeyboardSession 与 TextDocumentProxyAdapter 校验文本上下文，SettingsModel 与设置页传递两个开关。
- [x] 运行 swift test 和模拟器构建，检查差异并提交。
