#!/usr/bin/env python3
"""Claude Code's PermissionRequest hook for the transcript reader: the ask goes to the reader page, and its answer comes back here.

  permission-hook.py hook [--wait S]          what Claude Code runs (stdin: the hook's JSON; stdout: its decision, or nothing)
  permission-hook.py install   --config-dir D [--apply] [--timeout S]    add this hook to D/settings.json, or bring an older entry up to date
  permission-hook.py uninstall --config-dir D [--apply]                  take it out again
  permission-hook.py status    --config-dir D                            whether D's settings.json has it

`hook` fails open on everything. With no output and exit code 0 Claude Code shows its own dialog, so a reader that is not running, a page
nobody has open, a session the reader does not list, an input too big to show whole, a timeout or any error here all leave the dialog in
the pane exactly as it is without this hook. It never exits 2 (which would deny) and it never prints anything but the decision JSON.

The reader (permissions.js) tells this hook where it listens in a small owner-only file, ~/.config/conn-transcript-reader/permission-hook.json
(CONN_READER_HOOK_FILE names another one): { port, key, pid }, and { socket } too for a reader that serves on a unix socket (a node). The key
is for this one route and opens nothing else. The hook posts the ask to 127.0.0.1 or to that socket only (one this user owns, in an owner-only
folder), holds the call while the reader waits for the person, and prints Claude Code's own JSON for the answer:

  allow  {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}}
  deny   {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "deny", "message": "...", "interrupt": true}}}

An allow of a question or a plan also carries `updatedInput` (the ask's own input, with the answers for a question), and a plan's carries one
fixed permission update, built here: the session asks before each edit. No other permission update is ever returned: the dialog's "don't ask
again" stays in the pane.

`--wait S` is how long the hook waits for the reader, and is told to it, so an ask ends there first. Without it: 630 s.

`install` only edits the settings.json of the folder it is given, after a dated copy beside it, keeps every other key and hook, and adds
one PermissionRequest group with this command. It prints what it would change and writes nothing without --apply.
"""

from __future__ import annotations

import argparse
import datetime
import http.client
import json
import os
import re
import shutil
import socket
import stat
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROUTE = "/api/transcript-reader/permission-ask"
HOOK_HEADER = "x-transcript-reader-hook"
WAIT_HEADER = "x-transcript-reader-hook-wait"
OLD_WAIT = 630                  # seconds a `hook` command without --wait waits (the first install of it, with a 660 s timeout)
MAX_STDIN = 1024 * 1024
MAX_ANSWER = 1024 * 1024        # an approved plan comes back with the whole plan in it
MARK = "permission-hook.py"
OURS_RE = re.compile(r"^python3 -I .*permission-hook\.py hook( --wait \d+)?$")
SET_DEFAULT_MODE = {"type": "setMode", "mode": "default", "destination": "session"}


def install_timeout() -> int:
    """The "timeout" an install writes: longer than the longest the reader holds an ask (ask-hold.json), so the reader ends it first."""
    with open(os.path.join(HERE, "ask-hold.json"), encoding="utf-8") as handle:
        return int(json.load(handle)["away_hold_seconds"]) + 90


def hook_file() -> str:
    return os.environ.get("CONN_READER_HOOK_FILE") or os.path.join(os.path.expanduser("~"), ".config", "conn-transcript-reader", "permission-hook.json")


def read_server():
    try:
        with open(hook_file(), encoding="utf-8") as handle:
            record = json.load(handle)
    except (OSError, ValueError):
        return None
    if not isinstance(record, dict):
        return None
    port, key, pid, path = record.get("port"), record.get("key"), record.get("pid"), record.get("socket")
    if not (isinstance(port, int) and 0 < port < 65536 and isinstance(key, str) and key and isinstance(pid, int) and pid > 0):
        return None
    if path is not None and not (isinstance(path, str) and own_socket(path)):
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    except PermissionError:
        pass
    return port, key, path


def own_socket(path: str) -> bool:
    """A unix socket of this user's in a folder only this user can open: what a node's reader makes. Anything else is not sent to."""
    try:
        if not os.path.isabs(path):
            return False
        folder, itself = os.lstat(os.path.dirname(path)), os.lstat(path)
    except (OSError, ValueError):
        return False
    return (stat.S_ISDIR(folder.st_mode) and folder.st_uid == os.getuid() and not folder.st_mode & 0o077
            and stat.S_ISSOCK(itself.st_mode) and itself.st_uid == os.getuid())


class UnixConnection(http.client.HTTPConnection):
    def __init__(self, path: str, timeout: float):
        super().__init__("localhost", timeout=timeout)
        self.unix_path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.unix_path)


def decision_json(answer: dict):
    kind = answer.get("decision")
    if kind == "allow":
        decision = {"behavior": "allow"}
        if isinstance(answer.get("updatedInput"), dict):
            decision["updatedInput"] = answer["updatedInput"]
        if answer.get("mode") == "default":  # the one permission update there is, and it only narrows: ask before each edit
            decision["updatedPermissions"] = [dict(SET_DEFAULT_MODE)]
        return {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}
    if kind == "deny":
        message = answer.get("message") if isinstance(answer.get("message"), str) else "The person denied this from the transcript reader."
        return {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "deny", "message": message[:4000], "interrupt": bool(answer.get("interrupt", True))}}}
    return None


def hook_wait(given) -> float:
    try:
        return max(5.0, float(os.environ.get("CONN_READER_HOOK_WAIT") or given or OLD_WAIT))
    except ValueError:
        return OLD_WAIT


def post(server, payload: dict, wait: float):
    """The ask to the reader, held until it answers: the reader's answer, or None when there is none to be had."""
    port, key, path = server
    connection = None
    try:
        connection = UnixConnection(path, wait) if path else http.client.HTTPConnection("127.0.0.1", port, timeout=wait)
        body = json.dumps(payload).encode("utf-8")
        # No Origin and no Sec-Fetch headers: the route refuses a request that carries either, so a web page cannot reach it.
        headers = {"Content-Type": "application/json", "Content-Length": str(len(body)), HOOK_HEADER: key, WAIT_HEADER: str(int(wait))}
        if path:
            headers["Host"] = f"localhost:{port}"
        connection.request("POST", ROUTE, body=body, headers=headers)
        response = connection.getresponse()
        data = response.read(MAX_ANSWER)
        if response.status != 200:
            return None
        answer = json.loads(data.decode("utf-8"))
    except Exception:  # any failure leaves the dialog in the pane
        return None
    finally:
        if connection:
            connection.close()
    return answer if isinstance(answer, dict) else None


def run_hook(given_wait=None) -> int:
    try:
        raw = sys.stdin.buffer.read(MAX_STDIN + 1)
        if len(raw) > MAX_STDIN:
            return 0
        payload = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, UnicodeDecodeError):
        return 0
    if not isinstance(payload, dict) or payload.get("hook_event_name") != "PermissionRequest":
        return 0
    server = read_server()
    if not server:
        return 0
    answer = post(server, payload, hook_wait(given_wait))
    out = decision_json(answer) if answer else None
    if out is None:
        return 0
    sys.stdout.write(json.dumps(out) + "\n")
    sys.stdout.flush()
    return 0


# ------------------------------------------------------------------------------------------------------------------------ install

def command_line(timeout: int) -> str:
    return f"python3 -I {os.path.join(HERE, MARK)} hook --wait {max(5, timeout - 30)}"


def our_entries(settings: dict) -> list:
    groups = (settings.get("hooks") or {}).get("PermissionRequest") or []
    return [h for g in groups if isinstance(g, dict) for h in g.get("hooks", []) if isinstance(h, dict) and OURS_RE.match(str(h.get("command", "")))]


def is_old(settings: dict, timeout: int) -> bool:
    """One of our entries that says something else than an install would write now: an older wait, or another copy of the script."""
    return any(h.get("command") != command_line(timeout) or h.get("timeout") != timeout for h in our_entries(settings))


def load_settings(config_dir: str):
    path = os.path.join(config_dir, "settings.json")
    if not os.path.exists(path):
        return path, {}
    with open(path, encoding="utf-8") as handle:
        value = json.load(handle)
    if not isinstance(value, dict):
        raise SystemExit(f"{path} is not a JSON object; nothing was changed.")
    return path, value


def has_hook(settings: dict) -> bool:
    groups = (settings.get("hooks") or {}).get("PermissionRequest") or []
    return any(MARK in str(h.get("command", "")) for g in groups if isinstance(g, dict) for h in g.get("hooks", []) if isinstance(h, dict))


def with_hook(settings: dict, timeout: int) -> dict:
    out = json.loads(json.dumps(settings))
    if our_entries(out):  # an older entry of ours is brought up to date where it is
        for entry in our_entries(out):
            entry["command"], entry["timeout"] = command_line(timeout), timeout
        return out
    hooks = out.setdefault("hooks", {})
    if not isinstance(hooks, dict):
        raise SystemExit("settings.json has a hooks entry that is not an object; nothing was changed.")
    groups = hooks.setdefault("PermissionRequest", [])
    if not isinstance(groups, list):
        raise SystemExit("settings.json has a PermissionRequest entry that is not a list; nothing was changed.")
    groups.append({"matcher": "*", "hooks": [{"type": "command", "command": command_line(timeout), "timeout": timeout}]})
    return out


def without_hook(settings: dict) -> dict:
    out = json.loads(json.dumps(settings))
    hooks = out.get("hooks")
    groups = hooks.get("PermissionRequest") if isinstance(hooks, dict) else None
    if not isinstance(groups, list):
        return out
    kept = []
    for group in groups:
        if isinstance(group, dict) and isinstance(group.get("hooks"), list):
            rest = [h for h in group["hooks"] if not (isinstance(h, dict) and MARK in str(h.get("command", "")))]
            if rest:
                kept.append({**group, "hooks": rest})
            continue
        kept.append(group)
    if kept:
        hooks["PermissionRequest"] = kept
    else:
        del hooks["PermissionRequest"]
        if not hooks:
            del out["hooks"]
    return out


def write_settings(path: str, before_exists: bool, value: dict) -> str:
    backup = ""
    if before_exists:
        backup = f"{path}.bak-reader-permission-{datetime.datetime.now().strftime('%Y%m%d%H%M%S')}"
        shutil.copy2(path, backup)
    temp = path + ".tmp-reader-permission"
    with open(temp, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    os.replace(temp, path)
    return backup


def run_edit(args, installing: bool) -> int:
    config_dir = os.path.abspath(os.path.expanduser(args.config_dir))
    if not os.path.isdir(config_dir):
        print(f"{config_dir} is not a folder; nothing was changed.", file=sys.stderr)
        return 1
    path, settings = load_settings(config_dir)
    present = has_hook(settings)
    timeout = (args.timeout or install_timeout()) if installing else 0
    if installing and present and not is_old(settings, timeout):
        print(f"{path}: the hook is already there; nothing to change.")
        return 0
    if not installing and not present:
        print(f"{path}: the hook is not there; nothing to change.")
        return 0
    after = with_hook(settings, timeout) if installing else without_hook(settings)
    verb, doing = ("update", "updating") if installing and present else ("add", "adding") if installing else ("remove", "removing")
    print(f"{path}: would {verb} this PermissionRequest hook" if not args.apply else f"{path}: {doing} this PermissionRequest hook")
    if installing:
        print(json.dumps({"hooks": {"PermissionRequest": [g for g in after["hooks"]["PermissionRequest"] if isinstance(g, dict) and any(MARK in str(h.get("command", "")) for h in g.get("hooks", []) if isinstance(h, dict))]}}, indent=2))
    if not args.apply:
        print("Dry run: nothing was written. Add --apply to write it (a dated copy of settings.json is kept beside it).")
        return 0
    backup = write_settings(path, os.path.exists(path), after)
    print(f"Written. {'Copy of the old file: ' + backup if backup else 'There was no settings.json before.'}")
    return 0


def run_status(args) -> int:
    config_dir = os.path.abspath(os.path.expanduser(args.config_dir))
    path, settings = load_settings(config_dir)
    old = " (an older entry: run install again)" if is_old(settings, install_timeout()) else ""
    print(f"{path}: {'the hook is there' + old if has_hook(settings) else 'the hook is not there'}")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("hook").add_argument("--wait")
    for name in ("install", "uninstall", "status"):
        p = sub.add_parser(name)
        p.add_argument("--config-dir", required=True)
        if name != "status":
            p.add_argument("--apply", action="store_true")
        if name == "install":
            p.add_argument("--timeout", type=int)
    args = parser.parse_args(argv)
    if args.command == "hook":
        return run_hook(args.wait)
    if args.command == "install":
        return run_edit(args, True)
    if args.command == "uninstall":
        return run_edit(args, False)
    return run_status(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        # a hook never fails loudly; the other commands report their own errors above
        sys.exit(0 if len(sys.argv) > 1 and sys.argv[1] == "hook" else 1)
