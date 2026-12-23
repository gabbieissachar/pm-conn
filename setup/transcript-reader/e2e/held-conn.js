#!/usr/bin/env node
'use strict';

// A message on its way when Conn's Reader view moves to another agent, through Conn's own web view (`ReaderHeldSendCheck`, flag on) on the reader's real lite page: a lab copy of the reader on its own port
// with the fake Herdr of pane_lab.py, whose log shows what the pane was sent (never a real pane, never the owner's reader or data). The photos are a 9 MB PNG and a 12 MP HEIC (random pixels converted by `sips`,
// about 6 MB: what an iPhone gives), because the upload after the Undo window takes longer the bigger the photo. Cases: text, small (a 1x1 PNG), big, heic (the pick 0.6 s after Send), upload-big and upload-heic (the pick at the moment the page says it is uploading, after the Undo window), back (pick B and
// back to A), draft (a photo not sent), free (nothing held: a pick loads). By hand, not part of `node --test`; needs a built Conn (./build.sh) in the checkout this file is in, and macOS for the HEIC (without `sips` that case is skipped):
//
//   node setup/transcript-reader/e2e/held-conn.js <new scratch folder>      (SCEN=text,small,big,heic,upload-big,upload-heic,back,draft,free  ROUNDS=1  BIG_MB=9  PICK_AFTER=0.6)
//
// Why Conn and not the browser: held-send-move-check.js drives the same page from Chrome and cannot see Conn's own move (WebBox.loadFragment), nor how long a real upload runs before it.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const zlib = require('zlib');
const { spawnSync, execFileSync } = require('child_process');
const { make } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-held-conn-lab'));
const { check, startLab, finish } = make('reader-held-conn');
const REPO = path.resolve(__dirname, '..', '..', '..');

// A 12 MP photo of random pixels as a PNG (compressed the cheap way), for `sips` to turn into a HEIC.
function noisePng(file, w, h) {
  const row = w * 3 + 1;
  const raw = Buffer.alloc(row * h);
  for (let y = 0; y < h; y += 1) crypto.randomFillSync(raw.subarray(y * row + 1, (y + 1) * row));
  const table = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k += 1) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (buf) => { let r = 0xffffffff; for (const b of buf) r = table[(r ^ b) & 255] ^ (r >>> 8); return (r ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => { const len = Buffer.alloc(4); len.writeUInt32BE(data.length); const body = Buffer.concat([Buffer.from(type), data]); const sum = Buffer.alloc(4); sum.writeUInt32BE(crc(body)); return Buffer.concat([len, body, sum]); };
  const head = Buffer.alloc(13); head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head[8] = 8; head[9] = 2;
  fs.writeFileSync(file, Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', head), chunk('IDAT', zlib.deflateSync(raw, { level: 1 })), chunk('IEND', Buffer.alloc(0))]));
}

(async () => {
  const started = await startLab(folder);
  const { lab, page, stop } = started;
  // Two conversations that start with different eight characters (the reader's address and Conn's in-place rule tell conversations apart by them): the search tab's and crew-1's.
  const ids = [lab.search, lab.crew[0]].filter(Boolean);
  let heic = '';
  const wanted = (process.env.SCEN || 'text,small,big,heic,upload-big,upload-heic,back,draft,free').split(',');
  if (wanted.some((name) => name.endsWith('heic'))) {
    try {
      const png = path.join(folder, 'noise.png');
      heic = path.join(folder, 'noise.heic');
      noisePng(png, 4032, 3024);
      execFileSync('sips', ['-s', 'format', 'heic', '-s', 'formatOptions', '70', png, '--out', heic], { stdio: 'ignore', timeout: 120000 });
      process.stdout.write(`      HEIC: ${(fs.statSync(heic).size / 1e6).toFixed(1)} MB\n`);
    } catch (e) { heic = ''; process.stdout.write('      no HEIC (sips is not here): that case is skipped\n'); }
  }
  const r = spawnSync('./run.sh', ['--fixture', '--ui-check'], {
    cwd: REPO, encoding: 'utf8', timeout: 1800000, maxBuffer: 1 << 26,
    env: { ...process.env, CONN_UI_CHECK_ONLY: 'reader-held', CONN_TEST_DEFAULTS: `reader-held-${process.pid}`, CONN_HELD_PAGE: page, CONN_HELD_LOG: lab.log, CONN_HELD_IDS: ids.join(','),
      CONN_HELD_SCENARIOS: process.env.SCEN || '', CONN_HELD_ROUNDS: process.env.ROUNDS || '1', CONN_HELD_BIG_MB: process.env.BIG_MB || '9', CONN_HELD_PICK_AFTER: process.env.PICK_AFTER || '0.6', CONN_HELD_HEIC: heic },
  });
  const lines = (r.stdout || '').split('\n').filter((l) => /^ui-check: (info held|SKIP|PASS|FAIL)/.test(l) || /^\s*(PASS|FAIL)/.test(l));
  process.stdout.write(lines.join('\n') + '\n');
  if (r.status !== 0 && !lines.length) process.stdout.write((r.stdout || '').slice(-3000) + (r.stderr || '').slice(-2000) + '\n');
  const results = lines.filter((l) => /(?:PASS|FAIL)/.test(l) && /round \d+/.test(l));
  check(results.length > 0, 'the Conn check ran');
  check(results.length > 0 && results.every((l) => /PASS/.test(l)), 'every held-send step passed', `${results.filter((l) => /PASS/.test(l)).length} of ${results.length}`);
  finish(stop);
})().catch((e) => { process.stderr.write(String(e && e.stack || e) + '\n'); process.exit(1); });
