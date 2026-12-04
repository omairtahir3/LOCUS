import { useState, useEffect, useMemo } from 'react';
import { useParams, Link } from 'react-router-dom';
import { relationshipsAPI, eventLogsAPI, detectionAPI } from '../services/api';
import { ChevronLeft, ChevronDown, MapPin, MessageSquare, UserX } from 'lucide-react';
import { formatClockTime } from '../utils/dateUtils';
import PageHeader from '../components/Layout/PageHeader';

/**
 * One person's history: every time the camera recognised them, and what was
 * said.
 *
 * This page used to print "Social Interaction" and a timestamp over and over.
 * That is the event's type, not what happened -- it told the reader nothing
 * they did not already know from opening the page. The substance of a meeting
 * is what was talked about, so the summary is now the headline of each entry
 * and the type is gone. Where there is no summary the page says WHY, because
 * "a face was seen and nothing was audible" and "the summary is still being
 * written" are different facts and both are worth knowing.
 */

const firstName = (n) => (n || '').trim().split(' ')[0];

// Same sentences the Today card uses, for the same reason: the reader should
// not have to learn two vocabularies for one thing.
const NO_SUMMARY_REASON = {
  collecting: 'Still listening — they are together now.',
  pending: 'Heard. The summary is being written.',
  skipped_silent: 'Seen, but nothing was audible.',
  skipped_thin: 'Too little was said to summarise.',
  skipped_unconfigured: 'No summariser is configured on this deployment.',
  failed: 'This one could not be summarised.',
};

const dayKey = (ts) => new Date(ts).toDateString();

function dayLabel(ts) {
  const d = new Date(ts);
  const today = new Date();
  const yesterday = new Date(today);
  yesterday.setDate(today.getDate() - 1);
  if (d.toDateString() === today.toDateString()) return 'Today';
  if (d.toDateString() === yesterday.toDateString()) return 'Yesterday';
  return d.toLocaleDateString([], {
    weekday: 'long', day: 'numeric', month: 'long',
    ...(d.getFullYear() === today.getFullYear() ? {} : { year: 'numeric' }),
  });
}

/** "4 minutes", "40 seconds" — heard_seconds is a measurement, not a label. */
function heardFor(seconds) {
  if (!seconds) return null;
  if (seconds < 90) return `${Math.round(seconds)}s of talking`;
  return `${Math.round(seconds / 60)} min of talking`;
}

/**
 * One meeting.
 *
 * The transcript is fetched on request and never beside the summary: it is the
 * verbatim words of a private conversation and it expires on the keyframe
 * clock, so has_transcript decides whether the control exists at all. subjectId
 * is passed through because a caregiver who looks after two people must ask
 * for the words of the right one.
 */
function Interaction({ e, subjectId }) {
  const [text, setText] = useState(null);
  const [state, setState] = useState('idle');   // idle | loading | open | gone
  const c = e.conversation;

  const showWords = async () => {
    if (text) { setState('open'); return; }
    setState('loading');
    try {
      const { data } = await eventLogsAPI.transcript(
        e._id, subjectId ? { userId: subjectId } : undefined);
      setText(data.text);
      setState('open');
    } catch {
      // 410 is the ordinary case, not a fault: the words aged out between the
      // page being drawn and the button being pressed.
      setState('gone');
    }
  };

  return (
    <li className="ix">
      <span className="ix-dot" aria-hidden="true" />

      <div className="ix-body">
        <p className="ix-head">
          <time className="ix-when">{formatClockTime(e.timestamp)}</time>
          <span className="ix-marks">
            {heardFor(c?.heard_seconds) && (
              <span className="ix-mark">{heardFor(c.heard_seconds)}</span>
            )}
            {e.location && (
              <a
                className="ix-mark ix-mark-link"
                href={`https://www.google.com/maps/search/?api=1&query=${e.location.lat},${e.location.lng}`}
                target="_blank"
                rel="noopener noreferrer"
                title={`${e.location.lat}, ${e.location.lng}`}
              >
                <MapPin size={11} aria-hidden="true" />
                Location logged from app
              </a>
            )}
          </span>
        </p>

        {c?.summary
          ? <p className="ix-summary">{c.summary}</p>
          : <p className="ix-quiet">{NO_SUMMARY_REASON[c?.status] || 'They were seen together.'}</p>}

        {c?.topics && <p className="ix-topics">{c.topics}</p>}

        {c?.has_transcript && state !== 'open' && (
          <button className="ix-more" onClick={showWords} disabled={state === 'loading'}>
            <ChevronDown size={13} aria-hidden="true" />
            {state === 'loading' ? 'Fetching…'
              : state === 'gone' ? 'The words have gone'
              : 'Show what was heard'}
          </button>
        )}

        {state === 'open' && text && (
          <blockquote className="ix-transcript">
            {text}
            <span className="ix-note">
              Machine transcription, kept for 36 hours. The summary stays.
            </span>
          </blockquote>
        )}

        {e.keyframe_id && (
          <figure className="ix-thumb">
            <img decoding="async"
              src={detectionAPI.getKeyframeImage(e.keyframe_id, 480)}
              alt={`The moment this was recorded, ${formatClockTime(e.timestamp)}`}
              loading="lazy"
              onError={(ev) => {
                ev.target.onerror = null;
                const fig = ev.target.closest('.ix-thumb');
                if (fig) fig.style.display = 'none';
              }}
            />
          </figure>
        )}
      </div>
    </li>
  );
}

export default function PastInteractions() {
  const { id } = useParams();
  const [relationship, setRelationship] = useState(null);
  const [interactions, setInteractions] = useState([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let alive = true;
    (async () => {
      try {
        const res = await relationshipsAPI.getInteractions(id);
        if (!alive) return;
        setRelationship(res.data.relationship);
        setInteractions(res.data.interactions || []);
      } catch (err) {
        console.error(err);
      } finally {
        if (alive) setLoading(false);
      }
    })();
    return () => { alive = false; };
  }, [id]);

  // Grouped by day, because "when did I last see them" is the question this
  // page is opened with and a flat list of timestamps makes it work for it.
  const days = useMemo(() => {
    const out = [];
    for (const e of interactions) {
      const k = dayKey(e.timestamp);
      if (!out.length || out[out.length - 1].key !== k) out.push({ key: k, at: e.timestamp, items: [] });
      out[out.length - 1].items.push(e);
    }
    return out;
  }, [interactions]);

  const spoken = interactions.filter(e => e.conversation?.summary).length;

  if (loading) {
    return <div className="page-note">Loading this person's history…</div>;
  }

  if (!relationship) {
    return <div className="page-note page-note-bad">That person could not be found.</div>;
  }

  const name = relationship.person_name || 'Someone';

  return (
    <div className="ix-page">
      <Link to={-1} className="page-back">
        <ChevronLeft size={16} />
        Back
      </Link>

      <PageHeader
        title={
          <span className="ix-title">
            <span className="avatar ix-avatar">{name.charAt(0).toUpperCase()}</span>
            {name}
          </span>
        }
        description={relationship.relationship_type
          ? `${relationship.relationship_type} · every time the camera has recognised them`
          : 'Every time the camera has recognised them'}
      />

      {interactions.length > 0 && (
        <dl className="ix-stats">
          <div>
            <dt>Times seen</dt>
            <dd>{interactions.length}</dd>
          </div>
          <div>
            <dt>Last seen</dt>
            <dd>{dayLabel(interactions[0].timestamp)}, {formatClockTime(interactions[0].timestamp)}</dd>
          </div>
          <div>
            <dt>Conversations kept</dt>
            <dd>{spoken}</dd>
          </div>
        </dl>
      )}

      {interactions.length === 0 ? (
        <div className="ix-empty">
          <UserX size={28} aria-hidden="true" />
          <p className="ix-empty-head">No meetings recorded yet.</p>
          <p className="ix-empty-sub">
            The next time the camera recognises {firstName(name)}, it will appear
            here — with a summary of what was said, if anything was audible.
          </p>
        </div>
      ) : (
        days.map(day => (
          <section className="ix-day" key={day.key}>
            <h2 className="ix-day-head">
              <MessageSquare size={14} aria-hidden="true" />
              {dayLabel(day.at)}
              <span className="ix-day-count">
                {day.items.length === 1 ? 'once' : `${day.items.length} times`}
              </span>
            </h2>
            <ol className="ix-list">
              {day.items.map(e => (
                <Interaction key={e._id} e={e} subjectId={relationship.user_id} />
              ))}
            </ol>
          </section>
        ))
      )}
    </div>
  );
}
