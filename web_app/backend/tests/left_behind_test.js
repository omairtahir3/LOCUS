/**
 * Core FE-4 — "you walked away and left it there."
 *
 * WHY THIS EXISTS
 *
 * checkLeftBehind is the half of FE-4 that answers the specification's
 * doorway item-check, and until now it had no tests at all. Its sibling
 * checkOutdoorItemLost (FE-12, things left somewhere away from home) is
 * covered in outdoor_test.js; this one, which fires indoors and is the path
 * that actually runs, was not.
 *
 * It is also the check most able to be wrong in the direction that matters.
 * A missed alert is a belonging left behind. A false alert tells someone with
 * dementia they have lost something they are looking straight at, and the
 * system has done exactly that: on 5 October the wearer's phone, keys and
 * earbuds sat on the desk in plain view, the indexer kept refreshing
 * last_visible_at, and all three were reported as left behind anyway because
 * no NEW row had been written. Several of the tests below exist only to hold
 * that door shut.
 *
 * Two triggers, deliberately unequal:
 *
 *   Trigger 1  a room session closed since the last run, so the wearer has
 *              walked out of somewhere. Names the room. Almost never fires --
 *              0 of the 60 most recent item events fell inside a named room
 *              session -- so it is a bonus, not the mechanism.
 *   Trigger 2  no room at all. The item stopped being visible. This is the one
 *              that has to work, and it behaves the same upstairs, downstairs
 *              and in rooms the classifier will never learn to name.
 *
 * ponytail: `node:test` and `node:assert` from the standard library; the
 * mongoose models are patched in place for the length of each test. Same
 * approach as routine_test.js and outdoor_test.js.
 *
 *     node --test web_app/backend/tests/left_behind_test.js
 */
const { test } = require('node:test');
const assert = require('node:assert/strict');

const monitor = require('../utils/routineMonitor');
const EventLog = require('../models/EventLog');
const RoutineFinding = require('../models/RoutineFinding');

const { LEFT_BEHIND_AFTER_MIN, ITEM_GONE_MIN, LEFT_BEHIND_WINDOW_MIN } = monitor;
// Not exported; named here so the arithmetic below is readable rather than
// magic. An item seen more than a minute after the wearer left a room is an
// item they took with them.
const EXIT_TOLERANCE_MS = 60 * 1000;

function query(rows) {
  const q = {
    sort: () => q, limit: () => q, select: () => q,
    lean: async () => rows,
    then: (res, rej) => Promise.resolve(rows).then(res, rej),
  };
  return q;
}

async function withStubs(pairs, fn) {
  const saved = pairs.map(([obj, key]) => [obj, key, obj[key]]);
  try {
    for (const [obj, key, impl] of pairs) obj[key] = impl;
    return await fn();
  } finally {
    for (const [obj, key, orig] of saved) obj[key] = orig;
  }
}

const USER = { _id: 'u1', name: 'Osaid' };
// Fixed, so "ten minutes ago" means the same thing on every run and a test
// cannot pass or fail on the clock.
const NOW = new Date('2026-12-03T12:00:00Z');
const ago = mins => new Date(+NOW - mins * 60000);

/** One stored sighting of a belonging. */
function sighting({
  itemId = 'phone', name = 'Phone', minsAgo = 30,
  placement = 'placed', visibleMinsAgo = null, kf = 'kf-1',
} = {}) {
  return {
    _id: `e-${itemId}-${minsAgo}`,
    timestamp: ago(minsAgo),
    keyframe_id: kf,
    details: {
      action: 'item_seen',
      last_visible_at: visibleMinsAgo === null ? null : ago(visibleMinsAgo),
      items: [{ enrolled_item_id: itemId, matched_item: name, placement }],
    },
  };
}

/** A room visit that has ended. */
function roomSession({ room = 'bedroom', startMinsAgo = 40, durationSec = 600 } = {}) {
  return {
    _id: 's1', timestamp: ago(startMinsAgo),
    details: { action: 'scene_session', scene: room, duration_seconds: durationSec },
  };
}

/**
 * Run the check against a hand-built world.
 *
 * `watching` is whether the camera produced anything after the sighting.
 * `seenSince` is whether a later object event names the item. `roomAt` is what
 * the trigger-2 room lookup finds, which only changes the wording.
 */
async function run({
  sightings = [], sessions = [], seenSince = false, watching = true,
  roomAt = null, createThrows = null, sinceRun = ago(5),
} = {}) {
  const made = [];
  const out = await withStubs([
    [EventLog, 'find', q => query(
      q['details.action'] === 'scene_session' ? sessions : sightings)],
    [EventLog, 'exists', async q => (
      // Two different questions reach this. The camera-liveness one names an
      // action; the "has it been seen since" one does not.
      q['details.action'] ? (watching ? { _id: 'hb' } : null)
                          : (seenSince ? { _id: 'later' } : null))],
    [EventLog, 'findOne', () => query(roomAt)],
    [RoutineFinding, 'create', async doc => {
      if (createThrows) throw createThrows;
      made.push(doc);
      return doc;
    }],
  ], () => monitor.checkLeftBehind(USER, sinceRun, NOW));
  return { out, made };
}

// ───────────────────────────────────────────────────────────────────────────
// Trigger 2 · no room needed. This is the one that has to work.
// ───────────────────────────────────────────────────────────────────────────

test('FE-4 a belonging put down and not seen since is reported', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: LEFT_BEHIND_AFTER_MIN + 5 })],
  });
  assert.equal(out.length, 1, 'put down, gone, camera still running');
  assert.equal(out[0].evidence.item_name, 'Phone');
  assert.equal(out[0].evidence.room, null,
    'no room was known, and that does not block the alert -- it only makes the '
    + 'wording less specific');
});

test('FE-4 a belonging last seen IN A HAND went with them', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 60, placement: 'in_hand' })],
  });
  assert.deepEqual(out, [],
    'the strongest signal there is: we watched them pick it up. Reporting this '
    + 'as left behind is the alert that destroys trust in the rest');
  // Trigger 2 guards this twice -- `if (s.inHand) continue` and
  // `if (!s.placed) continue` -- and the two are derived from the same
  // `placement` field, so either alone is sufficient and removing just one
  // changes nothing. Mutation testing shows both surviving individually and
  // this test failing the moment both go. That is redundancy in the source,
  // not a hole here: there is no behaviour that distinguishes them.
});

test('FE-4 a belonging still in view is not "left behind"', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 90, visibleMinsAgo: 0 })],
  });
  assert.deepEqual(out, [],
    'the 5 October failure: logged once at 03:xx, refreshed every frame since, '
    + 'and reported as lost while the wearer looked straight at it');
});

test('FE-4 silence while the camera is off is not evidence of anything', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 120 })],
    watching: false,
  });
  assert.deepEqual(out, [],
    '"not seen again" only means nobody was looking');
});

test('FE-4 a refreshed sighting gets the short window, an unrefreshed one does not',
  async () => {
    const gap = (ITEM_GONE_MIN + LEFT_BEHIND_AFTER_MIN) / 2;   // between the two
    assert.ok(ITEM_GONE_MIN < gap && gap < LEFT_BEHIND_AFTER_MIN,
      `the two waits must differ for this test to mean anything: ` +
      `${ITEM_GONE_MIN} and ${LEFT_BEHIND_AFTER_MIN}`);

    const refreshed = await run({
      sightings: [sighting({ minsAgo: 90, visibleMinsAgo: gap })],
    });
    assert.equal(refreshed.out.length, 1,
      `with a refresh, silence means it left the view, so ${ITEM_GONE_MIN} min is enough`);

    const plain = await run({ sightings: [sighting({ minsAgo: gap })] });
    assert.deepEqual(plain.out, [],
      'without one, silence only means it has not been logged again, which the '
      + 'dedup gate guarantees anyway -- so the cautious wait still applies');
  });

test('FE-4 a belonging only just put down is left alone', async () => {
  const { out } = await run({ sightings: [sighting({ minsAgo: 1 })] });
  assert.deepEqual(out, [], 'a glance away is not a departure');
});

test('FE-4 two things left on one desk are two alerts', async () => {
  const { out } = await run({
    sightings: [
      sighting({ itemId: 'phone', name: 'Phone', minsAgo: 30 }),
      sighting({ itemId: 'keys', name: 'Car Keys', minsAgo: 30 }),
    ],
  });
  assert.equal(out.length, 2, 'every belonging is tracked independently');
  assert.deepEqual(out.map(f => f.evidence.item_name).sort(), ['Car Keys', 'Phone']);
});

test('FE-4 only the NEWEST sighting of an item decides', async () => {
  // Sorted newest first, as the query returns them: picked up again at 2 min,
  // after having been put down at 40.
  const { out } = await run({
    sightings: [
      sighting({ minsAgo: 2, placement: 'in_hand' }),
      sighting({ minsAgo: 40, placement: 'placed' }),
    ],
  });
  assert.deepEqual(out, [],
    'keyed by string: an ObjectId key compares by reference, so every sighting '
    + 'looked new, the OLDEST won, and an item picked up again still reported '
    + 'as left behind');
});

test('FE-4 a sighting with no enrolled identity is not a belonging', async () => {
  const anon = sighting({ minsAgo: 60 });
  delete anon.details.items[0].enrolled_item_id;
  const { out } = await run({ sightings: [anon] });
  assert.deepEqual(out, [],
    'an unmatched detection names nothing the wearer could go back for');
});

// ───────────────────────────────────────────────────────────────────────────
// Trigger 1 · a room session closed, so they have walked out of somewhere
// ───────────────────────────────────────────────────────────────────────────

test('FE-4 leaving a room names the room it was left in', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 35 })],          // inside the visit
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 })],  // ended at -30
  });
  assert.equal(out.length, 1);
  assert.equal(out[0].evidence.room, 'bedroom',
    'only trigger 1 can name a room here, so this proves which one fired');
  assert.match(out[0].message, /bedroom/,
    'and the wearer is told where to go back to');
});

test('FE-4 a belonging seen AFTER they left that room went with them', async () => {
  // Seen at -5, well after the visit ended at -30, and too recent for trigger 2.
  const { out } = await run({
    sightings: [sighting({ minsAgo: 5 })],
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 })],
  });
  assert.deepEqual(out, [],
    'reporting this as left behind would be exactly backwards');
});

test('FE-4 a later sighting anywhere cancels the room alert', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 35 })],
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 })],
    seenSince: true,
    watching: false,     // so trigger 2 cannot raise it either
  });
  assert.deepEqual(out, [], 'it has been seen since; it is not still in there');
});

test('FE-4 leaving a room does not override "still in view"', async () => {
  // The 5 October failure again, but down the OTHER path. Trigger 1 has its own
  // copy of this guard, and it was added later than trigger 2's: the comment in
  // the source says "Trigger 2 below was written to avoid precisely this and
  // reads last_visible_at; this one never learned." Both are checked here,
  // because a regression in either one produces the same bad alert.
  const { out } = await run({
    sightings: [sighting({ minsAgo: 35, visibleMinsAgo: 0 })],  // seen inside, still visible
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 })],
  });
  assert.deepEqual(out, [],
    'the wearer left the room, but the camera can still see the thing, so it '
    + 'did not stay behind in there');
});

test('FE-4 a room visit the wearer is still inside raises nothing', async () => {
  // The sighting predates the visit by more than the grace window, so it was
  // not seen in this room at all.
  const { out } = await run({
    sightings: [sighting({ minsAgo: 90, visibleMinsAgo: 0 })],
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 })],
  });
  assert.deepEqual(out, [],
    `seen ${90 - 40}min before the visit even began, outside the `
    + `${LEFT_BEHIND_WINDOW_MIN}min tolerance`);
});

test('FE-4 one alert per item, even when both triggers would fire', async () => {
  const { out } = await run({
    sightings: [sighting({ minsAgo: 35 })],
    sessions: [roomSession({ startMinsAgo: 40, durationSec: 600 }),
               roomSession({ startMinsAgo: 38, durationSec: 480 })],
  });
  assert.equal(out.length, 1, 'two sessions, one belonging, one alert');
});

// ───────────────────────────────────────────────────────────────────────────
// The finding itself
// ───────────────────────────────────────────────────────────────────────────

test('FE-4 the finding carries what the wearer needs to find it again', async () => {
  const { made } = await run({ sightings: [sighting({ minsAgo: 30, kf: 'kf-9' })] });
  assert.equal(made.length, 1);
  const f = made[0];
  assert.equal(f.kind, 'left_behind');
  assert.equal(f.severity, 'info', 'a belonging on a desk is not an emergency');
  assert.equal(f.evidence.item_id, 'phone');
  assert.equal(f.evidence.keyframe_id, 'kf-9', 'the picture of where it is');
  assert.deepEqual(f.evidence.last_seen_at, ago(30));
  assert.equal(f.evidence.item_name, 'Phone', 'the stored name keeps its case');
  assert.match(f.title, /your phone behind/,
    'but the SENTENCE lowercases it, because "You left your Phone behind" reads '
    + 'like a product name rather than their phone');
});

test('FE-4 a plural belonging is spoken about in the plural', async () => {
  const { made } = await run({
    sightings: [sighting({ itemId: 'keys', name: 'Car Keys', minsAgo: 30 })],
  });
  assert.match(made[0].title, /your car keys behind/);
  assert.match(made[0].message, /were put down/,
    '"was put down" for a set of keys is the kind of wrong that makes the '
    + 'whole alert sound machine-written');
  assert.match(made[0].message, /They should still be there/);
});

test('FE-4 the dedup key pins one finding per item per sighting', async () => {
  const { made } = await run({ sightings: [sighting({ minsAgo: 30 })] });
  assert.equal(made[0].dedup_key,
    `u1:leftbehind:phone:${Math.floor(+ago(30) / 1000)}`,
    'the sighting is in the key, so the same put-down cannot be reported twice '
    + 'while a later one still can');
});

test('FE-4 a duplicate the database rejects is dropped, not thrown', async () => {
  const dup = Object.assign(new Error('dup'), { code: 11000 });
  const { out } = await run({
    sightings: [sighting({ minsAgo: 30 })],
    createThrows: dup,
  });
  assert.deepEqual(out, [],
    'the unique index is the real guard; hitting it is routine, not an error');
});
