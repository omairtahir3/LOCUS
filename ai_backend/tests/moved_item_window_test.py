"""Moving a belonging must be recorded whenever it happens.

(The filename is historical. There is no window any more -- removing it is half
of what this file now checks.)

The wearer reported, of the old rule: "it does get logged the first time, but
when I changed the location they were not logged again even when the detector
correctly detected them."

That rule was three constants deep -- a fifteen-minute suppression window, a
zero-overlap "it moved" test on bounding boxes, and an age cap on when the box
was consulted at all -- and the gaps between them were where a real move went
unrecorded. Their events showed it: three sightings of one phone in three
places, 40 and 110 minutes apart, every one admitted by the window expiring
rather than by anything noticing the move.

All three are gone. A sighting now ends for two reasons: the item was picked up
and put down again, or the wearer is in a different room session. This file
covers the first; one_spot_test.py covers the second.

The box rule had to go for a reason of its own. The camera is worn on the head,
so turning to look at something moves every box in frame, and "the box is
somewhere else" was being read as "the item is somewhere else".
"""
import io
import os
import sys
import warnings

warnings.filterwarnings("ignore")

AI = r'C:\Users\dell\Desktop\LOCUS\ai_backend'
DP = os.path.join(AI, 'detection_pipeline')
os.chdir(DP)
sys.path.insert(0, DP)
sys.path.insert(0, AI)

import ai.item_indexer as II                                   # noqa: E402

SRC = io.open(os.path.join(DP, 'ai', 'item_indexer.py'), encoding='utf-8').read()

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


print("1. a caught pick-up still ends the sighting")
check("a hand seen on it since the last record counts as a move",
      'last_held is not None and last_held > last' in SRC,
      "the strong signal, and the one the wearer described: picked up, "
      "carried, put down somewhere else")
check("the two clocks are kept apart",
      '"_held_at"' in SRC,
      "folding them together let a continuously-held item push its own write "
      "clock forward, so a second pick-up was never logged")
check("a held sighting updates that state even when it is not itself recorded",
      SRC.index('self._last_item_seen[held_state_k] = now_ts')
      < SRC.index('moved = (placement == "placed"'),
      "otherwise a suppressed pick-up silently breaks the move rule after it")


print()
print("2. a different room session ends it too")
check("scene is compared against where it was last recorded",
      'last_scene = self._last_item_scene.get(k)' in SRC
      and 'scene != last_scene' in SRC,
      "the weak signal, for a carry the camera never caught")
check("the first sighting of an item is not a 'move'",
      'last is not None \\\n                    and last_scene is not None' in SRC
      or 'last is not None' in SRC.split('scene != last_scene')[0][-400:],
      "there is nothing to have moved from")
check("a held sighting is not judged on scene",
      "placement != \"in_hand\"" in SRC,
      "it carries no frame, so there is no second picture to prevent")


print()
print("3. nothing is decided by a clock any more")
for gone in ("ITEM_DEDUP_SECONDS", "MOVED_SPOT_MAX_AGE"):
    check(f"{gone} no longer exists",
          not hasattr(II, gone),
          "a belonging that has not moved for fifteen minutes is not news, and "
          "one carried next door after ten seconds is")
check("a placed sighting is recorded on first sight or on a move, and nothing else",
      'record = last is None or moved' in SRC)
check("held sightings keep their rate limit",
      hasattr(II, "ITEM_HELD_DEDUP_SECONDS")
      and 'record = last is None or (now_ts - last) >= ITEM_HELD_DEDUP_SECONDS' in SRC,
      f"{getattr(II, 'ITEM_HELD_DEDUP_SECONDS', 0):.0f}s -- they cost no frame "
      f"and no disk, and the monitor needs them frequent to tell 'carried "
      f"away' from 'left behind'")


print()
print("4. nothing is decided by a bounding box any more")
for gone in ("MOVED_SPOT_IOU", "SAME_SPOT_IOU", "SAME_SPOT_DRIFT_IOU",
             "SAME_SPOT_DRIFT_SECONDS", "SAME_SPOT_LOOKBACK"):
    check(f"{gone} no longer exists", not hasattr(II, gone))
check("and the geometry helper they were the only users of is gone too",
      not hasattr(II.DailyItemIndexer, "_box_iou"))
check("the box is still kept, for the monitor rather than for this decision",
      'self._last_item_box[k] = dict(d["bbox"])' in SRC,
      "where a thing was last seen is still worth knowing; it just does not "
      "decide whether to store another picture of it")


print()
print("5. the measurements that justified the change are recorded")
check("the six sightings in ninety seconds are named",
      '03:18:45' in SRC and '03:20:14' in SRC,
      "so nobody reinstates a box rule without meeting them first")
check("and why a worn camera makes that rule wrong",
      'head' in SRC.split('What makes a sighting new')[1][:1600],
      "turning to look at something moves every box in frame")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
