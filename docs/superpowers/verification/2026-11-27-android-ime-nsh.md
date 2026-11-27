# Android 灵犀 0.1.0 验证记录

## 构建环境

| 项目 | 实测版本 |
| --- | --- |
| Windows 来宾 | Windows 11 Pro 10.0.28000，Proxmox QEMU Q35 |
| 开发工具 | Android Studio Rabbit 2 Patch 3、JBR 25.0.4.1、Gradle Wrapper 9.3.1、AGP 9.1.0、NSH 0.6.0 |
| Android 工具 | SDK 35/36、Build Tools 35.0.1/36.0.0、NDK 28.2.13676358、CMake 3.22.1、ADB 37.0.3、Emulator 37.3.10 |
| 构建目标 | `dev.lingxi.android` 0.1.0，最低 API 26，目标 API 36，`arm64-v8a` 与 `x86_64` |

WHPX 启用并重启 Windows 后，`emulator -accel-check` 返回 `0` 和 `WHPX(10.0.28000) is installed and usable.` 在嵌套虚拟机中，API 36 Google APIs 镜像以 `-accel on -gpu off -feature -Vulkan` 启动，ADB 报告 `sys.boot_completed=1`。首次启动约 13 分钟，Android 的 `system_server`、System UI、电话和蓝牙进程间歇性无响应。排查过程保留了宿主 GPU 直通配置。

## 构建与包验证

- `nsh check nsh/mobile`、Debug、未签名 Release、独立编辑器及 instrumentation APK 构建成功。4 项 Kotlin/JVM 测试通过，Android Lint 记录 0 错误、3 警告。
- Rust `ffi` 与 `engine` 共 1,244 项测试通过，8 项按仓库原配置忽略。另单独跳过 `original_fixtures_materialize_real_engine_outputs`，因为它在 Windows 上硬编码 `/usr/bin/shasum`。
- 两个产品 APK 都含两种 ABI 的 `liblingxi_android.so` 和 `libnsh.so`、NSH `bundle.nshc`，通过 16 KiB 对齐校验，均不含 `.lx` 文件。Debug APK 的 Android v2 签名校验通过。

## API 36 Google APIs x86_64

独立编辑器、灵犀 Debug APK 和测试 APK 已安装。设备端词库夹具长 53,270,120 字节，SHA-256 为 `3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef`，与投放文件一致。通过 ADB 直接运行 instrumentation，并在重跑前切换模拟器至飞行模式。

| 验证项 | 结果 |
| --- | --- |
| `InputConnection` 包装器组合替换、选区失效、Unicode 删除 | 3 项通过 |
| 私有配置往返、异常配置保留旧状态、词库发布激活及重新打开 | 3 项通过 |
| 双拼回车提交原码、九宫格钉住拼音、损坏导入保留现有词库 | 3 项通过 |
| NSH 管理页 | 截图确认 Android 返回的输入法状态、可操作的方案与词库入口已渲染。自动化未读取到状态节点，点击与持久化往返待通过。 |
| 独立应用软键盘交互 | 3 项因 UI Automator 找不到外部编辑器而未通过。同次运行的系统日志有 Android 应用及系统进程无响应记录。 |

## API 36 AOSP ATD x86_64

Google APIs 镜像上的系统进程无响应影响了自动化窗口读取。复测使用 AOSP ATD，镜像经官方 SHA-1 `abfa4db989684e3f72b4a48644a7f8190295b49e` 校验，WHPX 下约 11 分钟完成首次启动。三个 APK 安装成功，词库校验值一致。ATD 的屏幕抓取结果为黑屏，视觉和截图验收仍需有图形输出的镜像或实体设备。

从停止状态启动灵犀后，飞行模式下直接通过 ADB 运行完整套件，**13 项全部通过**。NSH 自动化读取了系统输入法状态，切换方案并校验回显和持久化。独立应用的普通框和禁学框均通过原生软键输入 `nihao` 并提交「你好」，只有普通框更新本地学习。密码框保留直接输入且不显示候选。九宫格通过软键钉住 `ni` 并提交「你好」，确认按键不提交原始数字。数字面板、语言切换和同连接重启均保留预期文本。测试为 AVD 临时设置 `show_ime_with_hard_keyboard`，退出后恢复原值和原输入法。

横屏复测将显示切到 1600 × 720，两项通过，覆盖九宫格选拼音并上屏，以及面板、语言切换和编辑器重启。测试结束后恢复模拟器原旋转策略。设备测试日志位于本机 `D:/Temp/lingxi-whpx-20261127-214114`，对应 `atd-portrait-final.log`、`atd-landscape-final.log` 和 `atd-landscape-display.log`。

| 归档文件 | SHA-256 |
| --- | --- |
| `lingxi-0.1.0-debug.apk` | `701a55791abd8d2fdf3e19ba315725d3fc668a2b817df5c25934502e16a5a524` |
| `lingxi-0.1.0-release-unsigned.apk` | `a80c43a74a6611a2d577affe6e0dd3dcd317b69ade3ee81d894094b2a9a4252e` |

上述归档位于本机 `D:/Android/artifacts/lingxi-android-0.1.0`，与最终 Gradle 构建产物逐字节一致。

## 发行与设备范围

当前工件用于开发与验收。ARM64 实体设备、TalkBack、公开签名、正式 HTTPS 词库通道，以及冷启动和热启动的 P50/P95/P99 尚无验收结果。
