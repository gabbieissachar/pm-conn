# The reader store

One SQLite file with every agent session on this machine: Claude Code (each `~/.claude*` folder), Codex, Copilot and Pi. It also keeps which Herdr pane ran which session. Agents' own logs are deleted after a while; the store keeps what was in them.

Needs Python 3.11 or later, and nothing else. A backup also needs `age` or `gpg`.

## Run it

```
python3 setup/transcript-reader/store/reader_store.py --help
python3 setup/transcript-reader/store/reader_store.py init       # the store and a default settings.json
python3 setup/transcript-reader/store/reader_store.py scan       # one pass over every log
python3 setup/transcript-reader/store/reader_store.py run        # the service that keeps it up to date
python3 setup/transcript-reader/store/reader_store.py status     # heartbeat and counters
python3 setup/transcript-reader/store/reader_store.py search some words
python3 setup/transcript-reader/store/reader_store.py forget <session>
```

The store is in `~/.config/conn-transcript-reader/store/`, outside the repository on purpose. `CONN_READER_STORE_DIR` names another folder, for a test. Every file is readable by you alone.

## What to know

- **One writer.** Only `scan` and `run` write sessions, under one lock. Everything else opens the file read only.
- **Other programs read the views** (`v1_sessions`, `v1_turns`, `v1_live_bindings`, `v1_ingest_status`, `v2_sessions`, `v2_turns`), not the tables. A change to a view's columns is a new version beside the old one.
- **A file is one transaction**: a process killed anywhere leaves the store as it was before that file began.
- **A deleted log keeps its rows.** `forget` removes a session everywhere and leaves a mark, so that the next pass does not read it again. Older backups still hold it.
- **It holds what the agents saw.** The arguments and the result of each tool call are kept for 180 days (`toolio_retention_days`), cut at 8,000 characters each. That can be the text of a file an agent read. A call that touched a dotfile or a credential path keeps no text.
- **Masking is a net, not a promise.** `rstore/mask.py` replaces what looks like a secret before a row is stored. It does not look for personal data.
- **More capture is off** until you install it: `reader_store.py capture-install` shows the harness settings that would send telemetry and hooks to the store, and `apply --go` writes them.
- **Backup.** `reader_store.py backup` copies the store, encrypts the copy and leaves it in `backup-staging/`. With `drive_folder` set it also copies the encrypted file there, if `drive_allow_any` is set too.
- **launchd.** `reader_store.py launchd` prints the two agents and the commands that would install them, and runs none of it.

## Scope and optional parts

The one policy here is "everything". An optional part may add another in `rstore/parts/<name>.py`; see [docs/EXTENDING.md](../../../docs/EXTENDING.md). A policy whose part is not in use stops the store with a message. It is never read as "everything".

## How the list rule of the masking works

`mask.py` reads lists and maps under a name that looks like a credential, and masks the values in them. Two of its cases are written here in long lines, because a long line is where the rule once went wrong and a test runs it over this file.

A list opened in an inline code span on a long line ends at the span. A document that writes one paragraph on each line can say that a setting such as `API_KEYS = [` opens a list, and go on for thousands of characters after it. The first version of the rule looked for the closing bracket, found one several paragraphs further down, and took everything between two apostrophes on the way for a value of the list: words of ordinary prose were replaced by a mask. The backticks of a long line cannot be paired with certainty, so the rule uses one local reading that needs no pairing. The span holds only the name and its separator, its closing backtick follows the opening bracket within three characters, and what comes after the backtick is prose and not another item, which would start with a quote, a bracket, a comma or a backtick. Anything else is read as a list that never closed.

A closing bracket on a later line never stretches a list that was read as unclosed. The closer searches of one text share a budget, a floor plus eight times the length of the text, so a file with four thousand lines of `API_KEYS = [` costs a fraction of a second and not many. When the budget cuts a search short, the rule errs on the side of masking: the following lines that start with a quote or a closing bracket are treated as items of the list. Values are masked and prose is kept, but when the two cannot be told apart the text is masked. A bullet of plain words under a heading that names a credential is therefore shown as a mask, which loses a line of instructions on the screen and nothing else, because the log itself is not changed.

## Tests

`python3 -m unittest discover -s setup/transcript-reader/store/tests` (about 1,500 tests; 15 minutes or more). They use invented logs, a fake Herdr, a fake keychain and a `gpg` keyring in a temporary folder.
