# Lingxi 统一英语候选频率与排序重构

> **2026-10-27 修订：** 已批准的 [中英文混输候选排序设计](../specs/2026-10-27-mixed-input-ranking-design.md) 与 [实施计划](2026-10-27-mixed-input-ranking.md) 覆盖本文的 `clean Chinese full-span` 和“英语必须进入首屏”规则：只有全跨度、完整、全 Exact 的真实中文词条优先于英语；全部明确中文排完后才是精确英语，英语可到后页。英语不得写入中文词条、counts 或 n-gram，应打断跨英语段的中文 n-gram 链；不将尚未落地的独立英文学习带入本次修复。本文其余独立资源、raw-key 精确查询和候选身份边界继续有效。

## Before → after

Before: 英语词库由 Swift `EnglishLexicon` 独立加载和排序，TSV 只有类别派生 rank，不是真实频率；英语通过 `InputController.injectEnglishSupplements()` 作为 Swift overlay 注入。Rust L1 候选、Rust 学习、FFI Candidate wire、AI anchor 和英语选择路由没有共同候选契约。

After: 英语成为 Rust 引擎中的独立候选来源，但仍不进入中文 `.lx` 拼音容器。它通过显式 FFI `english_path` 加载构建期生成的版本化资源，以 raw ASCII token 为唯一查询键，只产生 100% exact 英语候选。英语和中文在候选装配层进入同一套 `UnifiedCandidateScore`，使用同一频率和学习量纲，并对英语施加明确的来源降级。Swift 只负责展示、编号、选择 freshness 和英语视觉标记。

全拼、小鹤、自然码、微软双拼、搜狗双拼、智能 ABC、紫光双拼、拼音加加只负责中文编码解释；英语层不读取 `displayPinyin`、解码后的拼音或方案专属 code。当前引擎没有五笔方案，本计划不伪造五笔验收。

## Why it matters

用户真正看到的是候选顺序和选择行为。当前英语与中文分别排序，中文 fallback 会错误挡住英语，英语 category rank 也无法和中文频率、学习热度比较。用户希望同一段 raw 输入中的中英候选使用统一频率竞争，同时让英语保持降级，保证真正的中文词条优先。

这次重构的可见结果是：`app`、`intel`、`application` 的 exact 英语候选可进入统一候选列表；`hove → 或者`、`bung → 不能` 仍由中文优先；英语 prefix 不显示为正式候选；输入方案切换不改变同一 raw ASCII token 的英语查询和频率。

## What caused this work

真实 FFI 数据显示，`app` 会出现 `a撇` 这类 full-span 混合 fallback，`hove` 会产生纯中文 `或者`，`bung` 会产生纯中文 `不能`。只看 key span 的 Swift gate 曾把混合 fallback 当成中文完整覆盖，反复造成英语消失或抢位。

graphify 代码图谱（生成于本 worktree）显示英语链路为：

```text
english.py → english-words.tsv → english-pack → bundle Resources
    → EnglishLexicon → InputController overlay → CandidatePanelController

.lx → Rust Base/Engine/Scorer/Learner → FrameSnapshot → Swift CandidateItem
```

参考项目取舍：qingjian 的 Rust 原生英语候选和学习分层最接近目标；librime 提供 exact/predictive/credibility 的候选排序思路；rime-ice 英语表多数没有真实权重；rime-wanxiang 英语表虽然有整数权重，但现有治理记录确认其 GPL/LDC 血缘，禁止迁移数据。

## Big decisions

1. **统一排序，容器隔离**：英语不进入 `.lx`。新增独立 `EnglishIndex`，由 `Base::with_english` 可选挂载；中文 `.lx` 的 syllable hash、Kind 和键空间保持不变。
2. **资源路径显式传递**：`LxHostConfig` 是固定大小的 v3 ABI，不能只追加字段。Phase 1 必须升级到 v4，更新 size/read matrix、cbindgen header、Swift layout 和旧 host 兼容路径；旧 host 映射 `english_path=None`。Swift 从 `Bundle.main.resourceURL` 传入。不能从下载词库 `dict_path` 推导 bundle 资源。英语加载失败只产生空 EnglishLayer 和诊断，不得让 `lx_host_create` 失败。
3. **英语候选只接受 exact**：raw token case-fold 后必须与词表 key 完全相等，且 raw token 全部是允许的 ASCII 字符。英语 prefix 不进入正式候选，不占 L1 槽位，不参与 Space/数字/Tab 选择；词频只用于 exact 词形冲突和未来可选的非候选提示，不制造 `app → apple` 这类正式英语候选。
4. **一个排序货币加显式降级**：所有候选转换为 `UnifiedCandidateScore { base_logp, learned_delta, match_penalty, source_penalty }`。英语频率使用 `zipf_milli → clamp((zipf_milli / 1000 - 9) * ln(10), -20, 0)`，未通过真实频率审计时显式标记 rank fallback。`ENGLISH_SOURCE_PENALTY = -3.0` 作为初始校准值，写入常量和回放报告。排序层级固定为：clean Chinese full-span > English exact > Chinese completion/raw fallback；clean Chinese 层内和 English 层内分别按统一 score、learned delta、稳定 source/id 排序。
5. **输入方案解耦**：英语层只接收 `raw_input`。方案只决定中文 candidate 的 `key_span` 和 `display_pinyin`，不改变英语索引、频率或 case-fold 规则。当前引擎支持的方案矩阵以 `InputScheme` 枚举为准，不包含五笔。
6. **wire 兼容优先**：当前 `LxCandidate._pad` 被文档定义为恒 0，不能直接假装成 flags。新增英语身份时正式升级 Candidate ABI，更新版本、结构布局、cbindgen header、Rust producer、Swift layout/decode 和旧宿主拒绝路径。Swift 对未知 kind/source 必须 hard reject/diagnose，禁止 `?? .word` / `?? .owned` 静默降级。
7. **英语学习独立文件、共享量纲**：英语选择使用 `base_logp + bounded learned_delta`，学习热度复用 tick/Heat 领域但不替换静态频率。落盘使用全新 `english.tsv`，不 bump 或修改 `words.tsv`、`counts.tsv` 版本。英语 scope 通过显式 language/source key 隔离，不能把 `app` 与中文文本键混在同一表。
8. **AI/L2/L3 边界**：英语是本地 L1 候选，不能成为 AI full-span anchor；英语插入导致 base index 变化时，旧 AI anchor 必须失效而不是重新绑定。英语不显示 AI 星标，不进入 L2 replacement slots；L1 编号/Space/Tab 规则沿用统一候选表并补充契约。
9. **可回退实施**：新增 `english_layer_enabled`，默认开启，但在旧 Swift overlay 尚未删除前只做 log-only shadow compare，不渲染、不占槽、不改变选择。Phase 3 cutover 后才开启正式渲染；删除旧路径必须在同一合并阶段完成并用 grep/编译门禁确认。

## Gap analysis table

| 参考 | 事实 | 可复用设计 | 不照搬 | Lingxi 映射 |
|---|---|---|---|---|
| qingjian | Rust `CandidateKind::English`、exact/prefix 分层、独立英文学习表、Zipf/logp | Rust 原生候选、text key、学习 scope、统一 score | GPL 代码和未经本项目审计的数据不迁移 | `EnglishIndex` + `CandidateSource::English` + Lingxi 自有资源 |
| librime | exact/predictive 分层、weight + credibility + translator quality | 匹配质量和来源降级分开 | 不引入 translator/YAML 体系 | `match_penalty` + `source_penalty` |
| rime-ice | 英文 translator 用 initial_quality 降位，但主表无真实 weight | 英语降级的产品直觉 | 无权重表不能作为频率来源 | 固定 `ENGLISH_SOURCE_PENALTY`，只作候选规则参考 |
| rime-wanxiang | 三列整数权重、独立英文 schema、Lua 学习 | 显式 frequency 字段、独立语言 scope | 英语数据 GPL/LDC 血缘，禁止迁移 | 仅学习数据形态和 schema 解耦思想 |
| Lingxi 当前 | Rust scorer/learner/FFI 已有 logp、Heat、Frame、catalog；Swift overlay 已能读 raw | 复用现有 `Scorer`、`Learner`、bundle manifest、FFI freshness | 清理 Swift 双轨，不再维护第二套排序 | 英语在 `Base/Engine/candidates/assemble` 接入 |

## Implementation plan

### Phase 0: freeze the behavior and audit the frequency source

- 新增一张表驱动候选契约，固定：
  - clean Chinese full-span exact：正式 L1 候选，使用中文分数；
  - English raw exact：正式 L1 候选，使用统一分数并加 `ENGLISH_SOURCE_PENALTY`；
  - mixed raw fallback：不视为 clean Chinese full-span；
  - Chinese partial/completion：按既有匹配惩罚；
  - English prefix/typo：不进入正式候选；
  - 同文本去重：保留最高 score，来源合并到诊断字段。
- 修正 FFI/Swift 文档对 `key_span` 的语义：它表示已消费的 raw key units；英语 exact 的 span 等于 raw token 长度。
- 从 `InputScheme` 读取现有方案集合，删除计划中的“五笔”验收。
- 审计可再分发的真实英语频率源、来源版本、许可证和 NOTICE。rime-ice/rime-wanxiang 英语数据明确排除。若频率源未通过审计，保留 category rank 作为明确标记的临时 fallback，不阻塞候选接线。
  - 2026-10-24 结论：`wordfreq` **未通过**审计（数据 CC-BY-SA-4.0、上游明确拒绝转表、包内缺 NOTICE、`sources.toml` 无 PyPI 钉死类型）。取证、阻塞点与解除条件 → [`docs/data/reports/2026-10-24-wordfreq-frequency-source-audit.md`](../../data/reports/2026-10-24-wordfreq-frequency-source-audit.md)。
- 在 v2.0 keyboard spec（`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`）增加英语候选层、L1/L2 边界、AI anchor 规则和 P50/P95/P99 验收指针。

### Phase 1: versioned resource and Rust index, read-only first

- 将英语资源升级为带版本头的 `english-resource-v2`，并完成完整过渡链：修改 `english.py`/`common.write_tsv`、`core/Makefile`、`build-input-method.sh`、`verify-navigation-bundle.sh`、policy/tests。旧 Swift parser 先增加版本 precheck；在 parser 支持 v2 前不得切换生成器。资源保留现有 bundle filename 或明确选择新 filename + 双读窗口，manifest/hash 必须同步。
- 资源只允许 ASCII key，限制 display 字符集和长度，拒绝 NUL、控制字符、双向控制、零宽字符、非 UTF-8、重复 key、未排序输入和超限文件。
- 在 `core` 新增独立 `EnglishIndex`，不复用 `.lx` 的 syllable container。加载期完成边界校验，内存中保存排序 entries/key offsets，支持 exact O(log n) 查询；正式候选路径不执行全表扫描。prefix API 只保留在测试/诊断层，不进入正式候选。
- 固定并测试上限：`MAX_ENGLISH_FILE_BYTES = 16 MiB`、`MAX_ENGLISH_ENTRIES = 250_000`、`MAX_ENGLISH_WORD_BYTES = 128`；超限返回空层并保留可诊断错误。索引常驻内存上限 32 MiB，打开 P95 ≤ 10ms。
- `LxHostConfig` 按 v4 ABI 传入可选 `english_path`，Swift 传 bundle 资源；旧 v3 host 映射 None。同步更新 size/read matrix、cbindgen header、Swift layout 和 version mismatch tests。
- 复用现有 bundle manifest/hash 校验，不增加运行时 bundle 重算或所谓 bundle 原子安装。
- 先写 Rust parser/index/bench/tests，不接候选装配；验证加载 P95、内存上限、坏资源降级和版本偏斜。

### Phase 2: Rust candidate assembly and FFI flags

- 将 `EnglishIndex` 作为 `Base` 的可选 immutable resource，`Engine` 只持有 `english_layer_enabled` 和学习视图。
- 在 `candidates/assemble` 或等价候选装配接缝新增 English layer：输入是 raw ASCII token，输出是 `Candidate` with English source metadata；不读取 display pinyin。
- 只生成 raw exact English candidate。prefix/typo 仅保留为 index API/诊断能力，不进入候选列表。
- 统一计算 `UnifiedCandidateScore`，按固定 placement tier 放入 visible page：当 exact English 存在时，至少保留一个 English visible slot，位置在 clean Chinese full-span 之后、completion/raw 之前；`app/intel/application` 的英语 exact index 必须 `< pageSize`。英语不通过 Swift gate 决定能否出现。
- 使用正式 Candidate ABI 升级表达 `isEnglish`，同时更新旧宿主拒绝、layout、header 和 unknown kind/source tests；不得复用恒 0 `_pad` 而不改契约。
- 明确 `MAX_CANDIDATES` 满表、文本去重、English resource id/低分配表示和 `key_span` 语义。
- 增加 anchor 保护：英语永不成为 AI/L3 full-span anchor；英语导致 display index 平移时旧 anchor 失效。

### Phase 3: selection and learning

- 新增 `SegmentSource::English`，定义英语 commit 的 `LastWord/context` 行为；英语选择不落成 Raw 段。
- 新增 `english.tsv` 学习文件和独立 scope。复用原子写、容量上限和 tick/Heat 机制，不改变现有中文 TSV 版本；同时接入 `clear_statistics`、学习统计和 reset diagnostics。
- 学习只产生有界 `learned_delta`，不替换静态 `base_logp`；补充英语选择、重载、旧版本目录兼容、中文数据不受影响的测试。
- 将 `CandidateSelectionPayload.english` 和 Swift `selectEnglishCandidate` 接到统一 L1 selection identity；列出所有 `match`、Space、数字、Tab、点击和 stale 路径。
- 保留英语视觉标记但不画 AI 星标；英语不进入 L2 replacement slots。同步更新 pageSize/8+2 rationale、CandidateSelectionPayload、numbering spec 和 LeadEnglishPanelTests。L1 与 L2 的编号/焦点/Tab 顺序写入测试。
- 明确大小写：资源保存 canonical display，Rust/Swift 按 raw token 的 case pattern 生成 app/App/APP 的显示与提交文本，并写入测试。
- Rust path 与 Swift path 做 log-only shadow compare，不能同时渲染或改变候选/选择；通过后在同一阶段删除 `EnglishLexicon` runtime ranking、`injectEnglishSupplements` 和独立 `CandidateSelectionTarget.english`，并用 grep/编译门禁防止双轨回归。

### Phase 4: verification, performance and cleanup

- Rust：资源解析、频率归一、exact-only gate、稳定 tie、ASCII/控制字符拒绝、版本偏斜、空/坏资源、满候选表、输入方案无关性、学习往返。
- FFI/Swift：bundle english + 下载 base 组合、flags 解码、raw/display 分离、全拼/七种现有双拼、Space/数字/Tab/点击、stale payload、未知 flags、L2 anchor 失效。
- 行为回放：`app/intel/application` exact 英语且 visible index `< pageSize`；`hove/bung` clean 中文排在英语 exact 之前；`a撇/in特拉` mixed fallback 不挡英语；英语 prefix 不显示。
- 性能 DoD：英语层启用后按键 P95 ≤ 5ms、首候选 P95 ≤ 20ms，均报告 P50/P95/P99；索引打开 P95 ≤ 10ms；文件 16 MiB、条目 250k、常驻内存 32 MiB 上限。使用 `core/crates/ffi/tests/navigation_perf.rs`、`core/crates/ffi/examples/installed_dictionary_latency.rs` 和现有 L1 P99 harness。
- 运行 `cargo fmt --all -- --check`、`cargo check --workspace`、Rust tests、Swift focused/full tests、policy、bundle verify、release build/install gate。
- 清理死代码和旧测试，确认 `EnglishLexiconProvider`、`injectEnglishSupplements`、旧 English selection target 不再有生产调用。

### Verification contract

- `app`、`intel`、`application`：只在 raw token 与资源词形 100% exact 时出现英语正式候选。
- `hove`、`bung`：clean full-span 中文候选排在英语 exact 之前；英语可见但不能抢首位。
- 英语 prefix 没有 exact 时不显示为正式候选。
- `a撇`、`in特拉`：混合 fallback 不被当成 clean Chinese coverage，不能错误隐藏 exact English。
- 全拼和 InputScheme 当前已有的各双拼方案对同一 raw ASCII token 使用相同 EnglishIndex 查询和频率；五笔不在本计划范围。
- 缺失或损坏英语资源只让英语层为空，中文 L1 和 host 创建继续工作；旧 v3 host 不传英语路径时行为与现有版本一致。
- 英语不成为 AI/L3 full-span anchor；索引平移使旧 anchor 失效。
- 旧版本学习目录不会因新增 `english.tsv` 隔离中文学习数据。

### Risks and explicit non-goals

- 真实频率源必须在 Phase 0 通过许可证和可再分发审计；否则使用明确标记的 rank fallback，不能偷偷声称真实词频。
- 不加入英语句子续写、AI 英语生成或 typo 自动纠正。
- 不扩展 `.lx` Kind 或把英语伪装成拼音词条。
- 不实现五笔输入方案。

## Review record

第一轮 gstack-autoplan CEO review 已完成。主要结论：先证明当前行为契约和收益，再把频率源作为可取消阶段；明确 exact/prefix、UI 槽位、学习不变量和方案矩阵。

工程 review 已完成。主要结论：必须显式传 `english_path`、版本化资源、flags/ABI 兼容、独立 `english.tsv`、English commit identity、AI anchor 守卫、资源边界和性能数字。

## GSTACK REVIEW REPORT

已根据 CEO 和 engineering findings 重写 Implementation plan；下一轮应只审查本版本的契约和阶段顺序。
