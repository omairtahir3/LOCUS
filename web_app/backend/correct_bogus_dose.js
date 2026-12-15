// Correct one bogus auto-verified Panadol dose (15 Dec 2026, ~10:44 pm).
//
// The pipeline auto-confirmed a dose that was never taken: the "pill in hand"
// frame was an open, empty hand, and "hand to mouth" scored high on a frame
// looking down at the desk. Visual review confirmed no pill. This resets that
// one dose to needs_verification -- the state the fixed logic would produce --
// so a human can confirm or reject it, rather than leaving a false "taken".
//
// Targets two specific documents by id (not a bulk operation):
//   MedicationLog 6b217c5a7312667ceed1690a   taken -> needs_verification
//   EventLog      6b217c5a4e79ac07c3c7483a   confirmed -> needs_verification
//
// SAFE BY DEFAULT: dry run unless --apply is passed.
//   node correct_bogus_dose.js            # show current + proposed
//   node correct_bogus_dose.js --apply    # write the correction
//
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
const MedicationLog = require('./models/MedicationLog');
require('dotenv').config();

const LOG_ID = '6b217c5a7312667ceed1690a';
const EVENT_ID = '6b217c5a4e79ac07c3c7483a';

async function run() {
  const apply = process.argv.includes('--apply');
  try {
    await mongoose.connect(process.env.MONGO_URI);

    const log = await MedicationLog.findById(LOG_ID).lean();
    const ev = await EventLog.findById(EVENT_ID).lean();
    if (!log || !ev) { console.log('Target document(s) not found; nothing to do.'); await mongoose.connection.close(); return; }

    console.log('BEFORE:');
    console.log(`  MedicationLog ${LOG_ID}: status=${log.status} taken_at=${log.taken_at} method=${log.verification_method}`);
    console.log(`  EventLog      ${EVENT_ID}: verification_status=${ev.verification_status}`);

    console.log('\nPROPOSED:');
    console.log(`  MedicationLog -> status=needs_verification, taken_at=null, verification_method=null`);
    console.log(`  EventLog      -> verification_status=needs_verification`);

    if (!apply) { console.log('\nDRY RUN — nothing written. Re-run with --apply.'); await mongoose.connection.close(); return; }

    await MedicationLog.updateOne({ _id: LOG_ID },
      { $set: { status: 'needs_verification', taken_at: null, verification_method: null } });
    await EventLog.updateOne({ _id: EVENT_ID },
      { $set: { verification_status: 'needs_verification' } });

    console.log('\nApplied. The dose now awaits confirmation instead of showing as taken.');
    await mongoose.connection.close();
  } catch (err) { console.error(err); process.exit(1); }
}
run();
