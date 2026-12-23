#!/usr/bin/env python3
"""The lab gates of S2b (README, "Open asks in the store"): how long an ask takes to reach the feed Conn reads, and how long a mark takes to reach the phone's path.

Not a unit test (the name keeps it out of discovery): it runs the real daemon loop on a made-up home for a few minutes of wall time.

  python3 setup/transcript-reader/store/tests/asks_gate.py [--trials 40] [--hot 0.25] [--sweep 30] [--tick 0.5] [--out FILE]   (no option: the daemon's own defaults)

  ask visible   the person's message is written and ingested, then (1.3 seconds later, so a later pass takes it) the reply that asks is appended to the same log, after a quiet spell:
                the reply rewrites the turn the message opened, and no other session writes in between (the shape the third check of the branch found missed, MF1). The clock starts
                when the append returns and stops when `open-asks.json` first holds the ask. Conn reads that file every second, so what a person waits is this plus at most 1 second
                (the read is a few milliseconds; the app's own check measures it).
  in one write  the message and the reply land in the same write, so the turn is new to the pass that takes them (the shape this gate had before the third check).
  after a burst the same as "ask visible", when the conversation changed 50 ms before (a reply that ends a burst of work is the common shape): the daemon derives a conversation at
                most every `asks_min_interval_s` (1 s), so at a fast scan the ask can wait up to a second more.
  mark readable a mark is dropped in the spool as Conn does; the clock stops when the Node API's own reader (storeapi/store.js, a separate process, polling every 50 ms
                the way the phone's route reads) first sees it in `v1_marks`.

The cadence of the loop decides the first number: the daemon's defaults (the event-driven ingest of S1-close: a hot pass every 0.25 second over the logs written lately, a whole sweep every
30 seconds) give well under a second; `--hot 3 --sweep 3` reproduces the older loop's 3-second scan. The gate is at most 3 seconds, so both are printed, the loop's settings with them. Nothing real is read: the logs, the store and
the Herdr stand-in are all made up, in a temporary folder.
"""

from __future__ import annotations

import argparse
import json
import random
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from lab import Lab  # noqa: E402
from rstore import config, daemon, db, marks  # noqa: E402

STOREAPI = HERE.parent.parent / "storeapi"
KEY = "demo\x1fw1:p1\x1fturn-gate"


def percentile(values: list[float], fraction: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * fraction))]


def wait_for(check, timeout: float, step: float = 0.01):
    end = time.time() + timeout
    while time.time() < end:
        value = check()
        if value:
            return value
        time.sleep(step)
    return None


def run(trials: int, hot: float | None, sweep: float | None, tick: float | None) -> dict:
    home = synth.make_home()
    root = Path(tempfile.mkdtemp(prefix="asks-gate-"))
    where = config.paths(root)
    sid = synth.sid(1)
    path = synth.claude_path(home, sid)
    synth.write_jsonl(path, [synth.c_user("Start on the change", time.time()), synth.c_say("Working on it.", time.time() + 0.01)])
    chosen = {name: value for name, value in (('hot_scan_seconds', hot), ('sweep_seconds', sweep), ('identity_poll_seconds', tick)) if value is not None}   # what is not named is the daemon's own default
    settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, asks_enabled=True, asks_sweep_ms_per_tick=0.0, **chosen)
    scan = settings.hot_scan_seconds
    seed = db.connect(where.db)   # the pane the ask is on (a row the identity engine would write): put in before the daemon starts, which owns the database from then on
    seed.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (sid, time.time()))
    seed.close()
    lab = Lab(home)   # a stand-in Herdr with no sessions: the machine's own is never asked
    running: dict = {}

    def loop() -> None:   # the daemon is made in the thread that runs it: its connection is that thread's
        running["d"] = daemon.Daemon(where, settings, home, client=lab.client(), proc_start=lab.proc_start, alive=lab.alive, subscribe=False)
        running["d"].run()

    thread = threading.Thread(target=loop, daemon=True)
    thread.start()
    feed = where.open_asks
    ask_times: list[float] = []
    # The marks reader: the Node API's own StoreReader in another process, polling the way the phone's route does.
    reader = subprocess.Popen(
        ["node", "-e", f"""
const {{ StoreReader }} = require({json.dumps(str(STOREAPI / 'store.js'))});
const store = new StoreReader({{ dir: {json.dumps(str(root))} }});
const seen = new Map();
process.stdin.on('data', () => {{}});
setInterval(() => {{
  let marks = [];
  try {{ marks = store.askMarks(); }} catch (error) {{ return; }}
  for (const mark of marks) {{ const k = mark.key + '|' + mark.at; if (!seen.has(k)) {{ seen.set(k, 1); console.log(JSON.stringify({{ key: mark.key, at: mark.at, state: mark.state, seen: Date.now() / 1000 }})); }} }}
}}, 50);
"""], stdout=subprocess.PIPE, text=True, bufsize=1)
    lines: list[dict] = []
    threading.Thread(target=lambda: [lines.append(json.loads(line)) for line in reader.stdout], daemon=True).start()
    try:
        assert wait_for(lambda: feed.exists(), 20), "the daemon never wrote the feed"
        quiet = lambda: time.sleep(random.uniform(settings.asks_min_interval_s + 0.05, settings.asks_min_interval_s + max(0.4, scan)))   # quiet for longer than the derivation spacing (the first change after a quiet spell), at a random phase against the scan
        for n in range(trials):
            question = f"Which of option {n} or option {n + 1} do you want?"
            marker = f"option {n} or option {n + 1}"
            synth.append_jsonl(path, [synth.c_user(f"Round {n}", time.time())])   # the message: a new turn, ingested and derived by a pass of its own
            time.sleep(settings.asks_min_interval_s + 0.3)
            synth.append_jsonl(path, [synth.c_say(question, time.time())])   # the reply that asks: the same turn, rewritten by a later pass
            wrote = time.time()
            found = wait_for(lambda: marker in feed.read_text(encoding="utf-8") if feed.exists() else False, 8, step=0.005)
            if found:
                ask_times.append(time.time() - wrote)
            quiet()
        one_write_times: list[float] = []   # the message and the reply in one write: a turn the pass has not seen yet
        for n in range(trials):
            marker = f"write {n} or write {n + 1}"
            stamp = time.time()
            synth.append_jsonl(path, [synth.c_user(f"Write {n}", stamp), synth.c_say(f"Which of {marker} do you want?", stamp + 0.01)])
            wrote = time.time()
            if wait_for(lambda: marker in feed.read_text(encoding="utf-8") if feed.exists() else False, 8, step=0.005):
                one_write_times.append(time.time() - wrote)
            quiet()
        burst_times: list[float] = []   # the common shape: a reply that ends a burst of work, the conversation changing every scan until then
        for n in range(trials):
            stamp = time.time()
            synth.append_jsonl(path, [synth.c_user(f"Burst {n}", stamp), synth.c_say("Working on it.", stamp + 0.01)])
            time.sleep(0.05)
            marker = f"burst {n} or burst {n + 1}"
            synth.append_jsonl(path, [synth.c_user(f"Burst {n} again", time.time()), synth.c_say(f"Which of {marker} do you want?", time.time() + 0.01)])
            wrote = time.time()
            if wait_for(lambda: marker in feed.read_text(encoding="utf-8") if feed.exists() else False, 15, step=0.005):
                burst_times.append(time.time() - wrote)
            quiet()
        mark_times: list[float] = []
        for n in range(trials):
            at = time.time()
            marks.write_spool(where.marks_spool, "ask_read", KEY + str(n), "read", at, "mac")
            seen = wait_for(lambda: next((line for line in lines if line["key"] == KEY + str(n)), None), 15, step=0.005)
            if seen:
                mark_times.append(seen["seen"] - at)
            time.sleep(0.1)
    finally:
        if "d" in running:
            running["d"].stop()
        thread.join(timeout=10)
        reader.terminate()
        lab.close()

    def figures(values: list[float]) -> dict:
        return {"n": len(values), "median_s": round(statistics.median(values), 3), "p95_s": round(percentile(values, 0.95), 3), "max_s": round(max(values), 3)} if values else {"n": 0}

    return {"settings": {"hot_scan_seconds": settings.hot_scan_seconds, "sweep_seconds": settings.sweep_seconds, "identity_poll_seconds": settings.identity_poll_seconds}, "trials": trials, "ask_visible_in_feed": figures(ask_times), "ask_visible_in_one_write": figures(one_write_times), "ask_visible_after_a_burst": figures(burst_times), "mark_readable_on_the_phone_path": figures(mark_times),
            "conn_beat_s": 1.0, "gate": {"ask_p95_s": 3.0, "mark_s": 5.0}}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--trials", type=int, default=40)
    parser.add_argument("--hot", type=float, help="the daemon's hot_scan_seconds (default: the daemon's own)")
    parser.add_argument("--sweep", type=float, help="the daemon's sweep_seconds (default: the daemon's own)")
    parser.add_argument("--tick", type=float, help="the daemon's identity_poll_seconds, its wake (default: the daemon's own)")
    parser.add_argument("--out", help="write the result here as JSON")
    args = parser.parse_args()
    result = run(args.trials, args.hot, args.sweep, args.tick)
    text = json.dumps(result, indent=2)
    print(text)
    if args.out:
        Path(args.out).write_text(text + "\n", encoding="utf-8")
    ask, write, burst, mark = result["ask_visible_in_feed"], result["ask_visible_in_one_write"], result["ask_visible_after_a_burst"], result["mark_readable_on_the_phone_path"]
    ok = (all(shape.get("n") == args.trials for shape in (ask, write, burst, mark))
          and max(ask["p95_s"], write["p95_s"], burst["p95_s"]) + result["conn_beat_s"] <= result["gate"]["ask_p95_s"] and mark["max_s"] <= result["gate"]["mark_s"])
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
