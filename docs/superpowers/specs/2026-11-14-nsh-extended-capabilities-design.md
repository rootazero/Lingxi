# Windows NSH 扩展能力设计

日期：2026-11-14

状态：已批准。用户于 2026-11-14 选择“批准完整方案 (Recommended)”，包括 Windows 官方绑定、§7.5 的局部 L3 证明及治理补充，并授权按设计顺序继续 SDD。

工作区：`D:/Workspace/Lingxi/.worktrees/nsh-settings-parity`，分支 `nsh-settings-parity`。
实施基线：`913a17716004ae89a226b64c15d5dc475c2f34c1`；主工作区 main 保持不动。

## 1. 用户目标与交付定义

用户在前一批设置实施后要求继续完成英文/Emoji、模式与标点、平台键语义、词库及学习管理、AI/语音等，最后完成原生键盘验收。继续使用 SDD，每个有界实现任务由独立实现者完成，再由新鲜审查者检查规格和质量，修复后再进入下一项。不得 push、合并或删除现有分支/worktree。

本设计提出的交付目标是 **Windows NSH Workbench 内完整、真实的功能闭环**：候选与上屏、窗口内的模式/标点/快捷键、词库和学习管理、异步 AI、用户主动启动的语音输入。原生键盘验收放在全部功能之后，不把目前设置按钮 Tab/Space/Enter 失效当作已解决。

这是已批准的范围定义：不把“等”自动扩展为 TSF 注册、系统级输入法、跨 App 注入、账户、付费、安装签名或更新服务。若用户希望本轮直接交付系统输入法，须改变此设计；窗口内功能不能代称为跨 App 能力。

前一批五分类、真实选择阈值、未知配置字段保留、错误回值、page-local candidates 与绝对索引、raw/display pinyin、一次消费 commit 均为回归基线。前一批报告与原始证据保留，不改写成新批结果。

## 2. 已核实事实

| 事实 | 来源与意义 |
| --- | --- |
| 共享引擎已有英文 v2 与 Emoji v1 加载器及候选装配 | `core/crates/engine/src/english.rs`、`emoji.rs`、`candidates/assemble.rs`。英文资源为有版本头的六列 TSV，Emoji 为有版本头的两列 TSV；不是新增 `.lx` 格式。 |
| Windows 创建参数刻意禁用两者 | `platform-only/windows/src/ffi_host.rs` 传空路径和 0 标志；`resources.rs` 目前只校验 base/domain。不能只加开关。 |
| 当前 worktree 缺少正式英文/Emoji 资源与原始源缓存 | `core/data/out` 只有已复制的 base/domain；`core/data/raw` 不存在。它们是本地可用的 ignored 产物，不是已提交资源。 |
| 仓库已有离线资源生成器与源说明 | `core/tools/corpus/corpus/lexicon/{english,emoji}.py`、`core/tools/corpus/README.md`、`core/assets/emoji/README.md`。下载是显式构建操作，须记录来源、版本、哈希与许可。 |
| 英文/Emoji 路径和开关是创建参数，没有热更新 setter | `core/crates/ffi/include/lingxi_track_a.h`。不得假造运行时 setter，也不得让 UI 自己假定 host 已应用。 |
| 学习统计、清理和目录重载已有 ABI | `lx_host_learning_statistics`、`lx_host_clear_learning_statistics`、`lx_host_clear_personal_expressions`、`lx_host_reload_catalog` 等。用户词逐条 CRUD 没有现成公开 ABI。 |
| macOS 词库管理是文件库管理 | `apple/macos/Sources/HostSupport/DictionaryLibrary.swift` 支持基础库/扩展库导入、选用、启用、导出；不是用户词逐条编辑 API。 |
| AI 与语音 ABI 是协议和状态机 | `lingxi_track_b_ai.h`、`lingxi_voice_ffi.h` 不执行网络请求、采音或 ASR。平台服务必须真实存在。 |
| NSH 自带 Speech 不支持 Windows 系统识别 | 当前生成声明 `nsh/desktop/.nsh/types/nsh/index.d.ts:435` 起明确写 macOS/iOS 或 embedding provider，其他平台返回 unavailable。不能把调用 Speech.start 算成 Windows 语音完成。 |
| 当前机器有中文桌面识别器，但尚未验证识别链路 | 只读 `System.Speech.Recognition.SpeechRecognitionEngine.InstalledRecognizers()` 返回 `MS-2052-80-DESK`，Microsoft Speech Recognizer 8.0，`zh-CN`。没有创建识别会话或打开麦克风；这不是语音验收通过。 |
| NSH 的 Rust 桥支持 async 方法 | 已安装 `nsh-macros-0.5.0/src/class.rs` 包含 AsyncMethod/AsyncStatic；设计可使用其受支持的异步桥，无须定时拉取结果。具体对象借用与取消接线须在实施任务中验证。 |
| 当前仍有原生设置键盘阻塞 | 前一批当前 release 包中，12 次 Tab 不移动按钮焦点；已获得焦点的设置按钮也未被 Space/Enter 激活。只确认观察，不推断具体 OS/驱动或 NSH 内部根因。 |

适用事实源：根 `AGENTS.md`、`CLAUDE.md`、`docs/architecture/platform-boundary.md`；键盘/AI 产品语义以 `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` 优先。`core/CLAUDE.md` 中尚存旧版 L2/Tab 描述，不据此恢复已经撤销的联想区或旧重排语义。

审计记录：`C:/Temp/lingxi-nsh-next-parity-20261114/recon.task-1.md` 与 `recon.task-2.md`。第三项 Windows 审计被工作流时限终止，未视为完成；上述 Windows 关键事实另由协调者核对。

## 3. 方案与取舍

### 推荐：复用共享协议，补齐 Windows 平台服务

继续保留 `core/` 源码、公开 C ABI、共享词库格式和 macOS 源码；改动限定在 Windows 平台层、NSH 桥/UI/构建脚本与治理文档。共享生成器只运行，不为 Windows fork 资源格式。

用户已批准将上一批“零新增依赖”放宽为 **只允许 Windows target 使用微软官方 `windows` API 绑定 crate**，以提供类型化的 WinHTTP、SAPI/COM、文件选择及必要平台键接口；具体版本与 feature 最小集在实施计划锁定并进入 lockfile。当前已有 `windows-core` 等传递依赖，不代表项目已直接依赖 `windows`。不引入第三方 UI 库、测试依赖、模型框架、tokio 或新 bundled runtime。

取舍：用系统识别器会依赖 Windows 已安装语言/识别组件；它不是随包附带的离线大模型。缺组件时必须说明不可用并保留键盘输入，不能宣称任意 Windows 都开箱即用。手写全部 Win32/COM 声明虽然能保持零依赖，却会把 ABI、引用计数、取消与错误处理负担放进项目，后续平台维护更困难，因此不推荐。

不推荐另建一套 Rust/AI 引擎或改公开 ABI 来追求一次性全移植：这会扩展共享回归面，也不是现有 Windows 宿主的最小实现路径。

## 4. 分阶段功能契约

### A. 正式英文/Emoji 资源与候选

1. 使用现有生成器及其有许可的固定来源，显式取得缺失输入，在 worktree 的 ignored 数据目录生成正式资源。不得以 CEFR 等级表、三条 Emoji overrides、手写小样本或测试 fixture 冒充正式资源。
2. 记录生成命令、源版本、输入/输出大小与 SHA-256、条目数和 NOTICE。资源 acquisition 与生成只在构建期发生，不在用户按键路径联网。
3. Windows manifest/staging/package 增加明确的英文/Emoji 资源项及许可；分别校验格式、大小和哈希。资源缺失/损坏只禁用对应补充来源，L1 中文仍工作；UI 显示不可用原因。
4. 将绝对路径与真实 enabled 值传入已有 v5 host config；保留候选 kind、去重、分页、序号和绝对选择身份。验证英文 exact/prefix 与 Emoji 的真实中文触发词，不能只检查开关保存。
5. 资源配置变化使用显式、串行、事务式 host 重建；**活动组合期间不重建**，保留当前组合并明确告知待组合结束生效。先安全持久化旧 host 学习状态、校验并创建替换 host，再切换拥有权；失败保留旧 host，回值说明未生效/未保存，不丢失一次性 commit。重建撤销旧 host epoch 的异步结果。选择阈值继续使用原 setter，不借此重建 handle。
6. 本项交付是 inline Emoji 候选。搜索式 Emoji 浏览器是另一个资源/接口契约，不冒充 inline 功能已覆盖它。

### B. 模式、标点与窗口内平台键

1. 用平台层值类型保存中文/英文模式、中/英文标点策略、切换键设置；缺字段沿用已核对的 macOS 默认：Shift 切换，中文全角标点、英文半角标点。配置保留其他平台未知字段。
2. 在唯一 Windows key normalization 边界解释 key/modifiers/repeat/key-up，产出可测试的宿主事件；UI 按键与测试输入不得各自实现另一份模式逻辑。
3. Shift 单独按下/释放可切换；与字母/快捷键组合时不误切。Caps Lock 保留 OS 大写语义，若用户选作切换键须明确窗口内行为及冲突。Ctrl/Alt/Meta、AltGr、重复、死键/组合键与布局不认识时不吞无关输入。Fn/Globe 不伪装成 Windows 通用可拦截键。
4. 中文模式继续交给 L1 组合与候选；英文模式直接输出经过布局解析的文本。句读转换由平台层确定性变换负责，数字小数、网址/英文上下文、引号配对和中途切换均有具体测试；不借转换改动用户明确选择的候选。
5. Enter 必须提交 `raw_input`；数字/点击及导航后 Space 的显式学习语义保持前一批行为。设置弹窗打开时释放工作台输入绑定，不能抢走表单按键。

### C. 词库文件库与学习管理

1. `.lx` 基础库/扩展库导入、选用/启用、导出与真实元信息；保留官方 bundled base/domain。私有副本与带版本的原子 state 文件位于当前 ConfigStore 所属的应用数据根目录，不编辑用户来源文件。
2. 导入前做有界文件校验及真实引擎加载验证；成功才切换活动目录状态。路径、损坏文件、导入取消、重名、不可写和重启一致性有证据。不得只检查扩展名或复制成功。
3. 使用现有创建/目录重载契约，活动组合不被无提示清除；失败保持旧词库及错误回值。实现者根据真实 host 路径语义选择重建或 catalog reload，不把辅助码表接口当词库导入接口。
4. 学习统计读取真实 ABI；“清理学习统计”和“清理个人表达”分开命名、确认并报告结果，保留 ABI 明确要求保留的用户词和配置。活动组合前置条件、LoadBlocked/损坏状态、失败与重启持久性均验证；不手改内部 TSV 来绕过 API。
5. 用户词逐条增删改查不属于 macOS 文件库接口的直接移植；现有 ABI 没有该能力。若用户要求此项，必须另立共享协议设计，不能在本轮悄悄修改公开 ABI。

### D. 异步 AI 的真实服务链路

1. 统一 Intent/Provider/Scheduler 接线；复用已有 Track B/C 与 selection intent。L1 仍完全同步，所有网络/模型工作在平台服务执行，完成后经 NSH 受支持的 async 桥串行投递；不轮询、不加入人为输入/渲染延迟。
2. L2.A 补充与 L2.B 风险受限首选置换采用 v2.0 结构化决策、原 L1 备份和确定性本地校验；不恢复旧 rank/reorder 协议。输入/配置/host epoch 变化取消在途并拒绝旧 identity，乱序、错误语义、超时、用户选择与冻结均验证。
3. 本地 Provider 是显式配置的本机推理服务接入，不随包下载/伪造一个模型；未配置或不可用时显示原因。云端使用配置的 OpenAI 兼容服务；无 key 不自动上云，本地失败也不自动转云。模型/endpoint 不写死为某家供应商。
4. 凭据仅在该应用 `config.json` 存储，不使用 Keychain/系统凭据服务。产品 UI 允许用户设置/更新；诊断、native 返回的常规配置快照、日志、测试与证据不包含真实 key。代理不得读取真实用户凭据来完成验收。
5. 云端发送门落实 master/provider/安全目标/敏感信息/本地脱敏/HTTPS origin+字段 scope 授权/endpoint/配置 revision/deadline，先关 gate 并取消，再更新配置。未知隐私事实时 fail closed；保存 key 不等于授权发送。
6. L3 的已批准交付为 **Workbench 自有只读输出缓冲区内、默认关闭的自动 typo-only 纠正**；需 `ai_master_enabled` 与独立 `l3_auto_consent`。本设计不把“数据在内存中”自动当成已经满足根条款：先定义下文的 Windows 范围证明、同步根 `AGENTS.md`/`CLAUDE.md` 对该平台局部目标的规则，再实现并验证；用户已批准此局部治理补充。不能声称具备外部 App 的安全读回。缺少任一证明仍 fail closed，不能以一个开关代替。
7. 改写/语音精炼通过明确意图预览与确认；AI 不越过用户已选词。剪贴板/L4、账户、聊天记忆和跨 App 自动纠错不从“等”推导为本轮新增授权。

### E. Windows 语音输入

1. 新的 Windows SpeechProvider 使用系统 SAPI/COM 识别器，用户主动开始/停止，显示语言、可用性、录音状态及权限/缺模型错误。实施计划先验证当前系统存在可用识别器及 NSH 线程/事件回送方式，再写完整 UI。
2. 采音、识别、COM apartment 和取消全部由 Windows 服务拥有；仅接受经过来源/组件文档及离线验收确认的本地桌面识别器。系统在线语音、第三方未知引擎或无法确认是否离线的 provider 不得冒充 local，均报告不可用。音频不进共享 Rust 引擎、不落日志/证据、不上云。无可用中文离线识别器时如实报告，该条件不能被自动化 mock 覆盖。
3. 复用已有 voice 状态机，逐 session/host epoch 绑定 partial/final/cancel/failure。关闭窗口、切换配置或取消后不允许迟到 transcript 上屏；final 只消费一次。
4. Transcript 进入统一 Intent 入口，在 Workbench 内确认输出；可选 AI 精炼遵守同一 Provider 和授权门。第一版不增加云端 ASR/Whisper 下载链路，不借 macOS Speech 可用性替 Windows 背书。
5. 最终语音“完成”要求真实识别器与麦克风链路验收。若当前机器不满足语言/设备/权限条件，交付保留明确未完成项，不用状态机测试代替真人语音验收。

### F. 原生键盘与可访问性最后收口

功能完成后，在最后一次构建的 release 包上验证工作台按键、设置导航、表单、词库文件选择/确认、AI/语音操作、焦点往返、快捷键与读屏元信息。覆盖 1000×800/640×800、200% DPI、长路径、多行错误。

先用最小原生控件实例和受支持 API 定位已有 Tab/Space/Enter 阻塞。若须 NSH SDK 修复、上游版本变化或应用自管焦点路由，先给出可复现事实与取舍，不能默默加入全局键盘 hook/通用路由器。UIA Invoke 不替代物理键盘验收。

## 5. 状态、持久化与失败语义

- 继续以 ConfigStore 规则定位 `%APPDATA%/Lingxi/config.json` 与同级 `learning`；本轮测试使用新的子进程专属 APPDATA 根目录，绝不更改全局环境或真实用户数据。
- NSH 扩展设置/结果类型采用新的明确 contractVersion；生成声明始终由 CLI 生成，不手改 `.nsh`。保留既有方法与 snapshot 字段含义，新增操作结果携带 host 回值与实际应用/保存状态。
- 导航页切换只是 UI 状态；运行时动作、文件写入、重建、录音和网络请求只能由明确操作或已批准的 Scheduler 事件触发。
- host 及借用 frame 维持单一串行拥有者。跨线程只传复制的有界数据与请求身份；不得把 handle 或借用 slice 送进工作线程。
- 每一异步服务都有关闭、取消、超时和过期结果处理；不堆通用扩展框架。独立组件仅在存在真实共享调用或明确边界时提取。

## 6. 验证、证据与里程碑

依次执行 A 资源/候选 → B 模式/键语义 → C 词库/学习 → D AI → E 语音 → F 原生键盘。每项内部由 writing-plans 拆成可提交任务，再按 SDD 实施/审查；没有真实内容的类别仍不显示。

1. 写测试前读取适用测试技能与项目规则；真实生产组件、真实引擎、临时学习数据。测试资源只是 fixture，最终包必须使用正式资源。
2. 每个实现提交运行针对性 RED/GREEN；里程碑运行实施 worktree 的 `platform-only/windows` 中 `cargo test --all-targets`，NSH 使用 `C:/Users/zou/AppData/Local/nsh/bin/nsh.exe` check/test，app 参数指向本 worktree 的 `nsh/desktop`。
3. 资源生成输出来源/哈希/许可；词库导入和学习清理验证真实持久性；AI 用真实传输边界验证脱敏、取消、拒发与乱序，模拟远端响应不声称等于真实模型效果验收；语音必须分别证明识别状态机与真实设备/识别器。
4. 使用既有 `nsh/desktop/scripts/build-windows.ps1` 构建 release，记录源 SHA、退出码、包/每项资源 SHA-256、测试数、截图和操作步骤。新批仓外证据目录 `C:/Temp/lingxi-nsh-next-parity-20261114/`，不覆盖上批原始结果。
5. 跑现有 release `l1_perf` 报 P50/P95/P99/max 并注明不含 NSH 渲染。不得改变/替换历史像素 P95 63.6063 / 33.0539 / 32.2648 ms；≤20 ms 仍未达标。本轮不以人为延迟或输入缓存做 presentation 优化。
6. 最终整分支新鲜审查、范围/依赖审计、干净工作树与完整 final-report。功能、真实服务或原生键盘缺一项必验条件，就保留未完成状态。

## 7. Builder check 后补齐的具体契约

独立检查提出六项问题，完整记录在 `C:/Temp/lingxi-nsh-next-parity-20261114/design-builder-check.md`。以下将已有项目答案和协调者的有界判断写入设计，避免把实现细节逐项转交用户。

### 7.1 词库身份、顺序和文件生命周期

- 活动组合严格为一个基础库和零至多个启用扩展库。官方 base/domain 分别为稳定 bundled 身份，导入只新增应用自有副本，不覆盖 bundled、已有私有文件或用户来源文件，也不自动改变当前基础库/扩展启用集合。
- 私有文件使用稳定、不冲突的身份；内容相同的重复导入返回已有条目，不改来源。实现可用现有 SHA-256 能力生成身份；不能因此引入 UUID 等额外依赖。
- 活动扩展按“bundled domain 在前，其余按稳定身份排序”形成确定性的 newline-separated 路径序列。顺序不是 UI 可调的词权重；候选重复与优先级仍由现有共享引擎负责，host 不另行重排。列表显示同一稳定顺序。
- 停用只改变启用集合，私有副本保留；本设计不新增词库删除 API。导出复制当前基础库/启用扩展库，不移动或编辑来源；目标存在时由用户明确确认覆盖，并采用临时文件替换避免截断旧文件。

### 7.2 学习目录和新旧 host 交接

- 延用应用级 `%APPDATA%/Lingxi/learning`，所有基础/扩展组合共用；不引入按词库隔离的新命名空间，也不因停用或切换词库清除学习数据。理由是现有学习以文本为键，而非某个词库的不稳定词 ID。
- 空组合边界先成功持久化旧实例，再让替换实例读取同一份学习目录。`FfiHost::drop` 当前会主动 persist，交接必须显式撤销旧实例后续写入，利用现有适配层禁写能力或等价内部拥有权处理；不能让旧实例析构再次覆盖新状态。替换失败的临时实例同样不得写入共享学习目录。
- 旧实例不可安全持久化或新实例校验/创建失败时，中止交接，保留旧运行状态并返回具体错误。LoadBlocked 的写保护不因重建被绕过。

### 7.3 运行时生效与保存失败

- 资源/词库配置的事务分界是“替换 host 已成功创建并接管”。在此之前失败保留旧 host；在此之后保存应用配置或 library state 失败，保留新运行时并显示“已生效但未保存”，回值同时给实际运行配置与保存错误。重启回到最后成功写盘状态，不声称已保存。
- 资源开关只写 config；词库选用/启用只写 library state，不把同一活动选择重复持久化到两处。未被 state 引用的新私有副本不自动激活，也不删除来源。
- 云端配置是专门例外：仍遵守先关闭 admission/取消、全部持久化成功后才更新可发送快照的既有规则；保存失败持续关 gate，不能套用普通设置“已生效但未保存”而继续发送。

### 7.4 Local Provider 的确定协议

- 本机推理服务也只使用 OpenAI 兼容 `/chat/completions`，统一有界结构化响应契约，不同时兼容未指定的其他模型协议。
- local 端点只接受显式 IP 字面值 `127.0.0.1` 或 `::1`，不接受 LAN/公网、代理、DNS 名称、自动发现或重定向；允许 loopback HTTP，不复用云端 HTTPS 例外到外部地址。请求不得经系统代理离机。
- local 不携带云端 key，不自动切换 provider；协议可达不等于模型质量通过，真实模型效果与真实云端连通单独验收。没有可用本地服务时保留明确不可用状态和完整 L1。

### 7.5 Windows 自有输出范围的 L3 证明

本段的新平台证明定义已获用户批准；批准设计不表示目前已具备自动纠错能力，仍须实现并完成真实验证。外部 App 的 macOS probe/readback 规则保持原样。

- 目标是本进程 Workbench 的只读输出模型；目标身份与窗口/缓冲区实例绑定。只有真实 L1 候选上屏及其确定性标点构成的连续自产句可入选。raw Enter、粘贴、外部恢复、语音、AI 生成/改写或来源混合的范围均不进入自动路径。
- 每个输出片段记录来源、UTF-16 范围、buffer revision、原文 digest 与 host epoch。选取句界时截取有界且连续的 eligible span；不读取其他窗口或系统编辑框。
- 发送前重新检查 master、独立 consent、provider/origin/fieldScope、脱敏与完整自产原文窄例外、安全目标、epoch 和当前精确读回。不能同时要求脱敏后原文 exact 回显；判定不明确不发。
- 应用前执行该模型内的原子 compare-and-replace：身份、revision、范围、原文/digest、当前输出及活动目标全部相等才允许 1–2 处同/近音或错别字单字替换。追加输出、失焦、切换 host/provider、清空或用户撤销使旧证明失效。
- 替换后从同一输出模型精确读回并与期望一致；失败恢复原片段、停止此轮，不尝试外部注入。保留一次撤销事务；同一文本被撤销后，无新证据不再次自动纠正。
- 构建前同步两份根治理入口中该局部 Windows 目标的范围说明，不放宽密码/敏感输入、原文授权、非自产文本和跨 App 限制。若现有协议无法携带或验证必要事实，停止该子项并报告，不能悄悄改公开 ABI。

## 8. 授权记录与实施者判断

已由用户决定：上述功能方向、继续工作、键盘验收最后、沿用独立 worktree/SDD、不 push/merge/delete。已由项目决定：共享边界、L1 独立、凭据配置文件、隐私门、真实验收。

协调者提出的明确方案：本轮交付范围仍是 Workbench；词库管理是基础/扩展文件库而非新增用户词 CRUD；语音选择 Windows 系统识别器；允许的新增包仅为 Windows target 的微软官方 `windows` 绑定；不新增测试依赖、不随包部署模型运行时。

**用户已批准本设计及两项新增边界：Windows target 官方绑定的依赖窄例外，以及 §7.5 仅限 Workbench 自产只读输出的 L3 自动纠错证明和对应治理补充。** 实施组织、模块拆分及计划细化属于已委托判断；按本设计顺序继续 SDD，不为这些已授权步骤重复请求许可。

留给实施者：最小 bindings feature/兼容版本、模块文件名、原子文件细节、具体受支持的 async 对象/取消写法、可生成资源的准确命令和分任务测试清单。这些选择不得改变功能、共享边界、隐私承诺或验收定义。
