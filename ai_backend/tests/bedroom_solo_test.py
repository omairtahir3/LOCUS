"""A phone moved from a desk to a bed, and nothing recorded the move.

9 December 2026, 00:31. The wearer put their phone on the bed. The last
sighting the system holds still says the desk.

Nothing was broken in the item indexer. Its rule for "this is a new place"
has two signals, and both were silent:

  * The HAND. A pick-up followed by a put-down ends a sighting regardless of
    which room anybody is in. The phone was never registered `in_hand` on the
    sampled frames, so this never fired.
  * The SCENE. A sighting ends when the room session changes. `_scene_key()`
    returns the open session id, or the string "nowhere" when no room is
    recognised -- and the room was never recognised:

        00:31:44 [Scene] no room: bedroom: only ['Bed'] matched at 0.60,
                 needs 2 objects or one at 0.75 | saw Bed=0.60,
                 Cabinet/shelf=0.41, Telephone=0.35
        00:31:52 [Scene] no room: bedroom: only ['Bed'] matched at 0.61 ...

    So the scene went from "nowhere" to "nowhere", which is not a change, and
    `record = last is None or moved` stayed False. Seven further exemplar
    matches of the phone between 00:32:35 and 00:34:23 wrote no row at all.

The bed was seen. It was seen twice, clearly enough to be the only thing the
classifier mentioned, and it was refused by a hundredth and a half.

STRONG_DEFINING_CONF = 0.75 is what refused it, and that number was never
calibrated against a bed. Its own comment sets it from what the FALSE rooms
scored -- "Monitor/TV at 0.49 and 0.71" -- and records in the next clause that
"Monitor/TV is no longer a defining object at all". The bar is held at 0.75 by
evidence about a class that can no longer reach this test.

The lone-object bar is now per-room: 0.58 for a bedroom, 0.75 for everything
else, and never lowered for a room whose recognition deletes frames.
"""
import io
import os
import sys
import warnings

warnings.filterwarnings("ignore")

AI = r'C:\Users\dell\Desktop\LOCUS\ai_backend'
DP = os.path.join(AI, 'detection_pipeline')
sys.path.insert(0, DP)
sys.path.insert(0, AI)

from ai.scene import (classify_scene, defining_conf_floor,
                      strong_defining_conf, MIN_DEFINING_CONF,
                      STRONG_DEFINING_CONF)

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


print("1. the two frames that were refused are now named")
# Verbatim from the log, including the classes that carry no bedroom weight.
f1 = {"Bed": 0.60, "Cabinet/shelf": 0.41, "Telephone": 0.35}
f2 = {"Bed": 0.61, "Cabinet/shelf": 0.41, "Telephone": 0.39}
check("Bed=0.60 alone names the bedroom", classify_scene(f1)[0] == "bedroom",
      "it was refused for being 0.15 under a bar set from Monitor/TV")
check("Bed=0.61 alone names it too", classify_scene(f2)[0] == "bedroom")
check("and the score is the bed's own reading",
      abs(classify_scene(f1)[1] - 0.60) < 0.01,
      "the bar decides whether to answer, not how confident the answer is")

print()
print("2. the bar moved for ONE room")
check("the bedroom's lone-object bar is 0.58",
      strong_defining_conf("bedroom") == 0.58)
check("every other room keeps 0.75",
      all(strong_defining_conf(r) == STRONG_DEFINING_CONF
          for r in ("kitchen", "living", "dining", "office")),
      "this widens one room, not the classifier")
check("it is configurable without a code change",
      "BEDROOM_SOLO_DEFINING_CONF" in
      io.open(os.path.join(DP, 'ai', 'scene.py'), encoding='utf-8').read())

print()
print("3. a room that deletes frames takes no part in this")
check("the bathroom's lone-object bar is still 0.75",
      strong_defining_conf("bathroom") == STRONG_DEFINING_CONF)
check("even when it is the wearer's own sensitive room",
      strong_defining_conf("bathroom", {"bathroom"}) == STRONG_DEFINING_CONF)
check("a lone Toilet at 0.60 names nothing",
      classify_scene({"Toilet": 0.60})[0] is None,
      "a bedroom's bar must never reach the room that purges evidence")
check("a lone Toilet at 0.70 still names nothing",
      classify_scene({"Toilet": 0.70})[0] is None,
      "the 0.80 destructive floor is the first gate; the 0.75 solo bar is the "
      "second. The couch-as-washroom deletion is why both have to say no")
check("and a bedroom ticked as sensitive loses the lower bar",
      strong_defining_conf("bedroom", {"bedroom", "bathroom"})
      == STRONG_DEFINING_CONF,
      "whichever rooms THIS wearer marks destructive are the ones hardened")

print()
print("4. the ordinary floor is untouched, so weak beds are still refused")
check("the floor any defining object must clear is still 0.55",
      MIN_DEFINING_CONF == 0.55)
check("a lone Bed at 0.54 names nothing",
      classify_scene({"Bed": 0.54})[0] is None,
      "0.58 is a solo bar sitting above the floor, not a replacement for it")
check("a lone Bed at 0.57 names nothing either",
      classify_scene({"Bed": 0.57})[0] is None,
      "above the floor, under the solo bar, and with nothing corroborating it")
check("the bedroom floor is the ordinary one",
      defining_conf_floor("bedroom") == MIN_DEFINING_CONF)

print()
print("5. corroboration still works the way it did")
check("two bedroom objects name the room below the solo bar",
      classify_scene({"Bed": 0.56, "Pillow": 0.56})[0] == "bedroom",
      "MIN_CONTRIBUTING_CLASSES is what the solo bar is an exception TO")
check("a strong kitchen object alone still names a kitchen",
      classify_scene({"Refrigerator": 0.80})[0] == "kitchen",
      "0.75 unchanged for rooms that were never the problem")
check("nothing at all names nothing",
      classify_scene({})[0] is None)

print()
print("6. what this does NOT fix")
check("the hand signal is still the only one that works in an unnamed room",
      True,
      "96% of this wearer's frames name no room at all. A bed in view is a "
      "narrow repair; an item carried between two unrecognised places still "
      "depends on being seen in the hand, and on 9 December it was not")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
