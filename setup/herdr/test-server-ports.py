"""Tests for the ports the Herdr tool assumes for the reader's and the organizer's serve scripts: the owner's Mac uses 8768 and 8767, a node of a shared
machine (setup/node/README.md) uses 18768 and 18767, so a restore on a node starts them on the ports its forward expects.

Nothing here starts a server, talks to Herdr or opens a port: the machine is named by a machine file in a temp folder.
Run: python3 test-server-ports.py   (from this folder)
"""

from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

MODULE_PATH = Path(__file__).with_name("workspace-organizer.py")
SPEC = importlib.util.spec_from_file_location("workspace_organizer_ports", MODULE_PATH)
ORGANIZER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ORGANIZER)

NO_PORTS = {"CONN_READER_PORT": "", "CONN_ORGANIZER_PORT": ""}


class ServerPortTests(unittest.TestCase):
    def machine(self, tier) -> str:
        folder = tempfile.mkdtemp(prefix="ports-")
        file = Path(folder) / "machine.json"
        file.write_text(json.dumps({"id": "lab", "label": "lab machine", "tier": tier, "home_aliases": []}))
        return str(file)

    def test_a_shared_machine_uses_the_nodes_ports_and_a_private_one_the_macs(self):
        for tier, expected in (("shared", (18768, 18767)), ("private", (8768, 8767))):
            with self.subTest(tier=tier), patch.dict(os.environ, {**NO_PORTS, "CONN_MACHINE_FILE": self.machine(tier)}):
                self.assertEqual(ORGANIZER.machine_is_shared(), tier == "shared")
                self.assertEqual((ORGANIZER.server_port("reader"), ORGANIZER.server_port("organizer")), expected)

    def test_an_unreadable_machine_file_or_an_unknown_tier_counts_as_shared(self):
        broken = Path(tempfile.mkdtemp(prefix="ports-")) / "machine.json"
        broken.write_text("{nope")
        for file in (str(broken), self.machine("somewhere-between")):
            with self.subTest(file=Path(file).name), patch.dict(os.environ, {**NO_PORTS, "CONN_MACHINE_FILE": file}):
                self.assertTrue(ORGANIZER.machine_is_shared())

    def test_a_port_variable_wins_on_either_machine_and_a_bad_one_is_no_port(self):
        for tier in ("shared", "private"):
            with self.subTest(tier=tier), patch.dict(os.environ, {"CONN_READER_PORT": "19000", "CONN_ORGANIZER_PORT": "70000", "CONN_MACHINE_FILE": self.machine(tier)}):
                self.assertEqual(ORGANIZER.server_port("reader"), 19000)
                self.assertIsNone(ORGANIZER.server_port("organizer"))

    def test_the_machine_decides_whatever_repo_the_servers_start_from(self):
        empty_repo = Path(tempfile.mkdtemp(prefix="ports-repo-"))
        for tier, expected in (("shared", (18768, 18767)), ("private", (8768, 8767))):
            with self.subTest(tier=tier), patch.dict(os.environ, {**NO_PORTS, "CONN_MACHINE_FILE": self.machine(tier)}), patch.object(ORGANIZER, "REPO_ROOT", empty_repo):
                self.assertEqual(ORGANIZER.machine_is_shared(), tier == "shared")
                self.assertEqual((ORGANIZER.server_port("reader"), ORGANIZER.server_port("organizer")), expected)


if __name__ == "__main__":
    unittest.main()
