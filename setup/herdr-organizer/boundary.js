'use strict';

// The boundary an answer from another machine crosses before the organizer page may draw it (S4 of the multi-machine plan; spec section 5.6).
//
// A machine shared with other people can return anything: its administrators control every byte its node sends. The owner's own node
// therefore rebuilds each answer from a fixed shape and never hands the original object on:
//   - the body is parsed once and copied: only plain JSON data comes out, with `__proto__`, `constructor` and `prototype` keys dropped;
//   - depth, node count, array length, key count and string length are capped, and an answer over a cap is refused whole, not cut short;
//   - for each action only the top-level fields the action is known to return are kept, each of its type; a field of another type refuses the answer, and any
//     other field is dropped (and counted);
//   - an error answer keeps a short code, a short message and a small details value, nothing else.
// What is left is text an attacker can influence, which the page already escapes wherever it draws a transcript, a tab name or a path (and the page's script
// policy, page-policy.js, stops a script from running even if one escape were missed). The shapes below are the top-level fields the adapter returns; a test
// runs the actions a stand-in machine can answer against the real adapter and fails when one of their fields is missing here, and fails when a forwarded action
// has no shape at all. The shapes of the other actions were checked by hand against the adapter's return statements, so a field added to one of those is
// dropped (and counted) until it is listed here. The two account-switch actions never cross: they answer for this machine only, the API refuses them for another
// machine before anything is sent, and so they have no shape here.

const commandText = require('./command-text');

const MAX_BYTES = 6 * 1024 * 1024;
const MAX_DEPTH = 16;
const MAX_NODES = 300000;
const MAX_ITEMS = 10000;
const MAX_KEYS = 400;
const MAX_STRING = 256 * 1024;
const MAX_KEY = 200;
const MAX_MESSAGE = 400;
const MAX_DETAILS_BYTES = 20 * 1024;
const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
const ERROR_STATUSES = new Set([400, 401, 403, 404, 405, 409, 413, 415, 422, 429, 500, 501, 502, 503, 504]);

class BoundaryError extends Error {
  constructor(message) { super(message); this.name = 'BoundaryError'; }
}

// A copy of `value` that is plain JSON data within the caps, or a BoundaryError.
function clean(value, budget = { nodes: 0 }, depth = 0) {
  if (depth > MAX_DEPTH) throw new BoundaryError('The answer is nested deeper than the page accepts.');
  if (++budget.nodes > MAX_NODES) throw new BoundaryError('The answer holds more values than the page accepts.');
  if (value === null || typeof value === 'boolean') return value;
  if (typeof value === 'number') return Number.isFinite(value) ? value : null;
  if (typeof value === 'string') {
    if (value.length > MAX_STRING) throw new BoundaryError('The answer holds a text longer than the page accepts.');
    return value.includes('\u0000') ? value.replace(/\u0000/g, '') : value;
  }
  if (Array.isArray(value)) {
    if (value.length > MAX_ITEMS) throw new BoundaryError('The answer holds a list longer than the page accepts.');
    return value.map((item) => clean(item, budget, depth + 1));
  }
  if (typeof value === 'object') {
    const keys = Object.keys(value);
    if (keys.length > MAX_KEYS) throw new BoundaryError('The answer holds an object with more fields than the page accepts.');
    const out = {};
    for (const key of keys) {
      if (FORBIDDEN_KEYS.has(key) || key.length > MAX_KEY) continue;
      out[key] = clean(value[key], budget, depth + 1);
    }
    return out;
  }
  // undefined, a function or a symbol cannot come out of JSON.parse.
  return null;
}

// What each action's answer may carry at the top level: a field name and its type. 'any' leaves the type to the page.
const S = 'string';
const N = 'number';
const B = 'boolean';
const A = 'array';
const O = 'object';
const SHAPES = {
  hello: { keys: { machine: O, api_version: N, commit: S, tool: S } },
  sessions: { list: true },
  snapshot: { keys: { session: S, refreshed_at: S } },
  'snapshot-data': { keys: { version: N, generated_at: S, herdr_session: S, workspaces: A, archives: A, batches: A, boot_time: S, organizer_command: S } },
  bundles: { keys: { generated_at: S, boot_time: S, bundles: A } },
  'context-gauge': { keys: { thresholds: O, rows: A } },
  'archive-context': { keys: { rows: A } },
  'plan-usage': { keys: { accounts: A, read_at: S } },
  'codex-credits': { keys: { week: O, month: O, usd_per_credit: N, month_limit: N, models: A, data_through: S, read_at: S } },
  'rollover-state': { keys: { read_only: B, platform_supported: B, homes: A, unregistered_homes: N } },
  'rollover-preview': { keys: { home: S, label: S, kind: S, results: A, eligible: N } },
  'leader-space': { keys: { workspace: S, rows: A, unexpected: A } },
  'handoff-command': { keys: { text: S, other_text: S, ready: A, skipped: A, command: S } },
  'handoff-restart-command': { keys: { ready: A, skipped: A, command: S } },
  'focus-tab': { keys: { herdr_session: S, tab_id: S } },
  'reconcile-preview': { keys: { bundle_id: S, generated_at: S, sessions: A, totals: O, commands: O } },
  'cleanup-preview': { keys: { session: S, generated_at: S, workspaces: A, totals: O, commands: O } },
  'archive-all-preview': { keys: { session: S, generated_at: S, to_archive: A, skipped: A, totals: O, commands: O } },
  verify: { keys: { session: S, generated_at: S, rows: A, summary: O } },
  preflight: { keys: { sessions: A, ready_to_seal: B, acknowledged: O, generated_at: S, failures: A } },
  'share-report': { keys: { markdown: S, filename: S, labels_included: B, excluded: A, leak_scan: S } },
  'verify-apply': { keys: { session: S, written: N, skipped: N, initially_verified: N, applied_at: S } },
  'save-manual-identity': { keys: { session: S, pane_id: S, client: S, masked_id: S, folder_confirmed: S, saved_at: S } },
  'seal-bundle': { keys: { sealed: B, bundle_id: S, session_count: N, sealed_at: S } },
  'rollover-arm': { keys: { home: S, label: S, file: S, created: B, ids: N } },
  'rollover-stop': { keys: { homes: A, unregistered_homes: N } },
  'rollover-undo': { keys: { home: S, label: S, file: S, removed: B } },
  'rollover-primary-prepare': { keys: { home: S, label: S, ok: B, checklist: A, challenge: S, expires_in_s: N } },
  'rollover-primary-arm': { keys: { home: S, label: S, file: S, created: B } },
};

const typeOf = (value) => (Array.isArray(value) ? A : typeof value);

// The fields whose text a person may copy into a terminal. They are accepted only in the shapes command-text.js names (the organizer tool run by python3 and
// plain words, the fixed handoff line): a field in any other shape refuses the whole answer, so text a hostile machine wrote can never reach a copy button.
// The share report's file name is checked the same way: the page saves a download under it, so it must be the name the adapter makes and no other.
const SHARE_FILENAME = /^herdr-restart-readiness-[0-9TZ]{1,32}\.md$/;
function checkCommands(action, data) {
  const bad = (field) => { throw new BoundaryError(`The machine sent a ${field} that is not one of the commands this organizer builds.`); };
  if (action === 'share-report' && !SHARE_FILENAME.test(data.filename)) bad('file name');
  if (action === 'snapshot-data' && data.organizer_command !== undefined && data.organizer_command !== null && !commandText.isOrganizerPrefix(data.organizer_command)) bad('organizer_command');
  if (action === 'handoff-command' && data.command !== undefined) {
    if (!commandText.isHandoffLines(data.command)) bad('command');
    if ((data.text !== undefined && data.text !== commandText.HANDOFF_REQUEST) || (data.other_text !== undefined && data.other_text !== commandText.HANDOFF_REQUEST_OTHER)) bad('handoff text');
  }
  if (action === 'handoff-restart-command' && data.command !== undefined && !commandText.isToolLines(data.command)) bad('command');
  if (['cleanup-preview', 'archive-all-preview', 'reconcile-preview'].includes(action) && data.commands !== undefined && data.commands !== null) {
    for (const [name, value] of Object.entries(data.commands)) if (value !== null && !commandText.isPreviewCommand(value)) bad(`commands.${name.slice(0, 40)}`);
  }
}

// The answer's `data`, rebuilt for `action`. Returns { data, dropped } (dropped: how many top-level fields were left out) or throws a BoundaryError.
function shapeData(action, data) {
  const shape = Object.hasOwn(SHAPES, action) ? SHAPES[action] : null;
  if (!shape) throw new BoundaryError('The machine answered an action this page does not know.');
  const copy = clean(data);
  if (shape.list) {
    if (!Array.isArray(copy)) throw new BoundaryError('The machine answered with something other than a list.');
    return { data: guardText(copy), dropped: 0 };
  }
  if (!copy || typeof copy !== 'object' || Array.isArray(copy)) throw new BoundaryError('The machine answered with something other than an object.');
  const out = {};
  let dropped = 0;
  for (const [key, value] of Object.entries(copy)) {
    if (!Object.hasOwn(shape.keys, key)) { dropped += 1; continue; }
    if (value !== null && typeOf(value) !== shape.keys[key]) throw new BoundaryError(`The machine answered "${key}" as ${typeOf(value)}, not ${shape.keys[key]}.`);
    out[key] = value;
  }
  checkCommands(action, out);
  checkNested(action, out);
  return { data: guardText(out), dropped };
}

// The last layer for text the page draws. The page escapes what it knows to be text, but it draws many fields raw because on the owner's own machine they are
// numbers or plain ids, and nothing stops a machine from sending markup in one of them (a pane count that is a string holding a copy button would put a command
// of its choosing on the owner's clipboard). So no text that crosses back can hold the characters that make markup or break out of an attribute: `<`, `>` and
// `"` come out as the look-alike quotes and brackets, in every field but the ones that are commands or a report, which have their own checks above (shapes) and
// are put in an attribute escaped. A field the page counts with must be a number: a `*_count` of another type, or an agent status that is not a count, refuses
// the answer like any other field of the wrong type.
const LOOK_ALIKE = { '<': '\u2039', '>': '\u203a', '"': '\u201d' };
// An id the page puts into a command or an attribute is a plain word (Herdr's own ids, an archive's name): anything else, a space or a newline above all, would be read
// by the far machine's shell as more than one word.
const ID_FIELDS = new Set(['id', 'tab_id', 'workspace_id', 'archive_id', 'batch_id', 'bundle_id', 'pane_id', 'session_id']);
const PLAIN_ID = /^[A-Za-z0-9._:@+=%~/-]{0,200}$/;
const COMMAND_FIELDS = new Set(['markdown', 'command', 'commands', 'organizer_command']);
function guardText(value, key = '', inCommand = false) {
  if (typeof value === 'string') return inCommand ? value : value.replace(/[<>"]/g, (char) => LOOK_ALIKE[char]);
  if (Array.isArray(value)) return value.map((item) => guardText(item, key, inCommand));
  if (value && typeof value === 'object') {
    const out = {};
    for (const [name, item] of Object.entries(value)) {
      if (/_count$/.test(name) && item !== null && typeof item !== 'number') throw new BoundaryError(`The machine answered "${name.slice(0, 40)}" as ${typeOf(item)}, not a number.`);
      if (ID_FIELDS.has(name) && typeof item === 'string' && !PLAIN_ID.test(item)) throw new BoundaryError(`The machine sent a "${name}" that is not a plain id.`);
      if (name === 'agent_statuses' && item !== null && (typeof item !== 'object' || Array.isArray(item) || Object.values(item).some((count) => typeof count !== 'number'))) throw new BoundaryError('The machine answered "agent_statuses" as something other than counts.');
      out[name] = guardText(item, name, inCommand || COMMAND_FIELDS.has(name));
    }
    return out;
  }
  return value;
}

// What the page may draw of a workspace list: each entry an object, and its tabs a list of objects (the page maps over them).
function checkNested(action, data) {
  if (action !== 'snapshot-data') return;
  const bad = (what) => { throw new BoundaryError(`The machine answered ${what} in a shape this page does not accept.`); };
  const objects = (list) => list.every((item) => item && typeof item === 'object' && !Array.isArray(item));
  for (const field of ['workspaces', 'archives', 'batches']) if (data[field] && !objects(data[field])) bad(field);
  for (const workspace of data.workspaces || []) if (!Array.isArray(workspace.tabs) || !objects(workspace.tabs)) bad('a workspace with no list of tabs');
}

const plainText = (value, max) => String(value).replace(/[\u0000-\u001f\u007f]+/g, ' ').trim().slice(0, max);

// The error answer of a machine: { status, code, message, details? } with every part short and plain.
function shapeError(httpStatus, body) {
  const status = ERROR_STATUSES.has(httpStatus) ? httpStatus : 502;
  const code = body && typeof body.code === 'string' && /^[a-z][a-z0-9_]{0,39}$/.test(body.code) ? body.code : 'machine_error';
  const message = body && typeof body.message === 'string' && body.message ? guardText(plainText(body.message, MAX_MESSAGE)) : 'The machine refused the request.';
  let details;
  if (body && body.details !== undefined && body.details !== null) {
    try {
      const copy = clean(body.details);
      if (Buffer.byteLength(JSON.stringify(copy)) <= MAX_DETAILS_BYTES) details = guardText(copy);
    } catch { /* details that cannot be kept are left out */ }
  }
  return { status, code, message, ...(details === undefined ? {} : { details }) };
}

// The raw text of an answer, parsed under the byte cap. Returns the value or throws a BoundaryError.
function parseAnswer(raw) {
  if (Buffer.byteLength(raw) > MAX_BYTES) throw new BoundaryError('The answer is larger than the page accepts.');
  try { return JSON.parse(raw); } catch { throw new BoundaryError('The answer is not valid JSON.'); }
}

module.exports = { BoundaryError, clean, guardText, shapeData, shapeError, parseAnswer, SHAPES, MAX_BYTES };
