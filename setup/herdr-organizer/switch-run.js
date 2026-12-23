'use strict';

// The page's Switch button: preview a run of `workspace-organizer.py switch-bulk`, start it, and follow it (DESIGN.md "Switching accounts from the
// page"). The only module that starts one. A press runs exactly what a preview showed: the preview is kept here under a one-use id, and the run is a
// detached process (switch-job.js) that passes each preview's own confirm string back to the tool.
//
// One folder per run, <tool root>/state/workspace-organizer/switch-jobs/<id>/ (0700, files 0600): job.json (what was confirmed), runner.pid,
// state.json (the runner's), progress-<n>.jsonl (the tool's, with the resume lines) and error-<n>.log (what the tool said on stderr). Progress is
// read from those and from the tool's own run records, so it survives a restart of this server.

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn, execFileSync } = require('node:child_process');
const { AdapterError, childEnv, KIT_WORDS } = require('./adapter');
const { readRegular } = require('./rollover');
const { scrub } = require('./text');

const PLAN_TTL_MS = 10 * 60 * 1000;
const MAX_PLANS = 8;
const RECENT_MS = 24 * 60 * 60 * 1000;
const READ_MAX = 4 * 1024 * 1024;
const JOB_RE = /^switch-\d{8}T\d{6}Z-[0-9a-f]{6}$/;
const RUN_FILE_RE = /^handoff-\d{8}-\d{6}-[0-9a-f]{6}\.json$/;
const RUNNER = path.join(__dirname, 'switch-job.js');

// The tool's step names, in the words the page shows.
const STEPS = {
  not_started: 'starting', prepare: 'checking the pane', draft: 'setting the draft aside', ask: 'asking for a handoff', validate: 'checking the handoff',
  quiet_gate: 'waiting for a quiet pane', kit: 'preparing the new account', copy_check: 'checking that it can be copied', stop_agent: 'stopping the old agent', start_fresh: 'starting a fresh Claude',
  wait_started: 'waiting for the fresh Claude', copy: 'copying the session', resume_session: 'resuming it under the new account',
  wait_resumed: 'waiting for it to come up', clear: 'clearing the session', resume: 'sending the resume message',
};
const FINAL_STATES = { sent: 'switched', needs_you: 'needs_you', skipped: 'skipped', interrupted: 'interrupted' };
const WHERE = new Set(['shell', 'claude', 'file']);
const DOCUMENT_RE = /^\/[^\x00-\x1f\x7f]{1,1000}\.md$/; // a handoff document's path, as a record holds it
const PANE_ADDRESS_RE = /\bw[A-Za-z0-9]{1,10}:p[A-Za-z0-9]{1,10}\b/g;

const readJson = (file) => {
  const text = readRegular(file, READ_MAX);
  if (text === null) return null;
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch { return null; }
};

// The complete lines of a JSON lines file; a line still being written is left for the next read.
const readLines = (file) => {
  const text = readRegular(file, READ_MAX) || '';
  return text.split('\n').slice(0, -1).map((line) => { try { return JSON.parse(line); } catch { return null; } }).filter((value) => value && typeof value === 'object');
};

// What the run typed into the pane so far, from its record, in the order it was typed. The record has a field for each thing typed, so nothing is
// guessed. A text that was put in the input box without Enter is said as such. The tool has two ways (setup/herdr/README.md): normally the old
// account is asked for a handoff and a fresh Claude reads it; when that account cannot answer (the usage-limit menu, an API error) the session is
// copied, resumed on the target and asked there.
function typedSoFar(record) {
  const copied = Boolean(record.old_account_cannot_answer);
  const atLimit = record.limit_menu_at_start === true; // nothing was asked of the old account
  const esc = record.limit_menu_dismissed_at ? ['Esc (closed the usage-limit menu)'] : [];
  const typed = [...(atLimit ? esc : [])];
  if (record.draft_clear_typed_at) typed.push('Ctrl+G and Ctrl+C (set the draft aside)');
  else if (record.draft_read_typed_at) typed.push('Ctrl+G (to read the draft)');
  if (!atLimit && copied) typed.push('the handoff request (the old account could not answer it)');
  else if (!atLimit && record.ask_started_at) typed.push('the handoff request');
  if (!atLimit) typed.push(...esc); // the menu came up after the request
  if (record.exit_typed_at) typed.push('/exit');
  else if (record.exit_text_typed_at) typed.push('/exit (in the input box, Enter not pressed)');
  if (record.resume_typed_at) typed.push(copied ? 'the command that resumes it' : 'the command that starts a fresh Claude');
  if (record.prompt_sent_at) typed.push('the message to read the handoff'); // sent once the fresh Claude is seen under the target
  // On the copy way the request is sent again once the session runs under the target (the record names the account from then on).
  if (copied && record.account && record.ask_started_at >= record.resume_typed_at) typed.push('the handoff request');
  if (record.clear_typed_at) typed.push('/clear');
  else if (record.clear_text_typed_at) typed.push('/clear (in the input box, Enter not pressed)');
  if (copied && record.state === 'sent') typed.push('the resume message');
  if (record.draft_paste_typed_at) typed.push(record.draft_pasted === false ? 'the draft, pasted without Enter (the input box did not show it)' : 'the draft, pasted back without Enter');
  return typed;
}

// How to finish a session whose tool died before it could say so, from its record alone. The usual way copies nothing: a fresh Claude reads the handoff.
// On the copy way the handoff is needed only once /clear was typed, and the copy command is safe to repeat.
function stepsAfterDeath(record, { to, fallback }) {
  if (record.state === 'sent') return [];
  const document = typeof record.document === 'string' && DOCUMENT_RE.test(record.document) ? record.document : null;
  const file = (say) => [{ say, copy: document, where: 'file' }];
  if (!record.exit_typed_at && !record.exit_text_typed_at) {
    return document ? file('Nothing was stopped, and the session still runs where it was. Its handoff is in this file.') : [];
  }
  const copied = Boolean(record.old_account_cannot_answer);
  if (document && (record.clear_typed_at || record.clear_text_typed_at)) {
    return file(`/clear was typed and may have run. Look at the pane: if the conversation was cleared and does not show the resume message, have Claude read this handoff under account '${to}'.`);
  }
  if (!record.resume_typed_at) {
    return document && !copied
      ? file(`Look at the pane. Once the old agent has stopped, start a fresh Claude under account '${to}' there and have it read this handoff.`)
      : [{ say: 'Look at the pane. Once the old agent has stopped, run this, then the resume command it prints.', copy: fallback, where: 'shell' }];
  }
  if (copied) {
    return [{ say: `The resume command was typed. Look at the pane: it should show the session running under account '${to}'. Only if it shows a shell prompt, run this, then the resume command it prints.`, copy: fallback, where: 'shell' }];
  }
  if (!document) return [];
  // The start line carries no message. What the fresh Claude is told is recorded before it is sent, so the record is no proof that it arrived.
  return file(record.prompt_sent_at
    ? `Look at the pane: it should show Claude under account '${to}' reading its handoff. If the conversation does not show the message, have Claude read this handoff.`
    : `Look at the pane. Once Claude is up under account '${to}' there, have it read this handoff.`);
}

// null: `ps` did not answer, so nothing is known about the command.
const commandLine = (pid) => {
  try { return execFileSync('ps', ['-p', String(pid), '-o', 'command='], { encoding: 'utf8', timeout: 3000, stdio: ['ignore', 'pipe', 'ignore'] }); } catch { return null; }
};
const processExists = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

function createSwitchRuns({ toolRoot, adapter, env = process.env, now = () => new Date(), spawnProcess = spawn, processCommand = commandLine }) {
  const state = path.join(toolRoot, 'state', 'workspace-organizer');
  const jobsDir = path.join(state, 'switch-jobs');
  const recordsDir = path.join(state, 'handoff-runs');
  const plans = new Map();

  const keyOf = (session, paneId, id) => `${session}|${paneId}|${id}`;

  async function preview({ panes, to }) {
    const planned = await adapter.accountSwitchPlan(panes, to);
    let id = null;
    if (planned.groups.length) {
      id = 'p' + crypto.randomBytes(12).toString('hex');
      plans.set(id, { at: now().getTime(), planned });
      while (plans.size > MAX_PLANS) plans.delete(plans.keys().next().value);
    }
    return { plan: id, to: planned.to, rows: planned.rows, kit_adds: planned.kit_adds, kit_undo: planned.kit_undo };
  }

  // Whether the run is still going: its runner, or the tool it started (which outlives a runner that was killed), still runs for this folder. A
  // process that is there but whose command line cannot be read just now counts: a failed `ps` must not call a run stopped and offer its commands.
  const alive = (dir, runner) => {
    const pids = [Number(readRegular(path.join(dir, 'runner.pid'), 32)), runner.child_pid];
    return pids.some((pid) => Number.isInteger(pid) && pid > 0 && processExists(pid) && (processCommand(pid) ?? dir).includes(dir));
  };

  // Newest first: a run's folder is named by when it started.
  const jobNames = () => {
    try { return fs.readdirSync(jobsDir).filter((item) => JOB_RE.test(item)).sort().reverse(); } catch { return []; }
  };
  const readJob = (name) => {
    const dir = path.join(jobsDir, name);
    const job = readJson(path.join(dir, 'job.json'));
    return job && Array.isArray(job.groups) ? { dir, job } : null;
  };

  // The last thing the tool said on stderr that is not progress: with --json its "[1/2] conn / fix: switching..." lines go there too.
  const lastErrorLine = (dir, index) => {
    const said = (readRegular(path.join(dir, `error-${index}.log`), READ_MAX) || '').split('\n').filter((line) => line.trim() && !/^\[\d+\/\d+\] /.test(line));
    return scrub((said.pop() || '').trim().replace(/^Error: /, ''), 300);
  };

  // One session of a running or finished job, from what the tool wrote about it.
  function sessionView({ dir, job }, { group, index, pane }, lines, runner, running) {
    const named = job.sessions.find((item) => keyOf(item.herdr_session, item.pane_id, item.id) === keyOf(group.session, pane.pane_id, pane.id)) || {};
    const label = named.label || `session ${pane.id}`;
    // The tool's sentences name panes by address; the page names a session by its space / tab.
    const words = (text) => scrub(String(text).replace(PANE_ADDRESS_RE, (address) => (address === pane.pane_id ? label : 'another pane')), 400);
    const view = { herdr_session: group.session, pane_id: pane.pane_id, id: pane.id, label, confirmed: true, state: 'waiting', step: null, why: '', typed: [], resume: [] };
    // The run goes through the Herdr sessions one after another: a session is being worked on only while its own group's tool can still be running.
    const live = running && !(Array.isArray(runner.exits) && runner.exits.length > index);
    const done = lines.find((line) => line.event === 'done' && line.row && line.row.id8 === pane.id);
    const started = lines.find((line) => line.event === 'running' && line.id8 === pane.id);
    const file = started && typeof started.record === 'string' && RUN_FILE_RE.test(started.record) ? readJson(path.join(recordsDir, started.record)) : null;
    const record = file && file.panes && typeof file.panes === 'object' ? file.panes[pane.pane_id] : null;
    if (record) {
      view.step = typeof record.step === 'string' ? STEPS[record.step] || scrub(record.step.replace(/_/g, ' '), 60) : null;
      view.typed = typedSoFar(record);
    }
    // A switch that went through, or one that stopped, can leave the draft behind.
    const draftLeft = (what) => {
      view.draft_left = true;
      const where = started && RUN_FILE_RE.test(started.record) ? ` in state/workspace-organizer/handoff-runs/${started.record}` : ' in its run record';
      view.why = `${view.why.replace(/([^.!?…])$/, '$1.')} ${what} It is saved under "draft"${where}.`.trim();
    };
    if (done) {
      const row = done.row;
      view.state = FINAL_STATES[row.state] || 'needs_you';
      if (view.state !== 'switched') view.why = row.detail ? words(row.detail) : '';
      else if (row.old_account_could_not_answer) view.why = 'The old account could not answer, so the session was copied and resumed.';
      if (row.draft_left === true) draftLeft('Its draft was not pasted back.');
      view.resume = (Array.isArray(row.resume) ? row.resume : []).filter((step) => step && typeof step.say === 'string' && WHERE.has(step.where))
        .map((step) => ({ say: step.say.replace(PANE_ADDRESS_RE, label), copy: typeof step.copy === 'string' ? step.copy : null, where: step.where }));
      return view;
    }
    const ended = record && { sent: 'switched', needs_you: 'needs_you' }[record.state];
    if (live) {
      view.state = ended || (record ? 'switching' : 'waiting');
      return view;
    }
    view.state = ended || (record ? 'stopped' : 'not_started');
    if (view.state !== 'switched') {
      const said = Number.isInteger(runner.group) && runner.group >= index ? lastErrorLine(dir, index) : '';
      view.why = said ? words(said) : record ? 'The switch tool stopped without finishing this session.' : 'The switch tool stopped before this session.';
    }
    if (!record) return view;
    if (ended === 'needs_you' && typeof record.reason === 'string') {
      view.why = `${view.why.replace(/([^.!?…])$/, '$1.')} Its last problem: ${scrub(record.reason.replace(/_/g, ' '), 60)}.`;
    }
    view.resume = stepsAfterDeath(record, { to: job.to, fallback: pane.fallback });
    // Saved before anything is cleared, so from then on the box may not hold it.
    if (record.draft_saved_at && record.draft_pasted !== true) draftLeft('Its draft may not be back in the input box.');
    return view;
  }

  // Every session a run was to switch, with the progress lines of each of its Herdr sessions.
  function ranSessions(found, runner, running) {
    const lines = found.job.groups.map((group, index) => readLines(path.join(found.dir, `progress-${index}.jsonl`)));
    const sessions = found.job.groups.flatMap((group, index) => group.panes.map((pane) => sessionView(found, { group, index, pane }, lines[index], runner, running)));
    return { sessions, lines };
  }

  // What the runs before this one, of the last day, left to finish by hand: a new press must not take those steps off the page. A pane that a later
  // run took is that run's to report; one it never started on (waiting, not started, skipped) it has not taken. Where an earlier run saved a draft
  // stays listed even then, without that run's old steps: nothing else on the page names it. An earlier run is over: no press starts while one is going.
  function leftBefore(sessions, earlierNames) {
    const paneOf = (view) => `${view.herdr_session}|${view.pane_id}`;
    const takenIn = (views) => views.filter((view) => !['waiting', 'not_started', 'skipped'].includes(view.state)).map(paneOf);
    const taken = new Set(takenIn(sessions));
    const left = [];
    for (const name of earlierNames) {
      const earlier = readJob(name);
      if (!earlier) continue;
      if (now().getTime() - Date.parse(earlier.job.created) > RECENT_MS) break;
      const views = ranSessions(earlier, readJson(path.join(earlier.dir, 'state.json')) || {}, false).sessions;
      for (const view of views) {
        const resume = taken.has(paneOf(view)) ? [] : view.resume;
        if (!view.draft_left && (view.state === 'switched' || !resume.length)) continue;
        left.push({ ...view, resume, confirmed: false, earlier: name, why: `Left from an earlier run to ${earlier.job.to}. ${view.why}`.trim() });
      }
      for (const pane of takenIn(views)) taken.add(pane);
    }
    return left;
  }

  function status() {
    const [latest, ...earlierNames] = jobNames();
    const found = latest ? readJob(latest) : null;
    if (!found) return { job: null };
    const { dir, job } = found;
    const runner = readJson(path.join(dir, 'state.json')) || {};
    const running = !runner.finished_at && alive(dir, runner);
    if (!running && now().getTime() - Date.parse(job.created) > RECENT_MS) return { job: null };
    const { sessions, lines } = ranSessions(found, runner, running);
    for (const row of job.sessions.filter((item) => item.action === 'skip')) {
      sessions.push({ herdr_session: row.herdr_session, pane_id: row.pane_id, id: row.id, label: row.label, confirmed: false, state: 'skipped', step: null, why: row.why, fix: row.fix, typed: [], resume: [] });
    }
    sessions.push(...leftBefore(sessions, earlierNames));
    const kit = [...new Set(lines.flat().filter((line) => line.event === 'end').flatMap((line) => (Array.isArray(line.kit_added) ? line.kit_added : [])))];
    return {
      job: {
        id: path.basename(dir), to: job.to, created: job.created, finished_at: runner.finished_at || null,
        state: running ? 'running' : runner.finished_at ? 'finished' : 'stopped', sessions, kit_added: kit.map((name) => (Object.prototype.hasOwnProperty.call(KIT_WORDS, name) ? KIT_WORDS[name] : scrub(String(name), 80))),
      },
    };
  }

  // The press. It names the plan, the account and the sessions the page showed as switching; all three must match what the preview answered.
  function start({ plan, to, sessions }) {
    const held = plans.get(plan);
    if (!held || now().getTime() - held.at > PLAN_TTL_MS) {
      plans.delete(plan);
      throw new AdapterError('That preview is old or was already used. Preview again.', 409, 'stale_preview');
    }
    const { planned } = held;
    const keys = planned.groups.flatMap((group) => group.panes.map((pane) => keyOf(group.session, pane.pane_id, pane.id))).sort();
    const named = Array.isArray(sessions) && sessions.every((item) => typeof item === 'string') ? [...sessions].sort() : null;
    if (to !== planned.to || JSON.stringify(named) !== JSON.stringify(keys)) {
      throw new AdapterError('The confirmation does not name what the preview showed. Preview again.', 409, 'confirm_mismatch');
    }
    if (status().job?.state === 'running') throw new AdapterError('A switch is already running. Wait for it to end.', 409, 'switch_running');
    plans.delete(plan);
    const created = now();
    const id = `switch-${created.toISOString().replace(/[-:]/g, '').slice(0, 15)}Z-${crypto.randomBytes(3).toString('hex')}`;
    const dir = path.join(jobsDir, id);
    fs.mkdirSync(jobsDir, { recursive: true, mode: 0o700 });
    fs.mkdirSync(dir, { mode: 0o700 });
    const job = { id, to: planned.to, created: created.toISOString(), python: planned.python, tool: planned.tool, sessions: planned.rows, groups: planned.groups };
    fs.writeFileSync(path.join(dir, 'job.json'), JSON.stringify(job), { mode: 0o600, flag: 'wx' });
    const log = fs.openSync(path.join(dir, 'runner.log'), 'wx', 0o600);
    try {
      // Its own session and no pipe back to this server, so stopping or restarting the server leaves it running.
      const child = spawnProcess(process.execPath, [RUNNER, dir], { detached: true, stdio: ['ignore', 'ignore', log], env: childEnv(env) });
      child.on('error', () => {});
      if (!child.pid) throw new AdapterError('The switch could not be started. Nothing was typed.', 500, 'spawn_failed');
      fs.writeFileSync(path.join(dir, 'runner.pid'), String(child.pid), { mode: 0o600, flag: 'wx' });
      child.unref();
    } finally {
      fs.closeSync(log);
    }
    return { job: id };
  }

  return { preview, start, status };
}

module.exports = { createSwitchRuns, typedSoFar, STEPS };
