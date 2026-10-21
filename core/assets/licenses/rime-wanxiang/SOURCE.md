# rime-wanxiang（万象拼音词库）

- 上游：https://github.com/amzxyz/rime-wanxiang
- 钉死版本：commit `242d79e8a04a4c42d348213bcb1ee6589dd4b8bf`（= tag `v18.1.4`，2026-10-17
  18:20:43 +0800）。`v18.1.4..HEAD` 对 `dicts/` 零差异（`git describe --tags` 为
  `v18.1.4-3-ged55bd5c`），所以钉 commit 与钉 tag 等价。
- 许可：CC-BY-4.0（依据：仓库根目录 `LICENSE`，`tools/corpus/sources.toml` 同步登记）。
- 取用范围：`dicts/{zi,jichu,diming}.dict.yaml` 三本词表 —— `zi` 单字表（同时作为
  `import-rime --char-table`）、`jichu` 基础词组表（主要词量来源）、`diming` 地名表。
  三者经 `corpus lexicon wanxiang`（`core/tools/corpus/corpus/lexicon/wanxiang.py`）
  清洗后由 `lx-build import-rime` 生成 `vocab-rime.tsv`（2026-10-22 P4 起是**默认**大而全词源），
  用于 `base.lx` 与 `base-wx.lx` 两本产物（两者共用同一份 `vocab-base.tsv`，只差计数语料）。
- 清洗规则（上游文件不能直接喂 `import-rime`：`rime.rs` 对权重列 `field.parse()`，
  遇到非数字即 `bad weight` 中止整个文件）：
  1. 权重尾缀 `N` / `s` → 只保留数字部分（如 `6N` → `6`）；
  2. 缺权重列 → 补 `0`（权重由 `count` 阶段用自有语料重算，不依赖上游权重）；
  3. 丢弃非汉字文本（`·`、`〇`、阿拉伯数字等）；
  4. 丢弃音节数 > 8 的行（阈值同 `crates/dict/src/record.rs` 的 `MAX_SYLLABLES`）；
  5. 权重既非纯数字也无 `N` / `s` 尾缀 → 丢弃（语义未知，不猜数字）。
  全量实测（2026-10-21，`make lexicon-wanxiang`）：上游 1,634,038 数据行 → 写入 1,632,604
  （清洗 29 行：尾缀 14 + 缺权重 15）、丢弃 1,434 行（超 8 音节 1,428 + 非汉字 6）。逐类计数见
  `docs/data/reports/2026-10-21-lexicon-wanxiang.md`（`data/generated/report-lexicon-wanxiang.md`
  的副本）。

## 产物许可后果

- `base-wx.lx`（`comprehensive-wanxiang`）：语料只用 LCCC（MIT），整条许可栈是
  `CC-BY-4.0 AND MIT AND Unicode-3.0`，全宽松。
- `base.lx`（`comprehensive`）：词表同样来自上述三本，但语料含中文维基（`CC-BY-SA-3.0 AND
  GFDL-1.3-or-later`），维基派生的语言模型是 share-alike，所以**整个 `base.lx` 按
  `CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0` 传播**，而不是 CC-BY-4.0。
  本层数据本身的义务不变（CC-BY-4.0 署名）；变的是整包许可，因为派生统计量带上了维基的
  同许可要求。两者都是首启下载、不进安装包。

## 排除的文件（取用范围的边界）

| 文件 | 不取用的理由 |
| --- | --- |
| `en.dict.yaml` | 73,159 行零 CJK；CHANGELOG `6647` 与 commit `dde7bf35`（`dict(en): 同步雾凇英文词库并去重`）证明它派生自 GPL-3.0 的雾凇 / rime-ice 英文词库，现存 20,170 条仍与上游逐字节同源。**这是排除它的决定性理由**：含 GPL 派生数据，不能进 `base.lx` / `base-wx.lx`（前者是 CC-BY-SA 层，后者是 CC-BY-4.0 层，都不接受 GPL 派生数据）。 |
| `mixed`（中英混合） | 键空间不是纯拼音音节，.lx 无法编码。 |
| `abbrev` / `t9_abbrev` | 简写键 / 九键键位，不是拼音音节。 |
| `cuoyin`（错音） | 4 列，`code` 列是**错误读音**（如 `饮鸩止渴 yǐn jiù zhǐ kě`，正确读音是 `zhèn`）；进主词库等于教错读音。 |

## 许可风险（如实记录，不美化）

1. 仓库仅根目录一份 CC BY 4.0 声明，`dicts/` 没有逐文件声明；
2. 正文层面无具名上游，只有「32GB 多领域语料」「分词语料」这类说法；
3. git 历史在 `274c2e8d` 被重置，中文词表的上游无法用 git 追溯；
4. `jichu` 与 rime-ice 的 `cn_dicts` 纯文本重叠 60.19%，**既不能证明派生，也不能证明
   独立**；
5. 结论：本层按上游声明的 CC-BY-4.0 履行署名义务（NOTICE 列出来源、保留 LICENSE
   全文、写明 tag / commit），残余不确定性记录在此。排除 `en.dict.yaml` 后，本层不含
   已知的 GPL 派生数据。

## 文件说明

- 本目录除仓库名、URL、commit、许可 id 与上述说明外，不包含任何取自 rime-wanxiang 的
  词条、注释或权重。
- `LICENSE` 是 `data/raw/rime-wanxiang/LICENSE` 的原样复制（下载自上面钉死的 commit），
  sha256 `9e5f1b3c610b9c2da5c313bf81d577a7d1acec686bdb0384edefa6df0f90cd94`。
- `base.lx` / `base-wx.lx` 都不随 App 打包，只在宿主应用首次启动时下载。
- `make download` 会把整个仓库浅克隆到 `data/raw/rime-wanxiang/`（含未被取用的 `custom/`
  等目录，其中 `custom/jm_flypy.txt` 为商业输入法导出件，**永远不读、不入库**）；清洗脚本
  只按 `dicts/zi.dict.yaml`、`dicts/jichu.dict.yaml`、`dicts/diming.dict.yaml` 三个固定路径
  读文件。
