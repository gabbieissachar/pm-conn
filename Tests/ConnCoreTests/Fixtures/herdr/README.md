# Recorded Herdr traffic

One folder per Herdr version and protocol (`<version>-p<protocol>`). Each holds what that Herdr said, line by line, in a throwaway lab session whose pane ran a fixed script of made-up text (`tools/herdr-stream-lab/lab-screen.py`). `HerdrReplayTests` replays every folder here against the pane stream, the store and the compatibility check, so a Herdr version that breaks a decode fails a test on the day it is recorded (ROADMAP L20).

| File | What it is |
|---|---|
| `status.json` | the output of `herdr status --json` |
| `snapshot.json`, `snapshot-after.json` | the `session.snapshot` reply before and after the lab agent's state changed |
| `events.jsonl` | the answer to `events.subscribe`, then the events of the change |
| `stream.jsonl` | the pane stream (`herdr terminal session observe`): one full frame, then the changed-row frames of the script's updates |
| `screen.txt` | Herdr's own `pane.read` of the visible screen at the end: what the replayed stream must end on |
| `manifest.json` | version, protocol, pane and its size, counts, the agent's state before and after |

## Record the next version

After a Herdr update, in this repository:

```
swift build --product ConnStreamTest
HERDR_LAB_HELPER=<firstmate>/bin/fm-herdr-lab.sh tools/herdr-stream-lab/run-lab.sh record --out <scratch folder>
```

Copy the new `<version>-p<protocol>` folder here and run `./test.sh --filter HerdrReplayTests`. A new protocol fails the tie test until `HerdrCompatibility.testedProtocols` names it, which is the point: the day a version is recorded and passes is the day it counts as checked.

## Rules

- Only a lab session is recorded, never a real one: frames hold pane text. The recorder refuses any session that is not named `fm-lab-...`.
- No recording may name a person. The recorder refuses to write when a frame or the screen holds the login name, the host name or the home folder, and replaces them in the structured files. Frames are never rewritten.
- The files are exactly what Herdr printed (apart from that replacement), so they are not edited by hand.

## What a replay proves and does not

It proves that this app's decoders still read what that Herdr version sends: the frame lines, the geometry and sequence numbers, the screen the engines end on, the snapshot and event shapes the store reads, and the status the compatibility check reads. It does not prove timing, how a real agent's screen looks, or anything about a Herdr version nobody recorded.
