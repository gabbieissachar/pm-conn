#!/usr/bin/env node
'use strict';

// What `node.sh doctor` checks on the node's own machine (README "The doctor"). Read only: it changes nothing and prints no file content, only names, modes and yes or no.
//
//   node setup/node/doctor.js [--root <repo root>] [--node-dir <dir>] [--reader-port 18768] [--organizer-port 18767] [--expect <commit>] [--json]
//
// Each line is  ok  |  warn  |  FAIL  and one sentence. The exit status is 1 when any line is FAIL (warnings do not fail it), 0 otherwise, and 2 when an option has no value or a port is not 1 to 65535 (nothing is checked then).

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const stamp = require('./stamp');
const { readMachine } = require('./machine');
const { readSwitch, phonePaths } = require('./phoneswitch');
const asksSwitch = require('./asksswitch');
const { tailscaleBin } = require('../transcript-reader/phonewire');

// An address on the tailnet (100.64.0.0/10) with one of the given ports, as lsof writes it.
const tailnetListener = (name, ports) => { const found = /^100\.(\d{1,3})\.\d{1,3}\.\d{1,3}:(\d+)$/.exec(name); return Boolean(found) && Number(found[1]) >= 64 && Number(found[1]) <= 127 && ports.includes(Number(found[2])); };
const statOf = (file) => { try { const stat = fs.lstatSync(file); return { mode: stat.mode & 0o777, uid: stat.uid, size: stat.size }; } catch { return null; } };

const STORE_TELEMETRY_ENDPOINT = /127\.0\.0\.1:14318/;
const STORE_HOOK = /capture_hook\.py/;
// The permission hook's entry as `permission-hook.py install` writes it: the copy of the script it runs, how long it waits, and Claude Code's limit on it.
const ASK_HOOK = /^python3 -I (.*permission-hook\.py) hook(?: --wait (\d+))?$/;
// What a parsed settings.json says about the permission hook: one line of the report. It takes an object, as storeSettings does, so that no settings file
// with a hook in it has to be written to prove it. `script` is this copy's hook and `hold` the longest the reader holds an ask.
function askHookLine(settings, { file, folder, script, hold }) {
  const groups = settings && settings.hooks && Array.isArray(settings.hooks.PermissionRequest) ? settings.hooks.PermissionRequest : [];
  const entries = groups.flatMap((group) => (group && Array.isArray(group.hooks) ? group.hooks : [])).filter((hook) => hook && ASK_HOOK.test(String(hook.command || '')));
  const install = `permission-hook.py install --config-dir ${folder} --apply`;
  if (!entries.length) return { level: 'warn', text: `${file} has no permission hook, so sessions of that folder ask nothing here (${install}).` };
  if (entries.some((hook) => ASK_HOOK.exec(hook.command)[1] !== script)) return { level: 'warn', text: `${file} runs the permission hook of another copy of the code (run ${install}).` };
  if (entries.some((hook) => Number(ASK_HOOK.exec(hook.command)[2]) !== hold + 60 || hook.timeout !== hold + 90)) {
    return { level: 'warn', text: `${file} has an older entry of the permission hook, so its asks are held for less long (run ${install}).` };
  }
  return { level: 'ok', text: `${file} has the permission hook.` };
}

const run = (command, args) => { try { return { ok: true, out: execFileSync(command, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }) }; } catch (error) { return { ok: false, out: String((error && error.stdout) || '') }; } };
const mode = (file) => { try { return fs.lstatSync(file).mode & 0o777; } catch { return null; } };
const octal = (value) => (value === null ? 'missing' : value.toString(8).padStart(3, '0'));

// What a parsed Claude settings.json holds of the reader store's capture: its telemetry block and its hook. Only yes or no comes out, never a value, and a test can
// hand it an object, so no settings file with a hook in it has to be written to prove it.
function storeSettings(settings) {
  return {
    telemetry: STORE_TELEMETRY_ENDPOINT.test(String(((settings || {}).env || {}).OTEL_EXPORTER_OTLP_ENDPOINT || '')),
    hooks: STORE_HOOK.test(JSON.stringify((settings || {}).hooks || {})),
  };
}

// The Claude config folders whose settings.json the reader store's capture could have written into: ~/.claude*, CLAUDE_CONFIG_DIR.
function claudeFolders(home, env) {
  let names = [];
  try { names = fs.readdirSync(home).filter((name) => name === '.claude' || name.startsWith('.claude-')); } catch { /* no home to read */ }
  return [...new Set([...names.map((name) => path.join(home, name)), ...(env.CLAUDE_CONFIG_DIR ? [env.CLAUDE_CONFIG_DIR] : [])])];
}

// The HTTPS port the reader keeps for its next start, else 8443.
function keptHttpsPort(root, readerPort) {
  try {
    const found = /^CONN_READER_HTTPS_PORT=(\d{2,5})$/m.exec(fs.readFileSync(path.join(root, 'setup', 'transcript-reader', 'out', `serve-settings-${readerPort}.conf`), 'utf8'));
    return found ? Number(found[1]) : 8443;
  } catch { return 8443; }
}

function check({
  root, nodeDir, readerPort = 18768, organizerPort = 18767, expect, env = process.env, home = os.homedir(), probe = run, uid = process.getuid ? process.getuid() : null,
  stat = statOf, findTailscale = () => tailscaleBin(env),
} = {}) {
  const lines = [];
  const add = (level, text) => lines.push({ level, text });
  const machine = readMachine({ env, home });
  const sockets = { reader: path.join(nodeDir, 'reader.sock'), organizer: path.join(nodeDir, 'organizer.sock'), ...(machine.id && machine.tier === 'shared' ? { 'peer lane': path.join(nodeDir, 'peer.sock') } : {}) };

  // 1. what this machine is
  if (machine.error) add('FAIL', `The machine file is not usable (${machine.error}); the machine is treated as shared.`);
  else if (machine.source === 'default') add('warn', `No machine file: this machine counts as ${machine.tier}. Write one with node.sh init so its id and home spellings are recorded (a Mac that should keep its own ports passes --tier private).`);
  else add(machine.tier === 'shared' ? 'ok' : 'warn', `Machine ${machine.id || '(no id)'}${machine.label ? ' "' + machine.label + '"' : ''} is ${machine.tier}${machine.tier === 'shared' ? '' : ': a node here would not need a socket, but one still serves on it'}.`);
  for (const alias of machine.home_aliases) add(fs.existsSync(alias) ? 'ok' : 'warn', `Home spelling ${alias} ${fs.existsSync(alias) ? 'exists on this machine' : 'is not there (the reader still reads it as the home folder)'}.`);

  // 2. the copy of the code
  const verdict = stamp.verify({ root, expect });
  add(verdict.code === 0 ? 'ok' : (verdict.code === 3 ? 'warn' : 'FAIL'), verdict.message);
  if (verdict.store_files) add('warn', `The reader store's code is in this copy (${verdict.store_files} files under setup/transcript-reader/store/). Nothing starts it; remove the folder by hand.`);
  else if (fs.existsSync(path.join(root, 'setup', 'transcript-reader', 'store'))) add('warn', 'The folder setup/transcript-reader/store/ exists. A node does not hold the reader store.');

  // 3. the sockets: owner-only, in an owner-only folder, and nothing else listening, but for the phone's addresses when the owner switched the phone on
  const phoneSwitch = readSwitch({ home, uid });
  const phone = machine.tier === 'shared' && phoneSwitch.on;
  const httpsPort = keptHttpsPort(root, readerPort);
  const phonePorts = { reader: [httpsPort], organizer: [organizerPort] };
  const judged = new Map();  // pid to the name its listeners were judged under: the reader holds the peer lane's socket too, and its listeners are judged once
  const dirMode = mode(nodeDir);
  add(dirMode !== null && (dirMode & 0o077) === 0 ? 'ok' : 'FAIL', `The node folder ${nodeDir} is mode ${octal(dirMode)} (owner only is 700).`);
  for (const [name, file] of Object.entries(sockets)) {
    let stat = null;
    try { stat = fs.lstatSync(file); } catch { /* not there */ }
    if (!stat) { add('warn', `The ${name} has no socket at ${file}: it is not running.`); continue; }
    const fine = stat.isSocket() && (stat.mode & 0o777) === 0o600 && (uid === null || stat.uid === uid);
    add(fine ? 'ok' : 'FAIL', `The ${name} socket ${file} is ${stat.isSocket() ? 'a socket' : 'not a socket'}, mode ${octal(stat.mode & 0o777)}, ${uid === null || stat.uid === uid ? 'owned by this account' : 'owned by another account'}.`);
    const pids = probe('lsof', ['-t', '--', file]).out.split('\n').filter(Boolean);
    if (!pids.length) { add('FAIL', `Nothing holds the ${name} socket: it is a leftover.`); continue; }
    if (judged.has(pids[0])) { add('ok', `The ${name} (pid ${pids[0]}) is the ${judged.get(pids[0])}'s process, judged above.`); continue; }
    judged.set(pids[0], name);
    const tcp = probe('lsof', ['-nP', '-a', '-p', pids[0], '-iTCP', '-sTCP:LISTEN', '-Fn']).out.split('\n').filter((line) => line.startsWith('n')).map((line) => line.slice(1));
    const allowed = phone && phonePorts[name] ? phonePorts[name] : [];
    const stray = tcp.filter((address) => !tailnetListener(address, allowed));
    if (stray.length) add('FAIL', `The ${name} (pid ${pids[0]}) also listens on TCP ${stray[0]}.`);
    else if (tcp.length) add('ok', `The ${name} (pid ${pids[0]}) listens on the phone's address ${tcp.join(' and ')} and on no other TCP address.`);
    else if (allowed.length) add('warn', `The phone is switched on, but the ${name} (pid ${pids[0]}) serves no phone address: restart, and read its log.`);
    else add('ok', `The ${name} (pid ${pids[0]}) holds no TCP listener.`);
  }
  const ports = [readerPort, organizerPort];
  const open = probe('lsof', ['-nP', '-iTCP:' + ports.join(','), '-sTCP:LISTEN', '-Fn']).out.split('\n').filter((line) => line.startsWith('n')).map((line) => line.slice(1))
    .filter((address) => !(phone && tailnetListener(address, [organizerPort])));  // the reader's phone address is HTTPS, on a port of its own
  add(open.length ? 'FAIL' : 'ok', open.length ? `Something listens on TCP ${open[0]}, a port this node answers on through the owner's forward${phone ? ' or its Tailscale address' : ''} only.`
    : phone ? `Nothing listens on TCP ${ports.join(' or ')} but the organizer's phone address.` : `Nothing listens on TCP ${ports.join(' or ')} (those are the owner's forward's ports, not this machine's).`);

  // The phone: the switch, and what it needs. Never the owner's login, and nothing of the passcode but whether its file is there and who may read it.
  if (phoneSwitch.error) add('FAIL', `The phone switch file is not usable (${phoneSwitch.error}), so the phone is off.`);
  if (!phone) add('ok', `The phone is switched off${phoneSwitch.on ? ' for this machine (it is private, so the switch does nothing)' : ''}: the node answers on its sockets only.`);
  else {
    add('ok', 'The phone is switched on, for one Tailscale login.');
    const paths = phonePaths(nodeDir);
    const folder = stat(paths.folder);
    const passcode = stat(paths.passcode);
    if (!passcode || !passcode.size) add('warn', 'No passcode is set for the phone, so no phone address is served (node.sh phone passcode).');
    else {
      const owned = uid === null || (passcode.uid === uid && folder && folder.uid === uid);
      const closed = !(passcode.mode & 0o077) && folder && !(folder.mode & 0o077);
      add(owned && closed ? 'ok' : 'FAIL', `The phone's passcode file is mode ${octal(passcode.mode)} in a folder of mode ${octal(folder ? folder.mode : null)}${owned ? '' : ', and belongs to another account'} (owner only is 600 in 700).`);
    }
    const tailscale = findTailscale();
    add(tailscale ? 'ok' : 'FAIL', tailscale ? 'tailscale is there, to ask who is calling.' : 'tailscale was not found: every phone is refused.');
  }

  // 4. no reader store, and none of its hooks or telemetry in Claude's settings
  const storeRunning = probe('pgrep', ['-f', 'reader_store.py']).out.split('\n').filter(Boolean);
  add(storeRunning.length ? 'FAIL' : 'ok', storeRunning.length ? `A reader store process runs (pid ${storeRunning[0]}); none belongs on a node.` : 'No reader store process runs.');
  for (const folder of claudeFolders(home, env)) {
    const file = path.join(folder, 'settings.json');
    let text;
    try { text = fs.readFileSync(file, 'utf8'); } catch { continue; }
    let settings;
    try { settings = JSON.parse(text); } catch { add('warn', `${file} is not valid JSON, so it could not be checked for the store's hooks.`); continue; }
    const { telemetry, hooks } = storeSettings(settings);
    add(telemetry || hooks ? 'FAIL' : 'ok', telemetry || hooks ? `${file} holds the reader store's ${[telemetry && 'telemetry block', hooks && 'capture hooks'].filter(Boolean).join(' and ')}. Remove them.` : `${file} holds none of the reader store's telemetry or hooks.`);
  }

  // Claude's permission asks, question dialogs and plan approvals: the switch (asksswitch.js), and when it is on, the hook in each Claude config folder.
  const asks = asksSwitch.readSwitch({ home, uid });
  const asksOn = machine.tier === 'shared' && asks.on;
  if (asks.error) add('FAIL', `The asks switch file is not usable (${asks.error}), so Claude's asks are off.`);
  else if (!asksOn) add('ok', 'Claude\'s asks are off: this node takes no permission ask, question or plan.');
  else {
    add('ok', 'Claude\'s asks are on: this node holds a permission ask, question or plan for an answer from its page, its phone or a linked machine.');
    const script = path.join(root, 'setup', 'transcript-reader', 'hooks', 'permission-hook.py');
    const hold = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'transcript-reader', 'hooks', 'ask-hold.json'), 'utf8')).away_hold_seconds;
    for (const folder of claudeFolders(home, env)) {
      const file = path.join(folder, 'settings.json');
      let settings;
      try { settings = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { continue; }
      const line = askHookLine(settings, { file, folder, script, hold });
      add(line.level, line.text);
    }
  }

  // 5. the switches the reader keeps: the store-dependent ones are off
  const kept = path.join(root, 'setup', 'transcript-reader', 'out', `serve-settings-${readerPort}.conf`);
  try {
    const lines2 = fs.readFileSync(kept, 'utf8').split('\n');
    const on = lines2.filter((line) => /^CONN_READER_(BOARD[A-Z_]*|PERMISSIONS[A-Z_]*|TAILNET[A-Z_]*)=1$/.test(line)).map((line) => line.split('=')[0].replace('CONN_READER_', ''));
    const recorder = lines2.some((line) => /^CONN_READER_STORE_RECORDER=.+/.test(line));
    add(on.length || recorder ? 'FAIL' : 'ok', on.length || recorder ? `The reader keeps switches on that a node leaves off: ${[...on, ...(recorder ? ['STORE_RECORDER'] : [])].join(', ')}.` : 'The reader keeps no store-dependent switch on (the Tasks board, the Send recorder, permission asks) and no tailnet address.');
  } catch { /* nothing kept yet */ }

  // 6. what the node needs on this machine
  for (const [tool, args] of [['node', ['--version']], ['python3', ['--version']], ['lsof', ['-v']], ['curl', ['--version']], ['herdr', ['--version']]]) {
    const found = probe(tool, args);
    add(found.ok || found.out ? 'ok' : (tool === 'herdr' ? 'warn' : 'FAIL'), found.ok || found.out ? `${tool} is there.` : `${tool} was not found${tool === 'herdr' ? ': the reader and the organizer show no sessions without it' : ''}.`);
  }
  return lines;
}

function main(argv) {
  const option = (name, fallback) => {
    const i = argv.indexOf(name);
    if (i >= 0 && !argv[i + 1]) throw new Error(`${name} needs a value.`);
    return i >= 0 ? argv[i + 1] : fallback;
  };
  const port = (name, fallback) => {
    const value = String(option(name, fallback));
    if (!/^[0-9]{1,5}$/.test(value) || Number(value) < 1 || Number(value) > 65535) throw new Error(`${name} needs a port number (1 to 65535).`);
    return Number(value);
  };
  let settings;
  try {
    settings = {
      root: path.resolve(option('--root', path.join(__dirname, '..', '..'))),
      nodeDir: option('--node-dir', process.env.CONN_NODE_DIR || path.join(os.homedir(), '.local', 'state', 'conn-node')),
      readerPort: port('--reader-port', 18768),
      organizerPort: port('--organizer-port', 18767),
      expect: option('--expect'),
    };
  } catch (error) { process.stderr.write(error.message + '\n'); process.exitCode = 2; return; }
  const lines = check(settings);
  if (argv.includes('--json')) process.stdout.write(JSON.stringify(lines) + '\n');
  else for (const line of lines) process.stdout.write(`${line.level.padEnd(4)}  ${line.text}\n`);
  process.exitCode = lines.some((line) => line.level === 'FAIL') ? 1 : 0;
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { askHookLine, check, claudeFolders, storeSettings };
