'use strict';

// The folders pinned in the Documents view's Files > Folder, kept in the reader's gitignored out/ folder so every served page, the phone included, sees the same list. The file holds
// the real path of each pinned folder and when it was pinned, never anything read from a folder:
//
//   { "version": 1, "rev": 3, "pins": [{ "path": "/Users/x/work/plan", "pinned": 1796350000000 }] }
//
// Like everything this reader writes it is the owner's alone (folder 0700, file 0600). It is read and written only through api.js's folder-pins route, behind the same guard as Send.
//
// Pins keep the order they were made in (oldest first, a new pin goes last): a pin is a shortcut and a shortcut that moves each time another is added is not one a thumb can find without looking.
// At most MAX_PINS: the list is for the few folders a person is in all the time. This module checks the shape of a path and nothing else; whether a folder may be pinned (there, a folder,
// under the home or a temp folder) is api.js's check, the one dir-list makes, and whether a pinned folder is still there is told each time the list is read.

const fs = require('fs');
const path = require('path');

const MAX_PINS = 20;
const MAX_PATH = 2048;

class FolderPinError extends Error {
  constructor(message, status = 400, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

// An absolute path with no closing slash (the root excepted), as dir-list names a folder.
function clean(value) {
  if (typeof value !== 'string' || !value || value.length > MAX_PATH || value.includes('\u0000') || !path.isAbsolute(value)) return null;
  return value.length > 1 ? value.replace(/\/+$/, '') || '/' : value;
}

const validPin = (pin) => Boolean(pin) && typeof pin === 'object' && clean(pin.path) === pin.path && Number.isFinite(pin.pinned);

function create({ file, now = () => Date.now(), maxPins = MAX_PINS } = {}) {
  if (typeof file !== 'string' || !file) throw new TypeError('A folder pins file is required.');
  const folder = path.dirname(file);

  const empty = () => ({ rev: 0, pins: [], unreadable: false });

  function load() {
    let text;
    try { text = fs.readFileSync(file, 'utf8'); } catch (error) {
      if (error.code === 'ENOENT') return empty();
      return { ...empty(), unreadable: true };
    }
    try {
      const saved = JSON.parse(text);
      if (!saved || !Number.isInteger(saved.rev) || !Array.isArray(saved.pins)) throw new Error('not folder pins');
      const seen = new Set();
      const pins = saved.pins.filter(validPin).filter((pin) => !seen.has(pin.path) && seen.add(pin.path)).slice(0, maxPins).map((pin) => ({ path: pin.path, pinned: pin.pinned }));
      return { rev: saved.rev, pins, unreadable: false };
    } catch { return { ...empty(), unreadable: true }; }
  }

  function save(rev, pins, unreadable = false) {
    fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
    fs.chmodSync(folder, 0o700);
    // A file that could not be read is kept beside the new one, not written over.
    if (unreadable) { try { fs.renameSync(file, file + '.unreadable'); } catch { /* it went away */ } }
    const partial = `${file}.${process.pid}.partial`;
    fs.writeFileSync(partial, JSON.stringify({ version: 1, rev, pins }, null, 1) + '\n', { mode: 0o600, flag: 'w' });
    fs.chmodSync(partial, 0o600);
    fs.renameSync(partial, file);
  }

  const read = () => { const { rev, pins } = load(); return { rev, pins }; };

  function change(body) {
    if (!body || typeof body !== 'object' || Array.isArray(body) || typeof body.op !== 'string') throw new FolderPinError('Invalid request.');
    if (body.op !== 'add' && body.op !== 'remove') throw new FolderPinError('Unknown operation.');
    for (const key of Object.keys(body)) if (key !== 'op' && key !== 'path') throw new FolderPinError('Unknown field.');
    const target = clean(body.path);
    if (!target) throw new FolderPinError('Invalid path.');
    const state = load();
    const there = state.pins.some((pin) => pin.path === target);
    if (body.op === 'add') {
      if (there) return { rev: state.rev, pins: state.pins };
      if (state.pins.length >= maxPins) throw new FolderPinError(`${maxPins} folders are pinned already: unpin one first.`, 409, 'too_many');
      const added = { path: target, pinned: now() };
      const pins = [...state.pins, added];
      const rev = state.rev + 1;
      save(rev, pins, state.unreadable);
      return { rev, pins, added };
    }
    if (!there) return { rev: state.rev, pins: state.pins };
    const removed = state.pins.find((pin) => pin.path === target);
    const pins = state.pins.filter((pin) => pin.path !== target);
    const rev = state.rev + 1;
    save(rev, pins, state.unreadable);
    return { rev, pins, removed };
  }

  return { file, read, change, MAX_PINS: maxPins };
}

module.exports = { create, FolderPinError, MAX_PINS, MAX_PATH, clean };
