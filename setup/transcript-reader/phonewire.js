'use strict';

// The wiring of the phone gate on a shared machine's node: what phonegate.js asks for, taken from the real machine. The reader (server.js) and the organizer
// (organizer-serve.sh) put the gate it answers in front of each phone listener.
//   whois  `tailscale whois --json <address>`, the same tailscale that setup/tailnet-lib.sh finds (on PATH, else inside the Mac app). No tailscale is a refusal.
//   own    this machine's own addresses, from its network interfaces at every call.
//   owner  the phone switch (setup/node/phoneswitch.js), read at every call: `node.sh phone off` shuts a running listener at once.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFile } = require('child_process');
const { createGate } = require('./phonegate');
const { readSwitch } = require('../node/phoneswitch');

const MAC_APP = '/Applications/Tailscale.app/Contents/MacOS/Tailscale';
const WHOIS_MS = 2500;  // the child is ended after this; the gate has given up by then (2 s)
const LOG_PER_MINUTE = 30;

const runnable = (file) => { try { fs.accessSync(file, fs.constants.X_OK); return fs.statSync(file).isFile(); } catch { return false; } };

function tailscaleBin(env = process.env, macApp = MAC_APP) {
  const found = String(env.PATH || '').split(path.delimiter).filter((dir) => path.isAbsolute(dir)).map((dir) => path.join(dir, 'tailscale')).find(runnable);
  return found || (runnable(macApp) ? macApp : null);
}

// Answers whois(address) with the text `tailscale whois --json` printed, or rejects.
function whoisWith({ env = process.env, exec = execFile, bin = () => tailscaleBin(env) } = {}) {
  return (address) => new Promise((resolve, reject) => {
    const command = bin();
    if (!command) { reject(new Error('tailscale was not found')); return; }
    exec(command, ['whois', '--json', address], { env, encoding: 'utf8', timeout: WHOIS_MS, killSignal: 'SIGKILL', maxBuffer: 64 * 1024 }, (error, stdout) => (error ? reject(error) : resolve(stdout)));
  });
}

const ownAddresses = (interfaces = os.networkInterfaces) => Object.values(interfaces()).flatMap((list) => (list || []).map((item) => item.address));

// One log line for a refusal, at most 30 a minute, so a caller that keeps knocking cannot fill the log.
function limited(log, now = Date.now) {
  let since = -Infinity;
  let count = 0;
  return (line) => {
    const time = now();
    if (time - since >= 60000) { since = time; count = 0; }
    count += 1;
    if (count <= LOG_PER_MINUTE) log(`${new Date(time).toISOString()} ${line}`);
  };
}

// The gate a phone listener of a node stands behind. Every part is passed in by a test.
function phoneGate({ env = process.env, log = (line) => process.stderr.write(line + '\n'), whois = whoisWith({ env }), own = () => ownAddresses(), read = () => readSwitch() } = {}) {
  return createGate({ whois, own, owner: () => { const state = read(); return state.on ? state.owner : null; }, log: limited(log) });
}

module.exports = { phoneGate, whoisWith, tailscaleBin, ownAddresses, limited };
