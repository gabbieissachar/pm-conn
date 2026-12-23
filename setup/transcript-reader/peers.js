'use strict';

// The link supervisor and the peer client of a private node: it keeps one connection to each machine it is linked to (setup/node/links.js), holds that machine's session list
// in memory, fetches its conversations through a cache, and merges its list into this node's own (README "One list"). The far side of the connection is peerlane.js.
//
// One link, from this machine to another, is a state machine that runs for as long as the node does:
//
//   transport   `ssh` links: ask the far machine where its peer socket is (`node.sh paths`), then keep one `ssh -N -L <local socket>:<far socket>` running, with the options the spec
//               fixes (BatchMode, StrictHostKeyChecking=yes, ForwardAgent=no, no reverse -R forward ever: nothing on the far machine gets a path to this one), and restart it with a
//               pause that grows when it ends. `socket` links (two nodes on one machine: the labs and the tests) connect to the far socket directly.
//   hello       ask who answers: it must be the machine the link names, of the tier the link names, and speak this node's API version (peershape.PEER_API). A different version is
//               "needs update": that machine is listed with both commits and none of its sessions is merged. A different id or tier is refused as "not the machine this link names".
//   list        GET sessions, rebuilt through peershape (check at the door), kept in memory; and the stream (SSE) is held open, so a change on the far side reaches this node in the
//               time it takes a message to cross, and the page's 2-second poll costs no call across the link ("watched, not polled").
//   down        any failure (the tunnel ends, the stream goes silent for 35 s, an answer is refused, the far node is stopped) makes the machine "down", with the time and the reason;
//               its last list stays, greyed, and the link starts again after a pause. Nothing here ever touches this node's own sessions: a link cannot take the Mac down.
//
// S3 adds the way back (README "Send and files across machines"): `act`, `read` and `view` ask the far node to do something with its own sessions and files, through the same connection. Each one
// says what it knows of the outcome when it fails, because a Send that was cut off is not a Send that did not happen:
//   PeerError.sent === false   nothing reached the far node (the link is down, the connection was refused, the far node is older than this one): nothing was done there
//   PeerError.sent === true    the request was written and no complete answer came: whether it was done is NOT known (the page says "not confirmed" and offers a retry that carries the
//                              same send id, which the far node's ledger turns into "already sent" or a first try; sendledger.js)
//   PeerError.refused          the far node answered with its own refusal (code and sentence kept, as text): it did not do it
// Every answer is rebuilt through peershape.js before anything else reads it.
//
// What this node holds of another machine: only data about its sessions (the list, and the conversations and answer sheets opened, in out/peers/<id>/, owner-only). Nothing of this machine goes
// the other way except the questions themselves (spec 5.3).

const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');
const zlib = require('zlib');
const { spawn: realSpawn } = require('child_process');
const shape = require('./peershape');
const linksLib = require('../node/links');

const STREAM_SILENCE_MS = 35000;
const HELLO_TIMEOUT_MS = 8000;
const LIST_TIMEOUT_MS = 15000;
// The least time between two fetches of a far list: a far node that sends a new revision with every event cannot make this node fetch, shape, write and announce a list without a pause.
const MIN_LIST_GAP_MS = 1000;
const OBJECT_TIMEOUT_MS = 45000;
const TUNNEL_WAIT_MS = 20000;
const RECHECK_UPDATE_MS = 30000;
const BACKOFF_MS = [1000, 2000, 4000, 8000, 15000, 30000];
const CACHE_PER_MACHINE_BYTES = 512 * 1024 * 1024;
const KEEP_STAMPS = 2;
const ACT_TIMEOUT_MS = { send: 60000, upload: 120000, reopen: 180000, close: 180000 };   // a reopen or close waits for that node's rebuild, then runs its own
const DEFAULT_ACT_TIMEOUT_MS = 30000;
const REMOTE_SOCKET_RE = /^\/[A-Za-z0-9_./@-]{1,200}$/;

class PeerError extends Error {
  constructor(code, message, status = 502, sent = false) { super(message); this.code = code; this.status = status; this.sent = sent; }
}

const sleepFor = (ms) => new Promise((resolve) => { const t = setTimeout(resolve, ms); if (t.unref) t.unref(); });
const sha = (bytes) => crypto.createHash('sha1').update(bytes).digest('hex').slice(0, 16);
// What a conversation holds after shaping. A cached object is named for the shape that made it (peershape.js as it is now), so one made before the shape passed on something more, which lacks
// it, is asked for again; it is still what is shown while its machine does not answer.
const SHAPE_VERSION = sha(fs.readFileSync(require.resolve('./peershape'))).slice(0, 8);

// One request to a unix socket: the answer's status, headers and body (decoded when gzip, and never more than maxBytes of it). A failure carries `sent`: whether the request had reached the far
// node's socket (the connection was made) when it failed. Before that nothing was delivered; after it, whether the far node did it is unknown.
function socketRequest(socketPath, target, { method = 'GET', headers = {}, body = null, timeoutMs = LIST_TIMEOUT_MS, maxBytes = shape.MAX_LIST_BYTES } = {}) {
  return new Promise((resolve, reject) => {
    // A request that is cut from here (too big, too slow) fails on the response or on the request, whichever the socket reports first: the first reason given is the one told.
    let failure = null, settled = false, connected = false;
    const fail = (error) => { if (settled) return; settled = true; const out = failure || error; if (out && typeof out === 'object' && out.sent === undefined) out.sent = connected; reject(out); };
    const stop = (error) => { failure = failure || error; req.destroy(); fail(error); };
    const payload = body === null ? null : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
    const req = http.request({ socketPath, path: target, method, agent: false, headers: { host: 'peer', 'accept-encoding': 'gzip', ...headers, ...(payload ? { 'content-type': 'application/json', 'content-length': payload.length } : {}) } }, (res) => {
      const chunks = [];
      let size = 0;
      const source = res.headers['content-encoding'] === 'gzip' ? res.pipe(zlib.createGunzip()) : res;
      source.on('data', (chunk) => {
        size += chunk.length;
        if (size > maxBytes) { stop(new PeerError('too_big', 'The answer is bigger than a node may send.', 502, true)); return; }
        chunks.push(chunk);
      });
      source.on('end', () => { if (!settled) { settled = true; resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }); } });
      source.on('error', fail);
      res.on('error', fail);
      res.on('close', () => { if (!res.complete) fail(Object.assign(new Error('The connection was cut before the answer ended.'), { code: 'ECONNRESET' })); });
    });
    req.on('socket', (socket) => { if (socket.connecting) socket.once('connect', () => { connected = true; }); else connected = true; });
    req.setTimeout(timeoutMs, () => stop(new PeerError('timeout', 'The far node did not answer in time.', 502, connected)));
    req.on('error', fail);
    req.end(payload || undefined);
  });
}
const socketGet = (socketPath, target, options) => socketRequest(socketPath, target, options);

// The stream: calls onEvent(name, data) for each event, and resolves when it ends. `handle.close()` ends it from here.
function socketStream(socketPath, target, { headers = {}, onEvent, handle }) {
  return new Promise((resolve, reject) => {
    let failure = null, settled = false;
    const fail = (error) => { if (settled) return; settled = true; reject(failure || error); };
    const done = () => { if (!settled) { settled = true; resolve(); } };
    const req = http.request({ socketPath, path: target, method: 'GET', agent: false, headers: { host: 'peer', accept: 'text/event-stream', ...headers } }, (res) => {
      if (res.statusCode !== 200) { res.resume(); fail(new PeerError('stream_refused', `The far node refused the stream (${res.statusCode}).`)); return; }
      let buffer = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => {
        buffer += chunk;
        if (buffer.length > 1_000_000) { failure = failure || new PeerError('too_big', 'The stream sent too much without ending an event.'); req.destroy(); fail(failure); return; }
        let at;
        while ((at = buffer.indexOf('\n\n')) >= 0) {
          const block = buffer.slice(0, at);
          buffer = buffer.slice(at + 2);
          let name = 'message', data = '';
          for (const line of block.split('\n')) {
            if (line.startsWith('event: ')) name = line.slice(7).trim();
            else if (line.startsWith('data: ')) data += line.slice(6);
          }
          let parsed = null;
          try { parsed = JSON.parse(data); } catch { parsed = null; }
          try { onEvent(name, parsed); } catch { /* an event that cannot be used is no reason to drop the stream */ }
        }
      });
      res.on('end', done);
      res.on('error', fail);
    });
    handle.close = () => { try { req.destroy(); } catch { /* gone */ } done(); };
    req.on('error', fail);
    req.end();
  });
}

function privateFolder(dir) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stat = fs.lstatSync(dir);
  if (stat.isSymbolicLink() || !stat.isDirectory()) throw new Error(`${dir} is not a plain folder`);
  if (typeof process.getuid === 'function' && stat.uid !== process.getuid()) throw new Error(`${dir} belongs to another account`);
  if ((stat.mode & 0o077) !== 0) fs.chmodSync(dir, 0o700);
}

function writePrivate(file, bytes) {
  const partial = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.partial`;
  const fd = fs.openSync(partial, 'w', 0o600);
  try { fs.writeSync(fd, bytes); fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
  fs.renameSync(partial, file);
}

// The ssh arguments of a link's tunnel (exported for the tests: what the owner's ssh is asked to do is a thing the spec fixes).
function sshBase(spec, extra = []) {
  return [...(spec.ssh_config ? ['-F', spec.ssh_config] : []),
    '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'ForwardAgent=no', '-o', 'ForwardX11=no', '-o', 'ClearAllForwardings=no', ...extra];
}
function tunnelArgs(spec, { local, remote, control }) {
  return [...sshBase(spec, ['-o', 'ExitOnForwardFailure=yes', '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=3', '-o', 'StreamLocalBindUnlink=yes',
    '-o', 'ControlMaster=yes', '-o', `ControlPath=${control}`]), '-N', '-L', `${local}:${remote}`, '--', spec.ssh];
}
const pathsArgs = (spec) => [...sshBase(spec, ['-o', 'ConnectTimeout=10', '-o', 'ControlMaster=no', '-o', 'ControlPath=none']), '--', spec.ssh, `${spec.node_dir ? `CONN_NODE_DIR=${spec.node_dir} ` : ''}bash ${spec.dest}/setup/node/node.sh paths`];

// The conversation as the page is given it from another machine: every file id it holds becomes "<machine>.<id>". The far node's ids are a hash of a path, so the same path on two machines
// is the same id; qualified, an id names one machine, and every route that takes it (html-open, image-open, md-open, text-open) sends it to that machine's link, with nothing to fall back
// to on this one. The documents also say which machine they are on (`machine`), for the page's file links and for Conn, which opens no file of another machine.
function qualify(value, machineId) {
  const q = (id) => `${machineId}.${id}`;
  const out = { ...value };
  if (value.documents) {
    out.documents = {};
    for (const [id, meta] of Object.entries(value.documents)) out.documents[q(id)] = { ...meta, id: q(id), machine: machineId };
  }
  // A turn's answer sheet is opened by an address naming a session: this conversation's own, whatever the far node wrote there, so no link can open another conversation's sheet.
  const own = String(value.id || '').slice(0, 8);
  out.exchanges = value.exchanges.map((exchange) => {
    if (!exchange.documents && !exchange.input_documents && !exchange.sheet) return exchange;
    const turn = { ...exchange };
    if (exchange.sheet) turn.sheet = `${own}${exchange.sheet.slice(exchange.sheet.indexOf(':'))}`;
    if (exchange.documents) turn.documents = exchange.documents.map(q);
    if (exchange.input_documents) turn.input_documents = exchange.input_documents.map(q);
    return turn;
  });
  return out;
}

// The same bytes with nothing in them that acts by machine, for a client that reads no `machine` (the native reader): it would open a listed file by its path on the machine it runs on, and
// send an answer sheet's line with no machine. So no file is named and no card or sheet is offered. Bytes that hold none are passed as they are.
const BY_MACHINE = ['documents', 'input_documents', 'sheet', 'sheet_cards', 'sheet_count', 'typed'];
function withoutFiles(bytes) {
  const value = JSON.parse(bytes.toString('utf8'));
  if (!Object.keys(value.documents || {}).length && !value.exchanges.some((exchange) => BY_MACHINE.some((key) => Object.hasOwn(exchange, key)))) return bytes;
  delete value.documents;
  value.exchanges = value.exchanges.map((exchange) => Object.fromEntries(Object.entries(exchange).filter(([key]) => !BY_MACHINE.includes(key))));
  return Buffer.from(JSON.stringify(value));
}

// ---------------------------------------------------------------------------------------------------------------------------------- one link

function createLink({ spec, machine, dir, cacheDir, commit, spawn, ssh, now, onChange, backoff, silenceMs = STREAM_SILENCE_MS, timeouts = {} }) {
  const log = [];
  const state = {
    status: 'down', since: null, reason: 'connecting', as_of: 0, remote: null, skew: null,
    token: null, list: null, listAt: 0, rev: null, attempts: 0, kept: null,
  };
  const local = path.join(dir, `${spec.id}.sock`);
  const control = path.join(dir, `${spec.id}.ctl`);
  const pidFile = path.join(dir, `${spec.id}.pid`);
  let stopped = false, tunnel = null, tunnelError = '', wake = null, streamHandle = null;

  // The list the last run left (so a node started while the far machine is down still has something to grey out).
  const listFile = path.join(cacheDir, 'list.json');
  try {
    const kept = JSON.parse(fs.readFileSync(listFile, 'utf8'));
    const checked = shape.shapeList({ api: shape.PEER_API, machine: kept.machine, rev: kept.rev, as_of: kept.as_of, sessions: kept.sessions, kept: kept.kept });
    if (checked.value.machine.id === spec.id) { state.list = checked.value; state.listAt = Number(kept.at) || 0; state.as_of = checked.value.as_of || 0; state.rev = checked.value.rev; state.kept = checked.value.kept || null; }
  } catch { /* nothing kept, or not usable */ }

  const setStatus = (status, reason, extra = {}) => {
    const before = [state.status, state.reason, state.remote && state.remote.commit].join('|');
    // "Not reachable since": the moment this run saw it stop being up. A link that has not been up in this run has no such moment (a node started while the machine is down does not know when it stopped answering): `listAt` is only when the list it holds last changed.
    if (status === 'up') state.since = null;
    else if (state.status === 'up') state.since = now() / 1000;
    state.status = status; state.reason = reason;
    Object.assign(state, extra);
    if ([state.status, state.reason, state.remote && state.remote.commit].join('|') !== before) onChange(spec.id);
  };
  const setDown = (reason) => setStatus('down', reason);

  // Why a failure is worth telling the owner, in one sentence that names the machine.
  const why = (error) => {
    const name = spec.label;
    if (error instanceof PeerError) return ['too_big', 'timeout', 'stream_refused'].includes(error.code) ? `${name}: ${error.message}` : error.message;
    if (error instanceof shape.ShapeError) return `${name} sent an answer this machine does not accept (${error.message})`;
    const code = error && error.code;
    if (code === 'ENOENT' || code === 'ECONNREFUSED') return `the node on ${name} is not answering`;
    if (code === 'ECONNRESET' || code === 'EPIPE') return `the connection to ${name} was cut`;
    return `${name}: ${(error && error.message) || 'unknown failure'}`;
  };

  // ---- transport
  // A process ended by a signal (a kill from outside) has no exit code: signalCode says it is gone.
  const tunnelAlive = () => Boolean(tunnel) && tunnel.exitCode === null && tunnel.signalCode === null && !tunnel.killed;
  async function discover() {
    return new Promise((resolve, reject) => {
      let out = '', err = '';
      const child = spawn(ssh, pathsArgs(spec), { stdio: ['ignore', 'pipe', 'pipe'] });
      const timer = setTimeout(() => { try { child.kill('SIGTERM'); } catch { /* gone */ } }, 25000);
      child.stdout.on('data', (d) => { if (out.length < 8192) out += d; });
      child.stderr.on('data', (d) => { if (err.length < 4096) err += d; });
      child.on('error', (error) => { clearTimeout(timer); reject(new PeerError('ssh_missing', `ssh could not be started (${error.code || error.message})`)); });
      child.on('close', (code) => {
        clearTimeout(timer);
        if (code !== 0) { reject(new PeerError('ssh_failed', `ssh to ${spec.ssh} failed${err.trim() ? ': ' + err.trim().split('\n').pop().slice(0, 160) : ` (exit ${code})`}`)); return; }
        const found = /^peer_socket=(.*)$/m.exec(out);
        const value = found ? found[1].trim() : '';
        if (!REMOTE_SOCKET_RE.test(value) || value.includes('..')) { reject(new PeerError('no_peer_socket', `${spec.label} reports no peer socket (its copy of the code is older than this one: copy it again, setup/node/deploy.sh)`)); return; }
        resolve(value);
      });
    });
  }
  async function ensureTransport() {
    if (spec.kind === 'socket') return spec.socket;
    if (tunnelAlive() && fs.existsSync(local)) return local;
    stopTunnel();
    const remote = await discover();
    if (stopped) throw new PeerError('stopped', 'stopped');
    privateFolder(dir);
    try { fs.unlinkSync(local); } catch { /* none */ }
    tunnelError = '';
    reapOld();
    const child = spawn(ssh, tunnelArgs(spec, { local, remote, control }), { stdio: ['ignore', 'ignore', 'pipe'] });
    tunnel = child;
    try { fs.writeFileSync(pidFile, String(child.pid), { mode: 0o600 }); } catch { /* only the cleanup of a crash needs it */ }
    child.stderr.on('data', (d) => { if (tunnelError.length < 2048) tunnelError += d; });
    child.on('error', () => { /* seen through exitCode below */ });
    const gone = new Promise((_, reject) => child.once('close', (code) => reject(new PeerError('tunnel_ended', `the ssh connection to ${spec.ssh} ended${tunnelError.trim() ? ': ' + tunnelError.trim().split('\n').pop().slice(0, 160) : ` (exit ${code})`}`))));
    gone.catch(() => {});
    const up = (async () => {
      const until = Date.now() + TUNNEL_WAIT_MS;
      while (Date.now() < until) {
        if (child.exitCode !== null) return null;
        const ok = await new Promise((resolve) => { const probe = net.connect(local); probe.once('connect', () => { probe.destroy(); resolve(true); }); probe.once('error', () => resolve(false)); });
        if (ok) return local;
        await sleepFor(150);
      }
      throw new PeerError('tunnel_timeout', `the ssh connection to ${spec.ssh} did not come up in ${TUNNEL_WAIT_MS / 1000} s`);
    })();
    const result = await Promise.race([up, gone]);
    if (!result) throw new PeerError('tunnel_ended', `the ssh connection to ${spec.ssh} ended${tunnelError.trim() ? ': ' + tunnelError.trim().split('\n').pop().slice(0, 160) : ''}`);
    return result;
  }
  function stopTunnel() {
    if (!tunnel) return;
    try { tunnel.kill('SIGTERM'); } catch { /* gone */ }
    tunnel = null;
    try { fs.unlinkSync(pidFile); } catch { /* none */ }
  }
  // An ssh that an earlier run of this node left behind (a node killed without cleanup): ended, if the process under that number is still the ssh of this link's socket.
  function reapOld() {
    let pid = 0;
    try { pid = Number(fs.readFileSync(pidFile, 'utf8')); } catch { return; }
    if (!Number.isInteger(pid) || pid < 2) return;
    try {
      const command = require('child_process').spawnSync('ps', ['-o', 'command=', '-p', String(pid)], { encoding: 'utf8', timeout: 3000 }).stdout || '';
      if (/(^|\/| )ssh /.test(command) && command.includes(local)) process.kill(pid, 'SIGTERM');
    } catch { /* gone, or not ours */ }
    try { fs.unlinkSync(pidFile); } catch { /* none */ }
  }

  // ---- talking to the far node
  const authed = () => ({ 'x-peer-token': state.token || '' });
  async function hello(socketPath) {
    const answer = await socketGet(socketPath, '/peer/v1/hello', { timeoutMs: timeouts.hello || HELLO_TIMEOUT_MS, maxBytes: shape.MAX_HELLO_BYTES });
    if (answer.status !== 200) throw new PeerError('hello_refused', `${spec.label} refused hello (${answer.status})`);
    const { value } = shape.shapeHello(JSON.parse(answer.body.toString('utf8')));
    if (value.machine.id !== spec.id || value.machine.tier !== spec.tier) {
      throw new PeerError('wrong_machine', `the node that answers is "${value.machine.id}" (${value.machine.tier}), not "${spec.id}" (${spec.tier}) as this link says`);
    }
    state.token = value.token;
    state.skew = Math.round((value.now - now() / 1000) * 10) / 10;
    return value;
  }
  async function fetchList(socketPath) {
    const answer = await socketGet(socketPath, '/peer/v1/sessions', { headers: authed(), timeoutMs: timeouts.list || LIST_TIMEOUT_MS, maxBytes: shape.MAX_LIST_BYTES });
    if (answer.status === 403) throw new PeerError('bad_token', `${spec.label} was restarted`);
    if (answer.status !== 200) throw new PeerError('list_refused', `${spec.label} refused the session list (${answer.status})`);
    const { value, dropped } = shape.shapeList(JSON.parse(answer.body.toString('utf8')));
    if (value.api !== shape.PEER_API) throw new PeerError('api_changed', `${spec.label} changed its API version`);
    if (value.machine.id !== spec.id || value.machine.tier !== spec.tier) throw new PeerError('wrong_machine', `the node that answers is "${value.machine.id}", not "${spec.id}" as this link says`);
    return { value, dropped };
  }
  function takeList({ value, dropped }) {
    const changed = value.rev !== state.rev;
    if (changed) state.listAt = now() / 1000;
    state.list = value; state.rev = value.rev; state.as_of = value.as_of || 0; state.dropped = dropped; state.kept = value.kept || null;
    setStatus('up', '', {});
    if (changed) {
      onChange(spec.id);
      try { privateFolder(cacheDir); writePrivate(listFile, JSON.stringify({ machine: value.machine, rev: value.rev, as_of: value.as_of, at: state.listAt, sessions: value.sessions, kept: value.kept })); } catch { /* the list is kept in memory anyway */ }
    }
  }

  // Read the list and take it, unless a read asked for later has been taken already: an older answer never replaces a newer one.
  let asked = 0, taken = 0;
  async function readList(socketPath) {
    const n = ++asked;
    const found = await fetchList(socketPath);
    if (n < taken) return;
    taken = n;
    takeList(found);
  }

  async function follow(socketPath) {
    await readList(socketPath);
    state.attempts = 0;
    let lastEvent = Date.now();
    let refreshing = false, again = false, endedFor = null, lastFetch = Date.now();
    const handle = { close: null };
    streamHandle = handle;
    const end = (reason) => { if (!endedFor) endedFor = reason; if (handle.close) handle.close(); };
    const refresh = async () => {
      if (refreshing) { again = true; return; }
      refreshing = true;
      try {
        do {
          again = false;
          const wait = (timeouts.listGap === undefined ? MIN_LIST_GAP_MS : timeouts.listGap) - (Date.now() - lastFetch);
          if (wait > 0) await sleepFor(wait);
          lastFetch = Date.now();
          await readList(socketPath);
        } while (again);
      } catch (error) { end(why(error)); } finally { refreshing = false; }
    };
    const watchdog = setInterval(() => { if (Date.now() - lastEvent > silenceMs) end(`${spec.label} has been silent for ${Math.round(silenceMs / 1000)} s`); }, Math.min(2000, Math.max(20, Math.floor(silenceMs / 4))));
    if (watchdog.unref) watchdog.unref();
    try {
      await socketStream(socketPath, '/peer/v1/stream', {
        headers: authed(), handle,
        onEvent: (name, data) => {
          lastEvent = Date.now();
          if (name === 'hello' && data && data.api !== shape.PEER_API) { setStatus('needs_update', 'its node speaks another version of the link'); end('its node speaks another version of the link'); return; }
          if ((name === 'list' || name === 'hello') && data && typeof data.rev === 'string' && data.rev !== state.rev) refresh();
        },
      });
    } catch (error) { if (!endedFor) throw error; } finally { clearInterval(watchdog); streamHandle = null; }
    throw new PeerError('stream_ended', endedFor || `the connection to ${spec.label} ended`);
  }

  async function run() {
    while (!stopped) {
      try {
        const socketPath = await ensureTransport();
        const said = await hello(socketPath);
        state.remote = { api: said.api, commit: said.commit || null, started: said.started, caps: said.caps || [] };
        if (said.api !== shape.PEER_API) {
          setStatus('needs_update', 'its node speaks another version of the link', { remote: state.remote });
          await interruptibleSleep(RECHECK_UPDATE_MS);
          continue;
        }
        await follow(socketPath);
      } catch (error) {
        if (stopped) return;
        if (!(error instanceof PeerError && error.code === 'stopped')) setDown(why(error));
        if (error instanceof PeerError && ['wrong_machine', 'tunnel_ended', 'tunnel_timeout', 'ssh_failed'].includes(error.code)) stopTunnel();
        // A tunnel that is up but through which nothing has answered three tries in a row is made again (an ssh that is alive and forwards nowhere looks like a stopped node from here).
        else if (spec.kind === 'ssh' && state.attempts >= 2 && state.attempts % 3 === 2) stopTunnel();
      }
      if (stopped) return;
      await interruptibleSleep(backoff(state.attempts++));
    }
  }
  function interruptibleSleep(ms) { return new Promise((resolve) => { const t = setTimeout(() => { wake = null; resolve(); }, ms); if (t.unref) t.unref(); wake = () => { clearTimeout(t); wake = null; resolve(); }; }); }

  // One request to the far node's lane, for the actions (S3): refused before anything is sent while the machine does not answer (a Send is never queued for a machine that is down), and with
  // the token hello gave. A refusal for a token that is not this start's (the far node restarted) came before anything ran there, so asking hello again and sending once more is safe.
  async function request({ target, method = 'GET', body = null, timeoutMs, maxBytes }) {
    const socketPath = spec.kind === 'socket' ? spec.socket : (tunnelAlive() ? local : null);
    if (state.status !== 'up' || !socketPath) throw new PeerError('down', `${spec.label} is not reachable`, 503, false);
    // A failure of the connection is a PeerError that carries what is known of the outcome (`sent`: the request had reached the far node's socket).
    const wrap = (error) => (error instanceof PeerError ? error
      : new PeerError('link_failed', error && (error.code === 'ENOENT' || error.code === 'ECONNREFUSED') ? `the node on ${spec.label} is not answering` : `the connection to ${spec.label} was cut`, 502, Boolean(error && error.sent)));
    const once = () => socketRequest(socketPath, target, { method, body, headers: authed(), timeoutMs, maxBytes }).catch((error) => { throw wrap(error); });
    let answer = await once();
    if (answer.status === 403) {
      let said = null;
      try { said = JSON.parse(answer.body.toString('utf8')); } catch { said = null; }
      if (said && said.code === 'bad_token') { try { await hello(socketPath); } catch (error) { throw wrap(error); } answer = await once(); }
    }
    return answer;
  }

  // The list now, without waiting for the far node's next event: after an action that changed it.
  async function relist() {
    const socketPath = spec.kind === 'socket' ? spec.socket : (tunnelAlive() ? local : null);
    if (state.status === 'up' && socketPath) await readList(socketPath);
  }

  return {
    id: spec.id, spec, state, request, relist,
    start() { run().catch(() => {}); },
    stop() { stopped = true; if (wake) wake(); if (streamHandle && streamHandle.close) streamHandle.close(); stopTunnel(); },
    socketPath: () => (spec.kind === 'socket' ? spec.socket : (tunnelAlive() ? local : null)),
    snapshot() {
      return {
        id: spec.id, label: spec.label, tier: spec.tier, self: false, status: state.status, as_of: state.as_of || 0, listed_at: state.listAt || 0, since: state.since, reason: state.reason,
        sessions: state.list ? state.list.sessions.length : 0, ...(state.status === 'needs_update' || (state.remote && state.remote.commit) ? { theirs: { api: state.remote ? state.remote.api : null, commit: state.remote ? state.remote.commit : null }, mine: { api: shape.PEER_API, commit } } : {}),
        ...(state.skew !== null ? { skew: state.skew } : {}),
        ...(state.status === 'up' && state.remote ? { caps: state.remote.caps || [] } : {}),
      };
    },
  };
}

// The far node's answer to an action or a reading, as a value of the shape its op has, or a PeerError that says what is known.
function outcome(link, name, answer) {
  let said = null;
  try { said = JSON.parse(answer.body.toString('utf8')); } catch { said = null; }
  if (answer.status === 200 && said && said.status === 'ok' && said.result && typeof said.result === 'object') {
    try { return shape.shapeAnswer(name, said.result).value; } catch (error) {
      // It was done and the answer cannot be read: for an action that is an outcome nobody can state.
      throw new PeerError('bad_answer', `${link.spec.label} sent an answer this machine does not accept`, 502, true);
    }
  }
  if (said && said.status === 'error') {
    const refusal = shape.shapeError(said);
    const error = new PeerError(refusal.code, refusal.message, [400, 401, 403, 404, 405, 409, 413, 415, 429, 500, 502, 503, 504, 507].includes(answer.status) ? answer.status : 502, false);
    error.refused = true;
    throw error;
  }
  throw new PeerError('bad_answer', `${link.spec.label} sent an answer this machine does not accept`, 502, true);
}

// ---------------------------------------------------------------------------------------------------------------------------------- the node's links together

// create({ machine, links, outDir, commit, linkDir, ssh, spawn, now, backoff }) -> the supervisor. `machine` is this node's { id, label, tier }.
function create({ machine, links, outDir, commit = null, linkDir = process.env.CONN_LINK_DIR || path.join(os.homedir(), '.local', 'state', 'conn-links'), ssh = process.env.CONN_LINK_SSH || 'ssh',
  spawn = realSpawn, now = Date.now, backoff = (n) => BACKOFF_MS[Math.min(n, BACKOFF_MS.length - 1)], silenceMs = STREAM_SILENCE_MS, timeouts = {}, cacheBytes = CACHE_PER_MACHINE_BYTES } = {}) {
  const listeners = new Set();
  let changedAt = 0;
  const bump = (id) => {
    changedAt = Math.max(changedAt + 0.001, now() / 1000);
    for (const fn of listeners) { try { fn(id); } catch { /* a listener's failure is its own */ } }
  };
  const peersDir = path.join(outDir, 'peers');
  // Two objects for a conversation: `s`, its turns, and `a`, its answer sheet.
  const objectDirOf = (id, kind = 's') => path.join(peersDir, id, kind);
  const state = new Map();
  const inflight = new Map();
  let started = false;

  // links.js has checked every link; what the far login shell and ssh see is checked here again, so that this module is safe for any list it is given.
  links.forEach((spec, index) => { const checked = linksLib.validateLink(spec, index); if (checked.error) throw new TypeError(checked.error); });
  const built = links.map((spec) => {
    const cacheDir = path.join(peersDir, spec.id);
    privateFolder(cacheDir);
    const link = createLink({ spec, machine, dir: linkDir, cacheDir, commit, spawn, ssh, now, onChange: bump, backoff, silenceMs, timeouts });
    state.set(spec.id, link);
    return link;
  });
  if (built.length) changedAt = now() / 1000;

  // ---- the cache of conversations opened (out/peers/<id>/{s,a}/<session>.<stamp>.v<shape>.json: the shaped bytes the page is given)
  const cacheName = (id, stamp) => `${id}.${stamp}.v${SHAPE_VERSION}.json`;
  function cached(machineId, id, kind) {
    const dir = objectDirOf(machineId, kind);
    let names = [];
    try { names = fs.readdirSync(dir).filter((n) => n.startsWith(id + '.') && n.endsWith('.json')); } catch { return null; }
    let best = null;
    for (const name of names) {
      let stat;
      try { stat = fs.statSync(path.join(dir, name)); } catch { continue; }
      const [stamp, version] = name.slice(id.length + 1, -5).split('.');
      if (!best || stat.mtimeMs > best.mtimeMs) best = { name, mtimeMs: stat.mtimeMs, stamp, current: version === `v${SHAPE_VERSION}` };
    }
    return best && { file: path.join(dir, best.name), stamp: best.stamp, current: best.current, at: best.mtimeMs / 1000 };
  }
  function prune(machineId, id, kind) {
    const dir = objectDirOf(machineId, kind);
    try {
      const mine = fs.readdirSync(dir).filter((n) => n.startsWith(id + '.')).map((n) => ({ n, t: fs.statSync(path.join(dir, n)).mtimeMs })).sort((a, b) => b.t - a.t);
      for (const old of mine.slice(KEEP_STAMPS)) fs.unlinkSync(path.join(dir, old.n));
      // The cap is the machine's: its conversations and its answer sheets together, the newest kept.
      let total = 0;
      const all = Object.keys(KINDS).flatMap((other) => {
        const folder = objectDirOf(machineId, other);
        try { return fs.readdirSync(folder).map((n) => { const file = path.join(folder, n), s = fs.statSync(file); return { file, size: s.size, t: s.mtimeMs }; }); } catch { return []; }
      }).sort((a, b) => b.t - a.t);
      for (const item of all) { total += item.size; if (total > cacheBytes) fs.unlinkSync(item.file); }
    } catch { /* a cache that cannot be pruned now is pruned at the next write */ }
  }

  const timeouts_ = timeouts;
  // What each kind of object is called, where it is asked for and what the page is given of it: the object's own fields less what is not passed on (peershape.js). A conversation's file ids
  // and sheet addresses are this link's (qualify); every questionnaire of a sheet is the conversation asked for, which is where the sheet page sends the answers.
  const KINDS = {
    s: { route: 'turns', what: 'conversation', shaped: (raw, link, id) => qualify(shape.shapeConversation(raw, { id }).value, link.id) },
    a: { route: 'sheet', what: 'answer sheet', shaped: (raw, link, id) => ({ questionnaires: shape.shapeSheet(raw).value.questionnaires.map((q) => ({ ...q, session: id })) }) },
  };
  async function fetchObject(link, id, kind) {
    const socketPath = link.socketPath();
    if (!socketPath) throw new PeerError('down', `${link.spec.label} is not reachable`, 503);
    const { route, what, shaped } = KINDS[kind];
    const answer = await socketGet(socketPath, `/peer/v1/sessions/${id}/${route}`, { headers: { 'x-peer-token': link.state.token || '' }, timeoutMs: timeouts_.object || OBJECT_TIMEOUT_MS, maxBytes: shape.MAX_ANSWER_BYTES });
    if (answer.status === 404) throw new PeerError('gone', `${link.spec.label} no longer has that ${what}`, 404);
    if (answer.status !== 200) throw new PeerError('refused', `${link.spec.label} refused the ${what} (${answer.status})`, 502);
    // As bytes, keyed by the hash of what the far node sent.
    const bytes = Buffer.from(JSON.stringify(shaped(JSON.parse(answer.body.toString('utf8')), link, id)));
    const stamp = String(answer.headers['x-peer-stamp'] || '').match(/^[0-9a-f]{8,64}$/) ? String(answer.headers['x-peer-stamp']) : sha(answer.body);
    try { privateFolder(objectDirOf(link.id, kind)); writePrivate(path.join(objectDirOf(link.id, kind), cacheName(id, stamp)), bytes); prune(link.id, id, kind); } catch { /* served without being kept */ }
    return { bytes, stamp, cached: false, at: now() / 1000 };
  }

  const supervisor = {
    enabled: built.length > 0,
    links: () => built.map((l) => l.spec),
    start() { if (started) return; started = true; for (const link of built) link.start(); },
    stop() { for (const link of built) link.stop(); },
    onChange(fn) { listeners.add(fn); return () => listeners.delete(fn); },
    // The newest moment a link's list or status changed (seconds): folded into the build stamp the page waits on, so a change on another machine reaches an open page like a build.
    stamp: () => changedAt,
    machines() { return built.map((l) => l.snapshot()); },
    // One session of a machine's last list, whether or not the machine is up now.
    // Whether a linked machine's last list holds this session (by its own id or any id of the conversation), whether or not the machine is up now.
    has(machineId, id) { const link = state.get(machineId); return Boolean(link && link.state.list && link.state.list.sessions.some((s) => s.id === id || (Array.isArray(s.ids) && s.ids.includes(id)))); },
    entry(machineId, id) { const link = state.get(machineId); return link && link.state.list ? link.state.list.sessions.find((s) => s.id === id) || null : null; },
    // The session ids merge() lists from each machine: on its last list, and no id of the session is one of `own` (this node's) or of an earlier machine's.
    listedFrom(own) {
      const taken = new Set(own), out = new Map();
      for (const link of built) {
        if (link.state.status === 'needs_update' || !link.state.list) continue;
        const listed = new Set();
        for (const s of link.state.list.sessions) {
          const ids = [s.id, ...(Array.isArray(s.ids) ? s.ids : [])];
          if (ids.some((id) => taken.has(id))) continue;
          for (const id of ids) { taken.add(id); listed.add(id); }
        }
        out.set(link.spec.id, listed);
      }
      return out;
    },
    link: (machineId) => state.get(machineId) || null,
    // This node's own machine ({ id, label, tier }).
    machine,

    // ---- S3: what this node asks another machine to do (the far side is peerlane.js `do/<op>` and `read/<name>`).
    // The refusal before anything is sent when the far node cannot do it (it is older than this one), and the refusal while the machine does not answer.
    ready(machineId, cap) {
      const link = state.get(machineId);
      if (!link) throw new PeerError('unknown_machine', 'No such machine.', 404);
      const { status, remote } = link.state;
      if (status === 'needs_update') throw new PeerError('needs_update', `${link.spec.label} needs an update before this machine can work with it`, 503);
      if (status !== 'up') throw new PeerError('down', `${link.spec.label} is not reachable`, 503);
      if (cap && !(remote && Array.isArray(remote.caps) && remote.caps.includes(cap))) throw new PeerError('old_node', `${link.spec.label}'s copy of the node is older than this one and cannot do that: copy it again (setup/node/deploy.sh)`, 502);
      return link;
    },
    // One action of the far node, answered in the shape peershape.js names for it. Throws PeerError: .refused with the far node's own code and sentence (it did not do it); .sent === false (nothing
    // reached it); .sent === true (it may have done it: the answer did not come whole).
    async act(machineId, op, body, { timeoutMs } = {}) {
      const cap = shape.OP_CAPS[op];
      if (!cap) throw new PeerError('bad_op', 'No such action.', 400);
      const link = this.ready(machineId, cap);
      const answer = await link.request({ target: `/peer/v1/do/${op}`, method: 'POST', body, timeoutMs: timeoutMs || ACT_TIMEOUT_MS[op] || DEFAULT_ACT_TIMEOUT_MS, maxBytes: shape.MAX_ANSWER_BYTES });
      return outcome(link, op, answer);
    },
    async relist(machineId) { const link = state.get(machineId); if (link) await link.relist(); },
    // One reading of the far node (asks, permissions, pins, stars, folder-pins, hidden).
    async read(machineId, name, { timeoutMs } = {}) {
      const cap = shape.READ_CAPS[name];
      if (!cap) throw new PeerError('bad_op', 'No such reading.', 400);
      const link = this.ready(machineId, cap);
      const answer = await link.request({ target: `/peer/v1/read/${name}`, timeoutMs: timeoutMs || DEFAULT_ACT_TIMEOUT_MS, maxBytes: shape.MAX_ANSWER_BYTES });
      return outcome(link, name, answer);
    },
    // The bytes of a file a view of the far node opened (html-open, image-open), as they are on disk there now.
    async view(machineId, key, parts) {
      const link = this.ready(machineId, 'view');
      const target = `/peer/v1/view/${encodeURIComponent(key)}/${parts.map(encodeURIComponent).join('/')}`;
      const answer = await link.request({ target, timeoutMs: DEFAULT_ACT_TIMEOUT_MS, maxBytes: 40 * 1024 * 1024 + 1024 });
      if (answer.status !== 200) throw new PeerError(answer.status === 413 ? 'too_big' : 'not_found', answer.status === 413 ? 'That file is too big to show.' : 'That file is gone.', answer.status === 413 ? 413 : 404);
      return answer.body;
    },
    // Where each linked machine's Herdr is, as its list last said: { machineId: focus }. Only of a machine that answers now: a kept list's focus is history.
    focus() { return Object.fromEntries(built.filter((link) => link.state.status === 'up' && link.state.list && link.state.list.focus).map((link) => [link.spec.id, link.state.list.focus])); },
    // Whether a linked machine has permission asks on (its lane reports a revision for them).
    permissionsOn() { return built.some((link) => link.state.status === 'up' && link.state.kept && link.state.kept.permissions !== null && link.state.kept.permissions !== undefined); },

    // This node's own index with the linked machines' sessions merged in: each tagged with its machine, its object under m/<machine>/s/, the machines block added, and `as_of`
    // the newer of the build and the last change of any link. A machine whose version differs is listed and none of its sessions is merged. A session id that this node
    // already lists (or an earlier machine did) is not listed twice: the ids of the page's conversations stay unique, so no address, star or message can mean two things.
    // `sheets` adds the far conversations' answer sheets, for a client that reads `machine` (the pages): one that does not would send an answer with no machine.
    merge(index, { sheets: withSheets = false } = {}) {
      const own = Array.isArray(index.conversations) ? index.conversations : [];
      const sheets = {};
      const taken = new Set(own.flatMap((c) => [c.id, ...(Array.isArray(c.ids) ? c.ids : [])]));
      const foreign = [];
      const shadowed = new Map();
      for (const link of built) {
        if (link.state.status === 'needs_update' || !link.state.list) continue;
        for (const s of link.state.list.sessions) {
          const ids = Array.isArray(s.ids) && s.ids.length ? s.ids : [s.id];
          if (ids.some((id) => taken.has(id)) || taken.has(s.id)) { shadowed.set(link.id, (shadowed.get(link.id) || 0) + 1); continue; }
          for (const id of ids) taken.add(id);
          taken.add(s.id);
          if (withSheets && s.sheet) sheets[s.id] = { object: `m/${link.id}/a/${s.id}.json`, stamp: s.sheet.stamp, list: s.sheet.list };
          foreign.push({
            home: s.home || link.id, id: s.id, ids, file: s.file || '', where: s.where || '', last: s.last ?? 0, order: s.order ?? s.last ?? 0, turns: s.turns || 0, needs: s.needs || 0,
            pane: s.pane || null, reopened: Boolean(s.reopened), object: `m/${link.id}/s/${s.id}.json`, stamp: s.stamp, machine: link.id, ...(s.runs_on ? { runs_on: s.runs_on } : {}),
          });
        }
      }
      // The closed panes of a machine that can open one now, after this node's own: newest first, never one this list already names.
      const ownClosed = Array.isArray(index.closed) ? index.closed : [];
      for (const c of ownClosed) taken.add(c.id);
      const farClosed = [];
      for (const link of built) {
        if (link.state.status !== 'up' || !link.state.list || !(link.state.remote && (link.state.remote.caps || []).includes('closed'))) continue;
        for (const c of link.state.list.closed || []) {
          if (taken.has(c.id)) continue;
          taken.add(c.id);
          farClosed.push({ id: c.id, label: c.label || c.id.slice(0, 8), title: c.title || '', at: c.at || 0, machine: link.id });
        }
      }
      const closed = ownClosed.concat(farClosed).sort((a, b) => (b.at || 0) - (a.at || 0));
      const conversations = own.concat(foreign).map((c, i) => [c, i]).sort(([a, i], [b, j]) => ((b.order || 0) - (a.order || 0)) || (i - j)).map(([c]) => c);
      const self = { id: machine.id || 'local', label: machine.label || machine.id || 'this machine', tier: machine.tier, self: true, status: 'up' };
      const machines = [self, ...built.map((l) => ({ ...l.snapshot(), ...(shadowed.get(l.id) ? { shadowed: shadowed.get(l.id) } : {}) }))];
      // A conversation this node already lists is not merged, so no far sheet can take the place of one of its own.
      return { ...index, as_of: Math.max(Number(index.as_of) || 0, changedAt), conversations, machines, closed, ...(Object.keys(sheets).length ? { sheets: { ...sheets, ...index.sheets } } : {}) };
    },

    // One conversation of another machine (`kind` 's'), or its answer sheet ('a'), as the page is given it: the cache when it holds the version the list names, else the far node (once at a
    // time), else what the cache holds of an older one while the machine is not reachable ({ cached: true, at }). Throws PeerError (down: 503, gone: 404, bad answer: 502).
    async object(machineId, id, kind = 's') {
      const link = state.get(machineId);
      if (!link) throw new PeerError('unknown_machine', 'No such machine.', 404);
      if (!shape.SESSION_ID_RE.test(id)) throw new PeerError('bad_id', 'Not a session id.', 404);
      const { status, list } = link.state;
      if (status === 'needs_update') throw new PeerError('needs_update', `${link.spec.label} needs an update before it can be read here`, 503);
      const listed = list ? list.sessions.find((s) => s.id === id) : null;
      const entry = kind === 'a' ? (listed && listed.sheet) : listed;
      if (status === 'up' && entry) {
        const have = cached(machineId, id, kind);
        if (have && have.current && have.stamp === entry.stamp) return { bytes: fs.readFileSync(have.file), stamp: have.stamp, cached: false, at: have.at };
        const key = `${machineId}/${kind}/${id}/${entry.stamp}`;
        if (!inflight.has(key)) inflight.set(key, fetchObject(link, id, kind).finally(() => inflight.delete(key)));
        try { return await inflight.get(key); } catch (error) {
          if (error instanceof shape.ShapeError) throw new PeerError('bad_answer', `${link.spec.label} sent a ${KINDS[kind].what} this machine does not accept`, 502);
          if (error instanceof PeerError && ['gone', 'refused', 'too_big'].includes(error.code)) throw error;
          // any other failure is the link failing: what the cache holds of it is the answer below
        }
      }
      const old = cached(machineId, id, kind);
      if (old) return { bytes: fs.readFileSync(old.file), stamp: old.stamp, cached: true, at: old.at };
      if (status === 'up' && !entry) throw new PeerError('gone', `${link.spec.label} no longer lists that ${KINDS[kind].what}`, 404);
      throw new PeerError('down', `This conversation lives on ${link.spec.label}, which is not reachable.`, 503);
    },
  };
  return supervisor;
}

module.exports = { create, createLink, PeerError, socketGet, socketRequest, socketStream, tunnelArgs, pathsArgs, sshBase, qualify, withoutFiles };
