# L2 键入历史增强实施计划

> 实施使用 `superpowers:subagent-driven-development`。按用户指定的双线独立工作树执行，任务各自验证和提交，按依赖汇合到本任务集成分支。对照[用户已批准的设计](../specs/2026-12-09-l2-typing-context-design.md)。

**目标**：让当前目标内最近的、经回读确认的上屏稳定地帮助 L2 消歧，并用独立留出集测量收益。长期历史以受控数据在本机离线对照。

**分工**：线一拥有 macOS `InputController`、`TrackBCoordinator` 与历史文件代码。线二拥有 Rust FFI、本地模型回放入口和数据。集成线拥有受控端到端验收、实验报告和功能定位。AI 层独立于 L1。平台证据留在 Swift，候选来源、发出身份、回包校验和排序由 Rust 管理。

## 全局约束

- 从 `codex/l2-typing-context` 的已批准设计创建两棵独立工作树（各一个 writer）。在集成分支合并已验证的本地提交，保持 `main` 和已安装输入法资源原状。先完成同一线相互依赖的任务，再做一次集中完整编译。参考仓库未挂载，参考比较沿用设计中的历史源码证据。参考调查子任务超时，直接源码与参考图谱核对仍待环境恢复。
- 生产历史只来自确定的同目标 L1 中文确认项及允许的确定性标点。普通 L1 关闭 AI、断网、模型不可用、超时和出错时必须完整工作。保留现有候选冻结、读音证明、已选前缀、星标、补充槽位、全拼／双拼和用户主动偏好。生产没有跨目标或跨会话历史，安全输入与未知目标不进入历史链。
- 历史 TTL `300_000` 毫秒，现有请求 `8` 段／`512` UTF-8 字节。本地模型使用末尾 `64` 个 Unicode 标量、严格证明后的最多 `12` 个候选。云端发完整语义段并维持现有授权及最小化范围。保持 C ABI、现有 wire 字段、历史 JSONL 与偏好键兼容。保留既有评分判断和上线阈值。
- 新评测只用获许可的公开文本或可分发的合成夹具。固定模型、运行时、词库和评测输入哈希。未见集的报告与可用于调试的开发集隔离。测试写入使用新临时目录，用受控 provider 验证网络发送。禁止读真实键入历史或真实云端账户设置。计时样本在并行编译结束后采集。
- `RUST test -p ai` 表示从 `core/` 运行 `bash ../apple/Scripts/cargo-guarded.sh cargo test -p ai --locked --offline`。其他子命令同理，`--locked --offline` 放在测试或 Clippy 消费的 `--` 之前。`cargo fmt` 本身不接受这两个参数，仍走内存脚本。线二每次 Cargo 前检查 `MemAvailable`，低于 4 GiB 等待并重新检查，使用仓库脚本。macOS 记录脚本用 `vm_stat` 计算的可用内存估计。`SWIFT` 从工作树根运行 `LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a" swift test --package-path apple/macos --disable-automatic-resolution …`。在某个工作树首次运行 `SWIFT` 前，先用 `RUST build --release -p ffi` 建库。CLI 示例测试单独运行。每个测试命令以退出码 0、选中测试数大于零、预期启用测试确实执行为通过。

## 重点反例

| 输入或时序 | 应满足的行为 | 负责任务 |
| --- | --- | --- |
| 客户端对象和偏移相同，光标前实际文本变化 | 精确回读失败后撤销历史与旧结果 | 1、4 |
| 一句多次提交累计超 512 字节，以及单次提交超 512 字节 | 本地保留近端完整回执，云端仍按整段预算；单笔超限时不跳回更旧的文本 | 1、3 |
| 验证码等敏感文本跨数次提交出现，与异步写入、权限变更交错 | 开放段不得先入队，命中撤销，清理后的旧写入不得回填 | 1、2 |
| 300 秒恰好到期且之后只有 timer 或回包 | 旧历史不能进入发送或发布，L1 可继续使用 | 1、4 |
| 历史词在词库缺席，或历史与当前语境、主动偏好冲突 | 分开报告 L2.A 覆盖、L2.B 排序和误改，无新增上屏权 | 3、4 |

## 任务 1｜线一 · 近期上屏的采集、投影和失效

**文件**：`apple/macos/Sources/InputController/UserHistoryContext.swift`、`apple/macos/Sources/InputController/OwnCommitReceipt.swift`、`apple/macos/Sources/InputController/InputController.swift`、`apple/macos/Sources/InputController/PredictionCoordinator.swift` 及其 `+Cloud.swift`。测试用 `apple/macos/Tests/TrackBTests/UserHistoryContextTests.swift` 与现有 `CloudIntegrationTests.swift` 的平台夹具。

**接口**：沿用 `OwnCommitReceipt` 的文本与 UTF-16 范围、既有 L1 提交已知来源、`AIContextRecord`、`ContextChanged` 和 `L2ProviderMode`。`UserHistoryContext` 增加 `mutating func accept(_ receipt: OwnCommitReceipt, now: UInt64) -> Bool`、`func snapshot(mode: L2ProviderMode) -> AIContextRecord`、`var expiresAt: UInt64?`，保留 `clear()`。宿主限定调用者为已准入的可靠目标和来源。在内部基于既有连续边界及回执维护目标链；`record` 的生产调用由冻结快照取代。任务 2 可继续维护独立的已关闭记录，不能将磁盘读回模型路径。Rust 只消费现有 `AIContextRecord`。

- [ ] 在 `UserHistoryContextTests` 加入 `testRequestModeUsesCompleteReceiptsOrCompleteSegments`、`testSingleOversizedReceiptCannotBorrowOldContext`、`testSplitSensitiveTextClearsPendingContext`，逐例断言 511/512/513 UTF-8 字节、中文多字节、9 段裁取、前后有空格/标点的拼接及敏感链清空。用实际 `OwnCommitReceipt.verify` 构造回执。加入 `testDocumentEvidenceMismatchAndExpiryRevokeL2`，包装现有模拟 IMK 客户端，交换同客户端同范围的文本，及推进固定时钟至 299,999/300,000 ms，断言无已过期回包或旧发布。测试不得通过写文件制造生产上下文。
- [ ] 运行 `SWIFT --filter 'UserHistoryContextTests|CloudL2IntegrationTests'`，记录当前失败的行为断言或新增接口缺失。
- [ ] 把采集接到 `InputController.apply` 和 `committedSemanticBoundary` 的现有来源。按 `sessionId`、activation、实际客户端对象、UTF-16 相邻性和编辑代际绑定，验证真 L1 中文 candidate commit 与白名单确定性标点。原始回车、语音、粘贴、L2 或失败提交断开链。`OwnCommitReceipt.verify` 的精确文本比较及额外自产范围验真采用 UTF-8 字节相等，拒绝可规范等价但字节不同的文本。沿原有 `InputPrivacyDecision` 校验已知安全权限，再检查当前及连续的有界合并文本。
- [ ] `TrackBCoordinator` 在提交、权限或编辑边界生效时，按当前 provider 更新一次 `ContextChanged`。激活建立空快照，移除 `loadFromFile` 的生产连接。按键走冻结状态和常量次数的失效判断；在 dispatch、回包及实际发布／选择的边界上，用当前无选中文本的选区及可信标记区定位连续前文，精确回读有限自产范围。无法定位或核验时撤销历史、借用现有无历史请求或 L1 回退，旧回包不得重新打 stamp 或清掉更新的候选。只读自产范围，不读取其余宿主文本。TTL 到达时更新 revision，覆盖独立定时回调。
- [ ] 运行 `SWIFT --filter 'UserHistoryContextTests|CloudL2IntegrationTests|InputControllerV2UITests'`。核对一次编辑边界只推进一次确认的 context revision，旧回包延迟不会干扰后续发现的证据，也没有二次提交。提交 `fix: bind L2 history to verified recent commits`。

## 任务 2｜线一 · 历史持久化与内容日志

**依赖**：任务 1。**文件**：`apple/macos/Sources/InputController/UserHistoryContext.swift`、`apple/macos/Sources/InputController/UserHistoryPersistence.swift`、`apple/macos/Sources/InputController/PreferencesWindowController.swift`、`apple/macos/Sources/AIProvider/CloudLanguageModelProvider.swift`；测试为 `apple/macos/Tests/TrackBTests/UserHistoryPersistenceTests.swift`。

**接口**：沿用 `UserHistoryPersistence.Entry`、`Config`、现有 `append(entry:)` 和 `cleanup(config:completion:)`。新增 `static func invalidatePendingWrites()`，由现有权限或清理入口失效旧代际。缓存与回读仍以任务 1 为准。任何新日志只用状态、数量或大小。

- [ ] 添加 `testHistoryWritesOnlyClosedScreenedSegments`、`testPendingHistoryAppendDoesNotRestoreCleanedHistory`、`testLegacyHistoryRecordRemainsReadable`。使用现有可控串行队列与临时 JSONL，确保敏感文本不写盘、无正常句界的未决段不上盘、正常关闭时写入一次、旧权限代际下的 append 在清理或权限改变后不能回填。测试保留对旧无 `receipt` JSONL 的解析覆盖，断言生产激活不将其转成上下文。
- [ ] 运行 `SWIFT --filter 'UserHistoryPersistenceTests|UserHistoryContextTests'`，观察未准入写入场景失败。
- [ ] 复用异步串行文件队列，使用在入队前捕获并于写提交前核对的写入代际。清理与追加共享文件队列，代际同步模型要覆盖先入队、后清理和配置重载竞争。已关闭段通过同一敏感筛查后才入队。现有偏好管理、磁盘上限、清理和旧格式兼容继续工作。删掉只服务于激活恢复的逻辑，保留实际旧版读取用途。清理 `[HISTORY] Appended entry` 与 `[L2Run] decoded` 等历史生产调用链的原文或候选日志，测试日志事件保留计数。
- [ ] 重跑持久化和上下文测试。人工检查只由代理执行，以定点 `rg` 搜索日志点附近的 `entry.text`、`raw.words.*text` 和 `normalized_pinyin`，核对字段没有进入公开日志。提交 `fix: screen and serialize L2 history writes`。

## 任务 3｜线二 · Rust 冻结校验与可重复回放

**文件**：`core/crates/ffi/src/host/local_context_score.rs`、`core/crates/ffi/src/host/local_context_score/tests.rs`、`core/crates/cli/examples/local_context_replay.rs`、`core/tools/experiments/local_context_replay.py`、`core/tools/experiments/test_local_context_replay.py`、`apple/macos/Tests/AIProviderTests/LocalContextModelTests.swift`。在 `core/tools/experiments/typing_context/` 保存新的 `dev.jsonl`、`heldout.jsonl`、`manifest.json`。不编辑封存数据和报告。

**接口**：保留 `prepare_local_context(&self, privacy: u32, stamp: &L2RequestStamp, payload: &mut L2ProviderRequest, snapshot: &CandidateSnapshot) -> Option<PendingLocalContext>`、`AiRuntime::l2_request_context()` 及 `ContextRecord::request_window(max_segments, max_bytes)`。提取可由 FFI 与离线回放共同使用的 `pub fn local_context_model_input(context: &ContextRecord, selected_prefix: &str) -> Option<String>` 到 `core/crates/ai/src/local_context_score.rs` 并 re-export，统一 Rust 64 标量规则。Swift 模型端保持现有载荷与现有 digest 对账。离线示例沿用原 `gate`、`pool` 输入，新增 `input`，字段 `id`、`segments`（相同 `segment_id`/`text` 结构）及 `selected_prefix`，输出 `{id,context}`，`context` 为最终模型输入或 `null`。用独立对照输入驱动封存以外的原生 Swift 回放。

- [ ] 新增窗口回放及 FFI `model_context_replay_matches_request_after_target_or_provider_change` 检查。按冻结后的原始字节比对 Rust 与 Swift 的 64 Unicode 标量尾部，覆盖跨标点、组合符、非 BMP、已选前缀、无上下文、8 段及 512 字节。构造变更上下文后投递旧结果，确认不能通过请求、候选、proof 或 digest 检查。测试重复 id、超预算、内容 digest 不符和不可信载荷不进入评分。
- [ ] 执行 `RUST test -p ffi --lib local_context`、`RUST test -p cli --example local_context_replay`、`python3 -I core/tools/experiments/test_local_context_replay.py`（Python 从仓库根运行），观察新的回放用例在旧实现缺少生产投影时失败。
- [ ] 统一 Rust 模型输入裁剪，沿用现有请求快照和 `pending` 校验。加通用回放模式，保持旧 CLI 和封存回放模式不变。Swift 原生评分复用 `LocalContextSession` 并对齐实际 `LocalContextInput.context`，数据与校验由新清单提供。对新输入显式验证拒绝、排除和运行数量，避免缺资源或空样本跑出空绿。无模型或字典时产品继续正常回退，准确率验收停止。
- [ ] 按设计写开发及独立留出数据，先冻结输入、标签、分组、排除规则和许可。索引按来源／模板簇切分，新独立留出不用于调参。对 `shihaizhe`／`uihdve` 同时保留正式词库缺词回放和含目标词的受控对照，分别报告 L2.A 与 L2.B。区分候选缺席、严格预览缺席、模型未知字符和语义结果。长期历史用同源合规、时间上先于目标的独立文本构造，保证没有目标后文或泄漏标签，其分布不当作真实习惯统计。
- [ ] 复跑上述三个命令和 `SWIFT --filter LocalContextModelTests`，使用已经校验的模型与独立 manifest 运行真实原生回放。冻住模型 `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f`、tokenizer、原生 ONNX Runtime 1.24.2 构建身份及词库哈希。先确认生产窗与回放语义一致。提交 `test: replay L2 typing history through production scoring`，把可复跑命令及样本清单交给任务 4。

## 任务 4｜集成线 · 输入到上屏验收和文档

**依赖**：任务 1、2、3。**文件**：`apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift`、`apple/macos/Tests/TrackBTests/MixedInputUILatencyTests.swift`（现成入口，只有覆盖缺口时修改）、`apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift`、`docs/eval/2026-12-09-l2-typing-context.md`、`docs/reference/FEATURE_LOCATOR.md`、`FEATURE_LOCATOR.md`。

**接口**：在集成分支合并两条线各自验证过的提交，使用生产调度、现有本地／受控云端 Provider、Rust 和 AppKit 验收。复用现有 `offline_local_validation_and_apply_distribution` 与 `testProductionInputToPanelLatency` 的计时入口。

- [ ] 增加完整按键回放 `testVerifiedRecentHistoryReachesProviderAndSelectionOnce`。覆盖全拼与小鹤双拼的连续作文及超限场景、AI 关闭、模型缺失、应用切换、权限变化、候选冻结、乱序、用户主动偏好、无授权零发送。受控 provider 检查已脱敏的实际请求，仅本地尾部不得出现在云端。以一次正确候选上屏、更新的 L1 仍可选为最后断言。对触发旧问题的用例在基线 `c30cfc61` 同入口验证差异，区分缺实现和旧测试未覆盖。
- [ ] 跑 `RUST test --workspace`、`RUST test --workspace --all-targets --all-features`、`RUST build --release -p ffi`，`SWIFT` 全套和新测试显式过滤。再从 `core/` 跑 `bash ../apple/Scripts/cargo-guarded.sh cargo fmt --all -- --check` 与 `RUST clippy --workspace --all-targets --all-features -- -D warnings`。在禁用网络的测试中验证 L1 无回归。控制复用基线固定资源，发布级物理测量未执行时按实际边界记录。
- [ ] 用新冻结留出数据运行同一字典和 ONNX Runtime 的配对对照。记录 L1、旧 L2、近期、新近期无历史或打乱、长期离线五组，保留样本数、Top-1、MRR、池命中、救回／误改及来源簇 CI95。按设计仅在净增益和 CI95 下界均为正、旧正确首项误改为零且安全反例无错误发布时接受评分改动，否则在同一分支保留正确性修复及旧评分有效行为。不要用旧 163 例留出调参或给剩余功能报成功。
- [ ] 在同机同夹具独立测基线和改动后的采集、请求构造、真实模型、Rust 验证与置换、按键处理和可见首绘。以相同选定资源运行 release Rust 忽略的计时测试和 `LINGXI_UI_PERF=1` 的 Swift 性能测试，工件写隔离临时目录。分阶段报告 P50/P95/P99 和样本量，注明环境及 UI 输入类型。报告请求字节、普通按键历史扫描和分配变化、生产代码和测试文档各自净行数、速度比及目标差距。默认预算为按键 5 ms、L1 首候选 20 ms、L2 校验应用 2 ms（均 P95）。
- [ ] 写实测证据及未验收项，更新 `docs/reference/FEATURE_LOCATOR.md` 为当前正文，根 `FEATURE_LOCATOR.md` 改成兼容入口并验证相对链接。明确指出本轮修正的文档与行为差异，保存历史设计的时间范围，链接批准设计及报告。用独立审阅覆盖两个分支的集成 diff，修复有效发现后运行对应回归。提交 `docs: verify L2 typing history and refresh feature references`，向用户报告本地分支身份。
