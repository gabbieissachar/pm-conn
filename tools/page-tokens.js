'use strict';
// Reads the reader page's design tokens from setup/transcript-reader/prototype/template.html and prints them as JSON: the colours of
// the light `:root` block and its dark twin, the type sizes the page sets for the parts the native reader draws, the column and
// reading widths, and the date format (the page's own `fmtWhen`, run in a sandbox on a fixed instant). The native reader holds
// its tokens to this output (Tests/ConnReaderTests/PageTokensTests.swift reads tools/page-tokens.json).
//   node tools/page-tokens.js            print the manifest
//   node tools/page-tokens.js --write    write tools/page-tokens.json
//   node tools/page-tokens.js --check    exit 1 and say what differs when tools/page-tokens.json is not what the page gives
// A rule or variable this reads that the page no longer has is an error that names it: the page changed and the native side must be looked at.
// It reads the page, writes only with --write, and opens no network and no other file.
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const TEMPLATE = 'setup/transcript-reader/prototype/template.html';
const MANIFEST = 'tools/page-tokens.json';
const ROOT_PX = 16;  // the page's root font size: `html, body { font: 16px/1.5 }`, so 1rem is 16 px, and a CSS px is a point in the native reader
const INSTANT = 1796000000;  // 2026-11-30 00:53:20 UTC: the instant the date example is made for

/** The text between the brace that opens at `open` and its match. */
function block(text, open) {
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if (text[i] === '{') depth++;
    else if (text[i] === '}' && --depth === 0) return text.slice(open + 1, i);
  }
  throw new Error('page-tokens: a block opened at ' + open + ' is never closed');
}

function stripComments(text) { return text.replace(/\/\*[\s\S]*?\*\//g, ''); }

/** `--name: value;` pairs of one block, in order. */
function variables(body) {
  const out = {};
  for (const m of body.matchAll(/--([a-z0-9-]+)\s*:\s*([^;]+);/g)) out[m[1]] = m[2].trim().replace(/\s+/g, ' ');
  return out;
}

function hex(value) {
  const m = /^#([0-9a-fA-F]{6})$/.exec(value);
  return m ? '#' + m[1].toLowerCase() : value;
}

/** The first rule whose selector list is exactly `selector` and that sets `property`; its value. */
function declared(css, selector, property) {
  const sel = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/\s+/g, '\\s+');
  const re = new RegExp('(?:^|[\\n}{])\\s*' + sel + '\\s*\\{([^}]*)\\}', 'g');
  for (const m of css.matchAll(re)) {
    const d = new RegExp('(?:^|;|\\s)' + property + '\\s*:\\s*([^;]+)').exec(m[1]);
    if (d) return d[1].trim();
  }
  throw new Error('page-tokens: the page has no rule "' + selector + '" that sets ' + property);
}

/** Font size and, when there is one, line height (a ratio) of a `font` shorthand ("16px/1.5 var(--sans)") or a `font-size`. */
function sizeOf(value, what) {
  const m = /^(?:\d{3}\s+)?(\d+(?:\.\d+)?)px(?:\s*\/\s*(\d+(?:\.\d+)?))?/.exec(value);  // a weight may come first ("600 12px/1.6")
  if (!m) throw new Error('page-tokens: cannot read a size from "' + value + '" (' + what + ')');
  return m[2] ? { size: Number(m[1]), line: Number(m[2]) } : { size: Number(m[1]) };
}

/** [name, selector, property, a rule that sets the line height when the first does not]: the parts of the page the native reader draws. */
const TYPE = [
  ['body', 'html, body', 'font'],
  ['who', '.who', 'font-size'],
  ['chip', '.chip', 'font-size'],
  ['button', '.pin', 'font-size'],
  ['more', '.more', 'font-size'],
  ['code', '.md code, .empty code', 'font'],
  ['pre', '.md pre', 'font'],
  ['table', '.md table', 'font-size', 'line-height'],
  ['asks', '.asks', 'font-size'],
  ['agent-msg', '.agent-msg', 'font-size', 'line-height'],
  ['heading', '.md h4', 'font-size'],
  ['steps-row', '.steps-row', 'font-size'],
  ['step', '.step', 'font-size'],
  ['step-kind', '.step .k', 'font-size'],
  ['code-label', '.code-label', 'font'],
  ['doc-chip', '.doc-chip', 'font-size'],
  ['ask-title', '.ask-head b', 'font-size'],
  ['ask-tag', '.ask-tag', 'font-size'],
  ['ask-time', '.ask-time', 'font-size'],
  ['ask-where', '.ask-where', 'font-size'],
  ['ask-field', '.ask-field', 'font-size'],
  ['ask-key', '.ask-key', 'font'],
  ['ask-value', '.ask-val.mono', 'font'],
  ['ask-pre', 'pre.ask-val', 'font'],
  ['ask-button', '.ask-foot .btn', 'font-size'],
  ['ask-say', '.ask-say', 'font-size'],
  ['ask-note', '.ask-note', 'font-size'],
];

function lengthIn(value, what) {
  const rem = /^(\d+(?:\.\d+)?)rem$/.exec(value);
  if (rem) return Number(rem[1]) * ROOT_PX;
  const px = /^(\d+(?:\.\d+)?)px$/.exec(value);
  if (px) return Number(px[1]);
  throw new Error('page-tokens: cannot read a length from "' + value + '" (' + what + ')');
}

/** The page's own date lines, run on `INSTANT` with the locale pinned to en-US and the zone to UTC. */
function dates(html) {
  const line = name => {
    const l = html.split('\n').map(s => s.trim()).find(s => s.startsWith('const ' + name + ' = '));
    if (!l) throw new Error('page-tokens: the page has no `const ' + name + ' = ` line');
    return l;
  };
  const lines = ['fmtTime', 'fmtDay', 'fmtWhen'].map(line);
  const options = {};
  const Intl_ = {
    DateTimeFormat: function (locale, opts) {
      const name = /hour/.test(JSON.stringify(opts || {})) ? 'time' : 'day';
      options[name] = opts;
      return new Intl.DateTimeFormat('en-US', { ...opts, timeZone: 'UTC' });
    },
  };
  const box = vm.runInNewContext(lines.join('\n') + '\n({ fmtTime, fmtDay, fmtWhen })', { Intl: Intl_, Date });
  const example = box.fmtWhen(INSTANT);  // the formats are made when called, so their options are known only after this
  return { day: options.day, time: options.time, instant: INSTANT, zone: 'UTC', locale: 'en-US', example };
}

/** The manifest of a page, as plain data. */
function build(html) {
  const css = stripComments(html.slice(html.indexOf('<style>'), html.indexOf('</style>')));
  const open = css.indexOf(':root {');
  if (open < 0) throw new Error('page-tokens: the page has no `:root {` block');
  const lightOpen = css.indexOf('{', open);
  const lightBody = block(css, lightOpen);
  const light = variables(lightBody);
  // The dark twin is the block that follows the light one at once: a later media query of the same kind (the find highlight's) is not it.
  const after = css.slice(lightOpen + lightBody.length + 2);
  if (!/^\s*@media \(prefers-color-scheme: dark\)\s*\{\s*:root\s*\{/.test(after)) throw new Error('page-tokens: the page has no dark colour scheme block right after the light `:root`');
  const darkOpen = after.indexOf('{', after.indexOf(':root'));
  const dark = variables(block(after, darkOpen));
  const colors = {};
  for (const name of Object.keys(light)) {
    const value = light[name];
    if (!/^(#|rgb\()/.test(value)) continue;
    colors[name] = { light: hex(value), dark: hex(dark[name] || value) };
  }
  const type = {};
  for (const [name, selector, property, lineRule] of TYPE) {
    const t = sizeOf(declared(css, selector, property), name);
    if (!t.line && lineRule) t.line = Number(declared(css, selector, lineRule));
    type[name] = t;
  }
  const mainPadding = declared(css, 'main', 'padding').split(/\s+/);
  const widths = {
    col: lengthIn(light.col, '--col'),
    measure: lengthIn(light.measure, '--measure'),
    gutter: lengthIn(mainPadding[1], 'main padding'),
  };
  widths.text = widths.col - 2 * widths.gutter;
  return { source: TEMPLATE, colors, type, widths, date: dates(html) };
}

/** A value on one line, with a space after each comma and colon. */
function inline(v) {
  if (v && typeof v === 'object') return '{' + Object.keys(v).map(k => JSON.stringify(k) + ': ' + inline(v[k])).join(', ') + '}';
  return JSON.stringify(v);
}

/** The manifest as text: one line for each entry, so a change reads as a one-line difference. */
function format(manifest) {
  const sections = Object.keys(manifest).map(part => {
    const v = manifest[part];
    if (typeof v !== 'object') return '  ' + JSON.stringify(part) + ': ' + JSON.stringify(v);
    return '  ' + JSON.stringify(part) + ': {\n' + Object.keys(v).map(k => '    ' + JSON.stringify(k) + ': ' + inline(v[k])).join(',\n') + '\n  }';
  });
  return '{\n' + sections.join(',\n') + '\n}\n';
}

function root(argv) { return argv.find(a => !a.startsWith('--')) || path.resolve(__dirname, '..'); }

function main(argv) {
  const dir = root(argv);
  const html = fs.readFileSync(path.join(dir, TEMPLATE), 'utf8');
  const text = format(build(html));
  if (argv.includes('--write')) { fs.writeFileSync(path.join(dir, MANIFEST), text); return 0; }
  if (argv.includes('--check')) {
    let kept = '';
    try { kept = fs.readFileSync(path.join(dir, MANIFEST), 'utf8'); } catch (e) { console.error('page-tokens: ' + MANIFEST + ' is missing; run: node tools/page-tokens.js --write'); return 1; }
    if (kept === text) return 0;
    const now = JSON.parse(text), then = JSON.parse(kept);
    for (const part of Object.keys(now)) if (JSON.stringify(now[part]) !== JSON.stringify(then[part])) console.error('page-tokens: "' + part + '" differs from the page; run: node tools/page-tokens.js --write, then look at the native reader\'s tokens');
    return 1;
  }
  process.stdout.write(text);
  return 0;
}

module.exports = { build, format, TEMPLATE, MANIFEST };
if (require.main === module) process.exitCode = main(process.argv.slice(2));
