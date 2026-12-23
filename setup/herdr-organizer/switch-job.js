'use strict';

// The detached half of the page's Switch button (switch-run.js starts it and reads what it leaves). It runs the tool's `switch-bulk` for each
// Herdr session of one job, one after another, and keeps state.json current. It is its own process, so restarting or stopping the organizer
// server does not cut a run. It does not choose sessions: they and the confirm string of each group are the ones the tool's own preview
// printed (job.json), and the tool checks every pane again right before it types into it. It only decides when to stop: after a tool that did
// not run through its Herdr session, no other one is started.
//
//   node switch-job.js <job folder>

const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');

// The tool's arguments for one Herdr session of a job.
function toolArgs(job, group, index, dir) {
  return [job.tool, '--session', group.session, 'switch-bulk', '--to', job.to,
    ...group.panes.flatMap((pane) => ['--pane', `${pane.pane_id}:${pane.id}`]),
    '--skip-firstmate', '--json', '--progress-file', path.join(dir, `progress-${index}.jsonl`), '--execute', '--confirm', group.confirm];
}

// Whether the next Herdr session may be started: the tool's last line says it came to the end, was not stopped, and did not stop for want of a
// fresh Claude. A tool that was stopped or died wrote no such line. Its sessions end agents, so anything else ends the job.
function ranThrough(file) {
  try {
    const last = JSON.parse(fs.readFileSync(file, 'utf8').trimEnd().split('\n').pop());
    return last.event === 'end' && last.interrupted === false && last.no_fresh_claude === false;
  } catch { return false; }
}

async function main(dir) {
  const job = JSON.parse(fs.readFileSync(path.join(dir, 'job.json'), 'utf8'));
  const state = { pid: process.pid, child_pid: null, group: null, exits: [], finished_at: null };
  const save = () => {
    const temporary = path.join(dir, `state.tmp.${process.pid}`);
    fs.writeFileSync(temporary, JSON.stringify(state), { mode: 0o600 });
    fs.renameSync(temporary, path.join(dir, 'state.json'));
  };
  for (const [index, group] of job.groups.entries()) {
    const error = fs.openSync(path.join(dir, `error-${index}.log`), 'wx', 0o600);
    const child = spawn(job.python, toolArgs(job, group, index, dir), { stdio: ['ignore', 'ignore', error] });
    const exited = new Promise((resolve) => { child.on('error', () => resolve(-1)); child.on('close', (code) => resolve(code === null ? -1 : code)); });
    Object.assign(state, { group: index, child_pid: child.pid || null });
    save();
    state.exits.push(await exited);
    fs.closeSync(error);
    state.child_pid = null;
    save();
    if (!ranThrough(path.join(dir, `progress-${index}.jsonl`))) break;
  }
  state.finished_at = new Date().toISOString();
  save();
}

if (require.main === module) {
  main(process.argv[2]).catch((error) => { process.stderr.write(`${error.stack || error}\n`); process.exitCode = 1; });
}

module.exports = { toolArgs };
