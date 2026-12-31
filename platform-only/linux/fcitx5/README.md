# Lingxi fcitx5 宿主

把 Lingxi 共享内核（`core/crates/ffi` 的 Track A C ABI）接入 fcitx5 的 C++ 输入法插件，并提供按住说话的语音输入。语音识别由独立进程 `lingxi-voice serve` 完成（见 [`../voice/README.md`](../voice/README.md)），插件只负责按键、状态和上屏。词库由独立命令 `lingxi-dict` 下载，插件自己不联网。

当前是骨架版本：只支持全拼，不做中文标点转换，候选框不显示翻页按钮。

## 构建与安装

依赖（Debian 13 / Ubuntu 24.04 包名）：`fcitx5 libfcitx5core-dev libfcitx5utils-dev libfcitx5config-dev extra-cmake-modules cmake g++`。

```sh
cargo build --release -p ffi        # 在仓库根执行，生成 core/target/release/libffi.a
cmake -S platform-only/linux/fcitx5 -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build && ctest --test-dir build
sudo cmake --install build          # lingxi.so 装到 fcitx5 插件目录，配置文件装到 /usr/share/fcitx5

# 词库命令；渠道地址在编译时写入，只接受 HTTPS，不设置就不能下载
cd platform-only/linux/dict
LINGXI_DICTIONARY_CHANNEL_URL=https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json CARGO_TARGET_DIR=target cargo build --release --locked
sudo install target/release/lingxi-dict /usr/local/bin/
```

- 系统里也有一个 `libffi`，因此内核静态库按完整路径链接（`LINGXI_CORE_LIB`，默认 `core/target/release/libffi.a`，与 `.cargo/config.toml` 的 `target-dir` 一致）。Rust 符号以 `--exclude-libs,ALL` 隐藏，不会和同一 fcitx5 进程里的其他插件冲突。
- 找不到 Fcitx5Core 时只构建单元测试，所以 macOS 上也能跑 `ctest`。
- `LINGXI_VOICE_HELPER`（CMake 变量）是默认的 helper 路径，默认为 `<libexecdir>/lingxi-voice`。
- `LINGXI_DICT_COMMAND`（CMake 变量）是插件启动的词库命令，默认为 `<bindir>/lingxi-dict`；运行时可用同名环境变量覆盖。

## 可选的灵犀设置窗口

使用 Linux 打包脚本时，在输出目录前加 `--with-settings` 可额外构建 `lingxi-settings` 包。需要 GTK 4.14 或更新版的开发文件。该包依赖同版本的 `lingxi-fcitx5`，插件本身仍可独立安装。卸载设置包后仍可通过 fcitx5 的配置工具修改设置。

在运行 fcitx5 的桌面会话中，从应用菜单打开“灵犀设置”或运行 `lingxi-settings`。窗口通过会话 D-Bus 读取当前配置。保存前会重读配置，如果另一工具也修改了同一字段，请先核对改动再重新读取。保存后遇到连接中断或回读不一致时，保留草稿，先确认现值再决定是否重试。辅助码配置保存成功后，仍需在输入框验证对应码表是否可用。

参见[原生界面验证记录](../../../docs/eval/2026-12-31-native-ui.md)。当前未在 Linux 桌面完成安装和交互验收。

## 运行时文件

| 内容 | 位置 |
| --- | --- |
| 官方词库与码表 | `$XDG_CONFIG_HOME/lingxi/dict/`（默认 `~/.config/lingxi/dict/`）下各类别的 `official/<版本>/`，由 `lingxi-dict` 管理，当前版本记在 `active.json` |
| 手动放置的基础词库 | `$XDG_CONFIG_HOME/lingxi/dict/base/base.lx`，只在没有可用的官方版本时使用。环境变量 `LINGXI_DICT` 可指定绝对路径，此时不读官方目录，也不自动下载 |
| 手动放置的扩展词库 | `$XDG_CONFIG_HOME/lingxi/dict/extensions/domain.lx`，与手动基础词库一起使用 |
| 手动放置的辅助码表 | `$XDG_CONFIG_HOME/lingxi/dict/auxiliary/imported/tables/<id>/`，见「辅助码」 |
| 学习数据 | `$XDG_CONFIG_HOME/lingxi/learning/`；停止打字 2 秒后写盘，插件销毁时再写一次，按键路径上没有磁盘 I/O |
| 语音模型 | 由 helper 管理，见 `../voice/README.md` |

## 词库

插件启动时如果既没有官方词库，也没有手动放置的基础词库，就运行一次 `lingxi-dict update --if-unmetered`。输入面板显示进度，下载完成后直接可以打字，不用重启。下载期间和失败后，按键照常交给应用。失败时显示原因，本次启动内不再重试，可手动运行命令。NetworkManager 报告网络按流量计费时不自动下载。

| 命令 | 作用 |
| --- | --- |
| `lingxi-dict update` | 下载或更新词库，保留已下载的可选资源。新版本不再提供其中某项时会拒绝，确认后加 `--drop-missing` |
| `lingxi-dict list` | 列出可选词库和辅助码表 |
| `lingxi-dict install <id>` | 下载一个可选资源，例如 `builtin-strokes` |
| `lingxi-dict remove <id>` | 删除一个可选资源；正在使用的码表不能删除 |

- 首次只下载基础词库、官方扩展、英文、Emoji、等级表，以及各码表的说明和许可证，不下载码表本身。
- 除首次下载外不会自动更新。更新在下次切换到 Lingxi 时载入，不打断正在输入的拼音。
- 下载中断、内容损坏或磁盘已满时，原有词库不变。
- 下载的可选扩展词库目前不会载入，插件只使用官方默认扩展。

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
| 辅助码触发键（默认 `;`，仅在辅助码可用时） | 交给应用 | 拼音能加码时进入辅助段，否则按原来的按键处理 |
| Ctrl / Alt / Super 组合键 | 交给应用 | 交给应用 |

## 辅助码

默认关闭。没有启用、或旧配置文件里没有这些项时，按键行为与不支持辅助码时相同。

### 官方码表

第一次启用辅助码时默认选中笔画，但不会自动下载，面板会提示要运行的命令：`lingxi-dict install builtin-strokes`。下载后切换到 Lingxi 即可使用。万象和墨奇同样用 `install` 下载，再在配置里选中。

### 手动放置码表

每张表是 `~/.config/lingxi/dict/auxiliary/imported/tables/<id>/` 下的两个文件（设置了 `XDG_CONFIG_HOME` 时以它为根）：

- `table.tsv`：UTF-8，每行 `字词<Tab>码`，码只含小写字母；空行和 `#` 开头的行忽略。
- `manifest.json`：

```json
{
  "schema_version": 1,
  "id": "my-table",
  "display_name": "我的码表",
  "format": "lingxi-aux-tsv-v1",
  "word_rule": "none",
  "table_sha256": "<table.tsv 的 SHA-256>",
  "source_kind": "user_import",
  "source_name": "手动放置",
  "redistribution": "user_supplied",
  "license_evidence": "自行提供",
  "record_counts": { "read": 2, "usable": 2, "skipped": 0 }
}
```

插件按以下条件认表，不满足的表被忽略，不影响其他表：

- 目录名等于 `id`，且匹配 `^[a-z0-9]+(-[a-z0-9]+)*$`，不以 `released-auxiliary-` 开头（留给官方码表）。
- `schema_version` 为 1，`format` 为 `lingxi-aux-tsv-v1`，`source_kind` 为 `user_import`，`word_rule` 为 `none`、`first_last` 或 `stroke`。
- 有非空的 `display_name` 和整数 `record_counts.usable`。
- 目录和两个文件都不是符号链接；`manifest.json` 不超过 64 KiB。

`record_counts.usable` 必须等于内核实际载入的条数（不重复的「字词 + 码」对），否则整张表不启用。示例里的其余字段用于和其他平台的格式保持一致。

### 配置

在 fcitx5 配置工具里打开 Lingxi，或编辑 `~/.config/fcitx5/conf/lingxi.conf`：

| 配置项 | 默认 | 说明 |
| --- | --- | --- |
| `AuxiliaryEnabled` | `False` | 启用辅助码 |
| `AuxiliaryTrigger` | `;` | 触发键：一个 ASCII 标点，不含 `'`。其他值不启用辅助码，插件给出提示，不改写配置 |
| `AuxiliaryTable` | `released-auxiliary-builtin-strokes` | 码表 `id`，官方码表的 `id` 带 `released-auxiliary-` 前缀。配置工具里按显示名单选；官方表未下载时标为「未下载」，已选但缺失的表标为「缺失」并保留 |

在配置工具里保存后立即对当前会话生效，组合中的拼音保留、辅助段清除、不上屏。上次载入失败时，修好码表后再保存一次就会重试。手工编辑配置文件或替换码表后，重启 fcitx5 生效。

### 按键

- 拼音由完整音节组成时（如 `hao`、`nihao`），按触发键进入辅助段，预编辑显示「拼音 + 触发键 + 码」，候选按码的前缀过滤。
- 音节不完整时（如 `nih`），触发键照原来的行为处理：标点先上屏高亮候选再输出标点。
- 辅助段内：小写字母加码；空格和数字选词；回车上屏拼音原始字母，丢掉码；退格先删码，码删空后再按一次离开辅助段；Esc 离开辅助段，再按一次取消组合；再按触发键没有效果。
- 辅助段内按其他标点、大写字母或 `'`：先离开辅助段、丢掉码，再按没有辅助段时的规则处理这个键。因此标点上屏的是未经过滤的首选。
- 辅助段内按带 Ctrl、Alt 或 Super 的快捷键：先离开辅助段、保留拼音，再交给应用处理。只按下修饰键本身时，辅助段保留。
- 输入的码没有匹配任何候选时，输入面板显示“无匹配候选”。它只是提示，不能选中，也不改变按键行为。
- 过滤后没有候选时，空格和数字 1–9 不上屏，也不传给应用。
- 触发键设为 `-` 或 `=` 时，能加码的组合里它优先作触发键，不再翻页（仍可用 ↑↓、PageUp/PageDown）。

### 已知限制

- 组合中按大写字母（含 CapsLock）没有反应，不论是否在辅助段内。
- 高亮候选只覆盖部分拼音时，按标点只上屏这个候选，标点不输出，剩余拼音继续组合。
- 插件不校验 `table_sha256`，只核对记录数。记录数不变的内容改动发现不了。
- 载入官方词库时只核对文件大小，完整校验在下载时完成。
- 候选框不显示候选的辅助码。
- 选中的表缺失、损坏或无法载入时，辅助码暂停，拼音照常输入，不换用别的表。原因在切换到 Lingxi 时显示在输入面板，开始输入拼音或切走后消失，同时写入 fcitx5 日志。

## 语音输入

- 默认按住 `Control+Alt+V` 说话，松开结束；按住期间按 Esc 取消（修饰键仍按着，所以只比较按键符号）。快捷键和 helper 路径可在 fcitx5 配置工具里修改（`VoiceKey`、`VoiceHelper`）。helper 路径的优先级：配置项 → 环境变量 `LINGXI_VOICE_HELPER` → 编译期默认值。
- 第一次按下时才启动 helper，加载模型约 4.5 秒，之后常驻。加载期间松开即取消。
- 识别中的文字显示为预编辑；最终结果只上屏到开始说话的那个输入框，并且要求它仍有焦点。输入框失焦会取消会话。
- 密码框和标记为 Sensitive 的输入框拒绝语音输入。fcitx5 默认在密码框里停用输入法，Lingxi 自己的检查是第二道防线。
- 宿主按与 helper 相同的规则给会话编号，忽略已放弃会话的迟到事件。因此松开后立刻重按，上一轮的 `cancelled` 不会结束新一轮会话。

## 测试

```sh
# 单元测试：按键映射、JSON 解析、路径解析、码表扫描与辅助码配置，不依赖 fcitx5 和内核
ctest --test-dir build

# 端到端：私有 Xvfb + D-Bus 会话中运行真实 fcitx5，经 GTK3 输入模块向输入框打字
platform-only/linux/fcitx5/test/e2e/run.sh build core/data/out/base.lx

# 加上真实语音：把录音播放到虚拟麦克风（默认音源为该 sink 的 monitor）
LINGXI_VOICE_HELPER=.../lingxi-voice LINGXI_VOICE_MODEL=.../model-dir LINGXI_E2E_SINK=lxmic \
  platform-only/linux/fcitx5/test/e2e/run.sh build core/data/out/base.lx zh01.wav 公园散步
```

端到端依赖：`xvfb x11-utils xdotool dbus python3-gi gir1.2-gtk-3.0 fcitx5-frontend-gtk3`，真实语音还需要 `pulseaudio-utils`。设置 `LINGXI_E2E_LOG=FILE` 可保留 fcitx5 调试日志。设置 `LINGXI_E2E_DICT=FILE` 会加跑词库下载用例，`FILE` 是用 `--features test-channel` 构建的 `lingxi-dict`，它只连接本机测试服务；此时 `base.lx` 须在完整的 `core/data/out` 中。设置 `LINGXI_E2E_STROKES=core/data/out/aux-strokes.tsv` 会加跑真实笔画表用例，同目录须有 `aux-strokes-metadata.json`，两者由 `cd core && make auxiliary-pack` 生成。

不传录音时，语音用例使用 `test/e2e/fake_voice.py`。这个脚本按真实协议编号会话，但会推迟 `listening`，并把 `cancel` 的回复扣到下一次 `start` 时再发，用来确定性地复现「松开后立刻重按」的竞态。

用例覆盖：空格上屏、回车上屏原始字母、标点先上屏、退格、Esc、组合外的英文与数字、数字选词；假 helper 下的迟到 `cancelled`、按住时 Esc 取消、密码框拒绝语音；真实 helper 下的按住说话与快速重按。辅助码用例使用脚本自己写的两三条虚构字码，覆盖加码选词、鼠标点选、辅助段内各按键、音节不完整、未启用、缺表及其提示、无法读取的表与修复后重试、记录数不符、各种触发键、运行中改配置和换表、重启后应用。词库用例覆盖断网提示、首次下载、下载中按键、默认笔画、更新、磁盘已满和使用中的表不能删除。设置 `LINGXI_E2E_SHOTS=DIR` 可保存提示的截图（需要 ImageMagick）。

## 实测结果（Debian-test，Debian 13 x86_64 虚拟机，4 核）

- 端到端：假 helper 套件 10/10 通过，连续 5 轮；真实语音套件 9/9 通过，连续 2 轮。录音 zh01 的识别结果为「今天天气很好，我们下午去公园散步吧。」。
- 2026-12-25 含真实词库下载的套件 98 项全过，连续 2 轮。同一轮里每次按键的 P95：空闲时 3.8 ms，更新词库期间 4.0 ms（n=60 和 42）。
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
