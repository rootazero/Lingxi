# Character-Level Composition Evidence Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a generic character-boundary backoff to `base.lx` so productive short expressions can survive L1 search when word-level bigram evidence is absent.

**Architecture:** Store quantized start and adjacent-character backoff values in two optional `lm` sections. `Scorer` consults them only on word-level misses; offline `lx-build` counts and packs the values. Existing base/domain paths and C ABI stay unchanged.

**Tech Stack:** Rust workspace (`lm`, `engine`, `lx-build`), existing `.lx` generic sections, CLI acceptance fixtures.

**Spec:** `docs/superpowers/specs/2026-11-09-character-level-composition-evidence-design.md`

## Global Constraints

- Word-level `SSUC`/`BSUC` hits, user-word scoring, personal n-gram interpolation and spelling penalties are unchanged.
- Missing character sections preserve `unigram + backoff_penalty`; partial or malformed sections fail loading.
- Character pairs use `min_bigram` (default 3); backoffs are clamped to `[-4, 0]`, never a positive bonus.
- No new FFI handle, host resource, network, clock, platform type, specific-Hanzi rule or dictionary additions.
- Run Cargo through `/tmp/lingxi-productive-cargo.py`; no coverage or performance claim without output.
- Do not touch heldout until implementation, data and formula are frozen on probes/dev/negative controls.
- Do not overwrite official `core/data/out`, installed IMEs or user learning data. No commit, merge, push or installation in this plan without separate user authorization.

## Review Focus

- A word-level hit and a character miss coexist: the hit must retain its exact old score.
- Rare/noisy adjacent pairs below `min_bigram` must not receive a better backoff.
- User words on either side of a transition must not gain static character evidence.
- Old resources without `CHST`/`CHBI` and resources containing only one section must follow different, explicit paths.
- Character backoff may change ordinary whole-word ranking; controls and the existing quality suite must measure that, not only six probes.

---

### Task 1: Character tables and scorer fallback

**Files:**
- Create: `core/crates/lm/src/character.rs`
- Modify: `core/crates/lm/src/record.rs`, `core/crates/lm/src/model.rs`, `core/crates/lm/src/lib.rs`, `core/crates/lm/src/error.rs`
- Modify: `core/crates/engine/src/scorer.rs`

**Interfaces:**
- Produces: `CharTables::from_rows(start: Vec<(u32, f32)>, pairs: Vec<(u32, u32, f32)>) -> Result<CharTables, lm::Error>`, `CharTables::write(&self, &mut Writer)`.
- Produces: `CharacterModel::start_backoff(&self, char: char) -> Option<f32>` and `pair_backoff(&self, previous: char, next: char) -> Option<f32>`.
- Consumes: existing `LanguageModel::from_container`, `Scorer::breakdown`, `format::quant::{encode_logp, decode_logp}`.

- [ ] **Step 1: Write failing `lm` character-table tests**

Add tests for six-/ten-byte little-endian records, deterministic sorting and duplicate handling, mapped/owned lookup parity, quantization, absent lookups, both-sections-absent compatibility, one-section rejection and malformed ordering rejection. Use abstract codepoints such as `U+0041/U+0042`, not report phrases.

- [ ] **Step 2: Run tests and verify RED**

Run: `python3 /tmp/lingxi-productive-cargo.py test -p lm character`
Expected: compilation fails because `character` / `CharTables` / `CharacterModel` do not exist.

- [ ] **Step 3: Implement the optional character model**

Define `TAG_CHST = *b"CHST"`, `TAG_CHBI = *b"CHBI"` and packed records. `LanguageModel::from_container` loads a character model only when both sections exist; `from_tables` has none. Keep lookup read-only binary search and validate ordering at the resource boundary.

- [ ] **Step 4: Write failing scorer tests**

In `scorer.rs`, cover: word hit unchanged; start and pair misses use the table; missing entries use -4; user words retain fixed backoff; no character model retains old behavior. Add a small lattice test where the old path is pruned but the character-backed path survives.

- [ ] **Step 5: Run scorer tests and verify RED, then implement**

Run: `python3 /tmp/lingxi-productive-cargo.py test -p engine scorer`
Expected: new assertions fail before the scorer fallback is wired. Implement the fallback only inside the existing `(Some(_), None)` branch and only for non-user transitions.

- [ ] **Step 6: Run Task 1 verification**

Run: `python3 /tmp/lingxi-productive-cargo.py test -p lm -p engine`
Expected: all tests pass. Record the result in the ledger; do not commit.

### Task 2: Offline character counting and packing

**Files:**
- Create: `core/tools/lx-build/src/character.rs`
- Modify: `core/tools/lx-build/src/counts.rs`, `core/tools/lx-build/src/commands/count.rs`, `core/tools/lx-build/src/commands/pack.rs`, `core/tools/lx-build/src/lib.rs`
- Modify: `core/Makefile` only to pass the explicit character-count directory for `base` and `retained-base`.

**Interfaces:**
- Consumes: `CharTables` from Task 1.
- Produces: `CharCounts::{add_line, merge}` over Unicode scalars and deterministic TSV writers/readers for `char-unigram.tsv`, `char-start.tsv`, `char-bigram.tsv`.
- Produces: `pack --char-counts <DIR>`; absent means old resource behavior, a partial trio is an error.

- [ ] **Step 1: Write failing count tests**

Use whitespace, punctuation, empty lines and non-BMP scalars. Assert that totals equal the sum of unigram/start counts, adjacency never crosses lines, parallel chunks equal sequential counts, and TSV output is byte-deterministic.

- [ ] **Step 2: Run count tests and verify RED**

Run: `python3 /tmp/lingxi-productive-cargo.py test -p lx-build character`
Expected: failure because `CharCounts` is absent.

- [ ] **Step 3: Implement raw character counting**

Collect character counts only during the final count pass, alongside existing bigram collection. Reuse the existing chunk merge architecture; do not reread corpora for a second character-only pass.

- [ ] **Step 4: Write failing pack tests**

Cover the exact clamp formula, `min_bigram`, omission of values clamped to -4, partial input rejection, build-id change when character input changes, optional old behavior, and `CHST`/`CHBI` readback from the produced `.lx`.

- [ ] **Step 5: Implement character packing**

Compute `N` and `L` from the TSV counts, quantize with existing `format::quant`, include the three files in build identity, and report retained counts and section bytes. Pass `--char-counts` only for base products; domain keeps entries-only semantics.

- [ ] **Step 6: Run Task 2 verification**

Run: `python3 /tmp/lingxi-productive-cargo.py test -p lx-build`
Expected: all tests pass. Record the result; do not commit.

### Task 3: Isolated full build and acceptance measurement

**Files:**
- Create under `/tmp/lingxi-acceptance-20261109T0840/character-evidence/`: build identity, logs, measurements and final report only.
- Modify: `docs/superpowers/specs/2026-11-09-character-level-composition-evidence-design.md` with measured outcomes.

**Interfaces:**
- Consumes: Tasks 1–2 binaries and existing frozen fixtures in `core/assets/eval/productive-phrases`.
- Produces: PASS/FAIL/BLOCKED/NOT MEASURED by gate; no installation by default.

- [ ] **Step 1: Run workspace gates before full data work**

Run fmt check, clippy, workspace tests and coverage through the shared guard. Run the existing macOS productive offline replay where the environment permits; label secure-input skips honestly.

- [ ] **Step 2: Build an isolated retained-base resource**

Use the existing licensed inputs and `retained-base` recipe with a new `DATA` directory. Record HEAD, dirty diff hash, binary/resource/input SHA-256, command, elapsed time and peak memory. Never replace official files.

- [ ] **Step 3: Measure development conditions**

Run both schemes with AI/context/learning absent on probes/dev/negative. Compare against `accuracy-*-search-existing-prunefix.json`. If six probes are not all in the top five or controls regress, mark FAIL and do not run heldout for tuning.

- [ ] **Step 4: Freeze and run heldout once**

Only after the formula and resource are frozen by Step 3, run heldout and the existing formal quality/performance measurements. Report P50/P95/P99, resource-size increment and load/memory deltas separately.

- [ ] **Step 5: Record the disposition**

Update the spec and ledger with exact numbers and unmeasured items. Stop before installation unless every L1 gate passes and the user reconfirms replacement of the actual IME bundle.
