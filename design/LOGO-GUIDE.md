# 灵犀输入法 Logo 使用指南

> 当前版本 v3.1（2026-12-12）使用「Lx」连字和暮光背景。
> 犀牛版全部源文件与生成资源备份在 `design/archive/2026-12-09-rhino-logo/`（含 `SHA256SUMS`），Git 标签 `logo-rhino-final` 指向替换前的提交。

## 设计说明

### 核心图形

「Lx」取自 Ling 和 xi 的首字母。字形参考微软 [Cascadia Mono v2407.24](https://github.com/microsoft/cascadia-code/releases/tag/v2407.24) 的粗体比例与 Italic 斜体小写 x，使用独立绘制的矢量轮廓。图标无需安装或打包该字体。

- 大写 L 的笔锋向左上翘，从细到粗沿弧线落入竖画，转角收圆。
- L 的底横沿弧线接入小写 x。x 高约为 L 的 60%，采用 Cascadia Mono Italic 的双钩结构。左上和右下沿弧线回钩，交叉处与整块字面同色。
- 字面从亮白过渡到暖白。下沿的杏色侧边约厚 11 单位。透明轮廓叠成柔和投影，使 macOS 的 ImageIO 在忽略模糊滤镜时也能呈现层次。

### 暮光背景和配色

沿用 B「暮光」。底色由暗角与主体色在 OKLab 中按 82∶18 混合。六层径向光晕均以 12 个色标模拟高斯衰减，最外缘透明。

| 图层 | 中心 x、y 和半径（相对画布边长） | 颜色与作用 |
|---|---|---|
| 暗角 | 0, 0, 0.80 | 深梅色 `#251336` 衬托 L 的起笔，也用于投影和 iOS 底色 |
| 主体光 | 0.68, 0.80, 0.98 | 梅红 `#AC2861` 混入少量杏橙，照亮连笔处 |
| 亮核 | 0.88, 1.03, 0.59 | 杏橙 `#FF784C` 从右下向内过渡 |
| 高光 | 0.94, 1.02, 0.36 | 淡金色 `#FFD595` 集中在 x 的右下方 |
| 边光 | 1.03, 0.03, 0.72 | 右上角反射暖光 |
| 顶光 | 0.30, −0.16, 0.64 | 上沿保留微弱白光 |

生成器保留 A「灵犀青」、C「松烟」、D「晨曦」三套候选，正式资源使用 B。

横版组合的字标使用带梅紫色相的中性色：浅色背景字 `#1C1426` / `#6B5D78`，深色背景 `#120C1C`、字 `#F7F3FA` / `#BBAFC8`。

### 菜单栏模板图

- 满幅圆角方块采用 24 单位画布，圆角半径 3.75。通过 `fill-rule="evenodd"` 镂空 Lx。
- 单独绘制的小尺寸轮廓去掉阴影和侧边，放大 x 上下的开口。16px 下 L 的竖笔与底横均为 2px。
- 单色 `currentColor`，导出时固定为黑色 + 透明背景，由 `TISIconIsTemplate` 让系统按菜单栏外观着色。

---

## 设计原则落实

| 原则 | 在本标志中的做法 |
|---|---|
| 识别 | 菜单栏的圆角徽章保留 L 短挑与 x 交叉，即使系统切换深浅外观也能辨认。 |
| 图底关系 | 1024px 的 B 版以字面底色 `#FFE9D9` 对照轮廓外 12–26px 环带，避开侧边。最低对比度 3.62∶1，第 5 百分位 4.69∶1，中位 7.67∶1。灰度预览见 `designs/lingxi-l-logo/compare.png` 第二列。 |
| 视觉重量 | L 竖笔在左，交叉笔画和暖光在右。字形高度约为方形标志边长的 55%。 |
| 导引定律 | 标志不改变菜单路径；菜单栏徽章宽度与系统徽章相同，输入源菜单的位置和移动通道保持不变。 |
| 光学对齐 | 横版组合里英文 LINGXI 比「灵犀」右移 6，抵消「灵」起笔左侧的留白，使两行视觉左缘对齐。 |
| 光学居中 | 字形面积质心与外接框中心的中点位于画布中心上方 12/1024 处，给侧边与投影留出空间。 |
| 基线对齐 | L 底横和 x 左下端共用基线，右下端弧形收笔略低 14 单位。 |
| 等宽数字 | 标志不含数字；标志旁出现版本号等数字时使用 `font-variant-numeric: tabular-nums`。 |
| 字偶间距 | L 与 x 连笔，字间距由连笔轮廓决定。LINGXI 全大写，加约 0.16em 字距抵消大写默认偏紧。 |
| 动态字号 | 横版组合的文字随系统字号放大时，标志按文字帽高同比缩放；32px 以下改用方形标志，不用横版组合。 |
| 情境性能力受限 | 强光反射、小屏、灰度显示、低视力：字形对比 ≥3:1、去色可辨、菜单栏模板图随系统明暗自动反色，16px 下保持交叉笔画清晰。 |

---

## 文件说明

全部正式 SVG 由 `designs/lingxi-l-logo/gen.py --final B` 生成，**请改生成器，不要手改 SVG**。

| 文件 | 尺寸 | 用途 |
|---|---|---|
| `logo-app-icon.svg` | 1024 画布，824 主体 + 下投影 | macOS App 图标源（macOS 图标网格；生成 `AppIcon.icns`） |
| `logo-menubar.svg` | 24×24 viewBox → 16pt | macOS 菜单栏 / 光标旁输入源指示的单色模板图源（生成 `MenuBarIcon.tiff`） |
| `logo.svg` | 512×512 | 方形彩色标志，网站、文档、浅色背景 |
| `logo-dark.svg` | 512×512 | 同上，外加 18% 白色细描边，防止深梅紫色角融进深色背景 |
| `logo-lockup.svg` | 960×512 | 横版组合：标志 + 「灵犀」+ LINGXI（浅色背景） |
| `logo-lockup-dark.svg` | 960×512 | 横版组合（深色背景 `#120C1C`） |
| `icons/ios-app-icon.svg` | 1024 满幅方形 | iOS App 图标源（圆角由系统遮罩） |
| `icons/desktop-app-icon.svg` | 1024 画布，944 近满幅圆角方块 | Windows / Linux 桌面图标源 |
| `icons/android-background.svg` | 108dp 画布满幅光晕 | Android 自适应图标背景层 |
| `icons/android-foreground.svg` | 108dp 画布，透明底 | Android 自适应图标前景层（字形 + 阴影） |
| `icons/android-monochrome.xml` | VectorDrawable 108dp | Android 13 主题图标单色层 |
| `icons/android-ime-subtype.xml` | VectorDrawable 24dp | Android 输入法子类型图标（同 macOS 菜单栏模板图形状，随主题着色） |
| `icons/linux-symbolic.svg` | 16 | Linux 符号图标（托盘 / 输入法状态，GTK 重新着色） |

生成器还输出：`designs/lingxi-l-logo/out/`（四套候选的 SVG 与 16/32/128/1024 PNG、菜单栏 16/32/64 PNG，不入库）和 `designs/lingxi-l-logo/compare.png`（候选对比页）。运行时会打印每套配色的字形边缘对比度。

---

## 导出规格

各平台外形规格（`gen.py` 的 `SHAPES`）：macOS 遵循 Big Sur 起的图标网格（1024 画布中 824 主体、圆角 185、下投影），与 Dock 中其他 App 等大；iOS 交满幅方形，圆角由系统处理；Windows / Linux 用 944 近满幅圆角方块，16px 任务栏与托盘里仍够大；Android 自适应图标拆成前景 / 背景 / 单色三层，字形在可见 72dp 内与其他平台同大，外接框落在 66dp 安全圆内。

完整更新流程（仓库根运行；导出依赖 macOS 的 `sips`）：

```sh
(cd designs/lingxi-l-logo && python3 gen.py --final B)  # 1. 生成 design/ 与 design/icons/ 全部源图
/bin/bash apple/macos/Scripts/make-app-icon.sh          # 2. macOS：AppIcon.icns + MenuBarIcon.tiff
python3 design/export-icons.py                          # 3. iOS / Windows / Linux / Android 位图与资源
/bin/bash apple/macos/Scripts/make-app-icon.sh --check  # 4. 核对一致（不写文件）
python3 design/export-icons.py --check
```

| 平台 | 图标位 | 入库资源 | 接线 |
|---|---|---|---|
| macOS | App / Dock / Finder / 启动台、DMG 卷图标 | `apple/macos/Sources/MacInputMethodApp/Resources/AppIcon.icns`（16–1024 共 10 个表示） | Info.plist `CFBundleIconFile`；`make-installer-dmg.sh` 复制为 `.VolumeIcon.icns` |
| macOS | 菜单栏输入源、光标旁输入源指示、输入法列表 | `MenuBarIcon.tiff`（16@72dpi + 32@144dpi，黑色字形透明底） | `tsInputMethodIconFileKey` / `tsInputModeMenuIconFileKey` + `TISIconIsTemplate`，系统按外观着色 |
| iOS | 主屏 App 图标（键盘扩展沿用宿主 App 图标） | `apple/ios/LingxiApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png`（1024 无 alpha，垫底色 `#251336`） | 资源目录 universal 单图，系统生成各尺寸 |
| Windows | `lingxi.exe` 图标、开始菜单 / 桌面快捷方式、任务栏、安装器与「应用和功能」卸载项、TSF 输入法语言栏 / 任务栏输入指示器 | `nsh/desktop/icon.png`（1024） | `nsh/desktop/nsh.json` `"icon"`：`nsh package` 内嵌进 exe 并写入 Inno Setup `SetupIconFile` / `UninstallDisplayIcon`；TSF 注册表 `IconFile` 指向 `lingxi.exe`（图标序号 0） |
| Linux | 启动器 `.desktop`、AppStream | 同 `nsh/desktop/icon.png` | `nsh package --target linux` 据 `"icon"` 生成 hicolor 图标 |
| Linux | 输入法框架（fcitx5 / IBus）状态图标、托盘 | `design/icons/linux/hicolor/`（16/22/24/32/48/64/128/256/512 PNG + `scalable/apps/lingxi.svg` + `symbolic/apps/lingxi-symbolic.svg`） | Linux 宿主尚未落地；届时原样安装到 `$XDG_DATA_DIRS/icons/hicolor` 并刷新图标缓存，图标名 `lingxi` |
| Android | 启动器图标（含圆形 / 主题图标） | `platform-only/android/app/src/main/res/mipmap-*/ic_launcher_{foreground,background}.png`（108dp：108/162/216/324/432 px）、`mipmap-anydpi-v26/ic_launcher{,_round}.xml`、`drawable/ic_launcher_monochrome.xml` | `AndroidManifest.xml` `android:icon` / `android:roundIcon` |
| Android | 输入法切换器 / 系统设置中的输入法子类型 | `res/drawable/ic_ime_lingxi.xml` | `res/xml/input_method.xml` `<subtype android:icon>` |
| Android | Google Play 商店图标 | `platform-only/android/app/src/main/ic_launcher-playstore.png`（512） | 上架时上传 |

注意事项：
- **修改 logo 必须重新生成资源**：`build-input-method.sh` 只把已入库的 `AppIcon.icns` / `MenuBarIcon.tiff` 原样拷入 `.app`，并校验其存在、表示尺寸（tiff 为 16/32）、透明背景，并把 hash 记入 bundle manifest。只改 SVG 不会生效；改完运行两个导出脚本，再用 `--check` 确认一致，然后将源图与生成物一起提交。
- **安装后菜单栏或 Dock 仍显示旧图标**：macOS 会缓存输入源图标与 App 图标。重新安装后若未刷新，在「系统设置 → 键盘 → 输入法」中移除灵犀后重新添加，或注销后重新登录。Windows 若资源管理器仍显示旧图标，运行 `ie4uinit.exe -show` 刷新图标缓存。

---

## 使用规范

### 推荐做法 ✓
- 优先使用方形标志（`logo.svg` / `logo-dark.svg`）；需要品牌名时用横版组合。
- 深色背景用 `logo-dark.svg`（带细描边）或 `logo-lockup-dark.svg`。
- 菜单栏、托盘等单色场景只用 `logo-menubar.svg` 模板图，跟随系统主题。
- 标志四周保留至少标志宽度 10% 的安全空间。
- 32px 以下只用方形标志；16pt 菜单栏只用模板图。

### 禁止操作 ✗
- 保持 Lx 的原始比例、连笔与交叉关系。
- 不要把背景改回线性渐变或纯色，也不要在光晕上叠加纹理、星芒、描边等装饰。
- 不要把白色字形改成其他颜色或加外发光；投影已内置。
- 不要把菜单栏模板图用于大尺寸展示，也不要给它加渐变、描边或改圆角（需与系统输入源图标同构）。
- 不要在与光晕主色相近的梅紫、杏橙色背景上直接放置标志。

---

## 技术集成

### macOS SwiftUI
```swift
// 菜单栏图标（单色模板）
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
if let button = statusItem.button {
    button.image = NSImage(named: "logo-menubar")
    button.image?.isTemplate = true  // 使用系统配色，跟随明暗主题
}

// Dock 图标（全彩版本）
NSApp.applicationIconImage = NSImage(named: "logo-app-icon")
```

### React / Web
```tsx
import LogoSVG from './design/logo.svg';
import LogoDarkSVG from './design/logo-dark.svg';

function Logo({ size = 64 }: { size?: number }) {
  const isDark = useTheme().mode === 'dark';
  
  return (
    <img 
      src={isDark ? LogoDarkSVG : LogoSVG} 
      alt="灵犀输入法"
      width={size}
      height={size}
      style={{ 
        // 浅色背景下添加轻微投影
        filter: isDark ? 'none' : 'drop-shadow(0 2px 8px rgba(0,0,0,0.2))' 
      }}
    />
  );
}
```

### HTML (直接嵌入，自适应系统主题)
```html
<!-- 使用 <picture> 标签自动适配暗色模式 -->
<picture>
  <source srcset="design/logo-dark.svg" media="(prefers-color-scheme: dark)">
  <img src="design/logo.svg" alt="灵犀输入法" width="64" height="64">
</picture>
```

### Electron (跨平台桌面应用)
```javascript
const { app, Tray, nativeImage } = require('electron');

// 菜单栏图标（自动适配系统主题）
let tray = null;
app.whenReady().then(() => {
  const icon = nativeImage.createFromPath('design/logo-menubar.svg');
  icon.setTemplateImage(true);  // 标记为模板图像
  tray = new Tray(icon);
  tray.setToolTip('灵犀输入法');
});

// 应用图标
app.dock.setIcon('design/logo-app-icon.svg');  // macOS
// Windows 使用 .ico 文件，在 package.json 或打包配置中指定
```

### CSS (网页中作为背景图)
```css
/* 深色背景容器中的 logo */
.brand-logo {
  width: 120px;
  height: 120px;
  background-image: url('../design/logo.svg');
  background-size: contain;
  background-repeat: no-repeat;
  background-position: center;
}

/* 响应式尺寸 */
@media (max-width: 768px) {
  .brand-logo {
    width: 64px;
    height: 64px;
  }
}

/* 浅色背景下添加投影 */
.light-theme .brand-logo {
  filter: drop-shadow(0 4px 12px rgba(0, 0, 0, 0.25));
}
```

---

## 品牌语义

- **Lx** 取自「灵犀」的两个拼音音节。等宽字体的笔画呼应键盘输入，左挑与连笔保留手写的动作。
- **右下光源**：光从角落漫入，暗示 AI 辅助是「在旁边点亮」，而不是占据中心。

---

## 版本历史

- **v3.1** (2026-12-12) 将 Li 改为 Lx 连字，重绘小尺寸模板，加深暮光底色。L 左上挑，小写 x 使用双钩斜体，光影沿字面外轮廓展开。

- **v3.0** (2026-12-09)：「Li」字母标志替换犀牛形象
  - 变体衬线「Li」连字，i 点象征「灵犀一点」；菜单栏使用独立小尺寸字形
  - 背景由对角线性渐变改为多层高斯衰减径向光晕（OKLab 混色），光源在右下
  - 定稿配色 B「暮光」（深梅紫→杏橙），由用户从四套候选中选定
  - 新增横版组合 `logo-lockup.svg` / `logo-lockup-dark.svg`
  - 全平台替换：macOS 图标改用图标网格（824 主体 + 投影）；新增 `design/icons/` 平台源图与 `design/export-icons.py`，覆盖 iOS、Windows（exe / 安装器 / TSF 输入指示器）、Linux（启动器 + hicolor 图标主题）、Android（自适应启动图标 + 输入法子类型图标 + Play 图标）
  - 生成器与候选对比：`designs/lingxi-l-logo/`；犀牛版备份：`design/archive/2026-12-09-rhino-logo/`、标签 `logo-rhino-final`

- **v2.1** (2026-10-29)：菜单栏图标重绘为与系统输入源同构的圆角徽章 + 犀牛头镂空（候选见 `designs/lingxi-menubar-icon/`）。2026-10-31 App 图标统一为同一犀牛头轮廓。

- **v2.0** (2026-10-21)：用户原创纯几何晶面犀角版本（7 切面、对话气泡、星芒、深邃夜空背景）。

- **v1.0** (2026-10-21)：AI 生成初稿（简化 L+X 字母融合方案，已废弃）。

---

## 常见问题 FAQ

**Q: 为什么菜单栏图标和 App 图标的字形不完全一样？**
A: 菜单栏只有 16pt。单色模板省去侧边与投影，L 的横竖笔画对齐像素网格，x 的上下开口也为小尺寸单独调整。

**Q: 可以在浅色背景上使用吗？**
A: 可以。方形标志自带深色底板，在白色背景上直接使用即可；横版组合用 `logo-lockup.svg`。

**Q: 可以换配色吗？**
A: 生成器里保留了 A/C/D 三套候选。换色请改 `designs/lingxi-l-logo/gen.py` 的 `PALETTES` 后用 `--final <id>` 重新生成，并查看它打印的字形边缘对比度，最低值不应低于 3:1。

**Q: 应用商店审核需要注意什么？**
A:
- iOS：1024×1024px PNG，不能有 alpha 通道（当前资源已去 alpha，垫底色 `#251336`）
- Android：Google Play 要 512×512px PNG（`ic_launcher-playstore.png`）；启动器使用自适应图标
- 两者都要求小尺寸（如 29×29）仍可辨，当前设计在 16px 实测可辨

---

**许可**: 本 logo 设计遵循灵犀项目的整体许可协议。原创设计版权归灵犀项目所有。

**最后更新** 2026-12-12

**设计版本** v3.1（「Lx」连字与暮光背景）
