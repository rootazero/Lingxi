# 灵犀方向修订实施计划

> 2026-10-06 迁移说明：已实施的历史计划，正文及原始命令保留，不可按旧双仓库路径重新执行。当前治理见 `CLAUDE.md` 与 `../specs/2026-10-06-monorepo-unification-design.md`；当前 Rust workspace 在 `core/`，crate 使用短名。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把项目宪法、架构笔记、公开仓库的 `CLAUDE.md` 与引擎 spec、持久记忆改到与 2026-09-23 方向修订 spec 的四项决定一致，并重排子项目顺序。

**Architecture:** 纯文档改动，分两个 git 仓库（私有 `Lingxi/`、公开 `lingxi-core/`）与一个非 git 目录（Claude 持久记忆）。宪法与架构笔记整文件重写（计划内含完整新文本）；公开仓库只做精确的字符串替换；每个任务用 grep 做验收。

**Tech Stack:** git、grep、sed；`lingxi-core` 跑一次 `cargo test --workspace` 确认未动代码。

**Spec:** `/Volumes/TBU/Workspace/Lingxi/docs/superpowers/specs/2026-09-23-direction-revision-design.md`

## Global Constraints

- 不改任何 Rust 代码、测试、数据、评测（spec §8）。
- 公开仓库 `lingxi-core/` 内的文件与 commit message 不写私有信息：商业策略、Swift 细节、云端协议（宪法 §3）。
- 提交格式 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；**不加署名行**（宪法 §10）。
- 交流、文档用中文；标识符、命令用英文。
- spec §3 的条款「措辞可微调，条款不可增删」。
- 引擎 spec 修订处一律标「2026-09-23 修订（方向）」。
- 不在 worktree 里做：改动跨两个仓库加一个非 git 目录，worktree 装不下记忆文件；两个仓库都在 `main` 直接提交（与宪法 §10「在 worktree 里做」的偏离，已在 handoff 时向用户说明）。
- Bash 环境注意：本机 zsh 会把 `echo =====` 一类以 `=` 开头的词当命令，验收命令不要用等号分隔线。

## Review Focus

1. 宪法里「AI 为基底」的旧表述残留在 grep 清单以外的段落——Task 2 的验收 grep 加 `AI 为基底`，期望零命中。
2. 架构笔记 §三仍提到 `SQLite`、`DashMap`（与引擎 spec 定的 TSV 落盘矛盾）——Task 3 的验收 grep 加 `SQLite`。
3. 公开仓库提交把「Apple Foundation Models 是免费版首选」之类商业信息带进去——Task 4 的公开文件只写 crate 图与硬约束，验收 grep `lingxi-core/CLAUDE.md` 与引擎 spec 里不出现 `Foundation Models`、`免费版`、`Pro`。
4. 引擎 spec 状态行是单行 Markdown 列表项，追加时不能换行——Task 4 验收 `sed -n '4p'` 输出仍以 `- 状态：` 开头且含新记录。
5. `MEMORY.md` 索引与记忆文件描述脱节——Task 5 验收 grep 索引行含「D1–D4」。

---

### Task 1: 研究文档归位、决定记录、spec 措辞

**Files:**
- Move: `架构定位.md` → `docs/research/架构定位.md`；`AI定位.md` → `docs/research/AI定位.md`
- Create: `docs/decisions/2026-09-23-direction-revision.md`
- Modify: `docs/superpowers/specs/2026-09-23-direction-revision-design.md`（§9 第 4 条一处措辞）

**Interfaces:**
- Produces: 路径 `docs/research/架构定位.md`、`docs/research/AI定位.md`、`docs/decisions/2026-09-23-direction-revision.md`，Task 2 的文档地图引用它们。

- [ ] **Step 1: 写验收条件**

期望：三个路径存在，根目录两个 `.md` 消失，spec §9.4 不再写「修订一个提交」。

```bash
cd /Volumes/TBU/Workspace/Lingxi && ls docs/research/架构定位.md docs/research/AI定位.md docs/decisions/2026-09-23-direction-revision.md; ls 架构定位.md AI定位.md; grep -c '修订一个提交' docs/superpowers/specs/2026-09-23-direction-revision-design.md
```
现在期望：前一个 `ls` 报 No such file，第二个 `ls` 列出两个文件，grep 输出 `1`。

- [ ] **Step 2: 移动文件**

```bash
cd /Volumes/TBU/Workspace/Lingxi && git mv 架构定位.md docs/research/架构定位.md && git mv AI定位.md docs/research/AI定位.md
```
注意：两个文件当前未跟踪（`??`），`git mv` 对未跟踪文件会报错。若报 `not under version control`，改用 `git add 架构定位.md AI定位.md` 后再 `git mv`。

- [ ] **Step 3: 写决定记录**

创建 `docs/decisions/2026-09-23-direction-revision.md`，内容如下（只追加不改写；将来新决定另起文件）：

```markdown
# 2026-09-23 方向修订决定

详见 `../superpowers/specs/2026-09-23-direction-revision-design.md`。输入：`../research/架构定位.md`、`../research/AI定位.md`。

| # | 分岔 | 决定 | 一句话理由 |
|---|---|---|---|
| D1 | AI 编排运行时与网络栈归属 | Rust 编排、Swift 传输：编排运行时是 `lingxi-core` 的公开 crate `lingxi-ai`，不联网；模型实现与网络传输由 Swift 闭源实现 Provider 接口经 FFI 回调 | 隐私逻辑可审计，整个 Rust 层保持不联网，云端协议私有 |
| D2 | FFI 机制 | 手写 C ABI 单一边界（cbindgen）：粗粒度 `process(event) → Frame`、固定布局 struct、UTF-8 切片、opaque handle、`deliver(generation, bytes)` 推回 | 一种机制、边界最窄、与 Generation 天然匹配；UniFFI 废止 |
| D3 | 语音 | 识别是平台提供方（`SpeechProvider`），Rust 只管听写文本之后的意图与表达、语音会话状态机、上屏事务 | iOS 扩展无麦克风权限，识别必然在平台侧；与 D1 同一原则 |
| D4 | 子项目顺序 | 引擎分期 4 学习 → `lingxi-ffi` + macOS 薄宿主（只接 Track A）→ `lingxi-ai` + Apple FM 提供方 → 引擎分期 5 → macOS 语音 → iOS | 提供方都在 Swift，AI 层离不开宿主验证；引擎从未在真实宿主里跑过；作废 2026-09-21「AI + 语音先于任何宿主」 |

参考分工：L1 传统引擎参考 librime（BSD-3，只学设计）；L2 / L3 AI 引擎参考 qingjian（GPL，只学设计、不依赖不复制）：`qingjian-neural` 字级 LM 重打分 ≈ `SentenceScorer`，`qingjian-predict` 请求序号 + 防抖 ≈ Generation，`Predictor` 接缝 ≈ Provider 抽象。
```

- [ ] **Step 4: 改 spec §9.4 措辞**

在 spec 文件里把
```
4. 私有仓库两个提交（基线已提交 ef81e0a；修订一个提交）；公开仓库一个 `docs:` 提交，message 不含私有信息。
```
改为
```
4. 私有仓库：基线已提交 ef81e0a，修订按计划任务分若干 `docs:` 提交；公开仓库一个 `docs:` 提交，message 不含私有信息。
```

- [ ] **Step 5: 跑验收**

重跑 Step 1 的命令。期望：第一个 `ls` 列出三个文件，第二个 `ls` 报 No such file，grep 输出 `0`。

- [ ] **Step 6: 提交**

```bash
cd /Volumes/TBU/Workspace/Lingxi && git add -A docs && git status --short && git commit -m "docs: 定位分析移入 docs/research，记录 2026-09-23 四项方向决定"
```
`git status --short` 期望只列 `docs/` 下的 `A` / `R` / `M` 行，根目录没有残留的 `??`。

---

### Task 2: 重写项目宪法 `CLAUDE.md`

**Files:**
- Modify（整文件覆盖）: `CLAUDE.md`

**Interfaces:**
- Consumes: Task 1 的三个路径。
- Produces: 宪法 §1、§6、§6a、§8、§9 的正式文本；Task 3、Task 4 的措辞以它为准。

- [ ] **Step 1: 写验收条件**

```bash
cd /Volumes/TBU/Workspace/Lingxi && grep -c -E 'UniFFI|50MB|whisper\.cpp|SFSpeechRecognizer|Opus|DashMap|主路径是 AI|AI 为基底' CLAUDE.md; grep -c -E '^## 6a\. AI 铁律|意图感知输入系统|Track A|lingxi-ffi|lingxi-ai|SpeechProvider|LanguageModelProvider|Edit Transaction|Continuation' CLAUDE.md
```
现在期望：第一个数 ≥ 5，第二个数 `0`。改完期望：第一个 `0`，第二个 ≥ 9。

- [ ] **Step 2: 用下面的全文覆盖 `CLAUDE.md`**

````markdown
# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# 灵犀（Lingxi）项目宪法

本文件覆盖 `Lingxi/` 及其全部子目录，包括公开仓库 `lingxi-core/`（引擎专用规则、命令与架构概览见 `lingxi-core/CLAUDE.md`）。本文件定「为什么做、做什么、什么不能做」；`lingxi-core/CLAUDE.md` 定「引擎怎么做」。两者冲突以本文件为准，但本文件不放松引擎的任何技术硬约束。

2026-09-23 按 `docs/superpowers/specs/2026-09-23-direction-revision-design.md` 修订 §1、§2、§3、§4、§5、§6、§7、§8、§9、§10、§11，新增 §6a；依据是 `docs/research/` 下两份定位分析与 `docs/decisions/2026-09-23-direction-revision.md` 的四项决定。

交流、文档、注释用中文；标识符、命令、提交类型用英文。

## 1. 定位：意图感知输入系统（2026-09-23 修订）

灵犀是**意图感知输入系统**（Intent-Aware Input System），不是「加了 AI 的输入法」，也不是「AI 取代输入法」。引擎负责「我输入了什么」，AI 负责「我想表达什么」。**AI 不取代输入引擎，而是编排输入引擎。**

断网、关闭 Full Access、AI 任何一层失败，灵犀都仍是一个完整可用的本地输入法，而不是失效的 AI 外壳。

三层（铁律）：
- **L1 确定性输入引擎**（Rust）：拼音 / 双拼解析、切分、词库、候选生成、编辑、上屏、学习。永不依赖 AI。即现有 `lingxi-engine` 及其依赖。
- **L2 本地预测 AI**：对 L1 的输出做上下文重排与续写；落点是 `SentenceScorer` 接缝与 `Continuation` 对象。失败直接丢弃。
- **L3 生成式 AI / Agent**：用户显式意图——改写、纠错、翻译、回复、语音精炼、Agent 操作。

三轨延迟预算（铁律）：
- **Track A 实时**：≤ 一个输入周期，引擎单键 p99 ≤ 5ms（引擎 spec §4），完全本地、同步。**AI 永不进入 Track A 的同步路径。**
- **Track B 预测**：几十到几百毫秒，异步；结果过期即弃。
- **Track C 生成**：只由用户显式触发；允许 0.5–2s 以上。

为什么重做中文输入法：
- rime：算法与架构极强且成熟，但体验割裂——各桌面各自分支（Windows 小狼毫、macOS 鼠须管），无手机端，无 AI。
- qingjian：有 AI，算法偏弱。
- 二者都没有语音输入，而语音将是输入法最主流的输入方式。

因此五条方向，每一条都是后续 spec 的验收视角：
1. **算法参考 rime**：词级 bigram + 束搜索 Viterbi、音节 DAG、mmap 词库——只学设计，不封装 librime，不复制代码（许可见 §4）。
2. **AI 编排引擎**：统计引擎是离线毫秒级的地板，永远可用；AI 的介入点是候选排序、续写、意图理解与表达，**不是候选生成**——`P(text | phonetic, context, user)` 中 phonetic 由引擎约束，AI 给出 `P(candidate | context)`。
3. **语音是一等输入源**：与键盘、剪贴板同为 Intent 的三个输入源；识别本身由平台提供方完成，Rust 负责听写文本之后的意图与表达。
4. **苹果平台先行，macOS 是第一个宿主**：像素级复刻系统自带「简体拼音」的候选窗、内联 preedit 与快捷键。
5. **跨端统一的边界**：品牌、视觉语言、配置、数据模型、Rust 核心统一；macOS IMK 与 iOS 键盘扩展是两个独立的平台适配器，不共享 UI 与事件层。禁止像 rime 那样按平台分叉成不同产品。

三层的直接约束：
- AI 编排运行时与语音文本侧是 Rust 层子项目（`lingxi-ai`，公开，不联网）；模型与识别的实现是 Swift 提供方（§6）。
- 引擎的 `SentenceScorer` 与 `Learner` 两个 trait 接缝（引擎 spec §5.3、§8.1；分期 4 落地，代码尚未定义）是 L2 与个性化的落点，任何重构不得抹掉。
- 引擎 spec §2 列为 v2 候选的「按键级下一字概率」是 AI 动态热区（架构笔记 §二）的数据源，属战略项而非可选项。
- 设计任何新接口先问三件事：**AI 关闭时它是否仍完整可用？AI 结果是否带 generation？它属于哪一轨？**
- `lingxi-ai` 的具体设计（Scheduler、Intent 数据结构、Provider 接口、端侧模型选型）尚无 spec。先 brainstorm 再立 spec，不在代码里先斩后奏。

## 2. 商业与平台

- 只支持现代苹果生态：macOS 与 iOS 16+；Swift 6 严格并发；不背历史包袱。
- Open Core：Rust 核心开源（MIT OR Apache-2.0），自证隐私安全；Swift 原生 UI 闭源上 App Store，杜绝黑产套壳。
- 三档：买断版（本地引擎 + 原生 UI + 端侧 AI）；Pro 订阅（云端意图预测、知识代理、云端语音）；BYOK（自带 API 密钥）。
- 免费版端侧 L2 / L3 首选 Apple Foundation Models（macOS 26 / iOS 26+），经 `LanguageModelProvider` 抽象接入；不支持的设备退化为 L1。最低系统不因 AI 提高，AI 能力按设备可用性分层（2026-09-23 修订）。
- 详见 `Lingxi_Architecture_Notes.md`。

## 3. 仓库结构与 Open Core 边界（铁律）

```
Lingxi/            私有仓库（本目录）：宪法、架构笔记、截图、私有 spec 与决定、闭源 Swift 宿主（目录未定，候选 apple/）
├── docs/
│   ├── superpowers/{specs,plans}/   私有子项目（Swift 宿主、云端）的 spec 与计划
│   ├── decisions/                   方向决定记录（只追加）
│   └── research/                    外部分析文档
└── lingxi-core/   公开仓库：独立 .git，在父 .gitignore 中；不嵌套、不 submodule、不合并成单仓库
```

- **Open Core 的边界就是目录边界**：`lingxi-core/` 内全部公开，其外全部私有。
- 商业策略、私有笔记、截图、Swift UI、云端服务代码一律不进 `lingxi-core/`，包括 `lingxi-core/docs/`。
- 在 `lingxi-core/` 里的 commit message 也是公开的，不写私有信息。
- 英文名只有拼音 `lingxi` / `Lingxi`（2026-09-21 定案）；不得为项目另起任何英文词作名称或代号，历史代号已从全部文件中删除。

## 4. 许可红线（铁律）

| 来源 | 许可 | 允许 | 禁止 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | 学设计：crate 分层、词图、个人 n-gram、评测方法；**AI 引擎设计**（字级 LM 重打分、云联想序号与防抖、`Predictor` 接缝）（2026-09-23 修订） | 依赖、复制代码 |
| rime-ice（雾凇拼音） | GPL-3.0-only | 数据经 `lx-build import-rime` 导入为可下载的 `base.lx`，以 GPL 分发 | 进安装包；进测试固定件、样例、注释、`--report` 输出 |
| squirrel / librime | GPL-3.0 / BSD-3 | 学 schema 与 translator 设计；librime 另学拼写可信度、纠错、补全、n-best、用户词排序（2026-09-23 修订） | 封装、复制 |
| KeyboardKit | tag ≤ 8.9.0 为 MIT | 提取布局参数与色值 | 引入依赖（v11 二进制闭源） |

- 不引入任何 GPL 代码；不引入任何第三方 UI 依赖。
- 安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。
- `assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`；对外分发前逐个核对（`wikipedia/` 目前缺 GFDL-1.3 全文）。

## 5. 隐私红线（铁律，来自架构笔记 §四）

- 密码框 / 安全输入场景强制断网，任何数据不出设备。
- 上云前本地脱敏 PII；本地 VAD 切除静音，不发无效请求。
- 上下文引擎的历史、用户画像、事务日志只在设备；上下文提取只由 `lingxi-ai` 的 Scheduler 进行，出设备前经脱敏（2026-09-23 修订）。
- 剪贴板只嗅探状态（`hasStrings`），不读内容；读取只经用户主动点击（iOS 16+ 用 `UIPasteControl`）。
- 云端请求用极短生命周期的 session token，不携带用户身份主键。
- 推理侧不落日志，数据随连接释放；账本只记 token 消耗等元数据。

## 6. Rust / Swift 边界（铁律，细则在 `lingxi-core/CLAUDE.md`；2026-09-23 修订）

**Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时。**

- **Rust 层**（`lingxi-core`，全部公开）：**全部 crate 不联网、不调系统 API**；热路径依赖白名单与 unsafe 限制覆盖所有 crate；`tokio` 不进任何 crate。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改。
  - 引擎 crate：现有六个（format / pinyin / dict / lm / engine / cli）加分期 4 的 `lingxi-learning`。
  - `lingxi-ai`（规划中）：编排运行时——Scheduler（debounce、取消、优先级、路由决策）、Generation、Intent 与 Context 状态、Edit Transaction 日志、PII 脱敏与隐私策略、`LanguageModelProvider` / `SpeechProvider` trait。不含任何模型实现，不含网络。
  - `lingxi-ffi`（规划中）：**唯一的 C ABI 边界**，cbindgen 导出；粗粒度（一次 `process(event)` 返回整帧；提供方结果 `deliver(generation, bytes)` 推回）、固定布局 struct、UTF-8 字节切片、opaque handle；词文本零拷贝从 mmap 基址直读（`TextRef::Static { word_id }`）。unsafe 只允许在 `lingxi-format` 与 `lingxi-ffi`。
- **Swift 层**（私有，闭源）：IMKit / UIKit / AppKit、生命周期、权限、UI、音频采集、Core ML、Apple Foundation Models、网络传输、StoreKit、Keychain。Swift 实现 Provider 接口并经 FFI 回调；**Rust 不认识任何 Apple 类型**（不出现 `UITextDocumentProxy`、`IMKInputController` 之类）。
- 引擎单线程；`lingxi-ai` 同为单线程状态机，异步只发生在 Swift 提供方内部，结果经 `deliver` 推回。宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- 数据两层：只读 mmap 静态基座（`seed.lx` / `base.lx`）+ 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。

## 6a. AI 铁律（2026-09-23 新增）

1. **Generation**：每次输入状态变化递增 generation；所有 L2 / L3 结果带 generation，不等于当前值的一律丢弃、永不渲染。
2. **Scheduler 是唯一的 AI 调度点**：负责 debounce（Track B 约 50–150ms、Track C 约 200–500ms 或显式触发）、取消、优先级、模型路由。禁止「每次击键起一个 AI 任务」。
3. **Candidate 与 Continuation 是两种对象**：Continuation 不进候选列表，UI 上有独立区域与明显的 AI 标识；空格永不接受 Continuation。
4. **Edit Transaction**：纠错与改写只回退本输入法产生的文本段，校验 generation 与光标后写回；禁止读整篇文档做 diff 重写。
5. **Provider 抽象**：业务层只认 `LanguageModelProvider` 与 `SpeechProvider`；不写死 Apple FM，不依赖任何模型版本；Apple 系统模型随 OS 变化，prompt 带回归测试。
6. **模型路由**：普通输入与续写走本地；改写、纠错、翻译、回复、语音精炼、Agent 只在用户显式触发后才可上云；快速连续输入不调云端。
7. **退化**：iOS 关闭 Full Access 或任何平台断网时，退化为完整的 L1 输入法。
8. **Intent Bus**：键盘、语音、剪贴板统一为 Intent 的输入源，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。`/润色` 类快捷指令保留为显式意图入口之一。

## 7. 原生体验（铁律，来自架构笔记 §二、§六）

- 复刻对象（2026-09-21 确认）：macOS 系统自带「简体拼音」的**候选窗、内联 preedit、快捷键**；iOS 复刻系统键盘的布局、触控与气泡。
- 方法：截图叠加半透明像素比对（`screenshot/` 有 iPhone / iPad 原生键盘参考图），手工调到肉眼不可分。
- 不用系统 UI 控件堆叠，不引第三方 UI 库；iOS 键盘是一块画布 + 轻量 `struct` 按键 + 自管触控路由 + 二级热区补偿 + `CAShapeLayer` 气泡对象池（细节见笔记 §二）。
- AI 动态热区：底层预测放大高概率按键的感知热区，视觉保持克制。
- iOS 扩展内存上限因设备而异，苹果无固定承诺；以真机 `phys_footprint` 控峰值，iOS 子项目的 jetsam spike 给出本项目自己的预算（2026-09-23 修订）。

## 8. 语音路由（2026-09-23 修订）

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | Lingxi Voice 完整体验：Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达） | 无扩展沙盒限制，是完整 AI 语音的实验场 |
| iOS 键盘扩展 | 无麦克风权限：系统听写按钮 → 文本变化检测 → AI 精炼（Track C） | Apple 明确限制，且 HIG 不建议重复系统听写 |
| iOS 主 App | 同 macOS 完整体验 | 主 App 无扩展限制 |
| 云端语音 | 只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码 | 与 §6 一致 |

作废：Rust 内集成端侧识别、iOS 免费版借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。

## 9. 子项目顺序（2026-09-23 修订）

```
Rust 层（lingxi-core，公开）：引擎分期 0–3.5 已合入 main
1. 引擎分期 4：学习与落盘（lingxi-learning、Learner）
   写 spec 时先裁决停放项：§7.3 整句按 exact_keys 分层缺陷、补全进不了首页、librime 两条排序规则
2. lingxi-ffi + macOS 薄宿主（只接 Track A）
   交付：能日常使用、像素级复刻系统简体拼音候选窗 / 内联 preedit / 快捷键的离线输入法
   spec：公开 ffi spec（lingxi-core）+ 私有宿主 spec（本仓库 docs/superpowers/specs/）
3. lingxi-ai 编排运行时 + macOS 第一个 Provider（Apple Foundation Models）
   交付：Track B 重排（SentenceScorer）、Continuation、Track C 改写 / 纠错（Edit Transaction）
   spec：公开 lingxi-ai spec + 私有 provider spec
4. 引擎分期 5 性能收口（SpanCache、bench、λ / backoff 调参）；可与 3 穿插；真机数字回填引擎 spec §4
5. macOS 语音：SpeechProvider + 精炼流水线
6. iOS：键盘扩展（内存 spike、听写 + 精炼）、主 App
```

- 2026-09-21 的「AI + 语音先于任何宿主」作废，理由见 `docs/decisions/2026-09-23-direction-revision.md` D4。
- 每个子项目各自 brainstorm 立 spec；不跨子项目偷跑。

## 10. 工作流（铁律）

- **spec 是唯一真相**。先 brainstorm 再立 spec，spec 逐节确认后写计划，计划按任务 TDD 实施。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。
- 公开子项目的 spec / 计划在 `lingxi-core/docs/superpowers/{specs,plans}/`；私有子项目（Swift 宿主、云端）与方向修订的放本目录 `docs/superpowers/{specs,plans}/`，不进 `lingxi-core/`。
- 计划用 superpowers `writing-plans` 格式，实施用 `subagent-driven-development` 或 `executing-plans`，代码改动在 git worktree 里做，`--ff-only` 合回 main。
- 代码之外的决定（取舍、停放的发现、数据状态）记入 Claude 持久记忆、`docs/decisions/` 或 spec，不靠对话记忆。
- 提交 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。
- 每个子项目的验收指标写进 spec 并可复现测量（引擎的样板：spec §4 + `lingxi eval`）。

## 11. 文档地图

| 文件 | 内容 |
|---|---|
| `Lingxi_Architecture_Notes.md` | 全项目架构笔记（商业、Swift 渲染与触控、C ABI、AI 编排与隐私、语音、UI 复刻） |
| `docs/superpowers/specs/2026-09-23-direction-revision-design.md` | 2026-09-23 方向修订（本文件当前版本的依据） |
| `docs/decisions/2026-09-23-direction-revision.md` | 四项决定与理由（短版） |
| `docs/research/架构定位.md` | Rust / Swift 分工与 FFI 的外部分析 |
| `docs/research/AI定位.md` | 三层三轨、Intent Bus、语音约束的外部分析 |
| `lingxi-core/CLAUDE.md` | 引擎硬约束、架构概览、命令 |
| `lingxi-core/docs/superpowers/specs/2026-09-19-core-engine-design.md` | 引擎 v1 设计（状态行记录已合入的计划与逐处修订） |
| `lingxi-core/docs/superpowers/plans/` | 计划 1–3、3.5（已实施） |
| `lingxi-core/docs/eval/` | 评测基线与剪枝对比 |
| `lingxi-core/docs/data/` | `base.lx` 构建配方与构建报告 |
| `screenshot/` | iPhone / iPad 原生键盘参考截图 |
````

- [ ] **Step 3: 跑验收**

重跑 Step 1 命令。期望：第一个 `0`，第二个 ≥ 9。再逐节对照 spec §3.1–§3.10，确认条款无增删。

- [ ] **Step 4: 提交**

```bash
cd /Volumes/TBU/Workspace/Lingxi && git add CLAUDE.md && git commit -m "docs: 宪法改为意图感知输入系统——三层三轨、Rust 编排 Swift 传输、C ABI 单一边界、AI 铁律、语音与顺序重排"
```

---

### Task 3: 修订架构笔记 `Lingxi_Architecture_Notes.md`

**Files:**
- Modify（整文件覆盖）: `Lingxi_Architecture_Notes.md`

**Interfaces:**
- Consumes: Task 2 宪法 §6、§6a、§8 的措辞。

- [ ] **Step 1: 写验收条件**

```bash
cd /Volumes/TBU/Workspace/Lingxi && grep -c -E 'UniFFI|50MB|whisper\.cpp|SFSpeechRecognizer|Opus|DashMap|SQLite' Lingxi_Architecture_Notes.md; grep -c -E 'C ABI|三层|Track A|Intent Bus|SpeechProvider|deliver' Lingxi_Architecture_Notes.md
```
现在期望：第一个 ≥ 6，第二个 `0`。改完期望：第一个 `0`，第二个 ≥ 6。

- [ ] **Step 2: 用下面的全文覆盖**

````markdown
# 灵犀 (Lingxi) 中文输入法架构笔记

2026-09-23 修订 §二、§三、§四、§五，依据 `docs/superpowers/specs/2026-09-23-direction-revision-design.md`；铁律以 `CLAUDE.md` 为准，本文是展开说明。

## 一、 核心定位与商业策略
*   **现代系统锁定**：放弃历史包袱，仅支持现代苹果系统生态（如 iOS 16+），以全面释放 Swift 6 严格并发检查（Strict Concurrency）和现代内存管理的潜力。
*   **Open Core 商业模式**：底层 Rust 核心引擎（数据处理、AI 编排）开源，自证隐私安全并建立技术声誉；上层 Swift 极致原生 UI 闭源，作为 App Store 上架创收的护城河，杜绝黑产套壳。
*   **商业闭环与双模架构**：基础买断版提供极速本地引擎、原生 UI 与端侧 AI；Pro 订阅版提供云端意图预测与知识代理服务；同时提供 BYOK（自带 API 密钥）模式供极客选择。

## 二、 极致性能的前端渲染与触控引擎 (Swift 端)
iOS 扩展内存上限因设备而异且苹果无固定承诺，以真机 `phys_footprint` profiling 控峰值；在此约束下放弃系统 UI 控件，采用纯数学计算与 GPU 加速。
*   **按键降维**：键盘是一块单一画布，将按键定义为轻量级 `struct`（包含 `renderFrame` 和 `hitFrame`），在初始化时一次性计算好布局。
*   **原始触控路由**：开启多点触控，通过接管 `touchesBegan/Moved/Ended`，以 `UITouch` 内存地址为 ID，追踪手指生命周期与滑动平移。
*   **二级热区补偿 (Fat-Finger)**：先通过 `contains` 进行快速命中；若未命中，计算触摸点到各按键中心点的欧式距离，路由给最近按键，实现极速盲打容错。
*   **AI 动态热区变形**：底层引擎预测后续可能输入的字符，Swift 在内存中静默放大这些高概率字符的物理感知热区，视觉保持克制。
*   **原生放大气泡**：弃用 `draw(_:)` 重绘，使用 `UIBezierPath` 绘制气泡，交由硬件加速的 `CAShapeLayer` 渲染，开启硬件栅格化 (`shouldRasterize`)，并严格设定阴影路径 (`shadowPath`) 避免离屏渲染开销。
*   **全局对象池**：内存中仅维持 1-2 个气泡实例，滑动时通过 `CATransaction` 关闭隐式动画，直接平移坐标和更新文本，实现 120Hz 下的无缝状态复用。

## 三、 高性能双层词库与 C ABI 桥接 (Rust 核心)
Swift 掌握平台，Rust 掌握语言引擎与 AI 编排运行时；两者之间只有一条极窄的 C ABI。
*   **单一 C ABI 边界**：`lingxi-ffi` 用 cbindgen 导出少量粗粒度函数——一次 `process(event)` 在 Rust 内完成解析、状态更新、查词、候选生成与排序后返回整帧；固定布局 struct、UTF-8 字节切片、opaque handle；Swift 提供方的异步结果用 `deliver(generation, bytes)` 推回。不做细粒度逐候选调用，不做复杂对象自动映射。Rust 不认识任何 Apple 类型。
*   **Zero-Copy 热路径**：Rust 核心将底层 mmap 的内存基地址传给 Swift。高频查词时，Rust 仅返回带有偏移量（Offset）和长度（Length）的轻量 Token（`TextRef::Static { word_id }`）。Swift 通过 `String(bytesNoCopy:)` 直接读取，实现 O(1) 内存分配。
*   **静态与动态词库解耦**：
    *   **静态基座层**：使用 mmap 映射只读的二进制核心词库（`.lx`，覆盖 95% 场景），零内存分配。
    *   **动态增量层**：引擎单线程持有用户词与个人 n-gram 的内存表；落盘线程只收不可变快照，防抖后以 TSV 原子写入（引擎 spec §8）。
*   **无感自生长融合**：查词时在内存中对两层结果进行零拷贝合并重排；用户上屏选词时自动更新动态权重，彻底抛弃让用户手动导入词库的落后体验。

## 四、 AI 编排与隐私合规架构
AI 不取代输入引擎，而是编排输入引擎；Rust 编排、Swift 传输。
*   **三层**：L1 确定性输入引擎（Rust，永不依赖 AI）；L2 本地预测 AI（重排与续写，落点 `SentenceScorer` 与 `Continuation`，失败即弃）；L3 生成式 AI / Agent（用户显式意图：改写、纠错、翻译、回复、语音精炼、Agent）。
*   **三轨**：Track A 实时（同步本地，AI 永不进入）；Track B 预测（异步几十到几百毫秒，结果带 generation，过期即弃）；Track C 生成（显式触发，允许秒级）。`lingxi-ai` 的 Scheduler 是唯一调度点，负责 debounce、取消、优先级与模型路由。
*   **Intent Bus**：键盘、语音、剪贴板三个输入源统一为 Intent，路由到 Text Entry / Rewrite / Action；AI 功能不做成按钮集合。纠错与改写只经 Edit Transaction 回退本输入法产生的文本段，不 diff 整篇文档。
*   **Provider 抽象**：业务层只认 `LanguageModelProvider` / `SpeechProvider`；Apple Foundation Models、Core ML、云端 LLM 都是 Swift 侧的实现，经 FFI 回调进 Rust；不锁定任何模型版本。
*   **零弹窗上下文回复**：利用 `UIPasteboard.general.hasStrings` 仅嗅探剪贴板状态，不读取内容，从而避免触发系统警告。UI 呈现微小的「帮我回复」提示，诱导用户主动点击（iOS 16+ 采用 `UIPasteControl` 按钮实现无弹窗安全读取）。
*   **快捷指令模式**：引入 CLI 哲学，使用 `/润色`、`/翻译` 等前缀直接唤起大模型进行文本重构，作为订阅制核心价值；它是显式意图入口之一，不是按钮集合。
*   **数据隔离与零知识计费**：
    *   **客户端拦截**：遇密码框强制断网；本地正则脱敏 PII 敏感信息（在 `lingxi-ai` 内、出 FFI 前完成）；本地 VAD 切除静音避免无效云端请求。
    *   **临时鉴权**：通过极短生命周期的 Session Token 发起请求，不携带用户身份主键。
    *   **纯内存推理**：API 网关与推理容器关闭日志落地，数据随连接断开释放，仅向账本服务广播 Token 消耗量等元数据进行盲盒扣费。

## 五、 多端语音输入路由策略
识别是平台提供方，Rust 只管听写文本之后的意图与表达。
*   **macOS 端**：Lingxi Voice 完整体验——Swift 采音 + `SpeechProvider`（Core ML whisper 或系统识别）→ Rust 精炼流水线（听写文本 → 意图 → 表达）。无扩展沙盒限制，是完整 AI 语音的实验场。
*   **iOS 键盘扩展**：无麦克风权限。系统听写按钮 → 文本变化检测 → AI 精炼（Track C）。不重复系统听写。
*   **iOS 主 App**：同 macOS 完整体验。
*   **云端语音**：只是 `SpeechProvider` 的一种实现，由 Swift 传输；扩展端不录音、不编码。
*   作废（2026-09-23）：Rust 内集成端侧识别、iOS 免费版借用系统识别器、iOS Pro 扩展端 VAD + 音频编码上云。

## 六、 开源 UI 复刻参考指南
不引入任何第三方依赖以保障底层资源，但可通过分析开源库提取原生视觉规范。
*   **数据字典提取**：参考 `KeyboardKit`，提取系统键盘在不同屏幕尺寸下的布局参数、边距、间距以及深浅模式的精准 Hex 色值常量。
*   **纯代码拓扑借鉴**：参考 `TastyImitationKeyboard`，借鉴其基于纯数学坐标推导的触控点补偿算法与气泡 `UIBezierPath` 连续圆角实现思路。
*   **开发验证**：利用截图叠加与半透明度对比（Pixel-Matching），以像素级精度手工调校界面，确保视觉感受与原生完美重合。
````

- [ ] **Step 3: 跑验收**

重跑 Step 1 命令。期望：第一个 `0`，第二个 ≥ 6。

- [ ] **Step 4: 提交**

```bash
cd /Volumes/TBU/Workspace/Lingxi && git add Lingxi_Architecture_Notes.md && git commit -m "docs: 架构笔记同步方向修订——C ABI 桥接、三层三轨与 Intent Bus、语音归平台提供方、去掉固定内存数字"
```

---

### Task 4: 公开仓库 `lingxi-core`：`CLAUDE.md` 与引擎 spec

**Files:**
- Modify: `lingxi-core/CLAUDE.md`（三处硬约束、crate 图、计划行）
- Modify: `lingxi-core/docs/superpowers/specs/2026-09-19-core-engine-design.md`（状态行第 4 行、§1 首段、§2、§3 首行、§5.3 图、§13）

**Interfaces:**
- Consumes: 宪法 §6 的 crate 名 `lingxi-ai`、`lingxi-ffi` 与顺序 §9。
- 不得写入：Apple Foundation Models、免费版 / Pro、Swift 细节、云端协议。

- [ ] **Step 1: 写验收条件**

```bash
cd /Volumes/TBU/Workspace/Lingxi/lingxi-core && grep -c 'lingxi-ai\|lingxi-ffi' CLAUDE.md docs/superpowers/specs/2026-09-19-core-engine-design.md; grep -c '2026-09-23 修订（方向）' docs/superpowers/specs/2026-09-19-core-engine-design.md; grep -c -E 'Foundation Models|免费版|Pro 订阅|UniFFI' CLAUDE.md docs/superpowers/specs/2026-09-19-core-engine-design.md; sed -n '4p' docs/superpowers/specs/2026-09-19-core-engine-design.md | cut -c1-12
```
现在期望：第一行两个文件都 `0`；第二个 `0`；第三个两个文件都 `0`；第四个输出 `- 状态：设计已`。改完期望：第一个两个文件都 ≥ 2；第二个 ≥ 5；第三个仍都 `0`；第四个不变。

- [ ] **Step 2: 改 `lingxi-core/CLAUDE.md` 硬约束三处**

把
```
- 引擎 crate（lingxi-format / pinyin / dict / lm / engine / learning）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，引擎一行不改。
```
改为
```
- **全部** crate（引擎 lingxi-format / pinyin / dict / lm / engine / learning，以及规划中的 lingxi-ai / lingxi-ffi）不调用系统 API、不联网；文件 I/O 只在加载与落盘入口。判定：宿主从 macOS IMK 换成 iOS 扩展或 CLI，Rust 层一行不改（2026-09-23 修订：原只限引擎 crate）。
```
把
```
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进引擎；rayon 只准在 tools/。
```
改为
```
- 热路径依赖白名单：memmap2、zerocopy、thiserror、foldhash、log。serde 只准在 tools/ 与 lingxi-cli；tokio 不进任何 crate；rayon 只准在 tools/。
```
把
```
- unsafe 只允许在 lingxi-format，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
```
改为
```
- unsafe 只允许在 lingxi-format 与（规划中的）lingxi-ffi，每处写明不变量；其余 crate `#![forbid(unsafe_code)]`。
```

- [ ] **Step 3: 改 `lingxi-core/CLAUDE.md` 计划行与 crate 图**

把
```
- 计划：`docs/superpowers/plans/`（计划 1–3、3.5 = 分期 0–3、3.5 已合入 main；分期 4 学习与落盘、分期 5 性能收口未做）
```
改为
```
- 计划：`docs/superpowers/plans/`（计划 1–3、3.5 = 分期 0–3、3.5 已合入 main；分期 4 学习与落盘、分期 5 性能收口未做）
- 子项目顺序（2026-09-23 修订）：分期 4 → lingxi-ffi + macOS 薄宿主 → lingxi-ai → 分期 5 → 语音 → iOS；细节在父目录 `../CLAUDE.md` §9
```
在 crate 图里，把
```
  ← lingxi-cli      `lingxi query` / `lingxi eval`（`bench` 在分期 5）
```
改为
```
  ← lingxi-cli      `lingxi query` / `lingxi eval`（`bench` 在分期 5）
  ← lingxi-ai       （规划中）编排运行时：Scheduler、Generation、Intent 与 Context 状态、Edit Transaction、脱敏策略、Provider trait；不含模型实现与网络；另立 spec
  ← lingxi-ffi      （规划中）唯一 C ABI 边界（cbindgen）：粗粒度 process(event) → Frame，deliver(generation, bytes) 推回；另立 spec
```

- [ ] **Step 4: 改引擎 spec 状态行（第 4 行，单行追加）**

在第 4 行末尾（现以「评测见 docs/eval/2026-09-23-phase-3-5.md」结束）追加：
```
；2026-09-23 按方向修订 spec（私有仓库 `docs/superpowers/specs/2026-09-23-direction-revision-design.md`）修订 §1、§2、§3、§5.3、§13，修订处标「2026-09-23 修订（方向）」
```
注意：追加在同一行内，不换行。

- [ ] **Step 5: 改引擎 spec §1、§2、§3**

§1 首段，把
```
灵犀（Lingxi）是面向现代苹果生态（macOS 与 iOS 16+）的 AI 中文输入法——键盘与语音都以 AI 为基底，本引擎是离线毫秒级的地板而非天花板（2026-09-21 修订：原写「面向 iOS 16+ 的中文输入法」）。
```
改为
```
灵犀（Lingxi）是面向现代苹果生态（macOS 与 iOS 16+）的意图感知输入系统——本引擎是 L1 确定性层，离线毫秒级、永不依赖 AI；AI 编排引擎而不取代引擎（2026-09-23 修订（方向）：原写「AI 中文输入法——键盘与语音都以 AI 为基底」；2026-09-21 修订：原写「面向 iOS 16+ 的中文输入法」）。
```
§2「v1 不包含」列表，在
```
- 神经重排；只留 `SentenceScorer` 接缝。
```
之后加一行
```
- `Continuation`（AI 续写）对象、AI 调度与 generation 属 `lingxi-ai`，不属引擎；引擎只暴露 `SentenceScorer` 接缝（2026-09-23 修订（方向））。
```
§3 表首行，把
```
| 子项目顺序 | 引擎 → AI + 语音（Rust 层）→ macOS 宿主（IMKit + FFI）→ iOS 键盘扩展（2026-09-21 修订：原为「引擎 → iOS UI → FFI 集成 → AI → 语音 → macOS」） | 引擎是最大未知，且不依赖 UI 即可测；AI 与语音是产品基底且平台无关，先于任何宿主；macOS 无内存沙盒、可端侧语音，先做第一个宿主 |
```
改为
```
| 子项目顺序 | 引擎分期 4 → lingxi-ffi + macOS 薄宿主 → lingxi-ai 编排运行时 → 引擎分期 5 → macOS 语音 → iOS（2026-09-23 修订（方向）：原为「引擎 → AI + 语音（Rust 层）→ macOS 宿主 → iOS」；2026-09-21 修订：原为「引擎 → iOS UI → FFI 集成 → AI → 语音 → macOS」） | 引擎是最大未知，且不依赖 UI 即可测；模型与识别提供方在宿主侧，AI 层离不开宿主验证，且引擎需要真实宿主来定 C ABI 形状；macOS 无扩展沙盒，先做第一个宿主 |
```

- [ ] **Step 6: 改引擎 spec §5.3 图与 §13**

§5.3 图里，在
```
lingxi-cli        query / explain / eval / bench
```
之后加两行
```
lingxi-ai         （规划中，2026-09-23 修订（方向））编排运行时：Scheduler、Generation、Intent 与 Context 状态、Edit Transaction、脱敏策略、Provider trait；依赖 engine；不含模型实现与网络；另立 spec
lingxi-ffi        （规划中）唯一 C ABI 边界（cbindgen）：粗粒度 process(event) → Frame、固定布局 struct、opaque handle、deliver(generation, bytes)；依赖 engine 与 ai；另立 spec
```
§13 末尾（最后一条以「（2026-09-23 修订（分期 3.5 最终评审））」结束）之后加一条
```
- `SentenceScorer` 不放在 Track A 同步路径内：L2 重排结果经 generation 异步回填，接缝的最终签名在 lingxi-ai spec 定；引擎侧只保证前 K 条整句可被外部重打分（2026-09-23 修订（方向））。
```

- [ ] **Step 7: 跑验收与代码确认**

重跑 Step 1 命令，核对期望。再确认未动代码：
```bash
cd /Volumes/TBU/Workspace/Lingxi/lingxi-core && git status --short && cargo test --workspace -q 2>&1 | tail -3
```
期望：`git status` 只列 `CLAUDE.md` 与引擎 spec 两个 ` M`；测试全过。

- [ ] **Step 8: 提交（公开仓库，message 无私有信息）**

```bash
cd /Volumes/TBU/Workspace/Lingxi/lingxi-core && git add CLAUDE.md docs/superpowers/specs/2026-09-19-core-engine-design.md && git commit -m "docs: 硬约束覆盖全部 crate，crate 图加规划中的 lingxi-ai 与 lingxi-ffi，子项目顺序改为分期 4 → ffi + 宿主 → ai"
```

---

### Task 5: 持久记忆更新

**Files:**
- Modify: `/Users/zouguojun/.claude/projects/-Volumes-TBU-Workspace-Lingxi/memory/project-lingxi-ime-decisions.md`
- Modify: `/Users/zouguojun/.claude/projects/-Volumes-TBU-Workspace-Lingxi/memory/project-lingxi-plan1-status.md`
- Modify: `/Users/zouguojun/.claude/projects/-Volumes-TBU-Workspace-Lingxi/memory/MEMORY.md`

- [ ] **Step 1: 写验收条件**

```bash
cd /Users/zouguojun/.claude/projects/-Volumes-TBU-Workspace-Lingxi/memory && grep -c 'D1–D4\|2026-09-23' project-lingxi-ime-decisions.md; grep -c 'D1–D4' MEMORY.md; grep -c '分期 4 spec 先裁决' project-lingxi-plan1-status.md
```
现在期望：`0`、`0`、`0`。改完期望：≥ 2、`1`、`1`。

- [ ] **Step 2: 改 `project-lingxi-ime-decisions.md`**

把首段的
```
灵犀 (Lingxi) 是一个面向 iOS 16+ 的中文输入法，架构思想在项目根目录的 `Resonance_Architecture_Notes.md`。
```
改为
```
灵犀 (Lingxi) 是面向 macOS 与 iOS 16+ 的意图感知输入系统（2026-09-23 定案），架构笔记在 `Lingxi_Architecture_Notes.md`，宪法在 `CLAUDE.md`。
```
把 2026-09-19 列表里的
```
- 子项目顺序：Rust 核心引擎 → iOS 键盘 UI 壳 → FFI/真机集成 → AI 云端 → 语音 → macOS。第一个 spec 在 `Lingxi/lingxi-core/docs/superpowers/specs/2026-09-19-core-engine-design.md`（独立 git 仓库，MIT OR Apache-2.0）。
```
改为
```
- 子项目顺序（2026-09-23 第三次定案，D4）：引擎分期 4 学习 → `lingxi-ffi` + macOS 薄宿主（只接 Track A）→ `lingxi-ai` + Apple FM 提供方 → 引擎分期 5 → macOS 语音 → iOS。作废 2026-09-21「AI + 语音先于任何宿主」与 2026-09-19「引擎 → iOS UI → FFI → AI → 语音 → macOS」。第一个 spec 在 `Lingxi/lingxi-core/docs/superpowers/specs/2026-09-19-core-engine-design.md`（独立 git 仓库，MIT OR Apache-2.0）。
```
在「**Why:**」行之前插入一段：
```
**2026-09-23 方向修订 D1–D4**（spec `Lingxi/docs/superpowers/specs/2026-09-23-direction-revision-design.md`，决定短版 `Lingxi/docs/decisions/2026-09-23-direction-revision.md`）：D1 Rust 编排、Swift 传输——`lingxi-ai` 是公开 crate 且不联网，模型与网络由 Swift 实现 Provider 接口；D2 手写 C ABI 单一边界（`lingxi-ffi`，cbindgen，`deliver(generation, bytes)`），UniFFI 废止；D3 语音识别是平台提供方（`SpeechProvider`），iOS 扩展无麦克风只能系统听写 + AI 精炼；D4 顺序见上。宪法新增 §6a 八条 AI 铁律（Generation、Scheduler 唯一调度点、Candidate/Continuation 分离、Edit Transaction、Provider 抽象、模型路由、Full Access 退化、Intent Bus）。参考分工：L1 学 librime，L2/L3 学 qingjian（`qingjian-neural` 字级 LM 重打分、`qingjian-predict` 序号 + 防抖、`Predictor` 接缝），均只学设计。「50MB」已从全部文档删除，改为真机 profiling。
```

- [ ] **Step 3: 改 `project-lingxi-plan1-status.md`**

把
```
**How to apply:** when writing the Plan 4 (learning / multi-dict) and Plan 5 (SpanCache / bench / tuning) specs, resolve these first.
```
改为
```
**How to apply:** when writing the Plan 4 (learning / multi-dict) and Plan 5 (SpanCache / bench / tuning) specs, resolve these first. 宪法 §9（2026-09-23）要求分期 4 spec 先裁决三项停放项：§7.3 整句按 exact_keys 分层缺陷、补全进不了首页、librime 两条排序规则（细节在 [[project-lingxi-phase-3-5-spelling]]）。
```

- [ ] **Step 4: 改 `MEMORY.md` 索引行**

把
```
- [Lingxi IME decisions](project-lingxi-ime-decisions.md) — 英文名定为 lingxi（Resonance 退役）、两仓库：Lingxi/ 私有 + lingxi-core/ 公开、引擎方案 A、qingjian 只学设计、雾凇经导入器进可下载的 base.lx、spec 路径
```
改为
```
- [Lingxi IME decisions](project-lingxi-ime-decisions.md) — 英文名 lingxi、两仓库、引擎方案 A、许可边界；2026-09-23 方向修订 D1–D4：意图感知输入系统、Rust 编排 Swift 传输、C ABI 单一边界、语音归平台、顺序 分期 4 → ffi + macOS → lingxi-ai
```

- [ ] **Step 5: 跑验收**

重跑 Step 1 命令。期望：≥ 2、`1`、`1`。记忆目录不是 git 仓库，无提交。

---

### Task 6: 总验收（spec §9）

- [ ] **Step 1: 跑 spec §9 全部检查**

```bash
cd /Volumes/TBU/Workspace/Lingxi && grep -c -E 'UniFFI|50MB|whisper\.cpp|SFSpeechRecognizer|Opus|DashMap|主路径是 AI' CLAUDE.md Lingxi_Architecture_Notes.md; grep -rl 'UniFFI' lingxi-core --include='*.md' --exclude-dir=target --exclude-dir=eval --exclude-dir=data; git log --oneline -5; git status --short
cd /Volumes/TBU/Workspace/Lingxi/lingxi-core && git log --oneline -2 && git status --short
```
期望：第一个 grep 两个文件都 `0`；`grep -rl` 无输出（若 `docs/eval/` 或 `docs/data/` 命中则记录不改）；私有仓库有 Task 1–3 三个 `docs:` 提交且工作树干净；公开仓库有 Task 4 一个提交且工作树干净。

- [ ] **Step 2: 逐条对照 spec §3 与宪法**

打开 spec §3.1–§3.10 与新 `CLAUDE.md` 对应节，确认每条条款都在、无新增条款。发现偏差直接改宪法并追加一个 `docs:` 提交。

- [ ] **Step 3: 向用户汇报**

列出：三个仓库/目录的提交号、验收 grep 结果、未做的事（spec §8 全部）、发现的偏差。
