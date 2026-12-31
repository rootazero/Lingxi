# 灵犀输入法原生界面设计

**状态：分阶段实施，已获取 Windows-test 100% 浅色横排对照，其余组合待测**

**2026-12-31 修订** · `8c2aeef5` 已纳入正式测试包 `ff0dd390` 的四项修复。用户提供的两张旧版图中，系统 STATIC 控件将读屏名称当成逗号分隔的正文。保留 `WM_SETTEXT` 经 `DefWindowProcW` 只更新名称的修复，收起、展开及重绘后均不得在画面显示该名称。借鉴用户提供的 macOS 两态布局，首行保留独立序号、选中项与箭头，展开后按统一列起点排布，长词跨列，保持输入顺序及同一套绘制与点击边界。优先显示彩色表情，系统不支持时回退单色。无对应操作的控件不照搬。

**2026-12-31 修订** · 横排展开时，在相邻常规候选行之间预留的空隙中绘制一条物理像素的细线，止于展开控件的竖线。收起和竖排保持原状。沿用系统配色，保留原有装行、编号、补充行和点击区域。

Windows-test 的普通 Windows Terminal，系统 build 28000、96 DPI，微软拼音浅色横排高度 34 px，选中项浅底、左侧蓝色指示条，控件用细分隔线区分。灵犀现有 GDI 收起 398 × 37 px，展开 398 × 161 px。以上仅用于这个环境的初始实现。受测系统仅一台，不更改用户桌面缩放或主题。允许在专用开发分支并行开发和验证其他阶段，缺失的系统、DPI、主题、呈现时间及资源数据继续列为待验。材质无实测支持时维持实底，保留整套 GDI 回退。

**2026-12-31 修订** · 代码基线 `fb17ada5` · 实施顺序为 Windows → Android → Linux。

候选框和键盘走平台输入法接口，设置界面统一用 nsh。Windows 只重做 TSF 浮窗的呈现，Android 保留原生键盘，Linux 继续由 fcitx5 画候选。所有改动留在 `platform-only/`，不改 `core/`、C ABI、词库、学习、AI 门禁或输入协议。设置依赖不得进入按键路径或 Windows 宿主 DLL。

下文的**已核实**指基线源码或所引官方接口，行号均指该基线。**建议**是实施取舍，**推断**列出依据和改选条件。**待测**包括尚无截图、尚未运行或文档未保证的效果。除开篇注明的对照与实测外，下文基线调查未包含其他构建、性能或实机结论。

## 1. 共同验收口径

| 平台 | 按键 P95 ≤ 5 ms | 首个候选可见 P95 ≤ 20 ms |
| --- | --- | --- |
| Windows | TSF 收到实际按键至处理返回，含同步编辑和重绘 | 同一按键入口至屏幕首次出现该代 L1，含系统合成 |
| Android | IME 收到产生该键的触摸事件至同步处理返回，普通键取抬起，按下即生效的键取按下 | 同一起点至含该代候选的首帧显示，含主线程排队和合成 |
| Linux | `Engine::keyEvent` 进入至返回 | 同一起点至 fcitx5 前端首次显示该代候选，含进程间传递和合成 |

建议在每阶段改动前后用同一设备、版本、词库、测试词序列、主题、缩放、刷新率和供电条件对测。每组预热 20 次后至少取 200 次有效输入，重复三轮，分报各轮样本数和 P50/P95/P99。另起新进程或新会话重复首开，单列冷启动、首次创建设备和首次可见数据，不混入热样本。按键覆盖连续输入、回删、翻页和选择，可见性只统计应有候选的输入，漏显单记失败。不得靠剔除慢帧达标。

只用无敏感内容的固定测试字段。按单调时钟标事件序号，分别用 Windows ETW/PresentMon、Android Perfetto 帧时间线、Linux 合成器呈现记录关联显示帧，配合同步高速录像核对内容。无法关联时用带同步输入标记的外部高速录像，报告采样误差。`EndDraw`、`invalidate()`、`updateUserInterface()` 返回都不能证明可见。测不准就标待测，预算超限或只测到提交时间均不算通过。测试日志不含输入、候选、建议内容或屏幕原文。三端当前数值均待测。

## 2. Windows · TSF 原生候选框

### 已核实的现状与差距

以下文件相对 `platform-only/windows/tsf/`。沿用[系统输入法设计](2026-11-22-windows-tsf-ime-design.md#5-候选-ui优先内联浮动需独立证明)的显示许可与内联组合约束、[视觉规范](2026-11-23-windows-settings-tsf-visual-refinement-design.md)的高对比与全文要求。行边界、点击和分页以[后续布局规范](2026-11-25-windows-tsf-candidate-layout-local-l2-design.md)及当前代码为准。

| 位置 | 已核实的行为和缺口 |
| --- | --- |
| `Cargo.toml:9–40`、`src/candidate_popup.rs:82–103,352–405,529–542,585–660` | TSF 是 `cdylib`，使用 `windows = 0.62.2`。`STATIC` 弹窗带 `WS_EX_NOACTIVATE`、`WS_EX_TOOLWINDOW` 和 `WS_POPUP`，用 `SWP_NOACTIVATE` 定位、`SW_SHOWNOACTIVATE` 显示，`WM_MOUSEACTIVATE` 返回 `MA_NOACTIVATE`。当前以 `SetWindowRgn` 裁圆角，`WM_PAINT` 在 HDC 上绘制，失败清帧。 |
| `src/candidate_popup.rs:947–1013,1187–1212,1213–1379,1388–1444` | GDI 字体、`GetTextMetricsW`、`GetTextExtentPoint32W`、`DrawTextW` 负责量字与绘制。普通深浅色取 `AppsUseLightTheme` 配固定蓝色，高对比用系统色。已有窗口可访问名称，缺系统强调色、DirectWrite 和系统材质验证。 |
| `src/candidate_layout.rs:47–79,102–196,196–373`、`src/candidate_popup.rs:247–261,986–1013` | 以测量结果装行，横排按配置宽度及工作区限制，预留展开控件，竖排每行一项。已有页范围、补充区布局和按草稿身份、DPI 复用的测量结果。 |
| `src/dpi.rs:18–66`、`src/candidate.rs:35–109,153–207,233–319`、`src/runtime.rs:480–507,573–635` | 线程级 Per-Monitor V2 作用域退出恢复。TSF 管显示许可、当前可访问视图、全文与页索引。运行时复核焦点、组合所有权、布局票据和命中身份。界面不能自行决定上屏。 |

### 先取微软拼音对照，再定尺寸

同机、同一显示器原生分辨率，在记事本普通文本区固定插入点与字号，记录 Windows 构建号、微软拼音版本、强调色、透明效果开关、文本大小和候选设置。每格取无损原始像素图，保留插入点、窗外余量、背景与阴影，不经聊天软件缩放。横排取收起和展开，竖排取短列表和长列表，每组覆盖首项与非首项高亮。若目标版本没有对应布局，记录版本、设置和缺项，另找支持该布局的系统版本，不旋转图片替代。

| 显示缩放 | 浅色横排 | 浅色竖排 | 深色横排 | 深色竖排 |
| --- | --- | --- | --- | --- |
| 100%（96 DPI） | 待测 | 待测 | 待测 | 待测 |
| 150%（144 DPI） | 待测 | 待测 | 待测 | 待测 |
| 200%（192 DPI） | 待测 | 待测 | 待测 | 待测 |

各格用相同短词、多字长词和足以翻页的输入。另取屏幕下沿上翻、窄工作区、透明效果关闭、高对比及跨屏样本。对照图与灵犀图并排标注以下数据。

| 量取对象 | 记录项 | 微软拼音实测 |
| --- | --- | --- |
| 窗口 | 去阴影外框宽高、四边内距、边线厚度、圆角半径、阴影四向外扩、插入点至窗边水平和垂直偏移 | 待测 |
| 行与控件 | 行高、行距、项距、序号列宽、序号至正文间距、选中块宽高与内距、指示条宽高和偏移、展开箭头及分隔线占位 | 待测 |
| 文字 | 序号与汉字可见字面高、基线差、上下留白、截断位置和省略号宽度。字体、字号、字重只能用试排比对推断 | 待测 |
| 色与材质 | 明暗底色、正文、次文字、选中前景及底色、边线和强调色。用深浅两种已知底图重复采样，记录背景透出与失焦观感 | 待测 |

先记物理像素，再按 `DIP = px × 96 / DPI` 对齐，保留原图及舍入差。单张截图无法确定透明度或模糊参数。只校准层级、密度、留白、对齐和可辨性，不承诺逐像素一致，不从截图推断点击热区，不覆盖用户设定的候选宽度。

### 绘制选型与宿主成本

**建议先用 DirectWrite + Direct2D 的 DC 渲染目标做可靠默认路径。** 文字由 `IDWriteTextLayout` 统一测量和绘制，`ID2D1DCRenderTarget::BindDC` 复用现有 `BeginPaint` 的 HDC。同一绘制事务可退 GDI。先用真实无激活窗口试验系统材质，不能由不透明 DC 成功出字推断背景可以透出。

| 方案 | 任意宿主内的 DLL、初始化和内存 | 线程、设备丢失与改选条件 |
| --- | --- | --- |
| DirectWrite + D2D DC | 需 `dwrite.dll`、`d2d1.dll`，保留现有 GDI。内部位图再经 GDI 复制，多一次拷贝，成本随像素面积增长。无需自行创建设备链。 | 在窗口所属线程绑定当前 DC，位置或尺寸变化重绑。`BindDC` 或 `EndDraw` 失败当帧回退。适合小窗及保留现有绘制事务。 |
| DirectWrite + D2D HWND | 同样的两项直接依赖，系统可能再加载图形驱动。按窗持有目标和后备缓冲，创建、首次呈现、`Resize` 成本待测。 | 所属线程绘制和调整尺寸，设备丢失重建目标、画刷。若 DC 拷贝或缩放导致超预算，且 HWND 实测达标、遮挡恢复与 GDI 切换无残帧，改选此项。不能假定 HWND 目标支持逐像素透明。 |
| DirectWrite + D2D 设备上下文 + DirectComposition | 增加 `dcomp.dll`、D3D11、DXGI 设备、合成表面和驱动资源。按宿主进程重复初始化，冷启动和显存压力推断最高。 | 同一窗口线程管理合成树、预乘 alpha 表面与 `Commit`，设备移除时拆除视觉树、设备及关联表面。只有系统材质在无激活窗口确实可见、普通路径无法保留它、实测多进程成本可接受且延迟达标时才改选。不可用时撤下合成层恢复普通窗口。 |

三案均不在 `DllMain`、注册、枚举输入法或按键测试回调里创建设备。首次有显示许可时按需初始化，使用共享型 DirectWrite 工厂和所属线程的单线程 D2D 工厂，不改变宿主 COM 单元或进程 DPI 模式，不跨线程传 HWND 关联资源、TSF 对象或编辑 cookie。可选库用系统目录限定的延迟解析，避免静态导入缺失使整个 TIP 加载失败。复用工厂与当前窗目标，缓存限当前草稿，撤销即释放文本，关窗和停用释放关联资源。禁止每键创建工厂、读注册表、同步刷新合成器或等待 GPU。

**待测**：以同一宿主未启用、现有 GDI、各试验方案对照，记录首次显示前后实际新增模块、加载及首次建厂/建目标/首帧耗时、私有提交、工作集、GPU 专用与共享内存、GDI/USER 句柄。分别测单进程、多进程同时输入、重复开关及设备重建后是否增长。上表列的是直接依赖与风险推断，不能把宿主已加载的模块全算新增，也不能假定 DC 必然更省内存。

### 系统外观、显示与退化

1. **系统下限**沿用原生 x64 Windows 11，最低目标 build 22000。用 `DwmSetWindowAttribute` 请求 `DWMWA_WINDOW_CORNER_PREFERENCE`、`DWMWA_USE_IMMERSIVE_DARK_MODE` 和可用的 `DWMWA_BORDER_COLOR`。先清现有窗口区域，正常路径不再设 `SetWindowRgn`，也不做分层窗口逐像素裁边。圆角、阴影都由 DWM 决定，系统不给时接受方角或无阴影。22000 没有公开的 `DWMWA_SYSTEMBACKDROP_TYPE`，使用实测的明暗纯色。更早系统不扩大支持范围，属性不支持或调用失败均可继续纯色绘制。
2. **22621 起先实测** `DWMWA_SYSTEMBACKDROP_TYPE = DWMSBT_TRANSIENTWINDOW`，必要时试 [`DwmExtendFrameIntoClientArea`](https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/nf-dwmapi-dwmextendframeintoclientarea) 和保留背景的合成表面。以原有 `WS_EX_NOACTIVATE` 弹窗在活动编辑器上试验，分别测真实不同底图、切焦、透明效果开关、节电与远程桌面。记录 HRESULT、前台 HWND、焦点、截图与首帧。系统可能将始终不激活的窗口视为非活动，或客户区不透明填充会遮住材质，均属待测。调用成功不等于可见。验证前默认纯色，不能稳定透出、出现黑底或闪烁就关闭材质，采用对照图量出的近似纯色。不得激活弹窗换取透明，不使用私有 DWM 属性、自绘模糊、截取宿主背景或模拟阴影。
3. **主题**优先 `SystemParametersInfoW(SPI_GETHIGHCONTRAST)` 与 `GetSysColor` 的窗口、文字、高亮、选中文字色，高对比强制实底及明确边界。普通模式读取 `UISettings.GetColorValue` 的前背景和 `Accent`，依据明暗选择经对照的调色板，强调色优先用于选中标记，始终另有形状提示。宿主无可用 WinRT 环境时保留现有明暗判定，用 [`DwmGetColorizationColor`](https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/nf-dwmapi-dwmgetcolorizationcolor) 返回的可用色或系统高亮色降级。只在初始化及主题、系统色、设置、DWM 色变通知时刷新缓存。文字与背景无法区分时改系统色对。
4. **量绘一致**以 DirectWrite 建序号、正文、标记和提示文字布局，禁自动换行，按字体回退、字形外伸、基线和含尾空格宽度量取。按目标 DPI 将边界统一换算到物理像素并向外取整，传入原有装行逻辑。绘制从同一布局和矩形还原 DIP，不能再缩放一次。省略按字形簇裁切，保留完整省略号。测量缓存键包括草稿、DPI、字体/度量版本与绘制后端。`WM_DPICHANGED`、显示器变化时沿用隐藏、重算、验证、重显，工作区下方放不下则上翻并夹紧。
5. **候选身份**保留内联组合、`BeginUIElement` 许可、枚举全文、分页与 `Update/EndUIElement`。`pbShow = FALSE` 时不自绘。只在当前帧成功、可见且仍属原目标时发布视图与 `STATIC` 可访问名称。保留横竖排、展开/收起、当前行编号、翻页、方向键、数字、空格、Enter、Esc、星号和无匹配提示。按下到抬起须命中同一有效目标，定时派发再核验视图、代次、焦点和许可。省略只影响显示，不改变全文、候选顺序或提交次数。保留已有补充区能力，不启用新候选来源。
6. **失败仍能输入**。工厂、字体、布局、目标、画刷创建失败直接用现存 GDI 量绘整帧。`BeginDraw` 后检查 `EndDraw`，遇 `D2DERR_RECREATE_TARGET` 销毁目标相关资源，当前有效 HDC 上先用 GDI 完整覆盖，下一次有效重绘才尝试重建。若 GDI 重测改变行或宽高，先撤销原命中和名称，在原发布流程中按同一草稿重排、重定位再发布，禁止把新图配旧热区。单次发布至多切换一次，连续失败锁定本窗 GDI。若连 GDI、几何或焦点也不可用，沿用 `unavailable()` 隐藏和通知，保留宿主正常编辑、取消和后续重试，禁止盲选、吞键或补交文本。

### 实施文件与验收

- 在 `tsf/Cargo.toml` 只增加所选 Win32/WinRT 绑定。`src/candidate_popup.rs` 保留生命周期、GDI 退路和可访问名称，新增 `src/candidate_render.rs` 收拢 DirectWrite/D2D 资源与绘制，按现有模块方式接入。`src/candidate_layout.rs` 只调整经对照的间距与度量输入。`src/dpi.rs`、`src/candidate.rs`、`src/runtime.rs` 原有授权及选择逻辑不动，补回归测试。Windows 设置继续用原 nsh 界面。
- 自动测试覆盖 96/144/192 DPI、混合中西文与生僻字、长词省略临界宽、窄屏和零空间、横竖排页范围、按下后切焦或换页、重复撤销、原始全文与名称一致。逐项注入初始化失败、设备丢失、重绘重入、系统属性拒绝和高对比切换，断言 GDI 有可见像素、旧视图不可点、线程 DPI 已恢复、无空白成功帧。
- 实机用 22000 与 22621 或更新版本，在记事本、Edge 本地普通输入框和不同 DPI 感知宿主中验证。完成 12 格对照、跨屏、屏幕边缘、主题和强调色热切换、讲述人、键鼠选择、失焦销毁与重开。记录点击前后焦点和插入结果，要求宿主始终持焦、只上屏一次。另测禁绘、安全字段、设备恢复及第 1 节两项预算。

接口依据：[DirectWrite 文字布局](https://learn.microsoft.com/en-us/windows/win32/api/dwrite/nn-dwrite-idwritetextlayout)、[D2D 与 GDI 互操作](https://learn.microsoft.com/en-us/windows/win32/direct2d/direct2d-and-gdi-interoperation-overview)、[HWND 目标及设备重建](https://learn.microsoft.com/en-us/windows/win32/api/d2d1/nn-d2d1-id2d1hwndrendertarget)、[DirectComposition 架构](https://learn.microsoft.com/en-us/windows/win32/directcomp/architecture-and-components)、[DWM 属性及版本](https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute)、[系统背景类型](https://learn.microsoft.com/en-us/windows/win32/api/dwmapi/ne-dwmapi-dwm_systembackdrop_type)、[圆角限制](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-rounded-corners)、[系统配色](https://learn.microsoft.com/en-us/uwp/api/windows.ui.viewmanagement.uisettings.getcolorvalue)、[TSF 显示协商](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfuielementmgr-beginuielement)、[线程 DPI](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setthreaddpiawarenesscontext)。

## 3. Android · 原生键盘

### 已核实的现状与差距

以下路径相对 `platform-only/android/app/`，Kotlin 文件在 `src/main/java/dev/lingxi/android/`。

| 位置 | 已核实的行为和缺口 |
| --- | --- |
| `build.gradle.kts:20–26,39–61`、`src/main/AndroidManifest.xml:19,32–38`、`src/main/res/xml/input_method.xml:1–11`、`SettingsActivity.kt:39–56` | `minSdk 26`，编译与目标 API 36。系统绑定原生服务，设置挂载 nsh 0.12.0 的 `NshView`。输入法 XML 已声明设置入口和切换能力，尚未声明内联自动填充。 |
| `KeyboardView.kt:29–74,74–142,267–335` | 原生 `LinearLayout`、可滚动候选和带按钮语义的可聚焦文字键。已有深浅色常量、横屏紧凑布局和系统边距，缺动态色、气泡和系统建议容器。 |
| `KeyboardLayout.kt:3–52`、`KeyboardGestures.kt:5–62`、`KeyboardView.kt:147–265` | 键帽与实际值可不同。普通键由子视图点击处理，退格、空格、语言键、临时切层等另走手势逻辑。已有取消、失焦和会话清理。 |
| `LingxiInputMethodService.kt:54–122,149–169,348–365,409–438`、`EditorPolicy.kt:6–21` | 开始输入时重置、绑定当前连接，候选按编辑器代次、会话和帧校验。当前仅普通文本可组合，学习还受授权与禁止个性化标记限制，语音另有条件。不能拿学习开关代替字段隐私判断。 |

### 建议的实现与退路

**配色。** API 31 起由输入法当前显示上下文的 `Resources` 解析 `android.R.color.system_accent1_*` 和 `system_neutral1_*`，分配到键盘底、键帽、正文、功能键、候选高亮和气泡。按 `uiMode` 选明暗阶，选中态另加边界或形状。视图创建、重新显示、主题/壁纸配色或显示配置变化时重读，更新已有键与候选样式，不能因行数据相同跳过换色。API 26–30、厂商资源缺失、解析异常或对比不足沿用原明暗色。API 34 起使用 [UiModeManager.getContrast](https://developer.android.com/reference/android/app/UiModeManager#getContrast()) 适配用户对比度，API 36 起另查 [AccessibilityManager.isHighContrastTextEnabled](https://developer.android.com/reference/android/view/accessibility/AccessibilityManager#isHighContrastTextEnabled())。高对比下优先清晰的实底和前景色，低版本不调用隐藏接口，各版本普通文字对比度目标至少 4.5∶1。不引入需要 Activity 才能生效的主题包装，不为取色读取壁纸。

**按键气泡。** 在 `KeyboardView.dispatchTouchEvent` 现有分派前旁路观察单指普通 `KeyAction.Text`，复用 `hit()` 和真实键矩形。按下只预览 `Key.label`，不显示字段内容、候选或提交值。用同一 IME 根视图的 `ViewOverlay` 与可复用 `Drawable`，按键上方居中，按当前显示器密度、字体比例、横屏和 `WindowInsets` 夹紧。无空间则隐藏，不能遮住正在触摸的键。离开原键立即撤下，不增加滑行选字。抬起、取消、多指、长按接管、切层、重排、失焦、隐藏、换编辑器和视图分离均清除。覆盖层无点击、焦点和朗读节点，绘制失败只关预览，不改变原事件返回值。不得额外调用 `onKey`、`performClick` 或提交，保留退格连发、空格拖动、Shift/数字临时层、语言菜单、九键及辅助码。API 26 可用。

**系统内联自动填充。** API 30 起在 `src/main/res/xml-v30/input_method.xml` 保留原有设置入口、切换属性和子类型，并增加 `android:supportsInlineSuggestions="true"`。基础 XML 继续供 26–29 使用。由系统 `InputMethodService` 回调接入，API 30 专用类型和逻辑限制在对应版本路径。26–29 不挂载内联条，系统与应用原有自动填充行为照常，不另建填充服务。

1. 在 `EditorPolicy.kt` 增加独立的预览与内联许可判定。首版只允许可确认的普通文本、当前连接有效、无隐私信号的字段。文本密码、可见密码、网页密码、数字密码、`TYPE_NULL`、禁止个性化学习、已知隐私模式、字段或连接状态未知时均禁气泡与内联建议。收到更严格的状态立即撤下。此保守范围不改已有输入、学习或语音许可，敏感字段保留原直接输入。系统自行弹出的填充界面不由 IME 控制。
2. `onCreateInlineSuggestionsRequest(uiExtras)` 检查当前 `EditorInfo`、连接和许可。输入已开始时视图仍可能未测量，用实际可用区域和密度计算 `InlinePresentationSpec` 的最小、最大像素尺寸及数量上限。构造非空规格列表交给 [InlineSuggestionsRequest.Builder](https://developer.android.com/reference/android/view/inputmethod/InlineSuggestionsRequest.Builder)，用 `setMaxSuggestionCount` 限定数量。若无法确定空间或资格，返回 `null`。若目标服务需要标准样式协议，使用 AndroidX Autofill 的 `UiVersions` 样式构造器，先验证系统默认样式兼容性再决定是否增加该依赖。
3. `onInlineSuggestionsResponse` 先撤下上次响应。无配对请求、空响应、窗口不可用、字段变化或隐私复检失败就不接收并返回 `false`。有效响应按提供顺序为 `InlineSuggestion.inflate` 分配位置，尺寸遵守各自规格，主线程执行回调，接收渲染才返回 `true`。系统没有交给 IME 可随意比较的字段令牌，依赖框架的会话路由，并以本地编辑器代次、连接身份、当前视图和响应序号隔离异步回调。新请求、空响应、重启输入、结束视图、隐藏与销毁均使旧回调失效。迟到、失败或空视图直接丢弃，不能复用上个字段的内容。
4. 在原候选条相邻位置设独立横滚容器，仅在无活动组合、无语音或错误提示冲突且有足够空间时展示。L1 一旦有活动组合就撤下建议，原候选的点击与分页仍只走 `CandidateToken`。只挂载系统提供的 `InlineContentView`，将点击、确认和辅助功能交给系统，不能拆读、模拟点击、转成普通候选或自行 `commitText`。不采集界面内容，不记录、缓存到磁盘、学习、送 AI 或联网。服务未启用、拒绝、超时、无建议或膨胀异常均恢复原键盘，不等待填充结果再画候选。

### 实施文件与验收

- 改 `KeyboardView.kt`、`LingxiInputMethodService.kt`、`EditorPolicy.kt` 和版本化 XML，必要时将 API 30 控制逻辑单放 `InlineSuggestions.kt`。仅在标准样式需要时改 `build.gradle.kts`。`KeyboardLayout.kt`、`KeyboardGestures.kt`、`SettingsActivity.kt`、现有 JNI 和输入连接协议保持原行为。
- 扩展 `EditorPolicyTest.kt`、`KeyboardGesturesTest.kt`、`CandidateTokenTest.kt` 和 `SystemImeTest.kt`。验证 API 分支、失效配色、按下抬起只输入一次、多指取消、快速连按、焦点切换、屏幕边缘和字体放大。用本地测试填充服务模拟乱序返回、同一连接重启、先有后空、密码切换、失败和过迟回调，断言无旧视图、无错误提交、无建议数据进入引擎。核对两套 XML 除内联声明外等价。
- 实机至少覆盖 API 26、29、30、31 和当前目标 36。验证更换壁纸、深浅色、高对比、TalkBack 逐键与候选朗读、横竖屏、外接屏密度变化、手势导航边距和小屏。用合成数据验证服务开关、建议点击只填一次、普通输入与拼音切换、密码与隐私输入无预览或建议。分别在功能关闭、开启、连续收到响应时测第 1 节预算，另记建议返回时间，不计作 L1 可见。

接口依据：[动态配色](https://developer.android.com/develop/ui/views/theming/dynamic-colors)、[系统色资源](https://developer.android.com/reference/android/R.color)、[ViewOverlay](https://developer.android.com/reference/android/view/ViewOverlay)、[输入法与自动填充集成](https://developer.android.com/identity/autofill/ime-autofill)、[输入法生命周期及回调](https://developer.android.com/reference/android/inputmethodservice/InputMethodService)、[建议视图与尺寸](https://developer.android.com/reference/android/view/inputmethod/InlineSuggestion)、[样式协议](https://developer.android.com/reference/androidx/autofill/inline/UiVersions)、[字段标记](https://developer.android.com/reference/android/view/inputmethod/EditorInfo)。

## 4. Linux · fcitx5 候选与 nsh 的 GTK 设置

### 已核实的现状与差距

以下文件相对 `platform-only/linux/`。架构文档中 Linux 桌面运行器尚待验证的记录不能据此推定当前没有输入法插件，亦不能据插件可用推定设置窗口已实现。

| 位置 | 已核实的行为和缺口 |
| --- | --- |
| `fcitx5/src/engine.cpp:96–124,447–504,506–523,569–590` | `CandidateWord::select` 带绝对索引，`CommonCandidateList` 用 `windowStart + i` 建候选，标签和高亮用窗口内位置，`InputPanel` 及预编辑由框架更新。引擎帧失败保留原有效状态。 |
| `fcitx5/src/engine.h:46–60,74–78,123`、`fcitx5/src/engine.cpp:53,305–328` | `Config` 定义 `VoiceKey`、`VoiceHelper`、`AuxiliaryEnabled`、`AuxiliaryTrigger`、`AuxiliaryTable`。`getConfig()` 动态更新码表选项，`reloadConfig()` 读 `conf/lingxi.conf`，`setConfig()` 先合入内存再 `safeSaveAsIni` 并应用，当前没有检查保存结果。 |
| `fcitx5/data/lingxi-addon.conf.in:1–9`、`fcitx5/data/lingxi.conf:1–8`、`fcitx5/CMakeLists.txt:22–27,54–57`、`package-deb.sh:4–5,24–44` | 插件与输入法描述均已标记可配置。构建查找 Fcitx5Core 5.1，缺失时只构建单测。现有包以 Ubuntu 24.04 为最低构建基线，装插件、描述、词库命令和语音程序，尚无独立 GTK 设置入口。两个描述文件都不是用户配置文件。 |

### nsh 能力核查

**已核实，建议使用 nsh 0.12.0 的 Linux GTK 4 后端和独立进程。** 本机只读检查 `~/.cargo/registry/src/*/`，0.12.0 只有 `nsh-base`、`nsh-core`、`nsh-macros`，没有同版 Linux 后端缓存。不能以缓存缺项断言平台不支持。

- 本机 `nsh-platform-linux-0.11.0/src/lib.rs:1–9,76–89` 描述 GTK 4 视图、Pango 排版及宿主导出，`Cargo.toml:114–116` 启用 `v4_14`，`src/native.rs:84–86` 允许原生组件返回 `gtk::Widget`。`nsh-linux-app-0.11.0/src/lib.rs:14–47` 提供发布入口，`nsh-linux-host-0.11.0/Cargo.toml.orig:2–3,24–26` 是开发宿主。
- 另核对发布者提供的 [0.12.0 后端源码](https://docs.rs/crate/nsh-platform-linux/0.12.0/source/src/lib.rs)、[依赖清单](https://docs.rs/crate/nsh-platform-linux/0.12.0/source/Cargo.toml)和 [0.12.0 应用入口](https://docs.rs/nsh-linux-app/0.12.0/nsh_linux_app/)。同版确有 GTK 4、Pango、`gtk4` 的 `v4_14` 特性及 `run_rust(root)`。这足以选用 nsh 承载设置。没有证据证明已有灵犀配置桥、成品窗口或发行包，仍须实测，不混用两个版本的运行库。

### 建议的设置与配置流程

1. **版本与入口**。维持插件 Fcitx5Core 5.1 起和现有 Ubuntu 24.04 打包基线。新设置程序要求 GTK ≥ 4.14、nsh 0.12.0、可访问的会话总线和 fcitx5 配置接口。新增 `platform-only/linux/settings/`，用 `nsh-linux-app::run_rust` 启动独立设置窗口，在 nsh 中呈现语音和辅助码两组表单、保存、取消及错误状态。GTK/GLib 主循环处理界面，GIO 异步调用 D-Bus。窗口与插件不共享引擎或内存。旧 GTK、缺运行库或设置程序未安装时继续用 `fcitx5-configtool` 的现有可配置插件入口，不能让设置依赖阻止输入法加载。更老 fcitx5 不扩大支持范围。
2. **唯一事实源**。设置程序只访问会话总线 `org.fcitx.Fcitx5`、对象 `/controller`、接口 `org.fcitx.Fcitx.Controller1`，调用 `GetConfig("fcitx://config/addon/lingxi")` 获取当前值和类型说明。插件 `Config` 决定字段、默认值、快捷键列表、码表选择和约束，持久化仍由插件写 XDG 下的 `fcitx5/conf/lingxi.conf`。不直接写 INI，不另存一份 `config.json`，不把 `data/lingxi.conf` 当设置。接口缺失或描述无法理解就显示原因并保留原工具入口。
3. **读取与编辑**。按配置说明还原嵌套 `RawConfig` 值，保留快捷键顺序、空路径、未知项和当前缺失的码表。复用插件的辅助码触发键和表可用性规则。界面只预检，未知类型只读。打开、重新聚焦及保存前重新读取。未修改时刷新，有本地修改且同字段已外改时提示重新载入，禁止静默覆盖。取消只丢弃本地副本。
4. **写入与失败**。以最新值合并本次修改，用 `SetConfig(uri, variant)` 提交，按 fcitx5 的值树编码，禁止自行拼文本。`SetConfig` 无保存结果返回值，单靠当前实现的内存回读不能证明落盘。建议在 `Engine::setConfig` 用临时配置装入及校验修改，`safeSaveAsIni` 成功后才发布到 `config_` 并调用已有 `applyAuxiliary()`，失败保留旧值。不修改按键逻辑。设置端回读核对预期，超时、断线或不一致显示未确认并允许重读，不能盲目重复提交。并发写入没有原子版本保证，实测以重读和重启后一致为准。码表不可用需区分配置已保存和功能可用。
5. **交付与隔离**。新增 `settings/Cargo.toml`、`settings/src/main.rs`、`settings/src/config.rs` 和桌面入口文件，在 `package-deb.sh` 增加独立可选设置包及自己的动态依赖检测，依赖匹配版本的插件。插件包不反向依赖 GTK 或 nsh。沿用两个 `Configurable=True` 描述和原工具，不强制改系统配置工具。新进程不得读取输入上下文、候选、密码、语音内容或学习数据。`fcitx5/src/engine.cpp` 仅加固配置保存，`engine.h` 继续定义唯一字段结构，`fcitx5/CMakeLists.txt` 只按测试需要接入配置测试。
6. **候选与无障碍**。不创建 GTK 候选窗，不改变预编辑、数字选择、鼠标点击、翻页、空列表提示和上屏路径。候选位置、逐屏缩放、高对比、主题及辅助技术由 fcitx5 前端和桌面环境决定。设置窗口使用 GTK 逻辑尺寸、系统主题、明确的标签和键盘焦点顺序，错误可被辅助技术读取。若某前端缺少朗读或缩放能力，记录前端、版本与限制，不声称由设置页修复。

### 验收

- 自动化扩展 `fcitx5/test/unit_tests.cpp` 与 `fcitx5/test/e2e/run.sh`，复用后者第 274、466 行的隔离配置路径。覆盖五字段往返、未知项、空快捷键、非法触发键、码表增删、不可写目录、断线和并发修改。用隔离会话总线核对 `GetConfig` 描述、保存后磁盘内容、原工具回读、重启后状态及实际辅助码行为。验证设置关闭、崩溃、卸载和 GTK 缺失时插件仍可加载和选词。
- Ubuntu 24.04 和 Debian 13 实机分别覆盖 Wayland、X11、混合缩放跨屏、明暗/高对比、键盘导航与 Orca。用两套设置入口交替修改，检查错误反馈、取消、无效配置、重复保存。用原前端核验候选点击、高亮、翻页和敏感字段行为。分别在不启动设置、设置打开、保存配置时测第 1 节两项预算，区分插件耗时和实际显示耗时。

接口依据：[fcitx5 控制器与配置路由（5.1.7）](https://github.com/fcitx/fcitx5/blob/5.1.7/src/modules/dbus/dbusmodule.cpp#L314-L421)、[配置保存返回值](https://github.com/fcitx/fcitx5/blob/5.1.7/src/lib/fcitx-config/iniparser.h#L26-L35)、[候选接口](https://github.com/fcitx/fcitx5/blob/5.1.7/src/lib/fcitx/candidatelist.h)、[GTK 无障碍](https://docs.gtk.org/gtk4/section-accessibility.html)、[GIO 异步调用](https://docs.gtk.org/gio/method.DBusProxy.call.html)。所引 5.1.7 接口要在目标发行版实际安装的 5.1.x 上复核。

## 5. 分阶段交付与回退

每阶段单独提交，先验证上一阶段仍可用。改变可见路径的阶段都执行第 1 节预算和本平台回归。阶段编号只表示实施先后，不引入用户开关或新配置格式。

| 阶段 | 独立交付与通过条件 | 回退 |
| --- | --- | --- |
| W1 | 采齐对照图和尺寸，记录现有 GDI 基线。在同样的无激活窗口上实测 22000 与 22621 的外观能力和目标成本，给出透明可用性结论 | 移除试验程序，正式版本仍为 GDI |
| W2 | 接入 DirectWrite 度量和选定目标。验证文字、分页、点击、可访问名称、跨屏、失败注入及首帧 | 撤回新后端，恢复整套 GDI 量绘 |
| W3 | 按量测值调外观，加入系统配色、圆角和通过 W1 的材质，复核 12 格及高对比 | 先去除材质回实底，必要时撤回外观改动保留 W2 |
| A1 | 动态色与旧版本回退，验证主题和密度变化 | 恢复原明暗色 |
| A2 | 按键气泡及隐私门禁，验证取消、特殊手势和单次提交 | 移除覆盖层及观察逻辑 |
| A3 | 声明内联填充并接入生命周期，验证系统点击、密码、乱序、空响应及 API 26–29 | 一并撤回版本化声明和回调，保留 A1、A2 |
| Linux 1 | 验证目标机 nsh/GTK 和配置接口，补插件保存失败测试，原工具与重启结果一致 | 回退配置保存改动，保留原工具和原配置文件 |
| Linux 2 | 上线独立设置程序与可选包，验证两入口一致、卸载后可输入、无新插件依赖 | 仅卸载设置包和桌面入口，保留 fcitx5 与用户配置 |

## 6. 待测与决策

**待测**：微软拼音 12 格对照及所有外观量值，无激活弹窗的真实圆角、阴影、材质、设备恢复和多宿主资源成本，Android 厂商配色、系统建议样式兼容与隐私切换，Linux 目标发行版的 nsh 启动、配置读写、显示前端和无障碍表现，以及三端冷、热态两项 P95。未完成这些验证前不宣称达到视觉或性能目标。

**需要用户决定的问题：没有。** 外观以对照截图校准，系统能力按实测选择既定退路。
