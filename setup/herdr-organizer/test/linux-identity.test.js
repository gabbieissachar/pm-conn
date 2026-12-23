'use strict';

// The rollover switches' watcher check on Linux (S4): the identity firstmate records for its watcher is "linux-starttime=<ticks> cmdline-hex=<hex>" there, read from
// /proc, and the organizer recomputes it the same way. Until now only macOS could be checked, so no home on a Linux machine (sigma-1) could be armed.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');
const { tempTree } = require('./helpers');
const { createRollover, procIdentity, runsScript, identitySupported } = require('../rollover');
const { createSwitches } = require('../rollover-switches');
const { NOW, ROLLER_ALL, makeHome } = require('./rollover-fixtures');

const hex = (...words) => Buffer.from(words.join('\0') + '\0').toString('hex');
const linuxIdentity = (...words) => `linux-starttime=987654 cmdline-hex=${hex(...words)}`;

// A /proc with one process in it: the stat line of a command whose name holds spaces and a parenthesis, and its command line.
function fakeProc(tree, pid, { comm = 'bash (x) y', words = ['bash', '/code/bin/fm-watch.sh'], starttime = '987654' } = {}) {
  const fields = ['S', '1', String(pid), String(pid), '0', '-1', '4194560', '0', '0', '0', '0', '0', '0', '0', '0', '20', '0', '1', '0', starttime, '0', '0'];
  tree.write(`proc/${pid}/stat`, `${pid} (${comm}) ${fields.join(' ')}\n`);
  fs.writeFileSync(tree.abs(`proc/${pid}/cmdline`), Buffer.from(words.join('\0') + '\0'));
  return tree.abs('proc');
}

test('procIdentity reads the start time and the whole command line the way fm_pid_identity does, whatever the command is called', () => {
  const tree = tempTree('herdr-organizer-proc-');
  try {
    const procRoot = fakeProc(tree, 4242);
    assert.equal(procIdentity(4242, procRoot), `linux-starttime=987654 cmdline-hex=${hex('bash', '/code/bin/fm-watch.sh')}`);
    assert.equal(procIdentity(4243, procRoot), null, 'a process that is gone has none');
    assert.equal(procIdentity(0, procRoot), null);
    assert.equal(procIdentity('4242', procRoot), null, 'only a pid number');
    const odd = fakeProc(tree, 5151, { comm: 'a) S 1 2 3', starttime: '42' });
    assert.equal(procIdentity(5151, odd), `linux-starttime=42 cmdline-hex=${hex('bash', '/code/bin/fm-watch.sh')}`, 'fields count from the last parenthesis');
    tree.write('proc/6/stat', '6 (x) S 1\n');
    fs.writeFileSync(tree.abs('proc/6/cmdline'), 'x');
    assert.equal(procIdentity(6, procRoot), null, 'a stat line too short to hold the start time');
  } finally { tree.cleanup(); }
});

test('procIdentity agrees with the shell recipe in firstmate for a real process', { skip: process.platform !== 'linux' }, async () => {
  const child = spawn('sleep', ['30'], { stdio: 'ignore' });
  try {
    await new Promise((resolve) => setTimeout(resolve, 100));
    // bin/fm-wake-lib.sh, fm_pid_identity, the /proc branch: field 22 after the last ")", the command line in hex.
    const script = `line=$(cat /proc/${child.pid}/stat); rest=\${line##*)}; read -r -a f <<< "$rest"; hex=$(od -An -v -tx1 /proc/${child.pid}/cmdline | tr -d '[:space:]'); printf 'linux-starttime=%s cmdline-hex=%s\\n' "\${f[19]}" "$hex"`;
    const viaShell = execFileSync('bash', ['-c', script], { encoding: 'utf8' }).replace(/\n+$/, '');
    assert.equal(procIdentity(child.pid), viaShell);
    assert.match(viaShell, /^linux-starttime=\d+ cmdline-hex=[0-9a-f]+$/);
    assert.equal(procIdentity(99999999), null);
  } finally { child.kill(); }
});

test('runsScript: the script must be the last word of the command line, on either system', () => {
  assert.equal(runsScript(linuxIdentity('bash', '/code/bin/fm-watch.sh'), ['/code/bin/fm-watch.sh'], 'linux'), true);
  assert.equal(runsScript(linuxIdentity('/bin/bash', '-x', '/code/bin/fm-watch.sh'), ['/code/bin/fm-watch.sh'], 'linux'), true, 'options before the script are fine');
  assert.equal(runsScript(linuxIdentity('bash', '/code/bin/fm-watch.sh', '--other'), ['/code/bin/fm-watch.sh'], 'linux'), false, 'the script is the last word');
  assert.equal(runsScript(linuxIdentity('bash', '/some/path with space/bin/fm-watch.sh'), ['/some/path with space/bin/fm-watch.sh'], 'linux'), true, 'a path with a space matches whole');
  assert.equal(runsScript(linuxIdentity('/code/bin/fm-watch.sh'), ['/code/bin/fm-watch.sh'], 'linux'), false, 'a command that is only the script has no interpreter word: not what firstmate records');
  assert.equal(runsScript(linuxIdentity('sleep', '30'), ['/code/bin/fm-watch.sh'], 'linux'), false);
  assert.equal(runsScript('linux-starttime=1 cmdline-hex=zz', ['/x'], 'linux'), false);
  assert.equal(runsScript('linux-starttime=1 cmdline-hex=abc', ['/x'], 'linux'), false, 'an odd number of hex digits');
  assert.equal(runsScript(null, ['/x'], 'linux'), false);
  assert.equal(runsScript('Mon Oct 26 09:00:00 2026     bash /code/bin/fm-watch.sh', ['/code/bin/fm-watch.sh'], 'darwin'), true);
  assert.equal(identitySupported('darwin') && identitySupported('linux'), true);
  assert.equal(identitySupported('win32') || identitySupported('freebsd'), false);
});

// A home whose watcher lock is the one firstmate writes on Linux for the process `pid`.
function linuxHome(tree, name, { lockIdentity, liveIdentity, beatAge = 20 } = {}) {
  const watcher = `${tree.real}/${name}/code/bin/fm-watch.sh`;
  const identity = lockIdentity === undefined ? linuxIdentity('bash', watcher) : lockIdentity;
  const made = makeHome(tree, name, { identity, beatAge });
  const live = liveIdentity === undefined ? identity : liveIdentity;
  return { ...made, watcher, identity, rollover: (extra = {}) => createRollover({ env: { HERDR_ORGANIZER_ROLLOVER_HOMES: made.home }, homedir: path.join(tree.real, 'nohome'), now: () => NOW, identityOf: () => live, pidAlive: () => true, platform: 'linux', ...extra }) };
}

test('on Linux a watcher whose process matches its lock is running, and every way it can differ has its own name', () => {
  const tree = tempTree('herdr-organizer-linux-');
  try {
    const verdict = (home) => home.rollover().state().homes[0].watcher;
    assert.equal(verdict(linuxHome(tree, 'ok')), 'running');
    assert.equal(linuxHome(tree, 'state').rollover().state().platform_supported, true);
    // the process now has another start time, or another command line: not the process the lock names
    assert.equal(verdict(linuxHome(tree, 'reused', { liveIdentity: 'linux-starttime=1 cmdline-hex=' + hex('bash', '/elsewhere/fm-watch.sh') })), 'identity_mismatch');
    assert.equal(verdict(linuxHome(tree, 'sleep', { lockIdentity: linuxIdentity('sleep', '30'), liveIdentity: linuxIdentity('sleep', '30') })), 'identity_mismatch', 'identical to its own lock, but not running the script the lock names');
    // /proc cannot be read for that pid (hidepid), or the lock was written in the ps format: it cannot be compared, which is not an accusation
    assert.equal(verdict(linuxHome(tree, 'hidden', { liveIdentity: null })), 'identity_unverifiable');
    assert.equal(verdict(linuxHome(tree, 'psformat', { lockIdentity: 'Mon Oct 26 09:00:00 2026     bash /x/fm-watch.sh', liveIdentity: 'Mon Oct 26 09:00:00 2026     bash /x/fm-watch.sh' })), 'identity_unverifiable');
    // the other checks still run first and after
    assert.equal(verdict(linuxHome(tree, 'oldbeat', { beatAge: 301 })), 'beat_old');
    assert.equal(linuxHome(tree, 'dead').rollover({ pidAlive: () => false }).state().homes[0].watcher, 'stale_pid');
    // a platform nobody can read a process identity on stays unverifiable, and says so
    const other = linuxHome(tree, 'bsd').rollover({ platform: 'freebsd' }).state();
    assert.equal(other.homes[0].watcher, 'identity_unverifiable');
    assert.equal(other.platform_supported, false);
  } finally { tree.cleanup(); }
});

test('on Linux an eligible home can be armed: the page writes its one switch file, as it does on macOS', async () => {
  const tree = tempTree('herdr-organizer-linux-arm-');
  try {
    const home = linuxHome(tree, 'armable');
    const seeded = tree.mkdir('armable/sm-home');
    tree.write('armable/sm-home/.fm-secondmate-home', 'sm-a\n');
    tree.write('armable/home/state/sm-a.meta', `kind=secondmate\nharness=claude\nhome=${seeded}\n`);
    const toolRoot = tree.mkdir('tools');
    const ledgerPath = path.join(toolRoot, 'state', 'workspace-organizer', 'rollover-switches', 'ledger.json');
    const rollover = home.rollover({ ledgerPath });
    const switches = createSwitches({ rollover, toolRoot, now: () => NOW, pidAlive: () => true, identityOf: () => home.identity, platform: 'linux' });
    const id = rollover.state().homes[0].id;
    const ids = ['sm-a'];
    const armed = await switches.arm({ home: id, kind: 'second-mates', ids, confirm: `rollover-arm:${id}:second-mates:${ids.join(',')}` });
    assert.deepEqual(armed, { home: id, label: rollover.state().homes[0].label, file: 'rollover-live', created: true, ids: 1 });
    assert.match(fs.readFileSync(path.join(home.home, 'config', 'rollover-live'), 'utf8'), /^# created by the Herdr organizer page.*\nsm-a\n$/);
    // the lock the write side takes is held by a process identified the same way, and is gone afterwards
    assert.equal(fs.existsSync(path.join(toolRoot, 'state', 'workspace-organizer', 'rollover-switches', 'op.lock')), false);
    fs.unlinkSync(path.join(home.home, 'config', 'rollover-live'));
  } finally {
    const dir = path.join(tree.abs('tools'), 'state', 'workspace-organizer', 'rollover-switches');
    for (const name of ['ledger.json', 'audit.log']) { try { fs.unlinkSync(path.join(dir, name)); } catch { /* none */ } }
    for (const rel of ['tools/state/workspace-organizer/rollover-switches', 'tools/state/workspace-organizer', 'tools/state', 'tools']) tree.trackDir(rel);
    tree.cleanup();
  }
});
