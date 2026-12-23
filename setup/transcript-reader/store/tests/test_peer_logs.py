"""Another machine's logs, pulled beside the store (`machines.py`): labelled, searchable, and trusted with nothing.

Every log here is made-up text under a made-up home folder and a temporary store. Nothing reads a real log or another machine.
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parent.parent / "miner"))

import synth  # noqa: E402
from base import StoreCase, dump  # noqa: E402
try:
    from minerlib import storeview  # noqa: E402
except ImportError:  # the miner is not in this copy
    storeview = None
from rstore import asks, cli, copies, db, fingerprint, forget, identity, ingest, machines, outcomes, parity, schema, search  # noqa: E402
from test_instructions import attachment, request, shape  # noqa: E402

T0 = synth.T0
SID = synth.sid(1)
OTHER = synth.sid(2)
AGENT = "agent-5e5510ffffffffff1"
PROJECT = "-work-alpha"


def talk(word: str, turns: int = 2, at: float = T0, cwd: str = "/work/alpha", title: str | None = None) -> list[dict]:
    records = [{"type": "ai-title", "aiTitle": title or f"{word} work", "sessionId": "x"}]
    for n in range(turns):
        records.append(synth.c_user(f"{word} question {n}?", at + n * 20, cwd=cwd))
        records.append(synth.c_tool("Bash", {"command": f"echo {word} {n}"}, at + n * 20 + 1, f"{word}-call-{n}", cwd=cwd))
        records.append(synth.c_result(f"{word}-call-{n}", f"{word} {n}\n", at + n * 20 + 2, cwd=cwd))
        records.append(synth.c_say(f"{word} answer {n}.", at + n * 20 + 3, cwd=cwd))
    return records


ALPHA = {"files": ["alpha rules\n"], "prompts": ["alpha system prompt"]}   # what a session given `given("alpha")` shows


def given(word: str, at: float = T0, shape_hash: str = "shape-1") -> list[dict]:
    """What a log says its model was given: an instruction file, the fixed part of a request and the request's settings."""
    return [attachment(at + 1, type="instructions", files=[{"path": "/work/alpha/CLAUDE.md", "type": "Project", "content": f"{word} rules\n"}]),
            shape(at + 2, shape_hash, [f"{word} system prompt"], []),
            request(at + 2, shape_hash)]


class PeerCase(StoreCase):
    def setUp(self) -> None:
        super().setUp()
        self.peers = self.root / machines.PEER_DIR

    def local(self, records, sid: str = SID, at: float = T0, folder: str = ".claude") -> Path:
        return self.write(synth.claude_path(self.home, sid, PROJECT, folder), records, at)

    def far(self, records, sid: str = SID, at: float = T0, machine: str = "sigma", folder: str = ".claude") -> Path:
        return self.write(synth.claude_path(self.peers / machine, sid, PROJECT, folder), records, at)

    def write(self, path: Path, records, at: float) -> Path:
        synth.write_jsonl(path, records)
        os.utime(path, (at, at))
        return path

    def sub_of(self, log: Path, name: str = AGENT) -> Path:
        return log.parent / log.stem / "subagents" / f"{name}.jsonl"

    def scan(self):
        result = self.ing.scan()
        self.assertEqual(result.errors, [])
        return result

    def session(self, sid: str = SID) -> dict | None:
        found = self.rows("SELECT * FROM sessions WHERE session_id = ?", sid)
        return found[0] if found else None

    def inputs(self, sid: str = SID, view: str = "v2_turns") -> list[str]:
        return [row["input"] for row in self.rows(f"SELECT input FROM {view} WHERE session_id = ? ORDER BY idx", sid)]

    def hits(self, word: str) -> list[tuple[str, str]]:
        return [(hit["session_id"], hit["machine"]) for hit in search.search(self.conn, word, 10)]

    def given_to(self, sid: str = SID) -> dict:
        """What the version 1 views say <sid> was given: its instruction files and the system prompts of its request settings."""
        items = self.rows("SELECT b.text FROM v1_instruction_items i JOIN v1_instruction_text b ON b.hash = i.hash WHERE i.session_id = ? AND i.basis = 'as_given'", sid)
        prompts = self.rows("SELECT b.text FROM v1_request_configs c, json_each(c.system_hashes) j JOIN v1_instruction_text b ON b.hash = j.value WHERE c.session_id = ?", sid)
        return {"files": [row["text"] for row in items], "prompts": [row["text"] for row in prompts]}

    def refused(self, reason: str) -> int:
        return self.one("SELECT COALESCE(SUM(count), 0) FROM counters WHERE name = 'skipped_source' AND key = ?", f"claude:{reason}")


def owner(org: str) -> list[dict]:
    """The record that says whose session a log is."""
    return [{"type": "session-owner", "organizationUuid": org, "accountUuid": f"account-of-{org}", "sessionId": "x"}]


class TheFolderAndOwnerOfABroughtBackSession(PeerCase):
    """What says where a session was run and for whom stays what this machine's own log starts with, whatever was written on the other machine."""

    def test_a_session_brought_back_keeps_this_machines_folder_organisation_account_and_label(self):
        here = str(self.home / "workspace/main/personal-work/x")
        start = owner("org-here") + talk("alpha", cwd=here)
        on_sigma = start + talk("heron", at=T0 + 100, cwd="/far/alpha")
        self.local(start, at=T0)
        self.scan()
        self.far(on_sigma, at=T0 + 300)   # the last pull; sigma goes on writing after it
        self.scan()
        self.local(on_sigma + owner("org-far") + talk("egret", at=T0 + 500, cwd="/far/alpha") + talk("osprey", at=T0 + 1000, cwd=here), at=T0 + 2000)
        self.scan()
        session = self.session()
        self.assertEqual((session["machine"], session["cwd"], session["org_uuid"], session["account_uuid"], session["scope"]),
                         ("", here, "org-here", "account-of-org-here", "personal-work"))
        self.assertEqual([hit["session_id"] for hit in search.search(self.conn, "osprey", 10, scope="personal-work")], [SID])

    def test_a_session_started_elsewhere_and_brought_here_has_the_folder_its_log_starts_with(self):
        records = owner("org-far") + talk("heron", cwd="/far/alpha")
        self.far(records, at=T0)
        self.scan()
        self.local(records + talk("alpha", at=T0 + 1000, cwd="/work/alpha"), at=T0 + 2000)
        self.scan()
        session = self.session()
        self.assertEqual((session["machine"], session["cwd"], session["org_uuid"]), ("", "/far/alpha", "org-far"))


class ThePersonalFolderOfAnotherMachine(PeerCase):
    """A session started on the other machine in a folder listed under this home, there under another home, is labelled `personal-work` here too."""

    FAR = "/far/workspace/main/personal-work/x"

    def found(self, word: str) -> list[str]:
        return [hit["session_id"] for hit in search.search(self.conn, word, 10, scope="personal-work", include_subagents=True)]

    def labelled(self, sid: str = SID) -> tuple[str, str]:
        session = self.session(sid)
        return session["machine"], session["scope"]

    def restart(self) -> None:
        self.ing = ingest.Ingester(self.conn, self.settings, self.home)

    def test_a_pulled_session_is_labelled_and_found_by_that_scope(self):
        self.scan()   # the daemon is running already: what arrives now is labelled as it is read, not by the pass a start makes
        pulled = self.far(talk("heron", cwd=self.FAR))
        self.write(self.sub_of(pulled), talk("egret", cwd=self.FAR), T0)
        self.scan()
        self.assertEqual((self.labelled(), self.labelled(AGENT)), (("sigma", "personal-work"), ("sigma", "personal-work")))
        self.assertEqual((self.found("heron"), self.found("egret")), ([SID], [AGENT]))
        self.write(pulled, talk("heron", cwd=self.FAR) + talk("plover", at=T0 + 1000, cwd=self.FAR), T0 + 2000)
        self.scan()
        self.assertEqual(self.labelled(), ("sigma", "personal-work"))

    def test_brought_here_it_keeps_the_label_however_the_store_learned_of_it(self):
        records = talk("heron", cwd=self.FAR)
        back = records + talk("alpha", at=T0 + 1000, cwd=self.FAR)
        self.far(records, at=T0)
        self.scan()
        self.local(back, at=T0 + 2000)
        self.scan()
        self.assertEqual(self.labelled(), ("", "personal-work"))
        self.far(records, sid=OTHER, at=T0)   # ... and both seen by one sweep: this machine's log is read first, the pulled one is a part of it
        self.local(back, sid=OTHER, at=T0 + 2000)
        self.scan()
        self.assertEqual(self.labelled(OTHER), ("", "personal-work"))

    def test_a_session_stored_without_the_label_gets_it_at_the_next_start(self):
        self.far(talk("heron", cwd=self.FAR))
        self.scan()
        self.conn.execute("UPDATE sessions SET scope = 'default'")   # as the store wrote it before
        self.restart()
        self.assertEqual(self.scan().changed, 0)
        self.assertEqual((self.labelled(), self.found("heron")), (("sigma", "personal-work"), [SID]))

    def relabelled_at_the_next_start(self) -> tuple[str, str]:
        self.conn.execute("UPDATE sessions SET scope = 'default'")
        self.restart()
        self.scan()
        return self.labelled()

    def test_the_label_stays_when_the_pulled_log_is_refused_after_it_was_brought_here(self):
        records = talk("heron", cwd=self.FAR)
        here = records + talk("alpha", at=T0 + 1000, cwd=self.FAR)
        self.far(records, at=T0)
        self.scan()
        self.local(here, at=T0 + 2000)
        self.scan()
        self.far(records + talk("magpie", at=T0 + 1500, cwd=self.FAR), at=T0 + 3000)   # the other machine goes on its own way: refused
        self.scan()
        self.local(here + talk("plover", at=T0 + 4000, cwd=self.FAR), at=T0 + 5000)
        self.scan()
        self.assertEqual((self.labelled(), self.found("plover")), (("", "personal-work"), [SID]))
        self.assertEqual(self.relabelled_at_the_next_start(), ("", "personal-work"))

    def test_a_session_both_machines_went_on_with_keeps_the_label(self):
        records = talk("heron", cwd=self.FAR)
        self.far(records + talk("magpie", at=T0 + 1000, cwd=self.FAR), at=T0 + 1500)
        self.scan()
        self.local(records + talk("alpha", at=T0 + 1200, cwd=self.FAR), at=T0 + 2000)   # the pulled log is set aside
        self.scan()
        self.assertEqual((self.labelled(), self.found("alpha")), (("", "personal-work"), [SID]))
        self.assertEqual(self.relabelled_at_the_next_start(), ("", "personal-work"))

    def test_the_label_stays_when_the_pulled_file_is_gone_before_it_is_brought_here(self):
        records = talk("heron", cwd=self.FAR)
        here = records + talk("alpha", at=T0 + 1000, cwd=self.FAR)
        pulled = self.far(records, at=T0)
        self.scan()
        pulled.unlink()
        self.scan()
        self.local(here, at=T0 + 2000)
        self.scan()
        self.assertEqual((self.labelled(), self.found("alpha")), (("", "personal-work"), [SID]))
        self.ing.settings.personal_cwd_prefixes = []   # it stays only while the folder is a personal one
        self.local(here + talk("plover", at=T0 + 3000, cwd=self.FAR), at=T0 + 4000)
        self.scan()
        self.assertEqual(self.labelled(), ("", "default"))

    def test_a_session_no_other_machine_holds_keeps_its_label(self):
        self.local(talk("alpha", cwd=self.FAR))
        self.scan()
        self.assertEqual(self.labelled(), ("", "default"))
        self.far(talk("intruder", turns=5, cwd=self.FAR), at=T0 + 900)   # refused: a reused id says nothing about the session
        self.scan()
        self.restart()
        self.scan()
        self.assertEqual(self.labelled(), ("", "default"))


class Labels(PeerCase):
    def test_without_pulled_logs_nothing_changes(self):
        self.local(talk("alpha"))
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.rows("SELECT session_id, machine FROM v2_sessions"), [{"session_id": SID, "machine": "local"}])
        self.assertEqual(self.inputs(view="v1_turns"), self.inputs())

    def test_a_pulled_session_is_searchable_and_marked_and_the_version_1_views_leave_it_out(self):
        self.local(talk("alpha"))
        self.far(talk("heron"), sid=OTHER, folder=".claude-second")
        self.scan()
        self.assertEqual(self.session(OTHER)["machine"], "sigma")
        self.assertEqual(self.session(OTHER)["scope"], "second")
        self.assertEqual(self.hits("heron"), [(OTHER, "sigma")])
        self.assertEqual(self.hits("alpha"), [(SID, "local")])
        self.assertEqual(self.inputs(OTHER), ["heron question 0?", "heron question 1?"])
        for view in ("v1_sessions", "v1_turns", "v1_tool_io", "v1_instruction_items", "v1_request_configs"):
            self.assertEqual(self.one(f"SELECT COUNT(*) FROM {view} WHERE session_id = ?", OTHER), 0, view)
        self.assertGreater(self.one("SELECT COUNT(*) FROM tool_io WHERE session_id = ?", OTHER), 0)
        self.assertGreater(self.one("SELECT COUNT(*) FROM v1_tool_io WHERE session_id = ?", SID), 0)

    def test_two_scans_and_a_fresh_store_agree(self):
        self.local(talk("alpha"))
        self.far(talk("heron"), sid=OTHER)
        self.scan()
        first = dump(self.conn)
        self.assertEqual(self.scan().changed, 0)
        self.assertEqual(dump(self.conn), first)

    def test_a_pulled_log_that_goes_away_keeps_its_rows(self):
        self.far(talk("heron"))
        self.scan()
        shutil.rmtree(self.peers)
        self.scan()
        self.assertEqual(self.session()["log_state"], "gone")
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])

    def test_a_second_pull_replaces_the_file_and_only_the_new_lines_are_added(self):
        """rsync writes a new file beside the old one and renames it over: a new inode each time the log grew."""
        records = talk("heron")
        path = self.far(records, at=T0)
        self.scan()
        source = self.session()["current_source_id"]
        inode = path.stat().st_ino
        longer = self.write(path.with_name(".pull.tmp"), records + talk("egret", at=T0 + 1000), T0 + 2000)
        os.replace(longer, path)
        self.assertNotEqual(path.stat().st_ino, inode)
        self.scan()
        self.assertEqual(self.inputs(), ["heron question 0?", "heron question 1?", "egret question 0?", "egret question 1?"])
        self.assertEqual(self.session()["current_source_id"], source)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources"), 1)
        self.assertEqual(self.refused("session_id_taken"), 0)

    def test_a_pulled_log_is_never_hot(self):
        now = self.ing.clock()
        self.far(talk("heron", at=now - 60), at=now)
        self.scan()
        self.assertEqual(self.ing.hot, {})
        self.assertFalse(self.ing.heat_session(SID))

    def test_a_sweep_out_of_time_leaves_the_pulled_logs_to_the_next_one(self):
        self.local(talk("alpha"))
        self.far(talk("heron"), sid=OTHER)
        self.ing.peer_budget_s = -1.0
        self.scan()
        self.assertIsNotNone(self.session(SID))
        self.assertIsNone(self.session(OTHER))
        self.assertTrue(self.ing.sweep_wanted())
        self.ing.peer_budget_s = None
        self.scan()
        self.assertEqual(self.session(OTHER)["machine"], "sigma")


class ReusedSessionIds(PeerCase):
    def test_a_newer_unrelated_pulled_log_cannot_take_a_local_session(self):
        self.local(talk("alpha", cwd="/work/alpha"), at=T0)
        self.scan()
        before = self.session()
        self.far(talk("intruder", turns=6, at=T0 + 500, cwd="/work/elsewhere"), at=T0 + 900)
        self.scan()
        after = self.session()
        for column in ("machine", "current_source_id", "title", "cwd", "first_at", "last_at", "turn_count", "home", "scope"):
            self.assertEqual(after[column], before[column], column)
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.refused("session_id_taken"), 1)
        self.assertEqual(self.scan().changed, 0)
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_a_forged_log_that_matches_the_two_samples_is_still_refused(self):
        records = talk("alpha", turns=40)
        local = self.local(records)
        self.scan()
        data = local.read_bytes()
        self.assertGreater(len(data), 12_000)
        middle = data.index(b"alpha question 20?")
        forged = data[:middle] + b"OTHER" + data[middle + 5:]
        path = self.far([])
        path.write_bytes(forged + "".join(synth.lines([synth.c_user("intruder words?", T0 + 2000)])).encode())
        self.scan()
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_a_session_continued_on_the_other_machine_follows_it(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000, title="moved on"), at=T0 + 2000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.session()["title"], "moved on")
        self.assertEqual(self.session()["cwd"], "/work/alpha")
        self.assertEqual(len(self.inputs()), 4)
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])
        self.assertEqual(self.inputs(view="v1_turns"), [])
        self.assertEqual(self.refused("session_id_taken"), 0)

    def test_a_continuation_of_one_of_two_local_copies_is_not_hidden_by_the_other(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        moved = records + talk("egret", at=T0 + 1000)
        second = self.local(moved, at=T0 + 1000, folder=".claude-second")
        self.scan()
        self.local(records + talk("plover", turns=1, at=T0 + 500), at=T0 + 500)
        self.scan()
        self.assertEqual(self.hits("egret"), [(SID, "local")])
        self.far(moved + talk("heron", at=T0 + 2000), at=T0 + 3000)
        self.scan()
        second.unlink()
        self.scan()
        self.assertEqual(self.hits("egret"), [(SID, "sigma")])
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])

    def test_a_part_of_a_local_log_or_an_equal_copy_leaves_it_local(self):
        records = talk("alpha", turns=4)
        self.local(records, at=T0)
        self.far(records[:6], at=T0 + 500)
        self.far(records, at=T0 + 600, folder=".claude-second")
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.refused("session_id_taken"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources WHERE state = 'skipped' AND skip_reason = 'copy' AND machine = 'sigma'"), 2)

    def test_a_session_that_moved_here_after_it_was_pulled_is_local_again(self):
        records = talk("heron")
        self.far(records, at=T0)
        self.scan()
        self.local(records + talk("alpha", at=T0 + 1000, title="back here"), at=T0 + 2000)
        self.scan()
        session = self.session()
        self.assertEqual((session["machine"], session["title"], session["cwd"]), ("", "back here", "/work/alpha"))
        self.assertEqual(len(self.inputs(view="v1_turns")), 4)

    def test_a_local_log_wins_over_a_session_first_seen_elsewhere(self):
        self.far(talk("intruder", cwd="/work/elsewhere", title="not yours"), at=T0 + 900)
        self.scan()
        self.local(talk("alpha", cwd="/work/alpha", title="mine"), at=T0)
        self.scan()
        session = self.session()
        self.assertEqual((session["machine"], session["title"], session["cwd"]), ("", "mine", "/work/alpha"))
        self.assertEqual(self.inputs(), ["alpha question 0?", "alpha question 1?"])
        self.assertEqual(self.hits("intruder"), [])
        self.far(talk("intruder", turns=8, cwd="/work/elsewhere", title="still not yours"), at=T0 + 5000)
        self.scan()
        self.assertEqual((self.session()["title"], self.session()["cwd"], self.session()["machine"]), ("mine", "/work/alpha", ""))

    def test_a_third_machine_cannot_take_a_pulled_session(self):
        self.far(talk("heron"), machine="sigma")
        self.scan()
        self.far(talk("intruder", turns=5), machine="other", at=T0 + 900)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_a_sub_agent_follows_its_parents_verdict(self):
        local = self.local(talk("alpha"))
        taken = self.far(talk("intruder", turns=5), at=T0 + 900)
        self.write(self.sub_of(taken), talk("sneaky"), T0 + 900)
        accepted = self.far(talk("heron"), sid=OTHER)
        self.write(self.sub_of(accepted, "agent-5e5510ffffffffff2"), talk("egret"), T0)
        self.scan()
        self.assertEqual(self.hits("sneaky"), [])
        self.assertIsNone(self.session(AGENT))
        self.assertEqual(self.session("agent-5e5510ffffffffff2")["machine"], "sigma")
        self.assertEqual(self.refused("session_id_taken"), 2)
        self.write(self.sub_of(local), talk("alpha"), T0)
        self.scan()
        self.assertEqual(self.session(AGENT)["machine"], "")

    def test_a_pulled_log_rewritten_into_one_that_is_taken_keeps_what_was_read(self):
        """With no file of this machine to read the session from, what was read stays."""
        records = talk("heron")
        self.far(records, at=T0)
        self.far(records, machine="other", at=T0 - 50)
        self.scan()
        self.far(talk("intruder", turns=3), at=T0 + 900)
        self.scan()
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])
        self.assertEqual(self.refused("session_id_taken"), 1)


class TwoDifferingCopiesOfAMovedSession(PeerCase):
    """The original is here and the other machine holds two copies of it that differ: a move there, then an account switch, both written."""

    def moved(self, records, sid: str = SID) -> Path:
        original = self.local(records, sid=sid, at=T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), sid=sid, at=T0 + 2000)
        self.scan()
        return original

    def test_both_are_read_whichever_is_pulled_first(self):
        orders = ((".claude", "heron"), (".claude-second", "egret")), ((".claude-second", "plover"), (".claude", "magpie"))
        for number, order in enumerate(orders):
            with self.subTest(first=order[0][0]):
                sid = synth.sid(60 + number)
                records = talk("alpha")
                self.local(records, sid=sid, at=T0)
                self.scan()
                for step, (folder, word) in enumerate(order):
                    path = self.far(records + talk(word, at=T0 + 1000), sid=sid, at=T0 + 2000 + step, folder=folder)
                    self.scan()
                    self.assertIn((sid, "sigma"), self.hits(word))
                grown = f"grown{number}"
                synth.append_jsonl(path, talk(grown, at=T0 + 1500))
                os.utime(path, (T0 + 3000, T0 + 3000))
                self.scan()
                self.assertEqual(self.hits(grown), [(sid, "sigma")])
                self.assertIn((sid, "sigma"), self.hits(order[1][1]))
                self.assertEqual(self.refused("session_id_taken"), 0)

    def test_a_log_that_continues_only_the_older_local_copy_is_refused(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        self.local(records + talk("egret", at=T0 + 500), at=T0 + 500, folder=".claude-second")
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        self.assertEqual(self.hits("heron"), [])
        self.assertEqual(self.hits("egret"), [(SID, "local")])
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_a_log_that_does_not_hold_the_original_byte_for_byte_is_refused(self):
        records = talk("alpha", turns=40)
        data = self.moved(records).read_bytes()
        middle = data.index(b"alpha question 20?")
        forged = self.far([], folder=".claude-second")
        forged.write_bytes(data[:middle] + b"OTHER" + data[middle + 5:] + "".join(synth.lines([synth.c_user("intruder words?", T0 + 2000)])).encode())
        self.far(talk("intruder", turns=60), folder=".claude-third", at=T0 + 3000)
        self.scan()
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])
        self.assertEqual(self.refused("session_id_taken"), 2)

    def test_a_sub_agent_follows_its_session_and_its_own_original(self):
        same, other, third = AGENT, "agent-5e5510ffffffffff2", "agent-5e5510ffffffffff3"
        records = talk("alpha")
        original = self.local(records, at=T0)
        self.write(self.sub_of(original, same), records, T0)
        self.write(self.sub_of(original, other), records, T0)
        self.scan()
        first = self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        for name in (same, other):
            self.write(self.sub_of(first, name), records + talk("heron", at=T0 + 1000), T0 + 2000)
        self.scan()
        second = self.far(records + talk("egret", at=T0 + 1500), at=T0 + 3000, folder=".claude-second")
        self.write(self.sub_of(second, same), records + talk("egret", at=T0 + 1500), T0 + 3000)
        self.write(self.sub_of(second, other), talk("sneaky"), T0 + 3000)
        self.scan()
        self.assertEqual((self.inputs(same)[-1], self.inputs(other)[-1]), ("egret question 1?", "heron question 1?"))
        stored = lambda word: self.one("SELECT COUNT(*) FROM turns WHERE input LIKE ?", f"%{word}%")
        self.assertEqual(stored("sneaky"), 0)
        self.assertEqual(self.refused("session_id_taken"), 1)
        foreign = self.far(talk("intruder", turns=8), machine="other", at=T0 + 4000)
        self.write(self.sub_of(foreign, same), records + talk("plover", at=T0 + 1600), T0 + 4000)
        self.write(self.sub_of(foreign, third), talk("magpie"), T0 + 4000)
        self.scan()
        self.assertEqual((stored("intruder"), stored("plover"), stored("magpie")), (0, 0, 0))
        self.assertEqual(self.refused("session_id_taken"), 4)

    def test_the_original_written_again_takes_the_session_back(self):
        records = talk("alpha")
        original = self.moved(records)
        self.far(records + talk("egret", at=T0 + 1500), at=T0 + 3000, folder=".claude-second")
        self.scan()
        self.write(original, records + talk("plover", turns=1, at=T0 + 4000), T0 + 4000)
        for _ in range(3):
            self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.inputs(view="v1_turns"), ["alpha question 0?", "alpha question 1?", "plover question 0?"])
        self.assertEqual(self.hits("heron") + self.hits("egret"), [])
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources WHERE machine = 'sigma' AND state = 'skipped' AND skip_reason = 'session_id_taken'"), 2)

    def test_with_the_original_gone_or_empty_a_differing_log_is_refused(self):
        for number, gone in enumerate((True, False)):
            with self.subTest(gone=gone):
                sid = synth.sid(70 + number)
                records = talk("alpha")
                original = self.moved(records, sid=sid)
                if gone:
                    original.unlink()
                else:
                    self.write(original, [], T0 + 2500)
                self.scan()
                self.far(records + talk("egret", at=T0 + 1500), sid=sid, at=T0 + 3000, folder=".claude-second")
                self.scan()
                self.assertEqual(self.hits("egret"), [])
                self.assertEqual(self.refused("session_id_taken"), number + 1)


class BroughtBackFromOneOfTwoCopies(PeerCase):
    """The other machine holds two copies of a session that differ, and one of them is brought back here: this machine's version is the one read."""

    def split(self, sid: str = SID, born_here: bool = True) -> types.SimpleNamespace:
        records = talk("alpha")
        heron = records + talk("heron", at=T0 + 1000)
        egret = records + talk("egret", at=T0 + 1500)
        if born_here:
            self.local(records, sid=sid, at=T0)
            self.scan()
        first = self.far(heron, sid=sid, at=T0 + 2000)
        self.scan()
        second = self.far(egret, sid=sid, at=T0 + 3000, folder=".claude-second")
        self.scan()
        return types.SimpleNamespace(records=records, heron=heron, egret=egret, first=first, second=second, back=heron + talk("plover", turns=1, at=T0 + 3500))

    def grow(self, path: Path, word: str, at: float) -> None:
        synth.append_jsonl(path, talk(word, at=at - 100))
        os.utime(path, (at, at))
        self.scan()

    def bring_back(self, records, sid: str = SID) -> Path:
        path = self.local(records, sid=sid, at=T0 + 4000)
        for _ in range(3):
            self.scan()
        return path

    def stored(self, word: str) -> int:
        return self.one("SELECT COUNT(*) FROM turns WHERE input LIKE ?", f"%{word}%")

    def aside(self, sid: str = SID) -> int:
        return self.one("SELECT COUNT(*) FROM sources WHERE session_id = ? AND machine = 'sigma' AND state = 'skipped' AND skip_reason = 'session_id_taken'", sid)

    def test_this_machines_version_is_read_when_the_other_copy_grows(self):
        for number, born_here in enumerate((True, False)):
            with self.subTest(born_here=born_here):
                sid = synth.sid(80 + number)
                made = self.split(sid, born_here)
                self.bring_back(made.back, sid)
                self.grow(made.second, "magpie", T0 + 5000)
                self.assertEqual(self.session(sid)["machine"], "")
                self.assertIn((sid, "local"), self.hits("plover"))
                self.assertEqual(self.inputs(sid, "v1_turns"),
                                 ["alpha question 0?", "alpha question 1?", "heron question 0?", "heron question 1?", "plover question 0?"])
                self.assertEqual(self.stored("magpie"), 0)
                self.assertEqual(self.one("SELECT COUNT(*) FROM turns WHERE session_id = ? AND input LIKE '%egret%'", sid), 2, "set aside, not removed")
                self.assertEqual(self.aside(sid), 1)

    def test_a_session_born_elsewhere_keeps_both_copies_while_nothing_is_brought_back(self):
        made = self.split(born_here=False)
        self.assertEqual(self.hits("egret"), [(SID, "sigma")])
        self.grow(made.first, "magpie", T0 + 5000)
        self.assertEqual(self.hits("magpie"), [(SID, "sigma")])
        self.assertEqual((self.aside(), self.refused("session_id_taken")), (0, 0))

    def test_taking_the_session_over_keeps_its_title_and_folder(self):
        made = self.split(born_here=False)
        before = self.session()
        self.bring_back(made.heron)
        after = self.session()
        self.assertEqual((after["machine"], self.aside()), ("", 1))
        self.assertEqual((after["title"], after["cwd"], after["first_at"]), (before["title"], before["cwd"], before["first_at"]))

    def test_a_set_aside_log_that_continues_this_machines_is_read_again(self):
        made = self.split()
        self.bring_back(made.back)
        self.write(made.second, made.back + talk("magpie", at=T0 + 4500), T0 + 5000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.hits("magpie"), [(SID, "sigma")])

    def test_a_local_part_of_a_set_aside_log_is_read_again(self):
        made = self.split()
        part = self.local(made.egret[:len(made.records) + 5], at=T0 + 500, folder=".claude-third")
        self.scan()
        held = lambda: self.rows("SELECT state, (SELECT COUNT(*) FROM turns t WHERE t.source_id = s.source_id) AS turns FROM sources s WHERE path = ? "
                                 "ORDER BY generation DESC LIMIT 1", str(part))
        self.assertEqual(held(), [{"state": "skipped", "turns": 0}])
        self.bring_back(made.back)
        self.assertEqual(held(), [{"state": "active", "turns": 3}])
        self.assertEqual(self.inputs(view="v1_turns")[-1], "plover question 0?")

    def test_each_sub_agent_is_judged_by_its_own_id(self):
        same, other = AGENT, "agent-5e5510ffffffffff2"
        records = talk("alpha")
        heron = records + talk("heron", at=T0 + 1000)
        original = self.local(records, at=T0)
        self.write(self.sub_of(original, same), records, T0)
        self.scan()
        first = self.far(heron, at=T0 + 2000)
        self.write(self.sub_of(first, same), heron, T0 + 2000)
        self.scan()
        second = self.far(records + talk("egret", at=T0 + 1500), at=T0 + 3000, folder=".claude-second")
        self.write(self.sub_of(second, same), records + talk("egret", at=T0 + 1500), T0 + 3000)
        self.write(self.sub_of(second, other), talk("sneaky"), T0 + 3000)
        self.scan()
        back = heron + talk("plover", turns=1, at=T0 + 3500)
        self.write(original, back, T0 + 4000)
        self.scan()
        self.assertEqual((self.session(same)["machine"], self.session(other)["machine"], self.aside(same)), ("sigma", "sigma", 0))
        self.write(self.sub_of(original, same), back, T0 + 4000)
        self.scan()
        self.grow(self.sub_of(second, same), "magpie", T0 + 5000)
        self.assertEqual((self.session(same)["machine"], self.session(other)["machine"], self.aside(same), self.aside(other)), ("", "sigma", 1, 0))
        self.assertEqual(self.inputs(same, "v1_turns")[-1], "plover question 0?")
        self.assertEqual(self.stored("magpie"), 0)


class TheLocalLogTakesItsSessionBack(PeerCase):
    def texts(self, view: str) -> str:
        return " ".join(str(value) for row in self.rows(f"SELECT * FROM {view}") for value in row.values())

    def stored(self, word: str) -> int:
        """Turns of any source, read or not, that hold <word>."""
        return self.one("SELECT COUNT(*) FROM turns WHERE input LIKE ?", f"%{word}%")

    def test_a_pulled_log_read_before_the_local_one_is_set_aside(self):
        far = self.far(talk("intruder", turns=4, cwd="/work/elsewhere", title="not yours"), at=T0 + 900)
        self.write(self.sub_of(far), talk("sneaky"), T0 + 900)
        self.scan()
        local = self.local(talk("alpha"), at=T0)
        local.write_text("".join(line for line in local.read_text().splitlines(True) if "ai-title" not in line))
        self.scan()
        session = self.session()
        self.assertEqual((session["machine"], session["title"], session["cwd"], session["first_at"] < synth.T0 + 100), ("", None, "/work/alpha", True))
        synth.append_jsonl(far, talk("intruder", at=T0 + 2000))
        self.scan()
        for view in ("v1_tool_io", "v1_turns", "v1_instruction_items"):
            self.assertNotIn("intruder", self.texts(view), view)
            self.assertNotIn("sneaky", self.texts(view), view)
        self.assertNotIn("intruder", " ".join(self.inputs()))
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.inputs(view="v1_turns"), ["alpha question 0?", "alpha question 1?"])
        self.assertEqual((self.stored("intruder"), self.stored("sneaky")), (4, 2), "set aside, not removed; and nothing more is read of it")
        self.assertEqual(self.session(AGENT)["machine"], "sigma")

    def test_a_local_sub_agent_comes_back_however_the_session_is_handed_back(self):
        for hostile in (False, True):
            with self.subTest(hostile=hostile):
                sid = synth.sid(40 + hostile)
                agent = f"agent-{'b' if hostile else 'a'}0000000000000001"
                records = talk("alpha")
                local = self.local(records, sid=sid, at=T0)
                self.write(self.sub_of(local, agent), talk("alpha"), T0)
                self.scan()
                far = self.far(records + talk("heron", at=T0 + 1000), sid=sid, at=T0 + 2000)
                self.write(self.sub_of(far, agent), talk("alpha") + talk("heron", at=T0 + 1000), T0 + 2000)
                self.scan()
                self.assertEqual(self.session(agent)["machine"], "sigma")
                if hostile:
                    self.write(far, talk("intruder", turns=6), T0 + 3000)
                else:
                    self.write(local, records + talk("egret", at=T0 + 1500), T0 + 3000)
                for _ in range(3):
                    self.scan()
                self.assertEqual(self.session(sid)["machine"], "")
                self.assertEqual(self.session(agent)["machine"], "")
                self.assertEqual(self.inputs(agent, "v1_turns"), ["alpha question 0?", "alpha question 1?"])
                self.assertEqual(self.scan().changed, 0)

    def test_nothing_is_lost_when_the_local_log_and_a_pulled_one_part_ways(self):
        records = talk("alpha", turns=4)
        local = self.local(records, at=T0)
        self.scan()
        far = self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.write(self.sub_of(far), talk("egret"), T0 + 2000)          # made on the other machine only
        self.scan()
        self.write(local, records[:5], T0 + 2500)                       # cut short here
        self.write(far, talk("intruder", turns=3), T0 + 3000)          # and rewritten there
        for _ in range(3):
            self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertGreaterEqual(self.stored("alpha question"), 4)
        self.assertEqual(self.stored("heron question"), 2)
        self.assertEqual(self.stored("egret question"), 2)

    def test_what_the_local_session_was_given_survives_parting_from_a_log_that_adopted_it(self):
        records = talk("alpha") + given("alpha")
        local = self.local(records, at=T0)
        self.write(self.sub_of(local), records, T0)
        self.scan()
        self.assertEqual((self.given_to(), self.given_to(AGENT)), (ALPHA, ALPHA))
        longer = records + talk("heron", at=T0 + 1000)
        far = self.far(longer, at=T0 + 2000)
        self.write(self.sub_of(far), longer, T0 + 2000)
        self.scan()
        self.assertEqual(self.session(AGENT)["machine"], "sigma")
        self.write(local, records + talk("egret", at=T0 + 1500), T0 + 3000)
        for _ in range(3):
            self.scan()
        self.assertEqual((self.given_to(), self.given_to(AGENT)), (ALPHA, ALPHA))

    def test_what_a_pulled_log_read_first_said_does_not_stand_in_for_the_local_one(self):
        theirs = given("alpha", at=T0 + 500)
        theirs[1] = shape(T0 + 502, "shape-1", ["intruder system prompt"], [])
        self.far(talk("intruder", turns=4) + theirs, at=T0 + 900)
        self.scan()
        self.local(talk("alpha") + given("alpha"), at=T0)
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.given_to(), ALPHA)

    def test_touching_an_old_copy_after_the_pulled_log_went_leaves_the_session_as_it_was(self):
        records = talk("alpha", turns=3)
        local = self.local(records, at=T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        shutil.rmtree(self.peers)
        self.scan()
        os.utime(local, (T0 + 5000, T0 + 5000))
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])
        self.assertEqual(self.refused("session_id_taken"), 0)

    def test_an_empty_local_log_makes_no_folder_named_elsewhere_be_read(self):
        folder = self.root / "a-local-project"
        folder.mkdir()
        (folder / "CLAUDE.md").write_text("not for another machine\n")
        now = self.ing.clock()
        self.far(talk("heron", at=now - 100, cwd=str(folder)), at=now - 90)
        self.scan()
        local = self.local([], at=now - 50)
        self.scan()
        self.write(local, talk("alpha", at=now - 20, cwd="/work/alpha"), now - 10)
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE text LIKE '%not for another machine%'"), 0)

    def test_a_rewritten_pulled_log_hands_a_moved_session_back_to_the_local_file(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.far(talk("intruder", turns=6), at=T0 + 3000)
        self.scan()
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.inputs(view="v1_turns"), ["alpha question 0?", "alpha question 1?"])
        self.assertEqual(self.hits("intruder") + self.hits("heron"), [])
        self.assertEqual(self.refused("session_id_taken"), 1)
        self.assertEqual(self.scan().changed, 0)

    def test_when_the_local_file_is_gone_a_log_that_only_matches_the_samples_is_refused(self):
        records = talk("alpha", turns=40)
        local = self.local(records)
        self.scan()
        data = local.read_bytes()
        middle = data.index(b"alpha question 20?")
        local.unlink()
        self.scan()
        path = self.far([])
        path.write_bytes(data[:middle] + b"OTHER" + data[middle + 5:] + "".join(synth.lines([synth.c_user("intruder words?", T0 + 2000)])).encode())
        self.scan()
        self.assertEqual(self.hits("intruder"), [])
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_rows_of_two_machines_are_folded_only_when_every_byte_agrees(self):
        records = talk("alpha", turns=40)
        first = self.local(records)
        data = first.read_bytes()
        middle = data.index(b"alpha question 20?")
        second = self.local(records, sid=OTHER)
        second.write_bytes(data[:middle] + b"OTHER" + data[middle + 5:] + "".join(synth.lines([synth.c_user("more?", T0 + 2000)])).encode())
        self.scan()
        self.conn.execute("UPDATE sources SET session_id = ? WHERE session_id = ?", (SID, OTHER))
        self.assertEqual(len(copies.fold_pairs(self.conn, "claude", SID)), 1, "the control: on one machine the two samples fold them")
        self.conn.execute("UPDATE sources SET machine = 'sigma' WHERE path = ?", (str(first),))   # the shorter one: it would fold into this machine's
        self.assertEqual(copies.fold_pairs(self.conn, "claude", SID), [])

    def test_the_instruction_files_are_looked_at_once_the_session_is_this_machines(self):
        now = self.ing.clock()
        folder = self.root / "a-local-project"
        folder.mkdir()
        (folder / "CLAUDE.md").write_text("instructions\n")
        records = talk("heron", at=now - 100, cwd=str(folder))
        self.far(records, at=now - 90)
        self.scan()
        self.local(records + talk("alpha", at=now - 20, cwd=str(folder)), at=now - 10)
        self.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE basis = 'disk'"), 1)


class WrittenHereAfterTheMove(PeerCase):
    """This machine holds two copies of a session that differ. One goes on on the other machine; what is written here in the other one afterwards is this machine's newest work."""

    def two_copies(self) -> tuple[list[dict], list[dict]]:
        """(the copy that will move, the copy that stays, written earlier)"""
        shared = talk("alpha")
        self.local(shared, at=T0)
        self.scan()
        moved = shared + talk("egret", at=T0 + 1000)
        self.local(moved, at=T0 + 1000, folder=".claude-second")
        self.scan()
        stays = shared + talk("plover", turns=1, at=T0 + 500)
        self.local(stays, at=T0 + 500)
        self.scan()
        return moved, stays

    def assert_read_here(self) -> None:
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.hits("osprey"), [(SID, "local")])
        self.assertIn("osprey question 0?", self.inputs(view="v1_turns"))
        self.assertEqual(self.hits("heron"), [])

    def test_a_later_pull_does_not_hide_what_was_written_here_after_the_move(self):
        moved, stays = self.two_copies()
        far = moved + talk("heron", at=T0 + 2000)
        self.far(far, at=T0 + 3000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.local(stays + talk("osprey", turns=1, at=T0 + 4000), at=T0 + 4000)
        self.scan()
        self.assert_read_here()
        self.far(far + talk("wren", at=T0 + 5000), at=T0 + 5100)
        self.scan()
        self.assert_read_here()
        self.assertEqual(self.scan().changed, 0)

    def test_what_was_written_here_before_the_first_pull_of_the_move_is_not_hidden(self):
        moved, stays = self.two_copies()
        self.local(stays + talk("osprey", turns=1, at=T0 + 4000), at=T0 + 4000)
        self.far(moved + talk("heron", at=T0 + 2000), at=T0 + 5000)
        self.scan()
        self.assert_read_here()

    def test_a_time_in_the_future_in_a_pulled_log_does_not_keep_later_work_hidden(self):
        moved, stays = self.two_copies()
        later = self.ing.clock() + 10_000_000
        far = moved + talk("heron", at=later)
        self.far(far, at=T0 + 3000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        now = self.ing.clock() + 1
        self.local(stays + talk("osprey", turns=1, at=now), at=now)
        self.scan()
        self.far(far + talk("wren", at=later), at=now + 100)
        self.scan()
        self.assert_read_here()

    def test_a_copy_written_here_before_the_other_machine_went_on_does_not_hide_it(self):
        moved, stays = self.two_copies()
        self.local(stays + talk("osprey", turns=1, at=T0 + 1500), at=T0 + 1500)   # after the moved copy's last write, before the other machine's first
        self.scan()
        self.far(moved + talk("heron", at=T0 + 2000), at=T0 + 3000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])

    def test_the_other_machines_first_timed_record_counts_when_a_later_pull_brings_it(self):
        moved, stays = self.two_copies()
        untimed = moved + [{"type": "custom-title", "customTitle": "moved on", "sessionId": "x"}]
        self.far(untimed, at=T0 + 1200)
        self.scan()
        self.local(stays + talk("osprey", turns=1, at=T0 + 1500), at=T0 + 1500)   # after the moved copy's last write, before the other machine's first turn
        self.scan()
        self.far(untimed + talk("heron", at=T0 + 2000), at=T0 + 3000)
        self.scan()
        self.assertEqual(self.session()["machine"], "sigma")
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])

    def test_a_move_seen_before_it_was_marked_is_read_by_the_last_write(self):
        moved, stays = self.two_copies()
        self.far(moved + talk("heron", at=T0 + 2000), at=T0 + 3000)
        self.scan()
        self.conn.execute("UPDATE sources SET left_at = NULL, left_offset = NULL")   # a store whose pulled logs were read before level 15
        self.local(stays + talk("osprey", turns=1, at=T0 + 4000), at=T0 + 4000)
        self.scan()
        self.assert_read_here()

    def test_a_copy_that_comes_back_forgets_that_it_left(self):
        moved, _ = self.two_copies()
        far = moved + talk("heron", at=T0 + 2000)
        self.far(far, at=T0 + 3000)
        self.scan()
        marked = "SELECT left_at, left_offset FROM sources WHERE left_at IS NOT NULL OR left_offset IS NOT NULL"
        before = self.rows(marked)
        self.assertEqual(len(before), 1)
        further = far + talk("wren", at=T0 + 4000)
        self.far(further, at=T0 + 4100, folder=".claude-second")   # the other machine switched accounts: the source follows it there
        self.scan()
        self.assertEqual(len(self.inputs()), 8)
        self.assertEqual(self.rows(marked), before)
        self.local(further + talk("ibis", at=T0 + 6000), at=T0 + 6000, folder=".claude-second")
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.rows(marked), [])


class GoneHereBeforeTheFirstPull(PeerCase):
    """The log of this machine is moved away or cleaned up before the longer copy of the other one is first pulled."""

    def stored_hash(self, sid: str = SID) -> str | None:
        return self.one("SELECT read_hash FROM sources WHERE session_id = ? AND machine = '' AND state != 'skipped'", sid)

    def whole_hash(self, path: Path) -> str:
        return fingerprint.read_hash(path, path.stat().st_size)

    def deleted_and_continued(self, swept_between: bool) -> None:
        records = talk("alpha")
        local = self.local(records, at=T0)
        self.write(self.sub_of(local), records, T0)
        self.scan()
        shutil.rmtree(local.parent / local.stem)
        local.unlink()
        if swept_between:
            self.scan()
        longer = records + talk("heron", at=T0 + 1000)
        far = self.far(longer, at=T0 + 2000)
        self.write(self.sub_of(far), longer, T0 + 2000)
        self.scan()
        self.assertEqual((self.session()["machine"], self.session(AGENT)["machine"]), ("sigma", "sigma"))
        self.assertEqual(self.session()["log_state"], "present")
        self.assertEqual(len(self.inputs()), 4)
        self.assertIn((SID, "sigma"), self.hits("heron"))
        self.assertEqual(self.refused("session_id_taken"), 0)

    def test_the_continuation_is_stored_and_searchable_when_one_sweep_sees_both(self):
        self.deleted_and_continued(False)

    def test_the_continuation_is_stored_and_searchable_when_the_deletion_was_seen_first(self):
        self.deleted_and_continued(True)

    def test_an_unrelated_pulled_log_cannot_take_a_session_continued_from_a_deleted_one(self):
        records = talk("alpha")
        local = self.local(records, at=T0)
        self.write(self.sub_of(local), records, T0)
        self.scan()
        shutil.rmtree(local.parent / local.stem)
        local.unlink()
        longer = records + talk("heron", at=T0 + 1000)
        far = self.far(longer, at=T0 + 2000)
        self.write(self.sub_of(far), longer, T0 + 2000)
        self.scan()
        intruder = self.far(talk("intruder", turns=8), at=T0 + 3000, folder=".claude-second")
        self.write(self.sub_of(intruder), talk("sneaky", turns=8), T0 + 3000)
        self.scan()
        self.assertEqual(self.hits("intruder") + self.hits("sneaky"), [])
        self.assertIn((SID, "sigma"), self.hits("alpha"))
        self.assertEqual(self.refused("session_id_taken"), 2)
        self.far(talk("intruder", turns=9), at=T0 + 4000)   # the pulled file that was taken, rewritten into something else
        self.scan()
        self.assertEqual(self.hits("intruder"), [])
        self.assertIn((SID, "sigma"), self.hits("alpha"))
        self.assertEqual(self.refused("session_id_taken"), 3)

    def test_a_refused_pulled_log_is_not_read_on_once_this_machine_holds_the_session_again(self):
        records = talk("alpha")
        local = self.local(records, at=T0)
        self.scan()
        local.unlink()
        longer = records + talk("heron", at=T0 + 1000)
        self.far(longer, at=T0 + 2000)
        self.scan()
        self.far(talk("intruder", turns=9), at=T0 + 3000)
        self.scan()
        self.local(records + talk("osprey", turns=3, at=T0 + 3500), at=T0 + 3500)   # copied back here and gone on with
        self.scan()
        self.far(longer, at=T0 + 4000)
        self.scan()
        self.assertEqual(self.hits("osprey"), [(SID, "local")])
        self.assertEqual(self.hits("heron"), [])
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(len(self.inputs()), 5)
        holders = self.rows("SELECT machine FROM sources WHERE session_id = ? AND state IN ('active', 'log_gone')", SID)
        self.assertEqual([row["machine"] for row in holders], [""], "it went another way than the copy here, so it is not held beside it")

    def test_a_part_of_a_deleted_log_is_still_refused(self):
        records = talk("alpha", turns=4)
        local = self.local(records, at=T0)
        self.scan()
        local.unlink()
        self.far(records[:6], at=T0 + 2000)
        self.scan()
        self.assertEqual(self.session()["machine"], "")
        self.assertEqual(self.refused("session_id_taken"), 1)

    def test_a_log_read_before_the_hash_was_kept_gets_it_at_the_next_sweep(self):
        records = talk("alpha")
        local = self.local(records, at=T0)
        self.scan()
        self.conn.execute("UPDATE sources SET read_hash = NULL")
        self.assertEqual(self.scan().changed, 0)
        self.assertEqual(self.stored_hash(), self.whole_hash(local))
        local.unlink()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        self.assertEqual(self.hits("heron"), [(SID, "sigma")])

    def test_a_sweep_out_of_time_hashes_the_rest_later(self):
        self.local(talk("alpha"), at=T0)
        self.local(talk("plover"), sid=OTHER, at=T0)
        self.scan()
        self.conn.execute("UPDATE sources SET read_hash = NULL")
        left = "SELECT COUNT(*) FROM sources WHERE read_hash IS NULL"
        self.ing.hash_budget_s = -1.0
        self.scan()
        self.assertEqual(self.one(left), 2)
        self.ing.hash_budget_s = None
        self.scan()
        self.assertEqual(self.one(left), 0)

    def test_the_hash_of_a_log_that_grows_is_the_hash_of_the_whole(self):
        with mock.patch.object(fingerprint, "BLOCK", 700):
            records = talk("alpha")
            local = self.local(records, at=T0)
            self.scan()
            first = self.stored_hash()
            self.assertEqual(first, self.whole_hash(local))
            self.write(local, records + talk("heron", at=T0 + 1000), T0 + 2000)
            self.scan()
            self.assertNotEqual(self.stored_hash(), first)
            self.assertEqual(self.stored_hash(), self.whole_hash(local))

    def test_a_file_that_no_longer_holds_what_was_read_gets_no_hash(self):
        local = self.local(talk("alpha"), at=T0)
        self.scan()
        self.conn.execute("UPDATE sources SET read_hash = NULL")
        self.write(local, talk("intruder", turns=5), T0 + 100)
        self.ing.fill_read_hashes()
        self.assertIsNone(self.stored_hash())


class GivenToTheCopyThatStays(PeerCase):
    """Two local copies share the instruction items and request settings, filed under the one read first. That one goes on on the other machine."""

    def move(self, extra: list[dict] | None = None) -> tuple[Path, list[dict]]:
        shared = talk("alpha") + given("alpha")
        moved = shared + talk("egret", at=T0 + 1000)
        self.local(moved, at=T0 + 1000, folder=".claude-second")
        self.scan()
        stays = shared + talk("plover", turns=1, at=T0 + 500)
        path = self.local(stays, at=T0 + 500)
        self.scan()
        self.assertEqual(self.given_to(), ALPHA)
        self.far(moved + talk("heron", at=T0 + 2000) + (extra or []), at=T0 + 3000)
        self.scan()
        return path, stays

    def write_on(self, path: Path, stays: list[dict], extra: list[dict] | None = None) -> None:
        self.write(path, stays + talk("osprey", turns=1, at=T0 + 4000) + (extra or []), T0 + 4000)
        self.scan()
        self.assertEqual(self.session()["machine"], "")

    def test_the_copy_that_stays_still_shows_what_it_was_given(self):
        path, stays = self.move()
        self.write_on(path, stays)
        self.assertEqual(self.given_to(), ALPHA)

    def test_what_only_the_other_machine_was_given_stays_out(self):
        theirs = given("intruder", at=T0 + 2500, shape_hash="shape-2")
        path, stays = self.move(theirs)
        self.write_on(path, stays)
        self.assertEqual(self.given_to(), ALPHA)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_configs"), 2, "the other machine's setting is kept, and hidden")

    def test_the_same_setting_recorded_again_here_is_not_stored_twice(self):
        path, stays = self.move()
        self.write_on(path, stays, [request(T0 + 4500, "shape-1")])
        self.assertEqual(self.given_to(), ALPHA)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_configs"), 1)


class GivenToTheCopyBroughtBack(PeerCase):
    """The other machine holds two copies of a session that differ, and one is brought back here: what its log says it was given is shown, whichever copy recorded it first."""

    START = talk("alpha") + given("alpha")
    BOTH = (START + talk("heron", at=T0 + 1000) + given("beta", at=T0 + 1100, shape_hash="shape-2")
            + [request(T0 + 1103, "shape-2", effort="high")])   # given over there, before the two copies part ways

    def own(self, word: str, at: float) -> list[dict]:
        """The part only one copy has: something only it was given, and `gamma`, which both are given, each in its own part."""
        return talk(word, at=at) + given(word, at=at + 100, shape_hash=f"shape-{word}") + given("gamma", at=at + 150, shape_hash="shape-3")

    def split(self, born_here: bool) -> tuple[list[dict], list[dict]]:
        if born_here:
            self.local(self.START, at=T0)
            self.scan()
        first = self.BOTH + self.own("magpie", T0 + 1200)
        self.far(first, at=T0 + 2000)
        self.scan()
        second = self.BOTH + self.own("egret", T0 + 1500)
        self.far(second, at=T0 + 3000, folder=".claude-second")
        self.scan()
        return first, second

    def bring_back(self, records) -> None:
        self.local(records + talk("plover", turns=1, at=T0 + 3500), at=T0 + 4000)
        for _ in range(3):
            self.scan()
        self.assertEqual(self.session()["machine"], "")

    def shown(self) -> tuple[list[str], list[str]]:
        found = self.given_to()
        return sorted(set(found["files"])), sorted(set(found["prompts"]))

    def in_force(self) -> list[tuple[str, str]]:
        return [(row["shape_hash"], row["effort"]) for row in self.rows("SELECT shape_hash, effort FROM v1_request_configs WHERE session_id = ? ORDER BY at", SID)]

    def expected(self, word: str) -> tuple[tuple[list[str], list[str]], list[tuple[str, str]]]:
        words = sorted(["alpha", "beta", "gamma", word])
        return (([f"{w} rules\n" for w in words], [f"{w} system prompt" for w in words]),
                [("shape-1", "xhigh"), ("shape-2", "xhigh"), ("shape-2", "high"), (f"shape-{word}", "xhigh"), ("shape-3", "xhigh")])

    def test_the_second_copy_brought_back_shows_all_it_was_given(self):
        for born_here in (True, False):
            with self.subTest(born_here=born_here):
                self.setUp()
                _, second = self.split(born_here)
                self.bring_back(second)
                shown, settings = self.expected("egret")
                self.assertEqual(self.shown(), shown)
                if born_here:   # (the setting read here before the move is filed twice, once for each copy: as before this)
                    self.assertEqual(set(self.in_force()), set(settings))
                else:
                    self.assertEqual(self.in_force(), settings)
                before = dump(self.conn), self.in_force()
                self.assertEqual(self.scan().changed, 0)
                self.assertEqual((dump(self.conn), self.in_force()), before)

    def test_a_record_capture_cannot_read_does_not_lose_the_rest(self):
        self.BOTH = [attachment(T0, type="instructions", files=5)] + self.BOTH
        _, second = self.split(born_here=False)
        self.bring_back(second)
        self.assertEqual(self.shown(), self.expected("egret")[0])
        self.assertEqual(self.one("SELECT COALESCE(SUM(count), 0) FROM counters WHERE name = 'capture_error'"), 0)

    def test_the_first_copy_brought_back_shows_what_the_second_recorded_before_it(self):
        first, _ = self.split(born_here=False)
        later = given("delta", at=T0 + 2500, shape_hash="shape-4")
        self.far(self.BOTH + self.own("egret", T0 + 1500) + later, at=T0 + 3100, folder=".claude-second")
        self.scan()
        grown = first + given("delta", at=T0 + 2600, shape_hash="shape-4")
        self.far(grown, at=T0 + 3200)
        self.scan()
        self.bring_back(grown)
        shown, settings = self.expected("magpie")
        words = sorted(["alpha", "beta", "gamma", "magpie", "delta"])
        self.assertEqual(self.shown(), ([f"{w} rules\n" for w in words], [f"{w} system prompt" for w in words]))
        self.assertEqual(self.in_force(), settings + [("shape-4", "xhigh")])


class OtherCommands(PeerCase):
    def test_forgetting_a_pulled_session_never_takes_a_local_one(self):
        self.local(talk("alpha"), sid=OTHER)
        log = self.far(talk("heron"))
        self.write(self.sub_of(log, OTHER), talk("sneaky"), T0)                    # a sub-agent file named after the local session
        self.write(self.sub_of(log, synth.sid(9)), talk("sneaky"), T0)             # and one after a session not seen yet
        self.write(self.sub_of(log), talk("egret"), T0)
        self.scan()
        report = forget.forget(self.conn, SID, vacuum=False)
        self.assertEqual(sorted(report["forgotten"]), sorted([SID, AGENT]))
        self.assertEqual(self.session(OTHER)["machine"], "")
        self.local(talk("plover"), sid=synth.sid(9))
        self.scan()
        self.assertEqual(self.session(synth.sid(9))["machine"], "")

    def test_forgetting_a_session_continued_elsewhere_takes_its_local_sub_agents(self):
        records = talk("alpha")
        local = self.local(records, at=T0)
        self.write(self.sub_of(local), talk("egret"), T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        report = forget.forget(self.conn, SID, vacuum=False)
        self.assertEqual(sorted(report["forgotten"]), sorted([SID, AGENT]))
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 0)

    @unittest.skipIf(storeview is None, "the miner is not in this copy")
    def test_the_miner_still_holds_a_session_that_moved_to_another_machine(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_sessions"), 0)
        self.assertEqual(storeview.existing(self.conn, [SID, OTHER]), {SID})

    def test_search_prints_no_control_characters(self):
        self.far(talk("heron", title="heron \x1b]52;c;aGVsbG8=\x07 pond\nforged line"))
        self.scan()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            cli.cmd_search(types.SimpleNamespace(conn=self.conn), types.SimpleNamespace(query=["heron"], limit=5, scope=None))
        self.assertNotIn("\x1b", out.getvalue())
        self.assertNotIn("\x07", out.getvalue())
        self.assertIn("pond forged line", out.getvalue())


class HostileInput(PeerCase):
    def test_no_symlink_is_followed_at_any_level(self):
        outside = self.root / "outside"
        self.write(synth.claude_path(outside / "sigma", SID), talk("secretive"), T0)
        real = outside / "sigma" / ".claude"
        project = real / "projects" / "-work-alpha"
        self.peers.mkdir()
        (self.peers / "linked-machine").symlink_to(outside / "sigma")
        (self.peers / "sigma" / ".claude-b" / "projects").mkdir(parents=True)
        (self.peers / "sigma" / ".claude").symlink_to(real)
        (self.peers / "sigma" / ".claude-c").mkdir()
        (self.peers / "sigma" / ".claude-c" / "projects").symlink_to(real / "projects")
        (self.peers / "sigma" / ".claude-b" / "projects" / "linked-project").symlink_to(project)
        (self.peers / "sigma" / ".claude-b" / "projects" / "real").mkdir()
        (self.peers / "sigma" / ".claude-b" / "projects" / "real" / f"{SID}.jsonl").symlink_to(project / f"{SID}.jsonl")
        self.assertEqual(self.scan().files, 0)
        self.assertIsNone(self.session())

    def test_a_name_no_harness_gives_is_never_read(self):
        log = self.far(talk("heron"), sid="notes")
        self.write(self.sub_of(self.far(talk("egret"), sid=OTHER), "agent-has.a.dot"), talk("sneaky"), T0)
        self.far(talk("plover"), sid=synth.sid(3), machine="Not_A_Machine")
        self.far(talk("plover"), sid=synth.sid(4), folder="not-claude")
        self.scan()
        self.assertEqual(self.hits("heron") + self.hits("sneaky") + self.hits("plover"), [])
        self.assertEqual(self.refused("bad_name"), 2)
        synth.append_jsonl(log, talk("heron", at=T0 + 500))
        self.scan()
        self.assertEqual(self.hits("heron"), [])

    def test_a_log_over_the_size_cap_is_left(self):
        with mock.patch.object(machines, "MAX_BYTES", 3000):
            self.far(talk("heron", turns=20))
            self.scan()
            self.assertIsNone(self.session())
            self.assertEqual(self.refused("too_large"), 1)

    def test_a_field_of_the_wrong_kind_never_stops_the_pass(self):
        big = 10 ** 30
        hostile = [{"type": []}, {"type": "user", "message": 1}, {"type": "user", "timestamp": 1, "message": {"role": "user", "content": "x"}},
                   {"type": "user", "origin": 1, "message": {"role": "user", "content": "x"}}, {"type": "attachment", "attachment": 1},
                   {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": 5}]}},
                   {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": [1], "name": "Bash", "input": {}}]}},
                   {"type": "user", "uuid": big, "cwd": big, "accountUuid": big, "message": {"role": "user", "content": "x"}},
                   {"type": "ai-title", "aiTitle": {"a": 1}}]
        for number, record in enumerate(hostile):
            self.far([synth.c_user("first?", T0), record], sid=synth.sid(10 + number))
        future = self.far(talk("egret"), sid=synth.sid(30))
        os.utime(future, (10_000_000_000, 10_000_000_000))                  # a time the database cannot hold in nanoseconds
        self.local(talk("alpha"))
        self.far(talk("heron"), sid=OTHER)
        self.assertGreater(len(self.ing.scan().errors), 4)                  # the made-up lines do break the reader
        self.assertEqual(self.refused("bad_name"), 0)
        self.assertEqual(self.session(SID)["machine"], "")
        self.assertEqual(self.session(OTHER)["machine"], "sigma")
        self.assertEqual(self.ing.scan().errors, [], "a pulled log that failed is not read again until it changes")

    def test_a_pulled_log_that_fails_does_not_hold_back_the_others(self):
        bad = self.far(talk("plover"), sid=synth.sid(50), at=T0 + 500)
        self.far(talk("heron"), sid=OTHER, at=T0)
        real = self.ing.pass_over
        ticks = [0.0]
        self.ing.clock = lambda: ticks[0]
        self.ing.peer_budget_s = 5.0

        def slow_and_broken(desc, *args):
            if Path(desc.path).name == bad.name:   # by name: on a Mac the temp folder is a link, and the scan gives the real path
                ticks[0] += 30
                raise TypeError("made up")
            return real(desc, *args)

        self.ing.pass_over = slow_and_broken
        self.ing.scan()
        self.assertTrue(self.ing.sweep_wanted())
        self.ing.scan()
        self.assertEqual(self.session(OTHER)["machine"], "sigma")
        self.assertFalse(self.ing.sweep_wanted())

    def test_bad_bytes_lose_a_line_and_nothing_else(self):
        path = self.far(talk("heron"))
        with open(path, "ab") as handle:
            handle.write(b"\x00\x00\x00\n\xff\xfe not text\n{\"type\": \"user\", \n")
            handle.write("".join(synth.lines([synth.c_user("egret after the damage?", T0 + 500)])).encode())
        self.scan()
        self.assertIn("egret after the damage?", self.inputs())

    def test_a_pulled_log_makes_the_store_read_no_local_file(self):
        now = self.ing.clock()
        folder = self.root / "a-local-project"
        folder.mkdir()
        (folder / "CLAUDE.md").write_text("local instructions, not for another machine\n")
        self.far(talk("heron", at=now - 5, cwd=str(folder)), at=now)
        self.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE basis = 'disk'"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE text LIKE '%not for another machine%'"), 0)
        self.local(talk("alpha", at=now - 5, cwd=str(folder)), sid=OTHER, at=now)   # the control: a local session does
        self.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE basis = 'disk' AND session_id = ?", OTHER), 1)


class ActsOnThisMachineOnly(PeerCase):
    """What acts on this machine (open asks, outcome links, the pane's folder guess, parity) never takes another machine's session."""

    def test_no_derivation_looks_at_a_pulled_session(self):
        now = self.ing.clock()
        self.local(talk("alpha", at=now - 100), at=now - 90)
        self.far(talk("heron", at=now - 50), sid=OTHER, at=now - 40)
        self.scan()
        self.assertEqual(asks.recent_sessions(self.conn, now, 30), [SID])
        self.assertEqual(asks.refresh(self.conn, [OTHER])["changed"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 0)
        self.assertEqual(identity.Identity.cwd_candidate(types.SimpleNamespace(conn=self.conn), "claude", "/work/alpha"), SID)
        linker = outcomes.Outcomes(self.conn, self.settings, self.home)
        self.assertEqual(linker.link_one(OTHER, linker.task_index(), now), 0)
        compared = lambda sid: self.one("SELECT sessions FROM parity_runs WHERE run_id = ?", parity.run(self.conn, session_ids=[sid]))
        self.assertEqual((compared(OTHER), compared(SID)), (0, 1))

    def test_the_open_asks_of_a_session_go_when_it_moves_away(self):
        records = talk("alpha")
        self.local(records, at=T0)
        self.scan()
        asks.refresh(self.conn, [SID])
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 1)
        self.far(records + talk("heron", at=T0 + 1000), at=T0 + 2000)
        self.scan()
        asks.refresh(self.conn, [SID])
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 0)


class Upgrade(PeerCase):
    def test_the_machine_levels_keep_the_columns_of_the_version_1_views(self):
        conn = db.sqlite3.connect(self.root / "old.sqlite", isolation_level=None)
        self.addCleanup(conn.close)
        conn.row_factory = db.sqlite3.Row
        schema.create(conn)
        schema.ensure_additive(conn, below=machines.LEVEL)
        names = ("v1_sessions", "v1_turns", "v1_tool_io", "v1_instruction_items", "v1_request_configs")
        columns = lambda: {name: [row[1] for row in conn.execute(f"PRAGMA table_info({name})")] for name in names}
        before = columns()
        self.assertEqual(machines.column(conn, "s"), "''")
        schema.ensure_additive(conn)
        self.assertEqual(columns(), before)
        self.assertEqual(schema.additive_level(conn), 15)
        self.assertEqual(machines.column(conn, "s"), "s.machine")

    def test_level_15_changes_no_row_of_a_level_14_store(self):
        conn = db.sqlite3.connect(self.root / "old.sqlite", isolation_level=None)
        self.addCleanup(conn.close)
        conn.row_factory = db.sqlite3.Row
        schema.create(conn)
        schema.ensure_additive(conn, below=15)
        conn.execute("INSERT INTO sources(harness, home, path, generation, session_id, kind, state, first_seen) VALUES ('claude', '/h', '/h/a', 1, 's', 'session', 'active', 1)")
        conn.execute("INSERT INTO instruction_items(session_id, basis, kind, path, hash, size, observed_at, source_id, offset) VALUES ('s', 'as_given', 'k', 'p', 'h', 1, 1, 1, 0)")
        read = lambda table: [dict(row) for row in conn.execute(f"SELECT * FROM {table}")]
        before = read("sources"), read("instruction_items")
        schema.ensure_additive(conn)
        added = {"read_hash": None, "left_at": None, "left_offset": None}
        self.assertEqual((read("sources"), read("instruction_items")), ([{**row, **added} for row in before[0]], before[1]))
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM v1_instruction_items").fetchone()[0], 1)


if __name__ == "__main__":
    unittest.main()
