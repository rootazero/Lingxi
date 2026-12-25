# 可重复构建辅助码资源

辅助码属于共享 Rust 引擎的数据资源，与拼音词库独立构建。码表缺失、损坏或未启用时，L1 拼音输入继续工作。App 安装包不含任何码表；笔画、万象、墨奇作为可选资源随词库版本发布，由用户按需下载。笔画表的构建产物必须带齐下列五个文件并通过同一个校验器，其中审计清单只留档，不作为发布资源：

- `aux-strokes.tsv`：单字笔画码，运行时使用 `stroke` 词码派生规则。
- `aux-strokes-manifest.json`：来源、SHA-256、覆盖统计和逐字来源。
- `aux-strokes-metadata.json`：发布用精简元数据，发布校验器按它校验表摘要，并与审计清单逐字段比对。
- `NOTICE-auxiliary.txt`：CNS 授权选择及大陆标准来源说明。
- `LICENSE-OFL-1.1.txt`：CNS 数据所选授权的完整文本。

生成物与原始下载保存在被 Git 忽略的 `core/data/`，不提交第三方原始文件。工具、原始测试夹具和授权说明纳入版本控制。不使用 msime/qingjian 的实现、码表、PRC 覆盖表或测试夹具。

## 官方输入

将以下原始文件放入 `core/data/sources/auxiliary/`：

| 本地文件 | 官方来源 | SHA-256 |
| --- | --- | --- |
| `Properties.zip` | <https://www.cns11643.gov.tw/opendata/Properties.zip> | `3d56ef14cc8099893245dac58fe4718d2fa64812b9159352a98a4588ad3efa5c` |
| `MapingTables.zip` | <https://www.cns11643.gov.tw/opendata/MapingTables.zip> | `4502fcf7b433d679dee51127298929543ec7f4aa99be93cd219df1552bc3d2bf` |
| `gf0023-2020.pdf` | [教育部 GF 0023—2020 正文](https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf) | `0ff0890afc34c5e486edeebafb05350dec69a7bf0d1d75044d7d3f7b722ec3d0` |

`package_strokes.py` 固定了这三个摘要，任一文件不符就报错退出，不写任何文件。CNS 的两个 ZIP 会在原地址更新，官方不提供固定版本；教育部的 PDF 地址会从 HTTPS 跳转到 HTTP。所以本地文件要妥善保留。要采用新版文件时，先比较新旧码表，再同时更新脚本里的输入摘要、码表摘要和本文的字数。

CNS 官方授权入口是 <https://data.gov.tw/dataset/5961>；选择其提供的 OFL 1.1 授权。GF 标准不被重新声明为 OFL：仅从其数值文字层提取 Unicode、笔画编号和计数事实，不复制 PDF、字体、字形或排版作品。详情见 `core/assets/licenses/cns11643/NOTICE-auxiliary.txt`。

需要 Python 3 和 Poppler 的 `pdftotext`。从 `core/` 运行：

```sh
make auxiliary-pack
python3 tools/auxiliary/verify_strokes.py --directory data/out
```

也可通过 `AUX_SOURCES` 和 `OUT` 指定缓存目录与输出目录。流水线不联网：提取官方 ZIP → 提取 GF PDF 数值 → 合并 → 生成来源清单 → 复制授权说明 → 发布校验。PDF 提取同时校验每条印刷笔画数、全部连续编号 `0001..8105` 和 8,105 个不重复字符；异常会拒绝生成。

大陆标准覆盖的所有字符必须有大陆笔顺，CNS 只补充标准以外的字符，不能悄悄混用两岸笔顺。同一 CNS 字符有歧义且无大陆覆盖时不生成该字。逐字来源、输入文件 SHA-256 和表文件 SHA-256 随资源保留。

用上述文件构建的结果（2026-12-25）：76,388 个单字，其中大陆规范字 8,105 个、CNS 补充 68,283 个，大陆缺字为 0。表文件 SHA-256：`a4d1f2e5bd6534905625eab7e3812bf637e6448f4bb45615487c3add0acfd081`，打包时同样核对。这些是资源覆盖统计，不是输入延迟或候选准确率指标。

2026-11-13 曾记录 77,052 字（表摘要 `a3bb2a32a4147648d46368f8c207ada153057127ea5991c7a6f1bd407240fab6`），多 664 字。当时的输入文件没有保留，差异原因未知。已确认的是当时的输入与现在不同：即使现有映射表里的每个汉字都有笔顺，也只有 77,041 字。官方现版与 GitHub 镜像 `yintzuyuan/CNS11643-OpenData` 的四个历史版本（2024-09 至 2026-03 的数据）只得到 76,380–76,401 字，都无法重现该数字。

## 运行时规则与导入

笔画码为 `h` 横、`s` 竖、`p` 撇、`n` 点/捺、`z` 折。单字取前四笔加末笔；不足五笔保留全部。词码：二/三字词取每字首笔，四字及以上取前三字与末字首笔。整段文本必须全部由表中有编码的汉字构成，包含非 BMP 汉字；不跨越缺码字、Latin、组合符或变体选择符派生。显式整词编码优先。

自定义导入接受 UTF-8 `文本<TAB>小写码`，并兼容 `字=小写码`。默认显式词条模式 `none`，可选择 `first-last` 或 `stroke`；当前只激活一张表。限制：16 MiB、250,000 条输入记录、文本最多 64 个 Unicode 标量、码长 1–16 个 `a-z`。无效行和重复记录计入跳过数；全无有效记录则拒绝替换现用表。导入预览与正式安装都调用 Rust 的同一解析器。

## 验证

从本目录运行 `python3 -m unittest discover -v`，测试使用独立原创小夹具，覆盖大陆优先、缺字/冲突拒绝、非 BMP、CNS 歧义、PDF 两栏与重排文字层、分离计数标签、印刷笔画数不符。

Rust 辅助码测试覆盖独立输入段、候选索引与分页、双拼分号优先、原始编码上屏、部分选择、空辅助段、删除/退出、无匹配和配置幂等。FFI 的正式资源测试以 `好 → zphzh` 检查从资源装载到过滤及选词上屏的完整链路。设置 `LINGXI_REQUIRE_REAL_RESOURCES=1` 时，缺少正式资源会失败而非跳过；运行 Cargo 仍须遵循项目的内存门禁与构建锁规则。

# 从万象源表生成辅助码表

辅助码表由脚本从固定版本的万象源表生成，产物在 `core/data/out/auxiliary/`（被 Git 忽略，不提交）。

## 输入

唯一输入是万象仓库固定提交的 `custom/aux_code.csv`：

- 上游：<https://github.com/amzxyz/rime-wanxiang>
- 钉死提交：`fd18632ccd29d2356731aa7070169f08666f1c20`
- 文件 SHA-256：`7c53eb354fc1fc4fb7a7b87a9aea0c6204346234ed70bb36375957f80c8c7131`

摘要不符时构建直接失败，不产出任何文件。

## 拆段规则

单元格可含多个码，分隔符为 `,`、全角 `｜` 或 `|`。每段去空白后必须**整体**匹配 `[^a-z]*[a-z]{2}`，否则整段计入无效段报告；有效段取末尾两个小写字母为码。同一单元格的多个码各占一行。结果按（文字，码）码点排序，每行 `文字<TAB>码`，UTF-8，无表头，相同输入必得相同字节。

## 授权登记

生成器内置九套方案的登记信息（记录数、无效段数、表 SHA-256、授权状态）。记录数、无效段数或表摘要任一与登记不符即构建失败，防止上游静默变化。实际无效段数与登记不符同样失败。

| id | 记录数 | 无效段 | 状态 |
| --- | ---: | ---: | --- |
| `wanxiang` | 46206 | 0 | 可发布 |
| `moqi` | 46102 | 0 | 可发布 |
| `yehe` | 46554 | 4 | 待授权 |
| `ziranma` | 55965 | 1 | 待授权 |
| `tiger` | 43158 | 13 | 待授权 |
| `wubi-prefix2` | 40815 | 0 | 待授权 |
| `hanxin` | 8329 | 0 | 待授权 |
| `shouyou` | 20888 | 2 | 待授权 |
| `shouyou-plus` | 8070 | 0 | 待授权 |

只有 `wanxiang` 与 `moqi` 取得授权，可进入官方发布。其余七套只能本机生成：`source_kind=user_import`，ID 加 `local-` 前缀（如 `local-ziranma`），不随官方版本分发。墨奇码制的 MIT 原文与来源说明见 `core/assets/licenses/moqi/`。

## 两种输出

```sh
make auxiliary-wanxiang WANXIANG_CSV=/path/to/aux_code.csv AUX_MODE=release
make auxiliary-wanxiang WANXIANG_CSV=/path/to/aux_code.csv AUX_MODE=local
```

- `release`：只输出已授权方案，每个方案产出 `<id>.tsv`、`<id>-metadata.json`、`NOTICE-<id>.txt`。
- `local`：输出全部九套方案，每个方案产出 `local-<id>/table.tsv` 与 `local-<id>/manifest.json`。

两种模式都先写临时目录，逐表用 `verify_manifest.validate` 校验通过后才改名到目标目录；校验失败不留半套产物。目标目录会被整个替换；如果顶层有本模式产物以外的名称，脚本拒绝执行，原文件不动。检查只看顶层名称，不要把自己的文件放进 `local-<id>/`，重新生成时会被删除。元数据字段与 `verify_manifest.REQUIRED_FIELDS` 一致但不含 `compatibility`，`word_rule` 为 `first_last`。

## 笔画元数据瘦身

`aux-strokes-manifest.json` 是审计用完整清单，保留逐字来源与区域差异；打包时另外输出 `aux-strokes-metadata.json`，只含展示和校验字段加 `source_urls`，不含 `characters` 与 `regional_differences`，发布使用后者。
