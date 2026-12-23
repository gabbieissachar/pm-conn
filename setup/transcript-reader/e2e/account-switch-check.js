#!/usr/bin/env node
'use strict';

// A session switched to another Claude account while the reader runs, end to end: a lab copy of the reader on its own port with a fake Herdr
// (pane_lab.py; never a real pane, log or port), and the reader's built objects read the way Conn's reader and the page read them. By hand, not
// part of `node --test`:
//
//   node setup/transcript-reader/e2e/account-switch-check.js <scratch folder>
//
// What it does, as the owner meets it:
//   1. The switch (setup/herdr/claude-account-switch.py) copies a listed session's log, under the same id and project folder, into another
//      account's config folder (~/.claude-personal), and the session goes on there: a turn is written to the copy only.
//      The page must show it, after the old turns, with no restart and no Sync (the server watches every copy's folder).
//   2. The old pane, still running under the first account, answers once more: a turn is written to the old copy only. The two copies now go
//      apart. The page must show both turns, each once, the shared turns once, with a divider where the account changes.
// Each step fails when the built object does not show it within LIMIT_MS of the write.

const fs = require('fs');
const http = require('http');
const path = require('path');
const crypto = require('crypto');
const { make, sleep } = require('./axi');

const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-account-switch-lab'));
const { check: record, startLab, finish } = make('reader-account-switch-check');
const check = (what, ok, detail) => record(ok, what, detail);
const LIMIT_MS = Number(process.env.SWITCH_LIMIT_MS || 20000);
const iso = (at) => new Date(at).toISOString();

(async () => {
  fs.mkdirSync(folder, { recursive: true });
  const { lab, page, stop, outDir, port } = await startLab(folder);
  const get = (url, headers = {}) => new Promise((resolve, reject) => http.get(url, { headers }, (res) => { let text = ''; res.on('data', (c) => { text += c; }); res.on('end', () => resolve(text)); }).on('error', reject));
  const token = (await get(page)).match(/name="reader-token" content="([0-9a-f]{64})"/)[1];
  // The page asks for the state every 2 s while it is open; the server watches and rebuilds only while someone looks.
  let looking = true;
  (async () => { while (looking) { try { await get(`http://localhost:${port}/api/transcript-reader/state`, { 'x-transcript-reader-token': token }); } catch (e) { /* restarting */ } await sleep(1000); } })();

  const id = lab.crew[0];
  const projectFolder = '-lab-crew-1';
  const work = path.join(lab.home, '.claude', 'projects', projectFolder, `${id}.jsonl`);
  const personal = path.join(lab.home, '.claude-personal', 'projects', projectFolder, `${id}.jsonl`);
  const object = () => { try { return JSON.parse(fs.readFileSync(path.join(outDir, 'live', 's', `${id}.json`), 'utf8')); } catch (e) { return null; } };
  const drawn = () => ((object() || {}).exchanges || []).map((e) => (e.source === 'session' ? `[${e.label}]` : e.input));
  const turn = (text) => {
    const at = Date.now();
    const user = { type: 'user', uuid: crypto.randomUUID(), sessionId: id, timestamp: iso(at), cwd: '/lab/crew-1', message: { role: 'user', content: text } };
    const reply = { type: 'assistant', uuid: crypto.randomUUID(), parentUuid: user.uuid, sessionId: id, timestamp: iso(at + 500), cwd: '/lab/crew-1', message: { role: 'assistant', content: [{ type: 'text', text: `Answered: ${text}` }] } };
    return JSON.stringify(user) + '\n' + JSON.stringify(reply) + '\n';
  };
  const waitFor = async (test) => { const t0 = Date.now(); while (Date.now() - t0 < LIMIT_MS) { if (test(drawn())) return Date.now() - t0; await sleep(250); } return null; };
  const once = (list, text) => list.filter((item) => item === text).length === 1;

  try {
    const before = drawn();
    check('the lab lists the session before the switch', before.length > 0, `${before.length} turns`);

    // 1. the switch: the log copied whole (temporary name, renamed when complete, as transfer.py does), then a turn under the new account
    fs.mkdirSync(path.dirname(personal), { recursive: true });
    fs.copyFileSync(work, personal + '.partial');
    fs.renameSync(personal + '.partial', personal);
    await sleep(1500);
    fs.appendFileSync(personal, turn('Made-up question asked under the new account'));
    let took = await waitFor((list) => list.includes('Made-up question asked under the new account'));
    let list = drawn();
    check('a turn typed under the new account shows with no restart and no Sync', took !== null, took === null ? `not shown in ${LIMIT_MS} ms` : `${took} ms`);
    check('the old turns come first, then the new account\'s, nothing repeated', JSON.stringify(list.slice(0, before.length)) === JSON.stringify(before) && list.length === before.length + 1,
      `${before.length} before, ${list.length} now`);

    // 2. the old pane answers too: the copies go apart
    await sleep(1500);
    fs.appendFileSync(work, turn('Made-up question asked in the old pane'));
    took = await waitFor((now) => now.includes('Made-up question asked in the old pane') && now.includes('Made-up question asked under the new account'));
    list = drawn();
    check('copies that went apart read as one conversation with both turns', took !== null, took === null ? `not shown in ${LIMIT_MS} ms: ${JSON.stringify(list.slice(-4))}` : `${took} ms`);
    const newer = list.indexOf('Made-up question asked under the new account'), older = list.indexOf('Made-up question asked in the old pane');
    check('each turn once, the shared ones once', once(list, 'Made-up question asked under the new account') && once(list, 'Made-up question asked in the old pane')
      && before.every((item) => item.startsWith('[') || once(list, item)), JSON.stringify(list.filter((item) => list.indexOf(item) !== list.lastIndexOf(item))));
    check('in the order written, with a divider where the account changes', newer >= 0 && older > newer
      && list[newer - 1] === '[Continued under the personal account]' && list[older - 1] === '[Continued under the default account]', JSON.stringify(list.slice(before.length)));
  } finally {
    looking = false;
    finish(stop);
  }
})().catch((error) => { console.error(error); process.exit(1); });
