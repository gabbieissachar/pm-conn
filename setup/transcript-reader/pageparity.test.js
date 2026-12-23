'use strict';
// The native reader's page data is checked with the reader's tests (tools/page-data-parity.test.js). Run from the repo root:
//   node --test setup/transcript-reader/pageparity.test.js
const fs = require('fs');
const path = require('path');
const test = require('node:test');

const check = path.join(__dirname, '..', '..', 'tools', 'page-data-parity.test.js');
if (fs.existsSync(check)) require(check);
else test('the native reader page data', { skip: 'tools/ is not in this copy' }, () => {});
