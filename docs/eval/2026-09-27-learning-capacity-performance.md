# 满容量学习层性能验收（C 批）

- 测量日期：2026-09-28；证据核对与报告收尾：2026-09-30；文件日期沿用批准计划。
- 最终修复生产提交：`31c3f7e`；最终验收代码与回归提交：`b39bf487d1c1039b16ef7d37c1c443a809b0d10f`。本文替换审查前测量，以下全部证据来自此版本。
- 结论：两个 Important 和一个 Minor 已修复，延迟、内存、40,000 次长跑与工程门禁均通过；整分支复审及本地合入由控制流程继续完成。
- 范围：学习层 C 批。D–F 批、iOS 宿主总内存/jetsam、完整语料与调参另行验收。

## 构建与输入

Apple M3 Max，14 CPU 核，36 GiB 内存；macOS 27.0（26A428）；rustc 1.96.0，LLVM 22.1.2，aarch64-apple-darwin。CLI 与独立内存 harness 均为 Release、thin LTO、codegen-units=1。测量顺序执行，未同时运行构建或测试；保留桌面后台应用。测量前后 load average 为 3.88/4.70/4.38 与 3.60/3.87/4.09，记录见 `data/final-fix/load-{before,after}.log`。

最终二进制与词库 SHA-256：

```
3579cc328819f8cbcb022e95183392dc1f265258ddbd52d25ca7ce6d3d85ced0  target/release/lingxi
be5356f56039feaab183e94d44060733a589af3b8d799b195ccdfdd14fba56e7  data/task7/memory/target/release/lingxi-task7-memory
e09a8a93d04066714457e331f4591bd9b564c885a8d60968c22f87b9192baa7b  data/out/base.lx
```

输入沿用 Task 7 独立生成的 seed **20260928** 固定件；两组均实际加载 **20,000 用户词 / 50,000 热度 / 100,000 转移**，没有加载诊断。纯二元为 100k 二元；混合组为 60k 二元 + 40k 三元。每个延迟试验复制到独立临时目录，原始输入不变。

| 输入 | SHA-256 |
|---|---|
| 纯二元 ngram.tsv | `fee3e4c9d382c6b924bf1395a544c13f1ff768c7aae77d5e5300c63dc82e93fe` |
| 两组 counts.tsv | `c861ac0e20eff5f8f4e04385327b94d076eb8891a809719819fb3c4444697aec` |
| 两组 words.tsv | `6efbc24eab659bb8639158fd4c5403abbcd87e7d61a39a9fffa47a6dcb747abd` |
| 混合 ngram.tsv | `79ca4ea74dcac58fc67b9820cb5ac6c805d318b4fe35bdfac3e40ff1bd2a713e` |

```sh
cargo build --release -p lingxi-cli
# 不传 --trigrams 为纯二元；三元数包含在 transitions 总数内。
target/release/lingxi synth-learning data/task7/synth-mixed --dict data/out/base.lx --words 20000 --counts 50000 --transitions 100000 --trigrams 40000 --seed 20260928
```

## 最终审查修复与行为回归

1. **热度淘汰后的可见性**：counts 越限时将被删文本的全部用户词读音标脏，本次上屏末尾即隐藏对应快照或增量条目。仅越限批次扫描源词表，普通上屏不扫描整表、不打包词典；不依赖 persist。回归覆盖两种存储层、同文本两种读音、旧 id 失效、epoch 推进和 maintain 后仍隐藏；源词保留。
2. **确定性淘汰与复用**：counts/words 最低项选择后将被选前缀排序；驻留 pending 与用户词 retired 在回收前排序，保证驻留及 delta 的 LIFO 空闲槽顺序不受哈希种子影响。回归从 5,000 条 heat=1 计数开始，执行 6,200 次上屏，关闭热衰减；counts-only 与用户词/n-gram 模式各建 6 个独立实例，比较存活文本、可见 id、三份 TSV 字节与个人概率。
3. **主规范**：校正 epoch 仅在已发布 id 失效/映射变化时推进、persist 不压缩驻留表，以及实际 counts→words→ngram 入表顺序（诊断仍 words→counts→ngram）。公开 API 与 TSV v1 不变。

TDD：`counts_eviction_hides_snapshot_and_delta_readings_without_persist` 在旧实现报告 `snapshot=false: heat eviction must hide all readings`；`repeated_eviction_is_deterministic_across_instances` 在原 8fda6fc 的 counts-only 及带用户词固定件均报告结果不一致。修复后全部通过。两个旧 compaction 回归原先依赖失热词仍可见，现分别断言隐藏但保留源词、或先手动复活再模拟尚待应用的删除；驻留引用测试保留另一活跃词，避免把任意空槽复用顺序当作契约。原始 RED/GREEN 位于 `data/final-fix/`。

## Engine::handle 延迟

每输入组、每方案、每场景 **3 轮 × 30 个独立满表起点**，总计 2,160 个起点。只计实际 Engine::handle，复制/加载/准备/验证不在计时内；maintain 单列。p99 使用 nearest-rank，30 样本即最大值。普通逐键、Space、新词、首次越限、隐藏复活每轮均须 ≤5,000 µs。

普通 Space 从满表起点先做一次未计时的同词上屏，再 reset 到同句首上下文；计时前后条数不变。准备后为 **20,000/49,500/99,745**，低于热度和转移上限；首次满表越限由 first_overflow 独立验收。稳定新词也先准备首次越限。旧 FileLearner::on_commit 直调约 6.7 ms 不代替本次 Engine 验收。

```sh
# fixture=synth 或 synth-mixed；scheme=quanpin 或 xiaohe。
# 纯二元同时运行两方案各 40000 次 Engine 长跑，混合组此参数取 0。
target/release/lingxi bench-learning --dict data/out/base.lx --learner data/task7/<fixture> --scheme <scheme> --seed 20260928 --rounds 3 --trials 30 --churn-commits 40000
```

每格为 **p50 / p99 / max，单位 µs**。

| 输入 | 方案 | 场景 | 第 1 轮 | 第 2 轮 | 第 3 轮 | 判定 |
|---|---|---|---:|---:|---:|---|
| 60k + 40k | quanpin | ordinary_key | 304 / 333 / 333 | 299 / 373 / 373 | 302 / 363 / 363 | 通过 |
| 60k + 40k | quanpin | ordinary_space | 177 / 199 / 199 | 178 / 194 / 194 | 178 / 202 / 202 | 通过 |
| 60k + 40k | quanpin | new_word | 468 / 614 / 614 | 459 / 509 / 509 | 460 / 507 / 507 | 通过 |
| 60k + 40k | quanpin | first_overflow | 956 / 1044 / 1044 | 952 / 1057 / 1057 | 950 / 1016 / 1016 | 通过 |
| 60k + 40k | quanpin | hidden_revive | 178 / 197 / 197 | 178 / 191 / 191 | 179 / 186 / 186 | 通过 |
| 60k + 40k | quanpin | maintain | 9792 / 9969 / 9969 | 9743 / 11484 / 11484 | 9709 / 11228 / 11228 | 单列 |
| 60k + 40k | xiaohe | ordinary_key | 312 / 367 / 367 | 305 / 379 / 379 | 302 / 343 / 343 | 通过 |
| 60k + 40k | xiaohe | ordinary_space | 11 / 14 / 14 | 11 / 14 / 14 | 11 / 13 / 13 | 通过 |
| 60k + 40k | xiaohe | new_word | 12 / 15 / 15 | 12 / 16 / 16 | 12 / 15 / 15 | 通过 |
| 60k + 40k | xiaohe | first_overflow | 797 / 854 / 854 | 801 / 849 / 849 | 807 / 869 / 869 | 通过 |
| 60k + 40k | xiaohe | hidden_revive | 16 / 24 / 24 | 16 / 18 / 18 | 16 / 20 / 20 | 通过 |
| 60k + 40k | xiaohe | maintain | 9767 / 10140 / 10140 | 9749 / 10311 / 10311 | 9761 / 10149 / 10149 | 单列 |
| 纯二元 | quanpin | ordinary_key | 333 / 564 / 564 | 317 / 448 / 448 | 304 / 416 / 416 | 通过 |
| 纯二元 | quanpin | ordinary_space | 174 / 195 / 195 | 176 / 226 / 226 | 176 / 204 / 204 | 通过 |
| 纯二元 | quanpin | new_word | 470 / 504 / 504 | 460 / 517 / 517 | 462 / 546 / 546 | 通过 |
| 纯二元 | quanpin | first_overflow | 1278 / 1404 / 1404 | 1272 / 1441 / 1441 | 1278 / 1379 / 1379 | 通过 |
| 纯二元 | quanpin | hidden_revive | 174 / 191 / 191 | 178 / 200 / 200 | 175 / 190 / 190 | 通过 |
| 纯二元 | quanpin | maintain | 9855 / 11745 / 11745 | 9721 / 10719 / 10719 | 9772 / 11240 / 11240 | 单列 |
| 纯二元 | xiaohe | ordinary_key | 307 / 355 / 355 | 303 / 369 / 369 | 307 / 364 / 364 | 通过 |
| 纯二元 | xiaohe | ordinary_space | 12 / 14 / 14 | 11 / 18 / 18 | 11 / 15 / 15 | 通过 |
| 纯二元 | xiaohe | new_word | 12 / 16 / 16 | 12 / 16 / 16 | 12 / 18 / 18 | 通过 |
| 纯二元 | xiaohe | first_overflow | 1108 / 1196 / 1196 | 1120 / 1225 / 1225 | 1113 / 1256 / 1256 | 通过 |
| 纯二元 | xiaohe | hidden_revive | 16 / 17 / 17 | 16 / 18 / 18 | 16 / 19 / 19 | 通过 |
| 纯二元 | xiaohe | maintain | 9784 / 10755 / 10755 | 9725 / 10011 / 10011 | 9750 / 10839 / 10839 | 单列 |

## 内存与无维护长跑

同一进程先打开相同词库作为无 learner 基线，然后打开学习层。macOS malloc_zone_statistics.size_in_use 记录存活堆；TASK_VM_INFO.phys_footprint 与 ledger_phys_footprint_peak 记录物理占用和进程历史峰值。长跑每次上屏后采样活堆，每 1,000 次记录区间最大值；物理历史峰值包含加载与合并临时分配。

这是学习层增量测量：基线打开词库但不构造完整 Engine；内存长跑直接调用 FileLearner::on_commit，其计时不参与 Engine 门槛。8 个混合文本 seed（0–7）各运行独立 40k 无 maintain/persist 进程及首次越限后合并进程；增加纯二元 seed 0 的同两种进程，共18个。8 种相同字节长度的汉字前缀扰动哈希分布，词序固定。

```sh
cargo build --manifest-path data/task7/memory/Cargo.toml --release --offline
# seed=0..7，fixture=synth-mixed；纯二元另取 seed=0、fixture=synth。
env TASK7_SEED=<seed> TASK7_LEARNING_DIR=data/task7/<fixture> data/task7/memory/target/release/lingxi-task7-memory long
env TASK7_SEED=<seed> TASK7_LEARNING_DIR=data/task7/<fixture> data/task7/memory/target/release/lingxi-task7-memory learner
```

下列原始值均为 B。增量分别对同进程 base_open 的活堆与物理占用计算。

| 输入/seed/模式 | 基线堆/物理 | 加载堆 | 首次越限堆 | 40k 或合并后堆 | 存活堆峰值（序号） | 堆增量 | 物理峰值 | 物理增量 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| mixed-0-learner | 12320/1409432 | 14000288 | 14029136 | 14000192 | 14029136（阶段末） | 14016816 | 26902984 | 25493552 |
| mixed-0-long | 12320/1393048 | 13952656 | 13981472 | 19090976 | 20680208（27327） | 20667888 | 35537352 | 34144304 |
| mixed-1-learner | 12320/1409432 | 14000352 | 14029200 | 14000256 | 14029200（阶段末） | 14016880 | 26870216 | 25460784 |
| mixed-1-long | 12320/1409432 | 13969040 | 13997856 | 19099824 | 20721072（27719） | 20708752 | 37487048 | 36077616 |
| mixed-2-learner | 12320/1393024 | 13952656 | 13981504 | 13968896 | 13981504（阶段末） | 13969184 | 26870192 | 25477168 |
| mixed-2-long | 12320/1409432 | 13984064 | 14012880 | 19104416 | 20912688（30733） | 20900368 | 33522120 | 32112688 |
| mixed-3-learner | 12320/1409432 | 13967536 | 13996384 | 13983776 | 13996384（阶段末） | 13984064 | 26886600 | 25477168 |
| mixed-3-long | 12320/1409432 | 14000448 | 14029264 | 19120848 | 20726544（27410） | 20714224 | 36946376 | 35536944 |
| mixed-4-learner | 12320/1409432 | 14000288 | 14029136 | 14000192 | 14029136（阶段末） | 14016816 | 26902984 | 25493552 |
| mixed-4-long | 12320/1409432 | 13967600 | 13996416 | 19114400 | 20703632（27332） | 20691312 | 34259400 | 32849968 |
| mixed-5-learner | 12320/1409432 | 13967760 | 13996608 | 13984000 | 13996608（阶段末） | 13984288 | 26902984 | 25493552 |
| mixed-5-long | 12320/1409432 | 13967552 | 13996384 | 19087920 | 20770960（28687） | 20758640 | 36110792 | 34701360 |
| mixed-6-learner | 12320/1409432 | 14000352 | 14029200 | 14000256 | 14029200（阶段末） | 14016880 | 26902984 | 25493552 |
| mixed-6-long | 12320/1409432 | 13969040 | 13997856 | 19107536 | 20665104（26881） | 20652784 | 33522120 | 32112688 |
| mixed-7-learner | 12320/1393024 | 13967712 | 13996560 | 13967584 | 13996560（阶段末） | 13984240 | 26837424 | 25444400 |
| mixed-7-long | 12320/1409432 | 13967712 | 13996528 | 19088064 | 20724272（28124） | 20711952 | 36110792 | 34701360 |
| pure-0-learner | 12320/1409432 | 12837200 | 12866048 | 12837072 | 12866048（阶段末） | 12853728 | 25952712 | 24543280 |
| pure-0-long | 12320/1409432 | 12822112 | 12850928 | 17395760 | 18674112（30280） | 18661792 | 32113096 | 30703664 |

最高存活堆增量 **20,900,368 B（19.932 MiB）**，相对20 MiB余量 **71,152 B**；最高物理增量 **36,077,616 B（34.406 MiB）**，相对40 MiB余量 **5,865,424 B**。两项均通过。存活堆余量仍窄，本结果限于所列输入和平台；Mac 学习层增量不能代表 iOS 宿主总预算或 jetsam 通过。

### 逐千区间存活堆最大值

各区间先逐次采样，再取9个长跑进程最大值，单位 B。

| 结束次数 | 区间峰值 | 结束次数 | 区间峰值 |
|---:|---:|---:|---:|
| 1000 | 14094032 | 21000 | 18267856 |
| 2000 | 14150848 | 22000 | 18069040 |
| 3000 | 14240096 | 23000 | 19246464 |
| 4000 | 14272096 | 24000 | 19292656 |
| 5000 | 14434832 | 25000 | 19340208 |
| 6000 | 14466304 | 26000 | 19420096 |
| 7000 | 14497648 | 27000 | 20665104 |
| 8000 | 16888944 | 28000 | 20726544 |
| 9000 | 17182656 | 29000 | 20770960 |
| 10000 | 17213312 | 30000 | 19669984 |
| 11000 | 17256624 | 31000 | 20912688 |
| 12000 | 17305312 | 32000 | 19779152 |
| 13000 | 17337856 | 33000 | 19841248 |
| 14000 | 17386544 | 34000 | 19902000 |
| 15000 | 17435008 | 35000 | 19964496 |
| 16000 | 17483536 | 36000 | 20026896 |
| 17000 | 18089408 | 37000 | 20087296 |
| 18000 | 18138112 | 38000 | 20130960 |
| 19000 | 18202896 | 39000 | 20191008 |
| 20000 | 18268064 | 40000 | 20252800 |

### Engine 长跑与内部高水位

两方案各40,000次真实Engine逐段选择建词，无维护无保存，每1,000次检查容量与最新词可见：

- bench-synth-quanpin.log：`churn_commits=40000 words=19800 counts=49932 ngrams=99790 latest_visible=true`。
- bench-synth-xiaohe.log：`churn_commits=40000 words=19800 counts=49932 ngrams=99790 latest_visible=true`。

满容量内部测试读取同一固定件，混合seed 0–7、纯二元seed 0共9轮，每轮40,000次Tables::apply，每次记录增量有效项/槽、墓碑、驻留active/allocated/free与源表峰值；每1,000次另外检查三元配额、全部引用文本及最新词可见。起点断言20k/50k/100k，初始快照20k，增量和墓碑为零。驻留槽上界由三表配额推出370,002，实际峰值如下。

| 输入/seed | 增量有效/槽/墓碑峰值 | 驻留活跃/槽/空闲峰值 | 源表峰值 |
|---|---:|---:|---:|
| synth-0 | 20000 / 20000 / 20000 | 88594 / 88594 / 38 | 20000 / 50000 / 100000 |
| synth-mixed-0 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-1 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-2 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-3 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-4 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-5 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-6 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |
| synth-mixed-7 | 20000 / 20000 / 20000 | 86390 / 86390 / 55 | 20000 / 50000 / 100000 |

```sh
env LINGXI_CAPACITY_INPUT=<worktree>/data/task7/synth-mixed LINGXI_CAPACITY_SEED=0 LINGXI_CAPACITY_TRIGRAMS=40000 cargo test -p lingxi-learning --release full_capacity_churn_records_index_and_resident_high_water -- --ignored --nocapture
# 混合seed=0..7；纯二元换为synth、TRIGRAMS=0、seed=0。
```

## 工程门禁与兼容

| 命令/回归 | 结果 |
|---|---|
| cargo fmt --all --check | 通过 |
| cargo clippy --all-targets --all-features -- -D warnings | 通过 |
| cargo test --workspace | 587项通过，0失败；1个外部固定件测试默认忽略，已显式执行9轮通过 |
| cargo llvm-cov --workspace --fail-under-lines 80 | 行97.01%（13439行，402未覆盖）；区域96.39% |
| cargo check -p lingxi-engine -p lingxi-learning --target aarch64-apple-ios | 通过 |
| cargo audit | 通过，无已知依赖漏洞 |
| uv run --directory tools/corpus pytest -q | 13项通过 |
| 真实词库两方案补全首页 | zhonghuarenmin / vshxrfmb 均第4位 |
| git diff --check | 通过 |

A批LoadBlocked禁写、原子落盘与恢复；B批同文本身份、热度、手动隐藏复活、保存重开及两方案roundtrip均包含在workspace回归中。失败维护测试验证旧快照、增量、墓碑和epoch不变且可重试；维护不做磁盘I/O。

## 历史失败与证据位置

Task 7 首次内存复测最高超预算34,688 B；已通过回收加载后pending空队列容量释放258,048 B，回归保留，历史原始日志在data/task7/。此前普通Space误计首次越限的基准已修正，最终计时口径见上文。旧审查前性能/内存数值仅存历史Git版本，不能替代本报告的修复后复测。

本轮一个初始clippy因测试对Copy配置调用clone失败，删除多余clone后通过。首个性能进程在补强counts-only固定件时主动中断，保留interrupted日志，未纳入任何统计；随后完整测量期间没有并行构建/测试。9月30日核对了全部2,160个独立延迟样本、两个Engine 40k终点、18个内存进程及9个具名高水位测试的通过记录和40k终点，二进制与输入哈希仍一致。汇总脚本将长跑匹配限定为实际容量终点，避免将CLI首行参数误作完成记录；验证清单保留为evidence-validation.json。RED日志、工程门禁、4组延迟、18个内存进程、9轮内部高水位、哈希、输入引用、复现脚本与汇总JSON在忽略目录 **data/final-fix/**；原始固定件与harness在 **data/task7/**。未修改主检出数据，未合入、push或创建PR。
