# 独立拼音解码器（离线实验）

给定完整、已切分的规范音节，双向 GRU 逐位置输出汉字分数。它没有前文输入，也没有 L1 文本接口。仅供本地实验。macOS 可用[独立解码器](../../../../apple/macos/Sources/LocalContextModel/PinyinDecoder.swift)在隔离测试中显式选择包，默认关闭。模型走异步本地调度，读音证明和补充槽位见[接入验证](../../../../docs/eval/2026-12-29-dictionary-accuracy.md#macos-本地接入验证)。实验包及任何原始、派生语句都留在工作树的 `target/`。

## 数据和使用边界

唯一文本输入是任务 4 的 `target/accuracy/discovery/train-wikipedia.tsv`（`wikimedia/wikipedia`，`20231101.zh`）。处理前校验文件、来源注册表、开发集与验音词表摘要。沿用原导出对留出与 LCCC 重叠的排除，不读取 LCCC 作为训练、验证或测试输入。原始文本按页混合 CC BY-SA 3.0 和 4.0。保守地将本地权重视作 CC BY-SA 4.0 改编物，附两份全文、Wikipedia contributors 署名、页码和历史链接、加工说明。`weights: false` 表示项目尚未批准对外分发，详见 [许可说明](../../../assets/licenses/wikipedia/SOURCE.md)。

`prepare.py` 在现有 corpus 环境调用 `Vocabulary.verify`，避免在训练环境重复安装 PyArrow 和 OpenCC。它按 `SHA256("20261229:" + 文档 ID)` 前八字节大端值模 100，0–97 训练、98 验证、99 封存。对已简化文本做 NFKC，取连续 2–32 字汉字段，排除含冻结开发文本的片段。基本字表只有一种读音且正式基础词表有同音证明才保留，按首个失败原因计数。所有分片共用一个精确文本集合，同一片段只保留输入顺序中第一次。没有针对报障读音的训练或排序分支。此流程会淘汰大量含常用多音字的句子，结果仅适用于筛后分布。传统词库可能已用同源维基统计，不能据此建立独立产品增益。

## 本地复现

在指定工作树根目录执行。先准备任务 4 导出、`target/data/generated/vocab-{basic,base}.tsv`、任务 1 的 `baseline/dev.json`、正式只读词库和 `target/accuracy/env.sh`。预处理用 `core/tools/corpus` 已锁定环境，训练和导出用 CPython 3.12.10 与 `requirements.txt`。若缺少 CC 4.0 全文，先从 Creative Commons 官方站获取，导出时校验固定摘要。

```bash
source target/accuracy/env.sh
S=core/tools/experiments/pinyin_decoder
D=target/accuracy/decoder
mkdir -p "$D"
source target/model-env/train/bin/activate
export PYTEST_ADDOPTS="-o cache_dir=$PWD/target/cache/decoder-pytest --basetemp=$PWD/target/tmp/decoder-tests"
python3 -m pytest -q "$S"
curl -fsSL https://creativecommons.org/licenses/by-sa/4.0/legalcode.txt -o "$D/LICENSE-CC-BY-SA-4.0.txt"
PYTHONPATH=core/tools/corpus /usr/bin/time -l core/tools/corpus/.venv/bin/python "$S/prepare.py"
/usr/bin/time -l python3 -u "$S/train.py" --sample 32768 --epochs 1 --pilot
/usr/bin/time -l python3 -u "$S/train.py" --sample 1500000 --epochs 4
/usr/bin/time -l python3 "$S/export.py"
python3 "$S/evaluate.py" valid
python3 "$S/evaluate.py" benchmark
```

按种子从训练分片无放回抽样，仅用样本频次确定前 4096 个字，淘汰含表外字的训练行。64 维音节嵌入、每方向 96 维单层 GRU、线性分类头，按精确长度组批避免反向状态受填充影响。CPU 4 线程，批量 128，AdamW 学习率 0.003，同音字掩码交叉熵。试跑不保存权重。验证和封存统计保留所有表外目标和拒绝输出，拒绝按零字吻合、整句未命中计。测速在单线程 CPU 上每个长度预热 50 次、测 1000 次，分别记录 ORT 调用和带候选生成的完整解码。

模型和参数固定后，才在新实验中执行下列命令。当前实验已经评测的封存集不得重复用来选择模型。`sealed.lock` 记录唯一一次评分的输入摘要，重复执行会拒绝。

```bash
python3 "$S/evaluate.py" replay
python3 "$S/evaluate.py" sealed
python3 "$S/evaluate.py" development
```

回放按目标文本加种子哈希从每个长度桶选最小的至多 48 条，要求全拼和双拼都不超过 48 键。`replay` 校验正式资源，调用 `lingxi_guarded_cargo` 运行 `dictionary_accuracy` 的 `ablation::selectable`，复用任务 1 的 `observe` 和完整翻页，不接触个人学习数据。对全拼和七个内建双拼、基础库和基础加扩展库分别统计冷启动 `initial_rank` 为空的子集。一次模型预测用于所有子集。分层抽样命中率不能直接外推到全部输入。`development` 仅显示单列观察，结果不参与评分。`valid.json`、`sealed.json`、`benchmark.json` 等证据都在 `$D`。

## 包格式和拒绝规则

`Decoder(package_path, trusted_manifest_sha256).decode(syllables, limit)` 接受 `list[str]` 与整数 1 或 2。应从独立核验记录传入清单摘要，本地导出时产生的 `manifest.sha256` 只用于实验复验。加载时按版本、资源上限、文件摘要、两张表、实际输入输出签名逐项检查，失败抛 `ValueError`。构造成功后推理无需再读包。无效输入、超长、音节无可用字、非有限输出和推理错误均返回 `[]`。调用方保留既有 L1。停用时无需修改词库或恢复用户数据。

- `syllables.json` 下标与 Rust `crates/pinyin/src/syllable.rs` 一致，ü 写作 v，例如 `nv`、`lve`。`characters.json` 每项为 `[汉字, 音节 ID]`，下标就是输出类 ID。
- `decoder.onnx` 由 `torch.onnx.export(dynamo=False)` 导出，opset 17。`syllables` 为 `int64[1,L]`，`scores` 为 `float32[1,L,V]`，批量固定 1，长度 1–32。逐位置只比较读音匹配的类。分数是各位置同音类对数概率之和，第二名取损失最小的一处替换，平分按类 ID 和位置稳定处理。
- `manifest.json` 记录兼容信息、预处理版本、来源、训练配置、摘要和分发标志。`NOTICE`、`pages.txt` 和两份许可随本地包保留。原创微型测试使用临时目录和单独的 `synthetic-test` 声明，正式评测拒绝这种包。
