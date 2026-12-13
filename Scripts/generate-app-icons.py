#!/usr/bin/env python3
"""Generate crisp, flat, Apple HIG minimalist 1024x1024 app icons (opaque RGB, 4x supersampled)."""

from __future__ import annotations

import math
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent / "CompanionApp" / "Assets.xcassets"

# (folder_name, filename, top_rgb, bottom_rgb, arc_left_rgb, arc_right_rgb, star_rgb)
ICON_SPECS = [
    (
        "AppIcon.appiconset",
        "AppIcon-1024.png",
        (14, 34, 78),
        (36, 122, 255),
        (255, 255, 255),
        (158, 224, 255),
        (255, 255, 255),
    ),
    (
        "AppIcon-Minimal.appiconset",
        "AppIcon-Minimal-1024.png",
        (246, 248, 253),
        (228, 236, 249),
        (16, 24, 42),
        (0, 122, 255),
        (0, 122, 255),
    ),
    (
        "AppIcon-Starlight.appiconset",
        "AppIcon-Starlight-1024.png",
        (11, 14, 24),
        (25, 34, 58),
        (242, 247, 255),
        (100, 210, 255),
        (255, 255, 255),
    ),
    (
        "AppIcon-StarlightGlow.appiconset",
        "AppIcon-StarlightGlow-1024.png",
        (38, 28, 86),
        (94, 92, 230),
        (255, 255, 255),
        (182, 216, 255),
        (255, 255, 255),
    ),
    (
        "AppIcon-WarmPaper.appiconset",
        "AppIcon-WarmPaper-1024.png",
        (245, 242, 235),
        (232, 226, 214),
        (32, 42, 54),
        (72, 124, 168),
        (32, 42, 54),
    ),
    (
        "AppIcon-Blossom.appiconset",
        "AppIcon-Blossom-1024.png",
        (252, 236, 242),
        (245, 206, 222),
        (194, 58, 108),
        (255, 255, 255),
        (194, 58, 108),
    ),
    (
        "AppIcon-Terracotta.appiconset",
        "AppIcon-Terracotta-1024.png",
        (54, 34, 30),
        (198, 104, 72),
        (255, 248, 242),
        (255, 212, 174),
        (255, 255, 255),
    ),
    (
        "AppIcon-ClassicCompanion.appiconset",
        "AppIcon-ClassicCompanion-1024.png",
        (16, 56, 52),
        (46, 152, 128),
        (244, 255, 251),
        (166, 240, 218),
        (255, 255, 255),
    ),
    (
        "AppIcon-KazusaCompanion.appiconset",
        "AppIcon-KazusaCompanion-1024.png",
        (22, 32, 68),
        (76, 114, 198),
        (245, 249, 255),
        (184, 214, 255),
        (255, 255, 255),
    ),
]


def lerp(a: float, b: float, t: float) -> int:
    return max(0, min(255, int(round(a + (b - a) * t))))


def make_gradient(size: int, top: tuple[int, int, int], bottom: tuple[int, int, int]) -> Image.Image:
    # Fast diagonal linear gradient via 1D ramp rotated/composited or row-wise smooth interpolation
    base = Image.new("RGB", (size, size))
    px = base.load()
    # Smooth diagonal gradient from top-left to bottom-right
    inv = 1.0 / (2.0 * (size - 1))
    # Build small 256x256 gradient and resize smoothly for speed + perfect smoothness
    small = Image.new("RGB", (256, 256))
    spx = small.load()
    for y in range(256):
        for x in range(256):
            t = (0.35 * x + 0.65 * y) / 255.0
            # Subtle S-curve for Apple-style richness
            t = t * t * (3.0 - 2.0 * t)
            spx[x, y] = (
                lerp(top[0], bottom[0], t),
                lerp(top[1], bottom[1], t),
                lerp(top[2], bottom[2], t),
            )
    return small.resize((size, size), Image.Resampling.BICUBIC)


def draw_thick_arc(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    radius: float,
    thickness: float,
    start_deg: float,
    end_deg: float,
    color: tuple[int, int, int, int],
) -> None:
    """Draw a smooth flat rounded-cap circular arc using dense overlapping circles."""
    steps = max(120, int(abs(end_deg - start_deg) * 3))
    r_dot = thickness / 2.0
    for i in range(steps + 1):
        ang = math.radians(start_deg + (end_deg - start_deg) * (i / steps))
        px = cx + radius * math.cos(ang)
        py = cy + radius * math.sin(ang)
        draw.ellipse((px - r_dot, py - r_dot, px + r_dot, py + r_dot), fill=color)


def draw_four_point_star(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    outer_r: float,
    inner_r: float,
    color: tuple[int, int, int, int],
) -> None:
    """Draw a crisp Apple-style 4-point star with smooth concave curves."""
    pts = []
    n = 160
    for i in range(n):
        theta = 2.0 * math.pi * i / n
        # Astroid-blended diamond curve for clean Apple sparkle geometry
        ca = abs(math.cos(theta))
        sa = abs(math.sin(theta))
        # Superellipse exponent < 1 gives crisp star points
        p = 0.56
        denom = (ca ** p + sa ** p) ** (1.0 / p)
        r = outer_r / max(denom, 1e-6)
        # Clamp near center to inner_r floor
        pts.append((cx + r * math.cos(theta), cy + r * math.sin(theta)))
    draw.polygon(pts, fill=color)


def render_icon(
    top: tuple[int, int, int],
    bottom: tuple[int, int, int],
    arc_left: tuple[int, int, int],
    arc_right: tuple[int, int, int],
    star: tuple[int, int, int],
) -> Image.Image:
    # 2x supersampling (2048 -> 1024) for razor-sharp anti-aliasing & fast execution
    S = 2048
    img = make_gradient(S, top, bottom).convert("RGBA")
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    cx, cy = S * 0.5, S * 0.5

    # Subtle flat geometric outer aura ring (ultra-clean Apple Precision aesthetic)
    ring_color = (*arc_right, 44)
    ring_r = S * 0.375
    ring_w = S * 0.012
    d.ellipse(
        (cx - ring_r, cy - ring_r, cx + ring_r, cy + ring_r),
        outline=ring_color,
        width=int(ring_w),
    )

    # Interlocking companion rings (two flat, balanced, modern arcs meeting in harmony)
    offset = S * 0.112
    arc_r = S * 0.215
    thick = S * 0.072

    # Left arc (representing user / warm embrace)
    draw_thick_arc(
        d,
        cx - offset,
        cy,
        arc_r,
        thick,
        start_deg=42,
        end_deg=318,
        color=(*arc_left, 255),
    )

    # Right arc (representing companion / luminous reply)
    draw_thick_arc(
        d,
        cx + offset,
        cy,
        arc_r,
        thick,
        start_deg=222,
        end_deg=498,
        color=(*arc_right, 245),
    )

    # Center nexus 4-point star (clean flat sparkle where the two worlds meet)
    draw_four_point_star(
        d,
        cx,
        cy,
        outer_r=S * 0.125,
        inner_r=S * 0.032,
        color=(*star, 255),
    )

    # Tiny companion satellite dot at top-right of nexus for dynamic balance
    dot_x = cx + S * 0.165
    dot_y = cy - S * 0.195
    dot_r = S * 0.024
    d.ellipse((dot_x - dot_r, dot_y - dot_r, dot_x + dot_r, dot_y + dot_r), fill=(*star, 235))

    out = Image.alpha_composite(img, layer).convert("RGB")
    return out.resize((1024, 1024), Image.Resampling.LANCZOS)


def main() -> None:
    for folder, filename, top, bottom, arc_l, arc_r, star in ICON_SPECS:
        target = ROOT / folder / filename
        target.parent.mkdir(parents=True, exist_ok=True)
        icon = render_icon(top, bottom, arc_l, arc_r, star)
        icon.save(target, format="PNG", optimize=True)
        print(f"OK {target.relative_to(ROOT)} ({icon.size}, mode={icon.mode})")


if __name__ == "__main__":
    main()
