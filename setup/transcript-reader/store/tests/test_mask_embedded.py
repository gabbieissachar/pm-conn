"""A document written as text inside a field is masked as the same document written as values would be (the ninth review, must-fix 4).

`mask_json` reads a string that is a whole JSON object or array as a document, and reads a list or a map under a weak credential name (`tokens`, `api_keys_prod`: `_container_tier`)
leaf by leaf, masking only the string that is long and looks random. The recursive read of the embedded document did not carry that rule down, so a random value in a list that was
written as text (a tool's arguments, a response body held in a field) stayed whole where the same list written as values was masked. The rule the string stands under, inherited from
the container that holds it or given by the name of the key that holds it, now goes into the document inside it. Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402
from test_mask_tiers import GONE, ONE, TWO  # noqa: E402

WEAK_NAMES = ("tokens", "design_tokens", "api_keys_prod", "TOKENS_V2", "tokens_by_env", "SHARED_SECRETS_JSON")
STRONG_NAMES = ("api_keys", "credentials", "refresh_tokens")


def read(masked):
    """A masked value with every string that is a whole document read as one, so a document written as text and the same one written as values compare equal."""
    if isinstance(masked, str) and masked[:1] in ("{", "["):
        try:
            return read(json.loads(masked))
        except ValueError:
            return masked
    if isinstance(masked, dict):
        return {key: read(value) for key, value in masked.items()}
    if isinstance(masked, list):
        return [read(value) for value in masked]
    return masked


class TheSameDocument(unittest.TestCase):
    def both(self, build):
        """The masked result of the document as values and as text, and the counts of each."""
        as_values, counts_values = mask.mask_json(build(lambda value: value))
        as_text, counts_text = mask.mask_json(build(lambda value: json.dumps(value)))
        return as_values, counts_values, as_text, counts_text

    def test_a_list_or_map_written_as_text_in_the_field_a_weak_name_holds_loses_nothing_the_values_would(self):
        """The field's own name already replaces a string it holds whole (`_credential_field`): nothing of the document stays, which is more than the leaf-by-leaf read of the same
        document as values leaves masked, and never less."""
        for name in WEAK_NAMES:
            for document in ([ONE, "plain words", TWO], {"AU": ONE, "DE": TWO, "note": "words stay"}):
                values, counts_values, text, counts_text = self.both(lambda wrap: {name: wrap(document)})
                self.assertNotIn(ONE, json.dumps(text), name)
                self.assertNotIn(TWO, json.dumps(text), name)
                self.assertEqual(text, {name: GONE}, name)
                self.assertGreaterEqual(sum(counts_text.values()), 1, name)

    def test_a_document_inside_a_list_that_a_weak_name_holds_reads_under_the_name_too(self):
        """The rule is inherited: the string is in a list under the name, and the document inside the string has the list inside it."""
        for name in WEAK_NAMES:
            values, _, text, _ = self.both(lambda wrap: {name: [wrap({"inner": [ONE, "words"]}), "plain"]})
            self.assertEqual(values, {name: [{"inner": [GONE, "words"]}, "plain"]}, name)
            self.assertEqual(read(text), values, name)

    def test_a_document_two_strings_deep_is_read_under_the_rule_at_each_level(self):
        """`payload` holds a document as text, which holds a list under `tokens`: written as values the list is read leaf by leaf; written as text the field `tokens` holds it as a string
        and replaces it whole (as in the first test); and a list that is the item of such a list, itself written as text, is read under the rule the list stands under."""
        values, _, text, _ = self.both(lambda wrap: {"payload": wrap({"tokens": wrap([ONE, "words"])})})
        self.assertEqual(values, {"payload": {"tokens": [GONE, "words"]}})
        self.assertEqual(read(text), {"payload": {"tokens": GONE}})
        values, _, text, _ = self.both(lambda wrap: {"payload": wrap({"tokens": [wrap([ONE, "words"]), "plain"]})})
        self.assertEqual(values, {"payload": {"tokens": [[GONE, "words"], "plain"]}})
        self.assertEqual(read(text), values)

    def test_a_strong_name_masks_the_whole_list_as_values_and_as_text(self):
        for name in STRONG_NAMES:
            values, _, text, _ = self.both(lambda wrap: {name: wrap([ONE, "plain words"])})
            self.assertEqual(values, {name: GONE}, name)
            self.assertEqual(read(text), values, name)

    def test_a_document_that_no_credential_name_holds_stays_as_it_was_in_both_forms(self):
        for name in ("items", "settings", "hosts"):
            values, counts_values, text, counts_text = self.both(lambda wrap: {name: wrap([ONE, "plain words"])})
            self.assertEqual(values, {name: [ONE, "plain words"]}, name)
            self.assertEqual(read(text), values, name)
            self.assertEqual((counts_values, counts_text), ({}, {}), name)

    def test_a_text_that_only_looks_like_a_document_is_text(self):
        out, counts = mask.mask_json({"settings": ["[" + ONE + " is not json"]})
        self.assertEqual(out, {"settings": ["[" + ONE + " is not json"]})
        self.assertEqual(counts, {})

    def test_the_layout_of_the_text_is_kept_when_something_was_masked(self):
        text = '{\n  "inner": [\n    "%s",\n    "words"\n  ]\n}' % ONE
        out, counts = mask.mask_json({"tokens": [text]})
        self.assertEqual(out, {"tokens": ['{\n  "inner": [\n    "%s",\n    "words"\n  ]\n}' % GONE]})
        self.assertEqual(counts, {"secret": 1})


if __name__ == "__main__":
    unittest.main()
