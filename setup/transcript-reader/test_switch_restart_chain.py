"""A session copied to another account and restarted fresh (switch-restart's way when the old account cannot answer) reads in the reader as one
conversation: the old session with its two copies joined, then the new session that began after /clear from the handoff document, each once.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_switch_restart_chain.py
The logs are invented and sit in scratch folders standing in for the home folder (HOME is pointed at one); nothing under the real ~/.claude* is read,
and Herdr is faked by the pane history. The chain code under test is the real one, as test_handoff_chain.py uses it: this adds the switch to its case.
It tests the reader's side only (no reader code changed with it): the logs are built by hand in the shape the chain leaves on disk, which
setup/herdr/test-switch-restart-cli.py asserts against a fake Herdr (the old copy kept as it was, the target holding the longer copy with the handoff):
  - the old session ran under account A; an account switch copied its log, same id and project folder, into account B;
  - the old pane wrote one more turn under A after the copy (the two copies went apart);
  - under B the session answered the /handoff request and wrote the handoff file;
  - after /clear a new session began under B and was told to read the file.
"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reader import builder  # noqa: E402
import test_handoff_chain as chain_tests  # noqa: E402  (the module, not the class: unittest would run the class's tests again here)
from test_handoff_chain import BODY, HANDOFF, PANE, opening  # noqa: E402
from test_reader import T0, iso, prompt, reply, tool_use  # noqa: E402

RESUME = f'Read {HANDOFF} and continue. First start every entry under "## Restart list" again.'
SHARED_TEXT = ("let us plan module 4", "second question")
AFTER_COPY = "a question typed in the old pane after the copy was made"
REQUEST = "/handoff to restart this session with cleaner context"


class SwitchRestartChainTest(unittest.TestCase):
    setUp = chain_tests.HandoffChainTest.setUp
    put = chain_tests.HandoffChainTest.put
    chain = chain_tests.HandoffChainTest.chain

    def shared(self):
        return [prompt(SHARED_TEXT[0], iso(T0)), reply("here is the plan", T0 + 100), prompt(SHARED_TEXT[1], iso(T0 + 150)), reply("second answer", T0 + 200)]

    def after_the_switch(self):
        """The old session's two copies, the new session, and the paths of each."""
        shared = self.shared()
        copy_a = self.put(".claude-acct-a", "old", shared + [prompt(AFTER_COPY, iso(T0 + 250)), reply("an answer the old pane wrote", T0 + 260)])
        copy_b = self.put(
            ".claude-acct-b", "old",
            shared + [prompt(REQUEST, iso(T0 + 300)), tool_use("Write", {"file_path": HANDOFF, "content": BODY}, T0 + 310),
                      reply(f"The handoff is saved.\n\nHANDOFF_DOC: {HANDOFF}", T0 + 330)],
            fresh=False,
        )
        self.old_end = T0 + 330
        self.start = self.old_end + 90  # /clear and the resume message come a moment after the handoff
        new = self.put(".claude-acct-b", "new", opening(RESUME, self.start) + [prompt("a later question", iso(self.start + 900)), reply("a later answer", self.start + 905)], fresh=False)
        return copy_a, copy_b, new

    def drawn(self, name):
        """The inputs the page draws for a session, in order, and the dividers' words."""
        log = builder.parsed_log(builder.find_session_file(name), None)
        return [exchange["label"] if exchange["source"] == "session" else exchange["input"] for exchange in log["exchanges"]]

    def test_the_reader_chains_the_old_session_and_the_new_one_once_each(self):
        copy_a, copy_b, new = self.after_the_switch()
        self.assertEqual(self.chain(new), ["old", "new"])
        self.assertEqual(self.chain(copy_a), ["old", "new"], "read from the old account's copy it is the same conversation")
        self.assertEqual(self.chain(copy_b), ["old", "new"])
        self.assertEqual(self.chain(new).count("old"), 1)
        self.assertEqual(self.chain(new).count("new"), 1)

    def test_the_old_session_shows_the_turns_of_both_copies_once_each_with_a_divider_between(self):
        copy_a, copy_b, _new = self.after_the_switch()
        self.assertEqual(builder.find_session_file("old"), copy_b, "the copy written last is the one the page, the server and the store read")
        inputs = self.drawn("old")
        for text in (*SHARED_TEXT, AFTER_COPY, REQUEST):
            self.assertEqual(sum(text in item for item in inputs), 1, f"{text!r} is drawn once")
        self.assertTrue(any("Continued under" in item for item in inputs), "a divider names the account the other copy's turns were written under")
        self.assertLess(next(n for n, item in enumerate(inputs) if SHARED_TEXT[1] in item), next(n for n, item in enumerate(inputs) if "Continued under" in item), "the shared turns come first")

    def test_the_new_session_is_one_conversation_with_the_old_one_whichever_copy_is_asked_for(self):
        _copy_a, _copy_b, new = self.after_the_switch()
        chain = self.chain(new)
        self.assertEqual(chain, ["old", "new"])
        self.assertEqual(len(set(chain)), len(chain), "no session is listed twice")

    def test_a_session_that_was_switched_but_not_restarted_is_the_old_session_alone(self):
        shared = self.shared()
        self.put(".claude-acct-a", "old", shared + [prompt(AFTER_COPY, iso(T0 + 250)), reply("an answer the old pane wrote", T0 + 260)])
        copy_b = self.put(".claude-acct-b", "old", shared + [prompt("goes on under the new account", iso(T0 + 300)), reply("answer", T0 + 310)], fresh=False)
        self.assertEqual(self.chain(copy_b, history={"old": PANE}), ["old"])


if __name__ == "__main__":
    unittest.main()
