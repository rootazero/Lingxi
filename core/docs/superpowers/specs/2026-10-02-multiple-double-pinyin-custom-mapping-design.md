# 多双拼方案与自定义映射设计

- 日期：2026-10-02
- 状态：2026-10-02 对话设计已批准；书面 spec 待用户审核；未实施。同日按自审修订（身份与行为分离、无碰撞 registry、操作级 resolver、规范行为序列仅用于指纹、跨方案验收口径、内置消歧显式化、单键规则、诊断闭合、性能与来源门禁口径）；同日按自审收口四点：unsupported 音节反向编码的结构化拒绝（§9.6）、`set_scheme` 行为相同为真正 no-op（§8）、完全重复条目仍为编译错误（§4.2）、单键规则沿用现有语义并 26 键穷举（§5.1、§11）。本文无未决设计问题。
- 起点：公开仓库 `main` @ `3fd73cdbf54b`。
- 主规范关系：本文是 [核心引擎 v1 设计](2026-09-19-lingxi-core-engine-design.md) 的专题规范，替代其 §2「其他双拼方案（自然码、微软、搜狗）；结构上只是加表」与 §7.1 `InputScheme::QuanPin | ShuangPin(Scheme)`（代码中为 `ShuangPin(&'static Scheme)`）的表述。主规范的其余约束（§4 延迟门槛、§5.2 硬约束、§7.1 模糊音与邻键纠错、§7.2 增量不变量、§8 学习数据）不变，本文不放松其中任何一条。主规范 2026-10-02 修订处引用本文。

## 1. 层级与范围

本设计属于 L1 确定性输入引擎的公开输入层，AI 关闭时完整可用，不产生 L2 / L3 结果，不涉及 generation；方案切换与按键解码都属于 Track A。

涉及：
- `lingxi-pinyin`：方案类型、冷路径定义与编译器、编译表、内置四表、解码与编码。
- `lingxi-engine`：必要接线——`EngineConfig.scheme` 的类型变化与唯一的方案切换入口（§8）。
- 公开工具与评测协议：`lingxi-cli`、`tools/lx-build` 的方案名、readings / generation JSON、eval 与 bench 矩阵。

不涉及：Swift UI、宿主配置文件格式、FFI 字节协议与内存布局、云端、Custom 方案的文件格式与持久化。它们由各自子项目 spec 引用本文的语义，本文不为其预设字段。

## 2. 类型模型：身份与行为

```rust
#[derive(Clone, Debug, Default)]
pub enum InputScheme {
    #[default]
    QuanPin,
    DoublePinyin(DoublePinyinScheme),
}

/// 不可变句柄。内置与自定义使用同一种编译表与同一个解码器，只是所有权不同。
#[derive(Clone, Debug)]
pub struct DoublePinyinScheme(Repr);

#[derive(Clone, Debug)]
enum Repr {
    Builtin(BuiltinDoublePinyin),
    Custom(Arc<CompiledDoublePinyinTable>),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum BuiltinDoublePinyin { Xiaohe, Ziranma, Microsoft, Sogou }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DoublePinyinSchemeId {
    Builtin(BuiltinDoublePinyin),
    Custom(SchemeFingerprint),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
#[non_exhaustive]
pub enum FingerprintVersion { Fp1 }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SchemeFingerprint { pub version: FingerprintVersion, pub digest: [u8; 16] }

impl DoublePinyinScheme {
    pub fn builtin(which: BuiltinDoublePinyin) -> Self;
    pub fn custom(def: &DoublePinyinDefinition) -> Result<Self, CompileErrors>;
    pub fn from_compiled(table: Arc<CompiledDoublePinyinTable>) -> Self;
    pub fn id(&self) -> DoublePinyinSchemeId;
    pub fn table(&self) -> &CompiledDoublePinyinTable;   // 热路径唯一取表方式
    pub fn same_behavior(&self, other: &Self) -> bool;
}

impl InputScheme {
    pub fn by_name(name: &str) -> Option<InputScheme>;      // 只认五个内置名
    pub fn canonical_name(&self) -> Option<&'static str>;   // QuanPin 与四内置为 Some；Custom 为 None
    pub fn protocol_key(&self) -> Cow<'static, str>;        // 内置为公开名；Custom 为版本化指纹键（§9.4）
    pub fn same_behavior(&self, other: &Self) -> bool;
}
```

- `Builtin` 是稳定枚举，`table()` 对它是一次 `match` 取 `&'static` 常量表；`Custom` 是 `Arc` 解引用。两者都无锁、无分配、无全局查找。
- 没有全局 registry，没有按名字或按指纹的运行时注册表；句柄本身携带全部行为。
- **身份**由 `DoublePinyinSchemeId` 给出：内置为枚举值，Custom 为 `SchemeFingerprint`。显示名、别名、注释、作者等元数据不属于句柄，不参与身份、不进规范行为序列（§5.2）；需要显示名的调用方自行持有。
- **行为**由编译表的完整行为字段（`pair`、`single`、`encode`、`unsupported`，§5.1）决定。`same_behavior` 对两张编译表做全表比较：同一内置枚举值直接为真；否则先比指纹（不同即假），指纹相同再做完整行为表比较，表不同即假。判定「行为相同」必须同时满足指纹相同与完整行为表相等。
- Custom 不自动合并或改写为 Builtin：即使某个 Custom 与某个内置方案行为逐字段相同，它的身份仍是 `Custom(fingerprint)`，`canonical_name()` 仍为 `None`。
- 碰撞（指纹相同而行为表不同）只能由同时持有两张表的边界发现——`set_scheme`（§8）与协议 resolver 的使用方（§9.2）；发现时该次比较判为「行为不同」，或该次解析被拒绝。纯编译器只看到一份定义，不报告也无法报告跨实例碰撞。
- 相等语义：`DoublePinyinScheme` 与 `InputScheme` 手写 `PartialEq` / `Eq`，按**身份**比较——同为 `QuanPin`；同一内置枚举值；同为 Custom 且 `Arc::ptr_eq` 或（指纹相同且完整行为表相等）。内置与 Custom 永不相等。该关系自反、对称、传递，故可实现 `Eq`；不实现 `Hash`。`EngineConfig` 保留现有 `#[derive(Clone, Debug, PartialEq)]`，去掉 `Copy`，其 `scheme` 字段按上述身份相等比较。`set_scheme` 的 no-op 判定用 `same_behavior`，不用 `==`；no-op 时保留当前句柄，不安装调用方句柄（§8）。
- `InputScheme` 失去 `Copy`、保留 `Clone`；`EngineConfig` 随之失去 `Copy`。原依赖 `Copy` 的调用点改为借用或显式 `clone()`；热路径只借用 `&CompiledDoublePinyinTable`，不克隆句柄。
- 命名：`by_name` 与 `canonical_name` 只覆盖 `quanpin` 与四个内置名，由单一注册元数据（§9.5）实现；Custom 只有 `protocol_key()`。现有 `name() -> &'static str` 由 `canonical_name` / `protocol_key` 取代，报告与 JSON 中的方案字段写 `protocol_key()`。

## 3. 音节空间与格式不变量

- canonical 音节仍是 `lingxi-pinyin` 现有音节表的 414 项，音节 id 即字母序编号，`TABLE_HASH` 不变。
- Custom 方案只能把键映射到已有音节，不能新增音节。
- `.lx` 容器、词典、学习 TSV、DAG、lattice、LM 的格式与语义都不变。所有方案的解码结果都是 canonical 音节 id 与 `SyllableSpec`，下游不知道当前是哪个方案。

## 4. 冷路径定义：`DoublePinyinDefinition`

### 4.1 强类型

```rust
/// a–z，构造时校验；越界不可表示。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Key(u8);                    // 0..26
impl Key { pub fn from_ascii(b: u8) -> Option<Key>; pub fn index(self) -> usize; }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct KeyPair(pub Key, pub Key);

/// 零声母音节的一条显式映射。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ZeroInitialEntry { pub pair: KeyPair, pub syllable: SyllableId }

pub struct DoublePinyinDefinition {
    pub initials: Vec<(Key, Initial)>,           // 声母键；编译器只认显式列出的项，同名声母的代填由外围 helper 完成
    pub finals: Vec<(Key, Vec<Final>)>,          // 韵母键；一键可对多个韵母
    pub zero_initial: Vec<ZeroInitialEntry>,     // 零声母：显式键对 → 音节
    pub overrides: Vec<(KeyPair, SyllableId)>,   // 显式键对 → 音节（消歧与例外）
    pub canonical: Vec<(SyllableId, KeyPair)>,   // 多键对可达同一音节时的显式规范编码
    pub unsupported: Vec<SyllableId>,            // 显式声明本方案不可输入的音节
}
```

`Initial`、`Final`、`SyllableId` 都是封闭的强类型（声母 23 项、韵母取自音节表、音节 id < 414），只能由校验过的构造函数产生，与 `Key` 同样派生 `Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord`（§6 的诊断排序依赖它们的 `Ord`）。字符串（如 `"zh"`、`"iang"`、`"vi"`）只在外围 helper `DoublePinyinDefinition::from_text_rules(...)` 中解析，解析失败也归入 §6 的结构化诊断；编译器本身不接触字符串。定义不含显示元数据。

零声母：进入编译器的表示只有 `zero_initial` 中的显式 `KeyPair → SyllableId` 条目，没有策略枚举、没有闭包。外围可以提供 convenience helper，按常见写法（如单字母韵母双写、两字母韵母原样两键、首键取韵母首字母次键取韵母键）生成这些条目；helper 的输出与手写条目对编译器没有区别。条目的音节必须是零声母音节（不以 `INITIALS` 中任何声母开头），否则报 `NotZeroInitial`。

### 4.2 编译规则

编译 `compile(&DoublePinyinDefinition) -> Result<Compiled, CompileErrors>` 是纯函数，`Compiled { table: CompiledDoublePinyinTable, report: CompileReport }`。步骤与优先级固定：

1. 结构检查：各字段内同一键（`initials` 的键、`finals` 的键及同一键下的韵母、`zero_initial` 与 `overrides` 的键对、`canonical` 与 `unsupported` 的音节）出现两次即 `Duplicate`，不论两次的值是否相同——两条逐字相同的条目（exact duplicate）同样是编译错误，不去重、不放宽。这是既定的严格、可审计策略：定义中每一项都恰好出现一次，评审与诊断无需推断哪一条生效；不是开放问题。零声母条目的音节非零声母即 `NotZeroInitial`。
2. 规则展开：对每个声母键 × 韵母键，把「声母 + 韵母」按音节表过滤得到合法音节；`zero_initial` 条目原样加入。结果是 `KeyPair → 候选音节集合`。
3. 规则冲突：候选集合含两个及以上不同音节、且该键对未被 `overrides` 命名，是硬错误 `PairConflict`，不按书写顺序或优先级静默取一。
4. 应用 `overrides`：override 覆盖该键对的展开结果（被 override 命名的键对不报 `PairConflict`）。
5. 单键表：见 §5.1 `single` 的生成规则。零声母条目与 override 不改变单键规则。
6. 编码表：对 414 个音节逐一求可达键对集合（第 4 步之后的 `pair`）。
   - 集合为空且未声明 unsupported：`Unreachable`；集合非空且被声明 unsupported：`UnsupportedButReachable`。
   - 集合大于一：必须在 `canonical` 中显式选一个，未选为 `AmbiguousEncoding`，所选不在集合中为 `CanonicalNotReachable`。
   - 集合恰好为一：该键对即规范编码；`canonical` 中再写同一项允许，写其他键对为 `CanonicalNotReachable`。
   - `canonical` 为 unsupported 音节给出编码：`CanonicalForUnsupported`。
7. 所有检查跑完再返回：任何一条失败都返回包含全部诊断的 `CompileErrors`，不在第一处失败即停。

多个键对可以映射到同一音节（解码多对一）；编码永远是确定的一对一。

`CompileReport` 是编译成功时的确定性说明（排序同 §6）：被 override 消解的冲突键对及其候选集合、unsupported 音节、多键对可达的音节及其规范编码。它不参与身份与指纹，供内置表的穷举测试与评审核对。

## 5. 编译表

### 5.1 结构

```rust
pub struct CompiledDoublePinyinTable {
    pair: [u16; 676],              // (first.index() * 26 + second.index()) → 音节 id；NONE = 0xFFFF
    single: [SingleEntry; 26],     // 末尾单键
    encode: [[u8; 2]; 414],        // 音节 id → 规范键对（ASCII）；unsupported 为 [0, 0]
    unsupported: [u64; 7],         // 414 位位图
    fingerprint: SchemeFingerprint,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SingleEntry { tag: u8 /* 0 = 无, 1 = 区间 */, lo: u16, hi: u16 }

impl CompiledDoublePinyinTable {
    pub fn decode_pair(&self, first: u8, second: u8) -> Option<u16>;
    pub fn decode_single(&self, key: u8) -> Option<SyllableSpec>;
    pub fn encode(&self, id: u16) -> Option<[u8; 2]>;
    pub fn is_unsupported(&self, id: u16) -> bool;
    pub fn fingerprint(&self) -> SchemeFingerprint;
    pub fn same_behavior(&self, other: &Self) -> bool;   // pair / single / encode / unsupported 全表比较
}
```

- 单键表 `single`：每项是现有音节 id 字母序上的闭区间 `[lo, hi]`；无项的 sentinel 是 `tag = 0, lo = 0, hi = 0`。生成语义与现有 `Scheme::decode_single` 一致：键 k 若在 `initials` 中映射了声母，前缀取该声母；否则前缀取 k 的字面字母；再调用现有 `prefix_range(前缀)`，有结果为区间项，`None` 为无项。即：键 k 无声母映射且其字面字母不是任何 canonical 音节的前缀时，该键无单键项，`edges_at` 不为它产生单键 edge（由主规范 §7.1 的占位边兜底）。这是保持现有语义的既定规则，不是待定项；零声母条目与 override 不改变这条规则。`decode_single` 对非 a–z 键返回 `None`。
- `decode_pair` / `decode_single` / `encode` 都是 O(1) 数组下标：先把 ASCII 字节映射为 `Key`（非 a–z 返回 `None`），再 `get(..)` 取表；越界、`NONE`、无项、unsupported 一律返回 `None`，不 panic。无分配、无锁、无哈希、无全局查找。
- Rust 内存大小与 §5.2 的规范行为序列分开：`SingleEntry` 在序列中是 5 字节，内存中可因对齐更大；字段顺序与填充由编译器决定，规范序列不依赖内存布局。唯一硬门槛是 `size_of::<CompiledDoublePinyinTable>() <= 4096`，以编译期断言与测试双重检查。
- 编译表不含显示元数据。

### 5.2 规范行为序列（仅用于指纹）

指纹的输入是一条确定的规范行为字节序列，由编译表的行为字段逐字段写出，全部整数小端，与平台、编译器、内存布局无关。它**不是存储或交换格式**：没有公共 parser，不写盘、不进 JSON、不跨进程传输；生成它的函数是 crate 内部实现（测试可用）。

| 顺序 | 字段 | 字节 |
|---|---|---|
| 1 | 魔数 `LXDP` | 4 |
| 2 | `serialization_version`（首版为 1） | 2 |
| 3 | `syllable_table_hash`（即 `lingxi-pinyin::syllable::TABLE_HASH`） | 8 |
| 4 | 音节数 414（u16） | 2 |
| 5 | 段标记 `0x01`，随后 676 个 u16：`pair` 按 `first * 26 + second` 升序 | 1 + 1352 |
| 6 | 段标记 `0x02`，随后 26 项单键：每项 tag u8、lo u16、hi u16；无项写 `00 0000 0000` | 1 + 130 |
| 7 | 段标记 `0x03`，随后 414 项编码：每项两字节 ASCII，unsupported 写 `00 00` | 1 + 828 |
| 8 | 段标记 `0x04`，随后 unsupported 位图 7 个 u64，第 i 位对应音节 id i，第 414 位起为 0 | 1 + 56 |

- 每段长度固定且由 `serialization_version` 决定；序列总长对给定版本是常数。
- 只编码编译后的行为；定义的书写顺序、规则写法、override 与规则展开谁贡献了某一项，都不影响序列。两个定义编译出相同行为即得到相同序列。
- `serialization_version` 是内部规范序列布局的版本；布局任何改动都必须递增它，不得复用旧版本号。

### 5.3 指纹

指纹算法版本（`FingerprintVersion`）与内部序列版本（`serialization_version`）是两个独立的版本号：

- 域串只在指纹算法本身改变时升级。
- 内部序列布局升级时递增 `serialization_version`，并同时发布新的 `FingerprintVersion`（协议键前缀随之变化）；旧的指纹版本永远只对应旧的「算法 + 布局」组合，不得偷偷复用。
- `SchemeFingerprint` 携带 `version`，可判别；协议文本形式见 §9.4。

`Fp1` 精确规定为双域 FNV-1a-64 合成 128 位，输入为 `serialization_version = 1` 的规范行为序列 `seq`：

- FNV-1a-64：offset basis `0xcbf29ce484222325`，prime `0x100000001b3`，逐字节 `h ^= b; h = h.wrapping_mul(prime)`。
- `h1 = fnv1a64(b"lingxi.double-pinyin.fp.v1.a\0" ++ seq)`；
- `h2 = fnv1a64(b"lingxi.double-pinyin.fp.v1.b\0" ++ seq)`；
- `digest = h1.to_le_bytes() ++ h2.to_le_bytes()`（16 字节）；文本形式为 32 位小写十六进制，按上述字节顺序。

选择理由：仓库已用 FNV-1a-64 钉死 `TABLE_HASH`，不引入新依赖；双域合成 128 位降低偶然碰撞。它是稳定身份，不是安全签名，不防恶意构造碰撞；因此任何判定行为相同的地方都在指纹相同后再做完整行为表比较（§2）。

### 5.4 内置表

- 四张内置表以常量 / 构建期静态表形式存在于 `lingxi-pinyin`（与 `fuzzy.rs` 的 `const fn` 预展开同类做法，不引入 build 依赖），`DoublePinyinScheme::builtin` 直接引用 `&'static` 常量，运行时不编译。
- 每个内置方案同时保留其 `DoublePinyinDefinition`（源码形式）。测试用 §4.2 的编译器重编译该定义，与常量表逐字段比较行为字段与指纹，并检查常量表满足 §4.2 / §5.1 的同一套不变量；常量表与定义任一改动而另一方未同步即测试失败。
- 内置定义必须把旧实现依赖书写顺序的消歧全部显式化为 `overrides` 与 `unsupported`，不得依赖 `final_keys` 的排列顺序。小鹤至少钉住现有测试证实的 `jt→jue`、`qt→que`、`xt→xue`、`lt→lve`、`nt→nve`、`lo→luo`，并把 canonical `lo` 声明为 unsupported。这不是完整清单；完整清单由 `CompileReport` 与 676 键对穷举测试验证：任何未被 override 命名的多候选键对都会以 `PairConflict` 让内置定义编译失败。
- Custom 方案在冷路径编译一次，结果放进 `Arc`；之后所有克隆共享同一张表。

## 6. 数据流与错误

```
keys ─▶ InputScheme ─▶ CompiledDoublePinyinTable ─▶ canonical 音节 id / SyllableSpec ─▶ 现有 DAG / dict / lattice / LM
```

- 双拼 `edges_at` 改为以 `&CompiledDoublePinyinTable` 为参数，逻辑同现有：两键可用时 `decode_pair` 得 `Exact` 边，再追加 `Fuzzy` 与 `Correction` 边；只剩一键时 `decode_single` 得 `Abbrev` 边。
- 模糊音作用在音节 id 上（`fuzzy_of(id, mask)`），所有方案共用同一张规则表，不按方案定制。
- 邻键纠错：在原始键上做 QWERTY 同排邻键替换，替换后的键对重新查当前方案的表；纠错只换键、不换表。
- 无效键（非 a–z）、无映射键对、unsupported 音节、越界索引都返回空边集，不 panic、不回退全拼；该偏移若因此没有任何真实入弧，由主规范 §7.1 既有的长度 1 占位边兜底。
- 编译错误是结构化聚合诊断：

```rust
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompileErrors(Vec<CompileError>);   // 非空；排序且去重，见下

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum CompileError {
    // 外围 helper 的解析错误（无键对 / 音节 id 的全局错误）
    InvalidKey { input: String },
    InvalidInitial { input: String },
    InvalidFinal { input: String },
    InvalidSyllable { input: String },
    // 结构
    Duplicate { field: DefinitionField, entry: EntryKey },
    NotZeroInitial { pair: KeyPair, syllable: SyllableId },
    // 解码
    PairConflict { pair: KeyPair, syllables: Vec<SyllableId> },
    // 编码
    Unreachable { syllable: SyllableId },
    UnsupportedButReachable { syllable: SyllableId, pairs: Vec<KeyPair> },
    AmbiguousEncoding { syllable: SyllableId, pairs: Vec<KeyPair> },
    CanonicalNotReachable { syllable: SyllableId, pair: KeyPair },
    CanonicalForUnsupported { syllable: SyllableId, pair: KeyPair },
}
// DefinitionField：Initials / Finals / ZeroInitial / Overrides / Canonical / Unsupported
// EntryKey：Key(Key) / Final(Key, Final) / Pair(KeyPair) / Syllable(SyllableId)
```

- 稳定排序：按派生 `Ord` 全序——先按变体声明顺序，再按字段依次比较（键、键对、音节 id 按数值，字符串按字节序，`Vec` 按字典序，其中 `Vec` 字段本身升序存放）。无键对 / 音节 id 的全局错误同样落在这条全序里，完全相同的诊断去重。因此同一定义无论书写顺序如何，诊断序列逐项相同。
- 编译失败的定义不能构造任何 `DoublePinyinScheme`；不存在「部分可用」的方案。

## 7. 不顺带改的接口

`edges_at -> Vec<Edge>` 的返回类型不在本设计中改动。若 §11 的基准显示该分配成为瓶颈，改造留给引擎分期 5 的性能收口，另立修订。

## 8. 方案切换

`Engine` 只有一个方案切换入口：

```rust
impl Engine {
    pub fn set_scheme(&mut self, scheme: InputScheme) -> Frame;
}
```

语义：
- 「行为相同」按 `InputScheme::same_behavior`：同为全拼，或同为双拼且编译表行为相同（§2：指纹相同且完整行为表相等）。指纹相同而表不同在此被发现并判为行为不同，按正常切换处理。
- 行为相同时为真正的 no-op：保留当前 `config.scheme` 句柄与全部状态（未提交 composition、lattice、候选、`last_commit`、学习数据等），不安装调用方传入的句柄，丢弃它；不产生任何状态变化，返回当前帧（与 `frame()` 相同）。因此 Builtin 与行为相同的 Custom 互换时，`config.scheme` 的身份仍是切换前的身份；句柄从不被自动改写或合并（Custom 不被改写为 Builtin，反之亦然）。
- 行为不同时：
  1. 安装新句柄到 `config.scheme`。
  2. 清除整个未提交 composition：已点选但未上屏的 segments、剩余键、`truncated` 与选中状态；以及由它派生的状态：lattice（含其中按键偏移上的 DAG 路径与各节点束）、preedit、候选。另外清除所有依赖按键解释的当前及未来缓存；当前代码中这类缓存只有 lattice，`SpanCache` 等分期 5 才引入的缓存实现时逐项审计是否纳入本条。
  3. 保留：已上屏上下文 `last_commit`（其音节为 canonical id，与方案无关）、base 词典与语言模型、learner 及其学习数据、用户词视图与 epoch、`dirty` 与 `reset_pending`。
  4. 以保留的首词上下文重建空 lattice，返回空合成帧：`preedit` 与 `candidates` 为空，`commit` 为 `None`，`persist_hint` 与 `persist_hint()` 同值。
- 不自动上屏、不把旧按键按新方案重新解释、不调用 `Learner::on_commit`、不推进 tick。
- 实现不得直接调用 `reset()`：`reset()` 会清 `last_commit` 并可能置 `reset_pending`，语义是切换输入上下文而不是切换方案。切换走针对性失效：复用 `Escape` 的「清空 composition、不清 `last_commit`」路径，再加上方案安装与上述缓存失效。
- 未来 lingxi-ffi 与宿主的方案切换复用本语义，不另定义。

## 9. 兼容与协议

### 9.1 eval TSV

现有公开 3 / 4 列 eval TSV（`sentence`、`quanpin`、`xiaohe`、可选 `offsets`）原字节不变，定位为 quanpin / xiaohe 的兼容投影：不追加动态列、不加 header。其余方案的按键从 readings JSON 取得（§9.2）。不触碰词典 TSV、learner TSV 与 `.lx`。

### 9.2 readings JSON v2

```json
{
  "schema_version": 2,
  "rows": [
    {
      "data_row": 1,
      "sentence": "…",
      "source": "manual",
      "syllables": ["…"],
      "tags": [],
      "canonical_keys": { "quanpin": "…", "xiaohe": "…", "ziranma": "…", "microsoft": "…", "sogou": "…" }
    }
  ]
}
```

- `canonical_keys` 是「方案协议键 → 规范按键」的 map。v2 不含方案定义、编译表或其字节；文件里只有协议键。
- reader 同时接受 v1 与 v2，读入后归一为同一内部结构：v1 的 `canonical_quanpin` / `canonical_xiaohe` 映射为 `canonical_keys.quanpin` / `.xiaohe`；任何版本都校验 `syllables` 重编码与所给按键一致，不一致即报错。
- Custom 协议键的解析：库级 reader 由调用方显式传入一个**操作级 resolver**——本次读取操作内的 `fingerprint -> Option<Arc<CompiledDoublePinyinTable>>`，不是全局 registry，也不跨操作保存。reader 解析协议键得到 `SchemeFingerprint`，向 resolver 取表；未传 resolver、resolver 返回 `None`、或返回表的 `fingerprint()` 与协议键不符，都拒绝该文件。构造 resolver 的调用方若同时持有两张指纹相同而 `same_behavior` 为假的表，即发现碰撞，必须拒绝本次解析而不是任选其一。
- 不是五个公开名也不是合法 Custom 协议键（含未知指纹版本）的键：拒绝。
- 当前 `lingxi-cli` 只解析五个内置名，不传 resolver，因此含 Custom 键的文件在 CLI 中一律被拒绝；本设计不新增 `--scheme-file`、方案配置文件格式、FFI 或宿主持久化。
- 现有 v1 readings 可由 `syllables` 为新内置方案重编码出按键；遇到该方案 unsupported 的音节按 §9.6 拒绝。writer 默认写 v2，Custom 键只为调用方传入的句柄写出；显式选择 legacy 时写 v1，且只在所含方案为 quanpin 与 xiaohe 时允许。现有已提交的 v1 文件不改写。

### 9.3 generation JSON v2

`lx-build keys` 的生成记录同样升到 v2：行内 `canonical_keys` 与 `typed_keys` 都是方案协议键 map，取代 `canonical_quanpin`、`canonical_xiaohe`、`typed_quanpin`、`typed_xiaohe`；`neighbor_scheme` 写协议键。reader 兼容 v1 / v2 并归一，Custom 键的解析与拒绝规则同 §9.2（操作级 resolver）；writer 默认 v2，显式保留 legacy v1 输出（仅 quanpin / xiaohe）。

### 9.4 协议键

- 公开名固定：`quanpin`、`xiaohe`、`ziranma`、`microsoft`、`sogou`；不另设别名进入协议。
- Custom 协议键为版本化指纹：`custom-fp1-<32 位小写十六进制>`，`fp1` 即 `FingerprintVersion::Fp1`（§5.3）。指纹版本升级时前缀随之改变；未知前缀拒绝。显示名不进协议键。

### 9.5 单一注册元数据

`lingxi-pinyin` 提供一张静态元数据表（协议名、显示名、`BuiltinDoublePinyin` 或全拼标记），是 `quanpin` 与四个内置方案名称的唯一来源。`lingxi-cli`（`--scheme`、报告）、`lx-build`（`keys`、`--neighbor-scheme`）、教学与 eval 报告都从这张表取名称与枚举，不各自硬编码字符串。它是只读常量，不是运行时 registry，不能注册新方案，不包含 Custom。

### 9.6 反向编码遇到 unsupported 音节

任何工具或 reader（readings / generation 的 writer 与重编码校验、`lx-build keys`、eval 与 bench 的按键生成、教学与报告）在**选定方案**下把 canonical 音节反向编码为按键时，若某音节被该方案声明为 unsupported（含小鹤的 canonical `lo`），必须以结构化错误拒绝该行或该操作。错误至少携带：方案协议键（`protocol_key()`，Custom 为指纹键）、行定位（readings / generation 用 `data_row`，TSV 等行式输入用 1 起的行号）、音节 id（可附音节文本）。禁止静默跳过该行或该音节、禁止回退到全拼或其他方案、禁止输出无法经该方案往返解码的键串。

## 10. 许可与来源

- 四张内置表各自记录 provenance：来自许可清晰的官方公开资料，或由 Lingxi 依据公开的方案键位事实独立整理。
- 遵循仓库现有 `assets/licenses/<来源>/SOURCE.md`（上游有许可文件时另附 `LICENSE`）的目录惯例；每个 `BuiltinDoublePinyin` 枚举值都能映射到一个来源说明文件，文件至少写明来源、取得日期、许可依据或事实整理依据。
- 门禁机器可检查：遍历全部 `BuiltinDoublePinyin` 枚举值，任一缺少对应来源说明文件或缺上述字段即失败。具体文件命名、检查实现与 CI 命令留给计划。
- 绝不复制 librime、squirrel、rime-ice、qingjian 的代码、schema、fixtures 或注释；不以这些项目的方案文件作为表的来源或比对固定件。
- 任一方案的来源证据不足，该方案不得合入。
- GPL 来源的内容不得进入测试、样例、注释或报告。

## 11. 验收

1. 四个内置方案与一个合成 Custom 方案各自：676 个键对穷举、26 个单键穷举，解码结果确定且与定义一致；单键穷举逐键断言：有声母映射或字面字母是 canonical 音节前缀的键得到 §5.1 规定的区间，其余键无单键项、`edges_at` 不产生单键 edge；所有 supported 音节 `encode → decode` 往返；unsupported 音节编码为 `None` 且不被任何键对解码；单键表与 §5.1 生成规则一致；非 a–z 键、越界偏移与 `offsets` 边界返回空边、不 panic。小鹤的 `CompileReport` 含 §5.4 列出的六条 override 与 unsupported `lo`。
2. 编译器不变量：定义书写顺序打乱后行为表与指纹不变；改动任一行为字段指纹改变；§6 每种 `CompileError` 至少一例，且多错误时一次全部报出、顺序确定（含全局错误）；内置常量表与重编译结果逐字段相同。
3. 合成 Custom 方案（测试内构造、非任何现实方案）走完整引擎流水线，证明下游没有按方案分支；行为与某内置方案相同的 Custom 句柄 `id()` 仍为 Custom、`canonical_name()` 为 `None`。
4. 跨方案一致性：同一 canonical 音节序列在关闭模糊音与纠错时，经各方案的规范按键输入，得到相同的 canonical 音节路径、相同的词典 arcs（词与音节区间；按键偏移因方案而异）、相同的关键 / 首选候选文本。scorer 中除方案相关的 `SpellingStats` / 拼写惩罚与显式纠错项外各项相同。不同方案可因拼写统计得到不同总分，验收不要求总评分逐字相同。全拼固定件只选切分无歧义（或以撇号消歧）的序列。
5. 切换语义（§8）：行为相同（含 Builtin 与行为相同的 Custom 互换）时全部状态不变、`config.scheme` 仍是切换前的句柄与身份（`id()` 不变）、返回帧与 `frame()` 相同；行为不同时整个未提交 composition 清空、`last_commit` 与学习数据保留、无上屏、无 `on_commit`、tick 不变，切换后首个上屏的首词上下文与切换前一致；指纹相同而表不同的两张测试表（测试内直接构造）按行为不同处理。
6. 协议：v1 readings / generation 读入与 v2 归一结果一致；v2 写出再读回一致；legacy v1 写出与现有文件格式相同；现有 eval TSV 与已提交 v1 文件原字节不变；Custom 键在无 resolver、resolver 无表或指纹不符时拒绝；未知协议键与未知指纹版本拒绝；在选定方案下反向编码含 unsupported 音节（含小鹤 `lo`）的行按 §9.6 以携带方案协议键、行定位与音节 id 的结构化错误拒绝，无静默跳过、无全拼回退、无不可往返键串。
7. 性能：沿用主规范 §4 的既有测量口径（`lingxi-cli bench` 与 `eval` 计时，Apple Silicon Mac，Release）与现有 hand-200 / heldout eval 流程；四个内置方案与全拼下引擎单键 p99 ≤ 5 ms。每次报告记录硬件、构建模式、样本量与 cold / warm 条件。`decode_pair` / `decode_single` / `encode` O(1)、无分配、无锁；`size_of::<CompiledDoublePinyinTable>() <= 4096`。五方案完整的 eval 与 bench 矩阵是 release / spec 验收项，不规定每次 CI 都全跑。
8. 约束：无新增热路径依赖，无新增 unsafe；workspace `cargo fmt --all --check`、`cargo clippy --all-targets --all-features -- -D warnings`、`cargo test --workspace` 通过；覆盖率 ≥ 80%；§10 的来源门禁通过。
9. Cargo 验证遵守宿主 4 GiB 可用内存门槛与串行排他锁，每条 Cargo 命令前重新检查。

## 12. 非目标

宿主配置文件与设置 UI；FFI 布局；方案的持久化；Custom 方案的文件格式、`--scheme-file` 与预编译表的存储 / 交换格式；方案显示元数据进入句柄；动态卸载方案；自动导入 Rime schema；非 a–z 键域；三键及以上编码；新增音节；按方案定制模糊音；EdgeBuf 重构。

## 13. 被拒方案

- 全局 `RwLock` registry：热路径要加读锁、引入全局可变状态，并让方案身份依赖注册顺序；与「无锁、无全局查找」冲突。
- 全局指纹表（构造第二张指纹相同而表不同的 Custom 时报碰撞）：需要全局可变状态；碰撞只在同时持有两张表的边界有意义，那里已能判定（§2）。
- `Engine` 独占 `Box<Scheme>`：方案无法在配置、工具与评测之间共享同一张表，克隆即深拷贝，且 `EngineConfig` 与引擎实例耦合。
- 显式 registry / arena（以句柄 id 索引）：需要额外的生命周期管理与失效规则，句柄脱离 arena 即悬空，换来的只是一次间接寻址。
- 以规范字节作为预编译表的公开传输格式（`from_canonical_bytes`、JSON 内嵌表字节）：等于提前定义宿主 / FFI 侧的交换格式，超出本设计范围。

主线采用直接不可变句柄：内置为 `&'static` 常量，自定义为 `Arc` 共享的编译表；身份由 `DoublePinyinSchemeId` 给出，行为由编译表全表决定。
