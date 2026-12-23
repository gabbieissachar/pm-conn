"""What the build reads for the message bar's session chip (`runs_on`): the model of the latest reply, and for a Claude session the config folder its log
is in, which names the account (README, "The session chip").

Run from the repo root: python3 -m unittest setup/transcript-reader/test_sessionchip.py
HOME is a scratch folder with made-up logs; nothing under the real ~/.claude* is read, Herdr is never asked, and no file here is shaped like a settings,
key or login file.
"""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import sync  # noqa: E402
from reader import builder  # noqa: E402
from test_cache import A, W, Case  # noqa: E402
from test_copilot import reply, start_event, typed, write_session  # noqa: E402
from test_sync import append_log  # noqa: E402

SID = "d3d3d3d3-0000-4000-8000-000000000001"
FOLDER = "-Users-someone-work"


def stamp(n: int) -> str:
    return f"2026-12-16T10:{n // 60:02d}:{n % 60:02d}.000Z"


def asked(n: int) -> dict:
    return {"type": "user", "uuid": f"{n:08x}-0000-4000-8000-000000000000", "sessionId": SID, "timestamp": stamp(n), "cwd": "/Users/someone/work",
            "message": {"role": "user", "content": f"made-up question {n}"}}


def answered(n: int, model: str | None, **extra) -> dict:
    message = {"role": "assistant", "content": [{"type": "text", "text": f"made-up answer {n}"}]}
    if model is not None:
        message["model"] = model
    return {"type": "assistant", "uuid": f"{n:08x}-0001-4000-8000-000000000000", "sessionId": SID, "timestamp": stamp(n), "cwd": "/Users/someone/work", "message": message, **extra}


class Homes(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        for patch in [
            mock.patch.dict(os.environ, {"HOME": str(self.home), "CLAUDE_CONFIG_DIR": "", "CONN_READER_CLAUDE_HOMES": ""}),
            mock.patch.object(builder, "PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "DEFAULT_PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "LOG_LIST_REUSE", 0.0),
            mock.patch.object(builder, "_OTHER_HOMES", {}),
            mock.patch.object(builder, "_LOG_INDEX", {}),
            mock.patch.object(builder, "_LISTINGS", {}),
            mock.patch.object(builder, "_PICKED", {}),
        ]:
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, folder: str, *records: dict, mtime: int | None = None) -> Path:
        path = self.home / folder / "projects" / FOLDER / f"{SID}.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as handle:
            handle.write("".join(json.dumps(record) + "\n" for record in records))
        if mtime is not None:
            os.utime(path, (mtime, mtime))
        return path

    def runs_on(self, path: Path) -> dict:
        builder._LOG_INDEX.clear()
        return builder.runs_on(builder.parsed_log(path, None))


class Model(Homes):
    def test_the_model_of_the_latest_reply_and_a_switch_shows_from_the_next_one(self):
        path = self.write(".claude", asked(1), answered(2, "claude-sonnet-5-5"))
        self.assertEqual(self.runs_on(path)["model"], "claude-sonnet-5-5")
        self.write(".claude", asked(3))  # a /model switch and a question with no reply yet: still the last reply's model
        self.assertEqual(self.runs_on(path)["model"], "claude-sonnet-5-5")
        self.write(".claude", answered(4, "claude-opus-5-5"))
        self.assertEqual(self.runs_on(path)["model"], "claude-opus-5-5")

    def test_a_session_with_no_reply_yet_has_the_account_and_no_model(self):
        path = self.write(".claude-second", asked(1))
        self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second"})

    def test_a_reply_claude_code_wrote_itself_and_a_helpers_reply_name_no_model_of_the_session(self):
        path = self.write(".claude", asked(1), answered(2, "claude-fable-5-2"), answered(3, "<synthetic>"), answered(4, "claude-haiku-5-5", isSidechain=True), answered(5, None))
        self.assertEqual(self.runs_on(path)["model"], "claude-fable-5-2")

    def test_codex_the_model_of_the_turn_that_was_answered_and_no_claude_folder(self):
        turn_context = {"type": "turn_context", "timestamp": stamp(1), "payload": {"model": "gpt-5.4-codex", "cwd": "/Users/someone/work"}}

        def item(role: str, n: int) -> dict:
            return {"type": "response_item", "timestamp": stamp(n), "payload": {"type": "message", "role": role, "content": [{"type": "input_text" if role == "user" else "output_text", "text": f"made-up {n}"}]}}

        path = self.home / ".codex" / "sessions" / f"rollout-2026-12-16T10-00-00-{SID}.jsonl"
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps(turn_context) + "\n" + json.dumps(item("user", 2)) + "\n", encoding="utf-8")
        with mock.patch.object(builder, "is_codex_log", lambda each: each == path):
            self.assertEqual(self.runs_on(path), {}, "asked for, not yet answered")
            with path.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps(item("assistant", 3)) + "\n")
            self.assertEqual(self.runs_on(path), {"model": "gpt-5.4-codex"})

    def copilot(self, *events: dict) -> Path:
        home = self.home / ".copilot"
        for patch in (mock.patch.object(builder, "COPILOT_HOME", home), mock.patch.object(builder, "_COPILOT_INDEX", None)):
            patch.start()
            self.addCleanup(patch.stop)
        write_session(home, SID, [start_event(SID), *events])
        path = home / "session-state" / SID / "events.jsonl"
        self.assertTrue(builder.is_copilot_log(path))
        return path

    def test_copilot_the_model_its_reply_names_not_a_helpers(self):
        def message(second: int, model: str, **extra) -> dict:
            made = reply(second, "made-up", **extra)
            made["data"]["model"] = model
            return made

        helper = message(3, "helper-model")
        helper["data"]["parentToolCallId"] = "t1"
        own_agent = message(4, "helper-model-2")
        own_agent["agentId"] = "a1"
        path = self.copilot(typed("hello", 1), message(2, "made-up-model"), helper, own_agent)
        self.assertEqual(self.runs_on(path), {"model": "made-up-model"})

    def test_a_non_claude_log_that_names_no_model_says_nothing(self):
        made = reply(2, "made-up")
        del made["data"]["model"]
        self.assertEqual(self.runs_on(self.copilot(typed("hello", 1), made)), {})


class Account(Homes):
    def test_the_folder_the_log_is_in(self):
        self.assertEqual(self.runs_on(self.write(".claude", asked(1)))["folder"], "~/.claude")

    def test_a_log_copied_between_two_accounts_is_read_from_the_copy_written_last(self):
        first = self.write(".claude", asked(1), answered(2, "claude-sonnet-5-5"), mtime=1797400000)
        second = self.write(".claude-second", asked(1), answered(2, "claude-sonnet-5-5"), asked(3), answered(4, "claude-opus-5-5"), mtime=1797410000)
        for path in (first, second):  # whichever copy a chain names
            self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second", "model": "claude-opus-5-5"}, str(path))

    def test_the_copy_with_the_latest_reply_names_both_though_the_old_accounts_file_was_written_last(self):
        start = (asked(1), answered(2, "claude-sonnet-5-5"))
        for went_on_before_the_switch in ((), (asked(3), answered(4, "claude-sonnet-5-5"))):
            with self.subTest(old_copy_has_its_own_turns=bool(went_on_before_the_switch)):
                first = self.write(".claude", *start, *went_on_before_the_switch, {"type": "system", "subtype": "made-up", "timestamp": stamp(9)}, mtime=1797420000)
                second = self.write(".claude-second", *start, asked(5), answered(6, "claude-opus-5-5"), mtime=1797410000)
                for path in (first, second):
                    self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second", "model": "claude-opus-5-5"}, str(path))
                first.unlink()
                second.unlink()


class Built(Case):
    """Through the two builds the reader makes its page with (test_cache's lab)."""

    def reply(self, model: str, n: int, session: str = A) -> None:
        append_log(self.lab.logs[session], [{"type": "assistant", "uuid": f"{n:08x}-0002-4000-8000-000000000000", "sessionId": session, "timestamp": stamp(n), "cwd": self.main,
                                       "message": {"role": "assistant", "model": model, "content": [{"type": "text", "text": "made-up"}]}}])

    def test_the_page_and_the_list_carry_it_the_conversations_object_does_not_and_a_kept_build_agrees(self):
        for n, model in enumerate(("claude-sonnet-5-5", "claude-opus-5-5"), start=1):
            self.reply(model, n)
            built = self.same()  # build_cache's page and objects are byte for byte build_prototype's
            page = json.loads(b"".join(built.payload))
            mine = next(session for session in page["sessions"] if session["id"] == A)
            self.assertEqual(mine["runs_on"]["model"], model)
            self.assertIn("folder", mine["runs_on"])
            conversation = next(each for each in built.live.conversations if each.id == A)
            self.assertEqual(conversation.entry["runs_on"], mine["runs_on"])
            self.assertNotIn(b'"runs_on"', b"".join(conversation.pieces))
            self.assertNotIn("runs_on", conversation.glance)

    def test_after_a_slow_parse_another_sessions_log_is_still_not_this_conversations_input(self):
        with mock.patch.object(builder, "LOG_LIST_REUSE", 0.0):  # every look lists the logs again, as one does after a parse of over a second
            self.same()
            self.reply("claude-opus-5-5", 1, W)
            self.same(derived=[W])

    def test_the_hosted_copy_has_none_of_it(self):
        self.reply("claude-opus-5-5", 1)
        (self.lab.root / "out").mkdir(exist_ok=True)
        (self.lab.root / "out" / "sessions.txt").write_text(f"{A}\n", encoding="utf-8")
        with mock.patch.dict(os.environ, {sync.SECURITY_ENV: "/usr/bin/false"}):  # a plain build asks for no passphrase; were it to, no keychain is read
            self.lab.build("--reading-list")
        [entry] = self.lab.index()["conversations"]
        self.assertNotIn("runs_on", entry, "no account's name leaves this machine")
        self.assertNotIn("runs_on", self.lab.object(entry["object"]))
        self.assertIn("runs_on", self.lab.local_payload([A])["sessions"][0], "the same session on this machine has it")


if __name__ == "__main__":
    unittest.main()
