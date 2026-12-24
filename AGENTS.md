# Conn

Native Mac workspace app (Swift, SwiftUI with AppKit, SwiftPM, no Xcode project), its tests, and what those read. `README.md` says what each folder is.

## Every change
- Reproduce a bug first, the way a person meets it, then fix it.
- Commit by explicit path, never `git add -A` or `git add .`.
- Plain words and short sentences in docs, UI text and commits. No em dash.
- This repository is public. Nothing in it may hold personal data, a company's name or data, a host name, a secret or text from a real session: not in code, tests, docs or commit messages. Test data is invented.
- Commit with a GitHub noreply address. `git config core.hooksPath .githooks` turns on the check before each push; CI runs it again.
- Code that is not for everybody is an optional part, as added files. Shared code never names a part.

## Safety
- Never send to or type into a real Herdr pane from a test. Use `./run.sh --fixture` and its fake Herdr.
- The local servers Conn shows (ports 8768 and 8767) may be running for real on a developer's Mac. A test takes a free port and a temporary home.
- A scripted launch of the app uses background mode: no window that takes focus, no synthesised input.

## Checks
- `./test.sh`, the Swift tests. `.github/workflows/ci.yml` runs them and builds the app.
- A change to what the app draws or does: `./build.sh`, then `./run.sh --fixture --ui-check`. `.github/workflows/ui.yml` runs it on GitHub's Mac, started by hand for a branch: `gh workflow run ui.yml --ref <branch>`. It is red only for a check that `main` passes there.
