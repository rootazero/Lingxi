# L2 Live Rendering Investigation

## Status

Investigation only. No new behavioral fix, commit, merge or production installation is authorized by this record. Worktree base: `47520a9b`.

## User report and authorization

- TextEdit clips AI candidate/chevron while Notes works.
- User confirms Xiaohe shuangpin. Exact reproduction keys for 船到桥头: `irdcqntz`. Earlier full-pinyin trial and mistaken `irdjqntz` (传单桥头) are not valid reproductions.
- User later observes transient clipping followed by expansion/stutter, initially associates success with widening TextEdit's window, then explicitly reports failure again in a large TextEdit window. Window size alone is not a reliable discriminator. These are observations, not established root causes.
- User explicitly authorized temporary diagnostic app/restart and synthetic input in newly created test documents, without reading existing documents or recording input/credentials. User separately typed in their own documents for comparison.

## Diagnostic boundary

Temporary, opt-in geometry-only additions in CandidatePanelController.swift and InputController.swift. `LINGXI_PANEL_GEOMETRY_TRACE=1` enables them. A Python runner discards all other process output and writes only `[geometry.*]` lines to an owner-only file. It does not enable the existing general candidate trace.

Production bundle remains untouched at `~/Library/Input Methods/Lingxi.app`; diagnostic executable runs from this worktree's `apple/macos/dist/Lingxi.app`. Installed process PID23644 was stopped; first diagnostic PID46717. Restore the installed process when ending investigation.

Artifacts:
- `/tmp/lingxi-geometry-runtime-20261104-run1.log`
- `/tmp/lingxi-textedit-narrow-comparison-20261104.png` (candidate window only)
- `/tmp/lingxi-textedit-narrow-comparison-20261104.png.composite.png` (same rectangle on screen)

## Evidence and exclusions

1. Existing L2SupplementOverflowTests: 8 functions including 4 caret/supplement combinations pass before new behavior changes. They assert settled geometry, not transient rendered pixels.
2. User's paired run: TextEdit and Notes each measured/layout width447.919281, panel width448, control x419.919281 width28, supplement x271.255836 width140.663444. Anchors width1, heights19/28. Both final windows inside the same1512-point screen. This does not support zero-width caret rejection or final screen overflow as the cause of these paired runs.
3. Only one LingxiHost process was observed, running the diagnostic bundle. Not a concurrent old/new-process explanation at that observation.
4. Controlled synthetic narrow TextEdit test: host bounds(220,100,640,700), width420; candidate frame(361,800,448,29), right809 beyond host right640. Both full-window and on-screen-composite captures show complete AI text and arrow. Therefore host width is not an unconditional candidate-window constraint. This is a settled-state observation, not proof the initial frame was correct.
5. An automatic capture initially caught another composition, not 船到桥头. It is excluded as a reproduction. The next passive capture timed out; the controlled test subsequently captured the expected448-point window.

## Remaining hypotheses and discriminating evidence

- Deferred drawing/backing update: timestamp actual `draw`, its layout/bounds/visibleRect/dirtyRect/clip, not just final geometry.
- Different layout snapshots between sizing/drawing: capture original local applied size plus draw-time geometry.
- Reentrant first-row report clearing L2: correlate refresh/draw by window number and monotonic timestamps. Do not call a synchronous main-actor pipeline a race without evidence.
- Host window resize may affect caret geometry, trigger relayout, or reveal an existing redraw fault. Keep input and host origin fixed while varying only host width.
- Separately known post-layout lead-English translation can violate bounds but does not match the paired trace. Do not bundle it as this report's cause.

## Draw-time diagnostic phase

- Second diagnostic PID70728; log `/tmp/lingxi-geometry-runtime-20261104-run2.log`. After restarting, TextEdit initially retained a dead IMK connection; switching ABC -> Lingxi while TextEdit was active restored routing. No config changes were made.
- Draw logs include monotonic timestamp, window number, actual bounds/visibleRect/dirtyRect/CG clip, and locally computed draw layout. Three synthetic successful L2 runs showed complete draw geometry and redraw roughly0.45–3.5ms after refresh; no layout-outside-bounds violation across the26 observed draws. This does not establish failure behavior or performance percentiles.
- Temporary ScreenCaptureKit desktop-independent-window recording produced a clipped right edge while a near-contemporaneous screen-region capture showed the full arrow. The recorder may itself clip dynamically resized windows; its result is NOT accepted as evidence that the user-visible app is clipped. User explicitly confirmed that their failure is visible to the naked eye without screenshot/recording.
- A passive180-second watcher is armed for the next NEW TextEdit L2 draw in the second log, then captures only that candidate window and its screen rectangle. Prefix: `/tmp/lingxi-next-textedit-draw-20261104`.
- The passive watcher completed at draw timestamp650887812084250, window100273. Both candidate-window and screen-region images contain full text and arrow. L1 final draw was followed by L2 about315ms later; the first recorded L2 draw used full448-point clip about0.65ms after final refresh. This is another non-failing sample, not a captured failure.
- Diagnostic builds so far use Debug, whereas the originally installed app is Release. Next comparison uses the same diagnostic points with Release optimization to avoid treating Debug-only success as production verification. No new behavior fix is proposed or applied.

## Next

- [x] Obtain real paired geometry without text/credentials.
- [x] Capture narrow-host final window and screen composite.
- [ ] Capture timed resize/draw transitions and narrow/wide comparison.
- [ ] Establish a reproducible root cause before a behavioral fix.
- [ ] Write a failing regression that covers the established failure, then implementation plan/TDD/review.
- [x] Remove temporary diagnostics and restore installed process when ending investigation.

## Terminal record

- Release-mode diagnostic build passed the guarded archive/executable/bundle checks. It was a dirty diagnostic build, not a production installation.
- Three controlled Release-mode runs (host widths420,1100,420; fixed origin and input) all produced full448-point draw geometry. A later display-filter recording also differed from a near-contemporaneous screen crop. None is a verified capture of the user's naked-eye failure.
- Both temporary source modifications were removed; `git diff --exit-code` on CandidatePanelController.swift and InputController.swift returned0. Only this uncommitted investigation document remains.
- Diagnostic PID88426 stopped. Installed unchanged app restarted as PID96485 from `~/Library/Input Methods/Lingxi.app`. Input-source helper selected Lingxi after the temporary process changes; a later observation reported ABC, so no final active-source claim or forced reselection is made. Configuration and user data were not cleared. Test document remains open rather than discarding possible user edits.
- After source cleanup, `swift test --package-path apple/macos --filter PanelGeometryTests` exited0; a fresh skip-build repeat confirmed233 XCTest cases,1 skipped,0 failures, and19 Swift Testing functions passed. These existing tests do not prove the reported transient is fixed. Full macOS package, live-cloud acceptance and performance percentiles were not rerun/certified in this investigation.
- Root cause: not established. Fix: none. New regression: none, because the actual failure has not been reproduced. Status: BLOCKED on correlating the naked-eye failure with a reproducible captured transition.
- Structural review findings: measurement and drawing recompute layout rather than consuming one applied snapshot; content size and final placement are separate writes; synchronous first-row callbacks can reenter refresh. These are review targets, NOT proven causes of this report. The no-anchor `update(frame:)` path has no production InputController call site in the search and must not be promoted to the diagnosis.
- Further speculative behavior patches are stopped. User subsequently restricted redesign to the candidate-window width algorithm only; all other UI design stays unchanged. The broader snapshot/render-update design was withdrawn and must not be implemented. A width-only design still requires review and evidence before implementation/shipping; settled geometry tests alone do not prove the original failure fixed.

## Width-lock experiment (2026-11-05, abandoned)

- Purpose: discriminate whether TextEdit clipping coincides with L2 widening the panel (398 → ~448pt). Temporary change locked collapsed-horizontal L2 to the L1 width and wrapped overflow to a second row. Not a design proposal: the approved design keeps L2 width unconstrained by L1.
- Launching the worktree bundle directly (nohup, then `open -n`) never received IMK client input. Temporarily replacing `~/Library/Input Methods/Lingxi.app` (backup `/tmp/lingxi-prod-backup-20261105`, sha256 `e5437174…`) produced activations; Notes typed and showed the expected wrap, TextEdit reported no input. The TextEdit discrimination was never obtained.
- User rejected the wrapped presentation as a serious regression. Experiment code reverted (`git diff --exit-code` on Sources clean), diagnostic dist bundle deleted, production restored from backup and hash-verified (PID34321).
- Result: inconclusive. Width-lock/wrap is ruled out as a product direction, not as a diagnostic signal.

No root-cause or fix-completion claim is made.
