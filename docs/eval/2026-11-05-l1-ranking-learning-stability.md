# L1 词频、主动调频与稳定性验收

日期：2026-11-05；更新：2026-11-06。状态：实施中；独立整工作树审查及其一项 Important 修复已完成，最终性能门仍失败。用户选择先修性能再安装，提交、合并、构建 main 和安装继续暂停。

## 1. 范围与证据身份

- 已批准设计：[L1 ranking/learning stability](../superpowers/specs/2026-11-05-l1-ranking-learning-stability-design.md)；[12 项实施计划](../superpowers/plans/2026-11-05-l1-ranking-learning-stability.md)。Native 执行。
- 工作树：`.claude/worktrees/l1-ranking-learning-stability`，分支 `worktree-l1-ranking-learning-stability`；基线 HEAD `304a541c5f80225816502e62f8e0eb29f81428ad`。实现刻意未提交，HEAD 不是 candidate 源码身份。
- 本轮原始日志、RED/GREEN、清单、baseline/candidate JSON 与 ledger：本工作树 `.superpowers/sdd/2026-11-05-l1-ranking-learning-stability/`（下称 evidence）。不把未提交的 scratch 当作已入库发布物。
- quality 运行时 tracked diff SHA-256：`809cd88a96883c008fcd3c5ae14c5a0415a6fedca9534008eabc5ab917c02766`。它不覆盖 untracked 新文件，源码重现还需保留整个工作树；不能只凭该值恢复 candidate。
- release CLI SHA-256：`7721d1f0bb304671b24cb506863708980fa5087c2bd111433a582a7ff4fb134a`。
- 所有学习实验使用新建临时目录；没有加载/写入真实用户学习目录，没有上传学习表、输入诊断或调用真实付费 Provider。

### 正式只读资源

| 资源 | 字节 | SHA-256 |
| --- | ---: | --- |
| `core/data/out/base.lx` | 53270120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |
| `core/data/out/domain.lx` | 38329568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` |

资源绝对路径位于 `/Volumes/TBU/Workspace/Lingxi/core/data/`，不随工作树复制或修改。

## 2. 已实施的行为

1. CLI query/eval/teaching 同时挂载 base＋domain；避免把 base-only 结果误作宿主完整资源结果。
2. 保持单一 CandidateEvidence 比较器，使用同量纲评分、有限完整词加分、确定性 tie-break；去重保留规范读音/主动偏好，同时保持真实静态 owner。
3. `selection_threshold` 可选 1–4，默认 2；当前 composition 捕获旧值，下次使用新值。数字选择（含首项）、点击、实际导航后确认主动；直接 Space 被动。
4. 主动票/稳定首选与 uses/heat 分开，按规范音节＋文本跨全拼/小鹤共享；本轮竞争达到 N 票才换首选，旧历史不能一票抢回。部分主动段不冒充整句主动票。
5. 独立有界偏好 TSV 复用 learner 加载、禁写、persist 与清理安全。清理统计清票/首选，保留表达文本/读音和用户词；不将旧 uses 猜成主动投票。
6. domain 参与已有有界前缀补全，不增加最终补全预算。
7. 已建立个人偏好否决冲突 L2.B；无偏好和只有 Pending 票的合法完整 Exact 仍可置换，L2.A 保留。
8. 视图导航冻结待返回推理但保留已发布合法 L2 目标；既有 generation/overlay 重新绑定，旧 payload 拒绝。真实输入/reset/隐私/配置等仍撤销。没有恢复撤回的 presentation snapshot 方案。

## 3. 正式资源 ABI 回归

`ffi/tests/l1_ranking_resources.rs` 经公开 C ABI 同时挂两库，三组全部真实执行，0 失败、无资源跳过。严格缺资源模式先观察到预期 FAIL；默认 SKIP 路径不算验收。

```sh
LINGXI_L1_BASE=/Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx \
LINGXI_L1_DOMAIN=/Volumes/TBU/Workspace/Lingxi/core/data/out/domain.lx \
LINGXI_REQUIRE_REAL_RESOURCES=1 \
python3 -I /tmp/lingxi-l1-plan-cargo.py test --locked --offline -p ffi --test l1_ranking_resources -- --nocapture
```

Cargo wrapper 持有 `/tmp/lingxi-cargo.lock`，经 `/tmp/lingxi-cargo-guard.sh` 检查可用内存后运行。

| 全拼 / 小鹤 | 正式资源结果 |
| --- | --- |
| `chuandao` / `irdc` | 用户报告词“传到、传道、传导”均在前五；不在报告复制其他资源词条 |
| `chuandaoqiao` / `irdcqn` | 船到桥头为第 4 项 Completion，首行可选；未要求未输入后文抢 Space |
| `chuandaoqiaotou` / `irdcqntz` | 船到桥头唯一同文首项；其他候选保留 |
| `shurufa` / `uurufa` | 输入法第一 |
| `qingli` / `qkli` | 清理第一 |
| `dangqian` / `dhqm` | 当前第一 |

另两组验证：主动 2 次建立、反向 2 次、更旧历史一票不能抢回、跨方案保存重开，以及隔离的“传到敲头”旧热表达不能超过达标的正确静态 owner；静态同文只保留一项。产品没有报告词特判。

## 4. 冻结配置质量对照

`whole_word_bonus=1.0` 从已批准 `{0,0.5,1,2,3,4}` 网格按 dev/hand 与报告探针选出最小可行值；随后冻结。下面 heldout 只验收，不据此继续调参。学习模式 none，八次命令均 exit 0。

| 集合 / 方案 | evaluated | 基线 exact | candidate exact | 基线字符准确率 | candidate 字符准确率 |
| --- | ---: | ---: | ---: | ---: | ---: |
| dev / 全拼 | 48 | 45 | 45 | 0.9777777778 | 0.9777777778 |
| hand / 全拼 | 200 | 148 | 150 | 0.9193422083 | 0.9232576351 |
| wiki / 全拼 | 16524 | 8494 | 8812 | 0.8551138366 | 0.8608655812 |
| lccc / 全拼 | 18916 | 11049 | 11218 | 0.8890937919 | 0.8916796527 |
| dev / 小鹤 | 48 | 45 | 45 | 0.9777777778 | 0.9777777778 |
| hand / 小鹤 | 200 | 148 | 150 | 0.9193422083 | 0.9232576351 |
| wiki / 小鹤 | 19360 | 9601 | 9943 | 0.8747058914 | 0.8794167334 |
| lccc / 小鹤 | 19725 | 11378 | 11559 | 0.8978238151 | 0.9004856458 |

八组 evaluated 相同，exact/字符准确率均不下降。不可因此宣称所有质量历史门或全部自然语言场景已经通过。

完整命令与每组 exit/时长/totals 在 `evidence/candidate-quality-final/manifest.json`。命令形状：

```sh
core/target/release/lingxi eval --dict <base> --domain <domain> \
  --set <dataset> --scheme <quanpin|xiaohe> --report-json <fresh-output> \
  [--readings <canonical-readings.json>]
```

### 可复现性限制

Task 1 原始 `baseline/inputs.json` 冻结了 base/domain 与 dev 输入，却遗漏 hand/heldout TSV hashes。历史报告只有路径/配置，不能事后声称已记录其历史 hash。候选运行重新核对已冻结项、未写数据文件，记录了全部当前 hash 与 mtime；**历史语料身份的 hash 证据仍不完整**。保留原 baseline，不回填伪造旧清单。

| 当前数据 | SHA-256 |
| --- | --- |
| dev TSV | `a884750a375f973e26d5971e38afeca68c1371b743e5a8b94e1e38c88ab24800` |
| dev readings | `453ccacf53f1aa73953df15b8a3270e192b66c90502a2bc38d8ec7bcac654762` |
| hand TSV | `eaa747de1c1aefd7b0eeab06e404f739eb21f2e14610d5d0052dad94190c3438` |
| hand readings | `a8c61935434952e7f21846a8e02c26d96bc687b47a2899173e4295e2511ff1c2` |
| heldout wiki | `971e93d7b49d09496840cb3643d32fd9e924b4daff640e3d4f2a69cd7ea31621` |
| heldout lccc | `e31f7d4396ebcf3fd77b297e338ab75404ecee41ebfc994e534f3cbc795262ee` |

## 5. 稳定性根因与 RED→GREEN

- L1 相同输入重复 frame/querySlice/maintain/persist、不同被动上下文、导航回首项的 3 个原生 characterization 一开始就通过；**不是跳动复现**。
- 真实 Controller＋Rust＋URLProtocol fixture 复现：从 L1 Tab 导航到 L2 时，L1 顺序未变，补充项消失。原生视图推进 generation 后撤销 L2、面板丢弃旧 generation 补充，以及 Track B UserNavigate 再次 invalidate 是同一路径三个环节。
- 最小修复：重绑现有身份/row metadata/owned overlay，仅恢复已显示补充次序；独立 cancel pending inference。原生同 tuple 导航也冻结晚到结果。没有新长期 snapshot/cache 或候选重排。
- 最终回放另捕获：旧 payload 被正确拒绝却先清掉导航意图，随后 Space 提交成功但零主动票。将清理移到四个选择域成功消费帧之后，`task-10-resumed-red.log` → `task-10-resumed-green.log`。
- 真实 typing/Escape 仍清目标、旧 payload 不插入/不投票。受控合法 L2.B 正例及冲突 veto 分别测试，不以关掉 AI 造绿。
- 一度因系统 Carbon `IsSecureEventInputEnabled=true` 导致 fixture 初始面板隐藏，未改/绕过生产安全门；系统恢复 false 后回放通过。

这解释了一条显示不稳定链路，但未取得用户前台 IMK 两常用词互换的完整现场轨迹；不声称两类用户报告均被完整复现和解决。

## 6. 功能、ABI 与覆盖门

- 2026-11-06 性能修复 A 后的完整原生 workspace：**2097 passed、0 failed、4 ignored**，包含正式资源 `real_resources` 10/10 和 `l1_ranking_resources` 3/3。旧资源测试硬编码工作树 data/out，补跑时使用仅测试期存在的只读资源 symlink，并在 finally 仅删除本次拥有的链接。Clippy 和 release ffi 同次通过；之后候选合并所有权优化的全量门另行待验。
- 正式资源补跑首次暴露 3 个真实差异；对相同资源、提交基线 304a541c 的隔离归档诊断为 10/10 GREEN，不能把失败称为历史问题。两项英文失败来自规范身份树枚举把 EnglishIndex 的频率次序改成字母序；现已恢复已有 stable.generation 顺序，新增原创小词库的双方案快速回归通过，未放宽英文断言。第三项 ABI-kind 测试保留所有具名候选/类型/flags，移除已被批准单一评分契约替换的旧汉字精确位置断言。首个 7/3 完整日志曾被固定文件名覆盖，`perf-resource-red-derived.md` 仅是明确标注的派生摘要；后续 helper 使用独占创建的新标签，不能冒充旧完整日志仍存在。
- Rust `llvm-cov --workspace --locked --offline --fail-under-lines 80 --json --summary-only`：44782 / 47811 lines = **93.6646%**，exit 0。functions 94.4932%，regions 91.8052%；不冒充 branch coverage。
- `fmt --all --check`、workspace `clippy --all-targets --all-features -- -D warnings`、release ffi/cli、`check -p engine --target aarch64-apple-ios` 均 exit 0。
- 五个新增 C 符号通过匹配 Rust LLVM 的 `llvm-nm -g --defined-only` 验证。Apple nm 因 LLVM23 bitcode reader 不匹配失败，不冒充符号丢失或忽略错误。
- A/B 生成头联合 C 编译先 RED（重复 statistics 类型），cbindgen exclusion 修订后 GREEN；`clang -fsyntax-only core/crates/ffi/tests/headers.c`。旧 ABI 布局与 legacy Passive 语义保留。
- 最新全量 Swift `swift test --package-path apple/macos --enable-code-coverage` 链接此工作树 release archive：exit 0；XCTest 1536 executed / 28 skipped / **1508 非跳过、0 failures**；独立审查修复后最终 gate 的 Swift Testing 汇总 435 个 test functions，其中 **434 实际执行、1 个性能 opt-in 跳过**（含参数化 case，不将函数数当 case 数）。实际 Provider/真实设备相关跳过不算已执行验收。随后用所有测试 binary 与同次 profdata 导出：163 个已链接 production Sources 文件，28446 / 33694 lines = **84.4245%**，超过 80%；排除测试、生成代码和未链接的 app 入口，不把它称为实际前台 IMK 覆盖。证据为 `evidence/swift-production-coverage.json` 与 `swift-coverage-summary.json`。

## 7. 性能：七场景已测，验收未通过

独立进程七场景，预热 200、采样 2000；latency 与 allocation instrumentation 分开进程。首轮失败产物 `/tmp/lingxi-l1-ranking/final-20261105-a/` 保留；完整 latency 矩阵在 `/tmp/lingxi-l1-ranking/final-20261105-b/latency-*.json`，所有数值单位 ms，列内依次 P50 / P95 / P99。

| 场景 | host-key | offscreen 首次候选 | L2 校验/应用 | 进程峰值 RSS bytes |
| --- | --- | --- | --- | ---: |
| empty | 5.080 / 6.275 / 6.770 | 6.339 / 10.398 / 13.089 | 无有效样本 | 219807744 |
| 4096 | 5.064 / 6.212 / 6.651 | 6.279 / 8.631 / 9.513 | 无有效样本 | 238206976 |
| four_challengers | 5.002 / 6.207 / 6.667 | 6.340 / 10.890 / 11.681 | 无有效样本 | 221462528 |
| multiple_readings | 9.724 / 12.402 / 13.266 | 7.468 / 10.992 / 13.741 | 无有效样本 | 219922432 |
| continuous_commits | 5.159 / 6.303 / 6.676 | 7.111 / 9.930 / 11.355 | 无有效样本 | 219889664 |
| maintenance | 5.163 / 6.641 / 7.269 | 6.488 / 10.399 / 12.512 | 无有效样本 | 219824128 |
| domain_prefix | 11.669 / 13.656 / 14.488 | 7.445 / 9.449 / 11.732 | 0.250 / 0.288 / 0.325 | 219824128 |

host-key 每场景样本为 2000×输入字节数，首次候选为 2000；domain_prefix 有 2200 次 provider requests、2000 个有效测量、0 missing/rejected。维护的 persist＋maintain 单独测量 P50/P95/P99：22.964 / 27.926 / 82.425 ms，不混入同步按键数字。峰值包含框架、资源、setup 和 warmup，不是学习表净增量。

**未通过原因：** 所有场景 host-key P95/P99 超过 5ms。其余六场景各 missing 2200 次、provider calls 0，不能把 L2 无工作当成快。诊断 public querySlice 读到 `hao` 2589 个候选、`xian` 3232 个候选；现有 `l2_snapshot` 超过 `MAX_CANDIDATE_ITEMS=512` 即拒绝，domain_prefix 118 项所以可执行。该拒绝代码在基线 HEAD 已存在，但没有测得旧版同输入候选总数/时延，**不能声称性能回退完全是历史问题**。不更换容易通过的输入、不裁掉候选、不放宽上限造绿。

allocation 七场景最初均在加载计数器前失败：SwiftPM 子进程未继承 dylib 注入，`dlsym(lingxi_alloc_begin)` 为 nil；这是测量工具失败，不是零分配。runner 的汇总还因缺失 JSON 失败，原始日志保留。现在允许测试子进程从 runner-owned 明确路径 `dlopen` 同一个已验证 counter，并把 missing-output 作为失败记录而非崩溃。修复后的 domain_prefix 全量 workload exit 0：24000 个按键样本，allocation events P50/P95/P99=137159/163514/163514、max=163514，2200 个 L2 请求且 missing/rejected 均 0，峰值 RSS 219856896 bytes。原始逐键事件在 `/tmp/lingxi-l1-ranking/counter-fixed-domain-prefix.json`。此数是主线程同步 `host.process(char)` 内成功分配事件（含 realloc、排除 free、后台线程、直接 VM 分配与 panel/coordinator），不是净存活对象/字节；带 profiler 的时延不用于验收。其余六场景亦已完成独立进程补测，原始数据在 `/tmp/lingxi-l1-ranking/counter-fixed-six/`；它们的测试仍因 L2 missing 非零退出，绝不记录为通过。分配统计本身已成功采集：

| 场景 | 按键样本 | 分配事件 P50 / P95 / P99 | max | profiler 进程峰值 RSS bytes |
| --- | ---: | --- | ---: | ---: |
| empty | 6000 | 65326 / 75158 / 75158 | 75158 | 219889664 |
| 4096 | 6000 | 65348 / 75158 / 75158 | 75158 | 220626944 |
| four_challengers | 6000 | 65348 / 75158 / 75158 | 75158 | 219906048 |
| multiple_readings | 8000 | 118234 / 147768 / 147768 | 147768 | 219873280 |
| continuous_commits | 6000 | 65348 / 75197 / 75197 | 75197 | 219840512 |
| maintenance | 6000 | 65326 / 75158 / 75158 | 75158 | 219791360 |
| domain_prefix | 24000 | 137159 / 163514 / 163514 | 163514 | 219856896 |

runner 汇总另以 synthetic 单元回放验证：failed-missing 与 exit-0-but-missing-output 均生成明确缺失记录并 exit 1，完整输出 exit 0；此前 zero-run 曾错误返回 0，已观察 RED→GREEN。此处是工具单元测试，不冒充性能样本。

范围：release Rust FFI＋Swift owned copy，直接 offscreen production renderer；synthetic local provider port、无网络/模型。**不是前台 IMK、InputController 全路由或屏幕可见延迟**；没有禁用安全输入。offscreen P95 虽低于 20ms，也不能替代真实 IME 延迟验收。

### 2026-11-06 性能修复进展（不是最终七场景验收）

采样确认：同一按键的 Engine Frame 和 FFI publish 各生成一次完整候选。修复 A 令 FFI 移动接收该事务的完整候选、填入既有 cache，旧 Engine Frame 仍保留 max_candidates 限制，无新跨事件缓存/C ABI 变化。原生计数回归观察 RED（2 次）→GREEN（最多 1 次，并验证完整候选、分页与 legacy Engine 输出一致）。

同样 200 次预热、2000 次采样，以新路径复制不可变 release archive 强制重链接；结果 `/tmp/lingxi-l1-ranking/one-table-diagnostic-a/`：

| 场景 | host-key P50/P95/P99 ms | offscreen P50/P95/P99 ms | 实际 L2 |
| --- | --- | --- | --- |
| empty | 2.469 / 3.030 / 3.256 | 3.889 / 6.611 / 7.213 | 2200 missing，测试 exit 1 |
| domain_prefix | 5.972 / 7.174 / 7.772 | 4.654 / 7.561 / 8.958 | 2000 有效样本，P95 0.289 ms，零 missing/rejected；按键超标，测试 exit 1 |

较慢 domain 输入的第二次诊断采样也定位到候选合并/比较，而非重新调频或 Provider 阻塞。修复 B 使用标准库稳定身份排序并移动已有 owned evidence，取代每项复制树键和条目；原身份字段、相同身份内顺序、max 分数/偏好和静态 owner 不变。存储移动回归观察到克隆地址变化的 RED 后 GREEN；11 项 focused evidence 测试通过，新增 121 对身份比较与旧树键一致性、双输入顺序 max/owner 契约。其后严格原生全量 2101 passed / 0 failed / 4 ignored，Clippy 与 release ffi 通过。相同样本量复测 `/tmp/lingxi-l1-ranking/owned-merge-diagnostic-a/`：empty 按键 P95/P99=2.069/2.254 ms（仍因 L2 缺失失败）；domain_prefix 按键 P95/P99=4.770/4.978 ms、offscreen P95=5.428 ms、L2 P95=0.257 ms，零 missing/rejected，场景 exit 0。这仍只是两场景诊断，不是最后七场景或最新覆盖率。

### 大表 L2 修复与独立纯 Engine 测量

原生保留完整 L1，CandidateSnapshot 改为最多 512 项的观察前缀；完整表 revision 与 Engine stamp 继续守住过期返回，L2.B 从完整原生表解析目标。kind 28 仅把 prefix 保持有界，append_index 表达完整表长度；N≤512 的现有共享 golden 字节不变，大表的旧解码器仍 fail-closed。Rust/Swift 容量、文本和总字节上限没有提高。回放实际验证原生深层目标只置换一次且提交原词、补充 token 可提交、尾部变化即使观察 digest 不变也拒绝旧返回；原生 4 项 RED→GREEN，Swift 3 个参数化正例 RED→GREEN，非法长度/下标负例继续拒绝。

修复后的完整严格原生门：2105 passed / 0 failed / 4 ignored；Clippy、release ffi 均通过。诊断 `/tmp/lingxi-l1-ranking/bounded-l2-diagnostic-a/`：

| 场景 | L1 总数 | key P50/P95/P99 ms | L2 P50/P95/P99 ms | 实际工作 |
| --- | ---: | --- | --- | --- |
| empty | 2589 | 1.670 / 2.046 / 2.243 | 0.419 / 0.488 / 0.538 | 2200 请求、2000 样本、零 missing/rejected，exit 0 |
| domain_prefix | 118 | 4.132 / 4.785 / 5.013 | 0.225 / 0.258 / 0.282 | 2200 请求、2000 样本、零 missing/rejected，exit 0 |

host-key P95 通过不等于已测得纯 Engine P99；domain host P99 仍有约 5ms 的边界。新增显式 opt-in 的 `ffi/tests/l1_engine_performance.rs` 直接计时 Engine::handle_with_all_candidates（不经 FFI/Swift/AI），以相同正式资源、七种隔离偏好状态、200 预热/2000 输入轮次单独统计 P50/P95/P99 并强制 P99≤5ms。首次纯 Engine 矩阵 `/tmp/lingxi-l1-ranking/pure-engine-final-a/` 已完成，实际 P50/P95/P99（ms）如下：

| 场景 | P50 | P95 | P99 | 5ms P99 门 |
| --- | ---: | ---: | ---: | --- |
| empty | 1.637 | 2.007 | 2.169 | 通过 |
| 4096 | 1.635 | 1.986 | 2.107 | 通过 |
| four_challengers | 1.673 | 2.066 | 2.222 | 通过 |
| multiple_readings | 3.211 | 3.947 | 4.143 | 通过 |
| continuous_commits | 1.749 | 2.179 | 2.320 | 通过 |
| maintenance | 3.008 | 5.142 | 6.072 | **失败** |
| domain_prefix | 4.168 | 4.962 | 5.310 | **失败** |

不把前五项成功合成为整体验收通过，也不删除维护样本或放宽门槛。进一步源码核验：偏好阶段已按身份合并，最终资源排序再次调用相同合并；只改分数/偏好不会改变该身份序。合并函数新增严格“已排序且唯一”的原表移动快路径，遇到相同身份仍执行原 max/owner fold。新增 table-storage 回归先观察到整表再次分配的 RED，随后 12 项 evidence focused 测试 GREEN；随后完整严格门 2106 passed / 0 failed / 5 ignored，Clippy 与 release ffi/cli 通过。`pure-engine-fastpath-a` 六场景通过：维护 P99 降为 3.182 ms；domain 的 P50/P95/P99 为 4.014/4.725/5.056 ms，仍失败，不靠重复运行挑一次低值。

当前版 domain 栈采样 `hot-path-domain-fastpath-a`（诊断，不作延迟验收）与源码相互印证：`rank_paths` 已经调用来源内 merge，Engine 随后即使没有补全仍再次调用 merge。仅在补全列表非空时重合并池，空补全直接沿用 rank 已排序/去重的结果；不加依赖、不改规则或数量。改后严格 native 2106 passed / 0 failed / 5 ignored、Clippy、release ffi/cli 通过。相同七场景 `pure-engine-prefix-pool-a` 中 domain P50/P95/P99=3.812/4.643/4.905 ms 通过，但维护场景为 3.422/5.405/6.657 ms，仍失败，整体不放行。

对维护波动追加直接 Engine 采样 `pure-engine-maintenance-profile-a`，不把采样延迟当验收。维护在计时区外的 persist/fcntl 中等待较多，计时区内仍有大条目排序和合并搬移；不能据此宣称只是环境噪声。源码确认规范身份排序后总会再分配整表，改用标准库原 Vec 相邻折叠，保留原稳定排序及 MAX/owner 规则。原表复用测试扩展到反序输入后先 RED，再全部 12 项 evidence focused GREEN；随后严格 native 2106 passed / 0 failed / 5 ignored、Clippy、release ffi/cli 通过。`pure-engine-merge-inplace-a` 六场景通过，domain P99=4.897 ms；维护 P50/P95/P99=2.149/4.998/6.547 ms，长尾仍失败，不把改善的中位数当通过。该维护 fixture 的 maintain 在合成非空时返回 Deferred，不等同于实际快照合并；保留原负载，不凭名称扩大验收范围。

计时区外追加逐键诊断（`pure-engine-maintenance-keys-a.json`，不作最终验收）：2000 轮中 h/a/o 候选数固定为 2582/2643/2589，P99 分别为 6.716/6.909/4.140 ms，超 5ms 数分别为 159/163/10。失败不集中于单个异常轮，也不是候选数持续增长；仅凭这些数据还不能断定是环境噪声。继续用隔离 HEAD 归档和被适配为无限候选的旧 Passive handle 做相同维护/empty 诊断；基线适配工具首轮在自身字符串检查处停止，未运行 Rust，不算基线性能结果。最终 Swift 性能矩阵、回归、质量和两端覆盖率仍需刷新。

同正式资源的隔离 HEAD 诊断 `engine-maintenance-baseline-b`：旧 Passive handle 显式设为无限候选，以匹配完整表工作量；维护 P50/P95/P99=1.300/2.704/2.998 ms，empty=.977/1.130/1.163 ms，各键候选数与当前相同。它不是主动偏好功能基线，也不是 20 次环境重复实验，不据此豁免当前门。根据当前栈中排序/大记录移动证据，规范身份及最终 evidence 排序改为稳定排序小下标，再安全地原表置换；代价是两张下标表，不改变比较器、相同身份枚举次序、MAX、owner 或候选数量。新原位置引用回归先 RED，再与 130 个长度的标准稳定排序/表存储/载荷一致性及既有证据测试一起 GREEN（14 项）。完整严格 native **2108 passed / 0 failed / 5 ignored**、Clippy、release ffi/cli 通过。

最新 `pure-engine-sort-reference-a` 七场景全部通过，保留 200 次预热、2000 输入轮和全部键样本，直接 Engine 的 5ms P99 门未放宽：

| 场景 | P50 ms | P95 ms | P99 ms | 5ms P99 门 |
| --- | ---: | ---: | ---: | --- |
| empty | 1.575 | 1.987 | 2.114 | 通过 |
| 4096 | 1.455 | 1.843 | 1.962 | 通过 |
| four_challengers | 1.454 | 1.792 | 1.880 | 通过 |
| multiple_readings | 3.105 | 3.445 | 3.557 | 通过 |
| continuous_commits | 1.528 | 1.903 | 1.976 | 通过 |
| maintenance | 1.776 | 3.605 | 4.087 | 通过 |
| domain_prefix | 3.704 | 4.583 | 4.812 | 通过 |

初次最终验收 `final-acceptance-sort-reference-a` 在系统安全输入期间失败，失败证据保留，不算通过。安全输入解除后，同一 archive 重新执行的 `final-acceptance-sort-reference-c` 已完成：manifest 八阶段全部 exit0，archive SHA256 `64996b21eab7d07387fd9458f6711b946ef0f39163e609bb9dc58511fe3642b1`，`changed_consumed_sources=[]`。最终 Swift suite 1508 XCTest cases passed、28 skipped、0 failures；Swift linked production coverage **28447/33695=84.42499%**。Rust llvm-cov **44979/48004=93.69844%**，functions94.54582%、regions91.85138%，不声明 branch coverage；fmt/iOS/header 通过，八组质量全部 `gate True`。

最终七场景宿主性能与分配阶段 exit0，缺失/拒绝 L2 均为0。Host key P95 最大 **4.588416 ms**，离屏首候选 P95 最大 **7.2035 ms**（≤20 ms），L2 校验 P95 最大 **0.615334 ms**（≤2 ms）；维护 P95 **27.500625 ms** 是现有脚本单独记录，不作为上述三项门槛。七场景分配均有真实 malloc 事件计数，未把事件数冒充字节数。Swift 导出工具的实测80%硬门也已由合成79% RED→边界80% GREEN验证。当前本地验收门已清；这不等于真实前台 IMK、Provider/模型或屏幕验收。提交前仍需 `/verify`，在此之前不提交、合并或安装。

## 8. 未做与未覆盖

- 未 commit、push、merge、安装/替换已安装输入法，未修改真实学习数据。
- 未运行真实模型/付费云端，未采集真实前台 IMK/屏幕按键轨迹；模拟 Provider 只证明本地链路。
- 未恢复撤回的 11-04 presentation snapshot 设计；未改 L3/L4/语音、凭据/Keychain、云端授权、脱敏或安全输入门。
- 最终本地验收已完成并全部通过，但未做真实前台 IMK/屏幕轨迹、真实 Provider/模型或付费云端验证；这些不属于本地离线验收结论。独立审查已经完成，其布局撤销恢复缺陷有 RED→GREEN 和完整 Swift gate。任何新增失败按实际结果保留，不以历史或跳过结果掩盖。
