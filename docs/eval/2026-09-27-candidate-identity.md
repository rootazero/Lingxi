# B 批：同文本用户词身份与补全可达性

- 日期：2026-09-27。
- 状态：实现分支 `fix/candidate-identity` 已完成计划任务、独立审查修补和门禁；待合入本地 `main`。
- 基线：`fd708be`；本次代码与回归：`2fc67f7`、`f5adc26`、`108bc15`、`07fe22f`。
- 设计：[同文本用户词身份](../superpowers/specs/2026-09-27-candidate-identity-design.md)；计划：[B 批实施计划](../superpowers/plans/2026-09-27-candidate-identity.md)。

## 行为与验证

两词整句与已有可见用户词的文本、规范音节和全键覆盖一致，且整句每条弧都是 `Exact` 时，候选在原位置以用户词 `Static/Word` 身份显示。候选文本只出现一次，预编辑仍读原整句路径。上屏后是一段显式点选的 `User` 学习记录，用户词得到 2 份热度，句首记 `<s> → 用户词`，末词指向用户词。词典重建后的末词 id 仍按规范键和文本重解析。

回归覆盖同字异音、纠错、模糊、简拼、半音节、Raw、部分覆盖、无可见用户词的边界。`same_text_user_word_replaces_sentence_in_place` 在修复前因候选仍为 `Owned` 失败，修复后通过。FakeLearner 端到端测试覆盖全拼 `haode`、小鹤 `hcde`、学习关闭、前词上下文和 epoch 变化；真实 Engine + FileLearner 测试分别用全拼 `haode` 和小鹤 `hcde` 建词，覆盖重选后的计数与 `<s>` 转移、落盘重开。隐藏后手动再拼复活另有真实学习回归。

## 独立审查与按键耗时

整分支独立审查没有发现生产逻辑错误，提出两项 Important 验收缺口：真实 FileLearner 测试未走小鹤建词与重开；§4 所要求的实际按键耗时未测。前者已补双方案回归，后者按下述同机对照完成。审查未覆盖完整语料、满容量性能和扫参，这些仍在后续批次。

用 `fd708be` 和本分支的 release CLI，顺序交替运行三轮。输入为 `assets/eval/hand-200.tsv`（SHA-256 `eaa747de…4190c3438`），词库为上述 `base.lx`；学习组只读挂载 `data/plan4/learn-hand`（`words.tsv` 共 159 条可见词，SHA-256 `e53e3e7a…a49810b`）。每轮每组都跑 200 句；全拼 3779 键，小鹤 2554 键。表内为三轮结果的中位数，单位 µs：

| 方案 | 学习表 | 基线 p50 / p99 | 本分支 p50 / p99 |
|---|---|---:|---:|
| 全拼 | 无 | 335 / 897 | 335 / 853 |
| 全拼 | 可见用户词 | 357 / 910 | 353 / 907 |
| 小鹤 | 无 | 64 / 159 | 64 / 149 |
| 小鹤 | 可见用户词 | 69 / 165 | 69 / 161 |

复现命令（将 `<binary>` 分别替换为基线与本分支的 `target/release/lingxi`，每组重复三次）：

```sh
<binary> eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --scheme quanpin
<binary> eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --scheme quanpin --learner data/plan4/learn-hand --learning off
<binary> eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --scheme xiaohe
<binary> eval --set assets/eval/hand-200.tsv --dict data/out/base.lx --scheme xiaohe --learner data/plan4/learn-hand --learning off
```

两版在无学习表时全拼与小鹤均为 149/200 首选正确；挂载学习表时均为 199/200。该对照只判断 B 批没有在此按键集出现明显延迟回退，不替代满容量、不同机器或更多语料的门槛验收。

## 真实词库补全

当前工作树不包含被 git 忽略的真实词库，CLI 使用主检出的 `/Volumes/TBU/Workspace/Lingxi/lingxi-core/data/out/base.lx`，SHA-256 为 `e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b`。在代码提交 `07fe22f` 下执行：

```sh
cargo run --quiet -p lingxi-cli -- query zhonghuarenmin --scheme quanpin --dict /Volumes/TBU/Workspace/Lingxi/lingxi-core/data/out/base.lx --limit 10
cargo run --quiet -p lingxi-cli -- query vshxrfmb --scheme xiaohe --dict /Volumes/TBU/Workspace/Lingxi/lingxi-core/data/out/base.lx --limit 10
```

两种方案的“中华人民共和国”均在第 4 位，覆盖全部输入键（全拼 14 键、小鹤 8 键）。旧报告的第 523 位是 R2 合并补全之前的排序结果，不代表当前代码。B 批没有改变补全归并键或增加保底名额。

## 门禁

| 检查 | 结果 |
|---|---|
| `cargo fmt --all --check`、`git diff --check` | 通过 |
| `cargo clippy --all-targets --all-features -- -D warnings` | 通过 |
| `cargo test --workspace` | 554 项通过，0 失败 |
| `cargo llvm-cov --workspace --fail-under-lines 80` | 行覆盖率 97.48%（12,333 行，311 行未覆盖）；区域 96.81% |
| `cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios` | 通过 |
| `cargo audit` | 1,271 条公告，扫描 73 个依赖；未报告漏洞 |
| `uv run --directory tools/corpus pytest -q` | 13 项通过 |

本批未重建 `base.lx`，未重测六份语料、满容量延迟与内存、参数网格、小鹤完整门槛、140 条错例与 hand-200 分桶；这些仍按 C–E 批路线完成。真实词库文件保留在主检出，未清理数据或修改历史报告。未推送远端，未创建 PR。
