'use strict';
// The picture script runs an --eval that waits, and when the browser fails it fails too and leaves no browser behind. Made-up browsers stand in: nothing listens on any port.
// Run: node --test tools/parity-pair/shoot.test.js
const test = require('node:test');
const assert = require('node:assert');
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

// shoot.js starts Firefox on Linux only, so on another system there is no Firefox path to run.
const onLinux = { skip: process.platform !== 'linux' && 'shoot.js starts Firefox on Linux only' };

function shoot(firefox) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-shoot-'));
  fs.writeFileSync(path.join(dir, 'firefox'), `#!/bin/sh\n${firefox}\n`, { mode: 0o755 });
  const done = spawnSync(process.execPath, [path.join(__dirname, 'shoot.js'), 'http://127.0.0.1:1/', path.join(dir, 'out'), 'area'],
    { encoding: 'utf8', timeout: 30000, env: { PATH: `${dir}:${process.env.PATH}`, HOME: dir, TMPDIR: dir, PAIR_BROWSER: 'firefox' } });
  return { dir, done };
}

// No Chrome starts. Both stand-ins come first on PATH, so no real browser can start even when shoot.js gets it wrong. `as` poses as another
// system, and the `firefox` stand-in only notes that it was started.
function shootWithoutChrome(env, as) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-shoot-'));
  fs.writeFileSync(path.join(dir, 'chrome-devtools-axi'), '#!/bin/sh\necho "error: no Chrome here"\n', { mode: 0o755 });
  fs.writeFileSync(path.join(dir, 'firefox'), '#!/bin/sh\necho started > "$HOME/firefox-started"; exit 3\n', { mode: 0o755 });
  const pose = [];
  if (as) {
    fs.writeFileSync(path.join(dir, 'as.js'), `Object.defineProperty(process, 'platform', { value: '${as}' });\n`);
    pose.push('--require', path.join(dir, 'as.js'));
  }
  const done = spawnSync(process.execPath, [...pose, path.join(__dirname, 'shoot.js'), 'http://127.0.0.1:1/', path.join(dir, 'out'), 'area'],
    { encoding: 'utf8', timeout: 30000, env: { PATH: `${dir}:${process.env.PATH}`, HOME: dir, TMPDIR: dir, ...env } });
  const started = fs.existsSync(path.join(dir, 'firefox-started'));
  fs.rmSync(dir, { recursive: true, force: true });
  return { done, started };
}

// A new Firefox profile writes key and certificate databases, and a Mac's security tool treats such files as an attack.
test('on a Mac no Firefox starts, by itself or when asked for', () => {
  for (const env of [{}, { PAIR_BROWSER: 'firefox' }]) {
    const { done, started } = shootWithoutChrome(env, 'darwin');
    assert.strictEqual(started, false, `Firefox was started with ${JSON.stringify(env)}: ${done.stderr}`);
    assert.strictEqual(done.status, 1, done.stderr);
    assert.match(done.stderr, /only on Linux/);
  }
});

test('on Linux, where no Chrome starts, Firefox starts by itself', onLinux, () => {
  const { done, started } = shootWithoutChrome({});
  assert.strictEqual(started, true, done.stderr);
  assert.match(done.stderr, /using Firefox/);
});

test('a Firefox that ends at once fails the run', onLinux, () => {
  const { dir, done } = shoot('echo no display >&2; exit 3');
  assert.strictEqual(done.status, 1, done.stderr);
  assert.match(done.stderr, /Firefox ended \(3\)/);
  fs.rmSync(dir, { recursive: true, force: true });
});

// The stand-in keeps one tab: opening the address it already shows loads nothing (a fragment navigation), a loaded page has no words for two
// reads, and `eval` prints something whatever the script returns. It is served what standin.py serves and runs its scripts, and like the real
// page it keeps its state on leaving and takes it back on the next load. Oracle: checklist.md's `--eval` script may wait, in either browser,
// and every picture is of a freshly loaded page that has drawn, with nothing left over from the picture before.
test('under chrome-devtools-axi each picture is of a fresh, drawn page with a waiting --eval run once', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-shoot-'));
  const url = 'http://127.0.0.1:1/';
  fs.writeFileSync(path.join(dir, 'page.html'), [
    '<!doctype html><html><head></head><body><script>',
    "tab.panel = sessionStorage.getItem('panel') === 'true'; tab.folded = localStorage.getItem('folded') === 'true';",
    '</script></body></html>',
  ].join('\n'));
  const served = spawnSync('python3', ['-IB', '-c', 'import pathlib, sys; sys.path.insert(0, sys.argv[1]); import standin; sys.stdout.write(standin.page_text(pathlib.Path(sys.argv[2])))',
    __dirname, path.join(dir, 'page.html')], { encoding: 'utf8', timeout: 30000 });
  assert.strictEqual(served.status, 0, served.stderr);
  fs.writeFileSync(path.join(dir, 'served.html'), served.stdout);
  fs.writeFileSync(path.join(dir, 'chrome-devtools-axi'), [
    `#!${process.execPath}`,
    "const fs = require('fs');",
    "const [command, argument] = process.argv.slice(2);",
    "const file = `${process.env.HOME}/tab.json`;",
    "const tab = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : { session: {}, local: {} };",
    "const save = () => fs.writeFileSync(file, JSON.stringify(tab));",
    "const store = (kept) => ({ getItem: (key) => kept[key] ?? null, clear: () => Object.keys(kept).forEach((key) => delete kept[key]) });",
    "if (command === 'open' && argument !== tab.url) {",
    `  if (tab.url === '${url}') { tab.session.panel = String(tab.panel); tab.local.folded = String(tab.folded); }`,
    "  Object.assign(tab, { url: argument, reads: 0 });",
    `  if (argument === '${url}') {`,
    "    for (const [, script] of fs.readFileSync(`${process.env.HOME}/served.html`, 'utf8').matchAll(/<script>([\\s\\S]*?)<\\/script>/g)) {",
    "      new Function('tab', 'localStorage', 'sessionStorage', script)(tab, store(tab.local), store(tab.session));",
    "    }",
    "  }",
    "  save();",
    "}",
    "if (command === 'screenshot') fs.writeFileSync(argument, JSON.stringify({ drawn: tab.reads > 2, panel: tab.panel, folded: tab.folded }));",
    "if (command === 'eval') {",
    "  globalThis.tab = tab;",
    "  globalThis.document = { fonts: { status: 'loaded' }, body: { innerText: ++tab.reads > 2 ? 'words' : '' } };",
    "  Promise.resolve(eval(`(${argument})`)()).then((value) => { save(); console.log(`result: ${JSON.stringify(value)}`); });",
    "}",
  ].join('\n'), { mode: 0o755 });
  fs.writeFileSync(path.join(dir, 'open.js'), 'await null; tab.panel = !tab.panel; tab.folded = !tab.folded;');
  const out = path.join(dir, 'out');
  const done = spawnSync(process.execPath, [path.join(__dirname, 'shoot.js'), url, out, 'area', '--eval', path.join(dir, 'open.js')],
    { encoding: 'utf8', timeout: 60000, env: { PATH: `${dir}:${process.env.PATH}`, HOME: dir, TMPDIR: dir, PAIR_BROWSER: 'chrome' } });
  assert.strictEqual(done.status, 0, done.stderr);
  for (const name of ['480-light', '300-light', '480-dark', '300-dark']) {
    assert.deepStrictEqual(JSON.parse(fs.readFileSync(path.join(out, `page-area-${name}.png`), 'utf8')), { drawn: true, panel: true, folded: true }, name);
  }
  fs.rmSync(dir, { recursive: true, force: true });
});

test('a Firefox that cannot be reached is killed, and the run fails', onLinux, () => {
  const { dir, done } = shoot('echo $$ > "$HOME/pid"; echo "WebDriver BiDi listening on ws://127.0.0.1:1"; exec sleep 60');
  assert.strictEqual(done.status, 1, done.stderr);
  assert.match(done.stderr, /cannot connect to Firefox/);
  const pid = Number(fs.readFileSync(path.join(dir, 'pid'), 'utf8'));
  assert.throws(() => process.kill(pid, 0), /ESRCH/, 'the browser is still running');
  fs.rmSync(dir, { recursive: true, force: true });
});

// Every fixture conversation id starts 00000000, and the page matches an address by its first characters: a cut id pictures another conversation.
test('pair.sh opens the page on the whole conversation id', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'parity-pair-test-'));
  const id = '00000000-0000-4000-8000-0000000000d4';
  fs.writeFileSync(path.join(dir, 'index.json'), JSON.stringify({ sessions: [{ id }] }));
  // Stand-ins for the two commands pair.sh runs: nothing is served and no browser starts.
  fs.writeFileSync(path.join(dir, 'python3'), '#!/bin/sh\ncase "$*" in *standin.py*) echo http://127.0.0.1:1/ ;; esac\n', { mode: 0o755 });
  fs.writeFileSync(path.join(dir, 'node'), '#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/node-args"\n', { mode: 0o755 });
  const done = spawnSync('bash', [path.join(__dirname, 'pair.sh'), id, 'header', '--data', dir],
    { encoding: 'utf8', timeout: 30000, env: { PATH: `${dir}:${process.env.PATH}`, HOME: dir, TMPDIR: dir } });
  assert.strictEqual(done.status, 0, done.stderr);
  assert.strictEqual(fs.readFileSync(path.join(dir, 'node-args'), 'utf8').split('\n')[1], `http://127.0.0.1:1/#s=${id}`);
  fs.rmSync(dir, { recursive: true, force: true });
});
