# 官方词库与词库管理契约（2026-10-30）

状态：词库选择与用户导入规则继续有效；本文的安装包内置资源、seed 回退与完整包分发条款，已由 [2026-11-13 词库独立分发设计](2026-11-13-dictionary-distribution-design.md) 替代。范围：macOS `DictionaryLibrary`、`HostConfig.installedBundle` 与偏好设置词库页。

## 产品规则

1. 基础词库有且只能启用一个；扩展词库允许启用零个或多个。
2. `seed.lx` 与 `base.lx` 都是基础词库，不是基础词库与扩展词库的关系。
3. 完整分发版只把 `base.lx` 展示为“灵犀完整基础词库”并默认启用；`seed.lx` 仅用于轻量包和异常回退，不在完整版中形成第二个官方基础选项。
4. 官方 `domain.lx` 是“灵犀领域扩展词库”，默认启用，进入现有扩展词库表格；用户可勾选或取消，变更后立即重建引擎。
5. 用户导入的基础词库仍可通过下拉框切换，但同时只有一项生效。用户导入的扩展词库默认关闭，可独立启用多个。
6. 偏好设置的只读状态必须来自 `HostConfig.installedBundle` 的实际结果，不再展示“词库管理当前未实现”等过期文案。

## 状态与兼容

- 现有 `enabledExtensionIDs` 继续记录显式启用的用户扩展，保持其默认关闭语义。
- 新增可选 `disabledBundledExtensionIDs`，只记录被用户显式关闭的官方扩展。缺省或旧 JSON 没有该字段时，官方扩展默认启用。
- 官方扩展重新启用时移除对应 disabled id；持久化后重启仍保持用户选择。
- 完整包存在官方 `domain.lx` 时，禁用后 `domainPaths` 必须为空，不得通过 legacy `dict/domain.lx` 把已禁用的官方领域层重新加载。
- 只有 seed 的轻量包保留 legacy `dict/base.lx` / `dict/domain.lx` 默认加载行为，但通过 `HostConfig.defaultBase/defaultDomain` 把它们分别纳入同一个可管理基础项和官方扩展项；界面选择与实际加载不得分叉，legacy domain 也可持久禁用。

## 分发与隐私

完整 DMG 的 App bundle 包含本机默认官方 `base.lx` 与 `domain.lx`，不包含用户 `learn/`、`user_history.jsonl`、`config.json`、词库勾选状态或其他个人学习数据。安装器只交付应用，不复制本机 Application Support 内容。

这是用户于 2026-10-30 明确要求的完整词库分发形态，取代历史“安装包只带 seed”的默认策略；轻量包仍只带 seed。当前本机 base 的 META 为 `GPL-3.0-only`（rime-ice），domain 带有各自许可声明，因此完整包必须附带与实际文件相符的 `NOTICE-base.txt`、`NOTICE-domain.txt` 和许可全文，不得复用描述其他词源或版本的 NOTICE。

## 验收

- `DictionaryLibraryTests`：官方 domain 默认启用、禁用持久化、重新启用；基础单选与用户扩展多选保持兼容。
- `HostConfigInstalledBundleTests`：完整包默认选择 bundled base；只有 seed 时维持原回退。
- `HostDomainConfigTests`：官方 domain 默认加载，禁用后为空，用户扩展路径独立解析。
- 构建门禁：`build-input-method.sh --full-dictionaries DIR` 只接受同时含 base/domain 与对应 NOTICE 的资源目录；manifest 记录四项 SHA-256，白名单允许且篡改校验拒绝异常资源。
- 分发包验收：包内 base/domain 与本机默认官方文件 SHA-256 完全一致，包内无个人数据；挂载 DMG 后再次检查 PKG payload、签名和 bundle 清单。
