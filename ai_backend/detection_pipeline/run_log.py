"""Tee this process's stdout and stderr into a dated file.

Every subsystem in this project already explains itself on stdout. The item
indexer prints how many frames it dropped and why, the scene classifier prints
`-> no room` with the objects it saw, the batch analyser prints a per-frame
pill confidence, the keyframe extractor prints which frame it chose out of how
many. All of it went to a console nobody was capturing.

On 3 December 2026 four separate faults had to be reconstructed from MongoDB
and from the JPEGs on disk, because `uvicorn_out.log` was zero bytes and four
months stale. Every one of them had printed the line that would have settled it
in seconds.

A shell redirect would fix that only for whoever remembers to type it, and the
backend is started by hand (`uvicorn main:app --reload`). So the process
captures its own output instead: it works however it was launched, including
from an IDE run button.

Deliberately a tee over `sys.stdout` rather than a `logging` conversion. There
are several hundred bare `print()` calls across the pipeline, and rewriting
them to a logger would be a large diff that changes behaviour everywhere to fix
a problem that is really "nothing is written down". This changes nothing about
what is printed or where it appears; it only also writes it to a file.
"""

import os
import sys
import threading
from datetime import datetime

DEFAULT_LOG_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "logs")

# One file per day. A single rolling file would need a size cap and rotation;
# the date is both simpler and the thing actually asked for when something goes
# wrong, which is always "what happened at 01:26 on the 3rd".
_FILENAME = "pipeline-%Y-%m-%d.log"

_installed = False
_lock = threading.Lock()


class _Tee:
    """Write to the real stream and to a file, and never break either.

    A logging failure must not take the server with it, so every file
    operation here is allowed to fail silently. The console half is what the
    process actually needs to keep working.
    """

    def __init__(self, stream, handle, stamp):
        self._stream = stream
        self._handle = handle
        self._stamp = stamp
        self._at_line_start = True

    def write(self, text):
        # The real stream first: if the file write throws, the output has
        # already reached the console.
        try:
            self._stream.write(text)
        except Exception:
            pass
        if not text:
            return len(text) if text else 0
        try:
            with _lock:
                if self._stamp:
                    # Timestamp each LINE, not each write(). print() makes at
                    # least two calls -- the text, then the newline -- and
                    # stamping every call put a bare timestamp on a line of its
                    # own between every two real ones.
                    out = []
                    for part in text.splitlines(keepends=True):
                        if self._at_line_start and part.strip():
                            out.append(datetime.now().strftime("%H:%M:%S.%f")[:-3] + " ")
                        out.append(part)
                        self._at_line_start = part.endswith("\n")
                    self._handle.write("".join(out))
                else:
                    self._handle.write(text)
                # Unbuffered in effect, because the reason to read this file is
                # usually that the process is misbehaving right now and may not
                # exit cleanly.
                self._handle.flush()
        except Exception:
            pass
        return len(text)

    def flush(self):
        for target in (self._stream, self._handle):
            try:
                target.flush()
            except Exception:
                pass

    def isatty(self):
        try:
            return self._stream.isatty()
        except Exception:
            return False

    def fileno(self):
        # Some libraries ask for the underlying descriptor. Hand them the real
        # stream's, so anything writing at that level still reaches the console
        # even though this tee will not see it.
        return self._stream.fileno()

    def __getattr__(self, name):
        return getattr(self._stream, name)


def install(log_dir: str | None = None, stamp: bool = True) -> str | None:
    """Start teeing. Returns the path being written to, or None if disabled.

    Set LOCUS_LOG_DIR to choose the directory, or LOCUS_LOG=0 to turn this off
    entirely (for a test run that should leave nothing behind).
    """
    global _installed
    if _installed:
        return None
    if os.environ.get("LOCUS_LOG", "1").lower() in ("0", "false", "no"):
        return None

    directory = log_dir or os.environ.get("LOCUS_LOG_DIR") or DEFAULT_LOG_DIR
    try:
        os.makedirs(directory, exist_ok=True)
        path = os.path.join(directory, datetime.now().strftime(_FILENAME))
        # errors="replace" because the pipeline prints arrows, ticks and
        # warning signs, and a console encoding that cannot represent them must
        # not raise in the middle of a frame.
        handle = open(path, "a", encoding="utf-8", errors="replace")
    except Exception as e:
        print(f"[run_log] could not open a log file: {e}")
        return None

    handle.write(f"\n{'=' * 70}\n=== run started {datetime.now():%Y-%m-%d %H:%M:%S} "
                 f"pid {os.getpid()}\n{'=' * 70}\n")
    handle.flush()

    sys.stdout = _Tee(sys.stdout, handle, stamp)
    sys.stderr = _Tee(sys.stderr, handle, stamp)
    _installed = True
    return path
