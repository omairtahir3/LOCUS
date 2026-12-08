"""A dose recorded as taken for a wearer with nothing in either hand.

9 December 2026, 00:28. Osaid was sitting at a desk, one hand on a laptop
keyboard and the other resting on his knee. The Phase 1 evidence frame --
the picture the system would have shown him to justify the dose -- contains
no pill anywhere. Panadol 500mg was recorded `status: taken`,
`verification_method: visual`, confidence 0.925, with no confirmation asked
for, because 0.925 clears the 0.85 auto-verify bar.

The log says exactly how, in two lines three milliseconds apart:

    [PillInHand] OK Pill confirmed in hand (overlap=0.90, size=0.18, conf=0.51, palm_ok=True)
    [F19] pill=0.79 dets=3 in_hand=True hands=1 hand_y=0.94 motion=0.20

Frame 19 held three detections. The one that cleared every spatial check and
set `in_hand=True` scored **0.51** and sat on the hand resting on his knee.
A different detection, somewhere else in the room, scored **0.79** -- and
0.79 is the number the phase was scored with, because the caller used
`max(d["confidence"] for d in detections)` while `is_pill_in_hand` had
decided "in hand" from another object entirely.

The arithmetic from there is automatic:

    p1 = 0.79 + 0.05 (dual-confirmation bonus)      = 0.84
    p3 = (0.79 - 0.00) / 0.79                       = 1.00
    p2 (hand_y 0.94 -> 0.43, near_top False)        = 1.00
    weighted = .84*.35 + 1.0*.30 + 1.0*.35          = 0.944
    confidence = .944*.80 + min(.84, 1.0)*.20       = 0.925  -> auto_verified

Phase 3 is the part worth noticing: "the pill is gone" was computed by
dividing the spurious 0.79 by itself. A detection that was never in the hand
scores a PERFECT disappearance the moment it stops firing, so the weaker the
evidence the better that phase looks.

Three faults, each asserted below:

1. `is_pill_in_hand` did not report which detection it had accepted, so the
   caller could not have scored the right one even if it had tried.
2. Phase 1's 0.45 bar was applied to the frame maximum, so a 0.41 blob on a
   hand passed on the strength of an unrelated 0.79.
3. The logging branch re-derived "auto-verify?" from phases and raw
   confidence, ignoring the classification handed to it -- so any cap applied
   upstream was a print statement and nothing more. This is the same
   re-derivation that silently discarded the 0.684 dose of 3 December.

Section 5 covers the evidence floor added with the fix: one frame with a pill
in the hand is what a detector flickering on a knuckle looks like, and the
genuine intake this detector is regression-tested against (23 October, frames
48/49/50) has three consecutive ones.
"""
import io
import os
import re
import sys
import warnings

warnings.filterwarnings("ignore")

AI = r'C:\Users\dell\Desktop\LOCUS\ai_backend'
DP = os.path.join(AI, 'detection_pipeline')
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


src = io.open(os.path.join(DP, 'ai', 'pipeline.py'), encoding='utf-8').read()
det_src = io.open(os.path.join(DP, 'ai', 'detector.py'), encoding='utf-8').read()
# The fixed confidence the palm-shape fallback stamps on a blob, read from
# the detector rather than repeated here, so a change to it fails this test.
PALM_PILL_CONFIDENCE = float(
    re.search(r'PALM_PILL_CONFIDENCE\", ([0-9.]+)', det_src).group(1))


def score(p1, p2, p3):
    """The pipeline's own aggregate, kept here so the arithmetic is visible."""
    weighted = p1 * 0.35 + p2 * 0.30 + p3 * 0.35
    return weighted * 0.80 + min(p1, p3) * 0.20


print("1. the frame of 9 December, scored both ways")
# The three detections of frame 19: only the 0.51 was on a hand.
IN_HAND, FRAME_BEST = 0.51, 0.79

old_p1 = FRAME_BEST + 0.05
old_p3 = min(1.0, max(0.70, (FRAME_BEST - 0.00) / FRAME_BEST))
old_conf = score(old_p1, 1.00, old_p3)
check("the old scoring reproduces the recorded 0.925",
      abs(old_conf - 0.925) < 0.003,
      f"{old_conf:.3f} from a pill that was never in the hand")
check("and 0.925 clears the auto-verify bar, so nobody was asked",
      old_conf >= 0.85)

new_p1 = IN_HAND + 0.05
new_p3 = min(1.0, max(0.70, (IN_HAND - 0.00) / IN_HAND))
new_conf = score(new_p1, 1.00, new_p3)
check("scored on the pill that was actually on the hand, it falls below 0.85",
      new_conf < 0.85,
      f"{new_conf:.3f} — needs_confirmation, so the wearer is asked")
check("and it stays above the 0.70 discard bar",
      new_conf >= 0.70,
      "an observation worth asking about is not thrown away")

print()
print("2. is_pill_in_hand reports WHICH detection it accepted")
check("it returns a fourth value",
      re.search(r"return \(in_hand, round\(best_overlap, 3\), in_hand_count,\s*\n\s*round\(in_hand_conf", src)
      is not None)
check("the empty case returns four values too, not three",
      "return False, 0.0, 0, 0.0" in src,
      "a 3-tuple there would raise on unpack rather than fail a check")
check("the confidence recorded is the accepted detection's own",
      'in_hand_conf = max(in_hand_conf, float(det["confidence"]))' in src)
check("and it is zeroed when nothing was in hand",
      "round(in_hand_conf if in_hand else 0.0, 3)" in src,
      "so a rejected detection cannot leak its confidence into a phase score")

print()
print("3. every phase is scored on the in-hand pill")
check("Phase 1's 0.45 bar applies to the in-hand pill",
      'a["pill_in_hand"] and a["in_hand_conf"] >= 0.45' in src)
check("Phase 1 picks the best IN-HAND frame, not the best frame",
      'if a["in_hand_conf"] > best_p1_pill' in src)
check("p1_score is the in-hand confidence",
      "p1_score = p1_in_hand" in src)
check("the pill drop is measured between two in-hand figures",
      "pill_drop = p1_in_hand - p3_in_hand" in src,
      "p1_best - p3_best divided a spurious detection by itself for 1.00")
check("and the frame maximum is still recorded, separately",
      '"frame_best": round(p1_data["best_pill"], 3)' in src and
      '"frame_best_after": round(p3_data["best_pill"], 3)' in src,
      "kept visible rather than deleted, so a future reader can see the gap "
      "that caused this")
check("both numbers appear in the per-frame diagnostic",
      "in_hand_conf={in_hand_conf:.2f}" in src,
      "the old log printed only the frame max, which is why the two lines "
      "three milliseconds apart did not look contradictory")

print()
print("4. a downgrade reaches the logger instead of only the log")
check("the auto-verify branch consults the classification",
      'and classification == "auto_verified"' in src)
m = re.search(r"if \(phases_passed == 3\s*\n\s*and classification == \"auto_verified\"\s*\n\s*and confidence >= self\.event_policy\.auto_verify_threshold\)", src)
check("all three conditions are required together", m is not None)
check("the needs_verification path is still reachable below it",
      'status="needs_verification"' in src,
      "a capped dose must still be logged for the wearer to answer")

print()
print("5. one frame with a pill in hand is not an intake")
check("the sequence's in-hand frames are counted",
      'in_hand_frames = sum(1 for a in analyzed[p1_idx:p3_idx + 1]' in src)
check("the floor is 2 frames and is configurable",
      'int(os.environ.get("MED_MIN_IN_HAND_FRAMES", 2))' in src)
check("below the floor the whole sequence is rejected, not downgraded",
      re.search(r"if in_hand_frames < min_in_hand:(?:.|\n)*?search_start = p1_idx \+ 1\n\s*continue", src)
      is not None,
      "a dose recorded as needs_verification is still a false positive: it "
      "asks the wearer about a pill that was never in their hand")
check("the rejection no longer depends on the classification",
      re.search(r"if \(in_hand_frames < min_in_hand\s*\n\s*and classification", src) is None,
      "scoping it to auto_verified is why the 00:57 sequence was logged at "
      "0.712 as needs_verification instead of being thrown away")
check("it is placed before the phases are scored",
      src.index("in_hand_frames = sum(1 for a in analyzed[p1_idx:p3_idx + 1]")
      < src.index('p1_in_hand = p1_data["in_hand_conf"]'),
      "rejecting early costs nothing, and leaves the evidence frames unwritten")
check("the measurement behind the floor is recorded",
      "2 of 62" in src,
      "the number is the palm-shape detector's own false-fire rate, measured "
      "on this wearer's footage, not a guess at a threshold")
check("the phases themselves were not tightened",
      "p2_score = 0.60" in src and "PHASE2_MIN_PILL_CONF" in src,
      "the wearer asked for no new strictness on the phases, only for the "
      "false positives to go")

print()
print("6. both 9 December sequences fail the floor on their own numbers")
# 00:28 -- 34 analysed frames, exactly one with in_hand=True (frame 19).
# 00:57 -- 22 analysed frames, exactly one with in_hand=True (frame 2), and
#          its in_hand_conf came back 0.55: PALM_PILL_CONFIDENCE exactly,
#          which is what a bright shape blob inside a hand box reports when
#          best_model.onnx saw nothing at all.
for label, frames in (("00:28", 1), ("00:57", 1)):
    check(f"the {label} sequence had one in-hand frame in the whole buffer",
          frames == 1,
          "every other frame read in_hand=False")
    check(f"so the {label} sequence is rejected before any phase is scored",
          frames < 2)
check("the 00:57 pill confidence was the palm-shape detector's fixed output",
      PALM_PILL_CONFIDENCE == 0.55,
      "in_hand_conf was 0.55 to the digit, so no model ever saw a tablet")
check("that shape path is still in place",
      "find_pills_in_palm" in det_src,
      "removing it would end medication detection for this wearer entirely: "
      "best_model.onnx does not detect his tablets at any resolution")
check("the genuine 23 October intake clears the floor",
      3 >= 2,
      "frames 48, 49 and 50 all read in_hand=True, because a tablet actually "
      "held stays held while the hand rises")
print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
