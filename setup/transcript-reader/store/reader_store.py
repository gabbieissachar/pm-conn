#!/usr/bin/env python3
"""The transcript reader's shadow store: ingest, identity, backup and the validation tooling. `reader_store.py --help` lists the commands.

Design and operations: store/README.md. Run from anywhere; the store lives in ~/.config/conn-transcript-reader/store (CONN_READER_STORE_DIR
names another folder). Nothing reads this store yet: the live reader, port 8768 and every pane are untouched.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

try:
    from rstore.cli import main  # noqa: E402
except Exception as error:  # noqa: BLE001 - a landing that does not import: `run --wait` (the LaunchAgent) backs off before it exits, so launchd does not retry every 10 s
    from rstore import backoff  # noqa: E402 (standard library only)
    backoff.failed_import(sys.argv[1:], error)
    raise

if __name__ == "__main__":
    sys.exit(main())
