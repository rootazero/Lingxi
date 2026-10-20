# 核心调用延迟分位数（core / engine）

- 日期：2026-10-20
- 结论口径：**只测 `Engine` 内部调用**。不含 AppKit 事件到候选面板可见的完整路径，不含 Swift/FFI 宿主、云网络、本地模型、输入法安装与进程启动。**不构成 5ms/20ms 平台验收结论。**
- 测量脚本（唯一新增代码）：`core/crates/engine/examples/core_latency.rs`
- 分位数方法：nearest-rank（每个样本都参与排序，不用直方图近似、不丢离群点），warmup 200 次与采样分离，每次运行 2000 个样本/操作。
- 运行态：`--release`（`debug_assertions=false`，见下方 `CORE_LATENCY_ENV` 实测行）。

## 1. 环境（由探针实测打印，非推测）

```
CORE_LATENCY_ENV {"os":"macos","arch":"aarch64","macos_version":"27.0.1","macos_build":"26A434",
 "rustc":"rustc 1.96.0 (ac68faa20 2026-05-25)","hw_model":"Mac15,10",
 "cpu_brand":"Apple M3 Max","logical_cpus":14,"debug_assertions":false}
```

- 源码身份（快照，见 §6 关于并发修改的说明）：`git rev-parse HEAD` = `2f0d55127f54bd6a055a881af553a6529a1a3909`；被测 crate 工作区内容哈希（engine+pinyin+dict+lm+format+核心 assets 的 99 个受跟踪文件 `<sha256> <path>` 清单的 sha256）= `341d57cf25a9de433485b5d4141e7252bd05a3ce5ff2e08ea7d9ec8d6d6e8659`。
- 探针文件 sha256 = `f400e3c34fbb52755ffae61f45cdebaf9a5c50c425caea7eb7eccaa442d65c3a`；可执行文件 sha256 = `9d0e30ec21c18b702d8d5ec4d4dc9eb7ed9f51d1fb056e131b3c586a2883f225`。
- 夹具：`core/assets/sample/sample.tsv`（sha256 `a664878712310ecab404cef5aa02393ed180cd3b175036d87e2def1d01320f4f`，54 条）。

## 2. 复现命令

```bash
cd core
cargo build --release -p engine --example core_latency
./target/release/examples/core_latency          # 或 cargo run --release -p engine --example core_latency
```

输出为 `CORE_LATENCY_*` 前缀的 JSON 行（`PROTOCOL`/`ENV`/`SCOPE`/`FIXTURE`/`INIT`/每操作一行/`DONE`），可直接 diff 两次运行。
探针自身做硬校验，任何一项不满足就 `CORE_LATENCY_ERROR` + 退出码 1，绝不输出假数字：

- 合成夹具必须产出 4096 条候选（`synthetic_candidates_ni == 4096`），样例夹具候选数必须 > 0；
- L2 `prepare_correction` 必须成功（读音/文本核验不过即失败）；
- L2 `install_corrections` 必须成功且样本数等于 `SAMPLES`。

## 3. 夹具来源与"真实字典"结论（重要）

| 夹具 | 内容 | 标注 |
|---|---|---|
| `sample` | `core/assets/sample/sample.tsv`，54 条，仓库自带 | **真实代码路径 + 仓库内样例词库**（文件自述"只用于测试与 CLI 演示，不是产品词库"）；`nihao` 在该表下产出 5 条候选 |
| `homophones_4096` | 探针内合成 4096 条同音词（`ni`），权重递减 | **synthetic=true**：词条内容是合成的，只用来走真实候选装配路径并观察规模效应 |

**BLOCKER（未验证项）**：仓库内没有产品词库。证据：`.gitignore` 忽略 `*.lx`；`git ls-files` 只有 `core/assets/sample/sample.tsv` 与 `sample-bigram.tsv`；工作区无 `.lx` 文件。因此**生产词库规模下的延迟未被测量**，本文件的所有数字不得当作产品性能结论。同理，L2 提案的编辑脚本是合成的（`nihap` → `nihao`），但文本/读音必须命中真实词条（`你好` / `ni hao`），不混入伪造拼音。

## 4. 数据（ns；A/B = 安静机器两次运行，C = 同一二进制第三次运行，机器有背景负载）

| 操作 | 夹具 | synthetic | p50 A / B / C | p95 A / B / C | p99 A / B / C |
|---|---|---|---|---|---|
| `engine_key`（`handle` 最后一个键） | sample（54 条，5 候选） | false | 12292 / 12250 / 12792 | 14083 / 14500 / 25291 | 16208 / 15833 / 26000 |
| `engine_key`（`handle` 最后一个键） | homophones_4096（4096 候选） | true | 683792 / 687875 / 762125 | 793666 / 733625 / 848958 | 833834 / 754500 / 2476542 |
| `l1_candidates_full`（`candidates(0, usize::MAX)`） | sample | false | 4583 / 4625 / 4625 | 4875 / 4917 / 4875 | 5917 / 6083 / 6084 |
| `l1_candidates_full` | homophones_4096 | true | 651334 / 666083 / 727458 | 702375 / 711958 / 786583 | 725125 / 733583 / 835208 |
| `l1_page_first`（`candidates(0, 9)`） | sample | false | 4625 / 4709 / 4833 | 4958 / 4917 / 5042 | 5959 / 6083 / 6125 |
| `l1_page_navigation`（`candidates(mid, 9)`） | sample | false | 4625 / 4625 / 4834 | 4958 / 5792 / 5042 | 6000 / 6083 / 6125 |
| `l1_page_first`（`candidates(0, 9)`） | homophones_4096 | true | — / — / 737959 | — / — / 795375 | — / — / 892500 |
| `l2_validator_prepare`（`prepare_correction`） | sample | false | 1292 / 1250 / 1416 | 1625 / 1583 / 2459 | 1750 / 1708 / 2667 |
| `l2_install_commit`（`install_corrections(vec![prepared])`） | sample | false | 125 / 84 / 125 | 125 / 125 / 209 | 167 / 125 / 542 |

冷启动/初始化（与稳态分位数分开，5 轮逐步列出，**不做分位数外推**）：

```
# 运行 A / B / C 各一行（同二进制，5 轮）
CORE_LATENCY_INIT {"op":"engine_new_from_tsv","fixture":"sample","rounds":5,"each_ms":[0.022,0.015,0.016,0.014,0.014],"note":"cold open+parse+construct, not a quantile claim"}
CORE_LATENCY_INIT {"op":"engine_new_from_tsv","fixture":"sample","rounds":5,"each_ms":[0.022,0.015,0.018,0.014,0.015],"note":"cold open+parse+construct, not a quantile claim"}
CORE_LATENCY_INIT {"op":"engine_new_from_tsv","fixture":"sample","rounds":5,"each_ms":[0.020,0.014,0.014,0.015,0.013],"note":"cold open+parse+construct, not a quantile claim"}
```

分页/导航在样例夹具上是 9 条候选，`sample` 全表只有 5 条，故 `candidates(0,9)` 与 `candidates(mid,9)` 都等价全表。

## 5. 诊断（瓶颈定位）

### H1 — 候选列表每次调用整表重建，分页没有缓存（可信度：高，直接证据）

位置：`core/crates/engine/src/engine.rs:369-376`（`candidates(offset, limit)`；代码注释自述"每次重算全表再切片（缓存留给分期 5）"）→ `core/crates/engine/src/engine.rs:426-436`（`candidate_list()`）。

证据：

- 样例夹具：`candidates(0, 9)` p50 4625–4833ns ≈ `candidates(0, usize::MAX)` p50 4583–4625ns（差 < 5%）。
- 合成 4096 夹具：只取 **9 条**首页 p50 **737959ns** ≈ 全表 4096 条 p50 **727458ns**（比值 1.014）。取 9 条与取 4096 条代价相同 ⇒ 成本由**候选总数**决定，不由页大小决定；每次翻页/导航都是一次完整重算。
- `l1_page_navigation` 与 `l1_page_first` 在样例夹具上完全同档（4625/4625ns A，4834/4834ns C）⇒ offset 不影响成本，没有按需生成。

### H2 — 按键延迟的主要构成在候选装配（大候选表）与 lattice/句子计算（小词库）之间转移（可信度：中高，差值证据）

位置同上：`handle`（`core/crates/engine/src/engine.rs:303`）内部走 `candidate_list()`；`candidate_list()` 依次做 `sentences()` → `rank()` + `completions()` → `merge()` → `assemble()`。

证据（p50 A/B）：

- 54 条样例：`engine_key` 12250–12292ns，而候选装配 4583–4625ns ⇒ 装配占约 **37%**，其余约 **7.7µs（63%）** 在装配之外（lattice/DP/句子路径）。
- 4096 合成表：`engine_key` 683792–687875ns，`l1_candidates_full` 651334–666083ns ⇒ 装配占约 **97%**，frame 包装增量约 **22–32µs（约 3–5%）**。
- 结论方向：候选数越多，越被 `candidate_list()` 的单次全量装配支配；候选数少时反而被固定开销（lattice/句子）支配。

### H3 — L2 核验/登记在当前规模下不是瓶颈（可信度：高；安装耗时受计时器量化限制）

位置：`core/crates/engine/src/engine.rs:185`（`prepare_correction`）、`core/crates/engine/src/engine.rs:200`（`install_corrections`）、`core/crates/engine/src/engine.rs:209`（`stage_corrections`）。

证据：

- `l2_validator_prepare` p99 1708–1750ns（A/B），中位 1250–1292ns：本地四步核验（键串绑定、容量、编辑脚本重放、受限 DP + 词典读音）在微秒以内。
- `l2_install_commit` p50 84–125ns、p99 125–167ns（A/B）；该量级已接近 `Instant` 的量化步长，**只能读作上界**，不应解读成精确值（C 次 p99 542ns 同样落在噪声区间）。计时区间含 `vec![prepared]` 的一次分配与外层返回的 `Vec<CorrectionToken>`，两部分都已在读数内。

### 尚未验证的假设（明确未测量，仅提出可复现实验）

1. 把 `EngineConfig::max_candidates` 调到 9 再跑 4096 合成夹具：若 `engine_key` p50 掉到微秒级，说明成本在 `assemble()` 的全量物化；若仍约 700µs，说明成本在 `rank()`/`sentences()`（上游于候选截断）。
2. 用递增键长（1→4 键，同一夹具）测 `l1_candidates_full` 与 `engine_key` 的斜率，区分 lattice 构建成本与装配成本。
3. `l2_install_commit` 改为一次安装 K 个 proposal 再除以 K，绕开 `Instant` 量化，得到可信的 install 单次成本。

## 6. 未验证 / 不适用（读数字前必须看）

- **未测**：AppKit 事件 → 候选面板可见的完整路径；Swift/FFI 宿主（`core/crates/ffi`、`apple/macos`）；云网络；本地模型；输入法安装与进程启动；多线程/主线程调度与帧同步。
- **未验证**：生产词库规模（见 §3 BLOCKER）；L2 的真实云端提案分布；`release` 之外的构建配置；其它 macOS/CPU 组合。
- **不得引用为验收**：本文件的 5ms/20ms 平台验收**未通过也未测量**。仓库内另有独立的预算夹具 `core/crates/engine/tests/l1_track_a_p99.rs`（64 候选/音节、30 起点 × 3 轮、p99 ≤ 5ms）与 `core/crates/engine/tests/navigation_perf.rs`（需要 `NAV_*` 环境身份、3 夹具 × 5 操作 × 5 轮 × 10000 样本），本次**未修改、未运行**它们；本探针只复用其口径约定（nearest-rank 分位数、warmup 与采样分离、身份校验）。
- **运行间波动**：同一二进制四次运行的 p99 差异明显（C 次 `engine_key`/sample p99 26.0µs vs A/B 15.8–16.2µs；C 次 4096 夹具 p99 2.48ms vs A/B 0.75–0.83ms），C 次期间机器有背景负载（并发 `cargo` 构建/其它 agent）。安静条件下的第 4 次运行复现了 A/B 档位：sample `engine_key` p50 12375 / p99 16000ns，4096 `engine_key` p50 724250 / p99 804375ns，4096 的 9 条首页 p50 702875 / p99 787000ns。因此：p50 用 A/B 读数，p99 必须多次运行取分布，单次 p99 不可作为回归门限。
- 并发修改说明：测量时 `core/crates/engine`、`core/crates/pinyin` 存在其它并行任务的未提交改动（`git diff --stat` = 6 文件 +306/−2），上面的源码身份哈希是该时刻的快照；重跑若源码已变，数字需重新建立对应关系。

## 7. 变更文件

- 新增 `core/crates/engine/examples/core_latency.rs`（独立探针，不依赖 `testkit` feature，无新增依赖）。
- 新增本文件 `docs/superpowers/verification/2026-10-20-core-latency.md`。
- 未修改任何实现文件、`Cargo.toml`、既有测试或测试配置。
