'use strict';

// Tests for the clock that leaves out a sleep (awakeclock.js). Run: node --test setup/transcript-reader/awakeclock.test.js
// The clock under test is given a base clock of the test's own, so a sleep is a jump of that clock, and no real time passes and nothing is slept.

const test = require('node:test');
const assert = require('node:assert/strict');
const awakeclock = require('./awakeclock');

// A base clock the test moves, as a machine's clock is moved by time passing (`run`: the process runs and looks at the clock every second, as a timer would)
// and by a sleep (`sleep`: the clock counts it and nothing runs).
function machine(options = {}) {
  let time = 5000;
  const clock = awakeclock.create({ base: () => time, timer: false, ...options });
  return {
    clock,
    run: (ms, step = 1000) => { for (let left = ms; left > 0; left -= step) { time += Math.min(step, left); clock.now(); } },
    sleep: (ms) => { time += ms; },
    advance: (ms) => { time += ms; },
  };
}

test('ordinary time passes at its own pace: seconds that were run through are all counted', () => {
  const m = machine();
  const start = m.clock.now();
  m.run(60 * 1000);
  assert.equal(m.clock.now() - start, 60 * 1000);
  assert.equal(m.clock.sleptMs(), 0);
});

test('a sleep is not counted: a clock that ran for a minute, slept twenty and ran for a minute is two minutes older, not twenty-two', () => {
  const m = machine();
  const start = m.clock.now();
  m.run(60 * 1000);
  m.sleep(20 * 60 * 1000);
  m.run(60 * 1000);
  const aged = m.clock.now() - start;
  // (the second the process ran just before it looked at the clock again goes with the sleep: a tick at most, for each sleep)
  assert.ok(aged <= 120 * 1000 && aged >= 119 * 1000, `two minutes, not twenty-two: ${aged}`);
  assert.equal(m.clock.sleptMs(), 20 * 60 * 1000 + 1000, 'the sleep is what was taken out');
});

test('the first read after a wake already leaves the sleep out, before any timer has run: whichever looks first sees the same', () => {
  const m = machine();
  const before = m.clock.now();
  m.sleep(1006 * 1000);
  const first = m.clock.now();
  assert.equal(first - before, 0, 'the read at the wake is where the clock was, not 1,006 s on');
});

test('several short sleeps add up, and a nap of 53 seconds is left out too', () => {
  const m = machine();
  const start = m.clock.now();
  for (let i = 0; i < 3; i += 1) { m.run(5000); m.sleep(53 * 1000); }
  m.run(5000);
  const aged = m.clock.now() - start;
  assert.ok(aged <= 20 * 1000 && aged >= 17 * 1000, `twenty seconds of running (a tick lost to each sleep at most), not 180: ${aged}`);
  assert.equal(m.clock.sleptMs(), 3 * 54 * 1000);
});

test('a delay within the tolerance is ordinary time: a busy process that looks late is not taken for a sleeper', () => {
  const m = machine({ tickMs: 1000, toleranceMs: 2000 });
  const start = m.clock.now();
  m.advance(2900);   // a late look: a tick and nearly all its tolerance
  m.clock.now();
  m.advance(1000);
  assert.equal(m.clock.now() - start, 3900);
  assert.equal(m.clock.sleptMs(), 0);
});

test('a time that goes past the tolerance is a gap in the running, and the whole of it is taken out', () => {
  const m = machine({ tickMs: 1000, toleranceMs: 2000 });
  const start = m.clock.now();
  m.advance(10 * 1000);
  assert.equal(m.clock.now() - start, 0, 'the clock stood still across the ten seconds');
  assert.equal(m.clock.sleptMs(), 10 * 1000);
});

test('a base clock that already stops while the machine sleeps is left as it is: there is no gap to see', () => {
  const m = machine();
  const start = m.clock.now();
  m.run(30 * 1000);
  // (the base did not move during the sleep: nothing to do here but go on)
  m.run(30 * 1000);
  assert.equal(m.clock.now() - start, 60 * 1000);
  assert.equal(m.clock.sleptMs(), 0);
});

test('the timer looks at the clock every tick, without anyone reading it, and stop() ends it', async () => {
  let looks = 0;
  const clock = awakeclock.create({ base: () => { looks += 1; return 1000; }, tickMs: 10, timer: true });
  try {
    // Waits for the looks, not for a fixed time: on a machine busy with other suites a 120 ms wait gave the 10 ms timer only 2 turns.
    for (const end = Date.now() + 10000; looks < 4 && Date.now() < end;) await new Promise((resolve) => setTimeout(resolve, 10));
    assert.ok(looks >= 4, `looked ${looks} times`);
  } finally { clock.stop(); }
  const after = looks;
  await new Promise((resolve) => setTimeout(resolve, 60));
  assert.equal(looks, after, 'no more looks once stopped');
});

test('the process has one clock, and its base is a clock that does not go back', () => {
  assert.equal(awakeclock.processClock(), awakeclock.processClock());
  const a = awakeclock.monotonicMs();
  const b = awakeclock.monotonicMs();
  assert.ok(Number.isInteger(a) && b >= a);
  assert.ok(awakeclock.processClock().now() >= 0);
});
