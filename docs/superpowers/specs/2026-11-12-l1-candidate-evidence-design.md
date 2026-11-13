# Lingxi L1 候选证据链与样例覆盖设计

日期：2026-11-12
状态：待审批

## 意图

把 Lingxi 的 L1 拼音输入链路推进到可以稳定验证用户给出的目标行为：整句候选、整句前缀候选、未完成输入、任意位置混合全拼与简拼、全拼错序容错，以及英文词表的原样显示。重点是把已经存在的 `pinyin → DAG → lattice → candidates → Engine Select/commit → learning` 能力接成同一套可验证契约，避免通过新增第二套搜索器掩盖现有链路的问题。

当前侦察表明，Lingxi 已有一次纠错、原始按键坐标、增量 `Lattice`、前缀查词、补全、统一候选证据和英文索引。设计因此以局部重构和缺口修复为主。明确发现的错误是：`EnglishEntry` 保存了 `display`，但候选装配使用了 lowercase lookup key，导致 `wechat` / `github` 无法显示为 `WeChat` / `GitHub`。

## 目标

- 在全拼默认 L1 路径中稳定覆盖：
  - `xiangquzijieshangban` 的整句和可选择的前半句；目标首屏顺序至少验证为 `想去字节上班`、`想去字节`、`想去字节商办`、`想去自解上班`、`想去`；选择 `想去字节` 后只提交该前缀，剩余按键继续留在合成状态；
  - `hengxianghouxuanci` 的整句、前缀词、单字层级；目标首屏顺序至少验证为 `横向候选词`、`横向`、`横向后选词`、`横`、`哼`、`衡`；
  - `zhongg` 的未完成词补全，首屏包含 `中国`、`中共`、`忠告`、`中高`、`重工`，并保持精确/补全/简拼层级可解释；
  - `weixni`、`zhognguo` 的一次错序纠正；
  - `bjdx`、`sz` 的简拼；
  - `wanqky`、`yongzwen` 的混合全拼与简拼；
  - `wechat → WeChat`、`github → GitHub` 的英文词表显示和提交。
- 统一检查候选的输入覆盖范围、完整/部分/补全状态、拼写类型、纠错次数、来源和分数，确保不同来源竞争时有稳定规则。
- 保持原始按键作为 Enter、剩余键和消费边界的事实来源；纠错候选只能通过现有本地证明进入候选，不得改写组合键。
- 保持部分选择、退格恢复、上下文语言模型、学习回调、英文 raw fallback 和双拼行为。
- 增加逐键候选探针与样例回归，使“候选出现后又消失”、候选进入首屏但选择后 span 错误等问题可被检测。
- 在完整词库可用时提供可重复的离线验证入口，并分别记录召回、首选、候选来源和延迟；未经实测不声称达到 P95/P99 基线。

## 非目标

- 不替换现有增量 `Lattice` 为 WowType 风格的第二套全局束搜索。
- 不把 L2 语义候选、云端结果或 AI 排序接入 L1 同步候选链。
- 不修改 raw Enter 语义，不把纠错后的拼音写回原始组合，不自动改写已上屏文本。
- 不引入 Tokio、线程、网络或新的运行时依赖到 Rust core。
- 不借本任务重新设计双拼编码、学习数据格式、宿主 UI 或候选窗口布局。
- 不为证明样例而提交大体积或受许可限制的外部词库；测试使用小型、可审计的原创/用户给定 fixture，完整词库验证使用本地已生成资源。

## 失败定义

以下情况即使“代码能运行”也视为失败：

- 为了让纠错候选靠前而改变本来正确的精确候选；
- 选中前缀或纠错候选后剩余 raw keys、Enter 上屏或学习读音不一致；
- 英文查找正确但候选显示或提交丢失词表中的大小写；
- 混合输入只在某个局部函数中可解析，却因统一排序无法进入可见候选；
- 补全在逐键输入中出现后消失，或补全挤掉同输入的精确完整词；
- 添加候选来源后绕过既有 `CandidateEvidence`、选择身份或学习边界；
- 为支持样例而复制一套与现有 lattice 平行的分词/排序路径。

## 约束

- 所有代码工作在独立 worktree 分支 `l1-candidate-refactor`；主分支保持不变。
- 依赖方向继续保持 `format → pinyin → dict → engine → learning`，AI 与 L1 分离。
- 引擎按键路径不 panic、不返回错误；索引、key span 和候选下标都使用现有受检边界。
- Rust core 不读时钟、不起线程、不联网；热路径不新增依赖。
- Cargo 命令从 `core/` 执行，并经 `/Volumes/TBU/Workspace/Lingxi/apple/Scripts/cargo-guarded.sh` 约束；测试不从仓库根目录运行。
- 先用现有模块和数据结构，只有测试证明缺口属于某一层时才修改该层。

## 方案比较

### 方案 A：保留增量 Lattice，重构候选证据链和验收层（采用）

沿用 `pinyin/src/quanpin.rs`、`engine/src/dag.rs`、`engine/src/lattice/`、`candidates/sentence.rs`、`candidates/prefix.rs`、`candidates/completion.rs` 和 `candidates/assemble.rs`。以现有 `CandidateEvidence` 作为所有候选来源的共同边界，补齐覆盖、拼写、完成度、来源和资源显示文本的统一规则；修复英文 display 连线；用目标样例、逐键探针和选择/提交回归证明链路。

优点是保留增量计算、原始坐标和既有上屏契约，改动集中且可回退。代价是以后新增候选来源必须提供完整证据，不能直接向 `Frame` 塞入裸文本。

### 方案 B：统一改成逐位置束搜索

参考 `/Volumes/TBU4/Github/wowtype/core/src/beam.rs`，把整句、前缀、补全和纠错统一放进新的位置束搜索器。

它能让召回和长句搜索更集中，但会重写 Lingxi 的 lattice 增量更新、preedit 边界、部分选择、纠错原坐标和学习接线，迁移风险与验证成本都明显超过当前缺口。

### 方案 C：并行增加一套增强召回管线

保留当前 L1，再在候选不足时运行第二套搜索器并合并结果。

它适合短期实验，却会长期维护两套分词、覆盖、排序和选择身份，容易产生重复候选、key span 不一致和重复性能成本。因此不进入产品实现；若后续需要对比，只做隔离 spike。

## 采用方案与实现边界

### 1. 统一候选证据

继续以 `CandidateEvidence` 作为候选来源的唯一装配边界。逐一审查并补齐以下来源的事实：

- `Sentence`：整句、全覆盖、简拼/半音节、纠错次数、preedit bounds；
- `Ranked`：完整前缀词、部分覆盖词、纠错证明和规范读音；
- `completion`：只从合法全精确路径产生，明确记录新增音节数；
- `EnglishEntry`：lookup key 只用于大小写不敏感查找和输入覆盖判断，`display` 用于候选文本和提交；
- `Raw`：只作为全 span 兜底，不抢占已有精确中文或合法英文候选；
- personal/domain/user 来源：继续通过现有 owner、reading、score 和学习证据合并。

如果排序失败，先定位为召回、证据生成、来源合并或最终比较中的一个层级，再改该层。不得在 `Engine::frame` 或宿主侧增加第二套排序。

英文修复的预期行为是：`EnglishIndex::lookup("wechat")` 返回 key=`wechat`、display=`WeChat` 的记录；候选 `TextRef`、`resolve`、Select/Space commit 都使用 `WeChat`，raw keys 仍保持 `wechat`。前缀英文候选同样使用词表 display，输入 key 只决定匹配和覆盖。

### 2. 保留并校验现有输入搜索

- 全拼、简拼和半音节仍由 `quanpin::edges_at` 生成；不改变声母简拼可出现在任意位置、半音节只在末尾的既定规则，除非目标样例证明某条边缺失。
- 错序、邻键、增删仍由 `pinyin::correction` 和 `engine::dag` 生成；每条路径最多一处纠错，所有 span 继续使用原始 key 坐标。
- `Lattice` 仍是增量真相：追加键只扩展新节点，退格弹出节点，部分选择或上下文变化整体重放。
- 补全继续与整句分开生成，再通过统一证据合池；补全不能覆盖同输入的精确完整候选。
- 只有在目标词无法进入候选时，才调整路径预算、查词上限或候选来源；只有在目标词进入候选但排序错误时，才调整 evidence comparator 或配置惩罚。

### 3. 样例与探针验证

在 `core/crates/engine/tests/` 增加一组独立的请求样例测试，使用小型 `Dictionary`、可选 bigram 和 `EnglishIndex` fixture。测试不依赖网络或机器上的用户数据，并覆盖：

- 完整候选文本和前若干名顺序；
- 每个目标词至少在目标 key span 上存在；
- `Select` 后是全覆盖提交还是保留 raw suffix；
- `Enter` 仍提交原始按键；
- 纠错选择学习规范读音，raw Enter 不学习纠正词；
- 英文显示文本和提交文本使用词表 display；
- 逐键输入中目标候选一旦出现不会在后续合法键状态中无理由消失；
- 退格、Escape、候选越界和重复选择不破坏状态。

样例 fixture 只表达用户给定的短词、句子和英文条目，不把完整外部词库复制进仓库。若完整资源已经由本地数据生产流程生成，再补充 CLI/评测命令验证完整词库；报告区分 fixture 结果和真实资源结果。

### 4. 清理旧代码

先用测试和引用扫描确认旧路径确实被新证据链取代，再删除重复的候选排序、临时转换或死 helper。不会为了满足“熵减”机械删除仍被 `explain`、测试、FFI 或宿主使用的接口。每一处删除在实现计划中列出原因和引用证据。

### 5. 性能与回退

保持现有增量 lattice 和有限预算，不增加无界枚举。复用 `l1_track_a_p99.rs` 或扩展同一测量边界，分别记录按键处理、候选生成和候选应用成本的 P50/P95/P99。测试失败或资源缺失时保留 L1 raw/中文回退，不让英文、纠错或补全资源错误阻断输入。

## 验收标准

- 目标样例在 fixture 中通过，且每个样例明确断言候选文本、key span、kind 或提交结果；
- `wechat → WeChat`、`github → GitHub` 在 exact、prefix、Select、Space 路径均保持 display 拼写；
- 现有 engine、learning、mixed-input、l1-edit-dag、keyboard-correction、raw-commit 测试不回归；
- `cargo fmt --all --check`、受影响 crate 的 `cargo check`/测试、完整 `bun` 或仓库规定的 Rust 检查按实现计划执行；
- 性能报告只报告实测分位数，不把目标值当成已达标事实；
- 主分支没有直接修改，所有改动在 `l1-candidate-refactor` worktree 中可审阅。

## 留给实施者的决定

- 根据样例测试的第一处失败确定是补召回、修证据还是修排序；不要预先扩大搜索预算。
- 选择最小的 fixture 结构，避免复制大词库；必要时复用现有 `testkit` builder。
- 对每个被删除的 helper 记录其唯一调用者或替代路径。
- 在性能验证前不声称达到 v2.0 的 P95/P99 要求。
