"""Capture option 1: outcome labels from Firstmate's records, read only, linked to sessions by evidence the store holds.

Made-up homes (fm_fixture.py), made-up sessions ingested the ordinary way. Nothing here touches a real Firstmate home or the live store."""

from __future__ import annotations

import json
import sqlite3
import time
import unittest
from pathlib import Path

import synth
from base import StoreCase
from fm_fixture import FmHome, tree_fingerprint
from rstore import config, daemon, db, forget, outcomes, schema

T0 = synth.T0
NOW = T0 + 5000


def settings_for(*homes: FmHome, **extra) -> config.Settings:
    return config.Settings(firstmate_homes=[str(h.path) for h in homes], **extra)


class Parsing(unittest.TestCase):
    def test_status_lines_flags_continuations_and_until(self):
        text = ("working [at=1790000100] [key=plan-1]: reading the brief\n"
                "paused [at=1790000200] until 2026-11-28T17:20Z: waiting on the captain\n"
                "needs-decision [at=1790000300] [key=pick-a]: which option?\n"
                "  option A or option B\n"
                "resolved [at=1790000400] [key=pick-a]: A\n"
                "done [at=1790000500]: ready in branch fm/x\n"
                "note: a free note with no stamp\n")
        lines = outcomes.parse_status(text)
        self.assertEqual([l.state for l in lines], ["working", "paused", "needs-decision", "resolved", "done", "note"])
        self.assertEqual([l.at for l in lines][:5], [1790000100.0, 1790000200.0, 1790000300.0, 1790000400.0, 1790000500.0])
        self.assertEqual(lines[0].key, "plan-1")
        self.assertEqual(lines[1].until, "2026-11-28T17:20Z")
        self.assertIn("option A or option B", lines[2].text)
        self.assertEqual(lines[5].at, None)

    def test_list_output_with_quoted_commas_newlines_and_dashes(self):
        from fm_fixture import toon
        rows = [{"id": "a-1", "state": "done", "kind": "ship", "repo": "conn", "title": "Fix, then \"ship\"", "closed": "2026-12-02", "created": "",
                 "links": "report:data/a-1/report.md", "body": "Captain decision:\nJordan 2026-12-02: \"land it\"\n\nCreated: x"}]
        parsed = outcomes.parse_list(toon(rows, ["id", "state", "kind", "repo", "title", "closed", "created", "links", "body"]))
        self.assertEqual(len(parsed), 1)
        self.assertEqual(parsed[0]["title"], 'Fix, then "ship"')
        self.assertEqual(parsed[0]["created"], "")
        self.assertEqual(parsed[0]["links"], "report:data/a-1/report.md")
        self.assertIn('Jordan 2026-12-02: "land it"', parsed[0]["body"])
        self.assertEqual(outcomes.parse_list("nothing useful here"), [])

    def test_markdown_backlog_rows_sections_and_decisions(self):
        text = ("# Backlog\n\n## In flight\n- [ ] t-1 - Build it (repo: conn) (kind: ship) (since 2026-12-01)\n  Created: 2026-12-01T01:00:00Z\n\n"
                "## Done\n- [x] t-2 - Wrote it (repo: personal) (kind: scout) (reported 2026-12-02)\n  Resolution recorded by fm-captain-hold.\n\n"
                "  Captain decision:\n  the owner 2026-12-02, on \"Land it?\": \"yes\"\n\n  Created: x\n")
        rows = {r["id"]: r for r in outcomes.parse_markdown_backlog(text)}
        self.assertEqual(rows["t-1"]["state"], "in_flight")
        self.assertEqual(rows["t-2"]["state"], "done")
        self.assertEqual((rows["t-2"]["kind"], rows["t-2"]["closed"]), ("scout", "2026-12-02"))
        self.assertEqual(outcomes.decisions_in(rows["t-2"]["body"]), ['the owner 2026-12-02, on "Land it?": "yes"'])

    def test_a_bare_date_is_utc_midnight(self):
        self.assertEqual(outcomes.date_epoch("1970-01-02"), 86400.0)
        self.assertIsNone(outcomes.date_epoch("-"))
        self.assertIsNone(outcomes.date_epoch("2026-13-45"))


class Labels(unittest.TestCase):
    def label(self, status="", terminal=(), backlog=None):
        return outcomes.label_for(outcomes.parse_status(status), list(terminal), backlog or {}, {})

    def test_the_strongest_evidence_wins(self):
        self.assertEqual(self.label("done [at=5]: x", backlog={"state": "done", "closed": "2026-12-02"})[:2], ("delivered", "backlog"))
        self.assertEqual(self.label("failed [at=5]: x", terminal=[{"state": "done", "created_epoch": "9"}])[:2], ("delivered", "terminal_outcome"))
        self.assertEqual(self.label("done [at=5]: x")[:2], ("worker_done", "status"))
        self.assertEqual(self.label("working [at=1]: a\nfailed [at=5]: b")[0], "failed")
        self.assertEqual(self.label("working [at=1]: a\nblocked [at=5]: b")[0], "blocked")
        self.assertEqual(self.label("needs-decision [at=5]: b")[0], "needs_decision")
        self.assertEqual(self.label("working [at=1]: a\npaused [at=5]: b")[0], "in_flight")
        self.assertEqual(self.label(backlog={"state": "in_flight"})[0], "in_flight")
        self.assertEqual(self.label()[0], "unknown")

    def test_resolved_notes_and_continuations_do_not_change_the_last_word(self):
        self.assertEqual(self.label("done [at=5]: x\nresolved [at=6] [key=k]: y\nnote: z")[0], "worker_done")


class ClosedNotDelivered(unittest.TestCase):
    """A backlog close says the task ended, not that its work landed (review S5)."""

    def label(self, status="", terminal=(), backlog=None, meta=None):
        return outcomes.label_for(outcomes.parse_status(status), list(terminal), backlog or {}, meta or {})

    def close(self, body="", **extra):
        return {"state": "done", "closed": "2026-12-02", "body": body, **extra}

    def test_a_close_whose_note_says_it_was_superseded_or_a_duplicate_is_closed_and_low(self):
        for note in ("Superseded 2026-10-26", "Duplicate hold filed in error. Closed with no decision recorded.", "Dropped: not landed.", "Rejected by the captain"):
            label = self.label("working [at=1]: x", backlog=self.close(note))
            self.assertEqual((label[0], label[1], label[3]), ("closed", "backlog", "low"), note)

    def test_a_close_after_a_worker_that_never_said_done_is_closed_and_low(self):
        for last in ("blocked", "needs-decision", "failed"):
            label = self.label(f"working [at=1]: a\n{last} [at=5]: b", backlog=self.close())
            self.assertEqual((label[0], label[3]), ("closed", "low"), last)

    def test_a_terminal_done_record_or_a_landing_head_keeps_a_close_delivered(self):
        note = "Superseded by a later task, but this one landed first"
        self.assertEqual(self.label("blocked [at=5]: b", terminal=[{"state": "done", "created_epoch": "9"}], backlog=self.close(note))[0], "delivered")
        self.assertEqual(self.label("blocked [at=5]: b", backlog=self.close(note), meta={"local_done_head": "abc1234"})[0], "delivered")

    def test_a_note_that_says_landed_or_merged_keeps_the_close_delivered(self):
        """The second review's N6: `landed on main ... superseded`, and a note where `rejected` describes the bug that was fixed."""
        for note in ("Landed on main in the second week; the spawn path it fixed was superseded by the new one.",
                     "Fixed the bug where a reply was rejected by the guard. Merged.",
                     "The guard change merged first; the old flag was superseded in part",
                     "Superseded in part, but the guard change merged first",   # the second review's input, kept as it was written (the third round rewrote it)
                     "Dropped the old flag; the rest landed"):
            label = self.label("working [at=1]: x", backlog=self.close(note))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)

    def test_a_worker_whose_last_word_is_done_keeps_the_close_delivered(self):
        """`superseded by 13` there named one question in a list; the worker had reported done."""
        note = "Scout report made. Question 4 was superseded by 13; the rest stands."
        for status in ("done [at=5]: report in data/x/report.md", "working [at=1]: a\ndone [at=5]: b\nresolved [at=6]: c"):
            label = self.label(status, backlog=self.close(note))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), status)
        after_blocked = self.label("done [at=5]: b\nblocked [at=7]: again", backlog=self.close(note))
        self.assertEqual((after_blocked[0], after_blocked[3]), ("closed", "low"))   # the last word is what counts

    def test_a_ships_done_means_ready_and_only_a_scouts_done_is_its_delivery(self):
        """The third review: `done [at=5]: PR ready` plus `Dropped: not landed.` was delivered (high)."""
        ready = "done [at=5]: PR ready"
        for note in ("Dropped: not landed.", "Superseded by 2026-12-01-other-fix; this branch was never merged.", "Superseded by the other fix"):
            ship = self.label(ready, backlog=self.close(note, kind="ship"))
            self.assertEqual((ship[0], ship[3]), ("closed", "low"), note)
        scout = self.label("done [at=5]: report made", backlog=self.close("Superseded by 13; the code it describes was not landed.", kind="scout"))
        self.assertEqual((scout[0], scout[3]), ("delivered", "high"))
        other = self.label(ready, backlog=self.close("Superseded by 13", kind="captain"))
        self.assertEqual(other[0], "delivered")   # a decision item has no branch; nothing says its work did not land
        negated = self.label(ready, backlog=self.close("Dropped: not landed.", kind="captain"))
        self.assertEqual(negated[0], "closed")
        landed = self.label(ready, backlog=self.close("Landed on main. Superseded by 13 afterwards.", kind="ship"))
        self.assertEqual(landed[0], "delivered")   # the note itself says it landed

    def test_a_landing_word_about_the_other_task_is_not_this_tasks_landing(self):
        """The third review: `superseded by 13, which landed instead` and `duplicate of 12; 12 landed` were delivered (high); so were two more."""
        for note in ("Superseded by task 13, which landed instead.", "Duplicate of 12; 12 landed.", "Abandoned before anything landed.",
                     "superseded by 2026-09-21-other-plan, which joined the two and merged - see the report",
                     "Report in data/x/report.md\nSuperseded: the second run was on 2026-10-23 (30 of 30 checked) and the entry landed in local main. Closed on the captain's word."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        for note in ("landed on main at 1587b7d4 hours ago; superseded entirely by adopting the upstream file-staging path", "Merged. Superseded by 13 for the follow-up questions."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)

    def test_a_common_word_in_a_note_does_not_cancel_or_move_a_landing(self):
        """The fourth review (SF2): `which` and `before` are everywhere in notes, and `superseded` can be a verb with an object."""
        for note in ("Dropped the old flag, which nobody used; the rest landed", "Cancelled the retry loop, which was flaky; the fix landed",
                     "Superseded the old spawn path; validated twice before it merged", "Superseded in part, but the guard change merged first",
                     "Superseded by 13 for the follow-ups, but this one merged first"):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
        for note in ("Superseded by task 13, which landed instead.", "Superseded by 13 and it merged.", "Abandoned before anything landed."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)

    def test_a_but_that_still_talks_about_the_other_task_does_not_hand_the_note_back_and_a_description_of_a_bug_is_not_a_rejection(self):
        """The sixth round (the fifth review): "Superseded by fm-retry-2, but that one landed instead." and "Duplicate of 12, but 12 merged on 2026-11-02." read delivered, high,
        because the first "but" ended the part of the note about the other work; and "Fix: when the captain rejected a card the reply was lost; PR ready." read closed, because
        `the captain rejected` matched in the middle of a description."""
        for note in ("Superseded by fm-retry-2, but that one landed instead.", "Duplicate of 12, but 12 merged on 2026-11-02.", "Superseded by task 13, but the other fix merged first.",
                     "Duplicate of 12, but 12 landed there."):
            label = self.label("done [at=5]: ready", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        for note in ("Superseded in part, but the guard change merged first", "Superseded by 13 for the follow-ups, but this one merged first",
                     "Superseded by fm-retry-2 for the retry path, but the spawn fix landed here first."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
        description = "Fix: when the captain rejected a card the reply was lost; PR ready."
        label = self.label("done [at=5]: PR ready", backlog=self.close(description, kind="ship"))
        self.assertEqual((label[0], label[3]), ("delivered", "high"))
        for note in ("Closed: the captain rejected the approach.", "Dropped. Jordan rejected it", "The captain rejected this PR.", "Notes\nJordan rejected the approach."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)

    def test_the_subject_of_the_landing_verb_decides_before_a_pronoun_later_in_the_clause(self):
        """The sixth review: "Superseded in part, but this fix landed before we retired it." read closed, low, because the `it` it ends with made the whole clause refer to the
        other task. The subject of `landed` is `this fix`."""
        for note in ("Superseded in part, but this fix landed before we retired it.", "Duplicate of 12, but this change merged before we dropped it.",
                     "Superseded by 13 for the follow-ups, but the guard fix landed before we retired it.", "Superseded in part, but this fix landed first, so we kept it."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
        for note in ("Superseded by task 13, but that one landed before we retired it.", "Superseded by task 13, but the other fix landed before we retired it.",
                     "Duplicate of 12, but 12 merged before we retired this one.", "Superseded by task 13, but landed there instead."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        self.assertTrue(outcomes.says_landed("Superseded in part, but this fix landed before we retired it."))
        self.assertFalse(outcomes.says_landed("Superseded by task 13, but that one landed before we retired it."))

    def test_each_landing_verb_is_judged_by_its_own_subject_and_negation(self):
        """The seventh review (Codex should-fix 3, Opus should-fix 3). A verb whose subject is the other work, or whose clause says `instead`, is the other work's landing; a verb
        whose subject is this task's ("this fix", "we") is this task's wherever the note stands; and a negation reaches only the verb of its own clause."""
        closed = ("Superseded by fix-23, but this fix never landed and the replacement landed on Tuesday",
                  "Superseded by PR 456, but PR 456 merged first.", "Superseded by the retry task, but the retry task merged first.",
                  "Duplicate of fm-x-1, but that PR merged instead of this one.", "Superseded by #456, but #456 merged first.", "Superseded by task 13, but the other PR merged first.",
                  "Superseded by the new fix, but the replacement merged first.", "Duplicate of 12, but this one never merged and 12 landed")
        for note in closed:
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)
        delivered = ("Superseded by fix-23; the replacement landed on Monday and this fix landed on Tuesday", "Superseded by PR 456, but this fix merged first.",
                     "Superseded by the retry task, but this change merged first.", "Duplicate of 12, but this PR merged before we closed it.",
                     "Superseded by 13 for the follow-ups, but we landed this part ourselves.")
        for note in delivered:
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)

    def test_a_word_that_only_reports_or_describes_is_not_the_subject_of_the_landing_verb(self):
        """The eighth review, should-fix 1: `we` in "we confirmed the replacement landed" and `this fix` in "the replacement for this fix landed" stand in front of the verb and are
        not what landed. The subject is the noun that the verb belongs to: after a word that reports, and before a phrase that only describes."""
        closed = ("Superseded by fix-23, but we confirmed the replacement landed on Tuesday", "Superseded by fix-23. The replacement for this fix landed.",
                  "Superseded by fix-23\nThe replacement for this fix landed on Tuesday.", "Superseded by task 13, but we saw that task 13 merged first.",
                  "Duplicate of 12, but we noted the other fix landed first.", "Superseded by the retry task, but we verified the retry task merged first.")
        for note in closed:
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
            self.assertFalse(outcomes.says_landed(note), note)
        delivered = ("Superseded by fix-23, but we confirmed this fix landed on Tuesday", "Superseded by fix-23, but we saw that this fix merged first.",
                     "Superseded by fix-23. This fix in the retry branch landed on Tuesday.", "Superseded by 13 for the follow-ups, but we landed this part ourselves.",
                     "Duplicate of 12, but we checked that this change merged before we closed it.")
        for note in delivered:
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)
        note = "Superseded by fix-23, but we confirmed the replacement landed on Tuesday"
        self.assertEqual(outcomes.landing_subject(note, note.index("landed")).strip(), "the replacement")
        note = "The replacement for this fix landed"
        self.assertEqual(outcomes.landing_subject(note, note.index("landed")).strip(), "The replacement")

    def test_neither_nor_and_no_or_nothing_before_a_few_words_negate_the_landing_verb(self):
        """The eighth Opus review, N3: "neither this fix nor the replacement landed" read `delivered, high`, and so did "no part of this fix landed" and "nothing from this fix landed"."""
        for note in ("Superseded by fix-23, but neither this fix nor the replacement landed.", "no part of this fix landed", "nothing from this fix landed", "Nothing landed from this branch",
                     "Closed: neither the guard nor the retry merged."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
            self.assertTrue(outcomes.says_not_landed(note), note)
            self.assertFalse(outcomes.says_landed(note), note)
        for note in ("Landed; no one noticed.", "No review needed, this fix landed.", "This fix landed and nothing broke.", "Fix landed. Nor did anything else fail.", "It landed on main, no regrets."):
            self.assertTrue(outcomes.says_landed(note), note)
            self.assertFalse(outcomes.says_not_landed(note), note)

    def test_a_negation_stops_at_the_end_of_its_clause(self):
        note = "this fix never landed and the replacement landed on Tuesday"
        self.assertEqual(outcomes.landing_words(note), [(note.index("landed"), True), (note.rindex("landed"), False)])
        self.assertEqual([negated for _, negated in outcomes.landing_words("It was not merged. A later task landed.")], [True, False])
        self.assertTrue(outcomes.says_not_landed("Superseded by fix-23, but this fix never landed and the replacement landed on Tuesday"))

    def test_a_bare_it_or_there_and_a_word_that_is_not_an_id_point_at_no_other_task(self):
        """The sixth Opus review (S2): each of these read `delivered` at 539c07b and `closed` at 612a6fe, and each means this task landed. A reference is taken only after `by` or
        `of`, and only when it holds a digit, a `-` or a `/`: `OTHER_REFERENCE` took the `in` of "Superseded in part, but the guard change merged in time" for a task's name."""
        for note in ("Superseded in part, but it merged first.", "Superseded in part, but the rest of it landed on main.", "Superseded for the docs part, but the code change landed there first.",
                     "Superseded in part, but the guard change merged in time.", "Superseded by 13 for the follow-ups, but it landed first.", "Duplicate of 12, but it landed there."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)
            self.assertTrue(outcomes.says_landed(note), note)
        for note in ("Superseded by fm-retry-2, but that one landed instead.", "Duplicate of 12, but 12 landed there.", "Superseded by task 13, but 13 merged first.",
                     "Duplicate of 2026-11-02-other, but 2026-11-02-other merged in time."):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        reference = outcomes.OTHER_REFERENCE
        self.assertEqual([bool(reference.match(note, 10)) for note in ("Superseded in part", "Superseded by 13", "Superseded of x")], [False, True, True])

    def test_the_captain_rejecting_the_work_is_a_close(self):
        for note in ("Captain rejected it: not worth the cost", "Jordan rejected the approach.", "The captain rejected this PR.", "Rejected by the captain"):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        label = self.label("", backlog=self.close("Fix: a legitimate reply is no longer silently rejected by the guard.", kind="ship"))
        self.assertEqual((label[0], label[3]), ("delivered", "high"))

    def test_a_note_that_only_says_the_work_did_not_land_is_a_close_with_no_other_keyword(self):
        """The independent review: a closed ship whose worker said `done` and whose whole note was `This branch was never merged.` polled `delivered`, high. The test that
        was added with the negation rule held a second close keyword, so it did not need the negation."""
        for note in ("This branch was never merged.", "The work wasn't merged.", "Nothing was merged.", "Not merged: the review found a problem."):
            for status in ("done [at=5]: ready in branch fm/x", "working [at=1]: a", ""):
                label = self.label(status, backlog=self.close(note, kind="ship"))
                self.assertEqual((label[0], label[3]), ("closed", "low"), (note, status))
            captain = self.label("done [at=5]: x", backlog=self.close(note, kind="captain"))
            self.assertEqual(captain[0], "closed", note)
        scout = self.label("done [at=5]: report made", backlog=self.close("The code it describes was never merged.", kind="scout"))
        self.assertEqual((scout[0], scout[3]), ("delivered", "high"))   # a scout's report is its delivery
        landed = self.label("done [at=5]: ready", backlog=self.close("Landed on main. Never merged into the release branch.", kind="ship"))
        self.assertEqual(landed[0], "delivered")   # the note also says it landed

    def test_rejected_is_a_close_only_as_a_decision_and_not_in_a_description(self):
        """The third review: `fix-pending-reply-missed-guard` landed (merge 23d82513, 2026-09-21); its note says the guard silently `rejected` valid replies."""
        description = ("Fix: narrow the exclusion so a legitimate reply is no longer silently rejected by the guard twice in a row. Do not merge without sign-off.\nlocal main")
        label = self.label("", backlog=self.close(description, kind="ship"))
        self.assertEqual((label[0], label[3]), ("delivered", "high"))
        for note in ("Rejected by the captain", "rejected by the owner on 2026-09-21", "Rejected.", "Captain decision:\nRejected: not worth the cost", "Notes\n  Rejected - out of scope"):
            label = self.label("working [at=1]: x", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)

    def test_a_negated_landing_or_a_task_merge_does_not_keep_it_delivered(self):
        for note in ("Superseded: not landed", "Dropped, never merged", "Superseded; it wasn't merged", "Duplicate hold. No code landed.", "Superseded. Nothing landed.",
                     "Superseded by 13, merged into task 13", "Abandoned: it was not yet merged"):
            label = self.label("working [at=1]: x", backlog=self.close(note))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)

    def test_a_note_that_says_it_was_never_merged_into_the_target_branch_is_a_close_and_a_merge_into_another_task_is_not_a_landing(self):
        """The fifth round's review: `This branch was never merged into main.` polled `delivered`, high, because the matcher left out every `merged into`, whatever it was
        merged into. A target branch (main, master, the release branch ...) is a landing, or negated the statement that it did not land; another task is not."""
        for note in ("This branch was never merged into main.", "The branch was not merged into the main branch.", "It wasn't merged into master.", "Never merged into origin/main.",
                     "Nothing was merged into local main.", "This was not merged into the release branch.", "Not merged to main: the review found a problem."):
            for status in ("done [at=5]: ready in branch fm/x", "working [at=1]: a", ""):
                label = self.label(status, backlog=self.close(note, kind="ship"))
                self.assertEqual((label[0], label[3]), ("closed", "low"), (note, status))
        for note in ("Superseded by 13, merged into task 13", "Superseded by 13, which merged into the other fix.", "Duplicate of 12, merged into 12's branch."):
            label = self.label("done [at=5]: ready", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("closed", "low"), note)
        for note in ("Landed on main. Never merged into the release branch.", "Superseded the old spawn path. Merged into main.", "Merged into main at 1587b7d4."):
            label = self.label("done [at=5]: ready", backlog=self.close(note, kind="ship"))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)

    def test_says_landed_and_says_not_landed_read_a_merge_into_the_target_branch_but_not_into_a_task(self):
        self.assertTrue(outcomes.says_landed("Merged into main."))
        self.assertFalse(outcomes.says_not_landed("Merged into main."))
        self.assertFalse(outcomes.says_landed("This branch was never merged into main."))
        self.assertTrue(outcomes.says_not_landed("This branch was never merged into main."))
        self.assertFalse(outcomes.says_landed("merged into task 13"))
        self.assertFalse(outcomes.says_not_landed("never merged into task 13"))   # nothing about this task's branch: no landing word at all
        self.assertFalse(outcomes.says_landed("Superseded by 13, which merged into main."))   # the other task's merge

    def test_says_landed_reads_each_hit_and_its_negation(self):
        self.assertTrue(outcomes.says_landed("not merged at first, then landed"))
        self.assertFalse(outcomes.says_landed("It never landed"))
        self.assertFalse(outcomes.says_landed(""))
        self.assertFalse(outcomes.says_landed("landing page and merger talks"))   # other words

    def test_closed_is_a_label_the_schema_and_the_module_name(self):
        self.assertIn("closed", outcomes.LABELS)
        self.assertEqual(sorted(set(outcomes.LABELS)), sorted(outcomes.LABELS))
        self.assertIn("closed", outcomes.__doc__)
        self.assertIn("| closed", Path(outcomes.__file__).with_name("schema_capture.py").read_text())

    def test_a_plain_close_and_words_that_only_look_alike_stay_delivered_and_high(self):
        for note, status in (("", "done [at=5]: ready"), ("", ""), ("Added a query-cancel button; the cancellation flow is in the report.", "done [at=5]: ready"),
                             ("Captain decision:\nJordan 2026-12-02: \"land it\"", "working [at=1]: a")):
            label = self.label(status, backlog=self.close(note))
            self.assertEqual((label[0], label[3]), ("delivered", "high"), note)


class Reading(StoreCase):
    def setUp(self):
        super().setUp()
        self.fm = FmHome(self.root)
        self.settings = settings_for(self.fm)
        self.out = outcomes.Outcomes(self.conn, self.settings, self.home, clock=lambda: NOW)

    def build(self):
        fm = self.fm
        fm.status("t-landed", "working [at=1790000100]: start\ndone [at=1790000900]: ready in branch fm/t-landed\n")
        fm.meta("t-landed", window="demo:wA1:p2", worker_label="wks-landed", worktree="/wt/landed", harness="claude", kind="ship", mode="local-only",
                branch="fm/t-landed", spawn_gen="s1790000100.1.2", local_done_head="abc1234")
        fm.status("t-failed", "working [at=1790000100]: start\nfailed [at=1790000500]: could not reproduce\n")
        fm.status("t-blocked", "blocked [at=1790000600] [key=cred]: needs a login\n")
        fm.status("t-wait", "needs-decision [at=1790000700] [key=pick]: which one?\n")
        fm.status("t-live", "working [at=1790001000]: still going\n")
        fm.meta("t-live", window="demo:wA2:p3", worker_label="wks-live", worktree="/wt/live", kind="ship", spawn_gen="s1790000900.1.2")
        fm.terminal("t-term", "done", 1790000800, phase="reported")
        fm.set_backlog([
            {"id": "t-landed", "state": "done", "kind": "ship", "repo": "conn", "closed": "2026-12-02", "created": "2026-12-01", "body": "Captain decision:\nJordan 2026-12-02, on \"Land it?\": \"land it\"\n\nCreated: x"},
            {"id": "t-live", "state": "in_flight", "kind": "ship", "repo": "conn", "created": "2026-12-02"},
            {"id": "t-queued", "state": "queued", "kind": "scout", "repo": "base", "created": "2026-12-02"}])
        fm.archive_markdown("## Archived 2026-09-28\n- [x] t-old - An old one (repo: base) (kind: scout) (reported 2026-09-18)\n  Captain decision:\n  the owner 2026-09-18: \"yes, do it\"\n")
        fm.ask("ask-1", synth.sid(40), [{"at": "2026-12-01T08:00:01Z", "event": "opened", "sha": "abc"},
                                         {"at": "2026-12-01T08:10:00Z", "event": "card_answered", "key": "A1", "value": "yes"},
                                         {"at": "2026-12-01T08:20:00Z", "event": "withdrawn", "reason": "Jordan rejected the design"}])

    def task(self, task_id):
        return self.conn.execute("SELECT * FROM outcome_tasks WHERE task_id = ?", (task_id,)).fetchone()

    def test_every_source_is_read_and_labelled(self):
        self.build()
        stats = self.out.poll(link=False)
        self.assertEqual(stats["errors"], 0)
        labels = {r["task_id"]: (r["label"], r["label_source"], r["label_confidence"]) for r in self.conn.execute("SELECT * FROM outcome_tasks")}
        self.assertEqual(labels["t-landed"], ("delivered", "backlog", "high"))
        self.assertEqual(labels["t-term"], ("delivered", "terminal_outcome", "high"))
        self.assertEqual(labels["t-old"], ("delivered", "backlog", "high"))  # from the archive file
        self.assertEqual(labels["t-failed"], ("failed", "status", "medium"))
        self.assertEqual(labels["t-blocked"][0], "blocked")
        self.assertEqual(labels["t-wait"][0], "needs_decision")
        self.assertEqual(labels["t-live"], ("in_flight", "status", "low"))
        self.assertEqual(labels["t-queued"], ("in_flight", "backlog", "low"))
        landed = self.task("t-landed")
        self.assertEqual((landed["herdr_session"], landed["pane_id"], landed["worktree"], landed["mode"], landed["kind"]), ("demo", "wA1:p2", "/wt/landed", "local-only", "ship"))
        self.assertEqual(landed["started_at"], 1790000100.0)

    def test_events_include_status_landing_terminal_backlog_decisions_and_asks(self):
        self.build()
        self.out.poll(link=False)
        kinds = {r["kind"] for r in self.conn.execute("SELECT kind FROM outcome_events")}
        for kind in ("status:working", "status:done", "status:failed", "status:blocked", "status:needs-decision", "landing", "terminal:done", "backlog:done",
                     "captain_decision", "ask:opened", "ask:card_answered", "ask:withdrawn"):
            self.assertIn(kind, kinds)
        decisions = [r["text"] for r in self.conn.execute("SELECT text FROM outcome_events WHERE kind = 'captain_decision' ORDER BY text")]
        self.assertEqual(len(decisions), 2)
        self.assertTrue(any("land it" in d for d in decisions) and any("yes, do it" in d for d in decisions))
        ask = self.conn.execute("SELECT * FROM outcome_events WHERE kind = 'ask:withdrawn'").fetchone()
        self.assertEqual((ask["session_id"], ask["task_id"], ask["key"]), (synth.sid(40), "", "ask-1"))
        self.assertIn("rejected", ask["text"])

    def test_a_second_poll_changes_nothing_and_new_lines_are_added_once(self):
        self.build()
        self.out.poll(link=False)
        first = [tuple(r) for r in self.conn.execute("SELECT home, task_id, source, kind, at, key, text FROM outcome_events ORDER BY event_id")]
        self.out.poll(link=False)
        self.assertEqual([tuple(r) for r in self.conn.execute("SELECT home, task_id, source, kind, at, key, text FROM outcome_events ORDER BY event_id")], first)
        self.fm.append_status("t-live", "done [at=1790002000]: finished")
        self.out.poll(link=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events"), len(first) + 1)
        self.assertEqual(self.task("t-live")["label"], "worker_done")

    def test_a_poll_that_finds_nothing_changed_stores_nothing_and_a_change_is_picked_up(self):
        self.build()
        self.assertEqual(self.out.poll(link=False)["tasks"], 8)
        self.assertEqual(self.out.poll(link=False)["tasks"], 0)  # nothing changed: nothing re-stored, nothing re-linked
        self.fm.append_status("t-live", "blocked [at=1790002000]: stuck")
        self.assertEqual(self.out.poll(link=False)["tasks"], 8)
        self.assertEqual(self.task("t-live")["label"], "blocked")
        self.fm.drop("t-failed", "status")  # a file that goes away is a change too
        self.assertGreater(self.out.poll(link=False)["tasks"], 0)

    def test_reading_never_writes_into_a_firstmate_home(self):
        self.build()
        before = tree_fingerprint(self.fm.path)
        self.out.poll(link=False)
        self.out.poll(link=False)
        self.assertEqual(tree_fingerprint(self.fm.path), before)

    def test_a_task_that_is_torn_down_keeps_its_row_and_its_pane(self):
        self.build()
        self.out.poll(link=False)
        self.fm.drop("t-live", "status", "meta")
        self.fm.set_backlog([])
        self.out.poll(link=False)
        row = self.task("t-live")
        self.assertEqual((row["window"], row["worktree"], row["worker_label"]), ("demo:wA2:p3", "/wt/live", "wks-live"))
        self.assertEqual(row["label"], "in_flight")  # nothing newer said otherwise: the last word stands

    def test_tasks_axi_failing_falls_back_to_the_markdown_and_is_counted(self):
        self.fm.fail_list()
        self.fm.backlog_markdown("## In flight\n- [ ] md-1 - From the file (repo: conn) (kind: ship) (since 2026-12-02)\n\n## Done\n- [x] md-2 - Done one (repo: conn) (kind: ship) (done 2026-12-01)\n")
        stats = self.out.poll(link=False)
        self.assertEqual(self.task("md-1")["backlog_state"], "in_flight")
        self.assertEqual(self.task("md-2")["label"], "delivered")
        self.assertGreaterEqual(stats["errors"], 1)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'outcome_source_error' AND key LIKE '%:backlog_list'"), 1)

    def test_a_missing_home_or_script_is_skipped_quietly(self):
        out = outcomes.Outcomes(self.conn, config.Settings(firstmate_homes=[str(self.root / "no-such-home")]), self.home, clock=lambda: NOW)
        self.assertEqual(out.poll(link=False)["homes"], 0)
        bare = FmHome(self.root, "bare", with_script=False)
        out = outcomes.Outcomes(self.conn, settings_for(bare), self.home, clock=lambda: NOW)
        out.poll(link=False)
        self.assertGreaterEqual(self.one("SELECT COUNT(*) FROM counters WHERE name = 'outcome_source_error'"), 1)

    def test_a_status_line_is_masked_before_it_is_stored(self):
        self.fm.status("t-secret", "working [at=1790000100]: asked jordan.example@example.test about it\n")
        self.out.poll(link=False)
        self.assertNotIn("jordan.example", self.one("SELECT text FROM outcome_events WHERE task_id = 't-secret'"))
        self.assertNotIn("jordan.example", self.one("SELECT status_text FROM outcome_tasks WHERE task_id = 't-secret'"))
        self.assertIn("[masked:email]", self.one("SELECT text FROM outcome_events WHERE task_id = 't-secret'"))


class Linking(StoreCase):
    """A session is linked to a task by evidence in the store; a weak link states no outcome."""

    def setUp(self):
        super().setUp()
        self.fm = FmHome(self.root)
        self.fm.status("t-ship", "working [at=%d]: start\ndone [at=%d]: ready\n" % (T0 + 100, T0 + 900))
        self.fm.meta("t-ship", window="demo:wA1:p2", worker_label="wks-ship", worktree="/wt/ship", spawn_gen=f"s{int(T0 + 100)}.1.2", kind="ship")
        self.fm.set_backlog([{"id": "t-ship", "state": "done", "kind": "ship", "repo": "conn", "closed": "2026-09-14", "created": "2026-09-13"}])
        self.out = outcomes.Outcomes(self.conn, settings_for(self.fm), self.home, clock=lambda: T0 + 2000)

    def session(self, n, records):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), records)

    def link(self):
        self.out.poll(link=False)
        self.ing.scan()
        self.conn.execute("DELETE FROM meta WHERE key IN ('outcome_link_cursor', 'outcome_task_cursor')")
        return self.out.link_sessions(T0 + 2000)

    def links(self, n):
        return [dict(r) for r in self.conn.execute("SELECT * FROM session_outcomes WHERE session_id = ?", (synth.sid(n),))]

    def test_the_launch_brief_naming_the_status_file_is_a_strong_link(self):
        brief = f"FIRSTMATE_OP: v1 launch-brief: report status with echo >> '{self.fm.path}/state/t-ship.status'"
        self.session(1, [synth.c_owner(), synth.c_user(brief, T0 + 110, cwd="/elsewhere"), synth.c_say("on it", T0 + 120, cwd="/elsewhere")])
        self.link()
        (row,) = self.links(1)
        self.assertEqual((row["task_id"], row["link_basis"], row["link_confidence"], row["label"], row["confidence"], row["is_primary"]),
                         ("t-ship", "launch_brief", "high", "delivered", "high", 1))

    def test_appending_to_the_status_file_is_a_strong_link(self):
        command = f"echo \"working [at=1]: hi\" >> '{self.fm.path}/state/t-ship.status'"
        self.session(2, [synth.c_owner(), synth.c_user("do the thing", T0 + 110, cwd="/elsewhere"),
                         synth.c_tool("Bash", {"command": command}, T0 + 120, "call-a", cwd="/elsewhere"), synth.c_result("call-a", "", T0 + 121, cwd="/elsewhere")])
        self.link()
        (row,) = self.links(2)
        self.assertEqual((row["link_basis"], row["link_confidence"], row["label"]), ("status_append", "high", "delivered"))

    def test_reading_the_status_file_is_not_appending_to_it(self):
        self.session(3, [synth.c_owner(), synth.c_user("look", T0 + 110, cwd="/elsewhere"),
                         synth.c_tool("Bash", {"command": f"cat {self.fm.path}/state/t-ship.status"}, T0 + 120, "call-b", cwd="/elsewhere"), synth.c_result("call-b", "x", T0 + 121, cwd="/elsewhere")])
        self.link()
        self.assertEqual(self.links(3), [])

    def test_the_pane_bound_to_the_session_while_the_task_ran_is_a_strong_link(self):
        self.session(4, [synth.c_owner(), synth.c_user("hello", T0 + 150, cwd="/elsewhere"), synth.c_say("hi", T0 + 160, cwd="/elsewhere")])
        self.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from, valid_to) VALUES ('demo', '1', 'wA1:p2', ?, 'claude', 'pid_record', ?, ?)",
                          (synth.sid(4), T0 + 140, T0 + 800))
        self.link()
        (row,) = self.links(4)
        self.assertEqual((row["link_basis"], row["link_confidence"], row["label"]), ("pane_binding", "high", "delivered"))

    def test_the_same_pane_bound_long_after_the_task_ended_is_not_a_link(self):
        self.session(5, [synth.c_owner(), synth.c_user("hello", T0 + 900000, cwd="/elsewhere"), synth.c_say("hi", T0 + 900100, cwd="/elsewhere")])
        self.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from, valid_to) VALUES ('demo', '1', 'wA1:p2', ?, 'claude', 'pid_record', ?, ?)",
                          (synth.sid(5), T0 + 900000, T0 + 901000))
        self.link()
        self.assertEqual(self.links(5), [])

    def test_a_codex_session_file_names_the_session_directly(self):
        (self.fm.path / "state" / "t-ship.codex-session").write_text(synth.sid(12) + "\n")
        self.session(12, [synth.c_owner(), synth.c_user("hello", T0 + 150, cwd="/elsewhere"), synth.c_say("hi", T0 + 160, cwd="/elsewhere")])
        self.link()
        (row,) = self.links(12)
        self.assertEqual((row["task_id"], row["link_basis"], row["link_confidence"], row["label"]), ("t-ship", "codex_session", "high", "delivered"))

    def test_a_folder_alone_is_a_weak_link_and_states_no_outcome(self):
        self.session(6, [synth.c_owner(), synth.c_user("hello", T0 + 150, cwd="/wt/ship"), synth.c_say("hi", T0 + 160, cwd="/wt/ship")])
        self.link()
        (row,) = self.links(6)
        self.assertEqual((row["link_basis"], row["link_confidence"], row["label"], row["candidate_label"], row["confidence"]), ("worktree_cwd", "low", "unknown", "delivered", "low"))

    def test_a_folder_and_a_title_together_are_medium_and_state_the_outcome(self):
        self.session(7, [synth.c_owner(), {"type": "custom-title", "customTitle": "wks-ship", "sessionId": "x"}, synth.c_user("hello", T0 + 150, cwd="/wt/ship"),
                         synth.c_say("hi", T0 + 160, cwd="/wt/ship")])
        self.link()
        (row,) = self.links(7)
        self.assertEqual((row["link_confidence"], row["label"], row["confidence"]), ("medium", "delivered", "medium"))
        self.assertEqual(set(row["link_basis"].split(",")), {"worktree_cwd", "title_label"})

    def test_two_tasks_claiming_a_session_on_strong_evidence_state_nothing(self):
        self.fm.status("t-other", "working [at=%d]: x\ndone [at=%d]: y\n" % (T0 + 100, T0 + 900))
        self.fm.set_backlog([{"id": "t-ship", "state": "done", "kind": "ship", "closed": "2026-09-14"}, {"id": "t-other", "state": "done", "kind": "ship", "closed": "2026-09-14"}])
        brief = f"brief: >> '{self.fm.path}/state/t-ship.status' and >> '{self.fm.path}/state/t-other.status'"
        self.session(8, [synth.c_owner(), synth.c_user(brief, T0 + 110, cwd="/elsewhere"), synth.c_say("ok", T0 + 120, cwd="/elsewhere")])
        self.link()
        rows = self.links(8)
        self.assertEqual(len(rows), 2)
        self.assertTrue(all(r["rival"] == 1 and r["link_confidence"] == "low" and r["label"] == "unknown" for r in rows))

    def test_a_session_that_names_no_task_has_no_row(self):
        self.session(9, [synth.c_owner(), synth.c_user("just a chat", T0 + 150, cwd="/nowhere"), synth.c_say("ok", T0 + 160, cwd="/nowhere")])
        self.link()
        self.assertEqual(self.links(9), [])

    def test_the_link_survives_the_tasks_records_being_torn_down(self):
        self.out.poll(link=False)
        self.fm.drop("t-ship", "status", "meta")
        self.fm.set_backlog([])
        self.session(10, [synth.c_owner(), synth.c_user("hello", T0 + 150, cwd="/elsewhere"), synth.c_say("hi", T0 + 160, cwd="/elsewhere")])
        self.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from, valid_to) VALUES ('demo', '1', 'wA1:p2', ?, 'claude', 'pid_record', ?, ?)",
                          (synth.sid(10), T0 + 140, T0 + 800))
        self.out.poll(link=False)
        self.ing.scan()
        self.conn.execute("DELETE FROM meta WHERE key IN ('outcome_link_cursor', 'outcome_task_cursor')")
        self.out.link_sessions(T0 + 2000)
        (row,) = self.links(10)
        self.assertEqual((row["task_id"], row["link_basis"]), ("t-ship", "pane_binding"))

    def test_a_chunk_limit_spreads_the_first_run_over_polls(self):
        for n in range(20, 26):
            brief = f"brief >> '{self.fm.path}/state/t-ship.status'"
            self.session(n, [synth.c_owner(), synth.c_user(brief, T0 + 110 + n, cwd="/elsewhere"), synth.c_say("ok", T0 + 120 + n, cwd="/elsewhere")])
        self.out.poll(link=False)
        self.ing.scan()
        self.assertEqual(self.out.link_sessions(T0 + 2000, limit=2), 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM session_outcomes"), 2)
        for _ in range(4):
            self.out.link_sessions(T0 + 2000, limit=2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM session_outcomes"), 6)

    def test_forget_removes_a_sessions_links_and_events(self):
        self.fm.ask("ask-2", synth.sid(30), [{"at": "2026-12-01T08:10:00Z", "event": "withdrawn", "reason": "no"}])
        brief = f"brief >> '{self.fm.path}/state/t-ship.status'"
        self.session(30, [synth.c_owner(), synth.c_user(brief, T0 + 110, cwd="/elsewhere"), synth.c_say("ok", T0 + 120, cwd="/elsewhere")])
        self.link()
        self.assertEqual(len(self.links(30)), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 1)
        forget.forget(self.conn, synth.sid(30), vacuum=False)
        self.assertEqual(self.links(30), [])
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_tasks WHERE task_id = 't-ship'"), 1)  # a task is not a session's text

    def test_a_poll_after_forget_does_not_bring_the_forgotten_sessions_events_back(self):
        """The ask record is still in the Firstmate home (read only, never touched): the next poll that stores anything re-read it and restored the event while the
        session's forget marker still existed."""
        self.fm.ask("ask-2", synth.sid(30), [{"at": "2026-12-01T08:10:00Z", "event": "withdrawn", "reason": "no"}])
        self.fm.ask("ask-3", synth.sid(31), [{"at": "2026-12-01T08:11:00Z", "event": "withdrawn", "reason": "later"}])
        self.out.poll(link=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 1)
        forget.forget(self.conn, synth.sid(30), vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 0)
        self.fm.append_status("t-ship", "working [at=%d]: an unrelated change" % (T0 + 950))   # something that makes the poll store again
        self.assertGreater(self.out.poll(link=False)["tasks"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM forgotten WHERE session_id = ?", synth.sid(30)), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(31)), 1)   # another session's event is stored as before
        self.out.poll(link=False)
        self.out.readers.clear()   # a fresh process reads every record again
        self.out.poll(link=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events WHERE session_id = ?", synth.sid(30)), 0)


class Refreshing(StoreCase):
    """A session's row follows its task's label as the task moves on (review M2). No cursor is reset: this is the path the daemon takes."""

    def setUp(self):
        super().setUp()
        self.fm = FmHome(self.root)
        self.clock = [T0 + 2000]
        self.fm.status("t-ship", "working [at=%d]: start\ndone [at=%d]: ready\n" % (T0 + 100, T0 + 900))
        self.fm.meta("t-ship", window="demo:wA1:p2", worker_label="wks-ship", worktree="/wt/ship", spawn_gen=f"s{int(T0 + 100)}.1.2", kind="ship")
        self.fm.set_backlog([{"id": "t-ship", "state": "in_flight", "kind": "ship", "repo": "conn", "created": "2026-09-13"}])
        self.out = outcomes.Outcomes(self.conn, settings_for(self.fm), self.home, clock=lambda: self.clock[0])
        command = f"echo \"done [at=1]: ready\" >> '{self.fm.path}/state/t-ship.status'"
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), [synth.c_owner(), synth.c_user("go", T0 + 110, cwd="/elsewhere"),
                                                                       synth.c_tool("Bash", {"command": command}, T0 + 120, "call-a", cwd="/elsewhere"),
                                                                       synth.c_result("call-a", "", T0 + 121, cwd="/elsewhere")])
        self.ing.scan()

    def view(self):
        return tuple(self.conn.execute("SELECT label, confidence FROM v1_session_outcomes WHERE session_id = ?", (synth.sid(1),)).fetchone())

    def land(self):
        self.fm.set_backlog([{"id": "t-ship", "state": "done", "kind": "ship", "repo": "conn", "closed": "2026-09-14", "created": "2026-09-13"}])
        self.fm.backlog_markdown("## Done\n- [x] t-ship - x (closed 2026-09-14)\n")
        self.fm.drop("t-ship", "meta")
        self.clock[0] = T0 + 5000

    def test_a_ship_that_lands_after_its_workers_last_write_is_relabelled(self):
        self.out.poll()
        self.assertEqual(self.view(), ("worker_done", "medium"))
        self.land()
        for _ in range(3):
            self.out.poll()
        self.assertEqual(self.conn.execute("SELECT label FROM outcome_tasks WHERE task_id = 't-ship'").fetchone()[0], "delivered")
        self.assertEqual(self.view(), ("delivered", "high"))

    def test_a_row_that_went_stale_before_this_code_ran_is_repaired_on_the_first_poll(self):
        self.out.poll()
        self.conn.execute("UPDATE session_outcomes SET label = 'in_flight', candidate_label = 'in_flight', confidence = 'low'")  # what the old code left: the task moved on, the row did not
        self.assertEqual(self.view(), ("in_flight", "low"))
        fresh = outcomes.Outcomes(self.conn, settings_for(self.fm), self.home, clock=lambda: self.clock[0])  # the daemon starts again
        stats = fresh.poll()
        self.assertEqual(stats["relinked"], 1)
        self.assertEqual(self.view(), ("worker_done", "medium"))

    def test_a_poll_that_changed_nothing_relinks_nothing_after_the_first(self):
        first = self.out.poll()
        second = self.out.poll()
        self.assertIn("relinked", first)
        self.assertNotIn("relinked", second)

    def test_a_task_that_goes_from_stated_to_closed_is_relabelled_to_unknown_for_its_session(self):
        self.out.poll()
        self.fm.status("t-ship", "working [at=%d]: start\nblocked [at=%d]: stuck\n" % (T0 + 100, T0 + 900))
        self.fm.set_backlog([{"id": "t-ship", "state": "done", "kind": "ship", "repo": "conn", "closed": "2026-09-14", "created": "2026-09-13", "body": "Superseded 2026-09-14"}])
        self.fm.backlog_markdown("## Done\n- [x] t-ship - x (closed 2026-09-14)\n")
        self.clock[0] = T0 + 5000
        for _ in range(2):
            self.out.poll()
        row = self.conn.execute("SELECT label, candidate_label FROM session_outcomes WHERE session_id = ?", (synth.sid(1),)).fetchone()
        self.assertEqual(tuple(row), ("unknown", "closed"))


class EventKeys(StoreCase):
    """The key of a stored event does not move when the masking rules do (review N2)."""

    def setUp(self):
        super().setUp()
        self.fm = FmHome(self.root)
        self.fm.status("t-a", "working [at=1790000100]: reading the brief\ndone [at=1790000900]: ready\n")
        self.out = outcomes.Outcomes(self.conn, settings_for(self.fm), self.home, clock=lambda: NOW)

    def count(self):
        return self.one("SELECT COUNT(*) FROM outcome_events WHERE kind LIKE 'status:%'")

    def test_a_change_to_the_masking_does_not_make_the_stored_lines_new_events(self):
        self.out.poll(link=False)
        self.assertEqual(self.count(), 2)
        original = outcomes.safe
        outcomes.safe = lambda text, cap=outcomes.EVENT_TEXT_CAP: original(text, cap) + " [masked:secret]"   # a later masker changes the text it stores
        self.addCleanup(lambda: setattr(outcomes, "safe", original))
        self.fm.status("t-a", "working [at=1790000100]: reading the brief\ndone [at=1790000900]: ready\nworking [at=1790001000]: one more\n")
        self.out.poll(link=False)
        self.assertEqual(self.count(), 3)  # only the new line

    def test_a_row_written_with_the_old_key_is_not_written_again(self):
        self.out.poll(link=False)
        import hashlib
        for row in self.conn.execute("SELECT event_id, source, kind, at, key, text FROM outcome_events").fetchall():
            old = hashlib.sha1(f"{row['source']}|{row['kind']}|{row['at']}|{row['key']}|{row['text']}".encode()).hexdigest()[:16]
            self.conn.execute("UPDATE outcome_events SET ekey = ? WHERE event_id = ?", (old, row["event_id"]))
        before = self.one("SELECT COUNT(*) FROM outcome_events")
        self.fm.status("t-a", "working [at=1790000100]: reading the brief\ndone [at=1790000900]: ready\nworking [at=1790001000]: one more\n")
        self.out.poll(link=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM outcome_events"), before + 1)

    def test_the_codex_session_lookup_has_an_index(self):
        self.assertGreaterEqual(schema.additive_level(self.conn), 6)
        plan = " ".join(str(r[3]) for r in self.conn.execute("EXPLAIN QUERY PLAN SELECT home, task_id FROM outcome_events WHERE kind = 'codex_session' AND key = ?", ("x",)))
        self.assertIn("outcome_events_kind_key", plan)


class Contract(StoreCase):
    def test_the_new_views_are_there_and_the_store_stays_at_version_one(self):
        self.assertEqual(schema.version_of(self.conn), 1)
        self.assertGreaterEqual(schema.additive_level(self.conn), 1)
        for view in ("v1_task_outcomes", "v1_session_outcomes", "v1_outcome_events"):
            self.conn.execute(f"SELECT * FROM {view} LIMIT 1")

    def test_an_older_store_gets_the_outcome_tables_when_it_is_opened_and_keeps_its_rows(self):
        self.conn.execute("INSERT INTO sessions(session_id, harness, created_at, updated_at) VALUES ('keep-me', 'claude', 1, 1)")
        for view in ("v1_task_outcomes", "v1_session_outcomes", "v1_outcome_events"):
            self.conn.execute(f"DROP VIEW {view}")
        for table in ("outcome_tasks", "outcome_events", "session_outcomes"):
            self.conn.execute(f"DROP TABLE {table}")
        self.conn.execute("DELETE FROM meta WHERE key LIKE 'additive_%'")
        self.conn.close()
        conn = db.connect(config.paths(self.root).db)
        self.addCleanup(conn.close)
        self.assertGreaterEqual(schema.additive_level(conn), 1)
        conn.execute("SELECT * FROM outcome_tasks LIMIT 1")
        self.assertEqual(conn.execute("SELECT session_id FROM sessions").fetchone()[0], "keep-me")


class InTheDaemon(StoreCase):
    def test_a_tick_polls_the_homes_and_a_failing_source_never_stops_it(self):
        fm = FmHome(self.root)
        fm.status("d-1", "working [at=1790000100]: go\n")
        settings = settings_for(fm, outcome_poll_seconds=0.0)
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), settings, self.home, subscribe=False, clock=lambda: T0 + 1000)
        self.addCleanup(d.conn.close)
        stats = d.tick()
        self.assertEqual(stats["outcomes"]["tasks"], 1)
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM outcome_tasks").fetchone()[0], 1)

        def boom(*_):
            raise RuntimeError("the source broke")
        d.outcomes.poll = boom
        stats = d.tick()
        self.assertEqual(stats["outcomes"], {"error": "RuntimeError"})
        self.assertEqual(d.conn.execute("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'outcomes:RuntimeError'").fetchone()[0], 1)
        self.assertFalse(d.conn.in_transaction)
        self.assertEqual(d.tick()["outcomes"], {"error": "RuntimeError"})  # and again: the loop is still alive


if __name__ == "__main__":
    unittest.main()
