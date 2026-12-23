"""Capture option 1: outcome labels, joined from Firstmate's own records (README, "Capture: more per agent turn").

Nothing in a session log says "this task worked". Firstmate already writes that down: a worker's status lines, the backlog, the terminal
outcome records, the captain's asks and answers. This module reads those records (read only: nothing here ever writes into a Firstmate
home), keeps what it read in the store's own tables, and joins it to store sessions.

Sources, per Firstmate home (`firstmate_homes` setting: the treehouse pool homes and ~/fm-homes/*):

  status            state/<task>.status      one event per line (`done [at=..]: ..`), the last substantive line is the worker's own verdict
  codex_session     state/<task>.codex-session  the Codex session id a Codex worker runs (written by Firstmate's Codex session reporter)
  meta              state/<task>.meta        what links a task to a pane and a worktree (window, worker_label, worktree, harness, kind, mode,
                                             branch), the spawn time (spawn_gen), and `local_done_head` (the landing head of a local-only ship)
  backlog           `bin/fm-tasks-axi.sh list` the queue's own state (in_flight, queued, done), the close date, and the notes, where the captain's
                                             decisions ("Captain decision 2026-12-02 ...: 'land it'") are written down; data/done-archive.md
                                             for the tasks the queue has moved out of its Done list; the markdown itself only when `list` fails
  terminal_outcome  state/terminal-outcomes/ one record per task's terminal outcome (done, failed), the teardown side of a landing
  ask               state/ask-records/       the captain's asks and what became of them (opened, replied, card answered, withdrawn); each names the
                                             session that wrote it, so it is a direct session event

A task is linked to a session by evidence the store already holds. Strong: the launch brief tells the worker to append to the task's status file (`launch_brief`);
the session appended to that status file (`status_append`); the pane the task ran in was bound to the session while the task ran
(`pane_binding`, through `bindings`, with the task's `window` from its meta); the Codex session id the task's `state/<task>.codex-session` names
(`codex_session`).
Weak: the session's folder is the task's worktree while it ran (`worktree_cwd`); the session's title is the task's worker label (`title_label`).
Confidence is `high` with one strong basis and no rival task, `medium` with two weak bases, `low` with one weak basis or a rival.
The label of a link below `medium` is `unknown` (the candidate label is kept beside it): a weak link never states an outcome.

Labels (the strongest evidence wins): `delivered` (the backlog or a terminal record says the task is done: for a ship it landed, for a scout
its report was made, for a captain item it was resolved), `worker_done` (the worker's last word is `done`, nothing closed it yet), `failed`,
`blocked`, `needs_decision`, `in_flight`, `unknown`, and `closed` (low: a backlog close with nothing but the close to say the work landed and something against it, a note
that says superseded, duplicate, dropped, not landed or rejected by the captain, or a worker whose last word was blocked, needs-decision or failed; a note that says this task's
work landed or merged, or a scout's last word `done`, keeps the close `delivered`).
"""

from __future__ import annotations

import glob
import hashlib
import json
import os
import re
import subprocess
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

from . import db, mask

STATUS_LINE = re.compile(r"^(?P<state>[a-z][a-z-]*)(?P<flags>(?: \[[^\]\n]*\])*)(?: until (?P<until>\S+))?:[ \t]?(?P<text>.*)$")
FLAG = re.compile(r"\[(?P<name>[a-z]+)=(?P<value>[^\]]*)\]")
SUBSTANTIVE = {"working", "paused", "blocked", "needs-decision", "done", "failed"}
TASK_ID = r"[A-Za-z0-9][A-Za-z0-9._-]*"
STATUS_PATH = re.compile(rf"/state/({TASK_ID})\.status\b")
STATUS_APPEND = re.compile(rf">>\s*['\"]?[^\s'\"]*?/state/({TASK_ID})\.status\b")
TEXT_CAP = 600
EVENT_TEXT_CAP = 400
LABELS = ("delivered", "worker_done", "failed", "blocked", "needs_decision", "in_flight", "unknown", "closed")


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def safe(text: str, cap: int = EVENT_TEXT_CAP) -> str:
    stored, _, _, _ = mask.safe_text(text or "", cap)
    return stored


# --------------------------------------------------------------------------------------------------------------------------- parsing

@dataclass
class StatusLine:
    state: str
    at: float | None
    key: str
    text: str
    until: str = ""
    flags: dict = field(default_factory=dict)


def parse_status(text: str) -> list[StatusLine]:
    """A status file as its lines. A line that does not start `<state> [flags]:` continues the one before it."""
    lines: list[StatusLine] = []
    for raw in text.splitlines():
        match = STATUS_LINE.match(raw)
        if match:
            flags = {m.group("name"): m.group("value") for m in FLAG.finditer(match.group("flags") or "")}
            at = None
            if flags.get("at", "").isdigit():
                at = float(flags["at"])
            lines.append(StatusLine(match.group("state"), at, flags.get("key", ""), match.group("text"), match.group("until") or "", flags))
        elif lines and raw.strip():
            lines[-1].text += "\n" + raw
    return lines


def parse_kv(text: str) -> dict:
    out = {}
    for raw in text.splitlines():
        key, sep, value = raw.partition("=")
        if sep and key and re.match(r"^[A-Za-z0-9_.-]+$", key):
            out[key] = value
    return out


def parse_ask(record_text: str, events_text: str) -> dict | None:
    try:
        record = json.loads(record_text)
    except (json.JSONDecodeError, ValueError):
        return None
    if not isinstance(record, dict) or not isinstance(record.get("id"), str):
        return None
    writer = record.get("writer") if isinstance(record.get("writer"), dict) else {}
    events = []
    for raw in events_text.splitlines():
        try:
            item = json.loads(raw)
        except (json.JSONDecodeError, ValueError):
            continue
        if isinstance(item, dict) and isinstance(item.get("event"), str):
            events.append(item)
    return {"id": record["id"], "title": str(record.get("title") or ""), "created_at": iso_epoch(record.get("created_at")),
            "session_id": writer.get("session_id") if isinstance(writer.get("session_id"), str) else "", "pane": writer.get("pane") or "",
            "kind": record.get("kind") or "", "events": events}


def iso_epoch(value) -> float | None:
    if not isinstance(value, str):
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def date_epoch(value: str | None) -> float | None:
    """YYYY-MM-DD (the backlog keeps dates, not times) as UTC midnight."""
    if not value or not re.match(r"^\d{4}-\d{2}-\d{2}$", value):
        return None
    try:
        return datetime.strptime(value, "%Y-%m-%d").replace(tzinfo=timezone.utc).timestamp()
    except ValueError:
        return None


def split_row(row: str) -> list[str]:
    """One row of tasks-axi's list output: comma separated, a field in double quotes may hold commas and backslash escapes."""
    fields, current, quoted, escaped, was_quoted = [], [], False, False, False
    for char in row:
        if escaped:
            current.append({"n": "\n", "t": "\t"}.get(char, char))
            escaped = False
        elif quoted and char == "\\":
            escaped = True
        elif char == '"':
            quoted = not quoted
            was_quoted = True
        elif char == "," and not quoted:
            fields.append("".join(current) if was_quoted else "".join(current).strip())
            current, was_quoted = [], False
        else:
            current.append(char)
    fields.append("".join(current) if was_quoted else "".join(current).strip())
    return fields


def parse_list(text: str) -> list[dict]:
    """tasks-axi's `list` output (a header `tasks[N]{a,b,c}:` and one indented row per task) as dicts. "-" is an absent value."""
    header = re.search(r"^tasks\[\d+\]\{([^}]*)\}:\s*$", text, re.M)
    if not header:
        return []
    names = header.group(1).split(",")
    rows = []
    for raw in text[header.end():].splitlines():
        if not raw.startswith("  ") or raw.startswith("   "):
            if raw.strip() and not raw.startswith(" "):
                break
            continue
        values = split_row(raw.strip())
        if len(values) != len(names):
            continue
        rows.append({name: ("" if value == "-" else value) for name, value in zip(names, values)})
    return rows


BACKLOG_ROW = re.compile(rf"^- \[(?P<box>[ xX])\] (?P<id>{TASK_ID}) - (?P<rest>.*)$")
ATTR = re.compile(r"\((?P<name>[a-z-]+)(?:: |\s)(?P<value>[^()]*)\)")
DECISION_BLOCK = re.compile(r"(?:^|\n)[ \t]*Captain decision:[ \t]*\n(?P<body>(?:[^\n]+\n?)+)")


def parse_markdown_backlog(text: str) -> list[dict]:
    """The rows of a backlog or archive file: id, section, kind, repo, a close date and the note. Only what the outcome join needs; the
    queue's own `list` is the authority for a live backlog, this reads the archive and stands in when `list` fails."""
    rows: list[dict] = []
    section = ""
    current: dict | None = None
    for raw in text.splitlines():
        if raw.startswith("## "):
            section = raw[3:].strip().lower()
            current = None
            continue
        match = BACKLOG_ROW.match(raw)
        if match:
            attrs = {m.group("name"): m.group("value").strip() for m in ATTR.finditer(match.group("rest"))}
            state = "done" if match.group("box") in "xX" else ("in_flight" if section.startswith("in flight") else "queued")
            closed = attrs.get("done") or attrs.get("reported") or attrs.get("closed") or ""
            current = {"id": match.group("id"), "state": state, "kind": attrs.get("kind", ""), "repo": attrs.get("repo", ""), "closed": closed[:10],
                       "created": (attrs.get("since") or "")[:10], "body": "", "section": section}
            rows.append(current)
        elif current is not None and (raw.startswith("  ") or not raw.strip()):
            current["body"] += raw[2:] + "\n" if raw.startswith("  ") else "\n"
        elif raw.strip():
            current = None
    return rows


def decisions_in(body: str) -> list[str]:
    """The captain's decisions written into a task's note by `fm-captain-hold` ("Captain decision:" and the lines under it)."""
    out = []
    for match in DECISION_BLOCK.finditer("\n" + body):
        lines = [line.strip() for line in match.group("body").splitlines() if line.strip()]
        if lines:
            out.append(" ".join(lines))
    return out


# ----------------------------------------------------------------------------------------------------------------------- the reader

@dataclass
class HomeRecords:
    """Everything one poll read of one Firstmate home. A source that could not be read is named in `errors` and leaves its part empty."""

    home: str
    status: dict = field(default_factory=dict)       # task -> [StatusLine]
    meta: dict = field(default_factory=dict)         # task -> dict
    backlog: dict = field(default_factory=dict)      # task -> dict (state, kind, repo, closed, created, links, body)
    terminal: dict = field(default_factory=dict)     # task -> [dict]
    codex: dict = field(default_factory=dict)        # task -> Codex session id (state/<task>.codex-session)
    asks: list = field(default_factory=list)
    errors: list = field(default_factory=list)
    changed: bool = True  # anything differs from the last read of this home (a file parsed anew, added or removed, the backlog read again)


def read_text(path: Path, limit: int = 4_000_000) -> str:
    with open(path, "rb") as handle:
        return handle.read(limit).decode("utf-8", errors="replace")


class HomeReader:
    """Reads one Firstmate home, read only, and remembers each file's (mtime, size) so an unchanged file costs one stat."""

    def __init__(self, home: Path, code_root: Path | None = None, runner=None, timeout: float = 15.0):
        self.home = Path(home)
        self.code_root = Path(code_root) if code_root else None
        self.runner = runner or self.run_tasks_axi
        self.timeout = timeout
        self.seen: dict[str, tuple] = {}
        self.cache: dict[str, object] = {}
        self.backlog_stamp: tuple | None = None
        self.backlog_rows: dict = {}
        self.fresh = 0  # files parsed anew, files gone, backlog reads: a poll that changed none of them stores nothing
        self.names: tuple | None = None

    def stamp(self, path: Path):
        try:
            info = path.stat()
        except OSError:
            return None
        return (info.st_mtime_ns, info.st_size)

    def cached(self, path: Path, parse, extra: tuple = ()):
        """parse(path) when the file (or any of the <extra> files that go with it) changed since the last poll, else the last result.
        None when the file cannot be read."""
        key = str(path)
        stamp = (self.stamp(path), *(self.stamp(other) for other in extra))
        if stamp[0] is None:
            if self.seen.pop(key, None) is not None:
                self.fresh += 1
            self.cache.pop(key, None)
            return None
        if self.seen.get(key) == stamp:
            return self.cache.get(key)
        self.fresh += 1
        try:
            value = parse(path)
        except (OSError, ValueError):
            return self.cache.get(key)
        self.seen[key], self.cache[key] = stamp, value
        return value

    def run_tasks_axi(self, home: Path) -> str:
        script = (home / "bin" / "fm-tasks-axi.sh")
        if not script.is_file() and self.code_root:
            script = self.code_root / "bin" / "fm-tasks-axi.sh"
        if not script.is_file():
            raise FileNotFoundError("no fm-tasks-axi.sh")
        env = {**os.environ, "FM_HOME": str(home)}
        env["PATH"] = os.pathsep.join([env.get("PATH", ""), str(Path.home() / ".local" / "bin"), "/opt/homebrew/bin", "/usr/local/bin"])
        done = subprocess.run([str(script), "list", "--limit", "100000", "--fields", "closed,created,links,body"], capture_output=True, text=True,
                              timeout=self.timeout, env=env, stdin=subprocess.DEVNULL, cwd=str(home))
        if done.returncode != 0:
            raise RuntimeError(f"fm-tasks-axi.sh list exited {done.returncode}")
        return done.stdout

    def read_backlog(self, records: HomeRecords) -> None:
        data = self.home / "data"
        stamps = (self.stamp(data / "backlog.md"), self.stamp(data / "done-archive.md"))
        if stamps == self.backlog_stamp:
            records.backlog = self.backlog_rows
            return
        self.fresh += 1
        rows: dict = {}
        archive = data / "done-archive.md"
        if archive.is_file():
            try:
                for row in parse_markdown_backlog(read_text(archive)):
                    row["archived"] = True
                    rows.setdefault(row["id"], row)
            except OSError:
                records.errors.append("backlog_archive")
        live: list[dict] = []
        try:
            live = parse_list(self.runner(self.home))
            for row in live:
                row["body"] = row.get("body", "")
        except Exception:  # missing script, no tasks-axi, a timeout: the markdown says the same thing, less exactly
            records.errors.append("backlog_list")
            try:
                live = parse_markdown_backlog(read_text(data / "backlog.md")) if (data / "backlog.md").is_file() else []
            except OSError:
                records.errors.append("backlog_markdown")
        for row in live:
            rows[row["id"]] = row
        self.backlog_stamp, self.backlog_rows = stamps, rows
        records.backlog = rows

    def read(self) -> HomeRecords:
        records = HomeRecords(str(self.home))
        before = self.fresh
        state = self.home / "state"
        try:
            names = sorted(os.listdir(state))
        except OSError:
            records.errors.append("state")
            return records
        for name in names:
            if name.endswith(".status") and not name.startswith("."):
                task = name[:-len(".status")]
                lines = self.cached(state / name, lambda p: parse_status(read_text(p)))
                if lines is not None:
                    records.status[task] = lines
            elif name.endswith(".codex-session") and not name.startswith("."):
                task = name[:-len(".codex-session")]
                session = self.cached(state / name, lambda p: (read_text(p, 200).split() or [""])[0])
                if session and re.match(r"^[0-9a-f-]{20,}$", session):
                    records.codex[task] = session
            elif name.endswith(".meta") and not name.startswith("."):
                task = name[:-len(".meta")]
                meta = self.cached(state / name, lambda p: parse_kv(read_text(p)))
                if meta is not None:
                    records.meta[task] = meta
        outcomes_dir = state / "terminal-outcomes"
        try:
            for name in sorted(os.listdir(outcomes_dir)):
                if not (name.endswith(".reported") or name.endswith(".pending")):
                    continue
                record = self.cached(outcomes_dir / name, lambda p: parse_kv(read_text(p)))
                if record and record.get("task_id"):
                    record["_phase"] = name.rsplit(".", 1)[1]
                    records.terminal.setdefault(record["task_id"], []).append(record)
        except OSError:
            pass
        asks_dir = state / "ask-records"
        try:
            for name in sorted(os.listdir(asks_dir)):
                if not name.endswith(".json"):
                    continue
                events_path = asks_dir / (name[:-5] + ".events")
                ask = self.cached(asks_dir / name, lambda p, e=events_path: parse_ask(read_text(p), read_text(e) if e.is_file() else ""), (events_path,))
                if ask:
                    records.asks.append(ask)
        except OSError:
            pass
        self.read_backlog(records)
        names = (tuple(sorted(records.status)), tuple(sorted(records.meta)), tuple(sorted(records.codex.items())), tuple(sorted((t, len(v)) for t, v in records.terminal.items())), len(records.asks))
        records.changed = self.fresh != before or names != self.names or bool(records.errors)
        self.names = names
        return records


# --------------------------------------------------------------------------------------------------------------------- the labels

def task_window(meta: dict, status: list[StatusLine], terminal: list[dict], backlog: dict, now: float, live: bool) -> tuple[float | None, float | None]:
    """When the task ran: from its spawn (meta `spawn_gen`, else its first status line) to its last record, or to now while it is live."""
    starts, ends = [], []
    spawn = re.match(r"^s(\d{9,11})\.", meta.get("spawn_gen", "")) if meta else None
    if spawn:
        starts.append(float(spawn.group(1)))
    times = [line.at for line in status if line.at]
    if times:
        starts.append(min(times))
        ends.append(max(times))
    for record in terminal:
        if record.get("created_epoch", "").isdigit():
            ends.append(float(record["created_epoch"]))
    closed = date_epoch(backlog.get("closed")) if backlog else None
    if closed:
        ends.append(closed + 86400)
    created = date_epoch(backlog.get("created")) if backlog else None
    if created and not starts:
        starts.append(created)
    if live:
        ends.append(now)
    return (min(starts) if starts else None, max(ends) if ends else None)


# Words a backlog note uses when a task was closed without its work landing: not "delivered".
# `rejected` counts only as a close ("Rejected by the captain", "The captain rejected it" at the start of a line, a note or a line that starts with "Rejected"): in a task's own
# description it names what went wrong ("the guard silently rejected valid replies").
# `the captain rejected` counts only at the start of a line or after a close word ("Captain rejected it: not worth the cost", "Closed: the captain rejected the approach"): in the
# middle of a description it says what happened in the bug ("when the captain rejected a card the reply was lost").
NOT_DELIVERED = re.compile(r"(?i)\b(?:superseded|duplicate (?:hold|of|task|decision)|filed in error|dropped|not landed|never landed|abandoned|obsolete|won'?t[- ]do"
                           r"|closed (?:as|with no|without)|no decision recorded|cancell?ed|rejected by (?:the )?(?:captain|jordan))\b"
                           r"|(?:^|\n)[ \t]*(?:rejected\b|(?:the )?(?:captain|jordan) rejected\b)"
                           r"|\b(?:closed|dropped|abandoned|cancell?ed|obsolete)\b[ \t:,;.-]*(?:the )?(?:captain|jordan) rejected\b")
# Words a note uses when the work did land. They keep the close `delivered` against a word like "superseded" in the same note ("landed on main ... superseded"), unless a
# negation stands just before them ("not landed", "never merged", "wasn't merged", "nothing landed", "before anything landed"); "merged into" another task is one task folded
# into another, not a landing.
LANDED = re.compile(r"(?i)\b(?:landed|merged(?!\s+(?:into|with)\b))\b")
# ... unless what it was merged into is the branch the work was for ("merged into main", "never merged into the release branch"): that is a landing, or, negated, the statement that
# it did not land. A merge into anything else ("merged into task 13", "merged into the other fix") is still one task folded into another.
MERGED_INTO_BRANCH = re.compile(r"(?i)\bmerged\s+(?:in)?to\s+(?:(?:the|our|local|origin/|upstream/)\s*)*(?:main|master|trunk|develop|mainline|default(?:\s+branch)?|(?:release|base|ship|target|integration)\s+branch)\b")
# `no` and `nothing` negate the verb only when nothing stands between them and it that could be the verb's own subject: `nothing was merged`, `no changes landed`, `no further changes
# were merged`, `no part/piece of this fix landed`, `nothing from this fix landed`, `neither this fix nor the replacement landed`. A `no` further back, with a subject of its own after it
# ("with no further changes this fix merged into main"), belongs to the phrase it stands in, not to the verb.
SUBJECT_START = r"(?:this|our|my|that|the|we|i|it|they|he|she)"
NEGATION = re.compile(r"(?i)(?:\bnot|\bnever|n't|\bwithout|\bbefore\s+anything|\bunable to|\bfailed to)\s+(?:\w+\s+){0,2}$"
                      r"|\b(?:nothing|none)\s+(?:(?:of|from)\s+(?:\w+\s+){0,3}|(?:\w+\s+){0,2})$"
                      r"|\bno\s+(?:(?!" + SUBJECT_START + r"\b)\w+\s+){1,3}$"
                      r"|\bno\s+(?:part|piece|portion|bit|section|half|one|trace|sign)s?\s+of\s+(?:\w+\s+){0,3}$"
                      r"|\bneither\s+(?:\w+\s+){1,3}nor\s+(?:\w+\s+){0,3}$")
# A landing word after one of these is about the other work ("superseded by 13 and it landed", "duplicate of 12; 12 landed"), not about this task's: it does not count from
# there to the note's next "but" ("Superseded in part, but the guard change merged first": the clause after the "but" is this task's again). `superseded` followed by
# an object ("Superseded the old spawn path; validated twice before it merged") is something this task did, not a pointer to other work.
OTHER_WORK = re.compile(r"(?i)\b(?:superseded\b(?!\s+(?:the|a|an|this|that|these|those|its|our|my|old)\b)|duplicate of\b)")
BUT = re.compile(r"(?i)\bbut\b")
# The words of a clause that points back at the other work ("..., but that one landed instead", "Duplicate of 12, but 12 merged", "..., but the other fix merged first"): the
# "but" does not give the note back to this task then. Not a bare `it` or `there`: "but it merged first", "but the rest of it landed on main" and "but the code change landed
# there first" are this task's own landing. The id the note gave ("superseded by fm-retry-2", "duplicate of 12") counts as a pointer too, but only an id: a reference is taken
# after `by` or `of` and has to hold a digit, a `-` or a `/` ("Superseded in part, but the guard change merged in time" names no task).
POINTS_BACK = re.compile(r"(?i)\b(?:that (?:one|task|fix|change|branch|item|pr|mr|pull request|merge request)|the other(?: one| task| fix| change| pr| mr)?|instead|"
                         r"the (?:superseding|replacement|duplicate)(?: task| fix| change| pr| mr| branch)?)\b")
OTHER_REFERENCE = re.compile(r"(?i)\s+(?:by|of)\s+(?:(?:task|ticket|item|issue)\s+)?([A-Za-z0-9][\w./-]*)")


# What the note named as the other work, for the subject of a landing verb (`names_other`): the id after `by` or `of` with the word that goes with it ("PR 456", "#456", "task 13",
# "fm-retry-2", "2026-11-02-other": it has to hold a digit, a `-` or a `/`), or a noun phrase ("the retry task", "a newer fix").
OTHER_NAMED = re.compile(r"(?i)\s+(?:by|of)\s+((?:the|a|an)\s+\w+(?:\s+\w+)?\s+(?:task|fix|change|pr|mr|branch|item|work)\b|(?:(?:task|ticket|item|issue|pr|mr|pull request|merge request|commit|branch)\s+)?#?[A-Za-z0-9][\w./-]*)")
# The subject of a landing verb is the part of its clause in front of it. A clause starts after a sentence end, a `but`, an `and`, a comma, a colon or a `then`.
CLAUSE_BREAK = re.compile(r"(?i)[.;\n,:]|\b(?:but|and|then|while|whereas)\b")
# Negation reaches its verb only inside one clause (a sentence end, a `but` or an `and` ends it): "this fix never landed and the replacement landed" negates only the first.
NEGATION_BREAK = re.compile(r"(?i)[.;\n]|\b(?:but|and)\b")
# A subject that is this task's own, wherever it stands in the note (even in the part about other work): "...; the replacement landed on Monday and this fix landed on Tuesday".
# It is the subject only when it is the last noun before the verb (an adverb may stand between): `we` in "we confirmed the replacement landed" and "We observed the replacement landed"
# is the subject of the reporting verb, and the replacement is what landed.
ADVERBS = r"(?:also|then|finally|first|already|just|successfully|eventually|later|soon|both|all|quickly|cleanly|fully|really|actually|now|still|again|even|only|ourselves|myself)"
# An auxiliary verb may stand between the subject and the landing verb ("This fix was merged into main", "Our branch has landed", "We had already landed it"): it is part of the verb.
# Only the forms that say it happened (past and perfect: was, were, is, are, has, have, had, been, got, did). A modal or a future (will, would, shall, should, can, could, may, might, must) and
# `to be` say it has not: "This fix should be merged", "would have landed" and "was to be merged" are a proposal, a condition or a plan, not a landing.
AUXILIARIES = r"(?:was|were|is|are|has|have|had|been|got|did)"
# A landing word that is not a landing: the verb of a plan or a proposal ("should be merged", "will have landed", "was to be merged": a modal or `to` in front of it, with only an adverb or
# a form of be/have/get between) and the verb of a condition ("If this fix had landed, the retry would work": a clause that opens with if, unless, whether ...).
PLAN_BEFORE = re.compile(r"(?i)\b(?:will|would|shall|should|can|could|may|might|must|to)\b(?:\s+(?:" + ADVERBS + r"|not|be|being|have|been|get|got))*\s*$")
# `had to`, `got to` and `was able to` say it happened ("This fix had to be merged first": the Opus round-12 review, N1): the `to` after them is no plan.
PAST_TO = re.compile(r"(?i)\b(?:had|got|(?:was|were) able)\s*$")
CONDITION_OPENING = re.compile(r"(?i)^\W*(?:(?:even|only|as)\s+)?(?:(?:if|unless|whether|in case)\b|(?:provided|providing|suppose|supposing|assuming)\s+(?:that|this|our|my|we|i|it|they|he|she)\b)|^\W*(?:had|were|should)\s+" + SUBJECT_START + r"\b")
# A conditional word anywhere in the clause in front of the verb ("The test will pass if this fix is merged into main"): the verb belongs to the condition (the twelfth Codex review).
# Only the grammatical use: `if` and the others as a conjunction (not the `if` of a name such as `if-statement`, and not `provided` or `assuming` as the verb of a clause: "We verified the fix and
# provided evidence that this fix landed" is no condition; they join a clause when `that` follows).
CONDITION_WORD = re.compile(r"(?i)(?<![\w-])(?:if|unless|whether|in case)(?![\w-])|(?<![\w-])(?:provided|providing|supposing|assuming|suppose)\s+that\b")
PAST_TO_FORMS = r"(?:(?:had|got|(?:was|were)\s+able)(?:\s+to)?)"   # (see `PAST_TO`: they say it happened, and they stand between the subject and the verb as an auxiliary does)
# `provided this fix is merged` and `assuming it landed` join a clause as `provided that` does (the fifteenth Opus review, N3: "The test will pass provided this fix is merged into main." read `delivered`): when
# what stands between the word and the landing verb is a subject and auxiliaries only. A verb of its own (`We provided this fix to the team after it landed`, `provided evidence that this fix landed`) is no condition.
CONDITION_JOIN = re.compile(r"(?i)(?<![\w-])(?:provided|providing|supposing|assuming|suppose)\s+(?:(?:this|that|the|our|my|the\s+original)\s+\w+|it|they|we|i|he|she)(?:\s+(?:" + ADVERBS + "|" + AUXILIARIES + "|" + PAST_TO_FORMS + r"))*\s*$")
THIS_SUBJECT = re.compile(r"(?i)\b(?:(?:this|our|my|the original)\s+(?:task|fix|change|branch|pr|mr|item|work|one|commit)|we|i)\b(?:\s+(?:" + ADVERBS + "|" + AUXILIARIES + "|" + PAST_TO_FORMS + r"))*\s*$")
# A phrase of time that opens a clause without a comma ("On Friday this fix landed", "In March the replacement landed"): the subject follows it.
LEADING_TIME = re.compile(r"(?i)^\s*(?:(?:on|in|at|by|during|after|before|since|until|around|from)\s+)?(?:(?:the|this|next|last|early|late|mid)\s+)*"
                          r"(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|january|february|march|april|may|june|july|august|september|october|november|december|today|tomorrow|yesterday|tonight|"
                          r"morning|afternoon|evening|night|week|weekend|month|quarter|year|\d{4}-\d{2}-\d{2}|\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}(?:st|nd|rd|th)?)\b"
                          r"(?:\s+(?:morning|afternoon|evening|night|\d{4}|\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}(?:st|nd|rd|th)?))*")
# Any other phrase that opens a clause with a preposition and runs up to the subject ("After review this fix landed", "With no review needed this fix landed"): one to four words, none of
# which starts a subject, then the word that does. (A preposition followed at once by a subject, "For this fix the replacement landed", is read as before.)
LEADING_PHRASE = re.compile(r"(?i)^\s*(?:on|in|at|by|during|after|before|since|until|around|from|with|without|for|about|upon)\s+(?:(?!" + SUBJECT_START + r"\b)\w+\s+){1,4}(?=" + SUBJECT_START + r"\b)")


def clause_subject(note: str, at: int) -> str:
    """The text of the clause of the landing verb at <at> that stands in front of it."""
    start = 0
    for hit in CLAUSE_BREAK.finditer(note, 0, at):
        start = hit.end()
    return note[start:at]


# The words after which a reported clause begins ("we confirmed the replacement landed", "we saw that this fix merged"): the subject of the landing verb stands after the last of them.
REPORTING = re.compile(r"(?i)\b(?:confirmed|verified|checked|noted|noticed|saw|seen|said|says|reported|found|learned|heard|knew|know|think|thought|believe|believed|see|that)\b")
# The words that open a phrase that only describes the subject ("the replacement for this fix", "the change in the old branch"): the subject is the noun before them.
SUBJECT_MODIFIER = re.compile(r"(?i)\b(?:for|of|to|from|by|in|on|at|with|about|after|before|than)\b")


def landing_subject(note: str, at: int) -> str:
    """The subject of the landing verb at <at>: the head of the clause in front of it. A word that only reports ("we confirmed the replacement landed": the subject of `landed` is
    the replacement, `we` is the subject of `confirmed`) and a phrase that only describes ("the replacement for this fix": the subject is the replacement, `this fix` is what it is
    for) are not the subject."""
    prefix = clause_subject(note, at)
    start = 0
    for hit in REPORTING.finditer(prefix):
        start = hit.end()
    prefix = prefix[start:]
    for _ in range(3):   # a phrase that opens the clause ("On Friday this fix landed", "After review this fix landed") is not the subject, and does not cut it off: what follows is
        opening = LEADING_TIME.match(prefix) or LEADING_PHRASE.match(prefix)
        if not opening or not opening.end():
            break
        prefix = prefix[opening.end():]
    modifier = SUBJECT_MODIFIER.search(prefix)
    if modifier and not prefix[:modifier.start()].strip():
        # The clause opens with a preposition and a phrase none of the rules above recognised ("In the end this fix landed", "On the morning of the 4th this fix landed", "After a quick
        # review on Monday this fix landed"): cutting at that preposition would leave no subject. This task's own subject standing right in front of the verb is the subject, unless a
        # preposition stands in front of it ("the replacement for this fix": this fix is what it is for).
        own = THIS_SUBJECT.search(prefix)
        before = re.search(r"(\w+)\W*$", prefix[:own.start()]) if own else None
        if own and not (before and SUBJECT_MODIFIER.fullmatch(before.group(1))):
            return prefix[own.start():]
    return prefix[:modifier.start()] if modifier else prefix


def clause_rest(note: str, at: int) -> str:
    """The text of the clause of the landing verb at <at> that follows it, to the end of its sentence."""
    stop = re.search(r"[.;\n]", note[at:])
    return note[at:at + stop.start()] if stop else note[at:]


def names_other(note: str, at: int) -> bool:
    """Whether the landing verb at <at> is about the other work the note named (superseded by, duplicate of): its subject says `that one`, `the other fix`, `the replacement`, `that
    PR` or names the id or the phrase the note gave ("Superseded by PR 456, but PR 456 merged first"), or the clause says `instead` after it. A verb with no subject in front of it is
    read with the whole clause (`but landed there instead`); a bare `it` or `there` points at nothing."""
    subject = clause_subject(note, at)
    region = subject if subject.strip() else clause_rest(note, at)
    if POINTS_BACK.search(region) or re.search(r"(?i)\binstead\b", clause_rest(note, at)):
        return True
    for other in OTHER_WORK.finditer(note):
        reference = OTHER_NAMED.match(note, other.end() - 3 if other.group(0).lower().endswith(" of") else other.end())
        if not reference:
            continue
        named = reference.group(1).rstrip(".,;:")
        id_like = re.fullmatch(r"(?i)(?:(?:task|ticket|item|issue|pr|mr|pull request|merge request|commit|branch)\s+)?#?[A-Za-z0-9][\w./-]*", named) is not None
        if (not id_like or re.search(r"[0-9/-]", named)) and re.search(r"(?<![\w-])" + re.escape(named) + r"(?![\w-])", region, re.I):
            return True
    return False


def points_back(note: str, other: re.Match, but: re.Match) -> bool:
    """Whether the clause after <but> (to the end of its sentence) is still about the other work: it says `that one`, `instead` and the like, or names the id the note gave.
    The subject of the clause's landing verb decides, before any word later in the clause: "but this fix landed before we retired it" is about this task (its subject is
    `this fix`; the `it` it ends with is the retired thing), "but that one landed" and "but 12 merged" are about the other. A bare `it` or `there` points at nothing ("but it
    merged first", "but the code change landed there first" are this task's own landing). A clause whose landing verb has no subject in front of it ("but landed there instead")
    is read whole."""
    stop = re.search(r"[.;\n]", note[but.end():])
    clause = note[but.end():but.end() + stop.start()] if stop else note[but.end():]
    landing = landing_words(clause)
    subject = clause[:landing[0][0]] if landing else ""
    region = subject if subject.strip() else clause
    if POINTS_BACK.search(region):
        return True
    reference = OTHER_REFERENCE.match(note, other.end() - 3 if other.group(0).lower().endswith(" of") else other.end())   # "duplicate of" already holds its `of`
    named = reference.group(1).rstrip(".,;:") if reference else ""
    return bool(re.search(r"[0-9/-]", named)) and re.search(r"(?<![\w-])" + re.escape(named) + r"(?![\w-])", region, re.I) is not None


def is_plan(before: str) -> bool:
    """Whether what stands in front of a landing verb makes it the verb of a plan or a proposal (`PLAN_BEFORE`), a `to` after `had`, `got` or `was able` excepted: those are past."""
    found = PLAN_BEFORE.search(before)
    if not found:
        return False
    return not (found.group(0).lower().startswith("to") and PAST_TO.search(before[:found.start()]))


def landing_words(note: str) -> list[tuple[int, bool]]:
    """(position, negated) of each landed or merged in the note."""
    note = note or ""
    hits = sorted(hit.start() for pattern in (LANDED, MERGED_INTO_BRANCH) for hit in pattern.finditer(note))
    out = []
    for at in hits:
        start = max(0, at - 48)
        for hit in NEGATION_BREAK.finditer(note, start, at):
            start = hit.end()
        negated = bool(NEGATION.search(note[start:at]))
        if not negated and (is_plan(note[start:at]) or CONDITION_OPENING.search(clause_subject(note, at)) or CONDITION_WORD.search(clause_subject(note, at)) or CONDITION_JOIN.search(clause_subject(note, at))):
            continue   # the verb of a plan, a proposal or a condition: not a landing, and not a statement that it did not land
        out.append((at, negated))
    return out


def says_landed(note: str) -> bool:
    """Whether a backlog note says this task's work landed or was merged: a landing word that no negation stands in front of and that is not in the part of the note
    about other work (from the first superseded or duplicate of to the next "but"): "landed on main; superseded by the new path" is a landing, "superseded by 13, which
    landed" is not, "Superseded in part, but the guard change merged first" is."""
    # Each landing word is judged by its own clause: a subject that is the other work ("..., but PR 456 merged first", "..., and the replacement landed on Tuesday") and a negation in
    # another clause ("this fix never landed and the replacement landed") do not carry over to it.
    note = note or ""
    other = OTHER_WORK.search(note)
    if other:
        after = BUT.search(note, other.end())
        while after and points_back(note, other, after):   # "but that one landed instead": still the other task's
            after = BUT.search(note, after.end())
        start, end = other.start(), after.end() if after else len(note)
    else:
        start = end = len(note)
    for at, negated in landing_words(note):
        if negated:
            continue
        if THIS_SUBJECT.search(landing_subject(note, at)):
            return True   # "..., and this fix landed on Tuesday": its own subject, wherever the note stands ("we confirmed the replacement landed" and "the replacement for this fix landed" are not)
        if not (start <= at < end) and not names_other(note, at):
            return True
    return False


# A note that says the work was given up before it merged ("We abandoned it before merging."), or that the merge it names never took place ("It had to be merged by Friday, which never
# happened."): said in so many words, so it holds against a landing word the note also has (the thirteenth Codex and Opus reviews: `had to be merged` alone reads as past, and the sentence
# that follows says it was not).
# The work itself, as a note names it (`it`, `this fix`, `the change`): what an abandonment has to be about to close the task. A note that says the debug logging, the workaround or the prototype was
# dropped says nothing of the work (the fourteenth Codex review, nit, and the fourteenth Opus review, N2).
WORK_NAME = r"(?:it|them|(?:this|that|the)\s+(?:fix|task|change|work|pr|branch|attempt|approach|patch|pull\s+request))"
ABANDONED_BEFORE = re.compile(r"(?i)\b(?:abandon|drop|cancel|scrap|shelv)\w*\b(?:\s+" + WORK_NAME + r"\b)?(?:\s+(?:in|of|to|a|an|the|and|then|again|early|quickly|too|favou?r|because|after|review|testing|[\w.-]{0,40}\d[\w.-]{0,40}))*\s*[,;]?\s*"
                              r"\bbefore\s+(?:it\s+|this\s+\w+\s+)?(?:was\s+|got\s+|had\s+)?(?:merg|land)\w*"
                              r"|\b(?:merg|land)\w*\b[^.;\n]{0,60}\bwhich\s+(?:never|did\s+not|didn't)\s+happen"
                              r"|\b(?:merg|land)\w*\b[^.;\n]{0,60}[;,]\s*" + WORK_NAME + r"\s+(?:was|got)\s+(?:dropped|abandoned|cancell?ed|scrapped|shelved)\b")


def says_not_landed(note: str) -> bool:
    """Whether a backlog note says in so many words that the work did not land (not landed, never merged, before anything landed)."""
    return any(negated for _, negated in landing_words(note))


def label_for(status: list[StatusLine], terminal: list[dict], backlog: dict, meta: dict) -> tuple[str, str, float | None, str]:
    """(label, source, time, confidence) of a task, the strongest evidence first. A backlog close is `delivered` (high) unless there is nothing but the close to
    say so and something against it: its note says superseded, duplicate, dropped or not landed, or the worker's last word was blocked, needs-decision or failed
    with no terminal `done` record and no landing head. That close is `closed` (low): the task ended, nobody says its work landed. A note that says this task's work
    landed or merged (not "not landed", and not a landing word about the superseding task), or a worker whose last word is `done`, keeps it `delivered`; for a ship that
    `done` only means the branch is ready, so it does not count, and for anything but a scout it does not count against a note that says the work did not land."""
    done = [r for r in terminal if r.get("state") == "done"]
    if backlog and backlog.get("state") == "done":
        closed_at = date_epoch(backlog.get("closed"))
        if not done and not (meta or {}).get("local_done_head"):
            last_word = next((line.state for line in reversed(status) if line.state in SUBSTANTIVE), None)
            body = backlog.get("body") or ""
            kind = backlog.get("kind") or ""
            # a scout's report is its delivery; a ship's done is a branch that is ready (it may never land), so only a note can say it did
            worker_delivered = last_word == "done" and (kind == "scout" or (kind != "ship" and not says_not_landed(body)))
            # a note that says in so many words that the work did not land is evidence on its own ("This branch was never merged."), whatever else it holds
            # and so is a note that says the work was given up before it merged ("We abandoned it before merging."), whatever else it says of merging
            if not worker_delivered and (ABANDONED_BEFORE.search(body) or (not says_landed(body) and (NOT_DELIVERED.search(body) or says_not_landed(body) or last_word in ("blocked", "needs-decision", "failed")))):
                return "closed", "backlog", closed_at, "low"
        return "delivered", "backlog", closed_at, "high"
    failed = [r for r in terminal if r.get("state") == "failed"]
    last_terminal = max(done + failed, key=lambda r: float(r.get("created_epoch") or 0), default=None)
    if last_terminal:
        label = "delivered" if last_terminal.get("state") == "done" else "failed"
        return label, "terminal_outcome", float(last_terminal.get("created_epoch") or 0) or None, "high"
    substantive = [line for line in status if line.state in SUBSTANTIVE]
    if substantive:
        last = substantive[-1]
        label = {"done": "worker_done", "failed": "failed", "blocked": "blocked", "needs-decision": "needs_decision"}.get(last.state, "in_flight")
        return label, "status", last.at, "medium" if label != "in_flight" else "low"
    if backlog and backlog.get("state") in ("in_flight", "queued", "held"):
        return "in_flight", "backlog", None, "low"
    return "unknown", "none", None, "unknown"


# ----------------------------------------------------------------------------------------------------------------------- the store

class Outcomes:
    """Reads every configured Firstmate home, keeps the result in the store, and links tasks to sessions. One instance per daemon."""

    def __init__(self, conn, settings, home_dir: Path, *, clock=time.time, runner=None):
        self.conn, self.settings, self.home_dir, self.clock, self.runner = conn, settings, Path(home_dir), clock, runner
        self.readers: dict[str, HomeReader] = {}
        self.last_poll = 0.0
        self.checked_labels = False   # the first poll of a process also looks for rows whose label went stale before it started

    # homes ---------------------------------------------------------------------------------------------------------------------

    def homes(self) -> list[Path]:
        found: list[Path] = []
        for pattern in self.settings.firstmate_homes:
            expanded = str(self.home_dir) + pattern[1:] if pattern.startswith("~") else pattern
            for name in sorted(glob.glob(expanded)):
                path = Path(name)
                if (path / "state").is_dir() and path not in found:
                    found.append(path)
        return found

    def code_root(self, homes: list[Path]) -> Path | None:
        if self.settings.firstmate_code_root:
            return Path(self.settings.firstmate_code_root).expanduser()
        return next((h for h in homes if (h / "bin" / "fm-tasks-axi.sh").is_file()), None)

    def reader(self, home: Path, homes: list[Path]) -> HomeReader:
        key = str(home)
        if key not in self.readers:
            self.readers[key] = HomeReader(home, self.code_root(homes), self.runner, self.settings.tasks_axi_timeout_seconds)
        return self.readers[key]

    # poll ----------------------------------------------------------------------------------------------------------------------

    def poll(self, *, link: bool = True) -> dict:
        """One pass over every home: records read, tasks and events written, then a chunk of sessions linked. Cheap when nothing changed."""
        now = self.clock()
        self.last_poll = now
        homes = self.homes()
        stats = {"homes": len(homes), "tasks": 0, "events": 0, "errors": 0}
        changed = False
        for home in homes:
            records = self.reader(home, homes).read()
            for error in records.errors:
                with db.transaction(self.conn):
                    db.bump(self.conn, "outcome_source_error", f"{home.parent.name}/{home.name}:{error}", now=now)
                stats["errors"] += 1
            if records.changed:
                tasks, events = self.store(records, now)
                stats["tasks"] += tasks
                stats["events"] += events
                changed = True
        if link:
            stats["linked"] = self.link_sessions(now)
        if changed or not self.checked_labels:
            self.checked_labels = True
            stats["relinked"] = self.relink_stale(now)
        return stats

    def relink_stale(self, now: float) -> int:
        """Link again every session whose row carries a label that its task no longer has. A row copies the task's label when the session is linked, and a task's label
        moves on later (the worker says done, the work lands, the backlog closes): without this the row keeps the first one for good. Also the repair for rows written
        before this existed."""
        ids = [r[0] for r in self.conn.execute(
            "SELECT DISTINCT o.session_id FROM session_outcomes o JOIN outcome_tasks t ON t.home = o.home AND t.task_id = o.task_id "
            "WHERE COALESCE(o.candidate_label, '') <> COALESCE(t.label, '') OR (o.label <> 'unknown' AND "
            "(COALESCE(o.label_source, '') <> COALESCE(t.label_source, '') OR o.label_at IS NOT t.label_at))")]
        if not ids:
            return 0
        tasks = self.task_index()
        count = 0
        with db.transaction(self.conn):
            for session_id in ids:
                count += self.link_one(session_id, tasks, now)
        return count

    def store(self, records: HomeRecords, now: float) -> tuple[int, int]:
        home = records.home
        task_ids = set(records.status) | set(records.meta) | set(records.terminal) | set(records.backlog) | set(records.codex)
        task_ids.discard("")
        events: list[tuple] = []
        tasks = 0
        with db.transaction(self.conn):
            known = {r["task_id"]: r for r in self.conn.execute("SELECT * FROM outcome_tasks WHERE home = ?", (home,))}
            for task in sorted(task_ids):
                status = records.status.get(task, [])
                meta = records.meta.get(task) or {}
                terminal = records.terminal.get(task, [])
                backlog = records.backlog.get(task) or {}
                previous = known.get(task)
                live = bool(meta) or backlog.get("state") in ("in_flight",)
                window = meta.get("window", "") or (previous["window"] if previous else "") or ""
                herdr_session, _, pane_id = window.partition(":")
                keep = lambda name: meta.get(name) or (previous[name] if previous and previous[name] else None)  # noqa: E731
                started, ended = task_window(meta, status, terminal, backlog, now, live)
                if previous:
                    started = min([t for t in (started, previous["started_at"]) if t is not None], default=None)
                    ended = max([t for t in (ended, previous["ended_at"]) if t is not None], default=None) if not live else ended
                label, source, label_at, confidence = label_for(status, terminal, backlog, meta)
                substantive = [line for line in status if line.state in SUBSTANTIVE]
                last = substantive[-1] if substantive else None
                self.conn.execute(
                    "INSERT INTO outcome_tasks(home, task_id, kind, repo, mode, harness, branch, worker_label, window, herdr_session, pane_id, worktree, "
                    "started_at, ended_at, status_state, status_at, status_text, backlog_state, backlog_closed, terminal_state, label, label_source, "
                    "label_at, label_confidence, first_seen, last_seen, live) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
                    "ON CONFLICT(home, task_id) DO UPDATE SET kind = excluded.kind, repo = excluded.repo, mode = excluded.mode, harness = excluded.harness, "
                    "branch = excluded.branch, worker_label = excluded.worker_label, window = excluded.window, herdr_session = excluded.herdr_session, "
                    "pane_id = excluded.pane_id, worktree = excluded.worktree, started_at = excluded.started_at, ended_at = excluded.ended_at, "
                    "status_state = excluded.status_state, status_at = excluded.status_at, status_text = excluded.status_text, "
                    "backlog_state = excluded.backlog_state, backlog_closed = excluded.backlog_closed, terminal_state = excluded.terminal_state, "
                    "label = excluded.label, label_source = excluded.label_source, label_at = excluded.label_at, "
                    "label_confidence = excluded.label_confidence, last_seen = excluded.last_seen, live = excluded.live",
                    (home, task, keep("kind") or backlog.get("kind") or None, backlog.get("repo") or (previous["repo"] if previous else None), keep("mode"),
                     keep("harness"), keep("branch"), keep("worker_label"), window or None, herdr_session or None, pane_id or None, keep("worktree"),
                     started, ended, last.state if last else (previous["status_state"] if previous else None), last.at if last else (previous["status_at"] if previous else None),
                     safe(last.text, 300) if last else (previous["status_text"] if previous else None), backlog.get("state") or (previous["backlog_state"] if previous else None),
                     backlog.get("closed") or (previous["backlog_closed"] if previous else None), (terminal[-1].get("state") if terminal else (previous["terminal_state"] if previous else None)),
                     label, source, label_at, confidence, previous["first_seen"] if previous else now, now, int(live)))
                tasks += 1
                for line in status:
                    events.append((home, task, "", "status", f"status:{line.state}", line.at, line.key, safe(line.text),
                                   jdump({"until": line.until} if line.until else {}), line.text))
                if records.codex.get(task):
                    events.append((home, task, "", "meta", "codex_session", None, records.codex[task], safe(f"codex session {records.codex[task]}"), "{}",
                                   f"codex session {records.codex[task]}"))
                if meta.get("local_done_head"):
                    events.append((home, task, "", "meta", "landing", started, "", safe(f"local-only head {meta['local_done_head']}"), jdump({"head": meta["local_done_head"]}),
                                   f"local-only head {meta['local_done_head']}"))
                for record in terminal:
                    at = float(record["created_epoch"]) if record.get("created_epoch", "").isdigit() else None
                    raw = f"{record.get('state', '')} ({record.get('_phase', '')}) {record.get('pr', '')}".strip()
                    events.append((home, task, "", "terminal_outcome", f"terminal:{record.get('state', '')}", at, record.get("outcome_key", ""), safe(raw),
                                   jdump({"origin": record.get("origin", ""), "phase": record.get("phase", ""), "pr": record.get("pr", ""), "record": record.get("_phase", "")}), raw))
                if backlog:
                    closed_at = date_epoch(backlog.get("closed"))
                    if backlog.get("state") == "done":
                        raw = f"{backlog.get('kind', '')} closed {backlog.get('closed', '')}"
                        events.append((home, task, "", "backlog", "backlog:done", closed_at, "", safe(raw),
                                       jdump({"kind": backlog.get("kind", ""), "archived": bool(backlog.get("archived")), "links": backlog.get("links", "")}), raw))
                    for index, decision in enumerate(decisions_in(backlog.get("body", ""))):
                        day = re.search(r"\b(\d{4}-\d{2}-\d{2})\b", decision)
                        events.append((home, task, "", "backlog", "captain_decision", date_epoch(day.group(1)) if day else closed_at, f"d{index}", safe(decision, 600), "{}",
                                       decision))
            for ask in records.asks:
                for item in ask["events"]:
                    kind = item.get("event")
                    text = item.get("reason") or item.get("text") or (f"{item.get('key', '')} = {item.get('value', '')}" if kind == "card_answered" else "")
                    events.append((home, item.get("task", "") if kind == "gate_later" else "", ask["session_id"], "ask", f"ask:{kind}", iso_epoch(item.get("at")),
                                   ask["id"], safe(str(text)), jdump({"title": safe(ask["title"], 160), "card": item.get("key", "")}), str(text)))
            inserted = 0
            # Read in the writing transaction, so a `forget` that committed before it is seen: the ask records are still in the Firstmate home, and every poll that stores
            # anything reads them again. A session that has a marker gets no event row (a task's own events carry no session and are not affected).
            forgotten = {r[0] for r in self.conn.execute("SELECT session_id FROM forgotten")}
            for *event, raw in events:
                if event[2] and event[2] in forgotten:
                    continue
                # The key hashes the record as it was read, not the masked text stored: a change to the masking rules must not make every line already stored a new
                # event. Rows written before this carry a key that hashed the masked text: an event is also known by that one.
                ekey = hashlib.sha1(f"{event[3]}|{event[4]}|{event[5]}|{event[6]}|{raw}".encode()).hexdigest()[:16]
                legacy = hashlib.sha1(f"{event[3]}|{event[4]}|{event[5]}|{event[6]}|{event[7]}".encode()).hexdigest()[:16]
                if self.conn.execute("SELECT 1 FROM outcome_events WHERE home = ? AND task_id = ? AND session_id = ? AND source = ? AND ekey IN (?, ?)",
                                     (event[0], event[1], event[2], event[3], ekey, legacy)).fetchone():
                    continue
                inserted += self.conn.execute(
                    "INSERT OR IGNORE INTO outcome_events(home, task_id, session_id, source, kind, at, key, text, detail, ekey, seen_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (*event, ekey, now)).rowcount
        return tasks, inserted

    # links ---------------------------------------------------------------------------------------------------------------------

    def link_sessions(self, now: float, limit: int | None = None) -> int:
        """Link a chunk of sessions (the ones changed since the last chunk) to the tasks they ran, and give each link its label."""
        limit = limit or self.settings.outcome_link_chunk
        cursor = float(self.meta("outcome_link_cursor") or 0)
        rows = self.conn.execute("SELECT session_id, updated_at FROM sessions WHERE updated_at > ? AND machine = '' ORDER BY updated_at LIMIT ?", (cursor, limit)).fetchall()
        # A task whose records changed since the last chunk is looked at again for every session that could belong to it (a pane's binding
        # arrives after the task's meta does), so sessions updated before the cursor are re-linked when their task is new.
        stale = float(self.meta("outcome_task_cursor") or 0)
        new_tasks = self.conn.execute("SELECT MAX(first_seen) FROM outcome_tasks").fetchone()[0] or 0
        extra: list = []
        if new_tasks > stale:
            fresh = self.conn.execute("SELECT window, worktree, worker_label FROM outcome_tasks WHERE first_seen > ?", (stale,)).fetchall()
            wanted = {r["worktree"] for r in fresh if r["worktree"]}
            labels = {r["worker_label"] for r in fresh if r["worker_label"]}
            if wanted or labels:
                for row in self.conn.execute("SELECT session_id, cwd, title FROM sessions"):
                    if row["cwd"] in wanted or (row["title"] and row["title"] in labels):
                        extra.append(row["session_id"])
            panes = {(r["herdr_session"], r["pane_id"]) for r in self.conn.execute("SELECT herdr_session, pane_id FROM outcome_tasks WHERE first_seen > ? AND pane_id IS NOT NULL", (stale,))}
            if panes:
                for row in self.conn.execute("SELECT DISTINCT session_id, herdr_session, pane_id FROM bindings"):
                    if (row["herdr_session"], row["pane_id"]) in panes:
                        extra.append(row["session_id"])
        session_ids = list(dict.fromkeys([r["session_id"] for r in rows] + extra))
        if not session_ids:
            return 0
        tasks = self.task_index()
        count = 0
        with db.transaction(self.conn):
            for session_id in session_ids:
                count += self.link_one(session_id, tasks, now)
            if rows:
                self.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('outcome_link_cursor', ?)", (str(rows[-1]["updated_at"]),))
            self.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('outcome_task_cursor', ?)", (str(new_tasks),))
        return count

    def meta(self, key: str):
        row = self.conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return row[0] if row else None

    def task_index(self) -> dict:
        rows = [dict(r) for r in self.conn.execute("SELECT * FROM outcome_tasks")]
        index = {"by_id": {}, "by_pane": {}, "by_worktree": {}, "by_label": {}}
        for row in rows:
            index["by_id"].setdefault(row["task_id"], []).append(row)
            if row["herdr_session"] and row["pane_id"]:
                index["by_pane"].setdefault((row["herdr_session"], row["pane_id"]), []).append(row)
            if row["worktree"]:
                index["by_worktree"].setdefault(row["worktree"], []).append(row)
            if row["worker_label"]:
                index["by_label"].setdefault(row["worker_label"], []).append(row)
        return index

    @staticmethod
    def overlaps(task: dict, start: float | None, end: float | None, slack: float = 900.0, now: float | None = None) -> bool:
        t0, t1 = task["started_at"], task["ended_at"] if task["ended_at"] is not None else (now or time.time())
        if t0 is None:
            return True  # no time known for the task: the other evidence decides
        start = start if start is not None else t0
        end = end if end is not None else t1
        return start <= t1 + slack and end >= t0 - slack

    def link_one(self, session_id: str, tasks: dict, now: float) -> int:
        session = self.conn.execute("SELECT session_id, cwd, title, first_at, last_at, current_source_id FROM sessions WHERE session_id = ? AND machine = ''", (session_id,)).fetchone()
        if session is None:
            return 0
        found: dict[tuple[str, str], dict] = {}  # (home, task) -> {"strong": set, "weak": set}

        def add(task: dict, kind: str, basis: str, detail: str = "") -> None:
            entry = found.setdefault((task["home"], task["task_id"]), {"strong": set(), "weak": set(), "task": task, "detail": {}})
            entry[kind].add(basis)
            if detail:
                entry["detail"][basis] = detail

        start, end = session["first_at"], session["last_at"]
        # strong: the launch brief tells the worker to append to the task's status file (a captain's message that only mentions the path does not)
        for row in self.conn.execute("SELECT input, kind FROM turns WHERE session_id = ? AND source_id = ? AND idx < 4 AND input LIKE '%/state/%.status%'",
                                     (session_id, session["current_source_id"])):
            names = set(STATUS_APPEND.findall(row["input"]))
            if row["kind"] == "brief" or row["input"].startswith("FIRSTMATE_OP:"):
                names |= set(STATUS_PATH.findall(row["input"]))
            for name in names:
                for task in tasks["by_id"].get(name, []):
                    if self.overlaps(task, start, end, 86400):
                        add(task, "strong", "launch_brief", name)
        # strong: the session appended to the task's status file
        for row in self.conn.execute("SELECT step FROM tool_calls WHERE source_id = ? AND step LIKE '%.status%'", (session["current_source_id"],)):
            try:
                command = json.loads(row["step"]).get("c") or ""
            except (json.JSONDecodeError, ValueError, AttributeError):
                continue
            for name in set(STATUS_APPEND.findall(command)):
                for task in tasks["by_id"].get(name, []):
                    add(task, "strong", "status_append", name)
        # strong: the task's own Codex session file (state/<task>.codex-session) names the session
        for row in self.conn.execute("SELECT home, task_id FROM outcome_events WHERE kind = 'codex_session' AND key = ?", (session_id,)):
            for task in tasks["by_id"].get(row["task_id"], []):
                if task["home"] == row["home"]:
                    add(task, "strong", "codex_session", session_id)
        # strong: the task's pane was bound to the session while the task ran
        for row in self.conn.execute("SELECT herdr_session, pane_id, valid_from, valid_to FROM bindings WHERE session_id = ?", (session_id,)):
            for task in tasks["by_pane"].get((row["herdr_session"], row["pane_id"]), []):
                if self.overlaps(task, row["valid_from"], row["valid_to"], 600, now):
                    add(task, "strong", "pane_binding", f"{row['herdr_session']}:{row['pane_id']}")
        # weak: the session's folder is the task's worktree, its title is the task's worker label
        if session["cwd"]:
            for task in tasks["by_worktree"].get(session["cwd"], []):
                if self.overlaps(task, start, end, 900, now):
                    add(task, "weak", "worktree_cwd", session["cwd"])
        if session["title"]:
            for task in tasks["by_label"].get(session["title"], []):
                if self.overlaps(task, start, end, 3600, now):
                    add(task, "weak", "title_label", session["title"])
        self.conn.execute("DELETE FROM session_outcomes WHERE session_id = ?", (session_id,))
        if not found:
            return 0
        strong_tasks = {key for key, entry in found.items() if entry["strong"]}
        rival = len({task for _, task in strong_tasks}) > 1
        ranked = []
        for key, entry in found.items():
            task = entry["task"]
            if rival and entry["strong"]:
                link_conf = "low"  # two tasks claim the session on strong evidence: neither is stated
            elif entry["strong"]:
                link_conf = "high"
            elif len(entry["weak"]) >= 2:
                link_conf = "medium"
            else:
                link_conf = "low"
            if strong_tasks and not entry["strong"]:
                link_conf = "low"
            candidate = task["label"]
            order = {"high": 3, "medium": 2, "low": 1}
            label_conf = min(order[link_conf], order.get(task["label_confidence"], 0))
            conf = {3: "high", 2: "medium", 1: "low", 0: "unknown"}[label_conf]
            label = candidate if label_conf >= 2 else "unknown"
            ranked.append((order[link_conf], -(task["started_at"] or 0), key, entry, link_conf, label, conf, candidate))
        ranked.sort(reverse=True)
        for position, (_, _, key, entry, link_conf, label, conf, candidate) in enumerate(ranked):
            task = entry["task"]
            self.conn.execute(
                "INSERT INTO session_outcomes(session_id, home, task_id, link_basis, link_confidence, label, label_source, label_at, confidence, "
                "candidate_label, is_primary, rival, evidence, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (session_id, key[0], key[1], ",".join(sorted(entry["strong"]) + sorted(entry["weak"])), link_conf, label, task["label_source"] if label != "unknown" else None,
                 task["label_at"] if label != "unknown" else None, conf, candidate, int(position == 0), int(rival and bool(entry["strong"])),
                 jdump(entry["detail"]), now))
        return len(ranked)
