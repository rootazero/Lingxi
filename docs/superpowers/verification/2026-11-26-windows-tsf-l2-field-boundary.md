# Windows TSF L2：字段授权验收尚未通过

系统 L2 未启用。当前 TIP 只支持既有的暂态离线 L1；没有把普通文本框、`IS_DEFAULT` 或 Workbench 的自有预览授权当成跨应用 AI 许可。

- [现有字段实机记录](../plans/2026-11-22-windows-tsf-validation.md)在 Edge 158.0.4370.33 对普通单行框和未标注的合成验证码、支付框分别采样 10 次，无法用 TSF 状态、编辑锁或 `IS_DEFAULT` 区分。这只支持既有 L1 决策，不支持 AI 正向资格。
- `platform-only/windows/tsf/src/target.rs` 的 `can_edit` 与 `input_scopes` 只验证既有编辑条件及输入范围。当前仓库没有可验证的合作宿主范围声明、安装/实际运行映像身份绑定或跨进程撤权证据。没有正例不等于技术不可行；这里只记录未能证明。
- `cargo test --locked --manifest-path platform-only/windows/tsf/Cargo.toml`：35 项单元测试及 1 项原生 COM 生命周期测试通过。结果仅验证现有 L1 和 Secure Mode，不含 L2 授权正例。
- 不发放生产许可。合作方须在当前编辑会话提供与控件范围、context/view/HWND、运行映像和代次绑定的声明；要在真实第二进程验证合法字段与复制声明、换字段、过时代次、宿主撤权等反例。测试身份不能进入产品信任列表。该工作与 [`.lx` 模型前置检查](2026-11-25-windows-tsf-lx-quality.md) 是两个独立的前置门槛。
