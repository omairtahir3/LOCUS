// Repair: point each belonging (object) memory event at the frame captured
// NEAREST its own time, so memory search shows a recent picture of that moment
// instead of an older one reused from earlier in the visit.
//
// Why this is needed: before the item_indexer fix, a continuing sighting reused
// a frame stored earlier in the same "nowhere" stretch -- e.g. the 9:41 event
// pointed at the 9:10 frame. The live feed DID save a frame at 9:41 (as a scene
// keyframe); this re-links the event to it.
//
// How a frame's capture time is read: its file mtime on disk. Frames live under
// <keyframe_storage>/<user>/<date>/<uuid>.jpg (and the item/social/activity
// stores). A frame is only a candidate if it is actually on disk, so the image
// will resolve.
//
// SAFE BY DEFAULT: dry run unless --apply is passed.
//   node repoint_object_frames.js            # show proposed repoints
//   node repoint_object_frames.js --apply    # write them
//
const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
require('dotenv').config();

// Where the AI backend writes frames (sibling of web_app under the repo root).
const AI = path.resolve(__dirname, '../../ai_backend/keyframe_backend');
const STORES = ['keyframe_storage', 'social_storage', 'activity_storage', 'items_storage']
  .map(s => path.join(AI, s));

const OK_TOLERANCE_MS = 120 * 1000;   // a frame this close to the event is fine, leave it
const MATCH_WINDOW_MS  = 180 * 1000;  // only repoint to a frame within this of the event

// id -> { mtime } for every frame on disk, optionally scoped to one user folder.
function indexFrames(userHex) {
  const map = new Map();
  for (const store of STORES) {
    const base = userHex ? path.join(store, userHex) : store;
    if (!fs.existsSync(base)) continue;
    const stack = [base];
    while (stack.length) {
      const dir = stack.pop();
      let entries; try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { continue; }
      for (const e of entries) {
        const full = path.join(dir, e.name);
        if (e.isDirectory()) stack.push(full);
        else if (e.name.endsWith('.jpg')) {
          const id = e.name.replace(/\.jpg$/, '');
          try { map.set(id, fs.statSync(full).mtimeMs); } catch {}
        }
      }
    }
  }
  return map;
}

function nearest(frames, tMs) {
  let best = null, bestDiff = Infinity;
  for (const [id, mtime] of frames) {
    const diff = Math.abs(mtime - tMs);
    if (diff < bestDiff) { bestDiff = diff; best = id; }
  }
  return { id: best, diff: bestDiff };
}

async function run() {
  const apply = process.argv.includes('--apply');
  try {
    await mongoose.connect(process.env.MONGO_URI);
    console.log(`Connected to DB: ${mongoose.connection.host}\n`);

    const events = await EventLog.find({ event_type: 'object' })
      .sort({ timestamp: -1 }).lean();

    const framesByUser = new Map();
    const updates = [];
    let fine = 0, unfixable = 0;

    for (const e of events) {
      const userHex = String(e.user_id);
      if (!framesByUser.has(userHex)) framesByUser.set(userHex, indexFrames(userHex));
      const frames = framesByUser.get(userHex);
      const tMs = new Date(e.timestamp).getTime();
      const label = `${new Date(e.timestamp).toLocaleString()} [${(e.details?.item_names || []).join(', ')}]`;

      const curId = e.keyframe_id ? String(e.keyframe_id) : null;
      // Events with no keyframe are in-hand/unknown sightings that are meant to
      // have no picture and are hidden from memory search. They are not a
      // "stored frame" to make recent, so leave them frameless.
      if (!curId) continue;
      const curMtime = frames.has(curId) ? frames.get(curId) : null;
      if (curMtime !== null && Math.abs(curMtime - tMs) <= OK_TOLERANCE_MS) { fine++; continue; }

      const n = nearest(frames, tMs);
      if (!n.id || n.diff > MATCH_WINDOW_MS) {
        unfixable++;
        console.log(`UNFIXABLE  ${label}  (no on-disk frame within ${MATCH_WINDOW_MS/1000}s; current=${(curId||'none').slice(0,8)})`);
        continue;
      }
      if (n.id === curId) { fine++; continue; }
      updates.push({ _id: e._id, from: curId, to: n.id, diffS: Math.round(n.diff/1000), label });
      console.log(`REPOINT    ${label}  ${(curId||'none').slice(0,8)} -> ${n.id.slice(0,8)}  (frame is ${Math.round(n.diff/1000)}s from the event)`);
    }

    console.log(`\nAlready recent: ${fine}   To repoint: ${updates.length}   Unfixable (frame expired): ${unfixable}`);
    if (updates.length && apply) {
      for (const u of updates) await EventLog.updateOne({ _id: u._id }, { $set: { keyframe_id: u.to } });
      console.log(`\nApplied ${updates.length} repoint(s).`);
    } else if (updates.length) {
      console.log('\nDRY RUN — nothing written. Re-run with --apply to repoint.');
    }

    await mongoose.connection.close();
  } catch (err) { console.error(err); process.exit(1); }
}
run();
