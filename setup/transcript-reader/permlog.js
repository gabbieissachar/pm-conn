'use strict';

// Whether the tool call a permission ask is about has an answer in the session log yet (permissions.js asks this when it checks an ask is still the one
// on screen). Claude Code writes the assistant's tool_use to the session log before it asks permission, and the tool_result when the call ends
// (run, or refused: "The user doesn't want to proceed with this tool use"). The permission hook's own input has no tool_use id, so the call is found by
// its tool name and exact input. An ask is bound to one call's id as soon as the log holds it (find), and followed by that id from then on (result).
//
//   'done'     the newest tool_use with this name and input has its tool_result: the ask was answered somewhere (the pane) and is over
//   'pending'  that tool_use has no result yet: still waiting (or running)
//   'unknown'  the tail of the log has no such tool_use (not written yet, or beyond the part read): nothing is concluded
//
// How it ended is read too (ending), because a result is no proof that a sent answer was taken: the terminal makes one as well.
//
// Only the end of the log is read (TAIL_BYTES), and only when the log changed since the last look (path, size and modified time), so a check every
// couple of seconds costs one stat while nothing is written. Read-only: the log is never opened for writing.

const fs = require('fs');

const TAIL_BYTES = 768 * 1024;

function canonical(value) {
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']';
  if (value && typeof value === 'object') return '{' + Object.keys(value).sort().map((key) => JSON.stringify(key) + ':' + canonical(value[key])).join(',') + '}';
  return JSON.stringify(value === undefined ? null : value);
}

// The words of a result: a string, or the text of its blocks.
const textOf = (content) => (typeof content === 'string' ? content : Array.isArray(content) ? content.map((block) => (block && typeof block.text === 'string' ? block.text : '')).filter(Boolean).join('\n') : '');

// The tool_use blocks of the log's tail, in order: { id, name, input, turn } (`turn` counts the user messages before it), and for each tool_use id with a tool_result how the call ended:
// { failed, answers, text }. `failed` is the result's error flag (a refusal, an Esc). `answers` is what an answered question's record holds beside the
// result, else null. `text` is a failed result's words (a refusal with a note holds the note); a result that did not fail keeps none, it can be long.
// `endedAt` is when each result was first written, in ms.
function readTail(file) {
  const stat = fs.statSync(file);
  const length = Math.min(stat.size, TAIL_BYTES);
  const fd = fs.openSync(file, 'r');
  let text;
  try {
    const buffer = Buffer.alloc(length);
    fs.readSync(fd, buffer, 0, length, stat.size - length);
    text = buffer.toString('utf8');
  } finally { fs.closeSync(fd); }
  // A tail that starts inside a line leaves that line out.
  const lines = text.split('\n');
  if (stat.size > length) lines.shift();
  const uses = [];
  const results = new Map();
  const endedAt = new Map();
  let turn = 0;
  for (const line of lines) {
    if (!line.includes('tool_use') && !line.includes('tool_result') && !line.includes('"user"')) continue;
    let record;
    try { record = JSON.parse(line); } catch { continue; }
    const content = record && record.message && record.message.content;
    if (content && record.type === 'user' && !record.isMeta && !(Array.isArray(content) && content.some((block) => block && block.type === 'tool_result'))) turn += 1;
    if (!Array.isArray(content)) continue;
    for (const block of content) {
      if (!block || typeof block !== 'object') continue;
      if (block.type === 'tool_use' && typeof block.id === 'string') uses.push({ id: block.id, name: block.name, input: block.input, turn });
      else if (block.type === 'tool_result' && typeof block.tool_use_id === 'string') {
        const before = results.get(block.tool_use_id);
        const answers = record.toolUseResult && typeof record.toolUseResult === 'object' && record.toolUseResult.answers;
        const text = block.is_error === true ? textOf(block.content) : (before && before.text) || '';
        if (!before) endedAt.set(block.tool_use_id, Date.parse(record.timestamp));
        results.set(block.tool_use_id, { failed: block.is_error === true || Boolean(before && before.failed), answers: (answers && typeof answers === 'object' ? answers : before && before.answers) || null, text });
      }
    }
  }
  return { uses, results, endedAt, turn, key: `${file}|${stat.size}|${stat.mtimeMs}` };
}

function create() {
  const tails = new Map();  // file -> { key, uses, results } of the last read; a handful of logs at most
  // The end of the log as it is now, or null when there is no log to read.
  function tailOf(file) {
    if (!file) return null;
    try {
      const stat = fs.statSync(file);
      const key = `${file}|${stat.size}|${stat.mtimeMs}`;
      let tail = tails.get(file);
      if (!tail || tail.key !== key) {
        tail = readTail(file);
        tails.delete(file);
        tails.set(file, tail);
        if (tails.size > 8) tails.delete(tails.keys().next().value);
      }
      return tail;
    } catch { return null; }
  }
  const matches = (use, tool, wanted) => use.name === tool && (wanted === null || canonical(use.input) === wanted);
  // The newest call with this tool and input, and how it ended, for an ask not tied to a call: a result written before `since` (ms, when it was asked) is an
  // earlier call's, so the ask's own call is not written yet. null when there is no such call.
  function newest(tail, tool, input, { byName = false, since = 0 }) {
    const wanted = byName ? null : canonical(input);
    for (let i = tail.uses.length - 1; i >= 0; i--) {
      if (!matches(tail.uses[i], tool, wanted)) continue;
      const { id } = tail.uses[i];
      const ending = tail.results.get(id) || null;
      return ending && since && !(tail.endedAt.get(id) >= since) ? null : { ending };
    }
    return null;
  }
  return {
    // Whether the newest call with this tool and this input has its result yet. file: the session's log path (or null); tool and input as the hook gave them.
    state(file, tool, input, options = {}) {
      const tail = tailOf(file);
      const call = tail && newest(tail, tool, input, options);
      if (!call) return 'unknown';
      return call.ending ? 'done' : 'pending';
    },
    // The id of the call an ask is about, so it is followed by that id from then on: the oldest call of this tool and input that has no result, of those
    // made in the latest turn and since the last such call that has one (calls run in order, so anything older without a result was left behind by a
    // stopped run). `byName` leaves the input out: the log can hold an empty input for a plan approval. null when the log has no such call yet.
    find(file, tool, input, { byName = false } = {}) {
      const tail = tailOf(file);
      if (!tail) return null;
      const wanted = byName ? null : canonical(input);
      let found = null;
      for (let i = tail.uses.length - 1; i >= 0 && tail.uses[i].turn === tail.turn; i--) {
        const use = tail.uses[i];
        if (!matches(use, tool, wanted)) continue;
        if (tail.results.has(use.id)) break;
        found = use.id;
      }
      return found;
    },
    // How a call ended: { failed, answers, text }, or null while the log holds no result (or there is no log, or no such call). By its id; a call that was never
    // bound to one is the newest with this tool and input.
    ending(file, { id = null, tool, input, ...options }) {
      const tail = tailOf(file);
      if (!tail) return null;
      if (id) return tail.results.get(id) || null;
      const call = newest(tail, tool, input, options);
      return call && call.ending;
    },
    // Whether the log holds the result of that call: 'done' | 'pending', or 'unknown' when there is no log to read.
    result(file, id) {
      const tail = tailOf(file);
      return tail ? (tail.results.has(id) ? 'done' : 'pending') : 'unknown';
    },
  };
}

module.exports = { create, canonical, TAIL_BYTES };
