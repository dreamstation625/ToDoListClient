"""从 ToDoListCloud 品牌资源重新生成所有客户端图标。

为什么需要这个脚本：图标分布在 6 处（assets/icon、Android legacy mipmap、
Android 自适应前景/背景、Android 通知小图标、Windows .ico、web），
换一次品牌图要手工改 20 多个文件，漏一个就会在某一端显示成旧图。
脚本保证一次全换、尺寸一致。

前置：
  - Python 3 + Pillow（`pip install pillow`）
  - 品牌原画：../ToDoListCloud/assets/brand/todolistcloud-app.png（1024 全出血方块）
            ../ToDoListCloud/web/public/brand/todolistcloud.svg（矢量原稿，本脚本用不到，
            但改品牌时它是源头）
  - 本机 Chrome（把 SVG 渲染成透明位图，用于自适应前景与通知单色图标）。
    Chrome 路径可用 CHROME 环境变量覆盖。

用法（在项目根执行）：
  python tool/gen-icons.py
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
BRAND_PNG = ROOT.parent / "ToDoListCloud" / "assets" / "brand" / "todolistcloud-app.png"
CHROME = os.environ.get(
    "CHROME", r"C:\Program Files\Google\Chrome\Application\chrome.exe"
)

# 自适应图标前景：108dp 画布上品牌云朵缩到 0.75（外圈 72/108 可见区里
# 不会切到云朵边缘）。与 ToDoListCloud 的 todolistcloud.svg 同一组路径。
SVG_FG = """<!doctype html><html><style>html,body{{margin:0;padding:0;background:transparent;overflow:hidden}}svg{{display:block}}</style><body>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="432" height="432">
  <g transform="translate(32 32) scale({scale}) translate(-32 -32)">
    <path fill="#F5FFFC" d="M22.3 47.5C16.2 47.5 11.3 42.7 11.3 36.8c0-5.3 3.9-9.7 9.2-10.5a12.9 12.9 0 0 1 24.2-1.7A11.7 11.7 0 0 1 42 47.5H22.3Z" />
    <path d="m22.8 33.9 6.1 6.1 12.2-12.2" fill="none" stroke="#15584F" stroke-width="5.4" stroke-linecap="round" stroke-linejoin="round" />
  </g>
</svg></body></html>"""

# 通知小图标：白色云朵 + 勾的负形（Android 5.0+ 当 alpha 蒙版用，
# 彩色图会被涂成整块白）。
SVG_NOTIF = """<!doctype html><html><style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}svg{display:block}</style><body>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="432" height="432">
  <defs>
    <mask id="m">
      <rect width="64" height="64" fill="white"/>
      <path d="m22.8 33.9 6.1 6.1 12.2-12.2" fill="none" stroke="black" stroke-width="5.4" stroke-linecap="round" stroke-linejoin="round"/>
    </mask>
  </defs>
  <path fill="#ffffff" mask="url(#m)" d="M22.3 47.5C16.2 47.5 11.3 42.7 11.3 36.8c0-5.3 3.9-9.7 9.2-10.5a12.9 12.9 0 0 1 24.2-1.7A11.7 11.7 0 0 1 42 47.5H22.3Z" />
</svg></body></html>"""

# 自适应图标背景：与 todolistcloud.svg 的 tile 渐变一致。
SVG_BG = """<!doctype html><html><style>html,body{margin:0;padding:0;overflow:hidden}svg{display:block}</style><body>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="432" height="432">
  <defs>
    <linearGradient id="tile" gradientUnits="userSpaceOnUse" x1="5" y1="3" x2="58" y2="64">
      <stop stop-color="#1B7667" />
      <stop offset=".62" stop-color="#104A47" />
      <stop offset="1" stop-color="#0B353B" />
    </linearGradient>
  </defs>
  <rect width="64" height="64" fill="url(#tile)" />
</svg></body></html>"""

# 应用内 BrandMark 用的圆角图块（64 框带 rx=15）。
SVG_MARK = """<!doctype html><html><style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}svg{display:block}</style><body>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="512" height="512" role="img">
  <defs>
    <linearGradient id="tile" gradientUnits="userSpaceOnUse" x1="5" y1="3" x2="58" y2="64">
      <stop stop-color="#1B7667" />
      <stop offset=".62" stop-color="#104A47" />
      <stop offset="1" stop-color="#0B353B" />
    </linearGradient>
    <linearGradient id="cloud" gradientUnits="userSpaceOnUse" x1="32" y1="17" x2="32" y2="48">
      <stop stop-color="#F5FFFC" />
      <stop offset="1" stop-color="#CFF6E7" />
    </linearGradient>
  </defs>
  <rect x="1" y="1" width="62" height="62" rx="15" fill="url(#tile)" />
  <path fill="url(#cloud)" d="M22.3 47.5C16.2 47.5 11.3 42.7 11.3 36.8c0-5.3 3.9-9.7 9.2-10.5a12.9 12.9 0 0 1 24.2-1.7A11.7 11.7 0 0 1 42 47.5H22.3Z" />
  <path d="m22.8 33.9 6.1 6.1 12.2-12.2" fill="none" stroke="#15584F" stroke-width="5.4" stroke-linecap="round" stroke-linejoin="round" />
</svg></body></html>"""


def render_svg(html: str, size: int, out: Path, *, transparent: bool) -> None:
    """把一段 SVG/HTML 用无头 Chrome 渲染成 PNG。"""
    tmp = Path(tempfile.mkdtemp(prefix="tdc-icon-"))
    try:
        page = tmp / "page.html"
        page.write_text(html, encoding="utf-8")
        args = [
            CHROME,
            "--headless=new",
            "--disable-gpu",
            "--hide-scrollbars",
            f"--window-size={size},{size}",
            f"--screenshot={out}",
        ]
        if transparent:
            args.insert(-2, "--default-background-color=00000000")
        subprocess.run(args + [page.as_uri()], check=True, capture_output=True)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    if not BRAND_PNG.exists():
        print(f"找不到品牌原画：{BRAND_PNG}", file=sys.stderr)
        return 1
    if not Path(CHROME).exists():
        print(f"找不到 Chrome：{CHROME}（可用 CHROME 环境变量指定）", file=sys.stderr)
        return 1

    bg1024 = Image.open(BRAND_PNG).convert("RGBA")

    # 1. 主图标（MSIX logo_path）+ Android legacy mipmap
    bg1024.save(ROOT / "assets/icon/app-icon.png")
    for bucket, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        p = ROOT / "android/app/src/main/res" / f"mipmap-{bucket}" / "ic_launcher.png"
        bg1024.resize((px, px), Image.LANCZOS).save(p)

    # 2. 自适应图标前景 / 背景 / 通知小图标
    #    自适应图标画布是 108dp（mdpi 108px → xxxhdpi 432px）；
    #    通知小图标是 24dp（mdpi 24px → xxxhdpi 96px），两套尺寸不同。
    buckets = [("mdpi", 108), ("hdpi", 162), ("xhdpi", 216), ("xxhdpi", 324), ("xxxhdpi", 432)]
    notif_sizes = {"mdpi": 24, "hdpi": 36, "xhdpi": 48, "xxhdpi": 72, "xxxhdpi": 96}
    with tempfile.TemporaryDirectory(prefix="tdc-icon-") as td:
        td = Path(td)
        fg_src = td / "fg.png"
        notif_src = td / "notif.png"
        render_svg(SVG_FG.format(scale=0.75), 432, fg_src, transparent=True)
        render_svg(SVG_NOTIF, 432, notif_src, transparent=True)
        fg = Image.open(fg_src).convert("RGBA")
        notif = Image.open(notif_src).convert("RGBA")
        for name, px in buckets:
            d = ROOT / "android/app/src/main/res" / ("drawable" if name == "mdpi" else f"drawable-{name}")
            d.mkdir(parents=True, exist_ok=True)
            fg.resize((px, px), Image.LANCZOS).save(d / "ic_launcher_foreground.png")
            n = notif.resize((notif_sizes[name], notif_sizes[name]), Image.LANCZOS)
            white = Image.new("RGBA", n.size, (255, 255, 255, 0))
            white.putalpha(n.getchannel("A"))
            white.save(d / "ic_stat_todo.png")

    with tempfile.TemporaryDirectory(prefix="tdc-icon-") as td:
        td = Path(td)
        bgsrc = td / "bg.png"
        render_svg(SVG_BG, 432, bgsrc, transparent=False)
        bg432 = Image.open(bgsrc).convert("RGB")
        for name, px in buckets:
            d = ROOT / "android/app/src/main/res" / ("drawable" if name == "mdpi" else f"drawable-{name}")
            d.mkdir(parents=True, exist_ok=True)
            bg432.resize((px, px), Image.LANCZOS).save(d / "ic_launcher_background.png")

    # 3. 应用内 BrandMark
    (ROOT / "assets/brand").mkdir(parents=True, exist_ok=True)
    render_svg(SVG_MARK, 512, ROOT / "assets/brand/todolistcloud-mark.png", transparent=True)

    # 4. Windows .ico（多尺寸）
    bg1024.resize((256, 256), Image.LANCZOS).save(
        ROOT / "windows/runner/resources/app_icon.ico",
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )

    # 5. web 图标
    bg1024.resize((64, 64), Image.LANCZOS).save(ROOT / "web/favicon.png")
    for fn, px in [("Icon-192.png", 192), ("Icon-512.png", 512)]:
        bg1024.resize((px, px), Image.LANCZOS).save(ROOT / "web/icons" / fn)
    for fn, px in [("Icon-maskable-192.png", 192), ("Icon-maskable-512.png", 512)]:
        canvas = Image.new("RGBA", (px, px), (16, 74, 71, 255))
        inner = bg1024.resize((int(px * 0.8), int(px * 0.8)), Image.LANCZOS)
        canvas.alpha_composite(inner, ((px - inner.width) // 2, (px - inner.height) // 2))
        canvas.save(ROOT / "web/icons" / fn)

    print("图标已全部重新生成。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
