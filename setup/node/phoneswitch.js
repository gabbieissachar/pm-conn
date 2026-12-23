#!/usr/bin/env node
'use strict';

// The phone switch of a shared machine's node (setup/node/README.md, "The phone"). Off unless the owner turns it on:
//
//   ~/.config/fleet/phone.json:  { "on": true, "owner": "<the owner's Tailscale login>" }
//
// It is kept, so the servers come back with the phone after a restart or a new copy of the code, until `off` removes it. A file that is missing, cannot be read, is not this
// account's own plain file, can be written by someone else, or does not say both `on: true` and a plain login is off. Only a shared machine has this switch: a private
// machine keeps its own phone path (serve.sh --tailnet) and nothing here changes it.
//
// The phone's passcode and certificate are the node's own, in <node folder>/phone/ (owner only), wherever an environment variable points the Mac's.
//
// Shell use (node.sh phone):  node setup/node/phoneswitch.js on --owner <login> | off | status | is-on
//   is-on  exit 0 when the phone is switched on for this machine, 1 when not. Prints nothing.
// Nothing here prints the owner's login.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { readMachine } = require('./machine');
const { normalizeLogin } = require('../transcript-reader/phonegate');

const MAX_BYTES = 4096;

const defaultFile = (home = os.homedir()) => path.join(home, '.config', 'fleet', 'phone.json');
const nodeDir = (env = process.env, home = os.homedir()) => env.CONN_NODE_DIR || path.join(home, '.local', 'state', 'conn-node');

// Where the node keeps the phone's own passcode and certificate.
function phonePaths(dir) {
  const folder = path.join(dir, 'phone');
  return { folder, passcode: path.join(folder, 'passcode.json'), certDir: path.join(folder, 'cert') };
}

// A login that can own the phone: plain, and not the name Tailscale gives a tagged device.
const ownerLogin = (value) => { const login = normalizeLogin(value); return login === 'tagged-devices' ? null : login; };

// What a switch file of this account's says (this one, and asksswitch.js's): { value, error }. A missing file is no value (undefined) and no error; anything
// that is not this account's own plain file of JSON that no one else can write is no value, and `error` says why in one sentence. Never the file's content.
function readOwnerFile(file, uid = process.getuid ? process.getuid() : null) {
  const bad = (error) => ({ value: undefined, error });
  let stat;
  try { stat = fs.lstatSync(file); } catch (error) { return bad(error.code === 'ENOENT' ? null : `${file} cannot be read (${error.code})`); }
  if (!stat.isFile()) return bad(`${file} is not a plain file`);
  if (uid !== null && stat.uid !== uid) return bad(`${file} belongs to another account`);
  if (stat.mode & 0o022) return bad(`${file} can be written by others`);
  if (stat.size > MAX_BYTES) return bad(`${file} is too large`);
  try { return { value: JSON.parse(fs.readFileSync(file, 'utf8')), error: null }; } catch { return bad(`${file} is not readable JSON`); }
}

// { on, owner, error }: what the switch file says. `error` says in one sentence why a file that exists counts as off. Never the file's content.
function readSwitch({ home = os.homedir(), uid = process.getuid ? process.getuid() : null } = {}) {
  const file = defaultFile(home);
  const off = (error = null) => ({ on: false, owner: null, error });
  const { value, error } = readOwnerFile(file, uid);
  if (error || value === undefined) return off(error);
  if (!value || typeof value !== 'object' || value.on !== true) return off(`${file} does not say "on": true`);
  const owner = ownerLogin(value.owner);
  return owner ? { on: true, owner, error: null } : off(`${file} names no usable owner login`);
}

// A switch file written whole, owner-only.
function writeOwnerFile(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const temporary = `${file}.tmp.${process.pid}`;
  fs.writeFileSync(temporary, JSON.stringify(value, null, 2) + '\n', { mode: 0o600, flag: 'wx' });
  fs.chmodSync(temporary, 0o600);
  fs.renameSync(temporary, file);
}

// Is the phone switched on for this machine: the switch, on a shared machine.
function phoneOn({ env = process.env, home = os.homedir(), machine = readMachine({ env, home }) } = {}) {
  return machine.tier === 'shared' && readSwitch({ home }).on;
}

function turnOn(owner, { env = process.env, home = os.homedir(), machine = readMachine({ env, home }) } = {}) {
  if (machine.tier !== 'shared') throw new Error('The phone switch is for a shared machine. This one is private: its reader has its own phone address (setup/transcript-reader/README.md, "Open it from the phone").');
  const login = ownerLogin(owner);
  if (!login) throw new Error('on needs --owner <your Tailscale login>, as `tailscale whois` shows it for your phone.');
  const file = defaultFile(home);
  writeOwnerFile(file, { on: true, owner: login });
  return file;
}

function turnOff({ home = os.homedir() } = {}) {
  const file = defaultFile(home);
  try { fs.unlinkSync(file); return true; } catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}

function main(argv) {
  const command = argv[0];
  try {
    if (command === 'is-on') { process.exitCode = phoneOn() ? 0 : 1; return; }
    if (command === 'on') {
      const i = argv.indexOf('--owner');
      turnOn(i >= 0 ? argv[i + 1] : undefined);
      process.stdout.write('The phone switch is on. Next: set a passcode (bash setup/node/node.sh phone passcode), then restart (bash setup/node/node.sh restart).\n');
      return;
    }
    if (command === 'off') {
      const was = turnOff();
      process.stdout.write(was
        ? 'The phone switch is off. A running server refuses every phone from now; close its ports with: bash setup/node/node.sh restart\n'
        : 'The phone switch was already off.\n');
      return;
    }
    if (command === 'status') {
      const state = readSwitch();
      const shared = readMachine().tier === 'shared';
      const paths = phonePaths(nodeDir());
      process.stdout.write(`Phone switch: ${state.on && shared ? 'on' : 'off'}${state.error ? ' (' + state.error + ')' : ''}${state.on && !shared ? ' (this machine is private, so the switch does nothing)' : ''}.\n`);
      process.stdout.write(`Passcode: ${fs.existsSync(paths.passcode) ? 'set' : 'not set'}. Certificate folder: ${fs.existsSync(paths.certDir) ? 'there' : 'not there'}.\n`);
      return;
    }
    process.stderr.write('usage: phoneswitch.js on --owner <login> | off | status | is-on\n');
    process.exitCode = 2;
  } catch (error) { process.stderr.write(error.message + '\n'); process.exitCode = 2; }
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { readSwitch, phoneOn, turnOn, turnOff, phonePaths, nodeDir, defaultFile, readOwnerFile, writeOwnerFile };
