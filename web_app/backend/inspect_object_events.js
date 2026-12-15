// READ-ONLY diagnostic: show recent object (belonging) events and the fields
// that decide whether each one is a *new* sighting (placement, scene, new_place).
// Nothing is written or deleted. Usage:
//   node inspect_object_events.js [limit]
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');
require('dotenv').config();

async function run() {
  const limit = Number(process.argv[2]) || 12;
  try {
    await mongoose.connect(process.env.MONGO_URI);
    const events = await EventLog.find({ event_type: 'object' })
      .sort({ timestamp: -1 }).limit(limit).lean();

    console.log(`\nLast ${events.length} object events (newest first):\n`);
    for (const e of events) {
      const d = e.details || {};
      const items = (d.items || []).map(it =>
        `${it.matched_item || it.name || '?'}[placement=${it.placement}, new_place=${it.new_place}, scene=${it.scene ?? '-'}]`
      ).join('  ');
      console.log(
        `${new Date(e.timestamp).toLocaleString()}  kf=${String(e.keyframe_id || '-').slice(0,8)}  ` +
        `event.placement=${d.placement}  id_conf=${d.identity_confidence}\n   items: ${items || d.item_names}\n`
      );
    }
    await mongoose.connection.close();
  } catch (err) { console.error(err); process.exit(1); }
}
run();
