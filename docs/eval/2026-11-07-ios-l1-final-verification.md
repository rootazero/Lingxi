# iOS L1 最终验证对账

日期：2026-11-07。记录已批准 [iOS plan](../superpowers/plans/2026-11-06-ios-l1-keyboard-implementation.md) Task8 的验证 worker 交接，不是产品完成、发布或合并批准。设计仍以 [iOS spec](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md) 为准；裁决及代价见 [实施裁决](../decisions/2026-11-07-ios-l1-implementation-rulings.md)。

**状态：验证 worker DONE_WITH_CONCERNS；最终独立全分支审查已完成，Task8 Spec Issues found / quality Needs fixes，whole-branch NOT READY。一次 final-fix 已交回 `76c8cfd084a71102f7fe35c27ca8ed33beeba709`，原 reviewer 的一次 scoped re-review 已完成且仍为 Issues found / Needs fixes；F1/F6/D2 三项源码残余随后在 `1a40a840` 定点纠正并由 controller 有限核实，实际61 declarations / 138 expanded 零失败/跳过，不再追加独立审查循环或改写原 verdict；本轮证据与边界见 [定点纠正对账](2026-11-07-ios-l1-scoped-residual-verification.md)，此前实现/复核见 [final-fix 对账](2026-11-07-ios-l1-final-fix-verification.md)。严格原生视觉 V1–V6 仅部分修复、仍 OPEN；设备/运行时验收未完成。** 原生与生产画布差异、采集限制及安装准备见 [基线报告](2026-11-06-ios27-keyboard-baseline.md)。没有为让检查变绿而改动 spec、全局 policy 或 trust。

## 1. 固定源码身份与验证方式

**阅读边界：§1–6 保存修复前 `b78ef117` / `276b6a85` 的历史证据。其“当前源码”“未变”等判断只针对当时 identity，不延伸到 final-fix 后已变文件。当前修复源码/覆盖率/警告与残余验收另见 [final-fix 对账](2026-11-07-ios-l1-final-fix-verification.md)。**

| 项目 | 身份 |
|---|---|
| 工作分支 | `worktree-ios-l1-keyboard` |
| Task8 worker BASE 与结束 HEAD | `b78ef117025747c3a7a8cb560e5f83cb19317994` |
| 对应 tree | `3d626d7486683b3520d28fbdd57a0b14c4e1c2fb` |
| 与本地 main 的 feature merge-base | `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33` |
| 最后产品/测试/工程提交 | `29741ab776f36cf35efe78446e003a80fe3188a7` |

worker 起止 tracked tree/index 干净，未改源码/测试/工程/文档/配置/HEAD，未提交；controller 在交接后独立核验上述身份、干净状态及完整 feature `git diff --check` exit0。本次 tracked 增补只保存文档；不会把其新文档 tree 冒充原测试运行 tree。

**方法与代价：** 源码未变的广泛绿色结果按 owning source hash 复用，只补真实缺失的 gate；因此下表是跨执行、跨 target 的组合证据，不是一次 fresh 全矩阵、统一覆盖率或所有产品需求均通过的证明。worker 的定向边界核查也不取代独立 whole-branch review。

工具为 Swift 6.4.2、Xcode 27.2 / 27B52、Rust 1.99.1。未找到仓库配置的 Swift formatter/lint lane；未启用任意默认 SwiftLint 策略、安装 SwiftFormat 或新增配置。检查的 Xcode project 无 shell-script build phases/build rules，SwiftPM 无外部 package/plugin 执行链。

## 2. 本次新增执行

以下命令从隔离工作树根目录执行。每条 Cargo 的完整入口都是：

```sh
CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo fmt --all --check
CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo clippy --all-targets --all-features --offline --locked --target-dir apple/ios/.build/task8-verification/rust-target -- -D warnings
CARGO_NET_OFFLINE=true RUSTUP_TOOLCHAIN=1.99.1 apple/ios/Scripts/cargo-guarded.sh cargo test -p ffi --offline --locked --target-dir apple/ios/.build/task8-verification/rust-target
```

入口按 `/tmp/lingxi-cargo.lock` → `/tmp/lingxi-cargo-build.lock` 顺序持锁，锁内实际 memory admission 要求 `(free + inactive + speculative) × page_size ≥ 4 GiB`。不是直接调用内部 memory guard，也不是把锁外估算当 admission。此轮没有 guard 拒绝或无 guard 重试。

| 新执行 | 结果 | ignored 日志（`apple/ios/.build/task8-verification/` 下） |
|---|---|---|
| Rust fmt | exit0 | `rust-fmt.log` |
| Rust clippy，warnings 为 errors | exit0，无 compiler warning | `rust-clippy.log` |
| 完整未过滤 `ffi` package tests | exit0；reported 507 passed / 0 failed / 2 ignored | `rust-ffi-test.log` |
| `python3 -I apple/ios/Scripts/check-ios-inputs.py prerequisites` | exit0；现有 archive/resource/Rust 输入及 platform/architecture 检查 | `current-prerequisites.log` |
| 同 auditor `bundle apple/ios/.build/ios-gates-PEgxe3/derived/Build/Products/Debug-iphonesimulator/Lingxi.app` | exit0；现有 app/extension 包含、资源及 imported symbols 检查 | `current-bundle.log` |
| 同 auditor `results apple/ios/.build/ios-gates-PEgxe3/simulator.xcresult` | exit0；23 declarations，0 failed/skipped，xcresult runtime warnings 0 | `reused-results-audit.log` |

三个 auditor 模式均只读，不运行 Cargo、不 build/stage。Task2 原 Rust 回归仅过滤 `frame/decode/host` 共54项，不能冒充本次完整 FFI package 运行。

### 2.1 “507 passed”的资源限制

以下两项被显式 ignored：`formal_resource_engine_key_latency`、`real_ffi_navigation_measurement`。

另外，507 个 reported passes 内有 **13 项可选资源路径提前返回**：`core/crates/ffi/tests/real_resources.rs` 的10项因三个生成资源文件缺失，`l1_ranking_resources.rs` 的3项因必需资源环境变量未设置。此处没有使用正式产品词库完成这些测试体；不把提前返回算作生产资源质量或性能验收。未强制生成资源、未输出词库内容、未用 `--nocapture` 重跑。

### 2.2 日志身份

controller 独立检查了六份日志的命令、结果结束标记及 FFI aggregate，未重复执行检查。可在原工作树复核 SHA-256：

| 日志 | SHA-256 |
|---|---|
| rust-fmt.log | `e608b3a2430c18db9fe8c2454df9ff8b09a6f6ce16ccd1664d2712a5ae4dcf05` |
| rust-clippy.log | `3f97b2ca83e8a36f9299d4038386798ad6bd1ade929aa28a259942ed9cf97dcf` |
| rust-ffi-test.log | `60e0dfe210602d4fb8abbb4601dd82ee4cc2a544b18bdbadb4eb6569e10fb5ac` |
| current-prerequisites.log | `ace71020be86e105af637267e88d38a64f31e5f642b948a4f66bb037cc2b5c34` |
| current-bundle.log | `ac4ccb50ed503af534b43ae2653292e425458dc12121b3bc462920f8560602eb` |
| reused-results-audit.log | `427e60477a864e74a4f212cfee53eeb9fae62043b32a4649877fdff7adf498ac` |

ignored 日志和 build outputs 不随 git checkout 分发；本报告保存执行身份、命令、结果与限制，而不是声称另一台机器已经复跑。

## 3. 复用的自动化矩阵

以下是 **既有执行 + 当前 owning source 匹配**，不是 Task8 新跑。Task7 证据根为 `apple/ios/.build/ios-gates-PEgxe3/`，runner 总日志为 `.build/task7-final-selected.log`。

| 验证面 | 复用证据与范围 |
|---|---|
| 工具脚本回归 | Task7：31 passed，0 failed/skipped |
| archive-free SwiftPM | Task7：52 declarations / 156 expanded；Shared20 + Bridge8 + Layout24，0 failed |
| real iOS FFI | Task7：4项，其中2项 actual-handle smoke、2项 boundary/status |
| 主 App 设置 | Task6 broad：5项，owning sources/tests 未变 |
| Session/proxy/Return action resolver | Task6 broad：24 + 2 + 3 declarations，owning sources/tests 未变 |
| Router/canvas/a11y/literal/lifecycle | Task6 fix2：47 declarations / 98 expanded，0 failed/skipped，产品/测试 hash 匹配 |
| production flow | Task7：9 declarations / 20 expanded |
| production canvas | Task7：1 declaration / 16 expanded，保留32画布 |
| build metadata | Task7：9 declarations |
| selected Simulator 合计 | Task7：23 declarations / 49 expanded，0 failed/skipped；arm64 iPhone18Pro / iOS27.2 build24B8117 |
| generic iOS device compile/link | Task7 unsigned build；minimum26.0、27.2SDK；不是设备运行 |

Task6 broad 原80/106是 pre-material-amendment 执行；fix1的43/93、fix2的47/98与Task7的23/49各有独立范围，不改名为最终全套。既有 xcresult 为 `/tmp/lingxi-task6-final-suite.xcresult`、`/tmp/lingxi-task6-fix1-final.xcresult`、`/tmp/lingxi-task6-fix2-final.xcresult` 及 Task7根下 `simulator.xcresult`。

worker 核对35/35 captured Swift source hashes、32/32生产PNG及 metadata、8/8原生PNG及 measurement manifest；Task6 original→fix1→fix2组合快照21/22项匹配，唯一被后续 Task7合法替代并重建的是 Xcode project。完整35源文件 map 位于 [comparison.json](assets/2026-11-07-ios27-production-canvas/comparisons/comparison.json)，其 SHA-256 为 `7fb494e3400a060fa386745037db88e222485e03c90abdfb0f8688e4d9219383`。

Rust640输入 digest 仍为 `8d66bd0dfc4412a35dca072f62973c3adb0b2d0b888be0830c774197e967821b`，feature范围无Rust改动。复用 Simulator archive SHA-256 `abc8e40567286dece371088b70ba37bd993250a8fb233cad4ff60d391f070339`、device archive `66bdc9c4d1553b99ca2a03e832f1e5832cc10b158f337a2de9db9d8c08aa9ebf`、sample/staged dictionary `8b07d77a89cd80289e839ce0dd724afb5267ccd4e2baaebbc84cd417e08cfe50`。本次没有为报告重建未变的 release archives 或覆盖词库。

## 4. 覆盖率的分母与限制

以下均查询既有 profile/trace，不是重新生成：

- Task7测试 fixture executable lines392/396＝98.99%（Flow173/174、Visual104/104、Fixture115/118），**不是全产品覆盖率**。
- Python trace whole-file union：auditor125/140＝89.29%；comparator116/132＝87.88%；不代表branch/shell覆盖。
- pure-layout：CandidateStrip91/97、Geometry295/298、InputState40/50、KeyboardKey10/10、Layout55/56、Traits53/53。
- 当前源码 Task6 fix2 profile：Root262/282、Router147/156、Accessibility100/102、CandidateDrawing52/52、Controller198/212。
- 未变源码 Task6 broad：Session248/248、Adapter15/16、ActionResolver10/10、SettingsModel25/25、SettingsViewController67/67。
- Task7窄 selected profile 的较低计数仍保留：Root188/282、Controller147/212、CandidateDrawing34/52。

没有合并这些不同执行/target得出单一全产品≥80%结论；未建立新Rust覆盖率、branch proof或shell source覆盖率。

## 5. 定向边界核查与日志纠正

worker 实际核查37个生产Swift/C/header输入及 target membership、construction/proxy call sites、C forwarding shim和现有bundle导入。未发现 iOS target 引入 AppKit/IMK、Rust引入Apple类型、UI绕过Session写proxy、重复ABI实现，或网络/AI/语音/剪贴板/Keychain构造。macOS目录下复用的 `AsciiStructureContext.swift` 仅import Foundation，目录名本身不是违规。

配置保留既有 `cloudApiKey` 字段但不进入Track A配置；配置私有写入路径使用0700目录/0600文件。未读取真实用户配置或凭据。这是受限静态/构建产物检查，**不是运行时网络拦截、实际签名App Group、Full Access、secure-field隔离证明**。

Task7最终Simulator日志2271–2272行另有同一组 UAFAssetProvider/UAFAssetManager `com.apple.linguisticdata` sandbox entitlement / SUCoreError8113通知；controller已独立确认。它不在xcresult的`runtimeWarnings: []`内，不能因为xcresult计数为0而隐去。其余保留：

- Task7 Simulator：6个AppIntents diagnostics、1个hostless `UIWindow(frame:)` deprecation、5个unsigned strip-bitcode notices，另有上述asset notice。
- Task7 device compile：2个AppIntents diagnostics、1个unsigned notice。
- Task7 SwiftPM：0 warning diagnostics。
- Task6 fix2：6个AppIntents diagnostics、5个unsigned notices，无该asset notice。

历史RED/中间失败保留在原任务记录中，不改写成成功。Task6自动checker曾启动bare Cargo check/clippy，guard compliance仍 **UNVERIFIED**，是流程违规；本次合法运行不能追认。central `/verify`仍继承 **NOT_READY / UNMAPPED**，本worker没有run/trust或修改policy，不声称当前tree已获central批准。

worker一次过大读取的外部capture被workspace boundary拒绝，未读取该capture或绕过拒绝，改用较窄owning-file读取；analysis-only计数/文件名尝试已按真实路径纠正，不冒充产品失败。

## 6. 未完成的验收与操作

本次被动runtime inventory有27.0/27.2，无26；未下载安装。以下状态不因上述自动化结果而改变：

- **严格原生视觉 V1–V6 OPEN**：Search/Return及系统图标、Globe截断、fill/radius/material、字母位置/secondary legends、idle predictions/toolbar及等价composition候选顺序、底行surface差异。CALayer画布不证明系统blur/backdrop；本次未重做视觉验收。
- **NOT RUN**：iOS26 runtime、已安装键盘/Spotlight/secure field、实际 Full Access/App Group、真实iPad runtime四/五行、live VoiceOver/Dynamic Type/系统Globe多点触控、硬件P50/P95/P99、extension phys_footprint/jetsam/recovery、运行时网络拦截、生产词库质量。
- iPad逻辑尺寸/trait override仍是iPhone runner内渲染，不是iPad部署；generic device build仍只是compile/link。
- 最终独立全分支 review 已完成但未通过，详见 §7；Task7 原审查和 docs 修正复核不能代替本轮修复/复核。

只新增 ignored `.build/task8-verification/` 的六份日志及 `rust-target/` 正常构建输出（worker inventory8547files、1,314,989,896bytes）；没有删除或覆盖既有证据。未做广泛SwiftPM/Xcode重跑、资源生成/staging、capture重采、依赖/工具安装、runtime/bridge下载、App部署/启动、真机操作、全局配置/trust/policy修改、外部发布、push、merge或main修改。

## 7. 独立全分支审查与处置

替代 reviewer（Opus）对 `d8f8cc9870ec335ebfc6414b77fa2f4c50dafb33` → `276b6a855eaba7a7a28e54038d595845b8455572` / tree `734ba7af71fa61026f58669ca0e7dc54e3479b6e` 完成一次只读审查；起止 clean，读完 93 项 substantive 变更，并结构化核查 36 JSON / 56 PNG。完整 inventory 是 **184 新增 + 1 修改 = 185 路径**，此前 brief 的“185 additions”措辞不准确。未执行新测试/build/Cargo/capture/安装或部署。

结果：**Task8 Spec Compliance: Issues found；Task8 quality: Needs fixes；whole-branch: NOT READY**。无 Critical；7 项 Important 处置如下，表中“派工”不是已修复。

| # | 发现 | 当前处置 |
|---|---|---|
| 1 | 共享配置不可用时，扩展内全拼/小鹤无可达切换 | 接受并派工。controller 确认不存在报告提到的 `KeyboardSession.switchScheme`；需补 Session 接缝，不只是调用既有方法。 |
| 2 | 严格原生视觉 V1–V6 仍不符合 | 接受为未满足的 binding requirement；派工修可合法证实的图标/状态色/表面/字形/副标，未采集材质及范围冲突不伪称解决。 |
| 3 | 必需 runtime/device 验收未执行 | 接受为验收缺口，不捏造新的 runtime failure；保留 §6 全部 NOT RUN。本轮没有新增设备/runtime 操作授权。 |
| 4 | Swift 使用 legacy passive ABI，显式选词丢主动调频意图 | 已核实 canonical legacy forwarding 与 Rust passive gate；使用已有 intent ABI，增加真实 FFI 主动/被动对照。 |
| 5 | Delete 按住不重复，松开才删除一次 | 已核实无 repeat 调度；Swift 主机可取消重复及聚焦时钟回归，原生时序仍待采集。 |
| 6 | 降级/context reset/idle persistence 诊断被隐藏或不准确 | 已核实状态渲染分支；要求真实可见/辅助功能消息，空 learning path 为学习未启用，不是内存学习。 |
| 7 | Tab 不显露新高亮，旧 scroll offset 可使候选在屏外 | 已核实与 page reveal 路径差异；要求实际导航后共享布局显露高亮及 overflow 回归。 |

reviewer 的 5 个 Declined to judge 项目已逐项裁决：partial-prefix 用键盘内 panel echo、保留原 marked 合约；重叠单次大写按成功接受顺序消耗；跨 focus 旧文字触点按 epoch 拒绝并做 transition 回归；相同/未知有界上下文继续保留局限，不声称任意宿主编辑均被检测；额外 Return 类型与 number/email 继续 unsupported，不借本轮扩范围。完整理由/代价见 [裁决 33–41](../decisions/2026-11-07-ios-l1-implementation-rulings.md)，实施前行为契约见 [spec §7.9](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md#79-最终审查后的宿主行为澄清)。

controller 只做有限 owning-seam 核实，不重复 whole-branch review。一次完整 final-fix worker 已交回代码，fresh SwiftPM/Xcode/视觉证据与全部 F1–F7/D1–D5 交接见 [final-fix 对账](2026-11-07-ios-l1-final-fix-verification.md)；原 reviewer 的一次 scoped re-review 已完成，三项具体残余依裁决42–45由原 worker 定点纠正，controller 按 [新对账](2026-11-07-ios-l1-scoped-residual-verification.md) 有限核实接受，没有新增独立通过结论。未变绿色广泛套件按源码身份复用；变更接缝以本轮 selected 证据为准，旧 source-hash 画布及 coverage 不贴为新源码证明。原生/设备阻塞项、historical guard UNVERIFIED 与 central NOT_READY 不因局部代码修复关闭。
