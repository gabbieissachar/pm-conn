"""A mark is a wildcard only against a record the deployed writer may have masked (the thirteenth Opus review, S2).

Two requests of one key that carry `curl -H "Authorization: Bearer <secret>" https://a.example` and the same with `-H "Accept: x"` after the header mask to texts that differ by what comes after
the mark. A mark stands for any run, so one text covered the other and head alone kept one of the two ($0.50 of the second was not counted). Between two texts this version masked equal input gives
equal marks, so they are compared as they are; against a row the deployed writer stored (no key version, or a legacy key: it masks by rules of its own) a mark still stands for what it replaced.
The rule is tested here with the marks themselves; the two requests through an ingest hold a secret-shaped value and are in the held-out file `test_masked_marks_ingest.py` (a secret scanner flags
the value). Every text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import sameness, telemetry  # noqa: E402


def row(attrs: str, *, deployed: bool) -> dict:
    """The columns of a stored row that `telemetry.row_view` reads, as a map (a row of this version holds a key version and no legacy key)."""
    return {"event_name": "api_request", "attrs": attrs, "resource": "{}", "at": 1.0, "sequence": 5, "key_version": None if deployed else 1, "legacy_key": None,
            "prompt_id": None, "tool_use_id": None, "session_id": "s-1", "session_digest": None,
            **{name: None for name in telemetry.STABLE_FIELDS}}


class _Row(dict):
    """A map that reads like a `sqlite3.Row` (`keys()`, item access by name)."""


class TheRule(unittest.TestCase):
    def test_a_mark_is_a_wildcard_only_when_asked_to_be(self):
        one, two = '{"cmd":"a [masked:auth]"}', '{"cmd":"a [masked:auth]\\" -H \\"Accept: x"}'
        self.assertTrue(sameness.same_text(one, two))
        self.assertFalse(sameness.same_text(one, two, wild=False))
        self.assertTrue(sameness.same_text(one, one, wild=False))
        self.assertTrue(sameness.same_text('{"a": 1, "b": "[masked:x]"}', '{ "b":"[masked:x]", "a":1 }', wild=False), "documents are still compared as documents")
        self.assertFalse(sameness.same_attrs({"n": "[masked:secret]"}, {"n": 7}, wild=False))
        self.assertTrue(sameness.same_attrs({"n": "[masked:secret]"}, {"n": 7}))

    def test_two_rows_of_this_version_are_compared_as_they_are_and_a_row_of_the_deployed_writer_through_its_marks(self):
        one, two = '{"cmd":"a [masked:auth]"}', '{"cmd":"a [masked:auth]\\" -H \\"Accept: x"}'
        mine_one, mine_two = _Row(row(one, deployed=False)), _Row(row(two, deployed=False))
        self.assertFalse(telemetry.same_retained(telemetry.row_view(mine_one), telemetry.row_view(mine_two)), "both masked by this version: two requests")
        main_two = _Row(row(two, deployed=True))
        self.assertTrue(telemetry.same_retained(telemetry.row_view(mine_one), telemetry.row_view(main_two)), "the deployed writer's mark stands for what it replaced")
        self.assertTrue(telemetry.same_retained(telemetry.row_view(mine_one), telemetry.row_view(_Row(row(one, deployed=False)))))


if __name__ == "__main__":
    unittest.main()
