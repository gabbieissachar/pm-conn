#!/usr/bin/env node
'use strict';

// A stand-in `ssh` for the link supervisor's tests and labs (setup/transcript-reader/peers.js): it answers the two calls a link makes and reaches nothing: no network, no
// key, no other machine. (setup/node/fake-herdr.js is the same idea for Herdr.) It records every call, so a test can check what the owner's ssh would have been asked to do.
//
//   fake-ssh.js [ssh options] <alias> 'bash <dest>/setup/node/node.sh paths'   prints peer_socket=$FAKE_SSH_PEER_SOCKET (and the other keys node.sh paths prints) and exits 0
//   fake-ssh.js [ssh options] -N -L <local socket>:<far socket> <alias>        listens on the local unix socket and copies every connection to the far socket, until it is stopped
//
// Environment: FAKE_SSH_LOG (a file each call appends one JSON line to), FAKE_SSH_PEER_SOCKET (the far socket to report and forward to), FAKE_SSH_CUT (a path: while the file
// exists every call fails as an unreachable host does, exit 255, and a forward already up ends at once, as a dropped connection does).

const fs = require('fs');
const net = require('net');

const argv = process.argv.slice(2);
const note = (line) => { if (process.env.FAKE_SSH_LOG) fs.appendFileSync(process.env.FAKE_SSH_LOG, JSON.stringify(line) + '\n'); };
const cut = () => Boolean(process.env.FAKE_SSH_CUT) && fs.existsSync(process.env.FAKE_SSH_CUT);

const options = [];
let forward = null, command = null, alias = null, quiet = false, config = null;
for (let i = 0; i < argv.length; i += 1) {
  const a = argv[i];
  if (a === '-o') options.push(argv[++i]);
  else if (a === '-F') config = argv[++i];
  else if (a === '-L') forward = argv[++i];
  else if (a === '-N') quiet = true;
  else if (a === '--') { alias = argv[++i]; command = i + 1 < argv.length ? argv.slice(i + 1).join(' ') : null; break; }   // the end of the options: the alias, then the command
  else if (a.startsWith('-')) options.push(a);
  else if (alias === null) alias = a;
  else command = (command === null ? '' : command + ' ') + a;
}
note({ alias, options, config, forward, command, pid: process.pid, N: quiet });

if (cut()) { process.stderr.write(`ssh: connect to host ${alias} port 22: Network is unreachable\n`); process.exit(255); }

if (command !== null) {
  if (/(^| )bash \S+\/setup\/node\/node\.sh paths$/.test(command)) {
    process.stdout.write(`node_dir=/fake\nreader_socket=/fake/reader.sock\nreader_port=18768\npeer_socket=${process.env.FAKE_SSH_PEER_SOCKET || ''}\norganizer_socket=/fake/organizer.sock\norganizer_port=18767\nhome=/fake\n`);
    process.exit(0);
  }
  process.stderr.write('fake ssh: unexpected command ' + command + '\n');
  process.exit(2);
}

if (forward) {
  const at = forward.indexOf(':/', 1);
  const local = forward.slice(0, at === -1 ? forward.length : at), far = at === -1 ? '' : forward.slice(at + 1);
  try { fs.unlinkSync(local); } catch { /* none */ }
  const server = net.createServer((client) => {
    const upstream = net.connect(far);
    client.pipe(upstream); upstream.pipe(client);
    const end = () => { client.destroy(); upstream.destroy(); };
    client.on('error', end); upstream.on('error', end); client.on('close', end); upstream.on('close', end);
  });
  server.listen(local, () => { fs.chmodSync(local, 0o600); });
  const stop = () => { try { server.close(); } catch { /* gone */ } try { fs.unlinkSync(local); } catch { /* none */ } process.exit(0); };
  process.on('SIGTERM', stop); process.on('SIGINT', stop);
  const watch = setInterval(() => { if (cut()) { clearInterval(watch); try { fs.unlinkSync(local); } catch { /* none */ } process.exit(255); } }, 50);
} else {
  process.stderr.write('fake ssh: nothing to do\n');
  process.exit(2);
}
