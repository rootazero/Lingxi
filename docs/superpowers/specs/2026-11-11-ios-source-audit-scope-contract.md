# iOS source audit: product inputs vs local data/tool outputs

## 2026-11-11 修订

main 的真实完整构建发现源码门遍历整个 core，将未跟踪的 core/data/raw 上游语料中的符号链接，以及 core/tools/corpus/.venv 的 Python 链接当成产品源码而拒绝构建。隔离 worktree 没有这些开发数据，未暴露此错误。

源码审计仅排除以下三个明确非产品源目录及其子项：core/data/raw（离线原始上游语料）、core/target（Cargo 生成产物）、core/tools/corpus/.venv（本地语料工具解释器环境）。不按任意 .gitignore 或后缀放宽源码门，不移动/删除 main 的语料、缓存或虚拟环境。

其余 core 源码、所有 iOS/shared 源码继续检查符号链接、非法模块图和网络/凭据/录音/剪贴板符号。Xcode 显式编译输入、SwiftPM 依赖/链接图与产物检查不变；任何编译链指向 core 原始数据而非已审查的平台目录仍须拒绝。词库 source→native parser→manifest→bundle 以及 current build receipt 的输入/架构/哈希检查保持不变。

取舍：采用三个实际观察到的非源码目录，而非忽略所有未跟踪或 Git-ignored 文件，避免给新的隐藏源码开旁路。仍遍历并校验其他 source；具体非源码目录的变更必须单独审查。

回归：合法源码夹具中同时存在三个目录中的上游网络示例/断链，审计仍通过；core/crates/engine/src 的同样符号链接与网络能力仍被拒绝。原 transitive dependency/binary/foreign input tests 全部保留。
