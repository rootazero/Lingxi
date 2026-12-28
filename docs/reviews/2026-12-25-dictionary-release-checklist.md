# 词库与辅助码正式发布前清单（2026-12-25）

现状（2026-12-27 更新）：仓库已公开，首个正式词库 [`dict-2026.12.27.1`](https://github.com/rootazero/Lingxi/releases/tag/dict-2026.12.27.1) 已发布，带笔画、万象、墨奇三套码表。这次由人工用 `distribution/assemble.py` 和 `distribution/release.py` 组装、上传和核对，没有使用第 2 节的工作流。

- 渠道地址：`https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json`，存放在只含渠道文件的 `dictionary-channel` 分支。
- 2026-12-28 更新　Linux、macOS、iOS 模拟器、Android 模拟器和 Windows 均已用正式渠道从空状态首次下载。macOS 使用测试宿主。Windows 补测了安装后的设置页下载。iOS 模拟器用万象验证了键盘筛选、无匹配提示、退格和上屏。分平台结果和未覆盖项见[验证记录第 2.3 节](2026-12-22-auxiliary-code-tables-validation.md)。
- 撤回与恢复：2026-12-27 在本机用真实词库、真实发布命令和 `lingxi-dict` 演练通过，没有改动线上渠道。
- 发布流程已改写，第 2 节的各项均已处理，操作步骤见[发布说明](../../distribution/README.md)。工作流本身还没有在 GitHub 上运行过。
- `dictionary-channel` 分支已禁止强推和删除。
- `dictionary-stable` 环境已建立，审批人为仓库所有者，只允许 `main` 使用。

以下为发布前的记录。

下面的事项按先后排列，前一组没完成时，后一组无法验证。

## 1. 需要仓库所有者决定

| 决定 | 为什么现在要定 | 建议 |
| --- | --- | --- |
| 怎样让词库附件能匿名下载 | 仓库是私有的，未登录的客户端下载 Release 附件会失败，所有平台的首次安装都拿不到基础词库 | 把本仓库改为公开。若暂时不能公开，就先不发布，或改用官网托管附件；后者会改变“用本仓库 Releases”的既有决定 |
| 渠道文件放在哪里 | 渠道地址编译进安装包，换地址就要重新发布各平台的 App | 有官网域名就用官网上的固定地址；没有就用本仓库一个只存渠道文件的受保护分支，不让发布机器人直接推送 `main` |
| 谁批准发布 | 工作流的 `publish` 任务依赖 `dictionary-stable` 环境的人工批准；环境没有配置审批人时会直接发布 | 发布前先在仓库设置里建好该环境，审批人设为仓库所有者 |
| 其余七套辅助码方案 | 野鹤、自然码、虎码首末、五笔前 2、汉心码、首右、首右 Plus 没有再分发授权 | 首次发布只带笔画、万象、墨奇。取得书面授权后再逐套加入 |

## 2. 需要改写的发布流程

`distribution/repository/`（已删除）当时仍按“另建词库仓库”编写。既然改用本仓库的 Releases，以下各处要改。它们取决于第 1 节的渠道位置，所以本轮只列出，没有改动。

| 位置 | 现在 | 应改为 |
| --- | --- | --- |
| `.github/workflows/release.yml` 的位置 | 在 `distribution/repository/` 下，GitHub 不会运行 | 移到仓库根目录的 `.github/workflows/` |
| 标签与下载地址 | 直接用 `$RELEASE_ID` | 用 `dict-$RELEASE_ID`；创建时加 `--latest=false`，避免词库版本成为仓库首页的“最新版本” |
| 工具检出 | 用 `LINGXI_TOOL_REPOSITORY` 检出另一个仓库 | 检出本仓库中 `tool_revision` 指定的提交 |
| `build.sh`、`recipe.json`、`CHANGELOG.md` | 由词库仓库提供，本仓库没有 | 在本仓库新增并评审。本机试运行用的配方见第 4 节 |
| 源码路径 | `verify_release_series.py`、`channels/stable.json` 按仓库根目录引用 | 改为实际路径 |
| 渠道提交 | 推送到触发工作流的分支 | 推送到选定的渠道分支 |

构建还依赖不在 Git 中的原始文件。笔画码表的三个官方文件须自行长期保存：CNS 的两个 ZIP 会滚动更新，官方不提供固定版本。打包脚本会核对摘要，换了文件就报错。地址和摘要见[资源工具说明](../../core/tools/auxiliary/README.md)。

## 3. 各平台的渠道地址

渠道文件能匿名访问后，打包时传入同一个 HTTPS 地址：

| 平台 | 设置 | 缺少时 |
| --- | --- | --- |
| macOS | 环境变量 `LINGXI_DICTIONARY_CHANNEL_URL` | DMG 构建报错 |
| iOS | 环境变量 `LINGXI_DICTIONARY_CHANNEL_URL` | 打包报错 |
| Windows | 环境变量 `LINGXI_DICTIONARY_CHANNEL_URL` | 打包报错 |
| Android | Gradle 属性 `lingxiDictionaryChannel` | 能打包，但应用里不能下载词库；发布前须人工确认已设置 |
| Linux | 编译 `lingxi-dict` 时的环境变量 `LINGXI_DICTIONARY_CHANNEL_URL` | 能编译，但不能下载词库；发布前须人工确认已设置 |

## 4. 已在本机试运行的步骤

使用 `core/data/out` 的真实资源，地址为不存在的 `example.invalid`：

- 生成 20 项资源，共 174,360,652 B，内容与许可检查通过。
- 首次安装需要基础词库、官方 domain 及其依赖，共 172,602,743 B。未计入按规则同样随首次安装下载的码表元数据与许可小文件。
- `lx1` 系列检查与渠道文件生成通过。
- 五种错误输入都被拒绝：重复输出、系列不符、使用已撤回的编号、把辅助码设为默认资源、打包后文件被改动。

本节记录 2026-12-25 当时的本机试运行。此后已核对线上 21 个附件的匿名下载和摘要，并在本机演练撤回与恢复。词库发布工作流的实际执行情况见文首。

## 5. 发布当天

1. 用新的 `YY.M.D` 编号（当天再发时用下一天的日期）运行工作流，只生成草稿。
2. 核对草稿中的文件数量、大小和许可，然后批准 `dictionary-stable`。
3. 在未登录的机器上下载清单和全部附件，核对 SHA-256。工作流也会做这一步，失败时不更新渠道。
4. macOS、iOS、Windows、Android 各用一个空配置目录首次启动：只下载必需资源，拼音可用；再下载笔画、万象、墨奇各一次，并切换、删除。
5. 出错时不改已发布的附件：把编号加入 `withdrawn_release_ids`，渠道改回上一个可用版本。首次发布没有可回退的版本，因此第 4 步通过之前不要对外发布 App。

## 6. App 发布的其他前提

- macOS 目前是 ad-hoc 签名，没有公证，其他用户的 Mac 会拦截。
- Windows 的“所有用户”安装需要受公众信任的代码签名。取得之前，自己的机器按 [自签名安装包的标准步骤](../../platform-only/windows/README.md#current-standard-self-signed-installer) 构建和安装，不对外分发。
- 完成[系统输入法打字检查](../guides/2026-12-25-system-input-method-checklist.md)。
