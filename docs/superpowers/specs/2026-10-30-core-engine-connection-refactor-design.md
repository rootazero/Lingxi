# Lingxi Rust core 连接优先重构设计

日期：2026-10-30
状态：已批准并实施
范围：`core/crates/engine`、`pinyin`、`dict`、`lm`、`learning`，以及它们与 `ai`、`ffi` 的边界审查与必要连接。

## 1. 意图

Lingxi 的 Rust core 已经具备拼音解析、双拼、音节 DAG、增量 lattice、束搜索、候选排序、词库分层、学习、L2 proof 和 L3 纠错等能力。本次工作解决的问题是：已有模块之间仍有连接断点，候选装配和 Engine 生命周期承担过多策略，词库 catalog 的快照变化无法直接形成运行中的 Engine 状态，候选身份在 Engine、AI、format、FFI 之间需要更明确的转换契约。

目标是先把已有能力连接成一条清晰、可验证的运行链，再以小切片整理内部边界。所有现有 L1 行为和已批准的 L2/L3 契约都作为兼容基线。

## 2. 目标

1. 建立 `LexiconCatalog → LexiconSnapshot → Base → Lexicon` 的明确运行时采用边界，使词库启用、禁用、导入、删除和 reload 后的 Engine 重建行为可预测、可测试。
2. 将候选装配拆成职责清晰的内部阶段，至少区分候选来源合并、候选政策排序/分组和英文/Emoji/raw 资源插入；保留现有候选结果。
3. 明确 Engine Candidate、AI candidate、format identity 和 FFI wire 之间的边界，防止文本、span、source、generation、proof 和 token 状态漂移。
4. 保留并显式保护 lattice 增量不变量、Scorer 的统一打分入口、双拼零候选简拼回退、混输排序、L1/L2/L3 隔离和学习安全边界。
5. 为个人 n-gram prediction、宿主异步调度和未来更丰富的 LM 留出清晰接缝，但不把线程、时钟、联网或异步 worker 引入 Rust core。
6. 根据调用关系、编译器和 Clippy 证据清理真实死代码、过期导出和失效文档，不凭模块名称猜测删除对象。

## 3. 非目标与反目标

- 不重写 lattice、DAG、beam 或拼音解码算法。
- 不把 L2 重新做成 L1 重排，也不恢复旧的整句生成/独立联想区语义。
- 不把 Qingjian 的线程 worker、Tokio、网络模型或宿主实现复制进 Rust core。
- 不把 Rime/Wanxiang 的 Lua processor、translator、filter 产品功能直接移植到 L1。
- 不新增神经模型、三元模型或云端请求作为本轮的隐含依赖；prediction/LM 扩展只有在现有边界完成后另立切片。
- 不改变 `.lx` 文件格式、WordId 语义、学习数据文本键、L2 proof 规则、FFI ABI 或用户配置格式，除非后续独立设计明确批准。
- 不删除当前公开模块或兼容接口，除非调用图和测试证明它们是无用的，并且先安排迁移或收窄公开面。

## 4. 当前架构和必须保留的不变量

当前主链为：

```text
KeyEvent
  → Composition
  → pinyin DAG / SpanPath
  → Lattice / Beam
  → Sentence + Ranked + Completion
  → Scorer / Lexicon
  → candidate assembly
  → Frame / commit
  → Learner
```

必须保持：

- `Lattice` 节点 `j` 只依赖 `keys[..j]` 与首词上下文；`push_key` 的增量结果等于整体重算结果；占位弧不改变上下文。
- `SpellingStats` 继续作为 DAG、span limit、beam tie-break、Scorer 和候选 tier 之间的共享契约。
- `Lexicon` 的 base/domain/user ID tagging、查询顺序、同形去重和 user epoch 同步语义不变。
- 已批准的中文优先/英文后退、全跨度 raw 回退、双拼 fallback 和英语学习隔离行为不变。
- `Engine` 对外按值返回；按键 API 不 panic；非测试生产代码不使用 `unwrap`/`expect`。
- L1 同步路径不依赖 AI、线程、时钟、网络或文件 I/O；Rust 时间继续由宿主注入，学习落盘继续由既有 persist 边界驱动。
- L2 结果仍须经过当前输入 key proof、generation/stamp 和 Engine 本地验证；L3 继续使用现有 correction identity、revision 和受控提交路径。

## 5. 参考模式的映射

### Qingjian

[`composing.rs`](/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/engine/composing.rs) 对 composition、commit history、cursor 和 retype snapshot 的集中管理，以及 [`worker/mod.rs`](/Volumes/TBU4/Github/qingjian/crates/qingjian-predict/src/worker/mod.rs) 对请求序列、过期结果和取消的处理思想。Lingxi 只吸收边界和状态契约，不引入 Qingjian 代码、线程模型或异步依赖。

### Librime

借鉴 `Context`、processor、segmentor、translator、filter、uniquifier 的职责划分。Lingxi 继续使用 Rust 的确定性函数调用链，不引入运行时插件系统；本次只把候选来源、政策和资源插入划分成可测试的内部阶段。

### Rime-Ice / Rime-Wanxiang

借鉴 schema 中显式的候选来源顺序、补全/用户词库开关和多层词库组织。错音词库、动态 Lua filter、句子派生和产品快捷功能不进入 Lingxi L1。Lingxi 的 mapping 目标是内部 typed policy，而不是 YAML/Lua 配置系统。

## 6. 选择的构建路线

本次选择路线 B：现有模块连线优先，局部整理候选边界。

路线 A（先做完整 typed pipeline）保留为后续方向，但当前一次性触及 Engine、Composition、commit、candidate、learning 的风险过高。路线 C（迁移 Rime/Qingjian 能力）会把动态脚本、异步 worker 和更大的 LM 变化带入 L1，违反当前 core 约束，因此不作为本轮方案。

## 7. 设计方案

### 7.1 Catalog 到运行中 Engine 的采用边界

在现有 `LexiconSnapshot` 和 `Base` 之间建立一个明确的内部采用操作，表达以下事实：

- catalog 的 snapshot 是不可变资源视图，带 generation、manifest、fingerprint 和 enabled IDs。
- 宿主显式把 snapshot 交给 Engine 采用，不做 catalog 到 Engine 的后台同步。
- Engine 先构建与 snapshot 对应的新 Base；构建成功后以一次性状态替换采用它，并清理不再有效的 composition、lattice、last commit 和 candidate registrations。
- 相同 fingerprint 的 snapshot 是 no-op；真正采用新的 fingerprint 时递增 Engine generation。
- 新 Base 构建失败时返回 typed error，旧 Engine 的 Base、composition、learner、config 和 registrations 保持完整，不产生半更新状态。
- 采用新 Base 时保留既有 learner、配置和宿主能力；词库变化不自动迁移或重写个人学习数据，学习数据继续以文本为键。

优先复用现有 `LexiconCatalog`、`LexiconSnapshot`、`Base::open_with_domains` 和 `Engine::reload_base`。只有现有 API 无法表达 snapshot adoption 的原子边界时，才增加最小的新类型或方法。

### 7.2 候选装配边界

保持 `candidate_list` 的现有来源和顺序判定，先拆内部数据流：

```text
CandidateSources
  ├─ sentences
  ├─ ranked words
  ├─ completions
  ├─ exact English
  ├─ emoji
  └─ raw fallback
        ↓
CandidatePool / source evidence
        ↓
CandidatePolicy
  ├─ full-span Chinese priority
  ├─ mixed-input English fallback
  ├─ shuangpin fallback priority
  └─ stable deduplication
        ↓
ResourceInsertion
  ├─ English resource entries
  ├─ Emoji entries
  └─ full-span raw entry
        ↓
Vec<Candidate>
```

内部结构必须保留足够的来源证据，不能在过早去重时丢失 `exact`、`complete`、`key_span`、`SpellingStats`、user/domain 身份、raw/word part 和 English source。排序 policy 只能消费证据并作确定性决策，不通过字符外观或任意分数阈值重新猜候选类型。

正常路径和双拼 fallback 共享来源、排序和去重机制，只允许通过 policy 参数表达“全跨度中文优先”的差异。现有 `assemble_with_resources`、`assemble_shuangpin_fallback_with_resources` 和 mixed-input/shuangpin 测试作为兼容基线。

### 7.3 Engine / AI / format / FFI 候选契约

先建立一张代码内可追踪的转换表，确认每个字段的所有者：

| 字段 | L1 Engine | AI/format | FFI | 规则 |
|---|---|---|---|---|
| text | 候选文本 | provider/display 文本 | wire 文本 | 选择时必须回到 Engine 本地校验 |
| source/kind | L1 来源 | AI 来源/候选种类 | 显式 wire tag | 不靠文本或图标推断 |
| span/keys | 当前 composition 证据 | claim span | wire span | 由 Engine proof 验证 |
| generation/stamp | Engine 当前状态 | AI request/result stamp | ABI 传递 | 过期结果拒绝 |
| identity/token | Engine registry | AI candidate identity | stable wire identity | 选择只能消费有效注册项 |
| learning | Engine commit | AI result metadata | 不由 wire 自行决定 | 统一经过正常 commit/learner 收尾 |

如果现有类型转换已经满足这张契约，只补注释和测试；只有存在字段丢失或重复计算时才改类型。

### 7.4 Prediction 和 LM 后续接缝

本轮只确认接口边界，不改变 `Engine::predictions` 的当前语义，也不新增个人 n-gram 或 trigram 的预测行为。现有 `LanguageModel::successors` 和宿主调用约束只通过文档、契约测试或内部接缝固定下来；具体输入、输出、排序和限额留给未来独立 prediction 设计，不在本轮生成新的公共预测 API。

## 8. 实施顺序

1. **契约基线**：以当前已批准的 keyboard、mixed-input、dictionary-management、shuangpin fallback 规范和现有 golden/contract tests 为行为基线，整理候选、catalog、reload、L2 proof、learning 和 mixed-input 的测试入口；不改变代码行为。
2. **Catalog adoption**：实现并测试 snapshot 到 Base/Engine 的明确采用边界，覆盖 enable/disable/reload、domain 变化、learner 保留、composition 清理和 generation 变化。
3. **Candidate assembly**：在一个文件范围内先提取候选来源池和 policy 输入，再拆资源插入；每一步保持已有 golden、mixed-input、shuangpin、completion、English、Emoji 和 raw fallback 结果。
4. **跨层候选契约**：审查 `engine::Candidate`、`ai::CandidateItem`、`format` identity 和 FFI wire 的实际转换点，只修复有证据的字段漂移或缺失。
5. **Prediction seam**：补充不改变当前默认行为的纯查询或宿主接缝测试；个人 predictions、trigram 和异步调度若需要新行为，另立设计。
6. **清理与文档**：依据调用图、Clippy 和测试结果删除死代码或过期导出；同步清理旧 SentenceScorer/L2 语义文档，保留历史文档的覆盖说明。

每个阶段保持单一 writer；候选装配和 catalog adoption 若文件范围无冲突，可在独立 worktree 中并行实现，合并后再进行跨层契约工作。

## 9. 验收标准

### 行为

- 现有 engine workspace 测试继续通过。
- mixed-input、shuangpin fallback、completion、English、Emoji、raw fallback、partial commit、learning 和 L2/L3 proof 行为与基线一致。
- catalog 的基础词库单选、domain 多选、禁用/重新启用和 reload 后 Engine 采用结果一致；禁用的 domain 不会通过 legacy 路径重新加载。
- 相同 fingerprint 的 snapshot 不改变 Engine generation；成功采用新的 fingerprint 只递增一次 generation。
- 新 Base 构建失败时旧 Engine 状态完整保留，不产生半更新状态。
- 新旧 Base 切换不会保留失效的 composition、候选 registration 或 last commit；learner 和配置按既有契约保留。
- Engine/AI/FFI 的候选身份、span、generation、proof、selection 和 learning 字段经过边界投影、format validator 与 wire encode/decode 测试验证。

### 工程

- `cargo fmt --all --check`、`cargo clippy --all-targets --all-features -- -D warnings`、`cargo test --workspace` 通过；命令按 `core/CLAUDE.md` 的共享锁、内存检查和工作目录规则执行。
- 受影响路径的基准继续报告 P50/P95/P99；没有实测的指标不声称达标。
- 不引入 tokio、rayon、线程、系统 API、联网或新的生产运行时依赖。
- 生产代码没有新增 `unwrap`/`expect`；文件和函数规模符合 `core/CLAUDE.md`。
- `git diff --check`、调用图和公开 API 检查确认没有无证据删除公共行为。

## 10. 风险与回退

- 候选顺序变化：每个拆分提交都保留 golden 和混输/双拼回归；若出现差异，先回退 policy 拆分，不修改评分算法。
- Catalog adoption 造成状态丢失：采用 `reload_base` 的现有清理语义，先增加状态回归，再扩展 API。
- FFI/AI identity 漂移：先做字段矩阵和 round-trip 测试，避免同时重命名多层类型。
- 性能退化：CandidatePool 和 policy 只在已有候选数量范围内分配；不做全词库扫描，不在按键路径做磁盘 I/O。
- 参考项目语义污染：所有来自 Rime/Wanxiang/Qingjian 的行为必须先映射为 Lingxi 自己的约束和测试，不直接复制动态功能。

若某一阶段需要改变已批准的产品行为、`.lx` 格式、FFI ABI、学习文件格式或 L2/L3 语义，立即停止该阶段并另写设计变更，不在本设计中隐式扩大范围。

## 11. 待实现者决定的内容

实现者可以决定：

- CandidatePool、CandidatePolicy、ResourceInsertion 的具体 Rust 类型名和文件位置；
- snapshot adoption 返回值的最小内部表示；
- 测试固定件如何按现有 engine/ai/ffi 习惯组织；
- 在不改变公共行为的前提下，哪些内部模块可以收窄为 `pub(crate)`。

实现者不能自行决定：

- 是否改变现有候选顺序或 L2/L3 语义；
- 是否把个人 n-gram 纳入 predictions；
- 是否引入线程、异步 runtime、联网或新的 `.lx`/FFI/学习格式；
- 是否删除当前公开 API；
- 是否把参考项目的动态脚本、整句生成或产品快捷能力加入 L1。
