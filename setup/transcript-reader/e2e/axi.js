'use strict';

// Shared helpers of the browser checks in this folder (chrome-devtools-axi, a browser session of its own, a lab copy of the reader on a
// free port started with pane_lab.py). Not a test: required by the *-check.js drivers.

const fs = require('fs');
const net = require('net');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

// A scratch passcode for the lab's phone listener: made up for the lab, never the owner's.
const TAILNET_PASSCODE = 'scratch passcode 1234';
// The lab's reader server with the phone's plain listener, as a child so that its log (sign-ins, refusals) is a file.
const TAILNET_SERVER = `
const path = require('path');
const [repo, dir, port, plain] = process.argv.slice(1);
const { start } = require(path.join(repo, 'setup', 'transcript-reader', 'server'));
start({ root: repo, port: Number(port), tailnet: { ip: '127.0.0.1', port: Number(plain), passcodeFile: path.join(dir, 'passcode.json') } })
  .then((s) => process.stdout.write('READY ' + JSON.stringify(s.tailnet) + '\\n'), (e) => { process.stderr.write('FAILED ' + e.message + '\\n'); process.exit(1); });
`;

function make(sessionName) {
  const SESSION = process.env.CHROME_DEVTOOLS_AXI_SESSION || sessionName;
  const results = [];
  const check = (ok, what, detail = '') => { results.push({ ok: Boolean(ok), what, detail }); process.stdout.write(`${ok ? 'PASS' : 'FAIL'}  ${what}${detail ? '  ' + detail : ''}\n`); };
  const axi = (...args) => {
    try { return execFileSync('chrome-devtools-axi', args, { encoding: 'utf8', timeout: 90000, env: { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: SESSION } }); }
    catch (error) { throw new Error(`chrome-devtools-axi ${args.slice(0, 2).join(' ')}: ${String(error.stdout || error.stderr || error.message).trim().slice(-300)}`); }
  };
  // What the page's expression answered: the tool prints it as a JSON string, once or twice over.
  function ev(expression) {
    // chrome-devtools-axi drops an argument of about 900 characters or more without a word (measured: 899 goes through, 914 does not), and the call wraps the expression in JSON.stringify((() => { ... })()): say so instead of a bare failure.
    const wrapped = `JSON.stringify((() => { ${expression} })())`;
    if (wrapped.length > 900) throw new Error(`the expression is ${wrapped.length} characters long with its wrapper: split it (chrome-devtools-axi drops arguments of about 900 and more)`);
    const line = axi('eval', wrapped).split('\n').find((l) => l.startsWith('result: '));
    if (!line) throw new Error('no result for: ' + expression);
    let value = JSON.parse(line.slice('result: '.length));
    while (typeof value === 'string') { try { value = JSON.parse(value); } catch (e) { break; } }
    return value;
  }
  async function until(expression, what, ms = 15000) {
    const end = Date.now() + ms;
    let last;
    while (Date.now() < end) {
      try { last = ev(expression); if (last && (typeof last !== 'object' || last.ok !== false)) return last; } catch (e) { last = e.message; }
      await sleep(250);
    }
    throw new Error(`timed out waiting for ${what}: ${JSON.stringify(last)}`);
  }
  // A real click on the control with this accessible name (a native dialog it opened would be an error here).
  function click(role, name) {
    for (let attempt = 1; ; attempt++) {
      const line = axi('snapshot').split('\n').find((l) => l.includes(`${role} "${name}"`));
      if (!line) throw new Error(`no ${role} "${name}"`);
      try { axi('click', '@' + line.match(/uid=(\S+)/)[1]); return; } catch (error) { if (attempt >= 4 || !/STALE_REF/.test(error.message)) throw error; }  // the page drew itself again between the two calls
    }
  }
  // The lab: built by pane_lab.py into <folder>, its server started on a free port with a fake Herdr first on PATH. With { tailnet: true } the server also has the phone's listener
  // (the plain tailnet one, bound to 127.0.0.1 on a second free port as the node tests bind it, so no Tailscale is needed and nothing but this machine can reach it) behind a scratch
  // passcode: `tailnetPage` is its address, `passcode` what the passcode page takes. To a browser it is another site than `page`, with its own storage and cookies, as the phone's is.
  // extraEnv values may be functions of the lab (`(lab) => ...`), for a setting that names a folder the lab makes (CONN_READER_PHONE_ROOTS: the lab's home). serverScript and serverArgs replace the
  // lab's server (TAILNET_SERVER above: `repo, dir, port, plain` and then serverArgs) with another node program that starts the reader the same way, for a check that has to give it a clock of its own.
  async function startLab(folder, extraEnv = {}, { tailnet = false, serverScript = TAILNET_SERVER, serverArgs = [] } = {}) {
    const lab = JSON.parse(execFileSync('python3', [path.join(__dirname, 'pane_lab.py'), folder], { encoding: 'utf8', timeout: 180000 }).trim().split('\n').pop());
    const port = await freePort();
    const out = fs.openSync(path.join(folder, 'server.log'), 'a');
    const given = Object.fromEntries(Object.entries(extraEnv).map(([key, value]) => [key, typeof value === 'function' ? value(lab) : value]));
    const env = { ...process.env, HOME: lab.home, PATH: lab.bin + path.delimiter + process.env.PATH, ...given };
    const root = path.join(lab.repo, 'setup', 'transcript-reader');
    let plain = 0;
    let server;
    if (tailnet) {
      plain = await freePort();
      await require(path.join(root, 'tailnet')).writePasscodeFile(path.join(folder, 'passcode.json'), TAILNET_PASSCODE);
      server = spawn(process.execPath, ['-e', serverScript, lab.repo, folder, String(port), String(plain), ...serverArgs], { stdio: ['ignore', out, out], env });
    } else server = spawn('node', [path.join(root, 'server.js'), '--port', String(port), '--root', lab.repo], { stdio: ['ignore', out, out], env });
    const page = `http://localhost:${port}/setup/transcript-reader/out/prototype.html`;
    const tailnetPage = plain ? `http://127.0.0.1:${plain}/setup/transcript-reader/out/prototype.html` : null;
    for (let i = 0; i < 50; i++) { try { const r = await fetch(page); if (r.ok) break; } catch (e) { /* not up yet */ } await sleep(200); }
    // The phone's listener answers the passcode page (a 401) until it is signed in to.
    if (tailnetPage) for (let i = 0; i < 50; i++) { try { await fetch(tailnetPage); break; } catch (e) { /* not bound yet */ } await sleep(200); }
    const stop = () => {
      server.kill();
      for (const pid of Object.values(lab.pids)) { try { process.kill(pid); } catch (e) { /* gone */ } }
      try { axi('stop'); } catch (e) { /* not running */ }
    };
    return { lab, port, page, tailnetPage, passcode: TAILNET_PASSCODE, log: path.join(folder, 'server.log'), server, stop, outDir: path.join(lab.repo, 'setup', 'transcript-reader', 'out') };
  }
  // Opens the page with Follow off (it would move the page to the pane Herdr focuses by itself) and waits until it is drawn.
  async function openPage(page, viewport = '1000x900x1') {
    axi('open', 'about:blank');
    axi('emulate', '--viewport', viewport);
    axi('open', page); await sleep(1500);
    ev(`localStorage.setItem('tr-follow', '0'); return true;`);
    axi('open', 'about:blank'); axi('open', page);
    await until(`return { ok: / · Reader$/.test(document.title) && document.getElementById('main').children.length > 0 };`, 'the page');
    await sleep(800);
  }
  const pick = (label) => ev(`const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(o => o.text.endsWith('${label}')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true;`);
  const finish = (stop) => {
    stop();
    const failed = results.filter((r) => !r.ok);
    process.stdout.write(`\n${results.length - failed.length} passed, ${failed.length} failed\n`);
    process.exit(failed.length ? 1 : 0);
  };
  return { SESSION, results, check, axi, ev, until, click, startLab, openPage, pick, finish, sleep };
}

module.exports = { make, sleep, freePort };
