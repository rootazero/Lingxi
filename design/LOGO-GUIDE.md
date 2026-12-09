# 灵犀输入法 Logo 使用指南

> 当前版本 v3.0（2026-12-09）：变体衬线「Li」字母 + 光晕背景，替换 v2.x 犀牛形象。
> 犀牛版全部源文件与生成资源备份在 `design/archive/2026-12-09-rhino-logo/`（含 `SHA256SUMS`），Git 标签 `logo-rhino-final` 指向替换前的提交。

## 设计说明

### 核心图形：「Li」连字

- **字母**：Lingxi 首字母 L 与小写 i 连写——L 的横笔末端升起成为 i 的竖笔，一笔贯通，读作「Li」，也就是 Lingxi 的开头。
- **i 点 = 灵犀一点**：i 上的圆点取「心有灵犀一点通」，是整个标志唯一的独立元素，也是视觉焦点之一。
- **变体衬线（美术字）**：竖笔顶端斜切起笔（L 与 i 同角度，每单位宽落差 0.2，约 11°），竖笔中段轻微收腰、两端外扩，i 收尾下沉后向右上弯起成钩，带书写笔势；转角为软圆角，不用尖角。
- **白色字形**：顶 `#FFFFFF` → 底 `#EEF2FF` 的极轻纵向渐变，下方有一层模糊投影（底色最暗色 38% 不透明、偏移 18、模糊 16），把字形从背景中托起。

### 背景：多层光晕（v3.0 起不再使用线性渐变）

背景是一个深色底再叠六层高斯衰减径向光晕，光源放在右下角，读作「一团光从角落漫开」，不是一条对角色带：

| 层 | 位置（cx, cy, r，相对边长） | 作用 |
|---|---|---|
| 底色 | 全幅 | 暗角色与主体色在 OKLab 中 18% 混合 |
| `glow-shade` 暗角 | 0, 0, 0.80 | 左上压暗，做白色字形的高对比衬底 |
| `glow-body` 主体光 | 0.78, 0.86, 1.05 | 大而柔，从右下向中心漫开，定整体色温 |
| `glow-core` 亮核 | 0.90, 1.00, 0.66 | 右下角浓缩的光源 |
| `glow-bloom` 高光 | 0.96, 1.04, 0.38 | 光源最亮处的泛白 bloom |
| `glow-rim` 冷边光 | 1.00, 0, 0.62 | 右上一抹冷光，给画面纵深 |
| `glow-top` 顶光 | 0.45, −0.10, 0.60 | 上沿极淡白光（10%），替代旧的线性光泽 |

每层的不透明度按 `peak · (e^(−k·t²) − e^(−k)) / (1 − e^(−k))` 衰减（12 个色标，t=1 处精确归零），没有两色标径向渐变常见的「光圈边」，也不会在画面中部留下水平明暗分界线。v3.0 初稿用的对角线性渐变 + 顶部线性光泽正是这两种生硬感的来源，已移除。

### 配色（定稿：B「暮光」）

| 角色 | 色值 | 说明 |
|---|---|---|
| 暗角 | `#2B1650` | 深梅紫，左上；也是投影色、iOS 去 alpha 的垫底色 |
| 主体光 | `#9A3B7C` | 梅红 |
| 亮核 | `#E88A60` | 杏橙 |
| 高光 | `#FFC09A` | 暖白杏 |
| 字形 | `#FFFFFF` → `#EEF2FF` | 白 |

「暮光」与参考图的暖色调最接近，是用户在四套候选中选定的配色（2026-12-09，替换初定的 A「灵犀青」）。原候选亮核为 `#F09A6A`、高光 `#FFC9A0`，i 收尾下方的字形边缘对比只有 2.85:1；定稿把亮核调深到 `#E88A60`、高光调到 `#FFC09A`，观感几乎不变，最低对比升到 3.15:1。

候选 A「灵犀青」（深靛→湖青）、C「松烟」（墨蓝→松绿）、D「晨曦」（深海蓝→珊瑚）保留在生成器里供对比。所有颜色混合都在 OKLab 中进行。

横版组合的字标使用带梅紫色相的中性色：浅色背景字 `#1C1426` / `#6B5D78`，深色背景 `#120C1C`、字 `#F7F3FA` / `#BBAFC8`。

### 菜单栏模板图

- 与 macOS 系统输入源图标（「拼音」「双拼」「ABC」）同构：满幅圆角方块（24 单位画布圆角 3.75，即 16pt 下 2.5pt），「Li」与 i 点用 `fill-rule="evenodd"` 镂空。
- 使用**单独绘制的小尺寸字形**，不缩放 App 字形：笔画粗细比从 1.5 降到约 1.2，去掉收腰与钩尾，i 点相对放大；16px 下 L 竖笔约 2.3px、横笔与 i 竖笔约 1.9px、i 点直径约 2.3px，与竖笔间隙约 1px。
- 单色 `currentColor`，导出时固定为黑色 + 透明背景，由 `TISIconIsTemplate` 让系统按菜单栏外观着色。

---

## 设计原则落实

| 原则 | 在本标志中的做法 |
|---|---|
| 变化盲视 | 切换输入源时菜单栏图标必须一眼可见地变化：「Li」镂空徽章与系统「拼」「A」徽章同尺寸同圆角，只有字形不同，变化落在用户注视的位置上，不靠颜色或额外装饰。 |
| 无意视盲 | Dock、启动台里用户不会专门找它：画面只有一个高亮度元素（白色字形），不需聚焦也能被周边视觉识别。 |
| 注意力捕获 | 单一焦点：去掉旧版的星芒、气泡、多切面，光晕放在角落作次级焦点，不与字形抢注意。 |
| 凸显效应 | 白色字形是全图亮度最高、面积最大的元素；深梅紫到杏橙的暮光色在常见蓝色系工具图标中容易被认出。 |
| 图底关系 | 左上最暗、字形投影、字形边缘外环实测对比：最低 3.15:1、P5 3.87:1、中位 7.52:1（`#EEF2FF` 对背景，≥3:1）。灰度化后字形与背景仍清晰可分（见 `designs/lingxi-l-logo/compare.png` 第二列）。 |
| 视觉重量 | L 的笔画重量集中在左下；i 点放右上、光源放右下，把重心拉回中线附近。 |
| 视觉节奏 | L 竖笔、i 竖笔、i 点三段由高到低；两处起笔同斜切角度、各转角同一套圆角，形成重复的节拍。 |
| 感知均匀性 | 光晕颜色在 OKLab 中混合，衰减为高斯曲线；对 1024px 渲染做对比度拉伸检查，无可见色带。 |
| 菲茨定律 | 菜单栏徽章满幅 16pt，可见轮廓即点击区域，与系统输入源徽章一致；App 图标字形帽高约占画布 57%，小尺寸下仍是清晰的目标。 |
| 导引定律 | 标志不改变菜单路径；菜单栏徽章宽度与系统徽章相同，输入源菜单的位置和移动通道保持不变。 |
| 光学对齐 | 横版组合里英文 LINGXI 比「灵犀」右移 6，抵消「灵」起笔左侧的留白，使两行视觉左缘对齐。 |
| 光学居中 | 取字形面积质心与外接框中心的中点，放在画布中心上方 6/1024 处；纯外接框居中会显得偏右上，纯质心居中会偏左下。 |
| 光学尺寸 | 菜单栏使用独立小字形（见上）；大尺寸字形才保留收腰、钩尾与较高的粗细对比。 |
| 字形超调 | i 收尾的钩底比基线低 4 单位；i 点直径为 i 竖笔宽的 1.12 倍（圆形视觉上比同宽方笔显小）。 |
| 基线对齐 | L 与 i 共用基线；横版组合「灵犀」与 LINGXI 按同一左缘与基线网格排布。 |
| 等宽数字 | 标志不含数字；标志旁出现版本号等数字时使用 `font-variant-numeric: tabular-nums`。 |
| 字偶间距 | L 与 i 连笔，字偶间距由 L 内角到 i 竖笔的固定距离决定；LINGXI 全大写，加约 0.16em 字距抵消大写默认偏紧。 |
| 动态字号 | 横版组合的文字随系统字号放大时，标志按文字帽高同比缩放；32px 以下改用方形标志，不用横版组合。 |
| 情境性能力受限 | 强光反射、小屏、灰度显示、低视力：字形对比 ≥3:1、去色可辨、菜单栏模板图随系统明暗自动反色，16px 下不断笔、不糊点。 |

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
| iOS | 主屏 App 图标（键盘扩展沿用宿主 App 图标） | `apple/ios/LingxiApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png`（1024 无 alpha，垫底色 `#2B1650`） | 资源目录 universal 单图，系统生成各尺寸 |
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
- 不要拉伸、旋转或重新排版「Li」字形；不要去掉 i 点。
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

- **为什么是字母**：输入法每天在菜单栏、Dock、设置里以 16–64px 出现，单个字母在这些尺寸下比具象动物剪影更稳定、更易读；「Li」同时是 Lingxi 的开头和汉字「灵」的声母音节。
- **i 点**：「心有灵犀一点通」的「一点」——输入法读懂用户意图的那一刻。
- **变体衬线**：斜切起笔、收腰、钩尾带书写笔势，对应「输入」这件事本身；与系统无衬线图标并列时仍有个性。
- **右下光源**：光从角落漫入，暗示 AI 辅助是「在旁边点亮」，而不是占据中心。

---

## 版本历史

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
A: 菜单栏实际只有 16pt（16px@1x / 32px@2x）。直接缩小 App 字形，收腰与钩尾会变成噪点，i 点与竖笔之间的间隙会糊掉。菜单栏版本是按小尺寸重新绘制的同一结构（光学尺寸），并采用系统输入源图标的满幅圆角徽章形态。

**Q: 可以在浅色背景上使用吗？**
A: 可以。方形标志自带深色底板，在白色背景上直接使用即可；横版组合用 `logo-lockup.svg`。

**Q: 可以换配色吗？**
A: 生成器里保留了 A/C/D 三套候选。换色请改 `designs/lingxi-l-logo/gen.py` 的 `PALETTES` 后用 `--final <id>` 重新生成，并查看它打印的字形边缘对比度，最低值不应低于 3:1。

**Q: 应用商店审核需要注意什么？**
A:
- iOS：1024×1024px PNG，不能有 alpha 通道（当前资源已去 alpha，垫底色 `#2B1650`）
- Android：Google Play 要 512×512px PNG（`ic_launcher-playstore.png`）；启动器使用自适应图标
- 两者都要求小尺寸（如 29×29）仍可辨，当前设计在 16px 实测可辨

---

**许可**: 本 logo 设计遵循灵犀项目的整体许可协议。原创设计版权归灵犀项目所有。

**最后更新**: 2026-12-09
**设计版本**: v3.0（「Li」字母 + 光晕背景）
