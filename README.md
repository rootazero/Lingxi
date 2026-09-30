# lingxi-core

灵犀（Lingxi）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼到候选词。

- 设计：`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`
- 计划：`docs/superpowers/plans/`

```bash
cargo test --workspace
cargo run -p lingxi-cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
# 以下两条需要先 make all 生成 data/out/base.lx
cargo run --release -p lingxi-cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
```

许可：MIT OR Apache-2.0。

## 组件
- `crates/`：`lingxi-format`、`lingxi-pinyin`、`lingxi-dict`、`lingxi-lm`（只读语言模型）、`lingxi-engine`、`lingxi-cli`（`lingxi query` 与 `lingxi eval`）
- `tools/lx-build`：数据生产命令行（导入、统计、打包 `.lx`）
- `tools/corpus`：语料流水线（下载、繁转简切句、留出；Python + uv）

## 开发门禁

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p lingxi-engine --target aarch64-apple-ios
```

## 数据生产
`make all` 跑通完整流水线：下载固定版本的语料与词典 → 清洗 → 词表 → 统计 → 打包 `.lx` → 校验；开发迭代用 `make all LIMIT=3000` 只取前 N 篇/段。步骤与产物细节见 `docs/data/base-lx-recipe.md`。

计划 1 交付：`.lx` 容器、全拼与小鹤双拼音节层、mmap 词库查询、前缀候选引擎、`lingxi query`。打包已迁移到计划 2 的 `tools/lx-build pack`。

计划 2 交付：数据生产流水线（`tools/corpus`、`tools/lx-build`、`Makefile`）、`seed.lx` / `base.lx` 构建配方与许可材料。整句转换与学习见后续计划。

### 真实构建数字（2026-09-20，全量语料，非 LIMIT 抽样）

| | 词条数 | 二元对数 | 体积 |
|---|---:|---:|---:|
| `seed.lx` | 55,679 | 826,493 | 6,814,344 字节（= 6.50 MiB，≤ 8MB 门禁） |
| `base.lx` | 600,000 | 5,351,778 | 54,856,656 字节（= 52.32 MiB = 54.86 MB） |

`base.lx` 在 `Makefile` 的 60 MiB（62,914,560 字节）门禁之内，记录并接受；按十进制 60MB（60,000,000 字节）口径读也在线内。剪枝对比见 `docs/eval/2026-09-20-pruning.md`：分期 3 采用 `--max-successors 256`（相对默认 512 的字节数/二元对数见上表；四个留出集字准确率相对默认提升 0.74–0.98pp），已写入 `Makefile` 的 `base` 目标。

2026-09-20 分期 3 任务 3：`vocab` 目标的 `import-rime` 加 `--primary`（主读音平局修正，见
`docs/data/reports/2026-09-20-base-primary.md`）后重建，二元对数与体积因先验重新拆分而小幅变化
（词条数不变）；`seed.lx` 不受影响。

详见 `docs/data/reports/2026-09-20-{seed,base,import-base}.md`（含耗时、`count` 峰值内存、冒烟查询与验收记录）。

## 评测
字准确率 top-1（`lingxi eval`，`--max-successors 256`）：heldout-wiki 全拼 82.62% / 小鹤 87.56%；heldout-lccc 全拼 84.84% / 小鹤 89.83%；hand-200 全拼 89.35% / 小鹤 92.09%。spec §4 的 ≥85% 门槛在 hand-200（两种方案）与 wiki 小鹤上达标；wiki 全拼差 2.38pp（spec §12：非分期 3 门禁）。

详见 `docs/eval/2026-09-20-baseline.md`（汇总 + 六份逐集报告 + `max_keys=96` 附录）与 `docs/eval/2026-09-20-pruning.md`（剪枝对比与 `--max-successors 256` 的决定）。

## 评测复现（2026-09-30）

版本化离线 `build/validate/run/scan/summarize` 与规范读音扰动入口见 [tools/experiments](tools/experiments/README.md)。当前构建 hand-200、20 条多音字、60 条长句与两方案严格学习测量见 [D 批报告](docs/eval/2026-09-30-evaluation-reproducibility.md)。历史基线保留来源；大扫描与生产常数选择待 E 批。
