# Windows NSH L1 Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Windows 上交付一个使用共享 NSH TSX 候选框/设置界面、真实 `core/crates/ffi` 引擎和真实词库的 L1 输入工作台，可输入、选词、上屏并保存首版设置。

**Architecture:** `nsh/desktop` 持有可复用的 TSX UI、纯布局/主题与 native contract；`platform-only/windows` 持有 Windows 配置、资源解析、Rust FFI host 和生命周期。TSX 只消费拥有所有权的 snapshot，不接触指针、不重写候选算法。首个任务是临时目录中的设计闸门；raw key 捕获或 Windows FFI 链接不成立时停止实施并回到设计。

**Tech Stack:** NSH 0.5.0、TSX、Rust、NSH native module typed `JsObject`/class、Lingxi `ffi` C ABI、serde/serde_json、Windows `%APPDATA%`/`%LOCALAPPDATA%`、`nsh check`/`nsh test`、Cargo test。

---

## Global Constraints

- 设计事实源：`docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md`。不得在实施中静默改成 IPC、另一套 UI 或另一套候选算法。
- 首版只做 L1：无 TSF、无系统输入法安装、无 AI/L2/L3、无语音/剪贴板、无设置占位开关。
- 不修改 `core/crates/ffi` 的公开 ABI；不绕过 FFI 直接调用 `engine`；不在 `core` 加 NSH/Windows UI。
- 所有 `LxHost` 调用在同一串行 native 上下文完成；所有借用 frame/字符串在返回 TSX 前深拷贝。
- 保持 macOS/iOS 和 core 现有行为；不格式化或“顺手修复”无关文件。
- 测试使用真实 core 资源与临时配置/学习目录，不 mock FFI 语义，不写真实用户配置。
- NSH 命令显式使用 `$env:LOCALAPPDATA\nsh\bin\nsh.exe`，避免依赖旧终端 PATH。
- 本仓库实际默认分支为 `main`；只提交本计划新增/修改的目标文件。
- 用户可见文案用简洁中文；未实测前不得声称性能达标。

## Review Focus

1. **设计闸门：** raw keyboard 捕获、typed native class、Windows FFI 链接和打包资源路径必须由 spike 证明，不能用普通 `TextInput` 冒充 raw-key 工作台。
2. **FFI 安全：** `size/version`、候选 ABI v2、同 handle 串行调用、setter 后紧接 current frame、借用数据深拷贝、非 OK 保留上一有效 snapshot。
3. **配置事务：** 先成功应用 host，再原子保存；保存失败显示“已生效但未保存”；坏 JSON/错误类型不覆盖原文件；未知字段往返保留。
4. **输入正确性：** Enter 提交 raw input；UI 不自行分页/排序；commit 只消费一次；Backspace/Esc 不改已提交文本。
5. **UI 一致性：** macOS 语义尺寸/token；候选中显示拼音控制 preedit 辅助行，不是逐候选注音；DirectWrite 下不裁字/重叠。
6. **边界：** 缺词库禁用输入但设置诊断可开；暂停学习不删除旧数据；无网络、无遥测、无系统凭据服务。

## File Map

### 新增：共享 desktop

- `nsh/desktop/nsh.json` — NSH mixed app 配置。
- `nsh/desktop/Cargo.toml` — standalone NSH Rust crate，路径依赖 Windows native host。
- `nsh/desktop/src/lib.rs` — 注册 TSX `app/native` 所需的 Windows native class/module。
- `nsh/desktop/App.tsx` — 工作台、窗口切换与真实 native host 生命周期。
- `nsh/desktop/native.ts` — `DesktopKey`、`DesktopSnapshot`、`DesktopSettings`、`DesktopInfo`、状态联合类型。
- `nsh/desktop/candidate/CandidateView.tsx` — preedit、拼音辅助行、候选、选中态和翻页。
- `nsh/desktop/candidate/candidate-layout.ts` — 纯布局计算，不切片候选。
- `nsh/desktop/candidate/candidate-layout.test.ts` — 横/竖排、长文本、展开、5/8 项。
- `nsh/desktop/theme.ts` — 语义 token 与 `colorScheme()` 浅深色。
- `nsh/desktop/theme.test.ts` — token 完整性及浅深色区分。
- `nsh/desktop/workbench/Workbench.tsx` — key capture、已提交输出、错误状态和设置入口。
- `nsh/desktop/workbench/Workbench.test.tsx` — 真实 UI 状态转换； native 边界使用 fake contract，不模拟引擎算法。
- `nsh/desktop/preferences/Preferences.tsx` — 首版有效设置和只读信息。
- `nsh/desktop/preferences/Preferences.test.tsx` — 设置交互、错误/保存状态与无占位项。
- `nsh/desktop/scripts/stage-resources.ps1` — 从 `core/data/out` 复制 base/domain、写 SHA-256 manifest。
- `nsh/desktop/scripts/build-windows.ps1` — stage、check、test、Windows package 的单一入口。
- `nsh/desktop/resources/README.md` — 生成资源来源和禁止手改说明。
- `nsh/desktop/resources/.gitignore` — 忽略生成词库和 manifest。
- `nsh/desktop/.gitignore` — 忽略 `.nsh/`、构建产物。

### 新增：Windows 薄宿主

- `platform-only/windows/Cargo.toml` — standalone workspace；依赖 `../../core/crates/ffi`、NSH、serde 等。
- `platform-only/windows/src/lib.rs` — crate exports。
- `platform-only/windows/src/types.rs` — `JsObject`/`PropEnum` contract 和拥有型 Rust 数据。
- `platform-only/windows/src/config.rs` — config 默认值、校验、未知字段合并、原子替换。
- `platform-only/windows/src/resources.rs` — 开发/打包资源解析、SHA-256 校验、平台目录。
- `platform-only/windows/src/ffi_host.rs` — 唯一 unsafe FFI 适配、snapshot 深拷贝、生命周期。
- `platform-only/windows/src/host.rs` — 串行业务 facade：process/apply settings/consume commit/persist。
- `platform-only/windows/tests/config.rs` — 真实文件配置测试。
- `platform-only/windows/tests/resources.rs` — 临时资源、损坏/缺失与路径测试。
- `platform-only/windows/tests/host_l1.rs` — 真实 FFI 与真实 core 资源的 L1 集成测试。
- `platform-only/windows/README.md` — 构建、运行、资源、真机验收和已知边界。

---

## Task 1: 用临时 mixed spike 验证四个设计前提

**Files:**
- Create only under `$env:TEMP\lingxi-nsh-windows-spike\`；不进入产品目录。
- Reference: `docs/superpowers/specs/2026-11-12-windows-nsh-foundation-design.md` §12。

- [ ] **Step 1: 写 spike 检查清单并生成 mixed 应用**

记录四项必须通过：raw key（含字符、数字、Backspace/Esc/Enter/`-`/`=`/`[`/`]`、修饰键和焦点）、TSX 调用 Rust class 并往返嵌套 `JsObject`、Windows 链接真实 `ffi`、开发及 package 后词库文件可解析。

```powershell
$env:PATH = "$env:LOCALAPPDATA\nsh\bin;$env:PATH"
nsh init --template mixed "$env:TEMP\lingxi-nsh-windows-spike"
nsh --version
# Expected: nsh 0.5.0 (f4d68f7)
```

- [ ] **Step 2: 先验证 raw key，再写其他探针**

在临时 App 中使用 NSH 当前官方支持的 key/focus API；把 `key`、文本、shift/ctrl/alt、focus/blur 打到屏幕。若只能得到普通文本框已处理文本，记录为失败，不通过过滤 `onChange` 宣称 raw-key 成功。

人工逐项按键并保存结果。必须能区分：字符输入、数字选词、控制键、Ctrl/Alt 系统快捷键、Shift/Caps、窗口失焦。

- [ ] **Step 3: 验证 typed native 与真实 FFI**

临时 Rust class 返回嵌套拥有型对象；再把 `core/crates/ffi` 加为路径依赖，用真实 `core/data/out/base.lx` 创建/处理/销毁 host。TSX 显示真实候选文本，不复制算法。

```powershell
nsh check "$env:TEMP\lingxi-nsh-windows-spike"
nsh run "$env:TEMP\lingxi-nsh-windows-spike"
```

Expected: TypeScript/Rust 通过；Windows 进程链接并运行；输入 `nihao` 返回非空真实候选。

- [ ] **Step 4: 验证资源 package 路径并记录闸门结论**

用 NSH assets/package 官方机制携带一个小的二进制探针文件，再验证 `base.lx`/`domain.lx` 的实际文件路径获取方式。不能把 `asset:/...` URL 未经验证直接传给 FFI。

```powershell
nsh test "$env:TEMP\lingxi-nsh-windows-spike"
nsh package "$env:TEMP\lingxi-nsh-windows-spike" --platform windows
```

Expected: headless 测试通过；打包产物运行时可把两个有效绝对文件路径交给 FFI。

- [ ] **Step 5: 闸门失败则停止**

任何一项失败：不要开始 Task 2。把最小复现、NSH 文档/版本、失败输出和需要调整的架构写回设计讨论，等待用户批准新方案。尤其不得静默改成 IPC 或普通 TextInput。

- [ ] **Step 6: 闸门通过后记录证据**

在 `platform-only/windows/README.md` 建“NSH 0.5.0 spike 验证”小节，记录日期、四项结果、所用 key API 和资源路径机制；临时 spike 不提交。

```powershell
git add platform-only/windows/README.md
git commit -m "docs(windows): record nsh capability verification"
```

## Task 2: 建 shared shell、强类型 contract 和 Windows 配置存储

**Files:**
- Create: `nsh/desktop/nsh.json`, `nsh/desktop/Cargo.toml`, `nsh/desktop/.gitignore`, `nsh/desktop/src/lib.rs`, `nsh/desktop/App.tsx`, `nsh/desktop/native.ts`
- Create: `platform-only/windows/Cargo.toml`, `platform-only/windows/src/lib.rs`, `platform-only/windows/src/types.rs`, `platform-only/windows/src/config.rs`, `platform-only/windows/tests/config.rs`

- [ ] **Step 1: 先写配置失败测试**

覆盖：缺失文件/字段默认；`page_size` 钳 5...8；宽度钳 280...800；非法类型和坏 JSON 返回错误且不覆写；未知字段和 Unicode/LF 内容往返；暂停学习字段；同目录原子替换失败保留旧文件。

公开接口固定为：

```rust
pub struct ConfigStore { /* path + 私有状态 */ }
impl ConfigStore {
    pub fn at(path: PathBuf) -> Self;
    pub fn user_default() -> Result<Self, ConfigError>;
    pub fn load(&self) -> Result<DesktopConfig, ConfigError>;
    pub fn save(&self, next: &DesktopConfig) -> Result<(), ConfigError>;
    pub fn reload(&self) -> Result<DesktopConfig, ConfigError>;
}
```

`DesktopConfig` 用 `#[serde(flatten)] extra: BTreeMap<String, serde_json::Value>` 保留未知字段；已有跨平台键显式命名为 `inputScheme`、`jianpinEnabled`、`page_size`、`learning_paused`、`showPinyinInCandidates` 和 11 个 fuzzy 键，desktop 新键为 `candidateOrientation`、`candidateHorizontalWidth`。默认 `version=1`。

- [ ] **Step 2: 运行测试确认红灯**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --test config
```

Expected: 因类型/实现尚不存在而编译失败或测试失败。

- [ ] **Step 3: 实现配置与原子写入**

默认值与 spec 一致；读取范围钳制，但 JSON 类型错误不静默转默认。写入唯一同目录临时文件，`write_all + sync_all` 后用 Windows 原子 replace（`MoveFileExW` 的 `MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH`）；失败清理临时文件并保留旧文件。不引入 DPAPI/Keychain。

- [ ] **Step 4: 定义 TS/native 共享数据形状**

`native.ts` 定义：

```ts
type DesktopStatus = "ready" | "resourceError" | "configError" | "engineError";
type CandidateOrientation = "horizontal" | "vertical";
type DesktopKey = { key: string; text: string; shift: boolean; ctrl: boolean; alt: boolean };
type CandidateItem = { text: string; keySpan: number; kind: number; source: number; flags: number };
type PreeditItem = { text: string; kind: number };
type DesktopSnapshot = {
  status: DesktopStatus; preedit: PreeditItem[]; displayPinyin: string;
  rawInput: string; candidates: CandidateItem[]; windowStart: number;
  highlight: number; hasMore: boolean; commit: string; error: string;
};
type DesktopSettings = {
  inputScheme: string; jianpinEnabled: boolean; fuzzyMask: number;
  pageSize: number; learningPaused: boolean; candidateOrientation: CandidateOrientation;
  candidateHorizontalWidth: number; showPinyinInCandidates: boolean;
};
type SettingsResult = { settings: DesktopSettings; snapshot: DesktopSnapshot; persistenceError: string };
type DesktopInfo = {
  dictionaryPath: string; entryCount: number; keyCount: number;
  hasLanguageModel: boolean; hasLearner: boolean; scheme: string; schemeCode: number;
};
```

Rust 用对应 `JsObject`/`PropEnum`；fuzzy mask 只在 Rust/core 位序转换，TS 不重排 bitmask。

- [ ] **Step 5: 建最小 mixed shell 并验证类型**

`App.tsx` 暂时只显示“灵犀 Windows L1”和 native contract 版本，不放无效果按钮。两个 Cargo 项目都保持 standalone workspace，避免 Windows/NSH 依赖进入 core workspace。

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --test config
nsh check nsh/desktop
nsh test nsh/desktop
```

Expected: 配置测试全绿；空 shell 类型/headless 通过。

- [ ] **Step 6: Commit**

```powershell
git add nsh/desktop platform-only/windows
git commit -m "feat(windows): add desktop shell and configuration store"
```

## Task 3: 接入唯一词库来源和开发/打包资源解析

**Files:**
- Create: `nsh/desktop/scripts/stage-resources.ps1`, `nsh/desktop/resources/README.md`, `nsh/desktop/resources/.gitignore`
- Create: `platform-only/windows/src/resources.rs`, `platform-only/windows/tests/resources.rs`
- Modify: `platform-only/windows/src/lib.rs`

- [ ] **Step 1: 写资源失败测试**

`ResourcePaths::resolve` 接受注入的开发 root/打包 root，返回 base/domain 绝对路径和 manifest 校验结果。测试缺失、空文件、SHA 不匹配、有效 base/domain、中文路径和带空格路径。不得把 URL 字符串当文件路径。

```rust
pub struct ResourcePaths { pub base: PathBuf, pub domain: PathBuf }
impl ResourcePaths {
    pub fn resolve_development(repository_root: &Path) -> Result<Self, ResourceError>;
    pub fn resolve_packaged(resource_root: &Path) -> Result<Self, ResourceError>;
    pub fn validate(&self, manifest: &ResourceManifest) -> Result<(), ResourceError>;
}
```

- [ ] **Step 2: 红灯后实现 staging 和 resolver**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --test resources
# Expected: fail before implementation
```

`stage-resources.ps1` 只从 `core/data/out/base.lx`、`domain.lx` 复制到 `nsh/desktop/resources/dictionaries/`，生成含文件名、字节数、SHA-256 的 `manifest.json`。生成文件不提交。resolver 按 Task 1 证实的开发/package 机制定位真实文件并校验；不下载、不生成另一词库。

- [ ] **Step 3: 验证真实资源**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/stage-resources.ps1
cargo test --manifest-path platform-only/windows/Cargo.toml --test resources
```

Expected: staging 的两个 SHA 与 `core/data/out` 源文件一致；全部资源测试通过。

- [ ] **Step 4: Commit**

```powershell
git add nsh/desktop/scripts nsh/desktop/resources/README.md nsh/desktop/resources/.gitignore platform-only/windows
git commit -m "feat(windows): stage and validate shared dictionaries"
```

## Task 4: 实现真实 FFI host 和完整 L1 输入闭环

**Files:**
- Create: `platform-only/windows/src/ffi_host.rs`, `platform-only/windows/src/host.rs`, `platform-only/windows/tests/host_l1.rs`
- Modify: `platform-only/windows/src/types.rs`, `platform-only/windows/src/lib.rs`, `nsh/desktop/src/lib.rs`

- [ ] **Step 1: 写真实 FFI 集成测试**

每个测试用临时学习目录和真实 base/domain；测试结束/掉出作用域销毁 host。至少覆盖：

1. 创建后 ready，`nihao` 有真实候选，数字/空格选择提交所选文本。
2. 字母、Backspace、Esc、Enter；Enter commit 等于 raw input，双拼下不等于 decoded/display pinyin。
3. `-`/`=`、`[`/`]`、move selection、绝对 index 点击选择共用 host 方法。
4. snapshot 返回后再次 process，旧 snapshot 文本仍不变，证明深拷贝。
5. 非 OK/非法事件保留上一有效 frame，并返回 `engineError`。
6. commit 只能 `consumeCommit()` 一次；persist 和 Drop 不重复 commit。
7. 暂停学习不删旧文件；显式 persist 与 Drop 都能保存已发生的学习，异常路径只可能丢失尚未到防抖截止时间的学习数据。

- [ ] **Step 2: 红灯后实现唯一 unsafe 适配层**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1
# Expected: fail before host implementation
```

`ffi_host.rs` 独占 `unsafe`。使用 `LX_HOST_CONFIG_VERSION=5`、当前候选 ABI v2、`max_candidates=64`、英文/emoji 关闭；调用 `lx_host_create_with_domain`。事件使用公开 `LxEvent` 和常量，宿主注入单调 `now_ms`，reserved/flags 为 0。

公开 facade：

```rust
impl WindowsHost {
    pub fn create(config: DesktopConfig, paths: HostPaths) -> Self;
    pub fn process_key(&mut self, key: DesktopKey) -> DesktopSnapshot;
    pub fn select(&mut self, absolute_index: u32) -> DesktopSnapshot;
    pub fn move_selection(&mut self, delta: i16) -> DesktopSnapshot;
    pub fn move_page(&mut self, delta: i16) -> DesktopSnapshot;
    pub fn consume_commit(&mut self) -> String;
    pub fn persist(&mut self) -> Result<(), HostError>;
    pub fn snapshot(&mut self) -> DesktopSnapshot;
}
```

每次返回前复制 frame 的 preedit/candidate/commit/error，再立即复制 `lx_host_display_pinyin`。raw input 取 Raw preedit，display pinyin 不替代它。非 OK 不发布错误 frame。所有调用留在同一串行 native 上下文，不创建按键线程或 IPC。

- [ ] **Step 3: 注册 NSH native class**

`nsh/desktop/src/lib.rs` 只注册 Windows host；构造时注入 user config/resources/learning paths，测试注入临时 paths。不要让 TSX 传本机绝对路径或 FFI 整数。

- [ ] **Step 4: 跑集成与 NSH 检查**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml --test host_l1
nsh check nsh/desktop
nsh test nsh/desktop
```

Expected: 真实 L1 测试全绿；无跨调用借用指针；typed class 往返通过。

- [ ] **Step 5: Commit**

```powershell
git add platform-only/windows nsh/desktop/src nsh/desktop/native.ts
git commit -m "feat(windows): connect l1 workbench host to rust ffi"
```

## Task 5: 实现设置应用、持久化和真实信息查询

**Files:**
- Modify: `platform-only/windows/src/host.rs`, `platform-only/windows/src/ffi_host.rs`, `platform-only/windows/src/types.rs`, `platform-only/windows/tests/host_l1.rs`, `platform-only/windows/tests/config.rs`
- Modify: `nsh/desktop/native.ts`, `nsh/desktop/src/lib.rs`

- [ ] **Step 1: 先写设置测试**

覆盖 scheme/jianpin/page size/11 条 fuzzy/learning；UI-only 方向、宽度、拼音辅助行不调用 core；设置成功后保存；设置失败保留旧配置；保存失败返回 `persistenceError="已生效但未保存"` 且 host/UI 保留实际新值；`info()` 与 `lx_host_settings` 实际值一致；scheme info 与 dictionary info 为真实数据。

- [ ] **Step 2: 红灯后实现事务式 apply**

```rust
impl WindowsHost {
    pub fn apply_settings(&mut self, next: DesktopSettings) -> SettingsResult;
    pub fn settings(&mut self) -> DesktopSettings;
    pub fn info(&mut self) -> Result<DesktopInfo, HostError>;
    pub fn reload_config(&mut self) -> SettingsResult;
}
```

按差异调用 `lx_host_set_scheme`、`lx_host_set_jianpin`、`lx_host_set_page_size`、`lx_host_set_fuzzy_mask`、`lx_host_set_learning_enabled`；max candidates 固定 64。除 learning 外，每个成功 setter 后必须立即 `lx_host_current_frame` 并深拷贝，中间不能插入其他 FFI 调用。learning 不推进 generation。

所有 core 设置成功后合并并原子保存 config。若保存失败，用 host 私有的 `learning_write_disabled` 守卫跳过 `lx_host_persist`/自动维护写盘（不假装通过 `set_learning_enabled(false)` 删除或暂停学习语义），保留运行状态并明确返回未保存错误；重启重新读取磁盘和 host 实际状态。

- [ ] **Step 3: 验证设置与信息**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml
nsh check nsh/desktop
nsh test nsh/desktop
```

Expected: 所有 Rust 测试通过；重启等价的新 host 能读回已保存设置；未保存错误不被伪装成成功。

- [ ] **Step 4: Commit**

```powershell
git add platform-only/windows nsh/desktop/native.ts nsh/desktop/src/lib.rs
git commit -m "feat(windows): apply and persist desktop input settings"
```

## Task 6: 实现 macOS 语义主题和纯候选布局

**Files:**
- Create: `nsh/desktop/theme.ts`, `nsh/desktop/theme.test.ts`
- Create: `nsh/desktop/candidate/candidate-layout.ts`, `nsh/desktop/candidate/candidate-layout.test.ts`

- [ ] **Step 1: 写布局/token 失败测试**

用纯输入测试：1/5/8/9 项；横排默认 398、280/800 边界；收起一行、展开最多五行、每行最多九项；竖排；长候选省略空间；空候选；浅深色 token 完整且不硬编码黑底。测试不断言 DirectWrite 与 AppKit 像素相同。

- [ ] **Step 2: 红灯后实现**

```powershell
nsh test nsh/desktop
# Expected: layout/theme tests fail before implementation
```

token 包括 `panelBackground/panelBorder/divider/candidateText/candidateSecondaryText/selectionBackground/selectionText/pageControlText/errorText`。浅色 panel `#F0F0F0`、divider `#E4E4E4`；候选 16、编号 8.5、row 28、pill 24、radius 14；insets top/bottom .5、left 6.5、right 8。

布局函数接收 measured widths、orientation、expanded、panel width，返回每行 item index 和可用文本宽度；不排序、不切片、不修改 highlight。长文本保留编号和选中态所需空间。

- [ ] **Step 3: 验证并提交**

```powershell
nsh check nsh/desktop
nsh test nsh/desktop
git add nsh/desktop/theme.ts nsh/desktop/theme.test.ts nsh/desktop/candidate
git commit -m "feat(desktop): add candidate theme and layout"
```

## Task 7: 接真实 CandidateView 和输入工作台

**Files:**
- Create: `nsh/desktop/candidate/CandidateView.tsx`, `nsh/desktop/workbench/Workbench.tsx`, `nsh/desktop/workbench/Workbench.test.tsx`
- Modify: `nsh/desktop/App.tsx`

- [ ] **Step 1: 先写 UI 行为测试**

通过 typed native contract fake 注入预录 snapshot（不实现引擎算法），验证：raw/preedit/display pinyin 展示；候选高亮；数字/空格/翻页/点击调用同一 native 方法；commit 只追加一次；清空输出只清 UI 已提交文本；Backspace/Esc 不改输出；无候选不显示假项；resourceError 禁输入；设置入口可开。

- [ ] **Step 2: 红灯后实现 CandidateView/Workbench**

Workbench 使用 Task 1 验证的 raw-key capture，不用普通 TextInput。焦点区域明确显示“点击此处输入”；失焦清空按键状态但不自动提交。Ctrl/Alt 快捷键不送入 Lingxi；Shift/Caps 按真机边界显示/记录，不宣称完整键盘代理。

Enter 使用 host 返回的 raw-input commit；选择使用 host commit。UI 收到 snapshot 后消费一次 commit 再渲染后续状态，避免 React 重渲染重复上屏。每次非空 commit 在 TSX 清除上一个 timer 并安排 2 秒后调用同一个串行 native `persist()`；正常退出再同步 persist，core 内部不新增 timer。翻页按钮和 `-`/`=`、`[`/`]` 调相同 `move_page`。

CandidateView 的拼音辅助行由 `showPinyinInCandidates` 控制：优先 displayPinyin，空时回退 Pending/Raw preedit；它不是逐候选拼音。

- [ ] **Step 3: 跑真实工作台并做窄/宽窗口检查**

```powershell
nsh check nsh/desktop
nsh test nsh/desktop
nsh run nsh/desktop
```

Expected: 真实输入 `nihao` 出候选并可上屏；横/竖排和 280/398/800 宽度无裁字、重叠、空白死区；无系统 IME 双重消费。

- [ ] **Step 4: Commit**

```powershell
git add nsh/desktop/App.tsx nsh/desktop/candidate nsh/desktop/workbench
git commit -m "feat(desktop): add live l1 input workbench"
```

## Task 8: 完成设置页和资源/配置错误状态

**Files:**
- Create: `nsh/desktop/preferences/Preferences.tsx`, `nsh/desktop/preferences/Preferences.test.tsx`
- Modify: `nsh/desktop/App.tsx`, `nsh/desktop/workbench/Workbench.tsx`

- [ ] **Step 1: 写设置 UI 失败测试**

验证 scheme、简拼、11 fuzzy（声母/韵母分组）、page size 5/6/7/8、暂停学习、方向、宽度、拼音辅助行；词库和方案只读信息；错误状态；保存失败提示；没有 AI、TSF、语音等占位开关。

- [ ] **Step 2: 红灯后实现设置页**

设置变更调用一次 `applySettings`，UI 只采用返回的实际 settings/snapshot，不在本地假定成功。方向/宽度/辅助行由返回配置立即重排；保存失败显示“已生效但未保存”。外部配置变化经显式“重新读取配置”调用 `reloadConfig`，坏配置保留最后有效运行状态。

资源缺失/为空/SHA 错误时：输入区禁用、显示中文诊断，设置页仍可打开并显示真实路径/校验错误。engineError 保留上一有效候选并显示错误，不渲染错误 frame。

- [ ] **Step 3: 验证完整 UI**

```powershell
nsh check nsh/desktop
nsh test nsh/desktop
nsh run nsh/desktop
```

Expected: 全部 headless/Rust 测试通过；真实设置重启保持；缺词库和坏 JSON 不崩溃、不覆盖原文件。

- [ ] **Step 4: Commit**

```powershell
git add nsh/desktop
git commit -m "feat(desktop): add functional input preferences"
```

## Task 9: 一键构建、Windows 真机验收和交付文档

**Files:**
- Create: `nsh/desktop/scripts/build-windows.ps1`
- Modify: `platform-only/windows/README.md`, `nsh/desktop/resources/README.md`

- [ ] **Step 1: 写可重复构建入口**

脚本严格模式，依次 stage resources、`cargo test --manifest-path platform-only/windows/Cargo.toml`、`nsh check`、`nsh test`、`nsh package --platform windows`。任一步失败即停止并保留真实错误；不自动提交生成词库。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File nsh/desktop/scripts/build-windows.ps1
```

Expected: 从仓库干净检出可重复完成；输出明确 package 路径。

- [ ] **Step 2: 执行 Windows 真机验收清单**

在文档逐项记录实测值/未测项，不预先写“通过”：

- `nihao`、数字/空格、翻页、Backspace/Esc、Enter raw input、双拼切换。
- 11 fuzzy、5...8、学习暂停、横/竖排、280...800、拼音辅助行、重启保持。
- Shift/Caps、Ctrl/Alt、焦点丢失、非 ASCII/系统 IME 冲突。
- 浅/深色、窗口 resize、长候选、缺词库、坏配置。
- package 在干净用户目录启动，资源路径有效，无开发机绝对路径依赖。

- [ ] **Step 3: 测量并只报告真实性能**

对按键 native 处理与首候选可见分别采样，报告样本数和 P50/P95/P99；目标分别为按键 P95 ≤ 5 ms、首候选 P95 ≤ 20 ms。记录硬件、构建模式、是否包含渲染。未达到就如实记录，不修改统计口径。

- [ ] **Step 4: 最终验证与范围审计**

```powershell
cargo test --manifest-path platform-only/windows/Cargo.toml
nsh check nsh/desktop
nsh test nsh/desktop
git status --short
git diff --check main...
```

Expected: 测试全绿、无空白错误、无生成词库/临时 spike/无关文件进入提交。明确未实现 TSF、Linux fcitx5、Android、AI、系统全局输入；独立 builder 设计审查此前未完成，不能写成已审查。

- [ ] **Step 5: Commit**

```powershell
git add nsh/desktop/scripts/build-windows.ps1 nsh/desktop/resources/README.md platform-only/windows/README.md
git commit -m "docs(windows): document reproducible nsh validation"
```

---

## Self-Review

### Spec coverage

- L1 输入/候选/上屏：Tasks 1、4、7、9。
- 共享 NSH TSX + Windows FFI 薄宿主：Tasks 1、2、4。
- macOS 候选语义、浅深色、横竖布局：Tasks 6、7、9。
- 设置、未知字段 config、原子保存、真实信息：Tasks 2、5、8。
- 唯一 base/domain 资源与打包：Tasks 1、3、9。
- 错误、commit 一次性、串行生命周期、学习持久化：Tasks 4、5、7、8。
- 自动化、真机、性能、干净构建：各任务红灯/绿灯及 Task 9。
- 明确不交付 TSF/AI/Linux/Android，无占位 UI：Global Constraints、Tasks 8、9。

### Type consistency

- TS 与 Rust 只传 `DesktopKey/DesktopSnapshot/DesktopSettings/SettingsResult/DesktopInfo`；候选字段来自 ABI v2，拼音来自 `lx_host_display_pinyin`。
- `fuzzyMask` 数值由 Rust 从 11 个配置键计算，TS 只展示/提交 mask，不自行定义位序。
- `pageSize` UI 5...8；core 接受更宽范围但首版配置钳制；候选上限固定 64；slice 不由 UI 处理。
- 非 OK 保留上一有效 frame；commit 是 snapshot 一次性结果，不是持久状态。
- config 先应用后保存，保存失败不伪装回滚；学习写盘在保存失败后禁用。

### Placeholder and proportion scan

无 TBD/TODO/“稍后实现”步骤。Task 1 的未知项是必须执行的设计闸门，不是可跳过的占位实现。完整 spec 约 270 行，本计划更详细但不引入 spec 外产品功能；若 raw-key、FFI 或资源路径失败，停止并回到设计，而非在实施中替换架构。
