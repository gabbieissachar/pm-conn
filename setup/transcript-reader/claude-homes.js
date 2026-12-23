'use strict';

// The Claude config folders on this machine, shared by the transcript reader (api.js) and the Herdr organizer
// (../herdr-organizer/adapter.js) so both look in the same places for a session's log.

const fs = require('fs');
const os = require('os');
const path = require('path');

// The folders Claude Code keeps its sessions in besides ~/.claude: one per CLAUDE_CONFIG_DIR a person runs it under (a second
// account is often ~/.claude-personal or ~/.claude-work). A folder named ~/.claude<anything> counts when it holds a projects/ or
// sessions/ folder, which only a Claude config folder does (a plain file such as ~/.claude.json, or a tool's own ~/.claude-xyz
// folder, has neither); so does the folder CLAUDE_CONFIG_DIR names for this process, and each of CONN_READER_CLAUDE_HOMES (absolute
// paths separated like PATH) for a place outside the home folder. No folder's name is known here: a new account is found by the
// next look. Read-only; the primary ~/.claude is not in the answer.
function otherClaudeHomes({ homeDir = os.homedir(), env = process.env } = {}) {
  const primary = path.join(homeDir, '.claude');
  const found = [];
  const isDir = (folder) => { try { return fs.statSync(folder).isDirectory(); } catch { return false; } };
  const add = (folder) => {
    if (!path.isAbsolute(folder)) return;
    folder = path.resolve(folder);
    if (folder !== primary && !found.includes(folder) && (isDir(path.join(folder, 'projects')) || isDir(path.join(folder, 'sessions')))) found.push(folder);
  };
  let names = [];
  try { names = fs.readdirSync(homeDir); } catch { /* no home folder to look in */ }
  for (const name of names.filter((entry) => entry.startsWith('.claude')).sort()) add(path.join(homeDir, name));
  if (env && typeof env.CLAUDE_CONFIG_DIR === 'string' && env.CLAUDE_CONFIG_DIR) add(env.CLAUDE_CONFIG_DIR);
  if (env && typeof env.CONN_READER_CLAUDE_HOMES === 'string') for (const folder of env.CONN_READER_CLAUDE_HOMES.split(path.delimiter)) if (folder) add(folder);
  return found;
}

// One session logged in several config folders: an account switch copies a session's log, under the same id and project folder, into another
// account's folder, and the session goes on there. Of the copies (paths in folder order, ~/.claude first) this names the one the reader store
// reads (store/rstore/copies.py), the rule build_prototype.py pick_copy applies for the page:
//   - of two files where one is the start of the other (the store's test: the first 4,096 bytes and the 256 bytes before the shorter one's end
//     are the same), the longer; when they are the same length, the one written last;
//   - two files that differ inside the shorter one's length diverged (the old pane kept writing after the copy was made): the one written last;
//   - an empty or unreadable file never takes a session from one that holds something, and on a tie the earlier folder keeps it.
const COPY_HEAD_BYTES = 4096;
const COPY_TAIL_BYTES = 256;

function readWindow(file, start, length) {
  let fd = null;
  try {
    fd = fs.openSync(file, 'r');
    const buffer = Buffer.alloc(length);
    const read = fs.readSync(fd, buffer, 0, length, start);
    return buffer.subarray(0, read);
  } catch { return null; } finally { if (fd !== null) try { fs.closeSync(fd); } catch { /* closed */ } }
}

function sameStart(first, second, length) {
  if (length <= 0) return false;
  const head = Math.min(COPY_HEAD_BYTES, length);
  const tail = Math.max(0, length - COPY_TAIL_BYTES);
  const windows = [first, second].map((file) => [readWindow(file, 0, head), readWindow(file, tail, length - tail)]);
  return windows.every(([a, b]) => a && b) && windows[0][0].equals(windows[1][0]) && windows[0][1].equals(windows[1][1]);
}

function pickClaudeLog(paths) {
  const known = [];
  for (const file of paths) {
    try { const info = fs.statSync(file); if (info.isFile()) known.push({ file, size: info.size, mtimeNs: info.mtimeNs !== undefined ? info.mtimeNs : BigInt(Math.round(info.mtimeMs * 1e6)) }); } catch { /* gone */ }
  }
  if (!known.length) return null;
  let best = known[0];
  for (const item of known.slice(1)) {
    if (item.size <= 0) continue;
    let better;
    if (best.size <= 0) better = true;
    else if (sameStart(best.file, item.file, Math.min(item.size, best.size))) better = item.size > best.size || (item.size === best.size && item.mtimeNs > best.mtimeNs);
    else better = item.mtimeNs > best.mtimeNs;
    if (better) best = item;
  }
  return best.file;
}

// A Claude session's log by its id, in the projects/ folders projectDirs() names (~/.claude's first): copies(id) is every copy, in folder order,
// and path(id) the one pickClaudeLog names (null when there is none). The switch keeps the project folder's name, so once a session's folder is
// known each config folder is asked for that one file, and a copy made after the first look (a switch while the reader runs) is found by the next.
function claudeLogLookup(projectDirs) {
  const folders = new Map();  // session id -> the project folder its log is in
  const at = (folder, sessionId) => projectDirs().map((dir) => path.join(dir, folder, sessionId + '.jsonl')).filter((file) => fs.existsSync(file));
  function copies(sessionId) {
    if (!SESSION_ID_RE.test(sessionId)) return [];
    const known = folders.get(sessionId);
    if (known) {
      const found = at(known, sessionId);
      if (found.length) return found;
    }
    for (const dir of projectDirs()) {
      let entries = [];
      try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { continue; }
      for (const entry of entries) {
        if (entry.isDirectory() && fs.existsSync(path.join(dir, entry.name, sessionId + '.jsonl'))) { folders.set(sessionId, entry.name); return at(entry.name, sessionId); }
      }
    }
    return [];
  }
  const pathOf = (sessionId) => { const found = copies(sessionId); return found.length > 1 ? pickClaudeLog(found) : found[0] || null; };
  return { copies, path: pathOf };
}

// A Claude session id as Claude Code writes it.
const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

// Every running Claude Code process as { pid, sessionId, folder }, from the record each keeps in <its config folder>/sessions/<pid>.json
// (it follows /clear and --resume); `folder` is that config folder, which names the account it runs under. `dirs` are the sessions/ folders
// to read; a record whose process has ended is skipped.
function runningClaudeRecords(dirs) {
  const found = [];
  for (const dir of dirs) {
    let names = [];
    try { names = fs.readdirSync(dir).filter((name) => name.endsWith('.json')); } catch { continue; }
    for (const name of names) {
      let record = null;
      try { record = JSON.parse(fs.readFileSync(path.join(dir, name), 'utf8')); } catch { continue; }  // a record ends with its process
      record = record || {};
      if (!Number.isInteger(record.pid) || typeof record.sessionId !== 'string' || !SESSION_ID_RE.test(record.sessionId)) continue;
      try { process.kill(record.pid, 0); } catch { continue; }
      found.push({ pid: record.pid, sessionId: record.sessionId, folder: path.dirname(dir) });
    }
  }
  return found;
}

// pid -> session id of the same processes.
function runningClaudeSessions(dirs) {
  return new Map(runningClaudeRecords(dirs).map((record) => [record.pid, record.sessionId]));
}

module.exports = { otherClaudeHomes, runningClaudeRecords, runningClaudeSessions, pickClaudeLog, claudeLogLookup };
