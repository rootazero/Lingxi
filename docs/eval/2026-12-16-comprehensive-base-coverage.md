# 大而全词库取消 60 万词条上限（2026-12-16）

## 结论

`core/Makefile` 的 `base` 目标改为 `--max-entries 0`（`BASE_MAX_ENTRIES ?= 0`），base.lx 收录 `vocab-base.tsv` 的全部 1,724,260 个词条。8 种输入方案 × 3 个留出集共 24 格，首选与字准确率无一格下降；wr-dev 中三字目标词在词库里的覆盖从 170/271（62.7%）升到 239/271（88.2%）。base.lx 体积 53,270,152 B → 100,298,408 B（约 95.7 MiB），体积门禁从 60 MiB 改为 104 MiB（`BASE_SIZE_LIMIT` / `dictionaries.toml` `size_limit = 109051904`）。领域词库 domain.lx 保持不变，仍照常构建和下发。

## 问题

用户输入 `laohaochu`，候选为 老好处 / 劳好处 / 牢好处 / 老号出 / 老好吃，没有「捞好处」。

- `vocab-base.tsv` 收有 `捞好处 lao hao chu 536`，语料计数只有 8。
- `lx-build pack` 默认 `--max-entries 600000`。超出上限后，≥3 字词按 `ln(c_eff)` 截断（`core/tools/lx-build/src/score.rs` `prune()`），这个词被截掉。
- domain.lx 只收 ≥4 字词（`DOMAIN_MIN_CHARS = 4`），所以低频三字词在两个词库里都不存在。L1 只能把 捞 + 好处 临时拼成句子，得分 -22.11，低于 老 + 好处 的 -19.46。
- 1,724,260 个词条里，旧上限裁掉 1,124,260 个；按长度分布，三字词有 637k 个，其中大部分被裁掉。

## 候选方案

| 方案 | base.lx 体积 | wr-dev 首选 | wr-test 首选 | hand-200 首选 | hand-long-60 | hand-200 字准 |
| --- | --- | --- | --- | --- | --- | --- |
| 基线（60 万上限） | 50.8 MB | 80.67% | 78.67% | 153 | 14/32 | 93.27% |
| domain 改收 ≥3 字 | 50.8 MB + 58.4 MB domain | 92.33% | 91.83% | 158 | 16/32 | 93.97% |
| 上限 100 万 | 66.4 MB | 85.50% | 82.33% | 159 | 15/32 | 93.97% |
| ≤3 字全留 + 110 万上限 | 68.8 MB | 92.50% | 92.50% | 157 | 16/32 | 94.05% |
| **不设上限（采用）** | 95.7 MB | 92.33% | 92.83% | 160 | 16/32 | 94.28% |

以上均为全拼、base + domain 组合、默认 `lingxi eval` 参数（hand-long-60 只计 32 条可评条目），与下面门禁表的参数不同。用户在「不设上限」「≤3 字全留 + 110 万」「不设上限并停发 domain」三个方案中选了不设上限。

## 门禁（`docs/superpowers/specs/2026-11-20-candidate-quality-design.md` §3）

24 格 = 8 种方案（quanpin、xiaohe、ziranma、microsoft、sogou、abc、jiajia、ziguang）× 3 个留出集（hand-200、hand-long-60、l1-ranking-dev），参数为 `--readings assets/eval/SET.readings.json --canonical-keys --tune max_keys=96`。

| 方案 | 24 格首选合计 | 24 格字准合计 | 下降格数 |
| --- | --- | --- | --- |
| 基线 | 1776 | 17479 | — |
| 不设上限 | 1856 | 17648 | 0 |
| ≤3 字全留 + 110 万 | 1824 | 17624 | 0 |
| 不设上限（只加载 base） | 1856（基线只加载 base 为 1760） | 17648（基线 17424） | 0 |

每种方案的格子结果相同：hand-200 153→160/200，hand-long-60 24→27/60，l1-ranking-dev 45→45/48。

独立目标集用单侧配对符号检验（wr-test，与基线比）：不设上限 472→557，错变对 85 例、对变错 0 例，p = 2.58e-26。

## 评测集

- `wr-dev` / `wr-test`：各 600 条 3–4 字词，按词频（≥ p50）从外部 GPL 词表抽样，种子 20261216，用 `lingxi eval --raw-keys` 评测。因为词表是 GPL 许可，这两个集只保留在本地，不入仓库，也不进入产品或测试数据。
- 其余为仓库内的 `core/assets/eval/` 集合。

## 未改善的部分

- 模糊音集 18% → 19%，错字集 10.5% 不变，这两类不属于本次改动的范围。
- 剩余错误主要是真实歧义（他/她、工作时/工作室），以及临时拼成的句子胜过词典词（如「化妆盒」输成「化妆和」）。后一类由下一节的引擎改动处理；调大 `whole_word_bonus`（1 → 4）也能修一部分，但多一个参数，没有采用。

## 引擎：完整整词优先于临时拼句

参考 librime `script_translator.cc` 的 reliable phrase 规则（`has_exact_match_phrase` / `has_reliable_phrase`，存在覆盖全部音节的词条时不再临时造句），在候选排序最后加一步 `prefer_reliable_phrase`（`core/crates/engine/src/candidates/evidence.rs`）：

- 首位是临时拼出的句子（`CandidateKind::Sentence`），且没有已确立的选择偏好时，把覆盖范围相同、读音精确的第一个主词库或用户词库整词移到首位。句子留在候选里，顺序不变。
- 领域词库的词不参与，继续按分数与句子竞争。已有测试 `natural_primary_sentence_can_beat_a_rare_domain_word` 规定低频领域词不能压过自然句子。
- 只调整首位，不改比较器。若把「句子排在同覆盖候选之后」写进比较器，领域词会与主词库词、句子形成环，排序不再满足全序。

比较器版本（所有词都排在句子前，含领域词）与最终版本的对比，基线为上一节的不设上限词库：

| 版本 | wr-dev | wr-test | 修好 / 改坏 | 24 格门禁 |
| --- | --- | --- | --- | --- |
| 基线 | 92.33% | 92.83% | — | 首选 1856、字 17648 |
| 句子一律排在整词后 | 93.50% | 93.50% | 13 / 2（爸爸将、没有将被同读音的主词库词爸爸讲、没有讲顶替） | 不变 |
| **只调首位、仅主词库与用户词库（采用）** | 93.83% | 93.50% | 13 / 0 | 不变 |

- 修好的 13 条：化妆盒、柔软剂、居中的、出了个人、依循着、等称谓、支付日、呆看着、发行地、揍我们、这已是、停滞期、报复者。
- hand-200、hand-long-60、l1-ranking-dev、模糊音、错字五个集合的输出逐条不变。13 胜 0 负的符号检验 p ≈ 0.0002。
- 新增单元测试 `exact_word_over_every_syllable_outranks_a_higher_scored_sentence`，去掉新规则时失败、加上后通过。`sentence_leader_keeps_its_nbest_paths_first` 的第二候选改为句子（N-best 路径本来就是句子）。`invalid_whole_expression_heat_does_not_destroy_a_valid_sentence_score` 的竞争词改放领域词库，测试仍检验 NaN 学习热度不会毁掉句子分数。
- 仍未修好：`chayishi` 首选「差异时」。它本身是主词库词条，规则如实让它居首，「茶艺师」需要靠词频或上下文区分。

## L2 为什么没有补上（真实 DeepSeek 回放）

系统提示词从 `apple/macos/Sources/CloudAI/CloudCodec.swift` 的 `encodeL2` 原样抽取，请求参数与 `encodeChatBody` 的 fast 档一致（`deepseek-flash`、`temperature 0.3`、`json_object`、`reasoning_effort none`），L1 预览取旧词库前 5 个候选。

- `lao hao chu` 跑 5 次：模型每次只复述预览里的「老好处 / 老号出」，从未给出「捞好处」。复述的词被去重后没有新词可显示，面板上自然没有星标候选。
- 在 wr-test 中「旧词库失败、新词库修好」的 85 条用例上对比 5 个请求版本（每条各 1 次）：

| 版本 | 目标词不在 L1 前 5 时的命中@2（n=50） | 目标词在前 5 但不在首位时排首（n=35） | 对照组每条新增词（n=20） | 复述预览占比 | P50/P95/P99 ms |
| --- | --- | --- | --- | --- | --- |
| 现行提示词 | 30/50（60%） | 27/35 | 0.35 | 69% | 809/1091/1440 |
| + 强化「不要复述、预览可能全错」 | 29/50 | 18/35 | 0.70 | 38% | 851/1831/2201 |
| 不发 L1 预览 | 29/50 | 19/35 | 0.25 | 35% | 872/1573/2199 |
| `deepseek-v4-pro` | 27/50 | 29/35 | 0.00 | 74% | 2190/2994/3529 |
| 强化提示 + `deepseek-v4-pro` | 27/50 | 26/35 | 0.45 | 54% | 2288/3348/3775 |

- 现行提示词命中的 30 个词全部能通过逐字读音证明（`core/crates/engine/src/engine/l2.rs` `prove_l2_candidate_strict` 的单字读音条件），门禁没有误杀。
- 结论：L2 的上限是模型召回（约 60%），改提示词或换模型没有带来可测的收益，提示词不改。词表里已有的词由 L1 词库负责，取消上限后这 85 条在 L1 就是首选。
- 单次采样、`temperature 0.3`，各版本间 1–3 条的差距在噪声范围内。

## 延迟

hand-200 全拼 P50 约 316 µs、P99 约 3.0 ms，与基线（P50 270–300 µs、P99 2.4–2.9 ms）同量级。加上引擎改动后为 P50 291 µs、P99 2.78 ms。

## 复现

```sh
cd core
make base            # 只需重跑 pack 时，可从 make -n base 中取出 lx-build pack 那一步
lingxi query laohaochu --dict data/out/base.lx --limit 3   # 1. 捞好处
lingxi query shihaizhe --dict data/out/base.lx --limit 3   # 1. 施害者
lingxi query huazhuanghe --dict data/out/base.lx --domain data/out/domain.lx --limit 3   # 1. 化妆盒
```
