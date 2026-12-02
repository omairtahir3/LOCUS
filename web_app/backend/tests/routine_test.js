/**
 * Core FE-11 (adaptive thresholds), FE-15 (item-loss escalation) and
 * Supporting B FE-1/FE-2 (routine expectations).
 *
 * WHY THESE EXIST
 *
 * All three were complete, wired, reached on schedule — and had never once
 * produced an effect on the live database, because none had been given the
 * input it needs. An audit cannot tell "correct but unexercised" apart from
 * "quietly broken" by reading the code, and that distinction is exactly what a
 * test is for. These supply the input by hand.
 *
 *   FE-11   the nightly analyzer tightens, loosens, holds, and stays in bounds
 *   FE-15   an unacknowledged item loss reaches a caregiver; an acknowledged
 *           one is closed instead
 *   B FE-1  a signal is "expected" only on enough days AND enough recurrence
 *   B FE-2  too few observed days is reported as insufficient, not as false
 *
 * ponytail: `node:test` and `node:assert` from the standard library; the
 * mongoose models are patched in place for the length of each test. See
 * outdoor_test.js for the same approach and the reasoning.
 *
 *     node --test web_app/backend/tests/routine_test.js
 */
const { test } = require('node:test');
const assert = require('node:assert/strict');

const learner = require('../utils/routineLearner');
const monitor = require('../utils/routineMonitor');
const notifier = require('../utils/routineNotifier');
const { analyzeUserThresholds } = require('../utils/thresholdAnalyzer');
const User = require('../models/User');
const EventLog = require('../models/EventLog');
const RoutineFinding = require('../models/RoutineFinding');
const Notification = require('../models/Notification');

const { EXPECTED_RATIO, MIN_DAYS_FOR_EXPECTATIONS } = learner;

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

// ───────────────────────────────────────────────────────────────────────────
// Supporting B FE-1 / FE-2 · when is a signal "expected"?
// ───────────────────────────────────────────────────────────────────────────

/** A profile where `signalKey` was seen in `seen` distinct days at hour 19. */
function profile(seen, observedWeekday, hour = 19) {
  const hist = { weekday: new Array(24).fill(0), weekend: new Array(24).fill(0) };
  hist.weekday[hour] = seen;
  return {
    days_observed: { weekday: observedWeekday, weekend: 0 },
    signals: [{ key: 'scene:bedroom', label: 'bedroom', hist, total: seen }],
  };
}

// A Thursday at 19:30 local, so dayType() reads the weekday histogram.
const THURS_19 = new Date(2026, 11, 3, 19, 30);

test('B FE-2 too few observed days is insufficient, not false', () => {
  const bar = MIN_DAYS_FOR_EXPECTATIONS.weekday;
  const e = learner.expectation(profile(2, bar - 1), 'scene:bedroom', THURS_19);
  assert.equal(e.insufficient, true, 'below the day bar no ratio should be computed');
  assert.equal(e.expected, false);
  assert.equal(e.support, bar - 1, 'the caller is told how many days there were');
});

test('B FE-1 enough days but too little recurrence is not expected', () => {
  const bar = MIN_DAYS_FOR_EXPECTATIONS.weekday;
  // Seen on 3 of 12 days = 0.25, under the 0.6 bar.
  const e = learner.expectation(profile(3, Math.max(bar, 12)), 'scene:bedroom', THURS_19);
  assert.equal(e.insufficient, false, 'the profile is supported');
  assert.equal(e.expected, false, 'but 25% recurrence is not a routine');
  assert.ok(e.ratio < EXPECTED_RATIO);
});

test('B FE-1 enough days and enough recurrence is expected', () => {
  const observed = Math.max(MIN_DAYS_FOR_EXPECTATIONS.weekday, 10);
  const seen = Math.ceil(observed * EXPECTED_RATIO);     // just clears the bar
  const e = learner.expectation(profile(seen, observed), 'scene:bedroom', THURS_19);
  assert.equal(e.expected, true, `${seen}/${observed} should clear ${EXPECTED_RATIO}`);
  assert.ok(e.ratio >= EXPECTED_RATIO);
});

test('B FE-1 the ratio is read from the hour being asked about', () => {
  const observed = Math.max(MIN_DAYS_FOR_EXPECTATIONS.weekday, 10);
  const p = profile(observed, observed, 19);             // every day, but at 19 only
  const at19 = learner.expectation(p, 'scene:bedroom', new Date(2026, 11, 3, 19, 5));
  const at11 = learner.expectation(p, 'scene:bedroom', new Date(2026, 11, 3, 11, 5));
  assert.equal(at19.expected, true, 'expected at the hour it always happens');
  assert.equal(at11.expected, false, 'and not expected eight hours earlier');
});

test('B FE-1 a weekend question reads the weekend histogram', () => {
  const p = profile(20, 20, 19);                         // weekday only; weekend is all zero
  const sunday = new Date(2026, 11, 6, 19, 5);
  const e = learner.expectation(p, 'scene:bedroom', sunday);
  assert.equal(e.expected, false, 'weekday recurrence must not answer a Sunday');
});

test('B FE-1 an unknown signal is insufficient rather than expected', () => {
  const e = learner.expectation(profile(20, 20), 'item:never-seen', THURS_19);
  assert.equal(e.expected, false);
  assert.equal(e.insufficient, true);
});

// ───────────────────────────────────────────────────────────────────────────
// Core FE-11 · the nightly threshold analyzer
// ───────────────────────────────────────────────────────────────────────────

/** A user whose saved thresholds we can inspect afterwards. */
function fakeUser(thresholds) {
  return {
    _id: 'u1',
    confidence_thresholds: thresholds,
    _saved: false,
    isModified() { return true; },
    async save() { this._saved = true; },
  };
}

const DEFAULTS = () => ({
  medication_intake: { auto_verify: 0.85, confirm: 0.70, analyzed_events_count: 0, last_adjusted_at: null },
  unknown_face: { auto_verify: 0.85, confirm: 0.70, analyzed_events_count: 0, last_adjusted_at: null },
});

/** Run the analyzer with `events` borderline reviewed events for both types. */
async function analyze(events, everRejected) {
  const user = fakeUser(DEFAULTS());
  await withStubs([
    [User, 'find', async () => [user]],
    [EventLog, 'find', async () => events],
    [EventLog, 'countDocuments', async () => everRejected],
  ], () => analyzeUserThresholds());
  return user;
}

const reviewed = (n, status) =>
  Array.from({ length: n }, () => ({ verification_status: status, confidence: 0.78 }));

test('FE-11 below the sample size nothing moves', async () => {
  const u = await analyze(reviewed(4, 'rejected'), 4);
  assert.equal(u.confidence_thresholds.medication_intake.auto_verify, 0.85,
    'four events is not evidence about a person');
  assert.equal(u.confidence_thresholds.medication_intake.last_adjusted_at, null);
});

test('FE-11 a high rejection rate tightens the bar', async () => {
  // 12 reviewed, all rejected: rate 1.0, well over the 0.30 bar.
  const u = await analyze(reviewed(12, 'rejected'), 12);
  const t = u.confidence_thresholds.medication_intake;
  assert.ok(t.auto_verify > 0.85, `auto_verify should have risen, got ${t.auto_verify}`);
  assert.ok(t.confirm > 0.70, `confirm should have risen, got ${t.confirm}`);
  assert.ok(t.last_adjusted_at instanceof Date, 'and the adjustment should be dated');
});

test('FE-11 "confirmed many, rejected never" holds rather than loosening', async () => {
  // Rate 0.0, under the 0.05 bar — but this person has never rejected anything
  // in their life, so agreement cannot be inferred from silence.
  const u = await analyze(reviewed(12, 'confirmed'), 0);
  const t = u.confidence_thresholds.medication_intake;
  assert.equal(t.auto_verify, 0.85, 'silence is not agreement; the bar must not drop');
  assert.equal(t.confirm, 0.70);
});

test('FE-11 a low rejection rate loosens once disagreement is known to reach the record', async () => {
  const u = await analyze(reviewed(12, 'confirmed'), 1);   // one lifetime rejection
  const t = u.confidence_thresholds.medication_intake;
  assert.ok(t.auto_verify < 0.85, `auto_verify should have dropped, got ${t.auto_verify}`);
  assert.ok(t.confirm < 0.70);
});

test('FE-11 the bars can never run away', async () => {
  // Start already at the ceiling and keep rejecting.
  const user = fakeUser({
    medication_intake: { auto_verify: 0.95, confirm: 0.80, analyzed_events_count: 0, last_adjusted_at: null },
    unknown_face: { auto_verify: 0.95, confirm: 0.80, analyzed_events_count: 0, last_adjusted_at: null },
  });
  await withStubs([
    [User, 'find', async () => [user]],
    [EventLog, 'find', async () => reviewed(20, 'rejected')],
    [EventLog, 'countDocuments', async () => 20],
  ], () => analyzeUserThresholds());
  const t = user.confidence_thresholds.medication_intake;
  assert.ok(t.auto_verify <= 0.95, `clamped to the ceiling, got ${t.auto_verify}`);
  assert.ok(t.confirm <= 0.80);
  assert.ok(t.confirm < t.auto_verify, 'confirm must stay strictly below auto_verify');
});

test('FE-11 only the two reviewable event types are ever learned', async () => {
  const seen = [];
  const user = fakeUser(DEFAULTS());
  await withStubs([
    [User, 'find', async () => [user]],
    [EventLog, 'find', async q => { seen.push(q.event_type); return []; }],
    [EventLog, 'countDocuments', async () => 0],
  ], () => analyzeUserThresholds());
  assert.deepEqual([...new Set(seen)].sort(), ['medication_intake', 'unknown_face'],
    'object and activity are stamped confirmed by the pipeline, so their rejection rate measures nothing');
});

// ───────────────────────────────────────────────────────────────────────────
// Core FE-15 · escalating an unanswered item loss
// ───────────────────────────────────────────────────────────────────────────

const LOSS = () => ({
  _id: 'f1', kind: 'item_lost', notified: true, escalated: false,
  notification_ids: ['n1'],
  evidence: { item_name: 'Phone', last_seen_location: { lat: 33.7, lng: 73.1 },
              keyframe_id: 'kf-1', last_seen_at: new Date() },
});

async function runEscalation({ acked, caregivers = ['c1'], findings = [LOSS()] }) {
  const delivered = [];
  const updates = [];
  const user = { _id: 'u1', name: 'T', caregiver_ids: caregivers };
  const out = await withStubs([
    [RoutineFinding, 'find', () => query(findings)],
    [RoutineFinding, 'findByIdAndUpdate', async (id, upd) => { updates.push({ id, upd }); return {}; }],
    [Notification, 'exists', async () => (acked ? { _id: 'n1' } : null)],
    [notifier, 'deliverEscalation', async f => { delivered.push(f); }],
  ], () => monitor.escalateUnacknowledgedItemLoss(user, new Date()));
  return { out, delivered, updates };
}

test('FE-15 an unacknowledged loss is escalated to the caregiver', async () => {
  const { out, delivered, updates } = await runEscalation({ acked: false });
  assert.equal(out.length, 1, 'the finding should be reported as escalated');
  assert.equal(delivered.length, 1, 'and the caregiver delivery should have run');
  assert.equal(delivered[0].evidence.keyframe_id, 'kf-1', 'carrying the keyframe');
  assert.ok(updates.some(u => u.upd.$set.escalated === true && u.upd.$set.escalated_at),
    'and the finding is stamped so it cannot escalate twice');
});

test('FE-15 a loss the wearer already acknowledged is closed, not escalated', async () => {
  const { out, delivered, updates } = await runEscalation({ acked: true });
  assert.deepEqual(out, [], 'nothing to tell the caregiver');
  assert.equal(delivered.length, 0, 'the wearer dealt with it themselves');
  assert.ok(updates.some(u => u.upd.$set.escalated === true),
    'but it is still closed, so it is not revisited every quarter hour');
});

test('FE-15 a wearer with no caregiver escalates to nobody, quietly', async () => {
  const { out, delivered } = await runEscalation({ acked: false, caregivers: [] });
  assert.deepEqual(out, []);
  assert.equal(delivered.length, 0);
});

test('FE-15 nothing stale means nothing happens', async () => {
  const { out, delivered } = await runEscalation({ acked: false, findings: [] });
  assert.deepEqual(out, []);
  assert.equal(delivered.length, 0);
});
