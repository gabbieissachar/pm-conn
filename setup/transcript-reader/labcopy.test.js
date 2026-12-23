'use strict';

// node --test setup/transcript-reader/labcopy.test.js
// The two lab builders (e2e/pane_lab.py, e2e/message_lab.py) copy the reader's code into a scratch repo for the browser gates, and every gate starts that copy's server.js. What server.js
// and api.js load from setup/node (the socket listener, the machine file, the home spellings) has to be in the copy, or the server dies at load and the gate with it. Each builder runs
// here into a folder under the temp folder (made-up logs and a fake Herdr; no port, no browser), and the test only loads the code it copied. A node's copy leaves e2e/ out, so there
// the test skips itself and says why; it stays in this folder so that the copy holds every file test.sh names.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const found = (command) => spawnSync(command, ['--version'], { stdio: 'ignore' }).status === 0;
const lacking = ['python3', 'rsync'].find((command) => !found(command));

for (const builder of ['pane_lab.py', 'message_lab.py']) {
  const script = path.join(__dirname, 'e2e', builder);
  const skip = !fs.existsSync(script) ? 'the browser-gate labs (e2e/) are not part of a node\'s copy' : (lacking && `${lacking} is not installed`);
  test(`${builder} builds a copy of the reader whose server and API load`, { skip }, (t) => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'cn-labcopy-'));
    let lab = {};
    t.after(() => {
      for (const pid of Object.values(lab.pids || {})) { try { process.kill(pid); } catch { /* gone already */ } }
      fs.rmSync(folder, { recursive: true, force: true });
    });
    const built = spawnSync('python3', [script, path.join(folder, 'lab')], { encoding: 'utf8', timeout: 120000 });
    assert.equal(built.status, 0, built.stderr);
    lab = JSON.parse(built.stdout.trim().split('\n').pop());
    const load = "const server = require('./setup/transcript-reader/server.js'); const api = require('./setup/transcript-reader/api.js'); process.stdout.write(`${typeof server.start} ${typeof api.create}`);";
    const loaded = spawnSync(process.execPath, ['-e', load], { cwd: lab.repo, encoding: 'utf8', timeout: 60000 });
    assert.equal(loaded.status, 0, loaded.stderr);
    assert.equal(loaded.stdout, 'function function');
  });
}
