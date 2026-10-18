# Track B 候选闭环完整性复核

> **〔2026-10-18 覆盖声明（Task 0 文档同步）〕** 本复核保留历史审计事实；其中“生成式续写仍是独立对象”、旧候选排序和旧 Track B 语义已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md` §16 覆盖。当前实现必须遵守新 spec；不冲突的 latest-wins、失败回退、资源上限和安全约束继续有效。


日期：2026-10-14

## 目标与边界

目标是让现有 L1 → Rust Scheduler → FFI → Swift Provider → 排序安装 → 候选发布闭环可靠运行，而不是复制 qingjian 的 GPL 实现或另建 AI 引擎。

本轮按现有 `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` 实施缺陷修复，不改变候选/续写产品语义、公共 C ABI、模型路由与隐私规则。AI 不进入 Track A 同步路径；生成式续写仍是独立对象，不能以空格隐式接受。

## 参考设计与差距

| 维度 | qingjian 可借鉴的模式 | Lingxi 当前实现与本轮结论 |
|---|---|---|
| 调度 | latest-wins、防抖、非阻塞提交/轮询 | 已有唯一 Rust Scheduler、宿主注入时间与 generation，优先修接线而不是再造调度器 |
| 候选排序 | 对引擎候选进行上下文打分 | 已有完整排列、stable ID、候选 revision 与安装闸门；不得绕过拼音约束生成候选 |
| 补充文本 | 整句/云端补全与合法性检查 | 独立 Continuation、anchor 与 nonce；不混入 Candidate 列表 |
| 过期结果 | sequence/latest-wins | 已有 session、activation、revision、deadline、nonce 等检查；失败应保持 L1 |
| 资源上限 | 限制上下文和输出 | 超过 512 个候选时应在文本解析前跳过全表排序，同时保留独立合法 anchor |
| 发布回退 | AI 失败不影响正常输入 | install 与 UI 发布是两个阶段；只清 AI 状态不能撤销 Rust 已安装的选择映射 |

参考仓库为 `/Volumes/TBU4/Github/qingjian`，提交 `4a3e963dfe299126574bfe3c370ff70a3f85ee77`。已读取其 `graphify-out/graph.json`（9040 个节点、17104 条边，`built_at_commit` 与该提交一致），沿图定位并回到源码核对：

- `crates/qingjian-predict/src/worker.rs:94`：窗口内持续收到新请求时只保留最后一个。
- `crates/qingjian-predict/src/cloud_predictor.rs:65`：submit/poll 分离，poll 不阻塞输入侧。
- `crates/qingjian-core/src/sentence/scorer.rs:3`：scorer trait 及可选的按键生成整句能力。

qingjian 的直接整句生成接口不能原样映射为 Lingxi 自动追加候选：Lingxi 的 Track B 排序必须保持 L1 完整候选集合和拼音约束；生成式文本继续使用独立 Continuation/显式 Track C。

qingjian 只用于设计学习，没有复制代码、引入依赖或导入其数据。Rust 不联网、不读时钟、不起线程，因此没有采用 Tokio/Rayon 跨越既有边界的方案。

## 两项证据驱动修复

### 超限 wake 的无效全表解析

`core/crates/ffi/src/ai_host/wake.rs` 原先在检查候选数量前构造全表 `Vec<&str>`。513 条候选已必然跳过 ranking，却仍调用文本 resolver 513 次并分配全表引用数组。这不是全量 owned 文本复制。

修复：在解析前检查数量；超限时只解析独立 anchor 所需的首候选。保留真实 `total_count`、`snapshot=None`、stable ID 单调分配和正常小表完整 snapshot 语义，不截断候选表。

回归测试使用计数 closure：原实现解析 513 次，期望 1 次；修复后仅解析首候选。

### 排序安装成功、宿主发布失败后的选择不一致

真实 Swift → Rust 测试复现：原 L1 首选是“你”，AI 反向排序安装后，模拟候选发布失败；下一次空格却提交“泥”。原因是 AI Reset 只关闭 cohort，Rust 的 `display_to_base` 仍指向已安装排序。

验收要求沿用契约 §11.3：终态关闭 cohort；恢复当前 L1 的候选/选择一致性；保留正在输入的 composition；不自动重试，不重放 commit。不能用 Engine reset/escape 清空拼音来掩盖问题。拒收的外来/过期事件不能撤销当前有效排序。

## 实施与验收

发布失败使用既有 `Reset(PublicationFailed)` 事件：FFI 与 Runtime 复用同一个接收 guard，仅对被接收的事件撤销已安装映射。撤销清候选/切片缓存并推进身份，不重置 Engine。Swift 随后用纯展示刷新帧恢复面板和提交闸门，无法刷新时隐藏旧可点击视图。几何预检失败也关闭 cohort 并执行同样恢复，避免上一轮安装视图遗留。

补充测试覆盖：正常恢复、空格与数字选择、已选前缀/剩余拼音、旧 Frame/ack 失效、重复终态幂等、foreign host/倒退时间拒收、没有安装时保留用户导航、几何失败时上一轮安装视图恢复、Swift 恢复失败隐藏、Provider 在途期间安全策略先变化且尚无输入事件时不得重新展示候选。

独立只读审查发现恢复路径可能绕过安全输入预检，已在生产 `trackBPublish` 的显示/导航修改前重查当前安全策略；拒绝后隐藏旧候选而不清 composition。补充 fake 场景后，审查确认该阻断已消除。此证据仍不替代 native IMK 实机验收。

实际执行：

- `cargo fmt --all -- --check`：通过。
- `cargo test -p ai -p ffi`：通过；保留 1 项既有 ignored 测试。
- `cargo build -p ffi`：通过；Swift 使用该 worktree 的新 debug 静态库，不复用旧库掩盖问题。
- `cargo clippy -p ai --all-targets -- -D warnings`：通过。
- `cargo clippy -p ffi --lib --test ai_host_install -- -D warnings`：通过。
- `LINGXI_FFI_ARCHIVE=<worktree>/core/target/debug/libffi.a swift test`：439 项执行，433 项通过，6 项按既有门禁跳过，0 失败。
- `git diff --check`：通过。

Swift 跳过项为 native Foundation Models 质量、像素渲染校准、release archive 导航符号、两项 gated 导航性能测量及需 `LINGXI_T7_DICT` 的额外切片固定件测试；不把它们报告为通过。

所有最终 Cargo 命令在 `core/` 下，外层持有 `/tmp/lingxi-cargo.lock`，内层经 `/tmp/lingxi-cargo-guard.sh` 的共享锁与至少 4 GiB 可用页内存门禁。

扩大到 `cargo clippy -p ai -p ffi --all-targets -- -D warnings` 未通过：未修改的 `core/crates/ffi/tests/navigation_perf.rs:509,532,601,650,654` 触发 `needless_return`、`manual_is_multiple_of`、`too_many_arguments`、`assertions_on_constants`。本轮不夹带导航 benchmark 重构；上述针对实际变更的严格检查通过，但不声称全 target Clippy 通过。

## 设计取舍

- 保留既有 Scheduler、Provider 与 FFI 接缝，减少平行状态和协议变更成本。
- 超限时仍整体跳过 AI 排序，不能宣称所有规模的候选表均有 AI 重排；提高上限需另做预算设计与评测。
- UI 发布失败需同时处理 Rust 选择映射和 Swift 展示镜像，不能只做 UI 隐藏或只关闭 AI cohort。
- 本轮机械计数与 mock/真实 FFI 测试只证明资源行为和接线正确，不证明真实模型语言质量提升。

## 未纳入本轮

- 不将生成式文本直接注入 L1 候选列表；这属于需要单独设计的产品语义变更。
- 不改变默认关闭的 AI 配置，不绕过用户对模型/网络的授权。
- 不运行需单独授权的 native Foundation Models 质量测试，不发云端请求。
- 不处理性能测试中的既存 deprecated `font` 警告及通知测试的 captured-var 并发警告。
- 不进行 iOS 实现、模型训练、词库替换或整个 workspace 的架构重写。
- 没有重新生成语义图谱；Lingxi 主 checkout/worktree 未找到 `graphify-out/graph.json`，因此本项目接线以源码和契约验证；参考项目使用了既有图谱，不修改其文件。
- 不把测试中的 FakePublisher/Provider 结果称为真实 IMK 跨应用或 native 模型验收；TextEdit、Terminal、Xcode、Safari 的真实候选窗/光标行为仍需单独验证。
