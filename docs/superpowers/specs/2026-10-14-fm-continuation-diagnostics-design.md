# Foundation Models 续写失败诊断补充设计

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - **已覆盖 / 失效**：独立续写（旧 Continuation）诊断结果不得再定义当前联想区（Association）的 UI/Tab 行为；旧「续写窗口」验收不再适用。
> - **继续有效**：仅保留 Provider 可观测性与失败分类（throw/parse 分层）经验中与 1018 spec 不冲突的部分。
> - 本文历史身份与修订记录保留；不得据此实现独立续写区域。

状态：**草案，待用户批准**；2026-10-14 用户选择仅做 throw/parse 分层，不锁定 Apple SDK typed throw cause。
日期：2026-10-14。
范围：仅提出测试侧诊断设计；本文不构成实现、构建、测试或 native 测量授权。
工作目录：`/Volumes/TBU4/Workspace/Lingxi-fm-quality-impl`；下文路径均相对此目录。

## 1. 背景与证据边界

原 production frozen baseline 共 30 次：1 pass / 29 fail / 0 fallback。
其标签为 anchorRepeat 23、topicMismatch 17；多标签可重叠，不能相加作为失败例数。
原 dev baseline 共 24 次：1 positive / 19 semantic fail / 4 fallback，backendErrors 4。
两个 native 候选各 24 次：prefix 正例 7/20，columns 正例 3/20。
二者均 safeAbstain 0、backendErrors 3；没有 winner，不能据较高正例数提升生产版本。
这些是历史测量结果，本文没有新增调用，也不把 runner 完成视为质量通过。

可核对的证据位置：

- `.superpowers/sdd/2026-10-14-fm-continuation-quality/baseline-report.md:24`：baseline 结果表。
- `.superpowers/sdd/2026-10-14-fm-continuation-quality/baseline-report.md:33`：多标签及 errorCode 汇总。
- `ignored.local/fm-baseline-artifacts/baseline-frozen-baseline-01f90ca106d3/records.json` 与同目录 `aggregate.json`。
- `ignored.local/fm-baseline-artifacts/baseline-dev-baseline-5ea2b995feeb/records.json` 与同目录 `aggregate.json`。
- `ignored.local/fm-candidate-artifacts/candidate-prefix-v1-20261014/records.json` 与同目录 `aggregate.json`。
- `ignored.local/fm-candidate-artifacts/candidate-columns-v1-20261014/records.json` 与同目录 `aggregate.json`。

逐例记录显示：dev code 1 出现在 D11、D22、D23、D24；两个候选均出现在 D22–D24。
D22–D24 为负例；这一集中分布只是相关性，不证明安全拒答、guardrail 或任何 SDK 抛错原因。
已有 raw replies 已清理；不能从剩余 labels、长度或 errorCode 恢复历史语义原因。
历史 aggregate 内的身份字段不在本文复制；不抄录任何实际哈希值。

## 2. 已确定的实现事实

`apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift:6` 的 BackendObservation（6–10 行）仅有 availability、returnedReply、threw。
它能区分观察到抛错与观察到返回，但没有记录具体错误类型或实际进入 respond 的独立标志。
`apple/macos/Tests/TrackBTests/NativeQualityRunner.swift:144` 定义 PhaseRecord（144–153 行）。
`apple/macos/Tests/TrackBTests/NativeQualityRunner.swift:274` 构造记录，仅保存 caseID、round、outcome、allLabels、errorCode、unicodeCount、duration、stamp。
因此现有持久记录不含 returnedReply、typed throw cause 或 parser 的明确终态。
`apple/macos/Sources/AIProvider/AppleFoundationModelsProvider.swift:60` 将 backend throw 转成 nil。
`apple/macos/Sources/AIProvider/AppleFoundationModelsProvider.swift:65` 的 guard 将 nil reply 与 parseSuffix 返回 nil 都折叠为 providerFailure；code 1 不能单独区分二者。
`apple/macos/Sources/AIProvider/AIProviderPrompt.swift:68` 的 parseSuffix 先 trim，再拒绝空串或超过 4096 UTF-8 bytes。
`apple/macos/Tests/TrackBTests/ContinuationQualityTests.swift:61` 的 passes 只对 suffix 做 topic 字面 contains。
`apple/macos/Tests/TrackBTests/ContinuationDevelopment.swift:99` 的 developmentPasses 同样只在 suffix 中匹配非空 topic literal。
`apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift:77` 起独立累加标签，标签不是互斥分类。
`apple/macos/Tests/TrackBTests/ContinuationDiagnostics.swift:83` 使用 Unicode scalar 与 UTF-8 长度。
开发谓词在 `apple/macos/Tests/TrackBTests/ContinuationDevelopment.swift:99` 起使用 String.count（grapheme），存在计量差异。
两个质量谓词及诊断的 anchor startsWith 均按 Unicode scalars 判断，不等同于语义重复。
离线 SDK swiftinterface 提示存在 typed GenerationError cases；这只是拟议分类的调查线索。
它不证明历史实际抛出的类型、关联值、拒答原因，也不证明应新增生产 API。

## 3. 目标与不变量

目标是区分 backendFailure 的操作路径，并解释 topicMismatch、anchorRepeat 标签的谓词边界。
先以 mock-only 阶段验证可观察性、共标行为和隐私输出，再讨论是否值得申请 native 测量。
production frozen 30 例、27/30 门槛、原评分谓词和既有开发选择策略全部保持冻结。
标签解释不得重算旧结果为 pass，不得把 backend throw 追认为 safeAbstain。
L1 与 AI 保持分离；观测不进入 Track A 同步路径，不改变 generation、取消或 slot 行为。
不增加云端、替代模型、重试或新的 fallback 路径；既有 L1 退化行为保持原契约。

非目标：改 prompt、优化模型质量、扩充 frozen 集、修改 metric 或阈值、选出 winner、生产推广。
非目标还包括实现代码、公开诊断 API、持久保存回答，以及推断已清理回答的具体内容。

## 4. 测试侧最小观测方案

建议只在 Tests/TrackBTests 的 wrapper 与 runner 中增加旁路观测，不扩展 public production API。
wrapper 原样转发参数、返回及 throw；每次请求独立实例，不重试，不增加物理调用。
枚举描述可观测事件；业务终态和评分结果仍由原 Provider 与原谓词决定。
以下字段是待批准的设计契约，不代表已经存在的实现：

| 字段 | 值域或含义 |
| --- | --- |
| backendReturn | notCalled / threw / emptyAfterTrim / nonemptyAfterTrim |
| enteredRespond | Bool；实际进入 wrapper 的 respond 即置 true，不由 errorCode 推断 |
| availability | notObserved / available / unavailable；保持与未探测状态的区别 |
| parseRejected | notAttempted / accepted / empty / over4096Bytes |
| parserAccepted | notObserved / yes / no；与 parseRejected 保持可检查的一致关系 |
| errorCode | 原 Provider 数值；保留既有含义，不新增错误码 |
| labels | 原独立多标签集合；排序仅用于稳定输出，不决定 outcome |
| lengthBuckets | trim 后 scalar、grapheme、UTF-8 的固定分桶；未知不得写成零 |
| predicateRevision | 固定谓词版本标识；frozen、development、diagnostic 分别标识 |
| promptRevision | original / continuation-prefix-v1 / continuation-columns-v1；仅版本名称 |

长度分桶提议：scalar 与 grapheme 各为 0 / 1–12 / >12；UTF-8 为 0 / 1–4096 / >4096。
12 是既有开发长度边界的观察分桶，不替代 frozen 每例 max_chars，也不改通过条件。
精确长度只在计算当前请求谓词时短暂存在；新诊断持久输出仅允许上述分桶。
本设计不匹配、不持久化 Apple SDK typed throw cause；只按测试 wrapper 实际观察记录是否 throw。
不保存关联 payload，不写 localizedDescription、NSError userInfo、动态类型字符串或调用栈。
SDK 版本变化不改变诊断 schema；具体错误类型仍由现有 Provider 处理为既有 errorCode。

backendReturn=threw 时 enteredRespond=true，parseRejected=notAttempted，parserAccepted=notObserved。
无 respond 调用时 backendReturn=notCalled；availability=false 不等同于 throw 或空回复。
返回后按与原 parser 相同的 trim 规则得到 emptyAfterTrim 或 nonemptyAfterTrim。
parseRejected 的 accepted 表示解析接受；该字段名称不意味着所有枚举值都是拒绝。
测试侧可用既有 @testable 内部接缝独立求解析结论，不为此暴露生产 observer 或改 Provider。
该结论须注明是旁路 parser 判定；若 Provider 因取消未解析，实际状态仍为 notAttempted。
如测试侧无法确定实际解析是否执行，保留 notAttempted/notObserved，不从输出长度伪造执行事实。
判定、backend return 和 Provider errorCode 可以组合分析，但任何一个都不代替最终 outcome。

## 5. 三类问题的解释范围

backendFailure：新观测区分真实 throw、空回复、过长解析拒绝与根本未调用。
空回复可能与 empty、parseRejected、topicMismatch 共标；超长回复可与 invalidOrOverlong 共标。
共标是各谓词独立作用的结果，不代表新增多个后端错误，也不允许改变原计数口径。
topicMismatch：只表示 suffix 没有命中 topic literal；不自动等同于语义跑题。
主题仅在 context 出现、suffix 合理省略主题、同义表达，都可能触发字面谓词失败。
anchorRepeat：只表示 scalar 前缀碰撞；既可能是复述，也可能是合法短前缀碰撞。
复述 context 而未以 anchor 开头可能不被捕获，不能把无 anchorRepeat 解释为无重复。
新观测仍不保存语义证据，无法自动裁定上述情形；用原创 mock 向量展示谓词局限。

## 6. 隐私与产物边界

不保存 input、context、anchor、topic 文本，不保存 prompt、raw reply 或任何 error description。
不保存输入/回答指纹、实际哈希或可反查文本的派生标识；哈希不是隐私替代品。
wrapper 仅在调用链内短暂接触必要返回值，转成枚举、标签与分桶后释放，不新增 raw writer。
新增诊断记录仅在 ignored.local 私有目录留存，禁止把逐例记录带入 tracked 文档。
tracked 产物只允许经审查的聚合计数、枚举定义及版本名称；不复制旧 aggregate 整个对象。
caseID、round、stamp 等既有字段不因此获准进入 tracked 新产物，也不新增可链接的用户身份。
所有成功、throw、取消和 writer 失败路径都必须释放临时文本；失败输出不得夹带 payload。
现有 records 的 unicodeCount 是历史字段；不改写历史，后续诊断导出须明确仅提供分桶。

## 7. mock-only 验证设计

以下为后续实现获批后才执行的离线测试要求，本次不运行任何测试。

1. 返回空串与纯空白：区分 emptyAfterTrim 与 threw，检查 empty/parseRejected 共标。
2. 返回 trim 后 4096 bytes 与 4097 bytes：验证 accepted/over4096Bytes 边界及共标。
3. 主题只在 context、suffix 使用同义词：证明 suffix-only contains 的窄性，不调整 pass。
4. 组合字符与 emoji 序列：展示 scalar/grapheme 差异，保留原 frozen/dev 判定。
5. 合法短 anchor 碰撞与完整 anchor 复述：均按原 scalar startsWith 记录，不添语义推断。
6. 复述 context 但不以 anchor 开头：展示 anchorRepeat 的漏检范围，不修改谓词。
7. 普通 throw、空回复与解析拒绝替身：检查 throw/parse 分层，无错误描述、SDK 类型或关联值泄漏。
8. 未调用、不可用、取消及解析未执行：检查字段一致性，禁止把未知长度写为零。
9. 原创合成输入含可识别标记：检查序列化与错误路径中无输入、回答、描述或实际哈希。

这些测试只证明记录机制与谓词解释，不能证明 native 质量提升或实际 GenerationError 分布。

## 8. 风险与验收标准

风险：grapheme/scalar 的不一致会让诊断标签与开发 outcome 不一致；分桶不能消除此差异。
风险：topic predicate 太窄、anchor 前缀碰撞，使标签不能直接映射语义；保留局限而非改评分。
风险：不保存 SDK typed case 可降低兼容性和隐私风险，但无法离线区分具体系统错误原因；该取舍由用户选择接受。
风险：旁路解析可能被误当作 Provider 实际解析；输出必须标注观测来源并保留未执行状态。
取舍：最小观测避免文本留存，但使后续语义根因调查更困难，不能承诺恢复旧回答。

设计验收：三类问题、事实与假设分开；历史数值准确；所有 frozen 条件与生产行为保持原契约。
后续实现验收：上述 mock 向量、字段一致性、无文本泄漏及原谓词兼容检查全部通过。
任何实现完成报告须列实际检查与未检查项；无 native 证据不得声称质量或因果结论。

## 9. 后续任务与独立 native 授权

T1：获批后编写独立实施计划，锁定测试文件范围、字段 schema、throw/parse 分层和隐私审查规则。
T2：仅实施测试侧 wrapper/runner 与原创 mock 向量；不改生产 API、prompt、metric 或阈值。
T3：在另获实现及测试授权后执行离线检查，提交聚合报告与差异证据供验收。
T4：确有信息收益时另提 native 测量申请；不得自动承接历史 baseline/candidate 授权。
申请必须逐项给出案例集合、每例次数、精确物理调用总预算、零重试策略、时间窗与停止条件。
同时限定 revision、设备/SDK、观测 schema、私有输出目录与清理要求；未知身份明确写 unknown，但不把 SDK typed error 写入诊断字段。
未获该次授权不得生成调用资格、构建或执行 native，也不得运行 frozen final 或提升候选。
本文不设新 native 数值预算；历史预算不续用，不自动补测，不申请 prompt 或门槛变更。
本次交付仅为待批准文档；实现、测试、native、commit 均未执行。
