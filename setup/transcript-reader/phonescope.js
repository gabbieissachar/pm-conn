'use strict';

// The folders a signed-in phone is held to, when the owner of this computer names them (CONN_READER_PHONE_ROOTS, one of serve.sh's kept settings). Unset or blank, the phone is not narrowed:
// it opens what the computer's own listener opens (the home folder and the temp folders, dot names included; api.js). Set, a request that came in on a tailnet listener is held to this for every
// file it reads (dir-list, dir-open, dir-find, folder-pins, text-open, md-open, html-open, image-open and the HTML viewer). The rules are here and nowhere else, so the server's answers and the
// tests cannot drift apart. Added 2026-12-08 after the security review (finding M2): a phone that was signed in could read almost any file under the home folder. It was on for every phone until
// 2026-12-23, when the owner asked that the phone open what the computer opens; "@default" is the review's list.
//
//   - Roots: the folders in the setting, and nothing outside them: separated by ":" (a leading ~ is the home folder). The word @default in it stands for ~/workspace and the data/ folder of every
//     Firstmate home, found the way Firstmate finds them: each ~/.treehouse/firstmate-*/<n>/firstmate/data (the worktree homes) and each ~/fm-homes/<name>/data. Nothing else in the environment
//     changes the list (the reader once also read FM_MAIN_HOME, which it inherits from whoever last restarted it, so the list could change from one restart to the next). "@default:/tmp" adds
//     /tmp to it.
//   - Dot names: a dot file or dot folder anywhere below a root (.git, .env, .claude, .codex, .treehouse) is not listed, not found and not opened. The rule is about the path below the root, so a root
//     that is itself in a dot folder (a Firstmate home kept under ~/.treehouse, named in the setting) is still browsable.
//   - Kept paths: the reader's own out/, the passcode file with its sessions and the files that hold its route keys (the `denied` list the caller gives) are never reachable, whatever the roots say.
//
// Everything here takes and answers real paths (links already followed by the caller), and reads the file system only to list folders for the default roots.

const fs = require('fs');
const os = require('os');
const path = require('path');

const ENV_ROOTS = 'CONN_READER_PHONE_ROOTS';
const DEFAULT_WORD = '@default';

const within = (real, base) => real === base || real.startsWith(base + path.sep);
const isDotName = (name) => String(name).startsWith('.');

// A path as the setting writes it: ~ and ~/x are the home folder; anything else must be absolute (a relative entry means nothing here and is left out).
function expand(entry, home) {
  const text = String(entry).trim();
  if (!text) return null;
  if (text === '~') return home;
  if (text.startsWith('~/')) return path.join(home, text.slice(2));
  return path.isAbsolute(text) ? path.normalize(text) : null;
}

// The folders @default stands for: ~/workspace, each ~/.treehouse/firstmate-*/<n>/firstmate/data and each ~/fm-homes/<name>/data. Only folders that exist (the caller drops the
// rest); looked at each time, so a new Firstmate home shows up with no restart. The treehouse pool is where Firstmate keeps its homes (a pool "firstmate-<id>" with a worktree
// per number, each a home with its own data/), and ~/fm-homes holds the older, separate homes. The folder names are matched, never a setting or an inherited variable.
function defaultRoots({ home, listDirs = (dir) => { try { return fs.readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory() || e.isSymbolicLink()).map((e) => e.name); } catch { return []; } } }) {
  const roots = [path.join(home, 'workspace')];
  const pools = path.join(home, '.treehouse');
  for (const pool of listDirs(pools)) {
    if (!/^firstmate-/.test(pool)) continue;
    for (const worktree of listDirs(path.join(pools, pool))) roots.push(path.join(pools, pool, worktree, 'firstmate', 'data'));
  }
  const homes = path.join(home, 'fm-homes');
  for (const name of listDirs(homes)) if (!isDotName(name)) roots.push(path.join(homes, name, 'data'));
  return roots;
}

// The setting as written, trimmed: '' when the phone is not narrowed.
const setting = (env) => String(env[ENV_ROOTS] || '').trim();

// The setting's folders, not yet real: its entries in order, with @default replaced by the defaults. None when it is unset or blank.
function configuredRoots({ home, env = {}, listDirs }) {
  const text = setting(env);
  if (!text) return [];
  const defaults = () => defaultRoots({ home, listDirs });
  const out = [];
  for (const entry of text.split(':')) {
    if (entry.trim() === DEFAULT_WORD) out.push(...defaults());
    else { const full = expand(entry, home); if (full) out.push(full); }
  }
  return out;
}

// A scope for one reader: `narrowed` says whether the phone is held to it at all (the setting names something); roots() are the real paths of the folders that exist, rootOf(real) the longest root a real path is under (or null), and allows(real) whether the phone may reach that real
// path at all (under a root, no dot name below it, not one of the kept paths). `real` resolves a path through links (the caller's realLocation); `denied()` answers the kept paths as real paths.
function create({ home = os.homedir(), env = process.env, real = (p) => { try { return fs.realpathSync.native(p); } catch { return p; } }, denied = () => [], listDirs } = {}) {
  const roots = () => {
    const seen = new Set();
    const out = [];
    for (const folder of configuredRoots({ home, env, listDirs })) {
      let resolved;
      try { resolved = fs.realpathSync.native(folder); if (!fs.statSync(resolved).isDirectory()) continue; } catch { continue; }
      if (!seen.has(resolved)) { seen.add(resolved); out.push(resolved); }
    }
    return out;
  };
  const rootOf = (target) => roots().filter((root) => within(target, root)).sort((a, b) => b.length - a.length)[0] || null;
  const keptPaths = () => denied().filter(Boolean).map((p) => real(p));
  const allows = (target) => {
    const root = rootOf(target);
    if (!root) return false;
    if (path.relative(root, target).split(path.sep).some((part) => part && isDotName(part))) return false;
    return !keptPaths().some((kept) => within(target, kept));
  };
  // Whether an entry of a folder a narrowed phone is looking at (a name in `dir`) is out of its sight: a dot name, or a kept path. `hider()` answers the same as a function (dir, name) that looks the kept
  // paths up once, for a listing or a search that asks about thousands of entries.
  const hider = () => { const kept = keptPaths(); return (dir, name) => isDotName(name) || kept.some((one) => within(path.join(dir, name), one)); };
  const hides = (dir, name) => hider()(dir, name);
  return { narrowed: Boolean(setting(env)), roots, rootOf, allows, hides, hider };
}

module.exports = { create, defaultRoots, configuredRoots, expand, within, isDotName, ENV_ROOTS, DEFAULT_WORD };
