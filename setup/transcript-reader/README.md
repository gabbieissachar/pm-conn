# Transcript reader

Reads the session logs of Claude Code, Codex and GitHub Copilot CLI back as conversations in a web page, and lets you answer a reply in the agent's own Herdr pane. A Copilot session is read only.

## Run it

```bash
python3 setup/transcript-reader/reader.py add <session id, its first 8 characters, or a Herdr pane label>
python3 setup/transcript-reader/reader.py          # builds every listed session, starts the server, prints the links
bash setup/transcript-reader/serve.sh status       # also start, stop, restart, passcode, cert
```

- The server listens on `http://localhost:8768`. `CONN_READER_PORT` names another port, for `reader.py` and `serve.sh` alike.
- Open the printed link in Chrome or in the VS Code Integrated Browser. The page refuses to be shown in a frame.
- `reader.py` also has `remove`, `list`, `panes` (the live panes to pick from) and `adopt`.
- A page that is open refreshes itself when a listed session writes. It sends to a pane only on a Send click, after the server has checked that this pane still runs that session, and never into an agent that waits at a prompt.
- Everything built goes to `out/`, which git ignores.

## The parts

| Page or part | What | Switch |
|---|---|---|
| `out/prototype.html` | The full page, every listed conversation in one file | on |
| `out/live/index.html#s=<id>` | The lite page: one conversation, for a phone and for Conn's Watch columns | on |
| Phone access | The same server on the Mac's Tailscale address, with a passcode: `serve.sh passcode`, then `serve.sh restart --tailnet` or `--tailnet-https` | off |
| Permission asks | A Claude Code dialog shown on the page and answered there: `CONN_READER_PERMISSIONS=1` and `hooks/permission-hook.py install --config-dir <folder>` | off |
| Tasks board | [board/README.md](board/README.md) | off |
| Reader store | One SQLite file of every session: [store/README.md](store/README.md). `CONN_READER_STORE_API=1` serves from it | off |
| Other machines | Conversations of a second machine through one SSH forward: [setup/node/README.md](../node/README.md) | off |

## A reply card names its turn

A host that lands a column on the latest finished reply (Conn's Watch focus toggle) needs the id of that reply's turn. Every reply card carries it as one attribute, on the full reader page and the lite page alike:

```html
<div class="reply" data-turn="<turn id>" ...>
```

- **`data-turn`** is the turn's own id: the session log's record id on the full and lite pages (the same id `#s=<session>&m=<turn id>` takes, see "Links to one message"). It is on every reply card the page draws for a turn that has an id, whether or not the reply is pinned, hidden, clipped or open. A message of the captain's (`.input`) has none: the attribute names replies only.
- **The latest reply** is the last `.reply[data-turn]` in `#main`: `[...document.querySelectorAll('#main .reply[data-turn]')].pop().dataset.turn`. Cards are in conversation order, and a page that redraws one conversation (a new build, a streaming reply) keeps the same ids, so the value can be read at any time and compared with the one read before.
- **`data-rq`** is the reply's queue key (`<turn id>:reply`, the same string as `data-msg`) on the full and lite pages' reply cards, with a Queue pill; a queued card also carries the class `queued`. A host should read `data-turn`; this is the page's own.
- **`data-msg` is unchanged**: `<turn id>:reply`, the pin's key, on the full and lite pages. It stays what it was, an undocumented detail a host should leave behind: read `data-turn`.

Checked in headless Chrome by `e2e/reply-turn-check.js` (full and lite pages: every card has one, none repeated, `data-msg` is `data-turn` plus `:reply`, inputs have none, the last card is the latest reply, a fresh load names the same turns).

## Markdown files open in an editor

A markdown file can be opened in an editor from two places, and both are drawn as an element a host can find by one selector, so Conn (or any web view that hosts the reader) can open the file in its own Editor view while a plain browser still does something useful.

### The contract for a host: `.file-ref[data-path]`

In short: a link is `a.file-ref[data-path]`, the Documents view's button is `button.file-ref[data-path]`, and a click on either is a host's to take.

| Where | Element | Always carries |
|---|---|---|
| An **absolute `.md` path in a reply** (in prose, or alone in an inline-code span) | `<a class="file-ref" data-path="/abs/path.md" href="…">` | `data-path`: the absolute path, as written in the reply |
| The **Documents view** of a markdown file the reader lists | `<button class="btn file-ref" data-path="/abs/path.md" type="button">Open in editor</button>` | `data-path`: the file's absolute path on disk |

A host handles a click on `.file-ref[data-path]` anywhere in the reader page and the lite page (the full reader and Watch web views): read `element.closest('.file-ref[data-path]').dataset.path`, open that file in its editor and call `event.preventDefault()`. Nothing else is needed:

- the page looks at `event.defaultPrevented` **after** the event has gone by every listener (a zero-delay timeout), so a host listener registered before or after the page's own, in the capture or the bubble phase, has the last word; the page then does nothing more;
- the contract is only those two names and the one attribute; the link's `href`, `title` and text may change.
- **a file of another machine is not part of the contract** (S3, "Send and files across machines"): the path of a conversation of another machine names a file on that machine, and the same words name another file here. The page links it only when that machine's own build lists the file, and then as `a.file-ref[data-machine][data-remote-path]` with **no `data-path`**, its `href` the Documents view of the qualified id (`#s=<session>&d=<machine>.<id>`); the Documents view draws no "Open in editor" button for it. A host that reads `.file-ref[data-path]` therefore never sees it, and one that is told about `data-machine` (Conn's click handlers) skips it too.

What counts as a path in a reply (`prototype/filerefs.js`, `filerefs.test.js`): it starts at `/` and ends in `.md`, with no `..`, `.` or empty segment; the character before the first `/` is not a word, a path or a web address (`https://x/y.md` is a web address, `~/x.md`, `docs/x.md` and `./x.md` do not say which file); a line number or anchor after it (`/a/b.md:12`, `#top`) is not part of it, and `plan.md.bak` or `plan.mdx` is another name. Prose, and an inline-code span that is the path and nothing else, link; a command that holds a path (`` `cat /a/b.md` ``) and a fenced code block do not. Only replies link (a message from you or Firstmate is not touched, and neither is a markdown file's own text in the Documents view).

### With no host (a plain browser)

- **A link** keeps the reader's own behaviour: a file the reader lists as a document opens in the Documents view (the link's `href` is that address, `#s=<session>&d=<document>`, followed in place) and any other path opens in VS Code (`vscode://file/<path>`). The hosted copy links only the documents it holds, since it is not on the machine the paths are on.
- **The button** opens `vscode://file/<path>` (each segment encoded). It is on the served page only, for a markdown file with a path (never a sketch or a picture, which are not text to edit).

Checked in headless Chrome by `e2e/file-ref-check.js` (which paths link and which do not; the host's `preventDefault` gets each path and nothing moves; a listed file opens in the Documents view; the button's `vscode://file/<path>` is caught by the Navigation API before it leaves the page, so no editor starts; no button on a page; the lite page draws the same links).

## The hosted copy

`sync.py --build-only` writes a second form of the pages to `out/hosted/`: a shell page and one file for each conversation. `sync.py --seal` redacts secrets (`redact.py`), encrypts each file with a key made from your passphrase (AES-256-GCM, PBKDF2) and writes the result to `out/bucket/`, so that a folder or a bucket that holds it cannot read it. The browser opens it with the passphrase.

Nothing here uploads anything: both forms stay on this machine. A message sent from such a page waits in the copy's folder until this machine runs `sync.py` or `drain.js`, which make the same checks as a normal Send. `sync.py --help` lists the rest.

Read the terms of your employer and of your agents' providers before you put a sealed copy anywhere else: it holds whole conversations.

## Tests

`bash setup/node/test.sh all` runs the suites that are safe on any machine. It leaves out those that write files shaped like keys, passcodes or sign-in files, and names them (`NEVER_RUN`): read one before you run it. The checks in `e2e/` need Chrome and `chrome-devtools-axi`, and are run by hand.
