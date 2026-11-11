# 2026-11-08 L2 短表达评测状态

状态：**BLOCKED（真实模型质量门）/ PASS（离线合同与生产回放）**

构建基线：`c97073fab3fad2fe3e60239accb8441ba5bc3b37`
工作树：`design/productive-phrase-candidates`（隔离 worktree）

## 结论边界

本轮目标是让 L2 对自然的短表达泛化，而不是为「已输入」「未输入」增加特例。实现和测试没有写入这些词的前缀规则、白名单或专用排序分支；Task 3 使用独立的合成表达「倪好」作为缺失 exact 回放目标。离线回放通过不等于真实模型准确率提升，本文不作该声明。

用户已明确选择“仅离线交付”，因此没有向任何真实 Provider 发送请求，也没有读取、打印、转存 API key。真实质量门记为 BLOCKED，不以离线固定响应冒充模型结果。

## 固定件与身份

- L2 独立数据集：`core/tools/experiments/general_expression/productive_short_20261108/`。
  - dev / heldout / negative 各 20 条；dev 与 heldout 按 family 与 source 中记录的 main verb 分离。
  - manifest：`productive-short-2026-11-08`，source head `c97073fa`；数据复用既有 `general-expression-evaluation-v1` case schema 与 `load_fixtures`/`validate_cases`。
  - 既有 schema fixture SHA-256：
    - `dev.json`: `c7aa370f282f850da975020cea790efda623d15284163798c077a8ff5acf438d`
    - `heldout.json`: `7da9ac8deeb51ecabf82e381adcef2d776deb40ad4f5d8eb16ae6ff229eb0174`
    - `negative.json`: `4959773e645ec61d6ce7b23d83804543a6cf2277799a75298891c3a574635173`
- L2 prompt source：`apple/macos/Sources/CloudAI/CloudCodec.swift`
  - SHA-256：`d5c3279665e73abb549c8e3729c00c9eaae71803fb8e7b479d538baec0be5a41`
  - 本轮仅调整 exact / ordinary-short-expression 指令：允许自然短语不必作为整词存在，按语境支持与自然度排序，不为凑数强行拼接同音词或扩写；低把握可少给或返回空；`l1_preview` 不是事实来源。
  - fixed-expression completion 仍要求 eligible、明确固定表达依据、完整表达；exact → correction → expression_completion、协议字段、decision、阈值、timing、gate、cache 均未改。
- 真实请求 prompt hash：**N/A**；用户未授权真实请求，本轮没有请求记录。

## 离线结果

### Task 1：独立数据与 evaluator

- `python3 -m pytest core/tools/experiments/general_expression/test_evaluate.py -q`
  - **28 passed, 67 subtests passed**。
- Productive CLI semantic smoke uses separate current/baseline records and exits nonzero when the baseline comparison fails; the regression test covers both the successful and rejected comparison paths.
- Productive fixtures 复用既有 general-expression loader，校验 manifest identity、hash、split、count、family/source verb 隔离与完整 negative contract。
- `evaluate_short_semantics` 严格消费每个 case × repetition 1/2/3 × proposal/published 的完整矩阵，不能通过空候选、空标签、重复标签或发布 `forbidden_texts` 伪造质量通过；目标已在 L1 时单独计入合法去重分母。
- 这是 fixture/evaluator 合同，不是 Provider 语义质量结果。

### Task 2：prompt 合同

- RED：新增自然短表达与“少给/空结果”断言初始失败；旧 fixed-expression 断言保持。
- GREEN（均使用隔离 Swift scratch path 与 synthetic HOME）：
  - `swift test --package-path apple/macos --filter CloudL2CodecRawResponseTests`：**37 passed**；包含自然短表达 prompt、fixed-expression、decoder/proof 边界。
  - `swift test --package-path apple/macos --filter GeneralExpressionCodecTests`：**8 passed**。
  - `swift test --package-path apple/macos --filter CloudL2CodecConfigurationTests`：**9 passed**。
- 没有真实模型请求。

### Task 3：生产回放与最终槽位

- `swift test --package-path apple/macos --filter GeneralExpressionProductivePhraseTests`（当前安全输入宿主：4 skipped）
- 非安全输入宿主的隔离回放可执行 **4 passed**；当前宿主 Carbon 安全输入开启，因此 4 个依赖候选窗的用例均显式跳过，0 failures。覆盖：
  1. L1 没有目标时，合成 natural exact「倪好」进入两槽之一；
  2. L1 已有目标时，L2 去重且不改变 L1 顺序；
  3. 空响应不制造候选；
  4. stale sentence 不越过 L1 边界。
- stale 用例在 provider 回调前推进输入 generation，等待回调完全落地，断言无 delivery error 且 L1 在新 generation 后保持不变。
- 回放 gate 在非安全输入宿主保持 active；当前宿主安全输入开启时按生产策略显式跳过候选窗用例，不能把 skip 当作通过。因此本轮没有在当前宿主宣称回放证据，也不是生产模型质量证据。
- fixed-expression 的最终 `.association` 映射由既有 `L2SupplementKindMappingTests` 覆盖；本轮没有重复构造不可见的内部 overlay initializer。
- 为让测试 harness 能驱动非 `nihao` 的有效拼音，`CloudTestSupport.type` 补充了 y/i/s/h/u/r 的键码；这只是测试输入适配，不是生产行为改动。
- 既有固定表达映射：`swift test --package-path apple/macos --filter L2SupplementKindMappingTests`：**3 passed**。
- 冻结身份与数据选择：`swift test --package-path apple/macos --filter GeneralExpressionFixtureTests`：**5 passed**；其中历史 prompt 仍从 `c97073fa` 的 git bytes 校验，工作树新 prompt 不会篡改旧基线身份。
- 既有质量回归：`swift test --package-path apple/macos --filter GeneralExpressionQualityTests`：**11 executed, 8 skipped, 0 failures**；配置 Provider、真实资源、用户例子和安全输入下的候选窗回放按预期跳过。

## 真实质量门（BLOCKED）

用户未授权真实 Provider 请求，因此以下指标不计算、不猜测：

- 新缺失子集自然 exact 两槽召回相对基线是否严格提高；
- 噪声率是否不增、空返回率；
- Provider → decoder → 本地读音证明 → 去重 → 最终一/二槽的真实损失；
- 历史全类别 ≥85% 总体、各类别 ≥70%、expression completion ≥70%；
- 真实模型的 L1 control 错误介入率。

不能把 Task 3 的「倪好」合成响应通过写成真实模型命中，也不能用截图中的六个用户例子替代留出集。

## 性能与其它未完成验证

本轮没有宣称 L2 apply P50/P95/P99 ≤2 ms；网络请求耗时从未被计入按键路径。没有执行带 coverage 的完整 Swift 全量测试，也没有运行缺失 `core/data/out/base.lx` / `domain.lx` 的正式 L1 资源验收。真实质量、正式词库首屏和端到端 IME 安装验收留待获得相应资源/授权后单独运行。

## 可复现命令

所有 Swift 测试均使用隔离 `CFFIXED_USER_HOME`，未读取真实用户 HOME：

```sh
python3 -m pytest core/tools/experiments/general_expression/test_evaluate.py -q
swift test --package-path apple/macos --filter CloudL2CodecRawResponseTests
swift test --package-path apple/macos --filter GeneralExpressionCodecTests
swift test --package-path apple/macos --filter CloudL2CodecConfigurationTests
swift test --package-path apple/macos --filter GeneralExpressionFixtureTests
swift test --package-path apple/macos --filter GeneralExpressionProductivePhraseTests
swift test --package-path apple/macos --filter GeneralExpressionQualityTests
swift test --package-path apple/macos --filter L2SupplementKindMappingTests
```

真实评测若未来获授权，必须沿用既有 consent、endpoint、safe-input 和 fieldScope 门禁，使用同一模型参数/输入快照，旧/新 prompt 各重复三次，新进程隔离缓存；否则报告仍应保持 BLOCKED。
