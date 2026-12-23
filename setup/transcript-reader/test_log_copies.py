"""One session logged in several Claude config folders (an account switch): which copy the page reads, and how copies that went apart are
joined into one conversation.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_log_copies.py
HOME is a scratch folder with made-up logs in ~/.claude and ~/.claude-personal; nothing under the real ~/.claude* is read, Herdr is never
asked, and no file here is shaped like a settings, key or login file. The same stand-in homes go through claude-homes.js (the lookup the
server, api.js, uses) and through the reader store's ingest, so the page, the server and the store are checked to pick the same log.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "store"))
import message_link  # noqa: E402
import sync  # noqa: E402
from reader import builder  # noqa: E402
from rstore import config as store_config, db as store_db, ingest as store_ingest  # noqa: E402

SID = "d1d1d1d1-0000-4000-8000-000000000001"
OTHER = "d2d2d2d2-0000-4000-8000-000000000002"
FOLDER = "-Users-someone-work"
EARLY, LATE = 1797400000, 1797410000  # two modification times, the second later


def turn(n: int, session: str = SID) -> str:
    """A made-up exchange: a question and its answer, with record ids that say which turn they are."""
    stamp = f"2026-12-16T{n:02d}:00:00.000Z"
    user = {"type": "user", "uuid": f"{n:08x}-0000-4000-8000-000000000000", "sessionId": session, "timestamp": stamp, "cwd": "/Users/someone/work",
            "message": {"role": "user", "content": f"made-up question {n}"}}
    reply = {"type": "assistant", "uuid": f"{n:08x}-0001-4000-8000-000000000000", "parentUuid": user["uuid"], "sessionId": session,
             "timestamp": stamp.replace(":00:00.", ":00:30."), "cwd": "/Users/someone/work",
             "message": {"role": "assistant", "content": [{"type": "text", "text": f"made-up answer {n}"}]}}
    return json.dumps(user) + "\n" + json.dumps(reply) + "\n"


class CopiesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name).resolve()
        patches = [
            mock.patch.dict(os.environ, {"HOME": str(self.home), "CLAUDE_CONFIG_DIR": "", "CONN_READER_CLAUDE_HOMES": ""}),
            mock.patch.object(builder, "PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "DEFAULT_PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "ACCOUNT_MAP", self.home / ".config" / "conn" / "claude-accounts.json"),
            mock.patch.object(builder, "LOG_LIST_REUSE", 0.0),
            mock.patch.object(builder, "_OTHER_HOMES", {}),
            mock.patch.object(builder, "_LOG_INDEX", {}),
            mock.patch.object(builder, "_LISTINGS", {}),
            mock.patch.object(builder, "_PICKED", {}),
        ]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def log(self, folder: str, session: str = SID) -> Path:
        path = self.home / folder / "projects" / FOLDER / f"{session}.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        return path

    def write(self, folder: str, *turns: int, mtime: int | None = None, session: str = SID) -> Path:
        path = self.log(folder, session)
        with path.open("a", encoding="utf-8") as handle:
            handle.write("".join(turn(n, session) for n in turns))
        if mtime is not None:
            os.utime(path, (mtime, mtime))
        return path

    def switched(self, folder: str = ".claude-personal") -> tuple[Path, Path]:
        """A session with turns 1 to 3 under ~/.claude, copied into <folder> by an account switch (same id, same project folder)."""
        original = self.write(".claude", 1, 2, 3)
        copy = self.log(folder)
        shutil.copy(original, copy)
        return original, copy

    def drawn(self, session: str = SID) -> list[str]:
        """What the page draws for the session: each turn's number, and each divider's words."""
        log = builder.parsed_log(builder.find_session_file(session), None)
        return [exchange["label"] if exchange["source"] == "session" else exchange["input"].split()[-1] for exchange in log["exchanges"]]

    # ------------------------------------------------------------------ which copy

    def test_a_copy_grown_under_the_new_account_is_the_log_read_whatever_folder_sorts_first(self):
        # This replaces test_claude_homes.py's "a copy never shadows the usual one": that rule made the page draw the copy the switch left
        # behind, without the turns written under the new account, while the store read the longer one.
        original, copy = self.switched()
        self.write(".claude-personal", 4, 5, mtime=EARLY)
        os.utime(original, (LATE, LATE))  # even when the old copy was touched later, the longer one holds the session
        self.assertEqual(builder.find_session_file(SID), copy)
        self.assertEqual(message_link.session_log(SID[:8]), copy)
        self.assertEqual(self.drawn(), ["1", "2", "3", "4", "5"])

    def test_the_old_copy_grown_after_the_switch_is_read_when_it_holds_more(self):
        original, copy = self.switched()
        self.write(".claude", 4, mtime=EARLY)
        os.utime(copy, (LATE, LATE))
        self.assertEqual(builder.find_session_file(SID), original)

    def test_of_two_equal_copies_the_one_written_last_and_on_a_tie_the_usual_folder(self):
        original, copy = self.switched()
        os.utime(original, (LATE, LATE))
        os.utime(copy, (EARLY, EARLY))
        self.assertEqual(builder.find_session_file(SID), original)
        os.utime(copy, (LATE + 1, LATE + 1))
        self.assertEqual(builder.find_session_file(SID), copy)
        os.utime(copy, (LATE, LATE))
        self.assertEqual(builder.find_session_file(SID), original, "a tie: the usual folder keeps it")

    def test_copies_that_went_apart_are_read_from_the_one_written_last(self):
        original, copy = self.switched()
        self.write(".claude-personal", 4, mtime=EARLY)
        self.write(".claude", 5, 6, mtime=LATE)
        self.assertEqual(builder.find_session_file(SID), original)
        os.utime(copy, (LATE + 5, LATE + 5))
        self.assertEqual(builder.find_session_file(SID), copy)

    def test_an_empty_copy_never_takes_the_session(self):
        original = self.write(".claude", 1, mtime=EARLY)
        empty = self.log(".claude-personal")
        empty.write_text("")
        os.utime(empty, (LATE, LATE))
        self.assertEqual(builder.find_session_file(SID), original)

    # ------------------------------------------------------------------ joined

    def test_copies_that_went_apart_read_as_one_conversation_each_turn_once_in_the_order_written(self):
        # The old pane kept running after the switch, so turns were typed under both accounts.
        self.switched()
        self.write(".claude-personal", 4, 5, mtime=EARLY)
        self.write(".claude", 6, 7, mtime=LATE)
        self.assertEqual(self.drawn(), ["1", "2", "3", "Continued under the personal account", "4", "5", "Continued under the default account", "6", "7"])

    def test_the_account_is_named_as_the_owner_s_account_map_names_it(self):
        self.switched()
        self.write(".claude-personal", 4, mtime=LATE)
        self.write(".claude", 5, mtime=EARLY)
        account_map = self.home / ".config" / "conn" / "claude-accounts.json"
        account_map.parent.mkdir(parents=True)
        account_map.write_text(json.dumps({"accounts": {"work": {"config_dir": "~/.claude", "kind": "work"},
                                                        "home-side": {"config_dir": "~/.claude-personal", "kind": "personal"}}}))
        self.assertEqual(self.drawn(), ["1", "2", "3", "Continued under the home-side account", "4", "Continued under the work account", "5"])

    def test_a_copy_that_holds_nothing_more_adds_no_divider(self):
        self.switched()
        self.write(".claude-personal", 4, 5)
        self.assertEqual(self.drawn(), ["1", "2", "3", "4", "5"])

    def test_a_turn_written_under_the_new_account_shows_at_the_next_read_with_the_parse_cache(self):
        cache = self.home / "out" / "parsed"
        self.switched()
        self.write(".claude-personal", 4, mtime=EARLY)
        self.write(".claude", 5, mtime=LATE)
        first = builder.parsed_log(builder.find_session_file(SID), cache)
        self.assertEqual(len([e for e in first["exchanges"] if e["source"] != "session"]), 5)
        self.write(".claude-personal", 8, mtime=LATE + 60)  # the new account's pane answers again
        again = builder.parsed_log(builder.find_session_file(SID), cache)
        self.assertEqual([e["input"].split()[-1] for e in again["exchanges"] if e["source"] != "session"], ["1", "2", "3", "4", "5", "8"])
        self.assertEqual(len({path.name for path in cache.glob("*.json")}), 2, "each copy has its own parse in the cache")

    def test_a_home_s_sessions_and_the_sync_freshness_count_the_copies_as_one_session(self):
        original, copy = self.switched()
        self.write(".claude-personal", 4, mtime=LATE)
        found = builder.home_sessions(Path("/Users/someone/work"), since=0)
        self.assertEqual(found, [copy], "one session, read from the copy the page reads")
        self.assertEqual(set(sync.versions_now([copy])), {str(original), str(copy)}, "a write to either copy makes the conversation stale")
        self.assertEqual(builder.session_chain(original), [copy])

    # ------------------------------------------------------------------ the server and the store agree

    def node_pick(self) -> list:
        """What claude-homes.js claudeLogLookup (api.js's lookup) gives for SID: [every copy, the one it reads]."""
        script = ("const { claudeLogLookup } = require(process.argv[1]);"
                  "const dirs = process.argv.slice(3); const look = claudeLogLookup(() => dirs);"
                  "process.stdout.write(JSON.stringify([look.copies(process.argv[2]), look.path(process.argv[2])]));")
        dirs = [str(root) for root in builder.project_roots()]
        done = subprocess.run(["node", "-e", script, str(HERE / "claude-homes.js"), SID, *dirs], capture_output=True, text=True, timeout=60, check=True)
        return json.loads(done.stdout)

    def store_pick(self) -> str:
        root = self.home / "store"
        conn = store_db.connect(store_config.paths(root).db)
        self.addCleanup(conn.close)
        store_ingest.Ingester(conn, store_config.Settings(), self.home).scan()
        row = conn.execute("SELECT s.path FROM sessions x JOIN sources s ON s.source_id = x.current_source_id WHERE x.session_id = ?", (SID,)).fetchone()
        return row[0]

    def test_the_page_the_server_and_the_store_pick_the_same_log(self):
        cases = {
            "grown under the new account": lambda: (self.switched(), self.write(".claude-personal", 4, 5, mtime=LATE)),
            "the old copy grown after the switch": lambda: (self.switched(), self.write(".claude", 4, mtime=LATE)),
            "went apart, the new account last": lambda: (self.switched(), self.write(".claude", 4, mtime=EARLY), self.write(".claude-personal", 5, mtime=LATE)),
            "went apart, the old account last": lambda: (self.switched(), self.write(".claude-personal", 4, mtime=EARLY), self.write(".claude", 5, mtime=LATE)),
        }
        for name, make in cases.items():
            with self.subTest(name):
                for folder in (".claude", ".claude-personal", "store"):
                    shutil.rmtree(self.home / folder, ignore_errors=True)
                builder._LOG_INDEX.clear()
                builder._LISTINGS.clear()
                builder._PICKED.clear()
                make()
                page = builder.find_session_file(SID)
                copies, server = self.node_pick()
                self.assertEqual(copies, [str(path) for path in builder.log_copies(SID)], "the server finds every copy, in the page's folder order")
                self.assertEqual(server, str(page), "the server reads the log the page reads")
                self.assertEqual(self.store_pick(), str(page), "the store reads the log the page reads")

    def test_the_server_finds_a_copy_made_after_its_first_look(self):
        self.write(".claude", 1, 2, mtime=EARLY)
        script = ("const fs = require('fs'); const { claudeLogLookup } = require(process.argv[1]);"
                  "const [id, from, to, ...dirs] = process.argv.slice(2); const look = claudeLogLookup(() => dirs);"
                  "const before = look.path(id); fs.copyFileSync(from, to); fs.appendFileSync(to, '{}\\n');"
                  "process.stdout.write(JSON.stringify([before, look.path(id)]));")
        target = self.log(".claude-personal")
        dirs = [str(self.home / ".claude" / "projects"), str(self.home / ".claude-personal" / "projects")]
        done = subprocess.run(["node", "-e", script, str(HERE / "claude-homes.js"), SID, str(self.log(".claude")), str(target), *dirs],
                              capture_output=True, text=True, timeout=60, check=True)
        self.assertEqual(json.loads(done.stdout), [str(self.log(".claude")), str(target)], "a switch while the server runs is seen at the next look")


if __name__ == "__main__":
    unittest.main()
