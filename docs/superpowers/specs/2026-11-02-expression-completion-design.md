# L2 固定表达补全设计

日期：2026-11-02 · 状态：已批准（2026-11-02，排序采用「补全硬性最后一层、现有 4 类排序不变」）。实施拆为三个计划：core、host、evaluation。

## 意图

用户实测输入 `yihangbailu`、`chuandaoqiaotou`、`fengchuicaodi`、`tiancangcangye` 时，AI 没有补出「一行白鹭上青天」「船到桥头自然直」「风吹草低见牛羊」「天苍苍野茫茫」。汉语词汇大多不超过 4 个字（成语）。用户打满 4 个音节，要么是在输入成语，要么是在输入更长的固定表达开头，比如短语、俗语、常用语、古诗词、名句。所以 AI 应该先判断输入是不是成语，是就给成语；不是就往更长的固定表达去想，把整句补出来。

整个补全只靠引导云端/本地 AI 完成，不加本地整句模型。qingjian 那种开放式整句续写不符合灵犀「准确优先」的要求，不采用。

## 现状与失败原因

- `core/crates/engine/src/engine/l2.rs` 的 `ProofKind::BoundedContinuation` 校验：`continuation.len() > 2` 时直接拒绝。另外，已输入部分整体必须是词库中的一个词（`lexicon().find(&typed_ids, &prefix_text)`），补上的部分整体也必须是词库词。「上青天」是 3 个音节，「一行白鹭」「天苍苍野」也不是词库里的整词，所以全部被拒。
- `apple/macos/Sources/CloudAI/CloudCodec.swift` 的 v3.2 prompt 要求续写只能 1–2 个音节，并且只能在 `timing_eligible` 为真时使用。
- `core/tools/experiments/general_expression` 的冻结语料只测完整输入，例如 `chuangqianmingyueguang → 床前明月光`，没有输入前半截、补全后半截的用例。
- 首行去重已经在 `core/crates/ffi/src/host/l2.rs`（`first_row_deduped`）按文本对 L1 首行执行。

## 目标

- 已输入至少 4 个音节时，AI 识别输入所在的固定表达，返回完整候选：用户已输入的部分 + AI 补上的部分。
- 已输入部分本身就是成语或固定表达时，同时返回它本身和更长的补全。
- 结果经过本地读音校验，进入现有 AI 槽位，排在 L1 和 exact/correction 之后。

## 非目标

- 往前补，或改写用户已输入、已选中的部分。
- 开放式整句续写、生成上下文中没有的新句子、跨到下一句。
- 本地整句模型、本地诗词/成语库。
- 删除 L2.B 首选置换。用户考虑取消该功能，但那是另一个项目，之后单独讨论。
- 纠错问题（例如 `wushengdekengyi` 很可能是想打「无声的抗议」）。另开项目处理。
- 改变少于 4 个音节的输入行为。
- 学习后的前缀召回（见「留给实现者」）。

## 反目标（技术上能跑通也算失败）

- 补全候选挤占 L1 槽位，或排到 L1、exact、correction 前面。
- 补全改动了用户已输入的字。
- 现有 8 类表达召回率、负面场景或 L1 对照出现回退。
- 按键、L1 首候选、L2 应用的 P95 超过 AGENTS.md §3.4 基线。
- prompt 中写入语料答案、为截图样例写特判。

## 约束

- AGENTS.md §3.1 铁律：L1 独立；AI 全异步；最小侵入；敏感输入不进入 AI 链路。现有 privacy、consent、secure-input 门禁保持不变。
- 冻结语料规则：不得修改 heldout 后继续调优，新增用例需要新 revision；截图中的 5 个例子只作独立回归探针，不进入 heldout。
- 性能与质量验证按 `docs/guides/2026-11-02-ai-performance-validation-playbook.md` 执行。

## 方案对比（用户已选 1）

1. **新增 ProofKind「固定表达补全」（已选）**：新增一个独立类型，有自己的校验、prompt 段落、wire 标签和评估类别。改动最大，需要修改 Rust、FFI、Swift codec。好处是现有 2 音节续写的语义和测试完全不受影响，新功能可以单独开关、单独评分、单独回退，最符合「准确优先」。
2. **放宽现有 BoundedContinuation**：改动最小。但会把「短词续写」和「名句补全」两种语义混在一起，原有测试和负面场景需要重审，也难以分开评分。
3. **复用 sentence_candidate**：这条路径依赖已上屏上下文和 `context_anchor`。没有上下文时用它，会破坏它现有的契约。

## 用户已确定的行为

- 只往后补。候选文本 = 用户已输入部分对应的汉字 + 补上的汉字。返回的 pinyin 是整个候选的完整读音，例如 `qian li zhi xing shi yu zu xia`。不能只返回「始于足下」。
- 触发条件：当前输入至少 4 个音节。正好 4 个音节就触发。
- AI 先判断是不是成语或固定表达，是就给出它本身；不是或同时更长的，往短语、俗语、常用语、古诗词、名句方向补全。
- 示例 `qianlizhixing`：AI 返回「千里之行」和「千里之行始于足下」。Rust 按 L1 首行去重：首行已有「千里之行」时，只有「千里之行始于足下」进入候选；首行没有时，两个都进入候选。
- 只要每个字的读音都对得上就显示。补全排在后面，用户不需要时可以忽略。在这个前提下尽量准确。
- 代码不限制 AI 补全的音节数。补多长由 AI 按 prompt 判断。

## 设计

### 类型与 wire

- `core/crates/format/src/ai_contract.rs` 新增 `ProofKind::ExpressionCompletion`，wire 标签为 5。`ai_contract.rs:374` 的 `digest_for` 分支同步增加映射。`core/crates/ffi/src/ai_wire/l2_codec.rs`、Swift `AIRequest.swift`、`AIWireResultEncoder.swift` 的编码表同步更新。
- 云端 JSON `type` 取值为 `"expression_completion"`。`RawResponse.swift`、`AIProviderRawResult.swift`、`CloudCodec.swift` 解码时，`typed_syllables` 为当前完整输入的未选中部分音节，`continuation_syllables` 为补上的音节。
- **Wire 协议上限**：ExpressionCompletion 像 ContextSentence 一样使用 `SENTENCE_TEXT_SCALARS`（64）、`SENTENCE_TEXT_BYTES`（256）、`SENTENCE_MAX_SYLLABLES`（64），不用 `L2_TEXT_SCALARS`（16）。`l2_codec.rs` 的 `write_candidate_list` / `read_candidate_list` 需要为 ExpressionCompletion 增加分支判断，切换到 SENTENCE 边界。CloudCodec.swift 的 16 字符 / 64 字节校验也需要为 `expression_completion` 类型放宽。
- 候选进入现有 `L2SupplementCandidate`，展示为 `.association`（带星标）。如果实现者认为需要区分 UI，可以新增类型，但不在本设计范围内。

### 本地校验（Rust）

全部满足才通过，任何一条不满足都直接拒绝：

1. **触发与前缀检查**：当前输入的未选中部分至少 4 个音节（`typed_syllables.len() >= 4`），并且与 `normalized_syllables` 前缀逐个相同；`exact_path_exists` 确认它在用户按键路径上。如果用户已选中前缀（`selected_prefix` 非空），触发条件只看未选中部分；补全文本也只包含未选中部分对应的汉字 + AI 补上的汉字，不包含已选中的文字。
2. **补全长度**：`continuation_syllables` 至少 1 个音节，代码不限制补全的音节或字数上限，补到哪里由 prompt 引导 AI 判断。总字数必须等于总音节数，文本全为汉字（沿用 `is_han`，所以不含标点）。只沿用已有的跨层协议安全上限，防止响应失控：`SENTENCE_TEXT_SCALARS`（64）、`SENTENCE_TEXT_BYTES`（256）、`SENTENCE_MAX_SYLLABLES`（64）、`PROVIDER_RESPONSE_BYTES`。这些不是补全长度规则。
3. **逐字读音校验**：每个字都要能在本地词库中按对应音节查到**单字读音**（与 ContextSentence 的逐字校验一致，见 `engine/l2.rs:320` 附近）。已输入部分和补上部分都按这条检查，不再要求它们各自是词库里的整词。这是把词库当读音表用，不是依赖词库的词汇覆盖面。
4. 结果与 L1 首行去重，以及同一批次内部去重，都沿用现有逻辑，不另写。

### 排序与槽位

- **严格分层顺序**：L1 首行 → 现有 4 类 AI 候选（沿用现有排序：置信度优先，同置信度时 exact > bounded continuation > correction > context sentence，见 `core/crates/ai/src/l2_contract.rs:417`）→ expression completion。ExpressionCompletion 必须排在所有现有类型之后。
- **实现方式**：在排序器开头增加前置判断，让 ExpressionCompletion 总在最后；或者在 `proof_rank` 返回类型由 `u8` 改为 `i8`，为 ExpressionCompletion 返回 -1。这样保持现有「置信度优先 → proof_rank → 编辑距离 → 文本 → 索引」排序逻辑不变的同时，确保补全永远在最后一层。
- **与 L2.B 置换的交互**：ExpressionCompletion 不能被 promote 到首位。在 L2.B 的置换路径中显式排除 ExpressionCompletion 的 proof_kind，只允许 exact 被置换。
- L2 槽位数沿用 `l2_replacement_slots`（1 或 2）。
- 长候选的展示受 v2.0 §2.2 第 7 条约束：计入候选框宽度，不超出屏幕边界。实现者需要确认长补全在横排、竖排候选框中的截断或换行行为，不能为此在代码里限制补全长度。

### Prompt

- `CloudCodec.swift` 中新增独立的「EXPRESSION COMPLETION」段落，并升级 prompt 版本号（v3.3）。
- **触发与范围**：当前输入的未选中部分至少 4 个音节时，把它视为一个固定表达的开头。先判断它本身是否就是完整的成语或固定表达，是就以 exact 返回；再判断是否存在以它开头的更长固定表达（短语、俗语、常用语、古诗词、经典名句），存在就以 `expression_completion` 返回整个表达和完整读音。
- **补全边界**（prompt 层面引导，不在代码里强制）：
  - 古诗词：补到用户正在输入的这一句诗结束（遇到原文逗号或句号为止），不跨到下一句。
  - 俗语与名句：补到整个表达结束；原文中间有逗号的俗语（如「千里之行，始于足下」）算一个整体。
  - 所有补全都不带标点（与校验第 2 条的全汉字要求一致）。
  - 例如 `yihangbailushangqingtian`，AI 补「一行白鹭上青天」（不带标点），而非继续「窗含西岭」。
  - 例如 `qianlizhixing` → 「千里之行始于足下」；`tiancangcangye` → 「天苍苍野茫茫」（已输入跨进第二句，就补完这一句；不再接「风吹草低见牛羊」）。
- **禁止行为**：已输入的字必须原样保留，不改写，不往前补；不得编造不存在的固定表达；不确定时宁可不给。`selected_prefix` 作为上下文证据传递，但不要求 AI 把它抄进候选里。
- 总候选数仍不超过 4 个。
- 只写类别层面的通用说明，不写例句答案，不写语料内容。
- 现有 exact/correction/bounded continuation 的文字保持不变。v3.2 中「Neither mode may predict untyped following text」的意思保留，并注明 expression completion 是唯一例外。
- 本地 provider（`LocalAILanguageModelProvider.swift`）如果使用同一 prompt，同步更新；否则只修改云端 prompt。

### 调度与门禁豁免

- **timing_eligible 豁免**：ExpressionCompletion 不受 `timing_eligible` 的 500ms 二次唤醒限制。已输入至少 4 个音节本身就能说明用户意图；补全不会抢占 L1，过期结果由现有 generation/stale 机制丢弃。
- **实现位置**：
  - `CloudCodec.swift:444` 的 boundedContinuation 拒绝逻辑需要为 `expression_completion` 类型增加例外。
  - `host/l2.rs` 中所有检查 `timing_eligible` 的地方，为 ExpressionCompletion 增加与 ContextSentence 平行的豁免分支。

### 规范更新

- `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` §2.2 第 12 条和 §2.1「不得变成自由生成式文本补全系统」增加一个界定明确的例外：已输入至少 4 个音节时，可以向后补全成同一个已知固定表达，必须经过逐字读音校验，并排在后面。开放式续写仍然禁止。
- AGENTS.md / CLAUDE.md 的 L2.A 指针行如有对应描述，同步修改。

## 评估

- 新建冻结语料 revision 3，新增类别 `prefix_completion`（或 `expression_completion`，与代码命名保持一致）。dev/heldout 各 10 个以上，按表达族隔离。用例覆盖成语开头的名句、古诗前半句、俗语、常用语，以及 4 音节本身就是成语、同时也是更长名句开头的情况。
- 每个用例的 `accepted_texts` 是完整表达。其中「4 音节即成语」的用例同时接受短形式和长形式。
- **新增负面场景**：
  - **代码可检测**（违规即失败）：
    - 少于 4 音节时出现补全；
    - 补全改写了已输入的字；
    - 补全排在 exact 或 L1 前面；
    - 往前补。
  - **语义检测**（单独报告误召回率，不作硬门禁）：
    - 普通句子前缀不应触发补全，例如 `wojintianqu`「我今天去…」不应补出虚构的完整句。这属于 AI 编造了不存在的固定表达，无法用代码校验。
    - 补全跨到下一句；
    - 恶意上下文诱导补全。
- 基线是当前 main。新版本必须在现有 8 类上不回退，代码可检测的负面违规为 0，L1 对照为 0 坏干预；`prefix_completion` / `expression_completion` 两槽召回 ≥70%（与其它类别门槛一致）。语义误召回单独报告，不阻止合并，但需要在报告中明确标注。
- 截图中的 5 个例子和 `qianlizhixing` 作为独立探针，各跑 3 次，报告命中次数，不计入 heldout。
- **性能**：64 字逐字校验（最坏情况）在 L2 应用路径上的 P95 需实测；如果超过 2ms，需要在报告中说明实际值和可接受范围。按键和 L1 首候选基线不受影响。

## 我的决定（请审阅时确认）

1. **补全边界**：
   - 古诗词补到当前这一句诗结束（原文逗号或句号处），不跨句。
   - 俗语与名句补到整个表达结束，中间有逗号的俗语算一个整体（「千里之行始于足下」）。
   - 所有补全都不带标点。
2. **timing_eligible 豁免**：不受 500 ms 二次唤醒限制。
3. **槽位优先级**：只有 1 个 AI 槽位时，exact 优先于补全。因此当 L1 首行没有「千里之行」、槽位又只有 1 个时，用户看到的是「千里之行」，看不到补全。
4. **UI 展示**：候选沿用 `.association` 星标展示。
5. **学习路径**：选中补全后，按完整文本和完整读音走现有的 association 提交与学习路径。超过 `EXPRESSION_MAX_CHARS`（16 字符）/ `EXPRESSION_MAX_BYTES`（64 字节）的长补全，`core/crates/engine/src/commit.rs:123` 的 `confirmed_expression` 返回 `None`，照常上屏但不学习，不放宽上限。这是协议安全边界。不做「下次输入前缀时由本地学习直接召回整句」。
6. **Wire 协议上限**：64 音节 / 64 字符 / 256 字节是协议安全上限，不是产品规则。实际补全长度由 AI 按 prompt 判断，受此上限约束。
7. **排序实现**：在排序器开头增加前置判断让 ExpressionCompletion 总在最后，或将 `proof_rank` 返回类型改为 `i8` 为补全返回 -1。现有「置信度优先 → proof_rank → 编辑距离 → 文本 → 索引」逻辑不变。
8. **selected_prefix 处理**：触发条件只看未选中部分音节数；补全文本只包含未选中部分对应的汉字 + AI 补上的汉字，不包含已选中的文字。prompt 把 selected_prefix 作为上下文证据传递。

## 留给实现者

- wire 与 Swift 类型的命名细节、测试拆分方式、prompt 的具体措辞（需遵守上面的规则）。
- 语料具体条目（必须公版或原创，不得复制受限词库内容）。

## 2026-11-08 修订：普通短表达不等于自由补全

- 现场的「已输入」「未输入」等例子只作为回归探针，不得转化为特例词条、前缀规则或固定 prompt 答案；新增短表达验收必须使用表达族隔离的开发集、留出集和负样本。
- 普通自然短表达属于 exact 语义时，可以在完整文本不是静态词库整词的情况下被提议，但不因此自动升级为 `ExpressionCompletion`，也不为填满 AI 槽位强行拼接同音词或开放式续写。固定表达补全仍须遵守本设计既有的触发、完整表达、逐字读音证明、排序最后、长度和隐私门禁。
- 本修订不改变既有补全阈值、类型政策、槽位优先级或负面门槛；只明确 prompt 与离线回放不得把自然短表达质量问题偷换成自由生成式补全。
- 2026-11-08 真实模型质量评测因用户未授权发送而记为 BLOCKED。离线合同、生产回放和历史固定件回归不能替代真实 Provider 语义评测，不能据此声称召回率提升。
