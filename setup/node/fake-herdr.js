#!/usr/bin/env node
'use strict';

// A stand-in `herdr` for the node's tests and labs: one running session "work" with one idle Claude pane that runs the conversation named in FAKE_HERDR_SESSION, and one
// stopped session "quiet". It answers what the reader and the organizer ask when they read and what a Send does to the pane (emptying the input box: a `KEYS` line for each call; typing the prompt: one
// `PROMPT <the text>` line, FAKE_HERDR_LOG), and reaches nothing:
// no socket, no server, no real session. (setup/transcript-reader/e2e/fake-herdr.js is the browser gates' own; a node's copy does not carry e2e/.)
//
// FAKE_HERDR_SESSION_LOG (a lab's made-up session log) is written as Claude Code writes a message it takes, which the reader looks for after a Send (sendconfirm.js). A file beside FAKE_HERDR_LOG,
// `<log>.takes`, changes what the next prompts do: `nothing` (the message is lost), `answer` (it becomes the typed answer of a question).
//
// FAKE_HERDR_CWD (a folder) makes the panes the way the organizer's identity check needs them: a workspace id, a working folder, and the workspace in the snapshot. With it the
// first pane is verified (it names its session) and FAKE_HERDR_SECOND_CWD adds a second Claude pane in that folder that names none, the one a person must set by hand.

const fs = require('fs');

const session = process.env.FAKE_HERDR_SESSION || '';
const log = process.env.FAKE_HERDR_LOG || '';
const args = process.argv.slice(2);
const out = (value) => process.stdout.write(JSON.stringify(value) + '\n');
const note = (line) => { if (log) fs.appendFileSync(log, line + '\n'); };
const sessionLog = process.env.FAKE_HERDR_SESSION_LOG || '';
const take = (text) => {
  if (!sessionLog) return;
  let takes = '';
  try { takes = fs.readFileSync(log + '.takes', 'utf8').trim(); } catch { /* the usual way */ }
  if (takes === 'nothing') return;
  const answer = takes === 'answer';
  fs.appendFileSync(sessionLog, JSON.stringify({ type: 'user', timestamp: new Date().toISOString(), sessionId: session, message: { role: 'user', content: answer ? [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'User has answered your questions' }] : text },
    ...(answer ? { toolUseResult: { questions: [{ question: 'Pick one' }], answers: { 'Pick one': text } } } : {}) }) + '\n');
};

const cwd = process.env.FAKE_HERDR_CWD || '';
const secondCwd = process.env.FAKE_HERDR_SECOND_CWD || '';
// A foreground process the identity check can select: argv names the client, and the pid is one that is alive for the call (the caller's, and this process's own).
const where = (folder, pid) => (folder ? { workspace_id: 'w1', cwd: folder, foreground_cwd: folder, foreground_processes: [{ pid, argv: ['claude'], foreground: true }] } : {});
const pane = { pane_id: 'w1:p1', tab_id: 'w1:t1', label: 'alpha', agent: 'claude', agent_status: 'idle', agent_session: { value: session, ...(cwd ? { agent: 'claude' } : {}) }, terminal_title_stripped: 'Alpha work', ...where(cwd, process.ppid) };
const second = { pane_id: 'w1:p2', tab_id: 'w1:t2', label: 'beta', agent: 'claude', agent_status: 'idle', terminal_title_stripped: 'Beta work', ...where(secondCwd, process.pid) };
const panes = cwd && secondCwd ? [pane, second] : [pane];
const tabs = panes.map((item) => ({ tab_id: item.tab_id, label: item.label, ...(cwd ? { workspace_id: 'w1' } : {}) }));
const rest = args[0] === '--session' ? args.slice(2) : args;

note('CALL ' + args.join(' '));
if (args[0] === 'session' && args[1] === 'list') out({ sessions: [{ name: 'work', default: false, running: true }, { name: 'quiet', default: true, running: false }] });
else if (rest[0] === 'pane' && rest[1] === 'list') out({ result: { panes } });
else if (rest[0] === 'tab' && rest[1] === 'list') out({ result: { tabs } });
else if (rest[0] === 'api' && rest[1] === 'snapshot') out({ result: { snapshot: { focused_pane_id: 'w1:p1', ...(cwd ? { workspaces: [{ workspace_id: 'w1', label: 'alpha space', focused: true }] } : {}), tabs, panes } } });
else if (rest[0] === 'pane' && rest[1] === 'process-info') {
  // The process of the pane asked for (--pane <id>): a stand-in that names the client in argv, the way the identity check selects it.
  const asked = rest[rest.indexOf('--pane') + 1];
  const found = panes.find((item) => item.pane_id === asked);
  out({ result: { process_info: { foreground_processes: found && found.foreground_processes ? found.foreground_processes : [{ pid: 1001, argv0: 'claude' }] } } });
}
else if (rest[0] === 'agent' && rest[1] === 'send-keys') { note('KEYS'); out({}); }
else if (rest[0] === 'agent' && rest[1] === 'prompt') { const text = rest.slice(3).join(' '); note('PROMPT ' + text); take(text); out({}); }
else { process.stderr.write('fake herdr: unexpected ' + args.join(' ') + '\n'); process.exit(1); }
