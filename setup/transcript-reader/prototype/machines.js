  // ---------------------------------------------------------------- machines (machines.js, the reader page and the lite page)
  // build_prototype.fill_template pastes this file into the reader page's script, after picker.js, and into the answer sheet's. Pure functions of the machines block of the lite index (api.js, peers.js merge) and of a
  // session's `machine` field, so machines.test.js runs them without a page. A node with no links writes neither: every function here then answers "this machine" and nothing in the page differs.
  //
  // A session with a `machine` field lives on that other machine: it is read here through this node's link to it, and what is done to it (Send, a photo, a star, a pin or a hide, a permission answer, a
  // file it names, a reopen or close) is done by that machine's own node, asked through the same link (slice S3). The machines block is
  // [{ id, label, tier, self?, status: "up" | "down" | "needs_update", since, as_of, listed_at, reason, sessions, shadowed, mine, theirs, caps }]; `caps` is what the far node can do (its hello's).
  const machines = (() => {
    const all = list => (Array.isArray(list) ? list.filter(m => m && typeof m.id === "string") : []);
    const find = (list, id) => all(list).find(m => m.id === id) || null;
    const others = list => all(list).filter(m => !m.self);
    // Whether a session lives on another machine, and which.
    const foreign = s => Boolean(s && typeof s.machine === "string" && s.machine);
    const labelOf = (list, id) => { const m = find(list, id); return (m && m.label) || id; };
    // Whether the machine a session lives on answers now. A machine the block does not name is taken as up (nothing is greyed for what is not known).
    const up = (list, s) => { if (!foreign(s)) return true; const m = find(list, s.machine); return !m || m.status === "up"; };
    const clock = at => (at ? new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(new Date(at * 1000)) : "");
    const short = commit => (typeof commit === "string" && commit ? commit.slice(0, 7) : "");
    // "not reachable since 14:02" (the moment this node saw it stop answering), or "not reachable" when that is not known (a node started while the machine is down never saw it stop).
    const notReachable = m => "not reachable" + (m.since ? " since " + clock(m.since) : "");
    // The picker's mark for a session of another machine: its machine's name first, so a list of both reads as one list with two places in it.
    const prefix = (list, s) => (foreign(s) ? labelOf(list, s.machine) + " · " : "");
    // What the picker says in place of the agent's state ("Working", "Idle") for a session whose machine does not answer: what it was is not known now.
    const unknownWords = (list, s) => { if (up(list, s)) return ""; const m = find(list, s.machine); return "unknown" + (m && m.since ? " since " + clock(m.since) : ""); };
    // Whether the node of a machine can do a kind of thing now (its hello's `caps`): send, upload, files, view, kept, permissions, asks, closed.
    const can = (list, id, cap) => { const m = find(list, id); return Boolean(m && m.status === "up" && Array.isArray(m.caps) && m.caps.includes(cap)); };
    // Why Send is off for a session of another machine, in one short sentence (empty for a session of this one, and for one of a machine that can take it): the message bar shows it on one line.
    // A machine that does not answer takes nothing, and nothing is queued for it: its agents are down with it.
    function sendReason(list, s) {
      if (!foreign(s)) return "";
      const m = find(list, s.machine), name = labelOf(list, s.machine);
      if (!m) return `This session runs on ${s.machine}, which this page does not list. Copy still works.`;
      if (m.status === "needs_update") return `${name} needs an update before it can take a Send from here. Copy still works.`;
      if (m.status !== "up") return `${name} is ${notReachable(m)}: Send is off, nothing is queued.`;
      if (!can(list, s.machine, "send")) return `${name}'s copy of the node is older than this one and cannot take a Send yet: copy it again. Copy still works.`;
      return "";
    }
    // The machine a session or a closed pane is on, when it is not this one.
    const machineOf = s => (foreign(s) ? s.machine : undefined);
    // Whether a session can be taken off the reading list, or listed again, from here: always for one of this machine, else only when its machine answers and can.
    const canList = (list, s) => !foreign(s) || can(list, s.machine, "closed");
    // The sentences of a Send whose outcome is not known and of one that had already landed.
    const unconfirmed = (list, s) => `Not confirmed: ${labelOf(list, s.machine)} did not answer. It may have been sent.`;
    const alreadySent = (list, s, at, kept) => `Already sent${at ? " at " + clock(at) : ""}: ` + (kept ? "nothing was typed. Press Send again to send it once more."
      : `the first try reached ${labelOf(list, s.machine)}. Nothing was typed again.`);
    // A new send id, one for each message that leaves its Undo window: the far node's ledger keeps what it was used for, so a retry that carries it is never a second message.
    const newSendId = () => (globalThis.crypto && crypto.randomUUID ? crypto.randomUUID() : `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}-${Math.random().toString(36).slice(2)}`).replace(/[^0-9A-Za-z_-]/g, "-");
    // The answers that end a message's story: it landed or may have (maybe_sent), the far node holds its id for other content, or the agent's log never took it.
    const settles = code => code === "maybe_sent" || code === "send_id_reused" || code === "not_delivered" || code === "already";
    // No answer came back: the far node was asked and did not say, or this page lost the reader before it said anything.
    const noAnswer = e => !e.status || e.code === "peer_unconfirmed";
    // The words for a try of a message that may already have been sent, after this try ended in `e`.
    function doubt(list, s, e, again) {
      if (e.code === "send_id_reused") return "Not confirmed: the first try may have been sent. Look at the pane before you send it again.";
      if (!again) return e.status ? unconfirmed(list, s) : "Not confirmed: the reader did not answer this page. It may have been sent.";
      const now = e.code === "peer_down" ? `${labelOf(list, s.machine)} is not reachable now.` : noAnswer(e) ? "No answer came back this time either." : e.message;
      return `Not confirmed: the first try may have been sent. ${now}`;
    }
    // The send ids of messages for another machine that no answer has settled, in this tab (`storage` is sessionStorage). An id is kept from the moment its message leaves until the far node says
    // the message landed (sent, or already) or an answer above ends its story, so the same words with the same photos carry it again after other sends, failed retries and a reload.
    // `unknown` marks one that a try got no answer for. The photos, comments and box of the first try are for Retry and live in this page only.
    const KEPT_SENDS = 20;
    function keptSends(storage, key = "tr-send-ids") {
      const mark = items => JSON.stringify(items.map(item => [item.name, item.size]));
      let list = [];
      try { const saved = JSON.parse(storage.getItem(key) || "[]"); if (Array.isArray(saved)) list = saved.filter(e => e && typeof e.sendId === "string"); } catch (e) { /* none kept */ }
      const here = new Map();
      const save = () => { try { storage.setItem(key, JSON.stringify(list)); } catch (e) { /* kept until the page reloads */ } };
      const whole = e => (e ? { ...e, ...here.get(e.sendId) } : null);
      const byId = id => list.find(e => e.sendId === id) || null;
      const words = (e, sid, text) => e.sid === sid && e.text === text;
      return {
        find: (sid, text, items) => whole(list.find(e => words(e, sid, text) && e.photos === mark(items))),
        get: id => whole(byId(id)),
        // A message leaves the page.
        left({ sid, text, sendId, machine, sentPhotos, sentItems, sentBox, pointed }) {
          const had = byId(sendId);
          list = list.filter(e => e.sendId !== sendId).concat({ sid, text, sendId, machine, photos: mark(sentPhotos), unknown: Boolean(had && had.unknown) }).slice(-KEPT_SENDS);
          here.set(sendId, { sentPhotos: sentPhotos.slice(), sentItems, sentBox, pointed });
          save();
        },
        unknown(id) { const e = byId(id); if (e) { e.unknown = true; save(); } },
        isUnknown: id => Boolean(byId(id) && byId(id).unknown),
        settled(id) { list = list.filter(e => e.sendId !== id); here.delete(id); save(); },
        put(id, item) { if (here.has(id)) here.get(id).put = item; },
        // Whether these words may already be there with other photos.
        otherPhotos: (sid, text, items) => list.some(e => e.unknown && words(e, sid, text) && e.photos !== mark(items)),
      };
    }
    // Why a star, a pin or a hidden message of a session of another machine cannot change now (empty when it can): they are kept on that machine, and nothing is queued for one that does
    // not answer. `cap` is what that machine's node must list to keep it (a node from before hiding lists "kept" alone).
    function keptReason(list, s, what, cap = "kept") {
      if (!foreign(s)) return "";
      const m = find(list, s.machine), name = labelOf(list, s.machine);
      if (!m || m.status === "needs_update") return `${name} needs an update before ${what} can change there.`;
      if (m.status !== "up") return `${name} is ${notReachable(m)}, so ${what} cannot change now.`;
      return can(list, s.machine, cap) ? "" : `${name}'s copy of the node is older than this one and cannot keep ${what} yet: copy it again.`;
    }
    // The machine a file id belongs to: "<machine>.<ten letters>" is a file of that machine, ten letters alone one of this node's own.
    const idMachine = id => { const found = /^([a-z][a-z0-9-]{0,15})\.[0-9a-f]{10}$/.exec(String(id || "")); return found ? found[1] : null; };
    // The machine a file record is on (a document, a file chosen in a folder), or null for this node's own.
    const docMachine = d => (d && typeof d.machine === "string" && d.machine) || idMachine(d && d.id);
    // The sentence for something that needs a machine's files when that machine does not answer: never the file of the same path here.
    const filesReason = (list, id) => { const m = find(list, id); const name = labelOf(list, id); if (!m || m.status === "needs_update") return `${name} needs an update before its files can be opened from here.`; if (m.status !== "up") return `This file is on ${name}, which is ${notReachable(m)}.`; return can(list, id, "files") ? "" : `${name}'s copy of the node is older than this one and cannot open its files yet: copy it again.`; };
    // Why an ask of another machine cannot be answered now (empty when it can): what this page holds of it is what that machine said before it stopped answering.
    function askAway(list, id) {
      const m = find(list, id);
      if (!m || m.status === "up") return "";
      const name = labelOf(list, id);
      return m.status === "needs_update" ? `${name} needs an update before this can be answered from here.` : `${name} is ${notReachable(m)}, so this cannot be answered now.`;
    }
    // What a comment adds to a file's path when the session it goes to runs on another machine than the file is on (`fileMachine`, null for this node's own): that session has a
    // file of its own at that path, or none, and must not take it for this one.
    function fileOn(list, s, fileMachine) {
      const its = fileMachine || null;
      if (its === (foreign(s) ? s.machine : null)) return "";
      const self = all(list).find(m => m.self);
      return ` (on ${its ? labelOf(list, its) : (self && self.label) || "the machine that serves this page"})`;
    }
    // What the line under the picker calls a pane that is not running here: for a session of a machine that does not answer, the last place it was seen, not a closed pane.
    const paneWords = (list, s) => (foreign(s) && !up(list, s) ? "Last seen in Herdr" : "Herdr pane closed, was in");
    // One line for a machine that is not this one: { text, tone: "ok" | "warn" | "bad", title }.
    function line(m) {
      const name = m.label || m.id;
      const count = m.sessions ? ` · ${m.sessions} session${m.sessions === 1 ? "" : "s"}` : "";
      if (m.status === "up") {
        const hidden = m.shadowed ? ` · ${m.shadowed} also on this machine, shown from here` : "";
        return { text: `${name} · up${count}${hidden}`, tone: "ok", title: m.skew ? `Its clock is ${Math.abs(m.skew)} s ${m.skew > 0 ? "ahead" : "behind"}.` : "" };
      }
      if (m.status === "needs_update") {
        const mine = m.mine || {}, theirs = m.theirs || {};
        const detail = mine.commit || theirs.commit ? `this node is at ${short(mine.commit) || "an unknown commit"}, ${name} at ${short(theirs.commit) || "an unknown commit"}` : `this node speaks version ${mine.api}, ${name} ${theirs.api}`;
        return { text: `${name} · needs update (${detail}): its sessions are not listed`, tone: "bad", title: m.reason || "" };
      }
      if (m.reason === "connecting" && !m.since && !m.sessions) return { text: `${name} · connecting…`, tone: "warn", title: "" };
      const last = m.sessions ? (m.listed_at ? ` · showing its list, last changed at ${clock(m.listed_at)}` : " · showing its last list") : "";
      return { text: `${name} · ${notReachable(m)}${last}`, tone: "warn", title: m.reason || "" };
    }
    // What the search's note says of one machine's answer (api.js peer-find).
    function findNote(m) {
      const name = m.label || m.id, many = n => `${n} conversation${n === 1 ? "" : "s"}`;
      if (m.status === "down") return `${name} is not reachable, so only what is loaded here is searched.`;
      if (m.status === "old") return `${name}'s copy of the node is older than this one and cannot be searched: copy it again.`;
      if (m.status !== "ok") return `${name} did not answer the search.`;
      if (m.partial) return `${name} searched ${m.searched} of its ${many(m.total)}: add a word to narrow.`;
      return `${name} searched its ${many(m.total)}${m.more ? " and has more matches than are listed: add a word to narrow" : ""}.`;
    }
    // The lines for every other machine, in the block's order.
    const lines = list => others(list).map(m => ({ id: m.id, ...line(m) }));
    // The note about the conversation on screen when it is read from what this node kept (its machine is not reachable now): "as of 13:58".
    const cachedNote = (list, s) => (foreign(s) && s.cachedAt && !up(list, s) ? `Showing this conversation as of ${clock(s.cachedAt)}: ${labelOf(list, s.machine)} is not reachable.` : "");
    // A registered session that is the stand-in of one on another machine (a messaging bridge registers "<machine>.<name>" with the harness "bridge") is listed as
    // name@machine, with the machine's own label beside it. What a pick types is still the registered name (the one fm-ask takes). Returns { name, machine, label } or null.
    function mentionRow(list, row) {
      if (!row || row.harness !== "bridge" || typeof row.name !== "string") return null;
      const dot = row.name.indexOf(".");
      if (dot < 1) return null;
      const m = find(list, row.name.slice(0, dot));
      if (!m || m.self) return null;
      return { name: row.name.slice(dot + 1), machine: m.id, label: m.label || m.id };
    }
    // The name@machine of such a row as drawn pieces, [{ text, hit }], with the matched stretch of the registered name (from, to) marked wherever it falls.
    function mentionParts(row, found) {
      const cut = found.machine.length + 1, shown = [[found.name, cut, row.name.length], ["@" + found.machine, 0, cut - 1]];
      const out = [];
      for (const [text, lo, hi] of shown) {
        const from = Math.max(row.from, lo), to = Math.min(row.to, hi);
        const base = text.startsWith("@") ? 1 : 0;
        if (to > from) out.push({ text: text.slice(0, base + from - lo), hit: false }, { text: text.slice(base + from - lo, base + to - lo), hit: true }, { text: text.slice(base + to - lo), hit: false });
        else out.push({ text, hit: false });
      }
      return out.filter(piece => piece.text);
    }
    return { machineOf, canList, foreign, find, others, labelOf, up, prefix, unknownWords, sendReason, paneWords, line, lines, cachedNote, findNote, clock, can, unconfirmed, alreadySent, newSendId, settles, noAnswer, doubt, keptSends, fileOn, askAway, keptReason, idMachine, docMachine, filesReason, mentionRow, mentionParts };
  })();
