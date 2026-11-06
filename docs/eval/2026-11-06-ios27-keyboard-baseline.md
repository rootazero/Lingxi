# iOS 27 原生键盘测量基线

日期：2026-11-06。对应[已批准设计 §6.5](../superpowers/specs/2026-11-06-ios-l1-keyboard-design.md)与实施计划 Task 5。

**状态：原生参考采集完成；纯布局模型有自动化证据；Lingxi 自定义键盘视觉与真机验收尚未完成。** 本文中的尺寸不是 Apple 发布的常量。iOS 27 是视觉/行为采集基线，最低部署与兼容目标仍为 iOS 26。

## 1. 方法与证据边界

采用独立、scene-based 的公开 UIKit 测量 App，在空白合成 `UITextView` 中唤起系统简体拼音键盘；从 `keyboardDidShowNotification` 的 `keyboardFrameEndUserInfoKey` 记录屏幕坐标，按 `screen.scale` 裁切截图。公开 `textInputMode` override 从实际激活的输入模式中选择 `zh-Hans`，采集脚本断言输入语言、外观和 Return 类型。没有私有 API、偏好注入、触控注入或网络/调试桥。

取舍：公开窗口几何与图像分析可复现可见表面，却不能揭示原生命中区域、字体实现、材质配方或动画时序。使用有界的项目插值而非设备型号分支，能支持中间宽度，但这些宽度与阈值仍需后续设备校准；不能据此宣称像素级一致。

- SDK / Simulator runtime：27.2；runtime identifier 为 `com.apple.CoreSimulator.SimRuntime.iOS-27-2`。
- 采集工具：XcodeGen 2.46.0、Pillow 12.2.0。
- 所有最终采集：竖屏、实际 `zh-Hans`、Large (`UICTContentSizeCategoryL`)、普通对比度、空白合成文本。
- 每个尺寸各有浅色普通 Return、深色 Search。`enablesReturnKeyAutomatically=false`；这不是自动启用开关为 true 时的空文本禁用证据。
- 当前矩阵没有交叉组合浅色 Search / 深色 Return，也没有采集其他 Dynamic Type 等级或高对比度的原生截图。
- 首次 iPhone 启动曾显示引导层，该图已拒用；通过普通公开重启取得最终真实键盘图，八张最终裁切图均直接检查过。
- 只跟踪键盘裁切图；不跟踪用户最初截图中的宿主 App 私密内容或测量时的完整屏幕图。裁切图里的系统原生候选只是参考内容，不会复制为产品候选。

## 2. 可复现的测量输入

所有数值单位为逻辑点，宽×高；键盘 frame 为屏幕坐标。型号只用于证据溯源，**不是布局模式判断条件**。

| Simulator 型号 | 屏幕 | scale | 原生键盘 frame (x,y,w,h) | 屏幕 safe-area 上/下 | 原生行数 |
|---|---|---:|---|---|---:|
| iPhone 18 Pro Max |440×956|3|(0,608,440,348)|62 / 34|4|
| iPad mini (A20 Pro) |756×1158|2|(0,818,756,340)|32 / 20|4|
| iPad Pro 11-inch (M5) |834×1210|2|(0,870,834,340)|32 / 20|4|
| iPad Pro 13-inch (M5) |1032×1376|2|(0,973,1032,403)|32 / 20|5|

每个型号的浅/深色键盘外框相同。屏幕 safe-area 是采集元数据，不能把其顶部值直接当成键盘局部顶部 inset。

### 可见按键表面

浅色图像转灰度后提取 luma ≥254 的四连通区域，保留 ≥1000 像素、非裁切边缘且外框宽 ≥25pt / 高 ≥30pt 的区域，排除宿主白色边角及图标/字形孔洞。边缘约有 ±1 **像素**不确定性（不是 ±1pt）。这些筛选值是分析参数，不是按键尺寸或可访问性标准。

下表 y 均相对键盘裁切原点；精确各键 x/width 在 JSON 的 `surfaceAnalysis` 中。

| Profile | 各行 y | 各行可见高度 | 每行表面数量 |
|---|---|---|---|
| iPhone |53 / 109 / 165 / 221|45 / 45 / 45 / 45|10 / 9 / 9 / 4|
| iPad mini |63 / 127.5 / 192 / 256.5|55.5 / 55.5 / 55.5 / 55.5|11 / 10 / 11 / 6|
| iPad 11-inch |63 / 127.5 / 192 / 256.5|55.5 / 55.5 / 55.5 / 55.5|12 / 11 / 11 / 6|
| iPad 13-inch |61 / 113.5 / 181.5 / 249.5 / 318|45.5 / 61 / 61 / 61.5 / 61|14 / 14 / 13 / 12 / 6|

观察：756pt 与 834pt 都是停靠式四行紧凑键盘，但后者包含前置 Tab/abc；1032pt 是有独立数字行的五行完整键盘。因此 compact/full 指两种停靠式布局，不是浮动/拆分键盘。

### 截图索引

文件均在 [assets/2026-11-06-ios27-keyboard/](assets/2026-11-06-ios27-keyboard/)：

| Profile | 浅色 Return | 深色 Search |
|---|---|---|
| iPhone |[裁切图](assets/2026-11-06-ios27-keyboard/iphone-light-return-keyboard.png)|[裁切图](assets/2026-11-06-ios27-keyboard/iphone-dark-search-keyboard.png)|
| mini |[裁切图](assets/2026-11-06-ios27-keyboard/ipadmini-light-return-keyboard.png)|[裁切图](assets/2026-11-06-ios27-keyboard/ipadmini-dark-search-keyboard.png)|
| 11-inch |[裁切图](assets/2026-11-06-ios27-keyboard/ipad11-light-return-keyboard.png)|[裁切图](assets/2026-11-06-ios27-keyboard/ipad11-dark-search-keyboard.png)|
| 13-inch |[裁切图](assets/2026-11-06-ios27-keyboard/ipad13-light-return-keyboard.png)|[裁切图](assets/2026-11-06-ios27-keyboard/ipad13-dark-search-keyboard.png)|

[measurements.json](assets/2026-11-06-ios27-keyboard/measurements.json) 保存每次采集 UTC 时间、UDID、型号、输入/显示 traits、屏幕/键盘坐标、源代码及裁切图 SHA256、原始 metadata SHA256、可见表面数据及项目参数。其 SHA256 为 `22e24a7d557d1256383c40702417ff6b6f5b09005073ba1c7ab86bf8e2dfba6b`。

metadata 通过 `commonMetadata`、`profiles`、`contexts` 去重。屏幕与 view 原点均为零且尺寸相等；左右 safe-area 为零。`documentText=""` 记录合成宿主设置，不是读取真实宿主文本。用这些字段重建采集 App 记录的原始键集合，并以 `json.dumps(ensure_ascii=False, indent=2, sort_keys=True) + "\n"` 序列化，八个原始 metadata 哈希均吻合。Controller 另核验了全部八个裁切图和三个采集源文件哈希；没有重跑原生采集。

## 3. Task 5 项目校准，而非原生测量值

### 坐标与支持范围

`KeyboardTraits.hostViewport` 只用于宿主竖屏判定；实际输出使用受约束的 `canvasWidth` / `availableHeight`。后者是包含**键盘局部** safe-area 的总高度。四边局部 inset 只扣除一次，输出坐标保留局部原点。不能用键盘宽高比判断横竖屏，也不能用整个屏幕宽度替代 constrained input-view 宽度。

例如1032pt竖屏宿主中的780pt画布，两侧各12pt后按756pt选择 compact；窄浮动式画布不能借宿主宽度获得 full 布局。

| 模式 | usable width | usable height |
|---|---|---|
| iPhone portrait |320...500|314...400|
| iPad compact portrait |700..<950|320...430|
| iPad full portrait |950...1100|383...460|

这些支持包络及950pt完整布局阈值是项目选择。compact 内795pt的 Tab/abc 分界是756与834两个采样点的中点，**不是发现的 Apple breakpoint**。标准样本扣除本地底部 inset 后，高度分别为314、320、383pt。布局保留测量行高，在允许包络内不任意纵向拉伸；非采样宽度仍需校准。

横屏、浮动/拆分式不足宽度、高度不足、numeric/email/other 输入上下文返回显式空的 unsupported 几何。此阶段不虚构这些输入语义；后续 UI 必须安全降级且不破坏已有 L1 composition。

### 同一几何的三个用途

- `KeyboardLayout` / `KeyboardKeyLayout` 是不可变、Equatable、Sendable 的纯 Swift 值；只依赖 Shared，不依赖 UIKit 或 extension。
- 绘制、命中、VoiceOver 使用同一布局。项目命中策略按相邻表面间隙中点分区，包含左右外侧 gutter；accessibilityFrame 与 hitFrame 一致。最后一行向下延4pt。不是原生命中区域测量。
- iPhone 底部 Globe 的 x14/y274/w44/h40 是项目几何，不是 threshold 分析所得。
- Return/Search 直接携带 Shared `KeyboardReturnAction`；布局不另写 `UITextDocumentProxy` 或自动启用策略。
- 外观、对比度及 small/large/accessibility 三档内容大小是纯输入；具体字体、平台 category 映射、材质与 Dynamic Type 渲染仍由后续 UIKit 层负责。

### 候选条策略

- phone44pt / pad54pt 是参考首行位置后的稳定项目分配，不是原生候选条边界测量。空闲与 composing 不改变该高度。
- 所有 `IOSCandidate` 保持 Rust 原始顺序、身份和文本，包括实际提供的 Emoji 与重复文本；高亮用 absolute index。纯布局不生成 sessionID 或 host epoch。
- fallback cell width：small120、large136、accessibility184pt。可注入实际测量文字宽度，加24pt padding，至少64pt；字符串长度不是字体测量。
- scalar scroll offset clamp 到 `0...max(0, contentWidth - contentViewportWidth)`。所有 cell 保留；visualFrame 平移，hit/accessibilityFrame 一致裁剪到内容 viewport；离屏 cell 的交互宽度为零。
- expand/collapse affordance 固定44pt，滚动不移动它。`expanded` 目前只改变 affordance 状态，**没有扩展候选网格实现**。后续 UI 不能通过独立平移破坏三种几何的一致性。
- UI 路由必须保留渲染时的原始 `KeyboardCandidateToken(engineEpoch, identity)`，不能在旧元素激活时重新生成当前 token。

### 经批准的功能差异

第一阶段不提供 dictation/microphone、编辑助手、剪贴板、AI 或独立 Emoji 面板；不为缺失功能留死槽。phone 将 Emoji 面板表面并入 space；pad 的 mic 表面/间隙并入 space，适当位置使用 Globe 替代原生 Emoji 面板角色。因此产品行数量分别为 phone10/9/9/3、mini11/10/11/5、wide compact12/11/11/5、full14/14/13/12/5。这些差异明确不计作像素一致成功。

原生系统 idle predictions 不会复制为 Lingxi 候选；产品仅呈现实际 Rust L1 数据。动作角色不代表该动作的输入语义已在本任务中实现。

## 4. 复现

### 无需重新启动 Simulator 的表面分析

在仓库根目录，以已安装的 Python / Pillow 12.2.0：

```sh
python3 -I docs/eval/assets/2026-11-06-ios27-keyboard/measure_surfaces.py \
  docs/eval/assets/2026-11-06-ios27-keyboard
```

只读取四张浅色裁切图并与 JSON 逐项比较；不写文件，差异时返回非零。Task5实际结果：四个 profile PASS，行数量依次10/9/9/4、11/10/11/6、12/11/11/6、14/14/13/12/6。未为撰写本文重跑该分析。

### 从公开原生键盘重新采集

以下是复现说明，不是本次 Task5 重新执行记录。仅在确需新测量时运行，不覆盖旧证据：

1. 准备全新临时 harness 目录与单独 DerivedData。只复制 [Sources/App.swift](assets/2026-11-06-ios27-keyboard/Sources/App.swift)、[project.yml](assets/2026-11-06-ios27-keyboard/project.yml)、[capture.py](assets/2026-11-06-ios27-keyboard/capture.py)。保留公开 scene lifecycle，不向产品注入测量代码。
2. 在临时 harness 中用已安装 XcodeGen 生成项目并构建：

```sh
xcodegen generate
xcodebuild -project NativeKeyboardBaseline.xcodeproj \
  -scheme NativeKeyboardBaseline -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath '<temporary-DD>' CODE_SIGNING_ALLOWED=NO build
```

3. 用 `xcrun simctl list devicetypes` / `list runtimes` 找到表中型号与现有 iOS27.2 runtime，创建/启动独立 Simulator。不要操作其他任务正在使用的 destination，不安装缺失 runtime，也不替换生产 App。用公开 `simctl install` 安装临时构建的 `NativeKeyboardBaseline.app`。
4. 公开启动，待 `keyboardDidShow` 写出 metadata，再采集（替换 UDID/profile/绝对 harness 路径）：

```sh
xcrun simctl launch '<UDID>' local.lingxi.measurement.native-keyboard \
  -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
python3 -I '<isolated-harness>/capture.py' '<UDID>' '<profile>-light-return' 1 0
xcrun simctl terminate '<UDID>' local.lingxi.measurement.native-keyboard
xcrun simctl launch '<UDID>' local.lingxi.measurement.native-keyboard \
  -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --dark --search
python3 -I '<isolated-harness>/capture.py' '<UDID>' '<profile>-dark-search' 2 6
```

5. `capture.py` 会在隔离 harness 中暂存完整截图、metadata、裁切图及 manifest。其截图像素尺寸必须等于 screen bounds×scale；裁切边界来自键盘 screen frame×scale。语言或 traits 不符立即失败，但仍需直接检查有无引导层/缺失按键；必要时普通公开重启，而非修改系统内部偏好。
6. 只将必要的键盘裁切图/元数据/溯源结果纳入新基线；不提交完整截图、生成项目、Info.plist、App、DerivedData 或其他宿主内容。关闭本次专用 Simulator。

原始 harness 构建曾出现跳过 AppIntents metadata 的提示；测量成功后没有在 Task5重复构建。它不影响此纯布局任务的 SwiftPM 编译结果，也不构成已验证产品安装。

## 5. Task 5 自动化结果

实现提交：`0f46a1fa67dbb81b9b2c6792a0b59752edc7d758`，BASE `c8d8b69089ec7ce6934cd46a810381577cb867a9`。环境 Apple Swift6.4.2 / arm64 macOS27.2 / LLVM21。

- 初始缺失类型 RED；新增 scrollOffset 接口 RED；非均匀 iPhone Shift/Delete 外侧间隙回归有4个失败断言后修复。
- 最终 `swift test --package-path apple/ios --filter LingxiIOSLayoutTests --enable-code-coverage`：17个测试声明通过（16新增+1既有 marker）。
- 最终源码完整 archive-free `swift test --package-path apple/ios --enable-code-coverage` 一次：Shared20、Bridge8、Layout17，共45个 Swift Testing 声明通过；无报告的编译警告、失败或跳过。Legacy XCTest runner 的0项不计为新测试。
- 新可执行 Layout 源码：309/309行、55/55函数、134/134regions。Controller 核验了对应 coverage JSON；LLVM未提供非零 branch/mcdc计数，不宣称分支覆盖率。该文件是 Layout product coverage，不是全包或测量 harness coverage。
- /verify：`NOT_READY tree=9b05f1125d05: build=not run lint=not run tests=UNMAPPED`。现有用户 policy 没有 iOS lane；未修改 policy、未运行不必要的 Rust build/lint，不将它改称 shipping green。
- 没有为本文重跑已绿的 SwiftPM / Xcode / Rust 测试或原生采集。SwiftPM这些结果不是 live FFI、安装扩展、真机或视觉对比证据。

## 6. 验收缺口与后续记录

| 项目 | 当前证据 / 状态 |
|---|---|
| iOS27原生 portrait参考 |四尺寸×两场景，八张合成宿主键盘裁切图已采集|
| phone/compact/full纯几何 |Task5自动化结果如上；独立任务审查另行记录|
| Lingxi 自定义 UI 对比 |未完成；原生截图本身不能证明产品视觉一致|
| 字体baseline/材质/圆角/阴影/气泡/触控 |原生精确参数未测；需要实际渲染与校准|
| VoiceOver/Dynamic Type |纯模型有几何测试，不是真实平台交互验收|
| iOS26 runtime |NOT RUN；当前仅有27.0/27.2 runtime，部署/API编译不等于26运行验证|
| Full Access / App Group /安装扩展/secure field/Spotlight |真实安装或签名设备端验证尚未完成；合成 traits不等于真实宿主端到端验证|
| 硬件性能与内存 |NOT RUN；需要P50/P95/P99及extension phys_footprint /终止恢复，不用Simulator平均值替代|
| 横屏/浮动/拆分/外接键盘 |首批范围外；安全降级仍需后续UI层验证|

未做：产品 UIKit canvas/touch/proxy实现、expanded candidate grid、Rust/ABI改动、云端/语音/剪贴板接入、真机安装、iOS26 runtime安装、性能/jetsam或像素一致承诺；没有推送、合并main或外部发布。本记录只写入当前隔离工作树。后续 Task7 应扩展此记录加入实际产品对比与验收证据，不能用新报告覆盖原始溯源。
