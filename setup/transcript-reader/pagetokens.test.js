'use strict';
// The reader page's design tokens are held to `tools/page-tokens.json` by `tools/page-tokens.test.js`; requiring it here puts those tests in the reader's own
// `node --test` run, so a change to the page's colours, type, widths or date format that leaves the manifest behind fails with the other reader suites.
require('../../tools/page-tokens.test.js');
