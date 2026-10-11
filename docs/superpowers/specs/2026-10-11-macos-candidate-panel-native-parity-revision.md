# macOS 候选窗完全复刻原生的定向修订

- 日期：2026-10-11 修订。
- 状态：本次交付为用户要求的书面契约；**不代表产品已实施、原生关卡 B 已全部冻结或像素验收已通过**。实施分期见 §9；实施计划、安装、人工原生 checkpoint 与合 main 仍按既有授权关卡办理。
- 源码核验基线：`7a50e61360f13f8c2368b3d74aa97dab1c33606f`。
- 文档工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`。
- 本次只创建本文，不修改 Swift、Rust、FFI、旧 spec、截图或安装包。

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

## 10. 2026-10-11 修订（用户决策）：允许 AppKit/截图近似值，unknown 不再阻塞 ship

本日补充修订，与 §1–§9 共同阅读；不撤销既有证据登记与像素验收矩阵，仅放宽 ship 门禁与实施节奏，让“完全复刻”目标与“可推进的实施”不再互斥。

### 10.1 决策要点

1. **§3 观测值作为 v1 冻结 token**：§3.1 几何表与 §3.2 颜色/字体采样值（已 ICC→sRGB）作为默认原生模式的 v1 实施常量直接写入 Swift；不再以“unknown 不阻塞 ship-blocked”为由延迟写入。
2. **unknown 明确三档近似**：
   - 字体：`NSFont.systemFont(ofSize:)` / `monospacedDigitSystemFont`；字号由 §3.2 墨迹高度反推；
   - 颜色：`NSColor.controlBackgroundColor` / `selectedContentBackgroundColor` / `tertiaryLabelColor` 等系统语义色，参照 §3.2 样本；
   - 几何：`CandidateTheme` 中与 §3.1 观测最接近的常量；
   - 路径：`NSImage(systemSymbolName:)` 等系统符号资源。
   所有近似值在源码注释中加 `// approx-2026-10-11`，**不伪称精确测量**，不进入 §8.1 像素验收的已知值列表。
3. **unknown 不再是 ship-blocker**：unknown 一律归入 §10.4 残余风险/后续校准清单；仅在出现回归或采到真实值时回填校准。§9 P0 “全部 unknown 解析”前置作废，P0 仅聚焦可消减项的真实测量。
4. **P0/P1 立即开始**：§9 P0 证据冻结聚焦 §10.4 高/中优先级项的真实采集；§9 P1 默认与设置允许使用 §10.2 近似值完成接线。
5. **验收双轨**：
   - **近似通过（Native-Approx Pass）**：用 §10.2 近似值 + §3 冻结 token 实施的默认原生模式，肉眼与 §8.1 算法在常用硬件上无明显非原生视觉或交互；满足此条即可合 main/install。
   - **完全复刻待校准（Full-Replica Pending Calibration）**：在近似通过基础上，§10.4 清单全部替换为真实测量/行为后再次验收，进入正式“完全复刻通过”声明。
   默认行为必须原生一致——字体回退、颜色语义、命中区域、accessibility 不因近似值产生明显非原生结果。

### 10.2 近似策略与默认落点

| 维度 | 首选近似 | Swift 落点 | 注释 |
|---|---|---|---|
| 正文 fontSize | `NSFont.systemFontSize`（≈14pt，由 §3.2 墨迹 13–14.5pt 反推） | `CandidateTheme.candidateFont` | `// approx-2026-10-11: fontSize` |
| 编号 fontSize | `NSFont.smallSystemFontSize` 或正文 -2pt | `CandidateTheme.numberFont` | `// approx-2026-10-11: numberFont` |
| 选中胶囊色 | `NSColor.selectedContentBackgroundColor`（≈ §3.2 #007AFF） | `CandidateTheme.accentFill` | `// approx-2026-10-11: accent` |
| 正文文字色 | `NSColor.labelColor`（≈ §3.2 #252525） | `CandidateTheme.textColor` | `// approx-2026-10-11: text` |
| 编号灰色 | `NSColor.tertiaryLabelColor`（≈ §3.2 #B6B6B6） | `CandidateTheme.annotationColor` | `// approx-2026-10-11: annotation` |
| 分隔线 | `NSColor.separatorColor`（≈ §3.2 #E4E4E4） | `CandidateTheme.dividerColor` | `// approx-2026-10-11: divider` |
| chevron | `NSImage(systemSymbolName: "chevron.down")` | `CandidateGeometry.dropChevron` | `// approx-2026-10-11: chevron` |
| 外框 radius | 14pt（§3.1 圆角拟合 28–30px / 2） | `CandidateTheme.cornerRadius` | `// approx-2026-10-11: radius` |
| 底栏背景 | `NSColor.windowBackgroundColor`（≈ §3.2 #E2E2E2） | `CandidateTheme.footerBackground` | `// approx-2026-10-11: footer` |
| 阴影 | `panel.hasShadow = true`（保留系统默认） | `CandidatePanelController` 配置 | `// approx-2026-10-11: shadow` |

近似值仅用于默认原生模式；偏好开关、安全策略、几何测宽、命中与 AX 不依赖近似值正确性，可在不重写近似值的情况下直接接入真实测量。

### 10.3 §3 冻结 token 进入实施

§3.1 logical point 列与 §3.2 颜色表（ICC→sRGB 后）作为 v1 实施常量进入：

- `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift` 角色字体/颜色/外框圆角/insets/spacing；
- `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` 外框/胶囊/分隔/网格/底栏/下拉的 bbox 与 placement gap；
- `apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift` 无句点编号与正文不同字号的测宽输入。

实测值与 §3 冻结值偏差超出 ±2pt 或 ΔE > 5 时，记录为新 unknown 并在 §10.4 登记，**不静默改写 §3**：§3 是 v1 冻结 token 与 §10.4 校准基准，偏离记录在 §10.4，下一次修订统一替换。

### 10.4 残余风险与校准清单

| ID | 项 | 当前近似 | 校准方法 | 优先级 |
|---|---|---|---|---|
| R1 | 原生正文/编号的 PostScript 名与字重 | systemFont / monospacedDigitSystemFont | 同输入源 CoreText `CTFontCreateUIFontForLanguage` 测量 | 中 |
| R2 | 选中胶囊的真实 alpha 与系统色 | selectedContentBackgroundColor | sRGB 探针对比 §3.2 蓝锚 | 中 |
| R3 | 外框 alpha、模糊半径、阴影偏移 | 系统默认 hasShadow | 多背景屏幕采集差分 | 中 |
| R4 | chevron 真实系统资源名与描边 | "chevron.down" | 试系统符号或私有资源 | 低 |
| R5 | 底栏选中块/不可用态的精确色与状态 | windowBackgroundColor + 估算 | 同输入源采底栏 ROI | 中 |
| R6 | 鼠标收展动画时长与缓动 | 默认 NSAnimationContext | 录屏逐帧 | 低 |
| R7 | 深色/增加对比度/减少透明度外观 | 浅色路径，深色走 systemDynamicProvider | 同输入源采深色 N1/N2 | 中 |
| R8 | 物理键修饰（Shift/Cmd/Ctrl/Option/Fn）实际影响 | 仅 keyCode 33/30 截获 | 真机物理键矩阵 | 高 |
| R9 | 真实 IMK 是否把 `【`/`】` 交给客户端或含全角转换 | 既有客户端写入入口 | 真注册输入法下 TextEdit/Terminal/Xcode/浏览器矩阵 | 高 |
| R10 | JIS/ISO/其他布局 keyCode 映射 | ANSI 常量 | JIS/ISO 物理键盘 | 低 |
| R11 | 展开底部网格的 6 列是否恒定 | 来自 N2 截获 | 不同候选数/词长重复采样 | 中 |
| R12 | 底栏 5 个类别的真实功能 | 仅占位可见 | 真注册输入法交互采证 | 中 |

每项首次有真实证据即替换近似值并从清单移除；空清单后才进入“完全复刻通过”声明。

### 10.5 §9 关闭条件修订

- **P0**：聚焦 §10.4 高/中优先级项的真实采集；冻结 token 已写入 §3，本日 ship 不再以“全部 unknown 解析”为前置。关闭：§10.4 高/中优先级项取得至少一条真实测量；其余项保留登记。
- **P1**：允许使用 §10.2 近似值完成接线。关闭：默认原生模式 + 拼音偏好 + bracket 截获的“近似通过”测试与真实输入源人工 checkpoint 通过。
- **P2/P3**：在近似通过基础上推进；残余项随实施自然消减。
- **P4**：完全复刻通过要求 §10.4 清单为空；当前 ship 默认走“近似通过 + 残余风险登记”，不主张“完全复刻通过”。

本日之后，§9 末段“本次状态只关闭文档创建与提交”同时表示：文档补充修订与 ship 决策允许进入主分支的人工 checkpoint 评估。完全复刻的最终结论仍按 §9 P4 既有合并授权办理；本节只放开 ship 门禁，不放宽 P4 通过条件。

## 10. 2026-10-11 修订（用户决策）：允许 AppKit/截图近似值，unknown 不再阻塞 ship

本日补充修订，与 §1–§9 共同阅读；不撤销既有证据登记与像素验收矩阵，仅放宽 ship 门禁与实施节奏，让“完全复刻”目标与“可推进的实施”不再互斥。

### 10.1 决策要点

1. **§3 观测值作为 v1 冻结 token**：§3.1 几何表与 §3.2 颜色/字体采样值（已 ICC→sRGB）作为默认原生模式的 v1 实施常量直接写入 Swift；不再以“unknown 不阻塞 ship-blocked”为由延迟写入。
2. **unknown 明确三档近似**：
   - 字体：`NSFont.systemFont(ofSize:)` / `monospacedDigitSystemFont`；字号由 §3.2 墨迹高度反推；
   - 颜色：`NSColor.controlBackgroundColor` / `selectedContentBackgroundColor` / `tertiaryLabelColor` 等系统语义色，参照 §3.2 样本；
   - 几何：`CandidateTheme` 中与 §3.1 观测最接近的常量；
   - 路径：`NSImage(systemSymbolName:)` 等系统符号资源。
   所有近似值在源码注释中加 `// approx-2026-10-11`，**不伪称精确测量**，不进入 §8.1 像素验收的已知值列表。
3. **unknown 不再是 ship-blocker**：unknown 一律归入 §10.4 残余风险/后续校准清单；仅在出现回归或采到真实值时回填校准。§9 P0 “全部 unknown 解析”前置作废，P0 仅聚焦可消减项的真实测量。
4. **P0/P1 立即开始**：§9 P0 证据冻结聚焦 §10.4 高/中优先级项的真实采集；§9 P1 默认与设置允许使用 §10.2 近似值完成接线。
5. **验收双轨**：
   - **近似通过（Native-Approx Pass）**：用 §10.2 近似值 + §3 冻结 token 实施的默认原生模式，肉眼与 §8.1 算法在常用硬件上无明显非原生视觉或交互；满足此条即可合 main/install。
   - **完全复刻待校准（Full-Replica Pending Calibration）**：在近似通过基础上，§10.4 清单全部替换为真实测量/行为后再次验收，进入正式“完全复刻通过”声明。
   默认行为必须原生一致——字体回退、颜色语义、命中区域、accessibility 不因近似值产生明显非原生结果。

### 10.2 近似策略与默认落点

| 维度 | 首选近似 | Swift 落点 | 注释 |
|---|---|---|---|
| 正文 fontSize | `NSFont.systemFontSize`（≈14pt，由 §3.2 墨迹 13–14.5pt 反推） | `CandidateTheme.candidateFont` | `// approx-2026-10-11: fontSize` |
| 编号 fontSize | `NSFont.smallSystemFontSize` 或正文 -2pt | `CandidateTheme.numberFont` | `// approx-2026-10-11: numberFont` |
| 选中胶囊色 | `NSColor.selectedContentBackgroundColor`（≈ §3.2 #007AFF） | `CandidateTheme.accentFill` | `// approx-2026-10-11: accent` |
| 正文文字色 | `NSColor.labelColor`（≈ §3.2 #252525） | `CandidateTheme.textColor` | `// approx-2026-10-11: text` |
| 编号灰色 | `NSColor.tertiaryLabelColor`（≈ §3.2 #B6B6B6） | `CandidateTheme.annotationColor` | `// approx-2026-10-11: annotation` |
| 分隔线 | `NSColor.separatorColor`（≈ §3.2 #E4E4E4） | `CandidateTheme.dividerColor` | `// approx-2026-10-11: divider` |
| chevron | `NSImage(systemSymbolName: "chevron.down")` | `CandidateGeometry.dropChevron` | `// approx-2026-10-11: chevron` |
| 外框 radius | 14pt（§3.1 圆角拟合 28–30px / 2） | `CandidateTheme.cornerRadius` | `// approx-2026-10-11: radius` |
| 底栏背景 | `NSColor.windowBackgroundColor`（≈ §3.2 #E2E2E2） | `CandidateTheme.footerBackground` | `// approx-2026-10-11: footer` |
| 阴影 | `panel.hasShadow = true`（保留系统默认） | `CandidatePanelController` 配置 | `// approx-2026-10-11: shadow` |

近似值仅用于默认原生模式；偏好开关、安全策略、几何测宽、命中与 AX 不依赖近似值正确性，可在不重写近似值的情况下直接接入真实测量。

### 10.3 §3 冻结 token 进入实施

§3.1 logical point 列与 §3.2 颜色表（ICC→sRGB 后）作为 v1 实施常量进入：

- `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift` 角色字体/颜色/外框圆角/insets/spacing；
- `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` 外框/胶囊/分隔/网格/底栏/下拉的 bbox 与 placement gap；
- `apple/macos/Sources/CandidatePanelController/StableNumberMetrics.swift` 无句点编号与正文不同字号的测宽输入。

实测值与 §3 冻结值偏差超出 ±2pt 或 ΔE > 5 时，记录为新 unknown 并在 §10.4 登记，**不静默改写 §3**：§3 是 v1 冻结 token 与 §10.4 校准基准，偏离记录在 §10.4，下一次修订统一替换。

### 10.4 残余风险与校准清单

| ID | 项 | 当前近似 | 校准方法 | 优先级 |
|---|---|---|---|---|
| R1 | 原生正文/编号的 PostScript 名与字重 | systemFont / monospacedDigitSystemFont | 同输入源 CoreText `CTFontCreateUIFontForLanguage` 测量 | 中 |
| R2 | 选中胶囊的真实 alpha 与系统色 | selectedContentBackgroundColor | sRGB 探针对比 §3.2 蓝锚 | 中 |
| R3 | 外框 alpha、模糊半径、阴影偏移 | 系统默认 hasShadow | 多背景屏幕采集差分 | 中 |
| R4 | chevron 真实系统资源名与描边 | "chevron.down" | 试系统符号或私有资源 | 低 |
| R5 | 底栏选中块/不可用态的精确色与状态 | windowBackgroundColor + 估算 | 同输入源采底栏 ROI | 中 |
| R6 | 鼠标收展动画时长与缓动 | 默认 NSAnimationContext | 录屏逐帧 | 低 |
| R7 | 深色/增加对比度/减少透明度外观 | 浅色路径，深色走 systemDynamicProvider | 同输入源采深色 N1/N2 | 中 |
| R8 | 物理键修饰（Shift/Cmd/Ctrl/Option/Fn）实际影响 | 仅 keyCode 33/30 截获 | 真机物理键矩阵 | 高 |
| R9 | 真实 IMK 是否把 `【`/`】` 交给客户端或含全角转换 | 既有客户端写入入口 | 真注册输入法下 TextEdit/Terminal/Xcode/浏览器矩阵 | 高 |
| R10 | JIS/ISO/其他布局 keyCode 映射 | ANSI 常量 | JIS/ISO 物理键盘 | 低 |
| R11 | 展开底部网格的 6 列是否恒定 | 来自 N2 截获 | 不同候选数/词长重复采样 | 中 |
| R12 | 底栏 5 个类别的真实功能 | 仅占位可见 | 真注册输入法交互采证 | 中 |

每项首次有真实证据即替换近似值并从清单移除；空清单后才进入“完全复刻通过”声明。

### 10.5 §9 关闭条件修订

- **P0**：聚焦 §10.4 高/中优先级项的真实采集；冻结 token 已写入 §3，本日 ship 不再以“全部 unknown 解析”为前置。关闭：§10.4 高/中优先级项取得至少一条真实测量；其余项保留登记。
- **P1**：允许使用 §10.2 近似值完成接线。关闭：默认原生模式 + 拼音偏好 + bracket 截获的“近似通过”测试与真实输入源人工 checkpoint 通过。
- **P2/P3**：在近似通过基础上推进；残余项随实施自然消减。
- **P4**：完全复刻通过要求 §10.4 清单为空；当前 ship 默认走“近似通过 + 残余风险登记”，不主张“完全复刻通过”。

本日之后，§9 末段“本次状态只关闭文档创建与提交”同时表示：文档补充修订与 ship 决策允许进入主分支的人工 checkpoint 评估。完全复刻的最终结论仍按 §9 P4 既有合并授权办理；本节只放开 ship 门禁，不放宽 P4 通过条件。
