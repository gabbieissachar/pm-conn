"""Fixture tests for the read-only Herdr identity verifier."""

from __future__ import annotations

import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


ROOT = Path(__file__).parent
SPEC = importlib.util.spec_from_file_location("agent_identity_verifier", ROOT / "agent_identity_verifier.py")
assert SPEC and SPEC.loader
VERIFIER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = VERIFIER
SPEC.loader.exec_module(VERIFIER)

import claude_config_dirs as DIRS

REAL_PROCESS_START_UTC = DIRS.process_start_utc

REGISTRY_SPEC = importlib.util.spec_from_file_location("agent_session_registry", ROOT / "agent-session-registry.py")
assert REGISTRY_SPEC and REGISTRY_SPEC.loader
REGISTRY = importlib.util.module_from_spec(REGISTRY_SPEC)
sys.modules[REGISTRY_SPEC.name] = REGISTRY
REGISTRY_SPEC.loader.exec_module(REGISTRY)


# The pid these tests invent for a pane's process: far above any pid_max, so no live process (a Linux kernel thread has pid 41) is ever taken for it.
FAKE_PID = 2_000_000_041

SESSION_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
SESSION_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"


class Adapter:
    def __init__(self, handles=(), start="start-1"):
        self._handles = list(handles)
        self._start = start

    def handles(self, pid):
        return list(self._handles)

    def process_start(self, pid):
        return self._start


def pane(client="codex", session_id=None, *, cwd="/workspace/project", status="idle", pid=FAKE_PID, start="start-1", argv=None):
    process = {"pid": pid, "argv": argv or [client], "process_start": start}
    value = {
        "herdr_session": "demo",
        "pane_id": "w1:p1",
        "workspace_id": "w1",
        "workspace_label": "Workspace",
        "tab_id": "w1:t1",
        "tab_label": "Tab",
        "label": "Agent",
        "agent": client,
        "agent_status": status,
        "foreground_cwd": cwd,
        "foreground_processes": [process],
    }
    if session_id:
        value["agent_session"] = {"agent": client, "source": "hook", "value": session_id}
    return value


def stores_for(temporary, *, client="codex", ids=(SESSION_A,), cwd="/workspace/project"):
    if client == "codex":
        home = Path(temporary) / "codex"
        rollout = home / "sessions" / "2026" / "10" / "01"
        rollout.mkdir(parents=True)
        for session_id in ids:
            (rollout / f"rollout-{session_id}.jsonl").write_text(
                json.dumps({"type": "session_meta", "payload": {"session_id": session_id, "cwd": cwd}}) + "\n"
            )
        return {"codex": VERIFIER.CodexStore(home)}
    home = Path(temporary) / "claude"
    project = home / "projects" / "encoded"
    project.mkdir(parents=True)
    for session_id in ids:
        (project / f"{session_id}.jsonl").write_text(
            json.dumps({"type": "queue-operation", "data": "ignored"}) + "\n"
            + json.dumps({"sessionId": session_id, "cwd": cwd, "type": "user"}) + "\n"
        )
    return {"claude": VERIFIER.ClaudeStore(home)}


class VerifierTests(unittest.TestCase):
    def test_argv_only_from_selected_foreground_process(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            value = pane(argv=["codex"])
            value["foreground_pid"] = FAKE_PID
            value["foreground_processes"] = [
                {"pid": FAKE_PID, "argv": ["codex"], "process_start": "start-1"},
                {"pid": 42, "argv": ["codex", "resume", SESSION_A], "process_start": "start-2"},
            ]
            result = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter())
        self.assertNotEqual(result["status"], "argv_verified")

    def test_native_report_requires_matching_agent_and_current_marker(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            value = pane("codex", SESSION_A, start="old")
            value["agent_session"]["agent"] = "claude"
            mismatched = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter(start="old"))
            value["agent_session"]["agent"] = "codex"
            stale = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter(start="new"))
        self.assertNotEqual(mismatched["status"], "native_verified")
        self.assertNotEqual(stale["status"], "native_verified")

    def test_stale_native_object_on_codex_pane_cannot_verify_claude(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            value = pane("codex", SESSION_A)
            value["agent_session"] = {"agent": "claude", "source": "hook", "value": SESSION_A}
            result = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter())
        self.assertNotEqual(result["status"], "native_verified")

    def test_command_snapshot_carries_native_metadata_to_verifier(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            source = REGISTRY.PaneInfo(
                "demo", "w1:p1", "w1", "w1:t1", "/workspace/project", "/workspace/project",
                "codex", "idle", "Agent", "Workspace", "Tab", {"agent": "codex", "source": "hook", "value": SESSION_A},
            )
            process_info = {"result": {"process_info": {"foreground_processes": [{"pid": FAKE_PID, "argv": ["codex"], "process_start": "start-1"}]}}}
            args = SimpleNamespace(herdr_session="demo", client="codex", apply=False, show_session_ids=False, manifest="", diagnostic_session_paths=False)
            output = io.StringIO()
            with redirect_stdout(output), patch.object(REGISTRY, "snapshot_panes", return_value=[source]), patch.object(
                REGISTRY, "run_json", return_value=process_info
            ), patch.object(REGISTRY, "verify_pane", side_effect=lambda value: VERIFIER.verify_pane(value, stores=stores, adapter=Adapter())):
                self.assertEqual(REGISTRY.verify_identity(args), 0)
        self.assertIn("native_verified", output.getvalue())
        self.assertIn("exact=1", output.getvalue())

    def test_claude_native_id_is_valid_only_when_store_exists_and_cwd_matches(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, client="claude", ids=(SESSION_A,))
            valid = pane("claude", SESSION_A)
            self.assertEqual(VERIFIER.verify_pane(valid, stores=stores, adapter=Adapter())["status"], "native_verified")
            invalid = pane("claude", SESSION_B)
            self.assertEqual(VERIFIER.verify_pane(invalid, stores=stores, adapter=Adapter())["status"], "unresolved")

    def test_claude_native_hook_source_is_usable_but_display_value_is_not(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, client="claude", ids=(SESSION_A,))
            valid = pane("claude", SESSION_A)
            valid["agent_session"]["source"] = "herdr:claude"
            display_only = pane("claude", "herdr:claude")
            self.assertEqual(VERIFIER.verify_pane(valid, stores=stores, adapter=Adapter())["status"], "native_verified")
            self.assertNotEqual(VERIFIER.verify_pane(display_only, stores=stores, adapter=Adapter())["status"], "native_verified")

    def test_codex_native_missing_from_store_is_unresolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            result = VERIFIER.verify_pane(pane("codex", SESSION_B), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "unresolved")

    def test_codex_native_hook_value_is_store_verified(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            native = pane("codex", SESSION_A)
            native["agent_session"]["source"] = "herdr:codex"
            result = VERIFIER.verify_pane(native, stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "native_verified")

    def test_exact_argv_is_verified(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            result = VERIFIER.verify_pane(pane(argv=["codex", "resume", SESSION_A]), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "argv_verified")
        self.assertEqual(result["candidate"].session_id, SESSION_A)

    def test_pid_reuse_start_marker_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, client="claude")
            claude_home = stores["claude"].home
            (claude_home / "sessions").mkdir()
            (claude_home / "sessions" / f"{FAKE_PID}.json").write_text(
                json.dumps({"sessionId": SESSION_A, "cwd": "/workspace/project", "procStart": "old"})
            )
            result = VERIFIER.verify_pane(pane("claude", pid=FAKE_PID, start="new"), stores=stores, adapter=Adapter(start="new"))
        self.assertEqual(result["status"], "unresolved")

    def test_one_open_handle_is_verified(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            path = stores["codex"].records()[0].path
            result = VERIFIER.verify_pane(pane(), stores=stores, adapter=Adapter([VERIFIER.OpenHandle(path, FAKE_PID)]))
        self.assertEqual(result["status"], "handle_verified")

    def test_multiple_open_handles_are_unresolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            path = stores["codex"].records()[0].path
            adapter = Adapter([VERIFIER.OpenHandle(path, FAKE_PID), VERIFIER.OpenHandle(path, FAKE_PID)])
            result = VERIFIER.verify_pane(pane(), stores=stores, adapter=adapter)
        self.assertEqual(result["status"], "unresolved")

    def test_helper_owned_handle_is_unresolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            path = stores["codex"].records()[0].path
            adapter = Adapter([VERIFIER.OpenHandle(path, 99, helper_owned=True)])
            result = VERIFIER.verify_pane(pane(), stores=stores, adapter=adapter)
        self.assertEqual(result["status"], "unresolved")

    def test_many_sessions_sharing_cwd_are_ambiguous(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            result = VERIFIER.verify_pane(pane(), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "candidate_ambiguous")
        self.assertEqual(result["candidate_count"], 2)

    def test_exact_argv_and_native_agree_despite_cwd_siblings(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            value = pane("codex", SESSION_A, argv=["codex", "resume", SESSION_A])
            result = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "native_verified")
        self.assertEqual(result["candidate_count"], 2)
        self.assertEqual(result["exact_count"], 1)

    def test_open_handle_verifies_despite_cwd_siblings(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            path = next(record.path for record in stores["codex"].records() if record.session_id == SESSION_A)
            result = VERIFIER.verify_pane(
                pane(), stores=stores, adapter=Adapter([VERIFIER.OpenHandle(path, FAKE_PID)])
            )
        self.assertEqual(result["status"], "handle_verified")
        self.assertEqual(result["candidate_count"], 2)
        self.assertEqual(result["exact_count"], 1)

    def test_native_verifies_alone_despite_cwd_siblings(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            result = VERIFIER.verify_pane(pane("codex", SESSION_A), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "native_verified")
        self.assertEqual(result["candidate_count"], 2)
        self.assertEqual(result["exact_count"], 1)

    def test_argv_and_native_disagree_are_ambiguous(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            value = pane("codex", SESSION_A, argv=["codex", "resume", SESSION_B])
            result = VERIFIER.verify_pane(value, stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "candidate_ambiguous")
        self.assertEqual(result["exact_count"], 2)

    def test_two_distinct_exact_sources_are_ambiguous(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            path = next(record.path for record in stores["codex"].records() if record.session_id == SESSION_A)
            value = pane("codex", argv=["codex", "resume", SESSION_B])
            result = VERIFIER.verify_pane(
                value, stores=stores, adapter=Adapter([VERIFIER.OpenHandle(path, FAKE_PID)])
            )
        self.assertEqual(result["status"], "candidate_ambiguous")
        self.assertEqual(result["exact_count"], 2)

    def test_one_cwd_candidate_without_exact_evidence_stays_unresolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            result = VERIFIER.verify_pane(pane(), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "unresolved")
        self.assertEqual(result["candidate_count"], 1)
        self.assertEqual(result["exact_count"], 0)

    def test_busy_pane_is_unresolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            result = VERIFIER.verify_pane(pane(status="working", argv=["codex", "resume", SESSION_A]), stores=stores, adapter=Adapter())
        self.assertEqual(result["status"], "unresolved")
        self.assertIn("idle or done", result["hint"])

    def test_report_has_no_ids_paths_commands_or_transcript(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary)
            result = VERIFIER.verify_pane(pane(argv=["codex", "resume", SESSION_A]), stores=stores, adapter=Adapter())
            output = json.dumps(VERIFIER.result_report(result))
        self.assertNotIn(SESSION_A, output)
        self.assertNotIn("resume", output)
        self.assertNotIn("/workspace/project", output)
        self.assertNotIn("ignored", output)

    def test_report_only_command_does_not_write_manifest(self):
        pane_value = pane(argv=["codex", "resume", SESSION_A])
        args = SimpleNamespace(herdr_session="demo", client=None, apply=False, show_session_ids=False, manifest="")
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as temporary, redirect_stdout(output), patch.object(REGISTRY, "verifier_panes", return_value=[pane_value]), patch.object(
            REGISTRY, "verify_pane", return_value=VERIFIER.verify_pane(pane_value, stores=stores_for(temporary), adapter=Adapter())
        ), patch.object(REGISTRY, "manifest_path", return_value=Path(temporary) / "manifest.json"):
            self.assertEqual(REGISTRY.verify_identity(args), 0)
            self.assertFalse((Path(temporary) / "manifest.json").exists())
        self.assertIn("report-only", output.getvalue())
        self.assertNotIn(SESSION_A, output.getvalue())

    def test_verifier_summary_counts_classifications_and_redacts_private_data(self):
        results = [
            (pane(), {"status": "native_verified"}),
            (pane(), {"status": "argv_verified"}),
            (pane(), {"status": "handle_verified"}),
            (pane(), {"status": "pid_record_verified"}),
            (pane(), {"status": "candidate_ambiguous"}),
            (pane(), {"status": "unresolved", "candidate": VERIFIER.IdentityCandidate("codex", SESSION_A, ("argv_exact",), FAKE_PID, "start-1", "/workspace/project", "fixture", 1, "now")}),
        ]
        output = REGISTRY.verifier_summary(results, "demo")
        self.assertLessEqual(len(output.splitlines()), 8)
        self.assertIn("total panes: 6", output)
        self.assertIn("native 1; argv 1; handle 1; pid record 1", output)
        self.assertIn("ambiguous: 1; unresolved: 1", output)
        self.assertIn("safe to apply with --apply: 4; manual: 2", output)
        self.assertIn("herdr-agent-verify-identity --herdr-session demo --apply", output)
        self.assertNotIn(SESSION_A, output)
        self.assertNotIn("/workspace/project", output)
        self.assertNotIn("resume", output)

    def test_verifier_summary_only_prints_only_summary(self):
        pane_value = pane(argv=["codex", "resume", SESSION_A])
        args = SimpleNamespace(
            herdr_session="demo", client=None, apply=False, show_session_ids=False,
            manifest="", diagnostic_session_paths=False, summary_only=True,
        )
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as temporary, redirect_stdout(output), patch.object(
            REGISTRY, "verifier_panes", return_value=[pane_value]
        ), patch.object(
            REGISTRY, "verify_pane", return_value=VERIFIER.verify_pane(
                pane_value, stores=stores_for(temporary), adapter=Adapter()
            )
        ):
            self.assertEqual(REGISTRY.verify_identity(args), 0)
        rendered = output.getvalue()
        self.assertTrue(rendered.startswith("Summary:\n"))
        self.assertNotIn("report-only", rendered)
        self.assertNotIn(SESSION_A, rendered)
        self.assertNotIn("/workspace/project", rendered)
        self.assertNotIn("resume", rendered)

    def test_apply_final_snapshot_discards_first_pane_changed_while_later_pane_runs(self):
        with tempfile.TemporaryDirectory() as temporary:
            state = Path(temporary) / "state"
            state.mkdir(mode=0o700)
            state.chmod(0o700)
            manifest = state / "manifest.json"
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B), cwd="/workspace/project-1")
            second_rollout = next(path for path in stores["codex"].sessions_dir.rglob(f"*{SESSION_B}.jsonl"))
            second_rollout.write_text(json.dumps({"type": "session_meta", "payload": {"session_id": SESSION_B, "cwd": "/workspace/project-2"}}) + "\n")
            first = pane(argv=["codex", "resume", SESSION_A], cwd="/workspace/project-1")
            first["pane_id"] = "w1:p1"
            second = pane(argv=["codex", "resume", SESSION_B], cwd="/workspace/project-2", pid=42)
            second["pane_id"] = "w1:p2"
            changed_first = pane(argv=["codex", "resume", SESSION_A], cwd="/workspace/project-1", pid=99)
            changed_first["pane_id"] = "w1:p1"
            snapshots = [[first, second], [first, second], [first, second], [changed_first, second]]
            args = SimpleNamespace(herdr_session="demo", client=None, apply=True, show_session_ids=False, manifest=str(manifest), diagnostic_session_paths=False)
            output = io.StringIO()
            with patch.object(REGISTRY, "verifier_panes", side_effect=snapshots), patch.object(
                REGISTRY, "verify_pane", side_effect=lambda value: VERIFIER.verify_pane(value, stores=stores, adapter=Adapter(start="start-1"))
            ), redirect_stdout(output):
                self.assertEqual(REGISTRY.verify_identity(args), 0)
            saved = json.loads(manifest.read_text())
        self.assertEqual([item["pane_id"] for item in saved["panes"]], ["w1:p2"])
        self.assertIn("apply result: written 1; skipped 1; initially verified 2", output.getvalue())

    def test_duplicate_current_claims_are_ambiguous_and_never_written(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A,))
            first = pane("codex", SESSION_A, pid=FAKE_PID)
            second = pane("codex", SESSION_A, pid=42)
            second["pane_id"] = "w1:p2"
            second["tab_id"] = "w1:t2"
            second["agent_session"]["value"] = SESSION_A
            panes = [first, second]
            for apply in (False, True):
                manifest = Path(temporary) / ("manifest-apply.json" if apply else "manifest-report.json")
                args = SimpleNamespace(
                    herdr_session="demo", client=None, apply=apply, show_session_ids=False,
                    manifest=str(manifest), diagnostic_session_paths=False,
                )
                output = io.StringIO()
                with patch.object(REGISTRY, "verifier_panes", return_value=panes), patch.object(
                    REGISTRY, "verify_pane", side_effect=lambda value: VERIFIER.verify_pane(
                        value, stores=stores, adapter=Adapter()
                    )
                ), redirect_stdout(output):
                    self.assertEqual(REGISTRY.verify_identity(args), 0)
                rendered = output.getvalue()
                self.assertIn("candidate_ambiguous", rendered)
                self.assertIn("exact=1", rendered)
                self.assertIn("same session id is claimed by more than one pane; claimants=2", rendered)
                self.assertNotIn(SESSION_A, rendered)
                self.assertFalse(manifest.exists())

    def test_final_snapshot_duplicate_claims_are_skipped_without_write(self):
        with tempfile.TemporaryDirectory() as temporary:
            stores = stores_for(temporary, ids=(SESSION_A, SESSION_B))
            first = pane("codex", SESSION_A, pid=FAKE_PID)
            second = pane("codex", SESSION_B, pid=42)
            second["pane_id"] = "w1:p2"
            second["tab_id"] = "w1:t2"
            converged = pane("codex", SESSION_A, pid=42)
            converged["pane_id"] = "w1:p2"
            converged["tab_id"] = "w1:t2"
            manifest = Path(temporary) / "manifest.json"
            args = SimpleNamespace(
                herdr_session="demo", client=None, apply=True, show_session_ids=False,
                manifest=str(manifest), diagnostic_session_paths=False,
            )
            output = io.StringIO()
            snapshots = [[first, second], [first, second], [first, second], [first, converged]]
            with patch.object(REGISTRY, "verifier_panes", side_effect=snapshots), patch.object(
                REGISTRY, "verify_pane", side_effect=lambda value: VERIFIER.verify_pane(
                    value, stores=stores, adapter=Adapter()
                )
            ), patch.object(REGISTRY, "_candidate_observation_matches", return_value=True), redirect_stdout(output):
                self.assertEqual(REGISTRY.verify_identity(args), 0)
        rendered = output.getvalue()
        self.assertIn("same session id is claimed by more than one pane; claimants=2; skipped before write", rendered)
        self.assertIn("apply result: written 0; skipped 2; initially verified 2", rendered)
        self.assertFalse(manifest.exists())
        self.assertNotIn(SESSION_A, rendered)

    def test_existing_registration_blocks_apply_but_report_only_stays_write_free(self):
        for apply in (False, True):
            with tempfile.TemporaryDirectory() as temporary:
                stores = stores_for(temporary, ids=(SESSION_A,))
                pane_value = pane("codex", SESSION_A)
                state = Path(temporary) / "state"
                state.mkdir(mode=0o700)
                manifest = state / "manifest.json"
                existing = {
                    "version": 1,
                    "panes": [{
                        "herdr_session": "demo", "workspace_id": "old-workspace",
                        "tab_id": "old-tab", "pane_id": "old-pane", "client": "codex",
                        "session_id": SESSION_A,
                    }],
                }
                original_text = json.dumps(existing, indent=2) + "\n"
                manifest.write_text(original_text)
                args = SimpleNamespace(
                    herdr_session="demo", client=None, apply=apply, show_session_ids=False,
                    manifest=str(manifest), diagnostic_session_paths=False,
                )
                output = io.StringIO()
                snapshots = [[pane_value], [pane_value], [pane_value]]
                with patch.object(REGISTRY, "verifier_panes", side_effect=snapshots if apply else [[pane_value]]), patch.object(
                    REGISTRY, "verify_pane", side_effect=lambda value: VERIFIER.verify_pane(
                        value, stores=stores, adapter=Adapter()
                    )
                ), redirect_stdout(output):
                    self.assertEqual(REGISTRY.verify_identity(args), 0)
                self.assertEqual(manifest.read_text(), original_text)
                if apply:
                    self.assertIn("stale registration assigns this client session to another pane", output.getvalue())
                    self.assertIn("apply result: written 0; skipped 1; initially verified 1", output.getvalue())
                else:
                    self.assertIn("report-only", output.getvalue())

    def test_verifier_error_guidance_redacts_socket_paths(self):
        private_socket = "/private/herdr/demo/herdr.sock"
        args = SimpleNamespace(herdr_session=None, client=None, apply=False, show_session_ids=False, manifest="", diagnostic_session_paths=False)
        with patch.dict(os.environ, {"HERDR_SESSION": ""}), patch.object(REGISTRY, "running_named_session_sockets", return_value=[("demo", private_socket)]), redirect_stdout(io.StringIO()) as stdout, redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(REGISTRY.verify_identity(args), 2)
        self.assertNotIn(private_socket, stdout.getvalue() + stderr.getvalue())
        args.herdr_session = "demo"
        with patch.object(REGISTRY, "verifier_panes", return_value=[]), patch.object(
            REGISTRY, "running_named_session_sockets", return_value=[("demo", private_socket)]
        ), redirect_stdout(io.StringIO()) as stdout, redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(REGISTRY.verify_identity(args), 1)
        self.assertNotIn(private_socket, stdout.getvalue() + stderr.getvalue())

    def test_named_session_binds_every_snapshot_and_process_read(self):
        requested = "requested"
        ambient = {"HERDR_SESSION": "ambient", "HERDR_SOCKET_PATH": "/private/ambient.sock"}
        with tempfile.TemporaryDirectory() as temporary, patch.dict(os.environ, ambient), patch.object(REGISTRY.subprocess, "run") as run:
            home = Path(temporary) / "codex"
            rollout = home / "sessions" / "2026" / "10" / "02"
            rollout.mkdir(parents=True)
            (rollout / f"rollout-{SESSION_A}.jsonl").write_text(
                json.dumps({"type": "session_meta", "payload": {"session_id": SESSION_A, "cwd": "/workspace/project"}}) + "\n"
            )
            state = Path(temporary) / "state"
            state.mkdir(mode=0o700)
            state.chmod(0o700)
            manifest = state / "manifest.json"
            snapshot = {
                "result": {
                    "snapshot": {
                        "panes": [{
                            "pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1",
                            "agent": "codex", "agent_status": "idle", "cwd": "/workspace/project",
                            "foreground_cwd": "/workspace/project", "label": "Agent",
                            "agent_session": {"agent": "codex", "source": "hook", "value": SESSION_A},
                        }], "tabs": [], "workspaces": [],
                    }
                }
            }
            process = {"result": {"process_info": {"foreground_processes": [{"pid": FAKE_PID, "argv": ["codex"], "process_start": "start-1"}]}}}
            calls = []

            def fake_run(command, **kwargs):
                calls.append(command)
                if command[:3] == ["herdr", "--session", requested] and command[3:] == ["api", "snapshot"]:
                    return SimpleNamespace(returncode=0, stdout=json.dumps(snapshot), stderr="")
                if command[:3] == ["herdr", "--session", requested] and command[3:] == ["pane", "process-info", "--pane", "w1:p1"]:
                    return SimpleNamespace(returncode=0, stdout=json.dumps(process), stderr="")
                return SimpleNamespace(returncode=1, stdout="", stderr="")

            run.side_effect = fake_run

            args = SimpleNamespace(herdr_session=requested, client=None, apply=False, show_session_ids=False, manifest=str(manifest), diagnostic_session_paths=False)
            with patch.dict(os.environ, {"CODEX_HOME": str(home)}), redirect_stdout(io.StringIO()):
                self.assertEqual(REGISTRY.verify_identity(args), 0)
            report_herdr = [command for command in calls if command and command[0] == "herdr"]
            self.assertTrue(report_herdr)
            self.assertTrue(all(command[1:3] == ["--session", requested] for command in report_herdr))
            calls.clear()
            args.apply = True
            with patch.dict(os.environ, {"CODEX_HOME": str(home)}), redirect_stdout(io.StringIO()):
                self.assertEqual(REGISTRY.verify_identity(args), 0)
            apply_herdr = [command for command in calls if command and command[0] == "herdr"]
            self.assertGreaterEqual(len(apply_herdr), 3)
            self.assertTrue(all(command[1:3] == ["--session", requested] for command in apply_herdr))
            saved = json.loads(manifest.read_text())
        self.assertEqual(saved["panes"][0]["herdr_session"], requested)

    def test_default_and_unknown_named_sessions_are_refused(self):
        args = SimpleNamespace(herdr_session="default", client=None, apply=False, show_session_ids=False, manifest="", diagnostic_session_paths=False)
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(args), 2)
        args.herdr_session = "unknown"
        with patch.object(REGISTRY, "verifier_panes", return_value=[]), patch.object(REGISTRY, "running_named_session_sockets", return_value=[]), redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(args), 1)

    @unittest.skipUnless(shutil.which("zsh"), "the shortcuts are a zsh file and this machine has no zsh")
    def test_shortcuts_expose_verifier_and_preserve_capture_history_scan(self):
        shortcuts = ROOT / "agent-session-shortcuts.zsh"
        script = f'''\npython3() {{ print -r -- "PY:$*" }}\nsource {shortcuts}\nherdr-agent-verify-identity --herdr-session demo\nherdr-agent-capture-history --execute --client codex --lines 10\n'''
        result = subprocess.run(["zsh", "-fc", script], text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0)
        self.assertIn("verify-identity", result.stdout)
        self.assertIn("scan", result.stdout)
        self.assertIn("--execute", result.stdout)
        fallback_script = f'''\ntypeset -g calls=0\npython3() {{ calls=$((calls + 1)); print -r -- "CALL:$*"; (( calls == 1 )) && return 2; return 0 }}\nunset HERDR_SESSION\nsource {shortcuts}\nherdr-agent-capture-history --client codex\n'''
        fallback = subprocess.run(["zsh", "-fc", fallback_script], text=True, capture_output=True, check=False)
        self.assertEqual(fallback.returncode, 0)
        self.assertEqual(fallback.stdout.count("CALL:"), 2)
        self.assertIn("scan", fallback.stdout)

    def test_apply_snapshot_rejects_changed_cwd_and_pid(self):
        original = pane(argv=["codex", "resume", SESSION_A])
        changed_cwd = pane(cwd="/workspace/other", argv=["codex", "resume", SESSION_A])
        changed_pid = pane(pid=99, argv=["codex", "resume", SESSION_A])
        self.assertFalse(REGISTRY._pane_matches_snapshot(original, changed_cwd))
        self.assertFalse(REGISTRY._pane_matches_snapshot(original, changed_pid))

    def test_status_capture_stays_idle_or_done_only(self):
        busy = REGISTRY.PaneInfo("demo", "w1:p1", "w1", "w1:t1", "/workspace/project", "/workspace/project", "codex", "working")
        with patch.object(REGISTRY, "pane_send_status") as send, patch.object(REGISTRY, "log_status_event"):
            self.assertIsNone(REGISTRY.detect_from_status(busy, lines=20))
        send.assert_not_called()


def claude_config_folder(home, name, *, ids=(), cwd="/workspace/project", pid_records=()):
    """A scratch Claude config folder under `home`: a log per session id, and a sessions/<pid>.json per (pid, session id, start marker)."""
    folder = Path(home) / name
    project = folder / "projects" / "encoded"
    project.mkdir(parents=True)
    for session_id in ids:
        (project / f"{session_id}.jsonl").write_text(json.dumps({"sessionId": session_id, "cwd": cwd, "type": "user"}) + "\n")
    (folder / "sessions").mkdir()
    for pid, session_id, marker in pid_records:
        (folder / "sessions" / f"{pid}.json").write_text(json.dumps({"pid": pid, "sessionId": session_id, "cwd": cwd, "procStart": marker}))
    return folder


class ClaudeConfigFolderTests(unittest.TestCase):
    """A Claude pane run under another account's CLAUDE_CONFIG_DIR (a second account such as ~/.claude-personal) keeps its
    session log and pid record in that folder, and Herdr does not say which folder it is. The verifier looks in all of them."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name)
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        # The pid records here name fake pids, so no live process start is asked for, and no real process's environment is read.
        live = patch.object(DIRS, "process_start_utc", return_value=None)
        live.start()
        self.addCleanup(live.stop)
        unread = patch.object(DIRS, "_read_process_environ", return_value=None)
        unread.start()
        self.addCleanup(unread.stop)

    def test_a_session_under_a_second_account_folder_is_verified_with_that_folder(self):
        claude_config_folder(self.home, ".claude")
        personal = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,))
        result = VERIFIER.verify_pane(pane("claude", SESSION_A), adapter=Adapter())
        self.assertEqual(result["status"], "native_verified")
        self.assertEqual(result["candidate"].config_dir, str(personal))
        self.assertNotIn(str(personal), json.dumps(VERIFIER.result_report(result)), "the console form says no folder")

    def test_a_session_under_the_default_folder_names_the_default_folder(self):
        default = claude_config_folder(self.home, ".claude", ids=(SESSION_A,))
        claude_config_folder(self.home, ".claude-personal", ids=(SESSION_B,))
        result = VERIFIER.verify_pane(pane("claude", SESSION_A), adapter=Adapter())
        self.assertEqual(result["status"], "native_verified")
        self.assertEqual(result["candidate"].config_dir, str(default))

    def test_a_session_no_config_folder_holds_stays_unresolved(self):
        claude_config_folder(self.home, ".claude")
        claude_config_folder(self.home, ".claude-personal", ids=(SESSION_B,))
        result = VERIFIER.verify_pane(pane("claude", SESSION_A), adapter=Adapter())
        self.assertNotEqual(result["status"], "native_verified")
        self.assertIsNone(result["candidate"])

    def test_a_session_held_by_two_equal_copies_belongs_to_the_first_in_lookup_order(self):
        default = claude_config_folder(self.home, ".claude", ids=(SESSION_A,))
        personal = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,))
        for folder in (default, personal):
            os.utime(folder / "projects" / "encoded" / f"{SESSION_A}.jsonl", ns=(1_797_400_000 * 10**9,) * 2)
        self.assertEqual(VERIFIER.ClaudeStore().find(SESSION_A).config_dir, str(default))

    def test_a_switched_session_belongs_to_the_copy_that_holds_more_or_was_written_last(self):
        default = claude_config_folder(self.home, ".claude", ids=(SESSION_A, SESSION_B))
        personal = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A, SESSION_B))
        early, late = 1_797_400_000 * 10**9, 1_797_410_000 * 10**9
        # SESSION_A: the personal copy is a longer log that starts like the default one, which was written later (the longer one wins)
        longer = personal / "projects" / "encoded" / f"{SESSION_A}.jsonl"
        longer.write_text(longer.read_text() + json.dumps({"type": "assistant", "sessionId": SESSION_A}) + "\n")
        os.utime(longer, ns=(early, early))
        os.utime(default / "projects" / "encoded" / f"{SESSION_A}.jsonl", ns=(late, late))
        # SESSION_B: the copies went apart (each holds a line the other lacks), and the personal one was written last
        for folder, text, moment in ((default, "old only", early), (personal, "new only", late)):
            log = folder / "projects" / "encoded" / f"{SESSION_B}.jsonl"
            log.write_text(log.read_text() + json.dumps({"type": "assistant", "text": text}) + "\n")
            os.utime(log, ns=(moment, moment))
        store = VERIFIER.ClaudeStore()
        self.assertEqual(store.find(SESSION_A).config_dir, str(personal))
        self.assertEqual(store.find(SESSION_B).config_dir, str(personal))
        self.assertEqual(Path(store.find(SESSION_A).path), longer)

    def test_a_pid_record_in_a_second_account_folder_verifies_the_pane_and_a_stale_one_elsewhere_is_ignored(self):
        claude_config_folder(self.home, ".claude", ids=(SESSION_B,), pid_records=((FAKE_PID, SESSION_B, "an earlier process"),))
        personal = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,), pid_records=((FAKE_PID, SESSION_A, "start-1"),))
        result = VERIFIER.verify_pane(pane("claude"), adapter=Adapter())
        self.assertEqual(result["status"], "pid_record_verified")
        self.assertEqual(result["candidate"].session_id, SESSION_A)
        self.assertEqual(result["candidate"].config_dir, str(personal))

    def test_two_folders_with_a_live_pid_record_each_for_different_sessions_stay_ambiguous(self):
        claude_config_folder(self.home, ".claude", ids=(SESSION_B,), pid_records=((FAKE_PID, SESSION_B, "start-1"),))
        claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,), pid_records=((FAKE_PID, SESSION_A, "start-1"),))
        result = VERIFIER.verify_pane(pane("claude"), adapter=Adapter())
        self.assertEqual(result["status"], "candidate_ambiguous")
        self.assertIsNone(result["candidate"])

    def test_an_explicit_store_home_still_means_that_one_folder(self):
        claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,))
        elsewhere = claude_config_folder(self.home, "elsewhere", ids=(SESSION_B,))
        store = VERIFIER.ClaudeStore(elsewhere)
        self.assertIsNone(store.find(SESSION_A))
        self.assertEqual(store.find(SESSION_B).config_dir, str(elsewhere))

    def test_the_start_marker_of_a_process_is_read_in_utc_like_the_pid_record_writes_it(self):
        if sys.platform.startswith("linux"):
            self.skipTest("Linux reads the start marker from /proc")
        seen = {}

        def fake_run(command, **kwargs):
            seen["env"] = kwargs.get("env") or {}
            return SimpleNamespace(stdout="Thu Nov  5 07:09:29 2026\n")

        with patch.object(subprocess, "run", fake_run):
            self.assertEqual(REAL_PROCESS_START_UTC(FAKE_PID), "Thu Nov  5 07:09:29 2026")
            self.assertEqual(VERIFIER.NativeHandleAdapter().process_start(FAKE_PID), "Thu Nov  5 07:09:29 2026")
        self.assertEqual(seen["env"].get("TZ"), "UTC", "ps lists the start in this machine's zone unless it is asked for UTC")

    def test_the_registry_record_of_a_second_account_pane_names_the_folder_in_its_resume_command(self):
        claude_config_folder(self.home, ".claude")
        personal = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A,))
        value = pane("claude", SESSION_A)
        record = REGISTRY._verified_record(value, VERIFIER.verify_pane(value, adapter=Adapter()))
        self.assertEqual(record["config_dir"], str(personal))
        self.assertEqual(record["resume_command"], f"CLAUDE_CONFIG_DIR={personal} claude --resume {SESSION_A}")

    def test_the_registry_record_of_a_default_account_pane_is_written_as_before(self):
        claude_config_folder(self.home, ".claude", ids=(SESSION_A,))
        value = pane("claude", SESSION_A)
        record = REGISTRY._verified_record(value, VERIFIER.verify_pane(value, adapter=Adapter()))
        self.assertNotIn("config_dir", record)
        self.assertEqual(record["resume_command"], f"claude --resume {SESSION_A}")


SESSION_C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"


class VerifiedRecordHomeTests(unittest.TestCase):
    """The registry record of a verified Claude pane keeps the Firstmate home (FM_HOME) its running process was started with, and its
    resume command sets it. The processes are real children of the test with an environment of their own, listed in the pane as its Claude."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name)
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        live = patch.object(DIRS, "process_start_utc", return_value=None)
        live.start()
        self.addCleanup(live.stop)

    def process(self, **environment):
        """A real running process with exactly this environment; its pid. Python, not a system binary: the system hides the environment of
        the programs it protects, and the real Claude is not one."""
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(300)"], env={"PATH": "/usr/bin:/bin", **environment})
        self.addCleanup(lambda: (child.terminate(), child.wait()))
        waited = time.monotonic()
        while time.monotonic() - waited < 10 and b"PATH=/usr/bin:/bin" not in (DIRS._process_environ(child.pid) or []):
            time.sleep(0.01)  # until its program has been loaded: before that it shows the environment of the process that started it
        return child.pid

    def record_for(self, pid, account=".claude-personal"):
        folder = self.home / account
        if not folder.exists():
            claude_config_folder(self.home, account, ids=(SESSION_A,))
        value = pane("claude", SESSION_A, pid=pid)
        return folder, REGISTRY._verified_record(value, VERIFIER.verify_pane(value, adapter=Adapter())), value

    def test_a_second_account_pane_whose_claude_has_a_home_records_it_and_resumes_with_it(self):
        folder, record = self.record_for(self.process(FM_HOME="/Users/someone/fm-homes/ex-lab"))[:2]
        self.assertEqual(record["fm_home"], "/Users/someone/fm-homes/ex-lab")
        self.assertEqual(record["config_dir"], str(folder))
        self.assertEqual(record["resume_command"], f"CLAUDE_CONFIG_DIR={folder} FM_HOME=/Users/someone/fm-homes/ex-lab claude --resume {SESSION_A}")

    def test_a_default_account_pane_with_a_home_names_only_the_home(self):
        record = self.record_for(self.process(FM_HOME="/Users/some one/fm-homes/ex-lab"), ".claude")[1]
        self.assertNotIn("config_dir", record)
        self.assertEqual(record["resume_command"], f"FM_HOME='/Users/some one/fm-homes/ex-lab' claude --resume {SESSION_A}")

    def test_a_pane_whose_claude_has_no_home_is_recorded_as_before(self):
        for environment in ({}, {"FM_HOME": ""}, {"FM_HOME": "relative"}):
            folder, record = self.record_for(self.process(**environment))[:2]
            self.assertNotIn("fm_home", record, environment)
            self.assertEqual(record["resume_command"], f"CLAUDE_CONFIG_DIR={folder} claude --resume {SESSION_A}", environment)

    def test_the_record_made_again_from_the_registered_identity_reads_the_home_of_the_same_process(self):
        pid = self.process(FM_HOME="/Users/someone/fm-homes/ex-lab")
        _folder, record, value = self.record_for(pid)
        again = VERIFIER.registered_identity_result(value, record, adapter=Adapter())
        self.assertIsNotNone(again)
        self.assertEqual(REGISTRY._verified_record(value, again)["fm_home"], "/Users/someone/fm-homes/ex-lab")

    def test_a_home_the_registration_holds_stands_only_when_the_process_cannot_be_read(self):
        recorded = {"fm_home": "/Users/someone/fm-homes/recorded"}
        # Read, and with another home: the process decides. Read, and with none: the process decides, and the record gives it up.
        _folder, record, value = self.record_for(self.process(FM_HOME="/Users/someone/fm-homes/now"))
        again = VERIFIER.registered_identity_result(value, {**record, **recorded}, adapter=Adapter())
        self.assertEqual(again["registered_fm_home"], "/Users/someone/fm-homes/recorded")
        self.assertEqual(REGISTRY._verified_record(value, again)["fm_home"], "/Users/someone/fm-homes/now")
        _folder, record, value = self.record_for(self.process())
        again = VERIFIER.registered_identity_result(value, {**record, **recorded}, adapter=Adapter())
        self.assertNotIn("fm_home", REGISTRY._verified_record(value, again))
        # Not readable (the system refuses): the registration's own home stands.
        with patch.object(DIRS, "_read_process_environ", return_value=None), patch.object(DIRS.time, "sleep"):
            kept = REGISTRY._verified_record(value, again)
            self.assertEqual(kept["fm_home"], "/Users/someone/fm-homes/recorded")
            self.assertEqual(kept["resume_command"], f"CLAUDE_CONFIG_DIR={self.home / '.claude-personal'} FM_HOME=/Users/someone/fm-homes/recorded claude --resume {SESSION_A}")
            plain = VERIFIER.registered_identity_result(value, record, adapter=Adapter())
            self.assertIsNone(plain["registered_fm_home"])
            self.assertNotIn("fm_home", REGISTRY._verified_record(value, plain))
            bad = VERIFIER.registered_identity_result(value, {**record, "fm_home": "relative"}, adapter=Adapter())
            self.assertNotIn("fm_home", REGISTRY._verified_record(value, bad), "a bad value in a record is not kept")

    def test_a_candidate_with_no_pid_takes_the_pane_process_that_runs_the_session_and_codex_takes_none(self):
        pid = self.process(FM_HOME="/Users/someone/fm-homes/ex-lab")
        candidate = lambda client, process_id: SimpleNamespace(client=client, pid=process_id, session_id=SESSION_A)
        listed = {"foreground_processes": [{"pid": pid, "argv": ["claude"], "cmdline": f"claude --resume {SESSION_A}"}]}
        self.assertEqual(REGISTRY.claude_fm_home_of_pid(candidate("claude", None), listed), "/Users/someone/fm-homes/ex-lab")
        self.assertEqual(REGISTRY.claude_fm_home_of_pid(candidate("claude", pid), {}), "/Users/someone/fm-homes/ex-lab")
        self.assertIsNone(REGISTRY.claude_fm_home_of_pid(candidate("claude", None), {"foreground_processes": [{"pid": pid, "argv": ["claude"], "cmdline": "claude"}]}),
                          "no pid record and no command line says this process runs the session")
        self.assertIsNone(REGISTRY.claude_fm_home_of_pid(candidate("codex", pid), listed))
        self.assertIsNone(REGISTRY.claude_fm_home_of_pid(candidate("claude", None), {}))


class LogHeadCacheTests(unittest.TestCase):
    """The registry pass looked at every Claude log again for each pane: about 560 listings of 1,600 logs, 261 of 286 seconds, and over an
    hour under launchd's background throttle. A log is now read only when its size or modified time changed since the last run."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name)
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        live = patch.object(DIRS, "process_start_utc", return_value=None)
        live.start()
        self.addCleanup(live.stop)
        unread = patch.object(DIRS, "_read_process_environ", return_value=None)
        unread.start()
        self.addCleanup(unread.stop)
        self.folder = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A, SESSION_B, SESSION_C))
        self.cache = self.home / "claude-log-heads.json"

    def listing(self, store):
        return sorted((record.session_id, record.cwd) for record in store.records())

    def test_a_second_run_reads_no_log_that_did_not_change(self):
        first = VERIFIER.ClaudeStore(cache_path=self.cache)
        expected = self.listing(first)
        self.assertEqual((first.cache.reads, first.cache.hits), (3, 0))
        first.save_cache()
        second = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.assertEqual(self.listing(second), expected)
        self.assertEqual((second.cache.reads, second.cache.hits), (0, 3), "every head came from the cache")

    def test_only_a_log_that_changed_is_read_again(self):
        first = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.listing(first)
        first.save_cache()
        log = self.folder / "projects" / "encoded" / f"{SESSION_B}.jsonl"
        with log.open("a") as handle:
            handle.write(json.dumps({"type": "assistant"}) + "\n")
        second = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.listing(second)
        self.assertEqual((second.cache.reads, second.cache.hits), (1, 2))

    def test_a_log_whose_time_changed_with_the_same_size_is_read_again(self):
        first = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.listing(first)
        first.save_cache()
        log = self.folder / "projects" / "encoded" / f"{SESSION_A}.jsonl"
        info = log.stat()
        os.utime(log, ns=(info.st_atime_ns, info.st_mtime_ns + 5_000_000_000))
        second = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.listing(second)
        self.assertEqual((second.cache.reads, second.cache.hits), (1, 2))

    def test_a_log_that_is_gone_leaves_the_listing_and_the_cache(self):
        first = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.listing(first)
        first.save_cache()
        (self.folder / "projects" / "encoded" / f"{SESSION_C}.jsonl").unlink()
        second = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.assertEqual([item[0] for item in self.listing(second)], [SESSION_A, SESSION_B])
        second.save_cache()
        self.assertNotIn(SESSION_C, self.cache.read_text())

    def test_the_cache_gives_what_a_full_read_gives(self):
        project = self.folder / "projects" / "encoded"
        late = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        (project / f"{late}.jsonl").write_text(
            json.dumps({"type": "queue-operation"}) + "\n" + json.dumps({"type": "summary"}) + "\n" + json.dumps({"sessionId": late, "cwd": "/workspace/late"}) + "\n"
        )
        (project / "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee.jsonl").write_text(json.dumps({"sessionId": SESSION_A, "cwd": "/workspace/other"}) + "\n")  # names another session: not listed
        (project / "notes.jsonl").write_text(json.dumps({"sessionId": SESSION_A}) + "\n")  # not a session log
        plain = self.listing(VERIFIER.ClaudeStore())
        cached = VERIFIER.ClaudeStore(cache_path=self.cache)
        self.assertEqual(self.listing(cached), plain)
        cached.save_cache()
        self.assertEqual(self.listing(VERIFIER.ClaudeStore(cache_path=self.cache)), plain, "and the same when it comes from the file")
        self.assertIn((late, "/workspace/late"), plain)
        self.assertEqual(len(plain), 4)

    def test_a_damaged_or_older_cache_is_ignored_and_an_unwritable_one_costs_nothing(self):
        for text in ("not json", json.dumps({"version": 0, "homes": {}}), json.dumps({"version": 1, "homes": {"x": ["no"]}}), json.dumps([1, 2])):
            self.cache.write_text(text)
            store = VERIFIER.ClaudeStore(cache_path=self.cache)
            self.assertEqual(len(store.records()), 3)
            self.assertEqual(store.cache.reads, 3, text)
        nowhere = VERIFIER.ClaudeStore(cache_path=self.home / "missing-folder" / "heads.json")
        self.assertEqual(len(nowhere.records()), 3)
        nowhere.save_cache()
        self.assertFalse((self.home / "missing-folder").exists())

    def test_the_cache_file_is_private_and_holds_no_conversation_text(self):
        store = VERIFIER.ClaudeStore(cache_path=self.cache)
        store.records()
        store.save_cache()
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        content = json.loads(self.cache.read_text())
        self.assertEqual(content["version"], 1)
        entry = next(iter(next(iter(content["homes"].values())).values()))
        self.assertEqual(len(entry), 4, "size, time, session id and cwd, nothing else")
        self.assertEqual([item.name for item in self.home.iterdir() if item.name.endswith(".tmp") or ".tmp" in item.name], [], "no temporary file is left")

    def test_a_frozen_store_lists_once_and_a_new_store_sees_a_new_log(self):
        frozen = VERIFIER.ClaudeStore(frozen=True)
        self.assertEqual(len(frozen.records()), 3)
        (self.folder / "projects" / "encoded" / "ffffffff-ffff-4fff-8fff-ffffffffffff.jsonl").write_text(json.dumps({"sessionId": "ffffffff-ffff-4fff-8fff-ffffffffffff", "cwd": "/w"}) + "\n")
        self.assertEqual(len(frozen.records()), 3, "the listing of this run does not change under it")
        self.assertEqual(len(VERIFIER.ClaudeStore().records()), 4)

    def test_one_run_reads_each_log_head_once_however_many_panes_it_looks_at(self):
        reads = []
        real = VERIFIER._log_head
        with patch.object(VERIFIER, "_log_head", side_effect=lambda path: (reads.append(path.name), real(path))[1]):
            with VERIFIER.shared_stores(self.cache):
                for session in (SESSION_A, SESSION_B, SESSION_C, SESSION_A, SESSION_B):
                    result = VERIFIER.verify_pane(pane("claude", session), adapter=Adapter())
                    self.assertEqual(result["status"], "native_verified")
        self.assertEqual(len(reads), 3, f"{reads}")
        with patch.object(VERIFIER, "_log_head", side_effect=AssertionError("a head was read though no log changed")):
            with VERIFIER.shared_stores(self.cache):
                self.assertEqual(VERIFIER.verify_pane(pane("claude", SESSION_A), adapter=Adapter())["status"], "native_verified")


class RegisteredIdentityTests(unittest.TestCase):
    """A pane whose registry record says it is verified, and whose process still reports the very session the record names, is not
    verified again from the logs: it kept taking 261 of the 286 seconds of every pass."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name)
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        live = patch.object(DIRS, "process_start_utc", return_value=None)
        live.start()
        self.addCleanup(live.stop)
        unread = patch.object(DIRS, "_read_process_environ", return_value=None)
        unread.start()
        self.addCleanup(unread.stop)
        self.folder = claude_config_folder(self.home, ".claude-personal", ids=(SESSION_A, SESSION_B))

    def record_of(self, value, **changes):
        record = REGISTRY._verified_record(value, VERIFIER.verify_pane(value, adapter=Adapter()))
        record.update(changes)
        return record

    def identified(self, value, record, **kwargs):
        return VERIFIER.registered_identity_result(value, record, adapter=kwargs.pop("adapter", Adapter()), **kwargs)

    def test_an_unchanged_pane_is_identified_from_its_record_and_gives_what_verification_gave(self):
        value = pane("claude", SESSION_A)
        record = self.record_of(value)
        result = self.identified(value, record)
        full = VERIFIER.verify_pane(value, adapter=Adapter())
        self.assertEqual(result["status"], full["status"])
        for field in ("client", "session_id", "pid", "process_start", "cwd", "config_dir"):
            self.assertEqual(getattr(result["candidate"], field), getattr(full["candidate"], field), field)
        self.assertEqual(sorted(result["candidate"].evidence), sorted(full["candidate"].evidence))
        self.assertTrue(result["registered"])
        self.assertEqual(REGISTRY._verified_record(value, result)["restore_source"], record["restore_source"])

    def test_a_pane_that_changed_is_not_identified_and_is_verified_in_full(self):
        value = pane("claude", SESSION_A)
        record = self.record_of(value)
        cases = {
            "Herdr reports another session (a /clear)": (pane("claude", SESSION_B), record, {}),
            "another process": (pane("claude", SESSION_A, pid=42), record, {}),
            "the process has another start": (value, record, {"adapter": Adapter(start="start-2")}),
            "the pane moved": (pane("claude", SESSION_A, cwd="/workspace/elsewhere"), record, {}),
            "the record was not verified": (value, {**record, "restore_policy": "manual_confirm"}, {}),
            "the record names another client": (value, {**record, "client": "codex"}, {}),
            "the record is archived": (value, {**record, "status": "archived"}, {}),
            "the pane is working": (pane("claude", SESSION_A, status="working"), record, {}),
            "no registered process": (value, {k: v for k, v in record.items() if k != "process_pid"}, {}),
            "an unknown source": (value, {**record, "restore_source": "manifest"}, {}),
            "no record": (value, None, {}),
        }
        for name, (candidate_pane, candidate_record, extra) in cases.items():
            self.assertIsNone(self.identified(candidate_pane, candidate_record, **extra), name)

    def test_a_session_whose_log_is_gone_is_not_identified(self):
        value = pane("claude", SESSION_A)
        record = self.record_of(value)
        (self.folder / "projects" / "encoded" / f"{SESSION_A}.jsonl").unlink()
        self.assertIsNone(self.identified(value, record))

    def test_a_pane_is_identified_by_its_command_line_or_its_pid_record_when_herdr_names_no_session(self):
        by_argv = pane("claude", argv=["claude", "--resume", SESSION_A])
        record = self.record_of(by_argv)
        self.assertEqual(record["restore_source"], "verifier_argv")
        self.assertEqual(self.identified(by_argv, record)["status"], "argv_verified")
        other = self.home / "second"
        other.mkdir()
        folder = claude_config_folder(other, ".claude-work", ids=(SESSION_C,), pid_records=((FAKE_PID, SESSION_C, "start-1"),))
        os.environ["CLAUDE_CONFIG_DIR"] = str(folder)
        by_pid = pane("claude")
        pid_record = self.record_of(by_pid)
        self.assertEqual(pid_record["restore_source"], "verifier_pid_record")
        self.assertEqual(self.identified(by_pid, pid_record)["status"], "pid_record_verified")
        self.assertIsNone(self.identified(pane("claude", argv=["claude", "--resume", SESSION_B]), pid_record), "a different command line is not the registered session")
        (folder / "sessions" / f"{FAKE_PID}.json").write_text(json.dumps({"pid": FAKE_PID, "sessionId": SESSION_B, "cwd": "/workspace/project", "procStart": "start-1"}))
        self.assertIsNone(self.identified(by_pid, pid_record), "the process now keeps another session in its pid record")

    def args(self, manifest, **extra):
        return SimpleNamespace(herdr_session="demo", client=None, apply=True, show_session_ids=False, manifest=str(manifest), diagnostic_session_paths=False, summary_only=False, **extra)

    def manifest_dir(self):
        state = self.home / "state"
        state.mkdir(mode=0o700, exist_ok=True)
        state.chmod(0o700)
        return state / "manifest.json"

    def test_the_unattended_pass_does_not_verify_an_identified_pane_again_and_still_refreshes_its_record(self):
        manifest = self.manifest_dir()
        value = pane("claude", SESSION_A)
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [value]), patch.object(REGISTRY, "snapshot_panes", return_value=[]), redirect_stdout(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest, skip_identified=True)), 0)
        first = json.loads(manifest.read_text())["panes"][0]
        self.assertEqual(first["restore_policy"], "verified")
        renamed = {**value, "label": "Renamed", "tab_label": "New tab"}
        output = io.StringIO()
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [renamed]), patch.object(
            REGISTRY, "verify_pane", side_effect=AssertionError("an identified pane was verified again")
        ), redirect_stdout(output):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest, skip_identified=True)), 0)
        text = output.getvalue()
        self.assertIn("identity unchanged since it was registered (no log read): 1", text)
        self.assertIn("apply result: written 1; skipped 0; initially verified 1", text)
        saved = json.loads(manifest.read_text())["panes"]
        self.assertEqual(len(saved), 1)
        self.assertEqual((saved[0]["pane_label"], saved[0]["tab_label"]), ("Renamed", "New tab"), "the record follows what Herdr shows now")
        for field in ("session_id", "restore_source", "process_pid", "process_start", "evidence", "config_dir"):
            self.assertEqual(saved[0].get(field), first.get(field), field)
        self.assertGreaterEqual(saved[0]["observed_at"], first["observed_at"], "the identity was seen again now")

    def test_a_pass_that_does_not_skip_verifies_every_pane_as_before(self):
        manifest = self.manifest_dir()
        value = pane("claude", SESSION_A)
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [value]), redirect_stdout(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest)), 0)
        calls = []
        real = VERIFIER.verify_pane
        output = io.StringIO()
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [value]), patch.object(
            REGISTRY, "verify_pane", side_effect=lambda candidate: (calls.append(1), real(candidate, adapter=Adapter()))[1]
        ), redirect_stdout(output):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest)), 0)
        self.assertEqual(len(calls), 3, "the first look, the live re-check and the final check")
        self.assertNotIn("identity unchanged", output.getvalue())

    def test_a_pane_that_got_a_new_session_is_verified_in_full_and_its_record_replaced(self):
        manifest = self.manifest_dir()
        value = pane("claude", SESSION_A)
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [value]), redirect_stdout(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest, skip_identified=True)), 0)
        cleared = pane("claude", SESSION_B)
        calls = []
        real = VERIFIER.verify_pane
        with patch.object(REGISTRY, "verifier_panes", side_effect=lambda session, only_pane=None: [cleared]), patch.object(
            REGISTRY, "verify_pane", side_effect=lambda candidate: (calls.append(1), real(candidate, adapter=Adapter()))[1]
        ), redirect_stdout(io.StringIO()):
            self.assertEqual(REGISTRY.verify_identity(self.args(manifest, skip_identified=True)), 0)
        self.assertTrue(calls, "a /clear is not an identified pane")
        self.assertEqual(json.loads(manifest.read_text())["panes"][0]["session_id"], SESSION_B)

    def test_the_live_recheck_of_one_pane_asks_for_that_panes_process_only(self):
        panes = [REGISTRY.PaneInfo("demo", f"w1:p{n}", "w1", "w1:t1", "/w", "/w", agent="claude", agent_status="idle") for n in (1, 2, 3)]
        asked = []

        def fake_json(arguments, session):
            asked.append(arguments)
            return {"result": {"process_info": {"foreground_processes": [{"pid": FAKE_PID, "argv": ["claude"]}]}}}

        with patch.object(REGISTRY, "snapshot_panes", return_value=panes), patch.object(REGISTRY, "run_json_for_session", side_effect=fake_json):
            everything = REGISTRY.verifier_panes("demo")
            asked_all = len(asked)
            asked.clear()
            one = REGISTRY.verifier_panes("demo", only_pane="w1:p2")
        self.assertEqual((len(everything), asked_all), (3, 3))
        self.assertEqual([item["pane_id"] for item in one], ["w1:p2"])
        self.assertEqual(asked, [["pane", "process-info", "--pane", "w1:p2"]])


if __name__ == "__main__":
    unittest.main()
