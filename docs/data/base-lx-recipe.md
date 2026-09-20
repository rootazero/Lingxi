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
3. `make vocab` —— rime-ice → `vocab-base.tsv`；pinyin-data + phrase-pinyin-data → `vocab-seed.tsv`
4. `make counts` —— 两遍一元最大概率切词统计
5. `make seed base keys` —— 打包与留出集按键
6. `make check` —— 体积门禁与冒烟查询

`make all` 串起 5 与 6；`make all LIMIT=3000` 只取前 3000 篇/段做流水线自检（产物不能分发）。
`data/` 下所有目录都由 `dirs` 目标（`download`/`corpus`/`vocab`/`counts`/`seed`/`base`/`keys` 的公共前置）保证存在，全新 checkout 上任何单个目标都能独立跑。

`make clean-data` 删除 `data/corpus`、`data/generated`、`data/out`（清洗结果、词表/统计中间产物与打包产物），但**保留 `data/raw`**（已下载的原始语料与词典），重新 `make all` 时不用重新下载。

## 产物
- `data/out/seed.lx`（随 App 打包，MIT AND Unicode-3.0）与 `data/out/NOTICE-seed.txt`
- `data/out/base.lx`（GPL-3.0-only，**不进 App Store 包**，宿主首启下载）与 `data/out/NOTICE-base.txt`
- `data/generated/report-{seed,base}.md`（副本入库到 `docs/data/reports/`）
- `data/corpus/heldout-{wiki,lccc}.tsv`（评测集，分期 3 用）

### 报告入库（副本进 `docs/data/reports/`，必须先脱 rime-ice 原文）

`data/generated/import-base.md` 的「## dropped samples」一节会把 `dict.yaml` 的行号与词条原文（rime-ice，GPL-3.0-only）逐条列出，这类内容**不得**进入 `docs/`（第 3 节 GPL 规则：任何测试固定件、样例、注释、文档都不得复制 rime-ice 的词条、注释或权重）。`data/` 下的生成文件本身不受影响（gitignored，不入库），但拷贝到 `docs/data/reports/` 的副本必须先去掉这一节：

```bash
mkdir -p docs/data/reports
d=$(date +%Y-%m-%d)
cp data/generated/report-seed.md docs/data/reports/$d-seed.md
cp data/generated/report-base.md docs/data/reports/$d-base.md
sed '/^## dropped samples$/,$d' data/generated/import-base.md > docs/data/reports/$d-import-base.md
printf '\n样例段已按许可规则省略，见 data/generated/import-base.md\n' >> docs/data/reports/$d-import-base.md
```

提交前额外用 `git grep` 抽查一遍三份报告与 `README.md`，确认没有其它 rime-ice 原文词条/注释/权重混入（LM 探针的后继词与我们自己语料算出的概率值不受此限制，可以保留）。

## 分发规则
- base.lx 与 NOTICE-base.txt 必须一起分发；下载页要链接本仓库（含配方与 rime-ice 的 GPL 全文）。
- 改 `sources.toml`、`Makefile` 参数或 lx-build 算法都会改变 `build_id`；报告里的 `build_id` 与 `.lx` Header 一致。

## 参数
见 spec 附录 B；Makefile 使用 lx-build 的默认值：λ 0.8、κ 1、二元最小次数 3、每前词最多 512 后继、词条上限 60 万、多音字最小计数 5、切词 2 遍、留出每集 2 万句。

**例外（2026-09-20 真实构建记录）**：`seed` 目标把 `--max-successors` 从默认 512 降到 256。原因：spec §6.5 估算 `seed.lx` 约 5MB，但该估算未考虑全量 LCCC（不加 `LIMIT`）会让仅 5.5 万词条的小词表二元对数暴涨到近 110 万对，导致 `seed.lx` 落到 8,440,672 字节，超过 8MB 硬门禁约 5 万字节。`base` 目标不受影响（`base.lx` 用全量 rime-ice 词表，二元对数相对词表规模的比例低得多），保持默认 512。降到 256 后 `seed.lx` 为 6,814,344 字节，冒烟探针（我/你/好的前若干后继）与降级前一致，未见质量回退。详见 `docs/data/reports/2026-09-20-seed.md` 「验收」一节。
