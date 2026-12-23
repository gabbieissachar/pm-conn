'use strict';

// What the tests of slice S3 build on (peersend.test.js, peerfiles.test.js, peerkept.test.js): whole nodes of the reader made of the real api.js, in this process, on unix sockets under /tmp
// (no TCP listener of any kind), each with a made-up lite page and fixture home, a stand-in for Herdr that records what it is asked to type, and, for a node of a private machine, links to
// the others (peers.js) that can be cut. A node of a shared machine answers its peer lane; a node of a private machine reads through links and also answers its own peer lane, so a test can
// reach it as a far node. Test support only: nothing in the reader loads this file. Nothing here writes a secret-looking file or touches the real Herdr, home or store.

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { create, TOKEN_HEADER, TOKEN_META } = require('./api');
const tailnet = require('./tailnet');
const peers = require('./peers');
const { A, tmp, turn, object, writeLive } = require('./peerkit');

const PORT = 18768;
const HOST = `localhost:${PORT}`;
// The phone listener's made-up address. Nothing is bound to it: a lab node's phone listener is a unix socket, and the address is what the real tailnet guard checks Host and Origin against.
const PHONE_IP = '100.64.0.9';
const PHONE_PORT = 40123;
const PHONE_HOST = `${PHONE_IP}:${PHONE_PORT}`;
const FETCH = { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty' };
const MACHINES = { 'x-transcript-reader-machines': '1' };   // what the page says and the native app does not
const PAGE = `<!doctype html><head>${TOKEN_META}<title>lite</title></head><body>lab</body>`;

function listen(server, socket) { return new Promise((resolve, reject) => { server.once('error', reject); server.listen(socket, () => resolve()); }); }

// One request to a node's reader socket as a browser through the owner's forward would make it: `json` is the parsed body, `raw` the text, `bytes` the body.
function ask(socket, { method = 'GET', target, headers = {}, body }) {
  const payload = body === undefined ? null : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: socket, path: target, method, agent: false, headers: { host: HOST, ...headers, ...(payload ? { 'content-type': 'application/json', 'content-length': payload.length } : {}) } }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => { const bytes = Buffer.concat(chunks); const raw = bytes.toString('utf8'); let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, bytes, json }); });
    });
    req.on('error', reject);
    req.end(payload || undefined);
  });
}

// A stand-in for Herdr: one running session with one idle Claude pane that runs `sessionId`. It answers what the reader asks and records every call; `prompts` is what was typed (each
// `agent prompt`), `keys` how many times the input box was emptied. `world.promptFails` makes the prompt call fail (a Herdr that did not answer in time), `world.promptHold` holds it back.
// `world.screen` is what the pane shows (null: Herdr will not show it); `world.onPrompt(text)` runs as the pane takes a message, as Claude Code would then write its log.
// `world.sips(args)` stands in for macOS's photo converter (null: a node without it); `world.sipsCalls` is every call of it.
function fakeHerdr({ sessionId, label = 'alpha', herdr = 'work', status = 'idle' } = {}) {
  const world = { calls: [], prompts: [], keys: 0, status, sessionId, promptFails: null, promptHold: null, screen: null, onPrompt: null, sips: null, sipsCalls: [] };
  const pane = () => ({ pane_id: 'w1:p1', tab_id: 'w1:t1', label, agent: 'claude', agent_status: world.status, agent_session: { value: world.sessionId }, terminal_title_stripped: 'Alpha work' });
  const ok = (value) => ({ code: 0, stdout: JSON.stringify(value) + '\n', stderr: '', timedOut: false, truncated: false });
  world.runner = async (bin, args) => {
    if (bin === '/usr/bin/sips') {
      world.sipsCalls.push(args);
      return world.sips ? world.sips(args) : { code: 1, stdout: '', stderr: 'fake: no sips here', timedOut: false, truncated: false };
    }
    world.calls.push(args.join(' '));
    if (args[0] === '-I' && world.reader) return world.reader(args.slice(2));   // reader.py, when a test stands in for it
    const rest = args[0] === '--session' ? args.slice(2) : args;
    if (args[0] === 'session' && args[1] === 'list') return ok({ sessions: [{ name: herdr, default: false, running: true }] });
    if (rest[0] === 'api' && rest[1] === 'snapshot') return ok({ result: { snapshot: { focused_pane_id: 'w1:p1', tabs: [{ tab_id: 'w1:t1', label }], panes: [pane()] } } });
    if (rest[0] === 'pane' && rest[1] === 'process-info') return ok({ result: { process_info: { foreground_processes: [{ pid: 4242, argv0: 'claude' }] } } });
    if (rest[0] === 'agent' && rest[1] === 'read' && world.screen !== null) return { code: 0, stdout: world.screen, stderr: '', timedOut: false, truncated: false };
    if (rest[0] === 'agent' && rest[1] === 'read') return { code: 1, stdout: '', stderr: 'fake herdr: no screen', timedOut: false, truncated: false };
    if (rest[0] === 'agent' && rest[1] === 'send-keys') { world.keys += 1; return ok({}); }
    if (rest[0] === 'agent' && rest[1] === 'prompt') {
      if (world.promptHold) await world.promptHold;
      if (world.promptFails) return { code: 1, stdout: '', stderr: world.promptFails.stderr || '', timedOut: Boolean(world.promptFails.timedOut), truncated: false };
      world.prompts.push(rest.slice(3).join(' '));
      if (world.onPrompt) world.onPrompt(world.prompts.at(-1));
      return ok({});
    }
    return { code: 1, stdout: '', stderr: 'fake herdr: unexpected ' + args.join(' '), timedOut: false, truncated: false };
  };
  return world;
}

// A node with a phone listener: api.js's real tailnet lane and its guard, with only the sign-in step stood in (a real sign-in needs a passcode file, which no test makes). `phone.authAge` is how
// long ago the passcode was typed; `phone.passcode: true` says one is set (what holds an ask for someone who is away).
function createWithPhone(options, phone) {
  if (!phone) return create(options);
  const real = tailnet.create;
  tailnet.create = (lane) => ({ ...real(lane), intercept: () => false, authAge: () => phone.authAge, hasPasscode: () => phone.passcode === true });
  try { return create(options); } finally { tailnet.create = real; }
}

// A node. `id`/`label`/`tier` are its machine's; `own` its conversations (peerkit.writeLive's), `session` the id its fake Herdr pane runs, `links` the links it reads through (peers.js specs;
// `kind: 'socket'` ones point at another node's `lane`), `files` { relative path under its home: text } written before it starts, `permissions` turns the permission asks on, `aliases` the
// other spellings of the home folder (the machine file's home_aliases): with the same alias on two nodes, one path string names a different file on each, as /Users/<name> does on the two machines.
// `phone` ({}) gives it a phone listener too (`node.phone.request` and `.post`); `env` is its environment; `serverLog(line)` takes the node's log lines. `now` replaces the node's clock. `log` gives the pane's session a Claude log (`append(record)` writes to it), so a Send's delivery can be read; `pause` replaces the node's waits (between clearing keys and reads of that log).
// `silenceMs` is long because both nodes of a lab share one process: a slow machine that stalls it for a second would take the link down between two steps of a test.
// Returns { api, supervisor, home, outDir, reader, lane, herdr, append(record), page(), request(target, ...), post(target, body), base, stop() }.
async function fullNode(t, { id = 'mac', label = 'The Mac', tier = 'private', own = null, session = A, links = [], files = {}, permissions = false, aliases = [], herdrLabel = 'alpha', pollMs = 30, pingMs = 80, backoff = () => 40, silenceMs = 20000, timeouts = {}, tempRoots = null, log = false, pause = null, now = null, phone = null, env = {}, tailnet = null, serverLog = null, claudeHomes = [] } = {}) {
  const signedIn = phone ? { authAge: 0, ...phone } : null;
  const base = tmp('pn-');
  const repo = path.join(base, 'repo');
  const outDir = path.join(repo, 'setup', 'transcript-reader', 'out');
  const home = path.join(base, 'home');
  fs.mkdirSync(home, { recursive: true });
  for (const [rel, text] of Object.entries(files)) { fs.mkdirSync(path.dirname(path.join(home, rel)), { recursive: true }); fs.writeFileSync(path.join(home, rel), text); }
  const conversations = own || [{ id: session, object: object(session, [turn(`hello from ${id}`, `reply on ${id}`)]), order: 1796637600 }];
  writeLive(outDir, conversations, { asOf: 1796637700 });
  fs.writeFileSync(path.join(outDir, 'live', 'index.html'), PAGE);
  fs.writeFileSync(path.join(outDir, 'prototype.stamp'), '1796637700');
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), conversations.map((c) => c.id).join('\n') + '\n');
  const logFile = path.join(base, 'projects', '-home-lab', session + '.jsonl');
  const append = (record) => fs.appendFileSync(logFile, JSON.stringify(record) + '\n');
  if (log) { fs.mkdirSync(path.dirname(logFile), { recursive: true }); append({ type: 'user', timestamp: '2026-12-10T05:00:00.000Z', message: { role: 'user', content: 'an earlier message' } }); }
  // the lite index's documents listing the files a conversation names (md-files.json is what md-open reads)
  const herdr = fakeHerdr({ sessionId: session, label: herdrLabel });
  const supervisor = links.length ? peers.create({ machine: { id, label, tier }, links, outDir, linkDir: tmp('lnk-'), backoff, silenceMs, timeouts }) : null;
  const api = createWithPhone({
    root: repo, outDir, port: PORT, runner: herdr.runner, homeDir: home, tempRoots: tempRoots || [path.join(base, 'tmp')], claudeSessionsDir: path.join(base, 'sessions'), projectsDir: path.join(base, 'projects'), claudeHomes,
    codexSessionsDir: path.join(base, 'codex'), copilotHomeDir: path.join(base, 'copilot'), pinsFile: path.join(base, 'pins.json'), starsFile: path.join(base, 'stars.json'), sheetFlagsFile: path.join(base, 'flags.json'),
    hiddenFile: path.join(base, 'hidden.json'), replyQueueFile: path.join(base, 'queue.json'), folderPinsFile: path.join(base, 'folderpins.json'), permissionsFile: path.join(base, 'perm.json'), permissionsHookFile: path.join(base, 'perm-hook.json'),
    homeAliases: aliases, env, ...(signedIn ? { tailnet: { ip: PHONE_IP, port: PHONE_PORT, passcodeFile: path.join(base, 'no-passcode') } } : tailnet ? { tailnet } : {}), ...(pause ? { pause } : {}), ...(now ? { now } : {}), ...(permissions ? { permissions: { sweepMs: 0 } } : {}), ...(serverLog ? { log: serverLog } : {}), ...(supervisor ? { peers: supervisor } : {}), peerLane: { machine: { id, label, tier }, commit: 'a'.repeat(40), pollMs, pingMs },
  }, signedIn);
  const reader = path.join(base, 'reader.sock'), lane = path.join(base, 'peer.sock');
  const readerServer = http.createServer((req, res) => { if (!api.handle(req, res, 'loopback')) { res.writeHead(404); res.end('not claimed'); } });
  const laneServer = http.createServer((req, res) => { if (!api.handle(req, res, 'peer')) { res.writeHead(404); res.end('not claimed'); } });
  await listen(readerServer, reader);
  await listen(laneServer, lane);
  const phoneSocket = path.join(base, 'phone.sock');
  const phoneServer = signedIn ? http.createServer((req, res) => { if (!api.handle(req, res, 'tailnet')) { res.writeHead(404); res.end('not claimed'); } }) : null;
  if (phoneServer) await listen(phoneServer, phoneSocket);
  if (supervisor) supervisor.start();
  const node = {
    api, supervisor, home, outDir, reader, lane, herdr, base, id, append,
    request: (target, extra = {}) => ask(reader, { target, headers: { ...FETCH, ...MACHINES, [TOKEN_HEADER]: api.guard.token, ...(extra.headers || {}) }, method: extra.method, body: extra.body }),
    post: (target, body, headers) => ask(reader, { method: 'POST', target, body, headers: { ...FETCH, ...MACHINES, origin: `http://${HOST}`, [TOKEN_HEADER]: api.guard.token, ...(headers || {}) } }),
    // As the native app asks (ReaderConnection.swift, ReaderWriter.swift): the token, and for a change the origin.
    asApp: (target, body) => ask(reader, { target, ...(body ? { method: 'POST', body } : {}), headers: { [TOKEN_HEADER]: api.guard.token, ...(body ? { origin: `http://${HOST}` } : {}) } }),
    stop: async () => { if (supervisor) supervisor.stop(); api.close(); const servers = [readerServer, laneServer, ...(phoneServer ? [phoneServer] : [])]; for (const server of servers) server.closeAllConnections(); await Promise.all(servers.map((server) => new Promise((r) => server.close(r)))); },
  };
  if (signedIn) {
    const own = { host: PHONE_HOST, ...FETCH, ...MACHINES, [TOKEN_HEADER]: api.guard.token };
    node.phone = Object.assign(signedIn, {
      request: (target, extra = {}) => ask(phoneSocket, { target, headers: { ...own, ...(extra.headers || {}) }, method: extra.method, body: extra.body }),
      post: (target, body) => ask(phoneSocket, { method: 'POST', target, body, headers: { ...own, origin: `http://${PHONE_HOST}` } }),
    });
  }
  t.after(() => node.stop());
  return node;
}

// A relay between a near node and a far node's peer lane that can be cut: a unix socket that copies each connection to the far one. `cut()` ends every connection now and refuses the next
// ones (the link goes down); `cutAfterRequest()` lets the next request reach the far node and ends the connection before the answer comes back (the case a Send cannot tell the outcome of);
// `mend()` takes the cut away. Counts what went through.
async function cuttableLink(t, farSocket) {
  const dir = tmp('cut-');
  const socket = path.join(dir, 'near-to-far.sock');
  // `olderNode`: the far node is made to look like a copy that does not know the phone's operation names (they reach it under names of the same length that it never registered).
  const world = { far: farSocket, open: new Set(), cutting: false, afterRequest: false, stallReads: false, olderNode: false, requests: 0, delivered: [] };
  const server = net.createServer((client) => {
    if (world.cutting) { client.destroy(); return; }
    const upstream = net.connect(world.far);
    world.open.add(client); world.open.add(upstream);
    let sentRequest = false, reading = false;
    client.on('data', (chunk) => {
      if (!sentRequest && /^POST \/peer\/v1\/do\//.test(chunk.toString('latin1', 0, 40))) { sentRequest = true; world.requests += 1; world.delivered.push(chunk.toString('latin1', 0, 60).split('\r\n')[0]); }
      if (/^GET \/peer\/v1\/read\//.test(chunk.toString('latin1', 0, 40))) reading = true;
      if (!upstream.destroyed) upstream.write(world.olderNode ? Buffer.from(chunk.toString('latin1').replace(/\/peer\/v1\/(do|read)\/phone-/g, '/peer/v1/$1/older-'), 'latin1') : chunk);
    });
    const stalled = () => world.stallReads && reading;   // the far node stopped answering readings, and leaves their connections open; the link itself still looks up
    upstream.on('data', (chunk) => {
      if (stalled()) return;
      if (world.afterRequest && sentRequest) { world.afterRequest = false; world.cutting = true; for (const s of world.open) s.destroy(); return; }   // the request was delivered; the answer never is
      if (!client.destroyed) client.write(chunk);
    });
    const gone = () => { world.open.delete(client); world.open.delete(upstream); client.destroy(); upstream.destroy(); };
    // an end is passed on after what was written has been sent (a destroy would drop the answer's last bytes)
    client.on('end', () => upstream.end()); upstream.on('end', () => { if (!stalled()) client.end(); });
    client.on('error', gone); upstream.on('error', gone); client.on('close', () => { if (!upstream.destroyed) upstream.end(); world.open.delete(client); }); upstream.on('close', () => { if (!client.destroyed && !stalled()) client.end(); world.open.delete(upstream); });
  });
  await listen(server, socket);
  t.after(() => { for (const s of world.open) s.destroy(); server.close(); });
  return Object.assign(world, { socket, dir, cut() { world.cutting = true; for (const s of world.open) s.destroy(); }, cutAfterRequest() { world.afterRequest = true; }, mend() { world.cutting = false; world.afterRequest = false; } });
}

module.exports = { fullNode, fakeHerdr, cuttableLink, ask, PORT, HOST, FETCH, A };
