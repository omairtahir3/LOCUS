#!/usr/bin/env python3
"""Does the CAMERA's stream actually carry audio, and is it loud enough?

check_mic.py answers this for the laptop's own microphone. That is the wrong
microphone: a conversation is transcribed from the camera's audio track and
from no other, so a healthy local mic tells you nothing about why a
conversation stored no words.

This decodes the camera's RTSP/RTMP audio exactly the way StreamAudioCapture
does -- same PyAV open, same resampler, same 16 kHz mono float32 -- and prints
the RMS of each window against the gate the transcriber gates on.

    python scripts/check_stream_audio.py                 # URL from the DB
    python scripts/check_stream_audio.py rtsp://host/path
    python scripts/check_stream_audio.py --seconds 30

Read it like this:

    no audio stream found   the camera is not sending audio at all. Nothing
                            downstream can fix that: enable the microphone on
                            the camera, or check that the republisher keeps
                            the audio track.
    rms far below the gate  the track exists and is digital silence, or the
                            input gain is effectively zero.
    rms clears the gate     audio is fine and the fault is further down, in
                            the transcriber or the summariser.
"""
from __future__ import annotations

import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PIPE = os.path.dirname(HERE)
sys.path.insert(0, PIPE)
sys.path.insert(0, os.path.dirname(PIPE))

import numpy as np  # noqa: E402

try:
    from ai.audio_capture import SILENCE_RMS, SAMPLE_RATE
except Exception:                                    # pragma: no cover
    SILENCE_RMS, SAMPLE_RATE = 0.004, 16000

WINDOW_SECONDS = 1.0


def bar(value: float, gate: float, width: int = 34) -> str:
    """A log-ish bar, because silence and speech differ by orders of magnitude."""
    if value <= 0:
        filled = 0
    else:
        # gate sits at one third of the bar, so "just below" is still visible
        filled = int(width * min(1.0, (np.log10(value) + 5) / 5.0))
    return "[" + "#" * filled + "." * (width - filled) + "]"


def url_from_db() -> str | None:
    try:
        from db_config import get_mongo_uri, get_db_name
        from pymongo import MongoClient
    except Exception as e:
        print(f"  (cannot read the URL from the database: {e})")
        return None
    try:
        cli = MongoClient(get_mongo_uri(), serverSelectionTimeoutMS=4000)
        doc = cli[get_db_name()]["users"].find_one(
            {"camera_stream_url": {"$exists": True, "$ne": None}},
            {"camera_stream_url": 1, "name": 1})
        if not doc:
            return None
        print(f"  using the stream on record for {doc.get('name') or doc['_id']}")
        return doc["camera_stream_url"]
    except Exception as e:
        print(f"  (database lookup failed: {e})")
        return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("url", nargs="?", help="RTSP/RTMP URL (default: from the DB)")
    ap.add_argument("--seconds", type=float, default=20.0)
    ap.add_argument("--wait", type=float, default=0.0,
                    help="keep retrying for N seconds until the camera publishes, "
                         "so you can start this first and the camera after")
    args = ap.parse_args()

    url = args.url or url_from_db()
    if not url:
        print("No stream URL. Pass one, or start the camera so a user row has it.")
        return 2

    shown = url if "@" not in url else url.split("@", 1)[1]
    print(f"\nStream   : …@{shown}")
    print(f"Gate     : rms >= {SILENCE_RMS} is 'heard' (a quiet room measures ~0.0003)")
    print(f"Listening for {args.seconds:.0f}s\n")

    try:
        import av
    except Exception as e:
        print(f"PyAV is not installed: {e}")
        return 2

    # MediaMTX answers 404 for a path nobody is publishing to, so "not found"
    # here means the camera is off, not that the URL is wrong.
    deadline = time.time() + max(0.0, args.wait)
    container = None
    announced = False
    while True:
        try:
            container = av.open(url, options={"rtsp_transport": "tcp"}, timeout=8.0)
            break
        except Exception as e:
            if time.time() >= deadline:
                print(f"Could not open the stream: {type(e).__name__}: {e}")
                print("The camera is not publishing. Start it, or re-run with "
                      "--wait 120 and start the camera while this waits.")
                return 1
            if not announced:
                print("  waiting for the camera to start publishing…")
                announced = True
            time.sleep(2)

    astreams = [s for s in container.streams if s.type == "audio"]
    if not astreams:
        vs = len([s for s in container.streams if s.type == "video"])
        print(f"NO AUDIO STREAM. The container carries {vs} video stream(s) and no audio.")
        print("This is the whole fault: there is nothing for the transcriber to hear.")
        print("Enable the microphone on the camera, and make sure the republisher")
        print("(MediaMTX / Cloud Live) is not dropping the audio track.")
        container.close()
        return 1

    a = astreams[0]
    print(f"Audio track: codec={a.codec_context.name} rate={a.codec_context.sample_rate} "
          f"channels={a.codec_context.channels}\n")

    resampler = av.AudioResampler(format="flt", layout="mono", rate=SAMPLE_RATE)
    need = int(SAMPLE_RATE * WINDOW_SECONDS)
    buf = np.zeros(0, dtype=np.float32)
    heard = windows = 0
    peak = 0.0
    started = time.time()

    try:
        for frame in container.decode(audio=0):
            for out in resampler.resample(frame):
                arr = np.asarray(out.to_ndarray(), dtype=np.float32).reshape(-1)
                buf = np.concatenate([buf, arr])
            while buf.size >= need:
                win, buf = buf[:need], buf[need:]
                v = float(np.sqrt(np.mean(np.square(win, dtype=np.float64))))
                peak = max(peak, v)
                windows += 1
                ok = v >= SILENCE_RMS
                heard += ok
                print(f"  {bar(v, SILENCE_RMS)} rms={v:.5f}  "
                      f"{'HEARD' if ok else 'silence'}")
            if time.time() - started >= args.seconds:
                break
    except KeyboardInterrupt:
        pass
    except Exception as e:
        print(f"\nDecode stopped: {type(e).__name__}: {e}")
    finally:
        container.close()

    print(f"\n{heard} of {windows} one-second windows cleared the gate. "
          f"Peak rms {peak:.5f}, gate {SILENCE_RMS}.")
    if windows == 0:
        print("No audio decoded at all — the track is present but empty.")
    elif heard == 0:
        print("Every window was silence. The track exists and carries no signal:")
        print("the camera's microphone is off, muted, or its gain is zero.")
        print("That is exactly what the stored conversations show (23 windows, 0 words).")
    elif heard < windows / 4:
        print("Mostly silence. Speech may be too quiet for the gate at this distance.")
    else:
        print("Audio is healthy. If conversations still store no words, the fault is")
        print("in the transcriber or downstream, not in the capture.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
