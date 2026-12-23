'use strict';

// Claude Code's dialogs, answered from the reader page: permission prompts, question dialogs and plan approvals (DESIGN.md, "Claude permission asks
// in the reader").
//
// How an ask reaches the reader. A Claude Code run calls its PermissionRequest hook when it is about to show one of these dialogs, passing the
// session id, the tool and the whole tool input on stdin (hooks/permission-hook.py, a command hook set up in the Claude config folder's
// settings.json by `permission-hook.py install`). The hook posts that to this module's route and WAITS for the answer, then prints Claude Code's
// own decision JSON. So the ask arrives whole and structured, bound to one session by id, and the answer goes back to the one tool call that
// asked: no key is typed into any pane.
//
// What is kept and what is refused:
//   - What is asked is shown whole. An input too big to show whole (MAX_SHOWN_BYTES), or a question no card could answer, is never taken: the hook
//     is told "no answer from here" and the dialog in the pane is the only way.
//   - What may be answered, by kind, is askanswers.js. No standing grant is ever returned (the dialog's "don't ask again" stays in the pane).
//   - An answer names the ask by its id and by a digest of what the page showed. A card that shows something else than the live ask is refused.
//   - The ask must still be the one on screen. Claude Code shows its own dialog and runs the hook beside it, and does not end the hook when the dialog
//     is answered in the pane (read from the installed binary, DESIGN.md), so three things are checked: the hook call is still waiting, Herdr or the
//     pane's screen still shows a dialog, and the session log has no result for that exact tool call yet (permlog.js; the hook's input has no tool id,
//     so the call is found by its tool and input, then followed by its id). Any one missing refuses the answer and says the agent moved on. While an
//     ask is open the same checks run every SWEEP_MS, so a dialog answered in the pane turns its card into "Answered in the pane" within seconds.
//   - How long it is held. Where someone can answer from elsewhere (holdAway: a node with asks on, or a phone with a passcode), an ask is taken with
//     no page open and held up to AWAY_HOLD_MS. Elsewhere it is taken only while a reader page is open, and held DEFAULT_WAIT_MS. Never longer than
//     the hook itself waits. Only for a listed session, or a live pane's session that is put on the list for it (adopt).
//   - A dialog the pane never shows is let go after SEEN_GRACE_MS, so the pane can show it: Claude Code draws none for a background agent while the
//     hook holds it.
//   - A sent answer to a question or a plan is watched in the session log: `taken` says whether the session took it. Nothing claims it on hope.
//   - The hook fails open on any error (no output, exit 0 = no decision), and the dialog in the pane works as before.
//
// Records of the asks (open and answered) are kept in one owner-only file, outside the repo, so the conversation shows "Answered: ..." where the
// ask was, after a restart too. It holds what was asked (the tool and its input) because the record is for reading it again; it is capped
// (MAX_RECORDS, MAX_FILE_BYTES, never at the cost of an ask still waiting) and a record older than KEEP_DAYS is dropped.
//
// The route, the guard and the page are in api.js and the page template; this file is the broker and has no HTTP in it.

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { kindOf, questionsOf, decide, AnswerError, ALL_DECISIONS } = require('./askanswers');

const FOLDER = 'conn-transcript-reader';
const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MAX_SHOWN_BYTES = 200 * 1024;       // the largest tool input shown whole
const MAX_RECORDS = 100;
const MAX_FILE_BYTES = 4 * 1024 * 1024;
const KEEP_DAYS = 14;
const DEFAULT_WAIT_MS = 10 * 60 * 1000;   // how long a hook call is held for an answer before it is told "no answer from here"
// The longest an ask is held for someone who is away. One number, read by the hook's install too (hooks/ask-hold.json).
const AWAY_HOLD_MS = require('./hooks/ask-hold.json').away_hold_seconds * 1000;
const OLD_HOOK_WAIT_MS = 630 * 1000;      // how long a hook command that does not say waits (the first install of it)
const HOOK_MARGIN_MS = 5 * 1000;          // the ask ends this long before the hook gives up, so the card says expired and not answered in the pane
const MAX_SUGGESTIONS = 8;
const SWEEP_MS = 1500;                    // how often an open ask is checked against Herdr and the session log
const SEEN_SWEEP_MS = 15 * 1000;          // the same once the pane was seen at its prompt and nobody is looking
const GONE_CHECKS = 2;                    // checks in a row without a dialog that end an ask that had one: one reading can fall on a redraw
const TAKEN_WATCH_MS = 15 * 1000;         // how long a sent answer is looked for in the session log
const MAX_LISTED = 50;
const SEEN_GRACE_MS = 8 * 1000;           // how long Herdr has to show the pane at a prompt before the ask is let go (the pane's own dialog is then the way)
const PRESENCE_MS = 30 * 1000;            // a reader page that asked for the asks this recently, or is waiting on them now, is open and looking
const AGENT_RE = /^[A-Za-z0-9_-]{1,80}$/;  // a helper agent's id names its log file, so nothing else is taken

class PermissionError extends Error {
  constructor(message, status = 400, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const defaultFile = (env = process.env) => env.CONN_READER_PERMISSIONS_FILE || path.join(os.homedir(), '.config', FOLDER, 'permission-asks.json');
// Where the running server tells the hook its port and key (owner-only). The key is for the hook's route only; it opens nothing else.
const defaultHookFile = (env = process.env) => env.CONN_READER_HOOK_FILE || path.join(os.homedir(), '.config', FOLDER, 'permission-hook.json');

// A stable text for a tool input, so the digest of what a page showed matches the digest of the live ask however the keys were ordered.
function canonical(value) {
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']';
  if (value && typeof value === 'object') return '{' + Object.keys(value).sort().map((key) => JSON.stringify(key) + ':' + canonical(value[key])).join(',') + '}';
  return JSON.stringify(value === undefined ? null : value);
}
const digestOf = (tool, input) => crypto.createHash('sha256').update(tool + '\n' + canonical(input)).digest('hex').slice(0, 24);
// The newest `keep` records, plus any older one that is still waiting: the oldest closed records go first.
function trimmed(records, keep) {
  const out = [...records];
  for (let i = out.length - 1; i >= 0 && out.length > keep; i--) if (out[i].state !== 'open') out.splice(i, 1);
  return out;
}

function create({
  now = () => Date.now(), file = defaultFile(), hookFile = defaultHookFile(), enabled = false,
  // () -> the session ids on the reading list; async (sessionId, { fresh }) -> 'blocked' when the one pane that runs it shows a dialog, Herdr's status for it
  // otherwise, or null (fresh: a new reading, for an answer)
  listed = () => [], paneStatus = async () => null,
  // async (record) -> 'done' | 'pending' | 'unknown': whether the session log has a result for the tool call yet (permlog.js)
  logState = async () => 'unknown',
  // async (record) -> how that call ended, { failed, answers, text }, or null: what says whether a sent answer is the one the session took (permlog.js)
  logEnding = async () => null,
  // async (record) -> the id of the tool call the ask is about, once the session log holds it, or null
  findCall = async () => null,
  // () -> whether an ask is taken with no page open and held for someone who is away
  holdAway = () => false, awayMs = AWAY_HOLD_MS,
  // async (sessionId) -> true once a session that is not on the reading list may be, and is being put there
  adopt = async () => false,
  // () -> the machine's switch, read again: false refuses every ask and answer, and lets every held ask go
  stillOn = () => true,
  sweepMs = SWEEP_MS,
  // Whether a page must be open and looking for an ask to be taken (on; a unit test of the broker alone turns it off).
  needPage = true,
  // Whether the Herdr check is made at all (on by default; a lab with no Herdr to ask turns it off, never the live reader).
  herdrCheck = true,
  waitMs = DEFAULT_WAIT_MS, denyInterrupts = true,
  random = (bytes) => crypto.randomBytes(bytes),
} = {}) {
  const key = random(32).toString('hex');
  let rev = 0;
  let records = [];        // newest first
  const calls = new Map(); // id -> { resolve, timer, until, ... } while a hook call is held
  const watching = new Map(); // id -> { until, refused, answers, note }: how long a sent answer is looked for in the session log, and what was sent
  const waiters = new Set();
  let lastTouch = 0;
  let sweeper = null;
  // A page is open and looking while it waits on the asks (every visible reader page does), or asked for them a moment ago.
  const looking = () => !needPage || waiters.size > 0 || now() - lastTouch < PRESENCE_MS;

  const changed = () => {
    rev += 1;
    for (const waiter of [...waiters]) finishWaiter(waiter);
  };
  function finishWaiter(waiter) {
    if (!waiters.delete(waiter)) return;
    clearTimeout(waiter.timer);
    waiter.done();
  }

  // ------------------------------------------------------------------ the file
  function load() {
    let text;
    try { text = fs.readFileSync(file, 'utf8'); } catch { return; }
    let parsed;
    try { parsed = JSON.parse(text); } catch { return; }
    if (!(parsed && parsed.version === 1 && Array.isArray(parsed.records))) return;
    const cutoff = now() / 1000 - KEEP_DAYS * 86400;
    // An ask that was open when the server stopped has no hook call waiting now: it is over, and says so.
    // An answer still being watched for is not watched for any more: it reads as not seen to be taken.
    records = parsed.records.filter(valid).filter((record) => record.at >= cutoff)
      .map((record) => (record.state === 'open' ? { ...record, state: 'gone', ended_at: Math.floor(now() / 1000) } : record.taken === null ? { ...record, taken: false } : record)).slice(0, MAX_RECORDS);
  }
  function valid(record) {
    return Boolean(record) && typeof record === 'object' && typeof record.id === 'string' && SESSION_ID_RE.test(record.session_id || '')
      && typeof record.tool === 'string' && Number.isFinite(record.at) && typeof record.state === 'string' && record.input && typeof record.input === 'object';
  }
  function save() {
    if (!enabled) return;
    let list = records;
    let text = JSON.stringify({ version: 1, rev, records: list });
    while (Buffer.byteLength(text) > MAX_FILE_BYTES) {
      const shorter = trimmed(list, Math.ceil(list.length * 0.8));
      if (shorter.length === list.length) break;
      list = shorter;
      text = JSON.stringify({ version: 1, rev, records: list });
    }
    records = list;
    try {
      fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
      const temp = file + '.' + process.pid + '.tmp';
      fs.writeFileSync(temp, text, { mode: 0o600 });
      fs.renameSync(temp, file);
    } catch { /* the records stay in memory; a file that cannot be written is not a reason to refuse an answer */ }
  }
  // Where the hook finds this server: a loopback port, or (a node) its unix socket, with the port its browser address carries for the Host header.
  function publishHook(port, { socket = null } = {}) {
    if (!enabled || !hookFile) return;
    try {
      fs.mkdirSync(path.dirname(hookFile), { recursive: true, mode: 0o700 });
      const temp = hookFile + '.' + process.pid + '.tmp';
      fs.writeFileSync(temp, JSON.stringify({ version: 1, port, ...(socket ? { socket } : {}), key, pid: process.pid, started: Math.floor(now() / 1000) }), { mode: 0o600 });
      fs.renameSync(temp, hookFile);
    } catch { /* the hook then finds no server and leaves the dialog alone */ }
  }
  function unpublishHook() {
    if (!enabled || !hookFile) return;
    try {
      const current = JSON.parse(fs.readFileSync(hookFile, 'utf8'));
      if (current && current.key === key) fs.writeFileSync(hookFile, JSON.stringify({ version: 1, port: 0, key: '', pid: 0, started: 0 }), { mode: 0o600 });
    } catch { /* nothing of this server's is there */ }
  }

  // ----------------------------------------------------------- what the hook sends
  const text = (value, max) => (typeof value === 'string' ? value.slice(0, max) : '');

  // The hook's route. `payload` is what Claude Code gave the hook on stdin. `connection` is { onClose(fn), waitMs }: the call's connection ending
  // (the hook process died, or Claude Code ended the hook), and how long the hook says it waits. Resolves what the hook is to be told:
  // { decision: 'allow' | 'deny' | 'none', message?, interrupt?, updatedInput?, mode? }.
  function ask(payload, connection) {
    const none = (why) => Promise.resolve({ decision: 'none', why });
    if (!enabled || !stillOn()) return none('off');
    if (!payload || typeof payload !== 'object' || payload.hook_event_name !== 'PermissionRequest') return none('not a permission request');
    const session = payload.session_id;
    const tool = text(payload.tool_name, 200);
    const input = payload.tool_input;
    if (typeof session !== 'string' || !SESSION_ID_RE.test(session) || !tool || !input || typeof input !== 'object' || Array.isArray(input)) return none('unreadable');
    const kind = kindOf(tool);
    if ((kind === 'question' && !questionsOf(input)) || (kind === 'plan' && !(typeof input.plan === 'string' && input.plan))) return none('answered in the pane only');
    const away = holdAway();
    if (!away && !looking()) return none('nobody is looking');
    if (Buffer.byteLength(canonical(input)) > MAX_SHOWN_BYTES) return none('too big to show whole');
    // The connection is watched from the first moment: it can end while a session is still being put on the list.
    let ended = false;
    let whenEnded = () => { ended = true; };
    if (connection && typeof connection.onClose === 'function') connection.onClose(() => whenEnded());

    const take = () => {
      if (ended) return none('ended');
      const record = {
        id: 'p' + random(6).toString('hex'), session_id: session, tool, kind, input, at: Math.floor(now() / 1000), state: 'open', digest: digestOf(tool, input),
        cwd: text(payload.cwd, 1024), mode: text(payload.permission_mode, 40), tool_use_id: text(payload.tool_use_id, 80) || null,
        agent: typeof payload.agent_id === 'string' && AGENT_RE.test(payload.agent_id) ? payload.agent_id : null,
        // What Claude Code also offers in its dialog and this route never grants, so the card can say "answer it in the pane for that".
        suggestions: Array.isArray(payload.permission_suggestions) ? payload.permission_suggestions.slice(0, MAX_SUGGESTIONS).map(describeSuggestion).filter(Boolean) : [],
      };
      records.unshift(record);
      records = trimmed(records, MAX_RECORDS);
      changed();
      save();
      const hookWait = (connection && connection.waitMs > 0) ? connection.waitMs : OLD_HOOK_WAIT_MS;
      const holdMs = Math.max(0, Math.min(away ? awayMs : waitMs, hookWait - Math.min(HOOK_MARGIN_MS, hookWait / 10)));
      return new Promise((resolve) => {
        const hold = { resolve, timer: null, until: now() + holdMs, next: 0, misses: 0 };
        calls.set(record.id, hold);
        const end = (state, result) => {
          if (calls.get(record.id) !== hold) return;
          calls.delete(record.id);
          clearTimeout(hold.timer);
          if (record.state === 'open') { record.state = state; record.ended_at = Math.floor(now() / 1000); changed(); save(); }
          resolve(result);
        };
        hold.end = end;
        hold.timer = setTimeout(() => end('expired', { decision: 'none', why: 'no answer in time' }), holdMs);
        if (hold.timer.unref) hold.timer.unref();
        // The hook ended before an answer: the dialog was answered in the pane (or the run was stopped). The record says so, and no answer is taken for it.
        whenEnded = () => end('elsewhere', { decision: 'none', why: 'ended' });
        startSweeping();
      });
    };

    // A listed session's ask is on the list by the time this returns (a page or a link reads it at once).
    if (listed().includes(session)) return take();
    return Promise.resolve().then(() => adopt(session)).catch(() => false).then((ok) => (ok && stillOn() ? take() : none('not listed')));
  }

  function describeSuggestion(suggestion) {
    if (!suggestion || typeof suggestion !== 'object') return null;
    const rules = Array.isArray(suggestion.rules) ? suggestion.rules.map((rule) => text(rule && (rule.ruleContent || rule.toolName), 200)).filter(Boolean).join(', ') : '';
    const kind = text(suggestion.type, 40);
    return (kind + (rules ? ': ' + rules : '')).slice(0, 300) || null;
  }

  // ------------------------------------------------------------------ keeping asks true
  async function bind(record) {
    if (record.tool_use_id) return;
    let id = null;
    try { id = await findCall(record); } catch { id = null; }
    if (id && !record.tool_use_id) record.tool_use_id = id;
  }
  async function outcomeOf(record) {
    try { return await logState(record); } catch { return 'unknown'; }
  }
  // A result alone is no proof: the terminal makes one too (Esc, or another choice made there). A refusal ends the call as an error, an approval or an
  // answer does not, an answered question's record holds the answers it got, and a refusal with a note has the note as its words.
  async function tookIt(record, { refused, answers, note }) {
    let ending;
    try { ending = await logEnding(record); } catch { return false; }
    if (!ending || ending.failed !== refused) return false;
    if (note && String(ending.text || '').trim() !== note) return false;   // the words exactly: a short note is in the terminal's sentence too
    return !(answers && ending.answers) || canonical(ending.answers) === canonical(answers);
  }

  // Each open ask is checked against what is on screen. Claude Code does not end the hook when its dialog is answered in the pane, so without this a card
  // would stay open (and its buttons would answer nothing) until the hook's own limit. A pane seen at a prompt that shows none twice in a row, or a tool
  // call the log now has a result for, ends the ask as answered in the pane; a pane never seen at a prompt within SEEN_GRACE_MS ends it as expired. Either
  // way the hook is told "no answer from here", which leaves the pane's own dialog as it is.
  async function check() {
    const on = stillOn();
    for (const record of records.filter((entry) => entry.state === 'open')) {
      const hold = calls.get(record.id);
      if (!hold || !hold.end) continue;
      const still = () => record.state === 'open' && calls.get(record.id) === hold;
      const end = (state, why) => hold.end(state, { decision: 'none', why });
      if (!on) { end('gone', 'switched off'); continue; }
      if (now() >= hold.until) { end('expired', 'no answer in time'); continue; }
      // Held for hours with nobody looking: a check now and then is enough.
      if (record.seen && !looking() && now() < hold.next) continue;
      hold.next = now() + SEEN_SWEEP_MS;
      await bind(record);
      if (!still()) continue;
      let status = null;
      try { status = herdrCheck ? await paneStatus(record.session_id, { fresh: false }) : 'blocked'; } catch { status = null; }
      if (!still()) continue;
      if (status === 'blocked') { record.seen = true; hold.misses = 0; }
      else if (record.seen) {
        hold.misses += 1;
        if (hold.misses >= GONE_CHECKS) { end('elsewhere', 'the pane moved on'); continue; }
      } else if (now() - record.at * 1000 > SEEN_GRACE_MS) { end('expired', 'the pane was never seen at a prompt'); continue; }
      const done = await outcomeOf(record);
      if (still() && done === 'done') end('elsewhere', 'answered in the pane');
    }
    for (const [id, sent] of [...watching]) {
      const record = records.find((entry) => entry.id === id);
      if (!record) { watching.delete(id); continue; }
      const done = await outcomeOf(record) === 'done';
      if ((done || now() >= sent.until) && watching.delete(id)) { record.taken = done && await tookIt(record, sent); changed(); save(); }
    }
    if (!watching.size && !records.some((entry) => entry.state === 'open')) stopSweeping();
  }
  // One check at a time: two at once would count one reading as two.
  let checking = null;
  function sweep() {
    if (!checking) checking = check().finally(() => { checking = null; });
    return checking;
  }
  function startSweeping() {
    if (sweeper || !(sweepMs > 0)) return;
    sweeper = setInterval(() => { sweep().catch(() => {}); }, sweepMs);
    if (sweeper.unref) sweeper.unref();
  }
  function stopSweeping() {
    if (sweeper) clearInterval(sweeper);
    sweeper = null;
  }

  // ------------------------------------------------------------- the page's side
  // `shown` is the digest the page drew the card from. Answers only for an ask that is open, is what was shown, is still waiting, and whose pane still
  // shows a dialog. `answers` and `note` as askanswers.js takes them; `by` says where the answer came from.
  async function answer({ id, shown, decision, answers, note } = {}, { by = 'computer' } = {}) {
    if (!enabled || !stillOn()) throw new PermissionError('Answering from the reader is off.', 409, 'off');
    if (typeof id !== 'string' || !/^p[0-9a-f]{12}$/.test(id)) throw new PermissionError('Invalid ask.');
    if (!ALL_DECISIONS.has(decision)) throw new PermissionError('Choose Allow once or Deny.');
    const record = records.find((entry) => entry.id === id);
    if (!record) throw new PermissionError('That ask is not here any more.', 409, 'gone');
    if (record.state !== 'open') throw new PermissionError(describeOver(record), 409, 'over');
    if (typeof shown !== 'string' || shown !== record.digest) throw new PermissionError('What the agent asks is not what the card showed. Read it again.', 409, 'changed');
    const hold = calls.get(id);
    if (!hold) throw new PermissionError('That ask is over: the agent is not waiting for it any more.', 409, 'over');
    let outcome;
    try { outcome = decide(record, { decision, answers, note }, { denyInterrupts }); } catch (error) {
      if (!(error instanceof AnswerError)) throw error;
      throw new PermissionError(error.message, 400, 'bad_answer');
    }
    // The ask may have ended while something else was asked.
    const stillOpen = () => { if (record.state !== 'open' || calls.get(id) !== hold) throw new PermissionError(describeOver(record), 409, 'over'); };
    if (herdrCheck) {
      const status = await paneStatus(record.session_id, { fresh: true });
      stillOpen();
      if (status !== 'blocked') {
        throw new PermissionError(status === null ? 'Herdr does not show one pane for that session, so nothing was answered. Check the pane.' : 'The agent is not at a permission prompt now (it moved on), so nothing was answered.', 409, status === null ? 'no_pane' : 'moved_on');
      }
      // The log may already hold the call's result (answered in the pane while another ask keeps the pane at a prompt): that ask is over.
      await bind(record);
      if (await outcomeOf(record) === 'done') {
        if (record.state === 'open' && calls.get(id) === hold) hold.end('elsewhere', { decision: 'none', why: 'answered in the pane' });
        throw new PermissionError(describeOver(record), 409, 'over');
      }
    } else await bind(record);
    stillOpen();
    record.state = outcome.state;
    record.answered_at = Math.floor(now() / 1000);
    record.by = by === 'phone' ? 'phone' : 'computer';
    // A permission prompt takes a bare allow or deny. A question or a plan is watched until the log shows the session took the answer.
    if (record.kind !== 'permission') {
      const given = outcome.hook.updatedInput && outcome.hook.updatedInput.answers;
      record.taken = null;
      watching.set(id, { until: now() + TAKEN_WATCH_MS, refused: outcome.hook.decision === 'deny', answers: record.kind === 'question' && given ? given : null, note: outcome.note || null });
    }
    changed();
    save();
    hold.end(record.state, outcome.hook);
    if (watching.size) startSweeping();
    return view(record);
  }
  function describeOver(record) {
    if (['allowed', 'denied', 'answered', 'approved'].includes(record.state)) return 'That ask was already answered.';
    if (record.state === 'elsewhere') return 'That ask was answered in the pane (or the run moved on), so nothing was sent from here.';
    return 'That ask is over, so nothing was sent.';
  }

  // The page's view of one record: all of what was asked, and how it ended.
  function view(record) {
    return {
      id: record.id, session: record.session_id, tool: record.tool, kind: record.kind || kindOf(record.tool), input: record.input, cwd: record.cwd, mode: record.mode, at: record.at,
      state: record.state, digest: record.digest, answered_at: record.answered_at || null, ended_at: record.ended_at || null, suggestions: record.suggestions || [],
      // Who answered ('computer' or 'phone'), and for a question or a plan whether the session took it (null until the log says, or the watch gives up).
      by: record.by === 'phone' ? 'phone' : record.by ? 'computer' : null, taken: typeof record.taken === 'boolean' ? record.taken : null,
    };
  }

  // What the page asks for one session: the open ask(s) and the newest records, with the revision the page waits past. `kind` 'permission' leaves the
  // questions and plans out (for a client that cannot show them), 'dialog' gives only those.
  function list(session, { touch = true, kind = null } = {}) {
    if (touch) lastTouch = now();
    const mine = records.filter((record) => (typeof session !== 'string' || record.session_id === session) && (!kind || (kindOf(record.tool) === 'permission') === (kind === 'permission')));
    // What still waits comes first: a long held ask is never cut off the list by newer records.
    const ordered = [...mine.filter((record) => record.state === 'open'), ...mine.filter((record) => record.state !== 'open')];
    return { rev, enabled, asks: ordered.slice(0, MAX_LISTED).map(view) };
  }
  // For the state poll: only which sessions have an open ask, so the picker can mark them.
  function open({ dialogs = true } = {}) {
    const out = {};
    for (const record of records) if (record.state === 'open' && (dialogs || kindOf(record.tool) === 'permission')) out[record.session_id] = (out[record.session_id] || 0) + 1;
    return out;
  }
  // Answers when something changed after `have` (at once if it already did), or after ms.
  function wait(have, ms) {
    return new Promise((resolve) => {
      if (!Number.isFinite(have) || rev > have || ms <= 0) { resolve(); return; }
      const waiter = { timer: null, done: resolve };
      waiter.timer = setTimeout(() => finishWaiter(waiter), ms);
      if (waiter.timer.unref) waiter.timer.unref();
      waiters.add(waiter);
    });
  }
  // Compared as digests: a header with bytes above 0x7f is one character for Node's parser and two bytes in UTF-8, and timingSafeEqual throws on unequal byte lengths.
  const hookKeyMatches = (candidate) => {
    if (typeof candidate !== 'string') return false;
    const digest = (text) => crypto.createHash('sha256').update(text, 'utf8').digest();
    return crypto.timingSafeEqual(digest(candidate), digest(key));
  };
  // The server stopped: the hooks still waiting are told to leave the dialog alone.
  function close() {
    stopSweeping();
    watching.clear();
    for (const [id, hold] of [...calls]) { if (hold.end) hold.end('gone', { decision: 'none', why: 'server stopped' }); calls.delete(id); }
    for (const waiter of [...waiters]) finishWaiter(waiter);
    unpublishHook();
  }

  load();
  return { enabled, ask, answer, sweep, list, open, wait, view, close, publishHook, hookKeyMatches, digestOf, rev: () => rev };
}

module.exports = { create, PermissionError, kindOf, canonical, digestOf, defaultFile, defaultHookFile, MAX_SHOWN_BYTES, MAX_RECORDS, KEEP_DAYS, SESSION_ID_RE, SEEN_GRACE_MS, SWEEP_MS, SEEN_SWEEP_MS, TAKEN_WATCH_MS, AWAY_HOLD_MS };
