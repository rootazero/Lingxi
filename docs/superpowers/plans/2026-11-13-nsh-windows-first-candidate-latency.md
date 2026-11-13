# 灵犀 NSH Windows 首候选可见延迟下一阶段实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans`. Execute one task at a time, review each task, and stop when the evidence shows that the remaining latency is outside repository-owned code.

**Base:** `ccc21897 feat(nsh): establish cross-platform UI boundary` on local `main`.

**Goal:** 在不改变 `DesktopHost` 公共语义、Rust L1 语义或现有输入行为的前提下，降低 Windows release packaged Workbench 的真实首候选可见延迟；如果测量证明剩余延迟主要发生在 NSH compositor/frame presentation 或其他仓库外边界，则形成可复现的阻塞证据并诚实保留未达标状态。

**Current evidence:** Existing real-screen measurement uses the packaged Workbench, a 1×1 GDI fixed-pixel observation, 20 warmups, 201 samples, and timing that starts immediately before synchronous `SendWait('n')`. The recorded result is P50 31.5297 ms, P95 33.9529 ms, P99 62.6547 ms, max 63.2300 ms. Direct `WindowsHost::process_key` P95 is 1.9224 ms. Existing diagnosis places key handling at 71–114 µs, commit handling at 15–29 µs, candidate measurement/layout below 0.8 ms, and host/controller work below 3 ms; the remaining observations form display-phase bands around 31–33 ms and 62–65 ms. An earlier `requestAnimationFrame` experiment worsened P95 to 62.2745 ms and was removed.

## Scope and hard constraints

- Keep the existing measurement contract unchanged: release packaged Workbench, 1×1 GDI fixed-pixel observation, synchronous `SendWait('n')`, 20 warmups, 201 samples, and P50/P95/P99/max reporting.
- Do not claim the ≤20 ms P95 gate is met without repeated measurements using that exact definition. A successful optimization requires three independent runs with P95 ≤20 ms and no material regression in P50/P99 or behavior.
- Preserve `DesktopHost`, `DesktopSnapshot`, `DesktopSettings`, raw/display pinyin separation, absolute candidate indices, one-shot commit consumption, error snapshot retention, and all existing settings semantics.
- Profile the repository-owned boundary first. Candidate measurement, layout, controller synchronization, and render work are hypotheses; do not add a cache, scheduler, frame workaround, or abstraction before evidence identifies the cost.
- Do not modify core/FFI algorithms, rewrite the engine, add IPC, change the public host contract, add TSF/fcitx5 integration, or expand into AI/L2/L3/L4, voice, clipboard, accounts, Linux, or Android.
- Installer creation, code signing, and separate-user installation are a separate follow-up and are out of scope for this plan.
- Do not commit generated dictionaries, manifests, packaged executables, screenshots, temporary traces, or external QA artifacts.
- Do not push. Keep all commits local on `main` or an isolated worktree based on `main`.

## Review focus

- **Timing validity:** The stopwatch must still begin immediately before `SendWait('n')`; no headless result may replace the real-screen result.
- **Boundary attribution:** Distinguish host/controller/render work from compositor or present latency. A faster direct host call alone does not satisfy the user-visible gate.
- **Behavioral parity:** Candidate order, paging, highlight, absolute selection, commit consumption, error recovery, theme, orientation, width, and restart behavior must remain unchanged.
- **Minimality:** Every code change must correspond to a measured cost. If repository-owned work is already below the measured gap, stop rather than add speculative optimization.
- **Evidence quality:** Record environment, package identity, sample count, warmups, timing boundary, P50/P95/P99/max, and the exact command. Keep external artifacts outside Git.

## Task 1: Reproduce and freeze the authoritative baseline

**Files:**

- Inspect: `platform-only/windows/scripts/measure-ui-latency.ps1`
- Inspect: `nsh/desktop/scripts/build-windows.ps1`
- Inspect: `platform-only/windows/README.md`
- Inspect: `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`
- Modify only if needed: the existing measurement documentation or script help text

**Deliverables:** one reproducible baseline record outside the repository and a committed documentation correction only if the current wording is stale. Do not change the stopwatch boundary or sample definition.

- [ ] Verify the clean starting point and exact base:

  ```powershell
  git status --short --branch
  git log -1 --oneline
  ```

  Expected: clean `main` at or containing `ccc21897`.

- [ ] Verify the packaged executable and dictionaries used by the run. Record byte lengths and SHA-256 values separately from the timing output. Do not stage generated resources or package outputs.

- [ ] Run the existing release measurement with the exact current parameters. Repeat it three times without changing the display, package, or timing script. Capture P50/P95/P99/max and environment metadata in an external QA directory.

- [ ] Check that the script starts timing immediately before synchronous `SendWait('n')`, includes the OS input injection, performs 20 warmups, and collects 201 samples. If any documentation disagrees with the script, correct the documentation and commit that correction before continuing.

- [ ] Stop and resolve any measurement inconsistency before profiling application code. A run that cannot reproduce the baseline is not evidence for an optimization.

## Task 2: Attribute the latency to repository-owned work or presentation

**Files:**

- Inspect: `nsh/desktop/App.tsx`
- Inspect: `nsh/desktop/workbenchController.ts`
- Inspect: `nsh/desktop/CandidateView.tsx`
- Inspect: `nsh/desktop/candidate/candidate-layout.ts`
- Inspect: `nsh/desktop/native.ts`
- Inspect: `nsh/desktop/src/lib.rs`
- Inspect: `platform-only/windows/src/desktop.rs`
- Test/verification: existing direct-host and pixel-latency probes

**Deliverables:** a timing table that separates input injection, host/controller processing, candidate measurement/layout, render scheduling, and first fixed-pixel observation as far as the repository and NSH runtime expose those boundaries.

- [ ] Measure direct `WindowsHost::process_key` and the real-screen probe from the same release inputs. Keep the direct-host P95 and pixel P95 in separate rows.

- [ ] Trace the synchronous path in `App.tsx` and `WorkbenchController.key()`: key mapping, `host.processKey`, snapshot application, synchronization, and persistence scheduling. Confirm that persistence is not on the first-candidate critical path.

- [ ] Inspect `CandidateView.tsx` for repeated `measureCandidateText` calls, repeated `layoutCandidates` work, and signal/computed invalidation. Use a temporary local trace or profiler output if the NSH runtime provides one; do not commit debug logging or generated traces.

- [ ] Compare the observed application-side timings with the 31–33 ms and 62–65 ms display-phase bands. If repository-owned work remains below a documented small fraction of the gap and no frame/present control exists in the repository, record the remaining latency as an external compositor/presentation limitation and skip Task 3 code changes.

- [ ] Do not use `requestAnimationFrame`, arbitrary sleeps, polling, or delayed input as an optimization. The previous frame scheduling experiment increased P95 and is not an acceptable direction.

## Task 3: Apply one evidence-backed application optimization, only if Task 2 identifies one

**Files, conditional:**

- Modify: `nsh/desktop/CandidateView.tsx` or `nsh/desktop/workbenchController.ts` only when Task 2 attributes measurable critical-path time there
- Test: the smallest relevant existing suite, such as `nsh/desktop/workbenchController.test.ts`, `nsh/desktop/Workbench.test.tsx`, or `nsh/desktop/candidate/candidate-layout.test.ts`

**Implementation boundary:** preserve all existing public interfaces and candidate semantics. A likely candidate is reducing repeated candidate text measurement or layout recomputation, but this is permitted only if the profile demonstrates that it is material. Do not introduce a general memoization framework or speculative cache.

- [ ] State the measured cost and the exact change in the task report before editing. One hypothesis and one minimal code change per iteration.

- [ ] Add or update a focused regression test for the preserved behavior: absolute indices after paging, highlight changes, candidate orientation/width, selected commit text, and snapshot ownership as applicable to the changed path.

- [ ] Run focused checks from the package directory:

  ```powershell
  cd nsh/desktop
  nsh check .
  nsh test .
  ```

- [ ] Rebuild the release package using `nsh/desktop/scripts/build-windows.ps1`. Keep all generated outputs ignored and outside the commit.

- [ ] If the change does not reduce the authoritative pixel P95 in a repeatable run, revert it and record the negative result. Do not retain an optimization solely because it makes an internal timing look better.

## Task 4: Validate, document, and close the gate honestly

**Files:**

- Modify: `platform-only/windows/README.md` only for verified results
- Modify: `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md` only for the new measurement or blocker evidence
- Create only if required by the repository’s verification workflow: a small plan/task report under the SDD workspace; do not commit external artifacts

- [ ] Run three independent authoritative release measurements after the final code state. Use the same 20 warmups, 201 samples, 1×1 GDI observation, and `SendWait('n')` timing boundary as Task 1.

- [ ] Accept the performance gate only if all three runs have P95 ≤20 ms, with P50/P99/max recorded and no behavioral regression. If the target is not met, leave the docs explicitly marked unmet.

- [ ] If the gap is dominated by compositor/frame presentation outside repository control, document the exact evidence, the available application-side timings, and the missing control surface. Do not claim Windows performance support beyond the measured facts.

- [ ] Run the full applicable verification from the repository’s package directories:

  ```powershell
  cd platform-only/windows
  cargo test --all-targets
  C:/Users/zou/AppData/Local/nsh/bin/nsh.exe check D:/Workspace/Lingxi/nsh/desktop
  C:/Users/zou/AppData/Local/nsh/bin/nsh.exe test D:/Workspace/Lingxi/nsh/desktop
  ```

- [ ] Run a final diff review for public contract changes, generated artifacts, timing-definition drift, and unsupported performance claims. Commit only source and documentation changes.

- [ ] Use a conventional commit such as `perf(windows): reduce first-candidate latency` only if a measured improvement is accepted, or `docs(windows): record first-candidate latency boundary` if the result is a documented external blocker with no retained code change.

## Completion criteria

The task is complete when one of these evidence-backed outcomes is reached:

1. **Improvement accepted:** three authoritative runs meet P95 ≤20 ms, behavior and existing tests pass, and the documentation records the exact before/after statistics; or
2. **Boundary isolated:** repository-owned work is measured and remains far below the observed display-phase gap, no safe app-owned change improves the authoritative P95, and the documentation records the external compositor/presentation limitation with the target still unmet.

A failed experiment, missing native control surface, or unavailable timing signal is a reason to stop and document the boundary, not to add sleeps, frame delays, speculative caches, or unrelated release work.
