# 可重复构建笔画辅助码资源

辅助码属于共享 Rust 引擎的数据资源，与拼音词库独立构建。码表缺失、损坏或未启用时，L1 拼音输入继续工作。正式 macOS/iOS 完整资源包必须带齐下列四个文件并通过同一个发布校验器：

- `aux-strokes.tsv`：单字笔画码，运行时使用 `stroke` 词码派生规则。
- `aux-strokes-manifest.json`：来源、SHA-256、覆盖统计和逐字来源。
- `NOTICE-auxiliary.txt`：CNS 授权选择及大陆标准来源说明。
- `LICENSE-OFL-1.1.txt`：CNS 数据所选授权的完整文本。

生成物与原始下载保存在被 Git 忽略的 `core/data/`，不提交第三方原始文件。工具、原始测试夹具和授权说明纳入版本控制。不使用 msime/qingjian 的实现、码表、PRC 覆盖表或测试夹具。

## 官方输入

将以下原始文件放入 `core/data/sources/auxiliary/`：

| 本地文件 | 官方来源 |
| --- | --- |
| `Properties.zip` | <https://www.cns11643.gov.tw/opendata/Properties.zip> |
| `MapingTables.zip` | <https://www.cns11643.gov.tw/opendata/MapingTables.zip> |
| `gf0023-2020.pdf` | [教育部 GF 0023—2020 正文](https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf) |

CNS 官方授权入口是 <https://data.gov.tw/dataset/5961>；选择其提供的 OFL 1.1 授权。GF 标准不被重新声明为 OFL：仅从其数值文字层提取 Unicode、笔画编号和计数事实，不复制 PDF、字体、字形或排版作品。详情见 `core/assets/licenses/cns11643/NOTICE-auxiliary.txt`。

需要 Python 3 和 Poppler 的 `pdftotext`。从 `core/` 运行：

```sh
make auxiliary-pack
python3 tools/auxiliary/verify_strokes.py --directory data/out
```

也可通过 `AUX_SOURCES` 和 `OUT` 指定缓存目录与输出目录。流水线不联网：提取官方 ZIP → 提取 GF PDF 数值 → 合并 → 生成来源清单 → 复制授权说明 → 发布校验。PDF 提取同时校验每条印刷笔画数、全部连续编号 `0001..8105` 和 8,105 个不重复字符；异常会拒绝生成。

大陆标准覆盖的所有字符必须有大陆笔顺，CNS 只补充标准以外的字符，不能悄悄混用两岸笔顺。同一 CNS 字符有歧义且无大陆覆盖时不生成该字。逐字来源、输入文件 SHA-256 和表文件 SHA-256 随资源保留。

2026-11-13 的官方输入构建结果：77,052 个单字，其中大陆规范字 8,105 个、CNS 补充 68,947 个，大陆缺字为 0。表文件 SHA-256：`a3bb2a32a4147648d46368f8c207ada153057127ea5991c7a6f1bd407240fab6`。这些是资源覆盖统计，不是输入延迟或候选准确率指标。

## 运行时规则与导入

笔画码为 `h` 横、`s` 竖、`p` 撇、`n` 点/捺、`z` 折。单字取前四笔加末笔；不足五笔保留全部。词码：二/三字词取每字首笔，四字及以上取前三字与末字首笔。整段文本必须全部由表中有编码的汉字构成，包含非 BMP 汉字；不跨越缺码字、Latin、组合符或变体选择符派生。显式整词编码优先。

自定义导入接受 UTF-8 `文本<TAB>小写码`，并兼容 `字=小写码`。默认显式词条模式 `none`，可选择 `first-last` 或 `stroke`；当前只激活一张表。限制：16 MiB、250,000 条输入记录、文本最多 64 个 Unicode 标量、码长 1–16 个 `a-z`。无效行和重复记录计入跳过数；全无有效记录则拒绝替换现用表。导入预览与正式安装都调用 Rust 的同一解析器。

## 验证

从本目录运行 `python3 -m unittest discover -v`，测试使用独立原创小夹具，覆盖大陆优先、缺字/冲突拒绝、非 BMP、CNS 歧义、PDF 两栏与重排文字层、分离计数标签、印刷笔画数不符。

Rust 辅助码测试覆盖独立输入段、候选索引与分页、双拼分号优先、原始编码上屏、部分选择、空辅助段、删除/退出、无匹配和配置幂等。FFI 的正式资源测试以 `好 → zphzh` 检查从资源装载到过滤及选词上屏的完整链路。设置 `LINGXI_REQUIRE_REAL_RESOURCES=1` 时，缺少正式资源会失败而非跳过；运行 Cargo 仍须遵循项目的内存门禁与构建锁规则。
