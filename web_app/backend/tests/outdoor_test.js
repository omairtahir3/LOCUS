/**
 * Core FE-12, FE-13 and FE-15 — outdoor item tracking, from GPS.
 *
 * WHY THESE EXIST
 *
 * The outdoor path was the only substantial feature in the project with no
 * test at all. It was carrying a comment saying UNVALIDATED, which read as
 * "this might not work" when what was actually missing was a test, not a
 * mechanism. These cover the decisions the feature is made of:
 *
 *   FE-13  where the wearer is, and whether a fix may be trusted at all
 *   FE-12  whether an item seen earlier has been left behind
 *   FE-15  that a finding carries the GPS, keyframe and timestamp an
 *          escalation to a caregiver needs
 *
 * ponytail: no jest, no mocha, no sinon. Node 22 ships `node:test` and
 * `node:assert`, and mongoose models are plain objects whose query methods can
 * be replaced for the length of a test. Adding a framework and a mocking
 * library to run eighteen assertions would have been the larger change.
 *
 *     node --test web_app/backend/tests/
 */
const { test } = require('node:test');
const assert = require('node:assert/strict');

const outdoor = require('../utils/outdoor');
const monitor = require('../utils/routineMonitor');
const LocationLog = require('../models/LocationLog');
const User = require('../models/User');
const EventLog = require('../models/EventLog');
const RoutineFinding = require('../models/RoutineFinding');

const { HOME_RADIUS_M, MAX_FIX_ACCURACY_M, HOME_INFER_MIN_FIXES, HOME_INFER_MIN_NIGHTS } = outdoor;

/** A stand-in for a mongoose Query: chainable, and awaitable at any point. */
function query(rows) {
  const q = {
    sort: () => q,
    limit: () => q,
    select: () => q,
    lean: async () => rows,
    then: (res, rej) => Promise.resolve(rows).then(res, rej),
  };
  return q;
}

/** Swap methods onto an object, run fn, then put the originals back. */
async function withStubs(pairs, fn) {
  const saved = pairs.map(([obj, key]) => [obj, key, obj[key]]);
  try {
    for (const [obj, key, impl] of pairs) obj[key] = impl;
    return await fn();
  } finally {
    for (const [obj, key, orig] of saved) obj[key] = orig;
  }
}

const HOME = { lat: 33.7118, lng: 73.0940 };
/** A point `m` metres due north of `from` (1 deg latitude ~ 111,195 m). */
const northOf = (from, m) => ({ lat: from.lat + m / 111195, lng: from.lng });

// ───────────────────────────────────────────────────────────────────────────
// FE-13 · the geometry
// ───────────────────────────────────────────────────────────────────────────

test('FE-13 haversine measures a known distance', () => {
  // One degree of latitude is 111.195 km on a sphere of this radius.
  const d = outdoor.haversineM({ lat: 33, lng: 73 }, { lat: 34, lng: 73 });
  assert.ok(Math.abs(d - 111195) < 250, `one degree of latitude read as ${d.toFixed(0)} m`);
});

test('FE-13 haversine is zero for one place', () => {
  assert.equal(outdoor.haversineM(HOME, HOME), 0);
});

test('FE-13 the northOf helper agrees with haversine', () => {
  // Guards the rest of this file: every distance case below is built with it.
  const d = outdoor.haversineM(HOME, northOf(HOME, 300));
  assert.ok(Math.abs(d - 300) < 5, `300 m north measured ${d.toFixed(1)} m`);
});

// ───────────────────────────────────────────────────────────────────────────
// FE-13 · which fixes may be trusted
// ───────────────────────────────────────────────────────────────────────────

test('FE-13 a fix worse than the accuracy bar is walked past, not returned', async () => {
  const good = { lat: 33.7, lng: 73.0, accuracy: 20, timestamp: new Date() };
  await withStubs([[LocationLog, 'find', () => query([
    { lat: 33.9, lng: 73.9, accuracy: MAX_FIX_ACCURACY_M + 50, timestamp: new Date() },
    good,
  ])]], async () => {
    const fix = await outdoor.latestFix('u1');
    assert.equal(fix, good, 'the 150 m fix should have been skipped for the 20 m one');
  });
});

test('FE-13 no trustworthy fix yields null, never a bad one', async () => {
  await withStubs([[LocationLog, 'find', () => query([
    { lat: 33.9, lng: 73.9, accuracy: 400, timestamp: new Date() },
  ])]], async () => {
    assert.equal(await outdoor.latestFix('u1'), null);
  });
});

// ───────────────────────────────────────────────────────────────────────────
// FE-13 · inferring home from where the phone sleeps
// ───────────────────────────────────────────────────────────────────────────

/** `n` overnight fixes spread across `nights` separate nights. */
function nightFixes(n, nights, point = HOME, accuracy = 15) {
  const out = [];
  for (let i = 0; i < n; i++) {
    const d = new Date(2026, 10, 10 + (i % nights), 2, (i * 7) % 60);
    out.push({ lat: point.lat, lng: point.lng, accuracy, timestamp: d });
  }
  return out;
}

test('FE-13 too few overnight fixes means home is unknown, not guessed', async () => {
  await withStubs([[LocationLog, 'find', () => query(nightFixes(HOME_INFER_MIN_FIXES - 1, 4))]],
    async () => assert.equal(await outdoor.inferHomeLocation('u1'), null));
});

test('FE-13 fixes from too few separate nights are refused', async () => {
  await withStubs([[LocationLog, 'find', () => query(nightFixes(40, HOME_INFER_MIN_NIGHTS - 1))]],
    async () => assert.equal(await outdoor.inferHomeLocation('u1'), null));
});

test('FE-13 daytime fixes are ignored however many there are', async () => {
  const daytime = Array.from({ length: 60 }, (_, i) => ({
    lat: 33.9, lng: 73.9, accuracy: 10, timestamp: new Date(2026, 10, 10 + (i % 5), 14, i % 60),
  }));
  await withStubs([[LocationLog, 'find', () => query(daytime)]],
    async () => assert.equal(await outdoor.inferHomeLocation('u1'), null,
      'only the 01:00-05:00 window should count toward home'));
});

test('FE-13 home is the median, so one wild night cannot move it', async () => {
  const fixes = nightFixes(30, 5);
  // One fix 50 km away. A mean would be dragged hundreds of metres; a median
  // should not move at all.
  fixes.push({ lat: HOME.lat + 0.45, lng: HOME.lng, accuracy: 10,
               timestamp: new Date(2026, 10, 12, 3, 0) });
  await withStubs([[LocationLog, 'find', () => query(fixes)]], async () => {
    const home = await outdoor.inferHomeLocation('u1');
    assert.ok(home, 'home should have been inferred');
    const off = outdoor.haversineM(HOME, home);
    assert.ok(off < 5, `the outlier moved the inferred home by ${off.toFixed(1)} m`);
    assert.equal(home.inferred, true);
  });
});

// ───────────────────────────────────────────────────────────────────────────
// FE-13 · indoors or outdoors
// ───────────────────────────────────────────────────────────────────────────

async function statusFor(distanceM, homeOnUser = HOME) {
  const fix = { ...northOf(HOME, distanceM), accuracy: 20, timestamp: new Date() };
  return withStubs([
    [LocationLog, 'find', () => query([fix])],
    [User, 'findByIdAndUpdate', async () => ({})],
  ], () => outdoor.outdoorStatus({ _id: 'u1', name: 'T', home_location: homeOnUser }));
}

test('FE-13 inside the home radius is not outdoors', async () => {
  const s = await statusFor(HOME_RADIUS_M - 60);
  assert.equal(s.outdoors, false, `${s.distance_m?.toFixed(0)} m should read as home`);
});

test('FE-13 beyond the home radius is outdoors', async () => {
  const s = await statusFor(HOME_RADIUS_M + 200);
  assert.equal(s.outdoors, true);
  assert.ok(s.distance_m > HOME_RADIUS_M);
});

test('FE-13 an unknowable location is null, which the monitor treats as "do nothing"', async () => {
  // No home set and not enough history to infer one.
  const s = await withStubs([
    [LocationLog, 'find', () => query([])],
    [User, 'findByIdAndUpdate', async () => ({})],
  ], () => outdoor.outdoorStatus({ _id: 'u1', name: 'T', home_location: null }));
  assert.equal(s, null, 'unknown must never collapse to false, which would read as indoors');
});

// ───────────────────────────────────────────────────────────────────────────
// FE-12 · has an item been left behind?
// ───────────────────────────────────────────────────────────────────────────

const KEYFRAME = 'kf-abc-123';

/** One outdoor sighting of "Phone", `m` metres north of home. */
function sighting(m, at = new Date(Date.now() - 20 * 60000)) {
  return [{
    timestamp: at, keyframe_id: KEYFRAME,
    location: northOf(HOME, m),
    details: { items: [{ enrolled_item_id: 'item-1', matched_item: 'Phone' }] },
  }];
}

/** Run checkOutdoorItemLost with the wearer `nowAtM` metres from home. */
async function runItemLost(sightings, nowAtM) {
  const created = [];
  return withStubs([
    [outdoor, 'outdoorStatus', async () => ({
      outdoors: true, distance_m: nowAtM, fix: { ...northOf(HOME, nowAtM), accuracy: 20 },
    })],
    [EventLog, 'find', () => query(sightings)],
    [RoutineFinding, 'create', async doc => { created.push(doc); return doc; }],
  ], async () => {
    const out = await monitor.checkOutdoorItemLost(
      { _id: 'u1', name: 'T', home_location: HOME }, new Date());
    return { out, created };
  });
}

test('FE-12 indoors or unknown raises nothing at all', async () => {
  for (const status of [null, { outdoors: false, fix: {}, distance_m: 10 }]) {
    const found = await withStubs([[outdoor, 'outdoorStatus', async () => status]],
      () => monitor.checkOutdoorItemLost({ _id: 'u1', name: 'T', home_location: HOME }, new Date()));
    assert.deepEqual(found, [], 'a wearer who is not known to be out must not be alerted');
  }
});

test('FE-12 an item left further back than the move radius is raised', async () => {
  const atM = 400 + monitor.ITEM_LOST_MOVE_RADIUS_M + 50;
  const { out, created } = await runItemLost(sighting(400), atM);
  assert.equal(out.length, 1, 'walking away from the last sighting should raise one finding');
  assert.equal(created[0].kind, 'item_lost');
  assert.equal(created[0].severity, 'urgent');
});

test('FE-12 an item still within the move radius is left alone', async () => {
  const atM = 400 + monitor.ITEM_LOST_MOVE_RADIUS_M - 25;
  const { out } = await runItemLost(sighting(400), atM);
  assert.deepEqual(out, [], 'the wearer has barely moved; this is not a loss');
});

test('FE-12 a sighting at home is the item being carried out, not left behind', async () => {
  // Seen inside the home radius, then the wearer walked a kilometre.
  const { out } = await runItemLost(sighting(HOME_RADIUS_M - 50), 1000);
  assert.deepEqual(out, [], 'an item seen at home is in the bag, not on the pavement');
});

test('FE-12 only the newest sighting of an item counts', async () => {
  const old = sighting(400, new Date(Date.now() - 90 * 60000))[0];
  const recent = sighting(950, new Date(Date.now() - 5 * 60000))[0];
  // Newest first, as the query sorts them. From the recent sighting the wearer
  // has moved 250 m; from the old one, 800 m. Only one of those is correct.
  const { out, created } = await runItemLost([recent, old], 1200);
  assert.equal(out.length, 1, 'one item, one finding');
  assert.ok(Math.abs(created[0].evidence.moved_m - 250) < 12,
    `distance was measured from the older sighting (moved_m=${created[0].evidence.moved_m})`);
});

// ───────────────────────────────────────────────────────────────────────────
// FE-15 · the finding carries what an escalation needs
// ───────────────────────────────────────────────────────────────────────────

test('FE-15 the finding carries last-seen GPS, a keyframe and a timestamp', async () => {
  const atM = 400 + monitor.ITEM_LOST_MOVE_RADIUS_M + 100;
  const { created } = await runItemLost(sighting(400), atM);
  const e = created[0].evidence;
  assert.equal(e.keyframe_id, KEYFRAME, 'a caregiver needs the picture');
  assert.ok(e.last_seen_at instanceof Date, 'and the time');
  assert.equal(typeof e.last_seen_location.lat, 'number', 'and the place');
  assert.equal(typeof e.last_seen_location.lng, 'number');
  assert.equal(e.item_name, 'Phone', 'named, not an id');
  assert.ok(e.current_location, 'and where the wearer is now, to point them back');
});

test('FE-15 the dedup key pins one finding per item per sighting', async () => {
  const atM = 400 + monitor.ITEM_LOST_MOVE_RADIUS_M + 100;
  const at = new Date(Date.now() - 20 * 60000);
  const { created } = await runItemLost(sighting(400, at), atM);
  assert.equal(created[0].dedup_key, `u1:itemlost:item-1:${Math.floor(+at / 1000)}`,
    'the same item left at the same moment must not alert twice');
});
