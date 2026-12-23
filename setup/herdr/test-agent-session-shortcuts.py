"""Tests for agent-session-shortcuts.zsh: which repo the shortcuts run from.

Each test sources the file in a fresh `zsh -f` with a clean environment. python3, bash and open are stand-in shell functions that
only print what they were called with, so nothing here runs a Herdr tool, starts a server or opens a window.

Run: python3 -m unittest discover -s setup/herdr -p 'test-agent-session-shortcuts.py'
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

# The shortcuts are a zsh file for the owner's own shell: a machine with no zsh (a Linux node) has nothing to test.
NEEDS_ZSH = unittest.skipUnless(shutil.which("zsh"), "zsh is not installed")

ROOT = Path(__file__).resolve().parent
SHORTCUTS = ROOT / "agent-session-shortcuts.zsh"
CONN = "/nonexistent-home/workspace/conn"  # the home run_zsh gives the shell
OTHER_REPO = "/fake/workspace/other"
OTHER_ROOT = "/fake/workspace/other-root"

# The calls that start the repo's tools, with the three tool launchers replaced by printing stand-ins.
CALLS = """
herdr-agent-list
herdr-agent-restore --execute --all
herdr-agent-autoregister-all
herdr-agent-capture-history-all --client claude
herdr-organizer archive --workspace w1
herdr-organizer-ui
"""


def run_zsh(body: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    script = f"""
python3() {{ print -r -- "PY:$*" }}
bash() {{ print -r -- "BASH:$*" }}
open() {{ print -r -- "OPEN:$*" }}
{body}
"""
    clean = {"PATH": "/usr/bin:/bin", "HOME": "/nonexistent-home", **(env or {})}
    return subprocess.run(["zsh", "-f", "-c", script], env=clean, text=True, capture_output=True, check=False)


def expected_calls(repo: str) -> list[str]:
    return [
        f"PY:{repo}/setup/herdr/agent-session-registry.py list",
        f"PY:{repo}/setup/herdr/agent-session-restore.py --execute --all",
        f"PY:{repo}/setup/herdr/agent-session-registry.py autoregister-all",
        f"PY:{repo}/setup/herdr/agent-session-registry.py autoregister-all --client claude",
        f"PY:{repo}/setup/herdr/workspace-organizer.py archive --workspace w1",
        f"PY:{repo}/setup/herdr/workspace-organizer.py snapshot",
        f"BASH:{repo}/setup/organizer-serve.sh --port 8767",
        "OPEN:http://localhost:8767/apps/wip-herdr-workspace-organizer.html",
    ]


@NEEDS_ZSH
class ShortcutsRepoTests(unittest.TestCase):
    def test_the_repo_is_conn_even_when_another_projects_variables_name_its_repo(self):
        # Another project's shortcuts, sourced before these, have already exported OTHER_REPO and the profile has set OTHER_ROOT.
        result = run_zsh(f"source {SHORTCUTS}\n{CALLS}", {"OTHER_REPO": OTHER_REPO, "OTHER_ROOT": OTHER_ROOT})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), expected_calls(CONN))
        self.assertNotIn("other", result.stdout)

    def test_the_repo_is_conn_with_no_variables_at_all(self):
        result = run_zsh(f"source {SHORTCUTS}\n{CALLS}")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), expected_calls(CONN))

    def test_conn_repo_picks_another_checkout(self):
        result = run_zsh(f"source {SHORTCUTS}\n{CALLS}", {"CONN_REPO": "/elsewhere/conn copy", "OTHER_REPO": OTHER_REPO, "OTHER_ROOT": OTHER_ROOT})
        self.assertEqual(result.returncode, 0, result.stderr)
        # The path is a single word to the tools even with a space in it.
        self.assertEqual(result.stdout.splitlines(), expected_calls("/elsewhere/conn copy"))

    def test_an_empty_conn_repo_falls_back_to_the_default(self):
        result = run_zsh(f"source {SHORTCUTS}\n{CALLS}", {"CONN_REPO": ""})
        self.assertEqual(result.stdout.splitlines(), expected_calls(CONN))

    def test_sourcing_neither_exports_nor_changes_another_projects_variables(self):
        # Unset before: still unset and not in the environment of a child after.
        unset = run_zsh(f"source {SHORTCUTS}\nprint -r -- \"REPO:${{OTHER_REPO-unset}} ROOT:${{OTHER_ROOT-unset}}\"\nprint -r -- \"CHILD:$(env | grep -c '^OTHER_')\"")
        self.assertEqual(unset.stdout.splitlines(), ["REPO:unset ROOT:unset", "CHILD:0"])
        # Set before: left exactly as it was, and the other project's own `_other_repo` shell variable (read by its functions when they run) is not overwritten.
        kept = run_zsh(f"_other_repo={OTHER_REPO}\nsource {SHORTCUTS}\nprint -r -- \"REPO:$OTHER_REPO ROOT:$OTHER_ROOT KEPT:$_other_repo\"", {"OTHER_REPO": OTHER_REPO, "OTHER_ROOT": OTHER_ROOT})
        self.assertEqual(kept.stdout.splitlines(), [f"REPO:{OTHER_REPO} ROOT:{OTHER_ROOT} KEPT:{OTHER_REPO}"])

    def test_the_file_does_not_name_another_projects_variables_in_any_command(self):
        code = [line for line in SHORTCUTS.read_text().splitlines() if line.strip() and not line.lstrip().startswith("#")]
        for name in ("OTHER_REPO", "OTHER_ROOT", "_other_repo"):
            self.assertEqual([line for line in code if name in line], [], name)
        self.assertEqual([line for line in code if "CONN_REPO" in line], ['_conn_repo="${CONN_REPO:-$HOME/workspace/conn}"'])


@NEEDS_ZSH
class ClaudeShortcutsRegisterHomeTests(unittest.TestCase):
    """claudew and claude-r register the session before they start Claude, and Claude starts with this shell's environment: so the FM_HOME the
    shell has now is the one the session is started with, and the registry is told it (`--fm-home`). The registry and Claude are stand-ins that
    only write down their arguments, one to a line, so nothing here runs a Herdr tool or Claude."""

    def calls(self, body, env):
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder) / "calls.log"
            script = f"""
python3() {{ print -r -- "PY" >> {log}; for argument in "$@"; do print -r -- "ARG:$argument" >> {log}; done }}
{body}
"""
            clean = {"PATH": "/usr/bin:/bin", "HOME": "/nonexistent-home", "HERDR_SKIP_AGENT_HEALTH": "1", "CONN_CLAUDE_REAL_BIN": "/usr/bin/true", **env}
            done = subprocess.run(["zsh", "-f", "-c", script], env=clean, text=True, capture_output=True, check=False)
            self.assertEqual(done.returncode, 0, done.stderr)
            return log.read_text().splitlines() if log.exists() else []

    def registry_args(self, calls):
        """The arguments after `register` of each registry call."""
        found, current = [], None
        for line in calls:
            if line == "PY":
                current = []
                found.append(current)
            elif current is not None and line.startswith("ARG:"):
                current.append(line[4:])
        return [args[args.index("register") + 1:] for args in found if "register" in args]

    def test_claude_r_tells_the_registry_the_home_the_session_is_started_with_as_one_argument(self):
        home = "/Users/someone/fm homes/lab"
        calls = self.calls(f"source {SHORTCUTS}\nclaude-r abc-def-123456 --foo", {"HERDR_SESSION": "s", "FM_HOME": home})
        registered = self.registry_args(calls)
        self.assertEqual(len(registered), 2, "claude-r registers, and claudew it calls registers again, as it always did")
        for args in registered:
            self.assertEqual(args, ["--client", "claude", "--session-id", "abc-def-123456", "--fm-home", home])

    def test_claudew_does_the_same_for_a_session_it_is_given(self):
        home = "/Users/someone/fm-homes/ex-lab"
        for given in ("--resume zzz-111111", "--session-id zzz-111111", "--resume=zzz-111111"):
            calls = self.calls(f"source {SHORTCUTS}\nclaudew {given}", {"HERDR_SESSION": "s", "FM_HOME": home})
            self.assertEqual(self.registry_args(calls), [["--client", "claude", "--session-id", "zzz-111111", "--fm-home", home]], given)

    def test_with_no_home_in_the_shell_the_registry_is_called_as_before(self):
        for env in ({}, {"FM_HOME": ""}):
            calls = self.calls(f"source {SHORTCUTS}\nclaude-r abc-def-123456\nclaudew --resume zzz-111111", {"HERDR_SESSION": "s", **env})
            for args in self.registry_args(calls):
                self.assertNotIn("--fm-home", args, env)
            self.assertEqual(self.registry_args(calls)[-1], ["--client", "claude", "--session-id", "zzz-111111"], env)

    def test_outside_a_herdr_pane_nothing_is_registered_whatever_the_home(self):
        calls = self.calls(f"source {SHORTCUTS}\nclaude-r abc-def-123456", {"FM_HOME": "/Users/someone/fm-homes/ex-lab"})
        self.assertEqual(self.registry_args(calls), [])


if __name__ == "__main__":
    unittest.main()
