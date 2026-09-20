# base.lx / seed.lx 构建配方

本文是 spec §9.4 要求的合规包：任何人按这里的步骤能从钉死的输入复现同一个 `build_id`。

## 前置
- Rust 1.96.0（`rust-toolchain.toml`），`cargo build --release -p lx-build`
- uv ≥ 0.12，Python ≥ 3.12（uv 自动装）
- 网络：huggingface.co 与 github.com；约 2.1GB 下载
- 磁盘约 15GB，内存 16GB 以上（`count` 峰值见 report）

## 步骤
1. `make download` —— 版本全部来自 `tools/corpus/sources.toml`
2. `make corpus` —— 繁转简、切句、去重、留出 1%
3. `make vocab` —— rime-ice → `vocab-base.tsv`；pinyin-data + phrase-pinyin-data → `vocab-seed.tsv`；
   `vocab-base.tsv` 这步额外传 `--primary data/raw/pinyin-data/kMandarin_8105.txt`（份额默认
   0.8）：只对同一文本内并列最高先验的读音生效，按「音节与该位汉字主读音相同的位数」打分，唯一
   最高分者拿总质量的 0.8、其余并列读音均分剩下的 0.2，非并列读音不动，无唯一最高分则保留平局并
   计数（详见 `docs/data/reports/2026-09-20-base-primary.md`；`import-seed` 已带同一参数，不受
   本次改动影响）。
4. `make counts` —— 两遍一元最大概率切词统计
5. `make seed base keys` —— 打包与留出集按键
6. `make check` —— 体积门禁与冒烟查询

`make all` 通过依赖图跑通全部步骤（1–6，不止 5 与 6）：`seed`/`base`/`keys` 都以 `dirs counts` 起，`counts` 又以 `dirs corpus vocab` 起，`vocab`/`corpus` 又都依赖 `download`——单次 `make all` 调用里 make 只会实际执行每个 `.PHONY` 目标一次，所以下载/清洗/建词表/统计各只跑一遍，`seed base keys check` 复用同一份结果。`make all LIMIT=3000` 只取前 3000 篇/段做流水线自检（产物不能分发）。
`data/` 下所有目录都由 `dirs` 目标（`download`/`corpus`/`vocab`/`counts`/`seed`/`base`/`keys` 的公共前置）保证存在，全新 checkout 上任何单个目标都能独立跑。

`make clean-data` 删除 `data/corpus`、`data/generated`、`data/out`（清洗结果、词表/统计中间产物与打包产物），但**保留 `data/raw`**（已下载的原始语料与词典），重新 `make all` 时不用重新下载。

备忘：`corpus` 阶段的 `lingxi_corpus.clean()` 在内存里维护一份句子哈希（`hash(sentence)`）集合做全语料去重，覆盖全量 Wikipedia + LCCC 的数千万句，规模随语料线性增长；在 ≥ 16GB 内存的机器上没问题，内存明显更小的机器上可能需要先用 `LIMIT` 分批或改造成分片/磁盘态去重。

## 产物
- `data/out/seed.lx`（随 App 打包，MIT AND Unicode-3.0）与 `data/out/NOTICE-seed.txt`
- `data/out/base.lx`（GPL-3.0-only，**不进 App Store 包**，宿主首启下载）与 `data/out/NOTICE-base.txt`
- `data/generated/report-{seed,base}.md`（副本入库到 `docs/data/reports/`）
- `data/corpus/heldout-{wiki,lccc}.tsv`（评测集，分期 3 用）

两份 NOTICE 都是自包含的合规包：`lx-build pack --notice` 先写来源列表（名称/版本/许可
id），`Makefile` 的 `seed`/`base` 目标随后各追加一份 `assets/licenses/<来源>/LICENSE*`
的许可全文（seed：pinyin-data、unicode、phrase-pinyin-data、lccc；base 在此基础上加
rime-ice、wikipedia）——下载页/分发包附上 NOTICE 即附上了全部许可原文，不必再单独链接
每个上游仓库。

### 报告入库（副本进 `docs/data/reports/`）

`import-rime` 的 dropped-row 样例（`dict.yaml` 的行号与词条原文，来自 rime-ice，
GPL-3.0-only）不会写进 `--report` 生成的 markdown，而是由 `--samples` 单独落盘
（`Makefile` 的 `vocab` 目标传 `--samples $(GEN)/import-base-samples.md`）；这个样例
文件跟其余生成文件一样在 `data/` 下、被 `.gitignore` 排除，不会被提交。`--report` 产出
的 `data/generated/import-base.md` 本身不含 rime-ice 原文词条/注释/权重，可以原样拷贝：

```bash
mkdir -p docs/data/reports
d=$(date +%Y-%m-%d)
cp data/generated/report-seed.md docs/data/reports/$d-seed.md
cp data/generated/report-base.md docs/data/reports/$d-base.md
cp data/generated/import-base.md docs/data/reports/$d-import-base.md
```

提交前额外用 `git grep` 抽查一遍三份报告与 `README.md`，确认没有其它 rime-ice 原文词条/注释/权重混入（LM 探针的后继词与我们自己语料算出的概率值不受此限制，可以保留）。

## 分发规则
- base.lx 与 NOTICE-base.txt 必须一起分发；下载页要链接本仓库（含配方与 rime-ice 的 GPL 全文）。
- 改 `sources.toml` 或 `Makefile` 的打包参数会改变 `build_id`：`build_id` 只对 vocab/counts
  三个输入文件的字节与打包参数（`Options::params()`：λ、κ、min_bigram、max_successors、
  max_entries、ambiguous_min_count、量化范围、拼音表哈希）敏感，不覆盖 `--source`/
  `--attribution`/`--license` 这些只进 META 不进 hash 的字符串，也不覆盖 lx-build 本身
  的算法改动——判断一次构建用的是哪版算法要看 lx-build 的版本/提交号，不能只看
  `build_id`。报告里的 `build_id` 与 `.lx` Header 一致。

## 参数
见 spec 附录 B；Makefile 的 `seed`/`base` 两个目标都在 lx-build 默认值基础上把 `--max-successors` 硬编码为 256（见下方两条例外，原因不同）；其余参数用默认值：λ 0.8、κ 1、二元最小次数 3、词条上限 60 万、多音字最小计数 5、切词 2 遍、留出每集 2 万句。

**例外一（2026-09-20 真实构建记录，`seed`）**：`seed` 目标把 `--max-successors` 从默认 512 降到 256。原因：spec §6.5 估算 `seed.lx` 约 5MB，但该估算未考虑全量 LCCC（不加 `LIMIT`）会让仅 5.5 万词条的小词表二元对数暴涨到近 110 万对，导致 `seed.lx` 落到 8,440,672 字节，超过 8MB 硬门禁约 5 万字节。降到 256 后 `seed.lx` 为 6,814,344 字节，冒烟探针（我/你/好的前若干后继）与降级前一致，未见质量回退。详见 `docs/data/reports/2026-09-20-seed.md` 「验收」一节。

**例外二（2026-09-20 分期 3 任务 18，`base`）**：`base` 目标原先保持默认 512（当时 `base.lx` 用全量 rime-ice 词表，二元对数相对词表规模的比例低得多，`--max-successors` 不是体积瓶颈）。任务 18 在留出集上对比了 `--max-successors 256`（下称 `s256`）与 `--min-bigram 4`（下称 `b4`）两个剪枝变体：`s256` 把 `base.lx` 从 61,017,936 字节降到 54,856,656 字节（二元对数 6,378,402 → 5,351,778），四个留出集字准确率相对默认全部提升 0.74–0.98 个百分点；`b4` 体积更小（50,550,528 字节）但四个字准确率相对默认全部下降超过 0.3 个百分点。按「体积最小且四项下降 ≤ 0.3pp」的决定规则采用 `s256`，`base` 目标随后把 `--max-successors` 改用 `BASE_SUCCESSORS`（默认 256，可覆盖，例如 `make base BASE_NAME=base-s512 BASE_SUCCESSORS=512` 重建剪枝前的默认基线；不再是默认 512）。完整数字与决定过程见 `docs/eval/2026-09-20-pruning.md`；重建后的六份基线报告见 `docs/eval/2026-09-20-baseline.md`（顶部注明了新 build_id）。
