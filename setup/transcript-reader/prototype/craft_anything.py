"""Craft Anything builds in the reader: which sessions are one, what to call them, and the app's own stage lines.

Craft Anything (the Mac app that builds an app from a request) runs Claude Code for each build and keeps its own files in the project
folder: `craft.json` (the project's name, status, checks and `agent_session`, the Claude Code session that builds it) and
`build-activity.log` (the app's stage and check lines, one per line, with UTC clock times). The builder's session is an ordinary Claude
Code log, which the reader already parses; what it lacks is a Herdr pane, so nothing lists it and nothing names it. This module reads the
two project files, read only, and answers three questions without any page code in it (test_craft_anything.py):

  * Which sessions are Craft Anything's? `find_projects` looks in the folders `roots()` names for `craft.json` files that name a session,
    and `project_for` tells whether one session is a project's (its working folder, or that folder's parent, holds a `craft.json` whose
    `agent_session` is one of the conversation's session ids).
  * What are they called? The conversation's home is `HOME_ID` and its `where` is the project's name, so the page says
    "Craft Anything · simple-gardenplan" (`display_name`) where it said "Main · 7d835d94".
  * What did the app do meanwhile? `app_lines` reads `build-activity.log` (and the checks of `craft.json`) as short timed lines, and
    `attach_app_lines` puts each on the turn it happened in. The transcript does not carry them: the app writes them itself (Study,
    Build, Check, a round's result, a question for you, an address the app can be tried at).

Nothing here writes, and nothing here is secret: the app scrubs its own log, and the lines are clipped. The files are read through the
ordinary file calls, so the page build's recording (build_cache.recording) sees them and builds the conversation again when one changes.
"""

from __future__ import annotations

import bisect
import calendar
import json
import os
import re
import stat
import time
from pathlib import Path

HOME_ID = "craft-anything"  # the home a Craft Anything conversation is listed under (the page names it HOME_NAME)
HOME_NAME = "Craft Anything"
PROJECT_FILE = "craft.json"
LOG_FILE = "build-activity.log"
ROOTS_ENV = "CONN_READER_CRAFT_ROOTS"  # folders to look in, separated like PATH; "off" looks nowhere. Default: ~/workspace
MAX_JSON = 256 * 1024  # a craft.json larger than this is not read
MAX_LOG = 2 * 1024 * 1024  # of build-activity.log only the newest this many bytes are read
SCAN_DEPTH = 2  # a root is a project, or holds projects, or holds folders that hold projects
RECENT_DAYS = 14  # a project untouched for this long is not listed on its own (listing it by hand still works)
MAX_PROJECTS = 20  # at most this many projects are listed on their own at once, the newest first
SCAN_TTL = 15.0  # seconds a look at the folders is kept, so a burst of rebuilds looks once
MAX_LINES = 400  # the newest lines kept for one project
RUN_LEAD = 120  # a run's lines belong to the first turn that began within this many seconds after the run started
LINE_CHARS = 400
NAME_CHARS = 80
SKIPPED = frozenset({"node_modules", "build", "dist", "target", "Pods", "DerivedData", "venv"})

SESSION_ID = re.compile(r"^[0-9A-Za-z][0-9A-Za-z._-]{5,127}$")
RUN_HEADER = re.compile(r"^---\s+Craft Anything\b.*?\ba run started (\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)\s*UTC\s+---\s*$")
LINE = re.compile(r"^(\d\d):(\d\d):(\d\d)\s+(\S+)\s?(.*)$")
LOCAL_ADDRESS = re.compile(r"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|[A-Za-z0-9-]+\.local)(?::\d+)?(?:/[^\s)\]>\"']*)?", re.I)
# Lines of the app's that say nothing the turn does not: its note that it asked Claude Code, and the builder's checklist update (the transcript has the call).
QUIET = re.compile(r"^(?:Asking Claude Code|Updated its checklist)\b", re.I)
ASKING = re.compile(r"^Waiting for your answer\b", re.I)
CHECKING = re.compile(r"\bcheck(?:s|ed|ing)?\b|^Ready\b", re.I)
FAILING = re.compile(r"\b(?:fail(?:s|ed|ing|ure)?|did not pass|not pass(?:ing)?|broken)\b", re.I)


# ------------------------------------------------------------------------------------------------ the project's file

def clean(value: object, limit: int) -> str:
    """One line of printable text, clipped: what a name or a line of the app's is cut to before it goes in a page."""
    text = re.sub(r"\s+", " ", re.sub(r"[\x00-\x1f\x7f  ]+", " ", value if isinstance(value, str) else "")).strip()
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def read_project(folder: str | os.PathLike) -> dict | None:
    """What `<folder>/craft.json` says of its project, or None when the folder holds no craft.json this module reads (a link, a file over
    MAX_JSON, not JSON, not an object). `agent_session` is None until the app has started a builder session."""
    path = Path(folder) / PROJECT_FILE
    try:
        info = os.lstat(path)
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_JSON:
            return None
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None
    session = data.get("agent_session")
    session = session.strip().lower() if isinstance(session, str) and SESSION_ID.match(session.strip()) else None
    updated = data.get("updated_ms")
    seconds = updated / 1000 if isinstance(updated, (int, float)) and not isinstance(updated, bool) and updated > 0 else info.st_mtime
    checks = []
    for check in data.get("checks") if isinstance(data.get("checks"), list) else []:
        if not isinstance(check, dict):
            continue
        at = check.get("at_ms")
        round_ = check.get("round")
        checks.append({"at": at / 1000 if isinstance(at, (int, float)) and not isinstance(at, bool) and at > 0 else None,
                       "round": round_ if isinstance(round_, int) and not isinstance(round_, bool) else None,
                       "name": clean(check.get("check"), 60), "passed": check.get("passed") is True, "note": clean(check.get("note"), 160)})
    return {"folder": Path(folder), "name": clean(data.get("name"), NAME_CHARS).replace("/", "-") or Path(folder).name,
            "agent_session": session, "status": clean(data.get("status"), 40), "updated": seconds, "checks": checks[-40:]}


def project_for(cwd: str, ids: list[str]) -> dict | None:
    """The project whose builder session is one of <ids> (a conversation's session ids), found from the session's working folder: the
    folder itself, else its parent (an app kept in a folder under the project's, `app_in_root` false). None for any other session."""
    if not cwd or not ids:
        return None
    wanted = {value.lower() for value in ids}
    folder = Path(cwd)
    for candidate in (folder, folder.parent):
        project = read_project(candidate)
        if project and project["agent_session"] in wanted:
            return project
    return None


def display_name(project_name: str) -> str:
    """What a project is called in a list: "Craft Anything · simple-gardenplan"."""
    return f"{HOME_NAME} · {project_name}" if project_name else HOME_NAME


# ---------------------------------------------------------------------------------------------------- finding them

def roots() -> list[Path]:
    """The folders to look in for projects: CONN_READER_CRAFT_ROOTS (separated like PATH), else the owner's workspace (~/workspace, the
    folder the hosted copy reads the owner's own sessions from). "off" (or "0", "none") looks nowhere."""
    named = os.environ.get(ROOTS_ENV, "").strip()
    if named.lower() in ("off", "0", "none", "false"):
        return []
    if named:
        return [Path(part).expanduser() for part in named.split(os.pathsep) if part.strip()]
    return [Path.home() / "workspace"]


_SEEN: dict[tuple, tuple[float, list[dict]]] = {}


def forget() -> None:
    """Look at the folders again at the next ask (the worker does this before each request, as it forgets the logs it listed)."""
    _SEEN.clear()


def _folders(root: Path, depth: int):
    """<root> and the folders below it down to <depth> levels, without hidden ones and the ones a build leaves behind."""
    yield root
    if depth <= 0:
        return
    try:
        names = sorted(entry.name for entry in os.scandir(root) if entry.is_dir(follow_symlinks=False))
    except OSError:
        return
    for name in names:
        if name.startswith(".") or name in SKIPPED:
            continue
        yield from _folders(root / name, depth - 1)


def find_projects(now: float | None = None, recent_days: float = RECENT_DAYS, limit: int = MAX_PROJECTS) -> list[dict]:
    """The projects under `roots()` whose craft.json names a builder session and was touched in the last <recent_days>, newest first, at
    most <limit>. A project folder is looked at once however it is reached."""
    where = tuple(str(root) for root in roots())
    now = time.time() if now is None else now
    kept = _SEEN.get(where)
    if kept and time.monotonic() - kept[0] < SCAN_TTL:
        found = kept[1]
    else:
        found, folders = [], set()
        for root in roots():
            for folder in _folders(root, SCAN_DEPTH):
                if folder in folders:
                    continue
                folders.add(folder)
                project = read_project(folder) if (folder / PROJECT_FILE).is_file() else None
                if project and project["agent_session"]:
                    found.append(project)
        found.sort(key=lambda project: project["updated"], reverse=True)
        _SEEN[where] = (time.monotonic(), found)
    return [project for project in found if now - project["updated"] <= recent_days * 86400][:limit]


# ------------------------------------------------------------------------------------------- the app's own lines

def kind_of(tag: str, text: str) -> str | None:
    """What a line of the log is for the page: "stage" (where the app is), "check" and "fail" (a check ran, and its result), "ask" (it waits for
    an answer from you), "preview" (an address the app can be tried at), "error", "note"; None for a line the turn already shows."""
    tag = tag.lower()
    if tag not in ("stage", "note", "error"):
        return None  # start, done, said, out: the builder's own calls and words, which the transcript holds in full; FAIL: a failed call, which its step shows
    if tag == "note" and QUIET.match(text):
        return None
    if tag == "error":
        return "error"
    if ASKING.match(text):
        return "ask"
    if LOCAL_ADDRESS.search(text):
        return "preview"
    if CHECKING.search(text):
        return "fail" if FAILING.search(text) and not re.search(r"\b(?:all|every)\b.*\bpass", text, re.I) else "check"
    return "stage" if tag == "stage" else "note"


def read_log(path: Path) -> list[dict]:
    """The lines of one build-activity.log as {"at", "k", "t", "run"}, oldest first; "run" is when the run the line is in started.

    A run starts with a header that dates it (`--- Craft Anything 0.6.1: a run started 2026-11-26 01:41:39 UTC ---`) and is one builder turn
    with what the app does around it; a line carries only its UTC clock time, so its day is the run's, and the next one when the clock goes
    back over midnight. A line before the first header (the log was cut at its start) has no day and is left out. A line of the same time
    and words as the one before it is one line."""
    try:
        info = os.lstat(path)
        if not stat.S_ISREG(info.st_mode):
            return []
        with open(path, "rb") as handle:
            if info.st_size > MAX_LOG:
                handle.seek(info.st_size - MAX_LOG)
            data = handle.read(MAX_LOG)
    except OSError:
        return []
    out: list[dict] = []
    day = None  # epoch seconds of the run's date at 00:00:00 UTC
    run = None  # epoch seconds the run began
    last = None  # seconds into the day of the line before
    for raw in data.decode("utf-8", "replace").splitlines():
        header = RUN_HEADER.match(raw.strip())
        if header:
            year, month, date, hour, minute, second = (int(part) for part in header.groups())
            day, last = calendar.timegm((year, month, date, 0, 0, 0)), hour * 3600 + minute * 60 + second
            run = day + last
            continue
        line = LINE.match(raw)
        if not line or day is None:
            continue
        hour, minute, second = int(line[1]), int(line[2]), int(line[3])
        into = hour * 3600 + minute * 60 + second
        if last is not None and into < last - 43200:
            day += 86400  # the clock went back over midnight
        last = into
        text = clean(line[5], LINE_CHARS)
        kind = kind_of(line[4], text) if text else None
        if kind is None:
            continue
        item = {"at": day + into, "k": kind, "t": text, "run": run}
        if out and out[-1]["at"] == item["at"] and out[-1]["t"] == item["t"]:
            continue
        out.append(item)
    return out


def check_lines(project: dict) -> list[dict]:
    """A project's checks (craft.json) as lines: "Round 1 · build · passed". The check's note comes with one that failed."""
    out = []
    for check in project["checks"]:
        if check["at"] is None or not check["name"]:
            continue
        said = "passed" if check["passed"] else "failed"
        head = f"Round {check['round']} · " if check["round"] is not None else ""
        note = f" · {check['note']}" if not check["passed"] and check["note"] else ""
        out.append({"at": check["at"], "k": "check" if check["passed"] else "fail", "t": f"{head}{check['name']} · {said}{note}"})
    return out


def app_lines(project: dict) -> list[dict]:
    """Everything the app said of this project's builds that the transcript lacks, oldest first, the newest MAX_LINES."""
    lines = read_log(project["folder"] / LOG_FILE) + check_lines(project)
    lines.sort(key=lambda item: (item["at"], item["k"] != "stage"))
    return lines[-MAX_LINES:]


def attach_app_lines(exchanges: list[dict], lines: list[dict]) -> int:
    """Give each line to the turn it belongs to, as {"at", "k", "t"}. A line of a run (the log's lines) belongs to the first turn that began
    within RUN_LEAD of the run's start, even one written after that turn ended (its last check, "Ready"): the app starts a run a few
    seconds before the builder's first message. Any other line (a check of craft.json) belongs to the last turn that began no later than it,
    and so does a line of a run no turn followed. Turns that are dividers are skipped. Sets `app` on each turn that gets any (and clears it on
    the others, so a turn kept from an earlier build never holds a line twice); returns how many lines were placed."""
    for exchange in exchanges:
        exchange.pop("app", None)
    turns = [(exchange["at"], exchange) for exchange in exchanges if exchange.get("source") != "session" and isinstance(exchange.get("at"), (int, float))]
    if not turns:
        return 0
    starts = [at for at, _ in turns]
    placed: dict[int, list[dict]] = {}
    of_run: dict[float, int | None] = {}
    for line in lines:
        run = line.get("run")
        where = None
        if run is not None:
            if run not in of_run:
                first = bisect.bisect_left(starts, run - 1)  # a turn the second before the header is the run's too
                of_run[run] = first if first < len(starts) and starts[first] - run <= RUN_LEAD else None
            where = of_run[run]
        if where is None:
            # A line is placed by the second: the app writes a turn's first stage line in the same second the builder's message is logged.
            where = max(0, bisect.bisect_right(starts, line["at"] + 1) - 1)
        placed.setdefault(where, []).append({key: value for key, value in line.items() if key != "run"})
    for where, found in placed.items():
        turns[where][1]["app"] = found
    return sum(len(found) for found in placed.values())
