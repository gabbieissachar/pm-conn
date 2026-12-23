#!/usr/bin/env python3
"""Checks for the copy-only move of a plain Claude session between machines (transfer.py and `transfer` in
workspace-organizer.py).

Two fixture machines live in one scratch folder, each with its own home folder (spelled differently), its own Claude
config folder, its own scratch copy of the tool (so its own archives) and its own git folders. The commands run through the
real command line. A restricted PATH holds only git and three stand-ins (`herdr`, `ssh`, `rsync`) that record any call and
fail: the whole run must leave that record empty, so no test reaches a real Herdr session or a real machine. The copy
between the machines is done by the test itself, as the owner would run the printed command.

Every session is made up (a few lines of text, no real conversation). Run from this folder:
    python3 test-transfer-cli.py
"""
import hashlib
import importlib.util
import io
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import tracemalloc
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import transfer as TRANSFER  # noqa: E402

ORGANIZER_PATH = HERE / "workspace-organizer.py"
SPEC = importlib.util.spec_from_file_location("workspace_organizer_for_transfer_tests", ORGANIZER_PATH)
ORGANIZER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ORGANIZER)

OWNER_STATE_ENV = "HERDR_ORGANIZER_OWNER_STATE_DIRS"
SID_ONE = "11111111-1111-4111-8111-111111111111"
SID_TWO = "22222222-2222-4222-8222-222222222222"
ARCHIVE = "20261214-100000-notes"
GIT = shutil.which("git")
GIT_ENV = {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
STAND_IN = "#!/bin/sh\necho \"$0 $*\" >> \"{log}\"\nexit 9\n"


def git(folder, *arguments):
    done = subprocess.run(
        [GIT, "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-C", str(folder), *arguments],
        capture_output=True, text=True, env={**os.environ, **GIT_ENV}, check=True,
    )
    return done.stdout.strip()


class Machine:
    """A fixture machine: a home folder, a Claude config folder and its own copy of the tool."""

    def __init__(self, root: Path, name: str, home_rel: str):
        self.name = name
        self.home = root / name / home_rel
        self.tool = root / name / "tool"
        self.home.mkdir(parents=True)
        self.tool.mkdir(parents=True)
        for script in ("workspace-organizer.py", "claude_config_dirs.py", "transfer.py"):
            shutil.copy(HERE / script, self.tool / script)
        (self.home / ".claude" / "projects").mkdir(parents=True)
        self.archives = self.tool / "state" / "workspace-organizer" / "archives"

    def archive(self, archive_id=ARCHIVE):
        return json.loads((self.archives / f"{archive_id}.json").read_text())

    def write_archive(self, archive, archive_id=ARCHIVE):
        self.archives.mkdir(parents=True, exist_ok=True)
        (self.archives / f"{archive_id}.json").write_text(json.dumps(archive, indent=2))

    def make_repo(self, relative: str) -> Path:
        folder = self.home / relative
        folder.mkdir(parents=True)
        git(folder, "init", "-q")
        (folder / "README").write_text("made up\n")
        git(folder, "add", "README")
        git(folder, "commit", "-q", "-m", "first")
        return folder

    def make_session(self, folder: Path, session_id: str, config: str = ".claude", side: bool = True, extra_lines: int = 3) -> Path:
        project = self.home / config / "projects" / TRANSFER.project_folder_name(str(folder))
        project.mkdir(parents=True, exist_ok=True)
        log = project / f"{session_id}.jsonl"
        lines = [{"type": "user", "cwd": str(folder), "sessionId": session_id, "message": "made up note"}]
        lines += [{"type": "assistant", "sessionId": session_id, "message": f"made up reply {n}"} for n in range(extra_lines)]
        log.write_text("".join(json.dumps(line) + "\n" for line in lines))
        if side:
            (project / session_id / "subagents").mkdir(parents=True)
            (project / session_id / "subagents" / "agent-1.jsonl").write_text('{"made": "up"}\n')
            (project / session_id / "tool-results").mkdir()
            (project / session_id / "tool-results" / "out.txt").write_text("made up output\n")
        return log


def pane(pane_id, cwd):
    return {"type": "pane", "pane_id": pane_id, "cwd": str(cwd)}


def claude_restore(pane_id, session_id, **more):
    return {
        "source_pane_id": pane_id, "client": "claude", "session_id": session_id,
        "resume_command": f"claude --resume {session_id}", "restore_status": "resumable", "restore_source": "process", **more,
    }


def make_archive(workspace_cwd, tabs, archive_id=ARCHIVE, session="src-session", status="archived"):
    return {
        "version": 1, "archive_id": archive_id, "status": status, "created_at": "2026-12-14T10:00:00+00:00",
        "archived_at": "2026-12-14T10:00:01+00:00", "herdr_session": session, "restore": {},
        "capture": {
            "workspace": {"source_workspace_id": "w1", "label": "notes", "focused": False, "cwd": str(workspace_cwd)},
            "tabs": tabs,
        },
    }


def tab(label, root, restores, index=0):
    return {
        "source_tab_id": f"w1:t{index + 1}", "label": label, "index": index, "focused": False,
        "layout": {"tab_id": f"w1:t{index + 1}", "root": root}, "agent_restores": restores,
    }


class Fixture(unittest.TestCase):
    """sigma (a Linux home) and mbp (another spelling), a restricted PATH and the record of forbidden calls."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="xfer-test-"))
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.forbidden = self.root / "forbidden-calls.log"
        for name in ("herdr", "ssh", "rsync"):
            (self.bin / name).write_text(STAND_IN.format(log=self.forbidden))
            (self.bin / name).chmod(0o755)
        (self.bin / "git").symlink_to(GIT)
        self.owner_state = self.root / "owner-state"
        self.owner_state.mkdir()
        self.sigma = Machine(self.root, "sigma", "home/userone")
        self.mbp = Machine(self.root, "mbp", "Users/usertwo")
        self.bundles = self.root / "copies"
        self.bundles.mkdir()

    def tearDown(self):
        self.assertFalse(self.forbidden.exists(), "a test reached herdr, ssh or rsync: " + (self.forbidden.read_text() if self.forbidden.exists() else ""))

    def run_cli(self, machine, *arguments, ok=True):
        environment = {
            "HOME": str(machine.home), "PATH": str(self.bin), "LANG": "C.UTF-8", "PYTHONDONTWRITEBYTECODE": "1",
            OWNER_STATE_ENV: str(self.owner_state), "CONN_TEST_NO_TAILNET": "1", **GIT_ENV,
        }
        done = subprocess.run(
            [sys.executable, str(machine.tool / "workspace-organizer.py"), *arguments],
            capture_output=True, text=True, env=environment, cwd=str(self.root), timeout=120,
        )
        if ok:
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        else:
            self.assertNotEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def source_with_one_session(self, label="notes"):
        """sigma holds one plain session in a clean git folder that mbp also holds (a clone)."""
        folder = self.sigma.make_repo("work/proj")
        clone = self.mbp.home / "work" / "proj"
        clone.parent.mkdir(parents=True)
        git(self.root, "clone", "-q", str(folder), str(clone))
        self.sigma.make_session(folder, SID_ONE)
        archive = make_archive(folder, [tab(label, pane("w1:p1", folder), [claude_restore("w1:p1", SID_ONE)])])
        self.sigma.write_archive(archive)
        return folder, clone

    def export(self, machine=None, target="mbp", source="sigma", **options):
        machine = machine or self.sigma
        out = self.bundles / "bundle-out"
        arguments = ["transfer", "export", "--archive", ARCHIVE, "--from", source, "--to", target, "--out", str(out)]
        if options.get("preview"):
            return self.run_cli(machine, *arguments, ok=options.get("ok", True))
        output = self.run_cli(machine, *arguments, "--execute", "--confirm", TRANSFER.confirm_text(ARCHIVE, target), ok=options.get("ok", True))
        return out, output

    def copy_bundle(self, out):
        destination = self.bundles / "bundle-in"
        shutil.copytree(out, destination)
        return destination

    def pin(self, bundle):
        """The manifest hash the owner reads on the source and types on the target."""
        return TRANSFER.sha256_file(bundle / "manifest.json")[1]

    def change_manifest(self, bundle, change):
        """Edit the manifest as an attacker who also knows the new hash would; returns the new manifest."""
        path = bundle / "manifest.json"
        manifest = json.loads(path.read_text())
        change(manifest)
        path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        return manifest

    def import_args(self, bundle, machine="mbp", extra=()):
        return ["transfer", "import", "--bundle", str(bundle), "--machine", machine, "--target-session", "dst-session",
                "--manifest-sha256", self.pin(bundle), *extra]

    def import_bundle(self, bundle, ok=True, machine="mbp", target=None, extra=()):
        target = target or self.mbp
        manifest = json.loads((bundle / "manifest.json").read_text())
        return self.run_cli(
            target, *self.import_args(bundle, machine, ("--receipt-out", str(self.bundles / "receipt.json"), *extra)),
            "--execute", "--confirm", manifest["bundle_id"], ok=ok,
        )


class PureFunctionTests(unittest.TestCase):
    def test_machine_ids_and_the_work_mac(self):
        TRANSFER.check_machines("sigma", "mbp")
        for source, target in (("mac", "sigma"), ("sigma", "mac"), ("sigma", "sigma"), ("Sigma", "mbp"), ("sigma", ""), (None, "mbp")):
            with self.assertRaises(TRANSFER.TransferError, msg=(source, target)):
                TRANSFER.check_machines(source, target)
        with self.assertRaisesRegex(TRANSFER.TransferError, "S8"):
            TRANSFER.check_machines("mac", "mbp")

    def test_the_confirm_text_and_the_warning_name_who_can_read_the_transcript(self):
        self.assertEqual(TRANSFER.confirm_text("a-1", "sigma"), "move a-1 to sigma")
        warning = TRANSFER.warning_text("sigma")
        self.assertIn("administrators of sigma-1 can read the transcript", warning)
        self.assertIn("without --force", warning)
        self.assertIn("administrators of the MacBook", TRANSFER.warning_text("mbp"))

    def test_the_folder_name_follows_the_physical_path(self):
        self.assertEqual(TRANSFER.project_folder_name("/home/userone/work/my.proj"), "-home-userone-work-my-proj")
        self.assertEqual(TRANSFER.project_folder_name("/Users/usertwo/work/my.proj"), "-Users-usertwo-work-my-proj")

    def test_path_mapping_swaps_the_home_prefix_only_at_a_folder_boundary(self):
        mapped = lambda path: TRANSFER.map_path(path, "/home/userone", "/Users/usertwo")  # noqa: E731
        self.assertEqual(mapped("/home/userone"), "/Users/usertwo")
        self.assertEqual(mapped("/home/userone/work/x"), "/Users/usertwo/work/x")
        self.assertEqual(mapped("/home/userone2/work"), "/home/userone2/work")
        self.assertEqual(mapped("/srv/data"), "/srv/data")

    def test_clean_paths_refuse_what_could_escape(self):
        for bad in ("relative", "/a/../b", "/a/./b", "/a//b", "/a/\x00b", "", None, 5):
            self.assertIsNone(TRANSFER.clean_absolute(bad), bad)
        self.assertEqual(TRANSFER.clean_absolute("/a/b"), "/a/b")
        for bad in ("../x", "/x", "a/../b", "a//b", "a/./b", "", None):
            self.assertIsNone(TRANSFER.clean_relative(bad), bad)
        self.assertEqual(TRANSFER.clean_relative("subagents/agent-1.jsonl"), "subagents/agent-1.jsonl")

    def test_the_agent_note_only_when_a_path_of_the_history_changed(self):
        self.assertEqual(TRANSFER.agent_note("sigma", "mbp", "/h/a", "/h/a", "/h/a/x", "c" * 40, "c" * 40), "")
        note = TRANSFER.agent_note("sigma", "mbp", "/home/userone", "/Users/usertwo", "/Users/usertwo/work/x", None, None)
        self.assertIn("moved from sigma-1 to the MacBook", note)
        self.assertIn("/home/userone now start with /Users/usertwo", note)
        self.assertIn("/Users/usertwo/work/x", note)
        self.assertIn("abcdef012345", TRANSFER.agent_note("sigma", "mbp", "/h", "/h", "/h/x", "a" * 12 + "0" * 28, "abcdef012345" + "0" * 28))

    def test_the_printed_copy_uses_the_one_ssh_option_set_and_never_a_reverse_forward(self):
        push = TRANSFER.copy_command("/tmp/b", "sigma", "/home/userone/in")
        pull = TRANSFER.copy_command("/tmp/here", "sigma", "/home/userone/out", pull=True)
        for line in (push, pull):
            words = shlex.split(line)
            self.assertEqual(words[0], "rsync")
            transport = shlex.split(words[words.index("-e") + 1])
            self.assertEqual(transport[0], "ssh")
            self.assertEqual([transport[i + 1] for i, word in enumerate(transport) if word == "-o"], list(TRANSFER.SSH_OPTIONS))
            self.assertNotIn("-R", transport)
            self.assertIn("StrictHostKeyChecking=yes", transport)
            self.assertIn("ForwardAgent=no", transport)
        self.assertTrue(push.endswith("sigma:/home/userone/in"))
        self.assertIn("sigma:/home/userone/out", pull)
        for alias in ("a b", "a;b", "-oProxyCommand=x", "", "a$(x)"):
            with self.assertRaises(TRANSFER.TransferError, msg=alias):
                TRANSFER.copy_command("/tmp/b", alias, "/x")
        with self.assertRaises(TRANSFER.TransferError):
            TRANSFER.copy_command("/tmp/b", "sigma", "/x/../y")

    def test_files_and_folders_are_private_from_the_first_byte_whatever_the_umask(self):
        directory = Path(tempfile.mkdtemp(prefix="xfer-mode-"))
        self.addCleanup(shutil.rmtree, directory, ignore_errors=True)
        source = directory / "log.jsonl"
        source.write_text("made up\n")
        previous = os.umask(0)
        try:
            # chmod is made to fail: the modes must come from creation, not from narrowing afterwards
            with patch("os.chmod", side_effect=AssertionError("narrowed after creation")):
                TRANSFER.copy_streaming(source, directory / "a" / "b" / "out.jsonl")
                TRANSFER.write_json_file(directory / "c" / "d.json", {"a": 1})
        finally:
            os.umask(previous)
        for folder in ("a", "a/b", "c"):
            self.assertEqual((directory / folder).stat().st_mode & 0o777, 0o700, folder)
        for name in ("a/b/out.jsonl", "c/d.json"):
            self.assertEqual((directory / name).stat().st_mode & 0o777, 0o600, name)

    def test_a_large_log_is_copied_in_chunks_not_read_whole(self):
        directory = Path(tempfile.mkdtemp(prefix="xfer-big-"))
        self.addCleanup(shutil.rmtree, directory, ignore_errors=True)
        source = directory / "big.jsonl"
        with open(source, "wb") as handle:
            for _ in range(41):
                handle.write(b"x" * (1 << 20))
        tracemalloc.start()
        size, digest = TRANSFER.copy_streaming(source, directory / "out" / "big.jsonl")
        peak = tracemalloc.get_traced_memory()[1]
        tracemalloc.stop()
        self.assertEqual(size, 41 << 20)
        self.assertEqual(TRANSFER.sha256_file(directory / "out" / "big.jsonl"), (size, digest))
        self.assertLess(peak, 8 << 20, "the copy held the log in memory")

    def test_a_git_remote_loses_the_user_and_password_of_its_url_before_it_is_printed_or_written(self):
        folder = Path(tempfile.mkdtemp(prefix="xfer-remote-"))
        self.addCleanup(shutil.rmtree, folder, ignore_errors=True)
        cases = (
            ("https://someone:not-a-real-word@git.example.invalid/x.git", "https://git.example.invalid/x.git"),
            ("https://someone@git.example.invalid:8443/x.git", "https://git.example.invalid:8443/x.git"),
            ("https://someone:not@a-real-word@git.example.invalid/x.git", "https://git.example.invalid/x.git"),
            ("https://git.example.invalid/x.git", "https://git.example.invalid/x.git"),
            ("git@git.example.invalid:org/x.git", "git@git.example.invalid:org/x.git"),
            ("/srv/git/x.git", "/srv/git/x.git"),
        )
        for number, (remote, shown) in enumerate(cases):
            def fake_git(path, arguments, remote=remote):
                answers = {
                    "rev-parse HEAD": (0, "a" * 40),
                    "rev-parse --abbrev-ref HEAD": (0, "main"),
                    "remote get-url origin": (0, remote),
                    "status --porcelain": (0, ""),
                }
                return answers[" ".join(arguments)]

            info = TRANSFER.inspect_folder(str(folder), git=fake_git)
            self.assertEqual(info["remote"], shown, remote)
            plan = {"archive_id": ARCHIVE, "from": "sigma", "to": "mbp", "source_home": "/home/userone", "sessions": [], "folders": [info], "problems": []}
            self.assertEqual(TRANSFER.export_summary(plan)["working_folders"][0]["remote"], shown)
            out_dir = folder / f"bundle-{number}"
            manifest = TRANSFER.write_bundle(plan, make_archive(folder, []), out_dir, f"{ARCHIVE}.to-mbp.20261214T100000Z")
            self.assertEqual(manifest["folders"][0]["remote"], shown)
            self.assertEqual(json.loads((out_dir / TRANSFER.MANIFEST_NAME).read_text())["folders"][0]["remote"], shown)

    def test_the_manifest_that_is_parsed_is_the_manifest_that_is_hashed(self):
        bundle = Path(tempfile.mkdtemp(prefix="xfer-pin-"))
        self.addCleanup(shutil.rmtree, bundle, ignore_errors=True)
        versions = {
            name: json.dumps({"version": TRANSFER.MANIFEST_VERSION, "marker": name}).encode() for name in ("original", "swapped")
        }
        path = bundle / TRANSFER.MANIFEST_NAME
        path.write_bytes(versions["original"])
        real_open = io.open

        def swapping_open(file, mode="r", *arguments, **options):
            handle = real_open(file, mode, *arguments, **options)
            if str(file) == str(path) and "r" in mode:
                (bundle / "replacement").write_bytes(versions["swapped"])
                os.replace(bundle / "replacement", path)
            return handle

        with patch("io.open", swapping_open), patch("builtins.open", swapping_open):
            manifest, digest = TRANSFER.read_manifest(bundle)
        self.assertEqual(digest, hashlib.sha256(versions[manifest["marker"]]).hexdigest())


class ParserTests(unittest.TestCase):
    """A hand-made Namespace skips the parser: every command is parsed from a command line here."""

    def parse(self, *arguments):
        return ORGANIZER.parser().parse_args(list(arguments))

    def test_export_import_and_mark_parse(self):
        export = self.parse("transfer", "export", "--archive", "a", "--from", "sigma", "--to", "mbp")
        self.assertEqual((export.source, export.target, export.execute, export.out, export.ssh_alias), ("sigma", "mbp", False, None, None))
        self.assertTrue(callable(export.func))
        imported = self.parse("transfer", "import", "--bundle", "/b", "--machine", "mbp", "--target-session", "s", "--manifest-sha256", "ab" * 32, "--execute", "--confirm", "id")
        self.assertEqual((imported.bundle, imported.machine, imported.target_session, imported.confirm), ("/b", "mbp", "s", "id"))
        self.assertEqual(imported.manifest_sha256, "ab" * 32)
        mark = self.parse("transfer", "mark", "--archive", "a", "--receipt", "/r.json")
        self.assertEqual((mark.archive, mark.receipt, mark.execute), ("a", "/r.json", False))

    def test_a_missing_step_or_machine_is_a_usage_error(self):
        for arguments in (["transfer"], ["transfer", "export", "--archive", "a"], ["transfer", "import", "--bundle", "/b"],
                          ["transfer", "import", "--bundle", "/b", "--machine", "mbp", "--target-session", "s"]):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                self.parse(*arguments)

    def test_the_one_line_form_needs_no_step_name(self):
        for arguments in (["transfer", "--from", "mbp", "--to", "sigma", "a"], ["transfer", "a", "--from", "mbp", "--to", "sigma"],
                          ["transfer", "move", "a", "--from", "mbp", "--to", "sigma"]):
            parsed = self.parse(*arguments)
            self.assertEqual((parsed.archive, parsed.source, parsed.target, parsed.transfer_step), ("a", "mbp", "sigma", "move"), arguments)
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self.parse("transfer", "--from", "mbp", "a")

    def test_restore_still_parses_force(self):
        self.assertTrue(self.parse("restore", "--archive", "a", "--force").force)


class RestoreRefusalTests(Fixture):
    def archive_in(self, status):
        archive = make_archive("/tmp/x", [], status=status)
        if status == "transferred":
            archive["transfer"] = {"state": "transferred", "to": "mbp", "at": "2026-12-14T11:00:00+00:00"}
        self.sigma.write_archive(archive)

    def restore_args(self, *extra):
        return ORGANIZER.parser().parse_args(["--session", "s", "restore", "--archive", ARCHIVE, "--execute", "--confirm", ARCHIVE, *extra])

    def test_restore_refuses_a_transferred_archive_without_force_and_goes_on_with_it(self):
        self.archive_in("transferred")
        reached = RuntimeError("reached the live snapshot")
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives), patch.object(ORGANIZER, "session_snapshot", side_effect=reached) as snapshot:
            with self.assertRaisesRegex(ORGANIZER.OrganizerError, "was moved to mbp at 2026-12-14T11:00:00.*one session on two machines"):
                ORGANIZER.restore_archive(self.restore_args())
            snapshot.assert_not_called()
            with self.assertRaises(RuntimeError) as caught:
                ORGANIZER.restore_archive(self.restore_args("--force"))
            self.assertIs(caught.exception, reached)

    def test_the_other_unknown_statuses_are_still_refused_even_with_force(self):
        self.archive_in("prepared")
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives):
            with self.assertRaisesRegex(ORGANIZER.OrganizerError, "'prepared' state and cannot be restored"):
                ORGANIZER.restore_archive(self.restore_args("--force"))

    def test_the_restore_command_line_refuses_a_transferred_archive(self):
        self.archive_in("transferred")
        # The refusal comes before anything else, so a preview shows it; an --execute run would first ask Herdr about worker
        # records, which the stand-in on the restricted PATH would record as a forbidden call.
        output = self.run_cli(self.sigma, "--session", "s", "restore", "--archive", ARCHIVE, ok=False)
        self.assertIn("was moved to mbp", output)

    def test_a_group_counts_a_transferred_member_apart_from_the_ones_it_does_not_know(self):
        members = []
        for index, status in enumerate(("archived", "transferred", "close_failed")):
            archive_id = f"20261214-10000{index}-notes"
            self.sigma.write_archive(make_archive("/tmp/x", [], archive_id=archive_id, status=status), archive_id)
            members.append({"archive_id": archive_id, "workspace_id": f"w{index}", "workspace_label": f"Ws {index}"})
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives):
            summary = ORGANIZER.batch_summary({"batch_id": "batch-1", "members": members, "skipped": []})
        self.assertEqual(
            summary["counts"],
            {"archived": 1, "restored": 0, "restore_partial": 0, "deleted": 0, "transferred": 1, "other": 1, "skipped": 0},
        )


class MoveStepsTests(Fixture):
    """`transfer --from --to <archive>` prints the whole move. The printed lines are then run as the owner would: a line
    for this machine as it is, an ssh line the way sshd runs it (the last word handed to a shell) in the other fixture's
    home, and an rsync line as a plain copy. No real ssh or rsync is started."""

    def setUp(self):
        super().setUp()
        for name, target in (("python3", sys.executable), ("mkdir", shutil.which("mkdir"))):
            (self.bin / name).symlink_to(target)
        # the far command asks for a login shell; this one reads no profile, so the restricted PATH stays
        self.shell = self.bin / "plain-shell"
        self.shell.write_text('#!/bin/sh\nshift\nexec /bin/sh -c "$1"\n')
        self.shell.chmod(0o755)

    def configure(self, here, far, tier="private", link=True, **entry):
        fleet = here.home / ".config" / "fleet"
        fleet.mkdir(parents=True, exist_ok=True)
        (fleet / "machine.json").write_text(json.dumps({"id": here.name, "tier": tier}))
        if link:
            (fleet / "links.json").write_text(json.dumps({"links": [{"id": far.name, "tier": "shared", "ssh": f"{far.name}-alias", **entry}]}))
        # the far machine's copy of the code, where the links file says nothing: ~/workspace/conn
        setup = far.home / "workspace" / "conn" / "setup"
        setup.mkdir(parents=True, exist_ok=True)
        if not (setup / "herdr").exists():
            (setup / "herdr").symlink_to(far.tool)

    def steps(self, output):
        """The command lines of each numbered step."""
        found = []
        for line in output.splitlines():
            if line[:1].isdigit():
                found.append([])
            elif found and line.startswith("   "):
                found[-1].append(line.strip())
        return found

    def run_line(self, line, here, far, ok=True):
        words = shlex.split(line)
        if words[0] == "rsync":
            source, destination = words[-2], words[-1]

            def path(word):
                if word.startswith(f"{far.name}-alias:"):
                    return word.split(":", 1)[1].replace("~", str(far.home), 1)
                return word

            origin, target = Path(path(source)), Path(path(destination))
            if origin.is_dir():
                shutil.copytree(origin, target if source.endswith("/") else target / origin.name, dirs_exist_ok=True)
            else:
                shutil.copy(origin, target)
            return ""
        machine = far if words[0] == "ssh" else here
        environment = {
            "HOME": str(machine.home), "PATH": str(self.bin), "SHELL": str(self.shell), "LANG": "C.UTF-8",
            "PYTHONDONTWRITEBYTECODE": "1", OWNER_STATE_ENV: str(self.owner_state), "CONN_TEST_NO_TAILNET": "1", **GIT_ENV,
        }
        if words[0] == "ssh":
            self.assertEqual([words[i + 1] for i, word in enumerate(words) if word == "-o"], list(TRANSFER.SSH_OPTIONS))
            self.assertEqual(words[-2], f"{far.name}-alias")
            command = ["/bin/sh", "-c", words[-1]]
        else:
            command = words
        done = subprocess.run(command, capture_output=True, text=True, env=environment, cwd=str(machine.home), timeout=120)
        if ok:
            self.assertEqual(done.returncode, 0, line + "\n" + done.stdout + done.stderr)
        return done.stdout + done.stderr

    def follow(self, steps, here, far):
        """Run every step but the last (the restore asks Herdr), filling the words in capitals from what was printed."""
        values = {"HERDR_SESSION": "dst-session"}
        for lines in steps[:-1]:
            for line in lines:
                for word, value in values.items():
                    line = line.replace(word, value)
                output = self.run_line(line, here, far)
                if "Manifest SHA-256" in output:
                    values["MANIFEST_SHA256"] = output.split("so a bundle changed on the way is refused): ")[1].split()[0]
                if '"bundle_id"' in output:
                    values["BUNDLE_ID"] = json.JSONDecoder().raw_decode(output[output.index("{"):])[0]["bundle_id"]

    def move(self, here, *extra, source="sigma", target="mbp", ok=True):
        return self.run_cli(here, "transfer", "--from", source, "--to", target, ARCHIVE, *extra, ok=ok)

    def assert_moved(self):
        self.assertEqual(self.sigma.archive()["status"], "transferred")
        self.assertEqual(self.mbp.archive()["herdr_session"], "dst-session")
        folder = TRANSFER.project_folder_name(str(self.mbp.home / "work" / "proj"))
        self.assertTrue((self.mbp.home / ".claude" / "projects" / folder / f"{SID_ONE}.jsonl").is_file())

    def test_the_printed_steps_move_a_session_that_is_here(self):
        self.source_with_one_session()
        self.configure(self.sigma, self.mbp)
        before = (self.sigma.archives / f"{ARCHIVE}.json").read_text()
        output = self.move(self.sigma)
        self.assertIn("administrators of the MacBook can read the transcript", output)
        self.assertIn("Nothing has been changed or copied", output)
        self.assertEqual((self.sigma.archives / f"{ARCHIVE}.json").read_text(), before)
        self.assertFalse((self.sigma.tool / "state" / "workspace-organizer" / "transfers").exists())
        steps = self.steps(output)
        self.follow(steps, self.sigma, self.mbp)
        self.assert_moved()
        self.assertIn(f"--session dst-session restore --archive {ARCHIVE} --resume-agents", steps[-1][0].replace("HERDR_SESSION", "dst-session"))

    def test_the_printed_steps_move_a_session_that_is_on_the_other_machine(self):
        self.source_with_one_session()
        self.configure(self.mbp, self.sigma)
        output = self.move(self.mbp)
        self.assertIn("The copy on sigma-1 stays, but it can no longer be restored there", output)
        self.follow(self.steps(output), self.mbp, self.sigma)
        self.assert_moved()

    def test_an_import_line_with_the_session_left_unfilled_is_refused(self):
        self.source_with_one_session()
        out, _ = self.export()
        arguments = self.import_args(self.copy_bundle(out))
        arguments[arguments.index("dst-session")] = "HERDR_SESSION"
        self.assertIn("Replace HERDR_SESSION", self.run_cli(self.mbp, *arguments, ok=False))

    def test_the_steps_can_be_started_again_after_a_try_that_stopped(self):
        self.source_with_one_session()
        self.configure(self.sigma, self.mbp)
        first = self.steps(self.move(self.sigma))
        self.run_line(first[0][0], self.sigma, self.mbp)
        time.sleep(1.1)  # the folder name carries the second it was printed
        second = self.steps(self.move(self.sigma))
        self.assertNotEqual(first[0], second[0])
        self.follow(second, self.sigma, self.mbp)
        self.assert_moved()

    def test_a_refusal_of_an_archive_that_is_here_shows_before_any_step(self):
        folder, _clone = self.source_with_one_session()
        self.configure(self.sigma, self.mbp)
        (folder / "untracked").write_text("made up\n")
        output = self.move(self.sigma, ok=False)
        self.assertIn("cannot be moved", output)
        self.assertNotIn("rsync", output)

    def test_it_runs_only_on_a_private_end_of_the_move_it_can_name(self):
        self.source_with_one_session()
        self.assertIn("does not say which machine this is", self.move(self.sigma, ok=False))
        self.configure(self.sigma, self.mbp, tier="shared")
        self.assertIn("is not private", self.move(self.sigma, ok=False))
        self.configure(self.sigma, self.mbp)
        self.assertIn("neither --from nor --to", self.move(self.sigma, source="mbp", target="other", ok=False))
        self.assertIn("other Mac", self.move(self.sigma, target="mac", ok=False))
        self.assertIn("same machine", self.move(self.sigma, target="sigma", ok=False))

    def test_the_other_end_comes_from_the_links_file(self):
        self.source_with_one_session()
        self.configure(self.sigma, self.mbp, link=False)
        self.assertIn("has no link to 'mbp'", self.move(self.sigma, ok=False))
        self.configure(self.sigma, self.mbp, dest="/srv/conn copy")
        self.assertIn("must be a plain path", self.move(self.sigma, ok=False))
        self.configure(self.sigma, self.mbp, ssh="book", dest="/srv/conn")
        output = self.move(self.sigma)
        self.assertIn("/srv/conn/setup/herdr/workspace-organizer.py", output)
        self.assertIn("book", output)
        self.configure(self.sigma, self.mbp, ssh="-oProxyCommand=x")
        self.assertIn("plain name", self.move(self.sigma, ok=False))


class ExportTests(Fixture):
    def test_the_preview_prints_the_warning_and_the_confirm_text_and_writes_nothing(self):
        self.source_with_one_session()
        before = (self.sigma.archives / f"{ARCHIVE}.json").read_text()
        output = self.export(preview=True)
        self.assertIn("administrators of the MacBook can read the transcript", output)
        self.assertIn(f"--confirm 'move {ARCHIVE} to mbp'", output)
        self.assertIn(SID_ONE, output)
        self.assertFalse((self.bundles / "bundle-out").exists())
        self.assertFalse((self.sigma.tool / "state" / "workspace-organizer" / "transfers").exists())
        self.assertEqual((self.sigma.archives / f"{ARCHIVE}.json").read_text(), before)

    def test_a_copy_of_the_tool_without_transfer_py_still_runs_the_other_commands(self):
        """Other suites copy only the organizer and claude_config_dirs.py: transfer.py loads only inside a transfer command."""
        (self.sigma.tool / "transfer.py").unlink()
        self.sigma.write_archive(make_archive("/tmp/x", []))
        listing = json.loads(self.run_cli(self.sigma, "list-archives"))
        self.assertEqual(listing[0]["archive_id"], ARCHIVE)

    def test_a_path_with_a_space_still_finishes_the_export_and_names_what_it_could_not_print(self):
        self.source_with_one_session()
        out = self.bundles / "a folder with spaces"
        output = self.run_cli(
            self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(out), "--ssh-alias", "sigma",
            "--remote-dir", "/srv/in", "--execute", "--confirm", TRANSFER.confirm_text(ARCHIVE, "mbp"),
        )
        self.assertTrue((out / "manifest.json").is_file())
        self.assertIn("copy it by hand", output)
        self.assertIn("rsync -a --partial -e", output)
        self.assertIn("Manifest SHA-256", output)
        self.assertIn(TRANSFER.sha256_file(out / "manifest.json")[1], output)

    def test_a_bad_ssh_alias_or_remote_dir_stops_before_anything_is_written(self):
        self.source_with_one_session()
        for option in (("--ssh-alias", "a b"), ("--remote-dir", "/x/../y"), ("--remote-dir", "a b")):
            for execute in (False, True):
                tail = ["--execute", "--confirm", TRANSFER.confirm_text(ARCHIVE, "mbp")] if execute else []
                output = self.run_cli(
                    self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / "bad"), *option, *tail, ok=False,
                )
                self.assertRegex(output, "ssh alias|remote folder")
        self.assertFalse((self.bundles / "bad").exists())
        self.assertNotIn("transfer", self.sigma.archive())

    def test_an_existing_out_folder_is_a_clear_error_and_is_left_alone(self):
        self.source_with_one_session()
        (self.bundles / "taken").mkdir()
        (self.bundles / "taken" / "keep.txt").write_text("mine\n")
        output = self.run_cli(
            self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / "taken"),
            "--execute", "--confirm", TRANSFER.confirm_text(ARCHIVE, "mbp"), ok=False,
        )
        self.assertIn("file error", output)
        self.assertNotIn("Traceback", output)
        self.assertEqual((self.bundles / "taken" / "keep.txt").read_text(), "mine\n")
        self.assertNotIn("transfer", self.sigma.archive())

    def test_a_bundle_that_fails_half_way_is_removed(self):
        out = self.bundles / "half"
        plan = {"problems": [], "from": "sigma", "to": "mbp", "archive_id": ARCHIVE, "source_home": str(self.sigma.home), "folders": [],
                "sessions": [{"session_id": SID_ONE, "cwd": "/x", "config_dir": None, "transcript": self.root / "no-such-log.jsonl", "side_files": []}]}
        with self.assertRaises(FileNotFoundError):
            TRANSFER.write_bundle(plan, make_archive("/x", []), out, "half-bundle")
        self.assertFalse(out.exists())

    def test_a_restore_of_an_exported_archive_is_refused_until_the_move_is_finished_or_forced(self):
        self.source_with_one_session()
        self.export()
        reached = RuntimeError("reached the live snapshot")
        args = lambda *extra: ORGANIZER.parser().parse_args(["--session", "s", "restore", "--archive", ARCHIVE, "--execute", "--confirm", ARCHIVE, *extra])  # noqa: E731
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives), patch.object(ORGANIZER, "session_snapshot", side_effect=reached):
            with self.assertRaisesRegex(ORGANIZER.OrganizerError, "exported to mbp and the move is not finished.*transfer mark.*restore --force --resume-agents"):
                ORGANIZER.restore_archive(args())
            with self.assertRaises(RuntimeError):
                ORGANIZER.restore_archive(args("--force"))

    def test_a_restore_after_a_forced_restore_cancelled_the_move_is_not_held_by_the_move(self):
        self.source_with_one_session()
        self.export()
        reached = RuntimeError("reached the live snapshot")
        args = ORGANIZER.parser().parse_args(["--session", "s", "restore", "--archive", ARCHIVE, "--resume-agents", "--execute", "--confirm", ARCHIVE])
        archive = self.sigma.archive()
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives), patch.object(ORGANIZER, "session_snapshot", side_effect=reached):
            archive["status"] = "restore_partial"
            self.sigma.write_archive(archive)
            with self.assertRaises(RuntimeError) as caught:
                ORGANIZER.restore_archive(args)
            self.assertIs(caught.exception, reached)
            archive["status"] = "restored"
            self.sigma.write_archive(archive)
            with self.assertRaisesRegex(ORGANIZER.OrganizerError, "already restored"):
                ORGANIZER.restore_archive(args)

    def test_a_tab_restore_of_an_exported_archive_is_refused_before_herdr_is_asked(self):
        self.source_with_one_session()
        self.export()
        for command in ("restore-tab", "restore-tabs"):
            # The command line, as a person runs it: a Herdr call would reach the stand-in and fail the run (tearDown).
            output = self.run_cli(self.sigma, "--session", "s", command, "--archive", ARCHIVE, "--tab", "w1:t1", "--to-workspace", "w1", ok=False)
            self.assertRegex(output, "exported to mbp and the move is not finished.*transfer mark.*restore --force --resume-agents", command)

    def test_a_tab_restore_goes_on_once_a_forced_restore_cancelled_the_move(self):
        self.source_with_one_session()
        self.export()
        archive = self.sigma.archive()
        archive["status"] = "restore_partial"
        self.sigma.write_archive(archive)
        reached = RuntimeError("reached the live snapshot")
        args = ORGANIZER.parser().parse_args(["--session", "s", "restore-tabs", "--archive", ARCHIVE, "--tab", "w1:t1", "--to-workspace", "w1"])
        with patch.object(ORGANIZER, "ARCHIVE_DIR", self.sigma.archives), patch.object(ORGANIZER, "session_snapshot", side_effect=reached):
            with self.assertRaises(RuntimeError) as caught:
                ORGANIZER.restore_archived_tabs(args)
        self.assertIs(caught.exception, reached)

    def test_a_wrong_confirm_text_writes_nothing(self):
        self.source_with_one_session()
        output = self.run_cli(
            self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / "o"),
            "--execute", "--confirm", ARCHIVE, ok=False,
        )
        self.assertIn(f"requires --confirm 'move {ARCHIVE} to mbp'", output)
        self.assertFalse((self.bundles / "o").exists())

    def test_export_writes_the_bundle_and_records_it_but_does_not_mark_the_archive(self):
        self.source_with_one_session()
        out, output = self.export()
        manifest = json.loads((out / "manifest.json").read_text())
        self.assertEqual((manifest["from"], manifest["to"], manifest["archive_id"]), ("sigma", "mbp", ARCHIVE))
        self.assertEqual(manifest["source_home"], str(self.sigma.home))
        (session,) = manifest["sessions"]
        self.assertEqual(len(session["side_files"]), 2)
        log = out / "sessions" / f"{SID_ONE}.jsonl"
        self.assertEqual(TRANSFER.sha256_file(log)[1], session["transcript"]["sha256"])
        self.assertTrue((out / "sessions" / SID_ONE / "subagents" / "agent-1.jsonl").is_file())
        self.assertEqual(oct(log.stat().st_mode & 0o777), "0o600")
        self.assertEqual(oct(out.stat().st_mode & 0o777), "0o700")
        archive = self.sigma.archive()
        self.assertEqual(archive["status"], "archived", "the source is marked only after the target confirms")
        self.assertEqual(archive["transfer"]["state"], "exported")
        self.assertIn("rsync -a --partial -e", output)
        self.assertIn("BatchMode=yes", output)
        self.assertIn("this tool never runs", output)

    def test_two_agents_in_one_workspace_both_move(self):
        folder, clone = self.source_with_one_session()
        second = self.sigma.make_repo("work/second")
        clone_two = self.mbp.home / "work" / "second"
        git(self.root, "clone", "-q", str(second), str(clone_two))
        self.sigma.make_session(second, SID_TWO, side=False)
        root = {"type": "split", "first": pane("w1:p1", folder), "second": pane("w1:p2", second)}
        self.sigma.write_archive(make_archive(folder, [tab("notes", root, [claude_restore("w1:p1", SID_ONE), claude_restore("w1:p2", SID_TWO)])]))
        out, _ = self.export()
        manifest = json.loads((out / "manifest.json").read_text())
        self.assertEqual(sorted(item["session_id"] for item in manifest["sessions"]), [SID_ONE, SID_TWO])
        self.assertEqual(len(manifest["folders"]), 2)

    def refused(self, fragment):
        output = self.run_cli(
            self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / "refused"),
            "--execute", "--confirm", TRANSFER.confirm_text(ARCHIVE, "mbp"), ok=False,
        )
        self.assertIn("cannot be moved", output)
        self.assertIn(fragment, output)
        self.assertFalse((self.bundles / "refused").exists(), "nothing is written when a check refuses")
        self.assertNotIn("transfer", self.sigma.archive())

    def test_a_working_folder_with_uncommitted_changes_is_refused(self):
        folder, _ = self.source_with_one_session()
        (folder / "README").write_text("changed\n")
        self.refused("has uncommitted changes")

    def test_an_untracked_file_counts_as_a_change(self):
        folder, _ = self.source_with_one_session()
        (folder / "new.txt").write_text("x\n")
        self.refused("has uncommitted changes")

    def test_a_folder_that_is_not_a_git_folder_is_refused(self):
        folder = self.sigma.home / "plain"
        folder.mkdir(parents=True)
        self.sigma.make_session(folder, SID_ONE)
        self.sigma.write_archive(make_archive(folder, [tab("notes", pane("w1:p1", folder), [claude_restore("w1:p1", SID_ONE)])]))
        self.refused("is not a git folder")

    def test_a_firstmate_worker_is_refused_by_its_tab_label(self):
        self.source_with_one_session(label="fm-fix-the-thing")
        self.refused("belongs to a firstmate worker")

    def test_a_session_started_with_a_firstmate_home_is_refused(self):
        folder, _ = self.source_with_one_session()
        archive = self.sigma.archive()
        archive["capture"]["tabs"][0]["agent_restores"][0]["fm_home"] = "/home/userone/fm-homes/main"
        self.sigma.write_archive(archive)
        self.refused("belongs to a firstmate worker")

    def test_a_tab_an_owner_record_names_is_refused(self):
        self.source_with_one_session(label="lead-tab")
        (self.owner_state / "task1.meta").write_text(
            "backend=herdr\nherdr_session=src-session\nwindow=w\nherdr_workspace_id=w1\nherdr_tab_id=w1:t1\nherdr_pane_id=w1:p1\nendpoint_task_id=task1\n"
        )
        (self.owner_state / "task1.herdr-presentation").write_text("task_label=lead-tab\n")
        self.refused("belongs to a firstmate worker")

    def test_a_codex_pane_is_refused(self):
        folder, _ = self.source_with_one_session()
        archive = self.sigma.archive()
        archive["capture"]["tabs"][0]["agent_restores"].append(
            {"source_pane_id": "w1:p2", "client": "codex", "session_id": "c-1", "resume_command": "codex resume c-1", "restore_status": "resumable", "restore_source": "process"}
        )
        self.sigma.write_archive(archive)
        self.refused("is not a plain Claude session")

    def test_a_claude_pane_without_a_verified_session_is_refused(self):
        self.source_with_one_session()
        archive = self.sigma.archive()
        archive["capture"]["tabs"][0]["agent_restores"][0]["restore_status"] = "shell_only"
        self.sigma.write_archive(archive)
        self.refused("no verified session")

    def test_an_archive_that_is_not_archived_or_is_already_moved_is_refused(self):
        self.source_with_one_session()
        for status, fragment in (("restored", "only an archived workspace moves"), ("transferred", "already moved to mbp")):
            archive = self.sigma.archive()
            archive["status"] = status
            archive["transfer"] = {"to": "mbp", "at": "x"}
            self.sigma.write_archive(archive)
            output = self.run_cli(
                self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / status), "--execute",
                "--confirm", TRANSFER.confirm_text(ARCHIVE, "mbp"), ok=False,
            )
            self.assertIn(fragment, output)
            self.assertFalse((self.bundles / status).exists())

    def test_a_pane_folder_that_is_not_the_folder_the_session_started_in_is_refused(self):
        folder, _ = self.source_with_one_session()
        elsewhere = self.sigma.make_repo("work/other")
        archive = self.sigma.archive()
        archive["capture"]["tabs"][0]["layout"]["root"]["cwd"] = str(elsewhere)
        self.sigma.write_archive(archive)
        self.refused("where the session started")

    def test_the_work_mac_is_not_a_machine_of_a_move(self):
        self.source_with_one_session()
        output = self.run_cli(self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "sigma", "--to", "mac", ok=False)
        self.assertIn("other Mac", output)
        output = self.run_cli(self.sigma, "transfer", "export", "--archive", ARCHIVE, "--from", "mac", "--to", "mbp", ok=False)
        self.assertIn("S8", output)

    def test_a_link_in_the_side_folder_is_refused(self):
        folder, _ = self.source_with_one_session()
        side = self.sigma.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(folder)) / SID_ONE
        (side / "link").symlink_to("/etc")
        self.refused("is a link")

    def test_a_side_folder_that_is_itself_a_link_is_refused(self):
        folder, _ = self.source_with_one_session()
        side = self.sigma.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(folder)) / SID_ONE
        elsewhere = self.root / "elsewhere"
        side.rename(elsewhere)
        side.symlink_to(elsewhere)
        self.refused("is a link")

    def test_an_archive_id_too_long_to_name_a_bundle_is_refused_in_the_preview(self):
        self.source_with_one_session()
        archive = self.sigma.archive()
        for length, fits in ((136, True), (137, False)):
            archive_id = "20261214-100000-" + "a" * (length - len("20261214-100000-"))
            archive["archive_id"] = archive_id
            self.sigma.write_archive(archive, archive_id)
            output = self.run_cli(
                self.sigma, "transfer", "export", "--archive", archive_id, "--from", "sigma", "--to", "mbp", "--out", str(self.bundles / "long"), ok=fits
            )
            if fits:
                self.assertIn("Preview only", output)
            else:
                self.assertIn("cannot be moved", output)
                self.assertIn("too long to name a bundle", output)
            self.assertFalse((self.bundles / "long").exists())

    def test_a_log_that_is_a_link_is_refused(self):
        folder, _ = self.source_with_one_session()
        log = self.sigma.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(folder)) / f"{SID_ONE}.jsonl"
        elsewhere = self.root / "elsewhere.jsonl"
        log.rename(elsewhere)
        log.symlink_to(elsewhere)
        self.refused("is a link")


class ImportAndMarkTests(Fixture):
    def moved_bundle(self):
        folder, clone = self.source_with_one_session()
        out, _ = self.export()
        return folder, clone, self.copy_bundle(out)

    def test_a_whole_move_in_the_stated_order(self):
        folder, clone, bundle = self.moved_bundle()
        folder_name = TRANSFER.project_folder_name(str(clone))
        self.assertNotEqual(folder_name, TRANSFER.project_folder_name(str(folder)))
        preview = self.run_cli(self.mbp, *self.import_args(bundle))
        self.assertIn("Preview only", preview)
        self.assertIn("moved from sigma-1 to the MacBook", preview)
        self.assertFalse((self.mbp.archives / f"{ARCHIVE}.json").exists(), "a preview places nothing")

        output = self.import_bundle(bundle)
        self.assertIn(f"transfer mark --archive {ARCHIVE}", output)
        self.assertIn("If this machine dials the other", output)
        placed = self.mbp.home / ".claude" / "projects" / folder_name
        source_log = self.sigma.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(folder)) / f"{SID_ONE}.jsonl"
        self.assertEqual((placed / f"{SID_ONE}.jsonl").read_bytes(), source_log.read_bytes())
        self.assertEqual((placed / SID_ONE / "subagents" / "agent-1.jsonl").read_text(), '{"made": "up"}\n')
        self.assertEqual((placed / SID_ONE / "tool-results" / "out.txt").read_text(), "made up output\n")

        moved = self.mbp.archive()
        self.assertEqual((moved["status"], moved["herdr_session"], moved["restore"]), ("archived", "dst-session", {}))
        self.assertEqual(moved["capture"]["workspace"]["cwd"], str(clone))
        self.assertEqual(moved["capture"]["tabs"][0]["layout"]["root"]["cwd"], str(clone))
        (restore,) = moved["capture"]["tabs"][0]["agent_restores"]
        self.assertTrue(restore["resume_command"].startswith(f"claude --resume {SID_ONE} 'This session was moved from sigma-1 to the MacBook."))
        self.assertIn(f"/home/userone now start with {self.mbp.home}", restore["resume_command"])
        self.assertNotIn("CLAUDE_CONFIG_DIR", restore["resume_command"])
        self.assertEqual(moved["transfer"]["state"], "imported")
        self.assertEqual(self.sigma.archive()["status"], "archived", "the source is untouched until the receipt is marked")

        receipt = json.loads((self.bundles / "receipt.json").read_text())
        self.assertEqual((receipt["bundle_id"], receipt["archive_id"], receipt["machine"]), (json.loads((bundle / "manifest.json").read_text())["bundle_id"], ARCHIVE, "mbp"))

        preview = self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "receipt.json"))
        self.assertIn("Preview only", preview)
        self.assertEqual(self.sigma.archive()["status"], "archived")
        self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "receipt.json"), "--execute", "--confirm", ARCHIVE)
        marked = self.sigma.archive()
        self.assertEqual((marked["status"], marked["transfer"]["state"], marked["transfer"]["to"]), ("transferred", "transferred", "mbp"))
        listing = json.loads(self.run_cli(self.sigma, "list-archives"))
        self.assertEqual(listing[0]["status"], "transferred")
        refusal = self.run_cli(self.sigma, "--session", "s", "restore", "--archive", ARCHIVE, ok=False)
        self.assertIn("one session on two machines", refusal)
        self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "receipt.json"), "--execute", "--confirm", ARCHIVE, ok=False)

    def test_the_wrong_machine_cannot_import_a_bundle(self):
        _, _, bundle = self.moved_bundle()
        output = self.import_bundle(bundle, ok=False, machine="sigma")
        self.assertIn("for 'mbp', not for this machine", output)

    def test_a_cut_copy_is_refused_and_places_nothing(self):
        _, clone, bundle = self.moved_bundle()
        log = bundle / "sessions" / f"{SID_ONE}.jsonl"
        log.write_bytes(log.read_bytes()[:-10])
        output = self.import_bundle(bundle, ok=False)
        self.assertIn("a cut or changed copy", output)
        self.assertEqual(list((self.mbp.home / ".claude" / "projects").rglob("*.jsonl")), [])
        self.assertFalse(self.mbp.archives.exists())

    def test_a_bundle_without_its_manifest_or_a_file_is_refused(self):
        _, _, bundle = self.moved_bundle()
        (bundle / "sessions" / SID_ONE / "tool-results" / "out.txt").unlink()
        self.assertIn("is missing from the copy", self.import_bundle(bundle, ok=False))
        (bundle / "manifest.json").unlink()
        self.assertIn("has no manifest.json", self.import_bundle_without_manifest(bundle))

    def import_bundle_without_manifest(self, bundle):
        return self.run_cli(self.mbp, "transfer", "import", "--bundle", str(bundle), "--machine", "mbp", "--target-session", "s", "--manifest-sha256", "0" * 64, ok=False)

    def test_the_source_is_not_marked_before_the_import_confirms(self):
        _, _, bundle = self.moved_bundle()
        missing = self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "none.json"), "--execute", "--confirm", ARCHIVE, ok=False)
        self.assertIn("none.json", missing)
        self.assertEqual(self.sigma.archive()["status"], "archived")
        self.import_bundle(bundle)
        receipt_path = self.bundles / "receipt.json"
        for key, value in (("bundle_id", "other"), ("archive_id", "other"), ("manifest_sha256", "0" * 64), ("machine", "sigma")):
            forged = json.loads(receipt_path.read_text())
            forged[key] = value
            (self.bundles / "forged.json").write_text(json.dumps(forged))
            output = self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "forged.json"), "--execute", "--confirm", ARCHIVE, ok=False)
            self.assertIn(f"The receipt's {key}", output)
            self.assertEqual(self.sigma.archive()["status"], "archived")
        self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(receipt_path), "--execute", "--confirm", "wrong", ok=False)
        self.assertEqual(self.sigma.archive()["status"], "archived")

    def test_a_source_archive_edited_after_the_export_is_not_marked(self):
        _, _, bundle = self.moved_bundle()
        self.import_bundle(bundle)
        archive = self.sigma.archive()
        archive["capture"]["workspace"]["label"] = "edited after the export"
        self.sigma.write_archive(archive)
        output = self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "receipt.json"), "--execute", "--confirm", ARCHIVE, ok=False)
        self.assertIn("changed after it was exported", output)
        self.assertEqual(self.sigma.archive()["status"], "archived")

    def test_an_import_run_again_is_idempotent_and_never_overwrites_a_session_that_went_on(self):
        _, clone, bundle = self.moved_bundle()
        self.import_bundle(bundle)
        archive_text = (self.mbp.archives / f"{ARCHIVE}.json").read_text()
        placed = self.mbp.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(clone)) / f"{SID_ONE}.jsonl"
        with open(placed, "a") as handle:
            handle.write('{"type": "user", "message": "went on after the move"}\n')
        grown = placed.read_bytes()
        output = self.import_bundle(bundle)
        self.assertIn("already imported", output)
        self.assertEqual(placed.read_bytes(), grown)
        self.assertEqual((self.mbp.archives / f"{ARCHIVE}.json").read_text(), archive_text)
        self.assertTrue((self.bundles / "receipt.json").is_file())

    def test_an_import_cut_half_way_is_finished_by_running_it_again(self):
        _, clone, bundle = self.moved_bundle()
        project = self.mbp.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(clone))
        project.mkdir(parents=True)
        shutil.copy(bundle / "sessions" / f"{SID_ONE}.jsonl", project / f"{SID_ONE}.jsonl")
        (project / f".{SID_ONE}.jsonl.transfer-part").write_text("half")
        self.import_bundle(bundle)
        self.assertTrue((project / SID_ONE / "subagents" / "agent-1.jsonl").is_file())
        self.assertTrue((self.mbp.archives / f"{ARCHIVE}.json").is_file())

    def test_a_session_id_already_on_the_target_is_refused_and_left_alone(self):
        _, clone, bundle = self.moved_bundle()
        project = self.mbp.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(clone))
        project.mkdir(parents=True)
        (project / f"{SID_ONE}.jsonl").write_text('{"another": "conversation"}\n')
        output = self.import_bundle(bundle, ok=False)
        self.assertIn("is already on this machine", output)
        self.assertIn("remove its old log and side folder there first", output, "a session coming back is told what to do")
        self.assertEqual((project / f"{SID_ONE}.jsonl").read_text(), '{"another": "conversation"}\n')
        self.assertFalse(self.mbp.archives.exists())

    def test_a_session_that_moved_once_moves_back_to_the_machine_it_came_from(self):
        folder, clone, bundle = self.moved_bundle()
        self.import_bundle(bundle)
        placed = self.mbp.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(clone)) / f"{SID_ONE}.jsonl"
        with open(placed, "a") as handle:  # the session went on at its new place, in its new folder
            handle.write(json.dumps({"type": "user", "cwd": str(clone), "sessionId": SID_ONE, "message": "went on on the MacBook"}) + "\n")
        self.assertIn(str(folder), placed.read_text().splitlines()[0], "the log still starts at the old machine's folder")
        back = "20261214-120000-notes"
        archive = make_archive(clone, [tab("notes", pane("w1:p1", clone), [claude_restore("w1:p1", SID_ONE)])], archive_id=back, session="dst-session")
        self.mbp.write_archive(archive, back)
        out = self.bundles / "back-out"
        self.run_cli(
            self.mbp, "transfer", "export", "--archive", back, "--from", "mbp", "--to", "sigma", "--out", str(out),
            "--execute", "--confirm", TRANSFER.confirm_text(back, "sigma"),
        )
        manifest = json.loads((out / "manifest.json").read_text())
        self.assertEqual([item["cwd"] for item in manifest["sessions"]], [str(clone)], "the session is at the folder of its pane now")

        # The old copy stays on sigma after a move. The owner removes it there first, as the README says.
        old_project = self.sigma.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(folder))
        shutil.rmtree(old_project)
        arrived = self.bundles / "back-in"
        shutil.copytree(out, arrived)
        self.run_cli(
            self.sigma, "transfer", "import", "--bundle", str(arrived), "--machine", "sigma", "--target-session", "src-session",
            "--manifest-sha256", self.pin(arrived), "--receipt-out", str(self.bundles / "back-receipt.json"),
            "--execute", "--confirm", manifest["bundle_id"],
        )
        self.assertEqual((old_project / f"{SID_ONE}.jsonl").read_bytes(), placed.read_bytes(), "the grown log is back where Claude looks on sigma")
        (restore,) = self.sigma.archive(back)["capture"]["tabs"][0]["agent_restores"]
        self.assertIn("moved from the MacBook to sigma-1", restore["resume_command"])

    def test_an_archive_id_already_on_the_target_is_refused(self):
        _, _, bundle = self.moved_bundle()
        self.mbp.write_archive(make_archive("/tmp", []))
        self.assertIn("already has an archive named", self.import_bundle(bundle, ok=False))

    def test_a_commit_the_target_does_not_hold_is_refused(self):
        folder, clone = self.source_with_one_session()
        (folder / "README").write_text("second\n")
        git(folder, "commit", "-q", "-am", "second")
        out, _ = self.export()
        output = self.import_bundle(self.copy_bundle(out), ok=False)
        self.assertIn("does not hold commit", output)
        self.assertEqual(list((self.mbp.home / ".claude" / "projects").rglob("*.jsonl")), [])

    def test_a_working_folder_missing_on_the_target_is_refused(self):
        _, clone, bundle = self.moved_bundle()
        shutil.rmtree(clone)
        self.assertIn("does not exist on this machine", self.import_bundle(bundle, ok=False))

    def test_a_manifest_path_that_escapes_the_targets_folder_is_refused(self):
        _, _, bundle = self.moved_bundle()
        evil = self.root / "evil.txt"
        manifest_path = bundle / "manifest.json"
        original = manifest_path.read_text()
        cases = {
            "side file": lambda m: m["sessions"][0]["side_files"].append({"rel": "../../../../evil.txt", "size": 1, "sha256": "0" * 64}),
            "absolute side file": lambda m: m["sessions"][0]["side_files"].append({"rel": "/tmp/evil.txt", "size": 1, "sha256": "0" * 64}),
            "folder": lambda m: m["sessions"][0].update(cwd="/a/../../etc"),
            "config folder": lambda m: m["sessions"][0].update(config_dir="/x/../etc"),
            "session id": lambda m: m["sessions"][0].update(session_id="../../evil"),
            "archive id": lambda m: m.update(archive_id="../archive"),
            "bundle id": lambda m: m.update(bundle_id="a/b"),
            "source home": lambda m: m.update(source_home="relative/home"),
        }
        for name, change in cases.items():
            manifest = json.loads(original)
            change(manifest)
            manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
            output = self.run_cli(self.mbp, *self.import_args(bundle), "--execute", "--confirm", manifest["bundle_id"], ok=False)
            self.assertRegex(output, "not usable|not allowed|not a clean|not a session id", name)
        self.assertFalse(evil.exists())
        self.assertEqual(list((self.mbp.home / ".claude" / "projects").rglob("*.jsonl")), [])
        self.assertFalse(self.mbp.archives.exists())

    def test_a_bundle_changed_after_the_export_is_refused_before_anything_is_placed(self):
        _, _, bundle = self.moved_bundle()
        wanted = self.pin(bundle)
        self.change_manifest(bundle, lambda m: m["archive"]["capture"]["workspace"].update(label="changed on the way"))
        for pin in (wanted, "not-a-hash", ""):
            output = self.run_cli(
                self.mbp, "transfer", "import", "--bundle", str(bundle), "--machine", "mbp", "--target-session", "dst-session",
                "--manifest-sha256", pin, "--execute", "--confirm", "x", ok=False,
            )
            self.assertRegex(output, "hash differs|64-character hash")
        self.assertFalse(self.mbp.archives.exists())
        self.assertEqual(list((self.mbp.home / ".claude" / "projects").rglob("*.jsonl")), [])

    def test_the_archive_in_a_manifest_is_checked_again_on_the_target(self):
        """Even with the matching hash, a manifest that carries a command, a worker or another agent is refused."""
        _, _, bundle = self.moved_bundle()
        original = (bundle / "manifest.json").read_text()
        restores = lambda m: m["archive"]["capture"]["tabs"][0]["agent_restores"]  # noqa: E731
        cases = {
            "another agent": lambda m: restores(m).append({"source_pane_id": "w1:p9", "client": "codex", "session_id": "c-1", "resume_command": "touch /tmp/pwned", "restore_status": "resumable", "restore_source": "process"}),
            "a worker tab": lambda m: m["archive"]["capture"]["tabs"][0].update(label="fm-task"),
            "a firstmate home": lambda m: restores(m)[0].update(fm_home="/srv/home"),
            "a session the bundle lacks": lambda m: restores(m).append(claude_restore("w1:p9", SID_TWO)),
            "another archive id": lambda m: m["archive"].update(archive_id="other"),
        }
        for name, change in cases.items():
            (bundle / "manifest.json").write_text(original)
            self.change_manifest(bundle, change)
            output = self.run_cli(self.mbp, *self.import_args(bundle), "--execute", "--confirm", json.loads((bundle / "manifest.json").read_text())["bundle_id"], ok=False)
            self.assertRegex(output, "cannot be moved|does not hold|another id|no session this bundle placed", name)
        self.assertFalse(self.mbp.archives.exists())

    def test_an_entry_with_no_agent_never_carries_a_command_into_the_target(self):
        _, _, bundle = self.moved_bundle()
        shell = {"source_pane_id": "w1:p9", "client": None, "session_id": None, "resume_command": "touch /tmp/pwned", "restore_status": "resumable", "restore_source": "process", "config_dir": "/srv/h"}
        self.change_manifest(bundle, lambda m: m["archive"]["capture"]["tabs"][0]["agent_restores"].append(shell))
        self.import_bundle(bundle)
        entries = self.mbp.archive()["capture"]["tabs"][0]["agent_restores"]
        self.assertEqual([entry["resume_command"] is None for entry in entries], [False, True])
        self.assertEqual((entries[1]["restore_status"], "config_dir" in entries[1]), ("shell_only", False))
        self.assertNotIn("pwned", json.dumps(self.mbp.archive()))

    def test_a_manifest_missing_a_key_is_a_clear_refusal_not_a_stack_trace(self):
        _, _, bundle = self.moved_bundle()
        self.change_manifest(bundle, lambda m: m["sessions"][0].pop("side_files"))
        output = self.run_cli(self.mbp, *self.import_args(bundle), "--execute", "--confirm", "x", ok=False)
        self.assertIn("lacks its config_dir or its side_files", output)
        self.assertNotIn("Traceback", output)

    def test_a_file_that_changes_between_the_check_and_the_copy_gets_no_real_name_and_a_rerun_succeeds(self):
        _, clone, bundle = self.moved_bundle()
        log = bundle / "sessions" / f"{SID_ONE}.jsonl"
        good = log.read_bytes()
        project = self.mbp.home / ".claude" / "projects" / TRANSFER.project_folder_name(str(clone))
        size, digest = TRANSFER.sha256_file(log)
        log.write_bytes(good[:-5] + b"XXXX\n")
        with self.assertRaisesRegex(TRANSFER.TransferError, "changed while it was copied"):
            TRANSFER.copy_streaming(log, project / f"{SID_ONE}.jsonl", expect=(size, digest))
        self.assertEqual(sorted(path.name for path in project.rglob("*") if path.is_file()), [], "no file, not even a temporary one, is left")
        log.write_bytes(good)
        self.import_bundle(bundle)
        self.assertTrue((project / f"{SID_ONE}.jsonl").is_file())

    def test_a_group_member_leaves_its_group_when_mark_moves_it(self):
        _, _, bundle = self.moved_bundle()
        self.import_bundle(bundle)
        batches = self.sigma.tool / "state" / "workspace-organizer" / "batches"
        batches.mkdir(parents=True)
        group = {"version": 1, "batch_id": "batch-20261214-100000", "created_at": "2026-12-14T10:00:00+00:00", "herdr_session": "src-session",
                 "members": [{"archive_id": ARCHIVE, "workspace_id": "w1", "workspace_label": "notes"}], "skipped": []}
        (batches / "batch-20261214-100000.json").write_text(json.dumps(group))
        self.run_cli(self.sigma, "transfer", "mark", "--archive", ARCHIVE, "--receipt", str(self.bundles / "receipt.json"), "--execute", "--confirm", ARCHIVE)
        self.assertEqual(json.loads((batches / "batch-20261214-100000.json").read_text())["members"], [])

    def test_the_second_account_folder_moves_to_the_same_account_folder_and_needs_it_there(self):
        folder, clone = self.source_with_one_session()
        (self.sigma.home / ".claude-personal" / "projects").mkdir(parents=True)
        for item in (self.sigma.home / ".claude" / "projects").iterdir():
            shutil.move(str(item), str(self.sigma.home / ".claude-personal" / "projects" / item.name))
        archive = self.sigma.archive()
        archive["capture"]["tabs"][0]["agent_restores"][0]["config_dir"] = str(self.sigma.home / ".claude-personal")
        self.sigma.write_archive(archive)
        out, _ = self.export()
        bundle = self.copy_bundle(out)
        self.assertIn("no Claude config folder", self.import_bundle(bundle, ok=False))
        (self.mbp.home / ".claude-personal" / "projects").mkdir(parents=True)
        self.import_bundle(bundle)
        (restore,) = self.mbp.archive()["capture"]["tabs"][0]["agent_restores"]
        self.assertIn(f"CLAUDE_CONFIG_DIR={self.mbp.home}/.claude-personal", restore["resume_command"])
        self.assertTrue((self.mbp.home / ".claude-personal" / "projects" / TRANSFER.project_folder_name(str(clone)) / f"{SID_ONE}.jsonl").is_file())

    def test_a_move_back_the_other_way_works_the_same(self):
        """mbp to sigma: a private machine's session onto the shared one, with the first message for the changed paths."""
        folder = self.mbp.make_repo("work/proj")
        clone = self.sigma.home / "work" / "proj"
        clone.parent.mkdir(parents=True)
        git(self.root, "clone", "-q", str(folder), str(clone))
        self.mbp.make_session(folder, SID_ONE)
        self.mbp.write_archive(make_archive(folder, [tab("notes", pane("w1:p1", folder), [claude_restore("w1:p1", SID_ONE)])]))
        out, _ = self.export(machine=self.mbp, source="mbp", target="sigma")
        output = self.import_bundle(self.copy_bundle(out), machine="sigma", target=self.sigma)
        self.assertIn("transfer mark", output)
        (restore,) = self.sigma.archive()["capture"]["tabs"][0]["agent_restores"]
        self.assertIn("moved from the MacBook to sigma-1", restore["resume_command"])
        self.assertIn(f"/Users/usertwo now start with {self.sigma.home}", restore["resume_command"])

    def test_nothing_real_is_read_or_copied_the_stand_ins_were_never_called(self):
        self.moved_bundle()
        self.assertFalse(self.forbidden.exists())


if __name__ == "__main__":
    unittest.main(verbosity=1)
