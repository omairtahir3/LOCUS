// Clean up duplicate belonging (object) memory rows.
//
// The scene-flip bug (fixed in item_indexer.py) wrote several object events for
// one stationary item in one spot, because the room session opened and closed
// under it (nowhere -> session -> nowhere) and every flip counted as a move.
// Those duplicates all REUSE THE SAME keyframe image, so one keyframe_id with
// more than one object event is the signature. This collapses each such group
// to a single event, keeping the richest one (most items, then highest identity
// confidence, then earliest) and deleting the rest.
//
// Events with no keyframe_id are left alone: those are in-hand/unknown sightings
// that Memory Search already hides, and they share no image to dedupe on.
//
// SAFE BY DEFAULT: run with no flag for a DRY RUN. Pass --delete to apply.
//   node dedupe_object_events.js            # show what would be removed
//   node dedupe_object_events.js --delete   # actually remove the extras
//
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
require('dotenv').config();

function score(e) {
  const d = e.details || {};
  return [
    (d.item_names || []).length,
    Number(d.identity_confidence) || 0,
    -new Date(e.createdAt || e.timestamp).getTime(), // earlier wins on a tie
  ];
}
function better(a, b) { // is a strictly better than b?
  const sa = score(a), sb = score(b);
  for (let i = 0; i < sa.length; i++) { if (sa[i] !== sb[i]) return sa[i] > sb[i]; }
  return false;
}

async function run() {
  const doDelete = process.argv.includes('--delete');
  try {
    await mongoose.connect(process.env.MONGO_URI);
    console.log(`Connected to DB: ${mongoose.connection.host}\n`);

    const events = await EventLog.find({
      event_type: 'object',
      keyframe_id: { $nin: [null, ''], $exists: true },
    }).lean();

    const byKf = new Map();
    for (const e of events) {
      const k = String(e.keyframe_id);
      if (!byKf.has(k)) byKf.set(k, []);
      byKf.get(k).push(e);
    }

    const toDelete = [];
    for (const [kf, group] of byKf) {
      if (group.length < 2) continue;
      let keep = group[0];
      for (const e of group) if (better(e, keep)) keep = e;
      const losers = group.filter(e => String(e._id) !== String(keep._id));
      toDelete.push(...losers);
      const names = (keep.details?.item_names || []).join(', ') || '(item)';
      console.log(`keyframe ${kf.slice(0,8)}: ${group.length} rows -> keep 1 (${names}), remove ${losers.length}`);
    }

    console.log(`\nTotal duplicate object rows to remove: ${toDelete.length}`);
    if (toDelete.length === 0) {
      console.log('Nothing to clean up.');
    } else if (!doDelete) {
      console.log('DRY RUN — nothing deleted. Re-run with --delete to apply.');
    } else {
      const ids = toDelete.map(e => e._id);
      const result = await EventLog.deleteMany({ _id: { $in: ids } });
      console.log(`Deleted ${result.deletedCount} duplicate object event(s).`);
      console.log('Kept one row per keyframe; their images are untouched.');
    }

    await mongoose.connection.close();
  } catch (err) { console.error(err); process.exit(1); }
}
run();
