"""Where Claude keeps a session, and how a pane's session is resumed under the account and the Firstmate home it was started with.

Claude keeps one account's session logs, pid records and settings in one config folder: `~/.claude` by default, and
whatever `CLAUDE_CONFIG_DIR` names for another account (a second account such as `~/.claude-personal`). Herdr does not say
which folder a pane's Claude uses, so every lookup of a session, from the identity verifier, the agent session registry
and the workspace organizer, goes through this one module. It finds the folders, the folder a session lives in, the folder
a running process wrote its pid record to, and the command that resumes a session under the right folder.

Nothing here reads conversation text: it looks only at file names and at the session id, cwd and start marker that a pid
record carries (and, to tell two copies of one log apart, the first 4,096 and the last 256 bytes of each, compared and never kept). A session started with `FM_HOME` set (its Firstmate home) is resumed with the same value, read from the
running process's own environment: only that one variable is read, and nothing else of the environment is kept or shown.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import shlex
import stat
import struct
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Iterable

SESSION_ID_FILE = re.compile(r"^[0-9a-fA-F-]{36}$")
FM_HOME_VARIABLE = "FM_HOME"
FM_HOME_LONGEST = 4096  # characters of a path a record keeps (PATH_MAX)
ENVIRONMENT_READS = 3  # tries at reading a process's environment before it is called unreadable
ENVIRONMENT_RETRY_SECONDS = 0.02


def default_config_dir() -> Path:
    """The folder Claude uses when `CLAUDE_CONFIG_DIR` is not set."""
    return Path.home() / ".claude"


def own_config_dir() -> Path:
    """The folder this process's own `CLAUDE_CONFIG_DIR` names, or the default one."""
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or str(default_config_dir())).expanduser()


def claude_config_dirs(own: Path | None = None) -> list[Path]:
    """Every Claude config folder, in the order a lookup tries them: `own` (this process's own folder, `own_config_dir()`
    by default), then ~/.claude, then each other ~/.claude<anything> folder by name, then the folder CLAUDE_CONFIG_DIR names.
    Only a folder that holds a projects/ folder counts, so a plain file such as ~/.claude.json and a tool's own
    ~/.claude-xyz folder are left out; no account name is known here, so a new account is found by the next lookup. This is
    the transcript reader's rule (setup/transcript-reader: otherClaudeHomes)."""
    home = Path.home()
    candidates = [own if own is not None else own_config_dir(), home / ".claude"]
    try:
        candidates += sorted((entry for entry in home.iterdir() if entry.name.startswith(".claude")), key=lambda entry: entry.name)
    except OSError:
        pass
    named = os.environ.get("CLAUDE_CONFIG_DIR", "")
    if named:
        candidates.append(Path(named).expanduser())
    found: list[Path] = []
    seen: set[Path] = set()
    for folder in candidates:
        projects = folder / "projects"
        if not folder.is_absolute() or not projects.is_dir():
            continue
        real = Path(os.path.realpath(projects))
        if real not in seen:
            seen.add(real)
            found.append(folder)
    return found


def claude_projects_dirs(own: Path | None = None) -> list[Path]:
    """The projects/ folder of every config folder `claude_config_dirs` finds."""
    return [folder / "projects" for folder in claude_config_dirs(own)]


def is_default_config_dir(folder: object) -> bool:
    """Whether `folder` is the folder Claude uses with no `CLAUDE_CONFIG_DIR` (the same folder through a link counts)."""
    if not isinstance(folder, (str, Path)) or not str(folder):
        return False
    return os.path.realpath(Path(folder).expanduser()) == os.path.realpath(default_config_dir())


def config_dir_field(folder: object) -> str | None:
    """What a registry record or an archive stores for a config folder: its absolute path, and nothing for the default
    folder, so a record of the default account is written exactly as it always was."""
    if not isinstance(folder, (str, Path)) or not str(folder).strip():
        return None
    path = Path(folder).expanduser()
    if not path.is_absolute() or is_default_config_dir(path):
        return None
    return str(path)


def fm_home_field(value: object) -> str | None:
    """What a registry record or an archive stores for a Firstmate home: the path the session was started with, and nothing
    for a session that had none. A value that is not an absolute path, is too long or holds a control character is not kept:
    a restore types it into a shell, and a relative path means another place in a pane that starts elsewhere."""
    if not isinstance(value, str) or not value or len(value) > FM_HOME_LONGEST or not value.startswith("/"):
        return None
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        return None
    return value


def claude_resume_command(session_id: str, config_dir: object = None, fm_home: object = None) -> str:
    """The command that resumes a Claude session under the config folder and the Firstmate home it was started with. The
    default folder needs nothing; another one is named with the same `CLAUDE_CONFIG_DIR` the session was started with, because
    a resume under another account would start there and not find the session. A session started with `FM_HOME` set is
    resumed with the same value, quoted for the shell, or it would find the right conversation and lose its home; one that
    had none gets nothing."""
    command = f"claude --resume {shlex.quote(session_id)}"
    home = fm_home_field(fm_home)
    if home:
        command = f"{FM_HOME_VARIABLE}={shlex.quote(home)} {command}"
    field = config_dir_field(config_dir)
    return f"CLAUDE_CONFIG_DIR={shlex.quote(field)} {command}" if field else command


def session_config_dirs(session_id: object, own: Path | None = None) -> list[Path]:
    """Every config folder that holds a log for this Claude session, in lookup order."""
    if not isinstance(session_id, str) or not SESSION_ID_FILE.match(session_id):
        return []
    found: list[Path] = []
    for folder in claude_config_dirs(own):
        projects = folder / "projects"
        if any(projects.rglob(f"{session_id}.jsonl")):
            found.append(folder)
    return found


def session_config_dir(session_id: object, prefer: object = None, own: Path | None = None) -> Path | None:
    """The config folder a Claude session lives in: `prefer` when it holds the session (the folder a process's own pid
    record was found in), otherwise the folder of the copy `pick_copy` names, so a session that an account switch copied
    into a second folder is resumed where it holds the most."""
    homes = session_config_dirs(session_id, own)
    if prefer is not None:
        wanted = os.path.realpath(Path(str(prefer)).expanduser())
        for folder in homes:
            if os.path.realpath(folder) == wanted:
                return folder
    picked = session_log(session_id, own)
    if picked is not None:
        return picked.parents[2]  # projects/<project folder>/<id>.jsonl: the config folder is three levels up
    return homes[0] if homes else None


def claude_session_exists(session_id: object, own: Path | None = None) -> bool:
    return bool(session_config_dirs(session_id, own))


def load_script(filename: str) -> Any:
    """A script of this folder whose name has a hyphen (`claude-account-switch.py`) loaded as a module, once, so the organizer and the kit command can
    call its functions in process. Nothing runs on loading: each script starts only under `if __name__ == "__main__"`."""
    name = "herdr_script_" + re.sub(r"\W", "_", Path(filename).stem)
    if name in sys.modules:
        return sys.modules[name]
    script = Path(__file__).resolve().with_name(filename)
    spec = importlib.util.spec_from_file_location(name, script) if script.is_file() else None
    if spec is None or spec.loader is None:
        raise ImportError(f"{filename} is not beside claude_config_dirs.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(name, None)
        raise
    return module


# ---- One session in several folders: which copy is read ----------------------------------------------------------------
#
# An account switch (claude-account-switch.py) copies a session's log, under the same id and project folder, into another account's
# folder, and the session goes on there. The reader store reads such copies as one session by one rule (store/rstore/copies.py), and
# the page and the server by the same rule (prototype/build_prototype.py pick_copy, claude-homes.js pickClaudeLog). This is that rule
# for the Herdr tool, so a switched session is read from the copy that holds it, not from the first folder that has one:
#   - of two files where one is the start of the other (the store's test: the first 4,096 bytes and the 256 bytes before the shorter
#     one's end are the same), the longer; when they are the same length, the one written last;
#   - two files that differ inside the shorter one's length went apart (the old pane kept writing after the copy): the one written last;
#   - an empty file never takes a session from one that holds something, and on a tie the earlier folder (lookup order) keeps it.

COPY_HEAD_BYTES = 4096  # store/rstore/fingerprint.py HEAD_BYTES
COPY_TAIL_BYTES = 256  # store/rstore/fingerprint.py TAIL_BYTES


def _copy_version(path: Path) -> tuple[int, int]:
    """(modification time in nanoseconds, size) of a log, or (0, 0) for one that cannot be read."""
    try:
        info = path.stat()
    except OSError:
        return (0, 0)
    return (info.st_mtime_ns, info.st_size)


def _read_window(path: Path, start: int, length: int) -> bytes | None:
    try:
        with path.open("rb") as handle:
            handle.seek(start)
            return handle.read(length)
    except OSError:
        return None


def _same_start(first: Path, second: Path, length: int) -> bool:
    """Whether the first <length> bytes of two logs read the same, as far as the store looks."""
    if length <= 0:
        return False
    head = min(COPY_HEAD_BYTES, length)
    tail = max(0, length - COPY_TAIL_BYTES)
    windows = [(_read_window(path, 0, head), _read_window(path, tail, length - tail)) for path in (first, second)]
    return None not in windows[0] and windows[0] == windows[1]


def pick_copy(paths: Iterable[Path]) -> Path | None:
    """Of the logs of one session id (in folder order), the one the store reads: the rule above. None for no log at all."""
    known = [(path, _copy_version(path)) for path in paths]
    if not known:
        return None
    best, (best_mtime, best_size) = known[0]
    for path, (mtime, size) in known[1:]:
        if size <= 0:
            continue
        if best_size <= 0:
            better = True
        elif _same_start(best, path, min(size, best_size)):
            better = size > best_size or (size == best_size and mtime > best_mtime)
        else:
            better = mtime > best_mtime
        if better:
            best, best_mtime, best_size = path, mtime, size
    return best


def session_log_copies(session_id: object, own: Path | None = None, *, regular_only: bool = False) -> list[Path]:
    """Every `projects/<project folder>/<session id>.jsonl` of a session, one folder after another in lookup order and by name inside
    one. `regular_only` leaves out a link and anything that is not a plain file."""
    if not isinstance(session_id, str) or not SESSION_ID_FILE.match(session_id):
        return []
    found: list[Path] = []
    for projects in claude_projects_dirs(own):
        for candidate in sorted(projects.glob(f"*/{session_id}.jsonl")):
            if regular_only:
                try:
                    if not stat.S_ISREG(os.lstat(candidate).st_mode):
                        continue
                except OSError:
                    continue
            found.append(candidate)
    return found


def session_log(session_id: object, own: Path | None = None, *, regular_only: bool = False) -> Path | None:
    """The log of a session that is read: the copy `pick_copy` names among `session_log_copies`, or None when there is no log."""
    return pick_copy(session_log_copies(session_id, own, regular_only=regular_only))


def process_start_utc(pid: int) -> str | None:
    """The start of a process as Claude writes it in a pid record's `procStart`: `ps -o lstart=` in UTC, whatever the time
    zone of this machine (a record written on a UTC+2 machine says 12:09 for a process `ps` lists at 14:09)."""
    if sys.platform.startswith("linux"):
        return None
    try:
        result = subprocess.run(
            ["ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True, check=False, timeout=5,
            env={**os.environ, "TZ": "UTC"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    value = result.stdout.strip()
    return value or None


def _process_environ(pid: int) -> list[bytes] | None:
    """The `NAME=value` entries of a running process of this user, or None when they cannot be read. Kept inside this module and
    never returned whole: process_env_value takes the one it was asked for. The system gives none at all for a program it protects
    (a system binary), and a running process always has some, so an empty answer is no answer. The system sometimes refuses one read
    of a process that is readable the next (seen once in three thousand reads, just after the process started), so a refusal is tried
    again a few times before it counts."""
    for attempt in range(ENVIRONMENT_READS):
        entries = _read_process_environ(pid)
        if entries:
            return entries
        if attempt + 1 < ENVIRONMENT_READS:
            time.sleep(ENVIRONMENT_RETRY_SECONDS)
    return None


def _read_process_environ(pid: int) -> list[bytes] | None:
    try:
        if sys.platform == "darwin":
            import ctypes
            import ctypes.util

            libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
            mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2, pid
            size = ctypes.c_size_t(0)
            if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0 or size.value < 8:
                return None
            buffer = ctypes.create_string_buffer(size.value)
            if libc.sysctl(mib, 3, buffer, ctypes.byref(size), None, 0) != 0:
                return None
            raw = buffer.raw[: size.value]
            argc = struct.unpack_from("i", raw, 0)[0]
            # argc, the executable's path, padding, the argv strings, then the environment, each string ended by a NUL.
            rest = raw[4:].partition(b"\0")[2].lstrip(b"\0").split(b"\0")
            return [entry for entry in rest[argc:] if entry]
        if sys.platform.startswith("linux"):
            return [entry for entry in Path(f"/proc/{pid}/environ").read_bytes().split(b"\0") if entry]
    except (OSError, ValueError, struct.error, AttributeError):
        return None
    return None


def process_env_value(pid: int, name: str) -> tuple[bool, str | None]:
    """(readable, value) of one variable of a running process's environment: readable is False when the process's environment
    could not be read (the process is gone, is not this user's, or the system refuses), and value is None when it could be
    read and the variable is not set (or is empty). Only the value asked for leaves this function."""
    if not isinstance(pid, int) or pid <= 0 or not name or "=" in name:
        return False, None
    entries = _process_environ(pid)
    if entries is None:
        return False, None
    prefix = name.encode() + b"="
    for entry in entries:
        if entry.startswith(prefix):
            return True, entry[len(prefix):].decode("utf-8", "replace") or None
    return True, None


class AgentSession(tuple):
    """(client, session id) as a detection returns it, and the pid of the process it was read from, when there is one. It is a
    plain pair to every caller that unpacks or compares it."""

    pid: int | None

    def __new__(cls, client: str, session_id: str, pid: int | None = None) -> "AgentSession":
        item = super().__new__(cls, (client, session_id))
        item.pid = pid if isinstance(pid, int) else None
        return item


def _executable(process: dict[str, Any]) -> str:
    argv = process.get("argv")
    if isinstance(argv, list) and argv:
        return Path(str(argv[0])).name
    if isinstance(process.get("argv0"), str) and process["argv0"]:
        return Path(process["argv0"]).name
    command = str(process.get("cmdline") or "").split(None, 1)
    return Path(command[0]).name if command else ""


def claude_process_pid(processes: Iterable[object], session_id: str, own: Path | None = None) -> int | None:
    """The pid of the Claude process among a pane's foreground processes (dicts with a pid and an argv, argv0 or cmdline) that
    runs this session: the one whose pid record, in any config folder, names the session, or whose command line resumes it."""
    for process in processes:
        pid = process.get("pid") if isinstance(process, dict) else None
        if not isinstance(pid, int) or pid <= 0 or _executable(process) != "claude":
            continue
        for _folder, record in pid_session_records(pid, own):
            if record.get("sessionId") == session_id:
                return pid
        if re.search(rf"(?:^|\s)(?:--resume|resume)\s+{re.escape(session_id)}(?:\s|$)", str(process.get("cmdline") or "")):
            return pid
    return None


def live_session_pid(folder: Path, session_id: str) -> int | None:
    """The pid of a running Claude process that a pid record in this config folder's `sessions/` says runs this session, or None. It is the proof that a
    resumed session runs under this account: the process writes its record into the folder of the account it was started with. Only the `sessionId`
    and `pid` fields of each record are looked at, and a record of a process that is gone counts for nothing."""
    try:
        names = sorted(name for name in os.listdir(folder / "sessions") if name.endswith(".json"))
    except OSError:
        return None
    for name in names:
        try:
            record = json.loads((folder / "sessions" / name).read_text())
        except (OSError, ValueError):
            continue
        pid = record.get("pid") if isinstance(record, dict) else None
        if not isinstance(record, dict) or record.get("sessionId") != session_id or not isinstance(pid, int) or pid <= 0:
            continue
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            continue
        except OSError:
            pass  # not this user's process, or no right to signal it: it is alive
        marker = record.get("procStart")
        if isinstance(marker, str) and marker:
            live_start = process_start_utc(pid)
            if live_start and marker != live_start:
                continue  # the pid now belongs to another process: the record is a dead Claude's (as pid_session_records tells)
        return pid
    return None


def process_fm_home(pid: int | None) -> tuple[bool, str | None]:
    """(readable, the FM_HOME the process was started with, as a record keeps it, or None when it had none)."""
    if not isinstance(pid, int):
        return False, None
    readable, value = process_env_value(pid, FM_HOME_VARIABLE)
    return readable, fm_home_field(value)


def pid_session_records(pid: int, own: Path | None = None) -> list[tuple[Path, dict[str, Any]]]:
    """(config folder, pid record) for each config folder with a `sessions/<pid>.json` that describes this live process.
    A pid is only unique among running processes, so an old record left under another folder by an earlier process with
    the same pid is dropped when it carries the start marker of a different process."""
    found: list[tuple[Path, dict[str, Any]]] = []
    live_start: str | None | bool = False  # False: not asked yet
    for folder in claude_config_dirs(own):
        try:
            record = json.loads((folder / "sessions" / f"{pid}.json").read_text())
        except (OSError, json.JSONDecodeError):
            continue
        if not isinstance(record, dict):
            continue
        if isinstance(record.get("pid"), int) and record["pid"] != pid:
            continue
        marker = record.get("procStart")
        if isinstance(marker, str) and marker:
            if live_start is False:
                live_start = process_start_utc(pid)
            if live_start and marker != live_start:
                continue
        found.append((folder, record))
    return found
