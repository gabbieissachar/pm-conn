'use strict';

// Tests for the vendored highlighter (prototype/vendor/highlight.min.js: highlight.js 11.12.0 with a few more languages), as the page holds it: pasted into its script, no network. Run from the repo root:
//   node --test setup/transcript-reader/highlight.test.js
// The file runs in a bare sandbox (a page's script has no exports). doctypes.js names the language of each kind of file; every name it uses must be a language the highlighter has.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const doctypes = require('./doctypes');

const VENDOR = fs.readFileSync(path.join(__dirname, 'prototype', 'vendor', 'highlight.min.js'), 'utf8');
const hljs = vm.runInNewContext(VENDOR + '\nhljs', {});
const highlight = (code, language) => hljs.highlight(code, { language, ignoreIllegals: true }).value;

test('the vendored file names its version, carries its license, and can sit inside the page script', () => {
  assert.match(VENDOR, /^\/\*!\s+Highlight\.js v11\.12\.0 /, 'the vendored file names its version');
  assert.equal(hljs.versionString, '11.12.0');
  assert.equal(VENDOR.includes('</script'), false, 'nothing in it can end the page\'s script early');
  assert.equal(VENDOR.includes('__PAYLOAD__') || VENDOR.includes('__MODE__') || VENDOR.includes('__CSP_HOSTED__'), false, 'and nothing in it is a slot the build fills');
  assert.match(fs.readFileSync(path.join(__dirname, 'prototype', 'vendor', 'highlight.LICENSE'), 'utf8'), /BSD 3-Clause License/);
  const readme = fs.readFileSync(path.join(__dirname, 'prototype', 'vendor', 'README.md'), 'utf8');
  assert.match(readme, /highlight\.js\*{0,2}[^\n]*11\.12\.0/i);
  const strict = new vm.Script('(() => { "use strict";\n' + VENDOR + '\nreturn hljs.listLanguages().length; })()');
  assert.ok(strict.runInNewContext({}) > 40, 'it loads inside the strict function the page script is');
});

test('every language the file types name is a language the highlighter has (TOML is read as INI)', () => {
  const wanted = new Set([...doctypes.BY_EXTENSION, ...doctypes.BY_NAME].map((row) => row[1]));
  for (const language of wanted) assert.ok(hljs.getLanguage(language), `${language} is not in the vendored highlighter`);
  for (const language of ['python', 'javascript', 'typescript', 'swift', 'bash', 'go', 'ruby', 'java', 'kotlin', 'rust', 'c', 'cpp', 'sql', 'json', 'yaml', 'ini', 'css', 'scss', 'xml', 'makefile', 'dockerfile']) {
    assert.ok(wanted.has(language), `${language} is named by a file type`);
  }
  assert.equal(hljs.getLanguage('toml').name, hljs.getLanguage('ini').name, 'the alias TOML is INI');
});

test('what is highlighted is what was given: the markup is escaped, and the text of the result is the code, character for character', () => {
  const python = 'print("<script>alert(1)</script>", \'</code></pre>\')  # <b>bold</b> & more\n';
  const html = highlight(python, 'python');
  assert.equal(html.includes('<script'), false, 'a tag in a string is text');
  assert.equal(html.includes('</code>'), false);
  assert.equal(html.includes('<b>'), false);
  const text = (markup) => markup.replace(/<[^>]*>/g, '').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#x27;/g, "'").replace(/&amp;/g, '&');
  assert.equal(text(html), python);
  const samples = {
    python: 'def f(x: int = 3) -> str:\n    """doc"""\n    return f"{x}"  # c\n',
    javascript: 'const a = (x) => `${x}` + /re+/.test("s"); // c\n',
    typescript: 'export const A = ({ n }: { n: number }) => <b>{n}</b>;\n',
    bash: '#!/bin/bash\nfor f in *; do echo "$f"; done # c\n',
    swift: 'struct P { let x: Int }\nfunc d(_ a: P) -> Double { return 1.5 } // c\n',
    json: '{"a": [1, 2, {"b": null}], "c": "d"}\n',
    yaml: 'a:\n  - b: 1\n# c\n',
    ini: '[server]\nport = 8768 # c\n',
    sql: "SELECT a FROM t WHERE b = 'x'; -- c\n",
    dockerfile: 'FROM node:22\nRUN npm ci\nCMD ["node", "x.js"]\n',
    makefile: 'all: build\n\tgo build ./...\n',
  };
  for (const [language, code] of Object.entries(samples)) {
    const out = highlight(code, language);
    assert.equal(text(out), code, language + ': nothing lost, nothing added');
    assert.match(out, /<span class="hljs-/, language + ': it has colours');
  }
});

test('the classes the page styles are the ones the highlighter makes', () => {
  const out = highlight('import os\n# c\nx = "s" + 3\ndef f(): pass\n', 'python');
  for (const klass of ['hljs-keyword', 'hljs-comment', 'hljs-string', 'hljs-number', 'hljs-title function_']) assert.ok(out.includes(`class="${klass}"`), klass + ' in ' + out);
  const template = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
  for (const rule of ['.hljs-comment', '.hljs-keyword', '.hljs-string', '.hljs-number', '.hljs-title', '.hljs-attr', '.hljs-meta', '.hljs-built_in', '.hljs-addition', '.hljs-deletion']) assert.ok(template.includes(rule), 'the page styles ' + rule);
});

test('a file as big as the page colours (256 KB) is coloured in well under a second or two of work, and a bad language is an error the page catches', () => {
  const chunk = 'def f(x):\n    return {"a": [1, 2, 3], "b": "text"}  # comment\n\n';
  const code = chunk.repeat(Math.ceil((256 * 1024) / chunk.length));
  // The bound is on the process's own CPU time, not on the clock: a busy machine stretches the clock (1.5 to 2.3 seconds at a host load of 30, 3 to 7 seconds with 64 busy loops added, 12 of 12
  // runs over the limit) and leaves the work at 0.2 to 0.3 seconds. A highlighter that went quadratic would still show as work.
  const before = process.cpuUsage();
  const out = highlight(code, 'python');
  const used = process.cpuUsage(before);
  const ms = (used.user + used.system) / 1000;
  assert.ok(out.length > code.length, 'markup was made');
  assert.ok(ms < 3000, `256 KB took ${Math.round(ms)} ms of CPU time`);
  assert.throws(() => hljs.highlight('x', { language: 'not-a-language' }));
});
