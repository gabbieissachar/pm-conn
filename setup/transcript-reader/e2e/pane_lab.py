#!/usr/bin/env python3
"""Builds a lab copy of the reader with a Herdr that runs several agent panes, for the browser checks of picking a session and of a /clear
(session-pick-check.js and clear-reconnect-check.js run this).

  python3 setup/transcript-reader/e2e/pane_lab.py <folder>

Under <folder> it makes a home folder (HOME for everything run there) holding made-up session logs, a copy of this reader's code with its own
out/ (so the owner's pages, servers and reading list are never touched), a fake Herdr (fake-herdr-world.js, whose world is <folder>/world.json),
and the page built from the logs by that copy's reader.py. No real session log, Herdr, port or pane is read, written or sent to.

The world is the shape that went wrong on the owner's machine: panes of three kinds of agent in one Herdr session, several of them
reported by Herdr WITHOUT a session id, two of those in one working folder.

  tab "cp-calendar-learning"        a Copilot CLI pane          (no Herdr session id; the process log names the session)
  tab "cp-calendar-search"          Claude under another config folder (~/.claude-personal; no id), and a shell pane beside it
  tab "cp-forecast-tool"            Claude under ~/.claude, the same working folder as the one above (no id); its latest reply is a
                                    keyed-answer reply with a Key | Call | Recommended table (answer-sheet-fixtures/)
  tab "fm-acmeo-wrong-line-split-fix"  a Codex pane             (no id; mapped by its working folder)
  tabs "crew-1" .. "crew-8"         Claude panes whose session id Herdr does know

Every agent process is a `sleep` the lab starts (its pid goes in the records the reader reads, so it counts as alive); the driver stops them.
Replies are timed so the four panes above sit in the middle of the picker, and crew-8 is the oldest, last in the list.

Each Claude pane names its session log in the world (log_file), so a message the reader sends gets the user record Claude Code would write for it (fake-herdr-world.js), and a
check of Send sees it arrive, as the reader's own Send now reads the log to know. <folder>/control.json can say {"swallow_prompt": true} (the pane takes a message and writes nothing: a lost one) or
{"screen": [...]} (what `herdr agent read` shows, for a choice prompt on screen).

LAB_FILLERS=<n> adds n more listed conversations without a pane, and LAB_BIG_EXCHANGES=<n> makes each crew conversation n exchanges long, so a
check can run at the size of the owner's reading list (about 90 conversations, the biggest about 900 exchanges).

LAB_REFS=1 makes crew-1's latest reply name other sessions (its tab labels, a role, an id), for the session-reference links.

LAB_LEADER=1 makes crew-1 a leader's conversation (its working folder is a made-up Firstmate home, <home>/fm-leader, with a backlog of thirteen tasks): 38 turns that
name those tasks by id, wake up for them, point at replies, run fleet commands, and touch none, for the task menu (task-tags-check.js).

LAB_LINKS=<text> makes crew-1's latest reply that text (markdown, so a link in it is a link), for the checks of a link in a reply that points at the
reader's own address (reply-address-check.js).

LAB_DOCS=<n> writes n markdown files (a few headings each, long enough to scroll) and one HTML page into <home>/lab-docs/ and makes crew-1's latest reply
name them, so its Documents view lists them.

LAB_HTML_PAGES=<path>[:<path>...] (with LAB_DOCS) copies each of those HTML files into <home>/lab-docs/ as well and has the reply name them too, for the checks of a passage
selected in an HTML file (html-comment-check.js); the source files are only read.

LAB_COMPACT=1 makes crew-1 a conversation that was compacted once: two replies that ask questions come before the compaction (the session holds only a summary of
them, so a comment on one says where its log is and what it asked) and the latest reply, which also asks, comes after it (the session still holds it), for the batch of
comments on one reply (reply-batch-check.js).

LAB_COMMANDS=1 gives crew-1's latest reply six shell steps (a command with ;, && and pipes in the shape of a real one, a plain one, a heredoc, quoted
; and |, a subshell and a long path), for the step sheet's Format button (step-format-check.js).

LAB_NOTES=1 makes crew-1 a conversation whose turns have messages between their tool calls (the agent's messages drawn as messages, notes-flow-check.js), all of it
invented: a finished turn with 11 messages and a closing reply (the cap of 8, "3 earlier messages"), a finished turn with 3 messages and a closing reply, and a run that is
still going with no reply: a first message, then two typed while the agent was busy, the last in the shape the owner reported (22 calls with 6 messages between them, in runs of
7, 3, 6, 3, 2 and 1). notes_log() writes the records; NOTES_TEXTS and NOTES_RUNS are what the check reads back.

LAB_BURST=<n> makes crew-1 a conversation in which n replies arrive at once (the reply queue, reply-queue-check.js): a leader's session when its workers
all report in the same few minutes, one question and one reply every 12 seconds, the newest 30 seconds old, a few of them asking something of the owner.
burst_more() appends more of them to the log while a page has it open.

LAB_FLEET=1 adds four fleet roles to the fake Herdr as tabs named by their role (big-boss with no agent in it, leader-demo and leader-ops running Claude, leader-platformkit
running Codex), as the owner's leader-space workspace has them, for the roles the @ list adds to the registered names (mention-fleet-check.js). The lab's fm-session never
lists a role, as the real one refuses those names.

LAB_REGISTERED=<n> adds n more sessions (lab-session-01 ...) to the registry the lab's fake fm-session lists, for the @ list of the message box (mention-check.js): a
long list, which scrolls. The lab always has a fake `fm-session` first on PATH (a script that prints <folder>/registered.json for `list --json` and refuses anything
else), so the real registry is never read; a check rewrites that file to change what the server's next reading sees, writes <folder>/registered.delay (seconds) to make a
reading slow as the real one is on a busy machine (mention-slow-check.js), and lists the readings begun in <folder>/registered.calls (the time, in seconds, on a line for each).

Prints one JSON line: what the driver needs.
"""

import json
import os
import shutil
import stat
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
READER = HERE.parent
NOW = time.time()

COPILOT = "c0c0c0c0-0001-4000-8000-000000000001"
SEARCH = "5ea5c500-0002-4000-8000-000000000002"   # Claude under ~/.claude-personal
TOOL = "700100aa-0003-4000-8000-000000000003"      # Claude under ~/.claude, same folder as SEARCH
CODEX = "c0de0000-0004-4000-8000-000000000004"
CREW = [f"c4e70000-{n:04d}-4000-8000-{n:012d}" for n in range(1, 9)]

KEYED_REPLY = READER / "answer-sheet-fixtures" / "key-call-recommended-table.md"
# LAB_REFS=1: crew-1's latest reply names other sessions the way a leader's replies do (invented text), for the session-reference links
# (session-ref-check.js). One reference of each kind that links, and each kind that must stay text.
REFS_REPLY = """Restore check: this is the time-limited item. The worker is waiting in its tab, cp-calendar-search.

- Ask `fm-acmeo-wrong-line-split-fix` or crew-3 about it; the log is {crew}.
- `herdr pane list cp-forecast-tool` is a command, so it stays a command.
- The tab fm-no-such-tab-anywhere is not on the reader, and crew-1 is this very conversation.
- Notes are in /lab/crew-3/notes.md and crew-3.md, and a longer name, cp-calendar-search-two, is another thing.
"""
# LAB_COMMANDS=1: shell commands in the shapes the owner's transcripts have (invented names and paths), one step each.
LAB_COMMANDS = [
    "cat /lab/home/.claude/projects/-lab-workspace-firstmate/memory/usage-notes.md; cd /lab/home/treehouse/1/firstmate && grep -rn -i \"backup\" data/captain.md data/learnings.md config 2>/dev/null | cut -c1-300 | head -20; fm-who list 2>&1 | head -20; fm-session list 2>&1 | head",
    "ls -la /lab/crew-1",
    "cat > /lab/crew-1/notes.txt <<'EOF'\nfirst line; with | pipe && more\nsecond line\nEOF\ncat /lab/crew-1/notes.txt | wc -l",
    "echo \"a;b | c && d\" && echo 'x || y' | sed 's/x/z/' || true",
    "(cd /lab/crew-1 && make build) | tee /lab/crew-1/build.log; echo $(ls /lab/crew-1 | wc -l) files",
    "python3 /lab/workspace/some/very/long/directory/name/for/a/script/that/keeps/going/and/going/transcript_reader_build_prototype_with_a_long_name.py --out /lab/workspace/another/long/directory/name/out.html && echo built",
]
WORK = "/lab/personal-work"
SPLIT = "/lab/split-fix"


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat().replace("+00:00", "Z")


def claude_log(path, name, minutes_ago, cwd, latest=None, exchanges=2, commands=None):
    """A Claude Code session log with `exchanges` exchanges (two by default) whose last reply is `minutes_ago` old (`latest` is that reply's text, when given)."""
    at = NOW - minutes_ago * 60
    earlier = []
    for n in range(exchanges - 2):
        base = at - 3600 - (exchanges - n) * 30
        earlier += [
            {"type": "user", "uuid": f"u-{name}-e{n}", "timestamp": iso(base), "cwd": cwd, "message": {"role": "user", "content": f"Earlier question {n} in {name}"}},
            {"type": "assistant", "timestamp": iso(base + 10), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": f"Earlier answer {n} in {name}. " + "A sentence of the answer. " * 20}]}},
        ]
    records = earlier + [
        {"type": "user", "uuid": f"u-{name}-1", "timestamp": iso(at - 20), "cwd": cwd, "message": {"role": "user", "content": f"First question in {name}"}},
        {"type": "assistant", "timestamp": iso(at - 15), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": f"First answer in {name}."}]}},
        {"type": "user", "uuid": f"u-{name}-2", "timestamp": iso(at - 10), "cwd": cwd, "message": {"role": "user", "content": f"Second question in {name}"}},
        {"type": "assistant", "timestamp": iso(at), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": latest or f"Latest answer in {name}."}]}},
    ]
    if commands:
        # Shell steps inside the latest reply: each a tool_use and its result, in the second before the reply's closing text.
        steps = []
        for k, command in enumerate(commands):
            block = {"type": "tool_use", "id": f"cmd{k}", "name": "Bash", "input": {"command": command, "description": f"Run step {k + 1}"}}
            steps.append({"type": "assistant", "timestamp": iso(at - 8 + k * 0.1), "cwd": cwd, "message": {"role": "assistant", "content": [block]}})
            steps.append({"type": "user", "timestamp": iso(at - 7.9 + k * 0.1), "cwd": cwd, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"cmd{k}", "content": "ok"}]}})
        records = records[:-1] + steps + records[-1:]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (at, at))


def compact_log(path, cwd, latest=None):
    """A Claude Code session log that was compacted once (LAB_COMPACT): two questions and the replies to them, the summary a compaction leaves, and one more exchange. The two
    replies before the compaction ask something; the latest reply (`latest` when given) does too."""
    at = NOW - 300
    def user(text, ago, n):
        return {"type": "user", "uuid": f"u-compact-{n}", "timestamp": iso(at - ago), "cwd": cwd, "message": {"role": "user", "content": text}}
    def say(text, ago):
        return {"type": "assistant", "timestamp": iso(at - ago), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}
    records = [
        user("Plan the Kitchen rollout", 3000, 1),
        say("The rollout plan is drafted. Two things are open.\n\n- Which room goes first, Kitchen or Hallway?\n- Should the old lamp stay up during the switch?\n\nI would start with Kitchen.", 2990),
        user("Kitchen first, and drop the lamp", 2700, 2),
        say("Kitchen is first and the lamp goes.\n\n- Do you want the launch note in English only?\n- Who signs off, Ada or Lee?\n\nI have the note ready for both.", 2690),
        user("This session is being continued from a previous conversation that ran out of context. The summary below covers the earlier portion of the conversation.", 2000, 3),
        say("Resumed from the summary: Kitchen first, no lamp.", 1990),
        user("What is next?", 600, 4),
        say(latest or "Next is the launch note.\n\n- Which tone do you want, formal or friendly?\n- Should it go out on Monday?", 0),
    ]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (at, at))


def copilot_session(home, sid, minutes_ago, cwd):
    at = NOW - minutes_ago * 60
    stamp = lambda s: iso(at + s)
    records = [
        {"type": "session.start", "id": "e1", "parentId": None, "timestamp": stamp(-20), "data": {"sessionId": sid, "version": 1, "producer": "copilot-agent", "context": {"cwd": cwd}}},
        {"type": "user.message", "id": "e2", "parentId": None, "timestamp": stamp(-10), "data": {"content": "Question in the copilot pane", "transformedContent": "x\n\nQuestion in the copilot pane", "messageId": "00000010-0000-4000-8000-000000000000", "delivery": "idle", "attachments": []}},
        {"type": "assistant.message", "id": "e3", "parentId": None, "timestamp": stamp(0), "data": {"messageId": "a-1", "model": "m", "content": "Answer in the copilot pane.", "toolRequests": [], "turnId": "0", "phase": "final_answer"}},
    ]
    folder = home / ".copilot" / "session-state" / sid
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "events.jsonl").write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(folder / "events.jsonl", (at, at))


def codex_rollout(home, sid, minutes_ago, cwd):
    at = NOW - minutes_ago * 60
    message = lambda role, kind, text, s: {"type": "response_item", "timestamp": iso(at + s), "payload": {"type": "message", "role": role, "content": [{"type": kind, "text": text}]}}
    records = [
        {"type": "session_meta", "timestamp": iso(at - 20), "payload": {"id": sid, "session_id": sid, "cwd": cwd, "source": "cli"}},
        message("user", "input_text", "Question in the codex pane", -10),
        message("assistant", "output_text", "Answer in the codex pane.", 0),
    ]
    folder = home / ".codex" / "sessions" / "2026" / "11" / "05"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"rollout-2026-11-05T10-00-00-{sid}.jsonl"
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (at, at))


def lab_docs(home, count):
    """`count` markdown files of invented text under <home>/lab-docs/, each with six headings, and one HTML page; the paths."""
    folder = home / "lab-docs"
    paths = []
    if count:
        folder.mkdir(parents=True, exist_ok=True)
        sketch = folder / "sketch.html"  # a page, named first: it has no contents list
        sketch.write_text("<!doctype html><title>Sketch</title><body style=\"font-family:sans-serif\"><h1>A sketch</h1><p>Invented page for the lab.</p></body>\n", encoding="utf-8")
        paths.append(str(sketch))
        for source in filter(None, os.environ.get("LAB_HTML_PAGES", "").split(os.pathsep)):
            copy = folder / Path(source).name
            copy.write_bytes(Path(source).read_bytes())
            paths.append(str(copy))
    for n in range(1, count + 1):
        folder.mkdir(parents=True, exist_ok=True)
        parts = [f"# Notes {n}\n\nA short opening for notes {n}.\n"]
        for h in range(1, 7):
            parts.append(f"## Part {h} of notes {n}\n\n" + "\n\n".join(f"A paragraph of invented text in part {h}, line {k}. " * 6 for k in range(4)) + "\n")
            parts.append(f"### Detail {h}.1\n\nA closing paragraph of detail {h}.1. " * 3 + "\n")
        path = folder / f"notes-{n}.md"
        path.write_text("\n".join(parts), encoding="utf-8")
        paths.append(str(path))
    return paths


LEADER_BACKLOG = """# Backlog

## In flight
- [ ] bx-39-specs-task - Write the BX-39 specs (repo: base) (kind: task)
- [ ] kx-50-finish-flow - Finish the KX-50 flow (repo: base) (kind: task)
- [ ] 2026-11-03-demo-annual-garden-l3-requirements - Annual garden requirements, first draft (repo: base)
- [ ] reader-task-tags-build - Task tags in the reader (repo: base)

## Queued
- [ ] bx-39-review-round - BX-39 review round (repo: base)

## Done
- [x] old-archived-task - A finished task (repo: base)
- [x] ab-12-alpha-copy - AB-12 alpha copy (repo: base)
- [x] ab-12-beta-copy - AB-12 beta copy (repo: base)
- [x] ab-12-gamma-copy - AB-12 gamma copy (repo: base)
- [x] reader-fix-group-9 - A fix with a word and a number in its id (repo: base)
- [x] misc-cleanup-one - Cleanup one (repo: base)
- [x] misc-cleanup-two - Cleanup two (repo: base)
- [x] misc-cleanup-three - Cleanup three (repo: base)
"""


def leader_home(home):
    """A made-up Firstmate home the reader takes for a leader's (it has data/, state/ and projects/), with the backlog above; its path."""
    folder = home / "fm-leader"
    for name in ("data", "state", "projects"):
        (folder / name).mkdir(parents=True, exist_ok=True)
    (folder / "data" / "backlog.md").write_text(LEADER_BACKLOG, encoding="utf-8")
    # A task only the archive remembers (the backlog keeps a few recent Done rows): Firstmate's reply-mark command refuses it, so the turn menu never offers it.
    (folder / "data" / "done-archive.md").write_text("# Archive\n\n## Archived\n- [x] ancient-archived-task - A task long finished and archived (repo: base)\n", encoding="utf-8")
    return folder


def leader_log(path, cwd, sid_name):
    """38 turns of a leader's conversation, the last one four minutes ago: replies that name tasks (by id, by wake-up, by a fleet command, by pointing at an
    earlier reply), upkeep wake-ups, and talk with no task. The words are invented."""
    turns = []  # (input kind, input text or task id, reply, command)
    T = lambda kind, text, reply, command=None: turns.append((kind, text, reply, command))
    long_note = "A longer note with nothing in it about any task, written so that the reply is more than a short line and reads as talk. " * 3
    for name in ("ab-12-alpha-copy", "ab-12-beta-copy", "ab-12-gamma-copy", "reader-fix-group-9", "misc-cleanup-one", "misc-cleanup-two", "misc-cleanup-three"):
        T("you", f"Check {name}", f"Jordan, {name} is done and filed, and there is nothing left for you to do for it.")
    T("you", "How is BX-39 going?", "Jordan, bx-39-specs-task has its second draft ready for you, and bx-39-review-round waits for you to read that draft first. Reply with A1=ok if the draft is right.")
    T("signal", "bx-39-specs-task", "Jordan, the worker finished the third section of the BX-39 specs; nothing needs you for it yet.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("you", "@POINT1 ok, carry on with the draft", "Jordan, I told the worker to carry on with the draft.", "fm-send.sh bx-39-specs-task 'carry on with the draft'")
    T("you", "What do you make of the weather this week?", "Jordan, " + long_note)
    T("signal", "kx-50-finish-flow", "Jordan, the KX-50 flow worker reported its branch is ready, so I will check it before it lands.")
    T("signal", "kx-50-finish-flow", "Jordan, the check of the KX-50 flow passed; it is ready for you to merge when you are.")
    T("you", "Please look at demo-annual-garden-l3-requirements next", "Jordan, demo-annual-garden-l3-requirements has its first draft; I put it on your list for tonight.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, nothing new.")
    T("you", "And the reader tags?", "Jordan, reader-task-tags-build is under way; the worker is on the tagger and the menu now, and kx-50-finish-flow is still waiting on your merge.")
    T("signal", "reader-task-tags-build", "Jordan, the worker of the reader tags reported it has the tagger done; no decision needed.")
    T("you", "Thanks", "Jordan, you are welcome.")
    T("you", "Start the BX-39 review", "Jordan, started the review round for BX-39.", "fm-spawn.sh bx-39-review-round --brief x")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("signal", "bx-39-review-round", "Jordan, the review round has two questions for you about the second draft, listed below. Reply with B1=yes; B2=no when you can.")
    T("you", "@POINT2 B1=yes; B2=no", "Jordan, recorded both answers on bx-39-review-round.")
    T("you", "Summarise today", "Jordan, today: bx-39-specs-task moved to its third section, bx-39-review-round started, kx-50-finish-flow is ready to merge, and the rest are quiet.")
    T("signal", "kx-50-finish-flow", "Jordan, the KX-50 flow merged; the task is done.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("you", "What is left in the backlog?", "Jordan, reader-task-tags-build, demo-annual-garden-l3-requirements and bx-39-specs-task are still in flight; nothing else is open.")
    T("you", "Check old-archived-task for me", "Jordan, old-archived-task is finished and archived; there is nothing to do for it.")
    T("signal", "2026-11-03-demo-annual-garden-l3-requirements", "Jordan, the demo worker asks whether to include the annual plans in the draft; I would include them. Shall I tell it to?")
    T("you", "@POINT3 yes include them", "Jordan, told the worker to include the annual plans.", "fm-send.sh 2026-11-03-demo-annual-garden-l3-requirements 'include the annual plans'")
    T("you", "Anything else I should know?", "Jordan, " + long_note)
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, shipshape.")
    T("signal", "reader-task-tags-build", "Jordan, the worker of the reader tags has the menu drawn; it is checking the narrow widths now.")
    T("you", "Good. And the BX-39 specs?", "Jordan, bx-39-specs-task is at its last section; I expect it ready for your read within the hour.")
    T("heartbeat", "cycle boundary: the watcher restarted", "Jordan, nothing new since the last check.")
    now = NOW
    count = len(turns)
    stamp = lambda n: now - (count - n) * 240  # the last turn is four minutes old
    records, reply_at = [], {}
    for n, (kind, text, reply, command) in enumerate(turns):
        at = stamp(n)
        uid = f"{n:08x}-aaaa-4000-8000-{n:012d}"  # a log's own record id: its first eight characters tell turns apart (a mark names a turn by them)
        if kind == "you":
            if text.startswith("@POINT"):
                target = {"@POINT1": 7, "@POINT2": 23, "@POINT3": 31}[text.split()[0]]
                shown = time.strftime("%H:%M", time.localtime(reply_at[target]))
                text = f"Re your reply at {shown}: " + text.split(" ", 1)[1]
            body = text
            records.append({"type": "user", "uuid": uid, "timestamp": iso(at), "cwd": cwd, "message": {"role": "user", "content": body}})
        elif kind == "signal":
            body = f"<task-notification>\nfirstmate watcher wake\nsignal: {cwd}/state/{text}.status\n</task-notification>"
            records.append({"type": "user", "uuid": uid, "timestamp": iso(at), "cwd": cwd, "origin": {"kind": "task-notification"}, "message": {"role": "user", "content": body}})
        else:
            body = f"<task-notification>\nfirstmate watcher wake\nsupervision-host: {text}\n</task-notification>"
            records.append({"type": "user", "uuid": uid, "timestamp": iso(at), "cwd": cwd, "origin": {"kind": "task-notification"}, "message": {"role": "user", "content": body}})
        if command:
            block = {"type": "tool_use", "id": f"t{n}", "name": "Bash", "input": {"command": command, "description": "Tell the worker"}}
            records.append({"type": "assistant", "timestamp": iso(at + 5), "cwd": cwd, "message": {"role": "assistant", "content": [block]}})
            records.append({"type": "user", "timestamp": iso(at + 6), "cwd": cwd, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"t{n}", "content": "ok"}]}})
        records.append({"type": "assistant", "timestamp": iso(at + 20), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": reply}]}})
        reply_at[n] = at + 20
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (now - 200, now - 200))


BURST_WORKERS = ["reader-fix-batch", "bx-39-specs-task", "kx-50-finish-flow", "demo-annual-garden-l3", "ab-12-alpha-copy", "organizer-phone-access", "storybooks-section-edit"]
BURST_LINES = [
    "The worker reports its branch is ready and the checks are green; nothing needs you for it yet.",
    "The worker finished the second section and starts the third; it expects to be done within the hour.",
    "The worker found two files that disagree on the book list and kept the newer one; the other is noted in its report.",
    "The worker is waiting on a review of its draft before it starts the last part.",
    "The worker's run stopped on a failing test that has nothing to do with its change; I re-ran it and it passed.",
]


def burst_turn(n, at, cwd):
    """The two records of burst turn n (a message from the owner and the reply to it): the message's time is `at`, the reply's four seconds after. Every sixth reply asks something."""
    worker = BURST_WORKERS[n % len(BURST_WORKERS)]
    uid = f"{0xb0000 + n:08x}-bbbb-4000-8000-{n:012d}"
    body = f"Jordan, {worker} (report {n + 1}):\n\n- {BURST_LINES[n % len(BURST_LINES)]}\n- {BURST_LINES[(n + 2) % len(BURST_LINES)]}\n"
    if n % 6 == 5:
        body += f"\nShall I merge {worker} when it is green? Reply with A1=yes or A1=no."
    return [
        {"type": "user", "uuid": uid, "timestamp": iso(at), "cwd": cwd, "message": {"role": "user", "content": f"Where is {worker}?"}},
        {"type": "assistant", "timestamp": iso(at + 4), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": body}]}},
    ]


def burst_log(path, cwd, count):
    """`count` replies one after another, 12 seconds apart, the newest 30 seconds old."""
    records = []
    for n in range(count):
        records += burst_turn(n, NOW - 30 - (count - 1 - n) * 12, cwd)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (NOW - 26, NOW - 26))


def burst_more(path, first, count, cwd="/lab/crew-1"):
    """Appends turns first .. first+count-1 to a burst log, 3 seconds apart, ending now: replies that arrive while a page has the conversation open."""
    now = time.time()
    records = []
    for k in range(count):
        records += burst_turn(first + k, now - (count - k) * 3 - 4, cwd)
    with open(path, "a", encoding="utf-8") as out:
        out.write("".join(json.dumps(r) + "\n" for r in records))


# LAB_NOTES=1: the invented messages of the running turn (in order, each before the run of calls it leads to) and the sizes of those runs.
NOTES_TEXTS = [
    "Starting on the catalog import. First I will look at how the loader reads a row.",
    "Status: the loader reads every column and its tests pass. Now I am making `import_catalog.py` take a folder path instead of a fixed one.",
    "Status: counting the 12 unmatched titles so the summary can list them.",
    "Status: the summary and the title check are done. Now I am packing the release folder.",
    "The checks are running in a separate shell. Next the index file and the folder readme.",
    "The alert came early: the checks are still going. I will wait for them to finish.",
]
NOTES_RUNS = [7, 3, 6, 3, 2, 1]
NOTES_LONG = [f"Checked nightly job {n}: nothing to report." for n in range(1, 12)]


def notes_log(path, cwd):
    """The LAB_NOTES conversation, 20 minutes of it, the last record a few seconds old. Every word is invented."""
    records = []
    clock = {"at": NOW - 1200, "n": 0, "calls": 0}

    def tick(seconds):
        clock["at"] += seconds
        return iso(clock["at"])

    def user(text):
        clock["n"] += 1
        records.append({"type": "user", "uuid": f"nt-{clock['n']:04d}", "timestamp": tick(1.0), "cwd": cwd, "message": {"role": "user", "content": text}})

    def busy(text):
        records.append({"type": "queue-operation", "operation": "enqueue", "timestamp": tick(2.0), "content": text})
        records.append({"type": "attachment", "timestamp": tick(3.0), "cwd": cwd, "attachment": {"type": "queued_command", "prompt": text, "origin": {"kind": "human"}, "humanTurn": True}})

    def say(text, end=False):
        records.append({"type": "assistant", "timestamp": tick(1.5), "cwd": cwd, "message": {"role": "assistant", "stop_reason": "end_turn" if end else "tool_use", "content": [{"type": "text", "text": text}]}})

    def call(name, tool_input, seconds=4.0):
        clock["calls"] += 1
        tool_id = f"toolu_nt{clock['calls']:04d}"
        records.append({"type": "assistant", "timestamp": tick(seconds), "cwd": cwd, "message": {"role": "assistant", "stop_reason": "tool_use", "content": [{"type": "tool_use", "id": tool_id, "name": name, "input": tool_input}]}})
        records.append({"type": "user", "timestamp": tick(0.6), "cwd": cwd, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tool_id, "content": "ok"}]}})

    def bash(text):
        call("Bash", {"command": "ls /lab/ledger-work", "description": text})

    # A finished turn with 11 messages, one call after each, and its closing reply.
    user("Check the nightly jobs and tell me if anything is wrong.")
    for n, text in enumerate(NOTES_LONG, start=1):
        say(text)
        bash(f"Read the log of nightly job {n}")
    say("All eleven nightly jobs ran and none reported a problem.", end=True)
    # A finished turn with 3 messages, 9 calls and a closing reply.
    user("Build the monthly ledger export for the finance team.")
    say("I will start with the current export script and its tests.")
    for text in ["List the export folder", "Read the export script", "Run the export tests"]:
        bash(text)
    say("The tests pass. Checking what the sample pack still needs.")
    for text in ["Find the columns the finance team asked for", "Compare the column list with the script", "Read the pack readme"]:
        bash(text)
    say("Status: the export is written. Building the workbook.")
    for text in ["Build the workbook", "Read the test result", "Write the pack readme"]:
        bash(text)
    say("The export is built and the pack is ready. The zip is in the results folder.", end=True)
    # A run that is still going: a message, then two typed while the agent was busy, the last in the reported shape.
    user("Next, the summary note and the release folder.")
    say("I will draft the summary first, then pack the folder.")
    for text in ["Read the release notes", "Find the unmatched titles", "Read the title list", "Check the shelf codes used in the pull"]:
        bash(text)
    busy("how is the summary going")
    say("Thanks. The summary draft is half done, and I am counting the unmatched titles for it.")
    for k in range(11):
        bash(f"Read part {k + 1} of the title list")
    busy("i pushed the new files")
    for n, (text, count) in enumerate(zip(NOTES_TEXTS, NOTES_RUNS)):
        say(text)
        for k in range(count):
            if n == 2 and k == count - 2:
                call("Write", {"file_path": "/lab/ledger-work/summary.md", "content": "# Summary\n\nOne line per unmatched title.\n"})
            elif n == 2 and k == count - 1:
                call("Edit", {"file_path": "/lab/ledger-work/summary.md", "old_string": "One line per unmatched title.", "new_string": "One line per unmatched title, each with its likely match."})
            else:
                bash(f"Run call {n + 1}.{k + 1} of the package build")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    os.utime(path, (NOW - 4, NOW - 4))


def sleeper():
    """A process the reader can see is alive; the driver stops it."""
    return subprocess.Popen(["sleep", "6000"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True).pid


def main(folder: Path) -> None:
    home = folder / "home"
    # The working folders need not exist: the reader reads the cwd a log records.
    primary, personal = home / ".claude", home / ".claude-personal"
    pids = {}

    def record(config, pid, sid):
        folder_ = config / "sessions"
        folder_.mkdir(parents=True, exist_ok=True)
        (folder_ / f"{pid}.json").write_text(json.dumps({"pid": pid, "sessionId": sid, "cwd": "/lab", "startedAt": int(NOW * 1000)}), encoding="utf-8")

    # The four sessions the owner was picking between, in the middle of the list.
    claude_log(personal / "projects" / "-lab-personal-work" / f"{SEARCH}.jsonl", "search", 30, WORK)
    pids["search"] = sleeper(); record(personal, pids["search"], SEARCH)
    # The tool pane's latest reply is a keyed-answer reply in the shape an owner flagged (invented text, kept as a parser fixture too).
    claude_log(primary / "projects" / "-lab-personal-work" / f"{TOOL}.jsonl", "tool", 40, WORK, latest=KEYED_REPLY.read_text(encoding="utf-8"))
    pids["tool"] = sleeper(); record(primary, pids["tool"], TOOL)
    copilot_session(home, COPILOT, 20, WORK)
    pids["copilot"] = sleeper()
    started = int(NOW * 1000) - 60000
    logs = home / ".copilot" / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    (logs / f"process-{started}-{pids['copilot']}.log").write_text(f"{iso(NOW - 3000)} [INFO] Registering foreground session: {COPILOT}\n", encoding="utf-8")
    codex_rollout(home, CODEX, 25, SPLIT)
    pids["codex"] = sleeper()
    # The crew: three newer than the four above, five older.
    ages = [5, 10, 15, 60, 70, 80, 90, 100]
    big = int(os.environ.get("LAB_BIG_EXCHANGES", "2"))  # exchanges in each crew conversation (a real leader's runs to about 900)
    docs = lab_docs(home, int(os.environ.get("LAB_DOCS", "0")))
    for n, sid in enumerate(CREW):
        cwd = f"/lab/crew-{n + 1}"
        named = ("The notes are written:\n\n" + "\n".join(f"- `{d}`" for d in docs)) if docs and n == 0 else None
        if os.environ.get("LAB_REFS") and n == 0:
            named = REFS_REPLY.format(crew=CREW[2])
        if os.environ.get("LAB_LINKS") and n == 0:
            named = os.environ["LAB_LINKS"]
        if os.environ.get("LAB_NOTES") and n == 0:
            notes_log(primary / "projects" / "-lab-crew-1" / f"{sid}.jsonl", cwd)
        elif os.environ.get("LAB_BURST") and n == 0:
            burst_log(primary / "projects" / "-lab-crew-1" / f"{sid}.jsonl", cwd, int(os.environ["LAB_BURST"]))
        elif os.environ.get("LAB_COMPACT") and n == 0:
            compact_log(primary / "projects" / "-lab-crew-1" / f"{sid}.jsonl", cwd, latest=named)
        elif os.environ.get("LAB_LEADER") and n == 0:
            cwd = str(leader_home(home))
            leader_log(primary / "projects" / "-lab-crew-1" / f"{sid}.jsonl", cwd, "crew-1")
        else:
            claude_log(primary / "projects" / f"-lab-crew-{n + 1}" / f"{sid}.jsonl", f"crew-{n + 1}", ages[n], cwd, exchanges=big, latest=named,
                       commands=LAB_COMMANDS if os.environ.get("LAB_COMMANDS") and n == 0 else None)
        pids[f"crew-{n + 1}"] = sleeper(); record(primary, pids[f"crew-{n + 1}"], sid)

    tabs = [{"tab_id": "w1:t1", "label": "cp-calendar-learning"}, {"tab_id": "w1:t2", "label": "cp-calendar-search"}, {"tab_id": "w1:t3", "label": "cp-forecast-tool"},
            {"tab_id": "w1:t4", "label": "fm-acmeo-wrong-line-split-fix"}] + [{"tab_id": f"w1:t{n + 4}", "label": f"crew-{n}"} for n in range(1, 9)]
    panes = [
        {"pane_id": "w1:p1", "tab_id": "w1:t1", "agent": "copilot", "agent_status": "idle", "agent_session": None, "title": "Teach me the concepts", "cwd": WORK,
         "process": [{"pid": pids["copilot"], "argv0": "copilot", "cwd": WORK}]},
        {"pane_id": "w1:p2", "tab_id": "w1:t2", "agent": "claude", "agent_status": "idle", "agent_session": None, "title": "Calendar lesson materials", "cwd": WORK,
         "process": [{"pid": pids["search"], "argv0": "claude", "cwd": WORK}], "log_file": str(personal / "projects" / "-lab-personal-work" / f"{SEARCH}.jsonl")},
        {"pane_id": "w1:p3", "tab_id": "w1:t2", "agent": None, "title": None, "cwd": "/lab/skills", "process": [{"pid": 1, "argv0": "zsh"}]},
        {"pane_id": "w1:p4", "tab_id": "w1:t3", "agent": "claude", "agent_status": "idle", "agent_session": None, "title": "Bookclub group content manager", "cwd": WORK,
         "process": [{"pid": pids["tool"], "argv0": "claude", "cwd": WORK}], "log_file": str(primary / "projects" / "-lab-personal-work" / f"{TOOL}.jsonl")},
        {"pane_id": "w2:p2", "tab_id": "w1:t4", "agent": "codex", "agent_status": "idle", "agent_session": None, "title": "Handle Firstmate operational input", "cwd": SPLIT,
         "process": [{"pid": pids["codex"], "argv0": "codex", "cwd": SPLIT}]},
    ]
    for n, sid in enumerate(CREW, start=1):
        panes.append({"pane_id": f"w3:p{n}", "tab_id": f"w1:t{n + 4}", "agent": "claude", "agent_status": "idle", "agent_session": sid, "title": f"Crew {n} work", "cwd": f"/lab/crew-{n}",
                      "process": [{"pid": pids[f"crew-{n}"], "argv0": "claude", "cwd": f"/lab/crew-{n}"}], "log_file": str(primary / "projects" / f"-lab-crew-{n}" / f"{sid}.jsonl")})
    if os.environ.get("LAB_FLEET"):
        for k, (label, agent, status) in enumerate([("big-boss", None, "unknown"), ("leader-demo", "claude", "idle"), ("leader-ops", "claude", "working"), ("leader-platformkit", "codex", "idle")], start=1):
            pid = sleeper() if agent else 1
            if agent:
                pids[label] = pid
            tabs.append({"tab_id": f"w9:t{k}", "label": label})
            panes.append({"pane_id": f"w9:p{k}", "tab_id": f"w9:t{k}", "agent": agent, "agent_status": status, "agent_session": None, "title": label, "cwd": f"/lab/{label}",
                          "process": [{"pid": pid, "argv0": agent or "zsh", "cwd": f"/lab/{label}"}]})
    world = {"sessions": [{"name": "demo", "focused": "w1:p1", "tabs": tabs, "panes": panes}]}
    (folder / "world.json").write_text(json.dumps(world, indent=1), encoding="utf-8")

    # The code under test, copied (its out/ is its own), and the Herdr that shows the world above.
    code = folder / "repo" / "setup" / "transcript-reader"
    code.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["rsync", "-a", "--exclude", "out", "--exclude", "__pycache__", "--exclude", "e2e", f"{READER}/", f"{code}/"], check=True)
    subprocess.run(["rsync", "-a", "--exclude", "test", "--exclude", "__pycache__", f"{READER.parent / 'herdr-organizer'}/", f"{code.parent / 'herdr-organizer'}/"], check=True)
    subprocess.run(["rsync", "-a", "--exclude", "*.test.js", "--exclude", "__pycache__", f"{READER.parent / 'node'}/", f"{code.parent / 'node'}/"], check=True)  # server.js and api.js load it
    (code / "out").mkdir(exist_ok=True)
    # LAB_FILLERS other listed conversations with no pane, as the owner's reading list has dozens: each its own project folder and log.
    fillers = []
    for n in range(int(os.environ.get("LAB_FILLERS", "0"))):
        sid = f"f111e700-{n:04d}-4000-8000-{n:012d}"
        claude_log(primary / "projects" / f"-lab-filler-{n}" / f"{sid}.jsonl", f"filler-{n}", 200 + n, f"/lab/filler-{n}", exchanges=max(2, big // 4))
        fillers.append(sid)
    listed = [COPILOT, SEARCH, TOOL, CODEX, *CREW, *fillers]
    (code / "out" / "sessions.txt").write_text("".join(f"{sid}\n" for sid in listed), encoding="utf-8")
    (folder / "bin").mkdir(exist_ok=True)
    herdr = folder / "bin" / "herdr"
    herdr.write_text(f"#!/bin/sh\nFAKE_HERDR_WORLD={folder / 'world.json'} FAKE_HERDR_LOG={folder / 'herdr.log'} FAKE_HERDR_DIR={folder} exec node {HERE / 'fake-herdr-world.js'} \"$@\"\n", encoding="utf-8")
    herdr.chmod(herdr.stat().st_mode | stat.S_IEXEC)

    # The registered sessions the @ list reads: `fm-session list --json` as the real tool prints it (invented names, harnesses and folders).
    registry = [
        ("camper", "conn", True), ("corebrain-dev", "claude", True), ("extra-big-boss", "claude", True), ("teach-camper", "claude", True), ("teach-onboarding", "claude", True),
        ("co-op-learning", "claude", False), ("co-op-research", "claude", False), ("co-op-bookclubs", "claude", False), ("hook-trial", "claude", False),
        ("on-research", "claude", False), ("wks-fleet-messaging-churn", "claude", False), ("wks-fm-adopt-moved-pane", "codex", False),
    ] + [(f"lab-session-{n:02d}", "claude", n % 3 == 0) for n in range(1, int(os.environ.get("LAB_REGISTERED", "0")) + 1)]
    (folder / "registered.json").write_text(json.dumps([
        {"name": name, "harness": harness, "pid": 40000 + n, "live": live, "pending": 0, "cwd": f"/lab/{name}", "name_source": "explicit", "wake": "none"}
        for n, (name, harness, live) in enumerate(registry)], separators=(",", ":")), encoding="utf-8")
    fm_session = folder / "bin" / "fm-session"
    fm_session.write_text(f"#!/bin/sh\n# the lab's fm-session: only `list --json`, from the lab's own file; the real registry is never read\n"
                          f"# registered.delay (seconds, a check writes it) makes a reading slow, as the real one is on a busy machine\n"
                          f"if [ \"$1\" = list ] && [ \"$2\" = --json ]; then date +%s >> {folder / 'registered.calls'}; d=$(cat {folder / 'registered.delay'} 2>/dev/null); [ -n \"$d\" ] && sleep \"$d\"; exec cat {folder / 'registered.json'}; fi\n"
                          f"echo 'the lab fm-session only lists' >&2\nexit 2\n", encoding="utf-8")
    fm_session.chmod(fm_session.stat().st_mode | stat.S_IEXEC)

    env = {**os.environ, "HOME": str(home), "PATH": f"{folder / 'bin'}{os.pathsep}{os.environ['PATH']}"}
    env.pop("CONN_READER_PROJECTS", None)
    done = subprocess.run([sys.executable, str(code / "reader.py"), "rebuild"], capture_output=True, text=True, env=env, cwd=str(folder / "repo"))
    if done.returncode or not ((code / "out" / "prototype.html").is_file() or (code / "out" / "live" / "index.html").is_file()):  # a build with CONN_READER_SKIP_EMBEDDED_PAGE writes the lite page only
        sys.stderr.write(done.stdout + done.stderr)
        raise SystemExit(done.returncode or 1)
    print(json.dumps({"home": str(home), "repo": str(folder / "repo"), "bin": str(folder / "bin"), "world": str(folder / "world.json"), "log": str(folder / "herdr.log"),
                      "pids": pids, "registered": str(folder / "registered.json"), "copilot": COPILOT, "search": SEARCH, "tool": TOOL, "codex": CODEX, "crew": CREW, "work": WORK}))


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
