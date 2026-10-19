# SDD ledger — plan: docs/superpowers/plans/2026-10-18-l1-l2-l3-behavior-revision.md

## Setup

- Worktree: `/Volumes/TBU4/Workspace/Lingxi-l1-l2-l3-impl`
- Branch: `feat/l1-l2-l3-behavior-revision`
- Base: `9df71e2` (recorded before Task 0)
- Authority: `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`
- Execution: subagent-driven; one implementer at a time, task reviewer after every task.

## Preflight task/interface scan

| Pair | Shared surface | Finding / ruling |
|---|---|---|
| 0→1 | Approved spec, old docs, wire names | Task 0 must close old rank/reorder/Continuation semantics before new canonical records are implemented. **Ruling:** Task 0 first. |
| 1↔2 | `ValidatedL2Candidate`, `L2RegistrationStamp`, Engine token registry, commit source | Task 1 defines shared records; Task 2 consumes them and owns token mint/consume. **Ruling:** no Task 2 implementation before Task 1 contract tests. |
| 1↔3 | `L2RequestStamp`, `L2Result`, parser proof, FFI payload | Task 1 freezes fields and limits; Task 3 implements validation and delivery. **Ruling:** provider changes must conform to Task 1 records. |
| 1↔4 | `AssociationIdentity`, `AssociationAcceptProof`, Tab wire | Task 1 defines identity/proof; Task 4 owns UI acceptance and atomic two-segment commit. **Ruling:** Swift cannot construct proof. |
| 1↔5 | provider scopes, config revisions, consent | Task 1 wire scope is consumed by Task 5 migration/routing. **Ruling:** config gates must fail closed and invalidate old revisions. |
| 1↔6 | `L3ProviderResponse`, `L3CorrectionResult`, `ProducedSpanProof`, receipt records | Task 1 schema is consumed by Task 6 validator/ledger. **Ruling:** generic old rewrite apply cannot be used as the new provider boundary. |
| 1↔7 | old type/entry names | Task 7 closes remaining paths after implementation; it may not reintroduce old semantics. **Ruling:** historical types can remain only as explicit rejects/adapters. |
| 2↔3 | Engine token registration and L2 overlay publication | Task 2 owns token lifetime; Task 3 must register only validated results and roll back failed publication. **Ruling:** no Swift-owned candidate text. |
| 2↔4 | normal candidate selection and Association two-segment commit | Task 2 owns L1/L2 Engine confirmation; Task 4 adds Association preview and uses the same confirm path. **Ruling:** one host atomic receipt, one Engine confirm. |
| 2↔5 | `l2_enabled`, `l2_replacement_slots`, provider mode | Task 5 supplies config gates; Task 2/3 read the resulting snapshot only. **Ruling:** missing L2 gate defaults false, slots fallback 2. |
| 2↔6 | commit receipts and ProducedSpanLedger | Task 2 registers only successful L1/L2/Association receipts; Task 6 consumes those receipts. **Ruling:** failed/stale receipts never enter the ledger. |
| 3↔4 | L2 candidate overlay, association overlay, CandidatePanel | Task 3 publishes validated payloads; Task 4 renders them and owns Tab. **Ruling:** UI never performs validation or fabricates identity. |
| 3↔5 | Provider routing, budgets, privacy scope | Task 5 routes/gates providers; Task 3 schedules one L2 request and returns to L1 on failure. **Ruling:** no second Scheduler or provider retry. |
| 3↔6 | Scheduler generation and request families | Task 3 owns L2 request family; Task 6 owns separate sentence correction generation. **Ruling:** L3 must not be invalidated merely by later typing outside the target sentence. |
| 4↔5 | Tab behavior and settings | Task 4 consumes settings/capability snapshot; Task 5 owns persisted values. **Ruling:** settings UI worktree is already merged; do not create a parallel settings implementation. |
| 4↔6 | `InputController`, `SemanticEvent`, commit/句界 paths | Task 4 changes Tab only; Task 6 changes sentence boundary and L3. **Ruling:** preserve one host event loop and explicitly test precedence. |
| 5↔6 | L3 consent/provider/capability | Task 5 persists gates; Task 6 enforces them before dispatch/write. **Ruling:** no consent or macOS probe means no L3 request. |
| 6↔7 | old Track C preview/apply and final cleanup | Task 6 may leave lower-level proof helpers; Task 7 proves old user-visible paths are closed. **Ruling:** keep reusable proof primitives only when they cannot bypass the new validator. |

## Per-task self-consistency scan

| Task | Own files/interfaces/tests | Finding / ruling |
|---|---|---|
| 0 | docs only; `rg` validation | No product dependency. Must complete before Task 1. |
| 1 | Rust/FFI/Swift records and round-trip tests | New shared `format` records are an intended addition; no implementation before schema tests. |
| 2 | Engine token/commit/L1 baseline and p99 tests | Uses Task 1 records; Engine remains canonical owner. |
| 3 | Rust L2 parser/proof/scheduler/overlay tests | Uses Task 1/2; provider response truncates before validation as specified. |
| 4 | macOS panel/normalizer/InputController/association tests | Uses Task 1/2/3 payloads; Tab fallback is explicit and non-consuming. |
| 5 | settings/provider/privacy Swift tests | Existing settings UI is reused; no parallel worktree/settings implementation. |
| 6 | Rust ledger/validator + macOS Track C/host/undo tests | Uses exact HostReadbackWindow/HostRangeProof split and one atomic replace. |
| 7 | old entry closure/docs/final search | Runs after product tasks; does not change authority spec without a new approval. |

## Rulings

- `Ruling: execute sequentially from Task 0 through Task 7 — shared Rust/FFI/Swift contracts and Engine ownership make parallel implementers unsafe; this costs wall-clock but prevents ABI drift and merge conflicts.`
- `Ruling: use the approved spec over any stale code or old plan — the product behavior changed intentionally; old rank/reorder/Continuation paths are migration inputs or explicit rejects only.`
- `Ruling: do not create a second settings implementation — the settings worktree was already merged before this execution branch.`

## Progress

- Task 0: completed (doc sync verified; reviewer APPROVED; no product code)
- Task 1: completed (`762133b`, `597808c`, `2c608f0`; shared format/AI/Engine/FFI contracts frozen; reviewers APPROVED)
  - Verification: `cargo test -p format` 50 passed; `cargo test -p ai -p format` passed after cleanup-order correction; `cargo test -p ai --test l2_provider_contract` 9 passed; `cargo test -p engine` 136 unit + 16 ownership tests and other integration tests passed; `cargo check -p ffi` passed; `cargo test -p ffi --test ai_wire --test cloud_l2_wire` 54 + 12 passed; `cargo clippy -p ai -p ffi --lib -- -D warnings` passed; `git diff --check` passed.
  - Known validation boundary: full `cargo test -p ffi` was blocked once by the repository memory gate at 3.8 GiB (<4.0 GiB); `cargo clippy -p ai -p ffi --tests -- -D warnings` remains blocked by pre-existing unused imports/dead code in `core/crates/ffi/tests/cloud_l2_end_to_end.rs`, the documented baseline file.
- Task 2: completed (`e69d4ff`, `f07760e`; Engine L1/L2 ownership baseline plus single-owner L2 scheduler slice)
  - Engine reviewer APPROVED: 20 ownership tests pass; `l1_track_a_p99.rs` uses 30 independent full-capacity starts × 3 rounds, provider/scheduler absent, with debug p99 measurements ~0.24–0.25 ms and reset-independence checks.
  - L2 scheduler reviewer P0 fixed before commit: an early L2 timer no longer swallows a same-generation L1 candidate timer. The new slot uses Local 100+650=750ms and Cloud 300+7700=8000ms absolute deadlines, one-shot dispatch, generation binding, cancellation/stale delivery, privacy gate, and payload/stamp cross-binding; 10 focused scheduler tests pass. Legacy candidate/TrackBC paths remain intact.
  - Verification after scheduler slice: `cargo test -p ai` all tests passed; `cargo clippy -p ai --all-targets -- -D warnings` passed; `cargo check -p ffi` passed; `cargo test -p engine --test l2_commit_ownership --test l1_track_a_p99` 20+2 passed; `git diff --check` passed.
  - Validation boundary: release p99 was attempted but blocked by repository memory gate at 3.7 GiB (<4.0 GiB); debug p99 passed. Legacy TrackBC cohort constants 1600/16000 remain for the explicitly retained legacy path; new L2 uses the approved 750/8000 budget.
- Task 3: completed (`a05bd7a`; bounded L2 validation examples and pure first-page tail overlay)
  - `L2ProviderResponse::validate_locally` remains the sole raw-provider cleaning/proof boundary: it trims and removes line breaks, rejects missing/noncanonical pinyin, filters current-page text and duplicates before the provider cap, preserves response order, locally proves surviving claims, and drops invalid siblings without poisoning valid later words. Added concrete Engine-backed tests for `tishici` where `提示此` is rejected and `提示词` survives, plus `鸟儿` context reaching `feixiang` and proving `飞向`/`飞翔` in order.
  - Added `core/crates/ai/src/l2_overlay.rs`: replacement slots are restricted to 1/2 (default 2); overlays bind the full `L2RequestStamp`; L1 order/identity remains fixed; only page 0 receives an up-to-two tail; no placeholder slots; displaced full-page L1 tail is retained for later pages; current-page duplicates are dropped; highlight changes affecting appended/displaced identities fail closed; associations remain separate and bounded to 3 with their accept tokens; no Engine token is minted. `registration_input()` hands validated candidates and registration stamp to the Engine owner.
  - Verification: `cargo test -p ai` passed all unit/integration/doc tests; `cargo clippy -p ai --all-targets -- -D warnings` passed; focused `l2_overlay` 11/11 and `l2_provider_contract` 11/11 passed; `cargo check -p ffi` and prior engine ownership/p99 tests remain green. Swift/UI/L3 and provider/FFI host wiring are intentionally deferred to later tasks.
- Task 4: partial (`e83ce8c`; fail-closed macOS Association UI/Tab slice; completion depends on Task 5 host wiring)
  - Added Swift mirrors for `CommitSource`, `AssociationKind`, `AssociationIdentity`, `AssociationDisplay` (including 32-byte anchor digest), accept token/proof, and atomic receipt; invalid identity/source/empty text/zero IDs fail closed. The default `NotConnectedAssociationBridge` returns preview failure and no receipt, so Tab is not consumed and no text is written until a real bridge is installed.
  - Added the dedicated `.associationAccept` semantic/dispatch route. Tab accepts an Association only when the display is valid; modified Tab, ordinary candidate navigation, digits, Space, Enter, and page navigation keep their existing routes. A connected bridge owns the single atomic host write; InputController does not issue a second `insertText`. Hiding the candidate panel clears Association state. The old independent continuation window is closed for ordinary users by default while its compatibility types remain.
  - CandidatePanel renders an independent Association row above candidates and reserves exactly 22pt without changing candidate cell widths/relative geometry; the existing star path and ordinary candidate frame remain untouched pending validated L2 payload wiring. `AssociationContractTests` pass 9/9, Association Tab/fallback tests pass, Association geometry passes 1/1, `swift build --package-path apple/macos --target InputController` passes, and `git diff --check` passes. A clean HEAD reproduces the 10 existing modifier expectation failures in the full KeyEventNormalizer class; current Task 4 adds no modifier behavior and its new tests pass.
  - Explicit deferral to Task 5: no production call currently converts Rust `L2Overlay`/Association payloads into `AssociationDisplay`, no Rust-backed Association preview/atomic bridge exists, and no L2 candidate/star payload is connected to the panel. Task 4 must not be marked complete until Task 5 supplies and tests that boundary.
- Task 5: completed (`eb67130`, `6f13ccb`; configuration/privacy/provider routing, real Cloud/Local L2 dispatch, Rust-owned result provenance, overlay/Association publication, cancellation and stale-result gates)
  - Verification: Swift focused 31/31 passed; Rust focused `host::l2::tests` 10/10 passed; `git diff --check` passed. Full ffi still has 24 pre-existing selection versioned fixture failures; workspace fmt remains blocked by pre-existing formatting errors. Independent review of `51b97d4..6f13ccb` PASS; review: `/Volumes/TBU4/Workspace/Lingxi-l1-l2-l3-behavior-revision/task-5-review.md`.
- Task 6: partial / blocked (`d7a06e0`, `76dbd4c`, `a7c0023`, `60b499f`, `a34f8c2`, `f0fccdd`, `2c95234`; canonical Rust ledger/validator, H4/H5/M1 fixes, BYOK L3 provider/dispatcher, Rust-minted host proof wire, public HostSupport capability, real AppKit NSTextView adapter, Rust FNV interop vectors, and fail-closed ordinary IMK seam). Task 6 production constraints are now explicit: ordinary IMK remains L1 + authorized BYOK L2; L3 requires a cooperating host that supplies document facts, exact UTF-16 readback, validated one-sentence replacement, and native undo. The AppKit adapter and HostSupport SDK are tested, but cross-process IMK-to-host binding and the final Rust `mark_replaced`/native undo callback loop are not connected. Review: `/Volumes/TBU4/Workspace/Lingxi-l1-l2-l3-behavior-revision/task-6-review.md`; follow-up reports: `byok-host-review.md`, `l3-digest-fix-report.md`, `appkit-host-adapter-report.md`, `host-support-product-report.md`. Do not start Task 7 until a cooperating application integration closes this boundary and is independently approved. Current main additionally includes `ece12a6` CloudL2 integration fix, `28d9a4f` build/install provenance gates, `1b3f084` approved cooperating-host revision, and `6a2563e` public SDK. Real signed install passed; full Swift and full ffi suites retain legacy fixture failures documented in reports.
- Task 7: pending
