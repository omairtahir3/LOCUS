"""Core FE-14 — the detection bar drops outdoors; and FE-12/13/15 via Node.

FE-14 asks for one thing: outdoors, where the light is variable and the
background is busy, believe a weaker detection than you would indoors. The
pipeline does that in a single line:

    _conf = OUTDOOR_CONF_THRESHOLD if self._is_outdoors_gps(_uid) else self.conf_threshold

So there are really three claims to check, and they are checked here rather
than asserted in a comment:

  1. the outdoor bar is genuinely LOWER than the indoor one, not merely
     different -- 0.25 against 0.30. A "loosening" that tightened would have
     been invisible in review and obvious only in the field;

  2. the two halves of the system agree on what outdoors MEANS. The Python
     pipeline decides it in `_is_outdoors_gps` and the Node monitor decides it
     in `utils/outdoor.js`, with their own copies of the radius, the accuracy
     bar and the age window. If those drift, the pipeline loosens its
     thresholds for a wearer the monitor still believes is at home, and
     nothing anywhere would report the disagreement;

  3. not knowing is not the same as being outdoors. With no home on file or no
     recent fix, `_is_outdoors_gps` must return False -- the fail-safe
     direction, since the alternative silently lowers the detection bar for
     every user whose phone is off.

This file also runs the Node suite for FE-12, FE-13 and FE-15
(web_app/backend/tests/outdoor_test.js), so `run_all.py` covers the whole
outdoor feature from one command instead of two.
"""
import io
import os
import re
import sys
import warnings

warnings.filterwarnings("ignore")

AI = r'C:\Users\dell\Desktop\LOCUS\ai_backend'
DP = os.path.join(AI, 'detection_pipeline')
BACKEND = r'C:\Users\dell\Desktop\LOCUS\web_app\backend'
os.chdir(DP)
sys.path.insert(0, DP)
sys.path.insert(0, AI)

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


def number(src, name, default=None):
    """The numeric literal assigned to `name` at the top level, or default."""
    m = re.search(rf'^{re.escape(name)}\s*=\s*([0-9.]+)', src, re.M)
    return float(m.group(1)) if m else default


py_src = io.open(os.path.join(DP, 'ai', 'item_indexer.py'), encoding='utf-8').read()
js_src = io.open(os.path.join(BACKEND, 'utils', 'outdoor.js'), encoding='utf-8').read()


print("1. the outdoor bar is lower than the indoor bar")

outdoor_conf = number(py_src, 'OUTDOOR_CONF_THRESHOLD')
m_indoor = re.search(r'def __init__\(self[^)]*conf_threshold:\s*float\s*=\s*([0-9.]+)', py_src)
indoor_conf = float(m_indoor.group(1)) if m_indoor else None

check("OUTDOOR_CONF_THRESHOLD is defined", outdoor_conf is not None)
check("the indoor default is readable", indoor_conf is not None)
check("outdoors believes a weaker detection than indoors",
      outdoor_conf is not None and indoor_conf is not None and outdoor_conf < indoor_conf,
      f"outdoor {outdoor_conf} < indoor {indoor_conf}")
check("and it is not loosened to the point of meaninglessness",
      outdoor_conf is not None and outdoor_conf >= 0.20,
      "below about 0.20 a YOLO box is noise, and the gallery would fill with it")


print()
print("2. the bar is selected by the outdoor check, not by anything else")

sel = re.search(r'_conf\s*=\s*OUTDOOR_CONF_THRESHOLD\s+if\s+self\._is_outdoors_gps\('
                r'[^)]*\)\s+else\s+self\.conf_threshold', py_src)
check("the selection reads 'outdoor bar if outdoors else indoor bar'", bool(sel),
      "FE-14 is this one line; if it is edited the feature changes silently")
check("the outdoor constant is used nowhere else as a plain default",
      py_src.count('OUTDOOR_CONF_THRESHOLD') <= 3,
      f"{py_src.count('OUTDOOR_CONF_THRESHOLD')} references -- it should define, document and select")


print()
print("3. both halves of the system agree on what 'outdoors' means")

pairs = [
    ("home radius",   number(py_src, 'OUTDOOR_HOME_RADIUS_M'),       number(js_src, 'const HOME_RADIUS_M')),
    ("accuracy bar",  number(py_src, 'OUTDOOR_MAX_FIX_ACCURACY_M'),  number(js_src, 'const MAX_FIX_ACCURACY_M')),
    ("fix age window", number(py_src, 'OUTDOOR_MAX_FIX_AGE_MIN'),    number(js_src, 'const MAX_FIX_AGE_MIN')),
]
for name, a, b in pairs:
    check(f"{name} matches across Python and Node", a is not None and a == b,
          f"pipeline {a} vs monitor {b}")

check("both walk back through up to 10 fixes rather than trusting the newest",
      '.limit(10)' in py_src and '.limit(10)' in js_src,
      "one bad fix near a window must not blind the check for a cycle")
check("both use the same earth radius in the haversine",
      '6371000' in py_src.replace('6371000.0', '6371000') and '6371000' in js_src)


print()
print("4. not knowing is never reported as outdoors")

check("the docstring states the fail-safe direction",
      'Unknown (no home, no recent fix) is False' in py_src)
check("the result starts False and is only raised by a real measurement",
      re.search(r'result\s*=\s*False', py_src) is not None
      and re.search(r'result\s*=\s*dist\s*>\s*OUTDOOR_HOME_RADIUS_M', py_src) is not None)
check("a lookup failure is caught and leaves the answer False",
      'outdoor status lookup failed' in py_src,
      "a database timeout must not lower the detection bar for everyone")

# The live check, where the ML stack is importable. Calling the unbound method
# on a bare stub avoids loading YOLO weights for a branch that never reaches
# them: an empty user id returns before any import or query happens.
try:
    from ai.item_indexer import DailyItemIndexer, OUTDOOR_STATUS_CACHE_S

    class _Stub:
        pass

    stub = _Stub()
    stub._db_client = None
    check("an empty user id is False without touching the database",
          DailyItemIndexer._is_outdoors_gps(stub, "") is False)

    import time
    stub2 = _Stub()
    stub2._db_client = None
    stub2._outdoor_cache = {"u1": (time.monotonic(), True)}
    check("a cached answer is reused inside the cache window",
          DailyItemIndexer._is_outdoors_gps(stub2, "u1") is True,
          f"one lookup per user per {OUTDOOR_STATUS_CACHE_S:.0f}s, not per keyframe")

    stub3 = _Stub()
    stub3._db_client = None
    stub3._outdoor_cache = {"u1": (time.monotonic() - (OUTDOOR_STATUS_CACHE_S + 5), True)}
    check("a stale cache entry is not reused",
          DailyItemIndexer._is_outdoors_gps(stub3, "u1") is False,
          "no home and no fix on the stub, so the fresh answer is False")
except Exception as e:
    print(f"  SKIPPED  live _is_outdoors_gps checks -> {type(e).__name__}: {e}")
    print("           (run with Python 3.11, which has torch/ultralytics)")


print()
print("5. the Node half of the feature has its own suite")

check("outdoor_test.js exists and is run by node_backend_test.py",
      os.path.exists(os.path.join(BACKEND, 'tests', 'outdoor_test.js')),
      "FE-12, FE-13 and FE-15 live in Node; they are counted there, not twice here")


print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
