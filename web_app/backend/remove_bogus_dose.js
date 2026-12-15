// Fully remove the bogus auto-verified Panadol dose (15 Dec 2026, ~10:44 pm).
//
// Visual review confirmed it was never taken (empty hand in the "pill in hand"
// frame; "hand to mouth" scored on a frame looking down at the desk). This:
//   1. deletes its 3 medicine-evidence frames (.jpg + .json) from disk, so they
//      leave the medicine-evidence screen (which globs that folder), and
//   2. deletes the medication_intake EventLog, so it leaves the live feed, and
//   3. reverts the scheduled dose (MedicationLog) to 'scheduled' -- the
//      pre-detection state, as if the false detection never happened.
//
// SAFE BY DEFAULT: dry run unless --apply is passed.
//   node remove_bogus_dose.js            # show exactly what would be removed
//   node remove_bogus_dose.js --apply    # remove it
//
const fs = require('fs');
const path = require('path');
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
const MedicationLog = require('./models/MedicationLog');
require('dotenv').config();

const EVENT_ID = '6b217c5a4e79ac07c3c7483a';
const LOG_ID = '6b217c5a7312667ceed1690a';
const FRAME_IDS = [
  '13a32277-1b5d-4729-8285-7054b4c7e788',
  'c023ae74-8a22-4f79-8029-c5c6e2c8a3c1',
  'ea7166b1-9aba-46b9-912d-52e552c4557b',
];
const MED_STORE = path.resolve(__dirname, '../../ai_backend/keyframe_backend/medications_storage');

// Find the .jpg and .json for a frame id anywhere under medications_storage.
function filesFor(id) {
  const out = [];
  if (!fs.existsSync(MED_STORE)) return out;
  const stack = [MED_STORE];
  while (stack.length) {
    const dir = stack.pop();
    let entries; try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { continue; }
    for (const e of entries) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) stack.push(full);
      else if (e.name === `${id}.jpg` || e.name === `${id}.json`) out.push(full);
    }
  }
  return out;
}

async function run() {
  const apply = process.argv.includes('--apply');
  try {
    await mongoose.connect(process.env.MONGO_URI);

    const files = FRAME_IDS.flatMap(filesFor);
    const ev = await EventLog.findById(EVENT_ID).lean();
    const log = await MedicationLog.findById(LOG_ID).lean();

    console.log('Evidence frame files to delete:');
    files.forEach(f => console.log('  ' + f));
    console.log(`\nEventLog ${EVENT_ID}: ${ev ? 'exists (will delete)' : 'not found'}`);
    console.log(`MedicationLog ${LOG_ID}: ${log ? `status=${log.status} (will set -> scheduled)` : 'not found'}`);

    if (!apply) { console.log('\nDRY RUN — nothing removed. Re-run with --apply.'); await mongoose.connection.close(); return; }

    let deleted = 0;
    for (const f of files) { try { fs.unlinkSync(f); deleted++; } catch (e) { console.log(`  could not delete ${f}: ${e.message}`); } }
    const evRes = ev ? await EventLog.deleteOne({ _id: EVENT_ID }) : { deletedCount: 0 };
    if (log) await MedicationLog.updateOne({ _id: LOG_ID },
      { $set: { status: 'scheduled', taken_at: null, verification_method: null } });

    console.log(`\nRemoved ${deleted} file(s), ${evRes.deletedCount} event, and reset the dose to 'scheduled'.`);
    await mongoose.connection.close();
  } catch (err) { console.error(err); process.exit(1); }
}
run();
