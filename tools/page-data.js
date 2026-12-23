'use strict';
// What the page-side parity scripts share (find-parity.js, wake-parity.js, docfiles-parity.js): each runs the web reader page's own code over made-up data and
// prints a Swift file that holds the result, for the native reader's tests to hold its port to (the pattern of sheet-parity.js).
const fs = require('fs');
const path = require('path');

const PROTOTYPE = 'setup/transcript-reader/prototype';
const read = (root, name) => fs.readFileSync(path.join(root, PROTOTYPE, name), 'utf8');

// The page's code from <from> up to <to> (or through it). A page that changed shape is said, never read as empty.
function between(source, from, to, { through = false } = {}) {
  const start = source.indexOf(from);
  const end = start < 0 ? -1 : source.indexOf(to, start + from.length);
  if (end < 0) throw new Error(`the page changed: ${JSON.stringify(start < 0 ? from : to)} not found`);
  return source.slice(start, end + (through ? to.length : 0));
}
function line(source, start) {
  const found = source.split('\n').filter((l) => l.trim().startsWith(start));
  if (found.length !== 1) throw new Error(`the page changed: ${found.length} lines start ${JSON.stringify(start)}`);
  return found[0];
}

// Objects made in a vm sandbox have their own prototypes: what leaves a script is plain data.
const plain = (value) => JSON.parse(JSON.stringify(value));

// The Swift file. Every # of the JSON is written \u0023, so no text in it can end the raw string or start an escape in it.
function swiftFile(name, comment, value) {
  const json = JSON.stringify(value).replace(/#/g, '\\u0023');
  return `${comment.map((c) => `// ${c}`).join('\n')}\nenum ${name} {\n    static let json = #"""\n${json}\n"""#\n}\n`;
}

module.exports = { PROTOTYPE, read, between, line, plain, swiftFile };
