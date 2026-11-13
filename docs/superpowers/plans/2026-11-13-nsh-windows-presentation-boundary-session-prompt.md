# Next NSH task prompt: Windows presentation-boundary investigation

You are the implementation lead for the next NSH Windows task. Start from the clean `main` branch at the current merged baseline. Execute this plan with `superpowers:subagent-driven-development`:

`D:/Workspace/Lingxi/docs/superpowers/plans/2026-11-13-nsh-windows-presentation-boundary.md`

The completed predecessor task established:

- Direct host P95: `1.6172 ms`.
- Final real-screen P95 values: `62.5448 / 32.9194 / 63.5118 ms`.
- Three final runs used 20 warmups, 201 samples, a fixed 1×1 GDI pixel, and a stopwatch immediately before synchronous `SendWait('n')`.
- The tested machine used a 32 Hz Remote Display Adapter.
- Candidate measurement/layout and host/controller work were far below the display-phase gap.
- The inspected repository exposed no frame scheduler, swap-chain, vsync, present, refresh-rate, or compositor control.
- The predecessor branch was merged to `main` as commit `6cf64cb0a6213d38762d8aff45b6ae5f2d88ff3d`.

Your objective is to characterize the boundary with fresh evidence and determine whether an existing supported repository-owned control can affect it. Do not assume that the answer is an application optimization.

Hard constraints:

- Preserve `DesktopHost`, `DesktopSnapshot`, `DesktopSettings`, raw/display pinyin, absolute candidate indices, error snapshot retention, settings behavior, and synchronous L1 behavior.
- Do not change `core/`, FFI, or the public host contract.
- Do not add IPC, TSF, fcitx5, AI/L2/L3/L4, voice, clipboard, accounts, Linux, Android, installer, signing, or separate-user scope.
- Do not add sleeps, polling, `requestAnimationFrame`, artificial delay, delayed input, speculative caching, framework rewrites, or new dependencies.
- Keep the existing measurement contract unchanged: release package, 1×1 fixed-pixel GDI observation, 20 warmups, 201 samples, synchronous `SendWait('n')` stopwatch boundary.
- Store machine-readable evidence outside Git under `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`.
- Do not commit generated dictionaries, manifests, executables, ZIPs, `.iss` files, screenshots, traces, or external tool output.
- Do not claim the ≤20 ms P95 gate passed unless all three final runs pass it.

Execution rules:

1. Use a fresh isolated worktree from `main`, one implementer per task, a fresh reviewer after each completed task, and one whole-branch review at the end.
2. Task 1 freezes one package identity and runs three valid measurements on the current display. If a second display environment is already available without installing tools, run the same three rounds there; otherwise record the comparison as unavailable and why.
3. Task 2 traces `nsh/desktop/App.tsx`, `Workbench.tsx`, `CandidateView.tsx`, `candidate/candidate-layout.ts`, `workbenchController.ts`, `nsh/desktop/src/lib.rs`, `platform-only/windows/src/lib.rs`, and `platform-only/windows/src/host.rs`. Identify the last repository-controlled operation and search for an existing supported presentation hook.
4. Task 3 is conditional. If no supported control exists, make no source change. If one exists, write a focused failing regression first, make at most one minimal experiment, run all required checks, and retain it only if three final authoritative P95 values all improve without behavior or contract regressions. Revert negative experiments completely.
5. Task 4 updates only verified facts in `platform-only/windows/README.md` and `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`, records the gate honestly, runs the exact package-directory checks, reviews the diff, and makes one conventional commit if documentation or a retained source experiment changed.

Required checks when source/package state changes:

```powershell
cd platform-only/windows
cargo test --all-targets
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/nsh/desktop
C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/nsh/desktop
```

Expected stop condition: if repository-owned work remains far below the display gap and no supported control surface exists, finish with an external-boundary report and no speculative code. The final report must include package/resource hashes, environment/display identity, every valid timing row, excluded-run reasons, exact checks, diff scope, gate result, and explicit unhandled scope.

Do not push, merge, or delete the task branch. Return the task status, commit hash if any, one-line outcome, and concerns; then provide the detailed report under the plan’s SDD directory.