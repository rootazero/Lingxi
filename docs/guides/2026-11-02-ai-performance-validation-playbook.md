# AI recognition and performance validation playbook

本文档总结 2026-11-02 灵犀「通用完整表达学习」任务中验证 AI 识别、历史学习和输入性能的可复用方法。它服务于下一次 AI 性能优化和质量回归，记录测试口径、隔离要求、常见失败原因和证据路径。

## 先区分四种证据

一次测试不能同时证明所有事情。每次报告都要明确证据属于哪一层：

1. **模型质量**：真实配置、真实授权链路、冻结语料、固定 provider/model/生成参数下的对比结果。
2. **合成集成回放**：验证解码、proof、候选选择、学习和重启召回的连接是否正确。合成 provider 可以故意产生错误语义结果，因此不能用它代替模型质量。
3. **运行时性能**：验证输入路径、候选可见时间、L2 应用时间、学习维护和资源消耗。它通常使用 offscreen production component，不等同于前台 IMK 或网络延迟。
4. **发布门禁**：Rust、Swift、FFI header、bundle、签名、资源、shell gate 和 corpus policy。发布门禁通过也不等于模型质量通过。

报告中不要把某一层的通过写成整个功能已经通过。例如，合成回放可以 100% 召回，而真实 provider 的某个类别仍可能低于门槛；模型质量可以通过，而 app-only 仍可能无法构建。

## 冻结基线和实验边界

开始测试前先记录：

- 基线 commit、候选 commit、Rust archive SHA256、prompt/codec 源文件 hash。
- provider、model、temperature、max tokens、候选槽位数和其他 generation parameters。
- 语料版本、正例类别、held-out 划分、负面场景数量和重复次数。
- 当前测试使用的 dictionary/resource hash。

本次通用表达评估使用 160 个正例、8 个类别、80 个 held-out case、40 个负面场景；每个 revision 运行 3 次，每次 6 个阶段，共 3,600 条记录。基线和候选必须使用相同语料、相同参数和同一评分规则。优化过程中不能读取 held-out 结果后改 prompt、改阈值或改 corpus。

原始用户例子只能作为独立回归探针，不能直接加入 acceptance corpus，也不能针对它们写特判。首次识别结果有模型随机性；应同时报告命中次数、是否被选中、是否被学习和重启后是否召回。

## 质量测试的正确隔离方式

真实 provider 测试必须经过现有 production loader、privacy gate、consent gate 和 secure-input gate。不要从工具中读取 key，不要复制用户历史，不要伪造 consent，也不要直接发 ad-hoc 请求。

每个 case 都要隔离运行状态。可以为每个 case 建立独立 home，也可以像本次驱动一样复用一次运行的临时 home，但在每个 case 激活前排空写入队列并重置 synthetic history：

- `CFFIXED_USER_HOME` 指向 `/tmp/lingxi-task9/` 下本次测试专用目录；这是当前驱动校验的路径前缀。目录应是真实隔离目录，不能指向用户数据目录的 symlink。
- 真实 provider 测试只通过配置文件 symlink 让 production loader 读取已有配置，测试代码不得写回；symlink 本身不是只读保护，必须记录运行前后配置 metadata 并保持 loader 的只读使用方式。
- 每个 case 激活 harness 前，清空该临时 home 中属于本次测试的 synthetic history。
- 等待 `UserHistoryPersistence.withFileQueueForTesting` 完成后再删除测试历史文件。
- 测试结束后确认真实配置文件的 metadata unchanged，并确认没有读入真实用户历史。
- 如果 macOS secure input 阻止测试，记录为 gate denial；让用户解除 secure input 后重新运行。不能绕过这个 gate。

一次早期实际质量运行把 200 多条 synthetic history 留在共享 home，导致后续 case 互相污染。那批结果必须作废，不能通过重新评分挽救。历史隔离是测试正确性的一部分，不是清理细节。

## 评分 schema 必须版本化

当前记录包含：

- L2 候选 `candidate_texts`。
- 同时可见的 L1 + L2 `visible_candidate_texts`。
- 六个阶段的完整记录、reject reason、case、stage、repetition identity。

`current-v2` 必须严格要求 `visible_candidate_texts`。旧 JSONL 没有这个字段时，使用显式的：

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
  /path/quality-final.jsonl \
  --baseline /path/quality-baseline.jsonl \
  --record-schema legacy-v1 \
  --output /path/legacy-score.json
```

legacy 模式必须把 visible-target recall 标记为 unavailable，不能从旧 L2 数据伪造 L1 可见候选。历史结果要写入新的输出路径，避免把旧文件覆盖成新 schema。新 v2 运行和旧 v1 运行的指标要在报告中分开标识。

评分至少要分开：

- target 是否在 L2 前两槽。
- target 是否出现在完整可见候选集合。
- code-enforceable negative rate。
- semantic/model negative rate。
- learned/reloaded roundtrip。
- 缺少记录、拒绝原因和未尝试选择的数量。

正例中的合法替代候选不能因为不等于 accepted text 就被当作违规。负面场景必须根据声明的禁止行为评分；同时保留 aggregate forbidden behavior gate，避免把“评分更准确”误解为“放宽安全门禁”。

## 合成回放的用途和限制

合成回放应该覆盖完整链路：

```text
proposal → decoded → proved → published → learned → reloaded
```

每个阶段都要写入完整 case/stage/repetition identity。缺少任何 required cell 都必须让 evaluator 失败关闭。每个 reject 都应该有原因，例如：

- decoder rejected or returned no word
- local reading proof rejected
- overlay and visible L1 empty
- selection not attempted
- reopen produced no personal expression

选择逻辑不能无条件选 slot 0，尤其不能为负面场景强行选择。应先确认候选真实可见、属于允许的 accepted text，再执行学习和 reopen 召回。L1 可见文本和 L2 overlay 必须分别记录，否则 L1 先于 L2 时会把“可见召回”误报成“两槽 L2 召回”。

本次最终合成回放达到 3,600 条完整记录、L2 两槽 98.75%、visible recall 100%，但故意注入的语义错误候选使合成模型质量评分失败。这是正确结果：它证明集成流程和安全评分在工作，不能被报告成真实模型质量通过。

## 实际发现的通用产品问题

### 完整表达被误判为 correction

如果 provider 返回的汉字和用户输入不同，但 canonical pinyin 完全一致，先经过既有 normalizer 重新计算 reading；canonical reading 相同才允许标记为 exact。只有 reading 改变时才进入 correction，并继续使用原有 proof、type、confidence 和 span 校验。

需要覆盖：

- 汉字不同但读音完全相同。
- 读音改变的真实 correction。
- missing、malformed、partial、类型错误和 confidence 错误。

### 个人表达头部覆盖不完整时抑制 L2

个人表达候选如果只覆盖输入前缀，剩余 keys 会被转成 Raw；之后 `l2_request_pinyin` 可能返回 None，导致本次 frame 根本没有 L2 请求。个人表达边界只有在 `entry.span == keys.len()` 时才应替换完整输入边界；部分覆盖应保留正常 L2 路径。

这是最终审查保留的非阻塞 Minor，**本次没有实现上述 full-span guard**。下次应先用回归用例复现，再决定修复；不能把本节的建议当成当前产品已经具备的行为。这个状态会让测试出现“没有 L2 sample”，也可能把一次未请求误报为 provider 失败。

另一个待补测项是缩写查询宽度：按长度与首音节范围查询的索引集合在极端情况下可能遍历大量个人表达，最多接近 4,096 条。精确查询的四项上限不等于缩写路径也有相同上限。下次应构造同长度、大首音节范围的对抗数据测量，不能只凭既有 full-homophone profile 宣称覆盖了该路径。

### 罕见汉字 proof 的复杂度

最初按每个字符扫描 base/domain 词库，16 字 rare mismatch 的 P95 超过 9 ms。可复用的优化原则是：

- 保留 `exact_path_exists` 和 whole-word fast path。
- 对声明的 syllable 先做一次有界查找。
- 相同 mismatched character 只处理一次。
- 第一个已声明 reading 的命中即可结束该字符检查。
- 保留 all-known mismatch reject 和 unknown-character OOV allow 语义。
- 不引入持久 cache、全新 index、后台线程或输入路径 I/O。

本次优化后，官方完整词库下 16 个 distinct rare mismatch 的 P95 从 9.632 ms 降到 0.886 ms；普通匹配约 0.056 ms。优化前后必须用同一套 known-word、known-mismatch、unknown-Han 和 OOV regression 验证语义不变。

## 输入性能测试口径

固定使用五个场景：

- empty
- 4,096 personal expressions
- full homophone bucket
- continuous commits
- maintenance

每个场景使用 100 次 warmup 和 1,000 次 measured samples。应记录：

- provider request 数量、missing request 数量、rejected lifecycle event 数量。
- key handling、first visible candidate、L2 apply、maintenance 的 P50/P95/P99。
- 每场景独立 fresh process 的 RSS。
- 明确范围内的 allocation events。
- 缺少请求的真实原因；如果 production coordinator 只暴露 count，就要写清楚“只能观察 count”，不能把所有缺失都命名成 `provider-port-not-called`。

本项目当前的 P95 目标是：按键 5 ms、首候选 20 ms、L2 应用 2 ms。一次合格的本地 offscreen 测试应达到：每场景 1,100 requests、0 missing、0 rejected，并且有足够的 L2 samples。若某场景缺少 1,100 个请求，就不能声称其 L2 P95 达标。

本次最终 profile 的最差值为 host 0.1102 ms、首候选 6.8319 ms、L2 apply 0.3809 ms；这些数据来自 Debug Swift + release Rust 的 offscreen production component，不代表前台 IMK、AX、网络或安装后稳态。

### Allocation 和 RSS 的边界

malloc counter 只统计同步 `host.process(char)` 主线程范围内的事件；它不包含 free、其他线程、VM allocation、coordinator 或 panel 工作。RSS 包含进程启动、framework、fixture 和 warmup，不能直接当作安装应用稳态内存。

如果需要声明“无普通输入路径 I/O”或“没有新线程”，要同时提供：

- source review：输入路径没有文件读写、全表扫描或线程创建。
- FileActivity trace：目标时间窗内没有 expression lookup 文件活动。
- thread trace：明确说明是否能归因到 engine thread，而不是把整个 XCTest/Foundation 进程的线程数当成 engine 线程证明。

不要把一次无法导出 allocation schema 的 `xctrace` trace 当成 allocation 证据。

## Rust、Swift 和发布门禁顺序

推荐顺序如下：

1. 从正确目录运行 Rust。workspace 的 `Cargo.toml` 在仓库根，但 Cargo 测试应从 `core` 执行，并使用项目要求的 dual-lock + 4 GiB guard wrapper。不要直接绕过 wrapper。
2. 先跑 focused Rust tests，再跑 fmt、clippy、workspace、coverage、audit、iOS check 和 cbindgen header comparison。
3. 构建 release FFI archive，并记录 archive SHA256。
4. Swift focused tests 使用该 archive；有环境变量的测试必须确认实际执行数量，而不是只看 suite exit 0。
5. full Swift 测试单独解析 XCTest 和 Swift Testing 计数；opt-in、native、live、render、performance 测试跳过时要逐项说明。
6. 使用合成 `LINGXI_T7_DICT` 解开依赖 sample dictionary 的测试，不能把 unset 导致的 skip 算作 pass。
7. 运行 app-only build，并检查 bundle identity、signature、symbols、manifest 和 resources。
8. 运行 shell gate、corpus pytest 和 corpus policy。

本次出现过一次错误的 corpus Python 环境：`corpus-tests.exit=2`，因为缺少 `pyarrow` 和 `huggingface_hub`；正确目录和环境下 `corpus-tests-corrected.exit=0`，118 tests passed，policy 10 checks passed。两次结果都保留，报告只把修正后的运行计为通过。

## 失败恢复规则

- 长命令用独立日志、exit 文件和 source SHA；工具超时不等于子进程失败，要检查落盘结果。
- 子 agent 在五分钟无输出被 watchdog 终止时，不要把部分日志当作完成；读取 activity 和 output，必要时从当前 commit 恢复。
- 一个 cwd 只允许一个 source writer；主会话只做只读验证、artifact 解析和报告整理。
- 质量运行被 kill 时，不得把不完整 JSONL 当成 acceptance pass，也不能补齐 missing cells。可以保留它做诊断评分，但必须保留 `complete: false` 和失败退出码。
- SwiftPM lock、Cargo lock 和旧的 guard lock 目录要区分；只能删除自己确认拥有的空 stale lock。
- 先验证当前 HEAD、baseline ancestry、archive hash 和 prompt hash，再读旧报告。旧报告经常保留过时的“仍阻塞”叙述，最终报告应围绕当前证据重写，而不是继续追加相互矛盾的状态。

## 当前可复用入口与命令

从仓库根目录使用以下入口；先核对当前代码，避免依赖历史构建目录：

| 入口 | 用途 |
| --- | --- |
| [`GeneralExpressionQualityTests.swift`](../../apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift) | 合成回放、真实质量、仅开发集诊断、两个原始例子探针 |
| [`GeneralExpressionL1ControlTests.swift`](../../apple/macos/Tests/TrackBTests/GeneralExpressionL1ControlTests.swift) | 独立普通 L1 控制 |
| [`evaluate.py`](../../core/tools/experiments/general_expression/evaluate.py) | 离线完整性、质量和基线比较评分 |
| [`profile-personal-expressions/run.sh`](../../apple/macos/Scripts/profile-personal-expressions/run.sh) | 10 个 fresh process，分别测延迟/RSS与 allocation |
| [`2026-11-01-general-expression-validation.md`](../research/2026-11-01-general-expression-validation.md) | 本次结果、证据范围和局限 |

先从 `core` 使用当前有效的 dual-lock/4-GiB wrapper 构建 release FFI。`/tmp/lingxi-cargo-dual-wrap.sh` 是本次临时工具，不是仓库自带文件；下次必须检查其存在、锁顺序和 guard，不能因为文件丢失就直接绕过约束。wrapper 若用 EXIT trap 释放锁，不要在最终调用前 `exec`，否则 trap 不会按预期释放锁。

只跑离线 synthetic replay 的示例（不连接真实 provider，不需要接入配置 symlink）：

```sh
# 从仓库根执行；每次生成新的目录。
mkdir -p /tmp/lingxi-task9
run_dir=$(mktemp -d /tmp/lingxi-task9/reuse.XXXXXX)
mkdir -p "$run_dir/home"
repo_root=$(pwd -P)
(
  cd apple/macos
  CFFIXED_USER_HOME="$run_dir/home" \
  LINGXI_FFI_ARCHIVE="$repo_root/core/target/release/libffi.a" \
  LINGXI_EXPRESSION_REPLAY=1 \
  LINGXI_EXPRESSION_OUTPUT="$run_dir/replay.jsonl" \
    swift test --filter GeneralExpressionQualityTests.testFrozenReplay
)
python3 core/tools/experiments/general_expression/evaluate.py \
  "$run_dir/replay.jsonl" --output "$run_dir/replay-score.json"
```

最后一条评分因故意注入的 semantic negative 可能退出 1；应检查完整性和分项门禁，不能吞掉退出码或改成质量通过。

性能脚本会自行创建隔离 home、冻结当前已有的 release archive，并分别运行无 counter 与有 counter 的五个场景。输出目录必须尚不存在：

```sh
bash apple/macos/Scripts/profile-personal-expressions/run.sh
```

真实模型入口为 `testConfiguredProviderQuality`（`LINGXI_EXPRESSION_QUALITY=1`），开发诊断入口为 `testConfiguredDevelopmentDecoderDiagnostics`（`LINGXI_EXPRESSION_DEV_DIAGNOSTICS=1`，另需 `LINGXI_EXPRESSION_DEV_SIDECAR`），原始探针为 `testReportedExamples`（`LINGXI_EXPRESSION_REPORTED_EXAMPLES=1`）。这些会产生真实请求；先确认本次任务已授权发送 synthetic fixtures，再准备隔离配置来源，并让现有 production gate 决定是否允许发送。不要把离线例子直接改一个 flag 后在真实 home 运行。

发布检查的目录也要明确：

```sh
bash apple/macos/Scripts/build-input-method.sh --app-only
bash apple/macos/Scripts/test-build-install-gates.sh
(
  cd core/tools/corpus
  uv sync --locked
  uv run --locked pytest -q
  uv run --locked python -m corpus.cli check-policy --core-dir ../..
)
```

本手册整理没有运行以上测试；命令按当前脚本和测试入口核对，历史数值来自本次已完成的验证。下次执行必须生成新的日志、exit 文件和 source/archive hash。

## 可直接复用的验收清单

```text
[ ] 记录 baseline/current SHA、prompt hash、archive hash、provider/model/params
[ ] 冻结 corpus，确认 held-out 与 negative 划分未被调参污染
[ ] 为每次运行使用隔离 CFFIXED_USER_HOME，并在每个 quality case 前排空/重置 synthetic history
[ ] 运行 current-v2 3,600-cell model matrix；旧 JSONL 只能用 legacy-v1
[ ] 分开 L2 two-slot、visible recall、negative、learning/reload 和缺失原因
[ ] 运行 synthetic proposal→decoded→proved→published→learned→reloaded replay
[ ] 不强选 negative，不用 slot 0 代替真实选择，不伪造 visible candidates
[ ] 运行 L1 controls；记录完整 observations 和 bad interventions
[ ] 五个性能场景各 100 warmup + 1000 samples
[ ] 记录 provider requests、missing、rejected、P50/P95/P99、RSS、allocation scope
[ ] 验证 4096 capacity、rare/OOV proof、personal-head partial-span 边界
[ ] Rust fmt/clippy/workspace/coverage/audit/iOS/cbindgen
[ ] Swift focused + full suite，解析真实 pass/skip/fail 数量
[ ] app-only bundle/signature/manifest/resources
[ ] shell gate、corpus pytest、corpus policy
[ ] 重写当前报告，保留旧失败 artifacts 但不混入最终分数
[ ] 独立 whole-branch review；只在 Ready to merge 后本地合并
[ ] 合并后验证 main；安装和 push 另行授权
```

## 本次参考结果

- Integrated runtime: `792f08a`。
- Final local documentation commits: `9fe91fb`, `5bca03b`, `ae53d1e`, `838a87c`。
- Frozen model final/baseline: 89.17% / 64.17% two-slot recall。
- Full Rust: 1,954 passed, 3 existing ignored。
- Full Swift: 1,504 XCTest passed, 16 intentional skips, 380 Swift Testing passed。
- Final app-only: exit 0。
- Shell gate: 27/27。
- Corpus: 118 passed; policy 10 checks。
- Original probes remain stochastic and must continue to be reported separately from the generalized acceptance corpus.

主线当前不包含用户机器上的安装产物；复用本手册时，优先使用新的 artifact 目录和新的报告文件，避免把本次历史路径中的旧结果误当作下一次运行结果。
