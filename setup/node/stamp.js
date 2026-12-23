#!/usr/bin/env node
'use strict';

// The stamp of a node's copy of Conn's code (README "How the code reaches the node").
//
// A node runs on a machine other people administer, so it does not hold a git checkout and never a remote. It holds the files below at one recorded commit, plus a stamp
// (setup/.conn-node-stamp.json): the commit, when the copy was made, and the sha256 of every file. `verify` compares the folder with its stamp; node.sh start refuses to
// start a tree that differs from it (a half-finished copy, a hand edit), and the doctor on the owner's machine compares the stamp's commit with the one it expects.
//
//   node setup/node/stamp.js pathspecs                            git pathspecs of what a node holds (git archive <commit> -- $(...)), one per line
//   node setup/node/stamp.js write  --root <dir> --commit <sha>   hash <dir>'s files and write <dir>/setup/.conn-node-stamp.json
//   node setup/node/stamp.js verify --root <dir> [--expect <sha>] [--json]
//        exit 0 the folder matches its stamp (and the expected commit, when asked); 1 it differs (changed or missing files); 3 it matches but is not the expected commit;
//        4 no readable stamp; 5 the expected commit is not 7 to 40 hex characters (a shorter one would check nothing); 2 an option given with no value (`--expect` last or
//        empty: never read as no check) or a usage error. Files that are in the folder but not in the stamp (an older copy's leftovers) are listed and do not fail it, except
//        the reader store's code, which a node never holds: those are named as a warning.
//
// What a node holds: setup/ (the reader, the organizer, the Herdr tool, this folder, the tests of each) and the organizer's one page, apps/wip-herdr-workspace-organizer.html,
// which the organizer server serves from the folder above setup/. Left out: the reader store (code, docs, tests: no reader store runs on a shared machine), the store API
// and its windowed page, the browser gates and labs (e2e/), the Tasks board's lab tests (they need a store), and the messaging bridge (setup/fm-bridge/: its own copy,
// fm_bridge/copysetup.py, puts that folder on the node under a stamp of its own, setup/.conn-copy-stamp, so two copies never write one folder). What a running node writes is never in the stamp:
// setup/transcript-reader/out/, setup/herdr/state/, __pycache__ and .pyc files.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const STAMP = 'setup/.conn-node-stamp.json';
const ROOTS = ['setup', 'apps/wip-herdr-workspace-organizer.html'];
const LEFT_OUT = [
  'setup/transcript-reader/store',
  'setup/transcript-reader/storeapi',
  'setup/transcript-reader/e2e',
  'setup/transcript-reader/board/tests',
  'setup/fm-bridge',
];
const RUNTIME = ['setup/transcript-reader/out', 'setup/herdr/state'];
const NEVER_ON_A_NODE = ['setup/transcript-reader/store'];

const posix = (value) => value.split(path.sep).join('/');
const underAny = (rel, list) => list.some((item) => rel === item || rel.startsWith(item + '/'));
const ignored = (rel) => underAny(rel, RUNTIME) || rel === STAMP || /(^|\/)__pycache__(\/|$)/.test(rel) || /\.pyc$/.test(rel) || /(^|\/)\.DS_Store$/.test(rel);

// The git pathspecs of what a node holds.
const pathspecs = () => [...ROOTS, ...LEFT_OUT.map((item) => `:(exclude)${item}`)];

function hashOf(file) {
  const stat = fs.lstatSync(file);
  const hash = crypto.createHash('sha256');
  if (stat.isSymbolicLink()) hash.update('link:' + fs.readlinkSync(file));
  else hash.update(fs.readFileSync(file));
  return hash.digest('hex');
}

// { 'setup/a/b.js': '<sha256>' } for every file under the roots, runtime files left out.
function walk(root) {
  const found = {};
  const visit = (rel) => {
    if (ignored(rel)) return;
    const full = path.join(root, rel);
    let stat;
    try { stat = fs.lstatSync(full); } catch { return; }
    if (stat.isDirectory()) { for (const name of fs.readdirSync(full).sort()) visit(rel + '/' + name); return; }
    if (stat.isFile() || stat.isSymbolicLink()) found[rel] = hashOf(full);
  };
  for (const item of ROOTS) visit(item);
  return found;
}

const treeHash = (files) => crypto.createHash('sha256').update(Object.keys(files).sort().map((rel) => `${rel}\0${files[rel]}\n`).join('')).digest('hex');

function write({ root, commit, now = new Date() }) {
  if (!/^[0-9a-f]{40}$/.test(commit || '')) throw new Error('--commit needs the full 40-letter commit id');
  const files = walk(root);
  const left = Object.keys(files).filter((rel) => underAny(rel, LEFT_OUT));
  if (left.length) throw new Error(`The folder holds files a node does not (${left[0]} ...): ${left.length} of them`);
  const stamp = { version: 1, commit, built_at: now.toISOString(), files: Object.keys(files).length, tree_sha256: treeHash(files), hashes: files };
  const target = path.join(root, STAMP);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, JSON.stringify(stamp, null, 1) + '\n');
  return { commit, files: stamp.files, tree_sha256: stamp.tree_sha256 };
}

function verify({ root, expect }) {
  // An expected commit is 7 to 40 hex characters: a shorter one ("a") would match one copy in sixteen and check nothing.
  if (expect !== undefined && !/^[0-9a-f]{7,40}$/i.test(expect)) return { code: 5, state: 'bad_expect', message: `The expected commit "${String(expect).slice(0, 60)}" is not 7 to 40 hex characters.` };
  let stamp;
  try { stamp = JSON.parse(fs.readFileSync(path.join(root, STAMP), 'utf8')); } catch { return { code: 4, state: 'unstamped', message: `No readable stamp (${STAMP}): this folder was not put there by the node copy.` }; }
  if (!stamp || stamp.version !== 1 || !stamp.hashes || typeof stamp.hashes !== 'object' || !/^[0-9a-f]{40}$/.test(stamp.commit || '')) return { code: 4, state: 'unstamped', message: `The stamp (${STAMP}) is not one this code reads.` };
  const now = walk(root);
  const changed = Object.keys(stamp.hashes).filter((rel) => Object.hasOwn(now, rel) && now[rel] !== stamp.hashes[rel]);
  const missing = Object.keys(stamp.hashes).filter((rel) => !Object.hasOwn(now, rel));
  const extra = Object.keys(now).filter((rel) => !Object.hasOwn(stamp.hashes, rel));
  const store = extra.filter((rel) => underAny(rel, NEVER_ON_A_NODE));
  const base = { commit: stamp.commit, built_at: stamp.built_at, files: Object.keys(stamp.hashes).length, changed, missing, extra, store_files: store.length };
  if (changed.length || missing.length) return { ...base, code: 1, state: 'differs', message: `The folder differs from its stamp: ${changed.length} changed, ${missing.length} missing.` };
  if (expect && !stamp.commit.startsWith(expect.toLowerCase()) && !expect.toLowerCase().startsWith(stamp.commit)) return { ...base, code: 3, state: 'other_commit', expected: expect, message: `The copy is at ${stamp.commit.slice(0, 12)}, not the expected ${expect.slice(0, 12)}.` };
  return { ...base, code: 0, state: 'ok', message: `The copy matches its stamp (commit ${stamp.commit.slice(0, 12)}, ${base.files} files).` };
}

function describe(result) {
  const lines = [result.message];
  const list = (label, names) => { if (names && names.length) lines.push(`  ${label}: ${names.slice(0, 20).join(', ')}${names.length > 20 ? `, and ${names.length - 20} more` : ''}`); };
  list('changed', result.changed);
  list('missing', result.missing);
  if (result.extra && result.extra.length) lines.push(`  ${result.extra.length} file(s) are not in the stamp (an older copy's leftovers; nothing here deletes them)`);
  if (result.store_files) lines.push(`  WARNING: ${result.store_files} of them are the reader store's code (setup/transcript-reader/store/), which a node never holds. Remove that folder by hand.`);
  return lines.join('\n');
}

function main(argv) {
  const option = (name) => {
    const i = argv.indexOf(name);
    if (i >= 0 && !argv[i + 1]) throw new Error(`${name} needs a value.`);
    return i >= 0 ? argv[i + 1] : undefined;
  };
  const command = argv[0];
  try {
    if (command === 'pathspecs') { process.stdout.write(pathspecs().join('\n') + '\n'); return; }
    const root = option('--root') && path.resolve(option('--root'));
    if (command === 'write') {
      if (!root) throw new Error('--root is needed');
      const result = write({ root, commit: option('--commit') });
      process.stdout.write(`Stamped ${result.files} files at commit ${result.commit.slice(0, 12)} (tree ${result.tree_sha256.slice(0, 12)}).\n`);
      return;
    }
    if (command === 'verify') {
      if (!root) throw new Error('--root is needed');
      const result = verify({ root, expect: option('--expect') });
      process.stdout.write(argv.includes('--json') ? JSON.stringify(result) + '\n' : describe(result) + '\n');
      process.exitCode = result.code;
      return;
    }
    throw new Error('usage: stamp.js pathspecs | write --root <dir> --commit <sha> | verify --root <dir> [--expect <sha>] [--json]');
  } catch (error) { process.stderr.write(error.message + '\n'); process.exitCode = 2; }
}

if (require.main === module) main(process.argv.slice(2));

module.exports = { pathspecs, walk, treeHash, write, verify, describe, STAMP, ROOTS, LEFT_OUT, RUNTIME };
