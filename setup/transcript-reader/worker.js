'use strict';

// A reader.py that stays running (`reader.py worker`), so that the rebuild a changed log starts does not begin by reading every
// folder and log head on the machine again. The server sends it the same arguments it would give reader.py by hand, one JSON
// line each, and reads one JSON line back: { id, code, output }. One request at a time, in the order they came.
//
// It never makes a rebuild fail that would not have failed alone: a worker that cannot start, dies, or answers with something
// other than its reply is reported as `crashed`, and the caller runs reader.py once, the way it always did. An idle worker is ended
// (unless keepWarm says a page is still open: a worker started cold takes 10 to 20 s for its first build on a reading list of the
// owner's size, against 1 to 2.5 s for one that holds what the last build read), and a busy one is replaced after a number of
// requests, so what it holds in memory stays small.
//
// How a stuck worker is told from a slow one (the owner, 2026-11-25: leader-demo's page stopped updating for 34 minutes, in Conn, in a browser
// tab and on the phone, while the machine's load average was 36). A request used to have one limit, a minute from its start, after which
// the worker was killed and the next request started a cold one: on a machine where a cold start and its first build took more than a minute,
// every attempt was killed just before it finished, and the page never updated, with nothing in any log. Now a worker that says it is alive
// (`heartbeat`: it writes { hello } when it starts and { beat } every few seconds, even while it builds) is judged by its silence, not by how
// long the build takes: it is replaced when it says nothing for `silenceMs` (hung, stopped, dead without its pipe closing), when it has not
// said hello within `startMs` of its start, or when one request has taken `timeoutMs` (a build that never ends while the worker still beats).
// A slow build on a busy machine is left to finish. Every start, end and replacement is a line in the log (`log`), so the next freeze leaves evidence.
//
// Silence and the age of a request are counted on a clock that leaves out the time the machine slept (`now`, awakeclock.js), not on the wall clock. A laptop that sleeps stops the worker
// and its beats along with this process, and the wall clock counts the sleep: at the wake the first look found a worker silent for the whole of it and ended one that was fine, three of
// the six kills the log shows for 4 December 2026, each followed by a cold start. A worker that said nothing for 30 s of running time is still replaced as before.

const { spawn } = require('child_process');
const awakeclock = require('./awakeclock');

const IDLE_MS = 10 * 60 * 1000;
const MAX_REQUESTS = 500;
const BROKEN_MS = 60 * 1000;
const SILENCE_MS = 30 * 1000;
const START_MS = 3 * 60 * 1000;
const CEILING_MS = 10 * 60 * 1000;
const SLOW_MS = 30 * 1000;

function create({
  command, args, cwd, env, timeoutMs = CEILING_MS, idleMs = IDLE_MS, maxRequests = MAX_REQUESTS, brokenMs = BROKEN_MS, spawnProcess = spawn, now = awakeclock.processClock().now, keepWarm = () => false,
  heartbeat = false, silenceMs = SILENCE_MS, startMs = START_MS, checkMs = 1000, slowMs = SLOW_MS, log = () => {},
}) {
  let child = null;       // { proc, buffer, pending, served, stderr, startedAt, lastWord, spoke, monitor }
  let queue = Promise.resolve();
  let idleTimer = null;
  let brokenAt = 0;
  let nextId = 1;
  let stopped = false;

  const crashed = (message) => ({ code: -1, stdout: '', stderr: message, timedOut: false, crashed: true });
  const seconds = (ms) => Math.max(0, Math.round(ms / 1000));
  const note = (text) => { try { log(text); } catch { /* a log that fails never fails a rebuild */ } };

  function retire(current, kill = false, why = '') {
    if (child === current) child = null;
    clearInterval(current.monitor);
    try { current.proc.stdin.end(); } catch { /* already gone */ }
    if (kill) { try { current.proc.kill('SIGKILL'); } catch { /* gone */ } }
    if (why) note(`Worker ${current.proc.pid || '?'}: ${why}`);
  }

  function settle(current, result) {
    const pending = current.pending;
    if (!pending) return;
    current.pending = null;
    clearTimeout(pending.timer);
    pending.resolve(result);
  }

  // The worker is ended and what waits on it is answered: the one rule for a worker that is stuck, wherever it was noticed. A worker that went silent or never started is the worker's failure, not
  // the build's (a process that is stopped or hung says nothing, whatever it was asked), so what waited on it is answered as crashed and the caller runs the rebuild in a reader.py of its own at
  // once, the way it does for a worker that died; a fresh worker is tried at the next request, not left alone for a minute. A request that went past its limit while the worker beat is the
  // build's failure (a loop): answered as a timeout.
  function giveUp(current, why, workers = false) {
    settle(current, workers ? { ...crashed(`The worker ${why}.`), replaced: true, why } : { code: -1, stdout: '', stderr: '', timedOut: true, why });
    retire(current, true, `ended, ${why}`);
  }

  // Looked at every checkMs while a worker exists: busy or idle, a worker that says it beats and has gone silent is stuck, and so is one that never began.
  function watch(current) {
    const t = now();
    const pending = current.pending;
    if (pending && t - pending.startedAt > pending.allowed) { giveUp(current, `one request took over ${seconds(pending.allowed)} s`); return; }
    if (!heartbeat) return;
    const silent = t - current.lastWord;
    if (current.spoke && silent > silenceMs) giveUp(current, `it said nothing for ${seconds(silent)} s${pending ? ' and a request waited on it' : ' (idle)'}`, true);
    else if (!current.spoke && t - current.startedAt > startMs) giveUp(current, `it had not started ${seconds(t - current.startedAt)} s after it was run`, true);
  }

  function start() {
    let proc;
    try { proc = spawnProcess(command, args, { cwd, env, shell: false, stdio: ['pipe', 'pipe', 'pipe'] }); } catch (error) { note(`Worker: could not be run (${error.message})`); return null; }
    const t = now();
    const current = { proc, buffer: '', pending: null, served: 0, stderr: '', startedAt: t, lastWord: t, spoke: false, monitor: null };
    current.monitor = setInterval(() => watch(current), checkMs);
    if (current.monitor.unref) current.monitor.unref();
    note(`Worker ${proc.pid || '?'}: started`);
    proc.stdout.on('data', (chunk) => {
      current.buffer += chunk.toString('utf8');
      for (let at = current.buffer.indexOf('\n'); at >= 0; at = current.buffer.indexOf('\n')) {
        const line = current.buffer.slice(0, at);
        current.buffer = current.buffer.slice(at + 1);
        let reply = null;
        try { reply = JSON.parse(line); } catch { reply = null; }
        // A worker that is alive says so (hello when it starts, beat while it works): not a reply, but a word.
        if (reply && typeof reply === 'object' && (reply.hello === true || reply.beat === true)) {
          current.lastWord = now();
          if (!current.spoke) { current.spoke = true; note(`Worker ${proc.pid || '?'}: ready ${seconds(current.lastWord - current.startedAt)} s after it was run`); }
          continue;
        }
        if (!reply || !current.pending || reply.id !== current.pending.id) {
          settle(current, crashed('The worker answered with something other than its reply.'));
          retire(current, true, 'ended, it answered with something other than its reply');
          return;
        }
        current.lastWord = now();
        const took = now() - current.pending.startedAt;
        if (took >= slowMs) note(`Worker ${proc.pid || '?'}: a request took ${seconds(took)} s`);
        settle(current, { code: Number.isInteger(reply.code) ? reply.code : 1, stdout: String(reply.output || ''), stderr: '', timedOut: false });
      }
    });
    proc.stderr.on('data', (chunk) => { if (current.stderr.length < 4096) current.stderr += chunk.toString('utf8'); });
    proc.stdin.on('error', () => {});
    const gone = (why) => {
      const message = current.stderr.trim().split('\n').pop() || why;
      const wasChild = child === current;
      // A worker that ended by itself (not one this let go of) is worth a line: what it said last, and whether a request was waiting on it.
      if (wasChild) note(`Worker ${proc.pid || '?'}: stopped by itself (${message})${current.pending ? ' while a request waited on it' : ''}`);
      settle(current, crashed(message));
      clearInterval(current.monitor);
      if (child === current) child = null;
    };
    proc.on('error', (error) => gone(error.message));
    // 'close', not 'exit': 'exit' can come before the last of stderr has been read, which would leave the message empty.
    proc.on('close', () => gone('The worker stopped.'));
    return current;
  }

  function armIdle() {
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if (child && !child.pending) { if (keepWarm()) armIdle(); else retire(child, false, 'ended, idle'); } }, idleMs);
    if (idleTimer.unref) idleTimer.unref();
  }

  function one(argv, allowed) {
    if (stopped) return Promise.resolve(crashed('The worker is stopped.'));
    if (brokenAt && now() - brokenAt < brokenMs) return Promise.resolve(crashed('The worker is not running.'));
    if (!child) child = start();
    if (!child) { brokenAt = now(); return Promise.resolve(crashed('The worker could not start.')); }
    const current = child;
    clearTimeout(idleTimer);
    return new Promise((resolve) => {
      const id = nextId++;
      // The longest one request may take is its own limit when it has one (the caller asked for less or more than the worker's).
      const timer = setTimeout(() => { if (current.pending && current.pending.id === id) giveUp(current, `one request took over ${seconds(allowed)} s`); }, allowed);
      if (timer.unref) timer.unref();
      current.pending = { id, resolve, timer, startedAt: now(), allowed };
      current.served += 1;
      try { current.proc.stdin.write(JSON.stringify({ id, args: argv }) + '\n'); } catch {
        settle(current, crashed('The worker could not be written to.'));
      }
    }).then((result) => {
      // A worker that was replaced for its silence is not left alone for a minute: the next request starts another.
      if (result.crashed && !result.replaced) brokenAt = now(); else brokenAt = 0;
      if (child === current && current.served >= maxRequests) retire(current, false, `ended, it has served ${current.served} requests`);
      else if (child) armIdle();
      return result;
    });
  }

  return {
    // Runs `reader.py <argv>` in the worker: { code, stdout, stderr, timedOut } like a one-shot run, and `crashed: true` when
    // the worker, not the build, failed.
    run: (argv, { timeoutMs: allowed = timeoutMs } = {}) => { const done = queue.then(() => one(argv, allowed)); queue = done.catch(() => {}); return done; },
    // Ends the worker (the server stopping, or a test).
    stop: () => { stopped = true; clearTimeout(idleTimer); if (child) { const current = child; settle(current, crashed('The worker is stopped.')); retire(current); } },
    // Ends the worker the caller has given up waiting on (what the server does with a rebuild that has not ended in a quarter of an hour): the next request starts another.
    replace: (why = 'replaced') => { if (child) { const current = child; settle(current, { code: -1, stdout: '', stderr: '', timedOut: true, why }); retire(current, true, `ended, ${why}`); } },
    running: () => Boolean(child),
  };
}

module.exports = { create, SILENCE_MS, START_MS, CEILING_MS };
