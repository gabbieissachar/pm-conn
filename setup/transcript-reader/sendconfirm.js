'use strict';

// What the reader's Send checks after it has typed a message into a Claude pane (api.js, sendPrompt), kept apart from the server so
// sendconfirm.test.js can run every rule on plain data:
//
//   the screen    whether a choice prompt or question dialog is on the pane's screen, so nothing is typed into it (a message typed there
//                 answers it, or goes nowhere); and the last lines of the screen, kept with a message that did not arrive.
//   the log       whether the session's log took the message: a `user` record, a queued one (`queue-operation`, or a `queued_command`
//                 attachment inside the turn that was running), or the typed answer of an open AskUserQuestion. Claude Code rewrites a
//                 message before it logs it (NFC, and no zero-width space, soft hyphen or other invisible character), so the two texts
//                 are compared after the same rewrite.
//
// The page applies the same rewrite to the words it waits for (prototype/undosend.js, sentOpening): the two copies must stay equal.

const fs = require('fs');

// ----------------------------------------------------------------- the same words

const FORMAT_CHARS = /\p{Cf}/gu;
// Some Claude Code versions wrap pasted text in these tags where they log it.
const PASTED_TAG = /<\/?pasted_content\b[^>]*>/gi;
// How much of a message decides that two texts are the same one: the page's own rule (it waits for a log line with these words).
const OPENING_CHARS = 80;

const normalize = (text) => String(text).replace(PASTED_TAG, '').replace(FORMAT_CHARS, '').normalize('NFC').replace(/\s+/g, ' ').trim();
const opening = (text) => normalize(text).slice(0, OPENING_CHARS);

// ---------------------------------------------------------------- the screen

// A choice prompt or question dialog of Claude Code ends in a line of keys. Two rules find it.
// The first: "Enter to select" or "Enter to confirm" on one of the last lines. The words must start the line or follow a separator, so a reply that
// quotes them in a sentence is not taken for the dialog.
// The second: the screen ends with "esc to cancel". A question's footer changes with where the cursor is ("space to toggle", "enter to submit"), and a
// narrow pane wraps it or cuts it down to those last words, so the words before them are not relied on (read from Claude Code 2.1.353). A dialog takes the
// input box's place; an idle screen ends with the input box and the line under it, never with a reply.
const FOOTER_RE = /^Enter to (?:select|confirm)\b|[·|]\s*Enter to (?:select|confirm)\b/i;
const END_RE = /(?:^|\s)esc to cancel$/i;
const END_LINES = 3;  // a footer wraps over at most this many lines
const FOOTER_MAX = 140;
const FOOTER_LINES = 10;
const KEPT_LINES = 12;
const KEPT_WIDTH = 160;

// The non-empty lines of a screen, without the box lines and the blanks at the ends, last `count` of them.
const screenLines = (screen, count) => String(screen || '').split('\n').map((line) => line.replace(/\s+$/, '')).filter((line) => line.trim()).slice(-count);

const unboxed = (line) => line.replace(/^[\s─-╿]+/, '');
const choiceOnScreen = (screen) => {
  const lines = screenLines(screen, FOOTER_LINES).map(unboxed);
  if (lines.some((text) => text.length <= FOOTER_MAX && FOOTER_RE.test(text))) return true;
  return END_RE.test(lines.slice(-END_LINES).join(' ').replace(/\s+/g, ' ').trim());
};

// The last lines of a screen, as they are kept with a message that did not arrive: short lines, nothing but text.
const keptScreen = (screen) => screenLines(screen, KEPT_LINES).map((line) => (line.length > KEPT_WIDTH ? line.slice(0, KEPT_WIDTH) + '…' : line));

// ------------------------------------------------------------------- the log

const textOf = (content) => {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content.map((block) => (typeof block === 'string' ? block : block && block.type === 'text' && typeof block.text === 'string' ? block.text : '')).filter(Boolean).join('\n');
};

// What one log record says about the message whose opening is `wanted`: 'delivered' (a user message), 'queued' (the agent was working and
// keeps it), 'answered_dialog' (it became the typed answer of an open question), or null (not this message).
function classify(record, wanted) {
  if (!record || typeof record !== 'object' || !wanted) return null;
  const same = (text) => typeof text === 'string' && Boolean(text) && opening(text) === wanted;
  if (record.type === 'user') {
    if (record.isSidechain) return null;
    const answers = record.toolUseResult && typeof record.toolUseResult === 'object' ? record.toolUseResult.answers : null;
    if (answers && typeof answers === 'object') return Object.values(answers).some((answer) => same(Array.isArray(answer) ? answer.join(', ') : answer)) ? 'answered_dialog' : null;
    const content = record.message && record.message.content;
    if (Array.isArray(content) && content.some((block) => block && block.type === 'tool_result')) {
      // An answer logged without the structured copy: the tool's own text names the question and the answer.
      const said = content.map((block) => (block && block.type === 'tool_result' ? textOf(block.content) : '')).join('\n');
      return /answered your question/i.test(said) && normalize(said).includes(wanted) ? 'answered_dialog' : null;
    }
    if (record.isMeta) return null;
    return same(textOf(content)) ? 'delivered' : null;
  }
  if (record.type === 'queue-operation') return (record.operation === 'enqueue' || record.operation === 'remove') && same(record.content) ? 'queued' : null;
  if (record.type === 'attachment') {
    const attachment = record.attachment;
    return attachment && attachment.type === 'queued_command' && same(typeof attachment.prompt === 'string' ? attachment.prompt : textOf(attachment.prompt)) ? 'queued' : null;
  }
  return null;
}

// The most a watch reads of a log, in all: a log that grows by more than this while one message is waited for is not read to its end.
const READ_LIMIT = 16 * 1024 * 1024;

// Watches a session's log for one message. `file` is read from its size now: only what is written after this counts, so an earlier
// message with the same words is never taken for this one. Each check() reads what the log has gained and answers the state of the
// first record that is this message, or null for none yet, or undefined when the log can no longer be read (it was cut shorter, was
// moved, or grew past the limit), which says nothing about the message.
function watchLog(file, text) {
  const wanted = opening(text);
  let size;
  try { size = fs.statSync(file).size; } catch { return null; }
  const state = { position: size, read: 0, tail: Buffer.alloc(0) };
  return {
    check() {
      let handle;
      try {
        handle = fs.openSync(file, 'r');
        const now = fs.fstatSync(handle).size;
        if (now < state.position) return undefined;
        const want = Math.min(now - state.position, READ_LIMIT - state.read);
        if (want <= 0) return now > state.position ? undefined : null;
        const buffer = Buffer.alloc(want);
        const got = fs.readSync(handle, buffer, 0, want, state.position);
        state.position += got; state.read += got;
        const data = Buffer.concat([state.tail, buffer.subarray(0, got)]);
        const end = data.lastIndexOf(10);
        state.tail = end < 0 ? data : data.subarray(end + 1);
        if (end < 0) return null;
        for (const line of data.subarray(0, end).toString('utf8').split('\n')) {
          if (!line.trim()) continue;
          let record = null;
          try { record = JSON.parse(line); } catch { /* the end of a line that began before the watch did, or a line cut off */ }
          const found = classify(record, wanted);
          if (found) return found;
        }
        return state.read >= READ_LIMIT ? undefined : null;
      } catch { return undefined; } finally { if (handle !== undefined) { try { fs.closeSync(handle); } catch { /* closed */ } } }
    },
  };
}

module.exports = { normalize, opening, choiceOnScreen, keptScreen, classify, watchLog, OPENING_CHARS };
