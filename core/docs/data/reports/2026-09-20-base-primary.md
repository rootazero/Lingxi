# base 重建报告：主读音平局修正（`import-rime --primary`）

- 日期：2026-09-20；命令：`make all DATA=../../../data`（worktree 内 `data/` 是主 checkout 的
  gitignored 目录，`DATA` 变量指过去；效果等同仓库根下的 `make all`）；耗时：18:04:10 → 18:08:10
  （约 4 分钟）。比 spec 估算的 ~20 分钟快很多：`download` 全部 `skip`（原始语料/词典已在主
  checkout 缓存），且本次 `cargo run --release` 复用了本机已热的依赖编译缓存（`target/release/`
  下 `lx-build`、`lingxi` 两个二进制的 mtime 落在本次运行窗口内，即确有重新编译，只是耗时很短，
  不是跳过编译）。
- 变更：`vocab` 目标的 `import-rime` 加一行 `--primary data/raw/pinyin-data/kMandarin_8105.txt`
  （份额用默认值 0.8，只动同一文本内并列最高先验的读音集合：T 内每个读音按「音节与该位汉字主读音
  相同的位数」打分，唯一最大者拿 T 总质量的 0.8，其余 T 成员均分剩下的 0.2；T 以外的读音不动；
  无唯一最大者保持原平局并计数）。`import-seed` 已有同参数，未改动。

## import-rime 平局统计

| tied texts | broken | kept |
|---:|---:|---:|
| 11,989 | 11,809 | 180 |

`primary table: 8103 chars (2 unmappable)`——kMandarin_8105.txt 共 8105 行声明，8103 个字映射到
音节表，2 个映射不到（跳过，不参与打分）。

残余平局样例（来自 `data/generated/import-base-samples.md`，不含在本报告；此处只写数量）：180
组文本仍无唯一胜出读音（T 内最高分并列），文件里最多记录 20 条抽样，未提交。

## 先验变化抽样

| 文本 | 重建前 | 重建后 |
|---|---|---|
| 这 | zhei 0.5 / zhe 0.5 | zhe 0.8 / zhei 0.2 |
| 地 | de 0.5 / di 0.5 | di 0.8 / de 0.2 |
| 得 | de 0.5 / dei 0.5 | de 0.8 / dei 0.2 |
| 长 | chang 0.5 / zhang 0.5 | zhang 0.8 / chang 0.2 |
| 行 | hang 0.5 / xing 0.5（heng 0 不变） | xing 0.8 / hang 0.2 / heng 0 |

长：kMandarin 声明 `zhǎng`，行内标注 `-> cháng` 待验证；代码按规则只取 `#` 前的声明值、忽略
`->`/`?` 校验标注，故判 `zhang` 胜出。

行：kMandarin 声明 `xíng`，标注 `-> háng`；同样照声明取 `xing` 胜出。

以上五字的重建后先验取自 `data/generated/vocab-base.tsv`（`grep -P "^这\t|^地\t|^得\t|^长\t|^行\t"`），
与预期完全一致。

## 产物

| 文件 | 重建前字节 | 重建后字节 | build_id |
|---|---:|---:|---|
| base.lx | 61,013,464 | 61,017,936 | `0xae3c18b32be5efe1` |
| seed.lx | 6,814,344 | 6,814,344（相同） | `0xc1804af6fbea914b` |

base.lx 字节数变化（+4,472 字节）来自语言模型打包阶段：`report-base.md` 显示 `pairs after
prior split` 从对应的重建前基线变为按新先验重新拆分后的 12,446,309，`kept pairs`
从 6,377,739 变为 6,378,402（词条数不变，仍是 600,000；`min_bigram`/`per-row cap` 的裁剪结果
随先验小幅变化属预期）。`base.lx` 与 `seed.lx` 的 `build_id` 未与重建前的旧值比对（Step 1
基线未记录旧 `build_id`），但按配方文档规则，`vocab-base.tsv` 字节变化必然导致 `build_id`
变化，属预期。

counts 目录 md5 重建前后一致：**是**（`data/generated/counts/base/{unigram,bigram}.tsv`
的 md5 逐字节相同——count 阶段的最大概率切词不看先验，`--primary` 只改先验分配，不改切词/计数
本身，符合预期）。

## 留出集

| 集合 | kept | dropped | ties-kept | 含 `zhei` 的行（前/后） |
|---|---:|---:|---:|---|
| heldout-wiki | 19,925 | 75 | 180 | 74 / 1 |
| heldout-lccc | 19,986 | 14 | 180 | 145 / 2 |

`zhei` 残留的 1（wiki）/2（lccc）行是真读 zhèi 的词（如「这一」类被短语表覆盖、非单字「这」
平局判定影响的条目），远小于重建前，符合预期；两集合的 `ties-kept: 180` 与 import-rime 报告的
`kept`（残余平局）一致，因为 `keys` 的平局计数是对同一份 `vocab-base.tsv` 按文本统计并列最高
先验，口径相同。

## 探针

`cargo run --release -q -p lx-build -- report data/out/base.lx --word 这 --top 5`：

```
这 (id 555013, logp -7.190):
  的 -4.334
  和 -4.972
  导致 -4.991
  可能是 -5.022
  意味 -5.122
这 (id 557470, logp -8.515):
  的 -4.273
  导致 -4.799
  和 -4.817
  可能是 -4.829
  意味 -4.928
```

`cargo run --release -q -p lingxi-cli -- query zhe --dict data/out/base.lx --limit 3`：

```
preedit: zhe
1. 这  [3 keys]
2. 者  [3 keys]
3. 镇  [3 keys]
```

两条探针都在预期范围内：`report --word 这` 给出两个「这」读音对应的独立 id（zhe/zhei 两条
vocab 记录），`query zhe` 把「这」排在候选第一位，符合 zhe 现在拿到 0.8 主先验份额的预期。
