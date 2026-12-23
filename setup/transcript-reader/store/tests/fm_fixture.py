"""A made-up Firstmate home for the outcome tests: state/<task>.status and .meta, terminal-outcomes, ask-records, a backlog and its archive, and
a stand-in `bin/fm-tasks-axi.sh` that prints a prepared `list` answer. Shapes are the ones a real home has (README, "Capture", option 1);
every name, path and number is made up."""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path


def toon(rows: list[dict], fields: list[str]) -> str:
    """tasks-axi's list output for <rows>: a header and one indented row per task, a field with a comma or a quote in double quotes."""
    def cell(value) -> str:
        text = "-" if value in ("", None) else str(value)
        if any(c in text for c in ',"\n') or text != text.strip():
            return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
        return text
    lines = [f"count: {len(rows)} of {len(rows)} total", f"tasks[{len(rows)}]{{{','.join(fields)}}}:"]
    for row in rows:
        lines.append("  " + ",".join(cell(row.get(name, "")) for name in fields))
    lines.append("help[1]:\n  - Run `tasks-axi show <id>` for full notes on a task")
    return "\n".join(lines) + "\n"


class FmHome:
    def __init__(self, root: Path, name: str = "fmhome", with_script: bool = True):
        self.path = Path(root) / name
        for sub in ("state/terminal-outcomes", "state/ask-records", "data", "bin"):
            (self.path / sub).mkdir(parents=True, exist_ok=True)
        self.list_fields = ["id", "state", "kind", "repo", "title", "closed", "created", "links", "body"]
        if with_script:
            script = self.path / "bin" / "fm-tasks-axi.sh"
            script.write_text('#!/bin/sh\n[ -f "$FM_HOME/data/.fake-list-fail" ] && { echo boom >&2; exit 3; }\ncat "$FM_HOME/data/.fake-list.toon"\n')
            script.chmod(script.stat().st_mode | stat.S_IXUSR)
        self.set_backlog([])

    def status(self, task: str, text: str) -> None:
        (self.path / "state" / f"{task}.status").write_text(text if text.endswith("\n") else text + "\n")

    def append_status(self, task: str, line: str) -> None:
        with open(self.path / "state" / f"{task}.status", "a") as handle:
            handle.write(line + "\n")

    def meta(self, task: str, **kv) -> None:
        (self.path / "state" / f"{task}.meta").write_text("".join(f"{k}={v}\n" for k, v in kv.items()))

    def drop(self, task: str, *suffixes: str) -> None:
        for suffix in suffixes:
            (self.path / "state" / f"{task}.{suffix}").unlink()

    def terminal(self, task: str, state: str, epoch: int, name: str | None = None, phase: str = "reported", pr: str = "") -> None:
        name = name or f"{abs(hash((task, state, epoch))):032x}"[:32]
        (self.path / "state" / "terminal-outcomes" / f"{name}.{phase}").write_text(
            f"schema=fm-terminal-outcome.v1\nfingerprint={name}\ntask_id={task}\nstate={state}\noutcome_key=child-outcome-{task}-{state}-{name[:8]}\n"
            f"origin=direct\nphase=upstream\npr={pr}\ncreated_epoch={epoch}\nnotice_emitted=0\n")

    def ask(self, ask_id: str, session: str, events: list[dict], title: str = "A made-up decision", pane: str = "wA1:pR") -> None:
        folder = self.path / "state" / "ask-records"
        (folder / f"{ask_id}.json").write_text(json.dumps({
            "schema": "fm-ask.v1", "id": ask_id, "created_at": "2026-12-01T08:00:00Z", "home": {"path": str(self.path), "label": "leader-test", "role": "leader"},
            "writer": {"session_id": session, "harness": "claude", "role": "leader", "captain_driven": False, "pane": pane}, "title": title, "kind": "decision",
            "cards": [], "revises": [], "expires_at": None}))
        (folder / f"{ask_id}.events").write_text("".join(json.dumps(e) + "\n" for e in events))

    def set_backlog(self, rows: list[dict]) -> None:
        (self.path / "data" / ".fake-list.toon").write_text(toon(rows, self.list_fields))

    def fail_list(self, on: bool = True) -> None:
        flag = self.path / "data" / ".fake-list-fail"
        if on:
            flag.write_text("x")
        elif flag.exists():
            flag.unlink()

    def backlog_markdown(self, text: str) -> None:
        (self.path / "data" / "backlog.md").write_text(text)

    def archive_markdown(self, text: str) -> None:
        (self.path / "data" / "done-archive.md").write_text(text)


def tree_fingerprint(root: Path) -> dict:
    """Every file under <root> with its size, its modification time and its bytes' hash, and every folder: what 'nothing was written' means."""
    import hashlib
    out = {}
    for base, folders, files in os.walk(root):
        for name in folders:
            out[str(Path(base) / name) + "/"] = None
        for name in files:
            path = Path(base) / name
            info = path.stat()
            out[str(path)] = (info.st_size, info.st_mtime_ns, hashlib.sha1(path.read_bytes()).hexdigest())
    return out
