"""How tools/ui-ci.py judges the checks inside the app: python3 -m unittest tools/test_ui_ci.py"""
import contextlib, importlib.util, io, json, os, stat, tempfile, unittest
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("ui_ci", Path(__file__).with_name("ui-ci.py")); ui = importlib.util.module_from_spec(spec); spec.loader.exec_module(ui)


def log(*failed, passed=("a", "b", "c", "d"), done=1, stamp=""):
    lines = [f"{stamp}ui-check: PASS {n} | x=1" for n in passed if n not in failed] + [f"{stamp}ui-check: FAIL {n} | x=2" for n in failed]
    return lines + [stamp + "ui-check: done"] * done


MENUS = {"agent-menus": log(passed=("m",))}


class Judge(unittest.TestCase):
    def said(self, first, second=None, before=(), have_main=True):
        return ui.verdict({"all": first, **MENUS}, {} if second is None else {"all": second}, set(before), have_main)

    def test_a_check_is_known_by_its_name_not_by_what_was_measured(self):
        self.assertEqual(ui.steps(["ui-check: FAIL opens in under 2 s | whole=6127 ms", "ui-check: PASS no detail"]), {"opens in under 2 s": False, "no detail": True})
        self.assertEqual(ui.failed(["2026-12-23T18:06:03.123Z ui-check: FAIL opens in under 2 s | whole=3000 ms"]), {"opens in under 2 s"})

    def test_a_check_that_runs_twice_passed_only_when_both_did(self):
        self.assertEqual(ui.failed(["ui-check: PASS a", "ui-check: FAIL a | dark", "ui-check: PASS a"]), {"a"})

    def test_what_main_fails_is_not_the_branchs_fault(self):
        said, ok = self.said(log("a"), before=["a"])
        self.assertTrue(ok); self.assertIn("main fails it too: a", said)

    def test_a_check_that_main_passes_and_that_fails_twice_is_red(self):
        said, ok = self.said(log("a", "b"), log("b"), before=["a"])
        self.assertFalse(ok); self.assertEqual([s for s in said if s.startswith("NEW FAILURE")], ["NEW FAILURE b"])

    def test_a_check_that_fails_once_is_named_and_is_not_red(self):
        said, ok = self.said(log("b"), log())
        self.assertTrue(ok); self.assertIn("failed once and passed the second time: b", said)

    def test_a_check_that_the_second_pass_never_reached_stays_red(self):
        self.assertFalse(self.said(log("b"), log(passed=("a",)))[1])
        self.assertFalse(self.said(log("b"), log(done=0))[1])

    def test_checks_that_break_off_twice_are_red(self):
        said, ok = self.said(log(done=0), log(done=0))
        self.assertFalse(ok); self.assertIn("NEW FAILURE the checks did not reach their end: all", said)

    def test_after_a_first_pass_that_broke_off_the_second_one_is_the_judge(self):
        self.assertTrue(self.said(log(passed=("a",), done=0), log())[1])
        self.assertFalse(self.said(log(passed=("a",), done=0), log("c"))[1])

    def test_a_run_of_main_with_nothing_before_it_is_red_only_when_the_checks_break_off(self):
        self.assertTrue(self.said(log("a"), have_main=False)[1])
        self.assertFalse(self.said(log(done=0), log(done=0), have_main=False)[1])

    def test_known_takes_the_newest_complete_runs_only(self):
        # a run of main has two passes, so two last lines; one that broke off does not count
        logs = [log("x", done=1), log("a", done=2), log("b", done=2), log("c", done=2)]
        self.assertEqual(ui.known(logs, runs=2), ({"a", "b"}, 2))
        self.assertEqual(ui.known([]), (set(), 0))


# gh as it is since version 2.107: a log with colours comes only with the option that allows them.
GH = """#!/usr/bin/env python3
import os, sys
path = sys.argv[2]
if "/workflows/ui.yml/runs" in path: print(os.environ["RUNS"])
elif path.endswith("/jobs"): print(os.environ["JOB"])
elif os.environ.get("NO_LOGS"): sys.exit("HTTP 410")
elif "--allow-escape-sequences" not in sys.argv: sys.exit("the response contains terminal escape sequences")
else: print(os.environ["LOG"])
"""


class Whole(unittest.TestCase):
    """The tool from its start to its last line, with a stand-in for gh and for the app."""
    def run_it(self, here, ref="refs/heads/x", runs="11\n12", **more):
        old = "\x1b[1mbuilding\x1b[0m\n" + "\n".join(log("a", done=2))
        with tempfile.TemporaryDirectory() as t:
            p = Path(t, "gh"); p.write_text(GH); p.chmod(p.stat().st_mode | stat.S_IXUSR)
            env = {"PATH": t + os.pathsep + os.environ["PATH"], "GITHUB_REPOSITORY": "o/r", "MAC": "m1", "GITHUB_REF": ref, "GITHUB_RUN_ID": "13", "RUNS": runs, "JOB": json.dumps({"id": 5, "name": "In the app on m1"}), "LOG": old, **more}
            ran, out = [], io.StringIO()
            def one_pass(name, number): ran.append((name, number)); return here if name == "all" else MENUS["agent-menus"]
            with mock.patch.dict(os.environ, env), mock.patch.object(ui, "one_pass", one_pass), mock.patch.object(ui.time, "sleep"), contextlib.redirect_stdout(out): code = ui.main()
        return code, out.getvalue(), ran

    def test_the_log_of_main_is_read_although_it_has_colours(self):
        code, said, ran = self.run_it(log("a"))
        self.assertEqual((code, len(ran)), (0, 2)); self.assertIn("main's last 2 complete runs on m1 failed 1 checks", said); self.assertIn("main fails it too: a", said)

    def test_a_new_failure_runs_once_more_and_is_red(self):
        code, said, ran = self.run_it(log("a", "b"))
        self.assertEqual((code, ran), (1, [("all", 1), ("agent-menus", 1), ("all", 2)])); self.assertIn("NEW FAILURE b", said); self.assertNotIn("NEW FAILURE a", said)

    def test_a_branch_with_nothing_to_compare_with_is_red_at_once(self):
        for more, why in (({"runs": ""}, "main has no complete run on m1"), ({"NO_LOGS": "1"}, "main has 2 runs on m1, but GitHub did not give the log")):
            code, said, ran = self.run_it(log(), **more)
            self.assertEqual((code, ran), (1, [])); self.assertIn(why, said)

    def test_a_run_of_main_says_when_it_was_compared_with_nothing(self):
        code, said, _ = self.run_it(log("a"), ref="refs/heads/main", NO_LOGS="1")
        self.assertEqual(code, 0); self.assertIn("compared with nothing: main has 2 runs on m1, but GitHub did not give the log", said.splitlines()[-1])


if __name__ == "__main__": unittest.main()
