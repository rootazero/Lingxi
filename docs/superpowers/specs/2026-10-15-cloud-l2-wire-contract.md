# Cloud L2 wire contract v2（Task3 工程合同）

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

`DisplayOrder`：display_revision:u64 @0、geometry_revision:u64 @8、first_page_count:u32 @16、tail_slots:u32 @20、count:u32 @24、candidates @28；结构最小28。L1≤512、correction targets≤2且≤tail_slots、总数≤514；first_page_count为已核对几何，1..=count；revision非零。

## 新事件

- kind21 ConfigChangedV2：Config @8；最小60 bytes。
- kind22 CandidateChangedV2：Change @8、witness:u32 optional @8+len(Change)；最小26 bytes。
- kind23 OrderInstallV2：prepared_request_id:u64 @8、prepared_publication_revision:u64 @16、geometry_revision:u64 @24、first_page_count:u32 @32、Order @36、correction_count:u32 @36+len(Order)、proposals @40+len(Order)；结构最小45 bytes。ID/revisions非零，rank保持完整全表，最多2 proposals。
- kind24 SelectCandidateV2：display_revision:u64 @8、geometry_revision:u64 @16、stable_id:u64 @24；固定32 bytes。完整 event.identity 与本地映射、当前 host candidate/frame revision 同时相符才选择。失败时调用方必须传入非空合法 `out_frame` 缓冲；入口返回状态码且不写该缓冲，并保证零 commit/学习。空 `out_frame` 指针本身拒绝。成功时写入原 `LxFrame`，其中借用对象的生命周期仍遵循旧 FFI 内部 slice 约束。

## 新 effects

- kind16 RankRequestV2：Snapshot @8、Context @8+len(Snapshot)、RequestConfig @8+len(Snapshot)+len(Context)、witness:u32 optional @32+len(Snapshot)+len(Context)+len(model value)；结构最小49 bytes。仅L1全表与真实anchor。
- kind17 RankPreparedV2：Order @8、correction_count:u32 @8+len(Order)、proposals @12+len(Order)；结构最小17 bytes。领域只保存候选提案，是否通过Engine证据由Task4注册表掌握。
- kind18 RankInstalledV2：Receipt @8、DisplayOrder @32；结构最小60 bytes。display_revision必须等于receipt.publication_revision，geometry_revision显式来自本地安装几何。ID/可信目标原子发布由Task4接入。
- kind19 ContinuationRequestV2：Anchor @8、Context @8+len(Anchor)、RequestConfig @8+len(Anchor)+len(Context)；结构最小88 bytes，anchor永远是真实L1。

## Result kind4

逻辑 operation 为 Rank，仍用同一 identity/registry/quota，绝不添加第四类物理 operation。Success：rank:u32 optional @8（Some含count:u32与u64 IDs，None无value）、correction_count:u32 @12+len(rank value)、proposals @16+len(rank value)；结构最小16 bytes。None代表冻结原L1序；Some必须非空、唯一且相对冻结快照为完整排列，归一化由领域辅助显式校验。512/2/514三个边界独立。

Failure/Cancelled：error:u64 @8，固定16 bytes；分别1..=5/6且必须与native error一致。proof始终空。结构正确但建议置信度范围、键串/重放/读音/词典不合格，只丢对应proposal；合法rank仍保留。codec不伪装完成Engine语义验证。

## 2026-10-16 修订：host-only display staging

原因：Task9 Swift 需要最多三轮 Rust merge → 本地测量 → P；kind23 是一次真实安装，不能当 dry-run 重放。

- Rust 内部 `preview_v2(inner, identity, &OrderInstallV2, now_ms)` 返回完整 `DisplayOrderV2`，并在该 host 唯一 staging 槽冻结完整 prepared stamp、request/publication/config、geometry/P、完整 order source、L1 映射与 Engine prepared 证据。Correction target 是内部占位值，不能选择、不能编码为安装 effect、不能交给现有选择 ABI。重复测量只重算 Rust merge，不由 Swift 删除 L1 或截断 correction。
- `finalize_v2(inner, identity, &OrderInstallV2, &DisplayOrderV2, now_ms)` 必须匹配最新 staging、owner Arc 与当前 host/runtime/prepared。任何失败撤销 staging，但保留旧 view 和 scheduler prepared（除非生命周期事件本身已撤销）。单个 host 不接受其他 host 的 staging。
- Engine 新增借用型 `stage_corrections`：核验实例 Arc/revision/词典 epoch、预留容量并签发尚未登记的 token；drop 不登记、不上屏、不学习。`commit` 只移动已准备对象到预留空间、无分配且不可失败。既有 `install_corrections` 复用 stage+commit，保持行为。
- Runtime 新增借用型闭包事务 `with_track_b_v2_install`：完整身份、时间及 prepared 门禁先行；闭包返回 Err 不消费 prepared。闭包返回 Ok 后，无分配地更新 installed/cohort 并清理本次 prepared。借用阻止检查与提交之间的状态漂移；配置一致性由 host staging 验证。
- Finalize 在 Engine guard 的 commit 前完成实际 token 的 effect18 编码、batch 长度门禁、可信选择表和完整视图分配；随后只有不可失败的 token 登记、runtime 消费及 owned 状态移动。失败可消耗全局 token 序号，但绝无已登记的 invisible token。OOM abort 不承诺恢复；所有可返回失败均在登记前。
- Staging 只有一个 owned 槽；键入只翻有效位，wake 在接新 frozen 前回收旧 staging。preview/finalize 要求 runtime 活跃/退休容器合计≤1，与 host frozen、batch、staging 合计≤4；保守为 staging/测量副本/最终编码暂存预留4MiB，加上 runtime/frozen/retained batch 不超过 Rust 8MiB，容量不足只拒绝 AI 安装、不截断 L1。
- kind23 仍是一次安装，内部使用 preview+finalize；不改变旧 tag、schema1、native structs、Track A header。当前只新增 Rust 内部入口，不扩 C ABI；Swift publication/三轮测量后续另立边界与验收，不宣称本修订已接通 Swift。

## 验证面

独立黄金逐字段表覆盖全部tag，重点含两个proposal的kind4、混合显示表、选择、failure/cancel。每个完整payload逐byte截断；schema/native版本、tag错配、reserved、padding、UTF-8、超限count、窄化范围与尾随字节为负例。旧schema1黄金与native布局回归；cbindgen A与仓库文件逐byte相同，B只增加选择声明及所需LxFrame引用。Task3选择单测通过私有helper注册真实Engine token，成功一次及拒绝reuse/stale/unknown/L1；不声称Cloud、FM或Task4生产安装已接通。
