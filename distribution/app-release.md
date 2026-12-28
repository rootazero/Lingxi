# App 五平台标准发版流程

五个平台的安装包统一由 GitHub 上的 [`app-build` 工作流](../.github/workflows/app-build.yml)构建。工作流只生成安装包，不对外发布。2026-12-28 首次用它构建出 26.12.28 的全部安装包（[运行 52217493957](https://github.com/rootazero/Lingxi/actions/runs/52217493957)，提交 `bb54cd8e`）。

**每个版本使用一个临时分支 `app-build/<版本>`。** 从最新的 `main` 建分支，推送后自动构建。五平台包核对、升级和打字验收通过后，将同一提交快进合入 `main`。主线 CI 通过、交付物归档后，删除这一个版本的远端分支、本地工作树和本地分支。下次发版从当时的 `main` 重新开始。这样构建失败时，主线仍保留上一个已验证版本。

`main` 是长期代码分支。`dictionary-channel` 长期提供客户端读取的 `channels/stable.json`，清理构建分支时保留它。词库单独发布，见[词库的发布与撤回](README.md)。安装包不含词库，用户首次启动时下载，所以**渠道里必须先有可用的词库版本**。

## 产物

| 平台 | 产物名后缀 | 签名状态 | 工作流已验证 |
|---|---|---|---|
| macOS（Apple 芯片） | `macos-arm64` | ad-hoc 签名，未公证 | 构建门禁、包内版本 |
| iOS | `ios-unsigned` | 未签名，须用开发者证书重新签名才能安装 | App 与键盘扩展的版本 |
| Android | `android-test-signed` | 每次构建临时生成的密钥 | 单元测试、签名、版本 |
| Linux（x64，Ubuntu 24.04 与 Debian 13） | `linux-x64` | 无 | 在两个系统中安装，并真实下载词库 |
| Windows（x64） | `windows-x64-selfsigned` | 每次构建临时生成的证书，14 天到期 | 桌面测试、全新安装、注册的键盘与安装包一致、窗口可见、运行时覆盖安装、关窗后退出 |

另有 `SHA256SUMS` 列出全部文件的摘要。

这些安装包供自己的设备和测试使用，**还不能当作正式版分发**：

- Android 每次构建的密钥都不同，新包不能覆盖旧包，只能先卸载，旧数据会随之删除。
- Windows 的使用限制与安装步骤见 [Windows 说明](../platform-only/windows/README.md#current-standard-self-signed-installer)。
- 仓库公开期间，登录 GitHub 的任何人都能下载这些产物，直到它们过期（目前约 90 天）。产物里不能放私钥、个人数据或其他不能公开的内容。

## 步骤

需要 Python 3.11 以上和已登录的 `gh`。下文从仓库根目录开始，以 `27.3.1` 为例。任何检查失败时停止当前步骤。推送构建分支、更新主线及清理远端分支前，分别核对操作范围和授权。

1. **定版本号。** 版本号是发布日期 `YY.M.D`，不补零；当天再发时用下一天的日期。从最新的 `main` 建分支，worktree 只能放在 `.worktrees/` 下：

   ```bash
   git fetch --no-tags --no-prune origin refs/heads/main:refs/remotes/origin/main
   git worktree add --no-track -b app-build/27.3.1 .worktrees/app-27.3.1 origin/main
   cd .worktrees/app-27.3.1
   python3 distribution/app_version.py 27.3.1
   python3 distribution/app_version.py
   git diff --check && git diff
   (cd distribution && python3 -m unittest -v)
   bash apple/Scripts/cargo-guarded.sh cargo fmt --all --check
   files=(apple/{macos/Sources/MacInputMethodApp,ios/LingxiApp,ios/LingxiKeyboard}/Info.plist
          nsh/{desktop,mobile}/nsh.json platform-only/android/app/build.gradle.kts platform-only/linux/fcitx5/CMakeLists.txt)
   git add -- "${files[@]}"
   git diff --cached --check && git diff --cached --stat
   git commit -m "chore: App 版本 27.3.1" -- "${files[@]}"
   ```

2. **推送分支，构建自动开始。** 修复也在这个分支上做，`main` 不会留下失败的尝试：

   ```bash
   git push -u origin app-build/27.3.1
   built=$(git rev-parse HEAD)
   gh run list --workflow app-build --branch app-build/27.3.1 --commit "$built"
   ```

3. **等待结果。** Windows 约 70 分钟，其他平台约 5–10 分钟：

   ```bash
   read -r -p "本次 app-build 运行编号 " run
   gh run watch "$run" --exit-status
   ```

4. **有任务失败就修复**，方法见下一节。
5. **下载并核对。** 所有任务（包括 `checksums`）都成功后，换一个空目录下载：

   ```bash
   test "$(gh run view "$run" --json headSha --jq .headSha)" = "$built"
   gh run view "$run" --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'
   out="target/releases/app-27.3.1-$run"
   mkdir -p target/releases && mkdir "$out"
   gh run download "$run" --dir "$out"
   (cd "$out" && shasum -a 256 -c Lingxi-27.3.1-SHA256SUMS/SHA256SUMS.txt)
   ```

6. **在测试设备上试装。** Windows 作业只验证全新安装和同包覆盖。按[运行中升级步骤](../platform-only/windows/README.md#2-try-the-upgrade-on-the-test-machine)从旧版所有用户安装升级，再按[系统输入法清单](../docs/guides/2026-12-25-system-input-method-checklist.md#windows)实测打字。记录两版 Setup 的 SHA-256、证书完整指纹和有效期。缺少系统键盘的包也能全新安装，因此必须核对升级后注册的 DLL。
7. **合入 `main`。** 只用快进，这样 `main` 上就有构建时的那个提交：

   ```bash
   git fetch --no-tags --no-prune origin refs/heads/main:refs/remotes/origin/main
   test "$(git rev-parse HEAD)" = "$built" &&
     git merge-base --is-ancestor origin/main "$built" &&
     git push origin "$built:refs/heads/main"
   ```

   如果 `main` 已前进，先审阅差异并在构建分支合并最新主线，逐文件解决冲突。从第 2 步重新构建并验收，使用新提交和新运行编号。
8. **归档并清理。** 核对远端 `main` 含已验收的提交，并确认该提交的 CI 通过。记录版本、提交、运行链接和校验清单。把安装包和证据复制到工作树外的项目归档目录，再次校验摘要。确认工作树干净且远端临时分支仍指向 `$built`，再依次删除远端临时分支、工作树和本地分支。若有新提交或未归档文件，保留现场复核。

## 例外：手动构建主线

推送 `main` 只触发常规 CI。经明确确认需要从已有主线提交构建时，可以用 `gh workflow run app-build.yml --ref main` 手动触发。记录返回的运行编号，核对 `headSha` 和预期提交一致，再按第 3–6 步验证并归档。此路径无法在合入前拦住构建失败。若主线版本号已用于其他提交，先解决版本冲突。

## 构建失败时

- **先看日志，找到根因再改。** `gh run view --log-failed` 可能因日志含终端控制符而报错，这时直接取原始日志：

  ```bash
  gh run view <运行编号> --json jobs --jq '.jobs[]|"\(.databaseId) \(.name) \(.conclusion)"'
  gh api --allow-escape-sequences repos/rootazero/Lingxi/actions/jobs/<任务编号>/logs > target/job.log
  ```

- **一次推送会取消同一分支上正在运行的构建。** Windows 耗时最长，先等它出结果，把几处修复攒在一起再推送。
- **只有确认是网络或 runner 的偶发故障时才原样重跑**：`gh run rerun <运行编号> --failed`。
- **不要靠跳过测试、放宽检查或去掉校验和来通过构建。**

首次构建遇到过的问题，都已在代码或工作流中修好，再出现时可以对照：

| 现象 | 根因 | 现在的做法 |
|---|---|---|
| Windows 键盘组件用错 Rust 版本 | 在仓库目录外调用 Cargo，读不到仓库指定的版本 | 构建脚本固定使用仓库指定的版本 |
| Windows 宿主测试找不到 `base.lx` | runner 上没有词库 | 构建前从正式渠道下载，逐个核对 SHA-256 |
| Windows 安装以退出码 40 结束，提示 `Cannot establish the initiating account…` | runner 没有简体中文语言 | 开始时加入 `zh-Hans-CN`，并确认桌面会话可用，不满足就立即失败 |
| Windows 安装测试全部通过，步骤却失败 | 被测命令预期的非零退出码成了脚本的退出码 | 测试末尾明确返回 0 |
| Windows 设置窗口从不显示，升级又提示文件被占用（26.12.27 与 26.12.28） | NSH 0.11 起，根节点里只要声明了窗口，就不再自动打开首窗口；测试夹具延迟挂载，没有暴露问题 | `SettingsWindow.tsx` 明确声明设置窗口；安装程序先请运行中的灵犀退出；构建后用 `check-installed-app.ps1` 检查 |
| Android 报 `gradlew` 没有执行权限 | 文件入库时缺少可执行位 | 已补上 |
| macOS、iOS 因内存不足拒绝构建 | runner 的空闲内存达不到开发机的 4 GiB 门槛 | GitHub 上的门槛为 2 GiB，开发机不变 |
| macOS 下载 ONNX Runtime 失败 | 微软的下载地址已失效 | 从本仓库的 [`deps-onnxruntime-1.24.2`](https://github.com/rootazero/Lingxi/releases/tag/deps-onnxruntime-1.24.2) 下载，SwiftPM 核对校验和。**不要删除这个 Release** |

## 维护工作流

- NSH、Android NDK 和 Xcode 的版本都写死在工作流里。升级 NSH 时，同时修改下载地址和两处 SHA-256（Linux 与 Windows）。
- 新增平台时，把任务加进 `checksums` 的 `needs`，否则缺少它也会显示成功。
- 新增写有 App 版本号的文件时，把它加进 [`app_version.py`](app_version.py) 的 `PLACES`。各处版本不一致时，`version` 任务会让整个构建失败。

## 正式分发前还缺什么

- **Windows**：公开信任的代码签名证书。
- **macOS**：Developer ID 签名与公证。
- **iOS**：开发者证书、描述文件和 App Store 或 TestFlight 流程。
- **Android**：一把长期保管的发布密钥。丢失后，已安装的用户无法再升级。
