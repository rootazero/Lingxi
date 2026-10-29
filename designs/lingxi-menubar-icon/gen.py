# 生成菜单栏图标候选：同一犀牛头剪影，裸形 / 圆角徽章镂空两种。
import re
GLYPH = "M3.6 19.6 L3.6 12.8 Q3.6 9.6 6.2 8.2 L7.2 3.8 L8.6 3.8 L10.2 7.8 L12.4 8.6 L14 5.4 L15.4 9.6 L16 9.9 Q18.4 7.6 20.6 3.6 Q22.2 8.6 21 12.6 Q21.6 14.8 20 16.4 Q16.6 18.4 13 17.8 L11.6 19.6 Z"
EYE = (12.4, 12.2, 1.35)  # cx, cy, r

def tf(path, s, dx, dy):
    out, nums = [], re.findall(r"[MLQZ]|-?[\d.]+", path)
    i = 0
    for t in nums:
        if t in "MLQZ": out.append(t); continue
        v = float(t); out.append(f"{(v*s+dx) if i%2==0 else (v*s+dy):.2f}"); i += 1
    return " ".join(out)

def circle(cx, cy, r):  # 两段弧组成的闭合圆，便于 evenodd
    return f"M{cx-r:.2f} {cy:.2f} a{r:.2f} {r:.2f} 0 1 0 {2*r:.2f} 0 a{r:.2f} {r:.2f} 0 1 0 {-2*r:.2f} 0 Z"

def glyph(s, dx, dy):
    cx, cy, r = EYE
    return tf(GLYPH, s, dx, dy) + " " + circle(cx*s+dx, cy*s+dy, r*s)

def rrect(x, y, w, h, r):
    return (f"M{x+r} {y} H{x+w-r} A{r} {r} 0 0 1 {x+w} {y+r} V{y+h-r} A{r} {r} 0 0 1 {x+w-r} {y+h} "
            f"H{x+r} A{r} {r} 0 0 1 {x} {y+h-r} V{y+r} A{r} {r} 0 0 1 {x+r} {y} Z")

def svg(d, note):
    return (f'<!-- {note} -->\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">\n'
            f'  <path fill="currentColor" fill-rule="evenodd" d="{d}"/>\n</svg>\n')

# 裸形：剪影 bbox x 4–21.2 / y 4.2–19.5，整体平移居中
open("option-b-silhouette.svg", "w").write(svg(glyph(1.0, -0.4, 0.3), "Lingxi 菜单栏 · 候选 B：独立犀牛头剪影"))
# 徽章：与系统输入源图标同构的满幅圆角方块（16pt 下圆角≈2.5pt），剪影镂空
s = 0.92
gx, gy = 12 - (3.6 + 21.6) / 2 * s, 12.3 - (3.6 + 19.6) / 2 * s
open("option-a-badge.svg", "w").write(svg(rrect(0, 0, 24, 24, 3.75) + " " + glyph(s, gx, gy),
                                         "Lingxi 菜单栏 · 候选 A：系统输入源徽章 + 犀牛镂空"))
