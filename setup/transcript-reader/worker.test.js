'use strict';

// Tests for the reader.py that stays running (worker.js). Run: node --test setup/transcript-reader/worker.test.js
// The program on the other end is a small script of this test's own that speaks the same lines, so no reader.py or log is touched.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { create } = require('./worker');

// Answers each request line { id, args } with { id, code, output }. args[0] says what it does:
//   pid        answers with its process id        slow <ms>  answers after that long         exit  dies without answering
//   garbage    answers with a line that is not JSON      wrong  answers with another id      fail  answers with exit code 1
function fakeProgram() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'worker-test-'));
  const script = path.join(dir, 'program.js');
  fs.writeFileSync(script, `
    // FAKE_BEAT_MS: says hello when it starts and beats at that interval, as reader.py does; FAKE_START_MS: takes that long to start (a cold start on a busy machine).
    const beatMs = Number(process.env.FAKE_BEAT_MS || 0), startMs = Number(process.env.FAKE_START_MS || 0);
    let beater = null;
    const say = (line) => process.stdout.write(JSON.stringify(line) + '\\n');
    const begin = () => {
      if (beatMs) { say({ hello: true, pid: process.pid }); beater = setInterval(() => say({ beat: true }), beatMs); }
      process.stdin.on('data', onData);
      process.stdin.on('end', () => process.exit(0));
    };
    let buffer = '';
    const onData = (chunk) => {
      buffer += chunk;
      for (let at = buffer.indexOf('\\n'); at >= 0; at = buffer.indexOf('\\n')) {
        const request = JSON.parse(buffer.slice(0, at)); buffer = buffer.slice(at + 1);
        const [what, arg] = request.args;
        const reply = (extra) => process.stdout.write(JSON.stringify({ id: request.id, code: 0, output: '', ...extra }) + '\\n');
        if (what === 'pid') reply({ output: String(process.pid) });
        else if (what === 'slow') setTimeout(() => reply({ output: 'slow ' + arg }), Number(arg));
        else if (what === 'exit') { process.stderr.write('the program fell over\\n'); process.exit(3); }
        else if (what === 'garbage') process.stdout.write('not json\\n');
        else if (what === 'wrong') process.stdout.write(JSON.stringify({ id: request.id + 100, code: 0, output: '' }) + '\\n');
        else if (what === 'fail') reply({ code: 1, output: 'Traceback\\nValueError: broken\\n' });
        else if (what === 'hang') clearInterval(beater);                       // stops beating and never answers
        else if (what === 'mute') { clearInterval(beater); reply({ output: 'muted' }); }   // answers, then stops beating
        else reply({ output: what });
      }
    };
    startMs ? setTimeout(begin, startMs) : begin();`);
  return { dir, command: process.execPath, args: [script] };
}

function make(options = {}, env = {}) {
  const program = fakeProgram();
  const worker = create({ command: program.command, args: program.args, cwd: program.dir, env: { ...process.env, ...env }, ...options });
  return worker;
}

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

// A process ends some time after the worker lets go of it, and how long depends on how busy the machine is (the whole suite
// runs many files at once). So a test waits for the condition itself, up to a limit it can only reach when something is wrong,
// rather than sleeping for a fixed time and looking once.
async function until(condition, what, limitMs = 10000) {
  const started = Date.now();
  while (!condition()) {
    if (Date.now() - started > limitMs) assert.fail('still not true after ' + limitMs + ' ms: ' + what);
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

test('a request is answered with the exit code and the output, as a one-shot run would give them', async () => {
  const worker = make();
  try {
    assert.deepEqual(await worker.run(['hello']), { code: 0, stdout: 'hello', stderr: '', timedOut: false });
    const failed = await worker.run(['fail']);
    assert.equal(failed.code, 1);
    assert.equal(failed.stdout, 'Traceback\nValueError: broken\n');
    assert.equal(failed.crashed, undefined, 'a build that fails is not a worker that failed');
    assert.equal(worker.running(), true);
  } finally { worker.stop(); }
});

test('one process serves every request, one at a time and in the order they came', async () => {
  const worker = make();
  try {
    const pids = new Set();
    const answers = await Promise.all([worker.run(['slow', '60']), worker.run(['pid']), worker.run(['slow', '10']), worker.run(['pid'])]);
    assert.deepEqual(answers.map((a) => a.stdout).filter((text) => text.startsWith('slow')), ['slow 60', 'slow 10']);
    for (const answer of answers) if (/^\d+$/.test(answer.stdout)) pids.add(answer.stdout);
    assert.equal(pids.size, 1, 'the same process');
  } finally { worker.stop(); }
});

test('a request that takes longer than allowed ends the worker, and the next request starts a new one', async () => {
  const worker = make({ timeoutMs: 20000 });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    const slow = await worker.run(['slow', '5000'], { timeoutMs: 100 });
    assert.equal(slow.timedOut, true);
    assert.equal(slow.crashed, undefined, 'a timeout is the build\'s, reported as the one-shot run reports it');
    await until(() => !alive(first), 'the stuck process is gone');
    const second = Number((await worker.run(['pid'])).stdout);
    assert.notEqual(second, first);
  } finally { worker.stop(); }
});

test('a worker that dies, answers with something that is not a reply, or cannot start is reported as crashed, and left alone for a while', async () => {
  let clock = 1000;
  for (const [what, message] of [['exit', /fell over/], ['garbage', /something other than its reply/], ['wrong', /something other than its reply/]]) {
    const worker = make({ brokenMs: 5000, now: () => clock });
    try {
      const crashed = await worker.run([what]);
      assert.equal(crashed.crashed, true, what);
      assert.equal(crashed.code, -1);
      assert.match(crashed.stderr, message);
      const held = await worker.run(['pid']);
      assert.equal(held.crashed, true, 'not started again within the time it is left alone');
      assert.match(held.stderr, /not running/);
      clock += 6000;
      const again = await worker.run(['pid']);
      assert.equal(again.crashed, undefined, 'tried again once that time is over');
      assert.match(again.stdout, /^\d+$/);
    } finally { worker.stop(); }
  }
  const missing = create({ command: path.join(os.tmpdir(), 'no-such-program-' + process.pid), args: [], env: process.env, brokenMs: 5000, now: () => clock });
  const answer = await missing.run(['hello']);
  assert.equal(answer.crashed, true);
  missing.stop();
});

test('an idle worker is ended, and the next request starts another', async () => {
  const worker = make({ idleMs: 60 });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    assert.equal(worker.running(), true);
    await until(() => !worker.running(), 'the idle worker is let go');
    await until(() => !alive(first), 'the idle process is gone');
    assert.notEqual(Number((await worker.run(['pid'])).stdout), first);
  } finally { worker.stop(); }
});

test('an idle worker is kept while a page is open (keepWarm), and ended once none is', async () => {
  let page = true;
  const worker = make({ idleMs: 40, keepWarm: () => page });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    await new Promise((resolve) => setTimeout(resolve, 250));  // several idle periods
    assert.equal(worker.running(), true, 'a page is open: the warm worker stays');
    assert.equal(Number((await worker.run(['pid'])).stdout), first, 'and answers the next request itself');
    page = false;
    await until(() => !worker.running(), 'the worker is let go once no page is open');
    await until(() => !alive(first), 'its process is gone');
  } finally { worker.stop(); }
});

test('a worker that has served many requests is replaced, so what it holds in memory stays small', async () => {
  const worker = make({ maxRequests: 3 });
  try {
    const pids = [];
    for (let i = 0; i < 7; i += 1) pids.push((await worker.run(['pid'])).stdout);
    assert.deepEqual([...new Set(pids)].length, 3, 'a new process after each three');
    assert.equal(pids[0], pids[2]);
    assert.notEqual(pids[2], pids[3]);
  } finally { worker.stop(); }
});

test('stopping ends the process, answers what waits, and takes no more', async () => {
  const worker = make();
  const pid = Number((await worker.run(['pid'])).stdout);
  const waiting = worker.run(['slow', '5000']);
  await new Promise((resolve) => setTimeout(resolve, 50));
  worker.stop();
  const answer = await waiting;
  assert.equal(answer.crashed, true);
  await until(() => !alive(pid), 'the stopped process is gone');
  assert.equal((await worker.run(['pid'])).crashed, true);
});

// ---------------------------------------------------------------------------------------- a slow worker is told from a stuck one

test('a build that is slow but keeps saying the worker is alive is left to finish, however long it takes', async () => {
  const lines = [];
  const worker = make({ heartbeat: true, silenceMs: 250, checkMs: 20, timeoutMs: 20000, log: (line) => lines.push(line) }, { FAKE_BEAT_MS: '40' });
  try {
    const answer = await worker.run(['slow', '900']);   // several times the silence it would be allowed, and past the minute the server used to allow when scaled up
    assert.equal(answer.timedOut, false);
    assert.equal(answer.stdout, 'slow 900');
    assert.equal(worker.running(), true, 'the same worker, not replaced');
  } finally { worker.stop(); }
});

test('a worker that goes silent while a request waits is ended after its silence, not after the whole limit, and the next request starts another', async () => {
  const lines = [];
  const worker = make({ heartbeat: true, silenceMs: 200, checkMs: 20, timeoutMs: 60000, log: (line) => lines.push(line) }, { FAKE_BEAT_MS: '30' });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    const started = Date.now();
    const stuck = await worker.run(['hang']);
    assert.equal(stuck.crashed, true, 'a silent worker is the worker\'s failure, not the build\'s: the caller runs the rebuild in a reader.py of its own');
    assert.equal(stuck.replaced, true);
    assert.match(stuck.why, /said nothing for \d+ s and a request waited on it/);
    assert.ok(Date.now() - started < 5000, 'noticed long before the limit of a minute');
    await until(() => !alive(first), 'the stuck process is gone');
    const next = await worker.run(['pid']);
    assert.equal(next.crashed, undefined, 'not left alone for a minute as a worker that died is: the next request starts another at once');
    assert.notEqual(Number(next.stdout), first);
    assert.ok(lines.some((line) => /ended, it said nothing for/.test(line)), 'the log says it: ' + lines.join(' | '));
  } finally { worker.stop(); }
});

test('an idle worker that goes silent is replaced at once, so the next request does not start by waiting on it', async () => {
  const worker = make({ heartbeat: true, silenceMs: 200, checkMs: 20, idleMs: 60000 }, { FAKE_BEAT_MS: '30' });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    assert.equal((await worker.run(['mute'])).stdout, 'muted');
    await until(() => !worker.running(), 'the silent idle worker is let go');
    await until(() => !alive(first), 'its process is gone');
    assert.notEqual(Number((await worker.run(['pid'])).stdout), first);
  } finally { worker.stop(); }
});

test('a worker that has not said hello when it was allowed to start is ended, and so is a worker whose one request goes on past its limit while it beats', async () => {
  const slowStart = make({ heartbeat: true, startMs: 150, silenceMs: 5000, checkMs: 20 }, { FAKE_BEAT_MS: '30', FAKE_START_MS: '3000' });
  try {
    const answer = await slowStart.run(['pid']);
    assert.equal(answer.crashed, true);
    assert.match(answer.why, /had not started/);
  } finally { slowStart.stop(); }
  const endless = make({ heartbeat: true, silenceMs: 5000, checkMs: 20, timeoutMs: 300 }, { FAKE_BEAT_MS: '30' });
  try {
    const answer = await endless.run(['slow', '5000']);
    assert.equal(answer.timedOut, true);
    assert.match(answer.why, /took over/);
  } finally { endless.stop(); }
});

test('a cold start that takes longer than the old minute is waited for: the worker says hello and answers', async () => {
  const worker = make({ heartbeat: true, startMs: 5000, silenceMs: 5000, checkMs: 20 }, { FAKE_BEAT_MS: '30', FAKE_START_MS: '400' });
  try {
    const answer = await worker.run(['hello']);
    assert.equal(answer.timedOut, false);
    assert.equal(answer.stdout, 'hello');
  } finally { worker.stop(); }
});

test('without a heartbeat only the limit of one request applies (a program that does not beat is not judged by its silence)', async () => {
  const worker = make({ heartbeat: false, silenceMs: 50, startMs: 50, checkMs: 20, timeoutMs: 20000 });
  try {
    const answer = await worker.run(['slow', '400']);
    assert.equal(answer.timedOut, false);
    assert.equal(answer.stdout, 'slow 400');
  } finally { worker.stop(); }
});

test('what happens to the worker is a line in the log: started, ready, a slow request, ended and why', async () => {
  const lines = [];
  const worker = make({ heartbeat: true, slowMs: 150, checkMs: 20, idleMs: 60, log: (line) => lines.push(line) }, { FAKE_BEAT_MS: '30' });
  try {
    await worker.run(['slow', '300']);
    await until(() => !worker.running(), 'the idle worker is let go');
    const text = lines.join('\n');
    assert.match(text, /Worker \d+: started/);
    assert.match(text, /Worker \d+: ready \d+ s after it was run/);
    assert.match(text, /Worker \d+: a request took \d+ s/);
    assert.match(text, /Worker \d+: ended, idle/);
  } finally { worker.stop(); }
});

test('a worker that dies by itself is a line in the log, with what it said last and whether a request waited on it', async () => {
  const lines = [];
  const worker = make({ log: (line) => lines.push(line) });
  try {
    const answer = await worker.run(['exit']);
    assert.equal(answer.crashed, true);
    assert.ok(lines.some((line) => /stopped by itself \(the program fell over\) while a request waited on it/.test(line)), lines.join(' | '));
  } finally { worker.stop(); }
});

test('replace ends the worker the caller gave up on, answers what waits on it, and the next request starts another', async () => {
  const lines = [];
  const worker = make({ log: (line) => lines.push(line) });
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    const waiting = worker.run(['slow', '5000']);
    await new Promise((resolve) => setTimeout(resolve, 100));
    worker.replace('a rebuild did not end');
    const answer = await waiting;
    assert.equal(answer.timedOut, true);
    await until(() => !alive(first), 'the replaced process is gone');
    assert.notEqual(Number((await worker.run(['pid'])).stdout), first);
    assert.ok(lines.some((line) => /ended, a rebuild did not end/.test(line)));
  } finally { worker.stop(); }
});

// ---------------------------------------------------------------------------------------- a laptop that sleeps is not a stuck worker

// What closing the lid does to a running program (the reader's log of 4 December, three of six worker kills): while the machine sleeps nothing runs, the worker's beats included,
// and the clocks the program reads go on counting. On this Mac that is true of Date.now() and of Node's own monotonic clock (process.hrtime), so a sleep is a jump of both.
// The jump stays, as a sleep's does; the function it returns takes it away again once the test is over.
function sleptFor(ms) {
  const wall = Date.now;
  const mono = process.hrtime.bigint;
  Date.now = () => wall() + ms;
  process.hrtime.bigint = () => mono() + BigInt(ms) * 1000000n;
  return () => { Date.now = wall; process.hrtime.bigint = mono; };
}
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const minutes = (count) => count * 60 * 1000;

test('a laptop that sleeps while a request waits does not end a worker that beats: the sleep is not silence', async () => {
  const lines = [];
  const worker = make({ heartbeat: true, silenceMs: 1500, checkMs: 20, timeoutMs: minutes(600), log: (line) => lines.push(line) }, { FAKE_BEAT_MS: '30' });
  let wake = () => {};
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    const waiting = worker.run(['slow', '500']);
    await pause(100);
    wake = sleptFor(minutes(20));
    const answer = await waiting;
    assert.equal(answer.crashed, undefined, 'the worker is the one it was: ' + JSON.stringify(answer) + ' | ' + lines.join(' | '));
    assert.equal(answer.stdout, 'slow 500');
    assert.equal(worker.running(), true);
    assert.equal(Number((await worker.run(['pid'])).stdout), first, 'and it answers the next request itself');
    assert.ok(!lines.some((line) => /ended/.test(line)), lines.join(' | '));
  } finally { wake(); worker.stop(); }
});

test('a laptop that sleeps while a request waits does not make the request older than its limit', async () => {
  const worker = make({ heartbeat: true, silenceMs: minutes(600), checkMs: 20, timeoutMs: minutes(10) }, { FAKE_BEAT_MS: '30' });
  let wake = () => {};
  try {
    const waiting = worker.run(['slow', '500']);
    await pause(100);
    wake = sleptFor(minutes(20));   // twice the limit of one request
    const answer = await waiting;
    assert.equal(answer.timedOut, false, 'not a build that went on past its limit: ' + JSON.stringify(answer));
    assert.equal(answer.stdout, 'slow 500');
  } finally { wake(); worker.stop(); }
});

test('a laptop that sleeps while the worker idles does not end it as silent, so the next request does not start cold', async () => {
  const worker = make({ heartbeat: true, silenceMs: 1500, checkMs: 20, idleMs: minutes(600) }, { FAKE_BEAT_MS: '30' });
  let wake = () => {};
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    wake = sleptFor(minutes(1));   // the 53-second nap of 4 December ended a warm worker like this
    await pause(300);
    assert.equal(worker.running(), true, 'the idle worker is still there after the wake');
    assert.equal(Number((await worker.run(['pid'])).stdout), first);
  } finally { wake(); worker.stop(); }
});

test('after a sleep a worker that really goes silent is still ended after its own silence, and the log counts the silence, not the sleep', async () => {
  const lines = [];
  const worker = make({ heartbeat: true, silenceMs: 1500, checkMs: 20, timeoutMs: minutes(600), log: (line) => lines.push(line) }, { FAKE_BEAT_MS: '30' });
  let wake = () => {};
  try {
    const first = Number((await worker.run(['pid'])).stdout);
    wake = sleptFor(minutes(20));
    await pause(150);   // the first looks after the wake
    assert.equal(Number((await worker.run(['pid'])).stdout), first, 'still the same worker after the wake');
    const started = Date.now();
    const stuck = await worker.run(['hang']);
    assert.equal(stuck.crashed, true);
    assert.match(stuck.why, /said nothing for \d+ s and a request waited on it/);
    assert.ok(!/\d{3,} s/.test(stuck.why), 'it names its own few seconds of silence, not the sleep: ' + stuck.why);
    assert.ok(Date.now() - started < 30000, 'ended after its silence, not never');
    await until(() => !alive(first), 'the stuck process is gone');
  } finally { wake(); worker.stop(); }
});
