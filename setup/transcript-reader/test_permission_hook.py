"""python3 -I setup/transcript-reader/test_permission_hook.py

The permission hook (hooks/permission-hook.py): what it prints for each answer, what it sends over a node's unix socket, and how `install` writes and
brings up to date its settings.json entry. No hook file and no settings.json is written (permissions.test.js runs the whole command against a server,
on a Mac): the functions are called, and the reader is a stand-in on a unix socket in a folder of its own.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import socket
import tempfile
import threading
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("permission_hook", os.path.join(HERE, "hooks", "permission-hook.py"))
hook = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hook)

PAYLOAD = {"hook_event_name": "PermissionRequest", "session_id": "aaaaaaaa-1111-4111-8111-111111111111", "tool_name": "Bash", "tool_input": {"command": "ls"}}
MADE_UP = "not-a-real-value"  # stands where the reader's header value goes


class Answers(unittest.TestCase):
    def decision(self, answer):
        out = hook.decision_json(answer)
        return out and out["hookSpecificOutput"]["decision"]

    def test_allow_is_allow_and_nothing_else(self):
        self.assertEqual(self.decision({"status": "ok", "decision": "allow"}), {"behavior": "allow"})

    def test_a_question_or_a_plan_carries_its_input(self):
        given = {"questions": [], "answers": {"Which?": "Lake"}}
        self.assertEqual(self.decision({"decision": "allow", "updatedInput": given}), {"behavior": "allow", "updatedInput": given})
        for bad in ("text", [1], None):
            self.assertEqual(self.decision({"decision": "allow", "updatedInput": bad}), {"behavior": "allow"})

    def test_the_one_permission_update_is_ask_before_each_edit_and_is_built_here(self):
        out = self.decision({"decision": "allow", "updatedInput": {"plan": "p"}, "mode": "default"})
        self.assertEqual(out["updatedPermissions"], [{"type": "setMode", "mode": "default", "destination": "session"}])
        for mode in ("acceptEdits", "bypassPermissions", "plan", "", None, ["default"]):
            self.assertNotIn("updatedPermissions", self.decision({"decision": "allow", "mode": mode}))
        sent = {"decision": "allow", "updatedPermissions": [{"type": "addRules"}]}
        self.assertNotIn("updatedPermissions", self.decision(sent), "a permission update the reader sends is never passed on")

    def test_deny_and_no_answer(self):
        self.assertEqual(self.decision({"decision": "deny", "message": "No.", "interrupt": False}), {"behavior": "deny", "message": "No.", "interrupt": False})
        self.assertEqual(self.decision({"decision": "deny"})["interrupt"], True)
        self.assertEqual(len(self.decision({"decision": "deny", "message": "x" * 9000})["message"]), 4000)
        for answer in ({"decision": "none"}, {}, {"decision": "always"}):
            self.assertIsNone(hook.decision_json(answer))


class Waiting(unittest.TestCase):
    def test_the_wait_is_the_commands_own_or_the_old_one(self):
        saved = os.environ.pop("CONN_READER_HOOK_WAIT", None)
        try:
            self.assertEqual(hook.hook_wait(None), 630)
            self.assertEqual(hook.hook_wait("43260"), 43260)
            self.assertEqual(hook.hook_wait("soon"), 630)
            self.assertEqual(hook.hook_wait("1"), 5)
        finally:
            if saved is not None:
                os.environ["CONN_READER_HOOK_WAIT"] = saved

    def test_an_install_waits_longer_than_the_reader_holds(self):
        with open(os.path.join(HERE, "hooks", "ask-hold.json"), encoding="utf-8") as handle:
            held = json.load(handle)["away_hold_seconds"]
        self.assertEqual(hook.install_timeout(), held + 90)
        self.assertTrue(hook.command_line(hook.install_timeout()).endswith(f"permission-hook.py hook --wait {held + 60}"))


class StandIn:
    """The reader's side of one call, on a unix socket in a folder only this user can open."""

    def __init__(self, folder, status=200, body=b'{"status":"ok","decision":"allow"}'):
        self.path = os.path.join(folder, "r.sock")
        self.status, self.body, self.head, self.sent = status, body, "", b""
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(self.path)
        self.server.listen(1)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        client, _ = self.server.accept()
        with client:
            data = b""
            while b"\r\n\r\n" not in data:
                data += client.recv(65536)
            head, _, rest = data.partition(b"\r\n\r\n")
            self.head = head.decode("latin-1")
            length = int([line for line in self.head.split("\r\n") if line.lower().startswith("content-length:")][0].split(":")[1])
            while len(rest) < length:
                rest += client.recv(65536)
            self.sent = rest
            client.sendall(f"HTTP/1.1 {self.status} X\r\nContent-Type: application/json\r\nContent-Length: {len(self.body)}\r\nConnection: close\r\n\r\n".encode() + self.body)

    def close(self):
        self.thread.join(5)
        self.server.close()


class OverASocket(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="hk-", dir="/tmp")  # a socket address holds about 100 bytes
        os.chmod(self.folder, 0o700)

    def tearDown(self):
        for name in os.listdir(self.folder):
            os.unlink(os.path.join(self.folder, name))
        os.rmdir(self.folder)

    def post(self, **options):
        stand_in = StandIn(self.folder, **options)
        answer = hook.post((4321, MADE_UP, stand_in.path), PAYLOAD, 30)
        stand_in.close()
        os.unlink(stand_in.path)
        return stand_in, answer

    def test_the_call_goes_to_the_socket_with_the_hosts_port_and_how_long_it_waits(self):
        stand_in, answer = self.post()
        self.assertEqual(answer["decision"], "allow")
        lines = stand_in.head.split("\r\n")
        self.assertEqual(lines[0], "POST /api/transcript-reader/permission-ask HTTP/1.1")
        headers = dict((line.split(": ", 1)[0].lower(), line.split(": ", 1)[1]) for line in lines[1:])
        self.assertEqual(headers["host"], "localhost:4321")
        self.assertEqual(headers["x-transcript-reader-hook"], MADE_UP)
        self.assertEqual(headers["x-transcript-reader-hook-wait"], "30")
        self.assertNotIn("origin", headers)
        self.assertFalse([name for name in headers if name.startswith("sec-fetch")])
        self.assertEqual(json.loads(stand_in.sent), PAYLOAD)

    def test_a_whole_plan_comes_back(self):
        plan = "x" * 300_000
        _, answer = self.post(body=json.dumps({"decision": "allow", "updatedInput": {"plan": plan}}).encode())
        self.assertEqual(len(answer["updatedInput"]["plan"]), len(plan))

    def test_anything_else_leaves_the_dialog_alone(self):
        self.assertIsNone(self.post(status=403)[1])
        self.assertIsNone(self.post(body=b"<html>")[1])
        self.assertIsNone(self.post(body=b"[1]")[1])
        self.assertIsNone(hook.post((4321, MADE_UP, os.path.join(self.folder, "none.sock")), PAYLOAD, 5))

    def test_only_a_socket_of_this_users_in_a_folder_of_its_own(self):
        stand_in = StandIn(self.folder)
        self.assertTrue(hook.own_socket(stand_in.path))
        link = os.path.join(self.folder, "link.sock")
        os.symlink(stand_in.path, link)
        self.assertFalse(hook.own_socket(link))
        plain = os.path.join(self.folder, "plain")
        open(plain, "w", encoding="utf-8").close()
        self.assertFalse(hook.own_socket(plain))
        self.assertFalse(hook.own_socket(os.path.join(self.folder, "missing")))
        self.assertFalse(hook.own_socket("r.sock"))
        os.chmod(self.folder, 0o750)
        self.assertFalse(hook.own_socket(stand_in.path), "a folder others can open")
        os.chmod(self.folder, 0o700)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:  # let the stand-in's thread end
            client.connect(stand_in.path)
            client.sendall(b"POST / HTTP/1.1\r\nContent-Length: 0\r\n\r\n")
            client.recv(100)
        stand_in.close()

    def test_the_command_prints_the_decision_and_nothing_otherwise(self):
        saved = (hook.read_server, hook.post, hook.sys.stdin, hook.sys.stdout)
        try:
            for payload, answer, printed in ((PAYLOAD, {"decision": "allow"}, True), (PAYLOAD, {"decision": "none"}, False), (PAYLOAD, None, False),
                                             ({**PAYLOAD, "hook_event_name": "Notification"}, {"decision": "allow"}, False)):
                out = io.StringIO()
                hook.read_server = lambda: (1, MADE_UP, None)
                hook.post = lambda server, sent, wait, answer=answer: answer
                hook.sys.stdin = types.SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
                hook.sys.stdout = out
                self.assertEqual(hook.run_hook(), 0)
                self.assertEqual(bool(out.getvalue()), printed, (payload["hook_event_name"], answer))
        finally:
            hook.read_server, hook.post, hook.sys.stdin, hook.sys.stdout = saved


class Install(unittest.TestCase):
    """The install and status commands. The settings are held in memory: reading and writing settings.json are stood in for, because a file with a
    hook in it is one some security software takes for an attack."""

    def setUp(self):
        self.saved = (hook.load_settings, hook.write_settings)
        self.value, self.writes = {}, 0
        hook.load_settings = lambda config_dir: (os.path.join(config_dir, "settings.json"), self.read())

        def keep(path, before_exists, value):
            self.writes, self.value = self.writes + 1, value
            return ""

        hook.write_settings = keep

    def tearDown(self):
        hook.load_settings, hook.write_settings = self.saved

    def run_it(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(hook.main([*args, "--config-dir", HERE]), 0)  # any folder that is there: nothing in it is read or written
        return out.getvalue()

    def read(self):
        return json.loads(json.dumps(self.value))

    def entry(self):
        return self.read()["hooks"]["PermissionRequest"][-1]["hooks"][0]

    def test_a_new_install_writes_the_wait_and_the_matching_timeout(self):
        self.run_it("install", "--apply")
        self.assertEqual(self.entry(), {"type": "command", "command": hook.command_line(hook.install_timeout()), "timeout": hook.install_timeout()})
        self.assertIn("already there", self.run_it("install", "--apply"))
        self.assertTrue(self.run_it("status").strip().endswith("the hook is there"))
        self.assertEqual(self.writes, 1)

    def test_an_older_entry_is_brought_up_to_date_where_it_is(self):
        old = {"type": "command", "command": f"python3 -I {os.path.join(hook.HERE, 'permission-hook.py')} hook", "timeout": 660}
        other = {"matcher": "*", "hooks": [{"type": "command", "command": "python3 notify.py"}]}
        self.value = {"model": "x", "hooks": {"PermissionRequest": [{"matcher": "*", "hooks": [old]}, other]}}
        self.assertIn("an older entry: run install again", self.run_it("status"))
        self.assertIn("would update", self.run_it("install"))
        self.assertEqual(self.writes, 0, "a dry run writes nothing")
        self.run_it("install", "--apply")
        groups = self.read()["hooks"]["PermissionRequest"]
        self.assertEqual(len(groups), 2)
        self.assertEqual(groups[0]["hooks"][0]["timeout"], hook.install_timeout())
        self.assertEqual(groups[0]["hooks"][0]["command"], hook.command_line(hook.install_timeout()))
        self.assertEqual(groups[1], other)
        self.assertEqual(self.read()["model"], "x")

    def test_a_copy_of_the_script_in_another_folder_is_replaced_and_a_command_of_another_shape_is_left(self):
        elsewhere = {"type": "command", "command": "python3 -I /opt/old copy/hooks/permission-hook.py hook --wait 630", "timeout": 660}
        self.value = {"hooks": {"PermissionRequest": [{"matcher": "*", "hooks": [elsewhere]}]}}
        self.run_it("install", "--apply")
        self.assertEqual(self.entry()["command"], hook.command_line(hook.install_timeout()))
        own_way = {"type": "command", "command": "sh -c 'permission-hook.py'", "timeout": 5}
        self.value = {"hooks": {"PermissionRequest": [{"matcher": "*", "hooks": [own_way]}]}}
        self.assertIn("already there", self.run_it("install", "--apply"))
        self.assertEqual(self.entry(), own_way)


if __name__ == "__main__":
    unittest.main()
