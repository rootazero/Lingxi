# 语音识别真人评测（voice-eval）

用同一套朗读语料和同一套指标，比较各平台语音识别器。设计见
`docs/superpowers/specs/2026-12-18-voice-eval-baseline-design.md`。只依赖 Python 3 标准库和 ffmpeg。

## 隐私规则

真人录音是朗读者的生物特征数据。录音、派生音频、manifest 和逐条识别结果：

- 只存放在环境变量 `LINGXI_VOICE_EVAL_DIR` 指向的**仓库外**目录；未设置或指向仓库内时脚本直接退出；
- 不提交 Git（本目录 `.gitignore` 兜底）、不写日志、不上传任何外部服务；
- 复制到测试机只走已授权 SSH，跑完即删；
- 说话人只用匿名代号（`spk1`、`spk2`…），不写真实姓名。

仓库只提交聚合表（`docs/voice-eval/`）。

## 语料

`corpus.jsonl` 共 200 条，每行一个 JSON：`id`、`category`、`text`，可选 `numbers`（归一化后的阿拉伯数字形式）和 `entities`（文本中的专名或术语原样）。

| 分类 | 条数 | 说明 |
| --- | --- | --- |
| daily | 40 | 日常普通话 |
| mixed | 40 | 中英文混合 |
| dev | 20 | 软件开发术语 |
| names | 20 | 人名、地名 |
| numbers | 20 | 数字、日期、金额 |
| accent | 20 | 地方口音：需由带口音的朗读者用自己的口音读 |
| noise | 20 | 环境噪声：在真实噪声环境里录，不做后期混音 |
| long | 20 | 长句、停顿、自我修正：保留改口，省略号不读 |

## 录音

```sh
cd tools/voice-eval
export LINGXI_VOICE_EVAL_DIR=~/lingxi-voice-eval
python3 -m voice_eval.record --list-devices          # 找到要用的麦克风编号
python3 -m voice_eval.record --speaker spk1 --device :1
python3 -m voice_eval.record --speaker spk1 --category noise   # 只录某一类
python3 -m voice_eval.manifest build                 # 录完生成 manifest（含 SHA-256）
python3 -m voice_eval.manifest verify
```

每条：回车开始 → 朗读 → 回车停止，然后回车下一条或 `r` 重录；`s` 跳过，`q` 退出。已录条目自动跳过，可分多次录。首次运行时 macOS 会请求终端的麦克风权限。默认设备 `:0` 可能是连续互通的 iPhone 麦克风，请先用 `--list-devices` 确认。

## 运行识别器

每个平台的运行器读 `manifest list` 生成的 `说话人/条目<TAB>WAV路径` 列表，逐条输出一行 JSON，最后一行是摘要（字段见 `voice_eval/report.py` 顶部）。单条失败记 `error` 并继续，报表按全删除计 CER。`fast` 尽快送入音频，用于准确率和 RTF；`realtime` 每 100 ms 按墙钟送一块，用于首字与停止→最终延迟。首字从送入第一块音频开始计时，包含录音开头的静音。

- Linux（sherpa-onnx）：在测试机上构建 `platform-only/linux/voice` 后运行
  `LINGXI_VOICE_EVAL_DIR=… LINGXI_VOICE_BIN=…/lingxi-voice [LINGXI_VOICE_MODELS=…] scripts/run-linux.sh`，
  跑 960ms greedy / beam / beam+热词（dev、names 两类的专名）和已安装时的 480ms greedy，各 fast 与 realtime。
- macOS 脚本只列出本次写入的结果路径。未指定模型时输出四份 Apple 结果，保留历史小模型文件，但不将它们计入本次清单。
- macOS（2027-01-02 修订，实验小模型）。在同一次运行中设置绝对路径 `LINGXI_VOICE_MODEL_DIR`，指向[指定版本的本地模型目录](../../docs/voice-input.md)，再运行 `bash scripts/run-macos.sh`。脚本先验证仓库外的语料清单，显式指定模型时会构建助手（首次下载并校验 sherpa-onnx v2.0.4 原生依赖，不下载模型），同一份清单额外生成 `macos-local-x-asr-{fast,realtime}.jsonl`。未指定目录时只跑原有 Apple 路径。各组只在本机回放，禁止将真人语料发往外部服务。汇总时只选本次同一清单生成的各组文件，比较 CER、整句完全正确率和实时模式首预览、松键至终稿 P50/P95。小模型每条重新准备独立助手，首预览从送入第一块开始，不含准备时间。`load_ms` 含预热首条，运行器内存不含子进程。
- macOS（Apple 端侧识别）：`LINGXI_VOICE_EVAL_DIR=… scripts/run-macos.sh`，分别强制 `SpeechTranscriber`（`apple-speech`）与 `DictationTranscriber`（`apple-dictation`），各 fast 与 realtime；模型未安装时先经 `AssetInventory` 安装，摘要 `installed_during_run` 记录。识别在系统语音服务进程内完成，运行器的内存只反映本进程，不含模型；`load_ms` 含一次预热识别。
- Windows（SAPI，产品同一条 `VoiceOwner` + zh-CN 识别器路径）：在 Mac 上 `manifest derive --rate 22050` 并用 `manifest list --rate 22050 --root <远端数据目录>` 生成列表，同步源码（含根 `Cargo.toml`/`Cargo.lock`）与 WAV 后在测试机运行 `pwsh -NoProfile -File scripts/run-windows.ps1 -Source … -List … -Out …`。合成输入是整段内存流，SAPI 尽快读取，只有 fast，没有 realtime 延迟数据；`first_partial_ms` 仅供参考。

汇总：`python3 -m voice_eval.report --results $LINGXI_VOICE_EVAL_DIR/results/*.jsonl --out …`，只输出聚合表。

## 测试

```sh
cd tools/voice-eval && python3 -m unittest discover -s tests -t .
```
