# Windows NSH spike

实施前使用 NSH 0.5.0 mixed 临时应用验证设计前提；探针代码位于系统临时目录，不作为产品实现提交。

## 已验证

- `nsh/keymap` 能取得 `q`、`7`、`shift+enter`、`enter` 原始按键；不依赖 TextInput 过滤后的文本。
- TSX 与 Rust typed native class/module 可双向传递嵌套 `JsObject`。
- `core/crates/ffi` 可在 Windows 创建 host，处理 `nihao` 并返回真实候选；未引入平台专用 engine。
- `nsh package --target windows` 成功。目录包的 `nsh/assets/resources/base.lx` 和 `domain.lx` 可由 exe 相对路径定位，SHA256 与源文件一致，打包进程可创建 FFI host 并得到真实候选。
- 实际打包路径：
  `.nsh/out/lingxi-nsh-windows-spike/lingxi-nsh-windows-spike.exe`。
- base SHA256：`0042bfc8e7b6ece502117bfd6174d74d72f8164a659ac5e49f35b9fd9c1d3e83`。
- domain SHA256：`ef165fa013bb1560121ffa74e5cee6726574b36bb867a238b27f0cff095445b8`。

## 约束与未验证项

- 资源定位使用 exe 同级的 `nsh/assets` 布局；开发运行与打包运行必须分别测试，统一转换为绝对路径，不能依赖当前工作目录。
- Input 的 focus/blur 可用；不要依赖普通 View 的 focus 回调。Window 失焦事件已观察，重新获焦在目录包运行中也有记录，但完整焦点策略仍需集成测试。
- 本次验证目录包，不代表安装器、ZIP 解压后运行、带空格或受限权限路径均已验证。
- 原始按键仍须在完整 Workbench 中逐项验证 Tab、Backspace、Esc、标点及修饰键。

详细证据保存在本地 SDD `task-1a-report.md` 与 `task-1b-report.md`；它们不是运行时依赖。
