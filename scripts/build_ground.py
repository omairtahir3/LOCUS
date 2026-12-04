"""Build web_app/frontend/public/ground-topo.svg -- the contour texture the
signed-in app's ground is drawn on.

WHY THIS EXISTS AGAIN

The previous file was 24 polylines of 239 straight segments each: 5,736
segments, 71 KB, every one of them the same 1.35px stroke at 5.5% alpha. Two
problems came out of that.

It looked dull. A real topographic map is readable because its lines are NOT
uniform: every fifth contour is an index line, drawn heavier, and the ones
between it are light. Flatten that and you get grey mush with no structure to
read, which is what was on the page.

It was also expensive. That texture is a `cover` background on a fixed,
full-viewport layer, so those 5,736 segments are rasterised across the whole
window and again on every resize.

This writes smooth cubic Beziers instead of dense polylines, at roughly a
twentieth of the segment count, and weights every fourth contour as an index
line so the drawing has a structure to read.

    python scripts/build_ground.py

ponytail: math and stdlib only -- no numpy, no shapely, no svg library. It
runs in well under a second and its output is committed, so nobody needs the
dependencies to build the site.
"""
import math
import os

W, H = 1600, 1000          # the viewBox, unchanged: the CSS sizes it to cover
COLS, ROWS = 150, 95       # sampling grid; finer than the contour detail needs
LEVELS = 22                # how many contours to cut
INDEX_EVERY = 4            # every Nth contour is an index line, drawn heavier
SIMPLIFY_PX = 2.4          # Douglas-Peucker tolerance, in viewBox units
MIN_POINTS = 8             # drop contour fragments too short to read as a line

# A smooth height field: a handful of broad hills and basins. Deliberately few
# and broad -- the contours have to stay far enough apart that nothing reads as
# hatching when the SVG is stretched across a wide window.
PEAKS = [
    # (x, y, amplitude, radius)
    (0.17, 0.26, 1.00, 0.33),
    (0.73, 0.14, 0.82, 0.29),
    (0.52, 0.62, -0.74, 0.31),
    (0.90, 0.72, 0.66, 0.27),
    (0.08, 0.83, 0.58, 0.24),
    (0.38, 0.95, -0.44, 0.22),
    (0.63, 0.38, 0.36, 0.17),
]


def height(u, v):
    """The field at normalised (u, v), plus a gentle warp so the rings are not
    perfect ovals -- real ground is not, and perfect ovals read as decoration."""
    z = 0.0
    for px, py, amp, rad in PEAKS:
        dx, dy = u - px, v - py
        z += amp * math.exp(-(dx * dx + dy * dy) / (2 * rad * rad))
    z += 0.055 * math.sin(u * 7.1 + v * 3.3)
    z += 0.040 * math.sin(v * 8.4 - u * 2.2)
    return z


def build_field():
    return [[height(c / (COLS - 1), r / (ROWS - 1)) for c in range(COLS)]
            for r in range(ROWS)]


def lerp(p, q, a, b, level):
    """Where the level crosses the edge between two sampled corners."""
    if abs(b - a) < 1e-12:
        return p
    t = (level - a) / (b - a)
    return (p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t)


def march(field, level):
    """Marching squares -> a list of unordered segments at this level."""
    segs = []
    sx, sy = W / (COLS - 1), H / (ROWS - 1)
    for r in range(ROWS - 1):
        for c in range(COLS - 1):
            a, b = field[r][c], field[r][c + 1]
            d, e = field[r + 1][c], field[r + 1][c + 1]
            idx = (a > level) | ((b > level) << 1) | ((e > level) << 2) | ((d > level) << 3)
            if idx in (0, 15):
                continue
            x0, y0 = c * sx, r * sy
            x1, y1 = (c + 1) * sx, (r + 1) * sy
            top = lerp((x0, y0), (x1, y0), a, b, level)
            right = lerp((x1, y0), (x1, y1), b, e, level)
            bottom = lerp((x0, y1), (x1, y1), d, e, level)
            left = lerp((x0, y0), (x0, y1), a, d, level)
            table = {
                1: [(left, top)], 2: [(top, right)], 3: [(left, right)],
                4: [(right, bottom)], 5: [(left, top), (right, bottom)],
                6: [(top, bottom)], 7: [(left, bottom)], 8: [(left, bottom)],
                9: [(top, bottom)], 10: [(left, bottom), (top, right)],
                11: [(top, right)], 12: [(left, right)], 13: [(right, bottom)],
                14: [(left, top)],
            }
            segs.extend(table[idx])
    return segs


def chain(segs, tol=0.5):
    """Join loose segments into polylines by matching endpoints."""
    key = lambda p: (round(p[0] / tol), round(p[1] / tol))
    ends = {}
    for s in segs:
        ends.setdefault(key(s[0]), []).append(s)
        ends.setdefault(key(s[1]), []).append(s)
    used, lines = set(), []
    for i, seed in enumerate(segs):
        if i in used:
            continue
        sid = {id(s): j for j, s in enumerate(segs)}
        used.add(i)
        line = [seed[0], seed[1]]
        # extend forward, then backward
        for direction in (0, 1):
            while True:
                tip = line[-1] if direction == 0 else line[0]
                nxt = None
                for cand in ends.get(key(tip), ()):
                    j = sid[id(cand)]
                    if j in used:
                        continue
                    if key(cand[0]) == key(tip):
                        nxt, pt = j, cand[1]
                    elif key(cand[1]) == key(tip):
                        nxt, pt = j, cand[0]
                    else:
                        continue
                    break
                if nxt is None:
                    break
                used.add(nxt)
                line.append(pt) if direction == 0 else line.insert(0, pt)
        if len(line) >= MIN_POINTS:
            lines.append(line)
    return lines


def simplify(pts, tol):
    """Douglas-Peucker. The contours come out of marching squares with a point
    every grid cell; most of those say nothing."""
    if len(pts) < 3:
        return pts
    ax, ay = pts[0]
    bx, by = pts[-1]
    dx, dy = bx - ax, by - ay
    nrm = math.hypot(dx, dy) or 1e-9
    worst, at = 0.0, 0
    for i in range(1, len(pts) - 1):
        px, py = pts[i]
        dist = abs(dy * px - dx * py + bx * ay - by * ax) / nrm
        if dist > worst:
            worst, at = dist, i
    if worst <= tol:
        return [pts[0], pts[-1]]
    return simplify(pts[:at + 1], tol)[:-1] + simplify(pts[at:], tol)


def to_bezier(pts, closed):
    """Catmull-Rom through the points, written as cubic Beziers. Fewer, longer
    curves than the straight segments they replace, and smooth at every joint
    instead of faceted."""
    n = len(pts)
    if n < 3:
        return ""
    out = [f"M{pts[0][0]:.1f} {pts[0][1]:.1f}"]
    last = n if closed else n - 1
    for i in range(last):
        p0 = pts[(i - 1) % n] if closed else pts[max(i - 1, 0)]
        p1, p2 = pts[i % n], pts[(i + 1) % n]
        p3 = pts[(i + 2) % n] if closed else pts[min(i + 2, n - 1)]
        c1 = (p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6)
        c2 = (p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6)
        out.append(f"C{c1[0]:.1f} {c1[1]:.1f} {c2[0]:.1f} {c2[1]:.1f} "
                   f"{p2[0]:.1f} {p2[1]:.1f}")
    if closed:
        out.append("Z")
    return "".join(out)


def main():
    field = build_field()
    lo = min(min(row) for row in field)
    hi = max(max(row) for row in field)
    span = hi - lo

    index_paths, minor_paths = [], []
    segments = 0
    for i in range(1, LEVELS):
        level = lo + span * i / LEVELS
        for line in chain(march(field, level)):
            closed = math.dist(line[0], line[-1]) < 4
            pts = simplify(line, SIMPLIFY_PX)
            if closed and len(pts) > 3:
                pts = pts[:-1]
            if len(pts) < 4:
                continue
            d = to_bezier(pts, closed)
            if not d:
                continue
            segments += d.count("C")
            (index_paths if i % INDEX_EVERY == 0 else minor_paths).append(d)

    # Index contours heavier and darker, the ones between them light: the
    # structure a topographic map is read by, and the thing a single uniform
    # weight cannot give.
    body = (
        f'<g fill="none" stroke="rgba(13,80,76,.07)" stroke-width="1.1" '
        f'stroke-linecap="round" stroke-linejoin="round">'
        + "".join(f'<path d="{d}"/>' for d in minor_paths)
        + '</g>'
        f'<g fill="none" stroke="rgba(13,80,76,.15)" stroke-width="1.9" '
        f'stroke-linecap="round" stroke-linejoin="round">'
        + "".join(f'<path d="{d}"/>' for d in index_paths)
        + '</g>'
    )
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
           f'viewBox="0 0 {W} {H}" preserveAspectRatio="xMidYMid slice">'
           f'{body}</svg>')

    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, "..", "web_app", "frontend", "public", "ground-topo.svg")
    with open(out, "w", encoding="utf-8") as f:
        f.write(svg)
    print(f"{len(minor_paths)} light + {len(index_paths)} index contours, "
          f"{segments} curve segments, {len(svg) / 1024:.1f} KB")


if __name__ == "__main__":
    main()
