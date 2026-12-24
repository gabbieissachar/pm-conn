# Conn

Native Mac workspace app (Swift, SwiftUI with AppKit, SwiftPM, no Xcode project), plus the transcript reader (`setup/transcript-reader/`, Node and Python), the Herdr organizer (`setup/herdr-organizer/`) and the Herdr tools (`setup/herdr/`). `README.md` says what each folder is.

## Every change
- Reproduce a bug first, the way a person meets it, then fix it.
- Commit by explicit path, never `git add -A` or `git add .`.
- Plain words and short sentences in docs, UI text and commits. No em dash.
- This repository is public. Nothing in it may hold personal data, a company's name or data, a host name, a secret or text from a real session: not in code, tests, docs or commit messages. Test data is invented.
- Commit with a GitHub noreply address. `git config core.hooksPath .githooks` turns on the check before each push; CI runs it again.
- Code that is not for everybody is an optional part, as added files (`docs/EXTENDING.md`). Shared code never names a part.

## Safety
- Never send to or type into a real Herdr pane from a test. Use `./run.sh --fixture` and the fake Herdr of each test suite.
- The reader (port 8768) and the organizer (port 8767) may be running for real on a developer's Mac. A test takes a free port and a temporary home.
- Some suites write files shaped like keys, passcodes or sign-in files into a temporary folder. Security software on a managed computer can take them for an attack. `setup/node/test.sh` leaves those suites out and names them (`NEVER_RUN`); CI runs them on a throwaway machine.
- A scripted launch of the app uses background mode: no window that takes focus, no synthesised input.

## Checks
- `./test.sh` (Swift), `bash setup/node/test.sh all` (reader, organizer, Herdr tools), `python3 -m unittest discover -s setup/transcript-reader/store/tests` (the reader's store), `node --test tools/page-data-parity.test.js tools/page-tokens.test.js tools/parity-manifest.test.js`.
- `.github/workflows/ci.yml` runs all of them.
- A change to what the app draws or does: `./build.sh`, then `./run.sh --fixture --ui-check`. `.github/workflows/ui.yml` runs it on GitHub's Mac, started by hand for a branch: `gh workflow run ui.yml --ref <branch>`. It is red only for a check that `main` passes there.
