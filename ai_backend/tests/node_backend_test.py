"""Runs the Node backend suites, so one command covers the whole project.

The AI pipeline is Python and the API is Node, and until now only the Python
half had tests. The Node suites under `web_app/backend/tests/` cover the
features that live entirely on that side:

    outdoor_test.js   Core FE-12, FE-13, FE-15 -- outdoor item tracking
    routine_test.js   Core FE-11, FE-15, Supporting B FE-1/FE-2

This file exists so `run_all.py` reports a single honest total instead of
leaving a second command for somebody to remember. Each Node assertion is
folded into this suite's count, and a Node failure fails this suite.

ponytail: no cross-language test harness. `node --test` already prints a TAP
summary; this reads it. Node is invoked with explicit file paths rather than
the directory form, which this environment resolves as a module and refuses.

    py -3.11 ai_backend/tests/node_backend_test.py
"""
import glob
import os
import re
import subprocess
import sys

BACKEND = r'C:\Users\dell\Desktop\LOCUS\web_app\backend'
TESTS = os.path.join(BACKEND, 'tests')

PASS = FAIL = 0


def check(label, cond, detail=""):
    global PASS, FAIL
    print(f"  {'PASS' if cond else '*** FAIL ***'}  {label}"
          + (f" -> {detail}" if detail else ""))
    if cond:
        PASS += 1
    else:
        FAIL += 1


suites = sorted(glob.glob(os.path.join(TESTS, '*_test.js')))

if not suites:
    print("  SKIPPED  no Node suites found at", TESTS)
    print("\n0 passed, 0 failed")
    sys.exit(0)

print(f"the Node backend suites ({len(suites)} found)")

rel = [os.path.relpath(s, BACKEND).replace('\\', '/') for s in suites]

try:
    proc = subprocess.run(['node', '--test', *rel],
                          cwd=BACKEND, capture_output=True, text=True, timeout=300)
except FileNotFoundError:
    print("  SKIPPED  node is not on PATH")
    print("\n0 passed, 0 failed")
    sys.exit(0)
except subprocess.TimeoutExpired:
    check("the Node suites finish", False, "timed out after 300s")
    print(f"\n{PASS} passed, {FAIL} failed")
    sys.exit(1)

out = (proc.stdout or "") + (proc.stderr or "")

n_pass = int((re.search(r'^# pass (\d+)', out, re.M) or [0, 0])[1])
n_fail = int((re.search(r'^# fail (\d+)', out, re.M) or [0, 0])[1])

check("every suite was loaded", 'Cannot find module' not in out,
      "a missing require reports as a suite failure, not a missing test")
check(f"node --test over {len(rel)} file(s) ({n_pass} passed, {n_fail} failed)",
      proc.returncode == 0 and n_pass > 0 and n_fail == 0,
      ', '.join(rel))

PASS += n_pass
FAIL += n_fail

if n_fail or proc.returncode != 0:
    for line in out.splitlines():
        if line.startswith('not ok') or 'AssertionError' in line:
            print(f"           {line.strip()[:150]}")

print(f"\n{PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
