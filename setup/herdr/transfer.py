"""Move a plain Claude session between machines, copy only.

A move has three steps (`move_steps` prints all of them, in order, for one direction), each run on the machine that holds what it needs. Nothing in this file opens a network
connection or starts ssh: the copy between the machines is a command it prints for the owner to run.

1. `plan_export` and `write_bundle` (on the machine that holds the archive): check the archive, read each session's
   log and its side folder, record each working folder's git state, and write a bundle (a folder with a manifest) in a
   scratch folder.
2. `plan_import` and `apply_import` (on the target): check the copy is whole, place each log under the folder name the
   target's own paths give it, write the archive record with the paths mapped and the Herdr session named, and write a
   receipt.
3. `check_receipt` (back on the source): the source archive is marked transferred only when the receipt proves the
   import finished for this bundle and this archive.

Only plain Claude sessions move. A firstmate worker moves with its whole home (README, "Moving a firstmate home"), a
Codex pane is refused, and no machine named `mac` (the other Mac) takes part until the reader store has a decision on
machine identity (slice S8).

The functions are pure over data, or small file operations under a folder the caller names. Git is asked through a
runner that tests replace.
"""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterable

import claude_config_dirs as claude_dirs

MANIFEST_VERSION = 1
MANIFEST_NAME = "manifest.json"
RECEIPT_VERSION = 1
MACHINE_ID = re.compile(r"^[a-z][a-z0-9-]{0,15}$")
WORK_MAC = "mac"
MACHINE_LABELS = {"sigma": "sigma-1", "mbp": "the MacBook"}
ARCHIVE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,159}$")
BUNDLE_ID = ARCHIVE_ID
SSH_ALIAS = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
REMOTE_DIR = re.compile(r"^[A-Za-z0-9._/~-]{1,200}$")
WORKER_TAB_PREFIX = "fm-"
# The one ssh option set of the multi-machine map (slices.md, "Contracts between slices"). Never -R, no shell string.
SSH_OPTIONS = (
    "BatchMode=yes",
    "StrictHostKeyChecking=yes",
    "ForwardAgent=no",
    "ForwardX11=no",
    "ExitOnForwardFailure=yes",
    "ServerAliveInterval=15",
    "ServerAliveCountMax=3",
    "ConnectTimeout=10",
)
CHUNK = 1 << 20
NOTE_LIMIT = 700
FILE_MODE = 0o600
DIR_MODE = 0o700
SESSION_WORD = "HERDR_SESSION"  # stands in the printed steps for the session the owner names
FAR_DEST = "~/workspace/conn"  # where a node's copy of the code is when the links file does not say (setup/node/links.js)
FAR_WORD = re.compile(r"^[A-Za-z0-9._/~-]+$")  # left bare in a far command, so the far shell expands a leading ~


class TransferError(RuntimeError):
    """An expected refusal, shown to the owner without a stack trace."""


def now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


# ---- Machines, texts and names -------------------------------------------------------------------------------------


def check_machines(source: object, target: object) -> None:
    for flag, name in (("--from", source), ("--to", target)):
        if not isinstance(name, str) or not MACHINE_ID.match(name):
            raise TransferError(f"{flag} must be a machine id such as 'sigma' or 'mbp' (lower case letters, digits and '-').")
        if name == WORK_MAC:
            raise TransferError(
                f"{flag} {name!r} is the other Mac. A move to or from it waits for the reader store's decision on machine "
                "identity (slice S8); MacBook and sigma-1 moves do not."
            )
    if source == target:
        raise TransferError("--from and --to name the same machine.")


def machine_label(name: str) -> str:
    return MACHINE_LABELS.get(name, name)


def confirm_text(archive_id: str, target: str) -> str:
    """What --confirm must equal to export an archive."""
    return f"move {archive_id} to {target}"


def warning_text(target: str, source: str | None = None) -> str:
    """`source` names the machine the archive is on; without it the text is read there ("this machine")."""
    label = machine_label(target)
    stays, there = (machine_label(source), "there") if source else ("this machine", "here")
    return (
        f"This copies the full conversation of every agent in this workspace to {target}. "
        f"The administrators of {label} can read the transcript, and anything pasted into it. "
        f"The copy on {stays} stays, but it can no longer be restored {there} without --force, "
        "so one session never runs on two machines."
    )


def project_folder_name(path: str) -> str:
    """The folder name Claude gives the logs of a session started in `path`: every character that is not a letter or a
    digit becomes '-'. It comes from the physical path, so the same folder has another name on another machine."""
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def clean_absolute(path: object) -> str | None:
    """An absolute path with no '..', no '.', no empty part and no control character, or None."""
    if not isinstance(path, str) or not path.startswith("/") or len(path) > 4096:
        return None
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in path):
        return None
    if path == "/":
        return "/"
    if any(part in ("", ".", "..") for part in path.split("/")[1:]):
        return None
    return path


def map_path(path: str, source_home: str, target_home: str) -> str:
    """The path on the target: the source home's prefix swapped for the target's. A path outside the home is returned as it
    is, because the same absolute path is the only guess there is."""
    prefix = source_home.rstrip("/")
    if path == prefix or path.startswith(prefix + "/"):
        return target_home.rstrip("/") + path[len(prefix):]
    return path


def clean_relative(rel: object) -> str | None:
    """A relative path that stays under the folder it is joined to, or None."""
    if not isinstance(rel, str) or not rel or rel.startswith("/") or len(rel) > 1024:
        return None
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in rel):
        return None
    if any(part in ("", ".", "..") for part in rel.split("/")):
        return None
    return rel


def inside(root: Path, candidate: Path) -> bool:
    root_real = os.path.realpath(root)
    candidate_real = os.path.realpath(candidate)
    return candidate_real == root_real or candidate_real.startswith(root_real.rstrip("/") + "/")


# ---- Files ---------------------------------------------------------------------------------------------------------


def sha256_file(path: Path) -> tuple[int, str]:
    digest = hashlib.sha256()
    size = 0
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(CHUNK)
            if not chunk:
                break
            size += len(chunk)
            digest.update(chunk)
    return size, digest.hexdigest()


def make_private_dirs(path: Path) -> None:
    """Create `path` and any missing parent with mode 0700 at creation, so a folder of transcripts is never open to others."""
    missing: list[Path] = []
    current = path
    while not current.exists():
        missing.append(current)
        current = current.parent
    for folder in reversed(missing):
        try:
            os.mkdir(folder, DIR_MODE)
        except FileExistsError:
            pass


def open_private(path: Path):
    """Open a new file for writing with mode 0600 from the first byte (never created open and narrowed later). A leftover
    temporary file of a cut run is replaced."""
    try:
        path.unlink()
    except FileNotFoundError:
        pass
    return os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, FILE_MODE), "wb")


def copy_streaming(
    source: Path, destination: Path, expect: tuple[int, str] | None = None, guard: Callable[[], None] | None = None
) -> tuple[int, str]:
    """Copy in chunks (a log can be 40 MB), hashing as it goes. The destination is written under a temporary name and
    renamed into place only when the copy is whole and, when `expect` (size, sha256) is given, is the file expected: a
    bad copy never gets its real name. `guard`, when given, is called right before the rename and may raise to stop it (the
    caller checks that the destination is still what it planned for); the temporary file is then removed."""
    make_private_dirs(destination.parent)
    temporary = destination.with_name(f".{destination.name}.transfer-part")
    digest = hashlib.sha256()
    size = 0
    try:
        with open(source, "rb") as reader, open_private(temporary) as writer:
            while True:
                chunk = reader.read(CHUNK)
                if not chunk:
                    break
                size += len(chunk)
                digest.update(chunk)
                writer.write(chunk)
        if expect is not None and (size, digest.hexdigest()) != tuple(expect):
            raise TransferError(f"{destination.name} is not the file that was checked (it changed while it was copied); run the import again.")
        if guard is not None:
            guard()
        os.replace(temporary, destination)
    except BaseException:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise
    return size, digest.hexdigest()


def write_json_file(path: Path, value: Any) -> None:
    make_private_dirs(path.parent)
    temporary = path.with_name(f".{path.name}.transfer-part")
    try:
        with open_private(temporary) as writer:
            writer.write((json.dumps(value, indent=2, sort_keys=True) + "\n").encode())
        os.replace(temporary, path)
    except BaseException:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise


def archive_fingerprint(archive: dict[str, Any]) -> str:
    """A hash of the archive's own content, without the `transfer` record this tool adds, so an edit between export and
    mark shows."""
    body = {key: value for key, value in archive.items() if key != "transfer"}
    return hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest()


def walk_side_folder(folder: Path) -> list[tuple[str, Path]]:
    """Every file under a session's side folder as (relative path, path). A link or a special file is refused: a link
    could point anywhere on the machine. The folder itself must not be a link either."""
    if os.path.islink(folder):
        raise TransferError(f"{folder} is a link. A session whose folder is a link is not moved.")
    found: list[tuple[str, Path]] = []
    for base, directories, files in os.walk(folder, followlinks=False):
        for name in sorted(directories):
            if os.path.islink(os.path.join(base, name)):
                raise TransferError(f"{os.path.join(base, name)} is a link. A session whose folder holds a link is not moved.")
        for name in sorted(files):
            path = Path(base) / name
            if os.path.islink(path) or not path.is_file():
                raise TransferError(f"{path} is not a plain file. A session whose folder holds one is not moved.")
            rel = clean_relative(str(path.relative_to(folder)))
            if rel is None:
                raise TransferError(f"{path} has a name the target cannot take.")
            found.append((rel, path))
    return sorted(found)


# ---- The archive: who is in it, and what is refused ---------------------------------------------------------------------


def iter_leaves(node: object) -> list[dict[str, Any]]:
    """The pane leaves of a Herdr layout (the organizer's `leaf_panes`, without its errors)."""
    if not isinstance(node, dict):
        return []
    if node.get("type") == "pane":
        return [node]
    if node.get("type") == "split":
        return iter_leaves(node.get("first")) + iter_leaves(node.get("second"))
    return []


def archive_agents(archive: dict[str, Any]) -> list[dict[str, Any]]:
    """Every agent record of the archive with its tab label and the folder of its pane."""
    agents: list[dict[str, Any]] = []
    for tab in archive.get("capture", {}).get("tabs", []) or []:
        cwds = {leaf.get("pane_id"): leaf.get("cwd") for leaf in iter_leaves((tab.get("layout") or {}).get("root"))}
        for restore in tab.get("agent_restores", []) or []:
            agents.append({"tab_label": str(tab.get("label") or ""), "restore": restore, "cwd": cwds.get(restore.get("source_pane_id"))})
    return agents


def archive_refusals(
    archive: dict[str, Any], trusted: Callable[[dict[str, Any]], bool], owner_labels: Iterable[str] = ()
) -> list[str]:
    """Every reason this archive must not be moved, in plain words. Empty means it may."""
    problems: list[str] = []
    status = archive.get("status")
    transfer = archive.get("transfer") if isinstance(archive.get("transfer"), dict) else {}
    if status == "transferred":
        problems.append(f"it was already moved to {transfer.get('to')} at {transfer.get('at')}")
    elif status != "archived":
        problems.append(f"it is in {status!r} state, and only an archived workspace moves")
    if archive.get("snapshot"):
        problems.append("it is a snapshot save of a workspace that is still open, not an archive")
    labels = set(owner_labels)
    agents = archive_agents(archive)
    claude = 0
    for agent in agents:
        restore, label = agent["restore"], agent["tab_label"]
        client = restore.get("client")
        if label.startswith(WORKER_TAB_PREFIX) or label in labels or restore.get("fm_home"):
            problems.append(
                f"tab {label!r} belongs to a firstmate worker, which moves only with its whole home (README, 'Moving a firstmate home')"
            )
        elif client == "claude":
            session_id = restore.get("session_id")
            if not isinstance(session_id, str) or not claude_dirs.SESSION_ID_FILE.match(session_id) or not restore.get("resume_command") or not trusted(restore):
                problems.append(f"the Claude pane {restore.get('source_pane_id')} has no verified session to resume")
            else:
                claude += 1
        elif client:
            problems.append(f"the {client} pane {restore.get('source_pane_id')} is not a plain Claude session, and only those move")
    if not claude and not problems:
        problems.append("it has no Claude session to move")
    return list(dict.fromkeys(problems))


# ---- Reading a session on the source ------------------------------------------------------------------------------------


def locate_session(session_id: str, own: Path | None, prefer: object = None) -> tuple[Path, Path]:
    """The config folder and the log of a session. Refuses a missing log and an ambiguous one."""
    folder = claude_dirs.session_config_dir(session_id, prefer, own)
    if folder is None:
        raise TransferError(f"The log of session {session_id} is not on this machine.")
    matches = sorted((folder / "projects").glob(f"*/{session_id}.jsonl"))
    if len(matches) != 1:
        raise TransferError(f"Session {session_id} has {len(matches)} logs under {folder}; a move needs exactly one.")
    if matches[0].is_symlink():
        raise TransferError(f"The log of session {session_id} is a link. A session whose log is a link is not moved.")
    return folder, matches[0]


GitRunner = Callable[[str, list[str]], "tuple[int, str]"]


def run_git(folder: str, arguments: list[str]) -> tuple[int, str]:
    """Ask git about a folder. Read-only commands only; nothing is fetched or pushed."""
    environment = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"}
    try:
        completed = subprocess.run(
            ["git", "-C", folder, *arguments], capture_output=True, text=True, timeout=60, env=environment, check=False
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return 1, str(error)
    return completed.returncode, completed.stdout.strip()


def without_credentials(url: str) -> str:
    """A git remote as a person reads it: the `user:password@` part of a URL is dropped, because the preview prints the
    remote and the manifest carries it to the other machine."""
    return re.sub(r"^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@", r"\1", url)


def inspect_folder(folder: str, git: GitRunner = run_git) -> dict[str, Any]:
    """A working folder's git state: remote, branch, commit and whether it is clean. `git` is False for a folder that is
    not a git folder."""
    info: dict[str, Any] = {"path": folder, "git": False}
    if not os.path.isdir(folder):
        info["missing"] = True
        return info
    code, commit = git(folder, ["rev-parse", "HEAD"])
    if code != 0 or not re.fullmatch(r"[0-9a-f]{40,64}", commit):
        return info
    info["git"] = True
    info["commit"] = commit
    info["branch"] = git(folder, ["rev-parse", "--abbrev-ref", "HEAD"])[1]
    code, remote = git(folder, ["remote", "get-url", "origin"])
    info["remote"] = without_credentials(remote) if code == 0 else None
    code, status = git(folder, ["status", "--porcelain"])
    info["clean"] = code == 0 and status == ""
    return info


def folder_refusals(info: dict[str, Any]) -> list[str]:
    path = info["path"]
    if info.get("missing"):
        return [f"the working folder {path} does not exist"]
    if not info["git"]:
        return [f"the working folder {path} is not a git folder, so nothing proves the target has the same files"]
    if not info.get("clean"):
        return [f"the working folder {path} has uncommitted changes"]
    return []


# ---- Export ----------------------------------------------------------------------------------------------------------


def bundle_id_for(archive_id: str, target: str) -> str:
    return f"{archive_id}.to-{target}.{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}"


def plan_export(
    archive: dict[str, Any],
    *,
    source: str,
    target: str,
    source_home: str,
    own_config: Path | None,
    trusted: Callable[[dict[str, Any]], bool],
    owner_labels: Iterable[str] = (),
    git: GitRunner = run_git,
) -> dict[str, Any]:
    """Every check of an export, with no file written. The result holds `problems` (empty when the move may go on), the
    sessions and the working folders. A caller shows the problems and stops when there is any."""
    check_machines(source, target)
    archive_id = str(archive.get("archive_id") or "")
    if not ARCHIVE_ID.match(archive_id):
        raise TransferError("The archive has no usable id.")
    if clean_absolute(source_home) is None:
        raise TransferError("This machine's home folder is not a usable absolute path.")
    problems = archive_refusals(archive, trusted, owner_labels)
    sessions: list[dict[str, Any]] = []
    folders: dict[str, dict[str, Any]] = {}
    if not problems:
        seen: set[str] = set()
        for agent in archive_agents(archive):
            restore = agent["restore"]
            if restore.get("client") != "claude" or restore["session_id"] in seen:
                continue
            seen.add(restore["session_id"])
            session_id = restore["session_id"]
            try:
                config, transcript = locate_session(session_id, own_config, restore.get("config_dir"))
            except TransferError as error:
                problems.append(str(error))
                continue
            pane_cwd = agent["cwd"]
            if clean_absolute(pane_cwd) is None:
                problems.append(f"the pane of session {session_id} has no usable folder")
                continue
            # Claude finds a session by the project folder its log sits in, which is named for the folder it started in. The
            # log's own first `cwd` is no proof of that: a moved session keeps its old machine's folder there, byte for byte.
            if transcript.parent.name != project_folder_name(pane_cwd):
                problems.append(
                    f"the pane of session {session_id} is in {pane_cwd}, not where the session started "
                    "(its log is kept for another folder), and Claude finds a session by its starting folder"
                )
                continue
            try:
                side = transcript.parent / session_id
                side_files = walk_side_folder(side) if side.is_dir() else []
            except TransferError as error:
                problems.append(str(error))
                continue
            sessions.append({
                "session_id": session_id,
                "cwd": pane_cwd,
                "config_dir": claude_dirs.config_dir_field(config),
                "transcript": transcript,
                "side_files": side_files,
            })
            if pane_cwd not in folders:
                folders[pane_cwd] = inspect_folder(pane_cwd, git)
                problems.extend(folder_refusals(folders[pane_cwd]))
    if not BUNDLE_ID.match(bundle_id_for(archive_id, target)):
        problems.append("the archive id is too long to name a bundle (the bundle id adds the target machine and a time to it)")
    return {
        "archive_id": archive_id,
        "from": source,
        "to": target,
        "source_home": source_home,
        "sessions": sessions,
        "folders": list(folders.values()),
        "problems": problems,
    }


def export_summary(plan: dict[str, Any]) -> dict[str, Any]:
    """What a preview prints: no path of a log, only what the owner needs to judge the move."""
    return {
        "archive_id": plan["archive_id"],
        "from": plan["from"],
        "to": plan["to"],
        "sessions": [
            {
                "session_id": item["session_id"],
                "folder": item["cwd"],
                "log_bytes": item["transcript"].stat().st_size,
                "side_files": len(item["side_files"]),
            }
            for item in plan["sessions"]
        ],
        "working_folders": [
            {key: info.get(key) for key in ("path", "branch", "commit", "remote", "clean")} for info in plan["folders"]
        ],
    }


def write_bundle(plan: dict[str, Any], archive: dict[str, Any], out_dir: Path, bundle_id: str) -> dict[str, Any]:
    """Write the bundle: each log and side file copied in chunks, then the manifest last, so a bundle without a manifest is
    a cut one. `out_dir` must not exist yet."""
    if plan["problems"]:
        raise TransferError("; ".join(plan["problems"]))
    if not BUNDLE_ID.match(bundle_id):
        raise TransferError("The bundle id is not usable.")
    make_private_dirs(out_dir.parent)
    os.mkdir(out_dir, DIR_MODE)  # an existing folder is an error: a bundle is never written over another
    try:
        sessions = _copy_sessions(plan, out_dir)
        manifest = _manifest(plan, archive, bundle_id, sessions)
        write_json_file(out_dir / MANIFEST_NAME, manifest)
    except BaseException:
        shutil.rmtree(out_dir, ignore_errors=True)  # a half-written bundle holds transcripts and no manifest
        raise
    return manifest


def _copy_sessions(plan: dict[str, Any], out_dir: Path) -> list[dict[str, Any]]:
    sessions: list[dict[str, Any]] = []
    for item in plan["sessions"]:
        session_id = item["session_id"]
        size, digest = copy_streaming(item["transcript"], out_dir / "sessions" / f"{session_id}.jsonl")
        side: list[dict[str, Any]] = []
        for rel, path in item["side_files"]:
            side_size, side_digest = copy_streaming(path, out_dir / "sessions" / session_id / rel)
            side.append({"rel": rel, "size": side_size, "sha256": side_digest})
        sessions.append({
            "session_id": session_id,
            "cwd": item["cwd"],
            "config_dir": item["config_dir"],
            "transcript": {"size": size, "sha256": digest},
            "side_files": side,
        })
    return sessions


def _manifest(plan: dict[str, Any], archive: dict[str, Any], bundle_id: str, sessions: list[dict[str, Any]]) -> dict[str, Any]:
    manifest = {
        "version": MANIFEST_VERSION,
        "bundle_id": bundle_id,
        "from": plan["from"],
        "to": plan["to"],
        "created_at": now(),
        "source_home": plan["source_home"],
        "archive_id": plan["archive_id"],
        "archive_sha256": archive_fingerprint(archive),
        "archive": {key: value for key, value in archive.items() if key != "transfer"},
        "sessions": sessions,
        "folders": [{key: info.get(key) for key in ("path", "branch", "commit", "remote")} for info in plan["folders"]],
    }
    return manifest


def export_record(manifest: dict[str, Any], manifest_sha256: str) -> dict[str, Any]:
    """What the source archive keeps about an export, so `mark` can tell a receipt for this bundle from any other."""
    return {
        "state": "exported",
        "bundle_id": manifest["bundle_id"],
        "to": manifest["to"],
        "archive_sha256": manifest["archive_sha256"],
        "manifest_sha256": manifest_sha256,
        "at": manifest["created_at"],
    }


# ---- The copy, as a command to print -------------------------------------------------------------------------------


def ssh_command() -> list[str]:
    command = ["ssh"]
    for option in SSH_OPTIONS:
        command += ["-o", option]
    return command


def copy_command(local: str, alias: str, remote: str, pull: bool = False, directory: bool = True) -> str:
    """The rsync-over-ssh command that copies `local` to `alias:remote` (or, with `pull`, `alias:remote` to `local`), as one
    shell line. It is printed, never run: the machine that dials is always the private one, so the owner picks the form
    that fits. The alias must be a plain name from the owner's ssh config."""
    if not SSH_ALIAS.match(alias):
        raise TransferError("The ssh alias must be a plain name from your ssh config.")
    if not REMOTE_DIR.match(remote) or ".." in remote.split("/"):
        raise TransferError("The remote folder must be a plain path.")
    transport = shlex.join(ssh_command())
    if pull:
        return shlex.join(["rsync", "-a", "--partial", "-e", transport, f"{alias}:{remote}", local])
    source = local.rstrip("/") + "/" if directory else local
    return shlex.join(["rsync", "-a", "--partial", "-e", transport, source, f"{alias}:{remote}"])


# ---- The whole move, as printed steps ------------------------------------------------------------------------------


def read_config(env: dict[str, str], home: str, variable: str, name: str) -> tuple[Path, dict[str, Any] | None]:
    """One of the fleet's files under ~/.config/fleet (the variable names another): its path, and its object or None."""
    path = Path(env.get(variable) or Path(home) / ".config" / "fleet" / name)
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return path, None
    except (OSError, ValueError) as error:
        raise TransferError(f"{path} cannot be read: {error}") from error
    return path, value if isinstance(value, dict) else {}


def this_machine(env: dict[str, str], home: str, source: str, target: str) -> str:
    """Which end of the move this machine is. It must be a private one: only a private machine dials."""
    path, value = read_config(env, home, "CONN_MACHINE_FILE", "machine.json")
    name = (value or {}).get("id")
    if not isinstance(name, str) or not MACHINE_ID.match(name):
        raise TransferError(
            f"{path} does not say which machine this is. On a private machine write it with "
            "'bash setup/node/node.sh init --id <id> --label <name> --tier private'."
        )
    if name not in (source, target):
        raise TransferError(f"This machine is {name!r}, which is neither --from nor --to. Run this on one of the two.")
    if value.get("tier") != "private":
        raise TransferError(f"This machine ({name}) is not private. A shared machine never dials another: run this on the other end.")
    return name


def far_end(env: dict[str, str], home: str, far: str) -> tuple[str, str]:
    """The ssh alias of the other machine and the folder of its copy of the code, from the links file."""
    path, value = read_config(env, home, "CONN_LINKS_FILE", "links.json")
    entries = (value or {}).get("links")
    entry = next((item for item in entries if isinstance(item, dict) and item.get("id") == far), None) if isinstance(entries, list) else None
    if entry is None:
        raise TransferError(f"{path} has no link to {far!r}. Add one.")
    alias, dest = entry.get("ssh", far), entry.get("dest", FAR_DEST)
    if not isinstance(alias, str) or not SSH_ALIAS.match(alias):
        raise TransferError("The ssh alias must be a plain name from your ssh config.")
    if not isinstance(dest, str) or not FAR_WORD.match(dest) or dest.startswith("-") or ".." in dest.split("/"):
        raise TransferError("The folder of the other machine's copy of the code must be a plain path.")
    return alias, dest.rstrip("/")


def far_line(alias: str, *words: str) -> str:
    """One ssh call that runs `words` on the other machine, in its login shell, as the organizer page's commands do."""
    command = " ".join(word if FAR_WORD.match(word) else shlex.quote(word) for word in words)
    return shlex.join([*ssh_command(), alias, 'exec "$SHELL" -lc ' + shlex.quote(command)])


def move_steps(
    *, source: str, target: str, archive_id: str, here: str, tool: str, transfers: str,
    alias: str, dest: str, stamp: str,
) -> list[tuple[str, list[str]]]:
    """Every step of one move, in order, as (what it does, the command lines). `here` is the private machine the lines are
    pasted on, `tool` and `transfers` are its organizer and transfers folder; the other machine's are under `dest`.
    MANIFEST_SHA256 and BUNDLE_ID are read from the output of an earlier step; HERDR_SESSION is the owner's to fill in.
    `stamp` keeps the bundle folder of this run apart from one an earlier try left behind
    when it stopped before the import. Once the import has run, the failed line is run again instead."""
    name = f"{archive_id}-to-{target}-{stamp}"
    far_tool = f"{dest}/setup/herdr/workspace-organizer.py"
    far_dir = f"{dest}/setup/herdr/state/workspace-organizer/transfers"
    local_bundle, far_bundle = f"{transfers}/{name}", f"{far_dir}/{name}"
    local_receipt, far_receipt = f"{local_bundle}.receipt.json", f"{far_bundle}.receipt.json"
    confirm = confirm_text(archive_id, target)

    def on(machine: str, *words: str, herdr: str | None = None) -> str:
        """An organizer command on `machine`: here as it is, on the other machine inside one ssh call."""
        lead = ["--session", herdr] if herdr else []
        if machine == here:
            return shlex.join(["python3", tool, *lead, *words])
        return far_line(alias, "python3", far_tool, *lead, *words)

    export = ["transfer", "export", "--archive", archive_id, "--from", source, "--to", target]
    bundle = local_bundle if source == here else far_bundle
    export_run = [*export, "--out", bundle, "--execute", "--confirm", confirm]
    bundle = local_bundle if target == here else far_bundle
    receipt = local_receipt if target == here else far_receipt
    imports = ["transfer", "import", "--bundle", bundle, "--machine", target, "--target-session", SESSION_WORD,
               "--manifest-sha256", "MANIFEST_SHA256"]
    import_run = [*imports, "--receipt-out", receipt, "--execute", "--confirm", "BUNDLE_ID"]
    mark = ["transfer", "mark", "--archive", archive_id, "--receipt", local_receipt if source == here else far_receipt]
    writes = f"Write the bundle on {source}. It prints MANIFEST_SHA256."
    if source == here:
        carry = [
            (writes, [on(source, *export_run)]),
            (f"Make the folder on {target}.", [far_line(alias, "mkdir", "-p", "-m", "700", far_dir)]),
            (f"Copy the bundle to {target}.", [copy_command(local_bundle, alias, far_bundle)]),
        ]
        back = (f"Copy the receipt back to {source}.", [copy_command(local_receipt, alias, far_receipt, pull=True)])
    else:
        carry = [
            (f"Check the archive on {source}. It refuses here what cannot move.", [on(source, *export)]),
            (writes, [on(source, *export_run)]),
            (f"Copy the bundle to {target}.", [shlex.join(["mkdir", "-p", "-m", "700", transfers]),
                                              copy_command(transfers, alias, far_bundle, pull=True)]),
        ]
        back = (f"Copy the receipt back to {source}.", [copy_command(local_receipt, alias, far_receipt, directory=False)])
    return [
        *carry,
        (f"Preview the import on {target}. It prints BUNDLE_ID.", [on(target, *imports)]),
        (f"Import on {target}.", [on(target, *import_run)]),
        back,
        (f"Mark the archive on {source} as moved, only now. Run the preview, then the second line.",
         [on(source, *mark), on(source, *mark, "--execute", "--confirm", archive_id)]),
        (f"Resume the agents on {target}. Then remove the bundle from both machines: it holds the full transcripts.",
         [on(target, "restore", "--archive", archive_id, "--resume-agents", "--execute", "--confirm", archive_id, herdr=SESSION_WORD)]),
    ]


# ---- Import ----------------------------------------------------------------------------------------------------------


def read_manifest(bundle_dir: Path) -> tuple[dict[str, Any], str]:
    path = bundle_dir / MANIFEST_NAME
    if not path.is_file():
        raise TransferError(f"{bundle_dir} has no {MANIFEST_NAME}: the copy is not finished or this is not a bundle.")
    try:
        raw = path.read_bytes()
        manifest = json.loads(raw)
    except (OSError, ValueError) as error:
        raise TransferError(f"The manifest could not be read: {error}") from error
    if not isinstance(manifest, dict) or manifest.get("version") != MANIFEST_VERSION:
        raise TransferError("The manifest is not a version 1 bundle manifest.")
    return manifest, hashlib.sha256(raw).hexdigest()


def check_manifest_pin(actual: str, wanted: object) -> None:
    """The manifest's hash, as the owner read it on the source, must match the bundle that arrived: a bundle that was changed
    after the export (a shared machine holds it between the copy and the import) is refused before anything is placed."""
    if not isinstance(wanted, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", wanted):
        raise TransferError("--manifest-sha256 must be the 64-character hash that 'transfer export --execute' printed on the source.")
    if wanted.lower() != actual:
        raise TransferError("The bundle's manifest is not the one that was exported (its hash differs from --manifest-sha256); nothing was placed.")


def manifest_problems(manifest: dict[str, Any]) -> list[str]:
    """The shape of the manifest, and every path in it, checked before anything is read from the bundle."""
    problems: list[str] = []
    for key in ("bundle_id", "archive_id"):
        if not isinstance(manifest.get(key), str) or not BUNDLE_ID.match(manifest[key]):
            problems.append(f"the manifest's {key} is not usable")
    try:
        check_machines(manifest.get("from"), manifest.get("to"))
    except TransferError as error:
        problems.append(str(error))
    if clean_absolute(manifest.get("source_home")) is None:
        problems.append("the manifest's source_home is not a clean absolute path")
    if not isinstance(manifest.get("archive"), dict):
        problems.append("the manifest holds no archive")
    sessions = manifest.get("sessions")
    if not isinstance(sessions, list) or not sessions:
        return problems + ["the manifest lists no session"]
    for item in sessions:
        if not isinstance(item, dict) or not isinstance(item.get("session_id"), str) or not claude_dirs.SESSION_ID_FILE.match(item["session_id"]):
            problems.append("a session id in the manifest is not a session id")
            continue
        session_id = item["session_id"]
        if clean_absolute(item.get("cwd")) is None:
            problems.append(f"the folder of session {session_id} is not a clean absolute path")
        if "config_dir" not in item or not isinstance(item.get("side_files"), list):
            problems.append(f"the entry of session {session_id} lacks its config_dir or its side_files")
            continue
        config_dir = item["config_dir"]
        if config_dir is not None and clean_absolute(config_dir) is None:
            problems.append(f"the config folder of session {session_id} is not a clean absolute path")
        transcript = item.get("transcript")
        if not isinstance(transcript, dict) or not isinstance(transcript.get("size"), int) or not isinstance(transcript.get("sha256"), str):
            problems.append(f"the log entry of session {session_id} is incomplete")
        for side in item["side_files"]:
            if not isinstance(side, dict) or clean_relative(side.get("rel")) is None or not isinstance(side.get("size"), int) or not isinstance(side.get("sha256"), str):
                problems.append(f"a side file of session {session_id} has a path that is not allowed: {side.get('rel') if isinstance(side, dict) else side!r}")
    return problems


def verify_bundle_files(bundle_dir: Path, manifest: dict[str, Any]) -> list[str]:
    """Every file the manifest lists is there, whole and unchanged. A copy that was cut (a lost connection) fails here."""
    problems: list[str] = []
    for item in manifest["sessions"]:
        session_id = item["session_id"]
        entries = [(f"sessions/{session_id}.jsonl", item["transcript"])] + [
            (f"sessions/{session_id}/{side['rel']}", side) for side in item.get("side_files", [])
        ]
        for rel, expected in entries:
            path = bundle_dir / rel
            if not inside(bundle_dir, path):
                problems.append(f"{rel} leaves the bundle folder")
            elif os.path.islink(path) or not path.is_file():
                problems.append(f"{rel} is missing from the copy")
            else:
                size, digest = sha256_file(path)
                if size != expected["size"] or digest != expected["sha256"]:
                    problems.append(f"{rel} is not the file that was exported (a cut or changed copy)")
    return problems


def agent_note(source: str, target: str, source_home: str, target_home: str, cwd: str, old_commit: str | None, head: str | None) -> str:
    """The first message of a moved session: where it is now. Empty when no path of its history changed."""
    if source_home.rstrip("/") == target_home.rstrip("/") and not (old_commit and head and old_commit != head):
        return ""
    parts = [f"This session was moved from {machine_label(source)} to {machine_label(target)}."]
    if source_home.rstrip("/") != target_home.rstrip("/"):
        parts.append(
            f"Paths in your earlier history that start with {source_home} now start with {target_home}; your working folder is now {cwd}. "
            "Check a path before you rely on it."
        )
    if old_commit and head and old_commit != head:
        parts.append(f"The folder is at commit {head[:12]} here; the session last saw {old_commit[:12]}.")
    return " ".join(parts)[:NOTE_LIMIT]


def plan_import(
    manifest: dict[str, Any],
    bundle_dir: Path,
    *,
    machine: str,
    target_home: str,
    target_session: str,
    own_config: Path | None,
    existing: dict[str, Any] | None,
    trusted: Callable[[dict[str, Any]], bool],
    git: GitRunner = run_git,
) -> dict[str, Any]:
    """Every check of an import, with nothing written. `existing` is the target's archive of the same id, if any. The result
    holds `problems`, the placements, the archive record to write, and `already` for a bundle that was imported before."""
    problems = manifest_problems(manifest)
    if problems:
        return {"problems": problems, "already": False}
    if machine != manifest["to"]:
        raise TransferError(f"This bundle is for {manifest['to']!r}, not for this machine ({machine!r}).")
    check_machines(manifest["from"], manifest["to"])
    if not isinstance(target_session, str) or not target_session.strip():
        raise TransferError("A Herdr session name is needed: the archive is written for it.")
    if clean_absolute(target_home) is None:
        raise TransferError("This machine's home folder is not a usable absolute path.")
    archive_id = manifest["archive_id"]
    # The archive in the manifest is checked again here, as the export checked it: the target never takes it as given.
    packaged = {**manifest["archive"], "status": "archived"}
    if packaged.get("archive_id") != archive_id:
        problems.append("the archive in the manifest has another id than the manifest")
    problems += [f"the archive in the bundle cannot be moved: {reason}" for reason in archive_refusals(packaged, trusted)]
    listed = {item["session_id"] for item in manifest["sessions"]}
    for agent in archive_agents(packaged):
        if agent["restore"].get("client") == "claude" and agent["restore"].get("session_id") not in listed:
            problems.append(f"the archive names session {agent['restore'].get('session_id')} that the bundle does not hold")
    if problems:
        return {"problems": problems, "already": False}
    transfer = (existing or {}).get("transfer") if isinstance((existing or {}).get("transfer"), dict) else {}
    if existing is not None:
        if transfer.get("bundle_id") == manifest["bundle_id"]:
            return {"problems": [], "already": True, "archive_id": archive_id, "bundle_id": manifest["bundle_id"]}
        return {"problems": [f"this machine already has an archive named {archive_id!r}"], "already": False}
    problems = verify_bundle_files(bundle_dir, manifest)
    if problems:
        return {"problems": problems, "already": False}
    source_home = manifest["source_home"]
    placements: list[dict[str, Any]] = []
    notes: dict[str, str] = {}
    target_configs: dict[str, str | None] = {}
    folder_state: dict[str, dict[str, Any]] = {}
    for item in manifest["sessions"]:
        session_id = item["session_id"]
        cwd = clean_absolute(map_path(item["cwd"], source_home, target_home))
        if cwd is None:
            problems.append(f"the folder of session {session_id} has no usable path on this machine")
            continue
        if item["config_dir"] is None:
            config = claude_dirs.default_config_dir()
        else:
            config = Path(map_path(item["config_dir"], source_home, target_home))
        if not config.is_absolute() or not (config / "projects").is_dir():
            problems.append(f"this machine has no Claude config folder {config} (with a projects folder) for session {session_id}")
            continue
        info = folder_state.setdefault(cwd, inspect_folder(cwd, git))
        wanted = next((folder for folder in manifest.get("folders", []) if folder.get("path") == item["cwd"]), {})
        commit = wanted.get("commit")
        if info.get("missing"):
            problems.append(f"the working folder {cwd} does not exist on this machine")
        elif not info["git"]:
            problems.append(f"the working folder {cwd} is not a git folder here")
        elif commit and git(cwd, ["cat-file", "-e", f"{commit}^{{commit}}"])[0] != 0:
            problems.append(f"the working folder {cwd} does not hold commit {str(commit)[:12]}: push or fetch it there first")
        project = config / "projects" / project_folder_name(cwd)
        if not inside(config / "projects", project):
            problems.append(f"the log of session {session_id} would leave the projects folder")
            continue
        transcript_target = project / f"{session_id}.jsonl"
        for other in claude_dirs.session_config_dirs(session_id, own_config):
            for found in (other / "projects").glob(f"*/{session_id}.jsonl"):
                if found != transcript_target or sha256_file(found)[1] != item["transcript"]["sha256"]:
                    problems.append(
                        f"session {session_id} is already on this machine ({found}); it is not overwritten "
                        "(to move a session back to a machine it came from, remove its old log and side folder there first)"
                    )
        files = [(f"sessions/{session_id}.jsonl", transcript_target, item["transcript"])]
        for side in item["side_files"]:
            files.append((f"sessions/{session_id}/{side['rel']}", project / session_id / side["rel"], side))
        for _, destination, expected in files[1:]:
            if destination.exists() and sha256_file(destination)[1] != expected["sha256"]:
                problems.append(f"{destination} already exists with other content; it is not overwritten")
        placements.append({"session_id": session_id, "files": files, "cwd": cwd})
        target_configs[session_id] = claude_dirs.config_dir_field(config)
        notes[session_id] = agent_note(
            manifest["from"], manifest["to"], source_home, target_home, cwd, commit,
            info.get("commit") if isinstance(info, dict) else None,
        )
    archive = rewrite_archive(manifest, source_home, target_home, target_session, target_configs, notes, problems)
    return {
        "problems": problems,
        "already": False,
        "archive_id": archive_id,
        "bundle_id": manifest["bundle_id"],
        "placements": placements,
        "archive": archive,
        "notes": notes,
    }


def rewrite_archive(
    manifest: dict[str, Any],
    source_home: str,
    target_home: str,
    target_session: str,
    target_configs: dict[str, str | None],
    notes: dict[str, str],
    problems: list[str],
) -> dict[str, Any]:
    """The archive as the target will hold it: every folder mapped, each Claude resume command rebuilt for the target's
    config folder (with the first message of the moved session), the Herdr session named for the target, and no trace of
    a restore that happened on the source."""
    archive = copy.deepcopy(manifest["archive"])
    archive["status"] = "archived"
    archive["herdr_session"] = target_session
    archive["restore"] = {}
    for key in ("layout_restore", "batch_id", "error", "restored_at", "snapshot"):
        archive.pop(key, None)
    archive["transfer"] = {"state": "imported", "bundle_id": manifest["bundle_id"], "from": manifest["from"], "at": now()}
    capture = archive.get("capture") if isinstance(archive.get("capture"), dict) else {}
    workspace = capture.get("workspace") if isinstance(capture.get("workspace"), dict) else {}
    if isinstance(workspace.get("cwd"), str):
        workspace["cwd"] = map_path(workspace["cwd"], source_home, target_home)
        if clean_absolute(workspace["cwd"]) is None:
            problems.append("the workspace folder has no usable path on this machine")
    for tab in capture.get("tabs", []) or []:
        for leaf in iter_leaves((tab.get("layout") or {}).get("root")):
            if isinstance(leaf.get("cwd"), str):
                leaf["cwd"] = map_path(leaf["cwd"], source_home, target_home)
        for restore in tab.get("agent_restores", []) or []:
            session_id = restore.get("session_id")
            if not restore.get("client"):
                # A pane with no agent restores as a plain shell: nothing from the manifest is ever typed into it.
                restore.update({"resume_command": None, "restore_status": "shell_only", "session_id": None})
                restore.pop("fm_home", None)
                restore.pop("config_dir", None)
                continue
            if restore.get("client") != "claude" or session_id not in target_configs:
                problems.append(f"pane {restore.get('source_pane_id')} of the archive has no session this bundle placed")
                continue
            restore.pop("fm_home", None)
            restore.pop("config_dir", None)
            if target_configs[session_id]:
                restore["config_dir"] = target_configs[session_id]
            command = claude_dirs.claude_resume_command(session_id, target_configs[session_id])
            note = notes.get(session_id, "")
            restore["resume_command"] = f"{command} {shlex.quote(note)}" if note else command
    # A pane or the workspace of another folder that the target does not have is a refusal too: a restore would fail on it.
    cwds = [workspace.get("cwd")] + [
        leaf.get("cwd") for tab in capture.get("tabs", []) or [] for leaf in iter_leaves((tab.get("layout") or {}).get("root"))
    ]
    for cwd in sorted({item for item in cwds if isinstance(item, str)}):
        if clean_absolute(cwd) is None:
            problems.append(f"the folder {cwd!r} has no usable path on this machine")
        elif not os.path.isdir(cwd):
            problems.append(f"the folder {cwd} does not exist on this machine")
    return archive


def apply_import(plan: dict[str, Any], bundle_dir: Path, archive_dir: Path, receipt_path: Path, manifest_sha256: str, machine: str) -> dict[str, Any]:
    """Place the files, then write the archive record, then the receipt. Each file is whole or absent, and a file already
    in place with the right content is left alone, so the same import can be run again after a cut. The archive record is
    written last, because its presence is what says the import finished."""
    if plan["problems"]:
        raise TransferError("; ".join(plan["problems"]))
    receipt = {
        "version": RECEIPT_VERSION,
        "bundle_id": plan["bundle_id"],
        "archive_id": plan["archive_id"],
        "manifest_sha256": manifest_sha256,
        "machine": machine,
        "imported_at": now(),
    }
    if not plan["already"]:
        for placement in plan["placements"]:
            for rel, destination, expected in placement["files"]:
                if destination.is_file() and sha256_file(destination)[1] == expected["sha256"]:
                    continue
                copy_streaming(bundle_dir / rel, destination, expect=(expected["size"], expected["sha256"]))
        write_json_file(archive_dir / f"{plan['archive_id']}.json", plan["archive"])
    write_json_file(receipt_path, receipt)
    return receipt


# ---- Mark ------------------------------------------------------------------------------------------------------------


def check_receipt(archive: dict[str, Any], receipt: object) -> None:
    """The source may be marked transferred only on a receipt for this exact export of this archive, from the machine it
    was exported to. Raises with the reason otherwise."""
    transfer = archive.get("transfer") if isinstance(archive.get("transfer"), dict) else {}
    if archive.get("status") == "transferred":
        raise TransferError("This archive is already marked as moved.")
    if archive.get("status") != "archived":
        raise TransferError(f"This archive is in {archive.get('status')!r} state, and only an archived one is marked.")
    if transfer.get("state") != "exported":
        raise TransferError("This archive has no export to mark: run 'transfer export --execute' first.")
    if not isinstance(receipt, dict) or receipt.get("version") != RECEIPT_VERSION:
        raise TransferError("The receipt is not a version 1 import receipt.")
    expected = {
        "bundle_id": transfer.get("bundle_id"),
        "archive_id": archive.get("archive_id"),
        "manifest_sha256": transfer.get("manifest_sha256"),
        "machine": transfer.get("to"),
    }
    for key, value in expected.items():
        if receipt.get(key) != value:
            raise TransferError(f"The receipt's {key} is not this export's ({receipt.get(key)!r}, expected {value!r}); nothing was marked.")
    if archive_fingerprint(archive) != transfer.get("archive_sha256"):
        raise TransferError("The archive changed after it was exported, so what the target holds is not what this one says. Export it again.")


def mark_transferred(archive: dict[str, Any], receipt: dict[str, Any]) -> dict[str, Any]:
    """The archive record with the `transferred` state, after `check_receipt` passed."""
    marked = copy.deepcopy(archive)
    marked["status"] = "transferred"
    marked["transfer"] = {**marked["transfer"], "state": "transferred", "imported_at": receipt.get("imported_at"), "at": now()}
    return marked
