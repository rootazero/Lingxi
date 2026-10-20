# 安装词库（真实 `base.lx`）FFI 调用延迟分位数

- 日期：2026-10-20
- 结论口径：**只测 Rust FFI 入口的调用耗时**（`lx_host_create` / `lx_host_process` / `lx_host_query_slice`）。**不含** AppKit 事件分发 → 候选面板可见的端到端 IME 路径，不含 Swift 宿主、输入法进程启动、系统按键事件注入、候选面板渲染、云网络、本地模型推理。**不构成 5ms/20ms 平台验收结论，也不代表模型延迟或端到端可见延迟。**
- 词库：本机真实部署词库 `~/Library/Application Support/Lingxi/dict/base.lx`（**只读**，未修改、未复制进仓库）。
- 测量脚本（本任务唯一新增代码）：`core/crates/ffi/examples/installed_dictionary_latency.rs`。
- 原始日志：`/tmp/lingxi-installed-dict-latency.log`（33 行 `INSTDICT_LATENCY_*` JSON，27 条 `OP` 记录，0 条 `SKIP`）。
- 分位数方法：**nearest-rank**（每个样本都参与排序，不用直方图近似、不丢离群点），warmup 200 次与采样 2000 次分离，每个 (方案, 词, 算子) 组合都是 2000 个样本。

## 1. 环境（探针实测打印）

```
INSTDICT_LATENCY_ENV {"os":"macos","arch":"aarch64","macos_version":"27.0.1","macos_build":"26A434",
 "hw_model":"Mac15,10","cpu_brand":"Apple M3 Max","logical_cpus":14,
 "rustc":"rustc 1.96.0 (ac68faa20 2026-05-25)","profile":"release","debug_assertions":false}
```

```
INSTDICT_LATENCY_FIXTURE {"dict_path":"/Users/zouguojun/Library/Application Support/Lingxi/dict/base.lx",
 "size_bytes":54856656,"sha256":"e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b",
 "mtime_unix":1791298712,"format":"lx container (mmap)","read_only":true,"learn_dir":null,
 "jianpin_enabled":1,"page_size":9,"scheme_matrix":["quanpin","ziranma","sogou"]}
```

- 词库 54,856,656 字节（52.3 MiB），SHA-256 见上；探针只输出这几个元数据字段，**不输出词库内容**。
- 探针自建独立 `LxHost`：`learn_dir` 为空 → 无学习器、不写任何文件；不触碰 `AiHost` 状态、无网络；不读取用户配置/凭据。
- 工作区 `git rev-parse HEAD` = `2f0d55127f54bd6a055a881af553a6529a1a3909`（另有其它并行任务的未提交改动，与本探针无关）。

## 2. 复现命令

```bash
cd core
cargo build --release -p ffi --example installed_dictionary_latency
LINGXI_INSTALLED_DICT="$HOME/Library/Application Support/Lingxi/dict/base.lx" \
  ./target/release/examples/installed_dictionary_latency \
    --warmup 200 --samples 2000 --init-rounds 5 | tee /tmp/lingxi-installed-dict-latency.log
```

本次运行：单次全量 **56.0s wall**（`user 53.4s`），退出码 0。参数默认值即 200 / 2000 / 5，可用 `--samples` / `--warmup` / `--init-rounds` 覆盖。

探针硬失败（任何 status 非 `OK`、帧为空、切片为空）打印 `INSTDICT_LATENCY_ERROR` 并以退出码 1 结束，不输出假数字。

## 3. 测量口径

每个样本的可比性由探针保证：

| 步骤 | 是否计时 |
|---|---|
| `LX_EV_RESET`（清组成、窗口/高亮归零、`engine.reset()`） | 否 |
| 前缀按键（除最后一键外的全部键） | 否 |
| 被测调用（单次 FFI 调用或整串键入） | **是** |
| 读帧字段 / 读切片结果 | 否 |

算子：

| 算子 | 被测区间 | 说明 |
|---|---|---|
| `key_tail_char` | 最后一键的 `lx_host_process(LX_EV_CHAR)` | 组成已预热到前缀，量"每键"成本 |
| `typing_full` | 从空组成键入整串的全部 `lx_host_process(LX_EV_CHAR)` | 一次完整输入（reset 之后）的按键总成本 |
| `key_backspace` | 整串键入后单次 `LX_EV_BACKSPACE` | 退格重算成本 |
| `l1_first_page_query` | 单次 `lx_host_query_slice(start=0, limit=9)` | 宿主取首页候选文本（含拷贝 9 条文本） |
| `l1_next_page_nav` | 单次 `lx_host_process(LX_EV_MOVE_PAGE, delta=+1)` | 翻页窗口位移 |

方案 × 词条矩阵（按键串由引擎同一张键位表编码得出，非手写猜测）：全拼 `quanpin` 跑全部 5 个算子；双拼 `ziranma` / `sogou` 跑 `key_tail_char` + `l1_first_page_query`（2 个算子）。

| 词 | 全拼 | 自然码 | 搜狗双拼 |
|---|---|---|---|
| 你好 | `nihao` | `nihk` | `nihk` |
| 飞翔 | `feixiang` | `fzxd` | `fzxd` |
| 组织 | `zuzhi` | `zuvi` | `zuvi` |

## 4. 冷启动（与稳态分位数分开，5 轮逐步列出，**不做分位数外推**）

```
INSTDICT_LATENCY_INIT {"op":"lx_host_create","dict_size_bytes":54856656,"rounds":5,
 "each_ms":[3.73,3.744,3.727,3.758,3.637],
 "note":"cold open+mmap+parse+Engine::new per round; first round may include page-cache misses; not a quantile claim"}
```

52.3 MiB 词库上单次宿主建立（打开 + mmap + 解析 + `Engine::new`）**3.64–3.76 ms**，5 轮离散度很小（第 1 轮未出现明显 page-cache 惩罚，说明文件已在页缓存中）。这是**进程内建宿主**的成本，不含进程启动与 Swift 侧初始化。

## 5. 稳态分位数（ns → µs；nearest-rank，2000 样本/格）

### 5.1 全拼（`quanpin`，jianpin 开）

| 词 / 按键 | 算子 | 候选总数 | 首页条数 | has_more | p50 | p95 | p99 | min / max | mean |
|---|---|---|---|---|---|---|---|---|---|
| 你好 `nihao` | `key_tail_char` | 213 | 9 | 1 | **156.04 µs** | 178.96 | 206.12 | 141.75 / 271.46 | 159.10 |
| 你好 `nihao` | `typing_full` | 213 | 9 | 1 | **676.75 µs** | 772.96 | 853.88 | 633.62 / 2295.83 | 687.99 |
| 你好 `nihao` | `key_backspace` | 213 | 9 | 1 | **104.54 µs** | 161.79 | 266.42 | 96.88 / 437.46 | 113.50 |
| 你好 `nihao` | `l1_first_page_query` | 213 | 9 | 1 | **0.25 µs** | 0.58 | 1.04 | 0.17 / 4.00 | 0.28 |
| 你好 `nihao` | `l1_next_page_nav` | 213 | 9 | 1 | **0.42 µs** | 0.58 | 1.04 | 0.29 / 7.29 | 0.43 |
| 飞翔 `feixiang` | `key_tail_char` | 288 | 9 | 1 | **304.42 µs** | 387.08 | 454.38 | 284.67 / 613.12 | 313.61 |
| 飞翔 `feixiang` | `typing_full` | 288 | 9 | 1 | **1606.88 µs** | 1773.83 | 1881.29 | 1489.75 / 2003.83 | 1612.39 |
| 飞翔 `feixiang` | `key_backspace` | 288 | 9 | 1 | **160.58 µs** | 187.08 | 264.58 | 153.04 / 6126.12 | 172.97 |
| 飞翔 `feixiang` | `l1_first_page_query` | 288 | 9 | 1 | **0.29 µs** | 0.75 | 1.79 | 0.17 / 4.00 | 0.38 |
| 飞翔 `feixiang` | `l1_next_page_nav` | 288 | 9 | 1 | **0.42 µs** | 0.75 | 1.17 | 0.33 / 5.54 | 0.48 |
| 组织 `zuzhi` | `key_tail_char` | 715 | 9 | 1 | **297.46 µs** | 341.04 | 396.79 | 282.58 / 466.75 | 303.65 |
| 组织 `zuzhi` | `typing_full` | 715 | 9 | 1 | **1604.50 µs** | 1754.04 | 1833.46 | 1490.92 / 2028.00 | 1609.57 |
| 组织 `zuzhi` | `key_backspace` | 715 | 9 | 1 | **268.92 µs** | 306.58 | 387.33 | 253.62 / 14596.58 | 297.88 |
| 组织 `zuzhi` | `l1_first_page_query` | 715 | 9 | 1 | **0.25 µs** | 0.67 | 1.29 | 0.17 / 8.62 | 0.32 |
| 组织 `zuzhi` | `l1_next_page_nav` | 715 | 9 | 1 | **0.42 µs** | 0.96 | 1.46 | 0.33 / 6.21 | 0.51 |

### 5.2 双拼（`ziranma` / `sogou`，jianpin 开）

| 方案 | 词 / 按键 | 算子 | 候选总数 | p50 | p95 | p99 | min / max | mean |
|---|---|---|---|---|---|---|---|---|
| ziranma | 你好 `nihk` | `key_tail_char` | 35 | **56.92 µs** | 68.75 | 81.21 | 54.75 / 140.75 | 58.93 |
| ziranma | 你好 `nihk` | `l1_first_page_query` | 35 | **0.21 µs** | 0.33 | 0.67 | 0.17 / 5.04 | 0.22 |
| ziranma | 飞翔 `fzxd` | `key_tail_char` | 40 | **52.58 µs** | 62.25 | 73.58 | 50.67 / 131.17 | 54.17 |
| ziranma | 飞翔 `fzxd` | `l1_first_page_query` | 40 | **0.21 µs** | 0.33 | 0.62 | 0.17 / 3.29 | 0.24 |
| ziranma | 组织 `zuvi` | `key_tail_char` | 24 | **55.83 µs** | 65.46 | 73.50 | 53.88 / 104.67 | 57.41 |
| ziranma | 组织 `zuvi` | `l1_first_page_query` | 24 | **0.21 µs** | 0.38 | 0.75 | 0.17 / 3.33 | 0.23 |
| sogou | 你好 `nihk` | `key_tail_char` | 35 | **57.29 µs** | 65.92 | 78.75 | 54.79 / 151.08 | 58.55 |
| sogou | 你好 `nihk` | `l1_first_page_query` | 35 | **0.21 µs** | 0.33 | 0.62 | 0.17 / 2.08 | 0.22 |
| sogou | 飞翔 `fzxd` | `key_tail_char` | 40 | **53.92 µs** | 68.92 | 98.00 | 50.75 / 545.25 | 57.23 |
| sogou | 飞翔 `fzxd` | `l1_first_page_query` | 40 | **0.21 µs** | 0.75 | 1.21 | 0.17 / 6.42 | 0.29 |
| sogou | 组织 `zuvi` | `key_tail_char` | 24 | **59.92 µs** | 147.83 | *484.50* | 54.29 / *5312.54* | 86.26 |
| sogou | 组织 `zuvi` | `l1_first_page_query` | 24 | **0.21 µs** | 0.58 | 0.83 | 0.17 / 2.67 | 0.26 |

**离群说明**：`sogou/zuvi/key_tail_char` 的 p95/p99 与 max 明显被少数样本抬起（p50 59.92 µs 与自然码同档，但 max 5.3 ms）；同一批数据里 `quanpin/feixiang/key_backspace` 也有一条 6.1 ms 的 max（p50 160 µs 不受影响）。这些是长尾样本，nearest-rank 保留不丢——因此 **p99 不要读作稳定门限**，需要多次运行取分布后才能做回归判据。

## 6. 关键读法与候选数差异（重要，勿过度解读）

1. **候选总数不是"该词命中数"**：表中 `候选总数` 是整串按键在该方案下的完整候选表大小（含简拼/前缀/单字/补全），例如 `nihao` 下 213 条、`zuzhi` 下 715 条，远大于"你好/组织"这一条。它只用于**规模归因**，不能读成召回率。
2. **全拼与双拼的候选数不可直接比较，更不等于等价输入覆盖**：全拼 `nihao`（5 键）与双拼 `nihk`（4 键、两键一音节）在引擎里是**不同解码语义**（双拼经键位表 `decode_pair` 还原音节）；本次 `jianpin_enabled = 1`，两者能触发的简拼/前缀展开也不同；而且方案表的边生成方式不同。因此 `213/288/715` 与 `24/35/40` 的差别反映的是"该方案在该键串下的候选表规模"，**不能据此宣称两个方案的输入覆盖等价或优劣**。
3. **首页查询/翻页是两个数量级之外的便宜操作**：`l1_first_page_query` p50 0.21–0.29 µs、`l1_next_page_nav` p50 0.42 µs，与单键 50–300 µs 相差约 3 个数量级 ⇒ 首页与翻页都走已物化候选表（切片缓存 + 窗口位移），**没有**重复全量装配。
4. **按键成本由"每键全量重算"支配**，不是由首页条数支配：`page=9` 恒定，但 p50 从 52 µs（双拼 24 候选）到 304 µs（全拼 288 候选）相差 5.8×。

## 7. 诊断（瓶颈定位，含位置）

### H1 — 每次按键重建完整候选表，首页条数无关（可信度：高，直接差值证据）

位置：`core/crates/ffi/src/host.rs:301-326`（`LxHostInner::handle_key`：每键 `invalidate_candidates()` → `engine.handle()` → `publish_frame` → `ensure_candidates()`）；`core/crates/engine/src/engine.rs:369-376`（`candidates(offset, limit)`「每次重算全表再切片」）与 `core/crates/engine/src/engine.rs:426-436`（`candidate_list()`）。

证据：

- `key_tail_char` p50：双拼 24 候选 → 55.83 µs；35 候选 → 56.92 µs；40 候选 → 52.58 µs（候选数 24→40，成本几乎不变 ⇒ 该档由**固定 lattice/句法开销**主导）。
- 全拼 213 → 156.04 µs，288 → 304.42 µs，715 → 297.46 µs：`zuzhi`（715 候选、5 键）与 `feixiang`（288 候选、8 键）几乎同档，而 `nihao`（213 候选、5 键）只有一半，说明**键长（音节数/边数）与候选表规模共同决定**，不是单一名目。
- 首页固定 9 条，成本却相差 5.8× ⇒ 成本在"全表重算 + 排序 + 装配"，不在"取多少条"。

### H2 — 整串键入成本 ≈ 键数 × 单键重算；退格同样触发一次全量重算（可信度：高）

位置：同 H1；退格走 `KeyEvent::Backspace`（`core/crates/ffi/src/host.rs:736-745` 的 `key_event`）。

证据：

- `typing_full` vs `key_tail_char`：`nihao` 676.75 / 156.04 = **4.34×**（5 键）；`zuzhi` 1604.50 / 297.46 = **5.39×**（5 键）；`feixiang` 1606.88 / 304.42 = **5.28×**（8 键，前缀键更便宜故倍数更高）。即一次完整输入 = 每键 ~1 次候选重算，前缀键比末键便宜。
- `key_backspace` p50 = 104.54 / 160.58 / 268.92 µs，与同词末键同档（0.67–0.90×），说明退格也是一次完整重算，没有增量复用。

### H3 — L2 核验/登记本次**未测**（不硬写数字）

理由：FFI 层没有公开的 L2 prepare/install 入口（`core/crates/ffi/src/host/` 下的 `l2*` 模块不导出 `#[unsafe(no_mangle)]` 函数），走到那条路径必须走 AI wire 提案链路，而本任务明确禁止开启 AI/网络。L2 的引擎级耗时见 `docs/superpowers/verification/2026-10-20-core-latency.md` §5（`prepare_correction` p99 ≈ 1.7 µs，`install_corrections` 已近计时器量化步长）——那是 **engine/sample 夹具**的数字，不是本词库、不是 FFI 路径，不可移植引用。

## 8. 未验证 / 不适用（读数字前必须看）

- **未测**：AppKit 事件 → 候选面板可见的端到端路径；Swift 宿主；输入法进程启动/唤醒；系统按键事件注入；候选面板布局与绘制；云网络与本地模型；多线程/主线程调度与帧同步。**本表的 µs/ms 是 Rust FFI 调用预算，不是用户可见延迟。**
- **未测**：其它输入串、其它方案（小鹤/微软/ABC/加加/紫光）、纯简拼串、单音节串、四字及以上词、含标点/分号键、纠错（L2）路径、学习器开启后的状态。
- **L2 未测**（见 H3）。
- **未做**：与 `EngineConfig::max_candidates` 的交互、候选截断效应、`lx_host_set_view` / 精确 view 路径。
- **单次运行**：本文件是**一次**全量运行（2000 样本/格）的结果。p50/p95 在安静机器上已呈窄分布，但 p99 与 max 存在长尾样本（见 §5.2 说明），做回归门限前必须多次运行取分布。
- **未做性能优化**，也未新增任何性能阈值测试。词库文件只读打开，未修改；无 AI/网络。

## 9. 变更文件

- 新增 `core/crates/ffi/examples/installed_dictionary_latency.rs`（独立探针；不新增依赖——SHA-256 内联实现，方案编码复用 `dev-dependencies` 里已有的 `pinyin`；`cargo fmt -p ffi --check` 通过）。
- 新增本文件 `docs/superpowers/verification/2026-10-20-installed-dictionary-latency.md`。
- 未修改任何 engine/ffi 源码、`Cargo.toml`、既有测试、用户词库或系统安装。
