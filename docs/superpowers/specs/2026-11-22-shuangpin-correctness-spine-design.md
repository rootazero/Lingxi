# 双拼正确性主干设计

> 状态：路径 A 已在对话中选定；书面 spec 待审核；未实施。
>
> 日期：2026-11-22
>
> 范围：Lingxi 双拼的普通解码、显示投影、内置方案元数据、规范金标与性能门禁。

## 1. 决策摘要

采用“正确性主干”路径，在 `core/crates/pinyin` 内建立普通双拼解码与显示共用的轻量单元投影，同时保留 Engine DAG、fuzzy/correction、零候选 fallback、L2 证明和 raw Enter 的既有边界。

本设计不采用整套重写，也不把 qingjian/librime/msime 的架构或代码复制进来。参考项目只提供可验证的设计事实：显式分隔与原始键跨度需要统一建模；方案差异应留在数据中；自生成键码往返不能替代独立键位金标。

## 2. 目标与非目标

### 2.1 目标

1. 修复显式 `'` 在普通双拼路径中没有分隔边、显示又按机械两键分组的问题。
2. 让普通 Exact 边和显示消费同一个无分配单元解码器，避免两套规则继续漂移。
3. 收敛内置双拼的协议名、显示名和表指针元数据，消除平行注册表。
4. 保留现有七方案行为，并为国标双拼建立独立、可追溯的权威映射门禁。
5. 建立双拼候选与显示的 P50/P95/P99 基线和改后对比，不以全拼结果代替双拼。

### 2.2 非目标

- 不实现 Custom 方案、运行时 registry、配置持久化或平台 Custom UI。
- 不引入双拼/全拼混读、整句联想、额外候选区或新 AI 行为。
- 不重写 DAG、候选装配、词典、LM、学习、L2/L3 协议。
- 不新增首道、小浪等未在当前 Lingxi 规范中批准的方案。
- 不改变 `lo/luo` 等已声明的键位共享与优先级取舍。
- 不为显示擅自添加空格，也不让 display 参与上屏或 AI 读音证明。

## 3. 已确认现状

### 3.1 应复用而非重写的部分

- `core/crates/pinyin/src/shuangpin/scheme.rs` 已用数据表统一七方案的 pair/single/encode。
- `core/crates/engine/src/dag.rs` 通过 `InputScheme::edges_at` 构造普通与 fallback 路径，保留下游统一的 key offsets、`SyllableSpec` 和 `SpellingKind`。
- `core/crates/engine/src/engine.rs` 的 `set_scheme` 已有 same-behavior no-op 和统一清合成。
- `core/crates/ffi/src/host.rs` 的方案切换已失效 AI generation、复位导航并发布帧。
- `core/crates/engine/src/engine/l2.rs` 只接受 pending 段的全覆盖 Exact 证明；display 不参与该证明。
- `core/crates/engine/tests/shuangpin_input.rs` 已覆盖七方案、分号、方案切换、fallback 与 raw Enter。

### 3.2 正确性缺口

`core/crates/pinyin/src/shuangpin/mod.rs` 的普通 `edges_at` 只尝试 pair 或末尾单键，不像全拼那样为 `'` 产生 `SEPARATOR` 边；只有 fallback 对分隔符有特殊处理。

同时，`core/crates/pinyin/src/scheme.rs` 的 `display_pinyin` 使用 `keys.as_chunks::<2>()`。因此普通候选路径和显示路径对显式分隔符都不具备完整模型，且两者的错误形式不同。macOS `FrameSnapshot.swift` 的 marked text 与 panel echo 真实消费该 display，所以这不是孤立的测试工具问题。

### 3.3 验证缺口

- 现有 414 音节测试主要证明“实现自己的 encode 能回到实现自己的 decode”；它不能独立发现一组键位整体抄错。
- `lo/luo` 是显式声明的共享键对，不得被“严格唯一”重构误删。
- `core/crates/engine/tests/l1_track_a_p99.rs` 固定 QuanPin，不能证明双拼性能。
- 当前规范 `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md` 列出“国标双拼（核实具体标准和映射）”；实现与平台目录尚无该项。

## 4. 共享单元投影

### 4.1 内部模型

在现有 `core/crates/pinyin/src/shuangpin/mod.rs` 内增加 crate 内部、无堆分配的 `unit_at(table, keys, at)`，不新增模块文件。它只描述当前位置的消费方式，不拥有字符串，不读取 Engine 状态：

- `Pair { id, len }`：合法两键音节；若后随 `'`，`len` 为 3，否则为 2。
- `Single { spec }`：仅输入末尾的合法单键，沿用当前 `Abbrev` 范围。
- `Separator`：消费一个显式 `'`，对应 `SyllableSpec::SEPARATOR`。
- `Invalid { len }`：保留当前无法解码的两键或尾键边界及可随两键出现的尾部分隔符，供显示原样输出；普通取边不产生 Exact/Fuzzy，但保留现有邻键 Correction 查询。
- 越界返回 `None`，先用 `keys.get(at)` 检查，再做 checked arithmetic，保留 `usize::MAX` 不溢出契约。

该类型是内部实现细节，不进入 FFI、Engine Candidate 或公开协议。

### 4.2 普通取边

`edges_at` 改为消费共享单元：

- `Pair` 先产生 Exact，再由现有 `fuzzy_edges` 与 QWERTY correction 包装；同一原始跨度的所有边使用相同 `len`。
- `Single` 产生现有 `Abbrev`，不受全拼简拼开关影响。
- `Separator` 产生 Exact `SEPARATOR`。
- `Invalid` 不猜 Exact 音节、不自动跳过非法键；若 correction 开启，仍对原始两键执行现有邻键替换并只产生 Correction 边，跨度与该原始单元一致。correction 关闭时无边。小鹤 `ap` 经 `p→o` 得到 `ao` 的既有行为必须保留。

合法 pair 吸收后随分隔符，与全拼和现有 fallback 的跨度规则一致，使 `ni'hc` 这类输入能够形成完整路径，并让候选 key span 与 L2 全覆盖证明包含用户实际输入的分隔符。

fuzzy/correction 只改变候选采用的音节，不改变原始 key span；display 始终按用户实际输入的 Exact pair 解码，不显示纠错后的另一读音。

### 4.3 显示

`DoublePinyinScheme::display_pinyin` 顺序消费同一单元：

- Pair 输出规范拼音；被吸收的显式 `'` 保留在显示中。
- Separator 原样输出 `'`。
- Single 与 Invalid 原样输出对应 raw bytes。
- 不添加空格，不根据候选重排，不读取 fuzzy/correction 结果。

示例（小鹤）：

| raw keys | display | 说明 |
| --- | --- | --- |
| `uurufa` | `shurufa` | 现有规范不变 |
| `hcde` | `haode` | 现有无分隔行为不变 |
| `ni'hc` | `ni'hao` | 两个完整 pair，显式边界保留 |
| `hc'` | `hao'` | pair 吸收尾部分隔符 |
| `uuruf` | `shuruf` | 奇数尾键原样保留 |
| `uuaq` | `shuaq` | 非法 pair 原样保留 |

Enter 始终提交 raw keys；上表只定义显示。

### 4.4 明确的兼容边界

- 不把“单键后随分隔符”新解释为正常简拼；除非另有规范，继续按无法形成普通 pair 处理。
- 不改变 fallback 的触发条件、候选策略或单键解读。
- 不让 separator 成为可上屏文字或中文学习证据。
- 全拼与 NineKey display 完全不变。

## 5. 内置方案元数据

为 `BuiltinDoublePinyin` 的每个变体提供唯一静态 descriptor：`canonical_name`、中文 `label`、`table`。`BuiltinDoublePinyin::ALL` 只负责稳定迭代顺序；`canonical_name()`、`table()`、`table_for_name()` 和 UI registry 从 descriptor 派生。

热路径通过穷尽 `match` 直接取得 descriptor，不做线性名称查找，不引入锁、LazyLock、 heap registry 或全局可变状态。删除 `BUILTIN_TABLES` 与 `BUILTIN_NAMES` 中重复的名称/表事实，保留跨 registry、scheme identity、table name 的一致性测试。

FFI 的数字 scheme code 是独立、append-only 的宿主协议，不能为了复用 UI 顺序而重排。新增国标时把 `gb2017` 追加到 `SCHEME_NAMES` 末尾，保留现有 NineKey 和全部双拼数字 code；增加固定 code 回归测试。macOS 目录按产品显示顺序增加“国标双拼”，持久化仍使用协议名。Windows 的 `scheme_name` / `scheme_code` 同步增加 `gb2017`，并覆盖配置读写；未知方案继续返回 `configError`，保留先前 settings 与磁盘字节，不得回退 QuanPin。

macOS 在中文、已有 composition 且当前为任一双拼方案时，`'` 优先进入 Rust，不再启动 mixed-ASCII；`.`、`/`、空 composition 和 QuanPin 的既有行为不变。复用当前方案身份与正常按键路由，不新增 FFI 能力。新增真实 `InputController` 事件测试，覆盖 `ni'hc` 的中文候选、`ni'hao` display 和 raw Enter；现有 QuanPin mixed-ASCII 测试保持不变。

`ai::KeyboardWitness.scheme` 的契约是 `0=quanpin / 1=其他方案` 且 validate 只允许 0/1，国标继续使用 1；具体方案身份仍由 L2 registration stamp 的协议字符串承担。

## 6. 国标双拼验证门禁

已确认现行标准为 GB/T 34947-2017《信息技术 汉语拼音双拼和三拼输入通用要求》，2017-11-01 发布、2018-05-01 实施：

- 官方条目：<https://openstd.samr.gov.cn/bzgk/std/newGbInfo?hcno=C653EF9094722AB37666AEAC31C5BE08>
- 官方预览已确认双拼两键定义及零声母使用字母 `a`。

本次扫描中，官方五页预览解析到的 WebP 资源返回 0 字节，尚未从权威页面读完完整韵母表。次级网页的完整映射只能作为交叉核对，不能单独成为实现来源。

因此 `gb2017` 的实施门禁是：

1. 从官方标准页面/PDF 逐键转录完整声母、韵母与零声母表，记录来源和核对日期。
2. 用至少一个独立来源交叉核对；冲突回官方文本，不按 Lingxi 现有表猜测。
3. 更新 `core/assets/licenses/shuangpin/SOURCE.md`，区分权威事实、交叉来源与兼容取舍。
4. 添加独立金标，而不是仅调用本实现的 `encode` 生成测试输入。
5. 完成 Rust registry、FFI append-only code、macOS 目录、Windows 适配、raw/display/候选/L2/Enter 测试。

若门禁未满足，其他正确性工作可以继续，但不得宣称国标已完成，也不得提交半验证表。

## 7. 独立金标与测试矩阵

### 7.1 单元与公开金标

- 保留各方案模块内现有的完整公开键位金标，覆盖全部韵母、zh/ch/sh、零声母、合法额外键和非法键；集成测试只保留跨方案区分样例，不用本实现 encode 生成公开表答案，也不复制整套表。
- 保留 414 音节覆盖作为完备性补充，并显式列出允许的共享键对与优先级。
- 七方案既有区分性用例全部保留；国标在验证门禁通过后加入同一矩阵。
- 校验 descriptor、registry、table identity、协议名和显示名一致，未知方案 fail closed。

### 7.2 普通路径与显示

对每种双拼至少覆盖：

- 连续 pair、末尾单键、非法 pair、越界 offset。
- `pair'pair`、pair 末尾 `'`、开头/连续 `'`、单键后随 `'`。开头 `'` 不能成为 lattice 起点，因此无正常中文路径；多余连续 interior `'` 与 QuanPin 一样可被 L1 DAG walker 跨过，不 panic，raw/display 全保留。用两音节词典 fixture 钉住 `ni''hc` 的 L1 候选，不笼统断言无候选。
- L2 与 L1 分开验收：被合法 pair 吸收的单个 separator 可进入全覆盖 Exact span；多余 standalone separator 不被 `exact_path_exists` 自动跳过，L2 proof 失败关闭。
- fuzzy/correction 的 key span 与 Exact 一致，display 不采用纠错读音。
- 零候选 fallback 不被普通 separator 修复改变。
- `;` 仍只在声明它的方案中由宿主路由。

### 7.3 Engine、L2 与宿主

- `ni'hc` 等输入产生与无分隔等价的中文候选，同时 raw composition 保留分隔符。
- 选择候选、部分选择后 Enter、整段 Enter 的 raw 契约不变。
- 显式 separator 的全覆盖 Exact 证明可被验证；fuzzy/correction/Raw 段不能伪装成 Exact。
- 方案切换仍清合成并失效旧 AI 候选，same-behavior 不做多余工作。
- macOS marked text/panel echo 使用新 display，但不改 Enter 文本；通过真实 `InputController` 事件验证双拼 apostrophe 优先于 mixed-ASCII，QuanPin/period/slash 旧测试不变。按 D6A 增加 VoiceOver + 键盘人工冒烟：记录 `ni'hc`、候选选择和 Enter 的实际朗读与焦点行为，确认不丢焦点、不重复朗读、不让候选无法选择；不新增提示 UI，不把未执行的记录写成通过。Windows 国标配置读写使用同一协议名和追加 code，未知 scheme 保持 `configError` 与磁盘不变。

## 8. 性能验收

在修改实现前，用同一机器、同一 release profile、同一词典/fixture 记录七双拼基线；改后使用相同输入重跑。记录机器型号、CPU、内存、OS 和 Rust 版本。固定 30 个代表音节、每音节 64 候选的合成 fixture；每方案预热 1 轮、测量 7 轮，基线与改后二进制交替执行，避免全部 A 后全部 B 的顺序偏差。国标实现后再加入该国标行，不用其他方案结果代替。

统计单位是单次按键、首候选或 display 调用的毫秒延迟，不把一轮总时间当成一个样本。短键串是 steady-state；候选 pathological 用例使用生产上限 48 键并断言 accepted length，逐对非法键和连续 separator 分别报告；256 键长串只直接测 display，不伪造生产候选输入。当前数值均为待测目标，尚未实测。

分别统计：

1. 普通候选生成（含 separator 用例）P50/P95/P99。
2. display 投影 P50/P95/P99，覆盖短键串、长键串、非法键和分隔符。
3. 现有全拼 `l1_track_a_p99` 回归，确保共享改动没有外溢。

按键处理仍以规范 P95 ≤ 5 ms、L1 首候选 P95 ≤ 20 ms 为上限；同时报告改前/改后分布，不只报平均值。先对同一 baseline 二进制做 A/A 交替测量，按方案与指标记录 P95 相对噪声带；改后 P95 相对退化超过 `max(5%, baseline A/A noise)` 即阻止合并。微基准只用于定位，不用一次最快结果宣称达标。共享 `unit_at` 不得在取边热路径引入 String、二次 Vec、锁、线程或时钟。

CI 的固定预算断言沿用现有性能测试的可靠性策略；若环境噪声导致超标，先保存分布并复测，不通过放宽预算掩盖退化。

**2026-12-27 修订（CI 耗时断言）**：`l1_track_a_p99` 把复测放进测试本身。每个起点测三轮，取最快的一次，再对 30 个值的 p99 断言 5 ms 预算；每轮的 P50/P95/P99 照常输出。原先任一轮超出即失败，而每轮只有 30 个样本，p99 就是最大值，共享 CI 机器卡顿一次就会误报。持续变慢仍会失败；只偶尔出现的变慢不会触发断言，须看各轮输出或用上面的交替测量判断。

**2026-11-24 修订（性能实现）**：双拼声韵拼接查找可用从规范音节表编译期派生的定宽整数索引，避免热路径重复 UTF-8 校验和字符串比较。索引保留音节 ID、精确字节长度与原有零声母／韵母优先级，对内置和调用者提供的方案使用同一解码逻辑；不引入独立方案编译表、运行时缓存或额外依赖，也不改变性能门槛。

## 9. 实施分组与回退

1. 先加 failing regression 与基线，证明 separator 现状和七方案性能起点。
2. 实施共享单元与普通取边/display，跑 pinyin/engine 全量测试。
3. 收敛内置 descriptor，并实施已批准的 macOS 双拼 apostrophe 路由；跑 CLI/FFI、真实 InputController 与 Windows 配置接线回归。
4. 国标门禁满足后独立提交映射与平台连线；未满足则保持 blocked。
5. 改后性能对比、独立代码审阅、真实输入路径验证后再提交。

separator、元数据和国标应分成可独立审阅/回退的提交。任何候选排序、raw Enter、L2 proof 或性能回归都阻止合并；不能靠删除旧断言或降低覆盖率通过。

## 10. 后续工作

2026-10-02 Custom 编译表设计仍有长期价值，但应在本次共享单元和 descriptor 稳定后单独复审。其平台持久化、FFI 身份和 UI 不在本设计中自动获批。

---

## Engineering review

Target: `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md` on branch `shuangpin-correctness`.

### Scope record

- Feature answers: no feature cut or deferral was proposed; the previously approved Path A feature list remains unchanged.
- Structure: B) Smaller arrangement, approved in the engineering-review structure answer.
- Accepted scope: keep the shared unit enum/helper in existing `core/crates/pinyin/src/shuangpin/mod.rs`; no new module file. Preserve shared separator-safe decoding/display, descriptor consolidation, independent goldens, performance checks, and the GB/T 34947 verification gate. D1 also adds the existing Windows adapter to the GB/T 34947 wiring.
- Estimated arrangement: 15 touched files and no new module after D1; the count is an estimate until the implementation plan is written.
- Pending remedies: none.
- Scope result: scope accepted as-is; the smaller arrangement does not reduce approved behavior.

### Outside Voice findings

The independent Pi review returned `VERDICT: FINDINGS`. Source inspection confirmed all five findings:

1. macOS currently intercepts apostrophe into mixed-ASCII before Rust (`apple/macos/Sources/InputController/InputController.swift:2280-2289,4495-4517`). The precedence behavior was resolved by D2.
2. `Invalid → no edges` would remove existing neighbor-key corrections (`core/crates/pinyin/src/shuangpin/mod.rs:92-123`). The remedy is required preservation, not a new option: invalid raw pairs may still produce Correction edges, while display stays raw and L2 Exact proof stays closed.
3. The initial repeated-separator expectation contradicted the preserved DAG. Interior redundant separators may be crossed by L1 like QuanPin; leading separators cannot start an arc. L2 Exact proof does not skip unmatched standalone separators. Tests must specify these outcomes separately.
4. Windows unknown schemes must retain prior settings and disk bytes and return `configError`, not fall back to QuanPin (`platform-only/windows/tests/host_l1.rs:535-551`).
5. Candidate benchmarks must use the production 48-key cap and assert accepted length; 256 keys is display-only. The relative non-regression threshold was resolved by D3.

### Decision ledger — D2: macOS apostrophe precedence

- State: answered — A) Double-pinyin separator first, approved by the user.
- Evidence: macOS starts mixed-ASCII and resets Rust on apostrophe during any active composition. Existing `ControllerInputV2Tests` explicitly expects the following letter to remain ASCII. Therefore Rust-only separator tests cannot make the real macOS input sequence work.
- Pending remedies not decided here: correction preservation, repeated-separator contract, Windows error contract, and benchmark-cap corrections are factual preservations; the relative performance threshold is D3.
- Full question: When apostrophe is typed during an active Chinese composition, which macOS behavior should take precedence?
- Options:
  - A) Double-pinyin separator first (Recommended): with an active composition and any double-pinyin scheme selected, route apostrophe to Rust; period and slash keep mixed-ASCII behavior, and QuanPin remains unchanged. Pros: enables the requested `ni'hc` end-to-end with the smallest platform change; limits regression to double-pinyin apostrophe only. Cons: apostrophe can no longer start mixed-ASCII during an active double-pinyin composition; QuanPin keeps a different apostrophe rule. Net: 9/10 — completes the primary flow without expanding to all input schemes.
  - B) Unified Rust separator routing: route apostrophe to Rust for every scheme that supports it, including QuanPin. Pros: one consistent separator policy; avoids a scheme-specific user-visible inconsistency. Cons: changes established QuanPin behavior and tests; expands the blast radius beyond the approved double-pinyin task. Net: 7/10 — coherent but broader than necessary.
  - C) Keep macOS mixed-ASCII behavior: implement separator support only inside Rust. Pros: no macOS behavior regression; smallest host diff. Cons: the requested real-world `ni'hc` flow still cannot work on macOS; synthetic Rust tests would overstate completion. Net: 4/10 — preserves the old shortcut by sacrificing the main functional goal.
- Amendment: for active Chinese double-pinyin compositions only, route apostrophe to Rust; period, slash, empty composition, and QuanPin remain unchanged. Add real InputController tests for `ni'hc`, display, and raw Enter without weakening existing QuanPin mixed-ASCII tests.

### Decision ledger — D3: relative performance gate

- State: answered — A) Noise-aware 5% gate, approved by the user.
- Evidence: `core/crates/engine/src/constants.rs:2` sets `MAX_KEYS=48`; `core/crates/engine/src/composition.rs:99-106` truncates beyond the cap. Absolute 5/20 ms ceilings alone do not establish relative non-regression.
- Pending remedies not decided here: the 48-key candidate fixture and 256-key direct-display split are factual corrections under every option; D2 decides macOS apostrophe behavior separately.
- Full question: What relative regression should block the shared-decoding change after interleaved baseline/branch release measurements?
- Options:
  - A) Noise-aware 5% gate (Recommended): block when branch P95 regresses by more than the larger of 5% or the measured baseline A/A noise band; still report P50/P95/P99 and enforce absolute budgets. Pros: detects meaningful regressions without treating timer jitter as failure; gives implementers a precise acceptance rule. Cons: requires an extra baseline A/A run and careful measurement; small regressions inside the noise band can pass. Net: 9/10 — concrete non-regression with an explicit noise guard.
  - B) Noise-aware 10% gate: use 10% instead of 5%. Pros: tolerates noisier machines; reduces false blocks. Cons: permits a larger real typing regression; is weaker than the stated performance priority. Net: 7/10 — practical but less protective.
  - C) Absolute budgets only: require only the existing 5/20 ms ceilings. Pros: simplest measurement; matches existing absolute spec numbers. Cons: can approve a large relative regression on fast machines; does not prove the requested non-regression. Net: 5/10 — easy to run but weak evidence.
- Amendment: measure candidate generation at the 48-key production cap and direct display at 256 keys. Add a baseline A/A interleaved run; block when branch P95 regression exceeds `max(5%, baseline A/A noise)` per scheme and metric, while preserving absolute budgets and P50/P95/P99 reporting.

### Decision ledger

#### D1 — answered

- Question ID: `plan-eng-review-scope:1`
- Baseline: the design names Rust registry, append-only FFI, macOS catalog, and tests, but does not name the existing Windows adapter.
- Runtime evidence: `platform-only/windows/src/ffi_host.rs:1161-1205` has independent `scheme_name` and `scheme_code` matches for quanpin plus seven double-pinyin schemes. Omitting it would make a newly exposed `gb2017` identity fail on Windows.
- Comparison grid: macOS-only means less scope but incomplete platform behavior; adding Windows means two small match arms plus tests and consistent protocol handling.
- Question: "D1 — 国标双拼的 Windows 连线是否纳入本次设计？\n\n背景：Windows 已在 `platform-only/windows/src/ffi_host.rs` 独立维护 scheme code/name；只接 macOS 会让新方案在 Windows 配置读写失败。\n\n推荐：B，同时接通 Windows，保留原批准的功能连线目标。\n\n取舍：A 少改两个文件，但留下明确的平台缺口；B 增加约两个文件及回归测试，换来一致行为。"
- Options: A) 本次仅 macOS。Pros: 减少两个文件和对应测试；把 Windows 留作独立小任务。Cons: 新方案在 Windows 配置读写会失败，跨平台行为不一致。Net: 较弱选项，制造已知缺口。B) 同时接通 Windows。Pros: 保持协议与配置读写一致；共享核心的新方案可在两个现有宿主使用。Cons: 增加两个文件和 Windows 回归测试，实施面略大。Net: 推荐，以很小代价避免确定性错误。
- State: answered
- Answer: B) 同时接通 Windows (Recommended), accepted by the user.
- Amendment: add `gb2017` to Windows `scheme_name` / `scheme_code` and cover configuration round-trips plus the existing invalid-scheme `configError` / retained-settings / unchanged-disk contract. Preserve append-only numeric identity and existing host behavior.

### Review body — Scope Challenge

**Scope accepted as amended.** Path A remains the selected feature set; the smaller helper placement and D1–D3 are recorded above. No feature was silently cut.

- **premise-table — PASS with two declared unknowns.** Source claims are backed by `core/crates/pinyin/src/shuangpin/mod.rs`, `core/crates/pinyin/src/scheme.rs`, `core/crates/engine/src/dag.rs`, `core/crates/engine/src/engine/parse_proof.rs`, `core/crates/engine/src/correction.rs`, both desktop adapters, and their tests. The two unverified premises are the complete official GB/T 34947 mapping and all future performance numbers; the design fails closed on both rather than guessing.
- **already-done — PASS.** `git fetch origin main` plus date and symbol log searches found no upstream implementation of this design. Existing scheme switching, fallback, Exact proof, and raw Enter are explicitly reused.
- **surface-check — PASS.** Cargo commands and release-query rules are defined by `core/CLAUDE.md:82-99`; controller and Windows test seams already exist. The official GB standard identity URL was opened successfully; its image bytes were not.
- **binding-decisions — PASS.** Branch decision search returned no prior entries. Path A, smaller structure, and D1–D3 are the binding approvals in this document.
- **numbers — PASS.** Seven schemes come from `BuiltinDoublePinyin::ALL`; 414 is the existing syllable-space test; 48 is `MAX_KEYS`; 5/20 ms comes from the keyboard spec. File counts and future timings are labeled estimates/targets.
- **deferred-asks — PASS.** There is no linked issue to reconcile. Custom mapping, mixed reading, DAG/AI rewrites, and GB implementation without authoritative data are explicit non-goals or blocked work.
- **pr-count — PASS.** No `.gstack/ship-policy.json` override exists, so one PR is planned; independent commits do not create a review queue.
- **units — PASS.** Milliseconds and P50/P95/P99 are consistent with the existing spec; no unit conversion or per-scheme unit multiplication is introduced.
- **perf-table — PROPOSED, not measured.** Exact machine/profile, 30 syllables × 64 candidates, one warmup, seven measured rounds, A/A and A/B interleaving, 48-key candidate stress, and 256-key direct display are specified. No absolute timing is claimed yet.

The feature surface adds no service or binary. Its only new distribution wiring is the existing macOS catalog and Windows scheme adapter, each with a corresponding native test. No browser, new package, or bundled asset is required.

### Review body — Architecture

Two arrangements were compared: a separate `unit.rs` versus the approved helper in existing `shuangpin/mod.rs`. The larger approach choice between correctness spine, compiled-table-first, and minimal patch was also made before this design. There is no new public module or service boundary requiring another abstraction.

The failure mode is explicit: invalid input stays raw, leading separators cannot start an arc, unmatched separators fail L2 proof, unknown schemes fail closed, GB stays unexposed without authoritative data, and performance regression blocks merge. Normal successful decoding is not the only defined path.

Red-flag check:

1. Hand-synced registries are removed through descriptors; FFI wire order remains intentionally independent and pinned.
2. Normal edges and display share one unit projection rather than maintaining two chunkers.
3. L1 and L2 retain distinct ownership; the design does not hide a conditional Exact bypass.
4. The helper is crate-internal, not an importable public backdoor.
5. Existing registry convenience functions remain thin callers; no needless forwarding module is added.
6. The helper follows the decoding domain, not a product screen.
7. An enum models variants; no base-class/partial-state hierarchy is introduced.
8. No config-only module or runtime registry is added.

### Review body — Code Quality

Shared-code assessment for `shuangpin/mod.rs`, `scheme.rs`, `engine/dag.rs`, and `engine/correction.rs`: callers are accounted for; offsets and `SpellingKind` remain explicit; Exact/fuzzy/correction/fallback behavior is not unified into a false equivalence. The shared projection is responsible only for raw consumption, not candidate policy or AI proof.

The main regression risks are now named and testable: invalid-pair correction, separator spans, repeated-separator L1/L2 differences, registry order, and platform interception. No mock of the unit under test is proposed. Windows validation and macOS controller tests remain separate host obligations.

### Review body — Test

The five-step check found no existing test to retire. Complete per-module published-table goldens and 414-syllable round-trips are complementary and remain. New tests target actual gaps rather than reproducing implementation helpers.

```
raw key event
  ├─ macOS double-pinyin apostrophe routing ─┐
  ▼                                         │
Composition.raw_keys                        │ QuanPin / period / slash unchanged
  ▼                                         │
shared unit projection ◀────────────────────┘
  ├─ normal edges → DAG → candidates → raw Enter
  ├─ display_pinyin → marked text / panel echo
  └─ Exact-only edges → L2 proof (fail closed otherwise)
```

Test Plan artifact: `/Users/zouguojun/.gstack/projects/rootazero-Lingxi/zouguojun-shuangpin-correctness-eng-review-test-plan-20261122-194847.md`.

Each new edge case and critical path has a value card and an explicit non-claim. In particular, Rust tests do not claim physical keyboard acceptance, synthetic frames do not replace real InputController events, and unrun performance tests prove nothing.

### Review body — Performance

The existing QuanPin-only P99 test is insufficient for this change. The approved matrix covers all seven built-in double-pinyin schemes, ordinary and separator inputs, display, and pathological cases at their real input boundaries. Baseline A/A noise and interleaved A/B runs are mandatory.

Absolute P95 budgets remain 5 ms key handling and 20 ms first candidate. Branch P95 regression beyond `max(5%, baseline A/A noise)` blocks merge. No performance result has been measured in this review; implementation must reproduce the baseline on main before optimizing or claiming non-regression.

### Review body — Outside Voice

The independent Pi reviewer returned `VERDICT: FINDINGS`. All five findings were source-verified and resolved: D2 covers macOS apostrophe precedence; invalid-pair correction is preserved; repeated-separator L1/L2 behavior is specified separately; Windows keeps `configError`; D3 and the 48/256-key split fix benchmark validity.

### Review body — TODO and approval readiness

`gstack-tasks prior --phase eng-review` returned no outstanding items. No new project TODO was created.

Approval readiness: **PASS**. All review issues are closed; unresolved findings: **0**. Every behavior-changing remedy has D1–D3 approval, and the remaining amendments are factual corrections required to preserve already-approved behavior. The final review report follows and is read back before logging.

### Implementation Tasks

1. Record the seven-scheme release baseline and baseline A/A noise on main; add failing pinyin, engine, L2, and macOS controller regressions for the approved contracts.
2. Implement the crate-internal unit projection in `core/crates/pinyin/src/shuangpin/mod.rs` and reuse it in `core/crates/pinyin/src/scheme.rs`; preserve invalid-pair correction and all raw spans.
3. Add engine coverage for separator candidates, repeated separators, raw Enter, fallback invariants, and Exact-only L2 proof.
4. Consolidate built-in descriptors without changing existing names or FFI numeric codes; add identity consistency tests.
5. Implement the D2 macOS route and real controller tests; keep QuanPin and period/slash regressions unchanged.
6. Run pinyin/engine/workspace tests plus macOS and Windows host suites. Keep the Windows `configError` test unchanged.
7. Run interleaved post-change release measurements and apply the D3 gate; investigate or revert regressions rather than widening budgets.
8. Implement GB/T 34947 and its macOS/Windows wiring only after the authoritative-source gate passes. Otherwise record it as blocked and do not add a partial mapping.
9. Request independent implementation review, perform real-input verification, and split separator, metadata, and any verified GB work into independently revertable commits.

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|---|---|---|---|---|---|
| Scope Challenge | all plans | Verified scope, sources, platform wiring, decisions, units, and measurement boundaries | 9 reality rows | PASS | 1 resolved — smaller arrangement |
| Architecture | internal shared unit and registries | Compared arrangements and failure modes; checked eight red flags | design-twice + red flags | PASS | 1 resolved — Windows wiring D1 |
| Code Quality | shared decoder and DAG contracts | Checked callers, raw spans, correction, L1/L2 ownership, and host validation | static source + tests read | PASS | 0 open |
| Test | new separator and host behavior | Preserved independent goldens; added value cards and real controller coverage | Test Plan artifact | PASS | 1 resolved — explicit L1/L2 matrix |
| Performance | seven-scheme shared hot path | Added A/A noise, A/B interleaving, real caps, and a blocking gate | proposed release runs | PASS | 1 resolved — D3 and 48/256 split |
| Outside Voice | standard independent challenge | Challenged the amended plan with a different Pi model | `88api/gpt-6.2-astra`, read-only | PASS | 5 resolved, 0 open |
| TODO Check | existing project tasks | Checked for outstanding eng-review items | `gstack-tasks prior --phase eng-review` | PASS | 0 |
| **Overall** | — | Design is ready for the next review gate; implementation and GB source verification have not run | — | **PASS** | **9 resolved, 0 open** |

NO UNRESOLVED DECISIONS

## CEO review — Step 0

Review depth: implementation-ready. Base branch: `main`. Working plan and report destination: this file. The user skipped a redundant office-hours pass and chose this existing engineering design as the product-review input.

### Decision ledger

| ID and owner | Contract and evidence | Current | Proposed | Status | Exact approval and scope |
|---|---|---|---|---|---|
| Path A / product+engine | Correctness spine, not compiled-table-first or a local patch | Selected Path A | None | approved | User selected A after the Gap Analysis; retain DAG, L2, fallback, raw Enter, goldens, and performance gates. |
| Structure / engine | Helper in existing `shuangpin/mod.rs` | No new module | None | approved | User selected the smaller arrangement; no feature reduction. |
| D1 / platform | Windows scheme adapter included | macOS + Windows wiring | None | approved | D1=B; preserve append-only numeric identity. |
| D2 / macOS | Active Chinese double-pinyin composition gives `'` to Rust | Double-pinyin precedence; QuanPin and `.`/`/` unchanged | None | approved | D2=A; real InputController regressions required. |
| D3 / performance | 48-key candidate cap, 256-key display-only stress, noise-aware 5% gate | A/A + A/B interleaved release comparison | None | approved | D3=A; preserve absolute 5/20 ms budgets and P50/P95/P99. |

### 0A — Premise challenge

The real problem is inconsistent treatment of the same raw double-pinyin input across candidates, marked-text display, and desktop key routing. The outcome is deterministic cross-scheme behavior without weakening L1, L2 proof, or latency. Doing nothing leaves explicit separators broken in ordinary decoding and allows future fixes to drift between two chunkers. The plan addresses the cause directly; scheme-count expansion and Custom UI are proxies, not part of this pain.

### 0B — Existing code leverage and landscape

Reuse `Scheme::decode_pair/decode_single`, Engine DAG and spelling evidence, existing correction/fallback, scheme switching, L2 Exact proof, and host tests. Rebuilding those systems would discard working behavior without improving separator ownership. The only new internal concept is the shared consumption unit.

Landscape synthesis:

- **Layer 1:** Rime's published double-pinyin recipes keep scheme data separate from the engine; ibus-libpinyin uses specialized phonetic editors and maintains pinyin-to-character mapping. Sources: `https://github.com/rime/rime-double-pinyin` and the ibus-libpinyin documentation returned by the landscape search.
- **Layer 2:** Current search results reinforce reusable scheme data and explicit editing models; they do not establish a universal repeated-separator policy or an authoritative GB/T mapping.
- **Layer 3:** Lingxi's smallest correct model is one raw-consumption projection with separate L1, display, and L2 policies. Copying a full external editor would add policy Lingxi has not approved.

### 0C — Dream state

```
CURRENT STATE                    THIS PLAN                       12-MONTH IDEAL
Separate pair/chunk rules  --->  One raw unit projection   --->  Every spelling scheme uses
Desktop routing divergence      + explicit host contracts       audited raw spans and metadata;
QuanPin-only perf evidence      + seven-scheme measurements     new schemes add data + goldens,
GB source blocked               + fail-closed source gate       not another decoder or UI fork.
```

No new approach decision was required: Path A and the smaller structure already settle 0D for this review.

### Reality rows

| premise | claim | receipt | verdict |
|---|---|---|---|
| Ordinary separator | Normal double-pinyin edges lack the general separator unit | `core/crates/pinyin/src/shuangpin/mod.rs:47-89` | verified |
| Display | Display mechanically chunks two keys | `core/crates/pinyin/src/scheme.rs:139-152` | verified |
| Correction | Invalid exact pairs may still produce correction edges | `core/crates/pinyin/src/shuangpin/mod.rs:92-123` | verified |
| macOS route | Apostrophe currently enters mixed-ASCII during composition | `apple/macos/Sources/InputController/InputController.swift:2280-2289` | verified |
| Windows config | Unknown schemes retain settings/disk and return `configError` | `platform-only/windows/tests/host_l1.rs:535-551` | verified |
| Performance cap | Production composition accepts at most 48 keys | `core/crates/engine/src/constants.rs:2` | verified |
| GB mapping | Complete official mapping is not yet readable | `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:146-160` | unverified; implementation blocked |
| Future timings | No double-pinyin comparative timing has been measured | `core/crates/engine/tests/l1_track_a_p99.rs:1-35` | unverified; baseline required |

REALITY: premise-table pass Eight claims use two explicitly unverified premises; unverified=2 `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:146-160`
REALITY: already-done pass Fetch and file/symbol logs since the task date found no upstream implementation 9b95bf37807b99073da1d69806f410d432caa880
REALITY: surface-check pass Cargo and release-query commands are declared in the engine guide; native host test seams exist `core/CLAUDE.md:82-99`
REALITY: binding-decisions pass Branch decision search was empty; Path A, structure, and D1–D3 are the binding answers `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:268-274`
REALITY: numbers pass Seven schemes and 414 syllables `core/crates/pinyin/tests/shuangpin_schemes.rs:10-40`; 48 keys `core/crates/engine/src/constants.rs:2`; 5/20 ms `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:250-285`; 15 files is [estimated] `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:214-214`; future timings are unmeasured
REALITY: deferred-asks pass No linked issue exists; Custom, mixed reading, DAG/AI rewrites, and unverified GB remain excluded or blocked `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:29-37`
REALITY: pr-count pass Default one PR; independent commits do not create a review queue `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:275-277`
REALITY: units pass Milliseconds and P50/P95/P99 match the existing spec; no unit conversion is introduced `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md:250-285`
REALITY: perf-table pass Machine/profile, 30×64 fixture, one warmup, seven measured rounds, A/A and A/B, 48/256-key cases, and main reproduction are proposed but unmeasured `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md:325-329`

### Mode recommendation

Recommend **HOLD SCOPE**: this is a correctness fix/refactor, the estimated 15-file count does not exceed the reduction threshold, and the engineering review already removed avoidable module and platform drift. Mode selection remains with the user; no scope change is approved by the recommendation.

### HOLD scope check and mode record

The user selected **HOLD SCOPE**. Governing approvals remain Path A, smaller structure, D1, D2, and D3. Although the plan touches an estimated 15 files, most are required scheme/host/tests rather than new moving parts: there is no new module, service, runtime registry, dependency, or public protocol family. Deferring Windows or the real macOS controller test would leave accepted behavior unproven; deferring performance proof would violate the selected priority. No current-scope item is deferrable without weakening an approved guarantee.

### 0I — Temporal interrogation

| Delivery stage | Implementer needs | Ambiguity / surprise resolved in advance | Effort estimate |
|---|---|---|---|
| Hour 1: foundations | Worktree, raw-span and correction contracts, baseline fixture, existing test commands | Reproduce main baseline and A/A noise before editing; record machine/profile | human ~1h / CC+gstack ~20min |
| Hours 2–3: core logic | `unit_at`, pair/separator/invalid consumption, correction spans, display ownership | Invalid pair still corrects; repeated separator differs between L1 and L2; raw Enter never uses display | human ~4h / CC+gstack ~45min |
| Hours 4–5: integration | Descriptor order, FFI append-only codes, macOS event precedence, Windows config errors | New host with old core fails closed; old numeric IDs never move; no silent QuanPin fallback | human ~3h / CC+gstack ~30min |
| Hour 6+: proof and polish | Native regressions, release A/B, independent review, real-input verification | 48-key cap versus 256 display-only; no GB exposure without authoritative source; revert commits independently | human ~4h / CC+gstack ~45min |

Feasibility blockers: authoritative GB/T mapping and unmeasured performance remain explicit gates. Pending product/design choices: none. These estimates are planning categories, not measured timings.

## CEO review body

Mode: HOLD SCOPE. All Sections 1–11 were evaluated. No new scope, behavior, or test-widening decision arose; existing approved remedies are retained rather than re-asked.

### Sections 1–11 findings

**1. Architecture.** The shared unit owns raw-key consumption only. Engine DAG retains path search, display retains presentation, and L2 retains Exact proof. No competing model is introduced. Descriptor data removes duplicate protocol/display/table registration without moving the numeric ABI. Finding count: 0.

**2. Errors and Rescue.** Empty input, nil host state, out-of-range offsets, invalid pairs, correction-off, repeated separators, unknown scheme codes, unreadable GB sources, and absent performance baselines all have explicit fail-closed or raw-preserving outcomes. There is no network retry, silent fallback to QuanPin, or invented gold standard. Finding count: 0.

**3. Security.** The change processes the same in-process keystrokes and produces no new persistence, telemetry, network request, AI input, credential path, or log field. GB provenance is build-time source validation, not keyboard-path networking. Existing sensitive-input and L2/L3 boundaries are unchanged. Finding count: 0.

**4. Data Flow.** The three shadow paths remain intentional: L1 may use fuzzy/correction, display uses Exact raw pronunciation, and L2 accepts only Exact full coverage. Host event routing precedes Rust decoding; scheme changes clear composition and invalidate AI generations before publishing a frame. Unknown schemes retain prior settings. Finding count: 0.

**5. Code Quality.** The helper has bounded input and no heap allocation. Platform adapters remain outside shared Rust. The design does not add a registry, thread, async runtime, lock, clock, or global mutable scheme state. Finding count: 0.

**6. Testing.** Every corrected contract has an observable assertion: raw spans, candidate presence/absence, display bytes, raw Enter, correction toggle, L2 acceptance/failure, controller events, numeric ABI, config errors, and latency distributions. Tests cannot prove unknown GB keys or unmeasured timings; those remain blocked. Finding count: 0.

**7. Performance.** Ordinary input remains bounded by 48 keys and existing fan-out. Display output is bounded by raw length. No per-key disk I/O, sort, cache, or background task is added. Candidate benchmarks assert accepted length; A/A noise and A/B interleaving distinguish regression from noise. Finding count: 0.

**8. Observability.** Failures are developer-observable through focused Rust, macOS, and Windows tests plus release benchmark output. No per-keystroke production logging or metrics are added, preserving the negligible-resource rule. Missing GB evidence and failed performance gates must be reported explicitly rather than hidden. Finding count: 0.

**9. Deployment.** Core, macOS, and Windows contracts land together in one PR. Numeric IDs are append-only, so old identities survive. GB is exposed only after core and both hosts agree on the same verified mapping. Revert units are independent commits. Finding count: 0.

**10. Reversibility.** Removing the shared unit, restoring the old display chunker, or reverting a scheme descriptor/GB entry is local. Reversibility 5/5; no data migration or persistent-state rewrite exists. Descriptor and golden provenance are the main low-cost maintenance debts. Finding count: 0.

**11. Text-input Interaction.** Active/inactive composition, Chinese/ASCII, QuanPin/double-pinyin, apostrophe/period/slash, marked text, raw Enter, and correction display states are specified. No new screen, visual component, animation, gesture, or accessibility tree is introduced. Real InputController and keyboard verification remain required. Finding count: 0.

### Required architecture diagram

```text
macOS InputController ---Chinese + active double-pinyin apostrophe--+
Windows TSF/TextService -------------------------------------------+--> Rust Host
                                                                    |      |
                                                                    |      v
                                                                    |  InputScheme
                                                                    |      |
                                           +------------------------+------------------------+
                                           |                        |                        |
                                           v                        v                        v
                                   Shared unit projection      Engine DAG              Scheme metadata
                                   raw span + unit kind        Exact/Fuzzy/Correction   name/label/table
                                           |                        |                        |
                                           +------------+-----------+                        v
                                                        |                              append-only host IDs
                                                        v
                                            candidates / marked display
                                                        |
                                                        +--> L2 Exact full-coverage proof (separate gate)
                                                        +--> Enter: original raw keys only
```

### Data flow — happy path

```text
RAW ni'hc
  |
  v
unit: ni' [Pair len=3] + hc [Pair len=2]
  |
  +--> DAG: syllables ni + hao; key offsets retain the apostrophe
  +--> display: ni'hao
  +--> L2: Exact full coverage can prove ni + hao
  +--> Enter: ni'hc
```

### Data flow — nil / out of bounds

```text
nil host / absent scheme
  |
  +--> no synthetic frame; existing host error or no-op boundary
  +--> no decode, no candidate mutation, no write

unit_at(keys, at) with missing keys.get(at) or checked-add overflow
  |
  +--> None
  +--> no unchecked indexing, no panic, no fabricated separator/syllable
```

### Data flow — empty and invalid input

```text
empty keys -> no units -> empty display, no candidates, empty raw commit

invalid pair / leading separator / correction disabled
  |
  +--> no Exact edge
  +--> display retains raw bytes
  +--> no L2 proof
  +--> no crash and no automatic raw commit
```

### Data flow — errors and correction

```text
invalid exact pair + correction ON
  |
  +--> neighboring-key Correction edge only, same raw span
  +--> display stays raw; L2 rejects Correction

invalid exact pair + correction OFF
  |
  +--> no candidate edge

unknown platform scheme
  |
  +--> configError
  +--> prior in-memory settings and disk bytes unchanged

GB source unavailable
  |
  +--> no gb2017 table/exposure
  +--> other seven-scheme fixes continue
```

### State and async ordering

```text
key event arrives
  |
  v
host checks Chinese + active composition + current scheme
  |
  +--> double-pinyin apostrophe: Rust engine
  +--> QuanPin or inactive/ASCII cases: existing host route
  |
  v
Rust consumes raw keys -> publishes frame -> host renders marked display

scheme switch
  |
  +--> same behavior: no-op
  +--> different behavior: invalidate AI generation, clear composition, reset navigation, publish frame
```

### Coupling diagram

```text
[pinyin scheme data] ---> [shared unit] ---> [Engine DAG]
       |                      |                  |
       |                      +--> [display]     +--> [candidate/L2 spans]
       v
[descriptor] ---> [Rust registry] ---> [FFI code] ---> [macOS + Windows adapters]

Forbidden new edges: display -> commit; display -> L2; shared Rust -> platform UI;
keyboard path -> network/clock/thread; numeric UI order -> ABI reorder.
```

### Security boundaries

```text
Untrusted raw keys
  |
  v
Bounded local decoder (48-key production composition)
  |
  +--> local candidates/display only
  +--> existing L2 sensitive-field and Exact-proof gates unchanged
  +--> no new persistence, telemetry, cloud request, secret, or log

External standard source --manual/build-time provenance only--> golden table
```

### Deployment diagram

```text
Commit 1: shared unit + display + core regressions
Commit 2: descriptor + stable Rust/FFI/Windows/macOS identities
Commit 3: GB only after authoritative source + both platform adapters
Commit 4: performance evidence and review artifacts (or recorded separately)
                  |
                  v
       one PR: core + hosts + native tests
                  |
                  v
       release only with passing behavior and performance gates
```

### Rollback diagram

```text
Core regression       -> revert Commit 1; old tables/DAG/fallback remain
Metadata/ABI problem  -> revert Commit 2; restore previous host mapping
GB provenance problem -> do not expose, or revert Commit 3 only
Performance problem   -> stop merge; compare main A/A and branch A/B; revert offending commit
Host routing problem  -> revert D2 event-precedence commit; core separator support remains dormant for old host
```

### Error / Rescue matrix

| Surface | Failure | Result / rescue |
|---|---|---|
| unit decoder | missing key, overflow, invalid pair | None/raw-preserving Invalid; no panic or invented Exact |
| correction | invalid pair with correction on/off | Correction-only with same span / no edge |
| L1 repeated separator | interior separator crossed by DAG | Existing L1 semantics pinned by two-syllable fixture |
| L2 repeated separator | unmatched separator in exact walk | Fail closed; no AI proof |
| macOS routing | apostrophe would enter mixed ASCII | D2 route to Rust only in active Chinese double-pinyin composition |
| scheme switch | same/different scheme | no-op / clear composition and invalidate generation |
| Windows config | unknown scheme | configError; settings and disk unchanged |
| GB source | official table unavailable | Keep blocked; no new scheme exposure |
| benchmark | baseline noise or >48-key input | A/A noise gate; 48-key candidate case, 256 display-only |

### Stale diagram audit

- Existing keyboard-spec diagrams retain their ownership roles; this design adds raw-unit consumption without changing L1/L2/L3 responsibilities.
- Existing architecture references that imply double-pinyin display is independent of raw units are superseded by this document's shared projection.
- Existing UI diagrams are not invalidated: there is no new window, candidate region, or visual component.
- No stale diagram is silently edited; implementation must update only directly affected references if code behavior changes their claim.

### Implementation tasks

| ID | Stream | Task | Exit artifact |
|---|---|---|---|
| S-01 | sequential | Reproduce main baseline, A/A noise, machine/profile, 48-key accepted-length fixture | Baseline record with P50/P95/P99 |
| C-01 | core | Add bounded shared unit and ordinary separator/correction spans | Rust unit/span tests |
| C-02 | core | Consume shared units for display without changing raw Enter | Display/raw regression tests |
| C-03 | core | Pin repeated-separator L1/L2 and fallback/Exact contracts | Engine/L2 golden tests |
| D-01 | integration | Converge descriptor metadata; append FFI/Windows IDs; preserve configError | ABI/config tests |
| D-02 | integration | Apply D2 macOS event precedence | Real InputController tests |
| D-03 | verification | Run seven-scheme A/A + A/B release comparison | Blocking non-regression report |
| D-04 | blocked integration | Add GB only with authoritative complete mapping and provenance | Independent goldens + both host tests, or remain blocked |
| F-01 | verification | Run workspace/native suites, independent review, real keyboard + D6A VoiceOver verification | Test/review/accessibility record |

Sequential prefix: S-01 -> C-01. C-02 and C-03 depend on C-01. D-01 and D-02 depend on the core span contract. D-03 and F-01 depend on implementation. D-04 is independently blocked by evidence and never blocks unrelated seven-scheme corrections.

### Completion summary

The plan is internally coherent and implementation-ready for the seven existing schemes, separator/display correctness, host routing, metadata, and performance proof. GB remains blocked until its authoritative mapping is readable. No implementation, latency result, real keyboard acceptance, or new scheme support is claimed by this review.

---

## Design review

Target: this approved Path A plan on `shuangpin-correctness`. The user selected all seven review areas, then explicitly approved text-only review after the image provider reported no API key. No mockup, screenshot, hand-built HTML board, or new visual component was produced.

### Step 0 and existing leverage

- Initial design completeness: 8/10. Behavior was specific, but the user-visible hierarchy, state table, and per-key journey were not yet collected in one place.
- `DESIGN.md`: none. There is no new token or component surface to calibrate; existing native input UI is the binding design system.
- Existing leverage: IMK marked text, `FrameSnapshot.displayPinyin`, panel echo, the existing candidate window and highlight, existing Escape/mixed-ASCII routes, and Windows' existing host UI. Reuse these rather than introducing a separator hint, popup, toast, animation, color, font, or gesture.
- Mockups: the design binary was present, but its first generation attempt failed before any image with `No image API key found (OpenAI or Gemini)`. The user chose text-only; no image budget was consumed and no visual approval is claimed.

### Information hierarchy

```text
Host application text field
  └─ PRIMARY: existing inline marked text, e.g. ni'hao
       └─ SECONDARY: existing candidate window and selection highlight
            └─ TERTIARY: existing raw composition retained internally;
                         Enter still commits ni'hc, never the display projection
```

If only three things can be shown, they are the current readable composition, the existing candidates, and the current selection. No additional explanatory chrome competes with them.

### Interaction state coverage

| Feature | Loading | Empty | Error / invalid | Success | Partial |
|---|---|---|---|---|---|
| Inline composition | No new asynchronous state; L1 stays immediate | No composition means no new marked text or panel | Invalid unit remains raw; no popup or substitution | Valid pairs show readable pinyin with the existing separator | Valid prefix is projected; trailing/incomplete unit remains raw |
| Existing candidate window | No new loading spinner | Existing no-composition behavior is unchanged | Existing Raw/no-candidate behavior is unchanged; no new error UI | Existing Chinese candidates and highlight are reused | Existing partial-selection behavior and remaining display are preserved |
| Mixed ASCII | No new state | Apostrophe in empty composition keeps existing behavior | Period/slash and QuanPin keep existing behavior | Existing ASCII composition remains available | Escape cancels the active Chinese composition; a later apostrophe uses the existing empty-composition route |

### User journey and emotional arc

| Step | User does | User sees / feels | Contract |
|---|---|---|---|
| 1 | Types `n` | Existing pending input; no surprise | No new UI |
| 2 | Completes `ni` | Readable `ni` | Ordinary pair projection |
| 3 | Types `'` | `ni'`; separator is visible, not hidden | Trailing separator remains raw |
| 4 | Types `h` | `ni'h`; incomplete tail remains honest | No speculative syllable substitution |
| 5 | Completes `hc` | `ni'hao` with existing Chinese candidates | The complete pair becomes `hao`; raw keys are retained |
| 6 | Selects a candidate | Existing Chinese commit and remaining composition | Candidate selection behavior is unchanged |
| 7 | Instead presses Enter | `ni'hc` exactly | Display never replaces raw Enter |
| 8 | Wanted mixed ASCII instead | Escape cancels Chinese composition; empty-composition apostrophe remains available | Existing escape hatch, no new shortcut |

Five-second goal: the input remains predictable. Five-minute goal: separator and candidate behavior feel like one coherent path. Long-term goal: readable display never reinterprets what the user explicitly typed.

### Seven-pass results

| Pass | Before | After | Result |
|---|---:|---:|---|
| 1 Information architecture | 8 | 10 | Hierarchy added using only existing surfaces |
| 2 Interaction states | 8 | 10 | User-visible empty/error/success/partial states specified; no new loading or error chrome |
| 3 User journey | 8 | 10 | Per-key storyboard and existing Escape/mixed-ASCII route recorded |
| 4 AI slop risk | 10 | 10 | OPERATE mode; zero hard rejections; no generic cards, decoration, marketing copy, or new motion |
| 5 Design-system alignment | 10 | 10 | No `DESIGN.md`, but also no new tokens/components; native marked text and candidate panel are explicit |
| 6 Responsive & accessibility | 8 | 10 | D6A approved VoiceOver + keyboard smoke verification; desktop IME has no new mobile/tablet surface |
| 7 Unresolved decisions | unscored | unscored | No new unresolved decision; D6A was resolved in Pass 6 |

Pass 4 litmus: product identity is the existing Lingxi IME, the visual anchor is the existing marked text, cards are unnecessary, no motion is added, and removing decorative shadows changes nothing because none are proposed. Headline scanning and marketing-page checks are not applicable. Universal font/color rules introduce no requirement to restyle the native input surface.

### Decision ledger — D6A accessibility verification

- State: answered — 6A Add accessibility checks, approved by the user.
- Evidence: changing marked text from raw double-pinyin keys to readable pinyin also changes what assistive technology may consume. The plan previously required real controller and keyboard verification but did not explicitly require VoiceOver.
- Approved remedy: during macOS acceptance, exercise `ni'hc`, candidate selection, and Enter with VoiceOver and keyboard navigation; record actual announcements and focus behavior. Verify no focus loss, duplicate announcement, or inaccessible candidate selection. Do not add hint UI or claim a result before the manual run.
- Declined alternatives: deferring to TODOS would leave accessibility unverified in this branch; skipping would keep Pass 6 below 8/10.

### Outside design voice

The native independent Pi reviewer `88api/claude-opus-5-5` completed with **CLEAN** and no findings. It confirmed all seven areas, the lack of new UI, D6A's presence, and that accessibility/performance results remain unmeasured until implementation. Its recommendation is to proceed to implementation, beginning with the D3 baseline and ending with real InputController and D6A verification.

Codex was not launched under this Pi harness; completed external outside coverage is unavailable. The native result is not relabeled as an external or Codex pass.

### NOT in scope

- New candidate regions, separator hints, popups, animations, colors, fonts, tokens, or gestures: no new visual problem was identified.
- Reopening QuanPin apostrophe, period/slash mixed-ASCII, raw Enter, Custom schemes, mixed decoding, or AI behavior: prior decisions remain binding.
- Claiming VoiceOver, real keyboard, GB mapping, or performance acceptance before the corresponding evidence exists.

### What already exists

- Native macOS marked text and candidate presentation, including `FrameSnapshot.displayPinyin` and panel echo.
- Existing Chinese composition cancellation and empty-composition mixed-ASCII routes.
- Existing Windows host scheme configuration and error behavior.
- Existing keyboard selection/highlight behavior; D6A adds verification, not a parallel accessibility UI.

### TODOS.md updates

None. The only new finding produced an approved in-scope verification task, so there is no deferred design-debt proposal.

### Implementation Tasks

Synthesized from this review's findings. Earlier `design-review` task list: none.

- [ ] **T1 (P1, human: ~30min / CC+gstack: ~5min coordination)** — macOS InputController — Verify keyboard and VoiceOver behavior for the new marked-text projection.
  - Surfaced by: Pass 6 — marked-text pronunciation and focus behavior lacked explicit assistive-technology acceptance.
  - Files: `docs/superpowers/specs/2026-11-22-shuangpin-correctness-spine-design.md`, implementation-time macOS verification record; production files remain those already assigned to D-02/F-01.
  - Verify: with VoiceOver enabled, type `ni'hc`, navigate/select a candidate, and press Enter; record actual announcements, focus, and raw output without claiming an unrun pass.

_No new tasks from Passes 1–5 or Pass 7: those changes are documentation of already accepted behavior. D6A is also carried into F-01 so implementation planning cannot drop it._

## Design Review Completion Summary

```text
+====================================================================+
|         DESIGN PLAN REVIEW — COMPLETION SUMMARY                    |
+====================================================================+
| System Audit         | No DESIGN.md; existing native IME UI only    |
| Step 0               | 8/10; all seven areas; text-only approved    |
| Pass 1  (Info Arch)  | 8/10 → 10/10                               |
| Pass 2  (States)     | 8/10 → 10/10                               |
| Pass 3  (Journey)    | 8/10 → 10/10                               |
| Pass 4  (AI Slop)    | 10/10 → 10/10                              |
| Pass 5  (Design Sys) | 10/10 → 10/10                              |
| Pass 6  (Responsive) | 8/10 → 10/10                               |
| Pass 7  (Decisions)  | 0 new resolved, 0 deferred                  |
+--------------------------------------------------------------------+
| NOT in scope         | written (3 groups)                           |
| What already exists  | written                                      |
| TODOS.md updates     | 0 items proposed                             |
| Approved Mockups     | 0 generated, 0 approved; text-only           |
| Decisions made       | 1 added to plan (D6A)                        |
| Decisions deferred   | 0                                            |
| Overall design score | 8/10 → 10/10                                |
+====================================================================+
```

Plan is design-complete. Run `/design-review` after implementation for visual QA, and complete D6A rather than treating this plan score as an accessibility result.

### Unresolved Decisions

None.

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|---|---|---|---:|---|---|
| CEO Review | `/plan-ceo-review` | Scope & strategy | 1 | PASS | HOLD SCOPE; 0 open decisions |
| Eng Review | `/plan-eng-review` | Architecture & tests | 1 | PASS | 9 resolved; 0 open; plan readiness only |
| Design Review | `/plan-design-review` | UI/UX and text-input interaction | 1 | clean | score 8/10 → 10/10; 1 decision |
| Outside Design Voice | independent native Pi review | Independent design check | 1 | CLEAN (native) | 0 findings; external coverage unavailable |
| DX Review | not applicable | No developer-experience surface changed | 0 | not run | N/A |

**OUTSIDE COVERAGE:** native `88api/claude-opus-5-5` completed CLEAN; Codex/external design coverage was not completed and remains unavailable. This does not negate the native clean result and is not an external pass.

**VERDICT:** CEO + ENG + DESIGN CLEARED for writing-plans and implementation. Runtime tests, D3 performance, D6A accessibility, and the independent GB source gate remain mandatory evidence, not completed results.

NO UNRESOLVED DECISIONS
