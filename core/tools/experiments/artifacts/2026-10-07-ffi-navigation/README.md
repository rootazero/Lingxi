# FFI navigation probe 原始证据

本目录仅保存测试探针证据，不是冻结 baseline/budget，不替代 Swift/layout/prefix/expand 或完整 E2E。未修改 runner、Swift、production 或 spec。

## 最终有效测量

- 源基座 / 实测 `source_commit`：`7abf57a40b68689abd81922d7274ed3f90f1dda3`；这是测量前 HEAD，包含未提交探针的身份由下述源码哈希补全，不能改写成产物提交 hash。
- `source_tree_sha256`：`52ecda447b49888db3614d7854d523533b872184267d0ecfcaa559e29312926f`。
- `core/crates/ffi/tests/navigation_perf.rs` SHA256：`ad91896f05c91c7aa29278c1d44553989f2cf1c13fec22e5c834161e953710b3`。
- `full.log` SHA256：`bd780d8f414d6eb0d361d7980d5bf5e1dcf8dc7b544378eb88a86b1d62738e9f`。
- source tree 指纹输入为排序去重的 tracked `core/**/*.rs`、`Cargo.toml`、`Cargo.lock`，另显式包含探针；每项 `path + NUL + SHA256(file) + LF`，再 SHA256。不包含本目录日志或说明。
- 最终 focused：3 passed、0 failed、1 ignored，无编译警告；最终 ignored：1 passed、0 failed、3 filtered out，715.07s。
- 严格行首 `NAV_PERF ` 解析得到60条唯一记录：3 cases ×4 operations ×5 rounds；每条100实际 warmups、10000实际 samples，总计6000 /600000。所有 timing/intercall p50/p95/p99 均正值且有序；memory operation 的 timing 为 null。
- `actual_total`：sample=6、homophones_128=128、homophones_4096=4096。通过既有 kind7 到末页的实际 publication 独立读取，不用 TSV count 代填。
- 每轮新建 fixture / 每 operation 新建 Host；五轮仍在同一测试进程，不是五个独立 RSS 进程。

## 命令

cwd 为 worktree 的 `core/`，每条通过共享 guard 和排他锁：

```sh
/tmp/lingxi-cargo-guard.sh cargo test -p ffi --test navigation_perf --release -- --test-threads=1 --nocapture
/tmp/lingxi-cargo-guard.sh cargo test -p ffi --test navigation_perf --release -- --ignored --nocapture --test-threads=1
```

最终 focused guard=5.76GiB；最终 full guard=5.86GiB；均通过4GiB门禁。`focused-final-green.log` / `full.log` 保留完整 stdout+stderr，未改写数据。

## metadata 与范围

实测 rustc 1.96.0 (ac68faa20 2026-05-25)、cargo 1.96.0 (30a34c682 2026-05-25)、Apple Swift 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)，macOS 27.0.1 /26A434，Mac16,10 /arm64，release、page_size=1。字体/尺寸/width/scale 为 null。每个发送事件 now_ms 加10，逻辑100Hz、budget_cycle_ms=10；burst 不 sleep，不声称墙钟持续100Hz。`event_now_ms=null` 表示各事件时间不同，非无注入。observed_intercall_ns 是样本操作起点间隔：cold 含准备输入，rebuild 内可含多个事件，不是每个 ABI 事件的实测间隔。

- warm_navigation：既有 kind7 导航+真实帧发布+消费端深复制；无 Swift 队列/布局。
- cold_publish：每样本 Reset/输入/Backspace 准备在 timed 区外；仅末键 process+发布+深复制计时。
- rebuild：Reset+完整输入+发布+深复制；不测 learner 快照。
- memory：kind7 delta=0 发布，allocator 捕捉既有 host 全表物化临时对象，消费端只保留发布的一页；不是全表 FFI query 或布局峰值。
- RSS：Darwin getrusage 进程累计 high-water，最终最大7520256 bytes；不能当每case独立峰值或 phys_footprint。
- retained_bytes：消费端 snapshot 的 Vec capacity 请求字节，不含 opaque Host/栈/mmap/容器本体。
- peak_allocated_bytes：单次操作前 live requested-layout 之上的临时峰值，包括 host 全表物化；realloc 旧新请求并存为保守上界，不是 malloc 物理用量。allocation_calls/allocated_bytes 为10000样本累计。allocator instrumentation 给所有 timing 带来开销。
- 附加字段 peak_allocated_bytes/allocation_calls/allocated_bytes/observed_intercall_ns 保留原提议；是否由汇总 runner 接受归父控制器，不修改 runner。

## 最终五轮最大 p99（ns；不是冻结阈值）

| case | warm_navigation | cold_publish | rebuild | memory peak_allocated_bytes | retained_bytes |
|---|---:|---:|---:|---:|---:|
| sample | 12041 | 15458 | 34709 | 3253 | 78 |
| homophones_128 | 73625 | 70250 | 129000 | 33882 | 81 |
| homophones_4096 | 1936375 | 1801458 | 7542167 | 1049690 | 81 |

4096 rebuild 的真实最大 p99 为7.542167ms，保留该慢轮，不删样本、不加预算余量；FFI多事件 rebuild 与 Engine单键5ms门不是同一指标。

## 历史与修正

`history/` 原样保存此前 RED、资源门禁、等待及失败 GREEN 日志；不是有效 baseline。此前 total<count 断言及 unwind Drop 问题已有仅测试修正。`focused-initial-green.log` 是本次立即执行的真实 GREEN；`focused-logical-clock-green.log` 为修正原 now_ms=0 后的 GREEN。`format-resume.log` 记录仅此测试的 guarded rustfmt。

`full-initial-envelope.log`：首个完整矩阵真实通过，713.17s，source_tree=`c102d86aab460a9f7a7713568516182d8b02a4fdc9f84102d50858a10e2f57cf`；但首条与 libtest 测试名连行，严格前缀仅59条，因此不当有效汇总输入。仅加测试开头换行，重跑最终 focused 与完整矩阵；最终 `full.log` 60条完整，无补造或移植首条数据。

本 probe 子交付完成；Task 1 的 Swift/layout/prefix/expand、跨lane同scope比较、review/集成和冻结预算仍归父控制器，未宣称完成。
