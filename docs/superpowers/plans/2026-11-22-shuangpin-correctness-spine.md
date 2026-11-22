# Shuangpin Correctness Spine Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make all seven existing double-pinyin schemes use one separator-aware decoding/display spine while preserving raw Enter, correction, fallback, L2 proof, host behavior, and latency.

**Architecture:** Add a small borrowed unit projector inside the existing `pinyin::shuangpin` module, then make display and DAG edge construction consume the same raw spans. Keep Exact/fuzzy/correction and L2 proof separate. Converge scheme metadata without changing numeric ABI, route macOS apostrophe only inside active Chinese double-pinyin composition, and prove the result with native tests and an interleaved baseline comparison.

**Tech Stack:** Rust workspace (`pinyin`, `engine`, `ffi`), Cargo integration tests and release FFI latency example, Swift/XCTest/IMK on macOS, Windows Rust host tests.

**Spec:** `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md`

## Global Constraints

- Work only in `/Volumes/TBU/Workspace/Lingxi-shuangpin-correctness` on branch `shuangpin-correctness`; never commit to `main`.
- Before every Cargo build/test/run group, run `memory_pressure`; if available memory is below 4 GiB, wait rather than starting another compiler.
- `raw_input`, decoded pronunciation, and `display_pinyin` remain separate. Enter always commits the original ASCII keys, including apostrophes.
- L1 works without AI. Do not add Tokio, threads, clocks, locks, network access, or new dependencies to input code; Rayon remains tools-only.
- Do not rewrite DAG, candidate assembly, fallback policy, L2 proof, or scheme switching. Reuse their existing seams.
- A valid exact pair absorbs one immediately following apostrophe into its raw span. Display may show the separator, but proof never treats it as a syllable.
- Invalid pairs preserve raw display and L2 fail-closed behavior, while existing neighbor-key correction remains available when correction is enabled.
- Preserve every per-module published keymap golden. `lo/luo` and existing zero-initial choices are contracts, not bugs to “fix” opportunistically.
- FFI and Windows numeric scheme codes are append-only. Do not reorder existing QuanPin, seven double-pinyin schemes, or NineKey codes.
- macOS apostrophe enters Rust only for an active Chinese composition using any double-pinyin scheme. QuanPin, empty composition, period, and slash behavior remain unchanged.
- No new candidate region, hint, popup, token, theme role, animation, Custom scheme, mixed QuanPin/Shuangpin decoding, or AI behavior.
- GB/T 34947-2017 remains blocked until an authoritative complete mapping is readable. Do not implement `gb2017` from secondary web tables.
- Report P50/P95/P99, machine, dictionary, profile, warmup, samples, baseline commit, and A/A noise. Never claim latency or accessibility compliance from an unrun plan.
- Commits use `<type>(<scope>): <summary>` with types allowed by the repository; no attribution trailers.

## Review Focus

1. Leading, repeated, and trailing apostrophes must preserve raw input and must not panic or invent syllables — pinned in Tasks 2–4.
2. Invalid exact pairs must retain correction-on behavior while correction-off and L2 Exact proof reject them — pinned in Tasks 3–4.
3. Empty composition, QuanPin, period, slash, and Escape-adjacent apostrophe behavior must not be captured by the new macOS route — pinned in Task 6.
4. Forty-eight-key production input must be measured at its accepted length; 256-key direct display must not be reported as production key latency — pinned in Tasks 1 and 8.
5. VoiceOver and keyboard behavior must be observed with the new marked text, not inferred from unit tests — pinned in Task 9.

---

### Task 1: Expand the performance harness and freeze the baseline

**Files:**
- Modify: `core/crates/ffi/examples/installed_dictionary_latency.rs`
- Modify: `core/crates/engine/tests/l1_track_a_p99.rs`
- Create: `docs/eval/2026-11-22-shuangpin-correctness-performance.md`

**Interfaces:**
- Consumes: existing `INSTDICT_LATENCY_*` JSON lines and the 30-syllable × 64-candidate engine fixture.
- Produces: a seven-double-pinyin-plus-QuanPin matrix and a preserved baseline binary under ignored `.gstack/baseline/`; later tasks compare against this binary without rebuilding it.

- [ ] **Step 1: Add failing matrix assertions**

In `l1_track_a_p99.rs`, add `shuangpin_matrix_uses_all_registered_schemes` asserting the matrix contains `xiaohe`, `ziranma`, `microsoft`, `sogou`, `abc`, `jiajia`, and `ziguang`, each with the same 30-syllable/64-candidate fixture and nearest-rank P50/P95/P99 output. Add a 48-key stress case asserting `engine.keys().len() == 48` after typing 48 accepted keys and remains 48 after a 49th.

In the FFI example, make the main case list contain QuanPin plus all seven double-pinyin schemes. Assert its emitted `scheme_matrix` equals the actual cases rather than maintaining a separate hard-coded list.

- [ ] **Step 2: Run the focused tests and verify RED**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test -p engine --test l1_track_a_p99
```

Expected: the new matrix/stress assertions fail because the existing performance path is QuanPin-only and lacks the new stress assertion.

- [ ] **Step 3: Generalize only the harness**

Refactor the existing engine fixture builder to accept `InputScheme` and encode the same syllables through each scheme's existing table. Keep QuanPin's existing test and budgets unchanged; add the seven-scheme matrix without duplicating fixture logic.

Change the FFI example's main scheme list to `[("quanpin",0),("xiaohe",1),("ziranma",2),("microsoft",3),("sogou",4),("abc",5),("jiajia",6),("ziguang",7)]`, emit that actual list in `INSTDICT_LATENCY_FIXTURE`, and retain the existing operation scopes and JSON schema. Do not enable AI, learning, network, or candidate-panel rendering.

- [ ] **Step 4: Verify the harness and build the baseline executable**

```bash
memory_pressure
cargo test -p engine --test l1_track_a_p99
cargo test -p engine --test shuangpin_input
cargo build --release -p ffi --example installed_dictionary_latency
mkdir -p .gstack/baseline
cp target/release/examples/installed_dictionary_latency .gstack/baseline/installed_dictionary_latency-main
```

Expected: tests PASS and the baseline executable exists. This is a test-harness commit, not a latency improvement claim.

- [ ] **Step 5: Record A/A baseline with a real read-only dictionary**

Use an existing real `base.lx`; record its absolute path and SHA-256. Run the preserved binary twice with identical arguments using its established per-operation warmup and sampling controls:

```bash
DICT=/absolute/path/to/base.lx
for round in 1 2; do
  .gstack/baseline/installed_dictionary_latency-main \
    --dict "$DICT" --warmup 200 --samples 2000 \
    > ".gstack/baseline/a${round}.jsonl"
done
```

Task 8 performs seven paired A/B rounds with these same per-operation settings; one execution is one measured round and must not be relabeled as one sample. Save machine, OS, architecture, release profile, dictionary identity, command, and initial A/A P50/P95/P99 differences in `docs/eval/2026-11-22-shuangpin-correctness-performance.md`. If no real dictionary is available, record `BLOCKED: baseline dictionary unavailable`; do not fabricate numbers.

- [ ] **Step 6: Commit**

```bash
git add core/crates/ffi/examples/installed_dictionary_latency.rs core/crates/engine/tests/l1_track_a_p99.rs docs/eval/2026-11-22-shuangpin-correctness-performance.md docs/eval/2026-11-22-shuangpin-correctness-performance.md
git commit -m "test(core): expand shuangpin performance matrix"
```

### Task 2: Introduce shared double-pinyin units and separator-aware display

**Files:**
- Modify: `core/crates/pinyin/src/shuangpin/mod.rs`
- Modify: `core/crates/pinyin/src/scheme.rs`
- Test: `core/crates/pinyin/tests/shuangpin_schemes.rs`

**Interfaces:**
- Consumes: `Scheme::decode_pair`, `Scheme::decode_single`, `syllable(id: u16)`, and raw UTF-8-compatible ASCII keys.
- Produces: the following crate-private interface; consumed length is 2, 3 with trailing apostrophe, or 1:

```rust
pub(crate) enum ShuangpinUnit<'a> {
    Pair { id: u16, raw: &'a [u8], consumed: usize },
    Single { spec: SyllableSpec, raw: &'a [u8] },
    Separator { raw: &'a [u8] },
    Invalid { raw: &'a [u8], consumed: usize },
}

pub(crate) fn unit_at(
    table: &Scheme,
    keys: &'a [u8],
    offset: usize,
) -> Option<ShuangpinUnit<'a>>;
```

`Pair` is Exact-only. `Invalid` also represents an invalid pair so Task 3 can retain correction attempts; `Single` is produced only for a decodable final key.

- [ ] **Step 1: Write failing display/unit-contract tests through `InputScheme`**

Add tests with these exact Xiaohe assertions:

```rust
assert_eq!(xiaohe.display_pinyin(b"ni'hc"), "ni'hao");
assert_eq!(xiaohe.display_pinyin(b"hc'"), "hao'");
assert_eq!(xiaohe.display_pinyin(b"ni''hc"), "ni''hao");
assert_eq!(xiaohe.display_pinyin(b"'hc"), "'hao");
assert_eq!(xiaohe.display_pinyin(b"hch"), "haoh");
assert_eq!(xiaohe.display_pinyin(b"ap"), "ap");
```

Retain all existing odd/invalid and `uurufa → shurufa` assertions. Add direct unit tests inside `shuangpin/mod.rs` for consumed lengths 2, 3, and 1; integration tests must use the public `InputScheme` behavior rather than exposing units publicly.

- [ ] **Step 2: Run and verify RED**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test -p pinyin --test shuangpin_schemes display
```

Expected: separator cases fail because `display_pinyin` uses mechanical two-byte chunks.

- [ ] **Step 3: Implement the borrowed unit projector and display loop**

Define the unit enum and `unit_at` in `shuangpin/mod.rs`, without adding a new file. Recognition order is standalone apostrophe, valid/invalid two-key pair (optionally absorbing one trailing apostrophe), then final single key. A single-key or invalid unit retains its raw bytes for display; only an exact pair supplies a decoded syllable.

Replace `scheme.rs::display_pinyin` with a forward loop over `unit_at`, appending `syllable(id)` for exact pairs, `'` when consumed length is 3, and raw bytes otherwise. Capacity may be preallocated, but unit lookup itself must not allocate.

- [ ] **Step 4: Run focused and full pinyin tests**

```bash
memory_pressure
cargo test -p pinyin --test shuangpin_schemes
cargo test -p pinyin
```

Expected: PASS, including every published keymap golden.

- [ ] **Step 5: Commit**

```bash
git add core/crates/pinyin/src/shuangpin/mod.rs core/crates/pinyin/src/scheme.rs core/crates/pinyin/tests/shuangpin_schemes.rs
git commit -m "fix(pinyin): share shuangpin display units"
```

### Task 3: Feed shared units into ordinary DAG edges without losing correction

**Files:**
- Modify: `core/crates/pinyin/src/shuangpin/mod.rs`
- Test: `core/crates/pinyin/tests/shuangpin_schemes.rs`
- Test: `core/crates/engine/tests/shuangpin_input.rs`

**Interfaces:**
- Consumes: Task 2's `ShuangpinUnit`, existing `pair_edges`, `EdgeOptions::{PLAIN,correction}`, and `Edge.len`.
- Produces: ordinary separator edges and pair edges whose length is 2 or 3; Exact/fuzzy/correction kinds and single-key fallback semantics remain unchanged.

- [ ] **Step 1: Write failing edge and candidate tests**

Add pinyin assertions for Xiaohe `ni'hc`: at offset 0 the exact `ni` edge has `len == 3`; at offset 3 the exact `hao` edge has `len == 2`; offset 2 cannot start an arc. For `hc'`, the `hao` edge has `len == 3`. A standalone separator yields the existing separator spec with length 1.

Add correction regression for Xiaohe `ap`: Exact is absent; correction enabled can produce `ao` through `p → o`; correction disabled produces no pair edge. Apply the same rule with a trailing apostrophe and assert the corrected edge consumes length 3.

Add engine tests using the existing TSV fixture:

```rust
let mut e = engine("xiaohe");
type_keys(&mut e, b"ni'hc");
assert_eq!(e.display_pinyin(), "ni'hao");
assert!(texts(&e, &e.frame()).contains(&"你好".to_string()));
assert_eq!(e.handle(KeyEvent::Enter).commit.as_deref(), Some("ni'hc"));
```

Add `ni''hc` to pin the DAG's actual behavior: L1 may cross the extra separator, raw Enter remains `ni''hc`; a leading separator produces no normal Chinese arc and never panics.

- [ ] **Step 2: Run and verify RED**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test -p pinyin --test shuangpin_schemes edges
cargo test -p engine --test shuangpin_input separator
cargo test -p engine --test shuangpin_input correction
```

Expected: ordinary separator/pair-span tests fail; existing correction tests identify any accidental correction regression.

- [ ] **Step 3: Refactor `edges_at` and `pair_edges` minimally**

Dispatch through `unit_at`. Emit separator edges only for standalone units. Pass the unit's consumed length into the existing pair-edge builder so all Exact/fuzzy/correction alternatives share the same raw span. When exact decoding is absent, retain the existing fuzzy and neighbor-key correction attempts; do not gate correction on `ShuangpinUnit::Pair` being exact. Preserve the last-single-key and zero-candidate fallback paths.

- [ ] **Step 4: Run all affected suites**

```bash
memory_pressure
cargo test -p pinyin
cargo test -p engine --test shuangpin_input
cargo test -p engine --test display_pinyin
cargo test -p engine --test l1_edit_dag
```

Expected: all listed suites PASS. The DAG suite guards the correction budget and bounds while the Shuangpin suite guards host-visible behavior.

- [ ] **Step 5: Commit**

```bash
git add core/crates/pinyin/src/shuangpin/mod.rs core/crates/pinyin/tests/shuangpin_schemes.rs core/crates/engine/tests/shuangpin_input.rs
git commit -m "fix(engine): preserve shuangpin separator spans"
```

### Task 4: Pin raw, display, candidate, fallback, and L2 boundaries together

**Files:**
- Modify: `core/crates/engine/tests/display_pinyin.rs`
- Modify: `core/crates/engine/tests/shuangpin_input.rs`
- Modify: `core/crates/engine/src/engine/l2/tests.rs`

**Interfaces:**
- Consumes: Task 3 spans and existing `Engine::enter`, frame preedit, fallback, and L2 parse-proof APIs.
- Produces: behavioral proof only; no new production API.

- [ ] **Step 1: Add failing/contract tests before any further production change**

Cover all seven schemes with table-generated `ni hao` keys joined by one apostrophe. For each, assert readable display contains `ni` and `hao`, Space commits `你好`, and Enter commits the exact original key bytes. Retain existing partial-selection Enter (`好de`) and semicolon tests.

For Xiaohe add: trailing `hc'`, leading `'hc`, repeated `ni''hc`, invalid `ap`, and no-apostrophe `hcde`. Assert display/raw behavior exactly; do not require spaces. Assert the two-key zero-candidate fallback still runs only under its existing conditions.

For L2, assert a single-syllable `ni'` proof consumes the trailing apostrophe in its key span but contributes only syllable `ni`. Assert `ni''hc` cannot produce a two-syllable Exact proof when the walker does not match the extra separator. No fuzzy/corrected edge may become an Exact proof.

- [ ] **Step 2: Run the contract suites**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test -p engine --test display_pinyin
cargo test -p engine --test shuangpin_input
cargo test -p engine l2::tests
```

Expected: PASS from Tasks 2–3. If an assertion fails, fix the shared unit/span implementation rather than weakening the contract or changing raw Enter.

- [ ] **Step 3: Commit the integration proof**

```bash
git add core/crates/engine/tests/display_pinyin.rs core/crates/engine/tests/shuangpin_input.rs core/crates/engine/src/engine/l2/tests.rs
git commit -m "test(engine): pin shuangpin raw and proof boundaries"
```

### Task 5: Converge scheme metadata while preserving public order and numeric ABI

**Files:**
- Modify: `core/crates/pinyin/src/scheme.rs`
- Modify: `core/crates/pinyin/src/shuangpin/mod.rs`
- Modify: `core/crates/pinyin/src/registry.rs`
- Modify: `core/crates/ffi/src/host.rs` only for stable-code assertions/tests if its existing test location permits; otherwise use the existing FFI integration test file
- Modify: `platform-only/windows/tests/host_l1.rs`

**Interfaces:**
- Produces: `BuiltinDoublePinyin::descriptor() -> DoublePinyinDescriptor` with fields `name: &'static str`, `label: &'static str`, `table: &'static shuangpin::Scheme`; existing `canonical_name`, `table`, `BUILTIN_TABLES`, `BUILTIN_NAMES`, and `InputScheme::by_name` signatures remain source-compatible.

- [ ] **Step 1: Add alignment and compatibility tests**

Assert every `BuiltinDoublePinyin::ALL` entry's descriptor name, label, and table match its existing methods; every registry entry resolves back to the same identity; `BUILTIN_TABLES` contains each descriptor exactly once. Pin UI order `quanpin,xiaohe,ziranma,microsoft,sogou,abc,jiajia,ziguang,ninekey`.

Pin existing numeric mapping exactly: QuanPin 0, Xiaohe 1, Ziranma 2, Microsoft 3, Sogou 4, ABC 5, Jiajia 6, Ziguang 7, NineKey 8. On Windows, retain the test proving unknown scheme settings return `configError` while prior settings and disk bytes remain unchanged.

- [ ] **Step 2: Run metadata tests and verify RED where the descriptor is absent**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test -p pinyin registry
cargo test -p ffi scheme
cargo test --manifest-path platform-only/windows/Cargo.toml scheme
```

Expected: new descriptor assertions fail to compile or fail until implemented; existing unknown-scheme tests must already pass.

- [ ] **Step 3: Implement descriptors without changing FFI order**

Add the descriptor type and exhaustive descriptor match in `scheme.rs`. Derive canonical name/table from it. Make `BUILTIN_TABLES` and `BUILTIN_NAMES` reference descriptor entries rather than repeating independent name/table strings; preserve their public shapes and UI order. Keep `ffi::host::SCHEME_NAMES` as the independent append-only ABI array with a comment explaining why it is not reordered to match UI.

- [ ] **Step 4: Run all scheme and host tests**

```bash
memory_pressure
cargo test -p pinyin
cargo test -p ffi scheme
cargo test --manifest-path platform-only/windows/Cargo.toml
```

Expected: PASS, including seven schemes, unknown-name failure, unchanged settings, and stable NineKey code.

- [ ] **Step 5: Commit**

```bash
git add core/crates/pinyin/src/scheme.rs core/crates/pinyin/src/shuangpin/mod.rs core/crates/pinyin/src/registry.rs core/crates/ffi platform-only/windows/tests/host_l1.rs
git commit -m "refactor(pinyin): unify shuangpin scheme metadata"
```

### Task 6: Route macOS apostrophe through the real InputController boundary

**Files:**
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Test: `apple/macos/Tests/FrameGateTests/ControllerInputV2Tests.swift`
- Test: `apple/macos/Tests/FFIBridgeTests/RustFFIBackendLocalCandidateTests.swift` or the existing FFI display test selected by `rg -l 'displayPinyin' apple/macos/Tests/FFIBridgeTests`

**Interfaces:**
- Consumes: current language, active composition, current `InputScheme`, existing mixed-ASCII handler, and Rust host frame.
- Produces: one narrow predicate used by the existing apostrophe route; no new controller state or UI.

- [ ] **Step 1: Write failing real-controller tests**

Construct controller input events rather than calling only the Rust engine. For Chinese + Xiaohe + active composition `ni`, apostrophe followed by `hc` must keep composition in Rust, produce `ni'hao` marked text/panel echo, expose `你好`, and Enter must commit `ni'hc`.

Retain/add explicit countercases: empty-composition apostrophe keeps existing mixed-ASCII behavior; QuanPin active composition is unchanged; period and slash are unchanged; non-Chinese input is unchanged; Escape leaves the existing route usable afterward.

- [ ] **Step 2: Run the focused XCTest and verify RED**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness/apple/macos
swift test --filter FrameGateTests
```

Expected: the double-pinyin active-composition case fails because the controller currently enters mixed ASCII and resets the engine.

- [ ] **Step 3: Add the narrow route condition**

Before the existing mixed-ASCII apostrophe interception, check exactly: Chinese language, nonempty active composition, and a double-pinyin scheme. When all are true, fall through to the normal Rust key path. Every other case continues through the existing mixed-ASCII branch. Do not special-case individual schemes or change period/slash handling.

- [ ] **Step 4: Run controller and FFI display tests**

```bash
swift test --filter FrameGateTests
swift test --filter FFIBridgeTests
```

Expected: PASS, including actual marked text, panel echo, candidate, raw Enter, and countercases.

- [ ] **Step 5: Commit**

```bash
git add apple/macos/Sources/InputController/InputController.swift apple/macos/Tests/FrameGateTests/ControllerInputV2Tests.swift apple/macos/Tests/FFIBridgeTests
git commit -m "fix(macos): route shuangpin apostrophe composition"
```

### Task 7: Prove Windows scheme round trips without adding GB

**Files:**
- Modify: `platform-only/windows/tests/host_l1.rs`
- Modify: `platform-only/windows/src/ffi_host.rs` only if a test exposes an actual existing seven-scheme wiring defect

**Interfaces:**
- Consumes: existing `scheme_name` and `scheme_code` mappings and settings persistence tests.
- Produces: regression proof for seven schemes; no new scheme and no production change if tests already pass.

- [ ] **Step 1: Add exhaustive Windows mapping tests**

For each `(name, code)` pair from Task 5, assert `scheme_code(scheme_name(code)) == Some(code)` and the reverse name mapping is exact. Include unknown names/codes and assert no panic. Re-run the unknown-settings test proving `configError`, retained prior settings, and unchanged disk bytes.

- [ ] **Step 2: Run and verify behavior**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1
```

Expected: PASS without production edits. If RED, make the smallest mapping-only fix; do not add GB or change numeric codes.

- [ ] **Step 3: Commit only if files changed**

```bash
git add platform-only/windows/src/ffi_host.rs platform-only/windows/tests/host_l1.rs
git commit -m "test(windows): pin shuangpin scheme round trips"
```

If Step 1 adds no new test value because Task 5 already covers identical assertions, record that fact and skip this empty commit rather than duplicating tests.

### Task 8: Run the interleaved after/baseline comparison and record the result

**Files:**
- Modify: `core/crates/ffi/examples/installed_dictionary_latency.rs` only if Task 1 left a harness defect
- Modify: `core/crates/engine/tests/l1_track_a_p99.rs` only if the matrix needs correction
- Modify: `docs/eval/2026-11-22-shuangpin-correctness-performance.md`

**Interfaces:**
- Consumes: Task 1's preserved baseline binary and identical dictionary/arguments.
- Produces: baseline A/A and baseline-versus-branch evidence for all seven schemes; a merge gate, not a marketing average.

- [ ] **Step 1: Build and preserve the branch probe**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo build --release -p ffi --example installed_dictionary_latency
cp target/release/examples/installed_dictionary_latency .gstack/baseline/installed_dictionary_latency-branch
```

- [ ] **Step 2: Run A/B/A/B with identical inputs**

Use the same dictionary, machine, release profile, `--warmup 200 --samples 2000`, operations, and case order as Task 1. Perform seven paired rounds, alternating baseline and branch within each round:

```bash
for round in 1 2 3 4 5 6 7; do
  .gstack/baseline/installed_dictionary_latency-main \
    --dict "$DICT" --warmup 200 --samples 2000 \
    > ".gstack/baseline/round-${round}-main.jsonl"
  .gstack/baseline/installed_dictionary_latency-branch \
    --dict "$DICT" --warmup 200 --samples 2000 \
    > ".gstack/baseline/round-${round}-branch.jsonl"
done
```

Save raw JSONL under ignored `.gstack/baseline/` and record commands plus hashes.

- [ ] **Step 3: Evaluate both absolute and relative gates**

For every scheme and operation report P50/P95/P99. Check key handling P95 ≤ 5 ms and L1 first-candidate-visible FFI proxy P95 ≤ 20 ms. Compute per-scheme/operation P95 regression against baseline and the baseline A/A noise band. Fail review when regression exceeds `max(5%, baseline A/A noise)`; do not average schemes together.

Run the 30-syllable × 64-candidate matrix and 48-key stress test. A separate direct `InputScheme::display_pinyin` 256-key microbenchmark is optional and must be labeled non-production; no 256-key candidate-latency claim is allowed.

- [ ] **Step 4: Record PASS, FAIL, or BLOCKED honestly**

Update `docs/eval/2026-11-22-shuangpin-correctness-performance.md` with raw result paths, table, noise, environment, and gate result. If performance regresses, stop and profile; if dictionary or manual host rendering is unavailable, mark only that scope blocked. Never convert a missing measurement into PASS.

- [ ] **Step 5: Commit the evaluation**

```bash
git add docs/eval/2026-11-22-shuangpin-correctness-performance.md core/crates/ffi/examples/installed_dictionary_latency.rs core/crates/engine/tests/l1_track_a_p99.rs
git commit -m "docs(core): record shuangpin latency comparison"
```

### Task 9: Full verification, accessibility evidence, and review handoff

**Files:**
- Modify: `docs/eval/2026-11-22-shuangpin-correctness-performance.md` only for final verification references
- Create: `docs/eval/2026-11-22-shuangpin-correctness-acceptance.md`

**Interfaces:**
- Consumes: all previous task results and the actual macOS application/controller.
- Produces: reproducible verification report and a clean branch ready for independent code review.

- [ ] **Step 1: Run Rust formatting, lint, and workspace tests**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness
memory_pressure
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo test --manifest-path platform-only/windows/Cargo.toml
```

Expected: all PASS. Do not run tests from repository subdirectories that lack the workspace manifest; use the commands above.

- [ ] **Step 2: Run complete relevant macOS tests**

```bash
cd /Volumes/TBU/Workspace/Lingxi-shuangpin-correctness/apple/macos
swift test --filter FrameGateTests
swift test --filter FFIBridgeTests
```

Run the wider macOS suite if the branch changes shared test fixtures or if the focused suites expose coupling. Record exact commands and results.

- [ ] **Step 3: Perform the real keyboard and VoiceOver smoke test**

Install/run this worktree's macOS IME using the repository's existing development workflow. With VoiceOver enabled, type Xiaohe `ni'hc`, observe `ni'hao`, navigate and select `你好`, then repeat and press Enter to obtain raw `ni'hc`. Record actual VoiceOver announcements, focus behavior, duplicate announcements, and keyboard-only candidate selection. Check Escape followed by empty-composition apostrophe, QuanPin, period, and slash countercases.

If the host lacks a real IME session or VoiceOver, mark this check BLOCKED with the exact missing capability; do not mark Task 9 complete.

- [ ] **Step 4: Confirm scope and blocked GB status**

Verify no `gb2017`, Custom, mixed decoding, new UI, new dependency, or unrelated AI change appears in `git diff main...HEAD`. Record that GB/T 34947-2017 remains blocked pending the authoritative complete mapping.

- [ ] **Step 5: Commit acceptance evidence and request independent review**

```bash
git add docs/eval/2026-11-22-shuangpin-correctness-performance.md docs/eval/2026-11-22-shuangpin-correctness-acceptance.md
git commit -m "docs: record shuangpin correctness acceptance"
```

Then run the prescribed independent code review and address findings before any final ship/commit decision. Do not claim the whole task complete while tests, accessibility, performance, or review remain red or blocked.

---

## Blocked separately: GB/T 34947-2017

No implementation task is authorized until the official complete mapping can be read and independently tested. The official standard identity is known, but prior preview image requests returned zero bytes. When unblocked, write a separate spec amendment covering exact key mappings, provenance, append-only macOS/FFI/Windows identities, and tests; do not silently expand this plan.
