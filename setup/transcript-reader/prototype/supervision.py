"""What a Firstmate home that supervises a Claude session records about it, for the message bar's session chip (README, "The session chip"): how full
its context is, as Claude Code's status line says it, and how many times it was rolled over (restarted with a handoff note). Read only; nothing here
runs Firstmate.

    <home>/state/ctx/<session>.json    the gauge record Claude Code's status line writes (bin/fm-ctx-gauge.sh), in the home that launched it
    <home>/state/rollover/audit.log    one line of key=value per roll (bin/fm-rollover.sh); new_session is filled once the successor was seen
    <home>/state/.lock-session         the id of the home's own session
    <home>/.fm-secondmate-home         marks a second mate's home; .fm-secondmate-parent names the home that supervises it (parent_home=)

The percentage is the record's own `percent` (the status line's used_percentage), and nothing computes one: Claude Code measures it against the point
where it shortens a session's history, which can be far under the model's window (293k tokens of a 1M window reads 73%, not 29%). No record says what
that point is, so no total is shown beside it.

A home supervises a session only when one of the first three names it. Anything not recorded, unreadable or torn is unknown: it is left out, never
guessed and never zero. These files change with no session log changing, so every build reads them again (Homes: each home once, however many
conversations ask), outside what it keeps of a conversation (build_cache), and names the ones a later write of which is due another build
(Homes.watch_list; api.js watches them as it watches the logs).
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

SESSION = re.compile(r"[A-Za-z0-9_-]{1,64}\Z")
MAX_RECORD = 64 * 1024  # a gauge record is a few hundred bytes
MAX_AUDIT = 4 * 1024 * 1024
STALE_AFTER = 300  # seconds: the status line writes after every reply, so a record this much older than the latest one is no longer being written

_AUDITS: dict[str, tuple[tuple[int, int], dict[str, str], set[str]]] = {}  # audit log -> its version, {new: old session}, the old sessions it names


def _text(path: Path, limit: int) -> str:
    """The last <limit> bytes of a file, "" for one that is not there or cannot be read."""
    try:
        with path.open("rb") as handle:
            size = os.fstat(handle.fileno()).st_size
            handle.seek(max(0, size - limit))
            return handle.read(limit).decode("utf-8", "replace")
    except (OSError, ValueError):
        return ""


def audit(home: Path) -> tuple[dict[str, str], set[str]]:
    """({new session: old session} of the rolls whose line names a successor, the sessions a roll was tried on) of a home's audit log, read
    again only once the file changes. The outcome does not matter: a roll recorded as failed can still have been taken over."""
    path = home / "state" / "rollover" / "audit.log"
    try:
        info = path.stat()
    except (OSError, ValueError):
        return {}, set()
    version = (info.st_mtime_ns, info.st_size)
    kept = _AUDITS.get(str(path))
    if kept and kept[0] == version:
        return kept[1], kept[2]
    links: dict[str, str] = {}
    named: set[str] = set()
    for line in _text(path, MAX_AUDIT).split("\n"):
        # What follows handoff= is a path and the free text of detail=, which can quote key=value words: only what comes before them is read.
        head = line.split(" handoff=", 1)[0].split(" detail=", 1)[0]
        fields = dict(word.split("=", 1) for word in head.split() if "=" in word)
        old, new = fields.get("old_session", ""), fields.get("new_session", "")
        if not SESSION.match(old) or old == "-":
            continue
        named.add(old)
        if SESSION.match(new) and new != "-":
            links[new] = old
    _AUDITS[str(path)] = (version, links, named)
    return links, named


def parent_home(home: Path) -> Path | None:
    for line in _text(home / ".fm-secondmate-parent", MAX_RECORD).split("\n"):
        key, _, value = line.partition("=")
        if key == "parent_home" and value.strip():
            return Path(value.strip())
    return None


class Home:
    """What one home records, read once: the sessions its gauge records and audit log name, and its own."""

    def __init__(self, path: Path) -> None:
        self.path = path
        # The two files a build names for the server, as text: a path is built once a home, not once a conversation.
        self.records = str(path / "state" / "ctx") + os.sep
        self.log = str(path / "state" / "rollover" / "audit.log")
        self.links, self.named = audit(path)
        try:
            names = os.listdir(path / "state" / "ctx")
        except OSError:
            names = []
        self.gauged = {name[:-len(".json")].removesuffix(".stop") for name in names if name.endswith(".json")}
        self.own = _text(path / "state" / ".lock-session", MAX_RECORD).split("\n", 1)[0].strip()
        self.mate = (path / ".fm-secondmate-home").is_file()
        self.parent = parent_home(path)

    def supervises(self, session: str) -> bool:
        """Whether this home's records name <session>: a gauge record, an audit line, or its own session lock. A second mate's own session is
        its parent's to supervise, so its lock counts only where a parent is known."""
        return session in self.gauged or session in self.links or session in self.named or (self.own == session and (not self.mate or self.parent is not None))

    def records_anything(self) -> bool:
        """Whether this is a home in use, not only a folder with a state/ in it (a copy's own)."""
        return bool(self.gauged or self.links or self.named or self.own)

    def reading(self, session: str, replied: float) -> dict:
        """{"percent", "tokens"} as Claude Code's status line last wrote them for <session>. {} with no record of it, with none of a percentage
        (early in a session, just after a summary), or with one older than the reply written at <replied> (epoch seconds)."""
        if session not in self.gauged:
            return {}
        try:
            record = json.loads(_text(self.path / "state" / "ctx" / f"{session}.json", MAX_RECORD))
        except (ValueError, RecursionError):
            return {}
        if not isinstance(record, dict):
            return {}
        percent, tokens, at = record.get("percent"), record.get("input_tokens"), record.get("ts")
        if type(percent) not in (int, float) or not 0 <= percent <= 999:  # not a number (a bool or NaN too)
            return {}
        if replied and type(at) in (int, float) and at < replied - STALE_AFTER:
            return {}
        said = {"percent": round(percent)}  # rounded as the status line writes it (%.0f)
        if type(tokens) is int and 0 < tokens <= 100_000_000:
            said["tokens"] = tokens  # the count of the same moment as the percentage
        return said


def rolls(homes: list[Home], session: str) -> int:
    """How many rolls led to <session>: the chain of audit lines back from it, each in whichever of the homes near it records it (a worker's and a
    second mate's are in the log of the home that supervises it)."""
    seen = {session}
    while True:
        old = next((home.links[session] for home in homes if session in home.links), None)
        if old is None or old in seen:
            return len(seen) - 1
        session = old
        seen.add(session)


class Homes:
    """The homes as one build reads them. <registered> are the registry's, for a session run outside every home's folder."""

    def __init__(self, registered: list[Path]) -> None:
        self.registered = registered
        self._read: dict[Path, Home | None] = {}
        self._near: dict[str, list[Home]] = {}
        self._launchers: dict[str, list[Home]] = {}
        self._watched: set[str] = set()

    def home(self, path: Path) -> Home | None:
        """The home at <path>, None where no state/ folder is."""
        if path not in self._read:
            try:
                self._read[path] = Home(path) if (path / "state").is_dir() else None
            except OSError:  # a folder that may not be searched is no home: before Python 3.14 is_dir raises there
                self._read[path] = None
        return self._read[path]

    def near(self, cwd: str) -> list[Home]:
        """The homes that could supervise a session run in <cwd>: each folder above it (itself first) that holds a state/ folder, a second mate
        home's parent after it, then the registry's homes. A worker's copy is under its home's state/.treehouse/."""
        if cwd not in self._near:
            folder = Path(cwd) if cwd else None
            above = [folder, *folder.parents] if folder and folder.is_absolute() else []
            found: list[Home] = []
            for path in [*above, *self.registered]:
                home = self.home(path)
                for each in (home, self.home(home.parent) if home and home.parent else None):
                    if each and each not in found:
                        found.append(each)
            self._near[cwd] = found
        return self._near[cwd]

    def launchers(self, cwd: str) -> list[Home]:
        """The homes that could have launched a session run in <cwd>, and so write its gauge record: the homes above it and their parents (a
        second mate is launched by its parent), or, when none of those is in use (a folder outside every home), every home near it."""
        if cwd not in self._launchers:  # most conversations share a folder with others, and a build asks of each
            folder = Path(cwd) if cwd else None
            folders = {folder, *folder.parents} if folder else set()
            above = [home for home in self.near(cwd) if home.path in folders]
            parents = [self.home(home.parent) for home in above if home.parent]
            found = [*above, *(each for each in parents if each and each not in above)]
            self._launchers[cwd] = found if any(home.records_anything() for home in found) else self.near(cwd)
        return self._launchers[cwd]

    def with_facts(self, runs_on: dict | None, session: str, cwd: str, replied: float | None) -> dict | None:
        """<runs_on> (build_prototype.runs_on) with what Firstmate says of a supervised Claude session added: `rolls`, and `percent` with its
        `tokens` when its status line's record is current. The same object when there is nothing to add: not a Claude session (it names no
        config folder), or no home near <cwd> supervises it."""
        if not runs_on or not runs_on.get("folder") or not SESSION.match(session or ""):
            return runs_on
        near = self.near(cwd)
        # Named whether or not anything is known yet, since the first write is what makes it known: the session's gauge record, in the homes
        # that hold one or else in each that could, and the audit logs a roll would be added to.
        holders = [home for home in near if session in home.gauged] or self.launchers(cwd)
        self._watched.update(f"{home.records}{session}.json" for home in holders)
        self._watched.update(home.log for home in near)
        if not any(home.supervises(session) for home in near):
            return runs_on
        read = next((said for home in near if (said := home.reading(session, replied or 0))), {})
        return {**runs_on, **read, "rolls": rolls(near, session)}

    def watch_list(self) -> list[str]:
        """The files of the sessions asked about (with_facts) that change what a build says when they are written, whether or not they exist yet."""
        return sorted(self._watched)
