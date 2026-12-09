#!/usr/bin/env python3
"""gen_android_icons.py —— 从源图生成 Android 各密度图标 + 自适应图标。

⭐ **为什么要有这个脚本**(2026-12-09):
    原生 Flutter 模板只有一张 `ic_launcher.png` × 5 密度,
    **没有自适应图标** ⇒ Android 8+ 会把它套进系统遮罩里裁切,
    结果就是"图标看着不对劲"(用户反馈:要改各种图标)。

⚠️ **自适应图标规范**(Android):
    · 画布 108dp × 108dp
    · **安全区 = 中间 72dp × 72dp**(占 66.7%)⇒ 超出就会被各种遮罩裁掉
    · 背景层: 铺满整个 108dp(会被遮罩裁,没关系)
    · 前景层: 图形必须在 72dp 安全区内

⭐ **源图分析**(herald-icon.png, 256×256 RGBA):
    · 黑底圆角方块,占 80.5%(x[25..230] y[25..230]),四角透明
    · 白色神经网络图形 + 中间脑纹,占 73%(x[35..221] y[37..223])
    ⇒ 所以:黑底板 → **背景层**(铺满);白色图形 → **前景层**(缩进安全区)

用法:
    python3 tool/gen_android_icons.py <源图.png> [输出res目录]
默认源图: ~/图片/herald-icon.png
默认输出: android/app/src/main/res
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
from PIL import Image

# ── 各密度的 legacy 图标尺寸(px)—— 与 Flutter 模板一致 ──
LEGACY_SIZES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}

# ── 自适应图标各密度 ──
#   前景/背景/常规 都是 108dp 画布 ⇒ px = 108dp × density
ADAPTIVE_SIZES = {
    "mipmap-mdpi": 108,
    "mipmap-hdpi": 162,
    "mipmap-xhdpi": 216,
    "mipmap-xxhdpi": 324,
    "mipmap-xxxhdpi": 432,
}

#: 图形在 108dp 画布里占多少(必须在 72dp 安全区内 ⇒ ≤ 66.7%)
#: 取 64% ⇒ 图形实际 69dp,四周留 19dp 余量 ⇒ 各种遮罩下都不被裁
GLYPH_RATIO = 0.64

#: 背景色(源图的黑底)
BG_COLOR = (0, 0, 0, 255)


def split_layers(src: Image.Image) -> tuple[Image.Image, Image.Image]:
    """把源图拆成 (白色图形层, 黑底板层)。

    源图是"黑底圆角方块 + 白色线条图形"叠在一张 256×256 RGBA 上。
    ⇒ 白色图形 = 高亮度像素;黑底板 = 深色像素。

    返回:
        (glyph, plate) —— 两个都是 RGBA、跟源图同尺寸
    """
    arr = np.array(src.convert("RGBA"))
    alpha = arr[:, :, 3]
    rgb = arr[:, :, :3].astype(int)

    # 白色图形:三通道都亮(避开抗锯齿的灰边),且不透明
    white_mask = (rgb.min(axis=2) > 110) & (alpha > 100)
    # 黑底板:够暗且不透明
    plate_mask = (rgb.max(axis=2) < 70) & (alpha > 100)

    glyph = np.zeros_like(arr)
    glyph[white_mask] = [255, 255, 255, 255]

    plate = np.zeros_like(arr)
    plate[plate_mask] = list(BG_COLOR)

    return (
        Image.fromarray(glyph, mode="RGBA"),
        Image.fromarray(plate, mode="RGBA"),
    )


def circle_side(im: Image.Image) -> int:
    """内容包围盒的最大边长。"""
    bbox = im.getbbox()
    if bbox is None:
        return 0
    return max(bbox[2] - bbox[0], bbox[3] - bbox[1])


def make_adaptive(glyph: Image.Image, size: int) -> Image.Image:
    """生成 108dp 画布的前景层:图形缩到 GLYPH_RATIO 居中。"""
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bbox = glyph.getbbox()
    if bbox is None:
        return canvas
    cropped = glyph.crop(bbox)
    side = max(cropped.size)
    target = int(size * GLYPH_RATIO)
    scaled = cropped.resize((target, target), Image.LANCZOS)
    off = (size - target) // 2
    canvas.paste(scaled, (off, off), scaled)
    return canvas


def make_legacy(src: Image.Image, size: int) -> Image.Image:
    """生成 Android 7 及以下的方形图标(圆角黑底 + 白图形)。

    ⚠️ **顺序很重要**:圆角遮罩必须在**合成之后**再套,
       否则 `paste(im, (0,0), im)` 会把源图自带的透明角又带回来
       ⇒ 遮罩形同虚设(实测:角点 alpha 变成 255,圆角全丢)。
    """
    from PIL import ImageDraw

    # ① 先把黑底板铺满(不透明)
    out = Image.new("RGBA", (size, size), BG_COLOR)
    # ② 白色图形叠上去
    glyph, _ = split_layers(src)
    bbox = glyph.getbbox()
    if bbox is not None:
        cropped = glyph.crop(bbox)
        # 图形占 80%(比自适应层大一点 ⇒ legacy 图标看着更饱满)
        target = int(size * 0.80)
        scaled = cropped.resize((target, target), Image.LANCZOS)
        off = (size - target) // 2
        out.paste(scaled, (off, off), scaled)

    # ③ 最后套圆角遮罩
    mask = Image.new("L", (size, size), 0)
    radius = int(size * 0.22)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, size - 1, size - 1), radius=radius, fill=255
    )
    out.putalpha(mask)
    return out


def main() -> int:
    src_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.home() / "图片/herald-icon.png"
    res_dir = (
        Path(sys.argv[2])
        if len(sys.argv) > 2
        else Path(__file__).resolve().parent.parent / "android/app/src/main/res"
    )

    if not src_path.exists():
        print(f"❌ 找不到源图:{src_path}", file=sys.stderr)
        return 1

    src = Image.open(src_path)
    print(f"源图:{src_path} ({src.size[0]}×{src.size[1]} {src.mode})")

    glyph, plate = split_layers(src)
    print(f"  白色图形 bbox={glyph.getbbox()}")
    print(f"  黑底板 bbox={plate.getbbox()}")

    # ── legacy 图标(Android 7-)──
    #   ⚠️ **只有 legacy 才叫 `ic_launcher.png`**;
    #   Android 8+ 会优先用 `mipmap-anydpi-v26/ic_launcher.xml`(自适应)
    #   ⇒ 若这里也写一份 108dp 的 `ic_launcher.png`,会把 legacy 覆盖掉
    #     (实测踩过:mdpi 的 ic_launcher.png 变成 108 而不是 48)
    for folder, size in LEGACY_SIZES.items():
        d = res_dir / folder
        d.mkdir(parents=True, exist_ok=True)
        make_legacy(src, size).save(d / "ic_launcher.png")
        print(f"  ✅ {folder}/ic_launcher.png ({size}×{size}, legacy)")

    # ── 自适应图标(Android 8+)──
    #   只写前景/背景两层 + anydpi 的 XML 声明
    for folder, size in ADAPTIVE_SIZES.items():
        d = res_dir / folder
        d.mkdir(parents=True, exist_ok=True)
        # 前景层:图形(透明底)
        make_adaptive(glyph, size).save(d / "ic_launcher_foreground.png")
        # 背景层:纯黑铺满
        Image.new("RGBA", (size, size), BG_COLOR).save(d / "ic_launcher_background.png")
        print(f"  ✅ {folder}/ 自适应前景+背景 ({size}×{size})")

    # ── anydpi-v26 的 XML 声明 ──
    anydpi = res_dir / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    xml = """<?xml version="1.0" encoding="utf-8"?>
<!-- ⭐ 自适应图标(Android 8+): 背景铺满 + 前景图形在 72dp 安全区内 -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
"""
    (anydpi / "ic_launcher.xml").write_text(xml, encoding="utf-8")
    print(f"  ✅ mipmap-anydpi-v26/ic_launcher.xml")

    print("\n完成。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
