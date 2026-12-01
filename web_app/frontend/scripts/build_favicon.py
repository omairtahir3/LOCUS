#!/usr/bin/env python3
"""Rebuild the LOCUS tab icon from the brand mark.

Why this is not a resize. public/logo_icon.png is 42x59 pixels of hard-edged
alpha -- two values, 0 and 255, not a single anti-aliased pixel anywhere. Every
curve in it is a staircase, so scaling it to any size shows the steps, which is
the distortion the tab icon had. There is no larger original to scale from.

So the mark is rebuilt instead of resampled. It is drawn from four primitives,
as a signed distance field:

    pin      the teardrop: the convex hull of a big circle and a small one at
             the tip, which is exactly what a map pin is and what gives the
             tip its round
    ring     the circle around the camera, a hole rather than white paint --
             the whole logo is one shape with holes punched in it
    body     the camcorder's rounded rectangle, also a hole
    lens     the wedge on its right, also a hole

A distance field is exact at every scale, so the icon is traced from it as a
vector and rendered from it as a raster, and both are as smooth as the maths.
fit() checks the result against the original bitmap and prints the
disagreement, so a change to the numbers below cannot quietly stop looking
like the logo.

The lens is drawn as a clean wedge rather than copied pixel for pixel. At 42px
the original's lens is four disconnected blobs -- the artwork was mangled by
whatever produced the file, and reproducing that faithfully would only
reproduce the damage.

The pin is then set in white on a teal tile. See the TILE block below for why:
a bare pin cannot fill a square slot, and cannot be visible against both a
light and a dark tab strip.

    python scripts/build_favicon.py     # writes public/favicon.svg and .png
"""
from __future__ import annotations

import os

import numpy as np
from PIL import Image
from skimage.measure import approximate_polygon, find_contours

HERE = os.path.dirname(os.path.abspath(__file__))
PUBLIC = os.path.join(os.path.dirname(HERE), 'public')
SRC = os.path.join(PUBLIC, 'logo_icon.png')

# ── The mark, in the source bitmap's own 42x59 coordinates ────────────────
# Measured off that bitmap: the pin's widest rows are 18-21 and it spans the
# full width there, which fixes the head circle; the ring's hole runs x7-x35
# and y6-y34, which fixes its centre and radius; the camcorder's hole runs
# x12-x25 and y15-y25.
PIN_C, PIN_R = (21.0, 20.0), 21.0          # head circle
PIN_TIP, PIN_TIP_R = (21.0, 58.5), 1.6     # the point, and its round

RING_C, RING_R, RING_W = (21.0, 20.0), 13.8, 1.5

BODY = (12.6, 15.6, 24.6, 25.4)            # x0, y0, x1, y1 of the centreline
BODY_RX, STROKE = 2.0, 1.5
LENS = [(24.6, 17.3), (29.1, 20.5), (24.6, 23.7)]

# Without a margin the canvas is exactly the shape's bounding box, so the
# silhouette touches all four edges, find_contours cuts it there and hands back
# two OPEN arcs instead of one ring -- and closing those with Z draws a chord
# straight down the middle of the pin. Half a pixel of air keeps the contour a
# closed loop, and is invisible at any size a tab icon is drawn.
MARGIN = 0.5

SUPERSAMPLE = 16     # the field is exact; this is the tracing grid
TOLERANCE = 0.012    # path simplification, in mark pixels
PNG_SIZE = 512

# ── The tile ──────────────────────────────────────────────────────────────
# The pin on its own is 42 wide and 61 tall. A tab slot is SQUARE, so a bare
# pin fills 98% of the height and only 68% of the width, and no amount of
# trimming changes that -- the shape is the limit, which is why it read small.
# It also could not be visible against every tab strip: black disappeared on a
# dark one, white disappears on a light one.
#
# A ground solves both at once. The tile fills the slot corner to corner, so
# the icon is as large as the browser allows, and it carries its own contrast,
# so the white pin reads the same whatever colour the tab behind it is.
INK = (255, 255, 255)
TILE = (13, 148, 136)      # --primary, the teal the app's avatars already use
TILE_RADIUS = 0.22         # corner radius, as a fraction of the tile
PIN_PAD = 0.11             # air around the pin, so it is not jammed to the edge


def _d2(ax, ay):
    return ax * ax + ay * ay


def sd_round_cone(X, Y, a, b, r1, r2):
    """Distance to the convex hull of circle (a, r1) and circle (b, r2).

    This is the map-pin shape in one primitive: the head, the two straight
    flanks (which are the circles' common tangents, so they meet the head
    exactly) and the rounded tip. Built as a union of a circle and a triangle
    instead, the flanks would have to be tangent by hand and the tip would be
    a corner.
    """
    bax, bay = b[0] - a[0], b[1] - a[1]
    l2 = _d2(bax, bay)
    rr = r1 - r2
    a2 = l2 - rr * rr
    il2 = 1.0 / l2

    pax, pay = X - a[0], Y - a[1]
    y = pax * bax + pay * bay
    z = y - l2
    x2 = _d2(pax * l2 - bax * y, pay * l2 - bay * y)
    y2, z2 = y * y * l2, z * z * l2

    k = np.sign(rr) * rr * rr * x2
    far = np.sign(z) * a2 * z2 > k
    near = np.sign(y) * a2 * y2 < k

    out = (np.sqrt(np.maximum(x2 * a2 * il2, 0)) + y * rr) * il2 - r1
    out = np.where(near, np.sqrt(x2 + y2) * il2 - r1, out)
    out = np.where(far, np.sqrt(x2 + z2) * il2 - r2, out)
    return out


def sd_round_box(X, Y, box, rx):
    """Distance to a rounded rectangle, negative inside."""
    x0, y0, x1, y1 = box
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    hx, hy = (x1 - x0) / 2 - rx, (y1 - y0) / 2 - rx
    qx = np.abs(X - cx) - hx
    qy = np.abs(Y - cy) - hy
    outside = np.sqrt(np.maximum(qx, 0) ** 2 + np.maximum(qy, 0) ** 2)
    inside = np.minimum(np.maximum(qx, qy), 0)
    return outside + inside - rx


def sd_polyline(X, Y, pts):
    """Distance to an open polyline, for the lens wedge."""
    best = None
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        ex, ey = x1 - x0, y1 - y0
        t = np.clip(((X - x0) * ex + (Y - y0) * ey) / _d2(ex, ey), 0, 1)
        d = np.sqrt(_d2(X - x0 - t * ex, Y - y0 - t * ey))
        best = d if best is None else np.minimum(best, d)
    return best


def field(X, Y):
    """The whole mark: the pin, with three holes cut out of it.

    Subtraction in a distance field is max(shape, -hole), which is why the
    holes are stroked outlines -- abs(d) - w/2 is the ring of material a
    stroke covers.
    """
    pin = sd_round_cone(X, Y, PIN_C, PIN_TIP, PIN_R, PIN_TIP_R)

    ring = np.abs(np.sqrt(_d2(X - RING_C[0], Y - RING_C[1])) - RING_R) - RING_W / 2
    body = np.abs(sd_round_box(X, Y, BODY, BODY_RX)) - STROKE / 2
    lens = sd_polyline(X, Y, LENS) - STROKE / 2

    return np.maximum.reduce([pin, -ring, -body, -lens])


def grid(width, height, scale, ox=0.0, oy=0.0):
    """Pixel centres, in mark coordinates."""
    xs = (np.arange(width) + 0.5) / scale + ox
    ys = (np.arange(height) + 0.5) / scale + oy
    return np.meshgrid(xs, ys)


def bounds():
    """The mark's true extent, which is NOT the source bitmap's extent.

    logo_icon.png is cropped a pixel into the head: its top row is still 12
    pixels wide, so the circle it was cut from reaches above y=0. Laying the
    icon out on the bitmap's 42x59 therefore flattens the top of the pin.
    These are the bounds of the shape itself.
    """
    x0, x1 = PIN_C[0] - PIN_R, PIN_C[0] + PIN_R
    y0, y1 = PIN_C[1] - PIN_R, PIN_TIP[1] + PIN_TIP_R
    side = max(x1 - x0, y1 - y0) + 2 * MARGIN
    return (x0 - MARGIN - (side - 2 * MARGIN - (x1 - x0)) / 2,
            y0 - MARGIN - (side - 2 * MARGIN - (y1 - y0)) / 2,
            side)


def original() -> np.ndarray:
    """The source bitmap's alpha, cropped to the pin.

    logo_icon.png is a careless crop of the wordmark: besides the pin it
    carries a full-height slice of the separator bar at x=53, so cropping to
    the file's own alpha bounding box would drag a stray line into the icon.
    """
    alpha = np.array(Image.open(SRC).convert('RGBA'))[:, :, 3]
    m = (alpha > 127)[:, :45]
    rows, cols = np.where(m.any(axis=1))[0], np.where(m.any(axis=0))[0]
    return m[rows.min():rows.max() + 1, cols.min():cols.max() + 1]


def rounded_square(n: int, radius: float) -> np.ndarray:
    """Coverage of a rounded square filling an n-by-n image.

    Same distance-field trick as the mark itself, so the tile's corners are
    anti-aliased rather than stepped.
    """
    y, x = np.mgrid[0:n, 0:n]
    px, py = x + 0.5, y + 0.5
    r = n * radius
    d = np.sqrt((px - np.clip(px, r, n - r)) ** 2
                + (py - np.clip(py, r, n - r)) ** 2) - r
    return np.clip(0.5 - d, 0.0, 1.0)


def fit(mark: np.ndarray) -> None:
    """How far the rebuilt mark is from the bitmap it was measured off."""
    X, Y = grid(mark.shape[1], mark.shape[0], 1.0)
    mine = field(X, Y) < 0
    agree = (mine == mark).mean()
    union = (mine | mark).sum()
    print(f'  fit: {agree * 100:.1f}% of pixels agree, '
          f'IoU {(mine & mark).sum() / union * 100:.1f}%, '
          f'{(mine != mark).sum()} of {mark.size} differ')


def main() -> None:
    mark = original()
    h, w = mark.shape
    print(f'source mark {w}x{h}')
    fit(mark)

    # The pin's own square, then the tile it is centred on. Padding is taken
    # off the pin's bounding square, so PIN_PAD reads as a fraction of the pin
    # rather than of whatever the tile happens to come out as.
    px, py, pin_side = bounds()
    pad = pin_side * PIN_PAD
    ox, oy, side = px - pad, py - pad, pin_side + 2 * pad

    # ── Vector: trace the field's zero crossing ──────────────────────────
    n = int(round(side * SUPERSAMPLE))
    X, Y = grid(n, n, SUPERSAMPLE, ox, oy)
    fine = field(X, Y)

    rings, points = [], 0
    for contour in find_contours(fine, 0.0):
        # An open contour means the shape ran off the grid, and closing it with
        # Z would draw a chord across the icon rather than trace an edge. That
        # is what MARGIN prevents; this refuses to ship it if it ever stops.
        if not np.allclose(contour[0], contour[-1]):
            raise SystemExit('contour is not closed: the mark is overflowing '
                             'the canvas, so MARGIN is too small')
        poly = approximate_polygon(contour / SUPERSAMPLE, tolerance=TOLERANCE)
        if len(poly) >= 3:
            # find_contours gives (row, column) -- that is (y, x).
            rings.append('M' + 'L'.join(f'{x:.2f},{y:.2f}' for y, x in poly) + 'Z')
            points += len(poly)

    ink = '#%02x%02x%02x' % INK
    tile = '#%02x%02x%02x' % TILE
    box, r = f'{side:.2f}', f'{side * TILE_RADIUS:.2f}'
    # The pin is painted ON the tile rather than cut out of it: a knockout
    # would make the camera and the ring show the tab strip through the icon,
    # and the whole point of the ground is that nothing behind it shows.
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {box} {box}">'
           f'<rect width="{box}" height="{box}" rx="{r}" fill="{tile}"/>'
           f'<path fill="{ink}" fill-rule="evenodd" d="{"".join(rings)}"/></svg>')
    with open(os.path.join(PUBLIC, 'favicon.svg'), 'w', encoding='utf-8') as f:
        f.write(svg)

    # ── Raster: the same field, with coverage from the distance ──────────
    # Safari still will not take an SVG favicon, so it gets this one.
    s_px = PNG_SIZE / side
    Xp, Yp = grid(PNG_SIZE, PNG_SIZE, s_px, ox, oy)
    pin = np.clip(0.5 - field(Xp, Yp) * s_px, 0.0, 1.0)[:, :, None]
    ground = rounded_square(PNG_SIZE, TILE_RADIUS)[:, :, None]

    png = np.empty((PNG_SIZE, PNG_SIZE, 4), dtype=np.uint8)
    png[:, :, 0:3] = (np.array(TILE) * (1 - pin) + np.array(INK) * pin).round()
    png[:, :, 3] = (ground[:, :, 0] * 255).round()
    Image.fromarray(png).save(os.path.join(PUBLIC, 'favicon.png'))

    print(f'  wrote favicon.svg ({len(rings)} contours, {points} points, '
          f'{len(svg)} bytes) and favicon.png ({PNG_SIZE}x{PNG_SIZE})')


if __name__ == '__main__':
    main()
