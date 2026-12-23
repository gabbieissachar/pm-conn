'use strict';

// node --test setup/node/deploy.test.js
// deploy.sh (the copy of the code to a node) and forward.sh (the owner's SSH forward), run against a throwaway git repo and a stand-in `ssh` that runs the "remote"
// command in a fixture home here and writes down every call it gets. No real host is reached and nothing but the temp folders is changed.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const stamp = require('./stamp');
const { tmp } = require('./lab');

const NODE = __dirname;
const git = (cwd, ...args) => spawnSync('git', ['-c', 'user.name=test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8' });
const hasGit = spawnSync('git', ['--version']).status === 0;

// A repo with the node's scripts and a few of the files a node holds and does not hold, committed.
function makeRepo() {
  const root = tmp();
  fs.mkdirSync(path.join(root, 'setup', 'node'), { recursive: true });
  for (const name of fs.readdirSync(NODE)) if (/\.(sh|js)$/.test(name) && !/\.test\.js$/.test(name)) fs.copyFileSync(path.join(NODE, name), path.join(root, 'setup', 'node', name));
  const put = (rel, text = 'x\n') => { const file = path.join(root, rel); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
  put('setup/transcript-reader/api.js', 'api v1\n');
  put('setup/transcript-reader/serve.sh', '#!/bin/bash\n');
  fs.chmodSync(path.join(root, 'setup/transcript-reader/serve.sh'), 0o755);
  put('setup/herdr/workspace-organizer.py', 'organizer\n');
  put('setup/transcript-reader/store/reader_store.py', 'the reader store\n');
  put('setup/transcript-reader/storeapi/index.js', 'store api\n');
  put('setup/transcript-reader/e2e/gate.js', 'a browser gate\n');
  put('setup/transcript-reader/board/tests/labstore.py', 'a lab that needs a store\n');
  put('setup/transcript-reader/board/page.html', 'the board\n');
  put('setup/fm-bridge/far.txt', 'the messaging bridge: copied by its own command, under its own stamp\n');
  put('apps/wip-herdr-workspace-organizer.html', '<html>organizer</html>\n');
  put('apps/other-app.html', '<html>another app</html>\n');
  put('ROADMAP.md', 'the roadmap\n');
  put('docs/NOTES.md', 'notes\n');
  git(root, 'init', '-q');
  git(root, 'add', '-A');
  assert.equal(git(root, 'commit', '-q', '-m', 'first').status, 0);
  return { root, commit: git(root, 'rev-parse', 'HEAD').stdout.trim(), put };
}

// A stand-in ssh: drops the -o options, takes the host, and runs the rest as the "remote" command in HOME=<home>. Every call is appended to <log> as one JSON line.
function standInSsh(base, home, { failOn } = {}) {
  const log = path.join(base, 'ssh.log');
  const file = path.join(base, 'ssh');
  fs.writeFileSync(file, `#!/bin/bash
args=("$@")
printf '%s\\n' "$(node -e 'process.stdout.write(JSON.stringify(process.argv.slice(1)))' -- "\${args[@]}")" >> ${JSON.stringify(log)}
# control-socket calls (-O check|exit) are answered here
for ((i=0;i<\${#args[@]};i++)); do
  if [[ "\${args[i]}" == -O ]]; then if [[ "\${args[i+1]}" == check ]]; then [[ -e ${JSON.stringify(path.join(base, 'forward-open'))} ]] && { echo "Master running (pid=1)" >&2; exit 0; } || exit 255; fi; : > ${JSON.stringify(path.join(base, 'closed'))}; exit 0; fi
done
# the forward itself (-f -N): remember that it was opened
for a in "\${args[@]}"; do if [[ "$a" == -N ]]; then : > ${JSON.stringify(path.join(base, 'forward-open'))}; exit 0; fi; done
cmd=""; skip=0; host_seen=0
for a in "\${args[@]}"; do
  if [[ $skip == 1 ]]; then skip=0; continue; fi
  if [[ "$a" == -o ]]; then skip=1; continue; fi
  if [[ $host_seen == 0 ]]; then host_seen=1; continue; fi
  cmd="$a"
done
${failOn ? `if [[ "$cmd" == *${JSON.stringify(failOn).slice(1, -1)}* ]]; then echo "stand-in ssh: failing on request" >&2; exit 1; fi` : ''}
exec env HOME=${JSON.stringify(home)} PATH="$PATH" bash -c "$cmd"
`, { mode: 0o755 });
  return { file, calls: () => (fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n').map((line) => JSON.parse(line)) : []) };
}

test('deploy.sh plan stages exactly what a node holds, from the commit and not the working tree, stamps it, and runs nothing on the host', { skip: !hasGit && 'git is not available here' }, () => {
  const r = makeRepo();
  fs.writeFileSync(path.join(r.root, 'setup/transcript-reader/api.js'), 'api v2, not committed\n');
  const base = tmp();
  const ssh = standInSsh(base, path.join(base, 'home'));
  const plan = spawnSync('bash', [path.join(r.root, 'setup/node/deploy.sh'), 'plan', '--host', 'sigma'], { encoding: 'utf8', env: { ...process.env, CONN_NODE_SSH: ssh.file } });
  assert.equal(plan.status, 0, plan.stderr);
  assert.match(plan.stdout, new RegExp(`Commit:  ${r.commit.slice(0, 12)}  first`));
  assert.match(plan.stdout, /Plan only: nothing was run on sigma/);
  assert.match(plan.stdout, /1\. COPYFILE_DISABLE=1 tar --format ustar -C \S+ -cf - setup apps \| \S+ -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no sigma 'mkdir -p ~\/workspace\/conn && tar -xf - -C ~\/workspace\/conn'/);
  assert.match(plan.stdout, new RegExp(`2\\. \\S+ .* sigma 'bash ~/workspace/conn/setup/node/node\\.sh verify --expect ${r.commit}'`));
  assert.deepEqual(ssh.calls(), [], 'a plan never calls ssh');
  const staged = /Staged:  (\S+)/.exec(plan.stdout)[1];
  const files = stamp.walk(staged);
  assert.ok(files['setup/transcript-reader/api.js'] && files['setup/transcript-reader/serve.sh'] && files['setup/herdr/workspace-organizer.py'] && files['apps/wip-herdr-workspace-organizer.html'] && files['setup/node/node.sh']);
  assert.equal(fs.readFileSync(path.join(staged, 'setup/transcript-reader/api.js'), 'utf8'), 'api v1\n', 'the committed file travels, not the edit');
  for (const left of ['setup/transcript-reader/store/reader_store.py', 'setup/transcript-reader/storeapi/index.js', 'setup/transcript-reader/e2e/gate.js', 'setup/transcript-reader/board/tests/labstore.py', 'setup/fm-bridge/far.txt', 'apps/other-app.html', 'ROADMAP.md', 'docs/NOTES.md']) {
    assert.equal(fs.existsSync(path.join(staged, left)), false, left + ' must not be on a node');
  }
  assert.ok(files['setup/transcript-reader/board/page.html'], 'the Tasks board\'s page stays: the reader loads the board module whatever its switch says');
  assert.equal(fs.existsSync(path.join(staged, '.git')), false);
  const verdict = stamp.verify({ root: staged, expect: r.commit });
  assert.equal(verdict.code, 0, verdict.message);
});

test('deploy.sh apply copies the staged files over ssh without deleting anything there, keeps modes, adds no macOS resource files, and checks the stamp on the host', { skip: !hasGit && 'git is not available here' }, () => {
  const r = makeRepo();
  const base = tmp();
  const home = path.join(base, 'home');
  fs.mkdirSync(path.join(home, 'workspace', 'conn', 'setup'), { recursive: true });
  fs.writeFileSync(path.join(home, 'workspace', 'conn', 'setup', 'leftover.txt'), 'an older copy\n');
  const ssh = standInSsh(base, home);
  const run = () => spawnSync('bash', [path.join(r.root, 'setup/node/deploy.sh'), 'apply', '--host', 'sigma'], { encoding: 'utf8', env: { ...process.env, CONN_NODE_SSH: ssh.file } });
  const applied = run();
  assert.equal(applied.status, 0, applied.stdout + applied.stderr);
  assert.match(applied.stdout, new RegExp(`The copy matches its stamp \\(commit ${r.commit.slice(0, 12)}`));
  assert.match(applied.stdout, /1 file\(s\) are not in the stamp/);
  const dest = path.join(home, 'workspace', 'conn');
  assert.equal(fs.readFileSync(path.join(dest, 'setup/transcript-reader/api.js'), 'utf8'), 'api v1\n');
  assert.equal(fs.statSync(path.join(dest, 'setup/transcript-reader/serve.sh')).mode & 0o111, 0o111, 'the executable bit travels');
  assert.equal(fs.readFileSync(path.join(dest, 'setup', 'leftover.txt'), 'utf8'), 'an older copy\n', 'nothing is deleted on the host');
  assert.equal(fs.existsSync(path.join(dest, 'setup/transcript-reader/store')), false);
  const everything = spawnSync('find', [dest, '-name', '._*'], { encoding: 'utf8' }).stdout.trim();
  assert.equal(everything, '', 'no AppleDouble files');
  assert.equal(stamp.verify({ root: dest, expect: r.commit }).code, 0);
  // the options of every call: no password prompt, a known host key, no agent
  for (const call of ssh.calls()) {
    const text = call.join(' ');
    assert.match(text, /-o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no sigma /);
    assert.doesNotMatch(text, /(^| )-A( |$)|-R /);
  }
  assert.equal(ssh.calls().length, 2);
  assert.equal(run().status, 0, 'a second copy over the first works');
});

test('deploy.sh apply fails when the host\'s check of the stamp fails, and refuses odd hosts and folders and a commit without the node', { skip: !hasGit && 'git is not available here' }, () => {
  const r = makeRepo();
  const base = tmp();
  const home = path.join(base, 'home');
  const failing = standInSsh(base, home, { failOn: 'node.sh verify' });
  const script = path.join(r.root, 'setup/node/deploy.sh');
  const failed = spawnSync('bash', [script, 'apply', '--host', 'sigma'], { encoding: 'utf8', env: { ...process.env, CONN_NODE_SSH: failing.file } });
  assert.notEqual(failed.status, 0);
  assert.match(failed.stderr, /failing on request/);
  for (const args of [['--host', 'a b'], ['--host', '-Jevil'], ['--host', '-D1080'], ['--host', ''], ['--host', 'x;rm'], ['--dest', '/a b'], ['--dest', '$(x)'], ['--bogus']]) assert.equal(spawnSync('bash', [script, 'plan', ...args], { encoding: 'utf8' }).status, 2, args.join(' '));
  // a commit whose stamp.js is not this checkout's is refused: its stamp would be written by one set of rules and checked by another
  const same = spawnSync('git', ['-C', r.root, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).stdout.trim();
  fs.appendFileSync(path.join(r.root, 'setup/node/stamp.js'), '\n// another rule\n');
  git(r.root, 'add', '-A'); git(r.root, 'commit', '-q', '-m', 'another stamp.js');
  const other = spawnSync('bash', [script, 'plan', '--commit', same], { encoding: 'utf8' });
  assert.equal(other.status, 1, other.stdout + other.stderr);
  assert.match(other.stderr, /different setup\/node\/stamp\.js/);
  assert.equal(spawnSync('bash', [script, 'plan'], { encoding: 'utf8' }).status, 0, 'the head commit carries the same stamp.js as the checkout');
  const before = spawnSync('git', ['-C', r.root, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).stdout.trim();
  fs.renameSync(path.join(r.root, 'setup/node/node.sh'), path.join(r.root, 'setup/node/node.sh.moved'));
  git(r.root, 'add', '-A'); git(r.root, 'commit', '-q', '-m', 'no node');
  const none = spawnSync('bash', [script, 'plan'], { encoding: 'utf8' });
  assert.equal(none.status, 1);
  assert.match(none.stderr, /has no setup\/node\/node\.sh/);
  assert.equal(spawnSync('bash', [script, 'plan', '--commit', before], { encoding: 'utf8' }).status, 0, 'an earlier commit that has it is fine');
  assert.equal(spawnSync('bash', [script, 'plan', '--commit', 'no-such-rev'], { encoding: 'utf8' }).status, 1);
});

// ---------------------------------------------------------------- the forward

const forwardRun = (base, home, args, { paths, env = {} } = {}) => {
  const ssh = standInSsh(base, home);
  const node = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  const dest = path.join(home, 'workspace', 'conn');
  fs.mkdirSync(path.join(dest, 'setup', 'node'), { recursive: true });
  fs.writeFileSync(path.join(dest, 'setup', 'node', 'node.sh'), `#!/bin/bash\n${paths}\n`);
  const result = spawnSync('bash', [path.join(NODE, 'forward.sh'), ...args], { encoding: 'utf8', env: { ...process.env, CONN_NODE_SSH: ssh.file, CONN_NODE_LOCAL_DIR: node, HOME: home, ...env } });
  return { result, ssh, node };
};
const PATHS = (rp, op) => `echo node_dir=/home/n/.local/state/conn-node; echo reader_socket=/home/n/.local/state/conn-node/reader.sock; echo reader_port=${rp}; echo organizer_socket=/home/n/.local/state/conn-node/organizer.sock; echo organizer_port=${op}; echo home=/home/n`;
// Two port numbers nothing listens on, found by asking lsof and not by binding: a node's tests open no TCP listener (they run on a machine other accounts share).
const freePorts = async () => {
  const listening = (port) => spawnSync('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-t'], { encoding: 'utf8' }).stdout.trim() !== '';
  const ports = [];
  while (ports.length < 2) {
    const port = 20000 + Math.floor(Math.random() * 20000);
    if (!ports.includes(port) && !listening(port)) ports.push(port);
  }
  return ports;
};

test('forward.sh command and open: one ssh connection, both sockets, the node\'s own ports, nothing reversed, no agent, a known host key', async () => {
  const [rp, op] = await freePorts();
  const base = tmp();
  const home = path.join(base, 'home');
  fs.mkdirSync(home);
  const shownBase = tmp();
  const shown = forwardRun(shownBase, home, ['command', '--host', 'sigma'], { paths: PATHS(rp, op) });
  assert.equal(shown.result.status, 0, shown.result.stderr);
  const shownCalls = shown.ssh.calls();
  assert.equal(shownCalls.length, 1, 'command makes one ssh call: the question to the node');
  assert.match(shownCalls[0].at(-1), /node\.sh paths$/);
  assert.equal(shownCalls[0].some((arg) => ['-N', '-f', '-L', '-S', '-O'].includes(arg)), false, 'that call opens nothing and uses no forward');
  assert.equal(fs.existsSync(path.join(shownBase, 'forward-open')), false, 'command started no forward');
  const line = shown.result.stdout;
  for (const word of ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'ForwardAgent=no', 'ForwardX11=no', 'ExitOnForwardFailure=yes', 'ServerAliveInterval=15', 'ControlMaster=yes', '-f', '-N']) assert.ok(line.includes(word), word);
  assert.ok(line.includes(`-L 127.0.0.1:${rp}:/home/n/.local/state/conn-node/reader.sock`), line);
  assert.ok(line.includes(`-L 127.0.0.1:${op}:/home/n/.local/state/conn-node/organizer.sock`), line);
  assert.equal((line.match(/ -L /g) || []).length, 2, 'two forwards on one connection');
  assert.doesNotMatch(line, / -R | -A | -D |GatewayPorts/);
  assert.match(line, /ControlPath=\S+sigma\.ctl/);

  const opened = forwardRun(base, home, ['open', '--host', 'sigma'], { paths: PATHS(rp, op) });
  assert.equal(opened.result.status, 0, opened.result.stdout + opened.result.stderr);
  assert.match(opened.result.stdout, new RegExp(`Reader:    http://localhost:${rp}/setup/transcript-reader/out/live/index\\.html`));
  assert.match(opened.result.stdout, new RegExp(`Organizer: http://localhost:${op}/apps/wip-herdr-workspace-organizer\\.html`));
  assert.equal(fs.statSync(opened.node).mode & 0o777, 0o700, 'the control socket\'s folder is owner-only');
  assert.equal(opened.ssh.calls().length, 3, 'one call for the paths, one to see whether a forward is open, one for the forward');
  const closed = forwardRun(base, home, ['close', '--host', 'sigma'], { paths: PATHS(rp, op) });
  assert.equal(closed.result.status, 0);
  assert.ok(fs.existsSync(path.join(base, 'closed')));
});

test('forward.sh status asks the node first on a login of its own, then asks about the forward', async () => {
  const [rp, op] = await freePorts();
  const base = tmp();
  const home = path.join(base, 'home');
  fs.mkdirSync(home);
  const status = forwardRun(base, home, ['status', '--host', 'sigma'], { paths: PATHS(rp, op) });
  assert.equal(status.result.status, 1, 'no forward is open');
  assert.match(status.result.stdout, /No forward to sigma is open/);
  const calls = status.ssh.calls();
  assert.equal(calls.length, 2, 'one call to ask the node, one to ask about the forward');
  assert.match(calls[0].at(-1), /node\.sh paths$/);
  assert.equal(calls[0].some((arg) => ['-S', '-O', '-N', '-f', '-L'].includes(arg)), false, 'the question to the node does not use the forward\'s connection');
  assert.ok(calls[1].includes('-O') && calls[1].includes('check'), 'the second call asks the control socket');
  assert.equal(fs.existsSync(path.join(base, 'forward-open')), false, 'status started no forward');
});

test('forward.sh refuses a port this machine already uses, a node that reports a path or port it will not forward to, and a host that is not an alias', async () => {
  const [rp, op] = await freePorts();
  const base = tmp();
  const home = path.join(base, 'home');
  fs.mkdirSync(home);
  // A stand-in lsof says the first port has a listener (nothing is bound to make it so), the way the real one would.
  const bin = tmp();
  fs.writeFileSync(path.join(bin, 'lsof'), `#!/bin/sh\ncase "$*" in *:${rp}" "*) echo n127.0.0.1:${rp}; exit 0;; esac\nexit 1\n`, { mode: 0o755 });
  const busy = forwardRun(base, home, ['open', '--host', 'sigma'], { paths: PATHS(rp, op), env: { PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(busy.result.status, 1, busy.result.stdout + busy.result.stderr);
  assert.match(busy.result.stderr, new RegExp(`Port ${rp} on this machine is already in use`));
  assert.equal(fs.existsSync(path.join(base, 'forward-open')), false, 'no forward was started');
  const evil = forwardRun(base, home, ['open', '--host', 'sigma'], { paths: PATHS(rp, op).replace('/home/n/.local/state/conn-node/reader.sock', '/tmp/x -L 9:evil:9') });
  assert.equal(evil.result.status, 1);
  assert.match(evil.result.stderr, /will not forward to/);
  const odd = forwardRun(base, home, ['open', '--host', 'sigma'], { paths: PATHS('80', op) });
  assert.equal(odd.result.status, 1);
  assert.match(odd.result.stderr, /no usable port/);
  for (const host of ['a b', '-Jevil', '-D1080', '']) assert.equal(spawnSync('bash', [path.join(NODE, 'forward.sh'), 'open', '--host', host], { encoding: 'utf8' }).status, 2, JSON.stringify(host));
  assert.equal(spawnSync('bash', [path.join(NODE, 'forward.sh')], { encoding: 'utf8' }).status, 2);
});
