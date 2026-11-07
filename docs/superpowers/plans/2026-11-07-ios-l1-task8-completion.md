# iOS L1 Task 8 Completion Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish Task 8 verification for the current iOS L1 branch, close only defects that can be proven locally, and produce an evidence-based readiness decision without relabeling native/device gaps as passing.

**Architecture:** Task 8 is a verification and acceptance boundary over the existing App/keyboard-extension, SwiftPM, Rust FFI and single-canvas architecture; it does not introduce a second input engine or a parallel UI path. Current product HEAD `1a40a840aca51b021a3988c49afa8f970d5d6e98` already contains the three scoped residual corrections; this continuation starts from the documentation HEAD `3e4e4760772df367d84e57af6a6e287a81cf74eb`, whose direct parent is the tested product commit. Fresh evidence is stored under ignored `.build` directories and summarized in tracked evaluation documents.

**Tech Stack:** Swift 6.4 strict concurrency, Swift Testing, UIKit/UIInputViewController, local SwiftPM, Rust 1.99.1 with the canonical C ABI, Xcode 27.2/iOS 27.2 simulator, Python 3 tooling audits, repository-local Cargo guard and dual locks.

**Spec:** `docs/superpowers/specs/2026-11-06-ios-l1-keyboard-design.md`, especially §7.9, §8, and §9; implementation contract `docs/superpowers/plans/2026-11-06-ios-l1-keyboard-implementation.md` Task 8; current dispositions `docs/eval/2026-11-07-ios-l1-scoped-residual-verification.md` and `docs/decisions/2026-11-07-ios-l1-implementation-rulings.md` rulings 42–45.

## Global Constraints

- iOS 27 is the visual/behavior baseline; minimum deployment target remains iOS 26; first acceptance is portrait iPhone/iPad, including compact four-row and full five-row iPad layouts.
- Rust remains the only language/input/candidate/commit/learning semantic owner; use only `core/crates/ffi/include/lingxi_track_a.h` and the existing bridge; no Rust/core/header fork.
- Keep `@MainActor KeyboardSession` as the only owner of document transactions and proxy writes; views, drawing, router and accessibility must not write the proxy directly.
- Keep the single canvas, shared immutable geometry, value key layouts, manual touch routing and fixed bubble pool; do not add KeyboardKit, TastyImitationKeyboard, per-key `UIView`/`UIControl`, or a second renderer.
- No network, cloud AI, provider, speech, clipboard-content read, L2/L3 path, or unsupported microphone/emoji placeholder; unsupported controls remain hidden rather than fake or dead.
- API keys/tokens remain in project `config.json` plaintext fields per the project constitution; never introduce Keychain, `Security.framework`, environment-secret plumbing, or credential-shaped test data.
- Password/security-field behavior remains device-only and offline; AI never enters Track A synchronous input; no new runtime interception claim is made by static tests.
- Every Cargo invocation, including indirect build/test preparation, must use `apple/ios/Scripts/cargo-guarded.sh`, `/tmp/lingxi-cargo.lock` followed by `/tmp/lingxi-cargo-build.lock`, and the project macOS memory admission. Never bypass a failed guard, trust prompt or policy check.
- Do not run the generic `/verify` runner when its advertised Cargo commands are unguarded; safe detect/status may be recorded, but `NOT_READY`, central `UNMAPPED`, and historical Task 6 guard `UNVERIFIED` remain facts.
- Do not treat hostless tests, iPhone trait/size overrides, CALayer captures, documentation, source hashes, or an automated green result as iOS 26, installed-keyboard, physical-device, native-material, VoiceOver, performance, or release acceptance.
- Do not modify `main`, push, merge, deploy, install a runtime/bridge, alter global trust/policy/permissions, publish artifacts, or access real credentials/input.
- Docs-only commits do not require `/verify`; product-code commits require the project verification procedure immediately before commit. Commit messages use `<type>: <description>` with no attribution line.

## Review Focus

- **Current-source identity:** fresh logs, coverage, captures, and claims must point to the exact current source tree; old 35-source visual manifests and old coverage become historical after product-source changes. Test: compare every recorded evidence hash and Git range before accepting a result.
- **Guarded execution:** a command that passes without the required Cargo guard is not a valid Rust result. Test: inspect every Cargo command header and the wrapper/lock evidence; stop rather than retry unguarded.
- **Boundary violations:** no UI-to-proxy bypass, duplicate C ABI, Rust-to-Apple dependency, AppKit/IMK import in iOS targets, network/AI/speech/clipboard construction, Keychain use, or secret logging. Test: run the read-only import/call-site audit and inspect any changed-file diff.
- **Native evidence confusion:** hostless canvas comparisons cannot prove system blur, icons, font baselines, prediction/toolbar behavior, or actual iPad geometry. Test: keep native crops, production canvas, and installed-device results in separate evidence tiers.
- **Degraded and external states:** Full Access off, App Group unavailable, persistence failure, stale candidate, security field, iOS 26, real iPad and extension termination must fail safely and be reported honestly. Test: local degraded fixtures plus an explicit NOT RUN/blocked matrix for operations not authorized or not executable here.

---

### Task 1: Freeze the Task 8 baseline and evidence ledger

**Files:**
- Read: `docs/superpowers/specs/2026-11-06-ios-l1-keyboard-design.md`
- Read: `docs/superpowers/plans/2026-11-06-ios-l1-keyboard-implementation.md`
- Read: `docs/eval/2026-11-07-ios-l1-final-verification.md`
- Read: `docs/eval/2026-11-07-ios-l1-final-fix-verification.md`
- Read: `docs/eval/2026-11-07-ios-l1-scoped-residual-verification.md`
- Create/modify: `docs/eval/2026-11-07-ios-l1-task8-completion.md`
- Create ignored evidence: `apple/ios/.build/task8-final/`

**Interfaces:**
- Consumes: current Git HEAD/tree, prior worker reports, prior scoped review, and the exact Task 8 spec/plan.
- Produces: one immutable current-source identity and an evidence manifest that later tasks use instead of guessing `HEAD~1` or reusing stale results.

- [ ] **Step 1: Record the exact range and clean state**

  Verify the current worktree is `/Volumes/TBU/Workspace/Lingxi/.claude/worktrees/ios-l1-keyboard`, branch `worktree-ios-l1-keyboard`, tracked tree/index clean, and current HEAD is `3e4e4760772df367d84e57af6a6e287a81cf74eb` with product parent `1a40a840aca51b021a3988c49afa8f970d5d6e98`. Record the feature merge-base `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33`.

- [ ] **Step 2: Inventory changed paths and evidence ownership**

  Separate the docs-only completion commit from the tested product commit. Mark `apple/ios/.build/scoped-residual/` results as evidence for product `1a40a840`, and mark all pre-`1a40a840` visual/source-hash results historical. Reject generated `.xcresult`, `.lx`, archives, screenshots, credentials and build outputs from Git tracking.

- [ ] **Step 3: Write the initial completion ledger**

  Create `docs/eval/2026-11-07-ios-l1-task8-completion.md` with the exact identity, command inventory, evidence-tier table, current open blockers, and a blank result section for Tasks 2–5. Do not call the branch complete merely because the prior selected run passed.

- [ ] **Step 4: Validate the document links and diff**

  Run `git diff --check` and a local-link checker over the new document and its owning spec/eval references. Expected: no whitespace errors, no missing local links, no product-source changes.

---

### Task 2: Re-run the current-source local automated gates

**Files:**
- Read/execute: `apple/ios/Scripts/cargo-guarded.sh`
- Read/execute: `apple/ios/Scripts/run-ios-gates.sh`
- Read/execute: `apple/ios/Scripts/check-ios-inputs.py`
- Create ignored evidence: `apple/ios/.build/task8-final/`
- Modify only on an independently reproduced defect: the owning product/test file identified by the failure

**Interfaces:**
- Consumes: Task 1’s frozen identity and existing lawful Rust archives/resources.
- Produces: current-source format, Rust FFI, SwiftPM, tooling, selected simulator and bundle/result evidence; no product acceptance claim.

- [ ] **Step 1: Run guarded Rust checks one command at a time**

  Run from the worktree root, preserving each command’s complete stdout/stderr and wrapper header:

  ```sh
  CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo fmt --all --check
  CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo clippy --all-targets --all-features --offline --locked --target-dir apple/ios/.build/task8-final/rust-target -- -D warnings
  CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo test -p ffi --offline --locked --target-dir apple/ios/.build/task8-final/rust-target
  ```

  Expected: each exits 0, wrapper shows both locks and memory admission, no network/download, no compiler warning. If memory admission fails, record and stop; do not retry bare Cargo or delete project/build data.

- [ ] **Step 2: Run Swift package and tooling checks against current source**

  Run `swift test --package-path apple/ios --enable-code-coverage` and `python3 -I -m unittest discover -s apple/ios/Tests/Tooling -p 'test_*.py'`. Record exact declaration/expanded counts, failures, skips, warnings and coverage. Expected: no skipped test hidden by a selector and no whole-product 80% claim unless a single current-source denominator proves it.

- [ ] **Step 3: Run the repository simulator gate without rebuilding Rust archives**

  Run `apple/ios/Scripts/run-ios-gates.sh --simulator`. The script is allowed to run tooling, SwiftPM, selected iOS simulator tests, bundle checks and visual comparison only when prerequisites pass; it must not download runtimes or rebuild Rust implicitly. Preserve the printed `NOT RUN` list and distinguish simulator/hostless evidence from product acceptance.

- [ ] **Step 4: Inspect result bundles and current-source coverage**

  Use read-only `xcrun xcresulttool`/`xccov` against the newly created result bundle. Verify test-node identities for changed seams (`KeyboardAccessibilityTests`, `KeyboardLifecycleTests`, `KeyboardInteractionRouterTests`, `KeyboardLiteralPolicyTests`) and current source hashes. Expected: zero failures/skips for selected tests, with any AppIntents, deprecation, UAFAssetProvider/UAFAssetManager or other log warnings preserved rather than erased by an empty structured `runtimeWarnings` array.

- [ ] **Step 5: Route any reproduced code failure through TDD**

  If a current-source gate fails, do not patch inline. Record the exact failure, dispatch one owning implementer with a precise BASE, add a behavioral failing test, run the focused test to observe RED, implement the smallest fix, run the focused GREEN plus affected gate, commit only after the guarded verification procedure, and obtain one scoped review. If all gates pass, make no product-code change for this task.

---

### Task 3: Complete the boundary, warning and IDE-diagnostic disposition

**Files:**
- Read-only audit: `apple/ios/LingxiKeyboard/`, `apple/ios/Sources/`, `apple/ios/Tests/`, `core/crates/ffi/`, `core/crates/engine/`
- Modify: `docs/eval/2026-11-07-ios-l1-task8-completion.md`
- Do not modify product source solely to silence SourceKit without a reproducible compiler/test failure.

**Interfaces:**
- Consumes: Task 2’s current-source results and the known SourceKit messages (`No such module 'LingxiIOSLayout'`, `Extra argument 'wideDiagnostic'`).
- Produces: a boundary-audit table and an explicit classification of IDE-only diagnostics versus compiler failures.

- [ ] **Step 1: Run the read-only import and call-site audit**

  Check iOS targets for AppKit/IMK imports, Rust for Apple/UIKit types, UI direct proxy writes, duplicate canonical ABI definitions, network/AI/provider/speech/clipboard construction, Keychain/Security APIs, credential-shaped literals and production debug output. Expected: no violations; Foundation-only `AsciiStructureContext.swift` remains documented intentional reuse.

- [ ] **Step 2: Reconcile SourceKit diagnostics with the actual current build**

  Compare the exact current declarations/call sites for `wideDiagnostic` and module imports with the successful Xcode package graph/build. If the compiler reproduces a failure, create a focused RED test or compile reproduction and fix the owning target wiring. If only SourceKit fails while the current Xcode build passes, record the diagnostic as unresolved IDE tooling state with the exact message and do not claim a fix.

- [ ] **Step 3: Check warning provenance**

  Preserve warnings from the actual logs, including AppIntents metadata extraction, deprecated fixture APIs, and UAF asset entitlement messages. Do not alter entitlements or system policy to remove simulator notices. Record whether each warning blocks code correctness, requires later device validation, or is informational.

- [ ] **Step 4: Append the audit and disposition**

  Update the completion report with paths checked, commands, exact warnings, source identity and limitations. Expected: current source boundary PASS only if all forbidden-path checks are clean; native/device readiness remains separate.

---

### Task 4: Handle strict native parity as an evidence-gated implementation, not a waiver

**Files:**
- Read first: `docs/eval/2026-11-06-ios27-keyboard-baseline.md`
- Potential product files only after a dated spec decision and native evidence: `apple/ios/LingxiKeyboard/KeyboardKey.swift`, `KeyboardKeyView.swift`, `KeyboardGeometry.swift`, `KeyboardLayout.swift`, `CandidateStripView.swift`, `KeyboardRootView.swift`
- Potential tests: owning `apple/ios/Tests/LingxiKeyboardTests/` files
- Evidence: ignored `apple/ios/.build/task8-final/native/`; no replacement of provenance assets
- Spec/decision files: modify first if scope or unsupported-control policy must change

**Interfaces:**
- Consumes: actual iOS 27 native crops/measurements and current-source simulator output, with each context identified as native, production, or unmatched.
- Produces: either focused parity fixes with RED→GREEN proof or a dated, explicit OPEN blocker; never a visual waiver hidden in an eval report.

- [ ] **Step 1: Reconcile each V1–V6 item against allowed scope**

  For Search/Return and Shift/Delete/Globe/Tab/Hide, compare actual native symbol shape/size/placement against the current key drawing. For fill/radius/material, distinguish `CALayer` color evidence from system blur/backdrop. For legends and baseline, use measured native text geometry rather than guessed font values. For candidates/toolbar/predictions, do not fabricate Rust L1 predictions or compare native composition ordering when the native composition state was not captured. For bottom surfaces, distinguish project-required hidden unsupported controls from a true native parity defect.

- [ ] **Step 2: If a fix is justified, update the spec before code**

  Add a dated revision naming the native evidence, accepted surface, exact value and trade-off. If the change would introduce mic/emoji/clipboard/voice/cloud behavior or expand unsupported Return/layout scope, stop and leave the requirement OPEN instead of implementing a fake control.

- [ ] **Step 3: Write focused visual/geometry RED tests**

  Pin only values supported by measured native evidence: symbol selection, enabled Search tint, key fill/radius, secondary legends, shared visual/hit/accessibility geometry and candidate viewport. Use the existing single canvas and layout values. Expected RED must identify a concrete current-source mismatch, not a subjective screenshot assertion.

- [ ] **Step 4: Implement the smallest shared-geometry correction**

  Modify the owning layout/drawing seam so drawing, hit testing and accessibility consume the same geometry. Do not create per-key controls, duplicate letter/input semantics, alter Rust, add predictions, or enlarge keyboard height. Preserve Full Access-off and unsupported-control degradation.

- [ ] **Step 5: Run focused visual tests and inspect representative evidence**

  Run only the owning SwiftPM/Xcode tests first, then the current-source simulator visual evidence path if needed. Report exactly which V1–V6 items are closed, partial or still OPEN. If native material/font/device evidence is unavailable, stop with an explicit blocker; do not call hostless similarity a parity pass.

- [ ] **Step 6: Review any product-code change through the existing SDD gate**

  Record the exact BASE, send the complete changed-file set to one independent scoped reviewer, route fixes back to the owning worker, and preserve the prior whole-branch review as historical. This task must not silently turn the three prior hostless corrections into a new broad review or a native waiver.

---

### Task 5: Execute or explicitly gate the real device/runtime matrix

**Files:**
- Read: `docs/superpowers/specs/2026-11-06-ios-l1-keyboard-design.md:409-449`
- Modify: `docs/eval/2026-11-07-ios-l1-task8-completion.md`
- Evidence: external/device-owned results under an approved, non-secret location; do not commit device archives, credentials or screenshots containing host/private content

**Interfaces:**
- Consumes: current-source local gate PASS and the target-device authorization/environment.
- Produces: separate real-device acceptance records or explicit NOT RUN blockers; never substitutes simulator results.

- [ ] **Step 1: Confirm execution authorization and prerequisites before touching a device**

  Require an authorized signed build/runtime environment, one iPhone and one iPad, iOS 26 coverage, and permission for installed keyboard/Full Access/App Group/VoiceOver/Dynamic Type/Globe interaction. If any prerequisite is absent, record BLOCKED/NOT RUN and perform no installation or permission change.

- [ ] **Step 2: Run the portrait matrix**

  Test iPhone and iPad in light/dark, ordinary text and Search fields, Full Access on/off, iPad compact and full layouts, scheme selection, candidates, Return/Search, deletion repeat, Globe lifecycle and recovery after keyboard extension termination. Record OS/build/device identity and whether the result is native, installed extension or hostless.

- [ ] **Step 3: Run security and isolation checks**

  Verify security/password fields remain offline, clipboard content is not read, App Group/config fallback preserves local L1, learning writes remain extension-only, and no secret enters logs. Do not probe or retain real user content.

- [ ] **Step 4: Measure performance and recovery**

  Record input-to-first-candidate and commit latency as P50/P95/P99 on the selected real devices, extension peak `phys_footprint`, jetsam/termination behavior and recovery. Do not claim a performance baseline from simulator timings or one sample.

- [ ] **Step 5: Store only the acceptance summary**

  Add device/OS/build identities, test cases, failures, screenshots/crop provenance and explicit gaps to the completion report. Keep private host material outside the repository and retain only keyboard-only/synthetic evidence approved by the project rules.

---

### Task 6: Final Task 8 adjudication and completion record

**Files:**
- Modify: `docs/eval/2026-11-07-ios-l1-task8-completion.md`
- Modify only as needed: `docs/eval/2026-11-07-ios-l1-final-verification.md`
- Read: all prior Task 8 direct reports and current Git identity

**Interfaces:**
- Consumes: Tasks 1–5 evidence and unresolved blocker table.
- Produces: one truthful Task 8 status with separate local-code, automated, native, device, performance, central-verification and merge/readiness verdicts.

- [ ] **Step 1: Reconcile every acceptance row**

  For each Task 8 requirement, record `PASS`, `PARTIAL`, `BLOCKED`, or `NOT RUN`, exact evidence path/hash, source identity and reason. A green hostless test cannot close iOS 26, installed-keyboard, actual-iPad, native-material, live accessibility, performance, memory or central readiness rows.

- [ ] **Step 2: Check for unsupported claims**

  Search the report for “complete”, “release”, “native parity”, “device pass”, “80%”, “performance baseline”, and “Task8 PASS”; each must be backed by the corresponding evidence tier or be rewritten to the narrower truthful claim.

- [ ] **Step 3: Commit documentation only after the report is internally consistent**

  Run local-link validation and `git diff --check`. Commit with `docs: record iOS Task 8 completion status` only if the change is documentation-only; do not run Cargo or modify central trust/policy for a docs commit.

- [ ] **Step 4: Stop at the correct boundary**

  If any binding native/device/central requirement remains unresolved, report Task 8 as NOT READY and list the exact next authorization or evidence needed. Do not create another reviewer, claim the prior Issues found / Needs fixes verdict became PASS, push, merge, deploy, or hand off a release claim.

---

## Execution order and current stop point

1. Tasks 1–3 are local and can proceed from current HEAD `3e4e4760772df367d84e57af6a6e287a81cf74eb`; they must not change product code unless a reproducible current-source failure is found.
2. Task 4 is conditional: native parity implementation requires actual native evidence and a dated spec decision; unsupported surfaces remain blocked rather than faked.
3. Task 5 is externally gated and cannot be performed by a worker without explicit runtime/device authorization.
4. Task 6 records the final truth table; it cannot turn missing Task 4/5 evidence into approval.
5. The existing three residual fixes are complete enough for local bounded correction; do not reopen them or launch another broad review loop without a new concrete failure.
