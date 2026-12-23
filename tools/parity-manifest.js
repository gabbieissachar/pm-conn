'use strict';
// The label and control manifest of the web reader page (native reader parity, slice Q0; the planning notes).
// It reads the page's source and never runs it: the static markup from the header through the message bar in `prototype/template.html`, and the page's script with the
// shared scripts `build_prototype.fill_template` pastes into it. Run it from anywhere:
//
//   node tools/parity-manifest.js <repo root>            the manifest as JSON
//   node tools/parity-manifest.js <repo root> --swift    the same, as Tests/ConnReaderTests/ParityManifestData.swift
//
// One entry is { id, kind, text, title, aria, key, from, order }. `kind` is button, link, chip, key, placeholder, status or tooltip. `from` is the function that
// builds the control (`header`, `overlay` (between the header and the bar) and `dock` for the static markup). Words the page puts together at run time read `{…}`, and every wording a control can take is
// there, joined with ` | `. `order` is the place among the entries of the same `from`, in source order (CSS may draw them in another order: a known gap).
// A control, or a call that gives a function its words, that cannot be read is listed under `unreadable` with the short expression they come from.
// What the manifest cannot see: checklist.md, section 3.
// No hash of the page is written: a change to the page asks for a new manifest only when it changes a control, its words or one of those expressions.
const fs = require('fs');
const path = require('path');

const PAGE = 'setup/transcript-reader/prototype';
// The slots of template.html and the script each one is filled with. A slot this map does not know stops the run: the manifest would silently miss its controls.
const SLOTS = {
  LIVE: 'live.js', PINS: 'pins.js', DRAFTSTORE: 'draftstore.js', REPLYQUEUE: 'replyqueue.js', PICKER: 'picker.js', SESSIONCHIP: 'sessionchip.js', MACHINES: 'machines.js', MENTION: 'mention.js',
  ASKS: 'asks.js', SENDONCE: 'sendonce.js', UNDOSEND: 'undosend.js', ASKCARDS: 'askcards.js', ATTACH: 'attach.js', COMMENTKEY: 'commentkey.js', DOCBATCH: 'docbatch.js',
  HTMLSELECT: 'htmlselect.js', SELECTCOPY: 'selectcopy.js', MARKDOWN: 'markdown.js', STEPS: 'steps.js', APPLINES: 'applines.js', FIND: 'find.js', TASKTAGS: 'tasktags.js',
  DOCFILES: 'docfiles.js', ADDRESS: 'address.js', TURNWINDOW: 'turnwindow.js', SESSIONREFS: 'sessionrefs.js', FILEREFS: 'filerefs.js', KEYREFS: 'keyrefs.js',
  HOSTED: 'hosted.js',
};
// Vendored libraries draw no control of the page's own.
const SKIPPED_SLOTS = new Set(['MARKDOWN_IT', 'HIGHLIGHT']);
const HOLE = '{…}';

// ---------------------------------------------------------------- JavaScript tokens
const KEYWORDS_BEFORE_REGEX = new Set(['return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'else', 'do', 'await', 'yield', 'instanceof']);
const PUNCT = ['>>>=', '===', '!==', '**=', '...', '<<=', '>>=', '>>>', '&&=', '||=', '??=', '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--', '+=', '-=', '*=',
  '/=', '%=', '&=', '|=', '^=', '<<', '>>', '**'];
const ESCAPES = { n: '\n', t: '\t', r: '\r', b: '\b', f: '\f', v: '\v', 0: '\0' };

// Reads a quoted string or one chunk of a template literal from `i`; returns the cooked text and where it stopped.
function escape(src, i) {
  const c = src[i + 1];
  if (c === 'u') {
    const m = /^\\u(\{[0-9a-fA-F]+\}|[0-9a-fA-F]{4})/.exec(src.slice(i, i + 12));
    if (m) return [String.fromCodePoint(parseInt(m[1].replace(/[{}]/g, ''), 16)), i + m[0].length];
  }
  if (c === 'x') return [String.fromCharCode(parseInt(src.slice(i + 2, i + 4), 16)), i + 4];
  if (c === '\n') return ['', i + 2];
  return [c in ESCAPES ? ESCAPES[c] : c, i + 2];
}

function tokenize(src, from = 0, inTemplate = false) {
  const tokens = [];
  let i = from, depth = 0;
  const regexAllowed = () => {
    const p = tokens[tokens.length - 1];
    if (!p) return true;
    if (p.t === 'punct') return !(p.v === ')' || p.v === ']' || p.v === '}');
    if (p.t === 'id') return KEYWORDS_BEFORE_REGEX.has(p.v);
    return false;
  };
  while (i < src.length) {
    const c = src[i];
    if (/\s/.test(c)) { i++; continue; }
    if (c === '/' && src[i + 1] === '/') { while (i < src.length && src[i] !== '\n') i++; continue; }
    if (c === '/' && src[i + 1] === '*') { const end = src.indexOf('*/', i + 2); if (end < 0) throw new Error('unterminated comment'); i = end + 2; continue; }
    const start = i;
    if (c === '"' || c === "'") {
      let v = ''; i++;
      while (src[i] !== c) {
        if (i >= src.length || src[i] === '\n') throw new Error(`unterminated string: ${src.slice(start, start + 60)}`);
        if (src[i] === '\\') { const [ch, next] = escape(src, i); v += ch; i = next; } else v += src[i++];
      }
      tokens.push({ t: 'str', v, start, end: ++i });
      continue;
    }
    if (c === '`') {
      const parts = []; let v = ''; i++;
      while (src[i] !== '`') {
        if (i >= src.length) throw new Error(`unterminated template: ${src.slice(start, start + 60)}`);
        if (src[i] === '\\') { const [ch, next] = escape(src, i); v += ch; i = next; }
        else if (src[i] === '$' && src[i + 1] === '{') {
          const inner = tokenize(src, i + 2, true);
          parts.push(v, inner.tokens); v = ''; i = inner.end;
        } else v += src[i++];
      }
      parts.push(v);
      tokens.push({ t: 'tmpl', parts, start, end: ++i });
      continue;
    }
    if (c === '/' && regexAllowed()) {
      let cls = false; i++;
      while (cls || src[i] !== '/') {
        if (i >= src.length || src[i] === '\n') throw new Error(`unterminated regular expression: ${src.slice(start, start + 60)}`);
        if (src[i] === '\\') i++; else if (src[i] === '[') cls = true; else if (src[i] === ']') cls = false;
        i++;
      }
      i++;
      while (/[a-z]/.test(src[i] || '')) i++;
      tokens.push({ t: 'regex', v: src.slice(start, i), start, end: i });
      continue;
    }
    const word = /^[\p{L}_$#][\p{L}\p{N}_$]*/u.exec(src.slice(i, i + 80));
    if (word) { i += word[0].length; tokens.push({ t: 'id', v: word[0], start, end: i }); continue; }
    const num = /^\.?\d[\w.]*/.exec(src.slice(i, i + 40));
    if (num) { i += num[0].length; tokens.push({ t: 'num', v: num[0], start, end: i }); continue; }
    const v = PUNCT.find((p) => src.startsWith(p, i)) || c;
    if (inTemplate) {
      if (v === '{') depth++;
      if (v === '}') { if (depth === 0) return { tokens, end: i + 1 }; depth--; }
    }
    i += v.length;
    tokens.push({ t: 'punct', v, start, end: i });
  }
  if (inTemplate) throw new Error('unterminated template expression');
  return { tokens, end: i };
}

// ---------------------------------------------------------------- structure
const OPEN = { '(': ')', '[': ']', '{': '}' };
const is = (tk, v) => Boolean(tk) && tk.t === 'punct' && tk.v === v;
const isId = (tk, v) => Boolean(tk) && tk.t === 'id' && (v === undefined || tk.v === v);

function pairs(tokens) {
  const match = new Map(), stack = [];
  tokens.forEach((tk, i) => {
    if (tk.t !== 'punct') return;
    if (tk.v in OPEN) stack.push(i);
    else if (tk.v === ')' || tk.v === ']' || tk.v === '}') {
      const j = stack.pop();
      if (j === undefined || OPEN[tokens[j].v] !== tk.v) throw new Error('brackets do not match: the page script could not be read');
      match.set(j, i); match.set(i, j);
    }
  });
  if (stack.length) throw new Error('a bracket is left open: the page script could not be read');
  return match;
}

// The ranges of the top-level, comma separated items between `from` and `to` (both exclusive of the brackets around them).
function items(tokens, match, from, to) {
  const out = [];
  let start = from;
  for (let i = from; i < to; i++) {
    const tk = tokens[i];
    if (tk.t === 'punct' && tk.v in OPEN) i = match.get(i);
    else if (is(tk, ',')) { out.push([start, i]); start = i + 1; }
  }
  if (start < to) out.push([start, to]);
  return out;
}

// Where an expression that begins at `from` ends: the first `,` `;` or closing bracket at its own depth.
function expressionEnd(tokens, match, from) {
  let i = from;
  for (; i < tokens.length; i++) {
    const tk = tokens[i];
    if (tk.t !== 'punct') continue;
    if (tk.v in OPEN) i = match.get(i);
    else if (tk.v === ',' || tk.v === ';' || tk.v === ')' || tk.v === ']' || tk.v === '}') break;
  }
  return i;
}

// The named functions of one script: { name, params, open, close, body }. `open` to `close` is the body's token range.
function functions(tokens, match) {
  const out = [];
  const names = (a, b) => items(tokens, match, a, b).map(([s]) => (isId(tokens[s]) ? tokens[s].v : isId(tokens[s + 1]) && is(tokens[s], '...') ? tokens[s + 1].v : null));
  const body = (name, params, at) => {
    if (is(tokens[at], '{')) out.push({ name, params, open: at, close: match.get(at) });
    else out.push({ name, params, open: at - 1, close: expressionEnd(tokens, match, at) });
  };
  tokens.forEach((tk, i) => {
    if (isId(tk, 'function') && isId(tokens[i + 1]) && is(tokens[i + 2], '(')) {
      const close = match.get(i + 2);
      body(tokens[i + 1].v, names(i + 3, close), close + 1);
      return;
    }
    // name = (…) => …, name = x => …, name = function (…) {…}, name: (…) => …
    if (isId(tk) && (is(tokens[i + 1], '=') || is(tokens[i + 1], ':'))) {
      let j = i + 2;
      if (isId(tokens[j], 'async')) j++;
      if (isId(tokens[j], 'function')) {
        j++; if (isId(tokens[j])) j++;
        if (is(tokens[j], '(')) body(tk.v, names(j + 1, match.get(j)), match.get(j) + 1);
      } else if (is(tokens[j], '(') && is(tokens[match.get(j) + 1], '=>')) body(tk.v, names(j + 1, match.get(j)), match.get(j) + 2);
      else if (isId(tokens[j]) && is(tokens[j + 1], '=>')) body(tk.v, [tokens[j].v], j + 2);
      return;
    }
    // name(…) {…}: a method
    if (isId(tk) && is(tokens[i + 1], '(') && !['if', 'for', 'while', 'switch', 'catch', 'function'].includes(tk.v) && !isId(tokens[i - 1], 'function') && !is(tokens[i - 1], '.')) {
      const close = match.get(i + 1);
      if (is(tokens[close + 1], '{')) body(tk.v, names(i + 2, close), close + 1);
    }
  });
  return out;
}

// ---------------------------------------------------------------- words
const literal = (s) => s.replace(/\{…\}/g, '').trim() !== '';
const unique = (list) => [...new Set(list)];
const cross = (a, b) => unique(a.length > 1 && b.length > 1 && a.length * b.length > 12 ? [...a.map((x) => x + HOLE), ...b.map((y) => HOLE + y)] : a.flatMap((x) => b.map((y) => x + y)));
const number = (w) => /^\d+$/.test(w);
const squash = (s) => s.replace(/(\{…\})+/g, HOLE).replace(/\s+/g, ' ').trim();

// Every wording the expression can take. `env` holds what a helper's parameters were given at one call; `look(name, called)` reads a `const`, or what a function returns.
function words(tokens, match, from, to, env, look) {
  const part = (a, b) => words(tokens, match, a, b, env, look);
  if (from >= to) return [HOLE];
  if (is(tokens[from], '(') && match.get(from) === to - 1) return part(from + 1, to - 1);
  const top = (v) => { for (let i = from; i < to; i++) { if (tokens[i].t === 'punct' && tokens[i].v in OPEN) i = match.get(i); else if (is(tokens[i], v)) return i; } return -1; };
  const q = top('?');
  if (q >= 0) {
    let nested = 0;
    for (let i = q + 1; i < to; i++) {
      const tk = tokens[i];
      if (tk.t === 'punct' && tk.v in OPEN) i = match.get(i);
      else if (is(tk, '?')) nested++;
      else if (is(tk, ':')) {
        if (nested === 0) return unique([...part(q + 1, i), ...part(i + 1, to)]);
        nested--;
      }
    }
    return [HOLE];
  }
  for (const v of ['||', '??']) {
    const at = top(v);
    if (at >= 0) {
      const both = unique([...part(from, at), ...part(at + 1, to)]);
      const read = both.filter(literal);
      return read.length ? read : [HOLE];
    }
  }
  const plus = top('+');
  if (plus >= 0) {
    const [a, b] = [part(from, plus), part(plus + 1, to)];
    // `n + 1` is a sum, not two words side by side.
    const sum = [[a, b], [b, a]].some(([x, y]) => x.every(number) && y.every((w) => w === HOLE || number(w)));
    return sum ? [HOLE] : cross(a, b);
  }
  if (isId(tokens[from]) && is(tokens[from + 1], '(') && match.get(from + 1) === to - 1) return look(tokens[from].v, true) || [HOLE];
  if (to - from === 1) {
    const tk = tokens[from];
    if (tk.t === 'str') return [tk.v];
    if (tk.t === 'num') return [tk.v];
    if (tk.t === 'id') return env[tk.v] || look(tk.v, false) || [HOLE];
    if (tk.t === 'tmpl') {
      return tk.parts.reduce((acc, chunk, i) => {
        if (i % 2 === 0) return cross(acc, [chunk]);
        const inner = words(chunk, pairs(chunk), 0, chunk.length, env, look);
        return cross(acc, inner.every(literal) ? inner : [HOLE]);
      }, ['']);
    }
  }
  return [HOLE];
}

// ---------------------------------------------------------------- one script
const PROPS = { title: 'title', 'aria-label': 'aria', ariaLabel: 'aria', placeholder: 'placeholder', textContent: 'text', innerText: 'text' };

function readScript(src, file, found, script) {
  const { tokens } = tokenize(src);
  const match = pairs(tokens);
  const fns = functions(tokens, match);
  const inside = (i) => fns.filter((f) => f.open < i && i < f.close).sort((a, b) => (a.close - a.open) - (b.close - b.open));
  const fromOf = (i) => (inside(i)[0] ? inside(i)[0].name : file);
  // Put together from the tokens, so a comment is not part of it.
  const code = (a, b) => squash(tokens.slice(a, b).map((tk, n) => (n && tk.start > tokens[a + n - 1].end ? ' ' : '') + src.slice(tk.start, tk.end)).join('')).slice(0, 80);

  // Names resolve the way the script resolves them, so two functions' own `btn` stay two buttons: `block` is the innermost `{` around each token.
  const block = [], declared = new Set(), values = new Map();
  const braces = [-1];
  tokens.forEach((tk, i) => {
    if (is(tk, '}')) braces.pop();
    block[i] = braces[braces.length - 1];
    if (is(tk, '{')) braces.push(i);
  });
  tokens.forEach((tk, i) => {
    if (!(isId(tk, 'const') || isId(tk, 'let') || isId(tk, 'var'))) return;
    for (let j = i + 1; isId(tokens[j]); j++) {
      const name = `${block[i]}:${tokens[j].v}`, end = expressionEnd(tokens, match, j + 1);
      declared.add(name);
      if (is(tokens[j + 1], '=')) values.set(name, { range: [j + 2, end], fixed: tk.v === 'const' });
      j = end;
      if (!is(tokens[j], ',')) break;
    }
  });
  fns.forEach((f) => f.params.forEach((p) => { if (p) declared.add(`${f.open}:${p}`); }));
  const keyOf = (i, name) => {
    for (let b = block[i]; b >= 0; b = block[b]) if (declared.has(`${b}:${name}`)) return `${b}:${name}`;
    return `-1:${name}`;
  };
  // The function a name means at token i: the one declared in the nearest block around it.
  const fnAt = (i, name) => {
    for (let b = block[i]; ; b = block[b]) {
      const f = fns.find((x) => x.name === name && block[x.open] === b);
      if (f || b < 0) return f;
    }
  };

  // The words of the expression from a to b, its names read where it stands.
  const read = (a, b, env = {}) => words(tokens, match, a, b, env, (name, called) => {
    if (called) {
      const f = fnAt(a, name);
      if (!f) return null;
      const braces = is(tokens[f.open], '{');
      if (braces && !isId(tokens[f.open + 1], 'return')) return null;
      const from = f.open + (braces ? 2 : 1);
      return once(from, braces ? expressionEnd(tokens, match, from) : f.close, Object.fromEntries(f.params.filter(Boolean).map((p) => [p, [HOLE]])));
    }
    const value = values.get(keyOf(a, name));
    return value && value.fixed && !fns.some((f) => f.name === name && f.open >= value.range[0] - 1 && f.close <= value.range[1]) ? once(...value.range) : null;
  });
  const reading = new Set();
  const once = (a, b, env) => {
    if (reading.has(a)) return null;
    reading.add(a);
    const said = read(a, b, env);
    reading.delete(a);
    return said.some((w) => literal(w) && !number(w)) ? said : null;
  };

  // document.getElementById("x"), also through a name it was given to, is the static element x.
  const elements = new Map();
  tokens.forEach((tk, i) => {
    if (isId(tk, 'getElementById') && is(tokens[i + 1], '(') && tokens[i + 2] && tokens[i + 2].t === 'str' && is(tokens[i + 3], ')') && is(tokens[i - 1], '.')) {
      if (is(tokens[i - 3], '=') && isId(tokens[i - 4])) elements.set(keyOf(i, tokens[i - 4].v), tokens[i + 2].v);
    }
  });

  // The page's own accessors (`const dock = id => document.getElementById("dock-" + id)`): `dock("send")` is the static element dock-send.
  const accessors = new Map();
  tokens.forEach((tk, i) => {
    if (!(isId(tk, 'getElementById') && is(tokens[i + 1], '(') && tokens[i + 2] && tokens[i + 2].t === 'str' && is(tokens[i + 3], '+'))) return;
    if (is(tokens[i - 3], '=>') && isId(tokens[i - 4]) && is(tokens[i - 5], '=') && isId(tokens[i - 6])) accessors.set(tokens[i - 6].v, tokens[i + 2].v);
  });
  // The element an accessor call names, when the tokens from a to b are one: `dock("send")`.
  const accessed = (a, b) => (b - a === 4 && isId(tokens[a]) && accessors.has(tokens[a].v) && is(tokens[a + 1], '(') && tokens[a + 2].t === 'str' && is(tokens[a + 3], ')')
    ? accessors.get(tokens[a].v) + tokens[a + 2].v : null);
  tokens.forEach((tk, i) => {
    const id = accessed(i, i + 4);
    if (id && is(tokens[i - 1], '=') && isId(tokens[i - 2])) elements.set(keyOf(i, tokens[i - 2].v), id);
  });

  const controls = new Map();  // a name's key -> the entry a later `.title =` or `.textContent =` belongs to
  const entry = (kind, from, at, fields = {}) => { const e = { kind, from, file, script, at, text: [], title: [], aria: [], placeholder: [], key: '', ...fields }; found.push(e); return e; };
  const add = (e, field, list) => { e[field] = unique([...e[field], ...list.map(squash).filter(literal)]); };

  // The helpers: a named function that puts one of its parameters on the page, as a new element's words or in a later write. Its calls are read for the words.
  const makers = [], sheets = new Set();  // `sheets`: the names a style or script element is kept under, whose text is not the page's words
  const mentioned = (fn, a, b) => [...fn.params.keys()].filter((n) => fn.params[n] && tokens.slice(a, b).some((t) => isId(t, fn.params[n]) || (t.t === 'tmpl' && t.parts.some((part, k) => k % 2 && part.some((x) => isId(x, fn.params[n]))))));
  const carried = (fn, a, b) => read(a, b, Object.fromEntries(fn.params.filter(Boolean).map((p) => [p, ['\u0001']]))).some((w) => w.includes('\u0001'));
  const maker = (fn, at, kind, field, expr, control = false, variable = null) => makers.push({ fn, at, kind, field, expr, control, key: variable && keyOf(at, variable), uses: mentioned(fn, ...expr), writes: [] });
  const factories = new Set(['$', ...fns.filter((f) => f.params[0] === 'tag' && tokens.slice(f.open, f.close).some((t) => isId(t, 'createElement'))).map((f) => f.name)]);
  tokens.forEach((tk, i) => {
    const made = isId(tk, 'createElement') && is(tokens[i - 1], '.');
    if (!(made || (tk.t === 'id' && factories.has(tk.v) && !is(tokens[i - 1], '.') && !isId(tokens[i - 1], 'function'))) || !is(tokens[i + 1], '(')) return;
    const args = items(tokens, match, i + 2, match.get(i + 1));
    if (args.length < 1) return;
    const tag = read(...args[0])[0];
    // A bare element gets its words and class later; only one that is a control is an entry of its own.
    const before = made ? i - 2 : i;  // past `document.`
    const variable = is(tokens[before - 1], '=') && isId(tokens[before - 2]) ? tokens[before - 2].v : null;
    if (tag === 'style' || tag === 'script') { if (variable) sheets.add(keyOf(i, variable)); return; }
    if (made && !(tag in CONTROL_TAGS)) return;
    const cls = args[1] ? read(...args[1]).join(' ') : '';
    const kind = CONTROL_TAGS[tag] || (/(^|\s)chip(\s|$)/.test(cls) ? 'chip' : 'status');
    const control = tag in CONTROL_TAGS;
    const text = args[2] ? read(...args[2]) : [];
    const fn = inside(i)[0];
    if (fn && args[2] && (control ? mentioned(fn, ...args[2]).length : carried(fn, ...args[2]))) {
      maker(fn, i, kind, 'text', args[2], control, variable);
      return;
    }
    if (!control && !variable && !text.some(literal)) return;  // a box or a run of the conversation's own words, not a label
    const e = entry(kind, fromOf(i), tokens[i].start, { control });
    add(e, 'text', text);
    if (!text.some(literal)) { if (args[2]) { e.source = code(...args[2]); e.unread = control; } else if (control) e.source = variable || tag; }
    if (variable) controls.set(keyOf(i, variable), e);
  });
  // A control handed to another function of the script (`paintPinButton(btn)`): the words that function gives its parameter are the control's.
  tokens.forEach((tk, i) => {
    if (!(tk.t === 'id' && is(tokens[i + 1], '(')) || isId(tokens[i - 1], 'function') || is(tokens[i - 1], '.')) return;
    const painter = fns.find((f) => f.name === tk.v);
    if (!painter) return;
    items(tokens, match, i + 2, match.get(i + 1)).forEach(([a, b], n) => {
      if (b - a !== 1 || !isId(tokens[a]) || !painter.params[n]) return;
      const e = controls.get(keyOf(i, tokens[a].v));
      if (e) controls.set(`${painter.open}:${painter.params[n]}`, e);
    });
  });

  // A control kept under a property (`{ key, button: btn }`, later `mark.button.textContent`).
  const members = new Map();
  tokens.forEach((tk, i) => {
    if (!(tk.t === 'id' && is(tokens[i + 1], ':') && isId(tokens[i + 2]) && (is(tokens[i + 3], ',') || is(tokens[i + 3], '}')))) return;
    const e = controls.get(keyOf(i, tokens[i + 2].v));
    if (e && e.control) members.set(tk.v, e);
  });
  // Text a script appends as a bare node (`createTextNode("Remember on this device")`).
  tokens.forEach((tk, i) => {
    if (!(isId(tk, 'createTextNode') && is(tokens[i + 1], '('))) return;
    const fn = inside(i)[0];
    if (fn && carried(fn, i + 2, match.get(i + 1))) return maker(fn, i, 'status', 'text', [i + 2, match.get(i + 1)]);
    const said = read(i + 2, match.get(i + 1));
    if (said.some(literal)) add(entry('status', fromOf(i), tokens[i].start), 'text', said);
  });

  // A control written as HTML in a string (`codeBox` in markdown.js).
  tokens.forEach((tk, i) => {
    const html = tk.t === 'str' ? tk.v : tk.t === 'tmpl' ? tk.parts.filter((p, n) => n % 2 === 0).join(HOLE) : '';
    if (/<(button|a|input|textarea|select)[\s>]/.test(html)) readMarkup(html, fromOf(i), found, file, { script, at: tk.start });
  });

  // Words given to a control after it was made, and words given to an element of the static markup.
  const give = (i, target, prop, a, b) => {
    const field = PROPS[prop];
    const name = target && (/^[#.]/.test(target) ? target : keyOf(i, target));
    if (!field || sheets.has(name)) return;
    const built = name && makers.find((h) => h.key === name && h.fn.open < i && i < h.fn.close);
    if (built) return built.writes.push([field, a, b]);
    const kind = field === 'text' ? 'status' : field === 'placeholder' ? 'placeholder' : 'tooltip';
    const said = read(a, b);
    const fn = inside(i)[0];
    // Not the factories and the `dom` writers: their calls are read where they stand.
    if (fn && !factories.has(fn.name) && !isId(tokens[block[fn.open] - 2], 'dom') && !said.some(literal) && carried(fn, a, b)) return maker(fn, i, kind, field, [a, b]);
    let e = name ? controls.get(name) || (name.startsWith('.') ? members.get(name.slice(1)) : null) : null;
    if (!e) {
      const element = elements.get(name);
      if (!said.some(literal)) return;
      e = entry(kind, fromOf(i), tokens[i].start, element ? { element } : {});
      if (name) controls.set(name, e);
    }
    add(e, field, said);
  };
  // What the expression that ends before token `end` names: a variable, `.property` of an object, or an element by id.
  const targetAt = (end) => {
    const id = accessed(end - 4, end) || (is(tokens[end - 1], ')') && isId(tokens[match.get(end - 1) - 1], 'getElementById') && match.get(end - 1) === end - 3 ? tokens[end - 2].v : null);
    if (id) { elements.set(`#${id}`, id); return `#${id}`; }
    if (!isId(tokens[end - 1])) return null;
    const name = tokens[end - 1].v;
    return is(tokens[end - 2], '.') && members.has(name) ? `.${name}` : name;
  };
  tokens.forEach((tk, i) => {
    // x.title = …, x.textContent = …
    if (tk.t === 'id' && tk.v in PROPS && is(tokens[i - 1], '.') && is(tokens[i + 1], '=')) {
      give(i, targetAt(i - 1), tk.v, i + 2, expressionEnd(tokens, match, i + 2));
    }
    // dom.text(x, …), dom.attr(x, "title", …), dom.prop(x, "placeholder", …), x.setAttribute("aria-label", …)
    const domCall = isId(tk, 'dom') && is(tokens[i + 1], '.') && isId(tokens[i + 2]) && is(tokens[i + 3], '(');
    if (domCall) {
      const args = items(tokens, match, i + 4, match.get(i + 3));
      const target = args[0] ? targetAt(args[0][1]) : null;
      if (tokens[i + 2].v === 'text' && args[1]) give(i, target, 'textContent', ...args[1]);
      if ((tokens[i + 2].v === 'attr' || tokens[i + 2].v === 'prop') && args[2] && tokens[args[1][0]].t === 'str') give(i, target, tokens[args[1][0]].v, ...args[2]);
    }
    if (isId(tk, 'setAttribute') && is(tokens[i - 1], '.') && is(tokens[i + 1], '(')) {
      const args = items(tokens, match, i + 2, match.get(i + 1));
      if (args[1] && tokens[args[0][0]].t === 'str') give(i, targetAt(i - 1), tokens[args[0][0]].v, ...args[1]);
    }
  });

  // One entry for one call, with the helper's own later `.title =`, `.textContent =` and the like.
  const build = (h, from, at, env, more) => {
    const e = entry(h.kind, from, at, { control: h.control, ...more });
    add(e, h.field, read(...h.expr, env));
    h.writes.forEach(([field, a, b]) => add(e, field, read(a, b, env)));
  };
  for (const h of makers) {
    let built = false;
    tokens.forEach((tk, i) => {
      if (!(isId(tk, h.fn.name) && is(tokens[i + 1], '(')) || isId(tokens[i - 1], 'function') || is(tokens[i - 1], '.')) return;
      if (fnAt(i, h.fn.name) !== h.fn || (h.fn.open < i && i < h.fn.close)) return;
      const given = items(tokens, match, i + 2, match.get(i + 1));
      const env = {};
      h.fn.params.forEach((p, n) => { if (p && given[n]) env[p] = read(...given[n]); });
      const worded = read(...h.expr, env).some(literal);
      const arg = given[h.uses.find((n) => given[n])];
      if (!worded && (!arg || tokens[arg[0]].v === '')) return;  // a call that gives these words nothing
      build(h, fromOf(i), tokens[i].start, env, worded ? {} : { unread: true, source: code(...arg) });
      built = true;
    });
    if (!built) build(h, h.fn.name, tokens[h.at].start, {}, { unread: true, source: code(...h.expr) });
  }

  // The keys: e.key === "x", and key === "x" where the script lowercased e.key into `key`.
  // The blocks around a token, innermost first.
  const blocks = (i) => { const out = []; for (let b = block[i]; b >= 0; b = block[b]) out.push(b); return out; };
  const has = (a, b, ...names) => { for (let j = a; j < b; j++) if (isId(tokens[j]) && names.includes(tokens[j].v)) return true; return false; };
  const lowered = (i) => blocks(i).some((b) => { for (let j = b; j < match.get(b); j++) if (block[j] === b && isId(tokens[j], 'key') && is(tokens[j + 1], '=') && isId(tokens[j + 4], 'key') && isId(tokens[j + 6], 'toLowerCase')) return true; return false; });
  // The element a handler listens on, for a key read outside any named function: `sq("input")` is sq-input. The page and the window are the script.
  const listener = (i) => {
    for (let open = i; open >= 0; open--) {
      if (!(is(tokens[open], '(') && match.get(open) > i && isId(tokens[open - 1], 'addEventListener') && is(tokens[open - 2], '.'))) continue;
      let j = open - 3;
      if (is(tokens[j], ')')) {
        const args = match.get(j);
        const said = tokens.slice(args + 1, j).filter((t) => t.t === 'str').map((t) => t.v);
        const callee = tokens[args - 1].v;
        return [callee === 'getElementById' ? null : callee, ...said].filter(Boolean).join('-');
      }
      return ['document', 'window'].includes(tokens[j].v) ? null : tokens[j].v;
    }
    return null;
  };
  // The condition of the `if` the token stands in: the outermost bracket around it that follows `if`.
  const condition = (i) => {
    let found = null;
    for (let open = i - 1; open >= 0; open--) {
      if (is(tokens[open], ')')) { open = match.get(open); continue; }
      if (is(tokens[open], '{') || is(tokens[open], ';')) break;
      if (is(tokens[open], '(') && isId(tokens[open - 1], 'if')) found = open;
    }
    return found;
  };
  const said = (a, b, name) => {  // the modifier is asked for, not refused (`!e.shiftKey`)
    for (let j = a; j < b; j++) {
      if (!isId(tokens[j], name)) continue;
      let k = j - 3;  // past `e.`
      while (is(tokens[k], '(')) k--;
      if (!is(tokens[k], '!')) return true;
    }
    return false;
  };
  // A handler that returns unless Cmd or Ctrl is down: `if (!(e.metaKey || e.ctrlKey) …) return;` in a block around the key.
  const guarded = (i) => blocks(i).some((b) => {
    for (let j = b + 1; j < i; j++) if (is(tokens[j], '!') && is(tokens[j + 1], '(') && block[j] === b && has(j + 1, match.get(j + 1), 'metaKey')) return true;
    return false;
  });
  const listed = new Set();
  tokens.forEach((tk, i) => {
    if (!(isId(tk, 'key') && is(tokens[i + 1], '===') && tokens[i + 2] && tokens[i + 2].t === 'str')) return;
    const onEvent = is(tokens[i - 1], '.') && ['e', 'ev', 'event'].includes(tokens[i - 2] && tokens[i - 2].v);
    if (!onEvent && !(!is(tokens[i - 1], '.') && lowered(i))) return;
    const from = inside(i)[0] ? fromOf(i) : listener(i) || file;
    const literalKey = tokens[i + 2].v;
    const open = condition(i);
    // `e.key === "n" ? "next" : "prev"` after a condition that already asked for the key is a choice between keys, not a key of its own.
    if (open === null && listed.has(`${from} ${literalKey}`)) return;
    listed.add(`${from} ${literalKey}`);
    // Outside an `if` (`const pressed = e => e.key === "Enter" && e.metaKey`) the modifiers follow in the same expression.
    const [a, b] = open === null ? [i, expressionEnd(tokens, match, i)] : [open + 1, match.get(open)];
    const named = literalKey === ' ' ? 'Space' : literalKey;
    const command = said(a, b, 'metaKey') ? 'Cmd+' : said(a, b, 'ctrlKey') ? (guarded(i) ? 'Cmd+' : 'Ctrl+') : guarded(i) ? 'Cmd+' : '';
    const emit = (combo) => entry('key', from, tokens[i].start, { key: combo, text: [combo] });
    emit(`${command}${said(a, b, 'shiftKey') ? 'Shift+' : ''}${named}`);
    // What the branch does with Shift is a second key: Enter and Shift+Enter in the search box.
    if (open !== null && !has(a, b, 'shiftKey')) {
      const body = match.get(open) + 1;
      const end = is(tokens[body], '{') ? match.get(body) : expressionEnd(tokens, match, body);
      if (has(body, end, 'shiftKey')) emit(`${command}Shift+${named}`);
    }
  });
}

// ---------------------------------------------------------------- the static markup
const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
const decode = (s) => s.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (all, e) => (e[0] === '#' ? String.fromCodePoint(parseInt(e[1] === 'x' ? e.slice(2) : e.slice(1), e[1] === 'x' ? 16 : 10)) : ENTITIES[e] || all));
const VOID = new Set(['input', 'br', 'img', 'meta', 'link', 'hr']);
const CONTROL_TAGS = { button: 'button', a: 'link', input: 'placeholder', textarea: 'placeholder', select: 'button' };

function parseMarkup(html) {
  const root = { tag: '', attrs: {}, children: [] };
  const stack = [root];
  const re = /<!--[\s\S]*?-->|<\/([a-zA-Z0-9]+)\s*>|<([a-zA-Z0-9]+)((?:\s+[^\s=/>]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))?)*)\s*(\/?)>|([^<]+)/g;
  let m;
  while ((m = re.exec(html))) {
    const [, close, open, attrs, selfClosed, text] = m;
    const parent = stack[stack.length - 1];
    if (text !== undefined) parent.children.push(decode(text));
    else if (close) { const at = stack.map((n) => n.tag).lastIndexOf(close); if (at > 0) stack.length = at; }
    else if (open) {
      const node = { tag: open, attrs: {}, children: [], at: m.index };
      for (const a of attrs.matchAll(/([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g)) node.attrs[a[1]] = decode(a[2] ?? a[3] ?? a[4] ?? '');
      parent.children.push(node);
      if (!selfClosed && !VOID.has(open)) stack.push(node);
    }
  }
  return root;
}

const textOf = (node) => (typeof node === 'string' ? node : node.tag === 'svg' ? '' : node.children.map(textOf).join(''));

function readMarkup(html, from, found, file = 'template.html', place = null) {
  const walk = (node) => {
    if (typeof node === 'string' || node.tag === 'svg') return;
    const a = node.attrs;
    const kind = CONTROL_TAGS[node.tag];
    const own = squash(node.children.filter((c) => typeof c === 'string').join(' '));
    const take = kind || a.title || a['aria-label'] || own;
    if (take && node.tag) {
      const e = { kind: kind || (own ? 'status' : 'tooltip'), from, file, script: place ? place.script : 0, at: place ? place.at + node.at / (html.length + 1) : node.at, text: [], title: [], aria: [], placeholder: [], key: '', control: Boolean(kind), element: a.id || null };
      const label = kind ? squash(textOf(node)) : own;
      if (label && node.tag !== 'select' && node.tag !== 'textarea') e.text = [label];
      if (a.title) e.title = [a.title];
      if (a['aria-label']) e.aria = [a['aria-label']];
      if (a.placeholder) e.placeholder = [a.placeholder];
      e.written = [...e.text, ...e.aria, ...e.title, ...e.placeholder].find(literal) || a.id || '';
      if (e.text.length || e.title.length || e.aria.length || e.placeholder.length || kind) found.push(e);
    }
    if (!kind) node.children.forEach(walk);
  };
  walk(parseMarkup(html));
}

// ---------------------------------------------------------------- the manifest
const slug = (s) => s.replace(/↑/g, ' up ').replace(/↓/g, ' down ').replace(/→/g, ' go ').replace(/\//g, ' slash ').replace(/✕/g, ' close ').replace(/\{…\}/g, ' ').toLowerCase()
  .normalize('NFKD').replace(/[^a-z0-9+]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 48).replace(/-+$/, '');
const KEY_HINT = /\(([a-z/]|[^()]*(?:Enter|Esc|Cmd|Ctrl|Shift)[^()]*)\)\s*$/;

function between(text, start, end) {
  const a = text.indexOf(start);
  const b = text.indexOf(end, a);
  if (a < 0 || b < 0) throw new Error(`the page changed: ${start} not found`);
  return text.slice(a, b);
}

function manifest(root) {
  const read = (name) => fs.readFileSync(path.join(root, PAGE, name), 'utf8');
  const template = read('template.html');
  const slots = [...template.matchAll(/\/\*__([A-Z_]+)__\*\//g)].map((m) => m[1]);
  const files = [];
  for (const slot of slots) {
    if (SKIPPED_SLOTS.has(slot)) continue;
    if (!SLOTS[slot]) throw new Error(`the page changed: template.html has a script slot __${slot}__ this manifest does not know (tools/parity-manifest.js, SLOTS)`);
    files.push(SLOTS[slot]);
  }
  const found = [];
  readMarkup(between(template, '<header class="bar"', '</header>'), 'header', found);
  readMarkup(between(template, '</header>', '<div class="dock" id="dock"'), 'overlay', found);
  readMarkup(between(template, '<div class="dock" id="dock"', '<script id="payload"'), 'dock', found);
  const scripts = [...template.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((m) => m[1]);
  if (!scripts.length) throw new Error('the page changed: template.html has no script');
  let script = 0;  // the scripts in the order they are read: `order` follows it, then the place in the script
  scripts.forEach((s) => readScript(s, 'page', found, ++script));
  files.forEach((name) => readScript(read(name), name.replace(/\.js$/, ''), found, ++script));

  // Words the script gives a static element are that element's words too.
  const byElement = new Map(found.filter((e) => e.file === 'template.html' && e.element && ['header', 'overlay', 'dock'].includes(e.from)).map((e) => [e.element, e]));
  const kept = found.filter((e) => {
    const home = e.element && byElement.get(e.element);
    if (!home || home === e) return true;
    for (const field of ['text', 'title', 'aria', 'placeholder']) home[field] = unique([...home[field], ...e[field]]);
    return false;
  });

  const controls = [], unreadable = [], ids = new Map(), order = new Map(), seenKeys = new Set();
  // Found by what builds them (factories, then helpers, strings, later words, keys): numbered in the order the source writes them.
  for (const e of kept.sort((a, b) => a.script - b.script || a.at - b.at)) {
    const join = (list) => list.join(' | ');
    if (e.kind === 'key') {
      if (seenKeys.has(`${e.from} ${e.key}`)) continue;
      seenKeys.add(`${e.from} ${e.key}`);
    }
    // A button whose words are only a placeholder has its label elsewhere (an icon, or words set from data).
    // A static element is named by what the markup itself says (else its id), so words the script adds later never rename it.
    const label = e.written || [e.text, e.aria, e.title, e.placeholder].map((l) => l.find(literal)).find(Boolean);
    const worded = [e.text, e.aria, e.title, e.placeholder].some((l) => l.some(literal));
    if (e.unread || (e.control && !(label && worded))) unreadable.push({ from: e.from, kind: e.kind, code: e.source || (e.element ? `#${e.element}` : '') });
    // A line of status that is only a mark or a count ("▶", "+{…}") says nothing a native list could hold. A button keeps any mark.
    if (!e.control && e.kind !== 'key' && ![...e.text, ...e.aria, ...e.title, ...e.placeholder].some((w) => /\p{L}{2}/u.test(w.replace(/\{…\}/g, ' ')))) continue;
    if (!label || !worded) continue;
    let base = `${e.from}.${slug(label) || e.kind}`;
    if (ids.has(base)) {
      const own = slug([...e.title, ...e.aria].find(literal) || '');
      if (own && own !== slug(label) && !ids.has(`${base}.${own}`)) base = `${base}.${own}`;
    }
    const n = (ids.get(base) || 0) + 1;
    ids.set(base, n);
    order.set(e.from, (order.get(e.from) || 0) + 1);
    const hint = e.title.map((t) => KEY_HINT.exec(t)).find(Boolean);
    const out = { id: n === 1 ? base : `${base}.${n}`, kind: e.kind, text: join(e.text), title: join(e.title), aria: join(e.aria), key: e.key || (hint ? hint[1] : ''), from: e.from, order: order.get(e.from) };
    if (e.placeholder.length) { out.kind = 'placeholder'; out.text = join(unique([...e.placeholder, ...e.text])); }
    controls.push(out);
  }
  return { controls, unreadable };
}

const json = (m) => `{"controls":[\n${m.controls.map((c) => JSON.stringify(c)).join(',\n')}\n],"unreadable":[\n${m.unreadable.map((u) => JSON.stringify(u)).join(',\n')}\n]}\n`;

const swift = (m) => `// The web reader page's label and control manifest (native reader parity, slice Q0): every control the page builds or draws, with its words, tooltip, key and the
// function that builds it. \`ParityManifestTests\` compares it with \`ParityWords\` and \`docs/parity-exceptions.md\`.
// Generated by \`tools/parity-manifest.js\`; do not edit. Regenerate when the page changes (\`tools/parity-manifest.test.js\` fails until you do):
//   node tools/parity-manifest.js "$(git rev-parse --show-toplevel)" --swift > Tests/ConnReaderTests/ParityManifestData.swift
enum ParityManifestData {
    static let json = #"""
${json(m)}"""#
}
`;

module.exports = { manifest, json, swift, tokenize, SLOTS, PAGE };

if (require.main === module) {
  const root = process.argv[2];
  if (!root) { process.stderr.write('usage: node tools/parity-manifest.js <repo root> [--swift]\n'); process.exit(2); }
  const m = manifest(root);
  process.stdout.write(process.argv.includes('--swift') ? swift(m) : json(m));
}
