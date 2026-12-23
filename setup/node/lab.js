'use strict';

// A lab for the node's tests: a stamped copy of this checkout's setup/ in a folder of its own (so a test runs only the files a node holds, and finds
// out what is missing from a node), a fixture home with one conversation, the fake Herdr first on PATH, a machine file, and requests that go straight
// to a node's unix socket carrying the Host a browser through the owner's SSH forward would send (localhost:<the node's port>). The lab opens no TCP
// listener of any kind (a lab of a private machine, which a test of loopback asks for, does bind its two ports), so it may run on a shared machine. Nothing here touches the real home or the real Herdr,
// and a stand-in `tailscale` that knows no address (FAKE_TAILSCALE_IP names one) comes first on PATH, so no lab reaches the machine's real Tailscale.
// Folders are made under /tmp (a socket address holds at most about 100 bytes); a lab's folder is removed by lab.stop().

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { spawnSync } = require('child_process');
const stamp = require('./stamp');

const REPO = path.resolve(__dirname, '..', '..');
const SESSION_ID = 'aaaaaaaa-1111-4111-8111-111111111111';
const COMMIT = 'c'.repeat(40);
const tmp = (prefix = 'cn-') => fs.mkdtempSync(path.join('/tmp', prefix));

const left = (rel) => [...stamp.LEFT_OUT, ...stamp.RUNTIME].some((item) => rel === item || rel.startsWith(item + '/')) || /(^|\/)(__pycache__|node_modules|\.git)(\/|$)/.test(rel) || /\.pyc$/.test(rel);

// The files a node holds, copied from the checkout into <base>/root and stamped.
function copyTree(base) {
  const root = path.join(base, 'root');
  const copyDir = (rel) => {
    for (const entry of fs.readdirSync(path.join(REPO, rel), { withFileTypes: true })) {
      const next = rel + '/' + entry.name;
      if (left(next)) continue;
      if (entry.isDirectory()) copyDir(next);
      else if (entry.isFile()) { fs.mkdirSync(path.dirname(path.join(root, next)), { recursive: true }); fs.copyFileSync(path.join(REPO, next), path.join(root, next)); }
    }
  };
  copyDir('setup');
  fs.mkdirSync(path.join(root, 'apps'), { recursive: true });
  fs.copyFileSync(path.join(REPO, 'apps', 'wip-herdr-workspace-organizer.html'), path.join(root, 'apps', 'wip-herdr-workspace-organizer.html'));
  stamp.write({ root, commit: COMMIT });
  return root;
}

const freePort = () => new Promise((resolve, reject) => {
  const server = net.createServer();
  server.once('error', reject);
  server.listen(0, '127.0.0.1', () => { const { port } = server.address(); server.close(() => resolve(port)); });
});

// A shared-tier lab (a node) opens no TCP listener, so it takes its two port numbers without asking the system for a free one: on a socket the number is only what the
// browser's address and the owner's forward say, and nothing binds it. They are apart from each other and from the numbers the owner's own servers use (8443, 8767, 8768).
const unboundPorts = () => {
  const first = 20000 + Math.floor(Math.random() * 10000);
  return [first, first + 10000];
};

// One lab: { root, home, nodeDir, env, run(script, ...args), request, readerToken, ... }.
// `id` and `label` are the machine file's; `session` the one conversation of its fixture home ({ id, user, reply }); `links` a links file's entries (links.js), written beside the machine file.
async function makeLab({ tier = 'shared', aliases = [], copy = true, page: withPage = true, id = 'labn', label = 'lab node', session = {}, links = null } = {}) {
  const base = tmp();
  const sessionId = session.id || SESSION_ID;
  const home = path.join(base, 'home');
  const bin = path.join(base, 'bin');
  fs.mkdirSync(path.join(home, '.claude', 'projects', '-lab-alpha'), { recursive: true });
  fs.mkdirSync(bin);
  const sessionLog = path.join(home, '.claude', 'projects', '-lab-alpha', sessionId + '.jsonl');
  fs.writeFileSync(sessionLog, [
    { type: 'user', message: { role: 'user', content: session.user || 'hello lab' }, timestamp: '2026-12-07T10:00:00.000Z', sessionId, cwd: '/lab/alpha', uuid: 'u1' },
    { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: session.reply || 'hi from the lab' }] }, timestamp: '2026-12-07T10:00:05.000Z', sessionId, cwd: '/lab/alpha', uuid: 'a1' },
  ].map((line) => JSON.stringify(line)).join('\n') + '\n');
  fs.writeFileSync(path.join(bin, 'herdr'), `#!/bin/sh\nexec ${JSON.stringify(process.execPath)} ${JSON.stringify(path.join(__dirname, 'fake-herdr.js'))} "$@"\n`, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'tailscale'), '#!/bin/sh\n[ "$1 $2" = "ip -4" ] && [ -n "$FAKE_TAILSCALE_IP" ] && echo "$FAKE_TAILSCALE_IP" && exit 0\nexit 1\n', { mode: 0o755 });
  const machineFile = path.join(base, 'machine.json');
  fs.writeFileSync(machineFile, JSON.stringify({ id, label, tier, home_aliases: aliases }));
  const linksFile = path.join(base, 'links.json');
  if (links) fs.writeFileSync(linksFile, JSON.stringify({ links }));
  const root = copy ? copyTree(base) : path.join(base, 'root');
  const nodeDir = path.join(base, 'node');
  const [readerPort, organizerPort] = tier === 'shared' ? unboundPorts() : [await freePort(), await freePort()];
  const env = {
    PATH: `${bin}:${path.dirname(process.execPath)}:${process.env.PATH}`, HOME: home, LANG: 'C', FAKE_HERDR_SESSION: sessionId, FAKE_HERDR_LOG: path.join(base, 'herdr.log'), FAKE_HERDR_SESSION_LOG: sessionLog,
    // the links file and the folder of the links' own sockets are the lab's, whatever the machine's real ones are
    CONN_MACHINE_FILE: machineFile, CONN_LINKS_FILE: linksFile, CONN_LINK_DIR: path.join(base, 'lnk'), CONN_NODE_DIR: nodeDir, CONN_NODE_READER_PORT: String(readerPort), CONN_NODE_ORGANIZER_PORT: String(organizerPort),
  };
  // A page for the reader to serve, with the token slot a real build leaves in it: the build itself is another suite's work.
  const page = path.join(root, 'setup', 'transcript-reader', 'out', 'live', 'index.html');
  if (copy && withPage) { fs.mkdirSync(path.dirname(page), { recursive: true }); fs.writeFileSync(page, '<!doctype html><head><meta name="reader-token" content="__READER_TOKEN__"><meta name="reader-turns" content=""></head>LAB PAGE'); }
  const lab = {
    base, home, root, nodeDir, env, readerPort, organizerPort, machineFile, linksFile, sessionId, readerSocket: path.join(nodeDir, 'reader.sock'), organizerSocket: path.join(nodeDir, 'organizer.sock'), peerSocket: path.join(nodeDir, 'peer.sock'),
    // the links file, written (or replaced) before the node starts
    setLinks: (entries) => fs.writeFileSync(linksFile, JSON.stringify({ links: entries })),
    // the reading list and the pages, built once from the fixture home (what node.sh build does after a Sync lists a session)
    build() {
      const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
      fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });
      fs.writeFileSync(path.join(outDir, 'sessions.txt'), sessionId + '\n');
      return spawnSync('bash', [path.join(root, 'setup/node/node.sh'), 'build'], { env, encoding: 'utf8', timeout: 180000 });
    },
    run: (script, ...args) => spawnSync('bash', [path.join(root, script), ...args], { env, encoding: 'utf8', timeout: 120000 }),
    node: (script, ...args) => spawnSync(process.execPath, [path.join(root, script), ...args], { env, encoding: 'utf8', timeout: 60000 }),
    // A request as the owner's forward delivers a browser's: over the node's socket, with the Host naming localhost and the port of the node's address (reader or organizer).
    // Each on a connection of its own: run() blocks this process, and one kept open meanwhile is closed by the server after 5 s, so the request after a slow run failed on it (EPIPE).
    request({ port, path: target, method = 'GET', headers = {}, body }) {
      const payload = body === undefined ? undefined : JSON.stringify(body);
      const socketPath = port === readerPort ? lab.readerSocket : lab.organizerSocket;
      return new Promise((resolve, reject) => {
        const req = http.request({ socketPath, path: target, method, agent: false, headers: { host: `localhost:${port}`, ...headers, ...(payload ? { 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload) } : {}) } }, (res) => {
          let raw = '';
          res.setEncoding('utf8');
          res.on('data', (chunk) => { raw += chunk; });
          res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw, json: () => JSON.parse(raw) }));
        });
        req.on('error', reject);
        if (payload) req.write(payload);
        req.end();
      });
    },
    // The reader page opened in a tab (it carries the token), and the token it gave.
    async readerToken(port) {
      const page = await lab.request({ port, path: '/setup/transcript-reader/out/live/index.html', headers: { 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', 'sec-fetch-site': 'none' } });
      const found = /name="reader-token" content="([0-9a-f]{64})"/.exec(page.raw);
      return { page, token: found && found[1] };
    },
    async stop() { lab.run('setup/node/node.sh', 'stop'); fs.rmSync(base, { recursive: true, force: true }); },
  };
  return lab;
}

module.exports = { makeLab, copyTree, freePort, tmp, REPO, SESSION_ID, COMMIT };
