# Three Dictionary Quality Rounds Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> Execution record: [three-round evaluation report](../../eval/2026-11-20-dictionary-quality-rounds.md). Checked items have evidence in the task branch. The unchecked corpus and quality items require traceable source groups, verified correction labels, or production auxiliary resources as detailed in the report.

**Goal:** Improve first choice and auxiliary selection with attributable changes to the base book, extension book and auxiliary index.

**Architecture:** Preserve `.lx`, the offline Rust scorer and the explicit auxiliary state machine. Reuse the corpus builder, canonical key generator, CLI diagnostics, and source-cluster comparator. Perform independent A/B comparisons before promoting default behavior.

**Tech Stack:** Rust workspace, Python corpus tools, macOS host performance instrumentation.

**Spec:** `docs/superpowers/specs/2026-11-20-dictionary-quality-three-rounds-design.md`

## Global Constraints

- Work in `dictionary-quality` and isolated child worktrees. Scope commits to each tested deliverable. `main` stays at the starting revision.
- Run Cargo from `core/` using `../apple/Scripts/cargo-guarded.sh cargo …`. On low memory (below 4 GiB), defer and check again before the next attempt. Batch checks for 2–3 compatible changes.
- Use eight layouts, base and base+domain, frozen inputs and resource identities, three same-host interleaved release runs, paired deltas by source group, minimum 10 independent groups with nonzero differences and predeclared one-sided 5% threshold. Record engine/host P50/P95/P99, enforce key P95 ≤ 5 ms and first visible P95 ≤ 20 ms for default hot-path changes.
- Keep source, dictionary payload and auxiliary table licenses independently auditable. Document test evidence and unresolved release criteria for every round.

## Review Focus

- A short clause from a held-out sentence also occurs in a training sentence. Exclude it from the release evaluation even across training sources in task 1.
- Exact homophones swap order with context. Verify both directions, and retain common-word and multi-reading regressions in task 2.
- A valid domain word competes with a full base pool. Distinguish final-list visibility from lattice participation in task 3.
- A lower-ranked match beyond the visible page stays selectable after explicit auxiliary input. Preserve relative order and restore the original frame with Escape in task 4.
- A physical key belongs to both a double-pinyin layout and auxiliary mode. Exercise the actual key sequence using the existing collision layouts in task 4.

### Task 1 — Connect training exclusions to evaluation

**Files:** `core/tools/corpus/corpus/{heldout,clean,cli}.py`, `core/tools/corpus/tests/test_heldout.py`, `core/Makefile`, `docs/eval/2026-11-20-candidate-quality.md` (baseline historical record is append-only, put new runs in a separate report).

**Interfaces:** Existing `split(all_path: Path, train_path: Path, heldout_path: Path, cap: int = 20000) -> SplitStats`; `candidate_quality.compare(baseline, candidate, mapping, *, seed, metric="top1")` reads rows with `data_row`, `cluster_id`, `bucket` and optional `auxiliary_code`.

- [x] Reproduce a held-out sentence that yields a clause occurring in a training row. Assert the overlap disappears and the next clean unique clause fills the cap. Cover a repeated clause in two selected parents.
- [x] Run `uv run pytest tests/test_heldout.py` from `core/tools/corpus` and observe the new regression fail.
- [x] Repair the existing split while preserving the training selection. Collect capped output in source order only after screening eligible clauses against normalized training clauses. Keep the flat-text split exploratory until its group identities can be verified.
- [ ] Trace raw Wiki documents and LCCC conversations upstream of `clean`. For release evaluation, freeze three disjoint source-grouped batches and screen their texts against both training sources. Prefer original labeled samples if upstream IDs or the training corpus manifest are insufficient. Preserve file hashes, sample-group IDs and derivation records. Validate with the existing comparator. Record unavailable evidence explicitly.
- [x] Run `uv run pytest` from `core/tools/corpus`, record the new tests and commit the split fix independently.

### Task 2 — Base book and scorer audit

**Files:** `core/Makefile`, `core/tools/corpus/corpus/lexicon/`, `core/crates/engine/src/scorer.rs`, `core/crates/engine/tests/candidate_ranking.rs`, `docs/eval/`.

- [x] Categorize development misses with `lingxi query --explain` and dictionary lookup. Record affected key groups, base dictionary membership and whether target is present in the final pool. Trace exact consumers of the score terms before changing them.
- [ ] Use documented, permitted corrections for independently verified spelling and reading gaps. Pin selection and the opposite-context rival in a real L1 regression. Keep corpus-derived scoring and resource provenance verifiable.
- [ ] Compare baseline, data-only, engine-only and combined if both surfaces change. Record gain/loss counts for all eight layouts and both resource modes. Commit proven fixes after `cargo test -p engine --test candidate_ranking` and corpus tests.

### Task 3 — Extension integration

**Files:** `core/crates/engine/src/{lexicon.rs,lattice/arcs.rs,candidates/}`, `core/crates/engine/tests/domain_completion.rs`, `docs/eval/`.

- [x] Use existing domain and candidate-diagnostic fixtures to distinguish the filled base budget, same-text/reading duplicates, supported domain words below the cutoff, and visible exact-prefix candidates missed by the lattice.
- [ ] For evidenced clipping, evaluate a bounded source merge before lattice arcs, sharing `Lexicon` identity and `Scorer` scoring. Preserve the total budget and user entries. Measure domain gains and base/default regressions before promoting any alternative.
- [x] Run `cargo test -p engine --test domain_completion --test candidate_ranking`. Remove replaced code only once a new path has passed release gates. Commit independently verified fixes and record score/recall evidence.

### Task 4 — Auxiliary resource and matching

**Files:** `core/crates/engine/src/auxiliary/`, `core/crates/engine/src/engine/auxiliary.rs`, `core/crates/engine/tests/{auxiliary,auxiliary_latency}.rs`, `core/tools/auxiliary/`, `docs/eval/`.

- [x] Trace import through activation and physical trigger entry into frozen L1 candidates. Exercise multi-code exact rows, a derived word, no match, Escape, no active resource, and Microsoft/Sogou/Ziguang trigger collisions. Use a permitted table and independently labeled expected codes.
- [ ] Resolve validated matcher or wiring defects with the existing aux index. For proven candidate absence after explicit activation, evaluate bounded extra lookup by reading and code prefix. Use the frozen path to preserve the order and identity of existing matches.
- [x] Run `cargo test -p engine --test auxiliary --test auxiliary_latency` plus the resource importer tests and data replay. Record coverage, target rank before/after, zero-result controls and timing. Commit each validated change.

### Task 5 — Integration and verification

- [x] Review each child diff against its brief and compare evidence before integrating reviewed commits into `dictionary-quality`. Main track owns the corpus and reports while the other track owns engine code and tests.
- [x] Run guarded `cargo fmt --all -- --check`, guarded `cargo clippy --workspace --all-targets --all-features -- -D warnings`, guarded `cargo test --workspace` and `uv run pytest` from `core/tools/corpus`. Run applicable native keyboard tests and native timing for any changed production path. Record pass counts and blockers.
- [x] Have an independent agent review the whole diff against `793d7416`. Fix and reverify findings. Commit the final report with frozen data and resource hashes, exact scores, latency and any remaining promotion blocks.
