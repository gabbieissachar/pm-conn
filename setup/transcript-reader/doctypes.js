'use strict';

// What the Documents view's folder may show, and how (api.js: dir-list, dir-open, text-open, and every route that reads a file's contents). The rules are here and nowhere else, so
// the server's answers, the folder's icons and the tests cannot drift apart. No file system, no network: functions of a name, a path, a size and the first bytes of a file.
//
//   - kindOfName(name): what the name says a file is: md, html, image (shown as they always were), code (a language the highlighter knows), binary (a kind that is never text:
//     only a hint for the folder's icon) or text (every other name, and a file with no extension).
//   - secretPath(real, home, shown, denied): a file that may hold secrets (.env, keys, certificates, auth.json, a data or settings file with token, credential or secret in its name, anything
//     under ~/.ssh, ~/.aws, ~/.gnupg, ~/.codex, ~/Library/Keychains), or that is under a path the reader itself is told to keep (denied: its own out/, passcode files and route-key files): listed, never opened.
//     The list is SECRET_NAMES, SECRET_WORDS and SECRET_FOLDERS below, and doctypes.test.js pins every line of it.
//   - looksText(head): text by content (valid UTF-8, no NUL byte in the first chunk), not by name.
//   - judge(...): the one verdict: the kind a file is shown as, or why it is not shown (a note).

const path = require('path');

const MD_FILE_RE = /\.md$/i;
const HTML_PAGE_RE = /\.html?$/i;
const IMAGE_FILE_RE = /\.(?:png|jpe?g|gif|webp|svg)$/i;
// build_prototype.MAX_DOCUMENT_BYTES, MAX_HTML_BYTES and MAX_IMAGE_BYTES: what the page offers. A Markdown file over its limit is shown as plain text instead (up to TEXT_MAX_BYTES).
const MAX_DOC_BYTES = 512 * 1024;
const MAX_HTML_BYTES = 8 * 1024 * 1024;
const MAX_IMAGE_BYTES = 10 * 1024 * 1024;
// The most a text or code file the reader shows may hold: past it the file is listed and opens as a note. A page that shows all of it keeps its words in memory twice (the file and its colours).
const TEXT_MAX_BYTES = 2 * 1024 * 1024;
// How much of a file is read to tell text from binary.
const SNIFF_BYTES = 8192;

// ------------------------------------------------------------------------------------------------ languages
// [extensions, the highlighter's language, the name shown]. The language ids are highlight.js's (prototype/vendor/highlight.min.js, README there); TOML has no grammar of its own and is read as INI.
const BY_EXTENSION = [
  [['py', 'pyw', 'pyi'], 'python', 'Python'],
  [['js', 'mjs', 'cjs'], 'javascript', 'JavaScript'], [['jsx'], 'javascript', 'JSX'],
  [['ts', 'mts', 'cts'], 'typescript', 'TypeScript'], [['tsx'], 'typescript', 'TSX'],
  [['swift'], 'swift', 'Swift'],
  [['sh'], 'bash', 'Shell'], [['bash'], 'bash', 'Bash'], [['zsh'], 'bash', 'Zsh'],
  [['go'], 'go', 'Go'],
  [['rb', 'rake', 'gemspec'], 'ruby', 'Ruby'],
  [['java'], 'java', 'Java'],
  [['kt', 'kts'], 'kotlin', 'Kotlin'],
  [['rs'], 'rust', 'Rust'],
  [['c', 'h'], 'c', 'C'],
  [['cpp', 'cc', 'cxx', 'hpp', 'hh', 'hxx'], 'cpp', 'C++'],
  [['cs'], 'csharp', 'C#'],
  [['php'], 'php', 'PHP'],
  [['pl', 'pm'], 'perl', 'Perl'],
  [['lua'], 'lua', 'Lua'],
  [['r'], 'r', 'R'],
  [['scala', 'sc'], 'scala', 'Scala'],
  [['dart'], 'dart', 'Dart'],
  [['groovy'], 'groovy', 'Groovy'], [['gradle'], 'gradle', 'Gradle'],
  [['hs'], 'haskell', 'Haskell'],
  [['ex', 'exs'], 'elixir', 'Elixir'],
  [['ps1', 'psm1'], 'powershell', 'PowerShell'],
  [['awk'], 'awk', 'AWK'],
  [['sql'], 'sql', 'SQL'],
  [['json', 'jsonc', 'json5', 'ipynb'], 'json', 'JSON'],
  [['yaml', 'yml'], 'yaml', 'YAML'],
  [['toml'], 'ini', 'TOML'], [['ini', 'cfg'], 'ini', 'INI'], [['properties'], 'properties', 'Properties'],
  [['css'], 'css', 'CSS'], [['scss'], 'scss', 'SCSS'], [['less'], 'less', 'Less'],
  [['xml', 'xsd', 'xsl', 'xslt', 'plist', 'rss', 'atom', 'csproj', 'storyboard', 'xib'], 'xml', 'XML'],
  [['graphql', 'gql'], 'graphql', 'GraphQL'],
  [['proto'], 'protobuf', 'Protocol Buffers'],
  [['mk', 'mak'], 'makefile', 'Makefile'],
  [['cmake'], 'cmake', 'CMake'],
  [['dockerfile'], 'dockerfile', 'Dockerfile'],
  [['diff', 'patch'], 'diff', 'Diff'],
  [['mm'], 'objectivec', 'Objective-C++'],
];
// Files known by their whole name (any case), most with no extension.
const BY_NAME = [
  [['makefile', 'gnumakefile'], 'makefile', 'Makefile'],
  [['dockerfile'], 'dockerfile', 'Dockerfile'],
  [['rakefile', 'gemfile', 'podfile', 'fastfile', 'vagrantfile', 'brewfile', 'guardfile'], 'ruby', 'Ruby'],
  [['jenkinsfile'], 'groovy', 'Groovy'],
  [['cmakelists.txt'], 'cmake', 'CMake'],
  [['nginx.conf'], 'nginx', 'nginx'],
  [['.bashrc', '.bash_profile', '.bash_aliases', '.zshrc', '.zprofile', '.zshenv', '.profile'], 'bash', 'Shell'],
  [['.gitconfig', '.editorconfig'], 'ini', 'INI'],
];
const LANG_OF_EXTENSION = new Map(BY_EXTENSION.flatMap(([exts, lang, label]) => exts.map((ext) => [ext, { lang, label }])));
const LANG_OF_NAME = new Map(BY_NAME.flatMap(([names, lang, label]) => names.map((name) => [name, { lang, label }])));

// Kinds of file that are never text. Only a hint for the folder's icon: what a file is shown as is decided by its content (judge).
const BINARY_EXTENSIONS = new Set(['zip', 'gz', 'tgz', 'bz2', 'xz', 'zst', '7z', 'rar', 'tar', 'dmg', 'iso', 'pkg', 'exe', 'dll', 'so', 'dylib', 'a', 'o', 'class', 'jar', 'war', 'pyc', 'wasm',
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'pages', 'numbers', 'mp3', 'm4a', 'wav', 'flac', 'ogg', 'mp4', 'mov', 'm4v', 'avi', 'mkv', 'webm', 'heic', 'tif', 'tiff', 'bmp', 'ico',
  'psd', 'ai', 'sketch', 'fig', 'ttf', 'otf', 'woff', 'woff2', 'sqlite', 'sqlite3', 'db', 'mdb', 'parquet', 'pb', 'bin', 'dat', 'icns']);

const extensionOf = (name) => { const at = name.lastIndexOf('.'); return at > 0 ? name.slice(at + 1).toLowerCase() : ''; };

// What a file's name says it is: { kind: md|html|image|code|binary|text, lang, label } (lang and label for code only).
function kindOfName(name) {
  const text = String(name);
  if (MD_FILE_RE.test(text)) return { kind: 'md' };
  if (HTML_PAGE_RE.test(text)) return { kind: 'html' };
  if (IMAGE_FILE_RE.test(text)) return { kind: 'image' };
  const low = text.toLowerCase();
  const known = LANG_OF_NAME.get(low) || (/^dockerfile\./.test(low) ? LANG_OF_NAME.get('dockerfile') : null) || LANG_OF_EXTENSION.get(extensionOf(low));
  if (known) return { kind: 'code', lang: known.lang, label: known.label };
  if (BINARY_EXTENSIONS.has(extensionOf(low))) return { kind: 'binary' };
  return { kind: 'text' };
}

// ------------------------------------------------------------------------------------------------ files that may hold secrets
// Listed, never opened (no route returns their contents, on any listener). Matched on the file's name, lower case, and on the name a link was reached by as well as the file it points at.
// Each rule is one line, so a reader can see what is left out and the test can pin it.
const SECRET_NAMES = [
  /^\.env$/, /^\.envrc$/,                                   // .env, .envrc
  /^\.env\..+$/,                                            // .env.local, .env.production ... (but see SECRET_EXCEPTIONS)
  /\.env$/,                                                 // prod.env
  /\.pem$/, /\.key$/, /\.p12$/, /\.pfx$/, /\.p8$/, /\.ppk$/, /\.jks$/, /\.keystore$/,   // keys and certificates with a private part
  /^id_(?:rsa|dsa|ecdsa|ed25519)(?:[._-].*)?$/,             // id_rsa, id_ed25519, id_ed25519_work ... (the .pub half is not secret: SECRET_EXCEPTIONS)
  /^id_[^.]+$/,                                             // any other id_ key with no extension: id_work, id_ecdsa_sk, id_xmss (id_card.png is a picture, not a key)
  /(?:^|[._-])(?:rsa|dsa|ecdsa|ed25519)$/,                  // github_rsa, deploy-ed25519
  /^\.?_?netrc$/, /^\.npmrc$/, /^\.pypirc$/, /^\.git-credentials$/, /^\.pgpass$/, /^\.htpasswd$/, /^\.dockercfg$/,   // .netrc, _netrc and the other files tools keep a login in
  /^credentials?/, /[._-]credentials?(?:[._-]|$)/,          // credentials, credentials.json, credential.json, aws-credentials.csv (for every kind of file, as it always was)
  /(?:^|[._-])creds\.json$/,                                // creds.json, gcp_creds.json, app-creds.json
  /^\.[a-z0-9_]*history$/,                                 // .zsh_history, .bash_history: commands typed with tokens in them
  /\.history(?:new)?$/,                                    // mysql.history, .sh.history, app.historynew: a history under a name the rule above misses
  /^fish_history$/,                                         // fish's history, which has no dot
  /^\.claude\.json$/, /^\.vault-token$/, /\.tfstate(?:\.backup)?$/,   // Claude's own settings (MCP logins), Vault's token, Terraform state
  /^auth\.json$/,                                           // Codex's login (~/.codex/auth.json), and any other tool's auth.json
  /\.keychain(?:-db)?$/,                                    // macOS keychain files (login.keychain-db)
  /^passcode\.json(?:\.sessions|\.throttle)?$/,             // this reader's own passcode file, its sessions folder and its throttle file under their default names (a copy named so; the real ones are also kept by path)
];
// A word in a name that makes a file secret, but only a file that is data or settings (SECRET_WORD_EXTENSIONS): access_token.txt, github-token, tokens.json, client_secret.json, secrets.yaml,
// aws-credentials.csv. Not a document, a picture, a stylesheet or source code: design-tokens.md, tokens.css, secret-santa.md, SECRETS.md, apiToken.js open as they always did, because a name with
// the word in it says little about what such a file holds. (the owner, 2026-12-08, after the review of the phone limits.)
const SECRET_WORDS = [/token/, /secret/, /credential/];
// The kinds that count as data or settings for SECRET_WORDS, by extension ('' is a name with none: github-token, .my-token): the data and settings kinds Jordan named (json, txt, yaml, yml, toml,
// ini, conf, db, csv), their close siblings (cfg, properties, plist, tfvars, sqlite, sqlite3), a name whose extension is the word itself (app.secret, my.token), and the other plain data kinds
// (jsonl, ndjson, json5, jsonc, hcl, dat, dump, tsv, xml, log). A copy a tool or an editor leaves of any of them (tokens.json.bak, tokens.json~) is caught by COPY_SUFFIX below, not by a copy word
// in this list, so that a copy of a document or of source (design-tokens.md.bak, apiToken.js.orig) opens like the original. SQL is source (a migration), and opens. An extension that is not here is a document, a
// picture, a stylesheet or source code, and opens. (Added after two automated reviews of the first version, which named only the nine: an unlisted extension was open by default, and a backup of a
// token file was not.)
const SECRET_WORD_EXTENSIONS = new Set([
  'json', 'txt', 'yaml', 'yml', 'toml', 'ini', 'conf', 'db', 'csv', '',
  'cfg', 'properties', 'plist', 'tfvars', 'sqlite', 'sqlite3',
  'jsonl', 'ndjson', 'json5', 'jsonc', 'hcl', 'dat', 'dump', 'tsv', 'xml', 'log',
  'token', 'tokens', 'secret', 'secrets', 'credential', 'credentials',
]);
// What a tool, an editor, log rotation or a dated backup adds to the end of a name: tokens.json.1, tokens.json.gz, tokens.json~, #tokens.json#, tokens.json.~1~, tokens.json.2026-12-08,
// tokens-20261208.json. Taken off one at a time until nothing changes (each pass shortens the name, so it ends), and the extension under them tried at every step, so a copy of a data or
// settings file is as secret as the file.
const COPY_SUFFIX = /(?:~|#|\.~\d+~|\.\d+|[.-]\d{4}-\d{2}-\d{2}|[.-]\d{8}|\.(?:bak|bk|orig|old|save|backup|swp|tmp|gz|bz2|xz|zip))$/;
function isDataOrSettings(low) {
  let name = low.replace(/^#/, '');
  for (;;) {
    if (SECRET_WORD_EXTENSIONS.has(extensionOf(name))) return true;
    const next = name.replace(COPY_SUFFIX, '');
    if (next === name) return false;
    name = next;
  }
}
// Names that look like a rule above and are not secret: the examples a project commits, and a public key.
const SECRET_EXCEPTIONS = [/^\.env\.(?:example|sample)$/, /\.pub$/];
// Folders under the home folder whose every file is left unopened.
const SECRET_FOLDERS = ['.ssh', '.aws', '.gnupg', '.kube', '.docker', '.config/gcloud', '.config/gh', '.codex', 'Library/Keychains'];

// The names a copy leaves behind as its copy suffixes come off one at a time (server.pem.bak: server.pem; #tokens.json.1#: tokens.json.1#, then tokens.json.1, then tokens.json). Always ends:
// each pass makes the name shorter.
function namesOfCopy(low) {
  const names = [];
  let name = low.replace(/^#/, '');
  if (name !== low) names.push(name);
  for (;;) {
    const next = name.replace(COPY_SUFFIX, '');
    if (next === name) return names;
    names.push(next);
    name = next;
  }
}

function secretName(name) {
  const low = String(name).toLowerCase();
  if (SECRET_EXCEPTIONS.some((re) => re.test(low))) return false;
  // A copy of a file the list refuses is as secret as the file: server.pem.bak, secrets.env.bak, secret.key.bak (SECRET_NAMES on each name left once the copy suffixes are off).
  const byRule = (one) => !SECRET_EXCEPTIONS.some((re) => re.test(one)) && SECRET_NAMES.some((re) => re.test(one));
  return byRule(low) || namesOfCopy(low).some(byRule) || (SECRET_WORDS.some((re) => re.test(low)) && isDataOrSettings(low));
}
// Compared in lower case: macOS and Windows disks do not tell .SSH from .ssh, and a folder wrongly read as secret only costs a note that says so.
const within = (real, base) => { const r = real.toLowerCase(), b = base.toLowerCase(); return r === b || r.startsWith(b + path.sep); };
// Whether the file at this real path may hold secrets: by its own name, by the name a link to it was reached by (`shown`, optional), by the folder it is in, or because it is under one of the
// paths the reader was told to keep (`denied`, real paths of files or folders: the reader's own out/, which holds the passcode hash and the sessions, and the passcode file with its sessions folder).
function secretPath(real, home, shown = '', denied = []) {
  if (secretName(path.basename(real)) || (shown && secretName(path.basename(shown)))) return true;
  if (denied.some((kept) => kept && within(real, kept))) return true;
  return Boolean(home) && SECRET_FOLDERS.some((folder) => within(real, path.join(home, ...folder.split('/'))));
}

// ------------------------------------------------------------------------------------------------ text by content
// Text is valid UTF-8 with no NUL byte in the first chunk of the file (SNIFF_BYTES), whatever the name says. When the chunk is only the start of a longer file, it may stop in the middle of a
// character, which is still text; when it is the whole file (`whole`), a character cut short at its end is not.
function looksText(head, whole = false) {
  if (!head || head.includes(0)) return false;
  try { new TextDecoder('utf-8', { fatal: true }).decode(head, { stream: !whole }); return true; } catch { return false; }
}

// ------------------------------------------------------------------------------------------------ the verdict
// What a file is shown as: { kind: md|html|image|code|text } or { kind: 'note', why: secret|binary|big, limit? } (a note says why the file is not shown). `real` is its real path, `home` the real
// home folder, `shown` the name a link was reached by, `denied` the paths the reader keeps (secretPath), `size` its size in bytes, and read(n) answers the first n bytes (read only when the name does
// not decide: md, html and images are not read).
// Order: secret first (nothing is read), then Markdown, HTML and pictures within their own limits, then the content (binary), then the size.
async function judge({ real, home, shown = '', denied = [], size }, read) {
  if (secretPath(real, home, shown, denied)) return { kind: 'note', why: 'secret' };
  const hint = kindOfName(path.basename(real));
  if (hint.kind === 'md' && size <= MAX_DOC_BYTES) return { kind: 'md' };
  if (hint.kind === 'html') return size <= MAX_HTML_BYTES ? { kind: 'html' } : { kind: 'note', why: 'big', limit: MAX_HTML_BYTES };
  if (hint.kind === 'image') return size <= MAX_IMAGE_BYTES ? { kind: 'image' } : { kind: 'note', why: 'big', limit: MAX_IMAGE_BYTES };
  const head = await read(SNIFF_BYTES);
  if (!looksText(head, head.length >= size)) return { kind: 'note', why: 'binary' };
  if (size > TEXT_MAX_BYTES) return { kind: 'note', why: 'big', limit: TEXT_MAX_BYTES };
  return hint.kind === 'code' ? { kind: 'code', lang: hint.lang, label: hint.label } : { kind: 'text' };
}

module.exports = {
  MD_FILE_RE, HTML_PAGE_RE, IMAGE_FILE_RE, MAX_DOC_BYTES, MAX_HTML_BYTES, MAX_IMAGE_BYTES, TEXT_MAX_BYTES, SNIFF_BYTES,
  BY_EXTENSION, BY_NAME, BINARY_EXTENSIONS, SECRET_NAMES, SECRET_WORDS, SECRET_WORD_EXTENSIONS, SECRET_EXCEPTIONS, SECRET_FOLDERS,
  kindOfName, secretName, secretPath, looksText, judge,
};
