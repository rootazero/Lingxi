# NSH Windows Presentation Boundary Investigation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to execute this plan task-by-task, with an isolated worktree, a fresh implementer and reviewer for each task, and a whole-branch review before completion.

**Goal:** Determine whether the remaining NSH first-candidate real-screen latency is caused by a display or presentation boundary outside the repository, and identify a supported repository-owned control only if the evidence proves one exists.

**Architecture:** Keep the existing L1 host and UI path unchanged while measuring the same packaged application across available display environments and inspecting the native/render boundary. Treat the direct host result and the first observed pixel as separate measurements. Any source experiment is conditional on finding an existing supported control surface; otherwise this task ends with an evidence-backed external-boundary report.

**Tech Stack:** PowerShell 5.1, the existing Windows GDI latency probe, Rust/Cargo package checks, NSH `check`/`test`, Windows-native read-only inspection, and the existing TypeScript/Rust desktop sources.

**Spec:** `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md` and the completed baseline plan `docs/superpowers/plans/2026-11-13-nsh-windows-first-candidate-latency.md`.

## Global Constraints

- Preserve `DesktopHost`, `DesktopSnapshot`, `DesktopSettings`, raw/display pinyin, absolute candidate indices, error snapshot retention, and settings behavior.
- Keep L1 independent of AI, offline, timeout, or crash conditions.
- Do not change `core/`, FFI, or the public host contract.
- Do not add IPC, TSF, fcitx5, AI/L2/L3/L4, voice, clipboard, accounts, Linux, Android, installer, signing, or separate-user scope.
- Do not add `sleep`, polling, `requestAnimationFrame`, artificial delay, delayed input, speculative caching, or a framework rewrite.
- Do not install a new dependency or commit generated dictionaries, manifests, executables, ZIPs, `.iss` files, screenshots, traces, or external tool output.
- Keep all machine-readable measurement artifacts outside Git under `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`.
- Keep the existing measurement contract: release package, 1×1 fixed-pixel GDI observation, 20 warmups, 201 samples, and the stopwatch immediately before synchronous `SendWait('n')`.
- Do not claim the ≤20 ms P95 gate passed unless three independent final runs all have P95 ≤20 ms.
- If the second display environment or native observation capability is unavailable, record that limitation and stop rather than manufacturing a comparison.

## Review Focus

- Same package and same input produce different pixel bands across display environments; test package/executable/dictionary hashes before comparing runs.
- Direct host timing must remain separate from screen timing; test that the direct probe does not get described as a first-pixel measurement.
- A display-specific observation must not be presented as proof of a particular runtime, driver, compositor, or framework cause; test that docs scope the conclusion to observed evidence.
- Any discovered native hook must preserve synchronous snapshot application and input behavior; test existing Rust and NSH suites after any source experiment.
- A negative result must not leave speculative code or generated artifacts; test the final Git range and worktree cleanliness.

## Approaches considered

1. **Continue optimizing TypeScript candidate/layout work.** Rejected because the completed attribution task measured repository-owned work below the display-phase gap and found no material candidate/layout bottleneck.
2. **Rewrite or replace the desktop rendering framework.** Rejected because it violates scope, increases risk, and has no evidence that the framework is the cause.
3. **Measure the display boundary and inspect existing supported controls.** Selected because it can distinguish environment effects from repository-owned effects without changing L1 behavior or inventing a timing workaround.

---

### Task 1: Freeze the comparison package and display matrix

**Files:**

- Read: `platform-only/windows/scripts/measure-ui-latency.ps1`
- Read: `nsh/desktop/scripts/build-windows.ps1`
- Read: `platform-only/windows/README.md`
- Read: `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`
- Create: ignored report and metadata under `.superpowers/sdd/2026-11-13-nsh-windows-presentation-boundary/`
- Create: external JSON/logs under `C:/Temp/lingxi-nsh-presentation-boundary-20261113/`

**Interfaces:**

- Consumes: the current `main` release package and the existing probe contract.
- Produces: package/resource hashes, environment identity, display identity, and three valid pixel rows per available display environment.

- [ ] Verify the starting branch is clean and record the exact `HEAD` before measuring.
- [ ] Reuse or produce one release package without changing the measurement script; record executable, `base.lx`, and `domain.lx` byte counts and SHA-256 values.
- [ ] Run the existing probe three times on the current Remote Display Adapter using 20 warmups, 201 samples, the same fixed pixel, and synchronous `SendWait('n')` timing.
- [ ] If a second display environment is already available without installing tools or changing the app, run the same three rounds there. Record resolution, refresh rate, adapter, scaling, and connection type.
- [ ] If no second environment is available, record `comparison_unavailable` with the exact reason and retain the current three-run baseline.
- [ ] Exclude only runs that fail the probe’s own validity conditions, record the failure reason, restart the app when required, and complete three sequential valid runs per environment.
- [ ] Verify that no source, package, or measurement-script file changed after measurement.

**Completion evidence:** a report can reproduce every timing row from external JSON, and it clearly distinguishes unavailable display comparisons from measured comparisons.

---

### Task 2: Trace the supported presentation boundary

**Files:**

- Read: `nsh/desktop/App.tsx`
- Read: `nsh/desktop/Workbench.tsx`
- Read: `nsh/desktop/CandidateView.tsx`
- Read: `nsh/desktop/candidate/candidate-layout.ts`
- Read: `nsh/desktop/workbenchController.ts`
- Read: `nsh/desktop/src/lib.rs`
- Read: `platform-only/windows/src/lib.rs`
- Read: `platform-only/windows/src/host.rs`
- Read: `platform-only/windows/Cargo.toml`
- Read: the resolved `nsh_core` source only as needed to identify the existing render/commit boundary
- Modify: ignored investigation report only

**Interfaces:**

- Consumes: Task 1 package identity, display matrix, direct-host rows, and pixel rows.
- Produces: a source-backed boundary map naming the last repository-controlled operation and any existing supported frame/present/invalidation control.

- [ ] Trace one `n` from synchronous input through `WindowsHost::process_key`, owned snapshot conversion, signal application, candidate layout, and the first observable pixel.
- [ ] Confirm whether persistence, settings, candidate measurement, layout, or unrelated work runs on the initial `n` path; cite exact source lines in the report.
- [ ] Search the inspected NSH and Windows layers for an existing supported frame scheduler, invalidation, swap-chain, vsync, present, refresh, or compositor control. A missing API is a valid result.
- [ ] Compare the direct-host P95 and each display band using the existing 10% attribution threshold from the completed task; do not infer a precise OS/runtime/driver cause from pixel timing alone.
- [ ] Decide one of two outcomes: `external_boundary_confirmed` when repository work remains far below the display gap and no control exists, or `repository_control_candidate` only when an existing supported hook is identified and its ownership is clear.
- [ ] Do not write source code in this task unless the identified hook is already present, supported by the current architecture, and a narrowly scoped experiment can be described without changing the public contract.

**Completion evidence:** the report names the control surface or proves that the current repository has none, with direct-host and pixel timing kept separate.

---

### Task 3: Conditional single experiment or explicit stop

**Files:**

- Modify: only the exact existing source file that owns a proven supported presentation control, if Task 2 produces `repository_control_candidate`
- Test: the nearest existing Rust/NSH test file for that source boundary, only if source changes occur
- Read: `platform-only/windows/README.md`
- Read: `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md`
- Create: ignored experiment report and external measurements

**Interfaces:**

- Consumes: Task 2’s named control surface and its exact ownership/invariant statement.
- Produces: either one focused, reversible source experiment with regression evidence or a no-change stop ruling.

- [ ] If Task 2 returns `external_boundary_confirmed`, make no source change and record why an optimization would be speculative.
- [ ] If Task 2 returns `repository_control_candidate`, write a focused failing regression test for the preserved behavior before changing production code; the test must cover synchronous snapshot application, raw/display pinyin, absolute candidate selection, and error/settings retention as applicable to the touched boundary.
- [ ] Implement at most one minimal experiment using the existing hook; do not add a new framework, wait, cache, polling loop, or public API.
- [ ] Run the focused regression, `cd platform-only/windows && cargo test --all-targets`, and the required NSH check/test commands.
- [ ] Rebuild the release package and run three authoritative pixel rounds under the unchanged timing contract.
- [ ] Retain the experiment only if it improves the authoritative P95 in all three final runs without behavioral or contract regression; otherwise revert it completely and record the negative result.

**Completion evidence:** no code remains after a negative or unsupported experiment, and any retained change has three matching final timing rows plus focused regression evidence.

---

### Task 4: Close the evidence and documentation gate

**Files:**

- Modify: `platform-only/windows/README.md` only for verified facts
- Modify: `docs/superpowers/verification/2026-11-13-nsh-cross-platform-ui.md` only for verified facts
- Create: ignored SDD report and review package

- [ ] Record the final package identity, environment matrix, direct-host rows, pixel rows, and any experiment result.
- [ ] Leave the ≤20 ms P95 gate explicitly unmet unless all three authoritative final runs pass it.
- [ ] Document the external boundary and missing control surface when that is the outcome; scope it to the tested display environments.
- [ ] Run the package-directory Rust checks and the exact absolute NSH check/test commands.
- [ ] Review the final diff for public-contract changes, generated artifacts, timing-definition drift, and unsupported performance claims.
- [ ] Commit only source/documentation changes with one conventional commit; do not push or merge from the task worktree.
- [ ] Complete a fresh task review after each implemented task and a whole-branch review before acceptance.

## Acceptance criteria

The task is complete only when one of these outcomes is supported by fresh evidence:

1. **Boundary characterized:** at least the current display environment is measured under the frozen contract, any unavailable comparison is explicit, the repository control surface is documented as absent or present, and the final docs preserve the unmet gate.
2. **Supported experiment accepted:** one existing repository-owned control produces a P95 improvement in all three final runs, all required checks pass, behavior and public contracts remain intact, and the exact before/after rows are documented.

A missing display environment, missing native observation surface, failed experiment, or absent repository control is a valid stop condition. It must produce a precise report and no speculative workaround.
