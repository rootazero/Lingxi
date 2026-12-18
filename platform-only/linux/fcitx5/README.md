# Lingxi fcitx5 宿主

把 Lingxi 共享内核（`core/crates/ffi` 的 Track A C ABI）接入 fcitx5 的 C++ 输入法插件，并提供按住说话的语音输入。语音识别由独立进程 `lingxi-voice serve` 完成（见 [`../voice/README.md`](../voice/README.md)），插件只负责按键、状态和上屏。

当前是骨架版本：只支持全拼，不做中文标点转换，候选框不显示翻页按钮。

## 构建与安装

依赖（Debian 13 / Ubuntu 24.04 包名）：`fcitx5 libfcitx5core-dev libfcitx5utils-dev libfcitx5config-dev extra-cmake-modules cmake g++`。

```sh
cargo build --release -p ffi        # 生成 target/release/libffi.a
cmake -S platform-only/linux/fcitx5 -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build && ctest --test-dir build
sudo cmake --install build          # lingxi.so 装到 fcitx5 插件目录，配置文件装到 /usr/share/fcitx5
```

- 系统里也有一个 `libffi`，因此内核静态库按完整路径链接（`LINGXI_CORE_LIB`）。Rust 符号以 `--exclude-libs,ALL` 隐藏，不会和同一 fcitx5 进程里的其他插件冲突。
- 找不到 Fcitx5Core 时只构建单元测试，所以 macOS 上也能跑 `ctest`。
- `LINGXI_VOICE_HELPER`（CMake 变量）是默认的 helper 路径，默认为 `<libexecdir>/lingxi-voice`。

## 运行时文件

| 内容 | 位置 |
| --- | --- |
| 基础词库 | `$XDG_CONFIG_HOME/lingxi/dict/base/base.lx`（默认 `~/.config/lingxi/...`），可用环境变量 `LINGXI_DICT` 指定绝对路径覆盖 |
| 扩展词库（可选） | `$XDG_CONFIG_HOME/lingxi/dict/extensions/domain.lx` |
| 学习数据 | `$XDG_CONFIG_HOME/lingxi/learning/`；停止打字 2 秒后写盘，插件销毁时再写一次，按键路径上没有磁盘 I/O |
| 语音模型 | 由 helper 管理，见 `../voice/README.md` |

## 按键

| 按键 | 未组合时 | 组合中 |
| --- | --- | --- |
| 小写字母 | 开始拼音组合 | 继续输入 |
| 空格 | 交给应用 | 上屏当前高亮候选 |
| 回车 | 交给应用 | 上屏原始字母 |
| `1`–`9` | 交给应用 | 选择当前页对应候选 |
| 退格 / Esc | 交给应用 | 删除一个字母 / 取消组合 |
| ←→、Tab、Shift+Tab | 交给应用 | 移动高亮 |
| ↑↓、PageUp/PageDown、`-` `=` | 交给应用 | 翻页 |
| 标点 | 交给应用 | 先上屏高亮候选，再输出标点 |
| Ctrl / Alt / Super 组合键 | 交给应用 | 交给应用 |

## 语音输入

- 默认按住 `Control+Alt+V` 说话，松开结束；按住期间按 Esc 取消（修饰键仍按着，所以只比较按键符号）。快捷键和 helper 路径可在 fcitx5 配置工具里修改（`VoiceKey`、`VoiceHelper`）。helper 路径的优先级：配置项 → 环境变量 `LINGXI_VOICE_HELPER` → 编译期默认值。
- 第一次按下时才启动 helper，加载模型约 4.5 秒，之后常驻。加载期间松开即取消。
- 识别中的文字显示为预编辑；最终结果只上屏到开始说话的那个输入框，并且要求它仍有焦点。输入框失焦会取消会话。
- 密码框和标记为 Sensitive 的输入框拒绝语音输入。fcitx5 默认在密码框里停用输入法，Lingxi 自己的检查是第二道防线。
- 宿主按与 helper 相同的规则给会话编号，忽略已放弃会话的迟到事件。因此松开后立刻重按，上一轮的 `cancelled` 不会结束新一轮会话。

## 测试

```sh
# 单元测试：按键映射、JSON 行协议、路径解析，不依赖 fcitx5 和内核
ctest --test-dir build

# 端到端：私有 Xvfb + D-Bus 会话中运行真实 fcitx5，经 GTK3 输入模块向输入框打字
platform-only/linux/fcitx5/test/e2e/run.sh build core/data/out/base.lx

# 加上真实语音：把录音播放到虚拟麦克风（默认音源为该 sink 的 monitor）
LINGXI_VOICE_HELPER=.../lingxi-voice LINGXI_VOICE_MODEL=.../model-dir LINGXI_E2E_SINK=lxmic \
  platform-only/linux/fcitx5/test/e2e/run.sh build core/data/out/base.lx zh01.wav 公园散步
```

端到端依赖：`xvfb x11-utils xdotool dbus python3-gi gir1.2-gtk-3.0 fcitx5-frontend-gtk3`，真实语音还需要 `pulseaudio-utils`。设置 `LINGXI_E2E_LOG=FILE` 可保留 fcitx5 调试日志。

不传录音时，语音用例使用 `test/e2e/fake_voice.py`。这个脚本按真实协议编号会话，但会推迟 `listening`，并把 `cancel` 的回复扣到下一次 `start` 时再发，用来确定性地复现「松开后立刻重按」的竞态。

用例覆盖：空格上屏、回车上屏原始字母、标点先上屏、退格、Esc、组合外的英文与数字、数字选词；假 helper 下的迟到 `cancelled`、按住时 Esc 取消、密码框拒绝语音；真实 helper 下的按住说话与快速重按。

## 实测结果（Debian-test，Debian 13 x86_64 虚拟机，4 核）

- 端到端：假 helper 套件 10/10 通过，连续 5 轮；真实语音套件 9/9 通过，连续 2 轮。录音 zh01 的识别结果为「今天天气很好，我们下午去公园散步吧。」。
- 两个缺陷先由用例稳定复现，修复后通过：

| 用例 | 修复前 | 修复后 |
| --- | --- | --- |
| `stale-cancel`（迟到的 `cancelled` 结束新会话） | 3/3 失败 | 5/5 通过 |
| `escape-cancels-voice`（按住时 Esc 未取消，松开后照常上屏） | 3/3 失败 | 5/5 通过 |

- `password-no-voice` 做过变异验证：让 `sensitive()` 恒返回 false 后用例失败。
- 每次按键的耗时（单轮 n=37，来自插件调试日志；P95 在各轮之间为 8.4–9.6 ms）：

| 区间 | P50 | P95 | P99 |
| --- | --- | --- | --- |
| 宿主完整处理（内核 + fcitx UI） | 3.09 ms | 9.04 ms | 9.34 ms |
| 其中内核调用 | 3.04 ms | 8.93 ms | 9.26 ms |

宿主自身只占约 0.06 ms。P95 超过 5 ms 的按键基线，原因在共享内核：同一份 base.lx 下，纯 FFI 探针 `installed_dictionary_latency` 测得 `key_tail_char` 的 P50 在 Debian-test 上为 2.3–5.8 ms，在 Apple M3 上为 1.0–2.2 ms。这需要在内核侧优化，不属于本插件的范围。
