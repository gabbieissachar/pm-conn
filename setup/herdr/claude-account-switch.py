#!/usr/bin/env python3
"""Switch a Claude session to another account: copy its log and its `subagents` folder into the other account's config folder.

When an account hits its usage limit, a session goes on under another account by copying its log, and the `subagents` folder
beside it, into that account's config folder and resuming it there. This script does that copy and nothing else. It never
touches a running pane: it prepares the switch, checks the copy, and prints the command that resumes the session under the
target account. The reader store reads the two copies as one session (a copy that holds more is followed, README of the store).

    claude-account-switch.py <session id> --to <account> [--from <account>] [--fm-home <path>] [--pane <ref>] [--herdr-session <name>] [--execute] [--json]
    claude-account-switch.py --list-accounts [--json]

Without `--execute` nothing is written: the run lists every file it would copy. Accounts are named in the owner's account map
(`~/.config/conn/claude-accounts.json`): a name, a config folder and a kind, `work` or `personal`. A session is never copied
from a work account into a personal one, and that has no override. An account that is not in the map is refused, with the
line to add.

Only the session's log (`projects/<project folder>/<session id>.jsonl`) and the files under its `subagents` folder are read or
written, in the source and in the target. The project folder name is taken from where the source log is and reused for the
target. A file the target already holds is left alone when it is the same, and replaced when it is an earlier part of the
source's (the source is the same file, further on). The session's log or a subagent's `agent-<id>.jsonl` is also replaced,
after a backup beside it, when every line the target holds past the start the two share is bookkeeping: a record of a type that
is not a message, with no message uuid, such as the `cost-state` line Claude writes on exit. Anything else is a reason to stop, with
nothing written: a target that holds more than the source or differs from it in any other way, or an earlier part that was written
after the source. Every file is copied under a temporary name and renamed into place only when whole, the log last, so a run that
is cut leaves nothing half done and running it again finishes it. After a copy the plan is made again from fresh file stats and
every file must be byte-identical to the source's.

After the resume line the output names the next step: the organizer's `switch-restart` command, which does the whole chain in one
gated step (a handoff on the old account, then a fresh session on the target that reads it; the session is copied and resumed only
when the old account cannot answer), and the `handoff-restart` command for a session already resumed by hand. `--pane <pane id>:<first 8 characters of the session id>` and `--herdr-session <name>`
only fill those lines in; this script never touches a pane.

Nothing here prints conversation text, opens a pane or a socket, or starts a process. Of the target's lines past the shared
start it looks only at the record's type and whether it has a uuid.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import stat
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, NamedTuple

import claude_account_kit as KIT
import claude_config_dirs as claude_dirs
import transfer as TRANSFER

KINDS = ("work", "personal")
ACCOUNT_NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")
MAP_PARTS = (".config", "conn", "claude-accounts.json")
CHUNK = 1 << 20
MESSAGE_TYPES = ("user", "assistant", "system", "attachment")  # records of the conversation: never bookkeeping, with a uuid or without
BACKUP_MARK = ".before-switch-"  # a kept old copy is <file name><mark><UTC time>: not a .jsonl name, so nothing reads it as a session log
BACKUP_NAME = re.compile(re.escape(BACKUP_MARK) + r"[0-9]{8}T[0-9]{12}Z$")
PANE_REF = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:-]*:[A-Za-z0-9-]{8}$")  # <pane id>:<first 8 characters of the session id>, as handoff-restart reads it
HERDR_SESSION = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")
ORGANIZER = Path(__file__).resolve().with_name("workspace-organizer.py")
KIT_COMMAND = Path(__file__).resolve().with_name("claude-account-kit.py")
MAP_EXAMPLE = (
    '  {"accounts": {\n'
    '    "work":     {"config_dir": "~/.claude",          "kind": "work"},\n'
    '    "personal": {"config_dir": "~/.claude-personal", "kind": "personal"}\n'
    "  }}\n"
    'kind is "work" for an account your company manages and "personal" for any other.'
)


class SwitchError(RuntimeError):
    """An expected refusal, shown to the owner without a stack trace."""


class Account(NamedTuple):
    name: str
    folder: Path
    kind: str


def short(path: object) -> str:
    """A path as a person reads it: the home folder written `~`."""
    text = str(path)
    home = str(Path.home())
    if text == home or text.startswith(home.rstrip("/") + "/"):
        return "~" + text[len(home.rstrip("/")):]
    return text


def same_folder(left: object, right: object) -> bool:
    return os.path.realpath(str(left)) == os.path.realpath(str(right))


# ---- The account map and the guard ----------------------------------------------------------------------------------


def accounts_path() -> Path:
    """Where the owner's account map is. Fixed under the home folder: no option or variable names another file, because a
    different map would be a way round the guard."""
    return Path.home().joinpath(*MAP_PARTS)


def load_accounts() -> dict[str, Account]:
    path = accounts_path()
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        raise SwitchError(f"There is no account map at {short(path)}; setup/herdr/README.md shows how to write it.\nCreate it with the accounts you use, for example:\n{MAP_EXAMPLE}") from None
    except OSError as error:
        raise SwitchError(f"The account map {short(path)} cannot be read: {error.strerror or error}") from None
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        raise SwitchError(f"The account map {short(path)} must be a plain file, not a link or a folder.")
    if info.st_mode & 0o022:
        raise SwitchError(f"The account map {short(path)} can be written by other users. Run: chmod go-w {short(path)}")
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        raise SwitchError(f"The account map {short(path)} is not valid JSON ({error.__class__.__name__}).") from None
    entries = data.get("accounts") if isinstance(data, dict) else None
    if not isinstance(entries, dict) or not entries:
        raise SwitchError(f'The account map {short(path)} must hold an "accounts" object with at least one account; setup/herdr/README.md shows how to write it.\nFor example:\n{MAP_EXAMPLE}')
    accounts: dict[str, Account] = {}
    folders: dict[str, str] = {}
    for name, entry in entries.items():
        if not isinstance(name, str) or not ACCOUNT_NAME.match(name):
            raise SwitchError(f"The account name {name!r} in {short(path)} is not allowed: use lower case letters, digits and '-'.")
        if not isinstance(entry, dict) or entry.get("kind") not in KINDS:
            raise SwitchError(f'Account {name!r} in {short(path)} needs "kind": "work" or "personal".')
        folder_text = entry.get("config_dir")
        if not isinstance(folder_text, str) or not folder_text.startswith(("~", "/")):
            raise SwitchError(f'Account {name!r} in {short(path)} needs "config_dir": an absolute folder, or one starting with ~.')
        folder = Path(folder_text).expanduser()
        if not folder.is_absolute():
            raise SwitchError(f'The "config_dir" of account {name!r} in {short(path)} is not an absolute folder.')
        real = os.path.realpath(folder)
        if real in folders:
            raise SwitchError(f"Accounts {folders[real]!r} and {name!r} in {short(path)} name the same folder.")
        folders[real] = name
        accounts[name] = Account(name, folder, entry["kind"])
    return accounts


def add_hint(name: str, folder: object = None) -> str:
    shown = name if ACCOUNT_NAME.match(name) else "name"
    where = short(folder) if folder is not None else f"~/.claude-{shown}"
    return (
        "Add it to the map, for example:\n"
        f'  "{shown}": {{"config_dir": "{where}", "kind": "work or personal"}}\n'
        'kind is "work" for an account your company manages and "personal" for any other.'
    )


def known_folders() -> set[str]:
    return {os.path.realpath(folder) for folder in claude_dirs.claude_config_dirs()}


def resolve(name: str, accounts: dict[str, Account], role: str) -> Account:
    """The account a name stands for, whose folder must be a Claude config folder (one that holds `projects/`)."""
    if name not in accounts:
        raise SwitchError(f"Account {name!r} ({role}) is not in the account map {short(accounts_path())}.\n{add_hint(name)}")
    account = accounts[name]
    if os.path.realpath(account.folder) not in known_folders():
        if (account.folder / "projects").is_dir():
            raise SwitchError(
                f"The folder of account {name!r} ({short(account.folder)}) is not one of the Claude config folders this tool looks in: "
                "~/.claude, a ~/.claude-<name> folder, or the folder CLAUDE_CONFIG_DIR names when you run it. "
                f"Rename it to ~/.claude-<name> and change config_dir in {short(accounts_path())}."
            )
        raise SwitchError(
            f"The folder of account {name!r} ({short(account.folder)}) is not a Claude config folder here: it has no projects folder. "
            f"Check config_dir in {short(accounts_path())}; a new account needs Claude started once under it."
        )
    return account


def guard(source: Account, target: Account) -> None:
    """Work data stays in work accounts. There is no option that lifts this."""
    if source.kind == "work" and target.kind != "work":
        raise SwitchError(
            f"Refused: {source.name!r} is a work account and {target.name!r} is a personal one. Work data stays in work accounts, "
            "so a session is never copied from a work account into a personal one. This cannot be overridden."
        )


# ---- Finding the session --------------------------------------------------------------------------------------------


def suggested_name(folder: Path) -> str:
    base = re.sub(r"[^a-z0-9-]", "-", folder.name.lstrip(".").lower())
    base = re.sub(r"^claude-?", "", base).strip("-")
    return base or "other"


def find_source(session_id: str, target: Account, from_name: str | None, accounts: dict[str, Account]) -> Account | None:
    """The account the session is copied from, or None when the target is the only folder that holds it."""
    holders = claude_dirs.session_config_dirs(session_id)
    others = [folder for folder in holders if not same_folder(folder, target.folder)]
    if from_name is not None:
        source = resolve(from_name, accounts, "--from")
        if same_folder(source.folder, target.folder):
            raise SwitchError("--from and --to name the same account.")
        if not any(same_folder(folder, source.folder) for folder in others):
            raise SwitchError(f"Session {session_id} has no log under account {from_name!r}.")
        return source
    if not others:
        if holders:
            return None
        raise SwitchError(f"Session {session_id} is not in any Claude config folder on this machine.")
    by_folder = {os.path.realpath(account.folder): account for account in accounts.values()}
    named = [by_folder.get(os.path.realpath(folder)) for folder in others]
    if len(others) > 1:
        labels = [account.name if account else short(folder) for account, folder in zip(named, others)]
        raise SwitchError(f"Session {session_id} is in more than one other account ({', '.join(labels)}). Say which one with --from.")
    if named[0] is None:
        raise SwitchError(
            f"Session {session_id} lives in {short(others[0])}, which is not in the account map {short(accounts_path())}.\n"
            + add_hint(suggested_name(others[0]), others[0])
        )
    return named[0]


def find_log(folder: Path, session_id: str) -> Path:
    matches = sorted((folder / "projects").glob(f"*/{session_id}.jsonl"))
    if len(matches) != 1:
        raise SwitchError(f"Session {session_id} has {len(matches)} logs under {short(folder)}; a switch needs exactly one.")
    log = matches[0]
    if log.is_symlink() or not log.is_file():
        raise SwitchError(f"The log of session {session_id} is not a plain file (a link, for instance), so it is not copied.")
    return log


def subagent_files(session_dir: Path) -> list[tuple[str, Path]]:
    """Every regular file under a session's `subagents` folder as (path relative to the session's folder, path). A link, in
    the folder or below it, is refused: it could point anywhere on this machine. The backups this tool keeps there are not
    files of the session and are left out."""
    if os.path.islink(session_dir):
        raise SwitchError(f"{short(session_dir)} is a link, so its subagents are not copied.")
    folder = session_dir / "subagents"
    if not os.path.lexists(folder):
        return []
    if os.path.islink(folder) or not folder.is_dir():
        raise SwitchError(f"{short(folder)} is a link or not a folder, so it is not copied.")
    found: list[tuple[str, Path]] = []

    def unreadable(error: OSError) -> None:
        # os.walk skips a folder it cannot list unless told otherwise, which would leave files out of the plan and out of the check.
        raise SwitchError(f"{short(error.filename or folder)} cannot be read ({error.strerror or 'error'}), so the subagents folder is not copied.")

    for base, directories, files in os.walk(folder, followlinks=False, onerror=unreadable):
        for name in sorted(directories):
            if os.path.islink(os.path.join(base, name)):
                raise SwitchError(f"{short(os.path.join(base, name))} is a link, so the subagents folder is not copied.")
        for name in sorted(files):
            path = Path(base) / name
            if os.path.islink(path) or not path.is_file():
                raise SwitchError(f"{short(path)} is not a plain file, so the subagents folder is not copied.")
            if BACKUP_NAME.search(name):
                continue
            rel = TRANSFER.clean_relative(str(path.relative_to(session_dir)))
            if rel is None:
                raise SwitchError(f"{short(path)} has a name that cannot be copied.")
            found.append((rel, path))
    return sorted(found)


def compare_files(source: Path, target: Path) -> str:
    """How the target's bytes stand against the source's: `same`; `behind` (the target is a shorter start of the source);
    `ahead` (the source is a start of the target: it holds more); `diverged` (they differ inside what both hold)."""
    with open(source, "rb") as left_file, open(target, "rb") as right_file:
        while True:
            left, right = left_file.read(CHUNK), right_file.read(CHUNK)
            common = min(len(left), len(right))
            if left[:common] != right[:common]:
                return "diverged"
            if len(left) != len(right):
                return "behind" if len(left) > len(right) else "ahead"
            if not left:
                return "same"


def is_message_log(kind: str, path: Path) -> bool:
    """Whether a file is a log whose messages carry a uuid: the session's log, or a subagent's `agent-<id>.jsonl`. In any other
    file a line with no uuid may be content, so the bookkeeping rule does not reach it."""
    return kind == "log" or (path.name.startswith("agent-") and path.name.endswith(".jsonl"))


def is_bookkeeping(line: bytes) -> bool:
    """Whether a log line is proven to carry no message: a whole JSON record of some other type, with no message uuid. A line
    that cannot be read, or says no type, is not proven."""
    try:
        record = json.loads(line)
    except (ValueError, RecursionError):
        return False
    if not isinstance(record, dict) or "uuid" in record:
        return False
    kind = record.get("type")
    return isinstance(kind, str) and kind != "" and kind not in MESSAGE_TYPES


def bookkeeping_only(source: Path, target: Path) -> bool:
    """Whether every line the target holds past the lines it shares with the source from the start is bookkeeping."""
    with open(source, "rb") as left, open(target, "rb") as right:
        line = right.readline()
        while line and left.readline() == line:
            line = right.readline()
        while line:
            if not is_bookkeeping(line):
                return False
            line = right.readline()
    return True


# ---- The plan ---------------------------------------------------------------------------------------------------------


def resume_line(session_id: str, folder: Path, fm_home: object = None) -> str:
    """The command this tool prints and `switch-restart` types. For the default folder it also unsets CLAUDE_CONFIG_DIR, or a shell that exports it would
    resume under the old account. A subshell, not `env`, so the shell's own `claude` alias or function still applies, and the shell keeps its variable."""
    command = claude_dirs.claude_resume_command(session_id, folder, fm_home)
    return f"(unset CLAUDE_CONFIG_DIR; {command})" if claude_dirs.is_default_config_dir(folder) else command


def plan_switch(session_id: str, to_name: str, from_name: str | None = None, fm_home: object = None) -> dict[str, Any]:
    """Every check of a switch and the list of files with what would happen to each, with nothing written. `problems` is
    empty when the switch may go on; a refusal that stops the whole plan is raised as SwitchError."""
    if not claude_dirs.SESSION_ID_FILE.match(session_id or ""):
        raise SwitchError("A session id is 36 characters, like 11111111-2222-4333-8444-555555555555.")
    accounts = load_accounts()
    target = resolve(to_name, accounts, "--to")
    source = find_source(session_id, target, from_name, accounts)
    plan: dict[str, Any] = {
        "session_id": session_id,
        "from": source.name if source else None,
        "from_kind": source.kind if source else None,
        "from_folder": source.folder if source else None,
        "to": target.name,
        "to_kind": target.kind,
        "to_folder": target.folder,
        "key": None,
        "files": [],
        "extras": 0,
        "problems": [],
        "ahead": 0,
        "resume_command": resume_line(session_id, target.folder, fm_home),
        "fm_home": claude_dirs.fm_home_field(fm_home),
        "no_source": source is None,
    }
    if source is None:
        return plan
    guard(source, target)
    log = find_log(source.folder, session_id)
    key = log.parent.name
    if TRANSFER.clean_relative(key) is None or "/" in key:
        raise SwitchError(f"The project folder name of session {session_id} cannot be reused.")
    plan["key"] = key
    sources = [(f"{session_id}.jsonl", log, "log")] + [(f"{session_id}/{rel}", path, "side") for rel, path in subagent_files(log.parent / session_id)]
    target_projects = target.folder / "projects"
    target_project = target_projects / key
    if not TRANSFER.inside(target_projects, target_project):
        raise SwitchError(f"The project folder {key} in account {target.name!r} leads outside its projects folder, so nothing is copied.")
    ahead: list[int] = []  # where in `problems` the files are named that the target holds more of
    for rel, path, kind in sources:
        destination = target_project / rel
        item = {"rel": rel, "source": path, "target": destination, "size": path.stat().st_size, "kind": kind, "action": "new", "target_stat": None}
        plan["files"].append(item)
        if not os.path.lexists(destination):
            continue
        if os.path.islink(destination) or not destination.is_file() or not TRANSFER.inside(target_projects, destination):
            plan["problems"].append(f"{rel}: the target holds a link or something that is not a plain file in its place. Nothing was copied.")
            continue
        item["target_stat"] = (destination.stat().st_size, destination.stat().st_mtime_ns)
        relation = item["relation"] = compare_files(path, destination)
        if relation == "same":
            item["action"] = "same"
        elif relation == "behind":
            if destination.stat().st_mtime_ns > path.stat().st_mtime_ns:
                plan["problems"].append(
                    f"{rel}: the target's copy is an earlier part of the source's but was written after the source's last change. Nothing was copied."
                )
            else:
                item["action"] = "extend"
        elif is_message_log(kind, path) and bookkeeping_only(path, destination):
            item["action"] = "replace"  # no time rule: an old agent writes its exit records late, and the backup keeps them
        elif relation == "ahead":
            ahead.append(len(plan["problems"]))
            plan["problems"].append(
                f"{rel}: the target already holds more of it than the source ({destination.stat().st_size:,} bytes against {path.stat().st_size:,})."
            )
        else:
            plan["problems"].append(f"{rel}: the target's copy is not an earlier part of the source's: the two differ. Nothing was copied.")
    # What to do about them depends on every file, so it is said once all are compared.
    advice = (
        f"It was probably switched there before and continued there. Nothing was copied; to move it back, switch from {target.name!r} instead."
        if target_lacks_nothing(plan) else
        "But the target also lacks lines the source has, so neither account holds the whole session. Nothing was copied."
    )
    for index in ahead:
        plan["problems"][index] += f" {advice}"
    plan["ahead"] = len(ahead)
    plan["extras"] = count_extras(target_project / session_id, {rel for rel, _path, _kind in sources}, plan["problems"])
    return plan


def count_extras(target_session_dir: Path, wanted: set[str], problems: list[str]) -> int:
    """Files only the target holds under the session's `subagents` folder: they are left alone and counted."""
    try:
        present = {rel for rel, _path in subagent_files(target_session_dir)}
    except SwitchError as error:
        problems.append(f"in the target: {error}")
        return 0
    return len({f"{target_session_dir.name}/{rel}" for rel in present} - wanted)


def to_copy(plan: dict[str, Any]) -> list[dict[str, Any]]:
    return [item for item in plan["files"] if item["action"] != "same"]


def target_lacks_nothing(plan: dict[str, Any]) -> bool:
    """Whether the target holds the session log, and no file it holds lacks a line of the source's: each is the same, or the
    source's is a start of it. A subagent file the target does not hold at all is not looked at."""
    return all(
        item.get("relation") in ("same", "ahead") or (item["kind"] == "side" and "relation" not in item)
        for item in plan["files"]
    )


def holds_longer_copy(plan: dict[str, Any]) -> bool:
    """Every reason for the refusal is that the target already holds more of a file, and it lacks nothing of the source's:
    the one refusal after which resuming the target's copy is the right next step."""
    return bool(plan["problems"]) and plan["ahead"] == len(plan["problems"]) and target_lacks_nothing(plan)


def plan_state(plan: dict[str, Any]) -> str:
    if plan["problems"]:
        return "refused"
    return "ready" if to_copy(plan) else "up_to_date"


# ---- Writing, then checking --------------------------------------------------------------------------------------------


def apply_plan(plan: dict[str, Any]) -> None:
    """Copy what the plan says, the subagent files first and the log last, each renamed into place only when whole. A target
    file that is replaced is first copied beside itself; nothing is replaced when that copy fails."""
    if plan["problems"]:
        raise SwitchError(" ".join(plan["problems"]))
    pending = to_copy(plan)
    for item in [i for i in pending if i["kind"] == "side"] + [i for i in pending if i["kind"] == "log"]:
        if item["action"] == "replace":
            item["backup"] = keep_backup(item["target"])
        TRANSFER.copy_streaming(item["source"], item["target"], guard=still_as_planned(item))


def keep_backup(target: Path) -> Path:
    """A private copy of a target file beside it, under a name no other run has used."""
    backup = target.with_name(f"{target.name}{BACKUP_MARK}{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S%f')}Z")
    TRANSFER.copy_streaming(target, backup)
    return backup


def still_as_planned(item: dict[str, Any]):
    """A check run right before a file is renamed into place: the target must still be what the plan saw (absent for a new file,
    the same size and time for one that is extended or replaced). The plan and the copy are separate steps, and a file that
    appeared or grew in between is never replaced."""

    def guard() -> None:
        destination = item["target"]
        if item["action"] == "new":
            if os.path.lexists(destination):
                raise SwitchError(f"{item['rel']}: a file appeared in the target while the copy ran, so it was not replaced. Run the command again to see what is there.")
            return
        try:
            info = destination.stat()
        except OSError:
            raise SwitchError(f"{item['rel']}: the file in the target changed while the copy ran, so it was not replaced. Run the command again.") from None
        if (info.st_size, info.st_mtime_ns) != item["target_stat"]:
            raise SwitchError(f"{item['rel']}: the file changed in the target while the copy ran, so it was not replaced. Run the command again.")

    return guard


# ---- The next step ----------------------------------------------------------------------------------------------------


def next_steps(plan: dict[str, Any]) -> dict[str, str | None]:
    """The commands that go on after the copy, as text: `switch_restart` does the whole chain in one gated step (a handoff on the old account,
    then a fresh session on the target; a copy only when the old account cannot answer), `handoff_restart` is for a session already resumed by hand. This script
    never runs either and never touches a pane: `pane` and `herdr_session` (the options of this run) only fill the lines in, and a line that
    lacks one shows a placeholder. Nothing is offered when there is nothing to resume (no copy, or a refusal)."""
    none: dict[str, str | None] = {"switch_restart": None, "handoff_restart": None}
    if plan["no_source"] or (plan["problems"] and not holds_longer_copy(plan)):
        return none
    session = shlex.quote(plan["herdr_session"]) if plan.get("herdr_session") else "<herdr session>"
    pane = plan.get("pane") or "<pane id>:<first 8 characters of the session id>"
    base = f"python3 {shlex.quote(str(ORGANIZER))} --session {session}"
    home = f" --fm-home {shlex.quote(plan['fm_home'])}" if plan["fm_home"] else ""
    return {
        "switch_restart": None if plan["problems"] else f"{base} switch-restart --pane {pane} --to {plan['to']}{home}",
        "handoff_restart": f"{base} handoff-restart --pane {pane}",
    }


# ---- The kit ------------------------------------------------------------------------------------------------------------


def kit_command(*words: str) -> str:
    return " ".join(["python3", shlex.quote(str(KIT_COMMAND)), *words])


def kit_status(plan: dict[str, Any]) -> dict[str, Any]:
    """The kit of the target account, for the preview and `--json`: what it lacks by name, and what the switch-and-restart chain needs
    there. A kit file that cannot be used is reported (`error`) and never stops the switch. Reads only the kit file, the target's
    settings.json and its skill links; nothing is written and no value of settings.json other than the kit's hooks is looked at."""
    target = Account(plan["to"], plan["to_folder"], plan["to_kind"])
    try:
        found = KIT.summary(KIT.load_kit(), target)
        found["error"] = None
    except KIT.KitError as error:
        found = {"kit_file": None, "missing": [], "differs": [], "not_installed": [], "dangling": [], "work_only": [], "blocked": [], "problems": [], "chain_gaps": [], "chain_gap_ids": [], "error": str(error)}
    found["target"] = plan["to"]
    return found


def kit_apply(plan: dict[str, Any]) -> dict[str, Any]:
    """Put what the kit lacks into the target account, as `--execute` does after the copy and its byte check and before it prints the resume line.
    Only the `hooks` key of the target's settings.json and links under its skills folder are written (claude_account_kit.apply_account: a dated
    backup, a journal, an atomic write, a file that changed since the plan refused). A refusal never undoes the copy: it is reported, and the
    caller decides what it means (`switch-restart` stops there). `state` is no_kit, applied, nothing or refused."""
    target = Account(plan["to"], plan["to_folder"], plan["to_kind"])
    try:
        kit = KIT.load_kit()
        if kit is None:
            return {"state": "no_kit", "result": None, "error": None}
        result = KIT.apply_account(kit, target)
        return {"state": "applied" if result["changed"] else "nothing", "result": result, "error": None}
    except KIT.KitError as error:
        return {"state": "refused", "result": None, "error": str(error)}
    except OSError as error:
        return {"state": "refused", "result": None, "error": f"{error.strerror or error}"}


def kit_lines(plan: dict[str, Any]) -> list[str]:
    kit = plan.get("kit")
    if not kit:
        return []
    name = plan["to"]
    lines: list[str] = []
    applied = plan.get("kit_result")
    if applied and applied["state"] == "refused":
        lines.append(f"Kit not applied: {applied['error']}")
        lines.append(f"Nothing in settings.json was overwritten. See what is missing with: {kit_command('show', '--account', name)}")
    elif applied and applied["state"] in ("applied", "nothing"):
        lines += KIT.render_apply(applied["result"])
    if kit["error"]:
        return lines + [f"Kit not checked: {kit['error']}"]
    if not kit["kit_file"]:
        lines.append(f"No kit file yet ({short(KIT.kit_path())}), so the hooks and skills of account {name!r} are not checked. Make one from an account that has what you want: {kit_command('init', '--from', '<account>')}")
    else:
        gaps = [f"{label}: {', '.join(kit[key])}" for key, label in (("missing", "missing"), ("blocked", "blocked"), ("differs", "differs"), ("dangling", "dangling link"), ("not_installed", "not installed here"), ("work_only", "work accounts only")) if kit[key]]
        if gaps:
            lines.append(f"Kit for account {name!r}: {'; '.join(gaps)}. See the changes with: {kit_command('show', '--account', name)}")
        else:
            lines.append(f"Kit for account {name!r}: all there.")
        lines += [f"  {problem}" for problem in kit["problems"]]
    if kit["chain_gaps"]:
        lines.append(f"The switch-and-restart chain needs {' and '.join(kit['chain_gaps'])} in account {name!r}.")
    return lines


# ---- Words ------------------------------------------------------------------------------------------------------------


def megabytes(size: int) -> str:
    return f"{size / 1_000_000:.1f} MB" if size >= 100_000 else f"{size:,} bytes"


def reader_finds(folder: object) -> bool:
    """Whether the transcript reader (setup/transcript-reader: otherClaudeHomes) finds a config folder by itself: ~/.claude, or a folder named
    ~/.claude<anything> right in the home folder (the copy gives it a projects/ folder). Any other folder it reads only when the reader is
    started with that folder in CONN_READER_CLAUDE_HOMES (or as its own CLAUDE_CONFIG_DIR), which this script cannot see."""
    path = Path(os.path.abspath(Path(str(folder)).expanduser()))
    home = Path(os.path.abspath(Path.home()))
    return path.parent == home and path.name.startswith(".claude")


READER_HINT = ("The transcript reader does not look in {folder} by itself, so the session will not show there under this account. "
               "Start the reader with CONN_READER_CLAUDE_HOMES={absolute} (an absolute path; setup/transcript-reader/README.md), or name the account's folder ~/.claude-<name>.")


def render(plan: dict[str, Any], executed: bool, checked: bool = False) -> str:
    applied = plan.get("kit_result")
    nothing = "Nothing was copied." if applied and applied["state"] == "applied" else "Nothing was written."
    lines = [f"Session {plan['session_id']}"]
    if plan["no_source"]:
        lines.append(f"  Only account {plan['to']!r} ({plan['to_kind']}) holds this session, so there is no other copy to bring over. {nothing}")
    else:
        lines.append(f"  from account {plan['from']!r} ({plan['from_kind']})  {short(plan['from_folder'])}")
        lines.append(f"  to account   {plan['to']!r} ({plan['to_kind']})  {short(plan['to_folder'])}")
        lines.append(f"  project folder  {plan['key']}")
        pending = to_copy(plan)
        if plan["problems"]:
            lines.append("Refused, nothing was written:")
            lines += [f"  {problem}" for problem in plan["problems"]]
        elif not pending:
            lines.append(f"The copy under account {plan['to']!r} is already up to date. {nothing}")
        else:
            lines.append("Copied:" if executed else "Preview only, nothing is written. Add --execute to copy:")
            for item in plan["files"]:
                lines.append(f"  {item['action']:<7} {item['rel']}  {item['size']:,} bytes")
                if item["action"] == "replace":
                    kept = item.get("backup")
                    lines.append(
                        f"          the target's old copy is kept beside it as {kept.name}" if kept else
                        "          the target's copy has only bookkeeping lines of its own: it is kept as a backup beside it, then replaced"
                    )
            total = sum(item["size"] for item in pending)
            lines.append(f"  {len(pending)} of {len(plan['files'])} files to copy, {megabytes(total)}.")
        if plan["extras"]:
            lines.append(f"  {plan['extras']} files only the target holds under subagents are left alone.")
        if checked:
            lines.append("Checked: every file in the target is byte-identical to the source's.")
    if plan["problems"] and not holds_longer_copy(plan):
        return "\n".join(lines)
    lines += kit_lines(plan)
    if plan["problems"]:
        lines.append(f"Account {plan['to']!r} holds the longer copy. To go on with it there, resume it in the folder the session started in:")
    else:
        lines.append(f"Resume it under account {plan['to']!r}, in the folder the session started in:")
    lines.append(f"  {plan['resume_command']}")
    if plan["fm_home"] is None:
        lines.append("No --fm-home was given: a session that was started with FM_HOME set needs --fm-home <path> to resume under its home.")
    if not reader_finds(plan["to_folder"]):
        lines.append(READER_HINT.format(folder=short(plan["to_folder"]), absolute=os.path.abspath(Path(str(plan["to_folder"])).expanduser())))
    steps = next_steps(plan)
    if steps["switch_restart"]:
        lines.append("Or do the whole chain in one gated step (a handoff on the old account, then a fresh session on the new one; the session is copied only when the old account cannot answer; a preview until --execute --confirm is added):")
        lines.append(f"  {steps['switch_restart']}")
    if steps["handoff_restart"]:
        lines.append("Resumed it by hand already? When the session is idle, hand off and start fresh:")
        lines.append(f"  {steps['handoff_restart']}")
    return "\n".join(lines)


def as_json(plan: dict[str, Any] | None, message: str | None = None, session_id: str | None = None, to: str | None = None) -> dict[str, Any]:
    if plan is None:
        return {
            "session_id": session_id, "from": None, "to": to, "state": "refused", "files": 0, "bytes": 0,
            "new": 0, "extend": 0, "replace": 0, "same": 0, "problems": [message or "refused"], "resume_command": None,
            "next_step": None, "next_step_after_resume": None, "kit": None,
        }
    counts = {name: sum(1 for item in plan["files"] if item["action"] == name) for name in ("new", "extend", "replace", "same")}
    steps = next_steps(plan)
    return {
        "session_id": plan["session_id"], "from": plan["from"], "to": plan["to"], "from_kind": plan["from_kind"], "to_kind": plan["to_kind"],
        "state": plan_state(plan), "files": len(plan["files"]), "bytes": sum(item["size"] for item in to_copy(plan)),
        **counts, "problems": list(plan["problems"]),
        "resume_command": plan["resume_command"] if not plan["problems"] or holds_longer_copy(plan) else None,
        "reader_finds": reader_finds(plan["to_folder"]),
        "next_step": steps["switch_restart"],
        "next_step_after_resume": steps["handoff_restart"],
        "kit": plan.get("kit"),
    }


# ---- Command line -------------------------------------------------------------------------------------------------------


def parser() -> argparse.ArgumentParser:
    command = argparse.ArgumentParser(
        prog="claude-account-switch.py",
        allow_abbrev=False,
        description=(
            "Copy a Claude session's log and its subagents folder into another account's config folder, check the copy and print "
            "the command that resumes it there. It never touches a running pane. Without --execute nothing is written."
        ),
    )
    command.add_argument("session_id", nargs="?", help="the Claude session id (36 characters)")
    command.add_argument("--to", metavar="ACCOUNT", help="the account to switch to: a name in the account map")
    command.add_argument("--from", dest="source", metavar="ACCOUNT", help="the account the session is in, when more than one other account holds it")
    command.add_argument("--fm-home", metavar="PATH", help="the FM_HOME the session was started with, put in the resume command")
    command.add_argument("--pane", metavar="REF", help="the pane the session runs in, <pane id>:<first 8 characters of the session id>: only written into the next-step lines")
    command.add_argument("--herdr-session", metavar="NAME", help="the Herdr session the pane is in: only written into the next-step lines")
    command.add_argument("--execute", action="store_true", help="copy the files (without it the run is a preview)")
    command.add_argument("--json", action="store_true", help="print the preview, or the account list, as one JSON object (never writes)")
    command.add_argument("--list-accounts", action="store_true", help="list the accounts in the account map and stop")
    return command


def list_accounts(as_data: bool) -> int:
    try:
        accounts = load_accounts()
    except SwitchError as error:
        if as_data:
            print(json.dumps({"accounts": [], "error": str(error)}))
        else:
            print(error, file=sys.stderr)
        return 1
    if as_data:
        print(json.dumps({"accounts": [{"name": item.name, "kind": item.kind} for item in accounts.values()]}))
    else:
        print(f"Accounts in {short(accounts_path())}:")
        for item in accounts.values():
            print(f"  {item.name:<16} {item.kind:<9} {short(item.folder)}")
    return 0


def run_switch(session_id: str, to: str, source: str | None = None, fm_home: object = None, pane: str | None = None, herdr_session: str | None = None, execute: bool = False) -> dict[str, Any]:
    """One switch as the command line runs it, returned instead of printed (so `switch-restart` in the organizer can run exactly this).
    Without `execute` nothing is written. With it: copy and byte-check what the plan says, then apply the kit to the target account (planned first, so
    the preview showed it), then the lines that name the resume command. `code`, `out` and `err` are what `main` prints; `copied` says a copy was made and
    `kit_result` what the kit did (`state` no_kit, applied, nothing or refused). A refusal that stops the whole plan is raised as SwitchError."""
    plan = plan_switch(session_id, to, source, fm_home)
    plan["pane"], plan["herdr_session"] = pane, herdr_session
    blocked = bool(plan["problems"]) and not holds_longer_copy(plan)
    if not blocked:
        plan["kit"] = kit_status(plan)  # a session only the target holds is switched too: the kit is applied at --execute, so the preview shows it
    outcome: dict[str, Any] = {"plan": plan, "copied": False, "kit_result": None, "code": 1 if plan["problems"] else 0, "out": "", "err": ""}
    if execute and not plan["problems"] and not plan["no_source"] and to_copy(plan):
        apply_plan(plan)
        after = plan_switch(session_id, to, source, fm_home)
        if after["problems"] or to_copy(after):
            outcome.update(
                code=1, out=render(plan, executed=True),
                err=(
                    f"The copy is not complete: the source changed while it was copied (is the old agent still running?), and {len(to_copy(after))} "
                    "file(s) now differ. What was copied is a true start of it. Stop the old agent and run the same command again to finish."
                ),
            )
            return outcome
        outcome.update(copied=True, code=0)
    if execute and not blocked:
        plan["kit_result"] = outcome["kit_result"] = kit_apply(plan)
        if plan["kit_result"]["state"] in ("applied", "nothing"):
            plan["kit"] = kit_status(plan)
    outcome["out"] = render(plan, executed=outcome["copied"], checked=outcome["copied"])
    return outcome


def main(argv: list[str] | None = None) -> int:
    command = parser()
    args = command.parse_args(argv)
    if args.list_accounts:
        if args.session_id or args.to or args.source or args.fm_home or args.execute:
            command.error("--list-accounts takes no other option")
        return list_accounts(args.json)
    if not args.session_id or not args.to:
        command.error("a session id and --to <account> are needed")
    if args.json and args.execute:
        command.error("--json only previews: it cannot be combined with --execute")
    if args.fm_home is not None and claude_dirs.fm_home_field(args.fm_home) is None:
        command.error("--fm-home must be an absolute path")
    if args.pane is not None and not PANE_REF.match(args.pane):
        command.error("--pane must look like <pane id>:<first 8 characters of the session id>, for example w1:p2:0b407c12")
    if args.herdr_session is not None and not HERDR_SESSION.match(args.herdr_session):
        command.error("--herdr-session must be a Herdr session name: letters, digits, '.', '_' and '-'")
    try:
        outcome = run_switch(args.session_id, args.to, args.source, args.fm_home, args.pane, args.herdr_session, args.execute)
        if args.json:
            print(json.dumps(as_json(outcome["plan"])))
            return outcome["code"]
        print(outcome["out"])
        if outcome["err"]:
            print(outcome["err"], file=sys.stderr)
        return outcome["code"]
    except (SwitchError, TRANSFER.TransferError, OSError) as error:
        if args.json:
            print(json.dumps(as_json(None, str(error), args.session_id, args.to)))
        else:
            print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
