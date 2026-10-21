# macOS 构建与安装门禁

## 正常发布

从干净工作树执行：

```sh
bash apple/macos/Scripts/build-input-method.sh --install
```

脚本先在 `core/` 经固定 `/tmp/lingxi-cargo-dual-wrap.sh` 执行
`cargo build -p ffi --release --locked --offline --target-dir core/target`。
wrapper 按顺序持有 `/tmp/lingxi-cargo.lock`、`/tmp/lingxi-cargo-build.lock`，
并经过 `/tmp/lingxi-cargo-guard.sh` 的 4 GiB 内存门禁；缺少 wrapper/guard 或构建失败即停止，无直接 Cargo 旁路。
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

在仓库根运行 `/bin/bash apple/macos/Scripts/make-app-icon.sh`，由 `design/logo-app-icon.svg` 生成彩色 App 图标，由 `design/logo-menubar.svg` 生成透明背景的黑白菜单栏模板图，写入 `Sources/MacInputMethodApp/Resources/`（相对 macOS 包目录）。生成需 macOS 的 `sips`、`iconutil`、`tiffutil` 和 Python 3，不修改原创 SVG；加 `--check` 可逐字节核对设计与产物。资源随源码提交，构建仅拷贝并校验，bundle manifest 记录两份图标的 hash；缺失或改写会阻断验证。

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
bash -n apple/macos/Scripts/{build-input-method,verify-navigation-bundle,release-gates,test-build-install-gates}.sh
bash apple/macos/Scripts/test-build-install-gates.sh
```

需 macOS、Python 3、clang/ar、Git、plutil、codesign，以及上述固定 wrapper/guard。
测试只在临时 Git 仓库中构造真实 Mach-O/ar 与 ad-hoc 签名，Cargo/Swift 编译使用 stub；
实际 wrapper/双锁/guard 仍执行，测试子进程以 `vm_stat` stub 提供稳定内存数据。
所有安装请求均显式设置 `LINGXI_INSTALL_ROOT` 为临时目录，不访问用户输入法目录。
不以此测试宣称生产 Rust/Swift 全量构建或 IMK 运行验收通过。
