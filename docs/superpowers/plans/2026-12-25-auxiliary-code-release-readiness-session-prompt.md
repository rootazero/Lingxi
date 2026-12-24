# 下一会话 Prompt：辅助码真实笔画表验收与发布准备

> 复制下方引用块到新的灵犀仓库会话，从最新 `main` 开始。

> 在灵犀仓库根目录完成**辅助码功能的发布准备**：让 CI 恢复通过，用真实笔画码表补齐验收，处理已记录的功能缺口，并列出正式发布前必须由我决定的事项。本轮不正式发布词库。
>
> **先读：**
> - 规则：`AGENTS.md`、`CLAUDE.md`、`docs/architecture/system-contract.md`、`docs/architecture/platform-boundary.md`
> - 设计：`docs/superpowers/specs/2026-12-22-auxiliary-code-tables-design.md`（多码表与按需下载）、`docs/superpowers/specs/2026-11-13-aux-code-design.md`（按键行为，含 2026-12-25 修订）、`docs/superpowers/specs/2026-11-13-auxiliary-resource-governance-design.md`（授权）、`docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md`（分发）
> - 现状：`docs/reviews/2026-12-22-auxiliary-code-tables-validation.md`（尤其第 2、3、6、7 节）、`docs/reviews/2026-12-22-auxiliary-performance.md`
> - 操作：`core/tools/auxiliary/README.md`、`distribution/repository/README.md`、`docs/guides/2026-11-13-auxiliary-code.md`、`platform-only/linux/fcitx5/README.md`、`platform-only/android/README.md`
> - 代码入口：`docs/reference/FEATURE_LOCATOR.md` 的「辅助码」一节
> - 上一轮的本机记录（Git 忽略，可能不全）：`.superpowers/sdd/2026-12-22-auxiliary-code-tables/progress.md`
>
> **起点（2026-12-25）：**
> - 多套辅助码表的按需下载与切换已压缩为 `7fa37e84`，已合入并推送 `main`。原工作树和分支已删除。验证记录里的其他提交号是压缩前的，历史中查不到。
> - 官方可发布的表只有 `builtin-strokes`（笔画）、`wanxiang`（万象）、`moqi`（墨奇）。安装包不含词库；首次安装自动下载基础词库和官方 domain，其余按需下载。
> - 笔画码表已用官方原始文件打包成功，`verify_strokes.py` 通过：76,388 字，其中大陆规范字 8,105、CNS 补充 68,283，大陆缺字 0。表的 SHA-256 为 `a4d1f2e5bd6534905625eab7e3812bf637e6448f4bb45615487c3add0acfd081`。
> - 用真实笔画表跑过的只有：`core/tools/auxiliary` 单元测试 43 项全过、无跳过；`LINGXI_REQUIRE_REAL_RESOURCES=1 cargo test -p ffi auxiliary` 通过。它的按键性能、解析耗时和各平台下载都没测。
>
> **笔画原始文件**（都已在 `core/data/sources/auxiliary/`，Git 忽略；丢失时重新下载并核对摘要）：
>
> | 文件 | 官方地址 | 大小 | SHA-256 |
> | --- | --- | ---: | --- |
> | `Properties.zip` | `https://www.cns11643.gov.tw/opendata/Properties.zip` | 3,158,491 B | `3d56ef14cc8099893245dac58fe4718d2fa64812b9159352a98a4588ad3efa5c` |
> | `MapingTables.zip` | `https://www.cns11643.gov.tw/opendata/MapingTables.zip` | 809,868 B | `4502fcf7b433d679dee51127298929543ec7f4aa99be93cd219df1552bc3d2bf` |
> | `gf0023-2020.pdf` | `https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf` | 51,412,684 B | `0ff0890afc34c5e486edeebafb05350dec69a7bf0d1d75044d7d3f7b722ec3d0` |
>
> - 教育部的 PDF 地址会从 HTTPS 跳转到 HTTP，所以必须核对摘要。CNS 的两个 ZIP 是滚动更新的，官方没有提供固定版本，重新下载后摘要可能不同。
> - 打包：在 `core/` 运行 `make auxiliary-pack`，产物写入 `core/data/out/`。万象和墨奇的产物在 `core/data/out/auxiliary/`，源表是 `/Volumes/TBU4/Github/rime-wanxiang/custom/aux_code.csv`（SHA-256 `7c53eb354fc1fc4fb7a7b87a9aea0c6204346234ed70bb36375957f80c8c7131`）。
> - 查过的开源项目：`yintzuyuan/CNS11643-OpenData` 是 CNS 官方数据的 Git 镜像，可用来对照历史版本；`rime/rime-stroke`（LGPL-3.0）、`theajack/cnchar`（MIT）、`skishore/makemeahanzi`、`chanind/hanzi-writer-data` 也有笔画数据。官方文件可以直接取得，因此**继续用官方文件**，这些项目只作交叉核对，不把它们的数据写进码表。
>
> **已经决定，不要重新讨论：**
> 1. 触发键允许 `-` 和 `=`，与 macOS 自带输入法一致；能输入辅助码时优先作触发键。
> 2. 下载地址用本仓库的 GitHub Releases，以后加官网。不另建词库仓库。
> 3. 选中的码表缺失或损坏时，保留选择、说明原因、暂停辅助码，拼音照常输入，不换成别的表。
> 4. 键盘输入路径不联网，也不读取码表文件。不改 L1 排序和 L2、L3、L4。
> 5. 其余七套方案（野鹤、自然码、虎码首末、五笔前 2、汉心码、首右、首右 Plus）没有再分发授权，只能本机生成和导入，不得进入仓库、测试夹具或发布包。
> 6. 按流量计费的网络上，Android 不自动下载基础词库，改为手动按钮。
>
> **本轮要做的事（按顺序）：**
>
> 1. **让 CI 恢复通过。** `main` 的 CI 在上一轮之前就已失败，运行号 `51623070802`。
>    - `check`：`cargo audit` 报 `serde_json` 1.0.151 的 RUSTSEC-2026-0649、0650（需 ≥1.0.157）和 0659（需 ≥1.0.156）。根 `Cargo.lock` 是 1.0.151；`platform-only/windows`、`platform-only/windows/offline-settings`、`platform-only/windows/tsf`、`nsh/desktop` 的锁文件是 1.0.154，也要升级；`platform-only/linux/voice` 已是 1.0.157。只升级必要的依赖。
>    - `windows-dictionaries`：单元测试 53 项失败，日志中的原因都是 CI 没有 `core/data/out/base.lx`。其中 52 项早已存在，1 项是上一轮新增的 `optional_table_changes_reload_the_host_only_when_input_is_idle`。先弄清这些测试是否需要真实词库：能用小型自造词库的就改用自造词库；确实需要的，在缺少词库时明确标为跳过，并保留能强制要求真实词库的方式。不要把测试改成空过。该步骤失败后，后面的步骤都没运行，修好后要确认它们也通过。
>    - `check` 中 `cargo audit` 之后的步骤同样没运行过，可能还有未暴露的失败。
> 2. **固定笔画表的输入版本。** 2026-11-13 记录的是 77,052 字（表摘要 `a3bb2a32a4147648d46368f8c207ada153057127ea5991c7a6f1bd407240fab6`），现在是 76,388 字，少 664 字。**原因未知。** 已排除脚本改动：旧脚本（`233fa160`、`934df4cf`）用现在的文件也得到 76,388 字和相同摘要。2026-03-18 的镜像得到 76,387 字，只比现在少 1 字，其余编码相同。当时的输入文件已不在。
>    - 用镜像的 Git 历史或当时的映射文件选择找出差异；限时排查，找不到就如实记录为未知。
>    - 把实际使用的输入文件摘要写入仓库，并在打包时核对，输入变了就明确报错。
>    - 更新 `core/tools/auxiliary/README.md` 的字数和摘要。2026-11-13 的历史记录保留原数，另加说明。
> 3. **用真实笔画表补齐验收。**
>    - 性能：用 `core/crates/engine/tests/auxiliary_latency.rs` 测按键和解析耗时，与万象、墨奇、关闭辅助码对比，报告 P50/P95/P99。解析 P95 超过 50 ms 时，先提出方案，不直接改格式。
>    - 下载：用 `distribution/dev_local_channel.py` 起本地渠道，确认 macOS 上首次安装只下载基础词库和 domain，再下载、切换、断网重试、删除笔画表。
>    - Windows、Android、Linux：在已有测试环境里用真实笔画表各跑一次筛选。Android 渠道要求 HTTPS，跑不了时用本地资源安装，并注明没测真实下载。
>    - 更新 `docs/reviews/2026-12-22-auxiliary-code-tables-validation.md` 第 2、5、7 节。
> 4. **处理功能缺口。** 先读设计和代码，再把需要我决定的问题一次问完，附上你的建议：
>    - Windows 能下载可选扩展词库，但不能启用。发布任何可选扩展前必须解决（建议：补上启用开关）。
>    - 各平台在没有匹配时都不显示「无匹配候选」（建议：按原设计补上，只显示提示，不改按键行为）。
>    - 从未选过码表时，Apple 默认使用笔画表，其他平台不预选（建议：统一为默认选中笔画表，但仍须用户主动下载）。
>    - Linux 辅助段内按带 Ctrl、Alt、Super 的快捷键时，辅助段不会退出（建议：按原设计先退出，再交给应用）。
>    - Linux 没有下载器（建议：单独立项，本轮只写出方案）。
> 5. **系统输入法实际打字。** macOS 和 Windows 都只跑过自动测试。准备好安装步骤、回退步骤和检查清单，**得到我同意后**再安装。检查清单至少包括：默认触发键 `;` 与 `-`、`=`，双拼下 `;` 作第二键，切换码表，没有匹配时的空格与标点，退格与 Esc，正在使用的表不能删除，读屏。
> 6. **发布前清单。** 写明还需要我做的决定和操作：词库附件能匿名下载（仓库目前是私有的）；`dict-<release_id>` 发布流程需要改写 `distribution/repository/README.md` 中仍假设独立词库仓库的步骤；各平台的渠道地址；其余七套方案的授权。发布流程只在本地试运行。
>
> **先查再改的既有问题**（不涉及辅助码，时间不够就只记录）：
> - macOS `SelectionThresholdSettingsTests.swift:53`：测试期望 500 ms，代码默认值是 1000 ms。
> - iOS `RustFFISmokeTests.swift:731`；iOS 模拟器上的 `ownedNativeInsertionCompletesOnceAndNextTakeUsesResultingCaret`。
> - macOS `AudioCaptureTests` 偶发失败，5 次中 1 次。
> - 共享内核按键 P95 在部分场景超过 5 ms，关闭辅助码时也一样。单独立项，不在本轮优化。
>
> **限制：**
> - 按 `AGENTS.md` 第 5 节，在 `.worktrees/` 下的独立 worktree 和任务分支里开发。`core/data/` 被 Git 忽略，不会随 worktree 带过去，需从主检出只读引用或复制。
> - 不动其他分支（如 `wip/cedict-extension-source`）和其他任务的文件。
> - 推送、合并、正式发布、把仓库改为公开、安装为系统输入法之前，先得到我的同意。
> - 凭据只放 `config.json`，不使用 Keychain。不读取 `~/.ssh/config`，远程机器直接用主机名连接。
> - macOS 测试必须设置临时的 `CFFIXED_USER_HOME`，否则部分测试会改写我真实的 `voice-settings.json` 和输入历史。有余力时加一道检查，阻止测试使用真实配置目录。
> - `CARGO_TARGET_DIR` 放在 worktree 内，不放系统临时目录。
> - 每次提交前运行 `cargo fmt --all --check` 和 `git diff --check`。修复缺陷先写失败的测试。没跑过的测试不得写成通过。
>
> **测试环境：**
> - Android：先运行 `. /Volumes/TBU/Android/env.sh`，模拟器名 `lingxi_api36`（API 36 arm64）。在 `platform-only/android` 用 `sh gradlew` 编译。不要用 Windows11，它跑不稳模拟器。
> - `Windows-test`：Rust 由 rustup 管理；NSH 0.10.0 在 `%LOCALAPPDATA%\nsh-0.10.0`，已装 Inno Setup 6.7.3。命令写成 `.ps1`，用 `scp` 传过去，再以 `pwsh -NoProfile -File` 运行。TSF 测试和 `nsh test` 要用临时计划任务在登录桌面里运行，在 SSH 会话里会失败或停住。宿主测试需要 `Git\usr\bin` 里的 `openssl`。
> - `Debian-test`：fcitx5 5.1.12。可参考本机脚本 `.superpowers/sdd/2026-12-22-auxiliary-code-tables/linux-check.sh`。它上传脚本所在检出的源码，要测 worktree 时须复制到该 worktree 的相同位置再运行。
> - 两台虚拟机上一轮的测试文件已清空，本轮需重新上传源码和词库。完成后只删除本轮创建的文件；`Debian-test` 的 `~/lingxi-voice-eval-20261218` 属于其他任务，不要动。
> - TBU 外置盘曾多次掉线。未提交的改动要在系统盘留备份。
>
> **完成时报告：** CI 各任务的结果；笔画表的字数、摘要和差异原因；各平台用真实笔画表测了什么、没测什么及原因；按键与解析耗时的 P50/P95/P99；功能缺口的处理结果；需要我决定的事项。区分「已修改」「已测试」「已发布」。
