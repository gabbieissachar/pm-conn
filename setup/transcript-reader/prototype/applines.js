  // ---------------------------------------------------------------- the app's own lines on a turn (applines.js)
  // build_prototype.fill_template pastes this file into the reader page's script, after steps.js. A Craft Anything build runs Claude Code, and the
  // app writes its own stage and check lines beside it (build_activity.log: Getting the builder ready, Checking its work, Ready, a question it waits
  // on, an address to try it at). craft_anything.py puts each on the turn it happened in as `app`, a list of { at, k, t }. Plain functions over
  // that list, with no DOM, no network and no model, so a vm sandbox can run them (applines.test.js); the page draws what they answer.
  const appLines = (() => {
    // What each kind of line is marked with, and what a person should look at: a failed check, an error and a question for you stand out.
    const MARK = { stage: "·", note: "·", check: "✓", fail: "✗", ask: "?", preview: "↗", error: "!" };
    const WORDS = { stage: "Stage", note: "Note", check: "Check", fail: "Check failed", ask: "Waiting for you", preview: "Address to try it at", error: "Error" };
    const ATTENTION = { fail: "bad", error: "bad", ask: "ask" };
    const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
    const lines = ex => ex && Array.isArray(ex.app) ? ex.app.filter(line => line && typeof line.t === "string" && line.t && Number.isFinite(line.at)) : [];
    // The row a turn shows before it is opened: how many lines, the newest one, and whether any needs a look ("bad" for a failed check or an
    // error, "ask" for a question the app waits on, "" for none; a failure wins). The lines are what the app said, not what is true now: a failure
    // a later check followed still counts.
    function summary(ex) {
      const all = lines(ex);
      const latest = all.length ? all[all.length - 1] : null;
      const kinds = new Set(all.map(line => line.k));
      const attention = ["fail", "error"].some(k => kinds.has(k)) ? "bad" : kinds.has("ask") ? "ask" : "";
      return { total: all.length, latest, attention, text: all.length ? `${plural(all.length, "line")} from the app · ${latest.t}` : "" };
    }
    // The rows of the opened list, oldest first: { at, k, mark, words, t, attention }. A line the page does not know the kind of is a note.
    function rows(ex) {
      return lines(ex).map(line => {
        const k = MARK[line.k] ? line.k : "note";
        return { at: line.at, k, mark: MARK[k], words: WORDS[k], t: line.t, attention: ATTENTION[k] || "" };
      });
    }
    return { summary, rows, lines, MARK, WORDS };
  })();
