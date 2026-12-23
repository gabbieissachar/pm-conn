"""How long each harness keeps its own session logs, and how old the oldest one still on disk is (README, "Capture: more per agent turn", option 4).

The store's copy of a session outlives the harness's, so what matters is when the harness deletes its own. What is known, and from where:

  Claude Code  deletes a session transcript `cleanupPeriodDays` days after it was last used: **30 days when the setting is absent** (Claude Code docs, the
               settings and hooks pages), whatever `~/.claude*/settings.json` says when it is there. Each Claude config folder has its own settings file.
  Codex        has no setting that deletes or rotates the rollout files under `~/.codex/sessions` (Codex configuration reference); its `history.jsonl` is
               capped by `[history] max_bytes` and can be turned off by `[history] persistence = "none"`.
  Copilot, Pi  not documented: reported as unknown, never assumed.

`report` reads the settings files and lists the log folders (it opens no log). `reader_store.py retention [--write]` prints it; `--write` keeps it in the
store's `meta` table (`retention_report`) with the time it was made.
"""

from __future__ import annotations

import json
import os
import time
import tomllib
from pathlib import Path

from . import sources

CLAUDE_DEFAULT_DAYS = 30
EVIDENCE = {"claude": "Claude Code docs (settings, hooks): transcripts are deleted after cleanupPeriodDays, 30 by default",
            "codex": "Codex configuration reference: no setting deletes or rotates rollout files; [history] max_bytes caps history.jsonl",
            "copilot": "not documented", "pi": "not documented"}


def oldest(paths, now: float) -> dict:
    """Count and age of the oldest file in <paths> (an iterable of (path, mtime))."""
    count, first = 0, None
    for _, mtime in paths:
        count += 1
        first = mtime if first is None or mtime < first else first
    return {"files": count, "oldest_age_days": round((now - first) / 86400, 1) if first is not None else None}


def claude_logs(folder: Path):
    projects = folder / "projects"
    try:
        for project in os.scandir(projects):
            if project.is_dir(follow_symlinks=False):
                try:
                    for entry in os.scandir(project.path):
                        if entry.name.endswith(".jsonl") and entry.is_file(follow_symlinks=False):
                            yield entry.path, entry.stat().st_mtime
                except OSError:
                    continue
    except OSError:
        return


def tree_logs(root: Path, suffix: str = ".jsonl"):
    stack = [str(root)]
    while stack:
        folder = stack.pop()
        try:
            with os.scandir(folder) as handle:
                for entry in handle:
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(entry.path)
                    elif entry.name.endswith(suffix) and entry.is_file(follow_symlinks=False):
                        yield entry.path, entry.stat().st_mtime
        except OSError:
            continue


def report(home_dir: Path, now: float | None = None, env: dict | None = None) -> dict:
    now = time.time() if now is None else now
    home_dir = Path(home_dir)
    out: dict = {"at": now, "claude": [], "evidence": EVIDENCE}
    for folder in sources.claude_homes(home_dir, env if env is not None else {}):
        days, where = CLAUDE_DEFAULT_DAYS, "default (the setting is absent)"
        try:
            data = json.loads((folder / "settings.json").read_text(encoding="utf-8"))
            if isinstance(data, dict) and isinstance(data.get("cleanupPeriodDays"), int) and not isinstance(data["cleanupPeriodDays"], bool):
                days, where = data["cleanupPeriodDays"], "settings.json cleanupPeriodDays"
        except (OSError, json.JSONDecodeError):
            pass
        out["claude"].append({"home": str(folder), "retention_days": days, "from": where, **oldest(claude_logs(folder), now)})
    codex = home_dir / ".codex"
    history: dict = {}
    try:
        history = (tomllib.loads((codex / "config.toml").read_text(encoding="utf-8")).get("history") or {})
    except (OSError, tomllib.TOMLDecodeError):
        pass
    out["codex"] = {"home": str(codex), "retention_days": None, "from": "no setting deletes rollout files",
                    "history_max_bytes": history.get("max_bytes"), "history_persistence": history.get("persistence"),
                    **oldest(tree_logs(codex / "sessions"), now)}
    out["copilot"] = {"home": str(home_dir / ".copilot"), "retention_days": None, "from": "not documented",
                      **oldest(((p, m) for p, m in tree_logs(home_dir / ".copilot" / "session-state") if p.endswith("events.jsonl")), now)}
    out["pi"] = {"home": str(home_dir / ".pi"), "retention_days": None, "from": "not documented", **oldest(tree_logs(home_dir / ".pi" / "agent" / "sessions"), now)}
    return out
