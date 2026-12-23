'use strict';

// Fixed shapes at the boundary between two machines (the spec's section 5.6 rule 1, "check at the door"; Q12 option A).
//
// Everything another machine's node answers is untrusted input: on a shared machine its administrators can write any byte of it. The node that reads it
// (a private node, through a link) therefore never passes an answer on as it came. It REBUILDS each answer from an allowlist: only the fields named below
// are copied, each only when it has the type named (a string cut to its cap, a finite number, a list cut to its length), and everything else is dropped:
// a field nobody listed, a value of another type, a key that names a prototype, a list's surplus, a nesting deeper than the shape. What reaches the page is
// then text an attacker can choose (which a transcript already is: an agent quotes web pages) and not arbitrary objects.
//
// This does not make text safe to draw: the reader page draws it as it draws every transcript, under the page's own script policy (a hash of its one script,
// prototype/template.html, mirrored into the response header by api.js) so that a drawing bug cannot run what the text carries. The two together are the S1 answer to the
// spec's largest remaining risk (5.6).
//
// What is NOT passed on, because it would act here on what belongs to the other machine:
//   - the `board` of a leader's `leader` record: it switches on the page's tag changes (the Tasks board's writes).
// What of the `leader` record is passed on (web gap U4): the home's folder as a document's folder is shown, and its tasks' titles and states, for the turns' task names and the Documents
// view's By task grouping. Both only name things: the folder is matched only against the folders of listed files of the machine that answered (template.html taskDocuments) and is never opened.
// What S3 passes on: `documents` (the files a conversation names, by the id the far node's own build gave them) and each turn's `documents` and `input_documents`. A file named by a
// transcript opens on the transcript's machine, always (the spec's 3.1): the near node (peers.js) turns every one of these ids into "<machine>.<id>" before the page sees it, so an
// id the page holds names one machine, the page opens it through that machine's link and nothing falls back to a file of the same path here. The far node's own ids are accepted here
// only as ten hex letters: a "mac.<id>" sent by a hostile far node is refused, so a node can never name a file of a machine other than the one that answered.
// The answer sheet and the typed-ask cards are passed on as data (never a page of the far node's: the near node's own sheet page draws them). Their buttons send to a pane, so the two things
// in them that say WHERE (a sheet's `session`, and the session part of a turn's `sheet` address) are not taken from the far node: the near node sets both from the conversation asked for (peers.js).
// What the builder writes that the page never reads is listed in INERT, and setup/node/peershape-drift.test.js builds a conversation with the real builder and fails when it writes a
// field that is neither allowed nor listed, so the list cannot drift unseen.
//
//   shapeHello(raw)                  -> { value }                          (throws ShapeError)
//   shapeList(raw)                   -> { value, dropped }                 the peer's session list
//   shapeConversation(raw, { id })   -> { value, dropped, detail }         one conversation's object (live/s/<id>.json, less what is not passed on)
//   shapeSheet(raw)                  -> { value, dropped, detail }         one conversation's answer sheet (live/a/<id>.json); each questionnaire's `session` is left for the caller to set
// `dropped` counts the items (sessions, turns, steps, ids) that were not well-formed and left out; `detail` says how many of each.

const PEER_API = 1;

// Caps. An answer is cut to what a page can draw, and one past a cap is cut, not refused, unless it is the whole answer's size (peerlink.js checks that before it parses).
const MAX_ANSWER_BYTES = 40 * 1024 * 1024;    // one answer; a conversation of 2,200 exchanges is 14 MB built
const MAX_LIST_BYTES = 4 * 1024 * 1024;
const MAX_HELLO_BYTES = 8 * 1024;
const MAX_SESSIONS = 2000;
const MAX_IDS = 200;
const MAX_EXCHANGES = 20000;
const MAX_STEPS = 2000;
const MAX_TEXT = 2 * 1024 * 1024;             // one turn's message or reply
const MAX_NODES = 3_000_000;                  // values in one answer: the work an answer may make this node do
const MAX_SHEET_LINES = 50;                   // the sheet page's picker lines for one conversation
const MAX_QUESTIONNAIRES = 2000;
const MAX_CARDS = 100;

const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MACHINE_ID_RE = /^[a-z][a-z0-9-]{0,15}$/;
const KEY_RE = /^[A-Za-z0-9_.:@/-]{1,80}$/;
const DOC_ID_RE = /^[0-9a-f]{10}$/;
const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

class ShapeError extends Error {}

// ---------------------------------------------------------------------------------------------------------- the small language the shapes are written in
// Each spec is a function (value, ctx) -> the clean value, or undefined when the value is not acceptable. null is a value; undefined is "no".

const budget = (ctx) => { if (++ctx.nodes > MAX_NODES) throw new ShapeError('the answer holds too many values'); };
const str = (max) => (v, ctx) => { budget(ctx); return typeof v === 'string' ? (v.length > max ? v.slice(0, max) : v) : undefined; };
const pattern = (re, max = 200) => (v, ctx) => { budget(ctx); return typeof v === 'string' && v.length <= max && re.test(v) ? v : undefined; };
// A time is epoch seconds the page can draw: its date formatters throw on a number outside what a Date holds (and a far machine may send any finite number), so one that is
// not between 0 and 4e9 (the year 2096) is left out like any value of the wrong type.
const time = (v, ctx) => { budget(ctx); return typeof v === 'number' && Number.isFinite(v) && v >= 0 && v <= 4e9 ? v : undefined; };
// The same bound in milliseconds, for the one time this link carries in them: when a folder was pinned (folderpins.js keeps Date.now()).
const millis = (v, ctx) => { budget(ctx); return typeof v === 'number' && Number.isFinite(v) && v >= 0 && v <= 4e12 ? v : undefined; };
const int = (lo = 0, hi = 1e12) => (v, ctx) => { budget(ctx); return Number.isInteger(v) && v >= lo && v <= hi ? v : undefined; };
const bool = (v, ctx) => { budget(ctx); return typeof v === 'boolean' ? v : undefined; };
const oneOf = (list) => (v, ctx) => { budget(ctx); return list.includes(v) ? v : undefined; };
const nullable = (spec) => (v, ctx) => (v === null ? null : spec(v, ctx));
const arr = (item, max, { into = 'items' } = {}) => (v, ctx) => {
  budget(ctx);
  if (!Array.isArray(v)) return undefined;
  const out = [];
  for (const element of v.length > max ? v.slice(0, max) : v) {
    const clean = item(element, ctx);
    if (clean === undefined) ctx.dropped[into] = (ctx.dropped[into] || 0) + 1; else out.push(clean);
  }
  return out;
};
// An object of exactly these fields: a field with the wrong type is left out, and a required one that is left out makes the object unacceptable.
const obj = (fields, required = []) => Object.assign((v, ctx) => {
  budget(ctx);
  if (!v || typeof v !== 'object' || Array.isArray(v)) return undefined;
  const out = {};
  for (const [key, spec] of Object.entries(fields)) {
    if (!Object.hasOwn(v, key)) { if (required.includes(key)) return undefined; continue; }
    const clean = spec(v[key], ctx);
    if (clean === undefined) { if (required.includes(key)) return undefined; continue; }
    out[key] = clean;
  }
  return out;
}, { fields });
// Plain data of any shape, held to a depth, a count and a text length: for the leaves whose inner shape is the builder's own and changes with it (a step's fields, a
// task tag). Keys are short names and never a prototype's; a function or any other object cannot occur in what JSON.parse made, but a value of a type that is not data is left out.
const plain = ({ depth = 4, items = 400, keys = 40, text = 200_000 } = {}) => {
  const walk = (v, ctx, left) => {
    budget(ctx);
    if (v === null || typeof v === 'boolean') return v;
    if (typeof v === 'number') return Number.isFinite(v) ? v : undefined;
    if (typeof v === 'string') return v.length > text ? v.slice(0, text) : v;
    if (left <= 0) return undefined;
    if (Array.isArray(v)) return v.slice(0, items).map((x) => walk(x, ctx, left - 1)).filter((x) => x !== undefined);
    if (typeof v === 'object') {
      const out = {};
      let kept = 0;
      for (const key of Object.keys(v)) {
        if (kept >= keys) break;
        if (FORBIDDEN_KEYS.has(key) || !KEY_RE.test(key)) continue;
        const clean = walk(v[key], ctx, left - 1);
        if (clean !== undefined) { out[key] = clean; kept += 1; }
      }
      return out;
    }
    return undefined;
  };
  return (v, ctx) => walk(v, ctx, depth);
};

// ---------------------------------------------------------------------------------------------------------- the shapes

const machine = obj({ id: pattern(MACHINE_ID_RE, 16), label: str(40), tier: oneOf(['private', 'shared']) }, ['id', 'tier']);

// `caps` names what this node's lane can do beyond the list: send, upload, files, view, kept, permissions, asks, hidden, closed, find, steps (the output of a conversation's tool steps), focus (its list says where its Herdr is), dialogs (the questions and plans its sessions wait on, read apart from the permission prompts). A node that does not list one
// is older than the one asking: that action is refused with "copy it again" before anything is sent (for focus, the page says so in its follow line).
const CAPS = ['send', 'upload', 'files', 'view', 'kept', 'permissions', 'asks', 'hidden', 'closed', 'find', 'steps', 'focus', 'dialogs'];
const hello = obj({
  api: int(0, 1000), machine, commit: nullable(pattern(/^[0-9a-f]{7,64}$/, 64)), started: time, now: time, token: pattern(/^[0-9a-f]{64}$/, 64),
  caps: arr(oneOf(CAPS), 20),
}, ['api', 'machine', 'token']);

// A pane as the page's index entry names it: what a person sees of an agent running the session.
const pane = obj({ label: str(120), title: str(200), herdr: str(80), pane: str(80), status: str(24), live: bool });

// The lines of one conversation's answer sheet, as its index entry holds them (build_questionnaire.list_entry): when it was asked, how many cards are open, its title.
const sheetLine = obj({ at: nullable(time), open: int(0, 10000), title: str(200) }, ['open']);
const sheetMeta = obj({ stamp: pattern(/^[0-9a-f]{8,64}$/, 64), list: arr(sheetLine, MAX_SHEET_LINES, { into: 'sheets' }) }, ['stamp', 'list']);

// One session of the peer's list (the lite index entry's own fields, plus the object's size). `stamp` names the object's bytes: it is what the cache keys on.
const entry = obj({
  id: pattern(SESSION_ID_RE, 36), ids: arr(pattern(SESSION_ID_RE, 36), MAX_IDS), home: str(64), where: str(512), file: str(1024),
  last: nullable(time), order: nullable(time), turns: int(0, 1e7), needs: int(0, 1e7), reopened: bool, agent: str(16),
  stamp: pattern(/^[0-9a-f]{8,64}$/, 64), bytes: int(0, MAX_ANSWER_BYTES), pane: nullable(pane), sheet: sheetMeta,
  // What it runs on, for the message bar's chip: the account (a config folder's shown path), model and effort, the tokens of context in use, the percentage Claude's status
  // line gives them (or a Codex model's window), and how many times it was rolled over and summarised.
  runs_on: obj({ folder: str(200), model: str(120), effort: str(16), tokens: int(0, 1e9), percent: int(0, 999), window: int(0, 1e9), rolls: int(0, 1e6), summaries: int(0, 1e6) }),
}, ['id', 'stamp']);

// The revisions of what this node keeps for its own sessions (pins, stars, pinned folders, hidden messages, permission asks; null when permission asks are off there): a change on the far machine changes the
// list's rev too, so a change reaches the near page as a list change does.
const kept = obj({ pins: int(0, 1e12), stars: int(0, 1e12), folderpins: int(0, 1e12), hidden: int(0, 1e12), permissions: nullable(int(0, 1e12)) });
// The pane that machine's Herdr has focused, for a page that follows it: `seq` moves with each change of focus, `session_id` is null for a pane that runs no agent.
const focus = obj({ seq: int(0, 1e12), session_id: nullable(pattern(SESSION_ID_RE, 36)), label: str(120), readable: bool }, ['seq', 'session_id']);
// A pane that closed on that machine, offered to be opened again (build_prototype.closed_panes): its session, what the pane was called and when its log last changed.
const MAX_CLOSED = 40;
const closedPane = obj({ id: pattern(SESSION_ID_RE, 36), label: str(120), title: str(200), at: time }, ['id']);

const sessionList = obj({
  api: int(0, 1000), machine, as_of: time, rev: pattern(/^[0-9a-f]{8,64}$/, 64), sessions: arr(entry, MAX_SESSIONS, { into: 'sessions' }), kept, closed: arr(closedPane, MAX_CLOSED, { into: 'closed' }), focus,
}, ['api', 'machine', 'rev', 'sessions']);

// One step of a turn's tool use (tool_steps.make_step). The builder names its fields with one letter and every value is a string, a count or a flag: k the kind, n the tool's name, s the
// one line it shows, at its time, o the notes before it, c the command, p the path, h "hidden" (the step touched something secret and keeps no diff), a and r the lines added and removed,
// d the diff, x "cut", f "failed", t the tail of the error, l and z the output's size.
const step = obj({
  k: str(32), n: str(120), s: str(2000), at: time, o: int(0, 1e6), c: str(40000), p: str(4096), h: int(0, 1e6), a: int(0, 1e9), r: int(0, 1e9), d: str(1_000_000), x: int(0, 1e6),
  f: int(0, 1e6), t: str(200_000), l: int(0, 1e12), z: int(0, 1e12),
});

const tag = (v, ctx) => arr(str(80), 2)(v, ctx);

// A card's key (`A1`), as the answer line types it.
const CARD_KEY_RE = /^[A-Za-z][A-Za-z0-9_-]{0,15}$/;
const cardKey = (v, ctx) => { const key = pattern(CARD_KEY_RE, 16)(v, ctx); return FORBIDDEN_KEYS.has(key) ? undefined : key; };
// An object whose listed fields are always there afterwards, empty when the far node left one out or sent another type: the pages call .length, .filter and .replace on them.
const filled = (spec, empty) => (v, ctx) => {
  const out = spec(v, ctx);
  if (out === undefined) return undefined;
  for (const [key, make] of Object.entries(empty)) if (!Object.hasOwn(out, key)) out[key] = make();
  return out;
};
const none = () => [];
const keys = (max = MAX_CARDS) => arr(cardKey, max, { into: 'cards' });

// The cards a reply asks, as the reply's ask box lists them (build_prototype.sheet_cards), and the typed ask record a turn carries, cut to what the reader page reads of it.
const replyCard = obj({ key: cardKey, q: str(300), rec: str(200) }, ['key', 'q']);
const turnTyped = filled(obj({ id: str(120), sha: str(64), state: str(32), home: str(64), writer: obj({ session: str(16) }), open: keys(), chat: keys() }, ['id', 'state']), { open: none, chat: none });

// One turn. The first group is what the page reads of every turn; the second what it reads of a turn with a reply that asks, a wake-up or a task tag.
const exchange = obj({
  source: str(32), kind: str(32), label: str(200), input: str(MAX_TEXT), at: nullable(time), absorbed: bool, uid: pattern(/^[0-9A-Za-z_-]{1,64}$/, 64), tools: int(0, 1e7), texts: int(0, 1e7),
  reply: str(MAX_TEXT), reply_at: nullable(time), reply_words: int(0, 1e8), narration: arr(str(MAX_TEXT), 500), narration_words: int(0, 1e8),
  steps: arr(step, MAX_STEPS, { into: 'steps' }), verdict: str(40), folded: bool, answered_below: bool, answered_at: nullable(time),
  asks: arr(str(8000), 200), ask_lines: arr(int(0, 1e7), 200), ask_state: str(32), reminder_lines: arr(int(0, 1e7), 200),   // the asked lines' text, and the numbers of the lines of the reply that ask or remind
  notices: arr(obj({ label: str(200), signal_task: nullable(str(80)) }), 200), signal_task: nullable(str(80)), from_session: str(80),
  delivered: arr(str(MAX_TEXT), 50), repeat: bool, undelivered: bool, compacted_away: bool,
  documents: arr(pattern(DOC_ID_RE, 10), 500), input_documents: arr(pattern(DOC_ID_RE, 10), 500),
  tags: arr(tag, 8), tag_sides: arr(str(8), 8), tag_row: str(16), mk: str(16), key_links: plain({ depth: 3, items: 200, keys: 200, text: 200 }),
  sheet: pattern(/^[0-9a-f]{8}:\d{1,12}$/, 24), sheet_cards: arr(replyCard, 8, { into: 'cards' }), sheet_count: int(0, 10000), typed: turnTyped, settled_by: oneOf(['chat', 'record']), quiet_by: str(40),
});

// A file a conversation names, as the lite page's object lists it (build_prototype.lite_document): without its text. `kind` is what the name says (md when it has none), `lazy` a Markdown
// file whose text is asked for when it is opened, `size` and the note fields (`why`, `limit`, `label`, `lang`) what the folder listing gives a file that is not shown whole.
const KIND_RE = /^[a-z]{2,12}$/;
const docMeta = obj({
  id: pattern(DOC_ID_RE, 10), name: str(255), path: str(2048), dir: str(2048), mention: str(255), mtime: time, kind: pattern(KIND_RE, 12), size: int(0, 1e12), lazy: bool, more: int(0, 1e6),
  lang: str(40), label: str(80), why: pattern(KIND_RE, 12), limit: int(0, 1e12),
}, ['id', 'name', 'path', 'dir']);
const MAX_DOCS = 3000;
// The conversation's files by id: an entry is kept when its key is an id and its own `id` is that key.
const docMap = (v, ctx) => {
  budget(ctx);
  if (!v || typeof v !== 'object' || Array.isArray(v)) return undefined;
  const out = {};
  let kept = 0;
  for (const key of Object.keys(v)) {
    if (!DOC_ID_RE.test(key)) { ctx.dropped.documents = (ctx.dropped.documents || 0) + 1; continue; }
    const clean = kept < MAX_DOCS ? docMeta(v[key], ctx) : undefined;
    if (!clean || clean.id !== key) { ctx.dropped.documents = (ctx.dropped.documents || 0) + 1; continue; }
    out[key] = clean; kept += 1;
  }
  return out;
};

// A leader's conversation (a run in a Firstmate home) carries its record (build_prototype.leader_info; `more`, the files a task folder left out, from build_cache). A task id is the board's
// (board/collect.py TASK_ID); a record may hold only `more`.
const TASK_ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$/;
const MAX_TASKS = 10000;
const task = obj({ title: str(200), state: str(40), more: int(0, 1e6) });
const taskMap = (v, ctx) => {
  budget(ctx);
  if (!v || typeof v !== 'object' || Array.isArray(v)) return undefined;
  const out = {};
  let kept = 0;
  for (const key of Object.keys(v)) {
    const clean = kept < MAX_TASKS && TASK_ID_RE.test(key) && !FORBIDDEN_KEYS.has(key) ? task(v[key], ctx) : undefined;
    if (!clean) { ctx.dropped.tasks = (ctx.dropped.tasks || 0) + 1; continue; }
    out[key] = clean; kept += 1;
  }
  return out;
};
const leader = obj({ dir: str(2048), tasks: taskMap }, ['dir']);

// A conversation's object. `exchanges` is required; every other top-level field is one the index entry (shaped above) already gives, so it is left out here.
const conversation = obj({
  home: str(64), id: pattern(SESSION_ID_RE, 36), ids: arr(pattern(SESSION_ID_RE, 36), MAX_IDS), file: str(1024), where: str(512), agent: str(16),
  exchanges: arr(exchange, MAX_EXCHANGES, { into: 'exchanges' }), documents: docMap, leader,
}, ['id', 'exchanges']);

// ---------------------------------------------------------------------------------------------------------- the answer sheet (live/a/<id>.json)
// What build_questionnaire makes and prototype/questionnaire.html reads: the reply's questionnaires, each with its cards, and a typed ask's record beside them. No `session` (the near
// node sets it), no `pane` and nothing that would say where an answer goes. `log` and a choice's value go into the text that is typed and copied, so they hold no control character.
const oneLine = (max) => (v, ctx) => { const s = str(max)(v, ctx); return s === undefined ? undefined : s.replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, ' '); };
// { key: value } by card key: what was already answered.
const byKey = (spec) => (v, ctx) => {
  budget(ctx);
  if (!v || typeof v !== 'object' || Array.isArray(v)) return undefined;
  const out = {};
  for (const key of Object.keys(v).slice(0, MAX_CARDS)) {
    if (!CARD_KEY_RE.test(key) || FORBIDDEN_KEYS.has(key)) continue;
    const clean = spec(v[key], ctx);
    if (clean !== undefined) out[key] = clean;
  }
  return out;
};
// A choice's value goes into the line that is typed and copied: one line.
const option = obj({ value: oneLine(400), note: str(2000), recommended: bool }, ['value']);
const gate = obj({ task: str(120), mode: str(16), state: oneOf(['open', 'stale', 'closed', 'unknown']), reason: str(2000), closed: bool }, ['state']);
const chatAnswer = obj({ value: oneLine(400), at: nullable(time) }, ['value']);
const card = filled(obj({
  key: cardKey, question: str(8000), depends: str(400), recommended: str(8000), options: arr(option, 30, { into: 'options' }), group: int(0, 100),
  typed: obj({ state: str(32), gate, chat: chatAnswer }),
}, ['key', 'question']), { options: none, depends: () => '', recommended: () => '' });
const resolvedCard = filled(obj({ key: cardKey, submitted: str(4000), decision: str(8000), state: str(200) }, ['key']), { submitted: () => '', decision: () => '' });
const typedRecord = filled(obj({
  id: str(120), state: str(32), title: str(400), kind: str(32), sha: str(64), created_at: nullable(time), home: str(64), reason: str(2000),
  checks: obj({ linked: bool, unmodified: bool, writer: bool }),
  writer: obj({ role: str(40), session: str(16), task: str(120), captain_driven: bool }),
  open: keys(), answered: keys(), chat: keys(), lag: keys(),
  closed: arr(obj({ key: cardKey, state: str(32) }, ['key', 'state']), MAX_CARDS, { into: 'cards' }),
}, ['id', 'state']), { open: none, answered: none, chat: none, lag: none, closed: none, sha: () => '' });
const questionnaireFields = filled(obj({
  title: str(400), intro: str(MAX_TEXT), reply: str(MAX_TEXT), reply_line: str(4000), at: nullable(time),
  cards: arr(card, MAX_CARDS, { into: 'cards' }),
  groups: arr(obj({ label: str(16), title: str(400), text: str(MAX_TEXT) }, ['label']), 26, { into: 'cards' }),
  resolved: arr(resolvedCard, MAX_CARDS, { into: 'cards' }), locked: arr(obj({ key: cardKey, text: str(4000) }, ['key', 'text']), MAX_CARDS, { into: 'cards' }),
  corrections: keys(), left_out: keys(), typed: typedRecord,
  sent: byKey(str(4000)), sent_at: nullable(time), from_session: pattern(SESSION_ID_RE, 36), log: oneLine(1024), compacted_away: bool,
}, ['cards', 'reply']), { title: () => '', intro: () => '', resolved: none, locked: none, corrections: none, left_out: none, sent: () => ({}) });
// A card's `group` is an index into the sheet's own groups, which the page reads a heading from: one that points nowhere is dropped.
const questionnaire = (v, ctx) => {
  const out = questionnaireFields(v, ctx);
  if (out) for (const c of out.cards) if (c.group !== undefined && !(out.groups && out.groups[c.group])) delete c.group;
  return out;
};
const sheet = obj({ questionnaires: arr(questionnaire, MAX_QUESTIONNAIRES, { into: 'questionnaires' }) }, ['questionnaires']);

// Keys the builder writes into a turn that this node leaves out on purpose (not allowed above), and why. setup/node/peershape-drift.test.js holds the builder to it.
const INERT = {
  events: 'the builder\'s working list, not read by the page',
  rule: 'why the builder judged a verdict, not read by the page',
  typed_lines: 'the builder\'s typed-ask lines, not read by the page',
  touched: 'files the turn touched: the builder turns them into `documents` before it writes a turn',
};

// ---------------------------------------------------------------------------------------------------------- the answers to what a node is asked to do (S3)
// Every action forwarded to another machine (peerlane.js `do/<op>` and `read/<name>`) is answered in a shape of its own, rebuilt here like the list is: the page is given only these fields,
// each of the type named, and nothing the far node adds. What a far node's own error says is kept as one sentence of text and a code of letters.

const ERROR_CODE_RE = /^[a-z][a-z0-9_]{0,39}$/;
const answerError = obj({ code: pattern(ERROR_CODE_RE, 40), message: str(500) }, ['message']);
const UPLOAD_NAME_RE = /^[0-9a-f]{32}\.(?:png|jpg|gif|webp)$/;
const kindOf = pattern(KIND_RE, 12);

// `delivery` is what the far session's log showed of the message (sendconfirm.js). The screen kept with a lost one stays in the far node's log: the page does not draw it.
const delivery = obj({ state: oneOf(['delivered', 'queued', 'answered_dialog', 'not_delivered']) }, ['state']);
const sendResult = obj({ label: str(120), herdr: str(80), status: str(24), text: str(20000), already: bool, joined: bool, at: time, delivery });
const uploadResult = obj({ id: pattern(UPLOAD_NAME_RE, 40), bytes: int(0, 1e9), type: str(40), converted: oneOf(['heic']) }, ['id']);
const dirListing = obj({
  path: str(2048), shown: str(2048), name: str(512), parent: nullable(str(2048)), parent_name: nullable(str(512)), truncated: bool,
  entries: arr(obj({ name: str(255), kind: kindOf, size: int(0, 1e13), mtime: time }, ['name', 'kind']), 400, { into: 'entries' }),
}, ['path', 'entries']);
const dirOpened = obj({
  id: pattern(DOC_ID_RE, 10), name: str(255), path: str(2048), dir: str(2048), size: int(0, 1e13), mtime: time, kind: kindOf, lang: str(40), label: str(80), why: kindOf, limit: int(0, 1e13),
}, ['id', 'name', 'path', 'dir']);
const textOpened = obj({ name: str(255), size: int(0, 1e13), mtime: time, kind: kindOf, lang: str(40), label: str(80), why: kindOf, limit: int(0, 1e13), text: str(2 * 1024 * 1024 + 16) }, ['name']);
const mdOpened = obj({ text: str(1024 * 1024), name: str(255), size: int(0, 1e13), mtime: time }, ['text', 'name']);
const viewOpened = obj({ url: str(2400), name: str(255), size: int(0, 1e13), mtime: time }, ['url', 'name']);
const foundFiles = obj({
  path: str(2048), shown: str(2048), name: str(512), q: str(200), truncated: bool, partial: bool,
  results: arr(obj({ name: str(255), kind: kindOf, path: str(2048), where: str(2048) }, ['name', 'path']), 400, { into: 'results' }),
}, ['path', 'results']);

const CONV_KEY_RE = /^[0-9A-Za-z_-]{1,64}$/;
const PART_KEY_RE = /^[0-9A-Za-z_-]{8,80}:(?:in|reply)$/;   // one message or reply: its turn's id and which part
const pinsList = obj({
  rev: int(0, 1e12),
  pins: arr(obj({ key: pattern(PART_KEY_RE, 100), conv: pattern(CONV_KEY_RE, 64), at: time, pinned: time, description: str(80) }, ['key', 'conv', 'at', 'pinned']), 1000, { into: 'pins' }),
}, ['rev', 'pins']);
const hiddenList = obj({
  rev: int(0, 1e12),
  hidden: arr(obj({ key: pattern(PART_KEY_RE, 100), conv: pattern(CONV_KEY_RE, 64), at: time, hidden: time }, ['key', 'conv', 'at', 'hidden']), 5000, { into: 'hidden' }),
}, ['rev', 'hidden']);
const starsList = obj({
  rev: int(0, 1e12),
  stars: arr(obj({ conv: pattern(CONV_KEY_RE, 64), starred: time }, ['conv', 'starred']), 200, { into: 'stars' }),
}, ['rev', 'stars']);
const folderPinsList = obj({
  rev: int(0, 1e12),
  pins: arr(obj({ path: str(2048), name: str(512), shown: str(2048), pinned: millis, state: oneOf(['ok', 'gone', 'blocked', 'slow']) }, ['path']), 200, { into: 'pins' }),
  added: obj({ path: str(2048) }), removed: obj({ path: str(2048) }),
}, ['rev', 'pins']);

// What a permission ask, a question or a plan says of itself and of its end, beside what was asked.
const askKind = { kind: oneOf(['permission', 'question', 'plan']), by: nullable(oneOf(['computer', 'phone'])), taken: nullable(bool) };
const permissionList = obj({
  rev: int(0, 1e12), enabled: bool,
  asks: arr(obj({
    ...askKind, id: pattern(/^p[0-9a-f]{12}$/, 13), session: pattern(SESSION_ID_RE, 36), tool: str(200), input: plain({ depth: 6, items: 400, keys: 100, text: 210_000 }), cwd: str(1024), mode: str(32),
    at: nullable(time), state: pattern(/^[a-z]{2,16}$/, 16), digest: pattern(/^[0-9a-f]{24}$/, 24), answered_at: nullable(time), ended_at: nullable(time), suggestions: arr(str(500), 8),
  }, ['id', 'session', 'tool', 'state', 'digest', 'at']), 50, { into: 'asks' }),
}, ['rev', 'asks']);
const permissionAnswered = obj({
  ask: obj({ ...askKind, id: pattern(/^p[0-9a-f]{12}$/, 13), session: pattern(SESSION_ID_RE, 36), tool: str(80), state: pattern(/^[a-z]{2,16}$/, 16), digest: pattern(/^[0-9a-f]{24}$/, 24), answered_at: nullable(time), ended_at: nullable(time) }, ['id', 'state']),
}, ['ask']);
const openAsks = obj({
  generated_at: str(40), as_of: nullable(str(40)),
  asks: arr(obj({ pane_id: str(40), herdr: str(80), session: pattern(SESSION_ID_RE, 36), message: nullable(str(80)), lines: arr(str(500), 6), at: str(40), tags: arr(str(120), 8), older: bool }, ['pane_id', 'session']), 500, { into: 'asks' }),
}, ['asks']);

// The matches of a search of the far node's own conversations (peerfind.js): where each is, and the words around it.
const foundMessages = obj({
  searched: int(0, 1e7), total: int(0, 1e7), partial: bool, more: bool,
  hits: arr(obj({
    conv: pattern(SESSION_ID_RE, 36), key: pattern(/^[0-9A-Za-z_-]{1,64}:(?:in|reply|notes|steps)$/, 80), who: oneOf(['you', 'firstmate', 'peer', 'reply', 'notes', 'steps']), label: str(200),
    at: nullable(time), needs: bool, folded: bool, count: int(0, 1e7), pieces: arr(obj({ text: str(400), hit: bool }, ['text']), 80, { into: 'pieces' }), before: bool, after: bool,
  }, ['conv', 'key', 'who', 'pieces']), 100, { into: 'hits' }),
}, ['hits']);

// Reopen or close: the build stamp of the far node's page, which this node does not use.
const listChanged = obj({ stamp: nullable(time) });

// The output text of one conversation's tool steps (out/steps/<id>.json, which the far node's own build writes apart from the turns): text by the step's key, "<turn id>:<n>" (tool_steps.step_key).
// The builder keeps at most OUTPUT_CHARS (1,500) of one; the cap here only holds a node that sends more. An entry with another key or a value that is no text is left out.
const STEP_KEY_RE = /^[0-9A-Za-z_-]{1,64}:\d{1,4}$/;
const MAX_OUTPUTS = 200_000;
const outputMap = (v, ctx) => {
  budget(ctx);
  if (!v || typeof v !== 'object' || Array.isArray(v)) return undefined;
  const out = {};
  let kept = 0;
  for (const key of Object.keys(v)) {
    const clean = kept < MAX_OUTPUTS && STEP_KEY_RE.test(key) ? text(v[key], ctx) : undefined;
    if (clean === undefined) { ctx.dropped.outputs = (ctx.dropped.outputs || 0) + 1; continue; }
    out[key] = clean; kept += 1;
  }
  return out;
};
const text = str(20_000);
const stepOutputs = obj({ outputs: outputMap }, ['outputs']);

const ANSWERS = {
  send: [sendResult, 'the answer to a Send'], upload: [uploadResult, 'the answer to a photo'], 'dir-list': [dirListing, 'the folder\'s listing'], 'dir-open': [dirOpened, 'the file chosen'],
  'dir-find': [foundFiles, 'the search\'s answer'], 'text-open': [textOpened, 'the file\'s text'], 'md-open': [mdOpened, 'the file\'s text'], 'html-open': [viewOpened, 'the view of a file'],
  'image-open': [viewOpened, 'the view of a picture'], pins: [pinsList, 'the pinned messages'], stars: [starsList, 'the starred sessions'], 'folder-pins': [folderPinsList, 'the pinned folders'],
  hidden: [hiddenList, 'the hidden messages'],
  find: [foundMessages, 'the matches'],
  reopen: [listChanged, 'the answer to a reopen'], close: [listChanged, 'the answer to a close'],
  permissions: [permissionList, 'the permission asks'], dialogs: [permissionList, 'the questions and plans'], 'permission-answer': [permissionAnswered, 'the answer to a permission ask'], asks: [openAsks, 'the open asks'],
  steps: [stepOutputs, 'the output of the tool steps'],
};

// What a phone on the asking node asks for is named apart, "phone-" and the plain name: the far node runs it under its own phone scope (api.js). The answer has the plain one's shape. A node
// that does not know the name refuses it, so an older one never runs a phone's request under the wider scope, as it would if it ignored a field of the body.
const PHONE_OPS = ['dir-list', 'dir-open', 'dir-find', 'text-open', 'md-open', 'html-open', 'image-open', 'folder-pins'];
for (const name of PHONE_OPS) ANSWERS['phone-' + name] = ANSWERS[name];

// Which capability (hello's `caps`) each action and reading needs.
const OP_CAPS = { send: 'send', upload: 'upload', 'dir-list': 'files', 'dir-open': 'files', 'dir-find': 'files', 'text-open': 'files', 'md-open': 'files', 'html-open': 'files', 'image-open': 'files',
  pins: 'kept', stars: 'kept', 'folder-pins': 'kept', hidden: 'hidden', 'permission-answer': 'permissions',
  reopen: 'closed', close: 'closed', steps: 'steps', find: 'find' };
const READ_CAPS = { asks: 'asks', permissions: 'permissions', dialogs: 'dialogs', pins: 'kept', stars: 'kept', 'folder-pins': 'kept', hidden: 'hidden', 'phone-folder-pins': 'kept' };
for (const name of PHONE_OPS) OP_CAPS['phone-' + name] = OP_CAPS[name];

function shapeAnswer(name, raw) {
  const found = ANSWERS[name];
  if (!found) throw new ShapeError('no answer of that name');
  return run(found[0], raw, found[1]);
}

// What a far node's refusal says: a code of letters and one sentence of plain text (control characters taken out), whatever else it sent.
function shapeError(raw) {
  try {
    const { value } = run(answerError, raw, 'the refusal');
    return { code: value.code || 'refused', message: value.message.replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, ' ').trim() || 'That machine refused the request.' };
  } catch { return { code: 'refused', message: 'That machine refused the request.' }; }
}

// ---------------------------------------------------------------------------------------------------------- entry points

function run(spec, raw, what) {
  const ctx = { nodes: 0, dropped: {} };
  const value = spec(raw, ctx);
  if (value === undefined) throw new ShapeError(`${what} is not the shape a node answers`);
  const dropped = Object.values(ctx.dropped).reduce((a, b) => a + b, 0);
  return { value, dropped, detail: ctx.dropped };
}

const shapeHello = (raw) => run(hello, raw, 'the hello');
const shapeList = (raw) => run(sessionList, raw, 'the session list');
const shapeSheet = (raw) => run(sheet, raw, 'the answer sheet');
function shapeConversation(raw, { id } = {}) {
  const result = run(conversation, raw, 'the conversation');
  if (id && result.value.id !== id) throw new ShapeError('the conversation is not the one asked for');
  return result;
}

module.exports = {
  PEER_API, ShapeError, shapeHello, shapeList, shapeConversation, shapeSheet, shapeAnswer, shapeError, INERT, CAPS, DOC_ID_RE, OP_CAPS, READ_CAPS,
  MAX_ANSWER_BYTES, MAX_LIST_BYTES, MAX_HELLO_BYTES, MAX_SESSIONS, MAX_CLOSED, MAX_EXCHANGES, SESSION_ID_RE, MACHINE_ID_RE,
  // for the tests and the serving side
  specs: { hello, list: sessionList, entry, conversation, exchange, step, pane, machine, docMeta, leader, task },
  exchangeKeys: () => Object.keys(exchange.fields || {}),
};
