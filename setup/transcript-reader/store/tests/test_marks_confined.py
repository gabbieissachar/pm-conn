"""A masking mark stands for the text of its own value, never for another property (the twelfth Codex review, must-fix 1).

`{"to":"[masked:email]"}` and `{"to":"[masked:email]","zone":"north"}` are two documents: the wildcard of the mark used to run across the quote and the comma and hide the second
property, so two billed requests became one on a first delivery and in the repair of a rollback. Every address, id and number is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import sameness  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402

ADDRESS = "carol.example@mailbox.test"
PLAIN = '{"to": "%s"}' % ADDRESS
WITH_ZONE = '{"to": "%s", "zone": "north"}' % ADDRESS
WITH_OTHER_ZONE = '{"to": "%s", "zone": "south"}' % ADDRESS


class TheComparison(unittest.TestCase):
    def test_a_mark_stands_for_its_own_value_and_no_other_property(self):
        for one, two in (
            ('{"to":"[masked:email]"}', '{"to":"[masked:email]","zone":"north"}'),
            ('{"to":"[masked:email]","zone":"north"}', '{"to":"[masked:email]","zone":"south"}'),
            ('{"to":"[masked:email]"}', '{"to":"carol@mailbox.test","zone":"north"}'),
            ('[{"to":"[masked:email]"}]', '[{"to":"[masked:email]"},{"to":"x"}]'),
        ):
            self.assertFalse(sameness.same_text(one, two), (one, two))
            self.assertFalse(sameness.same_text(two, one), (two, one))

    def test_a_mark_still_stands_for_the_value_it_replaced(self):
        for one, two in (
            ('{"to":"[masked:email]","zone":"north"}', '{"to": "carol@mailbox.test", "zone": "north"}'),
            ('{"to":"Mail [masked:email] now"}', '{"to": "Mail carol@mailbox.test now"}'),
            ('{"a":{"b":["[masked:secret]",2]}}', '{"a": {"b": ["hunter2", 2]}}'),
        ):
            self.assertTrue(sameness.same_text(one, two), (one, two))
            self.assertTrue(sameness.same_text(two, one), (two, one))

    def test_a_text_that_is_no_document_is_still_read_by_its_marks(self):
        self.assertTrue(sameness.same_text("Mailed [masked:email] the summary", "Mailed carol@mailbox.test the summary"))
        self.assertTrue(sameness.same_text("start\n[... 120 characters cut ...]\nend", "start of a text that goes on and on, to the end"))
        self.assertTrue(sameness.same_text('{"to": "carol@mailbox.test"} and then some text\n[... 90 characters cut ...]\nend', '{"to": "carol@mailbox.test"} and then some text, more, the end'))


class Requests(Mixed):
    def test_two_requests_whose_documents_differ_in_a_visible_property_are_two_rows_on_first_delivery(self):
        for number, (one, two) in enumerate(((PLAIN, WITH_ZONE), (WITH_ZONE, WITH_OTHER_ZONE))):
            session = f"s-{number}"
            self.assertEqual(self.head_stores(request(session=session, payload=one)), 1)
            self.assertEqual(self.head_stores(request(session=session, payload=two)), 1, "another property is another request")
            self.assertEqual(self.head_stores(request(session=session, payload=one)), 0, "a resend of either adds nothing")
            self.assertEqual(self.head_stores(request(session=session, payload=two)), 0)
        self.assertEqual((self.rows(), self.billed()), (4, (28, 2.0)))

    def test_and_in_the_repair_of_a_rollback(self):
        """The deployed writer masks the address in its own way and keeps the second property: its row says `{"to":"[masked:email]","zone":"north"}` where this version's first row says
        `{"to":"[masked:email]"}`; remask reduced two rows, 14 tokens and $1.00 to one row, 7 tokens and $0.50."""
        self.assertEqual(self.head_stores(request(payload=PLAIN)), 1)
        self.assertEqual(self.main_stores_masked(request(payload=WITH_ZONE), payload='{"to":"[masked:email]","zone":"north"}'), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_the_same_request_written_by_both_is_still_one_request(self):
        self.assertEqual(self.head_stores(request(payload=WITH_ZONE)), 1)
        self.assertEqual(self.main_stores(request(payload=WITH_ZONE)), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))


if __name__ == "__main__":
    unittest.main()
