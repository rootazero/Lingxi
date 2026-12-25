# Lingxi Rust core

单仓库的根目录是 Rust workspace，`core/` 保存 crates、工具和相对路径数据；本目录不是独立仓库。内部 Cargo package / Rust crate 采用短名，CLI 二进制继续叫 `lingxi`。以下命令从 `core/` 执行，Cargo 会向上发现仓库根的 workspace manifest。

2026-10-06 修订（单仓库迁移）：仅路径与命名变更，不改变算法 / API；文档文件名和历史评测保持原始身份。

灵犀（Lingxi）中文输入法的核心引擎：平台无关的 Rust workspace，全拼 / 小鹤双拼到候选词。

- 设计：`../docs/superpowers/specs/2026-09-19-core-engine-design.md`
- 计划：`../docs/superpowers/plans/`

```bash
# Cargo workspace manifest 位于单仓库根；以下带 core-relative 数据路径的命令从 core 执行
cd core
cargo test --workspace
cargo run -p cli -- query hcde --scheme xiaohe --dict assets/sample/sample.tsv
# 以下两条需要先 make all 生成 data/out/base.lx
cargo run --release -p cli -- query woxian --dict data/out/base.lx --explain --tune beam_width=4
cargo run --release -p cli -- eval --set assets/eval/hand-200.tsv --scheme xiaohe --dict data/out/base.lx --report /tmp/hand.md
```

许可：MIT，见根目录 [LICENSE](../LICENSE)。第三方数据各自适用 [`assets/licenses/`](assets/licenses/) 中的许可。

## 组件
- `crates/`：`format`、`pinyin`、`dict`、`lm`（只读语言模型）、`engine`、`cli`（`lingxi query` 与 `lingxi eval`）、`ai`（AI 编排运行时公共领域类型，详见下节）
- `tools/lx-build`：数据生产命令行（导入、统计、打包 `.lx`）
- `tools/corpus`：语料流水线（下载、繁转简切句、留出；Python + uv）

## `ai`：AI 编排运行时公共领域类型

`ai` 是宿主侧 AI 编排运行时的**纯 Rust 领域类型层**，只暴露按值消费的纯状态机与 trait 边界，不解析文本、不直接调用模型、不接触音频 / 平台 API / 网络 / 系统时钟。所有实现模块（`continuation` / `error` / `privacy` / `provider` / `route` / `scheduler` / `session` / `transaction` / `types`）为私有；宿主只通过 `ai::...` 根路径拿到类型。

设计位置见 [`../docs/superpowers/specs/2026-10-04-ai-design.md`](../docs/superpowers/specs/2026-10-04-ai-design.md)。完整 crate 契约与逐字段语义以 `crates/ai/src/lib.rs` 的模块级文档为准。

### 公共 API 速览（根 re-export）

| 类型 / 实体 | 作用 |
|---|---|
| `Intent` (`TextEntry` / `Rewrite` / `Action`) + `Source` (`Keyboard` / `Voice` / `Clipboard`) | 三输入源统一入口 |
| `Generation`, `SessionId`, `Sequence`, `RequestId`, `TransactionId` | 单调标识 |
| `PrivacyContext`, `PrivacyPolicy`, `RouteDecision`, `RejectReason`, `sanitize_for_cloud` | 隐私路由与云端前 PII 脱敏 |
| `Scheduler`, `SchedulerConfig`, `SchedulerEffect`, `AiRuntime` | 单线程、无时钟的纯状态机 |
| `SessionState`, `SessionOutput`, `VoiceEvent`, `VoicePhase` | 语音事件序列化为 session 输出 |
| `ProviderRequest`, `ProviderResult`, `ProviderKind`, `Track`, `ProviderCapabilities` | Provider 同步接缝 |
| `LanguageModelProvider`, `SpeechProvider`, `MockProvider` | Provider trait 与**仅测试**的确定性实现 |
| `Continuation` | 与普通候选生命周期隔离的 AI 续写对象 |
| `EditTransaction`, `PendingTransaction`, `AppliedEdit`, `Cursor`, `TargetSnapshot` | 改写 / 纠错的原子事务状态机 |
| `AiError` | 公共错误，配套 `code()` 给出稳定的机器可读字符串 |

### 关键不变量（宿主必读）

- **纯状态机**：`&mut self` 状态机；不创建线程、不 `tokio::spawn`、不持锁、不持有音频缓冲。
- **时间由宿主注入**：`now_ms: u64` 是单调时间戳，本 crate 不调任何时钟 API、不起 timer；宿主拥有 timer 资源并经 `AiRuntime::timer_fired` 回调推进。
- **Generation 单调推进**：每次输入状态变化单调递增；Provider 结果带 generation，不等于当前 generation 一律视为 stale，**丢弃且永不渲染**。
- **Intent 三源**：`Keyboard` / `Voice`（平台识别后的字符串，非音频）/ `Clipboard` 走同一 `Intent` 通道。
- **Track A 不在本 crate**：键盘 `TextEntry` 的即时上屏由宿主 L1 引擎负责；Scheduler 在该路径上产生 `Noop`，不调任何 Provider。
- **隐私门禁必经**：`AiRuntime::dispatch_at` 强制先经 `PrivacyPolicy::route`；`Rejected` 不推进 scheduler generation；`CloudProcessing` 在送入 Scheduler 前用 `sanitize_for_cloud` 替换 Intent 输入文本。
- **`MockProvider` 仅测试 seam**：宿主（Core ML / Foundation Models / 云端 API）必须自行实现 `LanguageModelProvider` / `SpeechProvider` trait 后注入 runtime；本 crate 不写死任何模型版本。
- **`sanitize_for_cloud` 边界**：仅命中中国手机号 / 中国身份证（含 `X` 校验位）/ 电子邮件 local 段的本地脱敏；其它数字与文本原样保留，避免过度脱敏。出设备前的 PII 脱敏在 `AiRuntime` 入口强制，本函数在根路径直接暴露给宿主调试与回归测试。

### 门禁命令

`ai` 与其它 crate 共用同一套工作区门禁：

```bash
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

`ai` 自己的根路径 smoke test 见 `crates/ai/tests/public_api.rs`，仅使用 `ai::...` 根导出，验证宿主实际需要的根 re-export 与关键构造 / 状态机入口。

## 开发门禁

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
cargo llvm-cov --workspace --fail-under-lines 80
cargo audit
cargo check -p engine --target aarch64-apple-ios
```

## 数据生产
`make all` 跑通完整流水线：下载固定版本的语料与词典 → 清洗 → 词表 → 统计 → 打包 `.lx` → 校验；开发迭代用 `make all LIMIT=3000` 只取前 N 篇/段。步骤与产物细节见 `../docs/data/base-lx-recipe.md`。

计划 1 交付：`.lx` 容器、全拼与小鹤双拼音节层、mmap 词库查询、前缀候选引擎、`lingxi query`。打包已迁移到计划 2 的 `tools/lx-build pack`。

计划 2 交付：数据生产流水线（`tools/corpus`、`tools/lx-build`、`Makefile`）、`seed.lx` / `base.lx` 构建配方与许可材料。整句转换与学习见后续计划。

### 真实构建数字（2026-09-20，全量语料，非 LIMIT 抽样）

| | 词条数 | 二元对数 | 体积 |
|---|---:|---:|---:|
| `seed.lx` | 55,679 | 826,493 | 6,814,344 字节（= 6.50 MiB，≤ 8MB 门禁） |
| `base.lx` | 600,000 | 5,351,778 | 54,856,656 字节（= 52.32 MiB = 54.86 MB） |

`base.lx` 在 `Makefile` 的 60 MiB（62,914,560 字节）门禁之内，记录并接受；按十进制 60MB（60,000,000 字节）口径读也在线内。剪枝对比见 `../docs/eval/2026-09-20-pruning.md`：分期 3 采用 `--max-successors 256`（相对默认 512 的字节数/二元对数见上表；四个留出集字准确率相对默认提升 0.74–0.98pp），已写入 `Makefile` 的 `base` 目标。

2026-09-20 分期 3 任务 3：`vocab` 目标的 `import-rime` 加 `--primary`（主读音平局修正，见
`../docs/data/reports/2026-09-20-base-primary.md`）后重建，二元对数与体积因先验重新拆分而小幅变化
（词条数不变）；`seed.lx` 不受影响。

详见 `../docs/data/reports/2026-09-20-{seed,base,import-base}.md`（含耗时、`count` 峰值内存、冒烟查询与验收记录）。

### 真实构建数字（2026-10-21，三层词库，全量语料，非 LIMIT 抽样）

| | 词条数 | 二元对数 | 体积 | 门禁 |
|---|---:|---:|---:|---:|
| `seed.lx`（基础词库） | 55,679 | 826,493 | 6,814,528 字节（= 6.50 MiB） | ≤ 8 MiB |
| `category.lx`（类别词库） | 71,573 | 856,070 | 7,586,616 字节（= 7.24 MiB） | ≤ 12 MiB |
| `base.lx`（大而全词库） | 600,000 | 5,319,129 | 54,736,000 字节（= 52.21 MiB） | ≤ 60 MiB（> 40 MiB WARN） |

三本的**词集合是嵌套的**（基础 ⊂ 类别 ⊂ 大而全，缺失 0 / 0 / 0，用
`cargo run -p dict --example dump_words -- data/out/<tier>.lx` 导出后集合比对验证；`make check-nesting`
是这条断言的自动化版本）。`base.lx` 的词条数没变，但成分变了：低频的 rime-wanxiang 3 字以上词被基础层
与类别层的词替换（`FLAG_BASIC` / `FLAG_CATEGORY` 预留名额），所以体积与二元对数与 2026-09-20 的基线不同。

类别词库与词频门槛的关系（2026-10-21 实测）：类别层的词频门槛是「该词在 LCCC 里被切出来的次数
≥ 2」，138,615 个 THUOCL 类别词里有 122,721 个没过门槛（它们在通用语料里太罕见），加上基础词库的
55,679 个词，类别词库最终 71,573 个词条（其中 THUOCL 词 15,894 个）。**全量 THUOCL 类别词不受门槛
限制地保留在大而全词库里**（`base.lx` 的 `--min-category-count` 为 0，预留 121,305 个类别词名额），
所以要「宽松许可 + 常用领域词」用 `category.lx`，要「全量领域词」用 `base.lx`。

### 三本词库（嵌套分层与中文名）

三层是**嵌套**关系：**基础词库 ⊂ 类别词库 ⊂ 大而全词库**（“其它所有词库都是基础词库的扩充”）。

| 层级 id（META `name`） | 产物 | 中文名 | 词条构成 | 许可 | 分发 |
|---|---|---|---|---|---|
| `basic` | `data/out/seed.lx` | 基础词库 | pinyin-data + phrase-pinyin-data（55,205 词形）；**允许用户替换** | MIT AND Unicode-3.0 | 随安装包分发 |
| `category` | `data/out/category.lx` | 类别词库 | **基础词库 + THUOCL 领域类别词** | MIT AND Unicode-3.0 | 数据层，**当前引擎不加载** |
| `comprehensive` | `data/out/base.lx` | 大而全词库 | **rime-wanxiang 全量词 + 基础词库 + 类别词** | CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0 | 不进包，宿主首启下载 |

文件名 `seed.lx` / `category.lx` / `base.lx` 不变（宿主与下载契约依赖），层级只体现在 `.lx`
META 的 `name` / `display-name` / `description` 里。**基础词库允许用户替换**：用户可以用自己的
`seed.lx` 顶替随包分发的那本；其它层级是官方维护的扩充层，不开放替换。

类别词库的词条来自 THUOCL 领域词（词频按灵犀自己的 wiki + LCCC 语料重算，`--min-category-count 2`
过滤零/低频词），去重基准是**基础词库**（不是 rime-wanxiang）；大而全词库 = rime-wanxiang ∪ 基础词库（`merge-vocab`
补入基础独有的 9,030 词形）∪ 类别词，与大而全共享同一批类别词（基准层优先、同一本词库里不重复添加，
语料频次复用 `counts/base`）；它目前只作为数据层存在，引擎不加载，供后续领域补全/纠错等能力使用。
构建顺序：`make seed base category keys check`（`make all` 已按此顺序串好）。

## 评测
字准确率 top-1（`lingxi eval`，`--max-successors 256`）：heldout-wiki 全拼 82.62% / 小鹤 87.56%；heldout-lccc 全拼 84.84% / 小鹤 89.83%；hand-200 全拼 89.35% / 小鹤 92.09%。spec §4 的 ≥85% 门槛在 hand-200（两种方案）与 wiki 小鹤上达标；wiki 全拼差 2.38pp（spec §12：非分期 3 门禁）。

详见 `../docs/eval/2026-09-20-baseline.md`（汇总 + 六份逐集报告 + `max_keys=96` 附录）与 `../docs/eval/2026-09-20-pruning.md`（剪枝对比与 `--max-successors 256` 的决定）。

## 评测复现（2026-09-30）

版本化离线 `build/validate/run/scan/summarize` 与规范读音扰动入口见 [tools/experiments](tools/experiments/README.md)。当前构建 hand-200、20 条多音字、60 条长句与两方案严格学习测量见 [D 批报告](../docs/eval/2026-09-30-evaluation-reproducibility.md)。历史基线保留来源；大扫描与生产常数选择待 E 批。
