#!/usr/bin/env python3
"""A small, local organizer for Herdr workspaces.

It deliberately captures layouts and resumable agent identities only. Terminal
processes and scrollback are not preserved. Archiving closes the source
workspace; restoring creates a fresh workspace and rebuilds its tab layouts.
"""

from __future__ import annotations

import argparse
import copy
import errno
import fcntl
import glob
import hashlib
import json
import os
import re
import shlex
import shutil
import signal
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path
from typing import Any, Callable, Iterable

import claude_config_dirs as claude_dirs


ROOT = Path(__file__).resolve().parent
STATE_DIR = ROOT / "state" / "workspace-organizer"
ARCHIVE_DIR = STATE_DIR / "archives"
MOVE_DIR = STATE_DIR / "moves"
BATCH_DIR = STATE_DIR / "batches"
RECOVERY_DIR = STATE_DIR / "restart-recovery"
RECOVERY_BUNDLE_DIR = RECOVERY_DIR / "bundles"
RECOVERY_JOURNAL_DIR = RECOVERY_DIR / "journals"
LIVE_SNAPSHOT_PATH = STATE_DIR / "live-snapshot.json"
AGENT_MANIFEST_PATH = ROOT / "state" / "herdr-agent-sessions.json"
CODEX_HOME = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex"))).expanduser()
CODEX_SESSION_INDEX_PATH = CODEX_HOME / "session_index.jsonl"
CODEX_SESSIONS_DIR = CODEX_HOME / "sessions"
VERIFIER_RESTORE_SOURCES = {
    "verifier_native",
    "verifier_argv",
    "verifier_handle",
    "verifier_pid_record",
}
MAX_LAYOUT_PANES = 24
ACTIVE_AGENT_STATUSES = {"working", "blocked"}
# A resume record is not enough to establish that an agent is quiescent.  Herdr
# Herdr reports idle and done agents as ready for input. Working and blocked
# remain busy; every other status is unresolved until reviewed.
SAFE_RESUMABLE_AGENT_STATUSES = {"idle", "done"}
SHELL_PROCESS_NAMES = {"bash", "fish", "sh", "starship", "zsh"}
CODEX_INTERACTIVE_PROMPT_COUNT = 2
CODEX_INTERACTIVE_PROMPT_MINIMUM_LENGTH = 24
RECOVERY_SCHEMA_VERSION = 2
RECOVERY_MAX_CAPTURE_ATTEMPTS = 3


class OrganizerError(RuntimeError):
    """An expected error that should be shown without a stack trace."""

    def __init__(self, message: str, *, suppress_message: bool = False):
        super().__init__(message)
        self.suppress_message = suppress_message


def now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    # A name of its own for each write, so two writers of one file (two snapshot runs) never rename each other's temporary file.
    temporary = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    try:
        temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
        temporary.replace(path)
    except BaseException:
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def ensure_private_directory(path: Path) -> None:
    """Create a recovery directory that only its owner can read."""
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        path.chmod(0o700)
    except OSError as error:
        raise OrganizerError(f"Could not restrict permissions on {path}: {error}") from error


def write_private_json(path: Path, value: Any) -> None:
    """Atomically write sensitive recovery state with mode 0600."""
    ensure_private_directory(path.parent)
    temporary = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    payload = (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()
    descriptor = None
    try:
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            descriptor = None
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        temporary.chmod(0o600)
        temporary.replace(path)
        path.chmod(0o600)
    except OSError as error:
        if descriptor is not None:
            os.close(descriptor)
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            pass
        raise OrganizerError(f"Could not write private recovery state {path}: {error}") from error


def private_json_digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def recovery_identity(session: str, workspace_id: str | None = None, tab_id: str | None = None,
                      pane_id: str | None = None) -> dict[str, str | None]:
    """Use one explicit namespace shape for every captured recovery object."""
    identity = {
        "herdr_session": session,
        "workspace_id": workspace_id,
        "tab_id": tab_id,
        "pane_id": pane_id,
    }
    reject_recovery_identity_delimiters(identity)
    return identity


def reject_recovery_identity_delimiters(identity: dict[str, Any]) -> None:
    """Keep pipe-delimited acknowledgement identities reversible."""
    for name in ("herdr_session", "workspace_id", "tab_id", "pane_id"):
        value = identity.get(name)
        if isinstance(value, str) and "|" in value:
            raise OrganizerError(
                f"Restart recovery identity component {name!r} cannot contain '|'; "
                "--allow-volatile-pane uses pipe-delimited identities."
            )


def recovery_identity_key(identity: dict[str, Any]) -> str:
    reject_recovery_identity_delimiters(identity)
    values = [identity.get(name) for name in ("herdr_session", "workspace_id", "tab_id", "pane_id")]
    if not isinstance(values[0], str) or not values[0]:
        raise OrganizerError("Recovery object does not have a named Herdr session.")
    return "|".join("" if value is None else str(value) for value in values)


def layout_fingerprint(layout: dict[str, Any]) -> str:
    return hashlib.sha256(json.dumps(layout, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def read_json(path: Path, fallback: Any) -> Any:
    if not path.exists():
        return fallback
    try:
        return json.loads(path.read_text())
    except json.JSONDecodeError as error:
        raise OrganizerError(f"Could not parse {path}: {error}") from error


def herdr_prefix(session: str | None) -> list[str]:
    lab_helper = os.environ.get("HERDR_LAB_HELPER")
    if lab_helper:
        if not session:
            raise OrganizerError("HERDR_LAB_HELPER requires an explicit named Herdr session.")
        return [lab_helper, "run", session]
    return ["herdr", "--session", session] if session else ["herdr"]


def resolve_session(requested_session: str | None) -> str | None:
    """Use the shell's session, an explicit session, or one unambiguous server."""
    if requested_session or os.environ.get("HERDR_SESSION"):
        return requested_session
    try:
        completed = subprocess.run(
            ["herdr", "session", "list", "--json"], check=False, text=True, capture_output=True
        )
    except FileNotFoundError as error:
        raise OrganizerError("Herdr is not installed or is not on PATH.") from error
    if completed.returncode != 0:
        raise OrganizerError("Could not inspect Herdr sessions. Start Herdr or pass --session <name>.")
    try:
        sessions = json.loads(completed.stdout).get("sessions", [])
    except json.JSONDecodeError as error:
        raise OrganizerError("Herdr returned invalid JSON while listing named sessions.") from error
    running = [str(item["name"]) for item in sessions if item.get("running") and item.get("name")]
    if len(running) == 1:
        return running[0]
    if not running:
        raise OrganizerError("No Herdr server is running. Start Herdr, then run this command again.")
    choices = ", ".join(running)
    raise OrganizerError(f"Multiple Herdr sessions are running ({choices}). Re-run with --session <name>.")


def run_command(arguments: list[str], session: str | None) -> str:
    command = herdr_prefix(session) + arguments
    try:
        completed = subprocess.run(command, check=False, text=True, capture_output=True)
    except FileNotFoundError as error:
        raise OrganizerError("Herdr is not installed or is not on PATH.") from error

    if completed.returncode != 0:
        message = completed.stderr.strip() or completed.stdout.strip() or "unknown Herdr error"
        raise OrganizerError(f"{' '.join(command)} failed: {message}")
    return completed.stdout


def run_json(arguments: list[str], session: str | None) -> dict[str, Any]:
    command = herdr_prefix(session) + arguments
    stdout = run_command(arguments, session)
    try:
        return json.loads(stdout)
    except json.JSONDecodeError as error:
        raise OrganizerError(
            f"Herdr returned invalid JSON for {' '.join(command)}: {stdout.strip()}"
        ) from error


def result_of(response: dict[str, Any]) -> dict[str, Any]:
    result = response.get("result")
    if not isinstance(result, dict):
        raise OrganizerError("Herdr response did not contain a result object.")
    return result


def configured_socket(session: str | None) -> Path:
    selected_session = session or os.environ.get("HERDR_SESSION")
    config_root = Path(os.environ.get("XDG_CONFIG_HOME", str(Path.home() / ".config"))) / "herdr"
    if selected_session:
        return config_root / "sessions" / selected_session / "herdr.sock"
    explicit = os.environ.get("HERDR_SOCKET_PATH")
    return Path(explicit) if explicit else config_root / "herdr.sock"


def socket_call(session: str | None, method: str, params: dict[str, Any]) -> dict[str, Any]:
    socket_path = configured_socket(session)
    request = {
        "id": f"conn-workspace-organizer-{uuid.uuid4().hex}",
        "method": method,
        "params": params,
    }
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(10)
            connection.connect(str(socket_path))
            connection.sendall((json.dumps(request) + "\n").encode())
            with connection.makefile("rb") as stream:
                raw_response = stream.readline()
    except OSError as error:
        raise OrganizerError(f"Could not reach Herdr socket {socket_path}: {error}") from error

    if not raw_response:
        raise OrganizerError(f"Herdr socket {socket_path} closed without a response.")
    try:
        response = json.loads(raw_response)
    except json.JSONDecodeError as error:
        raise OrganizerError("Herdr socket returned invalid JSON.") from error
    if "error" in response:
        details = response["error"]
        message = details.get("message", details) if isinstance(details, dict) else details
        raise OrganizerError(f"Herdr {method} failed: {message}")
    return result_of(response)


def session_snapshot(session: str | None) -> dict[str, Any]:
    return result_of(run_json(["api", "snapshot"], session)).get("snapshot", {})


def leaf_panes(root: dict[str, Any] | None) -> list[dict[str, Any]]:
    if not root:
        return []
    node_type = root.get("type")
    if node_type == "pane":
        return [root]
    if node_type == "split":
        return leaf_panes(root.get("first")) + leaf_panes(root.get("second"))
    raise OrganizerError(f"Unknown layout node type: {node_type!r}")


def layout_topology(root: dict[str, Any] | None) -> Any:
    """The shape of a layout tree: nesting and split directions only, with no pane ids, sizes or directories."""
    if not root:
        return None
    node_type = root.get("type")
    if node_type == "pane":
        return "pane"
    if node_type == "split":
        return ["split", str(root.get("direction")), layout_topology(root.get("first")), layout_topology(root.get("second"))]
    raise OrganizerError(f"Unknown layout node type: {node_type!r}")


def leaf_pane_ids(root: dict[str, Any] | None) -> list[str]:
    return [str(pane.get("pane_id")) for pane in leaf_panes(root)]


def workspace_by_id(snapshot: dict[str, Any], workspace_id: str) -> dict[str, Any]:
    for workspace in snapshot.get("workspaces", []):
        if workspace.get("workspace_id") == workspace_id:
            return workspace
    raise OrganizerError(f"Workspace {workspace_id!r} does not exist in this Herdr session.")


# The leader convention: every firstmate and secondmate session lives in one workspace, one tab each, and a label is
# an identity, so it exists at most once. A restore never creates a second `leader-space`, never puts a leader tab
# anywhere else, never recreates a leader tab that is already open, and never resumes an agent session that is already
# running in some pane. These checks read the live snapshot, so they hold however the tabs were closed or restored.
LEADER_WORKSPACE_LABEL = "leader-space"
LEADER_PRIMARY_TAB_LABEL = "big-boss"
LEADER_TAB_PREFIX = "leader-"


def is_leader_tab_label(label: Any) -> bool:
    text = str(label or "")
    return text == LEADER_PRIMARY_TAB_LABEL or (text.startswith(LEADER_TAB_PREFIX) and len(text) > len(LEADER_TAB_PREFIX))


def live_agent_sessions(snapshot: dict[str, Any]) -> dict[str, str]:
    """Agent session id -> the pane it is running in, for every pane the live snapshot shows with an agent session."""
    sessions: dict[str, str] = {}
    for pane in snapshot.get("panes", []):
        session = pane.get("agent_session")
        value = session.get("value") if isinstance(session, dict) else None
        if isinstance(value, str) and value:
            sessions.setdefault(value, str(pane.get("pane_id")))
    return sessions


SELECTED_TABS_SUFFIX = re.compile(r"(\s*\(selected tabs\))+$")


def base_workspace_label(label: Any) -> str | None:
    """A workspace label without the "(selected tabs)" marks an archive of part of that workspace adds."""
    if label is None:
        return None
    return SELECTED_TABS_SUFFIX.sub("", str(label))


def leader_destination_problems(workspace_label: str | None, tabs: list[dict[str, Any]]) -> list[str]:
    """Why these tabs cannot go into a workspace with this label: a leader tab goes only into `leader-space`."""
    leader_labels = [str(tab.get("label")) for tab in tabs if is_leader_tab_label(tab.get("label"))]
    if not leader_labels:
        return []
    if workspace_label != LEADER_WORKSPACE_LABEL:
        return [
            f"tab {label!r} is a leader tab and can only go into {LEADER_WORKSPACE_LABEL!r}, not {workspace_label!r}"
            for label in leader_labels
        ]
    return []


def leader_archive_workspace_label(capture: dict[str, Any]) -> str | None:
    """The workspace label an archive restores under.

    An archive of only some tabs of a workspace is labelled "<workspace> (selected tabs)". Restored as a whole, its
    leader tabs belong in `leader-space` itself, never in a workspace carrying that marked name.
    """
    label = capture.get("workspace", {}).get("label")
    base = base_workspace_label(label)
    tabs = capture.get("tabs", [])
    if base == LEADER_WORKSPACE_LABEL and tabs and all(is_leader_tab_label(tab.get("label")) for tab in tabs):
        return LEADER_WORKSPACE_LABEL
    return None if label is None else str(label)


def leader_restore_problems(
    snapshot: dict[str, Any], workspace_label: str | None, tabs: list[dict[str, Any]], destination_exists: bool
) -> list[str]:
    """Why restoring these tabs into a workspace with this label would break the leader convention (empty when fine)."""
    problems: list[str] = []
    workspaces = snapshot.get("workspaces", [])
    if not destination_exists and workspace_label == LEADER_WORKSPACE_LABEL:
        open_ids = [str(item.get("workspace_id")) for item in workspaces if item.get("label") == LEADER_WORKSPACE_LABEL]
        if open_ids:
            problems.append(
                f"workspace {LEADER_WORKSPACE_LABEL!r} is already open ({', '.join(open_ids)}); restore the missing tabs into it instead of creating another"
            )
    live_tabs: dict[str, list[str]] = {}
    for item in snapshot.get("tabs", []):
        if is_leader_tab_label(item.get("label")):
            live_tabs.setdefault(str(item.get("label")), []).append(str(item.get("tab_id")))
    problems.extend(leader_destination_problems(workspace_label, tabs))
    for tab in tabs:
        label = tab.get("label")
        if not is_leader_tab_label(label):
            continue
        if live_tabs.get(str(label)):
            problems.append(f"tab {label!r} is already open ({', '.join(live_tabs[str(label)])}), so a second one would duplicate it")
    return problems


def require_leader_restore_ok(
    snapshot: dict[str, Any], workspace_label: str | None, tabs: list[dict[str, Any]], destination_exists: bool
) -> None:
    problems = leader_restore_problems(snapshot, workspace_label, tabs, destination_exists)
    if problems:
        raise OrganizerError("Nothing was restored. " + "; ".join(problems) + ".")


def tabs_for_workspace(snapshot: dict[str, Any], workspace_id: str) -> list[dict[str, Any]]:
    # Herdr's snapshot emits tabs in display order. Its `number` field is a
    # user-facing label and does not reliably track a later tab.move operation.
    return [tab for tab in snapshot.get("tabs", []) if tab.get("workspace_id") == workspace_id]


def panes_for_tab(snapshot: dict[str, Any], tab_id: str) -> list[dict[str, Any]]:
    return [pane for pane in snapshot.get("panes", []) if pane.get("tab_id") == tab_id]


def manifest_records() -> list[dict[str, Any]]:
    manifest = read_json(AGENT_MANIFEST_PATH, {"panes": []})
    records = manifest.get("panes", manifest.get("sessions", [])) if isinstance(manifest, dict) else []
    return [record for record in records if isinstance(record, dict)]


def default_resume_command(client: str, session_id: str, config_dir: object = None, fm_home: object = None) -> str | None:
    quoted_session = shlex.quote(session_id)
    if client == "codex":
        return f"codex resume {quoted_session}"
    if client == "claude":
        return claude_dirs.claude_resume_command(session_id, config_dir, fm_home)
    return None


def claude_session_exists(session_id: object) -> bool:
    """Whether any Claude config folder (this process's own, ~/.claude, or another account's) has a log for the session."""
    return claude_dirs.claude_session_exists(session_id, CLAUDE_PROJECTS_DIR.parent)


def claude_restore_config_dir(client: object, session_id: object, registered: dict[str, Any] | None = None) -> str | None:
    """The Claude config folder a resume has to name: where the session's log is, preferring the folder its registry record
    names, and nothing for the default folder. A pane run under another account (~/.claude-personal) is resumed under that
    account's folder, or the resume would start under the wrong one and not find the session."""
    if client != "claude" or not isinstance(session_id, str):
        return None
    registered = registered or {}
    prefer = registered.get("config_dir") if registered.get("session_id") == session_id else None
    return claude_dirs.config_dir_field(claude_dirs.session_config_dir(session_id, prefer, CLAUDE_PROJECTS_DIR.parent))


def claude_restore_fm_home(client: object, session_id: object, detected: object = None, registered: dict[str, Any] | None = None) -> str | None:
    """The Firstmate home a Claude session was started with, which a resume has to name or the session finds its conversation and
    loses its home: the `FM_HOME` of the running process the session was read from (what it has now is what it was started with;
    a process without one gives none, whatever an earlier record said), else, when the process cannot be read or there is none
    (a record that was restored from the registry), the registry record's `fm_home` for the same session. Nothing for Codex, a
    session that had none, or a value that is not an absolute path."""
    if client != "claude" or not isinstance(session_id, str):
        return None
    readable, value = claude_dirs.process_fm_home(getattr(detected, "pid", None))
    if readable:
        return value
    registered = registered or {}
    return claude_dirs.fm_home_field(registered.get("fm_home")) if registered.get("session_id") == session_id else None


def codex_session_exists(session_id: object) -> bool:
    if not isinstance(session_id, str) or not re.fullmatch(r"[0-9a-f-]{36}", session_id):
        return False
    return cached_codex_session_exists(session_id)


@lru_cache(maxsize=2048)
def cached_codex_session_exists(session_id: str) -> bool:
    try:
        with CODEX_SESSION_INDEX_PATH.open() as index:
            for line in index:
                if line.strip() and json.loads(line).get("id") == session_id:
                    return True
    except (OSError, json.JSONDecodeError):
        pass
    if not CODEX_SESSIONS_DIR.exists():
        return False
    for rollout in CODEX_SESSIONS_DIR.rglob("*.jsonl"):
        try:
            with rollout.open() as handle:
                metadata = json.loads(handle.readline()).get("payload", {})
        except (OSError, json.JSONDecodeError):
            continue
        if metadata.get("session_id") == session_id or metadata.get("id") == session_id:
            return True
    return False


def native_codex_session(pane: dict[str, Any]) -> tuple[str, str] | None:
    agent_session = pane.get("agent_session")
    if not isinstance(agent_session, dict) or agent_session.get("agent") != "codex":
        return None
    session_id = agent_session.get("value")
    return ("codex", session_id) if codex_session_exists(session_id) else None


def normalized_text(value: object) -> str:
    """Make terminal and rollout text comparable without weakening word matching."""
    return re.sub(r"\s+", " ", str(value)).strip().casefold()


def codex_message_text(content: object) -> str:
    """Extract the user text from Codex's string or typed-content message shapes."""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    text: list[str] = []
    for item in content:
        if isinstance(item, dict) and isinstance(item.get("text"), str):
            text.append(item["text"])
    return "\n".join(text)


def codex_interactive_resume_process(pane: dict[str, Any], session: str | None) -> bool:
    """Return true only for Codex's ID-less interactive resume picker."""
    pane_id = pane.get("pane_id")
    if pane.get("agent") != "codex" or not isinstance(pane_id, str):
        return False
    try:
        process_info = result_of(run_json(["pane", "process-info", "--pane", pane_id], session)).get(
            "process_info", {}
        )
    except OrganizerError:
        return False
    processes = process_info.get("foreground_processes", []) if isinstance(process_info, dict) else []
    for process in processes:
        if not isinstance(process, dict):
            continue
        command = str(process.get("cmdline") or "").strip()
        # `codex resume <id>` is handled above from process metadata. This is
        # the picker form, whose selected ID is intentionally absent from argv.
        if re.search(r"(?:^|/)codex(?:\s+[^\s]+)*\s+resume\s*$", command):
            return True
    return False


def codex_visible_prompt_signatures(pane_id: str, session: str | None) -> tuple[str, ...]:
    """Get strong user-authored prompt signatures from an otherwise ID-less pane."""
    try:
        text = run_command(
            ["pane", "read", pane_id, "--source", "recent-unwrapped", "--lines", "160"], session
        )
    except OrganizerError:
        return ()
    prompts: list[str] = []
    for line in text.splitlines():
        match = re.match(r"^\s*›\s+(.+?)\s*$", line)
        if not match:
            continue
        prompt = normalized_text(match.group(1))
        if (
            len(prompt) >= CODEX_INTERACTIVE_PROMPT_MINIMUM_LENGTH
            and prompt != "ask codex to do anything"
            and prompt not in prompts
        ):
            prompts.append(prompt)
    return tuple(prompts[-CODEX_INTERACTIVE_PROMPT_COUNT:])


def known_native_codex_session_ids(session: str | None) -> set[str]:
    """Never infer a second pane's active native Codex session from copied text."""
    try:
        snapshot = session_snapshot(session)
    except OrganizerError:
        return set()
    known: set[str] = set()
    for pane in snapshot.get("panes", []):
        if not isinstance(pane, dict):
            continue
        agent_session = pane.get("agent_session")
        if not isinstance(agent_session, dict) or agent_session.get("agent") != "codex":
            continue
        session_id = agent_session.get("value")
        if isinstance(session_id, str):
            known.add(session_id)
    return known


def matching_codex_rollout_sessions(
    prompt_signatures: tuple[str, ...], pane_cwd: object, excluded_session_ids: set[str]
) -> set[str]:
    """Find local Codex rollouts containing every visible prompt signature.

    This deliberately requires two distinct prompts and a unique result at the
    call site. A terminal transcript alone is not enough evidence to guess a
    resumable session ID.
    """
    if len(prompt_signatures) < CODEX_INTERACTIVE_PROMPT_COUNT or not CODEX_SESSIONS_DIR.exists():
        return set()
    expected_cwd = normalized_text(pane_cwd) if isinstance(pane_cwd, str) and pane_cwd else ""
    matches: set[str] = set()
    for rollout in CODEX_SESSIONS_DIR.rglob("*.jsonl"):
        try:
            with rollout.open(errors="replace") as handle:
                metadata = json.loads(handle.readline()).get("payload", {})
                if not isinstance(metadata, dict):
                    continue
                session_id = metadata.get("session_id") or metadata.get("id")
                if (
                    not isinstance(session_id, str)
                    or not re.fullmatch(r"[0-9a-f-]{36}", session_id)
                    or session_id in excluded_session_ids
                ):
                    continue
                rollout_cwd = metadata.get("cwd")
                if expected_cwd and normalized_text(rollout_cwd) != expected_cwd:
                    continue
                messages: list[str] = []
                for line in handle:
                    row = json.loads(line)
                    payload = row.get("payload", {})
                    if (
                        row.get("type") == "response_item"
                        and isinstance(payload, dict)
                        and payload.get("type") == "message"
                        and payload.get("role") == "user"
                    ):
                        messages.append(normalized_text(codex_message_text(payload.get("content"))))
        except (OSError, json.JSONDecodeError):
            continue
        if all(any(signature in message for message in messages) for signature in prompt_signatures):
            matches.add(session_id)
    return matches


def codex_interactive_resume_session(pane: dict[str, Any], session: str | None) -> tuple[str, str] | None:
    """Recover a picker-selected Codex session only when local evidence is unique."""
    if not codex_interactive_resume_process(pane, session):
        return None
    pane_id = pane.get("pane_id")
    if not isinstance(pane_id, str):
        return None
    signatures = codex_visible_prompt_signatures(pane_id, session)
    pane_cwd = pane.get("foreground_cwd") or pane.get("cwd")
    matches = matching_codex_rollout_sessions(signatures, pane_cwd, known_native_codex_session_ids(session))
    return ("codex", next(iter(matches))) if len(matches) == 1 else None


def agent_session_from_process(pane: dict[str, Any], session: str | None) -> tuple[str, str] | None:
    """Return a real CLI session ID, never Herdr's display-only agent ID."""
    client = pane.get("agent")
    pane_id = pane.get("pane_id")
    if client not in {"codex", "claude"} or not isinstance(pane_id, str):
        return None
    try:
        process_info = result_of(run_json(["pane", "process-info", "--pane", pane_id], session)).get("process_info", {})
    except OrganizerError:
        return None
    processes = process_info.get("foreground_processes", []) if isinstance(process_info, dict) else []
    for process in processes:
        if not isinstance(process, dict):
            continue
        command = str(process.get("cmdline") or "")
        if client == "codex":
            match = re.search(r"(?:^|/)codex(?:\s+\S+)*\s+resume\s+([^\s]+)", command)
            if match and codex_session_exists(match.group(1)):
                return client, match.group(1)
        if client == "claude":
            argv = process.get("argv")
            executable = ""
            if isinstance(argv, list) and argv:
                executable = Path(str(argv[0])).name
            if executable != "claude":
                continue
            pid = process.get("pid")
            if not isinstance(pid, int):
                continue
            # The pid record is in the config folder the process runs under: ~/.claude or another account's folder.
            for _folder, session_data in claude_dirs.pid_session_records(pid, CLAUDE_PROJECTS_DIR.parent):
                session_id = session_data.get("sessionId")
                if claude_session_exists(session_id):
                    return claude_dirs.AgentSession(client, session_id, pid)  # a pair, and the process it was read from
            match = re.search(r"(?:^|/)claude(?:\s+code)?\s+(?:--resume|resume)\s+([^\s]+)", command)
            if match and claude_session_exists(match.group(1)):
                return claude_dirs.AgentSession(client, match.group(1), pid)
    return None


def agent_restore_records(
    panes: Iterable[dict[str, Any]], session: str | None, records: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    by_pane = {
        record.get("pane_id"): record
        for record in records
        if record.get("pane_id") and record.get("herdr_session") == (session or os.environ.get("HERDR_SESSION"))
    }
    restores: list[dict[str, Any]] = []
    for pane in panes:
        pane_id = pane.get("pane_id")
        registered = by_pane.get(pane_id, {})
        detected = agent_session_from_process(pane, session)
        native_codex = native_codex_session(pane)
        native = native_codex
        interactive = codex_interactive_resume_session(pane, session) if not detected and not native else None
        registered_client = registered.get("client")
        registered_session_id = registered.get("session_id")
        registered_valid = bool(
            registered_client in {"codex", "claude"}
            and isinstance(registered_session_id, str)
            and (
                (registered_client == "claude" and claude_session_exists(registered_session_id))
                or (registered_client == "codex" and codex_session_exists(registered_session_id))
            )
        )
        client = (
            detected[0]
            if detected
            else native[0]
            if native
            else interactive[0]
            if interactive
            else registered_client
            if registered_valid
            else pane.get("agent")
        )
        agent_session_id = (
            detected[1]
            if detected
            else native[1]
            if native
            else interactive[1]
            if interactive
            else registered_session_id
            if registered_valid
            else None
        )
        config_dir = claude_restore_config_dir(client, agent_session_id, registered) if agent_session_id else None
        fm_home = claude_restore_fm_home(client, agent_session_id, detected, registered) if agent_session_id else None
        command = default_resume_command(str(client), str(agent_session_id), config_dir, fm_home) if client and agent_session_id else None
        resumable = bool(command and client in {"codex", "claude"})
        if detected:
            restore_source = "process"
        elif native_codex:
            restore_source = "native_codex"
        elif interactive:
            restore_source = "local_rollout"
        elif registered_valid and registered.get("restore_source") in VERIFIER_RESTORE_SOURCES:
            restore_source = registered.get("restore_source")
        elif registered_valid:
            restore_source = "manifest"
        else:
            restore_source = "unavailable"
        restore = {
            "source_pane_id": pane_id,
            "client": client,
            "session_id": agent_session_id,
            "resume_command": command if resumable else None,
            "restore_status": "resumable" if resumable else "shell_only",
            "restore_source": restore_source,
        }
        if config_dir and resumable:
            restore["config_dir"] = config_dir
        if fm_home and resumable:
            restore["fm_home"] = fm_home  # only a session that was started with FM_HOME has the field, as only one with an account has config_dir
        restores.append(restore)
    return restores


def is_trusted_restore(restore: dict[str, Any]) -> bool:
    return (
        restore.get("restore_status") == "resumable"
        and restore.get("restore_source") in {
            "manifest", "process", "native_codex", "local_rollout", *VERIFIER_RESTORE_SOURCES
        }
    )


def unavailable_agent_restores(captured_tabs: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [
        restore
        for tab in captured_tabs
        for restore in tab.get("agent_restores", [])
        if restore.get("client") in {"codex", "claude"} and not is_trusted_restore(restore)
    ]


def capture_workspace(snapshot: dict[str, Any], workspace_id: str, session: str | None) -> dict[str, Any]:
    workspace = workspace_by_id(snapshot, workspace_id)
    records = manifest_records()
    captured_tabs: list[dict[str, Any]] = []
    for position, tab in enumerate(tabs_for_workspace(snapshot, workspace_id)):
        tab_id = str(tab["tab_id"])
        layout_result = socket_call(session, "layout.export", {"tab_id": tab_id})
        layout = layout_result.get("layout")
        if not isinstance(layout, dict):
            raise OrganizerError(f"Herdr did not return a layout for tab {tab_id}.")
        leaves = leaf_panes(layout.get("root"))
        if len(leaves) > MAX_LAYOUT_PANES:
            raise OrganizerError(
                f"Tab {tab_id} has {len(leaves)} panes. Herdr restore accepts at most {MAX_LAYOUT_PANES}."
            )
        panes = panes_for_tab(snapshot, tab_id)
        captured_tabs.append(
            {
                "source_tab_id": tab_id,
                "label": tab.get("label") or tab_id,
                "index": position,
                "focused": bool(tab.get("focused")),
                "layout": layout,
                "agent_restores": agent_restore_records(panes, session, records),
            }
        )
    return {
        "workspace": {
            "source_workspace_id": workspace_id,
            "label": workspace.get("label") or workspace_id,
            "focused": bool(workspace.get("focused")),
            "cwd": workspace.get("cwd"),
        },
        "tabs": captured_tabs,
    }


def capture_selected_tabs(snapshot: dict[str, Any], tab_ids: list[str], session: str | None) -> list[dict[str, Any]]:
    selected_ids = set(tab_ids)
    if len(selected_ids) != len(tab_ids):
        raise OrganizerError("Each --tab value must be unique.")
    known_tabs = {str(tab.get("tab_id")): tab for tab in snapshot.get("tabs", [])}
    missing = [tab_id for tab_id in tab_ids if tab_id not in known_tabs]
    if missing:
        raise OrganizerError(f"Selected tab(s) do not exist: {', '.join(missing)}.")
    records = manifest_records()
    captured: list[dict[str, Any]] = []
    # Preserve display order within each source workspace rather than click order.
    for position, tab in enumerate(snapshot.get("tabs", [])):
        tab_id = str(tab.get("tab_id"))
        if tab_id not in selected_ids:
            continue
        layout_result = socket_call(session, "layout.export", {"tab_id": tab_id})
        layout = layout_result.get("layout")
        if not isinstance(layout, dict):
            raise OrganizerError(f"Herdr did not return a layout for tab {tab_id}.")
        leaves = leaf_panes(layout.get("root"))
        if len(leaves) > MAX_LAYOUT_PANES:
            raise OrganizerError(
                f"Tab {tab_id} has {len(leaves)} panes. Herdr restore accepts at most {MAX_LAYOUT_PANES}."
            )
        captured.append(
            {
                "source_tab_id": tab_id,
                "source_workspace_id": tab.get("workspace_id"),
                "label": tab.get("label") or tab_id,
                "index": position,
                "layout": layout,
                "agent_restores": agent_restore_records(panes_for_tab(snapshot, tab_id), session, records),
            }
        )
    return captured


def active_agents(snapshot: dict[str, Any], workspace_id: str) -> list[dict[str, Any]]:
    tab_ids = {tab.get("tab_id") for tab in tabs_for_workspace(snapshot, workspace_id)}
    return [
        pane
        for pane in snapshot.get("panes", [])
        if pane.get("tab_id") in tab_ids and pane.get("agent_status") in ACTIVE_AGENT_STATUSES
    ]


def pane_is_shell_prompt(pane_id: str, session: str | None) -> bool:
    """Return true only when the foreground group is the shell and prompt helpers."""
    try:
        process_info = result_of(run_json(["pane", "process-info", "--pane", pane_id], session)).get("process_info", {})
    except OrganizerError:
        return False
    if not isinstance(process_info, dict):
        return False
    shell_pid = process_info.get("shell_pid")
    processes = process_info.get("foreground_processes")
    if not isinstance(shell_pid, int) or not isinstance(processes, list):
        return False
    process_names = set()
    includes_shell = False
    for process in processes:
        if not isinstance(process, dict):
            return False
        name = str(process.get("name") or process.get("argv0") or "")
        process_names.add(name.lstrip("-").lower())
        if process.get("pid") == shell_pid:
            includes_shell = True
    return includes_shell and bool(process_names) and process_names <= SHELL_PROCESS_NAMES


def empty_tab_cleanup_candidates(
    snapshot: dict[str, Any], workspace_id: str, session: str | None
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    eligible: list[dict[str, Any]] = []
    protected: list[dict[str, Any]] = []
    records = manifest_records()
    for tab in tabs_for_workspace(snapshot, workspace_id):
        tab_id = str(tab.get("tab_id"))
        panes = panes_for_tab(snapshot, tab_id)
        agent_panes = [pane.get("pane_id") for pane in panes if pane.get("agent")]
        if agent_panes:
            protected.append({"tab_id": tab_id, "reason": "agent_detected", "pane_ids": agent_panes})
            continue
        resumable_panes = [
            restore.get("source_pane_id")
            for restore in agent_restore_records(panes, session, records)
            if is_trusted_restore(restore)
        ]
        if resumable_panes:
            protected.append(
                {"tab_id": tab_id, "reason": "resumable_session", "pane_ids": resumable_panes}
            )
            continue
        non_shell_panes = [
            pane.get("pane_id")
            for pane in panes
            if not isinstance(pane.get("pane_id"), str) or not pane_is_shell_prompt(str(pane["pane_id"]), session)
        ]
        if non_shell_panes:
            protected.append({"tab_id": tab_id, "reason": "non_shell_process", "pane_ids": non_shell_panes})
            continue
        eligible.append(
            {"tab_id": tab_id, "label": tab.get("label") or tab_id, "pane_ids": [pane.get("pane_id") for pane in panes]}
        )
    return eligible, protected


def cleanup_empty_tabs_command(args: argparse.Namespace) -> None:
    snapshot = session_snapshot(args.session)
    workspace_by_id(snapshot, args.workspace)
    eligible, protected = empty_tab_cleanup_candidates(snapshot, args.workspace, args.session)
    kept_tab_id = None
    kept_reason = None
    close_workspace = False
    if eligible and len(eligible) == len(tabs_for_workspace(snapshot, args.workspace)):
        # Every tab is an empty shell, so the workspace itself is empty and closes with its last tab. Two cases keep
        # one tab so the command cannot pull the ground out from under itself or empty the whole session.
        if current_workspace_id(snapshot, args.session) == args.workspace:
            kept_reason = "running_inside"
        elif len(snapshot.get("workspaces", [])) <= 1:
            kept_reason = "only_workspace"
        else:
            close_workspace = True
        if kept_reason:
            kept_tab_id = eligible[-1]["tab_id"]
            eligible = eligible[:-1]
    preview = {
        "workspace_id": args.workspace,
        "tabs_to_close": eligible,
        "protected_tabs": protected,
        "kept_tab_id": kept_tab_id,
        "kept_reason": kept_reason,
        "close_workspace": close_workspace,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            f"Preview only. Re-run with --execute --confirm {args.workspace!r} to close {len(eligible)} empty shell tab(s)"
            + (" and the workspace itself, which has nothing else in it." if close_workspace else ".")
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.workspace, "Clean up empty tabs")
    # The preview is older than this call. Look again right before closing, because a user may have opened a tab or
    # started a process since, and a close cannot be undone.
    fresh = session_snapshot(args.session)
    if not any(item.get("workspace_id") == args.workspace for item in fresh.get("workspaces", [])):
        raise OrganizerError(f"Workspace {args.workspace} no longer exists. Nothing was closed.")
    still_empty, _ = empty_tab_cleanup_candidates(fresh, args.workspace, args.session)
    still_empty_ids = {str(tab["tab_id"]) for tab in still_empty}
    if close_workspace:
        live_ids = {str(tab.get("tab_id")) for tab in tabs_for_workspace(fresh, args.workspace)}
        planned_ids = {str(tab["tab_id"]) for tab in eligible}
        if live_ids != planned_ids or not live_ids <= still_empty_ids:
            raise OrganizerError(
                f"Workspace {args.workspace} changed since the preview: its tabs are no longer all empty shells. "
                "Nothing was closed. Run the preview again."
            )
        run_json(["workspace", "close", args.workspace], args.session)
        print(f"Closed workspace {args.workspace}: every tab was an empty shell, so it closed with its last tab.")
        return
    closing = [tab for tab in eligible if str(tab["tab_id"]) in still_empty_ids]
    for tab in closing:
        run_json(["tab", "close", str(tab["tab_id"])], args.session)
    print(f"Closed {len(closing)} empty shell tab(s) in workspace {args.workspace}.")
    if len(closing) != len(eligible):
        print(f"Left {len(eligible) - len(closing)} tab(s) open because they changed since the preview.")
    if kept_tab_id:
        reason = (
            "this command runs inside the workspace" if kept_reason == "running_inside" else "it is the only workspace in the session"
        )
        print(f"Kept {kept_tab_id} because {reason}.")


def archive_summary(archive: dict[str, Any]) -> dict[str, Any]:
    tabs = archive.get("capture", {}).get("tabs", [])
    restores = [restore for tab in tabs for restore in tab.get("agent_restores", [])]
    workspace = archive.get("capture", {}).get("workspace", {})
    return {
        "archive_id": archive.get("archive_id"),
        "batch_id": archive.get("batch_id"),
        "status": archive.get("status"),
        "created_at": archive.get("created_at"),
        "archived_at": archive.get("archived_at"),
        "restored_at": archive.get("restored_at"),
        "workspace_label": workspace.get("label"),
        "source_workspace_id": workspace.get("source_workspace_id"),
        "restored_workspace_id": archive.get("restore", {}).get("workspace_id"),
        "layout_workspace_id": (archive.get("layout_restore") or {}).get("workspace_id"),
        "tab_count": len(tabs),
        "pane_count": sum(len(leaf_panes(tab.get("layout", {}).get("root"))) for tab in tabs),
        "resumable_pane_count": sum(is_trusted_restore(item) for item in restores),
        "shell_only_pane_count": sum(not is_trusted_restore(item) for item in restores),
        "tabs": [
            {
                "id": tab.get("source_tab_id"),
                "label": tab.get("label") or tab.get("source_tab_id"),
                "pane_count": len(leaf_panes(tab.get("layout", {}).get("root"))),
                "resumable_agent_count": sum(is_trusted_restore(item) for item in tab.get("agent_restores", [])),
                "unresumable_agent_count": sum(not is_trusted_restore(item) for item in tab.get("agent_restores", [])),
            }
            for tab in tabs
        ],
    }


def load_archives() -> list[dict[str, Any]]:
    if not ARCHIVE_DIR.exists():
        return []
    archives = [read_json(path, {}) for path in ARCHIVE_DIR.glob("*.json")]
    return sorted(archives, key=lambda archive: str(archive.get("created_at", "")), reverse=True)


CLAUDE_PROJECTS_DIR = Path(os.environ.get("CLAUDE_CONFIG_DIR", str(Path.home() / ".claude"))).expanduser() / "projects"


def claude_projects_dirs() -> list[Path]:
    """Every folder of Claude session logs, in the order a lookup tries them: CLAUDE_PROJECTS_DIR (this process's own config
    folder), then ~/.claude, then each other ~/.claude<anything> folder that holds projects/, then the folder CLAUDE_CONFIG_DIR
    names. A pane run under another CLAUDE_CONFIG_DIR (a second account such as ~/.claude-personal) keeps its logs there, and
    Herdr does not say which folder a pane uses. The rule is claude_config_dirs.py's, shared with the identity verifier and the
    session registry, so each finds a pane's session in the folder it really uses."""
    return claude_dirs.claude_projects_dirs(CLAUDE_PROJECTS_DIR.parent)
AGENT_LOG_TAIL_BYTES = 4_000_000
AGENT_RECENT_PATHS = 400
ABSOLUTE_PATH_IN_COMMAND = re.compile(r"(?<![\w.])/(?:Users|home|Volumes|opt|private)/[^\s'\"`;|&()<>\\]+")
SAFE_SESSION_ID = re.compile(r"^[A-Za-z0-9-]{8,64}$")
# Tools that change a file, and shell commands that most likely do. A command that only reads or lists is not a write.
AGENT_WRITE_TOOLS = {"Edit", "Write", "MultiEdit", "NotebookEdit"}
GIT_WRITE_SUBCOMMANDS = {"add", "commit", "mv", "rm", "checkout", "switch", "restore", "stash", "apply", "merge", "rebase", "cherry-pick"}
# Commands that change every path they are given, and commands that only change the last path (the destination).
SHELL_WRITE_ALL = {"mv", "rm", "mkdir", "touch", "tee", "patch", "truncate"}
SHELL_WRITE_DESTINATION = {"cp", "install", "ln", "rsync"}
SHELL_WRAPPERS = {"sudo", "env", "command", "time", "nohup", "exec"}
SHELL_INTERPRETERS = {"bash", "sh", "zsh", "dash", "ksh"}
# Package managers change the folder they run in (or the one given with --prefix, -C or --cwd) when they install.
PACKAGE_MANAGERS = {"npm", "pnpm", "yarn", "bun", "pip", "pip3", "uv"}
PACKAGE_WRITE_SUBCOMMANDS = {"install", "i", "ci", "add", "remove", "uninstall", "update", "upgrade", "sync"}
MAX_SHELL_NESTING = 3
SHELL_SEPARATORS = {";", "&&", "||", "|", "&", "|&"}
# Git options that take a value, so the value is not mistaken for the subcommand.
GIT_VALUE_OPTIONS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"}


def split_unquoted_newlines(command: str) -> str:
    """Turn each newline outside quotes into a `;`, so shlex sees one command per line."""
    out: list[str] = []
    quote = ""
    escaped = False
    for char in command:
        if escaped:
            escaped = False
        elif char == "\\" and quote != "'":
            escaped = True
        elif quote:
            quote = "" if char == quote else quote
        elif char in "'\"":
            quote = char
        elif char == "\n":
            char = " ; "
        out.append(char)
    return "".join(out)


def shell_command_paths(command: str, directory: str | None = None, depth: int = 0) -> list[tuple[str, bool]]:
    """(absolute path, was it written) for each absolute path in a shell command.

    A path is written when it is a redirect target (other than /dev/null), an argument of a command that changes files
    (a write command's destination for cp, mv, install and the like), or the folder a file-changing command runs in.
    Reading, listing, `2>/dev/null` and `2>&1` do not count, and neither does the source side of a copy. A command
    wrapped in `bash -c '...'` is read again as its own command line, `find ... -delete` and package installs count,
    and code run by an interpreter (`python -c`) is not understood, so it reads as a read.
    """
    try:
        lexer = shlex.shlex(split_unquoted_newlines(command), posix=True, punctuation_chars=True)
        lexer.whitespace_split = True
        lexer.commenters = ""
        tokens = list(lexer)
    except ValueError:
        return [(path, False) for path in ABSOLUTE_PATH_IN_COMMAND.findall(command)]
    found: list[tuple[str, bool]] = []
    segment: list[str] = []

    def paths_in(token: str) -> list[str]:
        return ABSOLUTE_PATH_IN_COMMAND.findall(token)

    def flush() -> None:
        nonlocal directory, segment
        words = list(segment)
        segment = []
        while words and (re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", words[0]) or words[0] in SHELL_WRAPPERS):
            words.pop(0)
        if not words:
            return
        name = Path(words[0]).name
        args = words[1:]
        if name in SHELL_INTERPRETERS:
            inner = next((args[i + 1] for i, arg in enumerate(args[:-1]) if re.fullmatch(r"-[A-Za-z]*c[A-Za-z]*", arg)), None)
            if inner is not None and depth < MAX_SHELL_NESTING:
                found.extend(shell_command_paths(inner, directory, depth + 1))
                return
        if name in {"cd", "pushd"}:
            target = next((path for arg in args for path in paths_in(arg)), None)
            if target:
                directory = target
            found.extend((path, False) for arg in args for path in paths_in(arg))
            return
        written: set[int] = set()  # indexes into args that are written
        changes_files = False
        if name == "git":
            index, folder = 0, None
            while index < len(args) and args[index].startswith("-"):
                if args[index] == "-C" and index + 1 < len(args):
                    folder = args[index + 1]
                index += 2 if args[index] in GIT_VALUE_OPTIONS else 1
            subcommand = args[index] if index < len(args) else ""
            if subcommand in GIT_WRITE_SUBCOMMANDS:
                changes_files = True
                written.update(i for i, arg in enumerate(args) if paths_in(arg))
                if folder and paths_in(folder):
                    directory = paths_in(folder)[0]
        elif name in SHELL_WRITE_ALL or (name == "sed" and any(re.fullmatch(r"-[A-Za-z]*i\S*|--in-place\S*", arg) for arg in args)):
            changes_files = True
            written.update(i for i, arg in enumerate(args) if paths_in(arg))
        elif name == "find" and (
            "-delete" in args
            or any(arg in {"-exec", "-execdir", "-ok", "-okdir"} and args[i + 1 : i + 2] and Path(args[i + 1]).name in SHELL_WRITE_ALL | SHELL_WRITE_DESTINATION for i, arg in enumerate(args))
        ):
            changes_files = True
            written.update(i for i, arg in enumerate(args) if paths_in(arg))
        elif name in PACKAGE_MANAGERS and any(arg in PACKAGE_WRITE_SUBCOMMANDS for arg in args[:3]):
            changes_files = True
            written.update(i for i, arg in enumerate(args) if paths_in(arg))
        elif name in SHELL_WRITE_DESTINATION:
            changes_files = True
            operands = [i for i, arg in enumerate(args) if not arg.startswith("-")]
            if operands and paths_in(args[operands[-1]]):
                written.add(operands[-1])
        wrote_a_path = False
        for i, arg in enumerate(args):
            for path in paths_in(arg):
                found.append((path, i in written))
                wrote_a_path = wrote_a_path or i in written
        if changes_files and not wrote_a_path and directory:
            found.append((directory, True))  # a relative path, so the folder the command runs in is what changed

    index = 0
    while index < len(tokens):
        token = tokens[index]
        if token in SHELL_SEPARATORS or set(token) <= set("();&|") and token:
            flush()
        elif (token.startswith(">") and not token.startswith(">&")) or token in {"&>", "&>>"}:
            target = tokens[index + 1] if index + 1 < len(tokens) else ""
            index += 1
            if target and not target.startswith("/dev/") and not target.startswith("&"):
                target_paths = paths_in(target)
                if target_paths:
                    found.extend((path, True) for path in target_paths)
                elif directory:
                    found.append((directory, True))
        elif token.startswith("<"):
            index += 1  # a redirected input is a read, handled as an ordinary argument below
            if index < len(tokens):
                found.extend((path, False) for path in paths_in(tokens[index]))
        else:
            segment.append(token)
        index += 1
    flush()
    return found


def clean_folder(value: object) -> str | None:
    if isinstance(value, str) and value.startswith("/") and not any(ord(char) < 32 or ord(char) == 127 for char in value):
        return value
    return None


def read_git_marker(root: str) -> str | None:
    """The shared git directory a repository root's `.git` entry points at, read without starting git.

    A normal clone has a `.git` folder, which is the shared directory. A linked worktree has a `.git` file reading
    `gitdir: <worktree git dir>`, and that directory's `commondir` file names the shared directory. Anything unusual
    (an unreadable or malformed marker, a missing target) returns None so the caller asks git instead.
    """
    marker = os.path.join(root, ".git")
    if os.path.isdir(marker):
        return os.path.realpath(marker)
    try:
        with open(marker, encoding="utf-8") as handle:
            first = handle.readline(4096).strip()
    except OSError:
        return None
    if not first.startswith("gitdir:"):
        return None
    git_dir = Path(first[len("gitdir:"):].strip())
    if not git_dir.is_absolute():
        git_dir = Path(root) / git_dir
    if not git_dir.is_dir():
        return None
    try:
        common = (git_dir / "commondir").read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        return str(git_dir.resolve())
    except OSError:
        return None
    return str((git_dir / common).resolve()) if common else None


def git_root_and_common_dir_from_files(folder: str) -> tuple[str, str] | None | bool:
    """Find a folder's repository by walking up to the nearest `.git` entry.

    Returns the (root, shared git directory) pair, None when no folder above has a `.git` entry (not in a repository),
    or False when an entry exists but cannot be read safely, so the caller should ask git.
    """
    current = os.path.realpath(folder)
    while True:
        if os.path.lexists(os.path.join(current, ".git")):
            common = read_git_marker(current)
            return (current, common) if common else False
        parent = os.path.dirname(current)
        if parent == current:
            return None
        current = parent


@lru_cache(maxsize=4096)
def git_root_and_common_dir(path: str) -> tuple[str, str] | None:
    """The repository root a path is in and the shared git directory every worktree of that repository points at.

    Reads the `.git` markers directly, which is what dominated the live snapshot's time when it asked git once per
    touched folder. It asks git only when the markers are not enough: GIT_DIR or GIT_WORK_TREE is set, or a `.git`
    entry has an unusual shape.
    """
    folder = path
    while folder and not os.path.isdir(folder):
        parent = os.path.dirname(folder)
        if parent == folder:
            return None
        folder = parent
    if not os.environ.get("GIT_DIR") and not os.environ.get("GIT_WORK_TREE"):
        found = git_root_and_common_dir_from_files(folder)
        if found is not False:
            return found
    try:
        completed = subprocess.run(
            ["git", "-C", folder, "rev-parse", "--show-toplevel", "--git-common-dir"],
            check=False, text=True, capture_output=True, timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    lines = completed.stdout.splitlines()
    if completed.returncode != 0 or len(lines) != 2:
        return None
    common = Path(lines[1]) if Path(lines[1]).is_absolute() else Path(folder) / lines[1]
    return lines[0], str(common.resolve())


def claude_session_log(session_id: str) -> Path | None:
    """The session's log: of the copies in several Claude config folders (an account switch copies it), the one the reader store reads
    (claude_config_dirs.pick_copy: the longer, else the one written last), so a switched session is read where it holds the most."""
    if not SAFE_SESSION_ID.match(session_id):
        return None
    return claude_dirs.session_log(session_id, CLAUDE_PROJECTS_DIR.parent)


def recent_claude_paths(log: Path) -> list[tuple[str, bool]]:
    """(absolute path, was it written) for the tool calls at the end of a Claude session log, oldest first."""
    try:
        with log.open("rb") as handle:
            size = handle.seek(0, os.SEEK_END)
            handle.seek(max(0, size - AGENT_LOG_TAIL_BYTES))
            if size > AGENT_LOG_TAIL_BYTES:
                handle.readline()
            lines = handle.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    found: list[tuple[str, bool]] = []
    for line in lines:
        if '"tool_use"' not in line:
            continue
        try:
            message = json.loads(line).get("message") or {}
        except (ValueError, AttributeError):
            continue
        content = message.get("content") if isinstance(message, dict) else None
        for block in content if isinstance(content, list) else []:
            if not isinstance(block, dict) or block.get("type") != "tool_use" or not isinstance(block.get("input"), dict):
                continue
            tool_input = block["input"]
            writes = block.get("name") in AGENT_WRITE_TOOLS
            found.extend(
                (value, writes) for key in ("file_path", "path", "notebook_path")
                if isinstance((value := tool_input.get(key)), str) and value.startswith("/")
            )
            if isinstance(tool_input.get("command"), str):
                found.extend(shell_command_paths(tool_input["command"]))
    return found[-AGENT_RECENT_PATHS:]


def inferred_agent_folder(pane: dict[str, Any]) -> str | None:
    """The clone a Claude agent really works in, when that differs from the folder its shell started in.

    Herdr reports the shell's folder. An agent often starts in a project's main checkout and edits in a separate
    worktree of the same project, using absolute paths, so the shell folder says nothing about where the work is. The
    session log lists the files the agent touched. Among the worktrees of the shell folder's own repository (same shared
    git directory), the one the agent wrote to most in its recent tool calls is its working clone: edits, writes and
    shell commands that change files count, and reads or listings do not. Only when the agent wrote to none of them does
    the one it read most decide. Nothing is inferred when the shell is not in a repository, the log is missing, or the
    agent only touched the shell's own checkout.
    """
    shell = clean_folder(pane.get("foreground_cwd") or pane.get("cwd"))
    session = pane.get("agent_session")
    if pane.get("agent") != "claude" or not shell or not isinstance(session, dict) or not isinstance(session.get("value"), str):
        return None
    log = claude_session_log(session["value"])
    shell_repo = git_root_and_common_dir(shell)
    if log is None or shell_repo is None:
        return None
    shell_root, common = shell_repo
    repos: dict[str, tuple[str, str] | None] = {}
    written: dict[str, int] = {}
    read: dict[str, int] = {}
    for path, was_written in recent_claude_paths(log):
        # A touched file belongs to the nearest folder that is a repository root; cache by folder to keep git calls few.
        folder = path if os.path.isdir(path) else os.path.dirname(path)
        if folder not in repos:
            repos[folder] = git_root_and_common_dir(folder)
        repo = repos[folder]
        if repo and repo[1] == common and repo[0] != shell_root:
            bucket = written if was_written else read
            bucket[repo[0]] = bucket.get(repo[0], 0) + 1
    counts = written or read
    if not counts:
        return None
    return clean_folder(max(counts, key=lambda root: counts[root]))


def pane_working_folders(panes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The distinct folders a tab's panes work in, each with the panes that are in it, so the page can offer a cd.

    An agent's inferred working clone (source `agent_files`) comes first. The folder a pane's foreground process runs
    in wins over the folder the pane started in (source `pane`). Only an absolute single-line path is kept; anything
    else cannot be turned into a safe command.
    """
    folders: dict[tuple[str, str], list[str]] = {}
    for pane in panes:
        pane_id = str(pane.get("pane_id"))
        agent_folder = inferred_agent_folder(pane)
        if agent_folder:
            folders.setdefault((agent_folder, "agent_files"), []).append(pane_id)
        folder = clean_folder(pane.get("foreground_cwd") or pane.get("cwd"))
        if folder:
            folders.setdefault((folder, "pane"), []).append(pane_id)
    ordered = sorted(folders.items(), key=lambda item: item[0][1] != "agent_files")
    return [{"path": path, "source": source, "pane_ids": pane_ids} for (path, source), pane_ids in ordered]


def public_workspace(
    snapshot: dict[str, Any], workspace: dict[str, Any], session: str | None, records: list[dict[str, Any]]
) -> dict[str, Any]:
    workspace_id = str(workspace["workspace_id"])
    tabs: list[dict[str, Any]] = []
    for position, tab in enumerate(tabs_for_workspace(snapshot, workspace_id)):
        panes = panes_for_tab(snapshot, str(tab["tab_id"]))
        statuses: dict[str, int] = {}
        for pane in panes:
            status = str(pane.get("agent_status") or "idle")
            statuses[status] = statuses.get(status, 0) + 1
        restores = [
            restore for restore in agent_restore_records(panes, session, records) if restore.get("client") in {"codex", "claude"}
        ]
        agent_resume = [
            {
                "pane_id": restore.get("source_pane_id"),
                "client": restore.get("client"),
                "status": "resumable" if is_trusted_restore(restore) else "needs_registration",
                "source": restore.get("restore_source"),
            }
            for restore in restores
        ]
        # The verified client session id of each agent pane, so the page can offer a copy button. Only a trusted,
        # well-formed id is kept; the page treats this field as the one place a session id may appear.
        agent_sessions = [
            {"pane_id": str(restore.get("source_pane_id")), "client": restore.get("client"), "session_id": restore.get("session_id")}
            for restore in restores
            if is_trusted_restore(restore)
            and isinstance(restore.get("session_id"), str)
            and re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", restore["session_id"])
        ]
        tabs.append(
            {
                "id": tab.get("tab_id"),
                "label": tab.get("label") or tab.get("tab_id"),
                "index": position,
                "focused": bool(tab.get("focused")),
                "pane_count": len(panes),
                "agent_statuses": statuses,
                "agent_resume": agent_resume,
                "agent_sessions": agent_sessions,
                "working_folders": pane_working_folders(panes),
            }
        )
    return {
        "id": workspace_id,
        "label": workspace.get("label") or workspace_id,
        "focused": bool(workspace.get("focused")),
        "tab_count": len(tabs),
        "pane_count": sum(tab["pane_count"] for tab in tabs),
        "tabs": tabs,
    }


def snapshot_command(args: argparse.Namespace) -> None:
    snapshot = session_snapshot(args.session)
    records = manifest_records()
    document = {
        "version": 1,
        "generated_at": now(),
        "herdr_session": args.session or os.environ.get("HERDR_SESSION"),
        "workspaces": [
            public_workspace(snapshot, workspace, args.session, records) for workspace in snapshot.get("workspaces", [])
        ],
        "archives": [archive_summary(archive) for archive in load_archives()],
        "batches": [batch_summary(batch) for batch in load_batches()],
    }
    write_json(LIVE_SNAPSHOT_PATH, document)
    print(f"Wrote {LIVE_SNAPSHOT_PATH}")
    print(
        f"{len(document['workspaces'])} workspaces, {len(document['archives'])} archives and "
        f"{len(document['batches'])} batches available to the organizer."
    )


def archive_id_for(label: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", label.lower()).strip("-") or "workspace"
    base = f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-{slug}"
    candidate = base
    sequence = 2
    while (ARCHIVE_DIR / f"{candidate}.json").exists():
        candidate = f"{base}-{sequence}"
        sequence += 1
    return candidate


def move_id_for(destination_workspace_id: str) -> str:
    return f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-move-to-{destination_workspace_id}"


def require_execute_confirmation(execute: bool, confirmation: str | None, expected: str, action: str) -> None:
    if not execute:
        raise OrganizerError(f"{action} is a preview. Add --execute --confirm {expected!r} to make the change.")
    if confirmation != expected:
        raise OrganizerError(f"{action} requires --confirm {expected!r}.")


def prepare_archive(
    archive_id: str, capture: dict[str, Any], session: str | None, batch_id: str | None = None, snapshot: bool = False
) -> tuple[Path, dict[str, Any]]:
    """Write the archive file in the prepared state, before anything is closed.

    A snapshot closes nothing, so its file is written once, already `archived`, and flagged `snapshot`: its workspace
    is still open and a restore must first check whether Herdr brought that workspace back by itself.
    """
    archive = {
        "version": 1,
        "archive_id": archive_id,
        "status": "archived" if snapshot else "prepared",
        "created_at": now(),
        "herdr_session": session or os.environ.get("HERDR_SESSION"),
        "capture": capture,
        "restore": {},
    }
    if batch_id:
        archive["batch_id"] = batch_id
    if snapshot:
        archive["snapshot"] = True
        archive["archived_at"] = archive["created_at"]
    archive_path = ARCHIVE_DIR / f"{archive_id}.json"
    write_json(archive_path, archive)
    return archive_path, archive


def close_archived_workspace(
    archive_path: Path, archive: dict[str, Any], workspace_id: str, session: str | None
) -> None:
    try:
        run_json(["workspace", "close", workspace_id], session)
    except OrganizerError as error:
        archive["status"] = "close_failed"
        archive["error"] = str(error)
        write_json(archive_path, archive)
        raise
    archive["status"] = "archived"
    archive["archived_at"] = now()
    write_json(archive_path, archive)


def archive_command(args: argparse.Namespace) -> None:
    snapshot = session_snapshot(args.session)
    workspace = workspace_by_id(snapshot, args.workspace)
    active = active_agents(snapshot, args.workspace)
    capture = capture_workspace(snapshot, args.workspace, args.session)
    if active and not args.allow_active:
        raise OrganizerError(
            f"Workspace {args.workspace} has {len(active)} working or blocked agent pane(s). "
            "Resolve them first, or explicitly use --allow-active."
        )
    unavailable = unavailable_agent_restores(capture["tabs"])
    if unavailable and not args.allow_unresumable_agents:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"Workspace {args.workspace} has {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "Do not archive them. Resume or register the sessions first, or explicitly use --allow-unresumable-agents."
        )
    archive_id = archive_id_for(str(workspace.get("label") or args.workspace))
    summary = {
        "archive_id": archive_id,
        "workspace": capture["workspace"],
        "tab_count": len(capture["tabs"]),
        "pane_count": sum(len(leaf_panes(tab["layout"].get("root"))) for tab in capture["tabs"]),
        "active_agent_panes": len(active),
        "resumable_agent_panes": sum(
            is_trusted_restore(item) for tab in capture["tabs"] for item in tab.get("agent_restores", [])
        ),
        "unresumable_agent_panes": len(unavailable),
    }
    if not args.execute:
        print(json.dumps(summary, indent=2))
        print(f"Preview only. Re-run with --execute --confirm {args.workspace!r} to archive this workspace.")
        return

    require_execute_confirmation(args.execute, args.confirm, args.workspace, "Archive")
    archive_path, archive = prepare_archive(archive_id, capture, args.session)
    close_archived_workspace(archive_path, archive, args.workspace, args.session)
    print(f"Archived workspace {args.workspace} as {archive_id}.")
    print("The original processes were stopped. Restore will create fresh shells and can resume supported agents.")


# ---- Batches: archive every safe workspace at once, restore a whole group ----
#
# A batch is one `archive-all` run. Its manifest names the archives that run
# created and the workspaces it skipped. The manifest never holds session ids or
# resume commands; those stay in the archive files. A member's status is always
# read from its archive file, so a deleted archive shows as deleted.

BATCH_ID_PATTERN = re.compile(r"^batch-[0-9]{8}-[0-9]{6}(-[0-9]+)?$")
RESTORABLE_MEMBER_STATUS = "archived"
RESTORED_STATUSES = {"restored", "resumed"}


@contextmanager
def batch_run_lock(action: str) -> Iterable[None]:
    """Only one archive-all or restore-batch run at a time, so two runs cannot duplicate work."""
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    path = STATE_DIR / "batch-run.lock"
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise OrganizerError(
                f"Another archive, restore or delete run is already in progress. Wait for it to finish, then run {action} again."
            ) from error
        yield
    finally:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        finally:
            os.close(descriptor)


def with_batch_lock(action: str, function):
    """Make a command that creates, restores or deletes archives take the same lock as archive-all and restore-batch.

    Only the executing form locks; a preview changes nothing. Without this, a single restore could run beside a
    group restore and create a duplicate workspace.
    """

    def locked(args: argparse.Namespace) -> None:
        if getattr(args, "execute", False):
            with batch_run_lock(action):
                function(args)
        else:
            function(args)

    return locked


def batch_id_for() -> str:
    base = f"batch-{datetime.now().strftime('%Y%m%d-%H%M%S')}"
    candidate = base
    sequence = 2
    while (BATCH_DIR / f"{candidate}.json").exists():
        candidate = f"{base}-{sequence}"
        sequence += 1
    return candidate


# ---- Owner records: the firstmate or secondmate home that spawned a worker ----
#
# A worker spawned by a firstmate home is bound to a Herdr pane by the home's `state/<task>.meta` (window,
# herdr_workspace_id, herdr_tab_id, herdr_pane_id). Archiving closes that pane and a restore, a move or a reboot rebuilds
# the tab under new ids, so the record goes stale: the home then reads the live worker as gone, cannot steer it and may
# start a duplicate. After every command that closes or rebuilds tabs this section rewrites the record to the new ids, or
# marks it archived, and says loudly what it could not do. The tab label (`fm-<task>`) is the handle that survives.

OWNER_STATE_GLOBS = ("~/.treehouse/firstmate-*/*/firstmate/state", "~/fm-homes/*/state")
# A firstmate checkout that is itself the home, at its usual places. One counts only when it is laid out as a home, and only through
# handoff_homes (which panes firstmate owns, whose scripts are used, where a handoff may lie): record keeping does not reach into it.
FIRSTMATE_CHECKOUTS = ("~/firstmate", "~/workspace/firstmate")
OWNER_STATE_ENV = "HERDR_ORGANIZER_OWNER_STATE_DIRS"
OWNER_META_FIELDS = ("window", "herdr_workspace_id", "herdr_tab_id", "herdr_pane_id")
OWNER_PRESENTATION_FIELDS = ("workspace_id", "tab_id", "pane_id")
NO_LIVE_TAB = "no live tab carries its label"
OWNER_RECORD_COMMANDS = {
    "archive", "archive-all", "restore-batch", "archive-tabs", "add-tabs-to-batch", "finish-tab-add",
    "cleanup-empty-tabs", "restore", "restore-tab", "restore-tabs", "move-tabs", "resume-move",
}
# Old pane id -> new pane id for every pane the running command rebuilt or adopted. The restore paths fill it in.
PANE_MOVES: dict[str, str] = {}


def note_pane_moves(pane_map: dict[str, str]) -> None:
    PANE_MOVES.update({str(old): str(new) for old, new in pane_map.items() if old and new and str(old) != str(new)})


def parse_key_values(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in text.splitlines():
        key, separator, value = line.partition("=")
        if separator and re.fullmatch(r"[A-Za-z0-9_]+", key) and key not in values:
            values[key] = value
    return values


def rewrite_key_values(text: str, updates: dict[str, str]) -> str:
    """Replace the first line of each updated key and keep every other line exactly as it was."""
    pending = dict(updates)
    lines = []
    for line in text.splitlines(keepends=True):
        key = line.partition("=")[0]
        if "=" in line and key in pending:
            ending = "\n" if line.endswith("\n") else ""
            lines.append(f"{key}={pending.pop(key)}{ending}")
        else:
            lines.append(line)
    return "".join(lines)


def firstmate_home_at(folder: str) -> Path | None:
    """The firstmate home `folder` is or lies under: the nearest one up that holds both `bin/fm-spawn.sh` and `state/`."""
    resolved = Path(os.path.realpath(folder))
    for candidate in (resolved, *resolved.parents):
        if os.path.isfile(candidate / "bin" / "fm-spawn.sh") and os.path.isdir(candidate / "state"):
            return candidate
    return None


def owner_state_dirs() -> list[Path]:
    override = os.environ.get(OWNER_STATE_ENV)
    if override is not None:
        candidates = [Path(item) for item in override.split(os.pathsep) if item]
    else:
        candidates = [Path(item) for pattern in OWNER_STATE_GLOBS for item in sorted(glob.glob(os.path.expanduser(pattern)))]
    found: dict[Path, Path] = {}
    for candidate in candidates:
        if candidate.is_dir():
            found.setdefault(candidate.resolve(), candidate)
    return list(found.values())


def owner_records(session: str, state_dirs: list[Path]) -> list[dict[str, Any]]:
    """Every herdr task record of this session, with its four endpoint fields, across the given homes."""
    records: list[dict[str, Any]] = []
    for state_dir in state_dirs:
        for meta_path in sorted(state_dir.glob("*.meta")):
            if meta_path.name.startswith("."):
                continue
            try:
                text = meta_path.read_text()
            except OSError:
                continue
            values = parse_key_values(text)
            if values.get("backend") != "herdr" or values.get("herdr_session") != session:
                continue
            if not all(values.get(field) for field in OWNER_META_FIELDS):
                continue
            records.append({
                "path": meta_path, "state_dir": state_dir, "key": meta_path.stem, "text": text, "values": values,
                "task": values.get("endpoint_task_id") or meta_path.stem,
            })
    return records


def owner_expected_labels(record: dict[str, Any]) -> set[str]:
    """The tab labels a worker's tab may carry: `fm-<task>`, the label its home recorded and, for a secondmate only, the
    bare task id. Any other task id is a name anyone may give a tab (`notes`), so it proves nothing."""
    labels = {f"fm-{record['task']}"}
    if record["values"].get("kind") == "secondmate":
        labels.add(record["task"])
    presentation = record["state_dir"] / f"{record['key']}.herdr-presentation"
    try:
        recorded = parse_key_values(presentation.read_text()).get("task_label")
    except OSError:
        recorded = None
    if recorded:
        labels.add(recorded)
    return labels


def replace_file_atomically(path: Path, expected: str, text: str) -> Path:
    """Keep a backup beside the file, then swap the new text in. Refuses when the file changed since it was read."""
    if path.read_text() != expected:
        raise OrganizerError(f"{path.name} changed while the organizer was working")
    backup = path.with_name(f"{path.name}.herdr-relink-{datetime.now().strftime('%Y%m%dT%H%M%S')}-{uuid.uuid4().hex[:6]}.bak")
    backup.write_text(expected)
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(descriptor, "w") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary, stat.S_IMODE(path.stat().st_mode))
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise
    return backup


def owner_describe(record: dict[str, Any]) -> str:
    return f"{record['task']} in {record['state_dir']}"


def owner_relink_target(
    record: dict[str, Any],
    panes: dict[str, dict[str, Any]],
    tabs: dict[str, dict[str, Any]],
    owners: dict[str, list[dict[str, Any]]] | None = None,
) -> tuple[str | None, str]:
    """The live pane this worker now runs in, or None with the reason. A pane the command itself rebuilt is exact; otherwise
    the one live tab carrying the worker's label, with one pane or exactly one agent pane.

    `owners` maps a pane id to every record, in any home, that already names it. A pane another record owns is never a
    target: the worker running there is that record's, whatever label it carries.
    """
    target, why = owner_label_target(record, panes, tabs)
    if target is not None:
        other = [item for item in (owners or {}).get(target, []) if item is not record]
        if other:
            return None, f"pane {target} already belongs to the record of {owner_describe(other[0])}"
    return target, why


def owner_label_target(
    record: dict[str, Any], panes: dict[str, dict[str, Any]], tabs: dict[str, dict[str, Any]]
) -> tuple[str | None, str]:
    expected = owner_expected_labels(record)
    old_pane = record["values"]["herdr_pane_id"]
    moved = PANE_MOVES.get(old_pane)
    if moved and moved in panes:
        tab = tabs.get(str(panes[moved].get("tab_id")), {})
        if tab.get("label") not in expected:
            return None, f"the rebuilt tab is labelled {tab.get('label')!r}, not {sorted(expected)[0]!r}"
        return moved, "rebuilt by this command"
    tab_ids = [tab_id for tab_id, tab in tabs.items() if tab.get("label") in expected]
    if not tab_ids:
        return None, NO_LIVE_TAB
    if len(tab_ids) > 1:
        return None, f"{len(tab_ids)} live tabs carry its label"
    in_tab = [pane for pane in panes.values() if str(pane.get("tab_id")) == tab_ids[0]]
    if len(in_tab) == 1:
        return str(in_tab[0].get("pane_id")), "found by its tab label"
    running = [pane for pane in in_tab if live_agent_running(pane)]
    if len(running) == 1:
        return str(running[0].get("pane_id")), "found by its tab label, the one pane running an agent"
    return None, f"its tab has {len(in_tab)} panes and {len(running)} run an agent, so the pane is ambiguous"


def reconcile_owner_records(session: str, before: dict[str, Any] | None, execute: bool) -> list[dict[str, Any]]:
    """Point the stale owner records of this session at the worker's live pane, or mark them archived.

    `before` is the snapshot taken before the command: a record whose pane was live then and is gone now was archived
    by it. Only the records the command touched are looked at then: a pane it closed or rebuilt, never a record that
    was already stale before it ran, and a command that changed no pane (one refused for a wrong `--confirm`)
    touches none. Without `before` (a standalone run) every stale record is looked at and nothing is marked, only
    relinked. A record is only ever pointed at a pane that no record in any home owns, and a pane two stale records
    want is left to neither.
    """
    snapshot = session_snapshot(session)
    panes = {str(pane.get("pane_id")): pane for pane in snapshot.get("panes", [])}
    tabs = {str(tab.get("tab_id")): tab for tab in snapshot.get("tabs", [])}
    before_panes = {str(pane.get("pane_id")) for pane in before.get("panes", [])} if before else None
    if before_panes is not None and not PANE_MOVES and before_panes == set(panes):
        return []
    state_dirs = owner_state_dirs()
    results: list[dict[str, Any]] = []
    if not state_dirs:
        results.append({"status": "flagged", "detail": "no firstmate home state directory was found, so no worker record can be updated"})
    records = owner_records(session, state_dirs)
    owners: dict[str, list[dict[str, Any]]] = {}
    for record in records:
        owners.setdefault(record["values"]["herdr_pane_id"], []).append(record)
    plans: list[tuple[dict[str, Any], dict[str, Any], str, str]] = []
    for record in records:
        values = record["values"]
        old_pane = values["herdr_pane_id"]
        marker = record["state_dir"] / f"{record['key']}.herdr-archived"
        result = {"task": record["task"], "path": str(record["path"])}
        if old_pane in panes:
            if marker.exists() and execute:
                marker.unlink(missing_ok=True)
                results.append({**result, "status": "cleared", "detail": "archived marker removed, the worker's pane is live"})
            continue
        if before_panes is not None and old_pane not in before_panes and old_pane not in PANE_MOVES:
            continue
        target, why = owner_relink_target(record, panes, tabs, owners)
        if target is None and why != NO_LIVE_TAB:
            results.append({**result, "status": "flagged", "detail": f"its pane is gone and the worker could not be found again: {why}"})
            continue
        elif target is None:
            if before_panes is not None and old_pane in before_panes:
                result.update({"status": "archived", "detail": "its pane was closed by this command"})
                if execute:
                    try:
                        marker.write_text("\n".join([
                            "version=1", f"task_id={record['task']}", f"session={session}",
                            f"workspace_id={values['herdr_workspace_id']}", f"tab_id={values['herdr_tab_id']}", f"pane_id={old_pane}",
                            f"tab_label=fm-{record['task']}", f"archived_at={now()}", "by=herdr-organizer", ""]))
                    except OSError as error:
                        result.update({"status": "flagged", "detail": f"its pane was closed but the archived marker could not be written: {error}"})
                results.append(result)
            elif before_panes is None:
                results.append({**result, "status": "gone", "detail": why})
            continue
        plans.append((record, result, target, why))
    wanted: dict[str, list[dict[str, Any]]] = {}
    for record, _result, target, _why in plans:
        wanted.setdefault(target, []).append(record)
    for record, result, target, why in plans:
        values = record["values"]
        old_pane = values["herdr_pane_id"]
        marker = record["state_dir"] / f"{record['key']}.herdr-archived"
        if len(wanted[target]) > 1:
            others = ", ".join(owner_describe(item) for item in wanted[target] if item is not record)
            results.append({**result, "status": "flagged", "detail": (
                f"its pane is gone and pane {target} is also the only match for the record of {others}, so neither was changed")})
            continue
        pane = panes[target]
        tab = tabs.get(str(pane.get("tab_id")), {})
        updates = {
            "window": f"{session}:{target}",
            "herdr_workspace_id": str(tab.get("workspace_id") or ""),
            "herdr_tab_id": str(pane.get("tab_id") or ""),
            "herdr_pane_id": target,
        }
        if not updates["herdr_workspace_id"] or not updates["herdr_tab_id"]:
            results.append({**result, "status": "flagged", "detail": f"pane {target} has no readable tab or workspace"})
            continue
        result.update({"status": "relinked" if execute else "would_relink", "old": old_pane, "new": target, "detail": why, "updates": updates})
        if execute:
            try:
                backup = replace_file_atomically(record["path"], record["text"], rewrite_key_values(record["text"], updates))
                result["backup"] = str(backup)
                presentation = record["state_dir"] / f"{record['key']}.herdr-presentation"
                if presentation.exists():
                    text = presentation.read_text()
                    if parse_key_values(text).get("pane_id") == old_pane:
                        replace_file_atomically(presentation, text, rewrite_key_values(text, {
                            "workspace_id": updates["herdr_workspace_id"], "tab_id": updates["herdr_tab_id"], "pane_id": target}))
                marker.unlink(missing_ok=True)
            except (OSError, OrganizerError) as error:
                result.update({"status": "flagged", "detail": f"could not update {record['path'].name}: {error}"})
        results.append(result)
    if before_panes is not None:
        owned = {record["values"]["herdr_pane_id"] for record in records}
        before_tabs = {str(tab.get("tab_id")): str(tab.get("label") or "") for tab in (before or {}).get("tabs", [])}
        for pane in (before or {}).get("panes", []):
            pane_id = str(pane.get("pane_id"))
            label = before_tabs.get(str(pane.get("tab_id")), "")
            changed = pane_id not in panes or pane_id in PANE_MOVES
            if changed and pane_id not in owned and label.startswith(("fm-", "secondmate-")):
                results.append({"status": "flagged", "task": label, "detail": (
                    f"tab {label!r} (pane {pane_id}) was closed or rebuilt, but no worker record in {len(state_dirs)} known home(s) "
                    "points at that pane, so nothing was updated. If a home owns it, run relink-owner-records")})
    return results


def print_owner_results(results: list[dict[str, Any]], verbose: bool = True) -> None:
    gone = [result for result in results if result["status"] == "gone"]
    if gone and not verbose:
        print(f"{len(gone)} worker record(s) point at a pane that no longer exists and no live tab carries their label (archived or ended). --verbose lists them.")
        results = [result for result in results if result["status"] != "gone"]
    for result in results:
        task = result.get("task", "")
        status = result["status"]
        if status in {"relinked", "would_relink"}:
            prefix = "Worker record updated" if status == "relinked" else "Would update worker record"
            print(f"{prefix}: {task}: pane {result['old']} -> {result['new']} ({result['detail']}). {result['path']}")
            if result.get("backup"):
                print(f"  backup: {result['backup']}")
        elif status == "archived":
            print(f"Worker record marked archived: {task}: {result['detail']}.")
        elif status == "cleared":
            print(f"Worker record: {task}: {result['detail']}.")
        elif status == "gone":
            print(f"Worker record not updated: {task}: its pane is gone and {result['detail']}.")
        else:
            print(f"WARNING worker record not updated{': ' + task if task else ''}: {result['detail']}", file=sys.stderr)


@contextmanager
def owner_record_tracking(args: argparse.Namespace):
    """Around a command that closes or rebuilds tabs: keep the owning homes' worker records true to the new panes."""
    if getattr(args, "command", "") not in OWNER_RECORD_COMMANDS or not getattr(args, "execute", False):
        yield
        return
    PANE_MOVES.clear()
    session = args.session
    try:
        before = session_snapshot(session)
    except OrganizerError as error:
        print(f"WARNING worker records of the owning homes are not checked: {error}", file=sys.stderr)
        before = None
    try:
        yield
    finally:
        if before is not None:
            try:
                print_owner_results(reconcile_owner_records(session, before, True))
            except (OrganizerError, OSError) as error:
                print(f"WARNING worker records of the owning homes may be stale: {error}. Run relink-owner-records.", file=sys.stderr)


def relink_owner_records_command(args: argparse.Namespace) -> None:
    """Preview or repair worker records whose pane no longer exists, by the tab label the worker still carries."""
    PANE_MOVES.clear()
    results = reconcile_owner_records(args.session, None, bool(args.execute))
    if not results:
        print("Every worker record of this session points at a live pane.")
    print_owner_results(results, args.verbose)
    if not args.execute and any(item["status"] == "would_relink" for item in results):
        print(f"Preview only. Re-run with --execute --confirm {args.session!r} to rewrite them.")


# ---- One archive group per Herdr session ----
#
# A session has one group for its whole life. Archive all and add-tabs-to-batch add to it. A member leaves the group
# when its archive is restored (or deleted), so the group holds only workspaces that are still archived. A workspace
# that is archived again after a restore becomes a new member, and a member whose workspace is archived again while
# its layout copy is still open is replaced, so one workspace never has two entries. Groups made before this rule
# (one per Archive all run) are merged into the session's oldest group the first time a locked command runs.

# A moved archive (transfer mark) is on another machine now, so it leaves the group like a restored one.
GROUP_LEAVING_STATUSES = RESTORED_STATUSES | {"deleted", "transferred"}


def group_session_key(manifest: dict[str, Any]) -> str:
    return str(manifest.get("herdr_session") or "")


def group_batch_ids(manifest: dict[str, Any]) -> set[str]:
    """The batch ids an archive may carry and still belong to this group (its own and the ones merged into it)."""
    return {str(manifest.get("batch_id")), *(str(item) for item in manifest.get("merged_from", []) or [])}


def prune_group_members(manifest: dict[str, Any]) -> list[str]:
    """Drop members that were restored or whose archive is gone. Returns the archive ids dropped."""
    kept: list[dict[str, Any]] = []
    dropped: list[str] = []
    for member in manifest.get("members", []):
        if isinstance(member, dict) and batch_member_view(member)["status"] not in GROUP_LEAVING_STATUSES:
            kept.append(member)
        else:
            dropped.append(str(member.get("archive_id")) if isinstance(member, dict) else "")
    if dropped:
        manifest["members"] = kept
    return dropped


def read_group_manifests() -> list[tuple[Path, dict[str, Any]]]:
    if not BATCH_DIR.exists():
        return []
    found: list[tuple[Path, dict[str, Any]]] = []
    for path in BATCH_DIR.glob("*.json"):
        try:
            manifest = read_json(path, {})
        except OrganizerError:
            continue
        if isinstance(manifest, dict) and isinstance(manifest.get("batch_id"), str) and BATCH_ID_PATTERN.match(manifest["batch_id"]):
            found.append((path, manifest))
    return sorted(found, key=lambda item: (str(item[1].get("created_at", "")), str(item[1]["batch_id"])))


def merge_group_manifests(manifests: list[dict[str, Any]]) -> dict[str, Any]:
    """One group out of several manifests of the same session: the oldest one, holding every member once."""
    ordered = sorted(manifests, key=lambda item: (str(item.get("created_at", "")), str(item.get("batch_id"))))
    merged = copy.deepcopy(ordered[0])
    if len(ordered) == 1:
        return merged
    seen = {str(member.get("archive_id")) for member in merged.get("members", []) if isinstance(member, dict)}
    for other in ordered[1:]:
        for member in other.get("members", []):
            if isinstance(member, dict) and str(member.get("archive_id")) not in seen:
                seen.add(str(member.get("archive_id")))
                merged.setdefault("members", []).append(copy.deepcopy(member))
    newest = ordered[-1]
    merged["skipped"] = copy.deepcopy(newest.get("skipped", []))
    for key in ("status", "completed_at", "updated_at", "servers"):
        if key in newest:
            merged[key] = newest[key]
    merged["merged_from"] = sorted({*(merged.get("merged_from") or []), *(str(item["batch_id"]) for item in ordered[1:])})
    return merged


def load_groups() -> list[tuple[Path, dict[str, Any]]]:
    """Every session's group as it would look after the merge and the prune, without writing anything."""
    by_session: dict[str, list[dict[str, Any]]] = {}
    for _, manifest in read_group_manifests():
        by_session.setdefault(group_session_key(manifest), []).append(manifest)
    groups: list[tuple[Path, dict[str, Any]]] = []
    for manifests in by_session.values():
        merged = merge_group_manifests(manifests)
        prune_group_members(merged)
        groups.append((BATCH_DIR / f"{merged['batch_id']}.json", merged))
    return sorted(groups, key=lambda item: str(item[1].get("created_at", "")), reverse=True)


def group_for_session(session: str | None) -> tuple[Path, dict[str, Any]] | None:
    return next((item for item in load_groups() if group_session_key(item[1]) == str(session or "")), None)


def settle_groups() -> None:
    """Write the merge and the prune to disk. Callers hold the run lock.

    The canonical manifest is written first, then the archives it took over are re-pointed, and the manifests it replaced
    are removed last, so an interruption leaves a state that the next call finishes.
    """
    by_session: dict[str, list[tuple[Path, dict[str, Any]]]] = {}
    for path, manifest in read_group_manifests():
        by_session.setdefault(group_session_key(manifest), []).append((path, manifest))
    for items in by_session.values():
        merged = merge_group_manifests([manifest for _, manifest in items])
        prune_group_members(merged)
        canonical_path = BATCH_DIR / f"{merged['batch_id']}.json"
        replaced = [path for path, manifest in items if manifest["batch_id"] != merged["batch_id"]]
        if not replaced and merged == dict(items[0][1]):
            continue
        merged.pop("merged_from", None)
        merged["updated_at"] = now()
        write_json(canonical_path, merged)
        for member in merged.get("members", []):
            archive_id = str(member.get("archive_id") or "")
            if not archive_id or Path(archive_id).name != archive_id:
                continue
            archive_path = ARCHIVE_DIR / f"{archive_id}.json"
            try:
                archive = read_json(archive_path, None)
            except OrganizerError:
                continue
            if isinstance(archive, dict) and archive.get("batch_id") != merged["batch_id"]:
                archive["batch_id"] = merged["batch_id"]
                write_json(archive_path, archive)
        for path in replaced:
            path.unlink(missing_ok=True)


def prune_group_files() -> None:
    """After a restore or a delete, take the members that left out of their group. Callers hold the run lock."""
    for path, manifest in read_group_manifests():
        if prune_group_members(manifest):
            manifest["updated_at"] = now()
            write_json(path, manifest)


def batch_by_id(batch_id: str) -> tuple[Path, dict[str, Any]]:
    if not isinstance(batch_id, str) or not BATCH_ID_PATTERN.match(batch_id):
        raise OrganizerError("Batch ID must look like batch-YYYYMMDD-HHMMSS.")
    groups = load_groups()
    found = next((item for item in groups if item[1].get("batch_id") == batch_id), None)
    if found:
        return found
    merged_into = next((item[1]["batch_id"] for item in groups if batch_id in (item[1].get("merged_from") or [])), None)
    if merged_into:
        raise OrganizerError(
            f"Batch {batch_id!r} is now part of the one archive group for its session: {merged_into!r}. Use that ID."
        )
    raise OrganizerError(f"Batch {batch_id!r} was not found.")


def resolve_group_argument(args: argparse.Namespace) -> str:
    """The group a command names, or the one group of the session when it names none."""
    if getattr(args, "batch", None):
        return args.batch
    session = args.session or os.environ.get("HERDR_SESSION")
    if not session:
        raise OrganizerError("Pass --batch, or --session to use that session's archive group.")
    found = group_for_session(session)
    if found is None:
        raise OrganizerError(
            f"Session {session!r} has no archive group yet. Run archive-all first, then add to or restore from it."
        )
    return str(found[1]["batch_id"])


def with_group_lock(action: str, function):
    """Run a group command under the shared run lock after settling the groups. Only the executing form locks."""

    def locked(args: argparse.Namespace) -> None:
        if getattr(args, "execute", False):
            with batch_run_lock(action):
                settle_groups()
                function(args)
        else:
            function(args)

    return locked


def assess_workspace_for_archive(
    snapshot: dict[str, Any], workspace: dict[str, Any], session: str | None, allow_active: bool = False
) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Return (capture, entry). The capture is None when the workspace must be skipped.

    The same guards as the single `archive` command apply, and neither allow flag
    is ever passed on the caller's behalf. Only a snapshot, which closes nothing, passes `allow_active`: a working
    agent is captured like an idle one because the workspace stays open and nothing stops it.
    """
    workspace_id = str(workspace["workspace_id"])
    entry: dict[str, Any] = {"workspace_id": workspace_id, "label": str(workspace.get("label") or workspace_id)}
    reasons: list[str] = []
    active = active_agents(snapshot, workspace_id)
    if active and not allow_active:
        reasons.append("active_agent")
        entry["active_pane_ids"] = [str(pane.get("pane_id")) for pane in active]
    try:
        capture = capture_workspace(snapshot, workspace_id, session)
    except OrganizerError as error:
        reasons.append("capture_failed")
        entry["error"] = str(error)
        entry["reasons"] = reasons
        return None, entry
    unavailable = unavailable_agent_restores(capture["tabs"])
    if unavailable:
        reasons.append("unverified_agent_session")
        entry["unverified_panes"] = [
            {"pane_id": str(item.get("source_pane_id")), "client": str(item.get("client"))} for item in unavailable
        ]
    if reasons:
        entry["reasons"] = reasons
        return None, entry
    entry["tab_count"] = len(capture["tabs"])
    entry["pane_count"] = sum(len(leaf_panes(tab["layout"].get("root"))) for tab in capture["tabs"])
    entry["resumable_agent_panes"] = sum(
        is_trusted_restore(item) for tab in capture["tabs"] for item in tab.get("agent_restores", [])
    )
    if active and allow_active:
        entry["active_agent_panes"] = len(active)
    return capture, entry


def current_workspace_id(snapshot: dict[str, Any], session: str | None) -> str | None:
    """The workspace this process runs in, when it runs inside the target session."""
    env_session = os.environ.get("HERDR_SESSION")
    if env_session and session and env_session != session:
        return None
    pane_id = os.environ.get("HERDR_PANE_ID")
    if pane_id:
        pane = next((item for item in snapshot.get("panes", []) if item.get("pane_id") == pane_id), None)
        if pane:
            tab = next((item for item in snapshot.get("tabs", []) if item.get("tab_id") == pane.get("tab_id")), None)
            if tab and tab.get("workspace_id"):
                return str(tab["workspace_id"])
    workspace_id = os.environ.get("HERDR_WORKSPACE_ID")
    if workspace_id and any(item.get("workspace_id") == workspace_id for item in snapshot.get("workspaces", [])):
        return workspace_id
    return None


SKIP_REASON_TEXT = {
    "active_agent": "has a working or blocked agent",
    "unverified_agent_session": "has an agent without a verified resumable session",
    "capture_failed": "could not be captured",
    "workspace_gone": "no longer exists",
    "workspace_changed": "changed since the preview",
    "group_member_conflict": "matches more than one entry of the archive group",
}


def describe_skip(entry: dict[str, Any]) -> str:
    reasons = ", ".join(SKIP_REASON_TEXT.get(reason, reason) for reason in entry.get("reasons", []))
    detail = f": {entry['error']}" if entry.get("error") else ""
    return f"{entry['workspace_id']} ({entry['label']}) {reasons}{detail}"


# ---- The two local servers a snapshot restore brings back ----
#
# A restart stops the transcript reader server and the Herdr organizer server as well, and the reader store's ingest service
# (setup/transcript-reader/store/reader_store.py run, which has no startup entry by choice). A snapshot records which of them
# ran (a server's port, and whether the tailnet and HTTPS addresses were served; the store's folder), and the snapshot restore
# starts each one that is not running. A server starts through its own serve script, so the script's guards still apply:
# another app on the port, another copy of the repo, the settings the reader keeps between starts. The store service has no
# script: it is started the way it was started by hand (nohup, niced, from this repo, its output appended to the store's
# logs/daemon.log). Nothing here stops or restarts anything, a port that something else holds is left alone, and nothing is
# installed to start at login.
REPO_ROOT = ROOT.parent.parent
SERVER_STATUS_SECONDS = 30
SERVER_START_SECONDS = 180
SERVER_KEEP_VARIABLES = {"HERDR_BIN_PATH", "HERDR_LAB_HELPER"}
STORE_KEY = "store"
STORE_LABEL = "The reader store's ingest service"
STORE_SCRIPT = ("setup", "transcript-reader", "store", "reader_store.py")
DEFAULT_STORE_DIR = Path.home() / ".config" / "conn-transcript-reader" / "store"
STORE_LOCK_NAME = "ingest.lock"
STORE_DATABASE_NAME = "reader-store.sqlite"
# The service writes its heartbeat every few seconds while it runs; a heartbeat older than this is not a running service.
STORE_HEARTBEAT_FRESH_SECONDS = 120
STORE_START_SECONDS = 60
STORE_FOLDER_LONGEST = 4096


def reader_start_arguments(port: int, tailnet: bool, https: bool) -> list[str]:
    # The reader keeps its own switches (tailnet, HTTPS, its boards) from the last start, so a plain start brings back
    # what it had. The flags only add what the snapshot saw running.
    flags = ["--tailnet-https"] if https else (["--tailnet"] if tailnet else [])
    return ["start", "--port", str(port), *flags]


def organizer_start_arguments(port: int, tailnet: bool, https: bool) -> list[str]:
    return ["--port", str(port), *(["--tailnet"] if tailnet else [])]


SERVERS: dict[str, dict[str, Any]] = {
    "reader": {
        "label": "The transcript reader server",
        "script": ("setup", "transcript-reader", "serve.sh"),
        "port_variable": "CONN_READER_PORT",
        "default_port": 8768,
        "node_port": 18768,
        # `serve.sh status` exits 0 when the port serves this copy, 1 when nothing listens, 2 for another copy of the
        # repo and 3 for another app.
        "other_statuses": {2, 3},
        "https": True,
        "start": reader_start_arguments,
    },
    "organizer": {
        "label": "The Herdr organizer server",
        "script": ("setup", "organizer-serve.sh"),
        "port_variable": "CONN_ORGANIZER_PORT",
        "default_port": 8767,
        "node_port": 18767,
        # `organizer-serve.sh status` exits 0 when the organizer server runs on the port and 1 otherwise, for a free
        # port and for another server on it alike.
        "other_statuses": set(),
        "https": False,
        "start": organizer_start_arguments,
    },
}
SERVER_STATE_ACTION = {
    "running": "already running, left alone",
    "free": "will be started",
    "other": "not started: the port is used by something else",
    "unknown": "not started: its serve script gave no answer",
}
STORE_STATE_ACTION = {
    "running": "already running, left alone",
    "free": "will be started",
    "other": "not started: another process holds the store's ingest lock",
    "unknown": "not started: the store's ingest lock or heartbeat could not be read",
}


def server_environment() -> dict[str, str]:
    """This environment without the Herdr pane variables, for a serve script.

    A server must not belong to the pane that happened to start it. The organizer server already drops these variables
    for every command it runs.
    """
    return {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("HERDR_") or key in SERVER_KEEP_VARIABLES
    }


def machine_is_shared() -> bool:
    """Whether this machine is a node of a shared machine (setup/node/machine.js, the answer the serve scripts use): its servers serve on a socket and
    their port is the one in the browser's address, 18768 and 18767, not the owner's Mac's 8768 and 8767. Without node: shared except on macOS."""
    machine = ROOT.parent / "node" / "machine.js"
    try:
        done = subprocess.run(["node", str(machine), "tier"], capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL, check=False)
        tier = done.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        tier = ""
    if tier not in ("private", "shared"):
        tier = "private" if sys.platform == "darwin" else "shared"
    return tier == "shared"


def server_port(key: str) -> int | None:
    """The port the serve script uses: its variable, else its default (a node's own on a shared machine). None when the variable is not a port."""
    spec = SERVERS[key]
    value = os.environ.get(spec["port_variable"], "")
    if not value:
        return int(spec["node_port"] if machine_is_shared() else spec["default_port"])
    return int(value) if re.fullmatch(r"[0-9]{2,5}", value) and 1 <= int(value) <= 65535 else None


def run_server_script(key: str, arguments: list[str], seconds: int) -> tuple[int, str]:
    """Run the server's serve script and return its exit status and its output. It never raises."""
    script = REPO_ROOT.joinpath(*SERVERS[key]["script"])
    if not script.is_file():
        return 127, f"{script} does not exist"
    try:
        completed = subprocess.run(
            ["bash", str(script), *arguments],
            capture_output=True,
            text=True,
            timeout=seconds,
            stdin=subprocess.DEVNULL,
            env=server_environment(),
            start_new_session=True,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return 124, f"{script.name} did not finish within {seconds} seconds"
    except OSError as error:
        return 126, f"{script.name} could not run: {error}"
    return completed.returncode, (completed.stdout + completed.stderr).strip()


def port_in_use(port: int) -> bool:
    """Whether something listens on the port. A listener that does not answer in a second still counts: it is there."""
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except socket.timeout:
        return True
    except OSError:
        return False


def server_state(key: str, port: int) -> dict[str, Any]:
    """What the serve script says about the port now: running, free, other or unknown, and what it serves when running."""
    code, output = run_server_script(key, ["status", "--port", str(port)], SERVER_STATUS_SECONDS)
    lines = output.splitlines()
    if code == 0:
        return {
            "state": "running",
            "tailnet": any(line.startswith("Tailnet address served") for line in lines),
            "https": any(line.startswith("HTTPS address served") for line in lines),
        }
    detail = lines[0] if lines else ""
    if code in SERVERS[key]["other_statuses"]:
        return {"state": "other", "detail": detail}
    if code == 1:
        if port_in_use(port):
            return {"state": "other", "detail": detail or f"Port {port} is in use."}
        return {"state": "free"}
    return {"state": "unknown", "detail": detail or f"its serve script exited with status {code}"}


def store_folder() -> Path:
    """The store's folder as the store itself finds it: CONN_READER_STORE_DIR, else the default under ~/.config."""
    named = os.environ.get("CONN_READER_STORE_DIR")
    return Path(named).expanduser() if named else DEFAULT_STORE_DIR


def store_heartbeat(folder: Path) -> tuple[str, float, int | None] | None:
    """The ingest heartbeat row (status, time, pid), read through a read-only connection. None when there is no row yet."""
    connection = sqlite3.connect(f"file:{folder / STORE_DATABASE_NAME}?mode=ro", uri=True, timeout=5)
    try:
        row = connection.execute("SELECT status, at, pid FROM ingest_heartbeat WHERE id = 1").fetchone()
    finally:
        connection.close()
    return (str(row[0]), float(row[1]), row[2] if isinstance(row[2], int) else None) if row else None


def store_state(folder: Path) -> dict[str, Any]:
    """Whether the store's ingest service runs: running, free, other or unknown. Nothing in the folder is written.

    The service holds an exclusive lock on <folder>/ingest.lock for its whole life (the store's own single-writer rule), and the
    kernel lets go of it when the process dies, so a lock that nobody holds means no ingest. A lock that is held is the running
    service when its heartbeat (the store's own "as of" row) is fresh and not `stopped`; a held lock with another heartbeat is some
    other writer of the store (a scan, a forget), or a service that has not yet written its first heartbeat. No process name is read.
    """
    lock = folder / STORE_LOCK_NAME
    try:
        descriptor = os.open(lock, os.O_RDONLY)
    except FileNotFoundError:
        return {"state": "free"}
    except OSError as error:
        return {"state": "unknown", "detail": f"the store's ingest lock could not be opened ({error.strerror or error})"}
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except OSError as error:
            if error.errno not in (errno.EWOULDBLOCK, errno.EAGAIN):
                return {"state": "unknown", "detail": f"the store's ingest lock could not be tested ({error.strerror or error})"}
        else:
            return {"state": "free"}  # nobody held it; closing the descriptor lets go again
        try:
            holder = int(os.read(descriptor, 32).split()[0])
        except (OSError, ValueError, IndexError):
            holder = None
    finally:
        os.close(descriptor)
    try:
        heartbeat = store_heartbeat(folder)
    except sqlite3.Error as error:
        return {"state": "unknown", "detail": f"the store's heartbeat could not be read ({error})"}
    if heartbeat and heartbeat[0] != "stopped" and time.time() - heartbeat[1] <= STORE_HEARTBEAT_FRESH_SECONDS:
        return {"state": "running", "pid": heartbeat[2] or holder}
    who = f" (pid {holder})" if holder else ""
    return {"state": "other", "detail": f"another writer of the store{who} holds its ingest lock, and it is not a running ingest service"}


def store_entry(folder: Any) -> dict[str, Any] | None:
    """The record of the store service: its folder, as an absolute path without control characters. None when it is not that."""
    if not isinstance(folder, str) or not folder.startswith("/") or len(folder) > STORE_FOLDER_LONGEST or re.search(r"[\x00-\x1f\x7f]", folder):
        return None
    return {"folder": folder}


def snapshot_servers() -> tuple[dict[str, Any], list[str]]:
    """The servers running now as a snapshot records them, and one line for each that is left out and why."""
    record: dict[str, Any] = {"saved_at": now(), "repo": str(REPO_ROOT)}
    notes: list[str] = []
    for key, spec in SERVERS.items():
        port = server_port(key)
        if port is None:
            notes.append(f"{spec['label']} is not recorded: {spec['port_variable']} is not a port number.")
            continue
        state = server_state(key, port)
        if state["state"] == "running":
            entry: dict[str, Any] = {"port": port, "tailnet": state["tailnet"]}
            if spec["https"]:
                entry["https"] = state["https"]
            record[key] = entry
        elif state["state"] != "free":
            notes.append(f"{spec['label']} is not recorded: {state.get('detail') or 'port ' + str(port) + ' is in use'}")
    folder = store_folder()
    state = store_state(folder)
    if state["state"] == "running":
        record[STORE_KEY] = {"folder": str(folder)}
    elif state["state"] != "free":
        notes.append(f"{STORE_LABEL} is not recorded: {state.get('detail')}")
    return record, notes


def recorded_servers(manifest: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """The servers a snapshot recorded, from the group record. Anything malformed is ignored."""
    record = manifest.get("servers")
    found: dict[str, dict[str, Any]] = {}
    if not isinstance(record, dict):
        return found
    for key, spec in SERVERS.items():
        entry = record.get(key)
        if not isinstance(entry, dict):
            continue
        port = entry.get("port")
        if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
            continue
        found[key] = {"port": port, "tailnet": entry.get("tailnet") is True, "https": bool(spec["https"]) and entry.get("https") is True}
    store = record.get(STORE_KEY)
    if isinstance(store, dict) and (entry := store_entry(store.get("folder"))):
        found[STORE_KEY] = entry
    return found


def describe_servers(found: dict[str, dict[str, Any]]) -> str:
    parts = []
    for key, entry in found.items():
        if key == STORE_KEY:
            parts.append("store service")
            continue
        extras = [name for name, on in (("tailnet", entry["tailnet"]), ("HTTPS", entry["https"])) if on]
        parts.append(f"{key} on port {entry['port']}" + (f" ({', '.join(extras)})" if extras else ""))
    return ", ".join(parts)


def servers_restore_preview(manifest: dict[str, Any]) -> list[dict[str, Any]]:
    """What the snapshot restore would do with each recorded server. Read only."""
    preview = []
    for key, entry in recorded_servers(manifest).items():
        if key == STORE_KEY:
            state = store_state(Path(entry["folder"]))
            preview.append({"server": key, "folder": entry["folder"], "now": state["state"], "action": STORE_STATE_ACTION[state["state"]]})
            continue
        state = server_state(key, entry["port"])
        preview.append({"server": key, "port": entry["port"], "now": state["state"], "action": SERVER_STATE_ACTION[state["state"]]})
    return preview


def restore_snapshot_servers(manifest: dict[str, Any]) -> list[str]:
    """Start each server the snapshot saw running that is not running now, and return one line for each left down."""
    found = recorded_servers(manifest)
    if not found:
        if isinstance(manifest.get("servers"), dict):
            print("The snapshot saw no reader server, organizer server or store service running, so none is started.")
        else:
            print("This snapshot did not record the servers (it was saved before snapshots did), so none is started. A new snapshot records them.")
        return []
    saved_repo = (manifest.get("servers") or {}).get("repo")
    if isinstance(saved_repo, str) and saved_repo != str(REPO_ROOT):
        print(f"The snapshot saw the servers run from {saved_repo}; this command starts them from {REPO_ROOT}.")
    problems: list[str] = []
    for key, entry in found.items():
        if key == STORE_KEY:
            problems.extend(restore_store_service(Path(entry["folder"])))
            continue
        spec = SERVERS[key]
        label, port = spec["label"], entry["port"]
        state = server_state(key, port)
        if state["state"] == "running":
            print(f"{label} already runs on port {port}; left alone.")
            continue
        if state["state"] != "free":
            reason = state.get("detail") or f"port {port} is in use"
            problems.append(f"{label} was not started: {reason}")
            print(f"{label} was not started, and port {port} was left alone: {reason}")
            continue
        print(f"Starting {label[0].lower() + label[1:]} on port {port} ...")
        code, output = run_server_script(key, spec["start"](port, entry["tailnet"], entry["https"]), SERVER_START_SECONDS)
        for line in output.splitlines():
            print(f"  {line}")
        if server_state(key, port)["state"] == "running":
            print(f"{label} runs on port {port} again.")
        else:
            problems.append(f"{label} did not start on port {port} (exit status {code})")
            print(f"{label} did not start on port {port}. Start it by hand: bash {REPO_ROOT.joinpath(*spec['script'])}")
    return problems


def store_log_tail(log: Path, lines: int = 3) -> str:
    try:
        text = log.read_bytes()[-4000:].decode("utf-8", "replace")
    except OSError:
        return ""
    return " / ".join(line.strip() for line in text.splitlines()[-lines:] if line.strip())


def restore_store_service(folder: Path) -> list[str]:
    """Start the store's ingest service when it is not running, the way it was started by hand. Returns what could not be done.

    A running service is never touched (the lock and heartbeat decide). Nothing in the store changes but logs/daemon.log, which
    the command appends to as the hand-started one did. The process is niced, runs from this repo with the store folder named in
    its environment, and lives in a session of its own, so it outlives this command. No startup entry is made.
    """
    label = STORE_LABEL
    state = store_state(folder)
    if state["state"] == "running":
        print(f"{label} already runs (pid {state.get('pid') or '?'}); left alone.")
        return []
    if state["state"] != "free":
        reason = state.get("detail") or "its state could not be read"
        print(f"{label} was not started, and the store folder was left alone: {reason}")
        return [f"{label} was not started: {reason}"]
    script = REPO_ROOT.joinpath(*STORE_SCRIPT)
    if not script.is_file():
        print(f"{label} was not started: {script} does not exist.")
        return [f"{label} was not started: {script} does not exist"]
    if not folder.is_dir():
        print(f"{label} was not started: the store folder {folder} does not exist, and this command never creates a store.")
        return [f"{label} was not started: the store folder {folder} does not exist"]
    log = folder / "logs" / "daemon.log"
    command = [sys.executable or "python3", str(script), "run"]
    nice = shutil.which("nice")
    if nice:
        command = [nice, "-n", "10", *command]
    print(f"Starting {label[0].lower() + label[1:]} (store folder {folder}) ...")
    try:
        log.parent.mkdir(mode=0o700, exist_ok=True)
        descriptor = os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        try:
            process = subprocess.Popen(
                command,
                cwd=REPO_ROOT,
                stdin=subprocess.DEVNULL,
                stdout=descriptor,
                stderr=subprocess.STDOUT,
                env={**server_environment(), "CONN_READER_STORE_DIR": str(folder)},
                start_new_session=True,
            )
        finally:
            os.close(descriptor)
    except OSError as error:
        print(f"{label} could not be started: {error}")
        return [f"{label} could not be started: {error}"]
    # A thread reaps the process if it ends while this command still runs; if this command ends first, the service goes on without it.
    threading.Thread(target=process.wait, daemon=True).start()
    deadline = time.time() + STORE_START_SECONDS
    while time.time() < deadline and process.poll() is None:
        time.sleep(0.25)
        if store_state(folder)["state"] == "running":
            print(f"{label} runs again (pid {process.pid}). Its output goes to {log}.")
            return []
    if process.poll() is None:
        print(f"{label} started (pid {process.pid}) but has not written its first heartbeat yet, so it is not shown as running; check {log}.")
        return []
    detail = store_log_tail(log)
    print(f"{label} stopped at once (exit status {process.returncode}){': ' + detail if detail else ''}. Log: {log}")
    return [f"{label} did not start (exit status {process.returncode}){': ' + detail if detail else ''}"]


def snapshot_restore_command(session: str, batch_id: str) -> str:
    """The command that restores a snapshot from any folder: python3 and this script's absolute path, nothing sourced."""
    script = Path(__file__).resolve()
    return " ".join(
        [
            "python3",
            shlex.quote(str(script)),
            "--session",
            shlex.quote(session),
            "restore-batch",
            "--batch",
            shlex.quote(batch_id),
            "--snapshot-only",
            "--resume-agents",
            "--execute",
            "--confirm",
            shlex.quote(batch_id),
        ]
    )


def archive_all_command(args: argparse.Namespace) -> None:
    session = args.session or os.environ.get("HERDR_SESSION")
    if not session:
        raise OrganizerError("archive-all needs a named Herdr session. Pass --session <name>.")
    snapshot_mode = bool(getattr(args, "snapshot", False))
    snapshot = session_snapshot(args.session)
    planned: list[dict[str, Any]] = []
    skipped: list[dict[str, Any]] = []
    for workspace in snapshot.get("workspaces", []):
        capture, entry = assess_workspace_for_archive(snapshot, workspace, args.session, allow_active=snapshot_mode)
        (planned if capture is not None else skipped).append(entry)
    inside_id = current_workspace_id(snapshot, session)
    # A snapshot closes nothing, so running inside a workspace on its list is harmless.
    inside = None if snapshot_mode else next((entry for entry in planned if entry["workspace_id"] == inside_id), None)
    preview = {
        "session": session,
        "workspace_total": len(snapshot.get("workspaces", [])),
        "to_archive": planned,
        "skipped": skipped,
        "running_inside": {"workspace_id": inside["workspace_id"], "label": inside["label"]} if inside else None,
        "snapshot": snapshot_mode,
    }
    if not args.execute:
        if snapshot_mode:
            # What this snapshot would record about the servers, so the preview shows what a restore will start again.
            servers, server_notes = snapshot_servers()
            preview["servers"] = {key: servers[key] for key in (*SERVERS, STORE_KEY) if key in servers}
            preview["servers_not_recorded"] = server_notes
        print(json.dumps(preview, indent=2))
        verb = "snapshot (nothing is closed)" if snapshot_mode else "archive"
        print(
            f"Preview only. Re-run with --execute --confirm {session!r} to {verb} {len(planned)} workspace(s) "
            f"and skip {len(skipped)}."
        )
        return

    require_execute_confirmation(args.execute, args.confirm, session, "Archive all")
    if inside:
        raise OrganizerError(
            f"This command is running inside workspace {inside['workspace_id']} ({inside['label']}), which is on the "
            "list to archive. Nothing was closed. Run it from a terminal outside Herdr."
        )
    if not planned:
        print("Nothing to archive: no workspace passed the safety checks.")
        for entry in skipped:
            print(f"Skipped {describe_skip(entry)}")
        return

    with batch_run_lock("archive-all"):
        settle_groups()
        run_archive_batch(args, session, planned, skipped, snapshot=snapshot_mode)


def settle_interrupted_archive(
    current: tuple[Path, dict[str, Any]], workspace: dict[str, str] | None, session: str | None
) -> None:
    """Label the archive whose close was interrupted from what Herdr says now, not from a guess.

    An interrupt can land after the workspace closed but before the status was written. If the live list no longer has
    the workspace id, the archive is complete. If it still has it (whatever its label now is), or the list cannot be
    read, the archive says the close was not confirmed.
    """
    archive_path, archive = current
    gone = False
    try:
        live = session_snapshot(session).get("workspaces", [])
        # The id alone decides. A workspace renamed during the interrupted close is still open, so a label comparison
        # would wrongly call it gone and a later group restore would duplicate it.
        gone = bool(workspace) and not any(item.get("workspace_id") == workspace["workspace_id"] for item in live)
    except BaseException:  # the live list is unreadable, so nothing is assumed
        gone = False
    if gone:
        archive["status"] = "archived"
        archive["archived_at"] = now()
        archive["note"] = "The run was interrupted after the workspace closed. Confirmed against the live workspace list."
    else:
        archive["status"] = "close_failed"
        archive["error"] = "Interrupted before the close was confirmed. Check whether the workspace is still open."
    write_json(archive_path, archive)


def retire_duplicate_tabs(batch_path: Path, manifest: dict[str, Any], batch_id: str) -> None:
    """Keep a group from holding one tab twice after a run. A failure here never fails the run that archived the work."""
    try:
        for item in retire_superseded_tabs(batch_path, manifest, batch_id):
            print(f"Removed the older copy of tab {item['tab_id']} ({item['label']}) from {item['archive_id']}; {item['by']} holds it.")
    except (OrganizerError, OSError) as error:
        print(f"Warning: could not remove duplicate tabs from the group ({error}). Run dedupe-group to retry.")


def run_archive_batch(
    args: argparse.Namespace,
    session: str,
    planned: list[dict[str, Any]],
    skipped: list[dict[str, Any]],
    snapshot: bool = False,
) -> None:
    """Add every planned workspace to the session's one archive group, creating the group the first time.

    A snapshot adds the same kind of member but closes nothing, so the workspaces and their agents keep running.
    """
    existing = group_for_session(session)
    if existing:
        batch_path, manifest = existing
        batch_id = str(manifest["batch_id"])
    else:
        batch_id = batch_id_for()
        batch_path = BATCH_DIR / f"{batch_id}.json"
        manifest = {"version": 1, "batch_id": batch_id, "created_at": now(), "herdr_session": session, "members": []}
    manifest.update({"status": "in_progress", "updated_at": now(), "skipped": list(skipped)})
    manifest.pop("completed_at", None)
    server_notes: list[str] = []
    if snapshot:
        # The servers that run now are the ones the snapshot restore starts again. Each snapshot replaces the record.
        manifest["servers"], server_notes = snapshot_servers()
    write_json(batch_path, manifest)
    added = 0
    failures: list[str] = []
    current: tuple[Path, dict[str, Any]] | None = None
    current_workspace: dict[str, str] | None = None
    finished = False
    try:
        for item in planned:
            workspace_id = item["workspace_id"]
            # Re-check each workspace against a fresh snapshot right before it is closed.
            fresh = session_snapshot(args.session)
            workspace = next((w for w in fresh.get("workspaces", []) if w.get("workspace_id") == workspace_id), None)
            if workspace is None:
                capture, entry = None, {"workspace_id": workspace_id, "label": item["label"], "reasons": ["workspace_gone"]}
            elif str(workspace.get("label") or workspace_id) != item["label"]:
                capture, entry = None, {"workspace_id": workspace_id, "label": item["label"], "reasons": ["workspace_changed"]}
            else:
                capture, entry = assess_workspace_for_archive(fresh, workspace, args.session, allow_active=snapshot)
            # A workspace whose layout copy is still an archived member of the group replaces that member, so the group
            # never holds the same workspace twice. Only a workspace a restore built counts, never a matching id alone.
            # The same goes for an earlier snapshot of this very workspace (same id, and the same label or a shared agent session).
            earlier_members: list[dict[str, Any]] = []
            if capture is not None:
                try:
                    layout_member = find_batch_member(manifest, batch_id, workspace_id, match_origin=False)
                    snapshot_members = find_snapshot_members(
                        manifest,
                        batch_id,
                        workspace_id,
                        item["label"],
                        set().union(*(tab_session_ids(tab) for tab in capture.get("tabs", []))),
                    )
                    candidates = ([layout_member] if layout_member else []) + snapshot_members
                    earlier_members = list({m["archive_id"]: m for m in candidates}.values())
                except OrganizerError as error:
                    capture, entry = None, {
                        "workspace_id": workspace_id,
                        "label": item["label"],
                        "reasons": ["group_member_conflict"],
                        "error": str(error),
                    }
            if capture is None:
                manifest["skipped"].append(entry)
                write_json(batch_path, manifest)
                print(f"Skipped {describe_skip(entry)}")
                continue
            archive_id = archive_id_for(item["label"])
            archive_path, archive = prepare_archive(archive_id, capture, args.session, batch_id, snapshot=snapshot)
            # A snapshot is already complete, so an interrupt has nothing to settle.
            current = None if snapshot else (archive_path, archive)
            current_workspace = {"workspace_id": workspace_id, "label": item["label"]}
            manifest["members"].append(
                {"archive_id": archive_id, "workspace_id": workspace_id, "workspace_label": item["label"]}
            )
            for earlier in earlier_members:
                manifest["members"] = [m for m in manifest["members"] if m.get("archive_id") != earlier["archive_id"]]
                earlier["archive"]["left_group"] = {"reason": "replaced", "by": archive_id, "at": now()}
                write_json(earlier["path"], earlier["archive"])
            write_json(batch_path, manifest)
            if snapshot:
                added += 1
                print(f"Saved a snapshot of {workspace_id} ({item['label']}) as {archive_id}. It stays open.")
            else:
                try:
                    close_archived_workspace(archive_path, archive, workspace_id, args.session)
                except OrganizerError as error:
                    failures.append(f"{workspace_id} ({item['label']}): {error}")
                    print(f"Could not close {workspace_id}; archive {archive_id} is marked close_failed.")
                    current = None
                    continue
                current = None
                added += 1
                print(f"Archived {workspace_id} ({item['label']}) as {archive_id}.")
            for earlier in earlier_members:
                print(f"It replaces {earlier['archive_id']} in the archive group; that archive stays as a single archive.")
        retire_duplicate_tabs(batch_path, manifest, batch_id)
        if snapshot:
            try:
                report_retired_snapshots(retire_finished_snapshots(manifest))
            except OSError as error:
                print(f"Note: finished snapshot records were not removed ({error}).")
        finished = True
    finally:
        # Any other error or Ctrl-C must not leave the record stuck. The workspace being closed at that moment may
        # or may not be gone, so its archive says so and nothing is assumed.
        if current is not None and current[1].get("status") == "prepared":
            settle_interrupted_archive(current, current_workspace, args.session)
        manifest["status"] = ("completed_with_failures" if failures else "completed") if finished else "interrupted"
        manifest["completed_at"] = now()
        manifest["updated_at"] = now()
        write_json(batch_path, manifest)
    print(
        f"Archive group {batch_id}: added {added}, skipped {len(manifest['skipped'])}. "
        f"It now holds {len(manifest['members'])} archived workspace(s)."
    )
    if snapshot:
        saved = recorded_servers(manifest)
        print(
            f"Servers the restore starts again if they are not running then: {describe_servers(saved)}."
            if saved
            else "No reader server, organizer server or store service runs now, so the restore starts none."
        )
        for note in server_notes:
            print(note)
        print(
            "Nothing was closed. After the restart, restore the snapshot with this command, from any folder "
            "(leave off --execute and --confirm to preview it first):"
        )
        print(f"  {snapshot_restore_command(session, batch_id)}")
        print("A workspace Herdr already brought back is adopted, not rebuilt.")
    else:
        print("The original processes were stopped. Restore the group with restore-batch, or each archive on its own.")
    if failures:
        raise OrganizerError("Some workspaces could not be closed: " + "; ".join(failures))


def batch_member_view(member: dict[str, Any]) -> dict[str, Any]:
    archive_id = str(member.get("archive_id") or "")
    view = {
        "archive_id": archive_id,
        "workspace_id": member.get("workspace_id"),
        "workspace_label": member.get("workspace_label"),
        "status": "deleted",
        "restored_workspace_id": None,
        "layout_workspace_id": None,
        "snapshot": False,
        "tabs": [],
    }
    if not archive_id or Path(archive_id).name != archive_id:
        return view
    path = ARCHIVE_DIR / f"{archive_id}.json"
    try:
        archive = read_json(path, None)
    except OrganizerError:
        archive = None
    if isinstance(archive, dict):
        view["status"] = str(archive.get("status") or "unknown")
        view["snapshot"] = bool(archive.get("snapshot"))
        restore = archive.get("restore")
        if isinstance(restore, dict):
            view["restored_workspace_id"] = restore.get("workspace_id")
        layout = archive.get("layout_restore")
        if isinstance(layout, dict) and isinstance(layout.get("workspace_id"), str):
            view["layout_workspace_id"] = layout["workspace_id"]
        # What the archived workspace holds, so the group can show its tabs by name.
        capture = archive.get("capture")
        for tab in (capture.get("tabs") if isinstance(capture, dict) else None) or []:
            if isinstance(tab, dict):
                view["tabs"].append(
                    {
                        "id": tab.get("source_tab_id"),
                        "label": tab.get("label") or tab.get("source_tab_id"),
                        "pane_count": len(leaf_panes((tab.get("layout") or {}).get("root"))),
                        "resumable_agent_count": sum(is_trusted_restore(item) for item in tab.get("agent_restores", [])),
                        "unresumable_agent_count": sum(not is_trusted_restore(item) for item in tab.get("agent_restores", [])),
                        # The first 8 characters of each agent session id, as the context gauge shows them, so the page can
                        # look up how full each archived session's context was. Never a whole session id.
                        "agent_session_prefixes": sorted({str(item["session_id"])[:8] for item in tab.get("agent_restores", []) if isinstance(item, dict) and item.get("session_id")}),
                    }
                )
    return view


def batch_summary(manifest: dict[str, Any]) -> dict[str, Any]:
    members = [batch_member_view(member) for member in manifest.get("members", []) if isinstance(member, dict)]
    # Only fixed fields reach the snapshot. A free-text error stays in the private manifest and the terminal output.
    skipped = [
        {key: item[key] for key in ("workspace_id", "label", "reasons", "active_pane_ids", "unverified_panes") if key in item}
        for item in manifest.get("skipped", [])
        if isinstance(item, dict)
    ]
    counts = {"archived": 0, "restored": 0, "restore_partial": 0, "deleted": 0, "transferred": 0, "other": 0}
    for member in members:
        status = member["status"]
        if status == RESTORABLE_MEMBER_STATUS:
            counts["archived"] += 1
        elif status in RESTORED_STATUSES:
            counts["restored"] += 1
        elif status in {"restore_partial", "deleted", "transferred"}:
            counts[status] += 1
        else:
            counts["other"] += 1
    counts["skipped"] = len(skipped)
    return {
        "batch_id": manifest.get("batch_id"),
        "status": manifest.get("status"),
        "created_at": manifest.get("created_at"),
        "updated_at": manifest.get("updated_at"),
        "completed_at": manifest.get("completed_at"),
        "herdr_session": manifest.get("herdr_session"),
        "members": members,
        "skipped": skipped,
        "counts": counts,
        "member_count": len(members),
        "empty": not any(member["status"] != "deleted" for member in members),
        # The servers the group's last snapshot saw running, which the snapshot restore starts again: name and port only.
        "servers": {key: ({} if key == STORE_KEY else {"port": entry["port"]}) for key, entry in recorded_servers(manifest).items()},
        # Tabs the group holds twice (see superseded_group_tabs); fixed fields only. `dedupe-group` removes them.
        "duplicate_tabs": [
            {key: item[key] for key in ("archive_id", "tab_id", "label", "by")}
            for item in superseded_group_tabs(manifest, str(manifest.get("batch_id") or ""))
        ],
    }


def load_batches() -> list[dict[str, Any]]:
    """The archive groups, one per session, holding only members that are still archived."""
    return [manifest for _, manifest in load_groups()]


def list_batches_command(_: argparse.Namespace) -> None:
    print(json.dumps([batch_summary(batch) for batch in load_batches()], indent=2))


def archive_session_ids(archive_id: str) -> set[str]:
    """Every agent session id the archive captured, or none when the archive cannot be read."""
    try:
        _, archive = archive_by_id(archive_id)
    except OrganizerError:
        return set()
    return set().union(*(tab_session_ids(tab) for tab in archive.get("capture", {}).get("tabs", [])))


def shadowed_snapshot_members(members: list[dict[str, Any]]) -> dict[str, str]:
    """Snapshot members a later snapshot member of the group makes redundant, by archive id -> the later one.

    Two snapshots of one workspace can both be in a group (a rename between them, in a group made before a newer
    snapshot replaced the older one by session). The later member holds every agent session of the earlier one, so
    restoring both would rebuild the workspace twice and resume each session twice. Members run in the order they
    joined the group, so a later one is a newer one.
    """
    snapshots = [member for member in members if member.get("snapshot")]
    sessions = {member["archive_id"]: archive_session_ids(member["archive_id"]) for member in snapshots}
    shadowed: dict[str, str] = {}
    for index, member in enumerate(snapshots):
        held = sessions[member["archive_id"]]
        newer = next((later for later in snapshots[index + 1:] if held and held <= sessions[later["archive_id"]]), None)
        if newer:
            shadowed[member["archive_id"]] = newer["archive_id"]
    return shadowed


def sent_resume_sessions(archive_id: str) -> dict[str, str]:
    """Session id -> pane for every resume command a restore of this archive sent."""
    try:
        _, archive = archive_by_id(archive_id)
    except OrganizerError:
        return {}
    record = archive.get("restore")
    sent = {
        str(item.get("source_pane_id")): str(item.get("pane_id"))
        for item in (record.get("agent_resume", []) if isinstance(record, dict) else [])
        if isinstance(item, dict) and item.get("status") == "sent" and item.get("pane_id")
    }
    return {
        str(restore["session_id"]): sent[str(restore.get("source_pane_id"))]
        for tab in archive.get("capture", {}).get("tabs", [])
        for restore in tab.get("agent_restores", [])
        if isinstance(restore, dict) and restore.get("session_id") and str(restore.get("source_pane_id")) in sent
    }


def mark_snapshot_left_alone(archive_id: str, reason: str) -> bool:
    """Take a snapshot member a restore could not finish out of the `archived` state, and record why.

    The snapshot button of the group shows while any snapshot member is `archived`, so a member that is left alone
    (a workspace Herdr only partly brought back, a leader tab already open, a refused resume) would keep it forever.
    `restore_partial` is the state that already means "needs a look": the member stays in the group with its saved
    layout and agent identities, restore-batch leaves it alone from then on, and `restore <archive>` retries it.
    Nothing is deleted. Only a still-archived snapshot is touched, never an ordinary archive.
    """
    try:
        path, archive = archive_by_id(archive_id)
    except OrganizerError:
        return False
    if not archive.get("snapshot") or archive.get("status") != "archived":
        return False
    archive["status"] = "restore_partial"
    archive["restore"] = {"left_alone": reason, "left_alone_at": now(), "tabs": [], "agent_resume": []}
    write_json(path, archive)
    return True


def is_left_alone_snapshot(archive: dict[str, Any]) -> bool:
    record = archive.get("restore")
    return bool(archive.get("snapshot")) and archive.get("status") == "restore_partial" and isinstance(record, dict) and bool(record.get("left_alone"))


def leave_group(batch_path: Path, manifest: dict[str, Any], archive_id: str, reason: str, by: str) -> None:
    """Take one member out of the group without touching the archive: it stays as a single archive, as a replaced one does."""
    manifest["members"] = [m for m in manifest.get("members", []) if not (isinstance(m, dict) and m.get("archive_id") == archive_id)]
    manifest["updated_at"] = now()
    write_json(batch_path, manifest)
    try:
        path, archive = archive_by_id(archive_id)
    except OrganizerError:
        return
    archive["left_group"] = {"reason": reason, "by": by, "at": now()}
    write_json(path, archive)


def finished_snapshot_records(manifest: dict[str, Any]) -> list[tuple[str, Path]]:
    """The snapshot archives of this group whose restore finished: restored or resumed, with a completed restore record.

    A snapshot is a copy of workspaces that were open. Once a restore brought one back, its record only repeats what is
    running, so nothing is left in it to restore. An archive that is still archived, partly restored, or whose restore
    recorded an error never counts. Ordinary archives and other sessions' snapshots are never listed.
    """
    batch_ids = group_batch_ids(manifest)
    found: list[tuple[str, Path]] = []
    if not ARCHIVE_DIR.exists():
        return found
    for path in sorted(ARCHIVE_DIR.glob("*.json")):
        try:
            archive = read_json(path, None)
        except OrganizerError:
            continue
        if not isinstance(archive, dict) or not archive.get("snapshot") or archive.get("status") not in RESTORED_STATUSES:
            continue
        if archive.get("batch_id") not in batch_ids:
            continue
        owner, wanted = archive.get("herdr_session"), manifest.get("herdr_session")
        if owner and wanted and owner != wanted:
            continue
        record = archive.get("restore")
        if not isinstance(record, dict) or record.get("error") or not record.get("completed_at"):
            continue
        found.append((str(archive.get("archive_id") or path.stem), path))
    return found


def retire_finished_snapshots(manifest: dict[str, Any]) -> list[str]:
    """Delete the finished snapshot records of this group so snapshots do not pile up. Callers hold the run lock."""
    retired: list[str] = []
    for archive_id, path in finished_snapshot_records(manifest):
        try:
            path.unlink()
        except OSError as error:
            print(f"Note: finished snapshot record {archive_id} was not removed: {error}")
            continue
        retired.append(archive_id)
    return retired


def snapshot_member_forecast(archive_id: str, session: str | None) -> dict[str, Any]:
    """What restoring this snapshot member would do against the live session right now, read-only."""
    try:
        _, archive = archive_by_id(archive_id)
        capture = archive.get("capture", {})
        live = session_snapshot(session)
        native = native_workspace_copy(archive, live, session)
        if native and native["state"] == "match":
            return {"outcome": "adopt", "workspace_id": native["copy"]["workspace_id"]}
        if native:
            return {"outcome": "left_alone", "reason": native["reason"]}
        problems = leader_restore_problems(live, leader_archive_workspace_label(capture), capture.get("tabs", []), False)
        if problems:
            return {"outcome": "left_alone", "reason": "; ".join(problems)}
        return {"outcome": "build_new_workspace"}
    except OrganizerError as error:
        return {"outcome": "unknown", "reason": str(error)}


def restore_batch_command(args: argparse.Namespace) -> None:
    args.batch = resolve_group_argument(args)
    _, manifest = batch_by_id(args.batch)
    summary = batch_summary(manifest)
    captured_session = manifest.get("herdr_session")
    session = args.session or os.environ.get("HERDR_SESSION")
    if captured_session and session and captured_session != session:
        raise OrganizerError(
            f"Batch {args.batch!r} was captured from session {captured_session!r}, not {session!r}. "
            f"Re-run with --session {captured_session}."
        )
    members = summary["members"]
    # The group also holds ordinary archives; --snapshot-only restores just the ones a snapshot saved before a restart.
    if getattr(args, "snapshot_only", False):
        members = [member for member in members if member.get("snapshot")]
    # The snapshot restore is --snapshot-only with --resume-agents. It also starts the reader and organizer servers the
    # snapshot saw running; no other form of restore touches a server.
    snapshot_restore = bool(getattr(args, "snapshot_only", False)) and bool(args.resume_agents)
    targets = [member for member in members if member["status"] == RESTORABLE_MEMBER_STATUS]
    left_alone = [member for member in members if member["status"] != RESTORABLE_MEMBER_STATUS]
    preview = {
        "batch_id": args.batch,
        "snapshot_only": bool(getattr(args, "snapshot_only", False)),
        "to_restore": [
            {"archive_id": m["archive_id"], "workspace_label": m["workspace_label"], "layout_workspace_id": m["layout_workspace_id"]}
            | ({"forecast": snapshot_member_forecast(m["archive_id"], args.session)} if m.get("snapshot") and args.resume_agents and not args.execute else {})
            for m in targets
        ],
        "finished_snapshot_records_to_retire": [archive_id for archive_id, _ in finished_snapshot_records(manifest)] if args.resume_agents else [],
        "not_restored": [
            {"archive_id": m["archive_id"], "workspace_label": m["workspace_label"], "status": m["status"]}
            for m in left_alone
        ],
        "resume_agents": bool(args.resume_agents),
    }
    if snapshot_restore:
        preview["servers"] = servers_restore_preview(manifest)
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(f"Preview only. Re-run with --execute --confirm {args.batch!r} to restore {len(targets)} workspace(s).")
        return

    require_execute_confirmation(args.execute, args.confirm, args.batch, "Restore batch")
    # The servers come first and never stop the restore: a server that cannot start is reported at the end.
    server_problems = restore_snapshot_servers(manifest) if snapshot_restore else []
    for member in left_alone:
        print(f"Left {member['archive_id']} alone: {member['status']}.")
    if not targets:
        print("Nothing to restore: no snapshot member of this batch is still archived." if getattr(args, "snapshot_only", False) else "Nothing to restore: no member of this batch is still archived.")
        if args.resume_agents:
            report_retired_snapshots(retire_finished_snapshots(manifest))
        if server_problems:
            raise OrganizerError(restore_failure_message([], server_problems))
        return
    failures: list[str] = []
    outcomes: dict[str, int] = {}
    shadowed = shadowed_snapshot_members(targets)
    # Session id -> pane of every resume this run sent. Herdr takes a while to report a resumed agent, so a later
    # member must not rely on the live list to see that the session is running again.
    resumed_sessions: dict[str, str] = {}
    # The run lock is already held by with_group_lock.
    for member in targets:
        archive_id = member["archive_id"]
        # Another run may have restored this member since the preview above.
        if batch_member_view(member)["status"] != RESTORABLE_MEMBER_STATUS:
            print(f"Left {archive_id} alone: no longer archived.")
            continue
        if archive_id in shadowed:
            print(
                f"Left {archive_id} alone: the newer snapshot member {shadowed[archive_id]} holds every agent session it "
                "holds (a renamed workspace), so restoring both would resume them twice."
            )
            outcomes["shadowed"] = outcomes.get("shadowed", 0) + 1
            continue
        print(f"== {archive_id}")
        member_args = argparse.Namespace(
            archive=archive_id,
            resume_agents=bool(args.resume_agents),
            allow_unresumable_agents=False,
            force=False,
            execute=True,
            confirm=archive_id,
            session=args.session,
            resumed_sessions=resumed_sessions,
            # A snapshot member that cannot be finished leaves the `archived` state with its reason, never lingers in it.
            settle_left_alone=bool(member.get("snapshot")),
        )
        try:
            outcome = restore_command(member_args) or "created"
        except OrganizerError as error:
            failures.append(f"{archive_id}: {error}")
            print(f"Could not restore {archive_id}: {error}")
            if member.get("snapshot") and mark_snapshot_left_alone(archive_id, str(error)):
                print(f"{archive_id} is now restore_partial, so it no longer counts as an archived snapshot member. Retry it with restore {archive_id} --resume-agents once the cause is gone.")
            continue
        finally:
            resumed_sessions.update(sent_resume_sessions(archive_id))
        outcomes[outcome] = outcomes.get(outcome, 0) + 1
    if outcomes.get("native_partial"):
        print(
            f"Left {outcomes['native_partial']} archive(s) alone because Herdr already restored part of them. "
            "They stay in the group as restore_partial with the reason recorded; restore their missing tabs with restore-tab, "
            "or retry with restore <archive> --resume-agents."
        )
    batch_path = batch_by_id(args.batch)[0]
    for older, newer in shadowed.items():
        if batch_member_view({"archive_id": newer})["status"] in RESTORED_STATUSES:
            # The newer member resumed every agent session the older one holds, so the older one has nothing left to
            # restore. It leaves the group and stays as a single archive, as a replaced snapshot does.
            _, current = batch_by_id(args.batch)
            leave_group(batch_path, current, older, "superseded", newer)
            print(f"{older} left the group: the restored snapshot member {newer} holds every agent session it holds. The archive stays.")
        elif mark_snapshot_left_alone(older, f"the newer snapshot member {newer} holds its agent sessions but was not restored"):
            print(f"{older} is now restore_partial: the newer snapshot member {newer} that holds its agent sessions was not restored.")
    if args.resume_agents:
        done = outcomes.get("created", 0) + outcomes.get("adopted", 0)
        print(
            f"Batch {args.batch}: restored {done} of {len(targets)} "
            f"({outcomes.get('adopted', 0)} in an open layout copy, {outcomes.get('created', 0)} in a new workspace)."
        )
    else:
        print(
            f"Batch {args.batch}: laid out {outcomes.get('laid_out', 0)} of {len(targets)}, "
            f"{outcomes.get('already_laid_out', 0)} already had their layout open. Nothing is marked restored; "
            "run restore-batch --resume-agents to resume the agents in these workspaces."
        )
    if args.resume_agents:
        _, current = batch_by_id(args.batch)
        report_retired_snapshots(retire_finished_snapshots(current))
    if failures or server_problems:
        raise OrganizerError(restore_failure_message(failures, server_problems))


def restore_failure_message(failures: list[str], server_problems: list[str]) -> str:
    parts = []
    if failures:
        parts.append("Some archives were not restored: " + "; ".join(failures))
    if server_problems:
        parts.append("Some servers were not started: " + "; ".join(server_problems))
    return ". ".join(parts) if len(parts) > 1 else parts[0]


def report_retired_snapshots(retired: list[str]) -> None:
    if retired:
        print(
            f"Retired {len(retired)} finished snapshot record(s): their workspaces are restored and running, so nothing "
            "restorable was in them. Archives that are still archived or restore_partial, and every ordinary archive, were not touched."
        )


def batch_archive_paths(manifest: dict[str, Any], batch_id: str) -> tuple[list[tuple[str, Path]], list[str]]:
    """The member archive files that exist and really belong to this batch, and the ids left alone.

    An archive is only listed when its own `batch_id` matches, so a hand-edited manifest cannot point a delete at
    some other archive.
    """
    owned: list[tuple[str, Path]] = []
    left_alone: list[str] = []
    for member in manifest.get("members", []):
        archive_id = str(member.get("archive_id") or "") if isinstance(member, dict) else ""
        if not archive_id or Path(archive_id).name != archive_id:
            continue
        path = ARCHIVE_DIR / f"{archive_id}.json"
        if not path.exists():
            continue
        try:
            archive = read_json(path, {})
        except OrganizerError:
            archive = {}
        if isinstance(archive, dict) and archive.get("batch_id") in group_batch_ids(manifest) | {batch_id}:
            owned.append((archive_id, path))
        else:
            left_alone.append(archive_id)
    return owned, left_alone


def delete_batch_command(args: argparse.Namespace) -> None:
    batch_path, manifest = batch_by_id(args.batch)
    with_archives = bool(getattr(args, "archives", False))
    owned, left_alone = batch_archive_paths(manifest, args.batch) if with_archives else ([], [])
    if not args.execute:
        summary = batch_summary(manifest)
        if with_archives:
            summary["archives_to_delete"] = [archive_id for archive_id, _ in owned]
            summary["archives_left_alone"] = left_alone
        print(json.dumps(summary, indent=2))
        if with_archives:
            still_archived = summary["counts"]["archived"]
            print(
                f"Preview only. Re-run with --execute --confirm {'delete-archives:' + args.batch!r} to permanently delete "
                f"this group record and {len(owned)} archive(s)."
                + (f" {still_archived} of them are still archived, so their saved layouts and agent identities would be lost." if still_archived else "")
                + " No live or restored workspace is changed."
            )
        else:
            print(
                f"Preview only. Re-run with --execute --confirm {args.batch!r} to delete this group record. "
                "The archives stay as single archives."
            )
        return
    require_execute_confirmation(
        args.execute, args.confirm, f"delete-archives:{args.batch}" if with_archives else args.batch,
        "Delete batch and its archives" if with_archives else "Delete batch",
    )
    if not with_archives:
        batch_path.unlink()
        print(f"Deleted batch {args.batch}. No archive, restored workspace or live workspace was changed.")
        return
    failures: list[str] = []
    # The run lock is already held by with_group_lock.
    for archive_id, path in owned:
        try:
            path.unlink()
        except OSError as error:
            failures.append(f"{archive_id}: {error}")
            continue
        print(f"Deleted archive {archive_id}.")
    for archive_id in left_alone:
        print(f"Left {archive_id} alone: it does not belong to this batch.")
    # The group record goes last, and only when every archive is gone, so a failure leaves a record to retry from.
    if failures:
        raise OrganizerError("Some archives could not be deleted, so the group record was kept: " + "; ".join(failures))
    batch_path.unlink()
    print(f"Deleted batch {args.batch} and {len(owned)} archive(s). No active or restored workspace was changed.")


def archive_tabs_command(args: argparse.Namespace) -> None:
    """Append selected live tabs to an existing archive, then close those tabs."""
    archive_path, archive = archive_by_id(args.into_archive)
    if archive.get("status") not in {"archived", "restored", "resumed", "restore_partial"}:
        raise OrganizerError(
            f"Archive {args.into_archive!r} is in {archive.get('status')!r} state and cannot accept tabs."
        )
    snapshot = session_snapshot(args.session)
    captured_tabs = capture_selected_tabs(snapshot, args.tab, args.session)
    selected_by_workspace: dict[str, int] = {}
    for tab in captured_tabs:
        workspace_id = str(tab.get("source_workspace_id"))
        selected_by_workspace[workspace_id] = selected_by_workspace.get(workspace_id, 0) + 1
    emptied_workspaces = [
        workspace_id
        for workspace_id, selected_count in selected_by_workspace.items()
        if selected_count >= len(tabs_for_workspace(snapshot, workspace_id))
    ]
    if emptied_workspaces:
        raise OrganizerError(
            "Archiving these tabs would leave workspace(s) with no tabs: "
            f"{', '.join(emptied_workspaces)}. Keep at least one tab in each live workspace."
        )
    selected_ids = {str(tab["source_tab_id"]) for tab in captured_tabs}
    active = [
        pane
        for pane in snapshot.get("panes", [])
        if pane.get("tab_id") in selected_ids and pane.get("agent_status") in ACTIVE_AGENT_STATUSES
    ]
    if active and not args.allow_active:
        raise OrganizerError(
            f"The selected tabs contain {len(active)} working or blocked agent pane(s). "
            "Resolve them first, or explicitly use --allow-active."
        )
    unavailable = unavailable_agent_restores(captured_tabs)
    if unavailable and not args.allow_unresumable_agents:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"The selected tabs have {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "Do not archive them. Resume or register the sessions first, or explicitly use --allow-unresumable-agents."
        )
    archived_ids = {
        str(tab.get("source_tab_id")) for tab in archive.get("capture", {}).get("tabs", []) if isinstance(tab, dict)
    }
    duplicates = sorted(selected_ids & archived_ids)
    if duplicates:
        raise OrganizerError(
            f"Archive {args.into_archive!r} already contains tab(s): {', '.join(duplicates)}."
        )
    preview = {
        "archive_id": args.into_archive,
        "tabs": [
            {
                "tab_id": tab["source_tab_id"],
                "label": tab["label"],
                "source_workspace_id": tab["source_workspace_id"],
                "pane_count": len(leaf_panes(tab["layout"].get("root"))),
            }
            for tab in captured_tabs
        ],
        "active_agent_panes": len(active),
        "unresumable_agent_panes": len(unavailable),
        "processes_preserved": False,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            "Preview only. Execution appends the selected tabs to the archive, then closes their live tabs. "
            f"Re-run with --execute --confirm {args.into_archive!r}."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.into_archive, "Archive selected tabs")
    operation = {
        "operation_id": f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-archive-tabs-into-{args.into_archive}",
        "source_tabs": [tab["source_tab_id"] for tab in captured_tabs],
        "started_at": now(),
        "status": "prepared",
        "close_outcomes": [],
    }
    archive.setdefault("capture", {}).setdefault("tabs", []).extend(captured_tabs)
    archive.setdefault("tab_archives", []).append(operation)
    archive["updated_at"] = now()
    write_json(archive_path, archive)
    try:
        for tab in captured_tabs:
            tab_id = str(tab["source_tab_id"])
            run_json(["tab", "close", tab_id], args.session)
            operation["close_outcomes"].append({"source_tab_id": tab_id, "status": "closed"})
            write_json(archive_path, archive)
    except OrganizerError as error:
        operation["status"] = "close_partial"
        operation["error"] = str(error)
        operation["failed_at"] = now()
        write_json(archive_path, archive)
        raise OrganizerError(
            "The archive capture was retained, but one or more source tabs could not be closed. "
            "Review the operation record before retrying."
        ) from error
    operation["status"] = "completed"
    operation["completed_at"] = now()
    write_json(archive_path, archive)
    print(f"Archived {len(captured_tabs)} tab(s) into {args.into_archive}.")
    print("The source tabs were closed and their processes stopped.")


# ---- Add selected live tabs to a finished batch ----
#
# Selected tabs join the batch as archives, one per source workspace. A tab whose live workspace is already tied to a
# member (by its restored workspace, its open layout workspace or its original workspace id, never by label) is merged
# into that member instead. A member that had been restored goes back to archived, because it now holds more than
# the restore covered. Its old restore record is kept as history so nothing adopts it later.

BATCH_FINISHED_STATUSES = {"completed", "completed_with_failures"}
MEMBER_MERGEABLE_STATUSES = {"archived", "restored", "resumed", "restore_partial"}


def current_tab_id(snapshot: dict[str, Any], session: str | None) -> str | None:
    """The tab this process runs in, when it runs inside the target session."""
    env_session = os.environ.get("HERDR_SESSION")
    if env_session and session and env_session != session:
        return None
    pane_id = os.environ.get("HERDR_PANE_ID")
    pane = next((item for item in snapshot.get("panes", []) if item.get("pane_id") == pane_id), None) if pane_id else None
    return str(pane["tab_id"]) if pane and pane.get("tab_id") else None


def origin_workspace_still_open(archive: dict[str, Any]) -> bool:
    """Whether the workspace an archive was captured from can still be open under its recorded id.

    Herdr hands a closed workspace's id, and its tab ids, out again to an unrelated workspace. Only a selected-tabs
    archive that never closed its workspace left that workspace standing, so only it can be matched on its origin id.
    """
    if not archive.get("from_tabs"):
        return False
    return not any(
        isinstance(item, dict) and item.get("closes_workspace") and item.get("status") == "completed"
        for item in archive.get("tab_archives", [])
    )


def find_batch_member(
    manifest: dict[str, Any], batch_id: str, workspace_id: str, match_origin: bool = True
) -> dict[str, Any] | None:
    """The batch member tied to this live workspace, matched on exact recorded workspace ids only.

    With match_origin off only a workspace a restore or a layout-only restore built counts, not one that merely has the
    id the member's workspace had when it was captured.
    """
    by_restore: list[dict[str, Any]] = []
    by_origin: list[dict[str, Any]] = []
    for member in manifest.get("members", []):
        archive_id = str(member.get("archive_id") or "") if isinstance(member, dict) else ""
        if not archive_id or Path(archive_id).name != archive_id:
            continue
        path = ARCHIVE_DIR / f"{archive_id}.json"
        try:
            archive = read_json(path, None)
        except OrganizerError:
            continue
        if not isinstance(archive, dict) or archive.get("batch_id") not in group_batch_ids(manifest) | {batch_id}:
            continue
        if archive.get("status") not in MEMBER_MERGEABLE_STATUSES:
            continue
        linked = {
            (archive.get(key) or {}).get("workspace_id") for key in ("restore", "layout_restore")
        }
        origin = archive.get("capture", {}).get("workspace", {}).get("source_workspace_id") or member.get("workspace_id")
        found = {"archive_id": archive_id, "path": path, "archive": archive}
        if workspace_id in linked:
            by_restore.append(found)
        elif match_origin and workspace_id == origin and origin_workspace_still_open(archive):
            by_origin.append(found)
    candidates = by_restore or by_origin
    if len(candidates) > 1:
        raise OrganizerError(
            f"Workspace {workspace_id} matches more than one member of batch {batch_id!r}: "
            + ", ".join(item["archive_id"] for item in candidates)
            + ". Nothing was changed."
        )
    return candidates[0] if candidates else None


def find_snapshot_members(
    manifest: dict[str, Any], batch_id: str, workspace_id: str, label: str, session_ids: set[str]
) -> list[dict[str, Any]]:
    """The still-archived snapshot members of this very workspace: same recorded workspace id, and the same label or a
    shared agent session.

    A newer capture of a workspace replaces its older snapshot, so the group never holds one workspace twice. The id
    alone never decides, because Herdr hands a closed workspace's id out again. A rename changes the label but not the
    sessions running in the workspace, so a shared session id is the second proof. A closing archive never counts here:
    only a snapshot can have been taken from a workspace that is still standing.
    """
    found: list[dict[str, Any]] = []
    for member in manifest.get("members", []):
        archive_id = str(member.get("archive_id") or "") if isinstance(member, dict) else ""
        if not archive_id or Path(archive_id).name != archive_id:
            continue
        path = ARCHIVE_DIR / f"{archive_id}.json"
        try:
            archive = read_json(path, None)
        except OrganizerError:
            continue
        if not isinstance(archive, dict) or not archive.get("snapshot"):
            continue
        # A member a restore left alone (restore_partial) is replaced like an archived one: it is the same open workspace.
        if archive.get("status") != "archived" and not is_left_alone_snapshot(archive):
            continue
        if archive.get("batch_id") not in group_batch_ids(manifest) | {batch_id}:
            continue
        capture = archive.get("capture", {})
        workspace = capture.get("workspace", {})
        if str(workspace.get("source_workspace_id")) != workspace_id:
            continue
        earlier_sessions = set().union(*(tab_session_ids(tab) for tab in capture.get("tabs", [])))
        if str(workspace.get("label")) == label or earlier_sessions & session_ids:
            found.append({"archive_id": archive_id, "path": path, "archive": archive})
    return found


def restored_tab_sources(archive: dict[str, Any]) -> dict[str, str]:
    """Live tab id -> the captured tab it was rebuilt from, from the restore and layout-restore records."""
    sources: dict[str, str] = {}
    for key in ("restore", "layout_restore"):
        record = archive.get(key)
        for item in record.get("tabs", []) if isinstance(record, dict) else []:
            if isinstance(item, dict) and item.get("tab_id") and item.get("source_tab_id"):
                sources[str(item["tab_id"])] = str(item["source_tab_id"])
    return sources


def tab_session_ids(tab: dict[str, Any]) -> set[str]:
    return {
        str(item.get("session_id"))
        for item in tab.get("agent_restores", [])
        if isinstance(item, dict) and item.get("session_id")
    }


def superseded_group_tabs(manifest: dict[str, Any], batch_id: str) -> list[dict[str, Any]]:
    """Archived tabs of the group that a newer member holds a fresher copy of.

    A tab restored into another workspace by `restore-tabs` stays in its member, because the member is still archived.
    If that workspace (or the tab alone) is archived into the group later, the same tab is then in two members. The
    older entry is stale only when all of this holds: its restore into the live tab finished, a newer archived member
    was captured from that workspace after that restore and holds a tab with that live tab id and the same label, and
    both tabs carry the same agent session. Ids and labels alone never decide, because Herdr hands closed ids out
    again, so a shell-only tab is never removed this way.
    """
    loaded: list[tuple[Path, dict[str, Any]]] = []
    for member in manifest.get("members", []):
        archive_id = str(member.get("archive_id") or "") if isinstance(member, dict) else ""
        if not archive_id or Path(archive_id).name != archive_id:
            continue
        path = ARCHIVE_DIR / f"{archive_id}.json"
        try:
            archive = read_json(path, None)
        except OrganizerError:
            continue
        if not isinstance(archive, dict) or archive.get("batch_id") not in group_batch_ids(manifest) | {batch_id}:
            continue
        if archive.get("status") == "archived":
            loaded.append((path, archive))
    found: list[dict[str, Any]] = []
    for old_path, old in loaded:
        old_tabs = old.get("capture", {}).get("tabs", [])
        for operation in old.get("tab_restores", []):
            if not isinstance(operation, dict) or operation.get("status") != "completed":
                continue
            workspace_id = operation.get("destination_workspace_id")
            live_tab_id = operation.get("destination_tab_id")
            old_tab = next((tab for tab in old_tabs if str(tab.get("source_tab_id")) == str(operation.get("source_tab_id"))), None)
            if old_tab is None or not workspace_id or not live_tab_id:
                continue
            restored_at = str(operation.get("completed_at") or operation.get("started_at") or "")
            for new_path, new in loaded:
                if new is old or str(new.get("created_at", "")) < restored_at:
                    continue
                capture = new.get("capture", {})
                if str(capture.get("workspace", {}).get("source_workspace_id")) != str(workspace_id):
                    continue
                new_tab = next(
                    (
                        tab
                        for tab in capture.get("tabs", [])
                        if str(tab.get("source_tab_id")) == str(live_tab_id) and tab.get("label") == old_tab.get("label")
                    ),
                    None,
                )
                if new_tab is None:
                    continue
                old_sessions, new_sessions = tab_session_ids(old_tab), tab_session_ids(new_tab)
                # A tab with no agent session has nothing but a reusable id and label to go on, so it is never called stale.
                if not old_sessions & new_sessions:
                    continue
                found.append(
                    {
                        "archive_id": str(old["archive_id"]),
                        "path": old_path,
                        "archive": old,
                        "tab_id": str(old_tab["source_tab_id"]),
                        "label": old_tab.get("label"),
                        "by": str(new["archive_id"]),
                    }
                )
                break
    return found


def retire_superseded_tabs(batch_path: Path, manifest: dict[str, Any], batch_id: str) -> list[dict[str, Any]]:
    """Remove the stale older copy of every tab the group holds twice. Callers hold the run lock.

    The newer member already holds the tab, so nothing is lost. An older member left with other tabs loses just that
    tab; one whose only tab is stale leaves the group and stays as a single archive, like a replaced member.
    """
    by_archive: dict[str, list[dict[str, Any]]] = {}
    for item in superseded_group_tabs(manifest, batch_id):
        by_archive.setdefault(item["archive_id"], []).append(item)
    left: set[str] = set()
    for archive_id, items in by_archive.items():
        archive = items[0]["archive"]
        stale = {item["tab_id"] for item in items}
        tabs = archive.get("capture", {}).get("tabs", [])
        if any(str(tab.get("source_tab_id")) not in stale for tab in tabs):
            for item in items:
                delete_archived_tab(archive, item["tab_id"])
                archive.setdefault("superseded_tabs", []).append(
                    {"source_tab_id": item["tab_id"], "label": item["label"], "by": item["by"], "at": now()}
                )
        else:
            archive["left_group"] = {"reason": "replaced", "by": items[0]["by"], "at": now()}
            left.add(archive_id)
        write_json(items[0]["path"], archive)
    if left:
        manifest["members"] = [m for m in manifest.get("members", []) if str(m.get("archive_id")) not in left]
        manifest["updated_at"] = now()
        write_json(batch_path, manifest)
    return [{key: item[key] for key in ("archive_id", "tab_id", "label", "by")} for items in by_archive.values() for item in items]


def dedupe_group_command(args: argparse.Namespace) -> None:
    args.batch = resolve_group_argument(args)
    batch_path, manifest = batch_by_id(args.batch)
    stale = [
        {key: item[key] for key in ("archive_id", "tab_id", "label", "by")}
        for item in superseded_group_tabs(manifest, args.batch)
    ]
    if not stale:
        print(f"Batch {args.batch} holds no tab twice. Nothing to remove.")
        return
    if not args.execute:
        print(json.dumps({"batch_id": args.batch, "stale_tabs": stale}, indent=2))
        print(
            f"Preview only. Each stale tab is an older copy of a tab that the `by` archive holds. "
            f"Re-run with --execute --confirm {args.batch!r} to remove them. No live workspace changes."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.batch, "Remove duplicate tabs")
    removed = retire_superseded_tabs(batch_path, manifest, args.batch)
    for item in removed:
        print(f"Removed the older copy of tab {item['tab_id']} ({item['label']}) from {item['archive_id']}; {item['by']} holds it.")


def plan_batch_tab_additions(
    snapshot: dict[str, Any], captured: list[dict[str, Any]], session: str | None
) -> list[dict[str, Any]]:
    """Split the selection by source workspace and decide what each workspace gives up.

    Selecting every tab of a workspace archives the workspace whole and closes it. Two cases keep one tab live so the
    command cannot close its own terminal or empty the session: it runs inside the workspace, or it is the only one.
    """
    inside_workspace = current_workspace_id(snapshot, session)
    inside_tab = current_tab_id(snapshot, session)
    plans: list[dict[str, Any]] = []
    for workspace_id in dict.fromkeys(str(tab.get("source_workspace_id")) for tab in captured):
        group = [tab for tab in captured if str(tab.get("source_workspace_id")) == workspace_id]
        group_ids = [str(tab["source_tab_id"]) for tab in group]
        live_tabs = tabs_for_workspace(snapshot, workspace_id)
        workspace = workspace_by_id(snapshot, workspace_id)
        kept_tab_id = None
        kept_reason = None
        close_workspace = False
        if len(group) >= len(live_tabs):
            if inside_workspace == workspace_id:
                kept_reason = "running_inside"
                kept_tab_id = inside_tab if inside_tab in group_ids else group_ids[-1]
            elif len(snapshot.get("workspaces", [])) <= 1:
                kept_reason = "only_workspace"
                kept_tab_id = group_ids[-1]
            else:
                close_workspace = True
        elif inside_tab in group_ids:
            raise OrganizerError(
                f"This command is running inside selected tab {inside_tab}. Nothing was closed. "
                "Run it from a terminal outside Herdr, or leave that tab out of the selection."
            )
        tabs = [tab for tab in group if str(tab["source_tab_id"]) != kept_tab_id]
        plans.append(
            {
                "workspace_id": workspace_id,
                "label": str(workspace.get("label") or workspace_id),
                "cwd": workspace.get("cwd"),
                "tabs": tabs,
                "kept_tab_id": kept_tab_id,
                "kept_reason": kept_reason,
                "close_workspace": close_workspace,
            }
        )
    return [plan for plan in plans if plan["tabs"]]


def tabs_changed_since_capture(
    session: str | None, captured_tabs: list[dict[str, Any]], whole_workspace_id: str | None
) -> list[str]:
    """Re-read the live session and name every way the tabs differ from what was captured.

    The tabs are checked right before they are closed, because the capture was made earlier and a user or Herdr may have
    added a pane, started an agent or opened another tab since. An empty result means closing them loses nothing the
    archive does not hold. A tab that is already gone is fine: its captured copy is the only copy.
    """
    fresh = session_snapshot(session)
    live = {str(tab.get("tab_id")) for tab in fresh.get("tabs", [])}
    problems: list[str] = []
    for tab in captured_tabs:
        tab_id = str(tab["source_tab_id"])
        if tab_id not in live:
            continue
        if any(
            pane.get("tab_id") == tab_id and pane.get("agent_status") in ACTIVE_AGENT_STATUSES
            for pane in fresh.get("panes", [])
        ):
            problems.append(f"{tab_id} now has a working or blocked agent")
            continue
        try:
            exported = socket_call(session, "layout.export", {"tab_id": tab_id}).get("layout")
            live_root = exported.get("root") if isinstance(exported, dict) else None
            captured_root = tab.get("layout", {}).get("root")
            if layout_topology(live_root) != layout_topology(captured_root) or leaf_pane_ids(live_root) != leaf_pane_ids(captured_root):
                problems.append(f"{tab_id} has a different layout")
        except OrganizerError:
            problems.append(f"{tab_id} could not be read again")
    if whole_workspace_id:
        planned = {str(tab["source_tab_id"]) for tab in captured_tabs}
        now_in_workspace = {str(tab.get("tab_id")) for tab in tabs_for_workspace(fresh, whole_workspace_id)} if any(
            item.get("workspace_id") == whole_workspace_id for item in fresh.get("workspaces", [])
        ) else set()
        extra = sorted(now_in_workspace - planned)
        if extra:
            problems.append(f"workspace {whole_workspace_id} now has other tab(s): {', '.join(extra)}")
    return problems


def settle_tab_addition(
    archive_path: Path, archive: dict[str, Any], operation: dict[str, Any], tab_ids: list[str], session: str | None
) -> None:
    """Label the archive from what Herdr lists now, after a close failed or was interrupted. Nothing is assumed."""
    remaining: list[str] | None
    try:
        live = {str(tab.get("tab_id")) for tab in session_snapshot(session).get("tabs", [])}
        remaining = [tab_id for tab_id in tab_ids if tab_id in live]
    except BaseException:  # the live list is unreadable
        remaining = None
    if remaining == []:
        archive["status"] = "archived"
        archive["archived_at"] = now()
        archive.pop("error", None)
        operation["status"] = "completed"
        operation["completed_at"] = now()
        operation.pop("still_open", None)
    else:
        archive["status"] = "close_failed"
        archive["error"] = (
            "Some captured tabs were not confirmed closed"
            + (f": {', '.join(remaining)}" if remaining else "")
            + f". Run finish-tab-add --archive {archive.get('archive_id')} to check and finish."
        )
        operation["status"] = "close_partial"
        operation["failed_at"] = now()
        operation["still_open"] = remaining
    write_json(archive_path, archive)


def close_captured_tabs(
    archive_path: Path,
    archive: dict[str, Any],
    operation: dict[str, Any],
    tab_ids: list[str],
    workspace_id: str | None,
    session: str | None,
) -> None:
    """Close the live tabs an archive holds, record each outcome, and settle the archive from the live list on failure."""
    outcomes = operation.setdefault("close_outcomes", [])
    try:
        if workspace_id:
            run_json(["workspace", "close", workspace_id], session)
            outcomes.extend({"source_tab_id": tab_id, "status": "closed"} for tab_id in tab_ids)
        else:
            for tab_id in tab_ids:
                run_json(["tab", "close", tab_id], session)
                outcomes.append({"source_tab_id": tab_id, "status": "closed"})
                write_json(archive_path, archive)
    except BaseException:
        settle_tab_addition(archive_path, archive, operation, list(operation.get("source_tabs", tab_ids)), session)
        raise
    archive["status"] = "archived"
    archive["archived_at"] = now()
    archive.pop("error", None)
    operation["status"] = "completed"
    operation["completed_at"] = now()
    operation.pop("still_open", None)
    write_json(archive_path, archive)


def apply_tab_addition(
    batch_path: Path,
    manifest: dict[str, Any],
    batch_id: str,
    plan: dict[str, Any],
    member: dict[str, Any] | None,
    session: str,
) -> str:
    tabs = plan["tabs"]
    tab_ids = [str(tab["source_tab_id"]) for tab in tabs]
    operation: dict[str, Any] = {
        "operation_id": f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-add-tabs-to-{batch_id}",
        "source_tabs": tab_ids,
        "workspace_id": plan["workspace_id"],
        "started_at": now(),
        "status": "prepared",
        "closes_workspace": bool(plan["close_workspace"]),
        "close_outcomes": [],
    }
    before = copy.deepcopy(member["archive"]) if member else None
    manifest_before = copy.deepcopy(manifest)
    if member:
        archive_path, archive = member["path"], member["archive"]
        previous = {key: archive.pop(key) for key in ("restore", "layout_restore", "restored_at") if archive.get(key)}
        if previous:
            previous["status_before"] = archive.get("status")
            previous["replaced_at"] = now()
            archive.setdefault("restore_history", []).append(previous)
        archive["restore"] = {}
        captured_tabs = archive.setdefault("capture", {}).setdefault("tabs", [])
        for tab in tabs:
            # A tab rebuilt by an earlier restore is a newer copy of a captured tab, so it replaces that tab in place.
            replaced = plan["replaces"].get(str(tab["source_tab_id"]))
            position = next(
                (index for index, old in enumerate(captured_tabs) if str(old.get("source_tab_id")) == replaced), None
            )
            if position is None:
                captured_tabs.append(tab)
            else:
                captured_tabs[position] = tab
        archive_id = member["archive_id"]
        outcome = "merged"
    else:
        label = f"{base_workspace_label(plan['label'])} (selected tabs)"
        archive_id = archive_id_for(label)
        capture = {
            "workspace": {
                "source_workspace_id": plan["workspace_id"],
                "label": label,
                "focused": False,
                "cwd": plan["cwd"],
            },
            "tabs": tabs,
        }
        archive_path, archive = prepare_archive(archive_id, capture, session, batch_id)
        archive["from_tabs"] = True
        manifest.setdefault("members", []).append(
            {"archive_id": archive_id, "workspace_id": plan["workspace_id"], "workspace_label": label}
        )
        outcome = "new"
    # While the live tabs are being closed the archive is prepared, so a group restore leaves it alone.
    archive["status"] = "prepared"
    archive.setdefault("tab_archives", []).append(operation)
    archive["updated_at"] = now()
    write_json(archive_path, archive)
    manifest["updated_at"] = now()
    write_json(batch_path, manifest)
    # Look again right before anything closes. If the tabs changed since the capture, undo the whole addition: nothing
    # has been closed yet, so the live tabs and the earlier archive state are exactly as they were.
    def undo_addition() -> None:
        if before is not None:
            write_json(archive_path, before)
        else:
            archive_path.unlink(missing_ok=True)
        manifest.clear()
        manifest.update(manifest_before)
        write_json(batch_path, manifest)

    try:
        problems = tabs_changed_since_capture(session, tabs, plan["workspace_id"] if plan["close_workspace"] else None)
        live = {str(tab.get("tab_id")) for tab in session_snapshot(session).get("tabs", [])}
    except BaseException:
        # An interrupt or a failed read before anything closed: the archive is still "prepared" and nothing has been
        # closed, so put everything back rather than leave a prepared archive that no command would pick up.
        undo_addition()
        raise
    if problems:
        undo_addition()
        raise OrganizerError(
            f"Workspace {plan['workspace_id']} changed after it was captured: {'; '.join(problems)}. "
            "Nothing was closed and nothing was added. Run the command again."
        )
    try:
        close_captured_tabs(
            archive_path,
            archive,
            operation,
            [tab_id for tab_id in tab_ids if tab_id in live],
            plan["workspace_id"] if plan["close_workspace"] else None,
            session,
        )
    except OrganizerError as error:
        raise OrganizerError(
            f"{error} Archive {archive_id} is close_failed. Run finish-tab-add --archive {archive_id} to check and finish."
        ) from error
    return outcome


def finish_tab_add_command(args: argparse.Namespace) -> None:
    """Finish closing the tabs of an add-tabs-to-batch run that stopped part-way, after checking them again."""
    archive_path, archive = archive_by_id(args.archive)
    operation = next(
        (
            item
            for item in reversed(archive.get("tab_archives", []))
            if isinstance(item, dict) and item.get("status") in {"close_partial", "prepared"}
        ),
        None,
    )
    if archive.get("status") != "close_failed" or operation is None:
        raise OrganizerError(f"Archive {args.archive!r} has no unfinished tab add to finish.")
    captured_session = archive.get("herdr_session")
    session = args.session or os.environ.get("HERDR_SESSION")
    if captured_session and session != captured_session:
        raise OrganizerError(
            f"Archive {args.archive!r} was captured from session {captured_session!r}, not {session!r}. "
            f"Re-run with --session {captured_session}."
        )
    source_tabs = [str(tab_id) for tab_id in operation.get("source_tabs", [])]
    live = {str(tab.get("tab_id")) for tab in session_snapshot(args.session).get("tabs", [])}
    still_open = [tab_id for tab_id in source_tabs if tab_id in live]
    held = {str(tab.get("source_tab_id")): tab for tab in archive.get("capture", {}).get("tabs", [])}
    missing = [tab_id for tab_id in still_open if tab_id not in held]
    if missing:
        raise OrganizerError(f"Archive {args.archive!r} does not hold tab(s) still open: {', '.join(missing)}.")
    workspace_id = str(operation.get("workspace_id")) if operation.get("closes_workspace") else None
    problems = tabs_changed_since_capture(args.session, [held[tab_id] for tab_id in still_open], workspace_id) if still_open else []
    preview = {
        "archive_id": args.archive,
        "tabs_already_closed": [tab_id for tab_id in source_tabs if tab_id not in live],
        "tabs_still_open": still_open,
        "closes_workspace": bool(workspace_id and still_open),
        "problems": problems,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            "Preview only. Execution closes the tabs listed as still open and marks the archive archived. "
            f"Re-run with --execute --confirm {args.archive!r}."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.archive, "Finish tab add")
    if problems:
        raise OrganizerError(
            f"The still-open tab(s) changed after they were captured: {'; '.join(problems)}. Nothing was closed. "
            "Check them, then archive them again with add-tabs-to-batch."
        )
    close_captured_tabs(archive_path, archive, operation, still_open, workspace_id if still_open else None, args.session)
    print(f"Archive {args.archive} is archived. Closed {len(still_open)} tab(s); {len(preview['tabs_already_closed'])} were already closed.")


def add_tabs_to_batch_command(args: argparse.Namespace) -> None:
    session = args.session or os.environ.get("HERDR_SESSION")
    creating = False
    if getattr(args, "batch", None):
        batch_path, manifest = batch_by_id(args.batch)
    else:
        if not session:
            raise OrganizerError("Pass --batch, or --session to use that session's archive group.")
        found = group_for_session(session)
        if found:
            batch_path, manifest = found
            args.batch = str(manifest["batch_id"])
        else:
            # The session has no archive group yet, so adding tabs starts it. Nothing is written before the run executes.
            creating = True
            args.batch = batch_id_for()
            batch_path = BATCH_DIR / f"{args.batch}.json"
            manifest = {
                "version": 1, "batch_id": args.batch, "status": "completed", "created_at": now(),
                "herdr_session": session, "members": [], "skipped": [],
            }
    if manifest.get("status") not in BATCH_FINISHED_STATUSES:
        raise OrganizerError(
            f"Batch {args.batch!r} is {manifest.get('status')!r}. Tabs can only be added to a finished batch."
        )
    captured_session = manifest.get("herdr_session")
    if captured_session and session != captured_session:
        raise OrganizerError(
            f"Batch {args.batch!r} was captured from session {captured_session!r}, not {session!r}. "
            f"Re-run with --session {captured_session}."
        )
    snapshot = session_snapshot(args.session)
    captured = capture_selected_tabs(snapshot, args.tab, args.session)
    selected_ids = {str(tab["source_tab_id"]) for tab in captured}
    active = [
        pane
        for pane in snapshot.get("panes", [])
        if pane.get("tab_id") in selected_ids and pane.get("agent_status") in ACTIVE_AGENT_STATUSES
    ]
    if active:
        raise OrganizerError(
            f"The selected tabs contain {len(active)} working or blocked agent pane(s). Resolve them first. Nothing was changed."
        )
    unavailable = unavailable_agent_restores(captured)
    if unavailable:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"The selected tabs have {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "Resume or register the sessions first. Nothing was changed."
        )
    plans = plan_batch_tab_additions(snapshot, captured, args.session)
    if not plans:
        raise OrganizerError("Nothing to add: the only selected tab(s) have to stay open. Nothing was changed.")
    members = {plan["workspace_id"]: find_batch_member(manifest, args.batch, plan["workspace_id"]) for plan in plans}
    for plan in plans:
        member = members[plan["workspace_id"]]
        sources = restored_tab_sources(member["archive"]) if member else {}
        captured_ids = {str(tab.get("source_tab_id")) for tab in member["archive"].get("capture", {}).get("tabs", [])} if member else set()
        plan["replaces"] = {
            str(tab["source_tab_id"]): sources[str(tab["source_tab_id"])]
            for tab in plan["tabs"]
            if sources.get(str(tab["source_tab_id"])) in captured_ids
        }
    already = sorted(
        {
            str(tab.get("source_tab_id"))
            for member in members.values()
            if member
            for tab in member["archive"].get("capture", {}).get("tabs", [])
        }
        & selected_ids
    )
    if already:
        raise OrganizerError(f"The matching archive already contains tab(s): {', '.join(already)}. Nothing was changed.")
    warnings: list[str] = []
    for plan in plans:
        member = members[plan["workspace_id"]]
        archive = member["archive"] if member else {}
        reopened = archive.get("status") in {"restored", "resumed", "restore_partial"} or archive.get("layout_restore")
        replaced = set(plan["replaces"].values())
        leftover = [
            tab for tab in archive.get("capture", {}).get("tabs", []) if str(tab.get("source_tab_id")) not in replaced
        ]
        # Nothing is duplicated when every captured tab is replaced by its rebuilt copy.
        if reopened and leftover:
            warnings.append(
                f"{member['archive_id']} was restored or laid out. Merging resets it to archived. A selected tab that the "
                "earlier restore rebuilt replaces its captured original, and the other tabs are added. Captured tabs you "
                "did not select stay in the archive, so the next restore rebuilds them even if they are still open in the "
                "earlier workspace, and agents already resumed there resume again."
            )
    # A new group is confirmed with the session name, because its id is only chosen when the run executes.
    confirmation = session if creating else args.batch
    preview = {
        "batch_id": None if creating else args.batch,
        "creates_group": creating,
        "session": captured_session,
        "additions": [
            {
                "workspace_id": plan["workspace_id"],
                "workspace_label": plan["label"],
                "tabs": [
                    {
                        "tab_id": tab["source_tab_id"],
                        "label": tab["label"],
                        "pane_count": len(leaf_panes(tab["layout"].get("root"))),
                        "replaces_captured_tab": plan["replaces"].get(str(tab["source_tab_id"])),
                    }
                    for tab in plan["tabs"]
                ],
                "member_archive_id": members[plan["workspace_id"]]["archive_id"] if members[plan["workspace_id"]] else None,
                "action": "merge" if members[plan["workspace_id"]] else "new_member",
                "close_workspace": plan["close_workspace"],
                "kept_tab_id": plan["kept_tab_id"],
                "kept_reason": plan["kept_reason"],
            }
            for plan in plans
        ],
        "warnings": warnings,
        "processes_preserved": False,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            "Preview only. Execution captures these tab(s) into "
            + (f"a new archive group for session {session!r}" if creating else f"batch {args.batch}")
            + f", then closes them and stops their processes. Re-run with --execute --confirm {confirmation!r}."
        )
        for warning in warnings:
            print(f"Warning: {warning}")
        return
    require_execute_confirmation(args.execute, args.confirm, confirmation, "Add tabs to batch")
    if creating and group_for_session(session) is not None:
        raise OrganizerError(f"Session {session!r} got an archive group since the preview. Nothing was changed. Run the command again.")
    try:
        for plan in plans:
            outcome = apply_tab_addition(batch_path, manifest, args.batch, plan, members[plan["workspace_id"]], session)
            where = "merged into its earlier member" if outcome == "merged" else "as a new member"
            print(f"Added {len(plan['tabs'])} tab(s) from {plan['workspace_id']} ({plan['label']}) {where}.")
            if plan["kept_tab_id"]:
                reason = (
                    "this command runs inside the workspace" if plan["kept_reason"] == "running_inside" else "it is the only workspace"
                )
                print(f"Kept {plan['kept_tab_id']} open because {reason}.")
        retire_duplicate_tabs(batch_path, manifest, args.batch)
    except BaseException:
        # A run that stopped before adding anything must not leave an empty group it created behind.
        if creating and batch_path.exists() and not read_json(batch_path, {}).get("members"):
            batch_path.unlink(missing_ok=True)
        raise
    if creating:
        print(f"Created the archive group {args.batch} for session {session}.")
    print("The original processes were stopped. Restore the batch with restore-batch, or each archive on its own.")
    for warning in warnings:
        print(f"Warning: {warning}")


def archive_by_id(archive_id: str) -> tuple[Path, dict[str, Any]]:
    if not archive_id or Path(archive_id).name != archive_id:
        raise OrganizerError("Archive ID must be a single archive name, not a path.")
    path = ARCHIVE_DIR / f"{archive_id}.json"
    if not path.exists():
        raise OrganizerError(f"Archive {archive_id!r} was not found.")
    return path, read_json(path, {})


def archived_tab_by_id(archive: dict[str, Any], tab_id: str) -> dict[str, Any]:
    tabs = archive.get("capture", {}).get("tabs", [])
    tab = next((item for item in tabs if item.get("source_tab_id") == tab_id), None)
    if not isinstance(tab, dict):
        raise OrganizerError(f"Archive {archive.get('archive_id')!r} does not contain tab {tab_id!r}.")
    return tab


def delete_archived_tab(archive: dict[str, Any], tab_id: str) -> dict[str, Any]:
    """Remove one tab and all archive metadata that identifies its old panes."""
    tab = archived_tab_by_id(archive, tab_id)
    capture = archive.get("capture", {})
    tabs = capture.get("tabs", [])
    if not isinstance(tabs, list) or len(tabs) <= 1:
        raise OrganizerError("This is the archive's last tab. Delete the whole archive instead.")
    source_pane_ids = {
        str(pane_id)
        for pane in leaf_panes(tab.get("layout", {}).get("root"))
        if (pane_id := pane.get("pane_id"))
    }
    capture["tabs"] = [item for item in tabs if item.get("source_tab_id") != tab_id]
    archive["tab_restores"] = [
        item
        for item in archive.get("tab_restores", [])
        if isinstance(item, dict) and item.get("source_tab_id") != tab_id
    ]
    restore = archive.get("restore")
    if isinstance(restore, dict):
        restore["tabs"] = [
            item
            for item in restore.get("tabs", [])
            if isinstance(item, dict) and item.get("source_tab_id") != tab_id
        ]
        restore["agent_resume"] = [
            item
            for item in restore.get("agent_resume", [])
            if isinstance(item, dict) and str(item.get("source_pane_id")) not in source_pane_ids
        ]
        pane_map = restore.get("pane_map")
        if isinstance(pane_map, dict):
            restore["pane_map"] = {
                old_pane_id: new_pane_id
                for old_pane_id, new_pane_id in pane_map.items()
                if str(old_pane_id) not in source_pane_ids
            }
    archive["updated_at"] = now()
    return tab


def delete_archive_command(args: argparse.Namespace) -> None:
    archive_path, archive = archive_by_id(args.archive)
    if not args.execute:
        print(json.dumps(archive_summary(archive), indent=2))
        print(
            f"Preview only. Re-run with --execute --confirm {args.archive!r} to permanently delete this archive. "
            "This does not change any restored or active workspace."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.archive, "Delete archive")
    archive_path.unlink()
    prune_group_files()
    print(f"Deleted archive {args.archive}. No active or restored workspace was changed.")


def delete_archived_tab_command(args: argparse.Namespace) -> None:
    archive_path, archive = archive_by_id(args.archive)
    tab = archived_tab_by_id(archive, args.tab)
    if len(archive.get("capture", {}).get("tabs", [])) <= 1:
        raise OrganizerError("This is the archive's last tab. Delete the whole archive instead.")
    confirmation = f"{args.archive}:{args.tab}"
    preview = {
        "archive_id": args.archive,
        "source_tab_id": args.tab,
        "tab_label": tab.get("label") or args.tab,
        "pane_count": len(leaf_panes(tab.get("layout", {}).get("root"))),
        "remaining_tab_count": len(archive.get("capture", {}).get("tabs", [])) - 1,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            f"Preview only. Re-run with --execute --confirm {confirmation!r} to permanently delete this archived tab. "
            "This does not change any restored or active workspace."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, confirmation, "Delete archived tab")
    delete_archived_tab(archive, args.tab)
    write_json(archive_path, archive)
    print(f"Deleted archived tab {args.tab} from {args.archive}. No active or restored workspace was changed.")


def extract_workspace_id(result: dict[str, Any]) -> str:
    candidates: list[Any] = [result.get("workspace_id")]
    workspace = result.get("workspace")
    if isinstance(workspace, dict):
        candidates.append(workspace.get("id"))
        candidates.append(workspace.get("workspace_id"))
    for candidate in candidates:
        if candidate:
            return str(candidate)
    raise OrganizerError("Herdr did not return the created workspace ID.")


def extract_tab_id(result: dict[str, Any]) -> str:
    candidates: list[Any] = [result.get("tab_id")]
    tab = result.get("tab")
    if isinstance(tab, dict):
        candidates.extend([tab.get("id"), tab.get("tab_id")])
    root_pane = result.get("root_pane")
    if isinstance(root_pane, dict):
        candidates.append(root_pane.get("tab_id"))
    for candidate in candidates:
        if candidate:
            return str(candidate)
    raise OrganizerError("Herdr did not return the initial tab ID for the created workspace.")


def matching_pane_map(source_root: dict[str, Any] | None, target_root: dict[str, Any] | None) -> dict[str, str]:
    source = leaf_panes(source_root)
    target = leaf_panes(target_root)
    if len(source) != len(target):
        raise OrganizerError("Herdr restored a different number of panes than the archive contains.")
    result: dict[str, str] = {}
    for old, new in zip(source, target, strict=True):
        old_id = old.get("pane_id")
        new_id = new.get("pane_id")
        if old_id and new_id:
            result[str(old_id)] = str(new_id)
    return result


def first_cwd(capture: dict[str, Any]) -> str | None:
    for tab in capture.get("tabs", []):
        for pane in leaf_panes(tab.get("layout", {}).get("root")):
            if pane.get("cwd"):
                return str(pane["cwd"])
    return capture.get("workspace", {}).get("cwd")


def resume_agents(
    archive: dict[str, Any],
    pane_map: dict[str, str],
    session: str | None,
    live_sessions: dict[str, str] | None = None,
) -> list[dict[str, Any]]:
    return resume_captured_tabs(archive.get("capture", {}).get("tabs", []), pane_map, session, live_sessions)


def resume_captured_tabs(
    captured_tabs: list[dict[str, Any]],
    pane_map: dict[str, str],
    session: str | None,
    live_sessions: dict[str, str] | None = None,
) -> list[dict[str, Any]]:
    """`live_sessions` (restore paths only) maps agent session ids already running to their pane, so a restore never
    resumes a session a second time; a move rebuilds tabs whose originals are still running and passes nothing."""
    outcomes: list[dict[str, Any]] = []
    for tab in captured_tabs:
        for restore in tab.get("agent_restores", []):
            old_pane_id = restore.get("source_pane_id")
            new_pane_id = pane_map.get(str(old_pane_id))
            command = restore.get("resume_command")
            live_pane = (live_sessions or {}).get(str(restore.get("session_id")))
            if live_pane and is_trusted_restore(restore):
                outcomes.append(
                    {"source_pane_id": old_pane_id, "status": "skipped", "action": "already_live", "live_pane_id": live_pane}
                )
                continue
            if not is_trusted_restore(restore) or not command or not new_pane_id:
                outcomes.append({"source_pane_id": old_pane_id, "status": "skipped"})
                continue
            try:
                run_command(["pane", "run", new_pane_id, str(command)], session)
                outcomes.append(
                    {
                        "source_pane_id": old_pane_id,
                        "pane_id": new_pane_id,
                        "status": "sent",
                        "action": "resumed",
                    }
                )
            except OrganizerError as error:
                outcomes.append(
                    {"source_pane_id": old_pane_id, "pane_id": new_pane_id, "status": "failed", "error": str(error)}
                )
    return outcomes


def move_tabs_command(args: argparse.Namespace) -> None:
    snapshot = session_snapshot(args.session)
    destination = workspace_by_id(snapshot, args.to_workspace)
    captured_tabs = capture_selected_tabs(snapshot, args.tab, args.session)
    same_workspace = [tab["source_tab_id"] for tab in captured_tabs if tab["source_workspace_id"] == args.to_workspace]
    if same_workspace:
        raise OrganizerError(
            f"The destination {args.to_workspace} already contains selected tab(s): {', '.join(same_workspace)}. "
            "Use reorder-tab for tabs that stay in the same workspace."
        )
    problems = leader_destination_problems(destination.get("label"), captured_tabs)
    if problems:
        raise OrganizerError("Nothing was moved. " + "; ".join(problems) + ".")
    selected_ids = {tab["source_tab_id"] for tab in captured_tabs}
    active = [
        pane
        for pane in snapshot.get("panes", [])
        if pane.get("tab_id") in selected_ids and pane.get("agent_status") in ACTIVE_AGENT_STATUSES
    ]
    if active and not args.allow_active:
        raise OrganizerError(
            f"The selected tabs contain {len(active)} working or blocked agent pane(s). "
            "Resolve them first, or explicitly use --allow-active."
        )
    unavailable = unavailable_agent_restores(captured_tabs)
    if unavailable and not args.allow_unresumable_agents:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"The selected tabs contain {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "Do not move them. Resume or register the sessions first, or explicitly use --allow-unresumable-agents."
        )
    preview = {
        "destination_workspace_id": args.to_workspace,
        "destination_label": destination.get("label") or args.to_workspace,
        "tabs": [
            {
                "tab_id": tab["source_tab_id"],
                "label": tab["label"],
                "source_workspace_id": tab["source_workspace_id"],
                "pane_count": len(leaf_panes(tab["layout"].get("root"))),
            }
            for tab in captured_tabs
        ],
        "active_agent_panes": len(active),
        "processes_preserved": False,
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        print(
            "Preview only. Execution rebuilds the selected tabs in the destination, then closes the originals. "
            f"Re-run with --execute --confirm {args.to_workspace!r}."
        )
        return

    require_execute_confirmation(args.execute, args.confirm, args.to_workspace, "Move selected tabs")
    operation_id = move_id_for(args.to_workspace)
    move_path = MOVE_DIR / f"{operation_id}.json"
    move_record = {
        "version": 1,
        "operation_id": operation_id,
        "status": "prepared",
        "created_at": now(),
        "herdr_session": args.session,
        "destination_workspace_id": args.to_workspace,
        "source_tabs": captured_tabs,
        "destination_tabs": [],
        "pane_map": {},
        "resume_outcomes": [],
    }
    write_json(move_path, move_record)
    created_tabs: list[dict[str, Any]] = []
    pane_map: dict[str, str] = {}
    try:
        for tab in captured_tabs:
            applied = socket_call(
                args.session,
                "layout.apply",
                {
                    "workspace_id": args.to_workspace,
                    "tab_label": tab["label"],
                    "focus": False,
                    "root": tab["layout"].get("root"),
                },
            )
            new_layout = applied.get("layout")
            if not isinstance(new_layout, dict):
                raise OrganizerError(f"Herdr did not return the rebuilt layout for {tab['label']!r}.")
            pane_map.update(matching_pane_map(tab["layout"].get("root"), new_layout.get("root")))
            note_pane_moves(pane_map)
            created_tabs.append({"source_tab_id": tab["source_tab_id"], "tab_id": new_layout.get("tab_id")})
            move_record["destination_tabs"] = created_tabs
            move_record["pane_map"] = pane_map
            write_json(move_path, move_record)
    except OrganizerError as error:
        created = ", ".join(str(tab.get("tab_id")) for tab in created_tabs) or "none"
        move_record["status"] = "layout_partial"
        move_record["error"] = str(error)
        write_json(move_path, move_record)
        raise OrganizerError(
            f"Move stopped before closing any source tabs. Rebuilt destination tab(s): {created}. {error}"
        ) from error

    closed: list[str] = []
    try:
        for tab in captured_tabs:
            run_json(["tab", "close", tab["source_tab_id"]], args.session)
            closed.append(tab["source_tab_id"])
            move_record["closed_source_tabs"] = closed
            write_json(move_path, move_record)
    except OrganizerError as error:
        move_record["status"] = "close_partial"
        move_record["error"] = str(error)
        write_json(move_path, move_record)
        raise OrganizerError(
            f"Destination tabs were rebuilt, but only these source tabs were closed: {', '.join(closed) or 'none'}. "
            f"Do not retry blindly. {error}"
        ) from error
    move_record["status"] = "sources_closed"
    write_json(move_path, move_record)
    if args.resume_agents:
        outcomes = resume_captured_tabs(captured_tabs, pane_map, args.session)
        move_record["resume_outcomes"] = outcomes
        failed = [outcome for outcome in outcomes if outcome.get("status") == "failed"]
        move_record["status"] = "resume_partial" if failed else "completed"
        move_record["completed_at"] = now()
        write_json(move_path, move_record)
        if failed:
            raise OrganizerError(
                f"Tabs moved, but one or more agent resumes failed. Review and retry with resume-move --move {operation_id}."
            )
    else:
        move_record["status"] = "completed_without_resume"
        move_record["completed_at"] = now()
        write_json(move_path, move_record)
    print(f"Moved {len(captured_tabs)} tab(s) into workspace {args.to_workspace}.")
    print("The original tabs were closed and their processes stopped. The destination contains fresh panes.")
    if args.resume_agents:
        resumed = sum(outcome.get("action") == "resumed" for outcome in outcomes)
        print(f"Resumed {resumed} verified agent session(s). Recovery record: {operation_id}.")


def resume_move_command(args: argparse.Namespace) -> None:
    move_path = MOVE_DIR / f"{args.move}.json"
    if not move_path.exists():
        raise OrganizerError(f"Move recovery record {args.move!r} was not found.")
    move = read_json(move_path, {})
    if move.get("status") not in {"sources_closed", "resume_partial", "completed", "completed_without_resume"}:
        raise OrganizerError(f"Move {args.move!r} is in {move.get('status')!r} state and cannot resume agents yet.")
    source_tabs = move.get("source_tabs", [])
    resumable = sum(
        is_trusted_restore(item)
        for tab in source_tabs
        for item in tab.get("agent_restores", [])
    )
    if not args.execute:
        print(f"Move {args.move} has {resumable} supported agent session(s) available to resume.")
        print(f"Preview only. Re-run with --execute --confirm {args.move!r} to send resume commands.")
        return
    require_execute_confirmation(args.execute, args.confirm, args.move, "Resume moved agents")
    outcomes = resume_captured_tabs(source_tabs, move.get("pane_map", {}), args.session)
    move["resume_outcomes"] = outcomes
    failures = [outcome for outcome in outcomes if outcome.get("status") == "failed"]
    move["status"] = "resume_partial" if failures else "completed"
    move["resumed_at"] = now()
    write_json(move_path, move)
    if failures:
        raise OrganizerError("One or more moved-agent resume commands failed. The recovery record was retained.")
    print(f"Resumed {sum(outcome.get('status') == 'sent' for outcome in outcomes)} moved agent session(s).")


def restore_tabs_command(args: argparse.Namespace) -> None:
    """Restore archived tabs into a live workspace. A restored tab leaves the archive, and an archive that has no tab left leaves its group."""
    try:
        restore_archived_tabs(args)
    finally:
        if args.execute:
            try:
                prune_group_files()
            except (OrganizerError, OSError) as error:
                print(f"Note: the archive group was not updated: {error}")


def open_move(archive: dict[str, Any]) -> dict[str, Any] | None:
    """The export record of an archive whose move is not finished: exported, not marked, and not restored since."""
    moved = archive.get("transfer")
    if archive.get("status") == "archived" and isinstance(moved, dict) and moved.get("state") == "exported":
        return moved
    return None


def restore_archived_tabs(args: argparse.Namespace) -> None:
    archive_path, archive = archive_by_id(args.archive)
    status = archive.get("status")
    if status not in {"archived", "restored", "resumed", "restore_partial"}:
        raise OrganizerError(f"Archive {args.archive!r} is in {status!r} state and cannot restore tabs.")
    moved = open_move(archive)
    if moved:
        raise OrganizerError(
            f"Archive {args.archive!r} was exported to {moved.get('to')} and the move is not finished. "
            "Restoring its tabs here could run one session on two machines. Finish it with 'transfer mark', "
            "or cancel the move with 'restore --force --resume-agents' of the whole archive."
        )
    snapshot = session_snapshot(args.session)
    destination = workspace_by_id(snapshot, args.to_workspace)
    selected_ids = list(args.tab)
    if len(set(selected_ids)) != len(selected_ids):
        raise OrganizerError("Each --tab value must be unique.")
    selected_tabs = [archived_tab_by_id(archive, tab_id) for tab_id in selected_ids]
    # A snapshot tab may already be open in the destination because Herdr brought it back after a restart. Such a tab
    # is adopted, not rebuilt, and it is no leader-convention problem: it is the one tab, not a second.
    # The pairing runs over every captured tab of the archive, not only the selected ones, so a live tab that belongs to
    # a tab left behind is never taken for a selected one. Only the selected tabs' pairs are used.
    twins: dict[str, dict[str, Any]] = {}
    not_adopted: list[str] = []
    if archive.get("snapshot") and not args.force:
        captured = archive.get("capture", {}).get("tabs", [])
        pairs, refused = pair_live_twins(snapshot, args.to_workspace, captured, args.session)
        for index, twin in pairs.items():
            if str(captured[index].get("source_tab_id")) in selected_ids:
                twins[str(captured[index].get("source_tab_id"))] = twin
        # An open tab with the same label that is not proven to be the captured one is left alone and the tab is rebuilt.
        not_adopted = [
            f"Tab {captured[index].get('label')!r} ({captured[index].get('source_tab_id')}) was not adopted from an open tab "
            f"with the same label: {reason}. It is rebuilt instead."
            for index, reason in sorted(refused.items())
            if str(captured[index].get("source_tab_id")) in selected_ids
        ]
    require_leader_restore_ok(
        snapshot, destination.get("label"), [tab for tab_id, tab in zip(selected_ids, selected_tabs, strict=True) if tab_id not in twins], True
    )
    live_sessions = live_agent_sessions(snapshot)
    unavailable = unavailable_agent_restores(selected_tabs)
    preview = {
        "archive_id": args.archive,
        "destination_workspace_id": args.to_workspace,
        "destination_label": destination.get("label") or args.to_workspace,
        "tabs": [
            {
                "source_tab_id": tab_id,
                "tab_label": tab.get("label"),
                "pane_count": len(leaf_panes(tab.get("layout", {}).get("root"))),
                "resumable_agent_count": sum(is_trusted_restore(item) for item in tab.get("agent_restores", [])),
                "already_open_tab_id": twins[tab_id]["tab_id"] if tab_id in twins else None,
            }
            for tab_id, tab in zip(selected_ids, selected_tabs, strict=True)
        ],
        "unresumable_agent_count": len(unavailable),
    }
    if not args.execute:
        print(json.dumps(preview, indent=2))
        for note in not_adopted:
            print(note)
        print(
            f"Preview only. Re-run with --execute --confirm {args.archive!r} to restore {len(selected_tabs)} archived tab(s) into {args.to_workspace}."
        )
        return
    require_execute_confirmation(args.execute, args.confirm, args.archive, "Restore archived tabs")
    for note in not_adopted:
        print(note)
    if unavailable and not args.allow_unresumable_agents:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"The selected archived tabs have {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "Nothing was restored. Use --allow-unresumable-agents only if restoring the layouts without their agent sessions is acceptable."
        )
    operations = [
        {
            "operation_id": f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-restore-{tab_id}-to-{args.to_workspace}",
            "source_tab_id": tab_id,
            "destination_workspace_id": args.to_workspace,
            "started_at": now(),
            "status": "prepared",
        }
        for tab_id in selected_ids
    ]
    archive.setdefault("tab_restores", []).extend(operations)
    write_json(archive_path, archive)
    all_outcomes: list[dict[str, Any]] = []
    for tab, operation in zip(selected_tabs, operations, strict=True):
        try:
            twin = twins.get(str(operation["source_tab_id"]))
            if twin:
                layout = {"tab_id": twin["tab_id"]}
                # A pane that already shows an agent is left alone, whatever Herdr restored there.
                busy = {
                    str(pane.get("pane_id"))
                    for pane in snapshot.get("panes", [])
                    if str(pane.get("tab_id")) == twin["tab_id"] and live_agent_running(pane)
                }
                pane_map = {old: new for old, new in twin["pane_map"].items() if new not in busy}
                operation["adopted_native_tab"] = True
            else:
                applied = socket_call(
                    args.session,
                    "layout.apply",
                    {
                        "workspace_id": args.to_workspace,
                        "tab_label": tab.get("label"),
                        "focus": False,
                        "root": tab.get("layout", {}).get("root"),
                    },
                )
                layout = applied.get("layout")
                if not isinstance(layout, dict):
                    raise OrganizerError(f"Herdr did not return the rebuilt layout for {tab.get('label')!r}.")
                pane_map = matching_pane_map(tab.get("layout", {}).get("root"), layout.get("root"))
            note_pane_moves(pane_map)
            outcomes = resume_captured_tabs([tab], pane_map, args.session, live_sessions) if args.resume_agents else []
            failures = [outcome for outcome in outcomes if outcome.get("status") == "failed"]
            operation.update(
                {
                    "destination_tab_id": layout.get("tab_id"),
                    "pane_map": pane_map,
                    "agent_resume": outcomes,
                    "status": "resume_partial" if failures else "completed",
                    "completed_at": now(),
                }
            )
            all_outcomes.extend(outcomes)
            if not failures:
                # The tab is live now, so it is no longer an archived session. Nothing about it is kept that could
                # make a later archive of it merge back into this archive: that archive starts fresh.
                operation["tab_label"] = tab.get("label")
                archive["capture"]["tabs"] = [
                    item for item in archive["capture"].get("tabs", []) if item.get("source_tab_id") != operation["source_tab_id"]
                ]
                archive["updated_at"] = now()
        except OrganizerError as error:
            operation["status"] = "failed"
            operation["error"] = str(error)
            operation["failed_at"] = now()
            write_json(archive_path, archive)
            raise OrganizerError(
                f"Some archived tabs may already have been restored. The recovery records were retained: {error}"
            ) from error
        write_json(archive_path, archive)
    if not archive.get("capture", {}).get("tabs"):
        # Every tab went back to a live workspace. The archive is spent and leaves its group. It records no workspace
        # link, so archiving one of those tabs again makes a new archive instead of reopening this one.
        if archive.get("status") not in RESTORED_STATUSES:
            archive["status"] = "restored"
            archive["restored_at"] = now()
            archive["restore"] = {"tab_by_tab": True}
        write_json(archive_path, archive)
    if any(outcome.get("status") == "failed" for outcome in all_outcomes):
        raise OrganizerError("Archived tabs were restored, but one or more agent resumes failed. The recovery records were retained.")
    resumed = sum(outcome.get("action") == "resumed" for outcome in all_outcomes)
    print(f"Restored {len(selected_tabs)} archived tab(s) into workspace {args.to_workspace}.")
    if twins:
        print(f"{len(twins)} of them were already open, so they were adopted and not rebuilt.")
    print("They left the archive. Archiving one of them again starts a new archive." + (" The archive has no tab left, so it left its group." if not archive.get("capture", {}).get("tabs") else ""))
    print(f"Resumed {resumed} verified agent session(s).")


def restore_tab_command(args: argparse.Namespace) -> None:
    args.tab = [args.tab]
    restore_tabs_command(args)


def live_agent_running(pane: dict[str, Any]) -> bool:
    """A pane that already shows an agent must never get a resume command typed into it."""
    return bool(pane.get("agent")) or pane.get("agent_status") not in (None, "", "unknown")


def layout_copy_of(archive: dict[str, Any], session: str | None) -> dict[str, Any] | None:
    """The open workspace from an earlier layout-only restore of this archive, with its pane map.

    A copy counts only when Herdr still lists the recorded workspace and it is exactly what the restore built: the same
    tabs, the same layout shape as the capture and, when the restore recorded them, the same pane ids. Nothing is
    trusted from the record alone, so a closed, rebuilt, rearranged or partly replaced workspace is never adopted and a
    resume command is never typed into a shell that is not the captured one.
    """
    layout = archive.get("layout_restore")
    workspace_id = layout.get("workspace_id") if isinstance(layout, dict) else None
    if not workspace_id:
        return None
    captured_tabs = archive.get("capture", {}).get("tabs", [])
    try:
        snapshot = session_snapshot(session)
        if not any(item.get("workspace_id") == workspace_id for item in snapshot.get("workspaces", [])):
            return None
        live_tabs = tabs_for_workspace(snapshot, workspace_id)
        if not captured_tabs or len(live_tabs) != len(captured_tabs):
            return None
        recorded = {
            str(item.get("source_tab_id")): item for item in layout.get("tabs", []) if isinstance(item, dict)
        }
        live_ids = {str(tab.get("tab_id")) for tab in live_tabs}
        pane_map: dict[str, str] = {}
        tab_ids: list[str] = []
        for captured in captured_tabs:
            record = recorded.get(str(captured.get("source_tab_id")))
            tab_id = str(record.get("tab_id")) if record else ""
            if tab_id not in live_ids or tab_id in tab_ids:
                return None
            exported = socket_call(session, "layout.export", {"tab_id": tab_id}).get("layout")
            if not isinstance(exported, dict):
                return None
            captured_root = captured.get("layout", {}).get("root")
            live_root = exported.get("root")
            if layout_topology(live_root) != layout_topology(captured_root):
                return None
            if record.get("topology") is not None and record["topology"] != layout_topology(live_root):
                return None
            # Records made before pane ids were kept have nothing more to compare, so they adopt on the shape alone.
            if record.get("pane_ids") is not None and record["pane_ids"] != leaf_pane_ids(live_root):
                return None
            pane_map.update(matching_pane_map(captured_root, live_root))
            tab_ids.append(tab_id)
        busy = {
            str(pane.get("pane_id"))
            for pane in snapshot.get("panes", [])
            if pane.get("tab_id") in tab_ids and live_agent_running(pane)
        }
    except OrganizerError:
        return None
    return {"workspace_id": str(workspace_id), "tab_ids": tab_ids, "pane_map": pane_map, "busy": busy}


def twin_agent_fit(
    snapshot: dict[str, Any], pane_map: dict[str, str], captured_tab: dict[str, Any], pane_sessions: dict[str, str]
) -> int | None:
    """How well a live tab fits a captured tab's agents: None when a pane of it runs an agent that is not the captured
    session (a fresh agent Herdr relaunched, or another session), else the number of captured sessions running there.
    """
    panes = {str(pane.get("pane_id")): pane for pane in snapshot.get("panes", [])}
    fit = 0
    for restore in captured_tab.get("agent_restores", []):
        if not restore.get("session_id"):
            continue
        new_pane_id = pane_map.get(str(restore.get("source_pane_id")))
        pane = panes.get(str(new_pane_id))
        if pane is None or not live_agent_running(pane):
            continue
        if pane_sessions.get(str(new_pane_id)) != str(restore["session_id"]):
            return None
        fit += 1
    return fit


def twin_problem(
    snapshot: dict[str, Any],
    pane_map: dict[str, str],
    captured_tab: dict[str, Any],
    live_root: dict[str, Any] | None,
    session: str | None,
) -> str | None:
    """Why a live tab with the captured tab's label and shape is still not the tab Herdr brought back, or None.

    A label and a shape are not evidence: Herdr's default tab label is `1`, and a shell is a shell. The tab is a twin
    only when every pane is in the captured pane's folder, and every pane that is going to be typed a resume command
    is at a plain shell prompt, so nothing running there (an editor, a dev server) gets the text. A folder that is
    missing on either side cannot be compared, so it is no evidence either. A pane that already runs the captured
    session is the exception: nothing is typed into it and its session identifies it, so its folder is not compared.
    """
    live_leaves = {str(leaf.get("pane_id")): leaf for leaf in leaf_panes(live_root)}
    running = {pane_id: session_id for session_id, pane_id in live_agent_sessions(snapshot).items()}
    captured_sessions = {
        pane_map[str(restore.get("source_pane_id"))]: str(restore["session_id"])
        for restore in captured_tab.get("agent_restores", [])
        if restore.get("session_id") and str(restore.get("source_pane_id")) in pane_map
    }
    for captured_leaf in leaf_panes(captured_tab.get("layout", {}).get("root")):
        live_leaf = live_leaves.get(pane_map.get(str(captured_leaf.get("pane_id")), ""), {})
        # A pane that runs the captured session is the captured pane. The folder it started in proves nothing more: an
        # agent moves into its own worktree after the capture, and refusing it here would leave the whole member unrestored.
        if running.get(str(live_leaf.get("pane_id"))) and running.get(str(live_leaf.get("pane_id"))) == captured_sessions.get(str(live_leaf.get("pane_id"))):
            continue
        captured_folder = clean_folder(captured_leaf.get("cwd"))
        live_folder = clean_folder(live_leaf.get("cwd"))
        if not captured_folder or not live_folder:
            return f"the folder of its pane {live_leaf.get('pane_id')} cannot be compared with the captured one"
        if os.path.normpath(captured_folder) != os.path.normpath(live_folder):
            return f"its pane {live_leaf.get('pane_id')} is in another folder than the captured pane"
    panes = {str(pane.get("pane_id")): pane for pane in snapshot.get("panes", [])}
    for restore in captured_tab.get("agent_restores", []):
        new_pane_id = pane_map.get(str(restore.get("source_pane_id")))
        pane = panes.get(str(new_pane_id))
        if pane is None or not is_trusted_restore(restore) or not restore.get("resume_command"):
            continue
        # An agent that runs the captured session is skipped, not typed into. twin_agent_fit settled whose it is.
        if not live_agent_running(pane) and not pane_is_shell_prompt(str(new_pane_id), session):
            return f"its pane {new_pane_id} is not at a plain shell prompt, something is running there"
    return None


def pair_live_twins(
    snapshot: dict[str, Any], workspace_id: str, captured_tabs: list[dict[str, Any]], session: str | None
) -> tuple[dict[int, dict[str, Any]], dict[int, str]]:
    """Pair the captured tabs with the live tabs of this workspace that they were brought back as.

    A twin has the same label and the same layout shape, and `twin_problem` finds nothing against it (same folders,
    a plain shell prompt wherever a resume would be typed). Ids alone never decide, because Herdr hands closed ids out
    again. A live tab whose pane runs an agent other than the captured session is no twin: adopting it would drop the
    captured session without resuming it. A tab with agents takes the live tab that runs its own session first, and each
    live tab pairs with one captured tab only. Returns the pairs by captured-tab index, and for the indexes whose
    look-alike live tabs are all refused the reason.
    """
    pane_sessions = {pane_id: session_id for session_id, pane_id in live_agent_sessions(snapshot).items()}
    exports: dict[str, Any] = {}
    candidates: list[list[dict[str, Any]]] = []
    refused: dict[int, str] = {}
    for index, captured_tab in enumerate(captured_tabs):
        captured_root = captured_tab.get("layout", {}).get("root")
        found: list[dict[str, Any]] = []
        reason = ""
        for live in tabs_for_workspace(snapshot, workspace_id):
            tab_id = str(live.get("tab_id"))
            if str(live.get("label") or "") != str(captured_tab.get("label") or ""):
                continue
            if tab_id not in exports:
                exported = socket_call(session, "layout.export", {"tab_id": tab_id}).get("layout")
                exports[tab_id] = exported.get("root") if isinstance(exported, dict) else None
            if layout_topology(exports[tab_id]) != layout_topology(captured_root):
                continue
            pane_map = matching_pane_map(captured_root, exports[tab_id])
            fit = twin_agent_fit(snapshot, pane_map, captured_tab, pane_sessions)
            problem = "it runs another agent session" if fit is None else twin_problem(snapshot, pane_map, captured_tab, exports[tab_id], session)
            if problem is None:
                found.append({"tab_id": tab_id, "pane_map": pane_map, "fit": fit})
            else:
                reason = reason or problem
        candidates.append(found)
        if reason and not found:
            refused[index] = reason
    pairs: dict[int, dict[str, Any]] = {}
    taken: set[str] = set()
    for index in sorted(range(len(captured_tabs)), key=lambda item: (not tab_session_ids(captured_tabs[item]), item)):
        free = [twin for twin in candidates[index] if twin["tab_id"] not in taken]
        if not free:
            continue
        best = max(free, key=lambda twin: twin["fit"])
        taken.add(best["tab_id"])
        pairs[index] = {"tab_id": best["tab_id"], "pane_map": best["pane_map"]}
    return pairs, {index: reason for index, reason in refused.items() if index not in pairs}


def native_workspace_copy(archive: dict[str, Any], snapshot: dict[str, Any], session: str | None) -> dict[str, Any] | None:
    """For a snapshot archive: has Herdr already brought this workspace back by itself?

    `{"state": "match", "copy": ...}` when exactly one open workspace has the archive's label and a live twin of every
    captured tab; the copy has the same shape `layout_copy_of` returns, so the layout-copy path adopts it. A workspace
    that is only partly back, more than one look-alike, or agent sessions of the archive running somewhere else give
    `{"state": "partial", "reason": ...}`: nothing is rebuilt then, because a rebuild would duplicate what is open.
    None when nothing of it is open.
    """
    capture = archive.get("capture", {})
    captured_tabs = capture.get("tabs", [])
    if not captured_tabs:
        return None
    label = str(leader_archive_workspace_label(capture) or "")
    running = set().union(*(tab_session_ids(tab) for tab in captured_tabs)) & set(live_agent_sessions(snapshot))
    complete: list[dict[str, Any]] = []
    missing_by_workspace: dict[str, list[str]] = {}
    try:
        for workspace in snapshot.get("workspaces", []):
            if str(workspace.get("label") or "") != label:
                continue
            workspace_id = str(workspace.get("workspace_id"))
            pairs, refused = pair_live_twins(snapshot, workspace_id, captured_tabs, session)
            missing = [
                str(tab.get("label")) + (f" (open, but {refused[index]})" if index in refused else "")
                for index, tab in enumerate(captured_tabs)
                if index not in pairs
            ]
            if missing:
                missing_by_workspace[workspace_id] = missing
                continue
            taken = {twin["tab_id"] for twin in pairs.values()}
            pane_map = {old: new for twin in pairs.values() for old, new in twin["pane_map"].items()}
            busy = {
                str(pane.get("pane_id"))
                for pane in snapshot.get("panes", [])
                if str(pane.get("tab_id")) in taken and live_agent_running(pane)
            }
            complete.append({"workspace_id": workspace_id, "tab_ids": sorted(taken), "pane_map": pane_map, "busy": busy})
    except OrganizerError as error:
        return {"state": "partial", "reason": f"the open workspaces could not be inspected ({error})"}
    if len(complete) == 1:
        return {"state": "match", "copy": complete[0]}
    if len(complete) > 1:
        return {"state": "partial", "reason": "more than one open workspace looks like it: " + ", ".join(item["workspace_id"] for item in complete)}
    if missing_by_workspace:
        return {
            "state": "partial",
            "reason": "; ".join(
                f"workspace {workspace_id} is open without tab(s) {', '.join(labels)}"
                for workspace_id, labels in missing_by_workspace.items()
            ),
        }
    if running:
        return {"state": "partial", "reason": f"{len(running)} of its agent session(s) already run in other open workspaces"}
    return None


def restore_outcome_counts(outcomes: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], int]:
    failures = [outcome for outcome in outcomes if outcome.get("status") == "failed"]
    return failures, sum(outcome.get("status") == "sent" for outcome in outcomes)


def restore_into_layout_copy(
    archive_path: Path,
    archive: dict[str, Any],
    copy: dict[str, Any],
    args: argparse.Namespace,
    live_sessions: dict[str, str] | None = None,
    native: bool = False,
) -> str:
    """Resume agents inside the workspace an earlier layout-only restore left open, instead of making another one.

    With `native` the open workspace is one Herdr brought back by itself after a restart (a snapshot member).
    """
    record: dict[str, Any] = {
        "workspace_id": copy["workspace_id"],
        "started_at": now(),
        "tabs": [{"tab_id": tab_id} for tab_id in copy["tab_ids"]],
        "agent_resume": [],
        "adopted_native_workspace" if native else "adopted_layout_copy": True,
    }
    archive["status"] = "restore_partial"
    archive["restore"] = record
    write_json(archive_path, archive)
    busy_sources = {old for old, new in copy["pane_map"].items() if new in copy["busy"]}
    pane_map = {old: new for old, new in copy["pane_map"].items() if old not in busy_sources}
    note_pane_moves(copy["pane_map"])
    try:
        outcomes = resume_agents(archive, pane_map, args.session, live_sessions)
        for outcome in outcomes:
            if outcome.get("status") == "skipped" and outcome.get("source_pane_id") in busy_sources:
                outcome["reason"] = "agent_running"
        record["agent_resume"] = outcomes
        failures, sent = restore_outcome_counts(outcomes)
        archive["status"] = "restore_partial" if failures else "resumed" if sent else "restored"
        record["completed_at"] = now()
        write_json(archive_path, archive)
    except BaseException as error:
        record["error"] = str(error) if isinstance(error, OrganizerError) else "Interrupted before the resume finished."
        record["failed_at"] = now()
        write_json(archive_path, archive)
        raise
    print(f"Restored archive {args.archive} by resuming its agents in the open workspace {copy['workspace_id']}. No new workspace was made.")
    if native:
        print("The workspace was already open, so nothing was rebuilt.")
    print(f"Resumed {sum(outcome.get('action') == 'resumed' for outcome in outcomes)} verified agent session(s).")
    skipped_running = sum(outcome.get("reason") == "agent_running" for outcome in outcomes)
    if skipped_running:
        print(f"Left {skipped_running} pane(s) alone because an agent is already running there.")
    if failures:
        print(f"{len(failures)} resume command(s) failed. The archive stays restore_partial. Run the command again to retry them.")
    return "adopted"


def restore_into_new_workspace(
    archive_path: Path, archive: dict[str, Any], args: argparse.Namespace, live_sessions: dict[str, str] | None = None
) -> str:
    """Create a workspace from the archive. Only a restore that also resumes agents marks the archive restored."""
    capture = archive.get("capture", {})
    workspace = capture.get("workspace", {})
    resuming = bool(args.resume_agents)
    cwd = first_cwd(capture)
    command = ["workspace", "create", "--label", str(leader_archive_workspace_label(capture) or "Restored workspace")]
    if cwd:
        command.extend(["--cwd", cwd])
    created = result_of(run_json(command, args.session))
    workspace_id = extract_workspace_id(created)
    initial_tab_id = extract_tab_id(created)
    record: dict[str, Any] = {"workspace_id": workspace_id, "started_at": now(), "tabs": [], "agent_resume": []}
    if resuming:
        archive["status"] = "restore_partial"
        archive["restore"] = record
    else:
        # A layout-only restore never counts as a restore: the archive stays archived and keeps its restore commands.
        archive["layout_restore"] = record
    write_json(archive_path, archive)

    pane_map: dict[str, str] = {}
    try:
        for position, tab in enumerate(capture.get("tabs", [])):
            layout = tab.get("layout", {})
            params = {"tab_label": tab.get("label"), "focus": False, "root": layout.get("root")}
            if position == 0:
                params["tab_id"] = initial_tab_id
            else:
                params["workspace_id"] = workspace_id
            applied = socket_call(
                args.session,
                "layout.apply",
                params,
            )
            new_layout = applied.get("layout")
            if not isinstance(new_layout, dict):
                raise OrganizerError(f"Herdr did not return the rebuilt layout for {tab.get('label')!r}.")
            pane_map.update(matching_pane_map(layout.get("root"), new_layout.get("root")))
            note_pane_moves(pane_map)
            record["tabs"].append(
                {
                    "source_tab_id": tab.get("source_tab_id"),
                    "tab_id": new_layout.get("tab_id"),
                    "pane_ids": leaf_pane_ids(new_layout.get("root")),
                    "topology": layout_topology(new_layout.get("root")),
                }
            )
            write_json(archive_path, archive)
        if workspace.get("focused"):
            run_json(["workspace", "focus", workspace_id], args.session)
        if resuming:
            record["agent_resume"] = resume_agents(archive, pane_map, args.session, live_sessions)
            failures, sent = restore_outcome_counts(record["agent_resume"])
            archive["status"] = "restore_partial" if failures else "resumed" if sent else "restored"
        elif archive.get("status") == "restore_partial":
            archive["status"] = "archived"
        record["completed_at"] = now()
        write_json(archive_path, archive)
    except BaseException as error:
        record["error"] = str(error) if isinstance(error, OrganizerError) else "Interrupted before the restore finished."
        record["failed_at"] = now()
        write_json(archive_path, archive)
        raise
    if resuming:
        print(f"Restored archive {args.archive} into workspace {workspace_id}.")
        resumed = sum(outcome.get("action") == "resumed" for outcome in record["agent_resume"])
        print(f"Resumed {resumed} verified agent session(s).")
        return "created"
    print(f"Laid out archive {args.archive} as workspace {workspace_id} with fresh shells.")
    print(
        "The archive stays archived, so its restore commands are kept. Run restore --resume-agents to resume the agents "
        "in this workspace."
    )
    return "laid_out"


def restore_command(args: argparse.Namespace) -> str:
    """Restore one archive. Once it is restored it leaves its archive group, whatever the outcome of the rest of the run."""
    try:
        return restore_archive(args)
    finally:
        if args.execute:
            try:
                prune_group_files()
            except (OrganizerError, OSError) as error:
                print(f"Note: the archive group was not updated: {error}")


def restore_archive(args: argparse.Namespace) -> str:
    archive_path, archive = archive_by_id(args.archive)
    status = archive.get("status")
    if status == "transferred":
        moved = archive.get("transfer") if isinstance(archive.get("transfer"), dict) else {}
        if not args.force:
            raise OrganizerError(
                f"Archive {args.archive!r} was moved to {moved.get('to')} at {moved.get('at')}, so its sessions belong there. "
                "Restoring it here would run one session on two machines. Use --force only if you intend that."
            )
    elif status not in {"archived", "restored", "resumed", "restore_partial"}:
        raise OrganizerError(f"Archive {args.archive!r} is in {status!r} state and cannot be restored.")
    elif (moved := open_move(archive)) and not args.force:
        raise OrganizerError(
            f"Archive {args.archive!r} was exported to {moved.get('to')} and the move is not finished. "
            "Restoring it here could run one session on two machines. Finish it with 'transfer mark', or cancel the move with 'restore --force --resume-agents'."
        )
    if status in {"restored", "resumed"} and not args.force:
        raise OrganizerError("This archive was already restored. Use --force only if you intentionally want another copy.")
    capture = archive.get("capture", {})
    unavailable = unavailable_agent_restores(capture.get("tabs", []))
    live_snapshot = session_snapshot(args.session)
    leader_problems = leader_restore_problems(
        live_snapshot, leader_archive_workspace_label(capture), capture.get("tabs", []), False
    )
    # A snapshot member was captured while its workspace was open, so Herdr may have brought it back by itself.
    native = native_workspace_copy(archive, live_snapshot, args.session) if archive.get("snapshot") and not args.force else None
    if not args.execute:
        print(json.dumps(archive_summary(archive), indent=2))
        if native and native["state"] == "match":
            print(f"Herdr already has this workspace open as {native['copy']['workspace_id']}. Nothing would be rebuilt.")
        elif native:
            print(f"Herdr already restored part of this workspace ({native['reason']}). Nothing would be restored; use --force for another copy.")
        elif leader_problems and not (not args.force and layout_copy_of(archive, args.session)):
            print("Blocked by the leader convention: " + "; ".join(leader_problems) + ".")
        print(
            f"Preview only. Re-run with --execute --confirm {args.archive!r} to restore. "
            "Without --resume-agents only the layout is rebuilt and the archive stays archived. With --resume-agents "
            "the agents are resumed in the workspace an earlier layout-only restore left open, or in a new workspace."
        )
        return "preview"

    require_execute_confirmation(args.execute, args.confirm, args.archive, "Restore")
    if args.resume_agents and unavailable and not args.allow_unresumable_agents:
        pane_ids = ", ".join(str(item.get("source_pane_id")) for item in unavailable)
        raise OrganizerError(
            f"Archive {args.archive!r} has {len(unavailable)} agent pane(s) without a verified resumable session: {pane_ids}. "
            "It was not restored. Use --allow-unresumable-agents only if restoring the layout without its agent sessions is acceptable."
        )
    copy = None if args.force else layout_copy_of(archive, args.session)
    adopted_native = False
    if not copy and native:
        if native["state"] != "match":
            print(
                f"Archive {args.archive} was left alone: Herdr already restored part of it ({native['reason']}). "
                "Restore the missing tabs with restore-tab, or add --force for another copy."
            )
            if getattr(args, "settle_left_alone", False):
                mark_snapshot_left_alone(args.archive, f"Herdr already restored part of it ({native['reason']})")
            return "native_partial"
        copy, adopted_native = native["copy"], True
    if not copy:
        require_leader_restore_ok(live_snapshot, leader_archive_workspace_label(capture), capture.get("tabs", []), False)
    if copy and not args.resume_agents:
        where = "is already open as" if adopted_native else "already has its layout open as"
        print(
            f"Archive {args.archive} {where} workspace {copy['workspace_id']}. Nothing was created. "
            "Run restore --resume-agents to resume the agents there, or add --force for another copy."
        )
        return "already_laid_out"
    # A batch restore also passes the sessions its earlier members resumed, which the live list may not show yet.
    live_sessions = {**getattr(args, "resumed_sessions", {}), **live_agent_sessions(live_snapshot)}
    if copy:
        return restore_into_layout_copy(archive_path, archive, copy, args, live_sessions, native=adopted_native)
    earlier = archive.get("layout_restore")
    if isinstance(earlier, dict) and earlier.get("workspace_id") and not args.force:
        print(
            f"Note: workspace {earlier['workspace_id']} from an earlier layout-only restore of this archive is not reused"
            + (" because that restore was interrupted" if earlier.get("error") else " because it is closed or no longer matches")
            + ". Close it if it is still open and unwanted."
        )
    return restore_into_new_workspace(archive_path, archive, args, live_sessions)


def reorder_command(args: argparse.Namespace) -> None:
    snapshot = session_snapshot(args.session)
    tab = next((tab for tab in snapshot.get("tabs", []) if tab.get("tab_id") == args.tab), None)
    if not tab:
        raise OrganizerError(f"Tab {args.tab!r} does not exist in this Herdr session.")
    workspace_id = str(tab.get("workspace_id"))
    tabs = tabs_for_workspace(snapshot, workspace_id)
    if args.index < 0 or args.index >= len(tabs):
        raise OrganizerError(f"--index must be between 0 and {len(tabs) - 1} for workspace {workspace_id}.")
    if not args.execute:
        print(f"Preview: move tab {args.tab} to zero-based index {args.index} in workspace {workspace_id}.")
        print("Re-run with --execute to reorder it. This keeps the tab's processes running.")
        return
    socket_call(args.session, "tab.move", {"tab_id": args.tab, "insert_index": args.index})
    print(f"Moved tab {args.tab} to index {args.index} in workspace {workspace_id}.")


def list_archives_command(_: argparse.Namespace) -> None:
    print(json.dumps([archive_summary(archive) for archive in load_archives()], indent=2))


# ---- Move a plain Claude session to another machine (setup/herdr/transfer.py) ----
#
# Copy only: three steps, each run on the machine that holds what it needs, and a copy command that is printed and never
# run. `export` writes a bundle from an archive, `import` places it on the target, and `mark` (back on the source) turns
# the source archive into `transferred` only on the target's receipt. `restore` refuses a transferred archive without
# --force, so one session never resumes on two machines.


def transfer_dir() -> Path:
    return STATE_DIR / "transfers"


def transfer_module():
    """Loaded only by these commands, so a scratch copy of the organizer that lacks transfer.py still runs everything else."""
    import transfer as module

    return module


def transfer_command(function):
    def guarded(args: argparse.Namespace) -> None:
        module = transfer_module()
        try:
            function(module, args)
        except module.TransferError as error:
            raise OrganizerError(str(error)) from error
        except OSError as error:
            raise OrganizerError(f"The transfer stopped on a file error: {error}") from error

    return guarded


def transfer_owner_labels(archive: dict[str, Any]) -> set[str]:
    """The tab labels the firstmate homes of this machine expect for their workers (a worker is never moved alone)."""
    labels: set[str] = set()
    try:
        for record in owner_records(str(archive.get("herdr_session")), owner_state_dirs()):
            labels |= owner_expected_labels(record)
    except OSError:
        pass
    return labels


def transfer_copy_lines(module: Any, local: str, args: argparse.Namespace, directory: bool = True) -> list[str]:
    """The copy as printed commands, in both directions: only a private machine dials, so the owner runs the one that fits.
    A bad --ssh-alias or --remote-dir raises (callers build the lines before they write anything). A path of this machine
    that the pull form cannot take is left out with a note, never an error."""
    alias, remote = getattr(args, "ssh_alias", None) or "SSH_ALIAS", getattr(args, "remote_dir", None) or "REMOTE_DIR"
    lines = ["If this machine dials the other, run here:", "  " + module.copy_command(local, alias, remote, directory=directory)]
    try:
        pull = module.copy_command("LOCAL_DIR", alias, local, pull=True)
        lines += ["If the other machine dials this one, run there (LOCAL_DIR is a folder on that machine):", "  " + pull]
    except module.TransferError:
        lines.append("The path of this machine has a character the printed pull command does not take: copy it by hand if the other machine dials.")
    if not (getattr(args, "ssh_alias", None) and getattr(args, "remote_dir", None)):
        lines.append("Replace SSH_ALIAS with the alias from your ssh config and REMOTE_DIR with a folder on the other machine (or pass --ssh-alias and --remote-dir).")
    return lines


def transfer_plan(module: Any, args: argparse.Namespace) -> tuple[Path, dict[str, Any], dict[str, Any]]:
    """The archive and its checked export plan; a refusal is raised here."""
    archive_path, archive = archive_by_id(args.archive)
    plan = module.plan_export(
        archive,
        source=args.source,
        target=args.target,
        source_home=str(Path.home()),
        own_config=CLAUDE_PROJECTS_DIR.parent,
        trusted=is_trusted_restore,
        owner_labels=transfer_owner_labels(archive),
    )
    if plan["problems"]:
        raise OrganizerError(f"Archive {args.archive!r} cannot be moved: " + "; ".join(plan["problems"]) + ".")
    return archive_path, archive, plan


def transfer_move_command(module: Any, args: argparse.Namespace) -> None:
    """`transfer --from <machine> --to <machine> <archive>`: every step of the move, printed. It changes nothing."""
    module.check_machines(args.source, args.target)
    if not module.ARCHIVE_ID.match(args.archive):
        raise OrganizerError("The archive id is not usable.")
    env, home = dict(os.environ), str(Path.home())
    here = module.this_machine(env, home, args.source, args.target)
    far = args.target if here == args.source else args.source
    alias, dest = module.far_end(env, home, far)
    if here == args.source:
        transfer_plan(module, args)
    steps = module.move_steps(
        source=args.source, target=args.target, archive_id=args.archive, here=here,
        tool=str(Path(__file__).resolve()), transfers=str(transfer_dir()), alias=alias, dest=dest,
        stamp=datetime.now().strftime("%Y%m%d-%H%M%S"),
    )
    print(module.warning_text(args.target, args.source))
    print(f"\nNothing has been changed or copied. Run these on this machine ({here}), in order. Words in capitals come from an earlier step.")
    print(f"Replace {module.SESSION_WORD} with the Herdr session on the target.")
    for number, (what, lines) in enumerate(steps, 1):
        print(f"\n{number}. {what}")
        for line in lines:
            print(f"   {line}")


def transfer_export_command(module: Any, args: argparse.Namespace) -> None:
    archive_path, archive, plan = transfer_plan(module, args)
    confirmation = module.confirm_text(args.archive, args.target)
    bundle_id = module.bundle_id_for(args.archive, args.target)
    out_dir = Path(args.out).expanduser() if args.out else transfer_dir() / bundle_id
    copy_lines = transfer_copy_lines(module, str(out_dir), args)  # a bad --ssh-alias or --remote-dir stops here, before any write
    if not args.execute:
        print(json.dumps(module.export_summary(plan), indent=2))
        print(module.warning_text(args.target))
        print(f"Preview only. Re-run with --execute --confirm {confirmation!r} to write the bundle. Nothing is copied to the other machine.")
        return
    require_execute_confirmation(args.execute, args.confirm, confirmation, "Move")
    manifest = module.write_bundle(plan, archive, out_dir, bundle_id)
    manifest_sha = module.sha256_file(out_dir / module.MANIFEST_NAME)[1]
    archive["transfer"] = module.export_record(manifest, manifest_sha)
    write_json(archive_path, archive)
    print(f"Wrote the bundle {out_dir}. It holds the full transcripts: keep it private and remove it from both machines after the move is marked.")
    print(f"Nothing was copied and the archive is not marked: it is marked only after {args.target} confirms the import.")
    print(f"Manifest SHA-256 (the import asks for it, so a bundle changed on the way is refused): {manifest_sha}")
    print("Copy it from a private machine (this tool never runs the copy):")
    for line in copy_lines:
        print(f"  {line}")
    print(f"Then on {args.target}: workspace-organizer.py transfer import --bundle <the copied folder> --machine {args.target} --target-session <its Herdr session> --manifest-sha256 {manifest_sha}")


def transfer_import_command(module: Any, args: argparse.Namespace) -> None:
    if args.target_session == module.SESSION_WORD:
        raise OrganizerError(f"Replace {module.SESSION_WORD} with the name of the Herdr session on this machine.")
    bundle_dir = Path(os.path.realpath(Path(args.bundle).expanduser()))
    manifest, manifest_sha = module.read_manifest(bundle_dir)
    module.check_manifest_pin(manifest_sha, args.manifest_sha256)
    archive_id = str(manifest.get("archive_id") or "")
    if not module.ARCHIVE_ID.match(archive_id):
        raise OrganizerError("The manifest's archive id is not usable.")
    archive_path = ARCHIVE_DIR / f"{archive_id}.json"
    existing = read_json(archive_path, None) if archive_path.exists() else None
    plan = module.plan_import(
        manifest,
        bundle_dir,
        machine=args.machine,
        target_home=str(Path.home()),
        target_session=args.target_session,
        own_config=CLAUDE_PROJECTS_DIR.parent,
        existing=existing if isinstance(existing, dict) else None,
        trusted=is_trusted_restore,
    )
    if plan["problems"]:
        raise OrganizerError(f"Bundle {manifest.get('bundle_id')!r} cannot be imported: " + "; ".join(plan["problems"]) + ".")
    bundle_id = str(manifest["bundle_id"])
    receipt_path = Path(args.receipt_out).expanduser() if args.receipt_out else transfer_dir() / f"{bundle_id}.receipt.json"
    copy_lines = transfer_copy_lines(module, str(receipt_path), args, directory=False)  # before any write, as in export
    if not args.execute:
        print(json.dumps({
            "bundle_id": bundle_id,
            "archive_id": archive_id,
            "from": manifest["from"],
            "already_imported": plan["already"],
            "sessions": [
                {"session_id": item["session_id"], "folder": item["cwd"], "files": len(item["files"])}
                for item in plan.get("placements", [])
            ],
            "first_message_for_the_agent": plan.get("notes", {}),
        }, indent=2))
        print(f"Preview only. Re-run with --execute --confirm {bundle_id!r} to place the logs and write the archive.")
        return
    require_execute_confirmation(args.execute, args.confirm, bundle_id, "Import")
    module.apply_import(plan, bundle_dir, ARCHIVE_DIR, receipt_path, manifest_sha, args.machine)
    print(f"Imported archive {archive_id}" + (" (it was already imported; only the receipt was written again)." if plan["already"] else "."))
    print(f"Receipt: {receipt_path}. Copy it back to {manifest['from']} from a private machine (this tool never runs the copy):")
    for line in copy_lines:
        print(f"  {line}")
    print(f"Then on {manifest['from']}: workspace-organizer.py transfer mark --archive {archive_id} --receipt <the copied receipt> --execute --confirm {archive_id}")
    print(f"To resume the agents here: workspace-organizer.py --session {args.target_session} restore --archive {archive_id} --resume-agents --execute --confirm {archive_id}")


def transfer_mark_command(module: Any, args: argparse.Namespace) -> None:
    archive_path, archive = archive_by_id(args.archive)
    receipt_file = Path(args.receipt).expanduser()
    if not receipt_file.is_file():
        raise OrganizerError(f"The receipt file {receipt_file} was not found: copy it back from the target after its import.")
    module.check_receipt(archive, read_json(receipt_file, None))
    receipt = read_json(receipt_file, None)
    transfer = archive["transfer"]
    if not args.execute:
        print(f"The receipt matches the export of {args.archive} to {transfer.get('to')}. It proves only what the file says: it was copied back by you, so look at its machine ({receipt.get('machine')}) and imported_at ({receipt.get('imported_at')}) first.")
        print(f"Preview only. Re-run with --execute --confirm {args.archive!r} to mark the archive as moved; restore then refuses it without --force.")
        return
    require_execute_confirmation(args.execute, args.confirm, args.archive, "Mark")
    write_json(archive_path, module.mark_transferred(archive, receipt))
    try:
        prune_group_files()
    except (OrganizerError, OSError) as error:
        print(f"Note: the archive group was not updated: {error}")
    print(f"Marked archive {args.archive} as moved to {transfer.get('to')}. Restoring it here is refused without --force.")


# Restart recovery bundles deliberately do not use archive/restore.  Archives
# close their source workspace; restart preparation must never do that.
def require_recovery_session(session: str | None) -> str:
    if not isinstance(session, str) or not session.strip():
        raise OrganizerError("Restart recovery requires an explicit named --session.")
    selected = session.strip()
    reject_recovery_identity_delimiters({"herdr_session": selected})
    return selected


def running_recovery_sessions() -> list[str]:
    """Discover only currently running named sessions for the implicit scope."""
    try:
        completed = subprocess.run(
            ["herdr", "session", "list", "--json"], check=False, text=True, capture_output=True
        )
    except FileNotFoundError as error:
        raise OrganizerError("Herdr is not installed or is not on PATH.") from error
    if completed.returncode != 0:
        message = completed.stderr.strip() or completed.stdout.strip() or "unknown Herdr error"
        raise OrganizerError(f"Could not list running Herdr sessions: {message}")
    try:
        raw = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        raise OrganizerError("Herdr returned invalid JSON while listing named sessions.") from error
    sessions = raw.get("sessions", []) if isinstance(raw, dict) else []
    named = [
        str(row["name"])
        for row in sessions
        if isinstance(row, dict) and row.get("running") and row.get("name") and not row.get("default")
    ]
    if any(isinstance(row, dict) and row.get("running") and row.get("default") for row in sessions):
        raise OrganizerError(
            "The running default Herdr session cannot be selected implicitly for restart recovery. "
            "Pass each non-default named session explicitly with --session."
        )
    return named


def recovery_sessions(args: argparse.Namespace) -> list[str]:
    requested = list(getattr(args, "recovery_sessions", []) or [])
    selected = requested or running_recovery_sessions()
    if not selected:
        raise OrganizerError("No named Herdr sessions are running. Pass one or more --session values after attaching them.")
    normalized = [require_recovery_session(session) for session in selected]
    if "default" in normalized:
        raise OrganizerError(
            "The default Herdr session is unsupported for restart recovery. Select a non-default named session."
        )
    if len(set(normalized)) != len(normalized):
        raise OrganizerError("Each restart-recovery --session must be unique.")
    return normalized


def recovery_process_info(session: str, pane_id: str) -> dict[str, Any]:
    selected = require_recovery_session(session)
    response = result_of(run_json(["pane", "process-info", "--pane", pane_id], selected))
    process_info = response.get("process_info")
    if not isinstance(process_info, dict):
        raise OrganizerError(f"Herdr did not return foreground process metadata for pane {pane_id}.")
    return process_info


def recovery_layouts(snapshot: dict[str, Any], session: str) -> dict[str, dict[str, Any]]:
    selected = require_recovery_session(session)
    layouts: dict[str, dict[str, Any]] = {}
    for tab in snapshot.get("tabs", []):
        if not isinstance(tab, dict) or not isinstance(tab.get("tab_id"), str):
            raise OrganizerError("Herdr snapshot contains a tab without an ID.")
        tab_id = str(tab["tab_id"])
        exported = socket_call(selected, "layout.export", {"tab_id": tab_id}).get("layout")
        if not isinstance(exported, dict):
            raise OrganizerError(f"Herdr did not return a layout for tab {tab_id}.")
        if len(leaf_panes(exported.get("root"))) > MAX_LAYOUT_PANES:
            raise OrganizerError(f"Tab {tab_id} exceeds the {MAX_LAYOUT_PANES}-pane recovery limit.")
        layouts[tab_id] = exported
    return layouts


def recovery_structure(snapshot: dict[str, Any]) -> dict[str, list[tuple[str, ...]]]:
    """IDs and memberships that must not change while capture is being sealed."""
    workspaces = sorted(
        str(item.get("workspace_id")) for item in snapshot.get("workspaces", [])
        if isinstance(item, dict) and item.get("workspace_id")
    )
    tabs = sorted(
        (str(item.get("workspace_id")), str(item.get("tab_id"))) for item in snapshot.get("tabs", [])
        if isinstance(item, dict) and item.get("workspace_id") and item.get("tab_id")
    )
    panes = sorted(
        (str(item.get("tab_id")), str(item.get("pane_id"))) for item in snapshot.get("panes", [])
        if isinstance(item, dict) and item.get("tab_id") and item.get("pane_id")
    )
    return {"workspaces": [(item,) for item in workspaces], "tabs": tabs, "panes": panes}


def recovery_layout_fingerprints(layouts: dict[str, dict[str, Any]]) -> dict[str, str]:
    return {tab_id: layout_fingerprint(layout) for tab_id, layout in sorted(layouts.items())}


LAYOUT_REBUILD_IDENTIFIER_FIELDS = {"focused_pane_id", "pane_id", "tab_id", "workspace_id"}


def layout_shape(value: Any) -> Any:
    """Keep only layout topology, excluding identifiers assigned on rebuild."""
    if isinstance(value, list):
        return [layout_shape(item) for item in value]
    if not isinstance(value, dict):
        return value
    return {
        key: layout_shape(item)
        for key, item in sorted(value.items())
        if key not in LAYOUT_REBUILD_IDENTIFIER_FIELDS
    }


def layout_shape_fingerprint(layout: dict[str, Any]) -> str:
    return hashlib.sha256(
        json.dumps(layout_shape(layout), sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def recovery_acknowledgements(values: Iterable[str] | None) -> set[str]:
    acknowledgements: set[str] = set()
    for value in values or []:
        fields = value.split("|")
        if len(fields) != 4 or any(not field for field in fields):
            raise OrganizerError(
                "--allow-volatile-pane must be the exact named identity session|workspace|tab|pane."
            )
        acknowledgements.add("|".join(fields))
    return acknowledgements


def recovery_workspace_acknowledgement_key(session: str, workspace_id: str) -> str:
    identity = recovery_identity(session, workspace_id)
    return f"{identity['herdr_session']}|{identity['workspace_id']}"


def recovery_workspace_acknowledgements(values: Iterable[str] | None) -> set[str]:
    acknowledgements: set[str] = set()
    for value in values or []:
        fields = value.split("|")
        if len(fields) != 2 or any(not field for field in fields):
            raise OrganizerError(
                "--allow-mixed-cwd-workspace must be the exact named identity session|workspace."
            )
        acknowledgements.add(recovery_workspace_acknowledgement_key(fields[0], fields[1]))
    return acknowledgements


def recovery_workspace_panes(
    snapshot: dict[str, Any], workspace_id: str, layouts: dict[str, dict[str, Any]] | None = None
) -> list[dict[str, Any]]:
    panes = [
        pane for pane in snapshot.get("panes", [])
        if isinstance(pane, dict) and pane.get("workspace_id") == workspace_id
    ]
    panes_by_id = {str(pane.get("pane_id")): pane for pane in panes if pane.get("pane_id")}
    ordered_ids: list[str] = []
    for tab in tabs_for_workspace(snapshot, workspace_id):
        tab_id = str(tab.get("tab_id") or "")
        layout = layouts.get(tab_id) if layouts else None
        if isinstance(layout, dict):
            for pane in leaf_panes(layout.get("root")):
                pane_id = pane.get("pane_id")
                if isinstance(pane_id, str) and pane_id in panes_by_id and pane_id not in ordered_ids:
                    ordered_ids.append(pane_id)
    ordered_ids.extend(
        str(pane.get("pane_id")) for pane in panes
        if pane.get("pane_id") and str(pane.get("pane_id")) not in ordered_ids
    )
    return [panes_by_id[pane_id] for pane_id in ordered_ids]


def recovery_workspace_pane_cwds(
    snapshot: dict[str, Any], workspace: dict[str, Any], layouts: dict[str, dict[str, Any]] | None = None
) -> list[str | None]:
    workspace_id = workspace.get("workspace_id")
    if not isinstance(workspace_id, str) or not workspace_id:
        return []
    return [
        value.strip() if isinstance(value, str) and value.strip() else None
        for pane in recovery_workspace_panes(snapshot, workspace_id, layouts)
        for value in [pane.get("foreground_cwd") or pane.get("cwd")]
    ]


def recovery_workspace_is_mixed_cwd(
    snapshot: dict[str, Any], workspace: dict[str, Any], layouts: dict[str, dict[str, Any]] | None = None
) -> bool:
    workspace_cwd = workspace.get("cwd")
    if isinstance(workspace_cwd, str) and workspace_cwd.strip():
        return False
    pane_cwds = [cwd for cwd in recovery_workspace_pane_cwds(snapshot, workspace, layouts) if cwd]
    return len(set(pane_cwds)) > 1


def recovery_path_issue(value: Any, kind: str, identity: dict[str, str | None]) -> dict[str, Any] | None:
    if not isinstance(value, str) or not value.strip():
        return {"kind": kind, "identity": identity, "path": None}
    path = Path(value.strip()).expanduser()
    if path.is_dir():
        return None
    return {"kind": kind, "identity": identity, "path": str(path)}


def recovery_workspace_cwd(
    snapshot: dict[str, Any],
    workspace: dict[str, Any],
    *,
    session: str | None = None,
    acknowledgements: set[str] | None = None,
    layouts: dict[str, dict[str, Any]] | None = None,
) -> Any:
    """Use Herdr's workspace cwd, or a consistent pane cwd when it omits one.

    Herdr 0.7.3 can omit ``workspace.cwd`` for a newly created workspace while
    still supplying the cwd for every pane. Treating that omission as a failed
    recovery preflight would reject an otherwise safe shell-only session. A
    mixed pane-cwd workspace remains unresolved because it has no unambiguous
    workspace-level cwd to recreate.
    """
    workspace_cwd = workspace.get("cwd")
    if isinstance(workspace_cwd, str) and workspace_cwd.strip():
        return workspace_cwd
    workspace_id = workspace.get("workspace_id")
    if not isinstance(workspace_id, str) or not workspace_id:
        return workspace_cwd
    pane_cwds = recovery_workspace_pane_cwds(snapshot, workspace, layouts)
    valid_cwds = [cwd for cwd in pane_cwds if cwd]
    if len(set(valid_cwds)) == 1:
        return valid_cwds[0]
    if (
        session
        and acknowledgements
        and recovery_workspace_acknowledgement_key(session, workspace_id) in acknowledgements
    ):
        return pane_cwds[0] if pane_cwds else workspace_cwd
    return workspace_cwd


def recovery_identity_labels(snapshot: dict[str, Any], identity: dict[str, Any]) -> str:
    """Render local, human-readable workspace and tab labels for one failure."""
    workspace_id = identity.get("workspace_id")
    tab_id = identity.get("tab_id")
    labels: list[str] = []
    if isinstance(workspace_id, str) and workspace_id:
        for workspace in snapshot.get("workspaces", []):
            if not isinstance(workspace, dict) or workspace.get("workspace_id") != workspace_id:
                continue
            label = workspace.get("label")
            if isinstance(label, str) and label:
                labels.append(f"workspace {label!r}")
            break
    if isinstance(tab_id, str) and tab_id:
        for tab in snapshot.get("tabs", []):
            if (
                not isinstance(tab, dict)
                or tab.get("tab_id") != tab_id
                or (isinstance(workspace_id, str) and tab.get("workspace_id") != workspace_id)
            ):
                continue
            label = tab.get("label")
            if isinstance(label, str) and label:
                labels.append(f"tab {label!r}")
            break
    return ", ".join(labels)


def recovery_pane_classification(
    pane: dict[str, Any], restore: dict[str, Any], session: str, acknowledgements: set[str]
) -> tuple[dict[str, Any], dict[str, Any] | None]:
    pane_id = pane.get("pane_id")
    workspace_id = pane.get("workspace_id")
    tab_id = pane.get("tab_id")
    if not all(isinstance(value, str) and value for value in (pane_id, workspace_id, tab_id)):
        raise OrganizerError("Herdr snapshot contains a pane without a fully namespaced identity.")
    identity = recovery_identity(session, workspace_id, tab_id, pane_id)
    agent = pane.get("agent") if pane.get("agent") in {"codex", "claude"} else None
    status = str(pane.get("agent_status") or "unknown")
    trusted_restore = is_trusted_restore(restore)
    agent_details = {"agent": agent, "agent_status": status, "trusted_restore": trusted_restore}
    if agent and status in ACTIVE_AGENT_STATUSES:
        return {"identity": identity, "classification": "busy_agent", **agent_details}, {
            "kind": "busy_agent", "identity": identity
        }
    if agent and status not in SAFE_RESUMABLE_AGENT_STATUSES:
        return {
            "identity": identity,
            "classification": "agent_status_not_idle",
            **agent_details,
        }, {"kind": "agent_status_not_idle", "identity": identity}
    if agent and not trusted_restore:
        return {
            "identity": identity,
            "classification": "unverified_recovery_identity",
            **agent_details,
        }, {"kind": "unverified_recovery_identity", "identity": identity}
    try:
        process_info = recovery_process_info(session, pane_id)
    except OrganizerError:
        return {"identity": identity, "classification": "unknown_process_state", "agent": agent, "agent_status": status}, {
            "kind": "unknown_process_state", "identity": identity
        }
    processes = process_info.get("foreground_processes")
    shell_pid = process_info.get("shell_pid")
    if not isinstance(processes, list) or not processes:
        return {"identity": identity, "classification": "unknown_process_state", "agent": agent, "agent_status": status}, {
            "kind": "unknown_process_state", "identity": identity
        }
    names: set[str] = set()
    includes_shell = False
    for process in processes:
        if not isinstance(process, dict):
            return {"identity": identity, "classification": "unknown_process_state", "agent": agent, "agent_status": status}, {
                "kind": "unknown_process_state", "identity": identity
            }
        names.add(str(process.get("name") or process.get("argv0") or "").lstrip("-").lower())
        includes_shell = includes_shell or process.get("pid") == shell_pid
    if agent and trusted_restore:
        return {
            "identity": identity,
            "classification": "verified_resumable_supported_agent",
            **agent_details,
        }, None
    if includes_shell and names and names <= SHELL_PROCESS_NAMES:
        return {"identity": identity, "classification": "disposable_shell", "agent_status": status}, None
    key = recovery_identity_key(identity)
    if key in acknowledgements:
        return {"identity": identity, "classification": "intentionally_volatile", "agent_status": status}, None
    return {"identity": identity, "classification": "blocker", "agent_status": status}, {
        "kind": "blocker", "identity": identity
    }


def recovery_preflight_snapshot(
    session: str,
    snapshot: dict[str, Any],
    layouts: dict[str, dict[str, Any]],
    acknowledgements: set[str],
    mixed_cwd_acknowledgements: set[str] | None = None,
) -> dict[str, Any]:
    """Read-only strict checks against one already-captured live snapshot."""
    selected = require_recovery_session(session)
    records = manifest_records()
    records_by_pane = {
        str(record.get("pane_id")): record
        for record in records
        if record.get("herdr_session") == selected and record.get("pane_id")
    }
    restores = {
        str(item.get("source_pane_id")): item
        for item in agent_restore_records(snapshot.get("panes", []), selected, records)
        if item.get("source_pane_id")
    }
    classifications: list[dict[str, Any]] = []
    failures: list[dict[str, Any]] = []
    mixed_cwd_acknowledgements = mixed_cwd_acknowledgements or set()
    workspaces = snapshot.get("workspaces", [])
    focused_workspaces = [
        workspace
        for workspace in workspaces
        if isinstance(workspace, dict) and workspace.get("focused") and workspace.get("workspace_id")
    ]
    if not focused_workspaces:
        failures.append(
            {"kind": "no_focused_workspace", "identity": recovery_identity(selected), "focused_workspace_count": 0}
        )
    elif len(focused_workspaces) != 1:
        failures.append(
            {
                "kind": "multiple_focused_workspaces",
                "identity": recovery_identity(selected),
                "focused_workspace_count": len(focused_workspaces),
            }
        )
    for workspace in workspaces:
        if not isinstance(workspace, dict) or not workspace.get("workspace_id"):
            raise OrganizerError("Herdr snapshot contains a workspace without an ID.")
        workspace_id = str(workspace["workspace_id"])
        identity = recovery_identity(selected, workspace_id)
        workspace_acknowledgement = recovery_workspace_acknowledgement_key(selected, workspace_id)
        is_mixed = recovery_workspace_is_mixed_cwd(snapshot, workspace, layouts)
        if is_mixed and workspace_acknowledgement not in mixed_cwd_acknowledgements:
            failures.append({"kind": "mixed_workspace_cwd", "identity": identity})
            issue = None
        else:
            issue = recovery_path_issue(
                recovery_workspace_cwd(
                    snapshot,
                    workspace,
                    session=selected,
                    acknowledgements=mixed_cwd_acknowledgements,
                    layouts=layouts,
                ),
                "missing_workspace_cwd",
                identity,
            )
        if issue:
            failures.append(issue)
    for pane in snapshot.get("panes", []):
        if not isinstance(pane, dict):
            raise OrganizerError("Herdr snapshot contains an invalid pane.")
        pane_id = str(pane.get("pane_id") or "")
        workspace_id = str(pane.get("workspace_id") or "")
        tab_id = str(pane.get("tab_id") or "")
        identity = recovery_identity(selected, workspace_id or None, tab_id or None, pane_id or None)
        issue = recovery_path_issue(pane.get("foreground_cwd") or pane.get("cwd"), "missing_pane_cwd", identity)
        if issue:
            failures.append(issue)
        registered = records_by_pane.get(pane_id, {})
        if "worktree" in registered:
            issue = recovery_path_issue(registered.get("worktree"), "missing_registered_worktree", identity)
            if issue:
                failures.append(issue)
        classification, failure = recovery_pane_classification(
            pane, restores.get(pane_id, {}), selected, acknowledgements
        )
        classifications.append(classification)
        if failure:
            failures.append(failure)
    return {
        "session": selected,
        "snapshot": snapshot,
        "layouts": layouts,
        "layout_fingerprints": recovery_layout_fingerprints(layouts),
        "classifications": classifications,
        "failures": failures,
        "mixed_cwd_acknowledgements": sorted(mixed_cwd_acknowledgements),
    }


def recovery_preflight_session(
    session: str, acknowledgements: set[str], mixed_cwd_acknowledgements: set[str] | None = None
) -> dict[str, Any]:
    """Read-only checks. This function never sends a pane command or closes anything."""
    selected = require_recovery_session(session)
    try:
        snapshot = session_snapshot(selected)
    except OrganizerError as error:
        raise OrganizerError(f"Recovery session {selected!r} is not attached: {error}") from error
    layouts = recovery_layouts(snapshot, selected)
    return recovery_preflight_snapshot(
        selected, snapshot, layouts, acknowledgements, mixed_cwd_acknowledgements
    )


RECOVERY_MARKER_PATTERN = re.compile(r" \[rrb:([a-z0-9]{24})\]$")


def recovery_operation_marker(bundle_id: str, identity: dict[str, Any], kind: str) -> str:
    material = f"{bundle_id}|{kind}|{recovery_identity_key(identity)}"
    return hashlib.sha256(material.encode()).hexdigest()[:24]


def recovery_marked_label(label: Any, marker: str) -> str:
    base = str(label or "Recovered")
    return f"{base} [rrb:{marker}]"


def normalized_recovery_label(label: Any) -> Any:
    if not isinstance(label, str):
        return label
    return RECOVERY_MARKER_PATTERN.sub("", label)


def recovery_workspace_fingerprint(workspace: dict[str, Any]) -> str:
    material = {
        "label": normalized_recovery_label(workspace.get("label")),
        "cwd": workspace.get("cwd"),
        "focused": bool(workspace.get("focused")),
        "tabs": [
            {
                "label": normalized_recovery_label(tab.get("label")),
                "index": tab.get("index"),
                "focused": bool(tab.get("focused")),
                "layout_shape": tab.get("layout_shape_fingerprint"),
            }
            for tab in workspace.get("tabs", [])
        ],
    }
    return hashlib.sha256(json.dumps(material, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def recovery_capture_from_snapshot(
    session: str, snapshot: dict[str, Any], layouts: dict[str, dict[str, Any]], preflight: dict[str, Any]
) -> dict[str, Any]:
    selected = require_recovery_session(session)
    classifications = {
        recovery_identity_key(item["identity"]): item
        for item in preflight["classifications"]
        if isinstance(item, dict) and isinstance(item.get("identity"), dict)
    }
    records = manifest_records()
    mixed_cwd_acknowledgements = set(preflight.get("mixed_cwd_acknowledgements", []))
    restores = {
        str(item.get("source_pane_id")): item
        for item in agent_restore_records(snapshot.get("panes", []), selected, records)
        if item.get("source_pane_id")
    }
    workspaces: list[dict[str, Any]] = []
    for workspace in snapshot.get("workspaces", []):
        if not isinstance(workspace, dict) or not isinstance(workspace.get("workspace_id"), str):
            raise OrganizerError("Herdr snapshot contains a workspace without an ID.")
        workspace_id = str(workspace["workspace_id"])
        captured_tabs: list[dict[str, Any]] = []
        for index, tab in enumerate(tabs_for_workspace(snapshot, workspace_id)):
            tab_id = str(tab.get("tab_id") or "")
            layout = layouts.get(tab_id)
            if not layout:
                raise OrganizerError(f"No captured layout exists for tab {tab_id}.")
            captured_panes: list[dict[str, Any]] = []
            for pane in panes_for_tab(snapshot, tab_id):
                pane_id = str(pane.get("pane_id") or "")
                identity = recovery_identity(selected, workspace_id, tab_id, pane_id)
                captured_panes.append(
                    {
                        "identity": identity,
                        "cwd": pane.get("foreground_cwd") or pane.get("cwd"),
                        "classification": classifications.get(recovery_identity_key(identity), {}).get("classification"),
                        "agent_restore": restores.get(pane_id, {"source_pane_id": pane_id, "restore_status": "shell_only"}),
                    }
                )
            captured_tabs.append(
                {
                    "identity": recovery_identity(selected, workspace_id, tab_id),
                    "label": tab.get("label") or tab_id,
                    "index": index,
                    "focused": bool(tab.get("focused")),
                    "layout": layout,
                    "layout_fingerprint": layout_fingerprint(layout),
                    "layout_shape_fingerprint": layout_shape_fingerprint(layout),
                    "panes": captured_panes,
                }
            )
        captured_workspace = {
            "identity": recovery_identity(selected, workspace_id),
            "label": workspace.get("label") or workspace_id,
            "cwd": recovery_workspace_cwd(
                snapshot,
                workspace,
                session=selected,
                acknowledgements=mixed_cwd_acknowledgements,
                layouts=layouts,
            ),
            "focused": bool(workspace.get("focused")),
            "tabs": captured_tabs,
        }
        captured_workspace["mixed_cwd_acknowledged"] = (
            recovery_workspace_is_mixed_cwd(snapshot, workspace, layouts)
            and recovery_workspace_acknowledgement_key(selected, workspace_id) in mixed_cwd_acknowledgements
        )
        captured_workspace["fingerprint"] = recovery_workspace_fingerprint(captured_workspace)
        workspaces.append(captured_workspace)
    return {
        "version": RECOVERY_SCHEMA_VERSION,
        "session": selected,
        "captured_at": now(),
        "structure": recovery_structure(snapshot),
        "layout_fingerprints": recovery_layout_fingerprints(layouts),
        "workspaces": workspaces,
        "preflight": {
            "classifications": preflight["classifications"],
            "failures": preflight["failures"],
            "mixed_cwd_acknowledgements": sorted(mixed_cwd_acknowledgements),
        },
    }


def preflight_classification_map(preflight: dict[str, Any]) -> dict[str, str]:
    return {
        recovery_identity_key(item["identity"]): str(item.get("classification"))
        for item in preflight.get("classifications", [])
        if isinstance(item, dict) and isinstance(item.get("identity"), dict)
    }


def stable_recovery_capture(
    session: str,
    acknowledgements: set[str],
    attempts: int,
    mixed_cwd_acknowledgements: set[str] | None = None,
) -> dict[str, Any]:
    selected = require_recovery_session(session)
    if attempts < 1:
        raise OrganizerError("--capture-attempts must be at least 1.")
    for attempt in range(1, attempts + 1):
        first = session_snapshot(selected)
        first_layouts = recovery_layouts(first, selected)
        second = session_snapshot(selected)
        second_layouts = recovery_layouts(second, selected)
        if (
            recovery_structure(first) == recovery_structure(second)
            and recovery_layout_fingerprints(first_layouts) == recovery_layout_fingerprints(second_layouts)
        ):
            first_preflight = recovery_preflight_snapshot(
                selected, first, first_layouts, acknowledgements, mixed_cwd_acknowledgements
            )
            second_preflight = recovery_preflight_snapshot(
                selected, second, second_layouts, acknowledgements, mixed_cwd_acknowledgements
            )
            if first_preflight["failures"] or second_preflight["failures"]:
                raise OrganizerError(
                    f"Recovery capture for session {selected!r} failed final quiesce preflight. Resolve the named failures and retry."
                )
            if preflight_classification_map(first_preflight) != preflight_classification_map(second_preflight):
                continue
            capture = recovery_capture_from_snapshot(selected, second, second_layouts, second_preflight)
            capture["capture_attempt"] = attempt
            return capture
    raise OrganizerError(
        f"Recovery capture for session {selected!r} changed during {attempts} quiesce check attempt(s). "
        "Quiesce tab changes and retry."
    )


def recovery_bundle_id() -> str:
    return f"recovery-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{uuid.uuid4().hex[:10]}"


def recovery_bundle_path(bundle_id: str) -> Path:
    if not re.fullmatch(r"recovery-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{10}", bundle_id):
        raise OrganizerError("Recovery bundle ID is invalid.")
    return RECOVERY_BUNDLE_DIR / bundle_id


def validate_recovery_bundle(path: Path, *, require_ready: bool = True) -> dict[str, Any]:
    manifest_path = path / "manifest.json"
    if not manifest_path.is_file():
        raise OrganizerError(f"Recovery bundle is missing its manifest: {path}")
    manifest = read_json(manifest_path, {})
    if manifest.get("schema_version") != RECOVERY_SCHEMA_VERSION or not manifest.get("bundle_id"):
        raise OrganizerError("Recovery bundle has an unsupported manifest schema.")
    if (path.stat().st_mode & 0o777) != 0o700:
        raise OrganizerError(f"Recovery bundle directory does not have mode 0700: {path}")
    checksums = manifest.get("checksums")
    if not isinstance(checksums, dict) or not checksums:
        raise OrganizerError("Recovery bundle has no per-session checksums.")
    mixed_cwd_acknowledgements = manifest.get("mixed_cwd_acknowledgements", [])
    if not isinstance(mixed_cwd_acknowledgements, list):
        raise OrganizerError("Recovery bundle has invalid mixed-CWD acknowledgements.")
    for item in mixed_cwd_acknowledgements:
        if (
            not isinstance(item, dict)
            or not isinstance(item.get("identity"), dict)
            or not isinstance(item["identity"].get("herdr_session"), str)
            or not isinstance(item["identity"].get("workspace_id"), str)
            or not isinstance(item.get("rebuild_cwd"), str)
        ):
            raise OrganizerError("Recovery bundle has an invalid mixed-CWD acknowledgement.")
    for relative, expected in checksums.items():
        candidate = path / str(relative)
        if candidate.parent != path / "sessions" or not candidate.is_file():
            raise OrganizerError("Recovery bundle references an invalid session file.")
        if (candidate.stat().st_mode & 0o777) != 0o600:
            raise OrganizerError(f"Recovery bundle file does not have mode 0600: {candidate}")
        if private_json_digest(candidate) != expected:
            raise OrganizerError(f"Recovery bundle checksum failed for {relative}.")
    if (manifest_path.stat().st_mode & 0o777) != 0o600:
        raise OrganizerError("Recovery manifest does not have mode 0600.")
    ready_path = path / "ready"
    if require_ready:
        if not ready_path.is_file() or (ready_path.stat().st_mode & 0o777) != 0o600:
            raise OrganizerError("Recovery bundle is not ready. Do not restart yet.")
        ready = read_json(ready_path, {})
        if ready.get("bundle_id") != manifest.get("bundle_id") or ready.get("manifest_sha256") != private_json_digest(manifest_path):
            raise OrganizerError("Recovery ready marker does not validate the manifest.")
    return manifest


def write_recovery_bundle(captures: list[dict[str, Any]]) -> str:
    ensure_private_directory(RECOVERY_BUNDLE_DIR)
    bundle_id = recovery_bundle_id()
    target = recovery_bundle_path(bundle_id)
    stage = RECOVERY_BUNDLE_DIR / f".{bundle_id}.{uuid.uuid4().hex}.staging"
    stage.mkdir(mode=0o700)
    stage.chmod(0o700)
    session_dir = stage / "sessions"
    ensure_private_directory(session_dir)
    checksums: dict[str, str] = {}
    session_files: list[dict[str, Any]] = []
    mixed_cwd_manifest: list[dict[str, Any]] = []
    try:
        for capture in captures:
            session = require_recovery_session(capture.get("session"))
            filename = f"{hashlib.sha256(session.encode()).hexdigest()[:20]}.json"
            relative = f"sessions/{filename}"
            path = stage / relative
            write_private_json(path, capture)
            checksums[relative] = private_json_digest(path)
            session_files.append({"identity": recovery_identity(session), "file": relative})
            for workspace in capture.get("workspaces", []):
                if not isinstance(workspace, dict) or not workspace.get("mixed_cwd_acknowledged"):
                    continue
                mixed_cwd_manifest.append(
                    {
                        "identity": workspace.get("identity"),
                        "rebuild_cwd": workspace.get("cwd"),
                    }
                )
        manifest = {
            "schema_version": RECOVERY_SCHEMA_VERSION,
            "bundle_id": bundle_id,
            "created_at": now(),
            "sessions": session_files,
            "checksums": checksums,
            "mixed_cwd_acknowledgements": mixed_cwd_manifest,
            "state": "sealed",
        }
        write_private_json(stage / "manifest.json", manifest)
        validate_recovery_bundle(stage, require_ready=False)
        stage.replace(target)
        ready = {"bundle_id": bundle_id, "manifest_sha256": private_json_digest(target / "manifest.json"), "published_at": now()}
        write_private_json(target / "ready", ready)
        validate_recovery_bundle(target)
        return bundle_id
    except Exception:
        if stage.exists():
            for child in sorted(stage.rglob("*"), reverse=True):
                if child.is_file():
                    child.unlink(missing_ok=True)
                elif child.is_dir():
                    child.rmdir()
            stage.rmdir()
        raise


def load_recovery_bundle(bundle_id: str) -> tuple[Path, dict[str, Any], list[dict[str, Any]]]:
    path = recovery_bundle_path(bundle_id)
    if not path.is_dir():
        raise OrganizerError(f"Recovery bundle {bundle_id!r} was not found.")
    manifest = validate_recovery_bundle(path)
    captures: list[dict[str, Any]] = []
    for descriptor in manifest.get("sessions", []):
        if not isinstance(descriptor, dict) or not isinstance(descriptor.get("file"), str):
            raise OrganizerError("Recovery bundle session descriptor is invalid.")
        capture = read_json(path / descriptor["file"], {})
        session = descriptor.get("identity", {}).get("herdr_session") if isinstance(descriptor.get("identity"), dict) else None
        if capture.get("session") != session:
            raise OrganizerError("Recovery bundle session file does not match its manifest identity.")
        captures.append(capture)
    return path, manifest, captures


def redacted_preflight_summary(preflights: Iterable[dict[str, Any]]) -> dict[str, Any]:
    sessions = []
    for preflight in preflights:
        classes: dict[str, int] = {}
        for item in preflight["classifications"]:
            name = str(item.get("classification"))
            classes[name] = classes.get(name, 0) + 1
        sessions.append({"session": preflight["session"], "process_classes": classes, "failure_count": len(preflight["failures"])})
    return {"sessions": sessions, "ready_to_seal": not any(item["failures"] for item in preflights)}


PREFLIGHT_FAILURE_HINTS = {
    "agent_status_not_idle": "The supported-agent status is not idle or done. Let it finish, then retry preflight.",
    "blocker": "Review the foreground process. A deliberately volatile process may use the exact acknowledgement below.",
    "busy_agent": "Let the agent finish before retrying preflight.",
    "missing_pane_cwd": "Restore or create the pane working directory, then retry.",
    "missing_registered_worktree": "Restore or create the registered worktree, then retry.",
    "missing_workspace_cwd": "Restore or create the workspace working directory, then retry.",
    "mixed_workspace_cwd": "This workspace has mixed pane CWDs without a workspace CWD. A rebuild uses the first pane's CWD; acknowledge only if that is acceptable.",
    "multiple_focused_workspaces": "Focus exactly one workspace in this named session, then retry.",
    "no_focused_workspace": "Focus one workspace in this named session, then retry.",
    "unknown_process_state": "Wait for Herdr process metadata to become available, then retry. Do not acknowledge it.",
    "unverified_recovery_identity": "Recovery identity is not verified. Run herdr-agent-capture-history in this named session, or herdr-agent-capture-status for an idle or done pane, then retry.",
}


def preflight_failure_details(preflights: Iterable[dict[str, Any]]) -> str:
    """Render actionable failures without exposing terminal or agent-session data."""
    grouped: dict[str, list[tuple[dict[str, Any], dict[str, Any] | None, dict[str, Any]]]] = {}
    for preflight in preflights:
        classifications = {
            recovery_identity_key(item["identity"]): item
            for item in preflight.get("classifications", [])
            if isinstance(item, dict) and isinstance(item.get("identity"), dict)
        }
        for failure in preflight.get("failures", []):
            if not isinstance(failure, dict) or not isinstance(failure.get("identity"), dict):
                continue
            identity = failure["identity"]
            kind = str(failure.get("kind") or "unknown_failure")
            snapshot = preflight.get("snapshot")
            grouped.setdefault(kind, []).append(
                (identity, classifications.get(recovery_identity_key(identity)), snapshot if isinstance(snapshot, dict) else {})
            )

    lines = ["Preflight failures:"]
    for kind in sorted(grouped):
        entries = sorted(grouped[kind], key=lambda item: recovery_identity_key(item[0]))
        hint = PREFLIGHT_FAILURE_HINTS.get(kind, "Resolve the named condition, then retry preflight.")
        lines.append(f"- {kind} ({len(entries)}): {hint}")
        for identity, classification, snapshot in entries:
            rendered_identity = recovery_identity_key(identity)
            labels = recovery_identity_labels(snapshot, identity)
            label_detail = f" {labels}" if labels else ""
            detail = ""
            if classification and classification.get("classification") in {
                "agent_status_not_idle", "blocker", "busy_agent", "unknown_process_state", "unverified_recovery_identity"
            }:
                detail = f" reason={classification['classification']}"
                agent = classification.get("agent")
                status = classification.get("agent_status")
                if isinstance(agent, str) and agent:
                    detail += f" agent={agent}"
                if isinstance(status, str) and status:
                    detail += f" status={status}"
                if isinstance(classification.get("trusted_restore"), bool):
                    detail += f" trusted_restore={str(classification['trusted_restore']).lower()}"
            lines.append(f"  {rendered_identity}{label_detail}{detail}")
            if kind == "blocker" and classification and classification.get("classification") == "blocker":
                lines.append(f"    --allow-volatile-pane {shlex.quote(rendered_identity)}")
            if kind == "mixed_workspace_cwd":
                workspace_identity = recovery_workspace_acknowledgement_key(
                    str(identity.get("herdr_session") or ""), str(identity.get("workspace_id") or "")
                )
                lines.append(f"    --allow-mixed-cwd-workspace {shlex.quote(workspace_identity)}")
    return "\n".join(lines)


def preflight_console_summary(preflights: Iterable[dict[str, Any]]) -> str:
    """Render a bounded, redacted summary for the restart preflight report."""
    items = list(preflights)
    counts = {
        "busy agents": 0,
        "blockers": 0,
        "mixed-cwd workspaces": 0,
        "unverified recovery identity": 0,
        "other": 0,
    }
    for preflight in items:
        for failure in preflight.get("failures", []):
            kind = str(failure.get("kind") or "other") if isinstance(failure, dict) else "other"
            if kind in {"busy_agent", "agent_status_not_idle"}:
                counts["busy agents"] += 1
            elif kind == "blocker":
                counts["blockers"] += 1
            elif kind == "mixed_workspace_cwd":
                counts["mixed-cwd workspaces"] += 1
            elif kind == "unverified_recovery_identity":
                counts["unverified recovery identity"] += 1
            else:
                counts["other"] += 1
    ready = not any(preflight.get("failures") for preflight in items)
    lines = [
        "Summary:",
        f"ready_to_seal {'yes' if ready else 'no'}",
        "failure counts: "
        f"busy agents {counts['busy agents']}; blockers {counts['blockers']}; "
        f"mixed-cwd workspaces {counts['mixed-cwd workspaces']}; "
        f"unverified recovery identity {counts['unverified recovery identity']}; other {counts['other']}",
    ]
    actions = []
    if counts["busy agents"]:
        actions.append("Next: let working or blocked agents finish, then retry preflight.")
    if counts["blockers"]:
        actions.append("Next: review the foreground process and acknowledge only an intended volatile pane.")
    if counts["mixed-cwd workspaces"]:
        actions.append("Next: resolve the mixed-CWD workspace or use its explicit acknowledgement.")
    if counts["unverified recovery identity"]:
        actions.append("Next: run herdr-agent-verify-identity or herdr-agent-capture-status for idle or done panes, then retry.")
    if counts["other"]:
        actions.append("Next: follow the listed failure hints, then retry preflight.")
    if not actions:
        actions.append("Next: retain the ready bundle locally, then restart when ready.")
    lines.extend(actions[:3])
    return "\n".join(lines)


def prepare_restart_recovery_command(args: argparse.Namespace) -> None:
    selected = recovery_sessions(args)
    acknowledgements = recovery_acknowledgements(args.allow_volatile_pane)
    mixed_cwd_acknowledgements = recovery_workspace_acknowledgements(
        getattr(args, "allow_mixed_cwd_workspace", [])
    )
    preflights = [
        recovery_preflight_session(session, acknowledgements, mixed_cwd_acknowledgements)
        for session in selected
    ]
    summary = redacted_preflight_summary(preflights)
    summary_only = getattr(args, "summary_only", False)
    if any(item["failures"] for item in preflights):
        if summary_only:
            print(preflight_console_summary(preflights))
            raise OrganizerError(
                "Restart recovery preflight failed.", suppress_message=True
            )
        print(json.dumps(summary, indent=2))
        print(preflight_failure_details(preflights))
        print(preflight_console_summary(preflights))
        raise OrganizerError("Restart recovery preflight failed. Resolve each named failure or acknowledge only the intended volatile pane.")
    if args.preflight_only:
        if not summary_only:
            print(json.dumps(summary, indent=2))
            print("Preflight passed. No recovery bundle was written.")
        print(preflight_console_summary(preflights))
        return
    captures = [
        stable_recovery_capture(
            session, acknowledgements, args.capture_attempts, mixed_cwd_acknowledgements
        )
        for session in selected
    ]
    bundle_id = write_recovery_bundle(captures)
    if not summary_only:
        print(json.dumps({"bundle_id": bundle_id, "session_count": len(captures), "ready": True}, indent=2))
        print("Recovery bundle sealed. Restart only after retaining this ready bundle locally.")
    print(preflight_console_summary(preflights))


def native_recovery_workspace(
    snapshot: dict[str, Any],
    workspace: dict[str, Any],
    session: str,
    mixed_cwd_acknowledgements: set[str] | None = None,
) -> dict[str, Any]:
    workspace_id = str(workspace.get("workspace_id") or "")
    tabs: list[dict[str, Any]] = []
    layouts: dict[str, dict[str, Any]] = {}
    for index, tab in enumerate(tabs_for_workspace(snapshot, workspace_id)):
        tab_id = str(tab.get("tab_id") or "")
        layout = recovery_layouts({"tabs": [tab]}, session).get(tab_id)
        if not layout:
            raise OrganizerError(f"Could not inspect native tab {tab_id}.")
        layouts[tab_id] = layout
        tabs.append(
            {
                "identity": recovery_identity(session, workspace_id, tab_id),
                "label": tab.get("label") or tab_id,
                "index": index,
                "focused": bool(tab.get("focused")),
                "layout": layout,
                "layout_shape_fingerprint": layout_shape_fingerprint(layout),
                "panes": panes_for_tab(snapshot, tab_id),
            }
        )
    native = {
        "identity": recovery_identity(session, workspace_id),
        "label": workspace.get("label") or workspace_id,
        "cwd": recovery_workspace_cwd(
            snapshot,
            workspace,
            session=session,
            acknowledgements=mixed_cwd_acknowledgements,
            layouts=layouts,
        ),
        "focused": bool(workspace.get("focused")),
        "tabs": tabs,
    }
    native["fingerprint"] = recovery_workspace_fingerprint(native)
    return native


def native_recovery_workspaces(
    snapshot: dict[str, Any], session: str, mixed_cwd_acknowledgements: set[str] | None = None
) -> list[dict[str, Any]]:
    return [
        native_recovery_workspace(snapshot, workspace, session, mixed_cwd_acknowledgements)
        for workspace in snapshot.get("workspaces", [])
        if isinstance(workspace, dict)
    ]


def plan_recovery_session(capture: dict[str, Any]) -> dict[str, Any]:
    session = require_recovery_session(capture.get("session"))
    try:
        snapshot = session_snapshot(session)
    except OrganizerError as error:
        raise OrganizerError(f"Recovery session {session!r} is not attached. Attach it interactively before reconciling: {error}") from error
    mixed_cwd_acknowledgements = {
        str(item)
        for item in capture.get("preflight", {}).get("mixed_cwd_acknowledgements", [])
        if isinstance(item, str)
    }
    native = native_recovery_workspaces(snapshot, session, mixed_cwd_acknowledgements)
    plans: list[dict[str, Any]] = []
    claimed_native_ids: set[str] = set()
    for source in capture.get("workspaces", []):
        if not isinstance(source, dict) or not isinstance(source.get("identity"), dict):
            raise OrganizerError("Recovery bundle contains an invalid workspace capture.")
        source_id = source["identity"].get("workspace_id")
        same_id = [item for item in native if item["identity"].get("workspace_id") == source_id]
        exact = [
            item for item in native
            if item.get("fingerprint") == source.get("fingerprint")
            and item["identity"].get("workspace_id") not in claimed_native_ids
        ]
        if len(same_id) == 1 and same_id[0].get("fingerprint") == source.get("fingerprint"):
            native_id = str(same_id[0]["identity"]["workspace_id"])
            claimed_native_ids.add(native_id)
            plans.append({"source": source, "action": "adopt", "native_workspace_id": native_id})
            continue
        if not same_id and len(exact) == 1:
            native_id = str(exact[0]["identity"]["workspace_id"])
            claimed_native_ids.add(native_id)
            plans.append({"source": source, "action": "adopt", "native_workspace_id": native_id})
            continue
        related = [
            item for item in native
            if item["identity"].get("workspace_id") == source_id or item.get("label") == source.get("label")
        ]
        if same_id or len(exact) > 1 or related:
            plans.append({"source": source, "action": "ambiguous", "candidate_workspace_ids": [item["identity"]["workspace_id"] for item in exact or related]})
            continue
        plans.append({"source": source, "action": "rebuild"})
    return {"session": session, "native_snapshot": snapshot, "workspaces": plans}


def recovery_plan_summary(plans: Iterable[dict[str, Any]]) -> dict[str, Any]:
    sessions: list[dict[str, Any]] = []
    for session_plan in plans:
        counts: dict[str, int] = {}
        for workspace in session_plan["workspaces"]:
            action = str(workspace["action"])
            counts[action] = counts.get(action, 0) + 1
        sessions.append({"session": session_plan["session"], "workspaces": counts})
    return {"sessions": sessions}


def recovery_resume_plans(captures: list[dict[str, Any]], journal: dict[str, Any]) -> list[dict[str, Any]]:
    """Resume the sealed journal rather than reclassifying its marked partial mutations."""
    plans: list[dict[str, Any]] = []
    for capture in captures:
        session = require_recovery_session(capture.get("session"))
        states = journal["sessions"][session]["workspaces"]
        workspaces: list[dict[str, Any]] = []
        for source in capture.get("workspaces", []):
            state = states[recovery_workspace_plan_key(source)]
            workspaces.append(
                {
                    "source": source,
                    "action": state["planned_action"],
                    "native_workspace_id": state.get("native_workspace_id"),
                    "candidate_workspace_ids": state.get("candidate_workspace_ids", []),
                }
            )
        plans.append({"session": session, "workspaces": workspaces})
    return plans


def recovery_journal_path(bundle_id: str) -> Path:
    recovery_bundle_path(bundle_id)
    return RECOVERY_JOURNAL_DIR / f"{bundle_id}.json"


def recovery_lock_path(bundle_id: str) -> Path:
    recovery_bundle_path(bundle_id)
    return RECOVERY_JOURNAL_DIR / f"{bundle_id}.lock"


@contextmanager
def recovery_bundle_lock(bundle_id: str) -> Iterable[None]:
    """Serialize every reconciliation and rollback for one recovery bundle."""
    ensure_private_directory(RECOVERY_JOURNAL_DIR)
    path = recovery_lock_path(bundle_id)
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        os.chmod(path, 0o600)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise OrganizerError("Another reconciliation or rollback is already running for this bundle.") from error
        yield
    finally:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        finally:
            os.close(descriptor)


def write_recovery_journal(path: Path, journal: dict[str, Any]) -> None:
    write_private_json(path, journal)


def recovery_failure_injection(stage: str) -> None:
    """A test seam for proving every persisted journal stage can resume."""
    del stage


def record_recovery_stage(path: Path, journal: dict[str, Any], stage: str) -> None:
    journal["last_stage"] = stage
    journal["updated_at"] = now()
    write_recovery_journal(path, journal)
    recovery_failure_injection(stage)


def recovery_workspace_plan_key(source: dict[str, Any]) -> str:
    identity = source.get("identity")
    if not isinstance(identity, dict):
        raise OrganizerError("Recovery workspace is missing its identity.")
    return recovery_identity_key(identity)


def recovery_workspace_marker(bundle_id: str, source: dict[str, Any]) -> str:
    return recovery_operation_marker(bundle_id, source["identity"], "workspace")


def recovery_tab_marker(bundle_id: str, source_tab: dict[str, Any]) -> str:
    return recovery_operation_marker(bundle_id, source_tab["identity"], "tab")


def new_recovery_tab_state(bundle_id: str, source_tab: dict[str, Any]) -> dict[str, Any]:
    marker = recovery_tab_marker(bundle_id, source_tab)
    return {
        "source_identity": source_tab["identity"],
        "operation_marker": marker,
        "expected_label": recovery_marked_label(source_tab.get("label"), marker),
        "expected_layout_shape": source_tab.get("layout_shape_fingerprint"),
        "status": "planned",
    }


def new_recovery_journal(bundle_id: str, plans: list[dict[str, Any]]) -> dict[str, Any]:
    sessions: dict[str, Any] = {}
    for session_plan in plans:
        workspace_states: dict[str, Any] = {}
        for plan in session_plan["workspaces"]:
            source = plan["source"]
            key = recovery_workspace_plan_key(source)
            marker = recovery_workspace_marker(bundle_id, source)
            workspace_states[key] = {
                "source_identity": source["identity"],
                "planned_action": plan["action"],
                "native_workspace_id": plan.get("native_workspace_id"),
                "candidate_workspace_ids": plan.get("candidate_workspace_ids", []),
                "operation_marker": marker,
                "expected_label": recovery_marked_label(source.get("label"), marker),
                "expected_cwd": source.get("cwd"),
                "status": "planned",
                "tabs": {
                    source_tab_key(source_tab): new_recovery_tab_state(bundle_id, source_tab)
                    for source_tab in source.get("tabs", [])
                    if isinstance(source_tab, dict)
                },
                "agent_outcomes": [],
            }
        sessions[session_plan["session"]] = {"workspaces": workspace_states, "verification": None}
    return {
        "schema_version": RECOVERY_SCHEMA_VERSION,
        "bundle_id": bundle_id,
        "created_at": now(),
        "updated_at": now(),
        "status": "prepared",
        "sessions": sessions,
    }


def validate_recovery_journal(path: Path, bundle_id: str, captures: list[dict[str, Any]]) -> dict[str, Any]:
    if path.parent != RECOVERY_JOURNAL_DIR or not path.is_file():
        raise OrganizerError("Recovery journal path is invalid.")
    if (RECOVERY_JOURNAL_DIR.stat().st_mode & 0o777) != 0o700 or (path.stat().st_mode & 0o777) != 0o600:
        raise OrganizerError("Recovery journal permissions are not private.")
    journal = read_json(path, {})
    if not isinstance(journal, dict) or journal.get("schema_version") != RECOVERY_SCHEMA_VERSION or journal.get("bundle_id") != bundle_id:
        raise OrganizerError("Existing recovery journal does not match this bundle schema.")
    if not isinstance(journal.get("status"), str) or not isinstance(journal.get("created_at"), str) or not isinstance(journal.get("updated_at"), str):
        raise OrganizerError("Recovery journal has an invalid root schema.")
    sessions = journal.get("sessions")
    expected_sessions = {require_recovery_session(capture.get("session")) for capture in captures}
    if not isinstance(sessions, dict) or set(sessions) != expected_sessions:
        raise OrganizerError("Recovery journal session scope does not match the sealed bundle.")
    for capture in captures:
        session = require_recovery_session(capture.get("session"))
        session_state = sessions.get(session)
        if not isinstance(session_state, dict) or not isinstance(session_state.get("workspaces"), dict):
            raise OrganizerError("Recovery journal has an invalid session state.")
        if session_state.get("verification") is not None and not isinstance(session_state.get("verification"), dict):
            raise OrganizerError("Recovery journal has an invalid verification state.")
        workspace_focus = session_state.get("workspace_focus")
        if workspace_focus is not None and (
            not isinstance(workspace_focus, dict)
            or workspace_focus.get("source_identity") not in [source.get("identity") for source in capture.get("workspaces", [])]
            or not isinstance(workspace_focus.get("workspace_id"), str)
            or workspace_focus.get("status") not in {"focus_intent", "focused", "already_focused"}
        ):
            raise OrganizerError("Recovery journal workspace-focus state is invalid.")
        states = session_state["workspaces"]
        expected_workspace_keys = {recovery_workspace_plan_key(source) for source in capture.get("workspaces", [])}
        if set(states) != expected_workspace_keys:
            raise OrganizerError("Recovery journal workspace scope does not match the sealed bundle.")
        for source in capture.get("workspaces", []):
            state = states.get(recovery_workspace_plan_key(source))
            if not isinstance(state, dict) or state.get("source_identity") != source.get("identity"):
                raise OrganizerError("Recovery journal workspace ownership binding is invalid.")
            marker = recovery_workspace_marker(bundle_id, source)
            if state.get("operation_marker") != marker or state.get("expected_label") != recovery_marked_label(source.get("label"), marker):
                raise OrganizerError("Recovery journal workspace marker binding is invalid.")
            if state.get("expected_cwd") != source.get("cwd") or state.get("planned_action") not in {"adopt", "rebuild", "ambiguous"}:
                raise OrganizerError("Recovery journal workspace state is invalid.")
            if not isinstance(state.get("status"), str) or not isinstance(state.get("agent_outcomes"), list):
                raise OrganizerError("Recovery journal workspace progress state is invalid.")
            for field in ("created_workspace_id", "initial_tab_id", "native_workspace_id"):
                if state.get(field) is not None and not isinstance(state.get(field), str):
                    raise OrganizerError("Recovery journal workspace ID state is invalid.")
            rollback = state.get("rollback")
            if rollback is not None and (
                not isinstance(rollback, dict)
                or rollback.get("status") not in {"close_intent", "closed", "closed_recovered"}
                or rollback.get("workspace_id") != state.get("created_workspace_id")
            ):
                raise OrganizerError("Recovery journal rollback state is invalid.")
            tabs = state.get("tabs")
            if not isinstance(tabs, dict):
                raise OrganizerError("Recovery journal tab state is invalid.")
            expected_tab_keys = {source_tab_key(tab) for tab in source.get("tabs", [])}
            if set(tabs) != expected_tab_keys:
                raise OrganizerError("Recovery journal tab scope does not match the sealed bundle.")
            for source_tab in source.get("tabs", []):
                tab = tabs.get(source_tab_key(source_tab))
                marker = recovery_tab_marker(bundle_id, source_tab)
                if (
                    not isinstance(tab, dict)
                    or tab.get("source_identity") != source_tab.get("identity")
                    or tab.get("operation_marker") != marker
                    or tab.get("expected_label") != recovery_marked_label(source_tab.get("label"), marker)
                    or tab.get("expected_layout_shape") != source_tab.get("layout_shape_fingerprint")
                    or not isinstance(tab.get("status"), str)
                    or (tab.get("destination_tab_id") is not None and not isinstance(tab.get("destination_tab_id"), str))
                ):
                    raise OrganizerError("Recovery journal tab marker binding is invalid.")
    return journal


def load_existing_recovery_journal(bundle_id: str, captures: list[dict[str, Any]]) -> tuple[Path, dict[str, Any]] | None:
    path = recovery_journal_path(bundle_id)
    if not path.exists():
        return None
    return path, validate_recovery_journal(path, bundle_id, captures)


def load_or_create_recovery_journal(
    bundle_id: str, captures: list[dict[str, Any]], plans: list[dict[str, Any]]
) -> tuple[Path, dict[str, Any]]:
    ensure_private_directory(RECOVERY_JOURNAL_DIR)
    path = recovery_journal_path(bundle_id)
    if path.exists():
        return path, validate_recovery_journal(path, bundle_id, captures)
    journal = new_recovery_journal(bundle_id, plans)
    write_recovery_journal(path, journal)
    return path, journal


def source_tab_key(tab: dict[str, Any]) -> str:
    identity = tab.get("identity")
    if not isinstance(identity, dict):
        raise OrganizerError("Recovery tab is missing its identity.")
    return recovery_identity_key(identity)


def snapshot_tab_ids(snapshot: dict[str, Any], workspace_id: str) -> set[str]:
    return {str(item["tab_id"]) for item in tabs_for_workspace(snapshot, workspace_id) if item.get("tab_id")}


def verified_marked_workspace(snapshot: dict[str, Any], state: dict[str, Any]) -> dict[str, Any] | None:
    candidates = marked_recovery_workspaces(snapshot, state)
    workspace_id = state.get("created_workspace_id")
    if workspace_id:
        candidates = [item for item in candidates if item.get("workspace_id") == workspace_id]
    return candidates[0] if candidates else None


def marked_recovery_workspaces(snapshot: dict[str, Any], state: dict[str, Any]) -> list[dict[str, Any]]:
    candidates = [
        item
        for item in snapshot.get("workspaces", [])
        if isinstance(item, dict)
        and item.get("label") == state.get("expected_label")
        and recovery_workspace_cwd(snapshot, item) == state.get("expected_cwd")
    ]
    if len(candidates) > 1:
        raise OrganizerError("Multiple workspaces carry this recovery operation marker. Manual repair is required.")
    return candidates


def snapshot_workspace_with_id(snapshot: dict[str, Any], workspace_id: str) -> dict[str, Any] | None:
    for workspace in snapshot.get("workspaces", []):
        if isinstance(workspace, dict) and workspace.get("workspace_id") == workspace_id:
            return workspace
    return None


def verify_created_workspace(snapshot: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    workspace = verified_marked_workspace(snapshot, state)
    if not workspace or not isinstance(workspace.get("workspace_id"), str):
        raise OrganizerError(
            "Herdr did not retain the recovery workspace operation marker. Stop for manual repair; do not retry."
        )
    state["created_workspace_id"] = str(workspace["workspace_id"])
    return workspace


def journal_recover_created_workspace(session: str, state: dict[str, Any], snapshot: dict[str, Any]) -> bool:
    del session
    if not isinstance(state.get("workspace_create_intent"), dict):
        return False
    workspace = verified_marked_workspace(snapshot, state)
    if not workspace:
        return False
    state["created_workspace_id"] = str(workspace["workspace_id"])
    tabs = snapshot_tab_ids(snapshot, state["created_workspace_id"])
    if len(tabs) != 1:
        raise OrganizerError(
            "A marked recovery workspace has an unexpected initial-tab set. Stop for manual repair."
        )
    state["initial_tab_id"] = next(iter(tabs))
    state["status"] = "workspace_created_recovered"
    return True


def verified_marked_tab(
    session: str, source_tab: dict[str, Any], tab_state: dict[str, Any], workspace_id: str, snapshot: dict[str, Any]
) -> tuple[str, dict[str, Any]] | None:
    candidates = [
        tab for tab in tabs_for_workspace(snapshot, workspace_id)
        if tab.get("label") == tab_state.get("expected_label")
        and (not tab_state.get("destination_tab_id") or tab.get("tab_id") == tab_state.get("destination_tab_id"))
    ]
    if len(candidates) > 1:
        raise OrganizerError("Multiple tabs carry this recovery operation marker. Manual repair is required.")
    if not candidates:
        return None
    tab_id = str(candidates[0].get("tab_id") or "")
    layout = socket_call(session, "layout.export", {"tab_id": tab_id}).get("layout")
    if not isinstance(layout, dict) or layout_shape_fingerprint(layout) != tab_state.get("expected_layout_shape"):
        raise OrganizerError("A marked recovery tab has the wrong layout shape. Stop for manual repair.")
    return tab_id, layout


def journal_recover_created_tab(
    session: str, source_tab: dict[str, Any], tab_state: dict[str, Any], workspace_id: str
) -> bool:
    intent = tab_state.get("layout_apply_intent")
    if not isinstance(intent, dict):
        return False
    snapshot = session_snapshot(session)
    recovered = verified_marked_tab(session, source_tab, tab_state, workspace_id, snapshot)
    if not recovered:
        return False
    tab_id, layout = recovered
    tab_state.update(
        {
            "destination_tab_id": tab_id,
            "pane_map": matching_pane_map(source_tab["layout"].get("root"), layout.get("root")),
            "status": "layout_created_recovered",
        }
    )
    return True


def rebuild_recovery_workspace(
    journal_path: Path, journal: dict[str, Any], session: str, source: dict[str, Any], state: dict[str, Any]
) -> None:
    session_state = journal["sessions"][session]
    snapshot = session_snapshot(session)
    created_workspace_id = state.get("created_workspace_id")
    if isinstance(created_workspace_id, str):
        if not verified_marked_workspace(snapshot, state):
            raise OrganizerError(
                "A journal-created workspace no longer verifies its recovery marker. Stop for manual repair."
            )
    else:
        if journal_recover_created_workspace(session, state, snapshot):
            record_recovery_stage(journal_path, journal, "workspace_created_recovered")
        if not state.get("created_workspace_id"):
            state["workspace_create_intent"] = {
                "operation_marker": state["operation_marker"],
                "expected_label": state["expected_label"],
                "expected_cwd": state["expected_cwd"],
            }
            state["status"] = "workspace_create_intent"
            record_recovery_stage(journal_path, journal, "workspace_create_intent")
            command = ["workspace", "create", "--label", state["expected_label"]]
            if isinstance(source.get("cwd"), str) and source["cwd"]:
                command.extend(["--cwd", source["cwd"]])
            created = result_of(run_json(command, session))
            state["created_workspace_id"] = extract_workspace_id(created)
            state["initial_tab_id"] = extract_tab_id(created)
            current = session_snapshot(session)
            owned = verify_created_workspace(current, state)
            if state["initial_tab_id"] not in snapshot_tab_ids(current, str(owned["workspace_id"])):
                raise OrganizerError("Herdr returned an initial tab outside the marked recovery workspace. Manual repair is required.")
            state["status"] = "workspace_created"
            record_recovery_stage(journal_path, journal, "workspace_created")
    workspace_id = str(state["created_workspace_id"])
    captured_tabs = source.get("tabs", [])
    for position, source_tab in enumerate(captured_tabs):
        if not isinstance(source_tab, dict):
            raise OrganizerError("Recovery bundle contains an invalid tab.")
        tab_key = source_tab_key(source_tab)
        tab_state = state["tabs"].get(tab_key)
        if not isinstance(tab_state, dict):
            raise OrganizerError("Recovery journal is missing a tab operation marker.")
        if tab_state.get("destination_tab_id"):
            if not verified_marked_tab(session, source_tab, tab_state, workspace_id, session_snapshot(session)):
                raise OrganizerError("A journal-created tab no longer verifies its recovery marker. Stop for manual repair.")
            continue
        if journal_recover_created_tab(session, source_tab, tab_state, workspace_id):
            record_recovery_stage(journal_path, journal, "layout_created_recovered")
            continue
        current = session_snapshot(session)
        reuse_initial = position == 0
        if reuse_initial:
            initial_tab_id = state.get("initial_tab_id")
            if not isinstance(initial_tab_id, str):
                choices = snapshot_tab_ids(current, workspace_id)
                if len(choices) != 1:
                    raise OrganizerError("Could not identify the initial tab for a recovery-created workspace.")
                initial_tab_id = next(iter(choices))
                state["initial_tab_id"] = initial_tab_id
            params = {"tab_id": initial_tab_id, "tab_label": source_tab.get("label"), "focus": False, "root": source_tab["layout"].get("root")}
        else:
            params = {"workspace_id": workspace_id, "tab_label": source_tab.get("label"), "focus": False, "root": source_tab["layout"].get("root")}
        tab_state["layout_apply_intent"] = {"operation_marker": tab_state["operation_marker"], "reuse_initial_tab": reuse_initial}
        tab_state["status"] = "layout_apply_intent"
        record_recovery_stage(journal_path, journal, "layout_apply_intent")
        params["tab_label"] = tab_state["expected_label"]
        params["focus"] = bool(source_tab.get("focused"))
        applied = socket_call(session, "layout.apply", params)
        layout = applied.get("layout")
        if not isinstance(layout, dict) or not layout.get("tab_id"):
            raise OrganizerError("Herdr did not return a rebuilt layout after recovery mutation.")
        tab_state["destination_tab_id"] = str(layout["tab_id"])
        verified = verified_marked_tab(session, source_tab, tab_state, workspace_id, session_snapshot(session))
        if not verified:
            raise OrganizerError("Herdr did not retain the recovery tab operation marker. Stop for manual repair; do not retry.")
        _tab_id, verified_layout = verified
        tab_state.update(
            {
                "pane_map": matching_pane_map(source_tab["layout"].get("root"), verified_layout.get("root")),
                "status": "layout_created",
            }
        )
        record_recovery_stage(journal_path, journal, "layout_created")
    state["status"] = "layouts_rebuilt"
    session_state["last_workspace"] = state["source_identity"]
    record_recovery_stage(journal_path, journal, "layouts_rebuilt")


def snapshot_has_exclusive_workspace_focus(snapshot: dict[str, Any], workspace_id: str) -> bool:
    focused = [
        str(workspace.get("workspace_id"))
        for workspace in snapshot.get("workspaces", [])
        if isinstance(workspace, dict) and workspace.get("focused") and workspace.get("workspace_id")
    ]
    return focused == [workspace_id]


def restore_recovery_session_focus(
    journal_path: Path, journal: dict[str, Any], session: str, capture: dict[str, Any]
) -> None:
    """Restore the source's active workspace after all rebuilt layouts exist."""
    session_state = journal["sessions"][session]
    workspace_states = session_state["workspaces"]
    sources = [source for source in capture.get("workspaces", []) if isinstance(source, dict)]
    if not any(
        workspace_states.get(recovery_workspace_plan_key(source), {}).get("planned_action") == "rebuild"
        for source in sources
    ):
        return
    focused_sources = [source for source in sources if source.get("focused")]
    if not focused_sources:
        return
    if len(focused_sources) != 1:
        raise OrganizerError("Recovery bundle does not identify exactly one focused workspace for this session.")
    source = focused_sources[0]
    state = workspace_states[recovery_workspace_plan_key(source)]
    target_id = state.get("native_workspace_id") if state.get("planned_action") == "adopt" else state.get("created_workspace_id")
    if not isinstance(target_id, str) or not target_id:
        raise OrganizerError("Recovery journal has no target workspace for the focused source workspace.")
    focus_state = session_state.setdefault("workspace_focus", {})
    if not isinstance(focus_state, dict):
        raise OrganizerError("Recovery journal workspace-focus state is invalid.")
    focus_state.update(
        {
            "source_identity": source["identity"],
            "workspace_id": target_id,
            "status": "focus_intent",
        }
    )
    current = session_snapshot(session)
    if snapshot_has_exclusive_workspace_focus(current, target_id):
        focus_state["status"] = "already_focused"
        record_recovery_stage(journal_path, journal, "workspace_focus_verified")
        return
    record_recovery_stage(journal_path, journal, "workspace_focus_intent")
    run_json(["workspace", "focus", target_id], session)
    if not snapshot_has_exclusive_workspace_focus(session_snapshot(session), target_id):
        raise OrganizerError("Herdr did not restore the expected recovery workspace focus. Stop for manual repair.")
    focus_state["status"] = "focused"
    record_recovery_stage(journal_path, journal, "workspace_focused")


def recovery_pane_map(state: dict[str, Any]) -> dict[str, str]:
    result: dict[str, str] = {}
    for tab in state.get("tabs", {}).values():
        if not isinstance(tab, dict):
            continue
        mapping = tab.get("pane_map")
        if not isinstance(mapping, dict):
            continue
        for source_pane, target_pane in mapping.items():
            if source_pane in result or not isinstance(target_pane, str):
                raise OrganizerError("Recovery journal has a duplicate or invalid pane map.")
            result[str(source_pane)] = target_pane
    return result


def native_agent_already_recovered(pane: dict[str, Any], restore: dict[str, Any]) -> bool:
    expected = restore.get("session_id")
    native = pane.get("agent_session")
    if isinstance(native, dict) and native.get("value") == expected:
        return True
    return pane.get("agent") == restore.get("client") and pane.get("agent_status") in {"working", "blocked"}


def dispatch_recovery_agents(
    journal_path: Path, journal: dict[str, Any], session: str, source: dict[str, Any], state: dict[str, Any], enabled: bool
) -> None:
    if state.get("planned_action") == "adopt":
        state["agent_outcomes"] = [{"status": "adopted_native", "dispatch": "not_needed"}]
        return
    pane_map = recovery_pane_map(state)
    live = {str(pane.get("pane_id")): pane for pane in session_snapshot(session).get("panes", []) if isinstance(pane, dict)}
    outcomes = state.setdefault("agent_outcomes", [])
    known = {str(item.get("source_pane_id")): item for item in outcomes if isinstance(item, dict) and item.get("source_pane_id")}
    for tab in source.get("tabs", []):
        for pane in tab.get("panes", []):
            restore = pane.get("agent_restore", {}) if isinstance(pane, dict) else {}
            if not is_trusted_restore(restore):
                continue
            source_pane = str(restore.get("source_pane_id") or pane.get("identity", {}).get("pane_id") or "")
            if not source_pane or source_pane in known:
                continue
            target_pane = pane_map.get(source_pane)
            if not target_pane:
                outcomes.append({"source_pane_id": source_pane, "status": "unmapped", "dispatch": "not_sent"})
                continue
            target = live.get(target_pane, {})
            if native_agent_already_recovered(target, restore):
                outcomes.append({"source_pane_id": source_pane, "pane_id": target_pane, "status": "native_recovered", "dispatch": "not_sent"})
                continue
            if not enabled:
                outcomes.append({"source_pane_id": source_pane, "pane_id": target_pane, "status": "resume_not_requested", "dispatch": "not_sent"})
                continue
            command = restore.get("resume_command")
            if not isinstance(command, str) or not command:
                outcomes.append({"source_pane_id": source_pane, "pane_id": target_pane, "status": "unavailable", "dispatch": "not_sent"})
                continue
            outcomes.append({"source_pane_id": source_pane, "pane_id": target_pane, "status": "resume_intent", "dispatch": "pending"})
            record_recovery_stage(journal_path, journal, "resume_intent")
            run_command(["pane", "run", target_pane, command], session)
            outcomes[-1].update({"status": "resume_dispatched", "dispatch": "sent", "dispatched_at": now()})
            record_recovery_stage(journal_path, journal, "resume_dispatched")


def recovery_duplicate_fingerprint(workspace: dict[str, Any]) -> str:
    material = {
        "label": normalized_recovery_label(workspace.get("label")),
        "cwd": workspace.get("cwd"),
        "tabs": [
            {
                "label": normalized_recovery_label(tab.get("label")),
                "index": tab.get("index"),
                "layout_shape": tab.get("layout_shape_fingerprint"),
            }
            for tab in workspace.get("tabs", [])
        ],
    }
    return hashlib.sha256(json.dumps(material, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def expected_target_label(source: dict[str, Any], state: dict[str, Any]) -> Any:
    return source.get("label") if state.get("planned_action") == "adopt" else state.get("expected_label")


def verify_recovery_session(
    session: str, capture: dict[str, Any], journal: dict[str, Any]
) -> dict[str, Any]:
    snapshot = session_snapshot(session)
    workspace_states = journal["sessions"][session]["workspaces"]
    expected_counts = {"workspaces": len(capture.get("workspaces", [])), "tabs": 0, "panes": 0}
    actual_counts = {"workspaces": 0, "tabs": 0, "panes": 0}
    failures: list[str] = []
    notes: list[dict[str, Any]] = []
    mixed_cwd_acknowledgements = {
        str(item)
        for item in capture.get("preflight", {}).get("mixed_cwd_acknowledgements", [])
        if isinstance(item, str)
    }
    native_workspaces = native_recovery_workspaces(snapshot, session, mixed_cwd_acknowledgements)
    native_by_id = {str(item["identity"].get("workspace_id")): item for item in native_workspaces}
    target_ids: set[str] = set()
    for source in capture.get("workspaces", []):
        expected_counts["tabs"] += len(source.get("tabs", []))
        expected_counts["panes"] += sum(len(tab.get("panes", [])) for tab in source.get("tabs", []))
        state = workspace_states.get(recovery_workspace_plan_key(source), {})
        target_id = state.get("native_workspace_id") if state.get("planned_action") == "adopt" else state.get("created_workspace_id")
        if source.get("mixed_cwd_acknowledged") and state.get("planned_action") == "rebuild":
            notes.append(
                {
                    "kind": "mixed_cwd_panes_not_restored",
                    "identity": source.get("identity"),
                    "message": "Per-pane CWDs were not restored because layout.apply has no per-pane CWD support.",
                }
            )
        target = native_by_id.get(str(target_id))
        if not target:
            failures.append("expected_workspace_missing")
            continue
        target_ids.add(str(target_id))
        actual_counts["workspaces"] += 1
        target_tabs = target.get("tabs", [])
        actual_counts["tabs"] += len(target_tabs)
        actual_counts["panes"] += sum(len(tab.get("panes", [])) for tab in target_tabs)
        if target.get("cwd") != source.get("cwd") or recovery_path_issue(
            target.get("cwd"), "missing_workspace_cwd", recovery_identity(session, str(target_id))
        ):
            failures.append("workspace_cwd_mismatch")
        if target.get("label") != expected_target_label(source, state):
            failures.append("workspace_label_mismatch")
        if bool(target.get("focused")) != bool(source.get("focused")):
            failures.append("workspace_focus_mismatch")
        if len(target_tabs) != len(source.get("tabs", [])):
            failures.append("tab_count_mismatch")
        for index, source_tab in enumerate(source.get("tabs", [])):
            if index >= len(target_tabs):
                break
            target_tab = target_tabs[index]
            tab_state = state.get("tabs", {}).get(source_tab_key(source_tab), {})
            if target_tab.get("index") != source_tab.get("index"):
                failures.append("tab_order_mismatch")
            expected_tab_label = source_tab.get("label") if state.get("planned_action") == "adopt" else tab_state.get("expected_label")
            if target_tab.get("label") != expected_tab_label:
                failures.append("tab_label_mismatch")
            if target_tab.get("layout_shape_fingerprint") != source_tab.get("layout_shape_fingerprint"):
                failures.append("layout_shape_mismatch")
            if bool(target_tab.get("focused")) != bool(source_tab.get("focused")):
                failures.append("tab_focus_mismatch")
            for pane in target_tab.get("panes", []):
                if recovery_path_issue(
                    pane.get("foreground_cwd") or pane.get("cwd"), "missing_pane_cwd",
                    recovery_identity(session, str(target_id), str(target_tab["identity"].get("tab_id")), str(pane.get("pane_id") or "")),
                ):
                    failures.append("pane_cwd_missing")
        maps = recovery_pane_map(state) if state.get("planned_action") != "adopt" else {}
        if len(set(maps.values())) != len(maps):
            failures.append("duplicate_pane_map")
        live = {str(item.get("pane_id")): item for item in snapshot.get("panes", []) if isinstance(item, dict)}
        for outcome in state.get("agent_outcomes", []):
            if outcome.get("dispatch") == "sent":
                target_pane = live.get(str(outcome.get("pane_id")), {})
                outcome["observed"] = bool(target_pane.get("agent"))
                outcome["recovery_observation"] = "observed_agent" if outcome["observed"] else "not_observed_yet"
    if expected_counts != actual_counts:
        failures.append("count_mismatch")
    expected_duplicates: dict[str, int] = {}
    for source in capture.get("workspaces", []):
        fingerprint = recovery_duplicate_fingerprint(source)
        expected_duplicates[fingerprint] = expected_duplicates.get(fingerprint, 0) + 1
    actual_duplicates: dict[str, int] = {}
    for workspace in native_workspaces:
        fingerprint = recovery_duplicate_fingerprint(workspace)
        if fingerprint in expected_duplicates:
            actual_duplicates[fingerprint] = actual_duplicates.get(fingerprint, 0) + 1
    if actual_duplicates != expected_duplicates:
        failures.append("duplicate_bundle_fingerprint")
    return {
        "verified_at": now(),
        "expected_counts": expected_counts,
        "actual_counts": actual_counts,
        "failures": sorted(set(failures)),
        "notes": notes,
        "post_boot_snapshot": snapshot,
    }


def execute_recovery_reconciliation(
    bundle_id: str,
    captures: list[dict[str, Any]],
    plans: list[dict[str, Any]],
    resume_agents: bool,
    existing_journal: tuple[Path, dict[str, Any]] | None = None,
) -> dict[str, Any]:
    journal_path, journal = existing_journal or load_or_create_recovery_journal(bundle_id, captures, plans)
    for capture in captures:
        session = require_recovery_session(capture.get("session"))
        states = journal["sessions"].get(session, {}).get("workspaces", {})
        for plan in next(item for item in plans if item["session"] == session)["workspaces"]:
            source = plan["source"]
            state = states.get(recovery_workspace_plan_key(source))
            if not state:
                raise OrganizerError("Recovery journal is missing a planned workspace.")
            if state.get("planned_action") == "ambiguous":
                raise OrganizerError("Recovery journal contains an ambiguous workspace. It cannot rebuild automatically.")
            if state.get("planned_action") == "adopt":
                state["status"] = "adopted"
                record_recovery_stage(journal_path, journal, "workspace_adopted")
            else:
                rebuild_recovery_workspace(journal_path, journal, session, source, state)
            dispatch_recovery_agents(journal_path, journal, session, source, state, resume_agents)
        restore_recovery_session_focus(journal_path, journal, session, capture)
        verification = verify_recovery_session(session, capture, journal)
        journal["sessions"][session]["verification"] = verification
        record_recovery_stage(journal_path, journal, "session_verified")
    journal["status"] = "completed" if not any(
        session.get("verification", {}).get("failures") for session in journal["sessions"].values()
    ) else "verification_failed"
    record_recovery_stage(journal_path, journal, "reconciliation_completed")
    return journal


def recovery_reconciliation_plans(
    captures: list[dict[str, Any]], existing_journal: tuple[Path, dict[str, Any]] | None
) -> list[dict[str, Any]]:
    if not existing_journal:
        return [plan_recovery_session(capture) for capture in captures]
    for capture in captures:
        session = require_recovery_session(capture.get("session"))
        try:
            session_snapshot(session)
        except OrganizerError as error:
            raise OrganizerError(
                f"Recovery session {session!r} is not attached. Attach it interactively before reconciling: {error}"
            ) from error
    return recovery_resume_plans(captures, existing_journal[1])


def reconcile_all_command(args: argparse.Namespace) -> None:
    _path, _manifest, captures = load_recovery_bundle(args.bundle)
    existing_journal = load_existing_recovery_journal(args.bundle, captures)
    if not args.confirm:
        plans = recovery_reconciliation_plans(captures, existing_journal)
        summary = recovery_plan_summary(plans)
        print(json.dumps(summary, indent=2))
        print(f"Preview only. Re-run with --confirm {args.bundle!r} after attaching every bundled named session.")
        return
    if args.confirm != args.bundle:
        raise OrganizerError(f"Reconcile requires --confirm {args.bundle!r}.")
    with recovery_bundle_lock(args.bundle):
        # Reload under the mutation lock so a concurrent confirmed command
        # cannot change the persisted plan between preview and execution.
        existing_journal = load_existing_recovery_journal(args.bundle, captures)
        plans = recovery_reconciliation_plans(captures, existing_journal)
        summary = recovery_plan_summary(plans)
        ambiguous = [plan for session in plans for plan in session["workspaces"] if plan["action"] == "ambiguous"]
        if ambiguous:
            if not args.copy_ambiguous:
                print(json.dumps(summary, indent=2))
                raise OrganizerError("Ambiguous native workspaces were not rebuilt. Review them or choose a deliberate extra copy.")
            if existing_journal:
                raise OrganizerError("A persisted ambiguous recovery journal requires manual repair; it cannot be converted into a copy.")
            if args.confirm_extra != f"copy:{args.bundle}":
                raise OrganizerError(f"A deliberate extra copy requires --confirm-extra {'copy:' + args.bundle!r}.")
            for plan in ambiguous:
                plan["action"] = "rebuild"
        journal = execute_recovery_reconciliation(
            args.bundle, captures, plans, args.resume_agents, existing_journal=existing_journal
        )
    output = {"bundle_id": args.bundle, "status": journal["status"], "sessions": []}
    for session, state in journal["sessions"].items():
        verification = state.get("verification") or {}
        output["sessions"].append(
            {
                "session": session,
                "verification_failures": verification.get("failures", []),
                "verification_notes": verification.get("notes", []),
                "agent_dispatches": sum(
                    1
                    for workspace in state["workspaces"].values()
                    for outcome in workspace.get("agent_outcomes", [])
                    if outcome.get("dispatch") == "sent"
                ),
            }
        )
    print(json.dumps(output, indent=2))
    print("Agent dispatch and observed recovery are recorded separately in the private reconciliation journal.")


def recovery_rollback_workspaces(
    captures: list[dict[str, Any]], journal: dict[str, Any]
) -> list[tuple[str, dict[str, Any], dict[str, Any]]]:
    created: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
    for capture in captures:
        session = require_recovery_session(capture.get("session"))
        states = journal["sessions"][session]["workspaces"]
        for source in capture.get("workspaces", []):
            state = states[recovery_workspace_plan_key(source)]
            if state.get("planned_action") == "rebuild" and isinstance(state.get("created_workspace_id"), str):
                created.append((session, source, state))
    return created


def rollback_recovery_workspaces(
    journal_path: Path, journal: dict[str, Any], captures: list[dict[str, Any]]
) -> int:
    created = recovery_rollback_workspaces(captures, journal)
    for session, source, state in created:
        snapshot = session_snapshot(session)  # Refuse unattached sessions before any mutation.
        rollback = state.get("rollback")
        created_workspace_id = state["created_workspace_id"]
        if isinstance(rollback, dict) and rollback.get("status") == "close_intent":
            live_created = snapshot_workspace_with_id(snapshot, created_workspace_id)
            if not live_created:
                if marked_recovery_workspaces(snapshot, state):
                    raise OrganizerError(
                        "A close-intent recovery operation marker remains after its created workspace ID disappeared. "
                        "Stop for manual repair."
                    )
                state["rollback"] = {
                    "status": "closed_recovered",
                    "workspace_id": created_workspace_id,
                    "closed_at": now(),
                }
                record_recovery_stage(journal_path, journal, "rollback_workspace_closed_recovered")
                continue
            if not verified_marked_workspace(snapshot, state):
                raise OrganizerError(
                    "A close-intent recovery workspace still exists but no longer verifies its operation marker. "
                    "Stop for manual repair."
                )
        marked = marked_recovery_workspaces(snapshot, state)
        if isinstance(rollback, dict) and rollback.get("status") in {"closed", "closed_recovered"}:
            if snapshot_workspace_with_id(snapshot, created_workspace_id):
                raise OrganizerError(
                    "A recovery workspace recorded as closed still exists. Stop for manual repair."
                )
            if marked:
                raise OrganizerError(
                    "A workspace recorded as closed still carries this recovery marker. Stop for manual repair."
                )
            continue
        workspace = verify_created_workspace(snapshot, state)
        workspace_id = str(workspace["workspace_id"])
        for source_tab in source.get("tabs", []):
            tab_state = state["tabs"][source_tab_key(source_tab)]
            if not verified_marked_tab(session, source_tab, tab_state, workspace_id, snapshot):
                raise OrganizerError("Recovery tab ownership marker is missing. Rollback refused; manual repair is required.")
        state["rollback"] = {
            "status": "close_intent",
            "workspace_id": workspace_id,
            "started_at": now(),
        }
        record_recovery_stage(journal_path, journal, "rollback_workspace_close_intent")
        run_json(["workspace", "close", workspace_id], session)
        confirmed = session_snapshot(session)
        if snapshot_workspace_with_id(confirmed, workspace_id):
            raise OrganizerError("Herdr did not close the recovery workspace ID. Stop for manual repair.")
        if marked_recovery_workspaces(confirmed, state):
            raise OrganizerError("Herdr did not close the marked recovery workspace. Stop for manual repair.")
        state["rollback"] = {
            "status": "closed",
            "workspace_id": workspace_id,
            "closed_at": now(),
        }
        record_recovery_stage(journal_path, journal, "rollback_workspace_closed")
    journal["status"] = "rolled_back"
    journal["rolled_back_at"] = now()
    record_recovery_stage(journal_path, journal, "rollback_completed")
    return len(created)


def rollback_reconcile_command(args: argparse.Namespace) -> None:
    _path, _manifest, captures = load_recovery_bundle(args.bundle)
    existing = load_existing_recovery_journal(args.bundle, captures)
    if not existing:
        raise OrganizerError("No reconciliation journal exists for this bundle.")
    if not args.confirm:
        created = recovery_rollback_workspaces(captures, existing[1])
        print(json.dumps({"bundle_id": args.bundle, "created_workspace_count": len(created)}, indent=2))
        print(f"Preview only. Re-run with --confirm {args.bundle!r} to close only workspaces created by this journal.")
        return
    if args.confirm != args.bundle:
        raise OrganizerError(f"Rollback requires --confirm {args.bundle!r}.")
    with recovery_bundle_lock(args.bundle):
        existing = load_existing_recovery_journal(args.bundle, captures)
        if not existing:
            raise OrganizerError("No reconciliation journal exists for this bundle.")
        journal_path, journal = existing
        created_count = rollback_recovery_workspaces(journal_path, journal, captures)
    print(f"Rolled back {created_count} workspace(s) created by this recovery journal. Adopted native workspaces were not touched.")


# ---- handoff-restart: ask one Claude pane to save a handoff, then restart that session with /clear ----
#
# Every step is gated on the one before it and re-reads the live pane first. Nothing typed is ever typed twice, a pane
# that stops mid-way is reported and left alone, and the run record holds no transcript text and no full session id.
# Spec: send-and-restart-spec r8 section 3.

HANDOFF_REQUEST = (
    '/handoff to restart this session with cleaner context. Before you finish, stop every background task and '
    'scheduled job you started and list each under a "## Restart list" heading in the handoff document, with the '
    'exact command that starts it again or "not needed: <why>". End your reply with one line: '
    "HANDOFF_DOC: <absolute path of the document>"
)
HANDOFF_REQUEST_ANCHOR = "Before you finish, stop every background task and scheduled job you started"
HANDOFF_RESUME_TEXT = 'Read {path} and continue. First start every entry under "## Restart list" again.'
HANDOFF_MARKER = re.compile(r"^HANDOFF_DOC: (/[A-Za-z0-9._/-]+\.md)$")
HANDOFF_PANE_REF = re.compile(r"^(?P<pane>[A-Za-z0-9][A-Za-z0-9_.:-]*):(?P<id8>[A-Za-z0-9-]{8})$")
HANDOFF_RUN_DIR = STATE_DIR / "handoff-runs"
HANDOFF_RUN_ID_PATTERN = re.compile(r"^handoff-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}$")
HANDOFF_TIMESCALE_ENV = "HERDR_ORGANIZER_HANDOFF_TIMESCALE"
HANDOFF_TAIL_BYTES = 1_000_000
HANDOFF_MAX_DOCUMENT_BYTES = 1_000_000
HANDOFF_MAX_PARALLEL = 4
HANDOFF_QUIET_STATUSES = {"idle", "done"}
HANDOFF_WATCHER_BEAT_GRACE = 300
HANDOFF_GAUGE_TIMEOUT = 10
HANDOFF_TASK_WORKSPACE = re.compile(r"^└ \S.* · p:\S+")
# A border of Claude's input box. The second form is the top border of a named or branched session, which holds the name: `──── research-merge ─`.
HANDOFF_RULE = re.compile(r"^(?:─{20,}|─{4,} \S(?:.*\S)? ─+)\s*$")
HANDOFF_REASON_TEXT = {
    "session_moved": "The pane is gone, or it now holds another session than the one named.",
    "not_claude": "The pane does not run Claude.",
    "fleet_pane": "This pane belongs to a firstmate session. Those restart through firstmate's own rollover.",
    "focused": "This pane has the focus. Focus another pane first. The page's Open button focuses a row's tab, "
    "so a row opened a moment ago is refused.",
    "working": "The session is working. Wait for it to finish its turn.",
    "blocked": "The session is waiting for an answer to a dialog.",
    "not_idle": "The session is not idle or done.",
    "composer_unknown": "The input box could not be proved empty.",
    "composer_not_empty": "The input box holds text.",
    "dialog_open": "A dialog is open in the pane.",
    "duplicate": "The pane or its session was named twice.",
    "prompt_unconfirmed": "The handoff request was not confirmed: unknown, check the pane.",
    "transcript_unavailable": "The session transcript could not be found exactly once.",
    "no_handoff_marker": "The session's last reply did not end with a HANDOFF_DOC line.",
    "document_invalid": "The handoff document failed a check.",
    "composer_not_confirmed": "/clear was typed but the input box did not show it.",
    "typed_unconfirmed": "/clear was typed but a restart could not be proved.",
    "session_unstable": "The session id changed more than once after /clear.",
    "not_idle_after_clear": "The restarted session did not settle to idle.",
    "herdr_error": "Herdr refused or failed a call.",
    "interrupted": "The run was interrupted.",
    "internal_error": "The run hit an unexpected error.",
}


class HandoffNeedsYou(Exception):
    """A pane stopped at a gate. Nothing further is sent to it."""


class HandoffStopped(Exception):
    """The run was interrupted (Ctrl-C) between steps."""


def handoff_scale() -> float:
    """Test-only knob: shrinks every wait. It can never lengthen one."""
    try:
        value = float(os.environ.get(HANDOFF_TIMESCALE_ENV, "1"))
    except ValueError:
        return 1.0
    return min(max(value, 0.001), 1.0)


def handoff_seconds(seconds: float) -> float:
    return seconds * handoff_scale()


HANDOFF_ESCAPE = re.compile(r"\x1b(?:\[(?P<params>[0-9;:?]*)[ -/]*(?P<final>[@-~])|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-_])")


def handoff_screen(text: str) -> tuple[str, str]:
    """(all of the screen's text, the same without what is drawn dim), line for line, from a plain or an ANSI read. Dim is Claude's prompt suggestion and
    placeholder, which the input box does not hold. One inverted cell followed by dim text is the cursor standing on a suggestion, and counts as dim."""
    cells: list[tuple[str, bool, bool]] = []  # (character, dim, inverted)
    dim = inverted = False
    at = 0
    for match in HANDOFF_ESCAPE.finditer(text):
        cells += [(char, dim, inverted) for char in text[at:match.start()] if char != "\r"]
        at = match.end()
        if match["final"] != "m" or "?" in match["params"]:
            continue
        parts = match["params"].split(";")
        index = 0
        while index < len(parts):
            code = int(parts[index].split(":")[0] or 0)
            if code in (38, 48, 58) and ":" not in parts[index]:  # an extended colour takes numbers of its own: 5;n or 2;r;g;b
                index += 5 if parts[index + 1:index + 2] == ["2"] else 3
                continue
            if code == 0:
                dim = inverted = False
            elif code in (2, 22):
                dim = code == 2
            elif code in (7, 27):
                inverted = code == 7
            index += 1
    cells += [(char, dim, inverted) for char in text[at:] if char != "\r"]
    for index in range(len(cells) - 1):
        char, faint, turned = cells[index]
        following, next_faint, next_turned = cells[index + 1]
        if turned and not faint and not (index and cells[index - 1][2]) and next_faint and not next_turned and following != "\n":
            cells[index] = (char, True, turned)
    return "".join(cell[0] for cell in cells), "".join(cell[0] for cell in cells if not cell[1] or cell[0] == "\n")


def handoff_plain(text: str) -> str:
    """A screen's text without its styling."""
    return handoff_screen(text)[0]


def handoff_classify(text: str) -> tuple[str, str | None]:
    """The composer classifier (spec 3.3a). It anchors on the last two rules, never on the last `❯` line. What the box holds is read without dim text."""
    plain, bright = handoff_screen(text)
    lines = plain.rstrip("\n").split("\n")
    seen = bright.split("\n")[:len(lines)]
    rules = [index for index, line in enumerate(lines) if HANDOFF_RULE.match(line)]
    tail = "\n".join(lines[-14:])
    if re.search(r"^\s*❯ \d+\. ", tail, re.M) or re.search(r"Esc to cancel", tail):
        return ("dialog", None)
    if len(rules) < 2:
        return ("unknown", None)
    top, bottom = rules[-2], rules[-1]
    body = lines[top + 1:bottom]
    if not body or not body[0].startswith("❯"):
        return ("unknown", None)
    held = seen[top + 1:bottom]
    first = held[0][1:] if held[0].startswith("❯") else held[0]
    composer = "\n".join([first.lstrip(" ")] + [line.strip() for line in held[1:]]).strip()
    above = lines[max(0, top - 8):top]
    menu = any(re.match(r"^\s+❯? ?/\S+\s{2,}\S", line) for line in above)
    return ("menu" if menu else ("empty" if composer == "" else "typed"), composer)


def handoff_composer_reason(composer_class: str) -> str | None:
    return {
        "empty": None, "unknown": "composer_unknown", "dialog": "dialog_open",
        "typed": "composer_not_empty", "menu": "composer_not_empty",
    }[composer_class]


HANDOFF_LIMIT_TITLE = "What do you want to do?"
HANDOFF_LIMIT_OPTION = re.compile(r"^\s*(?:❯\s*)?\d+\. Stop and wait for limit to reset")
HANDOFF_MENU_LINE = re.compile(r"^(?:\s*(?:❯\s*)?\d+\. |\s{4,}\S)")  # an option of a menu, or the rest of a wrapped one


def handoff_limit_menu(text: str) -> bool:
    """Whether the pane shows Claude's usage-limit menu: its title, then nothing but options (one of them stop-and-wait), then the confirm-and-cancel
    footer on the last line. The menu takes the input box's place, so the same words quoted above a box, or above another dialog, never count. Esc on it
    is the stop-and-wait choice."""
    lines = [line.rstrip() for line in handoff_plain(text).split("\n") if line.strip()]
    if not lines or "Enter to confirm" not in lines[-1] or "Esc to cancel" not in lines[-1]:
        return False
    titles = [index for index, line in enumerate(lines) if line.strip() == HANDOFF_LIMIT_TITLE]
    if not titles:
        return False
    options = lines[titles[-1] + 1:-1]
    return all(HANDOFF_MENU_LINE.match(line) for line in options) and any(HANDOFF_LIMIT_OPTION.match(line) for line in options)


def handoff_screen_proof(text: str) -> bool:
    """The weaker proof that /clear ran when the session id never changed (spec SPEC-1, probe 1 shape)."""
    if handoff_classify(text)[0] != "empty":
        return False
    lines = handoff_plain(text).rstrip("\n").split("\n")
    if any(line.startswith(("⏺ ", "✻ ")) or "HANDOFF_DOC:" in line or HANDOFF_REQUEST_ANCHOR in line for line in lines):
        return False
    header = next((index for index, line in enumerate(lines) if "Claude Code v" in line), None)
    if header is None:
        return False
    end = header + 2  # the logo block is three lines and ends with the folder line
    while end + 1 < len(lines) and lines[end + 1].startswith("▎"):
        end += 1
    for index, line in enumerate(lines):
        if "notice hidden" in line:
            end = max(end, index)
    rules = [index for index, line in enumerate(lines) if HANDOFF_RULE.match(line)]
    top = rules[-2]
    between = [line.rstrip() for line in lines[end + 1:top] if line.strip()]
    return len(between) == 1 and between[0] == "❯ /clear"


def handoff_parse_refs(references: list[str]) -> list[dict[str, str]]:
    parsed: list[dict[str, str]] = []
    for reference in references:
        match = HANDOFF_PANE_REF.match(reference)
        if not match:
            raise OrganizerError(
                f"--pane {reference!r} must look like <pane id>:<first 8 characters of the session id>, for example w1:p2:0b407c12."
            )
        parsed.append({"pane_id": match["pane"], "id8": match["id8"]})
    return parsed


def handoff_confirm_string(session: str, refs: list[dict[str, str]]) -> str:
    return f"handoff-restart:{session}:{','.join(sorted({ref['id8'] for ref in refs}))}"


def handoff_panes(session: str) -> list[dict[str, Any]]:
    panes = result_of(run_json(["pane", "list"], session)).get("panes")
    if not isinstance(panes, list):
        raise OrganizerError("Herdr pane list did not contain a panes list.")
    return [pane for pane in panes if isinstance(pane, dict)]


def handoff_pane_id8(pane: dict[str, Any]) -> str:
    agent_session = pane.get("agent_session")
    value = agent_session.get("value") if isinstance(agent_session, dict) else None
    return value[:8] if isinstance(value, str) else ""


def handoff_pane_session_id(pane: dict[str, Any]) -> str | None:
    """The full session id. It is kept in memory only: never printed, never written to the run record."""
    agent_session = pane.get("agent_session")
    value = agent_session.get("value") if isinstance(agent_session, dict) else None
    return value if isinstance(value, str) and SAFE_SESSION_ID.match(value) else None


def handoff_read_visible(session: str, pane_id: str) -> str:
    return run_command(["agent", "read", pane_id, "--source", "visible", "--format", "ansi"], session)


def handoff_pane_processes(session: str, pane_id: str) -> list[dict[str, Any]]:
    """The pane's foreground processes, or nothing when Herdr does not say."""
    try:
        info = result_of(run_json(["pane", "process-info", "--pane", pane_id], session)).get("process_info")
    except OrganizerError:
        return []
    found = info.get("foreground_processes") if isinstance(info, dict) else None
    return [item for item in found if isinstance(item, dict)] if isinstance(found, list) else []


def handoff_process_argv(process: dict[str, Any]) -> list[str]:
    """A process's words as Herdr reports them, from the program on: an interpreter that runs Claude as a script is skipped."""
    argv = process.get("argv")
    if not isinstance(argv, list) or not all(isinstance(word, str) for word in argv):
        try:
            argv = shlex.split(str(process.get("cmdline") or ""))
        except ValueError:
            return []
    return argv[1:] if len(argv) > 1 and Path(argv[0]).name in ("node", "bun") else argv


def handoff_pane_label(world: dict[str, Any], pane_id: str) -> str:
    """The pane's `space / tab`, as a person sees it in Herdr."""
    pane = world["panes"].get(pane_id) or {}
    names = (world["workspaces"].get(str(pane.get("workspace_id")), ""), world["tabs"].get(str(pane.get("tab_id")), ""))
    return " / ".join(name for name in names if name)


def handoff_pane_name(label: str | None, pane_id: str) -> str:
    """How a line names a session: its `space / tab` label, then the pane's address. Never the address alone when there is a label."""
    return f"{label} ({pane_id})" if label else pane_id


def handoff_call(arguments: list[str], session: str) -> str:
    """A Herdr call that changes a pane. An error object on stdout counts as a failure even when the exit code is 0."""
    text = run_command(arguments, session)
    if text.lstrip().startswith("{"):
        try:
            payload = json.loads(text)
        except ValueError:
            return text
        if isinstance(payload, dict) and payload.get("error"):
            error = payload["error"]
            code = error.get("code") if isinstance(error, dict) else error
            raise OrganizerError(f"Herdr {' '.join(arguments[:2])} failed: {code}")
    return text


# -- Which panes are firstmate's (spec SPEC-6) --

def handoff_watcher_lock(home: Path, state: Path) -> tuple[str, Path | None]:
    """A home's watcher state and the code root its lock names, from the lock alone (spec 4.2)."""
    lock = state / ".watch.lock"
    try:
        if not lock.is_symlink():
            return ("no_lock", None)
        target = Path(os.readlink(lock))
        owner = target if target.is_absolute() else state / target
        info = os.lstat(owner)
        if (
            not stat.S_ISDIR(info.st_mode) or owner.parent.resolve() != state.resolve()
            or not owner.name.startswith(".watch.lock.owner.")
        ):
            return ("unsafe_lock", None)
        fields: dict[str, str] = {}
        for name in ("pid", "fm-home", "watcher-path", "pid-identity"):
            file_info = os.lstat(owner / name)
            if not stat.S_ISREG(file_info.st_mode) or file_info.st_size > 1024:
                return ("unsafe_lock", None)
            fields[name] = (owner / name).read_text().rstrip("\n")
    except (OSError, ValueError):
        return ("unsafe_lock", None)
    watcher = Path(fields["watcher-path"])
    try:
        watcher_info = os.lstat(watcher)
    except OSError:
        return ("unsafe_lock", None)
    if not stat.S_ISREG(watcher_info.st_mode) or watcher.name != "fm-watch.sh" or watcher.parent.name != "bin":
        return ("unsafe_lock", None)
    code_root = watcher.parent.parent
    if not fields["pid"].isdigit():
        return ("stale_pid", code_root)
    try:
        os.kill(int(fields["pid"]), 0)
    except ProcessLookupError:
        return ("stale_pid", code_root)
    except PermissionError:
        pass
    if os.path.realpath(fields["fm-home"]) != os.path.realpath(home):
        return ("other_home", code_root)
    completed = subprocess.run(
        ["ps", "-p", fields["pid"], "-o", "lstart=", "-o", "command="],
        env={**os.environ, "COLUMNS": "10000", "LC_ALL": "C"}, text=True, capture_output=True, check=False,
    )
    if completed.stdout.strip("\n").lstrip() != fields["pid-identity"]:
        return ("identity_mismatch", code_root)
    try:
        beat = time.time() - (state / ".last-watcher-beat").stat().st_mtime
    except OSError:
        return ("beat_old", code_root)
    return ("running" if beat < HANDOFF_WATCHER_BEAT_GRACE else "beat_old", code_root)


def handoff_homes(extra: list[str]) -> list[dict[str, Any]]:
    """Every firstmate home the CLI can find, numbered in a stable order. The numbers, never the paths, reach output."""
    found: dict[Path, dict[str, Any]] = {}
    state_dirs = owner_state_dirs()
    if os.environ.get(OWNER_STATE_ENV) is None:
        state_dirs += [Path(folder) / "state" for folder in map(os.path.expanduser, FIRSTMATE_CHECKOUTS)
                       if firstmate_home_at(folder) == Path(os.path.realpath(folder))]
    for state_dir in state_dirs:
        found.setdefault(state_dir.parent.resolve(), {"home": state_dir.parent, "state": state_dir, "code_root": None})
    for entry in extra:
        path, _, code_root = entry.partition("=")
        home = Path(path).expanduser()
        if not home.is_dir():
            raise OrganizerError(f"--fleet-home {path!r} is not a folder.")
        found[home.resolve()] = {
            "home": home, "state": home / "state", "code_root": Path(code_root).expanduser() if code_root else None,
        }
    homes = [found[key] for key in sorted(found)]
    for number, item in enumerate(homes, start=1):
        item["number"] = number
    return homes


def handoff_home_script(item: dict[str, Any], name: str) -> tuple[str, Path | None]:
    """(the home's watcher state, its `bin/<name>`): from the code root the caller named, else the one the watcher's lock names, else the home.
    No script for a home that was only inferred from a pane's folder."""
    if item.get("inferred"):  # a pane can work in any checkout, and a checkout can be laid out like a home: nothing of it is run
        return "not_checked", None
    home: Path = item["home"]
    watcher, lock_root = handoff_watcher_lock(home, item["state"])
    candidates = [root / "bin" / name for root in (item["code_root"], lock_root) if root is not None]
    candidates.append(home / "bin" / name)
    return watcher, next((path for path in candidates if os.path.lexists(path)), None)


def handoff_script_safe(script: Path) -> bool:
    """A home's script is run only when it is a plain file of this user that no one else may write."""
    info = os.lstat(script)
    return stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o022


def handoff_gauge_for_home(item: dict[str, Any]) -> tuple[str, list[str]]:
    """Rule 6 for one home: its state and the session ids the context gauge maps to a firstmate session."""
    home: Path = item["home"]
    watcher, script = handoff_home_script(item, "fm-ctx-gauge.sh")
    if script is None:
        return ("no_gauge", [])
    try:
        if not handoff_script_safe(script):
            return ("failed", [])
        env = {key: value for key, value in os.environ.items() if not key.startswith(("FM_", "HERDR_"))}
        env["FM_HOME"] = str(home)
        completed = subprocess.run(
            [str(script), "report", "--json"], env=env, text=True, capture_output=True, timeout=HANDOFF_GAUGE_TIMEOUT,
            check=False, stdin=subprocess.DEVNULL,
        )
        if completed.returncode != 0:
            return ("failed", [])
        text = completed.stdout.strip()
        try:
            value = json.loads(text) if text else []
            rows = value if isinstance(value, list) else [value]
        except ValueError:
            rows = [json.loads(line) for line in text.splitlines() if line.strip()]
        if not all(isinstance(row, dict) for row in rows):
            return ("failed", [])
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return ("failed", [])
    sessions = [
        row["session_id"] for row in rows
        if isinstance(row.get("session_id"), str) and row.get("kind") not in (None, "", "unmapped")
    ]
    return ("applied" if watcher == "running" else "applied_no_watcher", sessions)


class HandoffFleet:
    """Everything needed to decide, per pane, whether firstmate owns it."""

    def __init__(self, session: str, skip_gauge: bool, extra_homes: list[str]):
        self.homes = handoff_homes(extra_homes)
        # A home somewhere else is known by its layout, from the folders the session's panes work in. Its folder and its task records protect
        # its panes, but it is marked, so that none of its scripts is run.
        known = {Path(os.path.realpath(item["home"])) for item in self.homes}
        folders = {pane[key] for pane in handoff_panes(session) for key in ("cwd", "foreground_cwd") if isinstance(pane.get(key), str) and pane[key]}
        for home in sorted({firstmate_home_at(folder) for folder in folders} - known - {None}):
            self.homes.append({"home": home, "state": home / "state", "code_root": None, "inferred": True, "number": len(self.homes) + 1})
        self.records = owner_records(session, [item["state"] for item in self.homes if item["state"].is_dir()])
        self.roots = {Path(os.path.realpath(item["home"])) for item in self.homes}
        for pattern in ("~/.treehouse/firstmate-*", "~/fm-homes"):
            self.roots |= {Path(os.path.realpath(path)) for path in glob.glob(os.path.expanduser(pattern))}
        self.primary_texts: list[str] = []
        for item in self.homes:
            try:
                self.primary_texts.append((item["state"] / ".primary-control").read_text())
            except OSError:
                continue
        self.skipped = skip_gauge
        self.gauge: dict[int, str] = {}
        self.gauge_sessions: set[str] = set()
        if skip_gauge:
            self.gauge = {item["number"]: "skipped_by_choice" for item in self.homes}
        elif self.homes:
            with ThreadPoolExecutor(max_workers=min(4, len(self.homes))) as pool:
                for item, (outcome, sessions) in zip(self.homes, pool.map(handoff_gauge_for_home, self.homes)):
                    self.gauge[item["number"]] = outcome
                    self.gauge_sessions.update(sessions)

    def incomplete(self) -> list[int]:
        return [number for number, outcome in self.gauge.items() if outcome == "failed"]

    def summary(self) -> list[dict[str, Any]]:
        return [{"home": number, "rule6": outcome} for number, outcome in sorted(self.gauge.items())]

    def reason(self, pane: dict[str, Any], workspace_label: str, tab_label: str) -> str | None:
        pane_id = str(pane.get("pane_id"))
        if any(record["values"].get("herdr_pane_id") == pane_id for record in self.records):
            return "owner_record"
        token = re.compile(rf"(?<![A-Za-z0-9]){re.escape(pane_id)}(?![A-Za-z0-9])")
        if any(token.search(text) for text in self.primary_texts):
            return "primary_control"
        for key in ("cwd", "foreground_cwd"):
            folder = pane.get(key)
            if isinstance(folder, str) and folder:
                resolved = Path(os.path.realpath(folder))
                if any(resolved == root or root in resolved.parents for root in self.roots) or firstmate_home_at(folder):
                    return "under_home_root"
        if base_workspace_label(workspace_label) == LEADER_WORKSPACE_LABEL:
            return "leader_workspace"
        if tab_label.startswith(("fm-", LEADER_TAB_PREFIX)):
            return "tab_label"
        session_id = handoff_pane_session_id(pane)
        if session_id and session_id in self.gauge_sessions:
            return "gauge"
        if HANDOFF_TASK_WORKSPACE.match(workspace_label):
            return "task_workspace"
        return None


# -- Step 0: the plan --

def handoff_world(session: str) -> dict[str, Any]:
    snapshot = session_snapshot(session)
    return {
        "panes": {str(pane.get("pane_id")): pane for pane in handoff_panes(session)},
        "workspaces": {str(item.get("workspace_id")): str(item.get("label") or "") for item in snapshot.get("workspaces", [])},
        "tabs": {str(item.get("tab_id")): str(item.get("label") or "") for item in snapshot.get("tabs", [])},
        "focused": snapshot.get("focused_pane_id"),
    }


def handoff_is_focused(pane: dict[str, Any], world: dict[str, Any]) -> bool:
    return bool(pane.get("focused")) or (world.get("focused") is not None and str(pane.get("pane_id")) == str(world["focused"]))


def handoff_refusal(
    ref: dict[str, str], world: dict[str, Any], fleet: HandoffFleet, session: str
) -> tuple[str, str | None] | None:
    """Why this pane may not be restarted, as (reason code, sub-reason), or None when it may."""
    pane = world["panes"].get(ref["pane_id"])
    if pane is None or handoff_pane_id8(pane) != ref["id8"]:
        return ("session_moved", None)
    if pane.get("agent") != "claude":
        return ("not_claude", None)
    fleet_rule = fleet.reason(pane, world["workspaces"].get(str(pane.get("workspace_id")), ""),
                              world["tabs"].get(str(pane.get("tab_id")), ""))
    if fleet_rule:
        return ("fleet_pane", fleet_rule)
    if handoff_is_focused(pane, world):
        return ("focused", None)
    status = pane.get("agent_status")
    if status in ("working", "blocked"):
        return (str(status), None)
    if status not in HANDOFF_QUIET_STATUSES:
        return ("not_idle", None)
    reason = handoff_composer_reason(handoff_classify(handoff_read_visible(session, ref["pane_id"]))[0])
    return (reason, None) if reason else None


def handoff_plan(args: argparse.Namespace, session: str) -> dict[str, Any]:
    refs = handoff_parse_refs(args.pane)
    fleet = HandoffFleet(session, bool(args.skip_fleet_gauge), list(args.fleet_home or []))
    world = handoff_world(session)
    accepted: list[dict[str, Any]] = []
    refused: list[dict[str, Any]] = []
    seen_panes: set[str] = set()
    seen_ids: set[str] = set()
    for ref in refs:
        entry: dict[str, Any] = {"pane_id": ref["pane_id"], "id8": ref["id8"], "label": handoff_pane_label(world, ref["pane_id"])}
        if ref["pane_id"] in seen_panes or ref["id8"] in seen_ids:
            refused.append({**entry, "reason": "duplicate", "detail": HANDOFF_REASON_TEXT["duplicate"]})
            continue
        seen_panes.add(ref["pane_id"])
        seen_ids.add(ref["id8"])
        problem = handoff_refusal(ref, world, fleet, session)
        if problem is None:
            accepted.append({**entry, "terminal_id": world["panes"][ref["pane_id"]].get("terminal_id")})
            continue
        reason, sub_reason = problem
        item = {**entry, "reason": reason, "detail": HANDOFF_REASON_TEXT.get(reason, reason)}
        if sub_reason:
            item["fleet_rule"] = sub_reason
        refused.append(item)
    return {
        "session": session,
        "to_restart": accepted,
        "refused": refused,
        "fleet_gauge": fleet.summary(),
        "skip_fleet_gauge": fleet.skipped,
        "fixed_request": HANDOFF_REQUEST,
        "fixed_resume": HANDOFF_RESUME_TEXT,
        "confirm": handoff_confirm_string(session, refs),
        "_fleet_incomplete": fleet.incomplete(),
    }


# -- Steps 2: the handoff document --

def handoff_entry_text(entry: dict[str, Any]) -> str:
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(str(block.get("text", "")) for block in content if isinstance(block, dict) and block.get("type") == "text")
    return ""


def handoff_is_tool_result(entry: dict[str, Any]) -> bool:
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    return isinstance(content, list) and any(isinstance(block, dict) and block.get("type") == "tool_result" for block in content)


def handoff_find_transcript(session_id: str) -> Path | None:
    """The regular, non-link `<session id>.jsonl` the reader store reads, under the projects folders of every Claude config folder, or None.
    A session an account switch copied into a second folder has a log in each: the copy that holds more (claude_config_dirs.pick_copy, the
    store's rule) is the transcript, so a switched session can be handed off. A link and anything that is not a plain file never counts.
    One config folder that holds the id twice (two project folders) is not a switch's copy but an ambiguity, so it is still refused."""
    copies = claude_dirs.session_log_copies(session_id, CLAUDE_PROJECTS_DIR.parent, regular_only=True)
    if len({copy.parents[2] for copy in copies}) != len(copies):
        return None
    return claude_dirs.pick_copy(copies)


def handoff_session_log(folder: Path, session_id: str) -> Path | None:
    """The one plain `<session id>.jsonl` of a config folder, or None."""
    if not SAFE_SESSION_ID.match(session_id):
        return None
    found = [path for path in sorted((folder / "projects").glob(f"*/{session_id}.jsonl")) if path.is_file() and not path.is_symlink()]
    return found[0] if len(found) == 1 else None


def handoff_running_log(session: str, pane_id: str, session_id: str) -> Path | None:
    """The log the pane's own Claude writes. A switched session has a log in two accounts, and Herdr's id can be behind the one Claude runs (a session
    copied to another account can go on under a new id), so the pid record of the pane's Claude process decides, then the one account whose running
    process names the id; without either, the copy that holds more."""
    own = CLAUDE_PROJECTS_DIR.parent
    records = []
    for process in handoff_pane_processes(session, pane_id):
        argv, pid = handoff_process_argv(process), process.get("pid")
        if argv and Path(argv[0]).name == "claude" and isinstance(pid, int) and pid > 0:
            records += claude_dirs.pid_session_records(pid, own)
    records = [item for item in records if item[1].get("sessionId") == session_id] or records  # a Claude that a tool call started has a record of its own
    if len(records) == 1:
        folder, record = records[0]
        found = handoff_session_log(folder, str(record.get("sessionId") or ""))
        if found is not None:
            return found
    folders = [folder for folder in claude_dirs.claude_config_dirs(own) if claude_dirs.live_session_pid(folder, session_id) is not None]
    found = handoff_session_log(folders[0], session_id) if len(folders) == 1 else None
    return found or handoff_find_transcript(session_id)


def handoff_reply_entries(log: Path) -> list[dict[str, Any]]:
    """The entries after the last handoff request in a log; none when the request is not in it. A handoff turn that reads large files is far longer
    than the first window, so the window grows until the request is in it."""
    for window in (HANDOFF_TAIL_BYTES, 8 * HANDOFF_TAIL_BYTES, 64 * HANDOFF_TAIL_BYTES):
        with open(log, "rb") as handle:
            size = os.fstat(handle.fileno()).st_size
            offset = max(0, size - window)
            handle.seek(offset)
            data = handle.read()
        raw_lines = data.split(b"\n")
        if offset:
            raw_lines = raw_lines[1:]
        entries: list[dict[str, Any]] = []
        for raw in raw_lines:
            try:
                item = json.loads(raw)
            except ValueError:
                continue
            if isinstance(item, dict):
                entries.append(item)
        for index in range(len(entries) - 1, -1, -1):
            item = entries[index]
            if item.get("type") == "user" and not handoff_is_tool_result(item) and HANDOFF_REQUEST_ANCHOR in handoff_entry_text(item):
                return entries[index + 1:]
        if not offset:
            break
    return []


def handoff_reply_blocks(entries: list[dict[str, Any]], kind: str) -> Iterable[dict[str, Any]]:
    """The content blocks of the main chain's entries of one type."""
    for item in entries:
        if item.get("type") != kind or item.get("isSidechain"):
            continue
        message = item.get("message")
        content = message.get("content") if isinstance(message, dict) else None
        yield from (block for block in content if isinstance(block, dict)) if isinstance(content, list) else ()


def handoff_transcript_marker(log: Path) -> str | None:
    """The document path on the last line of the reply that follows the handoff request, read from the transcript."""
    texts = [str(block["text"]) for block in handoff_reply_blocks(handoff_reply_entries(log), "assistant")
             if block.get("type") == "text" and str(block.get("text", "")).strip()]
    if not texts:
        return None
    lines = [line for line in texts[-1].split("\n") if line.strip()]
    match = HANDOFF_MARKER.match(lines[-1]) if lines else None
    return match.group(1) if match else None


def handoff_api_error(entries: list[dict[str, Any]]) -> bool:
    """Whether the turn ended in an error from the API, which Claude writes into the log as a reply of its own (a usage limit, an expired login)."""
    replies = [item for item in entries if item.get("type") == "assistant" and not item.get("isSidechain")]
    return bool(replies) and bool(replies[-1].get("isApiErrorMessage"))


def handoff_shown(text: str) -> str:
    """A session's own words made safe to print: nothing in them can act on the terminal."""
    return "".join(char for char in text if char.isprintable())


def handoff_pending_tool(entries: list[dict[str, Any]]) -> str | None:
    """The first tool call of the turn that has no result, in words: what a permission prompt is asking about."""
    done = {block.get("tool_use_id") for block in handoff_reply_blocks(entries, "user") if block.get("type") == "tool_result"}
    for block in handoff_reply_blocks(entries, "assistant"):
        if block.get("type") != "tool_use" or block.get("id") in done:
            continue
        given = block.get("input") if isinstance(block.get("input"), dict) else {}
        what = next((given[key] for key in ("command", "file_path", "path", "url", "pattern", "description") if isinstance(given.get(key), str)), "")
        what = handoff_shown(" ".join(what.split()))
        name = handoff_shown(str(block.get("name") or "a tool"))[:80]
        return f"{name}: {what[:200]}" if what else name
    return None


def handoff_permission_prompt(text: str) -> str | None:
    """What Claude's permission prompt on the screen is about, or None when the screen shows none."""
    lines = [line.rstrip() for line in handoff_plain(text).split("\n")]
    for index in range(len(lines) - 1, -1, -1):
        if not re.match(r"^\s*Do you want to .+\?$", lines[index]) or not any(re.match(r"^\s*❯?\s*\d+\. Yes\b", line) for line in lines[index + 1:index + 3]):
            continue
        start = max((number for number in range(index) if HANDOFF_RULE.match(lines[number])), default=max(0, index - 9))
        body = [line.strip() for line in lines[start + 1:index] if line.strip()]
        return handoff_shown(": ".join(body[:2]))[:200] or "an action"
    return None


def handoff_document_roots() -> list[Path]:
    roots = [item["home"] / "data" / "handoffs" for item in handoff_homes([])]  # also the main home, which record keeping leaves alone
    roots += [CLAUDE_PROJECTS_DIR.parent / "handoffs", Path.home() / ".claude" / "handoffs"]
    resolved: list[Path] = []
    for root in roots:
        real = Path(os.path.realpath(root))
        if real not in resolved:
            resolved.append(real)
    return resolved


def handoff_check_document(path_text: str, started: float) -> str | None:
    """The failed check's name, or None when the document passes every check of spec 3.3 step 2."""
    path = Path(path_text)
    real = Path(os.path.realpath(path))
    if not any(real == root or root in real.parents for root in handoff_document_roots()):
        return "outside_allowlist"
    try:
        info = os.lstat(path)
    except OSError:
        return "missing"
    if stat.S_ISLNK(info.st_mode):
        return "symlink"
    if not stat.S_ISREG(info.st_mode):
        return "not_regular"
    if info.st_size == 0:
        return "empty"
    if info.st_size > HANDOFF_MAX_DOCUMENT_BYTES:
        return "too_large"
    if info.st_mtime <= started:
        return "stale"
    try:
        text = path.read_text(errors="replace")
    except OSError:
        return "unreadable"
    in_list = False
    for line in text.splitlines():
        if re.match(r"^## Restart list\s*$", line):
            in_list = True
        elif in_list and re.match(r"^#{1,6} ", line):
            break
        elif in_list and re.sub(r"^\s*(?:[-*+]|\d+[.)])?\s*", "", line).strip():
            return None
    return "no_restart_list"


# -- The run --

def handoff_resume_line(name: str, document: str) -> str:
    return (
        f"{name}: /clear was typed and may have run. Resume it by hand with: "
        + HANDOFF_RESUME_TEXT.format(path=document)
    )


class HandoffRun:
    """One execute run: the record, the stop flag, and the gated steps of each pane."""

    def __init__(self, session: str, run_id: str, accepted: list[dict[str, Any]], handoff_timeout: float, meta: dict[str, Any]):
        self.session = session
        self.timeout = handoff_timeout
        self.stop = threading.Event()
        self.lock = threading.Lock()
        self.path = HANDOFF_RUN_DIR / f"{run_id}.json"
        self.steps: dict[str, str] = {}
        self.documents: dict[str, str] = {}
        self.notes: dict[str, str] = {}  # never for the record: a command a prompt waits on is transcript text, which it never holds
        self.terminals = {item["pane_id"]: item.get("terminal_id") for item in accepted}
        self.record: dict[str, Any] = {
            "version": 1, "run_id": run_id, "session": session, "started_at": now(), **meta,
            "panes": {
                item["pane_id"]: {
                    "pane_id": item["pane_id"], "id8_before": item["id8"], "id8_after": None, "label": item.get("label", ""),
                    "step": "not_started", "state": "pending", "reason": None, "updated_at": now(),
                }
                for item in accepted
            },
        }
        write_private_json(self.path, self.record)

    def update(self, pane_id: str, **fields: Any) -> None:
        with self.lock:
            self.record["panes"][pane_id].update(fields, updated_at=now())
            write_private_json(self.path, self.record)

    def wait(self, seconds: float) -> None:
        if self.stop.wait(seconds):
            raise HandoffStopped()

    def begin(self, pane_id: str, step: str) -> None:
        if self.stop.is_set():
            raise HandoffStopped()
        self.steps[pane_id] = step
        self.update(pane_id, step=step)

    def fail(self, pane_id: str, reason: str, detail: str | None = None) -> None:
        fields: dict[str, Any] = {"state": "needs_you", "reason": reason}
        if detail:
            fields["detail"] = detail
        self.update(pane_id, **fields)
        raise HandoffNeedsYou(reason)

    def find(self, pane_id: str) -> dict[str, Any] | None:
        return next((pane for pane in handoff_panes(self.session) if str(pane.get("pane_id")) == pane_id), None)

    def name(self, pane_id: str) -> str:
        return handoff_pane_name(self.record["panes"][pane_id].get("label"), pane_id)

    def screen(self, pane_id: str) -> str:
        return handoff_read_visible(self.session, pane_id)

    def running_log(self, pane_id: str) -> Path | None:
        pane = self.find(pane_id)
        session_id = handoff_pane_session_id(pane) if pane else None
        return handoff_running_log(self.session, pane_id, session_id) if session_id else None

    def cannot_answer(self, pane_id: str, entries: list[dict[str, Any]]) -> None:
        """A switch from an account that cannot answer takes another way (SwitchRun); a plain handoff restart has none."""

    def fail_blocked(self, pane_id: str) -> None:
        """The session waits for the owner: say on what, and answer nothing."""
        log = self.running_log(pane_id)
        entries = handoff_reply_entries(log) if log else []
        tool = handoff_pending_tool(entries)
        prompt = handoff_permission_prompt(self.screen(pane_id))
        if tool or prompt:
            self.notes[pane_id] = f"It waits for your permission or answer for {tool or prompt}. Nothing was answered for you."
        self.fail(pane_id, "blocked")

    def check(self, pane_id: str, id8: str, *, quiet: bool = True, empty: bool = True, focus: bool = True) -> dict[str, Any]:
        """The pre-step re-read: the same pane and session, still Claude, unfocused, idle or done, composer empty."""
        pane = self.find(pane_id)
        if pane is None or handoff_pane_id8(pane) != id8:
            self.fail(pane_id, "session_moved")
        terminal = self.terminals.get(pane_id)
        if terminal and pane.get("terminal_id") and pane.get("terminal_id") != terminal:
            self.fail(pane_id, "session_moved")
        if pane.get("agent") != "claude":
            self.fail(pane_id, "not_claude")
        if focus and pane.get("focused"):
            self.fail(pane_id, "focused")
        status = pane.get("agent_status")
        if quiet and status in ("working", "blocked"):
            self.fail(pane_id, str(status))
        if quiet and status not in HANDOFF_QUIET_STATUSES:
            self.fail(pane_id, "not_idle")
        if empty:
            reason = handoff_composer_reason(handoff_classify(handoff_read_visible(self.session, pane_id))[0])
            if reason:
                self.fail(pane_id, reason)
        return pane

    # step 1
    def ask(self, pane_id: str, id8: str) -> float:
        self.begin(pane_id, "ask")
        self.check(pane_id, id8)
        started = time.time()
        self.update(pane_id, ask_started_at=now())
        refused = None
        try:
            handoff_call(
                ["agent", "prompt", pane_id, HANDOFF_REQUEST, "--wait", "--timeout", str(int(self.timeout * 1000))], self.session
            )
        except OrganizerError as error:
            refused = str(error)[:200]
        pane = self.find(pane_id)
        status = pane.get("agent_status") if pane else None
        log = self.running_log(pane_id)
        self.cannot_answer(pane_id, handoff_reply_entries(log) if log else [])
        if status == "blocked":
            self.fail_blocked(pane_id)
        if refused:
            self.fail(pane_id, "prompt_unconfirmed", refused)
        if status not in HANDOFF_QUIET_STATUSES and status != "working":  # still working: the reply is waited for below
            self.fail(pane_id, "not_idle")
        self.update(pane_id, state="asked")
        return started

    # step 2
    def validate(self, pane_id: str, id8: str, started: float) -> str:
        """The document the reply names. The turn can still be going when the prompt call returns, so the reply is waited for while the pane works or its
        log grows, and only then is a missing last line a failure."""
        self.begin(pane_id, "validate")
        self.check(pane_id, id8, quiet=False, empty=False, focus=False)
        limit = time.monotonic() + max(self.timeout, handoff_seconds(10))
        deadline = time.monotonic() + handoff_seconds(10)
        seen: tuple[Path, int] | None = None
        while True:
            log = self.running_log(pane_id)
            marker = handoff_transcript_marker(log) if log else None
            if marker is not None and handoff_check_document(marker, started) != "stale":  # an older handoff's line is in the log too
                break
            self.cannot_answer(pane_id, handoff_reply_entries(log) if log else [])
            pane = self.find(pane_id)
            status = pane.get("agent_status") if pane else None
            if status == "blocked":
                self.fail_blocked(pane_id)
            grown = (log, log.stat().st_size) if log else None
            if status == "working" or grown != seen:
                deadline, seen = time.monotonic() + handoff_seconds(10), grown
            if time.monotonic() >= min(deadline, limit):
                break
            self.wait(handoff_seconds(1))
        if log is None:
            self.fail(pane_id, "transcript_unavailable")
        if marker is None:
            self.fail(pane_id, "no_handoff_marker", f"read {log.name[:8]}... in {log.parents[2]}")
        problem = handoff_check_document(marker, started)
        if problem:
            self.fail(pane_id, "document_invalid", problem)
        self.documents[pane_id] = marker
        self.update(pane_id, state="written", document=marker)
        return marker

    # step 3
    def quiet_gate(self, pane_id: str, id8: str) -> None:
        self.begin(pane_id, "quiet_gate")
        self.check(pane_id, id8)
        self.wait(handoff_seconds(5))
        self.check(pane_id, id8)

    # step 4
    def clear(self, pane_id: str, id8: str) -> str:
        self.begin(pane_id, "clear")
        self.check(pane_id, id8)
        handoff_call(["pane", "send-text", pane_id, "/clear"], self.session)
        self.update(pane_id, clear_text_typed_at=now())
        deadline = time.monotonic() + handoff_seconds(5)
        while True:
            composer = handoff_classify(handoff_read_visible(self.session, pane_id))
            if composer[0] in ("menu", "typed") and composer[1] == "/clear":
                break
            if time.monotonic() >= deadline:
                self.fail(pane_id, "composer_not_confirmed")
            self.wait(handoff_seconds(0.2))
        self.update(pane_id, clear_typed_at=now())
        handoff_call(["pane", "send-keys", pane_id, "Enter"], self.session)
        start = time.monotonic()
        fast_until = start + handoff_seconds(5)
        deadline = start + handoff_seconds(30)
        next_screen = start + handoff_seconds(5)
        enters = 1
        new_id8 = None
        while True:
            pane = self.find(pane_id)
            if pane is None or pane.get("agent") != "claude":
                self.fail(pane_id, "session_moved")
            current = handoff_pane_id8(pane)
            if current and current != id8:
                new_id8 = current
                break
            moment = time.monotonic()
            if moment >= deadline:
                break
            if moment >= next_screen and enters < 3:
                composer = handoff_classify(handoff_read_visible(self.session, pane_id))
                if composer[0] in ("menu", "typed") and composer[1] == "/clear":
                    handoff_call(["pane", "send-keys", pane_id, "Enter"], self.session)
                    enters += 1
                next_screen = moment + handoff_seconds(5)
            self.wait(handoff_seconds(0.25) if moment < fast_until else handoff_seconds(0.5))
        if new_id8 is not None:
            self.wait(handoff_seconds(0.5))
            settled = self.find(pane_id)
            if settled is None or handoff_pane_id8(settled) != new_id8:
                self.fail(pane_id, "session_unstable")
            self.update(pane_id, state="cleared", id8_after=new_id8, clear_proof="session_id_changed")
            return new_id8
        if handoff_screen_proof(handoff_read_visible(self.session, pane_id)):
            self.update(pane_id, state="cleared_by_screen", id8_after=id8, clear_proof="screen", session_value_unchanged=True)
            return id8
        self.update(pane_id, state="typed_unconfirmed", reason="typed_unconfirmed")
        raise HandoffNeedsYou("typed_unconfirmed")

    # step 5
    def resume(self, pane_id: str, id8: str, document: str) -> None:
        self.begin(pane_id, "resume")
        deadline = time.monotonic() + handoff_seconds(15)
        while True:
            pane = self.find(pane_id)
            if pane is None or handoff_pane_id8(pane) != id8:
                self.fail(pane_id, "session_moved")
            if pane.get("agent_status") in HANDOFF_QUIET_STATUSES:
                break
            if time.monotonic() >= deadline:
                self.fail(pane_id, "not_idle_after_clear")
            self.wait(handoff_seconds(0.25))
        self.check(pane_id, id8)
        try:
            handoff_call(["agent", "prompt", pane_id, HANDOFF_RESUME_TEXT.format(path=document)], self.session)
        except OrganizerError as error:
            self.fail(pane_id, "herdr_error", str(error)[:200])
        self.update(pane_id, state="sent")

    def run_pane(self, pane_id: str, id8: str) -> None:
        try:
            started = self.ask(pane_id, id8)
            document = self.validate(pane_id, id8, started)
            self.quiet_gate(pane_id, id8)
            pinned = self.clear(pane_id, id8)
            self.resume(pane_id, pinned, document)
        except HandoffNeedsYou:
            pass
        except HandoffStopped:
            self.update(pane_id, state="interrupted", reason="interrupted")
        except OrganizerError as error:
            self.update(pane_id, state="needs_you", reason="herdr_error", detail=str(error)[:200])
        except Exception as error:  # a bug here must stop this pane, never the others
            self.update(pane_id, state="needs_you", reason="internal_error", detail=type(error).__name__)

    def shown_panes(self) -> list[dict[str, Any]]:
        """The record's rows as the command shows them, with what a pane waits on added. A carried draft stays in the record."""
        return [{**{key: value for key, value in item.items() if key != "draft"}, **({"note": self.notes[pane_id]} if pane_id in self.notes else {})}
                for pane_id, item in self.record["panes"].items()]

    def resume_steps(self) -> list[dict[str, Any]]:
        """What to do by hand for a pane that stopped: the terminal's `line`, and the same in parts for a caller that shows it: what to say (`say`),
        the text to copy (`copy`, None when there is none) and where it goes (`where`: a shell prompt, the Claude session, or nowhere to type)."""
        steps = []
        for pane_id, pane in self.record["panes"].items():
            if pane.get("clear_text_typed_at") and pane.get("state") != "sent" and self.documents.get(pane_id):
                steps.append({
                    "pane_id": pane_id, "line": handoff_resume_line(self.name(pane_id), self.documents[pane_id]), "where": "claude",
                    "say": "/clear was typed and may have run. Resume it by hand: type this into the session.",
                    "copy": HANDOFF_RESUME_TEXT.format(path=self.documents[pane_id]),
                })
        return steps

    def resume_lines(self) -> list[str]:
        return [step["line"] for step in self.resume_steps() if step["line"]]


def handoff_run_id() -> str:
    return f"handoff-{datetime.now().strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"


def handoff_restart_command(args: argparse.Namespace) -> None:
    session = args.session or os.environ.get("HERDR_SESSION")
    if not session:
        raise OrganizerError("handoff-restart needs a named Herdr session. Pass --session <name>.")
    if args.handoff_timeout <= 0:
        raise OrganizerError("--handoff-timeout must be a positive number of seconds.")
    if args.confirm and not args.execute:
        raise OrganizerError("--confirm only applies together with --execute.")
    plan = handoff_plan(args, session)
    incomplete = plan.pop("_fleet_incomplete")
    if not args.execute:
        print(json.dumps({"mode": "preview", **plan}, indent=2))
        if args.json:
            return
        print(
            f"Preview only. Re-run with --execute --confirm {plan['confirm']!r} to ask {len(plan['to_restart'])} "
            "session(s) for a handoff and restart them."
        )
        return

    require_execute_confirmation(args.execute, args.confirm, plan["confirm"], "Handoff restart")
    if incomplete:
        homes = ", ".join(str(number) for number in incomplete)
        raise OrganizerError(
            f"fleet_gauge_incomplete: the firstmate context gauge failed for home {homes}, so a pane that home owns could not "
            "be ruled out. Nothing was sent. Fix the gauge, or pass --skip-fleet-gauge to go on without that rule."
        )
    accepted = plan["to_restart"]
    if not accepted:
        result = {"mode": "execute", "session": session, "run_id": None, "record": None, "panes": [], "refused": plan["refused"],
                  "resume_lines": [], "sent": 0}
        _handoff_print_result(args, result)
        raise OrganizerError("Nothing was sent: every pane was refused.", suppress_message=True)
    with batch_run_lock("handoff-restart"):
        run = HandoffRun(
            session, handoff_run_id(), accepted, float(args.handoff_timeout),
            {"fleet_gauge": plan["fleet_gauge"], "skip_fleet_gauge": plan["skip_fleet_gauge"], "confirm": plan["confirm"]},
        )
        pool = ThreadPoolExecutor(max_workers=min(HANDOFF_MAX_PARALLEL, len(accepted)))
        futures = {item["pane_id"]: pool.submit(run.run_pane, item["pane_id"], item["id8"]) for item in accepted}
        interrupted = False
        try:
            for future in futures.values():
                future.result()
        except KeyboardInterrupt:
            interrupted = True
            run.stop.set()
            for future in futures.values():
                future.cancel()
        finally:
            pool.shutdown(wait=True)
        if interrupted:
            for pane_id, future in futures.items():
                if future.cancelled():
                    run.update(pane_id, state="interrupted", reason="interrupted")
    panes = run.shown_panes()
    result = {
        "mode": "execute", "session": session, "run_id": run.record["run_id"], "record": str(run.path), "panes": panes,
        "refused": plan["refused"], "resume_lines": run.resume_lines(), "interrupted": interrupted,
        "sent": sum(1 for pane in panes if pane["state"] == "sent"),
    }
    _handoff_print_result(args, result)
    if interrupted or plan["refused"] or result["sent"] != len(accepted):
        raise OrganizerError("Not every pane reached the end of the restart.", suppress_message=True)


def _handoff_print_result(args: argparse.Namespace, result: dict[str, Any]) -> None:
    if args.json:
        print(json.dumps(result, indent=2))
        return
    for pane in result["panes"]:
        reason = f" ({HANDOFF_REASON_TEXT.get(pane['reason'], pane['reason'])})" if pane.get("reason") else ""
        note = f" {pane['note']}" if pane.get("note") else ""
        print(f"{handoff_pane_name(pane.get('label'), pane['pane_id'])}: {pane['state']}{reason}{note}")
    for item in result["refused"]:
        print(f"{handoff_pane_name(item.get('label'), item['pane_id'])}: refused ({item['detail']})")
    for line in result["resume_lines"]:
        print(line)
    if result.get("record"):
        print(f"Run record: {result['record']}")
    if result.get("interrupted"):
        stopped = any(pane["state"] == "interrupted" for pane in result["panes"])
        print("Interrupted. Each pane stopped between steps and nothing was typed again." if stopped else "Interrupted. Nothing more is typed.")


# ---- switch-restart: switch one Claude session to another account and restart it fresh, in one gated chain ----
#
# The owner's chain after an account hits its limit. The usual way: the old account writes a handoff, the old agent is stopped and a fresh Claude
# on the target reads the document. When the old account cannot answer: the agent is stopped, the session is copied into the other account and
# resumed there, then the handoff-restart steps run (a handoff, /clear, a resume message). The switch tool applies the kit of hooks and skills to
# the target either way. Terminal only, a preview unless `--execute --confirm`, one ordinary Claude pane. Every step re-reads the pane first, nothing is typed
# twice, and a pane that stops is reported and left alone with the line that resumes it by hand. The record is the handoff run's (0600, no
# transcript text, no full session id). The switch tool's work-to-personal guard runs in its plan before anything is typed.

SWITCH_SCRIPT = Path(__file__).resolve().with_name("claude-account-switch.py")
SWITCH_EXIT_TEXT = "/exit"
SWITCH_CLAUDE_SCREEN = ("shift+tab", "ctx:", "auto mode", "Esc to cancel", "Resume this session", "claude --resume")  # what Claude's screen and its exit hint contain
SWITCH_EXIT_WAIT = 30.0
SWITCH_RESUME_WAIT = 180.0
HANDOFF_REASON_TEXT.update({
    "switch_refused": "The account switch was refused or cannot go on.",
    "chain_not_ready": "The target account lacks something the restart needs, and the kit will not add it.",
    "pane_closed": "The pane closed.",
    "no_shell_prompt": "The old agent did not leave a shell prompt in the pane.",
    "copy_failed": "The copy into the other account did not finish.",
    "copy_refused": "The session cannot be copied into the other account, so nothing was stopped.",
    "kit_not_applied": "The kit could not be applied to the target account.",
    "resume_not_typed": "The resume command was not confirmed in the pane.",
    "resume_not_idle": "The session did not come up idle under the target account.",
    "exit_not_confirmed": "/exit was typed but the input box did not show it. Clear the input box and look at the pane.",
    "limit_menu_stuck": "The usage-limit menu did not close on Esc. Close it in the pane, then run this again.",
    "no_session_id": "Herdr reports no session id for this pane (its account may have no Herdr state hook), so it cannot be switched.",
    "draft_image": "Its input box holds an image, which cannot be carried over. The session was left alone.",
    "draft_unreadable": "The draft in its input box could not be read, so nothing was cleared.",
    "draft_not_cleared": "The input box did not clear on Ctrl+C. Look at the pane.",
    "start_not_confirmed": "The fresh Claude did not come up and take its first message under the target account.",
    "started_elsewhere": "The fresh Claude runs under another account than the one named, so it was given nothing.",
})

# Claude asks whose session this is when one is resumed under another account. This turns the question off for that one command; no key answers it.
SWITCH_NO_ACCOUNT_DIALOG = "CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1"
SWITCH_SETTLE = 3.0  # seconds a dialog must stay before it counts

# A draft in the input box is read the way Claude hands it to an editor (Ctrl+G), in full, with pasted blocks expanded.
SWITCH_DRAFT_EDITORS = ("nvim", "vim", "vi", "nano")
SWITCH_DRAFT_FILE = re.compile(r"(?:^|/)claude-prompt-[^/]*\.md$")
SWITCH_DRAFT_MAX = 100_000  # one paste is one argument of one Herdr call
SWITCH_IMAGE_MARK = "[Image #"
SWITCH_PLACEHOLDER = re.compile(r"\[Pastedtext#\d+(?:\+\d+lines?)?\]")  # in a box's words with the spaces taken out
# With "Show last response in external editor" on, Claude writes that reply above the draft, between lines that start like these, and takes both out
# again when the editor saves (read from Claude Code 2.1.357).
SWITCH_CONTEXT_ABOVE = "# ─── Claude's last response (for reference; removed on save)"
SWITCH_CONTEXT_BELOW = "# ─── Write your reply below this line"

# The launch options of `claude` by how many words follow each (`claude --help`, 2.1.357).
SWITCH_OPTION_FLAG = frozenset({
    "--allow-dangerously-skip-permissions", "--ax-screen-reader", "--bare", "--brief", "--chrome", "--no-chrome", "--dangerously-skip-permissions",
    "--disable-slash-commands", "--exclude-dynamic-system-prompt-sections", "--ide", "--restricted", "--safe-mode", "--strict-mcp-config", "--verbose",
})
SWITCH_OPTION_ONE = frozenset({
    "--agent", "--agents", "--append-system-prompt", "--autocompact", "--debug-file", "--effort", "--fallback-model", "--model", "-n", "--name",
    "--permission-mode", "--setting-sources", "--settings", "--system-prompt", "--system-prompt-snapshot", "--remote-control-session-name-prefix",
    "--plugin-dir", "--plugin-url",
})
SWITCH_OPTION_OPTIONAL = frozenset({"-d", "--debug", "--remote-control", "--prompt-suggestions"})
SWITCH_OPTION_MANY = frozenset({"--add-dir", "--allowedTools", "--allowed-tools", "--betas", "--disallowedTools", "--disallowed-tools", "--mcp-config", "--tools"})
# These belong to the old conversation or to another way of starting, so a fresh session never gets them: how many words follow.
SWITCH_OPTION_DROPPED = {"-c": "none", "--continue": "none", "--fork-session": "none", "-r": "optional", "--resume": "optional", "--session-id": "one",
                         "--from-pr": "optional", "-w": "optional", "--worktree": "optional", "--tmux": "none", "--teleport": "optional", "-p": "none", "--print": "none"}
# Only a word shaped like an option is ever printed: a value that starts with a dash after an option not known here looks like one more option.
SWITCH_OPTION_NAME = re.compile(r"-[A-Za-z]|--[A-Za-z][A-Za-z0-9-]{0,60}")
SWITCH_OPTION_UNNAMED = "a word that is not an option name"


# A line that cannot carry every option never keeps these: skipping permission prompts must not outlive the limits it ran under.
SWITCH_SKIPS_PERMISSIONS = frozenset({"--dangerously-skip-permissions", "--allow-dangerously-skip-permissions"})


def switch_launch_options(argv: list[str]) -> tuple[list[str], list[str], list[str]]:
    """(the words a fresh session is started with, the names of the options among them, the names of those left out because they are unknown here or
    cannot be typed). The first prompt and whatever picks a conversation up again are not options of a fresh session."""
    kept: list[str] = []
    names: list[str] = []
    left_out: list[str] = []
    index = 1
    while index < len(argv) and argv[index] != "--":
        word = argv[index]
        index += 1
        if not word.startswith("-") or word == "-":
            continue
        name, equals, _ = word.partition("=")
        arity = SWITCH_OPTION_DROPPED.get(name) or ("none" if name in SWITCH_OPTION_FLAG else "one" if name in SWITCH_OPTION_ONE else
                                                    "optional" if name in SWITCH_OPTION_OPTIONAL else "many" if name in SWITCH_OPTION_MANY else None)
        values: list[str] = []
        if not equals:
            while index < len(argv) and (arity == "one" and not values or arity == "many" and not argv[index].startswith("-")
                                         or arity in ("optional", None) and not values and not argv[index].startswith("-")):
                values.append(argv[index])
                index += 1
        if name in SWITCH_OPTION_DROPPED:
            continue
        if arity is None or any(ord(char) < 32 or ord(char) == 127 for value in (word, *values) for char in value):
            shown = name if SWITCH_OPTION_NAME.fullmatch(name) else SWITCH_OPTION_UNNAMED
            if shown not in left_out:
                left_out.append(shown)  # unknown here, or it holds a control character, which would act as a key in the shell it is typed into
            continue
        kept += [word, *values]
        names.append(name)
    return kept, names, left_out


def switch_old_argv(session: str, pane_id: str, pid: int | None) -> list[str] | None:
    """The words the pane's Claude was started with, or None when Herdr does not list its process."""
    for process in handoff_pane_processes(session, pane_id):
        if process.get("pid") == pid:
            return handoff_process_argv(process) or None
    return None


def switch_launch_command(folder: Path, fm_home: object, options: list[str]) -> str:
    """The line that starts a fresh Claude under an account. It carries no message: that is sent once this Claude is seen to run there."""
    command = " ".join(["claude", *(shlex.quote(word) for word in options)])
    home = claude_dirs.fm_home_field(fm_home)
    if home:
        command = f"{claude_dirs.FM_HOME_VARIABLE}={shlex.quote(home)} {command}"
    field = claude_dirs.config_dir_field(folder)  # None for the default folder, which a shell that exports another one must unset
    return f"CLAUDE_CONFIG_DIR={shlex.quote(field)} {command}" if field else f"(unset CLAUDE_CONFIG_DIR; {command})"


def switch_draft_matches(held: str, draft: str) -> bool:
    """Whether the input box shows this draft, or a part of it: a long box scrolls, and a pasted block is a placeholder."""
    words = "".join(draft.split())
    at = 0
    for part in SWITCH_PLACEHOLDER.split("".join(held.split())):
        at = words.find(part, at)
        if at < 0:
            return False
        at += len(part)
    return bool(words)


def switch_draft_from_file(held: str, content: str) -> str | None:
    """The draft in the file Claude wrote for the editor, or None when it is not what the box shows. Only the block Claude itself writes above a draft is
    left out: every other line is the person's own, a `#` line too."""
    lines = (content[:-1] if content.endswith("\n") else content).split("\n")
    if lines[0].startswith(SWITCH_CONTEXT_ABOVE):
        end = next((at for at, line in enumerate(lines) if line.startswith(SWITCH_CONTEXT_BELOW)), None)
        if end is None:
            return None
        lines = lines[end + 1:]
        if lines and not lines[0]:
            del lines[0]
    draft = "\n".join(lines)
    return draft if switch_draft_matches(held, draft) else None


def switch_read_draft(path: Path) -> str:
    """The editor's file: a plain file of this user, of a size one paste can carry."""
    try:
        info = os.lstat(path)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > SWITCH_DRAFT_MAX:
            return ""
        return path.read_text(errors="replace")
    except OSError:
        return ""


class OldCannotAnswer(Exception):
    """The account a session is switched from cannot write the handoff, so the session is copied instead."""
# The refusals a pane on the usage-limit menu gets for the menu itself: the checks before them (the pane, the fleet rules, the focus) have passed.
SWITCH_LIMIT_REFUSALS = {"working", "blocked", "not_idle", "dialog_open", "composer_unknown"}


def switch_confirm_string(session: str, ref: dict[str, str], account: str) -> str:
    return f"switch-restart:{session}:{ref['pane_id']}:{ref['id8']}:{account}"


def handoff_shell_prompt(text: str) -> bool:
    """Whether the last line of a pane's screen can be a shell prompt: it is not blank, not a rule, not Claude's footer or dialog, and not what
    Claude prints as it leaves (the resume hint). It does not look at how the line ends, because prompts end in a folder name, a branch, a clock or a
    symbol of the owner's choosing. What proves the old agent is gone is its pid record (`SwitchRun.agent_gone`); this only says the screen has
    moved on to a line of the shell's."""
    lines = [line.rstrip() for line in handoff_plain(text).rstrip("\n").split("\n") if line.strip()]
    if not lines:
        return False
    last = lines[-1]
    if HANDOFF_RULE.match(last) or any(word in last for word in SWITCH_CLAUDE_SCREEN):
        return False
    return not last.lstrip().startswith(("⏺", "✻", "✳", "⏵"))  # Claude's own markers: a reply, a timing line, a spinner, the mode footer


def switch_exit_typed(pane: dict[str, Any]) -> bool:
    """Whether the pane's old agent was told to exit."""
    return bool(pane.get("exit_typed_at") or pane.get("exit_text_typed_at"))


def switch_redacted(text: object, session_id: str | None) -> str:
    """A message for a record or the screen without the full session id."""
    value = str(text)
    return value.replace(session_id, session_id[:8]) if session_id else value


def switch_running_account(switch: Any, session_id: str, to: str, source: str | None) -> tuple[str | None, int | None, tuple[str, str] | None]:
    """(the account the session runs under, its process, why the switch is refused). The config folder whose live pid record names the session is the
    account it runs under, and that copy is the one to carry, so `--from` may only agree with it: a stale pick would copy an old log and hand off from it."""
    folders = claude_dirs.claude_config_dirs(CLAUDE_PROJECTS_DIR.parent)
    live = [(folder, pid) for folder in folders for pid in [claude_dirs.live_session_pid(folder, session_id)] if pid is not None]
    if len(live) != 1:
        why = "No running process names this session" if not live else "Running processes in more than one account name this session"
        return None, None, ("account_unknown", f"{why}, so the account it runs under cannot be proved.")
    folder, pid = live[0]
    name = next((account.name for account in switch.load_accounts().values() if switch.same_folder(account.folder, folder)), None)
    if name is None:
        hint = switch.add_hint(switch.suggested_name(folder), folder)
        return None, pid, ("account_unknown", f"The pane runs under {switch.short(folder)}, which is not in the account map. {hint}")
    if name == to:
        return name, pid, ("already_there", f"The pane already runs under account {to!r}.")
    if source is not None and source != name:
        return name, pid, ("other_account", f"The pane runs under account {name!r}, not {source!r}.")
    return name, pid, None


def switch_restart_plan(
    args: argparse.Namespace, session: str, ref: dict[str, str] | None = None, fleet: HandoffFleet | None = None,
    world: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """The preview of one switch-restart: the pane's refusals (the handoff-restart ones), the account it runs under, the switch tool's own preview
    (guard included) and the kit, and whether the target holds what the chain needs. Private keys start with `_` and are never printed or recorded.
    `switch-bulk` passes each pane's `ref` and one `fleet` for the whole run."""
    ref = ref or handoff_parse_refs([args.pane])[0]
    fleet = fleet or HandoffFleet(session, bool(args.skip_fleet_gauge), list(args.fleet_home or []))
    world = world or handoff_world(session)
    plan: dict[str, Any] = {
        "session": session, "pane_id": ref["pane_id"], "id8": ref["id8"], "to": args.to, "refused": None, "switch": None, "limit_menu": False,
        "fm_home": None, "fm_home_unreadable": False,  # the FM_HOME the resume line will carry
        "confirm": switch_confirm_string(session, ref, args.to), "fleet_gauge": fleet.summary(), "skip_fleet_gauge": fleet.skipped,
        "fixed_request": HANDOFF_REQUEST, "fixed_resume": HANDOFF_RESUME_TEXT, "_fleet_incomplete": fleet.incomplete(),
        "label": handoff_pane_label(world, ref["pane_id"]), "path": "handoff", "draft": False, "copy_problem": None,
        "launch_options": [], "left_out_options": [], "launch_options_unreadable": False,
    }

    def refuse(reason: str, detail: str, sub: str | None = None) -> dict[str, Any]:
        plan["refused"] = {"reason": reason, "detail": detail}
        if sub:
            plan["refused"]["fleet_rule"] = sub
        return plan

    problem = handoff_refusal(ref, world, fleet, session)
    if problem is not None and problem[0] in SWITCH_LIMIT_REFUSALS and handoff_limit_menu(handoff_read_visible(session, ref["pane_id"])):
        plan["limit_menu"], plan["path"], problem = True, "copy", None
    if problem is not None and problem[0] == "composer_not_empty":
        composer, held = handoff_classify(handoff_read_visible(session, ref["pane_id"]))
        if composer == "typed" and SWITCH_IMAGE_MARK in (held or ""):
            problem = ("draft_image", None)
        elif composer == "typed":
            plan["draft"], problem = True, None
    if problem is not None:
        reason, sub = problem
        return refuse(reason, HANDOFF_REASON_TEXT.get(reason, reason), sub)
    pane = world["panes"][ref["pane_id"]]
    session_id = handoff_pane_session_id(pane)
    if session_id is None:
        return refuse("no_session_id", HANDOFF_REASON_TEXT["no_session_id"])
    if sum(other.get("agent") == "claude" and handoff_pane_session_id(other) == session_id for other in world["panes"].values()) > 1:
        return refuse("duplicate", "Another pane holds this same session, so its old agent could not be proved stopped. Close one of them.")
    plan["_terminal_id"] = pane.get("terminal_id")
    plan["_session_id"] = session_id
    try:
        switch = claude_dirs.load_script("claude-account-switch.py")
    except ImportError as error:
        raise OrganizerError(f"switch-restart needs the account switch tool: {error}") from None
    try:
        source, pid, problem = switch_running_account(switch, session_id, args.to, args.source)
        if problem is not None:
            return refuse(problem[0], switch_redacted(problem[1], session_id)[:400])
        readable, fm_home = (True, args.fm_home) if args.fm_home is not None else claude_dirs.process_fm_home(pid)
        plan["_source"], plan["_fm_home"] = source, fm_home
        plan["fm_home"], plan["fm_home_unreadable"] = fm_home, not readable
        outcome = switch.run_switch(session_id, args.to, source, fm_home, f"{ref['pane_id']}:{ref['id8']}", session, execute=False)
    except (switch.SwitchError, OSError) as error:
        return refuse("switch_refused", switch_redacted(error, session_id)[:400])
    found = outcome["plan"]
    kit = found.get("kit") or switch.kit_status(found)  # not computed by the tool when the copy is blocked, and the fresh session needs it too
    argv = switch_old_argv(session, ref["pane_id"], pid)
    plan["_options"], plan["launch_options"], plan["left_out_options"] = switch_launch_options(argv) if argv else ([], [], [])  # only names are shown
    plan["launch_options_unreadable"] = argv is None
    plan["switch"] = {
        "from": found["from"], "from_kind": found["from_kind"], "to_kind": found["to_kind"], "files": len(found["files"]),
        "bytes": sum(item["size"] for item in switch.to_copy(found)), "state": switch.plan_state(found),
        "kit": {key: kit.get(key) for key in ("kit_file", "missing", "blocked", "differs", "not_installed", "dangling", "work_only", "chain_gaps", "error")},
    }
    if found["no_source"]:
        return refuse("switch_refused", f"Only account {args.to!r} holds this session, so there is nothing to switch. Use handoff-restart.")
    if found["problems"]:
        if plan["path"] == "copy":
            return refuse("switch_refused", switch_redacted(" ".join(found["problems"]), session_id)[:400])
        plan["copy_problem"] = switch_redacted(" ".join(found["problems"]), session_id)[:400]  # it matters only if the old account cannot answer
    if kit.get("error"):
        return refuse("chain_not_ready", f"The kit cannot be used: {switch_redacted(kit['error'], session_id)[:300]}")
    remaining = [name for name in kit.get("chain_gap_ids", []) if name not in (kit.get("missing") or [])]
    if remaining:
        import claude_account_kit as account_kit

        fix = switch.kit_command("init", "--from", "<account>")
        why = " ".join(kit.get("problems") or []) or f"Make a kit from an account that has {'it' if len(remaining) == 1 else 'them'}: {fix}"
        return refuse("chain_not_ready", f"Account {args.to!r} lacks {' and '.join(account_kit.chain_gap_words(remaining))}, and the kit will not add {'it' if len(remaining) == 1 else 'them'}. {why}")
    return plan


class SwitchRun(HandoffRun):
    """One switch-restart: the handoff run's record and checks. The usual way writes the handoff on the old account, stops it and starts a fresh Claude
    on the target that reads the document. When the old account cannot answer, the session is copied, resumed on the target and restarted there."""

    def __init__(self, session: str, run_id: str, accepted: list[dict[str, Any]], handoff_timeout: float, meta: dict[str, Any], args: argparse.Namespace,
                 session_id: str, options: list[str]):
        super().__init__(session, run_id, accepted, handoff_timeout, meta)
        self.args = args
        self.session_id = session_id  # in memory only: never recorded
        self.options = options  # the old Claude's launch options, not recorded either
        self.switch = claude_dirs.load_script("claude-account-switch.py")
        self.command: str | None = None  # the line typed into the shell
        self.plain_command: str | None = None  # the same without any option value, for a file or a page
        self.target_folder: Path | None = None
        self.asking_old = False
        self.copying = False
        self.draft: str | None = None
        self.draft_placed = False
        self.source_folder = next((account.folder for account in self.switch.load_accounts().values() if account.name == args.source), None)

    def same_terminal(self, pane_id: str, pane: dict[str, Any]) -> None:
        """The pane is still the terminal the plan saw: after /exit `check` cannot be used (the pane no longer reports Claude), so this is the identity test."""
        planned = self.terminals.get(pane_id)
        if planned and pane.get("terminal_id") and pane.get("terminal_id") != planned:
            self.fail(pane_id, "session_moved")

    def screen(self, pane_id: str) -> str:
        return self.read_screen(pane_id)

    def cannot_answer(self, pane_id: str, entries: list[dict[str, Any]]) -> None:
        if not self.asking_old:
            return
        if handoff_limit_menu(self.read_screen(pane_id)):
            raise OldCannotAnswer("its usage limit is reached")
        if handoff_api_error(entries):
            raise OldCannotAnswer("its turn ended in an API error")

    def read_screen(self, pane_id: str) -> str:
        """The pane's screen. It is read as a pane, not as an agent: after /exit the pane has none, and Herdr refuses `agent read` on it with
        `agent_not_found`. A read that fails because the pane closed a moment after the last look is `pane_closed`, not a Herdr fault."""
        try:
            return run_command(["pane", "read", pane_id, "--source", "visible", "--format", "ansi"], self.session)
        except OrganizerError:
            if self.find(pane_id) is None:
                self.fail(pane_id, "pane_closed")
            raise

    def agent_gone(self) -> bool:
        """Whether no running Claude process has a pid record, in any config folder, that names this session: the old agent has really stopped. A
        pid record is Claude's own and does not depend on what Herdr reports for the pane after the process is gone."""
        return all(claude_dirs.live_session_pid(folder, self.session_id) is None for folder in claude_dirs.claude_config_dirs(CLAUDE_PROJECTS_DIR.parent))

    def dismiss_limit_menu(self, pane_id: str, id8: str) -> None:
        """Esc closes the usage-limit menu, which is its stop-and-wait choice: nothing is bought and no model changes. Enter is never sent to it."""
        handoff_call(["pane", "send-keys", pane_id, "escape"], self.session)
        self.update(pane_id, limit_menu_dismissed_at=now())
        deadline = time.monotonic() + handoff_seconds(10)
        while True:
            pane = self.check(pane_id, id8, quiet=False, empty=False)
            if pane.get("agent_status") in HANDOFF_QUIET_STATUSES and handoff_classify(self.read_screen(pane_id))[0] in ("empty", "typed"):
                return
            if time.monotonic() >= deadline:
                self.fail(pane_id, "limit_menu_stuck")
            self.wait(handoff_seconds(0.25))

    # the draft
    def editors(self, pane_id: str) -> dict[str, list[int]]:
        """Each draft file a terminal editor of the pane holds open, with that editor's processes."""
        found: dict[str, list[int]] = {}
        for process in handoff_pane_processes(self.session, pane_id):
            argv, pid = handoff_process_argv(process), process.get("pid")
            if argv and isinstance(pid, int) and pid > 1 and Path(argv[0]).name in SWITCH_DRAFT_EDITORS:
                for word in argv[1:]:
                    if SWITCH_DRAFT_FILE.search(word):
                        found.setdefault(word, []).append(pid)
        return found

    def close_editor(self, pane_id: str, path: str) -> None:
        """Stop the editor opened on this file, by its exact process ids, without saving: Claude then keeps the box as it was."""
        for number in (signal.SIGTERM, signal.SIGKILL):
            pids = self.editors(pane_id).get(path) or []
            if not pids:
                return
            for pid in pids:
                try:
                    os.kill(pid, number)
                except OSError:
                    pass
            deadline = time.monotonic() + handoff_seconds(3)
            while self.editors(pane_id).get(path) and time.monotonic() < deadline:
                time.sleep(handoff_seconds(0.1))  # not self.wait: a Ctrl-C must not leave the editor open

    def wait_composer(self, pane_id: str, id8: str, wanted: str, reason: str, *, quiet: bool = False) -> None:
        deadline = time.monotonic() + handoff_seconds(10)
        while True:
            self.check(pane_id, id8, quiet=quiet, empty=False)
            if handoff_classify(self.read_screen(pane_id))[0] == wanted:
                return
            if time.monotonic() >= deadline:
                self.fail(pane_id, reason)
            self.wait(handoff_seconds(0.25))

    def carry_draft(self, pane_id: str, id8: str, held: str) -> None:
        """Read the draft through Ctrl+G, save it in the run record, and only then clear the box."""
        self.begin(pane_id, "draft")
        if SWITCH_IMAGE_MARK in held:
            self.fail(pane_id, "draft_image")
        handoff_call(["pane", "send-keys", pane_id, "ctrl+g"], self.session)
        self.update(pane_id, draft_read_typed_at=now())
        deadline = time.monotonic() + handoff_seconds(10)
        path = next(iter(self.editors(pane_id)), None)
        while path is None:
            if time.monotonic() >= deadline:
                self.fail(pane_id, "draft_unreadable", f"Ctrl+G opened none of {', '.join(SWITCH_DRAFT_EDITORS)}. Look at the pane.")
            self.wait(handoff_seconds(0.25))
            path = next(iter(self.editors(pane_id)), None)
        draft = None
        try:
            draft = switch_draft_from_file(held, switch_read_draft(Path(path)))
            if draft and SWITCH_IMAGE_MARK not in draft:
                self.update(pane_id, draft=draft, draft_saved_at=now())  # saved before anything is cleared
        finally:
            self.close_editor(pane_id, path)
        if draft is None:
            self.fail(pane_id, "draft_unreadable", "What the editor holds is not what the box shows.")
        if SWITCH_IMAGE_MARK in draft:
            self.fail(pane_id, "draft_image")
        self.wait_composer(pane_id, id8, "typed", "draft_unreadable", quiet=True)  # Ctrl+C would interrupt a turn that started while the editor was open
        self.draft = draft
        handoff_call(["pane", "send-keys", pane_id, "ctrl+c"], self.session)  # once: a second Ctrl+C would end Claude
        self.update(pane_id, draft_clear_typed_at=now())
        self.wait_composer(pane_id, id8, "empty", "draft_not_cleared")

    def paste(self, pane_id: str, draft: str) -> bool:
        """Put the draft into the input box as one pasted block, never with Enter, and see that the box holds it."""
        words = "".join(char for char in draft if char in "\n\t" or (ord(char) >= 32 and ord(char) != 127))
        try:
            handoff_call(["pane", "send-text", pane_id, f"\x1b[200~{words}\x1b[201~"], self.session)
        except OrganizerError:
            return False  # Herdr's message would repeat the draft
        self.update(pane_id, draft_paste_typed_at=now())
        deadline = time.monotonic() + handoff_seconds(10)
        while True:
            composer, held = handoff_classify(self.read_screen(pane_id))
            if composer in ("typed", "menu") and switch_draft_matches(held or "", words):
                return True
            if time.monotonic() >= deadline:
                return False
            time.sleep(handoff_seconds(0.25))

    def draft_paste_when(self, pane_id: str) -> str:
        pane = self.record["panes"][pane_id]
        message = switch_exit_typed(pane) and self.documents.get(pane_id) and (not self.copying or pane.get("clear_text_typed_at"))
        return "after typing the resume message" if message else "by hand"

    def draft_kept_words(self, pane_id: str) -> str:
        when = self.draft_paste_when(pane_id)
        return f'Its unsent draft was not put back. It is saved in {self.path} under "draft": paste it {when}, if the box does not hold it already.'

    def place_draft(self, pane_id: str) -> None:
        """The draft goes back into the old session's box while that agent was never told to exit, and into the new one's only once it has its message,
        so that typing that message by hand never sends the draft with it. Only into an empty box, so nothing is typed into a dialog."""
        if self.draft is None:
            return
        record = self.record["panes"][pane_id]
        sent = record.get("state") == "sent"
        tried = sent or not switch_exit_typed(record)
        if tried:
            folder = self.target_folder if sent else self.source_folder
            deadline = time.monotonic() + handoff_seconds(30 if sent else 5)
            try:
                while True:
                    pane = self.find(pane_id)
                    if pane is None:
                        break
                    planned = self.terminals.get(pane_id)
                    if (pane.get("agent") == "claude" and not pane.get("focused") and (not planned or pane.get("terminal_id") in (None, planned))
                            and self.draft_may_go(pane_id, folder)):
                        composer, held = handoff_classify(self.read_screen(pane_id))
                        if composer == "typed" and switch_draft_matches(held or "", self.draft):
                            self.draft_placed = True
                            break
                        if composer == "empty":
                            self.draft_placed = self.paste(pane_id, self.draft)
                            break
                    if time.monotonic() >= deadline:
                        break
                    time.sleep(handoff_seconds(0.5))
            except (OrganizerError, HandoffNeedsYou):
                pass
            except KeyboardInterrupt:  # caught here, so the run still says how to finish by hand and where the draft is
                self.stop.set()
        self.update(pane_id, draft_pasted=self.draft_placed)
        if not self.draft_placed:
            if tried and self.stop.is_set():
                words = f'Interrupted while its draft was being put back: look at the box; it is saved in {self.path} under "draft".'
            elif sent:
                words = f'Its draft was not pasted back: it is saved in {self.path} under "draft".'
            else:
                words = self.draft_kept_words(pane_id)
            self.notes[pane_id] = f"{self.notes.get(pane_id, '')} {words}".strip()

    # step A
    def stop_agent(self, pane_id: str, id8: str) -> None:
        self.begin(pane_id, "stop_agent")
        self.check(pane_id, id8, quiet=False, empty=False)
        if handoff_limit_menu(self.read_screen(pane_id)):
            self.dismiss_limit_menu(pane_id, id8)
        self.check(pane_id, id8)
        handoff_call(["pane", "send-text", pane_id, SWITCH_EXIT_TEXT], self.session)
        self.update(pane_id, exit_text_typed_at=now())
        deadline = time.monotonic() + handoff_seconds(5)
        while True:
            composer = handoff_classify(handoff_read_visible(self.session, pane_id))
            if composer[0] in ("menu", "typed") and composer[1] == SWITCH_EXIT_TEXT:
                break
            if time.monotonic() >= deadline:
                self.fail(pane_id, "exit_not_confirmed")
            self.wait(handoff_seconds(0.2))
        handoff_call(["pane", "send-keys", pane_id, "Enter"], self.session)
        self.update(pane_id, exit_typed_at=now())
        deadline = time.monotonic() + handoff_seconds(SWITCH_EXIT_WAIT)
        previous = None
        while True:
            pane = self.find(pane_id)
            if pane is None:
                self.fail(pane_id, "pane_closed")
            self.same_terminal(pane_id, pane)
            screen = self.read_screen(pane_id)
            last = next((line.rstrip() for line in reversed(handoff_plain(screen).rstrip("\n").split("\n")) if line.strip()), "")
            if self.agent_gone() and handoff_shell_prompt(screen):
                if last == previous:  # the same line on two reads a moment apart: the shell has drawn its prompt and is waiting
                    break
                previous = last
            else:
                previous = None
            if time.monotonic() >= deadline:
                self.fail(pane_id, "no_shell_prompt")
            self.wait(handoff_seconds(0.25))
        self.update(pane_id, state="agent_stopped")

    # step B
    def check_copy(self, pane_id: str) -> None:
        """Whether the target can take a copy, asked before the old agent is stopped: a session that cannot be copied is left running."""
        self.begin(pane_id, "copy_check")
        args = self.args
        try:
            found = self.switch.run_switch(
                self.session_id, args.to, args.source, args.fm_home, f"{pane_id}:{self.session_id[:8]}", self.session, execute=False
            )["plan"]
        except (self.switch.SwitchError, OSError, self.switch.TRANSFER.TransferError) as error:
            self.fail(pane_id, "copy_refused", switch_redacted(error, self.session_id)[:200])
        if found["problems"]:
            self.fail(pane_id, "copy_refused", switch_redacted(" ".join(found["problems"]), self.session_id)[:300])

    def copy(self, pane_id: str) -> None:
        self.begin(pane_id, "copy")
        args = self.args
        try:
            outcome = self.switch.run_switch(
                self.session_id, args.to, args.source, args.fm_home, f"{pane_id}:{self.session_id[:8]}", self.session, execute=True
            )
        except (self.switch.SwitchError, OSError, self.switch.TRANSFER.TransferError) as error:
            self.fail(pane_id, "copy_failed", switch_redacted(error, self.session_id)[:200])
        if outcome["code"] != 0:
            why = outcome["err"] or " ".join(outcome["plan"]["problems"]) or "the switch tool refused"
            self.fail(pane_id, "copy_failed", switch_redacted(why, self.session_id)[:300])
        result = outcome["kit_result"] or {"state": "no_kit"}
        found = outcome["plan"]
        self.target_folder = Path(found["to_folder"])
        named = f"claude --resume {shlex.quote(self.session_id)}"
        if named not in found["resume_command"]:
            self.fail(pane_id, "copy_failed", "The resume command is not one this command knows.")
        line = lambda words: found["resume_command"].replace(named, " ".join([SWITCH_NO_ACCOUNT_DIALOG, named, *(shlex.quote(word) for word in words)]), 1)
        self.command, self.plain_command = line(self.options), line(self.flags())
        added = (result.get("result") or {}).get("hooks_added", []) + (result.get("result") or {}).get("skills_added", [])
        self.update(pane_id, state="copied", copied=outcome["copied"], kit_state=result["state"], kit_added=added)
        self.check_chain(pane_id, result)

    def check_chain(self, pane_id: str, result: dict[str, Any]) -> None:
        if result["state"] == "refused":
            self.fail(pane_id, "kit_not_applied", switch_redacted(result["error"], self.session_id)[:200])
        import claude_account_kit as account_kit

        gaps = account_kit.chain_gaps(self.target_folder)
        if gaps:
            self.fail(pane_id, "chain_not_ready", f"{self.args.to!r} lacks {' and '.join(gaps)}")

    def apply_kit(self, pane_id: str, id8: str, document: str) -> None:
        """The target gets what the kit holds for it before the old session is stopped, so a target that cannot be prepared costs nothing."""
        self.begin(pane_id, "kit")
        self.check(pane_id, id8)
        args = self.args
        try:
            found = self.switch.run_switch(
                self.session_id, args.to, args.source, args.fm_home, f"{pane_id}:{self.session_id[:8]}", self.session, execute=False
            )["plan"]
            result = self.switch.kit_apply(found)
        except (self.switch.SwitchError, OSError) as error:
            self.fail(pane_id, "switch_refused", switch_redacted(error, self.session_id)[:200])
        self.target_folder = Path(found["to_folder"])
        added = (result.get("result") or {}).get("hooks_added", []) + (result.get("result") or {}).get("skills_added", [])
        self.update(pane_id, kit_state=result["state"], kit_added=added)
        self.check_chain(pane_id, result)
        self.command = switch_launch_command(self.target_folder, args.fm_home, self.options)
        self.plain_command = switch_launch_command(self.target_folder, args.fm_home, self.flags())

    # step C
    def type_command(self, pane_id: str) -> None:
        """Type the start or resume line at the shell the old agent left."""
        pane = self.find(pane_id)
        if pane is None:
            self.fail(pane_id, "pane_closed")
        self.same_terminal(pane_id, pane)
        if pane.get("focused"):
            self.fail(pane_id, "focused")
        if not self.agent_gone() or not handoff_shell_prompt(self.read_screen(pane_id)):
            self.fail(pane_id, "no_shell_prompt")
        self.update(pane_id, resume_typed_at=now())  # recorded before it is sent: it is never typed twice
        try:
            handoff_call(["pane", "send-text", pane_id, self.command], self.session)
            handoff_call(["pane", "send-keys", pane_id, "Enter"], self.session)
        except OrganizerError:  # its text holds the whole command, launch option values and all
            self.fail(pane_id, "herdr_error")

    def pane_sessions(self, pane_id: str) -> list[tuple[Path, str]]:
        """(config folder, session id) of each pid record of a process of the pane: a Claude runs under the account in whose folder it wrote its record."""
        own = CLAUDE_PROJECTS_DIR.parent
        found = []
        for process in handoff_pane_processes(self.session, pane_id):
            pid = process.get("pid")
            for folder, record in claude_dirs.pid_session_records(pid, own) if isinstance(pid, int) and pid > 0 else []:
                found.append((folder, str(record.get("sessionId") or "")))
        return found

    def folder_words(self, folder: Path) -> str:
        name = next((account.name for account in self.switch.load_accounts().values() if self.switch.same_folder(account.folder, folder)), None)
        return f"account {name!r}" if name else str(self.switch.short(folder))

    def draft_may_go(self, pane_id: str, wanted: Path) -> bool:
        """Whether the pane's Claude runs under the account `wanted`: another account is never given the draft."""
        sessions = self.pane_sessions(pane_id)
        return bool(sessions) and all(self.switch.same_folder(folder, wanted) for folder, _ in sessions)

    def took_prompt(self, running: str, document: str) -> bool:
        log = handoff_session_log(self.target_folder, running)
        return log is not None and document.encode() in log.read_bytes()[-HANDOFF_TAIL_BYTES:]

    def wait_started(self, pane_id: str) -> None:
        """The pane runs a new Claude under the target, and only then is it sent its first message: a shell alias or function named `claude` can pick
        another account, and that account must never be given the handoff."""
        self.begin(pane_id, "wait_started")
        document = self.documents[pane_id]
        deadline = time.monotonic() + handoff_seconds(SWITCH_RESUME_WAIT)
        stuck_since = None
        running, sent = None, False
        while True:
            pane = self.find(pane_id)
            if pane is None:
                self.fail(pane_id, "pane_closed")
            self.same_terminal(pane_id, pane)
            if pane.get("agent") == "claude":
                sessions = self.pane_sessions(pane_id)
                elsewhere = next((folder for folder, _ in sessions if not self.switch.same_folder(folder, self.target_folder)), None)
                if elsewhere is not None:
                    self.fail(pane_id, "started_elsewhere", f"it runs under {self.folder_words(elsewhere)}")
                running = next((found for _, found in sessions if SAFE_SESSION_ID.match(found) and found != self.session_id), None)
                status = pane.get("agent_status")
                composer = handoff_classify(self.read_screen(pane_id))[0]
                if running and composer == "empty" and not self.record["panes"][pane_id].get("came_up_at"):
                    self.update(pane_id, came_up_at=now())
                if status == "blocked" or composer == "dialog":  # folder trust, or a permission prompt
                    stuck_since = stuck_since or time.monotonic()
                    if time.monotonic() - stuck_since >= handoff_seconds(SWITCH_SETTLE):
                        self.fail_blocked(pane_id)
                else:
                    stuck_since = None
                    if running and not sent and status in HANDOFF_QUIET_STATUSES and composer == "empty" and not pane.get("focused"):
                        self.update(pane_id, prompt_sent_at=now())  # recorded before it is sent: it is never sent twice
                        try:
                            handoff_call(["agent", "prompt", pane_id, HANDOFF_RESUME_TEXT.format(path=document)], self.session)
                        except OrganizerError as error:
                            self.fail(pane_id, "herdr_error", switch_redacted(error, self.session_id)[:200])
                        sent = True
                    elif running and sent and (status == "working" or status in HANDOFF_QUIET_STATUSES and self.took_prompt(running, document)):
                        break
            if time.monotonic() >= deadline:
                self.fail(pane_id, "focused" if running and not sent and pane.get("focused") else "start_not_confirmed")
            self.wait(handoff_seconds(0.5))
        self.update(pane_id, state="sent", account=self.args.to, id8_after=running[:8])

    # step D
    def wait_resumed(self, pane_id: str, id8: str) -> None:
        self.begin(pane_id, "wait_resumed")
        deadline = time.monotonic() + handoff_seconds(SWITCH_RESUME_WAIT)
        while True:
            pane = self.find(pane_id)
            if pane is None:
                self.fail(pane_id, "pane_closed")
            self.same_terminal(pane_id, pane)
            status = pane.get("agent_status")
            if pane.get("agent") == "claude" and handoff_pane_id8(pane) == id8:
                if status == "blocked":
                    self.fail_blocked(pane_id)
                if status in HANDOFF_QUIET_STATUSES and claude_dirs.live_session_pid(self.target_folder, self.session_id) is not None:
                    break
            if time.monotonic() >= deadline:
                self.fail(pane_id, "resume_not_idle")
            self.wait(handoff_seconds(0.5))
        self.update(pane_id, state="resumed", account=self.args.to, came_up_at=now())

    def copy_and_resume(self, pane_id: str, id8: str) -> None:
        """The way for an account that cannot answer: the whole session goes to the target, is resumed there and restarted from a handoff."""
        self.copying, self.command = True, None
        self.check_copy(pane_id)
        self.stop_agent(pane_id, id8)
        self.copy(pane_id)
        self.begin(pane_id, "resume_session")
        self.type_command(pane_id)
        self.wait_resumed(pane_id, id8)
        started = self.ask(pane_id, id8)
        document = self.validate(pane_id, id8, started)
        self.quiet_gate(pane_id, id8)
        pinned = self.clear(pane_id, id8)
        self.resume(pane_id, pinned, document)

    def prepare(self, pane_id: str, id8: str) -> bool:
        """Before anything is asked of the old account: close its usage-limit menu and carry a draft out of its input box. Whether that account may be
        asked to write the handoff."""
        self.begin(pane_id, "prepare")
        self.check(pane_id, id8, quiet=False, empty=False)
        answers = True
        if handoff_limit_menu(self.read_screen(pane_id)):
            self.update(pane_id, limit_menu_at_start=True)
            self.dismiss_limit_menu(pane_id, id8)
            self.update(pane_id, old_account_cannot_answer="its usage limit is reached")
            answers = False
        self.check(pane_id, id8, empty=False)
        composer, held = handoff_classify(self.read_screen(pane_id))
        if composer == "typed":
            self.carry_draft(pane_id, id8, held or "")
        elif handoff_composer_reason(composer):
            self.fail(pane_id, handoff_composer_reason(composer))
        return answers

    def handoff_on_old(self, pane_id: str, id8: str) -> str | None:
        """The handoff document the old account wrote, or None when it cannot answer."""
        self.asking_old = True
        try:
            started = self.ask(pane_id, id8)
            return self.validate(pane_id, id8, started)
        except OldCannotAnswer as reason:
            self.update(pane_id, old_account_cannot_answer=str(reason))
            return None
        finally:
            self.asking_old = False

    def run_pane(self, pane_id: str, id8: str) -> None:
        try:
            document = self.handoff_on_old(pane_id, id8) if self.prepare(pane_id, id8) else None
            if document is None:
                self.copy_and_resume(pane_id, id8)
            else:
                self.quiet_gate(pane_id, id8)
                self.apply_kit(pane_id, id8, document)
                self.stop_agent(pane_id, id8)
                self.begin(pane_id, "start_fresh")
                self.type_command(pane_id)
                self.wait_started(pane_id)
        except HandoffNeedsYou:
            pass
        except (HandoffStopped, KeyboardInterrupt):
            self.update(pane_id, state="interrupted", reason="interrupted")
        except OrganizerError as error:
            self.update(pane_id, state="needs_you", reason="herdr_error", detail=switch_redacted(error, self.session_id)[:200])
        except Exception as error:  # a bug here must stop this pane
            self.update(pane_id, state="needs_you", reason="internal_error", detail=type(error).__name__)
        finally:
            self.place_draft(pane_id)

    def option_names(self) -> list[str]:
        """The names of the launch options that are carried, without their values."""
        return switch_launch_options(["claude", *self.options])[1]

    def flags(self) -> list[str]:
        """The carried options that take no value, so a line holding only these holds nothing of what the person passed in. When that leaves a
        valued option off, the flags that skip permission prompts are left off too."""
        names = self.option_names()
        kept = [name for name in names if name in SWITCH_OPTION_FLAG]
        return kept if len(kept) == len(names) else [name for name in kept if name not in SWITCH_SKIPS_PERMISSIONS]

    def resume_steps(self, names_only: bool = False) -> list[dict[str, Any]]:
        """As for a handoff run, with the steps of the switch. The text holds the full session id the record never keeps. With `names_only`, for a
        caller that puts the steps in a file or on a page, the line that starts or resumes Claude holds no option value (a value can hold anything):
        its flags stay, and the other options are named. A step with no `line` is a second thing to copy for the line before it."""
        steps: list[dict[str, Any]] = []
        command = self.plain_command if names_only else self.command
        valued = [name for name in self.option_names() if name not in SWITCH_OPTION_FLAG] if names_only else []
        more = (f" The old Claude was also started with {', '.join(valued)}. Their values are not kept here, so add them yourself if the session "
                "needs them.") if valued else ""
        skipped = [name for name in self.option_names() if name in SWITCH_SKIPS_PERMISSIONS] if valued else []
        if skipped:
            more += f" Left off this line until those are back: {', '.join(skipped)}."
        account = f"account {self.args.to!r}"

        def add(pane_id: str, line: str | None, say: str, copy: str | None, where: str = "shell", after: str = "") -> None:
            steps.append({"pane_id": pane_id, "line": f"{self.name(pane_id)}: {line}{after}" if line else None, "say": say + after, "copy": copy,
                          "where": where})

        for pane_id, pane in self.record["panes"].items():
            if pane.get("state") == "sent":
                continue
            # On the usual way the start line carries no message: what the fresh Claude is told is typed once it is up.
            message = "" if self.copying or not self.documents.get(pane_id) else HANDOFF_RESUME_TEXT.format(path=self.documents[pane_id])
            then = f"  Then, once Claude is up under {account}, type: {message}" if message else ""
            if switch_exit_typed(pane):
                if command and not pane.get("resume_typed_at"):
                    if pane.get("step") == "stop_agent":  # that step ends only once the old agent is seen to be gone
                        add(pane_id, f"/exit was typed and may have run. Once the old agent has stopped, run at a shell prompt in that pane: {command}{then}",
                            "/exit was typed and may have run. Once the old agent has stopped, run this at a shell prompt in that pane.", command, after=more)
                    else:
                        done = " and the copy is done" if pane.get("copied") is not None else ""
                        add(pane_id, f"the old agent was stopped{done}. At a shell prompt in that pane, run: {command}{then}",
                            f"The old agent was stopped{done}. At a shell prompt in that pane, run this.", command, after=more)
                    if message:
                        add(pane_id, None, f"Then, once Claude is up under {account}, type this into it.", message, "claude")
                elif not command:
                    extra = (f" --from {shlex.quote(self.args.source)}" if self.args.source else "") + (f" --fm-home {shlex.quote(self.args.fm_home)}" if self.args.fm_home else "")
                    copying = f"python3 {shlex.quote(str(SWITCH_SCRIPT))} {self.session_id} --to {self.args.to}{extra} --execute"
                    add(pane_id, f"/exit was typed and may have run. Once the old agent has stopped, run: {copying}, then the resume command it prints.",
                        "/exit was typed and may have run. Once the old agent has stopped, run this, then the resume command it prints.", copying)
                elif pane.get("reason") == "herdr_error" and pane.get("step") in ("start_fresh", "resume_session"):
                    words = "he old agent was stopped, and the next line may not have been typed or submitted. Only if the pane shows a shell prompt without it, run"
                    add(pane_id, f"t{words}: {command}{then}", f"T{words} this.", command, after=more)
                    if message:
                        add(pane_id, None, f"Then, once Claude is up under {account}, type this into it.", message, "claude")
                elif not self.copying and pane.get("reason") == "started_elsewhere":  # first: it holds whether or not the message was sent before
                    what = ("a Claude in that pane now runs under another account" if pane.get("prompt_sent_at")
                            else "the Claude that started runs under another account and was given nothing")
                    words = f"{what} (a shell alias or function named claude can do that)."
                    add(pane_id, f"{words} /exit it, start Claude under {account} (/status shows which), and type: {message}",
                        f"{words[0].upper()}{words[1:]} /exit it, start Claude under {account} (/status shows which), and type this into it.", message, "claude")
                elif not self.copying and pane.get("prompt_sent_at"):
                    look = f"Look at the pane: it should show Claude under {account} reading {self.documents[pane_id]}."
                    if pane.get("reason") == "blocked":  # it asks something about the message, so the message got there
                        add(pane_id, f"the fresh Claude was sent its handoff. {look}", f"The fresh Claude was sent its handoff. {look}", None, "claude")
                    else:  # recorded before it is sent, so it is never sent twice: that is no proof that it arrived
                        words = f"the fresh Claude's handoff message may not have arrived. {look} If the conversation does not show the message,"
                        add(pane_id, f"{words} type: {message}", f"T{words[1:]} type this into it.", message, "claude")
                elif not self.copying:
                    words = "the command that starts the fresh Claude was typed, and it was not given its handoff."
                    add(pane_id, f"{words} Once Claude is in that pane under {account} (/status shows it), type: {message}",
                        f"T{words[1:]} Once Claude is in that pane under {account} (/status shows it), type this into it.", message, "claude")
                elif not pane.get("clear_text_typed_at"):
                    add(pane_id, f"the resume command was typed. Look at the pane: it should show the session running under {account}.",
                        f"The resume command was typed. Look at the pane first: it should show the session running under {account}. "
                        "Only if it shows a shell prompt, run this.", command, after=more)
            elif self.documents.get(pane_id):
                add(pane_id, f"nothing was stopped, and the session still runs where it was. Its handoff is in {self.documents[pane_id]}.",
                    "Nothing was stopped, and the session still runs where it was. Its handoff is in this file.", self.documents[pane_id], "file")
        steps += super().resume_steps()
        if self.draft is not None and not self.draft_placed:
            for pane_id, pane in self.record["panes"].items():
                if pane.get("state") != "sent":
                    add(pane_id, self.draft_kept_words(pane_id), f'Its unsent draft was not put back. It is saved in this file under "draft": paste it '
                        f"{self.draft_paste_when(pane_id)}, if the box does not hold it already.", str(self.path), "file")
        return steps


def switch_pane_args(args: argparse.Namespace, private: dict[str, Any]) -> argparse.Namespace:
    """The command's arguments as they hold for one pane: the account it runs under and the FM_HOME it was started with."""
    return argparse.Namespace(**{**vars(args), "source": private["_source"], "fm_home": private["_fm_home"]})


def switch_way_words(plan: dict[str, Any], source: str, to: str) -> list[str]:
    """What the run does with one pane, in words."""
    if plan["path"] == "copy":
        words = [f"It is on the usage-limit menu, so account {source!r} cannot answer: the session is copied to {to!r}, resumed there and restarted from a handoff."]
    else:
        words = [f"A handoff is written on account {source!r}, then a fresh Claude on {to!r} reads it. If {source!r} cannot answer, the session is copied "
                 f"to {to!r} and resumed there instead."]
    if plan.get("copy_problem"):
        words.append(f"If {source!r} cannot answer, the session cannot be copied, so it is left running: {plan['copy_problem']}")
    if plan["draft"]:
        words.append("The draft in its input box is carried over, not sent.")
    if plan["launch_options_unreadable"]:
        words.append("Its launch options could not be read, so Claude is started with none.")
    elif plan["launch_options"]:
        words.append(f"Launch options carried over: {', '.join(plan['launch_options'])}.")
    if plan["left_out_options"]:
        words.append(f"Not carried over, since they are not known here: {', '.join(plan['left_out_options'])}.")
    return words


def switch_restart_command(args: argparse.Namespace) -> None:
    session = args.session or os.environ.get("HERDR_SESSION")
    if not session:
        raise OrganizerError("switch-restart needs a named Herdr session. Pass --session <name>.")
    if args.handoff_timeout <= 0:
        raise OrganizerError("--handoff-timeout must be a positive number of seconds.")
    if args.confirm and not args.execute:
        raise OrganizerError("--confirm only applies together with --execute.")
    if args.fm_home is not None and claude_dirs.fm_home_field(args.fm_home) is None:
        raise OrganizerError("--fm-home must be an absolute path.")
    plan = switch_restart_plan(args, session)
    incomplete = plan.pop("_fleet_incomplete")
    private = {key: plan.pop(key) for key in [key for key in plan if key.startswith("_")]}
    if not args.execute:
        print(json.dumps({"mode": "preview", **plan}, indent=2))
        if args.json:
            return
        if plan["refused"]:
            print(f"Refused: {plan['refused']['detail']}")
        else:
            for line in switch_way_words(plan, plan["switch"]["from"], args.to):
                print(line)
            print(f"Preview only. Re-run with --execute --confirm {plan['confirm']!r} to switch {handoff_pane_name(plan['label'], plan['pane_id'])} to account "
                  f"{args.to!r}. This shares the session's history with account {args.to!r}.")
        return
    require_execute_confirmation(args.execute, args.confirm, plan["confirm"], "Switch restart")
    if incomplete:
        homes = ", ".join(str(number) for number in incomplete)
        raise OrganizerError(
            f"fleet_gauge_incomplete: the firstmate context gauge failed for home {homes}, so a pane that home owns could not "
            "be ruled out. Nothing was sent. Fix the gauge, or pass --skip-fleet-gauge to go on without that rule."
        )
    if plan["refused"]:
        result = {"mode": "execute", "session": session, "run_id": None, "record": None, "panes": [], "refused": [{"pane_id": plan["pane_id"], "label": plan["label"], **plan["refused"]}],
                  "resume_lines": [], "sent": 0}
        _handoff_print_result(args, result)
        raise OrganizerError("Nothing was typed: the switch was refused.", suppress_message=True)
    accepted = [{"pane_id": plan["pane_id"], "id8": plan["id8"], "label": plan.get("label", ""), "terminal_id": private["_terminal_id"]}]
    with batch_run_lock("switch-restart"):
        run = SwitchRun(
            session, handoff_run_id(), accepted, float(args.handoff_timeout),
            {"kind": "switch-restart", "to": args.to, "from": (plan["switch"] or {}).get("from"), "fleet_gauge": plan["fleet_gauge"],
             "skip_fleet_gauge": plan["skip_fleet_gauge"], "confirm": plan["confirm"]},
            switch_pane_args(args, private), private["_session_id"], private["_options"],
        )
        run.run_pane(plan["pane_id"], plan["id8"])
    panes = run.shown_panes()
    result = {
        "mode": "execute", "session": session, "run_id": run.record["run_id"], "record": str(run.path), "panes": panes, "refused": [],
        "resume_lines": run.resume_lines(), "interrupted": run.stop.is_set() or any(item["state"] == "interrupted" for item in panes),
        "sent": sum(1 for item in panes if item["state"] == "sent"),
    }
    _handoff_print_result(args, result)
    if result["sent"] != 1 or run.draft is not None and not run.draft_placed:
        raise OrganizerError("The pane did not reach the end of the restart.", suppress_message=True)


# ---- switch-bulk: switch-restart for many panes, one after another ----
#
# Each pane is planned and run exactly as switch-restart does it, on its own record. The preview's confirm string names the account and the session ids
# that will be switched; a run switches only those, re-planning each right before it. A pane that is refused or stops never stops the rest.

FIRSTMATE_SWITCH_SCRIPT = "fm-account-switch.sh"
FIRSTMATE_PREVIEW_TIMEOUT = 120


def switch_bulk_confirm(session: str, account: str, id8s: list[str], keys: list[str]) -> str:
    homes = f":firstmate={','.join(sorted(keys))}" if keys else ""
    return f"switch-bulk:{session}:{account}:{','.join(sorted(id8s))}{homes}"


def switch_bulk_approved(confirm: str | None, session: str, account: str) -> tuple[set[str], set[str]]:
    """The session ids and the firstmate calls a confirm string approves."""
    prefix = f"switch-bulk:{session}:{account}:"
    rest = confirm[len(prefix):] if confirm and confirm.startswith(prefix) else ""
    panes, _, homes = rest.partition(":firstmate=")
    ids = panes.split(",") if panes else []
    keys = homes.split(",") if homes else []
    if not (ids or keys) or not all(re.fullmatch(r"[A-Za-z0-9-]{8}", item) for item in ids) or not all(re.fullmatch(r"[0-9a-f]{8}", key) for key in keys):
        raise OrganizerError(f"switch-bulk requires the --confirm string its preview prints for session {session!r} and account {account!r}.")
    return set(ids), set(keys)


def switch_firstmate_refusal(
    args: argparse.Namespace, switch: Any, accounts: dict[str, Any], target: Any, world: dict[str, Any], pane_id: str
) -> tuple[str, str] | None:
    """For a personal target: why a firstmate task pane may not be handed to its home's switch, or None. Conn cannot see what that script
    checks, so the work-to-personal guard is applied here, to the account the pane runs under now."""
    session_id = handoff_pane_session_id(world["panes"].get(pane_id) or {})
    if session_id is None:
        return "account_unknown", "Herdr reports no session id for this pane, so its account cannot be checked."
    try:
        source, _, problem = switch_running_account(switch, session_id, args.to, args.source)
        if source is not None:
            switch.guard(accounts[source], target)
    except (switch.SwitchError, OSError) as error:
        return "switch_refused", switch_redacted(error, session_id)[:400]
    return (problem[0], switch_redacted(problem[1], session_id)[:400]) if problem else None


def switch_firstmate_stale(
    args: argparse.Namespace, session: str, switch: Any, accounts: dict[str, Any], target: Any, call: dict[str, Any]
) -> str | None:
    """Why a home's `--task` call for a personal target may not run any more, or None. The panes were checked before the plain ones were switched,
    which can take hours, so the records and the accounts are read again right before the call."""
    if not call["guarded"]:
        return None
    try:
        records = {record["task"]: record for record in owner_records(session, [call["state"]])}
        world = handoff_world(session)
        for task in call["guarded"]:
            record = records.get(task)
            if record is None:
                return f"Task {task} has no record any more, so its account cannot be checked. Preview again."
            pane_id = record["values"].get("herdr_pane_id")
            why = switch_firstmate_refusal(args, switch, accounts, target, world, pane_id)
            if why is not None:
                return f"Task {task} in {handoff_pane_name(handoff_pane_label(world, pane_id), pane_id)}: {why[1]}"
    except OrganizerError as error:
        return f"Its task panes could not be checked again: {str(error)[:200]}"
    return None


def switch_fleet_home(fleet: HandoffFleet, pane: dict[str, Any]) -> dict[str, Any] | None:
    """The firstmate home a fleet pane belongs to: the one whose task record names it, else the closest one whose folder it works in. None when
    neither says."""
    for record in fleet.records:
        if record["values"].get("herdr_pane_id") == str(pane.get("pane_id")):
            return next((item for item in fleet.homes if item["state"] == record["state_dir"]), None)
    folders = [Path(os.path.realpath(pane[key])) for key in ("cwd", "foreground_cwd") if isinstance(pane.get(key), str) and pane[key]]
    roots = [(Path(os.path.realpath(item["home"])), item) for item in fleet.homes]
    inside = [(len(root.parts), item) for root, item in roots if any(folder == root or root in folder.parents for folder in folders)]
    return max(inside, key=lambda pair: pair[0])[1] if inside else None


def switch_firstmate_calls(
    args: argparse.Namespace, switch: Any, accounts: dict[str, Any], target: Any, fleet: HandoffFleet, world: dict[str, Any], rows: list[dict[str, Any]]
) -> tuple[list[dict[str, Any]], str | None]:
    """(the homes whose own account switch this run calls, what to say about them). A firstmate, second mate or crew session is restarted by its
    home's firstmate, never by Conn. `--all` calls each home that has the script; a named pane that is a firstmate task goes to its home's with
    `--task`. That script moves whatever its home tells it to, so while the account map holds a work account a personal target never gets `--all`:
    only the task panes whose account Conn can check are handed over. Marks those rows."""
    folder = target.folder
    personal = target.kind != "work"
    each_task = not args.all or (personal and any(account.kind == "work" for account in accounts.values()))
    scripts = [(item, script) for item in fleet.homes for script in [handoff_home_script(item, FIRSTMATE_SWITCH_SCRIPT)[1]] if script is not None]
    if args.source and scripts:
        return [], "Firstmate's own switch takes no --from, so it was not called. Leave --from out to switch firstmate's sessions too."
    selections: list[tuple[dict[str, Any], Path, list[str]]] = []
    handed: dict[str, list[str]] = {}  # home -> the task ids a personal target's guard passed, to be checked again before the call
    notes: list[str] = []
    if not each_task:
        selections = [(item, script, ["--all"]) for item, script in scripts]
    else:
        for item, script in scripts:
            tasks: list[str] = []
            for row in rows:
                record = next((record for record in fleet.records if record["state_dir"] == item["state"]
                               and record["values"].get("herdr_pane_id") == row["pane_id"]), None)
                if record is None or row["reason"] != "fleet_pane":
                    continue
                why = switch_firstmate_refusal(args, switch, accounts, target, world, row["pane_id"]) if personal else None
                if why is not None:
                    row.update(reason=why[0], detail=why[1])
                    continue
                tasks.append(record["task"])
                row.update(action="firstmate", reason=None, detail=f"task {record['task']}")
            if tasks:
                selections.append((item, script, [word for task in tasks for word in ("--task", task)]))
                handed[str(item["home"])] = tasks if personal else []
        if args.all and scripts:
            notes.append(f"The account map holds a work account and {args.to!r} is a personal one, so no home is switched with --all: Conn cannot "
                         "see what that would move. Only the task panes whose account it can check are handed over.")
    with_script = [item for item, _ in scripts]
    without: list[str] = []
    unnamed: set[str] = set()  # homes known only by their layout, whose switch is not run
    for row in rows:
        if row["reason"] != "fleet_pane":
            continue
        owner = switch_fleet_home(fleet, world["panes"].get(row["pane_id"]) or {})
        if owner is not None and owner.get("inferred"):
            row["detail"] = "This pane belongs to firstmate. Conn found its home only by the pane's folder, so it does not run that home's switch."
            unnamed.add(switch.short(owner["home"]))
            continue
        if not scripts:
            continue
        if owner is None:
            row["detail"] = "This pane belongs to firstmate, and Conn cannot tell which home owns it, so it may not be switched."
        elif owner not in with_script:
            row["detail"] = f"This pane belongs to firstmate, and its home has no bin/{FIRSTMATE_SWITCH_SCRIPT}, so nothing switches it."
            without.append(switch.short(owner["home"]))
        elif not each_task:
            row["detail"] = "This pane belongs to firstmate. Firstmate's own switch, below, decides about it."
        else:
            row["detail"] = "This pane belongs to firstmate and has no task record. " + (
                "Without one its account cannot be checked for a personal account." if personal else "Use --all to switch its home."
            )
    if without:
        notes.append(f"No bin/{FIRSTMATE_SWITCH_SCRIPT} in {', '.join(sorted(set(without)))}, so nothing switches the firstmate panes there.")
    calls = []
    for item, script, selection in selections:
        arguments = ["--to", str(folder), *selection]
        identity = "\0".join([os.path.realpath(item["home"]), os.path.realpath(script), *arguments])  # what the confirm string covers
        calls.append({
            "home": item["home"], "script": script, "args": arguments, "name": switch.short(item["home"]), "script_name": switch.short(script),
            "state": item["state"], "guarded": handed.get(str(item["home"]), []),
            "key": hashlib.sha256(identity.encode()).hexdigest()[:8],
        })
    if unnamed:
        notes.append("To have the switch of a home at an unusual place called too, name the home: "
                     + " ".join(f"--fleet-home {shlex.quote(home)}" for home in sorted(unnamed)))
    if not scripts and not unnamed and any(row["reason"] == "fleet_pane" for row in rows):
        notes.append(f"No firstmate home here has bin/{FIRSTMATE_SWITCH_SCRIPT}, so nothing switches the firstmate panes.")
    return calls, " ".join(notes) or None


class SwitchSignal(KeyboardInterrupt):
    """SIGTERM or SIGHUP, which end a switch-bulk run the way Ctrl-C does."""


class SwitchSignals:
    """SIGTERM and SIGHUP during one switch-bulk run. The first raises `SwitchSignal` when it lands on work that may be cut (`work`), and is
    otherwise only noted, so the run still reaches its summary. Later ones are ignored: they never cut the ending short."""

    def __init__(self) -> None:
        self.received = False
        self.hung_up = False
        self.cutting = False
        self.previous: dict[int, Any] = {}

    def __enter__(self) -> "SwitchSignals":
        for number in (signal.SIGTERM, signal.SIGHUP):
            if signal.getsignal(number) != signal.SIG_IGN:  # a run under nohup stays deaf to the closing terminal
                self.previous[number] = signal.signal(number, self.handle)
        return self

    def __exit__(self, *error: Any) -> None:
        for number, handler in self.previous.items():
            signal.signal(number, handler)

    def handle(self, number: int, frame: Any) -> None:
        first, self.received = not self.received, True
        self.hung_up = self.hung_up or number == signal.SIGHUP
        if first and self.cutting:
            raise SwitchSignal()

    @contextmanager
    def work(self) -> Any:
        try:
            self.cutting = True
            if self.received:
                raise SwitchSignal()
            yield
        finally:
            self.cutting = False


def switch_say(text: str, stream: Any) -> bool:
    """Print for a run that must still write its record and summary when its terminal is gone. False when the text could not be shown."""
    try:
        print(text, file=stream, flush=True)
        return True
    except OSError:
        with open(os.devnull, "w") as nowhere:
            os.dup2(nowhere.fileno(), stream.fileno())  # somewhere for what is still buffered, and for the last flush at exit
        return False


def switch_bulk_keep(path: Path, text: str) -> None:
    """The summary of a run whose terminal may not show it. It holds the lines that finish a pane by hand, so only its owner may read it."""
    ensure_private_directory(path.parent)
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as handle:
        handle.write(text + "\n")


def switch_firstmate_run(call: dict[str, Any], session: str, extra: list[str], capture: bool, timeout: float | None) -> tuple[int | None, str, bool]:
    """(exit status, what it said, whether the run was told to stop) of one home's `fm-account-switch.sh`, run with that home's FM_HOME. A None
    status: it was not run or did not finish. Without `capture` it writes straight to this terminal, so a long run shows its progress. Ctrl-C reaches
    the script too (the same terminal), a SIGTERM or SIGHUP to this run is passed to it as SIGTERM, and it is waited for, so that it can stop by
    itself; only a second Ctrl-C kills it."""
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("FM_") and key not in ("HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_SOCKET_PATH")}
    env.update(FM_HOME=os.path.realpath(call["home"]), HERDR_SESSION=session)
    interrupted = False
    try:
        if not handoff_script_safe(call["script"]):
            return None, f"{call['script']} was not run: it must be a plain file of this user that no one else may write.", False
        sys.stdout.flush()
        with tempfile.TemporaryFile("w+", errors="replace") as out, tempfile.TemporaryFile("w+", errors="replace") as err:  # files, so no pipe fills up while it is waited for
            process = subprocess.Popen(
                [str(call["script"]), *call["args"], *extra], env=env, cwd=str(call["home"]), stdin=subprocess.DEVNULL,
                stdout=out if capture else None, stderr=err if capture else None,
            )
            deadline = None if timeout is None else time.monotonic() + timeout
            while True:
                try:
                    process.wait(None if deadline is None else max(0.0, deadline - time.monotonic()))
                    break
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                    return None, f"It did not finish within {timeout:g} seconds.", interrupted
                except KeyboardInterrupt as stop:
                    if interrupted:
                        process.kill()
                    else:
                        interrupted = True
                        if isinstance(stop, SwitchSignal):  # Ctrl-C reaches the script by itself; a signal to this run may not
                            process.send_signal(signal.SIGTERM)  # not SIGINT: a background job and what it starts ignore that one
                        switch_say("Waiting for firstmate's switch to stop by itself. Press Ctrl-C again to stop it at once.", sys.stderr)
            said = []
            for stream in (out, err):
                stream.seek(0)
                said.append(stream.read())
    except OSError as error:
        return None, f"It could not be run: {error.strerror or type(error).__name__}.", interrupted
    return process.returncode, "\n".join(part.rstrip() for part in said if part.strip()), interrupted


def switch_bulk_rows(args: argparse.Namespace, session: str, fleet: HandoffFleet, world: dict[str, Any]) -> tuple[list[dict[str, Any]], int]:
    """The preview: one row for each pane named, or with `--all` for each pane that runs an agent, and how many panes without one are not listed."""
    without_agent = 0
    if args.all:
        refs = [{"pane_id": pane_id, "id8": handoff_pane_id8(pane)} for pane_id, pane in world["panes"].items() if pane.get("agent")]
        without_agent = len(world["panes"]) - len(refs)
    else:
        refs = handoff_parse_refs(args.pane)
    rows: list[dict[str, Any]] = []
    seen: set[str] = set()
    for ref in refs:
        row: dict[str, Any] = {
            "pane_id": ref["pane_id"], "id8": ref["id8"], "label": handoff_pane_label(world, ref["pane_id"]), "action": "skip",
            "reason": None, "detail": None, "from": None, "files": None, "bytes": None, "limit_menu": False,
        }
        rows.append(row)
        if ref["pane_id"] in seen:
            row.update(reason="duplicate", detail=HANDOFF_REASON_TEXT["duplicate"])
            continue
        seen.add(ref["pane_id"])
        try:
            plan = switch_restart_plan(args, session, ref, fleet, world)
        except OrganizerError as error:
            row.update(reason="herdr_error", detail=str(error)[:200])
        except Exception as error:  # one pane's bug never hides the others
            row.update(reason="internal_error", detail=type(error).__name__)
        else:
            if plan["refused"]:
                row.update(reason=plan["refused"]["reason"], detail=plan["refused"]["detail"])
            else:
                found = plan["switch"]
                row.update(action="switch", limit_menu=plan["limit_menu"], files=found["files"], bytes=found["bytes"], **{"from": found["from"]})
                row["kit_adds"] = sorted(found["kit"].get("missing") or [])
                row["fm_home"], row["fm_home_unreadable"] = plan["fm_home"], plan["fm_home_unreadable"]
                for key in ("path", "draft", "launch_options", "left_out_options", "launch_options_unreadable", "copy_problem"):
                    row[key] = plan[key]
    return rows, without_agent


# How a pane ends when its new Claude was waited for and did not come up under the target. So many of those with no new Claude coming up between
# them point at the target account or the shell rather than at the panes, so switch-bulk stops there instead of ending more sessions.
SWITCH_NOT_UP = ("start_not_confirmed", "started_elsewhere", "blocked", "resume_not_idle")
SWITCH_MISSING_LIMIT = 2
SWITCH_HELD_BACK = "Not started: two panes had no fresh Claude come up, and none came up between them."


def switch_bulk_one(
    args: argparse.Namespace, session: str, row: dict[str, Any], report: Callable[[dict[str, Any]], None]
) -> tuple[dict[str, Any], list[str], bool]:
    """One pane of a run: the plan again (the pane may have changed while the others ran), then switch-restart's chain. Returns the row, the
    lines that resume it by hand when it stopped, and whether a Ctrl-C ends the run here. `report` hears the run record's name as soon as there is
    one."""
    ref = {"pane_id": row["pane_id"], "id8": row["id8"]}
    fleet = HandoffFleet(session, bool(args.skip_fleet_gauge), list(args.fleet_home))  # read again: firstmate may have taken the pane since
    if fleet.incomplete():
        return {**row, "state": "skipped", "reason": "fleet_gauge_incomplete",
                "detail": "The context gauge failed, so it could not be ruled out that firstmate owns this pane."}, [], False
    world = handoff_world(session)
    plan = switch_restart_plan(args, session, ref, fleet, world)
    if plan["refused"]:
        return {**row, "state": "skipped", "reason": plan["refused"]["reason"], "detail": plan["refused"]["detail"]}, [], False
    private = {key: plan[key] for key in plan if key.startswith("_")}
    accepted = [{**ref, "label": plan.get("label", ""), "terminal_id": private["_terminal_id"]}]
    run = SwitchRun(
        session, handoff_run_id(), accepted, float(args.handoff_timeout),
        {"kind": "switch-restart", "bulk": True, "to": args.to, "from": plan["switch"]["from"], "fleet_gauge": plan["fleet_gauge"],
         "skip_fleet_gauge": plan["skip_fleet_gauge"], "confirm": args.confirm},
        switch_pane_args(args, private), private["_session_id"], private["_options"],
    )
    report({"event": "running", "pane_id": ref["pane_id"], "id8": ref["id8"], "record": run.path.name})
    run.run_pane(ref["pane_id"], ref["id8"])
    found = run.record["panes"][ref["pane_id"]]
    came_up = bool(found.get("came_up_at"))
    not_up = found.get("step") in ("wait_started", "wait_resumed") and found.get("reason") in SWITCH_NOT_UP
    result = {**row, "from": plan["switch"]["from"], "state": found["state"], "record": str(run.path), "reason": None, "detail": None,
              "kit_added": found.get("kit_added") or [], "note": run.notes.get(ref["pane_id"]),
              "draft_left": run.draft is not None and not run.draft_placed,
              "old_account_could_not_answer": found.get("old_account_cannot_answer"), "resume": run.resume_steps(names_only=bool(args.progress_file)),
              "fresh_claude": True if came_up else False if not_up else None}  # None: no start was reached
    if found["state"] != "sent":
        reason = found.get("reason") or "internal_error"
        words = HANDOFF_REASON_TEXT.get(reason, reason)
        result.update(reason=reason, detail=f"{words} ({found['detail']})" if found.get("detail") else words)
    if result["note"]:
        result["detail"] = f"{result['detail']} {result['note']}" if result["detail"] else result["note"]
    return result, run.resume_lines(), run.stop.is_set()


@contextmanager
def switch_bulk_progress(path: str | None) -> Iterable[Callable[[dict[str, Any]], None]]:
    """`--progress-file`: a new private file that gets one JSON line when a pane's run record exists, one when a pane is done and one at the end, so
    that a caller that is not this terminal can follow the run. A `done` line holds the pane's resume steps, so the file is as private as they are.
    A path that exists, a link included, is refused."""
    if path is None:
        yield lambda event: None
        return
    try:
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    except OSError as error:
        raise OrganizerError(f"--progress-file {path!r} could not be made as a new file: {error.strerror}.") from None
    try:
        yield lambda event: os.write(descriptor, (json.dumps(event) + "\n").encode())
    finally:
        os.close(descriptor)


def switch_file_row(row: dict[str, Any]) -> dict[str, Any]:
    """A row as a file holds it. Its note can quote the command a permission prompt waits on: that is transcript text, which goes to the terminal only,
    as in the run record."""
    note = row.get("note")
    return {**row, "note": None, "detail": (row.get("detail") or "").removesuffix(note).strip() or None} if note else row


def switch_bulk_run_line(args: argparse.Namespace, session: str, confirm: str) -> str:
    words = ["python3", str(Path(__file__).resolve()), "--session", session, "switch-bulk", "--to", args.to]
    words += ["--all"] if args.all else [word for ref in args.pane for word in ("--pane", ref)]
    words += ["--from", args.source] if args.source else []
    words += ["--fm-home", args.fm_home] if args.fm_home else []
    words += ["--handoff-timeout", f"{args.handoff_timeout:g}"] if args.handoff_timeout != 600.0 else []
    words += ["--skip-fleet-gauge"] if args.skip_fleet_gauge else []
    words += ["--skip-firstmate"] if args.skip_firstmate else []
    words += [word for home in args.fleet_home for word in ("--fleet-home", home)]
    words += ["--execute", "--confirm"]
    return " ".join(shlex.quote(word) for word in words) + f" '{confirm}'"


def switch_bulk_kit_words(account: str, ids: list[str]) -> tuple[str, str]:
    """What the kit writes into the target account, in words, and the command that takes it out again."""
    import claude_account_kit as account_kit

    switch = claude_dirs.load_script("claude-account-switch.py")
    return ", ".join(account_kit.chain_gap_words(ids)), switch.kit_command("undo", "--account", shlex.quote(account), "--go")


def switch_bulk_print_preview(args: argparse.Namespace, result: dict[str, Any]) -> None:
    print(f"switch-bulk preview: Herdr session {result['session']!r}, to account {args.to!r}")
    print()
    for row in result["panes"]:
        if row["action"] == "switch":
            copied = row["path"] == "copy"
            way = "handoff there, then a fresh session"
            if copied:
                size = f"{row['files']} file{'s' if row['files'] != 1 else ''}, {row['bytes']:,} bytes to copy"
                way = f"on the usage-limit menu (Esc is pressed first), so the session is copied and resumed: {size}"
            started = "resumed" if copied else "started"
            home = f"; {started} with FM_HOME={claude_dirs.load_script('claude-account-switch.py').short(row['fm_home'])}" if row["fm_home"] else ""
            if row["fm_home_unreadable"]:
                home = f"; its FM_HOME could not be read, so it is {started} without one (--fm-home sets it)"
            draft = "; its draft is carried over, not sent" if row["draft"] else ""
            options = ""
            if row["launch_options_unreadable"]:
                options = "; its launch options could not be read, so it starts with none"
            elif row["launch_options"]:
                options = f"; launch options: {', '.join(row['launch_options'])}"
            if row["left_out_options"]:
                options += f"; leaves out {', '.join(row['left_out_options'])} (not known here)"
            conflict = f"; if it cannot answer, the session cannot be copied and is left running: {row['copy_problem']}" if row.get("copy_problem") else ""
            words = f"switch from {row['from']!r}: {way}{draft}{options}{home}{conflict}"
        elif row["action"] == "firstmate":
            words = f"through firstmate, below ({row['detail']})"
        else:
            words = f"skip  {row['detail']}"
        print(f"  {handoff_pane_name(row['label'], row['pane_id'])}  {row['id8']}\n      {words}")
    if result["without_agent"]:
        count = result["without_agent"]
        print(f"\n{count} pane{'s' if count != 1 else ''} without an agent {'are' if count != 1 else 'is'} not listed.")
    print()
    for home in result["firstmate"]:
        print(f"Firstmate home {home['home']}, its own preview ({home['script']} {' '.join(home['args'])}):")
        for line in home["output"].splitlines() or ["(it printed nothing)"]:
            print(f"  {line}")
        if home["exit"] != 0:
            status = "" if home["exit"] is None else f" with exit status {home['exit']}"
            print(f"  Its preview failed{status}, so this home is left out of the run.")
        print()
    if result["firstmate_note"]:
        print(f"{result['firstmate_note']}\n")
    failed = [str(item["home"]) for item in result["fleet_gauge"] if item["rule6"] == "failed"]
    if failed:
        print(f"The context gauge failed for firstmate home {', '.join(failed)}, so a pane that home owns could not be ruled out: the run refuses. "
              "Fix the gauge, or add --skip-fleet-gauge to go on without that rule.\n")
    if result["kit_adds"]:
        words, undo = switch_bulk_kit_words(args.to, result["kit_adds"])
        print(f"The run also adds to account {args.to!r} from the kit: {words}. To undo: {undo}\n")
    if result["confirm"] is None:
        print("Nothing to switch. Nothing was typed or written.")
        return
    switching = sum(row["action"] == "switch" for row in result["panes"])
    if switching:
        print(f"This shares the history of each session marked \"switch\" with account {args.to!r}. An account that cannot answer gets a copy of the whole "
              "session.\n")
        print("Each session marked \"switch\" is told to stop its background tasks and scheduled jobs before it writes its handoff, and the new session "
              "is told to start them again.\n")
    homes = sum(home["exit"] == 0 for home in result["firstmate"])
    what = [f"the {switching} pane{'s' if switching != 1 else ''} marked \"switch\", one after another"] if switching else []
    what += ["what the firstmate home above lists (its script decides again when it runs)" if homes == 1
             else f"what the {homes} firstmate homes above list (their scripts decide again when they run)"] if homes else []
    print(f"Preview only. Nothing was typed or written. To switch {', then '.join(what)}:")
    print(f"  {switch_bulk_run_line(args, result['session'], result['confirm'])}")
    print("Keep the focus on the terminal that runs it: a focused pane is skipped.")


def switch_bulk_result_lines(result: dict[str, Any], approved: int) -> list[str]:
    lines: list[str] = []
    words = {"sent": "switched", "skipped": "skipped", "interrupted": "interrupted"}
    lines.append("\nSummary")
    for row in result["panes"]:
        why = f"  {row['detail']}" if row["detail"] else ""
        lines.append(f"  {words.get(row['state'], 'needs you'):<11} {handoff_pane_name(row['label'], row['pane_id'])}{why}")
    if result["resume_lines"]:
        lines.append("\nTo finish by hand:")
        for line in result["resume_lines"]:
            lines.append(f"  {line}")
    for home in result["firstmate"]:
        said = {"ran": "switched by its own script", "failed": "failed", "skipped": "skipped"}[home["state"]]
        lines.append(f"  Firstmate home {home['home']}: {said}{'  ' + home['detail'] if home['detail'] else ''}")
    for key in result["firstmate_missing"]:
        lines.append(f"  A firstmate home you confirmed was not called (:firstmate={key}): its switch script is not there now, or its path or arguments "
              "changed. Preview again.")
    if result["firstmate_note"]:
        lines.append(f"  {result['firstmate_note']}")
    if result["kit_added"]:
        words, undo = switch_bulk_kit_words(result["to"], result["kit_added"])
        lines.append(f"\nAdded to account {result['to']!r} from the kit: {words}. To undo: {undo}")
    records = [row["record"] for row in result["panes"] if row.get("record")]
    if records:
        lines.append(f"\nRun records: {Path(records[0]).parent}")
    if result["interrupted_home"]:
        lines.append(f"Interrupted while firstmate home {result['interrupted_home']} ran its own switch. No other home was started. Look at that home's sessions.")
    elif result["held_back_no_fresh_claude"]:
        lines.append(f"Stopped: two panes had no fresh Claude come up under account {result['to']!r}, and none came up between them. Look at those "
                     "panes and at that account before you run this again.")
    if result["interrupted"] and not result["interrupted_home"]:
        between = "The pane stopped between steps and no" if any(row["state"] == "interrupted" for row in result["panes"]) else "No"
        lines.append(f"Interrupted. {between} other pane was started.")
    lines.append(f"Switched {result['switched']} of {approved} confirmed pane{'s' if approved != 1 else ''}. "
          f"{result['failed']} need you, {result['skipped']} skipped.")
    if result["firstmate"]:
        ran = sum(home["state"] == "ran" for home in result["firstmate"])
        lines.append(f"Firstmate homes: {ran} of {len(result['firstmate'])} switched by their own script.")
    return lines


def switch_bulk_command(args: argparse.Namespace) -> None:
    session = args.session or os.environ.get("HERDR_SESSION")
    if not session:
        raise OrganizerError("switch-bulk needs a named Herdr session. Pass --session <name>.")
    if args.handoff_timeout <= 0:
        raise OrganizerError("--handoff-timeout must be a positive number of seconds.")
    if args.confirm and not args.execute:
        raise OrganizerError("--confirm only applies together with --execute.")
    if args.progress_file and not args.execute:
        raise OrganizerError("--progress-file only applies together with --execute.")
    if args.fm_home is not None and claude_dirs.fm_home_field(args.fm_home) is None:
        raise OrganizerError("--fm-home must be an absolute path.")
    approved, approved_homes = switch_bulk_approved(args.confirm, session, args.to) if args.execute else (set(), set())
    switch = claude_dirs.load_script("claude-account-switch.py")
    try:  # a mistyped account is one error here, not the same refusal on every pane
        accounts = switch.load_accounts()
        target = switch.resolve(args.to, accounts, "--to")
        if args.source:
            switch.resolve(args.source, accounts, "--from")
    except switch.SwitchError as error:
        raise OrganizerError(str(error)) from None
    fleet = HandoffFleet(session, bool(args.skip_fleet_gauge), list(args.fleet_home))
    world = handoff_world(session)
    rows, without_agent = switch_bulk_rows(args, session, fleet, world)
    if args.skip_firstmate:
        calls, firstmate_note = [], None
        for row in rows:
            if row["reason"] == "fleet_pane":
                row["detail"] = "This pane belongs to firstmate, which switches its own sessions."
    else:
        calls, firstmate_note = switch_firstmate_calls(args, switch, accounts, target, fleet, world, rows)
    if not args.execute:
        planned = [row["id8"] for row in rows if row["action"] == "switch"]
        firstmate, keys = [], []
        for call in calls:
            code, output, stopped = switch_firstmate_run(call, session, ["--json"] if args.json else [], True, FIRSTMATE_PREVIEW_TIMEOUT)
            if stopped:
                raise KeyboardInterrupt
            firstmate.append({"home": call["name"], "script": call["script_name"], "args": call["args"], "exit": code, "output": output})
            keys += [call["key"]] if code == 0 else []
        result = {
            "mode": "preview", "session": session, "to": args.to, "from": args.source, "panes": rows, "without_agent": without_agent,
            "kit_adds": sorted({name for row in rows if row["action"] == "switch" for name in row["kit_adds"]}),
            "firstmate": firstmate, "firstmate_note": firstmate_note,
            "confirm": switch_bulk_confirm(session, args.to, planned, keys) if planned or keys else None,
            "fleet_gauge": fleet.summary(), "skip_fleet_gauge": fleet.skipped,
        }
        if args.json:
            print(json.dumps(result, indent=2))
        else:
            switch_bulk_print_preview(args, result)
        return

    if fleet.incomplete():
        homes = ", ".join(str(number) for number in fleet.incomplete())
        raise OrganizerError(
            f"fleet_gauge_incomplete: the firstmate context gauge failed for home {homes}, so a pane that home owns could not "
            "be ruled out. Nothing was sent. Fix the gauge, or pass --skip-fleet-gauge to go on without that rule."
        )
    progress = sys.stderr if args.json else sys.stdout
    done: list[dict[str, Any]] = []
    resume_lines: list[str] = []
    interrupted = False
    interrupted_home: str | None = None
    missing, held_back, shown = 0, False, True  # panes with no fresh Claude since one last came up; whether that left one out; whether all was printed
    with SwitchSignals() as signals, batch_run_lock("switch-bulk"), switch_bulk_progress(args.progress_file) as report:
        queued = sum(row["action"] == "switch" and row["id8"] in approved for row in rows)
        started = 0
        for row in rows:
            skipped = None
            if row["action"] == "firstmate":  # its home's own switch reports on it, below
                if row["id8"] not in approved:
                    continue
                skipped = {**row, "state": "skipped", "reason": "fleet_pane",
                           "detail": "Firstmate took this pane after the preview, so Conn did not switch it. Preview again."}
            elif row["action"] != "switch":
                skipped = {**row, "state": "skipped"}
            elif row["id8"] not in approved:
                skipped = {**row, "state": "skipped", "reason": "not_previewed", "detail": "It was not in the preview you confirmed. Preview again to include it."}
            elif interrupted or signals.received:
                interrupted = True
                skipped = {**row, "state": "skipped", "reason": "interrupted", "detail": "Not started: the run was interrupted."}
            elif missing >= SWITCH_MISSING_LIMIT:
                held_back = True
                skipped = {**row, "state": "skipped", "reason": "no_fresh_claude", "detail": SWITCH_HELD_BACK}
            if skipped:
                done.append(skipped)
                report({"event": "done", "row": skipped})
                continue
            started += 1
            name = handoff_pane_name(row["label"], row["pane_id"])
            shown = switch_say(f"[{started}/{queued}] {name}: switching from {row['from']!r} to {args.to!r}...", progress) and shown
            stopped = False
            try:
                with signals.work():
                    result, lines, stopped = switch_bulk_one(args, session, row, report)
            except KeyboardInterrupt:
                result, lines = {**row, "state": "interrupted", "reason": "interrupted", "detail": HANDOFF_REASON_TEXT["interrupted"]}, []
            except OrganizerError as error:
                result, lines = {**row, "state": "needs_you", "reason": "herdr_error", "detail": str(error)[:200]}, []
            except Exception as error:  # a bug on one pane never stops the rest
                result, lines = {**row, "state": "needs_you", "reason": "internal_error", "detail": type(error).__name__}, []
            done.append(result)
            report({"event": "done", "row": switch_file_row(result)})
            resume_lines += lines
            interrupted = stopped or result["state"] == "interrupted" or signals.received
            if result.get("fresh_claude") is not None:
                missing = 0 if result["fresh_claude"] else missing + 1
            told = switch_file_row(result) if args.progress_file else result  # with --progress-file the caller keeps stderr in a file too
            said = f"switched{'. ' + told['detail'] if told['detail'] else ''}" if told["state"] == "sent" else told["detail"]
            shown = switch_say(f"[{started}/{queued}] {name}: {said}", progress) and shown
        firstmate: list[dict[str, Any]] = []
        for call in calls:
            home = {"home": call["name"], "args": call["args"], "state": "skipped", "exit": None, "detail": None, "output": None}
            firstmate.append(home)
            if call["key"] not in approved_homes:
                home["detail"] = "It was not in the preview you confirmed. Preview again to include it."
            elif interrupted or signals.received:
                interrupted = True
                home["detail"] = "Not started: the run was interrupted."
            elif missing >= SWITCH_MISSING_LIMIT:
                held_back = True
                home["detail"] = SWITCH_HELD_BACK
            else:
                stale, code, output, stopped, entered = None, None, "", False, False
                try:
                    with signals.work():
                        stale = switch_firstmate_stale(args, session, switch, accounts, target, call)
                        if stale is None:
                            shown = switch_say(f"Firstmate home {call['name']}: running its own switch...", progress) and shown
                            entered = True
                            code, output, stopped = switch_firstmate_run(
                                call, session, ["--execute", "--json"] if args.json else ["--execute"], args.json, None)
                except KeyboardInterrupt:
                    stopped = True
                if stopped and not entered:
                    interrupted = True
                    home["detail"] = "Not started: the run was interrupted."
                    continue
                if stale is not None:
                    home["detail"] = stale
                    continue
                if output and not args.json:
                    shown = switch_say(output, sys.stdout) and shown
                home.update(state="ran" if code == 0 else "failed", exit=code, output=output if args.json else None)
                if stopped:
                    interrupted, interrupted_home = True, call["name"]
                    home["detail"] = None if code == 0 else "Its switch was stopped before it finished. Look at its sessions."
                elif code != 0:
                    home["detail"] = output if code is None else f"Its switch ended with exit status {code}; its own words are above."
        for id8 in sorted(approved - {row["id8"] for row in rows}):
            gone = {"pane_id": "-", "id8": id8, "label": "", "state": "skipped", "reason": "session_moved", "detail": HANDOFF_REASON_TEXT["session_moved"]}
            done.append(gone)
            report({"event": "done", "row": gone})
        report({"event": "end", "kit_added": sorted({name for row in done for name in row.get("kit_added") or []}),
                "interrupted": interrupted or signals.received,
                "no_fresh_claude": missing >= SWITCH_MISSING_LIMIT})  # a caller with another Herdr session to switch stops on either
        switched = sum(row["state"] == "sent" for row in done)
        failed = sum(row["state"] not in ("sent", "skipped") for row in done)
        result = {
            "mode": "execute", "session": session, "to": args.to, "panes": done, "switched": switched, "failed": failed,
            "skipped": len(done) - switched - failed, "resume_lines": resume_lines, "interrupted": interrupted, "interrupted_home": interrupted_home,
            "firstmate": firstmate, "firstmate_note": firstmate_note, "firstmate_missing": sorted(approved_homes - {call["key"] for call in calls}),
            "kit_added": sorted({name for row in done for name in row.get("kit_added") or []}),
            "held_back_no_fresh_claude": held_back,
        }
        kept = HANDOFF_RUN_DIR / f"{handoff_run_id()}-summary.txt"
        lines = switch_bulk_result_lines(result, len(approved))  # not inside `work`: a signal from here on cuts nothing short
        keep = not args.progress_file  # that file already holds each pane's end, and the summary's lines hold option values no file may get
        if keep and (signals.hung_up or not shown):
            lines.append(f"This summary is also saved in {kept}")
        shown = switch_say(json.dumps(result, indent=2) if args.json else "\n".join(lines), sys.stdout) and shown
        if keep and (signals.hung_up or not shown):  # after the print, so that a failed write never costs what the terminal can still show
            switch_bulk_keep(kept, "\n".join(lines))
        named_skipped = args.pane and any(row["state"] == "skipped" for row in done)
        homes_ran = sum(home["state"] == "ran" for home in firstmate)
        drafts_left = any(row.get("draft_left") for row in done)
        if interrupted or switched != len(approved) or named_skipped or drafts_left or not len(approved_homes) == len(firstmate) == homes_ran:
            raise OrganizerError("Not every pane was switched.", suppress_message=True)


class CommandParser(argparse.ArgumentParser):
    """A command's parser. One with `default_step` takes that step when the first word after the command is not a step,
    so 'transfer --from a --to b <archive>' needs no step name."""

    default_step: str | None = None

    def parse_known_args(self, args=None, namespace=None):
        if self.default_step and args:
            steps = next(action.choices for action in self._actions if isinstance(action, argparse._SubParsersAction))
            if args[0] not in steps and args[0] not in ("-h", "--help"):
                args = [self.default_step, *args]
        return super().parse_known_args(args, namespace)


def parser() -> argparse.ArgumentParser:
    program = argparse.ArgumentParser(description=__doc__)
    program.add_argument("--session", help="Herdr named session. Defaults to HERDR_SESSION.")
    commands = program.add_subparsers(dest="command", required=True, parser_class=CommandParser)

    commands.add_parser("snapshot", help="Write the live viewer snapshot.").set_defaults(func=snapshot_command)

    for name, help_text in (
        ("prepare-restart-recovery", "Seal a non-destructive, private restart-recovery bundle."),
        ("backup-all", "Alias for prepare-restart-recovery."),
    ):
        prepare = commands.add_parser(name, help=help_text)
        prepare.add_argument(
            "--session", dest="recovery_sessions", action="append",
            help="Named running Herdr session. Repeat to select the exact recovery scope.",
        )
        prepare.add_argument(
            "--allow-volatile-pane", action="append", default=[],
            help="Acknowledge one non-agent process as session|workspace|tab|pane. Repeat as needed.",
        )
        prepare.add_argument(
            "--allow-mixed-cwd-workspace", action="append", default=[],
            help="Acknowledge one mixed-CWD workspace as session|workspace. Repeat as needed.",
        )
        prepare.add_argument("--capture-attempts", type=int, default=RECOVERY_MAX_CAPTURE_ATTEMPTS)
        prepare.add_argument("--preflight-only", action="store_true")
        prepare.add_argument("--summary-only", action="store_true", help="print only the redacted summary block")
        prepare.set_defaults(func=prepare_restart_recovery_command)

    reconcile = commands.add_parser(
        "reconcile-all", help="Preview or reconcile one sealed restart-recovery bundle after interactive attach."
    )
    reconcile.add_argument("--bundle", required=True)
    reconcile.add_argument("--confirm", help="Must exactly equal the bundle ID to mutate.")
    reconcile.add_argument("--resume-agents", action="store_true", help="Dispatch verified agent resume commands after layout reconciliation.")
    reconcile.add_argument("--copy-ambiguous", action="store_true", help="Deliberately rebuild an ambiguous workspace as an extra copy.")
    reconcile.add_argument("--confirm-extra", help="Required second confirmation: copy:<bundle-id>.")
    reconcile.set_defaults(func=reconcile_all_command)

    rollback = commands.add_parser(
        "rollback-reconcile", help="Preview or close only workspaces created by a reconciliation journal."
    )
    rollback.add_argument("--bundle", required=True)
    rollback.add_argument("--confirm", help="Must exactly equal the bundle ID to close journal-created workspaces.")
    rollback.set_defaults(func=rollback_reconcile_command)

    archive = commands.add_parser("archive", help="Capture and close one workspace.")
    archive.add_argument("--workspace", required=True)
    archive.add_argument("--allow-active", action="store_true", help="Allow working or blocked agent panes.")
    archive.add_argument("--allow-unresumable-agents", action="store_true", help="Allow agent panes without a verified resumable session.")
    archive.add_argument("--execute", action="store_true")
    archive.add_argument("--confirm")
    archive.set_defaults(func=with_batch_lock("archive", archive_command))

    archive_all = commands.add_parser(
        "archive-all",
        help="Archive every live workspace that passes the safety checks as one batch. Skips the rest and reports why.",
    )
    archive_all.add_argument("--execute", action="store_true")
    archive_all.add_argument("--confirm", help="Must exactly equal the session name.")
    archive_all.add_argument(
        "--snapshot",
        action="store_true",
        help="Save every workspace into the archive group without closing anything, working agents included, "
        "for a computer restart. A restore afterwards skips what Herdr already brought back.",
    )
    archive_all.set_defaults(func=archive_all_command)

    restore_batch = commands.add_parser(
        "restore-batch", help="Restore every member of a batch that is still archived, one workspace each."
    )
    restore_batch.add_argument("--batch", help="The session's archive group. Defaults to the one group of --session.")
    restore_batch.add_argument("--resume-agents", action="store_true")
    restore_batch.add_argument(
        "--snapshot-only",
        action="store_true",
        help="Restore only the members a snapshot saved, not the group's other archives. With --resume-agents it also "
        "starts the reader and organizer servers the snapshot saw running, if they are not running.",
    )
    restore_batch.add_argument("--execute", action="store_true")
    restore_batch.add_argument("--confirm", help="Must exactly equal the batch ID.")
    restore_batch.set_defaults(func=with_group_lock("restore-batch", restore_batch_command))

    delete_batch = commands.add_parser(
        "delete-batch", help="Delete one batch record. Its archives are kept unless --archives is given."
    )
    delete_batch.add_argument("--batch", required=True)
    delete_batch.add_argument(
        "--archives", action="store_true", help="Also permanently delete every archive that belongs to the batch."
    )
    delete_batch.add_argument("--execute", action="store_true")
    delete_batch.add_argument("--confirm")
    delete_batch.set_defaults(func=with_group_lock("delete-batch", delete_batch_command))

    commands.add_parser("list-batches", help="Print batch summaries.").set_defaults(func=list_batches_command)

    archive_tabs = commands.add_parser(
        "archive-tabs", help="Append selected live tabs to an existing archive, then close their source tabs."
    )
    archive_tabs.add_argument("--tab", action="append", required=True, help="Selected live tab ID. Repeat for each tab.")
    archive_tabs.add_argument("--into-archive", required=True)
    archive_tabs.add_argument("--allow-active", action="store_true", help="Allow working or blocked agent panes.")
    archive_tabs.add_argument(
        "--allow-unresumable-agents",
        action="store_true",
        help="Archive agent panes without verified resumable sessions.",
    )
    archive_tabs.add_argument("--execute", action="store_true")
    archive_tabs.add_argument("--confirm")
    archive_tabs.set_defaults(func=with_batch_lock("archive-tabs", archive_tabs_command))

    add_tabs_to_batch = commands.add_parser(
        "add-tabs-to-batch",
        help="Capture selected live tabs into a finished batch, then close them. Tabs of a workspace that already has a member merge into it.",
    )
    add_tabs_to_batch.add_argument("--batch", help="The session's archive group. Defaults to the one group of --session.")
    add_tabs_to_batch.add_argument("--tab", action="append", required=True, help="Selected live tab ID. Repeat for each tab.")
    add_tabs_to_batch.add_argument("--execute", action="store_true")
    add_tabs_to_batch.add_argument("--confirm", help="Must exactly equal the batch ID.")
    add_tabs_to_batch.set_defaults(func=with_group_lock("add-tabs-to-batch", add_tabs_to_batch_command))

    dedupe_group = commands.add_parser(
        "dedupe-group",
        help="Remove tabs the archive group holds twice (an older copy of a tab that was restored, then archived again).",
    )
    dedupe_group.add_argument("--batch", help="The session's archive group. Defaults to the one group of --session.")
    dedupe_group.add_argument("--execute", action="store_true")
    dedupe_group.add_argument("--confirm", help="Must exactly equal the batch ID.")
    dedupe_group.set_defaults(func=with_group_lock("dedupe-group", dedupe_group_command))

    finish_tab_add = commands.add_parser(
        "finish-tab-add",
        help="Finish closing the tabs of an add-tabs-to-batch run that stopped part-way, after checking them again.",
    )
    finish_tab_add.add_argument("--archive", required=True)
    finish_tab_add.add_argument("--execute", action="store_true")
    finish_tab_add.add_argument("--confirm", help="Must exactly equal the archive ID.")
    finish_tab_add.set_defaults(func=with_batch_lock("finish-tab-add", finish_tab_add_command))

    cleanup_empty = commands.add_parser(
        "cleanup-empty-tabs", help="Close shell-only tabs without agents or preserved sessions."
    )
    cleanup_empty.add_argument("--workspace", required=True)
    cleanup_empty.add_argument("--execute", action="store_true")
    cleanup_empty.add_argument("--confirm")
    cleanup_empty.set_defaults(func=with_batch_lock("cleanup-empty-tabs", cleanup_empty_tabs_command))

    restore = commands.add_parser("restore", help="Create a workspace from an archive.")
    restore.add_argument("--archive", required=True)
    restore.add_argument("--resume-agents", action="store_true")
    restore.add_argument("--allow-unresumable-agents", action="store_true", help="Restore fresh shells for agents without a verified session.")
    restore.add_argument("--force", action="store_true", help="Allow an additional restore of an already restored archive.")
    restore.add_argument("--execute", action="store_true")
    restore.add_argument("--confirm")
    restore.set_defaults(func=with_batch_lock("restore", restore_command))

    transfer = commands.add_parser(
        "transfer",
        help="Move a plain Claude session to another machine. Copy only: every command that reaches the other machine is printed.",
        description="'transfer --from <machine> --to <machine> <archive>' prints every step of a move; export, import and mark are the steps.",
    )
    transfer.default_step = "move"
    steps = transfer.add_subparsers(dest="transfer_step", required=True)
    move = steps.add_parser("move", help="Print every step of a move (the same as leaving the step name out). Changes nothing.")
    move.add_argument("archive", help="The archive to move (where --from is).")
    move.add_argument("--from", dest="source", required=True, metavar="MACHINE", help="The machine that holds the archive.")
    move.add_argument("--to", dest="target", required=True, metavar="MACHINE", help="The target machine's id.")
    move.set_defaults(func=transfer_command(transfer_move_command))
    export = steps.add_parser("export", help="Check an archive and write a bundle of its sessions (run where the archive is).")
    export.add_argument("--archive", required=True)
    export.add_argument("--from", dest="source", required=True, metavar="MACHINE", help="This machine's id, such as sigma or mbp.")
    export.add_argument("--to", dest="target", required=True, metavar="MACHINE", help="The target machine's id.")
    export.add_argument("--out", help="The bundle folder to create (default: the organizer's transfers folder).")
    export.add_argument("--ssh-alias", help="A plain alias from your ssh config, for the printed copy command.")
    export.add_argument("--remote-dir", help="A folder on the other machine, for the printed copy command.")
    export.add_argument("--execute", action="store_true")
    export.add_argument("--confirm", help="Must equal the move text the preview prints.")
    export.set_defaults(func=with_batch_lock("transfer export", transfer_command(transfer_export_command)))
    import_step = steps.add_parser("import", help="Place a copied bundle on this machine and write its archive (run on the target).")
    import_step.add_argument("--bundle", required=True, help="The copied bundle folder.")
    import_step.add_argument("--machine", required=True, metavar="MACHINE", help="This machine's id; it must be the bundle's target.")
    import_step.add_argument("--target-session", required=True, help="The Herdr session the archive is written for.")
    import_step.add_argument("--manifest-sha256", required=True, help="The manifest hash 'transfer export --execute' printed on the source.")
    import_step.add_argument("--receipt-out", help="Where to write the receipt (default: the organizer's transfers folder).")
    import_step.add_argument("--ssh-alias", help="A plain alias from your ssh config, for the printed copy command.")
    import_step.add_argument("--remote-dir", help="A folder on the other machine, for the printed copy command.")
    import_step.add_argument("--execute", action="store_true")
    import_step.add_argument("--confirm", help="Must equal the bundle id.")
    import_step.set_defaults(func=with_batch_lock("transfer import", transfer_command(transfer_import_command)))
    mark = steps.add_parser("mark", help="Mark the source archive as moved, on the target's receipt (run where the archive is).")
    mark.add_argument("--archive", required=True)
    mark.add_argument("--receipt", required=True, help="The receipt file the import wrote, copied back.")
    mark.add_argument("--execute", action="store_true")
    mark.add_argument("--confirm", help="Must equal the archive ID.")
    mark.set_defaults(func=with_batch_lock("transfer mark", transfer_command(transfer_mark_command)))

    restore_tab = commands.add_parser("restore-tab", help="Restore one archived tab into an active workspace.")
    restore_tab.add_argument("--archive", required=True)
    restore_tab.add_argument("--tab", required=True, help="Archived source tab ID, e.g. w1:t2.")
    restore_tab.add_argument("--to-workspace", required=True)
    restore_tab.add_argument("--allow-unresumable-agents", action="store_true", help="Restore fresh shells for agents without a verified session.")
    restore_tab.add_argument("--no-resume-agents", dest="resume_agents", action="store_false")
    restore_tab.add_argument("--execute", action="store_true")
    restore_tab.add_argument("--confirm")
    restore_tab.set_defaults(func=with_batch_lock("restore-tab", restore_tab_command), resume_agents=True)

    restore_tabs = commands.add_parser(
        "restore-tabs", help="Restore selected archived tabs into an active workspace."
    )
    restore_tabs.add_argument("--archive", required=True)
    restore_tabs.add_argument("--tab", action="append", required=True, help="Archived source tab ID. Repeat for each tab.")
    restore_tabs.add_argument("--to-workspace", required=True)
    restore_tabs.add_argument(
        "--allow-unresumable-agents",
        action="store_true",
        help="Restore layouts for selected tabs whose agent sessions cannot be verified.",
    )
    restore_tabs.add_argument("--no-resume-agents", dest="resume_agents", action="store_false")
    restore_tabs.add_argument("--execute", action="store_true")
    restore_tabs.add_argument("--confirm")
    restore_tabs.set_defaults(func=with_batch_lock("restore-tabs", restore_tabs_command), resume_agents=True)

    delete_archive = commands.add_parser("delete-archive", help="Permanently delete one saved archive.")
    delete_archive.add_argument("--archive", required=True)
    delete_archive.add_argument("--execute", action="store_true")
    delete_archive.add_argument("--confirm")
    delete_archive.set_defaults(func=with_batch_lock("delete-archive", delete_archive_command))

    delete_archived_tab = commands.add_parser("delete-archived-tab", help="Permanently delete one tab from a saved archive.")
    delete_archived_tab.add_argument("--archive", required=True)
    delete_archived_tab.add_argument("--tab", required=True, help="Archived source tab ID, e.g. w1:t2.")
    delete_archived_tab.add_argument("--execute", action="store_true")
    delete_archived_tab.add_argument("--confirm")
    delete_archived_tab.set_defaults(func=with_batch_lock("delete-archived-tab", delete_archived_tab_command))

    move = commands.add_parser("move-tabs", help="Recreate selected tabs in another workspace, then close originals.")
    move.add_argument("--tab", action="append", required=True, help="Selected tab ID. Repeat for each tab.")
    move.add_argument("--to-workspace", required=True, help="Destination workspace ID.")
    move.add_argument("--allow-active", action="store_true", help="Allow working or blocked agent panes.")
    move.add_argument("--allow-unresumable-agents", action="store_true", help="Allow agent panes without a verified resumable session.")
    move.add_argument(
        "--no-resume-agents",
        dest="resume_agents",
        action="store_false",
        help="Do not resume supported agents after the source tabs are closed.",
    )
    move.add_argument("--execute", action="store_true")
    move.add_argument("--confirm")
    move.set_defaults(func=with_batch_lock("move-tabs", move_tabs_command), resume_agents=True)

    resume_move = commands.add_parser("resume-move", help="Retry supported agent resumes for a completed tab move.")
    resume_move.add_argument("--move", required=True, help="Move recovery record ID.")
    resume_move.add_argument("--execute", action="store_true")
    resume_move.add_argument("--confirm")
    resume_move.set_defaults(func=with_batch_lock("resume-move", resume_move_command))

    reorder = commands.add_parser("reorder-tab", help="Reorder a tab within its current workspace.")
    reorder.add_argument("--tab", required=True)
    reorder.add_argument("--index", required=True, type=int, help="Zero-based destination index.")
    reorder.add_argument("--execute", action="store_true")
    reorder.set_defaults(func=reorder_command)

    commands.add_parser("list-archives", help="Print archive summaries.").set_defaults(func=list_archives_command)

    handoff = commands.add_parser(
        "handoff-restart",
        help="Ask chosen Claude panes to save a handoff, then restart each session with /clear, every step gated.",
    )
    handoff.add_argument(
        "--pane", action="append", required=True, metavar="PANE_ID:ID8",
        help="A Claude pane and the first 8 characters of its session id, for example w1:p2:0b407c12. Repeat per pane.",
    )
    handoff.add_argument("--execute", action="store_true")
    handoff.add_argument("--confirm", help="Must equal the confirm string the preview prints.")
    handoff.add_argument(
        "--handoff-timeout", type=float, default=600.0, metavar="SEC",
        help="How long to wait for the /handoff turn to finish (default 600).",
    )
    handoff.add_argument("--json", action="store_true", help="Print one JSON object and nothing else.")
    handoff.add_argument(
        "--skip-fleet-gauge", action="store_true",
        help="Go on although a home's context gauge failed. The run record says rule 6 was skipped by choice.",
    )
    handoff.add_argument(
        "--fleet-home", action="append", default=[], metavar="PATH[=CODE_ROOT]",
        help="A firstmate home the usual folders do not reach. Repeat as needed.",
    )
    handoff.set_defaults(func=handoff_restart_command)

    switch_restart = commands.add_parser(
        "switch-restart",
        help="Switch one Claude pane to another account: a handoff on the old one, then a fresh session on the new one (a copy if the old cannot answer). Terminal only, gated.",
    )
    switch_restart.add_argument("--pane", required=True, metavar="PANE_ID:ID8", help="The Claude pane and the first 8 characters of its session id, for example w1:p2:0b407c12.")
    switch_restart.add_argument("--to", required=True, metavar="ACCOUNT", help="The account to switch to: a name in the account map.")
    switch_restart.add_argument("--from", dest="source", metavar="ACCOUNT", help="The account the session is in, when more than one other account holds it.")
    switch_restart.add_argument("--fm-home", metavar="PATH", help="The FM_HOME the session was started with, put in the resume command.")
    switch_restart.add_argument("--execute", action="store_true")
    switch_restart.add_argument("--confirm", help="Must equal the confirm string the preview prints.")
    switch_restart.add_argument(
        "--handoff-timeout", type=float, default=600.0, metavar="SEC",
        help="How long to wait for the /handoff turn to finish (default 600).",
    )
    switch_restart.add_argument("--json", action="store_true", help="Print one JSON object and nothing else.")
    switch_restart.add_argument(
        "--skip-fleet-gauge", action="store_true",
        help="Go on although a home's context gauge failed. The run record says rule 6 was skipped by choice.",
    )
    switch_restart.add_argument(
        "--fleet-home", action="append", default=[], metavar="PATH[=CODE_ROOT]",
        help="A firstmate home the usual folders do not reach. Repeat as needed.",
    )
    switch_restart.set_defaults(func=switch_restart_command)

    switch_bulk = commands.add_parser(
        "switch-bulk",
        help="switch-restart for many panes, one after another: a preview lists each pane and why one is skipped. Terminal only, gated.",
    )
    which = switch_bulk.add_mutually_exclusive_group(required=True)
    which.add_argument("--all", action="store_true", help="Every pane of the Herdr session that runs an agent.")
    which.add_argument("--pane", action="append", default=[], metavar="PANE_ID:ID8", help="A Claude pane and the first 8 characters of its session id. Repeat per pane.")
    switch_bulk.add_argument("--to", required=True, metavar="ACCOUNT", help="The account to switch to: a name in the account map.")
    switch_bulk.add_argument("--from", dest="source", metavar="ACCOUNT", help="Switch only the panes that run under this account.")
    switch_bulk.add_argument("--fm-home", metavar="PATH", help="The FM_HOME for every resume command. Without it, each running session's own.")
    switch_bulk.add_argument("--execute", action="store_true")
    switch_bulk.add_argument("--confirm", help="Must equal the confirm string the preview prints.")
    switch_bulk.add_argument(
        "--handoff-timeout", type=float, default=600.0, metavar="SEC",
        help="How long to wait for each /handoff turn to finish (default 600).",
    )
    switch_bulk.add_argument("--json", action="store_true", help="Print one JSON object and nothing else (progress goes to stderr).")
    switch_bulk.add_argument("--skip-firstmate", action="store_true", help="Never call a firstmate home's own switch; its panes are listed as skipped.")
    switch_bulk.add_argument("--progress-file", metavar="PATH", help="With --execute: also write each pane's start and result to this new private file, one JSON line each.")
    switch_bulk.add_argument(
        "--skip-fleet-gauge", action="store_true",
        help="Go on although a home's context gauge failed. The run records say rule 6 was skipped by choice.",
    )
    switch_bulk.add_argument(
        "--fleet-home", action="append", default=[], metavar="PATH[=CODE_ROOT]",
        help="A firstmate home the usual folders do not reach. Repeat as needed.",
    )
    switch_bulk.set_defaults(func=switch_bulk_command)

    relink = commands.add_parser(
        "relink-owner-records",
        help="Point firstmate worker records at the panes their workers now run in, after an archive, restore or reboot.",
    )
    relink.add_argument("--execute", action="store_true")
    relink.add_argument("--confirm", help="Must equal the session name to rewrite records.")
    relink.add_argument("--verbose", action="store_true", help="List every record whose pane is gone and that no live tab matches.")
    relink.set_defaults(func=relink_owner_records_command)
    return program


def main() -> int:
    arguments = parser().parse_args()
    try:
        if arguments.command not in {
            "list-archives", "delete-archive", "delete-archived-tab", "prepare-restart-recovery", "backup-all",
            "reconcile-all", "rollback-reconcile", "list-batches", "delete-batch", "transfer",
        }:
            arguments.session = resolve_session(arguments.session)
        if arguments.command == "relink-owner-records" and arguments.execute and arguments.confirm != arguments.session:
            raise OrganizerError(f"Relinking requires --confirm {arguments.session!r}.")
        with owner_record_tracking(arguments):
            arguments.func(arguments)
        return 0
    except OrganizerError as error:
        if not error.suppress_message:
            print(f"Error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
