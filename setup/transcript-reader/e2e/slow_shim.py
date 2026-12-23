#!/usr/bin/env python3
"""Runs reader.py as the reader's server starts it (`python3 -I reader.py worker`), in a world where every stat of a file costs a little time,
as it does on a machine that is far busier than it has cores (load 17 to 30 on 10 cores, 2026-11-25, when the owner's reader stood still for
87 minutes: a rebuild that takes 45 s alone took over a minute and the server ended it each time). A build still moves, only slowly: it is not the build
that is stuck on a file that never opens (hang_shim.py). Any other command is run as it is. Used only by
slow-build-check.js; the owner's reader never runs through it.

The cost per call is the number of milliseconds in <LAB_SLOW_DIR>/slow-ms (a check writes it to make a busy machine, and 0 to end it); it is
read again twice a second, so a worker that is already running takes the change.
"""

import os
import runpy
import sys
import threading
import time

args = sys.argv[1:]
real_python = os.environ["LAB_REAL_PYTHON"]
rest = args[1:] if args[:1] == ["-I"] else args
if not rest or not rest[0].endswith("reader.py"):
    os.execv(real_python, [real_python, *args])

control = os.path.join(os.environ["LAB_SLOW_DIR"], "slow-ms")
delay = [0.0]


def watch():
    while True:
        try:
            with open(control, encoding="utf-8") as handle:
                text = handle.read().strip()
            delay[0] = max(0.0, float(text or 0)) / 1000
        except (OSError, ValueError):
            delay[0] = 0.0
        time.sleep(0.5)


threading.Thread(target=watch, daemon=True).start()


def slowed(call):
    def slow(*a, **k):
        if delay[0]:
            time.sleep(delay[0])
        return call(*a, **k)
    return slow


os.stat = slowed(os.stat)
os.lstat = slowed(os.lstat)
reader = rest[0]
sys.argv = [reader, *rest[1:]]
runpy.run_path(reader, run_name="__main__")
