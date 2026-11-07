# iOS L1 Task 8 completion record

日期：2026-11-07。本文记录 Task 8 在当前分支上的逐阶段执行结果；不是自动化绿灯、原生对齐、设备、发布或合并批准。设计与行为以 [iOS spec](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md) 为唯一真相，执行计划见 [Task 8 completion plan](../superpowers/plans/2026-11-07-ios-l1-task8-completion.md)。

**初始状态：** 当前产品实现为 `1a40a840aca51b021a3988c49afa8f970d5d6e98`；其后只有文档提交 `3e4e4760772df367d84e57af6a6e287a81cf74eb` 与本记录。三项 scoped residual correction 已有定向 RED→GREEN，但原 whole-branch/scoped review verdict 仍是 `Issues found / Needs fixes`，Task 8 尚未完成。

## 1. 固定源码身份

| 项目 | 值 |
|---|---|
| 工作树 / 分支 | `.claude/worktrees/ios-l1-keyboard` / `worktree-ios-l1-keyboard` |
| feature merge-base | `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33` |
| 当前 product source | `1a40a840aca51b021a3988c49afa8f970d5d6e98` |
| product tree | `22482146a11aeee223c16578bd0d68409d4e5621` |
| current docs HEAD | `26197673da0e724ff9ffd1cbb057c036a9701a8a` |
| current docs tree | `42dfb63de3d930fd15fb7d26f1362b39477cf5b6` |
| tracked state | 初始化核对：clean；后续每一阶段另记 exact identity |

## 2. Evidence tiers and claims boundary

- **Current-source local automation:** only results whose command, result bundle, coverage and source identity point to the current product source are current evidence.
- **Hostless/simulator:** proves selected Swift/Rust/FFI/layout behavior only; it does not prove installed keyboard, iOS 26, actual iPad runtime, native material/font parity, live VoiceOver, performance or memory.
- **Native reference:** iOS 27 baseline crops/measurements remain separate from production canvas captures; no hostless capture is a native parity waiver.
- **External/device:** requires an authorized signed/device/runtime environment and is not executed by a worker without that authorization.
- **Central verification:** `NOT_READY`, `UNMAPPED` and historical Cargo-guard uncertainty remain independent gates.

## 3. Stage results

| Stage | Status | Evidence / limitation |
|---|---|---|
| Task 1 — freeze baseline and ledger | IN PROGRESS | This record; link/diff/identity checks pending completion. |
| Task 2 — current-source local automation | NOT RUN | Must use repository Cargo guard and preserve all warnings. |
| Task 3 — boundary/warning/SourceKit disposition | NOT RUN | SourceKit messages are not compiler failures unless reproduced by Xcode. |
| Task 4 — native parity | OPEN / CONDITIONAL | V1–V6 are binding; no visual waiver. |
| Task 5 — device/runtime matrix | BLOCKED / NOT RUN | Requires authorized iOS 26/device/installed-keyboard environment. |
| Task 6 — final adjudication | NOT READY | Cannot close until evidence rows are reconciled. |

## 4. Current blockers retained

- Strict native V1–V6 remains OPEN: system icon/material/font/legend placement, prediction/toolbar and equivalent composition order, and bottom-surface differences are not all proven equal.
- iOS 26 runtime, installed keyboard, actual iPad runtime, Full Access/App Group transitions, live VoiceOver/Dynamic Type/Globe, hardware performance percentiles, extension memory/jetsam/recovery, runtime network interception and production dictionary quality remain NOT RUN.
- SourceKit `No such module 'LingxiIOSLayout'` and `Extra argument 'wideDiagnostic' in call` remain an IDE diagnostic disposition item; the prior selected Xcode build passed, but the IDE root cause was not diagnosed.
- Central `/verify` remains `NOT_READY/UNMAPPED`; historical Task 6 Cargo guard compliance remains `UNVERIFIED`.

## 5. Stage 1 completion checklist

- [ ] Exact current Git identity and clean state verified after each stage.
- [ ] Evidence paths are current-source or explicitly labeled historical.
- [ ] Local links resolve and `git diff --check` passes.
- [ ] No generated binaries, credentials, screenshots with private host content or build outputs are tracked.
