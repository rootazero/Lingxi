# Windows TSF 系统输入法实施计划

> **For agentic workers:** 设计与方案批准后，使用 `superpowers:executing-plans`，或在用户选择委派后使用 `superpowers:subagent-driven-development`，逐项执行。以下为待审计划，不授权直接写产品代码或修改系统注册状态。

**目标：** 安装 `lingxi` 后，在原生 x64 Windows 11 上能通过 `Win+Space` 切到灵犀，在真实外部应用中输入拼音、选词上屏，并能干净卸载。

**架构：** 推荐 Windows 专属 TSF in-proc DLL 负责系统输入，现有 NSH `lingxi.exe` 继续负责设置、词库管理和输入预览，不作为跨 App 输入代理。复用 `core/` 引擎与本地词库契约，不把整个 Workbench 宿主、AI、语音或联网更新器加载到宿主进程。

**技术：** Rust、Windows SDK / `windows`、COM / TSF、Inno Setup、当前 Windows 机器。
**设计门：** 下一会话先产出 `docs/superpowers/specs/<date>-windows-tsf-ime-design.md` 并获用户批准，再冻结本计划的接口与验证命令。既有 [Windows UI 对齐设计](../specs/2026-11-22-windows-ui-alignment-design.md)明确不含 TSF，不可当作本功能的设计批准。

## 范围与硬约束

- 首版候选框按下文 macOS 截图验收，不照搬 Cocoa 或 NSH 窗口。先支持拼音 L1；双拼和其余既有配置是否随首版交付由 spec 明确，不静默冒称支持。无跨 App AI、纠错、语音、剪贴板、全局键盘钩子或模拟按键；不改 macOS、Linux、Android。
- 应用继续叫 `lingxi`，保留已发布给本机的安装身份 `dev.nsh.lingxi.desktop`；配置、词库和学习仍归各 Windows 用户。首版 TSF 只在「所有用户」安装中提供；「仅当前用户」保留桌面应用并明确不提供系统输入法，不能偷偷提权或注册失败后仍宣称成功。安装 TSF 即自动为发起安装的交互账户追加 profile，不另行询问，不更改默认输入法，也不替用户切换。
- 只读打开当前用户 `%APPDATA%/Lingxi/dict` 下已安装的兼容词库；不从安装包内置、不在按键/TSF 回调中下载。TIP 不写学习、输入历史或诊断内容。明确敏感（包括 `IS_PRIVATE`）、安全模式、禁用/只读或编辑权限不明直通；无字段用途标注但已核实可写的目标只走纯离线 L1，详见设计 §4。资源快照在激活周期内固定，不读取带凭据的 `config.json`。
- 不读取应用历史文本，不在安全输入或隐私状态无法判定时接管；资源不可用、编辑会话被拒绝或原目标失效时，撤销本轮组合并停止写入，后续按键不再吞。在已经消费的按键上不得通过模拟输入补发；按键转发和失败恢复须在真实应用验收。
- x64 原生宿主只是一条工程验收路径：x86 进程、ARM64、AppContainer、登录/安全桌面、远程会话不默认宣称支持。候选 UI 在 TSF UI-less 模式遵守宿主选择；若宿主不展示候选也不允许自绘，则不在不可见状态下接管输入。公开发布前按目标 Windows / 宿主类型验证签名和代码完整性；无签名诊断包不是正式交付。

## 候选框设计参考

视觉源：用户提供的候选条参考截图（不随仓库分发；若当前会话无图，先请用户补图，不用近似图冒称验收）。参考画面：上方左侧 `nihao` 配短下划线；下方横向圆角条，序号弱化，首选 `1 你好` 蓝底白字，尾部有细分隔和向下展开入口。截图是 @2x，不能照抄像素。Emoji 是示例，不构成词库范围要求。

跟随**当前组合**的屏幕位置，保持宿主焦点，不重复显示组合拼音：若宿主本身呈现内联组合，在可读性不受损时只显示候选条；在受支持的浮动组合路径提供截图所示上拼音下候选。该差异由设计确认。屏幕边缘可翻转或约束位置；焦点切换、组合结束和失效布局立即隐藏。展开入口必须有真实行为和无障碍名称；紧凑布局可分页，不伪造空按钮。保留候选顺序，选择按候选身份与当前组合版本校验。

## 文件边界（待设计冻结）

| 路径 | 职责 |
| --- | --- |
| `platform-only/windows/tsf/Cargo.toml` 与 `src/lib.rs`（拟建） | Windows 专属 DLL、COM 类工厂、生命周期；不依赖 NSH |
| `platform-only/windows/tsf/src/input.rs`、`composition.rs`、`candidate_ui.rs`（拟建） | 按键路由与 L1 会话、目标绑定的 TSF 编辑、候选 UI/定位 |
| `platform-only/windows/src/{desktop,resources,distribution,ffi_host}.rs` | 现有本地词库和引擎接口参考；只提取确需共享的只读解析或 L1 初始化，不把 `create_user_host` 原样搬入 DLL |
| `nsh/desktop/scripts/{build-windows,configure-windows-installer}.ps1` 与 `platform-only/windows/README.md` | 验证、打包、安装范围、卸载与已支持平台指引 |
| `docs/superpowers/verification/<date>-windows-tsf-ime.md` | 原生应用、安装生命周期、隐私、视觉、延迟的验收证据 |

## 实施任务

### 0. 冻结设计与搭建原生验证台

- [ ] 在当前机器记录 OS/build、x64 目标应用、现有安装与输入法状态、签名工具和许可；确认实际参考图可访问。保留现有未提交改动；不复制真实配置或凭据到测试目录。
- [ ] 对照 Microsoft 的 [IME requirements](https://learn.microsoft.com/en-us/windows/apps/design/input/input-method-editor-requirements)、[RegisterProfile](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfinputprocessorprofilemgr-registerprofile)、[RegisterCategory](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcategorymgr-registercategory)、[RequestEditSession](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nf-msctf-itfcontext-requesteditsession) 和 [ITfUIElementMgr](https://learn.microsoft.com/en-us/windows/win32/api/msctf/nn-msctf-itfuielementmgr)。冻结 COM/语言 profile 身份、x64 宿主白名单式验收范围、TSF 安全输入判断、组合显示策略、资源初始化预算与安装回滚顺序。记录需要实测而非猜测的项目。
- [ ] 获用户批准设计与执行方式后补齐每项确切文件、接口和红/绿命令。涉及系统安装、提权、注册或卸载，在当前 Windows 机器按用户授权操作。初始证据：当前安装包不注册 TSF，`Win+Space` 无灵犀。

### 1. 真实 TSF 加载与生命周期

- [ ] 先写验证：记录当前机器注册前无灵犀 TSF profile 的基线；机器注册后为发起安装的交互账户自动添加，不询问、不改默认；中文（简体）可选「灵犀」，切换后实际应用激活正确架构的 DLL，而不是仅有注册项；空壳不拦截任何按键。撤销注册后列表无残留，其他输入法不变。
- [ ] 实现最小 COM 类工厂与 TIP，注册键盘类别和稳定语言 profile；生命周期成对释放订阅与对象。重复激活、切换与注销后无重复 profile 或回调。DLL 装载入口不做词库/网络 I/O。不自动改默认输入法。
- [ ] 在真实 `Win+Space`、记事本与 Edge 普通编辑框复验，记录加载、停用和回滚证据。此阶段不宣称可打字。

### 2. 复用 L1，完成组合和一次上屏

- [ ] 先写失败用例：`nihao` 产生「你好」，空格与数字可选择，撤销/退格按键盘规范，普通快捷键和没有组合时的非接管键交还宿主。词库缺失、文件损坏或校验未完成时不接管；敏感或未知目标不接管、不记录输入。
- [ ] 在 TSF 会话中调用共享 L1 引擎，挂接键盘和焦点生命周期；预检不推进引擎。以 context/组合版本绑定编辑，分别检查编辑请求结果和会话结果。异步迟到、切换窗口、Esc、拒绝编辑、停用不得造成双上屏、写入另一个焦点或残留组合。组合更新和提交都用 TSF，不用跨应用注入兜底。
- [ ] 跑可重复的逻辑测试，再在记事本和 Edge 纯文本框用中英切换、连续选词、拒绝编辑/切焦点、浏览器密码框验证。另验证目标失效后下一个按键由宿主正常接收；记录无真实密码的证据。

### 3. 跟随光标的候选框

- [ ] 先写快照/行为测试：拼音、选中项、序号、翻页/展开、缩放与屏幕边缘；旧候选点击或异步布局结果不得作用在新组合。宿主接管 UI 时无第二个候选窗；无可用定位时不沿用旧光标位置。
- [ ] 使用 TSF 提供的范围几何，并遵守 UIElement 显示协议；候选不抢焦点。用 DPI 感知的 Windows 控件实现截图层级、系统浅深色与高对比度回退，保留可访问名称、键盘与鼠标选择。NSH 桌面预览不作为系统候选框验收替代品。
- [ ] 在两外部应用截图，对照参考图；验证 100%/150% 缩放、双屏或明确记录未覆盖、窗口移动与底部翻转、焦点切换、读屏和实体键盘。测量按键与候选首次可见 P50/P95/P99；项目基线分别为按键 P95 ≤ 5 ms、L1 首次候选可见 P95 ≤ 20 ms，不达标如实记录。

### 4. 安装、升级与卸载

- [ ] 先写失败用例：缺少/架构错误的 TSF DLL、部分注册失败或同范围升级失败时构建/安装明确失败且没有新坏条目。另测仅当前用户保持桌面功能、切换范围不会误删其它范围的安装或 profile。测试卸载保留配置、学习和词库。
- [ ] 接入 `lingxi-setup.exe` 与 Inno 两范围流程，按设计只在批准的安装范围登记系统组件。安装时自动为发起安装的交互账户追加灵犀（不额外确认、不改默认、不自动切换）；卸载只移除灵犀自己的输入法条目、注册项与组件。验证不同管理员凭据提权时不写错账户。DLL 被应用占用时按安全流程关闭/延后，不静默留坏注册或强杀无关进程。无已发布 HTTPS 词库渠道仍不绕过正式发布门。
- [ ] 在当前机器用无既有灵犀 TSF profile 的基线跑所有用户安装、真实切换/打字、同范围升级、卸载、仅当前用户安装、安装失败回滚。重开宿主应用后复验，保存非敏感日志。绿测与截图不能代替真实安装/卸载。公开发布前独立确认签名、支持矩阵和正式词库渠道。

## Review Focus（对应验收）

1. Profile 可见但 DLL 从未激活 → 任务 1 用真实 x64 外部应用证明加载。
2. 密码框、未知目标、词库失效 → 任务 2 验证不接管，不发送或记录。
3. 焦点更替、编辑会话拒绝、迟到事件 → 任务 2 验证空残留、无跨目标写入及无重复提交。
4. UI-less、屏幕边缘与高 DPI → 任务 3 验证不重复弹窗、窗口与当前组合一致。
5. 旧桌面安装、占用 DLL、升级或注册中断 → 任务 4 验证原安装和数据不丢、无孤儿 profile。

完成定义：任务 1–4 都有真实证据，至少两款独立外部 x64 应用可切换并完成候选上屏；安装、升级、失败回滚和卸载走通；截图对齐验收通过。未执行的宿主/架构/硬件或正式签名验证逐项列出，不计作已通过。
