// Inspect (default) and optionally reset (--apply) conversation events whose
// summary ended as 'failed', so the monitor will retry them with the new
// fail-over + retry logic. READ-ONLY unless --apply is passed.
require('dotenv').config();
const mongoose = require('mongoose');
const EventLog = require('./models/EventLog');

const APPLY = process.argv.includes('--apply');

(async () => {
  await mongoose.connect(process.env.MONGO_URI || process.env.MONGODB_URI);

  const failed = await EventLog.find({
    event_type: { $in: ['social_interaction', 'unknown_face'] },
    'details.conversation.summary_status': 'failed',
    'details.conversation.transcript': { $exists: true, $ne: '' },
  }).sort({ timestamp: -1 }).lean();

  console.log(`Found ${failed.length} failed conversation(s) with a transcript still on them:\n`);
  for (const e of failed) {
    const c = e.details.conversation;
    console.log(`  ${e._id}  ${e.timestamp.toISOString()}  attempts=${c.summary_attempts || 0}  reason=${c.summary_reason || '-'}  tlen=${(c.transcript||'').length}`);
  }

  if (!failed.length) { await mongoose.disconnect(); return; }

  if (!APPLY) {
    console.log('\nDry run. Re-run with --apply to reset these to pending (attempts cleared) so the monitor retries them.');
    await mongoose.disconnect();
    return;
  }

  const ids = failed.map(e => e._id);
  const res = await EventLog.updateMany(
    { _id: { $in: ids } },
    { $set: {
        'details.conversation.summary_status': 'pending',
        'details.conversation.summary_attempts': 0,
      },
      $unset: {
        'details.conversation.summary_reason': '',
        'details.conversation.summarised_at': '',
      },
    },
  );
  console.log(`\nReset ${res.modifiedCount} conversation(s) to pending. The running backend will summarise them within one monitor pass.`);
  await mongoose.disconnect();
})().catch(e => { console.error(e); process.exit(1); });
