#!/usr/bin/env python3
"""Draw the contour texture that sits under the dashboard.

Why contours rather than a pattern of dots or a second gradient. LOCUS is a
product about where somebody is: its mark is a map pin, its pages are a day's
worth of places, and the one question the dashboard answers is whether the
person is where they should be. A topographic line is the oldest visual
language for that, and at four percent it reads as paper texture rather than
as a picture -- the ground stops being flat tint without becoming something
anyone has to look at.

The alternative, pushing the ground darker still, was spent: the page ink is
already tuned to the floor at #DCEBE7, and another step down would have put
the semantic text colours under WCAG AA again.

Each ring is a closed loop whose radius wobbles with a few sine harmonics, so
the set reads as nested elevation lines instead of circles. Two fields, offset
and different sizes, keep it from looking regular.

    python scripts/build_ground.py      # writes public/ground-topo.svg
"""
from __future__ import annotations

import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
PUBLIC = os.path.join(os.path.dirname(HERE), 'public')

W, H = 1600, 1000
INK = 'rgba(13, 80, 76, .055)'
POINTS = 240          # per ring; enough that the curve has no visible facets

# (centre x, centre y, innermost radius, ring count, ring spacing, wobble)
FIELDS = [
    (330, 210, 70, 13, 54, (0.085, 3, 0.045, 7)),
    (1310, 760, 55, 11, 61, (0.075, 4, 0.05, 5)),
]


def ring(cx: float, cy: float, r: float, wobble) -> str:
    """One closed contour, as a polygon path."""
    a1, f1, a2, f2 = wobble
    pts = []
    for i in range(POINTS):
        t = 2 * math.pi * i / POINTS
        # Two harmonics: one slow lobe that gives the ring its shape, one
        # faster that roughens the edge the way a real contour is rough.
        rr = r * (1 + a1 * math.sin(f1 * t + cx) + a2 * math.sin(f2 * t + cy))
        pts.append(f'{cx + rr * math.cos(t):.1f},{cy + rr * math.sin(t):.1f}')
    return 'M' + 'L'.join(pts) + 'Z'


def main() -> None:
    paths = []
    for cx, cy, r0, count, step, wobble in FIELDS:
        for n in range(count):
            paths.append(ring(cx, cy, r0 + n * step, wobble))

    body = ''.join(f'<path d="{d}"/>' for d in paths)
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
        f'viewBox="0 0 {W} {H}" preserveAspectRatio="xMidYMid slice">'
        f'<g fill="none" stroke="{INK}" stroke-width="1.35">{body}</g>'
        f'</svg>'
    )

    out = os.path.join(PUBLIC, 'ground-topo.svg')
    with open(out, 'w', encoding='utf-8') as f:
        f.write(svg)
    print(f'wrote {out} -- {len(paths)} contours, {len(svg)} bytes')


if __name__ == '__main__':
    main()
