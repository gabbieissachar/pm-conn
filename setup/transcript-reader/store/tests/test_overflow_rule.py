"""One rule for the record past the last slot, whoever wrote it and however it got there (the twelfth Codex review, should-fix 2).

A migrated family of 33 rows became 34 on a replay (the 33rd kept the key the deployed writer made for it, where an ingest looks under an overflow key), the last two of 34 records that differed
by a nanosecond were one row (the overflow key left the exact time out), and a repair kept the deployed writer's replay of an overflow row. A row that no slot has room for is now given its
overflow key by the upgrade and the repair, the overflow key holds the exact time, and an ingest looks under the key with the time and without it. Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import hooks, telemetry  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402
from test_repair_proof import LateHooks  # noqa: E402

LIMIT = telemetry.FAMILY_LIMIT


def noted(number: int, note: str | None = None, **kwargs) -> dict:
    return request(**{"delivery.note": note if note is not None else f"distinct note number {number}"}, **kwargs)


class Telemetry(Mixed):
    def test_the_last_two_of_34_records_a_nanosecond_apart_are_two_rows_and_a_replay_adds_nothing(self):
        bodies = [noted(number, at=1796261361000000000 + number) for number in range(LIMIT)]
        bodies += [noted(0, "last note", at=1796261361000000000 + LIMIT + offset) for offset in range(2)]
        for number, body in enumerate(bodies):
            self.assertEqual(self.head_stores(body), 1, number)
        self.assertEqual((self.rows(), self.billed()[0]), (len(bodies), 7 * len(bodies)))
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)
        for body in bodies:
            self.assertEqual(self.head_stores(body), 0)
        self.assertEqual(self.rows(), len(bodies))

    def test_a_migrated_family_of_33_rows_is_still_33_when_its_records_arrive_again(self):
        bodies = [noted(number) for number in range(LIMIT + 1)]
        for body in bodies:
            self.assertEqual(self.main_stores(body), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.rows(), len(bodies))
        for number, body in enumerate(bodies):
            self.assertEqual(self.head_stores(body), 0, number)
        self.assertEqual((self.rows(), self.billed()[0]), (len(bodies), 7 * len(bodies)))

    def test_the_repair_removes_the_deployed_writers_replay_of_an_overflow_row(self):
        bodies = [noted(number) for number in range(LIMIT + 1)]
        for body in bodies:
            self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.main_stores(bodies[-1]), 1, "the deployed writer stores the record again")
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()[0]), (len(bodies), 7 * len(bodies)))

    def test_the_repair_keeps_the_deployed_writers_record_that_is_not_a_replay(self):
        bodies = [noted(number) for number in range(LIMIT + 1)]
        for body in bodies:
            self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.main_stores(noted(0, "a record no row holds")), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows(), len(bodies) + 1)


class Hooks(LateHooks):
    def family_lines(self) -> list:
        return [self.line(f"prompt number {number}") for number in range(hooks.FAMILY_LIMIT + 1)]

    def test_the_repair_removes_the_deployed_writers_replay_of_an_overflow_line(self):
        lines = self.family_lines()
        self.head_reads(*lines)
        self.assertEqual(self.main_reads(lines[-1]), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), len(lines))

    def test_a_line_that_is_no_replay_stays(self):
        lines = self.family_lines()
        self.head_reads(*lines)
        self.assertEqual(self.main_reads(self.line("a prompt no row holds")), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), len(lines) + 1)


if __name__ == "__main__":
    unittest.main()
