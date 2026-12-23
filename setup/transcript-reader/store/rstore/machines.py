"""Which machine a log came from (README, "Other machines' logs").

Logs pulled from another machine sit under the store's own folder, `peer-logs/<machine>/<config folder>/projects/...` (`setup/node/pull-logs.sh` puts them there), and are read with
the Claude layout (`sources.discover_peers`). Their sources and sessions carry the machine's id; this machine's carry ''. A session's label is that of the log it is read from.

Another machine's log is untrusted text. It never takes a session this machine or a third one holds unless it is provably the same log (`copies.py`), it causes no read of a local
file, and no derivation that acts on this machine looks at its sessions: they filter on `machine = ''`, and the version 1 views list this machine only.
"""

from __future__ import annotations

import re
import sqlite3
from pathlib import Path

from . import schema

LEVEL = 14
PEER_DIR = "peer-logs"
MACHINE_RE = re.compile(r"^[a-z][a-z0-9-]{0,15}$")   # the node's rule for a machine id
LOCAL = "local"                                     # what the version 2 views say for ''
MAX_BYTES = 512 * 1024 * 1024                       # one pulled log; `pull-logs.sh` copies none larger (--max-size)


def peer_dir(conn: sqlite3.Connection) -> Path | None:
    """The folder of pulled logs that belongs to the store <conn> has open: beside its database file, so every ingest of one store sees the same logs."""
    for row in conn.execute("PRAGMA database_list"):
        if row[1] == "main" and row[2]:
            return Path(row[2]).parent / PEER_DIR
    return None


def column(conn: sqlite3.Connection, alias: str) -> str:
    """`<alias>.machine` as SQL, or '' on a store below the level that added it (a command that does not wait for a data upgrade can open one)."""
    return f"{alias}.machine" if schema.additive_level(conn) >= LEVEL else "''"


def label(value: str | None) -> str:
    return value or LOCAL
