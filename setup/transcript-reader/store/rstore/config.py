"""Where the store lives and the settings it runs under.

The store is an archive (W1): once Claude deletes a log the store holds the only copy of that session, so the file lives outside the
repository, where a recycled worktree or a rebuilt `out/` folder cannot take it. Default: ~/.config/conn-transcript-reader/store/.
CONN_READER_STORE_DIR names another folder (a test, a lab, a measurement); nothing here ever points at the live reader's out/ folder.

Settings are one small JSON file, `settings.json`, in that folder. Every key has a default, so the file may be absent. No secret is a
setting: the backup's key is read from the macOS keychain at the moment it is used (backup.py).
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from pathlib import Path

from . import parts

DEFAULT_DIR = Path.home() / ".config" / "conn-transcript-reader" / "store"
DB_NAME = "reader-store.sqlite"
SETTINGS_NAME = "settings.json"
LOCK_NAME = "ingest.lock"   # the ingest process holds it for its whole life (db.single_writer); it sits beside the database

# The scope policy (W2 = everything). An optional part may add policies of its own that skip sessions (parts/__init__.py); a policy no part in use knows is refused, never read as "everything".
SCOPE_POLICIES = ("everything",)


@dataclass
class Settings:
    """What a run is told. Loaded from settings.json; unknown keys are kept so a newer file survives an older run."""

    scope_policy: str = "everything"
    parts: list[str] = field(default_factory=list)  # the optional parts in use, besides those CONN_PARTS names (parts/__init__.py)
    personal_cwd_prefixes: list[str] = field(default_factory=lambda: ["~/workspace/main/personal-work", "~/workspace/main/ex-lab"])
    # Backup (W6, W7): where the encrypted snapshot goes. drive_folder is unset until Google Drive for desktop is signed in.
    drive_folder: str | None = None
    backup_tool: str = "auto"  # auto: age when it is installed, else gpg; or "age" / "gpg"
    keychain_service: str = "conn-reader-store-backup"
    keychain_account: str = field(default_factory=lambda: os.environ.get("USER", "reader-store"))
    age_recipient: str | None = None  # an age public key (the private key stays in the keychain, for restoring)
    keep_snapshots: int = 14  # staged snapshots beyond this many are reported as old (never deleted by this code)
    # Timing of the long-running ingest.
    hot_scan_seconds: float = 0.25  # how often the logs that are being written are looked at (a stat each: ingest.py, "Two kinds of pass")
    sweep_seconds: float = 30.0  # how often every log is listed and compared (about 40 to 70 ms of CPU): the safety net that finds a log nothing else pointed at (a deleted one, an old one written again outside any pane)
    hot_window_seconds: float = 600.0  # a log written within this long is hot (so is the log of a session a live pane is bound to)
    heartbeat_seconds: float = 3.0  # how often the heartbeat row is written when nothing was ingested (a pass that ingested something writes it at once)
    claude_homes_cache_seconds: float = 30.0  # how long the loop keeps the list of Claude config folders it watches for pid records (finding them lists the home folder); a new one is noticed within this long (0: look every time)
    alive_cache_seconds: float = 2.0  # how long the loop trusts its last `kill -0` answer about a pid (0: ask every time); a process that ended is noticed within this long
    reconcile_seconds: float = 60.0  # how often the whole Herdr inventory is read again (events are hints; this is the truth): a light read, that leaves a pane alone that is as the store has it
    deep_reconcile_seconds: float = 300.0  # how often that read asks about every pane's foreground process, changed or not (a pane that changes in no way `pane list` shows is found by this)
    identity_poll_seconds: float = 0.5  # how often the pid records are read (a /clear relinks within this, and a session that starts a turn is heated)
    # Capture option 1 (outcomes.py): the Firstmate homes read for outcome labels (read only), and how often.
    firstmate_homes: list[str] = field(default_factory=lambda: ["~/.treehouse/firstmate-0b1c2d/*/firstmate", "~/fm-homes/*"])
    firstmate_code_root: str | None = None  # a folder whose bin/fm-tasks-axi.sh reads a home's backlog (default: the first home that has one)
    outcome_poll_seconds: float = 60.0
    outcome_link_chunk: int = 200  # sessions linked to tasks per poll: a first run over thousands of sessions is spread over many polls
    tasks_axi_timeout_seconds: float = 15.0
    # Capture option 2 (instructions.py): instruction versions.
    instruction_blob_cap: int = 200_000  # characters kept of one instruction text (longer is cut; the hash is of the whole)
    instruction_fresh_seconds: float = 900.0  # a session first seen within this long of its first record gets disk fingerprints, a later one does not
    # Capture option 3 (telemetry.py): the local OpenTelemetry receiver, off until a port is named, and how long its rows are kept.
    otel_port: int = 0  # 0: no receiver. The harness settings that send to it are the owner's to turn on (capture_install.py)
    otel_host: str = "127.0.0.1"
    otel_max_body_bytes: int = 8_000_000
    telemetry_retention_days: int = 365  # 0 keeps for ever
    # Capture option 4 (toolio.py): the whole tool arguments and results, masked and capped.
    toolio_item_cap: int = 8_000  # characters kept of one call's arguments, and of one result (head and tail; the true length is recorded)
    toolio_retention_days: int = 180  # 0 keeps for ever
    capture_toolio_backfill: bool = False  # the daemon reads logs from before this existed for their tool I/O (a full parse of each: use `toolio backfill` by hand, or turn this on)
    # Capture option 5 (hooks.py): how long the hook's rows are kept.
    hook_retention_days: int = 180  # 0 keeps for ever
    capture_backfill_ms_per_tick: float = 150.0  # the daemon reads logs the ingest passed before a capture source existed, this long per tick; 0 = never
    # S2b (asks.py, asks_parity.py, marks.py): open asks derived from the stored turns, the feed Conn reads, and the parity job against the reader's glance feed.
    asks_enabled: bool = False  # the daemon derives open asks, sweeps, applies marks and writes the feed only when this is on (nothing of it runs on landing: `settings --set asks_enabled=true`, followed without a restart)
    asks_min_interval_s: float = 1.0  # a conversation is derived at most this often (a busy one, whose log changes every scan, is not derived on every one; a change after a quiet spell is derived at once)
    typed_asks: bool | None = None  # the typed overlay on (true), off (false), or as the daemon's own environment says (null: CONN_READER_TYPED_ASKS), apart from the reader's
    typed_prose_off: list[str] = field(default_factory=list)  # the homes whose prose-only asks stop counting under the overlay (the reader's CONN_READER_TYPED_PROSE_OFF)
    typed_main_home: str | None = None  # the reader's main Firstmate home (its --main-home; null: ~/fm-homes/main), where the fleet of homes and the secondmate registry are read from
    asks_window_days: float = 30.0  # conversations with a turn this recent are kept up to date (the builder's lists reach further: the parity job derives those it is asked about)
    asks_sweep_ms_per_tick: float = 100.0  # after a start or an upgrade, conversations are brought up to date this long per tick; 0 = never (the ingest still derives what changes)
    asks_feed: bool = True  # write open-asks.json beside the database (nothing reads it until Conn's store flag is on)
    asks_serve: bool = False  # the Node API (the phone's pages and the lite pages) answers its asks route and stream from the derived rows, with asks_enabled on: off until the parity numbers are in (Conn's feed does not wait for it)
    glance_file: str | None = None  # the reader's out/glance.json: set it to run the asks parity job (the store never reads the reader's folder on its own)
    ask_parity_seconds: float = 300.0  # how often the asks parity job runs while glance_file is set
    extra: dict = field(default_factory=dict)

    def validate(self, environment: bool = True) -> None:
        """ValueError for a value that is not allowed. Without `environment` a policy needs its part in `parts`, not in CONN_PARTS, which the next process may not have."""
        if not isinstance(self.otel_port, int) or not (0 <= self.otel_port <= 65535):
            raise ValueError("otel_port must be 0 (off) or a port number")
        if self.otel_host not in ("127.0.0.1", "localhost", "::1"):
            raise ValueError("otel_host must be a loopback address: the receiver takes unauthenticated posts")
        if not isinstance(self.parts, list) or not all(isinstance(name, str) and parts.exists(name) for name in self.parts):
            raise ValueError(f"parts must be a list of optional parts of this store, not {self.parts!r}")
        if self.scope_policy not in SCOPE_POLICIES and parts.deciding(self, environment) is None:
            raise ValueError(f"scope_policy must be one of {SCOPE_POLICIES}, or a policy of an optional part that is in use, not {self.scope_policy!r}")
        if self.backup_tool not in ("auto", "age", "gpg"):
            raise ValueError("backup_tool must be auto, age or gpg")
        for name in ("alive_cache_seconds", "claude_homes_cache_seconds"):
            if not isinstance(getattr(self, name), (int, float)) or isinstance(getattr(self, name), bool) or getattr(self, name) < 0:
                raise ValueError(f"{name} must be 0 or a number of seconds above 0")
        for name in ("hot_scan_seconds", "sweep_seconds", "hot_window_seconds", "heartbeat_seconds", "identity_poll_seconds", "deep_reconcile_seconds"):
            if not isinstance(getattr(self, name), (int, float)) or isinstance(getattr(self, name), bool) or getattr(self, name) <= 0:
                raise ValueError(f"{name} must be a number of seconds above 0")
        if not isinstance(self.asks_window_days, (int, float)) or isinstance(self.asks_window_days, bool) or not (0 < self.asks_window_days <= 3650):
            raise ValueError("asks_window_days must be a number of days between 0 and 3650")
        if not isinstance(self.asks_enabled, bool) or not isinstance(self.asks_feed, bool) or not isinstance(self.asks_serve, bool):
            raise ValueError("asks_enabled, asks_feed and asks_serve must be true or false")
        if not isinstance(self.asks_min_interval_s, (int, float)) or isinstance(self.asks_min_interval_s, bool) or not (0 <= self.asks_min_interval_s <= 600):
            raise ValueError("asks_min_interval_s must be a number of seconds between 0 and 600")
        if self.typed_asks is not None and not isinstance(self.typed_asks, bool):
            raise ValueError("typed_asks must be true, false or null")
        if not isinstance(self.typed_prose_off, list) or not all(isinstance(item, str) for item in self.typed_prose_off):
            raise ValueError("typed_prose_off must be a list of home names")
        if self.typed_main_home is not None and not isinstance(self.typed_main_home, str):
            raise ValueError("typed_main_home must be a path or null")
        if self.glance_file is not None and not isinstance(self.glance_file, str):
            raise ValueError("glance_file must be a path or null")
        if not isinstance(self.ask_parity_seconds, (int, float)) or isinstance(self.ask_parity_seconds, bool) or self.ask_parity_seconds < 10:
            raise ValueError("ask_parity_seconds must be at least 10")


@dataclass
class Paths:
    """Every file the store keeps, under one folder."""

    root: Path

    @property
    def db(self) -> Path:
        return self.root / DB_NAME

    @property
    def settings(self) -> Path:
        return self.root / SETTINGS_NAME

    @property
    def staging(self) -> Path:
        return self.root / "backup-staging"

    @property
    def logs(self) -> Path:
        return self.root / "logs"

    @property
    def lock(self) -> Path:
        return self.root / LOCK_NAME

    @property
    def reports(self) -> Path:
        return self.root / "reports"

    @property
    def otel_spool(self) -> Path:
        return self.root / "otel-spool"

    @property
    def hook_spool(self) -> Path:
        return self.root / "hook-spool"

    @property
    def open_asks(self) -> Path:
        """The feed the daemon writes for a client that reads a file (Conn): the open asks of the live panes and the newest marks (asks.py)."""
        return self.root / "open-asks.json"

    @property
    def marks_spool(self) -> Path:
        """Where a client drops a mark for the daemon to apply (marks.py)."""
        return self.root / "marks-spool"


def store_dir(env: dict | None = None) -> Path:
    env = os.environ if env is None else env
    named = env.get("CONN_READER_STORE_DIR")
    return Path(named).expanduser() if named else DEFAULT_DIR


def paths(root: Path | None = None) -> Paths:
    return Paths(Path(root) if root else store_dir())


def private_folder(folder: Path) -> None:
    """<folder> and any missing parent, readable by the owner alone (the store holds every session's text)."""
    folder = Path(folder)
    if not folder.is_dir():
        private_folder(folder.parent)
        folder.mkdir(mode=0o700, exist_ok=True)
    os.chmod(folder, 0o700)


def read_settings_file(where: Paths) -> dict | None:
    """The JSON object in the settings file; None when the file is missing, cannot be read or decoded, is not JSON (a hand edit cut short) or is not an object."""
    try:
        raw = json.loads(where.settings.read_text(encoding="utf-8"))
    except (OSError, ValueError):   # JSONDecodeError and UnicodeDecodeError are ValueErrors
        return None
    return raw if isinstance(raw, dict) else None


# Settings that no longer exist, and what replaced them. A file written before still names them (`settings --set` writes every setting, so a file can carry a
# value nobody chose): they are read and dropped, never kept as an unknown key, so the file stops naming them the next time it is saved.
RETIRED = {"scan_seconds": "hot_scan_seconds and sweep_seconds: the one scan cadence is now two (a stat of the logs being written, a sweep of all of them)"}


def settings_from(raw: dict, *, validated: bool = True) -> Settings:
    """The settings a JSON object names (the defaults for what it leaves out). ValueError for a value that is not allowed, unless they are read to be repaired (`validated=False`)."""
    settings = Settings()
    known = {name for name in Settings.__dataclass_fields__ if name != "extra"}
    for key, value in raw.items():
        if key in RETIRED:
            continue
        if key in known:
            setattr(settings, key, value)
        else:
            settings.extra[key] = value
    if validated:
        settings.validate()
    return settings


def load_settings(where: Paths, *, validated: bool = True) -> Settings:
    """The settings in the file; the defaults when it is missing or unreadable. (A reader that must tell "the file says the default" from "the file is not
    there or is broken" uses `read_settings_file`: this function cannot.)"""
    return settings_from(read_settings_file(where) or {}, validated=validated)


def save_settings(where: Paths, settings: Settings) -> None:
    settings.validate(environment=False)
    private_folder(where.root)
    data = {name: getattr(settings, name) for name in Settings.__dataclass_fields__ if name != "extra"}
    data.update(settings.extra)
    partial = where.settings.with_name(f".{SETTINGS_NAME}.{os.getpid()}.partial")
    fd = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.replace(partial, where.settings)
