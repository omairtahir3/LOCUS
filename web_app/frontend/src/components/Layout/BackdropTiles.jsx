import { Package, MapPin, MessageCircle } from 'lucide-react';
import './BackdropTiles.css';

/**
 * The capability tiles from the landing page, behind the signed-in app.
 *
 * Same three things the product actually watches for, in the same boxes and
 * the same per-capability colours the landing uses: belongings, where someone
 * is, and what was said. They are decoration, so they carry no text and no
 * aria -- the dashboard already states all three in words.
 *
 * Around them: three soft colour washes so the ground is not one flat field
 * down the whole page, a dot grid masked to the two gutters, and three rings
 * at the outer edges, mostly off-screen so only an arc of each shows.
 *
 * Deliberately NOT the landing's <Background>. That component brings five
 * aurora fields, contour lines, rings, a dot grid, film grain AND a scroll
 * listener driving parallax on all of it. Behind a dashboard somebody reads
 * for minutes at a time that is a lot of painting for decoration, and its
 * aurora is strong enough to put colour under cards that are meant to
 * separate from a flat ground. Everything here is deliberately weaker: the
 * washes are single-digit alpha and the dots are masked away from the
 * content column entirely.
 *
 * ponytail: eleven divs, two keyframes, no JS. No parallax, no scroll
 * listener, no state -- the motion is a slow bob and a slow turn, and
 * reduced-motion stops both.
 */

// Three per side so the page is not lopsided. Positions are vh, and the
// horizontal placement is pinned to the content column in CSS rather than
// here, so the tiles follow the layout instead of the viewport.
const TILES = [
  { Icon: Package, cap: 'item', side: 'left', top: '17vh' },
  { Icon: MapPin, cap: 'place', side: 'left', top: '50vh' },
  { Icon: MessageCircle, cap: 'talk', side: 'left', top: '81vh' },
  { Icon: MapPin, cap: 'place', side: 'right', top: '23vh' },
  { Icon: MessageCircle, cap: 'talk', side: 'right', top: '57vh' },
  { Icon: Package, cap: 'item', side: 'right', top: '87vh' },
];

export default function BackdropTiles() {
  return (
    <div className="app-backdrop" aria-hidden="true">
      {/* Colour first, then line work, then the tiles on top of both. */}
      <div className="backdrop-wash" />
      <div className="backdrop-dots" />
      <div className="backdrop-ring is-a" />
      <div className="backdrop-ring is-b" />
      <div className="backdrop-ring is-c" />
      {TILES.map((t, i) => {
        const { Icon } = t;
        return (
          <div
            key={i}
            className={`backdrop-tile is-${t.cap} is-${t.side}`}
            style={{ top: t.top, '--d': `${-i * 1.6}s` }}
          >
            <i><Icon size={26} strokeWidth={2} /></i>
          </div>
        );
      })}
    </div>
  );
}
