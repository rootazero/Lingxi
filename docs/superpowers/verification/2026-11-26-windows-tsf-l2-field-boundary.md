# Windows TSF L2：字段授权验收尚未通过

系统 L2 未启用。当前 TIP 只支持既有的暂态离线 L1；没有把普通文本框、`IS_DEFAULT` 或 Workbench 的自有预览授权当成跨应用 AI 许可。

- [现有字段实机记录](../plans/2026-11-22-windows-tsf-validation.md)在 Edge 158.0.4370.33 对普通单行框和未标注的合成验证码、支付框分别采样 10 次，无法用 TSF 状态、编辑锁或 `IS_DEFAULT` 区分。这只支持既有 L1 决策，不支持 AI 正向资格。
- `platform-only/windows/tsf/src/target.rs` 的 `can_edit` 与 `input_scopes` 只验证既有编辑条件及输入范围。没有可验证的生产合作宿主、实际运行映像身份绑定或跨进程撤权证据。下面的原生实验只验证 TSF 属性行为，不提供授权正例。
- `cargo test --locked --manifest-path platform-only/windows/tsf/Cargo.toml`：35 项单元测试及 1 项原生 COM 生命周期测试通过。结果仅验证现有 L1 和 Secure Mode，不含 L2 授权正例。
- 不发放生产许可。合作方须在当前编辑会话提供与控件范围、context/view/HWND、运行映像和代次绑定的声明；要在真实第二进程验证合法字段与复制声明、换字段、过时代次、宿主撤权等反例。测试身份不能进入产品信任列表。[`.lx` 质量记录](2026-11-25-windows-tsf-lx-quality.md)仅适用于原离线模型方案，不是 [DeepSeek 云端 L2](../specs/2026-11-26-windows-tsf-deepseek-l2.md)的前提。

## 原生属性探针

在 Windows 11 x64（构建 28000）从 x64 Developer PowerShell 运行 `platform-only/windows/tsf/tests/fixtures/run-l2-field-property.ps1`。脚本用 `/W4 /WX` 编译并启动独立 EXE；EXE 使用 `ActivateEx(TF_TMAE_NOACTIVATETIP)` 和自有 `ITextStoreACP`，不激活产品 TIP，不写配置或注册项。探针用固定合成缓冲区，比较读取属性前后的 `GetText` 调用计数。

- 内置 `GUID_PROP_ATTRIBUTE` 可通过 `GetProperty` 取得；同一真实同步 edit session 请求未注册的自定义文本属性返回 `E_FAIL (0x80004005)`。试过注册进程内 GUID atom，结果不变；没有尝试持久的 TSF 类别注册，不能据此断言所有自定义文本属性都不可用。
- `GetAppProperty` 能透过 `ITextStoreACP` 读取应用提供的自定义属性。标注区域为 `[0,3)`：`[0,3)` 与折叠的 `[2,2)` 返回代次 `101`，分离的 `[4,7)` 不返回，但 **`[1,6)` 跨界时仍返回 `101`**。宿主记录的回调只收到起始 ACP。
- 同一 edit session 另读 `GUID_PROP_INPUTSCOPE`，通过其 `ITfInputScope` 对象回读：`[0,3)` 和跨界的 `[1,6)` 都只返回 `IS_DEFAULT`，而 `[4,7)` 返回 `IS_PASSWORD`。两项属性的读取均未触发 `GetText`。即使同时查询两项，范围起点的属性也不能证明尾端非敏感；`IS_DEFAULT` 本身仍未达到 L2 准入条件。
- 旧 edit cookie 返回 `TF_E_NOLOCK (0x80040201)`，结果为空；清掉宿主声明后，同一属性对象在新的同步 edit session 读取为空。另一个 document/context 可独立发布完全相同的 GUID 和代次，证明属性本身不绑定控件或宿主身份。
- 不使用 `GetAppProperty` 的成功返回作为准入。若继续用这条传输路径，宿主声明仍须明确覆盖范围及代次，覆盖范围不得跨入任何敏感或未知区间；TIP 须与实际自有组合范围的两个端点比较，并在真实合作进程中验证映像、换焦点和撤权。探针只验证单进程原生 TSF 行为，未加载 TIP，未验证跨进程撤权，也未开放生产准入。

星标补充候选布局接入后，TSF 38 个单元测试及 1 个原生 Secure Mode COM 测试通过。其中原生弹窗测试用测试候选验证星标、L1 编号和过期点击；产品调用仍传空候选，没有发送 DeepSeek 请求，也没有系统 L2 选词路径。
