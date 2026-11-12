# Windows NSH 桌面基础版设计：候选框、设置与 Rust L1 闭环

- 日期：2026-11-12
- 状态：待用户批准
- 目标平台：Windows 10 1809+；NSH 0.5.0
- 已选方案：共享 NSH UI + 现有 Rust C ABI + Windows 薄宿主（方案 A）
- 上游约束：`AGENTS.md`、`CLAUDE.md`、`docs/architecture/platform-boundary.md`、`docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`

## 1. 背景与目的

Lingxi 已有跨平台 Rust 引擎、完整词库和 Track A 状态化 C ABI，也已有 macOS 候选框与设置实现。Windows 首版要验证的是一条真实、可重复的 L1 输入闭环，而不是再写一套引擎，也不是先接 Windows TSF。

本设计把 NSH 用于原生窗口、候选 UI 和设置 UI，把现有 Rust FFI 用于输入状态与候选计算。桌面 TSX UI 从第一天放在共享目录，避免未来 Linux 再做一次 UI 拆分。Windows 专属生命周期、配置路径、资源装载与 FFI 适配留在 `platform-only/windows`。

NSH 只解决应用 UI 与打包问题，不替代 Windows TSF、Linux fcitx5 或 Android InputMethodService。

## 2. 首版目标

1. 在 Windows 上启动一个 NSH 0.5.0 桌面应用。
2. 通过现有 `core/crates/ffi` 进程内调用 Rust 引擎，不使用独立引擎进程或 IPC。
3. 完成 L1 闭环：字母输入、组合串、候选、翻页、数字选词、空格首选、回车原始输入上屏、Backspace/Esc、提交文本。
4. 提供可操作的 L1 设置：输入方案、简拼、11 条模糊音、每页候选数、学习开关、候选布局与拼音显示。
5. 展示真实基础词库和当前输入方案信息；设置持久化到 `config.json`。
6. 候选框视觉语义以 macOS 为基准，支持横排/竖排、浅色/深色，并适配 DirectWrite 测量。
7. 为后续 Linux 复用同一套桌面 TSX UI 和 native contract 预留边界。

## 3. 明确不做

- 不接 Windows TSF，不注册系统输入法，不拦截其他应用键盘。
- 不做候选框自动跟随其他应用插入光标。
- 不做 L2/L3/L4、云端 AI、语音、剪贴板、一键回复、账户或同步。
- 不显示尚未接入运行时的 AI、隐私、语音或系统输入法开关。
- 不做词库导入/导出、扩展词库管理、学习数据清理或统计页。
- 不改引擎算法、不另写一套分页/选词逻辑、不引入第二个 C ABI。
- 不承诺首版安装包签名、自动更新、崩溃上报或发布渠道。
- 不在本里程碑实现 Linux/Android；只保留后续接入边界。

## 4. 架构与目录

采用 NSH 官方 mixed 模板：TSX 应用根目录同时包含 Rust crate，`nsh.json` 使用 `"rust": "."`。TSX 只 import 稳定的 `lingxi-desktop/native` 模块，不直接感知 Windows API 或 FFI 类型。

```text
nsh/
  desktop/
    nsh.json                 # mixed app，rust = "."
    Cargo.toml               # NSH crate；Windows 下依赖薄宿主与 core/crates/ffi
    package.json
    tsconfig.json
    App.tsx                  # 验证工作台与设置窗口入口
    src/
      contracts.ts           # 桌面 UI 的 Snapshot/Settings/Info 类型与默认值
      workbench.tsx          # 原始按键验证、已提交文本、状态/错误显示
      preferences.tsx        # L1 设置页
      candidate-view.tsx     # 共享候选列表与翻页 UI
      candidate-layout.ts    # 横/竖排行列计算，不含引擎逻辑
      theme.ts               # 从 macOS 提取的语义 token
      lib.rs                 # 注册 lingxi-desktop/native；按平台接入宿主实现
    resources/
      README.md              # 生成资源的来源、校验与忽略规则
    tests/                   # TSX/布局/设置交互测试

platform-only/
  windows/
    Cargo.toml
    src/
      lib.rs                 # Windows native module 的公开实现
      host.rs                # LxHost 生命周期、串行调用、快照深拷贝
      ffi.rs                 # 仅有的 unsafe FFI 边界
      config.rs              # %APPDATA%/Lingxi/config.json 的原子读写
      resources.rs           # 词库路径、校验和开发/打包资源解析

core/
  crates/ffi/                # 现有唯一共享 C ABI；保持平台无关
  data/out/                  # base.lx + domain.lx 的唯一词库来源
```

`nsh/desktop/src/lib.rs` 是 NSH 注册适配，不放 Windows 输入逻辑。未来 Linux 提供同样的 native contract，并复用 `src/` 下 TSX 组件；若共享纯 Rust 配置/快照代码确有复用价值，再下沉到明确的 desktop shared crate，不在首版预先抽象。

### 数据流

```text
NSH 按键事件
  → lingxi-desktop/native.processKey(...)
  → platform-only/windows Host
  → lx_host_process / lx_host_process_with_selection_intent
  → 当前 LxFrame 深拷贝为拥有所有权的 Snapshot
  → TSX CandidateView + Preedit + CommittedText

设置变更
  → native.applySettings(...)
  → 校验并原子保存 config.json
  → lx_host_set_scheme 或 lx_host_settings
  → 返回最新 Snapshot + 已生效 Settings
```

### 为什么不是 IPC

L1 每次按键都需要低延迟同步结果。IPC 会额外引入序列化、内存复制、进程调度、超时和重启恢复，不会天然比进程内 FFI 更快。首版保留直接 FFI；未来 AI 或重计算若有隔离需求，可单独使用 worker，不改变 L1 路径。

## 5. Rust FFI 与生命周期

- 只调用 `core/crates/ffi` 已公开的 C ABI；不直接调用 `engine` crate。
- `LxHost` 创建、处理、设置、持久化和销毁全部由同一个串行宿主上下文执行。首版在 NSH native 调用上下文串行驱动，不为每次按键创建线程。
- 当前配置使用 `LX_HOST_CONFIG_VERSION = 5`；候选使用当前 `LX_CANDIDATE_ABI_VERSION = 2`，不得手写猜测布局。
- 所有 ABI 结构先零初始化，再填写 `size/version/flags` 和显式字段；路径使用有效 UTF-8 字节。
- 返回 frame 只在下一次同 handle 调用前有效。native 层必须在返回 TSX 前复制 preedit、候选、commit、分页、高亮和状态字节，绝不把借用指针交给 TSX。随后立即调用并复制 `lx_host_display_pinyin`；TSX 使用它显示规范化拼音，raw input 仍单独保留用于回车上屏。
- 非 OK 状态沿用现有 ABI 约定：保留上一有效帧，同时把可读错误返回工作台；不得把错误帧当作新候选提交。
- `Drop`/正常退出负责 `lx_host_destroy`。正常退出和学习防抖任务负责 `lx_host_persist`；提交后 2 秒防抖持久化，避免逐键写盘。异常崩溃最多丢失最近 2 秒学习数据。
- 首版显式关闭英文和 emoji 本地候选开关，避免未纳入范围的资源与 UI 暗示功能已交付。
- 若 Windows 构建暴露 core 的真实可移植性问题，修复必须保持平台无关并添加 core 测试；不得在 core 中扩散 Windows UI 代码或零散 `cfg(target_os)`。

## 6. 输入工作台

首版使用“按键捕获区 + 只读已提交文本区”，而不是普通 `TextInput`。这样避免 Windows 系统 IME/IMM32 与 Lingxi 验证键盘事件同时消费输入。

工作台包含：

1. 当前输入方案与学习状态。
2. 可聚焦的按键捕获区，显示 raw input、decoded/display preedit 和光标状态。
3. 候选框。
4. 只读已提交文本区，以及“清空输出”按钮。
5. 设置入口和明确的错误/资源状态。

按键语义由现有 FFI 决定，UI 不重新实现候选算法：

- 字母进入组合；候选自动刷新。
- 数字选择对应候选；空格选择当前首选；提交文本进入只读输出。
- `-`/`=`、`[`/`]` 与 UI 翻页按钮使用同一 native 翻页入口。
- Backspace 删除组合字符；无组合时不篡改已提交文本。
- Esc 取消当前组合，不清空已提交文本。
- 回车按 v2.0 规范提交 `raw_input`，不是双拼 decoded/display pinyin。
- 候选冻结、选择意图和提交行为沿用 core，不在 TSX 另做推测修正。

首版只验证显式键入的 ASCII 字母及上述控制键。Shift/Caps Lock、系统快捷键、焦点丢失和非 ASCII 输入法冲突列入真机边界测试，不宣称已是完整 TSF 键盘代理。

## 7. 候选框设计

### 7.1 macOS 语义基准

从 `apple/macos/Sources/CandidatePanelController/` 提取语义而非复制 AppKit 代码：

- 候选字号 16，编号字号 8.5；row height 28，pill height 24。
- 面板圆角 14；浅色 panel fill `#F0F0F0`、divider `#E4E4E4`。
- content inset：top/bottom 0.5、left 6.5、right 8。
- 横排默认宽 398，可调范围 280...800；收起最多 1 行，展开最多 5 行，每行最多 9 个候选。
- 竖排最多 9 行；首版仍受每页 5...8 设置约束。
- 保留候选编号、选中态、分隔、翻页状态和展开/收起语义。

DirectWrite/Direct2D 与 AppKit 的字体度量不同。首版以 NSH 实际文本测量结果调整内边距和截断，保证不裁字、不重叠；不宣称与 macOS 像素级一致。动画不是首版验收项，默认无动画。

### 7.2 主题

`theme.ts` 定义语义 token：`panelBackground`、`panelBorder`、`divider`、`candidateText`、`candidateSecondaryText`、`selectionBackground`、`selectionText`、`pageControlText`、`errorText`。浅色值来自 macOS；深色值按 macOS 深色语义无硬编码黑底。

使用 NSH `colorScheme()` 响应系统浅深色。应用首版不提供独立主题开关。

### 7.3 布局

`candidate-layout.ts` 接收已测量的候选宽度、方向、展开状态和面板宽度，返回纯数据布局结果。它不承担候选排序或选择。

- 横排按顺序放入当前行，空间不足则换行；单行候选超出时用省略号截断，编号和选中态仍可见。
- 竖排每行一个候选，长文本省略。
- 页面大小始终由 FFI snapshot 决定，UI 不自行切片。
- 无候选时隐藏候选列表，但保留 preedit 和必要状态，不显示假候选。

## 8. 设置与配置

### 8.1 首版设置项

| 设置 | 值与默认 | 生效方式 |
| --- | --- | --- |
| 输入方案 | 全拼及 core 已报告可用的双拼方案；默认全拼 | `lx_host_set_scheme` |
| 简拼 | 默认开启 | `jianpin_enabled` |
| 模糊音 | 11 条独立开关，默认全关 | `fuzzy_mask` |
| 每页候选数 | 5、6、7、8；默认 8 | `page_size` |
| 学习 | “暂停学习”默认关闭 | `learning_paused`；暂停不删除旧数据 |
| 候选方向 | 横排，默认；竖排 | Windows/desktop UI 设置，立即重排 |
| 横排宽度 | 280...800，默认 398 | desktop UI 设置，立即重排 |
| 候选中显示拼音 | 默认关闭 | `showPinyinInCandidates` |
| 词库信息 | 只读：可用状态、路径、词条/大小等 FFI 实际提供的信息 | `lx_host_dictionary_info` |
| 当前方案信息 | 只读 | `lx_host_scheme_info` |

模糊音 UI 按声母/韵母分组，键名和位序与 core 完全一致：`z_zh,c_ch,s_sh,n_l,f_h,r_l,an_ang,en_eng,in_ing,ian_iang,uan_uang`。不得在 TypeScript 重新排序位掩码。

“候选中显示拼音”与 macOS 一致，控制候选框内 preedit 上方的拼音辅助行，不是逐候选注音。辅助行优先显示 `lx_host_display_pinyin` 的 owned 副本；不可用时回退到 Pending/Raw preedit。它不改变 raw input、选词或上屏内容。

### 8.2 配置文件

Windows 默认路径：

```text
%APPDATA%\Lingxi\config.json
```

学习数据使用：

```text
%LOCALAPPDATA%\Lingxi\learning\
```

测试通过显式路径注入使用临时目录，不写真实用户配置。开发和打包资源路径由 `resources.rs` 解析，不硬编码某个开发机绝对路径。

配置规则：

- `version = 1`，沿用已有跨平台键名与默认。
- 首版只拥有本页设置及 `candidateOrientation`、`candidateHorizontalWidth` 两个 desktop UI 字段。
- 读取未知字段并原样保留；写入时合并首版拥有的字段，禁止用只含首版字段的新对象覆盖整个文件。
- 缺失文件使用默认值；缺失字段使用既有默认；非法类型/JSON 显示错误并保留运行中的最后有效配置，不静默覆盖原文件。
- `page_size` 读取时钳制到 5...8；宽度钳制到 280...800。
- 写入采用同目录临时文件 + flush + 原子替换；替换失败保留旧文件并返回错误。
- Windows 依赖当前用户配置文件 ACL，不引入 Keychain、DPAPI 或平台凭据服务。未来若增加 API key，仍按项目铁律存 `cloudApiKey` 明文 config 字段。
- 设置先验证并应用到 host，应用成功后再原子保存；应用失败则保留旧配置。若保存失败，明确显示“已生效但未保存”，重新读取实际 host 状态，UI 不假装持久化成功。

## 9. 词库与资源

- 唯一来源为 `core/data/out/base.lx` 和 `core/data/out/domain.lx`。
- 开发运行由资源脚本从上述位置复制到 NSH 资源 staging，并记录来源 SHA-256；生成物不重复提交为另一份词库事实源。
- 打包时由 NSH resources 携带相同文件，平台只复制、校验和解析路径。
- 启动时缺少任一词库、文件为空或校验失败，应显示明确错误并禁用输入捕获；设置页仍可打开以查看诊断。
- 不在 Windows 首次启动时联网下载词库，不自动生成另一套词典。

## 10. 错误处理与状态

Native 公开结果使用显式、可序列化的状态，不让 TSX 解析 FFI 整数或指针：

- `ready`：可输入。
- `resourceError`：词库/方案资源不可用。
- `configError`：配置读取或保存失败；保留最后有效运行状态。
- `engineError`：FFI 非 OK；保留上一有效 snapshot。
- `committing` 不作为持久状态；commit 是当前 snapshot 的一次性结果，由工作台消费后清除，避免重复上屏。

所有用户可见错误用简洁中文说明，同时保留详细日志到开发控制台。首版不实现遥测。

## 11. 测试与验收

### 11.1 自动化

- `nsh check nsh/desktop`：Rust crate 与 TypeScript 类型检查。
- `nsh test nsh/desktop`：headless TSX 与 Rust 测试。
- Rust host 测试使用临时目录和真实 core 资源，不复制引擎算法到测试，不 mock FFI 语义。
- 配置测试：默认、缺字段、未知字段保留、坏 JSON、范围钳制、原子写入失败、学习暂停。
- FFI 生命周期测试：创建/销毁、连续调用、快照深拷贝、方案切换、模糊音、分页、非 OK 保留上一帧。
- 布局测试：横排换行/展开、竖排、长候选、5/8 个候选、浅深色 token、窄/宽窗口。
- 输入契约测试：全拼、双拼、raw input 回车上屏、数字/空格选词、Backspace/Esc、学习持久化。

### 11.2 Windows 真机验收

1. 启动后无需安装系统输入法即可在捕获区输入 `nihao`，出现真实候选并提交“你好”或用户所选候选。
2. 连续输入、翻页、数字选词、空格首选、Esc、Backspace、回车原始输入均符合现有 core 契约。
3. 切换至少一种双拼后，组合显示与 raw input 提交正确；切回全拼不丢已提交文本。
4. 11 条模糊音设置能保存并影响真实 core 行为；重启应用后保持。
5. 每页 5...8、暂停学习、横/竖排、宽度和浅深色切换即时可见且重启保持。
6. 设置页展示真实词库与方案信息；缺失词库有可理解错误，应用不崩溃。
7. 在窗口大小调整和长候选下无裁字、重叠或空白死区。
8. 采集按键处理与首候选可见延迟，分别报告 P50/P95/P99。目标是按键处理 P95 ≤ 5 ms、首候选可见 P95 ≤ 20 ms；未实测前不得声称达标。
9. 从仓库干净检出按文档可重复构建和运行。

## 12. 实施顺序与设计闸门

1. 用临时目录做最小 NSH mixed spike，验证 native module、按键捕获、窗口和 `core/crates/ffi` Windows 链接；spike 不进入产品目录。
2. 若 spike 暴露 NSH 或 FFI 假设不成立，回到本设计调整，不在实施中悄悄改架构。
3. 建 shared desktop 契约、主题、布局与 Windows host。
4. 接真实词库和输入闭环，再接设置与持久化。
5. 完成 headless/Rust/真机验收和构建文档。

## 13. 对后续平台的影响

- Linux 复用 desktop TSX、candidate layout、theme 和 native contract；新增 fcitx5/宿主与平台资源配置，不重写候选 UI。
- Android 以 iOS 为 UI 基准，另建移动布局与 InputMethodService 边界，不强行复用桌面窗口。
- Windows TSF 后续把真实键盘/光标上下文接入现有 native host；NSH 工作台保留为调试与设置入口。TSF 接入属于新的设计与验收里程碑。
