# 本地跨上屏上下文候选评分

**日期：2026-11-10。状态：实施设计；生产启用取决于本规范的封存验收，不代表已经交付。**

本设计落实用户“先研究测试，再按验证得分形成 spec 并实施”的授权。下列模型、阈值、首版 macOS 范围和保守拒绝条件是实施者根据实验作出的选择，不冒充用户逐项指定的决定。

## 1. 目标与不做什么

减少用户因同音歧义而按数字选词的次数。使用 Lingxi 自产上屏历史，为当前**真实 L1 候选**提供异步、仅本机的 L2.B 首词置换证据。

- L1 原样即时返回；模型加载、上下文编码、评分都不进入 Track A。
- 仅稳定移动一个既有完整候选至首位，原首选和其余候选相对顺序保留；显示既有 AI 星标。
- 不生成词、不补词库、不重排整个列表、不改写已上屏文字、不调用 `SentenceScorer`。
- 首版只接 macOS；Rust 决策契约保持跨平台。iOS 的模型资源、内存和宿主接线不在本次交付内。
- 仅 `ai_master_enabled && l2_enabled && provider=local` 可运行；不自动开启 AI，不在 cloud 模式暗中增加一次本机评分，不因模型缺失回退云端。
- 模型失败、未知字符、无上下文、过期或未通过门禁时，保留 L1。现有云端、L2.A、L3、L4 行为不变。

“起床→la→啦”是已观察到的可行例；“参考→shili→示例”仍未解决。后者不能靠白名单、降单例阈值或添加词条补绿；两个词都合理时系统应拒绝强制置换。

## 2. 研究结论与证据边界

### 2.1 固定候选与原生运行时

实验使用同一设备、上下文和真实引擎候选池。原创 `hand-200.tsv` 按源句哈希分为 calibration 154 例、final 163 例；final 尚未评分。154 例来自 92 个源句，不是 154 个独立来源。定向开发集 26 例；LCCC 706 例只作诊断，因模型训练数据包含 LCCC，不能充当无污染验收。LCCC test 2771 例不解封。

25M 图在官方 Swift ORT 1.24.2 原生探针中已加载并评分。M3 Max / 36 GiB 上完整上下文 Top-12 校准评分 P50/P95/P99 为 2.72/4.01/4.43 ms；这不是产品按键到候选可见延迟，也不是其他设备的性能保证。单进程最大 RSS 106,479,616 bytes，peak footprint 91,816,512 bytes，不能仅凭 30.8 MB 权重推算运行内存。

Python 与 Swift ORT 即使版本号均为 1.24.2，仍未通过分数 `1e-4` parity。16 个显式输入张量逐字节相同，但运行库 build commit 不同，根因尚未证实。原生 Swift 输出作为本次产品策略的评测来源；禁止放宽容差后声称数值等价。

### 2.2 旧试验策略不是最终授权策略

旧策略：25M、Top-12、与原首选同字长、逐字 log-prob 求和、beta=0、仅要求优于原首选 1.5。

| 数据 | L1 正确 | 旧策略正确 | 首选变更 | 救回 | 弄坏 | 变更后仍不符目标 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 原创 calibration 154 | 127 | 144 | 19 | 17 | 0 | 2 |
| 定向开发 26 | 13 | 21 | 12 | 8 | 0 | 4 |

“弄坏”只计原首选正确而变更后错误；**0 次弄坏不等于 0 次错误置换**。目标标注不符也不自动证明另一个词在语言学上不合理，但它不能算成功。

8M 旧策略 calibration 为 143/154、18 救回、2 弄坏。25M−8M 的源句聚类 bootstrap 准确率差为 +0.65 pp，95% CI −1.35 至 +3.05 pp，不能宣称 25M 总体更准。选择 25M 是本次桌面实现决定，不是模型冠军结论。

完整上文优于只用 `last_commit`：旧固定策略下 full / last_commit 在 calibration 为 93.51% / 91.56%，在定向开发集为 80.77% / 61.54%。不能把完整上下文退化成只传最后一个词。

### 2.3 2026-11-10 修订：全竞争者间隔与上下文增益

为落实“存在同样合理的竞争项时不强制置换”，增加两个确定性条件：最佳分必须胜过**所有可比较竞争项**，而非只胜过原首选；完整上文必须给本次替换带来相对于空上文的正向偏好增益。

在 calibration 上公开比较固定网格 `1.5, 2, 3, 4, 5`，不使用 final 调参。全竞争者间隔 + 正向上下文增益的结果：

| 间隔 | 正确/154 | 变更 | 救回 | 弄坏 | 变更后仍不符目标 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1.5 | 142 | 16 | 15 | 0 | 1 |
| 2.0 | 141 | 14 | 14 | 0 | 0 |
| 3.0 | 137 | 10 | 10 | 0 | 0 |
| 4.0 | 135 | 8 | 8 | 0 | 0 |
| 5.0 | 135 | 8 | 8 | 0 | 0 |

首版冻结 **2.0**：网格中 calibration 无错误首选变更且救回最多的值。定向开发集该策略为 18/26，7 次变更、5 次救回、0 次弄坏、2 次变更后仍不符目标。不能隐去这两例，也不能声称已满足所有定向意图。

代价是相对旧策略少救回 3 个 calibration 案例，需要完整/空上下文两遍评分。逐例相加已有原生记录的两臂耗时，calibration P50/P95/P99 为 4.82/7.17/7.83 ms，定向开发集为 5.18/10.38/13.17 ms；这是已有记录的离线合计，**不是新策略产品端到端实测**。模型加载、队列、交付和 UI 时间需另测。

这些信号都来自同一模型，不能伪称两份独立语义证据；零观察错误的小样本也不保证真实错误率为零。生产 admission 必须经过 §8 的独立封存验收。

**基准标签口径**：每例在封存前已有一个固定 `gold target` 文本，正确性只按所选 L1 候选与该文本精确相等计；替换任一非 gold 候选都计为本轮未救回。`gold target` 不在实际 Top-12 时，该例仍进入全体准确率分母且不能被这项策略救回。该指标是对预先标注目标的命中，不声称所有不匹配词在自然语言中都错误，也不额外人工接受未标注的同义候选。若人工审查发现标签本身无效，须在 final 解封前修正来源/分区与评测版本；不得看 final 分数后改标签。

### 2.5 本地水杉仓库参考

用户提供 `/Volumes/TBU4/Github/msime`，本次读取的 HEAD 为 `a1ad987fdd0b5c74559058bb90485a814acbaf8d`。根许可 GPL-3.0，`msime-onnx-rerank` 继承 workspace 许可；**不链接、复制、移植或执行该仓库实现和脚本**，仅参考文档中的架构取舍与公开资源身份。

`resources/rerank-model.lock.json` 的 rerank-v2 25M/8M 图及 vocab SHA 与已经实验的资源一致，故不是发现了另一个未测的新模型。其“固定窗口后再过滤字长”“上屏上下文在后台编码”等设计与本方案相符，但其同步 Rust/原生后端边界、静态分混合和整句池策略不直接适用于 Lingxi。本次 beta 仍为 0，不照搬其排序策略。

### 2.6 Builder check 裁决（2026-11-10）

独立 builder check 提出四个会影响实现的缺口，均以下述明确规则关闭，不需要改变用户已授权范围：

1. **实际模型评分是否同构**：只写 1.24.2 不足。生产必须固定使用原探针的官方 C API XCFramework zip checksum `f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54`、runtime build commit `3ba85bd`、CPU provider、`SetIntraOpNumThreads(1)`、`ORT_ENABLE_ALL` 与相同 tensor、tokenizer、prefix-caching 和 `sum(log_prob)` 算法。产品代码完成后先对 calibration 154 和 directed 26 用生产 scorer 重放：所有有效 candidate 分数绝对差 ≤ `1e-5`，并须逐例保持最佳项、全竞争者 margin、上下文 gain 符号及是否准入完全相同。任一不符则停止；先定位并令生产路径逐项同构，或只用 calibration 诊断、重新冻结参数并修订 spec/plan，禁止运行 final 后再修。
2. **数值来源信任**：本功能威胁模型信任随 macOS app 签名交付的 Lingxi Swift/ObjC++ host code；不防止同进程任意代码执行或被攻陷的 native provider。生产只能在 `AIL2ProviderDispatcher` 冻结为 local 且选择内建固定模型 scorer 时构造私有 score-delivery 类型；cloud/通用 `AIL2ProviderRawResult`/Apple FM 无此构造器或 encoder。Rust kind6 仍独立核对 pending local、profile 与 stamp/context/candidate hash，只保证协议隔离与损坏/误路由 fail-closed，不能伪称其密码学认证了模型推理。若实现不得不暴露通用构造器给外部 Provider，kind6 不上线。
3. **统计复现定义**：calibration 与 final 都按 source cluster 做 paired case-weighted bootstrap：先按稳定 source ID 词典序排列；NumPy 2.5.4 `default_rng(20261110).multinomial(n_clusters, uniform_weights)` 生成每轮 cluster 频数，完整保留每个抽中 source 的全部 case；每轮分别用重复计数乘各 case 正确指示值，除以该轮实际加权 case 总数，计算 reranked accuracy − L1 accuracy。10,000 轮、双侧 percentile 95% CI、linear quantile。报告另附 cluster 数、每簇 case 数、随机种子、numpy 版本和代码/hash。所有标签与配对在解封 final 前冻结。
4. **指标分母与 wrong→wrong**：采用本节前述单个精确 gold target；总准确率分母为所有固定案例，包括目标在候选外的案例。对每例定义 `rescue = !baseline_correct && reranked_correct`；`break = baseline_correct && !reranked_correct`；`wrong_changed = changed && !reranked_correct`（因此 wrong→wrong 被单列，且不与 rescue 混淆）；`changed` 是首候选文本改变；`accuracy_when_changed = rescued / changed`，分母0时记 N/A。并列 gold 语义、模型分数不能决定标签；集内外的语义有效性不外推。

### 2.7 2026-11-11 修订：产品同构回放的完整批次冻结

Task6 独立审查后，接受先冻结当前严格合法候选窗口，再由独立原生探针对**完全相同的完整批次**重算参考分。量化图依赖批次，禁止切片历史大批次分数冒充较小批次参考，也不要求 batch/singleton 不变性；同集合排列映射测试仍采用 `1e-5` 容差。保留两次不等输入比较的失败诊断，不把它们写成生产数值错误或成功 parity。

当前 calibration154 + directed26 共159例可评分，21例（3 Engine 不合格、18整窗 OOV）保留全部准确率分母；2,004个候选臂逐值差为0，实际 Rust 策略逐例一致。当前 calibration140/154、13救回/0弄坏；定向集17/26、4救回/0弄坏/2次变更仍不符目标，取代旧研究百分比作为本次产品回放结果。稳定 source ID 固定为原始 `hand-200.tsv` **完整记录字节的 SHA256**，不是独立 case hash；calibration92簇，39×1+44×2+9×3。上述仅为校准证据，不授予 final 或生产 profile 权限。

原校准报告 `docs/eval/2026-11-10-local-context-reranker.json` 与 `-manifest.json` 保持字节不变；后续仅离线工具错误处理/测试补修的代码身份和验证另记 addendum，并在 final 冻结时链接。不得用补修重写历史结果或偷偷重跑已封存 final。

## 3. 模型与交付身份

首版固定 25M / 8x448 / rerank-v2，ORT 图 CPU 执行。使用原生探针的官方 ORT 1.24.2 C API XCFramework：SwiftPM binary zip checksum `f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54`，记录 runtime build commit `3ba85bd`；Session `SetIntraOpNumThreads(1)`、`ORT_ENABLE_ALL`。8M 不同时作为自动 fallback，避免变成两套未经共同验收的策略。

| 文件 | bytes / SHA-256 |
| --- | --- |
| `lm_step.ort` | 30,834,960 / `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f` |
| `model.json` | 954 / `fdeb4f150fd6a9f937b130ccef4f3248436a9b783202e125fd0a2d1fe3661283` |
| `vocab.json` | 85,613 / `d7fb2e70de9f0c2c65b822a8fbf604655bfef6d0dcd8f1975d73f1cd5ea7f038` |
| `NOTICE` | `e120d424d4d7d8cc006c7adcd02a748e83a07cdae8f35f31fefd431e56168d1e` |

权重 Apache-2.0 的授权与训练语料署名须随包保留；不把模型仓库整体 GPL 授权误写为 Apache。ORT 保留 MIT 及 ThirdPartyNotices。

模型资源与 ORT 仅进入 macOS 的 platform-only target/签名包，不进入 Rust、iOS shared target 或共享 UI。资源清单记录固定 URL、大小、hash 和许可证；构建时显式准备，输入法运行中不下载。模型缺失/不匹配则 unavailable，L1 不受影响。下载归入全新空目录，不执行下载仓库脚本、不用 `trust_remote_code`。

**2026-11-10 修订（Task4 资源构建边界）**：模型准备是显式离线步骤；`build-input-method.sh --local-context-model DIR` 明确选择校验并复制固定资源到 `Contents/Resources/LocalContextModel`。未传此参数仍可构建完整 L1-only 包，运行时模型为 unavailable；不得从工作目录/cache 自动捡取或运行时下载。显式指定目录后，缺文件、hash/许可不匹配必须使本次打包失败，不能悄悄降级为已包含模型。Task7 若准入，报告须区分已携带核验资源的功能包与 L1-only 包，不能把后者声称为本地模型交付。

**2026-11-11 修订（终审打包闭环）**：当前 macOS 可执行文件不论是否携带权重均静态链接固定 ORT，因此每个新构建包必须携带并校验固定的 ORT MIT 与 ThirdPartyNotices；模型权重仍仅由显式参数选择。资源验证器只登记准确的 ORT 许可路径及 `LocalContextModel` 八个既定文件路径，不允许任意 JSON/ORT/子目录文件。出现模型资源时必须按仓库内固定清单复核完整包，不能信任包内自报 hash 或仅通过文件名放行。新发包缺失/损坏许可、模型残缺/错 hash、未知相邻资源均拒绝；保留现有符号、签名、资源 seal、clean-tree 与 receipt 门禁。测试须实际驱动资源复制与 bundle 验证（真实 Mach-O/原创夹具或显式固定离线资源，不运行推理），覆盖 L1-only、携带模型、篡改/缺失/未知文件；不得为了补打包测试重跑 final。此修订仅修复交付路径，不改已冻结数值代码、模型、策略或原校准/final 证据字节。

## 4. 评分与拒绝算法

### 4.1 请求输入

1. 复用 Rust Scheduler 的 local L2 请求；不增加第二个调度器、击键任务或第二条候选结果流。
2. Rust 从当前 Engine 重建 preview，先选完整剩余 raw span、非 Raw/Completion 且可由本地读音严格核验的候选，取**前 12 项**；再按原首选的 Unicode scalar 字长过滤，不用后续项补足窗口。
3. 原始 L1 index 与 preview index 不等同；每项携带既有 source digest / span / syllables。原首选本身不在合法 preview 时，不做置换。
4. 原首选长度限 1–4 个 Unicode scalar，是本次校准数据覆盖的范围。少于两个合法可比较项则无建议。
5. 取 Scheduler 已持有、请求 stamp 绑定的自产 ContextRecord，按原顺序拼接，再加本次已选择 prefix；按模型窗口取末尾最多 64 个 Unicode scalar。保留标点，不仅取末词或末尾 CJK 段。空上文不置换。不能自行读取宿主整篇文档、剪贴板或系统输入历史。
6. tokenizer 映射以固定 vocab/模型元数据为准。候选有未知字符时不授予置换权；上下文不支持的字符沿已验证编码契约处理，不能静默改成另一套分词方式。

### 4.2 确定性策略 `local-context-v1`

对同一有序候选集合取得完整上文分 `s[i]` 与空上文分 `e[i]`，均为候选逐字 log-prob 求和，不加静态引擎分、长度均值或 EOS/标点补全分。

- `b` 是原 L1 首选；`j` 是合法同字长候选中最高 `s` 项，同分保持原序。
- `j == b` 时返回 none，不重复插入、也不为体现模型存在而加星。
- `s[j] - max(s[k], k != j) >= 2.0`。
- `(s[j] - s[b]) - (e[j] - e[b]) > 0`。
- 所有参与值必须有限，数量及有序 candidate source 身份必须完整对应；不允许缺竞争者、重复项、NaN/Inf 或对任意外部文本打分后冒充当前候选。
- 任一条件不满足返回 none；符合仅产生一个 L1 index 的置换提案。不会自动补充失败目标。

上下文增益说明“本次替换确实受上文支持”，竞争间隔是模型内歧义过滤，二者都不是正确率概率。阈值是这个模型/hash/runtime/policy 的校准值，不跨模型复用。

首版不复用跨请求 KV/prefix 缓存，避免当前未解决的增量漂移及过期上下文状态问题；单请求内允许共享只读上下文初态。要增加跨请求缓存，必须另有全量等价测试和内存收益测量。

## 5. Rust / Swift 契约与权限

### 5.1 Local-only 证据通道

新增有界的本地数值结果类型，不塞入 `model_confidence`、自然语言 decision、supplement 候选或 cloud JSON。内容含完整请求 stamp、固定模型/策略身份、按请求顺序的 candidate source digest、完整/空上下文分和实际模型输入 context digest。

Swift 原生 scorer 是可信的模型计算边界，外部 Provider 输出是不可信边界。**同进程数值结果不是密码学证明；Rust 不能独立重跑模型验证“这些分确由该模型算出”。** 可验证的是：本机 dispatch 来源、当前 pending privacy=local、模型注册身份、请求/上下文/候选绑定，以及由 Rust 重算的策略。云端 decoder/通用 Provider 不得构造或解析本机授权对象。

复用现有 C ABI 的粗粒度 process/deliver，不新增 Rust 网络/系统/时钟/线程或原生模型依赖。为 local scores 使用独立 result kind；旧 kind 和 cloud payload 布局不变。Rust 只在当前 pending local 请求、启用 profile 与身份匹配时接收。cloud 结果即使含同名分数字段、local kind 或自称模型 hash，也必须拒绝。

**2026-11-10 修订（Task3 注册映射）**：复用现有 `ModelIdentity` 的三个字段，固定 `provider_revision = "onnxruntime-1.24.2-cpu-3ba85bd"`、`model_revision = "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f"`、`prompt_revision = "local-context-v1"`（此处既有 prompt 字段承载数值策略版本，不引入模型 prompt）。numeric `policy_version = 1`。任一未知值拒绝；资源/ORT archive 的完整 checksum 仍由 §3 的清单和原生加载边界核验，不把这三个字符串冒充运行库证明。

preview wire 的结构硬上限扩大到 12；**实际 cloud 请求最多 8 项（一整行首行候选；2026-12-16 由 5 调至 8）**，不改变既有授权 `fieldScope`、prompt 数据量或 cloud 策略。既有 Apple FM adapter 同样最多 8 项，与共享 CloudCodec 一致；本次生产 local 注入点替换为原生 scorer。Swift/Rust decoder、encoder、owned-byte budget 与 fixtures 同步更新，超限拒绝。当前通用 delivery 为 schema4/kind5；独立 local score kind 分配不复用该布局。

### 5.2 本地决策，不伪造旧风险证据

现有 `l2_promotion.rs` 的短词策略依赖本地规则与生产尚未测量的 RiskSignal，不能通过注入测试 calibration 或把 Unmeasured 改成 MeasuredClear 来绕过。

新 `local-context-v1` 是独立、明确校准的本机统计策略：Rust 执行 §4 以及以下共同门，不伪造 LocalRule、语义解释或独立线索数，也不修改 cloud/旧规则分支。其 profile 绑定模型/hash/policy/runtime 和封存报告；未通过 §8 时 profile 为未准入，生产不能落地。

共同门：AI 配置启用、本机请求来源、secure/sensitive-target gate 通过、准确的完整拼音/跨度/候选身份、有效非空自产上下文、完整 stamp/revision 相等、deadline 未过期、未导航冻结、当前状态尚未置换、无用户明确选择偏好冲突。隐私或风险状态未知则拒绝，不制造测量值。

**2026-11-10 修订（Task3 隐私边界核对）**：平台敏感输入判定归 Swift 现有 `InputPrivacyPolicy` / `lastPrivacyDecision`；Rust 没有独立的 sensitive-target 传感状态，不新增通用风险注册表，也不将 `promotion_risk_sensitive::Unmeasured` 改成 clear。Task3 核对现有 secure、自产上下文、当前 local 配置与完整 pending 身份；这不单独证明平台敏感门通过。Task5 对新 native local 链路必须在请求交给 scorer、回包交给 Rust、readiness/apply 前复核当前可信平台策略：完整策略缺失、目标未知、`privacyAllowsAI != true` 或 secure 均拒绝；策略变化同步撤销 native 请求资格并经现有 reset/失效路径清除 Rust pending/readiness，不得只取消 Swift task。复用同一宿主隐私事实源，不把 `secure == false` 当成敏感状态 clear。上述全链测试通过前 profile 不得准入。

通过后构造现有 pending promotion 并复用 readiness/apply/stable projection；不直接改 Engine 候选排序、不持久学习模型排名。用户实际选择仍走既有 Engine/Learner 流程，模型计算本身不记录选择。

## 6. 宿主执行、取消与展示

- 使用现有生产 envelope dispatcher 的 local provider 注入点；不启用 fail-closed `AIL2ProviderSeam` 形成另一条流，也不改旧 V1/V2 ProviderRouter 为平行调度器。
- **2026-11-10 修订（Task5 原生身份路由接缝）**：既有 Rust wake 按 `local_model_identity.is_some()` 把所有带身份的 Local 请求送往旧 CandidateChangedV2→RankRequest，与 §5.1 原生精确身份注册冲突。仅对 §5.1 精确注册的 Local 模型，复用既有 `start_cloud_l2`（历史名称，实际按 config.mode 决定 Local/Cloud）与 kind27 envelope 路径；身份判定复用 Task3 同一注册谓词，不复制 magic strings。无身份 Local、Cloud 及其他 versioned Local 身份的既有路由不变。该分流只决定请求通道，不授予 kind6 落地权限；profile=false、strict proof、隐私、完整 stamp、readiness/apply 门均保持，禁止用清空身份或旧 Rank adapter 规避。
- 模型 Session 创建与 Run 在非 MainActor 的串行执行边界；按键 callback 不同步加载资源或等待 actor。
- 复用 Scheduler debounce 和请求 deadline，首版不调整全局计时策略。只允许一个物理模型调用；取消后若 ORT 尚未退出，不启动第二次 Run。超时/取消立即撤销结果资格，物理返回后才释放 slot；新输入不排出无界待办队列。
- ORT 1.24.2 Swift 封装缺 Bool tensor 的公开枚举，采用小型 macOS-only Objective-C++ 桥直接调用同一官方 ORT C/C++ API；不做 Bool→UInt8 偷换，不引 Rust unsafe。桥只管 Session/Tensor/Run 和错误，不承载排序策略。
- 输入、focus/activation、provider/config/privacy/context revision、导航、停用、secure-input 变化均按既有机制取消或拒绝旧结果；禁日志输出上下文、候选、分数向量和凭据。
- promote-only 无 supplement 必须正常消费投递终结 effect，再读取 readiness；空 overlay 仅表示“不新增 L2 token”，不得在 Swift 提前 `continue` 导致置换丢失。readiness 不存在时仍不改 UI。
- **2026-11-10 修订（全量回归发现）**：普通合法零候选 / none 同样发送现有 kind28 空 overlay 终结 effect，使宿主清除对应 pending 后才能重放已保留的同输入 follow-up；不注册 token、不置换 L1，不把无 effect 当成功终结。此修复前移到 Task2，避免扩大 preview 时掩盖既有空结果生命周期缺口。
- 保留旧首选，星标、选择映射、鼠标/键盘导航、上屏、撤销与用户偏好 veto 都复用现有展示投影。

## 7. 最小改动面和取舍

必须触达：Rust `format` preview/wire 上限与独立 numeric kind，`ai` 的纯评分门和类型，`ffi` 本地请求/结果绑定及 promotion，Swift AIHostBridge 编解码和原生 local provider、dispatcher 注入、PredictionCoordinator promote-only 处理，macOS Package/构建资源/许可证及对应测试。

不为评分抽象通用模型管理框架，不实现在线下载、模型切换 UI、Rust ONNX adapter、多模型 fallback、跨请求缓存或全候选重排。

该设计更难之处：两个评分臂增加算量；只看 12 项和 1–4 字会漏掉窗口外/不同字长目标；严格 margin 减少触发；双语 ABI 与桥接增加维护成本；完整上文必须在 Scheduler/dispatch 端绑定，不能只复用当前以 `last_commit` 核验 quote 的旧逻辑。选择这些限制是为保持可验证和低侵入，不把限制藏成已完成能力。

## 8. 验收与启用

### 8.1 TDD 和行为验证

- 纯门：固定窗口后同字长过滤、1–4 字、与所有竞争者比较、阈值边界/并列、正向上下文增益、空上文、NaN/Inf、数量/身份不符、原首选不合法、模型/策略不匹配。
- wire：12 项可解码、13 项拒绝、cloud 8 项可解码、9 项拒绝、旧 payload 不被误解释、cloud 提交本机 evidence 拒绝。
- FFI/集成：stale 任一 stamp、focus/privacy/config/context 变更、deadline、导航冻结、人工选择偏好、重复投递、只置换一次、无 supplement 的 readiness/apply。
- 原生：真实 25M 图、vocab/hash/NOTICE、Bool tensor、未知候选字符、加载失败、取消时物理 slot、输入期间持续 L1 可用；确定性 toy fixture 不含第三方词库条目。
- **2026-11-10 修订（Task4 测试资源边界）**：不依赖真实权重的输入/错误/取消/toy 测试默认必跑。只有实际模型/真实资源复制等测试由测试专用 `LINGXI_LOCAL_CONTEXT_MODEL_DIR` 显式选择；未设置时显示具名 skip，不要求普通 L1 CI 下载权重。该变量一旦设置，空值/目录缺失/校验失败必须失败，不能转为 skip。Task4/Task6 正式验证命令必须设置到已核验目录并确认这些用例实际运行，不能把默认跳过冒充通过；生产加载不读取此测试变量。
- 复用既有全拼/小鹤双拼完整 span 证明；回车上屏仍用 raw_input。
- Rust/Swift 新业务逻辑分别测覆盖率 ≥80%；不将 ORT 供应商二进制算入覆盖率。运行 workspace 与相关 macOS 回归，失败如实记录。
- 生产 C API scorer 对 calibration 154 + directed 26 做同构回放：分数逐项绝对差≤`1e-5`，且每例 winner、all-rival margin、context-gain sign、admission 完全相同。必须在 final 解封前完成；任何不符均阻止 final 与产品启用。

### 8.2 封存 final

在模型/hash/ORT 构建、§4 策略与实现代码冻结后，才对原创 163 条 final 运行**一次**产品同构评分。保留清单、源句分组和 hash；不把 final 用于调阈值。若失败，报告失败，本轮不以重跑后挑优成绩替代。

**2026-11-11 修订（证据链与准入测试）**：Task6 控制器正式记录完成后才能开始 final。运行前以新目录/排他创建预留不可覆写输出，冻结完整当前批次资格规则、模型/运行库/词库/代码/标签/来源映射与 final 输入 hash。部分失败不得静默重跑。Task7 使用独立 `docs/eval/2026-11-10-local-context-reranker-final.json` 与 `-final-manifest.json`，链接原校准清单和补修记录，保留 Task6 字节不变。记录评分前代码 hash，与通过后仅 profile 准入/必要 `cfg(test)` 测试接缝修改的 hash 分开；不因此重跑 final。若准入常量变 true，未准入测试必须仍能显式覆盖 false，不得删除/弱化该断言；若 final 失败则避免无必要的准入测试接缝修改。

首版准入条件：final 相对 L1 净救回 >0；baseline-correct breaks=0；源句聚类 bootstrap 的准确率增益 95% CI 下界 >0；目标候选有无、wrong→wrong、wrong_changed/changed、每次变更正确率都独立报告。后两项不是“0 弄坏”的别名；必须连同已知定向开发集的 2 次不符目标披露。此为小样本、显式开启 L2 的首版准入，不是对真实误置换率的统计上限保证。

若未通过，生产 profile 仍未准入，保留 L1；评分/测试基础可保留但不能宣称用户需求已交付。若通过，现有 l2_enabled 仍默认 false，只有用户明确选择 local 并启用 L2 才激活该 profile。

### 8.3 性能与实机

分别报告冷加载、完整/空上文评分、Rust 校验与 apply、按键到 L1 可见、按键到最终置换的 P50/P95/P99，附设备、候选数、上下文长度、样本数与内存峰值。

沿用 P95：按键处理 ≤5 ms、L1 首次可见 ≤20 ms、校验应用 ≤2 ms、本机评分尽量 ≤30 ms。评分不达预算就拒绝本轮，不延迟 L1。没有真实 IMK 打字/目标设备测量不能声称产品性能验收完成。替换已安装输入法 bundle 必须另外获准，不能把 worktree 测试授权当作安装授权。

**2026-11-11 修订（非安装开发包验证）**：可使用既有脚本明确支持的 `--app-only --allow-dirty --dist NEW_IGNORED_WORKTREE_DIR --local-context-model VERIFIED_DIR` 构建 ad-hoc 签名开发包，独立核验固定模型/许可与严格资源 seal。输出必须为当前 worktree 内的新忽略目录，不修改已安装 bundle、不执行安装、不创建提交、不绕过既有资源/release/receipt 门禁；无有效匹配 receipt 不使用 `--no-build`。dirty 开发包不等于生产发布或 reusable receipt，更不证明 IMK 实机性能。

## 9. 实施顺序

1. 将研究聚合结论及冻结策略写入可复现报告，完成本设计 builder check。
2. 按 writing-plans 写详细计划。
3. TDD 实现独立 Rust 数值策略及拒绝条件，再做 wire/source binding。
4. 接原生 ORT local provider、资源和生产唯一 dispatcher，修 promote-only 投递；各阶段独立红绿测试与 review。
5. 产品同构校准回放，冻结实现后解封 final；按 §8 决定 profile 是否准入。
6. 实机测量与安装授权独立处理；不自动 commit、push、合并或安装。
