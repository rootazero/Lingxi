# 语音识别真人评测集与系统原生基线（短设计）

状态：用户已批准（2026-12-18）。来源：`docs/superpowers/plans/2026-12-18-voice-eval-baseline-session-prompt.md`。

## 意图

用首批 200 条真人录音测出各平台「A 组」基线（系统原生 ASR，LLM 关），以及 Linux 上作为 C 组候选的 sherpa-onnx。用实测数据回答：哪个平台需要第三方模型（预计 Windows SAPI 最可能），Apple 两条路由差多少，sherpa-onnx 在真人语音上是否守住合成语料成绩，480ms 与 960ms 模型是否需要重选。

## 目标 / 非目标 / 反目标

- 目标：可复现的语料 + 录音 + manifest + 统一评测器；三平台首批结果表与选型结论。
- 非目标：新识别器、界面、fcitx5 补全、Debian 按键 P95 优化、Android 真机上屏、B/D 组实现。
- 反目标：录音或识别结果进 Git、日志或任何外部服务；用 TTS 合成音冒充真人结果；评测代码进入产品按键路径；报平均延迟。

## 约束

- 真人录音是生物特征数据：只存于 `LINGXI_VOICE_EVAL_DIR` 指定的仓库外目录，`.gitignore` 兜底（`*.wav`、`recordings/`、`results/` 于 `tools/voice-eval/`）。
- 延迟只报 P50/P95/P99。评测脚本自身有测试。
- 测试机规则与目录隔离按会话 prompt。

## 方案（已选 A）

- **A（选定）**：Python 标准库驱动语料、录音、manifest、CER 与报表；每平台一个薄原生运行器只吐 JSONL，统一由 Python 汇总。理由：指标口径单点实现，原生端只做官方接口调用。
- B：各平台原生代码各自算 CER 与汇总——口径三份实现，易漂移，否决。
- C：只用产品实时管线（虚拟麦克风）跑——无法强制 Apple 路由，延迟噪声大，否决。

## 设计

1. `tools/voice-eval/`：`corpus.jsonl`（200 条，字段 `id, category, text, numbers[], entities[]`，分类与配额按 prompt 表）；`record.py`（逐条显示，ffmpeg avfoundation 录 16 kHz 单声道 WAV，回车停止，可重录/跳过，按说话人子目录）；`manifest.py`（生成并校验 SHA-256、时长、采样率）；`metrics.py`（CER 去标点空格严格比对 + 中文数字归一化后的 CER、整句全对率、数字/专名错误、分位数）；`report.py`（读各运行器 JSONL 出 Markdown 表）；`tests/` 用 `unittest`。
2. 运行器输出统一 JSONL：`{id, recognizer, text, first_partial_ms, final_after_stop_ms, audio_ms, compute_ms, rtf, peak_rss_kb}`。每条两遍：快速遍（准确率、RTF）与实时节奏遍（首个中间结果延迟、停止→最终延迟）。
   - Apple：`apple/macos` 下独立评测 executable（不进产品 bundle），`SpeechAnalyzer` 读 `AVAudioFile`，分别强制 `SpeechTranscriber` / `DictationTranscriber`；峰值内存用 `rusage`。
   - Windows（用户批准的偏差）：复用 `platform-only/windows/src/voice/sapi.rs` 的 `spawn_synthetic` + `chinese_recognizer()`，以内存 PCM 喂入与产品相同的识别器选择代码，而非 `SPBindToFile`；以 example 形式提供，峰值工作集取进程计数器。
   - Linux：`lingxi-voice transcribe` 增加评测开关输出中间结果时间戳与实时节奏模式；`/usr/bin/time -v` 取峰值内存；跑 960ms greedy / beam / beam+热词，若有 480ms 模型一并跑。
3. 录音：用户 + 1–2 位他人。口音、噪声类需真实条件。等待期间仅用本机少量真实录音调通。
4. 余力：B/D 组 LLM 后处理待批准 design spec，用户批准前不实现。

## 留给实现者

运行器内部结构、报表排版、数字归一化细则（记录在 `metrics.py` 注释与测试中）。
