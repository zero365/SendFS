"""Generate SendFS icon — circular, 4-fold symmetric.
Design: circle in teal gradient + 4 arrows radiating from a central hub
(north/south/east/west) — symmetric under 90deg rotation, evokes
multi-directional data transfer.
"""
from PIL import Image, ImageDraw
import math
import os

OUT_DIR = r'D:/AI/fsend/localsend/app/assets/img'
WIN_DIR = r'D:/AI/fsend/localsend/app/windows/runner/resources'

COL_BG_TOP = (38, 198, 218)      # cyan-400
COL_BG_BOT = (0, 121, 140)       # cyan-800
COL_WHITE = (255, 255, 255, 255)
COL_WHITE_DIM = (255, 255, 255, 200)


def make_canvas(size: int) -> Image.Image:
    img = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    grad = Image.new('RGBA', (size, size), 0)
    for y in range(size):
        t = y / max(size - 1, 1)
        r = int(COL_BG_TOP[0] * (1 - t) + COL_BG_BOT[0] * t)
        g = int(COL_BG_TOP[1] * (1 - t) + COL_BG_BOT[1] * t)
        b = int(COL_BG_TOP[2] * (1 - t) + COL_BG_BOT[2] * t)
        ImageDraw.Draw(grad).line([(0, y), (size, y)], fill=(r, g, b, 255))
    mask = Image.new('L', (size, size), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, size, size), fill=255)
    img.paste(grad, (0, 0), mask)
    return img


def draw_arrow(img: Image.Image, angle_deg: float):
    """One arrow pointing outward from center along the given angle.
    angle 0 deg = right (east); rotates counterclockwise."""
    size = img.size[0]
    cx, cy = size / 2, size / 2
    a = math.radians(angle_deg)

    # Arrow geometry (in local space along +X direction from origin)
    inner_r = size * 0.10   # inner edge (away from center hub)
    outer_r = size * 0.36   # arrow tip distance from center
    shaft_h = size * 0.08
    head_w = size * 0.20
    head_h = size * 0.20

    # Points of arrow (local +X axis), then rotated
    local_pts = [
        ( inner_r,            -shaft_h / 2),  # 0 shaft back-bottom
        ( outer_r - head_w,   -shaft_h / 2),  # 1 head base bottom
        ( outer_r - head_w,   -head_h / 2),   # 2 head wing bottom
        ( outer_r,             0),            # 3 tip
        ( outer_r - head_w,    head_h / 2),   # 4 head wing top
        ( outer_r - head_w,    shaft_h / 2),  # 5 head base top
        ( inner_r,             shaft_h / 2),  # 6 shaft back-top
    ]
    cos_a, sin_a = math.cos(a), math.sin(a)
    world = [
        (cx + x * cos_a - y * sin_a, cy + x * sin_a + y * cos_a)
        for (x, y) in local_pts
    ]
    ImageDraw.Draw(img, 'RGBA').polygon(world, fill=COL_WHITE)


def make_icon(size: int) -> Image.Image:
    img = make_canvas(size)
    # Inner soft ring (subtle depth)
    d = ImageDraw.Draw(img, 'RGBA')
    pad = int(size * 0.06)
    d.ellipse((pad, pad, size - pad, size - pad),
              outline=(255, 255, 255, 38),
              width=max(1, int(size * 0.012)))

    # Four arrows: up, right, down, left (4-fold rotational symmetry)
    for ang in (0, 90, 180, 270):
        draw_arrow(img, ang)

    # Central hub circle for visual anchor
    hub = int(size * 0.10)
    d.ellipse((size / 2 - hub, size / 2 - hub, size / 2 + hub, size / 2 + hub),
              fill=COL_WHITE)
    return img


def mono_recolor(im: Image.Image, color):
    alpha = im.split()[-1]
    solid = Image.new('RGBA', im.size, color)
    transparent = Image.new('RGBA', im.size, (0, 0, 0, 0))
    return Image.composite(solid, transparent, alpha)


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    sizes_png = [32, 64, 128, 256, 512]
    images = {s: make_icon(s) for s in sizes_png}

    images[32].save(os.path.join(OUT_DIR, 'logo-32.png'))
    images[128].save(os.path.join(OUT_DIR, 'logo-128.png'))
    images[256].save(os.path.join(OUT_DIR, 'logo-256.png'))
    images[512].save(os.path.join(OUT_DIR, 'logo-512.png'))

    mono_recolor(images[32], (255, 255, 255, 255)).save(os.path.join(OUT_DIR, 'logo-32-white.png'))
    mono_recolor(images[32], (0, 0, 0, 255)).save(os.path.join(OUT_DIR, 'logo-32-black.png'))
    mono_recolor(images[512], (255, 255, 255, 255)).save(os.path.join(OUT_DIR, 'logo-512-white.png'))

    ico_sizes = [(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    images[256].save(os.path.join(OUT_DIR, 'logo.ico'), format='ICO', sizes=ico_sizes)

    os.makedirs(WIN_DIR, exist_ok=True)
    images[256].save(os.path.join(WIN_DIR, 'app_icon.ico'), format='ICO', sizes=ico_sizes)

    print('done')


if __name__ == '__main__':
    main()
