"""How long a supervised start waits before it tries, after starts that failed at once. Standard library only: `reader_store.py` uses it before it imports the rest of the
package, so a landing that does not import is backed off too.

launchd starts a job that exited again every ThrottleInterval (10 s) for ever, and a start that fails at once (a landing that does not import, a refused upgrade) costs 0.15 to
0.25 CPU-s and a traceback in the log each time. The delay is 5 s doubled for every failure in a row (up to 5 minutes, `RSTORE_BACKOFF_CAP_S` shortens it for a lab), counted from
the last failure; a run that lasted 30 s or more clears it. The state is one small file in the store's `logs` folder.
"""

from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path

DEFAULT_STORE = Path.home() / ".config" / "conn-transcript-reader" / "store"


class StartBackoff:
    QUICK_S = 30.0
    BASE_S = 5.0
    FORGET_S = 3600.0

    def __init__(self, path: Path, clock=time.time):
        self.path, self.clock = Path(path), clock

    @property
    def cap(self) -> float:
        try:
            return float(os.environ.get("RSTORE_BACKOFF_CAP_S", "300"))
        except ValueError:
            return 300.0

    def read(self) -> dict:
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError):
            return {}

    def write(self, data: dict) -> None:
        try:
            self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            self.path.write_text(json.dumps(data), encoding="utf-8")
            os.chmod(self.path, 0o600)
        except OSError:
            pass  # a backoff that cannot be kept is no backoff: the start goes on

    def delay(self) -> float:
        data, now = self.read(), self.clock()
        quick, at = int(data.get("quick") or 0), float(data.get("at") or 0)
        if quick <= 0 or now - at > self.FORGET_S or at > now + 60:
            return 0.0
        return max(0.0, min(self.cap, self.BASE_S * 2 ** (quick - 1)) - (now - at))

    def ended(self, ran_seconds: float, failed: bool) -> None:
        if ran_seconds >= self.QUICK_S:
            self.write({"quick": 0, "at": self.clock()})
        elif failed:
            self.write({"quick": int(self.read().get("quick") or 0) + 1, "at": self.clock()})


def store_folder(env=None) -> Path:
    env = os.environ if env is None else env
    named = env.get("CONN_READER_STORE_DIR")
    return Path(named).expanduser() if named else DEFAULT_STORE


def failed_import(argv: list[str], error: BaseException, *, sleep=time.sleep, clock=time.time, env=None) -> None:
    """`run --wait` could not import the package (a landing that does not import): count the failure, wait what the failures in a row ask for, and let the caller exit. Anything
    other than `run --wait` is left alone: a person at a terminal wants the traceback now."""
    if argv[:1] != ["run"] or "--wait" not in argv:
        return
    backoff = StartBackoff(store_folder(env) / "logs" / "run-backoff.json", clock)
    backoff.ended(0.0, True)
    wait = backoff.delay()
    print(f"the start failed at once ({type(error).__name__}: {error}): waiting {wait:.0f} s before the next try", file=sys.stderr, flush=True)
    if wait > 0:
        sleep(wait)
