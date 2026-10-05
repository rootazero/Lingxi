# Multiple Double-Pinyin Schemes and Custom Mapping Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the order-dependent Xiaohe-only `shuangpin::Scheme` with a strongly typed, compiled, fingerprinted double-pinyin model. It supports four builtin schemes and synthetic Custom tables, scheme switching in the engine, and versioned readings/generation protocols. Canonical syllables, `.lx`, the learner and frozen eval assets stay unchanged.

**Architecture:** `lingxi-pinyin` gains a `double_pinyin` module. It covers closed key/syllable types, `DoublePinyinDefinition`, a pure `compile` with aggregate `CompileErrors`, a dense `CompiledDoublePinyinTable` of 4096 bytes or less, an `Fp1` fingerprint over a canonical behavior sequence, and an immutable `DoublePinyinScheme` handle (Builtin enum or `Arc` Custom). It also adds a static scheme metadata table (`registry.rs`) and a serde-free `protocol.rs` (protocol-key parsing, operation-scoped resolver, `encode_keys` with structured unsupported errors). `InputScheme` becomes `QuanPin | DoublePinyin(DoublePinyinScheme)` (Clone, not Copy). `lingxi-engine` gets `Engine::set_scheme`. `lingxi-cli` and `tools/lx-build` read v1 and v2 readings and generation records, write v2 by default, and take every scheme name from the registry.

**Tech Stack:** Rust 2021 workspace (`crates/*`, `tools/lx-build`), std only in `lingxi-pinyin`, serde/serde_json only in `lingxi-cli` and `tools/lx-build`, clap, Python 3 unittest for `tools/experiments`.

**Spec:** `docs/superpowers/specs/2026-10-02-multiple-double-pinyin-custom-mapping-design.md` (§ references below), plus the 2026-10-02 revision of `docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`.

**Scope is fixed:** the four builtin schemes (Xiaohe, Ziranma, Microsoft, Sogou) are the approved first-release hard scope. No task may declare the plan complete with fewer.

**Global Constraints:**

- No GPL code or data in code, tests, fixtures, comments or reports. Never copy or compare against librime, squirrel, rime-ice or qingjian schemas, fixtures or comments (§10).
- No new external dependencies. Hot-path whitelist stays memmap2/zerocopy/thiserror/foldhash/log. `lingxi-pinyin` keeps zero deps. serde stays in `lingxi-cli` and `tools/` only. tokio is forbidden.
- `lingxi-pinyin` and `lingxi-engine` keep `#![forbid(unsafe_code)]`. No networking, clock reads, threads or system API calls. No global registry, mutable `static`, lock or interior mutability.
- Unchanged: the 414 canonical syllables, syllable ids (alphabetical order), `TABLE_HASH = 0x1409_9500_b496_da8d`, the `.lx` format, the dictionary, learner TSV, DAG/lattice/LM semantics, `edges_at` returning `Vec<Edge>`, fuzzy rules shared by syllable id, neighbor correction and placeholder edges.
- The existing public u16 signatures `syllable_id(&str) -> Option<u16>`, `syllable(u16) -> Option<&'static str>` and `prefix_range(&str) -> Option<(u16, u16)>` stay as they are. The new `SyllableId` adapts to them; it does not replace them.
- Double-pinyin input is a–z, one or two keys per syllable. Custom cannot add syllables.
- Out of scope (§12): FFI, Swift, host config, persistence of Custom, scheme file format, `--scheme-file`, dynamic unload, Rime importer, per-scheme fuzzy rules, EdgeBuf, 3+ key syllables, non a–z keys.
- No `unwrap`/`expect` outside tests. Files 200–400 lines (max 800). Functions 50 lines or fewer, nesting 4 or fewer. Constants live in the crate's `constants.rs`.
- Byte-frozen: `assets/eval/*.tsv`, committed `assets/eval/*.readings.json` (v1), `assets/eval/manifest.json`. No task rewrites them.
- Commits: `<type>: <desc>`, type ∈ feat/fix/refactor/docs/test/chore/perf/ci, no signature. Stage named files only.
- **`[G]` Cargo guard.** Every step marked `[G]` (including any `make` target that invokes Cargo) runs serially through this exact sequence. Never run two Cargo commands at once and never background one.
  1. Lock: `lockf -k /tmp/lingxi-cargo.lock sh -c '<memory check> && <command>'`. `/tmp/lingxi-cargo.lock` is the fixed cross-session lock for this plan.
  2. Memory check inside the lock: `vm_stat | awk '/page size of/ {gsub("[^0-9]","",$8); ps=$8} /Pages free/ {f=$3} /Pages inactive/ {i=$3} /Pages speculative/ {s=$3} END {gsub("\\.","",f); gsub("\\.","",i); gsub("\\.","",s); v=(f+i+s)*ps/1024/1024/1024; printf "%.1f\n", v; exit (v < 4.0)}'`. This is an estimate of (free+inactive+speculative), not a reclamation guarantee. Proceed only at 4.0 GiB or more.
  3. Below 4.0: run `purge`, or `sudo -n purge` if `purge` fails (never interactive), then recheck once. Still below 4.0: do not run the command; record "memory gate failed: <value> GiB" in the task report and stop the step. Never delete project, dictionary or build files, never close apps, never ask for a password.
- Worktrees under `.claude/worktrees/` use `DATA=../../../data`. Elsewhere `DATA=data`.

**Hard gate (provenance):** the largest external risk is the provenance of the four tables (§10). It is a decidable blocker, not something to work around. Task 5 gates Xiaohe before its compiled table exists. Tasks 8–10 gate each new scheme before any table value is written. If any of Tasks 5, 8, 9 or 10 hits its stop condition, the plan is **blocked**. Tasks 11–15 depend on all five names and schemes and must not start. Research on other schemes' sources may continue, but no scheme without a passing gate is reported as implemented, and the spec is not marked implemented.

**Review Focus:**

- Compiler diagnostics are deterministic, builtin disambiguation is explicit, and provenance gates run before table data (Tasks 1, 2, 5, 8–10).
- Fingerprint layout, identity, `same_behavior`, `PartialEq`, and operation-scoped resolver collision handling are exact (Tasks 3, 4, 6).
- `set_scheme` preserves same-behavior state and clears only the §8 fields when behavior changes (Task 7).
- Unsupported syllables are rejected structurally, v1 bytes stay compatible, and the registry is the single source of scheme names (Tasks 6, 11, 12, 13).
- Cross-scheme semantic equivalence uses only public engine APIs (Task 14).

---

## Task 1: Closed key/syllable types, Definition, entry diagnostics

**Files:**
- Create: `crates/lingxi-pinyin/src/double_pinyin/mod.rs`, `crates/lingxi-pinyin/src/double_pinyin/types.rs`, `crates/lingxi-pinyin/src/double_pinyin/definition.rs`, `crates/lingxi-pinyin/src/double_pinyin/diagnostics.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs` (add `pub mod double_pinyin;`)

**Interfaces (§4.1, §6):** all types derive `Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord` and keep their fields private unless shown `pub`.
- `pub struct Key(u8)`: `pub fn from_ascii(b: u8) -> Option<Key>` (`b'a'..=b'z'` only), `pub fn index(self) -> usize`, `pub fn ascii(self) -> u8`.
- `pub struct KeyPair(pub Key, pub Key)`
- `pub struct Initial(u8)`: index into `INITIALS`; `pub fn from_text(&str) -> Option<Initial>`, `pub fn as_str(self) -> &'static str`.
- `pub struct Final(u8)`: index into `pub static FINALS: [&str; 33]` in exactly this order: `a, ai, an, ang, ao, e, ei, en, eng, i, ia, ian, iang, iao, ie, in, ing, iong, iu, o, ong, ou, u, ua, uai, uan, uang, ue, ui, un, uo, v, ve`. `pub fn from_text(&str) -> Option<Final>`, `pub fn as_str(self) -> &'static str`.
- `pub struct SyllableId(u16)` (< 414), used only inside `double_pinyin` and its new APIs: `pub fn from_text(&str) -> Option<SyllableId>` (via `syllable_id`), `pub fn get(self) -> u16`, `impl TryFrom<u16> for SyllableId { type Error = u16; }` (returns the rejected value), `impl From<SyllableId> for u16`.
- `pub struct ZeroInitialEntry { pub pair: KeyPair, pub syllable: SyllableId }`
- `pub struct DoublePinyinDefinition { pub initials: Vec<(Key, Initial)>, pub finals: Vec<(Key, Vec<Final>)>, pub zero_initial: Vec<ZeroInitialEntry>, pub overrides: Vec<(KeyPair, SyllableId)>, pub canonical: Vec<(SyllableId, KeyPair)>, pub unsupported: Vec<SyllableId> }` (derives `Clone, Debug, PartialEq, Eq` only).
- `impl DoublePinyinDefinition { pub fn from_text_rules(initials: &[(&str, &str)], finals: &[(&str, &[&str])], zero_initial: &[(&str, &str)], overrides: &[(&str, &str)], canonical: &[(&str, &str)], unsupported: &[&str]) -> Result<DoublePinyinDefinition, CompileErrors> }`. Key strings are one a–z letter and pair strings exactly two. This is the only string entry point and yields `InvalidKey/InvalidInitial/InvalidFinal/InvalidSyllable`. As the §4.1 outer helper, it adds same-key `(k, initial)` to `initials` for every single-letter `INITIALS` member only when that `Initial` value does not already appear in `initials`; if initial `b` is explicitly mapped to key `v`, it must not auto-add `b→b`. The compiler itself only sees explicit entries.
- `pub enum CompileError` with variants in exactly the §6 order and fields: `InvalidKey{input:String}`, `InvalidInitial{input:String}`, `InvalidFinal{input:String}`, `InvalidSyllable{input:String}`, `Duplicate{field:DefinitionField, entry:EntryKey}`, `NotZeroInitial{pair:KeyPair, syllable:SyllableId}`, `PairConflict{pair:KeyPair, syllables:Vec<SyllableId>}`, `Unreachable{syllable:SyllableId}`, `UnsupportedButReachable{syllable:SyllableId, pairs:Vec<KeyPair>}`, `AmbiguousEncoding{syllable:SyllableId, pairs:Vec<KeyPair>}`, `CanonicalNotReachable{syllable:SyllableId, pair:KeyPair}`, `CanonicalForUnsupported{syllable:SyllableId, pair:KeyPair}`. Derives `Clone, Debug, PartialEq, Eq, PartialOrd, Ord`.
- `pub enum DefinitionField { Initials, Finals, ZeroInitial, Overrides, Canonical, Unsupported }`; `pub enum EntryKey { Key(Key), Final(Key, Final), Pair(KeyPair), Syllable(SyllableId) }`.
- `pub struct CompileErrors(Vec<CompileError>)`: `pub(crate) fn from_unsorted(errors: Vec<CompileError>) -> Option<CompileErrors>` (None when empty; otherwise each `Vec` field sorted ascending, then the list sorted and deduplicated); `pub fn as_slice(&self) -> &[CompileError]`.
- `pub(crate) fn validate_entries(def: &DoublePinyinDefinition) -> Vec<CompileError>`: §4.2 step 1, `Duplicate` (exact duplicates included) and `NotZeroInitial` (syllable text starts with any `INITIALS` member).

Steps:
- [ ] RED: tests in `types.rs`: `Key::from_ascii` accepts all 26 lowercase letters and rejects `b'A'`, `b'\''`, `0`, `255`; `SyllableId::from_text` covers all 414 `syllable(id)` texts and rejects `"lo2"`; `SyllableId::try_from(414)` is `Err(414)`; `Initial` has 23 values and `Final` 33, each `from_text(as_str())` round-trips; every `FINALS` entry is a suffix of some canonical syllable.
- [ ] RED: tests in `diagnostics.rs` and `definition.rs`, one synthetic definition per error kind: duplicate initial key, duplicate final `(Key, Final)`, exact-duplicate override, duplicate canonical syllable, duplicate unsupported, `NotZeroInitial` for a zero-initial entry with syllable `"ba"`, invalid key `"A"`, invalid initial `"q2"`, invalid final `"uaa"`, invalid syllable `"xx"`. Two permutations of the same faulty definition produce identical `as_slice()`. Add a `from_text_rules` auto-fill test where initial `b` is explicitly mapped to key `v`; assert the resulting `initials` contains `v→b` and does not contain auto-added `b→b`.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::`. Expected: FAIL (unresolved module `double_pinyin`).
- [ ] GREEN: implement the types, `from_text_rules`, `validate_entries` and `CompileErrors::from_unsorted`.
- [ ] Run `[G] cargo test -p lingxi-pinyin`. Expected: PASS (existing shuangpin tests untouched).
- [ ] Commit: `feat: add typed double-pinyin definition and entry diagnostics`

## Task 2: Compiler, dense table, single-key ranges

**Files:**
- Create: `crates/lingxi-pinyin/src/constants.rs` (`PAIR_NONE: u16 = 0xFFFF`, `PAIR_COUNT: usize = 676`, `KEY_COUNT: usize = 26`, `UNSUPPORTED_WORDS: usize = 7`, `TABLE_MAX_BYTES: usize = 4096`), `crates/lingxi-pinyin/src/double_pinyin/compile.rs`, `crates/lingxi-pinyin/src/double_pinyin/table.rs`, `crates/lingxi-pinyin/src/double_pinyin/tests/synthetic.rs` (`#[cfg(test)]` fixture)
- Modify: `crates/lingxi-pinyin/src/lib.rs` (`mod constants;`), `crates/lingxi-pinyin/src/double_pinyin/mod.rs`

**Interfaces (§4.2, §5.1):**
- `pub fn compile(def: &DoublePinyinDefinition) -> Result<Compiled, CompileErrors>`; `pub struct Compiled { pub table: CompiledDoublePinyinTable, pub report: CompileReport }`.
- `pub struct CompileReport { pub overrides: Vec<(KeyPair, Vec<SyllableId>, SyllableId)>, pub unsupported: Vec<SyllableId>, pub multi_pair: Vec<(SyllableId, Vec<KeyPair>, KeyPair)> }`. `overrides` lists every override with its rule-expansion candidate set (empty, one, or a resolved conflict) and the winning syllable. Sorted; not part of identity.
- `pub struct CompiledDoublePinyinTable { pair: [u16; 676], single: [SingleEntry; 26], encode: [[u8; 2]; 414], unsupported: [u64; 7], fingerprint: SchemeFingerprint }` (private fields; `Clone, Debug, PartialEq, Eq`). Until Task 3, the fingerprint field holds `pub(crate) const FP_UNSET: SchemeFingerprint`, which Task 3 deletes.
- `pub struct SingleEntry { tag: u8, lo: u16, hi: u16 }`: sentinel `(0, 0, 0)`; `tag == 1` is the closed range `lo..=hi`.
- `decode_pair(&self, first: u8, second: u8) -> Option<u16>`, `decode_single(&self, key: u8) -> Option<SyllableSpec>`, `encode(&self, id: u16) -> Option<[u8; 2]>`, `is_unsupported(&self, id: u16) -> bool`: O(1), no allocation; non a–z bytes, id ≥ 414, `PAIR_NONE`, no entry and unsupported all give None, never a panic.
- `const _: () = assert!(core::mem::size_of::<CompiledDoublePinyinTable>() <= TABLE_MAX_BYTES);`
- Single rule (§5.1): key with an `initials` mapping uses that initial as prefix, otherwise its literal letter; then `prefix_range(prefix)`; None means no entry.

Steps:
- [ ] RED: in `tests/synthetic.rs`, `pub(crate) fn synthetic() -> DoublePinyinDefinition` via `from_text_rules`. It is an invented layout (not any published scheme) that reaches every canonical syllable not declared unsupported, declares exactly one syllable unsupported, and has at least one override, one zero-initial entry and one multi-pair syllable with a `canonical` choice.
- [ ] RED: tests: all 676 pairs equal a naive reference expansion written in the test (initial × final filtered by `syllable_id`, plus zero_initial, plus overrides); all 26 singles equal the §5.1 rule computed independently; every supported id round-trips `encode → decode_pair`; the unsupported id encodes to None and no pair decodes to it; `decode_pair(b'A', b'a')`, `decode_single(b'0')` and `encode(414)` are None; `size_of` ≤ 4096.
- [ ] RED: one test per step-6 diagnostic: `PairConflict`, `Unreachable`, `UnsupportedButReachable`, `AmbiguousEncoding`, `CanonicalNotReachable` (canonical outside the set, and a different canonical for a single-pair syllable), `CanonicalForUnsupported`; plus a definition with three independent faults that reports all three in sorted order.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::`. Expected: FAIL (unresolved `compile`, `CompiledDoublePinyinTable`).
- [ ] GREEN: implement `compile` in §4.2 order (validate, expand, conflicts, overrides, single, encode diagnostics, aggregate), the table and the decoders.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::`. Expected: PASS.
- [ ] Run `[G] cargo clippy -p lingxi-pinyin --all-targets -- -D warnings`. Expected: PASS.
- [ ] Commit: `feat: compile double-pinyin definitions into dense tables`

## Task 3: Canonical behavior sequence and Fp1 fingerprint

**Files:**
- Create: `crates/lingxi-pinyin/src/double_pinyin/fingerprint.rs`
- Modify: `crates/lingxi-pinyin/src/double_pinyin/table.rs`, `crates/lingxi-pinyin/src/double_pinyin/compile.rs`, `crates/lingxi-pinyin/src/constants.rs` (`SERIALIZATION_VERSION: u16 = 1`, `FNV_OFFSET: u64 = 0xcbf2_9ce4_8422_2325`, `FNV_PRIME: u64 = 0x0000_0100_0000_01b3`, `FP1_DOMAIN_A: &[u8] = b"lingxi.double-pinyin.fp.v1.a\0"`, `FP1_DOMAIN_B: &[u8] = b"lingxi.double-pinyin.fp.v1.b\0"`, `SEQ_LEN: usize = 2386`)

**Interfaces (§5.2, §5.3):**
- `#[non_exhaustive] pub enum FingerprintVersion { Fp1 }`; `pub struct SchemeFingerprint { pub version: FingerprintVersion, pub digest: [u8; 16] }`.
- `impl SchemeFingerprint { pub fn to_hex(&self) -> String; pub fn parse_hex(version: FingerprintVersion, s: &str) -> Option<SchemeFingerprint> }` (32 lowercase hex only).
- `pub(crate) const fn canonical_sequence(pair: &[u16; 676], single: &[SingleEntry; 26], encode: &[[u8; 2]; 414], unsupported: &[u64; 7]) -> [u8; SEQ_LEN]`. Layout: `b"LXDP"` | u16 `1` | u64 `TABLE_HASH` | u16 `414` | `0x01` + 676×u16 | `0x02` + 26×(u8, u16, u16) | `0x03` + 414×2 bytes (unsupported `00 00`) | `0x04` + 7×u64; all little-endian. `SEQ_LEN = 4+2+8+2+1+1352+1+130+1+828+1+56`.
- `pub(crate) const fn fp1(seq: &[u8; SEQ_LEN]) -> SchemeFingerprint`: `digest = fnv(A ++ seq).to_le_bytes() ++ fnv(B ++ seq).to_le_bytes()`; const so builtin tables compute it at build time.
- `CompiledDoublePinyinTable::fingerprint(&self) -> SchemeFingerprint`; `same_behavior(&self, other: &Self) -> bool` (fingerprints differ → false; equal → compare `pair`, `single`, `encode`, `unsupported`).

Steps:
- [ ] RED: tests: `SEQ_LEN` equals the sum above and the const equals `canonical_sequence(..).len()`; the first 16 bytes are `LXDP`, `01 00` and `TABLE_HASH` little-endian; FNV-1a-64 of `b""` is `0xcbf29ce484222325` and of `b"a"` is `0xaf63dc4c8601ec8c`; permuting every `Vec` in `synthetic()` gives an equal fingerprint; changing one override gives a different one; `to_hex` is 32 chars of `[0-9a-f]` and `parse_hex` round-trips; `parse_hex` rejects 31 chars and uppercase.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::fingerprint`. Expected: FAIL (unresolved items).
- [ ] GREEN: implement the sequence and `fp1`, wire the fingerprint into `compile`, delete `FP_UNSET`.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::`. Expected: PASS.
- [ ] Commit: `feat: fingerprint compiled double-pinyin tables with fp1`

## Task 4: Custom handle, identity, registry metadata, protocol keys and operation resolver

**Files:**
- Create: `crates/lingxi-pinyin/src/double_pinyin/handle.rs`, `crates/lingxi-pinyin/src/registry.rs`, `crates/lingxi-pinyin/src/protocol.rs`
- Modify: `crates/lingxi-pinyin/src/lib.rs`, `crates/lingxi-pinyin/src/double_pinyin/mod.rs`, `crates/lingxi-pinyin/src/double_pinyin/table.rs` (`#[cfg(test)] pub(crate) fn with_fingerprint(self, fp: SchemeFingerprint) -> Self`, crate-private test helper only)

**Interfaces (§2, §9.2, §9.4, §9.5).** This task lands only what works without a real builtin table. `DoublePinyinScheme::builtin`, `InputScheme::DoublePinyin`, `resolve_scheme` and `encode_keys` land in Task 6.
- `#[non_exhaustive] pub enum BuiltinDoublePinyin { Xiaohe }` with `pub const ALL: &'static [BuiltinDoublePinyin]`. Tasks 8–10 add one variant each.
- `pub enum DoublePinyinSchemeId { Builtin(BuiltinDoublePinyin), Custom(SchemeFingerprint) }`.
- `pub struct DoublePinyinScheme(Repr)`; `enum Repr { Custom(Arc<CompiledDoublePinyinTable>) }` (Task 6 adds `Builtin`).
- `impl DoublePinyinScheme { pub fn custom(def: &DoublePinyinDefinition) -> Result<Self, CompileErrors>; pub fn from_compiled(table: Arc<CompiledDoublePinyinTable>) -> Self; pub fn id(&self) -> DoublePinyinSchemeId; pub fn table(&self) -> &CompiledDoublePinyinTable; pub fn same_behavior(&self, other: &Self) -> bool }`.
- Manual `PartialEq`/`Eq`: Custom equal when `Arc::ptr_eq` or (fingerprint equal and full behavior table equal). No `Hash`. `same_behavior`: fingerprint differs → false; equal → full table compare.
- `registry.rs`: `pub struct SchemeMeta { pub protocol: &'static str, pub display: &'static str, pub kind: SchemeKind }`; `pub enum SchemeKind { QuanPin, Builtin(BuiltinDoublePinyin) }`; `pub const SCHEMES: &[SchemeMeta]` (quanpin first, then builtins in `ALL` order); `pub fn meta_by_protocol(name: &str) -> Option<&'static SchemeMeta>`; `pub fn meta_of(which: BuiltinDoublePinyin) -> &'static SchemeMeta`; `pub fn names() -> impl Iterator<Item = &'static str>`. Read-only metadata, no Custom, no constructors.
- `protocol.rs`:
  - `pub enum ProtocolKey { QuanPin, Builtin(BuiltinDoublePinyin), Custom(SchemeFingerprint) }`; `pub fn parse_protocol_key(s: &str) -> Result<ProtocolKey, ProtocolError>`. Builtin names come from `registry::meta_by_protocol`; Custom is `custom-fp1-<32 lowercase hex>`; any other `custom-` prefix is `UnknownFingerprintVersion`; everything else is `UnknownKey`.
  - `pub trait SchemeResolver { fn resolve(&self, fp: &SchemeFingerprint) -> Option<Arc<CompiledDoublePinyinTable>>; }`
  - `pub struct OperationTables(Vec<Arc<CompiledDoublePinyinTable>>)`: `pub fn new(tables: Vec<Arc<CompiledDoublePinyinTable>>) -> Result<OperationTables, ProtocolError>` returns `Collision` when two tables share a fingerprint and `same_behavior` is false; implements `SchemeResolver`. Owned by one caller for one operation.
  - `pub enum ProtocolError { UnknownKey{key:String}, UnknownFingerprintVersion{key:String}, NoResolver{key:String}, Unresolved{key:String}, FingerprintMismatch{key:String}, Collision{fingerprint:String} }`.

Steps:
- [ ] RED: tests: `ptr_eq` clones are equal; one definition compiled twice gives equal handles with `same_behavior` true; `synthetic()` table versus a copy with a different `pair` entry re-stamped via `with_fingerprint` is unequal with `same_behavior` false; `id()` of a Custom is `Custom(fp)`; `parse_protocol_key` accepts `quanpin`, `xiaohe` and `custom-fp1-` + 32 hex, rejects `Xiaohe`, `ziranma` (not registered yet), `custom-fp2-00000000000000000000000000000000`, `custom-fp1-0000000000000000000000000000000` and uppercase hex; `OperationTables::new` on the collision pair returns `Collision`, and on two equal tables succeeds; `OperationTables::resolve` returns the table for its fingerprint and None otherwise; `registry::names()` yields `["quanpin", "xiaohe"]`.
- [ ] Run `[G] cargo test -p lingxi-pinyin protocol:: registry:: double_pinyin::handle`. Expected: FAIL (unresolved modules).
- [ ] GREEN: implement the handle, registry and protocol items above.
- [ ] Run `[G] cargo test -p lingxi-pinyin`. Expected: PASS.
- [ ] Commit: `feat: add double-pinyin custom identity and protocol resolver`

## Task 5: Provenance gate and Xiaohe source record (blocks Task 6)

**Files:**
- Create: `crates/lingxi-pinyin/tests/provenance.rs`, `assets/licenses/xiaohe-double-pinyin/SOURCE.md` (plus `LICENSE*` when the upstream has one)
- Modify: `crates/lingxi-pinyin/src/registry.rs` (add `pub provenance: &'static str` to `SchemeMeta`; quanpin uses `""`, Xiaohe `"xiaohe-double-pinyin"`)

**Interfaces (§10):**
- Every `BuiltinDoublePinyin::ALL` member maps through `registry::meta_of` to `assets/licenses/<provenance>/SOURCE.md`, following the existing `assets/licenses/<source>/SOURCE.md` (+ `LICENSE`) layout.
- SOURCE.md keeps the existing house style (上游, 许可/依据, 取得日期, 取用范围, 说明) and contains these exact labeled lines: `- 来源：<URL or publication>`, `- 取得日期：YYYY-MM-DD`, `- 依据：许可 <license name>` or `- 依据：独立整理 <basis>`.
- When the upstream has a license file, a sibling `LICENSE*` is required; the existing `Makefile` `append_licenses` loop picks it up.

Steps:
- [ ] RED: `crates/lingxi-pinyin/tests/provenance.rs` reads files under `env!("CARGO_MANIFEST_DIR")/../../assets/licenses`. For every builtin it asserts: the file exists; the three labels are present with non-empty values; the date matches `\d{4}-\d{2}-\d{2}`; `依据` starts with `许可 ` or `独立整理 `. It also asserts that no file under `crates/lingxi-pinyin/src/double_pinyin/builtin/` and no SOURCE.md `来源` value contains, case-insensitively, `librime`, `squirrel`, `rime-ice`, `rime_ice` or `qingjian`.
- [ ] Run `[G] cargo test -p lingxi-pinyin --test provenance`. Expected: FAIL (missing `assets/licenses/xiaohe-double-pinyin/SOURCE.md`).
- [ ] Research Xiaohe provenance: an official, license-clear publication of the layout, or a documented independent fact-compilation basis from public layout facts. No Rime-family or GPL material as source or comparison. Write SOURCE.md.
- [ ] Reviewer gate: the orchestrator reviews SOURCE.md before Task 6 starts.
- [ ] Stop condition: if SOURCE.md cannot name a concrete official publication or a concrete independent-compilation basis that is not taken from a banned source, stop. Report "xiaohe provenance undocumentable (§10)". The plan is blocked (see Hard gate). Do not weaken the gate or the test.
- [ ] Run `[G] cargo test -p lingxi-pinyin --test provenance`. Expected: PASS.
- [ ] Commit: `test: gate builtin double-pinyin schemes on provenance records`

## Task 6: Migrate Xiaohe to a compiled table and cut over InputScheme

**Files:**
- Create: `crates/lingxi-pinyin/src/double_pinyin/builtin/mod.rs`, `crates/lingxi-pinyin/src/double_pinyin/builtin/xiaohe.rs`, `crates/lingxi-pinyin/src/double_pinyin/decode.rs`
- Delete: `crates/lingxi-pinyin/src/shuangpin/mod.rs`, `crates/lingxi-pinyin/src/shuangpin/scheme.rs`, `crates/lingxi-pinyin/src/shuangpin/xiaohe.rs` (after the freeze test passes)
- Modify: `crates/lingxi-pinyin/src/scheme.rs`, `crates/lingxi-pinyin/src/lib.rs`, `crates/lingxi-pinyin/src/protocol.rs`, `crates/lingxi-pinyin/src/double_pinyin/handle.rs`, `crates/lingxi-pinyin/src/fuzzy/tests.rs`, `crates/lingxi-engine/src/config.rs`, `crates/lingxi-engine/src/dag.rs`, `crates/lingxi-engine/src/lattice/arcs.rs`, `crates/lingxi-cli/src/commands/bench_learning.rs`, `crates/lingxi-cli/tests/bench_learning.rs`, `crates/lingxi-cli/src/commands/eval/{json_report.rs,report.rs,readings.rs}`, `crates/lingxi-learning/tests/engine_roundtrip.rs`, `tools/lx-build/src/commands/{keys.rs,syllable_table.rs}`, `tools/lx-build/tests/syllable_table.rs`, and every other `InputScheme::ShuangPin` / `.name()` / `Scheme::encode` call site found by `rg -n 'ShuangPin|shuangpin::|\.name\(\)' crates tools`

**Interfaces (§2, §5.4, §6, §9.6):**
- `Repr` gains `Builtin(BuiltinDoublePinyin)`. `pub fn DoublePinyinScheme::builtin(which: BuiltinDoublePinyin) -> Self`; `table()` matches `Builtin` to its `&'static` const and `Custom` to the `Arc`. `PartialEq`: same builtin equal; Builtin ≠ Custom always. `same_behavior`: same builtin → true, otherwise as in Task 4.
- `pub enum InputScheme { QuanPin, DoublePinyin(DoublePinyinScheme) }`, `#[derive(Clone, Debug, Default)]` with `QuanPin` default; manual `PartialEq`/`Eq` delegating to the handle. `by_name(&str) -> Option<InputScheme>` (through `registry::meta_by_protocol` only), `canonical_name(&self) -> Option<&'static str>` (Custom → None), `protocol_key(&self) -> Cow<'static, str>` (Custom → `custom-fp1-<hex>`), `same_behavior(&self, other: &Self) -> bool`, `edges_at(&self, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`. `name()` is removed.
- `protocol.rs` adds `pub fn resolve_scheme(key: &str, resolver: Option<&dyn SchemeResolver>) -> Result<InputScheme, ProtocolError>` and `pub struct UnsupportedSyllable { pub protocol_key: String, pub index: usize, pub syllable: u16, pub text: &'static str }` with `pub fn encode_keys(scheme: &InputScheme, ids: &[u16]) -> Result<String, UnsupportedSyllable>`. Its quanpin branch is moved verbatim from `crates/lingxi-cli/src/commands/eval/readings.rs::encode`, so output bytes are unchanged. Callers attach the row locator.
- `decode.rs`: `pub(crate) fn edges_at(table: &CompiledDoublePinyinTable, keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`. Order: Exact, then Fuzzy (by id through the existing `fuzzy`), then Correction (`keyboard::neighbors` on raw keys, re-decoded through the same table); a single trailing key gives Abbrev; deduplicate by `(spec, kind)` as today; invalid or out-of-bounds `at` (including `usize::MAX`) gives an empty Vec.
- `builtin/xiaohe.rs`: `pub(crate) const XIAOHE_RULES: BuiltinRules` (`&'static` ASCII rule slices transcribed from the current `crates/lingxi-pinyin/src/shuangpin/xiaohe.rs` data); `pub(crate) const XIAOHE: CompiledDoublePinyinTable = build_const(&XIAOHE_RULES);` a `const fn` in the style of `crates/lingxi-pinyin/src/fuzzy.rs`, where any compile error fails const evaluation; `pub(crate) fn xiaohe_definition() -> DoublePinyinDefinition` from the same rules.
- Xiaohe approved overrides are the six `jt→jue`, `qt→que`, `xt→xue`, `lt→lve`, `nt→nve`, `lo→luo`; `unsupported` is exactly `[lo]`. If compiler/freeze evidence proves extra overrides are necessary, add each extra to the builtin definition, to an explicit test constant named `EXTRA_OVERRIDES`, and to the task report. Do not make any test require `report.overrides` to equal only the approved six when `EXTRA_OVERRIDES` is non-empty.
- `EngineConfig`: `#[derive(Clone, Debug, PartialEq)]` (Copy removed). `dag::paths_from` and `lattice::arcs` take `&InputScheme`. `is_tail_half` matches `InputScheme::DoublePinyin(_) => true`.
- `lx-build syllable-table` is a per-row generator under Xiaohe: it rejects the `lo` row (spec §9.6 "reject row"), writes `unsupported scheme=xiaohe row=<id+1> syllable=<id> text=lo` to stderr, writes the other 413 rows unchanged, and exits 0. It never writes the non-round-tripping `lo\tlo`.
- `bench_learning::parts` excludes single-character entries whose syllable is unsupported under the scheme before building samples, counts them, and the report header line adds `excluded_unsupported=<n>`, with `scheme=` printing `protocol_key()`. This is a counted, reported exclusion, not a silent skip.

Steps:
- [ ] RED (behavior freeze, old code still present): tests in `builtin/xiaohe.rs` compare `XIAOHE` with the current `shuangpin::xiaohe::XIAOHE` for all 676 `decode_pair`, all 26 `decode_single` and all 414 `encode`. The only allowed difference is `encode(lo)`: old `Some(*b"lo")`, new None.
- [ ] RED: tests: `compile(&xiaohe_definition())` succeeds; its table equals `XIAOHE` field by field and by fingerprint; define `APPROVED_OVERRIDES` as the six pairs above and `EXTRA_OVERRIDES` as an explicit constant; assert every approved six item is a member of `report.overrides`, every `EXTRA_OVERRIDES` item is also a member, and no report entry is outside `APPROVED_OVERRIDES ∪ EXTRA_OVERRIDES`; assert `report.unsupported` is strictly equal to `[lo]`; `size_of` ≤ 4096.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::builtin`. Expected: FAIL (unresolved `XIAOHE`, `xiaohe_definition`).
- [ ] GREEN: implement `BuiltinRules`, `build_const` and the Xiaohe rules.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::builtin`. Expected: PASS.
- [ ] RED: port the `shuangpin/mod.rs` tests to `decode.rs` (pairs, abbrev, invalid, out of bounds `usize::MAX`, fuzzy `zi→zhi`, correction `hc→hao,gao,hua,hui`) and the `xiaohe.rs` tests (`decodes_common_pairs`, `rejects_impossible_pairs`, singles `d→58..80`, `v→386..405`, `i→31..49`, `a→0..4`). Add `InputScheme` tests: `by_name`, `canonical_name`, `protocol_key`, `by_name("Xiaohe") == None`; `builtin(Xiaohe) != from_compiled(Arc::new(XIAOHE))` while `same_behavior` is true and the Custom `canonical_name()` is None; `resolve_scheme("xiaohe", None)` returns the builtin; `resolve_scheme` on a Custom key gives `NoResolver` without a resolver, `Unresolved` when it returns None and `FingerprintMismatch` for a wrong table; `encode_keys` on Xiaohe `[hao, lo]` gives `UnsupportedSyllable { protocol_key: "xiaohe", index: 1, syllable: <lo id>, text: "lo" }`, and on `synthetic()` gives a `custom-fp1-` key followed by the table's 32-character fingerprint hex.
- [ ] RED: update `tools/lx-build/tests/syllable_table.rs`: stdout has 413 lines, contains `luo\tlo`, has no line starting `lo\t`; stderr contains `unsupported scheme=xiaohe row=` and `text=lo`; exit 0. Update `crates/lingxi-cli/tests/bench_learning.rs` to assert the header contains `excluded_unsupported=<n>` where the test computes `n` from the fixture dictionary (single-character entries whose syllable Xiaohe declares unsupported).
- [ ] GREEN: switch `InputScheme`, delete `shuangpin/`, re-export from `lib.rs`, fix every call site (`.clone()` where `EngineConfig` was copied, `&scheme` for dag/arcs, `canonical_name()`/`protocol_key()` in reports), implement `syllable-table` and the `bench_learning` exclusion count. `lx-build keys` keeps its current behavior here; Task 12 changes it.
- [ ] Run `[G] cargo test -p lingxi-pinyin`. Expected: PASS.
- [ ] Run `[G] cargo test -p lingxi-engine`. Expected: PASS (including `golden`, `lattice_prop`, `engine_prop`).
- [ ] Run `[G] cargo test -p lingxi-learning`. Expected: PASS.
- [ ] Run `[G] cargo test -p lingxi-cli`. Expected: PASS.
- [ ] Run `[G] cargo test -p lx-build`. Expected: PASS.
- [ ] Run `PYTHONPATH=tools/experiments python3 -m unittest discover -s tools/experiments/tests -v`. Expected: PASS.
- [ ] Run `[G] cargo clippy --all-targets --all-features -- -D warnings`. Expected: PASS.
- [ ] Commit: `refactor: drive xiaohe through compiled double-pinyin tables`

## Task 7: Engine::set_scheme with targeted invalidation

**Files:**
- Create: `crates/lingxi-engine/src/engine/scheme.rs`, `crates/lingxi-engine/tests/scheme_switch.rs`
- Modify: `crates/lingxi-engine/src/engine.rs` (module wiring only)

**Interfaces (§8):**
- `pub fn set_scheme(&mut self, scheme: InputScheme) -> Frame`.
- `self.config.scheme.same_behavior(&scheme)` true: keep the current handle, drop the argument, return `self.frame()`; no state changes.
- Otherwise: install into `config.scheme`, `self.composition.clear()`, `self.settle()` (the Escape path, which rebuilds an empty lattice from the preserved `last_commit` context), return `self.frame()`. Never call `reset()`, `select`, `on_commit` or advance a tick. `last_commit`, base, LM, learner, user words/epoch, `dirty`, `reset_pending` and learning data are untouched.

Steps:
- [ ] RED: tests in `crates/lingxi-engine/tests/scheme_switch.rs` using `lingxi_engine::testkit` as other tests do:
  - (a) type `hc` under Xiaohe; `set_scheme(xiaohe clone)` returns a frame equal to the prior `frame()`, keys stay `hc`;
  - (b) same, but switch to `from_compiled(Arc::new(xiaohe table))`: still a no-op, and `config().scheme` still has `id() == Builtin(Xiaohe)`;
  - (c) type `hc` under Xiaohe, switch to quanpin: preedit and candidates empty, `commit` None, `keys()` empty, `segment_count()` 0, `last_commit()` equals the pre-switch value, `persist_hint()` unchanged;
  - (d) after a commit then a switch, the next composition has the same top candidate as without the switch;
  - (e) a Custom built in the test from `DoublePinyinDefinition::from_text_rules` that differs from Xiaohe in one pair clears like (c);
  - (f) a recording learner sees zero `on_commit` calls and the tick is unchanged across the switch.
  The same-fingerprint/different-table case needs the crate-private `with_fingerprint`, so it is covered at the boundary `set_scheme` delegates to: `InputScheme::same_behavior` is false for that pair (Task 6 tests in `crates/lingxi-pinyin/src/scheme.rs`). `set_scheme` has no other comparison path.
- [ ] Run `[G] cargo test -p lingxi-engine --test scheme_switch`. Expected: FAIL (no method `set_scheme`).
- [ ] GREEN: implement `set_scheme`.
- [ ] Run `[G] cargo test -p lingxi-engine`. Expected: PASS.
- [ ] Commit: `feat: switch engine input scheme with targeted invalidation`

## Tasks 8, 9, 10: Ziranma, Microsoft, Sogou builtin tables

Three separate tasks with the same structure, run in this order, one commit each. `<S>/<s>/<display>` stands for, in order, `Ziranma/ziranma/自然码` (Task 8), `Microsoft/microsoft/微软双拼` (Task 9), `Sogou/sogou/搜狗双拼` (Task 10). Each depends on Task 7. Tasks 11–15 depend on all three.

**Files:**
- Create: `assets/licenses/<s>-double-pinyin/SOURCE.md` (plus `LICENSE*` when the upstream has one), `crates/lingxi-pinyin/src/double_pinyin/builtin/<s>.rs`
- Modify: `crates/lingxi-pinyin/src/double_pinyin/handle.rs` (variant `<S>`, `ALL`, `table()` arm), `crates/lingxi-pinyin/src/double_pinyin/builtin/mod.rs`, `crates/lingxi-pinyin/src/registry.rs` (`SchemeMeta { protocol: "<s>", display: "<display>", kind: SchemeKind::Builtin(BuiltinDoublePinyin::<S>), provenance: "<s>-double-pinyin" }`)

**Interfaces:** `pub(crate) const <S>_RULES: BuiltinRules`, `pub(crate) const <S>: CompiledDoublePinyinTable = build_const(&<S>_RULES)`, `pub(crate) fn <s>_definition() -> DoublePinyinDefinition`.

Steps:
- [ ] Provenance first: find official, license-clear published material for the `<S>` layout, or document an independent fact-compilation basis from public layout facts. Write SOURCE.md with the Task 5 labels. Banned as source or comparison: librime, squirrel, rime-ice, qingjian schemas, fixtures and comments, and any GPL material.
- [ ] Reviewer gate: the orchestrator reviews SOURCE.md. No table value is written before it passes.
- [ ] Stop condition: if SOURCE.md cannot name a concrete official publication or a concrete independent-compilation basis not taken from a banned source, stop this task without adding the variant, rules, tests or registry entry. Report "<s> blocked: provenance insufficient (§10)". The plan is blocked (see Hard gate); Tasks 11–15 do not start.
- [ ] RED: add the variant and registry entry, then tests in `builtin/<s>.rs`: `compile(&<s>_definition())` succeeds and equals the const `<S>` field by field and by fingerprint; a per-key expectation table transcribed from the SOURCE.md-cited material (initial keys, final keys, zero-initial pairs) matches the definition; all 676 pairs equal a naive reference expansion written in the test; all 26 singles follow the §5.1 rule; every supported syllable round-trips; `report.unsupported` equals the declared set and no pair decodes to an unsupported syllable; the fingerprint differs from `XIAOHE` and every earlier builtin; `size_of` ≤ 4096.
- [ ] Run `[G] cargo test -p lingxi-pinyin double_pinyin::builtin::<s>`. Expected: FAIL (unresolved `<S>_RULES`).
- [ ] Run `[G] cargo test -p lingxi-pinyin --test provenance`. Expected: PASS (SOURCE.md exists for `<S>`).
- [ ] GREEN: write `<S>_RULES` from the cited material only. Every multi-candidate pair is an explicit override and every unencodable syllable an explicit `unsupported` entry, until compile reports no errors.
- [ ] Run `[G] cargo test -p lingxi-pinyin`. Expected: PASS.
- [ ] Run `[G] cargo test -p lingxi-engine --test golden`. Expected: PASS.
- [ ] Commit: `feat: add <s> builtin double-pinyin scheme`

## Task 11: Readings v1/v2 reader and writer with structured unsupported errors (lingxi-cli)

**Files:**
- Create: `crates/lingxi-cli/src/commands/eval/readings_v2.rs`, `crates/lingxi-cli/tests/fixtures/readings-v2.json`, `crates/lingxi-cli/tests/readings_protocol.rs`
- Modify: `crates/lingxi-cli/src/commands/eval/readings.rs`, `crates/lingxi-cli/src/commands/eval/set.rs`, `crates/lingxi-cli/src/commands/eval/mod.rs`, `crates/lingxi-cli/src/commands/eval/json_report.rs`, `crates/lingxi-cli/src/commands/eval/teaching.rs`

**Interfaces (§9.1, §9.2, §9.6):**
- `pub struct NormalizedRow { pub data_row: usize, pub sentence: String, pub source: String, pub syllables: Vec<u16>, pub tags: Vec<String>, pub canonical_keys: BTreeMap<String, String> }`.
- `pub fn read_readings(src: &str, resolver: Option<&dyn SchemeResolver>) -> Result<Vec<NormalizedRow>, ReadingsError>`: accepts `schema_version` 1 (`canonical_quanpin`/`canonical_xiaohe` map to `canonical_keys.quanpin`/`.xiaohe`) and 2 (`deny_unknown_fields`). Every key goes through `protocol::resolve_scheme` and is re-encoded with `protocol::encode_keys`; a mismatch is an error.
- `pub enum ReadingsError { Protocol{data_row:usize, error:ProtocolError}, Mismatch{data_row:usize, protocol_key:String, expected:String, found:String}, Unsupported{data_row:usize, error:UnsupportedSyllable}, LegacyScheme{protocol_key:String}, Schema{found:u64}, Json(String) }`.
- `pub enum WriteSchema { V2, LegacyV1 }`; `pub fn write_readings(rows: &[NormalizedRow], schemes: &[InputScheme], schema: WriteSchema) -> Result<String, ReadingsError>`. V2 is the default. `LegacyV1` requires `schemes` to be exactly {quanpin, xiaohe}, otherwise `LegacyScheme`. Custom keys are written only for handles passed in.
- `CanonicalReading { syllables, keys: BTreeMap<String, String> }`. `json_report` keeps emitting only the `quanpin` and `xiaohe` key fields it emits today, so existing report bytes are unchanged.
- `set::parse_set(src, scheme: &InputScheme, readings_required: bool)`: projection schemes (quanpin column 2, xiaohe column 3) read keys from the TSV. Every other builtin requires `--readings`, takes keys from `canonical_keys[protocol]` or re-encodes `syllables`, and rejects a 4-column TSV with `offsets apply only to quanpin/xiaohe projection columns`. The CLI passes `resolver = None`.

Steps:
- [ ] RED: tests in `crates/lingxi-cli/tests/readings_protocol.rs`: every committed `assets/eval/*.readings.json` (v1) reads and normalizes; `write_readings(.., LegacyV1)` of each is byte-identical to the file; V2 write then read gives equal rows; the fixture's `custom-fp1-00000000000000000000000000000000` key is rejected with `NoResolver` and its `data_row`; key `pinyin` gives `UnknownKey`; `custom-fp9-00000000000000000000000000000000` gives `UnknownFingerprintVersion`; a row containing `lo` read for Xiaohe gives `Unsupported{data_row, error.protocol_key: "xiaohe", error.syllable: <lo id>}`; `LegacyV1` with ziranma gives `LegacyScheme`; a test resolver `OperationTables::new(vec![table])` over a Custom compiled in the test via `from_text_rules` accepts that key, and a different table gives `FingerprintMismatch`.
- [ ] Run `[G] cargo test -p lingxi-cli --test readings_protocol`. Expected: FAIL (unresolved `read_readings`).
- [ ] GREEN: implement the reader, writer and `parse_set`; wire `eval --readings` through `read_readings(.., None)`.
- [ ] Run `[G] cargo test -p lingxi-cli`. Expected: PASS (`cli.rs` and `teaching_cli.rs` unchanged, including `("xiaohe","hhde")`).
- [ ] Commit: `feat: read and write readings v2 with scheme protocol keys`

## Task 12: Generation record v2 and §9.6 in lx-build; experiments pin legacy v1

**Files:**
- Create: `tools/lx-build/tests/fixtures/generation-v1.json` (produced by the pre-change binary), `tools/lx-build/tests/generation_protocol.rs`
- Modify: `tools/lx-build/src/commands/keys.rs`, `tools/lx-build/src/commands/keys/readings.rs`, `tools/lx-build/src/commands/keys/records.rs`, `tools/lx-build/src/commands/keys/generation.rs`, `tools/lx-build/tests/keys.rs`, `tools/lx-build/tests/readings.rs`, `tools/experiments/lingxi_experiments/generation.py`, `tools/experiments/lingxi_experiments/prepare_evaluation.py`, `tools/experiments/tests/test_generation.py`

**Interfaces (§9.3, §9.6):**
- `--generation-schema <1|2>` (default `2`). v2 `RowRecord`: `canonical_keys: BTreeMap<String, String>`, `typed_keys: BTreeMap<String, String>`; `neighbor_scheme` writes `protocol_key()`. v1 output keeps the current field names and bytes.
- `pub fn read_generation(src: &str, resolver: Option<&dyn SchemeResolver>) -> Result<GenerationRecord, GenerationError>` normalizes v1 and v2; Custom keys follow the Task 11 rules.
- `--neighbor-scheme` takes its values from `registry::names()` restricted to the projection schemes (quanpin, xiaohe); other registered names fail with `neighbor scheme <s> has no TSV projection column`.
- Unsupported syllables: with `--readings`, the operation fails (exit ≠ 0) with `scheme=<key> data_row=<n> syllable=<id> text=<t>`. With dictionary-inferred readings, the row is rejected: the record lists it under `dropped` as `unsupported:<key>:<id>` and stderr gets the same structured line. The current silent drop is removed.
- Python: `generation.py` and `prepare_evaluation.py` pass `--generation-schema 1`. `SCHEMES` and argparse choices stay `("quanpin", "xiaohe")` because the experiment protocol is frozen to the projection schemes.

Steps:
- [ ] Before any change, create a temporary detached baseline worktree at `.claude/worktrees/lx-build-v1-795f991` from commit `795f991`, using the first `tools/lx-build/tests/keys.rs` fixture case (`tiny_vocab`, `heldout.txt`, `heldout.tsv`) and the current `--generation-record` switch. Run these exact commands from the current worktree root, under the `[G]` Cargo guard for each `cargo run` command:
  ```sh
  rm -rf .claude/worktrees/lx-build-v1-795f991
  git worktree add --detach .claude/worktrees/lx-build-v1-795f991 795f991
  tmpdir="$(mktemp -d)"
  printf '%s\n' '你	ni	100' '好	hao	100' '你好	ni hao	500' '的	de	900' '了	le	800' '长	chang	50' '长	zhang	50' '大	da	100' '长大	zhang da	300' > "$tmpdir/tiny.tsv"
  printf '%s\n' '你好的' 'X' '你好，的' '长大了' 'extra' > "$tmpdir/heldout.txt"
  (cd .claude/worktrees/lx-build-v1-795f991 && cargo run -q -p lx-build -- import-tsv --input "$tmpdir/tiny.tsv" --out "$tmpdir/vocab.tsv")
  (cd .claude/worktrees/lx-build-v1-795f991 && cargo run -q -p lx-build -- keys --vocab "$tmpdir/vocab.tsv" --input "$tmpdir/heldout.txt" --out "$tmpdir/heldout.tsv" --generation-record "$tmpdir/generation-v1.json")
  mkdir -p tools/lx-build/tests/fixtures
  cp "$tmpdir/generation-v1.json" tools/lx-build/tests/fixtures/generation-v1.json
  rm -rf "$tmpdir"
  git worktree remove .claude/worktrees/lx-build-v1-795f991
  ```
  Record the same command block in the `generation_protocol.rs` module doc comment. Do not use stdout as the generation fixture; current `lx-build keys` writes JSON only through `--generation-record`.
- [ ] RED: tests: `--generation-schema 1` output is byte-identical to the fixture; the default output has `schema_version` 2 with `canonical_keys`/`typed_keys`; `read_generation` normalizes v1 and v2 to equal records; a Custom key without a resolver is rejected; `--readings` with a `lo` row exits non-zero with stderr containing `scheme=xiaohe data_row=` and `text=lo`; an inferred `lo` row appears in `dropped` as `unsupported:xiaohe:<lo id>`; `--neighbor-scheme ziranma` fails with the projection error; existing TSV output bytes are unchanged.
- [ ] Run `[G] cargo test -p lx-build --test generation_protocol`. Expected: FAIL.
- [ ] GREEN: implement the above.
- [ ] Run `[G] cargo test -p lx-build`. Expected: PASS (including `keys`, `readings`, `syllable_table`).
- [ ] RED: `tools/experiments/tests/test_generation.py` asserts the `lx-build keys` argv contains `--generation-schema 1`. GREEN: update `generation.py` and `prepare_evaluation.py`.
- [ ] Run `PYTHONPATH=tools/experiments python3 -m unittest discover -s tools/experiments/tests -v`. Expected: PASS.
- [ ] Commit: `feat: version lx-build generation records by scheme protocol keys`

## Task 13: Registry-driven names across CLI, lx-build, eval, teaching, Makefile and README

**Files:**
- Create: `crates/lingxi-cli/src/commands/schemes.rs`
- Modify: `crates/lingxi-cli/src/commands/eval/mod.rs`, `crates/lingxi-cli/src/commands/query.rs`, `crates/lingxi-cli/src/commands/bench_learning.rs`, `crates/lingxi-cli/src/commands/eval/teaching.rs`, `crates/lingxi-cli/src/commands/eval/report.rs`, `crates/lingxi-cli/src/main.rs` (subcommand wiring), `crates/lingxi-cli/tests/cli.rs`, `crates/lingxi-cli/tests/bench_learning.rs`, `Makefile`, `README.md`, `assets/eval/README.md` (prose only)

**Interfaces:**
- Every `--scheme` parser uses `PossibleValuesParser::new(registry::names().collect::<Vec<_>>())`; errors list `registry::names()`.
- `lingxi-cli schemes` prints `registry::names()`, one per line, in registry order.
- `crates/lingxi-pinyin/src/registry.rs` is the only source of scheme names. The `Makefile` keeps a literal mirror `SCHEMES := quanpin xiaohe ziranma microsoft sogou` with a comment naming the registry as the source of truth, and a `check-schemes` target (added to `.PHONY`) whose POSIX `sh` recipe is `test "$$($(LINGXI) schemes | tr '\n' ' ')" = "$(SCHEMES) "`. That command substitution runs at recipe time, inside the `[G]`-guarded `make` invocation. No `$(shell cargo run ...)` expansion anywhere.
- The `eval` target's hand-200 loop covers all `$(SCHEMES)` with `--readings assets/eval/hand-200.readings.json`; heldout loops stay quanpin/xiaohe (TSV projection).

Steps:
- [ ] RED: tests in `crates/lingxi-cli/tests/cli.rs`: `lingxi-cli schemes` prints exactly `registry::names()`; `eval --scheme <every name>` on the existing small fixture succeeds (with `--readings` for non-projection schemes); `eval --scheme ziranma` without `--readings` fails with `requires --readings`; `--scheme Xiaohe` fails and lists the valid names. `crates/lingxi-cli/tests/bench_learning.rs` iterates `registry::names()`.
- [ ] Run `[G] cargo test -p lingxi-cli`. Expected: FAIL (no `schemes` subcommand).
- [ ] GREEN: implement the parsers, the `schemes` subcommand, the Makefile mirror and `check-schemes`, and the README updates.
- [ ] Run `[G] cargo test -p lingxi-cli`. Expected: PASS.
- [ ] Run `[G] cargo test -p lx-build`. Expected: PASS.
- [ ] Run `[G] make check-schemes`. Expected: exit 0, no diff.
- [ ] Run the literal scan (shell step; allowed hits are only lines after the file's first `#[cfg(test)]` line):
  `rg -n '"(quanpin|xiaohe|ziranma|microsoft|sogou)"' crates/lingxi-cli/src tools/lx-build/src | while IFS=: read -r f l _; do t=$(rg -n -m1 '^#\[cfg\(test\)\]' "$f" | cut -d: -f1); [ -n "$t" ] && [ "$l" -gt "$t" ] || echo "literal outside tests: $f:$l"; done`. Expected: no output.
- [ ] Run `git diff --exit-code 795f991 -- assets/eval/*.tsv assets/eval/*.readings.json assets/eval/manifest.json`. Expected: exit 0.
- [ ] Commit: `feat: source scheme names from the pinyin registry`

## Task 14: Cross-scheme equivalence and switching integration

**Files:**
- Create: `crates/lingxi-engine/tests/cross_scheme.rs`

**Interfaces (§11 items 3–5):** test-only, public APIs only: `lingxi_engine::dag::paths_from`, `lingxi_engine::lattice::arcs::arcs_into`, `lingxi_engine::scorer::{Scorer::breakdown, Transition}`, `Engine::frame`, `Engine::resolve`, `Engine::set_scheme`, `lingxi_pinyin::protocol::encode_keys`. The synthetic Custom is built locally with the public `DoublePinyinDefinition::from_text_rules` → `DoublePinyinScheme::custom`. No pinyin `cfg(test)` fixture, no new production or testkit API. Fixture sentences use syllable sequences supported by every scheme; quanpin fixtures have unambiguous segmentation or apostrophes.

Steps:
- [ ] Acceptance test: for each fixture and each scheme in `registry::SCHEMES` plus the local Custom, with fuzzy and correction off, type the `encode_keys` output and assert the items below. If all earlier tasks are correct, this first run may pass immediately; only a failure starts the minimal-fix step.
  - an identical canonical syllable path (`paths_from` specs);
  - identical arcs after normalizing each `arcs_into` arc to `(word_id, start_syllable, end_syllable)`, mapping key offsets to syllable indices through the path `bounds` and ignoring placeholder arcs;
  - identical top-candidate text (`Engine::frame` + `Engine::resolve`);
  - for each word transition, equal `unigram` and `bigram_hit` and equal `score - spelling` within `1e-5`; total `score` may differ.
  Also add the Custom with the same behavior as one builtin: `id()` is Custom, `canonical_name()` is None. Add a switching chain quanpin → xiaohe → each builtin → Custom → a clone of that Custom (no-op), asserting the §8 invariants after each step.
- [ ] Run `[G] cargo test -p lingxi-engine --test cross_scheme`. Expected: PASS if the implementation is correct; a failure identifies a defect. Record which in the task report.
- [ ] On failure, apply the minimal fix in the responsible module and rerun. Expected: PASS.
- [ ] Commit: `test: verify cross-scheme equivalence and scheme switching`

## Task 15: Full verification, release eval/bench matrix, reports

Starts only when Tasks 1–14 are all complete. Under the Hard gate, a blocked Task 5/8/9/10 means this task does not run and the spec is not marked implemented.

**Files:**
- Create: `docs/eval/<execution date YYYY-MM-DD>-double-pinyin-matrix.md`
- Modify: `docs/superpowers/specs/2026-10-02-multiple-double-pinyin-custom-mapping-design.md` (status line), `README.md` (only lines this plan made stale)

**Interfaces:** none; verification and reports only.

Steps:
- [ ] Run `[G] cargo fmt --all --check`. Expected: PASS.
- [ ] Run `[G] cargo clippy --all-targets --all-features -- -D warnings`. Expected: PASS.
- [ ] Run `[G] cargo test --workspace`. Expected: PASS.
- [ ] Run `[G] cargo llvm-cov --workspace --fail-under-lines 80`. Expected: PASS.
- [ ] Run `[G] cargo audit`. Expected: no new advisories.
- [ ] Run `[G] cargo check -p lingxi-engine --target aarch64-apple-ios`. Expected: PASS.
- [ ] Run `[G] cargo test -p lingxi-pinyin --test provenance`. Expected: PASS for all four builtins.
- [ ] Run `[G] make check-schemes`. Expected: exit 0.
- [ ] Run `uv run --directory tools/corpus pytest -q`. Expected: PASS.
- [ ] Run `PYTHONPATH=tools/experiments python3 -m unittest discover -s tools/experiments/tests -v`. Expected: PASS.
- [ ] For each of the five names in `$(SCHEMES)`, run `[G] cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --readings assets/eval/hand-200.readings.json --scheme $s --dict $DATA/out/base.lx --report /tmp/lingxi-dp/hand-200-$s.md --report-json /tmp/lingxi-dp/hand-200-$s.json`. Expected: exit 0, `typing_p99_us` ≤ 5000.
- [ ] For quanpin and xiaohe, run the heldout evals exactly as the `Makefile` `eval` target does. Expected: exit 0, p99 ≤ 5000 µs.
- [ ] For each of the five names, run `[G] cargo run --release -p lingxi-cli -- bench-learning --scheme $s --dict $DATA/out/base.lx`. Expected: exit 0; record `excluded_unsupported`.
- [ ] Write `docs/eval/<date>-double-pinyin-matrix.md`: per scheme, hardware (`sysctl -n machdep.cpu.brand_string`), Release mode, sample size, cold/warm, p50/p99, accuracy against the existing quanpin/xiaohe baselines, `excluded_unsupported`, `size_of::<CompiledDoublePinyinTable>()`, and provenance status per builtin. No table data or source excerpts.
- [ ] Update the spec status line to implemented, with the commit range.
- [ ] Commit: `docs: record double-pinyin scheme matrix and verification`
