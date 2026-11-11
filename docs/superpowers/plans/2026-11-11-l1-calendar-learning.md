# L1 Calendar Learning Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将个人热度、连接证据与表达改为真实日期衰减，并实现已批准的一次主动选择与 30 日未使用撤销稳定置顶。

**Architecture:** 保留持久化提交 tick，用独立 UTC 日序号和惰性指数折算表示热度；ngram 边及其聚合总量使用相同半衰率。时间由主线冻结的 `Learner::set_day` 注入，合成期间不发布日期变化。带版本的学习代次在全部文件完成后原子发布，沿用已有 LoadBlocked、隔离和清理保护。

**Tech Stack:** Rust learning crate、现有 TSV/原子文件写入设施、Engine Learner trait、真实临时目录测试。

**Spec:** [2026-11-11-l1-edit-dag-design.md](../specs/2026-11-11-l1-edit-dag-design.md) §7/8，用户已批准 A；[main implementation plan](2026-11-11-l1-edit-dag.md) Task 1 提供共享接口。

## Global Constraints

- 支线在独立外部 worktree，从主线共享接口提交分出；只写 `core/crates/learning/src/**` 和该 crate 的测试。不得改 engine/FFI/Swift 及主线计划的所有权文件。
- 每次 Cargo（包括 fmt）从 `core/` 经 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo ...`，至少 4 GiB 可用估算；统一构建排程，禁止同时启动另一条线 Cargo。
- 核心不读时钟，不新增线程、网络、Tokio/Rayon。宿主注入 u32 UTC days since Unix epoch；未注入是 None，0 是合法日期值。
- 逻辑 tick 继续代表成功提交，用于身份、轮次、容量仲裁。日期绝不塞进 tick 字段；时间倒退采用已见最大日，未知日期不假造今天。
- 热度/ngram/表达：30 日半衰，0 日=1、30 日=0.5、60 日=0.25。不是 30 天删除词条。
- A 策略：缺省阈值 1 的配置由主线拥有；保留显式 1–4。只有主动选择建/改稳定偏好，任何成功使用同一规范读音/文本更新最后使用日；30 个完整日未用后撤销稳定置顶。被动 Space 不增加新票。
- 旧数据无使用日期，先按旧逻辑 tick 规则折算已有热度，再以首次有效日期为迁移基准，不能恢复不存在的历史日期。保留旧文件作为恢复资料，不直接删除用户词源表。
- 不读真实用户数据，测试使用临时目录。每切片验证、提交并报告给主 agent；先集成该切片再开始下一片，不把全部变化积到最后交付。

## Review Focus

1. 同一词热度或 ngram 总量被重复衰减，会使用户选择迅速消失：Task L1/L2 测连续查询与重启等价。
2. 词连接按天衰减后，边与上下文/词总量不一致，导致 μ 错误：Task L2 测增量、删除和慢速 oracle 的一致性。
3. 用户跨 30 日暂停或跨时区/系统时钟倒退，偏好不能在合成中跳位，也不能复活旧挑战票：Task L1/L3 测边界、倒退和新轮次。
4. 多 TSV 写到一半或 manifest 损坏，不能混用新日期与旧整数：Task L4/L5 枚举发布前后故障点。
5. Clear statistics 与迁移或部分损坏同时发生，不得复活已清计数或删除用户词：Task L4/L5 复用并扩展现有清理恢复测试。

---

## File Structure and Interfaces

- New `core/crates/learning/src/calendar.rs`: 纯日期/热度折算类型，无 I/O。`DatedMass` 保存有限非负证据量及 `Option<u32>` 折算日；`value(&self, day: Option<u32>) -> f64`、`add(&mut self, amount: f64, day: Option<u32>)`、`subtract(&mut self, amount: f64, day: Option<u32>)` 均按同一半衰公式。旧负数/非有限值在 TSV 边界拒绝，不在所有内部查询中重复校验。
- Modify `counts.rs`、`expressions.rs`、`ngram.rs`、`tables/mod.rs`: 保存/查询有效量，沿用现有词身份、索引和容量限制。权重仍 `ln(1 + effective_heat)` 并保持现有 cap；日期不参与票数 tick 仲裁。
- Modify `preferences.rs`: established preference 最后使用日；`touch_usage(&mut self, syllables: &[u16], text: &str, day: u32)` 精确匹配规范键，查询过滤过期 established，不借普通热度建立偏好。
- Modify `learner.rs`: 实现主线 `Learner::set_day(&mut self, day: u32)`，idle-only 由 Engine 保证；FileLearner 无时钟。更新纯内存日期，落盘仍由现有 persist/maintain 委托。
- Modify `tsv/{mod.rs,read.rs,write.rs,validation.rs,preferences.rs,expressions.rs,load_report.rs}`; New `tsv/generation.rs`: v2 格式及代次原子发布，既有 v1 兼容加载。
- Tests: existing `learner/tests.rs`、`tables/tests.rs`、`tsv/read/tests.rs`，new module tests only where they exercise actual persistence or math boundary; 不复制整套生产实现为测试。

共享依赖只有主线 Task 1 提交的默认 no-op `Learner::set_day`；对外既有 `on_commit`、`on_active_selections`、`selection_preferences`、`personal_log_prob`、`persist`、`maintain` 签名不改。词库快照和 epoch 仍沿用现有空闲发布路径。

## Task L1: Add Dated Heat Without Changing Logical Tick

**Files:** New `calendar.rs`；Modify `lib.rs`、`counts.rs`、`config.rs`、`constants.rs`、`tables/mod.rs`、`learner.rs`；Test module tests and existing learner tests.

**Interfaces:** `DatedMass` above; Tables owns `day: Option<u32>` and a monotonic `set_day(&mut self, day: u32)` called by FileLearner. New `heat_half_life_days` config defaults 30.0; old `heat_half_life` remains legacy-load policy only and must not masquerade as days.

- [ ] **Step 1: RED tests.** `heat_uses_calendar_not_commit_count` makes 1 vs 200 unrelated commits at one day and asserts same effective original-word heat. `heat_half_life_boundaries` checks fractions for 0/29/30/60 days, tolerance 1e-6. `day_rollback_does_not_rejuvenate` asserts set 100→90 preserves day100 result. `unknown_day_has_no_time_decay` asserts no injected date neither expires nor invents a date. `date_update_keeps_tick` asserts setter leaves logical tick unchanged.
- [ ] **Step 2: Verify RED** using `cargo test -p learning` through guard; an unsupported setter may first require the shared seam commit, but behavior tests must then fail for missing decay, not unrelated compile errors.
- [ ] **Step 3: Implement math and heat.** Fold a value to supplied monotonic day before adding, store date with folded value, query read-only without changing persisted value. On first valid date establish baselines for unknown rows at idle, not every key; do not rescan all rows on every later day update. Keep exact existing cap and capacity policy.
- [ ] **Step 4: Verify GREEN** with current counts/learning tests; update only expectations that the approved change supersedes, retaining explicit legacy-format coverage. Commit `feat(learning): decay heat by injected calendar day`.
- [ ] **Step 5: Report to main agent.** Send hash, tests and changed interfaces; wait for slice review/integration before L2. No main-branch merge.

## Task L2: Decay ngram and Expressions with Consistent Totals

**Files:** `ngram.rs`、`expressions.rs`、`tables/mod.rs` and their existing tests.

**Interfaces:** ngram edge masses, context totals and word totals all use `DatedMass` at the same 30-day rate. Existing `personal_log_prob` still returns `Option<(f32, f32)>`; zero effective contexts return None instead of NaN/∞. Public learning statistics remain integer row counts, not fractional evidence.

- [ ] **Step 1: RED tests.** `ngram_decay_reduces_personal_mu` asserts personal interpolation weakens with age while probabilities are finite. `mixed_age_context_totals_match_edges` writes transitions on days 0/15/30, checks actual total against manually enumerated tiny fixture effective masses. `eviction_subtracts_current_mass` evicts through real cap policy and verifies derived totals. `expression_heat_shares_half_life` checks confirmed expression at 30/60 days and unchanged canonical text/reading.
- [ ] **Step 2: Verify RED** on actual ngram/expression implementation. A tiny independent sum in the fixture is the arithmetic oracle, not copied production update logic.
- [ ] **Step 3: Implement lazy totals.** For a commit, fold only affected edges/totals to current day then apply the same increment; for eviction subtract the effective edge at the same day from all owning totals. Every query is bounded by existing lookup complexity, not all-table iteration. Handle underflow as zero and preserve finite nonnegative masses at the parser boundary and arithmetic invariant.
- [ ] **Step 4: Verify GREEN** including existing bigram/trigram caps, churn/full-capacity tests and sentence-start context; no unbounded tick/time index. Commit `feat(learning): date ngram and expression evidence`.
- [ ] **Step 5: Report hash/evidence for integration**, then start L3 only after reviewed integration.

## Task L3: Expire Unused Stable Preferences

**Files:** `preferences.rs`、`tables/mod.rs`、`learner.rs`, their tests. Default threshold constant itself is main-owned.

**Interfaces:** last successful usage day per established canonical `(syllables,text)`; `touch_usage` exact match. Exported Engine `SelectionPreference` keeps its current fields; filter expiration before export, no new comparator in learning.

- [ ] **Step 1: RED tests.** `preference_expires_at_thirty_unused_days` asserts established choice exists at day29 and loses stable eligibility at day30 while word/heat still exist. `passive_use_refreshes_date_without_voting` commits established text at day29, checks it remains at day30 and until its new expiry, while an unrelated passive candidate never gets a preference. `explicit_threshold_two_is_preserved` requires two fresh active votes when configured N=2. `expired_round_cannot_reuse_challenger_votes` asserts expired key restarts vote round before a new establishment. `same_text_other_reading_does_not_refresh` checks canonical-key isolation.
- [ ] **Step 2: Verify RED**, using actual commit + on_active_selections order and unchanged tick semantics, not direct manipulation only.
- [ ] **Step 3: Implement idle-day eligibility and renewal.** Monotonic day decides 30 full days, not floating comparison. Expired stable priority and its old challenge round cease eligibility; user words/heat remain. Fresh active selection rebuilds under configured threshold. Existing owner and cross-scheme canonical keys stay intact; fuzzy/partial/correction cannot borrow Exact preference merely by text.
- [ ] **Step 4: Verify GREEN** with all old stability tests except explicitly superseded default/expiry expectations; preserve active-vs-passive, threshold1–4 and fresh-round behavior. Commit `feat(learning): expire unused selection preferences`.
- [ ] **Step 5: Report for reviewed integration** before storage migration implementation.

## Task L4: Version Learning Storage and Publish Complete Generations

**Files:** New `tsv/generation.rs`; Modify `tsv/{mod.rs,read.rs,write.rs,validation.rs,preferences.rs,expressions.rs,load_report.rs}`、`learner.rs`、`tables/mod.rs`; existing TSV/learner temp-directory tests.

**Interfaces / Format decisions:**

- v2 header explicitly identifies `version=2`, logical `tick`, monotonic optional UTC `day`, and generation ID. Dated rows persist finite mass plus its own optional date; preferences persist last-use date. Do not reinterpret a v1 integer as a day or mass.
- `generation::load_into(dir: &Path, accept: impl FnMut(LoadRow) -> bool) -> LoadReport` preserves the existing streaming loader rather than materializing all Rows and Tables simultaneously. Add a typed `LoadRow::Day(u32)` for known v2 day metadata; absent means unknown. Use explicit v1 loader fallback only when no current manifest exists. A present but invalid v2 manifest is a blocked load, not permission to resurrect v1.
- `generation::persist(dir: &Path, rows: &Rows, tick: u32, day: Option<u32>) -> Result<(), LearnError>` writes a complete owned generation in a subdirectory, then atomically replaces root `learning-current` as its last publish point using existing atomic-write primitives. Generation ID is persisted monotonic metadata, no wall clock/random/network.
- All word/heat/ngram/expression/preference data for a published view is loaded from its generation. Root legacy TSV files remain available for recovery and are not mixed into new published views. Staging generations are never accepted implicitly; preserve previous complete generation until next successful publication/explicit maintenance.
- `statistics-clear` protection stays authoritative across generations. Clear-statistics publishes a complete empty-statistics view retaining user words/tombstones/tick, with existing recovery marker retained until publication succeeds.

- [ ] **Step 1: RED migration tests.** Load literal v1 fixtures with current tick/heat, prefs, user word and ngram; supply first day and persist/reload. Assert old effective heat becomes the new baseline, no invented age, no date-as-tick, no duplicate words or new votes, tick preserved. Literal v2 roundtrip proves no second decay. Corrupt numeric mass/date/header fixtures must be rejected/quarantined by existing policy.
- [ ] **Step 2: RED generation failure tests.** Use real temporary filesystem; simulate interruptions by creating the exact intermediate staging layouts and invalid/truncated current manifest. Before publish loader sees only old complete view, after publish only complete new view. Missing referenced file blocks load; no silent fallback to stale root v1. Test marker + partial new generation cannot resurrect cleared statistics.
- [ ] **Step 3: Implement versioned parsers/writers and publication.** Keep validation at TSV boundary, pass typed rows inward. Preserve LoadBlocked refusal to persist and existing recovery/permissions conventions. Failed writes retain usable in-memory state and old manifest; do not remove user's original word data. No generic journal framework, background migration service or new runtime dependencies.
- [ ] **Step 4: Verify GREEN** across v1/v2/empty/blocked/clear/restart/failure fixtures. Record downgrade limitation: old binaries do not consume v2 generations; do not promise lossless binary downgrade without restoring matching preserved data.
- [ ] **Step 5: Commit** `feat(learning): publish versioned dated learning snapshots`; report for reviewed integration.

## Task L5: Verify Idle Publication, Performance and Clear Recovery

**Files:** Existing learner/table full-capacity tests and learning validation notes referenced by main report. Main owns integration/ABI/UI tests.

**Interfaces:** No additional shared methods. `set_day` is pure in-memory; `persist` is explicit I/O; `maintain` owns idle snapshot publication as before.

- [ ] **Step 1: Add missing boundary tests** for 29→30 date transition plus old user-word snapshot IDs, max u32 day gap underflow, repeated same-day update, date set before/after learning disabled, long idle/reopen, user word preserved after clear, and a corrupt new preference file with LoadBlocked protecting all writes.
- [ ] **Step 2: Run consolidated guarded checks:** learning tests including existing full-capacity suite, `cargo clippy -p learning --all-targets -- -D warnings`, and later main-owned workspace checks. No parallel Cargo. Record durations of first-day migration vs warm query/commit, with realistic table sizes and no user records.
- [ ] **Step 3: Audit for old tick-as-time hot paths**, root-only stale loaders, duplicate decimal rounding and per-key full-table scans. Remove only superseded implementations after all callers migrate. Keep v1 parsing required for old data.
- [ ] **Step 4: Commit** `test(learning): cover dated persistence recovery`; report final exact interfaces, commits, tests and unresolved issues. Do not claim Swift/native IMK acceptance on behalf of main.

## Self-Review Record

Spec §7 is covered by L1/L2/L4/L5, §8 A by L3 and main Task 5. Logical tick, published IDs, old-format/load-block/statistics-clear invariants each have tests. Date/timezone conversion is deliberately main-owned; learning accepts typed ordinal only. All five review-focus risks have named checks. A multi-file generation adds no clock, worker, external service or dependency. This plan is a decision record, not evidence that tests already passed.
