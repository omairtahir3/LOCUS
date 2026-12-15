// One-off cleanup: remove the old "coverage" (Routine check) memory events.
//
// Coverage frames fired every two minutes of quiet and recorded no memory,
// only that the camera was awake. They are no longer written (pipeline.py's
// FRAME_EVENT_KINDS dropped 'coverage') and are filtered out of Memory Search
// and the timeline, but the ones already stored stay until removed here.
//
// SAFE BY DEFAULT: run with no flag to COUNT only (dry run). Pass --delete to
// actually remove them. The Camera Coverage metric is unaffected: it reads
// camera_heartbeat / camera_online, never coverage events.
//
//   node remove_coverage_events.js            # dry run: how many would go
//   node remove_coverage_events.js --delete   # actually delete them
//
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
require('dotenv').config();

const FILTER = { event_type: 'activity', 'details.action': 'coverage' };

async function run() {
  const doDelete = process.argv.includes('--delete');
  try {
    await mongoose.connect(process.env.MONGO_URI);
    console.log(`Connected to DB: ${mongoose.connection.host}`);

    const count = await EventLog.countDocuments(FILTER);
    console.log(`Found ${count} coverage ("Routine check") event(s).`);

    if (count === 0) {
      console.log('Nothing to remove.');
    } else if (!doDelete) {
      console.log('DRY RUN — nothing deleted. Re-run with --delete to remove them.');
    } else {
      const result = await EventLog.deleteMany(FILTER);
      console.log(`Deleted ${result.deletedCount} coverage event(s).`);
      console.log('Note: their keyframe images expire on their own via KEYFRAME_TTL_HOURS.');
    }

    await mongoose.connection.close();
  } catch (err) {
    console.error(err);
    process.exit(1);
  }
}

run();
