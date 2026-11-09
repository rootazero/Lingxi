# Lingxi L1 候选统一证据排序设计

日期：2026-11-03
状态：原文审批范围不据此扩大。2026-11-05 已批准的《L1 词频、主动调频与候选稳定性设计》已在隔离工作树实施统一比较器修订，最终验收尚未完成；不再以“产品实现尚未开始”描述当前代码。

## 2026-11-05 修订：统一分数与稳定主动偏好

本节及下文注明的修订以 [已批准的 11-05 设计](2026-11-05-l1-ranking-learning-stability-design.md) 为准，不表示原文全部历史条款重新获批。

- 所有来源仍进入单一 CandidateEvidence 比较器；覆盖/合法性先行，达标主动偏好优先，其余有效完整候选比较同量纲有效分数，不再把静态/domain/个人或 Word/Sentence 分成无法跨越的硬层。
- 完整词只获得经独立开发集校准的有限加分（本轮冻结 `whole_word_bonus = 1.0`）；LM、unigram/bigram、个人概率和使用统计不能因来源不同而按不兼容尺度比较。旧 uses/heat 不是主动投票。
- 同文只展示一次；保留当前输入有效的规范读音及偏好证据，显示 owner 使用真实静态/个人身份，不能因提前去重丢失偏好。平局使用稳定内容/资源身份，不由枚举顺序决定。
- 已建立习惯不受被动空格、热度衰减或上下文猜测翻转；竞争者须达到本轮阈值。域词前缀可参与现有有界补全，最终预算不扩大。
- 测量证据、未完成的 UI/真实 IMK 验证分别见 [本轮验收报告](../../eval/2026-11-05-l1-ranking-learning-stability.md)；历史截图根因不冒充本轮全部跳动的复现。

## 2026-11-08 修订：生产短表达的搜索边界

本轮搜索实验只在原总束宽内保留有限的同状态不同输出历史，随后仍通过现有句子生成与统一
`CandidateEvidence` 比较器；等价文本／覆盖身份不重复占用配额，合法不同读音和有效上下文
不被错误合并。该机制是泛化的候选多样性修复，不是 `已输入`、`未输入` 或任何前缀的特判，
也不新增统一的 1+2 加分、词性模型、救援排序器、公开配置或协议容量。

当前隔离工作树已通过结构性 engine／candidate／双拼测试；正式六探针需要当前源码构建的
base + domain 资源，资源缺失时只能标记 BLOCKED。完整四格对照、dev/heldout、性能和真实
IMK 可见性不得用离线合成测试替代，结果记录于 `docs/eval/2026-11-08-productive-short-phrase-l1.md`。

## 1. 意图

Lingxi 当前存在两类直接影响输入体验的问题：

- 输入 `shiyi` 时，L1 首选是 `是一`（实际路径为 `是` + `一`），而完整词 `是以` 排在后面。
- 输入 `zuheci` 时，L1 首选是 `组合此`（实际路径为 `组合` + `此`），完整词 `组合词` 排在后面。
- 候选顺序会随词库、LM、用户学习快照和候选重算而让用户感觉跳动，低频、低可信甚至不应优先的结果可能进入前列。

目标是重构 L1 候选排序的架构契约，使词候选、句子候选、用户学习候选和不同词库来源可以被统一解释、稳定比较和回归验证；最终采用统一证据模型，让句子模型保留自然排序能力，同时让完整词、来源质量和覆盖范围直接参与同一个全局比较器。

本设计当前选择并最终采用**方案二：统一 CandidateEvidence 排序**。完整词不会通过独立的第二套救援排序获得特殊地位，而是作为统一证据模型中的一种候选，与句子、用户学习和其他词库来源进行稳定、可解释的全局比较。

## 2. 已确认的根因与证据

在隔离分支 `keyboard-ranking` 上使用正式资源 `/Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx` 完成 CLI 复现，未经过 AI/L2：

```text
shiyi:
1. 是一
2. 是伊
3. 是义
4. 是以

zuheci:
1. 组合此
2. 组合次
3. 组合茨
4. 组合成
5. 组合
```

解释信息显示：

- `shiyi` 被 lattice 选为 `是` + `一`，总分 `-11.90`；`是以` 为 `-13.84` 的失败路径。
- `zuheci` 被选为 `组合` + `此`，总分 `-25.95`；`组合词` 为 `-27.95` 的失败路径。

因此当前问题首先是 L1 的候选来源和评分契约问题，不是异步 L2 回写问题。

关键代码路径：

- `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/engine/src/engine.rs:609-638` 先生成 `sentences(...)`，再合并 prefix/completion 词候选，之后执行 `assemble_with_resources(...)` 和 `personal_candidates(...)`。
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/engine/src/candidates/sentence.rs:57-80` 先按 lattice 分数和文本去重取得有限句子路径，再按 loose 层排序。
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/engine/src/candidates/assemble.rs:283-340` 使用 `sentences` 在前、ranked words 在后的来源链；`taken` 保留第一个文本来源，只有后续 `exact_word` 可以替换前一个非 exact 来源。
- `sentence_source` 只把完整、全 exact、静态、汉字、单词路径标为 `exact_word`；多词的完整 exact sentence 仍是 `CandidateKind::Sentence`。
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/engine/src/candidates/prefix.rs:29-106` 的排序键为 `(key_span, complete, exact, user_first, score, word_id)`，只在词来源内部排序，不能解决句子来源与词来源的全局比较。
- `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/engine/src/scorer.rs:140-205` 将 LM、unigram、bigram 与 learner weight 混合；这些信号能稳定计算，但目前不足以表达来源可信度和完整覆盖优先级。

## 3. 目标与非目标

### 目标

1. 为所有 L1 候选保留统一、可解释的证据：来源、覆盖范围、读音精确度、词库层级、候选类型、LM 分数和用户学习信号。
2. 使用一个稳定的全局比较器比较词候选、句子候选和用户候选，避免 assembly 的来源链隐式决定排名。
3. 保留现有 lattice、LM、词库快照、learning 和候选选择链路，优先连接已有模块。
4. 让完整精确词可以参与全局比较，但不因“完整词”三个字自动置首。
5. 让完整精确词、完整精确句子和分词路径通过同一个证据比较器竞争，不因候选类型自动置首。
6. L1 在 AI 关闭、断网、超时或 L2 崩溃时行为完整且不变慢。
7. 维持既有 L2 不重排 L1 的边界；L2 仍只能使用稳定的 L1 基线和候选 digest。

### 非目标

- 本阶段不重写语言模型、词库格式、beam search 或 learner 存储格式。
- 不新增大规模固定短语库，不针对 `是以`、`组合词` 写硬编码。
- 不把云端预测接入 L1 排序，不用 AI 结果修补 L1 词频。
- 不改变 L3、L4、语音、Provider、网络或凭据存储。
- 不在没有真实证据时宣称解决所有低频词、错别字或自然语言表达问题。

## 4. 参考项目得到的约束

可用参考路径与结论：

- `/Volumes/TBU4/Github/librime/src/rime/candidate.cc:34-52`：候选按 segment 起点、覆盖长度、quality 比较，平局返回 0，排序契约清晰。
- `/Volumes/TBU4/Github/qingjian/crates/qingjian-dictionary/src/matching.rs:1-45`：`Match` 同时携带 `frequency`、`reading_total`、`secondary`、`exact`，并通过 `reading_share()` 防止稀有读音继承常见读音频率。
- `/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/sentence/mod.rs:1-130`：Viterbi、personal interpolation 和搜索预算都是明确参数。
- `/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/engine/prediction/mod.rs:1-9`：云端预测只填充尾部，不参与本地候选排序。
- `/Volumes/TBU4/Github/aime/docs/rime-config-reference.md`：处理器、translator、filter、`sort: by_weight` 和 `custom_phrase` 都有明确顺序与独立职责。
- `/Volumes/TBU4/Github/rime-ice/double_pinyin_sogou.schema.yaml:85-90`：纠错、置顶、过滤、去重按显式顺序运行。
- `/Volumes/TBU4/Github/rime-wanxiang/wanxiang.schema.yaml:98-145`：固定短语、上下文重排、替换、序列和去重是分开的滤镜阶段。

`/Volumes/TBU4/Github/rime` 与 `/Volumes/TBU4/Github/moqi-im-windows` 在本机不存在，因此不将其实现细节当作证据；使用 `librime` 和 `rime-ice` 作为可用 Rime 参考。

## 5. Approaches

### 方案一：来源分层装配

在现有 assembly 前增加固定来源层级，把主词库完整词、用户词、句子和补全分成若干桶后依次装配。

优点是改动较小、行为容易解释；缺点是层级容易继续膨胀，LM 与 learner 仍可能被分散在多个排序规则中。

### 方案二：统一 CandidateEvidence 排序（当前实施方向）

为每种候选构造统一的 `CandidateEvidence`，包含：

- 原始候选身份和文本引用；
- key span、是否完整覆盖、是否 prefix/partial；
- 单词、句子、用户表达等候选类型；
- exact reading、字典层级、静态/用户来源；
- LM/unigram/bigram 分数；
- learner weight、personal probability 和使用次数；
- 当前用于稳定排序的 word id、文本和生成顺序。

所有来源先转换成证据，再由一个全局比较器排序和去重。比较器应优先处理确定性安全属性，再比较模型分数：输入覆盖和合法性不能被普通分数抵消；同一安全层内才比较来源质量、LM 和学习信号。

优点是能直接表达当前根因，保留模型排序能力，并为不同词库来源和候选类型提供统一接口；缺点是需要谨慎定义比较顺序，不能把“完整”简单变成无条件最高优先级。

### 方案三：句子优先 + 完整词确定性救援（不采用）

保留统一证据排序的结果作为默认句子候选顺序；随后执行一个窄范围的完整词救援检查。只有完整覆盖、精确读音、主词库来源、合法文本和可接受分数/证据差距同时满足时，才把完整词提升到前列；否则保留句子模型顺序。

它可以缓解当前两个案例，但会形成主排序之外的第二套特殊规则，导致排序解释、测试和后续词库治理继续分裂。因此不作为最终架构；完整词的优先级必须直接由统一证据比较器表达。

## 6. 选定路线与最终边界

用户最终选择：**方案二——统一 CandidateEvidence 排序**。

本次实现不建立独立的完整词救援层，也不让 assembly 的来源链隐式决定候选顺序。所有候选先转换为统一证据，再由一个全局比较器完成排序、去重和稳定 tie-break。

统一比较器的原则：

- 先比较输入覆盖、读音合法性、候选状态和敏感输入等不可被普通分数抵消的安全属性；
- **2026-11-05 修订：** 完整有效覆盖内先尊重达标主动偏好，再比较同量纲有效分数；候选类型、词库层级、静态/用户来源不是额外硬排序层；
- LM、unigram、bigram、learner weight、personal probability、使用统计与有限完整词加分在同一评分契约中比较；个人表达不得使用缺失模型分数的零值假优势；
- 最后使用规范读音、文本、稳定资源/表达身份解决平局，不以遍历或生成顺序掩盖身份不稳定；
- 完整词可以因为证据更强而超过分词句子，也可以在证据不足时让句子路径胜出；不存在额外的无条件置顶规则。

实现阶段分为两步，但两步都属于方案二：

### 阶段一：建立统一证据模型

- 复用现有 candidate、sentence、lexicon、scorer、learner 类型和数据，不重复计算已有分数。
- 在 assembly 入口创建统一证据表示，明确记录候选来源、完整性、读音精确度和模型分数。
- 让词候选与句子候选通过同一个比较器排序。
- 去重在证据比较后执行，重复文本保留证据更强、顺序更稳定的实例。
- 保留现有 `select_candidate`、学习提交、双拼 raw/decoded/display 分离和 L2 generation guard。

### 阶段二：完善统一比较器和来源治理

- 根据真实资源正负例校准证据字段的相对优先级，但不引入硬编码词条。
- 明确主词库、domain、用户词、个人表达和句子路径的来源规则。
- 将 `reading_share`、主次词库差异、完整覆盖和合法文本约束映射为统一证据，而不是另起救援流程。
- 删除旧的 sentence-first 隐式装配和重复的局部排序逻辑，避免两套比较器并存。
- 通过完整词应优先、句子应优先、低可信候选应降级三类样本共同验证排序模型，不能只优化两个报告案例。

方案三的确定性救援思路作为历史备选保留在本设计的 approaches 对比中，但不进入最终产品架构；如果未来证据显示统一比较器仍无法表达某类产品策略，必须重新提交独立设计，而不是在本实现中偷偷增加第二套排序路径。

## 7. 兼容性和硬约束

- L1 不依赖 AI，候选首屏仍必须同步完成。
- 不改变 `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core/crates/ai` 的异步协议；L2 只能读取稳定 L1 基线。
- 不重复调用 provider，不把网络延迟带入 L1。
- 不破坏静态词库快照的原子切换和 learner 持久化。
- 候选顺序的 tie-break 必须稳定，至少包含现有文本/word id/生成顺序中的确定性字段。
- 不能使用 `any`、不能引入不必要的抽象、不能新增网络依赖或系统 API。
- 改动后的旧 assembly 分支和不可达逻辑必须清理；不得留下两套互相竞争的排序路径。

## 8. 验收

### 确定性行为

- 使用真实 `/Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx`，`shiyi` 的候选顺序不再由句子来源隐式压过完整词来源；统一比较器启用后，满足统一证据条件的 `是以` 可以进入首位或前列。
- `zuheci` 同理，`组合词` 不会因为 `组合` + `此` 的普通句子路径而无条件落后。
- 低可信、次级词库、部分覆盖、错误读音和普通 prefix 候选不会仅凭长度抢到首位。
- 同一输入、同一资源、同一学习快照重复运行得到完全一致的候选顺序。
- 完整词证据不足时，允许句子模型结果保留；统一比较器不把完整词全局硬置顶。

### 回归边界

- AI 关闭、断网、超时、旧 generation 返回时，L1 候选不受影响。
- `candidate_ranking_failure_keeps_l1_order`、`new_generation_cancels_old_cohort_and_rejects_old_return`、`context_sentence_input_and_context_changes_revoke_old_results_and_tokens`、`refresh_preserves_generation_and_cache` 继续通过。
- 覆盖全拼、双拼、prefix、completion、用户词、domain 词、学习更新、词库快照切换和候选选择。
- 覆盖至少一组完整词应优先、一组完整词证据不足、一组错误/低可信候选、一组句子路径胜出的正常输入。

### 性能

按项目基线分别测量 P50/P95/P99：按键处理 P95 ≤5ms，L1 首次候选可见 P95 ≤20ms；统一证据构造和排序不得引入可见阻塞。未经实际测量不得声称达标。

### 真实资源证据

记录构建版本、base/domain 资源 hash、scheme、学习快照状态和完整 CLI explain 输出。fixture dictionary 只能验证协议和边界，不作为正式词库验收证据。

## 9. Builder check 决策记录

独立 builder check 提出了以下实施问题，已在设计中作出明确决定：

1. **不加入独立救援阶段。** 文档中此前“最终方案三启用后”的表述是旧路线残留，已改为“统一比较器启用后”。完整词只能通过统一 `CandidateEvidence` 比较器改变位置。
2. **多词完整句子仍参与统一比较。** 单个静态词可携带 word-source 证据；多词 exact sentence 保留 `CandidateKind::Sentence`，但可携带完整覆盖、全 exact 和静态资源证据。它不会获得单词来源标记，也不会被人为排除。
3. **先形成有明确预算的候选池，再全局排序。** 现有 lattice、prefix 和 completion 搜索预算继续存在，但改为显式的 source budget。统一比较器不能依赖来源链顺序；完整覆盖候选在各自预算内必须先进入候选池，不得因为另一个来源的局部排序而被提前丢弃。候选池仍须有总量上限，具体数值由实施计划和性能基线确定。
4. **完整覆盖是强证据，不是所有场景的绝对置顶。** 在输入已经完整覆盖且存在合法完整候选时，部分覆盖候选不能仅凭普通 LM 分数超过它；在用户仍处于可继续输入的 prefix/completion 状态，部分覆盖候选可以保留并按 completion 语义参与比较。统一比较器通过候选状态和覆盖证据表达这一区别，不新增救援分支。

以上决定保持方案二的单一排序路径，并将候选预算、候选类型和覆盖证据作为可测试字段。

## 10. 设计后的实施工作

设计批准后，先生成实施计划，再按计划在 `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking` 修改代码。实施计划需要明确：

1. `CandidateEvidence` 的最小落点和生命周期；
2. 现有 `assemble_sources`、`sentence_source`、`ranked_source`、`personal_candidates` 的连接方式；
3. 阶段一和阶段二的测试边界；
4. 旧逻辑清理位置；
5. 真实资源 CLI/FFI 验证命令和性能测量方法。

最终交付必须包含代码 diff、删除的旧逻辑、真实资源复现结果、测试结果、性能数据、独立 review 和剩余风险。