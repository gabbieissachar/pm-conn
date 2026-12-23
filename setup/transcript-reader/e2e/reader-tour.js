#!/usr/bin/env node
'use strict';

// What a tour of conversations costs Conn's Reader pane, through Conn's own web view (`ReaderTourCheck`), for the ways the pane can be set: the embedded page moved in place (the flag off) and
// the live page with a page load for each move to another conversation ("load", what the flag does). A third, "hold" (the live page moved in place that lets go of the conversations it is not showing), was measured through this and not kept (DESIGN). A lab copy of the
// reader on its own port with a fake Herdr (never a real pane, never the owner's server or data): a reading list the size of the owner's (about 85 MB embedded page) and 18 conversations to tour, each with
// its own first eight characters (the reader's address and the Reader pane tell conversations apart by them), the biggest first and a 24-turn one last. Each design is run --runs times, interleaved, because
// WebKit frees the pages it leaves late and at irregular times: one reading is not the level, so every run prints the footprint after each move and every 5 s afterwards. By hand, not part of `node --test`:
//
//   node setup/transcript-reader/e2e/reader-tour.js <new scratch folder> [--runs 3] [--scale 2] [--after 120] [--pause 1.5] [--designs embedded,load]
//
// Needs a built Conn (./build.sh) in the checkout this file is in. Writes <folder>/tour-results.json.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFileSync } = require('child_process');
const { make } = require('./axi');

const args = process.argv.slice(2);
const VALUE_FLAGS = ['--runs', '--scale', '--after', '--pause', '--designs'];
const flag = (name, fallback) => (args.includes(name) ? args[args.indexOf(name) + 1] : fallback);
const runs = Number(flag('--runs', 3)), scale = Number(flag('--scale', 2)), after = Number(flag('--after', 120)), pause = Number(flag('--pause', 1.5));
const designs = flag('--designs', 'embedded,load').split(',');
const folder = path.resolve(args.find((a, i) => !a.startsWith('--') && !VALUE_FLAGS.includes(args[i - 1])) || path.join(require('os').tmpdir(), 'reader-tour-lab'));
process.env.LAB_FILLERS = process.env.LAB_FILLERS || '10';
const { check, startLab, finish } = make('reader-tour');
const iso = (at) => new Date(at).toISOString();
const uuid = () => crypto.randomUUID();
const median = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? s[Math.floor(s.length / 2)] : 0; };
const REPO = path.resolve(__dirname, '..', '..', '..');

const para = (n, k) => `Paragraph ${n} of the reply: the retry job follows the refund rule, and the webhook handler checks the signature before it writes. ${'More words of the same kind to give the reply a realistic weight. '.repeat(k)}`;
function exchange(at, n, cwd) {
  const out = [{ type: 'user', uuid: uuid(), timestamp: iso(at), cwd, message: { role: 'user', content: `Question ${n}: please check the retry job and say what changes. ${'Context of the question. '.repeat(10)}` } }];
  for (let k = 0; k < 5; k += 1) {
    const id = `t${n}-${k}`;
    out.push({ type: 'assistant', timestamp: iso(at + 1000 + k * 500), cwd, message: { role: 'assistant', content: [{ type: 'text', text: `Working note ${k} of turn ${n}.` }, { type: 'tool_use', id, name: 'Bash', input: { command: `grep -rn "retry" src/ | head -${k + 3}` } }] } });
    out.push({ type: 'user', timestamp: iso(at + 1200 + k * 500), cwd, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: 'src/retry.js:12: const retry = 3;\n'.repeat(12) }] } });
  }
  out.push({ type: 'assistant', timestamp: iso(at + 9000), cwd, message: { role: 'assistant', content: [{ type: 'text', text: [para(n, 6), para(n + 1, 6), '- one\n- two\n- three', para(n + 2, 4)].join('\n\n') }] } });
  return out;
}
function writeLog(file, total, cwd, age) {
  const t0 = Date.now() - age * 86400000 - total * 40000;
  let records = [];
  for (let n = 0; n < total; n += 1) records = records.concat(exchange(t0 + n * 40000, n, cwd));
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, records.map((r) => JSON.stringify(r) + '\n').join(''));
}

(async () => {
  const started = await startLab(folder, {});
  const { lab, port, stop } = started;
  const env = { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH };
  // The tour: seven big conversations, ten small ones, and a 24-turn one to end on, each with its own first eight characters.
  const sizes = [...[2400, 1700, 1300, 1000, 500, 200, 60], ...Array(10).fill(90), 12].map((n) => Math.max(2, Math.round(n * scale)));
  const ids = sizes.map((_, n) => `${(0xa0000000 + n * 0x01010101).toString(16)}-0000-4000-8000-${String(n + 1).padStart(12, '0')}`);
  ids.forEach((id, n) => writeLog(path.join(lab.home, '.claude', 'projects', `-lab-tour-${n}`, `${id}.jsonl`), sizes[n], `/lab/tour-${n}`, 1 + n * 0.01));
  // And a reading list the size of the owner's around them (the embedded page holds all of it).
  const others = [];
  for (let n = 0; n < Math.round(60 * Math.min(1, scale / 2 + 0.01)); n += 1) {
    const id = `${(0xb0000000 + n * 0x01010101).toString(16)}-0000-4000-8000-${String(n + 1).padStart(12, '0')}`;
    writeLog(path.join(lab.home, '.claude', 'projects', `-lab-other-${n}`, `${id}.jsonl`), Math.round(180 * scale / 2), `/lab/other-${n}`, 2 + n * 0.01);
    others.push(id);
  }
  const outDir = path.join(lab.repo, 'setup', 'transcript-reader', 'out');
  fs.appendFileSync(path.join(outDir, 'sessions.txt'), [...ids, ...others].map((id) => id + '\n').join(''));
  execFileSync('python3', ['-I', path.join(lab.repo, 'setup', 'transcript-reader', 'reader.py'), 'rebuild'], { env, cwd: lab.repo, timeout: 1800000, stdio: 'ignore' });
  const pageBytes = fs.statSync(path.join(outDir, 'prototype.html')).size;
  process.stdout.write(`      lab: ${(pageBytes / 1e6).toFixed(1)} MB embedded page, ${ids.length} conversations to tour, ${runs} run(s) of ${designs.join(', ')}\n`);
  check(pageBytes > 1e6, 'the lab built its page');
  const results = { lab: { embeddedPageBytes: pageBytes, scale, pause, after, loadAverage: require('os').loadavg()[0] }, runs: [] };
  for (let run = 1; run <= runs; run += 1) {
    for (const design of designs) {
      const out = execFileSync('./run.sh', ['--fixture', '--ui-check'], {
        cwd: REPO, encoding: 'utf8', timeout: 1800000, maxBuffer: 1 << 26,
        env: { ...process.env, CONN_UI_CHECK_ONLY: 'reader-tour', CONN_TEST_DEFAULTS: `reader-tour-${process.pid}`, CONN_READER_TOUR_PAGE: started.page, CONN_READER_TOUR_IDS: ids.join(','), CONN_READER_TOUR_DESIGN: design, CONN_READER_TOUR_PAUSE: String(pause), CONN_READER_TOUR_AFTER: String(after) },
      });
      const line = out.split('\n').find((l) => l.includes('info reader tour design=')) || '';
      const get = (key) => ((line.match(new RegExp(`${key}=(\\S+)`)) || [])[1]);
      const series = JSON.parse((line.match(/after=(\[[^\]]*\])/) || [])[1] || '[]');
      const r = { run, design, complete: get('complete') === 'true', loads: Number(get('loads')), inPlace: Number(get('inPlace')), peak: Number(get('peak')), last: Number(get('last')), lastQuarterMin: Number(get('lastQuarterMin')), lastQuarterMedian: Number(get('lastQuarterMedian')), series };
      results.runs.push(r);
      process.stdout.write(`      run ${run} ${design.padEnd(8)} loads ${String(r.loads).padStart(2)} in place ${String(r.inPlace).padStart(2)}  peak ${String(r.peak).padStart(5)} MB  after: first ${String(series[0]).padStart(5)}  min of last quarter ${String(r.lastQuarterMin).padStart(5)}  median of last quarter ${String(r.lastQuarterMedian).padStart(5)}  last ${String(r.last).padStart(5)}${r.complete ? '' : '   INCOMPLETE'}\n`);
    }
  }
  process.stdout.write('\n      design    runs (median of the last quarter after the tour, MB)    median of runs   worst run (last reading)\n');
  for (const design of designs) {
    const mine = results.runs.filter((r) => r.design === design);
    results[design] = { medianOfRuns: median(mine.map((r) => r.lastQuarterMedian)), worstLast: Math.max(...mine.map((r) => r.last)), runs: mine.map((r) => r.lastQuarterMedian) };
    process.stdout.write(`      ${design.padEnd(9)} ${mine.map((r) => String(r.lastQuarterMedian).padStart(5)).join(' ')}    ${String(results[design].medianOfRuns).padStart(5)}    ${String(results[design].worstLast).padStart(5)}\n`);
  }
  fs.writeFileSync(path.join(folder, 'tour-results.json'), JSON.stringify(results, null, 1));
  check(results.runs.every((r) => r.complete), 'every move of every tour drew its conversation');
  if (results.embedded) for (const design of designs.filter((d) => d !== 'embedded')) check(results[design].worstLast <= 0.7 * results.embedded.medianOfRuns, `${design}: even the worst run's last reading is at least 30 % below the embedded page's median of runs`, `${results[design].worstLast} MB against ${results.embedded.medianOfRuns} MB`);
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
