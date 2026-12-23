"""Check 6: cost and lag, with numbers.

CPU is measured with `getrusage` (user plus system seconds, wall time and peak memory), never guessed:
  * the ingest daemon writes one `rusage_samples` row every window (default 5 minutes) with the CPU it used in that window;
  * the parity job writes its own row each run (parity.py);
  * `Meter` wraps any one-off run (the cold ingest, a backup) and records it.

The budget (the numbers the soak is held to) is in BUDGET and in the README with the measurements that set it. Ingest lag is the
`ingest_lag` table (the time between a log's last write and the store having it, one sample per ingested file); p95 comes from it.
"""

from __future__ import annotations

import contextlib
import json
import os
import resource
import sqlite3
import time

# CPU seconds per wall-clock hour while idle-ish (the daemon scanning every 2 s, a few live sessions growing), the cold-ingest ceiling
# per gigabyte of raw log, the diff job's per-run ceiling, and the lag p95. Set from measurements (README, "Cost and lag").
BUDGET = {
    "ingest_cpu_s_per_hour": 120.0,
    "parity_cpu_s_per_run": 120.0,
    "lag_p95_s": 5.0,
    "clear_relink_s": 2.0,
}


# What the soak is steered to, below the budget it is held to (the owner's answer of 2026-12-06: the budget stays, event-driven ingest is how it is met).
# check 6 shows the target beside the budget; it passes on the budget.
TARGET = {
    "ingest_cpu_s_per_hour": 60.0,
    "lag_p95_s": 0.5,
}


def maxrss_kb() -> int:
    value = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return value // 1024 if os.uname().sysname == "Darwin" else value


@contextlib.contextmanager
def meter(conn: sqlite3.Connection | None, component: str, note: str | None = None, clock=time.time):
    """Record the CPU and wall time of the block as one `rusage_samples` row (when <conn> is given) and hand back the numbers."""
    start_wall, start = clock(), resource.getrusage(resource.RUSAGE_SELF)
    result: dict = {}
    try:
        yield result
    finally:
        end = resource.getrusage(resource.RUSAGE_SELF)
        result.update(user_s=end.ru_utime - start.ru_utime, sys_s=end.ru_stime - start.ru_stime, wall_s=clock() - start_wall, maxrss_kb=maxrss_kb())
        if conn is not None:
            conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, maxrss_kb, note) VALUES (?, ?, ?, ?, ?, ?, ?)",
                         (start_wall, component, result["user_s"], result["sys_s"], result["wall_s"], result["maxrss_kb"], note))


def total_cpu() -> tuple[float, float]:
    """(user, system) CPU of this process and of the children it has finished with (herdr, ps): what running the daemon costs the machine."""
    own, kids = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    return own.ru_utime + kids.ru_utime, own.ru_stime + kids.ru_stime


class Window:
    """The daemon's CPU, its own and its children's (the `herdr` and `ps` calls it makes), sampled every <seconds>."""

    def __init__(self, conn: sqlite3.Connection, component: str = "ingest", seconds: float = 300.0, clock=time.time):
        self.conn, self.component, self.seconds, self.clock = conn, component, seconds, clock
        self.reset()

    def reset(self) -> None:
        self.wall0, self.use0 = self.clock(), total_cpu()

    def tick(self, force: bool = False) -> bool:
        now = self.clock()
        if now - self.wall0 < self.seconds and not force:
            return False
        use = total_cpu()
        self.conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, maxrss_kb, note) VALUES (?, ?, ?, ?, ?, ?, 'window')",
                          (self.wall0, self.component, use[0] - self.use0[0], use[1] - self.use0[1], now - self.wall0, maxrss_kb()))
        self.reset()
        return True


def p95(values: list[float]) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(0.95 * (len(ordered) - 1))))]


def report(conn: sqlite3.Connection, since: float = 0.0) -> dict:
    """The numbers the scorecard quotes."""
    out: dict = {"components": {}}
    for row in conn.execute("SELECT component, COUNT(*) n, SUM(user_s + sys_s) cpu, SUM(wall_s) wall, MAX(maxrss_kb) rss, MAX(user_s + sys_s) worst "
                            "FROM rusage_samples WHERE at >= ? GROUP BY component", (since,)):
        out["components"][row["component"]] = {"samples": row["n"], "cpu_s": row["cpu"] or 0.0, "wall_s": row["wall"] or 0.0, "peak_rss_kb": row["rss"],
                                                "worst_sample_cpu_s": row["worst"] or 0.0,
                                                "cpu_s_per_hour": (row["cpu"] or 0.0) / (row["wall"] / 3600.0) if row["wall"] else None}
    lags = [r[0] for r in conn.execute("SELECT lag_s FROM ingest_lag WHERE at >= ?", (since,))]
    out["lag"] = {"samples": len(lags), "p95_s": p95(lags), "max_s": max(lags) if lags else None}
    out["budget"] = dict(BUDGET)
    return out


def gaps(conn: sqlite3.Connection, since: float, min_seconds: float = 300.0, until: float | None = None) -> dict:
    """The stretches when no ingest daemon ran, read from its own CPU windows: a daemon writes a `rusage_samples` row (note `window`) for every window it lived
    through, the last, partial one included when it stops cleanly, so the time between one window's end and the next one's start is time with no daemon.

    A daemon that was killed leaves no row for the window it was in (up to five minutes). Its successor records `crash_recovered` with the killed daemon's last
    heartbeat, and a gap that holds one starts there instead, so a crash is not made to look five minutes shorter than it was. A gap that holds none is a clean stop
    (a landing's restart, a shutdown, `kill -TERM`). The start-up of the next daemon is its first window's start, within a second of its process start.

    Returns the gaps longer than <min_seconds> in the period (<since> to <until>, default now), their total, and the share of the period the daemon was up."""
    until = time.time() if until is None else until
    windows = conn.execute("SELECT at, wall_s FROM rusage_samples WHERE component = 'ingest' AND note = 'window' AND at + wall_s >= ? AND at <= ? ORDER BY at",
                           (since, until)).fetchall()
    crashes = [(row["at"], json.loads(row["detail"] or "{}").get("last_heartbeat")) for row in
               conn.execute("SELECT at, detail FROM file_events WHERE kind = 'crash_recovered' AND at >= ? AND at <= ?", (since, until))]
    found: list[dict] = []
    for before, after in zip(windows, windows[1:]):
        start, end = before["at"] + before["wall_s"], after["at"]
        cause = "stop"
        for at, heartbeat in crashes:
            if start - 5 <= at <= end + 5:
                cause = "crash"
                if isinstance(heartbeat, (int, float)):
                    start = max(start, min(heartbeat, end))
        if end - start > min_seconds:
            found.append({"from": start, "to": end, "seconds": round(end - start, 1), "cause": cause})
    period = max(until - since, 1.0)
    down = sum(item["seconds"] for item in found)
    if windows:  # before the first window and after the last one there is nothing recorded to measure from, so they are not counted
        period = max(min(until, windows[-1]["at"] + windows[-1]["wall_s"]) - max(since, windows[0]["at"]), 1.0)
    return {"since": since, "until": until, "min_seconds": min_seconds, "gaps": found, "gap_count": len(found), "down_seconds": round(down, 1),
            "windows": len(windows), "up_share": round(max(0.0, 1.0 - down / period), 4)}
