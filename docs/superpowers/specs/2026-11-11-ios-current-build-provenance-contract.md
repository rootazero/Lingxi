# iOS 当前构建 provenance 契约

**2026-11-11 修订**：补充设置对齐 Task 8。既有 `docs/eval/assets/2026-11-07-ios27-production-canvas/inputs.json` 是历史构建记录，不修改它的 archive/source 哈希，也不把当前构建写回该文件。

## 构建拥有记录，检查只验证

沿用 `apple/ios/Scripts/build-rust-ios.sh` 与 `cargo-guarded.sh`。构建拥有者在命令开始前记录本次 Rust 输入身份，成功后核对未变化，并为这次成功执行写入新 receipt。输入包括 Cargo.toml/Cargo.lock/.cargo/core 的已跟踪和未忽略未跟踪文件，删除、符号链接状态需明确处理；生成 target/data 不充当源码。当前资源的源文件、NOTICE/许可证另按现有完整包契约记录哈希/大小。全部 Cargo 逐条通过既有双锁与内存 guard，生产构建使用 `--locked --offline`，不自动安装 target 或下载。

必须证明本次归档来自该构建，而不是重散列旧文件。可在新的 worktree 内忽略 target 目录构建，再检查/保存到既有平台固定 archive 路径；不得删除其他构建缓存。若替换不同的已有归档，先记录其身份并保留原产物备份。记录 host-native、arm64 iOS device 和 arm64 iOS Simulator 的完整命令/实际退出状态、工具链、输入前后身份、最终各输出哈希/字节数及平台/架构验证。某命令失败或输入变化则拒绝成功 receipt。新 receipt 是可信本地流程的审计记录，不声称能防同账户用户恶意伪造。

## 当前验收与历史验收分开

在现有 verifier 上增加显式的当前 receipt 选择，而不是更换历史默认。默认历史命令保持原行为；新 lane 必须验证固定 schema、期望完整输入/输出集合、归档路径、当前源码身份、源资源身份、哈希/大小以及 Mach-O 架构/平台。缺少字段、缺件、错误 target、来源改变、重定向到外部文件或只给任意 archive 的散列，都不能通过。checker 本身不构建、不下载、不从缺失输入回退到旧 receipt。

iOS build/gate wrappers 选择新 receipt 时必须消费该 receipt 验证的实际归档。**2026-11-11 复审补充**：当前 receipt 的签名 archive lane 不接受任意 Xcode 参数、构建变量或 xcconfig；只接受文档明确列出的签名/provisioning 字段，拒绝重复、条件字段和其他可改编译/链接/项目/目标/entitlement 的选项。构建命令将受校验的 archive 链接路径保持不可覆盖。receipt 输出只能位于本 worktree 已忽略的证据目录且不在任何源码输入根、固定/临时构建产物或现有文件路径内；发布 receipt 不能引入新的被捕获构建输入。上述检查须在 Cargo/Xcode 副作用前完成。允许的路径和字段是构建入口契约，不是通用配置框架。同一次最终 Xcode/Swift/native 测试及包校验明确绑定这些文件；编辑受覆盖输入后重新构建/验证。资源 admission 继续通过现有 native CLI，不能因为新 receipt 绕过语言资源/NOTICE检查或 capability gate。签名设备、无签名通用 device compile、simulator 测试和真实 Device Hub 安装/UI，是四种不同证据，不互相替代。

## 测试

先添加可执行 tooling RED：拒绝不完整字段/文件集合、tracked 与 untracked 输入漂移、资源哈希改变、错误路径/平台、构建失败或构建中变动；证明原历史默认不变。受控构建 runner 只能证明流程，不能冒充实际编译。随后执行真实 guarded offline build，检查新归档，当前 lane通过且历史 receipt保持原样。重新运行 native/shared/iOS Swift 与 simulator完整suite和包检查；所有日志/receipt独立保存。真机连接后才做真实签名安装与 Device Hub 验证。
