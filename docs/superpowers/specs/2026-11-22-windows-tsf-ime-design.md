# Windows TSF 系统输入法设计

**状态：用户已确认 §8 的首版安装与产品范围；可行性待证。** 这不是安装、注册、实现或发布授权。先按[本机验证方案](../plans/2026-11-22-windows-tsf-validation.md)在当前 Windows 机器直接构建和验证；[实施纲要](../plans/2026-11-22-windows-tsf-ime.md)为后续工作索引，关键实验有结果后再冻结产品接口和实施命令。

## 1. 用户验收与首版边界

在干净的原生 x64 Windows 11 上，用「所有用户」安装 `lingxi`；保留现有默认输入法。用户自行 `Win+Space` 选「灵犀」。分别在记事本普通编辑区和 Edge 本地测试页的普通文本框输入 `nihao`，看见候选，明确选择「你好」，目标字段只新增一份 `你好`，无残留 `nihao`、无第二次插入。再切到别的输入法、卸载，Win+Space 和系统键盘列表均无「灵犀」，原有其他输入法与用户数据不受损。若系统要求重开应用、注销或重启才能完成，须记录发生的步骤；不得用重启后的截图掩盖此前残留。

这两款应用是**待证明**的范围，而不是当前支持声明。记录实际编辑宿主、版本、进程架构和容器状态；特别是 Edge 不以浏览器主进程的属性代替实际承载 TSF 的进程。x86/WOW64、ARM64（含模拟）、容器、登录/安全桌面、远程会话不在首版验收矩阵。NSH 设置与 `Ctrl+Shift+P` 继续独立；[既有 UI 对齐设计](2026-11-22-windows-ui-alignment-design.md)不承担 TSF 验收。

- **仅全拼 L1。** 支持普通拼音组合、退格、Esc、当前候选空格/数字选择、已有候选逐项选择与翻页，以及有组合时按 Enter 原样提交 `raw_input`（不是 `display_pinyin`）；完整按键取舍对照[键盘规范 §5–6](../plans/2026-10-20-keyboard-input-v2-spec.md)。英文直通用系统输入法切换作为首版明确路径；不将工作台 Shift/Caps 自定义、双拼布局或其他首版未接入的设置暗示为 TSF 已生效。无组合时非拼音键、系统快捷键、修饰键及未支持布局按宿主原行为处理，不假定物理扫描码就是拉丁字母。若真实输入要求额外按键路径，在冻结实施计划前明确列出，不隐式承诺。
- 原首版不做跨 App AI/L2/L3/L4、语音、剪贴板、联想学习、全局按键钩子、模拟按键、跨 App 文本抓取或其他平台改动。仅候选布局与明确证明字段的本地 L2 窄例外已由[后续设计](2026-11-25-windows-tsf-candidate-layout-local-l2-design.md)批准，未实施、未验收；其余禁令及编辑安全门不变。不把设置页或预览当作系统输入证据。

## 2. 选型与模块边界

| 方案 | 收益 | 成本与取舍 |
| --- | --- | --- |
| **独立的进程内 TSF DLL + 本地 L1（推荐）** | 不依赖 `lingxi.exe` 在线；保留共享引擎；可在真实 TSF edit session 内完成写入 | DLL 在宿主地址空间运行，崩溃可影响宿主；多个进程会各有冷加载/内存成本；同步编辑、沙箱和 DLL 生命周期必须逐宿主验证 |
| TSF 薄 DLL + 桌面进程或 broker 提供 L1 | 词库缓存集中，L1 有进程隔离 | 仍需 in-proc COM 生命周期；新增 IPC、宿主冷启动、超时与隐私边界；容易把按键被消费与实际写入拆开。只在独立 DLL 被可量化的内存或装载门槛阻断后重新评审 |

工作台/键盘钩子不是替代方案：它不等同于系统 profile 和 TSF 拥有的编辑权限。首版也不投资自建第二个语言引擎。拟在 `platform-only/windows/tsf/` 放 Windows 专属 Rust `cdylib`、TSF 目标生命周期及原生候选 UI。依照[平台边界](../../architecture/platform-boundary.md)，Windows COM、几何、打包都不进 `core/`；只复用共享 L1、发布目录/词库协议和必要的只读装载逻辑。现有 `platform-only/windows/src/desktop.rs::create_user_host` 与 `platform-only/windows/src/ffi_host.rs` 是行为参考，不直接整体引入；后者当前还接学习、配置与 L2。用最小依赖审计证明 DLL 不携带 NSH、云发送或更新器。最终共享入口由验证后的实施计划确定，不先冻结新的公共 ABI。

```text
用户选「灵犀」 → Windows TSF → 外部宿主内的 TIP DLL（按目标维护会话）
                                ├─ 共享 L1 ← 当前用户只读词库快照
                                ├─ TSF edit session → 当前宿主自己的组合范围
                                └─ TSF UIElement / 不夺焦原生候选窗口
lingxi.exe → 设置、用户主动管理词库 → 发布新的本地快照
        DLL 不依赖 lingxi.exe 运行，仅在用户点选「灵犀偏好设置」时启动它（2026-12-30 修订）
```

## 3. COM、profile 与安装所有权

- **装载。** 机器范围安装原生 x64 DLL，固定安装目录在 `%ProgramFiles%/lingxi` 下，标准用户不可写；原生 64 位视图登记稳定的 CLSID、绝对 `InprocServer32` 路径和与实现一致的 apartment 模型（不盲报 `Both`）。稳定独立的 TSF profile GUID、简体中文 `zh-CN`/`0x0804`、描述「灵犀」、程序目录内图标，版本升级不换身份；不与 NSH AppId `dev.nsh.lingxi.desktop` 合并。用受支持 TSF API 注册精确 profile 和键盘类别；只声明已经实现的 capability，不先宣告安全模式、COM-less 或 UI-less 兼容。**2026-12-30 修订：** 除键盘类别外，另登记 `GUID_TFCAT_TIPCAP_IMMERSIVESUPPORT` 与 `GUID_TFCAT_TIPCAP_SYSTRAYSUPPORT`，前者供系统判定输入法与新式宿主及输入指示器兼容，后者对应任务栏模式图标与菜单。登记不等于能在 AppContainer 内输入：读不到当前用户词库时仍按 §6 直通。以真实宿主加载证明类别及签名组合，不以 Registry/注册成功推断。
- **所有者与配对。** COM 类工厂、实例和异步工作与 DLL 生命周期绑定；装载入口不启动线程、不初始化 TSF、不读资源。TIP 激活绑定所属线程/目标并订阅，停用成对解除 key、focus、layout、composition、UI 订阅和窗口；晚到任务只能释放资源或无害退出。任何后台加载不携带 TSF 接口；不得在宿主回调阻塞等待。反复切换、停用、宿主关闭后无重复回调、悬挂引用或卸载后回调。COM 边界不传播 Rust panic，错误封闭到本 TIP。
- **两种安装范围（已确认）。** 保留现有向导；默认「所有用户」并在选项旁写明需要管理员权限、安装系统输入法；「仅当前用户」仍可使用设置和输入预览，**不注册 TSF，Win+Space 不出现灵犀**，不尝试以 HKCU COM 作为替代。**安装输入法就自动添加，不提供额外的启用选项。** 所有用户安装登记机器 profile 后，在发起安装的交互账户中追加灵犀自己的输入法条目，已存在则不重复；即使为安装输入了其他管理员的凭据，也不写入该管理员的账户。保留原语言、其他输入法及其顺序，不改变默认输入法，不代替用户切换。安装成功须验证当前账户确实已添加；失败按安装失败处理，不以「去设置手动添加」代替。其他已存在、未来新建账户不由安装器越权修改；系统登记与其各自的启用状态分开验证。简体中文语言尚未添加时如何满足自动添加且不改变首选语言，须实测后确定，不静默改语言。
- **安装/升级/卸载。** 校验文件、架构、签名与范围后才登记。**2026-12-30 修订：** 已安装 TSF 的机器升级在 `activate-tsf` 幂等补登记，提交前读回三项，不重新登记 profile。原子替换 `journal.xml` 记录未开始、同步中（原掩码）和已同步（本次实际新增掩码）。助手确认未写入或已完整回滚时重置为未开始，自身回滚失败则保留恢复目录并阻断。中断于同步中仅在读回等于原掩码时继续恢复。恢复仅逆序撤销已记录的新增位并确认其消失，保留其他位，重复恢复仍安全；归属不明时保留现场并阻断。安装登记失败同样保留已有类别，卸载先撤销类别并读回，再删除 profile、服务与 COM 注册。撤销类别或读回失败时补回本次已撤销位并报错，保留 profile。重试时仅跳过查询确认已不存在的登记。仅卸载接受 profile 缺失而 COM server 仍在，须核对安装账户、值类型、线程模型、DLL 路径、重解析点与权限。安装和升级仍要求完整配对。用已安装清单跟踪归属及完成步骤，失败逆序撤销本次新增；同范围升级出错恢复上一完整可用版本或明确阻断现场继续，不能留下指向缺文件的 profile。跨范围迁移首版不就地做：检测到另一范围先阻断并指引正常卸载，存量同范围旧桌面版本、注册冲突与多用户实际检测方式先实验。卸载只移除灵犀自己的用户输入法条目，并精确撤销自己登记的 profile/类别，再撤 COM 与负载；仅当前用户版不碰机器登记。验证已停用的旧进程无输入回调；文件被宿主占用时提示用户切离/关闭并有明确完成状态，必要时使用 Windows 支持的延迟文件清理，不强杀无关进程、不将仍可选的失效 profile 报成成功。配置、学习、词库留在用户目录；先查切换器、语言设置和两个用户，再查 DLL 清理（与注册清理分别记证据）。
- **签名门。** 微软[第三方 IME 要求](https://learn.microsoft.com/en-us/windows/apps/develop/input/input-method-editors#requirements-for-imes)明确要求签名与正确 TSF flags。正式包签名并校验 x64 DLL、系统安装器以及如有的提权注册助手，保留签名链和时间戳验证记录；不把签名工具存在或安装器签名当成 DLL 获准装载。获授权的测试签名只证明当前机器在记录的信任与策略下的行为，不替代生产签名验收；不放宽主机安全策略，也不用无签名桌面诊断包冒充生产验证。微软[兼容/AppContainer 指引](https://learn.microsoft.com/en-us/windows/apps/design/input/input-method-editor-requirements)另有资源访问要求；若两目标实际落在受限宿主或正式发布政策要求超出当前范围，记录阻断，另评审，不扩大词库 ACL、不绕过沙箱。

## 4. 目标、组合与一次提交

**编辑权限必须有正向证据；离线 L1 不把字段未标注当成安全证明。** 激活的灵犀 profile、当前线程的 TSF 文档/顶层 context 仍是焦点、输入未禁用、非安全模式、有效的可写编辑目标、可用本地 L1，以及本轮必要的界面/几何。目标身份绑定到文档/context、所属 view/窗口、拥有的组合及单调 epoch，不以应用名或 HWND 单独认证。首版只从折叠选区开始，不覆盖用户选中的既有文字；仅允许为定位和状态读取选择、属性和几何，不读宿主历史/周围文本，不做 UIA/DOM 抓取。系统或字段明确标注为隐私/密码/PIN/验证码/支付等敏感用途、安全模式、键盘禁用、空 context、只读或无焦点的目标一律直通；不能确认编辑权限或读取关键状态失败时也直通。

**已批准的窄边界：** 缺少字段语义标注（包括 `IS_DEFAULT`）但编辑目标经核实的输入只允许临时组合、纯离线候选和写入自有组合；不发送、不调用 AI、不记录、不学习。未标注的合成验证码/支付与普通文本框可得到相同的离线行为，不能声称已识别为非敏感；该行为不能授权任何 AI 路径、历史读取、持久化或其他较敏感能力。用本地合成页面对照；标签只用于离线核对，不是 TIP 的运行时信号。

```text
未接管（默认直通） → 目标与资源就绪 → 试同步 edit session
  无编辑授权 / 目标或 UI 不成立 → 未修改、按键交还
  创建并写自己的 TSF 组合 → 组合中（目标 + epoch + 候选版本）
      更新/翻页 → 发布同一版本模型；不按旧索引写入
      确认 → 单次替换既有组合范围 → 结束组合 → 未接管
      取消/失效 → 立即关闭候选并吊销动作 → 只清理原组合 → 未接管
```

- **事件与权限。** `OnTestKey*` 只作可重复预测，不改 L1、不写文档、不开始组合；实际 `OnKey*` 初始为未消费。需要改文档的动作只在原 context 的 `TF_ES_SYNC | TF_ES_READWRITE` 会话内，使用回调的编辑 cookie。分别处理 `RequestEditSession` 外层 HRESULT、`phrSession` 与回调记录的写入事实；同步锁拒绝（包括 `TF_E_SYNCHRONOUS`）、回调未执行、目标已换且尚未写入，不吞当前键、不排迟到提交、不模拟补发。模型键操作先得到可放弃的下一个状态，文档成功才发布；候选/UI 的宿主回调可重入，跨系统调用前后核验 epoch，不持有会在重入中死锁的锁。KeyUp 不新增输出；单独验证宿主事件配对和快捷键。
- **提交。** 仅写自己的仍有效 TSF 组合范围，用选中的候选身份和版本验证动作，一次替换该范围并结束组合；不用第二条插入路径「补偿」。空格、编号、鼠标或宿主选词回调共用单一提交闸门；在 mutating call 前占用该动作，成功了的文字写入即为不可重试边界，即使后续收尾失败也不再写一次。并发或重入的旧确认无效。若明确无写入，交还该键；若本键已写或结果不可判定，不将该键再次送给宿主以规避双上屏，封闭当前组合、仅记无文本错误并让后续键直通。不承诺追回已经消费的键，不把“API 失败”自动解释为“无副作用”。用测试宿主可观察的文本突变与最终结果验证这一分支。
- **取消与失效。** Esc 对自己的组合执行取消而不是提交；焦点/selection 跨出、外部修改、profile 切换、宿主终止组合、非申明的隐私状态变化或无法维持 UI 时先吊销旧 epoch、隐藏 UI、丢弃候选动作。仅在仍能证明是**原目标、自有范围**且获编辑许可时清除自产临时内容并结束组合。允许目标绑定的延迟清理，不允许异步补交候选、不写新焦点，拒绝清理时不猜测范围或覆盖外部修改。`EndComposition` 不是撤销文本；无残留须实测，不可在先前失败时声称保证。若支持宿主拒绝清理而留下临时文本，列为发布阻断，复现并解决后才能纳入支持。对不接管的键，另验宿主收到键，不会隐式提交旧候选或留下第二段文本。

## 5. 候选 UI：优先内联，浮动需独立证明

视觉参考：已直接打开 `用户提供的 CleanShot 截图`（不入库）。保留层级，而不是复刻物理像素：

```text
nihao       ← 宿主内联组合；仅经验证的浮动路径改由浮窗绘制，下划线
─────
╭─ [1 你好]   2 …   3 …   4 …  │  ⌄ ─╮
╰─────────────────────────────────────╯
```

- **首版验收走内联。** 支持宿主在文档中呈现带 TSF 显示属性的组合时，原生浮窗只画横向圆角候选条。只有独立实验能证明某目标允许浮动、宿主不绘制拼音、且有有效 caret 与 TSF 组合语义时，才启用浮动拼音层（上方原样拼音与下划线、下方候选）；不能用宿主名单、几何为空或 UI-less 推断“未内联”。没证明则该路径保持关闭，不承诺首版有第二种产品模式。
- **显示权与位置。** 经 `ITfUIElementMgr::BeginUIElement` 协商，`pbShow = FALSE` 时不自绘；`ITfCandidateListUIElement` 采用同一候选快照，配对 Begin/Update/End。宿主 *可能* 绘制不是已经绘制：首版不接管未验证的 host-rendered 路径；若宿主不显示又禁自绘，禁止盲打。开始组合前验证当前 caret 锚点与显示路径，组合中从当前 view 按合适的读锁用 `GetTextExt` 取自有组合范围屏幕几何。`TF/TS` 布局失败、无有效可见矩形、焦点不符时隐藏，不用鼠标位置或旧范围凑数；布局更新重新验证 epoch 和 viewport 后才能恢复。区分当前组合有效但裁剪与完全不可见；按显示器工作区翻转/约束位置、遵从当前宿主/DPI 上下文，不改变宿主进程 DPI awareness。
- **操作与视觉。** 首选蓝底白字、弱化但可辨的编号、尾部细分隔、可工作的展开入口；无下一页/展开内容不画无效按钮。键盘可选、翻页、展开，鼠标选词不夺宿主焦点；新旧 UI 共用候选版本校验。提供候选列表、选中项、展开名称/状态等可访问语义，支持高对比度替代色与浅深色；读屏、100%/150% 缩放、贴边/窗口移动和多屏分列验收。不复制截图中的 emoji 或假造候选。
- **任务栏模式图标与菜单（2026-12-30 修订）。** 激活期间以 `GUID_LBI_INPUTMODE` 提供黑白「中／英」图标：左键切换中英文，右键弹出「切换到英文／中文」与「灵犀偏好设置…」。有未完成组合时不切换，与切换键一致。没有可用词库时仍显示图标并可打开设置，切换项置灰；安全输入与 COM-less 激活不显示。无可用菜单宿主时返回失败，不代选菜单命令。菜单返回时，设置命令只复核按钮仍属同一次有效激活，焦点变化或暂时无法读取焦点不影响执行。切换命令还须菜单宿主、目标 epoch 和模式一致，且前后均可切换。前台窗口不参与命令判定。仅明确选择设置后，普通权限宿主可前置与安装目录内 `lingxi.exe` 路径一致的进程窗口或启动该程序；提权、受限、身份检查或前置失败时明确提示。图标或菜单失败不影响输入。
- **候选框像素（2026-12-30 修订）。** 候选窗口自身固定为按显示器感知（Per-Monitor V2），首次定位、布局刷新与选词前复核统一在读取光标矩形时换算为物理像素，缩小时有效光标至少保留一个物理像素，仍严格校验候选版本和锚点；临时切换线程 DPI 上下文失败时不创建或发布候选窗口，不在错误上下文回调宿主，退出时恢复线程原值，不改变宿主进程的 DPI 感知，避免宿主不感知 DPI 时被系统按位图拉伸。

## 6. 每用户词库与无 I/O 按键路径

通过当前登录用户自己的 Roaming AppData 打开 `%APPDATA%/Lingxi/dict`；只读使用兼容的已安装 base/extension/auxiliary 布局与 active 快照，按[独立分发设计](2026-11-13-dictionary-distribution-design.md)和 `core/crates/dict/src/distribution.rs` 验证发布清单、路径与文件兼容性。在非按键且不阻塞宿主回调的加载阶段预检并持有不可变资源，完成前直通；目标不安全时不进入 L1。缺失/损坏/不兼容或 AppData 不可读时不接管，不兜底读另一用户、开发目录或应用内字典，不延迟补发之前的按键。

首版同一 L1 资源快照固定到一个 TIP 激活周期；新激活重新解析 active（拒绝不可用快照），不在组合中热切换。实测桌面应用同一时间更新/清理旧词库，确保已持快照不会再按路径读被替换版本；如果实现需要落盘句柄固定或全量加载，实测旧文件占用、宿主内存及更新交互，不悄悄在按键路径补加载。只读词库，不打开整个 `config.json`（含 API key），不写学习或用户目录，不在日志记录按键、候选、字段内容、用户路径或凭据。桌面应用仍管理资源；若首装没有词库，安装说明明确提示先通过桌面应用配置。本机已有词库用于回归，不等于正式 HTTPS 渠道可用；正式发布需真实已发布的渠道及干净用户首次装载端到端证据，禁用占位 URL、静默预置词库或输入路径联网。

**2026-12-30 修订。** 仅 `local-diagnostic` 构建在显式设置 `LINGXI_TSF_LOCAL_DIAGNOSTIC` 后记录本机诊断。沿激活、订阅、按键回调、编辑授权、锚点、候选登记和显示记录阶段、固定原因、必要状态与可用 HRESULT，不记录窗口类名、句柄、按键值、输入范围值、路径或文本。菜单仅记录右键、菜单宿主有无、前台与宿主的关系（空、同根或其他）、命令类别、动作或拒绝原因及设置启动结果。诊断不改变安全和权限判定。须在真实终端核对激活与首先失败的阶段，类别缺失仅为待验证假设。

## 7. 实验与放行证据

本轮实测仅为**只读基线**：当前 Windows 11 Pro build `28000`、AMD64；`Get-WinUserLanguageList` 当前只有 `zh-Hans-CN` 及非灵犀 GUID，`%APPDATA%/Lingxi/dict` 路径存在（未验证词库完好）。已在 Windows SDK 目录找到 `signtool.exe`（不在 PATH；未试签或验信任）。未安装、卸载、提权或改系统注册；没有实际 TSF 结果和外部应用候选截图。当前桌面负载一致性是交接起点，不在本轮重新核对。

| 门 | 批准后在当前 Windows 机器做什么 | 必须留的证据及阻断条件 |
| --- | --- | --- |
| **A：注册 ≠ 激活** | 用签名状态已知的空壳验证 COM/profile/category；依次运行所有用户安装、可见性、用户主动选择、停用、移除；空壳不吞键。两目标记录实际调用进程、架构、宿主版本、COM/激活/停用事件；签名/类别分开记录，验证机器登记后当前账户自动添加，默认/活动 TIP 不被安装改写。 | 注册前后 profile 清单与 Win+Space 画面、仅撤销本次变更的清理记录、两外部宿主合法加载日志、两类账户行为、签名/策略。可见但没加载、仅机器管理员可见、改变默认、只有关闭系统策略才可跑都不算通过。 |
| **B：字段门与编辑锁** | 先只观察元数据，比较记事本、Edge 普通文本和合成密码/PIN/只读/unknown、普通文本框实现的未标注合成验证码/支付字段；验证无标注仅进入离线 L1、明确敏感必直通，再测同步读写、Esc、焦点/文档/选区切换、拒绝锁与早结束、重入/双确认、未就绪和损坏词库。用可控测试宿主制造 `OnTestKey*` 预测接管后同步会话被拒且未写入、以及部分写入/收尾失败；在真实宿主验证自然路径。 | 两个真实外部应用中录 `Win+Space → nihao → 候选 → 你好`；对照目标原文/最终文本与观察到的变更，单次候选提交且无裸码。同步拒绝且未写入时，当前键由宿主恰好处理一次且无迟到写入；再验证下一键正常、无跨焦点写入、无合成秘密泄漏、无残留。有字段误判或无法支持同步路径则重新评审。 |
| **C：外部候选窗口** | 证明内联只显示一次、候选跟组合移动且不夺焦。验证 pbShow 拒绝、不可定位、旧点击、100%/150%、双屏/工作区、键盘/鼠标与读屏；浮动拼音另证，不用工作台截图。 | 两宿主截图及焦点/可访问性记录。空不可见 UI 不接管；分别测冷准备时间、按键处理与首个 L1 候选真正可见的 P50/P95/P99，记录样本数/设备/负载；目标按键 P95 ≤5 ms、候选 P95 ≤20 ms。由虚拟输入、实体键盘、实体机或读屏所得逐项标注。 |
| **D：安装生命周期** | 以本机无既有灵犀 TSF profile 的基线复验所有用户安装 → 选词 → 同范围升级 → 仍可用 → 卸载，以及仅当前用户、跨范围阻断、DLL 占用和分步注册失败/回滚。另用标准用户保留一个正在组合的旧 TIP，管理员在不同登录会话发起卸载，再回到保留的会话检查旧实例和切换器。 | 安装选项、升级前后稳定身份、故障回滚、卸载后 Win+Space/设置截屏与无孤儿登记；配置和词库保留。另一登录会话仍处理按键/上屏、仍有待关闭的活动组件，或无法完成此验证，不记作卸载已完成；可提示用户结束该会话并区分清理前后的证据。正式发布另验证生产信任链、目标策略与真实 HTTPS 字典首装。 |

不把实现逻辑测试、注册表项、UI 自动化片段或现有 NSH 工作台结果替代上面的真实宿主链路。测试记录拟放 `docs/superpowers/verification/`；每条标明 OS/build、宿主版本与架构、签名链、输入方式、实际使用的键盘与读屏。未测和失败不是通过。

## 8. 已确认的取舍与仍需授权的操作

1. **已确认：仅所有用户安装注册系统输入法。** 仅当前用户继续桌面功能，向导明确说明且不自动提权。所有用户安装自动为发起安装的账户添加灵犀，不再询问是否启用，不改默认、不替用户切换。机器级登记不等于替所有账户改语言列表。
2. **已确认：全拼、原生 x64 Windows 11、记事本与 Edge 普通文本框，内联优先。** 双拼、无法证明的浮动/host-rendered 路径与其他架构均不宣称。用户已批准无标注可写目标的纯离线 L1；字段显式敏感信号和编辑权限门不放宽。
3. **尚需确认：** 测试签名方式和 TSF 验证执行方式。只有前提齐备才执行系统操作；此文档不授予任何权限。

## 微软 API 事实源

- [IME 要求/数字签名](https://learn.microsoft.com/en-us/windows/apps/develop/input/input-method-editors#requirements-for-imes)、[IME 兼容与 AppContainer](https://learn.microsoft.com/en-us/windows/apps/design/input/input-method-editor-requirements)、[COM InprocServer32](https://learn.microsoft.com/en-us/windows/win32/com/inprocserver32)。
- [RegisterProfile](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfinputprocessorprofilemgr-registerprofile)、[UnregisterProfile](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfinputprocessorprofilemgr-unregisterprofile)、[RegisterCategory](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcategorymgr-registercategory)。API 的 `bEnabledByDefault` 与实际 Windows 11 用户列表呈现分别核验。
- [RequestEditSession](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcontext-requesteditsession)、[OnKeyDown](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfkeyeventsink-onkeydown)、[StartComposition](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcontextcomposition-startcomposition)。
- [TIP ActivateEx](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itftextinputprocessorex-activateex)、[预定义 compartments](https://learn.microsoft.com/en-us/windows/win32/tsf/predefined-compartments)、[InputScope（包含密码标志的限制）](https://learn.microsoft.com/en-us/windows/win32/api/inputscope/ne-inputscope-inputscope)。正向普通字段证明不是这些 API 对所有宿主的保证。
- [BeginUIElement](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfuielementmgr-beginuielement)、[ITfCandidateListUIElement](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nn-msctf-itfcandidatelistuielement)、[GetTextExt](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcontextview-gettextext)。
