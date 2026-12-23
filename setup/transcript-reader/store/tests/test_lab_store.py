"""The API tests' lab (storeapi/lab_store.py) reads only the logs it made, whatever Claude folders the machine's environment names."""

from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

import synth

LAB = Path(__file__).resolve().parents[2] / "storeapi" / "lab_store.py"


class LabStoreReadsOnlyItsOwnLogs(unittest.TestCase):
    def test_config_folders_named_by_the_environment_are_not_ingested(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            env = {"PATH": os.environ["PATH"], "HOME": str(tmp / "user")}
            # one made-up session outside the lab, in a folder each variable names
            # and one in a Claude folder of the run's own home, which is not the lab's
            synth.write_jsonl(synth.claude_path(tmp / "user", "0ff51de0-0000-4000-8000-000000000003"), [synth.c_owner(), synth.c_user("Home.", time.time() - 60)])
            for number, name in enumerate(("CLAUDE_CONFIG_DIR", "CONN_READER_CLAUDE_HOMES"), 1):
                outside = tmp / name.lower()
                session = f"0ff51de0-0000-4000-8000-00000000000{number}"
                synth.write_jsonl(synth.claude_path(outside / "home", session), [synth.c_owner(), synth.c_user("Outside.", time.time() - 60), synth.c_say("Reply.", time.time() - 50)])
                env[name] = str(outside / "home" / ".claude")
            run = subprocess.run([sys.executable, str(LAB), "make", str(tmp / "lab")], env=env, capture_output=True, text=True, timeout=60)
            self.assertEqual(run.returncode, 0, run.stderr)
            made = json.loads(run.stdout.strip().splitlines()[-1])
            conn = sqlite3.connect(tmp / "lab" / "store" / "reader-store.sqlite")
            try:
                found = {row[0] for row in conn.execute("SELECT session_id FROM sessions")}
            finally:
                conn.close()
            self.assertEqual(found, set(made["ids"].values()))


if __name__ == "__main__":
    unittest.main()
