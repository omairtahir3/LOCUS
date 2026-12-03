/**
 * Module 7 — memory search answers the questions people actually ask.
 *
 * WHY THESE EXIST
 *
 * Three questions were raised against the live system and two of them could
 * not be answered at all:
 *
 *   "Who did I see today?"            had no intent. It resolved to
 *                                     person_last_interaction, found no name
 *                                     in a question that names nobody BY
 *                                     DESIGN, and replied "I'm not sure who
 *                                     you mean."
 *   "What was the last conversation
 *    I had with Omair?"               returned only a timestamp.
 *                                     person_last_interaction read one row and
 *                                     kept three fields from it; the summary
 *                                     and transcript sitting in
 *                                     details.conversation were never looked
 *                                     at.
 *   "Where are my keys?"              answered "I can't answer that one yet",
 *                                     which hid the real reason: this wearer
 *                                     has Phone and Rover Earbuds active and
 *                                     both Car Keys rows are is_active false.
 *                                     Not a lookup failure -- a true answer,
 *                                     told uselessly.
 *
 * The conversation case has a trap worth naming. The microphone only runs
 * while a face is in view, so 6 of this database's 42 social events carry a
 * conversation. Reading the NEWEST sighting and reporting what it heard says
 * "nothing was said" about a person whose conversation was two sightings
 * back. These tests pin that.
 *
 * ponytail: `node:test` and `node:assert` from the standard library; the
 * mongoose models are patched in place for the length of each test. Same
 * approach as routine_test.js, outdoor_test.js and left_behind_test.js.
 *
 *     node --test web_app/backend/tests/memory_test.js
 */
const { test } = require('node:test');
const assert = require('node:assert/strict');

const agent = require('../utils/memoryAgent');
const EventLog = require('../models/EventLog');

// ───────────────────────────────────────────────────────────────────────────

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

const USER = '6a6e439595ff22c2e2f91416';
const ago = mins => new Date(Date.now() - mins * 60000);

/** A social sighting, optionally with something heard during it. */
function social({ name = 'Omair', id = 'p1', minsAgo = 30, summary = null,
                  transcript = null, expired = false } = {}) {
  const conversation = (summary || transcript || expired) ? {
    summary, transcript: expired ? '' : transcript,
    transcript_expired_at: expired ? ago(minsAgo) : undefined,
    heard_seconds: 104.1,
  } : undefined;
  return {
    _id: `e-${id}-${minsAgo}`,
    event_type: 'social_interaction',
    timestamp: ago(minsAgo),
    person_id: id,
    keyframe_id: `kf-${minsAgo}`,
    details: { person_name: name, ...(conversation ? { conversation } : {}) },
  };
}

/**
 * Run the agent over a hand-built world.
 *
 * The LLM is deliberately NOT stubbed in: isConfigured() is false without an
 * API key in the environment, so parse() returns null, localParse() runs, and
 * phrase() falls through to template(). That is the path these tests want --
 * the deterministic one. It is also the path the product runs on whenever the
 * provider is rate-limited or down, so it is the one that must never be a
 * shrug.
 */
async function ask(question, { events = [], items = [], people = [] } = {}) {
  const mongoose = require('mongoose');
  const fakeDb = {
    collection: (name) => ({
      find: () => ({
        toArray: async () => (name === 'useritems'
          ? items.map((n, i) => ({ _id: `i${i}`, item_name: n, is_active: true }))
          : name === 'relationships'
            ? people.map((n, i) => ({ _id: `p${i + 1}`, person_name: n, relationship_type: 'Brother' }))
            : []),
      }),
    }),
  };
  // `connection` is a getter on the prototype, not an own property, so
  // getOwnPropertyDescriptor returns undefined for it and restoring with that
  // throws. Shadow it with an own property and delete the shadow afterwards,
  // which uncovers the real getter again.
  const had = Object.prototype.hasOwnProperty.call(mongoose, 'connection');
  const prev = had ? Object.getOwnPropertyDescriptor(mongoose, 'connection') : null;
  Object.defineProperty(mongoose, 'connection', { value: { db: fakeDb }, configurable: true });
  try {
    return await withStubs([
      [EventLog, 'find', () => query(events)],
    ], () => agent.ask(question, USER));
  } finally {
    if (prev) Object.defineProperty(mongoose, 'connection', prev);
    else delete mongoose.connection;
  }
}

// ───────────────────────────────────────────────────────────────────────────
// "Who did I see today?"
// ───────────────────────────────────────────────────────────────────────────

test('M7 "who did I see today" is its own question, not a missing name', async () => {
  const out = await ask('Who did I see today?', {
    events: [social({ name: 'Omair', id: 'p1', minsAgo: 20 })],
    people: ['Omair'],
  });
  assert.equal(out.intent, 'people_seen',
    'it resolved to person_last_interaction before, and asked which person was meant');
  assert.match(out.answer, /Omair/);
  assert.doesNotMatch(out.answer, /not sure who you mean/i);
});

test('M7 everyone seen is listed, each once however often they were seen', async () => {
  const out = await ask('Who did I see today?', {
    events: [
      social({ name: 'Omair', id: 'p1', minsAgo: 10 }),
      social({ name: 'Omair', id: 'p1', minsAgo: 40 }),
      social({ name: 'Omair', id: 'p1', minsAgo: 80 }),
      social({ name: 'Sara',  id: 'p2', minsAgo: 55 }),
    ],
    people: ['Omair', 'Sara'],
  });
  assert.equal(out.rows.length, 2, 'two people, not four sightings');
  assert.equal(out.rows.find(r => r.person === 'Omair').times, 3);
  assert.match(out.answer, /Omair/);
  assert.match(out.answer, /Sara/);
});

test('M7 an unrecognised face counts as somebody, and is never given a name', async () => {
  const out = await ask('Who did I see today?', {
    events: [
      { _id: 'u1', event_type: 'social_interaction', timestamp: ago(15),
        keyframe_id: 'kf-u1', details: {} },
      { _id: 'u2', event_type: 'social_interaction', timestamp: ago(25),
        keyframe_id: 'kf-u2', details: {} },
    ],
  });
  assert.equal(out.rows.length, 1, 'the unknown faces group into one row');
  assert.equal(out.rows[0].unknown, true);
  assert.equal(out.rows[0].times, 2);
  assert.match(out.answer, /do not recognise|unrecognised/i,
    'answering "nobody" on a day with two faces in it is the bug this replaces');
  assert.doesNotMatch(out.answer, /\bUnknown\b/,
    'naming the face "Unknown" reads as a person called Unknown');
});

test('M7 named people come before the unrecognised ones', async () => {
  const out = await ask('Who did I see today?', {
    events: [
      { _id: 'u1', event_type: 'social_interaction', timestamp: ago(5), details: {} },
      social({ name: 'Omair', id: 'p1', minsAgo: 60 }),
    ],
    people: ['Omair'],
  });
  assert.equal(out.rows[0].person, 'Omair',
    'the newest row is the unknown face; a list of the wearer\'s own family '
    + 'should not be headed by a stranger');
  assert.equal(out.rows[1].unknown, true);
});

// ───────────────────────────────────────────────────────────────────────────
// "What was the last conversation I had with X?"
// ───────────────────────────────────────────────────────────────────────────

test('M7 the last conversation comes back with what was said', async () => {
  const out = await ask('What was the last conversation I had with Omair?', {
    events: [social({
      name: 'Omair', id: 'p1', minsAgo: 30,
      summary: 'You were with Omair and talked about fixing a few things.',
    })],
    people: ['Omair'],
  });
  assert.equal(out.intent, 'person_last_interaction');
  assert.ok(out.rows[0].conversation, 'the conversation was dropped entirely before');
  assert.match(out.answer, /fixing a few things/,
    'the summary is the answer to "what did we talk about"; a timestamp is not');
});

test('M7 a silent newest sighting does not hide an earlier conversation', async () => {
  const out = await ask('What did I talk to Omair about?', {
    events: [
      social({ name: 'Omair', id: 'p1', minsAgo: 5 }),                 // seen, nothing heard
      social({ name: 'Omair', id: 'p1', minsAgo: 90, summary: 'the garden and the weather' }),
    ],
    people: ['Omair'],
  });
  assert.match(out.answer, /garden/,
    'the microphone only runs while a face is in view, so the newest sighting '
    + 'is often the silent one');
});

test('M7 the sighting and the conversation are dated separately', async () => {
  const out = await ask('What did I talk to Omair about?', {
    events: [
      social({ name: 'Omair', id: 'p1', minsAgo: 5 }),
      social({ name: 'Omair', id: 'p1', minsAgo: 600, summary: 'the garden' }),
    ],
    people: ['Omair'],
  });
  const r = out.rows[0];
  assert.notEqual(+new Date(r.at), +new Date(r.conversation.at),
    'reporting the talk under the later sighting\'s timestamp would misdate it');
});

test('M7 an expired transcript says so rather than claiming silence', async () => {
  const out = await ask('What did I talk to Omair about?', {
    events: [social({ name: 'Omair', id: 'p1', minsAgo: 300, expired: true })],
    people: ['Omair'],
  });
  assert.equal(out.rows[0].conversation.expired, true);
  assert.match(out.answer, /cleared|no longer/i,
    '"nothing was said" and "what was said has aged out" are different facts');
});

test('M7 nothing heard means nothing is claimed about a conversation', async () => {
  const out = await ask('What did I talk to Omair about?', {
    events: [social({ name: 'Omair', id: 'p1', minsAgo: 30 })],
    people: ['Omair'],
  });
  assert.equal(out.rows[0].conversation, null);
  assert.doesNotMatch(out.answer, /talked about|were heard saying/,
    'inventing the content of a conversation is the one thing this must never do');
});

// ───────────────────────────────────────────────────────────────────────────
// "Where are my <anything>?"
// ───────────────────────────────────────────────────────────────────────────

test('M7 a belonging that is not enrolled is answered by naming the ones that are',
  async () => {
    const out = await ask('Where are my keys?', {
      events: [],
      items: ['Phone', 'Rover Earbuds'],
    });
    assert.match(out.answer, /Phone/);
    assert.match(out.answer, /Rover Earbuds/);
    assert.doesNotMatch(out.answer, /can't answer that one yet/i,
      'the real reason -- the keys are not enrolled -- is knowable and is the '
      + 'only useful thing to say');
  });

test('M7 with nothing enrolled it says so rather than listing an empty set', async () => {
  const out = await ask('Where are my keys?', { events: [], items: [] });
  assert.match(out.answer, /[Nn]othing is enrolled/);
});

test('M7 the question works for whatever this wearer actually enrolled', async () => {
  // Not keys-specific. The vocabulary is per user and the match is generous,
  // so a shortened name still finds the enrolled one.
  const out = await ask('Where did I leave my earbuds?', {
    events: [{
      _id: 'o1', event_type: 'object', timestamp: ago(45), keyframe_id: 'kf-1',
      details: { items: [{ enrolled_item_id: 'i1', matched_item: 'Rover Earbuds', placement: 'placed' }] },
    }],
    items: ['Phone', 'Rover Earbuds'],
  });
  assert.equal(out.intent, 'item_last_location');
  assert.equal(out.item, 'Rover Earbuds', '"earbuds" has to reach "Rover Earbuds"');
});
