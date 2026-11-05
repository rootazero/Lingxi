# 参数矩阵打包冒烟验证

> 2026-11-05 修订：本文件仅记录合成小词表的打包成功与词条保留情况，
> 不再作为候选排名、真实输入准确率、最优参数或性能分位数的证据。
> 原稿中的 `kappa=1.5 / ambiguous_min_count=20` 推荐已撤回；本次不修改生产默认参数。

## 目的与范围

验证 `lx-build import-tsv → count → pack` 在 12 组显式参数下可以运行，
产物可由 `format::Container` 和 `dict::Dictionary` 读取，且保留所有 40 个目标词条。

测试文件保留原路径，避免改变已有的手动运行入口：

`core/tools/lx-build/tests/benchmark_frequency_params.rs`

参数矩阵：

- `kappa`：0.8、1.0、1.2、1.5。
- `ambiguous_min_count`：5、10、20。
- 4 × 3 = 12 组；每组必须满足 `retained_words == 40`，不能只断言“至少运行了一组”。

## 合成固定件与指标含义

- 主冒烟固定件：40 个常用单字目标词条，加 20 个干扰项，共 60 条。
- 语料：每个目标单字独立重复 50 次。
- 读音仅为合法的合成输入：除“中”为 `zhong`、“地”为 `di` 外，其余目标单字均用 `a`。
  这不是正确的汉字读音标注，不能用于输入法候选准确率评测。
- 所有条目 `flags=0`；没有覆盖 `FLAG_AMBIGUOUS` 过滤分支。
  在这里枚举 `ambiguous_min_count` 仅验证这些参数值可以参与打包，不验证歧义词过滤效果。
- “保留数”遍历整个产物词库并按文本计数；它不读取语言模型候选分数，
  不把词条 ID 或存储顺序当作输入法排名。

原稿的前 100 条“命中率”统计在仅有 60 条的词库上不能证明候选排名，现已移除截断。
即使 12 组均为 40/40，也只能证明本固定件下目标词条被保留，不能比较参数优劣。

## 本次显式运行结果

验证日期：2026-11-05；平台：macOS；源码基线：`b0ebe537` 加本次新增测试。
下面记录一次手动矩阵运行的实际观察值，不是重复采样或性能验收。

| kappa | ambiguous_min_count | 保留词条 | pack 子进程单次耗时（ms） | 产物字节数 |
| --- | --- | --- | --- | --- |
| 0.8 | 5 | 40/40 | 3 | 3640 |
| 0.8 | 10 | 40/40 | 2 | 3640 |
| 0.8 | 20 | 40/40 | 3 | 3640 |
| 1.0 | 5 | 40/40 | 2 | 3640 |
| 1.0 | 10 | 40/40 | 2 | 3640 |
| 1.0 | 20 | 40/40 | 2 | 3640 |
| 1.2 | 5 | 40/40 | 3 | 3640 |
| 1.2 | 10 | 40/40 | 3 | 3640 |
| 1.2 | 20 | 40/40 | 3 | 3640 |
| 1.5 | 5 | 40/40 | 3 | 3640 |
| 1.5 | 10 | 40/40 | 2 | 3640 |
| 1.5 | 20 | 40/40 | 3 | 3640 |

耗时通过 `Instant` 包围 `pack` 子进程调用，包含进程启动和打包开销；
不包含前置 `count`，也不是按键延迟或推理延迟。毫秒取整和单次运行的噪声不能用来选参。
本次没有计算或宣称 P50、P95、P99，也没有增加耗时阈值断言。

## 自动回归覆盖

以下两项默认运行，不需要 `--ignored`：

1. `coverage_includes_entries_after_the_first_hundred`：在主固定件上再添加 120 个合成条目，
   得到 180 条产物；最后一条也必须被统计，缺失词条的统计结果必须为 0。
2. `coverage_rejects_invalid_dictionary`：无效 `.lx` 必须显式失败，不能静默返回 0 并冒充正常统计。

两个用例已先在旧实现上观察到失败，再在修正后通过：旧统计漏掉第 100 条之后的词条，
且会吞掉容器加载错误。手动矩阵测试仍为 `#[ignore]`，原因是它只用于显式观察合成参数矩阵。

## 复现命令

从仓库根目录运行。所有 Cargo 命令仍使用项目共同排他锁和内存 guard；
需预先具备项目规定的 `/tmp/lingxi-cargo-guard.sh`，不得绕过其内存检查。

```bash
# 默认回归：2 passed，矩阵测试默认 ignored。
flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo test -p lx-build --test benchmark_frequency_params --locked

# 显式运行 12 组参数；1 个测试内逐组断言词条全部保留。
flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo test -p lx-build --test benchmark_frequency_params --locked -- --ignored --nocapture

flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo fmt --all --check
flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh \
  cargo clippy --all-targets --all-features --locked -- -D warnings
flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh cargo test --workspace --locked
```

## 本次验证结果与未验证范围

- 格式检查通过。
- 全 workspace Clippy 通过，警告视为错误。
- 显式参数矩阵：1 passed，12 组全部保留 40/40 目标词条。
- workspace 默认测试：2013 passed，0 failed，4 ignored；其中 1 项是本文件的手动矩阵。

未验证：真实大词库、真实汉字读音、输入法前 N 候选准确率、歧义词过滤质量、
参数最优性、性能分位数、真实打字体验及覆盖率。不能根据本记录调整生产默认参数。
