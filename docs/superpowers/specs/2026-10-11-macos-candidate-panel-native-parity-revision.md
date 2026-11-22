# macOS 候选窗完全复刻原生的定向修订

- 日期：2026-10-11 修订。
- 状态：本次交付为用户要求的书面契约；**不代表产品已实施、原生关卡 B 已全部冻结或像素验收已通过**。实施分期见 §9；实施计划、安装、人工原生 checkpoint 与合 main 仍按既有授权关卡办理。
- 源码核验基线：`7a50e61360f13f8c2368b3d74aa97dab1c33606f`。
- 文档工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`。
- 本次只创建本文，不修改 Swift、Rust、FFI、旧 spec、截图或安装包。

> 后续实现说明：本文中「高亮行始终置顶」是当时的交互约定，不再作为 macOS 横排展开导航或 Windows/Linux 的移植要求。现行行为与验收见[桌面候选框：行导航、刷新与验收](../../architecture/desktop-candidate-navigation.md)。

## 1. 目标、覆盖关系与边界

目标是**完全复刻 macOS 系统「简体拼音」候选窗**，不是保留现有小字号列表再调整几个色值。默认外观包含原生单行胶囊、展开顶部词条行及网格、分隔线和底栏；默认候选窗不显示拼音，拼音继续由客户端内联 marked text 显示。字号、编号、间距、颜色、材质、选中态、位置、鼠标/AX 与快捷键都属于验收面，不能以“肉眼差不多”替代证据。

| 既有规格 | 本文定向修订 | 继续有效 |
|---|---|---|
| `docs/superpowers/specs/2026-10-07-macos-native-ui-parity-design.md` §1.1、§8、§10.4 | §3–§4 增加本次实际截图证据；§5 纳入最小偏好窗口，不再以“完整设置窗口排除”排除这一必要入口 | 完整 native 矩阵、缺失证据先冻结、隐私和唯一文档提交管线；两张图不等于 B 全通过 |
| `docs/superpowers/specs/2026-10-07-macos-candidate-navigation-repair-design.md` §5–§7 | 原生样式替代固定五个 greedy 行的视觉假设；编号作为行内快捷槽而非全表排名，保留稳定测绘不变量；§6 替代方括号边界透传规则 | 已有 query_slice/set_view、45 项传输容量、绝对候选身份、generation/activation/revision、过期拒绝和候选顺序 |
| `docs/superpowers/specs/2026-10-07-macos-track-a-candidate-panel-design.md` 的固定宽度/面板回显/收展旧规则 | 本文的默认无拼音、原生默认宽度观测、收展绘制与方括号消费规则优先 | 配置旧 key 的兼容、纯值布局、非激活面板 |

本文不改 Rust 或 FFI 的类型、ABI、事件数值、候选算法、排序、学习与持久化。只允许后续 Swift 主题、几何、展示/导航接缝、输入路由与最小偏好入口改动；不引第三方 UI 库、不联网、不接 AI/语音/iOS。发现现有 ABI 不足以安全表达目标，停止该分期并提出独立规格裁决，不能在本任务偷改 ABI。

## 2. 证据登记与可信度

### 2.1 实际读取的三张图

已用图像读取工具逐张查看像素内容，并用 Pillow 读取原始尺寸、ICC、alpha、边界与采样像素；下表不是根据文件名想象的结果。截图不复制到仓库，不把未知许可候选内容抄作自动测试词库。

| ID | 原始文件 | 尺寸（pixel）/ SHA-256 | 用途与限制 |
|---|---|---|---|
| N1 | `/Users/zouguojun/Desktop/CleanShot 2026-10-11 at 4.59.59 PM@2x.png` | 954×388；`99690350087bc6ced3ec5a7b4beec1608e20e81e0983b0da27a9bb622859bae4` | 原生收起，7 个带编号候选；右侧分隔线和向下 chevron；拼音在文档内联，不在候选窗 |
| N2 | `/Users/zouguojun/Desktop/CleanShot 2026-10-11 at 5.00.10 PM@2x.png` | 926×558；`0e62d40710cb8597e40e42481f932fffec402481f189d861af5f6f14fccbaaa4` | 原生展开；顶部 5 个带编号项，下方 4×6 网格无可见编号；底栏 5 个类别 |
| L1 | `/tmp/lxprobe/hall.png` | 800×1000；`8851b965b5d14fcd56c259acbce531829765a3f0e9d1f1605c15928660e77059` | 当前灵犀拼图：顶部单行及两组多行列表，面板左侧/部分顶部被裁切；小字号、淡色小高亮、拼音回显和多行重复编号可见。非与 N1/N2 同组成、同尺度的受控配对 |

N1/N2 内嵌 ICC 描述为 `Display`（4076 bytes），PNG 为 RGBA，文件 alpha 通道全为 255；L1 为 RGB、无 ICC。**截图已合成后的 alpha=255 不证明窗口材质不透明。** 不能从截图反推出 NSColor alpha 或系统模糊参数。

### 2.2 事实、推断和需求不得混写

- **高置信（图）**：是否显示拼音、项数、编号有无句点、蓝底白字胶囊、右侧下拉区、网格/底栏存在、分隔线所在像素行、图像尺寸与样本 RGB。
- **中置信（测）**：抗锯齿边界附近的外框尺寸、圆角拟合、选中胶囊范围、字形墨迹和列间距。本文用“约”及测量区间，不把一张合成图的读数当系统内部常量。
- **源码事实（码）**：§7 的当前 Swift 实现；不能据此证明已安装构建与该提交一致。
- **需求（约）**：默认不回显拼音、偏好入口、中文输入源方括号优先截获等是本次明确契约，不冒称两张静态图已证明按键行为。
- **unknown**：原生 OS/build、显示器和实际 backingScaleFactor 的运行记录、系统文字大小/强调色设置、原生字体 PostScript 名/字重/字号、基线度量、窗口 alpha/模糊/阴影参数、鼠标收展机制、动画/时长、深色/辅助功能/竖排外观、全部底栏动作。N1/N2 的文件名及用户给定 @2x 是本次单位换算依据，不代替后续设备采集记录。

L1 的 backing scale、缩放/拼图处理方式、安装 bundle commit、输入词库与捕获时间均为 unknown。不能把其约 402px 的可见右缘跨度直接除二写成面板 logical width，不能据 L1 给出相对原生字号的精确倍率。

## 3. @2x 像素观测与样式合同

坐标均为截图左上原点、x 向右/y 向下。矩形采用 `[x0,x1)×[y0,y1)`；边界抗锯齿/阴影不算面板内容尺寸。@2x 下 `point = pixel / 2`；Swift 用 logical point，栅格边界按当前屏幕 scale 对齐。不得把 796px 设为 796pt，也不得对 @1x 截图照套二倍值。

### 3.1 几何观测表

| 项目 | @2x pixel 观测 | logical point（@2x） | 置信度/实现要求 |
|---|---|---|---|
| N1 外框（不含阴影） | 左右边界约 x=49/844，上下约 y=181/238；约 796×58，边界读数 ±1px | 约 398×29 | 中；同样内容与环境应落入观测边界区间；不是所有输入长度恒宽的证明 |
| N2 外框（不含阴影） | 左右约 x=51/846，上下约 y=159/524；约 796×366，±1px | 约 398×183 | 中；该样例展开与收起同宽，不采用当前 420pt 自动称原生 |
| 外框圆角 | 目视与曲线跨度约 28–30px；收起接近半高度胶囊，展开四角仍明显圆 | 约 14–15 | 中；精确 radius=unknown，实施前对去阴影轮廓拟合；不能沿用 8pt 作为已测原生值 |
| N1 选中胶囊色块 | 蓝色阈值掩膜的闭区间 bbox `(54,186)…(157,233)`，104×48 | 色块 52×24 | 高（指定掩膜）/中（真实矢量边界）；左右 padding、圆端不得裁切编号与正文 |
| N2 选中胶囊色块 | 同掩膜 bbox `(56,164)…(169,211)`，114×48 | 色块 57×24 | 同上；不能从不同状态强制推导相同 width，宽度随真实布局测量 |
| 胶囊外框上留白 | N1/N2 色块顶部相对外框均约 5px | 约 2.5 | 中；选中不能改变行高/候选文本基线 |
| 展开行分隔线 | y=216、272、328、384、440；相邻差 56px | 行步长 28 | 高；顶部一行与后续四行对齐这些水平分隔，不画垂直网格线 |
| 网格列步长 | 下方单字墨迹左侧约 x=84、206、328、450、572、694；约 122px | 约 61 | 中；6 列，几何同源；字形左缘不等于 cell 起点/padding |
| 候选区与底栏 | y=440 后有留白，另有 y=448 的细水平分隔；外框底边约 524 | 额外分隔距上条约 4；底栏区约 38 | 高（像素行）/中（区域划分）；不能遗漏两条线或把底栏计成第六候选行 |
| 底栏组 | 约 `[148,750)×[461,511)`，宽约 602、高约 50；居中 | 约 301×25 | 中；圆角分段背景，首类别有独立较深选中块，4 个竖分隔 |
| N1 右下拉区 | x≈789 的竖分隔，约 y=190…230；右边界≈844；灰色向下 chevron 居中 | 区域宽约 27.5；分隔高约 20 | 中；必须预留独立命中/AX 区，不用候选文本占满右端 |
| 字形墨迹 | N2 下方三处深色阈值 bbox 高 26、28、29px | 墨迹高约 13–14.5 | 高（阈值 bbox）；**不是字体 pointSize**，正文 fontSize=unknown |

蓝色掩膜在各候选窗 ROI 内用源编码 RGB 条件 `B>225 && 65<G<170 && R<85`，bbox 包含的像素宽高为 `max-min+1`；不能把该阈值作为最终视觉容差。深色墨迹用 `max(R,G,B)<90`，例如 N2 三个 bbox 为 `(86,230)…(112,255)`、`(208,229)…(234,256)`、`(696,228)…(723,256)`；只用于确认可见字形范围，不反推字体文件。

### 3.2 颜色、材质、字体与编号

必须先按 ICC 转换到统一 sRGB 再比较；无 ICC 的 L1 只作结构差异证据，不作精确颜色基线。下列是**合成后采样目标**，不是可直接推断的绘制源色/alpha：

| 角色 | 样本（源编码 RGB） | ICC→sRGB 后 | 事实与 unknown |
|---|---|---|---|
| 平坦背景 | N1 `(500,185)`、N2 `(800,190)`：240/240/240 | `#F0F0F0` | 左缘在壁纸上有不同色，不能推断全窗纯色不透明；材质/alpha=unknown |
| 蓝色胶囊内部 | N1 `(130,228)`：52/120/246 | `#007AFF` | 不得把源编码 `#3478F6` 当 sRGB；系统强调色是否固定=unknown |
| 正文深色墨迹常见值 | 原图 ROI 中 37/37/37 | 中性深灰，约 `#252525` | 抗锯齿边缘不作为源色；真实 textColor/alpha=unknown |
| 选中文字/编号 | 白色可见 | 白色角色 | 字体细节和真实 alpha=unknown；当前灰字叠淡蓝不得保留 |
| 水平/竖分隔 | N2 `(450,216)`、N1 `(789,210)`：228/228/228 | `#E4E4E4` | 细线中心样本；真实线宽/alpha=unknown，至少测像素覆盖 |
| chevron | N1 `(818,210)`：182/182/182 | `#B6B6B6` | 符号精确路径/描边=unknown，不猜私有系统资源名 |
| 底栏背景 | N2 `(450,462)`：226/226/226 | `#E2E2E2` | 选中块更深；其精确色、disabled alpha 与交互状态=unknown |
| 阴影/边框 | 灰色轮廓、下方软阴影均可见 | unknown | 不能从一张图唯一分解 borderColor、blurRadius、offset、opacity；需多背景采集 |

字体必须分角色测量：候选正文、编号、拼音可选行、底栏、符号。原生正文比编号显著大；N1/N2 编号是小号 **1…n、不带句点**，选中编号为白色，其余灰色。编号字号、正文字号、字重、fallback font、ascent/descent/leading、实际 baseline 均为 **unknown**。后续用同人工文本、同屏幕比较 CoreText 实测 glyph/advance/baseline，冻结角色字体表后实施，不从字形墨迹高度猜“14pt/16pt”。

`StableNumberMetrics` 继续保证测量/绘制同一列宽、合法有限度量和 scale 舍入；应增加角色字体/无句点模式测量，移除产品路径不再绘制的句点宽度。编号与正文不再强制共用一个 NSFont。仍只有行内快捷槽 1…9，不显示绝对排名；绝对 UInt32 index 仅作候选身份，不能随着视觉标签变化更改选择结果。

## 4. 展示、布局与交互合同

### 4.1 默认原生模式

1. 候选窗默认**没有拼音回显行，也不回显 committed 段**。禁止只隐藏文本却保留旧 `contentTop`/高度的空行；测量、绘制、hit、AX 同时移除该行。
2. 内联 preedit 不受此开关影响，仍由唯一 IMK marked-text 管线显示；候选导航、偏好切换不得重复 insertText/setMarkedText。
3. 收起样例应为约 398×29pt 的圆端单行，编号小灰字、正文较大、选中蓝底白字胶囊，右侧独立灰色下拉区。内容宽度、选中 padding 和下拉预留宽度进入同一测量输入，不以绘制时遮住最后一项补救。
4. 398pt 是上述样例观测，不证明原生窗口始终固定宽度。短候选数、长词、边缘避让时原生宽度策略=unknown，补采后冻结；现有显式宽度配置仍可作非默认自定义，不能拿自定义结果验收默认原生模式。
5. 下拉控件点击切换 Swift 展示状态，不提交候选、不抢焦点；mouse/AX 共用一次布局的 control frame。点击/hover/滚轮具体 native 行为未由静态图证明，须在关卡 B 补采后校准，不把猜测写成通过。

### 4.2 展开不是当前五行小号列表

N2 可见结构为：**顶部变宽词条行（5 项）＋下方 4 行×6 列网格（24 项）＋底栏**。N1 同内容收起可见 7 项；展开后顶部只见前 5 项，后续单字进入网格。这支持该样例连续重排展示，不支持“每个原生输入永远固定 5 项/29 项”。不能生成、排序或插入 Swift 候选以凑截图。

- 采用分区布局：顶部变宽候选带编号/选中胶囊，下方等列网格，细水平分隔，底部居中分类组；不在下方每个 cell 常驻绘制 `1.`…`8.`，不把下方网格套为现有相同 numberedRows 的五个 greedy 行。
- 下方单字固定等列对齐、行步长约 28pt；多字/不足一行/末尾/超宽的 native 列跨度与截断策略=unknown，必须补采。不把单字样例的 6 列硬套全部输入。
- 布局模式改变须推进 layoutRevision，旧 RowChain/visible payload 失效并用新模式建立前向行边界；保持当前 highlight 的候选身份及其可见性。不能复用收起 7 项的行链来选择展开 5＋6 项的错误槽。
- candidate 顺序不变、不重复、不遗漏；viewport 最多 45 项，样例 29 项在现有容量内。需要更多内容用现有 query_slice/set_view；不得扩充 ABI 或另建提交旁路。
- 编号与数字选择关联当前可选择行。初始展开的非活跃网格不画常驻编号；移动到网格后编号出现方式、按数字如何定位的 native 结果=unknown，实施前逐行实测冻结。测量未知时不能靠截图猜测“数字永远选顶行”或任意改变已批准的 active-row 选择语义。mouse/AX 仍以每格绝对身份选词。
- 下拉在 N2 顶部右侧未见 N1 样式 chevron；这是图像事实，不证明 expanded 收起入口或鼠标行为。布局/AX 不能用不可见按钮挡住真实候选；需补采明确收起入口。

底栏可读类别为「词频」「部首」「笔画」「表情」「拆字」，首类别有选中背景，其余灰色，不能据灰色推断全都 disabled。完全复刻包含外观与真实可用状态：逐项补采功能、选择状态与键鼠/AX 结果；目前真实行为全部 unknown。只用既有数据/接口能诚实支持的动作；不足时按 §1 停止对应完整验收，提出独立数据/行为裁决。**不以能点击但无效果的空壳冒充完成，也不因 Rust/FFI 禁改就删掉底栏目标。**

### 4.3 定位、焦点、统一几何

继续使用非激活 NSPanel，绘制/点击/AX/数字槽来自同一次最终布局，绑定 activation、generation、candidateRevision、layoutRevision 和 handleIdentity。选中胶囊、下拉、网格、底栏分配独立且不重叠命中区域。控件操作不进入候选选择 payload。

`CandidateGeometry.placement` 的下方优先/上方回退/屏幕 clamp 保留；当前 `gap: 2` 是源码常量，不是原生观测。caret gap、原生锚点偏移=unknown：文档窗口位置/截图裁切不同，不能由 N1/N2 的绝对 x/y 直接反推。多屏 scale 更换需失效测量与行链；不新增 Rust 时钟/线程，不抢客户端焦点。

## 5. 拼音显示配置与最小偏好窗口

### 5.1 新增 UserDefaults 契约（拟实施，不是假称已有）

- key：`com.lingxi.inputmethod.showPinyinInCandidatePanel`；类型：严格 Bool；缺失或类型非法时为 **false**。读取不写回默认值，不将任意 NSNumber/string 当合法 Bool。
- false：仅移除面板拼音回显及占用高度，内联 marked text 保持原样。
- true：面板增加一个独立拼音辅助行，采用当前帧 Pending/Raw 对应的展示文本；不显示 committed 文本，不读客户端文档、不重建第二组成状态机。此模式是 Lingxi 自定义，**不参与默认原生像素 PASS**，但也须测量/绘制/命中/AX 同源。
- 安全输入策略优先于偏好，任何取值都不能重新显示被安全策略隐藏的组成或候选；非敏感缺词库提示不受该开关误伤。
- 扩展 `CandidateLayoutPreferences` 为纯值偏好快照；初始化和新组合开始读取，draw/layout 不读全局 UserDefaults。现有 orientation/width key 保持：`com.lingxi.inputmethod.candidateOrientation`、`com.lingxi.inputmethod.candidateHorizontalWidth`。
- 原生模式缺失宽度的默认值与显式自定义值分开；后续仅在 §3/§4 宽度策略冻结后调整默认。不能重置用户已存的 280…800pt 显式值，也不能把当前 420pt 无条件迁移为“用户自定义”后让新默认永远不可达。
- 窗口保存后向正在运行的控制器广播纯值变更；无活动组成立即采用，有活动组成登记 pending，到下一新组合边界采用（防布局/数字槽中途突变）。登记状态在窗口说明中可见；重新激活/重启后持久值一致。安全策略立即生效，不等偏好边界。

### 5.2 输入法菜单入口与最小窗口

在 Lingxi 输入法菜单提供「偏好设置…」，通过公开 IMK/AppKit 入口打开 Swift 原生偏好窗口；不是候选下拉按钮的同义动作。窗口允许成为 key，候选面板仍不成为 key。

最小合同：

1. 同进程单例窗口，重复选择菜单只前置现有窗口，不生成多个副本；关闭可重新打开，输入源停用/切 client 不使旧回调写文档。
2. 标题「灵犀偏好设置」；唯一必须提供的控件是复选框「在候选窗显示拼音」，默认未勾选；说明「内联拼音仍显示；当前输入结束后生效」。不趁机实现完整设置系统、云端帐号或词库管理。
3. 用户切换复选框即写入以上持久 key；显示写入后的值，失败不得假装保存；无需重装/重启输入法。读取和保存使用同一运行 bundle 的 `.standard` 域（如有独立偏好进程须先单独冻结共享域，不任意换 suite）。
4. 复选框可键盘/VoiceOver 操作，提供中文 AX 名、开关值和说明；关闭/打开窗口、取消焦点不会写客户端文本或隐式提交组成。
5. 打开偏好窗口必须使旧候选 click/AX 失效；若因此触发原有 IMK deactivate，沿用保守收尾，不额外重复提交/恢复文本。关闭后只恢复合法当前会话的展示，不重放旧帧。

当前核验的 Sources 中未见此菜单/偏好窗口实现；上述名称、key 与行为是本次新增最小合同，不是“原生窗口样式”的截图观测。

## 6. 中文输入源下 `[` / `]` 的 keyCode 优先截获

### 6.1 优先级与消费边界

在活跃 Lingxi 中文输入源、有效当前会话、非安全受限显示状态且**有候选**时，在普通字符/中文标点转换之前按物理 keyCode 识别：左方括号 **33**、右方括号 **30**（已存在的 ANSI virtual keyCode）。`characters`/`charactersIgnoringModifiers` 即使是 `【`/`】`、ASCII 或 nil，也不改变这个匹配。不能先把字符变成中文标点再丢失面板动作。

Cmd/Ctrl/Option/Fn 等真实组合快捷键交还系统/应用；Shift 产生 `{`/`}` 不纳入本修订，保持透传；CapsLock 输入模式保持既有中英分流，不能自创切源行为。JIS/ISO/其他布局的实际 keyCode 映射=unknown，另列设备测试，不将 ANSI 常量说成所有键盘布局已验证。

| 候选/展示状态（无上述真实修饰） | `[` | `]` | 是否输出字面字符 |
|---|---|---|---|
| 有候选，横排收起 | 消费、保持收起（边界 no-op） | 消费、展开当前合法视口 | 否 |
| 有候选，横排展开 | 沿用当前上行导航；首行再按则收起 | 沿用当前下一实际行导航；真末行 no-op | 否 |
| 有候选，竖排 | 消费、展示 no-op（不在本修订新增竖排导航） | 同左 | 否 |
| 有候选，几何过期/构造失败 | 消费、拒绝旧布局，必要时仅候选安全刷新 | 同左 | 否；不能错误回退成标点 |
| 无候选（包括有 Raw 组成但无可选项） | 不触发面板动作，进入既有普通中文标点路径 | 同左 | 中文全角标点模式应恰一次输出 `【`/`】`；不能吞键 |
| 非中文模式/非活跃源/系统组合键 | 既有系统/应用路径 | 同左 | 不强制中文化 |

“有候选”依据当前会话的已接受候选帧/候选 revision，不等于 `session.hasComposition`，也不只靠面板 isVisible。几何暂时失效时仍可保留候选存在事实，但切 client、hide/会话结束必须清除。候选不存在不得靠一次旧面板显示吞键。

本表承接现有 expanded `[`/`]` 上下行/首行收起实现，仅补上可靠截获及边界消费；这些按键语义是 Lingxi 的明确修订，**不是从静态原生图推导的按键实测结论**。普通 `=`/`-`、数字/Space 选择与 generation 检查继续走已有契约。

### 6.2 Swift 接线约束

`KeyEventNormalizer` 当前已经先看 bracket keyCode；缺口包括判据仅 `hasComposition`、下游状态不变/竖排返回 false，以及真实输入源到事件的证据不足。应引入纯值 `hasCandidates` 输入/路由状态，不用在 draw 或正常按键中额外查询词库猜状态。`InputController.handlePanelDirective` 必须把“动作没移动”与“键未接管”分开，边界/stale 也消费。

有候选的面板动作不得调用 Rust `process` 发送 Char/标点或产生 commit；需要导航仅用现有 query/set_view 与最终 display gate。无候选时中文标点转换由现有宿主普通文本路径完成，不能新建候选点击以外的提交旁路，也不能既返回 false 又手工 insertText 造成双写。真实 IMK 是否将 `【`/`】` 交给客户端、空态 ASCII 是否已有全角转换尚为 unknown；该分支必须先用真实输入源测试确定所有权，若没有现成路径则在 Swift 的既有唯一文档写入入口补最小标点路由，Rust/FFI 保持不变。

## 7. 当前差异矩阵与代码落点

以下是**此提交源码与已查看 L1 的差异**，不是运行根因定案。行号对应上述基线附近的具体方法，后续代码移动以符号定位为准。

| 目标/差异 | 当前事实 | 修改落点（后续 Swift 范围） |
|---|---|---|
| 默认无拼音/无空行 | `CandidateListView.preeditText` 取 `snapshot?.panelEchoText`；draw/measuredSize/contentTop 都加入该行；L1 可见回显 | `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` 的 `preeditText`、`contentTop`、`measuredSize()`、`draw(_:)`；`apple/macos/Sources/CandidatePanelController/CandidateLayout.swift` 偏好 |
| 原生较大正文、小编号 | 当前正文/编号共用 `theme.font`；`NSFont.systemFont(ofSize: NSFont.systemFontSize)`，字号未冻结；L1 字形明显紧凑 | `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift` 角色字体；`apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift` 测量；`apple/macos/Sources/InputController/InputController.swift` 测宽快照 |
| 无句点编号 | 当前 `CandidatePanelLayout.numberLabel(forAbsolute:)` 生成 `"\(slot + 1)."`；metrics 测 ASCII 数字及 `.`；当前源码已是行内标签，不再是绝对 rank | `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` 标签/活跃行；`apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift` 真实绘制字符度量；不把历史 spec rank 说明当现状 |
| 蓝底白字圆端选中 | 当前 highlight=accent alpha 0.25/0.35，圆角 4pt，编号仍 annotationColor、正文仍 textColor；L1 为淡蓝短矩形 | `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` 选中绘制与 cell hit；`apple/macos/Sources/CandidatePanelController/CandidateTheme.swift` 选中正文/编号角色 |
| 外框/行高/宽度 | 当前外框 radius=8pt，insets=6/8/6/8pt，itemSpacing=2pt，横 spacing=16pt；默认420pt、范围280…800；L1 是小圆角列表 | `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`；`apple/macos/Sources/CandidatePanelController/CandidateLayout.swift`；`apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`。这些源码常量不能当原生数值 |
| 右侧下拉区 | 当前 `draw(_:)` 只画候选，没有 chevron/分隔/独立 AX 控件 | `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` 与 `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` 控件几何、预留宽度、hit/AX |
| 展开顶部＋网格＋底栏 | 当前 expandedRows=5，所有横排行用同 greedy/行内编号；无分隔和底栏；L1 多行都编号 | `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift`、`apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`、`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`；`apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift` 行链模式接缝 |
| 默认/自定义快照 | 当前仅方向/宽度两 key；组合开始读取、绘制不读 defaults 的机制可复用 | `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift` 新 Bool 与兼容；`apple/macos/Sources/InputController/InputController.swift` 菜单接线；最小偏好窗口新 Swift 文件路径由计划冻结 |
| bracket 消费 | normalizer keyCode 已存在；InputController 当前仅传 hasComposition；directive routing 竖排恒 false，横排仅状态变化消费；expanded 分支另有上下行逻辑 | `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`；`apple/macos/Sources/InputController/InputController.swift`；`apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` 的 `CandidatePanelDirectiveRouting.consumes` |
| 定位/材质/阴影 | 当前 gap=2pt，fill=windowBackgroundColor，panel.hasShadow=true；未匹配原生材质/定位参数 | `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`、`apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`、`apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`；需补采，不能猜 alpha/blur |

新样式不能只改绘制常量：测宽输入、viewport、导航行链、命中、AX、数字槽都要消费同一角色字体与模式几何，布局改变需正确失效。`StableNumberMetrics.make(total:...)` 的全表公式仍可用于其他既有调用，但产品行内 1…9 入口不得随 total/batch 改宽；删除无用路径前先核验 caller，避免把旧注释误判为执行路径。

## 8. 可复现像素验收算法与测试矩阵

### 8.1 图像算法

1. **采集身份**：同 OS/build、输入源设置、强调色、字体设置、辅助功能、屏幕 scale/颜色配置、client/caret、人工组成与候选负载；记录原生与 Lingxi 安装 commit/bundle 身份。不得拿不同输入的 L1 与 N1/N2 直接算整体 MAE 后宣称通过。
2. **状态对齐**：分别采收起/展开及非首项选中；至少重复采集，原生自身两次间差作为噪声基线。次数与时间间隔在实施前采集计划冻结；当前重复分布=unknown。动态效果另采序列，不能用静态图验收时长。
3. **色彩归一**：依据 ICC 转 sRGB，再转线性 sRGB 算亮度误差；ΔE 使用固定转换的 Lab/ΔE00。保留原图 hash、profile 与转换工具版本。无 profile 不擅自套原生 Display profile。
4. **裁切及配准**：分别标出外框不含阴影 ROI、额外阴影 ROI、正文/编号/胶囊/控件/网格/底栏 mask。只允许用外框锚点作**整数像素平移**；不 resize、不旋转、不局部 warping、不按 glyph 逐字对齐。尺寸差单列失败，不能靠重采样抹平。
5. **结构先验**：默认无拼音、项数/顺序、编号无句点、选中身份、top/grid/footer 分区、控件存在，按离散值完全一致；几何报告外框/圆角拟合/胶囊 bbox/行列步长/基线偏移/线条覆盖/命中和 AX frame。一项缺失不能以低全图平均误差掩盖。
6. **像素差**：对每角色 mask 报 `MAE = sum(|linearRGB_native-linearRGB_lingxi|)/(3*N)`，同时报 ΔE00 的 p50/p95/max、超阈值像素比例；边界报告对称轮廓距离 p95/max 与覆盖 IoU。阴影单独报告，不排除难对齐的阴影或文字。抗锯齿边界单独统计但不任意忽略。
7. **叠加与报告**：保存 50% 半透明叠加、绝对差热图、mask/轮廓图及逐区域数值；人工复核不得只看压缩缩略图。自动固定件使用原创/宽松许可内容，不复制来源不明/GPL 词库内容；两张外部截图只作本地证据引用，公开前另审许可和隐私。
8. **判定**：本文几何读数的 ±1px 是读数不确定性，**不是事后放宽的产品误差预算**。测得轮廓应与该区间一致；最终 pixel/ΔE/IoU/font/动效容差目前为 **unknown**，须由同状态原生重复采集及用户审阅冻结后才可给完整 PASS。禁止以 after 结果反向定义预算；unknown 项、缺设备或无法提供相同候选负载的真实 E2E 一律 pending/ship-blocked，不伪造“完全复刻已通过”。

### 8.2 必须执行的矩阵（本次文档提交未执行）

| 层 | 状态/输入 | 断言 |
|---|---|---|
| 纯值布局 | @1x/@2x、收起/展开、单项/短词/长词/emoji/超宽/少于完整行/末尾、非首项高亮 | 顺序和绝对身份保持；无重复/遗漏/NaN；下拉/底栏预留；≤45；highlight 可见；布局/数字/mouse/AX 同源 |
| 字体/编号 | 1…9、正文中英/增补字符、字体缺 glyph、scale 变化 | 角色字体表一致；无句点；W 覆盖真实标签；fallback 安全；字体/模式变更清旧 RowChain；total 不影响行内列 |
| 像素 | N1/N2 同人工样例与相同候选负载；浅/深、强调色、增加对比度、减少透明度、减少动态效果 | 逐角色误差/轮廓/配准报告；默认无拼音；没有原生深色图时不标通过 |
| 拼音偏好 | key 缺失/非法/false/true、重启、组合中切换、下一组合、横竖/收展 | 默认 false；无残留空行；true 只辅助展示 Pending/Raw；内联不变；组合边界采用；安全策略覆盖 |
| 菜单/窗口 | 中文源菜单、反复打开、关闭重开、键盘/VoiceOver、切 client/停用 | 单例、持久值与复选一致；旧选择失效；不重复 commit，不使候选面板抢焦点 |
| bracket 单测 | keyCode33/30 × ASCII/`【`/`】`/nil × 有候选/无候选/Raw无候选 × 横竖/收展/首末/旧几何 × 修饰/重复按键 | 先 keyCode 再标点；有候选边界/stale 仍消费且零字面写入；无候选恰一次标点；Shift/Cmd/Ctrl/Option/Fn 不抢占 |
| 真实 IMK E2E | 已注册中文 Lingxi；TextEdit、Terminal、Xcode、浏览器；物理 bracket及输入源切换 | 记录实际 keyCode/修饰和最终消费（不记用户文本）；有候选不输出 `【`/`】`；无候选中文全角模式输出；零双写/旧帧写新 client |
| 控件/选择 | 下拉、底栏、mouse/AX、非首行数字/Space、旧payload | 控件不提交候选；候选通过已有唯一选择管线；底栏真实动作/不可用状态诚实；stale 零提交 |
| 窗口环境 | 屏幕四边、多屏不同 scale、全屏/Space、无效caret、安全输入 | 不抢焦点；正确失效/隐藏/回退；偏好不能绕过隐私；无未授权采集 |
| 性能回归 | 实际系统字体测宽、收展/导航/新组合、队列竞争、峰值内存 | 复用既有测量 scope；不得用 synthetic PASS 代替真实 UI；原四 producer 预算不改；附加观测无合法预算仍 pending |

Swift 自动测试和离线渲染只能证明实现几何；不能替代已安装真实输入法 E2E。独立面板与相同候选注入可用于像素诊断，但真实数据不同导致无法同图比较必须明确记录，不能用诊断窗冒充生产通过。

## 9. 实施分期与关闭条件

这里给出实施顺序/依赖，不是本次获授权的代码修改清单；后续 writing-plans 必须引用各条断言并按 TDD 分任务。

| 分期 | 交付与依赖 | 关闭条件 |
|---|---|---|
| P0 证据冻结 | 以 N1/N2 为已知锚点，补字体/宽度策略/活跃网格编号/底栏/下拉/材质/定位/修饰键/深色/动效；记录全部 unknown | 逐角色值、容差和行为经审阅；静态图事实不等于行为通过；无法采集保留具体 blocker |
| P1 默认与设置 | 先加 false 默认拼音开关/纯值快照、菜单与最小窗口、全几何删除回显空行、bracket 候选态截获和边界消费 | 自动偏好/路由矩阵通过，真实中文输入源无候选标点/有候选收展人工 checkpoint 通过；不改 Rust/FFI |
| P2 单行复刻 | 消费 P0 冻结角色字体/颜色/材质/间距，圆端胶囊白字、无句点编号、右下拉、统一测宽/hit/AX | 收起逐角色像素报告与数字/Space/mouse/AX 回归通过；保留唯一提交管线 |
| P3 展开复刻 | 分区 top/grid/footer，同模式前向行链、revision 失效、控件操作与底栏能力核验 | 展开像素、跨行选择、末尾/长词及控件真实功能全部通过；缺能力单列 ship-blocked，不画空壳交付 |
| P4 交付验收 | 全矩阵/真实安装构建身份/多客户端/辅助功能/性能与内存；独立审阅最终树 | 默认原生无 unknown 验收项、完整报告且预算通过，人工 checkpoint 通过后才走既有合并授权 |

未知字体/alpha 可以明确记录并用采集解决，不能捏造数值先完工再回填。可以完成已确定的 P1 接线而不把整轮宣称完成；P2/P3 的未知视觉/行为必须先经过对应冻结。只要未通过的原生功能、底栏能力或像素容差仍存在，最终交付状态是“部分完成/受阻”，不是“完全复刻”。本次状态只关闭**文档创建与提交**，不关闭任何产品测试或 main/install 门。

## 10. 2026-10-11 修订（用户决策）：截图探测值近似实施，视觉 unknown 不再停工

本节取代同日先前提交中重复出现两次的 §10（已去重并纠错）。用户授权：按 N1/N2 截图探测值实施最大相似 UI，视觉参数 unknown 不再阻止写代码。§1–§9 的证据登记继续有效；下文凡标「工程选择」的数值都是**为可实施而定的近似，不是用户或截图观测**。

### 10.1 豁免范围与不变的门

1. 豁免的只有**视觉参数 unknown**（字体名/字号/字重、颜色 alpha、材质、阴影、动效、精确圆角）：可用 §10.3 工程选择先实施，§9 P0 不再要求先采完全部高/中优先级 unknown。
2. 不豁免：原 #28 交付门（安装包身份核对、既有性能预算与附加观测 pending 规则、许可审核、195 项矩阵）、§8.2 矩阵、真实输入源人工 checkpoint、main/install 既有授权。**「近似实现完成」不等于可合 main**；同日前稿「近似通过即可合 main/install」作废。
3. 不新增自造产品通过阈值：前稿的 ±2pt / ΔE>5 判定作废。§8.1 算法照常**报告**差异（MAE、ΔE00、轮廓距离），差异列入 §10.6，由用户审阅，不由实施者自授合并门。
4. 不得使用私有系统资源或私有 API；chevron 只用公开 `NSImage(systemSymbolName:accessibilityDescription:)`，不可用时用 `NSBezierPath` 自绘。
5. 不改 Rust/FFI、不加依赖、不重采旧 once 证据；现有 `=`/`-`、Tab、数字/Space 选择、高亮行始终置顶的导航方案（用户已确认满意）保持。

### 10.2 最小布局契约（logical point，默认原生模式）

| 项 | 值 | 来源 |
|---|---|---|
| 默认横排宽 | 398（缺失 key 时）；显式存储值仍按 280…800 钳制，不迁移、不重置 | 观测 N1/N2 |
| 收起高 | 29 = 2.5 + 24 胶囊 + 2.5 | 观测 |
| 展开高（无拼音） | 183 = 顶行 29 + 网格 4×28 + 留白/分隔 4 + 底栏区 38 | 观测，分配为工程选择 |
| 行步长 | 28；选中胶囊高 24、圆端 radius 12 | 观测/工程选择 |
| 外框圆角 | 14 | 观测区间 14–15 取下界 |
| 网格列 | 6 列等宽，列宽 = 网格内容宽 / 6（398 时约 61） | 观测 N2 |
| 右侧控件区 | 宽 28，左侧 1px 竖分隔；收起 `chevron.down`、展开 `chevron.up` | 收起观测；展开图标是工程选择（N2 未见入口） |
| 底栏组 | 301×25 居中，五段等宽 | 观测 |
| 拼音行（偏好 true） | 顶部附加 22 高辅助行，计入测量/hit/AX；不参与默认像素比较 | 工程选择 |

布局规则（行链与几何必须调用同一打包函数，禁止「只画网格、数字仍按旧模型」）：

1. 收起：沿用现有 greedy 单行，可用宽 = 宽 − 左右 inset − 控件区。
2. 展开：所有行用同一**span 打包**：每项 span = `ceil(itemWidth / columnWidth)`，钳到 1…6；从行首起逐项累加 span，超 6 则换行。超宽项独占一行并截断绘制（尾部省略），不跨行、不丢项。行边界由 `CandidateRowChain` 按 span 规则确认，几何按同一 span 定位 x。
3. 置顶：当前高亮所在行始终画在顶行位置（保持现方案）；顶行与网格行**用同一 span 行边界**，顶行仅视觉不同（按 span 位置绘制、带编号），因此高亮移动后行成员不重排、数字与命中一致。与 N2 顶行「按词宽贪心 5 项」的差异登记为偏差 D1。
4. 编号：仅顶行（活跃行）画裸数字 `1`…`9`（无句点）；网格行不画编号。数字键 N 选顶行第 N 项；超出行长度不消费既有越界规则不变。
5. 布局模式（收起 greedy / 展开 span）切换推进 layoutRevision，旧 RowChain 与旧 payload 失效；高亮候选身份保持。

### 10.3 字体与颜色工程选择

墨迹高 13–14.5pt 不是 fontSize。工程选择：正文 `NSFont.systemFont(ofSize: 16)`；编号 `NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)`；底栏 `NSFont.systemFont(ofSize: 14)`；实施后用 §8.1 截图叠加再校准，校准结果写回本节并标修订日期。

| 角色 | 值 | 说明 |
|---|---|---|
| 选中胶囊 | 不透明 sRGB `#007AFF`；选中正文与编号白色 | 观测；是否随系统强调色 = R2 |
| 背景 | 浅色 sRGB `#F0F0F0` 不透明填充；深色沿用现有 theme | 观测；材质 = R3 |
| 正文 | `NSColor.labelColor` | 观测墨迹 #252525 近似 |
| 未选编号 | `NSColor.secondaryLabelColor` | 工程选择；`#B6B6B6` 是 **chevron** 采样，不是编号实测 |
| chevron | sRGB `#B6B6B6` | 观测 |
| 分隔线 | sRGB `#E4E4E4`，1 device pixel | 观测 |
| 底栏背景 / 选中段 | `#E2E2E2` / `NSColor.quaternaryLabelColor` 叠加 | 观测 / 工程选择 |

源码近似常量就地注释 `// approx-2026-10-11`。

### 10.4 交互契约

- 底栏五项「词频」「部首」「笔画」「表情」「拆字」：词频为当前唯一启用且选中项（即现有排序）；其余四项绘制为 disabled（`tertiaryLabelColor`），点击无动作、AX 报告 `isEnabled=false`。不新增引擎能力，不做假点击。
- chevron：鼠标点击与 AX press 走同一 toggle 回调，进入与 `[`/`]` 相同的展示切换路径（含 query/set_view 补行）；面板不成为 key，不提交候选；候选提交仍只经既有唯一选择管线。
- `[`/`]`：仅在**有已接受候选**时按 keyCode 33/30 优先截获并一律消费（含边界 no-op、竖排 no-op、stale）；无候选时与其他标点键走完全相同的既有路径（不吞键、不手工 insertText，不双写）。本修订不扩展标点引擎；空态全角输出由既有路径决定，结果记 R9。
- 拼音偏好：严格 Bool key `com.lingxi.inputmethod.showPinyinInCandidatePanel`，缺失/非 Bool 为 false；输入法菜单「偏好设置…」打开单例窗口（§5.2），写入 `.standard`；在下一组合开始（`beginCompositionIfNeeded`）读取的偏好快照中生效。

### 10.5 §9 关闭条件修订

P0 不再是写代码前置；P1–P3 可按 §10.2–§10.4 实施。P4 仍要求 §10.1 第 2 条全部门通过；「完全复刻通过」仍要求 §10.6 清空或经用户逐项接受。

### 10.6 残余差异与校准清单

| ID | 项 | 当前 | 优先级 |
|---|---|---|---|
| D1 | 展开顶行按 span 而非原生按词宽贪心 | 为导航一致性的近似 | 中 |
| D2 | 展开态收起入口用 chevron.up | N2 未见入口 | 中 |
| R1 | 字体名/字号/字重 | 16/9/14pt 系统字体 | 中 |
| R2 | 胶囊是否随强调色 | 固定 #007AFF | 中 |
| R3 | 材质、alpha、阴影 | 不透明填充 + 系统阴影 | 中 |
| R5 | 底栏选中/disabled 色 | 工程选择 | 中 |
| R6 | 收展动画 | 无动画 | 低 |
| R7 | 深色/增加对比度/减少透明度 | 现有深色 theme | 中 |
| R8 | 修饰键物理矩阵 | Shift/Cmd/Ctrl/Option 透传 | 高 |
| R9 | 无候选 `[`/`]` 在真实客户端的输出 | 既有路径 | 高 |
| R10 | JIS/ISO keyCode | ANSI 33/30 | 低 |
| R11 | 网格列数随词长/候选数 | 恒 6 列 span | 中 |
| R12 | 底栏四项真实功能 | disabled | 中 |

## 11. 2026-10-13 修订（用户追加截图 N3/N4：最大化复刻原生样式、颜色、字体字号）

用户 2026-10-13 追加两张原生截图并要求「UI 优化，最大化复刻 macOS 原生输入法的样式，颜色，字体字号等等元素」，排在 Track B/C 计划 Task 4 提交之后、Task 5 之前。本节以新证据校准 §10，冲突处以本节为准；§10.1 的门（#28、§8.2 矩阵、真实输入源人工 checkpoint、install/main 授权）不变。

### 11.1 证据登记

| ID | 原始文件 | 尺寸 / SHA-256 | 内容 |
|---|---|---|---|
| N3 | `/Users/zouguojun/Desktop/CleanShot 2026-10-13 at 12.04.34 PM@2x.png` | 828×268；`cb6af37e…a2e6`（完整值见 `.local/ui-n/evidence.md`） | 收起：6 个带编号候选、黄色选中胶囊、右侧竖分隔 + chevron；客户端内联 `jian ti pin yin` 带黄色插入点 |
| N4 | `/Users/zouguojun/Desktop/CleanShot 2026-10-13 at 12.04.47 PM@2x.png` | 840×494；`b83c5697…31e9` | 展开：顶行 5 项（首项跨 2 列）＋ 4×6 网格 ＋ 底栏「词频｜部首｜笔画｜表情｜拆字」 |

两图均 RGBA、内嵌 `Display` ICC（4076 bytes）；数值经 ICC→sRGB 转换后读取，坐标为 @2x pixel，`pt = px/2`。测量脚本与原始读数在 `.local/ui-n/`（不入库），截图不复制进仓库。

### 11.2 新事实（高置信，像素直读；字号/间距的最终实施值以 §11.6 校准为准）

1. **几何与 N1/N2 一致**：N3 外框 x=7…802、y=85…143 → 398×29pt；N4 外框 x=11…806、y=87…452 → 398×183pt。§10.2 的 398/29/183 得到第二组独立样本确认。
2. **选中胶囊跟随强调色，不是固定蓝**：N3/N4 胶囊内部 `#DBA021`，同图客户端插入点 `#F8B528`。本机以公开 API `NSColor(named: "Accent", bundle: Notes.app)` 读得备忘录强调色 `#FCB827`（`NSAccentColorName = "Accent"`），与插入点吻合；当前 shell 进程 `controlAccentColor = #007AFF`、全局未设 `AppleAccentColor`（多色模式）。推断（中置信）：截图客户端为备忘录，原生候选窗在多色模式下采用**客户端 App 的强调色**；N1/N2 的 `#007AFF` 对应无自定义强调色的客户端。黄色样本胶囊比强调色暗约 13%（`#FCB827` 与黑 13% 混合 = `#DBA022`），而蓝色样本未变暗——变暗规则 unknown（登记 R2b）。§10.3 的固定 `#007AFF` 作废。
3. **文字颜色为系统语义色与 `#F0F0F0` 的合成**：正文墨迹 `#252525` = `labelColor`（黑 α0.847）叠 `#F0F0F0`；未选编号 `#797979` = `secondaryLabelColor`（黑 α0.498）叠 `#F0F0F0`。证实 §10.3 的 `labelColor` / `secondaryLabelColor` 选择。
4. **字号**：本机以系统字体 @2x 渲染比对墨迹：`见` 28×28px、`简体` 61×29px 与 16pt 完全一致（15pt 为 26/57，17pt 为 30/64）→ 正文 16pt 由观测确认。底栏 `词频` 墨迹 61×30px，同为 **16pt**（§10.3 的 14pt 作废）。编号墨迹约 8×12px，与 9pt 等宽数字（8×13）相符，保留 9pt。
5. **编号—正文间距**：编号墨迹左缘到正文墨迹左缘 20px（10pt）；9pt 数字 advance 约 5.8pt → 编号后间距约 4pt（当前 6pt）。条目间（前项正文 advance 末端 → 下一编号）约 16pt，与 `horizontalSpacing = 16` 一致。
6. **收起态右侧控件**：竖分隔线 x=746…747（1pt 宽）、y=94…133（20pt 高，垂直居中），`#E4E4E4`；chevron 墨迹 x=766…781（8pt 宽）、`#B5B5B5`，居分隔线与外框间区域中部。控件区（分隔线右缘到外框）约 27pt。
7. **展开态无可见收起控件**：N4 右上角放大检查只有外框圆角，无 chevron（§10.6 D2 的 `chevron.up` 与原生不符）。
8. **展开态顶行按 6 列对齐**：顶行编号墨迹 x≈269/391/513/635，与网格列起点 x≈289/411/533/655 同列；首项「简体拼音」跨 2 列，选中胶囊随之覆盖 x=16…251（≈117pt）。即原生顶行也是列对齐 span 布局——§10.6 D1 的「span vs 按词宽贪心」偏差不成立，D1 关闭。
9. **网格**：列步长 122px（61pt），首列正文墨迹 x≈45；行分隔线 y=144/200/256/312/368（步长 28pt），另一条在 y=376（末行分隔下 4pt），均为 **1 device pixel** `#E4E4E4`，横贯外框内全宽（x=12…805），无竖线。
10. **底栏**：外组 x=108…709、y=389…438（301×25pt），1 device pixel 描边 `#CACACA`、填充 `#E2E2E2`；选中段（词频）填充 `#CECECE`，上下内缩 2.5pt；**选中段与相邻段之间不画分隔**，其余相邻段之间 1pt×14pt 分隔 `#AEAEAE`；文字选中 `#818181`、其余 `#959595`，16pt。
11. **外框描边与阴影**：外框一圈 1 device pixel 深灰（左右上 `#ABABAB`/`#ADADAD`、下 `#9D9D9D` 叠加阴影），外侧柔和阴影向下延伸约 16pt。约等于黑 α≈0.29 的 hairline；是否来自窗口服务器阴影边缘 unknown。

### 11.3 实施契约（覆盖 §10.2–§10.4 对应条目）

| 角色 | 2026-10-13 值 | 来源 |
|---|---|---|
| 选中胶囊 | 解析后的强调色（见下） | 观测 2 |
| 正文 / 底栏字体 | 系统字体 16pt | 观测 4 |
| 编号字体 | 等宽数字 8.5pt（§11.6 校准）；编号后间距 4pt | 观测 4–5 |
| 收起控件 | 1pt×20pt 竖分隔 `#E4E4E4` + chevron `#B5B5B5`，控件区 27pt | 观测 6 |
| 展开控件 | 不绘制可见 chevron；保留 AX「收起候选」按钮（无视觉，帧为网格右缘到面板右边的专用条带，候选格永不进入该区域；鼠标点击无效）；收起仍可经 `[`（首行）与既有路径 | 观测 7 / 工程选择 |
| 顶行选中胶囊 | 覆盖该项完整 span 宽（列对齐） | 观测 8 |
| 网格分隔 | 每行下缘 1 device pixel `#E4E4E4`，全内宽；末行后 4pt 再一条 | 观测 9 |
| 底栏 | 301×25 居中；描边 `#CACACA`、填充 `#E2E2E2`、选中段 `#CECECE` 内缩 2.5pt；分隔 `#AEAEAE` 仅在非选中相邻段之间；文字选中 `#818181`、其余 `#959595`，16pt；仍只有「词频」可用（§10.4） | 观测 10 |
| 外框描边 | 1 device pixel 黑 α0.29 hairline（工程近似）+ 系统窗口阴影 | 观测 11 |

**强调色解析（Lead 假设，需用户确认）**：
1. 仅用公开 API：IMK client `bundleIdentifier()` → `NSWorkspace.urlForApplication(withBundleIdentifier:)` → 该 bundle 的 `NSAccentColorName` → `NSColor(named:bundle:)`。只读 Info.plist 与资源目录，不读文档内容，不联网；结果按 bundle id 缓存，切 client 时重算。
2. 是否处于「多色」模式：读全局偏好 `AppleAccentColor` 是否存在（只读、未文档化的系统偏好 key，**不是私有 API 调用**；读不到按多色处理）。用户在系统设置选了固定强调色时，一律使用 `NSColor.controlAccentColor`。
3. 客户端无强调色或解析失败 → `NSColor.controlAccentColor`。
4. 不复刻黄色样本的约 13% 变暗（规则 unknown，R2b）；若用户提供更多强调色样本（如全局绿色/粉色、Safari/Mail 等客户端）再校准。
5. 深色外观：胶囊同样使用解析后的强调色、选中文字白色；其余深色值沿用现有主题（无深色原生样本，R7 不变）。

### 11.4 已知缺口（来自 2026-10-11 计划执行记录，本次一并关闭）

旧 native-parity 计划 Task 4 的提交 `dcbc32e` 只完成了 `CandidateGridPacking` 与行链 span 边界；展开态的**绘制、网格布局、底栏、分隔线、183pt 高度、packing 接入协调器**均未接线，`ExpandedPanelGeometryTests` 中 `testModeSwitchBumpsLayoutRevision` / `testDisabledFooterHitIsInert` 与 `CandidateNavigationTests.testDigitAfterRowMoveUsesSpanRow` 为恒真占位断言，`testExpandedSize398x183` 只断言常量算式。本次 UI 任务以真实断言替换这些占位测试（加强，不是放宽），并完成旧 Task 4 的接线。旧 Task 5（全量验证、安装、人工 checkpoint、差异报告）仍需用户授权安装后执行。

### 11.5 残余差异清单更新

| ID | 变化 |
|---|---|
| D1 | 关闭（原生顶行同为列对齐 span） |
| D2 | 改为：展开态不画 chevron，仅 AX 收起按钮（与原生一致的视觉） |
| R1 | 正文/底栏 16pt、编号 9pt 由墨迹比对确认；字体 PostScript 名仍为系统字体推断 |
| R2 | 改为跟随强调色（§11.3）；新增 **R2b** 黄色等浅强调色约 13% 变暗规则 unknown |
| R5 | 底栏色由观测给出（§11.2-10），disabled 文字 `#959595` 为观测合成色 |
| R3 | 外框 hairline 黑 α0.29 为工程近似；阴影仍用系统窗口阴影 |

### 11.6 像素对照校准结果（2026-10-13 修订）

方法：门控渲染测试 `PanelRenderHarnessTests`（`LINGXI_UI_RENDER_SPEC` 指向工作树忽略目录中的候选清单）以 @2x 离屏渲染收起/展开面板，`.local/ui-n/scripts/compare.py` 把渲染叠到 N3/N4 外框区域（外框左上整数平移配准，不缩放），按角色提取墨迹/胶囊/分隔几何并计算 sRGB 平均绝对误差。为隔离几何，胶囊色用样本实测 `#DBA021`；真实强调色差异见 R2b。

| 参数 | 校准前 | 校准后 | 依据 |
|---|---|---|---|
| 编号字体 | 9pt 等宽数字 | **8.5pt** | 数字墨迹 8×12px（9pt 为 9×13） |
| 编号后间距 | 6pt | **4pt** | 编号→正文墨迹偏差 4px 归零 |
| 条目间距 | 16pt | **14.75pt** | 14.5/14.75/15/15.25 扫描中 N3 MAE 最低（10.3/4.1/6.8/11.5） |
| 内容左缩进 | 8pt | **6.5pt** | 首个编号墨迹偏差 3px 归零 |
| 收起胶囊右缘 | 单元格右 +4pt | **+6.5pt** | 胶囊 bbox 与 N3 逐像素一致 |
| 正文垂直 | 行中线居中 | **上移 0.5pt** | 正文墨迹顶/底偏差 1px 归零 |

结果：展开态（N4）内框 MAE **0.31**、|Δ|>32 的像素 0.18%，编号/正文/网格列/分隔线/底栏文字与分隔逐像素对齐；收起态（N3）MAE **4.10**、|Δ|>32 为 3.91%，各墨迹水平偏差 ≤1 device pixel（剩余来自 CJK advance 的亚像素累积）。数值只报告、不作产品通过阈值（§10.1-3）；外框外阴影不计入（渲染无窗口阴影）。

残余：底栏分段组左右描边渲染为 `#CACACA`、原生左右边约 `#B7B7B7`（上下边一致）；R2b（浅色强调色变暗规则）、R7（深色无样本）、R3（阴影/hairline 为近似）、真实安装后的 IMK 定位与交互（需用户授权的人工 checkpoint）。
