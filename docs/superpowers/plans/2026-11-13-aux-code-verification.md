# 辅助码实施与验证记录（2026-11-13）

> 本文的测试数字与通过记录对应最初实施交付。后续三轮整分支审查已追加修复；最新的 2,411 项 Rust 测试、93.60% 行覆盖率及 macOS 整套测试尚未全绿的环境限制，见 [整分支审查循环记录](../../reviews/2026-11-13-aux-code-review-loop.md)。

## 交付范围

隔离集成分支 `aux-code`，基线 `48eee49b`。主工作区 `main` 未修改；本次没有推送、安装、发布或合入主分支。设计与计划分别见同目录 specs/plans 下的 `2026-11-13-aux-code` 文档，用户指南见 `docs/guides/2026-11-13-auxiliary-code.md`。

共享 Rust 实现独立辅助段、稳定筛选、完整精确音节可达性校验、码表解析/派生和 L2 暂停。FFI 新增配置、检查/装载和冻结窗口/slice 查询，不改变既有候选、帧或配置布局。Apple 端完成配置持久化、内置/自定义表、预览确认、原始引导符路由、独立显示与 AI 隔离。默认关闭，默认引导符 `;`；合法双拼分号韵母优先。

## 已执行检查

| 检查 | 结果与边界 |
| --- | --- |
| `cargo test --workspace` | 2,406 passed、0 failed、11 ignored；包含全部七套双拼、个人表达 token 在辅助 revision 后仍可选择，以及 Reset 后同代 sidecar 可读的回归用例。 |
| `cargo clippy --workspace --all-targets --all-features -- -D warnings` | 通过。 |
| `cargo fmt --all` / `git diff --check` | 通过；交付前再确认无格式差异。 |
| macOS、iOS 真机和模拟器 Rust release 库 | `ffi` 的本机、`aarch64-apple-ios`、`aarch64-apple-ios-sim` 三个目标均构建成功。 |
| 独立 Python 数据测试 | 9 项通过，覆盖大陆优先、缺字/冲突、非 BMP、CNS 歧义、PDF 双栏/重排/分离计数和地区差异审计。 |
| macOS 构建/安装脚本门禁 | 28 项通过；使用原创合成资源夹具，不把小夹具作为生产覆盖证据。 |
| macOS Swift package | 完整 `swift test` 通过，包含原生 FFI 过滤/注释/选择及发布资源夹具；其后新增的真实 Rust 后端“底层失败保留 / 平台失败卸载”状态测试也单独通过。 |
| iOS Swift package | 完整 `swift test` 通过；不把 macOS 宿主上的 package 测试当作 UIKit 原生测试。 |
| UIKit 原生模拟器测试 | 最终完整 `LingxiIOS` scheme 在 arm64 iOS 27.2 模拟器上退出 0，`TEST SUCCEEDED`，0 断言失败；含真实 Rust FFI、设置与键盘生命周期/AI 集成。Reset sidecar 与注册表回归已恢复；另将基线旧英文断言与夹具显示拼写 `App` 对齐，未改变生产行为。 |
| 覆盖率 | 最终修复后完整工作区 `cargo llvm-cov --workspace --summary-only`：行 93.59%、函数 94.44%、region 91.86%；未排除新增代码或调整阈值。 |
| 依赖审计 | `cargo audit --file ../Cargo.lock` 退出 0；有一条已允许警告，详见下文。 |
| 独立复核 | 引擎/资源与 iOS/FFI 专项审查、最终整合边界审查及修复快照复核均已返回，具体发现已修复或以契约及状态测试处置。两次整分支复核和一次源码修复范围复核超时，不计为通过；快照复核不等同全分支审查，详见 `docs/reviews/2026-11-13-aux-code-review.md`。 |

所有 Cargo 从 `core/` 经 `../apple/Scripts/cargo-guarded.sh` 执行，逐次检查 `(free + inactive + speculative) * page_size >= 4 GiB`，共享串行构建锁。初次 `cargo audit` 因默认在 `core/` 找锁文件失败，改为显式指定工作区 `../Cargo.lock` 后成功；没有把失败尝试算作通过。

## 生产资源

从官方 CNS11643 资料及教育部 GF 0023—2020 PDF 独立生成，不复制参考项目代码、码表、覆盖表或测试。资源流水线可离线重建，说明见 `core/tools/auxiliary/README.md`。

- 有码单字：77,052；GF 规范覆盖 8,105，缺字 0；CNS 补充 68,947。（2026-12-25 说明：77,052 字对应的官方输入没有保留，无法重现。现行码表为 76,388 字，输入摘要已固定，见 `core/tools/auxiliary/README.md`。）
- GF/CNS 重叠 7,994 字，原始序列差异 4,103 字，压缩后码差异 2,644 字；GF 覆盖内以大陆标准为准，逐字审计随资源保存。
- `aux-strokes.tsv` SHA-256：`a3bb2a32a4147648d46368f8c207ada153057127ea5991c7a6f1bd407240fab6`。
- 正式包同时要求 TSV、来源/覆盖清单、NOTICE 和 OFL 文本，校验清单哈希、覆盖、来源及地区差异；macOS 收据也绑定四个文件的哈希。
- 原始下载、77k 表和平台生成资源均不提交 Git；提交生成器、许可/来源说明、发布校验器及薄资源清单。

## 性能实测

Apple M3 Max，release，完整 `base.lx` + `domain.lx` + 77,052 字表，注释开启。固定输入 `hao`、`nihao`、`zhongguo`、`xiangquzijieshangban`；每轮去掉前 20 次热身后记录 3,600 次普通 L1 handle 和 1,700 次辅助 handle，共三轮。

| 轮次 | L1 P50 / P95 / P99（ms） | 辅助完整 handle P50 / P95 / P99（ms） |
| --- | --- | --- |
| 1 | 2.0725 / 4.5143 / 4.7680 | 0.9923 / 3.8933 / 4.0428 |
| 2 | 2.0547 / 4.5125 / 4.6441 | 0.9940 / 3.8991 / 4.0100 |
| 3 | 2.0574 / 4.5272 / 4.6599 | 0.9942 / 3.9066 / 3.9842 |

最初辅助完整 handle 的 P95 为 5.1450–5.2833 ms，重复排序未改变的 L1 证据是可消除成本。进入辅助段后冻结不可变排序证据，个人表达/选择 token 仍随 revision 重建，再测得到上表。缓存不扩大候选池，方案、词库、码表、配置、重置及 relattice 均失效。

这些是四组固定输入的核心 handle 指标，含排序/筛选及构帧，不是单独过滤计时；尚未测量屏幕候选首次可见、系统按键回调、真实应用焦点切换或真机尾延迟。因此仅此探针中的核心按键 P95 满足 5 ms，不能声称全部产品延迟门槛都已验收。

## 既有问题与未覆盖项

1. 以完整资源启用 `LINGXI_REQUIRE_REAL_RESOURCES=1` 时，两项既有 `l1_ranking_resources` 排序测试失败：`production_resources_incremental_and_cold_frequency_probes_both_schemes` 在 `l1_ranking_resources.rs:60:22` 出现 `Option::unwrap()` on `None`；`production_resources_active_rounds_reverse_and_reopen_share_canonical_identity` 在 `:97:5` 得到“传到”而期望“传道”。使用同一 base/domain 在隔离的原始基线 `48eee49b` 重现相同两失败、一通过；不是辅助码回归。本次没有修改词库或这些断言。
2. RustSec `RUSTSEC-2026-0486`：`rustix 1.1.5` 的 xattr 零长度缓冲区初始化问题，经 `tempfile` 引入。锁文件与基线相同，审计将其报告为 allowed warning，未作为本功能夹带依赖升级。
3. 未做已安装输入法的真实宿主打字、iOS 真机交互、VoiceOver、跨键盘布局/Fn/Globe 或崩溃注入。内存门禁、单元/集成测试、模拟器构建与固定输入性能探针不能替代这些验证。
4. 首版仅支持 UTF-8 TSV 和受限 `字=码` 文本导入，不支持清简 `.qj`/`.dict.yaml` 二进制/YAML 导入，不分发无明确再分发授权的小鹤形/自然码形/加加表，不承诺在整个词库中反查辅助码。

## 本地证据与复现

详细日志、各独立审查原报告、最终阶段结果索引及执行裁量账本保存在工作区 `core/target/auxiliary-verification-2026-11-13/`（本地忽略产物），不作为产品资源发布；原 `.superpowers/sdd` 计划执行目录已归档到此处。版本控制中的本报告及审查记录保留结果、复现步骤与限制。性能可从 `core/` 执行：

```sh
LINGXI_L1_RESOURCES="$PWD/data/out" ../apple/Scripts/cargo-guarded.sh cargo test -p engine --release --test auxiliary_latency -- --ignored --nocapture
```

每次 Cargo 前仍须先确认可用内存至少 4 GiB。真实资源验收另外显式设置 `LINGXI_L1_BASE`、`LINGXI_L1_DOMAIN` 的绝对路径，避免把缺少配置误判为引擎回归。Swift package 从 `apple/macos` 或 `apple/ios` 运行 `swift test`。原生 iOS 测试前从 `core/` 执行 `../apple/ios/Scripts/prepare-ios-ffi-tests.sh`，再用 `LingxiIOS` scheme 在 arm64 iOS Simulator 上测试；资源和 release 静态库须先准备齐全。
