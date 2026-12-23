#!/usr/bin/env node
'use strict';

// The fleet roles in the message box's @ list, in a real browser (chrome-devtools-axi, real key presses), against a lab copy of the reader on its own port with a
// fake Herdr and a fake `fm-session` (pane_lab.py with LAB_FLEET=1; nothing real is read, typed or sent). By hand, not part of `node --test` (it needs
// chrome-devtools-axi and a Chrome):
//
//   node setup/transcript-reader/e2e/mention-fleet-check.js <scratch folder> [screenshots folder] [lite]
//
// What the owner met (2026-11-18). The list was the registered sessions (`fm-session list`),
// and `big-boss` and the leaders are not registered: they are the Herdr tabs named by their role. The lab has four such tabs (big-boss with no agent in it, leader-demo
// and leader-ops running Claude, leader-platformkit running Codex) beside the twelve registered names. The run asserts what the list should show, so on the reader
// before the change it fails, which is the reproduction. With `lite` it runs on the lite page (a Watch column) at 330 px.

const fs = require('fs');
const path = require('path');
const { make, sleep } = require('./axi');

process.env.LAB_FLEET = '1';
const folder = path.resolve(process.argv[2] || path.join(require('os').tmpdir(), 'reader-mention-fleet-lab'));
const shots = path.resolve(process.argv[3] || path.join(folder, 'screenshots'));
const LITE = process.argv[4] === 'lite';
const { axi, ev, until, check, startLab, openPage, pick, finish } = make('reader-mention-fleet-check');

const ROWS = `const rows = [...document.querySelectorAll('#dock-mention-list li[role=option]')];
  return { open: !document.getElementById('dock-mention').hidden, value: document.getElementById('dock-text').value,
    rows: rows.map(r => ({ name: r.querySelector('.mname').textContent, tag: r.querySelector('.mtag').textContent, live: r.classList.contains('is-live') })),
    empty: (document.querySelector('#dock-mention .mention-empty') || {}).textContent || '', foot: document.getElementById('dock-mention-count').textContent };`;
const rows = () => ev(ROWS);
const names = () => rows().rows.map((r) => r.name);
const type = async (text, wait = 700) => { axi('type', text); await sleep(wait); };
const press = async (key, wait = 300) => { axi('press', key); await sleep(wait); };
const clear = () => ev(`const b = document.getElementById('dock-text'); b.value = ''; b.dispatchEvent(new Event('input', { bubbles: true })); b.focus(); return true;`);
const focus = () => ev(`document.getElementById('dock-text').focus(); return true;`);
const shot = (name) => axi('screenshot', path.join(shots, name));
const prompts = (lab) => (fs.existsSync(lab.log) ? fs.readFileSync(lab.log, 'utf8').split('\n') : []).filter((l) => /^PROMPT/.test(l));

(async () => {
  fs.mkdirSync(shots, { recursive: true });
  const { lab, page, port, stop } = await startLab(folder);
  try {
    if (LITE) {
      axi('open', 'about:blank'); axi('emulate', '--viewport', '330x800x1');
      axi('open', `http://localhost:${port}/setup/transcript-reader/out/live/index.html#s=${lab.crew[0]}`); await sleep(2500);
      ev(`localStorage.setItem('tr-follow', '0'); return true;`);
      await until(`return { ok: document.getElementById('dock') && !document.getElementById('dock').hidden };`, 'the lite page message box', 30000);
    } else {
      await openPage(page, '1000x900x1');
      pick('cp-calendar-search'); await sleep(900);
      check(/To cp-calendar-search/.test(ev(`return document.getElementById('dock-status').textContent;`)), 'the message box aims at the picked pane');
    }
    const registered = JSON.parse(fs.readFileSync(lab.registered, 'utf8')).map((r) => r.name);
    check(registered.length === 12 && !registered.some((n) => /^(big-boss|leader-)/.test(n)), 'the lab registry has twelve names and no fleet role, as the real fm-session lists none', String(registered.length));

    // ---- 1. @ lists the registered names and the roles
    focus(); await type('@', 1200);
    let s = rows();
    const all = s.rows.map((r) => r.name);
    check(s.open && all.length === 16, 'typing @ lists the twelve registered names and the four roles', `${s.open} ${all.length}: ${all.join(', ')}`);
    check(['big-boss', 'leader-demo', 'leader-ops', 'leader-platformkit'].every((n) => all.includes(n)), 'big-boss and the three leaders are among them', all.join(', '));
    check(s.foot === '16 sessions', 'the foot counts them all', s.foot);
    shot(LITE ? '1-at-lite-330.png' : '1-at-1000.png');

    // ---- 2. @lead narrows to the leaders, live ones by name
    await type('lead', 700);
    s = rows();
    check(JSON.stringify(s.rows.map((r) => r.name)) === JSON.stringify(['leader-demo', 'leader-ops', 'leader-platformkit']), '@lead lists the three leaders, by name', JSON.stringify(s.rows.map((r) => r.name)) + ' ' + s.empty);
    const tags = Object.fromEntries(s.rows.map((r) => [r.name, r.tag + (r.live ? ' (live)' : '')]));
    check(tags['leader-demo'] === 'claude · live (live)' && tags['leader-ops'] === 'claude · live (live)' && tags['leader-platformkit'] === 'codex · live (live)', 'each leader row says its harness and that it is live', JSON.stringify(tags));
    shot(LITE ? '2-lead-lite-330.png' : '2-lead-1000.png');

    // ---- 3. @big lists big-boss, not live (no agent in its tab), and the registered extra-big-boss
    await clear(); await type('@big', 800);
    s = rows();
    const big = s.rows.find((r) => r.name === 'big-boss');
    check(s.rows.map((r) => r.name).sort().join() === 'big-boss,extra-big-boss' && big && !big.live && big.tag === 'not live', '@big lists big-boss (not live: no agent runs in its tab) and the registered extra-big-boss', JSON.stringify(s.rows));

    // ---- 4. a pick inserts @role, and nothing is sent
    const before = prompts(lab).length;
    await clear(); await type('@leader-ops', 800);
    await press('Enter', 500);
    s = rows();
    check(!s.open && s.value === '@leader-ops ', 'Enter on leader-ops inserts @leader-ops and closes the list', JSON.stringify({ open: s.open, value: s.value }));
    await sleep(800);
    check(prompts(lab).length === before, 'nothing was sent', String(prompts(lab).length - before));

    // ---- 5. a role whose tab closes leaves the list within a few seconds, and one that opens joins it
    const worldFile = lab.world;
    const world = JSON.parse(fs.readFileSync(worldFile, 'utf8'));
    const session = world.sessions[0];
    const dropped = session.panes.find((p) => p.pane_id === 'w9:p3');
    session.panes = session.panes.filter((p) => p.pane_id !== 'w9:p3'); session.tabs = session.tabs.filter((t) => t.tab_id !== 'w9:t3');
    fs.writeFileSync(worldFile, JSON.stringify(world));
    let gone = false;
    for (let i = 0; i < 30 && !gone; i++) { await clear(); await type('@lead', 600); gone = !names().includes('leader-ops'); }
    check(gone, 'a role whose tab is closed is not in the list any more', names().join(', '));
    session.panes.push({ ...dropped, pane_id: 'w9:p7', tab_id: 'w9:t7' }); session.tabs.push({ tab_id: 'w9:t7', label: 'leader-ops' });
    fs.writeFileSync(worldFile, JSON.stringify(world));
    let back = false;
    for (let i = 0; i < 30 && !back; i++) { await clear(); await type('@lead', 600); back = names().includes('leader-ops'); }
    check(back, 'and it is back when its tab is', names().join(', '));
    await clear();
  } catch (error) {
    check(false, 'the run finished', error.message);
  } finally {
    finish(stop);
  }
})();
