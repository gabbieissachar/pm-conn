'use strict';

// The other machines this organizer can reach, and the one client that reaches them (S4 of the multi-machine plan; setup/node/README.md, "The organizer across
// machines"). The organizer page talks only to its own server. For an action that names another machine, this server asks that machine's own organizer through
// the owner's SSH forward (setup/node/forward.sh), checks the answer at the boundary (boundary.js), and hands the page the same shape it gets for its own machine.
//
//   ~/.config/fleet/links.json  (CONN_LINKS_FILE names another):
//     { "links": [ { "id": "sigma", "label": "sigma-1", "tier": "shared", "ssh": "sigma", "organizer_port": 18767 } ] }
//
//   id              the machine's short fixed name, as in its own machine file (setup/node/machine.js); the answer to `hello` must carry the same one
//   tier            "private" or "shared", as that machine's own file says; the stricter of the two is shown
//   ssh             the ssh alias the owner's terminal uses for it: only the copy-only commands the page builds use it ("runs on sigma")
//   organizer_port  the local port of the owner's forward to that machine's organizer (the node's port, 18767): this server dials 127.0.0.1:<port>
//                   with the Host the node's guard expects, and opens nothing else. It never starts the forward and never dials a machine itself.
//                   An entry without it is not for this organizer (the one list is shared with the reader, setup/node/links.js, and with Conn's own machine list) and is skipped with no error.
//
// A shared machine holds no links at all: it never dials another machine (spec 2.1, the tier rule), so on one this file is ignored and the reason is shown.
// A machine that does not answer is "down" (since when, and why); one whose organizer speaks another API version is "needs_update" and nothing is forwarded to
// it. Nothing is queued for a machine that is down: an action is refused with the reason, and a write whose answer was lost is reported as unconfirmed.

const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { readMachine } = require('../node/machine');
const { TOKEN_HEADER } = require('./guard');
const boundary = require('./boundary');

const API_VERSION = 1;
const PREFIX = '/api/herdr-organizer/';
const ID_RE = /^[a-z][a-z0-9-]{0,15}$/;
const SSH_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$/;
const TOKEN_RE = /^[A-Za-z0-9_-]{16,200}$/;
const MAX_LINKS = 8;
const CONNECT_MS = 3000;
const PROBE_MS = 5000;
const REUSE_MS = 30000;
const FAIL_MS = 3000;
const FRESH_MS = 5000;
const SNAPSHOT_MAX = 5 * 1024 * 1024;

// A failure to reach, or to hear from, another machine. kind: 'down' (nothing was sent), 'unconfirmed' (the request went out and no complete answer
// came back), 'invalid' (an answer came back that the page may not draw), 'needs_update', 'refused' (the machine answered and said no).
class PeerError extends Error {
  constructor(kind, message, extra = {}) {
    super(message);
    this.name = 'PeerError';
    this.kind = kind;
    Object.assign(this, extra);
  }
}

const defaultLinksFile = (env, home) => env.CONN_LINKS_FILE || path.join(home, '.config', 'fleet', 'links.json');

// { links, problems, file }. A file that is missing is no links and no problem; an unreadable or invalid one is no links and a problem; an invalid entry is
// skipped with its own problem and the rest are kept. An entry that is not for this organizer (no "organizer_port", or one for Conn's own machine list: a "herdr"
// object and no "ssh") is skipped with no problem and does not count against the limit, as every reader of the shared file ignores what it cannot use.
function readLinks({ env = process.env, home = os.homedir(), file = defaultLinksFile(env, home), selfId = null } = {}) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (error) {
    if (error.code === 'ENOENT') return { links: [], problems: [], file };
    return { links: [], problems: [`${file} cannot be read (${error.code})`], file };
  }
  let value;
  try { value = JSON.parse(text); } catch { return { links: [], problems: [`${file} is not valid JSON`], file }; }
  if (!value || typeof value !== 'object' || !Array.isArray(value.links)) return { links: [], problems: [`${file} has no "links" list`], file };
  const links = [];
  const problems = [];
  const seen = new Set();
  const isObject = (entry) => Boolean(entry) && typeof entry === 'object' && !Array.isArray(entry);
  const notForThisOrganizer = (entry) => isObject(entry) && (entry.organizer_port === undefined || (isObject(entry.herdr) && entry.ssh === undefined));
  const asked = [];
  value.links.forEach((entry, index) => { if (!notForThisOrganizer(entry)) asked.push({ entry, index }); });
  asked.slice(0, MAX_LINKS + 1).forEach(({ entry, index }, position) => {
    const name = `link ${index + 1}`;
    if (position >= MAX_LINKS) { problems.push(`${file} has more than ${MAX_LINKS} links; the rest are ignored`); return; }
    if (!isObject(entry)) { problems.push(`${name} is not an object`); return; }
    if (typeof entry.id !== 'string' || !ID_RE.test(entry.id) || entry.id === 'local') { problems.push(`${name} has no valid "id" (a short lower-case name)`); return; }
    if (entry.id === selfId) { problems.push(`${name} (${entry.id}) names this machine itself and is ignored`); return; }
    if (seen.has(entry.id)) { problems.push(`${name} repeats the id "${entry.id}"`); return; }
    if (entry.tier !== 'private' && entry.tier !== 'shared') { problems.push(`${name} (${entry.id}) has no valid "tier" (private or shared)`); return; }
    if (entry.label !== undefined && (typeof entry.label !== 'string' || !entry.label || entry.label.length > 40 || /[\u0000-\u001f\u007f]/.test(entry.label))) { problems.push(`${name} (${entry.id}) has a "label" that is not a short text`); return; }
    const ssh = entry.ssh === undefined ? entry.id : entry.ssh;
    if (typeof ssh !== 'string' || !SSH_RE.test(ssh)) { problems.push(`${name} (${entry.id}) has an "ssh" that is not a plain alias`); return; }
    const port = entry.organizer_port;
    if (!Number.isInteger(port) || port < 1024 || port > 65535) { problems.push(`${name} (${entry.id}) has an "organizer_port" that is not a port`); return; }
    seen.add(entry.id);
    links.push({ id: entry.id, label: entry.label || entry.id, tier: entry.tier, ssh, organizer_port: port });
  });
  return { links, problems, file };
}

// The commit of the code this server runs: a node's stamp, or the checkout's HEAD. Null when neither can be read.
function localCommit(root) {
  try {
    const stamp = JSON.parse(fs.readFileSync(path.join(root, 'setup', '.conn-node-stamp.json'), 'utf8'));
    if (stamp && typeof stamp.commit === 'string' && /^[0-9a-f]{40}$/.test(stamp.commit)) return stamp.commit;
  } catch { /* no stamp: a checkout */ }
  try {
    const out = execFileSync('git', ['-C', root, 'rev-parse', 'HEAD'], { encoding: 'utf8', timeout: 2000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    if (/^[0-9a-f]{40}$/.test(out)) return out;
  } catch { /* not a checkout */ }
  return null;
}

// What an HTTP request to the forward ended in. Resolves { status, raw } for any complete answer; rejects with a PeerError otherwise.
function dial({ link, method, target, headers, payload, timeoutMs, label }) {
  return new Promise((resolve, reject) => {
    let sent = false;
    let finished = false;
    let connectTimer;
    let totalTimer;
    let req;
    const done = (settle, value) => {
      if (finished) return;
      finished = true;
      clearTimeout(connectTimer);
      clearTimeout(totalTimer);
      settle(value);
    };
    const fail = (error) => {
      const code = error && error.code;
      let message;
      if (code === 'ECONNREFUSED') message = `Nothing answers on port ${link.organizer_port}: the SSH forward to ${label} is not open (bash setup/node/forward.sh open --host ${link.ssh}).`;
      else if (code === 'ETIMEDOUT' || (error && error.timeout)) message = `${label} did not answer in time.`;
      else message = `The forward answers, but the organizer on ${label} does not (is the node running there? bash setup/node/node.sh start).`;
      done(reject, new PeerError(sent && !(error && error.timeout === 'connect') && code !== 'ECONNREFUSED' ? 'unconfirmed' : 'down', message, { code }));
    };
    req = http.request({ host: '127.0.0.1', port: link.organizer_port, method, path: target, headers, agent: false }, (res) => {
      const chunks = [];
      let size = 0;
      res.on('data', (chunk) => {
        size += chunk.length;
        if (size > boundary.MAX_BYTES) { req.destroy(); done(reject, new PeerError('invalid', `The answer from ${label} is larger than the page accepts.`)); return; }
        chunks.push(chunk);
      });
      res.on('end', () => done(resolve, { status: res.statusCode, raw: Buffer.concat(chunks).toString('utf8') }));
      res.on('error', fail);
      res.on('close', () => { if (!res.complete) fail({ code: 'ECONNRESET' }); });
    });
    connectTimer = setTimeout(() => { req.destroy(); fail({ timeout: 'connect' }); }, CONNECT_MS);
    totalTimer = setTimeout(() => { req.destroy(); fail({ timeout: 'total' }); }, timeoutMs);
    req.on('socket', (socket) => { if (socket.connecting) socket.once('connect', () => clearTimeout(connectTimer)); else clearTimeout(connectTimer); });
    req.on('finish', () => { sent = true; });
    req.on('error', fail);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
}

// The last snapshot of each machine, kept on disk (owner-only) so a down machine still shows what it last showed, also after this server restarts.
function createSnapshotCache({ dir } = {}) {
  const memory = new Map();
  const file = (id) => path.join(dir, id, 'snapshot.json');
  return {
    read(id) {
      if (memory.has(id)) return memory.get(id);
      if (!dir) return null;
      try {
        const target = file(id);
        const info = fs.lstatSync(target);
        if (!info.isFile() || info.size > SNAPSHOT_MAX) return null;
        const value = JSON.parse(fs.readFileSync(target, 'utf8'));
        if (!value || typeof value.as_of !== 'string' || !value.data || typeof value.data !== 'object') return null;
        // Read again through the boundary: a file in this folder is only ever as trustworthy as the machine that sent it.
        const shaped = boundary.shapeData('snapshot-data', value.data).data;
        const record = { as_of: value.as_of.slice(0, 40), data: shaped };
        memory.set(id, record);
        return record;
      } catch { return null; }
    },
    write(id, record) {
      memory.set(id, record);
      if (!dir) return;
      try {
        const folder = path.join(dir, id);
        fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
        const temp = path.join(folder, `.snapshot-${process.pid}.tmp`);
        const fd = fs.openSync(temp, fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_TRUNC | (fs.constants.O_NOFOLLOW || 0), 0o600);
        try { fs.writeSync(fd, JSON.stringify(record)); } finally { fs.closeSync(fd); }
        fs.renameSync(temp, file(id));
      } catch { /* a snapshot that cannot be kept is only not shown after a restart */ }
    },
  };
}

function createPeer(link, { self, commit, now, cache, apiVersion }) {
  const label = link.label;
  const hostHeader = `localhost:${link.organizer_port}`;
  const originHeader = `http://localhost:${link.organizer_port}`;
  const state = { status: 'unknown', since: null, last_ok: null, reason: '', commit: null, tier: link.tier, api_version: null, probed_at: 0, failed_at: 0 };
  let tokenValue = null;
  let tokenAt = 0;
  let flight = null;
  const stamp = () => now().toISOString();

  function mark(status, reason = '') {
    if (state.status !== status) state.since = stamp();
    state.status = status;
    state.reason = reason;
    if (status === 'up') state.last_ok = stamp();
    state.failed_at = status === 'up' ? 0 : Date.now();
  }

  function view() {
    return {
      id: link.id, label, tier: state.tier, ssh: link.ssh, self: false,
      status: state.status === 'unknown' ? 'down' : state.status,
      since: state.status === 'up' ? null : state.since, last_ok: state.last_ok, reason: state.reason,
      commit: state.commit, local_commit: commit(), api_version: state.api_version,
    };
  }

  async function fetchToken() {
    let r;
    // Whatever goes wrong here, nothing of the caller's request has been sent yet: it is "down", never "unconfirmed".
    try { r = await dial({ link, method: 'GET', target: PREFIX + 'token', headers: { host: hostHeader }, timeoutMs: 5000, label }); } catch (error) {
      throw error instanceof PeerError && error.kind !== 'invalid' ? new PeerError('down', error.message, { code: error.code }) : error;
    }
    let body = null;
    try { body = boundary.parseAnswer(r.raw); } catch { /* handled below */ }
    if (r.status !== 200 || !body || body.status !== 'ok' || typeof body.token !== 'string' || !TOKEN_RE.test(body.token)) {
      throw new PeerError('down', `${label}'s organizer did not hand out a session (HTTP ${r.status}). Its forward may point at another port.`);
    }
    tokenValue = body.token;
    tokenAt = Date.now();
  }

  // One POST of an action to the machine's organizer; resolves { http, body } for any complete answer, body being the parsed JSON (or null).
  async function post(action, params, timeoutMs, phone) {
    const payload = JSON.stringify(params === undefined ? { action } : { action, params });
    const attempt = async () => {
      // A token fetched a moment ago also proves the node is alive, so a write that then fails is truly unconfirmed (it was alive when it was sent).
      if (!tokenValue || Date.now() - tokenAt > FRESH_MS) await fetchToken();
      return dial({
        link, method: 'POST', target: PREFIX + 'run', timeoutMs, label, payload,
        headers: { host: hostHeader, origin: originHeader, 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload), [TOKEN_HEADER]: tokenValue, 'x-conn-forwarded-from': self.id, ...(phone ? { 'x-conn-forwarded-lane': 'phone' } : {}) },
      });
    };
    let r = await attempt();
    // A restarted organizer has a new token; the guard refused this request before it ran anything, so asking again is safe.
    if (r.status === 403) { tokenValue = null; r = await attempt(); }
    tokenAt = Date.now();
    let body = null;
    try { body = boundary.parseAnswer(r.raw); } catch { /* a non-JSON answer is refused by the caller */ }
    return { http: r.status, body };
  }

  async function probeNow() {
    state.probed_at = Date.now();
    let answer;
    try { answer = await post('hello', undefined, 5000); } catch (error) {
      tokenValue = null;
      mark('down', error.message);
      return view();
    }
    if (answer.http === 400 && answer.body && answer.body.code === 'unknown_action') {
      mark('needs_update', `${label} runs an organizer that does not know about machines yet. Copy the current code there (bash setup/node/deploy.sh apply --host ${link.ssh}).`);
      return view();
    }
    if (answer.http !== 200 || !answer.body || answer.body.status !== 'ok') {
      const why = answer.body && typeof answer.body.message === 'string' ? ': ' + boundary.shapeError(answer.http, answer.body).message : '';
      mark('down', `${label}'s organizer refused the hello (HTTP ${answer.http})${why}.`);
      return view();
    }
    let hello;
    try { hello = boundary.shapeData('hello', answer.body.data).data; } catch (error) {
      mark('down', `${label} answered the hello with something unusable: ${error.message}`);
      return view();
    }
    const theirs = hello.machine && typeof hello.machine === 'object' ? hello.machine : {};
    state.commit = typeof hello.commit === 'string' && /^[0-9a-f]{40}$/.test(hello.commit) ? hello.commit : null;
    state.api_version = Number.isInteger(hello.api_version) ? hello.api_version : null;
    if (theirs.id !== link.id) {
      mark('down', `The organizer on port ${link.organizer_port} says it is ${typeof theirs.id === 'string' ? JSON.stringify(theirs.id.slice(0, 20)) : 'nobody'}, not "${link.id}". Nothing from it is shown.`);
      return view();
    }
    if (theirs.tier === 'shared') state.tier = 'shared';
    if (state.api_version !== apiVersion) {
      const mine = commit();
      mark('needs_update', `${label} runs organizer API ${state.api_version === null ? 'unknown' : state.api_version} (commit ${state.commit ? state.commit.slice(0, 12) : 'unknown'}); this machine runs API ${apiVersion} (commit ${mine ? mine.slice(0, 12) : 'unknown'}). Nothing is merged until both run the same API (bash setup/node/deploy.sh apply --host ${link.ssh}).`);
      return view();
    }
    mark('up');
    return view();
  }

  // Probes the machine (at most one probe at a time, and not again within the window unless forced).
  function probe({ force = false } = {}) {
    if (flight) return flight;
    if (!force && state.status !== 'unknown' && Date.now() - state.probed_at < PROBE_MS) return Promise.resolve(view());
    flight = probeNow().finally(() => { flight = null; });
    return flight;
  }

  // Throws a PeerError unless the machine may be sent something now: it answered a hello recently, with the same API.
  async function ensureUsable() {
    if (state.status === 'down' && Date.now() - state.failed_at < FAIL_MS) throw new PeerError('down', state.reason);
    if (state.status !== 'up' || Date.now() - state.probed_at > REUSE_MS) await probe({ force: true });
    if (state.status === 'needs_update') throw new PeerError('needs_update', state.reason);
    if (state.status !== 'up') throw new PeerError('down', state.reason);
  }

  // Forwards one action. Resolves { http, body } for any complete answer from an organizer that passed the hello. Rejects with a PeerError.
  async function run(action, params, { timeoutMs = 120000, phone = false } = {}) {
    await ensureUsable();
    try {
      const answer = await post(action, params, timeoutMs, phone);
      if (!answer.body) throw new PeerError('invalid', `${label} answered something that is not JSON.`);
      state.last_ok = stamp();
      return answer;
    } catch (error) {
      if (error instanceof PeerError && (error.kind === 'down' || error.kind === 'unconfirmed')) { tokenValue = null; mark('down', error.message); }
      throw error;
    }
  }

  return {
    id: link.id, label, ssh: link.ssh, tier: () => state.tier, view, probe, run,
    snapshot: () => cache.read(link.id),
    keepSnapshot: (data) => cache.write(link.id, { as_of: stamp(), data }),
  };
}

// What this server needs to know about the machines around it. `links` are validated entries (readLinks); tests pass their own.
function createPeers({ self, links = [], problems = [], root = null, toolRoot = null, now = () => new Date(), commit = null } = {}) {
  let known;
  const commitOf = () => { if (known === undefined) known = commit !== null ? commit : (root ? localCommit(root) : null); return known; };
  const cache = createSnapshotCache({ dir: toolRoot ? path.join(toolRoot, 'state', 'workspace-organizer', 'peers') : null });
  const byId = new Map();
  for (const link of links) {
    if (!ID_RE.test(link.id) || link.id === self.id) continue;
    byId.set(link.id, createPeer(link, { self, commit: commitOf, now, cache, apiVersion: API_VERSION }));
  }
  const selfView = { id: self.id, label: self.label, tier: self.tier, ssh: null, self: true, status: 'up', since: null, last_ok: null, reason: '', commit: null, local_commit: null, api_version: API_VERSION };
  return {
    self, apiVersion: API_VERSION, problems,
    ids: () => [...byId.keys()],
    get: (id) => byId.get(id) || null,
    commit: commitOf,
    // The answer to `hello`: who this machine is, and what it speaks.
    hello: () => ({ machine: { id: self.id, label: self.label, tier: self.tier }, api_version: API_VERSION, commit: commitOf(), tool: 'herdr-organizer' }),
    // Every machine this page may name, this one first, each probed (not again within a few seconds unless `fresh`).
    async view({ fresh = false } = {}) {
      const views = await Promise.all([...byId.values()].map((peer) => peer.probe({ force: fresh })));
      return { self: { id: self.id, label: self.label, tier: self.tier }, machines: [{ ...selfView, commit: commitOf(), local_commit: commitOf() }, ...views], problems };
    },
  };
}

// The machine this server runs on, and its links, from the files: what organizer-serve.sh passes to the API. A shared machine reaches no other machine.
function fromEnvironment({ root, toolRoot, env = process.env, home = os.homedir(), platform = process.platform } = {}) {
  const machine = readMachine({ env, platform, home });
  const self = { id: machine.id || 'local', label: machine.label || machine.id || 'This machine', tier: machine.tier };
  const problems = machine.error ? [machine.error] : [];
  const found = readLinks({ env, home, selfId: machine.id });
  if (machine.tier === 'shared') {
    const ignored = found.links.length ? [`This machine is shared, so it reaches no other machine: its ${found.links.length} link(s) are ignored.`] : [];
    return createPeers({ self, links: [], problems: [...problems, ...ignored], root, toolRoot });
  }
  return createPeers({ self, links: found.links, problems: [...problems, ...found.problems], root, toolRoot });
}

module.exports = { createPeers, createPeer, createSnapshotCache, fromEnvironment, readLinks, localCommit, PeerError, API_VERSION, ID_RE, SSH_RE };
