"""Capture option 3: the local OpenTelemetry receiver and its ingest, against recorded fixtures.

The two fixtures were recorded from real one-shot runs (Claude Code 2.1.335 with `claude -p`, Codex 0.170.0 with `codex exec`) whose telemetry settings were
passed for that one run only, to a recording server on a free port; no settings file was touched. Every identifier in them was replaced with a made-up one
and the startup noise was cut to one event of each kind (tests/fixtures/otel/). Nothing here posts to anything but a loopback port of its own."""

from __future__ import annotations

import gzip
import json
import os
import socket
import stat
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

import synth
from base import StoreCase
from rstore import capture, config, daemon, forget, schema, telemetry

FIXTURES = Path(__file__).resolve().parent / "fixtures" / "otel"
CLAUDE = json.loads((FIXTURES / "claude_code_one_prompt_one_tool.json").read_text())
CODEX = json.loads((FIXTURES / "codex_exec_one_prompt_denied_tool.json").read_text())
CLAUDE_SESSION = "5e5510a1-0000-4000-8000-000000000081"
CODEX_SESSION = "5e5510a1-0000-4000-8000-000000000082"


def post(port: int, path: str, body: bytes, content_type: str = "application/json", headers: dict | None = None):
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=body, method="POST", headers={"Content-Type": content_type, **(headers or {})})
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        try:
            return error.code, error.read()
        finally:
            error.close()


def with_events(bodies) -> dict:
    """The first recorded batch that holds an event worth keeping (the first batch of a Claude Code run is all startup noise)."""
    return next(body for body in bodies if telemetry.normalize_logs(body))


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def one_event_body(name="claude_code.api_request", session="s-1", **attrs) -> dict:
    def value(v):
        return {"boolValue": v} if isinstance(v, bool) else {"intValue": str(v)} if isinstance(v, int) else {"doubleValue": v} if isinstance(v, float) else {"stringValue": str(v)}
    allattrs = {"event.name": name, "session.id": session, "event.sequence": 1, **attrs}
    return {"resourceLogs": [{"resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "claude-code"}}]},
                              "scopeLogs": [{"logRecords": [{"timeUnixNano": "1796261361000000000", "attributes": [{"key": k, "value": value(v)} for k, v in allattrs.items()]}]}]}]}


class Normalizing(unittest.TestCase):
    def events(self, bodies):
        dropped: dict = {}
        out = [e for body in bodies for e in telemetry.normalize_logs(body, dropped=dropped)]
        return out, dropped

    def test_claude_code_events_become_flat_rows_with_the_numbers_a_reader_wants(self):
        events, dropped = self.events(CLAUDE)
        by = {}
        for e in events:
            by.setdefault(e["name"], []).append(e)
        self.assertEqual(set(by), {"hook_execution_complete", "user_prompt", "tool_decision", "api_request", "tool_result", "assistant_response"})
        self.assertTrue(all(e["source"] == "claude_code" and e["session_id"] == CLAUDE_SESSION for e in events))
        first, second = by["api_request"]
        self.assertEqual((first["model"], first["input_tokens"], first["output_tokens"], first["duration_ms"]), ("claude-haiku-5-5", 2, 85, 1386.0))
        self.assertAlmostEqual(first["cost_usd"], 0.01126211)
        self.assertEqual(first["sequence"], 59)
        decision = by["tool_decision"][0]
        self.assertEqual((decision["tool_name"], decision["decision"], decision["tool_use_id"].startswith("toolu_")), ("Bash", "accept", True))
        result = by["tool_result"][0]
        self.assertEqual((result["tool_name"], result["success"], result["duration_ms"], result["tool_use_id"]), ("Bash", 1, 743.0, decision["tool_use_id"]))
        self.assertIn("recorded-fixture", result["attrs"]["tool_parameters"])  # OTEL_LOG_TOOL_DETAILS was on for the recording
        self.assertEqual(by["user_prompt"][0]["attrs"]["prompt"], "<REDACTED>")  # prompts are off unless the harness's option turns them on
        self.assertEqual(sorted(e["at"] for e in events), [e["at"] for e in events])

    def test_startup_noise_is_left_out_and_counted_by_name(self):
        _, dropped = self.events(CLAUDE)
        self.assertEqual(dropped, {"managed_settings_resolved": 1, "hook_execution_start": 1, "hook_registered": 1, "plugin_loaded": 1, "mcp_server_connection": 1})
        _, dropped = self.events(CODEX)
        self.assertEqual(dropped, {"startup_phase": 1, "websocket_connect": 1, "websocket_request": 1, "turn_ttft": 1})

    def test_codex_events_use_the_conversation_id_the_timestamp_it_observed_and_its_own_token_names(self):
        events, _ = self.events(CODEX)
        self.assertTrue(all(e["source"] == "codex" for e in events))
        sse = [e for e in events if e["name"] == "sse_event"]
        self.assertEqual([(e["input_tokens"], e["output_tokens"]) for e in sse], [(2, 0), (28958, 170), (29197, 161), (29402, 213)])
        self.assertEqual(sum(e["output_tokens"] for e in sse), 0 + 170 + 161 + 213)
        self.assertEqual(sse[1]["cache_read_tokens"], 0)
        self.assertEqual(sse[2]["cache_read_tokens"], 28928)
        self.assertTrue(all(e["at"] and e["at"] > 1.7e9 for e in events))  # `timeUnixNano` is "0" in Codex's records: the observed time is used
        results = [e for e in events if e["name"] == "tool_result"]
        self.assertEqual([e["success"] for e in results], [0, 0, 0, 0])
        self.assertIn("approval request failed", results[0]["attrs"]["output"])
        self.assertEqual(results[0]["tool_use_id"].startswith("exec-"), True)
        self.assertEqual([e["decision"] for e in events if e["name"] == "tool_decision"], ["denied", "denied"])
        self.assertEqual({e["attrs"]["prompt"] for e in events if e["name"] == "user_prompt"}, {"[REDACTED]"})
        self.assertTrue(any(e["name"] == "api_request" and e["session_id"] == "" for e in events))  # some Codex events name no conversation

    def test_the_users_email_and_id_are_dropped_everywhere(self):
        for bodies in (CLAUDE, CODEX):
            events, _ = self.events(bodies)
            text = json.dumps(events)
            self.assertNotIn("someone@example.org", text)
            self.assertNotIn("user.email", text)
            self.assertNotIn("user.id", text)

    def test_an_email_in_a_prompt_or_a_tool_parameter_is_masked_and_a_long_attribute_is_cut(self):
        body = one_event_body("claude_code.user_prompt", prompt="please mail jordan.example@example.test about it", tool_parameters='{"cmd":"echo a.b@example.org"}',
                              response="x " * 5000)
        (event,) = telemetry.normalize_logs(body, attr_cap=500)
        self.assertNotIn("jordan.example", json.dumps(event))
        self.assertNotIn("a.b@example.org", json.dumps(event))
        self.assertIn("[masked:email]", event["attrs"]["prompt"])
        self.assertLess(len(event["attrs"]["response"]), 600)
        self.assertEqual(event["masked"].get("email"), 2)

    def test_token_counts_in_the_attributes_keep_their_numbers(self):
        events, _ = self.events(CLAUDE)
        api = next(e for e in events if e["name"] == "api_request")
        counts = {k: api["attrs"][k] for k in ("input_tokens", "output_tokens", "cache_read_tokens", "cache_creation_tokens", "cache_creation_5m_tokens", "cache_creation_1h_tokens")}
        self.assertEqual(counts, {"input_tokens": 2, "output_tokens": 85, "cache_read_tokens": 12441, "cache_creation_tokens": 55475,
                                  "cache_creation_5m_tokens": 0, "cache_creation_1h_tokens": 55475})
        self.assertEqual(api["masked"], {})
        events, _ = self.events(CODEX)
        sse = next(e for e in events if e["name"] == "sse_event")
        self.assertEqual([str(sse["attrs"][k]) for k in ("input_token_count", "reasoning_token_count", "tool_token_count", "cache_write_token_count")], ["2", "0", "2", "0"])
        self.assertNotIn("[masked", json.dumps([e["attrs"] for e in events if e["name"] in ("api_request", "sse_event")]))

    def test_a_quoted_secret_inside_tool_parameters_is_masked_as_a_value_and_the_text_still_parses(self):
        value = "aaaabbbb1111"
        params = json.dumps({"command": 'export MY_API_TOKEN="%s" && run' % value})
        (event,) = telemetry.normalize_logs(one_event_body("claude_code.tool_result", tool_name="Bash", tool_parameters=params))
        self.assertNotIn(value, json.dumps(event))
        self.assertEqual(json.loads(event["attrs"]["tool_parameters"])["command"], 'export MY_API_TOKEN="[masked:secret]" && run')
        self.assertEqual(event["masked"], {"secret": 1})

    def test_a_secret_named_attribute_is_masked_whole_and_a_count_named_one_is_not(self):
        (event,) = telemetry.normalize_logs(one_event_body("claude_code.api_request", access_token="aaaabbbb1111", max_tokens=32000, token_type="Bearer"))
        self.assertEqual((event["attrs"]["access_token"], event["attrs"]["max_tokens"], event["attrs"]["token_type"]), ("[masked:secret]", 32000, "Bearer"))

    def test_typed_values_numbers_given_as_text_and_the_other_otlp_value_kinds(self):
        body = one_event_body("claude_code.api_request", input_tokens="7", cost_usd="0.5", success="true", model="m", duration_ms=12)
        (event,) = telemetry.normalize_logs(body)
        self.assertEqual((event["input_tokens"], event["cost_usd"], event["success"], event["duration_ms"]), (7, 0.5, 1, 12.0))
        body["resourceLogs"][0]["scopeLogs"][0]["logRecords"][0]["attributes"].append(
            {"key": "list", "value": {"arrayValue": {"values": [{"stringValue": "a"}, {"intValue": "2"}]}}})
        body["resourceLogs"][0]["scopeLogs"][0]["logRecords"][0]["attributes"].append(
            {"key": "map", "value": {"kvlistValue": {"values": [{"key": "k", "value": {"boolValue": True}}]}}})
        (event,) = telemetry.normalize_logs(body)
        self.assertEqual((event["attrs"]["list"], event["attrs"]["map"]), (["a", 2], {"k": True}))

    def test_garbage_in_an_export_is_skipped_not_raised(self):
        events = telemetry.normalize_logs({"resourceLogs": ["x", {"scopeLogs": [None, {"logRecords": ["y", {"attributes": "z"}]}]}]})
        self.assertEqual([e["name"] for e in events], ["log"])  # a record with no attributes is an event with no name (`log`); the strings around it are skipped
        self.assertEqual(telemetry.normalize_logs({}), [])


class Receiving(StoreCase):
    def setUp(self):
        super().setUp()
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)
        self.port = self.receiver.port

    def ingest(self):
        return telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())

    def test_the_two_recorded_runs_go_in_through_http_and_come_out_as_rows(self):
        for body in CLAUDE + CODEX:
            self.assertEqual(post(self.port, "/v1/logs", json.dumps(body).encode())[0], 200)
        result = self.ingest()
        self.assertEqual(result["events"], 9 + 14)
        sessions = {(r["source"], r["session_id"]): dict(r) for r in self.conn.execute("SELECT * FROM v1_telemetry_sessions")}
        claude = sessions[("claude_code", CLAUDE_SESSION)]
        self.assertEqual((claude["api_requests"], claude["prompts"], claude["tool_results"], claude["tool_decisions"]), (2, 1, 1, 1))
        self.assertEqual((claude["input_tokens"], claude["output_tokens"]), (4, 160))
        self.assertAlmostEqual(claude["cost_usd"], 0.01126211 + 0.00152666)
        codex = sessions[("codex", CODEX_SESSION)]
        self.assertEqual((codex["tool_results"], codex["tool_decisions"], codex["output_tokens"]), (4, 2, 544))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'telemetry_dropped' AND key = 'hook_registered'"), 1)

    def test_a_second_read_and_a_resent_batch_add_no_rows(self):
        body = json.dumps(with_events(CLAUDE)).encode()
        post(self.port, "/v1/logs", body)
        self.assertGreater(self.ingest()["events"], 0)
        before = self.one("SELECT COUNT(*) FROM telemetry_events")
        self.assertEqual(self.ingest()["lines"], 0)
        post(self.port, "/v1/logs", body)  # a harness that did not hear our 200 sends the batch again
        self.assertEqual(self.ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), before)

    def test_the_spool_is_owner_only_and_a_partial_last_line_waits_for_its_newline(self):
        post(self.port, "/v1/logs", json.dumps(with_events(CLAUDE)).encode())
        folder = self.root / "otel-spool"
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        (spool_file,) = list(folder.glob("*.jsonl"))
        self.assertEqual(stat.S_IMODE(spool_file.stat().st_mode), 0o600)
        self.ingest()
        before = self.one("SELECT COUNT(*) FROM telemetry_events")
        with open(spool_file, "ab") as handle:
            handle.write(b'{"v":1,"received_at":1,"events":[{"source":"codex","name":"x","session_id":"half"')
        self.assertEqual(self.ingest()["lines"], 0)
        with open(spool_file, "ab") as handle:
            handle.write(b',"attrs":{}}]}\n')
        self.assertEqual(self.ingest()["events"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), before + 1)

    def test_a_bad_spool_line_is_counted_and_the_lines_after_it_are_still_read(self):
        folder = self.root / "otel-spool"
        folder.mkdir(exist_ok=True)
        (folder / "20260101.jsonl").write_text('not json\n{"v":1,"events":"oops"}\n' + json.dumps({"v": 1, "received_at": 5, "events": [{"source": "codex", "name": "ok", "session_id": "s", "at": 5, "attrs": {}}]}) + "\n")
        result = self.ingest()
        self.assertEqual((result["bad"], result["events"]), (2, 1))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_bad_line'"), 2)

    def test_the_things_the_endpoint_refuses_say_why(self):
        status, body = post(self.port, "/v1/logs", b"\x0a\x00", "application/x-protobuf")
        self.assertEqual(status, 415)
        self.assertIn("http/json", json.loads(body)["error"])
        self.assertEqual(post(self.port, "/v1/logs", b"{not json")[0], 400)
        self.assertEqual(post(self.port, "/v1/elsewhere", b"{}")[0], 404)
        self.assertEqual(post(self.port, "/v1/logs", b"x" * 300_000)[0], 413)
        self.assertEqual(post(self.port, "/v1/logs", b"not gzip", headers={"Content-Encoding": "gzip"})[0], 400)
        self.assertFalse(list((self.root / "otel-spool").glob("*.jsonl")))  # nothing refused reached the spool

    def test_metrics_and_traces_are_acknowledged_and_dropped_and_gzip_is_read(self):
        self.assertEqual(post(self.port, "/v1/metrics", b'{"resourceMetrics":[]}')[0], 200)
        self.assertEqual(post(self.port, "/v1/traces", b'{"resourceSpans":[]}')[0], 200)
        self.assertEqual((self.receiver.counts["metrics_dropped"], self.receiver.counts["traces_dropped"]), (1, 1))
        self.assertEqual(post(self.port, "/v1/logs", gzip.compress(json.dumps(CLAUDE[1]).encode()), headers={"Content-Encoding": "gzip"})[0], 200)
        self.assertGreater(self.ingest()["events"], 0)

    def test_the_receiver_listens_on_loopback_only_and_the_setting_refuses_any_other_address(self):
        self.assertEqual(self.receiver.server.server_address[0], "127.0.0.1")
        with self.assertRaises(ValueError):
            config.Settings(otel_host="0.0.0.0").validate()
        with self.assertRaises(ValueError):
            config.Settings(otel_port=70000).validate()

    def test_telemetry_joins_the_log_by_session_and_by_tool_call(self):
        tool_use_id = next(e["tool_use_id"] for body in CLAUDE for e in telemetry.normalize_logs(body) if e["name"] == "tool_result")
        synth.write_jsonl(synth.claude_path(self.home, CLAUDE_SESSION),
                          [synth.c_owner(), synth.c_user("run it", synth.T0), synth.c_tool("Bash", {"command": "echo recorded-fixture"}, synth.T0 + 1, tool_use_id),
                           synth.c_result(tool_use_id, "recorded-fixture\n", synth.T0 + 2), synth.c_say("done", synth.T0 + 3)])
        self.ing.scan()
        for body in CLAUDE:
            post(self.port, "/v1/logs", json.dumps(body).encode())
        self.ingest()
        row = self.conn.execute("SELECT t.tool_name, t.success, e.tool_name AS log_tool, s.harness FROM telemetry_events t JOIN events e ON e.session_id = t.session_id AND e.tool_use_id = t.tool_use_id "
                                "JOIN sessions s ON s.session_id = t.session_id WHERE t.event_name = 'tool_result'").fetchone()
        self.assertEqual((row["tool_name"], row["success"], row["log_tool"], row["harness"]), ("Bash", 1, "Bash", "claude"))

    def test_forget_removes_a_sessions_telemetry(self):
        synth.write_jsonl(synth.claude_path(self.home, CLAUDE_SESSION), [synth.c_owner(), synth.c_user("x", synth.T0), synth.c_say("y", synth.T0 + 1)])
        self.ing.scan()
        for body in CLAUDE:
            post(self.port, "/v1/logs", json.dumps(body).encode())
        self.ingest()
        self.assertGreater(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = ?", CLAUDE_SESSION), 0)
        forget.forget(self.conn, CLAUDE_SESSION, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = ?", CLAUDE_SESSION), 0)


class Retention(StoreCase):
    def test_rows_older_than_the_setting_are_purged_and_zero_keeps_everything(self):
        now = 1_800_000_000.0
        telemetry.insert_events(self.conn, [{"source": "codex", "name": "old", "session_id": "a", "at": now - 400 * 86400, "attrs": {}},
                                            {"source": "codex", "name": "new", "session_id": "a", "at": now - 10 * 86400, "attrs": {}},
                                            {"source": "codex", "name": "undated", "session_id": "a", "at": None, "attrs": {}}], now - 5 * 86400)
        self.assertEqual(capture.purge(self.conn, config.Settings(telemetry_retention_days=0, toolio_retention_days=0), now), {})
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 3)
        self.assertEqual(capture.purge(self.conn, config.Settings(telemetry_retention_days=365, toolio_retention_days=0), now), {"telemetry_events": 1})
        self.assertEqual(sorted(r[0] for r in self.conn.execute("SELECT event_name FROM telemetry_events")), ["new", "undated"])  # undated: the day it arrived counts
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'purged:telemetry_events'"), 1)


class InTheDaemon(StoreCase):
    def make(self, **settings):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0, **settings), self.home,
                          subscribe=False)
        self.addCleanup(d.conn.close)
        self.addCleanup(lambda: d.receiver and d.receiver.stop())
        return d

    def test_with_no_port_there_is_no_receiver_and_with_one_the_daemon_listens_ingests_and_stops_it(self):
        d = self.make()
        d.tick()
        self.assertIsNone(d.receiver)
        port = free_port()
        d2 = self.make(otel_port=port)
        d2.tick()
        self.assertIsNotNone(d2.receiver)
        self.assertEqual(post(port, "/v1/logs", json.dumps(CODEX[2]).encode())[0], 200)
        stats = d2.tick()
        self.assertGreater(stats["telemetry"]["events"], 0)
        self.assertGreater(d2.conn.execute("SELECT COUNT(*) FROM telemetry_events").fetchone()[0], 0)
        self.assertIsNone(d2.tick()["telemetry"])  # nothing new: a stat of the spool folder and no more
        d2.receiver.stop()
        d2.receiver = None

    def test_the_receiver_follows_the_stores_port_setting_without_a_restart(self):
        clock = [1_800_000_000.0]
        self.conn.close()
        where = config.paths(self.root)
        d = daemon.Daemon(where, config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0, reconcile_seconds=60.0), self.home, subscribe=False,
                          clock=lambda: clock[0])
        self.addCleanup(d.conn.close)
        self.addCleanup(lambda: d.receiver and d.receiver.stop())
        d.tick()
        self.assertIsNone(d.receiver)
        first, second = free_port(), free_port()
        for port in (first, second, 0, first):
            settings = config.load_settings(where)
            settings.otel_port = port
            config.save_settings(where, settings)  # what `reader_store.py settings --set otel_port=N` does
            clock[0] += 61
            d.tick()
            if port:
                self.assertIsNotNone(d.receiver, port)
                self.assertEqual(post(port, "/v1/logs", json.dumps(CODEX[2]).encode())[0], 200)
                self.assertEqual(d.receiver.port, port)
            else:
                self.assertIsNone(d.receiver)
        stale = [p for p in (second,) if self.listening(p)]
        self.assertEqual(stale, [])  # the port it moved away from is closed

    def daemon_with_a_port_in_its_file(self, clock):
        """A daemon that starts from a settings file that names the port, with the receiver open: the state a hand edit or a half-written file then breaks."""
        self.conn.close()
        where = config.paths(self.root)
        port = free_port()
        where.settings.write_text(json.dumps({"otel_port": port, "otel_host": "127.0.0.1"}))
        d = daemon.Daemon(where, config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0, reconcile_seconds=60.0, otel_port=port), self.home,
                          subscribe=False, clock=lambda: clock[0])
        self.addCleanup(d.conn.close)
        self.addCleanup(lambda: d.receiver and d.receiver.stop())
        d.tick()
        self.assertIsNotNone(d.receiver)
        self.assertEqual(d.file_otel, (port, "127.0.0.1"))
        return d, where, port

    def test_a_settings_file_that_cannot_be_read_or_holds_a_bad_value_changes_nothing(self):
        clock = [1_800_000_000.0]
        d, where, port = self.daemon_with_a_port_in_its_file(clock)
        cut_short = '{"otel_port": %d, "otel_host": "127.0.0.1",' % port   # a hand edit that stopped half way
        for text in ("{not json", cut_short, "", "[]", '"x"', "null", json.dumps({"otel_port": 99999}), json.dumps({"otel_port": "x"}),
                     json.dumps({"otel_host": "0.0.0.0", "otel_port": port})):
            where.settings.write_text(text)
            clock[0] += 61
            d.tick()
            self.assertEqual(d.settings.otel_port, port, text)
            self.assertIsNotNone(d.receiver, text)
            self.assertTrue(self.listening(port), text)
        where.settings.write_bytes(b"\xff\xfe{")   # bytes that are not UTF-8
        clock[0] += 61
        d.tick()
        self.assertTrue(self.listening(port))
        where.settings.unlink()                      # the file is gone
        clock[0] += 61
        d.tick()
        self.assertEqual((d.settings.otel_port, self.listening(port)), (port, True))

    def test_the_receiver_follows_the_file_again_once_a_broken_file_is_fixed(self):
        clock = [1_800_000_000.0]
        d, where, port = self.daemon_with_a_port_in_its_file(clock)
        where.settings.write_text("{not json")
        clock[0] += 61
        d.tick()
        self.assertTrue(self.listening(port))
        second = free_port()
        where.settings.write_text(json.dumps({"otel_port": second, "otel_host": "127.0.0.1"}))
        clock[0] += 61
        d.tick()
        self.assertEqual((d.settings.otel_port, self.listening(second), self.listening(port)), (second, True, False))
        where.settings.write_text(json.dumps({"otel_host": "127.0.0.1"}))   # a valid object that leaves the port out says the default: off
        clock[0] += 61
        d.tick()
        self.assertEqual((d.settings.otel_port, d.receiver, self.listening(second)), (0, None, False))

    def test_a_file_that_is_missing_at_start_and_written_later_is_followed(self):
        clock = [1_800_000_000.0]
        self.conn.close()
        where = config.paths(self.root)
        d = daemon.Daemon(where, config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0, reconcile_seconds=60.0), self.home,
                          subscribe=False, clock=lambda: clock[0])
        self.addCleanup(d.conn.close)
        self.addCleanup(lambda: d.receiver and d.receiver.stop())
        self.assertIsNone(d.file_otel)
        d.tick()
        self.assertIsNone(d.receiver)
        where.settings.write_text("{not json")
        clock[0] += 61
        d.tick()
        self.assertIsNone(d.receiver)
        port = free_port()
        where.settings.write_text(json.dumps({"otel_port": port, "otel_host": "127.0.0.1"}))
        clock[0] += 61
        d.tick()
        self.assertTrue(self.listening(port))

    @staticmethod
    def listening(port: int) -> bool:
        with socket.socket() as sock:
            sock.settimeout(1)
            return sock.connect_ex(("127.0.0.1", port)) == 0

    def test_a_port_that_is_taken_is_counted_and_the_daemon_carries_on(self):
        with socket.socket() as taken:
            taken.bind(("127.0.0.1", 0))
            taken.listen(1)
            d = self.make(otel_port=taken.getsockname()[1])
            stats = d.tick()
            self.assertIsNone(d.receiver)
            self.assertIn("telemetry", stats)  # the rest of the tick ran
            self.assertEqual(d.conn.execute("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'otel_receiver:OSError'").fetchone()[0], 1)
            d.tick()  # it does not hammer the port: the next try is five minutes on
            self.assertEqual(d.conn.execute("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'otel_receiver:OSError'").fetchone()[0], 1)

    def test_new_views_and_level(self):
        self.assertGreaterEqual(schema.additive_level(self.conn), 3)
        for view in ("v1_telemetry_events", "v1_telemetry_sessions"):
            self.conn.execute(f"SELECT * FROM {view} LIMIT 1")


if __name__ == "__main__":
    unittest.main()
