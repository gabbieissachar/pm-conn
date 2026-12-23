'use strict';

// The reader's temporary reply queues, kept in the reader's gitignored out/
// folder so every served page, including the phone, sees the same state. The
// file contains reply ids and timestamps only, never reply text:
//
//   { "version": 1, "rev": 3, "queues": [{ "conv": "...", "items": [{ "key", "at", "queued" }], "at": ... }] }
//
// A queue entry is named by the newest session id in a conversation. Calls
// carry every id in that conversation so a /clear can move an old entry under
// the newest id without losing its replies.

const fs = require('fs');
const path = require('path');

const DAY = 864e5;
const KEEP_MS = 14 * DAY;
const MAX_ITEMS = 200;
const MAX_CONVERSATIONS = 100;
const KEY_RE = /^[0-9A-Za-z_-]{8,80}:reply$/;
const CONV_RE = /^[0-9A-Za-z_-]{1,64}$/;

class ReplyQueueError extends Error {
  constructor(message, status = 400, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const finite = value => Number.isFinite(value);

function validItem(item) {
  return Boolean(item) && typeof item === 'object' && KEY_RE.test(item.key)
    && finite(item.at) && finite(item.queued);
}

function itemOrder(a, b) {
  return a.at - b.at || a.queued - b.queued || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
}

function validQueue(queue) {
  return Boolean(queue) && typeof queue === 'object' && CONV_RE.test(queue.conv)
    && finite(queue.at) && Array.isArray(queue.items);
}

function cleanItems(items, now, maxItems = MAX_ITEMS) {
  const seen = new Map();
  for (const item of Array.isArray(items) ? items : []) {
    if (!validItem(item) || now - item.queued >= KEEP_MS) continue;
    const old = seen.get(item.key);
    if (!old || item.queued < old.queued) seen.set(item.key, { key: item.key, at: item.at, queued: item.queued });
  }
  return [...seen.values()].sort(itemOrder).slice(0, maxItems);
}

function cleanQueues(queues, now, maxItems = MAX_ITEMS, maxConversations = MAX_CONVERSATIONS) {
  const byConv = new Map();
  for (const queue of Array.isArray(queues) ? queues : []) {
    if (!validQueue(queue)) continue;
    const items = cleanItems(queue.items, now, maxItems);
    if (!items.length) continue;
    const old = byConv.get(queue.conv);
    if (!old) byConv.set(queue.conv, { conv: queue.conv, items, at: queue.at });
    else {
      old.items = cleanItems([...old.items, ...items], now, maxItems);
      old.at = Math.max(old.at, queue.at);
    }
  }
  return [...byConv.values()]
    .sort((a, b) => a.at - b.at || (a.conv < b.conv ? -1 : a.conv > b.conv ? 1 : 0))
    .slice(-maxConversations);
}

function create({ file, now = () => Date.now(), maxItems = MAX_ITEMS, maxConversations = MAX_CONVERSATIONS } = {}) {
  if (typeof file !== 'string' || !file) throw new TypeError('A reply queue file is required.');
  const folder = path.dirname(file);

  function empty() { return { rev: 0, queues: [], unreadable: false }; }

  function load() {
    let text;
    try { text = fs.readFileSync(file, 'utf8'); }
    catch (error) {
      if (error.code === 'ENOENT') return empty();
      return { ...empty(), unreadable: true };
    }
    try {
      const saved = JSON.parse(text);
      if (!saved || !Number.isInteger(saved.rev) || !Array.isArray(saved.queues)) throw new Error('not reply queues');
      const queues = saved.queues.filter(validQueue).map(queue => ({ conv: queue.conv, items: queue.items.filter(validItem), at: queue.at }));
      return { rev: saved.rev, queues, unreadable: false };
    } catch { return { ...empty(), unreadable: true }; }
  }

  function save(rev, queues, unreadable = false) {
    fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
    fs.chmodSync(folder, 0o700);
    if (unreadable) {
      try { fs.renameSync(file, file + '.unreadable'); } catch { /* it went away */ }
    }
    const partial = `${file}.${process.pid}.partial`;
    fs.writeFileSync(partial, JSON.stringify({ version: 1, rev, queues }, null, 1) + '\n', { mode: 0o600, flag: 'w' });
    fs.chmodSync(partial, 0o600);
    fs.renameSync(partial, file);
  }

  function view(state) { return { rev: state.rev, queues: state.queues }; }

  function stateWithPrune() {
    const state = load();
    const queues = cleanQueues(state.queues, now(), maxItems, maxConversations);
    const same = queues.length === state.queues.length && queues.every((queue, i) => JSON.stringify(queue) === JSON.stringify(state.queues[i]));
    if (same) return state;
    const rev = state.rev + 1;
    save(rev, queues, state.unreadable);
    return { rev, queues, unreadable: false };
  }

  function idsFor(body) {
    const ids = body && body.ids === undefined ? [body.conv] : body && body.ids;
    if (!Array.isArray(ids) || ids.length < 1 || ids.length > 64 || ids.some(id => typeof id !== 'string' || !CONV_RE.test(id))) throw new ReplyQueueError('Invalid conversation ids.');
    return [...new Set(ids)];
  }

  function allowed(body, fields) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new ReplyQueueError('Invalid request.');
    for (const key of Object.keys(body)) if (!fields.includes(key)) throw new ReplyQueueError('Unknown field.');
  }

  function matching(queues, ids) {
    return queues.filter(queue => ids.includes(queue.conv));
  }

  function merged(items) { return cleanItems(items, now(), maxItems); }

  function change(body) {
    if (!body || typeof body !== 'object' || Array.isArray(body) || typeof body.op !== 'string') throw new ReplyQueueError('Invalid request.');
    const op = body.op;
    if (op === 'import') {
      allowed(body, ['op', 'queues']);
      if (!Array.isArray(body.queues) || body.queues.length > maxConversations) throw new ReplyQueueError('Invalid queues.');
      const incoming = body.queues.map(queue => {
        if (!validQueue(queue)) throw new ReplyQueueError('Invalid queue.');
        return { conv: queue.conv, items: queue.items, at: queue.at };
      });
      const state = stateWithPrune();
      const queues = cleanQueues([...state.queues, ...incoming], now(), maxItems, maxConversations);
      const changed = JSON.stringify(queues) !== JSON.stringify(state.queues);
      if (!changed) return view(state);
      const rev = state.rev + 1;
      save(rev, queues, state.unreadable);
      return { rev, queues };
    }

    if (!CONV_RE.test(body.conv)) throw new ReplyQueueError('Invalid conversation id.');
    const ids = idsFor(body);
    if (op === 'add') allowed(body, ['op', 'conv', 'ids', 'key', 'at', 'queued']);
    else if (op === 'remove') allowed(body, ['op', 'conv', 'ids', 'key']);
    else if (op === 'clear') allowed(body, ['op', 'conv', 'ids']);
    else if (op === 'restore') allowed(body, ['op', 'conv', 'ids', 'items']);
    else throw new ReplyQueueError('Unknown operation.');

    const state = stateWithPrune();
    const found = matching(state.queues, ids);
    const current = merged(found.flatMap(queue => queue.items));
    const existing = found.length ? { conv: body.conv, items: current, at: Math.max(...found.map(queue => queue.at)) } : null;
    const without = state.queues.filter(queue => !ids.includes(queue.conv));
    let next = existing && existing.items.length ? [...without, existing] : without;
    let result = {};
    if (op === 'add') {
      if (typeof body.key !== 'string' || !KEY_RE.test(body.key) || !finite(body.at)) throw new ReplyQueueError('Invalid reply.');
      if (body.queued !== undefined && !finite(body.queued)) throw new ReplyQueueError('Invalid queued time.');
      if (current.some(item => item.key === body.key)) return view(state);
      if (current.length >= maxItems) throw new ReplyQueueError(`The queue holds ${maxItems} replies already: mark some Done first.`, 409, 'too_many');
      const item = { key: body.key, at: body.at, queued: body.queued === undefined ? now() : body.queued };
      next = [...without, { conv: body.conv, items: merged([...current, item]), at: now() }];
      result = { added: item };
    } else if (op === 'remove') {
      if (typeof body.key !== 'string' || !KEY_RE.test(body.key)) throw new ReplyQueueError('Invalid reply.');
      const removed = current.find(item => item.key === body.key) || null;
      if (!removed) return view(state);
      const left = current.filter(item => item.key !== body.key);
      next = left.length ? [...without, { conv: body.conv, items: left, at: now() }] : without;
      result = { removed };
    } else if (op === 'clear') {
      if (!current.length) return view(state);
      next = without;
      result = { cleared: current };
    } else {
      if (!Array.isArray(body.items)) throw new ReplyQueueError('Invalid replies.');
      const added = merged([...current, ...body.items]);
      if (added.length > maxItems) throw new ReplyQueueError(`The queue holds ${maxItems} replies already: mark some Done first.`, 409, 'too_many');
      if (added.length === current.length) return view(state);
      next = [...without, { conv: body.conv, items: added, at: now() }];
      result = { restored: added.length - current.length };
    }

    next = cleanQueues(next, now(), maxItems, maxConversations);
    const rev = state.rev + 1;
    save(rev, next, state.unreadable);
    return { rev, queues: next, ...result };
  }

  function read() { return view(stateWithPrune()); }

  return { file, read, change, ReplyQueueError, MAX_ITEMS: maxItems, MAX_CONVERSATIONS: maxConversations };
}

module.exports = { create, ReplyQueueError, KEEP_MS, MAX_ITEMS, MAX_CONVERSATIONS, KEY_RE, CONV_RE };
