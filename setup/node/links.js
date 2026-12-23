#!/usr/bin/env node
'use strict';

// The links of a private machine: which other machines its reader shows beside its own sessions (README "One list").
//
//   ~/.config/fleet/links.json (CONN_LINKS_FILE names another file):
//     { "links": [ { "id": "sigma", "label": "sigma-1", "tier": "shared", "ssh": "sigma", "dest": "~/workspace/conn" } ] }
//
//   id      the far machine's short fixed name (the one in its own machine file, machine.js); a link whose far node says another name is refused
//   label   what the page calls it (default: the id)
//   tier    what the far machine is: "shared" (the only kind S1 links to; a link to a private machine is the later mutual link of slice S7)
//   ssh     the ssh alias the link dials (~/.ssh/config names the user, the key and the host; the link passes its own options on top, link.js)
//   dest    where the far machine's copy of the code is, for the one question the link asks it (node.sh paths): a plain folder path, ~ allowed (default ~/workspace/conn)
//   node_dir  optional: the far node's own folder of sockets, when it is not the default ~/.local/state/conn-node (a second node on the same machine, a test run): passed to the one question as CONN_NODE_DIR
//   ssh_config  optional: another ssh config file, passed as -F (a lab that runs with a scratch home folder uses it; the owner's machine needs none)
//   socket  instead of ssh: an absolute path of a unix socket this machine can connect to directly (two nodes on one machine: the labs and the tests)
//
// Keys this module does not know are ignored, not refused: the organizer reads the same file for its own keys (S4, setup/herdr-organizer/peers.js, for example
// "organizer_port"), and neither reader may break the other's file. So are whole entries that are not a reader link (the one list is shared, decision M7): an entry with a
// "herdr" object (Conn's own machine list, H1 and H3a) and neither "ssh" nor "socket", and an entry that says "tier": "private" and asks for neither. Both are skipped with no
// error. An entry that asks for a reader link ("ssh" or "socket") is held to every rule below, whatever else it carries, so a private link is still refused until slice S7a.
//
// A link carries data about the far machine's sessions to this machine and the owner's Send and file requests to it; it never carries anything the other way
// (the spec's tier rule: a shared node never holds credentials for, data from or a control path into a private node). So a SHARED machine opens no link at
// all: its links file is ignored whatever it says, and `readLinks` answers an error saying so. The same module answers a machine with no links file
// (no links), a file that cannot be read (no links and the reason), and an entry that breaks a rule (that entry is refused, the others stay).

const fs = require('fs');
const os = require('os');
const path = require('path');
const { ID_RE } = require('./machine');

const MAX_LINKS = 8;
const MAX_ENTRIES = 64;   // the whole file, Conn's own entries included: they do not count against MAX_LINKS
const MAX_SOCKET_BYTES = 100;
const ALIAS_RE = /^[A-Za-z0-9_.@-]{1,64}$/;
const DEST_RE = /^[~A-Za-z0-9_./-]{1,200}$/;
const DEFAULT_DEST = '~/workspace/conn';

const defaultFile = (env = process.env, home = os.homedir()) => env.CONN_LINKS_FILE || path.join(home, '.config', 'fleet', 'links.json');

const isObject = (value) => Boolean(value) && typeof value === 'object' && !Array.isArray(value);
// An entry asks for a reader link when it names how to reach the far node: an ssh alias or a socket (whatever it holds: a wrong value is refused, not skipped).
const asksForLink = (entry) => entry.ssh !== undefined || entry.socket !== undefined;

// One entry: { link }, { skipped: true } (not a reader link: it is for another reader of the file, no error) or { error } (a sentence naming the entry).
function validateLink(entry, index, { selfId = null } = {}) {
  const at = `link ${index + 1}`;
  if (!entry || typeof entry !== 'object' || Array.isArray(entry)) return { error: `${at} is not an object` };
  if (!asksForLink(entry) && (isObject(entry.herdr) || entry.tier === 'private')) return { skipped: true };
  if (typeof entry.id !== 'string' || !ID_RE.test(entry.id)) return { error: `${at} has an "id" that is not a short lower-case name` };
  const name = `link "${entry.id}"`;
  if (selfId && entry.id === selfId) return { error: `${name} is this machine itself` };
  if (entry.label !== undefined && (typeof entry.label !== 'string' || !entry.label.trim() || entry.label.length > 40)) return { error: `${name} has a "label" that is not a short text` };
  if (entry.tier !== 'shared') return { error: `${name} must say "tier": "shared": a link to a private machine is not built yet (the mutual link of a later slice)` };
  const hasSsh = entry.ssh !== undefined, hasSocket = entry.socket !== undefined;
  if (hasSsh === hasSocket) return { error: `${name} needs either "ssh" (an ssh alias) or "socket" (a unix socket on this machine), not both and not neither` };
  const link = { id: entry.id, label: entry.label ? entry.label.trim() : entry.id, tier: 'shared', kind: hasSsh ? 'ssh' : 'socket' };
  if (hasSsh) {
    if (typeof entry.ssh !== 'string' || !ALIAS_RE.test(entry.ssh) || entry.ssh.startsWith('-')) return { error: `${name} has an "ssh" that is not a plain host alias` };
    const dest = entry.dest === undefined ? DEFAULT_DEST : entry.dest;
    if (typeof dest !== 'string' || !DEST_RE.test(dest) || dest.startsWith('-') || dest.includes('..')) return { error: `${name} has a "dest" that is not a plain folder path` };
    link.ssh = entry.ssh; link.dest = dest;
    if (entry.node_dir !== undefined) {
      if (typeof entry.node_dir !== 'string' || !DEST_RE.test(entry.node_dir) || entry.node_dir.startsWith('-') || entry.node_dir.includes('..')) return { error: `${name} has a "node_dir" that is not a plain folder path` };
      link.node_dir = entry.node_dir;
    }
    if (entry.ssh_config !== undefined) {
      if (typeof entry.ssh_config !== 'string' || !path.isAbsolute(entry.ssh_config) || entry.ssh_config.includes('\u0000')) return { error: `${name} has an "ssh_config" that is not an absolute path` };
      link.ssh_config = entry.ssh_config;
    }
  } else {
    if (typeof entry.socket !== 'string' || !path.isAbsolute(entry.socket) || Buffer.byteLength(entry.socket) > MAX_SOCKET_BYTES || entry.socket.includes('\u0000')) return { error: `${name} has a "socket" that is not an absolute path a socket address can hold` };
    link.socket = entry.socket;
  }
  return { link };
}

// { links: [...], errors: [sentences], source: 'file'|'default', file }. `machine` is what machine.js's readMachine answered: a shared machine opens none.
function readLinks({ env = process.env, home = os.homedir(), file = defaultFile(env, home), machine = { tier: 'private', id: null } } = {}) {
  const none = (errors, source = 'file') => ({ links: [], errors, source, file });
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (error) {
    if (error.code === 'ENOENT') return none([], 'default');
    return none([`${file} cannot be read (${error.code})`]);
  }
  // A shared machine never links, whatever the file says. An empty file or one with no entries is no error there; one with entries is named, because it is a mistake.
  let value;
  try { value = JSON.parse(text); } catch { return none([`${file} is not valid JSON`]); }
  if (!value || typeof value !== 'object' || Array.isArray(value) || !Array.isArray(value.links)) return none([`${file} has no "links" list`]);
  if (machine.tier === 'shared') return value.links.length ? none([`${file} lists links, but this machine is shared: a shared machine opens none (it never holds a way into another machine)`]) : none([]);
  if (value.links.length > MAX_ENTRIES) return none([`${file} lists more than ${MAX_ENTRIES} entries`]);
  // The cap is on the entries that ask for a reader link: the ones skipped as Conn's are not this reader's and do not turn its links off.
  const checkedAll = value.links.map((entry, index) => validateLink(entry, index, { selfId: machine.id }));
  if (checkedAll.filter((checked) => !checked.skipped).length > MAX_LINKS) return none([`${file} lists more than ${MAX_LINKS} links`]);
  const links = [], errors = [], seen = new Set();
  checkedAll.forEach((checked) => {
    if (checked.skipped) return;
    if (checked.error) { errors.push(checked.error); return; }
    if (seen.has(checked.link.id)) { errors.push(`link "${checked.link.id}" is listed twice`); return; }
    seen.add(checked.link.id);
    links.push(checked.link);
  });
  return { links, errors, source: 'file', file };
}

module.exports = { readLinks, validateLink, defaultFile, MAX_LINKS, DEFAULT_DEST };
