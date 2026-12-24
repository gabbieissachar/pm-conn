# Conn

A native Mac workspace app for people who run many coding agents at once. One window holds the agents' terminal panes, a reader for their conversations and a plain text and markdown editor.

Conn is a client of [Herdr](https://herdr.dev), the server that keeps the agents' panes alive. Quitting Conn stops no agent.

It was built for one person's own setup. This repository holds the app, its tests and what they read, so that they can be built and tested on GitHub's Macs. The reader's and the organizer's local servers, which the app shows as web pages when they run, are not here.

## What is here

| Folder | What |
|---|---|
| `Sources/`, `Tests/` | The app (Swift, SwiftUI with AppKit) and its tests |
| `Resources/` | The icon, the pages and the made-up data of the stand-in mode |
| `phone/` | A small iPhone app around the native reader |
| `tools/` | Builds and checks |
| `setup/transcript-reader/` | The Markdown library the app carries, and the made-up answer sheets a test reads |

## Build and run

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Xcode works too. Some dictation features need macOS 26.

```
./build.sh                 # build/Conn.app; about 5 minutes the first time
./run.sh --fixture         # the app with a stand-in Herdr and invented agents: the way to look around without Herdr
./run.sh                   # the app on the Herdr session running on this Mac; it only watches
./run.sh --write NAME      # the same, and messages may be sent to that session
./test.sh                  # the unit tests
./run.sh --fixture --ui-check   # scripted checks inside the running app
```

`./build.sh` signs the app with a certificate named "Conn Local Signing" when your keychain has one, else ad hoc. With ad hoc signing macOS asks for its privacy permissions again after each build. There is no notarized download.

The first build fetches SwiftTerm at the revision pinned in `tools/deps.lock`.

## Optional parts

A build can carry code that is not for everybody, as added files only. `CONN_PARTS=Name ./build.sh` includes the part `Name`; without it a build has none, and this repository has none to include.

## Safety

- Conn watches by default. It types into an agent's pane only in a session you turned sending on for.
- Everything Conn keeps is on your own disk.

See [SECURITY.md](SECURITY.md) to report a problem.

## Reading the code

Comments give the reason for a rule, and often a date, a decision letter or an id such as `N133` or "slice Q4". Those point to planning notes that are not published. Some comments name files that are not here, such as `ROADMAP.md` or the reader's own (`setup/transcript-reader/api.js`), for the same reason. The comment itself should be enough; if one is not, open an issue.

"Firstmate", "big-boss", "leader", "captain" and "crew" are words of the agent setup Conn was built around: one agent supervises others, and the captain is the person.

## Licence

MIT, see [LICENSE](LICENSE). Third-party code and its licences: [THIRD-PARTY.md](THIRD-PARTY.md).
