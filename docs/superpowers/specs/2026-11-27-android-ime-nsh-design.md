# 灵犀 Android 系统输入法与 NSH 管理界面

状态：已批准「NSH 设置 + 原生键盘」及本文首版范围。

## 意图与范围

在 Android 上交付能在其他 App 里启用和使用的灵犀系统输入法，不是桌面 Workbench 或应用内键盘。用 iOS 的输入语义和移动端布局作为基准，通过 Lingxi NSH 提供管理界面，继续使用共享 `core/` Rust 引擎，避免复刻拼音、候选、词库与学习算法。让目前的 Windows 开发机能构建、调试，并在 Android 模拟器里复现完整输入路径。

首版验收范围是离线 L1：手机 26 键全拼/双拼、全拼九宫格、九宫格拼音选择列、候选栏与翻页、组合/上屏/清空、退格、中文/英文切换、数字与常用标点、系统输入法切换，以及词库安装与已安装状态。双拼回车提交原始编码；九宫格未完成组合照 iOS 规则处理，确认键不能误送裸数字。全拼九宫格与双拼 26 键采用 iOS 已有的 layout/scheme 分离规则。机型适配以手机竖屏与横屏宽度变化不截断、可完成输入为准，不复制 iPad 分体布局。五笔、语音、云端和本地 AI/L2/L3/L4、剪贴板读取、账号、商业化、Play 发布与公开签名不在首版；首版不声明与 iOS 的全部功能等价。

## 方案与选择

1. **采用：NSH 管理界面 + 原生 Kotlin IME。** 同一个 APK 中由 Android Activity 挂载 NSH `NshView`，负责启用引导、输入设置和词库页；系统通过 Kotlin `InputMethodService` 创建键盘和候选视图。共享配置、资源与输入语义，不共享桌面窗口和 Workbench。这条路线沿用既有跨平台边界，并使 L1 不依赖 NSH 视图、JS VM 或管理 Activity。
2. **NSH 同时渲染键盘与管理界面。** `NshView` 可以嵌入 Android 应用，但公开示例没有证明它在 `InputMethodService` 的焦点、重建、窗口和输入事件路径上可用。采用它需要真实 IME 原型及独立验收，也会让键盘依赖另一套运行时生命周期；首版不采用。
3. **全部原生 Kotlin。** 实现直接但放弃 Android 上的 NSH 管理界面，会逐步产生各平台独立的偏好和词库交互；不满足统一架构目标。

## 模块与数据所有权

- `platform-only/android/` 放 Android Gradle 工程、Kotlin Activity / `InputMethodService`、原生键盘与候选视图、`AndroidInputConnectionAdapter`、平台存储和 JNI。使用一个应用 ID、同一 Android 进程和私有 `filesDir`；Activity 与 Service 生命周期独立，任一方不持有对方。最低 API 26（NSH AAR 的下限）；首个验证构建包含模拟器 `x86_64` 和真机 `arm64-v8a`。使用仓库的 Rust 工具链；Gradle Wrapper、AGP、Kotlin、compile/target SDK、NDK 与 NSH AAR 版本及 AAR 校验和由实施计划按可运行工具验证后固定。仓库不提交 Android Studio、SDK 或 NSH AAR 二进制，依赖从固定版本和校验和重现。
- `nsh/mobile/` 放 Android 打包的 NSH 管理入口，用 `nsh/shared/` 的已有主题等平台无关代码，不把桌面 TSX、固定候选宽度、桌面宿主或窗口 API 当移动层依赖。复用设置字段名、词库状态与操作的值语义，但不为未来平台提前做大重构。Android 宿主只暴露启用引导／打开输入法选择器、读写设置和词库状态／操作等明确能力，不暴露任意文件路径、网络或 `InputConnection` 访问；正式运行只加载同包可信静态 bundle，不加载远程 UI。引用项目已固定的 NSH 0.6.0，先验证该版本 AAR 在 Android 管理 Activity 上能装载本地 bundle 并往返一次真实宿主调用；这个步骤失败时明确报告，不把只有 Native Activity 的结果称为 NSH 方案已完成。
- `core/` 保持共享并且不依赖 Android。Android 侧薄 JNI 连接既有 `core/crates/ffi/include/lingxi_track_a.h` 与 Rust `ffi`，默认以 Android 专用 `.so` 链接共享静态库；缺失的平台无关能力才补既有共享接口，不移植 Swift 算法。会话帧返回 owned 值：组合文本、raw input、display pinyin、拼音选择列、候选身份、翻页状态、提交结果与类型化错误。不跨 JNI 保存 Rust 的临时指针。JNI 与 Kotlin 都不推测候选顺序或用文字匹配候选身份。

## 编辑器生命周期与安全

`LingxiInputMethodService` 识别正在编辑的 `EditorInfo` / `InputConnection`，为活动编辑器绑定新的会话代次。`AndroidInputConnectionAdapter` 是唯一读写 `InputConnection` 的部件；自有组合作为 marked text，提交只用当前绑定目标的 `commitText`，结束自有组合按 Android 生命周期安全处理。游标或选区离开自有组合、窗口/目标切换、Service 重建、配置切换、编辑失败都会使旧状态失效。只在当前编辑器身份和代次还有效时结束自有组合；旧连接不可用时丢弃本地状态，不拿新连接清理旧文本。禁止为候选读取应用周边文字。退格优先消费引擎缓冲；普通直接退格使用平台支持的 Unicode 路径，并验证代理对不破坏字形。组合和学习是两道独立门禁。有效、当前的连接，加上 `EditorInfo.inputType` 中普通 `TYPE_CLASS_TEXT`／`TYPE_TEXT_VARIATION_NORMAL`（含多行），足以允许离线中文组合。`IME_FLAG_NO_PERSONALIZED_LEARNING` 不取消已有的组合资格，但必须禁止学习。个人学习默认关闭；仅用户开启且当前目标有普通文本证据、未要求禁学时才能写学习。没有可用的编辑器证据、`TYPE_NULL`、未知类型／variation、密码（含可见、网页与数字密码）及明确不适合组合的 PIN、数字、电话、支付／验证码等字段不创建中文组合、不写学习；有可用连接时只提供适合该字段的直接输入，否则不消费事件。Android 宿主若把敏感框错报为普通文本框，IME 无法仅凭 `EditorInfo` 区分；这类输入也不会离开本机，默认不学习。首版不发按键、候选、编辑器文本或凭据到网络或日志。所有候选（含九宫格拼音选项）点击校验当前编辑器代次、Rust session/generation 和候选绝对身份，过期即丢弃。硬件键盘补充映射不阻塞软键盘闭环；如在首版映射，未处理的组合键必须交给宿主。

管理 Activity 不是 L1 前置条件。资源 I/O、网络、安装和模型创建不放在按键热路径。Rust host 由 IME 会话所有者串行使用，输入和结果严格按序；异步准备结果必须带目标/资源版本，失效不得发布。没有可用字典时仍能启用键盘并直接输英文/数字，显示可打开管理 Activity 的状态，不逐键重试联网。安装、下载或配置失败不能清除最后一个有效版本。性能按纯离线、热/冷启动分别记录 P50/P95/P99；按键处理 P95 ≤ 5 ms、首候选可见 P95 ≤ 20 ms 是项目目标，不在实测前宣称达标。

## 设置与词库

由单一 Android 存储所有者在 `filesDir` 管理同一份 `config.json` 和 `dict/base`、`dict/extensions`、`dict/auxiliary`；设置原子写入、保留未知字段，用完整版本快照通知 Service。仅在安全组合边界切换资源和方案，不改变旧组合候选的含义。沿用项目配置文件/权限规则，不用系统凭据库，不在此版添加 AI 凭据入口。正式词库资源只来自 `core/data/out` 的独立分发产物；APK 不内置词库/辅助表。复用当前分发 manifest、本体校验/Gate 及通道分层；下载／导入仅由管理界面触发或安排后台任务。文件先校验和暂存，激活成功才发布为新的完整快照。没有配置正式 HTTPS 渠道时，不假装自动下载已经可用于发布；本机用现有真实 `.lx` 产物通过调试专用导入或 `distribution/dev_local_channel.py` 验证完整链路，明文开发通道不能进入发布构建。可选扩展与辅助词库遵循相同目录和校验契约，首版默认不依赖它们。

## 构建与验收

1. 本机 Windows：验证 Android Studio/JBR、SDK 管理器、API 35/36、NDK、ADB、NSH Android 运行时、仓库 Rust 的两个 Android targets；创建并实际启动一个 WHPX 加速的 API 36 模拟器（Google APIs x86_64）。固定 Gradle Wrapper 后用同一套安装做可重复构建。开发环境安装独立于产品实现，不改系统级虚拟化功能和机器信任存储。
2. 用货真价实的 Gradle/JNI 构建产出调试 APK；模拟器通过系统启用/选择已安装的 IME，在不由灵犀 Activity 控制的编辑器里用软键真实输入、选字、换焦点、方向变化、杀死/重启宿主后再输入。分别覆盖九宫格拼音选择、双拼 raw 回车、候选过期、UTF-16/Unicode、普通框允许组合、禁学标志下仍可组合但不持久学习、密码或未知类型下不组合、资源缺失和网络关闭。确认 NSH 设置修改确实影响下一轮安全输入，词库安装与失败恢复可见。APK 内容与签名检查不代替编辑器验证。
3. Kotlin/JVM 验证布局/路由/配置快照与代次校验；Android instrumentation 与 `adb` 驱动第二应用的真实 `InputConnection` 即时组合和提交，收集可复现步骤、截图、日志和延迟分位数。清理测试日志中的用户文本，仅输入公开合成样例。真机 `arm64-v8a` 用于生命周期、触控/旋转、TalkBack 和性能验收；如果本机未连接真机，将明确区分模拟器已验证、真机未验证，不宣布发行。构建产物只以开发签名发本地 QA。

## 留给实施计划的决定

根据本机探针固定工具版本、可校验的 NSH AAR 取用方式、Gradle 模块组织、JNI 数组/结构编码、模拟器驱动方式及测试编辑器；遵从现有 Rust FFI 帧语义，按最短可验收的垂直切片推进。落地顺序为 NSH 管理页与 JNI 能力探针 → 真实编辑器的 L1 竖切 → 26 键/九宫格与生命周期边界 → 词库和设置 → 完整验收。`docs/architecture/platform-boundary.md` 只在得到证据后更新平台状态，不把 Android 路线扩展到其他平台。
