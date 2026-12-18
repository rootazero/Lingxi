# 语音识别真人评测集与系统原生基线 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 可复现的语音真人评测工具链 + 三平台首批 200 条 A 组基线（Linux 为 sherpa-onnx C 组候选）与选型结论。

**Architecture:** Python 标准库负责语料、录音、manifest、指标与报表；每个平台一个薄运行器读统一 TSV 列表、吐统一 JSONL；指标只在 `tools/voice-eval/voice_eval/metrics.py` 实现一次。

**Tech Stack:** Python 3（仅标准库，`unittest`）、ffmpeg（macOS 录音/重采样）、Swift 6 / SpeechAnalyzer（macOS 26）、Rust（`lingxi-voice`、Windows SAPI example）。

**Spec:** `docs/superpowers/specs/2026-12-18-voice-eval-baseline-design.md`；任务来源 `docs/superpowers/plans/2026-12-18-voice-eval-baseline-session-prompt.md`。

## Global Constraints

- 录音只存 `LINGXI_VOICE_EVAL_DIR`（仓库外）；未设置或指向仓库内时脚本拒绝运行（退出码 2）。
- 录音、识别文本、逐条结果 JSONL 不进 Git、不进日志、不上传；只提交聚合表。
- 延迟只报 P50/P95/P99（最近秩法），不报平均。
- 不用 TTS 合成音充当结果。
- 评测入口不进入产品按键路径与 App bundle。
- 首批配额：daily 40、mixed 40、dev 20、names 20、numbers 20、accent 20、noise 20、long 20，共 200。

## Review Focus

- 空识别结果 / 运行器对单条失败：该条按全删除计 CER，记 `error` 字段，批次继续（Task 3、4、5、6 测试）。
- manifest 中 WAV 被改动或丢失：校验以 SHA-256 不符/缺失报错并列出 id（Task 1 测试）。
- 非 16 kHz / 立体声 / 非 PCM16 WAV：manifest 生成拒收（Task 1 测试）。
- 全角数字、千分位逗号、中文数字与阿拉伯数字混写：归一化 CER 两边一致（Task 1 测试）。
- 某识别器缺若干条结果：报表按缺失计入并显示覆盖条数，不静默跳过（Task 3 测试）。

---

### Task 1: 指标、语料与 manifest

**Files:**
- Create: `tools/voice-eval/voice_eval/__init__.py`, `tools/voice-eval/voice_eval/metrics.py`, `tools/voice-eval/voice_eval/corpus.py`, `tools/voice-eval/voice_eval/manifest.py`, `tools/voice-eval/corpus.jsonl`, `tools/voice-eval/.gitignore`
- Test: `tools/voice-eval/tests/test_metrics.py`, `tools/voice-eval/tests/test_corpus.py`, `tools/voice-eval/tests/test_manifest.py`

**Interfaces:**
- Produces:
  - `metrics.tokens(text: str) -> list[str]`：去标点空白；每个 CJK 字一个 token，每段 ASCII 字母数字串（小写）一个 token。中英混合即 MER，纯中文即 CER，报表统称 CER。
  - `metrics.normalize_numbers(text: str) -> str`：全角→半角、去数字内千分位逗号、中文数字→阿拉伯（`二零二六`→`2026`，`三千五百`→`3500`，`两万`→`20000`，`十五`→`15`，`三点五`→`3.5`，`百分之十五`→`15%`）。
  - `metrics.edit_distance(ref: list[str], hyp: list[str]) -> int`
  - `metrics.percentile(values: list[float], p: float) -> float | None`（最近秩；空列表返回 None）
  - `corpus.Item(id: str, category: str, text: str, numbers: list[str], entities: list[str])`；`corpus.load(path) -> list[Item]`；`corpus.QUOTA: dict[str, int]`
  - `manifest.eval_dir() -> Path`（读 `LINGXI_VOICE_EVAL_DIR`，校验在仓库外）
  - `manifest.build(eval_dir, corpus) -> dict`：扫描 `recordings/<speaker>/<id>.wav`，写 `manifest.json`：`{"version":1,"items":[{"id","speaker","category","path"(相对),"sha256","duration_ms"}]}`
  - `manifest.verify(eval_dir) -> list[str]`（问题清单，空即通过）
  - `manifest.derive(eval_dir, rate: int) -> None`：ffmpeg 生成 `derived/<rate>/<speaker>/<id>.wav`（Windows SAPI 用 22050）
  - CLI：`python3 -m voice_eval.manifest build|verify|derive --rate 22050`
  - 运行器输入 TSV：`python3 -m voice_eval.manifest list [--rate N] > list.tsv`，每行 `key\tabsolute_path`，`key = speaker/id`

- [ ] **Step 1: 写失败测试**：`test_tokens_mixed`（`"打开 GitHub 的 PR，好吗？"` → `["打","开","github","的","pr","好","吗"]`）；`test_normalize_numbers` 覆盖上面六例与 `"１２，３００元"`→`"12300元"`；`test_cer_zero_and_full`；`test_percentile_nearest_rank`（`[1..100]` 的 P95 = 95，空 → None）；`test_corpus_quota_and_unique_ids`（加载仓库 `corpus.jsonl`，计数等于 `QUOTA`，id 唯一，`numbers` 每项出现在 `normalize_numbers(text)` 中，`entities` 每项是 `text` 子串）；`test_manifest_rejects_bad_wav`（44.1k、立体声、8 bit 各一例被拒）；`test_verify_detects_tamper_and_missing`；`test_eval_dir_inside_repo_rejected`。WAV 夹具在测试中用 `wave` 模块写临时文件（静音样本，非语音）。
- [ ] **Step 2:** `cd tools/voice-eval && python3 -m unittest -v`，预期 FAIL（模块不存在）。
- [ ] **Step 3:** 实现上述模块；写 200 条 `corpus.jsonl`（id 形如 `daily-001`；numbers 填归一化后形式；mixed 类含英文词；dev 类 entities 填术语；names 类 entities 填人名地名；long 类含停顿与自我修正如「明天三点，不对，四点开会」）。`.gitignore`：`*.wav`、`recordings/`、`results/`、`derived/`、`manifest.json`、`__pycache__/`。
- [ ] **Step 4:** 测试全部 PASS。
- [ ] **Step 5:** 提交 `feat(voice-eval): 语料、manifest 与 CER 指标`。

### Task 2: 录音脚本

**Files:**
- Create: `tools/voice-eval/voice_eval/record.py`, `tools/voice-eval/README.md`
- Test: `tools/voice-eval/tests/test_record.py`

**Interfaces:**
- Consumes: `corpus.load`, `manifest.eval_dir`
- Produces: CLI `python3 -m voice_eval.record --speaker S [--category C] [--from ID] [--device ":0"]`；`record.ffmpeg_command(device: str, out: Path) -> list[str]`（`ffmpeg -hide_banner -loglevel error -f avfoundation -i <device> -ac 1 -ar 16000 -sample_fmt s16 -y <out>`）；`record.pending(items, speaker_dir) -> list[Item]`（跳过已录）。

- [ ] **Step 1:** 测试 `test_ffmpeg_command_shape`、`test_pending_skips_existing`。
- [ ] **Step 2:** 运行预期 FAIL。
- [ ] **Step 3:** 实现：逐条显示分类与文本 → 回车开始 → 回车停止（向 ffmpeg stdin 写 `q`）→ `r` 重录 / `s` 跳过 / `q` 退出；先写 `.part` 再改名；不打印音频路径以外的内容。README 写清录音流程、说话人命名（`spk1` 等匿名代号）、噪声与口音类的录制要求、隐私规则。
- [ ] **Step 4:** PASS；本机手动录 2 条确认生成 16 kHz 单声道。
- [ ] **Step 5:** 提交 `feat(voice-eval): 录音脚本`。

### Task 3: 结果契约与报表

**Files:**
- Create: `tools/voice-eval/voice_eval/report.py`
- Test: `tools/voice-eval/tests/test_report.py`

**Interfaces:**
- 运行器 JSONL（每条）：`{"key","text","audio_ms","compute_ms","first_partial_ms"|null,"final_after_stop_ms"|null,"error"|null}`；末行 `{"summary":true,"recognizer","pace":"fast"|"realtime","load_ms","idle_rss_kb","peak_rss_kb"}`。
- Produces: `report.score(manifest, corpus, results) -> dict`；CLI `python3 -m voice_eval.report --results a.jsonl b.jsonl ... --out report.md`。表：每识别器总体与分类 CER、归一化 CER、整句全对率、数字错误率、专名错误率、RTF P50/P95、首字与停止→最终 P50/P95/P99（只取 `pace=realtime` 文件）、空闲/峰值内存、覆盖条数/说话人数。

- [ ] **Step 1:** 测试 `test_missing_items_counted`（缺 1 条 → 覆盖 199/200 且该条计全删除）、`test_error_item_counts_as_deletion`、`test_latency_only_from_realtime`、`test_number_and_entity_errors`。
- [ ] **Step 2:** FAIL。 **Step 3:** 实现。 **Step 4:** PASS。
- [ ] **Step 5:** 提交 `feat(voice-eval): 结果契约与报表`。

### Task 4: Linux 运行器（`lingxi-voice transcribe` 批量模式）

**Files:**
- Modify: `platform-only/linux/voice/src/main.rs`, `platform-only/linux/voice/src/native.rs`, `platform-only/linux/voice/README.md`
- Create: `tools/voice-eval/scripts/run-linux.sh`

**Interfaces:**
- `lingxi-voice transcribe --list FILE [--pace fast|realtime] [--decoding greedy|beam] [--hotwords FILE] [--model DIR]` → Task 3 JSONL。单 WAV 旧用法不变。`--decoding` 默认 `beam`（产品不变）；`native::Sherpa::open_with(model, decoding: Decoding)`，`open` 委托 `open_with(Beam)`。realtime：每 100 ms 块按墙钟节奏送入，`first_partial_ms` = 首个非空 `accept` 返回距首块送入；`final_after_stop_ms` = 末块送入后到 `finish` 返回。`idle_rss_kb`/`peak_rss_kb` 读 `/proc/self/status` 的 `VmRSS`（加载后）与 `VmHWM`（结束）。
- `run-linux.sh`：对 `greedy`、`beam`、`beam+hotwords`（热词取 corpus 中 dev/names 的 entities）各跑 fast 与 realtime；若存在 480ms 模型目录则同样跑 greedy fast+realtime。

- [ ] **Step 1:** 在 `main.rs` 测试模块加 `parse_accepts_list_pace_decoding` 与 `parse_rejects_unknown_decoding`。
- [ ] **Step 2:** `cargo test`（macOS 上 parse 测试可跑）FAIL。
- [ ] **Step 3:** 实现。 **Step 4:** macOS `cargo test` PASS；Debian-test 上 `cargo test` 与对 2 条真实录音跑 `--list` 成功。
- [ ] **Step 5:** 提交 `feat(linux-voice): transcribe 批量评测模式`。

### Task 5: macOS 运行器

**Files:**
- Create: `apple/macos/Tools/VoiceEval/main.swift`
- Modify: `apple/macos/Package.swift`（`.executableTarget(name: "lingxi-voice-eval", dependencies: ["LingxiVoiceHost"], path: "Tools/VoiceEval")`，不加 product）

**Interfaces:**
- `swift run -c release lingxi-voice-eval --list FILE --route speech|dictation --pace fast|realtime [--locale zh-CN]` → Task 3 JSONL。用 `AppleTranscriber(route: AppleTranscriberRoute(kind:, locale:, isInstalled:))` 强制路由；locale 经对应模块 `supportedLocale(equivalentTo:)` 规范化；模型未安装时先 `AssetInventory` 安装并在 summary 记录。fast：`SpeechAnalyzer.start(inputAudioFile:finishAfterFile: true)`；realtime：按墙钟节奏把 `AVAudioFile` 的 100 ms buffer 经 `AsyncStream<AnalyzerInput>` 送入，最后 `finalizeAndFinishThroughEndOfInput()`。内存用 `getrusage` `ru_maxrss` 与 `task_info` 当前驻留。
- 构建检查：`apple/macos/Scripts/build-input-method.sh` 产出的 `.app` 内不含 `lingxi-voice-eval`。

- [ ] **Step 1:** 对 1 条本机真实录音分别跑两条路由 fast，得到非空文本。
- [ ] **Step 2:** realtime 跑同一条，`first_partial_ms` 与 `final_after_stop_ms` 非空。
- [ ] **Step 3:** `swift test` 仍全通过；确认 bundle 不含评测二进制。
- [ ] **Step 4:** 提交 `feat(macos-voice): 强制路由的离线评测运行器`。

### Task 6: Windows 运行器

**Files:**
- Create: `platform-only/windows/examples/voice_eval.rs`, `tools/voice-eval/scripts/run-windows.ps1`

**Interfaces:**
- `cargo run --release --example voice_eval -- --list FILE` → Task 3 JSONL（`pace` 恒为 `fast`）。读 22050 Hz 派生 WAV 的 PCM，经公开 `VoiceOwner::start_synthetic` + `SyntheticPcm::mono_22050_pcm16`（与产品同一 `chinese_recognizer()`），轮询 `wait_for_event`/`poll`/`preview`/`take_final`；`first_partial_ms` 为首个非空 partial 距启动（快速送入，仅参考）。内存取 `GetProcessMemoryInfo` 的 `WorkingSetSize`（加载后）与 `PeakWorkingSetSize`。
- 已知限制（写入报告）：synthetic 路径整段内存流，无法按实时节奏送入，Windows 无 realtime 延迟数据。

- [ ] **Step 1:** Windows-test 上对 2 条录音跑通，输出合法 JSONL。
- [ ] **Step 2:** `cargo test` 在 Windows-test 通过。
- [ ] **Step 3:** 提交 `feat(windows-voice): SAPI 离线评测 example`。

### Task 7: 调通、录音、首批基线与结论

**Files:**
- Create: `docs/voice-eval/2026-12-baseline-a.md`（只含聚合表、样本数、说话人数、环境、源码 SHA、未测项与原因、结论）

- [ ] **Step 1:** 用本机少量真实录音端到端跑三平台（远端目录 `~/lingxi-voice-eval-20261218`、`C:\Users\zou\lingxi-tasks\voice-eval-20261218`，SHA-256 核对源码与 WAV）。
- [ ] **Step 2:** 请用户与 1–2 位他人录音；`manifest verify` 通过。
- [ ] **Step 3:** 三平台全量跑；`report` 生成表；写结论：Windows SAPI 是否需要第三方模型、Apple 两路由差距、sherpa-onnx 真人成绩与 480/960 是否重选、下一步先做哪个平台。
- [ ] **Step 4:** 清理远端结果与录音副本；提交报告。

### Task 8（余力）: 大模型后处理 B/D 组设计 spec

- [ ] 写 `docs/superpowers/specs/2026-12-18-voice-llm-refinement-design.md`（隐私开关、词库片段选择、本地校验器参照 L2.B、撤销、失败回退），提交并交用户批准，不实现。
