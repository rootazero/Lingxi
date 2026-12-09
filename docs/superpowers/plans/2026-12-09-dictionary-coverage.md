# 多源词库覆盖实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** 让「施害者」及有代表性的同类词在正常完整码输入中可选，并验证跨方案收益。

**Architecture:** 先比较词源、计数、打包成员和输入命中。用现有离线构建比较保留策略，按候选质量门槛选定默认值。词库改进可独立验证，L2 走并列计划。

**Tech Stack:** Rust、Cargo、Make、Python 3、灵犀 CLI。

**Spec:** [多源词库覆盖与候选连线设计](../specs/2026-12-09-dictionary-coverage-l2-design.md)

## 全局约束

- 第一线独占 `core/tools/corpus/`、`core/tools/lx-build/`、`core/Makefile` 和评测。L2 分支独占 FFI L2 与 macOS L2。主工作树只读。
- 审核词源逐文件许可与派生关系，受限数据只做本地对照。比较使用 `(词形, 完整标准音节序列)` 作为键，词形和读音分别归因，权重走现有语料评分。
- Cargo 经 `apple/Scripts/cargo-guarded.sh`。构建数据放隔离目录。L1 保持离线，独立分发资源格式沿用 `.lx`。
- 默认变动遵从[既有候选质量门槛](../specs/2026-11-20-candidate-quality-design.md)。先冻结留出与检验口径。样本不足、通用输入退步、保护用例失败或性能数据不可比时保留原默认，可交付明确可复跑的实验配方。

## 审阅重点

- 同一词形的另一合法读音仍须可选。由任务 1 分读音归因，任务 2 回放。
- 没有语料证据的长尾、已有必保项与同音首选可能竞争。由任务 2 固定保护对照。
- 词源派生、固定件或 NOTICE 出错可能引入不可分发数据。由任务 1 作逐源判断，任务 2 核对产物。
- 基础库和扩展库重复词形可能改变排序与首屏。由任务 2 同时回放两种加载方式。
- 运行时变慢、包变大和代码增长需按同一条件归因。由任务 3 测量。

### Task 1: 冻结对照和覆盖样本

**文件归属**：`core/tools/corpus/sources.toml`、`core/assets/licenses/`、`docs/eval/2026-12-09-dictionary-coverage.md`。逐词对照和缓存留在隔离数据目录。

- [ ] 记录正式发布 2026.11.17.1 哈希、当前配方有/无 600,000 上限的来源 pin、同一份计数及产品入口；复用 `lx-build pack --retained-vocab-out` 导出两个集合比对。核对 `shi hai zhe` 和单字读音。
- [ ] 对照当前注册的万象、pinyin-data、phrase-pinyin-data、THUOCL 和可读参考词表。核查 librime 与其他参考的实际词库文件及许可，记录不可读取或同源。输出分层数量、交集、读音冲突和短词断层，公开报告仅写统计、原创用例和用户提供的故障。新增词源须有固定版本、原始许可及目标层匹配的证据，再更新现有 manifest 与 NOTICE。
- [ ] 按未入源、读音冲突、裁剪、未召回、低排输出开发归因。给「施害者」及「受害者」附完整码，用可确认不同读音的原创保护样本检查去重。记录 `hand-200` 及可验证来源的 Wiki/LCCC 留出身份，锁定独立目标样本、Top-K 和单侧配对统计前提。留出来源无法证明独立时标为探索。

### Task 2: 有界覆盖与回归

**文件归属**：`core/Makefile`、`core/tools/lx-build/src/commands/pack.rs`、`core/tools/lx-build/src/score.rs`。运行时 `core/crates/cli/src/commands/eval/` 只允许测量入口补齐。仅修改实测需要的文件。

- [ ] 在相同输入下比较原配方、一个有界基础成员策略和一个降低扩展词长的对照。首选复用 pack 参数及 retained-vocab；只有现有参数无法表达有证据支持的策略时才修改 pack 和 score。独立记录包字节、成员增删、长度、来源及词频桶。禁止加入运行时特判或凭单例扩大默认包。
- [ ] 复用 `lingxi query` 与 `lingxi eval --report-json --candidate-diagnostics` 验证开发集和两个完整码常规首屏。回放确定名次后的选择上屏、同音首选、多音、合并扩展和旧产物。若新增 pack 策略，在 lx-build 自带模块测试中固定成员上限和保留语义；用原创行验证小包时失败。若新增数据发布分支，用现有政策检查验证许可和资源完整性。
- [ ] 冻结单个候选后跑预定留出。同输入同配置报告 Top‑1/5/10、字准确率、错转对/对转错及配对区间，覆盖全拼、全部内建双拼、基础及基础加扩展。按[验收规则](../specs/2026-11-20-candidate-quality-design.md)决定默认行为。运行 `apple/Scripts/cargo-guarded.sh cargo test --locked -p lx-build -p cli` 及 `lingxi validate-resources` 的对应资源模式。

### Task 3: 集成、性能和文档

**文件归属**：`docs/eval/2026-12-09-dictionary-coverage.md`、`FEATURE_LOCATOR.md`、`docs/data/base-lx-recipe.md`。根据实际变化校对平台资源/功能入口的引用。

- [ ] 以同机同发布配置交错回放 L1、L2 各自及组合。直接使用候选诊断的每键 P50/P95/P99；macOS 首次可见延迟使用现有 native quality 捕获，列出环境、样本数、范围、P50/P95/P99 或具体未测原因。对比正式发布和当前重建配方，区分资源及代码因素。按文件列净代码变化和删除的调用关系。
- [ ] 将第二线审查通过的自包含提交集成到 `codex/dictionary-candidate-coverage`，运行 `apple/Scripts/cargo-guarded.sh cargo test --locked --workspace` 并复验 macOS 与实际选择。汇总受影响回归及风险。
- [ ] 新增功能索引，指向代码、配方、独立资源、候选和验收。将许可调查的历史表与现行规则明确互链。检查文件链接、命令、敏感信息和 `git diff --check`，提交已验证内容。保留主工作树和已安装资源。
