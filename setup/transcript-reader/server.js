#!/usr/bin/env node
'use strict';

// The transcript reader's own server: its built pages and /api/transcript-reader/*, on
// its own port and in its own process, started and stopped by serve.sh in this folder.
// Nothing else is served, so no other app shares the pages' origin (the pages embed
// private transcripts). Every request goes to api.js, which holds the guard; a path it
// does not claim is a 404.
//
//   node setup/transcript-reader/server.js [--port 8768] [--root <repo root>]
//        [--tailnet-ip <Tailscale IPv4> --passcode-file <file>]
//        [--https-host <machine>.<tailnet>.ts.net --https-port <port> --cert-file <crt> --key-file <key>]
//        [--socket <path>] [--peer-socket <path>]
//
// With --socket the server listens on that unix socket and nowhere else: no loopback TCP, and no tailnet (the options above are refused) unless this is a
// shared machine whose owner switched the phone on (setup/node/phoneswitch.js): then the phone's HTTPS listener (never a plain one) stands beside the socket, behind the gate that
// lets in the owner's Tailscale login alone (phonewire.js) and then the passcode. The socket is
// owner-only (0600 in a 0700 folder, setup/node/unix-listen.js), which is how a machine that other accounts log in to keeps its reader private.
// --port then names no port to bind: it is the port the browser's address carries (an SSH forward on the owner's machine), which the Host and
// Origin checks expect. A machine whose tier is shared (setup/node/machine.js) refuses to start without --socket. setup/node/README.md has the whole picture.
//
// With --peer-socket <path> the node also answers other machines' nodes on a second owner-only unix socket (the peer lane, peerlane.js: its own routes under /peer/v1/, none of the
// page's), whatever the tier; it needs the machine file's id (node.sh init). A machine whose machine file says private and whose links file (setup/node/links.js) lists other machines
// runs the link supervisor (peers.js): it keeps one connection to each, and the lite page then lists their sessions beside its own (README "One list"). A shared machine opens no link.
//
// With --tailnet-ip it also listens on that one address, on the same port, for the owner's
// phone (tailnet.js: a passcode first). Without it, or without a passcode file, loopback only.
// With the --https-* options too it adds a TLS listener on that address under the machine's Tailscale name
// (serve.sh --tailnet-https fetches the certificate with tailscale cert), with the same passcode gate: the phone
// needs a secure address for an offline copy. The plain listener keeps serving beside it.
//
// Text and JSON answers are compressed (compress.js) when the browser accepts br or gzip, on every listener.
//
// Every answer, 404s included, carries the copy header api.js puts on the pages, plus
// x-transcript-reader-server, so serve.sh and reader.py can tell which copy of the repo
// answers on a port (and that it is a reader server at all).

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { create, COPY_HEADER, copyId } = require('./api');
const { compression } = require('./compress');
const { isTailnetAddress } = require('./tailnet');
const { listenUnix, SocketError } = require('../node/unix-listen');
const { readMachine } = require('../node/machine');
const { readLinks } = require('../node/links');
const { readSwitch, phonePaths, nodeDir } = require('../node/phoneswitch');
const asksSwitch = require('../node/asksswitch');
const { phoneGate } = require('./phonewire');
const { readCertificate, listenTls } = require('./tlslisten');
const peersLib = require('./peers');

const DEFAULT_PORT = 8768;
const SERVER_HEADER = 'x-transcript-reader-server';

// Listens on loopback only, IPv4 and IPv6 (a bare listen would expose the reader to the network),
// plus, when tailnet is { ip, passcodeFile[, port, https, gate, words] } and the passcode file holds a hash, that one
// address (never 0.0.0.0 or another interface). https is { host, port, certFile, keyFile }: a TLS listener
// on that same address under the machine's Tailscale name, which the Tailscale certificate (tailscale cert)
// is for. It never replaces the plain listener, and a certificate that is missing, unreadable or for another
// name leaves the plain one serving and says why in `httpsError`. A tailnet listener that cannot bind leaves
// loopback serving and says why in `tailnetError`. Beside a socket (a node) there is the TLS listener alone:
// no certificate, no phone address. Resolves to { port, tailnet, tailnetError, httpsError, close }, tailnet
// being { ip[, port][, https] } (port: the plain listener; https { host, port, expires }, only when served) or null.
// Whether a server leaves something behind that a stop must clean up: its socket file, its peer lane's socket file, or the ssh connections of a link. A TCP server with none of them needs no cleanup.
const leavesFiles = (server, peers) => Boolean(server.socket || server.peerSocket || peers);

function start({ root, port = DEFAULT_PORT, tailnet = null, socket = null, peerSocket = null, ...options }) {
  // A node's socket is the owner's alone; a phone address beside it is open to the tailnet, so it is served only behind the gate (gate.protect, phonegate.js).
  if (socket && tailnet && !(tailnet.gate && typeof tailnet.gate.protect === 'function')) throw new Error('A server on a socket serves no tailnet address without the phone gate');
  if (peerSocket && !(options.peerLane && options.peerLane.machine && options.peerLane.machine.id)) throw new Error('The peer lane needs this machine\'s id (a machine file with an id: node.sh init --id <id>)');
  if (tailnet && (!tailnet.ip || ['0.0.0.0', '::', '::0'].includes(tailnet.ip) || net.isIP(tailnet.ip) !== 4)) throw new Error('The tailnet listener needs one IPv4 address');
  let tls = null;
  let httpsError = null;
  if (tailnet && tailnet.https) {
    tls = readCertificate(tailnet.https);
    if (tls.error) { httpsError = tls.error; tls = null; }
  }
  // The worker and the watch are what make a new reply show quickly (see api.js); a test of a plain server turns them off.
  // A server on a socket is a node's: it holds no key file for Conn and serves no route for it, whoever calls start() and whatever they ask (main() says the same for the command line).
  if (socket) options = { ...options, connRoute: false };
  const api = create({ root, port, worker: true, watch: true, ...(tailnet ? { tailnet: { ...tailnet, https: tls ? { host: tailnet.https.host.toLowerCase(), port: tailnet.https.port } : undefined } } : {}), ...options });
  const copy = copyId(root);
  const onRequest = (listener) => (req, res) => {
    res.setHeader(COPY_HEADER, copy);
    res.setHeader(SERVER_HEADER, '1');
    compression(req, res);
    if (api.handle(req, res, listener)) return;
    res.writeHead(404, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' });
    res.end('Not found');
  };
  // On a socket the one listener is the owner-only socket: the requests are the owner's own, as loopback's are on the owner's machine. Claude's permission
  // hook finds this server by the file publishHook writes, which names the socket (nothing is written while asks are off).
  // The peer lane: a second unix socket for other machines' nodes, served by the same process under routes of its own (api.js handle, listener 'peer').
  const withPeers = async (serve) => {
    const peer = peerSocket ? await listenUnix(http.createServer(onRequest('peer')), peerSocket) : null;
    let main;
    try { main = await serve(); } catch (error) { if (peer) await peer.close().catch(() => {}); throw error; }
    if (options.peers) options.peers.start();
    return {
      ...main, peerSocket: peer ? peer.path : null,
      close: () => { if (options.peers) options.peers.stop(); return Promise.all([Promise.resolve(main.close()), peer ? peer.close() : null]); },
    };
  };
  // The phone's listeners, plain and TLS, on the one Tailscale address, beside whatever `closeBase` closes. With a gate, every request meets it first, the sign-in page included.
  const onPhone = (listener) => (tailnet.gate ? tailnet.gate.protect(onRequest(listener)) : onRequest(listener));
  const listenPhone = (bound, closeBase) => new Promise((resolve) => {
    const done = (extra) => resolve({ port: bound, tailnet: null, tailnetError: null, httpsError, ...extra, close: () => { api.close(); return extra.close(); } });
    if (!tailnet) { done({ close: closeBase }); return; }
    if (!api.tailnet.hasPasscode()) { done({ tailnetError: 'no passcode is set', httpsError: tailnet.https ? 'no passcode is set' : null, close: closeBase }); return; }
    const listenSecure = async () => {
      if (!tls) return null;
      const secure = await listenTls({ ip: tailnet.ip, files: tailnet.https, first: tls, handler: onPhone('tailnet-https') });
      if (secure.error) { httpsError = secure.error; return null; }
      return secure;
    };
    const served = (plain, secure) => {
      const stops = [closeBase, ...(plain ? [plain.close] : []), ...(secure ? [secure.close] : [])];
      done({ tailnet: { ip: tailnet.ip, ...(plain ? { port: plain.port } : {}), ...(secure ? { https: secure.info } : {}) }, httpsError, close: () => Promise.all(stops.map((stop) => stop())) });
    };
    // A node's phone has HTTPS alone: while its servers are down, another account of that machine can listen on the same address and pose as a plain http page,
    // but it holds no certificate for the machine's name.
    if (socket) {
      listenSecure().then((secure) => {
        if (secure) served(null, secure);
        else done({ tailnetError: httpsError || 'a node serves its phone over HTTPS only, and it was given no certificate', close: closeBase });
      });
      return;
    }
    const tn = http.createServer(onPhone('tailnet'));
    tn.on('error', (error) => {
      if (tn.listening) { process.stderr.write(`Tailnet listener error: ${error.code || error.message}\n`); return; }
      done({ tailnetError: `${tailnet.ip}:${tailnet.port || bound} could not be bound (${error.code || error.message})`, httpsError: tailnet.https ? 'the plain tailnet listener could not be bound' : null, close: closeBase });
    });
    tn.listen(tailnet.port || bound, tailnet.ip, () => {
      const plain = { port: tn.address().port, close: () => { tn.close(); } };
      listenSecure().then((secure) => served(plain, secure));
    });
  });
  if (socket) {
    return withPeers(() => listenUnix(http.createServer(onRequest('loopback')), socket)
      .then((listener) => { api.publishHook(port, { socket: listener.path }); return listenPhone(port, () => listener.close()).then((served) => ({ ...served, socket: listener.path })); }));
  }
  const v4 = http.createServer(onRequest('loopback'));
  const v6 = http.createServer(onRequest('loopback'));
  return withPeers(() => new Promise((resolve, reject) => {
    v4.once('error', reject);
    v4.listen(port, '127.0.0.1', () => {
      const bound = v4.address().port;
      // Claude's permission hook finds this server by the file this writes (permissions.js); only a server that is really listening writes it.
      api.publishHook(bound);
      // The route for Conn's key (connroute.js): the same rule, and it is blanked again at close.
      api.publishConn();
      const ready = (closeLoopback) => listenPhone(bound, closeLoopback).then(resolve);
      v6.once('error', (error) => {
        // No IPv6 loopback on this machine: IPv4 alone serves. Anything else, a port another
        // process holds on ::1 above all, would leave "localhost" reaching that process
        // (browsers try ::1 first), so the start fails.
        if (['EADDRNOTAVAIL', 'EAFNOSUPPORT'].includes(error.code)) ready(() => v4.close());
        else v4.close(() => reject(error));
      });
      v6.listen(bound, '::1', () => ready(() => { v4.close(); v6.close(); }));
    });
  }));
}

// The commit this copy of the code is at: a node's stamp names it (setup/node/stamp.js), a checkout answers git. null when neither does (it is only for the version check's wording).
function commitOf(root) {
  try {
    const stamp = JSON.parse(fs.readFileSync(path.join(root, 'setup', '.conn-node-stamp.json'), 'utf8'));
    if (/^[0-9a-f]{40}$/.test(stamp.commit || '')) return stamp.commit;
  } catch { /* no stamp: a checkout */ }
  try {
    const found = require('child_process').spawnSync('git', ['-C', root, 'rev-parse', 'HEAD'], { encoding: 'utf8', timeout: 3000, stdio: ['ignore', 'pipe', 'ignore'] });
    if (found.status === 0 && /^[0-9a-f]{40}$/.test(found.stdout.trim())) return found.stdout.trim();
  } catch { /* no git */ }
  return null;
}

function main(argv) {
  const option = (name, fallback) => { const i = argv.indexOf(name); return i >= 0 && argv[i + 1] ? argv[i + 1] : fallback; };
  const port = Number(option('--port', process.env.CONN_READER_PORT || DEFAULT_PORT));
  const root = path.resolve(option('--root', path.join(__dirname, '..', '..')));
  if (!Number.isInteger(port) || port < 1 || port > 65535) { process.stderr.write('Invalid port\n'); process.exit(2); }
  const socket = option('--socket', '');
  const peerSocket = option('--peer-socket', process.env.CONN_READER_PEER_SOCKET || '');
  const tailnetIp = option('--tailnet-ip', '');
  const passcodeGiven = option('--passcode-file', '');
  if (tailnetIp && !isTailnetAddress(tailnetIp)) { process.stderr.write(`Not a Tailscale address: ${tailnetIp}\n`); process.exit(2); }
  const httpsHost = option('--https-host', '');
  const https_ = httpsHost ? { host: httpsHost, port: Number(option('--https-port', '8443')), certFile: option('--cert-file', ''), keyFile: option('--key-file', '') } : null;
  if (https_ && (!tailnetIp || !Number.isInteger(https_.port) || https_.port < 1 || https_.port > 65535)) { process.stderr.write('--https-host needs --tailnet-ip and a valid --https-port\n'); process.exit(2); }
  // What this machine is (setup/node/machine.js): a shared one serves on a socket only, whoever started the server and however. serve.sh checks the same
  // first and says so in its own words; this is for `node server.js` typed by hand. Its home spellings (a node's /Users/<name> link) go to the file routes.
  const machine = readMachine();
  if (machine.tier === 'shared' && !socket) { process.stderr.write(`This machine is shared (other accounts can reach loopback), so the reader serves on a socket only: pass --socket <path>. ${machine.error || ''}\n`); process.exit(2); }
  // The one exception: a shared machine whose owner switched the phone on serves it beside the socket, behind the gate, with the node's own passcode.
  const nodePhone = Boolean(socket) && machine.tier === 'shared' && readSwitch().on;
  if (socket && (tailnetIp || https_) && !nodePhone) { process.stderr.write('A server on a socket serves no tailnet address.\n'); process.exit(2); }
  const passcodeFile = passcodeGiven || (nodePhone ? phonePaths(nodeDir()).passcode : path.join(__dirname, 'out', 'passcode.json'));
  // The store-backed API (storeapi/, S2): off unless CONN_READER_STORE_API=1. CONN_READER_STORE_DIR names the store's folder (the owner's default
  // otherwise); CONN_READER_STORE_API_COMPAT=1 also keeps out/pane-labels.json and glance.json current from it (the compatibility writers).
  if (socket && process.env.CONN_READER_STORE_API === '1') { process.stderr.write('The store API is not served on a socket node: no reader store runs there.\n'); process.exit(2); }
  // The peer lane and the links (README "One list"). The lane answers other machines on a second socket and needs the machine file's id; the links make this node's page list the
  // linked machines' sessions too. A shared machine opens no link (links.js says so), and neither a link nor a lane changes anything for a machine whose links file is absent.
  if (peerSocket && !machine.id) { process.stderr.write('The peer lane needs this machine\'s id: write the machine file with an id (bash setup/node/node.sh init --id <id> --label <name>).\n'); process.exit(2); }
  const linked = readLinks({ machine });
  for (const problem of linked.errors) process.stderr.write(`Links: ${problem}\n`);
  const commit = commitOf(root);
  const self = machine.id ? { id: machine.id, label: machine.label || machine.id, tier: machine.tier } : null;
  const peers = linked.links.length && self ? peersLib.create({ machine: self, links: linked.links, outDir: path.join(root, 'setup', 'transcript-reader', 'out'), commit }) : null;
  if (linked.links.length && !self) process.stderr.write('Links: this machine has no id in its machine file, so it opens no links (bash setup/node/node.sh init --id <id> --label <name>).\n');
  const storeApi = process.env.CONN_READER_STORE_API === '1' ? { compat: process.env.CONN_READER_STORE_API_COMPAT === '1' ? { writeGlance: true } : false } : null;
  // A node has no reader store, so what depends on it stays off on a socket whatever the environment says: the Tasks board and the Send recorder. Claude's asks are the
  // node's own switch alone (setup/node/asksswitch.js, below), not the environment's. serve.sh drops the same variables before it starts the server; this is for
  // `node server.js --socket` typed by hand. The server is given an environment without them.
  const nodeEnv = () => Object.fromEntries(Object.entries(process.env).filter(([name]) => !/^CONN_READER_(BOARD|PERMISSIONS)/.test(name) && name !== 'CONN_READER_STORE_RECORDER'));
  // The route for Conn writes a key into an owner-only file in the owner's config folder and answers on the loopback listener only. A node of a shared
  // machine has no loopback listener and no Conn, and must hold no such key file, so a socket server leaves the route off whatever CONN_READER_CONN_ROUTE says.
  // A node's asks are answered from its own page, its phone or a linked machine, so they are held for someone who is away; `node.sh asks off` takes hold at once.
  const nodeAsks = Boolean(socket) && asksSwitch.asksOn({ machine });
  start({
    ...(nodeAsks ? { permissions: { holdAway: () => true, stillOn: () => asksSwitch.readSwitch().on } } : {}),
    root, port, ...(socket ? { socket, offlineCopies: false, env: nodeEnv() } : {}), homeAliases: machine.home_aliases, sharedNode: machine.tier === 'shared', connRoute: !socket && process.env.CONN_READER_CONN_ROUTE !== '0',
    ...(peerSocket ? { peerSocket, peerLane: { machine: self, commit } } : {}), ...(peers ? { peers } : {}),
    tailnet: tailnetIp ? { ip: tailnetIp, passcodeFile, ...(https_ ? { https: https_ } : {}), ...(nodePhone ? { gate: phoneGate(), words: { where: 'server', passcodeCommand: 'node.sh phone passcode' } } : {}) } : null, ...(storeApi ? { storeApi } : {}),
  }).then((server) => {
    // A socket server leaves nothing behind when it is stopped (serve.sh stop sends TERM): the socket file goes with it, and so do a link's ssh connections. A TCP server with no links needs no such cleanup, so it stays as it was.
    if (leavesFiles(server, peers)) {
      const leave = () => { setTimeout(() => process.exit(0), 3000).unref(); Promise.resolve(server.close()).catch(() => {}).finally(() => process.exit(0)); };
      process.once('SIGTERM', leave);
      process.once('SIGINT', leave);
    }
    if (server.socket) process.stdout.write(`Transcript reader serving ${root} on socket ${server.socket} (the address a browser uses: http://localhost:${port})\n`);
    else process.stdout.write(`Transcript reader serving ${root} on http://localhost:${port}\n`);
    if (server.peerSocket) process.stdout.write(`Peer lane: ${server.peerSocket} (other machines' nodes only; none of the page's routes)\n`);
    if (peers) process.stdout.write(`Links: ${linked.links.map((l) => `${l.id} (${l.kind === 'ssh' ? 'ssh ' + l.ssh : 'socket'})`).join(', ')}; this page lists their sessions\n`);
    if (storeApi) process.stdout.write(`Store API: on (windowed page at /setup/transcript-reader/windowed/index.html)\n`);
    if (server.tailnet && server.tailnet.port) process.stdout.write(`Tailnet: also serving http://${server.tailnet.ip}:${server.tailnet.port}, passcode required\n`);
    else if (!server.tailnet && tailnetIp) process.stdout.write(`Tailnet: not served, ${server.tailnetError}\n`);
    if (server.tailnet && server.tailnet.https) process.stdout.write(`Tailnet HTTPS: https://${server.tailnet.https.host}:${server.tailnet.https.port}, passcode required, certificate valid until ${new Date(server.tailnet.https.expires * 1000).toISOString().slice(0, 10)}\n`);
    else if (https_) process.stdout.write(`Tailnet HTTPS: not served, ${server.httpsError}\n`);
  }, (error) => {
    process.stderr.write(error instanceof SocketError ? `${error.message}\n` : `Could not listen on port ${port}: ${error.message}\n`);
    process.exit(1);
  });
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { start, leavesFiles, isTailnetAddress, commitOf, DEFAULT_PORT, SERVER_HEADER };
