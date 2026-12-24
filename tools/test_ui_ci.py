"""How tools/ui-ci.py judges the checks inside the app: python3 -m unittest tools/test_ui_ci.py"""
import importlib.util, unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("ui_ci", Path(__file__).with_name("ui-ci.py")); ui = importlib.util.module_from_spec(spec); spec.loader.exec_module(ui)


def log(*failed, passed=("a", "b", "c", "d"), done=1, stamp=""):
    lines = [f"{stamp}ui-check: PASS {n} | x=1" for n in passed if n not in failed] + [f"{stamp}ui-check: FAIL {n} | x=2" for n in failed]
    return lines + [stamp + "ui-check: done"] * done


MENUS = {"agent-menus": log(passed=("m",))}


class Judge(unittest.TestCase):
    def said(self, first, second=None, before=(), have_main=True, is_main=False, **more):
        return ui.verdict({"all": first, **MENUS}, {} if second is None else {"all": second}, set(before), have_main, is_main)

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

    def test_a_branch_is_not_green_without_a_result_of_main(self):
        self.assertFalse(self.said(log(), have_main=False)[1])
        self.assertTrue(self.said(log("a"), have_main=False, is_main=True)[1])
        self.assertFalse(self.said(log(done=0), log(done=0), have_main=False, is_main=True)[1])

    def test_known_takes_the_newest_complete_runs_only(self):
        # a run of main has two passes, so two last lines; one that broke off does not count
        logs = [log("x", done=1), log("a", done=2), log("b", done=2), log("c", done=2)]
        self.assertEqual(ui.known(logs, runs=2), ({"a", "b"}, 2))
        self.assertEqual(ui.known([]), (set(), 0))


if __name__ == "__main__": unittest.main()
