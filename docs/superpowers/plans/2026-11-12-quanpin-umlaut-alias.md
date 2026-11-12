# 全拼 ü 别名 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 全拼输入 `lue/nue` 获得标准 `lve/nve` 的正常读音路径，保留原文与输入方案边界。

**Architecture:** 在 `quanpin::push_edges` 的完整音节查找前，仅映射这两个完整片段；公共音节表、前缀解析及双拼不变。L1 与 L2 沿用同一 Exact 边及标准音节编号。

**Tech Stack:** Rust，Cargo workspace，现有引擎测试固定件。

**Spec:** `docs/superpowers/specs/2026-11-12-quanpin-umlaut-alias-design.md`（用户已于 2026-11-12 确认）

## Global Constraints

- 兼容始终生效，不依赖模糊音、纠错或 AI 开关。
- 不修改标准音节表、编号、TABLE_HASH 或 `.lx` 词库。
- 不修改原始按键、展示拼音、回车原文上屏或按键坐标。
- 双拼、形码及公共编码查询不增加别名。
- 所有 Cargo 命令从工作树 `core/` 经 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh` 执行。
- 当前仓库使用 main；独立分支 `quanpin-alias` 从现有 main 29254bc4 建立，不执行合并、推送或安装。

## Review Focus

- 连续别名与中间音节：两个别名可连续解析，不消耗纠错预算。
- 撇号：保持强制分隔与真实按键跨度，不跨 `lu'e` 归一化。
- 不完整输入与编辑：逐键输入、删除再追加和重算的候选行为一致。
- L2 证明：标准化读音可获严格 Exact proof，但非标准读音字符串仍被拒绝。
- 双拼与普通 u 韵母：7 个既有方案和普通音节不受新增全拼别名影响。

---

### Task 1: 实现并验证全拼别名

**Files:**
- Modify / Test: `core/crates/pinyin/src/quanpin.rs`，完整音节识别与模块单元测试。
- Create / Test: `core/crates/engine/tests/quanpin_alias.rs`，真实引擎集成回归。

**Interfaces:**
- Consumes: `edges_at(keys: &[u8], at: usize, options: &EdgeOptions) -> Vec<Edge>`；`Engine::l2_request_pinyin(&self) -> Option<String>`；`Engine::prove_l2_candidate_strict`；`Engine::handle`。
- Produces: 不新增公共 API；别名的 Exact 边引用现有 `lve/nve` 编号，并保持原始 `len`。

- [ ] **Step 1: 验证基线。** 运行 `cargo test -p pinyin`，确认现有测试通过。检查引擎固定件与 L2 claim 结构后写测试。
- [ ] **Step 2: 添加失败测试。** 解析器测试断言两组别名与标准拼写的完整 Exact 边相同；验证非零偏移、连续输入、撇号折叠、独立保留 `lu/nu` 路径、不跨强制边界；公共查表仍拒绝 `lue/nue`。引擎以标准读音固定件「略 lve」「虐 nve」「虐略 nve lve」「略好 lve hao」验证候选、原始显示、回车、L2 标准读音与 strict proof；修改 claim 为非标准读音应拒绝。用 `Lattice::push_key` 与 `Lattice::rebuild` 比较词图，并覆盖删除追加。
- [ ] **Step 3: 运行失败测试。** `cargo test -p pinyin quanpin::tests::umlaut_alias` 与 `cargo test -p engine --test quanpin_alias` 应因缺少别名 Exact 路径/目标候选失败，不能因编译错误失败。
- [ ] **Step 4: 最小实现。** 在 `fn push_edges(edges: &mut Vec<Edge>, text: &str, len: u8, at_end: bool, options: &EdgeOptions)` 中只对完整查找参数执行 `lue → lve`、`nue → nve`；前缀查找继续用原 text。注释解释基础拼写兼容不属于模糊音/纠错。
- [ ] **Step 5: 运行完整验证。** `cargo test --workspace`；`cargo fmt --all --check`；`cargo clippy -p pinyin -p engine --all-targets --all-features -- -D warnings`。预期全部通过；记录测试跳过资源的限制，不声称实机或延迟达标。
- [ ] **Step 6: 独立审查与提交。** 审查整个分支对设计的符合性、切分/显示/L2/双拼边界；修复实质发现并复验。提交 `fix(pinyin): support full-pinyin umlaut aliases`，保持主工作区无产品改动。

## Execution notes

采用本会话直接实施（单一局部任务），完成后独立审查。用户已确认设计并继续实施，无需重复确认执行方式。基线和失败测试日志保留在本计划的 git-ignored 验收目录。
