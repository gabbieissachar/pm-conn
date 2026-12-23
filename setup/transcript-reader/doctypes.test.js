'use strict';

// Tests for what the Documents view's folder may show and how (doctypes.js): what a name says a file is, which files may hold secrets, text by content, and the one verdict. Run from the repo root:
//   node --test setup/transcript-reader/doctypes.test.js
// Pure functions of a name, a path, a size and some bytes: no file system, no server. The routes that use them are folder.test.js's (and tailnet.test.js's, for the phone).

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const doctypes = require('./doctypes');

const HOME = path.join(path.sep, 'Users', 'someone');
const kind = (name) => doctypes.kindOfName(name).kind;
const lang = (name) => doctypes.kindOfName(name).lang;

test('kindOfName: Markdown, HTML and pictures are what they were, source files are code with the language their name says, every other name is text', () => {
  assert.deepEqual(['plan.md', 'PLAN.MD', 'a.b.md'].map(kind), ['md', 'md', 'md']);
  assert.deepEqual(['sketch.html', 'page.HTM'].map(kind), ['html', 'html']);
  assert.deepEqual(['a.png', 'a.JPG', 'a.jpeg', 'a.gif', 'a.webp', 'a.svg'].map(kind), ['image', 'image', 'image', 'image', 'image', 'image']);
  for (const name of ['readme.txt', 'server.log', 'rows.csv', 'rows.tsv', '.gitignore', '.env.example', 'LICENSE', 'NOTES', 'a.unknownextension', '.hidden', 'trailing.']) assert.equal(kind(name), 'text', name);
});

test('kindOfName: the languages the reader must highlight are all known, by extension and by whole name', () => {
  const LANGS = {
    'a.py': 'python', 'a.js': 'javascript', 'a.ts': 'typescript', 'a.tsx': 'typescript', 'a.jsx': 'javascript', 'a.swift': 'swift', 'a.sh': 'bash', 'a.bash': 'bash', 'a.zsh': 'bash',
    'a.go': 'go', 'a.rb': 'ruby', 'a.java': 'java', 'a.kt': 'kotlin', 'a.rs': 'rust', 'a.c': 'c', 'a.h': 'c', 'a.cpp': 'cpp', 'a.sql': 'sql', 'a.json': 'json', 'a.yaml': 'yaml', 'a.yml': 'yaml',
    'a.toml': 'ini', 'a.css': 'css', 'a.scss': 'scss', 'a.xml': 'xml',
    Makefile: 'makefile', makefile: 'makefile', GNUmakefile: 'makefile', Dockerfile: 'dockerfile', 'Dockerfile.dev': 'dockerfile', 'api.dockerfile': 'dockerfile', Rakefile: 'ruby', Gemfile: 'ruby',
    Jenkinsfile: 'groovy', 'CMakeLists.txt': 'cmake', '.zshrc': 'bash', '.bashrc': 'bash', 'a.mk': 'makefile', 'a.mjs': 'javascript', 'a.hpp': 'cpp', 'a.kts': 'kotlin',
  };
  for (const [name, expected] of Object.entries(LANGS)) assert.deepEqual([name, kind(name), lang(name)], [name, 'code', expected]);
  assert.equal(doctypes.kindOfName('a.tsx').label, 'TSX');
  assert.equal(doctypes.kindOfName('a.toml').label, 'TOML');
  assert.equal(doctypes.kindOfName('script.SH').label, 'Shell', 'any case');
  assert.equal(doctypes.kindOfName('Dockerfile.prod').label, 'Dockerfile');
  assert.equal(kind('Dockerfilefoo'), 'text', 'a name that only starts like one is not');
  assert.equal(kind('a.py.txt'), 'text', 'the last extension decides');
});

test('kindOfName: a kind that is never text is a hint for the icon (binary), and nothing else', () => {
  for (const name of ['a.zip', 'a.pdf', 'a.mp4', 'a.sqlite', 'a.woff2', 'a.dmg', 'a.xlsx', 'a.heic']) assert.equal(kind(name), 'binary', name);
  assert.equal(kind('.zip'), 'text', 'a dot name with no extension is a name, not an extension');
});

test('every language the table names is a language id: lower case words, no duplicate extension', () => {
  const seen = new Map();
  for (const [exts, language, label] of [...doctypes.BY_EXTENSION, ...doctypes.BY_NAME]) {
    assert.match(language, /^[a-z0-9]+$/);
    assert.ok(label && typeof label === 'string');
    for (const ext of exts) {
      assert.equal(ext, ext.toLowerCase());
      if (doctypes.BY_EXTENSION.some((row) => row[0] === exts)) assert.equal(seen.has(ext), false, 'extension named twice: ' + ext);
      seen.set(ext, language);
    }
  }
});

// ---------------------------------------------------------------------------------------------------- secrets

test('secretName: every rule of the list, one by one (case does not matter)', () => {
  const SECRET = [
    '.env', '.ENV', '.env.local', '.env.production', '.env.development.local', 'prod.env', '.envrc',
    'server.pem', 'SERVER.PEM', 'tls.key', 'bundle.p12', 'bundle.pfx', 'AuthKey_ABC.p8', 'putty.ppk', 'release.jks', 'debug.keystore',
    'id_rsa', 'id_dsa', 'id_ecdsa', 'id_ed25519', 'id_ed25519_work', 'id_rsa.bak', 'github_rsa', 'deploy-ed25519', 'work.ecdsa',
    '.netrc', '_netrc', 'netrc', '.npmrc', '.pypirc', '.git-credentials', '.pgpass', '.htpasswd', '.dockercfg',
    'credentials', 'credentials.json', 'Credentials.md', 'credentials.csv', 'credentials_backup', 'aws-credentials.csv', 'gcp_credentials.json', 'my.credentials', 'credential.json', 'credentialsmanager.py',
    '.zsh_history', '.bash_history', '.python_history', '.claude.json', '.vault-token', 'terraform.tfstate', 'terraform.tfstate.backup', 'prod.tfstate',
    // The wider list of 2026-12-08 (M2 of the security review): Codex's login, any id_ key, the keychains, this reader's own passcode file under its default names, and (SECRET_WORDS, below) a
    // data or settings file with token, credential or secret in its name.
    'auth.json', 'AUTH.JSON', 'id_work', 'id_card_key', 'id_xmss', 'id_ecdsa_sk', 'login.keychain', 'login.keychain-db', 'System.keychain',
    'passcode.json', 'PASSCODE.JSON', 'passcode.json.sessions', 'passcode.json.throttle',
    'access_token.txt', 'tokens.json', 'github-token', '.my-token', 'refresh_token.json', 'client_secret.json', 'secrets.yaml', 'user-credential.txt', 'token',
    // The review of the phone's wider reach: shell history under other names, and a creds file.
    '.history', '.HISTORY', '.historynew', '.sh.history', 'mysql.history', 'app.historynew', '.history.bak', 'fish_history', 'Fish_History', 'fish_history.bak',
    'gcp_creds.json', 'app-creds.json', 'prod.creds.json', '.creds.json', 'APP_CREDS.JSON', 'gcp_creds.json.bak', 'creds.json', 'CREDS.JSON',
  ];
  for (const name of SECRET) assert.equal(doctypes.secretName(name), true, name + ' may hold secrets');
  const PLAIN = [
    '.env.example', '.env.sample', '.ENV.EXAMPLE', 'id_rsa.pub', 'id_ed25519.pub', 'github_rsa.pub', 'environment.md', 'env.md', 'envelope.txt', 'keyboard.py', 'monkey.png', 'key.md', 'keys.txt', 'credit.txt',
    'readme.txt', 'rsa.md', 'history.md', 'HISTORY', 'git-history.txt', 'claude.json', 'known_hosts', 'authorized_keys', 'config', 'notes.md', 'pass.txt', 'a.pem.md',
    'auth.md', 'author.json', 'oauth.md', 'id.txt', 'id_card.png', 'id_map.json', 'identity.md', 'keychains.md', 'passcode.json.md', 'passcode.js', 'my-passcode.json',
    'history.js', 'history.jsonl', 'release-history.html', 'mycreds.json',
  ];
  for (const name of PLAIN) assert.equal(doctypes.secretName(name), false, name + ' is not on the list');
});

// Only the names are tried here: strings, no file on the disk (nothing in this test is a file that looks like a login or a key).
test('secretName: token, credential and secret in a name count only for data and settings files (SECRET_WORDS), so a document, a picture, a stylesheet or source code with the word in its name still opens', () => {
  for (const word of ['token', 'secret', 'credential']) {
    for (const ext of ['json', 'txt', 'yaml', 'yml', 'toml', 'ini', 'conf', 'db', 'csv', 'cfg', 'properties', 'plist', 'tfvars', 'sqlite', 'sqlite3', 'bak', 'orig', 'old', 'save', 'backup', 'swp', 'tmp', 'token', 'secret', 'credentials']) {
      for (const name of [`${word}.${ext}`, `my-${word}s.${ext}`, `${word.toUpperCase()}.${ext.toUpperCase()}`, `x_${word}_y.${ext}`]) {
        assert.equal(doctypes.secretName(name), true, name + ' is data or settings with the word in its name');
      }
    }
    for (const name of [word, `my-${word}`, `.${word}`, `${word}s`, `Client_${word}`]) assert.equal(doctypes.secretName(name), true, name + ' has no extension');
  }
  // A copy a tool or an editor leaves of a data or settings file, and a name whose extension is the word: all still data or settings, so still refused (the automated review's case).
  for (const name of ['tokens.json.bak', 'tokens.json.orig', 'secrets.yaml.old', 'credentials.toml.save', 'client_secret.json~', 'tokens.txt~', 'app.secret', 'my.token', 'prod.secrets', 'deploy.credentials', 'tokens.json.swp', 'secret.json.tmp']) {
    assert.equal(doctypes.secretName(name), true, name + ' is a copy of, or named like, a data or settings file');
  }
  // Rotated, compressed and editor-autosaved copies: the suffixes are taken off and the extension under them decides.
  for (const name of ['tokens.json.2026-12-08', 'tokens.json.20261208', 'secrets.yaml.2026-12-08.gz', 'tokens.json.1.2.3.4.5.6.gz.bak', 'tokens.json.1', 'tokens.json.2.gz', 'secrets.yaml.bak.1', 'tokens.json.gz', 'client_secret.json.bz2', 'tokens.txt.zip', '#tokens.json#', 'tokens.json.~1~', '.#tokens.json', 'token', 'token.1', 'credentials.csv.xz']) {
    assert.equal(doctypes.secretName(name), true, name + ' is a rotated, compressed or autosaved copy of a data or settings file');
  }
  // A copy of a file the other rules refuse (a key, a certificate, a .env, a login) is as secret as the file, whatever its copy suffix, and a copy of a document is not.
  for (const name of ['server.pem.bak', 'secret.key.bak', 'secrets.env.bak', 'token.pem.orig', '.env.bak', '.env.production.old', 'server.pem.1', 'server.pem.gz', '#server.key#', 'tls.p12.2026-12-08', '.netrc.bak', 'auth.json.bak', 'login.keychain-db.bak', 'bundle.pfx~', 'prod.env.save']) {
    assert.equal(doctypes.secretName(name), true, name + ' is a copy of a file the list refuses');
  }
  for (const name of ['design-tokens.md.bak', 'notes.pem.md.bak', 'a.pem.md', '.env.example', 'id_rsa.pub']) assert.equal(doctypes.secretName(name), false, name);
  // The other plain data kinds.
  for (const name of ['secrets.jsonl', 'tokens.ndjson', 'secret.json5', 'x-tokens.jsonc', 'secrets.hcl', 'token.dat', 'token.dump', 'tokens.tsv', 'secret.xml', 'token-refresh.log']) {
    assert.equal(doctypes.secretName(name), true, name + ' is data');
  }
  // A document's copy keeps its document extension under the suffix, so it is no more secret than the document.
  for (const name of ['design-tokens.md.1', 'secret-santa.md~', 'tokens.css.1', 'tokens.js.gz', 'secret-santa.md.2026-12-08', 'tokens-20261208.css', 'design-tokens.md.bak', 'apiToken.js.orig', 'tokens.css.old', 'secret-santa.md.save', 'tokens.ts.backup', 'secrets.py.swp', 'tokens.scss.tmp']) assert.equal(doctypes.secretName(name), false, name);
  // SQL is source (a migration), so it opens, and so does its copy.
  for (const name of ['V20231017155713__access_tokens.sql', 'secrets.sql', 'tokens.sql.bak']) assert.equal(doctypes.secretName(name), false, name);
  // A document, a stylesheet or source code keeps its own extension, whatever its words (an editor's ~ is looked past).
  for (const name of ['design-tokens.md', 'secret-santa.md~', 'tokens.css.map', 'tokens.d.ts']) {
    assert.equal(doctypes.secretName(name), false, name + ' is a document, a stylesheet or source code');
  }
  // What the review of 2026-12-08 found on this Mac, by name: documents and pages that opened before the wider list and open again, plus source files and stylesheets.
  const OPEN = [
    'design-tokens.md', 'tokens.css', 'secret-santa.md', 'SECRETS.md', 'token-report-14d.md', 'token-observability-board.html', 'secret-rotation.md', 'feedback-token-budget-conscious.md',
    'Tokens.HTML', 'tokens.htm', 'tokens.markdown.md', 'token.png', 'secret.svg', 'tokens.gif', 'secret.webp', 'secrets.jpeg',
    'apiToken.js', 'getUserToken.js', 'useRequestToken.js', 'tokens.ts', 'secrets.py', 'token_utils.go', 'secret.rb', 'tokens.scss', 'Token.java', 'secret.sh', 'tokens.css.map', 'tokens.d.ts',
  ];
  for (const name of OPEN) assert.equal(doctypes.secretName(name), false, name + ' is a document, a picture, a stylesheet or source code');
  // A name that main already refused for a document (the two credential rules) is still refused: only the new wide rule is narrowed.
  for (const name of ['credentials.md', 'Credentials.md', 'credentials.html', 'credentials.css', 'aws-credentials.md', 'credentials.png', 'credentialsmanager.py']) {
    assert.equal(doctypes.secretName(name), true, name + ' was refused before the wider list, and still is');
  }
  // The same two rules judge a link by the name it was reached by, so a token-named data link to a plain document is refused, and a document-named link to a token file is too.
  assert.equal(doctypes.secretPath(path.join(HOME, 'w', 'plain.md'), HOME, path.join(HOME, 'w', 'tokens.json')), true);
  assert.equal(doctypes.secretPath(path.join(HOME, 'w', 'tokens.json'), HOME, path.join(HOME, 'w', 'plain.md')), true);
  assert.equal(doctypes.secretPath(path.join(HOME, 'w', 'design-tokens.md'), HOME, path.join(HOME, 'w', 'link.md')), false);
  assert.equal(doctypes.secretPath(path.join(HOME, 'w', 'tokens.css'), HOME), false);
});

test('secretPath: the name of the file, the name a link was reached by, and the folders ~/.ssh, ~/.aws and ~/.gnupg (and what is under them, at any depth)', () => {
  const p = (...parts) => path.join(HOME, ...parts);
  for (const file of [p('.ssh', 'config'), p('.ssh', 'keys', 'a', 'b.md'), p('.aws', 'config'), p('.aws', 'cli', 'cache', 'x.json'), p('.gnupg', 'pubring.kbx'), p('.kube', 'config'), p('.config', 'gcloud', 'access_tokens.db'), p('.config', 'gh', 'hosts.yml'), p('.docker', 'config.json'), p('work', '.env'), p('work', 'x', 'server.pem')]) {
    assert.equal(doctypes.secretPath(file, HOME), true, file);
  }
  for (const file of [p('work', 'notes.txt'), p('.sshx', 'notes.txt'), p('.aws-notes', 'a.txt'), p('ssh', 'config'), p('work', '.ssh', 'config'), p('.config', 'other', 'a.txt'), p('.config', 'gcloud-notes', 'a.txt'), p('.gnupgs', 'a')]) {
    assert.equal(doctypes.secretPath(file, HOME), false, file + ' is not under one of the folders');
  }
  assert.equal(doctypes.secretPath(p('work', 'plain.txt'), HOME, p('work', '.env')), true, 'a link named .env to a plain file');
  assert.equal(doctypes.secretPath(p('work', '.env'), HOME, p('work', 'plain.txt')), true, 'a link named plain to a .env');
  assert.equal(doctypes.secretPath(p('work', 'plain.txt'), HOME, p('work', 'link.txt')), false);
  assert.equal(doctypes.secretPath(p('work', 'plain.txt'), HOME), false);
  assert.equal(doctypes.secretPath(p('.ssh'), HOME), true, 'the folder itself');
  assert.equal(doctypes.secretPath(p('.SSH', 'config'), HOME), true, 'a folder spelled in other case (a disk that does not tell them apart)');
  assert.equal(doctypes.secretPath(p('.Config', 'GH', 'hosts.yml'), HOME), true);
});

test('secretPath: ~/.codex (its auth.json and every file under it) and ~/Library/Keychains are left unopened too, on every listener', () => {
  const p = (...parts) => path.join(HOME, ...parts);
  for (const file of [p('.codex', 'auth.json'), p('.codex', 'sessions', '2026', '12', 'rollout.jsonl'), p('.CODEX', 'config.toml'), p('Library', 'Keychains', 'login.keychain-db'), p('Library', 'Keychains', 'x', 'notes.txt')]) {
    assert.equal(doctypes.secretPath(file, HOME), true, file);
  }
  for (const file of [p('.codexes', 'a.txt'), p('codex', 'a.txt'), p('Library', 'Keychains-notes', 'a.txt'), p('Library', 'Application Support', 'a.txt'), p('work', '.codex', 'a.txt')]) {
    assert.equal(doctypes.secretPath(file, HOME), false, file + ' is not under one of the folders');
  }
});

test('secretPath: the paths the reader is told to keep (its own out/ folder, the passcode file and its sessions) are left unopened, whatever the names inside say', () => {
  const p = (...parts) => path.join(HOME, ...parts);
  const OUT = p('work', 'conn', 'setup', 'transcript-reader', 'out');
  const denied = [OUT, p('config', 'passcode.json'), p('config', 'passcode.json.sessions')];
  for (const file of [path.join(OUT, 'passcode.json'), path.join(OUT, 'sessions.txt'), path.join(OUT, 'live', 'index.html'), OUT, p('config', 'passcode.json'), p('config', 'passcode.json.sessions', 'abc'), p('config', 'passcode.json.sessions')]) {
    assert.equal(doctypes.secretPath(file, HOME, '', denied), true, file);
  }
  assert.equal(doctypes.secretPath(path.join(OUT, 'sessions.txt'), HOME), false, 'without the told paths, a plain name is plain');
  for (const file of [p('work', 'conn', 'setup', 'transcript-reader', 'outside', 'a.md'), p('work', 'conn', 'setup', 'transcript-reader', 'README.md'), p('config', 'passcode.json.md'), p('config', 'other.json')]) {
    assert.equal(doctypes.secretPath(file, HOME, '', denied), false, file + ' is not one of the told paths');
  }
});

test('the list is in one place: every rule of SECRET_NAMES is exercised above, and a new one is a new line here', () => {
  assert.equal(doctypes.SECRET_NAMES.length, 34, 'a rule added to the list needs a line in the test of secretName');
  assert.deepEqual(doctypes.SECRET_WORDS.map(String), ['/token/', '/secret/', '/credential/']);
  assert.deepEqual([...doctypes.SECRET_WORD_EXTENSIONS].sort(), ['', 'cfg', 'conf', 'credential', 'credentials', 'csv', 'dat', 'db', 'dump', 'hcl', 'ini', 'json', 'json5', 'jsonc', 'jsonl', 'log', 'ndjson', 'plist', 'properties', 'secret', 'secrets', 'sqlite', 'sqlite3', 'tfvars', 'token', 'tokens', 'toml', 'tsv', 'txt', 'xml', 'yaml', 'yml']);
  assert.deepEqual(doctypes.SECRET_FOLDERS, ['.ssh', '.aws', '.gnupg', '.kube', '.docker', '.config/gcloud', '.config/gh', '.codex', 'Library/Keychains']);
  assert.equal(doctypes.SECRET_EXCEPTIONS.length, 2);
});

// ---------------------------------------------------------------------------------------------------- text by content

test('looksText: valid UTF-8 with no NUL byte in the first chunk is text, whatever the name; anything else is not', () => {
  const text = (value) => doctypes.looksText(Buffer.from(value, 'utf8'));
  assert.equal(text(''), true, 'an empty file');
  assert.equal(text('plain ascii\nwith lines\r\n'), true);
  assert.equal(text('café, 日本語, 🙂, é'), true);
  assert.equal(doctypes.looksText(Buffer.from([0x68, 0x00, 0x69])), false, 'a NUL byte');
  assert.equal(doctypes.looksText(Buffer.from([0xff, 0xfe, 0x68, 0x00])), false, 'UTF-16');
  assert.equal(doctypes.looksText(Buffer.from([0x63, 0x61, 0x66, 0xe9]), true), false, 'Latin-1 "café" is not valid UTF-8 (the chunk is the whole file)');
  assert.equal(doctypes.looksText(Buffer.from([0x63, 0x61, 0x66, 0xe9, 0x0a])), false, 'and neither is it with a line end after it');
  assert.equal(doctypes.looksText(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])), false, 'a PNG header');
  const cut = Buffer.from('日本語', 'utf8').subarray(0, 7);   // the chunk ends in the middle of the third character
  assert.equal(doctypes.looksText(cut), true, 'a chunk that stops in the middle of a character is still text, when the file goes on');
  assert.equal(doctypes.looksText(cut, true), false, 'and is not when it is the whole file');
  assert.equal(doctypes.looksText(null), false);
});

// ---------------------------------------------------------------------------------------------------- the verdict

const verdict = (info, head = Buffer.from('text\n'), reads = []) => doctypes.judge({ home: HOME, ...info }, async (n) => { reads.push(n); return head; });

test('judge: the secret rule comes first, and a secret file is not read at all', async () => {
  const reads = [];
  assert.deepEqual(await verdict({ real: path.join(HOME, 'x', '.env'), size: 10 }, undefined, reads), { kind: 'note', why: 'secret' });
  assert.deepEqual(await verdict({ real: path.join(HOME, '.ssh', 'notes.md'), size: 10 }, undefined, reads), { kind: 'note', why: 'secret' }, 'under ~/.ssh, whatever the kind of name');
  assert.deepEqual(await verdict({ real: path.join(HOME, 'credentials.html'), size: 10 }, undefined, reads), { kind: 'note', why: 'secret' });
  assert.deepEqual(await verdict({ real: path.join(HOME, 'x', 'plain.txt'), shown: path.join(HOME, 'x', 'id_rsa'), size: 10 }, undefined, reads), { kind: 'note', why: 'secret' }, 'a link named like a key');
  assert.deepEqual(reads, [], 'nothing was read');
});

test('judge: a file under a path the reader is told to keep (its own out/) is a secret note, whatever its name, and is not read', async () => {
  const reads = [];
  const out = path.join(HOME, 'w', 'out');
  assert.deepEqual(await verdict({ real: path.join(out, 'sessions.txt'), size: 10, denied: [out] }, undefined, reads), { kind: 'note', why: 'secret' });
  assert.deepEqual(await verdict({ real: path.join(out, 'live', 'index.html'), size: 10, denied: [out] }, undefined, reads), { kind: 'note', why: 'secret' });
  assert.deepEqual(await verdict({ real: path.join(HOME, 'w', 'a.txt'), size: 10, denied: [out] }, undefined, reads), { kind: 'text' }, 'a file beside it is what it was');
  assert.deepEqual(reads.length, 1, 'only the file outside was read');
});

test('judge: Markdown, HTML and pictures are decided by name and size, and are not read', async () => {
  const reads = [];
  const real = (name) => path.join(HOME, 'w', name);
  assert.deepEqual(await verdict({ real: real('a.md'), size: doctypes.MAX_DOC_BYTES }, undefined, reads), { kind: 'md' });
  assert.deepEqual(await verdict({ real: real('a.html'), size: doctypes.MAX_HTML_BYTES }, undefined, reads), { kind: 'html' });
  assert.deepEqual(await verdict({ real: real('a.png'), size: doctypes.MAX_IMAGE_BYTES }, undefined, reads), { kind: 'image' });
  assert.deepEqual(await verdict({ real: real('a.html'), size: doctypes.MAX_HTML_BYTES + 1 }, undefined, reads), { kind: 'note', why: 'big', limit: 8 * 1024 * 1024 });
  assert.deepEqual(await verdict({ real: real('a.svg'), size: doctypes.MAX_IMAGE_BYTES + 1 }, undefined, reads), { kind: 'note', why: 'big', limit: 10 * 1024 * 1024 });
  assert.deepEqual(reads, []);
});

test('judge: every other file is read (the first chunk) and decided by its content: code with a language, text, or a note (binary, big)', async () => {
  const real = (name) => path.join(HOME, 'w', name);
  const reads = [];
  assert.deepEqual(await verdict({ real: real('run.py'), size: 12 }, undefined, reads), { kind: 'code', lang: 'python', label: 'Python' });
  assert.deepEqual(reads, [doctypes.SNIFF_BYTES], 'only the first chunk');
  assert.deepEqual(await verdict({ real: real('notes.txt'), size: 12 }), { kind: 'text' });
  assert.deepEqual(await verdict({ real: real('no-extension'), size: 0 }, Buffer.alloc(0)), { kind: 'text' }, 'an empty file is text');
  assert.deepEqual(await verdict({ real: real('data.zip'), size: 33 }, Buffer.from('plain words in a file called zip\n')), { kind: 'text' }, 'by content, not by name');
  assert.deepEqual(await verdict({ real: real('run.py'), size: 12 }, Buffer.from([0, 1, 2])), { kind: 'note', why: 'binary' }, 'a source file name over bytes that are not text');
  assert.deepEqual(await verdict({ real: real('notes.txt'), size: doctypes.TEXT_MAX_BYTES }), { kind: 'text' }, '2 MB exactly');
  assert.deepEqual(await verdict({ real: real('notes.txt'), size: doctypes.TEXT_MAX_BYTES + 1 }), { kind: 'note', why: 'big', limit: 2 * 1024 * 1024 });
  assert.deepEqual(await verdict({ real: real('big.bin'), size: 3e9 }, Buffer.from([0, 1])), { kind: 'note', why: 'binary' }, 'a big binary file says binary, not big');
  assert.deepEqual(await verdict({ real: real('huge.md'), size: doctypes.MAX_DOC_BYTES + 1 }), { kind: 'text' }, 'a Markdown file over what the page renders is plain text');
  assert.deepEqual(await verdict({ real: real('huge.md'), size: doctypes.TEXT_MAX_BYTES + 1 }), { kind: 'note', why: 'big', limit: 2 * 1024 * 1024 });
});
