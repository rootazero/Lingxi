# iOS L1 定点纠正验证对账

日期：2026-11-07。接续 [final-fix 对账 §7](2026-11-07-ios-l1-final-fix-verification.md#7-已完成-scoped-re-review-与三项残余)，按实施前 [spec §7.9](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md#79-最终审查后的宿主行为澄清) 与 [裁决42–45](../decisions/2026-11-07-ios-l1-implementation-rulings.md) 处理原 reviewer 留下的三项源码残余。不是新的独立审查或产品、原生、设备、发布、合并批准。

**状态：原 worker DONE_WITH_CONCERNS；三项定点纠正已有 behavioral RED→GREEN，controller 有限核实后接受为限定 hostless 实现纠正。没有重新派 reviewer，原独立审查及一次 scoped re-review 的 Issues found / Needs fixes 不被改写为 PASS。Task8 / whole-branch 仍 NOT READY：F2 严格原生要求 OPEN、F3 外部验收 BLOCKED，central NOT_READY/UNMAPPED 与历史 guard UNVERIFIED 保留。**

## 1. 精确身份及核实方式

| 项目 | 身份 |
|---|---|
| 工作树 / 分支 | `.claude/worktrees/ios-l1-keyboard` / `worktree-ios-l1-keyboard` |
| 定点纠正 BASE | `2208ccf81035cb1f6eff541903e5f35f0a594670` |
| BASE tree | `978970729eb2f8a57ff8efe655e5e6e8a1deb42e` |
| 产品 HEAD | `1a40a840aca51b021a3988c49afa8f970d5d6e98` |
| 产品 tree | `22482146a11aeee223c16578bd0d68409d4e5621` |
| 提交 | `fix: resolve iOS keyboard scoped review residuals` |

BASE 是审查后先写定澄清的 docs-only 提交；产品 HEAD 的直接 parent 正是 BASE。controller 核对真实 Git HEAD/tree/parent、分支、clean tracked tree/index 和精确范围 diff whitespace：11个文件、286 insertions / 39 deletions，其中9项产品源、2项测试。没有 Rust/header、工程依赖、旧截图或证据文件改动。

**方法与代价：** controller 保存完整 actual direct report，有限检查已知三个接缝及新断言，并以只读 `xcresulttool` / `xccov` 从真实既有 bundle 读取结果，与 worker 导出的 summary、test tree、coverage JSON 逐对象一致。不重跑测试/build、另开独立审查或用旧画布掩盖新几何。较窄检查节省重复执行，但不是又一次全分支 review，也没有新的视觉矩阵证明。

## 2. 三项源码残余的限定处置

| 项目 | 实际纠正及测试 | controller 裁决 / 限制 |
|---|---|---|
| R1 / D2 完整字母 action | 布局和接受路径共用 `KeyboardInputState.letterAction(_:policy:)`；router 同时识别旧 `.input` / `.literal` 的物理 ASCII 字母，按当前 case/language/ASCII-width policy 及真实 held Shift 解析。中文/Latin × 两种 release 顺序4例分别断言 Rust 事件数与 proxy insert 数；另测 pending lowercase→uppercase1例、当前 ASCII/width3例。 | 接受为已知完整映射缺陷的本地纠正。中文第二个 `w` 回 Rust marked composition，不再只把 captured literal 改小写后直写；不扩大有界 context 证明。 |
| R2 / F1 iPad 物理入口 | `KeyboardLayout.keys` 提供同一 effective rows+bottom 集合，drawing、触控、a11y 与 language-key lookup 共用；recognizer gate / actual `showSchemeChoices(at:)` 经过相同 enabled/text-active 判定。phone440、mini756、compact834、full1032共4例核对 callback/anchor、无语言误切/proxy写入，以及 disabled/inactive/unsupported/outside/expanded-covered。 | 接受为此前 bottomActions-only 拒绝 iPad 的入口纠正。不是实际 installed-iPad action-sheet/长按/UIKit 呈现验收。 |
| R3 / F6 真实及组合诊断 | host-only `KeyboardStatusPresentation` 保留完整 accessible explanation，有限可见摘要同时保留“学习关闭 / 方案未存 / 暂停重试”等实质状态。组合提示按共享几何取得更宽区域，不增加键盘高度；仍有候选、echo 与最少64pt候选 viewport。 | 接受为已知实际文案裁切的纠正；不把完整 a11y 标签误当可见文本已适配，也不宣称 live VoiceOver 或 pixel parity。 |

R3 用实际 controller fallback/no-learning、process-only scheme save、persist-no-retry、stale candidate 路径和16个 error/combined 参数例验证。字体为真实 `statusFont` 的15–18pt，覆盖320/440/756/834/1032宽、collapsed/expanded、echo、Large/XXXL/最大 accessibility。最窄测试几何18pt组合文本实测 **147.300001 × 42.960938pt，available156 × 44pt**；保留完整状态 a11y label，候选身份不减且不与状态/echo重叠。代价是多种状态同时出现时横向候选可见空间缩小，而非加高度；其整体原生视觉仍未验收。

## 3. 实际执行与 evidence identity

日志/results 根：`apple/ios/.build/scoped-residual/`。以下是 worker 的执行，controller 只读核实，没有再次执行。

```sh
xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,id=C43F405F-6C9F-4CFA-BEC9-5E479DC987CD' \
  -derivedDataPath apple/ios/.build/final-fix/derived \
  -resultBundlePath apple/ios/.build/scoped-residual/selected-green3.xcresult \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  -enableCodeCoverage YES \
  -only-testing:LingxiKeyboardTests/KeyboardAccessibilityTests \
  -only-testing:LingxiKeyboardTests/KeyboardLifecycleTests \
  -only-testing:LingxiKeyboardTests/KeyboardInteractionRouterTests \
  -only-testing:LingxiKeyboardTests/KeyboardLiteralPolicyTests \
  test CODE_SIGNING_ALLOWED=NO
```

- `selected-green3.log` 结束 `TEST SUCCEEDED`；真实 xcresult 为 **61 declarations / 138 expanded、0 failed、0 skipped、0 expected failures**，arm64 iPhone18Pro / iOS27.2 / build24B8117。六个新增/扩充行为函数均在实际 test tree 中 Passed，不是只构建未选中。
- behavioral RED：41 declarations、5 failing declarations、77 issues；包含三个缺陷的行为失败。部分新断言起初漏算 activation reset 事件，worker 纠正测试 baseline，不能把所有77 issues都算作产品缺陷。
- focused SwiftPM 第一个 selector 只选中7个 layer declarations，未选中全局 panel 函数；第二次显式选择2个 panel functions，合计 **9 declarations / 28 expanded**。两次均成功，不把 selector 漏选藏掉。
- 未重跑115-test suite、完整 tooling 矩阵或32-canvas矩阵。复用既有 DerivedData、未变 Rust archives/fixture；没有 Rust/Cargo 执行或重建。

主要证据 SHA-256：

| 文件 | SHA-256 |
|---|---|
| `behavioral-red.log` | `cbd55b321276daa637d3cb4d371b8a5f53ae825d2274c7525405b9741b2c6214` |
| `selected-green3.log` | `1cb7af1a265f802c942f55514eaf6386f9f60c1ba7a34692bf1f81f18440f722` |
| `selected-summary.json` | `cdefb76579b910f8860875ad0bf5e762a9994cb429308f78257712cafe5fd823` |
| `selected-tests.json` | `c5fbddb3bd25affa8a1ae04a87e47f364648cee88c2beaf31c1c77a53ceeec28` |
| `coverage.json` | `6cd208a37f329021ef4413490b168331ce5f14ef8d680f63f67bb2300ac4fe96` |
| `package-selected.log` | `5c3b52d08a9855e75aeb5b0085ace3e1abd76aa5815cd6286f514897daa60d0c` |
| `package-panel-selected.log` | `19020caeda9415f0a6e99f94decff72be3524d87d63160df23063992fb2c1275` |

ignored 日志/xcresult 不随 checkout 分发；tracked 源码提交和本表固定其归属，不虚构跨机器可重现执行已经发生。

## 4. selected coverage、失败与警告

真实当前 selected Xcode profile：extension **1669/1765（94.56%）**、layout **554/617（89.79%）**。九个变更源文件分别为 CandidateStripView101/104、Accessibility128/130、Router182/191、Root357/397、Controller266/284、CandidateStripLayout108/108、Geometry286/321、InputState55/58、KeyboardLayout49/63。**最后一项 selected-file coverage仅77.78%，不是所有文件或整个产品≥80%**；不拼接历史 profile 或虚报 branch/SwiftPM/Rust coverage。

中间失败完整保留：第一次 GREEN attempt 的测试参数名拼写错误改为 `committedPreedit`；第二次暴露两处旧 canvas fixtures 的 rendered Latin / router Chinese 不一致，正确解析后耗尽 scripted frames。两 fixture 改为真实切换 Latin 并渲染 router state；失败后的 restarted partial green 不当作成功，最终只认 selected-green3。

最终日志168行 AppIntents metadata extraction skipped；410–411行 UAFAssetProvider/UAFAssetManager `com.apple.linguisticdata` sandbox / `SUCoreError Code=8113` 仍存在。先前 build attempt 的 `UIWindow.init(frame:)` deprecation 也保留。结构化 `runtimeWarnings: []` 不抹去这些日志，也不触发 entitlement/policy 修改。

交接后 SourceKit 新报 `No such module 'LingxiIOSLayout'`、`Extra argument 'wideDiagnostic' in call`。controller 核对 owning declaration 已有该参数、调用一致，并核实真实 selected Xcode 构建/测试通过。**IDE 解析原因未诊断、未宣称已修复；不因 SourceKit 消息直接推翻实际构建，也不为洗白告警重复构建。**

## 5. 未通过的 gate 与停止边界

worker 在产品提交前调用 `/verify`，仅 safe detect/status；既有 detection 仍广告 bare `cargo check --all-targets` / `cargo clippy --all-targets`，TRUST untrusted。没有运行 generic runner、trust 或 policy 修改。保留实际 status：

```text
NOT_READY tree=22482146a11a: the last run was at da63b08e49fa; run gstack-checks run
```

- 没有新独立 review；原 whole-branch/scoped verdict 历史不变，controller 的三个有限实现裁决不叫 spec/quality PASS。
- 原 final-fix 的35-source视觉 manifests、81证据文件、此前截图/coverage在源码变更后只属于旧 identity，不是本次新布局的视觉证明；没有覆盖或重写它们。
- **F2 严格原生 V1–V6 未全部解决**：material/backdrop、font/基线、图标定位、idle predictions/toolbar/等价 composition order、底行 surface 等仍不能称 pixel parity。
- **F3 NOT RUN**：iOS26 runtime、实际iPad runtime、已启用键盘/Spotlight/secure field、真实 Full Access/App Group、live VoiceOver/Dynamic Type/系统Globe触控、原生repeat timing、硬件P50/P95/P99、extension phys_footprint/jetsam/recovery、运行时网络拦截、生产词库质量。
- 64字符/unknown上下文的不可区分宿主编辑局限和额外 Return/layout unsupported 边界不变；SourceKit根因未诊断；历史 Task6 guard UNVERIFIED / central UNMAPPED 未被追认。
- 没有新 runtime/bridge/依赖安装、设备部署/启用、签名、权限/全局配置改动、凭据或真实输入读取、Rust/header/core修改、外部发布、push、merge 或 main 修改。

本轮三项已知源码纠正的定点执行至此交接完成，不追加 worker/reviewer 循环。**产品验收仍阻塞在上述未授权外部执行及未满足的严格原生要求，不是可发布/可合并的完成结论。**
