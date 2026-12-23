  // ---------------------------------------------------------------- keys a reply names, linked to the reply that asked them (keyrefs.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script, after sessionrefs.js. Pure functions, so keyrefs.test.js runs them without a page.
  // What it is for: a reminder of a call that is still open links each key to the reply that asked it.
  // The build (build_prototype.link_key_mentions) gives a reply that names a key an earlier reply asked as a keyed card `key_links`: { "E1": <turn id of the reply that
  // asked it> }, the most recent such reply before this one. The page makes each word of the reply's prose that is one of those keys a link to that reply: `E1`, `E1=a`,
  // `E1-E3` (the key at each end), `E1, E2`. A key that is not in the map, a word that only looks like one (H2O, A4 in "A4 paper" when nothing asked A4), a code span and a
  // code block stay text: no link that goes nowhere.
  //   scan(text, links)   the keys in prose that have a link: [{ start, end, key, message }]
  const keyRefs = (() => {
    const KEY = /[A-Z][0-9]{1,2}(?![A-Za-z0-9_])/g;
    const WORD = /[A-Za-z0-9_]/;
    function scan(text, links) {
      const found = [];
      if (!links || typeof text !== "string" || !text) return found;
      KEY.lastIndex = 0;
      let m;
      while ((m = KEY.exec(text))) {
        if (m.index > 0 && WORD.test(text[m.index - 1])) continue;  // the end of a longer word (HR2, v2): not a key of its own
        const message = Object.prototype.hasOwnProperty.call(links, m[0]) ? links[m[0]] : null;
        if (typeof message === "string" && message) found.push({ start: m.index, end: m.index + m[0].length, key: m[0], message });
      }
      return found;
    }
    return { scan };
  })();
