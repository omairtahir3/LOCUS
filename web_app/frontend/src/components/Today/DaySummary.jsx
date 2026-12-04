import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import {
  AlertTriangle, Siren, Home, MapPin, Package, Users, Pill,
  MessageSquare, CalendarClock, Images, ChevronRight, Clock,
  Camera, CameraOff, Activity, ChevronDown,
} from 'lucide-react';
import api, {
  eventLogsAPI, userItemsAPI, medicationAPI, notificationAPI, detectionAPI,
} from '../../services/api';
import { formatClockTime, formatSmartDate } from '../../utils/dateUtils';
import Loading from '../Feedback/Loading';
import { NO_DATA, NO_DATA_LABEL } from '../../utils/adherence';

/**
 * The whole day, on one page.
 *
 * WHAT THIS REPLACED
 *
 * Both main pages were medication readouts. The caregiver's computed
 * avgAdherence, missedDoses, skippedDoses and takenDoses, and its one-line
 * headline could only ever say something about doses -- "Every dose has been
 * taken", "Margaret has 2 doses not taken". A system that watches rooms,
 * belongings, faces, movement and location reported none of it. Medication is
 * now one small card among nine.
 *
 * WHAT IS NOT INVENTED
 *
 * Every figure here comes from an endpoint that already existed:
 *
 *   GET /event-logs/timeline      the day's events, routine findings, insights
 *   GET /user-items/last-seen     each belonging and where it was last seen
 *   GET /location/latest          the last GPS fix
 *   GET /medications/schedule/today   the next dose
 *   GET /notifications            alerts, and the routine_* findings
 *   GET /event-logs/conversations what the camera heard, summarised
 *
 * Two deliberate absences:
 *
 *   "Left behind" is not computed here. It is read from notifications of type
 *   routine_left_behind / routine_item_lost, which the backend raises against
 *   a real baseline. Guessing it from a stale timestamp would flag a phone
 *   that is simply sitting on a desk.
 *
 *   Where the timeline's insights return value: null, the sentence it supplies
 *   is printed instead of a number. 0% claims the camera watched and saw
 *   nothing; null admits we cannot tell that from a camera that was off.
 */

/* One glyph per kind of event, so the rail can be read without the words.
   Keys are the `kind` values GET /event-logs/timeline emits. */
const KIND_ICON = {
  routine:    Home,
  activity:   Activity,
  medication: Pill,
  social:     Users,
  items:      Package,
  moment:     Camera,
  anomaly:    AlertTriangle,
};

/**
 * What each kind of thing is called, and which of the theme's caption colours
 * it wears.
 *
 * tokens.css already defines a colour per category -- --lc-cap-dose,
 * --lc-cap-face, --lc-cap-item, --lc-cap-talk, --lc-cap-place -- and until now
 * the hero used none of them. It showed "Rooms 1 / People 1": two bare numbers
 * in the same grey, which say nothing a caregiver can act on and nothing about
 * what KIND of day it was.
 *
 * The same five colours now do two jobs at once. They colour the beads on the
 * day rail, so the line shows the day's composition and not just its busyness,
 * and they colour the counts underneath, which doubles as the legend for the
 * line above it. One palette, stated once, read twice.
 *
 * `one`/`many` rather than a label plus "(s)": "1 belongings" is the kind of
 * wrongness that makes a careful product feel automated.
 */
const KIND_META = {
  medication: { label: 'dose',       plural: 'doses',       tone: 'dose'  },
  // `distinct` counts things, not sightings. The timeline carries one entry
  // per sighting, so a phone seen five times is five `items` rows -- and a
  // first pass of this row read "5 belongings" when the wearer owns one that
  // was on the desk all morning. Same for people: four rows about one
  // daughter is one person. Deduped on the title, which is the only identity
  // the timeline carries and is exactly what peopleToday already does.
  social:     { label: 'person',     plural: 'people',      tone: 'face',  distinct: true },
  items:      { label: 'belonging',  plural: 'belongings',  tone: 'item',  distinct: true },
  // These are genuinely per-event. A room VISIT is the unit, not the room:
  // going to the kitchen twice is two visits and saying "1 room" would hide
  // the second. An activity row is already a confirmed stretch, not a frame.
  activity:   { label: 'activity',   plural: 'activities',  tone: 'talk'  },
  routine:    { label: 'room visit', plural: 'room visits', tone: 'place' },
  moment:     { label: 'moment',     plural: 'moments',     tone: 'place' },
  anomaly:    { label: 'alert',      plural: 'alerts',      tone: 'alert' },
};

// Fixed order, so the row does not reshuffle itself as the day goes on. A
// count that moves because another count overtook it is a count nobody can
// keep their place in.
const KIND_ORDER = ['medication', 'social', 'items', 'activity', 'routine', 'moment', 'anomaly'];

const ROUTINE_TYPES = [
  'routine_medication_gap', 'routine_inactivity', 'routine_camera_off',
  'routine_deviation', 'routine_habitual_item',
];
const LEFT_BEHIND_TYPES = [
  'routine_left_behind', 'routine_item_lost', 'routine_item_lost_escalated',
];
const EMERGENCY_TYPES = ['emergency'];

const firstName = (n) => (n || '').trim().split(' ')[0];

/** A card with nothing in it still has to say what it is for. */
function CardEmpty({ icon: Glyph, children, action, to, tone }) {
  return (
    <div className={`card-empty${tone ? ` is-${tone}` : ''}`}>
      <span className="card-empty-disc" aria-hidden="true"><Glyph size={20} /></span>
      <p>{children}</p>
      {action && to && <Link to={to} className="card-empty-action">{action}</Link>}
    </div>
  );
}

/* Why a conversation has no summary. Four different nothings, and a blank
   where a summary should be makes a working conversation look broken -- which
   is exactly what the old placeholder card did to the whole feature. */
const NO_SUMMARY_REASON = {
  collecting: 'Still listening — they are with them now.',
  pending: 'Heard. The summary is being written.',
  skipped_silent: 'A face was seen, but nothing was audible.',
  skipped_thin: 'Too little was said to summarise.',
  skipped_unconfigured: 'No summariser is configured on this deployment.',
  failed: 'This one could not be summarised.',
};

/**
 * One conversation, with the words behind a deliberate second request.
 *
 * The summary is the memory of the conversation; the transcript is only how it
 * was obtained, and it expires on the keyframe clock while the summary does
 * not. So the words are never served beside the summary -- they are asked for,
 * and most of the time (anything over 36 hours old) there is nothing to ask
 * for, which is why has_transcript decides whether the control exists at all.
 */
function Conversation({ c }) {
  const [text, setText] = useState(null);
  const [state, setState] = useState('idle');   // idle | loading | open | gone

  const show = async () => {
    if (text) { setState('open'); return; }
    setState('loading');
    try {
      const { data } = await eventLogsAPI.transcript(c.id);
      setText(data.text);
      setState('open');
    } catch {
      // 410 is the ordinary case, not a fault: the words aged out between the
      // list being drawn and the button being pressed.
      setState('gone');
    }
  };

  const title = c.person_name
    ? `With ${firstName(c.person_name)}`
    : 'With someone not yet named';

  return (
    <li className="convo">
      <p className="convo-head">
        <span className="convo-who">{title}</span>
        <time className="convo-when">{formatClockTime(c.at)}</time>
      </p>

      {c.summary
        ? <p className="convo-summary">{c.summary}</p>
        : <p className="convo-quiet">{NO_SUMMARY_REASON[c.status] || 'No summary.'}</p>}

      {c.topics && <p className="convo-topics">{c.topics}</p>}

      {c.has_transcript && state !== 'open' && (
        <button className="convo-more" onClick={show} disabled={state === 'loading'}>
          <ChevronDown size={13} aria-hidden="true" />
          {state === 'loading' ? 'Fetching…'
            : state === 'gone' ? 'The words have gone'
            : 'Show what was heard'}
        </button>
      )}

      {state === 'open' && text && (
        <blockquote className="convo-transcript">
          {text}
          <span className="convo-note">
            Machine transcription, kept for 36 hours. The summary stays.
          </span>
        </blockquote>
      )}
    </li>
  );
}

/**
 * The day as a line: midnight to midnight, filled as far as now, with a node
 * where each thing happened.
 *
 * The card below lists the same events and is the thing to read; this answers
 * a different question in one glance -- how much of the day has gone, and
 * whether it was busy early, busy late or quiet throughout. A list cannot
 * show that shape, which is why it is worth the space.
 *
 * aria-hidden on purpose: every node here is an entry in the timeline card,
 * with its own time and its own words. A screen reader meeting the same day
 * twice, the second time as unlabelled dots, is worse served than by the
 * card alone.
 */
function DayRail({ items }) {
  const minutesInto = (d) => {
    const t = new Date(d);
    return t.getHours() * 60 + t.getMinutes();
  };
  const pct = (d) => (minutesInto(d) / 1440) * 100;
  const nowPct = (minutesInto(new Date()) / 1440) * 100;

  return (
    <div className="day-rail" aria-hidden="true">
      <span className="day-rail-track">
        <span className="day-rail-done" style={{ width: `${nowPct}%` }} />
        {/* Each bead carries its kind's colour, so the line says what sort of
            day it was and not only how busy. The counts below are the key to
            it. */}
        {items.map((it, i) => (
          <span
            key={i}
            className={`day-rail-node is-${(KIND_META[it.kind] || {}).tone || 'place'}`}
            style={{ left: `${pct(it.at)}%` }}
          />
        ))}
        <span className="day-rail-now" style={{ left: `${nowPct}%` }} />
      </span>
      <span className="day-rail-scale">
        <span>midnight</span><span>6am</span><span>noon</span><span>6pm</span><span>midnight</span>
      </span>
    </div>
  );
}

/**
 * The day as a 24-hour face.
 *
 * The hero used a bar: midnight on the left, midnight on the right, a bead per
 * event. It worked and it looked like every other progress bar, which is what
 * "not unique" meant -- a banner with a greeting and a strip under it is the
 * shape of any dashboard header anywhere.
 *
 * A clock face is the shape of a DAY, which is the thing this panel is about,
 * and it is read the way people already read one: midnight at the top, morning
 * down the right, afternoon along the bottom. A glance says whether the day has
 * been busy early or late without a single label being read, and it fills the
 * width the greeting was leaving empty rather than stretching to fill it.
 *
 * Drawn with stroke-dasharray rather than arc paths: one circle, one number,
 * no trigonometry to get wrong at the wrap-around.
 */
function DayDial({ items }) {
  const R = 54;
  const C = 2 * Math.PI * R;
  const mins = d => { const t = new Date(d); return t.getHours() * 60 + t.getMinutes(); };
  const now = mins(new Date());
  const elapsed = (now / 1440) * C;

  return (
    <div className="day-dial" aria-hidden="true">
      <svg viewBox="0 0 140 140" className="day-dial-svg">
        {/* The whole day, unlit. */}
        <circle cx="70" cy="70" r={R} className="dial-track" />
        {/* How much of it has gone. -90deg puts midnight at the top. */}
        <circle
          cx="70" cy="70" r={R}
          className="dial-elapsed"
          strokeDasharray={`${elapsed} ${C - elapsed}`}
          transform="rotate(-90 70 70)"
        />
        {/* Six-hourly marks, so the face can be read without numbers. */}
        {[0, 6, 12, 18].map(h => (
          <line
            key={h} x1="70" y1="8" x2="70" y2="15" className="dial-hour"
            transform={`rotate(${(h / 24) * 360} 70 70)`}
          />
        ))}
        {/* One tick per thing that happened, at the minute it happened. */}
        {items.map((it, i) => (
          <line
            key={i} x1="70" y1="10" x2="70" y2="24"
            className={`dial-tick is-${(KIND_META[it.kind] || {}).tone || 'place'}`}
            transform={`rotate(${(mins(it.at) / 1440) * 360} 70 70)`}
          />
        ))}
        {/* Now. */}
        <line
          x1="70" y1="6" x2="70" y2="28" className="dial-now"
          transform={`rotate(${(now / 1440) * 360} 70 70)`}
        />
      </svg>
      <div className="day-dial-centre">
        <span className="day-dial-n">{items.length}</span>
        <span className="day-dial-label">{items.length === 1 ? 'moment' : 'moments'}</span>
      </div>
    </div>
  );
}

/**
 * The day's composition, and the legend for the rail above it.
 *
 * Counted from the timeline rather than from summary.rooms/activities/social,
 * which is what the old figures row read: those three numbers came from a
 * different place than the line did, so the line could show six beads beside a
 * row that totalled two.
 */
function DayTally({ items }) {
  // Sightings per kind, and the distinct titles within each, so a kind marked
  // `distinct` can report things rather than times-seen.
  const seen = {};
  for (const it of items) {
    const k = KIND_META[it.kind] ? it.kind : 'moment';
    (seen[k] || (seen[k] = [])).push((it.title || '').trim().toLowerCase());
  }
  const counts = {};
  for (const [k, titles] of Object.entries(seen)) {
    counts[k] = KIND_META[k].distinct
      ? new Set(titles.filter(Boolean)).size || titles.length
      : titles.length;
  }
  const rows = KIND_ORDER.filter(k => counts[k]);
  if (!rows.length) return null;

  return (
    <ul className="day-tally">
      {rows.map(k => {
        const meta = KIND_META[k];
        const Glyph = KIND_ICON[k] || Camera;
        const n = counts[k];
        return (
          <li key={k} className={`day-tally-item is-${meta.tone}`}>
            <span className="day-tally-icon" aria-hidden="true"><Glyph size={15} /></span>
            <span className="day-tally-n">{n}</span>
            <span className="day-tally-label">{n === 1 ? meta.label : meta.plural}</span>
          </li>
        );
      })}
    </ul>
  );
}

/** Local clock, so it matches the day the rest of the page is describing. */
function greeting() {
  const h = new Date().getHours();
  if (h < 12) return 'Good morning';
  if (h < 18) return 'Good afternoon';
  return 'Good evening';
}
const titleCase = (s) => (s ? s[0].toUpperCase() + s.slice(1) : s);

// How much of the day the Today card shows before handing over to the full
// feed. Five, not nine: this card is a glance at what has happened, and at nine
// rows -- each one a thumbnail, a title, a detail line and sometimes a line of
// speech -- it ran past the fold on its own and pushed Routine, people and
// belongings off the screen entirely. The newest five answer "what just
// happened?", which is the question the card is for; "what happened today?" is
// what /activity is for, and the header links straight to it with the count so
// the rest is never hidden, only one click away.
const TIMELINE_SHOWN = 5;

/** Metres between two fixes. Enough for "is this the home address". */
function metresBetween(a, b) {
  const R = 6371000;
  const dLat = (b.lat - a.lat) * Math.PI / 180;
  const dLng = (b.lng - a.lng) * Math.PI / 180;
  const lat1 = a.lat * Math.PI / 180, lat2 = b.lat * Math.PI / 180;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}
const HOME_RADIUS_M = 150;   // the same radius item_indexer uses for "at home"
// A fix nobody has refreshed is not a place somebody IS. The threshold is the
// backend's own: item_indexer.OUTDOOR_MAX_FIX_AGE_MIN, which is how long that
// code will trust a fix before it stops deciding anything from it.
const FIX_MAX_AGE_MIN = 10;

export default function DaySummary({ userId, name, homeLocation, canAct = false, self = false }) {
  const [day, setDay] = useState(null);
  const [items, setItems] = useState([]);
  // Enrolled belongings this window has no sighting for. They are NOT in
  // `items` because that list feeds the map too and a marker needs a position
  // -- but this card draws a list, and an enrolled thing that has not been
  // spotted still belongs on it.
  const [unseenItems, setUnseenItems] = useState([]);
  const [fix, setFix] = useState(null);
  // Judged when the reading arrives rather than during render: Date.now() in
  // render is impure, and "is this fresh" is a question about the moment the
  // data was read, which is the only moment it can honestly be answered.
  const [fixStale, setFixStale] = useState(true);
  const [schedule, setSchedule] = useState([]);
  const [notices, setNotices] = useState([]);
  const [convos, setConvos] = useState([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let alive = true;

    const load = async () => {
      setLoading(true);
      // Settled, not all: one dead endpoint must not blank the whole page.
      const [t, b, l, s, n, c] = await Promise.allSettled([
        eventLogsAPI.timeline(userId ? { userId } : {}),
        userItemsAPI.lastSeenAll(userId),
        api.get('/location/latest' + (userId ? `?user_id=${userId}` : '')),
        medicationAPI.getSchedule(userId),
        notificationAPI.getAll({ limit: 25 }),
        // Its own request rather than read off the timeline: the card needs
        // each conversation's event id to be able to ask for the words.
        eventLogsAPI.conversations(userId ? { userId } : {}),
      ]);
      if (!alive) return;
      setDay(t.status === 'fulfilled' ? t.value.data : null);
      setItems(b.status === 'fulfilled' ? (b.value.data?.items || []) : []);
      setUnseenItems(b.status === 'fulfilled' ? (b.value.data?.unseen || []) : []);
      const theFix = l.status === 'fulfilled' ? l.value.data : null;
      setFix(theFix);
      setFixStale(!theFix?.timestamp
        || (Date.now() - new Date(theFix.timestamp)) > FIX_MAX_AGE_MIN * 60000);
      setSchedule(s.status === 'fulfilled' ? (s.value.data || []) : []);
      setNotices(n.status === 'fulfilled' ? (n.value.data?.notifications || []) : []);
      setConvos(c.status === 'fulfilled' ? (c.value.data?.conversations || []) : []);
      setLoading(false);
    };

    load();
    return () => { alive = false; };
  }, [userId]);

  // The existing endpoint, and the banner reflects the result straight away
  // rather than waiting for the next mount.
  const markAllRead = async () => {
    try {
      await notificationAPI.markAllRead();
      setNotices(ns => ns.map(n => ({ ...n, is_read: true })));
    } catch {
      // Leave the banner up. Silently hiding an alert we failed to clear
      // would be the one outcome worse than the alert staying.
    }
  };

  const who = name ? firstName(name) : null;

  // ── Derived, all from the payloads above ────────────────────────────────
  // Memoised because peopleToday depends on it: `day?.items || []` makes a
  // fresh array every render, which would defeat that useMemo entirely.
  const timeline = useMemo(() => day?.items || [], [day]);
  const summary = day?.summary || {};
  const insights = day?.insights || [];
  // Memoised for the same reason timeline is: `day?.anomalies || []` makes a
  // fresh array every render, which would defeat the findings useMemo below.
  const findingsFromTimeline = useMemo(() => day?.anomalies || [], [day]);

  // /notifications returns everything addressed to the signed-in caregiver,
  // which on a per-person page includes alerts about OTHER people. Each row
  // carries subject_user_id (set by utils/notifications.js and
  // routes/caregiver.js), so scoping is a filter here rather than a backend
  // change. Unscoped -- the wearer's own page -- every notification is theirs.
  const scoped = useMemo(() => (
    userId
      ? notices.filter(n => String(n.subject_user_id || '') === String(userId))
      : notices
  ), [notices, userId]);

  const unread = useMemo(() => scoped.filter(n => !n.is_read), [scoped]);
  const emergency = unread.filter(n => EMERGENCY_TYPES.includes(n.type));
  const routineNotices = useMemo(
    () => unread.filter(n => ROUTINE_TYPES.includes(n.type)), [unread]);
  const leftBehind = useMemo(
    () => unread.filter(n => LEFT_BEHIND_TYPES.includes(n.type)), [unread]);

  const peopleToday = useMemo(() => {
    const names = timeline.filter(i => i.kind === 'social').map(i => i.title);
    return [...new Set(names)];
  }, [timeline]);

  // An insight with value null is one the endpoint could not compute. If
  // every one of them is null there is no baseline at all, and a grid of four
  // dashes says less than one sentence does.
  const measured = insights.filter(i => i.value !== null);
  const hasBaseline = measured.length > 0;
  // A routine finding reaches this page twice -- once as a timeline anomaly
  // and once as the notification raised from it -- so the same sentence was
  // printed twice. Matched on the title, which is what the reader compares.
  const findings = useMemo(() => {
    const out = [];
    const seen = new Set();
    // Keyed on the TITLE alone. The timeline carries a detail the
    // notification does not, so keying on the whole sentence let the same
    // finding through twice, differing only by its trailing clause.
    const add = (key, title, detail) => {
      const k = (title || '').trim().toLowerCase();
      if (!k || seen.has(k)) return;
      seen.add(k);
      out.push({ key, text: detail ? `${title} — ${detail}` : title });
    };
    findingsFromTimeline.forEach((f, i) => add(`t${i}`, f.title, f.detail));
    routineNotices.forEach(n => add(n._id, n.title));
    return out;
  }, [findingsFromTimeline, routineNotices]);

  const hasFindings = findings.length > 0;

  // The coverage measure returns null when the system cannot tell a camera
  // that saw nothing from a camera that was off, so "no frames today" is only
  // stated when it CAN tell.
  const coverageKnown = insights.some(i => i.key === 'coverage' && i.value !== null);

  const lastRoom = (summary.rooms || []).slice(-1)[0] || null;
  const lastEvent = timeline.length ? timeline[timeline.length - 1] : null;

  const nextDose = useMemo(() => {
    const pending = (schedule || [])
      .filter(s => s.status === 'scheduled' || s.status === 'snoozed')
      .sort((a, b) => new Date(a.scheduled_time) - new Date(b.scheduled_time));
    return pending[0] || null;
  }, [schedule]);

  const away = useMemo(() => {
    // No home address, or a reading too old to mean anything now.
    if (!fix?.lat || !homeLocation?.lat || fixStale) return null;
    return metresBetween(fix, homeLocation) > HOME_RADIUS_M;
  }, [fix, homeLocation, fixStale]);

  // One sentence about the day, and it is about the DAY -- not about doses.
  const statusLine = (() => {
    if (emergency.length) return 'An emergency alert is active.';
    if (unread.length) {
      return `${unread.length} ${unread.length === 1 ? 'alert needs' : 'alerts need'} a look.`;
    }
    if (!timeline.length) return 'Nothing has been recorded yet today.';
    const bits = [];
    if (summary.rooms?.length) bits.push(`${summary.rooms.length} ${summary.rooms.length === 1 ? 'room' : 'rooms'}`);
    if (summary.activities) bits.push(`${summary.activities} ${summary.activities === 1 ? 'activity' : 'activities'}`);
    if (summary.social) bits.push(`${summary.social} ${summary.social === 1 ? 'person' : 'people'}`);
    return bits.length ? `All calm — ${bits.join(', ')} so far.` : 'All calm.';
  })();

  if (loading) return <Loading rows={6} label="Loading the day" />;

  return (
    <div className="bento">
      {/* ── Alerts, pinned ─────────────────────────────────────────────── */}
      {/* Was a whole-banner link whose only affordance was a chevron, so the
          one thing you could do with an alert was leave the page. The actions
          are named now, and they are the ones that already exist. */}
      {unread.length > 0 && (
        <section
          className={`bento-banner${emergency.length ? ' is-emergency' : ''}`}
          role={emergency.length ? 'alert' : 'status'}
        >
          <span className="bento-banner-icon" aria-hidden="true">
            {emergency.length ? <Siren size={20} /> : <AlertTriangle size={20} />}
          </span>

          <span className="bento-banner-text">
            <strong>
              {emergency.length
                ? 'Emergency alert active'
                : `${unread.length} unacknowledged ${unread.length === 1 ? 'alert' : 'alerts'}`}
            </strong>
            <span className="bento-banner-sub">
              {(emergency[0] || unread[0])?.title}
            </span>
          </span>

          <span className="bento-banner-actions">
            <Link to="/notifications" className="btn btn-sm banner-review">Review</Link>
            {/* Not offered during an emergency: an SOS is not something to be
                cleared from a summary strip. */}
            {!emergency.length && (
              <button className="btn btn-sm banner-dismiss" onClick={markAllRead}>
                Mark all read
              </button>
            )}
          </span>
        </section>
      )}

      {/* ── Header ─────────────────────────────────────────────────────── */}
      {/* Was four stacked grey lines. Each pill below appears only when the
          data behind it exists -- an absent camera, room or fix shows no pill
          rather than a pill reading "unknown". */}
      <section className="bento-head is-hero">
        <p className="bento-date">
          {new Date().toLocaleDateString([], { weekday: 'long', day: 'numeric', month: 'long' })}
        </p>

        <div className="bento-identity">
          <span className="bento-avatar" aria-hidden="true">
            {(name || '?').charAt(0).toUpperCase()}
          </span>
          <div>
            <h2 className="bento-greeting">
              {self ? `${greeting()}${who ? `, ${who}` : ''}` : (who ? `${who}'s day` : 'Your day')}
            </h2>
            <p className="bento-status">{statusLine}</p>
          </div>
        </div>

        <ul className="pill-row">
          {/* Not a live camera state -- nothing reports one. This is what was
              observed today, which is a fact the timeline already rests on. */}
          {summary.tracked_minutes > 0 ? (
            <li className="pill is-on">
              <Camera size={14} aria-hidden="true" />
              Camera recorded {Math.round(summary.tracked_minutes / 60) >= 1
                ? `${Math.round(summary.tracked_minutes / 60)}h today`
                : `${Math.round(summary.tracked_minutes)} min today`}
            </li>
          ) : coverageKnown && (
            <li className="pill is-off">
              <CameraOff size={14} aria-hidden="true" />
              No frames recorded today
            </li>
          )}

          {lastRoom && (
            <li className="pill">
              <Home size={14} aria-hidden="true" />
              Last in the {titleCase(lastRoom)}
              {lastEvent && <span className="pill-sub">{formatClockTime(lastEvent.at)}</span>}
            </li>
          )}

          {away !== null && (
            <li className={`pill ${away ? 'is-away' : 'is-on'}`}>
              <MapPin size={14} aria-hidden="true" />
              {away ? 'Away' : 'At home'}
              {fix?.timestamp && <span className="pill-sub">{formatSmartDate(fix.timestamp)}</span>}
            </li>
          )}

          {unread.length > 0 && (
            <li className="pill is-alert">
              <AlertTriangle size={14} aria-hidden="true" />
              {unread.length} {unread.length === 1 ? 'alert' : 'alerts'}
            </li>
          )}
        </ul>

        {/* The day as a line, then what it is made of.
            Deliberately not the headline: the headline is the SENTENCE,
            because "is everything alright" is the question this page is
            opened with and a row of counts does not answer it. These say
            what KIND of day it was, which the sentence cannot.

            Both absent on a day with nothing in it. A row of zeroes looks
            like a broken page rather than a quiet morning, and the empty
            cards below already say what is missing. */}
        {timeline.length > 0 && <DayDial items={timeline} />}
        {timeline.length > 0 && <DayTally items={timeline} />}
      </section>

      {/* ── Day timeline: the hero ─────────────────────────────────────── */}
      <section className="bento-card is-wide is-today">
        <header className="bento-card-head">
          <h3><span className="card-chip"><CalendarClock size={15} aria-hidden="true" /></span> Today</h3>
          <Link to="/activity">
            {timeline.length > TIMELINE_SHOWN
              ? <>All {timeline.length} <ChevronRight size={14} aria-hidden="true" /></>
              : <>Full feed <ChevronRight size={14} aria-hidden="true" /></>}
          </Link>
        </header>

        {timeline.length === 0 ? (
          /* A ghost of the thing that will be here, rather than a shrug. The
             rail and a couple of muted nodes show the SHAPE of a day, so an
             empty page still explains what this card is for.

             Two rows, not four. The point is made by the first one and
             repeated by the second; the third and fourth only made an empty
             day take as much vertical space as a full one, which is the
             opposite of what an empty state is for. */
          <div className="day-ghost">
            <ol className="day-line is-ghost" aria-hidden="true">
              {[0, 1].map(i => (
                <li key={i}>
                  <time />
                  <span className="day-line-node" />
                  <span className="day-line-card">
                    <span className="ghost-bar" style={{ width: `${68 - i * 9}%` }} />
                    <span className="ghost-bar is-short" style={{ width: `${40 - i * 5}%` }} />
                  </span>
                </li>
              ))}
            </ol>
            <p className="day-ghost-line">
              Rooms, people and belongings appear here as the camera recognises
              them through the day.
            </p>
          </div>
        ) : (
          <ol className="day-line">
            {timeline.slice(-TIMELINE_SHOWN).reverse().map((e, i) => {
              const Glyph = KIND_ICON[e.kind] || CalendarClock;
              return (
                <li key={`${e.at}-${i}`} className={`is-${e.kind}`}>
                  <time>{formatClockTime(e.at)}</time>
                  <span className="day-line-node" aria-hidden="true">
                    <Glyph size={13} />
                  </span>
                  <span className="day-line-card">
                    {e.keyframe_id && (
                      <img decoding="async"
                        className="day-line-thumb"
                        src={detectionAPI.getKeyframeImage(e.keyframe_id, 160)}
                        alt=""
                        loading="lazy"
                        onError={ev => { ev.target.style.display = 'none'; }}
                      />
                    )}
                    <span className="day-line-text">
                      <span className="day-line-title">{e.title}</span>
                      {e.detail && <span className="day-line-detail">{e.detail}</span>}
                      {/* What was said, on the row for the moment it was said.
                          The relationship stays on the line above it: "Your
                          daughter" is why the entry matters, the summary is
                          what happened in it. */}
                      {e.conversation?.summary && (
                        <span className="day-line-said">{e.conversation.summary}</span>
                      )}
                    </span>
                  </span>
                </li>
              );
            })}
          </ol>
        )}
      </section>

      {/* ── Routine ────────────────────────────────────────────────────── */}
      <section className="bento-card is-routine">
        <header className="bento-card-head">
          <h3><span className="card-chip"><CalendarClock size={15} aria-hidden="true" /></span> Routine</h3>
          <Link to="/routine">Open <ChevronRight size={14} aria-hidden="true" /></Link>
        </header>

        {!hasFindings ? (
          <p className="bento-quiet">
            {hasBaseline
              ? <>Nothing unusual against {who ? `${who}'s` : 'your'} usual pattern.</>
              : <>Still learning this routine — there is not enough history yet to
                 say what usual looks like for {who || 'you'}.</>}
          </p>
        ) : (
          <ul className="bento-list">
            {findings.slice(0, 4).map(f => (
              <li key={f.key}>
                <AlertTriangle size={14} aria-hidden="true" />
                <span>{f.text}</span>
              </li>
            ))}
          </ul>
        )}

        {/* Only once something is measurable. A dash is an answer; four of
            them in a grid is a broken-looking table. */}
        {hasBaseline && (
          <dl className="bento-figures">
            {insights.map(ins => (
              <div key={ins.key}>
                <dt>{ins.label}</dt>
                <dd>
                  {ins.value === null
                    ? <span className="bento-unknown" title={NO_DATA_LABEL}>
                        {NO_DATA}<span className="sr-only"> {NO_DATA_LABEL}</span>
                      </span>
                    : <span className="bento-value">{ins.value}%</span>}
                </dd>
              </div>
            ))}
          </dl>
        )}
      </section>

      {/* ── Belongings ─────────────────────────────────────────────────── */}
      <section className="bento-card is-belongings">
        <header className="bento-card-head">
          <h3><span className="card-chip"><Package size={15} aria-hidden="true" /></span> Belongings</h3>
          <Link to="/belongings">Open <ChevronRight size={14} aria-hidden="true" /></Link>
        </header>

        {/* Raised by the backend against a real baseline, not inferred here. */}
        {leftBehind.length > 0 && (
          <p className="bento-flag">
            <AlertTriangle size={14} aria-hidden="true" />
            {leftBehind[0].title}
          </p>
        )}

        {/* Only when the cupboard is genuinely empty. This used to key off the
            SIGHTINGS, so anything enrolled but not spotted in the last three
            days -- including everything just enrolled and never seen -- was
            reported as nothing being enrolled at all. */}
        {items.length === 0 && unseenItems.length === 0 ? (
          <CardEmpty icon={Package} tone="item" action="Enrol an item" to="/belongings">
            Nothing enrolled yet. Once an item is enrolled, this shows where it
            was last seen.
          </CardEmpty>
        ) : (
          <ul className="bento-list">
            {items.slice(0, 4).map(it => (
              <li key={it.item_id}>
                <Package size={14} aria-hidden="true" />
                <span>
                  <strong>{it.name}</strong>
                  <span className="bento-sub">
                    {it.placement ? `${titleCase(it.placement)} · ` : ''}
                    {formatSmartDate(it.at)}
                  </span>
                </span>
              </li>
            ))}

            {/* Sighted items first -- they answer "where is it" -- then the
                rest, so the card lists what the Belongings page lists. Says
                what it does not know rather than leaving the item out. */}
            {unseenItems.slice(0, Math.max(0, 4 - items.length)).map(it => (
              <li key={it.item_id}>
                <Package size={14} aria-hidden="true" />
                <span>
                  <strong>{it.name}</strong>
                  <span className="bento-sub">Not spotted in the last few days</span>
                </span>
              </li>
            ))}
          </ul>
        )}
      </section>

      {/* ── People ─────────────────────────────────────────────────────── */}
      <section className="bento-card is-people">
        <header className="bento-card-head">
          <h3><span className="card-chip"><Users size={15} aria-hidden="true" /></span> People</h3>
          <Link to="/relationships">Open <ChevronRight size={14} aria-hidden="true" /></Link>
        </header>

        {peopleToday.length === 0 ? (
          <CardEmpty icon={Users} tone="face">
            Nobody has been recognised today.
          </CardEmpty>
        ) : (
          <ul className="bento-list">
            {peopleToday.slice(0, 4).map((p, i) => (
              <li key={i}><Users size={14} aria-hidden="true" /><span>{p}</span></li>
            ))}
          </ul>
        )}

        <Link to="/keyframes" className="bento-action">
          <Images size={14} aria-hidden="true" />
          Review faces
        </Link>
      </section>

      {/* ── Conversations ──────────────────────────────────────────────── */}
      <section className="bento-card is-talk">
        <header className="bento-card-head">
          <h3><span className="card-chip"><MessageSquare size={15} aria-hidden="true" /></span> Conversations</h3>
        </header>
        {/* The pipeline has been transcribing these since it was written and
            the summariser writing them up on the cron; nothing read them back,
            so every one aged out unseen. This is that read path. */}
        {convos.length === 0 ? (
          <CardEmpty icon={MessageSquare} tone="talk">
            No conversation has been heard today. The microphone only runs when
            a face is in view.
          </CardEmpty>
        ) : (
          <ul className="convo-list">
            {convos.slice(0, 3).map(c => <Conversation key={c.id} c={c} />)}
          </ul>
        )}
      </section>

      {/* ── Location: the caregiver's view only ────────────────────────── */}
      {/* This linked to /location, which is CaregiverOnlyRoute, so a wearer
          who tapped Map was redirected straight back to this page. Where
          somebody is is a caregiver's question; nobody needs an app to place
          them in the room they are standing in. */}
      {canAct && (
      <section className="bento-card is-loc">
        <header className="bento-card-head">
          <h3><span className="card-chip"><MapPin size={15} aria-hidden="true" /></span> Location</h3>
          <Link to="/location">Map <ChevronRight size={14} aria-hidden="true" /></Link>
        </header>

        {!fix?.lat ? (
          <CardEmpty icon={MapPin} tone="place">No location has been reported yet.</CardEmpty>
        ) : away === null ? (
          // No home address configured, so Home/Away cannot be claimed.
          <p className="bento-quiet">
            {fixStale
              ? <>Last placed {formatSmartDate(fix.timestamp)} — too long ago to say where they are now.</>
              : <>Last seen {formatSmartDate(fix.timestamp)}. No home address is set, so Home and Away cannot be told apart.</>}
            {' '}<Link to="/location">See it on the map</Link>
          </p>
        ) : (
          <p className="bento-chip-row">
            <span className={`bento-chip ${away ? 'is-away' : 'is-home'}`}>
              {away ? <MapPin size={14} aria-hidden="true" /> : <Home size={14} aria-hidden="true" />}
              {away ? 'Away' : 'Home'}
            </span>
            <span className="bento-sub">
              <Clock size={12} aria-hidden="true" /> {formatSmartDate(fix.timestamp)}
            </span>
          </p>
        )}
      </section>
      )}

      {/* ── Medication: the card that closes the row ───────────────── */}
      {/* Last in the grid, so it is the card that decides whether the bottom
          row ends in a hole. It takes whatever is left of that row: two of
          the three columns beside Location for a caregiver, and the whole
          row for a wearer, who has no Location card. */}
      <section className={`bento-card is-dose ${canAct ? 'is-rest' : 'is-full'}`}>
        <header className="bento-card-head">
          <h3><span className="card-chip"><Pill size={15} aria-hidden="true" /></span> Next dose</h3>
          <Link to={canAct ? '/medications' : '/my-medications'}>
            Open <ChevronRight size={14} aria-hidden="true" />
          </Link>
        </header>

        {!nextDose ? (
          <CardEmpty icon={Pill} tone="dose">Nothing else is due today.</CardEmpty>
        ) : (
          <p className="bento-dose">
            <span className="bento-dose-when">{formatClockTime(nextDose.scheduled_time)}</span>
            <span className="bento-dose-what">
              <span className="bento-dose-name">{nextDose.medication_name}</span>
              {nextDose.dosage && <span className="bento-sub">{nextDose.dosage}</span>}
            </span>
            <span className={`badge badge-${nextDose.status === 'snoozed' ? 'warning' : 'info'}`}>
              {nextDose.status === 'snoozed' ? 'Snoozed' : 'Scheduled'}
            </span>
          </p>
        )}
      </section>
    </div>
  );
}
