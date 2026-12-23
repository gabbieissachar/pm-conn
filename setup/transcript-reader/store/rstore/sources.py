"""Finding the logs: every harness's session files on this machine, and the scope rules that label or skip them.

W2 = everything: the default policy indexes every session, including the personal Claude account and personal-work, plus Pi. The
policy is a setting so the answer can change; a skip is always counted, never silent (counters: skipped_source).

Log locations (each relative to the home folder, which a test replaces):
  Claude   <config folder>/projects/<project>/<session>.jsonl, and .../<session>/subagents/agent-<id>.jsonl, for ~/.claude and every
           other ~/.claude* folder that holds a projects/ or sessions/ folder (the reader's rule, claude-homes.js). A session id may be in
           several of them (a log copied to another account's folder): the store reads it as one session (copies.py).
  Codex    ~/.codex/sessions/<y>/<m>/<d>/rollout-<time>-<id>.jsonl
  Copilot  ~/.copilot/session-state/<id>/events.jsonl
  Pi       ~/.pi/agent/sessions/<project>/<time>_<id>.jsonl   (only that folder: ~/.pi also holds extensions' own benchmark files)

Another machine's Claude logs, pulled beside the store (`machines.py`), are found by `discover_peers`: <peer-logs>/<machine>/<config folder>/projects/..., the Claude layout.
"""

from __future__ import annotations

import os
import re
from dataclasses import dataclass, replace
from pathlib import Path

from . import machines, parts
from .config import Settings

UUID = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
UUID_RE = re.compile(f"^{UUID}$")
AGENT_RE = re.compile(r"^agent-[0-9A-Za-z_-]{1,64}$")
CODEX_ROLLOUT = re.compile(rf"^rollout-.*-({UUID})\.jsonl$")
PI_FILE = re.compile(r"^[^_]+_([0-9A-Za-z-]+)\.jsonl$")
HARNESSES = ("claude", "codex", "copilot", "pi")


@dataclass(frozen=True)
class SourceDesc:
    harness: str
    path: str
    session_id: str
    home: str = ""
    kind: str = "session"
    parent_session_id: str | None = None
    home_label: str = "default"
    machine: str = ""                  # '' is this machine
    reject: str | None = None          # why a log is never read (a pulled file whose name no harness gives)


class DirCache:
    """Directory listings kept until the directory's own modification time changes, so a scan of a thousand folders costs one `stat` each
    instead of a listing each. A directory's time changes when a file is created, removed or renamed in it (not when one grows), so a new
    log is found at the next scan, and a growing one is found by its own `stat` in `Ingester.scan`."""

    def __init__(self):
        self.cache: dict[str, tuple[int, list[str], list[str]]] = {}

    def listing(self, path: str) -> tuple[list[str], list[str]]:
        """(file names, folder names) of <path>."""
        try:
            stamp = os.stat(path).st_mtime_ns
        except OSError:
            self.cache.pop(path, None)
            return [], []
        hit = self.cache.get(path)
        if hit and hit[0] == stamp:
            return hit[1], hit[2]
        files: list[str] = []
        folders: list[str] = []
        try:
            with os.scandir(path) as handle:
                for entry in handle:
                    if entry.is_dir(follow_symlinks=False):
                        folders.append(entry.name)
                    elif entry.is_file(follow_symlinks=False):
                        files.append(entry.name)
        except OSError:
            return [], []
        self.cache[path] = (stamp, files, folders)
        return files, folders


def claude_homes(home_dir: Path, env: dict | None = None) -> list[Path]:
    """~/.claude first, then every other Claude config folder (claude-homes.js otherClaudeHomes: a ~/.claude<anything> folder counts
    when it holds a projects/ or sessions/ folder; CLAUDE_CONFIG_DIR and CONN_READER_CLAUDE_HOMES add more)."""
    env = os.environ if env is None else env
    primary = home_dir / ".claude"
    found = [primary] if primary.is_dir() else []

    def add(folder: Path) -> None:
        if folder.is_absolute() and folder != primary and folder not in found and ((folder / "projects").is_dir() or (folder / "sessions").is_dir()):
            found.append(folder)

    try:
        for entry in sorted(os.scandir(home_dir), key=lambda item: item.name):
            if entry.name.startswith(".claude") and entry.is_dir(follow_symlinks=False):
                add(Path(entry.path))
    except OSError:
        pass
    named = env.get("CLAUDE_CONFIG_DIR", "")
    for item in (named, *env.get("CONN_READER_CLAUDE_HOMES", "").split(os.pathsep)):
        if item:
            add(Path(item))
    return found


def home_label(folder: Path, home_dir: Path) -> str:
    """The label a Claude config folder gets as a session's scope: default for ~/.claude, personal for ~/.claude-personal ..."""
    name = folder.name
    if folder == home_dir / ".claude" or name == ".claude":
        return "default"
    return name[len(".claude"):].lstrip("-_.") or "default"


def label_of(harness: str, home: str, home_dir: Path) -> str:
    """The `home_label` a log's `SourceDesc` carries, from what a source row keeps (its harness and its config folder): the scope label of the folder the log is in."""
    return home_label(Path(home), home_dir) if harness == "claude" else harness


def claude_logs(folder, label: str, dirs: DirCache):
    """The session and sub-agent logs of one Claude config folder. Only entries a listing names are followed, so no symlink below `projects` is."""
    projects = os.path.join(folder, "projects")
    for project in dirs.listing(projects)[1]:
        project_path = os.path.join(projects, project)
        files, folders = dirs.listing(project_path)
        for name in files:
            if name.endswith(".jsonl"):
                yield SourceDesc("claude", os.path.join(project_path, name), name[:-6], str(folder), "session", None, label)
        for name in folders:
            if UUID_RE.match(name):
                session_dir = os.path.join(project_path, name)
                if "subagents" in dirs.listing(session_dir)[1]:
                    sub_dir = os.path.join(session_dir, "subagents")
                    for sub in dirs.listing(sub_dir)[0]:
                        if sub.endswith(".jsonl"):
                            yield SourceDesc("claude", os.path.join(sub_dir, sub), sub[:-6], str(folder), "subagent", name, label)


def discover_claude(home_dir: Path, env: dict | None, dirs: DirCache):
    for folder in claude_homes(home_dir, env):
        yield from claude_logs(folder, home_label(folder, home_dir), dirs)


def discover_peers(peers: Path, dirs: DirCache):
    """The pulled logs of other machines. Everything here is untrusted: no symlink is followed at any level, and a file is read only when its name is one Claude gives a log."""
    for machine in sorted(dirs.listing(str(peers))[1]):
        if not machines.MACHINE_RE.fullmatch(machine) or machine == machines.LOCAL:
            continue
        root = os.path.join(peers, machine)
        for name in sorted(dirs.listing(root)[1]):
            if name != ".claude" and not name.startswith(".claude-"):
                continue
            folder = os.path.join(root, name)
            if "projects" not in dirs.listing(folder)[1]:
                continue
            for desc in claude_logs(folder, home_label(Path(folder), peers), dirs):
                named = UUID_RE.fullmatch(desc.session_id) if desc.kind == "session" else AGENT_RE.fullmatch(desc.session_id)
                yield replace(desc, machine=machine, reject=None if named else "bad_name")


def discover_codex(home_dir: Path, dirs: DirCache):
    stack = [os.path.join(home_dir, ".codex", "sessions")]
    while stack:
        folder = stack.pop()
        files, folders = dirs.listing(folder)
        stack.extend(os.path.join(folder, name) for name in folders)
        for name in files:
            match = CODEX_ROLLOUT.match(name)
            if match:
                yield SourceDesc("codex", os.path.join(folder, name), match.group(1), str(home_dir / ".codex"), "session", None, "codex")


def discover_copilot(home_dir: Path, dirs: DirCache):
    root = os.path.join(home_dir, ".copilot", "session-state")
    for name in dirs.listing(root)[1]:
        if UUID_RE.match(name):
            log = os.path.join(root, name, "events.jsonl")
            if "events.jsonl" in dirs.listing(os.path.join(root, name))[0]:
                yield SourceDesc("copilot", log, name, str(home_dir / ".copilot"), "session", None, "copilot")


def discover_pi(home_dir: Path, dirs: DirCache):
    root = os.path.join(home_dir, ".pi", "agent", "sessions")
    for project in dirs.listing(root)[1]:
        project_path = os.path.join(root, project)
        for name in dirs.listing(project_path)[0]:
            match = PI_FILE.match(name)
            if match:
                yield SourceDesc("pi", os.path.join(project_path, name), match.group(1), str(home_dir / ".pi"), "session", None, "pi")


def discover(home_dir: Path, env: dict | None = None, dirs: DirCache | None = None, peers: Path | None = None) -> list[SourceDesc]:
    """Every log on this machine, and the pulled logs under <peers>, in a stable order. Pass the same DirCache each time to keep scans cheap."""
    dirs = dirs if dirs is not None else DirCache()
    found = [*discover_claude(home_dir, env, dirs), *discover_codex(home_dir, dirs), *discover_copilot(home_dir, dirs), *discover_pi(home_dir, dirs)]
    if peers is not None:
        found.extend(discover_peers(peers, dirs))
    return sorted(found, key=lambda item: item.path)


# ------------------------------------------------------------------------------------------------------------------ scope rules

def expand(prefix: str, home_dir: Path) -> str:
    return str(home_dir / prefix[2:]) if prefix.startswith("~/") else prefix


def scope_of(settings: Settings, home_dir: Path, label: str, cwd: str | None, org_uuid: str | None, other_machine: bool = False) -> tuple[str, str | None]:
    """(scope label, skip reason or None) for a session. The label is informational under "everything"; a reason is given only under a policy of an
    optional part (parts/__init__.py), which decides."""
    prefixes = [expand(x, home_dir) for x in settings.personal_cwd_prefixes]
    personal_cwd = bool(cwd) and any((cwd == p or cwd.startswith(p.rstrip("/") + "/")) for p in prefixes)
    if other_machine and cwd and not personal_cwd:   # another machine's home folder is not this one's: what is under this home counts under any folder there
        home = str(home_dir).rstrip("/") + "/"
        personal_cwd = any(f"/{p[len(home):].strip('/')}/" in f"{cwd}/" for p in prefixes if p.startswith(home))
    scope = "personal-work" if personal_cwd else label
    if settings.scope_policy == "everything":
        return scope, None
    part = parts.deciding(settings)
    if part is None:  # never read as "everything": a policy that skips sessions must not turn into one that takes them all
        raise ValueError(f"no optional part in use knows the scope_policy {settings.scope_policy!r}")
    return scope, part.skip_reason(settings, label, personal_cwd, org_uuid)
