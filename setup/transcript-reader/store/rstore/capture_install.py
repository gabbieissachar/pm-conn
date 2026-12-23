"""The two changes to the owner's own harness settings that capture options 3 and 5 need, shown exactly, applied only on the owner's `go`.

  telemetry  Claude Code: an `env` block in each `~/.claude*/settings.json` (CLAUDE_CODE_ENABLE_TELEMETRY and the OTLP/HTTP-JSON logs exporter pointed
             at the store's loopback receiver); Codex: an `[otel]` table appended to `~/.codex/config.toml`. Prompts stay off (the harness default): this
             sets none of OTEL_LOG_USER_PROMPTS, OTEL_LOG_ASSISTANT_RESPONSES, OTEL_LOG_RAW_API_BODIES, OTEL_LOG_TOOL_CONTENT, and Codex's
             `log_user_prompt` is false.
  hooks      Claude Code: one asynchronous command hook per event in the `hooks` of each `~/.claude*/settings.json`, running hooks/capture_hook.py, which
             appends exact tool calls, prompts and loaded instruction files to a local spool and prints nothing. Hooks merge with the ones already there.

`plan` only reads. `show` prints each target's unified diff and, at the end, one approval digest: a short hash of every file as it is now and as it would be
after. `apply --go --expect <digest>` plans again and refuses, writing nothing, when the digest is not the one that was shown (a settings file that Claude Code
or a plugin install wrote between the show and the go); without `--expect` it does not run. `apply` then re-reads every target, refuses one that changed since it
was planned, writes a dated copy of it beside it (`<file>.reader-store-backup-<UTC>`) and then replaces it atomically; a change already in place is not made twice.
`undo` removes exactly what `apply` added (the telemetry keys when all of them are there with these values, the marked block, the hook entries that run
this script) and nothing else. Nothing here runs unless `reader_store.py capture-install apply|undo --go` is typed, and the worker does that only after the owner types `go`.
"""

from __future__ import annotations

import difflib
import hashlib
import json
import os
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

from . import sources

BEGIN = "# BEGIN reader-store telemetry (capture option 3)"
END = "# END reader-store telemetry"
HOOK_EVENTS = ["SessionStart", "InstructionsLoaded", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "SubagentStop", "Stop",
               "PreCompact", "SessionEnd"]
DEFAULT_PORT = 14318


def claude_env(port: int, tool_details: bool = True) -> dict:
    env = {"CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_LOGS_EXPORTER": "otlp", "OTEL_METRICS_EXPORTER": "none", "OTEL_EXPORTER_OTLP_PROTOCOL": "http/json",
           "OTEL_EXPORTER_OTLP_ENDPOINT": f"http://127.0.0.1:{port}"}
    if tool_details:
        env["OTEL_LOG_TOOL_DETAILS"] = "1"
    return env


def codex_block(port: int) -> str:
    return (f"{BEGIN}\n[otel]\nenvironment = \"local\"\nlog_user_prompt = false\ntrace_exporter = \"none\"\nmetrics_exporter = \"none\"\n"
            f"exporter = {{ otlp-http = {{ endpoint = \"http://127.0.0.1:{port}/v1/logs\", protocol = \"json\" }} }}\n{END}\n")


def hook_command(script: Path) -> str:
    """The shell command a hook runs: the script, its errors to nowhere, and an exit status of 0 whatever happens (a missing file must never become a
    blocking exit 2 on a tool call)."""
    return f'python3 "{script}" 2>/dev/null; exit 0'


@dataclass
class Change:
    target: Path
    kind: str                  # claude_env | claude_hooks | codex_otel
    old: str | None            # the file's text now (None: it does not exist)
    new: str                   # the text after
    note: str = ""
    skipped: str = ""          # why nothing is changed here (a conflict)
    sha: str = ""

    @property
    def changed(self) -> bool:
        return not self.skipped and self.old != self.new

    def diff(self) -> str:
        old = (self.old or "").splitlines(keepends=True)
        new = self.new.splitlines(keepends=True)
        return "".join(difflib.unified_diff(old, new, fromfile=f"{self.target} (now)", tofile=f"{self.target} (after)", n=2))


def sha_of(text: str | None) -> str:
    return hashlib.sha256((text or "").encode()).hexdigest() if text is not None else ""


def read(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None


def dump_json(data: dict) -> str:
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n"


def claude_settings_files(home_dir: Path, only: list[Path] | None = None) -> list[Path]:
    homes = [Path(h) for h in only] if only else sources.claude_homes(Path(home_dir), {})
    return [h / "settings.json" for h in homes]


def plan(home_dir: Path, *, port: int = DEFAULT_PORT, telemetry: bool = True, hooks: bool = True, script: Path | None = None, claude_homes: list[Path] | None = None,
         tool_details: bool = True) -> list[Change]:
    """What the two changes would do to each target. Reads only."""
    home_dir = Path(home_dir)
    changes: list[Change] = []
    command = hook_command(script) if script else ""
    for target in claude_settings_files(home_dir, claude_homes):
        old = read(target)
        try:
            data = json.loads(old) if old else {}
        except json.JSONDecodeError:
            changes.append(Change(target, "claude_env", old, old or "", skipped="not valid JSON: left alone", sha=sha_of(old)))
            continue
        if not isinstance(data, dict):
            changes.append(Change(target, "claude_env", old, old or "", skipped="not a JSON object: left alone", sha=sha_of(old)))
            continue
        skipped = ""
        if telemetry:
            wanted = claude_env(port, tool_details)
            env = data.get("env") if isinstance(data.get("env"), dict) else {}
            clash = {k: env[k] for k in wanted if k in env and env[k] != wanted[k]}
            if clash:
                skipped = "these telemetry settings are already set to other values: " + ", ".join(f"{k}={v!r}" for k, v in clash.items())
            else:
                data["env"] = {**env, **wanted}
        if hooks and command and not skipped:
            entries = data.get("hooks") if isinstance(data.get("hooks"), dict) else {}
            for event in HOOK_EVENTS:
                groups = entries.get(event) if isinstance(entries.get(event), list) else []
                if not any(isinstance(h, dict) and h.get("command") == command for g in groups if isinstance(g, dict) for h in g.get("hooks") or []):
                    groups = [*groups, {"hooks": [{"type": "command", "command": command, "async": True, "timeout": 10}]}]
                entries[event] = groups
            data["hooks"] = entries
        new = dump_json(data) if not skipped else (old or "")
        kinds = [k for k, on in (("telemetry", telemetry), ("hooks", hooks)) if on]
        changes.append(Change(target, "claude_hooks" if hooks and not telemetry else "claude_env", old, new, note="+".join(kinds), skipped=skipped, sha=sha_of(old)))
    if telemetry:
        target = home_dir / ".codex" / "config.toml"
        old = read(target)
        if old is None:
            changes.append(Change(target, "codex_otel", None, "", skipped="no ~/.codex/config.toml: Codex telemetry is not set up", sha=""))
        elif "[otel" in old and BEGIN not in old:
            changes.append(Change(target, "codex_otel", old, old, skipped="an [otel] table already exists: merge by hand", sha=sha_of(old)))
        elif BEGIN in old:
            changes.append(Change(target, "codex_otel", old, old, note="already in place", sha=sha_of(old)))
        else:
            new = old + ("" if old.endswith("\n") or not old else "\n") + ("\n" if old else "") + codex_block(port)
            changes.append(Change(target, "codex_otel", old, new, note="telemetry", sha=sha_of(old)))
    return changes


def digest(changes: list[Change]) -> str:
    """A short hash of what the changes would do: for every target that would change, its path, the file as it is now and as it would be after. The same
    plan over the same files gives the same digest; a file edited in between, or a different set of options, gives another."""
    basis = "\n".join(f"{change.target}|{sha_of(change.old)}|{sha_of(change.new)}" for change in sorted(changes, key=lambda c: str(c.target)) if change.changed)
    return hashlib.sha256(basis.encode()).hexdigest()[:12]


def show(changes: list[Change]) -> str:
    out = []
    for change in changes:
        head = f"### {change.target}"
        if change.skipped:
            out.append(f"{head}\nNO CHANGE: {change.skipped}\n")
        elif not change.changed:
            out.append(f"{head}\nNo change needed ({change.note or 'already in place'}).\n")
        else:
            out.append(f"{head}\n{change.diff()}")
    return "\n".join(out)


def backup_name(target: Path, now: float) -> Path:
    return target.with_name(f"{target.name}.reader-store-backup-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime(now))}")


def write_atomic(target: Path, text: str) -> None:
    mode = 0o600
    try:
        mode = target.stat().st_mode & 0o777
    except FileNotFoundError:
        pass
    fd, partial = tempfile.mkstemp(prefix=f".{target.name}.", suffix=".partial", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.chmod(partial, mode)
        os.replace(partial, target)
    except BaseException:
        if os.path.exists(partial):
            os.unlink(partial)
        raise


def apply(changes: list[Change], now: float | None = None) -> list[dict]:
    """Make every change that is one. Each target is re-read first: a file that is not as it was planned is refused, never merged over."""
    now = time.time() if now is None else now
    done = []
    for change in changes:
        if not change.changed:
            continue
        current = read(change.target)
        if sha_of(current) != change.sha and not (current is None and change.old is None):
            done.append({"target": str(change.target), "result": "refused: the file changed since it was planned"})
            continue
        backup = None
        if current is not None:
            backup = backup_name(change.target, now)
            backup.write_text(current, encoding="utf-8")
            os.chmod(backup, 0o600)
        write_atomic(change.target, change.new)
        done.append({"target": str(change.target), "result": "written", "backup": str(backup) if backup else None})
    return done


def undo_plan(home_dir: Path, *, port: int = DEFAULT_PORT, script: Path | None = None, claude_homes: list[Path] | None = None, tool_details: bool = True) -> list[Change]:
    """The changes that take out exactly what `apply` added."""
    home_dir = Path(home_dir)
    changes: list[Change] = []
    command = hook_command(script) if script else ""
    for target in claude_settings_files(home_dir, claude_homes):
        old = read(target)
        if old is None:
            continue
        try:
            data = json.loads(old)
        except json.JSONDecodeError:
            continue
        if not isinstance(data, dict):
            continue
        env = data.get("env")
        wanted = claude_env(port, tool_details)
        if isinstance(env, dict) and all(env.get(key) == value for key, value in wanted.items()):  # only a file that carries all of it: not one where a person set a few of these
            for key in wanted:
                del env[key]
            if not env:
                del data["env"]
        hooks = data.get("hooks")
        if isinstance(hooks, dict) and command:
            for event in HOOK_EVENTS:
                groups = hooks.get(event)
                if not isinstance(groups, list):
                    continue
                kept = []
                for group in groups:
                    if isinstance(group, dict) and isinstance(group.get("hooks"), list):
                        rest = [h for h in group["hooks"] if not (isinstance(h, dict) and h.get("command") == command)]
                        if rest:
                            kept.append({**group, "hooks": rest})
                    else:
                        kept.append(group)
                if kept:
                    hooks[event] = kept
                else:
                    del hooks[event]
            if not hooks:
                del data["hooks"]
        new = dump_json(data)
        changes.append(Change(target, "claude_env", old, new, note="undo", sha=sha_of(old)))
    target = home_dir / ".codex" / "config.toml"
    old = read(target)
    if old and BEGIN in old and END in old:
        start, end = old.index(BEGIN), old.index(END) + len(END)
        if old[end:end + 1] == "\n":
            end += 1
        before = old[:start]
        if before.endswith("\n\n"):
            before = before[:-1]  # the blank line `apply` put between the file and the block
        new = before + old[end:]
        changes.append(Change(target, "codex_otel", old, new, note="undo", sha=sha_of(old)))
    return changes
