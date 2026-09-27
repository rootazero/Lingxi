# B 批：同文本用户词身份与补全可达性

- 日期：2026-09-27。
- 状态：实现分支 `fix/candidate-identity` 已完成计划任务和门禁，待整分支独立审查；尚未合入本地 `main`。
- 基线：`fd708be`；本次代码与回归：`2fc67f7`、`f5adc26`、`108bc15`、`07fe22f`。
- 设计：[同文本用户词身份](../superpowers/specs/2026-09-27-candidate-identity-design.md)；计划：[B 批实施计划](../superpowers/plans/2026-09-27-candidate-identity.md)。

## 行为与验证

两词整句与已有可见用户词的文本、规范音节和全键覆盖一致，且整句每条弧都是 `Exact` 时，候选在原位置以用户词 `Static/Word` 身份显示。候选文本只出现一次，预编辑仍读原整句路径。上屏后是一段显式点选的 `User` 学习记录，用户词得到 2 份热度，句首记 `<s> → 用户词`，末词指向用户词。词典重建后的末词 id 仍按规范键和文本重解析。

回归覆盖同字异音、纠错、模糊、简拼、半音节、Raw、部分覆盖、无可见用户词的边界。`same_text_user_word_replaces_sentence_in_place` 在修复前因候选仍为 `Owned` 失败，修复后通过。FakeLearner 端到端测试覆盖全拼 `haode`、小鹤 `hcde`、学习关闭、前词上下文和 epoch 变化；真实 Engine + FileLearner 测试覆盖建词后重选的计数与 `<s>` 转移、落盘重开、隐藏后手动再拼复活。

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
