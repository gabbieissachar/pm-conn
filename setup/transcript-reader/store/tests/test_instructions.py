"""Capture option 2: which version of an instruction a session was following. As given (the session's own log) and on disk (the files when the store
first saw the session), content-addressed. Made-up logs shaped like the real records; a made-up home folder with made-up instruction files."""

from __future__ import annotations

import hashlib
import json
import os
import time
import unittest
from pathlib import Path

import synth
from base import StoreCase
from rstore import config, db, forget, instructions, schema

T0 = synth.T0


def sha(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


def attachment(at: float, **body) -> dict:
    return {"type": "attachment", "uuid": synth.uid("att", int(at)), "timestamp": synth.iso(at), "attachment": body}


def shape(at: float, shape_hash: str, system: list[str], tools: list[dict]) -> dict:
    return {"type": "api-request-shape", "sessionId": "x", "shapeHash": shape_hash, "timestamp": synth.iso(at), "version": "2.1.334",
            "shape": {"system": [{"type": "text", "text": t} for t in system], "tools": tools}}


def request(at: float, shape_hash: str, model="claude-sonnet-5-5", effort="xhigh", source="repl_main_thread", max_tokens=128000) -> dict:
    return {"type": "api-request", "sessionId": "x", "id": synth.uid("rq", int(at)), "timestamp": synth.iso(at), "version": "2.1.334", "querySource": source,
            "shapeHash": shape_hash, "params": {"model": model, "betas": ["claude-code-20250219"], "max_tokens": max_tokens, "thinking": {"type": "adaptive"},
                                                "output_config": {"effort": effort}}}


GLOBAL_MD = "# global agent instructions\n\n- Use a plain dash, never the long one.\n- Mail owner: jordan.example@example.test\n"
PROJECT_MD = "# Project\n\nRead AGENTS.md.\n"
AGENTS_MD = "# Agents\n\nThe supervisor contract. Version one.\n"
TOOLS = [{"name": "Bash", "description": "Run a command", "input_schema": {"type": "object"}, "eager_input_streaming": True},
         {"name": "Read", "description": "Read a file", "input_schema": {"type": "object"}}]


def full_log(cwd="/work/alpha", at=T0, effort="xhigh", agents=AGENTS_MD) -> list[dict]:
    return [
        synth.c_owner(),
        synth.c_user("start", at, cwd=cwd),
        attachment(at + 1, type="instructions", files=[{"path": "/home/u/.claude/CLAUDE.md", "type": "User", "content": GLOBAL_MD},
                                                       {"path": f"{cwd}/CLAUDE.md", "type": "Project", "content": PROJECT_MD},
                                                       {"path": f"{cwd}/AGENTS.md", "type": "Project", "content": agents}]),
        attachment(at + 1, type="prompt_snapshot", systemPrompt=["You are an agent.", "Be brief."], reminderFold=False),
        attachment(at + 1, type="skill_listing", content="- unslop: remove AI patterns\n- loop: run on an interval", skillCount=2, isInitial=True,
                   names=["unslop", "loop"], digests=["aaaa1111", "bbbb2222"]),
        attachment(at + 1, type="mcp_instructions_delta", addedNames=["claude.ai Slack"], addedBlocks=["## claude.ai Slack\nRead before posting."], removedNames=[]),
        attachment(at + 1, type="model", identity={"modelId": "claude-sonnet-5-5"}, text="You are powered by the model named Sonnet 5.5."),
        shape(at + 2, "shape-1", ["system block one", "system block two"], TOOLS),
        request(at + 2, "shape-1", effort=effort),
        synth.c_say("ok", at + 3, cwd=cwd),
        request(at + 4, "shape-1", effort=effort),
    ]


class AsGiven(StoreCase):
    def ingest(self, n=1, records=None):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), records or full_log())
        self.ing.scan()
        return synth.sid(n)

    def items(self, session, basis="as_given"):
        return [dict(r) for r in self.conn.execute("SELECT kind, path, scope, hash, size FROM instruction_items WHERE session_id = ? AND basis = ? ORDER BY item_id", (session, basis))]

    def test_every_instruction_the_log_names_is_recorded_with_its_hash(self):
        sid = self.ingest()
        by = {(i["kind"], i["path"]): i for i in self.items(sid)}
        self.assertEqual(by[("claude_md", "/home/u/.claude/CLAUDE.md")]["scope"], "User")
        self.assertEqual(by[("claude_md", "/home/u/.claude/CLAUDE.md")]["hash"], sha(GLOBAL_MD))
        self.assertEqual(by[("claude_md", "/work/alpha/CLAUDE.md")]["scope"], "Project")
        self.assertEqual(by[("agents_md", "/work/alpha/AGENTS.md")]["hash"], sha(AGENTS_MD))
        self.assertEqual(by[("agents_md", "/work/alpha/AGENTS.md")]["size"], len(AGENTS_MD.encode()))
        self.assertIn(("system_prompt", "prompt_snapshot#0"), by)
        self.assertIn(("system_prompt", "prompt_snapshot#1"), by)
        self.assertIn(("skill_listing", "skill_listing"), by)
        self.assertIn(("mcp_instructions", "claude.ai Slack"), by)
        self.assertIn(("model_identity", "model"), by)
        listing = json.loads(self.one("SELECT meta FROM instruction_items WHERE kind = 'skill_listing'"))
        self.assertEqual((listing["count"], listing["digests"]), (2, {"unslop": "aaaa1111", "loop": "bbbb2222"}))

    def test_the_exact_wording_can_be_read_back_by_hash(self):
        self.ingest()
        self.assertEqual(self.one("SELECT text FROM v1_instruction_text WHERE hash = ?", sha(AGENTS_MD)), AGENTS_MD)
        self.assertEqual(self.one("SELECT text FROM v1_instruction_text WHERE hash = ?", sha(GLOBAL_MD)), GLOBAL_MD)  # an email is wording: kept
        row = self.conn.execute("SELECT size, kind, masked, truncated FROM v1_instruction_text WHERE hash = ?", (sha(AGENTS_MD),)).fetchone()
        self.assertEqual(tuple(row), (len(AGENTS_MD.encode()), "agents_md", 0, 0))

    def test_the_request_shape_keeps_the_system_prompt_and_every_tool_definition(self):
        sid = self.ingest()
        row = self.conn.execute("SELECT * FROM request_shapes WHERE shape_hash = 'shape-1'").fetchone()
        self.assertEqual(row["tool_count"], 2)
        system = json.loads(row["system_hashes"])
        self.assertEqual([self.one("SELECT text FROM blobs WHERE hash = ?", h) for h in system], ["system block one", "system block two"])
        tools = dict(json.loads(row["tools"]))
        definition = json.loads(self.one("SELECT text FROM blobs WHERE hash = ?", tools["Bash"]))
        self.assertEqual(definition, {"name": "Bash", "description": "Run a command", "input_schema": {"type": "object"}})
        config = self.conn.execute("SELECT * FROM v1_request_configs WHERE session_id = ?", (sid,)).fetchone()
        self.assertEqual((config["model"], config["effort"], config["version"], config["query_source"], config["tool_count"]),
                         ("claude-sonnet-5-5", "xhigh", "2.1.334", "repl_main_thread", 2))
        self.assertEqual(json.loads(config["params"])["max_tokens"], 128000)

    def test_a_request_setting_is_stored_when_it_changes_not_on_every_request(self):
        records = full_log()
        records += [request(T0 + 10, "shape-1"), request(T0 + 11, "shape-1", effort="low"), request(T0 + 12, "shape-1", effort="low"),
                    request(T0 + 13, "shape-1", source="compact"), request(T0 + 14, "shape-1", source="compact"), request(T0 + 15, "shape-1", effort="xhigh")]
        sid = self.ingest(records=records)
        rows = [(r["query_source"], r["effort"]) for r in self.conn.execute("SELECT * FROM request_configs WHERE session_id = ? ORDER BY at, offset", (sid,))]
        self.assertEqual(rows, [("repl_main_thread", "xhigh"), ("repl_main_thread", "low"), ("compact", "xhigh"), ("repl_main_thread", "xhigh")])

    def test_the_same_instructions_seen_again_are_not_recorded_twice_and_a_new_version_is_a_new_row(self):
        sid = self.ingest()
        before = self.one("SELECT COUNT(*) FROM instruction_items")
        synth.append_jsonl(synth.claude_path(self.home, sid), [attachment(T0 + 50, type="instructions", files=[{"path": "/work/alpha/AGENTS.md", "type": "Project", "content": AGENTS_MD}])])
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), before)
        changed = AGENTS_MD.replace("Version one", "Version two")
        synth.append_jsonl(synth.claude_path(self.home, sid), [attachment(T0 + 60, type="instructions", files=[{"path": "/work/alpha/AGENTS.md", "type": "Project", "content": changed}])])
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), before + 1)
        hashes = [r[0] for r in self.conn.execute("SELECT hash FROM instruction_items WHERE path = '/work/alpha/AGENTS.md' ORDER BY item_id")]
        self.assertEqual(hashes, [sha(AGENTS_MD), sha(changed)])  # which wording the agent had, and when it changed

    def test_two_sessions_with_the_same_file_share_one_blob_and_a_different_wording_is_another(self):
        a = self.ingest(1)
        b = self.ingest(2, full_log(at=T0 + 100))
        c = self.ingest(3, full_log(at=T0 + 200, agents=AGENTS_MD + "More.\n"))
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(AGENTS_MD)), 1)
        users = [r[0] for r in self.conn.execute("SELECT session_id FROM instruction_items WHERE hash = ? ORDER BY session_id", (sha(AGENTS_MD),))]
        self.assertEqual(users, [a, b])
        self.assertEqual(self.one("SELECT session_id FROM instruction_items WHERE hash = ?", sha(AGENTS_MD + "More.\n")), c)

    def test_codex_records_what_the_model_was_given_too(self):
        sid = synth.sid(5)
        records = synth.codex_conversation(sid)
        records[0]["payload"]["base_instructions"] = {"text": "You are a coding agent."}
        records.insert(1, {"timestamp": synth.iso(T0 + 1), "type": "world_state", "payload": {"full": True, "state": {
            "agents_md": {"directory": "/work/alpha", "text": "# Codex agents\nrules"}, "collaboration_mode": {"mode": "default", "instructions": "Work together."},
            "model": {"model": "gpt", "instructions": "Be precise."}, "permissions": {"instructions": "Ask first."}}}})
        records.insert(2, {"timestamp": synth.iso(T0 + 2), "type": "turn_context", "payload": {"model": "gpt-5", "effort": "high", "approval_policy": "never", "sandbox_policy": {"type": "read-only"}}})
        records.insert(3, {"timestamp": synth.iso(T0 + 3), "type": "turn_context", "payload": {"model": "gpt-5", "effort": "high", "approval_policy": "never", "sandbox_policy": {"type": "read-only"}}})
        synth.write_jsonl(synth.codex_path(self.home, sid), records)
        self.ing.scan()
        kinds = {(i["kind"], i["path"]) for i in self.items(sid)}
        self.assertEqual(kinds, {("base_instructions", "session_meta"), ("agents_md", "/work/alpha"), ("developer_instructions", "collaboration_mode"),
                                 ("developer_instructions", "model"), ("developer_instructions", "permissions")})
        configs = [dict(r) for r in self.conn.execute("SELECT model, effort, params FROM request_configs WHERE session_id = ?", (sid,))]
        self.assertEqual(len(configs), 1)  # the same settings twice: one row
        self.assertEqual((configs[0]["model"], configs[0]["effort"], json.loads(configs[0]["params"])["sandbox"]), ("gpt-5", "high", "read-only"))

    def test_a_malformed_instruction_record_is_skipped_and_the_log_is_still_ingested(self):
        records = full_log()
        records.insert(3, attachment(T0 + 1, type="instructions", files="not a list"))
        records.insert(4, {"type": "api-request-shape", "shapeHash": 7, "shape": {"system": "oops"}})
        records.insert(5, {"type": "api-request", "params": {"output_config": "nope"}, "shapeHash": None})
        sid = self.ingest(records=records)
        self.assertEqual(self.one("SELECT turn_count FROM sessions WHERE session_id = ?", sid), 1)
        self.assertGreater(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = ?", sid), 0)

    def test_a_failing_capture_source_never_stops_the_ingest(self):
        original = instructions.Recorder.store

        def boom(*args, **kwargs):
            raise RuntimeError("the capture source broke")
        instructions.Recorder.store = boom
        self.addCleanup(lambda: setattr(instructions.Recorder, "store", original))
        sid = self.ingest()
        self.assertEqual(self.one("SELECT turn_count FROM sessions WHERE session_id = ?", sid), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE session_id = ?", sid) > 0, True)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'instructions:RuntimeError'"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), 0)

    def test_the_counters_of_ignored_records_are_what_they_were(self):
        self.ingest()
        counters = {r["key"]: r["count"] for r in self.conn.execute("SELECT key, count FROM counters WHERE name = 'ignored_record'")}
        for key in ("claude:attachment/instructions", "claude:attachment/prompt_snapshot", "claude:attachment/skill_listing", "claude:attachment/model"):
            self.assertEqual(counters.get(key), 1, key)  # still counted as ignored: they make no event row, and a capture source reads them on the side
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE kind = 'attachment'"), 0)


class OnDisk(StoreCase):
    """The files a new session could load, as they are when the store first sees it."""

    def setUp(self):
        super().setUp()
        self.claude = self.home / ".claude"
        self.project = self.home / "work" / "proj" / "sub"
        self.project.mkdir(parents=True)
        (self.claude / "skills" / "unslop").mkdir(parents=True)
        (self.claude / "CLAUDE.md").write_text(GLOBAL_MD)
        (self.claude / "skills" / "unslop" / "SKILL.md").write_text("# unslop\nremove patterns\n")
        (self.home / "work" / "proj" / "AGENTS.md").write_text(AGENTS_MD)
        (self.project / "CLAUDE.md").write_text(PROJECT_MD)
        (self.project / ".agents" / "skills" / "loop").mkdir(parents=True)
        (self.project / ".agents" / "skills" / "loop" / "SKILL.md").write_text("# loop\nrun on an interval\n")
        (self.project / ".claude").mkdir()
        os.symlink(self.project / ".agents" / "skills", self.project / ".claude" / "skills")  # the Firstmate layout: one folder, two names
        self.cwd = str(self.project)

    def session(self, n, at=None, cwd=None):
        at = at if at is not None else time.time() - 30
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), [synth.c_owner(), synth.c_user("hi", at, cwd=cwd or self.cwd), synth.c_say("ok", at + 1, cwd=cwd or self.cwd)])
        self.ing.scan()
        return synth.sid(n)

    def disk(self, sid):
        return {(r["kind"], r["path"]): dict(r) for r in self.conn.execute("SELECT kind, path, scope, hash, size, session_age_s FROM instruction_items WHERE session_id = ? AND basis = 'disk'", (sid,))}

    def test_a_fresh_session_gets_path_hash_and_size_of_every_file_it_could_load(self):
        sid = self.session(1)
        found = self.disk(sid)
        self.assertEqual(found[("claude_md", str(self.claude / "CLAUDE.md"))]["hash"], sha(GLOBAL_MD))
        self.assertEqual(found[("claude_md", str(self.claude / "CLAUDE.md"))]["scope"], "user")
        self.assertEqual(found[("agents_md", str(self.home / "work" / "proj" / "AGENTS.md"))]["size"], len(AGENTS_MD.encode()))
        self.assertEqual(found[("claude_md", str(self.project / "CLAUDE.md"))]["scope"], "project")
        self.assertIn(("skill", str(self.claude / "skills" / "unslop" / "SKILL.md")), found)
        skills = [k for k in found if k[0] == "skill" and "loop" in k[1]]
        self.assertEqual(len(skills), 1)  # .claude/skills is a link to .agents/skills: the file is recorded once
        self.assertLess(max(v["session_age_s"] for v in found.values()), 120)

    def test_the_text_can_be_read_back_by_the_hash(self):
        sid = self.session(1)
        for (kind, path), row in self.disk(sid).items():
            self.assertEqual(self.one("SELECT text FROM blobs WHERE hash = ?", row["hash"]), Path(path).read_text(), path)

    def test_a_changed_file_is_a_new_version_for_the_next_session_and_the_old_wording_stays(self):
        a = self.session(1)
        (self.home / "work" / "proj" / "AGENTS.md").write_text(AGENTS_MD.replace("one", "two"))
        b = self.session(2)
        path = ("agents_md", str(self.home / "work" / "proj" / "AGENTS.md"))
        self.assertEqual(self.disk(a)[path]["hash"], sha(AGENTS_MD))
        self.assertEqual(self.disk(b)[path]["hash"], sha(AGENTS_MD.replace("one", "two")))
        self.assertEqual(self.one("SELECT text FROM blobs WHERE hash = ?", sha(AGENTS_MD)), AGENTS_MD)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE kind = 'agents_md'"), 2)

    def test_a_session_first_seen_long_after_it_began_gets_no_disk_rows_because_the_files_may_have_changed(self):
        sid = self.session(1, at=time.time() - 86400)
        self.assertEqual(self.disk(sid), {})
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'instruction_disk_late'"), 1)

    def test_a_sub_agent_gets_none_its_parent_has_them(self):
        parent = self.session(1)
        sub = synth.claude_path(self.home, synth.sid(1)).parent / parent / "subagents" / "agent-sub1.jsonl"
        synth.write_jsonl(sub, [synth.c_user("sub", time.time() - 20, cwd=self.cwd), synth.c_say("done", time.time() - 19, cwd=self.cwd)])
        self.ing.scan()
        child = "agent-sub1"
        self.assertEqual(self.one("SELECT kind FROM sessions WHERE session_id = ?", child), "subagent")
        self.assertEqual(self.disk(child), {})
        self.assertGreater(len(self.disk(parent)), 0)

    def test_other_harnesses_get_their_own_files(self):
        codex = self.home / ".codex"
        codex.mkdir()
        (codex / "AGENTS.md").write_text("# codex global\n")
        sid = synth.sid(7)
        synth.write_jsonl(synth.codex_path(self.home, sid), synth.codex_conversation(sid, base=time.time() - 30, cwd=self.cwd))
        self.ing.scan()
        rows = {(r["kind"], r["path"]) for r in self.conn.execute("SELECT kind, path FROM instruction_items WHERE session_id = ? AND basis = 'disk'", (sid,))}
        self.assertIn(("agents_md", str(codex / "AGENTS.md")), rows)

    def test_reading_the_files_changes_nothing_on_disk(self):
        before = {str(p): (p.stat().st_mtime_ns, p.stat().st_size) for p in self.home.rglob("*") if p.is_file() and ".claude/projects" not in str(p)}
        self.session(1)
        after = {str(p): (p.stat().st_mtime_ns, p.stat().st_size) for p in self.home.rglob("*") if str(p) in before}
        self.assertEqual(before, after)


class Backfill(StoreCase):
    def test_a_log_read_before_the_source_existed_is_read_again_from_its_start_and_only_once(self):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), full_log())
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(2)), full_log(at=T0 + 500, agents=AGENTS_MD + "x\n"))
        self.ing.scan()
        full = self.one("SELECT COUNT(*) FROM instruction_items")
        self.conn.execute("DELETE FROM instruction_items")
        self.conn.execute("DELETE FROM request_configs")
        self.conn.execute("DELETE FROM capture_progress")  # what a store ingested before this existed looks like
        result = instructions.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((result["sources"], result["remaining"]), (1, 1))
        result = instructions.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["remaining"]), (1, 0))
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), full)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_configs"), 2)
        again = instructions.backfill(self.conn, self.settings)
        self.assertEqual((again["sources"], again["items"]), (0, 0))

    def test_a_backfill_that_overlaps_what_the_ingest_already_read_adds_nothing_twice(self):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), full_log())
        self.ing.scan()
        before = (self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM request_configs"), self.one("SELECT COUNT(*) FROM blobs"))
        self.conn.execute("DELETE FROM capture_progress")
        instructions.backfill(self.conn, self.settings)
        self.assertEqual((self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM request_configs"), self.one("SELECT COUNT(*) FROM blobs")), before)

    def test_a_time_budget_stops_the_backfill_after_the_source_in_hand(self):
        for n in range(1, 5):
            synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), full_log(at=T0 + n * 100))
        self.ing.scan()
        self.conn.execute("DELETE FROM capture_progress")
        result = instructions.backfill(self.conn, self.settings, budget_s=0.0)
        self.assertEqual(result["sources"], 1)
        self.assertEqual(result["remaining"], 3)

    def test_the_byte_search_finds_the_lines_a_parse_would(self):
        path = synth.claude_path(self.home, synth.sid(1))
        synth.write_jsonl(path, full_log())
        kinds = sorted((r.get("attachment") or {}).get("type") or r["type"] for _, r in instructions.interesting_lines(path, "claude"))
        self.assertEqual(kinds, ["api-request", "api-request", "api-request-shape", "instructions", "mcp_instructions_delta", "model", "prompt_snapshot", "skill_listing"])


class InTheDaemonAndCli(StoreCase):
    def test_a_tick_backfills_a_little_then_goes_quiet_and_a_failing_backfill_is_counted(self):
        from rstore import daemon
        for n in range(1, 4):
            synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), full_log(at=T0 + n * 100))
        self.ing.scan()
        self.conn.execute("DELETE FROM capture_progress")
        self.conn.execute("DELETE FROM instruction_items")
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=1000.0, hot_scan_seconds=1e9, sweep_seconds=1e9)
        clock = [T0 + 10_000.0]
        d = daemon.Daemon(config.paths(self.root), settings, self.home, subscribe=False, clock=lambda: clock[0])
        self.addCleanup(d.conn.close)
        stats = d.tick()
        self.assertEqual(stats["backfill"]["sources"], 3)
        self.assertGreater(d.conn.execute("SELECT COUNT(*) FROM instruction_items").fetchone()[0], 0)
        clock[0] += 1
        self.assertEqual(d.tick()["backfill"]["sources"], 0)  # nothing left: it now waits ten minutes before looking again
        clock[0] += 5
        self.assertNotIn("backfill", d.tick())
        clock[0] += 700
        self.assertIn("backfill", d.tick())

        def boom(*_a, **_k):
            raise RuntimeError("backfill broke")
        d.settings.capture_backfill_ms_per_tick = 1000.0
        d.backfill_idle_until = 0.0
        original = instructions.backfill
        instructions.backfill = boom
        self.addCleanup(lambda: setattr(instructions, "backfill", original))
        self.assertEqual(d.tick()["backfill"], {"error": "RuntimeError"})
        self.assertEqual(d.conn.execute("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'instructions_backfill:RuntimeError'").fetchone()[0], 1)

    def test_the_command_line_shows_what_a_session_was_given_and_prints_a_text_by_hash(self):
        import subprocess, sys
        sid = synth.sid(1)
        synth.write_jsonl(synth.claude_path(self.home, sid), full_log())
        self.ing.scan()
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        run = lambda *a: subprocess.run([sys.executable, str(Path(__file__).resolve().parent.parent / "reader_store.py"), *a], capture_output=True, text=True, env=env, timeout=60)  # noqa: E731
        shown = run("instructions", "show", sid)
        self.assertEqual(shown.returncode, 0, shown.stderr)
        body = json.loads(shown.stdout)
        self.assertTrue(any(i["kind"] == "agents_md" and i["hash"] == sha(AGENTS_MD)[:12] for i in body["items"]))
        self.assertEqual(body["requests"][0]["model"], "claude-sonnet-5-5")
        text = run("instructions", "text", sha(AGENTS_MD)[:16])
        self.assertEqual((text.returncode, text.stdout), (0, AGENTS_MD))
        self.assertEqual(run("instructions", "text", "ffff").returncode, 2)
        status = run("status")
        self.assertEqual(json.loads(status.stdout)["additive_level"], schema.additive_level(self.conn))


class Contract(StoreCase):
    def test_an_ingest_that_rolls_back_leaves_no_item_without_its_text_and_no_lost_setting_change(self):
        rec = instructions.Recorder(self.conn)
        item = instructions.Item("claude_md", "/x/CLAUDE.md", "Use plain words.\n", "Project", 10, 1.0)
        first = instructions.Config(at=1.0, offset=1, model="m-1", effort="high", query_source="main")
        later = instructions.Config(at=2.0, offset=2, model="m-1", effort="high", query_source="main")
        try:
            with db.transaction(self.conn):
                rec.store("session-a", 1, [item, first], 1.0)
                raise RuntimeError("the file's ingest fails later")
        except RuntimeError:
            pass
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs"), 0)
        with db.transaction(self.conn):
            rec.store("session-a", 1, [first], 1.5)  # the same session again: its first setting was rolled back with the rest
            rec.store("session-b", 2, [item], 2.0)
            rec.store("session-a", 1, [later], 2.0)  # no change from the one before: nothing new
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = 'session-b'"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(item.text)), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_configs WHERE session_id = 'session-a'"), 1)

    def test_a_text_removed_by_forget_is_stored_again_for_the_next_item_that_has_it(self):
        rec = instructions.Recorder(self.conn)
        item = instructions.Item("claude_md", "/x/CLAUDE.md", "Use plain words.\n", "Project", 10, 1.0)
        with db.transaction(self.conn):
            rec.store("session-a", 1, [item], 1.0)
            self.conn.execute("DELETE FROM blobs")  # what a `forget` of the only session that had it does
        with db.transaction(self.conn):
            rec.store("session-b", 2, [item], 2.0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(item.text)), 1)

    def test_new_views_and_level(self):
        self.assertGreaterEqual(schema.additive_level(self.conn), 2)
        for view in ("v1_instruction_items", "v1_instruction_text", "v1_request_shapes", "v1_request_configs"):
            self.conn.execute(f"SELECT * FROM {view} LIMIT 1")
        self.assertEqual(schema.version_of(self.conn), 1)

    def test_forget_removes_a_sessions_rows_and_the_texts_nobody_else_uses(self):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), full_log())
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(2)), full_log(at=T0 + 500, agents=AGENTS_MD + "only in two\n"))
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(AGENTS_MD + "only in two\n")), 1)
        forget.forget(self.conn, synth.sid(2), vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = ?", synth.sid(2)), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_configs WHERE session_id = ?", synth.sid(2)), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(AGENTS_MD + "only in two\n")), 0)  # nobody else had it
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs WHERE hash = ?", sha(AGENTS_MD)), 1)  # session one still does
        self.assertGreater(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = ?", synth.sid(1)), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM request_shapes"), 1)


if __name__ == "__main__":
    unittest.main()
