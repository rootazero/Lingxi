"""灵犀 L 字母 logo 生成器（候选 + 定稿共用）。

用法（在本目录运行）：
    python3 gen.py            # 生成全部候选 SVG、PNG 与对比页 compare.png
    python3 gen.py --final B  # 额外把指定候选写入 ../../design/ 的正式 SVG 与 design/icons/ 各平台源图
之后运行 apple/macos/Scripts/make-app-icon.sh（macOS）与 design/export-icons.py（iOS / Windows / Linux / Android）导出位图。

设计要点（详见 design/LOGO-GUIDE.md）：
* 字形是手绘的变体衬线「Li」连字：L 的横笔末端升为小写 i 的竖笔，
  i 的点即「灵犀一点」，平衡 L 天然的左下视觉重量。
* 光学居中：按字形面积质心与外接框中心的折中点对齐画布中心偏上 6/1024。
* 渐变在 OKLab 中插值后再离散成多个 sRGB 色标，避免 sRGB 线性插值的灰浊中段（感知均匀）。
* 菜单栏模板图使用单独绘制的小尺寸字形（光学尺寸）：笔画更均匀、收尾更短、点更大。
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


def oklab_stops(anchors, count=9):
    """anchors: [(offset, hex)]；在相邻锚点间按 OKLab 线性插值，输出 count 个色标。"""
    labs = [(offset, hex_to_oklab(color)) for offset, color in anchors]
    stops = []
    for i in range(count):
        t = i / (count - 1)
        for (o0, c0), (o1, c1) in zip(labs, labs[1:]):
            if o0 <= t <= o1:
                k = (t - o0) / (o1 - o0)
                stops.append((t, oklab_to_hex(tuple(a + (b - a) * k for a, b in zip(c0, c1)))))
                break
    return stops


# ---------------------------------------------------------------- 字形

def circle_path(cx, cy, radius):
    """用四段三次贝塞尔画圆（便于质心计算统一处理 C 指令）。"""
    k = 0.5523 * radius
    return (f"M{cx - radius} {cy} "
            f"C{cx - radius} {cy - k:.2f} {cx - k:.2f} {cy - radius} {cx} {cy - radius} "
            f"C{cx + k:.2f} {cy - radius} {cx + radius} {cy - k:.2f} {cx + radius} {cy} "
            f"C{cx + radius} {cy + k:.2f} {cx + k:.2f} {cy + radius} {cx} {cy + radius} "
            f"C{cx - k:.2f} {cy + radius} {cx - radius} {cy + k:.2f} {cx - radius} {cy} Z")


def li_glyph_path(W, H, F, Wi, Lf, Ti, R, Ri, r, ri, slope, round_top, waist=0, tail=0):
    """「Li」连字：大写 L 的横笔末端升起成小写 i 的竖笔。局部坐标，外接框左上为原点。

    W 竖笔宽、H 帽高、F 横笔厚、Wi i 竖笔宽、Lf 字形右缘、Ti i 竖笔顶（右侧）、
    R/Ri 左下/右下外角圆角、r/ri L 内角/i 内角圆角、slope 斜切起笔每单位宽的落差、round_top 顶部小圆角；
    waist：竖笔中段内收量（收腰、底部外扩的书法笔势，0 为直笔）；
    tail：i 右下收尾向右上翘出的长度（呼应参考图 t 的尾巴，0 为普通圆角），底部略低于基线做超调。
    """
    L_drop, i_drop, t = W * slope, Wi * slope, round_top
    il = Lf - Wi  # i 竖笔左缘
    return " ".join([
        f"M0 {L_drop + t}",
        f"C0 {L_drop + t * 0.4:.2f} {t * 0.4:.2f} {L_drop} {t} {L_drop - t * slope:.2f}",   # L 起笔左上圆角
        f"L{W - t} {t * slope:.2f}",                                                       # L 斜切起笔
        f"C{W - t * 0.4:.2f} 0 {W} {t * 0.4:.2f} {W} {t}",                                 # L 右上圆角
        f"C{W - waist} {H * 0.35:.2f} {W - waist} {H * 0.55:.2f} {W} {H - F - r}",            # L 竖笔右缘（收腰）
        f"C{W} {H - F - r * 0.45:.2f} {W + r * 0.45:.2f} {H - F} {W + r} {H - F}",         # L 内角（笔势流转）
        f"L{il - ri} {H - F}",                                                             # 横笔上缘
        f"C{il - ri * 0.45:.2f} {H - F} {il} {H - F - ri * 0.45:.2f} {il} {H - F - ri}",   # i 内角
        f"C{il + waist * 0.6:.2f} {H - F - ri - 60 * (H / 548):.2f} {il + waist * 0.6:.2f} {Ti + i_drop + t + 40 * (H / 548):.2f} {il} {Ti + i_drop + t}",  # i 竖笔左缘
        f"C{il} {Ti + i_drop + t * 0.4:.2f} {il + t * 0.4:.2f} {Ti + i_drop} {il + t} {Ti + i_drop - t * slope:.2f}",
        f"L{Lf - t} {Ti + t * slope:.2f}",                                                 # i 斜切起笔（与 L 同角度）
        f"C{Lf - t * 0.4:.2f} {Ti} {Lf} {Ti + t * 0.4:.2f} {Lf} {Ti + t}",
        *(i_right_and_tail(Lf, H, Ri, tail, waist, Ti + t)),
        f"L{R} {H}",                                                                       # 基线
        f"C{R * 0.42:.2f} {H} 0 {H - R * 0.42:.2f} 0 {H - R}",                             # 左下外角
        f"C{waist} {H * 0.55:.2f} {waist} {H * 0.35:.2f} 0 {L_drop + t}",                  # L 竖笔左缘（收腰）
        "Z",
    ])


def i_right_and_tail(Lf, H, Ri, tail, waist, top):
    """i 竖笔右缘 + 右下角：tail=0 为普通圆角，否则向右上翘出小尾巴。"""
    u = H / 548  # 以 App 字形为基准的比例单位，菜单栏字形同比缩放
    if tail == 0:
        return [f"C{Lf - waist * 0.6:.2f} {top + 40 * u:.2f} {Lf - waist * 0.6:.2f} {H - 80 * u:.2f} {Lf} {H - Ri}",
                f"C{Lf} {H - Ri * 0.42:.2f} {Lf - Ri * 0.42:.2f} {H} {Lf - Ri} {H}"]
    return [f"C{Lf - waist * 0.6:.2f} {top + 40 * u:.2f} {Lf - waist * 0.6:.2f} {H - 150 * u:.2f} {Lf} {H - 96 * u:.2f}",
            f"C{Lf} {H - 52 * u:.2f} {Lf + tail * 0.42:.2f} {H - 30 * u:.2f} {Lf + tail * 0.86:.2f} {H - 70 * u:.2f}",  # 钩形上缘：下沉后向右上弯起
            f"C{Lf + tail * 0.98:.2f} {H - 82 * u:.2f} {Lf + tail * 1.14:.2f} {H - 78 * u:.2f} {Lf + tail * 1.08:.2f} {H - 62 * u:.2f}",  # 钩尖
            f"C{Lf + tail * 0.86:.2f} {H + 4 * u:.2f} {Lf + tail * 0.2:.2f} {H + 4 * u:.2f} {Lf - 34 * u:.2f} {H}"]  # 钩底：略低于基线（超调）回到横笔底边


# App 图标字形参数（1024 画布）。竖横笔粗细比≈1.5：保留衬线体的笔画对比，又保证 16px 时横笔≥1px。
APP_GLYPH = dict(W=132, H=548, F=88, Wi=96, Lf=412, Ti=214, R=44, Ri=36, r=58, ri=40, slope=0.2, round_top=12,
                 waist=9, tail=84)
# 字形整体缩放：帽高 548×1.07≈586，约占画布 57%，与参考图字母占比相当，且四周留出 ≥200 的安全边距。
APP_SCALE = 1.07
# i 点：直径≈i 竖笔宽×1.12（圆形视觉上比方形笔画显小，需略放大），与竖笔顶留 52 的呼吸距离。
APP_DOT = dict(cx=412 - 96 / 2, cy=214 - 52 - 54, radius=54)


def app_glyph_path():
    return li_glyph_path(**APP_GLYPH)


def app_dot_path():
    return circle_path(**APP_DOT)


# 菜单栏 24 单位画布专用字形（光学尺寸）：笔画对比降到≈1.2，点更大、间隙≥1px@16pt。
MENUBAR_GLYPH = dict(W=3.5, H=14.4, F=2.9, Wi=2.9, Lf=11.9, Ti=5.6, R=1.1, Ri=1.0, r=1.2, ri=0.9,
                     slope=0.2, round_top=0.35)
MENUBAR_DOT = dict(cx=11.9 - 2.9 / 2, cy=5.6 - 1.55 - 1.7, radius=1.7)


def menubar_glyph_path():
    return li_glyph_path(**MENUBAR_GLYPH)


def menubar_dot_path():
    return circle_path(**MENUBAR_DOT)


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
    info = {
        "centroid": (round((centroid[0] - offset) / scale, 2), round((centroid[1] - offset) / scale, 2)),
        "bbox": tuple(round((v - offset) / scale, 2) for v in (xs.min(), ys.min(), xs.max(), ys.max())),
    }
    return (target_x - optical_x, target_y - optical_y), info


def translate_path(path, dx, dy):
    """平移只含绝对 M/L/C/Z 指令的路径（本文件生成的路径都满足）。"""
    out, numbers = [], []
    def flush():
        for k in range(0, len(numbers), 2):
            out.append(f"{numbers[k] + dx:.2f} {numbers[k + 1] + dy:.2f}")
        numbers.clear()
    for tok in path.split():
        if tok[0].isalpha():
            flush()
            out.append(tok[0])
            if tok[1:]:
                numbers.append(float(tok[1:]))
        else:
            numbers.append(float(tok))
    flush()
    return " ".join(out).replace("M ", "M").replace("L ", "L").replace("C ", "C")


# ---------------------------------------------------------------- 候选配色

PALETTES = {
    # id: (名称, 光晕三色：暗角 / 主体光 / 亮核, 高光泛白色)
    "A": ("灵犀青 · 深靛到湖青", [(0, "#14135A"), (0.55, "#2350C8"), (1, "#2BB3C6")], "#7FE3E0"),
    # B 亮核由 #F09A6A 调深为 #E88A60、高光 #FFC9A0→#FFC09A：i 收尾下方字形边缘对比由 2.85 提到 ≥3:1，观感几乎不变。
    "B": ("暮光 · 深梅到杏橙（定稿）", [(0, "#2B1650"), (0.55, "#9A3B7C"), (1, "#E88A60")], "#FFC09A"),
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
    """背景光晕层：深色底 + 主体光 + 亮核 + 高光 + 冷边光。返回 (底色, [(id, 渐变 XML)])。

    光源放在右下（与参考图一致），字形 L 的笔画重量在左下，光晕把视觉重量拉回右侧；
    左上保持最暗，作为字形白色的高对比衬底（图底关系）。
    """
    dark, mid, light = (color for _, color in anchors)
    base = mix_oklab(dark, mid, 0.18)
    layers = [
        # 暗角：左上压暗，衬托白色字形
        ("glow-shade", glow_gradient("glow-shade", 0.00, 0.00, 0.80, dark, 0.80, sharpness=1.8, user_space=user_space)),
        # 主体光：大而柔，从右下向画面中心漫开，奠定整体色温
        ("glow-body", glow_gradient("glow-body", 0.78, 0.86, 1.05, mix_oklab(mid, light, 0.15), 0.90, sharpness=1.9, user_space=user_space)),
        # 亮核：右下角浓缩的光源
        ("glow-core", glow_gradient("glow-core", 0.90, 1.00, 0.66, light, 0.88, sharpness=2.3, user_space=user_space)),
        # 高光：光源最亮处的泛白光晕（bloom）
        ("glow-bloom", glow_gradient("glow-bloom", 0.96, 1.04, 0.38, highlight, 0.62, sharpness=2.6, user_space=user_space)),
        # 冷边光：右上角一抹，给画面纵深，避免右上发闷
        ("glow-rim", glow_gradient("glow-rim", 1.00, 0.00, 0.62, mix_oklab(mid, highlight, 0.30), 0.34, sharpness=2.4, user_space=user_space)),
        # 顶光：上沿中部极淡的泛光，替代原线性光泽，不形成水平分界线
        ("glow-top", glow_gradient("glow-top", 0.45, -0.10, 0.60, "#FFFFFF", 0.10, sharpness=2.0, user_space=user_space)),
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

GLYPH_DEFS = """    <linearGradient id="letter" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFFFFF"/>
      <stop offset="1" stop-color="#EEF2FF"/>
    </linearGradient>
    <filter id="shadow" x="-20%" y="-20%" width="140%" height="140%">
      <feGaussianBlur stdDeviation="16"/>
    </filter>"""


def glyph_layers(paths, dx, dy, scale, shadow_color):
    """白色字形 + 同色相柔和阴影（阴影加强图底分离，渐变浅端也保持轮廓可辨）。"""
    shape = "\n".join(f'    <path d="{p}"/>' for p in paths)
    return f"""  <g transform="translate({dx:.1f} {dy + 18 * scale / APP_SCALE:.1f}) scale({scale:.4f})" fill="{shadow_color}" fill-opacity="0.38" filter="url(#shadow)">
{shape}
  </g>
  <g transform="translate({dx:.1f} {dy:.1f}) scale({scale:.4f})" fill="url(#letter)">
{shape}
  </g>"""


def app_icon_svg(palette_id, with_dot=True, shape="rounded", comment=None):
    name, anchors, glow = PALETTES[palette_id]
    stops = oklab_stops(anchors)
    paths = [app_glyph_path(), app_dot_path()] if with_dot else [app_glyph_path()]
    (lx, ly), _ = optical_offset(paths, 0, 0)  # 局部坐标里的光学中心（取负）
    dx, dy = CANVAS / 2 + lx * APP_SCALE, CANVAS / 2 - 6 + ly * APP_SCALE
    size, corner, drop_shadow = SHAPES[shape]
    scale = size / CANVAS
    origin = (CANVAS - size) / 2
    radius = corner / scale  # 内容按 1024 坐标绘制再整体缩放，缩放后圆角正好为 corner
    base, layers = glow_layers(anchors, glow)
    glow_xml = "\n".join(xml for _, xml in layers)
    glow_rects = "\n".join(f'  <rect width="1024" height="1024" rx="{radius:.1f}" fill="url(#{gid})"/>' for gid, _ in layers)
    content = f"""  <rect width="1024" height="1024" rx="{radius:.1f}" fill="{base}"/>
{glow_rects}
{glyph_layers(paths, dx, dy, APP_SCALE, stops[0][1])}"""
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
    header = comment or f"Lingxi App icon · 变体衬线「Li」连字（i 点即灵犀一点） · 配色 {palette_id} {name} · {SHAPE_NOTES[shape]}"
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
    """前景/单色层的字形位置：可见 72dp 区域内与 iOS/macOS 图标同大同位（字形外接框对角线 < 66dp 安全区）。"""
    paths = [app_glyph_path(), app_dot_path()]
    (lx, ly), _ = optical_offset(paths, 0, 0)
    scale = APP_SCALE * ANDROID_VISIBLE
    return paths, CANVAS / 2 + lx * scale, CANVAS / 2 - 6 * ANDROID_VISIBLE + ly * scale, scale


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
    paths, dx, dy, scale = android_glyph_placement()
    return f"""<!-- Lingxi Android 自适应图标前景层（108dp 画布，透明底）· 配色 {palette_id}。由 designs/lingxi-l-logo/gen.py 生成。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
{GLYPH_DEFS}
  </defs>
{glyph_layers(paths, dx, dy, scale, oklab_stops(anchors)[0][1])}
</svg>
"""


def android_monochrome_vector():
    """单色层（Android 13 主题图标）：与前景同位的纯色字形，VectorDrawable，系统按壁纸取色着色。"""
    paths, dx, dy, scale = android_glyph_placement()
    body = "\n".join(f'        <path android:fillColor="#FF000000" android:pathData="{p}" />' for p in paths)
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
{body}
    </group>
</vector>
"""


def ime_subtype_vector():
    """Android 输入法子类型图标：与 macOS 菜单栏模板图同形（圆角方块镂空「Li」），随主题着色。"""
    path = menubar_svg().split('d="', 1)[1].split('"', 1)[0]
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


def menubar_svg(with_dot=True):
    rect = ("M3.75 0 H20.25 A3.75 3.75 0 0 1 24 3.75 V20.25 A3.75 3.75 0 0 1 20.25 24 "
            "H3.75 A3.75 3.75 0 0 1 0 20.25 V3.75 A3.75 3.75 0 0 1 3.75 0 Z")
    glyph = [menubar_glyph_path()] + ([menubar_dot_path()] if with_dot else [])
    (dx, dy), _ = optical_offset(glyph, 12, 11.85, scale=50)
    parts = [rect] + [translate_path(p, dx, dy) for p in glyph]
    return f"""<!-- Lingxi Logo - Menubar Monochrome Template (24x24 → 16pt) -->
<!-- 与 macOS 系统输入源图标同构：满幅圆角方块（16pt 下圆角 2.5pt）+ 镂空「Li」连字（L 横笔末端升为 i，i 点即「灵犀一点」）。 -->
<!-- 小尺寸专用字形（光学尺寸）：L 竖笔≈2.3px、横笔与 i 竖笔≈1.9px@16pt，i 点直径≈2.3px、与竖笔间隙≈1px，16px 不断笔不糊点。 -->
<!-- fill-rule=evenodd：L 与点从方块镂空。模板图由系统按菜单栏外观着色。 -->
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">
  <path fill="currentColor" fill-rule="evenodd" d="{' '.join(parts)}"/>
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
    """字形外 6–20px 环带上，字形底端颜色 #EEF2FF 对背景的 WCAG 对比度（最低、P5、中位）。

    图形对象的无障碍下限是 3:1（WCAG 1.4.11）；光晕亮核靠近 i 的收尾，必须实测而不是按色标估算。
    """
    from PIL import ImageFilter
    probe_svg = os.path.join(out_dir, f"probe-{palette_id}.svg")
    probe_png = os.path.join(out_dir, f"probe-{palette_id}.png")
    open(probe_svg, "w").write(app_icon_svg(palette_id).replace('fill="url(#letter)"', 'fill="#FF00FF"'))
    render(probe_svg, 1024, probe_png)
    marked = np.asarray(Image.open(probe_png).convert("RGB")).astype(int)
    glyph = (marked[..., 0] > 240) & (marked[..., 1] < 20) & (marked[..., 2] > 240)
    glyph_img = Image.fromarray((glyph * 255).astype(np.uint8))
    outer = np.asarray(glyph_img.filter(ImageFilter.MaxFilter(41))) > 0
    inner = np.asarray(glyph_img.filter(ImageFilter.MaxFilter(13))) > 0
    ring = outer & ~inner
    rgb = np.asarray(Image.open(os.path.join(out_dir, f"app-{palette_id}-1024.png")).convert("RGB")).astype(float) / 255
    linear = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    luminance = linear @ np.array([0.2126, 0.7152, 0.0722])
    ratios = (relative_luminance("#EEF2FF") + 0.05) / (luminance[ring] + 0.05)
    os.remove(probe_svg)
    os.remove(probe_png)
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
        for dot in (True, False):
            tag = f"{pid}{'' if dot else '-nodot'}"
            svg = os.path.join(out, f"app-{tag}.svg")
            open(svg, "w").write(app_icon_svg(pid, dot))
            for px in (1024, 128, 32, 16):
                render(svg, px, os.path.join(out, f"app-{tag}-{px}.png"))
    for dot in (True, False):
        svg = os.path.join(out, f"menubar{'' if dot else '-nodot'}.svg")
        open(svg, "w").write(menubar_svg(dot).replace("currentColor", "#000000"))
        for px in (16, 32, 64):
            render(svg, px, os.path.join(out, f"menubar{'' if dot else '-nodot'}-{px}.png"))
    for pid in PALETTES:
        low, p5, median = edge_contrast(pid, out)
        print(f"{pid} 字形外环对比（#EEF2FF 对背景）最低 {low:.2f}  P5 {p5:.2f}  中位 {median:.2f}")
    contact_sheet(out, os.path.join(HERE, "compare.png"))
    _, info = optical_offset([app_glyph_path(), app_dot_path()], 512, 506)
    print("App 字形+点 质心/外接框（局部坐标）:", info)
    _, info = optical_offset([menubar_glyph_path(), menubar_dot_path()], 12, 11.85, scale=50)
    print("菜单栏字形+点 质心/外接框（局部坐标）:", info)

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
