# Conn

A native Mac workspace app for people who run many coding agents at once. One window holds the agents' terminal panes, a reader for their conversations, an organizer for their workspaces and a plain text and markdown editor.

Conn is a client of [Herdr](https://herdr.dev), the server that keeps the agents' panes alive. Quitting Conn stops no agent.

It was built for one person's own setup and is published as it is. Expect names, defaults and habits that fit that setup.

## What is here

| Folder | What |
|---|---|
| `Sources/`, `Tests/` | The app (Swift, SwiftUI with AppKit) and its tests |
| `setup/transcript-reader/` | The transcript reader: Claude Code, Codex and Copilot session logs read back as conversations in a web page (Node and Python) |
| `setup/herdr-organizer/`, `apps/` | The organizer: a page over Herdr's workspaces, tabs and panes (Node) |
| `setup/herdr/` | Command line tools that save, restore and move agent sessions (Python) |
| `setup/node/` | The reader and the organizer on a second, shared machine |
| `phone/` | A small iPhone app around the native reader |
| `tools/` | Builds, checks and test labs |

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

## The reader and the organizer

Both are local servers that Conn shows as web views. They also work in a browser.

```
bash setup/transcript-reader/serve.sh          # the reader, http://localhost:8768
bash setup/organizer-serve.sh                  # the organizer, http://localhost:8767
```

They need Node and Python 3 and no packages from either (CI runs them on Node 24). The reader's store, which is optional, needs Python 3.11 or later. Each folder has a README.

The organizer's Context tab shows the Codex credits you used this week and this month. To see the month as a share of your own limit, write it in `~/.config/conn/codex-credits.json`, for example `{"month_limit": 5000}`.

## Optional parts

A build can carry code that is not for everybody, as added files only. `CONN_PARTS=Name ./build.sh` includes the part `Name`; without it a build has none, and this repository has none to include. [docs/EXTENDING.md](docs/EXTENDING.md) says how to write one.

## Safety

- Conn watches by default. It types into an agent's pane only in a session you turned sending on for.
- The reader and the organizer listen on this Mac's loopback address. Their phone listeners are off until you turn them on, and then need a passcode and Tailscale.
- Everything Conn and the reader keep is on your own disk.

See [SECURITY.md](SECURITY.md) to report a problem.

## Reading the code

Comments give the reason for a rule, and often a date, a decision letter or an id such as `N133` or "slice Q4". Those point to planning notes that are not published. Some comments name files such as `ROADMAP.md` or `DESIGN.md` for the same reason. The comment itself should be enough; if one is not, open an issue.

"Firstmate", "big-boss", "leader", "captain" and "crew" are words of the agent setup Conn was built around: one agent supervises others, and the captain is the person.

## Licence

MIT, see [LICENSE](LICENSE). Third-party code and its licences: [THIRD-PARTY.md](THIRD-PARTY.md).
