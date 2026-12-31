# 灵犀 Android

Android 系统键盘使用 Kotlin，候选、全拼、双拼和九宫格使用共享 Rust 引擎。APK 中的管理页由 NSH 渲染，可以打开 Android 输入法设置、选择灵犀、切换输入方案和安装词库。词库单独安装，设置和词库在同一个应用私有目录中。

## 原生键盘与自动填充

键盘使用系统外观和可用的动态色。普通文字键按住时显示预览，移出按键、松手或取消后撤下。密码框、要求禁止个性化学习的字段和隐私状态未知的字段不显示预览或内联建议。

Android 11（API 30）起，系统自动填充服务可在普通字段提供内联建议。点击建议由 Android 执行填充，建议内容不进入灵犀的词库、学习或 AI。旧版系统和未配置兼容服务的设备继续使用普通键盘。参见[原生界面实测](../../docs/eval/2026-12-31-native-ui.md)。

## 语音输入

键盘底行的「语音」键调用系统自带的端侧识别器（`SpeechRecognizer.createOnDeviceSpeechRecognizer`，Android 12 / API 31 起）。识别语言跟随系统语言，录音由系统识别服务完成，结果直接上屏，不经过拼音引擎，也不进入学习。点「停止」提前结束，静音时系统会自动结束；打字、点候选或拖动光标会取消当前识别。

首次使用时会弹出麦克风授权；拒绝且不再询问时打开应用详情页。灵犀只使用端侧识别器，不回退到可能上传音频的默认识别器。设备没有端侧识别、系统低于 Android 12 或语言不受支持时，键盘提示原因；Android 13 起缺少语言模型时会请求系统下载。密码类输入框不提供语音。

## 构建

安装 Android SDK 36、Build Tools 36.0.0、NDK 28.2.13676358、JDK 25、仓库 `rust-toolchain.toml` 指定的 Rust 和 NSH 0.12.0。确保 `cargo` 和 `nsh` 在 PATH 上。

```powershell
rustup target add aarch64-linux-android x86_64-linux-android
nsh component add android
.\gradlew.bat :app:assembleDebug :app:testDebugUnitTest
```

Android Studio 可直接打开本目录。Gradle 使用 Wrapper 9.3.1，APK 位于 `app/build/outputs/apk/debug/app-debug.apk`，支持 Android 8.0（API 26）以上的 ARM64 和 x86_64。可选环境变量 `LINGXI_NSH_ANDROID_ARCHIVE` 指向预先下载的官方 `nsh-embed-android.zip`，构建会核对固定 SHA-256。

构建有正式词库渠道的版本时，传入 `-PlingxiDictionaryChannel=https://host.example/channels/stable.json`，将示例地址换成已上线的灵犀 v1 词库通道。管理页下载清单与发布资源，核对长度和 SHA-256，并在共享引擎校验通过后切换当前版本。调试 APK 也支持通过系统文件选择器导入 `core/data/out` 的有效基础 `.lx`。安装完成后可断网输入。

## 连接设备测试

在本机模拟器或已授权的测试设备安装调试 APK 和独立编辑器。打开「灵犀输入法」，在系统设置启用并选择灵犀，再从管理页导入基础 `.lx`。输入测试使用合成文本。

```powershell
.\gradlew.bat :app:installDebug :ime-test-editor:installDebug
.\gradlew.bat :app:connectedDebugAndroidTest
```

也可以直接运行打包好的设备测试。以下命令依赖已经安装的 Debug APK 和独立编辑器，以 `emulator-5554` 为例。将 `.lx` 路径替换为本机的有效基础词库。测试通过应用的校验和激活路径安装词库，并恢复之前的系统输入法和软键盘显示设置。

```powershell
.\gradlew.bat :app:assembleDebugAndroidTest
adb -s emulator-5554 install -r .\app\build\outputs\apk\androidTest\debug\app-debug-androidTest.apk
adb -s emulator-5554 push D:\path\to\base.lx /data/local/tmp/lingxi-qa-base.lx
adb -s emulator-5554 shell run-as dev.lingxi.android mkdir -p files
adb -s emulator-5554 shell run-as dev.lingxi.android cp /data/local/tmp/lingxi-qa-base.lx files/qa-base.lx
adb -s emulator-5554 shell rm /data/local/tmp/lingxi-qa-base.lx
adb -s emulator-5554 shell am instrument -w -r -e qaDictionary qa-base.lx dev.lingxi.android.test/androidx.test.runner.AndroidJUnitRunner
```

`AuxiliaryCodeTest` 默认用虚构码表。要加跑真实笔画表，把 `core/data/out/` 下的 `aux-strokes.tsv` 和 `aux-strokes-metadata.json` 按上述方式复制到应用的 `files` 目录，再给 `am instrument` 加上 `-e qaStrokes aux-strokes.tsv`。不传该参数时此项显示为跳过。

在启用 WHPX 的 Windows 虚拟机中，可用以下命令启动 API 36 AVD，并用 `adb -s emulator-5554 shell getprop sys.boot_completed` 检查启动状态。值为 `1` 时 Android 已完成启动。

```powershell
emulator -accel-check
emulator -avd Lingxi_API_36 -port 5554 -accel on -gpu off -feature -Vulkan -no-window -no-snapshot -no-audio -no-boot-anim
```

Google APIs 镜像的系统服务频繁无响应时，可为自动化改用 API 36 AOSP ATD。本机已创建 `Lingxi_API_36_ATD`，用以下命令启动，并在 ADB 命令中将序列号替换为 `emulator-5556`。

```powershell
emulator -avd Lingxi_API_36_ATD -port 5556 -accel on -gpu off -feature -Vulkan -cores 4 -memory 4096 -no-window -no-snapshot -no-audio -no-boot-anim
```
