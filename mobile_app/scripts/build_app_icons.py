#!/usr/bin/env python3
"""Write the Android launcher icons from the LOCUS mark.

The mark itself is defined once, in the web app's favicon generator, and
imported here. Two copies of the geometry would mean the phone and the browser
could quietly stop showing the same logo, and the only way anyone would notice
is by holding them side by side.

What this writes, and why each one:

  mipmap-anydpi-v26/ic_launcher.xml   The adaptive icon. Every Android since
                                      Oreo -- which is every Galaxy in use --
                                      masks the launcher icon to whatever
                                      shape the skin wants, a squircle on One
                                      UI. Ship only a legacy PNG and the
                                      launcher shrinks it inside a white blob
                                      instead, which is what the app has been
                                      doing.
  values/ic_launcher_background.xml   The teal, as a colour rather than a
                                      bitmap: the background layer is only
                                      ever a flat fill, so a PNG of it would
                                      be five files of nothing.
  mipmap-*/ic_launcher_foreground.png The white pin, on the 108dp canvas the
                                      adaptive format expects, sized to stay
                                      inside the 66dp the mask is guaranteed
                                      not to clip.
  mipmap-*/ic_launcher_monochrome.png The same pin for Android 13's themed
                                      icons, where the system recolours it to
                                      the wallpaper palette.
  mipmap-*/ic_launcher.png            The whole tile, for anything older than
                                      Oreo, which gets no masking and so needs
                                      the rounded corners baked in.

    python scripts/build_app_icons.py
"""
from __future__ import annotations

import os
import sys

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
MOBILE = os.path.dirname(HERE)
REPO = os.path.dirname(MOBILE)
RES = os.path.join(MOBILE, 'android', 'app', 'src', 'main', 'res')

# One mark, one definition. See the module docstring.
sys.path.insert(0, os.path.join(REPO, 'web_app', 'frontend', 'scripts'))
from build_favicon import (                                   # noqa: E402
    INK, PIN_PAD, TILE, TILE_RADIUS, bounds, field, grid, rounded_square,
)

# Android's five buckets, as multiples of mdpi.
DENSITIES = {'mdpi': 1.0, 'hdpi': 1.5, 'xhdpi': 2.0, 'xxhdpi': 3.0, 'xxxhdpi': 4.0}

LEGACY_DP = 48       # the pre-Oreo launcher icon
ADAPTIVE_DP = 108    # the adaptive canvas; the mask keeps the middle 66

# How tall the pin stands on the 108dp foreground. The mask is only guaranteed
# to spare the central 66dp circle, and a shape taller than that can be cut on
# a round-masked launcher -- so the pin is sized to sit inside it rather than
# to fill the canvas.
PIN_ON_FOREGROUND = 62 / ADAPTIVE_DP


def pin_coverage(n: int, pin_fraction: float) -> np.ndarray:
    """The mark's alpha on an n-by-n canvas, at the given fraction of it.

    pin_fraction is of the pin's own bounding square, so it means the same
    thing whatever n is.
    """
    _, _, pin_side = bounds()
    side = pin_side / pin_fraction
    px, py, _ = bounds()
    ox = px - (side - pin_side) / 2
    oy = py - (side - pin_side) / 2
    scale = n / side
    X, Y = grid(n, n, scale, ox, oy)
    return np.clip(0.5 - field(X, Y) * scale, 0.0, 1.0)


def rgba(colour, alpha: np.ndarray) -> Image.Image:
    out = np.empty(alpha.shape + (4,), dtype=np.uint8)
    out[:, :, 0:3] = colour
    out[:, :, 3] = (alpha * 255).round().astype(np.uint8)
    return Image.fromarray(out)


def write(path: str, image: Image.Image) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    image.save(path)


def main() -> None:
    if not os.path.isdir(RES):
        raise SystemExit(f'no Android res directory at {RES}')

    # The pin fills the same fraction of the legacy tile as it does of the
    # favicon, so the two read as the same icon at a glance.
    legacy_fraction = 1.0 / (1 + 2 * PIN_PAD)

    for bucket, factor in DENSITIES.items():
        folder = os.path.join(RES, f'mipmap-{bucket}')

        # ── Legacy: the whole tile, corners and all ──────────────────────
        n = int(round(LEGACY_DP * factor))
        pin = pin_coverage(n, legacy_fraction)[:, :, None]
        tile = np.empty((n, n, 4), dtype=np.uint8)
        tile[:, :, 0:3] = (np.array(TILE) * (1 - pin) + np.array(INK) * pin).round()
        tile[:, :, 3] = (rounded_square(n, TILE_RADIUS) * 255).round()
        write(os.path.join(folder, 'ic_launcher.png'), Image.fromarray(tile))

        # ── Adaptive: the pin alone, on the 108dp canvas ─────────────────
        # No rounding and no ground here on purpose: the background layer
        # supplies the teal and the launcher supplies the shape.
        m = int(round(ADAPTIVE_DP * factor))
        alpha = pin_coverage(m, PIN_ON_FOREGROUND)
        write(os.path.join(folder, 'ic_launcher_foreground.png'), rgba(INK, alpha))
        write(os.path.join(folder, 'ic_launcher_monochrome.png'), rgba(INK, alpha))

        print(f'  {bucket:<8} tile {n}x{n}, foreground {m}x{m}')

    colour = '#%02x%02x%02x' % TILE
    with open(os.path.join(RES, 'values', 'ic_launcher_background.xml'),
              'w', encoding='utf-8') as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n'
                '<resources>\n'
                f'    <color name="ic_launcher_background">{colour}</color>\n'
                '</resources>\n')

    anydpi = os.path.join(RES, 'mipmap-anydpi-v26')
    os.makedirs(anydpi, exist_ok=True)
    adaptive = ('<?xml version="1.0" encoding="utf-8"?>\n'
                '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
                '    <background android:drawable="@color/ic_launcher_background"/>\n'
                '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
                '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>\n'
                '</adaptive-icon>\n')
    # Only ic_launcher. A round variant would need android:roundIcon in the
    # manifest, and that must resolve on API 21-25 too -- where there is no
    # adaptive icon and so no ic_launcher_round.png to fall back to.
    with open(os.path.join(anydpi, 'ic_launcher.xml'), 'w', encoding='utf-8') as f:
        f.write(adaptive)

    print(f'  background {colour}, adaptive icon written for API 26+')


if __name__ == '__main__':
    main()
