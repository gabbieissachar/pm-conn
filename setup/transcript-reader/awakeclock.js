'use strict';

// A clock for judging how long something has gone on, that leaves out the time the machine slept.
//
// Why: a laptop that sleeps with a rebuild under way stops the reader's worker (a Python process, and its heartbeat) along with the server, and the clocks the
// server reads go on counting. At the wake the server's first look finds a worker that "said nothing for 1,006 s" and a rebuild of the same age, and ends a
// worker that is fine; the next page then starts a cold one (70 to 86 CPU-seconds) and the pages are behind by the whole sleep. The reader's log of 4 December
// 2026 has three such kills among its six (reader-sync-speed report, section 4), each in the second the lid was opened.
//
// No clock of Node's stops during a sleep here: Date.now() counts it, and so does process.hrtime (libuv 1.53 reads CLOCK_MONOTONIC_RAW on macOS, which runs through
// sleep: checked on 6 December against the time since boot, 342,052 s by kern.boottime and 342,055 s by process.hrtime, while Python's time.monotonic, which stops
// in sleep, said 309,000). So a sleep is read from how the clock behaves instead: a timer that is due every `tickMs` and has not run for much longer than that means
// the process was not running, and the whole gap is taken out of what the clock reports (how much of it the process ran for is not known, and a clock that stands still
// across it is the side that never ends a worker that is fine). It is also taken out when anything reads the clock after such a gap, before the timer has had its turn, so
// the first look after a wake never sees the sleep whichever of the two runs first.
//
// A process that was stopped for another reason (Ctrl+Z, a debugger) or held by one long synchronous call is read the same way, which is right: nothing was running
// to be judged. A gap of up to `toleranceMs` beyond a tick is ordinary delay and counts.

// Milliseconds on a clock that does not go back (Node's own, whatever it does in a sleep).
const monotonicMs = () => Number(process.hrtime.bigint() / 1000000n);

function create({ base = monotonicMs, tickMs = 1000, toleranceMs = 2000, timer = true } = {}) {
  let last = base();
  let slept = 0;

  // The base clock now, having taken out any gap since the last look at it that is longer than a tick and its tolerance. Every read of the clock is a look, as the timer is.
  function look() {
    const t = base();
    const gap = t - last;
    if (gap > tickMs + toleranceMs) slept += gap;
    last = t;
    return t;
  }

  const interval = timer ? setInterval(look, tickMs) : null;
  if (interval && interval.unref) interval.unref();

  return {
    // Milliseconds since an arbitrary start, not counting the sleeps seen so far: for ages and silences, not for the time of day.
    now: () => look() - slept,
    // The time left out so far.
    sleptMs: () => { look(); return slept; },
    stop: () => { if (interval) clearInterval(interval); },
  };
}

// The one clock of this process: a sleep stops everything in it at once, so what is counted should not differ from one reader of the clock to another.
let shared = null;
const processClock = () => shared || (shared = create());

module.exports = { create, processClock, monotonicMs };
