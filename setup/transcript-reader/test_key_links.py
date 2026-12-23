"""A reply that names a key an earlier reply asked links to that reply (build_prototype.link_key_mentions, run by mark_sheets in every build path).

Run from the repo root: python3 -m unittest setup/transcript-reader/test_key_links.py
the owner, 2026-11-28: reminders of open keyed calls must link each key to the reply that asked it, and this layer makes the links, not the model
that runs the session. The asking replies here are the shapes the answer sheet reads (a table with a Key column, a bold lead with its choices as bullets): the same reading decides what a
key is.
"""

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from reader import builder  # noqa: E402

TABLE = "Two calls.\n\n| Key | Call | Recommended |\n|---|---|---|\n| {a} | Which theme? | `dark` |\n| {b} | Which worker? | `codex` |\n\nAnswer as {a}=...; {b}=..."
BULLETS = "Two more.\n\n**{a} Keep the banner?** Context line.\n- `yes`: keep it\n- `no`: drop it\n\n**{b} Drop the intro?**\n- `yes`: drop it\n- `no`: keep it\n"


def turn(n, reply, source="wake"):
    return {"uid": f"uid-{n:02d}-aaaa", "source": source, "reply": reply, "at": 1000.0 + n * 60, "reply_at": 1000.0 + n * 60 + 5, "input": "", "kind": "wake"}


def marked(replies):
    exchanges = [turn(n, reply) for n, reply in enumerate(replies)]
    builder.mark_sheets([{"id": "abcdef12-0000-4000-8000-000000000000", "exchanges": exchanges}])
    return exchanges


def links(exchanges):
    return [e.get("key_links") for e in exchanges]


class KeyMentions(unittest.TestCase):
    def test_the_keys_a_reply_names_in_its_prose_are_the_words_of_the_forms_a_reminder_uses(self):
        mentioned = builder.key_mentions("Still open: E1-E3 and F1, F2; answer as `E1=a` (not G9). E1=a is the form. H2O, v2 and HR2 are not keys. A4 and B12 are.")
        self.assertEqual(mentioned, {"E1", "E3", "F1", "F2", "G9", "A4", "B12"})

    def test_a_code_span_and_a_code_block_name_no_key(self):
        text = "Run `git log E1` now.\n\n```\nE2 = 3\nF9\n```\n\n~~~\nG1\n~~~\n\nBut E3 is prose."
        self.assertEqual(builder.key_mentions(text), {"E3"})

    def test_a_key_in_a_later_reply_links_to_the_reply_that_asked_it_in_every_form(self):
        replies = [TABLE.format(a="E1", b="E2"), "Nothing to say.", "Your answer to E1 is open.", "Reminder: E1=a was asked.", "Range E1-E2 and list E1, E2."]
        found = links(marked(replies))
        self.assertEqual(found[0], None, "the reply that asks the keys links nothing, though it names them")
        self.assertEqual(found[1], None)
        self.assertEqual(found[2], {"E1": "uid-00-aaaa"})
        self.assertEqual(found[3], {"E1": "uid-00-aaaa"})
        self.assertEqual(found[4], {"E1": "uid-00-aaaa", "E2": "uid-00-aaaa"})

    def test_each_key_links_to_the_reply_that_asked_it_when_they_were_asked_in_different_ones(self):
        found = links(marked([TABLE.format(a="E1", b="E2"), BULLETS.format(a="F1", b="F2"), "Open: E1-E2 and F1-F2."]))
        self.assertEqual(found[2], {"E1": "uid-00-aaaa", "E2": "uid-00-aaaa", "F1": "uid-01-aaaa", "F2": "uid-01-aaaa"})

    def test_a_key_reused_on_another_day_links_to_the_most_recent_reply_before_the_mention_not_the_first(self):
        found = links(marked([TABLE.format(a="E1", b="E2"), "Open: E1.", TABLE.format(a="E1", b="E3"), "Open: E1, E2, E3."]))
        self.assertEqual(found[1], {"E1": "uid-00-aaaa"}, "before the key is asked again it is the first ask")
        self.assertEqual(found[3], {"E1": "uid-02-aaaa", "E2": "uid-00-aaaa", "E3": "uid-02-aaaa"}, "after, the newest reply that asked each key")

    def test_a_reply_that_asks_a_key_again_links_it_to_no_earlier_ask(self):
        replies = [TABLE.format(a="E1", b="E2"), TABLE.format(a="E1", b="E3") + "\n\nE2 is still open from before."]
        found = links(marked(replies))
        self.assertEqual(found[1], {"E2": "uid-00-aaaa"}, "E2 links to the earlier ask; E1, which this reply asks again, links to nothing")

    def test_a_key_nothing_asked_and_a_key_named_before_it_was_asked_link_nothing(self):
        found = links(marked(["Open: E1 and Z9.", TABLE.format(a="E1", b="E2"), "Open: Z9."]))
        self.assertEqual(found, [None, None, None])

    def test_a_key_in_a_code_span_or_a_code_block_links_nothing(self):
        found = links(marked([TABLE.format(a="E1", b="E2"), "Answer with `E1=a`.\n\n```\nE2=b\n```"]))
        self.assertEqual(found[1], None)

    def test_a_chain_is_one_conversation_so_a_key_asked_before_a_clear_links(self):
        # A chain's turns are one list (build_prototype.chain_exchanges), whatever session wrote them: the first ask is in the first session.
        exchanges = [turn(0, TABLE.format(a="E1", b="E2")), {**turn(1, ""), "source": "session", "kind": "cleared"}, turn(2, "E1-E2 open.")]
        builder.mark_sheets([{"id": "abcdef12-0000-4000-8000-000000000000", "exchanges": exchanges}])
        self.assertEqual(exchanges[2]["key_links"], {"E1": "uid-00-aaaa", "E2": "uid-00-aaaa"})

    def test_a_turn_with_no_id_asks_nothing_that_can_be_linked(self):
        asking = turn(0, TABLE.format(a="E1", b="E2"))
        del asking["uid"]
        exchanges = [asking, turn(1, "Open: E1.")]
        builder.mark_sheets([{"id": "abcdef12-0000-4000-8000-000000000000", "exchanges": exchanges}])
        self.assertNotIn("key_links", exchanges[1])

    def test_the_links_are_recomputed_the_same_each_time_and_do_not_change_what_else_a_turn_holds(self):
        replies = [TABLE.format(a="E1", b="E2"), "Open: E1."]
        one, two = marked(replies), marked(replies)
        self.assertEqual(one, two)
        self.assertEqual(one[0]["sheet_count"], 2)
        self.assertEqual([c["key"] for c in one[0]["sheet_cards"]], ["E1", "E2"])

    def test_an_older_turn_the_newest_object_keeps_as_a_skeleton_has_no_key_links(self):
        exchanges = marked([TABLE.format(a="E1", b="E2"), "Open: E1."])
        self.assertIn("key_links", exchanges[1])
        light = builder.skeleton(exchanges[1])
        self.assertNotIn("key_links", light)
        self.assertNotIn("reply", light)
        self.assertEqual(light["at"], exchanges[1]["at"], "what the page counts and orders by stays")


if __name__ == "__main__":
    unittest.main()
