  // ---------------------------------------------------------------- the turns the page draws (turnwindow.js, the reader page's lite mode only)
  // build_prototype.fill_template pastes this file into the reader page's script. Pure functions and one small store, so turnwindow.test.js runs them without a page.
  // A phone ends a page that draws a long conversation whole (the biggest of the owner's has 2,120 turns, 82,000 elements, 520 to 880 MB on a Mac's WebKit, which is
  // more than the phone allows a page). With a number set the page draws the newest that many turns, a row above them for the rest ("Show earlier turns"), and when
  // something takes the reader to a turn far back (a message link, a pin, a search match, the previous message of yours) it draws a window of that many turns around that
  // turn instead, with a row below it ("Show later turns", "Go to the latest turn"). The turns keep their own numbers (the ids `ex-<n>` and every key the page holds), so
  // nothing else in the page changes: the turns outside the window are not in the page.
  const turnWindow = (() => {
    const MAX = 5000;
    // The number of newest turns to draw: the address's ?turns=<n> when it is a whole number (0 draws all of them), else the number the server wrote into the page's
    // reader-turns tag for a phone, else 0 (all, as the laptop's page always did).
    const limit = (tag, search) => {
      const asked = /^\?(?:.*&)?turns=(\d{1,5})(?:&|$)/.exec(search || "");
      const value = asked ? asked[1] : tag;
      const n = /^\d{1,5}$/.test(String(value == null ? "" : value)) ? Number(value) : 0;
      return Math.min(n, MAX);
    };
    // The store for one page. A conversation's window is attached (it ends at the newest turn: `shown` of the newest are drawn) or detached (`from` and `to` are its turns).
    //  - Attached starts at `count` turns and grows only when the reader asks (more) or a turn is drawn for them (reveal), up to `most` turns; past that a turn far back gets a detached window.
    //  - A conversation that has grown since it was drawn keeps drawing its newest `shown` turns, so a turn that arrives pushes the oldest drawn one off the top; once the
    //    reader has asked for more it keeps its first turn instead and grows with the conversation, so what they scrolled up to does not move.
    //  - Detached keeps its turns whatever arrives, until the reader asks for later ones (later), goes to the latest turn (latest), or reaches the end by asking.
    const create = (count, step = count, most = count * 4) => {
      const held = new Map();  // conversation id -> { shown, length, from, to }; from is null while attached
      const entry = (sid, length) => {
        let w = held.get(sid);
        if (!w) { w = { shown: count, length, from: null, to: null }; held.set(sid, w); }
        else if (length !== w.length) { if (w.from === null && w.shown > count) w.shown += Math.max(0, length - w.length); w.length = length; }
        return w;
      };
      // A detached window that reaches the end is attached again.
      const settle = (w, length) => { if (w.from !== null && w.to >= length) { w.shown = length - w.from; w.from = w.to = null; } };
      const fits = (length) => count > 0 && length > count;
      return {
        active: count > 0,
        count,
        // The turns to draw, [from, to), for a conversation of `length` turns.
        range(sid, length) {
          if (!fits(length)) return { from: 0, to: length };
          const w = entry(sid, length);
          if (w.from === null) return { from: Math.max(0, length - w.shown), to: length };
          const from = Math.min(w.from, length);
          return { from, to: Math.min(Math.max(w.to, from), length) };
        },
        // The reader asked for the next `step` earlier turns.
        more(sid, length) {
          if (!fits(length)) return;
          const w = entry(sid, length);
          if (w.from === null) w.shown = Math.min(length, w.shown + step);
          else w.from = Math.max(0, w.from - step);
        },
        // The reader asked for the next `step` later turns (a detached window only).
        later(sid, length) {
          if (!fits(length)) return;
          const w = entry(sid, length);
          if (w.from === null) return;
          w.to = Math.min(length, w.to + step);
          settle(w, length);
        },
        // Back to the newest turns, as the page opens a conversation: true when that moved a detached window.
        latest(sid, length) {
          if (!fits(length)) return false;
          const w = entry(sid, length);
          if (w.from === null) return false;
          w.shown = count; w.from = w.to = null;
          return true;
        },
        // Draw turn `index` (and `around` before it): true when that moved the window, so the page must draw again.
        reveal(sid, length, index, around = 8) {
          if (!fits(length) || !Number.isInteger(index) || index < 0 || index >= length) return false;
          const w = entry(sid, length);
          const first = Math.max(0, index - around);
          if (w.from === null) {
            if (index >= length - w.shown) return false;  // already drawn
            if (length - first <= most) { w.shown = length - first; return true; }
            w.from = first; w.to = Math.min(length, first + count);  // too far back to draw down to the newest turn: a window around it
            settle(w, length);
            return true;
          }
          if (index >= w.from && index < w.to) return false;
          if (index < w.from) { w.from = first; w.to = Math.min(w.to, first + most); }
          else { w.from = first; w.to = Math.min(length, first + count); }
          settle(w, length);
          return true;
        },
      };
    };
    return { limit, create, MAX };
  })();
