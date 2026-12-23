  // ---------------------------------------------------------------- comments on one file or one reply, said once (docbatch.js, the reader page, the Tasks page and their copies)
  // build_prototype.fill_template pastes this file into the reader page's script, and the Tasks page takes it too. Pure functions, so docbatch.test.js runs them without a page.
  // A comment on a file points at it: `Re the file <path>, section "<heading>", the part "<words>": <comment>`. A comment on a reply points at the reply: `[From ...] Re your
  // reply at 10:04 ("<its first words>"), which asked: "<what it asked>", the part "<words>": <comment>`, where the note and the questions only come when the session no longer
  // holds the reply (it was cleared or compacted since). Several comments in a row on the same file, or on the same reply, in one batch went out with that pointer in front of
  // every one of them. join() names the file or the reply once instead, for as many comments in a row as are about it, and leaves every other comment as it was written.
  const docBatch = (() => {
    // The pointer of a comment on a file: the section is the heading above the selection, the passage the words selected; either may be empty.
    // clip(text, max) cleans and shortens quoted words (live.clip).
    const pointer = (file, section, passage, clip) => {
      let text = `Re the file ${file}`;
      if (section) text += `, section "${clip(section, 60)}"`;
      if (passage) text += `, the part "${clip(passage, 100)}"`;
      return text + ": ";
    };
    // A pointer as text (what a batched comment keeps, written by this page or by an older one), back in its parts: { note, file, detail }, where note is
    // the "[From session ...] " the page puts in front of a comment written before a /clear, and detail is what follows the file's name (section "..."
    // and the part "...", without the comma before them, "" for the whole file). null for any other pointer: a reply's, a step's, none.
    const PARSED = /^(\[From [^\]]*\]\s*)?Re the file (.+?)(?:, (section ".*?"))?(?:, (the part ".*?"))?: $/;
    const parse = text => {
      const found = PARSED.exec(text || "");
      return found ? { note: found[1] || "", file: found[2], detail: [found[3], found[4]].filter(Boolean).join(", ") } : null;
    };
    // The pointer of a comment on a reply, read back: { head, detail }. head is what names the reply (everything before the part: the note, `Re your reply at 10:04
    // ("opening")` and, for a reply the session no longer holds, what it asked or began with), detail is `the part "..."` or "" for the reply as a whole. The page keeps
    // each comment's pointer twice, whole and without its part (`bare`), and the head is taken from the second: the words of a reply are anyone's, so the head is never cut
    // out of them by guessing where they end. A comment kept without `bare` (a batch an older page saved) has its last `, the part "..."` read as the part. null for any other pointer.
    const REPLY_START = /^(\[From [^\]]*\]\s*)?Re your reply\b/;
    const REPLY_PARSED = /^(.*?)(?:, (the part ".*"))?: $/s;
    const replyOf = part => {
      const text = part.pointer || "";
      if (!REPLY_START.test(text)) return null;
      const bare = part.bare || "";
      if (bare.endsWith(": ") && REPLY_START.test(bare) && text.startsWith(bare.slice(0, -2))) {
        const head = bare.slice(0, -2), rest = text.slice(head.length);
        if (rest === ": ") return { head, detail: "" };
        const found = /^, (the part ".*"): $/s.exec(rest);
        return found ? { head, detail: found[1] } : null;
      }
      const found = REPLY_PARSED.exec(text);
      return found ? { head: found[1], detail: found[2] || "" } : null;
    };
    // What a comment is about, for the comments that name their object once: a file or a reply. part is { pointer, bare }; a bare string is a pointer. { kind, key, head, text, title,
    // detail, note, file }: key is the same for comments about the same object (and, for one written before a /clear, the same earlier session), head is what the message says
    // once for them, text is the line of the batch list that stands for them (the file, or the reply without its note and what it asked) and title its whole.
    const partOf = part => typeof part === "string" ? { pointer: part } : part || { pointer: "" };
    const REPLY_SHORT = /^(?:\[From [^\]]*\]\s*)?(.*?)(?:, which (?:asked|began): .*)?$/s;
    function target(item) {
      const part = partOf(item), file = parse(part.pointer);
      if (file) return { kind: "file", key: `file ${file.note}${file.file}`, head: `${file.note}Re the file ${file.file}`, text: `Re the file ${file.file}`, title: file.file, detail: file.detail, note: file.note, file: file.file };
      const reply = replyOf(part);
      return reply ? { kind: "reply", key: `reply ${reply.head}`, head: reply.head, text: REPLY_SHORT.exec(reply.head)[1], title: reply.head, detail: reply.detail } : null;
    }
    // The detail as it begins an item that has no file or reply in front of it: Section "..." or The part "...", or what a comment on the whole object is about.
    const label = (detail, kind = "file") => detail ? detail[0].toUpperCase() + detail.slice(1) : kind === "reply" ? "The reply as a whole" : "The file as a whole";
    // The runs of two or more comments in a row that are about one file, or one reply (and, for one written before a /clear, one earlier session):
    // [{ from, to, kind, key, head, text, title, note, file }], indexes of the comments given, to inclusive.
    function runsOf(targets) {
      const found = [];
      for (let i = 0; i < targets.length;) {
        let j = i;
        if (targets[i]) while (j + 1 < targets.length && targets[j + 1] && targets[j + 1].key === targets[i].key) j += 1;
        if (j > i) { const { detail, ...about } = targets[i]; found.push({ ...about, from: i, to: j }); }
        i = j + 1;
      }
      return found;
    }
    const runs = parts => runsOf(parts.map(target));
    // What Send types for comments written one after another: parts is [{ pointer, bare, typed }], pointer as written (with its [From ...] note, if any), bare the same
    // without the part. One comment goes as it is. Several go numbered under "N comments:". Where they are all about one file or one reply, it is named in that first line,
    // "Re the file <path>, N comments:", and no comment repeats it. Where only some in a row are, the first line stays "N comments:" and that run has a line of its own,
    // "Re the file <path>, comments 1 to 2:", the others keeping their own pointers.
    function join(parts) {
      if (parts.length < 2) return parts.length ? parts[0].pointer + parts[0].typed : "";
      const targets = parts.map(target), found = runsOf(targets);        // each pointer is read once
      const plain = (part, i) => `${i + 1}. ${part.pointer}${part.typed}`;
      const inRun = (part, i) => `${i + 1}. ${label(targets[i].detail, targets[i].kind)}: ${part.typed}`;
      if (!found.length) return `${parts.length} comments:\n\n` + parts.map(plain).join("\n\n");
      if (found.length === 1 && found[0].from === 0 && found[0].to === parts.length - 1) {
        return `${found[0].head}, ${parts.length} comments:\n\n` + parts.map(inRun).join("\n\n");
      }
      const blocks = [];
      let at = 0;
      while (at < parts.length) {
        const run = found.find(r => r.from === at);
        if (!run) { blocks.push(plain(parts[at], at)); at += 1; continue; }
        blocks.push(`${run.head}, comments ${run.from + 1} to ${run.to + 1}:`);
        for (let k = run.from; k <= run.to; k++) blocks.push(inRun(parts[k], k));
        at = run.to + 1;
      }
      return `${parts.length} comments:\n\n` + blocks.join("\n\n");
    }
    return { pointer, parse, target, label, runs, join };
  })();
