"""灵犀 Lx 字母 logo 生成器（候选 + 定稿共用）。

用法（在本目录运行）：
    python3 gen.py            # 生成全部候选 SVG、PNG 与对比页 compare.png
    python3 gen.py --final B  # 额外把指定候选写入 ../../design/ 的正式 SVG 与 design/icons/ 各平台源图
之后运行 apple/macos/Scripts/make-app-icon.sh（macOS）与 design/export-icons.py（iOS / Windows / Linux / Android）导出位图。

设计要点（详见 design/LOGO-GUIDE.md）：
* 手绘 Lx 连字：L 从左上方落笔，底横连入小写 x，交叉处共用连续字面。
* 光学居中：字形面积质心与外接框中心的中点对齐画布中心偏上 12/1024，给下沿厚度留出空间。
* 暮光背景在 OKLab 中调色；字形的层次用矢量渐变和轮廓绘制，不依赖 SVG 模糊滤镜。
* 菜单栏使用独立的小尺寸镂空轮廓。
"""

import math
import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
CANVAS = 1024


# ---------------------------------------------------------------- 颜色：OKLab

def srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def linear_to_srgb(c):
    c = min(max(c, 0.0), 1.0)
    return 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


def hex_to_oklab(hex_color):
    r, g, b = (srgb_to_linear(int(hex_color[i:i + 2], 16) / 255) for i in (1, 3, 5))
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l, m, s = (v ** (1 / 3) for v in (l, m, s))
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def oklab_to_hex(lab):
    L, a, b = lab
    l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s = (L - 0.0894841775 * a - 1.2914855480 * b) ** 3
    rgb = (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
           -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
           -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    return "#" + "".join(f"{round(linear_to_srgb(c) * 255):02X}" for c in rgb)


def relative_luminance(hex_color):
    r, g, b = (srgb_to_linear(int(hex_color[i:i + 2], 16) / 255) for i in (1, 3, 5))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


# ---------------------------------------------------------------- 字形

# 参考 Cascadia Mono Italic 的小写 x。左上和右下做回钩，另一斜笔与 L 底横相接。
# 两笔合成闭合轮廓，共用连续字面，交叉处不叠加阴影。
LX = (
    "M0 10 C-1 0 5 -2 14 3 C48 21 87 26 136 31 C181 36 203 61 201 103 "
    "C195 207 191 303 194 397 C195 442 216 458 268 458 L298 458 "
    "C324 458 342 459 359 443 L429 377 L422 350 C414 320 403 310 379 310 "
    "C366 310 355 315 343 320 C337 323 333 321 331 314 L317 265 C315 260 318 255 324 252 "
    "C348 242 374 237 399 237 C456 237 483 262 497 314 L502 334 L594 238 "
    "C600 232 606 232 612 238 L650 280 C656 286 656 292 649 298 L520 414 L527 440 "
    "C534 474 548 488 577 488 C589 488 602 484 615 478 C621 476 626 477 628 484 L645 535 "
    "C647 542 644 547 638 549 C614 561 586 567 559 567 C496 567 467 534 451 476 L446 457 "
    "L367 541 C357 551 345 553 325 553 "
    "L225 553 C124 553 77 509 77 406 L77 167 C77 127 74 116 47 97 C17 76 5 51 0 10 Z"
)

# 24 单位模板在 16 px 下竖笔 2 px、底横 2 px。交叉处保留上下两道三角形负空间。
MENU_LX = (
    "M1.5 2.6 C3.7 3.7 6 2.9 6 5.6 L6 14.7 C6 16 6.7 16.5 8 16.5 L9.8 16.5 "
    "L13 13.9 C12.6 11.9 12.2 11.5 10.2 12.2 L9.6 9.8 "
    "C13 8.6 14.5 9.5 15.2 12.2 L18.8 8.7 L20.9 10.7 L16.2 15 "
    "C16.7 17.3 17.4 17.7 19.7 16.9 L20.4 19.2 C16.7 20.7 14.4 19.8 13.9 16.5 "
    "L11 19.5 L6.6 19.5 C4.2 19.5 3 18.4 3 16 L3 6.9 C3 5.4 1.5 5.7 1.5 2.6 Z"
)


def rasterize(paths, scale=1.0, size=1400, offset=200):
    """用 PIL 把局部坐标路径栅格化（贝塞尔离散化），返回布尔掩膜，用于质心与外接框。"""
    img = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(img)
    for path in paths:
        for poly in flatten(path):
            draw.polygon([(offset + x * scale, offset + y * scale) for x, y in poly], fill=255)
    return np.array(img) > 127, offset


def flatten(path):
    tokens = path.replace(",", " ").split()
    polys, current, pos, i, cmd = [], [], (0.0, 0.0), 0, None
    def num():
        nonlocal i
        i += 1
        return float(tokens[i - 1])
    while i < len(tokens):
        tok = tokens[i]
        if tok[0].isalpha():
            cmd = tok[0]
            rest = tok[1:]
            i += 1
            if rest:
                tokens.insert(i, rest)
        if cmd == "M":
            if current:
                polys.append(current)
            pos = (num(), num())
            current = [pos]
        elif cmd == "L":
            pos = (num(), num())
            current.append(pos)
        elif cmd == "C":
            p1, p2, p3 = (num(), num()), (num(), num()), (num(), num())
            p0 = pos
            for s in range(1, 25):
                t = s / 24
                mt = 1 - t
                current.append((mt ** 3 * p0[0] + 3 * mt * mt * t * p1[0] + 3 * mt * t * t * p2[0] + t ** 3 * p3[0],
                                mt ** 3 * p0[1] + 3 * mt * mt * t * p1[1] + 3 * mt * t * t * p2[1] + t ** 3 * p3[1]))
            pos = p3
        elif cmd == "Z":
            if current:
                polys.append(current)
            current = []
    if current:
        polys.append(current)
    return polys


def optical_offset(paths, target_x, target_y, scale=1.0):
    """返回局部坐标平移量：让（面积质心 + 外接框中心）/2 落在目标点。

    L 的笔画重量集中在左下，纯外接框居中会显得偏右上；纯质心居中又会让字形整体偏左下。
    取两者中点，再把目标点放在画布中心略偏上（视觉中心高于几何中心），即光学居中。
    """
    mask, offset = rasterize(paths, scale)
    ys, xs = np.nonzero(mask)
    centroid = (xs.mean(), ys.mean())
    bbox_center = ((xs.min() + xs.max()) / 2, (ys.min() + ys.max()) / 2)
    optical_x = ((centroid[0] + bbox_center[0]) / 2 - offset) / scale
    optical_y = ((centroid[1] + bbox_center[1]) / 2 - offset) / scale
    return target_x - optical_x, target_y - optical_y


LX_OFFSET = optical_offset([LX], 512, 500)


# ---------------------------------------------------------------- 候选配色

PALETTES = {
    # id: (名称, 光晕三色：暗角 / 主体光 / 亮核, 高光泛白色)
    "A": ("灵犀青 · 深靛到湖青", [(0, "#14135A"), (0.55, "#2350C8"), (1, "#2BB3C6")], "#7FE3E0"),
    "B": ("暮光 · 深梅到杏橙", [(0, "#251336"), (0.55, "#AC2861"), (1, "#FF784C")], "#FFD595"),
    "C": ("松烟 · 墨蓝到松绿", [(0, "#0E1E3D"), (0.55, "#17607A"), (1, "#36A88C")], "#8FE0BE"),
    "D": ("晨曦 · 深海蓝到珊瑚", [(0, "#0F2058"), (0.55, "#5B4FB0"), (1, "#F2876F")], "#FFC2A8"),
}


def mix_oklab(hex_a, hex_b, k):
    """在 OKLab 中按比例 k 混合两色（0→a，1→b），中间色不发灰。"""
    a, b = hex_to_oklab(hex_a), hex_to_oklab(hex_b)
    return oklab_to_hex(tuple(x + (y - x) * k for x, y in zip(a, b)))


def glow_gradient(gradient_id, cx, cy, r, color, peak, sharpness=2.6, count=12, user_space=False):
    """高斯衰减的径向光晕：不透明度按 exp(-k·t²) 下降并在 t=1 精确归零。

    线性两色标的径向渐变在边缘有明显「圈」，叠多层后像生硬的色带；
    高斯衰减让光从中心柔和散开、边缘无断点，多层叠加后读作一团光而不是渐变条。
    user_space：按 1024 画布的绝对坐标定位（Android 背景层要把光晕铺到可见区之外，
    不能随放大的矩形一起拉伸）；默认按所填矩形的外接框比例定位。
    """
    floor = math.exp(-sharpness)
    rows = []
    for i in range(count):
        t = i / (count - 1)
        opacity = peak * (math.exp(-sharpness * t * t) - floor) / (1 - floor)
        rows.append(f'      <stop offset="{t:.3f}" stop-color="{color}" stop-opacity="{opacity:.3f}"/>')
    body = "\n".join(rows)
    if user_space:
        return (f'    <radialGradient id="{gradient_id}" gradientUnits="userSpaceOnUse" '
                f'cx="{cx * CANVAS:.1f}" cy="{cy * CANVAS:.1f}" r="{r * CANVAS:.1f}">\n'
                f'{body}\n    </radialGradient>')
    return (f'    <radialGradient id="{gradient_id}" cx="{cx}" cy="{cy}" r="{r}">\n'
            f'{body}\n    </radialGradient>')


def glow_layers(anchors, highlight, user_space=False):
    """背景光晕层：深色底 + 主体光 + 亮核 + 高光 + 暖边光。返回 (底色, [(id, 渐变 XML)])。

    光源放在右下（与参考图一致），字形 L 的笔画重量在左下，光晕把视觉重量拉回右侧；
    左上保持最暗，作为字形白色的高对比衬底（图底关系）。
    """
    dark, mid, light = (color for _, color in anchors)
    base = mix_oklab(dark, mid, 0.18)
    layers = [
        # 暗角：左上压暗，衬托白色字形
        ("glow-shade", glow_gradient("glow-shade", 0.00, 0.00, 0.80, dark, 0.80, sharpness=1.8, user_space=user_space)),
        # 主体光：大而柔，从右下向画面中心漫开，奠定整体色温
        ("glow-body", glow_gradient("glow-body", 0.68, 0.80, 0.98, mix_oklab(mid, light, 0.08), 0.95, sharpness=1.9, user_space=user_space)),
        # 亮核：右下角浓缩的光源
        ("glow-core", glow_gradient("glow-core", 0.88, 1.03, 0.59, light, 0.98, sharpness=2.3, user_space=user_space)),
        # 高光：光源最亮处的泛白光晕（bloom）
        ("glow-bloom", glow_gradient("glow-bloom", 0.94, 1.02, 0.36, highlight, 0.86, sharpness=2.6, user_space=user_space)),
        # 右上角反射暖光，左下暗角留出层次
        ("glow-rim", glow_gradient("glow-rim", 1.03, 0.03, 0.72, mix_oklab(mid, highlight, 0.26), 0.54, sharpness=2.4, user_space=user_space)),
        # 顶光：上沿中部极淡的泛光，替代原线性光泽，不形成水平分界线
        ("glow-top", glow_gradient("glow-top", 0.30, -0.16, 0.64, "#FFFFFF", 0.095, sharpness=2.0, user_space=user_space)),
    ]
    return base, layers


# 各平台外形：(主体边长, 圆角半径, 是否带投影)，主体居中放在 1024 画布里。
SHAPES = {
    "rounded": (1024, 230, False),  # 通用彩色标志（logo.svg / 横版组合）：满幅圆角方块
    "square": (1024, 0, False),     # iOS：满幅方形、不透明，圆角由系统遮罩
    "macos": (824, 185, True),      # macOS（Big Sur 起）图标网格：824 主体 + 下投影，四周留白，与 Dock 中其他 App 等大
    "desktop": (944, 212, False),   # Windows / Linux：近满幅圆角方块，四周只留 40，16px 任务栏与托盘中仍够大
}
SHAPE_NOTES = {
    "rounded": "满幅圆角方块",
    "square": "满幅方形，系统负责圆角",
    "macos": "macOS 图标网格：824 主体 + 投影",
    "desktop": "Windows / Linux 桌面：944 近满幅圆角方块",
}

GLYPH_DEFS = f"""    <path id="lx" d="{LX}"/>
    <linearGradient id="letter" x1="0.3" y1="0" x2="0.55" y2="1">
      <stop offset="0" stop-color="#FFFFFF"/>
      <stop offset="0.45" stop-color="#FFF8F3"/>
      <stop offset="0.76" stop-color="#FFFEFC"/>
      <stop offset="1" stop-color="#FFE9D9"/>
    </linearGradient>

    <linearGradient id="edge" x1="0" y1="0" x2="1" y2="0.25">
      <stop offset="0" stop-color="#C18C8C"/>
      <stop offset="0.20" stop-color="#FFD9C0"/>
      <stop offset="0.55" stop-color="#DE9D8E"/>
      <stop offset="0.78" stop-color="#CA7470"/>
      <stop offset="1" stop-color="#FFD1A6"/>
    </linearGradient>"""


def glyph_layers(dx, dy, scale, shadow_color):
    # ImageIO 忽略 feGaussianBlur。用逐层收紧的半透明轮廓绘制接触阴影，SVG 和导出位图共用。
    shadow = "\n".join(
        f'      <use xlink:href="#lx" stroke-width="{width}" opacity="{0.079 * math.exp(-width / 30):.3f}"/>'
        for width in range(98, 0, -4)
    )
    return f"""  <g transform="translate({dx:.1f} {dy:.1f}) scale({scale:.4f})" xmlns:xlink="http://www.w3.org/1999/xlink">
    <g transform="translate(0 19)" stroke-linejoin="round" stroke="{shadow_color}" fill="{shadow_color}">
{shadow}
    </g>
    <use xlink:href="#lx" y="10" fill="url(#edge)" stroke-width="2" stroke="url(#edge)" stroke-linejoin="round"/>
    <use xlink:href="#lx" y="5" fill="url(#edge)" stroke-width="2" stroke="url(#edge)" stroke-linejoin="round"/>
    <use xlink:href="#lx" fill="url(#letter)"/>
  </g>"""


def app_icon_svg(palette_id, shape="rounded", comment=None):
    name, anchors, glow = PALETTES[palette_id]
    dx, dy = LX_OFFSET
    size, corner, drop_shadow = SHAPES[shape]
    scale = size / CANVAS
    origin = (CANVAS - size) / 2
    radius = corner / scale  # 内容按 1024 坐标绘制再整体缩放，缩放后圆角正好为 corner
    base, layers = glow_layers(anchors, glow)
    glow_xml = "\n".join(xml for _, xml in layers)
    glow_rects = "\n".join(f'  <rect width="1024" height="1024" rx="{radius:.1f}" fill="url(#{gid})"/>' for gid, _ in layers)
    content = f"""  <rect width="1024" height="1024" rx="{radius:.1f}" fill="{base}"/>
{glow_rects}
{glyph_layers(dx, dy, 1, anchors[0][1])}"""
    drop = ""
    if size != CANVAS:
        content = f'<g transform="translate({origin:g} {origin:g}) scale({scale:.6f})">\n{content}\n</g>'
    if drop_shadow:
        # macOS 图标模板的下投影：黑 30%、向下 10、模糊约 10，让图标在 Dock 中像一块有厚度的板。
        glow_xml += """
    <filter id="drop" x="-10%" y="-10%" width="120%" height="125%">
      <feGaussianBlur stdDeviation="6"/>
    </filter>"""
        drop = (f'  <rect x="{origin:g}" y="{origin + 10:g}" width="{size}" height="{size}" rx="{corner}" '
                f'fill="#000000" fill-opacity="0.3" filter="url(#drop)"/>\n')
    header = comment or f"Lingxi App icon · 「Lx」连字 · 配色 {palette_id} {name} · {SHAPE_NOTES[shape]}"
    return f"""<!-- {header} -->
<!-- 由 designs/lingxi-l-logo/gen.py 生成；背景为多层高斯衰减径向光晕（颜色在 OKLab 中混合），修改请改生成器。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
{glow_xml}
{GLYPH_DEFS}
  </defs>
{drop}{content}
</svg>
"""


# Android 自适应图标：108dp 画布，系统遮罩后只露出中间 72dp（2/3），66dp 圆为不会被任何遮罩裁掉的安全区。
ANDROID_VISIBLE = 72 / 108


def android_glyph_placement():
    """在可见 72dp 区域内保持与其他平台相同的字形比例和光学中心。"""
    dx, dy = LX_OFFSET
    margin = CANVAS * (1 - ANDROID_VISIBLE) / 2
    return margin + dx * ANDROID_VISIBLE, margin + dy * ANDROID_VISIBLE, ANDROID_VISIBLE


def android_background_svg(palette_id):
    """背景层：光晕按可见区定位（与其他平台同一观感），并连续铺满 108dp 画布，视差移动与任意遮罩都不露边。"""
    name, anchors, glow = PALETTES[palette_id]
    base, layers = glow_layers(anchors, glow, user_space=True)
    margin = CANVAS * (1 / ANDROID_VISIBLE - 1) / 2
    full = CANVAS + 2 * margin
    glow_xml = "\n".join(xml for _, xml in layers)
    rect = f'x="{-margin:g}" y="{-margin:g}" width="{full:g}" height="{full:g}"'
    glow_rects = "\n".join(f'  <rect {rect} fill="url(#{gid})"/>' for gid, _ in layers)
    return f"""<!-- Lingxi Android 自适应图标背景层（108dp 满幅光晕，中间 72dp 即可见区）· 配色 {palette_id} {name}。由 designs/lingxi-l-logo/gen.py 生成。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="{-margin:g} {-margin:g} {full:g} {full:g}" width="{full:g}" height="{full:g}">
  <defs>
{glow_xml}
  </defs>
  <rect {rect} fill="{base}"/>
{glow_rects}
</svg>
"""


def android_foreground_svg(palette_id):
    """前景层：透明底上的白色字形 + 阴影（阴影保留，系统视差移动时字形与背景分层）。"""
    _, anchors, _ = PALETTES[palette_id]
    dx, dy, scale = android_glyph_placement()
    return f"""<!-- Lingxi Android 自适应图标前景层（108dp 画布，透明底）· 配色 {palette_id}。由 designs/lingxi-l-logo/gen.py 生成。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
{GLYPH_DEFS}
  </defs>
{glyph_layers(dx, dy, scale, anchors[0][1])}
</svg>
"""


def android_monochrome_vector():
    """单色层（Android 13 主题图标）：与前景同位的纯色字形，VectorDrawable，系统按壁纸取色着色。"""
    dx, dy, scale = android_glyph_placement()
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!-- Lingxi 自适应图标单色层（主题图标）。由 designs/lingxi-l-logo/gen.py 生成，修改请改生成器。 -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="1024"
    android:viewportHeight="1024">
    <group
        android:translateX="{dx:.1f}"
        android:translateY="{dy:.1f}"
        android:scaleX="{scale:.4f}"
        android:scaleY="{scale:.4f}">
        <path android:fillColor="#FF000000" android:pathData="{LX}" />
    </group>
</vector>
"""


def ime_subtype_vector():
    """Android 输入法子类型图标：与 macOS 菜单栏模板图同形（圆角方块镂空「Lx」），随主题着色。"""
    path = menu_path()
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!-- Lingxi 输入法子类型图标（输入法切换器 / 系统设置）。与 macOS 菜单栏模板图同源，由 designs/lingxi-l-logo/gen.py 生成。 -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24"
    android:tint="?android:attr/colorControlNormal">
    <path
        android:fillColor="#FFFFFFFF"
        android:fillType="evenOdd"
        android:pathData="{path}" />
</vector>
"""


def linux_symbolic_svg():
    """Linux 符号图标（托盘 / 输入法状态）：菜单栏模板图同形，GTK 按主题重新着色。"""
    return menubar_svg().replace("currentColor", "#2E3436").replace(
        'width="24" height="24"', 'width="16" height="16"', 1)


def menu_path():
    rect = ("M3.75 0 H20.25 A3.75 3.75 0 0 1 24 3.75 V20.25 A3.75 3.75 0 0 1 20.25 24 "
            "H3.75 A3.75 3.75 0 0 1 0 20.25 V3.75 A3.75 3.75 0 0 1 3.75 0 Z")
    return f"{rect} {MENU_LX}"


def menubar_svg():
    return f"""<!-- Lingxi Logo - Menubar Monochrome Template (24x24 → 16pt) -->
<!-- 单独绘制的小尺寸 Lx 连字，圆角方块镂空，由系统按菜单栏外观着色。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">
  <path fill="currentColor" fill-rule="evenodd" d="{menu_path()}"/>
</svg>
"""


def square_logo_svg(palette_id, dark):
    """logo.svg / logo-dark.svg：512 方形彩色标志。深色版加一圈淡描边，避免深靛色角与深色背景融成一片（图底关系）。"""
    svg = app_icon_svg(palette_id, comment=f"Lingxi 方形彩色标志（{'深色' if dark else '浅色'}背景用）· 配色 {palette_id}")
    svg = svg.replace('width="1024" height="1024">', 'width="512" height="512">', 1)
    if dark:
        rim = '  <rect x="3" y="3" width="1018" height="1018" rx="227" fill="none" stroke="#FFFFFF" stroke-opacity="0.18" stroke-width="6"/>\n</svg>'
        svg = svg.replace("</svg>", rim)
    return svg


def lockup_svg(palette_id, dark):
    """横版组合：标志 + 「灵犀」+ LINGXI。字标左缘按光学对齐微调，中英文共用左缘与基线网格。"""
    icon = app_icon_svg(palette_id).split("\n", 2)[2]  # 去掉开头两行注释，保留 <svg>…
    icon = icon.replace('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">',
                        '<svg x="48" y="48" width="416" height="416" viewBox="0 0 1024 1024">')
    # 字标与深色底用带梅紫色相的中性色，与「暮光」配色同一色温，避免蓝灰字配梅紫图标。
    ink = "#F7F3FA" if dark else "#1C1426"
    sub = "#BBAFC8" if dark else "#6B5D78"
    bg = '<rect width="960" height="512" fill="#120C1C"/>' if dark else ""
    # 「灵」左侧有起笔留白，英文 L 竖笔贴边：英文右移 6 让两者视觉左缘对齐（光学对齐）。
    # LINGXI 全大写加 0.16em 字距，抵消大写字母默认字距偏紧（字偶间距）。
    return f"""<!-- Lingxi 横版组合标志（{'深色' if dark else '浅色'}背景）：标志 + 字标。由 designs/lingxi-l-logo/gen.py 生成。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 512" width="960" height="512">
  {bg}
  {icon.strip()}
  <text x="540" y="282" font-family="PingFang SC, Hiragino Sans GB, Noto Sans CJK SC, sans-serif" font-size="168" font-weight="600" letter-spacing="8" fill="{ink}">灵犀</text>
  <text x="546" y="374" font-family="SF Pro Display, Helvetica Neue, Arial, sans-serif" font-size="60" font-weight="500" letter-spacing="10" fill="{sub}">LINGXI</text>
</svg>
"""


def render(svg_path, px, out):
    subprocess.run(["sips", "-s", "format", "png", "-Z", str(px), svg_path, "--out", out],
                   check=True, capture_output=True)


def edge_contrast(palette_id, out_dir):
    """在字面外 12–26px 取样，避开约 11px 的立体侧边。以字面底色作统一对照。"""
    from PIL import ImageFilter
    dx, dy = LX_OFFSET
    glyph_img = Image.new("L", (CANVAS, CANVAS))
    for polygon in flatten(LX):
        ImageDraw.Draw(glyph_img).polygon([(x + dx, y + dy) for x, y in polygon], fill=255)
    outer = np.asarray(glyph_img.filter(ImageFilter.MaxFilter(53))) > 0
    inner = np.asarray(glyph_img.filter(ImageFilter.MaxFilter(25))) > 0
    ring = outer & ~inner
    rgb = np.asarray(Image.open(os.path.join(out_dir, f"app-{palette_id}-1024.png")).convert("RGB")).astype(float) / 255
    linear = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    luminance = linear @ np.array([0.2126, 0.7152, 0.0722])
    ratios = (relative_luminance("#FFE9D9") + 0.05) / (luminance[ring] + 0.05)
    return ratios.min(), np.percentile(ratios, 5), np.median(ratios)


def contact_sheet(out_dir, path):
    """对比页：每行一个配色——大图、灰度（去色后图底仍可分）、128/32/16 实际像素、32/16 放大 4 倍；末行菜单栏浅/深色。"""
    from PIL import ImageOps
    width = 1180
    rows = []
    for pid in PALETTES:
        row = Image.new("RGBA", (width, 300), (246, 247, 250, 255))
        big = Image.open(os.path.join(out_dir, f"app-{pid}-1024.png")).convert("RGBA").resize((256, 256), Image.LANCZOS)
        row.alpha_composite(big, (22, 22))
        gray = ImageOps.grayscale(big.convert("RGB")).convert("RGBA")
        gray.putalpha(big.getchannel("A"))
        row.alpha_composite(gray, (300, 22))
        x = 590
        for px in (128, 32, 16):
            row.alpha_composite(Image.open(os.path.join(out_dir, f"app-{pid}-{px}.png")).convert("RGBA"), (x, 150 - px // 2))
            x += px + 24
        for px in (32, 16):
            zoomed = Image.open(os.path.join(out_dir, f"app-{pid}-{px}.png")).convert("RGBA").resize((128, 128), Image.NEAREST)
            row.alpha_composite(zoomed, (x, 86))
            x += 152
        rows.append(row)
    menubar_row = Image.new("RGBA", (width, 120), (246, 247, 250, 255))
    x = 22
    for background, ink in (((236, 236, 236), (20, 20, 20)), ((40, 40, 46), (240, 240, 240))):
        bar = Image.new("RGBA", (540, 96), background + (255,))
        bx = 20
        for px in (16, 32, 64):
            mask = Image.open(os.path.join(out_dir, f"menubar-{px}.png")).convert("RGBA").getchannel("A")
            tile = Image.new("RGBA", mask.size, ink + (255,))
            tile.putalpha(mask)
            if px == 16:
                bar.alpha_composite(tile, (bx, 40))
                bx += 40
                bar.alpha_composite(tile.resize((64, 64), Image.NEAREST), (bx, 16))
                bx += 90
            else:
                bar.alpha_composite(tile, (bx, 48 - px // 2))
                bx += px + 40
        menubar_row.alpha_composite(bar, (x, 12))
        x += 580
    sheet = Image.new("RGBA", (width, 300 * len(rows) + 120), (255, 255, 255, 255))
    for i, row in enumerate(rows):
        sheet.alpha_composite(row, (0, i * 300))
    sheet.alpha_composite(menubar_row, (0, 300 * len(rows)))
    sheet.convert("RGB").save(path)


def main():
    out = os.path.join(HERE, "out")
    os.makedirs(out, exist_ok=True)
    for pid, (name, _, _) in PALETTES.items():
        print(f"{pid} {name}")
        svg = os.path.join(out, f"app-{pid}.svg")
        open(svg, "w").write(app_icon_svg(pid))
        for px in (1024, 128, 32, 16):
            render(svg, px, os.path.join(out, f"app-{pid}-{px}.png"))
    svg = os.path.join(out, "menubar.svg")
    open(svg, "w").write(menubar_svg().replace("currentColor", "#000000"))
    for px in (16, 32, 64):
        render(svg, px, os.path.join(out, f"menubar-{px}.png"))
    for pid in PALETTES:
        low, p5, median = edge_contrast(pid, out)
        print(f"{pid} 字形外环对比（#FFE9D9 对背景）最低 {low:.2f}  P5 {p5:.2f}  中位 {median:.2f}")
    contact_sheet(out, os.path.join(HERE, "compare.png"))

    if "--final" in sys.argv:
        pid = sys.argv[sys.argv.index("--final") + 1]
        design = os.path.join(REPO, "design")
        icons = os.path.join(design, "icons")
        os.makedirs(icons, exist_ok=True)
        # 品牌标志
        open(os.path.join(design, "logo.svg"), "w").write(square_logo_svg(pid, dark=False))
        open(os.path.join(design, "logo-dark.svg"), "w").write(square_logo_svg(pid, dark=True))
        open(os.path.join(design, "logo-lockup.svg"), "w").write(lockup_svg(pid, dark=False))
        open(os.path.join(design, "logo-lockup-dark.svg"), "w").write(lockup_svg(pid, dark=True))
        # macOS：App 图标（Dock / Finder / DMG 卷）与菜单栏 / 光标旁输入源模板图，由 apple/macos/Scripts/make-app-icon.sh 导出
        open(os.path.join(design, "logo-app-icon.svg"), "w").write(app_icon_svg(pid, shape="macos"))
        open(os.path.join(design, "logo-menubar.svg"), "w").write(menubar_svg())
        # 其他平台源图，由 design/export-icons.py 导出到各平台资源目录
        sources = {
            "ios-app-icon.svg": app_icon_svg(pid, shape="square"),
            "desktop-app-icon.svg": app_icon_svg(pid, shape="desktop"),
            "android-background.svg": android_background_svg(pid),
            "android-foreground.svg": android_foreground_svg(pid),
            "android-monochrome.xml": android_monochrome_vector(),
            "android-ime-subtype.xml": ime_subtype_vector(),
            "linux-symbolic.svg": linux_symbolic_svg(),
        }
        for name, text in sources.items():
            open(os.path.join(icons, name), "w").write(text)
        print("已写入 design/ 正式 SVG 与 design/icons/ 平台源图")


if __name__ == "__main__":
    main()
