"""The five faults of 3 December 2026, each pinned by an assertion.

A wearer took a Panadol at 01:26. The camera saw it, the detector scored it
0.808, and the dose was recorded as rejected. Four other things went wrong in
the same eleven minutes. None of them left a usable trace, which is why this
file exists: every fix below is cheap to undo by accident and expensive to
notice.

  1. Nothing was written down. `uvicorn_out.log` was zero bytes and four
     months stale, so four faults had to be reconstructed from MongoDB and
     from JPEGs on disk -- while every one of them had printed the line that
     would have settled it. -> run_log.install()

  2. The dose's memory frame was chosen by sharpness, independently of which
     frame the pill was seen in. It picked motion_score 0.0: the stillest
     frame in the window, hands at rest, nothing happening. That is the
     picture the wearer was shown when asked to confirm, and they said no.
     -> capture_event(frame=...)

  3. The bedroom was recognised twice and the session was then dropped for
     being 9 seconds long against a 10-second floor -- a duration measured on
     the indexing worker's clock rather than the camera's.
     -> _observe_scene feeding _captured_epoch(metadata)

  4. The camera was gone for 434 seconds and not one row says so.
     -> _log_camera_transition

  5. The dashboard crawled whenever the camera ran. Every handler serving
     keyframe images was `async def` with no await in it, so each cv2 decode
     and resize blocked the whole event loop.
     -> plain `def` handlers, and a width parameter on medication frames

Run:  python ai_backend/tests/incident_dec3_test.py
"""

import ast
import os
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
PIPE = os.path.join(ROOT, "ai_backend", "detection_pipeline")
KFB = os.path.join(ROOT, "ai_backend", "keyframe_backend")
for p in (PIPE, os.path.join(ROOT, "ai_backend")):
    if p not in sys.path:
        sys.path.insert(0, p)

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


print("1. the process writes down what it says")

import run_log  # noqa: E402

with tempfile.TemporaryDirectory() as tmp:
    class _Sink:
        """Stands in for the console, so the test can prove the tee tees."""
        def __init__(self):
            self.text = ""

        def write(self, s):
            self.text += s
            return len(s)

        def flush(self):
            pass

        def isatty(self):
            return False

    sink = _Sink()
    handle = open(os.path.join(tmp, "t.log"), "w+", encoding="utf-8", errors="replace")
    tee = run_log._Tee(sink, handle, stamp=True)

    print_target, sys.stdout = sys.stdout, tee
    try:
        print("hello from the pipeline")
        print("second line")
    finally:
        sys.stdout = print_target
    handle.flush()
    handle.seek(0)
    written = handle.read()

    check("the console still receives everything",
          "hello from the pipeline" in sink.text and "second line" in sink.text,
          "a tee that swallows output is worse than no tee")
    check("the file receives it too",
          "hello from the pipeline" in written and "second line" in written)

    body = [ln for ln in written.splitlines() if ln.strip()]
    check("one timestamp per LINE, not per write()",
          len(body) == 2 and all(ln[2] == ":" and ln[5] == ":" for ln in body),
          f"print() calls write() at least twice; got {len(body)} line(s)")

    # The whole point is that a logging failure must never take the server
    # down. A handle that raises on every write stands in for a full disk.
    class _Broken:
        def write(self, s):
            raise OSError("disk full")

        def flush(self):
            raise OSError("disk full")

    sink2 = _Sink()
    broken = run_log._Tee(sink2, _Broken(), stamp=True)
    try:
        broken.write("still reaches the console\n")
        broken.flush()
        survived = True
    except Exception:
        survived = False
    check("a failing log file cannot take the process with it",
          survived and "still reaches the console" in sink2.text,
          "the console half must keep working when the file half does not")

    handle.close()

check("LOCUS_LOG=0 disables it entirely",
      "LOCUS_LOG" in open(os.path.join(PIPE, "run_log.py"), encoding="utf-8").read(),
      "a test run must be able to leave nothing behind")

main_src = open(os.path.join(PIPE, "main.py"), encoding="utf-8").read()
check("main.py installs it before the routers are imported",
      main_src.index("run_log.install()") < main_src.index("from routes.auth import"),
      "otherwise import-time output is lost, which is where model loading reports")


print()
print("2. the dose is illustrated by the frame the pill was seen in")

kf_src = open(os.path.join(KFB, "keyframe.py"), encoding="utf-8").read()
kf_tree = ast.parse(kf_src)
capture = next(n for n in ast.walk(kf_tree)
               if isinstance(n, ast.FunctionDef) and n.name == "capture_event")
params = [a.arg for a in capture.args.args] + [a.arg for a in capture.args.kwonlyargs]

check("capture_event accepts a named frame",
      "frame" in params and "frame_timestamp" in params,
      "sharpness is only a good proxy when the caller has no opinion")

# The ring buffer is consulted ONLY on the sharpness path. A named frame must
# survive an empty window, because the camera dropping is exactly when the
# analysis finishes without one.
src_lines = kf_src.splitlines()
start = next(i for i, l in enumerate(src_lines) if "def capture_event" in l)
body = "\n".join(src_lines[start:start + 140])
check("an empty rolling window does not refuse a named frame",
      "if not candidates and frame is None:" in body,
      "the stream had already gone when the 01:26 analysis finished")
check("a named frame is never treated as a reuse of this moment",
      "already_saved = False" in body,
      "it comes from the analysis buffer, which reaches further back")

pipe_src = open(os.path.join(PIPE, "ai", "pipeline.py"), encoding="utf-8").read()
check("the medication capture passes the Phase 1 frame",
      'phase_role") == "phase1_pill_visible"' in pipe_src
      and "frame=(_p1 or {}).get(\"frame\")" in pipe_src,
      "Phase 1 is the only one of the three that can show a pill")


print()
print("3. a room session is measured on the camera's clock")

ii_src = open(os.path.join(PIPE, "ai", "item_indexer.py"), encoding="utf-8").read()
check("_observe_scene feeds observe() the capture time",
      "ts = self._captured_epoch(metadata)" in ii_src,
      "time.time() is the indexing worker's clock, and it lags by the queue depth")
check("time.time() is no longer what observe() is handed",
      "ts = time.time()\n        session = tracker.observe" not in ii_src)

from ai.scene import (SceneSessionTracker, MIN_SESSION_SECONDS,  # noqa: E402
                      MIN_SESSION_FRAMES, SCENE_STALE_SECONDS)

# The real sequence from that night, as Objects365 actually scored it.
BEDROOM_RUN = [(69, "bedroom"), (78, "bedroom"), (109, None), (124, None),
               (146, None), (157, None), (163, None), (175, None)]


def replay(seq, base=1_764_000_000.0):
    t = SceneSessionTracker()
    closed = []
    for offset, room in seq:
        out = t.observe(room, {"Bed": 0.65, "Pillow": 0.41} if room else {},
                        base + offset, keyframe_id=f"kf{offset}", score=1.0)
        if out:
            closed.append(out)
    final = t.flush(base + seq[-1][0] + 1)
    if final:
        closed.append(final)
    return closed


got = replay(BEDROOM_RUN)
check("the 3 Dec bedroom run still closes with no session",
      got == [],
      f"9 s against MIN_SESSION_SECONDS={MIN_SESSION_SECONDS}; the floor is "
      f"deliberate, the point is that the 9 is now a real 9")

# One second longer and it survives -- which is what proves the floor, and not
# some unrelated gate, is what the run was failing.
longer = replay([(69, "bedroom"), (80, "bedroom"), (109, None), (175, None)])
check("the same run one second over the floor is kept",
      len(longer) == 1 and longer[0]["scene"] == "bedroom",
      f"duration {longer[0]['duration_seconds']}s" if longer else "nothing closed")
check("and it is reported with the duration the camera saw",
      bool(longer) and longer[0]["duration_seconds"] == 11,
      "not the spread of whenever Tier-2 happened to run")
check("two confirmed frames are enough",
      bool(longer) and longer[0]["keyframes"] >= MIN_SESSION_FRAMES)

# A session must not coast indefinitely on unrecognised frames.
stale = replay([(0, "bedroom"), (30, "bedroom"),
                (30 + SCENE_STALE_SECONDS + 1, None)])
check("unrecognised frames close the session once they go stale",
      len(stale) == 1 and stale[0]["duration_seconds"] == 30,
      "the session ends at the last CONFIRMED frame, not at the stale one")


print()
print("4. the camera going away is a recorded fact")

check("_log_camera_transition exists",
      "def _log_camera_transition" in pipe_src)
check("it writes an eventlog like the heartbeat does",
      '"action": "camera_online" if online else "camera_offline"' in pipe_src,
      "the heartbeat proves the camera was up; nothing proved it was down")
check("it is written on the EDGE, not once per retry",
      "if was_online:" in pipe_src and "self._camera_down_since = time.time()" in pipe_src,
      "the loop retries every 5 s; a row each would bury the one that matters")
check("coming back reports how long it was gone",
      "down_seconds=(time.time() - _down) if _down else None" in pipe_src,
      "434 seconds on 3 Dec, across a scheduled dose")
check("starting up is not reported as coming back",
      "if was_offline and frame_count:" in pipe_src,
      "frame_count is 0 until the first successful read of a run")

ev_src = open(os.path.join(ROOT, "web_app", "backend", "routes", "eventLogs.js"),
              encoding="utf-8").read()
check("a dropout is kept out of the memory timeline",
      ev_src.count("'camera_offline', 'camera_online'] }") == 2,
      "it carries no image and is not something the person did")
check("but it IS reported against camera coverage",
      "down_seconds" in ev_src and "camera dropout" in ev_src,
      "low coverage means 'not worn' or 'kept dropping', and those differ")


print()
print("5. serving a frame does not stop the server")

routes_path = os.path.join(KFB, "routes.py")
routes_src = open(routes_path, encoding="utf-8").read()
routes_tree = ast.parse(routes_src)

handlers = [n for n in ast.walk(routes_tree)
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))
            and any("router." in ast.unparse(d) for d in n.decorator_list)]
blocking = [n.name for n in handlers
            if isinstance(n, ast.AsyncFunctionDef)
            and not [a for a in ast.walk(n)
                     if isinstance(a, (ast.Await, ast.AsyncFor, ast.AsyncWith))]]

check("there are route handlers to check at all",
      len(handlers) >= 10, f"{len(handlers)} found")
check("no handler is `async def` with nothing to await",
      blocking == [],
      "FastAPI runs those ON the event loop; a cv2 decode there stops every "
      f"other request. Offenders: {blocking}")

awaiting = [n.name for n in handlers if isinstance(n, ast.AsyncFunctionDef)]
check("any handler that IS async genuinely awaits something",
      all(n not in blocking for n in awaiting),
      f"async handlers: {awaiting or 'none'}")

# Moving these handlers into a threadpool makes two requests for the same
# frame genuinely concurrent in one process, which the thumbnail writer was
# not ready for: it named its temp file by pid alone.
check("the thumbnail temp name is unique per THREAD, not just per process",
      "threading.get_ident()" in routes_src
      and ".tmp.jpg" in routes_src,
      "six concurrent clients produced WinError 5/32/2 across most of a batch, "
      "and every failure fell back to serving the full frame")
check("losing that race serves the thumbnail rather than failing",
      "return out if os.path.exists(out) else img_path" in routes_src,
      "the other thread's copy is just as good as ours")

# Serving from a threadpool also means a retention sweep can land while a
# request is still sending the same bytes. Windows refuses to unlink an open
# file, and that refusal used to be swallowed.
kf_mod_src = open(os.path.join(KFB, "keyframe.py"), encoding="utf-8").read()
check("a rendering that cannot be deleted is reported, not swallowed",
      "could not delete rendering" in kf_mod_src,
      "ai/privacy.py destroys frames through this path; a surviving thumbnail "
      "of a frame deleted for privacy must not be silent")

import tempfile as _tf, threading as _th  # noqa: E402
sys.path.insert(0, os.path.join(ROOT, "ai_backend"))
from keyframe_backend import keyframe as _kf  # noqa: E402

_d = _tf.mkdtemp(prefix="locus_thumblock_")
_real, _kf.THUMB_CACHE_DIR = _kf.THUMB_CACHE_DIR, _d
try:
    _p = os.path.join(_d, "lockme.1.2.w160.jpg")
    open(_p, "wb").write(b"\xff\xd8\xff\xd9")
    _h = open(_p, "rb")                     # a reader holds it, as a request would
    _th.Timer(0.06, _h.close).start()
    _dropped = _kf._drop_thumbnails("lockme")
    check("a rendering locked by a concurrent reader is still deleted",
          _dropped == 1 and not os.path.exists(_p),
          "the lock lasts as long as the read; one retry outlives it")
finally:
    _kf.THUMB_CACHE_DIR = _real

med_img = next(n for n in handlers if n.name == "get_medication_frame_image")
check("medication evidence can be asked for at a bounded width",
      "w" in [a.arg for a in med_img.args.args],
      "the audit page drew 1280x720 frames into grid tiles")

api_src = open(os.path.join(ROOT, "web_app", "frontend", "src", "services", "api.js"),
               encoding="utf-8").read()
check("the frontend helper can send that width",
      "getMedicationFrameImage:  (id, width)" in api_src)

# The width has to survive the hop through Node, which proxies every frame
# request to the AI backend. This route dropped ?w= silently, so asking for a
# small copy did nothing at all however the frontend phrased it.
proxy_src = open(os.path.join(ROOT, "web_app", "backend", "routes", "detection.js"),
                 encoding="utf-8").read()
med_route = proxy_src[proxy_src.index("/medication_frames/:id/image'"):]
med_route = med_route[:med_route.index("router.use(protect)")]
check("the Node proxy forwards the width for medication frames",
      "req.query.w" in med_route and "/image${w}" in med_route,
      "it was building the upstream URL without it")
check("and still only forwards digits",
      "/^\\d+$/.test(" in med_route,
      "the width whitelist is upstream, but an opaque string has no business there")

audit_src = open(os.path.join(ROOT, "web_app", "frontend", "src", "pages",
                              "KeyframeAudit.jsx"), encoding="utf-8").read()
check("the audit page's list thumbnails ask for one",
      "getKeyframeImage(kf.keyframe_id, 160)" in audit_src,
      "a 48x48 thumbnail was being sent the full capture")
check("the evidence tiles ask for one",
      audit_src.count("getMedicationFrameImage(evId, 480)") == 2)
check("the full-size viewer still gets the full frame",
      "getMedicationFrameImage(evId)}" in audit_src,
      "a width-bounded copy is for lists, not for the thing being examined")


print()
print("6. the three evidence frames say what they are")

check("each phase carries what the viewer should expect to see",
      all(k in audit_src for k in ("phase1_pill_visible", "expect:")),
      "three unlabelled photographs of a hand is what cost the 0.808 dose")
check("Phase 2 says the pill is hidden, not missing",
      "fingers have closed over it" in audit_src)
check("Phase 3 says the empty hand IS the evidence",
      "empty hand is the evidence" in audit_src)
check("the captions are rendered, not just declared",
      audit_src.count("{phaseInfo.expect}") == 2,
      "both the grid and the grouped list draw evidence")


print()
print("7. one image per moment, for items too")

from keyframe_backend.keyframe import stored_frame_path  # noqa: E402

_s = _tf.mkdtemp(prefix="locus_store_")
_store = os.path.join(_s, "keyframe_storage")
os.makedirs(os.path.join(_store, "user1", "2026-12-03"), exist_ok=True)
open(os.path.join(_store, "user1", "2026-12-03", "kf-abc.jpg"), "wb").write(b"\xff\xd8\xff\xd9")
import keyframe_backend.keyframe as _kfm  # noqa: E402
_roots = (_kfm.KEYFRAME_STORAGE_DIR, _kfm.SOCIAL_STORAGE_DIR,
          _kfm.ACTIVITY_STORAGE_DIR, _kfm.ITEMS_STORAGE_DIR)
_kfm.KEYFRAME_STORAGE_DIR = _store
_kfm.SOCIAL_STORAGE_DIR = os.path.join(_s, "social")
_kfm.ACTIVITY_STORAGE_DIR = os.path.join(_s, "activity")
_kfm.ITEMS_STORAGE_DIR = os.path.join(_s, "items")
try:
    check("a frame already on disk is found, under user/date",
          stored_frame_path("kf-abc") is not None,
          "which is the layout every store writes")
    check("an id with no file is not claimed",
          stored_frame_path("kf-missing") is None,
          "so the fallback writes a copy rather than pointing at nothing")
finally:
    (_kfm.KEYFRAME_STORAGE_DIR, _kfm.SOCIAL_STORAGE_DIR,
     _kfm.ACTIVITY_STORAGE_DIR, _kfm.ITEMS_STORAGE_DIR) = _roots

check("the helper lives beside the directories it searches",
      "def stored_frame_path" in kf_mod_src,
      "a second copy of these paths is how a sweeper comes to miss a store")

check("the item path reuses that frame instead of minting a new id",
      "item_keyframe_id = keyframe_id" in ii_src,
      "every sighting on 3 Dec wrote a second copy of a scene_change frame")
check("and writes a copy only when there is no frame to reuse",
      "item_keyframe_id is not None and not existing_path" in ii_src,
      "better a duplicate than an event pointing at a picture that is not there")
check("the fallback id is still a fresh uuid",
      "item_keyframe_id = str(uuid.uuid4()) if placed_now else None" in ii_src)
check("nothing is kept when nothing was put down",
      "Nothing put down, so no frame kept" in ii_src,
      "a held sighting resets the window but is not a memory of a place")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
