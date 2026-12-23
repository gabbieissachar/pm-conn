  // ---------------------------------------------------------------- @-mentions of registered sessions (mention.js, DESIGN.md 2026-11-17)
  // build_prototype.fill_template pastes this file into the reader page's script. The message box offers the sessions registered with
  // `fm-session register` (the names `fm-session list` shows) when the caret is in an @word, and a pick puts @name into the message as
  // plain text. This file is the rules only (what counts as an @word, which names match and in what order, what a key does, what the
  // list says when it has nothing to show); the page draws the list and the server (api.js, registered-sessions) supplies the names.
  // No page needed: mention.test.js runs it in a bare sandbox.
  const readerMention = (() => {
    // fm-session names are letters, digits, dot, dash and underscore, starting with a letter or digit, at most 64 long (fm_session_name_valid).
    const NAME_CHAR = /[A-Za-z0-9._-]/;
    const MAX_NAME = 64;
    // What may stand just before the @: a space, a line break or an opening bracket or quote, so an address (a@b.example) and a command
    // (git@host:path) never open the list.
    const BEFORE_AT = /[\s(\[{"']/;
    // The list is for a person to choose from, and a few hundred names is already a wall; the server sends far fewer.
    const MAX_ROWS = 200;

    // The @word the caret is in or just after, as { start, end, query, word }: start is the @'s place, end the caret, query the letters
    // between them, word all the letters of the name (the ones after the caret too, so a caret that moves inside a word still has the same word).
    // null when the caret is not in one.
    function find(text, caret) {
      const s = String(text == null ? "" : text);
      const end = Math.max(0, Math.min(Number.isInteger(caret) ? caret : s.length, s.length));
      let i = end;
      while (i > 0 && NAME_CHAR.test(s[i - 1])) i -= 1;
      if (i === 0 || s[i - 1] !== "@") return null;
      const start = i - 1;
      if (end - i > MAX_NAME) return null;
      if (start > 0 && !BEFORE_AT.test(s[start - 1])) return null;
      let j = end;
      while (j < s.length && NAME_CHAR.test(s[j])) j += 1;
      return { start, end, query: s.slice(i, end), word: s.slice(i, j) };
    }

    // The place of q inside a name where it starts a word (the start, or after a dash, dot or underscore), or -1.
    function wordStart(low, q) {
      for (let i = low.indexOf(q); i >= 0; i = low.indexOf(q, i + 1)) if (i === 0 || "-._".includes(low[i - 1])) return i;
      return -1;
    }

    // The sessions that match what was typed, best first. Case does not matter. An exact name, then names that start with it, then names
    // with a word that starts with it (res finds co-op-research), then names that contain it; inside one kind, live sessions first,
    // then by name. Nothing typed yet lists every session the same way. Each row is { name, harness, live, pending, from, to }, the
    // matched stretch of the name (from, to), for the page to mark.
    function rank(sessions, query) {
      const q = String(query == null ? "" : query).toLowerCase();
      const found = [];
      for (const s of Array.isArray(sessions) ? sessions : []) {
        if (!s || typeof s.name !== "string" || !s.name) continue;
        const low = s.name.toLowerCase();
        let tier = 0, from = 0;
        if (q) {
          if (low === q) tier = 0;
          else if (low.startsWith(q)) tier = 1;
          else if ((from = wordStart(low, q)) >= 0) tier = 2;
          else if ((from = low.indexOf(q)) >= 0) tier = 3;
          else continue;
        }
        found.push({ name: s.name, harness: typeof s.harness === "string" ? s.harness : "", live: s.live === true, pending: Number(s.pending) > 0 ? Number(s.pending) : 0, from, to: from + q.length, tier, low });
      }
      found.sort((a, b) => a.tier - b.tier || Number(b.live) - Number(a.live) || (a.low < b.low ? -1 : a.low > b.low ? 1 : 0));
      return found.slice(0, MAX_ROWS).map(({ tier, low, ...row }) => row);
    }

    // What the box holds after a pick: the @word (token, from find) replaced by @name and a space, unless a space or line break already
    // follows. Text after the caret stays. { text, caret, inserted }: inserted is what replaces the @word.
    function insert(text, token, name) {
      const s = String(text == null ? "" : text);
      const after = s.slice(token.end);
      const inserted = "@" + name + (after.length && /^\s/.test(after) ? "" : " ");
      return { text: s.slice(0, token.start) + inserted + after, caret: token.start + inserted.length, inserted };
    }

    // What a key does while the list is open: "next", "prev", "pick", "close", or null (the box keeps the key: it sends, adds to the
    // batch, moves the caret). view is { open, rows }. A list with no row to choose only answers Escape, so Enter still sends a message
    // whose @word matched nothing. Shift, Cmd and Ctrl with Enter keep their own meaning in the box (a new line, add to the batch), and
    // IME composition is never touched (also Safari's key 229). Ctrl+N and Ctrl+P go down and up, as in a Mac text field's lists.
    function keyAction(view, e) {
      // keyCode 229 is how Safari reports the key that ends an input method's composition (isComposing is already false then).
      if (!view || !view.open || !e || e.isComposing || e.keyCode === 229 || e.altKey) return null;
      const bare = !e.shiftKey && !e.ctrlKey && !e.metaKey;
      if (e.key === "Escape") return bare ? "close" : null;
      if (!view.rows) return null;
      if (e.key === "ArrowDown" && bare) return "next";
      if (e.key === "ArrowUp" && bare) return "prev";
      if ((e.key === "Enter" || e.key === "Tab") && bare) return "pick";
      if (e.ctrlKey && !e.metaKey && !e.shiftKey && (e.key === "n" || e.key === "p")) return e.key === "n" ? "next" : "prev";
      return null;
    }

    // The highlighted row after a move, going round at the ends.
    function move(index, count, action) {
      if (!count) return -1;
      if (action === "next") return (index + 1) % count;
      if (action === "prev") return (index - 1 + count) % count;
      return Math.max(0, Math.min(index, count - 1));
    }

    // What the list says when it has no row. state is { loading, slow, reading, available, reason, total, query }: loading while the names come (slow when
    // the server is still waiting for fm-session to list them), available false (with the server's reason) when the registry could not be read, total
    // the number of registered sessions, reading when the server is reading newer names behind the list the page has.
    function emptyText(state) {
      if (state.loading) return state.slow ? "Still reading the registered sessions, fm-session is slow right now…" : "Loading registered sessions…";
      if (state.available === false) return state.reason || "The registered sessions could not be read.";
      const more = state.reading ? " Looking for newer ones…" : "";
      if (!state.total) return "No session is registered. A session registers with fm-session register." + more;
      return `No registered session matches @${state.query}.` + more;
    }

    // What a screen reader says for a row.
    const describe = row => `${row.name}, ${row.harness || "session"}, ${row.live ? "live" : "not live"}`;

    return { find, rank, insert, keyAction, move, emptyText, describe, MAX_NAME, MAX_ROWS };
  })();
