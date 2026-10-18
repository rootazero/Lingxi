# Cloud L2 wire contract v2（Task3 工程合同）

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 权威文本：`docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16；新 wire 以 1018 spec §8.4、§7.3、§12.1 为准。
>
> - **已覆盖 / 失效**：`Order` / `Change` / `RankPreparedV2` / `DisplayOrder` 与旧重排选择 wire 不再是 L2 产品契约，DTO 语义全部由 1018 spec 替换（L2 只登记尾槽候选 + 联想；L3 只有 `correction_kind = "typo_only"` 的整句复核）。本文仅保留作版本编码兼容性的历史资料。
> - **继续有效**：通用 wire 编码原则（LE、显式 presence、size/align 校验、未知 tag/截断/fail-closed）、版本化机制与构建经验。
> - 本文历史身份与修订记录保留；不得以本文 DTO 作为实现依据。

2026-10-15 修订：固定以下 DTO 与独立黄金字节表。此文件是实现与 Swift codec 的工程真相。Task4 负责 Scheduler、host wake/install 正常流；Task3 只提供领域、codec、非公开可信映射与真实 Engine 选择入口。

## 基本编码

Native ABI version=1、既有 structs/size/align 与 Track A 完全不变。payload schema=2；每条新 payload 起始 `schema:u32 @0=2, record_tag:u32 @4=native kind`。所有整数 LE，不使用 native 内存布局。新 bool/enum/offset/字节/音节为 u32；byte≤255、offset≤65535、syllable≤65535，窄化前检查；bool 只能0/1。所有新 optional 是 u32 presence=0/1，None 不带值。

记 `S(n)=4+n+((4-n%4)%4)`：string/byte-vector 在字段 offset 处存 u32 byte length，随后 n bytes 和零 padding（按该字段长度补齐，不对整个流重新对齐）。数组是 u32 count + 元素，元素整数不额外 padding。下列 `+len(X)` 指紧跟前字段的实际编码长度，无隐含 padding。旧嵌套 record 不含 schema，继续原字段顺序、u8 bool/optional（其后可能不对齐）；旧 codec 独立保持 schema1。任何未知 tag、schema、native version/size、reserved/flags、pointer/len/_pad 不一致、截断、UTF-8、padding、尾随字节、结构容量错误拒绝整包。长度/count 在分配前 checked 验证，input/effect/result 上限分别1MiB/1MiB/64KiB。

## 原嵌套 record（本次不改）

`Candidate`：stable_id:u64 @0、base_index:u32 @8、key_span:u32 @12、kind:u32 @16、text:string @20；最小24。`Anchor`：candidate @0、phonetic_len:u32 @len(candidate)、marked_range.location:u64 @+4、length:u64 @+12、expected_preedit:string @+20、expected_commit:string @+20+S(preedit)；最小52。

`Snapshot`：phonetic:string @0、candidate_count:u32 @S(phonetic)、candidates @+4、anchor:u8 optional @+len(candidates)；最小9（领域要求非空合法全表）。`Context`：segment_count:u32 @0、segments @4，每项 segment_id:u64 @0、text:string @8；最小4。`Change`：candidate_revision:u64 @0、total_count:u32 @8、snapshot:u8 optional @12、anchor:u8 optional @13+len(snapshot value)；最小14。`Order`：count:u32 @0、IDs:u64[] @4、anchor:u8 optional @4+8count；最小5（领域要求非空）。`Receipt`：prepared_request_id:u64 @0、publication_revision:u64 @8、frame_generation:u64 @16；固定24。

## 新的嵌套记录

`ModelIdentity`：provider_revision:string @0、model_revision:string @S(provider)、prompt_revision:string @S(provider)+S(model)。各非空、无NUL、≤128 UTF-8 bytes；最小24。只来自本地 capability/config/request/registry，Provider result 没有 model identity 字段；None 允许 tail，不授予抢首。

`Config`：config_revision:u64 @0、capability_revision:u64 @8、ai_enabled:u32 @16、mode:u32 @20（Local0/Cloud1）、continuation_enabled:u32 @24、tail_slots:u32 @28（1/2）、cloud_policy:u32 @32（0/1/2）、consent_revision:u64 @36、cloud_ready:u32 @44、local_model_identity:u32 optional @48。最小52。

`RequestConfig`：mode:u32 @0、config_revision:u64 @4、capability_revision:u64 @12、local_model_identity:u32 optional @20；最小24。两个 request 均冻结该记录；配置撤旧请求由 Task4 实现。

`Witness`：original_keys:bytes @0、scheme:u32 @S(keys)（Quanpin0/Xiaohe1）、selected_prefix:string @S(keys)+4；最小12。keys≤4096 ASCII小写；prefix≤1024、无NUL。witness 新 optional 为u32；缺少证据可为None。

`Edit`：at:u32 @0、from:u32 optional @4、to:u32 optional @8+len(from value)；最小12，最大20。from/to值≤255，at≤65535。重放关系由 Engine 核验。

`Proposal`：original_keys:bytes @0、corrected_keys:bytes @S(original)、text:string @S(original)+S(corrected)、syllable_count:u32 @A（三段bytes/string之后）、syllables:u32[] @A+4、edit_count:u32 @A+4+4N、edits @A+8+4N、confidence_bps:u32 @A+8+4N+len(edits)。结构最小24，键串各≤4096、text≤1024、音节≤32、edit≤2。Provider只建议confidence（u32），本地语义层检查0–10000；零编辑、非ASCII、空文本、错误重放/读音/词典是语义失败，只丢该 proposal。不得从Provider接受local_evidence或本地模型身份声明。

`DisplayCandidate`：stable_id:u64 @0、text:string @8、source:u32 @8+S(text)（L1=0/Correction provenance=1）、target_kind:u32 @12+S(text)、target @16+S(text)（L1 base_index:u32 / correction token_id:u64）。结构最小24/28。Correction provenance 可复用 L1 target；L1 provenance 不可指向 correction。stable ID 非零、唯一，correction stable ID 禁用 token 数值，分配与语义去重由 Task4 的本地 registry 负责，不能仅按文本去重。

`DisplayPreviewCandidate`（2026-10-16）：stable_id:u64 @0、source:u32 @8（L1=0/Correction=1）、text:string @12。结构最小20（1-byte UTF-8 + 3-byte 末尾零 padding），最大≥1100。stable_id 非零、唯一；source 只能 0/1；text 非空、无 NUL、≤1024 UTF-8 bytes；**不导出 `DisplayTarget` / token / 占位**。L1 stable_id 来自 wake 连续区间，correction stable_id 来自 host 唯一分配器，二者不可在同集合内重复。

`DisplayOrder`：display_revision:u64 @0、geometry_revision:u64 @8、first_page_count:u32 @16、tail_slots:u32 @20、count:u32 @24、candidates @28；结构最小28。L1≤512、correction targets≤2且≤tail_slots、总数≤514；first_page_count为已核对几何，1..=count；revision非零。

## 新事件

- kind21 ConfigChangedV2：Config @8；最小60 bytes。
- kind22 CandidateChangedV2：Change @8、witness:u32 optional @8+len(Change)；最小26 bytes。
- kind23 OrderInstallV2：prepared_request_id:u64 @8、prepared_publication_revision:u64 @16、geometry_revision:u64 @24、first_page_count:u32 @32、Order @36、correction_count:u32 @36+len(Order)、proposals @40+len(Order)；结构最小45 bytes。ID/revisions非零，rank保持完整全表，最多2 proposals。
- kind24 SelectCandidateV2：display_revision:u64 @8、geometry_revision:u64 @16、stable_id:u64 @24；固定32 bytes。完整 event.identity 与本地映射、当前 host candidate/frame revision 同时相符才选择。失败时调用方必须传入非空合法 `out_frame` 缓冲；入口返回状态码且不写该缓冲，并保证零 commit/学习。空 `out_frame` 指针本身拒绝。成功时写入原 `LxFrame`，其中借用对象的生命周期仍遵循旧 FFI 内部 slice 约束。
- kind25 DisplayPreviewV2（2026-10-16）：`include_corrections:u32 @8` (0/1)、`OrderInstallV2 body @12`。body 复用 kind23 去掉前 8 bytes 后的完整 prepared/install 字段：`prepared_request_id:u64 @0`、`prepared_publication_revision:u64 @8`、`geometry_revision:u64 @16`、`first_page_count:u32 @24`、`Order @28`、`correction_count:u32 @28+len(Order)`、`proposals @32+len(Order)`。结构最小 49 bytes（含 schema+tag 头 8 + body 41），include_corrections=false 时 rank-only 合法降级但仍必须带回同一原 prepared；调用方不得用 false 跳过 corrections 校验；Swift 不得裁剪 L1 或 correction。**预览响应不返回 token、不返回占位 target、不返回 prepared 私有字段**。
- kind26 DisplayFinalizeV2（2026-10-16）：`preview_revision:u64 @8`、`prepared_request_id:u64 @16`、`prepared_publication_revision:u64 @24`、`geometry_revision:u64 @32`、`first_page_count:u32 @40`。固定 **44 bytes**（含 schema+tag 头 8 + body 36）。所有 revision 非零、first_page_count∈[1, count_of_corresponding_preview]；preview_revision 由 host 在最近一次成功 preview 中签发，**单 host 单调递增、非零、不可重用**；重复 finalize 同一 preview_revision 拒绝。host 仅使用 staging 槽内保存的 install/order，再次核对所有显式字段后再进入 Engine guard；调用方不得自造 order/stableID/correction 映射。

## 新 effects

- kind16 RankRequestV2：Snapshot @8、Context @8+len(Snapshot)、RequestConfig @8+len(Snapshot)+len(Context)、witness:u32 optional @32+len(Snapshot)+len(Context)+len(model value)；结构最小49 bytes。仅L1全表与真实anchor。
- kind17 RankPreparedV2：Order @8、correction_count:u32 @8+len(Order)、proposals @12+len(Order)；结构最小17 bytes。领域只保存候选提案，是否通过Engine证据由Task4注册表掌握。
- kind18 RankInstalledV2：Receipt @8、DisplayOrder @32；结构最小60 bytes。display_revision必须等于receipt.publication_revision，geometry_revision显式来自本地安装几何。ID/可信目标原子发布由Task4接入。
- kind19 ContinuationRequestV2：Anchor @8、Context @8+len(Anchor)、RequestConfig @8+len(Anchor)+len(Context)；结构最小88 bytes，anchor永远是真实L1。
- kind20 DisplayPreviewReadyV2（2026-10-16）：`preview_revision:u64 @8`、`prepared_request_id:u64 @16`、`prepared_publication_revision:u64 @24`、`display_revision:u64 @32`、`geometry_revision:u64 @40`、`first_page_count:u32 @48`、`tail_slots:u32 @52`、`include_corrections:u32 @56`、`count:u32 @60`、`entries @64`；每个 entry 为 `DisplayPreviewCandidate`（20 bytes 最小）。结构最小 **64 bytes**（含 schema+tag 头 8 + body 56，不含 entry）；count 边界 **1..=514**（由 `count(514, 20)` 校验），entries 实际字节 `count*20 ≤ bytes`；`preview_revision == stage.preview_revision`、各 revision 非零、`first_page_count ∈ [1, count]`、`tail_slots ∈ {1,2}`、每个 entry 独立校验；**绝不导出 `DisplayTarget`/token/可选择 correction 授权**。preview_ready 身份仍为 prepared 身份（不是新身份）；`include_corrections=false` 时 entries 全为 L1 source=0。重复 preview_revision 与跨 host preview_revision 一律拒绝。

## Result kind4

逻辑 operation 为 Rank，仍用同一 identity/registry/quota，绝不添加第四类物理 operation。Success：rank:u32 optional @8（Some含count:u32与u64 IDs，None无value）、correction_count:u32 @12+len(rank value)、proposals @16+len(rank value)；结构最小16 bytes。None代表冻结原L1序；Some必须非空、唯一且相对冻结快照为完整排列，归一化由领域辅助显式校验。512/2/514三个边界独立。

Failure/Cancelled：error:u64 @8，固定16 bytes；分别1..=5/6且必须与native error一致。proof始终空。结构正确但建议置信度范围、键串/重放/读音/词典不合格，只丢对应proposal；合法rank仍保留。codec不伪装完成Engine语义验证。

## 2026-10-16 修订：host-only display staging（冻结）

**冻结日期：2026-10-16。** 本节为 Task9 Rust 内部入口与新 DTO 的最终工程真相：
- event25/26 与 effect20 的 wire 布局已在「新事件」「新 effects」两节给定；
- 任何后续 DTO 增改须新立修订条目，**不得**就地改写既有字段偏移或类型；
- Swift codec 须以本节字节序、padding 公式、count 上限与 ID/source 约束逐字段匹配，独立黄金字节双方一致才可验收。

**进入协议（2026-10-16 Task35 修订）**：原 event23 `OrderInstallV2` 仍是一次安装，内部使用 preview+finalize；旧 tag、schema1、native structs 与 Track A header 不变。Task34 首先提供 Rust 内部 staging；本次 Task35 将 event25/26 接入现有公开 `lx_host_ai_process`，并通过其 batch 返回 effect20。这是既有 C 入口接受的 schema 2 记录扩展，不新增 C 函数或 native struct 字段。上述字段布局与拒绝规则在本修订冻结，后续不兼容扩展须使用新 tag/schema，不能修改已有偏移。调用期间输入 payload 只借用；返回 batch/effect payload 的借用期限沿用现有 AI batch 规则，Swift 必须在同一个 backend transaction 内完成 owned 深拷贝，不得跨下一次 host 调用保留指针。此项不等于 Task9 Swift UI 三轮测量与原子发布已经完成。

原因：Task9 Swift 需要最多三轮 Rust merge → 本地测量 → P；kind23 是一次真实安装，不能当 dry-run 重放。

- Rust 内部 `preview_v2(inner, identity, &OrderInstallV2, now_ms)` 返回完整 `DisplayOrderV2`，并在该 host 唯一 staging 槽冻结完整 prepared stamp、request/publication/config、geometry/P、完整 order source、L1 映射与 Engine prepared 证据。Correction target 是内部占位值，不能选择、不能编码为安装 effect、不能交给现有选择 ABI。重复测量只重算 Rust merge，不由 Swift 删除 L1 或截断 correction。
- `finalize_v2(inner, identity, &OrderInstallV2, &DisplayOrderV2, now_ms)` 必须匹配最新 staging、owner Arc 与当前 host/runtime/prepared。任何失败撤销 staging，但保留旧 view 和 scheduler prepared（除非生命周期事件本身已撤销）。单个 host 不接受其他 host 的 staging。
- Engine 新增借用型 `stage_corrections`：核验实例 Arc/revision/词典 epoch、预留容量并签发尚未登记的 token；drop 不登记、不上屏、不学习。`commit` 只移动已准备对象到预留空间、无分配且不可失败。既有 `install_corrections` 复用 stage+commit，保持行为。
- Runtime 新增借用型闭包事务 `with_track_b_v2_install`：完整身份、时间及 prepared 门禁先行；闭包返回 Err 不消费 prepared。闭包返回 Ok 后，无分配地更新 installed/cohort 并清理本次 prepared。借用阻止检查与提交之间的状态漂移；配置一致性由 host staging 验证。
- Finalize 在 Engine guard 的 commit 前完成实际 token 的 effect18 编码、batch 长度门禁、可信选择表和完整视图分配；随后只有不可失败的 token 登记、runtime 消费及 owned 状态移动。失败可消耗全局 token 序号，但绝无已登记的 invisible token。OOM abort 不承诺恢复；所有可返回失败均在登记前。
- Staging 只有一个 owned 槽；键入只翻有效位，wake 在接新 frozen 前回收旧 staging。preview/finalize 要求 runtime 活跃/退休容器合计≤1，与 host frozen、batch、staging 合计≤4；保守为 staging/测量副本/最终编码暂存预留4MiB，加上 runtime/frozen/retained batch 不超过 Rust 8MiB，容量不足只拒绝 AI 安装、不截断 L1。
- kind23 仍是一次安装，内部使用 preview+finalize。Task35 通过既有 C process/batch 边界公开 kind25/26/effect20；Swift publication/三轮测量在 Task9 后续验收。
- 单一 host `DisplayPreviewV2` 入口显式 `include_corrections`（u32 0/1）作为策略字段，纳入 staging 匹配/校验；同一 host 同一 `prepared_request_id/prepared_publication_revision/geometry_revision/first_page_count` 下，include_corrections 翻转会签发新的 `preview_revision`，旧 revision 不可 finalize。
- `count(514, 20)` 校验：最小 20 来自 1-byte UTF-8 entry（u64 stable_id + u32 source + u32 length + 1 byte text + 3 byte padding）；≤ 4 byte 文本同样占 20 byte；> 4 byte 文本按 padding 增长；空文本被 `validate` 拒绝（`text.is_empty()`）。effect20 的固定头为 64 bytes：schema/tag 的 8 bytes + 5 个 u64 的 40 bytes + P/tail/include/count 四个 u32 的 16 bytes；这只是尚未计入 entry 的结构长度，**实际合法 effect20 必有 entries**（`validate` 拒绝空 candidates）。
- `first_page_count` 是已核对几何的上界：`1..=entries.len()`；preview 与 finalize 必须传同一值，finalize 不允许从 `DisplayOrderV2.first_page_count` 反推；任何越界由 `validate` 拒绝整包。
- correction 来源在 DTO 中只能由 `source == 1` 表达；`include_corrections=false` 时接收侧 effect20 必须全 L1 (`source=0`)，任何 source=1 即与策略矛盾，整批 reject。
- stable_id 唯一性：preview/finalize DTO 都由 Rust 端守门，Swift 不需重做去重；L1 来自 wake 连续区间，correction 来自 host 单调分配器；同 preview 内重复即 reject。

## 2026-10-16 修订：mixed publication navigation（Task36）

Task36 保持 event25/26、effect20、旧 schema1、native ABI 与既有 `UserNavigate` wire tag 不变。安装在 token 登记前构造完整 mixed `Vec<engine::Candidate>` 展示缓存：L1 保留原 `kind` 与 `key_span`，correction 使用 `TextRef::Owned` 与当前剩余 key span。展示缓存仅用于 frame/query/page total；可信选择仍只经私有 `TrustedTarget` 表与真实 Engine token。mixed active 时 legacy display-to-base 不能解释 mixed index，旧 Select/Space/Enter 必须 fail closed；V2 选择仍是唯一授权入口，tail displaced L1 必须可分页并可正常 commit。

`set_view` 在 mixed 表上按完整 mixed total 严格校验后，暂存一个 pending navigation，冻结原 trusted identity、display/geometry revision、实际 stable ID、highlight 与目标 frame generation。tuple 改变仍推进 host frame generation，使旧 payload 立即 stale；同 tuple 也必须经过 pending 门禁。后续携带 `stable_id: Some` 的 `UserNavigate` 只有在 pending、当前 window/highlight、stable ID、host frame、candidate/display/geometry/config 和 runtime `accepts_event` 全部有效时才接受。接受后仍调用 runtime 的原 UserNavigate 生命周期，取消旧 cohort、prepared 与 continuation；host 只保留这次已验证组成内的 mixed cache/trusted targets，消费 pending，并从冻结身份推导新身份：仅 `generation`、`input_epoch` 各 checked +1，`frame_generation` 更新为当前 host generation，其余字段逐项保持不变。wrong stable ID/frame、过期或 replayed navigation 返回 stale 且不得重新授权；输入、配置、secure、deactivate、reset 仍撤销 mixed 表与 pending。Swift 必须在同一 `withBackendTransaction` 内 owned-copy setView 返回帧，发送完整身份的 UserNavigate，再校验 batch；中间 UI 不发布，成功 V2 selection 不额外 setView。

该修订增加一份有界 mixed 展示缓存和单槽 pending 授权状态，维护成本是 raw frame、trusted target 与 accepted identity 必须原子一致；导航路径之外不重建 mixed 表，也不改变 Track A 行为。

### 2026-10-16 补充：Swift 宿主事务与首页测量接缝

不新增 wire tag 或修改产品行为。Swift typed bridge 冻结 `navigateDisplay(stamp:start:highlight:stableID:kind:) throws -> OwnedDisplayNavigationV2`；owned 返回值包含完整 `stamp`、`frame` 与 `batch`。事务内 `UserNavigate` 的生命周期 identity 按既有 Rust 校验清零 request/cohort/transaction/nonce；成功返回的 retained publication identity 则保留这些字段，仅 generation/input_epoch checked +1 与 frame_generation 重绑定。溢出在触碰 setView 前拒绝，旧 fake 默认拒绝。此接缝不得分拆为两次可被其他宿主操作插入的队列调用。

候选面板提供 `measureV2FirstPage(texts:hasCorrections:) -> UInt32?`，复用生产编号列、字体、宽度、control inset、scale 与行 packing；P 是真实首页首行/竖排页容量，不是完整 mixed order 或展开全部行数。纠错占位与渲染同源，测量不发布面板/不登记 token。调用方在有界 preview 收敛期间冻结几何，最终帧只构建 viewport，不重复 setView；导航成功才重绑 owned publication 与可见 payload，失败终止旧 publication 并恢复 L1。维护代价是测量值、viewport 和 retained identity 必须同代，禁止以宽松 fallback 掩盖不同步。

## 验证面

独立黄金逐字段表覆盖全部tag（含 2026-10-16 新增 kind25/26/effect20），重点含两个proposal的kind4、混合显示表、选择、failure/cancel、preview/finalize 完整往返、include_corrections=false 的全 L1 effect20、preview_revision 跨 host 拒绝。每个完整payload逐byte截断；schema/native版本、tag错配、reserved、padding、UTF-8、超限count、窄化范围与尾随字节为负例。effect20 独立负例：`include_corrections=false` + 出现 source=1、count=0、空 text、stable_id 重复/0、超出 514/20 上限、显式尾随字节、超 schema/tag 范围。旧schema1黄金与native布局回归；cbindgen A与仓库文件逐byte相同，B只增加选择声明及所需LxFrame引用。Task3选择单测通过私有helper注册真实Engine token，成功一次及拒绝reuse/stale/unknown/L1；新增 Task9 主机路径单测覆盖 preview 不消耗 token、preview 失败保留旧 view/prepared、3 轮 P 重算 stable_id 不变、跨 host staging 拒绝、finalize 编码失败撤销 staging、rank-only 保留完整 prepared 不登记 token、malformed bool/length/duplicate ID/trailing/truncation 拒绝。不声称Cloud、FM、Swift publication 或Task4生产安装已接通。
