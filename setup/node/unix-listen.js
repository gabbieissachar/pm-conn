'use strict';

// A server's listener on a unix socket that only its owner can reach, for a machine other people use (README "Why a socket").
//
// Loopback is not private on a shared machine: every local account can connect to 127.0.0.1:<port>, and the reader and the
// organizer treat a loopback request as the owner's own. A unix socket is reached through the file system instead, so the
// kernel checks the owner's permission before a byte arrives: the socket file is 0600 and its folder 0700. Both servers
// (setup/transcript-reader/server.js, setup/organizer-serve.sh) listen through this one module.
//
//   listenUnix(server, '/home/me/.local/state/conn-node/reader.sock') -> Promise<{ path, close }>
//
// What it refuses, each in one plain sentence (the server then does not start):
//   - a path that is not absolute, or is longer than the 100 bytes a socket address holds on macOS and Linux;
//   - a folder that is a link, or that another account owns (a folder this account owns with looser permissions is tightened to 0700);
//   - a path where another server of this socket already answers (it is never taken over), or where a file that is not a socket sits (it is never replaced).
// A socket left behind by a crash (nothing answers on it) is removed, and a new one is made. Two starts in one process on the same stale socket cannot both win (below); two server
// processes can still race in the microseconds between the check and the removal (setup/node/README.md, "Not in this slice"). The socket is created with umask 0177,
// so there is no moment when it is looser than 0600; its mode is checked again after the bind.

const fs = require('fs');
const net = require('net');
const path = require('path');

const MAX_PATH_BYTES = 100;
const PROBE_MS = 1000;

class SocketError extends Error {}

// Whether something answers on the socket at <file>: true when a connection is made, false when it is refused or the file is
// not there. A probe that gets no answer within PROBE_MS counts as an answer (a busy server is still a server).
function answers(file) {
  return new Promise((resolve) => {
    const probe = net.connect(file);
    const done = (value) => { probe.destroy(); resolve(value); };
    probe.setTimeout(PROBE_MS, () => done(true));
    probe.once('connect', () => done(true));
    probe.once('error', (error) => done(!['ECONNREFUSED', 'ENOENT', 'ENOTSOCK'].includes(error.code)));
  });
}

function privateFolder(dir, uid) {
  let stat;
  try { stat = fs.lstatSync(dir); } catch (error) {
    if (error.code !== 'ENOENT') throw new SocketError(`The socket folder ${dir} cannot be read (${error.code}).`);
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    stat = fs.lstatSync(dir);
  }
  if (stat.isSymbolicLink()) throw new SocketError(`The socket folder ${dir} is a link; use a real folder.`);
  if (!stat.isDirectory()) throw new SocketError(`${dir} is not a folder.`);
  if (uid !== undefined && stat.uid !== uid) throw new SocketError(`The socket folder ${dir} belongs to another account.`);
  if ((stat.mode & 0o077) !== 0) fs.chmodSync(dir, 0o700);
  if ((fs.lstatSync(dir).mode & 0o077) !== 0) throw new SocketError(`The socket folder ${dir} could not be made private (owner only).`);
}

async function listenUnix(server, file, { uid = process.getuid ? process.getuid() : undefined } = {}) {
  if (typeof file !== 'string' || !path.isAbsolute(file)) throw new SocketError('The socket path must be an absolute path.');
  if (Buffer.byteLength(file) > MAX_PATH_BYTES) throw new SocketError(`The socket path is longer than ${MAX_PATH_BYTES} bytes, which a socket address cannot hold: ${file}`);
  privateFolder(path.dirname(file), uid);

  let existing = null;
  let probed = null;
  try { existing = fs.lstatSync(file); probed = fs.lstatSync(file, { bigint: true }); } catch (error) { if (error.code !== 'ENOENT') throw new SocketError(`${file} cannot be read (${error.code}).`); }
  if (existing) {
    if (!existing.isSocket()) throw new SocketError(`${file} exists and is not a socket, so it is left alone.`);
    if (await answers(file)) throw new SocketError(`Something already answers on ${file}.`);
    // A socket nothing listens on: what a crashed server leaves behind. It is removed only if it is still the very file that was probed: two starts in this process that both saw it stale would
    // otherwise each remove what the other had just bound (the second would orphan the first). The check, the removal and the bind below run with no await between them, so inside one process nothing runs in between.
    // (An inode number alone is not enough: a socket made right after another is removed often gets the same one, so the change time to the nanosecond is compared too.)
    let now = null;
    try { now = fs.lstatSync(file, { bigint: true }); } catch (error) { if (error.code !== 'ENOENT') throw new SocketError(`${file} cannot be read (${error.code}).`); }
    if (now && (!now.isSocket() || now.ino !== probed.ino || now.ctimeNs !== probed.ctimeNs)) throw new SocketError(`${file} was replaced while it was being checked, so another start is under way and this one stops.`);
    if (now) fs.unlinkSync(file);
  }

  await new Promise((resolve, reject) => {
    const failed = (error) => reject(new SocketError(`Could not listen on ${file}: ${error.code || error.message}`));
    server.once('error', failed);
    const before = process.umask(0o177);
    try { server.listen(file, () => { server.removeListener('error', failed); resolve(); }); } catch (error) { failed(error); } finally { process.umask(before); }
  });

  let mine;
  try {
    fs.chmodSync(file, 0o600);
    mine = fs.lstatSync(file);
    if (!mine.isSocket() || (mine.mode & 0o777) !== 0o600 || (uid !== undefined && mine.uid !== uid)) throw new SocketError(`${file} is not an owner-only socket after the bind.`);
  } catch (error) {
    server.close();
    throw error instanceof SocketError ? error : new SocketError(`${file} could not be made owner-only (${error.code || error.message}).`);
  }
  return {
    path: file,
    close: () => new Promise((resolve) => {
      server.close(() => {
        // Node removes the socket when the server closes; this only covers a socket another run has already replaced (never theirs).
        try { const now = fs.lstatSync(file); if (now.isSocket() && now.ino === mine.ino) fs.unlinkSync(file); } catch { /* gone */ }
        resolve();
      });
      if (server.closeAllConnections) server.closeAllConnections();
    }),
  };
}

module.exports = { listenUnix, SocketError, MAX_PATH_BYTES };
