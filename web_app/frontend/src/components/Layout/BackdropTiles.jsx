import { Package, MapPin, MessageCircle, Pill, ScanFace, Home } from 'lucide-react';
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
//
// All SIX capabilities, and the same six the sign-in and sign-up pages carry
// (Background.jsx, TILES.auth). This had three icons repeated -- item, place
// and talk twice each -- so signing in swapped a backdrop of six different
// things for one that said the same three over again, and the product looked
// like it did less once you were inside it. Order and side match auth: dose,
// face and place down the left, item, place and talk down the right.
const TILES = [
  { Icon: Pill, cap: 'dose', side: 'left', top: '17vh' },
  { Icon: ScanFace, cap: 'face', side: 'left', top: '50vh' },
  { Icon: Home, cap: 'place', side: 'left', top: '81vh' },
  { Icon: Package, cap: 'item', side: 'right', top: '23vh' },
  { Icon: MapPin, cap: 'place', side: 'right', top: '57vh' },
  { Icon: MessageCircle, cap: 'talk', side: 'right', top: '87vh' },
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

/**
 * The ground behind the content: topographic contours and memory ripples.
 *
 * A wearable camera records where somebody went, so the page it reports on
 * is drawn as terrain. Two wobbled contour fields sit in the far corners and
 * a set of concentric ripples spreads from behind the hero -- the same
 * figure a day's movement makes on a map, and the same one already in the
 * mark's pin.
 *
 * One SVG filter does the wobbling for both contour fields, so the circles
 * are perfect circles in the markup and irregular on screen. Everything here
 * is decoration: no text, aria-hidden, and reduced motion stops all of it.
 */
function Terrain() {
  return (
    <>
      <svg className="backdrop-terrain is-nw" width="700" height="700"
           viewBox="0 0 700 700" aria-hidden="true" focusable="false">
        <defs>
          <filter id="locus-wob" x="-20%" y="-20%" width="140%" height="140%">
            <feTurbulence type="fractalNoise" baseFrequency="0.0075"
                          numOctaves="2" seed="7" result="n" />
            <feDisplacementMap in="SourceGraphic" in2="n" scale="70" />
          </filter>
        </defs>
        <g filter="url(#locus-wob)" className="contour contour--light">
          {[60, 105, 150, 195, 240, 285, 330].map(r => (
            <circle key={r} cx="350" cy="350" r={r} />
          ))}
        </g>
      </svg>

      <svg className="backdrop-terrain is-se" width="760" height="760"
           viewBox="0 0 760 760" aria-hidden="true" focusable="false">
        <g filter="url(#locus-wob)" className="contour contour--dark">
          {[50, 95, 140, 185, 230, 275, 320, 365].map(r => (
            <circle key={r} cx="380" cy="380" r={r} />
          ))}
        </g>
      </svg>

      <svg className="backdrop-ripples" width="1100" height="520"
           viewBox="0 0 1100 520" aria-hidden="true" focusable="false">
        <g className="ripple">
          {[[330, 150], [420, 195], [510, 235], [545, 256]].map(([rx, ry]) => (
            <ellipse key={rx} cx="550" cy="260" rx={rx} ry={ry} />
          ))}
        </g>
      </svg>
    </>
  );
}

export default function BackdropTiles() {
  return (
    <div className="app-backdrop" aria-hidden="true">
      <Terrain />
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
