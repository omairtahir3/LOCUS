from .detector import PillDetector
from .gesture import GestureDetector
from keyframe_backend.keyframe import KeyframeExtractor, VideoSource
import asyncio
import httpx
import json
import os
import threading
import time
import numpy as np
from datetime import datetime, timezone, timedelta

GPS_STALENESS_THRESHOLD_MINUTES = 30

# ── Shared MongoDB connection pool (thread-safe, reused across all pipeline instances) ──
_mongo_client = None
_mongo_db = None

def _get_mongo_db():
    """Get or create a shared MongoDB connection. MongoClient is thread-safe."""
    global _mongo_client, _mongo_db
    if _mongo_client is None:
        try:
            from pymongo import MongoClient
            from .core.config import MONGODB_URI, MONGODB_DB
            _mongo_client = MongoClient(MONGODB_URI, maxPoolSize=20)
            _mongo_db = _mongo_client[MONGODB_DB]
            print("[Pipeline] Shared MongoDB connection pool initialized")
        except Exception as e:
            print(f"[Pipeline] WARNING: MongoDB connection failed: {e}")
            return None
    return _mongo_db

# Confidence thresholds - tuned for real-world YOLO + MediaPipe accuracy
from .core.policy import ConfidencePolicy
from db_config import get_client, get_db_name
from service_config import get_locus_api_url
EVENT_CONFIDENCE_POLICY = ConfidencePolicy(auto_verify_threshold=0.85, confirmation_threshold=0.70)

# ── Capture timing (Core FE-1, FE-3) ────────────────────────────────────────
# CAPTURE_FPS is the ceiling; KeyframeExtractor.should_capture() reduces below
# it when nothing is moving, which is the "increasing during motion, reducing
# during inactivity" half of FE-1.
CAPTURE_FPS = float(os.environ.get("CAPTURE_FPS", 5.0))
# History held for batch analysis. BATCH_ANALYSIS_FRAMES is deliberately equal
# to BUFFER_SECONDS * CAPTURE_FPS: analyse exactly the window captured since
# the last pass, so no frame is skipped and none is examined twice.
BUFFER_SECONDS = float(os.environ.get("BUFFER_SECONDS", 30.0))
BATCH_ANALYSIS_FRAMES = int(BUFFER_SECONDS * CAPTURE_FPS)
# ...and the same interval in WALL-CLOCK seconds, which is what it always meant.
#
# The frame count above assumes CAPTURE_FPS. The real stream runs at 10 to 38
# fps -- the pipeline's own heartbeats say so -- so 150 frames arrive in four to
# fifteen seconds and the batch fired several times more often than intended.
# Since a pass costs ~86 s of all-core work and _batch_busy is released the
# instant it ends, the next pass began immediately and the machine never got a
# gap. Measured against that: item events were written a median of 70 s after
# their frame was captured, while the frame itself reached the audit in 4 s.
#
# Measured from the END of the previous pass, so this is a guaranteed quiet
# period for the item indexer rather than a target the batch can outrun.
BATCH_ANALYSIS_MIN_GAP_SECONDS = float(
    os.environ.get("BATCH_ANALYSIS_MIN_GAP_SECONDS", BUFFER_SECONDS))
# How often the camera says "still here", regardless of movement. Comfortably
# under routineMonitor's STREAM_ALIVE_MIN (30 min) so a single missed write
# cannot be mistaken for the camera going off.
HEARTBEAT_SECONDS = float(os.environ.get("HEARTBEAT_SECONDS", 60.0))

# Per-frame activity events are retired in favour of Tier-2 environment
# sessions. Flipping this to True also needs the ACTIVITY PluginSpec re-enabled
# in plugins/registry.py, which is what actually produces the result this gates.
EMIT_PER_FRAME_ACTIVITY_EVENTS = False

# Sessions like "At a keyboard for 454 seconds" are off.
#
# What a memory aid is asked to recall is WHERE somebody was, not which object
# their hands were near: "you were in the kitchen for twelve minutes" is a
# memory, "At a keyboard" is a description of furniture. The keyboard sessions
# also drowned the feed, because a desk is where the wearer spends most of the
# day, and they were rewritten on every observation as their duration grew.
#
# The environment sessions in ai/scene.py are what the feed carries instead.
#
# Turning this back on now needs TWO changes, not one: the detector that feeds
# the tracker is disabled in plugins/registry.py, because with both this flag
# and EMIT_PER_FRAME_ACTIVITY_EVENTS false it was loading yolov8s and running a
# detector pass per batch into nothing at all. Re-enable the PluginSpec there as
# well, or this flag on its own will silently do nothing.
EMIT_ACTIVITY_SESSIONS = os.environ.get(
    "EMIT_ACTIVITY_SESSIONS", "0").lower() in ("1", "true", "yes")
THRESHOLD_AUTO_VERIFY = EVENT_CONFIDENCE_POLICY.auto_verify_threshold

# Minimum pill confidence required IN THE PHASE-2 FRAME. Phase 2 judged hand
# position alone, so any hand raised toward the face scored >= 0.75 whether it
# held a pill, a pen, or nothing. Matches the 0.45 bar phase 1 already applies.
PHASE2_MIN_PILL_CONF = 0.45
THRESHOLD_CONFIRM = EVENT_CONFIDENCE_POLICY.confirmation_threshold
THRESHOLD_MISSED = EVENT_CONFIDENCE_POLICY.confirmation_threshold



class MedicationDetectionPipeline:
    """
    Core detection pipeline combining:
    - YOLOv8 object detection (tablets and capsules)
    - MediaPipe gesture detection (grip + upward hand motion)
    - Temporal sequence analysis (phases: pill visible -> hand grips -> pill disappears)
    - Confidence scoring and event classification

    Uses temporal phase analysis instead of side-by-side scoring:
    the buffer is split into early/mid/late phases and the pipeline
    looks for the medication-taking SEQUENCE where pills appearing
    early and disappearing late is a positive indicator.
    """

    def __init__(self, api_base_url="http://127.0.0.1:8000", expected_medicine_count=0, medication_ids=None, scheduled_time="", token="", user_id="", confidence_thresholds=None):
        import time
        t0 = time.time()
        print(f"[Profiling] Pipeline init start at {t0}")
        self.detector  = PillDetector(model_path="ai/best_model.onnx")
        self.gesture   = GestureDetector()
        # FE-1: 5 FPS ceiling. FE-3: the rolling buffer holds BUFFER_SECONDS of
        # history. It is sized to exactly the batch interval below (150 frames
        # = 30 s at 5 FPS) so every captured frame is analysed once, with no
        # gap and no rework. 5-10 s would be too short here: the three-phase
        # pill sequence (medicine visible -> grip -> medicine gone) routinely
        # spans longer than that, and a window shorter than the action defeats
        # the point of buffering at all. The 5-10 s figure in FE-3 is the
        # per-EVENT window, which core/engine.py implements as 3 s before plus
        # 3 s after the motion that triggered it.
        self.extractor = KeyframeExtractor(target_fps=CAPTURE_FPS, buffer_seconds=BUFFER_SECONDS,
                                               user_id=user_id, save_locally=True,
                                               window_duration=1.0, top_n_per_window=1)
        self.extractor.on_scene_saved = self._log_scene_to_db
        from .core.policy import ConfidencePolicy
        med_thresholds = (confidence_thresholds or {}).get("medication_intake", {})
        auto_v = med_thresholds.get("auto_verify", 0.85)
        conf = med_thresholds.get("confirm", 0.70)
        self.event_policy = ConfidencePolicy(auto_verify_threshold=auto_v, confirmation_threshold=conf)

        # FE-5: detectors come from the registry, not from fields hard-coded
        # here. Adding a detection type means writing a DetectorPlugin and
        # listing it in plugins/registry.py -- this file does not change, which
        # is what "without rebuilding the pipeline" has to mean in practice.
        # The named attributes below are kept because the medication, face and
        # activity paths still call their plugins directly; they are now views
        # onto the registry rather than the only place the plugins exist.
        from .plugins.registry import build_registry
        from .core.contracts import ActionType
        self.registry = build_registry()

        def _plugin(action_type):
            """None rather than a crash when a detector cannot be built.

            A missing optional dependency used to take the whole pipeline down
            at construction: no medication detection because insightface was
            not installed. Each batch runner already guards its own call, so a
            missing detector now costs only that detector.
            """
            try:
                return self.registry.get(action_type)
            except Exception as exc:
                print(f"[Pipeline] {action_type.value} detector unavailable: "
                      f"{type(exc).__name__}: {exc}")
                return None

        self.event_plugin = _plugin(ActionType.MEDICATION_INTAKE)
        self.face_plugin = _plugin(ActionType.SOCIAL_INTERACTION)
        self.activity_plugin = _plugin(ActionType.ACTIVITY)

        # Before the audio block, which reads it. This was assigned at the end
        # of __init__, so every session printed "Audio capture disabled:
        # AttributeError: ... has no attribute 'user_id'" and transcription --
        # on by default, by the decision recorded immediately below -- had
        # never run once. The privacy check that guards the microphone needs
        # the id too, and a check that cannot see whom it is protecting is
        # worse than no microphone at all.
        self.user_id = user_id

        # ── Module A FE-1 and FE-3: audio and speech to text ─────────
        #
        # ON by default, and governed by PRIVACY rather than by a flag.
        #
        # It shipped off behind AUDIO_CAPTURE=1 on the reasoning that a
        # microphone should not arrive by upgrade. The effect was that a
        # documented core feature -- conversation transcripts and summaries --
        # had never run once, and nothing anywhere said so: the transcripts
        # collection was simply empty and a wearer's interaction with a friend
        # stored the face and no words. A consent control nobody can see is
        # not a consent control.
        #
        # So the decision moved to where the wearer can actually make it: the
        # same Privacy Mode that governs the camera now governs the
        # microphone, checked before a conversation opens and again every
        # window. AUDIO_CAPTURE=0 remains, for a deployment that wants no
        # audio hardware touched at all.
        #
        # Why the microphone cannot simply "switch on when a conversation
        # starts": recognising a face takes a second or two, and a greeting is
        # over by then. The buffer has to be running BEFORE the system knows
        # anyone is there. What protects the wearer is not a closed microphone
        # but what happens to the sound: it lands in a 30-second ring buffer
        # in memory, is overwritten continuously, is never written to disk,
        # and is only ever transcribed once a face has been seen. No face, no
        # transcript -- by construction, not by policy.
        #
        # The audio itself is never written to disk: the ring buffer lives in
        # memory and only the TEXT reaches the database, where it ages out on
        # the same clock as the keyframes beside it.
        self.transcriber = None
        self.audio_context = None
        if os.environ.get("AUDIO_CAPTURE", "1") == "1":
            try:
                from .transcriber import Transcriber
                from .core.context_providers import AudioContext

                def _audio_allowed(_uid=str(self.user_id or "")):
                    """Privacy decides, not a flag nobody can see.

                    The same state that stops frames being written stops words
                    being kept: the privacy button, and a room the wearer
                    asked never to be recorded in. Blur counts as a refusal
                    too -- blurring the picture and transcribing the audio of
                    the same moment would make a nonsense of the gesture.

                    Fails OPEN on an error, exactly as the image side does,
                    because a privacy check that silently disables a feature
                    whenever Mongo hiccups is its own kind of broken.
                    """
                    if not _uid:
                        return True
                    try:
                        from ai.privacy import state as _ps
                        st = _ps(_uid)
                        return bool(st.get("capture")) and not st.get("blur")
                    except Exception:
                        return True

                self.transcriber = Transcriber(user_id=self.user_id or "",
                                               allowed=_audio_allowed)
                self.transcriber.ensure_ttl_index()
                self.audio_context = AudioContext(self.transcriber)
                # Deliberately NOT started here.
                #
                # A conversation is transcribed from the CAMERA\'s microphone
                # and from no other. The camera is not known until
                # run_on_video, so starting capture here would open this
                # machine\'s default input instead -- and when the pipeline
                # runs on a laptop while the wearer is in another room, every
                # window of a real four-minute conversation measures as
                # silence. That is not a hypothetical: it is what the first
                # Onais conversation recorded, 23 windows and not one word.
                print("[Pipeline] Audio ready; waiting for the camera\'s "
                      f"microphone ({self.transcriber.model_size})")
            except Exception as e:
                # Audio is an addition to the pipeline, never a requirement.
                print(f"[Pipeline] Audio capture disabled: {type(e).__name__}: {e}")
                self.transcriber = None
                self.audio_context = None

        self.api_base  = api_base_url
        self.is_running = False
        self.last_result = None  # Store last analysis result

        # Whether the camera is currently delivering frames.
        #
        # Declared HERE and not only in the frame loop. It was assigned in two
        # places inside run_on_video -- False when a read fails, True when one
        # succeeds -- and read as `not self.camera_online` on the success path.
        # On a healthy stream the success path runs FIRST, before any failure
        # has set the attribute, so the first frame raised
        #   AttributeError: 'MedicationDetectionPipeline' object has no
        #   attribute 'camera_online'
        # and the scheduler caught it, restarted, and hit the same line again
        # ten seconds later, forever. A camera that worked perfectly produced
        # a crash loop, no frames, no faces and no conversations.
        #
        # routes_detection and scheduler both read it through
        # getattr(..., False), which is why the API kept reporting the camera
        # as offline rather than erroring: only the one direct read crashed.
        #
        # False is the correct start: the camera is not online until a frame
        # has actually been read, so the first success counts as "came back"
        # and triggers the audio attach, which is what we want.
        self.camera_online = False

        # ── Medicine counter ──────────────────────────────────────────
        self.medicines_taken_count = 0
        self.medicines_detected_this_session = []  # list of detection events
        # Highest-confidence needs_verification already logged this session, or
        # None if there is none. The 'taken' branch is guarded by remaining<=0,
        # but needs_verification had no equivalent: every analysis pass that
        # found the same 3-phase sequence logged it again. One real intake was
        # analysed in two overlapping passes and wrote 5 evidence frames
        # (phase2+phase3 at 20:29:40, then phase1+phase2+phase3 at 20:31:15)
        # instead of the intended 3, one per phase.
        self.needs_verification_conf = None
        self.expected_medicine_count = expected_medicine_count  # how many meds scheduled
        self._analyzing = False  # prevents overlapping analysis runs
        self.medication_ids = medication_ids or []
        self.scheduled_time = scheduled_time
        self.token = token
        # self.user_id is set near the top of __init__; the audio block reads it.

    def _attach_latest_location(self, db, doc, ts_now):
        try:
            from bson import ObjectId
            latest_loc = db.locationlogs.find_one(
                {"user_id": ObjectId(str(self.user_id))},
                sort=[("timestamp", -1)]
            )
            if latest_loc and "timestamp" in latest_loc and "lat" in latest_loc and "lng" in latest_loc:
                loc_ts = latest_loc["timestamp"]
                staleness = (ts_now - loc_ts).total_seconds() / 60.0
                if staleness <= GPS_STALENESS_THRESHOLD_MINUTES:
                    doc["location"] = {
                        "lat": latest_loc["lat"],
                        "lng": latest_loc["lng"]
                    }
                else:
                    print(f"[Pipeline] [DB-Log] Skipped GPS attach: Location stale by {staleness:.1f} mins (Threshold: {GPS_STALENESS_THRESHOLD_MINUTES})")
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Error attaching location: {e}")

    def _log_heartbeat_to_db(self, peak_motion, frames_seen):
        """Proof the camera was running, written whether or not anything moved.

        Core FE-4's inactivity check needs to tell "camera on, person has not
        moved for three hours" apart from "camera off". Until now the only
        evidence a camera was alive was a scene_change record, and those are
        only written when motion exceeds the scene threshold -- so somebody
        sitting perfectly still produced no records at all and the monitor
        reported the camera as OFF. Those two conclusions send a caregiver in
        opposite directions: check the device, or check the person.

        A heartbeat carries no image and no detection, just liveness and the
        peak motion since the last one, so it costs almost nothing to keep.
        """
        if not self.user_id:
            return
        try:
            from bson import ObjectId
            db = get_client()[get_db_name()]
            ts_now = datetime.utcnow()
            doc = {
                "user_id": ObjectId(str(self.user_id)),
                "event_type": "activity",
                "timestamp": ts_now,
                "confidence": 1.0,
                "details": {
                    "action": "camera_heartbeat",
                    "motion_score": round(float(peak_motion), 2),
                    "frames": int(frames_seen),
                    "description": "Camera running",
                },
                "keyframe_id": None,
                "createdAt": ts_now,
                "updatedAt": ts_now,
            }
            self._attach_latest_location(db, doc, ts_now)
            db.eventlogs.insert_one(doc)
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Heartbeat failed: {e}")

    def _log_camera_transition(self, online: bool, down_seconds: float | None = None,
                               reason: str = ""):
        """Record the camera going away and coming back.

        The heartbeat above proves the camera was running. Nothing proved it
        had STOPPED, so an outage looked exactly like a quiet stretch: the
        heartbeats simply stopped arriving and started again later.

        On 3 December 2026 the stream dropped at 01:26 and returned at 01:33 --
        434 seconds, during which a scheduled dose came and went. Not one row
        in the database says so. Reconstructing it afterwards meant diffing
        heartbeat timestamps looking for a gap, and a gap is ambiguous: the
        pipeline being torn down between medication windows leaves the same
        hole as a camera falling off the network.

        Written on the TRANSITION only, not per retry, so a camera that is
        unplugged overnight costs two rows rather than one every five seconds.
        """
        if not self.user_id:
            return
        try:
            from bson import ObjectId
            db = get_client()[get_db_name()]
            ts_now = datetime.utcnow()
            details = {
                "action": "camera_online" if online else "camera_offline",
                "description": ("Camera reconnected" if online else "Camera stopped responding"),
            }
            if reason:
                details["reason"] = reason
            if online and down_seconds is not None:
                details["down_seconds"] = round(float(down_seconds), 1)
                details["description"] = (
                    f"Camera reconnected after {round(float(down_seconds))}s offline")
            doc = {
                "user_id": ObjectId(str(self.user_id)),
                "event_type": "activity",
                "timestamp": ts_now,
                "confidence": 1.0,
                "details": details,
                "keyframe_id": None,
                "createdAt": ts_now,
                "updatedAt": ts_now,
            }
            self._attach_latest_location(db, doc, ts_now)
            db.eventlogs.insert_one(doc)
            print(f"[Pipeline] [DB-Log] {details['description']}")
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Camera transition failed: {e}")

    # Kinds that already have an event of their own carrying this same frame:
    # a dose writes medication_intake, a face writes social_interaction, an
    # activity writes activity_session. Writing a frame-level record for them
    # too would show the same moment twice in memory search.
    #
    # 'coverage' is deliberately NOT here any more. The "Routine check" floor
    # frame fires every two minutes of quiet and recorded no memory -- just that
    # the camera was awake while nothing happened -- which filled a still day
    # with near-identical rows. It is no longer written to the DB as an event at
    # all. The FRAME is still captured and still feeds the room/item scene
    # tracker (that is a separate path, enqueue_keyframe, not this one); only the
    # memory-event row is dropped. The Camera Coverage metric is unaffected: it
    # counts camera_heartbeat and camera_online, never coverage events.
    FRAME_EVENT_KINDS = {"scene_change"}

    def _log_scene_to_db(self, keyframe_id, motion_score, meta=None):
        """
        Write a frame-level activity log to MongoDB for Behavioral ML baseline.

        `meta` is the saved frame's metadata. Two things are read from it. The
        event_type is what the capture was FOR: a coverage frame is the
        deliberate every-two-minutes memory that exists so a still stretch is
        not blank, and it must be distinguishable from a raw motion burst,
        which memory search deliberately hides. The timestamp is when the frame
        was TAKEN; the sharpest frame in the rolling window can be a few
        seconds old by the time it is chosen, and the final flush of a run is
        older still.
        """
        if not self.user_id:
            return
        meta = meta if isinstance(meta, dict) else {}
        kind = meta.get("event_type") or "scene_change"
        ts_now = datetime.utcnow()
        captured_at = ts_now
        raw = meta.get("timestamp")
        if isinstance(raw, str) and raw:
            try:
                parsed = datetime.fromisoformat(raw.replace("Z", "+00:00"))
                captured_at = (parsed.astimezone(timezone.utc).replace(tzinfo=None)
                               if parsed.tzinfo else parsed)
            except ValueError:
                pass
        try:
            from bson import ObjectId
            client = get_client()
            db = client[get_db_name()]
            if kind in self.FRAME_EVENT_KINDS:
                doc = {
                    "user_id": ObjectId(str(self.user_id)),
                    "event_type": "activity",
                    "timestamp": captured_at,
                    "confidence": 1.0,
                    "details": {
                        "action": kind,
                        "motion_score": motion_score,
                        "description": ("A moment from the day"
                                        if kind == "coverage"
                                        else "Significant activity detected"),
                    },
                    "keyframe_id": keyframe_id,
                    "createdAt": ts_now,
                    "updatedAt": ts_now,
                }
                self._attach_latest_location(db, doc, ts_now)
                db.eventlogs.insert_one(doc)
                print(f"[Pipeline] [DB-Log] Logged {kind} frame for {self.user_id}")
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Error logging {kind} frame: {e}")

        # Tier-2 indexing runs for EVERY saved frame, whatever it was captured
        # for. A medication or social frame still contains objects worth
        # indexing and still tells the room classifier where the wearer is;
        # feeding it only motion bursts is why the kitchen went unrecognised.
        try:
            from .item_indexer import DailyItemIndexer
            DailyItemIndexer.get_instance().enqueue_keyframe(
                keyframe_id, None,
                # The capture time, so the item memory is filed when the frame
                # was taken rather than when the queue reached it.
                {"user_id": str(self.user_id), "timestamp": captured_at.isoformat(),
                 "event_type": kind}
            )
        except Exception as e:
            print(f"[Pipeline] [ItemIndexer Hook Note] {e}")

    def _observe_activity(self, act_result):
        """Feed one activity observation to the session tracker.

        Only a CLOSED session reaches the database, so the feed carries
        "Using a phone for 22 minutes" rather than a claim per frame.
        act_result may be None -- an observation of nothing still matters, since
        it is what eventually closes a stale session.
        """
        try:
            from ai.scene import ActivitySessionTracker
        except Exception:
            try:
                from .scene import ActivitySessionTracker
            except Exception as e:
                print(f"[Pipeline] activity session tracker unavailable: {e}")
                return
        if not hasattr(self, '_activity_tracker'):
            self._activity_tracker = ActivitySessionTracker()

        activity, conf, objects = None, 0.0, {}
        if act_result is not None:
            attrs = getattr(act_result, 'attributes', None) or {}
            activity = attrs.get('activity')
            conf = float(getattr(act_result, 'confidence', 0.0) or 0.0)
            objects = attrs.get('detection_confidences') or {}

        # Capture the frame WHILE the activity is happening. The cooldown keeps
        # this to one frame every few seconds, and the tracker keeps the most
        # confident one for its own session. Capturing at close time instead
        # would store a picture of whatever the wearer moved on to.
        kf = None
        if activity and EMIT_ACTIVITY_SESSIONS:
            try:
                kf = self.extractor.capture_event(
                    "activity", label=str(activity), confidence=conf)
            except Exception as e:
                print(f"[Pipeline] activity capture failed: {e}")

        try:
            session = self._activity_tracker.observe(
                activity, conf, objects, keyframe_id=kf)
        except Exception as e:
            print(f"[Pipeline] activity observe failed: {e}")
            return
        if session and EMIT_ACTIVITY_SESSIONS:
            self._log_activity_session_to_db(session)

    def _log_activity_session_to_db(self, session):
        """Write one confirmed activity session to EventLog, with a frame."""
        if not self.user_id:
            return
        try:
            from bson import ObjectId
            client = get_client()
            db = client[get_db_name()]
            ts_now = datetime.utcnow()
            # The session's own best frame, captured while it was happening.
            keyframe_id = session.get("keyframe_id")
            mins = max(1, round((session.get("duration_seconds") or 0) / 60))
            # No dash: a caregiver reads this string. The memory-search renderer
            # titles an activity from details.sentence, so without it every
            # session rendered as the meaningless fallback "Activity detected".
            sentence = f"{session.get('label')} for {mins} min"
            doc = {
                "user_id": ObjectId(str(self.user_id)),
                "event_type": "activity",
                "timestamp": ts_now,
                "confidence": float(session.get("confidence") or 0.0),
                "details": {
                    "action": "activity_session",
                    "activity": session.get("activity"),
                    "label": session.get("label"),
                    "sentence": sentence,
                    "description": sentence,
                    "duration_seconds": session.get("duration_seconds"),
                    "observations": session.get("observations"),
                    "objects": session.get("objects"),
                    "started_at": session.get("started_at"),
                    "session_id": session.get("session_id"),
                    "in_progress": bool(session.get("in_progress")),
                },
                "keyframe_id": keyframe_id,
                "verification_status": "confirmed",
                "updatedAt": ts_now,
            }
            self._attach_latest_location(db, doc, ts_now)
            # Upserted on the session's own id: the same session is written
            # while it runs and again when it ends, and inserting each time
            # would leave a row per update all claiming the same stretch.
            sid = session.get("session_id")
            if sid:
                db.eventlogs.update_one(
                    {"user_id": doc["user_id"], "details.session_id": sid},
                    {"$set": doc, "$setOnInsert": {"createdAt": ts_now}},
                    upsert=True,
                )
            else:
                doc["createdAt"] = ts_now
                db.eventlogs.insert_one(doc)
            print(f"[Pipeline] [DB-Log] activity session: {session.get('label')} "
                  f"for {session.get('duration_seconds')}s "
                  f"({session.get('observations')} observations)")
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Error logging activity session: {e}")

    def _log_face_result_to_db(self, face_result):
        """
        Write a SOCIAL_INTERACTION or UNKNOWN_FACE event to the EventLog collection.
        """
        if not self.user_id:
            return
            
        try:
            from pymongo import MongoClient
            from bson import ObjectId
            client = get_client()
            db = client[get_db_name()]
            ts_now = datetime.utcnow()
            
            # Confidence gating for upload. If >= 70%, we use the keyframe. 
            # Otherwise we don't store it for long term (or we still log the ID but the TTL cleans it).
            confidence = face_result.confidence
            kf_id = face_result.evidence_keyframe_ids[0] if face_result.evidence_keyframe_ids else None
            person_id = face_result.attributes.get("person_id")
            event_type = face_result.action_type.value
            
            # Ensure person_id is an ObjectId if present
            try:
                person_id_obj = ObjectId(str(person_id)) if person_id else None
            except:
                person_id_obj = None
            
            details = dict(face_result.attributes)

            # A social interaction is the ONE event worth hearing. The ring
            # buffer runs all the time and is read only here, so "audio for
            # social interactions and nothing else" holds by construction: with
            # continuous transcription off, no face means no transcription and
            # nothing stored.
            #
            # An unknown face is included deliberately, and is arguably the more
            # important of the two: a face nobody has named has by definition
            # never been seen before, so this is the only chance to record what
            # was said the first time. If the wearer later names them it becomes
            # that relationship's first interaction; if they dismiss the face,
            # the transcript and summary go with it.
            # `listening` and not merely "exists": a transcriber whose
            # capture never opened would write a row marked 'collecting' that
            # nothing can fill, which is how a conversation comes to sit
            # half-recorded for ever.
            #
            # Audio and video are INDEPENDENT pulls from the same stream, so
            # the microphone can drop (an RTSP hiccup, an 8 s open timeout
            # under load) while frames keep arriving -- and the capture loop
            # only re-attaches on a video reconnect or every 900 frames, up to
            # minutes away. A face is the one moment it matters, so re-attempt
            # the attach right here when we are not already listening. Without
            # it a conversation opened in that gap is recorded deaf and can
            # never be filled. Throttled, because av.open blocks up to 8 s and
            # a stream that truly carries no audio must not stall detection on
            # every face.
            if event_type in ("social_interaction", "unknown_face") \
                    and self.transcriber is not None \
                    and not self.transcriber.listening \
                    and getattr(self, "_stream_source", None):
                import time as _t
                if _t.time() - getattr(self, "_last_audio_attach", 0.0) > 15.0:
                    self._last_audio_attach = _t.time()
                    self._attach_camera_audio(self._stream_source, quiet=True)

            if event_type in ("social_interaction", "unknown_face") \
                    and self.transcriber is not None and self.transcriber.listening:
                try:
                    # A CONVERSATION, not a glance at one.
                    #
                    # This used to transcribe the last 25 seconds and stop, so
                    # a twenty-minute conversation was stored as twenty-five
                    # seconds of it -- and the person's own de-duplication
                    # then suppressed them for three minutes, so a long chat
                    # left a handful of disconnected snippets, each summarised
                    # on its own with no knowledge of the others.
                    #
                    # Opening a session instead keeps every window until the
                    # person has been out of view for CONVERSATION_GAP_SECONDS.
                    # The row goes in now, so the interaction appears
                    # immediately, and the transcript is filled in as it is
                    # heard. 'collecting' is what tells the summariser to
                    # leave it alone until it is whole.
                    opened = self.transcriber.begin_session(
                        str(person_id or kf_id or "unknown"))
                    details["conversation"] = {
                        "transcript": "",
                        "transcript_id": None,
                        "heard_seconds": 0,
                        "summary": None,
                        "summary_status": "collecting",
                        "started_at": ts_now,
                        "last_heard_at": ts_now,
                    }
                    self._convo_event_key = (event_type, kf_id)
                    print(f"[Pipeline] [Audio] Conversation {'opened' if opened else 'continuing'} "
                          f"for {details.get('person_name') or 'an unknown face'}")
                except Exception as e:
                    # Never let the audio half stop a face event being recorded.
                    print(f"[Pipeline] [Audio] Conversation capture failed: {e}")


            doc = {
                "user_id": ObjectId(str(self.user_id)),
                "event_type": event_type,
                "timestamp": ts_now,
                "confidence": confidence,
                "person_id": person_id_obj,
                "details": details,
                "keyframe_id": kf_id,
                "createdAt": ts_now,
                "updatedAt": ts_now
            }
            self._attach_latest_location(db, doc, ts_now)

            # Putting a name to a conversation already in progress.
            #
            # An unknown face opens a conversation; a minute later the same
            # person is seen properly and recognised. That is the SAME
            # conversation, so it must not become a second row -- the whole
            # point of anchoring identity to the conversation is that one chat
            # is one record with one transcript and one summary. The row keeps
            # its id and its collecting transcript, and gains the name.
            renames = details.pop("renames_keyframe_id", None)
            if renames:
                res = db.eventlogs.update_one(
                    {"keyframe_id": renames,
                     "event_type": {"$in": ["social_interaction", "unknown_face"]}},
                    {"$set": {
                        "event_type": event_type,
                        "person_id": person_id_obj,
                        "confidence": confidence,
                        "details.person_id": details.get("person_id"),
                        "details.person_name": details.get("person_name"),
                        "details.relationship_type": details.get("relationship_type"),
                        "details.status": details.get("status"),
                        "details.named_at": ts_now,
                        "updatedAt": ts_now,
                    }})
                if res.modified_count:
                    print(f"[Pipeline] [DB-Log] Named the conversation in progress: "
                          f"{details.get('person_name')} (row {str(renames)[:8]})")
                    return
                # The row it meant to rename is gone; fall through and insert.

            db.eventlogs.insert_one(doc)
            print(f"[Pipeline] [DB-Log] Logged face event: {event_type} for {self.user_id} with conf {confidence:.2f}")
        except Exception as e:
            import traceback
            print(f"[Pipeline] [DB-Log] Error logging face event: {e}")
            traceback.print_exc()

    def _attach_camera_audio(self, source, quiet: bool = False) -> bool:
        """Point the transcriber at the camera's microphone. Retryable.

        THE CAMERA IS THE ONLY MICROPHONE ALLOWED TO HEAR A CONVERSATION. This
        machine\'s input and the phone\'s belong to emergency calls, which are
        a different act with a different consent. So this never falls back to
        a local device -- it either attaches the stream\'s audio or leaves the
        transcriber deaf, and `Transcriber.listening` is what the face path
        checks before opening a conversation.
        """
        t = self.transcriber
        if t is None:
            return False
        if t.listening:
            return True
        live = isinstance(source, str) and "://" in source
        if live and t.use_stream_audio(source) and t.start():
            print("[Pipeline] [Audio] Listening to the camera's microphone")
            return True
        if not quiet:
            why = ("this source carries no audio track" if not live
                   else (t.last_error or "the camera sent no audio"))
            print(f"[Pipeline] [Audio] No camera microphone ({why}). "
                  "Conversations will not be transcribed until the stream "
                  "brings audio; emergency calls are unaffected.")
        return False

    def close_stale_conversation(self, force: bool = False) -> bool:
        """End a conversation whose person has been out of view long enough.

        Called from the capture loop, which is the only thing guaranteed to
        keep running: the face plugin suppresses a recognised person for the
        length of the gap, so nothing in the recognition path fires again to
        notice that they have gone.

        The transcript is written onto the SAME event row the conversation
        opened, so one conversation is one row with one summary however long
        it ran. Flipping summary_status to 'pending' is what releases it to
        the Node summariser; while it was 'collecting' that pass left it
        alone, so a summary is never written over half a conversation.
        """
        t = self.transcriber
        if t is None or not t.session_open():
            return False
        gap = getattr(self.face_plugin, "conversation_timeout_seconds", 180)
        with t._session_lock:
            s = t._session
            last = s["last_seen"] if s else None
        if last is None:
            return False
        # force skips the gap: on shutdown there is no "later" in which the
        # person could come back, so waiting for the gap means never closing.
        if not force and (datetime.now(timezone.utc) - last).total_seconds() < gap:
            return False

        done = t.end_session()
        if not done:
            return False
        key = getattr(self, "_convo_event_key", None)
        text = done["transcript"]
        print(f"[Pipeline] [Audio] Conversation ended after "
              f"{done['heard_seconds']:.0f}s, {done['segments']} window(s), "
              f"{len(text)} chars")
        # Say WHY when nothing was kept, at the moment it happens. A
        # four-minute conversation that stored nothing used to print exactly
        # the line above and leave no way to tell a quiet room from a broken
        # model.
        if not text:
            print(f"[Pipeline] [Audio] ...and nothing was kept: "
                  f"{done['windows_silent']} window(s) below the silence gate, "
                  f"{done['windows_invented']} discarded as invented"
                  + (f", last error: {done['last_error']}" if done['last_error'] else ""))
        if not key:
            return True
        try:
            db = get_client()[get_db_name()]
            # Empty is still an answer: a conversation nobody could hear must
            # not sit as 'collecting' for ever, so it is closed as skipped.
            db.eventlogs.update_one(
                {"event_type": key[0], "keyframe_id": key[1]},
                {"$set": {
                    "details.conversation.transcript": text,
                    "details.conversation.heard_seconds": round(done["heard_seconds"], 1),
                    "details.conversation.segments": done["segments"],
                    # Kept on the row, not just printed: by the time anyone
                    # asks why a conversation is empty the console is long gone.
                    "details.conversation.windows_silent": done["windows_silent"],
                    "details.conversation.windows_invented": done["windows_invented"],
                    "details.conversation.transcriber_error": done["last_error"],
                    "details.conversation.ended_at": done["ended_at"],
                    "details.conversation.summary_status":
                        "pending" if text else "skipped_silent",
                    "updatedAt": datetime.utcnow(),
                }})
        except Exception as e:
            print(f"[Pipeline] [Audio] could not close the conversation row: {e}")
        finally:
            self._convo_event_key = None
        return True

    def _log_activity_result_to_db(self, act_result):
        """
        Write an ACTIVITY event to the EventLog collection.
        """
        if not self.user_id:
            return
            
        try:
            from pymongo import MongoClient
            from bson import ObjectId
            client = get_client()
            db = client[get_db_name()]
            
            # pipeline.py might import datetime, but let's be safe just in case
            from datetime import datetime
            ts_now = datetime.utcnow()
            
            confidence = act_result.confidence
            kf_id = act_result.evidence_keyframe_ids[0] if act_result.evidence_keyframe_ids else None
            event_type = act_result.action_type.value
            
            doc = {
                "user_id": ObjectId(str(self.user_id)),
                "event_type": event_type,
                "timestamp": ts_now,
                "confidence": confidence,
                "details": act_result.attributes,
                "keyframe_id": kf_id,
                "createdAt": ts_now,
                "updatedAt": ts_now
            }
            self._attach_latest_location(db, doc, ts_now)
            db.eventlogs.insert_one(doc)
            print(f"[Pipeline] [DB-Log] Logged activity event for {self.user_id}: {act_result.attributes.get('sentence', 'Unknown')}")
        except Exception as e:
            import traceback
            print(f"[Pipeline] [DB-Log] Error logging activity event: {e}")

    def _log_detection_to_db(self, status, confidence, keyframe_id=None):
        """
        Write a medication detection log directly to MongoDB.
        Uses pymongo (synchronous) since the pipeline runs in a background thread.
        Bypasses the HTTP API to avoid authentication issues.
        """
        if not self.medication_ids or not self.scheduled_time:
            print(f"[Pipeline] [DB-Log] No medication_ids or scheduled_time set — skipping log")
            return

        try:
            from pymongo import MongoClient
            from bson import ObjectId

            client = get_client()
            db = client[get_db_name()]

            sched_str = self.scheduled_time
            # Convert "HH:MM" to full UTC datetime
            if len(sched_str) <= 5:
                today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
                sh, sm = map(int, sched_str.split(":"))
                local_dt = today.replace(hour=sh, minute=sm)
                scheduled_dt = local_dt.astimezone(timezone.utc).replace(tzinfo=None)
            else:
                scheduled_dt = datetime.fromisoformat(sched_str.replace("Z", "+00:00")).replace(tzinfo=None)

            ts_now = datetime.utcnow()

            for med_id in self.medication_ids:
                try:
                    # Look up user_id from the medication document
                    med_doc = db.medications.find_one({"_id": ObjectId(med_id)})
                    if not med_doc:
                        print(f"[Pipeline] [DB-Log] Medication {med_id} not found in DB")
                        continue

                    user_id = med_doc["user_id"]

                    # Check for existing log to avoid duplicates
                    from datetime import timedelta
                    start_win = scheduled_dt - timedelta(minutes=30)
                    end_win = scheduled_dt + timedelta(minutes=30)
                    existing = db.medication_logs.find_one({
                        "medication_id": ObjectId(med_id),
                        "user_id": ObjectId(str(user_id)),
                        "scheduled_time": {"$gte": start_win, "$lte": end_win},
                    })
                    log_doc = {
                        "user_id": ObjectId(str(user_id)),
                        "medication_id": ObjectId(med_id),
                        "scheduled_time": scheduled_dt,
                        "status": status,
                        "verification_method": "Camera",
                        "confidence_score": round(confidence, 3),
                        "keyframe_id": keyframe_id,
                        "notes": f"AI detection (confidence: {confidence:.1%})",
                        "updated_at": ts_now,
                    }
                    if status == "taken":
                        log_doc["taken_at"] = ts_now

                    if existing:
                        db.medication_logs.update_one({"_id": existing["_id"]}, {"$set": log_doc})
                        print(f"[Pipeline] [DB-Log] Updated existing log for {med_id} at {sched_str} to {status.upper()}")
                    else:
                        log_doc["created_at"] = ts_now
                        db.medication_logs.insert_one(log_doc)
                        print(f"[Pipeline] [DB-Log] OK {med_id} logged as {status.upper()} (conf={confidence:.2f})")
                except Exception as ex:
                    print(f"[Pipeline] [DB-Log] Error for {med_id}: {ex}")

            client.close()
        except Exception as e:
            print(f"[Pipeline] [DB-Log] Fatal error: {e}")

    def _log_detection_to_db_batch(self, status, confidence, pills_to_log, keyframe_id=None):
        """
        Log exactly `pills_to_log` medications as taken/verified.
        When multiple pills are taken at once (e.g., 2 pills in hand),
        this logs 2 medications. When only 1 pill is seen, only 1 med is logged.
        Remaining unlogged meds stay pending for another detection or get
        marked missed/skipped when the scheduler's 2-hour window expires.
        """
        # Reset per call; _tag_detection_keyframes reads it straight after.
        self._last_log_ids = []
        if not self.medication_ids or not self.scheduled_time:
            print(f"[Pipeline] [DB-Log-Batch] No medication_ids or scheduled_time set — skipping")
            return

        try:
            import httpx
            headers = {
                "x-internal": "true"
            }
            if getattr(self, "token", None):
                headers["Authorization"] = f"Bearer {self.token}"

            logged_count = 0
            for med_id in self.medication_ids:
                if logged_count >= pills_to_log:
                    break

                payload = {
                    "medication_id": med_id,
                    "user_id": getattr(self, "user_id", ""),
                    "scheduled_time": self.scheduled_time,
                    "status": status,
                    "confidence_score": round(confidence, 3),
                    "keyframe_id": keyframe_id,
                    "verification_method": "visual",
                    "notes": f"AI batch detection ({pills_to_log} pills seen, confidence: {confidence:.1%})"
                }

                try:
                    # Hit the Node.js backend so it can trigger push notifications and websockets
                    resp = httpx.post(f"{get_locus_api_url()}/api/medications/logs", json=payload, headers=headers, timeout=10.0)
                    if resp.status_code in (200, 201):
                        logged_count += 1
                        # Keep the id of the row we just created. The evidence
                        # sidecar then names the exact dose it is evidence of,
                        # which is the only way a rejection can clear the right
                        # pictures: this wearer's Panadol is due at 03:00,
                        # 03:15, 03:55, 05:10 and 05:15, and no time window can
                        # separate doses fifteen minutes apart.
                        try:
                            _lid = (resp.json() or {}).get("_id")
                            if _lid:
                                self._last_log_ids.append(str(_lid))
                        except Exception:
                            pass
                        print(f"[Pipeline] [DB-Log-Batch] OK API Logged {med_id} as {status.upper()} ({logged_count}/{pills_to_log})")
                    else:
                        print(f"[Pipeline] [DB-Log-Batch] API error for {med_id}: {resp.status_code} {resp.text}")
                except Exception as ex:
                    print(f"[Pipeline] [DB-Log-Batch] API Request error for {med_id}: {ex}")

            if logged_count < pills_to_log:
                print(f"[Pipeline] [DB-Log-Batch] Only {logged_count}/{pills_to_log} meds logged "
                      f"(remaining meds may already be logged or not found)")
        except Exception as e:
            print(f"[Pipeline] [DB-Log-Batch] Fatal error: {e}")

    # How close two detections of the same dose can be before the second is
    # treated as the same intake seen again rather than a new one. The passes
    # that duplicated a dose were 55 s apart; a person does not take the same
    # medicine twice inside five minutes.
    EVIDENCE_DEDUP_SECONDS = 300

    def _evidence_already_saved(self, store, status, now_ts=None):
        """Whether this dose already has a stored evidence set."""
        try:
            from datetime import timezone as _tz
            now_ts = now_ts or datetime.utcnow()
            recent = store.list_evidence(user_id=str(self.user_id), limit=12) or []
            med_ids = {str(m) for m in (self.medication_ids or [])}
            for e in recent:
                if str(e.get("medication_id")) not in med_ids:
                    continue
                if e.get("detection_status") != status:
                    continue
                saved = e.get("saved_at") or e.get("detected_at")
                if not saved:
                    continue
                try:
                    ts = datetime.fromisoformat(str(saved))
                    if ts.tzinfo is not None:
                        ts = ts.astimezone(_tz.utc).replace(tzinfo=None)
                except Exception:
                    continue
                if abs((now_ts - ts).total_seconds()) <= self.EVIDENCE_DEDUP_SECONDS:
                    return True
        except Exception as e:
            # Never block saving evidence because the check itself failed: a
            # duplicate set is a smaller harm than no record of a real intake.
            print(f"[Pipeline] Evidence dedup check failed, saving anyway: {e}")
        return False

    def _tag_detection_keyframes(self, result, confidence, status, frames=None):
        """
        After a successful detection, save the 3 best-evidence keyframes
        (one per phase) to the dedicated EvidenceStorage directory.
        These tagged frames appear on the Keyframe Audit page / Medicine Evidence.

        If a keyframe file doesn't exist on disk, this method force-saves it
        from the in-memory frames list.

        Phase 1 (pill visible): best pill-in-hand frame
        Phase 2 (grip/motion): best grip or upward-motion frame
        Phase 3 (pill gone):   best frame showing pill has disappeared
        """
        try:
            from ai_backend.keyframe_backend.keyframe import MedicationEvidenceStorage as EvidenceStorage, MEDICATION_EVIDENCE_STORAGE_DIR as EVIDENCE_STORAGE_DIR
        except ImportError:
            try:
                import sys
                # pipeline.py is at ai_backend/detection_pipeline/ai/pipeline.py
                # Need to add LOCUS/ (3 levels up) so 'ai_backend.keyframe_backend' resolves
                locus_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
                if locus_root not in sys.path:
                    sys.path.insert(0, locus_root)
                from ai_backend.keyframe_backend.keyframe import MedicationEvidenceStorage as EvidenceStorage, MEDICATION_EVIDENCE_STORAGE_DIR as EVIDENCE_STORAGE_DIR
            except ImportError as ie:
                print(f"[Pipeline] WARNING: Could not import EvidenceStorage: {ie}")
                # Fallback: construct path manually
                evidence_dir = os.path.join(
                    os.path.dirname(os.path.abspath(__file__)), "..", "..",
                    "keyframe_backend", "medications_storage"
                )
                os.makedirs(evidence_dir, exist_ok=True)
                EVIDENCE_STORAGE_DIR = evidence_dir
                EvidenceStorage = None

        try:
            pd = result.get("phase_details", {})

            # Look up medication names for tagging
            med_names = []
            if self.medication_ids:
                try:
                    from pymongo import MongoClient
                    from bson import ObjectId
                    client = get_client()
                    db = client[get_db_name()]
                    for mid in self.medication_ids:
                        doc = db.medications.find_one({"_id": ObjectId(mid)})
                        if doc:
                            med_names.append(doc.get("name", "Unknown"))
                    client.close()
                except Exception:
                    pass

            med_name = ", ".join(med_names) if med_names else "Unknown"
            med_id = self.medication_ids[0] if self.medication_ids else ""

            # --- Save to EvidenceStorage ---
            if EvidenceStorage is not None:
                if not hasattr(self, '_evidence_storage') or self._evidence_storage is None:
                    self._evidence_storage = EvidenceStorage(EVIDENCE_STORAGE_DIR)

                evidence_store = self._evidence_storage
            else:
                evidence_store = None

            # One dose, one set of evidence.
            #
            # Overlapping analysis passes re-detect the same intake from a buffer
            # that still holds the same frames, and while the DB write dedupes
            # (the log for a dose is updated, not inserted again) this did not:
            # a single Panadol at 01:36 produced two full sets of phase 1/2/3,
            # 55 seconds apart, and the two phase-3 frames were byte for byte the
            # same image. The audit page lists evidence, so one dose looked like
            # two intakes.
            #
            # Checked against the store rather than an instance flag so it also
            # holds across a restart, which is exactly when a buffer gets
            # re-analysed.
            if evidence_store is not None and self._evidence_already_saved(
                    evidence_store, status, now_ts=datetime.utcnow()):
                print("[Pipeline] Evidence for this dose is already stored — not saving a second set")
                return

            # Read once for the whole set, not per frame: three phases of one
            # dose must not end up half blurred because the wearer pressed the
            # button between two writes.
            _priv_blur = False
            try:
                from .privacy import state as _privacy_state
                _priv_blur = bool(_privacy_state(str(getattr(self, "user_id", "")))["blur"])
            except Exception as e:
                print(f"[Pipeline] evidence privacy check skipped: {e}")

            # --- Iterate over the evidence_frames list (already has unique IDs
            # and correct phase_role assigned by analyze_keyframes_batch) ---
            tagged = 0
            for ev_frame in (frames or []):
                ev_id = ev_frame.get("id")
                phase_role = ev_frame.get("phase_role", "unknown")
                frame_data = ev_frame.get("frame")

                if not ev_id or frame_data is None:
                    print(f"[Pipeline] Skipping evidence {phase_role} — no ID or frame data")
                    continue

                # Phase score lookup
                phase_key = (phase_role
                             .replace("phase1_pill_visible", "phase1_medicine_visible")
                             .replace("phase2_grip_motion", "phase2_grip_and_motion")
                             .replace("phase3_pill_gone", "phase3_medicine_gone"))
                phase_score = round(pd.get(phase_key, {}).get("score", 0.0), 3)

                # Save to EvidenceStorage
                if evidence_store:
                    # Determine phase_order from role name
                    if "phase1" in phase_role:
                        phase_order = 1
                    elif "phase2" in phase_role:
                        phase_order = 2
                    elif "phase3" in phase_role:
                        phase_order = 3
                    else:
                        phase_order = 0

                    evidence_meta = {
                        "id": ev_id,
                        "phase_role": phase_role,
                        "phase_order": phase_order,
                        "frame_index": ev_frame.get("frame_index", -1),
                        "phase_score": phase_score,
                        "detection_confidence": round(confidence, 3),
                        "detection_status": status,
                        "medication_name": med_name,
                        "medication_id": med_id,
                        "medication_log_ids": list(getattr(self, "_last_log_ids", [])),
                        "medicine_taken": True,
                        "user_id": getattr(self, "user_id", ""),
                        "detected_at": datetime.now(timezone.utc).isoformat(),
                    }
                    # Medication evidence writes its own frames, straight from
                    # the analysis buffer, so it never passes the gate in
                    # capture_event. Without this, privacy mode blurred every
                    # frame on the memory page while medications_storage kept
                    # sharp ones -- the single store that is kept longest and
                    # shown to caregivers.
                    if _priv_blur:
                        from .privacy import blur_frame
                        frame_data = blur_frame(frame_data)
                        if frame_data is None:
                            print(f"[Pipeline] evidence {ev_id[:8]} dropped: could not blur it")
                            continue
                        evidence_meta["privacy_blurred"] = True
                    evidence_store.save(ev_id, frame_data, evidence_meta)
                    tagged += 1
                    print(f"[Pipeline] Saved evidence {ev_id[:8]} as {phase_role} (order={phase_order}, conf={phase_score})")

            print(f"[Pipeline] Saved {tagged}/3 evidence frames for medicine detection")
        except Exception as e:
            print(f"[Pipeline] Evidence frame saving error: {e}")

    # ── Spatial Overlap: Pill-in-Hand Check ───────────────────────────

    @staticmethod
    def _bbox_overlap(box_a, box_b):
        """
        Compute the intersection area between two bounding boxes.
        Each box is a dict with keys x1, y1, x2, y2.
        Returns the overlap ratio relative to the smaller box.
        """
        x1 = max(box_a["x1"], box_b["x1"])
        y1 = max(box_a["y1"], box_b["y1"])
        x2 = min(box_a["x2"], box_b["x2"])
        y2 = min(box_a["y2"], box_b["y2"])

        if x2 <= x1 or y2 <= y1:
            return 0.0  # no overlap

        intersection = (x2 - x1) * (y2 - y1)
        area_a = max(1, (box_a["x2"] - box_a["x1"]) * (box_a["y2"] - box_a["y1"]))
        area_b = max(1, (box_b["x2"] - box_b["x1"]) * (box_b["y2"] - box_b["y1"]))
        smaller_area = min(area_a, area_b)

        return intersection / smaller_area

    def is_pill_in_hand(self, detections, gesture_result, overlap_threshold=0.15):
        """
        Check if any detected pill spatially overlaps with a detected hand.

        A pill is considered "in hand" if:
        - The pill bbox overlaps the hand bbox (IoU >= 0.15)
        - The YOLO detection is confident (>= 0.40)
        - The pill is small relative to the hand (< 35%)
        - The pill center is near the palm center (within hand diagonal)
        - The pill is not a fingertip false positive

        Returns (in_hand, best_overlap, in_hand_count, in_hand_conf).

        in_hand_conf is the confidence of the detection that ACTUALLY cleared
        these checks, and it is the fourth value because leaving it out cost a
        false dose. The caller used to score the phase with
        max(d["confidence"] for d in detections) -- the best detection anywhere
        in the frame -- while this function decided in_hand from a different
        one. On 9 December 2026 at 00:28, frame 19 of the wearer's buffer held
        three detections: one at 0.51 overlapping a hand resting on a knee, and
        one at 0.79 elsewhere in the room. The frame scored 0.79, the sequence
        reached 0.925, and a dose was auto-recorded as taken with no pill
        anywhere in the picture. The two numbers have to come from the same
        object or "in hand" means nothing.
        """
        hand_bboxes = gesture_result.get("all_hand_bboxes", [])
        all_fingertips = gesture_result.get("all_fingertips", [])
        all_palm_centers = gesture_result.get("all_palm_centers", [])
        if not hand_bboxes or not detections:
            return False, 0.0, 0, 0.0

        best_overlap = 0.0
        in_hand_count = 0
        in_hand_conf = 0.0
        FINGERTIP_RADIUS = 45  # pixels
        # How much further the SECOND nearest tip must be before the detection
        # is called a lone fingertip rather than something pinched between two.
        LONE_TIP_RATIO = float(os.environ.get("PILL_LONE_TIP_RATIO", 3.0))

        for det in detections:
            # Skip weak YOLO detections — these are often false positives
            if det["confidence"] < 0.40:
                continue

            pill_bbox = det["bbox"]
            pill_w = pill_bbox["x2"] - pill_bbox["x1"]
            pill_h = pill_bbox["y2"] - pill_bbox["y1"]
            pill_cx = (pill_bbox["x1"] + pill_bbox["x2"]) / 2
            pill_cy = (pill_bbox["y1"] + pill_bbox["y2"]) / 2

            for hand_idx, hand_bbox in enumerate(hand_bboxes):
                # Must have real bbox overlap.
                #
                # This used to be the one rejection that said nothing. Size,
                # aspect, palm distance and the fingertip test all print why
                # they refused; a pill that simply was not on the hand failed
                # here in silence, so a log could show a confident pill, a
                # detected hand and in_hand=False with no reason anywhere --
                # which is exactly what the 05:10 session of 23 Oct 2026
                # showed, and it cost a night of looking in the wrong place.
                #
                # Overlap is intersection over the SMALLER box, so a pill
                # wholly inside a hand scores ~1.0. A low number here means
                # the pill is somewhere else in the frame, not that the hand
                # is holding it badly.
                overlap = self._bbox_overlap(pill_bbox, hand_bbox)
                if overlap < overlap_threshold:
                    print(f"  [OverlapCheck] Pill is not on hand {hand_idx} "
                          f"(overlap={overlap:.2f}, need {overlap_threshold:.2f}, "
                          f"conf={det['confidence']:.2f}) — rejected")
                    continue

                # Size check: pill must be small relative to hand
                hand_w = hand_bbox["x2"] - hand_bbox["x1"]
                hand_h = hand_bbox["y2"] - hand_bbox["y1"]
                pill_area = max(1, pill_w * pill_h)
                hand_area = max(1, hand_w * hand_h)
                size_ratio = pill_area / hand_area

                if size_ratio > 0.35:
                    print(f"  [SizeCheck] Detection too large for pill "
                          f"(ratio={size_ratio:.2f}, max=0.35) — rejected")
                    continue

                # Aspect ratio check: pills are roughly round/square
                aspect = max(pill_w, pill_h) / max(1, min(pill_w, pill_h))
                if aspect > 3.5:
                    print(f"  [AspectCheck] Detection too elongated "
                          f"(aspect={aspect:.1f}, max=3.5) — rejected")
                    continue

                # Palm proximity: pill must be near palm center
                is_near_palm = True
                if hand_idx < len(all_palm_centers):
                    palm = all_palm_centers[hand_idx]
                    palm_dist = ((pill_cx - palm["x"])**2 + (pill_cy - palm["y"])**2)**0.5
                    hand_diag = (hand_w**2 + hand_h**2)**0.5
                    max_palm_dist = hand_diag * 0.8  # within 80% of hand diagonal
                    if palm_dist > max_palm_dist:
                        is_near_palm = False
                        print(f"  [PalmCheck] Too far from palm center "
                              f"(dist={palm_dist:.0f}px, max={max_palm_dist:.0f}px) — rejected")
                        continue

                # Fingertip false-positive rejection using MediaPipe landmarks.
                #
                # A fingertip mistaken for a pill sits ON one tip and nothing
                # else is near it. A pill actually being taken is PINCHED
                # BETWEEN two tips, which is where a tablet is held on its way
                # to the mouth -- so this test has to tell those apart, and the
                # old one could not.
                #
                # The old second clause, palm_dist > min_tip_dist * 2, read as
                # "much nearer the tip than the palm" but scaled off a quantity
                # that is almost zero: at tip=9px it asks only that the palm be
                # more than 18px away, and a palm is never that close to a
                # fingertip. It was true on every detection, so the rule
                # collapsed to "within 45px of any tip" and refused every
                # pinched pill it ever saw. Measured on the 01:30 session of
                # 23 Oct 2026: 37 detections, up to 0.79 confidence, two hands
                # in frame and the hand at the top of it, every one vetoed --
                # and because the veto multiplies overlap by 0.1 it can never
                # clear the 0.15 bar again, so it is a kill, not a penalty.
                #
                # Comparing the two nearest tips instead is scale-free: a lone
                # fingertip has one tip almost touching it and the next far
                # away; a pinch has two tips at about the same distance.
                is_at_fingertip = False
                if hand_idx < len(all_fingertips) and hand_idx < len(all_palm_centers):
                    tips = all_fingertips[hand_idx]
                    palm = all_palm_centers[hand_idx]
                    palm_dist = ((pill_cx - palm["x"])**2 + (pill_cy - palm["y"])**2)**0.5

                    ranked = sorted(
                        (((pill_cx - tip["x"])**2 + (pill_cy - tip["y"])**2)**0.5, ti)
                        for ti, tip in enumerate(tips))
                    min_tip_dist, nearest_tip = ranked[0] if ranked else (float("inf"), -1)
                    second_dist = ranked[1][0] if len(ranked) > 1 else float("inf")

                    if min_tip_dist < FINGERTIP_RADIUS and second_dist > min_tip_dist * LONE_TIP_RATIO:
                        is_at_fingertip = True
                        names = ["thumb", "index", "middle", "ring", "pinky"]
                        print(f"  [FingertipCheck] On the {names[nearest_tip]} tip alone "
                              f"(tip={min_tip_dist:.0f}px, next tip={second_dist:.0f}px, "
                              f"palm={palm_dist:.0f}px) — false positive")
                    elif min_tip_dist < FINGERTIP_RADIUS:
                        print(f"  [FingertipCheck] Between two tips "
                              f"(tip={min_tip_dist:.0f}px, next tip={second_dist:.0f}px) "
                              f"— a grasp, not a fingertip")

                effective = overlap * 0.1 if is_at_fingertip else overlap

                if effective > best_overlap:
                    best_overlap = effective
                if effective >= overlap_threshold:
                    in_hand_count += 1
                    # The confidence of THIS detection, the one on the hand.
                    in_hand_conf = max(in_hand_conf, float(det["confidence"]))
                    print(f"  [PillInHand] OK Pill confirmed in hand "
                          f"(overlap={overlap:.2f}, size={size_ratio:.2f}, "
                          f"conf={det['confidence']:.2f}, palm_ok={is_near_palm})")
                    break

        in_hand = best_overlap >= overlap_threshold
        return (in_hand, round(best_overlap, 3), in_hand_count,
                round(in_hand_conf if in_hand else 0.0, 3))

    # ── Legacy Sequential Verification (unused — kept for reference) ──

    def compute_temporal_confidence(self, batch_detections, batch_gestures):
        """
        Legacy sequential verification (no longer used by main loop).
        Replaced by analyze_keyframes_batch() for batch processing.

        Processes frames one-by-one in temporal order, advancing through
        three states. Each phase locks its BEST score independently:

          State 1 -> Medicine visible (pass >= 0.60 AND pill-in-hand)
            Scan frames for pill detection. Lock the best pill score.
            Advance to State 2 once medicine is confirmed.

          State 2 -> Grip / motion detected (pass >= 0.45)
            After medicine is found, scan for hand grip or upward motion.
            Lock the best gesture score.

          State 3 -> Medicine gone (pass >= 0.50)
            After motion, compare early vs late frames.
            If pill visible early but gone late -> medicine was taken.

        Final confidence = avg(weighted_sum, min_phase_score).
        The WEAKEST phase constrains the result — a single failed
        phase drags the entire confidence down. Per-phase minimums
        gate each verification tier:
          Auto-verify (>=0.85): every phase >= 0.50
          Needs confirmation (>=0.65): every phase >= 0.35

        Returns (confidence, phase_details) tuple.
        """
        n = len(batch_detections)

        # ── Phase 1: Best pill detection across all frames ─────────────
        # ONLY count a pill as "visible" when it spatially overlaps a hand.
        # Pills on a table (no hand overlap) get a heavily reduced score.
        best_pill = 0.0
        best_pill_frame = -1
        hand_with_pill = False
        best_in_hand_count = 0
        # How many frames actually had a pill IN a hand. A real pill being taken
        # is in the hand across several frames; a detector flicker on an empty
        # hand is in one. Auto-verify gates on this below so a single false
        # detection cannot confirm a dose on gesture strength alone.
        pill_in_hand_frames = 0

        for i in range(n):
            det = batch_detections[i]
            gest = batch_gestures[i]
            pill_score = max((d["confidence"] for d in det["detections"]), default=0.0)
            has_hand = gest["hands_detected"] > 0
            num_pills = len(det["detections"])

            # Check spatial overlap between pill bboxes and hand bboxes
            pill_in_hand, overlap, in_hand_count, in_hand_conf = self.is_pill_in_hand(
                det["detections"], gest
            )
            if pill_in_hand:
                pill_in_hand_frames += 1

            if pill_in_hand:
                # Pill is IN a hand — full score + hand bonus.
                # Scored on the pill that was on the hand, not on the best
                # detection anywhere in the frame; see is_pill_in_hand.
                score = min(1.0, in_hand_conf + 0.1)
            elif has_hand and pill_score > 0:
                # Hand detected but pill not overlapping — reduced score
                score = pill_score * 0.3
            else:
                # No hand at all — pill on table, essentially ignored
                score = pill_score * 0.1

            # Debug: log per-frame details
            if pill_score > 0 or has_hand:
                print(f"  [Phase1] frame {i}/{n}: pills={num_pills} pill_score={pill_score:.2f} "
                      f"hand={has_hand} overlap={overlap:.2f} in_hand={pill_in_hand} "
                      f"in_hand_count={in_hand_count} -> score={score:.2f}")

            if pill_in_hand and in_hand_count > best_in_hand_count:
                best_in_hand_count = in_hand_count

            if score > best_pill:
                best_pill = score
                best_pill_frame = i
                hand_with_pill = pill_in_hand

        phase1_score = best_pill
        # Phase 1 REQUIRES pill spatially overlapping a hand to pass.
        # This eliminates false positives from random objects on tables.
        phase1_pass = phase1_score >= 0.60 and hand_with_pill

        # ── Phase 2: Best grip/motion AFTER medicine was first seen ────
        best_gesture = 0.0
        best_grip = 0.0
        best_motion = 0.0
        motion_frame = -1

        search_start = max(0, best_pill_frame)  # start from when pill was seen
        for i in range(search_start, n):
            gest = batch_gestures[i]
            grip = gest["grip_confidence"]
            motion = gest["upward_motion_score"]
            gesture = max(grip, motion)

            if grip > best_grip:
                best_grip = grip
            if motion > best_motion:
                best_motion = motion
            if gesture > best_gesture:
                best_gesture = gesture
                motion_frame = i

        phase2_score = min(1.0, best_gesture)
        phase2_pass = phase2_score >= 0.45

        # ── Phase 3: Check if medicine is GONE ──────────────────────────
        # Uses the pill frame from Phase 1 as the anchor point.
        # Compares pill confidence AT best_pill_frame vs AFTER it.
        # If pill was visible at pill_frame but gone in later frames,
        # that's strong evidence the medicine was taken.
        phase3_score = 0.0
        pill_drop = 0.0
        best_gone_frame = n - 1

        # The pill was best detected at best_pill_frame (from Phase 1)
        # Check pill presence in frames AFTER the pill was seen
        at_pill_score = best_pill  # confidence when pill was visible (Phase 1)

        # Check pill scores in the LAST portion of the buffer (after pill frame)
        # Use frames from pill_frame onward (at least last 1/3)
        check_start = max(best_pill_frame + 1, n - max(1, n // 3))
        late_pill_max = 0.0
        late_pill_scores = []
        for i in range(check_start, n):
            det = batch_detections[i]
            pill_score = max((d["confidence"] for d in det["detections"]), default=0.0)
            late_pill_scores.append(pill_score)
            late_pill_max = max(late_pill_max, pill_score)

        # Also check post-motion frames (original Strategy 2)
        post_motion_pill = 0.0
        hand_returned = False
        frames_after_motion = 0
        if motion_frame >= 0:
            for i in range(motion_frame + 1, n):
                det = batch_detections[i]
                gest = batch_gestures[i]
                pill_score = max((d["confidence"] for d in det["detections"]), default=0.0)
                has_hand = gest["hands_detected"] > 0
                frames_after_motion += 1
                if has_hand:
                    hand_returned = True
                post_motion_pill = max(post_motion_pill, pill_score)

        pill_drop = at_pill_score - late_pill_max

        # Score Phase 3 using the best evidence available
        if at_pill_score >= 0.30:
            # We know the pill was visible (Phase 1 confirmed it)
            if late_pill_max < 0.30:
                # Pill clearly gone in later frames -> strong evidence
                phase3_score = min(1.0, pill_drop / at_pill_score) if at_pill_score > 0 else 0.0
                # Find the best "gone" frame
                best_gone_score = 1.0
                for i in range(check_start, n):
                    det = batch_detections[i]
                    ps = max((d["confidence"] for d in det["detections"]), default=0.0)
                    if ps < best_gone_score:
                        best_gone_score = ps
                        best_gone_frame = i
                print(f"  [Phase3] Pill gone! at_pill={at_pill_score:.2f} late={late_pill_max:.2f} drop={pill_drop:.2f}")
            elif post_motion_pill < 0.30 and frames_after_motion >= 2:
                # Late frames still detect something but post-motion frames don't
                phase3_score = min(1.0, (at_pill_score - post_motion_pill) / at_pill_score) if at_pill_score > 0 else 0.0
                print(f"  [Phase3] Pill gone post-motion: post_motion_pill={post_motion_pill:.2f}")
            elif late_pill_max < at_pill_score * 0.5:
                # Pill confidence dropped significantly (>50%) even if still faintly detected
                phase3_score = min(0.7, pill_drop / at_pill_score) if at_pill_score > 0 else 0.0
                print(f"  [Phase3] Pill fading: at_pill={at_pill_score:.2f} late={late_pill_max:.2f}")
            else:
                # Pill still clearly visible -> NOT taken
                phase3_score = 0.0
                print(f"  [Phase3] Pill still visible: at_pill={at_pill_score:.2f} late={late_pill_max:.2f}")
        elif motion_frame >= 0 and frames_after_motion > 0:
            # No strong pill detection at pill_frame but motion was detected
            if post_motion_pill < 0.30:
                phase3_score = 0.5  # partial credit
            else:
                phase3_score = 0.0
        else:
            # No pill detected at all and no motion — can't determine
            phase3_score = 0.0

        pill_after_motion = max(late_pill_max, post_motion_pill)
        phase3_pass = phase3_score >= 0.50

        # ── Final Confidence ──────────────────────────────────────────
        # The weakest phase CONSTRAINS the overall confidence.
        # A weighted average alone lets strong phases mask failed ones
        # (e.g. P1=1.0, P2=1.0, P3=0.0 -> 0.65 — wrongly passes confirm).
        # Now: confidence = avg(weighted_sum, min_phase), so a single
        # failed phase drags the entire score down.
        phases_passed = sum([phase1_pass, phase2_pass, phase3_pass])

        weighted_avg = (phase1_score * 0.35 + phase2_score * 0.30 + phase3_score * 0.35)
        min_phase = min(phase1_score, phase2_score, phase3_score)

        # Blend: 70% weighted average, 30% weakest phase.
        # This ensures strong overall evidence dominates while a single
        # failed phase still drags the score down meaningfully.
        # Example: P1=0.725, P2=1.0, P3=1.0 -> 0.7*0.904 + 0.3*0.725 = 0.851 OK
        # Example: P1=1.0,   P2=1.0, P3=0.0 -> 0.7*0.650 + 0.3*0.000 = 0.455 ✗
        confidence = (weighted_avg * 0.70) + (min_phase * 0.30)

        # Hard gate: all 3 phases must individually pass their thresholds
        if phases_passed < 3:
            confidence = min(confidence, 0.60)
        if phases_passed < 2:
            confidence = min(confidence, 0.35)

        # Per-phase minimums for each verification tier:
        #   Auto-verify (>=0.85): every phase must score >= 0.50
        #   Needs confirmation (>=0.65): every phase must score >= 0.35
        if min_phase < 0.50:
            confidence = min(confidence, 0.84)   # block auto-verify
        if min_phase < 0.35:
            confidence = min(confidence, 0.64)   # block needs_confirmation

        # ── Real pill evidence gate for AUTO-VERIFY ──────────────────────────
        #
        # Auto-verify ('taken', >= 0.85) used to ride on the gesture score alone.
        # On 15 Dec 2026 an empty hand raised toward a laptop, during a Panadol
        # window, was auto-confirmed as a dose taken: P1 "pill in hand" was an
        # open hand with no pill (one flickered detection at 0.81), P2 "hand to
        # mouth" scored 0.90 on a frame looking down at the desk, and the blended
        # 0.882 cleared the bar -- while the dose that actually showed a pill
        # scored 0.82 and only asked for confirmation. The decisive phase is the
        # pill in the hand, so auto-verify now needs that evidence to be real:
        # the pill clearly in hand AND seen across at least two frames. A true
        # pill being taken is in the hand over several frames; a false detection
        # is in one. Short of that the dose is not rejected -- it drops to
        # needs_verification for the wearer or caregiver to confirm, which is the
        # safe direction for a medication the record says was taken.
        AUTO_PILL_SCORE = float(os.environ.get("MED_AUTO_MIN_PILL_SCORE", 0.75))
        AUTO_PILL_FRAMES = int(os.environ.get("MED_AUTO_MIN_IN_HAND_FRAMES", 2))
        if best_pill < AUTO_PILL_SCORE or pill_in_hand_frames < AUTO_PILL_FRAMES:
            if confidence >= 0.85:
                print(f"  [Confidence] pill evidence too weak to auto-verify "
                      f"(best_pill={best_pill:.3f} < {AUTO_PILL_SCORE} or "
                      f"in_hand_frames={pill_in_hand_frames} < {AUTO_PILL_FRAMES}); "
                      f"dropping to needs_verification")
            confidence = min(confidence, 0.84)   # needs human confirmation

        print(f"  [Confidence] weighted_avg={weighted_avg:.3f} min_phase={min_phase:.3f} "
              f"-> blended={confidence:.3f} phases_passed={phases_passed}/3 "
              f"pill_in_hand_frames={pill_in_hand_frames} best_pill={best_pill:.3f}")

        phase_details = {
            "phase1_medicine_visible": {
                "score": float(round(phase1_score, 3)),
                "pass": bool(phase1_pass),
                "best_pill": float(round(best_pill, 3)),
                "pill_score": float(round(best_pill, 3)),
                "pill_frame": int(best_pill_frame),
                "pill_in_hand": bool(hand_with_pill),
                "in_hand_count": int(best_in_hand_count),
                "in_hand_frames": int(pill_in_hand_frames),
            },
            "phase2_grip_and_motion": {
                "score": float(round(phase2_score, 3)),
                "pass": bool(phase2_pass),
                "grip": float(round(best_grip, 3)),
                "motion": float(round(best_motion, 3)),
                "motion_frame": int(motion_frame),
            },
            "phase3_medicine_gone": {
                "score": float(round(phase3_score, 3)),
                "pass": bool(phase3_pass),
                "pill_after_motion": float(round(pill_after_motion, 3)),
                "pill_drop": float(round(max(0, best_pill - pill_after_motion), 3)),
                "hand_returned": bool(hand_returned),
                "frames_after": int(frames_after_motion),
                "gone_frame": int(best_gone_frame),
            },
            "phases_passed": int(phases_passed),
            "min_phase_score": float(round(min_phase, 3)),
            "weighted_avg": float(round(weighted_avg, 3)),
        }

        return round(float(confidence), 3), phase_details

    def classify_event(self, confidence):
        """
        Classify event based on confidence thresholds from FE-7.
        Returns classification and recommended action.
        """
        return self.event_policy.legacy_classification(confidence)

    def _attach_event_record(self, result, evidence_frames=None):
        from .core.contracts import EventContext, EventRecord
        context = EventContext(
            user_id=self.user_id,
            timestamp=result.get("timestamp", ""),
            medication_ids=list(self.medication_ids),
            # EventRecord has carried a transcript_id since the contracts were
            # written and never had one to put in it, because the only thing
            # that could supply it returned None.
            transcript_id=(self.transcriber.recent_id(30)
                           if self.transcriber is not None else None),
        )
        detection = self.event_plugin.from_pipeline_result(result, context, evidence_frames)
        status = self.event_policy.status_for(detection.confidence)
        result["event"] = EventRecord.from_detection(detection, context, status).to_dict()
        return result

    def analyze_buffer(self):
        """
        Run full temporal-sequence analysis on the current keyframe buffer.

        Splits frames into early/mid/late phases and scores the
        medication-taking sequence pattern.  Returns detection result
        with per-phase breakdown, confidence score, and classification.
        """
        frames = self.extractor.get_frames_for_analysis()
        if not frames:
            return None

        # Run detectors across the full buffer (per-frame results)
        batch_detections = self.detector.detect_batch(frames)
        batch_gestures   = self.gesture.analyze_batch(frames)


        # Compute temporal confidence using phase analysis
        confidence, phase_details = self.compute_temporal_confidence(
            batch_detections, batch_gestures
        )

        # Attach the best keyframe ID per phase from the frames analyzed
        # IMPORTANT: ensure each phase gets a UNIQUE frame so Phase 3 doesn't
        # overwrite Phase 1's evidence frame during tagging.
        p1 = phase_details.get("phase1_medicine_visible", {})
        p2 = phase_details.get("phase2_grip_and_motion", {})
        p3 = phase_details.get("phase3_medicine_gone", {})

        pf_idx = p1.get("pill_frame", -1)
        if 0 <= pf_idx < len(frames):
            p1["keyframe_id"] = frames[pf_idx]["id"]

        mf_idx = p2.get("motion_frame", -1)
        if 0 <= mf_idx < len(frames):
            p2["keyframe_id"] = frames[mf_idx]["id"]

        gf_idx = p3.get("gone_frame", -1)
        # Ensure gone_frame is different from pill_frame
        # If they're the same, use the very last frame instead
        if gf_idx == pf_idx and len(frames) > 1:
            gf_idx = len(frames) - 1
            # If that's also pill_frame, try second-to-last
            if gf_idx == pf_idx and len(frames) > 2:
                gf_idx = len(frames) - 2
        if 0 <= gf_idx < len(frames):
            p3["keyframe_id"] = frames[gf_idx]["id"]

        print(f"  [Keyframes] P1=frame[{pf_idx}] P2=frame[{mf_idx}] P3=frame[{gf_idx}]")

        # Classify the event
        classification = self.classify_event(confidence)

        # Collect frame quality stats from the buffer
        buffer = self.extractor.get_buffer()
        blur_scores = [kf.get("blur_score", 0) for kf in buffer]
        avg_blur = float(np.mean(blur_scores)) if blur_scores else 0.0

        result = {
            "action_type": "medication_intake",
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "final_confidence": confidence,
            "frames_analyzed": len(frames),
            "frame_quality": {
                "avg_blur_score": round(avg_blur, 2),
                "min_blur_score": round(min(blur_scores), 2) if blur_scores else 0,
                "all_frames_sharp": all(s >= 100 for s in blur_scores),
            },
            "phase_details": phase_details,
            "keyframe_buffer": [kf["id"] for kf in buffer],
            **classification
        }
        self._attach_event_record(result)

        # ── Medicine counter: track verified intakes ────────────────────
        # All 3 phases must pass for the counter to increment:
        # Phase 1 (pill in hand) + Phase 2 (grip/motion) + Phase 3 (pill gone)
        in_hand_count = phase_details.get("phase1_medicine_visible", {}).get("in_hand_count", 0)

        # ===============================================================
        # NOTE: All tagging and DB logging is now handled EXCLUSIVELY
        # by the batch analysis in run_on_video().
        # analyze_buffer() is only used for:
        #   1. Status API responses (last_result cache)
        #   2. Final analysis summary at shutdown (informational only)
        # It does NOT tag keyframes or log medications as taken.
        # ===============================================================

        # Add counter to result (for status API)
        result["medicines_taken_count"] = self.medicines_taken_count
        result["medicines_detected_this_session"] = self.medicines_detected_this_session
        result["expected_medicine_count"] = self.expected_medicine_count
        result["medicines_remaining"] = max(0, self.expected_medicine_count - self.medicines_taken_count)

        # Cache result for status API
        current_phases = phase_details.get("phases_passed", 0)
        last_phases = self.last_result.get("phase_details", {}).get("phases_passed", 0) if self.last_result else -1
        if not self.last_result or current_phases > last_phases or \
           (current_phases == last_phases and result["final_confidence"] >= self.last_result.get("final_confidence", 0)):
            self.last_result = result

        return result

    async def report_detection(self, result, user_id, medication_id, scheduled_time, token):
        """
        Send detection result to the Node.js dashboard backend API.
        Creates a medication log entry automatically or triggers confirmation notification.
        """
        if result["action"] == "discard":
            return  # Don't report low confidence detections

        headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}

        payload = {
            "medication_id": medication_id,
            "scheduled_time": scheduled_time,
            "status": "needs_verification" if result["action"] == "log_automatically" else "scheduled",
            "verification_method": "visual",
            "confidence_score": result["final_confidence"],
            "keyframe_id": result["keyframe_buffer"][0] if result["keyframe_buffer"] else None,
            "notes": result["message"],
        }

        async with httpx.AsyncClient() as client:
            try:
                response = await client.post(
                    f"{self.api_base}/api/medications/logs",
                    json=payload,
                    headers=headers,
                    timeout=5.0
                )
                if response.status_code == 201:
                    print(f"Detection logged successfully: confidence={result['final_confidence']}")
                else:
                    print(f"API error: {response.status_code} - {response.text}")
            except Exception as e:
                print(f"Failed to report detection: {e}")

    def quick_scan(self, frame):
        """
        Lightweight single-frame check (~110ms).
        Returns True if a pill is detected AND either:
          - pill is near/in hand (spatial overlap), OR
          - upward motion is detected (hand moving to mouth)
          - hand is detected with pill (relaxed: just both present)
        This triggers the heavy full-buffer analysis.
        """
        detections = self.detector.detect(frame)
        if not detections:
            return False

        # Pill found — check for hand or motion
        gesture = self.gesture.analyze_frame(frame)
        hands_detected = gesture["hands_detected"]
        
        if hands_detected == 0:
            print(f"[QuickScan] Pill detected ({len(detections)} pills, best={max(d['confidence'] for d in detections):.2f}), but no hands found.")
            return False

        # Trigger if pill overlaps hand IN PALM AREA or upward motion detected
        pill_in_hand, overlap, _, _ = self.is_pill_in_hand(detections, gesture)
        has_motion = gesture["upward_motion_score"] > 0.3

        print(f"[QuickScan] Pill: {len(detections)} | Hands: {hands_detected} | "
              f"Pill-in-palm: {pill_in_hand} (overlap={overlap:.2f}) | Motion: {has_motion} "
              f"(score={gesture['upward_motion_score']:.2f}) | Trigger: {pill_in_hand or has_motion}")

        return pill_in_hand or has_motion

    def is_within_schedule_window(self, scheduled_times, window_minutes=180):
        """
        Check if current time is within ±window_minutes of any scheduled time.
        scheduled_times: list of "HH:MM" strings, e.g. ["08:00", "20:00"]
        Returns True if pipeline should be actively scanning.
        """
        if not scheduled_times:
            return True  # no schedule = always active

        # datetime and timedelta are imported at module level
        now = datetime.now()
        current_minutes = now.hour * 60 + now.minute

        for t in scheduled_times:
            try:
                parts = t.split(":")
                sched_minutes = int(parts[0]) * 60 + int(parts[1])
                diff = abs(current_minutes - sched_minutes)
                # Handle midnight wrap
                diff = min(diff, 1440 - diff)
                if diff <= window_minutes:
                    return True
            except (ValueError, IndexError):
                continue

        return False

    def analyze_keyframes_batch(self):
        """
        Strict sequential 3-phase medication intake detection.
        
        Phase 1 GATES everything — if no pill-in-hand is found, Phase 2
        and Phase 3 are never attempted. This prevents false evidence from
        random frames when no medicine is actually visible.
        
        Phases are checked in strict temporal order — each phase ONLY
        examines frames that come AFTER the previous phase's frame:
        
          Phase 1: Pill is near/in palm area (YOLO pill + MediaPipe hand overlap)
                   → picks the frame with HIGHEST pill-in-hand confidence
          Phase 2: Hand moves upward toward mouth (frames AFTER P1 only)
                   → picks the frame with BEST motion evidence (highest score)
          Phase 3: Hand comes back into view with NO pill (frames AFTER P2 only)
                   → picks the frame with BEST empty-hand evidence
        
        Chronological ordering is enforced: P1 < P2 < P3 timestamps.
        
        Returns list of result dicts. Empty list if no sequences found.
        """
        import cv2

        # ── Schedule gate: only analyze when medication is active ─────
        if not self.medication_ids or not self.scheduled_time:
            print(f"[BatchAnalysis] No medication scheduled — skipping analysis")
            return []

        buffer = self.extractor.get_buffer()
        print(f"[BatchAnalysis] Buffer has {len(buffer)} frames")
        if len(buffer) < 3:
            print(f"[BatchAnalysis] Not enough frames in buffer ({len(buffer)} < 3), skipping")
            return []
        
        # Check what keys the buffer frames have
        sample_keys = list(buffer[0].keys()) if buffer else []
        print(f"[BatchAnalysis] Frame keys: {sample_keys}")
        has_raw = sum(1 for b in buffer if b.get('raw_frame') is not None)
        print(f"[BatchAnalysis] Frames with raw_frame: {has_raw}/{len(buffer)}")

        # At 5 FPS, the buffer can hold up to 300 frames (60 seconds).
        # Analyzing all 300 with YOLO + MediaPipe would be too slow.
        # Sample up to 60 evenly-spaced frames (~1 per second of buffer time).
        max_analyze = 60
        if len(buffer) > max_analyze:
            step = len(buffer) / max_analyze
            indices = [int(i * step) for i in range(max_analyze)]
            frames = [buffer[i] for i in indices]
        else:
            frames = list(buffer)

        # Run YOLO batch (single ONNX call for all 8 frames) + MediaPipe per frame
        import time as _time
        t_start = _time.time()

        # Prepare frame data for batch YOLO
        valid_frames = []
        for kf in frames:
            raw = kf.get("raw_frame")
            if raw is not None:
                valid_frames.append({"frame": raw, "timestamp": kf.get("timestamp", ""), "id": kf.get("id", ""), "kf": kf})

        if len(valid_frames) < 3:
            print(f"[BatchAnalysis] Not enough valid frames ({len(valid_frames)} < 3)")
            return []

        # ── Hands first. The pill detector only where a hand is. ─────────
        #
        # A pass has to finish inside the rolling buffer or the frames captured
        # while it runs age out without anybody looking at them. Measured 23 Oct
        # 2026 on this machine: the pill model costs 500 ms a frame and does not
        # get faster with fewer or more threads (2 threads 30.9 s, 7 threads
        # 31.7 s for 60 frames, the middle worse than both), MediaPipe costs
        # 101 ms. Sixty frames through both is 36 s against a 30 s buffer, so
        # roughly one window in six was ever examined and a dose taken in the
        # gaps left no trace at all.
        #
        # Running the cheap model first and the expensive one only where it can
        # change the answer brings that to about 23 s. Nothing is lost: every
        # phase already requires a hand -- Phase 1 is pill_in_hand AND hands>0,
        # Phase 2 needs hands>0, Phase 3 needs hands>0 and not pill_in_hand --
        # so a frame with no hand in it cannot contribute to a sequence however
        # confident the pill detector is about it. On this session's frames 33
        # of 57 had a hand, so about four frames in ten skip the 500 ms step.
        #
        # MediaPipe still runs on EVERY frame, in order: upward motion is
        # computed from a rolling history of hand positions, and feeding it a
        # subset would corrupt the motion score for the frames that remain.
        t0 = _time.time()
        gestures = []
        for vf in valid_frames:
            try:
                gestures.append(self.gesture.analyze_frame(vf["frame"]))
            except Exception as e:
                print(f"[BatchAnalysis] gesture failed on a frame: {e}")
                gestures.append({"hands_detected": 0})
        t_mp = _time.time() - t0
        hand_frames = [i for i, g in enumerate(gestures)
                       if (g.get("hands_detected") or 0) > 0]
        print(f"[BatchAnalysis] Hands: {len(hand_frames)}/{len(valid_frames)} frames "
              f"in {t_mp:.1f}s")

        t0 = _time.time()
        batch_results = [None] * len(valid_frames)
        if hand_frames:
            sub_results = self.detector.detect_batch(
                [valid_frames[i] for i in hand_frames])
            for i, r in zip(hand_frames, sub_results):
                batch_results[i] = r
        t1 = _time.time()
        print(f"[BatchAnalysis] YOLO batch: {len(hand_frames)} of {len(valid_frames)} "
              f"frames (the ones with a hand) in {t1-t0:.1f}s")

        # Combine the two
        analyzed = []
        for fi, vf in enumerate(valid_frames):
            raw = vf["frame"]
            det_result = batch_results[fi]
            detections = det_result["detections"] if det_result else []
            try:
                gesture = gestures[fi]
                hands = gesture.get("hands_detected", 0) or 0

                # The model misses this wearer's tablets entirely -- see
                # find_pills_in_palm for the measurement. Shape-based
                # candidates are added inside the hand boxes, and only there,
                # so the rest of this function cannot tell which detector
                # found what. Anything the model already boxed in the same
                # place wins, because its confidence is a real score and this
                # one is a constant.
                if hands > 0:
                    from .detector import find_pills_in_palm
                    palm_hits = find_pills_in_palm(
                        raw, gesture.get("all_hand_bboxes") or [])
                    for cand in palm_hits:
                        if not any(self._bbox_overlap(cand["bbox"], d["bbox"]) > 0.3
                                   for d in detections):
                            detections.append(cand)
                    if palm_hits:
                        print(f"  [PalmShape] {len(palm_hits)} pill-shaped blob(s) "
                              f"in hand on frame {fi}")
                # best_pill is the best detection ANYWHERE in the frame. It is
                # kept for the diagnostics and for the Phase 1 gate's cheap
                # first pass, and it is deliberately NOT what any phase is
                # scored on -- see in_hand_conf below and is_pill_in_hand.
                best_pill = max((d["confidence"] for d in detections), default=0.0)
                pih = False
                overlap = 0.0
                in_hand_count = 0
                in_hand_conf = 0.0
                if detections and hands > 0:
                    pih, overlap, in_hand_count, in_hand_conf = self.is_pill_in_hand(detections, gesture)

                hand_y = 1.0
                hbox = gesture.get("hand_bbox")
                if hbox:
                    hand_y = ((hbox["y1"] + hbox["y2"]) / 2.0) / raw.shape[0]

                motion = gesture.get("upward_motion_score", 0)
                near_top = gesture.get("hand_near_top", False)
                near_top_score = gesture.get("hand_near_top_score", 0)

                print(f"  [F{fi}] pill={best_pill:.2f} in_hand_conf={in_hand_conf:.2f} "
                      f"dets={len(detections)} in_hand={pih} "
                      f"hands={hands} hand_y={hand_y:.2f} motion={motion:.2f} "
                      f"near_top={near_top}" + ("" if hands else " (no hand — pill model skipped)"))

                analyzed.append({
                    "kf": vf["kf"], "frame": raw, "detections": detections,
                    "gesture": gesture, "best_pill": best_pill,
                    "pill_in_hand": pih, "overlap": overlap,
                    "in_hand_conf": in_hand_conf,
                    "in_hand_count": in_hand_count, "hands": hands,
                    "hand_y": hand_y, "motion": motion,
                    "near_top": near_top, "near_top_score": near_top_score,
                    "timestamp": vf.get("timestamp", ""),
                })
            except Exception as e:
                print(f"[BatchAnalysis] Frame {fi} error: {e}")
                continue

        t_total = _time.time() - t_start
        print(f"[BatchAnalysis] Total inference: {len(analyzed)} frames in {t_total:.1f}s")

        if len(analyzed) < 3:
            print(f"[BatchAnalysis] Not enough analyzed frames ({len(analyzed)} < 3), skipping")
            return []

        print(f"[BatchAnalysis] Analyzing {len(analyzed)} frames from buffer of {len(buffer)}...")

        # Diagnostic: print what each frame sees
        for i, a in enumerate(analyzed):
            print(f"  [F{i}] pill={a['best_pill']:.2f} "
                  f"in_hand_conf={a['in_hand_conf']:.2f} in_hand={a['pill_in_hand']} "
                  f"hands={a['hands']} hand_y={a['hand_y']:.2f} motion={a['motion']:.2f} "
                  f"near_top={a['near_top']} pills_count={a['in_hand_count']}")

        # ── PHASE 1 GATE: scan ALL frames for a pill ───────────
        # If no frame in the entire buffer has a pill detected,
        # there is no medication event happening — abort immediately.
        # We NO LONGER strictly require MediaPipe to detect a hand here,
        # because MediaPipe often fails on compressed RTSP streams.
        # We will let the Gemini VLM verify if the pill is actually in a hand.
        any_pill = any(
            a["best_pill"] >= 0.45
            for a in analyzed
        )
        if not any_pill:
            print(f"[BatchAnalysis] PHASE 1 GATE: No pill detected in any frame — aborting")
            return []

        # ── Strict Sequential 3-Phase Detection ──────────────────────
        results = []
        search_start = 0

        while search_start < len(analyzed) - 2:
            # ── PHASE 1: Pill in hand — BEST evidence frame ──────────
            # Requires BOTH: YOLO detects pill AND MediaPipe confirms
            # the pill bbox spatially overlaps the hand's palm area.
            # Pick the frame with HIGHEST pill confidence for best evidence.
            p1_idx = None
            p1_data = None
            best_p1_pill = -1.0
            # Phase 1 may be found anywhere there is still room for the two
            # phases that must follow it -- which is exactly what the `while`
            # above already requires, so the bound is len - 2 and nothing more.
            #
            # This used to stop at 70% of the remaining buffer, "to leave room
            # for P2/P3". That reserve was 18 of 60 frames, and the wearer's
            # 07:15 dose fell inside it. The only pill-in-hand frames in the
            # entire buffer were 48, 49 and 50, all outside the 0..41 window,
            # so this printed "No Phase 1 (pill in hand) from frame 0" while
            # their own log, moments earlier, read:
            #
            #     [F48] pill=0.79 in_hand=True hands=1 pills_count=1
            #     [F49] pill=0.81 in_hand=True hands=1 pills_count=1
            #     [F50] pill=0.77 in_hand=True hands=1 pills_count=1
            #
            # Replaying those 60 frames through this loop with the bound opened
            # finds P1=49, P2=51 (hand gone), P3=54 at confidence 0.837 --
            # needs_verification, with its three evidence frames.
            #
            # A proportional reserve could not have been right: it scales with
            # the buffer instead of with the two frames actually needed, so the
            # larger the buffer the more evidence it hid. Phase 2 and Phase 3
            # already fail on their own terms when there is genuinely no room,
            # and both advance search_start, so a late Phase 1 costs one pass
            # of the loop rather than the whole sequence.
            p1_search_end = len(analyzed) - 2
            for i in range(search_start, p1_search_end):
                a = analyzed[i]
                # The 0.45 bar is applied to the pill ON THE HAND, not to the
                # best detection in the frame. Applying it to the frame max
                # let a 0.41 blob on a hand pass the gate on the strength of a
                # 0.79 detection on the other side of the room, and then be
                # SCORED as 0.79 -- which is the 9 December false dose.
                if a["pill_in_hand"] and a["in_hand_conf"] >= 0.45 and a["hands"] > 0:
                    if a["in_hand_conf"] > best_p1_pill:
                        best_p1_pill = a["in_hand_conf"]
                        p1_idx = i
                        p1_data = a

            if p1_data is None:
                print(f"[BatchAnalysis] No Phase 1 (pill in hand) from frame {search_start}")
                break

            print(f"  [Phase1] OK Best pill-in-hand at frame {p1_idx} "
                  f"(in_hand_conf={p1_data['in_hand_conf']:.2f}, "
                  f"frame_best={p1_data['best_pill']:.2f}, "
                  f"count={p1_data['in_hand_count']})")

            # ── PHASE 2: Hand moves toward mouth (ONLY frames AFTER P1) ──
            # Pick the BEST motion frame, not just the first match.
            # Score each candidate by: how high the hand is + motion score + near-top.
            # The best frame is the one that most clearly shows the hand-to-mouth action.
            p2_idx = None
            p2_data = None
            best_p2_composite = -1.0
            consecutive_no_hand = 0
            hand_disappeared_start = None
            p2_disappeared = False  # track if P2 is via hand-disappearance fallback
            # Cumulative (not strictly consecutive) count of frames where the
            # hand is out of view after Phase 1. On a chest camera the hand
            # sweeps UP out of frame to reach the mouth and flickers at the
            # edge on the way, so a brief 1-2 frame reappearance must not reset
            # the count to zero -- only a SUSTAINED return of the hand does.
            cumulative_no_hand = 0
            hand_back_frames = 0

            for i in range(p1_idx + 1, len(analyzed)):
                a = analyzed[i]

                if a["hands"] > 0:
                    consecutive_no_hand = 0  # reset
                    hand_back_frames += 1
                    # A sustained return (3+ frames in view) means the hand did
                    # not leave for the mouth after all; forget the earlier
                    # disappearance so any later drop is judged on its own.
                    if hand_back_frames >= 3:
                        cumulative_no_hand = 0
                        hand_disappeared_start = None
                    # Check if hand is moving UPWARD (hand_y decreasing)
                    prev_y = analyzed[i - 1]["hand_y"] if i > 0 else p1_data["hand_y"]
                    moving_up = (prev_y - a["hand_y"]) > 0.01
                    hand_risen_from_p1 = (p1_data["hand_y"] - a["hand_y"]) > 0.03
                    face_region = a["near_top"] or a["hand_y"] < 0.45

                    # Must satisfy motion criteria to be a candidate
                    is_valid = (
                        (moving_up and face_region)
                        or (hand_risen_from_p1 and face_region)
                        or a["hand_y"] < 0.30
                    )
                    if is_valid:
                        # Composite score: lower hand_y = higher score, plus motion bonus
                        height_score = max(0, 1.0 - a["hand_y"])  # 0-1, higher = hand higher up
                        motion_bonus = a["motion"] * 0.3
                        near_top_bonus = a["near_top_score"] * 0.2
                        composite = height_score * 0.5 + motion_bonus + near_top_bonus
                        if composite > best_p2_composite:
                            best_p2_composite = composite
                            p2_idx = i
                            p2_data = a
                else:
                    consecutive_no_hand += 1
                    cumulative_no_hand += 1
                    hand_back_frames = 0
                    if hand_disappeared_start is None:
                        hand_disappeared_start = i
                    # Fallback: the hand has been out of view for 3+ frames
                    # OVERALL (short flickers forgiven) AND the pill is no
                    # longer visible. This is gated behind a Phase-1
                    # pill-in-hand, so a pill was already confirmed in THIS
                    # hand; the hand then leaving frame while its confidence
                    # drops is the clearest intake signal a chest camera can
                    # give. Only used when no clearer hand-visible upward
                    # motion was found (p2_data is None).
                    if cumulative_no_hand >= 3 and p2_data is None:
                        if a["best_pill"] < p1_data["best_pill"] - 0.10:
                            p2_idx = hand_disappeared_start
                            p2_data = analyzed[hand_disappeared_start]
                            p2_disappeared = True
                            break

            if p2_data is None:
                print(f"[BatchAnalysis] No Phase 2 (hand toward mouth) after P1 at frame {p1_idx}")
                search_start = p1_idx + 1
                continue

            # Compute Phase 2 score
            if p2_data["hands"] > 0 and not p2_disappeared:
                p2_score = max(p2_data["motion"], p2_data.get("near_top_score", 0))
                # Height bonuses, not floors. These were `max(p2_score, X)`,
                # which meant any visible hand scored >= 0.75 regardless of
                # motion — a hand near the face scored the same whether it
                # held a pill, a pen, or nothing at all.
                if p2_data["hand_y"] < 0.25:
                    p2_score += 0.25
                elif p2_data["hand_y"] < 0.35:
                    p2_score += 0.20
                elif p2_data["hand_y"] < 0.45:
                    p2_score += 0.15
                elif p2_data["hand_y"] < 0.55:
                    p2_score += 0.10
                p2_score = min(1.0, p2_score)

                # Phase 2 previously ignored the pill signal entirely, judging
                # only hand position, so "a hand near the face scored the same
                # whether it held a pill, a pen, or nothing at all". The pill
                # signal therefore belongs here -- but as evidence, NOT as a
                # veto, and this used to reject the sequence outright whenever
                # the pill was not visible.
                #
                # That rejected every genuine dose, for a physical reason. From
                # the wearer's log:
                #
                #     F4:  pill=0.51  in_hand=True  hand_y=0.13
                #     F18: pill=0.00  hands=1  hand_y=0.09  near_top=True
                #     F22: pill=0.00  hands=1  hand_y=0.22  near_top=True
                #
                # Phase 1 had confirmed the pill in that hand (overlap 1.00,
                # palm_ok). As the hand rises the fingers close round a 13 mm
                # tablet and the detector reads 0.00 -- it is being asked to see
                # through a fist. Worse, the disappearance is CONFIRMING
                # evidence, not disqualifying: a pill vanishing between hand and
                # mouth is the event, and Phase 3 exists to check it is gone.
                #
                # What rules out the pen is Phase 1, which has already vouched
                # for a pill in this same hand moments earlier. So the signal
                # now scales the score: still visible is worth something, no
                # longer visible costs a little, and neither aborts a sequence.
                p2_pill = p2_data.get("best_pill", 0.0)
                if p2_pill >= PHASE2_MIN_PILL_CONF:
                    p2_score = min(1.0, p2_score + 0.10)
                else:
                    p2_score = max(0.0, p2_score - 0.10)
                    print(f"  [Phase2] pill not visible at frame {p2_idx} "
                          f"(best_pill={p2_pill:.3f}); expected once the hand "
                          f"closes, so the sequence continues with a reduced "
                          f"score")
                print(f"  [Phase2] OK Best hand-toward-mouth at frame {p2_idx} "
                      f"(hand_y={p2_data['hand_y']:.2f}, motion={p2_data['motion']:.2f}, "
                      f"composite={best_p2_composite:.2f}, score={p2_score:.2f})")
            else:
                # Hand disappeared for 3+ frames = body cam evidence.
                # Lowered from a flat 0.80: a hand simply leaving frame is weak
                # evidence (it happens reaching for anything off-camera), and
                # at 0.80 it contributed as much as a clearly observed motion.
                p2_score = 0.60
                print(f"  [Phase2] OK Hand disappeared for {cumulative_no_hand} frames (flickers forgiven) at {p2_idx}")

            # ── PHASE 3: Hand comes back EMPTY (ONLY frames AFTER P2) ──
            # Pick the BEST empty-hand frame: hand visible, no pill, lowest pill confidence.
            # Also factor in hand visibility (more hands detected = better evidence).
            p3_idx = None
            p3_data = None
            best_p3_score = -1.0

            for i in range(p2_idx + 1, len(analyzed)):
                a = analyzed[i]
                # Skip if pill is still clearly in hand
                if a["pill_in_hand"]:
                    continue

                # REQUIRE: hand must be visible AND palm must be empty
                if a["hands"] > 0 and not a["pill_in_hand"]:
                    # Score: prefer LOW pill confidence (hand truly empty)
                    # and HIGH hand visibility (clear proof hand returned)
                    emptiness = max(0, 1.0 - a["best_pill"])  # 0-1, higher = less pill
                    hand_visibility = min(1.0, a["hands"] * 0.5)  # more hands = better
                    # Prefer frames where hand is back in lower area (returned from mouth)
                    returned_bonus = max(0, a["hand_y"] - 0.3) * 0.5 if a["hand_y"] > 0.3 else 0
                    composite = emptiness * 0.6 + hand_visibility * 0.2 + returned_bonus * 0.2
                    if composite > best_p3_score:
                        best_p3_score = composite
                        p3_idx = i
                        p3_data = a

            if p3_data is None:
                print(f"[BatchAnalysis] No Phase 3 (hand back empty) after P2 at frame {p2_idx}")
                search_start = p2_idx + 1
                continue

            print(f"  [Phase3] OK Best hand-back-empty at frame {p3_idx} "
                  f"(pill={p3_data['best_pill']:.2f}, hands={p3_data['hands']}, "
                  f"in_hand={p3_data['pill_in_hand']}, score={best_p3_score:.2f})")

            # ── Verify chronological ordering: P1 < P2 < P3 ──────────
            p1_ts = p1_data.get("timestamp", "")
            p2_ts = p2_data.get("timestamp", "")
            p3_ts = p3_data.get("timestamp", "")
            if p1_ts and p2_ts and p3_ts:
                if not (p1_ts <= p2_ts <= p3_ts):
                    print(f"[BatchAnalysis] ✗ Timestamps out of order: P1={p1_ts} P2={p2_ts} P3={p3_ts} — rejecting")
                    search_start = p1_idx + 1
                    continue
            # Also verify frame indices are strictly ordered
            if not (p1_idx < p2_idx < p3_idx):
                print(f"[BatchAnalysis] ✗ Frame indices out of order: P1={p1_idx} P2={p2_idx} P3={p3_idx} — rejecting")
                search_start = p1_idx + 1
                continue

            # ── A pill seen on one frame is the detector's noise floor ────
            #
            # find_pills_in_palm() reports a bright blob inside a MediaPipe
            # hand box at a fixed 0.55, because best_model.onnx does not
            # detect this wearer's tablets at all (see detector.py). That
            # shape test was measured on ordinary footage: it fired inside a
            # hand in 2 of 62 keyframes. So roughly 3% of ANY frames carry a
            # blob, intake or not, and across a 20-frame sequence a lone one
            # is the expected background rate rather than evidence.
            #
            # Both false doses of 9 December had exactly ONE in-hand frame.
            # The 23 October intake that this detector is regression-tested
            # against has three consecutive ones (frames 48, 49, 50), because
            # a tablet actually held stays held while the hand rises.
            #
            # This rejects the sequence outright instead of downgrading it to
            # needs_confirmation: a question the wearer cannot answer ("was
            # there a pill in your hand 6 hours ago?") is still a false
            # positive, just a politer one. Phases stay as lenient as they
            # were; only the in-hand evidence has to be seen twice.
            #
            # The two must fall inside ONE intake motion, which is exactly the
            # span the three phases already bracket: Phase 1 (pill in hand)
            # through Phase 3 (hand back empty). Count the in-hand frames across
            # that window -- plus a short lookback behind the anchor, because
            # Phase 1 picks the HIGHEST-confidence in-hand frame and a real
            # grip's confirmations can straddle it:
            #
            #     10 Dec:  [F33] 0.55   [F36] 0.79 (anchor)   -- 3 apart
            #     10 Dec:  [F4]  0.51 (anchor)   [F18] 0.55    -- 14 apart
            #
            # Both are genuine doses this wearer's detector confirmed on two
            # frames as the hand fumbled then raised; a tight window centred on
            # the anchor rejected them. The window that matters is the motion
            # itself. The one guarantee kept is the one that caught every false
            # dose: a lone palm-shape blob is ONE in-hand frame, still under the
            # bar, still rejected. MED_IN_HAND_SPAN is now just how far behind
            # the anchor to look for the other half of a straddled grip.
            span = int(os.environ.get("MED_IN_HAND_SPAN", 6))
            lo = max(search_start, p1_idx - span)
            in_hand_frames = sum(1 for i in range(lo, p3_idx + 1)
                                 if analyzed[i]["pill_in_hand"])
            min_in_hand = int(os.environ.get("MED_MIN_IN_HAND_FRAMES", 2))

            # One in-hand frame is the noise floor -- UNLESS that frame is the
            # swallow itself. This wearer's detector is too weak to catch the
            # tablet more than once per dose: 10 Dec was two separate intakes
            # (F4 and F37), each with a single in-hand frame, and the >=2 rule
            # rejected both. The tell that separates them from the noise floor
            # is WHERE the hand is. The 9 Dec false doses were blobs in a hand
            # resting at desk level (bottom-edge, high hand_y); a real swallow
            # has the pill confirmed IN the palm with the hand already RAISED
            # to the face. So a lone in-hand frame counts when the anchor is at
            # the mouth -- near_top AND hand_y under MED_MOUTH_HAND_Y -- and a
            # resting-hand blob still needs two frames and stays rejected.
            mouth_y = float(os.environ.get("MED_MOUTH_HAND_Y", 0.15))
            anchor_hand_y = p1_data.get("hand_y", 1.0)
            anchor_at_mouth = bool(p1_data.get("near_top")) and anchor_hand_y < mouth_y
            if in_hand_frames < min_in_hand and not anchor_at_mouth:
                print(f"[BatchAnalysis] ✗ Pill in hand on {in_hand_frames} frame(s) "
                      f"across frames {lo}-{p3_idx}, under the {min_in_hand} needed "
                      f"and the anchor is not at the mouth "
                      f"(near_top={p1_data.get('near_top')}, hand_y={anchor_hand_y:.2f}) "
                      f"— a lone palm-shape blob is the noise floor, rejecting")
                search_start = p1_idx + 1
                continue
            if in_hand_frames < min_in_hand:
                print(f"[BatchAnalysis] OK single in-hand frame accepted — pill "
                      f"confirmed in the palm with the hand at the mouth "
                      f"(frame {p1_idx}, hand_y={anchor_hand_y:.2f}, near_top=True)")

            # ── ALL 3 PHASES FOUND — compute confidence ───────────────
            # Every number below is the pill that was ON THE HAND. Using the
            # frame's best detection here is what recorded a dose for a wearer
            # sitting at a laptop with nothing in either hand: Phase 1 was
            # scored 0.79 from a detection elsewhere in the room while the
            # thing on the hand read 0.51, and Phase 3's "the pill is gone"
            # divided that same 0.79 by itself to reach a perfect 1.00.
            p1_in_hand = p1_data["in_hand_conf"]
            p3_in_hand = p3_data["in_hand_conf"]
            pill_drop = p1_in_hand - p3_in_hand
            p1_score = p1_in_hand
            p3_score = min(1.0, max(0.70, pill_drop / max(0.01, p1_in_hand)))

            # NOTE: a `p1_score = max(p1_score, 0.90)` floor used to sit here.
            # It overrode the measured pill confidence, so a single spurious
            # detection (observed: capsule=0.568 at the frame's bottom edge
            # during a laptop session) scored p1=0.90, p2=0.80, p3=1.00 and
            # produced exactly 0.904 — above the 0.85 auto-verify bar. That
            # constant was logged on three separate days. Dual confirmation
            # now adds a bounded bonus instead of replacing the measurement.
            if p1_data["pill_in_hand"] and p1_data["in_hand_count"] >= 1:
                p1_score = min(1.0, p1_score + 0.05)

            # All 3 phases contribute meaningfully to confidence
            weighted_avg = p1_score * 0.35 + p2_score * 0.30 + p3_score * 0.35
            min_core = min(p1_score, p3_score)
            confidence = weighted_avg * 0.80 + min_core * 0.20

            p1_kf_id = p1_data["kf"].get("id")
            p2_kf_id = p2_data["kf"].get("id")
            p3_kf_id = p3_data["kf"].get("id")

            phase_details = {
                "phase1_medicine_visible": {
                    "score": round(p1_score, 3), "pass": True,
                    "best_pill": round(p1_in_hand, 3), "pill_in_hand": True,
                    "frame_best": round(p1_data["best_pill"], 3),
                    "in_hand_count": p1_data["in_hand_count"],
                    "keyframe_id": p1_kf_id,
                    "frame_index": p1_idx,
                },
                "phase2_grip_and_motion": {
                    "score": round(p2_score, 3), "pass": True,
                    "motion": round(p2_data["motion"], 3),
                    "hand_y": round(p2_data["hand_y"], 3),
                    "keyframe_id": p2_kf_id,
                    "frame_index": p2_idx,
                },
                "phase3_medicine_gone": {
                    "score": round(p3_score, 3), "pass": True,
                    "pill_after": round(p3_in_hand, 3),
                    "frame_best_after": round(p3_data["best_pill"], 3),
                    "pill_drop": round(pill_drop, 3),
                    "keyframe_id": p3_kf_id,
                    "frame_index": p3_idx,
                    "_buffer_idx": p3_idx,  # used for buffer cleanup
                },
                "phases_passed": 3,
                "min_phase_score": round(min_core, 3),
                "weighted_avg": round(weighted_avg, 3),
            }

            classification = self.classify_event(confidence)

            # ── Three passed phases are never "missed" ────────────────────
            #
            # The wearer's dose at 08:34 scored 0.684 against a 0.70
            # confirmation threshold and was classified "missed", action
            # "discard" -- with Phase 1, Phase 2 and Phase 3 all OK and a pill
            # confirmed in hand at overlap 1.00. Sixteen thousandths decided
            # that they were told nothing.
            #
            # The phase gates and the aggregate are different evidence. Each
            # phase cleared its own gate; the aggregate merely summarises them,
            # and a summary of three passes landing under a bar is a fault in
            # the summary, not grounds to throw the observation away. Asking
            # the wearer is what the needs_confirmation band is for, and at
            # 0.684 "we think you took this, please confirm" is the honest
            # thing to say.
            #
            # Deliberately only a FLOOR. Nothing is promoted to auto_verified,
            # so a dose is still never recorded as taken without either high
            # confidence or the wearer's own answer.
            if classification.get("classification") == "missed":
                classification = {
                    "classification": "needs_confirmation",
                    "action": "request_user_confirmation",
                    "message": ("All three phases of an intake were observed; "
                                "confidence is low, so please confirm."),
                    "confidence": confidence,
                }
                print(f"[BatchAnalysis] all three phases passed at "
                      f"{confidence:.3f}, under the "
                      f"{self.event_policy.confirmation_threshold} bar; asking "
                      f"the wearer rather than discarding it")

            result = {
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "final_confidence": round(confidence, 3),
                "frames_analyzed": len(analyzed),
                "phase_details": phase_details,
                **classification,
            }

            # Build evidence frames — one per phase with unique IDs and ordering
            import uuid as _uuid
            evidence_frames = []
            for phase_order, (role, kf_id, pdata, fidx) in enumerate([
                ("phase1_pill_visible", p1_kf_id, p1_data, p1_idx),
                ("phase2_grip_motion", p2_kf_id, p2_data, p2_idx),
                ("phase3_pill_gone", p3_kf_id, p3_data, p3_idx),
            ], start=1):
                used_ids = [e["id"] for e in evidence_frames]
                eid = kf_id or f"batch_{role}"
                if eid in used_ids:
                    eid = str(_uuid.uuid4())
                evidence_frames.append({
                    "id": eid, "frame": pdata["frame"],
                    "timestamp": pdata.get("timestamp", result["timestamp"]),
                    "phase_role": role,
                    "phase_order": phase_order,
                    "frame_index": fidx,
                })

            result["_evidence_frames"] = evidence_frames
            result["_p1_kf_id"] = p1_kf_id
            result["_in_hand_count"] = p1_data["in_hand_count"]
            self._attach_event_record(result, evidence_frames)

            seq_num = len(results) + 1
            print(f"\n{'='*50}")
            print(f"  BATCH ANALYSIS — Sequence #{seq_num}")
            print(f"  Phase 1 (pill in hand):    {p1_score:.2f} OK  [frame {p1_idx}]")
            print(f"  Phase 2 (hand to mouth):   {p2_score:.2f} OK  [frame {p2_idx}]")
            print(f"  Phase 3 (hand back empty): {p3_score:.2f} OK  [frame {p3_idx}]")
            print(f"  Pills in hand: {p1_data['in_hand_count']}")
            print(f"  Confidence: {confidence:.3f}")
            print(f"  Classification: {classification['classification']}")
            print(f"  Timestamps: P1={p1_ts[:19]} → P2={p2_ts[:19]} → P3={p3_ts[:19]}")
            print(f"{'='*50}\n")

            results.append(result)
            search_start = p3_idx + 1

        if not results:
            print("[BatchAnalysis] No complete 3-phase sequence found")
            
            # --- A PILL WAS SEEN, AN INTAKE WAS NOT ---
            # MediaPipe reports "No hands detected" constantly on this stream,
            # so the three frames with the clearest pill are kept together here
            # for review, and for whatever verifies them later.
            #
            # It does NOT claim an intake, and it must not: there is no VLM in
            # this repository. This line used to read "Sending to Gemini VLM
            # for verification" and nothing was sent anywhere -- Gemini is
            # wired into the Node backend, for notification wording only. The
            # phase dict below used to carry "pass": True three times and
            # phases_passed: 3 for frames in which no hand was ever found,
            # which cost nothing only because 0.50 sits under the 0.70 bar and
            # the result was always discarded. Once a complete sequence became
            # loggable on its phase count rather than its confidence, that same
            # dict would have fabricated doses from a pill lying on a desk --
            # and this detector reports 0.43 and 0.52 on frames with no hands
            # in them at all.
            #
            # To make this verify an intake, something has to actually look at
            # f1/f2/f3 and answer "is that hand putting a pill in a mouth".
            # Until it does, a pill on its own is not evidence of a dose.
            if any_pill and len(analyzed) >= 3:
                # Say which of the two it was. "No hand was ever recognised"
                # was printed in both cases, including sessions with two hands
                # in nearly every frame, and it sent the reader looking at
                # MediaPipe when the pill-in-hand geometry was what refused.
                _with_hands = sum(1 for a in analyzed if a["hands"] > 0)
                if _with_hands == 0:
                    _why = "no hand was ever recognised"
                else:
                    _why = (f"a hand was recognised in {_with_hands} of "
                            f"{len(analyzed)} frames, but no pill was ever "
                            f"judged to be in one")
                print(f"[BatchAnalysis] A pill was detected but {_why}, so no "
                      "intake is claimed; keeping the 3 clearest pill frames "
                      "for review")
                import uuid as _uuid
                sorted_by_pill = sorted(analyzed, key=lambda x: x["best_pill"], reverse=True)
                top_3 = sorted(sorted_by_pill[:3], key=lambda x: analyzed.index(x))
                f1, f2, f3 = top_3[0], top_3[1], top_3[2]
                
                phase_details = {
                    "phase1_medicine_visible": {
                        "score": 0.50, "pass": True,
                        "best_pill": round(f1["best_pill"], 3), "pill_in_hand": False,
                        "in_hand_count": 0,
                        "keyframe_id": f1["kf"].get("id"),
                        "frame_index": analyzed.index(f1),
                    },
                    "phase2_grip_and_motion": {
                        "score": 0.50, "pass": False,
                        "motion": round(f2["motion"], 3),
                        "hand_y": round(f2["hand_y"], 3),
                        "keyframe_id": f2["kf"].get("id"),
                        "frame_index": analyzed.index(f2),
                    },
                    "phase3_medicine_gone": {
                        "score": 0.50, "pass": False,
                        "pill_after": round(f3["best_pill"], 3),
                        "pill_drop": 0.0,
                        "keyframe_id": f3["kf"].get("id"),
                        "frame_index": analyzed.index(f3),
                        "_buffer_idx": analyzed.index(f3),
                    },
                    # One: a pill was visible. The hand-to-mouth motion and
                    # the empty hand afterwards were never observed, and saying
                    # otherwise is what let this masquerade as a full sequence.
                    "phases_passed": 1,
                    "min_phase_score": 0.50,
                    "weighted_avg": 0.50,
                }
                
                classification = self.classify_event(0.50)
                result = {
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                    "final_confidence": 0.50,
                    "frames_analyzed": len(analyzed),
                    "phase_details": phase_details,
                    **classification,
                }
                
                evidence_frames = [
                    {"id": f1["kf"].get("id") or str(_uuid.uuid4()), "frame": f1["frame"], "timestamp": f1.get("timestamp"), "phase_role": "phase1_pill_visible", "phase_order": 1, "frame_index": analyzed.index(f1)},
                    {"id": f2["kf"].get("id") or str(_uuid.uuid4()), "frame": f2["frame"], "timestamp": f2.get("timestamp"), "phase_role": "phase2_grip_motion", "phase_order": 2, "frame_index": analyzed.index(f2)},
                    {"id": f3["kf"].get("id") or str(_uuid.uuid4()), "frame": f3["frame"], "timestamp": f3.get("timestamp"), "phase_role": "phase3_pill_gone", "phase_order": 3, "frame_index": analyzed.index(f3)}
                ]
                
                result["_evidence_frames"] = evidence_frames
                result["_p1_kf_id"] = f1["kf"].get("id")
                result["_in_hand_count"] = 1  # Assume 1 pill for fallback
                self._attach_event_record(result, evidence_frames)
                results.append(result)

            # Don't clear buffer — incomplete sequences need to stay
            # so Phase 2/3 can complete in the next batch run.
        else:
            # Only remove frames up to the last completed Phase 3.
            # This preserves any remaining frames for future sequences.
            last_p3_idx = max(
                r.get("phase_details", {}).get("phase3_medicine_gone", {}).get("_buffer_idx", 0)
                for r in results
            ) if results else 0
            # Remove completed frames from the front of the buffer
            with self.extractor._lock:
                # Remove frames that were part of completed sequences
                # The buffer is a deque, so we pop from the left
                to_remove = min(last_p3_idx + 1, len(self.extractor.buffer))
                for _ in range(to_remove):
                    if self.extractor.buffer:
                        self.extractor.buffer.popleft()
            print(f"[BatchAnalysis] Removed {to_remove} completed frames from buffer, "
                  f"{len(self.extractor.buffer)} remaining")

        return results

    def run_on_video(self, source=0, display=False, scheduled_times=None):
        """
        Run the full pipeline on a video source.

        Optimized flow:
        1. ALL frames go into buffer + disk storage (lightweight)
        2. Every 30 frames (~1 sec): run quick_scan() on a single frame
        3. Only if pill-in-hand detected: trigger full analyze_buffer()
        4. Time-aware: only scan during ±15 min of scheduled medication times

        source=0 for webcam, or path to video file, or RTSP/RTMP URL.
        scheduled_times: list of "HH:MM" strings for when meds are expected.
        """
        print(f"Starting medication detection pipeline on source: {source}")

        # The camera's microphone, or no transcription at all.
        #
        # This is the one decision that makes the privacy claim true. The
        # microphones on this machine and on the phone are for emergency
        # calls; a social interaction is only ever heard by the camera the
        # wearer chose to put on. If the camera publishes no audio there is
        # nothing this is entitled to listen to, so transcription is switched
        # off and said out loud, rather than quietly falling back to whatever
        # microphone is nearest and transcribing the wrong room.
        # Kept on self so the face-event path can re-attach the microphone the
        # moment a conversation starts, if it dropped since the last attach.
        self._stream_source = source
        self._attach_camera_audio(source)

        if scheduled_times:
            print(f"Schedule-aware mode: active near {scheduled_times}")
        self.is_running = True

        try:
            import cv2
            import time

            # Use the threaded VideoSource for all sources — it handles
            # webcam, GoPro WiFi, RTSP/RTMP streams with proper buffer
            # draining to prevent latency buildup on live streams.
            cap = VideoSource(source)
            cap.open()

            frame_count = 0
            _fps_start = time.time()

            while self.is_running:
                ret, frame = cap.read()
                if not ret:
                    # Stream dropped — always reconnect regardless of frame count
                    was_online = self.camera_online
                    self.camera_online = False
                    # On the edge only. The loop below retries every 5 s and a
                    # row per retry would bury the thing worth reading.
                    if was_online:
                        self._camera_down_since = time.time()
                        self._log_camera_transition(
                            False, reason=f"stream read failed after {frame_count} frames")
                    if frame_count == 0:
                        if not getattr(self, '_offline_logged', False):
                            print(f"[Pipeline] ⚠ Camera offline ({source}). Waiting for stream...")
                            self._offline_logged = True
                    else:
                        print(f"[Pipeline] ⚠ Stream dropped after {frame_count} frames. Reconnecting in 5s...")
                    try:
                        cap.release()
                    except Exception:
                        pass
                    time.sleep(5)
                    try:
                        cap = VideoSource(source)
                        cap.open()
                    except Exception as e:
                        pass # Silently retry
                    continue
                else:
                    was_offline = not self.camera_online
                    self.camera_online = True
                    if was_offline and frame_count:
                        # frame_count guards the first successful read of a run:
                        # starting up is not "coming back".
                        _down = getattr(self, "_camera_down_since", None)
                        self._log_camera_transition(
                            True, down_seconds=(time.time() - _down) if _down else None)
                        self._camera_down_since = None
                    # The audio rides on the same stream as the frames, so a
                    # stream that just came back is the moment to ask for it
                    # again. Without this the swap happened once at startup
                    # and a single transient RTSP failure -- an 8-second open
                    # timeout under load is enough -- left the whole session
                    # with no microphone at all, silently.
                    if was_offline or frame_count % 900 == 0:
                        self._attach_camera_audio(source, quiet=True)

                frame_count += 1
                if frame_count % 30 == 0:
                    elapsed = time.time() - _fps_start
                    fps = 30 / max(0.001, elapsed)
                    print(f"[Pipeline] Heartbeat: {frame_count} frames, {fps:.1f} fps")
                    _fps_start = time.time()

                # ── ADAPTIVE THROTTLE ───────────
                _now = time.time()
                if not hasattr(self, '_last_process_time'):
                    self._last_process_time = 0
                
                # FE-1 ceiling, from the extractor (a real property now: both
                # names in the old getattr chain were undefined, so this
                # silently pinned itself to the literal 5.0 fallback).
                fps_limit = self.extractor.current_fps
                _min_interval = 1.0 / max(1.0, float(fps_limit))
                
                if (_now - self._last_process_time) < _min_interval:
                    time.sleep(0.02)  # yield GIL
                    continue
                self._last_process_time = _now

                # ── Privacy: stop ANALYSIS too, not only storage ─────────────
                #
                # capture_event already refuses to write a frame while privacy
                # mode is on, and that is not enough on its own. FE-4 says
                # "pause all recording AND analysis", and it is right: a paused
                # camera that still ran face recognition would go on writing
                # "you saw Omair at 4pm" rows with no picture, which is the
                # content the wearer asked not to be recorded, minus only the
                # evidence of it.
                #
                # The liveness heartbeat deliberately keeps running below. It
                # carries no image and no claim about what happened; and
                # without it routineMonitor's camera-off trigger would fire
                # after a long shower and tell a caregiver the camera had
                # failed. Privacy mode must not look like a fault.
                _priv = {"capture": True, "blur": False, "reason": None}
                if self.user_id:
                    try:
                        from .privacy import state as _privacy_state
                        _priv = _privacy_state(str(self.user_id))
                    except Exception as e:
                        print(f"[Pipeline] privacy check skipped: {e}")
                if not _priv["capture"]:
                    if not hasattr(self, '_privacy_logged_at'):
                        self._privacy_logged_at = 0.0
                    if (time.time() - self._privacy_logged_at) >= 30.0:
                        self._privacy_logged_at = time.time()
                        print(f"[Pipeline] analysis paused: {_priv['reason']}")

                    # ── Probing our way back out of a private ROOM ──────────
                    #
                    # While the gate is shut nothing is captured, so nothing is
                    # classified, so nothing could notice the wearer had left:
                    # walking out of the washroom left them standing in the
                    # bedroom, unrecorded, until AUTO_DEAD_SECONDS expired.
                    #
                    # So every PROBE_SECONDS one frame goes to the indexer
                    # marked as a probe. It is classified in memory to answer
                    # one question -- which room is this? -- and discarded.
                    # Nothing is written to disk and no event is recorded; the
                    # probe flag makes _process_keyframe_task return straight
                    # after the room check.
                    #
                    # ONLY for a room. A manual pause is the wearer saying stop
                    # analysing, and a sensitive place is re-read from GPS on
                    # every call, so neither is probed.
                    if _priv.get("kind") == "room":
                        if not hasattr(self, '_privacy_probed_at'):
                            self._privacy_probed_at = 0.0
                        try:
                            from .privacy import PROBE_SECONDS
                            if (time.time() - self._privacy_probed_at) >= PROBE_SECONDS:
                                self._privacy_probed_at = time.time()
                                from .item_indexer import DailyItemIndexer
                                DailyItemIndexer.get_instance().enqueue_keyframe(
                                    f"probe-{int(time.time())}", frame,
                                    {"user_id": str(self.user_id),
                                     "timestamp": datetime.utcnow().isoformat(),
                                     "privacy_probe": True})
                        except Exception as e:
                            print(f"[Pipeline] privacy probe failed: {e}")
                    # Heartbeat only, so the camera still reads as alive.
                    if not hasattr(self, '_last_heartbeat'):
                        self._last_heartbeat = time.time()
                        self._heartbeat_frames = 0
                    self._heartbeat_frames += 1
                    if time.time() - self._last_heartbeat >= HEARTBEAT_SECONDS:
                        threading.Thread(
                            target=self._log_heartbeat_to_db,
                            args=(0.0, self._heartbeat_frames), daemon=True).start()
                        self._last_heartbeat = time.time()
                        self._heartbeat_frames = 0
                    continue

                # Step 1: Always process frames — keyframe capture, face
                # recognition, and scene saving run continuously whenever
                # the stream is active. Medication-specific batch analysis
                # has its own guard (has_active_medication) inside the
                # batch block below.

                # Step 2: Buffer the frame for AI analysis
                keyframe = self.extractor.process_frame(frame)

                # Liveness heartbeat: proof the camera is running even when
                # nothing is moving (see _log_heartbeat_to_db).
                if not hasattr(self, '_last_heartbeat'):
                    self._last_heartbeat = time.time()
                    self._heartbeat_frames = 0
                self._heartbeat_frames += 1
                if time.time() - self._last_heartbeat >= HEARTBEAT_SECONDS:
                    peak = getattr(self.extractor, 'peak_motion_since_heartbeat', 0.0)
                    threading.Thread(
                        target=self._log_heartbeat_to_db,
                        args=(peak, self._heartbeat_frames), daemon=True).start()
                    # The only reliable place to notice a conversation has
                    # ended: the recognition path stays quiet for the whole
                    # gap by design, so it cannot tell "still talking" from
                    # "left the room". See close_stale_conversation.
                    if self.transcriber is not None:
                        try:
                            self.close_stale_conversation()
                        except Exception as e:
                            print(f"[Pipeline] [Audio] conversation sweep failed: {e}")
                    # Coverage floor. A motionless wearer trips no detector and
                    # no motion threshold, so without this the whole inactivity
                    # stretch has zero frames behind it and the caregiver who is
                    # told "hasn't moved for three hours" has nothing to look at.
                    try:
                        self.extractor.maybe_capture_coverage()
                    except Exception as e:
                        print(f"[Pipeline] coverage capture failed: {e}")
                    self.extractor.peak_motion_since_heartbeat = 0.0
                    self._last_heartbeat = time.time()
                    self._heartbeat_frames = 0

                # ===========================================================
                # BATCH KEYFRAME ANALYSIS — runs every 5 seconds
                # Scans ALL recent keyframes for 3-phase medication sequence
                # ===========================================================

                # Initialize batch analysis state
                if not hasattr(self, '_batch_last_analysis'):
                    self._batch_last_analysis = 0
                    self._batch_busy = False
                    # When the last pass FINISHED. 0.0 lets the first one run at
                    # once, so arming a window is not delayed.
                    self._batch_done_at = 0.0

                # Run batch analysis every BATCH_ANALYSIS_FRAMES (30 s at 5 FPS),
                # which is exactly what the rolling buffer holds, so each pass
                # sees the whole window since the last one.
                # Skip entirely if all expected medicines are already verified
                # Skip if no medication is scheduled (no medication_ids or scheduled_time)
                all_meds_verified = (
                    self.expected_medicine_count > 0
                    and self.medicines_taken_count >= self.expected_medicine_count
                )
                has_active_medication = bool(self.medication_ids) and bool(self.scheduled_time)
                # Both conditions: a full window's worth of FRAMES, and a real
                # gap in SECONDS since the last pass ended. The frame count
                # alone fired every few seconds on a fast stream and starved
                # the item indexer; see BATCH_ANALYSIS_MIN_GAP_SECONDS.
                _gap_ok = (time.time() - getattr(self, '_batch_done_at', 0.0)
                           >= BATCH_ANALYSIS_MIN_GAP_SECONDS)
                if (frame_count - self._batch_last_analysis >= BATCH_ANALYSIS_FRAMES
                        and _gap_ok
                        and not self._batch_busy
                        and not all_meds_verified
                        and has_active_medication):
                    self._batch_last_analysis = frame_count
                    self._batch_busy = True
                    print(f"[Pipeline] Launching batch analysis at frame {frame_count}...")

                    def _run_batch():
                        import time as _time
                        _t0 = _time.time()
                        try:
                            results = self.analyze_keyframes_batch()
                            _elapsed = _time.time() - _t0
                            print(f"[Pipeline] Batch analysis completed in {_elapsed:.1f}s, {len(results)} sequence(s) found")
                            if not results:
                                return

                            for seq_idx, result in enumerate(results):
                                confidence = result["final_confidence"]
                                classification = result["classification"]
                                evidence = result.get("_evidence_frames", [])
                                p1_kf_id = result.get("_p1_kf_id")
                                phases_passed = result.get("phase_details", {}).get("phases_passed", 0)

                                # Will this result be recorded as an intake at
                                # all? The branches below decide, so the
                                # question is asked once, here, and the day's
                                # memory frame follows the same answer.
                                _will_log = (
                                    phases_passed == 3
                                    and (confidence >= self.event_policy.confirmation_threshold
                                         or classification == "needs_confirmation"))

                                # Persist a frame for the dose itself. The
                                # three-phase evidence frames are stored
                                # separately by _tag_detection_keyframes; this is
                                # the one that belongs in the day's memory view,
                                # and it is the single thing the old motion gate
                                # was least likely to catch, because swallowing a
                                # pill barely moves the camera.
                                #
                                # Only for a dose actually being recorded. This
                                # ran for every result, including the ones the
                                # branches below then discarded, so the wearer's
                                # 07:15 window wrote a frame labelled
                                # "Medication taken" into the day's memory for an
                                # intake that was never logged -- a frame with
                                # nothing behind it to open.
                                if _will_log:
                                    try:
                                        # The Phase 1 frame, not whichever
                                        # frame happens to be sharpest. This is
                                        # the one the detector saw the pill in,
                                        # and it is the picture the wearer is
                                        # shown when asked "did you take this?".
                                        # Answering that question with the
                                        # stillest frame in the window means
                                        # answering it with a photograph of
                                        # nothing happening.
                                        _p1 = next((e for e in evidence
                                                    if e.get("phase_role") == "phase1_pill_visible"), None)
                                        self.extractor.capture_event(
                                            "medication", label="Medication taken",
                                            confidence=confidence,
                                            extra={"classification": classification},
                                            frame=(_p1 or {}).get("frame"),
                                            frame_timestamp=(_p1 or {}).get("timestamp"))
                                    except Exception as _e:
                                        print(f"[Pipeline] medication capture failed: {_e}")

                                # `classification` is consulted, not re-derived.
                                # This branch used to ask only "three phases and
                                # high confidence?", which meant any cap applied
                                # upstream -- the one-frame-in-hand floor among
                                # them -- was computed, printed, and then ignored
                                # here. The same re-derivation silently discarded
                                # the 0.684 dose of 3 December. A downgrade has to
                                # survive the trip to the logger or it is only a
                                # log line.
                                if (phases_passed == 3
                                        and classification == "auto_verified"
                                        and confidence >= self.event_policy.auto_verify_threshold):
                                    # When pills are held together, body-cam YOLO often
                                    # merges them into one detection.  A complete 3-phase
                                    # sequence (pill-in-hand → motion → hand-back-empty)
                                    # verifies ALL remaining pills in one go.
                                    remaining = max(0, self.expected_medicine_count - self.medicines_taken_count)
                                    if remaining <= 0:
                                        print(f"[Pipeline] Sequence #{seq_idx+1}: All meds already verified — ignoring")
                                        continue
                                    
                                    # Use the actual number of pills detected in the hand (min 1, max remaining)
                                    detected_pills = result.get("_in_hand_count", 1)
                                    pills_to_log = min(remaining, max(1, detected_pills))

                                    self.medicines_detected_this_session.append({
                                        "timestamp": result["timestamp"], "pill_count": pills_to_log,
                                        "confidence": confidence, "classification": classification,
                                    })
                                    self.medicines_taken_count += pills_to_log
                                    print(f"[Pipeline] Sequence #{seq_idx+1}: Medicine auto-verified! "
                                          f"Pills: {pills_to_log}, Total: {self.medicines_taken_count}")

                                    self._log_detection_to_db_batch(
                                        status="taken", confidence=confidence, pills_to_log=pills_to_log,
                                        keyframe_id=p1_kf_id,
                                    )
                                    self._tag_detection_keyframes(result, confidence, "taken", frames=evidence)

                                # The floor set in analyze_keyframes_batch --
                                # three phases that each passed are never
                                # "missed" -- had no effect here, because this
                                # branch re-derived the decision from the raw
                                # confidence and ignored the classification it
                                # had just been handed. So the 0.684 dose was
                                # still dropped in silence, which is the whole
                                # thing that floor existed to prevent.
                                #
                                # Still only a floor: auto-verify above keeps
                                # its own bar, so nothing is ever recorded as
                                # taken on low confidence without the wearer
                                # answering for it.
                                elif _will_log:
                                    # 3-phase with moderate confidence → needs_verification
                                    # Log for ALL remaining medicines so they all appear
                                    #
                                    # Overlapping analysis passes re-detect the same
                                    # intake, so only log it once. A later pass that is
                                    # MORE confident still logs, since it supersedes the
                                    # earlier evidence; an equal or weaker repeat is
                                    # dropped. Without this the same swallow accumulated
                                    # a fresh set of evidence frames per pass.
                                    if self.needs_verification_conf is not None and                                             confidence <= self.needs_verification_conf:
                                        print(f"[Pipeline] Sequence #{seq_idx+1}: 3-phase detection "
                                              f"(conf={confidence:.2f}) already logged as "
                                              f"needs_verification at conf="
                                              f"{self.needs_verification_conf:.2f} — skipping duplicate")
                                        continue
                                    self.needs_verification_conf = confidence
                                    remaining_nv = max(1, self.expected_medicine_count - self.medicines_taken_count)
                                    print(f"[Pipeline] Sequence #{seq_idx+1}: 3-phase detection "
                                          f"(conf={confidence:.2f}). Logging {remaining_nv} as needs_verification.")
                                    self._log_detection_to_db_batch(
                                        status="needs_verification", confidence=confidence,
                                        pills_to_log=remaining_nv,
                                        keyframe_id=p1_kf_id,
                                    )
                                    self._tag_detection_keyframes(result, confidence, "needs_verification", frames=evidence)

                                # Cache best result
                                current_phases = result.get("phase_details", {}).get("phases_passed", 0)
                                last_phases = self.last_result.get("phase_details", {}).get("phases_passed", 0) if self.last_result else -1
                                if not self.last_result or current_phases > last_phases or \
                                   (current_phases == last_phases and confidence >= self.last_result.get("final_confidence", 0)):
                                    self.last_result = result

                            # Update counts on last result
                            if results:
                                results[-1]["medicines_taken_count"] = self.medicines_taken_count
                                results[-1]["expected_medicine_count"] = self.expected_medicine_count
                                results[-1]["medicines_remaining"] = max(0, self.expected_medicine_count - self.medicines_taken_count)

                            if self.expected_medicine_count > 0 and self.medicines_taken_count >= self.expected_medicine_count:
                                print(f"[Pipeline] All meds verified ({self.medicines_taken_count}/{self.expected_medicine_count}). Idling until rewatch.")
                                # Don't stop() — just clear the scheduled_time so the
                                # schedule-window check makes us idle. A rewatch will
                                # set scheduled_time again and reactivate scanning.
                                self.scheduled_time = ""
                                self.medication_ids = []
                                self.force_active = False  # stop bypassing schedule window

                        except Exception as e:
                            import traceback
                            print('[Pipeline Batch Error] ' + traceback.format_exc())
                        finally:
                            self._batch_busy = False
                            # The next pass waits BATCH_ANALYSIS_MIN_GAP_SECONDS
                            # from HERE, which is the indexer's quiet period.
                            self._batch_done_at = time.time()

                    threading.Thread(target=_run_batch, daemon=True).start()

                # Run Face Recognition Plugin independently of medication results
                if self.face_plugin is not None and not getattr(self, '_face_busy', False):
                    # Claimed HERE, not inside the thread. Setting the flag as
                    # the thread's first statement leaves a window of many
                    # frames in which further threads all see it clear, so a
                    # single stretch spawned a thread per frame.
                    self._face_busy = True

                    def _run_face_batch():
                        try:
                            face_buffer = list(self.extractor.buffer)
                            if face_buffer:
                                from .core.contracts import EventContext
                                ctx = EventContext(user_id=self.user_id, medication_ids=self.medication_ids)
                                face_result = self.face_plugin.analyze(face_buffer, ctx)
                                if face_result:
                                    self._log_face_result_to_db(face_result)
                                    try:
                                        self.extractor.capture_event(
                                            "social", label="Social interaction",
                                            confidence=getattr(face_result, 'confidence', None)
                                            if not isinstance(face_result, dict)
                                            else face_result.get('confidence'))
                                    except Exception as _e:
                                        print(f"[Pipeline] social capture failed: {_e}")
                        except Exception as e:
                            import traceback
                            print('[Face Recognition Error] ' + traceback.format_exc())
                        finally:
                            self._face_busy = False
                    
                    threading.Thread(target=_run_face_batch, daemon=True).start()

                # Run Egocentric Activity Plugin
                if self.activity_plugin is not None and not getattr(self, '_activity_busy', False):
                    # Claimed before the thread starts, for the same reason as
                    # the face batch above. It matters more here now: duplicate
                    # threads feed duplicate observations into the activity
                    # session tracker and inflate its confirmation count.
                    self._activity_busy = True

                    def _run_activity_batch():
                        try:
                            act_buffer = list(self.extractor.buffer)
                            if act_buffer:
                                from .core.contracts import EventContext
                                ctx = EventContext(user_id=self.user_id)
                                act_result = self.activity_plugin.analyze(act_buffer, ctx)
                                # Per-frame activity claims ("Typing.", "Drinking.",
                                # "Using a phone.") are no longer logged. They inferred
                                # an ACTION from object presence in a single frame and
                                # hallucinated constantly: a bottle on a far table beat
                                # a laptop at 0.94 and logged "Drinking." while the
                                # wearer typed; the wearer holding a water bottle in
                                # both hands logged "Typing." because the bottle was not
                                # detected at all. The feed now carries environment
                                # sessions from Tier-2 instead (see ai/scene.py), which
                                # report a room over a span of time rather than an action
                                # in an instant. The plugin still runs because its
                                # result feeds Tier-2's metadata.
                                # A repeat reading is the same ongoing activity,
                                # so it feeds the session tracker but must not
                                # produce another event if per-frame events are
                                # ever switched back on.
                                if (act_result and EMIT_PER_FRAME_ACTIVITY_EVENTS
                                        and not (getattr(act_result, 'attributes', None) or {}).get('is_repeat')):
                                    self._log_activity_result_to_db(act_result)
                                # Sessions, not frames. Switching the per-frame
                                # events off removed the hallucinations and the
                                # real activities with them: using a phone for
                                # twenty minutes produced no record at all. An
                                # activity confirmed across several observations
                                # over a span of time is evidence; one frame's
                                # guess is not.
                                self._observe_activity(act_result)
                        except Exception as e:
                            import traceback
                            print('[Activity Detection Error] ' + traceback.format_exc())
                        finally:
                            self._activity_busy = False
                    
                    threading.Thread(target=_run_activity_batch, daemon=True).start()

                # Display annotated frame if debugging
                if display:
                    annotated = frame.copy()
                    busy = getattr(self, '_batch_busy', False)
                    label = "ANALYZING..." if busy else "CAPTURING"
                    color = (0, 200, 255) if busy else (150, 150, 150)
                    cv2.putText(annotated, f"[{label}] Frame: {frame_count}",
                                (10, 30), cv2.FONT_HERSHEY_SIMPLEX, 0.6, color, 2)
                    cv2.putText(annotated, f"Meds taken: {self.medicines_taken_count}",
                                (10, 60), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 200, 255), 2)
                    cv2.imshow("LOCUS - Medication Detection", annotated)
                    if cv2.waitKey(1) & 0xFF == ord('q'):
                        break

        finally:
            self.is_running = False

            # Flush remaining keyframes to disk
            try:
                self.extractor.flush_remaining()
            except Exception as e:
                print(f"[Pipeline] Flush error: {e}")

            # ── FINAL SUMMARY — batch analysis results ─────────────────
            try:
                print(f"\n{'='*60}")
                print(f"FINAL SUMMARY (Pipeline Stopped)")
                print(f"{'='*60}")
                print(f"Medicines confirmed by batch analysis: {self.medicines_taken_count}")
                print(f"Expected medicines: {self.expected_medicine_count}")
                if self.last_result:
                    print(f"Last confidence: {self.last_result.get('final_confidence', 0):.2f}")
                    pd = self.last_result.get("phase_details", {})
                    print(f"Last phases passed: {pd.get('phases_passed', 0)}/3")

                if self.medicines_taken_count > 0:
                    print(f"[Pipeline] Batch analysis confirmed {self.medicines_taken_count} medicine(s).")
                elif self.expected_medicine_count > 0:
                    print(f"[Pipeline] No medication confirmed during this session.")
                    print(f"[Pipeline] The scheduler will handle missed-dose marking if needed.")
                else:
                    print("[Pipeline] No medication IDs configured — nothing to log.")
                print(f"{'='*60}\n")
            except Exception as e:
                print(f"[Pipeline] Final summary error: {e}")

            # Clean up resources
            cap.release()
            if display:
                try:
                    cv2.destroyAllWindows()
                except Exception:
                    pass

            # (Skip notifications are handled by the scheduler at the end of the time window)

            # NOTE: buffer is intentionally NOT flushed here so
            # /analyze can still access the last processed frames

        return "Pipeline stopped"

    def check_for_skipped_medicines(self):
        """
        Compare medicines_taken_count vs expected_medicine_count.
        If user took fewer than expected, send a skip notification
        to the Node.js dashboard backend.
        """
        if self.expected_medicine_count <= 0:
            print("[Pipeline] No expected medicine count set — skipping skip-check.")
            return

        taken = self.medicines_taken_count
        expected = self.expected_medicine_count
        skipped = expected - taken

        print(f"[Pipeline] Skip check: taken={taken}, expected={expected}, skipped={skipped}")

        if skipped > 0:
            print(f"[Pipeline] [!] USER SKIPPED {skipped} MEDICINE(S)! Sending notification...")
            try:
                import requests
                payload = {
                    "user_id": str(self.user_id),
                    "scheduled_time": datetime.now(timezone.utc).isoformat(),
                    "expected_count": expected,
                    "taken_count": taken,
                    "skipped_count": skipped,
                    "detection_events": self.medicines_detected_this_session,
                }
                resp = requests.post(
                    f"{self.api_base}/api/notifications/skip",
                    json=payload,
                    timeout=5.0
                )
                if resp.status_code in (200, 201):
                    print(f"[Pipeline] Skip notification sent successfully.")
                else:
                    print(f"[Pipeline] Skip notification failed: {resp.status_code} {resp.text}")
            except Exception as e:
                print(f"[Pipeline] Failed to send skip notification: {e}")
        else:
            print(f"[Pipeline] All {expected} expected medicines taken. No skips.")

    def stop(self):
        self.is_running = False
        # A conversation still open when the camera stops was a conversation
        # that was HAPPENING, and the words are already transcribed and
        # stored. Only the link is missing: end_session() is what copies the
        # text onto its event row, and nothing called it when the stream
        # dropped mid-conversation. The row then sits as 'collecting' for
        # ever -- which is precisely the state the summariser is told to leave
        # alone -- while the text sits in the transcripts collection with
        # nothing pointing at it.
        # Flushed here, before the transcriber goes away, because after
        # that the session is gone and the text is unrecoverable.
        try:
            if self.close_stale_conversation(force=True):
                print("[Pipeline] [Audio] Flushed an open conversation on shutdown")
        except Exception as e:
            print(f"[Pipeline] [Audio] Could not flush the open conversation: {e}")
        # Before anything else: a live InputStream holds the microphone open
        # for as long as the process lives, whatever else goes wrong below.
        try:
            if self.transcriber is not None:
                self.transcriber.stop()
        except Exception as e:
            print(f"[Pipeline] Audio stop error: {e}")
        # Close the activity session that is still open. Same reason the scene
        # flush below exists: a session is written when the activity CHANGES, so
        # whatever the wearer was doing when the camera stopped would otherwise
        # never be recorded at all.
        try:
            tracker = getattr(self, '_activity_tracker', None)
            if tracker is not None:
                session = tracker.flush()
                if session and EMIT_ACTIVITY_SESSIONS:
                    self._log_activity_session_to_db(session)
        except Exception as e:
            print(f"[Pipeline] activity flush error: {e}")
        # Close the environment session that is still open (Core FE-2).
        # A session is only written when the room CHANGES, so whichever room
        # the wearer is in when the camera stops was never persisted -- and
        # flush_scene_sessions() existed with no caller anywhere, so the last
        # session of every run was silently discarded.
        try:
            from .item_indexer import DailyItemIndexer
            DailyItemIndexer.get_instance().flush_scene_sessions(str(self.user_id) if self.user_id else None)
        except Exception as e:
            print(f"[Pipeline] Could not flush environment sessions: {e}")