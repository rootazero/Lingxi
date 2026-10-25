Using the planning and architecture review workflow to analyze the L2 redesign against the repository’s current implementation and v2.0 constraints. I’ll keep this read only and produce a concrete, ordered plan with file and line references; the repository addendum forbids writing the requested Markdown file in this session.我会把这份分析定位成“重构决策依据”，先把用户要放宽的产品约束与 v2.0 仍然不可放宽的安全、稳定性和层间边界分开，再评估“分层 L2”是否需要改成更小的候选管线。当前代码证据显示，问题主要不在模型没有返回，而在 Swift/Rust 两侧的本地证据门把结果逐条丢弃：候选要求覆盖完整当前 key span，纠错还要求有限编辑脚本、纠正后的精确拼音路径和真实词库词条。分析结论：当前 L2 的主要问题不是模型不会生成，而是客户端把“候选必须完全匹配当前输入拼音”当成了唯一合法路径。`CloudCodec` 明确要求完整拼音序列精确一致，并在不一致时逐条丢弃候选；Rust 侧还要求候选覆盖完整 key span 并通过本地读音证明。因此 `xueyuxinfeng → 血雨腥风` 这类需要纠错的结果很容易在展示前消失。[CloudCodec.swift:251](/Volumes/TBU/Workspace/Lingxi/apple/macos/Sources/CloudAI/CloudCodec.swift:251)、[CloudCodec.swift:328](/Volumes/TBU/Workspace/Lingxi/apple/macos/Sources/CloudAI/CloudCodec.swift:328)、[l2_contract.rs:206](/Volumes/TBU/Workspace/Lingxi/core/crates/ai/src/l2_contract.rs:206)、[correction.rs:257](/Volumes/TBU/Workspace/Lingxi/core/crates/engine/src/correction.rs:257)

建议按以下顺序形成 `docs/superpowers/research/2026-10-24-l2-redesign-rationale.md`。

1. 先在文档中明确需求变化和现有规范冲突。

   用户要的是“L1 保底、L2 多给选择”，而当前 v2.0 文字仍要求候选必须匹配当前拼音、禁止自由续写，并把 `correct` 限定在 L3。对应条款见 [2026-10-20-keyboard-input-v2-spec.md:47](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:47)、[2026-10-20-keyboard-input-v2-spec.md:57](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:57)、[2026-10-20-keyboard-input-v2-spec.md:509](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:509)。

   因此第一步不是直接改实现，而是把以下内容写成新的 L2 行为决策：

   - L2 可以返回当前拼音的精确候选。
   - L2 可以返回“纠正后拼音”的候选，允许任意音节差异，不再限定于 `in/ing` 等模糊音。
   - L2 可以在停顿后返回有限的词条级延续，例如“章回体”同时显示“章回体小说”。
   - L2 不生成完整句子，不把后续文本当作独立联想区。
   - L3 继续负责已上屏文本的自动纠错，并保持更高的执行门槛。

2. 采用“一个 L2 管线、三种候选证据模式”，而不是实现三个互相独立的 L2 子系统。

   你在 m00008 提出的 L2.1、L2.2、L2.3 作为产品行为划分是合理的，但代码上更适合共享同一个请求快照、异步调度、迟到结果处理、历史上下文和候选投影：

   - `exact`：候选拼音与当前输入完全一致。
   - `correction`：候选文本有自己的合法拼音，且模型声明这是当前输入的纠正结果；输入与候选拼音允许任意差异。
   - `bounded_continuation`：候选包含当前词条并追加一个短词或固定短语，只能在停顿或长输入触发。

   这样可以避免 L2.1、L2.2、L2.3 各自复制竞态控制和 UI 逻辑，也能保持 L1、L2、L3 的层间边界。当前 `L2ProviderResponse::validate_locally` 已经是集中处理候选和本地证明的入口，适合作为扩展点。[l2_contract.rs:336](/Volumes/TBU/Workspace/Lingxi/core/crates/ai/src/l2_contract.rs:336)、[l2_contract.rs:357](/Volumes/TBU/Workspace/Lingxi/core/crates/ai/src/l2_contract.rs:357)

3. 放宽“语义匹配门”，保留“结构和执行安全门”。

   应放宽的是“候选拼音必须等于用户原始拼音”这一语义门。应继续保留：

   - 文本长度、字符集、空白和控制字符限制。
   - 候选数量和响应大小限制。
   - 请求快照、generation、composition revision 和 L1 revision 校验。
   - 当前输入变化、用户翻页或用户明确选择后冻结候选。
   - L1 原始候选完整保留，AI 槽位独立追加。
   - L2 结果只能作为候选，不能直接修改已上屏文本。
   - 敏感输入不进入 AI 链路。
   - AI 超时、解析失败或校验失败时回退到 L1。

   这符合 v2.0 的核心原则：L1 独立、AI 异步、用户控制、层间隔离、可回退。[2026-10-20-keyboard-input-v2-spec.md:8](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:8)、[2026-10-20-keyboard-input-v2-spec.md:45](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:45)、[2026-10-20-keyboard-input-v2-spec.md:153](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:153)

4. 重构候选数据契约，区分“用户输入拼音”和“候选自身拼音”。

   当前 `L2CandidateClaim` 默认把候选绑定到当前 `remaining_key_span`，并把 proof 类型建模为 exact。重构后应增加类似以下语义字段：

   ```text
   mode: exact | correction | bounded_continuation
   typed_syllables: 当前用户输入解码出的音节
   candidate_syllables: 候选文本自身的规范拼音
   continuation_syllables: 仅 continuation 模式使用
   relation: exact | corrected | prefixed
   ```

   验证规则应改为：

   - `exact`：`candidate_syllables == typed_syllables`。
   - `correction`：只要求 `candidate_syllables` 能证明为候选文本的合法读音；不要求与 `typed_syllables` 相同，也不限制编辑次数。
   - `bounded_continuation`：当前输入对应的词条必须是候选前缀，新增部分必须是有界词条或固定短语，不能是任意句子。

   Rust 仍然负责确定性证明，不能直接相信模型返回的拼音字段。现有实现已经把 provider 字段和本地证明分开，这个边界应保留。[l2_contract.rs:176](/Volumes/TBU/Workspace/Lingxi/core/crates/ai/src/l2_contract.rs:176)、[l2_contract.rs:415](/Volumes/TBU/Workspace/Lingxi/core/crates/ai/src/l2_contract.rs:415)

5. 把长句触发定义为“延迟查询”，而不是“整句联想”。

   长输入或用户停顿后，可以自动请求当前完整拼音串，重点是提高“整串词条识别”和“纠错候选”机会。请求仍然只围绕当前已输入内容：

   - 不生成当前拼音之外的任意后续句子。
   - 不恢复旧的独立联想区。
   - 不使用 Tab 作为联想提交通道。
   - continuation 只能产生短词或固定短语，例如“章回体小说”，不能产生“章回体小说主要讲述……”。
   - 触发应使用已有的 debounce、输入稳定性和候选冻结机制，不能阻塞按键。

   这保留了 v2.0 对“禁止自由生成式文本补全”的核心限制，同时满足用户要求的长拼音串处理。[2026-10-20-keyboard-input-v2-spec.md:53](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:53)、[2026-10-20-keyboard-input-v2-spec.md:688](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:688)

6. 将历史记录同时用于 L2 排序，但保持本地优先和最小上传。

   L2 可以使用：

   - 用户主动选择过的词频。
   - 最近成功上屏的 Lingxi 文本。
   - 短期 n-gram 或上下文片段。
   - 用户对 AI 候选的接受、跳过和纠正记录。

   排序优先级建议是“当前输入证据 > 短期上下文 > 用户词频 > 通用模型偏好”。用户纠正过的 AI 选择应降低同类结果的优先级。历史不应绕过候选模式校验，也不能把 L4 聊天记忆自动注入 L2。[2026-10-20-keyboard-input-v2-spec.md:175](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:175)、[2026-10-20-keyboard-input-v2-spec.md:184](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:184)

7. 将“误纠容忍”限制在可恢复的 L2 候选层。

   用户接受 AI 多返回候选，但这不等于应该让 AI 自动改写用户输入。推荐的产品行为是：

   - L2 correction 作为额外候选展示，用户主动选择后才提交。
   - AI 候选不改变 L1 首词和 L1 顺序。
   - AI 候选只与当前 L1 首行去重。
   - 默认保留 1–2 个 AI 槽位，避免候选面板被低质量结果淹没。
   - promotion 或首词置换仍需更高证据门，不能因为放宽 correction 就同步放宽 promotion。
   - L3 自动纠错继续使用独立的高确定性、可回读、可撤销流程。

   这是用户“多给选择”和“保留用户控制权”之间最稳定的平衡。v2.0 已明确 L3 的误改成本高于 L2，应保持不同门槛。[2026-10-20-keyboard-input-v2-spec.md:267](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:267)、[2026-10-20-keyboard-input-v2-spec.md:269](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:269)

8. 按以下优先级实施和验证。

   - 第一阶段：增加诊断指标，区分“模型未返回”和“客户端因拼音不一致丢弃”，保留当前 L1 行为。
   - 第二阶段：实现 `exact` 与 `correction` 两种候选模式，先覆盖 `xueyuxinfeng → 血雨腥风`。
   - 第三阶段：加入停顿触发和长拼音串查询，增加“章回体 → 章回体小说”测试。
   - 第四阶段：接入本地历史排序、用户纠正反馈和清除/暂停学习控制。
   - 第五阶段：再评估 promotion 和首词置换，不应与 correction 放宽同时上线。
   - 最后执行端到端验证：L1 独立性、乱序响应、候选冻结、用户翻页、敏感输入、AI 超时、双拼、1/2 个 AI 槽位、长输入和用户纠正。

   评测指标不能只看模型命中率，还应记录 AI 候选可见率、候选接受率、用户纠正率、重复率、误置换率、击键节省率和 P50/P95/P99 延迟。现有规范已经要求分别测量 L2 推理、校验、渲染和网络耗时。[2026-10-20-keyboard-input-v2-spec.md:192](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:192)、[2026-10-20-keyboard-input-v2-spec.md:565](/Volumes/TBU/Workspace/Lingxi/docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:565)

主要风险是候选噪声增加、模型把输入误解成完全无关的词、continuation 退化成整句续写，以及用户看到过多 AI 候选后产生不信任。缓解方式不是恢复原来的严格拼音过滤，而是把校验从“必须与原始输入相等”改成“候选关系明确、候选自身读音可证明、候选展示可回退、候选数量有界”。也就是放宽语义门，保留结构安全门和用户提交门。

本轮没有创建或修改目标 Markdown 文件，也没有修改代码或运行测试。原因是当前任务上下文明确将本 Agent 限制为只读规划；上面的步骤是创建该文档及后续实现时应采用的具体方案。