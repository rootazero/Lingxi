# Windows 设置还原与证据矩阵

macOS 基线：`b259d0ce`。按 `apple/macos/Sources/InputController/PreferencesWindowController.swift`（P）实际装配顺序记录，不以 `PreferencesCategories.swift` 的概览代替实现。S = `apple/macos/Sources/InputController/StatisticsPageView.swift`，D = `apple/macos/Sources/InputController/DictionaryUpdatePreferencesView.swift`，C = `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`。同一单元格中用 `/` 分隔的 ID 按顺序对应控件。

W = Windows Workbench，T = 系统 TSF，O = Windows 系统界面或限定的文件打开。负责人以计划任务号划分。默认值均指 macOS 基线；动态显示和失败状态须随所列场景核验。证据栏是**未执行的判据**；测试、窗口截图均不得凭源码标记通过。

| ID | 实际装配与动作（macOS） | Windows 生效范围 / 负责人 | 待补证据（测试、截图／操作） |
| --- | --- | --- | --- |
| gen.page-size / page-hint | P1154–58 候选：每页候选 5/6/7/8，默认 8（C77）；保存，新宿主生效；显示范围说明 | W3/T8，T 下一组合 | 每个选值及边界，分页后 Esc、Enter、数字选词 |
| gen.privacy-note / private / pause / threshold / threshold-hint | P1049–55 隐私说明、隐私模式默认关、暂停学习默认关、主动调频 1/2/3/4 默认 1；默认空格不计 | W4；T 始终不学习、不上云 | 无敏感输入采集，显式选词阈值与默认空格对照 |
| gen.app-hint / ai-apps / learning-apps / history-apps / privacy-save / privacy-status | P1055–60 bundle ID 提示、三个应用列表、保存、状态；Mac 根据前台应用决策 | W4 仅限正向已知 Workbench 身份，不承诺按系统前台应用；不读外部文本 | 未知身份关闭相关能力；保存与失败回读 |
| gen.ttl / max-records / max-size / count / size / cleanup / cleanup-status | P1012–14、1039–47 期限 7/14/30/60/90 天默认 30，数量 100/500/1000/2000/5000 默认 1000，容量 1/5/10/25/50 MiB 默认 10；显示当前计数、文件大小，立即清理及结果 | W4，历史还须 Windows 默认关闭的明确同意；T 永不记录 | 边界裁剪、写失败、清理失败、撤回、无已验证记录 |
| gen.clear-learning / clear-expressions / clear-hint / clear-status | P1062–65 分开清空、确认、说明和结果 | W4，两类数据不得相互删除；T 无此数据 | 切页取消确认、两种清空分别核对 |
| cand.pinyin / pinyin-hint | P1068–70 显示拼音默认关，开关与说明 | W3/T8，T 下一组合 | 开关、双拼展示与原始 Enter 区分；候选窗实拍 |
| cand.theme / orientation / horizontal-width | P1161–64 主题、布局是不可用静态行；方向、横向宽度是 Windows 扩展 | W3/T8 保留真实方向及宽度；不可调主题不做假选项 | 横/竖、宽度、DPI 与候选定位，TSF 下一组合刷新 |
| input.method / scheme / jianpin / scheme-hint | P1654–69 全拼默认，双拼才显示方案：自然码、小鹤、微软、搜狗、紫光、智能 ABC、拼音加加；简拼默认开；双拼合法第二键分号、Enter 原编码 | W3/T8，应用后 T 下一组合 | 七方案、简拼、切换时不污染现有组合 |
| input.english / emoji / candidate-hint | P1670–74 英文精确及补全、Emoji 独立开关，默认均开（C131–33） | W3/T9，资源可用才生效 | 有/无资源、开关、停用旧资源新组合 |
| input.space-latin / space-digit / clipboard / datetime / v-tools / tool-hint | P191–98、1686–95 两独立空格默认关；macOS 剪贴板历史关、限 20 条内存；日期和 v 工具默认开 | W3 输入工具；剪贴板告知 macOS 限定，不移植自动监听；T 只纳入设计明确允许项 | 回归开关、原样 Enter、无自动剪贴板读取 |
| input.switch / cn-punctuation / en-punctuation / smart | P1675–80 切换键 Shift/Control/Caps Lock/禁用；全角/半角独立，中文全角英文半角；结构标点默认开 | W3/T8，T 下一组合，系统 Caps Lock 不被替代 | 中英分别实测、URL 等半角、失焦、组合中切换 |
| input.aux-on / aux-trigger / aux-annotation / aux-empty / aux-manage / aux-status / aux-hint | P1704–31 辅助码开关、触发键、注释、空段、转词库页、状态和说明；不用隐藏的内置笔画按钮 | W5/T9，装载与行为区分 | 选项与真实导入词表联动，撤销与坏文件 |
| input.page-keys | Windows 范围明列的翻页键，不对应 Mac 独立设置行 | W3/T8，T 下一组合 | 翻页键选项和越界；不得改变原始 Enter |
| input.apply / apply-status | P1681–84 应用输入设置与失败状态；即时单项与应用草稿不可混写 | W3/T7–9，独立的 TSF 发布状态 | 草稿未保存、失败、离线快照仅凭读取证据标示生效 |
| fuzzy.z-zh / c-ch / s-sh / n-l / f-h / r-l | P1166–69 声母逐项开关，默认均关（C90–95） | W3/T8，T 下一组合 | 逐项候选与勾选回读 |
| fuzzy.an-ang / en-eng / in-ing / ian-iang / uan-uang / availability / status | P1170–81 韵母逐项默认关，随后可用性及状态 | W3/T8，T 下一组合 | 引擎可用与降级；状态不误报 |
| cloud.master / speed / speed-hint | P950–54 AI 总开关默认关、响应速度默认快速、说明 | W5，即时撤销发送资格；T 不接云 | draft/保存失败/取消在途，无凭据日志 |
| cloud.l2 / provider / slots / ai-save / ai-status | P955–61 L2 默认关、本地或云端、1/2 槽默认 2、保存、结果 | W5，保持既有云授权与发送门 | 未授权不发、成功回读、草稿切页保留 |
| cloud.l3 / l3-status | P962–65 独立同意默认关及状态 | W5，仅已批准自有输出证明；T 禁止 | 资格和撤销回归 |
| cloud.endpoint / model / key / key-hint / cloud-save / cloud-status | P966–74 第三方端点、模型、API key 与说明；显式保存和状态 | W5，全部持久化成功才更新发送快照 | 保存失败关闭、掩码和键盘编辑 |
| voice.enable / hotkey / hotkey-hint / hotkey-status / key-actions | P1452–55 启用、按住快捷键录制，Esc 取消，冲突与操作 | W6 前台；Fn/Globe 与系统监听是平台差异 | 聚焦可用、失焦立即停止、键盘与读屏 |
| voice.dismiss / locale / model-status / download / permission-status / permissions | P1455–57 胶囊停留、可选语言、模型状态/下载、权限状态与系统设置 | W6/O6，按真实设备、语言及模型状态提供，未支持不伪装 | 真实下载、权限拒绝、无设备、回读 |
| voice.refine / route / privacy / cloud-link | P1458 精修、路由、隐私说明、转云服务 | W6 复用云授权；T 不采集、不插入 | 默认不送出，撤销取消，明确确认才写 Workbench |
| dict.base / import-base / export-base / base-hint | P1192–95 单基础词库，导入、导出当前、说明 | W5/T9，T 重激活资源；应用与失败分离 | 单选、取消/覆盖确认、包内无词库 |
| dict.extension / import-ext / export-ext / ext-hint | P1196–98 扩展零到多个、仅导出已启用、空闲热加载 | W5/T9，T 重激活，撤销不得继续开新组合 | 多选、并发更新、禁用、失败保留 |
| dict.aux / aux-rule / aux-compat / aux-import / aux-remove / aux-status / aux-license | P1199–1204 单辅助资源，组词规则、导入兼容性、导入/移除、状态、授权说明 | W5/T9，T 重激活且有效撤销即时阻断旧资源新组合 | 坏文件、原有当前组合、已禁用词表、授权说明 |
| dict.checks / auto / check / download / ignore / rollback / update-status | P1205，D8–13 自动检查、自动下载并空闲更新、四操作及状态 | W5/T9，真实 HTTPS 渠道独立于发布安装 | 无渠道如实标示；失败/忽略/回退不误报 |
| dict.status / path / source / availability | P1206–09 操作状态、当前基础路径、来源和可用性 | W5/T9，区分待应用和有效资源 | 观察真实路径及文件不可用；Windows 详细诊断可作为附加内容 |
| stats.today / recent7 / total | S23、53–55 汉字/中文词/英文词/上屏次数表格 | W4，Core 当天/7 日/累计快照，不收 T 数据 | 跨日、已验证上屏、无数据不伪造 |
| stats.books / first-date / active-days / vocabulary / cefr / local-data | S24–27、68–87 概览折算、首日与活跃天数、见过/看熟/上屏/直接打出/本周新见、词表等级与本机数据 | W4，缺等级词表或统计不可用时明确显示 | 可用、空、不可用三态截屏；真实目录和占用 |
| advanced.file / directory / open-status / reload-hint / tuning | P1220–32 文件位置、打开配置与数据目录、状态、手动编辑刷新说明、调优不可用 | W3/O3，仅两个真实位置，不能传任意路径 | 打开正确隔离目录，路径不存在和系统打开失败 |
| about.version / license / update | P1235–39，P364–67 版本/build、许可、更新不可用 | W3 包版本、真实许可、无假更新 | 对照包版本和许可，截图 |

## 跨页与平台证据

- 任务 2：macOS `PreferencesLayout.swift:10–28` 对应 200 左栏、30 行；内容宽度最大 520、列 110/10、24 最小行、8 行距、16 组距、15/13 标题、内边距 20。验证 820×600 和 780×540，浅/深主题、滚动到底、焦点、页间确认失效而 AI 草稿保留。
- macOS：已在实机通过 Accessibility 核对十页顺序与左右栏尺寸；未取得以 `b259d0ce`（或确认 UI 等效版本）运行的窗口原图。Windows 结果不能充作源参考。
- Windows NSH：已装包十页 UIA 导航及原生键盘专项已验；两种尺寸的明暗主题仅无头验。真实读屏及原生跨 DPI、跨主题逐页截图未验。
- Windows TSF：已装 DLL 在 Notepad、Edge 普通字段的全拼候选/空格上屏已验。Edge 的竖排、显示拼音、原码回车、扩展撤销/重新激活、失焦/只读/密码场景已验；其余行不由冒烟测试推定。构建哈希、证据范围与性能样本见[验收记录](2026-11-25-windows-macos-preferences-parity.md)。
- Windows 扩展：离线发布失败/重试、启用 Workbench 历史的独立同意、系统麦克风操作与输入法候选按键不作为 macOS 渲染基准。实体设备相关差异不以无头或输入注入覆盖。
