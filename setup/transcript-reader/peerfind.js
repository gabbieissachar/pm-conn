'use strict';

// What a node answers when a linked machine asks it to search its own conversations (peerlane.js do/find; README "Send and files across machines"). The matching is the page's own
// (prototype/find.js over markdown.js and steps.js), run in a sandbox as find.test.js runs it, so a match here is a match on the page that asked. Only the words around each match leave
// this machine, never a conversation. It is bounded for a machine that is shared: the raw file is filtered first, one conversation is held at a time, and a search that reaches its limits
// stops and says how far it got.

const fs = require('fs');
const path = require('path');
const vm = require('vm');

const MAX_QUERY = 200;
const MAX_HITS = 100;           // one answer (peershape.js holds the asker to the same)
const MAX_HITS_EACH = 20;       // of one conversation, so one long conversation does not fill the answer
const BUDGET_MS = 6000;
const MAX_OBJECT_BYTES = 40 * 1024 * 1024;
const ASKER_RE = /^[0-9a-z]{1,32}$/;
const MAX_ASKERS = 32;
const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

let matcher = null;
function load() {
  if (matcher) return matcher;
  const sandbox = {};
  vm.createContext(sandbox);
  const source = (file) => fs.readFileSync(path.join(__dirname, 'prototype', file), 'utf8');
  for (const file of ['vendor/markdown-it.min.js', 'markdown.js', 'steps.js']) vm.runInContext(source(file), sandbox);
  matcher = vm.runInContext(source('find.js') + '\nfinder;', sandbox);
  return matcher;
}

const refuse = (message) => Object.assign(new Error(message), { status: 400, code: 'bad_request' });

// Whether a conversation's file can hold a match: every run of letters and digits of every word is somewhere in it. The markers markdown takes out of the middle of a word are taken out first.
function mayHold(text, runs) {
  if (!runs.length) return true;
  const low = text.replace(/[*`~]/g, '').toLowerCase();
  return runs.every((run) => low.includes(run));
}

// create({ outDir, now, budgetMs }) -> { search({ q, who }) -> { searched, total, partial, more, hits } }
//   searched, total   the conversations looked at, of those this node lists; partial: not every one was
//   more              there are matches the answer does not hold
function create({ outDir, now = Date.now, budgetMs = BUDGET_MS } = {}) {
  const liveDir = path.join(outDir, 'live');
  // A newer search stops the one before it from the same page (the person has typed on), and no other page's or machine's.
  const latest = new Map();
  let asks = 0;

  function listed() {
    let index;
    try { index = JSON.parse(fs.readFileSync(path.join(liveDir, 'index.json'), 'utf8')); } catch { return []; }
    const all = index && Array.isArray(index.conversations) ? index.conversations : [];
    return all.filter((c) => c && typeof c.id === 'string' && SESSION_ID_RE.test(c.id)).sort((a, b) => (b.order || 0) - (a.order || 0));
  }

  async function search(body = {}) {
    const finder = load();
    for (const key of Object.keys(body)) if (!['q', 'who', 'asker'].includes(key)) throw refuse('Unknown field.');
    const { q, who = 'any', asker = '' } = body;
    if (typeof asker !== 'string' || (asker && !ASKER_RE.test(asker))) throw refuse('Invalid asker.');
    if (typeof q !== 'string' || q.length > MAX_QUERY) throw refuse('Invalid search.');
    if (!finder.filters.includes(who)) throw refuse('Invalid filter.');
    const { terms, ok } = finder.parse(q);
    if (!ok) throw refuse('Type at least two characters.');
    const runs = terms.flatMap((term) => term.match(/[a-z0-9]{2,}/g) || []);
    const mine = ++asks;
    latest.delete(asker);
    latest.set(asker, mine);
    if (latest.size > MAX_ASKERS) latest.delete(latest.keys().next().value);
    const conversations = listed();
    const started = now();
    const hits = [];
    let searched = 0, more = false;
    for (const conv of conversations) {
      // The first conversation is always looked at, so that a slow machine still answers with something.
      if (latest.get(asker) > mine || hits.length >= MAX_HITS || (searched && now() - started > budgetMs)) break;
      let object;
      try {
        const file = path.join(liveDir, 's', conv.id + '.json');
        if ((await fs.promises.stat(file)).size > MAX_OBJECT_BYTES) continue;
        const text = await fs.promises.readFile(file, 'utf8');
        searched += 1;
        if (!mayHold(text, runs)) continue;
        object = JSON.parse(text);
      } catch { continue; }   // gone or half written: counted as not looked at
      if (!object || !Array.isArray(object.exchanges)) continue;
      let found = [];
      try { found = finder.search([{ id: conv.id, exchanges: object.exchanges }], terms, who, 'all'); } catch { /* a conversation the matcher cannot read has no match */ }
      const room = Math.min(MAX_HITS_EACH, MAX_HITS - hits.length);
      if (found.length > room) more = true;
      for (const hit of found.slice(0, room)) {
        const field = hit.field, snippet = finder.snippet(field, terms);
        hits.push({
          conv: conv.id, key: hit.key, who: field.who, label: String(field.label || ''), at: typeof field.at === 'number' ? field.at : null, needs: Boolean(field.needs), folded: Boolean(field.folded),
          count: hit.count, pieces: Array.from(snippet.pieces, (piece) => ({ text: piece.text, hit: piece.hit })), before: snippet.cut.before, after: snippet.cut.after,
        });
      }
      finder.reset();   // nothing of a conversation is kept once it is searched
    }
    return { searched, total: conversations.length, partial: searched < conversations.length, more, hits };
  }

  return { search };
}

module.exports = { create, MAX_HITS, MAX_HITS_EACH };
