# T3 最终定点修复报告

## 身份与范围

- 工作树：`/Volumes/TBU4/Workspace/Lingxi-nav-t3`；分支：`impl/macos-nav-t3`。
- 修复起点：`916dc0420bebf240214969d3d54ea5a93c66a065`。
- 本报告随独立提交 `fix: reuse candidate cache for navigation and preserve exact tail window` 交付；未操作 main 或其他 worktree。
- 已完整读取 approved plan Task 3、导航 spec（尤其 §4、§5.2）、当前 host 与 host tests，按两条 Important 修复；不是 T4 实施。

## 根因与实现

1. `publish()` 调 `Engine::frame()` 会重新执行 `candidate_list()`；旧 `candidate_materialization_count` 只数 `ensure_candidates()`，看不见旁路重算。
   - 保存最近输入 Frame 的拥有型 `preedit` 与 `truncated`，不保存 candidate ID 或 commit；Reset 清空这些字段。
   - 导航/refresh/维护展示构造不带 commit 的 Frame，实时读取 `Engine::persist_hint()`，候选继续完全由唯一 `publish_frame()` 从完整 cache 取窗。
   - preedit 可复用的依据：现有 Engine persist 不改 composition，maintain 在非空 composition 时 Deferred；二者仍照常在 mutator 前失效完整候选 cache。保留 last_commit 原有 Escape/Reset 语义，不另建 publisher 或组成状态机。
2. selection 的按页整除对齐和 page 的 `total-page` 上界会破坏合法 exact-tail start，甚至 `MovePage(0)` 从90回拉55并推进 generation。
   - selection 在窗内保留 exact start；出窗仅最小滚动；旧非法 start 修至合法候选范围。
   - page 继续按配置 `page_size × delta` 移动，不对齐；起点范围为 `[0,total-1]`，而非 `[0,total-page]`；highlight 修回实际展示窗。
   - total=100/page=45：selection 95→96 保持 start=90/count=10；page 90→45→90，delta0保持90；向前越界钳至99，再向前不变。
   - 旧 publisher 测试把 total=97/page=45/delta2 断言成 start=52，本身沿用被否决的回拉规则；现按 exact-start 契约断言 start=90/count=7，而非放宽断言。

## RED → GREEN

新增测试位于 `core/crates/ffi/src/host/tests/navigation_regressions.rs`，使用原 host helpers 和候选 override，未改 Engine 产品代码。

先添加三项测试，再运行以下命令（生产修复尚未写入）：

```sh
cd /Volumes/TBU4/Workspace/Lingxi-nav-t3/core
/tmp/lingxi-cargo-guard.sh cargo test -p ffi --lib navigation_regressions -- --nocapture --test-threads=1
```

结果 exit=101，**0通过/3失败**，不是编译错误：
- warm refresh：实际候选评分调用11，期望0。测试挂无副作用 `Learner` 评分探针，先确认真实 `Engine::candidates()` 会触发探针；同时确认 FFI materialization 计数不变，证明旧计数存在盲点。
- selection：实际 `(start,highlight,count)=(55,96,45)`，期望 `(90,96,10)`。
- page delta0：实际 `(start,highlight,generation)=(55,96,1)`，期望 `(90,96,0)`。

实现后原三项全绿；再补展示字段语义回归、非对齐起点、出窗/边界与反向导航断言，最终定点 **4通过/0失败**。展示字段回归对比真实 Engine Frame，覆盖 pending/raw、truncated、维护、persist、无 commit 重放、Escape 保留 last_commit、Reset 清记忆、persist_hint 1→0。

## 全量验证

所有 Cargo 命令均从本 worktree 的 `core/` 经 `/tmp/lingxi-cargo-guard.sh` 执行，排他锁生效，估算约7.48–7.65 GiB，均超过4 GiB；没有资源重试、purge 或 kill。

| 命令（均有 guard 前缀） | 结果 |
|---|---|
| `cargo test -p ffi` | exit0；80通过、0失败、1忽略 |
| `cargo test -p engine` | exit0；189通过、0失败、1忽略 |
| `cargo fmt --all` | exit0 |
| `cargo fmt --all --check` | exit0 |
| `cargo clippy -p ffi --lib -- -D warnings` | exit0 |
| `cargo test -p ffi --lib navigation_regressions -- --test-threads=1` | exit0；4通过、0失败 |

两个 ignored 均为既有 navigation performance 测量，未运行性能 after，也不声称已通过性能预算。未运行全 targets clippy，不改已有 T1 `navigation_perf` lint，不以 lib-only 结果冒充全 targets 通过。

## 日志与 SHA-256

日志保存在本 worktree `.local/t3/`（本地忽略，不打包进提交）。原 `.local` 初始为 untracked；仅新建 `.local/.gitignore`（内容 `*`）让运行证据留本地且不污染工作树。

| 日志 | SHA-256 |
|---|---|
| `final-fix-red-serial.log` | `594f4c839d4db0eed5f448f9957e7f95dd06b7c3f8d8563d0de8d1d2d8e0bd20` |
| `final-fix-green-final.log` | `e9afd46004fc140363a549ff01e00a28351183bac583684537d53fd097b4e88a` |
| `final-fix-ffi.log` | `8fd9a6ccb49fed72f53856edd67438e9e669ecd43aa7016f27c348a666e27537` |
| `final-fix-engine.log` | `4d286002052d6cd9d29e3a3e64160cfe878f4a7822b6de5ed0ba37e4f34616e8` |
| `final-fix-fmt.log` | `f8f4f0c10fe6ac5ff442e2b733a7ae1c6b9ce46128fc0f5e37a0aff231feb9b6` |
| `final-fix-fmt-check.log` | `5219337b98daffa923de34c48d3a8e026f65925e34327619ea89601cbd407f50` |
| `final-fix-clippy-lib.log` | `134f8a9202f905e1f34e753791fa4d3d685cb49683b205671033b53867cccfad` |

## 精确边界/偏差

- 未改 T4 的 ABI、slice、set_view、view_limit、decode、生成头；未改 Swift 或 Engine API/算法。
- 冷输入路径仍是现有 `Engine::handle()` 后 `ensure_candidates()`；本次消除的是 warm navigation/refresh（并包括维护展示）的额外 `Engine::frame()` 重算，不宣称整个冷输入只物化一次。
- 新增两项私有拥有型展示字段及独立 cfg(test) 子模块，是为保持 Engine API 不变；不是新增候选缓存或第二 publisher。
- 报告写在本 worktree 的 SDD 目录随提交交付，未直接修改其他 integration worktree；集成方可随本提交接入。
