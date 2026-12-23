"""One small kit of skills and hooks, kept the same in every Claude account, so a session switched to another account lacks nothing.

The accounts on one machine are separate config folders (`~/.claude`, `~/.claude-personal`, ...). Their hooks and skills come from separate installers
that each decide where to write, so a switched session can land in an account without the hooks or skills the work needs. The kit is the owner's own
short list of what every account must hold. It is deliberately small (the answers of the owner): two skills, `handoff` and `adaptive-grill-me-review`
(links into `~/.agents/skills`), and the hooks of five roles that the switch-and-restart chain and the reader need:

    fm-prompt             UserPromptSubmit  fm-session hook --claude
    fm-wake               Stop              fm-session hook --claude-wake
    fm-sendmessage-guard  PreToolUse        fm-sendmessage-guard.sh --claude  (matcher SendMessage)
    reader-capture:<Event> the reader store's capture hook, one entry for each of its ten events (capture_hook.py)
    herdr-state           SessionStart      herdr-agent-state.sh (Herdr's agent state hook)

A hook is recognised by its role (the program and its arguments), never by its whole line, because the paths differ per machine. The one line that is
matched whole, apart from its path, is the guarded form of the state hook (`GUARDED_STATE`), which runs the script only when it is there. A kit file can
only hold these roles: a command that is none of them is refused when the file is read, so the kit can never make this tool write an arbitrary command
into a settings file. Notification and tool-hint hooks, plugins and the global instructions file are not part of it.

The kit file is `~/.config/conn/claude-kit.json`: a plain file that only the owner can write (the account map's checks), at a fixed path that no option
or variable moves. `init` writes it from a reference account's `hooks`; `check`, `show` and `apply` compare it with an account.

What this module opens: the kit file, and in an account's config folder only `settings.json` (and the backup and journal `apply` writes beside it) and
the links under `skills/`. It never opens `.claude.json`, a login or token file, `remote-settings.json`, `policy-limits.json` or a managed policy file
(`_check_name` refuses them), and it prints only kit entries: the value of any other key of `settings.json` (`env`, `permissions`, `model`, ...) is read
into memory with the file and never shown or logged. `apply` merges only the `hooks` key, by command identity, appends and never replaces or reorders,
keeps the file's key order and indentation, writes a dated backup and a journal of exactly what it added, re-reads the file right before the atomic
write and refuses when it changed since the plan. `undo` removes exactly what the journal lists. A `work_only` entry is never put into a personal
account (the account map's kinds, as the switch tool's guard reads them), and nothing lifts that.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Callable, Iterable

VERSION = 1
KIT_PARTS = (".config", "conn", "claude-kit.json")
SETTINGS = "settings.json"
BACKUP_INFIX = ".conn-kit-backup-"
JOURNAL_INFIX = ".conn-kit-added-"
SKILL_NAME = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
ESSENTIAL_SKILLS = ("handoff", "adaptive-grill-me-review")
CAPTURE_EVENTS = ("SessionStart", "InstructionsLoaded", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "SubagentStop", "Stop", "PreCompact", "SessionEnd")
INTERPRETERS = ("python3", "python", "bash", "sh", "zsh")
HOOK_KEYS = {"type", "command", "timeout", "async", "asyncRewake"}  # what a kit hook object may carry, all plain values
KIT_KEYS = {"version", "reference", "skills", "hooks"}
# The files this module may open, by name: anything else in a config folder (a login, `.claude.json`, a policy file) is refused before an open.
FORBIDDEN_NAMES = {".claude.json", "remote-settings.json", "policy-limits.json"}
CHAIN_NEEDS = (("skill", "handoff"), ("hook", "herdr-state"))  # what `handoff-restart` needs in the account it runs under

EXAMPLE_KIT = (
    '  {"version": 1, "reference": "work",\n'
    '   "skills": [{"name": "handoff", "source": "~/.agents/skills/handoff", "work_only": false}],\n'
    '   "hooks": [{"id": "fm-prompt", "event": "UserPromptSubmit", "matcher": null,\n'
    '              "hook": {"type": "command", "command": "~/.local/bin/fm-session hook --claude"}, "work_only": false}]}'
)


class KitError(RuntimeError):
    """An expected refusal, shown to the owner without a stack trace."""


def short(path: object) -> str:
    """A path as a person reads it: the home folder written `~`."""
    text = str(path)
    home = str(Path.home())
    if text == home or text.startswith(home.rstrip("/") + "/"):
        return "~" + text[len(home.rstrip("/")):]
    return text


def kit_path() -> Path:
    """Where the owner's kit file is. Fixed under the home folder: no option or variable names another file."""
    return Path.home().joinpath(*KIT_PARTS)


def _check_name(path: Path) -> None:
    """Refuse to open a file this module has no business with: a login, `.claude.json`, a policy file, or anything but settings.json,
    its dated backup and journal, and the kit file."""
    name = path.name
    allowed = name == SETTINGS or name.startswith(SETTINGS + ".conn-kit-") or name == KIT_PARTS[-1]
    if name in FORBIDDEN_NAMES or name.startswith("managed-") or not allowed:
        raise KitError(f"The kit never opens {name!r}.")


def _read_bytes(path: Path) -> bytes:
    _check_name(path)
    with open(path, "rb") as handle:
        return handle.read()


# ---- Roles ----------------------------------------------------------------------------------------------------------------


def _words(command: object) -> list[str] | None:
    if not isinstance(command, str) or not command.strip():
        return None
    try:
        return shlex.split(command)
    except ValueError:
        return None


SAFE_WORD = re.compile(r"^[A-Za-z0-9_./~+@%:=, -]+$")  # a program or script word the shell cannot make run something else: no $, backtick, quote, ; & | < > ( ) or newline
CAPTURE_TAIL = ["2>/dev/null;", "exit", "0"]  # what capture-install writes after the script
# `[ ! -f "<script>" ] || exec bash "<script>" session`, that line only, matched raw because splitting it into words loses the quoting: the same
# script both times, double-quoted, an absolute path or one under $HOME, no other expansion, and nothing before or after.
GUARDED_STATE = re.compile(r'\[ ! -f "(?P<script>(?:\$HOME)?/(?:[^"$`\\\n]*/)?herdr-agent-state\.sh)" \] \|\| exec bash "(?P=script)" session')


def _guarded_state(command: object) -> str | None:
    """The script of a guarded state hook line, or None. Only what a shell takes as space is trimmed."""
    found = GUARDED_STATE.fullmatch(command.strip(" \t\n")) if isinstance(command, str) else None
    return found["script"] if found else None


def _runs_nothing(hook: dict[str, Any]) -> bool:
    """A guarded state hook whose script is not on this machine. It does nothing, without a word, so it counts for nothing."""
    command = hook.get("command")
    return _guarded_state(command) is not None and bool(missing_needs(command))


def role_of(event: object, matcher: object, hook: object) -> str | None:
    """The kit role of a hook (its id), or None for a hook that is none of the five. Recognised by program and arguments, and only with the exact tail
    each role has (nothing after a script but what that role's installer writes), so a line with a second command in it is no role."""
    command = hook.get("command") if isinstance(hook, dict) else None
    if event == "SessionStart" and _guarded_state(command):
        return "herdr-state"
    words = _words(command)
    if not words or not isinstance(event, str) or not all(SAFE_WORD.match(word) for word in words[:2]):
        return None
    program = os.path.basename(words[0])
    rest = words[1:]
    if program == "fm-session" and event == "UserPromptSubmit" and rest == ["hook", "--claude"]:
        return "fm-prompt"
    if program == "fm-session" and event == "Stop" and rest == ["hook", "--claude-wake"]:
        return "fm-wake"
    if program == "fm-sendmessage-guard.sh" and event == "PreToolUse" and matcher == "SendMessage" and rest == ["--claude"]:
        return "fm-sendmessage-guard"
    if program in ("python3", "python") and rest and os.path.basename(rest[0]) == "capture_hook.py" and event in CAPTURE_EVENTS and rest[1:] in ([], CAPTURE_TAIL):
        return f"reader-capture:{event}"
    if program in ("bash", "sh", "zsh") and rest and os.path.basename(rest[0]) == "herdr-agent-state.sh" and event == "SessionStart" and rest[1:] in ([], ["session"]):
        return "herdr-state"
    return None


def missing_needs(command: str) -> list[str]:
    """What a hook command runs that is not on this machine: its program (an absolute path, or one starting with ~, that is not an executable file,
    or a name not on PATH) and, for an interpreter, its script. Such a hook is reported and never written: it would fail on every prompt."""
    guarded = _guarded_state(command)
    words = ["bash", guarded.replace("$HOME", "~", 1)] if guarded else _words(command)
    if not words:
        return ["a command that cannot be read"]
    missing: list[str] = []
    program = os.path.expanduser(words[0])
    if "/" in program:
        if not (os.path.isfile(program) and os.access(program, os.X_OK)):
            missing.append(short(program))
    elif shutil.which(program) is None:
        missing.append(program)
    script = os.path.expanduser(words[1]) if len(words) > 1 else ""
    if os.path.basename(program) in INTERPRETERS and script and not script.startswith("-") and "/" in script:
        if not os.path.isfile(script):
            missing.append(short(script))
    return missing


# ---- The kit file ---------------------------------------------------------------------------------------------------------


def _scalar(value: object) -> bool:
    return isinstance(value, (str, int, float, bool)) and not isinstance(value, type(None))


def validate_kit(data: object, where: str) -> dict[str, Any]:
    if not isinstance(data, dict) or set(data) - KIT_KEYS:
        raise KitError(f"The kit {where} may hold only version, reference, skills and hooks.")
    if data.get("version") != VERSION:
        raise KitError(f'The kit {where} needs "version": {VERSION}.')
    skills, hooks = data.get("skills", []), data.get("hooks", [])
    if not isinstance(skills, list) or not isinstance(hooks, list):
        raise KitError(f"The kit {where}: skills and hooks must be lists.")
    seen: set[str] = set()
    for item in skills:
        if not isinstance(item, dict) or set(item) - {"name", "source", "work_only"}:
            raise KitError(f"The kit {where}: a skill holds only name, source and work_only.")
        name, source = item.get("name"), item.get("source")
        if not isinstance(name, str) or not SKILL_NAME.match(name) or name in seen:
            raise KitError(f"The kit {where}: a skill name must be unique and use lower case letters, digits, '.', '_' and '-'.")
        seen.add(name)
        if not isinstance(source, str) or not source.startswith(("~", "/")):
            raise KitError(f"The kit {where}: the source of skill {name!r} must be an absolute folder, or one starting with ~.")
        if not isinstance(item.get("work_only", False), bool):
            raise KitError(f"The kit {where}: work_only of skill {name!r} must be true or false.")
    ids: set[str] = set()
    for item in hooks:
        if not isinstance(item, dict) or set(item) - {"id", "event", "matcher", "hook", "work_only"}:
            raise KitError(f"The kit {where}: a hook holds only id, event, matcher, hook and work_only.")
        hook = item.get("hook")
        if not isinstance(hook, dict) or hook.get("type") != "command" or set(hook) - HOOK_KEYS or not all(_scalar(value) for value in hook.values()):
            raise KitError(f"The kit {where}: hook {item.get('id')!r} must be a command hook with plain values (type, command, timeout, async, asyncRewake).")
        matcher = item.get("matcher")
        if matcher is not None and not isinstance(matcher, str):
            raise KitError(f"The kit {where}: the matcher of hook {item.get('id')!r} must be a string or null.")
        role = role_of(item.get("event"), matcher, hook)
        if role is None or role != item.get("id"):
            raise KitError(
                f"The kit {where}: hook {item.get('id')!r} is not one of the five roles this kit holds (fm-prompt, fm-wake, fm-sendmessage-guard, reader-capture, herdr-state) on its event, "
                "so it is refused."
            )
        if role in ids:
            raise KitError(f"The kit {where}: hook {role!r} appears twice.")
        ids.add(role)
        if not isinstance(item.get("work_only", False), bool):
            raise KitError(f"The kit {where}: work_only of hook {role!r} must be true or false.")
    return data


def load_kit() -> dict[str, Any] | None:
    """The owner's kit, or None when there is no kit file yet. A file that is a link, other users can write, or is not valid is refused."""
    path = kit_path()
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise KitError(f"The kit {short(path)} cannot be read: {error.strerror or error}") from None
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        raise KitError(f"The kit {short(path)} must be a plain file, not a link or a folder.")
    if info.st_mode & 0o022:
        raise KitError(f"The kit {short(path)} can be written by other users. Run: chmod go-w {short(path)}")
    try:
        data = json.loads(_read_bytes(path))
    except (OSError, ValueError) as error:
        raise KitError(f"The kit {short(path)} is not valid JSON ({error.__class__.__name__}).") from None
    return validate_kit(data, short(path))


def write_kit(kit: dict[str, Any], replace: bool = False) -> Path:
    """Write the kit file privately and atomically. An existing kit is replaced only when `replace` says so."""
    path = kit_path()
    validate_kit(kit, "to write")
    if os.path.lexists(path) and not replace:
        raise KitError(f"There is already a kit at {short(path)}. Add --replace to overwrite it (read it first: it is yours).")
    path.parent.mkdir(parents=True, exist_ok=True)
    _atomic_write(path, (json.dumps(kit, indent=2, ensure_ascii=False) + "\n").encode(), 0o600)
    return path


# ---- settings.json ---------------------------------------------------------------------------------------------------------


class Settings:
    """What a config folder's `settings.json` holds, as far as the kit looks: the bytes' hash, the parsed object (kept whole so a write keeps every
    key), and how the file is laid out. Nothing here is ever printed."""

    def __init__(self, folder: Path):
        self.path = folder / SETTINGS
        self.exists = os.path.lexists(self.path)
        self.is_link = self.exists and os.path.islink(self.path)
        self.data: dict[str, Any] = {}
        self.sha = "absent"
        self.indent: int | str | None = 2
        self.newline = True
        self.rewrites_exactly = True
        self.mode = 0o600
        if not self.exists:
            return
        if not os.path.isfile(self.path):
            raise KitError(f"{short(self.path)} is not a plain file.")
        raw = _read_bytes(self.path)
        self.sha = hashlib.sha256(raw).hexdigest()
        self.mode = stat.S_IMODE(os.stat(self.path).st_mode)
        try:
            text = raw.decode("utf-8")
            data = json.loads(text)
        except ValueError:
            raise KitError(f"{short(self.path)} is not valid JSON, so the kit leaves it alone.") from None
        if not isinstance(data, dict):
            raise KitError(f"{short(self.path)} is not a JSON object, so the kit leaves it alone.")
        if "hooks" in data and not isinstance(data["hooks"], dict):
            raise KitError(f"The hooks of {short(self.path)} are not an object, so the kit leaves it alone.")
        self.data = data
        found = re.search(r"\n([ \t]+)\S", text)
        self.indent = ("\t" if found.group(1).startswith("\t") else len(found.group(1))) if found else (2 if "\n" in text.strip() else None)
        self.newline = text.endswith("\n")
        self.rewrites_exactly = self.render(data) == text

    def render(self, data: dict[str, Any]) -> str:
        text = json.dumps(data, indent=self.indent, ensure_ascii=False)
        return text + ("\n" if self.newline else "")

    def hook_entries(self) -> Iterable[tuple[str, str | None, dict[str, Any]]]:
        """(event, matcher, hook) for every command hook the file holds."""
        for event, groups in (self.data.get("hooks") or {}).items():
            for group in groups if isinstance(groups, list) else []:
                hooks = group.get("hooks") if isinstance(group, dict) else None
                matcher = group.get("matcher") if isinstance(group, dict) else None
                for hook in hooks if isinstance(hooks, list) else []:
                    if isinstance(hook, dict):
                        yield event, matcher if isinstance(matcher, str) else None, hook


def _atomic_write(path: Path, payload: bytes, mode: int) -> None:
    _check_name(path)
    handle, temporary = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(handle, "wb") as out:
            out.write(payload)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    except BaseException:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


def _new_file(path: Path, payload: bytes, mode: int = 0o600) -> None:
    """A file that must not exist yet (a dated backup or journal)."""
    _check_name(path)
    descriptor = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode)
    with os.fdopen(descriptor, "wb") as out:
        out.write(payload)
        out.flush()
        os.fsync(out.fileno())


# ---- Comparing an account with the kit ---------------------------------------------------------------------------------------


def _allowed(entry: dict[str, Any], kind: str) -> bool:
    return not entry.get("work_only", False) or kind == "work"


def _expanded(source: str) -> Path:
    return Path(source).expanduser()


def evaluate(kit: dict[str, Any], folder: Path, kind: str) -> dict[str, Any]:
    """Where one account stands against the kit, by entry: `ok`, `missing`, `differs` (a hook of the same role with another line or matcher: left alone),
    `dangling` (a skill link to a folder that is gone: left alone), `not_installed` (the program, script or skill source is not on this machine: never
    written) and `work_only` (not for a personal account: never written). Reads only settings.json and the skill links."""
    settings = Settings(folder)
    present = [(event, matcher, hook) for event, matcher, hook in settings.hook_entries() if not _runs_nothing(hook)]
    hooks: list[dict[str, Any]] = []
    for item in kit["hooks"]:
        entry = {"id": item["id"], "event": item["event"], "kind": "hook", "state": "ok", "detail": ""}
        hooks.append(entry)
        if not _allowed(item, kind):
            entry.update(state="work_only", detail="for work accounts only")
            continue
        same_event = [(matcher, hook) for event, matcher, hook in present if event == item["event"]]
        if any(hook.get("command") == item["hook"]["command"] and matcher == item["matcher"] for matcher, hook in same_event):
            continue
        if any(hook.get("command") == item["hook"]["command"] for _matcher, hook in same_event):
            entry.update(state="differs", detail="the same command is there under another matcher")
        elif any(role_of(item["event"], matcher, hook) == item["id"] for matcher, hook in same_event):
            entry.update(state="differs", detail="a hook of this role is there with another command line")
        else:
            gone = missing_needs(item["hook"]["command"])
            if gone:
                entry.update(state="not_installed", detail="not installed here: " + ", ".join(gone))
            else:
                entry.update(state="missing", detail="not in settings.json")
    skills: list[dict[str, Any]] = []
    for item in kit["skills"]:
        link = folder / "skills" / item["name"]
        entry = {"id": item["name"], "event": None, "kind": "skill", "state": "ok", "detail": ""}
        skills.append(entry)
        if not _allowed(item, kind):
            entry.update(state="work_only", detail="for work accounts only")
        elif os.path.lexists(link):
            if os.path.islink(link) and not os.path.exists(link):
                entry.update(state="dangling", detail=f"a link to {short(os.readlink(link))}, which is not there")
        elif not _expanded(item["source"]).is_dir():
            entry.update(state="not_installed", detail=f"not installed here: {short(_expanded(item['source']))}")
        else:
            entry.update(state="missing", detail="no link in skills/")
    return {"settings": settings, "hooks": hooks, "skills": skills}


def _adds(kit: dict[str, Any], state: dict[str, Any]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    wanted = {entry["id"] for entry in state["hooks"] if entry["state"] == "missing"}
    skills = {entry["id"] for entry in state["skills"] if entry["state"] == "missing"}
    return [item for item in kit["hooks"] if item["id"] in wanted], [item for item in kit["skills"] if item["name"] in skills]


def digest_of(account: str, settings: Settings, hook_adds: list[dict[str, Any]], skill_adds: list[dict[str, Any]]) -> str:
    material = json.dumps([account, settings.sha, [[i["id"], i["event"], i["hook"]["command"]] for i in hook_adds], [[i["name"], i["source"]] for i in skill_adds]])
    return hashlib.sha256(material.encode()).hexdigest()[:16]


def plan_account(kit: dict[str, Any], account: Any) -> dict[str, Any]:
    """The state of one account and what `apply` would add. `account` has `name`, `folder` and `kind`. Nothing is written."""
    if not Path(account.folder).is_dir():
        raise KitError(f"The folder of account {account.name!r} ({short(account.folder)}) is not there, so the kit cannot be checked or applied. Start Claude once under it first.")
    state = evaluate(kit, Path(account.folder), account.kind)
    settings = state["settings"]
    hook_adds, skill_adds = _adds(kit, state)
    problems: list[str] = []
    if hook_adds and settings.is_link:
        problems.append(f"{short(settings.path)} is a link, so the kit does not rewrite it.")
        blocked = {item["id"] for item in hook_adds}
        for entry in state["hooks"]:
            if entry["id"] in blocked:
                entry.update(state="blocked", detail="settings.json is a link, so it is not rewritten")
        hook_adds = []
    notes: list[str] = []
    if hook_adds and not settings.exists:
        notes.append(f"{short(settings.path)} does not exist: apply creates it with only the kit's hooks.")
    elif hook_adds and not settings.rewrites_exactly:
        notes.append(f"{short(settings.path)} will be written back with the same keys in the same order and its indentation, but its spacing is normalised.")
    return {
        "account": account.name, "kind": account.kind, "folder": Path(account.folder), "settings": settings, "hooks": state["hooks"], "skills": state["skills"],
        "hook_adds": hook_adds, "skill_adds": skill_adds, "problems": problems, "notes": notes,
        "digest": digest_of(account.name, settings, hook_adds, skill_adds),
    }


def counts(plan: dict[str, Any]) -> dict[str, list[str]]:
    """Entry ids by state, for the lines and the JSON."""
    found: dict[str, list[str]] = {}
    for entry in plan["hooks"] + plan["skills"]:
        if entry["state"] != "ok":
            found.setdefault(entry["state"], []).append(entry["id"])
    return found


def chain_gap_ids(folder: Path) -> list[str]:
    """The kit ids (`handoff`, `herdr-state`) that the switch-and-restart chain needs and this account lacks, whatever the kit file says."""
    ids: list[str] = []
    settings = Settings(folder)
    roles = {role_of(event, matcher, hook) for event, matcher, hook in settings.hook_entries() if not _runs_nothing(hook)}
    for kind, name in CHAIN_NEEDS:
        if kind == "skill":
            link = folder / "skills" / name
            if not (os.path.lexists(link) and os.path.exists(link)):
                ids.append(name)
        elif name not in roles:
            ids.append(name)
    return ids


def chain_gap_words(ids: Iterable[str]) -> list[str]:
    return ["the Herdr state hook" if name == "herdr-state" else f"the {name} skill" if name in ESSENTIAL_SKILLS else f"the {name} hook" for name in ids]


def chain_gaps(folder: Path) -> list[str]:
    """What the switch-and-restart chain needs and this account lacks, in words: the `handoff` skill and the Herdr state hook."""
    return chain_gap_words(chain_gap_ids(folder))


# ---- init ------------------------------------------------------------------------------------------------------------------


def propose_kit(reference: Any) -> tuple[dict[str, Any], list[str]]:
    """The kit a reference account's own hooks and skills make, and what it lacks. Only the `hooks` key of its settings.json is looked at."""
    folder = Path(reference.folder)
    settings = Settings(folder)
    warnings: list[str] = []
    hooks: list[dict[str, Any]] = []
    seen: set[str] = set()
    for event, matcher, hook in settings.hook_entries():
        role = role_of(event, matcher, hook)
        if role is None:
            continue
        if role in seen:
            warnings.append(f"hook {role} appears twice in {reference.name!r}: the first one is kept.")
            continue
        if not _scalar_hook(hook):
            warnings.append(f"hook {role} of {reference.name!r} holds a value this kit does not carry, so it is left out.")
            continue
        seen.add(role)
        hooks.append({"id": role, "event": event, "matcher": matcher, "hook": {key: hook[key] for key in hook if key in HOOK_KEYS}, "work_only": False})
    expected = ["fm-prompt", "fm-wake", "fm-sendmessage-guard", "herdr-state"] + [f"reader-capture:{event}" for event in CAPTURE_EVENTS]
    order = {role: index for index, role in enumerate(expected)}
    hooks.sort(key=lambda item: order.get(item["id"], 99))
    warnings += [f"{reference.name!r} has no {role} hook, so the kit has none." for role in expected if role not in seen]
    skills: list[dict[str, Any]] = []
    for name in ESSENTIAL_SKILLS:
        link = folder / "skills" / name
        if not os.path.lexists(link):
            warnings.append(f"{reference.name!r} has no {name} skill, so the kit has none.")
        elif os.path.islink(link):
            target = Path(os.path.normpath(os.path.join(os.path.dirname(link), os.readlink(link))))
            if not target.is_dir():
                warnings.append(f"the {name} skill of {reference.name!r} is a link to {short(target)}, which is not there, so the kit has none.")
            else:
                skills.append({"name": name, "source": short(target), "work_only": False})
        elif link.is_dir():
            skills.append({"name": name, "source": short(link), "work_only": False})
    kit = {"version": VERSION, "reference": reference.name, "skills": skills, "hooks": hooks}
    if not hooks and not skills:
        raise KitError(f"Account {reference.name!r} holds none of the kit's hooks or skills, so there is nothing to start from.")
    return kit, warnings


def _scalar_hook(hook: dict[str, Any]) -> bool:
    kept = {key: value for key, value in hook.items() if key in HOOK_KEYS}
    return hook.get("type") == "command" and isinstance(hook.get("command"), str) and all(_scalar(value) for value in kept.values())


# ---- apply and undo -------------------------------------------------------------------------------------------------------------


def _stamp(now: float | None) -> str:
    """A UTC time to the microsecond, fixed width so the names sort by time and two runs in one second never share a name."""
    moment = now if now is not None else time.time()
    return time.strftime("%Y%m%dT%H%M%S", time.gmtime(moment)) + f"{int((moment % 1) * 1_000_000):06d}Z"


def _merged(settings: Settings, hook_adds: list[dict[str, Any]]) -> dict[str, Any]:
    data = json.loads(json.dumps(settings.data))  # a copy that keeps the key order; the original object is never changed
    hooks = data.setdefault("hooks", {})
    for item in hook_adds:
        group: dict[str, Any] = {"hooks": [dict(item["hook"])]}
        if item["matcher"] is not None:
            group = {"matcher": item["matcher"], **group}
        hooks.setdefault(item["event"], []).append(group)
    return data


def apply_account(kit: dict[str, Any], account: Any, expect: str | None = None, now: float | None = None) -> dict[str, Any]:
    """Add what the kit lacks to one account and say exactly what changed. `expect` is the digest `show` printed, when the caller has one."""
    plan = plan_account(kit, account)
    if expect is not None and expect != plan["digest"]:
        raise KitError("The account changed since the digest was shown (or the kit did), so nothing was written. Run show again.")
    result: dict[str, Any] = {
        "account": account.name, "changed": False, "hooks_added": [], "skills_added": [], "backup": None, "journal": None, "problems": list(plan["problems"]),
        "undo": f"claude-account-kit.py undo --account {account.name} --go",
    }
    if not plan["hook_adds"] and not plan["skill_adds"]:
        return result
    folder = plan["folder"]
    settings: Settings = plan["settings"]
    stamp = _stamp(now)
    journal_path = folder / f"{SETTINGS}{JOURNAL_INFIX}{stamp}.json"
    journal: dict[str, Any] = {
        "version": VERSION, "account": account.name, "at": stamp, "settings_existed": settings.exists, "hooks_key_existed": "hooks" in settings.data, "settings_sha_before": settings.sha,
        "hooks": [{"id": i["id"], "event": i["event"], "matcher": i["matcher"], "hook": i["hook"]} for i in plan["hook_adds"]], "skills": [], "wrote_sha": None, "undone_at": None,
    }
    if plan["hook_adds"]:
        again = plan_account(kit, account)  # the file is read once more right before the write: a settings.json that changed since is never overwritten
        if again["digest"] != plan["digest"]:
            raise KitError(f"{short(settings.path)} changed while the kit was being planned, so nothing was written. Run the command again.")
        if settings.exists:
            backup = folder / f"{SETTINGS}{BACKUP_INFIX}{stamp}"
            _new_file(backup, _read_bytes(settings.path), 0o600)
            result["backup"] = backup
        merged = _merged(settings, plan["hook_adds"])
        payload = settings.render(merged).encode()
        journal["wrote_sha"] = hashlib.sha256(payload).hexdigest()
        _new_file(journal_path, (json.dumps(journal, indent=2) + "\n").encode(), 0o600)
        result["journal"] = journal_path
        current = Settings(folder)
        if current.sha != settings.sha:
            journal["undone_at"] = "not applied"  # the journal of a write that did not happen is closed, so a later undo never reads it
            _atomic_write(journal_path, (json.dumps(journal, indent=2) + "\n").encode(), 0o600)
            raise KitError(f"{short(settings.path)} changed just before the write, so nothing was overwritten. Run the command again.")
        _atomic_write(settings.path, payload, settings.mode if settings.exists else 0o600)
        result["hooks_added"] = [item["id"] for item in plan["hook_adds"]]
    elif plan["skill_adds"]:
        _new_file(journal_path, (json.dumps(journal, indent=2) + "\n").encode(), 0o600)
        result["journal"] = journal_path
    for item in plan["skill_adds"]:
        skills_dir = folder / "skills"
        skills_dir.mkdir(exist_ok=True)
        target = str(_expanded(item["source"]))
        os.symlink(target, skills_dir / item["name"])
        journal["skills"].append({"name": item["name"], "target": target})
        result["skills_added"].append(item["name"])
    if result["journal"] is not None and plan["skill_adds"]:
        _atomic_write(journal_path, (json.dumps(journal, indent=2) + "\n").encode(), 0o600)
    result["changed"] = True
    return result


def _journals(folder: Path) -> list[Path]:
    try:
        names = sorted(name for name in os.listdir(folder) if name.startswith(SETTINGS + JOURNAL_INFIX) and name.endswith(".json"))
    except OSError:
        return []
    return [folder / name for name in names]


def undo_account(account: Any) -> dict[str, Any]:
    """Remove exactly what the newest journal that is not undone lists: the hooks and the skill links `apply` added, and nothing else."""
    folder = Path(account.folder)
    pending = []
    for path in _journals(folder):
        try:
            journal = json.loads(_read_bytes(path))
        except (OSError, ValueError):
            continue
        if isinstance(journal, dict) and journal.get("undone_at") is None:
            pending.append((path, journal))
    result: dict[str, Any] = {"account": account.name, "changed": False, "hooks_removed": [], "skills_removed": [], "journal": None, "file_removed": False}
    if not pending:
        return result
    path, journal = pending[-1]
    result["journal"] = path
    settings = Settings(folder)
    if journal.get("hooks") and settings.exists:
        data = json.loads(json.dumps(settings.data))
        hooks = data.get("hooks") or {}
        for item in journal["hooks"]:
            removed = False
            for group in list(hooks.get(item["event"], [])):
                matcher = group.get("matcher") if isinstance(group, dict) and isinstance(group.get("matcher"), str) else None
                members = group.get("hooks") if isinstance(group, dict) else None
                if matcher == item["matcher"] and isinstance(members, list) and item["hook"] in members:
                    members.remove(item["hook"])
                    if not members:
                        hooks[item["event"]].remove(group)
                    removed = True
                    break
            if removed:
                result["hooks_removed"].append(item["id"])
            if hooks.get(item["event"]) == []:
                del hooks[item["event"]]
        if data.get("hooks") == {} and not journal.get("hooks_key_existed", False):
            del data["hooks"]
        if not journal.get("settings_existed", True) and data == {} and journal.get("wrote_sha") == settings.sha:
            os.unlink(settings.path)  # the file `apply` created and nobody has changed since: it goes
            result["file_removed"] = True
        else:
            if Settings(folder).sha != settings.sha:
                raise KitError(f"{short(settings.path)} changed just before the write, so nothing was overwritten. Run the command again.")
            _atomic_write(settings.path, settings.render(data).encode(), settings.mode)
    for item in journal.get("skills", []):
        link = folder / "skills" / item["name"]
        if os.path.islink(link) and os.readlink(link) == item["target"]:
            os.unlink(link)
            result["skills_removed"].append(item["name"])
    journal["undone_at"] = _stamp(None)
    _atomic_write(path, (json.dumps(journal, indent=2) + "\n").encode(), 0o600)
    result["changed"] = bool(result["hooks_removed"] or result["skills_removed"] or result["file_removed"])
    return result


# ---- Words ----------------------------------------------------------------------------------------------------------------------

STATE_WORDS = {
    "ok": "ok", "missing": "missing", "differs": "differs", "dangling": "dangling link", "not_installed": "not installed here", "work_only": "work accounts only",
    "blocked": "blocked",
}


def render_check(plan: dict[str, Any], verbose: bool = False) -> list[str]:
    found = counts(plan)
    lines = [f"Account {plan['account']!r} ({plan['kind']})  {short(plan['folder'])}"]
    for entry in plan["hooks"] + plan["skills"]:
        if entry["state"] == "ok" and not verbose:
            continue
        what = f"hook {entry['id']} on {entry['event']}" if entry["kind"] == "hook" else f"skill {entry['id']}"
        lines.append(f"  {STATE_WORDS[entry['state']]:<20} {what}" + (f": {entry['detail']}" if entry["detail"] else ""))
    if not found:
        lines.append("  the kit is all there")
    lines += [f"  {problem}" for problem in plan["problems"]] + [f"  {note}" for note in plan["notes"]]
    return lines


def render_show(plan: dict[str, Any]) -> list[str]:
    lines = render_check(plan)
    if not plan["hook_adds"] and not plan["skill_adds"]:
        lines.append("  Nothing to add.")
        return lines
    lines.append("  apply would add:")
    for item in plan["hook_adds"]:
        matcher = f" (matcher {item['matcher']})" if item["matcher"] is not None else ""
        lines.append(f"    hook {item['id']} on {item['event']}{matcher}: {item['hook']['command']}")
    for item in plan["skill_adds"]:
        lines.append(f"    skill link skills/{item['name']} -> {short(_expanded(item['source']))}")
    lines.append(f"  digest {plan['digest']}")
    return lines


def render_apply(result: dict[str, Any]) -> list[str]:
    lines = [f"Kit for account {result['account']!r}:"]
    if not result["changed"]:
        lines.append("  nothing needed adding.")
    for name in result["hooks_added"]:
        lines.append(f"  added hook {name}")
    for name in result["skills_added"]:
        lines.append(f"  added skill link {name}")
    if result["backup"]:
        lines.append(f"  backup of settings.json: {short(result['backup'])}")
    if result["journal"]:
        lines.append(f"  journal: {short(result['journal'])}")
    lines += [f"  {problem}" for problem in result["problems"]]
    if result["changed"]:
        lines.append(f"  to take it out again: {result['undo']}")
    return lines


def summary(kit: dict[str, Any] | None, account: Any) -> dict[str, Any]:
    """What the switch preview shows of the kit for its target account: the entries by state, and the chain's own needs."""
    ids = chain_gap_ids(Path(account.folder))
    if kit is None:
        return {"kit_file": False, "missing": [], "differs": [], "not_installed": [], "dangling": [], "work_only": [], "blocked": [], "problems": [], "chain_gaps": chain_gap_words(ids), "chain_gap_ids": ids}
    plan = plan_account(kit, account)
    found = counts(plan)
    return {
        "kit_file": True, "missing": found.get("missing", []), "differs": found.get("differs", []), "not_installed": found.get("not_installed", []),
        "dangling": found.get("dangling", []), "work_only": found.get("work_only", []), "blocked": found.get("blocked", []), "problems": plan["problems"], "chain_gaps": chain_gap_words(ids), "chain_gap_ids": ids,
    }


# ---- Command line ---------------------------------------------------------------------------------------------------------------


def main(argv: list[str], accounts: Callable[[], dict[str, Any]], errors: tuple[type[BaseException], ...] = ()) -> int:
    """The `claude-account-kit.py` command line. `accounts` reads the owner's account map (the switch tool's `load_accounts`)."""
    import argparse

    command = argparse.ArgumentParser(prog="claude-account-kit.py", allow_abbrev=False, description="Keep a small kit of skills and hooks the same in every Claude account.")
    sub = command.add_subparsers(dest="action", required=True)
    init = sub.add_parser("init", help="show the kit a reference account makes; --write saves it as your kit file", allow_abbrev=False)
    init.add_argument("--from", dest="reference", required=True, metavar="ACCOUNT")
    init.add_argument("--write", action="store_true")
    init.add_argument("--replace", action="store_true", help="with --write: replace an existing kit file")
    check = sub.add_parser("check", help="read-only: what each account lacks", allow_abbrev=False)
    group = check.add_mutually_exclusive_group()
    group.add_argument("--account", metavar="ACCOUNT")
    group.add_argument("--all", action="store_true")
    check.add_argument("--json", action="store_true")
    show = sub.add_parser("show", help="the exact changes apply would make, and a digest", allow_abbrev=False)
    show.add_argument("--account", required=True, metavar="ACCOUNT")
    apply = sub.add_parser("apply", help="add what the account lacks (needs --go)", allow_abbrev=False)
    apply.add_argument("--account", required=True, metavar="ACCOUNT")
    apply.add_argument("--go", action="store_true")
    apply.add_argument("--expect", metavar="DIGEST", help="the digest show printed; apply refuses when the account changed since")
    undo = sub.add_parser("undo", help="take out exactly what the last apply added (needs --go)", allow_abbrev=False)
    undo.add_argument("--account", required=True, metavar="ACCOUNT")
    undo.add_argument("--go", action="store_true")
    args = command.parse_args(argv)
    try:
        mapped = accounts()

        def one(name: str) -> Any:
            if name not in mapped:
                raise KitError(f"Account {name!r} is not in the account map.")
            return mapped[name]

        if args.action == "init":
            kit, warnings = propose_kit(one(args.reference))
            print(f"The kit account {args.reference!r} makes ({len(kit['hooks'])} hooks, {len(kit['skills'])} skills):")
            for item in kit["skills"]:
                print(f"  skill {item['name']}  {item['source']}")
            for item in kit["hooks"]:
                print(f"  hook {item['id']} on {item['event']}: {item['hook']['command']}")
            for warning in warnings:
                print(f"  note: {warning}")
            if not args.write:
                print(f"Nothing was written. Add --write to save it as {short(kit_path())}.")
                return 0
            print(f"Written: {short(write_kit(kit, args.replace))}")
            return 0
        kit = load_kit()
        if kit is None:
            raise KitError(f"There is no kit at {short(kit_path())}. Make one from an account that has what you want: claude-account-kit.py init --from <account> (then --write).")
        if args.action == "check":
            names = [args.account] if args.account else list(mapped)
            plans = [plan_account(kit, one(name)) for name in names]
            if args.json:
                print(json.dumps({"accounts": [{
                    "account": plan["account"], "kind": plan["kind"], "settings_exists": plan["settings"].exists,
                    "entries": [{"id": e["id"], "kind": e["kind"], "state": e["state"], "detail": e["detail"]} for e in plan["hooks"] + plan["skills"]],
                    "problems": plan["problems"], "notes": plan["notes"],
                } for plan in plans]}))
            else:
                for plan in plans:
                    print("\n".join(render_check(plan)))
            return 1 if any(set(counts(plan)) & {"missing", "differs", "dangling", "blocked"} for plan in plans) else 0
        if args.action == "show":
            print("\n".join(render_show(plan_account(kit, one(args.account)))))
            return 0
        if args.action == "apply":
            if not args.go:
                print("\n".join(render_show(plan_account(kit, one(args.account)))))
                print("Nothing was written. Add --go to apply it.")
                return 0
            print("\n".join(render_apply(apply_account(kit, one(args.account), args.expect))))
            return 0
        if not args.go:
            print("undo needs --go. It takes out exactly what the last apply for this account added.")
            return 0
        result = undo_account(one(args.account))
        if result["journal"] is None:
            print(f"Nothing to undo for account {args.account!r}: no apply is on record.")
        else:
            print(f"Undone for account {args.account!r}: hooks removed {result['hooks_removed'] or 'none'}, skill links removed {result['skills_removed'] or 'none'}"
                  + (", settings.json (the one apply created) removed" if result["file_removed"] else "") + f". Journal: {short(result['journal'])}")
        return 0
    except (KitError, *errors) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit("run claude-account-kit.py")
