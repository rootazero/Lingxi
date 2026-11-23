# 双拼正确性性能基线（Task 1）

日期：2026-11-22
基线提交：`6378c7bfbee490abebc1ab5e28c09a9be186bd22`
结论：本报告只冻结测试夹具、基线可执行文件和同一二进制的 A/A 结果。**没有进行分支 A/B 比较，也不声称任何性能改善或退化结论；那些属于 Task 8。**

## 1. RED / GREEN 证据

### RED（在 BASE 的临时副本中重建，仅修改测试）

日志：`.gstack/baseline/task1-red.log`。编译路径为 `/private/tmp/lingxi-task1-red-6378c7bf`，不是对最终工作树测试结果的冒充。日志记录了三次尝试：

1. 初版测试使用私有 `InputScheme::canonical_name`，以 `E0624` 编译失败。
2. 改成直接比较矩阵后，BASE 的 `["quanpin"]` 与预期七方案数组长度不同，以 `E0277` 编译失败。
3. 改成切片比较后成功运行，最终运行期断言失败：`left: ["quanpin"]`，`right: ["xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"]`；结果为 **3 passed / 1 failed**，退出码 101。

因此，RED 确切证明的是：BASE 的引擎性能路径只覆盖 QuanPin，新的七双拼矩阵断言能够检出这一缺口。`accepted_keys_stay_capped_at_48_during_stress_input` 在 BASE 已经通过，所以 48-key 用例是防回归保护，不是一个在 BASE 失败的新行为证明。

### GREEN（最终测试代码）

日志：`.gstack/baseline/task1-green.log`；构建日志：`.gstack/baseline/task1-release-build.log`。

```bash
cargo test -p engine --test l1_track_a_p99 -- --nocapture
# 4 passed; 0 failed

cargo test -p engine --test shuangpin_input
# 18 passed; 0 failed

cargo build --release -p ffi --example installed_dictionary_latency
# Finished `release` profile [optimized]

mkdir -p .gstack/baseline
cp core/target/release/examples/installed_dictionary_latency \
  .gstack/baseline/installed_dictionary_latency-main
```

本次恢复检查核对了上述完整日志、当前源码和 A/A 产物；源码未再改动，因此没有重复运行长基线或重新执行 Cargo。

引擎夹具仍为 30 个音节、每音节 64 个候选、每方案 3 轮，nearest-rank P50/P95/P99，预算均为 P99 ≤ 5,000,000 ns。GREEN 实测如下：

| Scheme | Round 0 P50/P95/P99 (ns) | Round 1 (ns) | Round 2 (ns) |
|---|---:|---:|---:|
| quanpin | 288833/336208/345541 | 306792/355750/358333 | 302375/335667/336875 |
| xiaohe | 160708/209458/211833 | 155875/194500/208542 | 152042/194458/197375 |
| ziranma | 155125/190125/191375 | 152750/191917/192000 | 150833/187542/192416 |
| microsoft | 153459/193542/199625 | 153583/191667/195916 | 153167/196750/206958 |
| sogou | 153292/192166/192708 | 154542/206916/208375 | 152375/190542/197666 |
| abc | 149959/187333/190375 | 149166/197041/197125 | 149666/189541/192000 |
| jiajia | 159542/186875/187625 | 149667/189083/195750 | 156291/191541/197916 |
| ziguang | 145625/182209/182250 | 146750/183917/185833 | 154042/189875/195250 |

## 2. 机器、构建与词库身份

| 项目 | 值 |
|---|---|
| 机器 | `Mac15,10`，MacBook Pro，Apple M3 Max，14 logical CPUs，38,654,705,664 bytes RAM |
| OS / 架构 | macOS 27.2.1 (`26B131`)，Darwin 27.2.0；`arm64` / JSON 中 `aarch64` |
| Rust | `rustc 1.99.1 (58cf8f9c3 2026-10-13)`；`cargo 1.99.1 (5f94df478 2026-08-27)` |
| release profile | `debug_assertions=false`；根 `Cargo.toml`：`lto = "thin"`、`codegen-units = 1` |
| 基线二进制 | `.gstack/baseline/installed_dictionary_latency-main`，Mach-O 64-bit arm64，2,024,032 bytes |
| 二进制 SHA-256 | `181c1092d25bdc9eb964dae77d41b764fe1fcce3b356eb8453d05207fc1c16b6` |
| 构建产物核对 | `core/target/release/examples/installed_dictionary_latency` 与保存的二进制 SHA-256 相同 |
| 只读真实词库 | `/Users/zouguojun/Library/Application Support/Lingxi/dict/base/official/2026.11.17.1/base.lx` |
| 词库大小 / mtime | 53,270,120 bytes / `1795095824` |
| 词库 SHA-256 | `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef` |

探针只测当前进程调用线程上的 Rust FFI；不包含 AppKit/Swift、IME 事件投递、候选面板渲染、进程启动、云端网络、本地 AI 或端到端可见延迟。`learn_dir=null`，未加载用户配置，未启用 AI/learning/network。`page_size=9`、`jianpin_enabled=1`、`init_rounds=5`。未传 `--english` / `--emoji`，所以 enhanced 部分明确记录为 skip。

## 3. A/A 方法与矩阵校验

保存的同一个二进制按相同参数执行两轮：

```bash
DICT='/Users/zouguojun/Library/Application Support/Lingxi/dict/base/official/2026.11.17.1/base.lx'
for round in 1 2; do
  .gstack/baseline/installed_dictionary_latency-main \
    --dict "$DICT" --warmup 200 --samples 2000 \
    > ".gstack/baseline/a${round}.jsonl"
done
```

每个操作在每个执行轮内先 warmup 200 次，再采样 2000 次；**一次执行是一整个 measured round，不是一个 sample**。分位数来自探针输出的 nearest-rank 结果。A1 墙钟 346.99 s（user 345.89 s，sys 0.95 s），A2 墙钟 360.59 s（user 359.00 s，sys 1.20 s），见 `.gstack/baseline/a1.time.txt` 与 `a2.time.txt`。

逐行 JSON 校验结果：

- 两轮各 64 行：57 条 `INSTDICT_LATENCY_OP`，以及 PROTOCOL、ENV、SCOPE、FIXTURE、INIT、SKIP、DONE 各一条。
- `scheme_matrix` 与实际用例完全一致：`quanpin`、`xiaohe`、`ziranma`、`microsoft`、`sogou`、`abc`、`jiajia`、`ziguang`。
- 三词为 `你好`、`飞翔`、`组织`。每方案均有三词的 `key_tail_char` 与 `l1_first_page_query`，共 48 条；QuanPin 另有 `typing_full`、`key_backspace`、`l1_next_page_nav` 各三条，总计 57 条。
- 两轮的操作身份、方案码、编码按键、候选数、分页状态、warmup/samples 和 nearest-rank 标记逐项一致；静态元数据一致。INIT 的五次耗时允许且实际不同。
- A1 SHA-256：`1c7516966322cf0d2fc4d29eccb08c634a841d5af9550bd538ff68714d033dc9`；A2 SHA-256：`76f29381e279f9d23d2594b0f3086b7e06bb0fd450bfc9bbd27a7645c698e79d`。

下表直接列出每个 nearest-rank 分位数的 A1→A2（单位 ns）、有符号差值 `Δ = A2 - A1`（ns）和噪声 `noise = |Δ| / A1 × 100%`。这里没有用汇总分位数伪造跨词条的 nearest-rank 统计。

### 3.1 全八方案：key 与 candidate 两种 scope

| Scheme | Word | Scope | P50 A1→A2; Δ ns; noise | P95 A1→A2; Δ ns; noise | P99 A1→A2; Δ ns; noise |
|---|---|---|---|---|---|
| quanpin | 你好 | key_tail_char | 895167→915250; +20083; 2.24% | 999042→1004833; +5791; 0.58% | 1080792→1103000; +22208; 2.05% |
| quanpin | 你好 | l1_first_page_query | 250→250; +0; 0.00% | 458→542; +84; 18.34% | 3250→1084; -2166; 66.65% |
| quanpin | 飞翔 | key_tail_char | 1042667→1079709; +37042; 3.55% | 1131333→1297084; +165751; 14.65% | 1221458→1438916; +217458; 17.80% |
| quanpin | 飞翔 | l1_first_page_query | 291→459; +168; 57.73% | 625→875; +250; 40.00% | 3209→3583; +374; 11.65% |
| quanpin | 组织 | key_tail_char | 2079917→2106125; +26208; 1.26% | 2254292→2305791; +51499; 2.28% | 2389250→2460875; +71625; 3.00% |
| quanpin | 组织 | l1_first_page_query | 334→375; +41; 12.28% | 750→833; +83; 11.07% | 3417→3500; +83; 2.43% |
| xiaohe | 你好 | key_tail_char | 188583→191584; +3001; 1.59% | 214667→221166; +6499; 3.03% | 237375→242334; +4959; 2.09% |
| xiaohe | 你好 | l1_first_page_query | 209→209; +0; 0.00% | 333→292; -41; 12.31% | 541→417; -124; 22.92% |
| xiaohe | 飞翔 | key_tail_char | 124792→124791; -1; 0.00% | 141417→140333; -1084; 0.77% | 149709→153875; +4166; 2.78% |
| xiaohe | 飞翔 | l1_first_page_query | 209→208; -1; 0.48% | 334→250; -84; 25.15% | 500→292; -208; 41.60% |
| xiaohe | 组织 | key_tail_char | 148208→149416; +1208; 0.82% | 177833→172292; -5541; 3.12% | 213625→189750; -23875; 11.18% |
| xiaohe | 组织 | l1_first_page_query | 250→209; -41; 16.40% | 791→333; -458; 57.90% | 1208→584; -624; 51.66% |
| ziranma | 你好 | key_tail_char | 173250→170583; -2667; 1.54% | 201250→196000; -5250; 2.61% | 230750→210792; -19958; 8.65% |
| ziranma | 你好 | l1_first_page_query | 209→209; +0; 0.00% | 333→333; +0; 0.00% | 459→500; +41; 8.93% |
| ziranma | 飞翔 | key_tail_char | 129417→130792; +1375; 1.06% | 151167→150750; -417; 0.28% | 164250→160750; -3500; 2.13% |
| ziranma | 飞翔 | l1_first_page_query | 209→208; -1; 0.48% | 334→333; -1; 0.30% | 542→458; -84; 15.50% |
| ziranma | 组织 | key_tail_char | 147833→144250; -3583; 2.42% | 179167→166375; -12792; 7.14% | 205000→180375; -24625; 12.01% |
| ziranma | 组织 | l1_first_page_query | 250→209; -41; 16.40% | 458→334; -124; 27.07% | 3292→500; -2792; 84.81% |
| microsoft | 你好 | key_tail_char | 169416→169583; +167; 0.10% | 188875→192709; +3834; 2.03% | 205792→210542; +4750; 2.31% |
| microsoft | 你好 | l1_first_page_query | 208→209; +1; 0.48% | 333→334; +1; 0.30% | 542→541; -1; 0.18% |
| microsoft | 飞翔 | key_tail_char | 130875→131708; +833; 0.64% | 150166→151334; +1168; 0.78% | 166375→171375; +5000; 3.01% |
| microsoft | 飞翔 | l1_first_page_query | 208→208; +0; 0.00% | 292→292; +0; 0.00% | 417→375; -42; 10.07% |
| microsoft | 组织 | key_tail_char | 149750→147916; -1834; 1.22% | 175542→169375; -6167; 3.51% | 203167→182375; -20792; 10.23% |
| microsoft | 组织 | l1_first_page_query | 250→209; -41; 16.40% | 459→333; -126; 27.45% | 2458→500; -1958; 79.66% |
| sogou | 你好 | key_tail_char | 170625→170083; -542; 0.32% | 193792→192541; -1251; 0.65% | 210875→205291; -5584; 2.65% |
| sogou | 你好 | l1_first_page_query | 209→209; +0; 0.00% | 375→333; -42; 11.20% | 625→541; -84; 13.44% |
| sogou | 飞翔 | key_tail_char | 129541→130875; +1334; 1.03% | 146542→154625; +8083; 5.52% | 155792→167792; +12000; 7.70% |
| sogou | 飞翔 | l1_first_page_query | 208→208; +0; 0.00% | 292→292; +0; 0.00% | 416→375; -41; 9.86% |
| sogou | 组织 | key_tail_char | 146000→146417; +417; 0.29% | 169875→176083; +6208; 3.65% | 190750→208500; +17750; 9.31% |
| sogou | 组织 | l1_first_page_query | 209→291; +82; 39.23% | 417→791; +374; 89.69% | 1000→1375; +375; 37.50% |
| abc | 你好 | key_tail_char | 159792→163333; +3541; 2.22% | 178542→194375; +15833; 8.87% | 187542→225542; +38000; 20.26% |
| abc | 你好 | l1_first_page_query | 209→250; +41; 19.62% | 333→334; +1; 0.30% | 542→542; +0; 0.00% |
| abc | 飞翔 | key_tail_char | 132083→140792; +8709; 6.59% | 149500→161708; +12208; 8.17% | 159875→188042; +28167; 17.62% |
| abc | 飞翔 | l1_first_page_query | 208→209; +1; 0.48% | 292→375; +83; 28.42% | 416→584; +168; 40.38% |
| abc | 组织 | key_tail_char | 89583→98084; +8501; 9.49% | 104958→136333; +31375; 29.89% | 115333→182708; +67375; 58.42% |
| abc | 组织 | l1_first_page_query | 209→250; +41; 19.62% | 375→625; +250; 66.67% | 3292→1417; -1875; 56.96% |
| jiajia | 你好 | key_tail_char | 179458→180791; +1333; 0.74% | 199708→232459; +32751; 16.40% | 209375→282708; +73333; 35.02% |
| jiajia | 你好 | l1_first_page_query | 209→209; +0; 0.00% | 375→333; -42; 11.20% | 666→500; -166; 24.92% |
| jiajia | 飞翔 | key_tail_char | 129958→132750; +2792; 2.15% | 147375→155417; +8042; 5.46% | 155292→184292; +29000; 18.67% |
| jiajia | 飞翔 | l1_first_page_query | 209→209; +0; 0.00% | 333→292; -41; 12.31% | 459→417; -42; 9.15% |
| jiajia | 组织 | key_tail_char | 163459→166791; +3332; 2.04% | 183875→203583; +19708; 10.72% | 196084→251792; +55708; 28.41% |
| jiajia | 组织 | l1_first_page_query | 250→250; +0; 0.00% | 417→416; -1; 0.24% | 709→667; -42; 5.92% |
| ziguang | 你好 | key_tail_char | 166917→163417; -3500; 2.10% | 188833→185416; -3417; 1.81% | 206417→198666; -7751; 3.76% |
| ziguang | 你好 | l1_first_page_query | 209→209; +0; 0.00% | 292→333; +41; 14.04% | 459→500; +41; 8.93% |
| ziguang | 飞翔 | key_tail_char | 132125→132416; +291; 0.22% | 149875→149459; -416; 0.28% | 159542→160459; +917; 0.57% |
| ziguang | 飞翔 | l1_first_page_query | 209→209; +0; 0.00% | 375→292; -83; 22.13% | 625→458; -167; 26.72% |
| ziguang | 组织 | key_tail_char | 170250→168583; -1667; 0.98% | 198250→193792; -4458; 2.25% | 226042→215500; -10542; 4.66% |
| ziguang | 组织 | l1_first_page_query | 209→209; +0; 0.00% | 375→375; +0; 0.00% | 3291→583; -2708; 82.29% |

key scope 的 72 个分位数噪声中位数为 2.516%，最大为 58.42%（`abc` / `组织` / P99，115333→182708 ns）。candidate scope 的 72 个分位数噪声中位数为 11.427%，最大为 89.69%（`sogou` / `组织` / P95，417→791 ns）。候选查询本身是亚微秒到数微秒级，很小的绝对计时步进就会形成很大的相对噪声；这些 A/A 波动不能被解释为方案优劣或代码改动效果。

### 3.2 QuanPin 保留操作

| Word | Scope | P50 A1→A2; Δ ns; noise | P95 A1→A2; Δ ns; noise | P99 A1→A2; Δ ns; noise |
|---|---|---|---|---|
| 你好 | typing_full | 3910667→4153958; +243291; 6.22% | 4264208→4502042; +237834; 5.58% | 4550209→4726208; +175999; 3.87% |
| 你好 | key_backspace | 651208→653791; +2583; 0.40% | 713875→710792; -3083; 0.43% | 765708→744708; -21000; 2.74% |
| 你好 | l1_next_page_nav | 10084→9959; -125; 1.24% | 13000→12833; -167; 1.28% | 13833→13334; -499; 3.61% |
| 飞翔 | typing_full | 6791042→7404042; +613000; 9.03% | 7360875→8044792; +683917; 9.29% | 7767750→8441166; +673416; 8.67% |
| 飞翔 | key_backspace | 678542→695250; +16708; 2.46% | 738459→810500; +72041; 9.76% | 798125→918666; +120541; 15.10% |
| 飞翔 | l1_next_page_nav | 10125→10459; +334; 3.30% | 12875→13541; +666; 5.17% | 13750→16292; +2542; 18.49% |
| 组织 | typing_full | 9648958→10230542; +581584; 6.03% | 10441708→11451792; +1010084; 9.67% | 10792542→11848167; +1055625; 9.78% |
| 组织 | key_backspace | 1782417→1820542; +38125; 2.14% | 2064166→2038000; -26166; 1.27% | 2266000→2190292; -75708; 3.34% |
| 组织 | l1_next_page_nav | 28875→28959; +84; 0.29% | 35750→35584; -166; 0.46% | 38750→37917; -833; 2.15% |

### 3.3 初始化参考值

`lx_host_create` 每次执行五轮（不是分位数声明）：A1 = `[3.463, 3.110, 3.151, 3.067, 3.401]` ms；A2 = `[3.467, 3.249, 3.287, 3.235, 3.215]` ms。首轮可能含 page-cache miss，不能据此做缓存冷热或分支性能结论。

## 4. 边界与后续

- 本轮只扩展测试/探针并保存基线；没有修改引擎、FFI 产品实现或词典。
- A/A 只描述这台机器、这个词库、这个二进制和这两轮的噪声；不是统计显著性证明，也不是性能验收。
- 后续 Task 8 必须复用 `.gstack/baseline/installed_dictionary_latency-main`，保持 `--warmup 200 --samples 2000`、词库和操作口径一致，再执行七轮 paired A/B；不得把本报告写成改善证明。
---

# Task 8: 双拼正确性分支延迟比较（Baseline vs 修复分支）

**日期:** 2026-11-23
**基线提交:** `6378c7bfbee490abebc1ab5e28c09a9be186bd22` (合并 Task 1 harness-only changes)
**基线二进制:** `181c1092d25bdc9eb964dae77d41b764fe1fcce3b356eb8453d05207fc1c16b6`
**分支探测源:** `0703fe7f16b049b34ca814c1394462ffb2731e62`
**任务:** 7 轮交替 A/B 对比，扩展 A/A 基线，验证所有文件、计算统计、检查性能门禁、提交报告

## Task 8 Fix Round 3/5：扩展 A/A 测量

**方法变更:** 从 2-probe A/A (a1, a2) 扩展为 7-probe A/A (a1-a7)，计算 6 个相邻对的中位数噪声作为门禁基准。

**执行步骤:**
1. 运行 5 个新的基线探测 (a3-a7)，使用相同的基线二进制、词库、参数 (`--warmup 200 --samples 2000`)
2. 形成 6 个相邻对：(a1,a2), (a2,a3), (a3,a4), (a4,a5), (a5,a6), (a6,a7)
3. 计算每个 scheme/operation 的 6 对 P95 噪声，取中位数作为扩展 A/A 噪声
4. 新门禁：max(5%, 扩展 A/A 噪声)

**运行命令:**

```bash
capture_dir="$(mktemp -d .gstack/baseline/aa-capture.XXXXXX)"
for i in 3 4 5 6 7; do
  tmp="$capture_dir/a${i}.jsonl.tmp"
  out="$capture_dir/a${i}.jsonl"
  .gstack/baseline/installed_dictionary_latency-main \
    --dict "$DICT" --warmup 200 --samples 2000 > "$tmp" &&
    mv "$tmp" "$out"
done
printf 'New captures are isolated in %s; existing a1–a7 evidence is unchanged.\n' "$capture_dir"
```

每个探针只有成功退出后才由 `.tmp` 重命名；输出始终进入新的临时目录，不会覆盖已保存的 `a1`–`a7` 证据。

## 命令与输出

### 分析脚本

位置：`docs/eval/analyze_shuangpin_latency.py`

功能更新：
- 解析所有 7 个基线探测 (a1-a7) 和 7 轮对比数据
- 计算原始 A/A 噪声 (a1 vs a2)
- 计算扩展 A/A 噪声（6 对中位数）
- 为所有 19 操作输出 P50/P95/P99 (ns)
- 相对门禁使用扩展 A/A 噪声
- 标记 typing_full 为序列操作（不受单次按键 5ms 限制）

### 执行

```bash
python3 docs/eval/analyze_shuangpin_latency.py > docs/eval/task8-analysis-output.txt 2>&1
```

### 输出

完整输出见：`docs/eval/task8-analysis-output.txt`

## 结果

### 门禁状态

**✗ FAIL**

19 个方案/操作对：**18 PASS，1 FAIL**

扩展 A/A 噪声中位数范围：3.0% ～ 22.6%

### 失败项目

- **xiaohe/l1_first_page_query**: Main P95=292ns, Branch P95=333ns, 回归 +14.0% > 门禁 13.3%
  - 原始 A/A 噪声：12.6%
  - 扩展 A/A 噪声（6对中位数）：13.3%
  - 实际回归：+14.0%（41ns，恰好一个计时器滴答周期 ~42ns）

### 关键变化对比

| 操作 | 原始 A/A% | 扩展 A/A% | 原结果 | 新结果 |
|------|----------|----------|--------|--------|
| xiaohe/l1_first_page_query | 12.6% | 13.3% | FAIL (超 1.4pp) | FAIL (+14.0% > 13.3% gate) |
| ziranma/l1_first_page_query | 0.3% | 16.4% | FAIL (超 9.0pp) | PASS (+14.0% < 16.4% gate) |

xiaohe 在扩展 A/A 下仍超门禁 0.7pp；ziranma 通过。

### 完整 19 操作门禁检查

| Scheme | Operation | Main P95 | Branch P95 | Reg% | Orig A/A% | Exp A/A% | Gate% | Status |
|--------|-----------|----------|-----------|------|-----------|----------|-------|--------|
| xiaohe | key_tail_char | 168.4µs | 165.8µs | -1.6% | 3.1% | 18.2% | 18.2% | ✓ PASS |
| xiaohe | l1_first_page_query | 0.3µs | 0.3µs | +14.0% | 12.6% | 13.3% | 13.3% | ✗ FAIL |
| ziranma | key_tail_char | 161.3µs | 162.8µs | +0.9% | 7.1% | 7.0% | 7.0% | ✓ PASS |
| ziranma | l1_first_page_query | 0.3µs | 0.3µs | +14.0% | 0.3% | 16.4% | 16.4% | ✓ PASS |
| microsoft | key_tail_char | 166.5µs | 169.8µs | +2.0% | 3.5% | 4.7% | 5.0% | ✓ PASS |
| microsoft | l1_first_page_query | 0.3µs | 0.3µs | 0.0% | 0.0% | 11.8% | 11.8% | ✓ PASS |
| sogou | key_tail_char | 162.2µs | 168.2µs | +3.7% | 3.7% | 5.6% | 5.6% | ✓ PASS |
| sogou | l1_first_page_query | 0.3µs | 0.3µs | 0.0% | 11.2% | 22.6% | 22.6% | ✓ PASS |
| abc | key_tail_char | 150.7µs | 144.7µs | -4.0% | 8.2% | 7.0% | 7.0% | ✓ PASS |
| abc | l1_first_page_query | 0.3µs | 0.3µs | 0.0% | 12.6% | 17.4% | 17.4% | ✓ PASS |
| jiajia | key_tail_char | 184.8µs | 181.2µs | -1.9% | 10.7% | 10.0% | 10.0% | ✓ PASS |
| jiajia | l1_first_page_query | 0.3µs | 0.3µs | 0.0% | 11.2% | 21.5% | 21.5% | ✓ PASS |
| ziguang | key_tail_char | 181.5µs | 183.2µs | +0.9% | 1.8% | 4.5% | 5.0% | ✓ PASS |
| ziguang | l1_first_page_query | 0.3µs | 0.3µs | +0.3% | 11.2% | 12.8% | 12.8% | ✓ PASS |
| quanpin | key_tail_char | 1112.2µs | 1158.9µs | +4.2% | 14.7% | 9.2% | 9.2% | ✓ PASS |
| quanpin | l1_first_page_query | 0.7µs | 0.7µs | 0.0% | 33.3% | 15.0% | 15.0% | ✓ PASS |
| quanpin | typing_full | 7386.7µs | 7413.8µs | +0.4% | 9.3% | 4.9% | 5.0% | ✓ PASS |
| quanpin | key_backspace | 729.5µs | 730.8µs | +0.2% | 9.8% | 7.6% | 7.6% | ✓ PASS |
| quanpin | l1_next_page_nav | 12.4µs | 12.8µs | +3.4% | 4.2% | 3.0% | 5.0% | ✓ PASS |

注：
- 所有 key_tail_char / key_backspace / l1_next_page_nav 操作 P95 ≤ 5ms（绝对预算 ✓）
- 所有 l1_first_page_query 操作 P95 ≤ 20ms（L1 FFI 代理预算 ✓）
- typing_full 为完整输入序列，不受单次按键 5ms 限制

### 结论

1. **扩展 A/A 验证:** 7-probe 基准通过 6 个相邻对的中位数处理异常值，提高了门禁的可信度
2. **性能验收:** **门禁失败**，18/19 项通过，xiaohe/l1_first_page_query 回归 +14.0% 超出扩展门禁 13.3%
3. **失败原因分析:** xiaohe 回归绝对值为 41ns（292→333ns），恰好一个计时器滴答周期（Apple Silicon 约 42ns）；扩展 A/A 噪声中位数为 13.3%，回归 14.0% 超标 0.7pp
4. **建议:** **不建议合并主线**，需调查 xiaohe/l1_first_page_query 一滴答回归原因或修订门禁方法以处理计时器量化

## Task 8 Final Review：探针过滤与元数据加固

**探针提交:** `687300b5 test(core): harden latency probe metadata`

- 非 QuanPin 方案与仅 QuanPin 支持的算子组合在参数解析时直接报错退出；任何带过滤条件却未产生主矩阵操作记录的运行也以退出码 1 结束，不输出 `DONE ok`。
- `typing_full` 明确标记为 `ns_per_sequence`；单 FFI 调用与批量均摊后的首页查询标记为 `ns_per_call`。只有 `l1_first_page_query` 记录数值型 `query_batch`，其他算子记录 `null`。协议版本升为 3，并声明单位按算子解释。
- 新增 `core/crates/ffi/examples/installed_dictionary_latency_smoke.py`，只检查过滤器、记录数量和元数据，不形成延迟证据。

### 聚焦冒烟验证

```bash
cargo build --release -p ffi --example installed_dictionary_latency
python3 core/crates/ffi/examples/installed_dictionary_latency_smoke.py \
  core/target/release/examples/installed_dictionary_latency \
  "$HOME/Library/Application Support/Lingxi/dict/base/official/2026.11.17.1/base.lx"
```

```text
PASS empty filter: nonzero exit, zero OP records, no DONE ok
PASS default matrix: 57 OP records with operation-specific metadata
PASS Xiaohe batch64: 3 query records, ns_per_call, query_batch=64
```

`cargo fmt --all -- --check` 与 `git diff --check` 均通过。本轮未修改任何计时循环、批量除法、分位数计算或性能门禁，也未重跑七轮延迟比较；既有测量与门禁结论保持不变。

## Task 17 Follow-up：病理矩阵与普通矩阵身份校验（仅探针/分析器，无新延迟结论）

**范围:** 只改探针的可选病理模式与分析器校验，不修改引擎、生产候选路径、阈值或既有七轮测量。

- `--pathological` 为显式 opt-in，默认 57 记录矩阵、过滤器和 batch-64 协议保持不变；病理模式不输出普通 `INSTDICT_LATENCY_OP`。
- 病理矩阵为 7 个双拼方案 × 3 类用例：`valid_repeated_syllables`、`invalid_exact_pair`（由各方案自己的 `decode_pair` 推导，保证无 Exact 边）、`repeated_separators`（12 个有效对 + 24 个分隔符）。每例恰好 48 个被接受的 raw keys。
- 接受性检查在计时之外完成：`reset → 键入 48 键 → 读回 raw preedit → 追加第 49 键并确认 raw 不变 → raw Enter 回读`。`learn_dir` 为空，不触发学习。
- 计时分为两个明确指标：`key48_candidate_generation`（47 键前缀不计时，只计第 48 键的候选生成）与 `l1_first_page_query`（既有 `lx_host_query_slice`，与生成分开）。记录都带 `scheme/case/keys/cap/accepted_keys` 与 P50/P95/P99。
- 批准规格中的 256 键长串最初只属于展示要求；首版探针没有可调用的展示入口，因此当时只输出 `INSTDICT_LATENCY_PATHOLOGICAL_DISPLAY` 状态 `skipped_no_ffi_display_entry`，不形成性能结论（历史事实，不代表 v2 结论）。2026-11-23 的 v2 探针已直接调用纯 `display_pinyin` 投影，新增 28 个 display 身份并纳入门禁，见下节。
- `docs/eval/analyze_shuangpin_latency.py` 对普通 57 记录矩阵新增严格身份校验：精确词条/按键/encode、方案码、每方案算子计数、warmup=200、samples=2000、page_size=9、分位数单调性、记录内单位以及跨捕获 units/query_batch 存在性与取值一致性；`--validate-only` 只校验不跑门禁。新增 `analyze_shuangpin_latency_smoke.py`，在真实历史捕获的临时副本上验证正常通过，并对重复记录、错误按键和混入病理记录分别要求失败。
- 历史文件复验：21 个普通捕获（a1–a7 与 7 轮 main/branch）全部通过；既有分析输出与 `task8-analysis-output.txt` 逐字节一致，门禁结论仍为 18 PASS / 1 FAIL（xiaohe/l1_first_page_query 计时器量化），本轮不改变该结论。

```bash
cargo build --release -p ffi --example installed_dictionary_latency
python3 core/crates/ffi/examples/installed_dictionary_latency_smoke.py \
  core/target/release/examples/installed_dictionary_latency \
  /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx
python3 docs/eval/analyze_shuangpin_latency.py --validate-only
python3 docs/eval/analyze_shuangpin_latency_smoke.py \
  docs/eval/analyze_shuangpin_latency.py .gstack/baseline
```

冒烟结果：普通矩阵 57 条、病理矩阵 21 个身份/42 条指标，全部 48 键接受且第 49 键拒绝；分析器历史捕获校验通过，三类负例均被拒绝。以上仅为正确性/协议自检，不是延迟测量。

## Task 17 pathological-v2 正式门禁（2026-11-23，21 捕获）

**结论：BLOCKED。** 70 个门禁身份中 **48 PASS / 22 FAIL / 0 未决**。按批准规格 §8 D3 的门禁原样执行，未放松阈值、未做延迟归一化、未重跑任何捕获。

### 方法与身份

- 21 个捕获 = 7 个 A/A（`aa-a1`..`aa-a7`，probe-main）+ 7 轮 A/B（`round-N-main` = probe-main，`round-N-branch` = probe-branch）。
- 每侧 7 次捕获的 P50/P95/P99 先取每捕获 nearest-rank 值，再取 7 个值的中位数（偶数长度用 `statistics.median` 的中心两秩均值）。
- A/A 噪声 = 6 对相邻 A/A P95 的 `abs(new-old)/old` 中位数；门禁 = `max(5%, A/A 噪声)`；分支 P95 回归严格大于门禁即 FAIL。
- 绝对上限只用于候选生成 5 ms 与首候选查询 20 ms（仅作代理指标）；display 不设绝对上限。
- 精确校验 21 个 48 键 acceptance 身份、42 个病理门禁算子与 28 个 display 算子；2 个 `empty_composition` 烟测只校验、不计门。重复记录、键/cap/分位/fixture 不匹配、畸形文件和缺失捕获均拒绝。display 文本允许有意变化。
- 输入、环境与二进制身份：source HEAD `0024f0c8`；dictionary `base.lx` sha256 `3173ba43…d4eef`；probe-main `ab8ecbba…175139`；probe-branch `6033ac82…d1e896`；Mac15,10 / M3 Max / macOS 27.2.1 / rustc 1.99.1。21 个捕获的 SHA256 清单见 `docs/eval/2026-11-23-task17-pathological-v2-capture-sha256.txt`。

### 失败明细

- **病理矩阵 15 FAIL。** 7 个方案的 `repeated_separators` 在 `key48_candidate_generation` 与 `l1_first_page_query` 上全部 FAIL：generation 回归 +7.00%..+14.98%，query +17.48%..+19.67%；另有 `key48_candidate_generation/ziranma/invalid_exact_pair` +5.27%（p95 331083→348542 ns）。
- **display 7 FAIL。** 7 个方案的 `separators` 全部 FAIL：xiaohe/ziranma/microsoft/sogou/abc/ziguang 均 +25.15%（P95 167→209 ns），jiajia +67.20%（P95 125→209 ns）。
- **最大病理回归：** `l1_first_page_query/microsoft/repeated_separators` +19.67%（244→292 ns）。**最大 display 回归：** `display_projection/jiajia/separators` +67.20%（125→209 ns）。
- 分支在 `repeated_separators` 上比 main 多产生 7 个候选（例如 xiaohe 126→133，jiajia 153→160，ziguang 137→144）；此处只如实报告，不按候选数归一化，因此不改变 FAIL。

### 量化限制（限制说明，不是豁免）

亚 500 ns 的 display/query 分位数落在约 41.67 ns 的 Mach 计时 tick 上；`separators` 的 167→209 ns 与 query 的约 244→290 ns 都是 1–2 个 tick 的位移。它们仍按规格判定为 FAIL；该限制解释噪声来源，但不把门禁改成 PASS。

### 复现

```bash
python3 docs/eval/analyze_shuangpin_pathological_v2.py --dir .gstack/baseline/pathological-v2 \
  --markdown docs/eval/2026-11-23-task17-pathological-v2-analysis.md
python3 docs/eval/test_analyze_shuangpin_pathological_v2.py
python3 docs/eval/analyze_shuangpin_latency.py --validate-only
```

完整逐身份 P50/P95/P99、A/A 噪声与门禁见 `docs/eval/2026-11-23-task17-pathological-v2-analysis.md`。Task 17 在本次结果下保持 blocked，未修改产品、探针或捕获，也未重跑。
