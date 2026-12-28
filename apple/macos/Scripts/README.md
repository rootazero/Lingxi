# macOS 构建与安装门禁

## 正常发布

发布用的安装包由 GitHub 构建，见 [App 标准构建流程](../../../distribution/app-release.md)。在本机构建时，从干净工作树执行：

```sh
export LINGXI_DICTIONARY_CHANNEL_URL=https://raw.githubusercontent.com/rootazero/Lingxi/dictionary-channel/channels/stable.json
bash apple/macos/Scripts/build-input-method.sh
```

默认只生成 `apple/macos/dist/Lingxi-<版本>-<架构>.dmg`。DMG 根目录含带灵犀 Logo 的 pkg、`README-安装说明.txt` 和“许可与来源”文件夹；pkg 只作为 DMG 内部安装内容，不单独留在 `dist`。`.app` 是已签名的中间产物。安装说明中的版本、最低系统、架构、词库类型和提交取自本次 bundle，许可目录复制 bundle 中的全部 `NOTICE-*.txt`，不依赖旧 DMG 或手动补文件。

双击 DMG 内的 pkg 即可安装或覆盖升级系统级的 `/Library/Input Methods/Lingxi.app`，供本机所有用户使用。安装器会请求管理员授权，不需要手动拖拽；没有安装脚本，不打包或改写用户配置、API key、个人词库与学习记录。安装完成后注销并重新登录，让系统加载新进程和图标。首次安装需在系统设置的键盘输入源中添加“灵犀”。

安装包不含词库，首次启动时从上面的渠道地址下载。

DMG 卷和 App 使用同一份 `AppIcon.icns` 灵犀 Logo；pkg 文件也保留灵犀 Logo。构建先创建可写 HFS+ 镜像，写入 `.VolumeIcon.icns` 并设置卷自定义图标，再转换为压缩 DMG。对外只分发 DMG，不能只复制文件字节或剥离扩展属性，否则可能丢失图标元数据。

组件使用稳定的 package ID `com.lingxi.inputmethod.TrackA.pkg`；版本来自 `CFBundleShortVersionString`。禁止按 bundle ID 重定位，并采用整包 `upgrade` 覆盖，移除旧 bundle 的残留文件；允许相同版本重装以更新资源。pkg 只在 DMG 组装过程中作为中间文件存在。可用 `--app-only` 仅组装开发用 bundle，用 `--app-only --install` 走原有本机安装事务。`--no-sign` 隐含 `--app-only`；发布 DMG 需要干净工作树与已验证签名，`--allow-dirty` 只放行开发 bundle。

应用的基础 `CFBundleName`、`CFBundleDisplayName` 及中英本地化显示名均为“灵犀”；bundle ID、可执行文件名和既有安装路径保持稳定，以便覆盖升级。

当前应用使用 ad-hoc 签名，pkg 未做 Developer ID Installer 签名或 Apple 公证；pkg 随 DMG 分发，这是本机可测试的标准安装包，不代表已完成对外分发公证。

脚本先在 `core/` 经仓库内 `apple/Scripts/cargo-guarded.sh` 执行
`cargo build -p ffi --release --locked --offline --target-dir core/target`。
wrapper 按顺序持有 `/tmp/lingxi-cargo.lock`、`/tmp/lingxi-cargo-build.lock`，
并经过同目录 `cargo-memory-guard.sh` 的 4 GiB 内存门禁（GitHub Actions 的一次性 runner 为 2 GiB）；内存不足或无法读取即拒绝，不清理缓存、不调用 `purge` 或 `sudo`。缺少 wrapper/guard 或构建失败即停止，无直接 Cargo 旁路。
Rust archive 产出后才运行 Swift build，并删除旧最终 executable 强制重新链接外部 archive。
不提交 `core/target/`、Swift `.build/` 或 `dist/`。

`Contents/Resources/navigation-build.json` 保留既有资源/符号/hash 事实，另带 `provenance`：
HEAD、提交 tree、完整工作树内容指纹、Cargo 命令/工作目录、Rust profile/toolchain、
wrapper/guard hash、archive/header hash。可执行文件使用去签名后的 hash，以允许后续重签名。
指纹涵盖所有 tracked 与非 ignored 的 untracked 文件（含源码、Scripts、文档/spec/decision），
不靠 mtime；构建及组装过程中源码或 archive 改变会拒绝交付。

仅 clean 构建通过完整验证后，才在当前 Git 工作树的 git-dir 下
`lingxi-release-receipts/<manifest-sha256>.json` 登记 receipt（不入仓库）。

## 图标资源

在仓库根运行 `/bin/bash apple/macos/Scripts/make-app-icon.sh`，由 `design/logo-app-icon.svg` 生成彩色 App 图标，由 `design/logo-menubar.svg` 生成透明背景的黑白菜单栏模板图，写入 `Sources/MacInputMethodApp/Resources/`（相对 macOS 包目录）。生成需 macOS 的 `sips`、`iconutil`、`tiffutil` 和 Python 3，不修改原创 SVG；加 `--check` 可逐字节核对设计与产物。资源随源码提交，构建在编译前临时渲染并逐字节比对 SVG 与资源（不改写入库文件），然后拷贝到 bundle；manifest 记录两份图标的 hash。设计更新后忘记重新生成、文件缺失或内容被改写都会阻断发布。App/Dock 使用同一「Lx」连字的彩色 ICNS；菜单栏保留黑白模板 TIFF。

## 复用已构建产物

```sh
bash apple/macos/Scripts/build-input-method.sh --no-build \
  --manifest apple/macos/dist/Lingxi.app/Contents/Resources/navigation-build.json \
  --install
```

要求先前 receipt 已登记，且当前 HEAD/tree、完整工作树、header/archive/executable 都匹配。
receipt 原样保留，不重新 emit、不给未知 binary 补发来源；独立 `--emit-manifest` 只计算磁盘事实，
不能登记发布 receipt。新 commit、换工作树或丢失本地记录后需正常重建。
本地登记用于阻止误用/现场补造 manifest，不是防御同一用户恶意改写 `.git`、工具或脚本的签名证明。

## 安装事务与失败恢复

`--no-sign --install` 总是失败；`--allow-dirty` 不能放行安装。
非安装测试仍可用 `--no-sign`；`--allow-dirty` 只用于本地调试且不登记可复用 receipt。
自定义 `--dist` 应位于 ignored 目录或仓库外，不得与安装路径重叠（含软链别名）。

安装先完成组装、签名与 verify，再在安装根下复制隐藏 stage 并再次 verify。
这期间旧 `Lingxi.app` 不动；随后才将旧包 rename 到 snapshot、新包 rename 到正式路径，最后 post-swap verify。
错误、SIGINT、SIGTERM 统一回滚并清理 stage/空临时目录；只有成功后删除 snapshot。
回滚本身若失败，保留唯一旧 snapshot 并报出恢复位置，而不是无条件删除。
同根并发安装由隐藏 `.Lingxi.app.install-lock` 拒绝。

两次 rename 不是单次原子交换，不承诺 SIGKILL/断电恢复；异常退出后应检查隐藏 snapshot 与 install-lock，
先恢复旧包，确认没有安装进程后再手动清理锁。ad-hoc 签名不是 Developer ID 公证。

## 隔离回归测试

```sh
bash -n apple/macos/Scripts/{build-input-method,make-installer-pkg,make-installer-dmg,verify-navigation-bundle,release-gates,test-build-install-gates}.sh
bash apple/macos/Scripts/test-build-install-gates.sh
```

需 macOS、Python 3、clang/ar、Git、plutil、codesign，以及上述固定 wrapper/guard。
测试只在临时 Git 仓库中构造真实 Mach-O/ar 与 ad-hoc 签名，Cargo/Swift 编译使用 stub；
实际 wrapper/双锁/guard 仍执行，测试子进程以 `vm_stat` stub 提供稳定内存数据。
所有安装请求均显式设置 `LINGXI_INSTALL_ROOT` 为临时目录，不访问用户输入法目录。
测试还会用真实 `pkgbuild` / `productbuild` 生成中间 pkg 并展开，核对安装域、稳定标识、覆盖规则，以及包内文件与已签名 bundle 逐字节一致；再用真实 `hdiutil` 构建并只读挂载唯一 DMG，检查 DMG 卷的灵犀自定义图标、内含 pkg 的图标资源叉、安装说明及全部 NOTICE 与本次 bundle 一致。同时覆盖 SVG 改变但未导出 ICNS 的提前失败。测试不会运行 Installer，也不把包结构验证称为实际用户安装/升级验收。

不以此测试宣称生产 Rust/Swift 全量构建或 IMK 运行验收通过。
