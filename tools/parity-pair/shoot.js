'use strict';
// Takes the page's pictures for the picture pair and lays a native picture beside each (checklist.md, section 2). pair.sh calls it.
//
//   node shoot.js <page url> <out folder> <area> [--native <folder>] [--eval <script.js>]
//
// It writes page-<area>-<480|300>-<light|dark>.png, and pair-<area>-<width>-<appearance>.png for every picture of the same name
// native-<area>-<width>-<appearance>.png it finds in --native. --eval runs a script in the page before each picture (scroll to a turn,
// open a panel).
//
// The browser is headless, its own session: `chrome-devtools-axi`, or, on Linux only, Firefox over WebDriver BiDi (PAIR_BROWSER=firefox, and
// by itself where chrome-devtools-axi cannot start a Chrome).
const { execFileSync, spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const WIDTHS = [480, 300];
const APPEARANCES = ['light', 'dark'];
const HEIGHT = 760;
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
// The page fetches its data after it loads: wait until what it shows stops changing.
const SETTLED = 'document.fonts.status === "loaded" ? document.body.innerText : ""';

async function settle(read) {
  let last = null;
  for (let i = 0; i < 40; i++) {
    await sleep(500);
    const now = await read();
    if (now && now === last) return;
    last = now;
  }
  throw new Error('the page did not settle in 20 s');
}

// ---------------------------------------------------------------- chrome-devtools-axi
function chrome() {
  const env = { ...process.env, CHROME_DEVTOOLS_AXI_SESSION: `parity-pair-${process.pid}` };
  const axi = (...args) => {
    const out = execFileSync('chrome-devtools-axi', args, { env, encoding: 'utf8', timeout: 90000 });
    if (/^error:/m.test(out)) throw new Error(out.trim().split('\n')[0]);
    return out;
  };
  return {
    name: 'chrome-devtools-axi',
    async open(appearance) {
      return {
        async shot({ url, width, height, script, file }) {
          axi('open', 'about:blank');
          axi('open', url);
          axi('emulate', '--viewport', `${width}x${height}x2`, '--color-scheme', appearance);
          await settle(async () => {
            const said = axi('eval', `() => { const text = ${SETTLED}; return text && "parity-pair-ready " + text; }`);
            return said.includes('parity-pair-ready') ? said : '';
          });
          if (script) { axi('eval', `async () => { ${script}\n }`); await sleep(500); }
          axi('screenshot', path.resolve(file));
        },
        async close() {},
      };
    },
    async done() { try { axi('stop'); } catch (e) { /* it was not running */ } },
  };
}

// ---------------------------------------------------------------- Firefox, WebDriver BiDi
// On Linux only. A new Firefox profile writes key and certificate databases (key4.db, cert9.db, pkcs11.txt), and a Mac's security tool
// treats such files as an attack. This is the one way to Firefox, so the check is here.
function firefox() {
  if (process.platform !== 'linux') throw new Error('Firefox is used only on Linux, since a new profile writes key and certificate databases: the pictures need a Chrome here');
  return {
    name: 'firefox',
    async open(appearance) {
      // A new profile each time. A snap Firefox has its own temp folder, so there its profile goes in the snap's own folder.
      const snap = path.join(os.homedir(), 'snap/firefox/common');
      const base = fs.existsSync(snap) ? path.join(snap, 'parity-pair') : os.tmpdir();
      fs.mkdirSync(base, { recursive: true });
      const profile = fs.mkdtempSync(path.join(base, 'p-'));
      fs.writeFileSync(path.join(profile, 'user.js'), [
        `user_pref("layout.css.prefers-color-scheme.content-override", ${appearance === 'dark' ? 0 : 1});`,
        // On sigma-1 the network card's address flaps and Firefox drops requests without these.
        'user_pref("network.notify.changed", false);',
        'user_pref("network.network-link-service.enabled", false);',
      ].join('\n'));
      const child = spawn('firefox', ['--headless', '--no-remote', '--profile', profile, '--remote-debugging-port=0'], { stdio: ['ignore', 'pipe', 'pipe'] });
      // Whatever fails from here on, Firefox must not outlive this script: it would hold pair.sh open.
      const drop = () => { child.kill('SIGKILL'); fs.rmSync(profile, { recursive: true, force: true }); };
      const waiting = new Map();
      const lose = (why) => { for (const call of waiting.values()) call.reject(new Error(why)); waiting.clear(); };
      let send;
      let context;
      try {
        const address = await new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('Firefox did not start in 60 s')), 60000);
          const fail = (error) => { clearTimeout(timer); reject(error); };
          let seen = '';
          const read = (chunk) => {
            seen += chunk;
            const m = /WebDriver BiDi listening on (ws:\/\/\S+)/.exec(seen);
            if (m) { clearTimeout(timer); resolve(m[1]); }
          };
          child.stdout.on('data', read);
          child.stderr.on('data', read);
          child.on('error', fail);
          child.on('exit', (code) => { fail(new Error(`Firefox ended (${code}): ${seen.slice(-300)}`)); lose('Firefox ended'); });
        });
        const socket = new WebSocket(`${address}/session`);
        await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = () => reject(new Error('cannot connect to Firefox')); });
        socket.onclose = () => lose('Firefox closed the connection');
        let next = 0;
        socket.onmessage = (event) => {
          const message = JSON.parse(event.data);
          // A page that fails to draw gives an empty picture and no reason: say what it said.
          if (message.method === 'log.entryAdded' && message.params.level === 'error') {
            const at = message.params.stackTrace?.callFrames?.[0];
            process.stderr.write(`page: ${String(message.params.text).slice(0, 300)}${at ? ` (line ${at.lineNumber + 1})` : ''}\n`);
          }
          const call = waiting.get(message.id);
          if (!call) return;
          waiting.delete(message.id);
          if (message.type === 'error') call.reject(new Error(`${message.error}: ${message.message}`));
          else call.resolve(message.result);
        };
        send = (method, params = {}) => new Promise((resolve, reject) => {
          const id = ++next;
          const timer = setTimeout(() => { waiting.delete(id); reject(new Error(`Firefox did not answer ${method} in 60 s`)); }, 60000);
          waiting.set(id, { resolve: (v) => { clearTimeout(timer); resolve(v); }, reject: (e) => { clearTimeout(timer); reject(e); } });
          socket.send(JSON.stringify({ id, method, params }));
        });
        await send('session.new', { capabilities: {} });
        await send('session.subscribe', { events: ['log.entryAdded'] });
        ({ context } = await send('browsingContext.create', { type: 'tab' }));
      } catch (e) { drop(); throw e; }
      const evaluate = async (expression) => {
        const r = await send('script.evaluate', { expression, target: { context }, awaitPromise: true });
        if (r.type === 'exception') throw new Error(r.exceptionDetails.text);
        return r.result.value;
      };
      return {
        async shot({ url, width, height, script, file }) {
          await send('browsingContext.setViewport', { context, viewport: { width, height }, devicePixelRatio: 2 });
          await send('browsingContext.navigate', { context, url: 'about:blank', wait: 'complete' });
          // A snap Firefox cannot read a file in the system's temp folder: hand it the words.
          const target = url.startsWith('file://') ? `data:text/html;base64,${fs.readFileSync(new URL(url)).toString('base64')}` : url;
          await send('browsingContext.navigate', { context, url: target, wait: 'complete' });
          await settle(() => evaluate(SETTLED));
          if (script) { await evaluate(`(async () => { ${script}\n })()`); await sleep(500); }
          const { data } = await send('browsingContext.captureScreenshot', { context });
          fs.writeFileSync(file, Buffer.from(data, 'base64'));
        },
        async close() {
          const ended = child.exitCode === null && child.signalCode === null ? new Promise((resolve) => child.once('exit', resolve)) : null;
          const stuck = setTimeout(() => child.kill('SIGKILL'), 10000);
          await send('browser.close').catch(() => child.kill('SIGKILL'));
          await ended;
          clearTimeout(stuck);
          fs.rmSync(profile, { recursive: true, force: true });  // the profile this run made
        },
      };
    },
    async done() {},
  };
}

// ---------------------------------------------------------------- the pair
const pngSize = (buffer) => ({ width: buffer.readUInt32BE(16), height: buffer.readUInt32BE(20) });
const embed = (buffer) => `data:image/png;base64,${buffer.toString('base64')}`;

function pairPage(area, pageShot, nativeShot, width) {
  const template = fs.readFileSync(path.join(__dirname, 'pair.html'), 'utf8');
  return template.replace(/__(AREA|WIDTH|PAGE|NATIVE)__/g, (all, key) => ({ AREA: area.replace(/[<>&]/g, ''), WIDTH: width, PAGE: embed(pageShot), NATIVE: embed(nativeShot) })[key]);
}

async function chooseBrowser() {
  if (process.env.PAIR_BROWSER === 'firefox') return firefox();
  const axi = chrome();
  try {
    const session = await axi.open('light');
    await session.shot({ url: 'data:text/html,<p>ready</p>', width: 300, height: 100, file: path.join(os.tmpdir(), `parity-pair-probe-${process.pid}.png`) });
    return axi;
  } catch (e) {
    if (process.env.PAIR_BROWSER) throw e;
    await axi.done();
    process.stderr.write(`chrome-devtools-axi cannot start a Chrome here (${e.message.split('\n')[0]})\n`);
    const other = firefox();
    process.stderr.write('using Firefox\n');
    return other;
  }
}

async function main(argv) {
  const [url, out, area, ...rest] = argv;
  if (!area) throw new Error('usage: node shoot.js <page url> <out folder> <area> [--native <folder>] [--eval <script.js>]');
  const option = (name) => { const i = rest.indexOf(name); return i >= 0 ? rest[i + 1] : null; };
  const native = option('--native');
  // Failing until every picture is written: a promise that never settles would otherwise end the script as a success.
  process.exitCode = 1;
  const script = option('--eval') ? fs.readFileSync(option('--eval'), 'utf8') : '';
  fs.mkdirSync(out, { recursive: true });
  const browser = await chooseBrowser();
  const written = [];
  try {
    for (const appearance of APPEARANCES) {
      const session = await browser.open(appearance);
      try {
        for (const width of WIDTHS) {
          const name = `${area}-${width}-${appearance}.png`;
          const file = path.join(out, `page-${name}`);
          await session.shot({ url, width, height: HEIGHT, script, file });
          written.push(file);
          const beside = native && path.join(native, `native-${name}`);
          if (!beside || !fs.existsSync(beside)) continue;
          const pageShot = fs.readFileSync(file);
          const nativeShot = fs.readFileSync(beside);
          const html = path.join(out, `pair-${area}-${width}-${appearance}.html`);
          fs.writeFileSync(html, pairPage(area, pageShot, nativeShot, width));
          const tallest = Math.max(HEIGHT, Math.ceil(pngSize(nativeShot).height * width / pngSize(nativeShot).width));
          const pair = path.join(out, `pair-${name}`);
          await session.shot({ url: `file://${path.resolve(html)}`, width: width * 2 + 48, height: tallest + 56, file: pair });
          written.push(pair);
        }
      } finally { await session.close(); }
    }
  } finally { await browser.done(); }
  process.stdout.write(`${written.join('\n')}\n(${browser.name})\n`);
  process.exitCode = 0;
}

main(process.argv.slice(2)).catch((e) => { process.stderr.write(`${e.message}\n`); process.exitCode = 1; });
