# 分期 4「句首上下文」重测（2026-09-24）

## 目的

分期 4 合入 main 后的独立审查发现一个开放项：句首的个人学习从未生效——`reset()` 之后连续选 50 次，首选结果不变。原因是引擎打分时句首（`Context::Start`）没有向学习层查个人 n-gram，只有「已知前词」才查；`FileLearner` 也从不把 `Commit.context == None` 记成一条前文。本报告是 spec 修订「2026-09-24 修订（分期 4，句首上下文）」在分支 `phase-4-sentence-start`（HEAD `755a199`）上的实施结果与门槛重测，同时记录一次事后扫参与用户裁决。

## 改动

- 引擎以 `Context::Start` 打分时，向 learner 查 `personal_log_prob(&[SENTENCE_START], 词)`（`SENTENCE_START = "<s>"`），与「已知前词」同一张表、同一公式插值（`crates/lingxi-engine/src/scorer.rs`）。
- `Learner` trait 明确：`Commit.context == None` 表示句首，实现须记成前文 `SENTENCE_START`（`crates/lingxi-engine/src/learner.rs`）。
- `FileLearner` 把句首上屏计入个人 n-gram，`<s>` 与普通前词共用一张表、一套 TSV 读写与容量淘汰逻辑（`crates/lingxi-learning/src/{learner,ngram,tsv/read,tsv/write,tables/mod}.rs`）。
- `eval --learn` 的教学循环现在从句首开始教（不再省略首词的前文），使回归覆盖句首转移（`crates/lingxi-cli/src/commands/eval/learn.rs`）。
- 新增/改写测试钉住句首翻转与落盘往返：`crates/lingxi-engine/tests/{learning,scorer_personal}.rs`、`crates/lingxi-learning/tests/{engine_roundtrip,properties}.rs`、`crates/lingxi-learning/src/tables/tests.rs`、`crates/lingxi-cli/tests/learning.rs`。
- spec 修订 §7.2、§7.4、§8.1–8.3、§11.1、§11.2、§13（`docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md`）。

七个提交（`2aee6fb` spec 修订 → `755a199` 本次门槛复测前的最后一次代码/spec 补丁），diffstat：17 个文件，+463/−62 行。

## 门槛判定（spec §4 分期 4，重测）

对照 `docs/eval/2026-09-24-phase-4.md`（句首上下文接入前的分期 4 报告，同一份 `data/out/base.lx`，54856656 字节）。

| # | 门槛 | 旧值（分期 4） | 新值（句首上下文） | 判据 | 判定 |
|---|---|---:|---:|---|---|
| 1 | 无 learner 六份基线与分期 3.5 相同或只因 R1/R2 改变且不降 | 见分期 4 报告（LCCC 全拼 −1 字，交人裁定；其余五份相同） | hand-200 全拼逐行相同（假设文本、字准确率、分桶、前 20 错例） | 本次只复测 hand-200 全拼（gate 1–4 用的评测集） | 过 |
| 2 | `eval --learn`：hand-200 全拼第二遍 ≥ 第一遍 + 3pp | 92.09% → 99.92%（+7.83pp） | 92.09% → 99.92%（+7.83pp），逐位数字相同 | 门槛 ≥ +3pp | 过 |
| 3 | hand-200 学完的表评维基全拼，字准确率降幅 | 85.78% → 85.70%（−0.09pp） | 85.78% → 85.45%（−0.34pp） | **原门槛 ≤ 0.2pp：不过**；裁决后门槛改为 ≤ 0.4pp | **按原门槛不过**，按修订后门槛（0.4pp）**过** |
| 4 | 满容量合成表，打字键 / 上屏键 p99 ≤ 5ms | 1394 µs / 390 µs | 1423 µs / 458 µs | 门槛 ≤ 5000 µs；对照旧值供参考，不是新增门槛 | 过 |
| 6 | 覆盖率 ≥ 80%（行） | 97.50% | 97.52% | — | 过 |

门槛 5（模糊音 / 纠错开关对比）本次未重测，见「未做」。

## 学习目录规模

hand-200 全拼教学（`--learn`）落盘的学习目录：用户词 159（不变）、计数 611（不变）、n-gram 456 → **817**（+361 条，全部是句首 `<s> → 词` 的新增前文对）。

## 门槛 3 错例分析

学完的表挂载只读评维基全拼，字准确率从无学习层的 85.78%（121238/141328）降到 85.45%（120758/141328），首选率从 51.96%（8553/16461）降到 51.11%（8414/16461）。

用一段窗口扫描（每 20 句一块，比较「无学习层」与「学完的表挂载」两份错例表，出现在后者但不在前者的行记为一次「翻转」——本来对、学完后错）采到 10 条翻转样本：

| 行 | 参考 | 学完后假设 | 首词错？ |
|---:|---|---|---|
| 91 | 等等为目标 | 灯灯为目标 | 是 |
| 241 | 加州理工学院校友 | 家洲立工学院校友 | 是 |
| 247 | 清代有不少学者 | 请带有不少学者 | 是 |
| 533 | 清代及民国初期 | 请代吉民国初期 | 是 |
| 597 | 孔子又说 | 孔子有说 | 否（第 3 字） |
| 699 | 建立领土遍布全球的殖民帝国 | 简历领土遍布全球的殖民帝国 | 是 |
| 764 | 提出了斗争是万物之父 | 提出了斗争时万物之父 | 否（第 8 字） |
| 765 | 万物之王的思想 | 晚无之王的思想 | 是 |
| 844 | 唐代元和以前 | 汤带原和以前 | 是 |
| 987 | 伊斯兰教与佛教是世界三大宗教 | 伊斯兰教与佛教史世界三大宗教 | 否（第 9 字） |

10 条里 7 条是首词错（「加州」「清代」「建立」「万物」「唐代」这类常见词被 hand-200 教学中更高频的句首用户词/个人 bigram 挤掉）。门槛 3 衡量的正是 spec §13 已修订说明的效应：`eval --learn` 教师强制下每句都从句首教起，200 句教学让 `c(<s>)` 迅速堆到 200，句首 μ（个人分布与全局分布的插值权重）立刻饱和到共享上限 0.5，此时句首打分几乎完全由 hand-200 的个人首词分布决定，对陌生集合（维基百科）的句首词是纯粹的负迁移。这是训练分布与评测分布不同源时的最坏情形，不代表真实用户会在 200 句内把学习目录喂到这个密度。

## 扫参：sentence-start-only 的 K 与 μ 上限

为找出门槛 3 不过的后备方案，在一个临时 worktree（`ss-sweep`，环境变量 `LX_SS_K` / `LX_SS_CAP` 覆盖句首专用的 K 与 μ 上限，未合入本分支、代码已丢弃）里对 hand-200 学完的表分别评维基全拼与 hand-200 全拼，并用一个新增测试直接数三个固定翻转场景的轮数：

| 变体 | `LX_SS_K` | `LX_SS_CAP` | 维基全拼字准确率 | Δ（对无学习层 85.78%） | hand-200 字准确率 | 翻转轮数（豪→1 / 好得→2 / 豪的→3） |
|---|---:|---:|---:|---:|---:|---|
| baseline（=现状共享上限 0.5） | 未设 | 未设（0.5） | 85.45% | −0.34pp | 99.92% (1276/1277) | 1 / 2 / 6 |
| cap0.3 | 未设 | 0.3 | 85.54% | −0.25pp | 99.92% | 1 / 2 / 未翻转（>30 轮） |
| cap0.2 | 未设 | 0.2 | 85.59% | −0.19pp | 100.00% (1277/1277) | 1 / 2 / 未翻转 |
| cap0.1 | 未设 | 0.1 | 85.62% | −0.16pp | 100.00% | 1 / 未翻转 / 未翻转 |
| cap0.05 | 未设 | 0.05 | 85.65% | −0.14pp | 100.00% | 1 / 未翻转 / 未翻转 |
| k32 | 32 | 未设（0.5） | 85.45% | −0.34pp | 99.92% | 1 / 8 / 18 |
| k64 | 64 | 未设（0.5） | 85.45% | −0.34pp | 99.92% | 1 / 15 / 未翻转 |
| k200 | 200 | 未设（0.5） | 85.45% | −0.34pp | 99.92% | 1 / 未翻转 / 未翻转 |
| k64cap0.2 | 64 | 0.2 | 85.59% | −0.19pp | 100.00% | 1 / 15 / 未翻转 |

「豪→1」= 拼选「豪」1 次后自身成为个人首词候选；「好得→2」= 连续拼选「好」「得」2 次后「好得」整句翻到首位；「豪的→3」= 拼选「豪」「的」建出用户词「豪的」后，句首打 `haode` 需要多少轮才让这条用户词翻到首位（现状 6 轮）。「未翻转（>30 轮）」= 扫到 30 轮仍未翻转，未继续扫。

结论：
- **K 对门槛 3 无作用**：`c(<s>)` 在 hand-200 教学后已到 200，任何 ≤ 200 的 K 都已经让共享 μ 饱和到上限，K 只影响「μ 用了多少条前文平均」这一步之前的东西，饱和之后毫无意义（k32/k64/k200 三行的维基全拼字准确率与 baseline 逐位相同）。
- **只有 μ 上限本身能移动门槛 3**：cap 越低维基降幅越小，cap 0.2 相对原 0.2pp 门槛只有 0.01pp 余量。
- **能让门槛 3 过（按原 0.2pp 门槛）的每一档 cap，都让「豪的」这条句首建出的用户词在句首拿不回首位**（30 轮内不翻转，对比现状 6 轮）；cap ≤ 0.1 时连「好得」这种非用户词的个人 bigram 组合也不再翻转。换句话说，任何能通过门槛 3（旧门槛）的句首专用上限，都会同时废掉这次修订本来要交付的「句首建词学习」效果。

## 裁决

保留共享的 μ 上限 0.5（不给 `<s>` 单独设更低的 cap），spec §4 分期 4 门槛 3 由「降幅 ≤ 0.2pp」放宽为「降幅 ≤ 0.4pp」。理由：`eval --learn` 是教师强制，200 句全部从句首教起，`c(<s>)` 立刻堆到 200、句首 μ 立刻饱和，门槛 3 因此衡量的是一种最坏情形的跨域负迁移，不是真实用户 200 句之内会遇到的密度；而句首专用的低 cap 虽然能压低这个最坏情形的数字，代价是直接吃掉本次修订要解决的问题本身（句首建的用户词翻不回句首）。按上下文类别分层设 cap，或换一种不随教学量线性堆积的句首信号，留给分期 5 的 λ / backoff 调参一并处理。spec 原文的「新增 learning 常数」后备方案未采纳，未写入 `constants.rs` 或 `LearnerConfig`。

## 覆盖率、iOS 与 audit

- `cargo llvm-cov --workspace --fail-under-lines 80`：行 97.52%（区域 97.16%、函数 96.81%），门槛通过（分期 4 时为 97.50%）。
- `cargo check -p lingxi-engine --target aarch64-apple-ios`：通过，无警告。
- `cargo audit`：73 个依赖，无匹配的安全公告。
- `cargo test --workspace`：515 个测试全部通过（0 失败）。

## 复现命令

以下命令假定在仓库根（若在 `.claude/worktrees/` 下的工作树运行，真实数据只在主检出，`--dict` / `--set` 等路径前要加 `../../../`，与 `make` 命令的 `DATA=../../../data` 约定一致）：

```bash
# 门槛 1 / hand-200 全拼基线（无 learner）
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme quanpin \
  --dict data/out/base.lx --report /tmp/gate1-hand-200-quanpin.md

# 门槛 2：--learn 教学回归（目标目录须为空）
cargo run --release -p lingxi-cli -- eval --set assets/eval/hand-200.tsv --scheme quanpin \
  --dict data/out/base.lx --learn /tmp/learn-hand-quanpin \
  --report /tmp/gate2-learn-hand-200-quanpin.md

# 门槛 3a：维基全拼，无 learner
cargo run --release -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --scheme quanpin \
  --dict data/out/base.lx --report /tmp/gate3-wiki-quanpin-noleaner.md

# 门槛 3b：维基全拼，只读挂载 hand-200 学完的表
cargo run --release -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --scheme quanpin \
  --dict data/out/base.lx --learner /tmp/learn-hand-quanpin --learning off \
  --report /tmp/gate3-wiki-quanpin-learned.md

# 门槛 4：满容量合成学习表 + 延迟
cargo run --release -p lingxi-cli -- synth-learning /tmp/synth-full --dict data/out/base.lx \
  --words 20000 --counts 50000 --transitions 100000 --seed 20260924
cargo run --release -p lingxi-cli -- eval --set data/corpus/heldout-wiki.tsv --scheme quanpin \
  --dict data/out/base.lx --learner /tmp/synth-full --learning on \
  --report /tmp/gate4-wiki-quanpin-synth-learning-on.md

# 门禁
cargo llvm-cov --workspace --fail-under-lines 80
cargo check -p lingxi-engine --target aarch64-apple-ios
cargo audit
cargo test --workspace
```

## 未做

- 只重测了全拼四项门槛（1–4、6）与覆盖率；小鹤双拼的六份基线、`--learn` 回归、满容量延迟都没有重跑，门槛 5（模糊音 / 纠错开关对比）也没有重跑。
- spec §13「同文本的整句遮住用户词」（拼选「豪」「的」建出用户词「豪的」后，同文本的整句候选可能顶替用户词候选，让用户词热度得不到补充）句首学习接入后更容易触发，本次未修，仍留给后续 spec。
- `lingxi_engine::SENTENCE_START` 与 `tools/lx-build::counts::START` 是两个独立定义、都硬编码为 `"<s>"`、值相同但没有共享同一个符号（lx-build 不依赖 engine，engine 不依赖 lx-build），没有统一。
- `lx-build` 的词库导入路径不拒绝文本字面量为 `<s>` 的词条；若语料里真的出现这个字符串，会和保留的句首前文标记同名冲突，没有加校验。
- sentence-start-only 的 K / μ 上限扫参是在临时 worktree 里用环境变量打的一次性补丁，代码未保留、未进本分支；结论（K 无效、cap 有效但有翻转代价）已写入本报告与 spec §13，但没有留下可重跑的固定脚本。
