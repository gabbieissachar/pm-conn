'use strict';

// The ledger of the Sends a node has made for another machine (slice S3, README "Send and files across machines").
//
// A Send forwarded to this node over the link can end in a way its sender cannot tell: the link was cut after the request was written and before the answer came back. The sender then
// does not know whether the message was typed into the pane, and a second try that types it again would put one message in the pane twice. So every forwarded Send carries a send id the
// page made when the message left its Undo window, and this node keeps the ids it has used:
//
//   sent    the message was typed into the pane (the answer a Send gives is kept with it). A retry with the same id types nothing and answers `already`, with the time of the first.
//   trying  the Send is running now. A retry that arrives meanwhile joins it and gets its answer: the message is typed once whoever is waiting.
//   maybe   the node cannot say whether the message reached the agent: Herdr did not answer the prompt in time, the message was typed and the session's log never showed it (not_delivered,
//           sendconfirm.js), or this node stopped while it was typing. A retry with the same id types nothing and says so (409 maybe_sent); sending it again is the owner's choice, with a new
//           id, after looking at the pane.
//   (free)  nothing was typed (a check refused it before the pane was touched). The id is forgotten: a retry is a first try.
//
// Nothing retries by itself: this file only makes a retry harmless. The ledger is one small file in the node's out/ (owner-only), written before the pane is touched and again when the
// answer is known, so a node killed in the middle leaves `trying`, which the next start reads as `maybe`. It keeps the 500 newest ids of the last 7 days: a retry is minutes late, not days.
//
// An error thrown by the work says what it knows in `typed`: 'no' (nothing was typed; the id is freed) or anything else (it may have been: `maybe`).

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const ID_RE = /^[0-9A-Za-z_-]{16,64}$/;
const MAX_ENTRIES = 500;
const KEEP_MS = 7 * 24 * 3600 * 1000;

class LedgerError extends Error {
  constructor(message, status = 409, code = 'error') { super(message); this.status = status; this.code = code; }
}

const clock = (seconds) => new Date(seconds * 1000).toISOString().slice(11, 16) + ' UTC';
const fingerprint = (value) => crypto.createHash('sha256').update(JSON.stringify(value)).digest('hex').slice(0, 24);

// create({ file, now, max, keepMs }) -> { run(id, fp, work), peek(id), size() }
function create({ file, now = Date.now, max = MAX_ENTRIES, keepMs = KEEP_MS }) {
  const entries = new Map();
  const inflight = new Map();

  function load() {
    let saved = null;
    try { saved = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { saved = null; }
    if (!saved || typeof saved !== 'object' || !Array.isArray(saved.ids)) return;
    for (const item of saved.ids) {
      if (!item || typeof item.id !== 'string' || !ID_RE.test(item.id) || typeof item.fp !== 'string' || !Number.isFinite(item.at)) continue;
      // A Send that was running when the node stopped may or may not have reached the pane.
      const state = item.state === 'sent' ? 'sent' : 'maybe';
      entries.set(item.id, { fp: item.fp, state, at: item.at, ...(state === 'sent' && item.result && typeof item.result === 'object' ? { result: item.result } : {}) });
    }
  }

  function save() {
    const cutoff = now() / 1000 - keepMs / 1000;
    for (const [id, entry] of entries) if (entry.at < cutoff && !inflight.has(id)) entries.delete(id);
    if (entries.size > max) {
      const oldest = [...entries].filter(([id]) => !inflight.has(id)).sort((a, b) => a[1].at - b[1].at);
      for (const [id] of oldest.slice(0, entries.size - max)) entries.delete(id);
    }
    const body = JSON.stringify({ version: 1, ids: [...entries].map(([id, entry]) => ({ id, ...entry })) });
    fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
    const partial = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.partial`;
    const fd = fs.openSync(partial, 'w', 0o600);
    try { fs.writeSync(fd, body); fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
    fs.renameSync(partial, file);
  }

  // Runs `work` once for this send id. Answers what work answers (flagged `already` with the time when it ran before and landed, `joined` when it joined one that was running).
  async function run(id, fp, work) {
    if (typeof id !== 'string' || !ID_RE.test(id)) throw new LedgerError('Invalid send id.', 400, 'bad_send_id');
    const have = entries.get(id);
    if (have && have.fp !== fp) throw new LedgerError('That send id was used for another message, so nothing was sent.', 409, 'send_id_reused');
    if (inflight.has(id)) return { ...(await inflight.get(id)), joined: true };
    if (have && have.state === 'sent') return { ...(have.result || {}), already: true, at: have.at };
    if (have) {
      throw new LedgerError(`A message with this id was being typed at ${clock(have.at)} and it is not known whether it reached the pane, so nothing was typed again. Look at the pane; send it again only if it is not there.`, 409, 'maybe_sent');
    }
    const entry = { fp, state: 'maybe', at: now() / 1000 };   // `maybe` on disk from the first moment: this is what a crash in the middle leaves
    entries.set(id, entry);
    try { save(); } catch { entries.delete(id); throw new LedgerError('The node could not record this send, so nothing was sent.', 500, 'ledger_failed'); }
    const flight = (async () => {
      try {
        const result = await work();
        const delivery = result && result.delivery ? result.delivery.state : null;
        // Typed, and the agent's log never took it: it stays `maybe`, so a retry neither types it again nor calls it sent. This answer still says not_delivered.
        if (delivery === 'not_delivered') return result;
        // What is kept of the answer is what a retry is told again (with what the log said, which the page words it by); never the message's own words.
        entry.state = 'sent'; entry.at = now() / 1000;
        entry.result = { ...Object.fromEntries(['label', 'herdr', 'status'].filter((key) => result && typeof result[key] === 'string').map((key) => [key, result[key]])), ...(delivery ? { delivery: { state: delivery } } : {}) };
        try { save(); } catch { /* the message is in the pane; a retry in this run still finds the entry in memory */ }
        return result;
      } catch (error) {
        if (error && error.typed === 'no') entries.delete(id);
        try { save(); } catch { /* as above */ }
        throw error;
      } finally { inflight.delete(id); }
    })();
    inflight.set(id, flight);
    return flight;
  }

  load();
  return { run, peek: (id) => entries.get(id) || null, size: () => entries.size, fingerprint };
}

module.exports = { create, fingerprint, LedgerError, ID_RE };
