'use strict';

// The home folder as one folder under every spelling this machine gives it (README "One home folder, two spellings").
//
// On the owner's Mac the home is /Users/<name>. On the shared node it is /home/<name>, with a link /Users/<name> -> /home/<name>, so that a
// path written by a session of either machine names a file that exists there. A transcript on the node may therefore hold a file as
// /Users/<name>/x.md or as /home/<name>/x.md, and the reader must treat both as the same file, the same pin and the same folder: it maps
// the listed spellings onto the node's own home before it resolves a path, so it does not depend on the link being there.
//
// Two rules keep this from ever opening the wrong machine's file:
//   - only spellings the machine file lists (machine.js "home_aliases") are mapped, and only onto THIS machine's home. A path under any other
//     folder is returned as it came: if it does not exist here the open fails as "gone", never as a same-named file somewhere else.
//   - the mapping is lexical and runs before the file system is asked; whatever it returns still goes through the reader's own checks
//     (the real path must be under the home or a temp folder, secret kinds are never opened).
// The owner's Mac lists no alias, so a path for /home/<name> (a file on the node, named in a Mac transcript) is never mapped to the Mac's home.
// A merged page (S1, S3) must send a reference for another machine to that machine's node: nothing here, and nothing in a node, answers for it.

const path = require('path');

const plain = (value) => (value.length > 1 && value.endsWith('/') ? value.slice(0, -1) : value);

function create({ homeDir, aliases = [] }) {
  if (typeof homeDir !== 'string' || !path.isAbsolute(homeDir)) throw new Error('homealias needs the home folder');
  const home = plain(path.posix.normalize(homeDir));
  const others = [...new Set(aliases.map((alias) => plain(path.posix.normalize(alias))))].filter((alias) => alias !== home && alias !== '/');

  // The path with an alias of the home replaced by the home; any other value as it was given (not even normalised).
  function canonical(value) {
    if (typeof value !== 'string' || !path.isAbsolute(value) || others.length === 0) return value;
    const lexical = plain(path.posix.normalize(value));
    for (const alias of others) {
      if (lexical === alias) return home;
      if (lexical.startsWith(alias + '/')) return home + lexical.slice(alias.length);
    }
    return value;
  }

  const same = (a, b) => typeof a === 'string' && typeof b === 'string' && canonical(a) === canonical(b);
  return { canonical, same, home, aliases: others };
}

module.exports = { create };
