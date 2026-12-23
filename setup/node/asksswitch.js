#!/usr/bin/env node
'use strict';

// Whether a shared machine's node takes Claude's permission asks, question dialogs and plan approvals (setup/node/README.md, "Claude's asks"). Off unless
// the owner turns it on:
//
//   ~/.config/fleet/asks.json:  { "on": true }
//
// Kept until `off` removes it, like the phone switch, and read by the same rules (phoneswitch.js): a file that is missing, is not this account's own plain
// file, can be written by someone else or does not say `on: true` is off. Only a shared machine has this switch: a private machine turns asks on with its
// reader's own setting (CONN_READER_PERMISSIONS=1). `off` takes hold at once on a running node: every held ask is let go and no answer is taken.
//
// Shell use (node.sh asks):  node setup/node/asksswitch.js on | off | status | is-on
//   is-on  exit 0 when the switch is on for this machine, 1 when not. Prints nothing.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { readMachine } = require('./machine');
const { readOwnerFile, writeOwnerFile } = require('./phoneswitch');

const defaultFile = (home = os.homedir()) => path.join(home, '.config', 'fleet', 'asks.json');

// { on, error }: what the switch file says. `error` says in one sentence why a file that exists counts as off.
function readSwitch({ home = os.homedir(), uid = process.getuid ? process.getuid() : null } = {}) {
  const file = defaultFile(home);
  const { value, error } = readOwnerFile(file, uid);
  if (error || value === undefined) return { on: false, error };
  return value && value.on === true ? { on: true, error: null } : { on: false, error: `${file} does not say "on": true` };
}

// Does this machine's node take asks: the switch, on a shared machine.
function asksOn({ env = process.env, home = os.homedir(), machine = readMachine({ env, home }) } = {}) {
  return machine.tier === 'shared' && readSwitch({ home }).on;
}

function turnOn({ env = process.env, home = os.homedir(), machine = readMachine({ env, home }) } = {}) {
  if (machine.tier !== 'shared') throw new Error('This switch is for a shared machine. This one is private: its reader takes asks with CONN_READER_PERMISSIONS=1 (setup/transcript-reader/README.md, "Permission asks from Claude").');
  const file = defaultFile(home);
  writeOwnerFile(file, { on: true });
  return file;
}

function turnOff({ home = os.homedir() } = {}) {
  try { fs.unlinkSync(defaultFile(home)); return true; } catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}

function main(argv) {
  const command = argv[0];
  try {
    if (command === 'is-on') { process.exitCode = asksOn() ? 0 : 1; return; }
    if (command === 'on') {
      turnOn();
      process.stdout.write('Claude\'s asks are on for this node. Next: add the hook to each Claude config folder used here (python3 setup/transcript-reader/hooks/permission-hook.py install --config-dir <folder> --apply), then restart (bash setup/node/node.sh restart).\n');
      return;
    }
    if (command === 'off') {
      process.stdout.write(turnOff()
        ? 'Claude\'s asks are off. A running node lets go of every held ask and takes no answer from now; a restart removes the route: bash setup/node/node.sh restart\n'
        : 'Claude\'s asks were already off.\n');
      return;
    }
    if (command === 'status') {
      const state = readSwitch();
      const shared = readMachine().tier === 'shared';
      process.stdout.write(`Claude's asks: ${state.on && shared ? 'on' : 'off'}${state.error ? ' (' + state.error + ')' : ''}${state.on && !shared ? ' (this machine is private, so the switch does nothing)' : ''}.\n`);
      return;
    }
    process.stderr.write('usage: asksswitch.js on | off | status | is-on\n');
    process.exitCode = 2;
  } catch (error) { process.stderr.write(error.message + '\n'); process.exitCode = 2; }
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { readSwitch, asksOn, turnOn, turnOff, defaultFile };
