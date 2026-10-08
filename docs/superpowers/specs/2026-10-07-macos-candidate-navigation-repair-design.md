# macOS 候选面板行导航与可见视口契约修复设计

- 日期：2026-10-07 修订。
- 状态：**完整书面 spec 已获用户批准**（含翻行落目标行首及本稿全部具体契约）。本次仅授权 `writing-plans`；产品实施仍须等待书面实施计划获用户批准。
- 基线：`9599963c1fc1c77078fd57644f09d6a33e6c696a`；文档分支 `docs/macos-candidate-navigation-design`。
- 本子项目是独立已准优先的导航修复，**不等待**完整 native 关卡 B 或声调/结构数据关卡 D。当前仅进入已获授权的 `writing-plans`；执行方法已由用户指定，书面实施计划获用户批准后才实施。
- 完整 native 目标仍开放，后续 B 的实测可以经规格修订校准本子行为；本稿不宣称 native 一致性、像素预算或性能已经通过。

## 1. 范围与定向覆盖

交付横排 `=`/`-` **实际行**导航、组成变化时导航重置、完整候选缓存与精确 slice/set_view、稳定编号列，以及数字/Space/鼠标/AX 选择闭环。**显式纳入纯索引宽度连线修复**：Engine Select 的 u16 限窄改为 u32，与既有 ABI 和新 view/query 对齐，含 CLI/caller/tests 必要更新；这是已获书面批准的 scope，不是已实施事实。保留变宽候选、当前字体、Swift 前向贪心与既有组件，不改候选算法/排序，不新建组成状态机或提交旁路。
竖排和其他快捷键不增加未实测语义；`[`/`]` 保留收展，方向/Tab 保留逐候选绑定，PageUp/PageDown 保留旧页动作，不假称其等于 native 行导航。AI、语音、iOS、学习算法、隐私策略、完整会话 epoch 修复不在范围内。

| 旧规格及条款 | 仅由本稿替换/补充的部分 |
|---|---|
| `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §3.3、§3.5、§14.1(9) | 横排行导航不再绑定 MovePage；增两独立函数、缓存和精确视窗；保留现有事件编码与 kind 6/7 公共入口 |
| `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §6.2–§6.3、§7.1、§7.4 | 接管的横排行导航边界/失败仍消费；nav-only/refresh 帧只展示，不写 marked text；选择统一绝对下标 |
| `docs/superpowers/specs/2026-10-06-macos-track-a-host-design.md` §10 | 本子测量按 §9 拆分；不把 Engine ≤5ms 推导成 FFI/整个宿主 ≤5ms |
| `docs/superpowers/specs/2026-10-07-macos-track-a-candidate-panel-design.md` §3、§4.1、§4.3、§5 | 仅编号列、完整行链、精确可见起点、收展容量与必要选择映射；保留宽度配置、变宽布局、竖排既有行为 |
| `docs/superpowers/specs/2026-10-07-macos-native-ui-parity-design.md` §4.4、§5.1–§5.2、§8.1、§8.4 | 仅本子行导航、候选查询/视图、编号测绘、可见选择；完整快捷键/视觉目标不缩减 |
| `docs/superpowers/specs/2026-10-07-macos-native-ui-parity-design.md` §6.2–§6.3、§7.1 | 仅导航的本地身份检查、mutator 缓存失效与展示帧消费；不覆盖整节安全、学习或完整会话治理 |
| `docs/superpowers/specs/2026-10-04-ffi-design.md` 的所有权/错误契约 | 两新入口的具体布局、借用和拒绝规则见 §3；既有 C 类型布局、status 和事件数值不变 |
| `docs/superpowers/specs/2026-09-19-core-engine-design.md` 的 KeyEvent/选择接口 | 仅 Select 的 Rust source interface 机械宽化 u16→u32 及 checked usize 连线；绝对下标语义、候选算法/排序不变，已随本稿获书面批准，实施仍待计划批准 |

未列条款继续有效；根 `CLAUDE.md`、`core/CLAUDE.md` 的离线、单线程、无时钟/系统 API/网络/Tokio、unsafe 边界、许可和隐私红线不放松。

## 2. 证据与当前源码事实

### 2.1 运行证据（不混淆原生与 Lingxi）

| 等级 | 本次状态 |
|---|---|
| 官 | Apple 官方快捷键说明是文档证据，不等于本机实测；参考 `https://support.apple.com/zh-cn/guide/chinese-input-method/cimkeys36647/mac` |
| 原 | 本次受控系统「简体拼音」（SCIM）基线**未采集** |
| 灵 | 本次受控 Lingxi 测试机为 **M4 Mac mini / Mac16,10 / 16GiB，macOS 27.0.1 / 26A434**；旧 M3 Max 截图仅属历史数据 |
| 码 | 下列基线源码事实，不等于已安装构建身份已经匹配 |
| 缺 | 完整 native 矩阵、图像预算、性能测量、安装 build commit 对齐均未验收 |

仅引用旧设计 worktree 的 `/Volumes/TBU4/Workspace/Lingxi-macos-native-ui-design/.local/shortcut-diagnostics/05-page-then-bracket.png`、`/Volumes/TBU4/Workspace/Lingxi-macos-native-ui-design/.local/shortcut-diagnostics/06-escape-retype-bracket.png` 的编号/几何，不复制 PNG 或词条，也不修改该 worktree：
- 可见编号 1–7 → 46–52，起点差 **45**，显示旧传输页步长问题，不证明实际行导航。
- `Shift+=` 出现 `+` 且页未变，不等同未修饰 `=`。
- 随后 `]` 展开显示 46–80，高度 **44→116pt**，故 `total ≥ 80`，不是 52 或 88；52 只是此前可见终点。
- `Esc` 重输 43–45 异常的源码路径已发现，但 installed build commit 未匹配，不宣称运行根因已经证明。
- 用户报告横排 `]` 失败，受控测试尚未复现；**不附加**“翻到尾后再次按”的条件，也不否定报告。

### 2.2 定点确认的源码

| 完整仓库路径 | 基线事实与修复含义 |
|---|---|
| `core/crates/ffi/src/host.rs:131-176` | 无完整候选缓存；publish 全表物化后只复制窗口，旧 start 回拉 total-page_size，未修复 highlight；须替换而非绕过 |
| `core/crates/ffi/src/host.rs:192-254` | selection 按页对齐、page 用 delta×page_size；横排行导航不能沿用该起点算法 |
| `core/crates/ffi/src/host.rs:303-309`、`core/crates/ffi/src/decode.rs:180-185` | FFI Select 解码 u32，转 Engine 时 `u16::try_from(index)`；超界旧路径回显，不提交 |
| `core/crates/engine/src/types.rs:8`、`core/crates/engine/src/engine.rs:232-235` | 当前 `KeyEvent::Select(u16)`、内部 select 接收 usize 并按完整 candidate_list 取项；本稿显式将选择入口对齐 u32，再 checked 转 usize |
| `core/crates/ffi/src/host.rs:383-450`、`core/crates/ffi/src/host.rs:491-540` | process 仅比较有限 Engine Frame；persist 不推进 generation；maintain 仅 Merged 推进，均不足以识别完整候选状态 |
| `core/crates/engine/src/engine.rs:87-90`、`core/crates/engine/src/engine/learning.rs:32-65`、`core/crates/engine/src/engine/learning.rs:98-127` | Escape 清 composition、保 last_commit；persist 成败可清 reset_pending/同步可见性，maintain Unchanged 也可能同步；用户 Static ID 可失效 |
| `core/crates/ffi/src/host.rs:363-369` | Rust session_id 初始 0，未贯通激活身份，不能假称现有激活已写入 |
| `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:365-379`、`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:468-481` | 当前测绘取局部标签宽，真实 numberLabel 为 `"\(Int(absolute) + 1)."`，分隔符确为 `.` |
| `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift` | 数字仅 1…9→槽 0…8；Tab 逐项，-/=旧页动作；导航 Fn/numericPad 分类允许，Shift/Caps 可打印字符交还，不能概括为所有修饰均透传 |
| `core/crates/ffi/src/host.rs:303-309`、`core/crates/ffi/src/host.rs:436-450`、`core/crates/engine/src/engine.rs:92-93` | 当前 Space 直传 KeyEvent::Space，Engine select(0)，process 无 highlight 特判；本稿必须转当前 highlight 的 Select |
| `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift:131-133`、`apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift:189-193`、`apple/macos/Sources/InputController/InputController.swift:175-176`、`apple/macos/Sources/InputController/InputController.swift:215-219` | 当前数字直接传绝对 0…8，无可见槽映射；本稿在 InputController 转最终 geometry 的 visible slot→absolute |
| `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:374-378`、`apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift:445-448` | 当前 mouse 的 actualIndex=windowStart+offset；新视口须和数字/Space 共用最终有效 geometry 表 |
| `apple/macos/Sources/InputController/InputController.swift:275-290` | 空 commit 后仍 setMarkedText；必须按导航/refresh 来源隔离文档写入 |
| `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift`、`apple/macos/Package.swift:19-24`、`apple/macos/Package.swift:56-60` | 直接 C 调用并同步复制，链接 `core/target/release/libffi.a`，不是 dlopen/dlsym 后端 |

## 3. 新增 C ABI（具体契约已获书面批准，尚未实施）

两独立函数，不塞 kind 8/9/10，不复用事件 reserved。既有 `LxEvent`、`LxFrame`、`LxCandidate`、`LxStatus`、事件值不改。
真实 cbindgen 头为 `core/crates/ffi/include/lingxi_track_a.h`，Swift 桥头为 `apple/macos/Sources/CLingxiTrackA/include/lingxi_track_a_bridge.h`；类型沿用实际拼写 `lx_host`、`LxStatus`、`LxFrame`、`LxCandidate`。

### 3.1 固定布局

以下适用于 64-bit Apple/CLI，`repr(C)`，align 均 **8**；u32/u64 对应 uint32_t/uint64_t，禁止 C bool/long。请求只读，result 由 Rust store 持有。

| 新类型 | size | 字段类型 @ offset |
|---|---:|---|
| `LxSliceRequest` | 32 | size u32@0，version u32@4，expected_generation u64@8，start u32@16，limit u32@20，flags u32@24，reserved0 u32@28 |
| `LxSliceResult` | 48 | size u32@0，version u32@4，generation u64@8，session_id u64@16，total u32@24，actual_start u32@28，count u32@32，has_more u32@36，items `const LxCandidate *`@40 |
| `LxViewRequest` | 32 | size u32@0，version u32@4，expected_generation u64@8，start u32@16，highlight u32@20，flags u32@24，reserved0 u32@28 |

请求 size 严格等于表值，version=1，flags=reserved0=0；result size=48、version=1，has_more 只为 0/1。result 不另加 flags/reserved 改变本稿指定的 48-byte 布局；具体字段/编号 attributes 已随完整书面 spec 获用户批准；批准不代表已经实施或测量通过。

```c
LxStatus lx_host_query_slice(lx_host *host,
    const struct LxSliceRequest *request,
    const struct LxSliceResult **out_slice);
LxStatus lx_host_set_view(lx_host *host,
    const struct LxViewRequest *request,
    const struct LxFrame **out_frame);
```

### 3.2 校验、范围、帧

1. 沿用既有指针契约：host 须为存活 handle；request 非空且至少首 size 可读，先读 size 才读完整结构；out 非空且可写。Null 返回 `InvalidArgument=1`，不得先解引用；非 Null 指针实际有效性仍由调用方保证。
2. 请求结构错误（size/version/flags/reserved0）、limit 非 1…45、索引非法→`InvalidArgument=1`；expected_generation 不匹配→`StaleResult=4`。先结构校验，再 generation，再范围；校验拒绝前不改逻辑状态。
3. query **exact start**：`0 ≤ start ≤ total`；actual_start=start，count=min(limit,total-start)，has_more=(start+count<total)。start==total 或 total==0 可返回空 count=0/items=NULL；start>total 拒绝。不回拉 total-limit，不重复尾段。
4. set_view **exact start**，不按 45 对齐、不回拉尾段：total>0 时 start<total，highlight∈[start,min(start+45,total)) 且在 §7 可选择范围；total==0 仅接受 0/0。非法目标拒绝，不 clamp 成另一目标；加法用宽整数防溢出。
5. set_view 成功返回 out_frame，commit **一定为空**；preedit 可保持相同组成。只在 start/highlight 实际变更时 generation++；同值成功不推进。nav-only 来源不得 setMarkedText/insertText。
6. 只在 Ok 写 out；失败状态或旧 out/上一帧只供诊断，不能消费，旧借用亦不可继续持有。参数/stale 拒绝无逻辑副作用，不扩张为所有 engine/cache/内部错误均可回滚。
7. query 不调用 Engine.handle、不改 nav/generation/learning、不喂 FrameGate、不写文档；惰性内存缓存物化不等于逻辑 mutation。

### 3.3 借用与配套版本

- slice 有**独立 store**，不复用 FrameStore 的 45 槽。result、items、全部文本均 borrowed，仅到**下一任意同 handle FFI 调用开始前**有效，包括重复 query、set_view、process（含 None/失败调用）、refresh、persist、maintain、Reset、destroy。
- Swift 在 `apple/macos/Sources/HostSupport/HostExecutionContext.swift` 的同一串行上下文内复制全部 UTF-8 和 metadata，复制完成方可 nextcall/await；不保存 C 指针/Static ID，不在未来调用 resolve 已失效用户 ID。
- Rust session_id 当前为 0；Swift 同步检查本地 client、activation token、handle 存活/身份，并使旧回调失效。RowChain 是进程内每会话 ephemeral，hide/session 切换清空；不承诺完整 Rust epoch 已修复。
- 新 header、Swift、Rust 库必须同 bundle/构建身份配套。**当前是 staticlib**：缺符号须在链接/打包兼容检查诊断并拒绝替换，保留可用旧 L1；不得安装一个启动即崩溃的包，不强塞 dlsym。
- 若后续另经批准采用 dylib，仍须同 bundle 配套并在调用前检查缺符号：关闭新导航、保留 L1、诊断，不 panic/crash、不偷偷退回 45 步长。此条件不是本子引入动态加载的授权。

## 4. 缓存、generation 与唯一 publisher

### 4.1 完整候选缓存

`LxHostInner` 保存 `cachedCandidateSnapshot: Option<Vec<Candidate>>`：把旧 publish 已物化的**完整全表**保存复用，而不是从 FrameStore45 拼凑，不等待确认有另一份“等价缓存”。失效后在当前稳定段惰性重建一次，query/nav 复用，禁止每次 allGenerate。
Owned 候选持有 own text；Static base mmap/User ID 仅在当前稳定段解析借用，发布/复制时立即取文本。任何 mutator **开始前**先弃旧缓存及 slice store，不能变更后再 resolve 旧用户 ID。

| 入口 | generation / 完整缓存 / Swift RowChain |
|---|---|
| 所有有效 engine 输入入口（Char/Backspace/Space/Enter/Select/Escape/Reset） | 保守推进一次、完整失效、清 RowChain，即使有限 Frame 前缀相同或没有 commit |
| persist 成功或失败 | 同上；失败也可能清 reset_pending/改变可见性 |
| maintain 的 Merged/Unchanged/Deferred/错误全部结果 | 同上；不能仅按 Merged 判断，明确接受额外冷重建成本 |
| query | 不推进、不失效；可惰性物化 cache |
| set_view、旧 kind 6/7 nav-only | 实际导航改变才推进，保 cache/RowChain，rebase expected_generation |
| 显式 no-op/process refresh | 读当前帧，不推进、不失效，无 commit，只展示 |
| destroy | 释放 cache/store；Swift 清链并使 handle 回调失效 |

同一入口至多推进一次，已有逻辑 ++ 则不再叠加；请求有效性尚未通过不推进。不依赖全量 text compare/hash，不新增 Rust candidateRevision，不讨论并发 mutator（同 handle 串行）。Swift 以入口来源而非 Frame 前缀猜测候选变化，派发 mutator 即清链，含返回错误。

### 4.2 refresh 与共享发布

- 既有 `LX_EV_NONE=0` 当前被 decode 拒绝，本稿**不改变**该事件契约。显式 no-op/process refresh 使用已有 kind 6、delta=0/其余 arg=0 的只读分支；不调用 engine.handle，不当输入 mutator，不让 bootstrap/错误刷新循环推进 generation。
- 普通 process、nav、维护后展示/refresh **共享一个 publisher**，统一保证 window/highlight 有效；slice 仅用独立 store。禁止新老两套 FramePublisher 并存。
- publisher 从缓存按精确 start 取最多 45 项；正常有效 start 不回拉尾段、不 45-align。total==0 强制 nav=0/0；对**旧 publication 状态**越界做 guard clamp 修复，确保 highlight 位于实际 frame 窗口；不用于宽容新 set_view 的非法请求。
- 导航、维护展示、refresh 的 commit 为空；普通输入的 commit 只消费一次。persist/maintain 失败后清链，显式 refresh 取得新的安全展示帧，不消费错误旧 frame、不重放 commit 或原 keydown。

### 4.3 导航归零与缓存失效分开

- Escape 仍调用 `Engine::Escape`，保 last_commit，**FFI nav 必须 0/0**；空候选强制 0/0。Reset 仍 reset 并清记忆，nav=0/0。
- 普通输入导致**composition 状态变化**（剩余键/已选段/清空或开始新组合）时 nav=0/0；新 typing 从候选 0 开始。不要把“nav 新 Frame”误当 composition 变化。
- candidate mutator 保守失效不等于 composition 变化：persist/maintain 不无条件归零，沿用仍合法 nav；total 变空或旧 highlight 越界由共享 publisher 修复。
- nav-only generation++ 保留 RowChain；布局或候选输入变则清链并建立新 revision。generation 不作为唯一布局身份。

## 5. Swift 实际行链与视口

### 5.1 revision 与前向装箱

保留 `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift` 的逐项测量/前向 greedy 原语，Rust 不知字体/几何。
RowChain 绑定 Swift candidateRevision 与 layoutRevision，行元数据为 `[start,end)`、confirmed；另保存 unfinishedRow(start,nextUnread,累计宽度/长度) 及未消耗 lookahead。candidateRevision 由 §4 的 mutator 来源推进；字体/字号/宽度/scale/方向/编号列输入变推进 layoutRevision。同 revision 内 total 与测绘参数固定。

1. 第一个行起点为 0；已确认行连续、不遗漏、不重复。未知 highlight/anchor 从**同 revision 已知边界**前向 stream，直到包含 highlight 的行；没有边界则从 0，禁止反向 greedy。
2. 跨 45 批次保 unfinishedRow 与累计度量，下一 slice 从 **nextUnread** 读，绝不能每次重复 rowstart 的 45 项而不推进。
3. 首个超宽 lookahead 确认上一行 end，并作为下一行首缓存/续用，不能丢。batch 结束且 has_more=true 不证明最后一行结束；只有 lookahead、45 项 capacity 断行或 has_more=false 才能确认。
4. 每行最多 45 项是既有传输 capacity 安全断行，**不是固定 k**；正常行由变宽文本决定。超过内容区的单项独占一行，安全 clip/ellipsis，保持整格 hit/selection。
5. 前后导航只使用已确认完整行；向前可 stream 至目标确认，向后用已建立的前向边界。移动前证明目标行及当前行完整，不能根据半行推断。

### 5.2 横排行导航、收展与单候选动作

- 有组成且横排行导航被接管：`=` 下一实际行，`-` 上一实际行；highlight **落目标行首**。断言 rowstart 往返，不断言同列，不采用 44→51 一类固定列偏移。
- 首行/末行/无下一行：**消费键但不改变状态**，不透传字面 `=`/`-`。真末尾只能在 has_more=false 或已证完整总表末界确认。
- 空组成正常 passthrough。有组成的已接管横排请求 stale/构造失败也消费，metadata 诊断并安全 refresh；不 replay key、不写文档。竖排/其他绑定不新增语义。
- 修饰规则继承真实 normalizer：-/= 的 Shift/Caps 可打印字符交还，Cmd/Ctrl/Option/Fn 路由保持；方向键允许 function/numericPad 分类，Space/Escape 等保留各自既有规则，不概括成 CapsLock 下所有键均透传。
- 第一可见行即 `set_view.start`，highlight 位于 FFI45 内且位于**实际 geometry viewport**。不能基于未显示 prefix 算数字 offset；离开当前可见完整行区时重新锚定到包含 highlight 的行首。geometry 的容量约束同时用于单候选移动和展开重排，不允许 frame 范围合法但高亮实际不可见。
- 横排收起一完整行；展开从同第一可见行起最多 **5 个完整连续行**，总 actualCandidateWindow≤45，可少于五行。整行累加超 45 即不加入，禁止半行、中间遗漏、重复尾项；highlight 必须位于显示的行内。
- 方向/Tab 仍逐候选而非翻行，Pg 保持页动作；宿主可在 action 接缝经 set_view 规整可见起点。旧 kind 6/7 有 caller，公共入口保留，但不能再用旧 45-align 覆盖已选视窗。
- 一个动作所需 query/内部导航帧先同步复制并构造最终有效 frame，**最终只 gate 一次**；中间 frame 不触发面板/文档写入。

## 6. 全表稳定共享编号列

真实编号为 absolute+1 的 ASCII 十进制加 `.`；spacing 为现有 **6pt**，候选正文字体与排版不变。编号测量与绘制共用同一 attributes：当前字体/字号，**kern=0、ligature=0**（仅编号字距处理），相同 glyph advance 度量与舍入。

- 令 d=digits(max(total,1))，a=max(同字体 ASCII 0…9 的 advance)，s=真实分隔符 `.` advance，p=spacing，scale=当前 backing scale。
- 唯一列宽 `W=ceil((d*a+s+p)*scale)/scale`；不使用“9.+若干0”的假上界，不以当前 batch 最大编号重算。加法式单字符 advance 在无 kern/ligature 条件下给出保守上界。
- 字体每个数字 glyph 存在、advance/spacing/scale 有限且合法才用此公式。异常采用同字体安全 fontmetrics 上界：以覆盖该字体 glyph advance 的最大正水平度量（含 bounding/advance 上界）替代 a/s，spacing 保留正常值；若仍无有限上界则关闭新布局并安全保留 L1，不能用 0/NaN 导致编号裁切。
- fallback 切换记录 metadata 诊断并产生新 layoutRevision。测量 cellWidth 和绘制文本区扣减共用**同一个 W**，不能逐项测一列而绘制扣全局列。
- 同 revision 的 total/字体/字号/scale/面板宽度/方向固定；query/nav 不按 batch 改列。99→100 等 total 变化仅在候选新 revision 重算。
- 几何验证 actualLabelWidth≤W：数字 0…9、所有两位组合、99/100、较大 total、不同 scale；同时断言行链不因查询切片改变。pixel 完整 native 预算仍未通过，本子无需等待 B 才测几何。

## 7. 选择、帧消费与可达上限

- 数字、Space、mouse、AX 均从**当前实际 geometry**映射到同候选 revision 的绝对 index；不以旧 window_start 或未显示 prefix 选择另一项。Space 显式转 selected highlight 的 Select，不再直传 Engine.Space/select(0)，不改 Engine.Space 自身语义。
- 数字仍只有既有 1…9 可达槽 0…8：normalizer 输出槽意图，**InputController 按最终有效 geometry 的 visible slot→absolute 表**转 Select；mouse/AX 命中同表，表绑定 candidate revision/activation。只在真正可见槽数内有效，不外扩多位输入；收起/展开/导航后逐槽 fixture 验证。选择 payload 必须携带命中/渲染快照的 activation、generation、candidateRevision、layoutRevision 与 absolute index；mouse/AX 不能处理时改取最新 generation 冒充原快照。提交前须与当前实际可见 geometry 全量匹配；keyboard 在 normalize/命中时采集同一快照，不匹配拒绝、不重放。
- 当前 UI 编号是 **absolute rank+1**，数字快捷键是 visible slot，二者不同；不宣称标签已是 native 1…9。完整原生编号矩阵仍待 B，快捷键提示可停放完整 UI 规格，不静默换字体/版式。
- set_view 成功帧与旧 nav-only/refresh 帧经本地身份与 generation 接受检查，只更新 candidate/persist metadata，不 insertText/setMarkedText；相同 generation 的显示 refresh 可刷新展示，不重开 commit gate。
- 真正选择只在唯一普通提交管线消费一次，保安全输入策略先行；点击/AX 与键盘同管线。out-of-frame/out-of-geometry 索引拒绝，不借旧偏移选错。
- **选择不可交错事务**：数字/mouse/AX/Space 在同一 `HostExecutionContext` 串行执行闭包内校验本地身份，先 `query_slice(expectedGeneration, chosenAbsoluteIndex, 1)` 成功且 count=1，再 `process(SELECT chosenAbsoluteIndex)`（或 SPACE 由 Rust highlight 映射 SELECT）。二者间不退出闭包、不 await、不允许同 handle maintain/persist/其他调用插入；Rust 单线程且无后台异步，故世代检查与选择不可交错。query 文本/metadata 在 nextcall 前复制处理，只 gate 最终 commit frame，中间 slice 不应用；stale/count异常消费旧选择，不 replay、不 commit，可 candidate-only no-op refresh 更新 UI。不增加第三 C 函数，不往旧 Event reserved 塞 generation。
- **已批准索引闭环**：`KeyEvent::Select(u16)`→`KeyEvent::Select(u32)`，内部选择入口接受 u32 并 checked 转 usize；去掉 FFI helper 的 u16 限窄回显。对齐既有 ABI SELECT arg0 的 u32 解码和新 query/view 的 u32 start/highlight，不改 C layout/tag/status 数值，不改变候选算法/排序。
- 所有 index 必须<真实 total，FFI 对实际越界/usize 转换失败返回 InvalidArgument、不提交；Engine 直接入口同样 checked/非提交安全回显。不能 `min(total,65536)`，不能导航到本来存在却被窄化而无法提交的候选。65535/65536 均须可提交（候选存在时）。
- total 若不能以 u32 表示则明确 Internal/metadata 诊断，不截断；这是既有表示容量的极端限制，不扩展新容量 feature。以小型边界注入/索引 fixture 验证 65535/65536、u32MAX、checked usize/总数溢出，不制造巨型候选固定件。

## 8. 替换清理与安全退化

| 路径 | 必须替换的旧逻辑/保留边界 |
|---|---|
| `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`、`apple/macos/Sources/InputController/InputController.swift` | 移除横排 =/- 的旧 delta×45 页绑定；仅该 action 接缝路由实际行，不扩大其他快捷键语义 |
| `core/crates/ffi/src/host.rs` | 去除行导航/精确视图的旧 45-align/tail 回拉 fallback，修复无效 highlight；process/nav/refresh 共享 publisher，保留有 caller 的 kind 6/7 页/逐项动作，不新建第二 publisher |
| `core/crates/ffi/src/host.rs` | 全表 cache 保存及全 mutator 保守失效，删除只依据有限 Frame/仅 Merged 的缓存有效性假设；Escape 不替换为 Reset；Space 转合法 highlight 的 Select，删除 u16 限窄回显 |
| `core/crates/engine/src/types.rs`、`core/crates/engine/src/engine.rs`、`core/crates/cli/` 及相关 Rust caller/tests | 显式 Select u32 入口、checked usize 转换，更新必要类型调用与边界断言；不改算法/排序或提升其他 Engine API |
| `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`、`apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` | 替换局部 batch 编号列和贴底/半行 fallback；measure/draw 同 W，真实 viewport 同 anchor |
| `apple/macos/Sources/InputController/InputController.swift` | nav applyFrame 不再调用 setMarkedText；数字/Space/click/AX 只选择当前几何绝对项，commit 唯一管线保留 |
| `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`、`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` | 新入口串行复制与能力检查；不虚构 lx_host_move_page 函数，不把缺符号转成 panic |

诊断规则在本稿固定：状态码/阶段、bundle 构建身份、generation、本地 activation 序号、start/highlight/count/total、revision、耗时/内存数值是允许 metadata；不含按键流、候选/组成/commit 文本、文件路径中的用户信息、client 文档内容或 panic payload。安全输入场景不落日志。
兼容/能力缺失记录 error 并关闭新功能；可恢复 stale/范围/布局异常记录 warning，按同 activation/revision/错误类别去重。失败不消费旧帧、不中断 L1、不重放键；已接管行导航按 §5 消费，空组成仍交还应用。

## 9. 验证、性能与交付门

下表是未来实施的验收合同，不代表本次执行测试。使用原创/宽松许可固定件，不复制 GPL 词条；真实 E2E 为 TextEdit / Terminal / Xcode / 浏览器。

| 验证层 | 必须覆盖 |
|---|---|
| Rust/FFI | 三结构 size/align/offset；Null/短 size/version/flags/reserved；limit 0/1/45/46；stale 与 range 不混淆；start==total 空、start>total 拒绝、尾段不回拉；set_view 窗内/可选择范围、同值不推进、commit 空 |
| 缓存/生命周期 | 重复 query/set_view/None/process/persist/maintain/Reset/destroy 后旧 borrow 不可用；Swift 先全复制；全 mutator 含 persist error/Deferred/Unchanged 一次推进与清链；refresh 不推进；用户 ID 失效前弃缓存 |
| 导航/几何 | 变宽、多字、oversize、跨45 unfinished/lookahead、unknown anchor 前向重建；rowstart 往返、首尾消费无 mutation、true tail has_more=false；展开≤5完整行/≤45、不漏不重；实际 viewport/highlight 同 anchor |
| 编号/选择 | 单数字、所有两位、99/100/大 total 保守列宽；同 revision 不按 slice 变列；rank标签与快捷槽区分；InputController 各 visible 数字槽、Space当前highlight、click/AX同表选正确项；同串行闭包query→SELECT不可交错及stale零提交；65535/65536可提交、u32MAX/usize转换/total溢出不截断 |
| 宿主/E2E | Escape 后 nav0/0 且保 last_commit、新 typing首项0；nav/refresh 零文档写入、commit恰一次；stale/错误不重放；收展、Shift+=、旧方向/Tab/Pg、client切换/hide、安全输入回归；旧库缺符号安全拒绝 |

性能只继承 `docs/superpowers/specs/2026-09-19-core-engine-design.md` §4 的 **Engine 单键 p99≤5ms**；不虚构 FFI p99≤5ms 来源。Track A 整体仍≤一个输入周期，不能把显示刷新率自动当输入率。
在 §2 同一测试机固定候选负载/字体/宽度/scale/事件节奏，先记录当前 baseline，再测 after：warm/cold query、set_view/nav、首次/维护后 rebuild、unknown anchor prefix scan、连续收展、缓存+slice+RowChain 峰值内存；记录 p50/p95/p99、样本数、构建身份与负载元数据。
**warm-navigation p99 不得退化于同条件既有 baseline**；cold/prefix rebuild 与峰值内存的数值预算在计划阶段先测 baseline 并冻结记录，性能改动前确认，不得测完 after 为过关改预算。当前这些测量/预算记录未完成，不声称 cold O(1) 或已通过；不达预算 ship-blocked，不能搬到 Rust 线程/AI/Tokio。
**2026-10-07 修订（T1 离线适配契约）**：synthetic-layout 的必需 operations 为 `warm_navigation`、`cold_publish`、`rebuild`、`prefix_scan`、`expand_collapse`、`memory`，与已批准计划及 Swift 测量源码一致；保留 `rebuild` 原测量名称。每个 layout 的 base case/workload 为 `layout-n{count}-w{width}-s{scale}`；warm variants 固定为 `forward`/`previous_anchor`，其余 timed op 各用自身名称，memory 固定保留这六种测量 variants。Engine/FFI 分别用 `engine-{fixture}`/`ffi-{fixture}` 作为 case/workload，不依赖 raw 未声明的 workload。矩阵独立于观测声明，五轮及原始 scope、variant、metadata、identity 全部保留。离线 adapter 可冻结这些已观测 scope 的数值预算（observed-only，无余量）；此冻结不是未测 scope 的预算或验收：real-FFI 当前仅 Rust host process/owned copy，不含 Swift queue/layout；synthetic-layout 仅预置宽度纯值布局，不是真实 Swift/FFI 或 E2E。Swift memory 是逻辑 payload 下界，额外 payload/allocation 观测不得冒充 retained/RSS 的冻结门；suite RSS 须读真实 time 日志。真实 queue/layout、临时 allocator/cache 峰值与 paced E2E 未测部分仍为后续交付门，不能用三类别拼接或 baseline 自比较 PASS 替代。

**2026-10-08 修订（T1 swiftffi producer）**：新增第四个独立 producer `swiftffi`（Swift 真实 FFI：RustHostBridge 队列 → RustFFIBackend → `lx_host_process` → FrameSnapshot 复制 → 系统字体真实测宽布局），case 为 `swiftffi-{fixture}`（sample/homophones_128/homophones_4096），必需 operations 为 `warm_navigation`、`cold_publish`、`rebuild`、`memory`，每 case 100 warmup / 10000 samples / 5 rounds，suite RSS 读 `/usr/bin/time -l` 实际日志。**不含 `prefix_scan`**：首次含 prefix_scan、无 autoreleasepool 的运行 3600s 超时且 phys_footprint 达 21GB，4096 逐页前缀扫描估计约 15h；prefix 成本由 real-Engine 与 synthetic-layout 的 `prefix_scan` 覆盖，swiftffi 的 prefix 不构成冻结预算或验收依据。行布局只测 rowLimit=1 的单行窗口，打包测试 spacing 用 2pt（产品 16pt），对计时影响可忽略。可复核身份为提交 `9e27be4`，逐文件清单见 artifacts `source-manifest-9e27be4.json`；记录中未提交树指纹不可复现，只保留为原始数据。

本子合 main 的门为本子功能测试、真实 E2E、上述预算全部通过；**不是**完整 native B/D 通过。大目标的 native 图像/完整矩阵验收仍独立开放。

## 10. 隔离与审阅规则

- 实施双线：Swift 线仅 `apple/`；Rust 线仅 `core/`，含 `core/crates/ffi/cbindgen.toml` 与生成头 `core/crates/ffi/include/lingxi_track_a.h`。Swift 不手改生成 header，ABI 先统一后配套接入；借用/布局跨层测试不能省略。
- 未来 Cargo 经 `/tmp/lingxi-cargo.lock` 与 `/tmp/lingxi-cargo-guard.sh` 串行；`vm_stat` 实际 page_size×(free+inactive+speculative)≥4GiB 才启动。不是 free 单项，不并发重型 Cargo，不删数据/项目、不关闭应用、不收密码。
- 后续实施在独立 worktree，双线临时 integration branch 联调，不直接 main；验收并确认提交树/工作区无遗漏后才 `--ff-only` 合 main。当前文档工作不触碰 main/既存 NOTICE/旧截图 worktree。
- 文档自审以客观检查为准：证据等级/机器身份正确；所有源码与旧规格引用完整路径；ABI 数字/拒绝/借用一致；generation/cache/nav规则互不冲突；显示选择同锚；计划审批与已测结果分离。自审不是用户书面批准，不用永久“从未提交”口号代替状态证据。
- 当前未验收：SCIM 本次基线、用户 `]` 失败复现、installed build commit 匹配、完整 native 图像/矩阵、性能与内存记录、产品实现及功能/E2E结果。§7 已显式纳入 u32 选择闭环修复及容量拒绝规则，无隐式 65536 上限；其 Rust 接口必要变更已随本稿获书面批准，实施一并等待书面实施计划获用户批准。
