"""Landing labels that still named the wrong subject (the ninth review, should-fix 3, and the Opus review, nit 1).

"Superseded by fix-23. On Friday this fix landed." read `closed, low`: the phrase of time that opens the clause cut the subject off (it was taken for a phrase that describes it), and
"We observed the replacement landed." read `delivered, high`: `we` was taken for the subject of `landed`. And `no` followed by up to four words negated a landing verb a whole phrase
away ("with no further changes this fix merged into main"). A phrase of time that opens a clause is skipped, a pronoun or `this fix` is the subject only as the last noun before the verb,
and `no` and `nothing` negate the verb in the forms that say it (`no changes landed`, `no part of this fix landed`, `nothing from this fix landed`, `neither ... nor`).
Every note is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import outcomes  # noqa: E402
from test_outcomes import ClosedNotDelivered  # noqa: E402


class Subjects(ClosedNotDelivered):
    def verdict(self, note: str) -> tuple:
        label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
        return label[0], label[3]

    def test_a_phrase_of_time_in_front_of_the_subject_does_not_take_it_away(self):
        for note in ("Superseded by fix-23. On Friday this fix landed.", "Superseded by fix-23. In March this fix landed on main.", "Superseded by fix-23. Last week we landed this part.",
                     "Superseded by fix-23. On Friday at 5pm this change merged.", "Superseded by fix-23\nOn 2026-12-04 this fix landed.", "Superseded by fix-23. This week our branch landed.",
                     "Superseded by fix-23. After review this fix landed.", "Superseded by fix-23. With no review needed this fix landed."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_and_the_replacement_after_one_is_still_the_replacement(self):
        for note in ("Superseded by fix-23. On Friday the replacement landed.", "Superseded by fix-23. In March the replacement for this fix landed on main.",
                     "Superseded by fix-23. On Friday that PR merged.", "Superseded by task 13. Last week task 13 merged.", "Superseded by fix-23. After review the replacement landed."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)

    def test_a_word_that_reports_whatever_it_is_does_not_make_we_the_subject_of_the_landing_verb(self):
        for note in ("Superseded by fix-23. We observed the replacement landed.", "Superseded by fix-23. We noticed the replacement merged first.",
                     "Superseded by fix-23. I think the replacement landed.", "Superseded by fix-23. We hear the replacement landed on Tuesday.",
                     "Superseded by fix-23. We were told the replacement landed.", "Superseded by task 13. We all agree task 13 merged first."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)

    def test_we_and_this_fix_are_still_the_subject_when_they_stand_in_front_of_the_verb(self):
        for note in ("Superseded by fix-23, but we landed this part ourselves.", "Superseded by fix-23. We finally landed it.", "Superseded by fix-23. I also merged the guard.",
                     "Superseded by fix-23, but this fix then landed on main.", "Superseded by fix-23. We observed this fix landed on Tuesday."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)

    def test_the_subject_text_is_what_the_clause_says_after_a_phrase_of_time(self):
        note = "Superseded by fix-23. On Friday this fix landed."
        self.assertEqual(outcomes.landing_subject(note, note.index("landed")).strip(), "this fix")
        note = "In March the replacement for this fix landed"
        self.assertEqual(outcomes.landing_subject(note, note.index("landed")).strip(), "the replacement")


class Auxiliaries(ClosedNotDelivered):
    """The tenth review, should-fix 3: after "Superseded by fix-23." both "This fix was merged into main." and "Our branch has landed." read `closed, low`: an auxiliary verb between the
    subject and the landing verb hid the subject. It is part of the verb; a reporting word or another subject in between still is not the subject."""

    def verdict(self, note: str) -> tuple:
        label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
        return label[0], label[3]

    def test_an_auxiliary_verb_between_this_task_and_its_landing_verb_keeps_the_subject(self):
        for note in ("Superseded by fix-23. This fix was merged into main.", "Superseded by fix-23. Our branch has landed.", "Superseded by fix-23. This change has been merged into main.",
                     "Superseded by fix-23. We had already landed it.", "Superseded by fix-23. On Friday this fix was landed.",
                     "Superseded by fix-23, but this fix has finally landed."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_a_modal_a_future_and_a_plan_are_not_a_landing(self):
        """The eleventh reviews (Codex should-fix 3, Opus S3): after "Superseded by fix-23." a proposal, a condition or a plan of this task read `delivered, high`."""
        for note in ("Superseded by fix-23. This fix would have landed.", "Superseded by fix-23. This fix should be merged.", "Superseded by fix-23. This fix will be merged later.",
                     "Superseded by fix-23. This fix was to be merged, but fix-23 landed.", "Superseded by fix-23. This fix should be merged into main.",
                     "Superseded by fix-23. If this fix had landed, the retry would work.", "Superseded by fix-23. My branch will have landed by Friday.",
                     "Superseded by fix-23. Our branch could be merged.", "Superseded by fix-23. This change must be merged.", "Superseded by fix-23. This fix may land next week.",
                     "Superseded by fix-23. This fix might have merged."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)

    def test_the_replacement_with_an_auxiliary_verb_is_still_the_replacement(self):
        for note in ("Superseded by fix-23. The replacement was merged into main.", "Superseded by fix-23. That PR has landed.", "Superseded by task 13. Task 13 has been merged.",
                     "Superseded by fix-23. We were told the replacement was merged.", "Superseded by fix-23. We saw that the replacement has landed."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)

    def test_a_negation_still_wins_over_an_auxiliary_verb(self):
        for note in ("Superseded by fix-23. This fix was not merged into main.", "Superseded by fix-23. Our branch has never landed.", "Superseded by fix-23. This fix wasn't merged."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertTrue(outcomes.says_not_landed(note), note)


class PastObligations(ClosedNotDelivered):
    """The Opus round-12 review, N1: "This fix had to be merged first." read `closed, low` once `to` made a plan of the verb after it: `had to`, `got to` and `was able to` are past."""

    def verdict(self, note: str) -> tuple:
        label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
        return label[0], label[3]

    def test_had_to_got_to_and_was_able_to_are_past(self):
        for note in ("Superseded by fix-23. This fix had to be merged first.", "Superseded by fix-23. Our branch got to be merged on Friday.", "Superseded by fix-23. This fix was able to be merged.",
                     "Superseded by fix-23. This change was able to be merged into main."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_a_plain_to_is_still_a_plan(self):
        for note in ("Superseded by fix-23. This fix was to be merged.", "Superseded by fix-23. This fix has to be merged.", "Superseded by fix-23. This fix needs to land."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)


class EmbeddedConditions(ClosedNotDelivered):
    """The twelfth Codex review, should-fix 6: after "Superseded by fix-23." the sentence "The test will pass if this fix is merged into main." read `delivered, high`: the clause did not open
    with `if`, so the verb of the condition counted as a landing. A conditional word anywhere in the clause in front of the verb makes it a condition."""

    def verdict(self, note: str) -> tuple:
        label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
        return label[0], label[3]

    def test_a_condition_inside_the_clause_is_no_landing(self):
        for note in ("Superseded by fix-23. The test will pass if this fix is merged into main.", "Superseded by fix-23. The retry works only if our branch has landed.",
                     "Superseded by fix-23. Nobody knows whether this fix landed.", "Superseded by fix-23. That holds unless this fix was merged.",
                     "Superseded by fix-23. The test passes in case this change merged."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)
            self.assertFalse(outcomes.says_not_landed(note), note)

    def test_a_condition_after_the_verb_or_in_another_clause_changes_nothing(self):
        for note in ("Superseded by fix-23. This fix landed if that matters.", "Superseded by fix-23. If the tests fail, retry. This fix landed.",
                     "Superseded by fix-23. The tests pass and this fix was merged into main.", "Superseded by fix-23, but this fix was merged even if the check was slow."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)


class OpeningPhrases(ClosedNotDelivered):
    """The tenth Opus review, nit 6: an opening phrase with `the` in it, or of more than four words, hid the subject ("In the end this fix landed" read `closed`): the preposition that opens it
    cut the subject to nothing."""

    def verdict(self, note: str) -> tuple:
        label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
        return label[0], label[3]

    def test_a_phrase_that_opens_the_clause_does_not_take_the_subject_away(self):
        for note in ("Superseded by fix-23. In the end this fix landed.", "Superseded by fix-23. On the morning of the 4th this fix landed.",
                     "Superseded by fix-23. After a quick review on Monday this fix landed.", "Superseded by fix-23. In the meantime our branch was merged into main.",
                     "Superseded by fix-23. At the end of the week we landed this part."):
            self.assertEqual(self.verdict(note), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_and_the_replacement_after_one_is_still_the_replacement(self):
        for note in ("Superseded by fix-23. In the end the replacement landed.", "Superseded by fix-23. On the morning of the 4th the replacement for this fix landed.",
                     "Superseded by fix-23. After a quick review on Monday that PR merged.", "Superseded by fix-23. In the end the replacement of this fix was merged into main."):
            self.assertEqual(self.verdict(note), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)


class Negation(ClosedNotDelivered):
    def test_no_far_back_does_not_negate_the_landing_verb(self):
        for note in ("Superseded by fix-23, but with no further changes this fix merged into main.", "Done with no time to spare; this fix landed on Friday.",
                     "It merged into main after no complaints from the team.", "Superseded by fix-23, but with no further changes we landed this part."):
            self.assertFalse(outcomes.says_not_landed(note), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_no_and_nothing_in_the_forms_that_say_it_still_do(self):
        for note in ("no changes landed", "no further changes landed", "Nothing landed.", "none of this fix landed", "No part of this fix landed", "no piece of it merged",
                     "nothing from this fix landed", "neither this fix nor the replacement landed", "Closed: neither the guard nor the retry merged.", "no one merged it"):
            self.assertTrue(outcomes.says_not_landed(note), note)
            self.assertFalse(outcomes.says_landed(note), note)


if __name__ == "__main__":
    unittest.main()
