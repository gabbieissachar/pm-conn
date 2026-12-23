'use strict';

// The search box of the Documents view's Files > Folder (api.js: dir-find): the folders and files whose NAME has the words typed, under the folder the view is showing. The rules are here
// and nowhere else, so the server's answers, the page's wording and the tests cannot drift apart. No network, no file system of its own: the walk reads folders through the `readDir` it is
// given (api.js gives it the bounded read every folder read of the reader uses), so a test walks a made-up tree and a slow disk is a function that answers late.
//
//   - parseQuery(text): the words (lower case, at most MAX_WORDS) or null when there is nothing to look for.
//   - rank(...) and the order of the results: a name that starts with the words, then one that has them after a separator, then one that has them anywhere; a folder before a file; the
//     nearer to the folder searched; the shorter the name.
//   - find({ start, home, query, readDir, ... }): the walk, breadth first (the shallow matches are found before the deep ones, so a bound that cuts the walk cuts the deepest), bounded in
//     depth, folders read, matches, and time. Links are never followed (no loop is possible, and nothing leads out of the folders the view may show); heavy folders (SKIP_NAMES) and, from the
//     home folder, the folders macOS asks permission for (HOME_PROTECTED) are not entered.
//
// A search reads names. It never opens a file: a file that may hold secrets is found by its name, with the same kind the listing gives it (`secret`, doctypes.secretPath), and that is all.

const path = require('path');
const doctypes = require('./doctypes');

const MAX_QUERY = 80;
const MAX_WORDS = 5;
const LIMITS = {
  maxDepth: 8,        // folders below the one searched that are read (the folder itself is depth 0)
  maxDirs: 20000,     // folders read at all
  maxMatches: 300,    // matches kept before the walk stops: enough to rank the best of them
  maxResults: 50,     // matches sent
  maxMs: 4000,        // the whole walk, a little under the 5 s a single read of a folder is given elsewhere
  batch: 24,          // folders read at once
};

// Folders that hold what a tool made, not what a person keeps: dependencies, caches, version control. Never entered (their own names can still be found), compared in lower case.
const SKIP_NAMES = new Set([
  'node_modules', 'bower_components', '.git', '.hg', '.svn',
  '__pycache__', '.venv', '.tox', '.pytest_cache', '.mypy_cache', '.ruff_cache',
  '.cache', '.npm', '.pnpm-store', '.yarn', '.nvm', '.pyenv', '.rbenv', '.cargo', '.rustup', '.gradle', '.m2',
  '.build', 'deriveddata', 'pods', '.next', '.nuxt', '.turbo', '.parcel-cache', '.terraform', '.trash',
]);
// The folders directly in the home folder that macOS asks the owner's permission for, or that hold the cloud drives (iCloud Drive, Google Drive and the like live in Library): a walk from
// the home folder that entered them would put a permission dialog on the Mac for a search typed on the phone. They are searched when the search starts in one of them (a person who is
// looking in Documents has been let in), and are listed as folders like any other.
const HOME_PROTECTED = new Set(['library', 'desktop', 'documents', 'downloads', 'movies', 'music', 'pictures', 'public', 'applications']);

// A name or a query in the form it is compared in: lower case, and one spelling of an accented letter (a Mac's disk may keep the decomposed form, a keyboard sends the composed one).
const fold = (text) => { const s = String(text); return (/[^\u0000-\u007f]/.test(s) ? s.normalize('NFC') : s).toLowerCase(); };

function parseQuery(text) {
  if (typeof text !== 'string') return null;
  const words = fold(text).split(/\s+/).filter(Boolean);
  if (!words.length || words.length > MAX_WORDS || fold(text).trim().length > MAX_QUERY) return null;
  return [...new Set(words)];
}

// How well a name has the words (lower is better; -1 when a word is not in it): 0 the word starts the name (a dot name starts after its dot), 1 it starts a part of the name (after a - _ . space or bracket), 2 it is only
// somewhere inside a part. Over several words, the worst of them: a name with every word at the start of a part is better than one with a word in the middle of another.
function tier(lower, words) {
  let worst = 0;
  const lead = lower[0] === '.' ? 1 : 0;   // a dot name starts after its dot: `claude` begins `.claude`
  for (const word of words) {
    const at = lower.indexOf(word);
    if (at < 0) return -1;
    if (at <= lead) continue;
    let best = /[-_. /()[\]]/.test(lower[at - 1]) ? 1 : 2;
    // The word may also start a later part of the name than its first occurrence.
    if (best === 2) for (let next = lower.indexOf(word, at + 1); next >= 0; next = lower.indexOf(word, next + 1)) { if (/[-_. /()[\]]/.test(lower[next - 1])) { best = 1; break; } }
    worst = Math.max(worst, best);
  }
  return worst;
}

const byName = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
// The order of matches: tier, folders first, nearer, shorter, by name.
function order(a, b) {
  return a.tier - b.tier || (a.isDir ? 0 : 1) - (b.isDir ? 0 : 1) || a.depth - b.depth || a.name.length - b.name.length || byName(a.name.toLowerCase(), b.name.toLowerCase()) || byName(a.name, b.name);
}

// What the search found under `start` (the real path of a folder), as { results: [{ name, kind, path, where }], truncated, partial, dirs, ms }.
//   truncated: there were more matches than are sent (a better one may exist than the ones sent only when the walk stopped at maxMatches; the order is the best of those found).
//   partial: the walk did not cover everything under `start` (a bound was reached: time, the number of folders, the depth), so a name may exist that was not looked at.
// `readDir(real)` answers the folder's entries [{ name, dir, file, link }] or null when it could not be read (denied, gone, not answering): that folder is left out and the walk goes on.
// `cancelled()` is asked between batches: a request that was given up stops the walk. `now()` is the clock (a test's).
//   `hide(dir, name)` (optional) answers true for an entry that must not be seen at all (a narrowed phone's: a dot name, the reader's own out/): it is not matched and, being a folder, not entered. `denied` is
//   the list of paths kept from every listener (doctypes.secretPath), so a file under one is named with the kind `secret`.
async function find({ start, home, query, readDir, now = Date.now, cancelled = () => false, limits = {}, hide = null, denied = [] }) {
  const words = parseQuery(query);
  if (!words) throw new TypeError('A search needs words to look for.');
  const lim = { ...LIMITS, ...limits };
  const began = now();
  const deadline = began + lim.maxMs;
  const protectedHere = (dir, name) => Boolean(home) && dir === home && HOME_PROTECTED.has(name.toLowerCase());
  const matches = [];
  let dirs = 0;
  let partial = false;
  let stopped = false;
  let level = [{ dir: start, depth: 0 }];
  walk: while (level.length) {
    const next = [];
    let at = 0;
    while (at < level.length) {
      if (cancelled()) { stopped = true; break walk; }
      const room = lim.maxDirs - dirs;
      if (now() >= deadline || room <= 0) { partial = true; break walk; }
      const batch = level.slice(at, at + Math.min(lim.batch, room));
      at += batch.length;
      dirs += batch.length;
      const read = await Promise.all(batch.map(async (item) => ({ item, entries: await readDir(item.dir) })));
      for (const { item, entries } of read) {
        if (!entries) continue;
        const sorted = entries.slice().sort((a, b) => byName(a.name, b.name));
        for (const entry of sorted) {
          if (entry.link || (!entry.dir && !entry.file)) continue;   // a link is not followed, nor looked at: nothing can loop, nothing leads out; sockets and the like are no one's file
          if (hide && hide(item.dir, entry.name)) continue;
          const lower = fold(entry.name);
          const rank = tier(lower, words);
          if (rank >= 0) matches.push({ name: entry.name, dir: item.dir, isDir: entry.dir, depth: item.depth + 1, tier: rank });
          if (!entry.dir || SKIP_NAMES.has(lower) || protectedHere(item.dir, entry.name)) continue;
          if (item.depth >= lim.maxDepth) { partial = true; continue; }
          next.push({ dir: path.join(item.dir, entry.name), depth: item.depth + 1 });
        }
      }
      if (matches.length >= lim.maxMatches) break walk;
    }
    level = next;
  }
  matches.sort(order);
  const kept = matches.slice(0, lim.maxResults);
  const results = kept.map((m) => {
    const full = path.join(m.dir, m.name);
    const kind = m.isDir ? 'dir' : doctypes.secretPath(full, home, m.name, denied) ? 'secret' : doctypes.kindOfName(m.name).kind;
    return { name: m.name, kind, path: full, where: path.relative(start, m.dir) };
  });
  return { results, truncated: matches.length > kept.length || matches.length >= lim.maxMatches, partial, stopped, dirs, ms: now() - began };
}

module.exports = { MAX_QUERY, MAX_WORDS, LIMITS, SKIP_NAMES, HOME_PROTECTED, fold, parseQuery, tier, order, find };
