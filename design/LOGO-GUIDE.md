# 灵犀输入法 Logo 使用指南

## 设计说明

灵犀 logo 采用**纯几何晶面折线**风格，以多面体犀角为核心视觉符号，象征"灵犀一点通"的智能默契与破局锐气。

### 设计理念

**前景灵犀角**：100% 纯几何折线（7 大主切面，干净锐利）  
**后景对话框**：温润流畅的圆角弧形（Round-Cornered Curve），端点圆头（`stroke-linecap="round"`）  
**菜单栏标记**：小尺寸场景不缩放完整版，而是独立绘制的系统风格徽章——圆角方块镂空单一犀牛头剪影（见文件说明第 3 项）  
**犀牛辨识度**：保留“单耳 + 鼻梁次角 + 破空主巨角”，轮廓极度具象硬朗  
**光泽与色彩**：每个多边形独立赋色 + 镜面高光叠层 + 发光脊线 + 多层流光渐变 + 星芒点缀

### 核心视觉元素

1. **几何灵犀角**（主视觉符号，前景层）
   - **7 个独立切面**构成的晶体多面体（A-G 切面，每个切面独立渐变）
   - 清晰的犀角轮廓：单耳、次角（鼻梁）、主巨角（破空姿态）
   - **100% 纯几何折线**与锐利棱边，体现输入法的精准高效
   - 无曲线，无有机形状，完全基于多边形 `<polygon>` 构建

2. **对话气泡框**（输入法属性标识）
   - 温润流畅的**圆角弧形**（Round-Cornered Curve），端点为**圆头**（`stroke-linecap="round"`）
   - 位于右侧，带对话尾巴
   - 半透明毛玻璃内胆（`#334155`, opacity 0.45）
   - 流光金属质感描边（多色渐变）
   - 象征智能对话与人机交互
   - 与前景锐利几何晶面形成温润对比

3. **星芒点缀**（灵光一现）
   - 右上角四角星与小星
   - 象征 AI 增强的智能提示时刻

4. **深邃夜空背景**
   - 三层渐变叠加（深蓝夜空 + 径向氛围光 + 流光边框）
   - 营造科技感与未来感

### 配色方案

**主色系**：冰青蓝（Sky Blue / Cyan）  
- 核心用色：`#67E8F9`, `#38BDF8`, `#00BBF9`, `#0284C7`
- 象征：清晰、准确、科技、智能

**辅助色系**：幻彩紫（Purple / Indigo）  
- 核心用色：`#7C3AED`, `#9333EA`, `#6D28D9`, `#4F46E5`, `#C026D3`
- 象征：创新、AI、深度思考

**高光色系**：晶钻白 + 冰晶青  
- 核心用色：`#FFFFFF`, `#E0F2FE`, `#BAE6FD`, `#A5F3FC`
- 用于：晶体脊线、镜面反光、星芒

**背景色系**：深邃夜空  
- 核心用色：`#0A1128`, `#101B3B`, `#050814`
- 用于：整体背景渐变

**氛围色**：极光青绿  
- 核心用色：`#00F5D4`（径向光晕）

---

## 切面详解（技术参考）

### 7 大主切面独立渐变

| 切面 | 位置描述 | 渐变 ID | 配色 | 象征意义 |
|------|---------|---------|------|----------|
| A | 左后颈支撑面 | `facet-neck-left` | 冰青 → 电蓝 → 幻紫 | 稳固基础，延伸想象 |
| B | 单耳切面 | `facet-ear` | 亮青紫对比 | 敏锐感知，捕捉输入 |
| C | 额头与鼻梁迎光面 | `facet-forehead` | 晶白 → 亮蓝 | 清晰视野，正面突破 |
| D | 次犀角（鼻梁） | `facet-small-horn` | 靛蓝 → 紫光 → 冰青 | 辅助引导，智能提示 |
| E | 主犀角左侧迎光面 | `facet-main-horn-light` | 深蓝 → 极光青 → 晶钻白 | 核心锐度，破局之力 |
| F | 主犀角右侧棱柱面 | `facet-main-horn-prism` | 紫光 → 靛蓝 → 霓虹紫红 | 多维展现，棱镜折射 |
| G | 脸颊中心深色折面 | `facet-cheek-dark` | 深邃蓝紫 | 暗部压重，立体感 |

### 镜面反光叠层
- 半透明青色 `#38BDF8` (opacity 0.12)
- 覆盖在主要切面上，模拟镜面高光

### 晶体脊线系统
- **主脊线**：白色 3px，带晶体辉光滤镜
- **次脊线**：冰晶青 2.5px，85% 不透明度
- **内部折线**：1.8-2px，青色系，模拟切面交界

---

## 文件说明

### 1. `logo.svg` - 完整彩色版本（用户原创）
- 尺寸：512×512px
- 用途：网站、文档、宣传材料、设计展示
- 特点：包含完整的 7 切面几何体 + 对话气泡 + 星芒 + 深邃夜空背景

### 2. `logo-dark.svg` - 深色模式版本
- 尺寸：512×512px
- 用途：深色主题界面（与原版一致，原设计已针对深色背景优化）
- 特点：保持原版配色与光泽系统

### 3. `logo-menubar.svg` - 菜单栏单色模板
- 尺寸：24×24 viewBox，导出为 16pt（16px@1x / 32px@2x）
- 用途：macOS 输入源菜单栏图标与输入法下拉菜单、Windows/Linux 系统托盘
- 形态：与 macOS Ventura+ 系统输入源图标（「拼音」「双拼」「ABC」）同构
  - 满幅圆角方块（16pt 下圆角 2.5pt），犀牛头剪影镂空，眼睛再反向镂空
  - 剪影为单一闭合轮廓：主犀角、次角、单耳、眼、下颌；不使用分离折面（16px 下缝隙会碎裂）
  - 不含星芒与对话气泡（小尺寸下不可辨，且系统徽章无装饰）
  - 单色 `currentColor` + `fill-rule="evenodd"`
- 注意：macOS 使用 Template Image（`TISIconIsTemplate`），由系统按菜单栏外观着色
- 候选对比与生成脚本：`designs/lingxi-menubar-icon/`

### 4. `logo-app-icon.svg` - 应用图标高清版本
- 尺寸：1024×1024px
- 用途：Dock 图标、桌面快捷方式、应用商店资源
- 特点：
  - 与菜单栏相同的连续犀牛头轮廓：主角、次角、单耳、眼睛与下颌
  - 保留青蓝紫渐变和深色圆角底板；不再使用抽象折面犀角与对话气泡
  - 圆角矩形容器 (rx 230px)，独立导出 16–1024px 的 App / Dock 图标
  - 2026-10-31 修订：App 与菜单栏统一犀牛形象；菜单栏仍使用黑白模板 TIFF

---

## 导出规格

### macOS
在仓库根运行 `/bin/bash apple/macos/Scripts/make-app-icon.sh`，使用 macOS 自带的 `sips`、`iconutil`、`tiffutil` 和 Python 3，从原创 `logo-app-icon.svg` 生成彩色 `AppIcon.icns`，从 `logo-menubar.svg` 生成黑色字形、透明背景的 `MenuBarIcon.tiff`（16/32 像素）；源 SVG 不变，菜单栏由系统模板机制适配黑白外观。产物写入 `apple/macos/Sources/MacInputMethodApp/Resources/`；加 `--check` 可重新生成到临时目录并逐字节核对现有资源，构建时先临时渲染比对，再拷贝已提交资源，不改写资源文件。

注意事项：
- **修改 logo 必须重新生成资源**：`build-input-method.sh` 只把已入库的 `AppIcon.icns` / `MenuBarIcon.tiff` 原样拷入 `.app`，并校验其存在、表示尺寸（tiff 为 16/32）、透明背景，并把 hash 记入 bundle manifest。只改 SVG 不会生效；改完先运行 `make-app-icon.sh`，再用 `--check` 确认一致，然后将 SVG 与生成物一起提交。
- **安装后菜单栏仍显示旧图标**：macOS 会缓存输入源图标。重新安装后若未刷新，在「系统设置 → 键盘 → 输入法」中移除灵犀后重新添加，或注销后重新登录。

### Windows
```bash
# 导出为 .ico 文件（包含多尺寸）
# 使用 ImageMagick 或 Inkscape + convert

# 包含尺寸：16, 24, 32, 48, 64, 128, 256
convert icon_16x16.png icon_24x24.png icon_32x32.png \
        icon_48x48.png icon_64x64.png icon_128x128.png \
        icon_256x256.png lingxi.ico
```

### Linux
```bash
# 导出为 PNG，安装到系统图标目录
# 标准尺寸：16, 24, 32, 48, 64, 128, 256, 512

sudo install -Dm644 icon_16x16.png /usr/share/icons/hicolor/16x16/apps/lingxi.png
sudo install -Dm644 icon_32x32.png /usr/share/icons/hicolor/32x32/apps/lingxi.png
sudo install -Dm644 icon_48x48.png /usr/share/icons/hicolor/48x48/apps/lingxi.png
# ... 以此类推

# 更新图标缓存
sudo gtk-update-icon-cache /usr/share/icons/hicolor
```

### 移动端
- **iOS**: 1024×1024px PNG (App Store 提交要求)，LaunchScreen 使用原 SVG 或导出固定尺寸
- **Android**: 512×512px PNG (Google Play 提交要求)，提供 mipmap 多尺寸资源
  - mipmap-mdpi: 48×48px
  - mipmap-hdpi: 72×72px
  - mipmap-xhdpi: 96×96px
  - mipmap-xxhdpi: 144×144px
  - mipmap-xxxhdpi: 192×192px

---

## 使用规范

### 推荐做法 ✓
- 在深色背景上使用原版 logo（已针对深色优化）
- 在浅色背景上添加深色边框或投影以保持对比度
- 菜单栏图标使用单色模板版本（圆角徽章 + 犀牛镂空），跟随系统主题
- 保持 logo 周围的安全空间（最小为 logo 宽度的 10%）
- 使用官方提供的颜色值，确保品牌一致性
- 在高分辨率屏幕（Retina / HiDPI）上使用 @2x 或矢量版本

### 禁止操作 ✗
- 不要拉伸或扭曲 logo 比例（犀角几何体依赖精确比例）
- 不要改变切面渐变配色（每个切面色彩都有语义）
- 不要移除或遮挡完整版中的星芒点缀（"灵光一现"的核心符号；菜单栏徽章例外，见 FAQ）
- 不要在低对比度背景上使用（尤其是浅色背景）
- 不要裁剪犀角轮廓的任何部分
- 不要添加外部描边、阴影或其他装饰效果（已内置晶体辉光）
- 不要将菜单栏单色版本用于大尺寸展示（它是 16pt 专用的系统风格徽章，不承载品牌完整细节）
- 不要给菜单栏徽章加星芒、描边、渐变或改变圆角（需与系统输入源图标保持同构）

### 背景适配建议
- **深色背景（推荐）**：直接使用原版，无需调整
- **浅色背景**：
  - 方案 A：添加深色边框（1-2px，`#0F172A`）
  - 方案 B：添加轻微投影（`box-shadow: 0 4px 12px rgba(0,0,0,0.3)`）
  - 方案 C：使用白色或浅色底板，logo 居中放置
- **彩色/纹理背景**：避免使用，或在 logo 下方放置半透明深色底板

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

## 品牌语义与设计哲学

### 为什么是犀角？

1. **"灵犀一点通"**：中文成语，比喻心意相通、不言而喻
2. **锐利突破**：犀角象征强大的破局能力，输入法帮助用户高效表达
3. **几何美学**：多面体结构体现现代科技感与精密工程
4. **独特辨识**：动物符号中犀牛少见，避开常见的熊猫/龙等符号过载

### 为什么选择晶体折线风格？

1. **精准高效**：100% 几何折线对应输入法的精准匹配与快速响应
2. **科技未来感**：晶体光泽、多层流光渐变呼应 AI 增强功能
3. **跨平台适配**：矢量几何在任何尺寸下都保持清晰
4. **视觉吸引力**：渐变与高光系统在深色界面中极具辨识度
5. **温润对比**：前景锐利晶面与后景圆角弧形气泡形成软硬对比，象征智能与人文的融合

### 配色语义

| 颜色 | 语义 | 应用场景 |
|------|------|----------|
| 冰青蓝 | 清晰、准确、信任 | 主切面、脊线、对话框 |
| 幻彩紫 | 创新、AI、智能 | 辅助切面、氛围光 |
| 晶钻白 | 高光、突破、洞察 | 镜面反光、星芒 |
| 深邃夜空 | 专注、沉浸、未来 | 整体背景 |

---

## 设计资产清单

```
design/
├── logo.svg                 # 完整彩色版本 (512x512, 用户原创)
├── logo-dark.svg            # 深色模式版本 (512x512, 与原版一致)
├── logo-menubar.svg         # 菜单栏单色模板：圆角徽章 + 犀牛镂空 (24x24 viewBox → 16pt)
├── logo-app-icon.svg        # 应用图标高清版本 (1024x1024)
└── LOGO-GUIDE.md            # 本使用指南
```

### 未来扩展（可选）
- `logo-light-bg.svg` - 浅色背景优化版本（如需在白色官网使用）
- `logo-monochrome-white.svg` - 纯白单色版本（用于深色 T 恤印刷）
- `logo-monochrome-black.svg` - 纯黑单色版本（用于浅色纸张印刷）
- `logo-wordmark.svg` - 带"灵犀"文字的横版 logo

---

## 版本历史

- **v2.1** (2026-10-29): 菜单栏图标重绘
  - 由 4 块分离折面 + 星芒，改为与 macOS Ventura+ 系统输入源图标同构的满幅圆角徽章（16pt 下圆角 2.5pt）
  - 犀牛头为单一闭合剪影镂空（主犀角、次角、单耳、眼、下颌），16px 下不碎裂
  - 移除星芒；完整版、深色版与 App 图标不变
  - 候选对比（徽章 / 独立剪影 / 文字徽章 / 旧版）见 `designs/lingxi-menubar-icon/compare.html`

- **v2.0** (2026-10-21): 用户原创纯几何晶面版本
  - **前景**：7 大独立切面，每个切面独立渐变，100% 几何折线（无曲线无有机形状）
  - **后景**：温润流畅的圆角弧形对话气泡（Round-Cornered Curve），端点圆头（`stroke-linecap="round"`）
  - 保留完整犀角轮廓（单耳 + 次角 + 主巨角）
  - 晶体脊线系统 + 镜面反光叠层 + 多层流光渐变 + 星芒点缀
  - 深邃夜空背景 + 径向氛围光

- **v1.0** (2026-10-21): AI 生成初稿（已废弃）
  - 简化 L+X 字母融合方案

---

## 常见问题 FAQ

**Q: 为什么菜单栏图标看起来和完整版差异很大？**  
A: 菜单栏实际显示为 16pt（16px@1x / 32px@2x），复杂渐变和多切面细节会完全模糊，分离折面之间的缝隙还会让轮廓碎裂。因此菜单栏版本不缩放完整版，而是采用 macOS Ventura+ 系统输入源图标（「拼音」「双拼」「ABC」）的形态：满幅黑色圆角方块 + 镂空字形，字形换成单一犀牛头剪影。这样在输入源菜单里与系统图标的尺寸、重量、圆角一致，同时保留品牌辨识。

**Q: 可以在浅色背景上使用吗？**  
A: 原设计针对深色背景优化。若必须在浅色背景使用，建议添加深色边框或投影（参见"背景适配建议"）。未来可制作专门的浅色背景版本。

**Q: 可以改变配色吗？**  
A: 不建议。每个切面的渐变配色都有语义（参见"切面详解"与"配色语义"）。改变配色会破坏品牌识别度。如有特殊需求（如季节性活动），可在保持几何结构不变的前提下微调色相。

**Q: 星芒点缀可以移除吗？**  
A: 星芒是"灵光一现"的核心符号，代表 AI 增强的智能提示，完整版中建议保留。若在极简场景（如纯文字文档）中需要更低调的版本，可临时移除，但需在品牌规范框架内评估。菜单栏徽章已移除星芒：16pt 下不可辨，且系统输入源徽章不带装饰。

**Q: 为什么对话气泡在菜单栏版本中被移除？**  
A: 16pt 尺寸下，圆角气泡与其内部的半透明毛玻璃细节会完全不可见，反而干扰犀牛主体轮廓的识别。菜单栏版本优先保证核心符号（犀牛头与犀角）的可读性。

**Q: 如何在 Windows 11 任务栏使用？**  
A: Windows 11 任务栏支持彩色图标。使用 `logo-app-icon.svg` 导出的 256×256 PNG，内嵌到 `.ico` 文件中。任务栏会自动缩放显示。

**Q: 应用商店（App Store / Google Play）审核时需要注意什么？**  
A: 
- iOS: 必须提供 1024×1024px PNG，不能包含 alpha 通道透明度（使用纯色背景）
- Android: 必须提供 512×512px PNG（可带透明度）
- 两者都要求 logo 在小尺寸（如 29×29）下仍然清晰可辨 — 当前设计符合要求

---

## 联系与反馈

设计问题、改进建议或新场景适配需求，请提交至项目仓库 Issues。

**许可**: 本 logo 设计遵循灵犀项目的整体许可协议。原创设计版权归灵犀项目所有。

---

**最后更新**: 2026-10-21  
**设计版本**: v2.0（纯几何晶面版）  
**文档版本**: 1.1
