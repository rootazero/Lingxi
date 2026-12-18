# 灵犀 Linux 语音（lingxi-voice）

Ubuntu 和 Fedora 都没有系统级的语音识别服务，IBus 和 fcitx5 也没有语音模块，所以灵犀在 Linux 上自带离线识别。识别引擎是 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 的流式 transducer，静态链接进二进制；录音走 PulseAudio 协议，PipeWire 桌面由 pipewire-pulse 提供。音频边录边识别，不落盘、不联网，会话结束后即丢弃。

`lingxi-voice` 作为独立进程运行，由输入法启动，通过 stdin/stdout 交换 JSON 行。模型损坏、识别崩溃或任何 panic 都只会让这个进程退出（release 和 dev 构建均设置 `panic = "abort"`），键盘输入不受影响（键盘输入规范铁律 1）。语音不经过拼音引擎，也不进入学习。

本目录只提供识别辅助进程和协议。fcitx5 输入法宿主在 [`../fcitx5`](../fcitx5/README.md)，按住快捷键时启动并常驻本进程。

## 依赖

```sh
sudo apt install libpulse0                                  # 运行
sudo apt install build-essential pkg-config libpulse-dev    # 构建
```

sherpa-onnx 与 onnxruntime 静态链接，运行时只依赖发行版自带的 libpulse 和 libstdc++。构建时 `sherpa-onnx-sys` 默认从 GitHub release 下载预编译库，下载过程不做校验。要固定版本，可以先自行下载并校验，再把所在目录传给 `SHERPA_ONNX_ARCHIVE_DIR`：

```sh
# sherpa-onnx-v2.0.4-linux-x64-static-lib.tar.bz2
# sha256 26b2dcc7d07885bf3d0662c656bd6f8bdd24f83dad024fead68b1571aba052ed
SHERPA_ONNX_ARCHIVE_DIR=/path/to/archives cargo build --release
```

## 模型

模型不随软件分发。每个模型占一个目录，放在 `$XDG_DATA_HOME/Lingxi/voice/models/` 下（默认 `~/.local/share/Lingxi/voice/models/`）。目录内需要有 `encoder*.onnx`、`decoder*.onnx`、`joiner*.onnx` 和 `tokens.txt`；同时有 int8 和全精度权重时用 int8。多个模型并存时按以下顺序选择：

1. `sherpa-onnx-x-asr-960ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05`
2. `sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05`
3. 其他完整的 transducer 目录，按名称排序

`--model DIR` 或环境变量 `LINGXI_VOICE_MODEL` 可以指定模型目录。模型下载地址见 [X-ASR 文档](https://k2-fsa.github.io/sherpa/onnx/x-asr/index.html)。960ms int8 压缩包的 sha256 是 `0a92b798bd6801c333c7ce8aebf5ba769bfe7f3f3511699a67837b2288428603`。

### 选型依据

测试机为 Debian 13、Intel i3-9100T（4 核）。语料是 10 条 macOS `say` 合成的语音：6 条简体中文、1 条中英混合、1 条繁体、2 条英文。中文 CER 按去掉标点和空格后的严格字符比对计算，不做数字归一化。

前四行是 greedy 解码的选型对比，后两行是 `lingxi-voice transcribe` 的实际配置（`modified_beam_search`）。

| 模型 | 中文 CER | 全对 | RTF P50 | 停止→结果 P50/P95 | 首字 P50 | 峰值内存 |
| --- | --- | --- | --- | --- | --- | --- |
| whisper.cpp large-v3-turbo（旧方案，非流式） | 7.3% | 6/10 | 13.6 | 整段识别 | — | — |
| paraformer-bilingual | 11.8% | 5/10 | 0.118 | 99/186 ms | 742 ms | 315 MB |
| x-asr-480ms | 7.3% | 5/10 | 0.118 | 136/173 ms | 1213 ms | 265 MB |
| x-asr-960ms | 5.5% | 7/10 | 0.066 | 52/118 ms | 1239 ms | 266 MB |
| **x-asr-960ms，beam**（默认） | 5.5% | 7/10 | 0.093 | 86 ms（P50） | — | — |
| **x-asr-960ms，beam + 热词** | **2.7%** | 9/10 | — | 73 ms（P50） | — | — |

「首字」是按真实语速逐块送入音频时，从开始送音频到第一个中间结果的时间。960ms 模型准确率更高、计算量更小，首字延迟与 480ms 相当，因此作为默认；10 条合成语料不足以拉开两者差距，拿到真人录音后再复核。模型许可证为 Apache-2.0。模型加载约 4.5 秒，所以辅助进程常驻，启动时加载一次，之后才发出 `ready`。

流式编码器会扣留一段前瞻帧。停止录音后，辅助进程补 1.5 秒静音再结束输入；只补 0.5 秒时句尾会丢字（`散步[吧]`、`lazy do[g]`）。补零是一次性喂入，不等待真实时间。

## 热词

`start` 可以附带用户词（个人词库）。sherpa-onnx 只要有一行热词含未知 token，就会丢弃全部热词，所以 `lingxi-voice` 用模型自己的 `tokens.txt` 逐词编码，无法编码的词单独跳过：

- 每个汉字单独成词：`灵犀` → `▁灵 ▁犀`。
- 拉丁词在词表上做贪心最长匹配：`Rust` → `▁ R us t`。对 14 个常见技术词（Rust、GitHub、Kubernetes、macOS、ChatGPT 等），结果与 X-ASR 的 SentencePiece 切分逐一比对，全部一致。
- 单词最长 32 个字符，每次会话最多 1000 个词；含 `:` 或控制字符的词跳过，因为 `:` 在 sherpa 热词语法里表示分数。

热词需要 beam search（`modified_beam_search`，4 条路径），比 greedy 每次停止多约 15 ms。加分取 sherpa 默认的 1.5。在合成语料上，经 PipeWire 重采样后，「Rust」被 Tingting 音色读成近似「ros」，要加到 4 分才能纠正；在拿到真人录音之前不调高这个值，以免误插入。

## 协议

每行一个 JSON 对象。输入法发送命令：

| 命令 | 作用 |
| --- | --- |
| `{"cmd":"start","hotwords":["灵犀","Rust"]}` | 开始录音并实时识别，`hotwords` 可省略 |
| `{"cmd":"stop"}` | 结束录音，输出最终结果 |
| `{"cmd":"cancel"}` | 放弃当前会话，不输出结果 |
| `{"cmd":"quit"}` | 取消进行中的会话后退出；stdin 关闭效果相同 |

`lingxi-voice` 回复事件：

| 事件 | 含义 |
| --- | --- |
| `ready` | 模型已加载，可以接受 `start`；带 `engine` 和 `model` |
| `listening` | 麦克风已经开始收音，此时才提示用户说话 |
| `partial` | 识别中的文本 `text`，只在内容变化时发送，可能被后续结果改写 |
| `recognizing` | 录音结束，正在输出最终结果；带 `audio_ms` |
| `final` | 最终文本 `text`，带 `audio_ms` 和 `finalize_ms`（从停止录音到出结果） |
| `cancelled` | 会话已取消 |
| `failed` | 带 `stage` 和 `code`，见下表 |

每个被接受的 `start` 恰好以 `final`、`failed`、`cancelled` 之一结束。收到终止事件后可以立即发下一个 `start`。录音满 60 秒自动按 `stop` 处理。识别文本会去掉汉字之间和全角标点后的多余空格，英文单词间的空格保留。

| stage | code | 触发条件 |
| --- | --- | --- |
| `model_preparation` | `model_missing` | 找不到模型 |
| `model_preparation` | `model_invalid` | 模型目录不完整或无法加载 |
| `capture` | `microphone_unavailable` | 无法连接音频服务或读取失败 |
| `recognition` | `no_speech` | 录音短于 0.3 秒，或识别结果为空 |
| `session` | `busy` / `idle` / `bad_command` | 会话进行中再次 `start`、空闲时 `stop`、命令无法解析（含未知字段） |

## 命令行

```sh
lingxi-voice serve [--model DIR]                                     # 输入法使用的协议模式
lingxi-voice probe [--model DIR]                                     # 报告将使用的模型，找不到时退出码 1
lingxi-voice transcribe FILE.wav [--model DIR] [--hotwords FILE]     # 离线识别 16 kHz 单声道 WAV，热词每行一个
lingxi-voice transcribe --list FILE [--pace fast|realtime] [--decoding greedy|beam] [--name NAME]
                                                                    # 批量评测，输出 tools/voice-eval 的 JSONL；见 tools/voice-eval/README.md
```

## 开发

```sh
cargo test      # macOS 等非 Linux 主机只编译协议、会话与热词逻辑，测试同样可运行
cargo clippy --all-targets
```
