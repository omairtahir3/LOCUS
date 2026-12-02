"""One sighting, one frame.

A belonging resting in one spot kept several frames of that spot. The old rule
compared BOUNDING BOXES to decide whether it had moved, and this camera is worn
on the head: turning to look at something moves every box in frame. Measured on
the 3 December 2026 run, one phone on one surface produced six stored sightings
in ninety seconds --

    03:18:45 (737,280)-(828,366)    03:19:42 (673,539)-(759,624)
    03:18:53 (413,545)-(490,613)    03:20:12 (469,540)-(553,607)
    03:19:39 (441,468)-(525,537)    03:20:14 (444,429)-(521,505)

-- each with a full-resolution frame, every one of which was byte-for-byte the
scene_change frame of the same second. The phone did not move five times.

A sighting now ends for two reasons only: the item was picked up and put down
again, or the wearer is in a different room session. This file checks the
second of those, and the database-backed half of it that survives the worker
being replaced mid-sighting. The hand rule is in moved_item_rule_test.py.
"""
import os
import sys
import inspect
from datetime import datetime, timezone, timedelta

DP = r'C:\Users\dell\Desktop\LOCUS\ai_backend\detection_pipeline'
os.chdir(DP)
sys.path.insert(0, DP)
sys.path.insert(0, r'C:\Users\dell\Desktop\LOCUS\ai_backend')
import ai.item_indexer as II                                   # noqa: E402
from ai.item_indexer import DailyItemIndexer                   # noqa: E402
from keyframe_backend.keyframe import KEYFRAME_TTL_HOURS       # noqa: E402

PASS = FAIL = 0


def check(l, c, d=""):
    global PASS, FAIL
    print(f"  {'PASS' if c else '*** FAIL ***'}  {l}" + (f" -> {d}" if d else ""))
    if c:
        PASS += 1
    else:
        FAIL += 1


# No __init__: constructing one loads a YOLO model and starts a worker thread.
idx = DailyItemIndexer.__new__(DailyItemIndexer)
UID = "6a6e439595ff22c2e2f91416"
SCENE = "7b1f0c8e4a2d4f1b9c3e5a6d7f8b9c0d"


def det(scene=SCENE, iid="phone"):
    return {"enrolled_item_id": iid, "scene": scene,
            "matched_item": "Phone", "name": "Phone"}


def plant(scene, age_hours=0.0):
    """One stored sighting of the phone, in `scene`, that old."""
    row = {"_id": "x", "timestamp": datetime.now(timezone.utc) - timedelta(hours=age_hours),
           "details": {"items": [{"enrolled_item_id": "phone", "scene": scene}]}}

    class _Col:
        @staticmethod
        def find_one(q, *a, **k):
            # Honour what the query actually filters on, so this tests the
            # query rather than merely the call. A stub that ignored
            # enrolled_item_id would pass this file while the real code
            # suppressed every belonging on the strength of any other one.
            el = q["details.items"]["$elemMatch"]
            stored = row["details"]["items"][0]
            if el.get("scene") != stored["scene"]:
                return None
            if str(el.get("enrolled_item_id")) != str(stored["enrolled_item_id"]):
                return None
            if row["timestamp"] < q["timestamp"]["$gte"]:
                return None
            return {"_id": "x"}

    class _DB:
        eventlogs = _Col()

        def __getitem__(self, _):
            return self

    II.get_client = lambda: _DB()
    II.get_db_name = lambda: "locusDB"


print("1. the same belonging in the same sighting is one memory")
plant(SCENE)
check("a second sighting in the same scene is suppressed",
      idx._already_have_this_scene(UID, det()) is True,
      "however many frames see it, and however long it sits there")

plant(SCENE)
check("the same belonging in a DIFFERENT scene is not",
      idx._already_have_this_scene(UID, det(scene="a-different-session")) is False,
      "a new room session is a new sighting")

plant(SCENE)
check("a different belonging in the same scene is not",
      idx._already_have_this_scene(UID, det(iid="keys")) is False,
      "the question is per belonging")


print()
print("2. there is no fifteen-minute window any more")
plant(SCENE, age_hours=0.5)
check("half an hour later, still the same sighting",
      idx._already_have_this_scene(UID, det()) is True,
      "the old rule admitted this purely because 15 minutes had passed")
plant(SCENE, age_hours=4)
check("four hours later, still the same sighting",
      idx._already_have_this_scene(UID, det()) is True,
      "a thing that has not moved is not news, whatever the clock says")

# The only bound is the frame's own lifetime: the claim is "there is already a
# stored frame of this", and once retention has taken it there is not.
plant(SCENE, age_hours=KEYFRAME_TTL_HOURS + 1)
check("past the frame's own retention, it is recorded again",
      idx._already_have_this_scene(UID, det()) is False,
      f"the stored frame is gone after {KEYFRAME_TTL_HOURS}h, so there is "
      f"nothing left to keep instead")


print()
print("3. which visit a sighting belongs to")


class _Tracker:
    def __init__(self, sid):
        self._session_id = sid


idx._scene_trackers = {UID: _Tracker("session-abc")}
check("an open room session names the sighting",
      idx._scene_key(UID) == "session-abc",
      "the session id, not the room NAME: two visits to one kitchen are two "
      "sightings of whatever was left there")

idx._scene_trackers = {UID: _Tracker(None)}
check("a closed session falls back to 'nowhere'",
      idx._scene_key(UID) == "nowhere")
idx._scene_trackers = {}
check("so does no tracker at all",
      idx._scene_key(UID) == "nowhere",
      "most frames on this wearer's camera recognise no room; an unrecognised "
      "stretch is ONE sighting, which is the conservative answer")


print()
print("4. it never blocks on missing or broken data")
plant(SCENE)
check("no enrolled id -> not suppressed",
      idx._already_have_this_scene(UID, {"scene": SCENE}) is False)
check("no scene -> not suppressed",
      idx._already_have_this_scene(UID, {"enrolled_item_id": "phone"}) is False)
II.get_client = lambda: (_ for _ in ()).throw(RuntimeError("db down"))
check("database unreachable -> not suppressed, the frame is kept",
      idx._already_have_this_scene(UID, det()) is False)
print("     a duplicate picture is a smaller harm than losing where something was left")


print()
print("5. it is wired into the storage decision")
src = inspect.getsource(DailyItemIndexer._process_keyframe_task)
check("placed detections are filtered through it",
      "_already_have_this_scene" in src)
check("a carry skips it",
      "d.get(\"new_place\") or not self._already_have_this_scene" in src,
      "otherwise the earlier sighting in this room would suppress the very "
      "move that makes it news")
check("and the frame decision comes after",
      src.index("_already_have_this_scene") < src.index("item_keyframe_id"),
      "nothing is written for a sighting that was filtered out")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
