'use strict';

// The process runner the reader's server uses for a rebuild run by one reader.py and for every Herdr call (setup/herdr-organizer/adapter.js, defaultRunner).
// Run: node --test setup/transcript-reader/runner.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { defaultRunner } = require('../herdr-organizer/adapter');

test('a command that ends answers with its exit code and what it wrote', async () => {
  const answer = await defaultRunner('sh', ['-c', 'echo out; echo err >&2; exit 3'], { env: process.env, timeoutMs: 5000 });
  assert.equal(answer.code, 3);
  assert.equal(answer.stdout, 'out\n');
  assert.equal(answer.stderr, 'err\n');
  assert.equal(answer.timedOut, false);
});

test('a command that runs too long is killed and answered as timed out', async () => {
  const started = Date.now();
  const answer = await defaultRunner('sh', ['-c', 'echo begun; sleep 30'], { env: process.env, timeoutMs: 200 });
  assert.equal(answer.timedOut, true);
  assert.ok(Date.now() - started < 5000, 'not after the thirty seconds it would have taken');
});

test('a command whose child holds the pipes open after it is killed is still answered, a moment after the kill (a hung rebuild held every later one for good)', async (t) => {
  // The shell is killed at the limit; the sleep it started keeps the shell's output pipes open for thirty seconds, so 'close' does not come for that long.
  // The limit and the moment after it are reached by hand (the runner's two timers, mocked), once the shell has written and started the sleep. Waiting for them on the clock made the test
  // depend on how fast a shell starts: with 160 busy loops beside it, the shell was killed at 200 ms before it had written, and "what it wrote before is kept" failed ('' !== 'begun\n') in
  // 3 of 12 runs. How long a process takes to start is not what this checks.
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'runner-held-'));
  const started = path.join(dir, 'sleep.pid');
  let answered = null;
  const running = defaultRunner('sh', ['-c', 'echo begun; sleep 30 & echo $! > "$1"; wait', 'sh', started], { env: process.env, timeoutMs: 200 }).then((answer) => { answered = answer; return answer; });
  let sleeper = null;
  try {
    // The shell has written, and its sleep is running (its process id is in the file): the end of the wait is that state, not a time.
    await new Promise((resolve, reject) => {
      const end = Date.now() + 120000;
      const look = setInterval(() => {
        const text = fs.existsSync(started) ? fs.readFileSync(started, 'utf8') : '';
        if (/^\d+\n$/.test(text)) { sleeper = Number(text); clearInterval(look); resolve(); } else if (Date.now() > end) { clearInterval(look); reject(new Error('the shell did not start its sleep')); }
      }, 5);
    });
    await new Promise((resolve) => setImmediate(resolve));  // a turn of the loop, so what the shell wrote (before it wrote the file) has been read
    t.mock.timers.tick(200);  // the limit: the shell is killed
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(answered, null, 'not answered by the kill: the sleep holds the pipes, so the run does not end');
    process.kill(sleeper, 0);  // and the sleep is still running
    t.mock.timers.tick(1000);  // the moment after the kill
    await new Promise((resolve) => setImmediate(resolve));
    assert.notEqual(answered, null, 'answered a moment after the kill, though the sleep still holds the pipes');
    process.kill(sleeper, 0);  // answered with the sleep still running, not when it ended
    assert.equal(answered.timedOut, true);
    assert.equal(answered.stdout, 'begun\n', 'what it wrote before is kept');
  } finally {
    if (sleeper) { try { process.kill(sleeper, 'SIGKILL'); } catch { /* it has ended */ } }
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
