import { Package, MapPin, MessageCircle } from 'lucide-react';
import './BackdropTiles.css';

/**
 * The app's backdrop: a day's route, with the capability tiles standing on it.
 *
 * The tiles are the landing page's and unchanged -- the three things the
 * product watches for, in the same boxes and the same per-capability colours:
 * belongings, where someone is, and what was said.
 *
 * What they stand on is specific to LOCUS rather than generic page furniture.
 * This is a wearable camera that records where somebody went, so each gutter
 * carries a TRACE: a dashed path winding down the page with a hollow waypoint
 * at every turn, drawn the way a day's movement is drawn on a map. The dashes
 * travel slowly along it, which makes the one moving thing on the page also
 * the one that means something.
 *
 * It replaces the dashed rings and the dot grid that were here. Those are what
 * any page might wear; a route belongs to this one, and it agrees with both
 * the topographic contours already in the ground and the map pin in the mark.
 *
 * Decoration, so no text and no aria -- the dashboard states all of it in
 * words.
 *
 * ponytail: two inline SVGs, six divs, two keyframes, no JS. No parallax and
 * no scroll listener; reduced motion stops all of it.
 */

// Three per side so the page is not lopsided. Each sits at the height of a
// waypoint on its gutter's trace, so a tile reads as a stop on the route
// rather than a sticker near it. Move one and move the other.
const TILES = [
  { Icon: Package, cap: 'item', side: 'left', top: '17vh' },
  { Icon: MapPin, cap: 'place', side: 'left', top: '50vh' },
  { Icon: MessageCircle, cap: 'talk', side: 'left', top: '81vh' },
  { Icon: MapPin, cap: 'place', side: 'right', top: '23vh' },
  { Icon: MessageCircle, cap: 'talk', side: 'right', top: '57vh' },
  { Icon: Package, cap: 'item', side: 'right', top: '87vh' },
];

/**
 * One gutter's trace, in a 120x1000 box stretched to the viewport height.
 * The waypoints sit at the tile heights so the path visibly passes through
 * them. The right-hand copy is the same drawing mirrored in CSS rather than
 * a second path to keep in step.
 */
function Trace({ className, stops }) {
  return (
    <svg className={className} viewBox="0 0 120 1000" preserveAspectRatio="none"
         aria-hidden="true" focusable="false">
      <path
        className="trace-path"
        d="M 18 -40
           C 70 60, 20 110, 62 170
           C 96 220, 30 280, 46 360
           C 60 430, 92 450, 70 500
           C 48 552, 14 580, 34 660
           C 52 732, 96 760, 74 810
           C 56 852, 18 890, 40 1040"
      />
      {stops.map(([cx, cy]) => (
        <circle key={cy} className="trace-stop" cx={cx} cy={cy} r="5" />
      ))}
    </svg>
  );
}

const STOPS = [[62, 170], [70, 500], [74, 810]];

export default function BackdropTiles() {
  return (
    <div className="app-backdrop" aria-hidden="true">
      <Trace className="backdrop-trace is-left" stops={STOPS} />
      <Trace className="backdrop-trace is-right" stops={STOPS} />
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
