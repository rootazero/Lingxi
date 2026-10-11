# Task 2 report — candidate-state bracket routing

## Result

Task 2 implementation is GREEN and ready for commit. Plain `[` / `]` enter the private panel-directive path only when the current client has accepted a non-empty candidate frame. Without candidates they are passed through and never reach Rust. Consumption is independent from action: a candidate-backed stale/no-visible or vertical directive is consumed but performs no panel action; only a current horizontal visible snapshot may expand/collapse/navigate.

## Changes

- `KeyEventNormalizer` now receives `hasCandidates`; reserved bracket keycodes require candidates, while `=` remains next page and `-` remains previous page without Shift.
- `CandidatePanelDirectiveRouting` has a production-connected `decision` helper separating `consumed` from `mayAct`; revision checks cover activation, handle identity, generation, candidate revision, and layout revision.
- `CandidatePanelController` keeps programmatic expansion setters independent from directive consumption; transient geometry failure uses `hide(preserveComposition: true)`.
- Candidate mirror is updated from accepted non-empty frames and cleared on reset, empty/hidden frames, deactivation, preference reset, and client mismatch.
- Tests cover no-candidate passthrough, candidate routing, decision matrix, lifecycle/update-only setters, and legacy `=`/`-` bindings.

## Verification

Commands were run with `/tmp/lingxi-cargo-guard.sh` and the absolute package path:

- Focused final: `/tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter 'KeyEventNormalizerTests|PanelGeometryTests|NavigationTests'`; exit 0. PanelGeometryTests 122/0; NavigationTests 64/0; KeyEventNormalizerTests 43/0. Other selected targets were compiled and reported 0 failures.
- Full suite: `/tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos`; exit 0. 292 executed, 0 failed, 3 gated skips. The skips are the existing synthetic-layout / real-FFI measurement and `LINGXI_T7_DICT` owned-slice gates; they are not product or performance acceptance.
- Logs: `.local/native-ui-task-2/focused-final.log`, `.local/native-ui-task-2/recovery-full-after-turn-limit.log`.
- `git diff --check` passed.

## Independent review dispositions

- The reviewer’s claim that `consumes` must preserve state-changing-only behavior conflicts with the approved Task 2 contract: candidate-backed repeated, boundary, and vertical directives are consumed; `decision.mayAct` and `handlePanelDirective` control action separately.
- The alleged mirror timing issue does not apply: `apply` and `applyNavigation` update `hasAcceptedCandidates` before the next event is normalized.
- `activateServer` calls `resetEngine`, which clears the mirror; no additional reset is required.
- The reviewer’s stale comment concern was corrected in `PanelGeometryTests`; no production behavior was weakened.

## Remaining boundary

This is not native IMK/manual proof, package-install proof, T10, performance-budget, license/provenance, or main-merge acceptance. Those remain later gates in Tasks 3–5 and the legacy closeout.