"""Optional parts of the store (Conn's README, "Optional parts").

A part is one file here, `<name>.py` (the part's name in lower case), and none is used unless CONN_PARTS in the environment names it (as for Conn's own build) or `parts` in settings.json
does, which is how the daemon that launchd starts is told: `reader_store.py settings --set 'parts=["Name"]'`. Without one the store has its one policy, "everything", and its own rules.

What a part may define (all optional):

  SCOPE_POLICIES                                         names `scope_policy` may take besides "everything"
  stamp(settings) -> list                                the part's settings that decide what is skipped: a change is looked at again (`Ingester.policy_stamp`)
  skip_reason(settings, label, personal_cwd, org_uuid)   why a session is skipped under one of its policies, or None
  drive_problem(settings, folder) -> str | None          its rule for the Drive folder, in place of the store's own (`backup.drive_problem`)

A part's settings are keys of settings.json the store does not know, so they are in `settings.extra`.
"""

from __future__ import annotations

import importlib
import os
import re
from pathlib import Path
from types import ModuleType

HERE = Path(__file__).resolve().parent


def exists(name: str) -> bool:
    return bool(re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name)) and (HERE / f"{name.lower()}.py").is_file()


def active(settings, environment: bool = True) -> list[ModuleType]:
    """The parts in use, in the order of their names; without `environment` those the settings name themselves. CONN_PARTS may name a part that has nothing here; a name in settings.json that is not here is refused by `Settings.validate`."""
    asked = set(settings.parts) | {name.strip() for name in (os.environ.get("CONN_PARTS", "") if environment else "").split(",")}
    return [importlib.import_module(f".{name.lower()}", __name__) for name in sorted(asked) if exists(name)]


def deciding(settings, environment: bool = True) -> ModuleType | None:
    """The part whose scope policy is the one in force; None under "everything"."""
    return next((part for part in active(settings, environment) if settings.scope_policy in getattr(part, "SCOPE_POLICIES", ())), None)
