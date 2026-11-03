# Lingxi 键盘 v2：审计与交付（现状矩阵）

**状态：部分交付。** §2–§7 是已实现且有代码/测试证据的部分；§8–§9 是未实现、未验证、缺数据的部分。二者不可混读。

本文替换本文件早前版本。那一版描述的是旧阶段（promotion 只到 wire、L1 补充槽未接线、方案仅全拼 + 小鹤、学习清除未落地、性能只有 synthetic 夹具），与当前代码不符，其叙述作废；仍然成立的分层结论（Rust 核心 / Swift 宿主职责划分）保留。

## 1. 验证口径（先读这段）

- **历史节点**：`Controller 10 / FrameGate 38 / Panel 204（skip 1）/ TrackB 229（skip 2）` 是**某一源码节点**的 focused 结果，不代表当前 HEAD 的全量口径，也不可与更早轮次（Rust 1432 / XCTest 1031）相加。
- **上一轮全量 gate** 的 `cargo test --workspace` 1432 passed 与 `swift test` 1031 passed 同属**历史记录**，不是当前结论。
- **Rust v3 已冻结**（§11.1）；**Swift v4 已完成最终验证**（§11.2）：`swift test --build-path /tmp/lingxi-final-v3-swift` exit 0，XCTest 1158 executed / 0 failed，Swift Testing 132 executed / 0 failed。早前“Swift v3 final 待跑”的表述作废，不再引用。

## 2. L1（当前输入串直接候选）

独立实现，不依赖 L2/L3。promotion 投影安装后 **L1 基线完整保留**，但按目标类型是两种不同形态：

- **目标是既有 L1 候选**（`l1_index` 指向完整 L1 基线，Rust 校验其文本仍然一致）：做 stable slot move，**总槽数仍是 N**——promoted 目标移到首槽，**原首选仍在表内**，其余候选项保持原有相对顺序，**不复制**任何候选。
- **目标是当前 overlay 已注册的 L2 新词**：以独立 token 插入首槽，**总槽数变成 N+1**，完整原 L1 候选一个不少地排在后面。

两者都不成立即判为不可执行的 grant，不猜测目标。
契约位置：`core/crates/ffi/src/host/l2_promotion_apply.rs`（`resolve_grant_target`）。

## 3. L2：补充槽与 promotion

### 3.1 已落地的 ABI（真实链接）

| 入口 | 位置 |
|---|---|
| `lx_host_l2_promotion_readiness` | `core/crates/ffi/src/ai_abi.rs:380` |
| `lx_host_apply_l2_promotion` | `core/crates/ffi/src/ai_abi.rs:396` |
| `lx_host_l2_promotion_snapshot` | `core/crates/ffi/src/ai_abi.rs:415` |
| `lx_host_select_l2_promotion_target` | `core/crates/ffi/src/ai_abi.rs:431` |
| `lx_host_clear_learning_statistics` | `core/crates/ffi/src/host.rs:1458` |

执行体在 `core/crates/ffi/src/host/l2_promotion_apply.rs`，生命周期固定：`record_l2_claim` → gate 判定 `Promote` → `stage_promotion` → `apply_l2_promotion` 安装投影表 → `select_projection_target` / Space / 数字 / 鼠标统一上屏。

### 3.2 关键不变量（代码注释即契约）

- apply **不推进** input generation ⇒ 同一 generation 内的旧 payload 只能靠 `display_revision` + `stable_id` 拒绝，不靠候选文本或下标。
- 每个输入最多 apply 一次（pending 被 `take`）。
- 失败路径零改动：所有校验先于任何 mutator 执行。
- 投影安装不触碰 `display_to_base` / `mixed_v2_active`，因此 `l2_snapshot()` 与 `lx_host_select_l2_candidate` 的原语义保持完整。

### 3.3 稳定身份与展示投影

`stableID` 是 Rust 分配的**永不复用 opaque id**（0 保留 = 无 id）。Swift 侧 `apple/macos/Sources/RustHostBridge/L2PromotionSnapshot.swift` 只按 opaque id 查槽位，不按文本、不按下标；投影表是“统一展示投影”的唯一权威。readiness 的 `canApply` 要求 pending 且无拒绝，并具备完整的 `(displayRevision, stableID, target)`。

### 3.4 新词 promotion 与补充槽的边界

新词 promotion 走 **N+1 独立 token**：原 token 保留原义，被推荐的新词作为独立 slot 进入投影。**promoted 的 token / 文本会从附加槽中排除**，不会以“补充项”身份再出现一次；其他合法补充词仍各自占用 1–2 个**独立附加 slots**，不挤占普通 L1 槽。AI star 是纯元数据（`showsPromotionStar` / `promotionStarRect`），不混入候选文本，AX 后缀为「AI 推荐候选」。

### 3.5 Swift 执行端

`apple/macos/Sources/InputController/InputController.swift`：

- `promotionInstalled`（:360）是唯一权威状态；
- `selectPromotionCandidate`（:977）走 `bridge.selectL2PromotionTarget`，异常 / stale 时只消费不回落 L1；
- `visibleSnapshot`（:1818）仅在 `frameGeneration` 与 frame 匹配时采用投影 slot，slot 缺失或 generation 不符则空可见集 fail-closed；
- `trackBPublishL2`（:2181）→ `applyPendingL2Promotion`（:2217）：readiness.canApply → applyL2Promotion → 校验 frame/error/snapshot → `apply(frame:)`。

Space / 数字 / 鼠标 / AX 提交全部经 signed projection domain；promoted token 的原 L1 身份不被复用。

### 3.6 首行报告与 overlay 失效

`firstRowAbsoluteIndices`（panel `CandidatePanelController.swift:279`，listView :972）：**已 installed 的投影在同一 generation 内即使 count 改变也保留**，只更新布局 geometry（首行可见集合）；**未 installed 的旧 overlay 才会在真实 count 变化时失效清除**；generation 变化时一律不保留。真实 App 与多屏场景仍未验。

## 4. L3：默认关闭的跨 App 安全能力

`l3AutoSentenceCorrection` 默认 `false`（`apple/macos/Sources/HostSupport/LingxiConfiguration.swift:45`），且开关只表达用户意图——真实自动替换还需独立有效的 `l3AutoConsent`（:44、:204–211）。capability 由进程内注册表 `LingxiHostCapabilityRegistry` 绑定到宿主 client，未注册 / 反注册 / 键不匹配 = unavailable，一律 fail-closed。

能力未知、或宿主不支持安全替换时，默认只走**检测**（detection）路径，不做任何写入；显式注册 capability 的路径已有自动事务实现（锚点 / revision / 精确回读校验 + 原生撤销组），但真实 App 中的整句替换与 undo **未验证**，因此不声称通用原生替换已验。

## 5. L4：主动一次回复

- 面板 `.nonactivatingPanel`，不激活本 App 即可成为 key window（`QuickReplyWindowController.swift:23–38`）。
- 用户点击「一键回复」后才**读取一次**剪贴板，生成预览；再由用户**显式确认**插入当前光标位置。**不自动发送、不后台轮询**；confirm 前复核焦点与隐私；generation 拒绝旧 preview，编辑即失效重算。
- 记忆：`QuickReplyMemoryStore` 持久 contact / style / background / imported history（导入文件按 UTF-8 校验）；**显式 Save** 才写盘，逐次 upload checkbox 默认 **Off**。
- **会话生命周期**：同一 controller 复用同一会话，不同 controller 会 rebind 并 cancel 旧会话，杜绝两个窗口同时持有可执行 target。
- `QuickReplyCoordinator.begin()` 在任何 gate 之前先清旧 clipboard / target / preview，上一轮残留不会被当成当前请求。
- 真实窗口对象（`QuickReplyWindowController`）的 editing / checkbox / clear 回调均有测试；focused 轮次 89 例是局部口径，不与 §11 全量数字相加。
- ephemeral editor drafts 可显式 upload，不强制持久化。

## 6. 学习状态清除

`lx_host_clear_learning_statistics` 已在 Rust 与 Swift 两侧接通：`InputController.clearLearningStatistics()`（`InputController.swift:2135`），偏好设置按钮 `Preferences.learningStatistics.clear`，二次确认（`PreferencesWindowController.swift:932–957`）。

语义边界（不可扩大解读）：清除 counts / 短期 n-gram / context 等**热状态**，保留用户词条 words / tombstones / tick / config / default dict；composition 处于活跃态时 Deferred 拒绝；marker 防 crash 回填。**不能声称“全部历史文字已删除”。**

## 7. 输入方案

全拼 + 小鹤 / 自然码 / 微软 / 搜狗 / 智能ABC / 加加 / 紫光，共 8 项：

- Rust：`BUILTIN_TABLES`（`core/crates/pinyin/src/shuangpin/mod.rs:18`）七张双拼表，共享解码在 `shuangpin/scheme.rs`。
- FFI：`SCHEME_NAMES` 冻结 `0 = quanpin … 7 = ziguang`，其余值 `InvalidArgument`（`core/crates/ffi/src/host.rs:708–725`）。
- Swift：`setScheme` 偏好接线（`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:194`，setter 与取帧在同一 handle 上连续完成）。

分号键：`Engine::can_accept_input_key()`（`core/crates/engine/src/engine.rs:479`）只在 `;` 构成合法第二键解码对时放行；单键 `;` 永不成音节（`decode_single(';') == None`），`;;` 同样不成音节；显示拼音不参与上屏，Enter 仍上屏原始组合键，并有回归测试（`core/crates/engine/tests/shuangpin_input.rs`）。

## 8. 未实现 / 未验证（不得计为完成）

1. **风险测量与真实校准仍未完成，但完整 Exact 已有独立的本地策略路径**：短词 / 上下文依赖 promotion 仍要求 `RiskSignal::Unmeasured` 不得放行、`promotion_calibration = None` / `CalibrationNone` 与 strict budget 会使该旧策略保持 **OFF**。完整输入（≥4 个已输入音节）若已通过 Rust Exact 全跨度与读音校验，则走新的无上下文 promotion 分支，不依赖校准占位数据；它仍受 request stamp、导航/时间、敏感输入和冲突信号门禁约束。本文旧审计只描述短词风险校准，不得把“calibration None”解读成所有 promotion 都关闭。
2. **L3**：真实 AppKit 富文本替换、跨 App 原生 undo 未验。
3. **其他双拼键位**：国标 GB/T 34947-2017《信息技术 汉语拼音双拼和三拼输入通用要求》目前仅由次级来源确认标准名称，**权威完整键位表尚未核实**；首道 / 小浪的来源与版本未核实。一律按“尚未验证 / 未纳入”处理，不做猜测映射，也不列为 non-goal。
4. 真实 App / 多屏 / 高 DPI / 键盘布局 / Fn·Globe / 各类宿主文本框 / undo / 富文本 / Unicode App 矩阵未验。
5. 端到端可见延迟未测（见 §9）。
6. **增量 / 预计算既未验证也未实现**：每键仍是全量重算（§9 报告 H1/H2）；“上下文真正稳定的走预计算”这条偏好路径**尚未实现**，现有 cancel / debounce / cache 只是响应性手段，不能冒称增量预测。层次也要分开：引擎侧候选是**全量计算**，宿主侧取的是 Rust **已物化的候选 query**，两者的数字不可互推。
7. **原始需求仍缺两块**：一是 AI 被用户纠正后的**统一反馈 / 习惯学习**通路；二是**统一历史清除语义**——现在只有 `lx_host_clear_learning_statistics`（清统计、保留 words）与 L4 侧按联系人的 delete / clear 两条独立路径，没有跨功能一致的“清除历史”。
8. **极窄 / 多屏边界（独立 review 的静态发现）**：
   - `screen < 280 pt` 时，部分直接 `show` 的路径没有统一走 `hide`，窗口 frame 仍被 clamp 在屏内——是展示一致性缺口，不是 frame 越界。
   - 极窄宽度下未绘制的附加槽仍可能被 Tab 高亮，Space 会安全拒绝上屏。
   两条均来自静态阅读，**未在原生窗口复现，也未修**；正常宽度的 clamp 7 项已专项验证，真实多屏仍未验。

## 9. 性能

### 9.1 真实安装词库 FFI 报告（本轮新增证据）

`docs/superpowers/verification/2026-10-20-installed-dictionary-latency.md`。环境：Apple M3 Max / macOS 27.0.1 / Rust 1.96 release；真实 `~/Library/Application Support/Lingxi/dict/base.lx` 52.3 MiB（54,856,656 B，只读）；warmup 200 / sample 2000，nearest-rank；全拼 jianpin 开。

| 词 | 算子 | p50 | p95 | p99（ms） |
|---|---|---|---|---|
| `nihao` | `key_tail_char` | 0.15604 | 0.17896 | 0.20612 |
| `feixiang` | `key_tail_char` | 0.30442 | 0.38708 | 0.45438 |
| `zuzhi` | `key_tail_char` | 0.29746 | 0.34104 | 0.39679 |

首页查询 p50 0.25–0.29 µs，翻页 p50 0.42 µs（与单键相差约三个数量级 ⇒ 走已物化候选表）。宿主建立（open + mmap + parse + `Engine::new`）3.637–3.758 ms（5 轮）。p99 存在长尾样本（如 `sogou/zuvi` max 5.3 ms），做回归门限前需多次运行取分布。

**口径**：这是进程内 Rust FFI 调用预算，不含冷进程启动、Swift 宿主、AppKit 事件分发、候选面板渲染、模型与网络，**不构成 5 / 20 ms 平台验收结论，也不代表用户可见延迟**。

### 9.2 历史 synthetic 口径（不同层，勿混用）

`docs/superpowers/verification/2026-10-20-core-latency.md`：4096 合成候选，按键 p50 / p95 / p99 = 0.684 / 0.794 / 0.834 ms。与 §9.1 是不同词库、不同算子、不同层，只作历史，不可相加或换算。

## 10. 证据路径

- Rust：`core/crates/engine/`（`engine.rs:479` 分号门）、`core/crates/pinyin/src/shuangpin/`、`core/crates/ai/src/l2_promotion.rs`、`core/crates/ai/src/l2_contract.rs`、`core/crates/ffi/src/ai_abi.rs`、`core/crates/ffi/src/host.rs`、`core/crates/ffi/src/host/l2_promotion_apply.rs`
- Swift：`apple/macos/Sources/InputController/{InputController.swift,PreferencesWindowController.swift,QuickReplyWindowController.swift}`、`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`、`apple/macos/Sources/RustHostBridge/L2PromotionSnapshot.swift`、`apple/macos/Sources/HostSupport/{QuickReplyMemoryStore.swift,LingxiHostCapabilityRegistry.swift,LingxiConfiguration.swift}`
- 测试：`core/crates/ffi/src/host/l2/tests.rs`、`core/crates/engine/tests/shuangpin_input.rs`、`apple/macos/Tests/FrameGateTests/PromotionControllerTests.swift`、`apple/macos/Tests/PanelGeometryTests/PromotionProjectionPanelTests.swift`、`apple/macos/Tests/TrackBTests/`、`apple/macos/Tests/HostSupportTests/QuickReplyMemoryStoreTests.swift`
- 性能：`docs/superpowers/verification/2026-10-20-installed-dictionary-latency.md`、`docs/superpowers/verification/2026-10-20-core-latency.md`
- 许可：`core/assets/licenses/shuangpin/SOURCE.md`

## 11. 验证与 gate

### 11.1 Rust v3（已冻结）

- `cargo fmt --all -- --check` 与各 crate 的 `cargo fmt --check` 全部 exit 0（0 处差异）。
- `cargo test --workspace --no-fail-fast` → exit 0；99 suites，**1525 passed，0 failed，3 ignored**。日志：`/tmp/lingxi-final-rust-workspace-v3.log`。
- 3 个 ignored 是设计上需显式启用的用例（release 导航性能、learning 大容量 `LINGXI_CAPACITY_INPUT`），不是本次跳过。
- release FFI 重建 8.08 s；Rust source aggregate SHA-256 `f7364e3b83262c48af340e95c0ed3bd3a462d15d0919b257d54dae8171750fd1`。

### 11.2 Swift v4（最终，取代 pending / 历史 v3）

- 命令：`LINGXI_T7_DICT='/Users/zouguojun/Library/Application Support/Lingxi/dict/base.lx' swift test --build-path /tmp/lingxi-final-v3-swift` → exit 0。
- XCTest：15 个 bundle，**1158 executed = 1153 passed + 5 skipped + 0 failed**；Swift Testing 132 executed，0 failed；两个 runner 分别 129 / 3。
- 5 个 skip 全是条件跳过（native 授权 2 / render 1 / perf 2）；另一个既有的 `CloudCodecTests.rejectsWrongHostAndNonDefaultPort.disabled` 不在 132 之内，单列记录，不用它掩盖任何计数。
- `FFIBridge` 11 executed / 0 skipped = 6 个真实 FFI（3 × CandidateSlice + 3 × Promotion）+ 5 个 header。
- `InputController` 构建 exit 0。日志：`/tmp/lingxi-final-swift-v4.log`（含 `.exit`）、`/tmp/lingxi-final-swift-v4-build.log`（含 `.exit`）。
- 源码指纹：Swift Sources + Tests + Package.swift 共 256 个文件，start = end = current；listing SHA-256 `1f7dcd62dbff157ba6b3632d08a0e6c7ef2dbe2daa84ca4e08063e5055bf3fd4`，当前逐个文件 SHA 全部匹配（`/tmp/lingxi-final-swift-v4-hashes.json` 已补全），`archiveRawSHA256 = f3d051d4d015b1de90f29159d5be19b6085e56bca47d0d2cf70f4fb708e39fed`。
- FFI 二进制链接 mtime 晚于 release archive 的 mtime ⇒ 测的是新链接产物；真实 52 MiB 词库以只读方式使用。
- 上述是全量口径；focused 轮次（10/38/204/229、89）是局部结果，不与本节相加，也不代表全绿。

## 12. 后续

1. 采集真实校准数据 → 才能谈打开短词 / 上下文依赖的 legacy promotion；完整 Exact 的无上下文路径不以校准占位数据作为前置，但仍保留收益、冲突和误置换度量。
2. 国标键位表权威来源核实后建表；首道 / 小浪版本核实。
3. L3 在真实合作宿主中验整句替换 + 原生 undo。
4. L4 记忆持久化已实现，剩下的是**真实 IMK 环境验收**：焦点切换、撤销、记忆与草稿的交互。
5. 端到端可见延迟仍未测（§9 只是 FFI 进程内预算）；真实 IMK / 多屏 / 高 DPI 验收仍缺。
