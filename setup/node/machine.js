#!/usr/bin/env node
'use strict';

// What this machine is, for the reader and organizer servers: its short id, its tier, and the other spellings of its home folder.
//
//   ~/.config/fleet/machine.json (CONN_MACHINE_FILE names another file):
//     { "id": "sigma", "label": "sigma-1", "tier": "shared", "home_aliases": ["/Users/<name>"] }
//
//   id            a short fixed name, written once and never taken from the host name (the spec's S1 types it after "@")
//   tier          "private" (only the owner uses and administers the machine) or "shared" (other accounts log in, or administer it)
//   home_aliases  other absolute paths that name THIS machine's home folder: on a node whose home is /home/<name> and that has a link from
//                 /Users/<name>, the one spelling a transcript may use for a file and the other. Never another machine's own home: see homealias.js.
//
// The tier decides how the servers listen (README "Why a socket"): a shared machine serves on a unix socket only, never on loopback TCP and
// never on the tailnet, because every account on it can reach loopback. A machine with no file is private on macOS (what Conn runs on today,
// so landing this changes nothing there) and shared anywhere else, and so is a file that cannot be read or that names no valid tier: the safe
// answer is the one that opens nothing.
//
// Shell use:  node setup/node/machine.js tier|id|label|aliases|json   (one line; `aliases` is one path per line; a wrong file still prints the safe
// answer with status 0 and says why on stderr). `init --id <id> [--label <text>] [--tier shared|private] [--alias <path>]... [--force]` writes the file (node.sh init). The tier written is shared on every platform unless --tier private is given: only a missing file is private on macOS.

const fs = require('fs');
const os = require('os');
const path = require('path');

const ID_RE = /^[a-z][a-z0-9-]{0,15}$/;
const TIERS = ['private', 'shared'];
const MAX_ALIASES = 4;

const defaultFile = (env = process.env, home = os.homedir()) => env.CONN_MACHINE_FILE || path.join(home, '.config', 'fleet', 'machine.json');

// Two or more folders deep ("/Users/x"), so an alias can never name "/" or a whole folder of other people's homes.
function aliasProblem(value) {
  if (typeof value !== 'string' || !path.isAbsolute(value)) return 'is not an absolute path';
  if (value !== path.posix.normalize(value) || value.endsWith('/') || value.includes('\u0000')) return 'is not a plain path (no trailing slash, no . or ..)';
  if (value.split('/').filter(Boolean).length < 2) return 'is too short to be a home folder';
  return null;
}

// The checks of a machine file's content: { machine } or { error } (one sentence naming the file).
function validate(value, file) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return { error: `${file} is not an object` };
  if (!TIERS.includes(value.tier)) return { error: `${file} has no valid "tier" (private or shared)` };
  if (value.id !== undefined && (typeof value.id !== 'string' || !ID_RE.test(value.id))) return { error: `${file} has an "id" that is not a short lower-case name` };
  if (value.label !== undefined && (typeof value.label !== 'string' || value.label.length > 40)) return { error: `${file} has a "label" that is not a short text` };
  const aliases = value.home_aliases === undefined ? [] : value.home_aliases;
  if (!Array.isArray(aliases) || aliases.length > MAX_ALIASES) return { error: `${file} has "home_aliases" that is not a short list` };
  for (const alias of aliases) {
    const problem = aliasProblem(alias);
    if (problem) return { error: `${file} has a home alias that ${problem}` };
  }
  return { machine: { id: value.id || null, label: value.label || null, tier: value.tier, home_aliases: [...new Set(aliases)], source: 'file', error: null } };
}

// { id, label, tier, home_aliases, source, error }. `source` is "file" or "default"; `error` says in one sentence what is wrong with a file that
// exists (the machine is then treated as shared, with the file's valid parts ignored).
function readMachine({ env = process.env, platform = process.platform, home = os.homedir(), file = defaultFile(env, home) } = {}) {
  const fallbackTier = platform === 'darwin' ? 'private' : 'shared';
  const safe = (error) => ({ id: null, label: null, tier: 'shared', home_aliases: [], source: 'file', error });
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (error) {
    if (error.code === 'ENOENT') return { id: null, label: null, tier: fallbackTier, home_aliases: [], source: 'default', error: null };
    return safe(`${file} cannot be read (${error.code})`);
  }
  let value;
  try { value = JSON.parse(text); } catch { return safe(`${file} is not valid JSON`); }
  const checked = validate(value, file);
  return checked.error ? safe(checked.error) : checked.machine;
}

// node machine.js init --id sigma --label sigma-1 [--tier shared|private] [--alias /Users/x]... [--force]: writes the machine file (owner-only), checked by the same rules as a read. The default tier is shared (a Mac that keeps its own ports passes --tier private).
function init(argv, { env = process.env, home = os.homedir() } = {}) {
  const values = (name) => argv.flatMap((item, i) => {
    if (item !== name) return [];
    if (!argv[i + 1]) throw new Error(`${name} needs a value.`);
    return [argv[i + 1]];
  });
  const file = defaultFile(env, home);
  const value = { id: values('--id')[0], ...(values('--label')[0] ? { label: values('--label')[0] } : {}), tier: values('--tier')[0] || 'shared', home_aliases: values('--alias') };
  if (!value.id) throw new Error('init needs --id <short name>, for example --id sigma');
  const checked = validate(value, file);
  if (checked.error) throw new Error(checked.error);
  if (fs.existsSync(file) && !argv.includes('--force')) throw new Error(`${file} exists. Pass --force to replace it.`);
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const before = process.umask(0o077);
  try { fs.writeFileSync(file, JSON.stringify(value, null, 2) + '\n', { mode: 0o600 }); } finally { process.umask(before); }
  fs.chmodSync(file, 0o600);
  return { file, machine: checked.machine };
}

function main(argv) {
  if (argv[0] === 'init') {
    try {
      const { file, machine } = init(argv.slice(1));
      process.stdout.write(`Wrote ${file}: machine ${machine.id}, ${machine.tier}${machine.home_aliases.length ? ', home spellings ' + machine.home_aliases.join(' and ') : ''}.\n`);
    } catch (error) { process.stderr.write(error.message + '\n'); process.exit(2); }
    return;
  }
  const machine = readMachine();
  const what = argv[0];
  const lines = { tier: machine.tier, id: machine.id || '', label: machine.label || '', aliases: machine.home_aliases.join('\n'), json: JSON.stringify(machine) };
  if (!Object.hasOwn(lines, what)) { process.stderr.write('usage: machine.js tier|id|label|aliases|json\n'); process.exit(2); }
  process.stdout.write(lines[what] + '\n');
  // The answer is already the safe one, so the exit status stays 0; the sentence tells a person why a file was not used.
  if (machine.error) process.stderr.write(machine.error + '\n');
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { readMachine, init, validate, defaultFile, aliasProblem, ID_RE, TIERS };
