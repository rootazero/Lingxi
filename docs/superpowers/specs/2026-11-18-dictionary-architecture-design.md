# 词库统一资源契约与多层运行时架构设计

日期：2026-11-18
状态：待用户审批；审批前不实施产品代码
适用工作树：`dictionary-architecture`

## 1. 决策摘要

本设计采用“注册表驱动的统一资源契约 + 多层运行时词库”方案，目标是把词库从源数据、构建产物、独立分发、平台安装到 Rust 引擎加载连接成一条可验证的闭环。

已确认的范围：

- `core/dictionaries.toml` 继续作为词库元数据的结构化事实源。
- `.lx`、mmap、现有 LM 分离和 Rust 查词内核继续复用，不改成运行时解析 YAML/TSV。
- 运行时 catalog 统一管理一个 base、多个官方 domain/extension 和用户安装扩展。
- `category.lx` 本轮继续是 artifact-only：用于构建、层级审计、质量对比，不进入运行时 catalog，不改变产品的词库选择语义。
- 平台宿主不再把“一个 base 路径 + 一个 domain 路径”当作完整资源协议；新版本 FFI 接收真实分发根及 sidecar 路径集合，Rust adapter 生成带有每项 payload 绝对路径的快照。
- 官方/旧安装的 SHA-256 在宿主安装或一次性迁移期间校验，并保存校验收据；Rust 只校验收据绑定的文件身份与长度元数据，不在键盘热路径重哈希大 payload。现有安装无收据时，宿主先验证并补收据；完成前保留旧文件路径读取回退，不因缺收据停用 L1。
- 人工修订层不属于本设计；其数据治理和审计价值可参考 rime-ice，但需另立设计后再实施。

## 2. 背景与问题

### 2.1 当前已具备的能力

Lingxi 已经具备较好的内核基础：

- `core/crates/dict` 有受限 manifest、`.lx` payload、目录发现、staging、原子 rename、启用状态和不可变 `LexiconSnapshot`。
- `core/crates/engine/src/base.rs` 的 `Base::open_snapshot` 能验证单一 base，并通过 `Base::open_with_domains` 合并多份 domain。
- `.lx` 可 mmap 打开；base 可携带 LM，domain 产物不加载 LM，并检查 LM 与 base 的 word count 一致。
- `core/tools/corpus/corpus/policy.py`、`check-nesting` 和构建 smoke test 已覆盖许可、NOTICE、体积、来源、层级闭包和查询可用性。
- 运行时资源安装已经具备隔离目录和失败不污染当前版本的基础。

### 2.2 需要修复的断点

1. registry、Makefile 和 policy checker 重复维护名称、来源、许可、体积和构建接线；policy 还通过解析 Makefile 文本来判断契约。
2. `LexiconCatalog`/`Engine::reload_catalog` 已存在，但 iOS host 仍以 `dictionaryPath` 和单个 `domainPath` 表达资源，catalog 的多扩展语义没有贯通平台边界。
3. `LexiconKind::Domain` 可以多份加载，但 manifest 没有明确的运行时层级/排序合同；用户词库类型也没有进入同一条 Base 快照采纳路径。
4. manifest 的 `sha256` 当前只是声明字段，`ImportReceipt.sha256_verified` 永远为 `false`；payload reload 仍主要依赖长度与 mtime。
5. rime-ice 的可审阅人工修订、纠错、归一化和权重调整在 Lingxi 数据管线中没有独立、可追溯的输入层。
6. `category` 的构建层级和运行时加载层级容易被混淆；本设计明确保留 artifact-only，避免无意扩大产品分发范围。

## 3. 目标与非目标

### 3.1 目标

- 让 registry 生成构建和发布所需的结构化契约，减少手工同步点。
- 在不牺牲 `.lx` 性能和离线能力的前提下，支持 base + 多份 domain + 用户扩展的确定性组合。
- 让平台资源目录、catalog snapshot、engine reload 和 FFI 传参使用同一套语义。
- 对官方和用户安装资源执行明确的完整性、格式和来源校验。用户扁平 `.lx` 导入由宿主生成本地来源记录和校验收据；不要求其拥有 release manifest。
- 让层级顺序、重复词处理和资源 provenance 可测试、可审计。
- 保留现有基本词库、综合词库、领域词库的许可边界和构建门禁。

### 3.2 非目标

- 本轮不让 `category.lx` 进入运行时。
- 本轮不把运行时词库改成 YAML/TSV 解析，也不复制 rime-ice/rime-wanxiang 的数据。
- 本轮不改变拼音编码、候选排序算法、LM 格式、学习层存储或键盘交互。
- 本轮不允许 Rust core 联网；下载、发布发现和平台文件生命周期仍由 platform-only/宿主负责。
- 本轮不引入签名体系、远程授权或复杂账号系统；SHA-256 只承担内容完整性与版本一致性校验。
- 本轮不把英文、emoji、辅助码等不同查询协议强行伪装成中文 `.lx` 词库。

## 4. 设计原则与不变量

1. **L1 独立**：已安装并校验的活动 base 在离线、更新源不可用或非关键扩展损坏时仍可工作。全新安装未下载资源前不启用输入法，沿用 2026-11-13 已批准行为。
2. **保留已发货分发协议**：release-level `manifest.json`、`dict/` 分类目录、`active.json` 与 staging 是平台资源协议；Rust 通过适配层读取，不迁移用户目录、不创建 symlink 投影。
3. **安装先验证，启用后快照**：平台安装或迁移时校验长度、SHA-256、格式和条目数，并持久化校验收据；Rust 读取时复核收据绑定的文件身份与长度，发现不匹配时交由宿主受控重验，不在键盘热路径无条件重哈希大 payload。
4. **活动 base 有唯一选择来源**：活动 release 的 base 优先；旧 bundle 回退资源迁移后作为无活动 release 时的离线兼容回退；用户导入 base 仅在前两者不可用且用户显式选择时参与快照。一个快照最多一个 base。
5. **扩展独立失败**：无效 base 使候选快照失败；单个非关键扩展无效时排除该扩展并报告，继续加载 base 和其余有效扩展。当前 release 的 `dependencies` 只保留许可链语义，不承担运行时强制依赖。
6. **扩展组合确定性**：扩展按稳定 ID 排序以获得可复现加载；不设置 priority。重复词保留当前 `.lx` 合并语义：最高一元 logp 胜出，同 logp 时由经测试的稳定键决胜。
7. **扩展不携带主 LM**：domain/user extension 只贡献可查询词条和一元权重；只有 base 负责主 LM。
8. **来源可追溯**：官方资源保留 release ID、source revision、license、attribution 和 SHA-256；`dependencies` 继续表达现有许可链，不挪作运行时依赖字段。运行时不引入 manifest 当前无法表达的强制资源依赖。
9. **构建层与运行时层分离**：`vocab_baseline`、`FLAG_BASIC`、`FLAG_CATEGORY` 等构建语义不自动变成 App 运行时选项；`category.lx` 是 artifact-only。

## 5. 目标架构

```text
core/dictionaries.toml --构建/许可字段--> Makefile + policy checker
             |
             +--basic/seed 保留构建与旧安装迁移用途，不进入新 App 包

已实现的 dict/ 资源目录 + release-level manifest + active.json
             |
             +--> platform 安装/校验/活动选择（唯一写入者）
             +--> Rust distribution-layout adapter
                       -> 带明确 payload 路径的 LexiconSnapshot
                                                    |
                                                    v
                                  Engine reload: base + 有效 domain/user extensions + LM
```

### 5.0 现有布局与运行时映射

本设计采用选项 A：保留 2026-11-13 已发货的目录和 release-level 清单，在 Rust `dict` catalog 中新增只读的 distribution-layout adapter。不得把真实 `dict/` 根直接交给只认识 `<root>/<id>/manifest.json` 的旧平面 catalog；不得通过迁移整棵用户目录或 symlink 伪造 Rust 旧布局。

| 已发货/本地来源 | Rust 运行时映射 | 选择与边界 |
| --- | --- | --- |
| `dict/base/official/<rid>/` 中 active release 的 `kind=base` 资源 | 唯一 `LexiconKind::Base` | 由 `active.json.active` 对应 release manifest 决定 |
| `dict/extensions/official/<rid>/` 中有效 `.lx` | `LexiconKind::Domain` | 通过 manifest 资源条目映射；多个 extension 可同时加载 |
| `dict/base/imported/<name>.lx` / `dict/extensions/imported/<name>.lx` | 可选 `Base` / `User` | 保留 macOS 扁平文件布局；导入器写独立本地来源记录，base 仅在无官方/旧回退且用户显式选择时生效 |
| iOS/macOS 旧 bundle 的实际 base/domain 文件 | 迁移后 `dict/.../imported/legacy-<id>.lx` | 覆盖各平台真实回退源，不假设都叫 `seed.lx`；迁移前保留旧路径兼容读取 |
| `english`、`emoji`、`emoji_search`、`levels`、`auxiliary`、`metadata`、`license` | 各自现有 sidecar/分发消费者 | 仍在 release manifest 资源集合中；不伪装成中文 `.lx` extension |
| `category.lx` | 无运行时映射 | 仅构建、层级审计、质量对比 |

adapter 读取 release manifest 的资源条目并解析受控相对路径；不要求每个资源目录新增 `manifest.json`，不违反 `distribution/release.py` 对资源文件名的校验。macOS 导入器当前保存的扁平 `.lx` 文件没有 manifest；新导入流程须写平台本地来源记录（origin、kind、用户给定名称、license/attribution 声明或 unknown、entry_count、SHA-256、文件身份），并原子提交文件与记录。旧导入项缺记录时由宿主一次性扫描校验并补齐；失败时保留其旧读取行为。adapter 为每项生成稳定且无碰撞的 `LexiconId`，并在快照条目中保存受控 payload 路径；具体编码由实现计划确定，不要求与 release 目录名相同。

### 5.1 Registry 与发布契约

`core/dictionaries.toml` 继续作为 Lingxi 构建词库来源、许可、NOTICE、delivery、build target、size limit 等字段的事实源；本轮只让 policy/build 消费者从结构化解析结果读取字段并删除查明重复的 Makefile 元数据。`basic` 的 `build_target=seed` 保留为构建质量门禁与旧安装迁移来源，但 `delivery="bundled"` 必须改为准确表达“非新包分发、仅迁移兼容”的语义。**不**新增 `runtime_role`、`priority` 或另一套资源 schema，也不声称 registry 完全生成发布 manifest：发布资源 kind、`default_resource_ids`、`capabilities`、`dependencies`、`byte_length` 和 `sha256` 仍由既有 distribution schema/release tooling 管理。

发布清单继续是唯一 runtime distribution manifest，升级时保留既有字段语义：`kind` 扩展而非新增同义 `runtime_role`；`dependencies` 保持许可依赖链含义；如确需表达引擎兼容约束，优先使用既有 `capabilities`，不得把许可依赖重命名为 `requires`。资源清单字段只扩展必要且向后兼容的 release-level schema。policy checker 仍负责校验 registry 与发布资源/产物之间有明确映射。

### 5.2 Manifest、安装目录与 Rust adapter

不新增 resource-level manifest，也不需要 schema v2：当前 release v1 已包含 adapter 所需的 `kind`、`filename`、`byte_length`、`sha256`、`dependencies` 和 license。除非实施发现确切缺少且无法从现有字段推导的语义，不改 release schema。`DictionaryInstallation` 当前只验证文件类型、长度和 SHA-256；格式与 entry_count 校验属于本设计新增能力，须由宿主调用可复用的 `.lx` validator 后再安装/迁移。

Rust adapter 对 release manifest 的输入使用专门边界：解析当前 release schema 版本和资源条目，映射活动组合到扩展后的 `LexiconSnapshot`；不能把 platform distribution schema 偷换成 Rust v1 `LexiconManifest`。Rust `manifest.rs` v1 平面导入协议仍由旧 API/测试覆盖。`LexiconSnapshot` 条目必须显式携带经边界验证的 payload 路径/资源根；`Base::open_snapshot` 按快照路径打开资源，不再假设 payload 一定在 `root/<id>/<file>`。路径必须限制在允许的 dict/import roots 内并拒绝 symlink escape。

SHA-256 的权威验证在 Swift/platform 安装或导入阶段完成，并保存校验收据，至少绑定 resource ID、release ID（如有）、相对路径、byte length、SHA-256 及可用文件身份。Rust adapter 打开 payload 前核对收据与文件长度/身份，不在键盘热路径读完整 payload。新安装在原子安装提交时写收据；升级后已有资源无收据时，由宿主在切换到 catalog FFI 前逐项校验并补写，校验完成前继续走旧文件路径兼容入口。mtime 变化本身不触发键盘内重哈希；身份/长度不匹配则由宿主受控重验。该边界依赖 App Group 目录权限和原子安装防止非宿主写入；不声称抵御同长度、同身份的恶意原地篡改。用户导入也走宿主验证流程。键盘扩展不得每次扫描无条件哈希最大 60 MiB base。

### 5.3 状态权威与 catalog snapshot

每个持久化状态文件只有一个写入者：

- Swift/platform `DictionaryInstallation` 唯一写 `active.json`，负责活动 release、上一版和 rollback blocked IDs。
- 平台用户选择 store 是新增的单一权威，用于显式选择导入 base 和启用 imported extensions；`active.json` 只选择官方 release，不选择 imported base。官方 release base 优先级最高，因此用户选择只在没有 active official base 时生效。
- `HostConfig.defaultBase` 和旧 `state.json.activeBaseID` 不作为第二权威：迁移时导入现有用户选择至新 store；无法迁移时按官方 > 旧 bundle 回退 > 显式用户选择规则兼容。
- Rust adapter 只读平台状态，派生将要加载的资源集并构造不可变 snapshot；Rust 不管理下载、release 回滚或平台选择。
- Rust 既有平面 `LexiconCatalog` 的 `.enabled` 和 `.trash` 仅服务旧平面协议；distribution adapter 不读写它们。资源隔离/blocked 由 platform installer 管理，Rust 返回可定位的失效 resource ID 与错误。

活动 release 选择其兼容默认 sidecar；每个需要提供给 Rust host 的 sidecar 路径由宿主按 resource ID 显式解析并传入，不再通过 base 同级文件名猜测 auxiliary 路径或用 `first(where:)` 丢弃同 kind 项。

### 5.4 Engine 与扩展层

`Base::open_snapshot` 从不可变 snapshot 创建 Base：恰好一个所选 `Base`，加上所有有效且启用的 `Domain` 与格式兼容的 `User` extension；这是对现状的扩展，当前实现只加载 Domain，User 与 CodeTable 均被忽略。`CodeTable` 留给辅助码专用消费者。扩展集合在内部统一表达，避免一个 `domain` 槽位静默丢弃多份官方 extension；现有单 domain API 可保留为兼容包装。

合并顺序稳定但不承担 priority 权重语义。构建器当前按 key、logp 降序等排序并保留首条，因此重复同键同词默认由最高 logp 决定；同分决胜须通过测试定义，并更正文档中与实现不符的 `Dictionary::merge` 顺序注释。不得通过来源优先级悄悄改候选权重或 `.lx` 格式。

`Engine::reload_snapshot` 先构造新 Base，成功后再替换；失败时旧引擎和旧 snapshot 保持可用。错误 extension 可从候选集合剔除并报告，再尝试由 base 和剩余有效 extensions 构造；base 无效时拒绝新组合。reload 不触发网络。

### 5.5 平台与 FFI

FFI 兼容按版本保留既有 v1-v5 offsets/default decoding；旧 `lx_host_create` / `lx_host_create_with_domain` 始终保留原文件路径语义。新增 versioned creation/reload 入口接收 distribution root 与显式 sidecar resource ID/path 列表，不改变旧 config struct。`lx_host_dictionary_info.dict_path` 在新旧模式都返回活动 base payload 文件路径，不返回 catalog root，保持 `IOSStatistics`/设置等消费者的既有文件语义。该设计明确 supersede 2026-10-30 spec 对新增 catalog API 的禁止条款，但保留 `dict_path` 文件语义、原子 reload 和失败不变规则。

宿主负责使用 DictionaryInstallation 选择/验证资源，并向新 FFI 入口提供真实 `dict/` root；Rust adapter 读取 release-level manifest 和平台选择状态的只读视图。Apple 现有 `lx_host_reload_catalog` 无调用方，不能视为已接通；接线需覆盖 `AppGroupStore`、`IOSRustEngine`、键盘与设置状态、macOS host、fixtures 和 simulator provisioning。English/emoji/levels/auxiliary sidecar 均由宿主按 manifest resource ID 定位；新入口支持显式多值 path，不从 base 同级猜 auxiliary，也不使用 `first(where:)` 静默丢弃同 kind 项。

新版本创建/刷新入口接收 distribution root、平台 selection state 和显式 sidecar path 列表；`.lx` extension 可多项，English/emoji/levels/auxiliary 等 sidecars 按稳定 resource ID 显式传递。不得扩展旧 `LxHostConfig` 原地布局。`lx_host_dictionary_info.dict_path` 在新旧模式都继续返回当前活动 base 的 payload 文件路径，绝不返回 catalog 目录；其既有 Swift/统计消费者保持文件路径语义。新入口 reload 失败时旧引擎、frame 与 source path 不变。I/O 和下载仍由宿主执行，键盘热路径只读本地已校验资源。

既有契约关系：本设计在词库 runtime catalog/FFI 资源解析上 supersede `/docs/superpowers/specs/2026-10-30-ffi-catalog-refresh-design.md` 的禁止新增 catalog API 条款；保留其旧 `dict_path` 文件语义、原子 reload 和失败不变规则。与 `/docs/superpowers/specs/2026-10-21-lexicon-runtime-contract.md` 的平面 v1 manifest 同时兼容但不把它冒充为已发货 release schema。`/docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md` 是磁盘布局、release manifest、安装事务和更新/回退的权威；`/docs/superpowers/specs/2026-11-11-ios-parity-resource-contract.md` 的平台一致性约束继续有效。

## 6. 资源生命周期

```text
官方发布或用户导入
    -> staging/<attempt>
    -> release schema / 文件长度 / SHA-256 / 格式 / entry_count / 许可依赖校验
    -> platform 校验收据
    -> 安装到已发货 dict 分类目录并写 release manifest
    -> platform 原子更新 active.json / 用户选择状态
    -> Rust adapter 从 dict/ 派生 LexiconSnapshot
    -> 安全边界 Engine reload；失败保留旧引擎
```

旧 bundle 回退资源迁移是一次性流程：枚举平台历史实现实际支持的全部 base/domain 源，而非只查 `seed.lx`。iOS 覆盖 `Dictionaries/base.lx`、`Dictionaries/domain.lx`、`lingxi_dictionary.lx`；macOS 覆盖旧 `dict/base.lx`、`dict/domain.lx` 及 `HostConfig.bundledBase` 指向的 seed。逐项校验格式、entry_count、SHA，写入扁平 imported `.lx` 文件及来源记录/收据，再以 staging + 原子 rename 提交。迁移前保留旧路径兼容读取，失败不删 bundle 源；新安装包不附带这些回退 payload。迁移后采用活动官方 > 迁移 legacy > 显式用户导入的唯一 base 规则。

更新官方 base/extensions 时先验证 release 的完整资源集合，再切换 `active.json`。更新不改用户的 extension 勾选；未被新 release 提供的用户资源继续保留。extension 单项坏掉时平台报告并排除该项，不阻止 base 与其他有效 extension 生效。

## 7. 错误处理与兼容策略

- 无活动 base：新安装首次成功安装官方资源前不启用键盘；旧安装先尝试迁移回退资源，迁移或刷新失败时保留旧路径/旧引擎。
- 同一候选快照多于一个被选中的 base：拒绝该选择并报告 ID；按活动官方、迁移 legacy、显式用户导入的顺序选唯一 base。
- manifest、校验收据、格式、entry_count 或 LM word count 不匹配：拒绝相关 resource/release，保留当前活动 release 和引擎。单个 extension 损坏则屏蔽该项，继续加载 base 和其他有效 extension。
- 当前 release schema 不支持或 resource format 不兼容：不删除旧资源，提示升级 App/词库工具。
- 旧安装无收据时由宿主一次性校验并补写；在完成前继续使用兼容文件路径入口。用户导入资源缺来源记录时采用同样迁移流程。
- catalog reload 期间输入仍使用旧 base；新 Base 构造成功后再替换，避免半初始化状态。
- 旧单路径 FFI 始终保持文件路径语义；新分发布局只经显式版本化入口读取，`dict_path` 不得变成目录。

## 8. 测试与验收

### 8.1 Registry/build/policy

- 结构化读取 `core/dictionaries.toml` 的成功/拒绝用例：重复 ID、未知 delivery、缺 license/NOTICE、非法 size/build target、artifact/runtime 映射冲突。
- policy 从注册表结构读取现有字段，Makefile 不再重复保存同一业务元数据；`make check-policy` 的十项门禁仍通过。
- basic/category/comprehensive 嵌套、domain 子集、category artifact-only 和 base/base-wx 许可语料隔离继续通过。
- 不在本设计实现人工修订 patch；相关可审计纠错输入另立独立设计。

### 8.2 Manifest/catalog/engine

- release manifest 当前 schema 版本的解析、未知版本处理、所有已定义 `kind`（包括 english/emoji/levels/auxiliary/license）、许可 `dependencies` 和能力验证。
- 已发货目录布局映射：官方、多份 extension、用户导入、auxiliary tables、staging、active/previous；资源文件不得被要求命名为 `manifest.json`。
- 活动 release base 优先、各平台旧 base/domain 回退资源迁移次之、用户导入 base 仅显式选择时参与；不得出现两个同时活动的 base。
- 校验收据绑定 resource/release ID、相对路径、长度、SHA-256 和可用文件身份；新安装提交时写收据，旧安装缺收据时宿主一次性重验并补齐，完成前保持旧文件路径兼容；身份/长度变化由宿主受控重验，键盘路径不全量哈希。
- 多个 `.lx` extension 稳定加载；非 `.lx` sidecars 通过显式 resource ID/path 多值传递，auxiliary 不再从 base 同级推导；重复词由最高一元 logp 胜出，同 logp 决胜行为有明确断言，不测试 source priority。
- 单个坏 extension 被排除但 base 和其余 extension 正常；坏 base 时旧 snapshot 保持可用。
- `Engine::reload_snapshot` 成功原子切换、失败保持旧实例。

### 8.3 Platform/FFI

- FFI 新入口版本化；既有 `LxHostConfig` v1-v5 布局和 legacy `dict_path` 文件语义不变；`lx_host_dictionary_info.dict_path` 保持活动源路径含义。
- iOS/macOS host 通过真实 `dict/` distribution layout 接入；覆盖多个官方 extension，不依赖 `url(kind:)` 只取首项或文件名猜 sidecar。
- App Group 目录不存在、staging 未完成、manifest 损坏、校验收据失效时，宿主不采纳部分资源且保留旧引擎。
- 新安装无 bundle seed 且首次下载前未启用；升级旧 App 时枚举并迁移各平台实际存在的 base/domain 回退源，迁移中断可恢复且源不被删。
- 宿主安装/启用后，键盘在安全边界 reload；键盘扩展不下载、不联网；English/emoji/auxiliary sidecar 行为不回归。
- 更新 `copy-simulator-dictionaries.py` 和 fixtures，使模拟器 provisioning 符合 `active.json` + release manifest 协议。

### 8.4 验证命令

实现阶段至少运行：

- `cd apple/ios && swift test`
- 受规则约束的 Rust package-local tests，使用项目规定的 guarded cargo 脚本
- 相关 `make check-policy`、`make check-nesting`、构建/查询 smoke tests
- `bun run check` 仅在改动涉及仓库级 TypeScript/应用代码时运行；纯 Rust/Swift 变更不以它替代包级验证
- iOS simulator Release build，以及资源 provisioning 后的键盘启动/reload 验证

未经实际测量，不宣称性能 P95；至少记录 catalog reload、SHA-256 校验、Base open 和首次候选可见的分位数，确认 AI/网络不进入输入热路径。

## 9. 实施边界与迁移顺序

审批后通过 writing-plans skill 生成逐文件实施计划，再按以下逻辑顺序实施：

1. 固化当前 release schema、目录树、active/default/user-selection 的读写权威与各平台旧回退资源迁移优先级，补现状兼容测试。
2. 将 `core/dictionaries.toml` 现有 policy 字段改由结构化读取；删除查明无消费者的重复声明，并把 `basic.delivery` 调整为非新包分发的迁移兼容语义。
3. 保持当前 release manifest schema 与字段语义，必要时只做向后兼容的最小字段扩展；同步 Swift validator/installer、release tooling 和 fixtures。
4. 添加只读 distribution-layout adapter，映射资源目录到稳定 LexiconId 和带显式 payload 路径的 snapshot；实现校验收据的创建、持久化、失效检测和受控重新验证。
5. 扩展 Base/Engine 对多 domain/user extension 的加载，并定义与现有 `.lx` logp 去重规则相符的重复词行为。
6. 加 FFI 新版本入口，保留 v1-v5/legacy file path；连接 iOS、macOS host、Settings、AppGroupStore、dictionary info 和 simulator tooling。
7. 实现各平台旧 bundle base/domain 回退资源的一次性原子迁移，新包不携带 seed；验证新装、升级、离线、更新失败、回退和迁移中断。
8. 清理确认不再使用的旧单 domain 接线/死代码；人工修订体系另开设计。
9. 完成治理、Rust、Swift、distribution、simulator 构建与运行验证，记录未覆盖平台和性能数据。

## 10. 明确未做与待审批事项

本设计尚未实施：

- 没有修改 Rust、Swift、distribution schema/tooling、生成产物或发布仓库。
- 预期会修改 `core/dictionaries.toml` 的 `basic.delivery`，将 seed 明确为构建/迁移兼容资产；没有改变 basic/category/comprehensive 的词表层级或许可语料。
- 没有把 `category.lx` 变成运行时资源；它仍是 build/audit/quality artifact。
- 没有在本设计实现人工修订/纠错 patch 系统；rime-ice 的可审阅维护流程只作为后续独立设计方向。
- 没有将优先级作为词条权重；重复项按 `.lx` 一元 logp 语义处理，稳定次序只为可复现性。
- 没有决定校验收据的具体文件格式；实施须固定 resource/release/path/length/SHA 与可用文件身份字段，并证明不会每次键盘扫描哈希大文件。
- 没有声称已完成 iOS 真机、UI 自动化、macOS 实机或生产分发验证。

请审批本设计；审批后再进入 writing-plans 阶段。