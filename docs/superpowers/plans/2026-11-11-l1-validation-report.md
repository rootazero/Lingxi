# L1 Edit DAG 与日历学习验收报告

日期：2026-11-12。对应设计：[已批准的方案 1 / 策略 A](../specs/2026-11-11-l1-edit-dag-design.md)，实施计划：[主计划](2026-11-11-l1-edit-dag.md)与[学习子计划](2026-11-11-l1-calendar-learning.md)。

全部源代码修改位于 `/Users/zouguojun/worktrees/lingxi-input-engine-refactor`，分支 `input-engine-refactor`，起点 `d661fb04393ccead93546f28b508e38962757fd7`。独立学习、Swift 和资源实验工作树保留证据；最终修改已集成到这个主开发工作树。原项目 main、系统安装的输入法、用户配置和真实用户词库未修改。

## 行为差距与结果

| 项目 | 原状 / 实测缺口 | 最终实现与验证 |
| --- | --- | --- |
| 整句 `xiangquzijieshangban` | 正式资源首选为“想曲子皆上班”，目标“想去字节上班”位于第 2 | 正式 base/domain 上目标首选通过显式资源验收；没有增加词语白名单 |
| `zhongg` → 中国 | 原模块已支持 | 复用原有简拼/部分读音路径，正式资源回归通过 |
| 全拼纠错 | 默认关闭，仅有限的同长度邻键替换 | 默认启用邻键、相邻交换、多键、漏键；同一个规范化生成器服务兼容 Edge 和局部 DAG |
| 原始键跨度 | 部分候选误消费 3/5 或 6/7 个键 | `nihapma`、`zhonguoma` 等真实 Engine + FileLearner 测试确认精确消费、保留原始后缀、退格恢复原键 |
| 正确输入保护 | 纠错可能挤掉正常 beam 状态 | 正常预算与顺序独立保留；纠错节点额外最多 4 条，完整路径累计最多一个编辑 |
| 真实纠错结果的回退 | Raw 候选可抢在完整转换结果前面 | 有完整转换时 Raw 回归兜底；没有完整转换时仍保留混合/原文回退 |
| 学习时间 | 以提交 tick 衰减；序列与稳定偏好没有真实日期 | 宿主注入 UTC 日序号，热度、序列、表达采用 30 天半衰期；稳定优先级按 30 个完整未用日失效 |
| 默认主动偏好 | 默认阈值 2 | 缺省阈值 1，明确配置 1–4 原样保留；被动 Space 不产生新票、不复活已失效偏好 |
| 重启与迁移 | v1 无日历日期 | 版本化日期/小数质量、完整 generation + 最后发布 manifest；坏 manifest 不回退到旧表复活统计 |
| 旧快照增长 | 每次新 generation 会积累目录 | 成功发布后仅保留当前与上一已发布完整代；旧 v1 根文件保留用于兼容，失败发布不执行回收 |

正式资源纠错验收检查召回，不把“有正常完整读音解释时仍强行把纠错词置首”作为目标。全拼新增四类编辑；双拼保持原有邻键纠错范围，未扩大到双拼插入、删除、交换。

## 结构与清理

- 复用 `Composition → DAG → Lattice → Scorer → CandidateEvidence → commit`，没有增加整串改写后再解析的第二条输入链。
- 每个新端点共用 512 次编辑探测、32 个有效编辑证明、32 次纠错专用词典查找。缓存包含原始跨度、读音模式和编辑 pass；命中与空命中均可复用，切换 pass 不补充预算。
- 优先扩展有完整后续音节支持的局部编辑，同长度编辑跨根先行，再处理长度变化；正常路径不受这一枚举顺序影响。跨音节编辑作为一个原子证明，不能截断后留下不可解释的原始后缀。
- 移除全拼旧邻键专用生成逻辑；保留 `push_corrections` 兼容包装，但其实现委托给共享生成器。双拼需要的原邻键表、独立外部 `CorrectionProposal` / 一次性 token 流程保留。
- `FileLearner` 的生产加载/写入使用 generation 模块和 dated rows。v1 读取器及导出器仍服务迁移、兼容接口和测试，未作为废代码删除。
- 删除重复的前缀排序/去重；复用已有按引用稳定排序；同输出文本先选最强证据再排序，减少重复比较和字符串复制。
- 领域前缀一次严格复测出现纯引擎 P99 5.136208 ms。针对实际私有前缀来源的探针显示，各键有 3288–7147 条证据且身份全部不同，原全表哈希去重没有删掉记录。最终改为在既有稳定排序的等键组内保留每种音节数的首条证明，保留完整身份、评分、顺序和无效词过滤。新增交错音节数回归验证其与旧哈希语义一致；代价是私有 helper 依赖“先排序”的前置条件，未来改比较器须同步验证组连续性。失败原始测量保留，最终测量见下表。
- 先用已有 graphify 图定位旧生成器、前缀排序、FileLearner 关系，再以当前源码核对。该图生成于 `d86f05ef4d8ea1fb65ddd5d85cc31ca2ff08c919`，不是本次修改后的事实源，未冒充新图。

## 排序判断与被拒绝的实验

词级 LM 缺失边默认采用中性回退 `backoff_penalty = 0`，字符级回退仍为独立的 `character_backoff_penalty = -4`，原参数仍可显式配置。这是针对本次整句目标作出的通用排序实现判断，不是声称概率模型已获得普遍最优证明。

在结果产生前固定的 65 条通用开发样例，以及后续另列的 30 条探索性公司/技术样例中，合计首选由 87/95 变为 88/95，没有新增退化；额外改善包含“想去华为上班”。用户目标和“字节”未进入这 95 条样例。该集合不是独立留出评测，不能据此声称整体准确率提升。

复用现有字符 LM 构建链的隔离实验失败：保留相同词典与词级 LM 节区后加入字符统计，目标从第 2 跌出前 64。该实验分支 `l1-character-model` 和证据保留，构建修改与实验资源没有合入最终分支，正式资源未替换。没有读取或重跑冻结的 final 质量集合来选择参数。

## 日历、持久化和宿主

- Rust 不读取系统时钟。`Learner::set_day`、`Engine::set_learning_day` 与 `lx_host_set_learning_day` 接收 UTC Unix 日序号；0 是有效的 1970-01-01，未调用代表未知。
- 活跃组合冻结日期/资格；新日期在空闲边界应用，宿主时钟回拨不使已接收日期倒退。Swift 在初始化、激活和既有刷新路径注入日期；本地统计仍使用独立的 YYYYMMDD。注入成功后才更新缓存，失败可重试。
- 只有主动选择确立/更换稳定优先级；同一规范读音和文本的成功使用可以刷新仍有效的偏好。挑战者未达阈值不延长旧赢家寿命，被动使用不重建已失效优先级。词条本身不因失效而删除。
- 迁移只对旧 Count 执行其原有 tick 衰减；旧 ngram / expression 原本不是 tick 衰减质量，首次有效日只建立日期基线。
- 发布前写齐并同步五张表，最后原子发布 `learning-current`。加载先校验并打开所有表，再接收行；缺失、截断、错代和坏 manifest 均测试禁止旧根表回退。统计清除保留 durable marker，失败与重启不能复活旧统计，词条保留。
- 维护测量发现无变化的重复保存仍发布五张表。`FileLearner` 现在记录未保存事实：首次保存、新日期、主动选择、上屏和实际维护变更都需要发布；纯重复保存复用成功快照。加载保护始终先检查，发布失败保留待保存状态，清理和损坏行重试不被跳过。新增的无普通上屏主动选择、日期变更与重复保存测试均通过。以后新增持久化写入口必须更新该标记，避免漏存。
- Native 新增的 `LearningTestSupport` 只用于测试。读取真实已发布 generation；比较语音绕过前后学习内容时只排除发布代号，tick、日期和正文仍参与比较。历史 N2 夹具显式设置 2，未把主动选择断言改成被动选择或禁用纠错。

## 验证记录

所有 Cargo 调用从 `core` 执行，经过 `flock /tmp/lingxi-cargo.lock /tmp/lingxi-cargo-guard.sh`，每次编译/检查前验证可用内存至少 4 GiB。Release 产物分组编译，没有并行 Rust 编译。

| 检查 | 结果 |
| --- | --- |
| `cargo fmt --all --check` | 通过 |
| `cargo clippy --workspace --all-targets -- -D warnings` | 通过 |
| `cargo test --workspace --no-fail-fast` | 2295 通过、0 失败、10 个显式 opt-in 跳过 |
| 正式资源 `engine/l1_resources`，显式 `--ignored` | 2/2 通过：目标整句首选、正确输入与编辑召回 |
| 当前源码 `cargo build --release -p ffi -p cli` | 通过；原生测试链接本工作树实际 archive |
| 全量 `swift test --no-parallel`（包含 Debug 构建） | 通过；XCTest 1561 项含 28 跳过，Swift Testing 490 个报告项，0 失败 |
| Release 原生测试编译 | `swift test -c release -Xswiftc -enable-testing --filter SelectionPreferencePerformanceTests` 通过；未启用测量时按条件跳过 |
| 学习满容量 Release 验收 | 20K 用户词、50K 计数、100K 转移、40K trigram；两个显式容量测试通过 |

原始日志在合并清理时迁入主仓库忽略目录 `.superpowers/sdd/2026-11-12-l1-merge-cleanup/worktrees/`：原开发工作树的证据位于各分支名下的 `evidence/.superpowers/`，学习容量证据位于 `calendar-learning` 对应目录。开发分支原始提交另存 `session-branches.bundle`，临时修改另存二进制补丁；不必保留旧工作树即可追溯。普通全量测试的 opt-in 跳过不代替正式资源和容量测量；这些已另行显式运行。

2026-11-12 合并后补验：主目录具有独立工作树未复制的英文/emoji 正式资源，因此额外触发 `ffi/tests/real_resources.rs` 的实际资源检查。串行复现发现四项旧夹具失败：两项读取旧根 TSV、一项仅在首屏检查候选类型、一项假定小鹤启用纠错后仍无中文候选。修正为读取真实已发布表、在完整配置窗口检查类型、承认合法邻键中文候选，同时保留英文上屏及学习隔离断言。显式启用 `LINGXI_REQUIRE_REAL_RESOURCES=1` 后该目标 10/10 通过，FFI 严格 Clippy 和格式检查通过；生产代码及已测运行时代码未改变。相关日志另存合并清理目录。

## 正式资源与性能

机器：Apple M3 Max，36 GiB 内存，macOS 27.2.1 arm64。输入方案为全拼；每组 200 次预热、2000 次采样循环。计时使用测试代码中的时钟，生产引擎没有新增计时、网络或线程依赖。以下热路径不包含冷启动、文件冷缓存或模型加载。

| 资源 | 字节 | SHA-256 | 记录数 |
| --- | ---: | --- | --- |
| base.lx | 53270120 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` | 600000 entries / 434942 keys / 5459519 LM pairs |
| domain.lx | 38329568 | `f691f2eb7910d5e04130bca72ff517a1264a5eff40a06e2230067b330f3066c0` | 862255 entries / 841017 keys |

entries 是资源中的条目记录数，不能相加后冒充跨资源去重的汉字词语数，也没有把“89 万词库”当作未经验证的精确统计。

### 纯引擎（毫秒）

范围为 `Engine::handle_with_all_candidates`，包含候选生成，排除 FFI、Swift、面板与 AI。所有场景通过原有更严格的 P99 ≤5 ms 断言。

| 纠错 | 场景 | 按键样本 | P50 | P95 | P99 |
| --- | --- | ---: | ---: | ---: | ---: |
| 关 | 无用户词 | 6000 | 1.280333 | 1.545875 | 1.675584 |
| 关 | 领域前缀 | 24000 | 3.033084 | 3.612666 | 3.787750 |
| 开 | 无用户词 | 6000 | 1.441167 | 1.722250 | 1.831750 |
| 开 | 4096 条用户词 | 6000 | 1.428500 | 1.677292 | 1.748709 |
| 开 | 4 个挑战者 | 6000 | 1.434667 | 1.681708 | 1.729083 |
| 开 | 多读音 | 8000 | 2.735291 | 3.164500 | 3.392917 |
| 开 | 连续上屏 | 6000 | 1.567916 | 1.984375 | 2.170458 |
| 开 | 维护间隔 | 6000 | 1.461250 | 1.832333 | 2.011375 |
| 开 | 领域前缀 | 24000 | 3.419042 | 4.169291 | 4.392333 |

### 原生桥接与离屏生产渲染器（毫秒）

下表每格依次为 P50 / P95 / P99。桥接按键包含 Rust FFI 与 Swift owned copy；离屏首次候选直接调用生产渲染器，不经过真实 InputController / IMK / 屏幕事件链。L2 使用本地合成 provider 端口，只统计校验与应用，不包含模型推理或网络。每组候选/L2 各 2000 个样本，桥接按键为 6000 个，领域前缀为 24000 个。

| 场景 | 桥接按键 | 离屏首次候选 | L2 校验应用 |
| --- | --- | --- | --- |
| 无用户词 | 1.466542 / 1.800791 / 1.984000 | 2.628541 / 4.851209 / 6.192042 | 0.164292 / 0.222584 / 0.266584 |
| 4096 条用户词 | 1.500875 / 1.877583 / 2.087291 | 2.655833 / 5.205875 / 6.803500 | 0.169583 / 0.230791 / 0.269500 |
| 4 个挑战者 | 1.525125 / 1.907000 / 2.142417 | 2.675459 / 5.351833 / 7.634375 | 0.171625 / 0.226125 / 0.258583 |
| 多读音 | 2.818917 / 3.088458 / 3.189625 | 2.935125 / 4.142791 / 5.380167 | 0.184417 / 0.218333 / 0.242083 |
| 连续上屏 | 1.632084 / 1.976083 / 2.138500 | 2.787459 / 4.403583 / 5.163958 | 0.173292 / 0.212750 / 0.238834 |
| 维护间隔 | 1.496584 / 1.858584 / 2.006458 | 2.640333 / 3.870292 / 4.983250 | 0.171917 / 0.220125 / 0.247625 |
| 领域前缀 | 3.505083 / 4.231000 / 4.343375 | 3.036375 / 3.510083 / 5.063667 | 0.179041 / 0.204667 / 0.224875 |

最终九组纯引擎与七组桥接场景均通过。桥接按键 P95 ≤5 ms、离屏首次候选 P95 ≤20 ms、L2 校验应用 P95 ≤2 ms 的原有断言均未放宽。

初次严格测量中的维护 P99 5.230000 ms 与领域 P99 5.136208 ms 失败记录保留；分别通过跳过无变化发布、等排序组去重解决，没有只丢弃失败后挑选重复测量。领域最终行复用已通过的 `domain-grouped-prefix.json`，已核对其性能二进制 SHA 与最终构建完全一致；其余八组纯引擎为最终构建新测。

复现与原始证据保留在工作树忽略目录 `.superpowers/sdd/2026-11-11-l1-edit-dag/`：`run-final-checked-build.py`、`run-final-matrices.py`、`final2-verification-status.json`、`final2-native-linkage.json`、`final2-matrix-metadata.json`、两份 `final2-*-matrix-status.json` 与对应 JSON/log。六个 Debug/Release 实际测试二进制的链接新鲜度已检查，所有测量与最新归档/性能二进制散列绑定。

学习满容量额外记录：这是 L5 提交 `267366d3` 的合成上限夹具补充实验，不冒充最终二进制重测。夹具为 20K 用户词 / 50K 计数 / 100K 转移 / 40K 三元组，未读取真实用户记录；首次迁移 7 次的 P50/P95/P99 为 3.614292 / 3.632417 / 3.632417 ms；2000 次热查询为 0 / 42 / 42 ns，提交为 83 / 125 / 125 ns，同日更新为 0 / 42 / 42 ns。0 表示计时分辨率内，不是宣称零成本。40K 次 churn 后 interner 高水位为 86371 个 resident slots。迁移时间与按键热路径分别报告。

## 独立审查与裁定

Pi 原生只读 reviewer 对 `d661fb04` 到完整分支及工作区变更进行审查。最初报告错误地称 pass 缓存键和日历学习不存在，已要求核对真实源码并撤回这些错误。更正报告 `l1-final-independent-review.ea5ca7a1.md` 没有阻塞代码问题。

维护优化提交 `d9ca1b76` 另外由不同模型执行只读增量审查，产物 `l1-final-delta-review.md`。该审查直接核对 dirty-state、LoadBlocked 先行检查、主动选择单独保存、清理/发布失败重试、错日回拨、失效行计数和代回收，没有实质问题；它是增量审查，不冒充再次完整审计全部 DAG，也未独立重跑父会话的构建与计时。

同一增量审查席位随后审查 `38381d31` 的单文件前缀分组去重，产物 `l1-final-delta-review.2c517c43.md`。审查核对了旧身份元组、交错音节数、首条证明稳定性、无效词和 `f32::total_cmp` 对正负零及 NaN 位模式的处理，没有实质问题；性能改善由父会话实测，不由只读审查背书。

其“资源测试被 ignore”的观察由父会话实际传入资源目录、显式执行 2/2 通过解决，不把只读 reviewer 未运行构建当作构建成功的证据；报告示例中的冒号拼接路径不适用，实际环境变量是资源目录。构建、Clippy、正式资源和原生测试结论均来自父会话真实运行。审查不判断的物理 IMK 可见延迟及 main 合并，按下节保留边界。

## 未执行的部分与适用边界

- 原独立分支验收时未合并、推送或安装。随后按用户指令将已验收提交快进合并到本地 `main` 并归档清理本次开发工作树；仍未 push、安装、替换系统输入法或发布。
- 原生计时覆盖 Rust FFI、Swift owned copy 与直接调用的离屏生产渲染器，不经过真实 InputController / IMK / 屏幕事件链。未注册或切换新的系统输入法执行物理按键验收，不能据桥接结果断言安装版完整按键处理器或屏幕候选可见延迟已经达标。
- 未执行 Windows/iOS 原生构建、真实外部 AI 服务或跨硬件性能认证。L1 实现不依赖 AI 服务。
- 编辑召回是有界的一次编辑，不是任意多错的穷举；跨音节编辑证明不能在内部部分提交。双拼新编辑族不在本次范围。
- v1 根学习文件作为兼容/迁移证据保留；新 manifest 存在时不从这些旧文件回退。

## 提交索引

以下为本报告提交前的实现、测试与设计提交；报告自身的提交见最终 HEAD。

| 提交 | 内容 |
| --- | --- |
| `2927b962` | docs(core): draft bounded edit DAG design |
| `d521d34e` | docs(core): record approved L1 implementation plans |
| `ba50e590` | feat(core): inject idle-safe learning dates |
| `e2d6b8e2` | feat(pinyin): add bounded one-edit spans |
| `ebff0da9` | feat(learning): decay heat by injected calendar day |
| `3dccae61` | fix(learning): preserve commit heat during day migration |
| `f54f0f97` | fix(learning): unify dated heat ownership |
| `42006c75` | feat(learning): make heat decay follow injected calendar days |
| `2bbbce3b` | feat(engine): preserve normal paths during correction |
| `c1c8ec60` | fix(engine): consume corrected prefix keys accurately |
| `8b73b73f` | feat(learning): decay sequences and expressions by date |
| `a93609e5` | fix(engine): retain complete missing-key word proofs |
| `e2ceeff6` | feat(engine): enable approved local learning defaults |
| `f8b94f81` | feat(learning): add calendar preference expiry |
| `f699529a` | fix(learning): preserve preference expiry on challenger use |
| `2eec64b1` | feat(macos): inject UTC learning dates on activation |
| `58f91ab6` | refactor(engine): reuse candidate ordering work |
| `ac811d2e` | test(ffi): preserve intent with local correction defaults |
| `ceea49d6` | feat(learning): persist dated evidence in generations |
| `ae4372e6` | refactor(engine): sort only the strongest text proofs |
| `267366d3` | test(learning): cover date rollover and bounded migration |
| `3ff7cd1d` | fix(engine): complete bounded local sentence conversion |
| `a492dc0f` | fix(learning): retire superseded snapshots safely |
| `6abd21a8` | test: validate generation-backed host learning |
| `8caaba61` | test(macos): validate generation-backed learning |
| `d9ca1b76` | fix(learning): skip unchanged snapshot publications |
| `c4944dd2` | test(ffi): measure correction latency explicitly |
| `38381d31` | refactor(engine): deduplicate sorted prefix proofs |
