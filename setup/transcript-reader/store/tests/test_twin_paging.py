"""The row an event is looked for among is not cut at 200 (the fourteenth Codex review, should-fix 1).

An event is found by what it says among the rows of its session that share its moment and sequence number: a family past its last slot (an overflow row, a migrated request) and a message
or an event with no time. The read stopped at the newest 200 rows, so after 234 migrated requests of one family a richer resend of request 33 was a row of its own and billing went from
$117.00 to $117.50. The rows are now read a page at a time. Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from test_identity_proof import Mixed, with_resource  # noqa: E402
from test_overflow_rule import noted  # noqa: E402
from test_upgrade_keys import untimed_log_export  # noqa: E402

COUNT = 234   # past the 200 rows the read used to stop at


class Paging(Mixed):
    def test_a_richer_resend_of_an_early_request_of_a_family_of_234_is_the_row_that_is_there(self):
        bodies = [noted(number) for number in range(COUNT)]
        for body in bodies:
            self.assertEqual(self.main_stores_masked(body, input_tokens="[masked:secret]"), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual((self.rows(), self.billed()[0]), (COUNT, 7 * COUNT))
        self.assertEqual(self.head_stores(with_resource(noted(33), **{"service.instance.id": "instance-a"})), 0, "request 33 is a row of the family, whatever number of rows lie after it")
        self.assertEqual((self.rows(), self.billed()), (COUNT, (7 * COUNT, 0.5 * COUNT)))

    def test_an_old_message_whose_text_masking_changed_is_found_among_more_than_200_untimed_rows(self):
        messages = [f"mail from person{number}@example.test about parcel {number}" for number in range(COUNT)]
        for message in messages:
            self.main_send(untimed_log_export(message))
        self.assertEqual(self.main_ingest()["events"], COUNT)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.rows(), COUNT)
        self.head_send(untimed_log_export(messages[3]))
        self.assertEqual(self.head_ingest()["events"], 0, "the third message is the row that is there")
        self.assertEqual(self.rows(), COUNT)


if __name__ == "__main__":
    unittest.main()
