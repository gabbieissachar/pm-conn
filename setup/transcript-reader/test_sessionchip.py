"""What the build reads for the message bar's session chip (`runs_on`): the model, effort and context of the latest reply, the summaries the session made of its
own history, for a Claude session the config folder its log is in (which names the account), and from the Firstmate home that supervises it the context
percentage Claude's status line gives and the roll-overs (README, "The session chip").

Run from the repo root: python3 -m unittest setup/transcript-reader/test_sessionchip.py
HOME is a scratch folder with made-up logs; nothing under the real ~/.claude* is read, Herdr is never asked, and no file here is shaped like a settings,
key or login file.
"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import sync  # noqa: E402
from reader import builder  # noqa: E402
from test_cache import A, W, Case, build_cache  # noqa: E402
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


def used(n: int, input_tokens: int = 2, read: int = 0, created: int = 0, model: str = "claude-sonnet-5-5", effort: str | None = "high", **extra) -> dict:
    """A reply with its usage and effort as Claude Code writes them."""
    record = answered(n, model, **extra)
    record["message"]["usage"] = {"input_tokens": input_tokens, "cache_read_input_tokens": read, "cache_creation_input_tokens": created, "output_tokens": 900}
    if effort:
        record["effort"] = effort
    return record


def summary(n: int, **extra) -> dict:
    return {"type": "system", "subtype": "compact_boundary", "uuid": f"{n:08x}-0003-4000-8000-000000000000", "sessionId": SID, "timestamp": stamp(n),
            "cwd": "/Users/someone/work", "content": "Conversation compacted", "compactMetadata": {"trigger": "auto"}, **extra}


class Reply(Homes):
    def test_effort_and_context_are_the_latest_replys(self):
        path = self.write(".claude", asked(1), used(2, input_tokens=2, read=100_000, created=5_000, effort="xhigh"))
        self.assertEqual(self.runs_on(path), {"folder": "~/.claude", "model": "claude-sonnet-5-5", "effort": "xhigh", "tokens": 105_002, "summaries": 0})
        self.write(".claude", asked(3), used(4, input_tokens=3, read=110_000, effort="medium"))
        said = self.runs_on(path)
        self.assertEqual((said["effort"], said["tokens"]), ("medium", 110_003))

    def test_a_helpers_reply_a_reply_claude_code_wrote_and_an_api_errors_line_change_nothing(self):
        path = self.write(".claude", asked(1), used(2, read=50_000, effort="high"), used(3, read=9, effort="low", isSidechain=True),
                          used(4, read=7, effort="low", model="<synthetic>"), used(5, input_tokens=0, effort="high", isApiErrorMessage=True))
        said = self.runs_on(path)
        self.assertEqual((said["effort"], said.get("tokens")), ("high", None), "an API error's line says no count, so none is shown")
        path = self.write(".claude", used(6, read=60_000, effort="high"))
        self.assertEqual(self.runs_on(path)["tokens"], 60_002)

    def test_an_older_log_names_the_effort_per_turn_and_a_reply_with_none_shows_none(self):
        old = used(2, read=10, effort=None)
        old["perTurnEffort"] = "medium"
        path = self.write(".claude", asked(1), old)
        self.assertEqual(self.runs_on(path)["effort"], "medium")
        self.write(".claude", asked(3), used(4, read=10, effort=None))
        self.assertNotIn("effort", self.runs_on(path), "not the earlier reply's")

    def test_summaries_are_counted_once_each_and_the_context_is_unknown_until_the_next_reply(self):
        first = summary(3)
        path = self.write(".claude", asked(1), used(2, read=170_000), first, first)
        said = self.runs_on(path)
        self.assertEqual((said["summaries"], said.get("tokens")), (1, None))
        self.write(".claude", asked(4), used(5, read=40_000), summary(6, isSidechain=True))
        said = self.runs_on(path)
        self.assertEqual((said["summaries"], said["tokens"]), (1, 40_002))
        self.write(".claude", summary(7), used(8, read=30_000))
        self.assertEqual((self.runs_on(path)["summaries"], self.runs_on(path)["tokens"]), (2, 30_002))

    def test_a_log_copied_between_two_accounts_says_what_the_copy_with_the_latest_reply_says(self):
        start = (asked(1), used(2, read=10_000, effort="high"))
        first = self.write(".claude", *start, summary(3), used(4, read=20_000, effort="low"), mtime=1797420000)
        second = self.write(".claude-second", *start, asked(5), used(6, read=90_000, effort="xhigh", model="claude-opus-5-5"), mtime=1797410000)
        for path in (first, second):
            self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second", "model": "claude-opus-5-5", "effort": "xhigh", "tokens": 90_002, "summaries": 0}, str(path))

    def test_codex_effort_context_window_and_summaries(self):
        def turn(n: int, effort: str) -> dict:
            return {"type": "turn_context", "timestamp": stamp(n), "payload": {"model": "gpt-5.6-luna", "effort": effort, "cwd": "/Users/someone/work"}}

        def message(n: int, role: str) -> dict:
            return {"type": "response_item", "timestamp": stamp(n), "payload": {"type": "message", "role": role, "content": [{"type": "input_text" if role == "user" else "output_text", "text": f"made-up {n}"}]}}

        def used_tokens(n: int, last: int | None) -> dict:
            info = None if last is None else {"total_token_usage": {"input_tokens": 999_999}, "last_token_usage": {"input_tokens": last, "cached_input_tokens": last // 2, "output_tokens": 100},
                                              "model_context_window": 272_000}
            return {"type": "event_msg", "timestamp": stamp(n), "payload": {"type": "token_count", "info": info}}

        path = self.home / ".codex" / "sessions" / f"rollout-2026-12-16T10-00-00-{SID}.jsonl"
        path.parent.mkdir(parents=True)

        def add(*records: dict) -> None:
            with path.open("a", encoding="utf-8") as handle:
                handle.write("".join(json.dumps(record) + "\n" for record in records))

        with mock.patch.object(builder, "is_codex_log", lambda each: each == path):
            add(turn(1, "high"), message(2, "user"), message(3, "assistant"), used_tokens(4, 54_400), used_tokens(5, None))
            self.assertEqual(self.runs_on(path), {"model": "gpt-5.6-luna", "effort": "high", "tokens": 54_400, "window": 272_000, "summaries": 0})
            add({"type": "compacted", "timestamp": stamp(6), "payload": {"message": "made-up"}})
            said = self.runs_on(path)
            self.assertEqual((said["summaries"], said.get("tokens"), said["window"]), (1, None, 272_000))
            add(turn(7, "medium"), message(8, "user"))
            self.assertEqual(self.runs_on(path)["effort"], "high", "asked for, not yet answered")
            add(message(9, "assistant"), used_tokens(10, 20_000))
            said = self.runs_on(path)
            self.assertEqual((said["effort"], said["tokens"]), ("medium", 20_000))


class MadeUpHomes(unittest.TestCase):
    """Made-up Firstmate homes in a temporary folder."""

    OLD, MID, OTHER = "11111111-0000-4000-8000-000000000001", "22222222-0000-4000-8000-000000000002", "33333333-0000-4000-8000-000000000003"
    AT = 1_797_900_000  # when the latest reply was written, and the status line's record of it

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / "fm-homes" / "lead"
        self.copy = self.home / "state" / ".treehouse" / "pool" / "1" / "repo"
        self.copy.mkdir(parents=True)
        patch = mock.patch.object(builder.supervision, "_AUDITS", {})
        patch.start()
        self.addCleanup(patch.stop)

    def mate(self) -> Path:
        mate = self.root / "fm-homes" / "mate"
        (mate / "state").mkdir(parents=True)
        (mate / ".fm-secondmate-home").write_text("mate\n", encoding="utf-8")
        (mate / ".fm-secondmate-parent").write_text(f"schema=fm-secondmate-parent.v1\nroute=local\nparent_home={self.home}\n", encoding="utf-8")
        return mate

    def gauge(self, percent=73, tokens=293_000, window=1_000_000, at=AT, home=None, session=SID) -> None:
        folder = (home or self.home) / "state" / "ctx"
        folder.mkdir(parents=True, exist_ok=True)
        record = {"v": 1, "source": "statusline", "session_id": session, "model": "claude-sonnet-5-5", "percent": percent, "window": window, "input_tokens": tokens, "ts": at}
        (folder / f"{session}.json").write_text(json.dumps(record) + "\n", encoding="utf-8")

    def audit(self, *lines: str, home=None) -> None:
        folder = (home or self.home) / "state" / "rollover"
        folder.mkdir(parents=True, exist_ok=True)
        with (folder / "audit.log").open("a", encoding="utf-8") as handle:
            handle.write("".join(line + "\n" for line in lines))

    @staticmethod
    def rolled(old, new, outcome="restarted", kind="ship", detail="made-up") -> str:
        kind = f" kind={kind}" if kind else ""
        return (f"ts=1797900000 id=task{kind} outcome={outcome} verify=pass pct=48 tokens=480000 window=1000000 old_session={old} new_session={new} new_tokens=70000 "
                f"cache=warm cache_age=1 secs=2 handoff=/made-up/note.md detail={detail}")

class Supervised(MadeUpHomes):
    """What the supervising Firstmate home adds (supervision.with_facts)."""

    AT = MadeUpHomes.AT

    @staticmethod
    def ask(runs_on, session, cwd, replied, registered):
        return builder.supervision.Homes(registered).with_facts(runs_on, session, cwd, replied)

    def facts(self, cwd=None, registered=(), session=SID, replied=AT, tokens=180_000):
        runs_on = {"folder": "~/.claude", "model": "claude-sonnet-5-5", "tokens": tokens}
        said = self.ask(runs_on, session, str(cwd or self.copy), replied, list(registered))
        added = {key: said[key] for key in ("percent", "rolls") if key in said}
        if said["tokens"] != tokens:
            added["tokens"] = said["tokens"]
        return added

    def test_the_percentage_is_the_status_lines_own_and_never_tokens_over_the_window(self):
        self.gauge(percent=73, tokens=293_000, window=1_000_000)
        self.assertEqual(self.facts(), {"percent": 73, "tokens": 293_000, "rolls": 0}, "not 29: the record says 73, with the count of that moment")
        self.gauge(percent=43.6, tokens=175_000)
        self.assertEqual(self.facts()["percent"], 44, "rounded as the status line writes it")
        self.gauge(percent=0, tokens=1_000)
        self.assertEqual(self.facts()["percent"], 0, "a percentage it does say is shown")

    def test_no_percentage_in_the_record_means_the_count_from_the_log(self):
        for percent in (None, "73", True, -1, 5000, float("nan")):
            self.gauge(percent=percent)
            self.assertEqual(self.facts(), {"rolls": 0}, repr(percent))
        (self.home / "state" / "ctx" / f"{SID}.json").write_text('{"percent": 7', encoding="utf-8")
        self.assertEqual(self.facts(), {"rolls": 0}, "a torn record")
        (self.home / "state" / "ctx" / f"{SID}.json").unlink()
        (self.home / "state" / "ctx" / f"{SID}.stop.json").write_text(json.dumps({"session_id": SID, "input_tokens": 400_000, "ts": self.AT}), encoding="utf-8")
        self.assertEqual(self.facts(), {"rolls": 0}, "a turn-end record says a count only, and nothing is worked out from it")

    def test_a_record_the_status_line_stopped_writing_is_not_shown_as_current(self):
        self.gauge(at=self.AT)
        self.assertEqual(self.facts(replied=self.AT + 200)["percent"], 73, "written moments before the reply was read")
        self.assertEqual(self.facts(replied=self.AT + 3_600), {"rolls": 0})
        self.assertEqual(self.facts(replied=None)["percent"], 73, "no reply time to compare with")

    def test_the_chain_of_rolls_that_ended_at_this_session(self):
        self.audit(self.rolled(self.OLD, self.MID), self.rolled(self.MID, "-", outcome="held"), self.rolled(self.MID, SID),
                   self.rolled(self.OTHER, "44444444-0000-4000-8000-000000000004"),
                   self.rolled(SID, "-", outcome="unanswered", detail=f"it wrote outcome=restarted new_session={SID} old_session={self.OTHER}"))
        self.assertEqual(self.facts()["rolls"], 2)
        self.assertEqual(self.facts(session=self.MID)["rolls"], 1)
        self.audit(self.rolled(SID, self.OLD))  # a chain that goes round on itself ends
        self.assertEqual(self.facts()["rolls"], 2)

    def test_a_roll_the_script_could_not_confirm_still_links_the_successor_its_line_names(self):
        self.audit(self.rolled(self.OLD, self.MID), self.rolled(self.MID, SID, outcome="failed", kind="", detail="its submit was not confirmed"))
        self.assertEqual(self.facts()["rolls"], 2, "the script writes new_session only once it saw the new session take over")

    def test_a_record_that_cannot_be_read_is_unknown(self):
        self.audit("torn line old_session=", "old_session=../x new_session=" + SID, "nonsense")
        self.gauge(percent=None)
        self.assertEqual(self.facts(), {"rolls": 0})

    def test_a_session_no_home_names_has_no_roll_over_item(self):
        runs = {"folder": "~/.claude", "model": "claude-sonnet-5-5"}
        ask = self.ask
        self.assertIs(ask(runs, SID, str(self.copy), self.AT, []), runs)
        self.assertIs(ask(runs, SID, "/nowhere/at/all", self.AT, []), runs)
        self.assertIs(ask(runs, SID, "", self.AT, [self.home]), runs)
        self.gauge()
        codex = {"model": "gpt-5.6-luna"}
        self.assertIs(ask(codex, SID, str(self.copy), self.AT, []), codex, "no Claude folder: not a Claude session")
        self.assertIsNone(ask(None, SID, str(self.copy), self.AT, []))

    def test_a_home_the_registry_names_counts_for_a_copy_outside_it(self):
        self.gauge()
        self.assertEqual(self.facts(cwd=self.root / "pool" / "repo"), {})
        self.assertEqual(self.facts(cwd=self.root / "pool" / "repo", registered=[self.home])["percent"], 73)
        self.assertEqual(self.ask({"folder": "~/.claude"}, SID, "", self.AT, [self.home])["percent"], 73, "a log that records no working folder")

    def test_a_folder_that_cannot_be_searched_is_no_home_and_breaks_no_build(self):
        locked = self.root / "locked"
        inside = locked / "repo"
        inside.mkdir(parents=True)
        # What is_dir() does under an unsearchable folder up to Python 3.13: from 3.14 it answers False, so the raise is made here.
        real = Path.is_dir

        def is_dir(path, *args, **kwargs):
            if locked in path.parents:
                raise PermissionError(13, "Permission denied", str(path))
            return real(path, *args, **kwargs)

        runs = {"folder": "~/.claude"}
        with mock.patch.object(Path, "is_dir", is_dir):
            self.assertIs(self.ask(runs, SID, str(inside), self.AT, []), runs)
            self.gauge()
            self.assertEqual(self.facts(cwd=inside, registered=[self.home])["percent"], 73, "the homes that can be read are still asked")

    def test_a_second_mate_is_supervised_by_its_parent(self):
        mate = self.mate()
        self.gauge()  # written into the home that launched it
        self.audit(self.rolled(self.OLD, SID, kind="secondmate"))
        self.assertEqual(self.facts(cwd=mate), {"percent": 73, "tokens": 293_000, "rolls": 1})

    def test_a_mates_own_lock_with_no_parent_known_says_nothing(self):
        mate = self.mate()
        (mate / ".fm-secondmate-parent").unlink()
        (mate / "state" / ".lock-session").write_text(f"{SID}\n", encoding="utf-8")
        self.assertEqual(self.facts(cwd=mate), {}, "its parent's records are the ones that count, and they are not found")

    def test_a_second_mate_only_its_lock_names_still_counts_in_its_parent(self):
        mate = self.mate()
        (mate / "state" / ".lock-session").write_text(f"{SID}\n", encoding="utf-8")
        self.assertEqual(self.facts(cwd=mate), {"rolls": 0})

    def test_a_homes_own_session_is_cleared_in_place_and_counts_too(self):
        self.audit(self.rolled(self.OLD, SID, outcome="cleared", kind=""))
        self.assertEqual(self.facts(cwd=self.home)["rolls"], 1)
        (self.home / "state" / ".lock-session").write_text(f"{self.OTHER}\n", encoding="utf-8")
        self.assertEqual(self.facts(cwd=self.home, session=self.OTHER), {"rolls": 0})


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
            self.assertEqual(self.runs_on(path), {"model": "gpt-5.4-codex", "summaries": 0})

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
            self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second", "model": "claude-opus-5-5", "summaries": 0}, str(path))

    def test_the_copy_with_the_latest_reply_names_both_though_the_old_accounts_file_was_written_last(self):
        start = (asked(1), answered(2, "claude-sonnet-5-5"))
        for went_on_before_the_switch in ((), (asked(3), answered(4, "claude-sonnet-5-5"))):
            with self.subTest(old_copy_has_its_own_turns=bool(went_on_before_the_switch)):
                first = self.write(".claude", *start, *went_on_before_the_switch, {"type": "system", "subtype": "made-up", "timestamp": stamp(9)}, mtime=1797420000)
                second = self.write(".claude-second", *start, asked(5), answered(6, "claude-opus-5-5"), mtime=1797410000)
                for path in (first, second):
                    self.assertEqual(self.runs_on(path), {"folder": "~/.claude-second", "model": "claude-opus-5-5", "summaries": 0}, str(path))
                first.unlink()
                second.unlink()


class Watched(MadeUpHomes):
    """The files a later write of which is due another build (supervision.Homes.watch_list): the server watches them as it watches the logs."""

    def watched(self, cwd=None, registered=(), runs_on=None) -> list[str]:
        homes = builder.supervision.Homes(list(registered))
        homes.with_facts({"folder": "~/.claude"} if runs_on is None else runs_on, SID, str(cwd or self.copy), self.AT)
        return homes.watch_list()

    def files(self, record_home=None, *audit_homes) -> list[str]:
        record = [str((record_home or self.home) / "state" / "ctx" / f"{SID}.json")]
        return sorted(record + [str(home / "state" / "rollover" / "audit.log") for home in audit_homes or [self.home]])

    def test_the_record_and_the_audit_log_are_named_before_either_exists(self):
        self.assertEqual(self.watched(), self.files(), "the first write of either one is what says the session is supervised")

    def test_the_record_is_named_in_the_home_that_holds_it(self):
        mate = self.mate()
        self.gauge()  # written into the home that launched the mate, its parent
        self.assertEqual(self.watched(cwd=mate), self.files(self.home, mate, self.home))

    def test_with_no_record_yet_it_is_named_wherever_the_session_could_have_been_launched_from(self):
        mate = self.mate()
        record = lambda home: str(home / "state" / "ctx" / f"{SID}.json")
        self.assertLessEqual({record(mate), record(self.home)}, set(self.watched(cwd=mate)), "a second mate's record is written into its parent's home")
        other = self.root / "fm-homes" / "other"
        (other / "state").mkdir(parents=True)
        self.gauge(session=self.OTHER)  # a home in use records something
        self.assertNotIn(record(other), self.watched(registered=[self.home, other]), "a copy under a home was not launched by another")
        outside = self.watched(cwd=self.root / "pool" / "repo", registered=[self.home, other])
        self.assertLessEqual({record(self.home), record(other)}, set(outside), "a copy outside every home can be any registered home's")

    def test_a_copys_own_bare_state_folder_hides_none_of_the_homes_that_could_have_launched_it(self):
        copy = self.root / "pool" / "repo"
        (copy / "state").mkdir(parents=True)
        self.assertIn(str(self.home / "state" / "ctx" / f"{SID}.json"), self.watched(cwd=copy, registered=[self.home]))

    def test_a_session_no_claude_folder_names_or_no_home_is_near_has_nothing_to_watch(self):
        self.assertEqual(self.watched(runs_on={"model": "gpt-5.6-luna"}), [])
        self.assertEqual(self.watched(cwd=self.root / "elsewhere"), [])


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

    def test_a_codex_log_reaches_the_chip_and_card_as_tokens_over_its_own_window(self):
        path = self.lab.root / "codex" / f"rollout-2026-12-16T10-00-00-{SID}.jsonl"
        path.parent.mkdir()

        def add(*records: dict) -> None:
            with path.open("a", encoding="utf-8") as handle:
                handle.write("".join(json.dumps(record) + "\n" for record in records))

        def message(n: int, role: str, kind: str) -> dict:
            return {"type": "response_item", "timestamp": stamp(n), "payload": {"type": "message", "role": role, "content": [{"type": kind, "text": f"made-up {n}"}]}}

        def drawn(n: int, tokens: int, window: int | None) -> list:
            info = {"last_token_usage": {"input_tokens": tokens}, **({"model_context_window": window} if window else {})}
            add({"type": "event_msg", "timestamp": stamp(n), "payload": {"type": "token_count", "info": info}})
            built = self.same(sessions=[A, SID])
            page = json.loads(b"".join(built.payload))
            runs_on = next(session for session in page["sessions"] if session["id"] == SID)["runs_on"]
            self.assertEqual(next(each for each in built.live.conversations if each.id == SID).entry["runs_on"], runs_on)
            script = (HERE / "prototype" / "sessionchip.js").read_text(encoding="utf-8") + (
                "\nconst said = sessionChip.view({ runsOn: JSON.parse(process.argv[1]), live: true });"
                "\nconsole.log(JSON.stringify([sessionChip.parts(said, false).more, sessionChip.parts(said, true).more, said.contextText, said.contextNote]));")
            done = subprocess.run(["node", "-e", script, json.dumps(runs_on)], capture_output=True, text=True, timeout=30, check=True)
            return json.loads(done.stdout)

        add({"type": "session_meta", "timestamp": stamp(0), "payload": {"id": SID, "cwd": self.main, "source": "cli"}},
            {"type": "turn_context", "timestamp": stamp(1), "payload": {"model": "gpt-5.6-luna", "effort": "high", "cwd": self.main}},
            message(2, "user", "input_text"), message(3, "assistant", "output_text"))
        with mock.patch.object(builder, "CODEX_SESSIONS", path.parent), mock.patch.object(builder, "_CODEX_INDEX", None):
            self.assertEqual(drawn(4, 54_400, 272_000), ["high · 20%", "20%", "20% · 54k of 272k tokens", "tokens over the window its log records"])
            self.assertEqual(drawn(5, 68_000, None), ["high · 68k", "68k", "68k tokens", ""], "no window in the latest record: not the earlier one's, and none guessed")
            self.assertEqual(drawn(6, 300_000, 272_000), ["high · 300k", "300k", "300k tokens", ""], "more than the window holds")

    def test_after_a_slow_parse_another_sessions_log_is_still_not_this_conversations_input(self):
        with mock.patch.object(builder, "LOG_LIST_REUSE", 0.0):  # every look lists the logs again, as one does after a parse of over a second
            self.same()
            self.reply("claude-opus-5-5", 1, W)
            self.same(derived=[W])

    def test_what_the_supervising_home_records_is_read_by_every_build_and_rebuilds_no_conversation(self):
        self.reply("claude-sonnet-5-5", 1, W)
        state = self.lab.main / "state"

        def said(built) -> dict:
            page = json.loads(b"".join(built.payload))
            mine = next(session for session in page["sessions"] if session["id"] == W)
            entry = next(each for each in built.live.conversations if each.id == W).entry
            self.assertEqual(entry["runs_on"], mine["runs_on"])
            return {key: mine["runs_on"][key] for key in ("percent", "rolls") if key in mine["runs_on"]}

        self.assertEqual(said(self.same()), {}, "the worker's copy is under a home, but nothing there names its session")
        (state / "ctx").mkdir()
        (state / "ctx" / f"{W}.json").write_text(json.dumps({"session_id": W, "percent": 73, "input_tokens": 293_000, "ts": time.time()}), encoding="utf-8")
        self.assertEqual(said(self.same(derived=[])), {"percent": 73, "rolls": 0})
        (state / "rollover").mkdir()
        (state / "rollover" / "audit.log").write_text(f"ts=1 id=fix kind=ship outcome=restarted window=1000000 old_session={A[:-1]}9 new_session={W} handoff=/x detail=y\n", encoding="utf-8")
        self.assertEqual(said(self.same(derived=[])), {"percent": 73, "rolls": 1})

    def test_each_build_names_the_home_files_the_server_is_to_watch(self):
        self.reply("claude-sonnet-5-5", 1, W)
        state = self.lab.main / "state"
        wanted = {str(state / "ctx" / f"{W}.json"), str(state / "rollover" / "audit.log")}
        plain, kept = (self.lab.root / name / "prototype.html" for name in ("plain", "kept"))
        builder.build(self.args(out=plain))
        build_cache.write(build_cache.build(self.args(out=kept)), kept)
        said = [out.with_name("home-watch.json").read_text(encoding="utf-8") for out in (plain, kept)]
        self.assertEqual(said[0], said[1])
        self.assertEqual(json.loads(said[0])["version"], 1)
        self.assertLessEqual(wanted, set(json.loads(said[0])["files"]))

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
