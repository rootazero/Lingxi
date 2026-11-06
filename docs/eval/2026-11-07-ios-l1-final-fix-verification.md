# iOS L1 final-fix 验证对账

日期：2026-11-07。对应 [最终验证报告](2026-11-07-ios-l1-final-verification.md) §7 的一次完整修复派工；行为先由 [spec §7.9](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md#79-最终审查后的宿主行为澄清) 与 [裁决 33–41](../decisions/2026-11-07-ios-l1-implementation-rulings.md) 写定。本报告不是产品、原生对齐、设备、发布或合并批准。

**状态：原最终 reviewer 的一次 scoped re-review 为 Spec Issues found / quality Needs fixes，whole-branch NOT READY。F4/F5/F7 与 D1/D3 的限定实现获确认；F1/F6/D2 三项源码残余（§7）随后在 `1a40a840` 完成定点纠正，由 controller 有限核实接受，不冒充新的独立 review PASS。实际 RED→GREEN / coverage / 警告见 [定点纠正对账](2026-11-07-ios-l1-scoped-residual-verification.md)。F2 原生要求 OPEN、F3 外部验收 BLOCKED 且未豁免。**

**历史阅读边界：§1–6 只记录原产品 `76c8cfd0` 与 docs candidate `657a14c6` 的执行及其 source hashes/画布/coverage；不适用于定点纠正后已变源文件。§2 保留当时 worker 的交回主张，不将其冒充独立通过。**

## 1. 精确源码身份与交接

| 项目 | 值 |
|---|---|
| 工作树 / 分支 | `.claude/worktrees/ios-l1-keyboard` / `worktree-ios-l1-keyboard` |
| 修复 worker BASE | `03f48a34c04d8e47eb14b4ccfb145a1d43c88bca` |
| BASE tree | `618ce69e1881802e3d327ff29312a764d9416e02` |
| 修复 HEAD | `76c8cfd084a71102f7fe35c27ca8ed33beeba709` |
| 修复 tree | `15b173c3b22fa3ad1c6426570e93fc0cc253e963` |
| 提交 | `fix: complete iOS L1 keyboard interaction seams` |
| 原最终 review candidate / scoped re-review BASE | `276b6a855eaba7a7a28e54038d595845b8455572` |

controller 独立核对 HEAD/tree/parent、分支、clean tracked tree/index、`276b6a85..HEAD` diff whitespace；修复提交含26项产品/测试/tooling修改、81项独立新证据，共107路径、31,239 insertions / 90 deletions。没有 Rust、canonical header、原生 baseline 或旧 production-canvas 证据修改。BASE 到 worker HEAD 之间只有该修复提交；随后的 controller 文档增补不冒充测试时源码 tree。

**方法与代价：** controller 保存完整实际 direct report，有限核查日志、xcresult、coverage 与 source hashes，不重复 reviewer 的代码审查或再次执行绿色测试。源码变更的接缝使用本轮 fresh SwiftPM/Xcode 结果；未变 Rust archives、sample fixture、原生参考按身份复用。旧验证报告 §1–6 是修复前历史证据，不再被当作当前变更文件的覆盖率或执行证明。

## 2. 七项发现与五项保留判断

| 项目 | worker 交回结论 / 本轮证据范围 |
|---|---|
| F1 方案可达性 | 补 Session 方案接缝、语言键长按原生 action sheet、命名 VoiceOver actions。一次 raw settlement 后相邻 setScheme/current-frame；保存到 effective fallback store，失败保留本进程选择并诚实提示。hostless lifecycle/menu/fallback 用例通过；live installed-keyboard 长按/辅助功能尚未验收。 |
| F2 原生视觉 | Return/Search/Shift/Caps/Delete/Globe/Tab/Hide/候选控件改为符号，enabled Search 蓝底白色符号，调整 fill/radius/tint，完整 iPad 加与实际 Shift 输出相符的副标。仅部分修复，见 §5；不豁免 V1–V6。 |
| F3 runtime/device | BLOCKED，未新增操作授权；§6 全部 NOT RUN 保留，不把缺失验收伪造成新 runtime bug 或已有通过。 |
| F4 主动调频 | 使用已有 `lx_host_process_with_selection_intent`；显式候选主动，实际 highlight/window 改变后的 Space 才主动，边界 no-op 不制造活动；重置/输入/context/scheme settlement 清状态。真实 archive + 临时 learner 对比 passive 无票、首选 `V/1`、第二次 `P/0` 以及原非首候选“号”成为首选；不在 Swift 复制 Rust 投票逻辑。 |
| F5 长按删除 | down 立即删除，单一注入主机循环初始500ms、后续50ms，无 release 额外删除或第二触点叠加；离开后本次 hold 不恢复，cancel/lifecycle/context epoch/failure 停止。确定性调度测试通过；数值是项目初始策略，不是原生实测。 |
| F6 真实诊断 | 候选存在时仍保留可见/可访问状态几何；无 learner 明确为学习未启用；异步持久化错误刷新/announce 并停止该 activation 自动重试。不是新增高度 band，不删除候选。待 reviewer 验证实现结论。 |
| F7 Tab 高亮 | Tab/Shift-Tab 显露高亮，collapsed/expanded 溢出共享布局覆盖；idle Tab 和 page 仍有回归。 |
| D1 partial prefix | 保留 markedText 不含 committed segments 的合约，用真实 panelEchoText 在非候选几何内显示/朗读已选前缀。真实 FFI partial select/backspace/raw Enter/final Space 测试声称无丢失/重复，待复核。 |
| D2 重叠单次大写 | 成功接受顺序消耗 one-shot，保留物理字母和真实 held-Shift chord；两种 release 顺序为 `Qw` / `Wq`。保留 failure/Caps/held/layer 测试及原候选 token。 |
| D3 focus-spanning contacts | 文字触点/repeat 绑定 engine epoch，release 前 context 验证；合法兄弟触点及真实 Globe lifecycle 回归通过。范围只到可观测的有界 context，不声称 installed host 证明。 |
| D4 不可区分的宿主编辑 | 保留64字符/unknown观察限制；没有扩大读取或宣称任意 edit 均可检测。 |
| D5 额外 Return/layout | `.done` / `.go` / `.send`、number/email 布局仍 unsupported，不借修复扩范围；保留安全系统退出/降级。 |

## 3. Fresh 执行与 controller 有限核实

以下从 worktree root 执行，日志根为 `apple/ios/.build/final-fix/`。controller 读取既有输出核实，没有重新运行这些测试/build/comparator。

```sh
swift test --package-path apple/ios --enable-code-coverage
python3 -I -m unittest discover -s apple/ios/Tests/Tooling -p 'test_*.py'
python3 -I apple/ios/Scripts/check-ios-inputs.py prerequisites
xcodebuild -project apple/ios/LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,id=C43F405F-6C9F-4CFA-BEC9-5E479DC987CD' \
  -derivedDataPath apple/ios/.build/final-fix/derived \
  -resultBundlePath apple/ios/.build/final-fix/final-green6.xcresult \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  -enableCodeCoverage YES test CODE_SIGNING_ALLOWED=NO
```

- `package-final.log`：Shared20 + Bridge8 + Layout27 = **55 declarations passed**；archive-free，不冒充真实 FFI 执行。
- `tooling-final.log`：**32 tests / OK**；`prerequisites-final.log`：source/dependency、复用 archive/resource/Rust digest、target/platform/architecture audit PASS，无 Cargo。
- `final-green6.log` 的实际命令与上述一致，结束 `TEST SUCCEEDED`。controller 用只读 `xcresulttool get test-results summary` 核对 **115 declarations / 205 expanded，0 failed / 0 skipped / 0 expected failures**，runner 为 arm64 iPhone18Pro、iOS27.2 build24B8117。
- `results-final.log` inventory115通过；`bundle-final.log` unsigned simulator resource/embed/metadata/imported-symbol audit PASS。
- `visual-final.log` / `retain-final.log`：32 canvases verified、8 native-matched、8 unmatched，明确 **Visual acceptance OPEN**。

日志 SHA-256：`package-final.log` = `7631375e9a0aec8d3908c51d1bed51e578053130bdbcf3cc2c0d5dc73af8c15e`；`tooling-final.log` = `4a8bf9a268613d88338ea80aadf61357aef792753a22e8c970ea3b70b500e7ee`；`prerequisites-final.log` = `f051a6f273d9ca02a293a75ae734cefd18c1a79100b9c552a0b7a96cecdb4100`；`final-green6.log` = `2d57e499f88b9078b466b359f68ba210541cba734b664deecfa48cd2bb015d88`。ignored 日志/xcresult 不随 checkout 分发。

### 3.1 RED、中间失败及警告

worker 如实报告：F1/F4/glyph/evidence isolation 为缺少 API/字段的 compile/interface RED；F5/D2/D3 也只是缺 injected repeat seam 的 compile RED，不声称每个行为均得到独立 behavioral RED。F6 的 `metadata-red2.log` 有5项 behavioral failures，随后通过。期间真实失败包括 fixture 方法名错误、manual scheduler queue 用尽、将合法 deactivate cleanup 错数为 late write；日志/results 保留，不改写为一次全绿。

保留 AppIntents metadata extraction skipped、此前 rebuilt fixture 的 `UIWindow.init(frame:)` deprecation。controller 另核实最终日志232/256行 **两条 `Failed to send CA Event for app launch measurements`** 通知，以及268–269行 UAFAssetProvider/UAFAssetManager `com.apple.linguisticdata` sandbox / `SUCoreError Code=8113` entitlement 通知。xcresult `runtimeWarnings: []` 是结构化字段事实，不抹去这些 runtime 日志，不因此修改 entitlement/policy 或洗白重跑。

交接后 SourceKit 另报 `No such module 'LingxiIOSLayout'` / `'LingxiIOSRustBridge'`、`showsPanelEcho` / `mode` extra argument、`symbolName` / `secondaryLegend` missing member 等 IDE 诊断。controller 核对当前声明确有这些参数/成员、35源文件 hash 匹配上述成功构建/画布证据；当前实际 SwiftPM 和 Xcode 均没有对应编译失败。**IDE 模块解析原因未诊断，不把告警当产品编译失败，也不凭猜测宣称根因已修复**；交 scoped reviewer 作为需说明的观察。

## 4. Fresh coverage 与复用边界

`coverage-final.json`（SHA-256 `ebe4484c0030a976a7fb1395dabeb3aeba63615188a42caba4451c5caa487d8e`）来自本次 Xcode profile，controller 核对 target/file 分子分母：

| Target / 文件 | covered / executable |
|---|---:|
| Keyboard extension | 1650 / 1721（95.87%） |
| Layout target | 601 / 611（98.36%） |
| Shared target | 185 / 221（83.71%） |
| Session | 276 / 276 |
| Router | 178 / 187 |
| Root | 366 / 392 |
| Controller | 266 / 284 |
| Accessibility | 129 / 131 |

不是统一 Rust/SwiftPM/Xcode coverage，不证明 branch/shell 覆盖。无 fresh Rust coverage 或 Rust 重建/测试 claim。未变640个 Rust 输入 digest `8d66bd0dfc4412a35dca072f62973c3adb0b2d0b888be0830c774197e967821b`、既有两平台 archives/sample fixture 与原生参考按身份复用。

## 5. 单独新视觉证据及残余

新证据在 [final-fix comparison.json](assets/2026-11-07-ios27-final-fix-canvas/comparisons/comparison.json)，未覆盖旧 native/production 证据。共81文件：32生产PNG + 32capture JSON + 8overlay + 8difference + comparison JSON。controller 核对 comparison SHA-256 `934dc18a7ec4fdafeb590c35211e5e24154b096a62b8c4dffeb974db355d627e`、**35/35当前 Swift source hashes**、**32/32 capture source maps 与 PNG hashes**；原生 measurements digest 仍 `22e24a7d557d1256383c40702417ff6b6f5b09005073ba1c7ab86bf8e2dfba6b`。这不是 controller 重算像素或独立原生视觉通过。

四个profile × light/dark × Return/Search × idle/composition 共32画布。8个native-matched idle contexts 的 mean absolute channel difference（light Return / dark Search）：iPhone8.328/8.021，mini5.508/5.342，iPad11 5.995/5.771，iPad13 3.909/4.161。数值只是受状态/材质差异影响的诊断，**没有验收阈值，不能称接近0或原生对齐通过**；另外8个idle contexts没有对应原生参考。

- V1/V2：已实现图标/颜色替换，但原生形状、大小、定位仍未确立 pixel parity。
- V3：fills/radius/tint 改善；CALayer不证明系统 blur/backdrop/material 等价。
- V4：增加真实支持的 full-iPad 副标；native font/基线校准仍 OPEN。
- V5：没有伪造 idle predictions、编辑 toolbar 或等价 native composition candidate-order 证据。
- V6：限定范围的 Emoji/mic 缺省及 surface/space 差异仍在，语言控制的项目需求也不是 blanket waiver。

所有 iPad-sized custom PNG 仍为 iPhone runner 的 trait/size override，不是实际 iPad runtime；触感和原生 repeat timing 未采集。

## 6. 未执行、central 与下一步

worker 在 product commit 前调用 `/verify` 的只读 detect/status；detect 广告 bare Cargo，因此**没有执行 generic runner、trust 或 policy 修改**。提交后 status 为：

```text
NOT_READY tree=15b173c3b22f: the last run was at da63b08e49fa; run gstack-checks run
```

`verify-status-after-commit.log` 留存；历史 central UNMAPPED 与 Task6 guard compliance UNVERIFIED 不被改写或追认。

**NOT RUN / NOT DONE：** iOS26、实际iPad runtime、已安装键盘/Spotlight/secure field、真实 Full Access/App Group 切换、live VoiceOver/Dynamic Type/系统Globe触控、硬件P50/P95/P99、phys_footprint/jetsam/recovery、运行时网络拦截、生产词库验收、原生 material/font/touch/timing、超出64字符/unknown上下文的任意宿主编辑证明。没有新 runtime/依赖安装、设备部署、权限改动、Rust/Cargo重建、外部发布、push、merge 或 main 修改。

## 7. 已完成 scoped re-review 与三项残余

原 reviewer 对 `276b6a855eaba7a7a28e54038d595845b8455572` → `657a14c6728ae39bc9b605c75402420cbb10c700` / tree `a84191459726fe0ec5330e57b4ce602b117488dc` 完成约定的一次限定复核。完整读取30项 substantive patch，核对111项 inventory、全部新来源/像素/metric 一致性与既有测试/coverage，未运行测试/build/Cargo。**Spec Issues found / quality Needs fixes / NOT READY**，无 Critical、5项 Important（3项源码、1项未满足原生要求、1项外部验证缺失）。完整实际报告已保存到本计划 SDD scratch，未伪造成新用户批准。

| 残余 | 触发 → 失败 | controller 处置 |
|---|---|---|
| D2 字母完整 action | 中文 one-shot 下两个重叠大写触点；第二个只 lower-case captured literal，仍 raw 直写，不回 `.input`。下按时 captured `.input` 也未按接受时 case 重算。 | 接受；由原 worker 按 spec §7.9 后续澄清复用完整映射并补中文/Latin 及反向 case 行为回归。 |
| F1 iPad 菜单入口 | `languageKey(at:)` 只搜 bottomActions；iPad 语言键在 rows，因而 recognizer/菜单入口均拒绝。 | 接受；统一 key 集合，phone/mini/11/full 逐项入口测试；不宣称实际 iPad 菜单已验收。 |
| F6 消息裁切 | 正常120×44区域扣除inset仅108pt宽、15–18pt字体；16字未启用学习、21字暂停保存重试及组合说明无法像 punctuation 特例那样完整容纳。 | 接受；准确有界可见摘要/完整a11y，量测真实字体与消息，不增加高度或吞候选。 |

F4/F5/F7 及 D1/D3 的限定实现被 reviewer 认可，D4 有界限制/D5 unsupported 维持；这不修复 F2/F3。所有保留判断依 [裁决42–45](../decisions/2026-11-07-ios-l1-implementation-rulings.md) 明确维持 NOT RUN/不可证明/未诊断边界，没有外部授权。

**原实施 worker**已按实施前澄清恢复并在 `1a40a840aca51b021a3988c49afa8f970d5d6e98` 定点纠正这三处，Git 已交回；没有第二个独立审查/广泛重测循环。controller 核实实际 selected xcresult 61 declarations / 138 expanded、0 failed / skipped，以及 owning-seam / 行为断言后接受为限定本地纠正，详见 [新对账](2026-11-07-ios-l1-scoped-residual-verification.md)。本报告原 source hashes/coverage/截图仅为旧提交的历史证据。定点 RED→GREEN 与 controller 裁决不是新的独立 review PASS；原 Needs fixes 报告及严格原生/设备阻塞均保留。
