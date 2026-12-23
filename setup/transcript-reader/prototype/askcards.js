  // ---------------------------------------------------------------- Claude's asks: permission prompts, question dialogs, plan approvals (askcards.js, pasted into the reader page)
  // build_prototype.fill_template pastes this file into the reader page's script. It holds what the card for an ask says and where an ask goes in
  // a conversation, as plain functions with no page in them: askcards.test.js runs it in a bare sandbox. The server side is permissions.js; the card
  // itself, its buttons and the Undo window are drawn by the page (template.html, "Permission asks").
  const ASK_UNDO_SECONDS = 3;
  const ASK_VERBS = {
    Bash: "run a command", Write: "write a file", Edit: "edit a file", MultiEdit: "edit a file", NotebookEdit: "edit a notebook", Read: "read a file",
    Glob: "look for files", Grep: "search files", WebFetch: "fetch a web page", WebSearch: "search the web", Task: "start a helper agent", Agent: "start a helper agent",
  };
  // What the card is titled: "Claude asks to run a command". A tool this does not know is named as it is called, so nothing is hidden behind a guess.
  const askTitle = tool => {
    const mcp = /^mcp__(.+?)__(.+)$/.exec(tool || "");
    if (mcp) return `Claude asks to use ${mcp[2]} (from ${mcp[1]})`;
    return ASK_VERBS[tool] ? `Claude asks to ${ASK_VERBS[tool]}` : `Claude asks to use ${tool || "a tool"}`;
  };
  // The main keys of a tool input come first, in this order; every other key follows in the order it came.
  const ASK_FIRST = ["command", "description", "file_path", "notebook_path", "path", "url", "pattern", "query", "prompt", "old_string", "new_string", "content", "edits"];
  const ASK_INLINE_MAX = 100;
const ASK_BLOCK = ["command", "old_string", "new_string", "content", "prompt"];
const ASK_MONO = ["file_path", "notebook_path", "path", "url", "pattern"];
  // Every key of the input as a field: { key, text, block }. A short one-line string is shown beside its name, anything longer, with line breaks, or not
  // a string (a list, an object) is shown in a block: all of it, never cut. Nothing is dropped, so an input with a key this does not know still shows whole.
  const askFields = input => {
    const keys = Object.keys(input && typeof input === "object" ? input : {});
    const ordered = [...ASK_FIRST.filter(k => keys.includes(k)), ...keys.filter(k => !ASK_FIRST.includes(k))];
    return ordered.map(key => {
      const value = input[key];
      const text = typeof value === "string" ? value : JSON.stringify(value, null, 2);
      // The command, the text of an edit and anything that is not a string are always a block in the monospace face (spaces and line breaks count in them);
      // a path, a link or a pattern is one line of the same face; the rest is prose.
      const block = typeof value !== "string" || ASK_BLOCK.includes(key) || text.includes("\n") || text.length > ASK_INLINE_MAX;
      return { key, text, block, code: block || ASK_MONO.includes(key) };
    });
  };
  // Which card an ask is drawn as. A record with no kind (an older server) is a permission prompt.
  const askKind = rec => (rec && (rec.kind === "question" || rec.kind === "plan") ? rec.kind : "permission");
  // The questions of a question dialog as the card shows them, or null when the input is not that shape.
  const askQuestions = input => {
    const list = input && input.questions;
    if (!Array.isArray(list) || !list.length || list.some(q => !q || typeof q.question !== "string" || !Array.isArray(q.options))) return null;
    const text = value => (typeof value === "string" ? value : "");
    return list.map(q => ({ question: q.question, header: text(q.header), multi: q.multiSelect === true,
      options: q.options.map(o => ({ label: text(o && o.label), description: text(o && o.description), preview: text(o && o.preview) })) }));
  };
  const askHeading = rec => {
    if (askKind(rec) === "plan") return "Claude asks you to approve its plan";
    if (askKind(rec) !== "question") return askTitle(rec.tool);
    const n = (askQuestions(rec.input) || []).length;
    return n > 1 ? `Claude asks you ${n} questions` : "Claude asks you a question";
  };
  // What a person has chosen for one question so far.
  const askDraft = () => ({ picks: [], useOther: false, other: "" });
  // The answers as the server takes them, one for each question, or null while one is missing: a single choice is exactly one option or typed
  // words, several choices are at least one, and a ticked "Something else" needs its words.
  const askAnswers = (questions, drafts) => {
    const out = [];
    for (let i = 0; i < (questions || []).length; i++) {
      const d = drafts[i] || askDraft(), other = d.useOther ? d.other.trim() : "";
      const count = d.picks.length + (other ? 1 : 0);
      if ((d.useOther && !other) || !count || (!questions[i].multi && count !== 1)) return null;
      out.push({ picks: [...d.picks].sort((a, b) => a - b), ...(other ? { other } : {}) });
    }
    return out.length ? out : null;
  };
  // What a held answer is about to do, for the Undo line.
  const askDoing = (kind, decision) => {
    if (decision === "allow") return "Allowing";
    if (decision === "answer") return "Sending your answers";
    if (decision === "approve") return "Approving the plan";
    if (kind === "question") return "Leaving it unanswered";
    if (kind === "plan") return "Keeping it in planning";
    return "Denying";
  };
  // What the record says once it is no longer open, and in which tone. t(at) is a time of day. An answer to a question or a plan is not claimed
  // to have arrived until the session is seen to have taken it (`taken`: null while the server still looks, false when it gave up).
  const askOutcome = (rec, t) => {
    const at = rec.answered_at || rec.ended_at || rec.at, kind = askKind(rec);
    const from = rec.by === "phone" ? " from the phone" : "";
    const done = rec.state === "answered" || rec.state === "approved" || rec.state === "denied";
    if (kind !== "permission" && done) {
      if (rec.taken === false) return { tone: "unsure", say: `The session has not taken this answer: look in the terminal · ${t(at)}` };
      if (rec.taken === null) return { tone: "open", say: `Sent${from}, waiting for the session · ${t(at)}` };
      if (rec.state === "answered") return { tone: "ok", say: `Answered${from} · ${t(at)}` };
      if (rec.state === "approved") return { tone: "ok", say: `Plan approved${from} · ${t(at)}` };
      return { tone: "no", say: `${kind === "plan" ? "Kept in planning" : "Left unanswered"}${from} · ${t(at)}` };
    }
    if (rec.state === "allowed") return { tone: "ok", say: `Answered${from}: Allowed once · ${t(at)}` };
    if (rec.state === "denied") return { tone: "no", say: `Answered${from}: Denied · ${t(at)}` };
    if (rec.state === "elsewhere") return { tone: "other", say: `Answered in the pane, not here · ${t(at)}` };
    if (rec.state === "expired") return { tone: "other", say: `Not answered here in time; the pane's own prompt took over · ${t(at)}` };
    if (rec.state === "gone") return { tone: "other", say: `Ended without an answer from here (the reader restarted) · ${t(at)}` };
    return { tone: "open", say: "" };
  };
  // Where a record goes among a conversation's turns: the index of the last turn that began at or before it, or -1 when it came before them all.
  const askPlace = (exchanges, at) => {
    let place = -1;
    for (let i = 0; i < exchanges.length; i++) { if (exchanges[i].at && exchanges[i].at <= at) place = i; }
    return place;
  };
  // The records of a conversation, in the order they happened: those whose session is one of the conversation's (a /clear starts a new session).
  const asksOf = (asks, ids) => (Array.isArray(asks) ? asks : []).filter(a => ids.includes(a.session)).sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : 1));
  // What a Send into a pane that waits at a prompt says: the ask on the page (`open`, its record) is the way through, else Herdr's pane is.
  const askBlockedReason = (label, open) => {
    if (!open) return `${label} is at a permission prompt or question. Answer it in Herdr first.`;
    if (askKind(open) === "question") return `${label} is waiting for your answer. Answer the question above; Send is back after that.`;
    if (askKind(open) === "plan") return `${label} is waiting for you to approve its plan. Answer it above; Send is back after that.`;
    return `${label} is waiting for you at a permission prompt. Answer it above (Allow once or Deny); Send is back after that.`;
  };
