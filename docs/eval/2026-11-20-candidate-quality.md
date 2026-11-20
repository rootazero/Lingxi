# 候选质量基线 · 2026-11-20

## 评测身份

- 构建自 `7f9cd947`，`cargo build --release -p cli -p lx-build`，Mac15,10、arm64、macOS 27.2.1 (26B131)。`lingxi` SHA-256 `281a37f06590c26860942c93d55977222b370b77a0e6fb692f36284b79d697a2`，`lx-build` SHA-256 `a0389eb947603fa70c6045259b3fd2890ba0bcf10df2f9beed8b1e5c5692bfe1`。
- `base.lx` 和 `domain.lx` 的实际字节分别为 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` 和 `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0`，与本地安装版 `2026.11.17.1` 的 `manifest.json` 条目一致。该发布清单未包含辅助表。试验使用空学习状态、默认 48 键上限、同一基础 LM，扩展评测只增挂 `domain.lx`。
- 原创短句、长句与开发集输入来自本提交祖先中 `core/assets/eval/` 下的 `hand-200.tsv`、`hand-long-60.tsv`、`l1-ranking-dev.tsv` 及同名 `.readings.json`。前两者保留既有验收角色，后者仅用于开发。短句的读音大部分从旧双列唯一恢复，长句有原人工标注。资源发布清单能验证字节身份，训练数据排除关系与独立文档分组仍缺证据。等价双拼布局只作为独立回放结果报告。
- 当批 JSON、命令脚本及生成记录在本机 `/tmp/lingxi-candidate-eval.g226bF/`。使用既有 `lx-build keys` 对三个原创集合分别生成了 200、60、48 行，丢弃均为 0。`hand-200`、`hand-long-60`、`l1-ranking-dev` 的生成记录 SHA-256 依次为 `29e0a40d37abf61b421c9089457bfe0cfaa5e9ab034233ece185e25636ce8eee`、`2bbd80520895c8071f5ede3a6a124c767e97c04505fb321a47f19006404b79d4`、`f20cc7ee109efaeed967b2c253d25a67d9298cc85cf9570a2ab7105a95ca01e7`。生成使用的本地 `vocab-base.tsv` 和 `counts/base/unigram.tsv` SHA-256 分别为 `a7953e91ba9369ee32da88452ddb665ee31ba51e9276c7281946e6dc2c00ff12`、`ca18cfd409f7cab8b207e13ad8ff0b1bd93ef2d70436f913f0037a209a18c8cd`。该记录验证编码，训练排除仍待验证。

## 原创样本基线

箭头表示基础词库 → 基础加扩展。Top‑K 以候选帧中覆盖完整输入的参考文本位置计数，包括前面占位的部分候选。字符准确率按字符位置对齐。

| 样本 | 布局 | 评分行 / 跳过 | Top‑1 次数 | 字符命中 / 参考字符 | 逐行改善 / 退步 | Top‑3 / 5 / 10 次数 |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| `hand-200` | 全拼 | 200 / 0 | 152 → 153 | 1186 → 1191 / 1277 | 2 / 1 | 178/180/180 → 180/181/181 |
| `hand-200` | 七种双拼各自 | 200 / 0 | 152 → 153 | 1186 → 1191 / 1277 | 2 / 1 | 179/181/181 → 181/182/182 |
| `hand-long-60` | 全拼 | 32 / 28 | 13 → 14 | 352 → 354 / 390 | 1 / 0 | 21/22/22 → 22/23/23 |
| `hand-long-60` | 七种双拼各自 | 60 / 0 | 23 → 25 | 816 → 820 / 902 | 2 / 0 | 33/35/35 → 35/37/37 |
| `l1-ranking-dev` | 八种布局各自 | 48 / 0 | 45 → 45 | 176 → 176 / 180 | 0 / 0 | 48/48/48 → 48/48/48 |
| `spelling-dev` | 全拼实际扰动键 | 24 / 0 | 1 → 1 | 17 → 17 / 72 | 0 / 0 | 3/3/5 → 2/3/5 |

- 长句八布局共享的 32 行中，全拼与七种双拼分别得到相同的 13 → 14。双拼全量的 23 → 25 使用 60 行分母。`spelling-dev` 覆盖简称、尾键不全等实际扰动，按现有清单只使用全拼扰动列。
- `hand-200` 的第 22、53 行分别从“我们在老迪房间”“你做及号线”回到参考“我们在老地方见”“你坐几号线”。`query --explain` 显示加载扩展时选中“我们在 + 老地方见”和“你 + 坐几号线”。第 21 行由“你吃饭了吗”变为“你吃饭了嘛”，其获胜路径使用扩展表独有的 `chi fan le ma → 吃饭了嘛`，总分 −18.38，参考路径为 −18.64。长句改善样本使用“放回原处”一弧。
- `l1-ranking-dev` 的三条首选错例“公元 / 公园”“回忆 / 会议”“主意 / 注意”在实际基础词库中均有对应读音和词条。基础加扩展时，目标的候选帧排名依次为 2、2、3。探索性地将 `span_candidates` 从 6 改成 12 后，全拼和小鹤的目标排名、Top‑1 和字符准确率均一致。三例的后续排查点在已有候选的排序。
- 三个原创全键集合中，七种双拼的聚合命中一致。全拼的候选位置有差异，长句还有键数资格差异。评测通过同一规范读音和内置键表回放，评分共用引擎。

### Wiki / LCCC 历史文件探索样本

每份历史 TSV 按原顺序取前 512 个数据行。Wiki SHA-256 为 `971e93d7b49d09496840cb3643d32fd9e924b4daff640e3d4f2a69cd7ea31621`，LCCC 为 `e31f7d4396ebcf3fd77b297e338ab75404ecee41ebfc994e534f3cbc795262ee`。使用历史文件的全拼、小鹤键列和 `--limit 512`。缺少可信的跨布局规范读音、源文档分组及与资源发布构建直接相连的训练记录。

按参考文本精确去重，两份历史 TSV 的全部文本都出现于本地同名留出文件。将 TSV 第一列与 `core/data/corpus/wiki.txt` 和 `core/data/corpus/lccc.txt` 的原始文本逐行求交集，Wiki 有 896/19,895 个不同参考出现在任一训练输入中，其中同源 823 个。LCCC 有 1,663/19,857 个，其中同源 1,656 个。本次抽样的 511 个不同参考中分别有 29 个和 50 个重合。训练输入 SHA-256 依次为 `ee8f23ee096d9949efdc55d9f119fa56ae79fa48b4c950b361764a3fa4c00339`、`dfbbb444189d5c23bd69d15d92f49d5ad961058830952d8f9a9d6f3cc5abe3cf`。这些是本地训练输入与历史 TSV 的核对结果，发布词库构建仍缺输入身份记录。

| 样本 | 布局 | 评分 / 跳过 | Top‑1 | 字符命中 / 参考字符 | 逐行改善 / 退步 |
| --- | --- | ---: | ---: | ---: | ---: |
| Wiki | 全拼 | 398 / 114 | 251 → 273 | 3187 → 3245 / 3514 | 22 / 0 |
| Wiki | 小鹤 | 486 / 26 | 299 → 324 | 4741 → 4808 / 5172 | 27 / 2 |
| LCCC | 全拼 | 475 / 37 | 301 → 306 | 3245 → 3255 / 3553 | 9 / 4 |
| LCCC | 小鹤 | 504 / 8 | 313 → 318 | 3760 → 3770 / 4100 | 9 / 4 |

### 辅助段机制

以原创的三行表测试发布词库。表中有 `星 → ns`、`醒 → ss`、`醒 → qn`。试验输入分别给同一参考 `醒` 使用 `q`、`z` 和无代码控制。全拼实际输入 `xing`，微软双拼实际输入 `x;`，随后发出另一次分号及对应代码。

四份报告（两个布局 × 两种词库组合）均得到首选 `型`，辅助前目标第 9，`q` 后第 1，`z` 为空，尝试分母 2、可选 1、无代码控制 1。该表用于检验真实按键连线和指标。发布级辅助码覆盖率、缺码派生规则质量以及已被剪枝的真实词条召回仍缺标注语料。

原创引擎夹具进一步区分了整句格网和最终候选列表。六个基础同音词填满 `Lexicon::lookup` 的预算后，扩展词“猩”未进入格网，但精确前缀分支仍把它加入候选列表。预算从 6 增至 7 时，`Engine::explain` 的获胜路径从“星”切换到“猩”，可见候选顺序保持一致。两种预算下都可用 `;hs` 选择“猩”。微软、搜狗、紫光的分号碰撞测试覆盖了双拼成对输入后再次按分号才启动辅助段的行为。

### 延迟

CLI 记录 `Engine::handle` 的普通键、辅助触发与代码键、空格的 `samples/p50_us/p95_us/p99_us`。完整候选列表在另一个冷引擎中重放。`hand-200` 全拼普通键 P50/P95/P99 为 1491/3607/4326 → 1690/3972/4789 µs，空格为 245/1353/2445 → 266/1518/2512 µs。小鹤普通键为 357/893/1647 → 426/978/1740 µs，空格为 90/277/394 → 97/284/413 µs。记录是单机单轮 CLI 延迟，缺少原生第一候选可见时刻与交替重复测量。

## 复跑

在 `core/` 构建发布 CLI 和词库工具。对每个套件与布局分别执行命令，访问已有 `.lx` 资源。第一轮只给 `--dict`，第二轮附加 `--domain`。文件路径通过绝对路径传入。

```sh
../apple/Scripts/cargo-guarded.sh cargo build --release -p cli -p lx-build
# LAYOUT: quanpin xiaohe ziranma microsoft sogou abc jiajia ziguang
target/release/lingxi eval --dict "$BASE" --set "$TSV" --readings "$READINGS" \
  --canonical-keys --scheme "$LAYOUT" --report-json "$OUT" --candidate-diagnostics
awk -F '\t' '!/^#/ && NF { print $1 }' "$TSV" > "$REFERENCE_TXT"
target/release/lx-build keys --input "$REFERENCE_TXT" --vocab "$VOCAB" \
  --unigram "$COUNTS" --readings "$READINGS" --out "$GENERATED" \
  --generation-record "$GENERATION_RECORD"
printf '星\tns\n醒\tss\n醒\tqn\n' > "$AUX_TABLE"
printf '醒\txing\tq\n醒\txing\tz\n醒\txing\n' > "$AUX_RAW"
target/release/lingxi eval --dict "$BASE" --set "$AUX_RAW" --raw-keys \
  --aux-table "$AUX_TABLE" --report-json "$AUX_OUT" --candidate-diagnostics
```

配对用 `python -m corpus.candidate_quality BASELINE_JSON CANDIDATE_JSON MANIFEST --seed SEED`，从 `core/tools/corpus/` 运行。清单记录 `source_set_id`、`set_sha256` 及 `rows` 数组，每行含 `data_row`、`cluster_id`、`bucket` 及可选 `auxiliary_code`。每次对同一套件与布局配对。用 `--metric auxiliary` 计算辅助可选率，缺资源与未激活从试验分母剔除。统计输出同时给逐行配对计数和按文档或对话分组的区间与单侧检验。此轮资源比较只有探索性计数，未对没有独立分组来源的集合套用推断。

## 发布判定

原创数据的 3 个短句变更和 1 个共享长句变更支持继续排查，数量达不到已批准的 10 个配对差值非零的独立分组门槛。默认搜索预算、扩展召回、辅助过滤和导入规则维持现有配置。未替换生产路径，因此没有待删除的生产实现。后续若要发布默认优化，需先获得可冻结的独立来源分组及真实辅助码参考，并完成原生处理及可见延迟验证。
