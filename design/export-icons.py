#!/usr/bin/env python3
"""从 design/icons/ 的平台源图导出 iOS / Windows / Linux / Android 图标资源（离线、可复现）。

macOS 的 AppIcon.icns 与菜单栏模板图由 apple/macos/Scripts/make-app-icon.sh 负责，本脚本不碰。
源图由 designs/lingxi-l-logo/gen.py --final <配色> 生成；改图标请改生成器，再依次运行两个导出脚本。

产物（全部入库）：
  iOS      apple/ios/LingxiApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png
           1024 满幅不透明方形（App Store 拒收带 alpha 的图标），系统负责圆角与各尺寸。
  Windows  nsh/desktop/icon.png（nsh.json "icon"）
  / Linux  nsh package 据此生成：Windows lingxi.exe 内嵌图标（TSF 输入法的语言栏 / 任务栏输入指示器
           通过注册表 IconFile 指向 lingxi.exe 复用它）、Inno Setup 安装器与卸载项图标；
           Linux .desktop 启动器与 hicolor 图标。
  Linux    design/icons/linux/hicolor/：输入法框架（fcitx5 / IBus）状态图标与启动器的标准图标主题目录
           （16–512 位图 + scalable + symbolic）。Linux 宿主尚未落地，届时直接安装此目录。
  Android  platform-only/android/app/src/main/res/：自适应启动图标（前景 / 背景位图 + 单色主题图标）、
           输入法子类型图标；以及 Google Play 512 图标 ic_launcher-playstore.png。

用法：
  python3 design/export-icons.py          # 重新导出并写入
  python3 design/export-icons.py --check  # 只校验入库产物与源图一致，不写文件

依赖 macOS 的 sips 渲染 SVG（ImageIO，渐变与滤镜与浏览器一致；理由见 make-app-icon.sh）与 Pillow。
"""
import io
import os
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

REPO = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
ICONS = os.path.join(REPO, "design", "icons")
ANDROID_RES = os.path.join(REPO, "platform-only", "android", "app", "src", "main", "res")
LINUX_THEME = os.path.join(ICONS, "linux", "hicolor")

# iOS 图标去 alpha 时垫的底色：配色「暮光」最深锚点，与满幅背景左上角一致。
IOS_MATTE = (0x25, 0x13, 0x36)
# Android 自适应图标 108dp 画布在各密度下的像素边长。
ANDROID_DENSITIES = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
LINUX_SIZES = (16, 22, 24, 32, 48, 64, 128, 256, 512)

ADAPTIVE_ICON_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Lingxi 自适应启动图标。由 design/export-icons.py 生成。 -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />
</adaptive-icon>
"""


def render(svg, px, workdir):
    """sips 渲染 SVG，再经 Pillow 重存：去掉 sips 写入的元数据，保证同一源图产物逐字节一致。"""
    raw = os.path.join(workdir, f"render-{os.path.basename(svg)}-{px}.png")
    subprocess.run(["sips", "-s", "format", "png", "-Z", str(px), svg, "--out", raw],
                   check=True, capture_output=True)
    image = Image.open(raw).convert("RGBA")
    if image.size != (px, px):
        sys.exit(f"error: {svg} 渲染尺寸 {image.size} ≠ {px}×{px}")
    return image


def png_bytes(image):
    buffer = io.BytesIO()
    image.save(buffer, format="PNG", optimize=True)
    return buffer.getvalue()


def build(workdir):
    """返回 {仓库相对路径: 文件字节}。"""
    source = lambda name: os.path.join(ICONS, name)  # noqa: E731
    outputs = {}

    ios = Image.new("RGBA", (1024, 1024), IOS_MATTE + (255,))
    ios.alpha_composite(render(source("ios-app-icon.svg"), 1024, workdir))
    outputs["apple/ios/LingxiApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png"] = png_bytes(ios.convert("RGB"))

    desktop_svg = source("desktop-app-icon.svg")
    outputs["nsh/desktop/icon.png"] = png_bytes(render(desktop_svg, 1024, workdir))

    theme = os.path.relpath(LINUX_THEME, REPO)
    for px in LINUX_SIZES:
        outputs[f"{theme}/{px}x{px}/apps/lingxi.png"] = png_bytes(render(desktop_svg, px, workdir))
    outputs[f"{theme}/scalable/apps/lingxi.svg"] = open(desktop_svg, "rb").read()
    outputs[f"{theme}/symbolic/apps/lingxi-symbolic.svg"] = open(source("linux-symbolic.svg"), "rb").read()

    res = os.path.relpath(ANDROID_RES, REPO)
    for density, px in ANDROID_DENSITIES.items():
        for layer in ("foreground", "background"):
            image = render(source(f"android-{layer}.svg"), px, workdir)
            if layer == "background":
                image = image.convert("RGB")  # 背景层必须不透明
            outputs[f"{res}/mipmap-{density}/ic_launcher_{layer}.png"] = png_bytes(image)
    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        outputs[f"{res}/mipmap-anydpi-v26/{name}"] = ADAPTIVE_ICON_XML.encode()
    outputs[f"{res}/drawable/ic_launcher_monochrome.xml"] = open(source("android-monochrome.xml"), "rb").read()
    outputs[f"{res}/drawable/ic_ime_lingxi.xml"] = open(source("android-ime-subtype.xml"), "rb").read()

    # Google Play 商店图标：512 满幅方形（Play 统一加圆角遮罩），取自适应图标的可见 72dp 区域。
    layers = render(source("android-background.svg"), 768, workdir)
    layers.alpha_composite(render(source("android-foreground.svg"), 768, workdir))
    playstore = layers.crop((128, 128, 640, 640)).convert("RGB")
    outputs["platform-only/android/app/src/main/ic_launcher-playstore.png"] = png_bytes(playstore)
    return outputs


def main():
    check = "--check" in sys.argv[1:]
    if shutil.which("sips") is None:
        sys.exit("error: 需要 macOS 的 sips 渲染 SVG")
    with tempfile.TemporaryDirectory(prefix="lingxi-icons-") as workdir:
        outputs = build(workdir)
    stale = []
    for relative, data in sorted(outputs.items()):
        path = os.path.join(REPO, relative)
        current = open(path, "rb").read() if os.path.exists(path) else None
        if current == data:
            continue
        if check:
            stale.append(relative)
            continue
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path + ".tmp", "wb") as handle:
            handle.write(data)
        os.replace(path + ".tmp", path)
        print(f"    写入 {relative}")
    if stale:
        for relative in stale:
            print(f"error: {relative} 与 design/icons/ 源图不一致（运行 python3 design/export-icons.py）", file=sys.stderr)
        sys.exit(1)
    print(f"{'校验' if check else '导出'}完成：{len(outputs)} 个文件{'均与源图一致' if check else ''}")


if __name__ == "__main__":
    main()
