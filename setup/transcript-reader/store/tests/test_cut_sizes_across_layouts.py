"""Two JSON documents cut to their caps that differ in length are two texts, in any layout; the same document laid out two ways is a residual (the fifteenth Opus review, N1; the seventeenth Opus review, SF1).

The deployed writer keeps a JSON argument as the producer laid it out and this version writes it compactly, so one document is two lengths. A spaced array whose kept head and tail are one long string each is
the compact array again across the writers, and the size a cut note gives says they differ: two texts, one row stored twice (past 15,800 characters, and below it already). A change that ignored the size when
no separator showed the layout (`a49f970`) gave that case back and merged two different requests instead: two arrays with the same head and tail and another length were one row, and the second request's cost was
lost. By the store's rule (never merge what it cannot prove is one thing) a duplicate is the lesser failure, so the comparison is as it was and the case is documented as a residual: across two layouts the kept
pieces cannot tell "the same document laid out two ways" from "two documents of another length". These tests keep both facts. Every text and number is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask, sameness  # noqa: E402
from test_identity_proof import T0, Mixed, request  # noqa: E402
from test_repair_proof import codex_export  # noqa: E402


def strings(count: int, size: int = 5200, fill: str = "ab") -> list:
    return [(fill[number % len(fill)] * size) + str(number) for number in range(count)]


def cut(text: str) -> str:
    return mask.cap_text(text, 4000)[0]


def compact(value) -> str:
    return json.dumps(value, separators=(",", ":"))


def array(size: int) -> str:
    return json.dumps(["x" * size])


ARRAY = strings(4)
SPACED_ARRAY, COMPACT_ARRAY = json.dumps(ARRAY), compact(ARRAY)
OBJECT = {"cmd": "x" * 20000, "cwd": "/work"}
SPACED_OBJECT, COMPACT_OBJECT = json.dumps(OBJECT), compact(OBJECT)


class Texts(unittest.TestCase):
    def test_two_documents_of_another_length_with_the_same_head_and_tail_are_two_texts(self):
        for name, one, other in (("an array of one long string", array(19000), array(21000)),
                                 ("an array of four long strings, then five with the same first and last", json.dumps(ARRAY), json.dumps(ARRAY[:3] + ["ab" * 2600 + "9", ARRAY[3]])),
                                 ("compact arrays", compact(["x" * 19000]), compact(["x" * 21000])),
                                 ("objects", compact(OBJECT), compact({**OBJECT, "cmd": "x" * 22000})),
                                 ("spaced objects", SPACED_OBJECT, json.dumps({**OBJECT, "cmd": "x" * 22000}))):
            with self.subTest(name):
                self.assertNotEqual(sameness.cut_size(cut(one), single=True), sameness.cut_size(cut(other), single=True))
                self.assertFalse(sameness.same_text(cut(one), cut(other), single=True))
                self.assertFalse(sameness.same_text(cut(other), cut(one), single=True))

    def test_the_residual_one_document_laid_out_two_ways_is_two_texts_when_the_kept_pieces_show_no_layout(self):
        # not wanted, and documented: a spaced array of long strings and the same array compact differ in length, and nothing the kept pieces say tells that from two documents of another length
        self.assertGreater(len(SPACED_ARRAY), 20000)
        self.assertNotEqual(sameness.cut_size(cut(SPACED_ARRAY), single=True), sameness.cut_size(cut(COMPACT_ARRAY), single=True))
        self.assertFalse(sameness.same_text(cut(SPACED_ARRAY), cut(COMPACT_ARRAY), single=True))
        self.assertFalse(sameness.same_text(cut(COMPACT_ARRAY), cut(SPACED_ARRAY), single=True))

    def test_one_document_is_still_one_text_in_one_layout_and_in_two_when_the_head_shows_the_layout(self):
        self.assertTrue(sameness.same_text(cut(COMPACT_OBJECT), cut(compact(OBJECT)), single=True))
        self.assertTrue(sameness.same_text(cut(SPACED_ARRAY), cut(json.dumps(ARRAY)), single=True))

    def test_a_text_that_is_no_document_is_told_apart_by_size(self):
        self.assertFalse(sameness.same_text(cut("x" * 19000), cut("x" * 21000), single=True))

    def test_two_arrays_that_differ_in_their_ends_are_two_texts_in_any_layout(self):
        other = ["!" + ARRAY[0]] + ARRAY[1:]
        self.assertFalse(sameness.same_text(cut(SPACED_ARRAY), cut(compact(other)), single=True))
        tail = ARRAY[:-1] + [ARRAY[-1] + "!"]
        self.assertFalse(sameness.same_text(cut(compact(tail)), cut(SPACED_ARRAY), single=True))


class Stores(Mixed):
    """The four paths of the seventeenth review's SF1, each with two different requests that collide on session, time, sequence and counters: two rows, $1.00, as at main."""

    def test_the_head_stores_one_array_the_deployed_writer_another_and_the_repair_keeps_both(self):
        self.assertEqual(self.head_stores(request(arguments=array(19000))), 1)
        self.assertEqual(self.main_stores(request(arguments=array(21000))), 1)
        repaired = self.repair()
        self.assertEqual((repaired["duplicates"], self.rows(), self.billed()), (0, 2, (14, 1.0)))

    def test_the_deployed_writer_stores_one_array_and_the_head_receives_another_after_the_upgrade(self):
        self.assertEqual(self.main_stores(request(arguments=array(19000))), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(request(arguments=array(21000))), 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_a_spaced_array_of_four_strings_and_another_of_five_with_the_same_first_and_last_are_two_requests(self):
        four = json.dumps(ARRAY)
        five = json.dumps(ARRAY[:3] + ["ab" * 2600 + "9", ARRAY[3]])
        self.assertEqual(self.main_stores(request(arguments=four)), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(request(arguments=five)), 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_two_rows_of_the_deployed_writer_of_one_layout_stay_two_after_the_repair(self):
        self.assertEqual(self.main_stores(request(arguments=array(19000))), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.main_stores(request(arguments=array(21000))), 1)
        repaired = self.repair()
        self.assertEqual((repaired["duplicates"], self.rows(), self.billed()), (0, 2, (14, 1.0)))

    def test_the_residual_a_record_the_deployed_writer_stored_spaced_is_stored_again_when_the_head_receives_it_compact(self):
        # not wanted, and documented (see the top): the same spaced array of long strings and its compact form read as two requests
        body = lambda arguments: codex_export(T0, "codex.tool_result", session="c-1", tool_name="shell", call_id="call-1", success="true", arguments=arguments, output="ok")  # noqa: E731
        self.assertEqual(self.main_stores(body(SPACED_ARRAY)), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(body(COMPACT_ARRAY)), 1)
        self.assertEqual(self.rows(), 2)


if __name__ == "__main__":
    unittest.main()
