# macOS Track B/C G0 工程文档复核记录

> 状态：APPROVE_FOR_USER_REVIEW（第三轮全文复核与最终delta合并）；未发现未解决Important。仅支持提交用户审阅，本记录不构成G0批准、实现或交付验收。

## 复核版本与边界

- 工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`。
- 契约：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`，SHA-256 `8bcf56bb46dae832c83c35bdb4fe6ed79bb960c011582c65ac9ca408134918da`。
- 计划：`docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md`，SHA-256 `4e0de2ee5ebd07d8ad6daf5ffbcdf589aaf8d37a922cd1dca8d7101cc6cb3344`。
- 独立复核：`d88ec69f-a6ec-406`，只读源码和文档；未构建、测试、联网或安装。
- 前一次复核调用因额度错误退出，0 tools；不计入设计/代码失败。更早针对已覆盖版本的报告不作为当前版本的结论。

## 第一轮结论与处置

独立复核结论为 **REQUEST_CHANGES**。它确认现有领域类型、旧 ABI 数值、资源 guard 与基础桥接入口可复用；native layout 的尺寸与偏移算术自洽，但这不是编译器布局验证。主要问题及主 Agent 核验/处置如下：

| 问题 | 处置 |
|---|---|
| 计划 Task 6 将导航协调器放错目录 | 接受。真实路径是 `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`；修正 Files 与 commit 命令。 |
| debug archive 环境变量未接通 | 接受缺口，但不采用报告建议的未经核实 `Context.environment`。`apple/macos/Package.swift` 已导入 Foundation，将计划明确为 `ProcessInfo.processInfo.environment`、绝对路径验证、显式测试环境和 archive 指纹；Task 4 后重新构建 debug 库。 |
| 新 15 个 effect 与旧 SchedulerEffect 无桥接契约 | 接受。保留旧接口/语音路径；新增 `SchedulerEffect::TrackBC(TrackBCEffect)`，固定领域变体到 wire tag 的映射，所有状态仍由原 AiRuntime/Scheduler 持有。 |
| 引用不存在的 T10 | 接受。删除悬空引用，分开隔离 debug 链接与需另行授权的 release/install/Wokey checkpoint。 |
| 多种 record 只有名字，没有完整线序字段 | 接受并扩大修复：契约定义所有嵌套 wire record、枚举数值、Result 各 kind/status 的 payload、字段上限与解码规则；计划明确类型定义和注册所在任务。不是仅放测试占位。 |
| TimedOut 的内外映射不明 | 接受问题，不接受将逻辑超时简单映射成物理取消。Timer 关闭逻辑请求；slot 只在真正物理 return 释放，迟到结果不发布；不影响旧 VoiceStats。 |
| 云测试隔离不足 | 接受。明确 `URLProtocol` mock、保留 invalid 测试域名、禁止真实 DNS/网络与生产 Keychain。 |
| Continuation nonce 生成/消费未定 | 接受问题，修正建议：nonce 在已校验 continuation 成功结果中由 Rust 生成，不在 RankInstalled 时提前产生；Accept 一次消费，stale 拒收不能冒充 LocalBusy。 |
| key_span u16/u32 | 保留既有内部宽度并进行显式 checked conversion；不为 wire 擅自扩大已有公共类型。 |
| handle_epoch 缺测试 | 接受。epoch 留在 Swift registry，覆盖 handle 销毁/复用、跨 host FM slot 占用与旧回调拒收。 |
| 新调度入口影响旧调用 | 接受。新 metadata-only 入口与旧 ranking/voice 调用并存，旧行为回归测试必需。 |
| Cargo feature 建议 | 事实纠正：`core/crates/ffi/Cargo.toml` 当前是 engine/learning 依赖，不是两个 feature；只加现有 `ai.workspace = true`，不引入新第三方依赖或无根据 feature 组合。 |
| frame_generation 来源 | 接受。旧 `LxFrame.generation` 同一 host 串行调用中采样，旧 ABI 不加字段；prepared stamp 与 publication stamp 分开。 |

主 Agent 另确认：u64 config/result revision 不可截入 u32 arg0；发送确认 nonce 与 Apply nonce 必须分开；RewriteApply 授权与平台写回回执不可混为一个事件；ranking 失败/容量跳过没有待安装 order，不应被成功安装分支的 OrderPublished ack 阻塞；AI borrowed batch 生命周期须覆盖下一次任何同 handle 调用；Swift shared 类型、模块/测试注册、Cargo 工作目录和 Task 8 命令仍需补齐。

## 覆盖限制与剩余门

第一轮未全文覆盖上位产品 spec、全部 transaction/context/privacy/registry、全部 Swift bridge/HostSupport/测试，也未运行任何编译器布局或 Provider/IMK 检查。因此不能将报告中的“修复后即可批准”理解为预先批准。

修订后的两份文档需再次只读复核并记录新的 SHA-256；无重要问题后才提交用户审阅。G0 数值仍为提案。真实 Apple FM、TextEdit Apply、功耗/质量/性能、Wokey 服务端隐私及正式网络许可均未验证，生产实现仍未启动。

## 第二轮：完整产品稿与真实源码核对

- 独立 reviewer：`f25fc315-2efe-407`；结论 **REQUEST_CHANGES**。只读55次工具调用，未运行测试、构建、联网或子代理。
- 契约输入 SHA-256：`8624ff7889e53d001db310bff8d3b3b6bbdb8bcc670e70160855ba5191bc0bc8`，完整阅读1–611行。
- 计划输入 SHA-256：`2449964943a8aa83d7790fac9cb88b76b1bbb65ce9820cd0167973081f7a2be7`，完整阅读1–280行。
- 产品稿完整阅读1–440行；核对全部55条Files的Create/Modify性质，以及关键Rust ai/ffi、C header、SwiftPM、bridge/FFIbackend、Engine/preedit源码。独立 `HostBackend.swift` 不存在，协议真实位于 `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`。

### 六项 Important 与确定修法（实施者仅改文档）

1. 契约87–88行：deliver需要新的宿主时间通道。新 `lx_host_ai_deliver` 增加 `uint64_t now_ms`，不改192-byte Result或旧TrackA ABI；以物理回调时刻判断deadline，不读Rust时钟或复用上次事件时间。
2. 契约603行：仅剩余candidate.text+suffix会遗漏已部分选词的前缀。真实 `core/crates/engine/src/engine.rs:261` 为 `let commit = self.composition.committed_text() + &text;`；`core/crates/engine/src/preedit.rs:11-18` 将已选前缀映射为Committed段，host缓存该owned preedit。FullSpanAnchor增加有界expected_commit，wake时从真实Committed段+candidate.text冻结；Provider以完整commit为前缀，唯一publisher只用精确匹配的owned Engine commit+suffix。无需改Engine或产品spec §7已有的anchor_commit语义；Select/Learner各一次。
3. 计划173–179行：Task5缺同host底层能力，private backend/handle不能被上层另建替代。HostSupport增加只含owned标量/Data的transport DTO，底层HostBackend/RustFFIBackend三个AI方法复用原handle/queue，typed AI DTO留上层；不形成反向import环。必要底层Files/commit移入Task5，保留旧fake默认抛既有BridgeError的兼容入口。
4. 计划204行：注册后续targets却不提交scaffold，Task5 commit在新worktree不可构建。四个后续test targets的BootstrapTests.swift都列入Task5 Files/commit；Task6/7另建功能测试，bootstrap不能作为功能GREEN证据。
5. 计划48行：SchedulerEffect定义在scheduler.rs，却没在Task1修改范围/提交。Task1仅增加包装variant并提交该文件；Task2再做调度实现。
6. 契约413行：数量≤512但非锚候选超1024 bytes等情况缺容量skip表达。明确完整snapshot=Some仅在全表所有cap满足时；None允许任意真实total_count、表示整表rank skip，仍保留独立合法anchor。禁止裁剪或接受部分解码结果；增加100候选含非锚1025 bytes及有效/无效anchor测试。

Minor同时修：Rust发RankPrepared而非OrderInstall；使用具体dataTask.resume()；复用已存在.local/track-bc目录；计划不能将禁止未来生产验收误写为禁止当前G0只读复核。

### 第二轮覆盖限制

Native layout仅算术核对。真实FM/IMK/UTF16写回/TextEditG4/UI、性能/内存/功耗、安全输入平台覆盖、Wokey服务端隐私、生产安装/main均未测，不评通过。未来测试未执行不是测试失败，旧review批准不可继承，封存A/B/C/D不重跑。

### 工作树边界

第二轮之前以 `GIT_OPTIONAL_LOCKS=0` 核对root的HEAD/index/status/working/staged diff全部与原指纹一致；delivery HEAD仍7d4db06，tracked modifications为空，只有新文档。已批准proof在root与all-todos工作树哈希均仍 `5a37a7368535c869053f111e4e325e7ee9b8494f2af7da3cb56fd33239a4dd45`；delivery中该历史proof文件不存在，不凭空创建。证据：`.local/track-bc/g0-document-boundary.json`，该JSON只对应第二轮输入与边界，不构成最终批准。

## 第三轮输入：定向修订后复核

- 修订执行者 `b1df00e7-9b0c-40e`：仅两份文档，未构建/测试/联网/提交；达到turn limit后返回简报，主Agent已核验实际落盘的六项修改，不以其自报替代独立复核。
- 契约 SHA-256 `c15e8def04aadf9f2ee75df8e33a61c593cc8c4cf9c0cb906d17bcee9532c507`（686行、62991 bytes）。
- 计划 SHA-256 `eda8e3684e2929bf2e1768a212c176777048c4e10ba52459065e0cb617135e20`（293行、56423 bytes）。
- 第二轮reviewer已cleanup，resume失败；未伪称复用成功。替代只读 reviewer `bb8694da-0b40-4af`，范围为六项闭环及新增接口/Files/提交一致性，不能批准实施或替代真实平台验收。
- 修订保留全部预算提案、旧TrackA ABI与已批准产品稿；新增deliver时间参数、expected_commit前缀、HostSupport owned transport和T5底层接缝、可重建scaffold、Task1包装variant范围、任意真实count的整表capSkip及相应功能测试要求。
- 第三轮结论为REQUEST_CHANGES：先前六项均fixed；仍有两项Important，见下节。

## 第三轮结论与最后两项定向修法

独立reviewer `bb8694da-0b40-4af` 完成四段全文阅读、九任务Files/Create/Modify/commit对照及小源码核验；不作运行验证。

1. 计划 `docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md:127-154` 遗漏tracked `core/Cargo.lock`。核验其ffi package依赖列表仅engine/learning/tempfile，新增既有workspace ai必改变依赖边。主Agent已将该文件加入Task3 Modify与git add，限定现有workspace依赖变化，不添加第三方依赖。
2. 契约 `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md:240-244,676` 与计划Task4/6要求读取private host tuple但没有获取途径。真实 `core/crates/ffi/src/host.rs:756-764` 在tuple不同会推进generation。主Agent已明确成功自动OrderInstall经identity/prepared/automatic gate后、receipt前原子设window_start=0/highlight=0/view_limit=45并采样安装后generation；Swift固定0/0+该generation取同tuple展示帧。不猜private状态、不另建ABI；用户导航/stale时不安装、不重置tuple。Task4/6补旧tuple非零及拒收case。

这是小范围文档修复，不修改旧ABI/布局/Engine/预算/已批准产品稿。最后只读delta reviewer `9b339006-4045-414` 核对这两项与引入风险，返回 **APPROVE_FOR_USER_REVIEW**：两项均closed，未发现新增Important。其达到turn limit的最终答复已给出明确结论与覆盖边界；不把短答复当作代码验收。最终用户审阅判定合并第三轮全文覆盖与最后delta复核，不冒称delta reviewer重新全文审过全部材料。

## 用户审阅版本与验证范围

- 契约：`docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md`，SHA-256 `6ac17328c8316036ad6dce87414c571349f6a07df3c01a577bdb9a71cce7ed69`（688行，63585 bytes）。
- 计划：`docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md`，SHA-256 `9cde0ca1bff47e20e8fb2582b84fe2045afa9cdf5e693e40cb72c2a37dd87c4f`（294行，57227 bytes）。
- 最终delta读取了指定契约/计划段落与 `core/crates/ffi/src/host.rs` / `core/Cargo.lock`；未写入、测试、构建、联网或spawn。
- 主Agent最终静态指纹核验exit 0：root全部原始指纹一致，delivery HEAD仍7d4db06、tracked diff为0，root/all-todos已批准proof哈希不变；两稿无尾随空白。未运行未来TDD命令，未把layout算术/静态检查当作编译或平台验证。
- 工程预算、质量阈值和新ABI仍是待用户批准的proposal。真实FM/IMK/TextEditG4、内存/功耗/性能/质量、Wokey服务端隐私与正式云许可及安装/main交付仍未验证或受阻。
- 仅在用户单独批准上述G0版本后，才按计划冻结文档提交并进入隔离worktree实施；当前没有生产实现/安装/网络。



