# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# 灵犀（Lingxi）项目宪法

本文件覆盖 `Lingxi/` 及其全部子目录，包括公开仓库 `lingxi-core/`（引擎专用规则、命令与架构概览见 `lingxi-core/CLAUDE.md`）。本文件定「为什么做、做什么、什么不能做」；`lingxi-core/CLAUDE.md` 定「引擎怎么做」。两者冲突以本文件为准，但本文件不放松引擎的任何技术硬约束。

交流、文档、注释用中文；标识符、命令、提交类型用英文。

## 1. 定位：一款 AI 输入法（2026-09-21 定案）

灵犀**是一款 AI 输入法，不是「集成了 AI 的输入法」**。键盘输入与语音输入都以 AI 为基底；AI 不是插件、不是 Pro 附加功能，而是所有输入通道共同的地基。

为什么重做中文输入法：
- rime：算法与架构极强且成熟，但体验割裂——各桌面各自分支（Windows 小狼毫、macOS 鼠须管），无手机端，无 AI。
- qingjian：有 AI，算法偏弱。
- 二者都没有语音输入，而语音将是输入法最主流的输入方式。

因此五条方向，每一条都是后续 spec 的验收视角：
1. **算法参考 rime**：词级 bigram + 束搜索 Viterbi、音节 DAG、mmap 词库——只学设计，不封装 librime，不复制代码（许可见 §4）。
2. **AI 为基底**：统计引擎是离线毫秒级的地板，永远可用，但不是天花板；排序、预测、纠错、语音识别的主路径是 AI。
3. **语音是一等公民**：与键盘同级的输入通道，不是附属功能。
4. **苹果平台先行，macOS 是第一个宿主**：像素级复刻系统自带「简体拼音」的候选窗、内联 preedit 与快捷键。
5. **跨端统一**：同一品牌、同一视觉语言、同一配置与数据模型；禁止像 rime 那样按平台分叉成不同产品。

「AI 为基底」的直接约束：
- **AI 与语音是 Rust 层的子项目**（2026-09-21 定案）：平台无关、与引擎同在 `lingxi-core/`（公开），优先级排在任何宿主之前。宿主只做音频采集、系统 API 适配与 UI。它们不受引擎 crate 的「不联网、不调系统 API」白名单约束——但必须是独立 crate，各自在 spec 里定自己的依赖与边界，不得把网络或平台依赖带进引擎 crate。
- 引擎的 `SentenceScorer`（对前 K 条整句重打分）与 `Learner` 两个 trait 接缝（spec §5.3、§8.1；分期 4 落地，代码尚未定义）是 AI 重排与个性化的落点，任何重构不得抹掉。
- spec §2 列为 v2 候选的「按键级下一字概率」是 AI 动态热区（架构笔记 §二）的数据源，属战略项而非可选项。
- 具体 AI 架构（端侧模型选型、与词图的融合方式、云端协议、语音模型）**尚无 spec**。先 brainstorm 再立 spec，不在代码里先斩后奏。
- 设计任何新接口时先问：AI 层能否作为主路径接进来，而不是作为后处理挂上去？

## 2. 商业与平台

- 只支持现代苹果生态：macOS 与 iOS 16+；Swift 6 严格并发；不背历史包袱。
- Open Core：Rust 核心开源（MIT OR Apache-2.0），自证隐私安全；Swift 原生 UI 闭源上 App Store，杜绝黑产套壳。
- 三档：买断版（本地引擎 + 原生 UI + 端侧语音）；Pro 订阅（云端意图预测、知识代理、云端语音）；BYOK（自带 API 密钥）。
- 详见 `Lingxi_Architecture_Notes.md`。

## 3. 仓库结构与 Open Core 边界（铁律）

```
Lingxi/            私有仓库（本目录）：架构笔记、截图、闭源 Swift 宿主（目录未定，候选 apple/）
└── lingxi-core/   公开仓库：独立 .git，在父 .gitignore 中；不嵌套、不 submodule、不合并成单仓库
```

- **Open Core 的边界就是目录边界**：`lingxi-core/` 内全部公开，其外全部私有。
- 商业策略、私有笔记、截图、Swift UI、云端服务代码一律不进 `lingxi-core/`，包括 `lingxi-core/docs/`。
- 在 `lingxi-core/` 里的 commit message 也是公开的，不写私有信息。
- 英文名只有拼音 `lingxi` / `Lingxi`（2026-09-21 定案）；不得为项目另起任何英文词作名称或代号，历史代号已从全部文件中删除。

## 4. 许可红线（铁律）

| 来源 | 许可 | 允许 | 禁止 |
|---|---|---|---|
| qingjian | GPL-3.0-or-later | 学设计（crate 分层、词图、个人 n-gram、评测方法） | 依赖、复制代码 |
| rime-ice（雾凇拼音） | GPL-3.0-only | 数据经 `lx-build import-rime` 导入为可下载的 `base.lx`，以 GPL 分发 | 进安装包；进测试固定件、样例、注释、`--report` 输出 |
| squirrel / librime | GPL-3.0 / BSD-3 | 学 schema 与 translator 设计 | 封装、复制 |
| KeyboardKit | tag ≤ 8.9.0 为 MIT | 提取布局参数与色值 | 引入依赖（v11 二进制闭源） |

- 不引入任何 GPL 代码；不引入任何第三方 UI 依赖。
- 安装包只带宽松许可的 `seed.lx`；`base.lx` 首启从我方服务器下载。
- `assets/licenses/` 每个来源带 LICENSE 与来源说明，`lx-build` 生成 `NOTICE`；对外分发前逐个核对（`wikipedia/` 目前缺 GFDL-1.3 全文）。

## 5. 隐私红线（铁律，来自架构笔记 §四）

- 密码框 / 安全输入场景强制断网，任何数据不出设备。
- 上云前本地脱敏 PII；本地 VAD 切除静音，不发无效请求。
- 剪贴板只嗅探状态（`hasStrings`），不读内容；读取只经用户主动点击（iOS 16+ 用 `UIPasteControl`）。
- 云端请求用极短生命周期的 session token，不携带用户身份主键。
- 推理侧不落日志，数据随连接释放；账本只记 token 消耗等元数据。

## 6. 引擎边界（铁律，细则在 `lingxi-core/CLAUDE.md`）

- 引擎平台无关：宿主从 macOS IMK 换成 iOS 键盘扩展或 CLI，引擎一行不改。
- 引擎单线程；宿主按值拿 `Frame`；按键处理永不 panic、永不返回错误。
- FFI 走 UniFFI：控制面（配置、连接、状态机）用 UniFFI 标准接口；数据面（高频查词）零拷贝——`TextRef::Static { word_id }` 让 Swift 从 mmap 基址直读词文本。
- 数据两层：只读 mmap 静态基座（`seed.lx` / `base.lx`）+ 内存动态学习层防抖落盘 TSV；用户永不手动导入词库。

## 7. 原生体验（铁律，来自架构笔记 §二、§六）

- 复刻对象（2026-09-21 确认）：macOS 系统自带「简体拼音」的**候选窗、内联 preedit、快捷键**；iOS 复刻系统键盘的布局、触控与气泡。
- 方法：截图叠加半透明像素比对（`screenshot/` 有 iPhone / iPad 原生键盘参考图），手工调到肉眼不可分。
- 不用系统 UI 控件堆叠，不引第三方 UI 库；iOS 键盘是一块画布 + 轻量 `struct` 按键 + 自管触控路由 + 二级热区补偿 + `CAShapeLayer` 气泡对象池（细节见笔记 §二）。
- AI 动态热区：底层预测放大高概率按键的感知热区，视觉保持克制。

## 8. 语音路由（来自架构笔记 §五）

| 端 | 方案 | 理由 |
|---|---|---|
| macOS | `whisper.cpp` + Core ML 端侧，走 Neural Engine | 无内存沙盒限制，零网络成本，隐私最优 |
| iOS 免费版 | 系统 `SFSpeechRecognizer` | 推理开销转嫁系统守护进程，避开 50MB 扩展内存红线 |
| iOS Pro | 扩展端只做 VAD + Opus 编码，WebSocket 流式到云端 GPU | 质量上限 |

## 9. 子项目顺序（2026-09-21 修订）

```
Rust 层（lingxi-core，公开）
  引擎：分期 0–3 已合入 main；分期 4 学习与落盘、分期 5 性能收口待做
  AI + 语音：第一优先——重排 / 预测 / 纠错，VAD 与语音识别流水线，端侧与云端接口
→ macOS 宿主（IMKit 输入法 + UniFFI 桥接）
→ iOS 键盘扩展（含 jetsam `phys_footprint` spike）
```

- 原顺序「引擎 → iOS UI → FFI → AI → 语音 → macOS」已于 2026-09-21 作废；spec §1 / §3 同日已修订。
- AI + 语音与引擎分期 4–5 的穿插次序，在 AI / 语音的 spec 里定；未立 spec 前不动手。
- 每个子项目各自另立 spec；不跨子项目偷跑。

## 10. 工作流（铁律）

- **spec 是唯一真相**。先 brainstorm 再立 spec，spec 逐节确认后写计划，计划按任务 TDD 实施。设计变更先改 spec 并标「YYYY-MM-DD 修订」，再改代码。
- 公开子项目的 spec / 计划在 `lingxi-core/docs/superpowers/{specs,plans}/`；私有子项目（Swift 宿主、云端）的放本目录下，不进 `lingxi-core/`（目录待建，建议同结构）。
- 计划用 superpowers `writing-plans` 格式，实施用 `subagent-driven-development` 或 `executing-plans`，在 git worktree 里做，`--ff-only` 合回 main。
- 代码之外的决定（取舍、停放的发现、数据状态）记入 Claude 持久记忆或 spec，不靠对话记忆。
- 提交 `<type>: <description>`，type ∈ feat fix refactor docs test chore perf ci；不加署名行。
- 每个子项目的验收指标写进 spec 并可复现测量（引擎的样板：spec §4 + `lingxi eval`）。

## 11. 文档地图

| 文件 | 内容 |
|---|---|
| `Lingxi_Architecture_Notes.md` | 全项目架构笔记（商业、Swift 渲染与触控、FFI、AI 与隐私、语音、UI 复刻） |
| `lingxi-core/CLAUDE.md` | 引擎硬约束、架构概览、命令 |
| `lingxi-core/docs/superpowers/specs/2026-09-19-lingxi-core-engine-design.md` | 引擎 v1 设计（状态行记录已合入的计划与逐处修订） |
| `lingxi-core/docs/superpowers/plans/` | 计划 1–3（已实施） |
| `lingxi-core/docs/eval/` | 评测基线与剪枝对比 |
| `lingxi-core/docs/data/` | `base.lx` 构建配方与构建报告 |
| `screenshot/` | iPhone / iPad 原生键盘参考截图 |
