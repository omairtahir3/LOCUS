const express = require('express');
const mongoose = require('mongoose');
const Medication = require('../models/Medication');
const MedicationLog = require('../models/MedicationLog');
const { protect, caregiverAccessCheck } = require('../middleware/auth');
const { notifyCaregiversMissedDose } = require('../utils/notifications');

const router = express.Router();
router.use(protect);

/**
 * One EventLog per DOSE, for every path that can record one.
 *
 * Three copies of this logic existed and each had its own gap. Two of them
 * keyed the upsert on medication_id with no time component, so a medication
 * could hold only ONE intake record in its entire history and every later dose
 * silently matched the first. One of them wrote a record only for 'taken', so a
 * camera detection scoring below the auto-verify bar left no trace at all
 * against a log the scheduler had already created, which is the normal case.
 *
 * `when` is the moment the dose was TAKEN, not the moment we found out. A
 * camera detection observes the intake as it happens, so its taken_at is the
 * real thing. A manual confirmation carries no information about when: its
 * taken_at is just when somebody pressed the button, and using it files a
 * breakfast dose confirmed at bedtime under bedtime. The scheduled time is the
 * honest anchor there, which is what the wearer asked for: events belong in the
 * feed at the time they happened.
 */
function intakeMoment({ takenAt, method, scheduledTime }) {
  if (method === 'visual' && takenAt) return new Date(takenAt);
  if (scheduledTime) {
    const s = new Date(scheduledTime);
    if (!isNaN(s.getTime())) return s;
  }
  return takenAt ? new Date(takenAt) : new Date();
}

/**
 * Withdraw the intake record for a dose that did not happen.
 *
 * Marking a dose missed, skipped or rescheduled leaves its EventLog behind. In
 * the reschedule case the MedicationLog is deleted outright, so the record is
 * orphaned: it points at a log that no longer exists and sits as "pending"
 * forever. One wearer answered "not taken" and the dose was still listed in
 * Memory Search afterwards. Rejected rather than deleted, so the fact that the
 * camera once thought it saw an intake is still auditable; every query that
 * feeds a memory view already excludes rejected.
 */
async function rejectIntakeEventLog(userId, logId) {
  if (!logId) return;
  const EventLog = require('../models/EventLog');
  const filter = {
    user_id: userId, event_type: 'medication_intake',
    'details.medication_log_id': logId,
  };

  // The photograph goes with the answer.
  //
  // Marking the row rejected kept the evidence frame on disk, so a picture of
  // the wearer lifting their laptop stayed in the Keyframe Audit, filed as
  // evidence of a dose, after they had said it was not one. The row stays and
  // stays rejected, which is the audit trail -- "the camera once thought it
  // saw an intake" is still recorded. What goes is the image, the same way
  // the privacy purge separates the two.
  const doomed = await EventLog.find(filter)
    .select('keyframe_id details.medication_id timestamp').lean();
  for (const ev of doomed) {
    if (!ev.keyframe_id) continue;
    try {
      const r = await fetch(
        `${process.env.AI_BACKEND_URL || 'http://127.0.0.1:8000'}`
        + `/api/keyframes/${encodeURIComponent(ev.keyframe_id)}`
        + `?user_id=${encodeURIComponent(String(userId))}`,
        { method: 'DELETE', signal: AbortSignal.timeout(6000) });
      if (!r.ok) console.warn(`[Medication] could not delete frame ${ev.keyframe_id}: HTTP ${r.status}`);
    } catch (e) {
      // The row is still rejected and still hidden from every memory view;
      // a frame that outlives it is untidy, not a correctness failure.
      console.warn(`[Medication] could not delete frame ${ev.keyframe_id}: ${e.message}`);
    }
  }

  // ── and the frames the event never named ──────────────────────────────
  //
  // Deleting by keyframe_id finds nothing when the event has no keyframe_id,
  // which is how a rejected Panadol dose kept its Phase 2 and Phase 3
  // pictures in the Keyframe Audit on 14 Oct. The audit lists medication
  // evidence straight from storage, so the two were joined only by a field
  // that is not always filled.
  //
  // Evidence sidecars always carry user_id and medication_id, so the frames
  // are removed by the medication they claim to be evidence OF, bounded to a
  // day either side of the event so another dose of the same medicine on
  // another date is untouched.
  const meds = new Set(doomed.map(
    (ev) => ev?.details?.medication_id).filter(Boolean).map(String));
  // Three hours each way, and this is a HEURISTIC join, not an exact one.
  //
  // The event is stamped at the scheduled slot while the evidence carries the
  // moment of detection, and those were 90 minutes apart on 14 Oct (event
  // 02:15:00Z, frames 00:47:47Z). So the window must be wide enough to cross
  // that offset. But this wearer's Panadol is due at 03:00, 03:15, 03:55,
  // 05:10 and 05:15 -- gaps of fifteen minutes, which NO time window can
  // separate. Rejecting one dose can therefore still clear the pictures of an
  // adjacent dose of the same medicine.
  //
  // The durable fix is upstream: write medication_log_id into the evidence
  // sidecar when the frame is saved, and match on that instead of on
  // medication_id plus a guess about time. Until then a day was far too wide
  // and three hours is the narrowest that still covers the observed offset.
  const stamps = doomed.map((ev) => ev.timestamp).filter(Boolean);
  const WINDOW_MS = 3 * 60 * 60 * 1000;
  const lo = stamps.length ? new Date(Math.min(...stamps.map(Number)) - WINDOW_MS) : null;
  const hi = stamps.length ? new Date(Math.max(...stamps.map(Number)) + WINDOW_MS) : null;
  for (const medicationId of meds) {
    const qs = new URLSearchParams({ user_id: String(userId), medication_id: medicationId });
    if (lo) qs.set('since', lo.toISOString());
    if (hi) qs.set('until', hi.toISOString());
    // Name the dose. Evidence written since 23 Oct 2026 records which log rows
    // it belongs to, so this clears exactly the rejected dose's pictures and
    // leaves the 03:15 dose alone when the 03:00 one is rejected. Older frames
    // have no such field and fall back to the window above.
    if (logId) qs.set('medication_log_id', String(logId));
    try {
      const r = await fetch(
        `${process.env.AI_BACKEND_URL || 'http://127.0.0.1:8000'}`
        + `/api/keyframes/medication_frames?${qs.toString()}`,
        { method: 'DELETE', signal: AbortSignal.timeout(6000) });
      if (!r.ok) {
        console.warn(`[Medication] could not clear evidence for ${medicationId}: HTTP ${r.status}`);
      }
    } catch (e) {
      // Same reasoning as above: the row is rejected either way, and an
      // orphaned picture is untidy rather than wrong.
      console.warn(`[Medication] could not clear evidence for ${medicationId}: ${e.message}`);
    }
  }

  await EventLog.updateMany(filter, {
    $set: { verification_status: 'rejected', rejected_at: new Date() },
    // Nothing should point at a picture that is gone.
    $unset: { keyframe_id: '' },
  });
}

async function writeIntakeEventLog({
  userId, med, logId, status, confidence, keyframeId, takenAt, method, scheduledTime,
}) {
  if (status !== 'taken' && status !== 'needs_verification') return;
  const EventLog = require('../models/EventLog');
  const LocationLog = require('../models/LocationLog');

  const timestamp = intakeMoment({ takenAt, method, scheduledTime });

  let locationData;
  const latestLoc = await LocationLog.findOne({ user_id: userId }).sort({ timestamp: -1 });
  if (latestLoc && latestLoc.timestamp) {
    const stalenessMin = (new Date() - new Date(latestLoc.timestamp)) / 1000 / 60;
    if (stalenessMin <= 30) locationData = { lat: latestLoc.lat, lng: latestLoc.lng };
    else console.log(`[EventLog] Skipped GPS attach: Location stale by ${stalenessMin.toFixed(1)} mins`);
  }

  // Keyed on the dose's own log id, so repeat detections of the SAME dose
  // update one record while a later dose gets its own.
  await EventLog.findOneAndUpdate(
    { user_id: userId, event_type: 'medication_intake', 'details.medication_log_id': logId },
    {
      $set: {
        confidence: confidence || 1.0,
        verification_status: status === 'taken' ? 'confirmed' : 'pending',
        // In $set, not $setOnInsert: a dose first seen as needs_verification
        // and confirmed later must move to the moment it was actually taken,
        // not stay at the moment it was first noticed.
        timestamp,
        ...(keyframeId ? { keyframe_id: keyframeId } : {}),
        ...(locationData ? { location: locationData } : {}),
      },
      $setOnInsert: {
        details: {
          medication_name: med.name, dosage: med.dosage, medication_id: med._id,
          medication_log_id: logId, detection_status: status,
        },
      },
    },
    { upsert: true, new: true }
  );
}


// ── Medications CRUD ──────────────────────────────────────────────────────────

// GET /api/medications
router.get('/', async (req, res) => {
  try {
    const rawId = req.query.userId || req.user._id;
    const idStr = rawId.toString();
    const idOid = mongoose.Types.ObjectId.isValid(idStr) ? new mongoose.Types.ObjectId(idStr) : rawId;
    const meds = await Medication.find({ user_id: { $in: [idStr, idOid] }, is_active: true }).sort({ createdAt: -1 });
    res.json(meds);
  } catch (err) { res.status(500).json({ error: err.message }); }
});

// POST /api/medications
router.post('/', async (req, res) => {
  try {
    const med = await Medication.create({ ...req.body, user_id: req.user._id });
    res.status(201).json(med);
  } catch (err) { res.status(400).json({ error: err.message }); }
});

// PUT /api/medications/:id
router.put('/:id', async (req, res) => {
  try {
    const med = await Medication.findOneAndUpdate(
      { _id: req.params.id, user_id: req.user._id },
      req.body,
      { new: true, runValidators: true }
    );
    if (!med) return res.status(404).json({ error: 'Medication not found' });
    res.json(med);
  } catch (err) { res.status(400).json({ error: err.message }); }
});

// DELETE /api/medications/:id  (soft delete)
router.delete('/:id', async (req, res) => {
  try {
    const med = await Medication.findOneAndUpdate(
      { _id: req.params.id, user_id: req.user._id },
      { is_active: false },
      { new: true }
    );
    if (!med) return res.status(404).json({ error: 'Medication not found' });
    res.json({ message: 'Medication deactivated' });
  } catch (err) { res.status(500).json({ error: err.message }); }
});


// ── Today's Schedule ──────────────────────────────────────────────────────────

// GET /api/medications/schedule/today  — optionally ?userId= for caregiver access
router.get('/schedule/today', async (req, res) => {
  try {
    const rawId = req.query.userId || req.user._id;
    const idStr = rawId.toString();
    const idOid = mongoose.Types.ObjectId.isValid(idStr) ? new mongoose.Types.ObjectId(idStr) : rawId;

    const today = new Date();
    const dayStart = new Date(today.setHours(0, 0, 0, 0));
    const dayEnd   = new Date(today.setHours(23, 59, 59, 999));

    const meds = await Medication.find({
      user_id: { $in: [idStr, idOid] },
      is_active: true
    });

    const logs = await MedicationLog.find({
      user_id: { $in: [idStr, idOid] },
      scheduled_time: { $gte: dayStart, $lte: dayEnd }
    });

    const logMap = {};
    logs.forEach(l => { 
      const d = new Date(l.scheduled_time);
      const hh = d.getHours().toString().padStart(2, '0');
      const mm = d.getMinutes().toString().padStart(2, '0');
      logMap[`${l.medication_id}_${hh}:${mm}`] = l; 
    });

    // Filter weekly medications — match Python convention: 0=Mon, 6=Sun
    const jsDay = new Date().getDay();
    const pythonDay = (jsDay + 6) % 7; // JS: 0=Sun → Python: 0=Mon

    const schedule = [];
    for (const med of meds) {
      // Skip weekly meds not scheduled for today
      if (med.frequency === 'weekly' && Array.isArray(med.days_of_week) && med.days_of_week.length > 0) {
        if (!med.days_of_week.includes(pythonDay)) continue;
      }

      for (const time of med.scheduled_times) {
        const key = `${med._id}_${time}`;
        const log = logMap[key];

        // WHEN is this dose actually due?
        //
        // Every slot used to come back as "scheduled" regardless of the
        // clock, so a 3:50 AM dose looked pending all day -- at nine in the
        // evening the app was still offering to confirm a dose whose moment
        // passed sixteen hours earlier, and a medicine added in the evening
        // for 3:50 AM appeared as something to take *now*.
        //
        // A slot that has already passed today and was never logged is not
        // today's business any more: its next occurrence is tomorrow, at the
        // same time. A slot that HAS a log belongs to today whatever the
        // clock says -- that is the record of what happened, and it is what
        // lets somebody mark a dose they missed this morning.
        //
        // The day boundary is midnight, so a 3:50 AM dose belongs to the day
        // it falls in rather than to the night before it.
        const [hh, mm] = time.split(':').map(Number);
        const dueToday = new Date();
        dueToday.setHours(hh, mm, 0, 0);
        const rolled = !log && dueToday < new Date();
        const dueAt = new Date(dueToday);
        if (rolled) dueAt.setDate(dueAt.getDate() + 1);

        schedule.push({
          id:                      log?._id || null,
          medication_id:           med._id,
          medication_name:         med.name,
          dosage:                  med.dosage,
          scheduled_time:          time,
          // The moment it is next due, as a real timestamp. Clients that only
          // read scheduled_time keep working; this is what tells them whether
          // the slot is still ahead and which day it falls on.
          due_at:                  dueAt.toISOString(),
          is_next_day:             rolled,
          status:                  log?.status || 'scheduled',
          notes:                   log?.notes || null,
          instructions:            med.instructions,
          snooze_duration_minutes: med.snooze_duration_minutes,
          log_id:                  log?._id || null,
          confidence_score:        log?.confidence_score || null,
          verification_method:     log?.verification_method || null,
        });
      }
    }

    // Chronological by when each dose is actually due, so the ones rolled to
    // tomorrow sit after today's rather than jumping to the top on their
    // clock time alone.
    schedule.sort((a, b) => new Date(a.due_at) - new Date(b.due_at));
    res.json(schedule);
  } catch (err) { res.status(500).json({ error: err.message }); }
});


// ── Medication Logs ───────────────────────────────────────────────────────────

// POST /api/medications/logs  — log a dose event
router.post('/logs', async (req, res) => {
  try {
    const { medication_id, scheduled_time, status, verification_method, notes, confidence_score, keyframe_id } = req.body;

    const targetUserId = req.query.userId || req.body.user_id || req.user._id;

    // Must have medication_id and status
    if (!medication_id || !status) {
      return res.status(400).json({ error: 'medication_id and status are required' });
    }

    let parsedScheduledTime = new Date(scheduled_time);
    if (isNaN(parsedScheduledTime.getTime()) && typeof scheduled_time === 'string' && scheduled_time.includes(':')) {
      const parts = scheduled_time.split(':');
      if (parts.length >= 2) {
        parsedScheduledTime = new Date();
        parsedScheduledTime.setHours(parseInt(parts[0], 10), parseInt(parts[1], 10), 0, 0);
      }
    }

    const Medication = require('../models/Medication');
    const MedicationLog = require('../models/MedicationLog');

    // Both paths below use the module-level writeIntakeEventLog.

    let med = null;
    if (req.user.role === 'internal_ai' || req.user.role === 'system') {
      med = await Medication.findById(medication_id);
    } else {
      med = await Medication.findOne({ _id: medication_id, user_id: targetUserId });
      // If not the med owner, check if caller is a caregiver monitoring that user
      if (!med) {
        const User = require('../models/User');
        const caller = await User.findById(req.user._id);
        if (caller && (caller.role === 'caregiver' || caller.role === 'admin')) {
          const monitoredIds = (caller.monitoring_users || []).map(id => id.toString());
          const candidateMed = await Medication.findById(medication_id);
          if (candidateMed && monitoredIds.includes(candidateMed.user_id.toString())) {
            med = candidateMed;
          }
        }
      }
    }
    if (!med) return res.status(404).json({ error: 'Medication not found' });

    // Handle race conditions where UI is out of sync and AI pipeline just created a log
    const existing = await MedicationLog.findOne({ medication_id, user_id: targetUserId, scheduled_time: parsedScheduledTime });
    if (existing) {
      // If it exists, gracefully update it instead of throwing a 409 error
      existing.status = status;
      if (verification_method) existing.verification_method = verification_method;
      if (notes) existing.notes = notes;
      if (confidence_score !== undefined) existing.confidence_score = confidence_score;
      if (keyframe_id) existing.keyframe_id = keyframe_id;
      if (status === 'taken' && !existing.taken_at) existing.taken_at = new Date();
      await existing.save();

      if (status === 'taken' || status === 'missed' || status === 'skipped') {
        const Notification = require('../models/Notification');
        await Notification.updateMany(
          { medication_log_id: existing._id, type: 'dose_reminder', is_dismissed: false },
          { $set: { is_dismissed: true, is_read: true } }
        );
      }

      if (status === 'missed' || status === 'skipped' || status === 'scheduled') {
        await rejectIntakeEventLog(targetUserId, existing._id);
      }

      // Notify caregivers if updated to missed or skipped
      if ((status === 'missed' || status === 'skipped') && med.caregiver_notify_on_miss) {
        const User = require('../models/User');
        const patient = await User.findById(targetUserId);
        if (patient) {
          const { notifyCaregiversMissedDose } = require('../utils/notifications');
          await notifyCaregiversMissedDose(patient, med, existing._id);
        }
      } else if (status === 'taken') {
        const User = require('../models/User');
        const patient = await User.findById(targetUserId);
        if (patient) {
          const { notifyCaregiversTakenDose, notifyUserTakenDose } = require('../utils/notifications');
          await notifyCaregiversTakenDose(patient, med, existing._id);
          await notifyUserTakenDose(patient, med, existing._id);
        }
      }

      // Outside the notify branches on purpose. Push notifications stay
      // exclusive to 'taken', but the memory record is written for
      // needs_verification too: the camera did detect an intake, it just scored
      // below the auto-verify bar, and hiding it means the dose never appears.
      await writeIntakeEventLog({
        userId: targetUserId, med, logId: existing._id, status,
        confidence: confidence_score, keyframeId: keyframe_id,
        takenAt: existing.taken_at, method: verification_method,
        scheduledTime: parsedScheduledTime,
      });

      return res.status(200).json({ ...existing.toObject(), medication_name: med.name, dosage: med.dosage });
    }

    const logData = {
      user_id: targetUserId,
      medication_id,
      scheduled_time: parsedScheduledTime,
      status,
      verification_method: verification_method || null,
      notes: notes || null,
      confidence_score: confidence_score || null,
      keyframe_id: keyframe_id || null,
      taken_at: status === 'taken' ? new Date() : null,
    };

    const log = await MedicationLog.create(logData);

    // Notify caregivers if dose was missed or skipped and medication has notify flag
    if ((status === 'missed' || status === 'skipped') && med.caregiver_notify_on_miss) {
      const User = require('../models/User');
      const patient = await User.findById(targetUserId);
      if (patient) {
        const { notifyCaregiversMissedDose } = require('../utils/notifications');
        await notifyCaregiversMissedDose(patient, med, log._id);
      }
    } else if (status === 'taken' || status === 'needs_verification') {
      // needs_verification means the camera DID detect an intake, just below the
      // 0.85 auto-verify bar (a real 3-phase detection scored 0.832 and vanished
      // from the timeline entirely). Previously only 'taken' wrote an EventLog,
      // so those doses left no memory record at all and Memory Search showed
      // nothing under Medicine. Log them too, marked pending rather than
      // confirmed, so the dose is visible and can be confirmed or rejected.
      // Caregiver/user push notifications stay exclusive to 'taken' -- an
      // unconfirmed detection should not announce itself as a completed dose.
      if (status === 'taken') {
        const User = require('../models/User');
        const patient = await User.findById(targetUserId);
        if (patient) {
          const { notifyCaregiversTakenDose, notifyUserTakenDose } = require('../utils/notifications');
          await notifyCaregiversTakenDose(patient, med, log._id);
          await notifyUserTakenDose(patient, med, log._id);
        }
      }
      await writeIntakeEventLog({
        userId: targetUserId, med, logId: log._id, status,
        confidence: confidence_score, keyframeId: keyframe_id,
        takenAt: log.taken_at, method: verification_method,
        scheduledTime: parsedScheduledTime,
      });
    }

    res.status(201).json({ ...log.toObject(), medication_name: med.name, dosage: med.dosage });
  } catch (err) { res.status(400).json({ error: err.message }); }
});

// PATCH /api/medications/logs/:logId — update an existing log (e.g. manual confirm)
router.patch('/logs/:logId', async (req, res) => {
  try {
    const update = { ...req.body };
    if (req.body.status === 'taken' && !req.body.taken_at) update.taken_at = new Date();

    // Try to find the log — allow the log owner OR a caregiver monitoring that user
    let log = await MedicationLog.findOneAndUpdate(
      { _id: req.params.logId, user_id: req.user._id },
      update,
      { new: true }
    ).populate('medication_id', 'name dosage');

    // If not found as the log owner, check if the caller is a caregiver for the log's user
    if (!log) {
      const User = require('../models/User');
      const caller = await User.findById(req.user._id);
      if (caller && (caller.role === 'caregiver' || caller.role === 'admin')) {
        const monitoredIds = (caller.monitoring_users || []).map(id => id.toString());
        // Find the log regardless of user_id, then verify the caregiver monitors that user
        const targetLog = await MedicationLog.findById(req.params.logId);
        if (targetLog && monitoredIds.includes(targetLog.user_id.toString())) {
          log = await MedicationLog.findOneAndUpdate(
            { _id: req.params.logId },
            update,
            { new: true }
          ).populate('medication_id', 'name dosage');
        }
      }
    }

    if (!log) return res.status(404).json({ error: 'Log not found or not authorized' });

    // If manually marked as "not taken" (missed/scheduled), tell the AI pipeline
    // to re-watch for this medication with a new 3-hour verification window
    if (req.body.status === 'missed' || req.body.status === 'scheduled') {
      try {
        const axios = require('axios');
        // Use the ORIGINAL scheduled time from the log, not current time.
        // This ensures the rewatch session matches the correct time slot
        // so the pipeline logs to the right schedule entry.
        const origTime = new Date(log.scheduled_time);
        const schedTime = String(origTime.getHours()).padStart(2, '0') + ':' + String(origTime.getMinutes()).padStart(2, '0');
        if (log.medication_id) {
          await axios.post('http://127.0.0.1:8000/api/detection/rewatch', {
            medication_id: log.medication_id._id.toString(),
            user_id: log.user_id.toString(),  // always the elderly user, even if caregiver triggered
            scheduled_time: schedTime,
          }, { timeout: 5000 });
          console.log(`[Medications] Triggered rewatch for ${log.medication_id.name} at ${schedTime}`);
        }
      } catch (rewatchErr) {
        // Non-fatal — pipeline might be offline
        console.warn('[Medications] Rewatch trigger failed:', rewatchErr.message);
      }

      // If rescheduling, delete the log — the rewatch session will produce
      // a fresh log (taken/missed) when it completes or the window expires.
      // Keeping a 'scheduled' log causes duplicates and stale entries.
      if (req.body.status === 'scheduled') {
        // Withdraw the intake record too. Deleting only the log left the
        // EventLog pointing at nothing and still showing as a pending dose.
        await rejectIntakeEventLog(log.user_id, log._id);
        await MedicationLog.deleteOne({ _id: log._id });
        return res.json({ message: 'Medicine rescheduled, log removed', deleted: true });
      }
    }

    if (req.body.status === 'taken' || req.body.status === 'missed' || req.body.status === 'skipped') {
      const Notification = require('../models/Notification');
      await Notification.updateMany(
        { medication_log_id: log._id, type: 'dose_reminder', is_dismissed: false },
        { $set: { is_dismissed: true, is_read: true } }
      );
    }

    if (req.body.status === 'missed' || req.body.status === 'skipped') {
      // The dose did not happen, so any intake record for it is withdrawn.
      await rejectIntakeEventLog(log.user_id, log._id);
      const Medication = require('../models/Medication');
      const med = await Medication.findById(log.medication_id._id || log.medication_id);
      if (med && med.caregiver_notify_on_miss) {
        const User = require('../models/User');
        const patient = await User.findById(log.user_id);
        if (patient) {
          const { notifyCaregiversMissedDose } = require('../utils/notifications');
          await notifyCaregiversMissedDose(patient, med, log._id);
        }
      }
    } else if (req.body.status === 'taken') {
      const Medication = require('../models/Medication');
      const med = await Medication.findById(log.medication_id._id || log.medication_id);
      if (med) {
        const User = require('../models/User');
        const patient = await User.findById(log.user_id);
        if (patient) {
          const { notifyCaregiversTakenDose, notifyUserTakenDose } = require('../utils/notifications');
          await notifyCaregiversTakenDose(patient, med, log._id);
          await notifyUserTakenDose(patient, med, log._id);
        }
        // Manual confirmation. This path carried both of the bugs the shared
        // helper exists to fix, and it is the one the wearer hits by hand: it
        // keyed on medication_id with no time, so confirming today's dose
        // matched a record from days ago and wrote nothing, and it stamped the
        // event with the moment of confirmation rather than the moment the
        // dose was taken.
        await writeIntakeEventLog({
          userId: log.user_id, med, logId: log._id, status: 'taken',
          confidence: log.confidence_score, keyframeId: log.keyframe_id,
          takenAt: log.taken_at, method: log.verification_method,
          scheduledTime: log.scheduled_time,
        });
      }
    }

    res.json(log);
  } catch (err) { res.status(400).json({ error: err.message }); }
});

// POST /api/medications/logs/:logId/snooze — snooze a dose
router.post('/logs/:logId/snooze', async (req, res) => {
  try {
    const durationMinutes = parseInt(req.body.snooze_duration_minutes) || 10;
    const snoozedUntil = new Date(Date.now() + durationMinutes * 60000);

    let log = await MedicationLog.findOneAndUpdate(
      { _id: req.params.logId, user_id: req.user._id },
      {
        $set: {
          status: 'snoozed',
          snoozed_until: snoozedUntil,
          last_reminded_at: new Date()
        },
        $inc: { reminder_count: 1 }
      },
      { new: true }
    ).populate('medication_id', 'name dosage');

    if (!log) {
      const User = require('../models/User');
      const caller = await User.findById(req.user._id);
      if (caller && (caller.role === 'caregiver' || caller.role === 'admin')) {
        const monitoredIds = (caller.monitoring_users || []).map(id => id.toString());
        const targetLog = await MedicationLog.findById(req.params.logId);
        if (targetLog && monitoredIds.includes(targetLog.user_id.toString())) {
          log = await MedicationLog.findOneAndUpdate(
            { _id: req.params.logId },
            {
              $set: {
                status: 'snoozed',
                snoozed_until: snoozedUntil,
                last_reminded_at: new Date()
              },
              $inc: { reminder_count: 1 }
            },
            { new: true }
          ).populate('medication_id', 'name dosage');
        }
      }
    }

    if (!log) return res.status(404).json({ error: 'Log not found or not authorized' });

    const { createNotification } = require('../utils/notifications');
    const { phraseNotification } = require('../utils/llmAgent');
    const { timeWords } = require('../utils/friendly');
    // Written by the agent, like the rest of the medication notifications. The
    // time goes in as words, not toLocaleTimeString: the agent is told never to
    // emit a machine-formatted timestamp, so it would have had to break its own
    // rules to repeat its own facts.
    const snoozeUser = await require('../models/User').findById(log.user_id).lean();
    const said = await phraseNotification({
      kind: 'dose_snoozed', severity: 'info',
      title: `Dose snoozed for ${durationMinutes} minutes`,
      message: `Your reminder for ${log.medication_id?.name || 'your medication'} is snoozed until ${timeWords(snoozedUntil)}.`,
    }, snoozeUser || { _id: log.user_id }, snoozeUser || { _id: log.user_id });
    await createNotification({
      recipientId: log.user_id,
      subjectUserId: log.user_id,
      type: 'dose_reminder',
      title: said.title,
      message: said.message,
      medicationId: log.medication_id?._id,
      medicationLogId: log._id,
      sendPush: false
    });

    res.json(log);
  } catch (err) { res.status(400).json({ error: err.message }); }
});

// GET /api/medications/logs/history — with filters
router.get('/logs/history', async (req, res) => {
  try {
    const { userId, medication_id, status, start_date, end_date, limit = 50 } = req.query;
    const rawId = userId || req.user._id;
    const idStr = rawId.toString();
    const idOid = mongoose.Types.ObjectId.isValid(idStr) ? new mongoose.Types.ObjectId(idStr) : rawId;

    const query = { user_id: { $in: [idStr, idOid] } };
    if (medication_id) query.medication_id = medication_id;
    if (status) {
      query.status = status;
    } else {
      // By default, hide 'scheduled' logs — they're pending and will be retaken
      query.status = { $ne: 'scheduled' };
    }
    if (start_date || end_date) {
      query.scheduled_time = {};
      if (start_date) query.scheduled_time.$gte = new Date(start_date);
      if (end_date)   query.scheduled_time.$lte = new Date(new Date(end_date).setHours(23,59,59));
    }

    const logs = await MedicationLog.find(query)
      .populate('medication_id', 'name dosage')
      .sort({ scheduled_time: -1 })
      .limit(parseInt(limit));

    // Flatten the populated medication onto the log, same shape the create/update
    // handlers return. Without this every consumer reading log.medication_name
    // gets undefined and renders "Unknown" — the name only lived on the
    // populated medication_id sub-document. Deleted medications populate to
    // null, so fall back to a label that says so rather than "Unknown".
    res.json(logs.map(log => {
      const med = log.medication_id;
      return {
        ...log.toObject(),
        medication_name: med?.name || 'Deleted medication',
        dosage: med?.dosage || '',
      };
    }));
  } catch (err) { res.status(500).json({ error: err.message }); }
});


// ── Daily Adherence Summary ───────────────────────────────────────────────────

// GET /api/medications/summary/daily?date=YYYY-MM-DD&userId=
router.get('/summary/daily', async (req, res) => {
  try {
    const rawId = req.query.userId || req.user._id;
    const idStr = rawId.toString();
    const idOid = mongoose.Types.ObjectId.isValid(idStr) ? new mongoose.Types.ObjectId(idStr) : rawId;
    const now = new Date();
    const targetDate = req.query.date ? new Date(req.query.date) : new Date();
    const dayStart   = new Date(new Date(targetDate).setHours(0, 0, 0, 0));
    const dayEnd     = new Date(new Date(targetDate).setHours(23, 59, 59, 999));

    // ── Today's logs (kept for the medication list) ──
    const logs = await MedicationLog.find({
      user_id: { $in: [idStr, idOid] },
      scheduled_time: { $gte: dayStart, $lte: dayEnd }
    }).populate('medication_id', 'name dosage');

    // ── 7-day overall adherence ──
    const weekStart = new Date(now);
    weekStart.setDate(weekStart.getDate() - 7);
    weekStart.setHours(0, 0, 0, 0);

    const weekLogs = await MedicationLog.find({
      user_id: { $in: [idStr, idOid] },
      scheduled_time: { $gte: weekStart, $lte: now }  // only past doses
    });

    const counts = { taken: 0, missed: 0, snoozed: 0, skipped: 0, scheduled: 0 };
    weekLogs.forEach(l => { if (counts[l.status] !== undefined) counts[l.status]++; });

    // Handle legacy camera_off as skipped for counting purposes
    const cameraOffCount = weekLogs.filter(l => l.status === 'camera_off').length;
    counts.skipped += cameraOffCount;

    const weekTaken = counts.taken;
    const weekMissed = counts.missed;
    const weekValid = weekTaken + weekMissed;
    const overallAdherence = weekValid > 0
      ? parseFloat(((weekTaken / weekValid) * 100).toFixed(1))
      : 0;

    res.json({
      date: req.query.date || now.toISOString().split('T')[0],
      total_scheduled: weekLogs.length,
      taken: counts.taken,
      missed: counts.missed,
      skipped: counts.skipped,
      snoozed: counts.snoozed,
      scheduled: counts.scheduled,
      adherence_percentage: overallAdherence,
      overall_adherence: overallAdherence,
      total_taken: weekTaken,
      total_missed: weekMissed,
      days_tracked: 7,
      medications: logs, // keep returning today's logs for UI list
    });
  } catch (err) { res.status(500).json({ error: err.message }); }
});

// GET /api/medications/adherence/summary — 7-day adherence for Flutter app
router.get('/adherence/summary', async (req, res) => {
  try {
    const rawId = req.query.userId || req.user._id;
    const idStr = rawId.toString();
    const idOid = mongoose.Types.ObjectId.isValid(idStr) ? new mongoose.Types.ObjectId(idStr) : rawId;

    const now = new Date();
    const weekAgo = new Date(now.getTime() - 7 * 24 * 60 * 60 * 1000);

    const logs = await MedicationLog.find({
      user_id: { $in: [idStr, idOid] },
      scheduled_time: { $gte: weekAgo, $lte: now }
    });

    const taken = logs.filter(l => l.status === 'taken').length;
    const missed = logs.filter(l => l.status === 'missed').length;
    const skipped = logs.filter(l => l.status === 'skipped' || l.status === 'camera_off').length;
    
    const totalValid = taken + missed;
    const adherence = totalValid > 0
      ? parseFloat(((taken / totalValid) * 100).toFixed(1))
      : 0;

    res.json({
      total_scheduled: logs.length,
      taken,
      missed,
      skipped,
      adherence_percentage: adherence,
      period: '7_days',
    });
  } catch (err) { res.status(500).json({ error: err.message }); }
});

module.exports = router;
