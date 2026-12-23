"""The LaunchAgents, as text. This module prints; it never installs, loads, stops or starts anything.

Installing a LaunchAgent changes the machine outside git, so it follows the live-write rule: the exact commands and their targets are
shown, one `paused` line is appended, and nothing runs until the owner types `go` in the worker's tab. `plan()` returns the whole
change (what to stop first, files to write, commands to run, how to check it, how to undo it) so it can be shown and approved as one.

Two agents:
  com.conn.reader-store          the ingest daemon: RunAtLoad and KeepAlive, so it starts at login, restarts after a crash and, because the
                                 daemon exits when a landing changes its own code (daemon.py, restart-on-landing), after a landing too
  com.conn.reader-store-nightly  the nightly job at 03:30: the parity diff job, then a backup snapshot encrypted and staged, then the
                                 upload step (which stops with `drive_not_configured` until Google Drive for desktop is signed in)
The agents run the checkout this module is in. Land the branch on the checkout the agents should follow before installing, or the agents
follow a worktree that will be recycled (`describe` says so when it is run from one).

Without the agents the daemon can run in a restart loop (`daemon-loop.sh`, which keeps the daemon up while the machine stays on) and a nightly
loop, both started by hand with nohup, and neither survives a reboot. They hold the ingest lock. The daemon agent runs `run --wait`, which waits for the lock instead of exiting (an exit would make launchd start it again every ten seconds for
ever) and backs off after starts that fail at once; the plan stops the loops first all the same, and waits for the lock to be free. `ProcessType` is Standard (with `Nice` 10): launchd's
Background class throttles CPU and I/O, and under that class the hot-log lag p95 went from 0.254 s to 0.435 s and its worst from 0.27 s to 1.97 s in a lab (taskpolicy -c background).
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path
from xml.sax.saxutils import escape

HERE = Path(__file__).resolve().parent
STORE = HERE.parent
REPO = STORE.parent.parent.parent
DAEMON_LABEL = "com.conn.reader-store"
NIGHTLY_LABEL = "com.conn.reader-store-nightly"
TOOLS = ("herdr", "tasks-axi", "gpg", "age", "python3", "node")  # what the daemon and the nightly job start: Herdr's command line, the backlog reader, the backup's encryption


def agent_path(label: str) -> Path:
    return Path.home() / "Library" / "LaunchAgents" / f"{label}.plist"


def tool_dirs() -> str:
    """The PATH the agents get: the folder of each tool they start, then the system's. A LaunchAgent does not read a shell's start-up files, so `~/.local/bin`
    (where Herdr and tasks-axi live) is not on its PATH unless it is named here. A folder is named as the PATH finds it, never resolved through a symlink into a
    versioned folder (Homebrew's Cellar), which the next upgrade removes."""
    found = [os.path.dirname(shutil.which(tool)) for tool in TOOLS if shutil.which(tool)]  # not resolved: `/opt/homebrew/bin` outlives an upgrade, `.../Cellar/node/26.13.0/bin` does not
    return ":".join(dict.fromkeys([*found, str(Path.home() / ".local" / "bin"), "/usr/bin", "/bin", "/usr/sbin", "/sbin"]))


def python_path(python: str | None = None) -> str:
    """The interpreter the agents run. `python3` on the PATH when it is the interpreter running this (brew keeps that name pointing at the current Python, so
    an upgrade does not break the plist); else the one running this. A name resolved to a versioned folder (`.../Cellar/python@3.15/3.15.2/...`) would stop
    existing at the next patch release."""
    if python:
        return python
    named = shutil.which("python3")
    if named and os.path.realpath(named) == os.path.realpath(sys.executable):
        return named
    return sys.executable


def plist(label: str, arguments: list[str], log: Path, *, keep_alive: bool, calendar: tuple[int, int] | None = None, store_dir: Path | None = None,
          checkout: Path | None = None) -> str:
    program = "".join(f"\n    <string>{escape(a)}</string>" for a in arguments)
    when = f"\n  <key>StartCalendarInterval</key>\n  <dict><key>Hour</key><integer>{calendar[0]}</integer><key>Minute</key><integer>{calendar[1]}</integer></dict>" if calendar else ""
    alive = "\n  <key>KeepAlive</key><true/>\n  <key>RunAtLoad</key><true/>\n  <key>ThrottleInterval</key><integer>10</integer>" if keep_alive else ""
    extra = f"\n    <key>CONN_READER_STORE_DIR</key><string>{escape(str(store_dir))}</string>" if store_dir else ""
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{label}</string>
  <key>ProgramArguments</key>
  <array>{program}
  </array>
  <key>WorkingDirectory</key><string>{escape(str(checkout or REPO))}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>{escape(tool_dirs())}</string>{extra}
  </dict>{alive}{when}
  <key>ProcessType</key><string>Standard</string>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>{escape(str(log))}</string>
  <key>StandardErrorPath</key><string>{escape(str(log))}</string>
</dict>
</plist>
"""


def is_worktree(checkout: Path) -> bool:
    """A linked git worktree has a `.git` file (pointing at the real folder); a primary checkout has a `.git` folder."""
    return (Path(checkout) / ".git").is_file()


def nightly_loop_command(store_dir: Path, python: str, script: str) -> str:
    """The hand-started nightly loop, as it was started before the agents: run at 03:30 local time once a day, from the checkout."""
    return ("nohup bash -c 'if [ \"$(date +%H%M)\" -ge 0330 ]; then last=$(date +%F); else last=; fi; while true; do d=$(date +%F); "
            "if [ \"$d\" != \"$last\" ] && [ \"$(date +%H%M)\" -ge 0330 ]; then nice -n 10 " + python + " " + script + " nightly >> "
            + str(store_dir / "logs" / "nightly.log") + " 2>&1; last=$d; fi; sleep 60; done' > /dev/null 2>&1 < /dev/null & echo $! > "
            + str(store_dir / "nightly-loop.pid"))


def plan(store_dir: Path, python: str | None = None, checkout: Path | None = None) -> dict:
    python = python_path(python)
    checkout = Path(checkout) if checkout else REPO
    script = str(STORE / "reader_store.py")
    logs = store_dir / "logs"
    uid = os.getuid()
    daemon_loop = store_dir / "daemon-loop.sh"
    files = {
        agent_path(DAEMON_LABEL): plist(DAEMON_LABEL, [python, script, "run", "--wait"], logs / "daemon.log", keep_alive=True, checkout=checkout),
        agent_path(NIGHTLY_LABEL): plist(NIGHTLY_LABEL, [python, script, "nightly"], logs / "nightly.log", keep_alive=False, calendar=(3, 30), checkout=checkout),
    }
    lock = store_dir / "ingest.lock"
    before = [
        f'kill "$(cat "{store_dir / "daemon-loop.pid"}")"        # the restart loop first, so it cannot start another daemon',
        f'kill "$(cat "{lock}")"        # the daemon it ran: it finishes its tick, writes `stopped` and exits',
        f'until [ ! -s "{lock}" ]; do sleep 1; done        # the lock file is empty once nobody holds the lock',
        f'kill "$(cat "{store_dir / "nightly-loop.pid"}")"        # the hand-started nightly loop',
    ]
    commands = [f'launchctl bootstrap gui/{uid} "{path}"' for path in files]
    verify = [
        f"launchctl print gui/{uid}/{DAEMON_LABEL} | grep -E 'state|pid|runs|last exit'",
        f"{python} {script} status        # heartbeat.age_s under 15, status ok, and heartbeat.pid is the pid launchctl printed",
        f"launchctl print gui/{uid}/{NIGHTLY_LABEL} | grep -E 'state|run interval|calendar'",
    ]
    reboot_test = [
        f"{python} {script} status        # after a reboot and a login: no command was typed to start anything",
        f"sysctl -n kern.boottime        # the boot time, to read against the daemon's first window below",
        f"{python} {script} gaps --since <the epoch time you rebooted at> --min-seconds 5        # the gap: it ends at the first window of the new daemon",
        f"ps -o lstart= -p <heartbeat.pid from status>        # when the new daemon started: it must be within 60 s of the login",
    ]
    kill_test = [
        f'kill -9 "$(cat "{lock}")"        # a crash, on purpose: launchd starts the job again after 10 s',
        f"{python} {script} status        # within 30 s: a new heartbeat.pid, status ok",
        f"{python} {script} gaps --since <the epoch time you killed it at> --min-seconds 5        # the gap, cause crash",
    ]
    undo = [f'launchctl bootout gui/{uid}/{DAEMON_LABEL}', f'launchctl bootout gui/{uid}/{NIGHTLY_LABEL}',
            *(f'mv "{path}" "{path}.disabled"' for path in files)]
    back = [f'nohup bash "{daemon_loop}" > /dev/null 2>&1 < /dev/null & echo $! > "{store_dir / "daemon-loop.pid"}"        # the restart loop, if its script is still there'
            if daemon_loop.exists() else f"# the restart loop's script ({daemon_loop}) is not there: start the daemon by hand with `nohup nice -n 10 {python} {script} run &`",
            nightly_loop_command(store_dir, python, script)]
    return {"files": files, "commands": commands, "before": before, "verify": verify, "reboot_test": reboot_test, "kill_test": kill_test, "undo": undo, "back": back,
            "logs": str(logs), "checkout": str(checkout), "worktree": is_worktree(checkout), "python": python, "lock": str(lock)}


def holder_note(store_dir: Path) -> str:
    """Who holds the ingest lock now, as the lock file says (read only)."""
    try:
        text = (store_dir / "ingest.lock").read_text(encoding="utf-8").strip()
    except OSError:
        text = ""
    return f"the ingest daemon runs now as pid {text}" if text.isdigit() else "no ingest daemon holds the lock now"


def describe(store_dir: Path, checkout: Path | None = None) -> str:
    data = plan(store_dir, checkout=checkout)
    lines = ["LIVE WRITE - nothing below has been run.", f"Checkout the agents will run: {data['checkout']}", f"Python: {data['python']}", f"Today: {holder_note(store_dir)}"]
    if data["worktree"]:
        lines += ["", "WARNING: that checkout is a linked git worktree. The agents would follow it and fail when it is recycled. Run this command from the primary checkout,",
                  "on the branch that holds this code, and install from that output."]
    lines += ["", "1. Stop what runs now by hand (the lock must be free before step 3, or the agent exits at once and launchd retries every 10 s):",
              *("   " + c for c in data["before"]), "", "2. Write these files:"]
    for path, text in data["files"].items():
        lines += [f"   {path}", "   ---", *("   " + row for row in text.splitlines()), "   ---"]
    lines += ["", "3. Then run:", *("   " + c for c in data["commands"]), "", "4. Check it (the daemon agent starts at once):", *("   " + c for c in data["verify"]),
              "", "5. The tests that decide it (restart within 60 s of a login; a crash restarts in about 10 s):", "   after a reboot and a login:", *("   " + c for c in data["reboot_test"]),
              "   a crash:", *("   " + c for c in data["kill_test"]),
              "", "To undo (moves the files aside, never deletes; the store file is kept: it holds sessions whose logs are gone):", *("   " + u for u in data["undo"]),
              "To go back to the hand-started loops after that:", *("   " + b for b in data["back"])]
    return "\n".join(lines) + "\n"
