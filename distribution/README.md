# 官方词库的发布与撤回

本文只讲词库。构建各平台的 App 安装包见 [App 标准构建流程](app-release.md)。

词库在维护者的电脑上构建和组装，GitHub 只负责核对、发布和更新渠道。原因是部分原始文件不在 Git 中，其中笔画码表的上游压缩包会滚动更新，在别处无法重建同样的产物。设计依据见[辅助码与按需下载设计 6.5 节](../docs/superpowers/specs/2026-12-22-auxiliary-code-tables-design.md#65-下载地址)。

- 附件：本仓库的 GitHub Releases，标签为 `dict-<版本号>`，版本号就是发布日期 `YY.M.D`，月和日不补零，例如 `27.3.1`。默认一天最多发布一版；当天要再发紧急修复版时，用下一天的日期，例如 `27.3.1` 之后是 `27.3.2`，并在发布说明里写明实际日期；第二天若还要发版，继续往后顺延。2026-12-27 及以前的旧编号（如 `2026.12.27.1`）仍然有效，也可以撤回。
- 渠道：`dictionary-channel` 分支的 `channels/stable.json`。所有客户端只读这个文件来决定下载哪个版本。
- 已发布的附件不能修改或覆盖。出错时撤回，再用新版本号发布。

## 一次性准备

在仓库的 Settings → Environments 中新建 `dictionary-stable`，把仓库所有者设为 Required reviewers，并只允许 `main` 分支使用。**没有这个设置，工作流会跳过人工批准直接发布。**

## 发布

需要 Python 3.11 以上和已登录的 `gh`。

1. 按[词库治理规程](../docs/governance/dictionary-management.md)和[辅助码资源工具说明](../core/tools/auxiliary/README.md)生成 `core/data/out`，并通过其中的检查。
2. 把当前提交推送到 `main`，然后组装。脚本会检查每个来源的许可全文都已随附：

   ```bash
   python3 distribution/assemble.py --data core/data --release-id 27.3.1 --output target/releases/27.3.1
   ```

3. 用真实引擎检查组装结果，在 `target/releases/27.3.1` 中运行 `lingxi validate-resources --base base.lx --domain domain.lx --english english-words.tsv --emoji emoji-annotations.tsv --emoji-search emoji-search.tsv --levels levels-en.tsv`。
4. 写好发布说明，上传草稿。记下输出的清单 SHA-256：

   ```bash
   python3 distribution/publish.py draft --directory target/releases/27.3.1 --notes notes.md
   ```

5. 在 Actions 中运行 `dictionary-release`，选择 `publish`，填写版本号和清单 SHA-256。
6. `check` 任务通过后，核对草稿的文件和许可，再批准 `release` 任务。它会发布草稿、匿名下载全部文件复验，最后更新渠道。

中途失败时，用同样的输入重新运行即可。已经发布的文件只会重新核对，不会被替换；复验没通过时渠道保持原样。

渠道更新后，raw.githubusercontent.com 的缓存可能让客户端晚几分钟看到新版本。

## 撤回

运行 `dictionary-release`，选择 `withdraw`：

- `release_id`：要撤回的版本。
- `replacement`：换回的版本，必须已经发布过。可以留空，但这样新用户会暂时装不了词库；已安装的用户继续使用现有词库。
- `manifest_sha256`：换回版本的清单 SHA-256，可在 `dictionary-channel` 分支的历史中找到。

撤回和换回写入同一次提交。撤回过的版本号不能再次发布。

## 发布门禁

`release.py` 在组装、核对草稿和更新渠道时都会检查：

- 首次下载范围：默认资源及其依赖不能含辅助码或五笔，扩展词库只允许 `official-domain`。[共用样例](fixtures/resource-scope/cases.json)供各平台测试使用。
- 文件名必须与资源类型相符，非辅助码资源不能夹带辅助码表。
- 官方辅助码只有 `builtin-strokes`、`wanxiang` 和 `moqi`。每套表必须有唯一的元数据文件和许可，元数据须与表内容一致。
- 带五笔 86 的版本只能进入 `wubi86-v1` 系列，其余进入 `lx1`，旧客户端因此不受影响。五笔 86 的来源尚未通过审查，见[审查记录](wubi86-source-review.md)。

这些检查不能代替第 1、3 步的原生格式检查和许可审查。

## 开发

- 测试：`cd distribution && python3 -m unittest`。
- 本机渠道：`dev_local_channel.py` 启动只供开发使用的渠道，不要发布它生成的文件。
- `fixtures/synthetic-*` 是虚构数据，供各平台测试使用。
