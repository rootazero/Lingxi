# 词库运行时契约（v1，2026-10-21）

状态：P0 已实现（`core/crates/dict/src/{manifest.rs,catalog.rs,payload.rs}`）。
范围：**已校验资源（manifest + payload）的目录契约与不可变快照**。宿主热替换引擎不在本阶段内。

## 目标与边界

qingjian 的可迁移设计里，“词库可导入、可启停、可移除、可刷新”依赖一个稳定的运行时契约。
Lingxi 的现状是：`Engine` 只在 FFI host create 时加载一个 base（`engine::Base::open`），
没有可替换的 `Arc<Dictionary>`，也没有 generation。因此本阶段只做两件事：

1. `manifest.json` 的受限 schema 与 provenance 字段；
2. 词库目录的 discover / import / enable / disable / remove / reload，以及不可变 `LexiconSnapshot`。

**明确未实现**：本模块**永不自动替换**正在运行的 `Engine`。`reload()` 重建目录快照
（manifest + payload 指纹 + 启用集合），并通过 `changed` / `engine_rebuild_required`
告诉宿主是否需要自己重建 Engine；没有 Engine 指针被换掉，也没有“下一键生效”。

## manifest v1

文件：`<root>/<id>/manifest.json`，扁平 JSON 对象，值只允许字符串与非负整数。
不依赖 serde，由 `dict::manifest` 手写解析；字段顺序在解析时无关，输出时固定。
`LEXICON_MANIFEST_SCHEMA_VERSION = 1`，其他版本直接拒绝。

| 字段 | 类型 | 约束 |
| --- | --- | --- |
| `schema_version` | 整数 | 必须为 1 |
| `id` | 字符串 | `LexiconId`：1–64 字节，小写字母/数字/`_`/`-`/`.`，首字符字母或数字，禁止 `..` |
| `kind` | 字符串 | `base` / `domain` / `user` / `code_table` |
| `origin` | 字符串 | `bundled` / `user_installed` / `learned` |
| `name` | 字符串 | 非空，≤256 字节 |
| `license` | 字符串 | 非空，≤256 字节（provenance 必填） |
| `attribution` | 字符串 | ≤1024 字节，可为空 |
| `source` | 字符串 | ≤1024 字节，可为空 |
| `source_revision` | 字符串 | ≤128 字节，可为空 |
| `data_version` | 字符串 | 非空，≤64 字节，可打印 ASCII |
| `sha256` | 字符串 | 空 = 未声明；否则必须 64 位小写十六进制 |
| `entry_count` | 整数 | 0..=u32::MAX |
| `file_name` | 字符串 | 单层文件名，非隐藏，`[A-Za-z0-9._-]`，扩展名 `.lx` 或 `.tsv` |

`entry_count` 不是声明式元数据：`discover` 与 `import` 都会解析 payload（`.lx` 走
`Dictionary::open` / 容器校验，`.tsv` 走现有 TSV 解析器）并与 `entry_count` 严格比对，
不一致即拒绝。因此进入快照的词库是“manifest 与 payload 都已校验”的资源。payload 大小
统一受 `MAX_PAYLOAD_BYTES = 64 MiB` 约束（`.lx` 与 `.tsv` 一致；`import` 对 staging
副本再验一次，回执描述的是最终提交的内容）。

拒绝语义（`ManifestError`）：未知 schema、未知字段、重复字段、缺失字段、字段类型错误、
NUL / 其他控制字符、超出长度、整数溢出、非法 id、路径穿越 / 绝对路径 / 多层文件名、
非法哈希。清单本体上限 64 KiB。

`sha256` 目前**只记录不校验**：workspace 的 sha2 只存在于离线工具 `tools/lx-build`，
库 crate 不新增加密依赖，也没有在这里自算哈希。`ImportReceipt.sha256_verified`
恒为 `false`，避免把“声明值”误当“已验证”。

## 目录与快照

```
<root>/
  .enabled             # 每行一个 id，隐藏状态文件（临时文件 + rename 原子替换）
  <id>/manifest.json
  <id>/<file_name>     # 实际数据文件
  .trash/<id>[.n]      # 移除后的隔离区，不直接删除
  .staging-<id>[.n]    # 导入临时目录
  .enabled-tmp-*       # 状态文件临时名（失败即清理）
```

状态文件是 **advisory** 的：缺失、不是普通文件（例如被建成目录或符号链接）、超过
`MAX_STATE_BYTES = 64 KiB`、非 UTF-8、或含非法/越界 id 行时，按“这些行不可信”降级处理
（整体为空或忽略坏行，最多读取 `MAX_LEXICONS` 行），不会让 catalog 永久打不开。真实 I/O
故障（权限、磁盘错误）仍然返回 `CatalogError::Io`。所有扫描都会跳过 `.` 开头的目录，
`LexiconId` 也禁止以 `.` 开头，因此状态文件、隔离区与 staging 目录不可能被当成词库。

`LexiconSnapshot` 不可变：构造时按 `id` 排序、拒绝重复；enabled 集合排序去重，并过滤掉
已不在 manifests 中的 id。每个词库还带一个 **payload 指纹**
（`PayloadFingerprint { len, modified }`：文件长度 + 修改时间，来自 `metadata`，不读时钟、
不做哈希），用于发现“manifest 没变、payload 被外部替换”的情况。

`generation` 从 1 开始；import / enable / disable / remove 在实际改变快照内容时 +1。
`reload()` 先比较内容（manifest 列表、payload 指纹、启用集合，**忽略 generation**）：
内容相同则保留旧 generation 并返回 `changed = false`，宿主无需重建 Engine；内容变化才
+1 并返回 `changed = true`。调用方持有的旧 `Arc<LexiconSnapshot>` 永远保持旧状态。

`LexiconCatalog` API：

- `new(root)`：扫描现有目录（root 不存在则空快照），generation = 1。
- `discover()`：只读扫描，返回 `Discovery { manifests, fingerprints, rejected }`，不改 generation。
  目录名必须等于 manifest id；数据文件必须是普通文件并通过 payload 校验；符号链接目录被拒绝。
- `import(source_dir, id?)`：校验源目录、manifest 与 payload；若给 `id` 则改写并重新校验；
  先对源做初验，再复制到 `.staging-*` 并对**副本**完整重验（payload 解析、`entry_count`、
  大小上限），随后构造候选快照（重复 id、`MAX_LEXICONS`、字段校验都在提交前完成），
  最后 `rename` 到 `<root>/<id>`；失败清理 staging，快照与 generation 不变。
  导入不自动启用。重复 id → `Duplicate`。
- `enable(id)` / `disable(id)`：先构造候选快照，再原子写 `.enabled`（临时文件 + rename），
  写盘失败时清理临时文件并保留旧快照。
- `remove(id)`：只要 `<root>/<id>` 是**真实目录**（不是符号链接）就隔离，即使该目录在
  扫描时被 rejected——损坏词库可以移除后重新导入。先构造候选快照，`rename` 到 `.trash/`，
  再写 `.enabled`；写盘失败时尽力把目录 `rename` 回原位（回滚失败也只报告写盘错误，
  内存快照仍是旧的）。移除 rejected 目录不改变快照内容，因此 generation 不推进。
  任何返回 `Err` 的 mutating API 都不会推进 generation。

状态文件写入顺序：临时文件 `create` → `write_all` → `sync_all` → `rename` → 尽力对
catalog root 目录 `sync_all`（平台/文件系统不支持目录 fsync 时忽略）。这只保证“单文件
原子替换 + 尽力的目录项落盘”，**不是**数据库级持久化：没有 WAL、没有崩溃恢复，
也不保证 rename 之后目录项在所有平台上都立即持久化。
- `reload()`：重建目录快照（重新扫描 manifest + payload 指纹，读取 enabled 状态）；
  内容不变时 generation 与快照都不变，内容变化时 generation +1。`ReloadResult` 含
  `installed`、`enabled`、`rejected`、`changed`，且 `engine_rebuild_required == changed`。
  它不会替换运行中的 Engine。

一个坏目录不会阻断其它词库：`discover` / `reload` 把它放进 `rejected`，快照只包含可用资源。
目录数超过 `MAX_LEXICONS = 256` 时同样只保留按 id 排序的前 256 个，其余进入 `rejected`，
catalog 仍可打开；只有“再导入一个”会因候选快照超限而失败（磁盘不变）。
`LexiconSnapshot::new` 还会对每个 manifest 重新跑 `validate()`：公开字段可以绕过解析器构造，
快照入口不能信任它们。

## 下一阶段接线（host rebuild）

推荐的最小接线方式：

1. 宿主持有 `Arc<LexiconSnapshot>`，在每次 `enable` / `disable` / `remove` 后用返回的
   generation 判断是否需要重建 `Engine`；`reload()` 直接看 `changed` /
   `engine_rebuild_required`，无变化时跳过重建。
2. 重建时读取 `snapshot.enabled()` 中 kind = base 的那一份 manifest，`Base::open(root/id/file_name)`
   构造新 Engine，并用 generation 标记当前活动实例；旧实例处理完进行中的按键后丢弃。
3. 热替换真正落地前，任何 UI 都不能把 `reload()` 描述为“已生效”。在 FFI 侧如果要暴露
   快照状态，应新增带 `version` / `size` / 借用生命周期的 `LxLexiconSnapshotInfo`；
   本阶段没有修改 `core/crates/ffi`，以避免在 host create 路径上引入未验证的所有权语义。

## 验证

```bash
cargo fmt --all --check
cargo test -p dict
cargo clippy -p dict --all-targets -- -D warnings
cargo check -p ffi
```

测试覆盖：manifest roundtrip 与各类拒绝、目录 discover / rejected 报告、`.lx`/`.tsv`
payload 与 `entry_count` 校验、导入原子性（含 `MAX_LEXICONS` 失败不留目录）、
enable/disable 的持久化与 generation、状态文件 advisory 化（坏行 / 目录 / 超限）、
写盘失败的快照与磁盘一致性（enable 不推进 generation、remove 回滚目录）、
quarantine 移除（含 rejected 目录移除后重新导入、符号链接不被操作）、
reload 的 `changed` 语义（无变化不推进 generation）、payload-only 外部替换被 fingerprint
识别、导入后重新打开目录无 rejected、旧快照不可变。
