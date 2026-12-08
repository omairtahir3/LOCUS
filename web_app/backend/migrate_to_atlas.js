/**
 * One-off copy of locusDB from the local mongod to a hosted cluster (Core FE-9).
 *
 * The MongoDB Database Tools (mongodump/mongorestore) are not installed on this
 * machine, and the whole database is 12 MB across 17 collections, so a copy
 * through the driver that is already a dependency is less work than installing
 * them. ponytail: mongodump is the right tool for a large database; this is not
 * a large database.
 *
 *   SOURCE_URI  defaults to mongodb://127.0.0.1:27017
 *   TARGET_URI  the mongodb+srv:// string from Atlas. Falls back to MONGO_URI
 *               from this folder's .env, so the password need not be typed on
 *               a command line and end up in shell history.
 *   DB_NAME     defaults to locusDB
 *
 * Usage (from web_app/backend):
 *   node migrate_to_atlas.js --dry-run
 *   node migrate_to_atlas.js
 *   node migrate_to_atlas.js --force      # overwrite non-empty target collections
 *
 * Reads only from the source. Never drops anything on the source.
 */

require('dotenv').config();
const { MongoClient } = require('mongodb');

const SOURCE_URI = process.env.SOURCE_URI || 'mongodb://127.0.0.1:27017';
// MONGO_URI is where the Atlas string already lives once the deployment is
// configured, so the ordinary case needs no argument at all. A target that is
// still local would copy the database onto itself, so it is refused below.
const TARGET_URI = process.env.TARGET_URI || process.env.MONGO_URI;
const DB_NAME = process.env.DB_NAME || 'locusDB';
const DRY = process.argv.includes('--dry-run');
const FORCE = process.argv.includes('--force');
const BATCH = 500;

if (!TARGET_URI) {
  console.error('No target. Set MONGO_URI in .env to the Atlas string, or pass it:');
  console.error('  TARGET_URI="mongodb+srv://user:pass@cluster.mongodb.net" node migrate_to_atlas.js');
  process.exit(1);
}
if (TARGET_URI.includes('<db_password>')) {
  console.error('The target still has the <db_password> placeholder in it.');
  console.error('Replace it (brackets included) with the database user password from');
  console.error('Atlas -> Database Access, percent-encoding any of @ : / ? # [ ] %.');
  process.exit(1);
}
if (TARGET_URI === SOURCE_URI || /localhost|127\.0\.0\.1/.test(TARGET_URI)) {
  console.error('The target is the local database. Nothing to copy, and --force');
  console.error('against it would empty each collection before reading it.');
  process.exit(1);
}

(async () => {
  const src = new MongoClient(SOURCE_URI, { serverSelectionTimeoutMS: 5000 });
  // 15 s, not the local 2 s: a TLS handshake across the internet is slower, and
  // a timeout here would look like an empty collection rather than a failure.
  const dst = new MongoClient(TARGET_URI, { serverSelectionTimeoutMS: 15000 });

  await src.connect();
  await dst.connect();
  const from = src.db(DB_NAME);
  const to = dst.db(DB_NAME);

  const names = (await from.listCollections().toArray())
    .map((c) => c.name)
    .filter((n) => !n.startsWith('system.'))
    .sort();

  let copied = 0;
  let skipped = 0;

  for (const name of names) {
    const total = await from.collection(name).countDocuments();
    const already = await to.collection(name).countDocuments();

    if (already > 0 && !FORCE) {
      console.log(`SKIP  ${name.padEnd(20)} target already holds ${already} docs (--force to replace)`);
      skipped += 1;
      continue;
    }
    if (total === 0) {
      console.log(`EMPTY ${name.padEnd(20)} nothing to copy`);
      continue;
    }
    if (DRY) {
      console.log(`WOULD ${name.padEnd(20)} ${total} docs`);
      continue;
    }

    if (already > 0) await to.collection(name).deleteMany({});

    let written = 0;
    let batch = [];
    const cursor = from.collection(name).find({});
    for await (const doc of cursor) {
      batch.push(doc);
      if (batch.length === BATCH) {
        await to.collection(name).insertMany(batch, { ordered: false });
        written += batch.length;
        batch = [];
      }
    }
    if (batch.length) {
      await to.collection(name).insertMany(batch, { ordered: false });
      written += batch.length;
    }

    // Indexes are not carried by insertMany. Mongoose rebuilds the ones its
    // schemas declare on first connect, but anything created by hand would be
    // lost silently, so they are copied here rather than assumed.
    for (const ix of await from.collection(name).indexes()) {
      if (ix.name === '_id_') continue;
      const { key, name: ixName, v, ...opts } = ix;
      try {
        await to.collection(name).createIndex(key, { name: ixName, ...opts });
      } catch (e) {
        console.log(`      index ${ixName} on ${name} not created: ${e.message}`);
      }
    }

    const verified = await to.collection(name).countDocuments();
    const ok = verified === total ? 'ok' : `MISMATCH expected ${total}`;
    console.log(`COPY  ${name.padEnd(20)} ${String(written).padStart(6)} docs -> ${verified} (${ok})`);
    copied += 1;
  }

  console.log(`\n${DRY ? 'Dry run. ' : ''}${copied} collections copied, ${skipped} skipped.`);
  await src.close();
  await dst.close();
})().catch((err) => {
  console.error(`\nFailed: ${err.message}`);
  process.exit(1);
});
