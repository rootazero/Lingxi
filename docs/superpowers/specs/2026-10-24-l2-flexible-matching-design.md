# Lingxi L2 灵活匹配与纠错设计规范

**状态**：已获用户授权，实施与验证中\
**作者**：AI Agent（基于用户需求与技术调研）\
**日期**：2026-10-24\
**相关文档**：
- [L2 架构与数据流分析](../research/2026-10-24-l2-architecture-analysis.md)
- [L2 重构决策依据](../research/2026-10-24-l2-redesign-rationale.md)
- [键盘输入 v2.0 规范](../plans/2026-10-20-keyboard-input-v2-spec.md)

---

## 1. 背景与动机

### 1.1 用户案例

**问题描述**（m00002）：用户在输入 `xueyuxinfeng`（本意"血雨腥风"，`xing` 误打成 `xin`）时，期待 AI 能纠错生成"血雨腥风"，但候选框只显示严格匹配的词（"学于新丰"、"鳕鱼信奉"等），AI 候选完全无效。

**核心洞察**（用户反馈）：
- "追求 AI 100% 正确是最重大的问题。AI 的作用是补充 L1 不足。"
- "如果本地词库能准确出候选词，AI 生成多余的也不影响。"
- "我们把 AI 捆的太死，而不是正确地引导，导致 AI 功能根本没有发挥我要的效果。"

### 1.2 根本原因（技术调研发现）

1. **Swift 端严格校验**：`CloudCodec.normalizedProviderSyllables()`（行 369-389）要求 AI 返回的 pinyin 必须与用户输入的 `normalized_pinyin` **完全一致**，否则 reject：
   ```swift
   if normalized.count == expected.count, normalized == expected {
       return expected
   }
   // ... 否则返回 nil，触发 reject(.pinyinSequenceMismatch)
   ```

2. **Rust 端读音证明**：`Engine::prove_l2_candidate` 使用 `ProofKind::Exact`，不接受与用户输入不同的拼音。

3. **Prompt 明确禁止纠错**：当前 prompt（`CloudCodec.encodeL2`，行 231-268）要求："Every word MUST cover the entire current normalized_pinyin exactly. Fuzzy phonetic correction belongs to the separate operation=rank corrections contract."

**结果**：三层防线共同阻断了纠错能力——即使 AI 想返回"血雨腥风"（拼音 `xue yu xing feng`），也会在 Swift decode 或 Rust proof 阶段被逐层杀死。

### 1.3 与 v2.0 规范的冲突

当前 v2.0 规范（`2026-10-20-keyboard-input-v2-spec.md`）明确：
- L2 只做"精准词条补全"，候选必须完整匹配当前输入拼音
- 拼写纠错属于 L3 已上屏自动纠错的职责
- 禁止整句联想和续写

但用户需求是：
- L2 应该能纠错当前输入（`xin` → `xing`），不限于模糊音
- L2 应该能处理长拼音串，返回完整词条和有界延续（"章回体" + "章回体小说"）
- 误纠容忍度：完全接受 AI 多返回候选，由用户选择

---

## 2. 设计目标

### 2.1 核心原则

1. **放宽语义匹配门**：允许 AI 返回与用户输入不同的拼音（纠错），但保留结构和执行安全门
2. **保持 L1 独立**：L1 永远独立工作，AI 关闭/离线/超时不影响 L1
3. **用户控制权优先**：L2 结果只作为候选展示，用户主动选择后才提交，不自动改写用户输入
4. **层间边界清晰**：L2 负责输入时补充/纠错当前拼音串；L3 负责已上屏句子的自动纠错
5. **最小侵入**：复用既有代码、词库、候选框、模型服务、配置，避免架构重写

### 2.2 产品行为

采用**"一个 L2 管线、三种候选证据模式"**，而非三个独立 L2 子系统：

| 模式 | 定义 | 触发条件 | 示例 |
|-----|------|---------|------|
| **exact** | 候选拼音与当前输入完全一致 | 始终 | 输入 `xueyuxinfeng` → "学于新丰"（拼音 `xue yu xin feng`） |
| **correction** | 候选有自己的合法拼音，允许与输入任意差异 | 始终 | 输入 `xueyuxinfeng` → "血雨腥风"（拼音 `xue yu xing feng`） |
| **bounded_continuation** | 候选包含当前词条并追加短词/固定短语 | 停顿或长输入 | 输入 `zhanghuiti` → "章回体" + "章回体小说" |

**关键约束**：
- L2 不生成完整句子，不把后续文本当作独立联想区
- L2 候选只与 L1 首行去重，不影响 L1 其他行
- L2 槽位上限 1-2 个（用户可配置）
- promotion（首词置换）保持更高证据门，不与 correction 放宽同步上线

---

## 3. 详细设计

### 3.1 数据结构变更

#### 3.1.1 AI 输出 schema 扩展（向后兼容）

**当前 schema_version=1**：
```json
{
  "schema_version": 1,
  "words": [
    {"text": "血雨腥风", "pinyin": "xue yu xing feng"}
  ]
}
```

**新增 schema_version=2**（可选字段向后兼容）：
```json
{
  "schema_version": 2,
  "words": [
    {
      "text": "血雨腥风",
      "pinyin": "xue yu xing feng",
      "type": "correction",
      "confidence": 0.85,
      "typed_syllables": "xue yu xin feng",
      "relation": "corrected"
    }
  ]
}
```

**新增字段**：
- `type`（必选）：`"exact"` | `"correction"` | `"bounded_continuation"`
- `confidence`（必选）：0.0-1.0，模型置信度
- `typed_syllables`（correction 时必选）：用户实际输入的拼音
- `relation`（可选）：`"exact"` | `"corrected"` | `"prefixed"`，语义关系标注

#### 3.1.2 Rust 数据结构

**`L2CandidateClaim` 扩展**（`core/crates/ai/src/l2_contract.rs`）：
```rust
pub struct L2CandidateClaim {
    pub text: String,
    pub mode: L2CandidateMode,           // 新增
    pub typed_syllables: Vec<String>,    // 新增：用户输入
    pub candidate_syllables: Vec<String>, // 新增：候选自身拼音
    pub confidence: f32,                  // 新增：0.0-1.0
    // ... 现有字段保留
}

pub enum L2CandidateMode {
    Exact,                // 严格匹配
    Correction,           // 纠错
    BoundedContinuation,  // 有界延续
}

pub enum ProofKind {
    Exact,               // 现有
    Correction,          // 新增：允许拼音差异
    BoundedContinuation, // 新增：前缀+延续
}
```

**验证规则**：
- `Exact`：`candidate_syllables == typed_syllables`，严格全等
- `Correction`：只验证 `candidate_syllables` 能证明候选文本的合法读音，不要求与 `typed_syllables` 相同
- `BoundedContinuation`：当前输入对应词条必须是候选前缀，延续部分必须是有界词条/固定短语

### 3.2 Prompt 变更

**修改 `CloudCodec.encodeL2`（行 231-268）**，放宽纠错约束：

```swift
"""
You are a smart Chinese input method assistant. Given the user's phonetic input, provide word candidates.

Input context:
- scheme: \(request.payload.scheme)
- normalized_pinyin: "\(request.payload.normalized_pinyin)"
- selected_prefix: "\(request.payload.selected_prefix)"
- l1_preview: \(l1PreviewJSON)

Output requirements:
1. Return schema_version=2 with words array
2. Each word MUST include:
   - text: Chinese text (1-16 characters)
   - pinyin: full pinyin of this text (space-separated)
   - type: "exact" | "correction" | "bounded_continuation"
   - confidence: 0.0-1.0
   - typed_syllables: (for correction) user's actual input pinyin
3. Type definitions:
   - exact: pinyin exactly matches normalized_pinyin
   - correction: text has different valid pinyin (ANY syllable difference allowed, not limited to fuzzy pairs like in/ing)
   - bounded_continuation: text starts with a word from l1_preview and adds ONE short word or fixed phrase
4. Constraints:
   - Do NOT repeat words from l1_preview (they will be deduplicated)
   - Do NOT generate complete sentences or arbitrary continuations
   - Maximum 8 words total
   - Sort by confidence (high to low)

Examples:
- Input "xueyuxinfeng" → {"text": "血雨腥风", "pinyin": "xue yu xing feng", "type": "correction", "confidence": 0.85, "typed_syllables": "xue yu xin feng"}
- Input "zhanghuiti" → {"text": "章回体小说", "pinyin": "zhang hui ti xiao shuo", "type": "bounded_continuation", "confidence": 0.75}
"""
```

**关键变化**：
1. 移除"Every word MUST cover the entire current normalized_pinyin exactly"约束
2. 明确允许 `correction` 类型，任意音节差异
3. `bounded_continuation` 定义为"前缀词+一个短词/固定短语"，非自由续写
4. 增加 `confidence` 排序要求

### 3.3 解码逻辑变更

**修改 `CloudCodec.decodeL2`（行 289-446）**：

```swift
public static func decodeL2(_ data: Data, request: AIL2Request) throws -> L2RawResponse {
    // ... 现有 JSON 解析逻辑

    let rawWords: [L2RawResponse.Word] = try words.compactMap { value in
        guard case let .object(w) = value,
              let text = stringField(w, "text"),
              let pinyin = stringField(w, "pinyin"),
              let typeStr = stringField(w, "type"),
              let type = L2CandidateType(rawValue: typeStr) else {
            throw CloudL2CodecError.encodingFailed
        }

        let confidence = floatField(w, "confidence") ?? 0.5

        // 根据 type 分别校验
        switch type {
        case .exact:
            // 严格校验：与现有逻辑相同
            guard let syllables = normalizedProviderSyllables(pinyin, expected: expectedSyllables) else {
                reject(.pinyinSequenceMismatch)
                return nil
            }
            return .init(text: text, syllables: syllables, type: .exact, confidence: confidence)

        case .correction:
            // 放宽校验：只验证 pinyin 格式合法，不要求与 expectedSyllables 相同
            let candidateSyllables = pinyin.split(separator: " ").map(String.init)
            guard !candidateSyllables.isEmpty,
                  candidateSyllables.count == text.unicodeScalars.count else {
                reject(.textSyllableCountMismatch)
                return nil
            }
            // typed_syllables 必须与 expectedSyllables 一致
            guard let typedSyllablesStr = stringField(w, "typed_syllables"),
                  normalizedProviderSyllables(typedSyllablesStr, expected: expectedSyllables) != nil else {
                reject(.typedSyllablesMismatch)
                return nil
            }
            return .init(text: text, syllables: candidateSyllables,
                        type: .correction, confidence: confidence,
                        typedSyllables: expectedSyllables)

        case .boundedContinuation:
            // 前缀校验：text 必须以 l1_preview 某词开头
            let candidateSyllables = pinyin.split(separator: " ").map(String.init)
            guard !candidateSyllables.isEmpty,
                  candidateSyllables.count == text.unicodeScalars.count else {
                reject(.textSyllableCountMismatch)
                return nil
            }
            // 前缀词校验留给 Rust 端的 validate_l2_continuation_suffix
            return .init(text: text, syllables: candidateSyllables,
                        type: .boundedContinuation, confidence: confidence)
        }
    }

    // ... 现有返回逻辑
}

enum L2CandidateType: String {
    case exact
    case correction
    case boundedContinuation = "bounded_continuation"
}
```

**关键变化**：
1. `exact` 类型保持现有严格校验
2. `correction` 类型只校验候选自身拼音格式，不要求与用户输入相同
3. `boundedContinuation` 类型的前缀校验留给 Rust 端
4. 增加 `typedSyllablesMismatch` 拒绝原因

### 3.4 Rust 读音证明变更

**修改 `Engine::prove_l2_candidate`（`core/crates/engine/src/engine/parse_proof.rs`）**：

```rust
pub fn prove_l2_candidate(
    &self,
    claim: &L2CandidateClaim,
    stamp: &L2RegistrationStamp,
) -> Result<L2CandidateProof, ProofError> {
    match claim.mode {
        L2CandidateMode::Exact => {
            // 现有逻辑：严格验证候选覆盖完整 key span
            self.prove_exact_candidate(claim, stamp)
        }

        L2CandidateMode::Correction => {
            // 新增逻辑：只验证候选自身读音合法，不要求匹配 typed_syllables
            self.prove_correction_candidate(claim, stamp)
        }

        L2CandidateMode::BoundedContinuation => {
            // 新增逻辑：验证前缀词+延续词都合法
            self.prove_continuation_candidate(claim, stamp)
        }
    }
}

fn prove_correction_candidate(
    &self,
    claim: &L2CandidateClaim,
    stamp: &L2RegistrationStamp,
) -> Result<L2CandidateProof, ProofError> {
    // 1. 验证候选文本的读音是否与 candidate_syllables 一致
    let proof_path = self.dictionary.prove_reading(
        &claim.text,
        &claim.candidate_syllables,
    )?;

    // 2. 不验证 typed_syllables（用户输入可以是错的）

    // 3. 可选：计算编辑距离，confidence 太低可拒绝
    let edit_distance = compute_syllable_edit_distance(
        &claim.typed_syllables,
        &claim.candidate_syllables,
    );
    if edit_distance > MAX_CORRECTION_DISTANCE {
        return Err(ProofError::ExcessiveCorrection);
    }

    Ok(L2CandidateProof {
        kind: ProofKind::Correction,
        proof_path,
        edit_distance: Some(edit_distance),
        confidence: claim.confidence,
    })
}
```

**关键变化**：
1. 新增 `ProofKind::Correction` 和 `ProofKind::BoundedContinuation`
2. `prove_correction_candidate` 只验证候选自身读音，不要求匹配用户输入
3. 可选：增加编辑距离上限（如 3），避免"完全无关的词"通过
4. 保留 `confidence` 字段供后续排序

### 3.5 去重逻辑调整

**保持现有去重范围**（Rust `L2Overlay::install_with_first_row`，行 248-305）：
- 只与 L1 **首行**去重（`first_row_count`）
- L1 首行外的词允许 L2 重复
- L2 内部互相去重
- L2 槽位上限 1-2 个（`replacement_slots`）

**无需修改**：现有去重逻辑已经足够宽松，符合"AI 多给选择"的目标。

### 3.6 UI 变更

**统一 AI 星标**（2026-10-25 用户要求，`CandidatePanelController`）：
- 补充、纠错、有界延续和长输入候选均使用原先的单色五角星，不按类型区分图标
- 复用现有星标尺寸、间距与颜色，减少视觉干扰
- 星标由面板独立绘制，不拼入候选正文、上屏文本、读音证明或学习数据

**实现位置**：`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`

### 3.7 历史记录利用

**复用现有 `context.segments`**（`AIL2ContextRecord`）：
- 追加最近上屏的 5-10 个词
- 优先级：当前输入证据 > 短期上下文 > 用户词频 > 通用模型偏好
- 用户纠正过的 AI 选择降低同类结果优先级

**实现位置**：Rust `runtime.l2_request_context()`（`core/crates/ffi/src/host/l2.rs`，行 67 附近）

---

## 4. 实施计划

按 5 个阶段推进，每个阶段都要测试验证：

### Phase 1：诊断指标与基线测量（1-2 天）

**目标**：区分"模型未返回"和"客户端丢弃"，保留当前 L1 行为。

**任务**：
1. 在 `CloudCodec.decodeL2` 增加详细拒绝计数（`rejectionCounts`）
2. 在 `prepare_l2_publication` 增加 `l2_diagnostic` 埋点（accepted/rejected 分类统计）
3. 运行基线测试，收集当前拒绝率数据
4. 输出报告：模型返回率、Swift decode 拒绝率、Rust proof 拒绝率

**验收**：
- 能准确统计每种拒绝原因的数量
- 不改变任何产品行为

### Phase 2：实现 exact 与 correction 模式（3-5 天）

**目标**：覆盖 `xueyuxinfeng → 血雨腥风` 纠错场景。

**任务**：
1. 扩展 AI 输出 schema 到 v2（向后兼容 v1）
2. 修改 `CloudCodec.encodeL2` prompt
3. 修改 `CloudCodec.decodeL2` 解码逻辑（分 type 校验）
4. 扩展 Rust `L2CandidateClaim` 和 `ProofKind`
5. 实现 `Engine::prove_correction_candidate`
6. UI 沿用统一 AI 星号标记
7. 单元测试：exact、correction、混合场景

**验收**：
- 输入 `xueyuxinfeng`，候选框显示"血雨腥风"，使用原有 AI 星号标记
- L1 候选（"学于新丰"等）保持首位
- L2 correction 候选追加到首行末尾（1-2 个槽位）
- 所有 L1 测试通过，无回归

### Phase 3：停顿触发与长拼音串查询（2-3 天）

**目标**：处理"章回体 → 章回体小说"延续场景。

**任务**：
1. 实现 `bounded_continuation` 类型解码
2. 实现 `Engine::prove_continuation_candidate`
3. 2026-12-30 修订 · 云端在 150 ms 防抖后每代最多自动请求一次，首次即具备延续和上下文整句的时间资格。仅本地保留 100 ms 防抖及短输入（不超过三音节）稳定停顿至 500 ms 后最多补发一次延续请求的行为。上下文是否存在与时间资格相互独立。
4. UI 沿用与其它 AI 候选一致的星号标记
5. 测试：短词延续、长拼音串、用户翻页冻结

**验收**：
- 输入 `zhanghuiti` 停顿 500ms，显示"章回体小说"，使用统一 AI 星号标记
- 延续词不生成完整句子（如"章回体小说主要讲述……"应被拒绝）
- 用户翻页后 L2 候选冻结

### Phase 4：历史记录排序与反馈学习（3-4 天）

**目标**：利用用户历史提升预测准确度。

**任务**：
1. 扩展 `context.segments` 包含最近 5-10 个上屏词
2. 在 prompt 中传递历史上下文
3. 记录用户对 L2 候选的接受/跳过/纠正行为
4. 降低用户纠正过的相似候选优先级
5. 测试：历史记忆、冷启动、隐私保护

**验收**：
- 用户最近输入过"血雨腥风"，下次输入 `xue` 时优先显示
- 用户纠正过"学于新丰 → 血雨腥风"，下次 `xueyuxinfeng` 直接显示"血雨腥风"
- 敏感输入（密码字段）不进入历史

### Phase 5：promotion 评估（可选，3-5 天）

**目标**：评估是否放宽首词置换的证据门。

**任务**：
1. 分析 Phase 2-4 数据：correction 准确率、用户接受率、误纠率
2. 如果 correction 准确率 >90%，考虑允许高 confidence correction 置换首词
3. 增加 promotion 回退机制（用户删除后恢复 L1 首词）
4. A/B 测试：promotion vs 仅追加

**验收标准**：
- promotion 误置换率 <5%
- 用户满意度调查
- 决定是否合并到主分支

---

## 5. 测试计划

### 5.1 单元测试

**Swift 端**（`CloudCodecTests.swift`）：
1. `test_decodeL2_exact_mode`：验证 exact 类型严格校验
2. `test_decodeL2_correction_mode`：验证 correction 类型放宽校验
3. `test_decodeL2_bounded_continuation`：验证前缀+延续
4. `test_decodeL2_mixed_types`：混合 exact + correction
5. `test_decodeL2_backward_compat_v1`：v1 schema 仍可解析

**Rust 端**（`l2_contract_tests.rs`）：
1. `test_prove_exact_candidate`：exact 模式读音证明
2. `test_prove_correction_candidate`：correction 模式读音证明
3. `test_prove_correction_excessive_distance`：编辑距离超限拒绝
4. `test_prove_continuation_candidate`：bounded_continuation 前缀+延续
5. `test_overlay_dedup_first_row_only`：去重范围验证

### 5.2 集成测试

**端到端场景**：
1. **纠错场景**：
   - 输入 `xueyuxinfeng`，验证"血雨腥风"出现并带统一星号标记
   - 输入 `zhongguorenming`（`min` 误打成 `ming`），验证"中国人民"使用同一星号标记
2. **延续场景**：
   - 输入 `zhanghuiti` 停顿，验证"章回体小说"使用同一星号标记
   - 输入 `rengongzhineng`，验证"人工智能算法"使用同一星号标记（如果词库支持）
3. **混合场景**：
   - 输入 `xueyuxinfeng`，验证 L1 exact（"学于新丰"）+ 带星号的 L2 correction（"血雨腥风"）
4. **去重场景**：
   - L1 首行已有"章回体"，L2 不重复显示"章回体"，但可显示带统一星号的"章回体小说"
5. **冻结场景**：
   - 用户翻页后，L2 候选冻结不更新
   - 用户继续输入，L2 解冻并重新请求
6. **乱序响应**：
   - 快速输入 `abc` → `abcd` → `abcde`，验证晚到的 `abc` 响应被丢弃
7. **AI 超时**：
   - 模拟网络延迟 5s，验证 L1 正常工作，L2 超时后静默丢弃
8. **敏感输入**：
   - 在密码字段输入，验证 L2 请求不发送

### 5.3 性能基线

**P95 延迟要求**（v2.0 §2.7 + §10.1）：
- 按键事件处理：≤ 5 ms
- L1 首次候选可见：≤ 20 ms
- L2 结果校验与应用：≤ 2 ms
- L2 本地轻量推理：尽量 ≤ 30 ms（如果引入本地模型）
- AI 网络请求超时：1-3 秒（不阻塞输入）

**统计要求**：
- 必须按 P50 / P95 / P99 分别统计
- 禁止仅报平均值

**性能测试**：
1. 高频输入测试：每秒 5 个按键，持续 30 秒
2. 长拼音串测试：输入 20+ 音节，验证 L2 不阻塞
3. 并发请求测试：快速切换输入，验证旧请求正确取消

### 5.4 质量指标

**需要收集的数据**：
- **可见率**：L2 候选在候选框出现的比例
- **接受率**：用户选择 L2 候选的比例
- **纠正率**：用户删除 L2 候选重新输入的比例
- **重复率**：L2 与 L1 重复（去重失败）的比例
- **误置换率**：promotion 错误置换 L1 首词的比例（Phase 5）
- **击键节省率**：使用 L2 vs 不使用 L2 的平均击键数差异

**目标**：
- L2 可见率 >50%（当前可能 <10%）
- L2 接受率 >20%
- L2 纠正率 <10%
- L2 重复率 <5%

---

## 6. 风险评估

### 6.1 候选噪声增加

**风险**：放宽纠错后，AI 可能返回大量低质量候选。

**缓解措施**：
1. 保持 L2 槽位上限 1-2 个
2. 按 confidence 排序，只显示高置信候选
3. 增加编辑距离上限（如 3），拒绝"完全无关的词"
4. 用户可在设置中关闭 L2 或调整槽位数量

### 6.2 模型误解输入

**风险**：AI 将输入误解成完全无关的词（如 `xueyuxinfeng` → "学而优则仕"）。

**缓解措施**：
1. Rust 读音证明仍是最终门槛，误解的词会被拒绝（除非恰好也是合法读音）
2. 限制编辑距离，避免跨度过大的纠错
3. 用户纠正反馈降低相似误解的优先级

### 6.3 continuation 退化成整句续写

**风险**：`bounded_continuation` 可能退化成"我的爱好是……"式整句生成。

**缓解措施**：
1. Prompt 明确："ONE short word or fixed phrase, NOT complete sentences"
2. Rust 校验延续部分长度上限（如 8 字符）
3. 校验延续部分必须是词典词条或固定短语（不能是任意文本）

### 6.4 用户不信任 AI 候选

**风险**：多显示低质量候选后，用户对 AI 功能产生不信任。

**缓解措施**：
1. 原有统一星号标记区分 AI 候选与 L1 候选，不区分 AI 候选类型
2. L1 永远保持首位，AI 只是补充
3. 用户可随时关闭 L2 功能
4. 持续监控质量指标，及时调整

---

## 7. 未决问题

1. **编辑距离上限**：correction 模式应该容忍多大的拼音差异？建议初始值 3，根据实测数据调整。
2. **continuation 长度上限**：延续部分最多几个字？建议 4-8 字符。
3. **promotion 时机**：Phase 5 是否启用首词置换？需要 Phase 2-4 数据支撑决策。
4. **本地模型**：是否需要引入本地轻量推理模型（如 ONNX）？当前依赖云端 API。
5. **双拼支持**：双拼模式下 `typed_syllables` 应该是原始编码还是解码后拼音？建议解码后，与 L1 一致。
6. **历史隐私**：历史记录是否需要用户明确授权？建议默认启用，提供清除选项。

---

## 8. 实施约束

1. **使用 worktree 隔离开发**：
   ```bash
   cd /Volumes/TBU/Workspace/Lingxi
   git worktree add ../lingxi-l2-flexible .
   cd ../lingxi-l2-flexible
   git checkout -b feature/l2-flexible-matching
   ```

2. **每个 Phase 独立分支**：
   - `feature/l2-flexible-matching-phase1`（诊断）
   - `feature/l2-flexible-matching-phase2`（exact+correction）
   - `feature/l2-flexible-matching-phase3`（continuation）
   - `feature/l2-flexible-matching-phase4`（历史）
   - `feature/l2-flexible-matching-phase5`（promotion，可选）

3. **测试验证后合并到 main**：每个 Phase 必须通过所有测试后才能合并。

4. **性能回归检查**：合并前必须确认 P95 延迟无回归。

---

## 9. 参考资料

- **技术调研**：[L2 架构与数据流分析](../research/2026-10-24-l2-architecture-analysis.md)
- **决策依据**：[L2 重构决策依据](../research/2026-10-24-l2-redesign-rationale.md)
- **qingjian 参考**：`/Volumes/TBU4/Github/qingjian`（学设计思路，不依赖代码）
- **v2.0 规范**：[键盘输入 v2.0 规范](../plans/2026-10-20-keyboard-input-v2-spec.md)
- **现有 L2 设计**：
  - [Cloud L2 Correction Candidates Design](2026-10-15-cloud-l2-correction-candidates-design.md)
  - [Rust Cloud L2 Design](2026-10-17-rust-cloud-l2-design.md)
  - [L1-L2-L3 Behavior Revision Design](2026-10-18-l1-l2-l3-behavior-revision-design.md)

---

**状态**：✅ Spec 已获授权；实现完成与否以最终验收和测试证据为准。
