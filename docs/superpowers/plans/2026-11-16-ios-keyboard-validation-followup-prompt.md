# 下一任务提示词：iOS 键盘实机模拟器验收与几何余差

## 任务

请从 main 继续 Lingxi iOS 键盘验收，并只修复通过真实证据确认的问题。首要目标是补完最新 mixed-literal 构建的 Files 宿主 GUI 路径、真实 VoiceOver 手势激活验证，以及更新同机原生对照几何测量；不要重做本 prompt 列为已完成的 Rust 混合数字引擎、方案菜单或面板导航实现。

## 当前基线

代码实现基线已于 `ec24d5fd` 合入 main；重启时先检查 `git status` 和实际 main HEAD，不假设历史 worktree 状态。提交 `ec24d5fd` 已完成：Rust literal-position metadata、候选组装/退格/九宫格 pin undo/raw Enter/学习语义、双拼显示在 literal 边界重新分组，以及 iOS 数字页路由。没有 FFI ABI 变化。

已通过的验证基线：

- `cd apple/ios && swift test`：281 tests。
- 完整 LingxiIOS Debug Xcode scheme：249 passed / 0 failed / 0 skipped，device configuration 536 passed runs。测试链接真实 Rust FFI，但 UI fixture 使用合成 `UIKitProxyHost`，不是系统键盘宿主 E2E。
- Guarded Rust `cargo test -p engine -p ffi`：engine 296 passed；FFI main 279 passed / 1 ignored，其他集成组与 doc tests 通过；mixed literal focused suite 5/5。
- 最新 simulator Rust archive SHA-256：`20b3f6938ea8d8d019dd8cfa8185b34ea2c03ea22f35269b78d77b80280ab00f`。
- Engine scoped rustfmt、`git diff --check`、47 项验证证据 manifest 的 SHA-256 检查通过。

权威状态与证据：

- `docs/eval/2026-11-16-ios-keyboard-gui-validation.md`
- `docs/eval/assets/2026-11-16-keyboard-gui/manifest.json`
- `docs/superpowers/plans/2026-11-15-ios-keyboard-native-alignment.md`
- `docs/superpowers/specs/2026-11-15-ios-keyboard-native-alignment-design.md`

## 已知未闭环项

1. 最新 mixed-literal archive 安装后，在 Files 中只确认键盘仍然可见；数字按键手动重放由于 DeviceHub AX frame 与显示截图坐标不匹配，没有可靠命中，因此不能声称 `mi1` / `你1` 已通过真实宿主交互。
2. VoiceOver 已开启，曾观察到 Lingxi emoji 键取得焦点；DeviceHub 双击和 `Control+Option+Space` 没有触发自定义元素的 `accessibilityActivate()`。真实 VoiceOver 手势激活未验证。直接调用 AX 方法不能替代此项。
3. 几何已测：402pt 九宫格 Lingxi 整组比原生高约 3pt；相同行高 47pt、pitch 54pt。440pt 26 键 Lingxi 整组比原生低约 7pt；相同行高 45pt、pitch 56pt。native/Lingxi footer 分别约 72/75pt（402 九宫格）与 82/75pt（440 26 键），方向相反，现有证据指向设备相关的宿主 content origin/footer reservation，不支持统一高度补偿。旧的 26 键约 4pt 对照不是本轮新鲜测量。
4. 没有真机测试或 Release 可见延迟性能结论。当前 P50/P95/P99 `0.91675/3.3037048/6.357627 ms` 是 Debug Simulator 200 次 `CanvasFlowFixture` 输入 `n` 的 CPU-return 测量，不是数字事件、OS dispatch、GPU present 或 host-visible latency 测量。

## 设备与操作约束

- 402pt iPhone 18 Pro：`CE492DAC-44A0-4953-A567-795F4AA405FF`，iOS 27.2。
- 440pt iPhone 18 Pro Max：`4D924399-F95F-434B-8817-65040B0B721B`。
- iPad Pro 11-inch：`23B05FD5-411F-4AAD-908C-4012AE859B5A`。
- DeviceHub：`/Applications/Xcode.app/Contents/Applications/DeviceHub.app`。
- GUI 测试先读并遵守当前可用的 `xcode-devicehub-ios-testing` skill。使用前台 bash 操作；每个操作后单独等待稳定并截图。每次都从当前 Accessibility tree 重新获得设备屏幕矩形，再计算坐标；不可复用历史 AX frame、臆测图像缩放比例，或把 tap 工具 exit 0 当成功。检查截图中的组合文本、候选和宿主文本来确认结果。
- 键盘扩展不可使用 `UIAlertController`。不引入私有 API、系统键盘注入、第三方键盘框架或网络输入路径。不要保留临时诊断日志或输出用户输入文本。

## 执行顺序

### 1. 建立最新构建身份

- 从 main 检查工作区、worktree、规则与设备启动状态；建立本任务独立短 worktree，不覆盖其他改动。
- 重新确认已安装 app/extension 的 build identity、Rust archive digest、Files 宿主当前输入框焦点和软件键盘状态。若 archive 或安装版本不匹配，先用仓库脚本安全重建并安装，再开始 GUI 验证。
- 重新读取当前 DeviceHub Accessibility tree 与截图矩形；先做一个可见、可逆的控制点击确认坐标映射，再进入输入路径。

### 2. 真实 Files 数字 literal 路径

至少对全拼和一种双拼执行逐步截图的真实宿主路径：进入 composition → 切数字 → 输入 ASCII 数字 → 验证 marked text 和候选 → 删除数字 → 再输入数字 → 选候选或确认 → 进入 emoji 并检查最终宿主文本。另验证普通 Return 的 raw 行为，避免把候选确认和 Enter 混为一谈。九宫格重点验证现有拼音 pin 与 numeric literal 的边界；不要把 `KeyEvent::Digit` 当 ASCII literal。

每一步都确认系统宿主的 marked range、候选和最终文本。若系统无法稳定驱动，先定位是 AX 坐标映射、硬件键盘模拟、焦点、Files 状态还是键盘扩展生命周期；保留失败边界和日志证据，不作通过结论。只有出现可重复代码级失败才修改产品代码。

### 3. VoiceOver 激活

- 在真实启用 VoiceOver 的模拟器键盘中，从焦点导航到可见的 Lingxi emoji 键，并使用正常 VoiceOver 激活手势。
- 截图/记录 focus、activation、UI 状态变化。不得直接调用 `accessibilityActivate()` 来宣称真实手势成功，也不得仅凭 AX focus 当作激活成功。
- 若模拟器/DeviceHub 不提供可验证的系统手势，明确定位工具边界与未完成项；不要以增加仅测试用私有入口伪造结果。仅在真实 VoiceOver 激活暴露产品问题时才做无障碍修复。

### 4. 新鲜几何对照

- 在相同设备型号、方向、分辨率、比例与 Files 宿主状态下，重新采集原生和 Lingxi 的 26 键与九宫格键面、extension content bounds、可见 footer/root bottom。至少复测 402pt 的 26 键旧约 4pt读数；对 402pt 九宫格与 440pt 26 键已有值做同条件确认。
- 分开报告行高、pitch、整组平移、view/root/window frame、safe area 与屏幕截图像素坐标。不要将远程 root 的 local `(0,0)` 当成宿主屏幕 origin。
- 只有找到可复现、公开 API 支持且不影响不同设备/面板/绘制命中 AX 一致性的修正时才改高度/布局；否则保持 metrics 不变，报告能证明的 host/container 相关性与仍不确定的因果边界。

### 5. 验证与交接

- 若改 Swift：从 `apple/ios` 跑 `swift test` 与完整 Debug Xcode scheme；若改 Rust：通过 `apple/Scripts/cargo-guarded.sh` 跑 engine/FFI suites，重建 device+simulator archive，并再跑完整 Xcode scheme。
- 只有出现必要 Release 修复才跑 Release build；不得将 build success 当作 Release 性能结论。性能有新测量时保存样本数、P50/P95/P99、环境与排除项。
- 更新 GUI 验收报告、计划状态和 `manifest.json`；只将可复核的真实截图/测量添加为成功证据，逐个核对 SHA-256 和 Markdown links。
- 结束时列出通过项、失败/阻塞边界、未验证项。不要声称完全原生一致，不要关闭仍未确认的 VoiceOver 或 GUI todo。
- 在本任务独立分支提交，先确认 main 未变化，再 `git merge --ff-only` 本地合入 main；不 push，不 reset，不清理其他 worktree。

## 2026-11-16 follow-up status

- [x] Release Simulator app/extension was rebuilt from the expected Rust receipt and installed on `CE492DAC-44A0-4953-A567-795F4AA405FF`.
- [x] Same-host ordinary-key palette regression was traced to `76c8cfd0` and fixed in `apple/ios/LingxiKeyboard/KeyboardKeyView.swift`; `.systemBackground` surfaces, no normal heavy outline, ordinary radius 5, and nine-key radius 11 are now used.
- [x] Real Files full-pinyin path completed: marked `ni`, numeric layer, marked `ni1` with `你1`, candidate commit, emoji insertion, emoji deletion, numeric deletion, and numeric reinput.
- [x] Numeric and `#+=` screenshots match the supplied same-host native layouts closely.
- [ ] Natural-code double Files path remains open: after `ni → 123 → 1`, the installed host showed raw `ni1` and lost the marked/candidate state. The synthetic production test passes all schemes, so no code change is justified until the live-host discrepancy is isolated.
- [x] Native-like local emoji panel now follows the supplied native structure in real Files: Search Emoji header, left-aligned category title, 7×4/28-item grid, category footer, category selection, and vertical page swipe. Catalog data comes from Unicode Emoji 18.0 and remains static/offline; 19 Emoji 18.0 sequences that rendered as missing glyphs on iOS 27.2 were filtered from the shipped catalog. Exact native search/history ordering remains outside scope.
- [x] Fresh 402pt comparison increased the Emoji content envelope by 10pt, stretched the four-row layout, and moved the footer down to the native measured position relative to the UIKit globe/microphone area. The `^_^` 颜文字 entry is immediately to the right of `拼音` and opens the existing emoticon layer.
- [ ] Ordinary Return was not verified in a system-host field. Files exposes search; Messages did not summon the keyboard through the attempted DeviceHub taps. The synthetic raw-return test remains separate evidence.
- [ ] VoiceOver true gesture activation remains unverified. The simulator reported `VoiceOverTouchEnabled = 0` during this pass, and DeviceHub did not provide a verifiable normal gesture path; no direct `accessibilityActivate()` call was used.
- [ ] Complete fresh geometry matrix remains open. Fresh 402pt DeviceHub/screenshot bounds are recorded, but the 440pt device was unavailable and the referenced 6:46 native pair was not present at its path during this pass.
- [x] Follow-up report and evidence manifest were updated at `docs/eval/2026-11-16-ios-keyboard-gui-followup.md` and `docs/eval/assets/2026-11-16-keyboard-gui-followup/manifest.json`, including the Unicode source, compatibility filter, 7×4 screenshots, category selection, page-swipe evidence, fresh height comparison, and 颜文字 entry.

## 完成定义

- Latest archive 的 Files 数字 literal 路径有真实可审计结果，或明确记录复现的外部阻塞边界。
- VoiceOver 是真实手势激活通过，或明确记录系统/工具能力限制；AX focus 不够。
- 26 键与九宫格 geometry 有同机、同宿主、同坐标的完整新鲜数据；安全修复有证据再实施，否则保留未解决项。
- 报告与 manifest 准确，必要测试通过，改动已本地 fast-forward 合入 main，未 push。
