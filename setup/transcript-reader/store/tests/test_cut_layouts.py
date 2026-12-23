"""Two layouts of one long JSON text, each cut to its cap, are one text (the fourteenth Opus review, S1).

The deployed writer keeps a JSON argument as the producer laid it out, with spaces; this version writes a document compactly. Each cuts the text to its cap (4,000 characters) by length, so the head and tail
that stay start and end at other places of the document and differ in spacing, and `startswith` failed before the size of the cut was read: one record delivered to both writers was two rows. The kept
pieces of two cut JSON texts are now compared with the blanks outside strings left out. Every text and number is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask, sameness  # noqa: E402
from test_identity_proof import T0, Mixed  # noqa: E402
from test_repair_proof import codex_export  # noqa: E402


def document(count: int = 260) -> dict:
    return {"items": [{"id": number, "name": f"item-{number}", "tags": ["a", "b"]} for number in range(count)]}


SPACED = json.dumps(document())
COMPACT = json.dumps(document(), separators=(",", ":"))


def cut(text: str) -> str:
    return mask.cap_text(text, 4000)[0]


class Rule(unittest.TestCase):
    def test_the_two_layouts_of_one_document_are_one_text_once_cut(self):
        self.assertGreater(len(SPACED), 6000)
        self.assertNotEqual(cut(SPACED), cut(COMPACT))
        self.assertTrue(sameness.same_text(cut(SPACED), cut(COMPACT), single=True))
        self.assertTrue(sameness.same_text(cut(COMPACT), cut(SPACED), single=True))

    def test_two_documents_that_differ_at_the_start_or_the_end_are_two_texts_in_any_layout(self):
        other = json.dumps({**document(), "items": [{"id": -1, "name": "first", "tags": []}] + document()["items"][1:]})
        self.assertFalse(sameness.same_text(cut(SPACED), cut(other), single=True))
        self.assertFalse(sameness.same_text(cut(COMPACT), cut(other), single=True))
        tail = json.dumps({"items": document()["items"][:-1] + [{"id": -2, "name": "last", "tags": []}]})
        self.assertFalse(sameness.same_text(cut(SPACED), cut(tail), single=True))

    def test_the_same_layout_is_still_told_apart_by_the_size_of_the_cut(self):
        longer = json.dumps(document(300))
        self.assertFalse(sameness.same_text(cut(SPACED), cut(longer), single=True))


class Stores(Mixed):
    def body(self, arguments: str) -> dict:
        return codex_export(T0, "codex.tool_result", session="c-1", tool_name="shell", call_id="call-1", success="true", arguments=arguments, output="ok")

    def test_a_record_the_deployed_writer_stored_spaced_is_the_row_head_receives_again(self):
        self.assertEqual(self.main_stores(self.body(SPACED)), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(self.body(SPACED)), 0)
        self.assertEqual(self.rows(), 1)

    def test_and_a_late_copy_of_it_is_removed_by_the_repair(self):
        self.assertEqual(self.head_stores(self.body(SPACED)), 1)
        self.assertEqual(self.main_stores(self.body(SPACED)), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.rows(), 1)


if __name__ == "__main__":
    unittest.main()
