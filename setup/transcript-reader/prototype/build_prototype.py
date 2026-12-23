#!/usr/bin/env python3
"""Build the phase 1 transcript-reader prototype page.

Throwaway prototype for the design checkpoint in ../DESIGN.md. It only reads:
Claude Code session logs under ~/.claude/projects (and under the projects/ of each other Claude config folder), Codex rollout logs under
~/.codex/sessions, GitHub Copilot CLI session logs under ~/.copilot/session-state, the Firstmate fleet
records under each home's state/ folder, and Herdr's live pane list (for the
pane labels). It writes only the page and, beside it, a cache of pane labels
so a closed pane keeps its name and a cache of each log's parsed turns (parsed/)
so a rebuild parses only the logs that changed. Like Claude's own logs, everything it
writes is readable by the owner alone.

Usage (from the repo root):
  python3 setup/transcript-reader/prototype/build_prototype.py \
      [--home PATH ...] [--session ID_OR_PATH ...] [--since-hours N] \
      [--out setup/transcript-reader/out/prototype.html] [--stats]

With no --home, it reads the main home ~/fm-homes/main and every home listed
in its data/secondmates.md. With no --session, it shows each home's current
session (state/.lock-session) and the newest earlier session in the same folder.
With --session, it shows exactly those sessions, each under the home whose folder
holds the session's working directory, and the fleet timeline starts at the
earliest of them unless --since-hours is given.

The page embeds private transcript text, so the output folder is gitignored.
No model is called; every label comes from the rules in this file.
"""

from __future__ import annotations

import argparse
import base64
import bisect
import contextlib
import fcntl
import functools
import hashlib
import html
import itertools
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
from datetime import datetime, timezone
from pathlib import Path
from stat import S_ISLNK, S_ISREG

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))  # python -I leaves the script's folder off the path
import bounded_read  # noqa: E402
import craft_anything  # noqa: E402  (Craft Anything builds: which sessions are one, what to call them, and the app's own stage lines)
import supervision  # noqa: E402  (what a Firstmate home records about a session it supervises: how full its context is, its roll-overs)
import task_tags  # noqa: E402
import tool_steps  # noqa: E402
import typed_lines  # noqa: E402  (the typed-ask lines of a turn, found when it is finished)
import typed_asks  # noqa: E402  (the typed ask records those lines name: read fresh on every build, behind a flag that is off by default)

TEMPLATE = HERE / "template.html"
LIVE_SCRIPT = HERE / "live.js"
HOSTED_SCRIPT = HERE / "hosted.js"
PINS_SCRIPT = HERE / "pins.js"
DRAFTSTORE_SCRIPT = HERE / "draftstore.js"
REPLYQUEUE_SCRIPT = HERE / "replyqueue.js"
PICKER_SCRIPT = HERE / "picker.js"
SESSIONCHIP_SCRIPT = HERE / "sessionchip.js"
MACHINES_SCRIPT = HERE / "machines.js"
MENTION_SCRIPT = HERE / "mention.js"
SENDONCE_SCRIPT = HERE / "sendonce.js"
UNDOSEND_SCRIPT = HERE / "undosend.js"
ASKCARDS_SCRIPT = HERE / "askcards.js"
ATTACH_SCRIPT = HERE / "attach.js"
COMMENTKEY_SCRIPT = HERE / "commentkey.js"
DOCBATCH_SCRIPT = HERE / "docbatch.js"
HTMLSELECT_SCRIPT = HERE / "htmlselect.js"
HTMLFRAME_SCRIPT = HERE / "htmlframe.js"  # not a page module: the script the server adds to an HTML file shown in a frame (api.js), which the hosted copy's page adds to its text too
SELECTCOPY_SCRIPT = HERE / "selectcopy.js"
ASKS_SCRIPT = HERE / "asks.js"
FIND_SCRIPT = HERE / "find.js"
TASKTAGS_SCRIPT = HERE / "tasktags.js"
STEPS_SCRIPT = HERE / "steps.js"
APPLINES_SCRIPT = HERE / "applines.js"
DOCFILES_SCRIPT = HERE / "docfiles.js"
ADDRESS_SCRIPT = HERE / "address.js"
TURNWINDOW_SCRIPT = HERE / "turnwindow.js"
SESSIONREFS_SCRIPT = HERE / "sessionrefs.js"
FILEREFS_SCRIPT = HERE / "filerefs.js"
KEYREFS_SCRIPT = HERE / "keyrefs.js"
MARKDOWN_SCRIPT = HERE / "markdown.js"
MARKDOWN_IT_SCRIPT = HERE / "vendor" / "markdown-it.min.js"  # vendored, see vendor/README.md
HIGHLIGHT_SCRIPT = HERE / "vendor" / "highlight.min.js"  # vendored highlight.js, see vendor/README.md: the colours of a code file in the Documents view
SEAL_SCRIPT = HERE / "seal.js"
SHEET_TEMPLATE = HERE / "questionnaire.html"  # the answer sheet's page (build_questionnaire.py fills it); the lite page's sheet is the same page in mode "live"
DEFAULT_OUT = HERE.parent / "out" / "prototype.html"
HTML_FILES = "html-files.json"  # beside the page: id -> path of each HTML file it offers to open (api.js reads it)
HOME_WATCH = "home-watch.json"  # beside the page: the Firstmate files the server watches for a change, as it watches the logs (write_home_watch)
IMAGE_FILES = "image-files.json"  # the same for each image file it offers to show (api.js reads it)
MD_FILES = "md-files.json"  # the same for each markdown file it lists without its text, which the page asks for when it opens one (api.js reads it)
STEP_OUTPUTS = "steps"  # beside the page: one <conversation id>.json of each conversation's tool output, which the page asks the server for when a step opens (api.js reads it)
# Where Claude keeps its session logs. CONN_READER_PROJECTS names another folder laid out the same way, for a test or a measurement
# that must not touch the real logs.
PROJECTS = Path(os.environ["CONN_READER_PROJECTS"]) if os.environ.get("CONN_READER_PROJECTS") else Path.home() / ".claude" / "projects"
DEFAULT_PROJECTS = Path.home() / ".claude" / "projects"
# Codex stores one rollout JSONL per session. The optional override keeps parser tests and isolated labs away from a real home.
CODEX_SESSIONS = Path(os.environ["CONN_READER_CODEX_SESSIONS"]) if os.environ.get("CONN_READER_CODEX_SESSIONS") else Path.home() / ".codex" / "sessions"
# The Copilot CLI keeps one folder per session under <home>/session-state/<session id>/, whose events.jsonl is the conversation. The
# optional override keeps parser tests and isolated labs away from a real home.
COPILOT_HOME = Path(os.environ["CONN_READER_COPILOT_HOME"]) if os.environ.get("CONN_READER_COPILOT_HOME") else Path.home() / ".copilot"
COPILOT_EVENTS = "events.jsonl"
MAIN_HOME = Path.home() / "fm-homes" / "main"
SESSION_ID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
CODEX_ROLLOUT_RE = re.compile(r"^rollout-.*-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:\.jsonl)?$")


# ---------------------------------------------------------------- input files

def read_jsonl(path: Path) -> list[dict]:
    """Every parseable line. A live log can end mid-line, so bad lines are skipped."""
    return list(iter_jsonl(path))


def iter_jsonl(path: Path):
    """The records of read_jsonl, one at a time, so a large log is never held whole."""
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                value = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(value, dict):
                yield value


def iso_to_epoch(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def block_text(content) -> str:
    """Text a person would read from a message's content: text blocks only."""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    parts = []
    for block in content:
        if isinstance(block, str):
            parts.append(block)
        elif isinstance(block, dict) and block.get("type") in ("text", "input_text", "output_text"):
            parts.append(block.get("text") or "")
    return "\n".join(part for part in parts if part)


def is_tool_result(record: dict) -> bool:
    content = (record.get("message") or {}).get("content")
    return isinstance(content, list) and any(
        isinstance(block, dict) and block.get("type") == "tool_result" for block in content
    )


# ------------------------------------------------------- who started the turn

DOORBELL = re.compile(
    r"^\s*:?\s*⁣?\s*(?:FIRSTMATE_OP:|Firstmate (?:instruction|operational input) waiting|"
    r"Firstmate:\s|\[fm-from-firstmate\])"
)
INBOX_PATH = re.compile(r"(?:list|read)\s+'?(/[^'\s]+?\.(?:inbox|msg))'?(?:/|\s|$)")
# Firstmate's current doorbell names the inbox only, shell-quoted: list "$FM_TASK_INBOX"/*.msg
# in your '<task>.inbox' steering inbox. It lives in the state/ folder of the home that steers.
# Task instructions arrive as a pointer to one operational-input file.
OPERATIONAL = re.compile(r"operational input waiting: read '(/[^']+?\.msg)'")
OP_PREFIX = re.compile(r"^[\s\u2063]*FIRSTMATE_OP:\s*v\d+\s+[\w-]+:\s*")
INBOX_NAME = re.compile(r"in your '((?:[^']|'\\'')+)' steering inbox")
WAKE_LINE = re.compile(r"firstmate watcher wake[^\n]*\n\s*([a-z-]+)(?::\s*([^\n]*))?")
HOOK_FEEDBACK = re.compile(r"Stop hook (?:feedback|blocking error)\b")
BACKGROUND = re.compile(r'Background (?:command|shell command) "([^"]*)"\s*(completed|failed|was stopped)?')
LOCAL_COMMAND = re.compile(r"<command-name>(/[\w:-]+)</command-name>")
COMMAND_ARGS = re.compile(r"<command-args>(.*?)</command-args>", re.S)
PASTED = re.compile(r"</?pasted_content[^>]*>")


def signal_task(text: str) -> str | None:
    """The task whose status line caused a signal wake-up, if this is one."""
    match = WAKE_LINE.search(text)
    if match and match.group(1) == "signal" and match.group(2):
        return Path(match.group(2).strip()).name.removesuffix(".status")
    return None


# The supervision host's own wake-ups, by the words their line starts with.
SUPERVISION_LABELS = {
    "cycle boundary": "Monitoring cycle restarted",
    "branch-outcome": "Supervision recorded outcomes to pass on",
}
CHECK_SCRIPT = re.compile(r"^/\S+\.check\.sh:\s*")


def wake_label(text: str) -> tuple[str, str]:
    """(kind, one-line label) for a background wake-up."""
    kind, label = raw_wake_label(text)
    return kind, html.unescape(label)  # a task notification's summary is escaped XML


def raw_wake_label(text: str) -> tuple[str, str]:
    match = WAKE_LINE.search(text)
    if match:
        kind, detail = match.group(1), (match.group(2) or "").strip()
        if kind == "signal":
            return "status", f"New status from {signal_task(text) or 'a worker'}"
        if kind == "stale":
            return "quiet", "A worker has been quiet a while"
        if kind == "check":
            # A home's own check script names itself first: say what it found.
            detail = CHECK_SCRIPT.sub("", detail)
            return "check", f"Check: {detail}" if detail else "Check result"
        if kind == "heartbeat":
            return "heartbeat", "Routine fleet check"
        if kind == "supervision-host":
            head = re.split(r":| - ", detail, maxsplit=1)[0].strip()
            return "supervision", SUPERVISION_LABELS.get(head, f"Supervision: {head}" if head else "Supervision wake-up")
        return "other", f"Wake-up: {kind}"
    if "auto-arm FAILED" in text:
        return "monitor", "Monitoring failed to restart"
    match = BACKGROUND.search(text)
    if match:
        outcome = match.group(2) or "finished"
        return "background", f"Background task {outcome}: {match.group(1)}"
    if "Stop hook" in text:
        return "hook", "Turn-end check"
    return "other", "Background notice"


def classify_input(text: str, origin_kind: str | None, is_meta: bool) -> tuple[str, str, str]:
    """(source, kind, label). source is captain, firstmate, wake or session; peer_input adds peer."""
    stripped = text.strip()
    if origin_kind == "task-notification" or stripped.startswith("<task-notification>"):
        kind, label = wake_label(text)
        return "wake", kind, label
    if stripped.startswith("This session is being continued from a previous conversation"):
        return "session", "compacted", "Earlier context was summarised"
    if stripped.startswith("[Request interrupted by user"):
        return "session", "interrupted", "You interrupted the turn"
    command = LOCAL_COMMAND.search(stripped)
    if command and origin_kind is None:
        return "session", "command", f"You ran {command.group(1)}"
    if is_meta and HOOK_FEEDBACK.match(stripped):
        # The turn-end guard refused to let the turn end and the agent goes on: a turn of its own,
        # so the reply before it stays the answer to the message it answered, whatever follows.
        return "wake", "hook", "Turn-end check"
    if stripped.startswith("<local-command-stdout>") or is_meta:
        return "session", "command-output", "Command output"
    if DOORBELL.search(stripped):
        if "launch-brief" in stripped[:200] or "operational input" in stripped[:80]:
            return "firstmate", "brief", "Firstmate: task instructions"
        return "firstmate", "steer", "Firstmate: instruction"
    if command:
        args = COMMAND_ARGS.search(stripped)
        tail = f" {args.group(1).strip()}" if args and args.group(1).strip() else ""
        return "captain", "command", f"{command.group(1)}{tail}"
    return "captain", "message", "You"


def peer_input(origin: dict) -> tuple[str, str, str] | None:
    """(source, kind, label) for a message from another agent session, else None.

    Claude Code marks these isMeta, so without this they read as command output.
    A hand-back is a background agent reporting its finished task, folded like a
    wake-up; anything else is a message another session sent this one.
    """
    if origin.get("kind") != "peer":
        return None
    name = str(origin.get("name") or origin.get("from") or "another session").strip()
    if origin.get("handback"):
        return "wake", "handback", f"Hand-back from {name}"
    return "peer", "message", f"From {name}"


def peer_text(origin: dict, text: str) -> str:
    """The message itself: the origin's body, without the wrapper the log adds around it."""
    body = origin.get("body")
    return body if isinstance(body, str) and body.strip() else text


def clean_input(text: str) -> str:
    text = PASTED.sub("", text)
    command = LOCAL_COMMAND.search(text)
    if command:
        args = COMMAND_ARGS.search(text)
        return f"{command.group(1)} {args.group(1).strip() if args else ''}".strip()
    return text.strip()


# ------------------------------------------------- Needs you / No action rules

INLINE_CODE = re.compile(r"`[^`\n]*`")
URL = re.compile(r"https?://\S+")
SENTENCE = re.compile(r"[^.!?\n]+(?:[.!?]+|$)", re.M)

EXPLICIT_NEEDS = re.compile(r"^\s*(?:\*\*)?(?:Needs you|Decide|Review|Unblock|Blocked)\s*(?:\*\*)?\s*[:·-]", re.I)
EXPLICIT_NONE = re.compile(r"^\s*(?:\*\*)?(?:No action|Done|Found|FYI)\s*(?:\*\*)?\s*[:·-]", re.I)
SHIPSHAPE = re.compile(r"^\s*Captain,\s*shipshape\.?\s*$", re.I)
ASK = re.compile(
    r"\b(?:should I|shall I|do you want|want me to|would you like|your call|your (?:\w+ )?decision|decisions? (?:for|from) you|"
    r"your (?:go|word|approval|ok|okay|sign-off|answer|pick|choice)|(?:approve|merge|land|ship) (?:it|this|them|the \w+)\?|ready to merge|"
    r"ready for (?:your )?review|needs? your|need you to|you (?:need|have) to|decide|decision (?:is )?needed|pick (?:one|a|an|between|which)|choose|"
    r"confirm (?:whether|that|if|which)|which (?:option|one|do you|would you)|let me know|say the word|reply with|tell me (?:which|whether|if)|"
    r"when you(?:'re ready| have a moment)|please (?:approve|confirm|review|merge|decide|pick|choose|reply|run|log ?in|sign in))\b"
    r"|^(?:say|tell me|reply|answer|run)\b(?![^:]{0,25}:)",
    re.I,
)
NO_ASK = re.compile(
    r"\b(?:no action (?:is )?(?:needed|required|for you)|nothing (?:else |new )?(?:needs|is waiting on|for) you(?:r attention)?|"
    r"nothing (?:needs|is) waiting on you|no decision (?:is )?(?:needed|waiting)|nothing to decide|nothing for you to do|"
    r"no reply (?:is )?(?:needed|expected)|your part: none)\b",
    re.I,
)
# A reminder restates something already asked ("still waiting on your answers").
REMINDER = re.compile(
    r"\b(?:still|remains?|are) (?:waiting|waits?|pending|open|holding)\b|\bstill (?:need|needs)\b|\bwaits? on (?:you|your)\b|"
    r"\b(?:awaiting|waiting (?:on|for)) (?:you|your)\b",
    re.I,
)
# A promise about later ("I'll bring you the findings and wait for your go") is not an ask now.
PROMISE = re.compile(r"^(?:I'll|I will|I'm going to|It will|They will|The \w+ will)\b", re.I)
OPTIONS = re.compile(r"(?im)^\s*(?:[-*]\s*)?(?:\*\*)?(?:option\s*[1-9A-C]\b|\(?[A-C]\)\s)|\b(?:the options|pick one|options are)\b")


def prose_lines(text: str):
    """(line number, readable text) for each prose line: code fences and quotes skipped,
    inline code and URLs blanked, so their ? and words do not count."""
    in_fence = False
    for number, line in enumerate(text.splitlines()):
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence or line.lstrip().startswith(">"):
            continue
        yield number, URL.sub(" link ", INLINE_CODE.sub(" code ", line))


def sentence_kind(sentence: str) -> str | None:
    """ask, reminder or None for one sentence of a reply."""
    # A bold or # heading that is itself a question ("**Do the tabs matter?**") introduces an answer.
    lead = sentence.lstrip("-0-9. ")
    heading = lead.startswith("#") or (lead.startswith("**") and "**" not in lead[2:])
    bare = sentence.lstrip("-*0-9.# ").replace("**", "").strip()
    if len(bare) < 4 or NO_ASK.search(bare) or (heading and bare.endswith("?")):
        return None
    if bare.endswith("?"):
        return "ask"
    if REMINDER.search(bare):
        return "reminder"
    if ASK.search(bare) and not PROMISE.search(bare):
        return "ask"
    return None


def classify_reply(reply: str) -> dict:
    """Needs you or No action, the rule that decided it, and the reply lines that ask or remind."""
    result = {"verdict": "no-action", "rule": "no ask found", "asks": [], "ask_lines": [], "reminder_lines": []}
    if not reply.strip():
        return {**result, "verdict": "none", "rule": "no reply"}
    first = reply.strip().splitlines()[0]
    if EXPLICIT_NEEDS.search(first):
        return {**result, "verdict": "needs-you", "rule": "first line says so", "asks": [first.strip()], "ask_lines": [0]}
    if EXPLICIT_NONE.search(first) or SHIPSHAPE.search(reply):
        return {**result, "rule": "first line says so"}
    asks, ask_lines, reminder_lines = [], [], []
    for number, line in prose_lines(reply):
        kinds = [(sentence_kind(m.group(0).strip()), m.group(0).strip()) for m in SENTENCE.finditer(line)]
        if any(kind == "ask" for kind, _ in kinds):
            ask_lines.append(number)
            asks += [sentence for kind, sentence in kinds if kind == "ask"]
        elif any(kind == "reminder" for kind, _ in kinds):
            reminder_lines.append(number)
    result.update(asks=asks[:6], ask_lines=ask_lines, reminder_lines=reminder_lines)
    if ask_lines:
        rule = "question" if any(s.endswith("?") for s in asks) else "ask wording"
        return {**result, "verdict": "needs-you", "rule": rule}
    if reminder_lines and OPTIONS.search(reply):
        return {**result, "verdict": "needs-you", "rule": "pending choice with options", "ask_lines": reminder_lines, "reminder_lines": []}
    if reminder_lines:
        return {**result, "rule": "reminder only"}
    return result


# ------------------------------------------------------------ exchanges (View A)

def turn_id(record: dict, text: str) -> str:
    """The id of the turn a record starts: the session log's own record id, which never changes, so a
    pin on the turn's message holds however the page is rebuilt or the turns move. A record without a
    usable one (none seen) gets a hash of its time and opening words instead."""
    uid = record.get("uuid")
    if isinstance(uid, str) and re.fullmatch(r"[0-9A-Za-z_-]{8,64}", uid):
        return uid
    return "t" + hashlib.sha1(f"{record.get('timestamp')}|{text[:200]}".encode("utf-8")).hexdigest()[:24]


ANSWER_WORDS = 15  # a wake-up turn's reply this long, right after your own message, is an answer, not chatter


def new_exchange(source, kind, label, text, timestamp, absorbed=False, uid=None):
    return {
        "source": source, "kind": kind, "label": label, "input": text,
        "at": iso_to_epoch(timestamp), "absorbed": absorbed, "uid": uid,
        "events": [], "tools": 0, "texts": 0, "notices": [],
    }


def keep_open(exchange: dict) -> None:
    """Keep a turn out of the wake-up folds on purpose (the newest turn, the answer to your own message, where the session stands). The mark
    is kept with the turn's typed lines (typed_asks.apply_marker_fold leaves such a turn open whatever the wake marker says)."""
    exchange["folded"] = False
    exchange.setdefault("typed_lines", {})["keep_open"] = True


def is_summary_line(exchange: dict) -> bool:
    """A summary of the earlier context (Claude's compaction, Copilot's): a line across the conversation, with no reply and no steps."""
    return exchange["source"] == "session" and exchange["kind"] == "compacted"


def is_continuation(exchange: dict) -> bool:
    """The turn that holds what a Claude log goes on writing for a message shown in an earlier log, or in no log: what it writes after an opening
    summary and before its next message, or after the copy a background session opens with (cut_copied_turns)."""
    return exchange["source"] == "continued"


def shows_something(record: dict) -> bool:
    """Whether an assistant record holds words or a tool call (one that holds only thinking does not)."""
    return any(isinstance(block, dict) and (block.get("type") == "tool_use" or block.get("type") == "text" and (block.get("text") or "").strip())
               for block in (record.get("message") or {}).get("content") or [])


def session_exchanges(records: list[dict], continues: str | None = None) -> list[dict]:
    """Split a session into exchanges: one input and the replies that answer it.

    A captain or firstmate message that arrives while the agent is busy is
    recorded as a queued_command attachment inside the running turn. It starts a
    new exchange at that point, so the reply after it reads as its answer.

    A summary of the earlier context is a line, not a turn (is_summary_line): Claude
    Code applies it in the middle of a turn, and the turn that was running goes on.
    A log that opens on one has no running turn: what the agent writes next starts a
    turn of its own (is_continuation). So does what <records> say before their first
    message when they are the rest of a running turn: <continues> is that turn's label.
    """
    exchanges: list[dict] = []
    current = None
    calls: dict[str, dict] = {}  # tool_use id -> its step, so a result finds it even once a message has started another turn
    newest = 0.0  # the latest time the log has reached
    for record in records:
        kind = record.get("type")
        if isinstance(record.get("timestamp"), str):
            newest = max(newest, iso_to_epoch(record["timestamp"]) or 0.0)
        if kind == "user" and is_tool_result(record):
            for block in (record.get("message") or {}).get("content") or []:
                step = calls.get(block.get("tool_use_id")) if isinstance(block, dict) and block.get("type") == "tool_result" else None
                if step is not None:
                    tool_steps.apply_result(step, block)  # message.content only; the record's toolUseResult is never read
        elif kind == "user":
            text = block_text((record.get("message") or {}).get("content"))
            if not text.strip():
                continue
            origin = record.get("origin") or {}
            peer = peer_input(origin)
            source, sub, label = peer or classify_input(text, origin.get("kind"), bool(record.get("isMeta")))
            if source == "session" and sub == "command-output":
                continue
            text = peer_text(origin, text) if peer else text
            exchange = new_exchange(source, sub, label, clean_input(text), record.get("timestamp"), uid=turn_id(record, text))
            exchange["signal_task"] = signal_task(text) if source == "wake" else None
            exchanges.append(exchange)
            if is_summary_line(exchange):
                # The summary can be prepared well before it is applied, and its record keeps that older time: the line takes the
                # time the log had reached when it went in (the compaction boundary just before it).
                exchange["at"] = newest or None
            else:
                current = exchange
        elif kind == "attachment" and (record.get("attachment") or {}).get("type") == "queued_command":
            attachment = record["attachment"]
            prompt = attachment.get("prompt")
            text = prompt if isinstance(prompt, str) else block_text(prompt)
            origin = attachment.get("origin") or {}
            peer = peer_input(origin)
            source, sub, label = peer or classify_input(text, origin.get("kind"), False)
            text = peer_text(origin, text) if peer else text
            if source == "wake" or not (exchanges or continues):  # (a log that opens on a summary has a line and no turn yet: a queued message starts one)
                if current is not None:
                    current["notices"].append({"label": label, "signal_task": signal_task(text) if source == "wake" else None})
                continue
            current = new_exchange(source, sub, label, clean_input(text), record.get("timestamp"), absorbed=True, uid=turn_id(record, text))
            current["signal_task"] = None
            exchanges.append(current)
        elif kind == "assistant" and (current is not None or (exchanges or continues) and shows_something(record)):
            if current is None:
                current = new_exchange("continued", "continued", continues or "Continued after a summary", "", record.get("timestamp"), uid=turn_id(record, ""))
                current["signal_task"] = None
                exchanges.append(current)
            if record.get("cwd"):
                current["cwd"] = record["cwd"]  # where relative file names in the reply start from
            for block in (record.get("message") or {}).get("content") or []:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "text" and (block.get("text") or "").strip():
                    current["events"].append(("text", block["text"], iso_to_epoch(record.get("timestamp"))))
                    current["texts"] += 1
                elif block.get("type") == "tool_use":
                    current["events"].append(("tool", block.get("name") or "tool", None))
                    current["tools"] += 1
                    step = tool_steps.make_step(block, iso_to_epoch(record.get("timestamp")), current["texts"])
                    current.setdefault("steps", []).append(step)
                    if isinstance(block.get("id"), str):
                        calls[block["id"]] = step
                    current.setdefault("touched", []).extend(tool_documents(block.get("input"), record.get("cwd") or ""))
    for exchange in exchanges:
        finish_exchange(exchange)
    turns = [e for e in exchanges if not is_summary_line(e)]  # no rule below looks at a summary's line, or is cut short by one
    # A message sent while the agent was busy takes the rest of the turn, which usually
    # answers the message before it too: that one is answered below, not unanswered.
    for i, exchange in enumerate(turns):
        later = turns[i + 1:]
        run = next((n for n, e in enumerate(later) if not e["absorbed"]), len(later))
        exchange["answered_below"] = not exchange["reply"] and any(e["reply"] for e in later[:run])
    # The newest turn with no reply yet is still running, or ended without a word, and the
    # newest reply is where the session stands (a worker often reports its finished task in
    # a wake-up's turn): both stay open so the reader shows what the session is doing now.
    if turns and turns[-1]["folded"] and not turns[-1]["reply"]:
        keep_open(turns[-1])
    # A reply that follows your own message stays out of the wake-up folds, whatever wake-up turn
    # carries it: you typed or ran something, the turn that answered it came as a wake-up.
    for previous, exchange in zip(turns, turns[1:]):
        if (exchange["folded"] and exchange["reply_words"] >= ANSWER_WORDS and not previous["reply"]
                and (previous["source"] == "captain" or (previous["source"], previous["kind"]) == ("session", "command"))):
            keep_open(exchange)
    # The turn-end guard's own reply is never where the session stands.
    latest = next((e for e in reversed(turns) if e["reply"] and e["kind"] != "hook"), None) \
        or next((e for e in reversed(turns) if e["reply"]), None)
    if latest:
        keep_open(latest)
    return exchanges


def codex_record_text(content) -> str:
    """Text from a Codex response item, without reasoning ciphertext or tool payloads."""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    parts = []
    for block in content:
        if isinstance(block, str):
            parts.append(block)
        elif isinstance(block, dict) and block.get("type") in ("input_text", "output_text", "text"):
            parts.append(str(block.get("text") or ""))
    return "\n".join(part for part in parts if part)


def codex_summary_text(summary) -> str:
    """Plain working-note text in a Codex reasoning summary, if a rollout has one."""
    if isinstance(summary, str):
        return summary
    if not isinstance(summary, list):
        return ""
    parts = []
    for item in summary:
        if isinstance(item, str):
            parts.append(item)
        elif isinstance(item, dict):
            parts.append(str(item.get("text") or item.get("summary_text") or ""))
    return "\n".join(part for part in parts if part)


def codex_tool_input(value) -> dict:
    """Make Codex's JSON-string tool input look like the existing tool-step input."""
    if isinstance(value, dict):
        return value
    if isinstance(value, str):
        try:
            parsed = json.loads(value)
        except json.JSONDecodeError:
            parsed = None
        return parsed if isinstance(parsed, dict) else {"command": value}
    return {}


def codex_output_text(value) -> str:
    """Extract visible custom-tool output while ignoring structured metadata."""
    if isinstance(value, dict):
        return codex_record_text(value.get("content")) or codex_record_text(value.get("output"))
    return codex_record_text(value)


def codex_session_exchanges(records) -> list[dict]:
    """Split a Codex rollout into the reader's existing exchange model.

    Only plaintext response items are read. Event-message duplicates and encrypted
    reasoning content are deliberately ignored.
    """
    exchanges: list[dict] = []
    current = None
    calls: dict[str, dict] = {}
    for record in records:
        if record.get("type") != "response_item":
            continue
        payload = record.get("payload") or {}
        kind = payload.get("type")
        timestamp = record.get("timestamp") or payload.get("timestamp")
        if kind == "message":
            role = payload.get("role")
            text = codex_record_text(payload.get("content"))
            if not text.strip():
                continue
            if role == "user":
                source, sub, label = classify_input(text, None, False)
                current = new_exchange(source, sub, label, clean_input(text), timestamp,
                                       uid=turn_id({"uuid": payload.get("id")}, text))
                current["signal_task"] = signal_task(text) if source == "wake" else None
                exchanges.append(current)
            elif role == "assistant" and current is not None:
                current["events"].append(("text", text, iso_to_epoch(timestamp)))
                current["texts"] += 1
        elif kind == "reasoning" and current is not None:
            text = codex_summary_text(payload.get("summary"))
            if text.strip():
                current["events"].append(("text", text, iso_to_epoch(timestamp)))
                current["texts"] += 1
        elif kind == "custom_tool_call" and current is not None:
            call_id = payload.get("call_id") or payload.get("id")
            block = {"name": "Bash" if payload.get("name") == "exec" else payload.get("name") or "tool",
                     "input": codex_tool_input(payload.get("input")), "id": call_id}
            current["events"].append(("tool", block["name"], None))
            current["tools"] += 1
            step = tool_steps.make_step(block, iso_to_epoch(timestamp), current["texts"])
            current.setdefault("steps", []).append(step)
            if isinstance(call_id, str):
                calls[call_id] = step
        elif kind == "custom_tool_call_output":
            step = calls.get(payload.get("call_id"))
            if step is not None:
                tool_steps.apply_result(step, {"content": codex_output_text(payload.get("output")),
                                                "is_error": payload.get("status") == "failed"})
    for exchange in exchanges:
        finish_exchange(exchange)
    for i, exchange in enumerate(exchanges):
        later = exchanges[i + 1:]
        run = next((n for n, item in enumerate(later) if not item["absorbed"]), len(later))
        exchange["answered_below"] = not exchange["reply"] and any(item["reply"] for item in later[:run])
    if exchanges and exchanges[-1]["folded"] and not exchanges[-1]["reply"]:
        keep_open(exchanges[-1])
    latest = next((item for item in reversed(exchanges) if item["reply"]), None)
    if latest:
        keep_open(latest)
    return exchanges


# Copilot's tool names, in the words of the Claude tool each one is drawn as (tool_steps.KINDS).
COPILOT_TOOLS = {"bash": "Bash", "read_bash": "BashOutput", "stop_bash": "KillShell", "view": "Read", "rg": "Grep", "glob": "Glob",
                 "web_fetch": "WebFetch", "tool_search_tool": "ToolSearch", "skill": "Skill", "task": "Agent", "ask_user": "AskUserQuestion"}
COPILOT_HEADING = re.compile(r"^\*\*(.+?)\*\*[ \t]*$", re.M)


def copilot_thought_text(value) -> str:
    """A Copilot reasoning summary as a plain working note: its bold heading lines lose their asterisks (a note is drawn as plain text)."""
    return COPILOT_HEADING.sub(r"\1", value).strip() if isinstance(value, str) else ""


def copilot_tool_blocks(name, arguments, cwd: str = "") -> list[dict]:
    """The tool_use blocks (name and input in a Claude call's words) of one Copilot tool call, so tool_steps draws them as it does a
    Claude step. A patch is one call that touches several files, so it makes one block for each."""
    name = str(name or "tool")
    if name == "apply_patch":
        return tool_steps.patch_blocks(arguments if isinstance(arguments, str) else "", cwd) or [{"name": name, "input": {}}]
    args = arguments if isinstance(arguments, dict) else {}

    def text(key: str) -> str:
        value = args.get(key)
        return str(value) if isinstance(value, (str, int, float)) and not isinstance(value, bool) else ""

    paths = [path for path in (args.get("paths") if isinstance(args.get("paths"), list) else []) if isinstance(path, str) and path]
    # A search may name several places and a glob; the step shows one. If any of them is a dotfile or a credential path, that one is
    # shown, so make_step hides the step's output as it does for Claude's search of such a path.
    where = next((path for path in [*paths, text("glob")] if path and tool_steps.sensitive_path(path)), paths[0] if paths else "")
    mapped = COPILOT_TOOLS.get(name)
    if mapped == "Bash":
        tool_input = {"command": text("command"), "description": text("description")}
    elif mapped == "BashOutput":
        tool_input = {"bash_id": text("shellId")}
    elif mapped == "KillShell":
        tool_input = {"shell_id": text("shellId")}
    elif mapped == "Read":
        tool_input = {"file_path": text("path")}
    elif mapped in ("Grep", "Glob"):
        tool_input = {"pattern": text("pattern"), **({"path": where} if where else {})}
    elif mapped == "WebFetch":
        tool_input = {"url": text("url")}
    elif mapped == "ToolSearch":
        tool_input = {"query": text("query")}
    elif mapped == "Skill":
        tool_input = {"skill": text("skill")}
    elif mapped == "Agent":
        tool_input = {"description": text("description") or text("name"), "subagent_type": text("agent_type"), "prompt": text("prompt")}
    elif mapped == "AskUserQuestion":
        tool_input = {"questions": [{"question": text("message")}]}
    else:
        return [{"name": name, "input": args}]
    return [{"name": mapped, "input": tool_input}]


def copilot_session_exchanges(records) -> list[dict]:
    """Split a Copilot CLI session (its events.jsonl) into the reader's existing exchange model.

    What is read: `user.message` (the typed text, never `transformedContent`, which wraps it in the date and any skill's text),
    `assistant.message` (its content, its plaintext `reasoningText` and its `toolRequests`), `tool.execution_start` and
    `tool.execution_complete` (a call the message did not request, and every call's result) and `session.compaction_complete`.
    Everything else (hooks, usage, the system prompt, permission records, `reasoningOpaque` and `encryptedContent`) is never
    looked at. A helper agent's own events carry an `agentId`, and its prompt and replies stay out: the conversation holds
    the `task` call that ran it and that call's result.

    A message sent while the agent was busy has `delivery: "steering"` and starts an absorbed exchange. A reasoning summary is a
    working note only when a tool call follows it in the turn; the one that comes before the final answer is not part of it.
    """
    exchanges: list[dict] = []
    current = None
    calls: dict[str, list[dict]] = {}  # tool call id -> its steps (a patch has one for each file), so a result finds them
    cwd = ""

    def add_call(call_id, name, arguments, at, turn) -> None:
        if turn is None or not isinstance(call_id, str) or call_id in calls:
            return
        steps = []
        for block in copilot_tool_blocks(name, arguments, turn.get("cwd") or cwd):
            turn["events"].append(("tool", block["name"], None))
            turn["tools"] += 1
            step = tool_steps.make_step(block, at, turn["texts"])
            step["n"] = str(name or "tool")  # the step sheet names the tool as Copilot's log has it
            turn.setdefault("steps", []).append(step)
            steps.append(step)
            turn.setdefault("touched", []).extend(tool_documents(block.get("input"), turn.get("cwd") or cwd))
        calls[call_id] = steps

    for record in records:
        data = record.get("data")
        if record.get("agentId") or not isinstance(data, dict) or data.get("parentToolCallId"):
            continue
        kind = record.get("type")
        timestamp = record.get("timestamp")
        at = iso_to_epoch(timestamp)
        if kind in ("session.start", "session.resume"):
            where = (data.get("context") or {}).get("cwd") if isinstance(data.get("context"), dict) else None
            if isinstance(where, str) and where:
                cwd = where
        elif kind == "user.message":
            text = data.get("content")
            if not isinstance(text, str) or not text.strip():
                continue
            source, sub, label = classify_input(text, None, False)
            current = new_exchange(source, sub, label, clean_input(text), timestamp, absorbed=data.get("delivery") == "steering" and current is not None,
                                   uid=turn_id({"uuid": data.get("messageId")}, text))
            current["signal_task"] = signal_task(text) if source == "wake" else None
            if cwd:
                current["cwd"] = cwd
            exchanges.append(current)
        elif kind == "assistant.message" and current is not None:
            thought = copilot_thought_text(data.get("reasoningText"))
            if thought:
                current["events"].append(("thought", thought, at))
                current["texts"] += 1
            content = data.get("content")
            if isinstance(content, str) and content.strip():
                current["events"].append(("text", content, at))
                current["texts"] += 1
            for request in data.get("toolRequests") or []:
                if isinstance(request, dict):
                    add_call(request.get("toolCallId"), request.get("name"), request.get("arguments"), at, current)
        elif kind == "tool.execution_start":
            add_call(data.get("toolCallId"), data.get("toolName"), data.get("arguments"), at, current)
        elif kind == "tool.execution_complete":
            steps = calls.get(data.get("toolCallId"))
            if not steps:
                continue
            result = data.get("result") if isinstance(data.get("result"), dict) else {}
            error = data.get("error") if isinstance(data.get("error"), dict) else {}
            shell = data.get("shellExecution") if isinstance(data.get("shellExecution"), dict) else {}
            exit_code = shell.get("exitCode")
            failed = data.get("success") is False or (isinstance(exit_code, int) and exit_code != 0)
            output = result.get("content") if isinstance(result.get("content"), str) else ""
            for step in steps:
                tool_steps.apply_result(step, {"content": output or str(error.get("message") or ""), "is_error": failed})
        elif kind == "session.compaction_complete" and data.get("success") is not False:
            divider = new_exchange("session", "compacted", "Earlier context was summarised", "", timestamp)
            exchanges.append(divider)  # the turn that was running goes on after it, so it stays the current one
    for exchange in exchanges:
        # A reasoning summary that no tool call follows led to the final answer, not to a step.
        events = exchange["events"]
        last_tool = max((i for i, event in enumerate(events) if event[0] == "tool"), default=-1)
        exchange["events"] = [("text", *event[1:]) if event[0] == "thought" else event
                              for i, event in enumerate(events) if event[0] != "thought" or i < last_tool]
        finish_exchange(exchange)
    turns = [item for item in exchanges if not is_summary_line(item)]  # as in session_exchanges: no rule looks at a summary's line
    for i, exchange in enumerate(turns):
        later = turns[i + 1:]
        run = next((n for n, item in enumerate(later) if not item["absorbed"]), len(later))
        exchange["answered_below"] = not exchange["reply"] and any(item["reply"] for item in later[:run])
    if turns and turns[-1]["folded"] and not turns[-1]["reply"]:
        keep_open(turns[-1])
    latest = next((item for item in reversed(exchanges) if item["reply"]), None)
    if latest:
        keep_open(latest)
    return exchanges


def finish_exchange(exchange: dict) -> None:
    events = exchange.pop("events")
    exchange.pop("texts", None)
    last_tool = max((i for i, event in enumerate(events) if event[0] == "tool"), default=-1)
    tail = [event for event in events[last_tool + 1:] if event[0] == "text"]
    narration = [event[1] for event in events[: last_tool + 1] if event[0] == "text"]
    exchange["reply"] = "\n\n".join(event[1] for event in tail).strip()
    exchange["reply_at"] = tail[-1][2] if tail else None
    exchange["narration"] = narration
    exchange["reply_words"] = len(exchange["reply"].split())
    exchange["narration_words"] = sum(len(text.split()) for text in narration)
    exchange.update(classify_reply(exchange["reply"]))
    # Wake-ups fold unless their reply asks something; session events are dividers.
    exchange["folded"] = exchange["source"] == "wake" and exchange["verdict"] != "needs-you"
    # The lines Firstmate prints for typed asks and the wake acknowledgement (typed_lines.py). Kept with the parsed turn; thread_session
    # reads them (typed_asks.annotate_exchanges) and takes them off, so the page never holds them.
    found = typed_lines.scan(exchange)
    if found:
        exchange["typed_lines"] = found


# ------------------------------------------------------- fleet records (View B)

STATUS_LINE = re.compile(r"^([a-z-]+)((?:\s*\[[^\]]*\])*)\s*:\s?(.*)$")
TAG = re.compile(r"\[([a-z_]+)=([^\]]*)\]")


def parse_status_file(path: Path) -> list[dict]:
    """One event per status line; a line that is not a status line continues the one before it."""
    events = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        match = STATUS_LINE.match(line.strip())
        if not match:
            if events and line.strip():
                events[-1]["text"] += "\n" + line.rstrip()
            continue
        tags = dict(TAG.findall(match.group(2)))
        at = tags.get("at")
        events.append({
            "state": match.group(1), "key": tags.get("key"), "corr": tags.get("corr"),
            "at": float(at) if at and at.isdigit() else None, "text": match.group(3).strip(),
        })
    return events


def parse_inbox_message(path: Path) -> dict | None:
    raw = path.read_text(encoding="utf-8", errors="replace")
    head, sep, body = raw.partition("\n--\n")
    if not sep:
        return None
    fields = dict(line.split("=", 1) for line in head.splitlines() if "=" in line)
    body = body.replace("[fm-from-firstmate]", "").lstrip("⁣ ")
    corr = re.match(r"(?:corr|delivery)=([0-9a-f]+)\s*", body)
    if corr:
        body = body[corr.end():]
    return {
        "at": iso_to_epoch(fields.get("at")), "delivery": fields.get("delivery"),
        "corr": corr.group(1) if corr else None, "text": body.strip(),
        "handled": path.parent.name == "handled", "file": path.name,
    }


def read_inbox(directory: Path) -> list[dict]:
    messages = []
    for path in sorted(directory.glob("*.msg")) + sorted((directory / "handled").glob("*.msg")):
        message = parse_inbox_message(path)
        if message:
            messages.append(message)
    return messages


def registered_secondmates(home: Path) -> list[dict]:
    registry = home / "data" / "secondmates.md"
    if not registry.is_file():
        return []
    mates = []
    for line in registry.read_text(encoding="utf-8", errors="replace").splitlines():
        name = re.match(r"^- (\S+) - ", line)
        path = re.search(r"\(home: ([^;)]+)", line)
        if name and path:
            mates.append({"id": name.group(1), "home": Path(path.group(1).strip())})
    return mates


_OTHER_HOMES: dict[tuple, tuple[float, list[Path]]] = {}


def other_claude_homes() -> list[Path]:
    """The folders Claude Code keeps its sessions in besides ~/.claude: one per CLAUDE_CONFIG_DIR a person runs it under (a second
    account is often ~/.claude-personal or ~/.claude-work). A folder named ~/.claude<anything> counts when it holds a projects/ or
    sessions/ folder, which only a Claude config folder does (a plain file such as ~/.claude.json, or a tool's own ~/.claude-xyz
    folder, has neither); so does the folder CLAUDE_CONFIG_DIR names for this process, and each of CONN_READER_CLAUDE_HOMES (absolute
    paths separated like PATH) for a place outside the home folder. No folder's name is known here: a new account is found by the
    next look. api.js's otherClaudeHomes finds the same ones. The answer is reused for LOG_LIST_REUSE seconds, as the list of logs is
    (a build asks for the logs' folders thousands of times)."""
    home = Path.home()
    asked = (home, os.environ.get("CLAUDE_CONFIG_DIR", ""), os.environ.get("CONN_READER_CLAUDE_HOMES", ""))
    memo = _OTHER_HOMES.get(asked)
    if memo and time.monotonic() - memo[0] < LOG_LIST_REUSE:
        return memo[1]
    primary = home / ".claude"
    found: list[Path] = []

    def add(folder: Path) -> None:
        if folder.is_absolute() and folder != primary and folder not in found and ((folder / "projects").is_dir() or (folder / "sessions").is_dir()):
            found.append(folder)

    try:
        for entry in sorted(home.iterdir(), key=lambda item: item.name):
            if entry.name.startswith(".claude"):
                add(entry)
    except OSError:
        pass
    for named in (os.environ.get("CLAUDE_CONFIG_DIR", ""), *os.environ.get("CONN_READER_CLAUDE_HOMES", "").split(os.pathsep)):
        if named:
            add(Path(named))
    _OTHER_HOMES.clear()
    _OTHER_HOMES[asked] = (time.monotonic(), found)
    return found


def project_roots() -> list[Path]:
    """Every folder of Claude session logs: PROJECTS, then the projects/ of each other Claude config folder. A PROJECTS that
    something else points at (CONN_READER_PROJECTS, a test) is read alone, as it always was."""
    if PROJECTS != DEFAULT_PROJECTS:
        return [PROJECTS]
    return [PROJECTS, *(home / "projects" for home in other_claude_homes())]


def project_folder(home: Path) -> list[Path]:
    """The folders (one per Claude config folder) that hold the logs of sessions run in <home>."""
    return [root / re.sub(r"[^A-Za-z0-9]", "-", str(home)) for root in project_roots()]


def canonical_session_id(value: str) -> str | None:
    """Return a native session id, including when Codex reported its rollout filename or a Copilot events.jsonl was named."""
    if SESSION_ID_RE.fullmatch(value):
        return value
    named = Path(value)
    if named.name == COPILOT_EVENTS and SESSION_ID_RE.fullmatch(named.parent.name):
        return named.parent.name
    match = CODEX_ROLLOUT_RE.fullmatch(named.name)
    return match.group(1) if match else None


def log_key(path: Path) -> str:
    """What a session log is called: its file name without the suffix, except that every Copilot conversation is an events.jsonl
    inside a folder named for the session, so that folder's name is the key."""
    return path.parent.name if path.name == COPILOT_EVENTS and SESSION_ID_RE.fullmatch(path.parent.name) else path.stem


def log_session_id(path: Path) -> str:
    """The native session id of a log: a Claude log's own name, a Codex rollout's id, a Copilot session's folder name."""
    key = log_key(path)
    return canonical_session_id(key) or key


_CODEX_INDEX: tuple[float, Path, list[Path], dict[str, Path], dict[str, Path]] | None = None


def codex_metadata(path: Path) -> dict | None:
    """The first-line identity of a native Codex rollout, without reading its transcript."""
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            record = json.loads(handle.readline())
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(record, dict):
        return None
    payload = record.get("payload") or {}
    if not isinstance(payload, dict):
        return None
    if record.get("type") != "session_meta" or payload.get("source") != "cli":
        return None
    session = payload.get("id") or payload.get("session_id")
    cwd = payload.get("cwd")
    if not isinstance(session, str) or not SESSION_ID_RE.fullmatch(session) or not isinstance(cwd, str) or not cwd:
        return None
    return {"session": session, "cwd": os.path.realpath(cwd), "timestamp": record.get("timestamp") or ""}


def codex_log_index() -> tuple[list[Path], dict[str, Path], dict[str, Path]]:
    """Native Codex rollouts by session id and working directory, newest first."""
    global _CODEX_INDEX
    now = time.monotonic()
    if _CODEX_INDEX and _CODEX_INDEX[1] == CODEX_SESSIONS and now - _CODEX_INDEX[0] < LOG_LIST_REUSE:
        return _CODEX_INDEX[2:]
    logs, by_id, by_cwd = [], {}, {}
    try:
        candidates = sorted(CODEX_SESSIONS.rglob("rollout-*.jsonl"), key=lambda path: path.stat().st_mtime, reverse=True)
    except OSError:
        candidates = []
    for path in candidates:
        metadata = codex_metadata(path)
        if not metadata:
            continue
        logs.append(path)
        by_id.setdefault(metadata["session"], path)
        by_cwd.setdefault(metadata["cwd"], path)
    _CODEX_INDEX = (now, CODEX_SESSIONS, logs, by_id, by_cwd)
    return logs, by_id, by_cwd


def codex_session_files(prefix: str = "") -> list[Path]:
    """Codex rollout files whose native session id starts with <prefix>."""
    return sorted(path for session, path in codex_log_index()[1].items() if session.startswith(prefix))


def is_codex_log(path: Path) -> bool:
    """Whether <path> is a native Codex rollout accepted by the reader."""
    return codex_metadata(path) is not None


_COPILOT_INDEX: tuple[float, Path, list[Path], dict[str, Path]] | None = None


def copilot_metadata(path: Path) -> dict | None:
    """The identity of a Copilot session's events.jsonl, from its first record (session.start) and without reading the conversation."""
    if path.name != COPILOT_EVENTS or not SESSION_ID_RE.fullmatch(path.parent.name):
        return None
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            record = json.loads(handle.readline())
    except (OSError, json.JSONDecodeError):
        return None
    data = record.get("data") if isinstance(record, dict) else None
    if not isinstance(data, dict) or record.get("type") != "session.start" or data.get("sessionId") != path.parent.name:
        return None
    context = data.get("context") if isinstance(data.get("context"), dict) else {}
    cwd = context.get("cwd")
    return {"session": path.parent.name, "cwd": os.path.realpath(cwd) if isinstance(cwd, str) and cwd else "", "timestamp": record.get("timestamp") or ""}


def is_copilot_log(path: Path) -> bool:
    """Whether <path> is the events.jsonl of a Copilot CLI session the reader accepts."""
    return copilot_metadata(path) is not None


def copilot_log_index() -> tuple[list[Path], dict[str, Path]]:
    """Copilot sessions' events.jsonl files and each one by its session id, newest first."""
    global _COPILOT_INDEX
    now = time.monotonic()
    state = COPILOT_HOME / "session-state"
    if _COPILOT_INDEX and _COPILOT_INDEX[1] == state and now - _COPILOT_INDEX[0] < LOG_LIST_REUSE:
        return _COPILOT_INDEX[2:]
    logs, by_id = [], {}
    try:
        candidates = sorted(state.glob(f"*/{COPILOT_EVENTS}"), key=lambda path: path.stat().st_mtime, reverse=True)
    except OSError:
        candidates = []
    for path in candidates:
        metadata = copilot_metadata(path)
        if metadata:
            logs.append(path)
            by_id.setdefault(metadata["session"], path)
    _COPILOT_INDEX = (now, state, logs, by_id)
    return logs, by_id


def copilot_session_files(prefix: str = "") -> list[Path]:
    """Copilot events.jsonl files whose session id starts with <prefix>."""
    return sorted(path for session, path in copilot_log_index()[1].items() if session.startswith(prefix))


def find_session_file(session: str) -> Path | None:
    candidate = Path(session).expanduser()
    if candidate.is_file():
        return candidate
    canonical = canonical_session_id(session) or session
    return log_index()[1].get(canonical) or codex_log_index()[1].get(canonical) or copilot_log_index()[1].get(canonical)


def home_sessions(home: Path, since: float, limit: int = 4) -> list[Path]:
    """The home's current session (from its lock), then earlier ones in its own folder
    written to inside the window, newest first."""
    found: list[Path] = []
    lock = home / "state" / ".lock-session"
    if lock.is_file():
        current = find_session_file(lock.read_text().strip())
        if current:
            found.append(current)
    own = [path for folder in project_folder(home) if folder.is_dir() for path in folder.glob("*.jsonl")]
    for path in sorted(own, key=lambda p: p.stat().st_mtime, reverse=True):
        if len(found) >= limit or path.stat().st_mtime < since:
            break
        path = primary_log(path)  # a copy of a session's log in another config folder is that session, not one more
        if path not in found:
            found.append(path)
    return found[:limit]


def doorbell_inbox(text: str, homes: list[Path]) -> Path | None:
    """The steering inbox a doorbell names: by absolute path, or by name in the state/
    folder of the first of <homes> that has it (the session's home, then its parent's)."""
    match = INBOX_PATH.search(text)
    if match:
        path = Path(match.group(1))
        directory = path if path.suffix == ".inbox" else path.parent
        return directory.parent if directory.name == "handled" else directory
    match = INBOX_NAME.search(text)
    if match:
        name = match.group(1).replace("'\\''", "'")
        if "/" not in name and name not in (".", ".."):
            found = [home / "state" / name for home in homes if (home / "state" / name).is_dir()]
            return found[0] if found else Path("/nonexistent") / name
    return None


def attach_operational_input(exchange: dict) -> None:
    """Show the task instructions an operational-input pointer names, in its place."""
    match = OPERATIONAL.search(exchange["input"])
    if not match:
        return  # the instructions came inline
    path = Path(match.group(1))
    try:
        text = path.read_text(encoding="utf-8", errors="replace") if path.stat().st_size <= MAX_DOCUMENT_BYTES else ""
    except OSError:
        text = ""
    text = OP_PREFIX.sub("", text).strip()
    # A worker's brief opens with the standing role contract; the task is what is new.
    task = text.find("\n# Task\n")
    text = text[task + 1:] if task >= 0 else text
    exchange["delivered"] = [text] if text else []
    exchange["undelivered"] = not text


def attach_inbox_bodies(exchanges: list[dict], homes: list[Path]) -> None:
    """A doorbell only names an inbox. Show the messages it delivered, and say so when
    none is found, rather than leave the pointer line looking like the instruction."""
    seen: set[tuple[str, str]] = set()
    cache: dict[str, list[dict]] = {}
    for exchange in exchanges:
        if exchange["source"] == "firstmate" and exchange["kind"] == "brief":
            attach_operational_input(exchange)
        if exchange["source"] != "firstmate" or exchange["kind"] != "steer":
            continue
        directory = doorbell_inbox(exchange["input"], homes)
        if directory is None:
            continue
        if str(directory) not in cache:
            cache[str(directory)] = read_inbox(directory) if directory.is_dir() else []
        delivered = []
        for message in cache[str(directory)]:
            ident = (str(directory), message["file"])
            if ident in seen or message["at"] is None or exchange["at"] is None:
                continue
            if message["at"] <= exchange["at"] + 60:
                delivered.append(message)
                seen.add(ident)
        exchange["delivered"] = [m["text"] for m in delivered]
        # Firstmate rings again while a message waits unread; those rings deliver nothing new.
        exchange["repeat"] = not delivered and exchange["at"] is not None and any(
            (str(directory), m["file"]) in seen and m["at"] is not None and m["at"] <= exchange["at"] + 60
            for m in cache[str(directory)])
        exchange["undelivered"] = not delivered and not exchange["repeat"]


# The fleet timeline is built and shown only when this is set to on (1, on, true or yes) in the environment that runs the build;
# unset, the build skips collecting the fleet records and the page hides the tab. Everything the timeline is made of stays in place.
FLEET_TIMELINE_ENV = "CONN_READER_FLEET_TIMELINE"


def fleet_timeline_on() -> bool:
    return os.environ.get(FLEET_TIMELINE_ENV, "").strip().lower() in {"1", "on", "true", "yes"}


def collect_fleet(homes: list[dict], since: float) -> list[dict]:
    """Structured spine: status lines (child to parent) and inbox messages (parent to child)."""
    events = []
    for home in homes:
        state = home["home"] / "state"
        if not state.is_dir():
            continue
        for status in sorted(state.glob("*.status")):
            task = status.name.removesuffix(".status")
            child = task if task.startswith("secondmate-") else f"{home['id']} · {task}"
            for event in parse_status_file(status):
                if event["at"] is not None:
                    events.append({**event, "kind": "status", "from": child, "to": home["id"], "home": home["id"], "task": task})
        for inbox in sorted(state.glob("*.inbox")):
            task = inbox.name.removesuffix(".inbox")
            child = task if task.startswith("secondmate-") else f"{home['id']} · {task}"
            for message in read_inbox(inbox):
                if message["at"] is None or message["at"] < since:
                    continue
                events.append({
                    "kind": "inbox", "state": "message", "from": home["id"], "to": child, "home": home["id"], "task": task,
                    "at": message["at"], "text": message["text"], "corr": message["corr"], "handled": message["handled"],
                    "delivery": message["delivery"],
                })
    events.sort(key=lambda event: event["at"])
    open_keys: dict[str, dict] = {}
    for event in events:
        if event["kind"] != "status" or not event.get("key"):
            continue
        ident = f"{event['home']}/{event['task']}/{event['key']}"
        if event["state"] == "resolved":
            open_keys.pop(ident, None)
        elif event["state"] in ("needs-decision", "blocked", "paused"):
            open_keys[ident] = event
    for event in open_keys.values():
        event["open"] = True
    # Open items stay on the timeline however old they are; everything else keeps to the window.
    return [event for event in events if event["at"] >= since or event.get("open")]


def captain_events(home: dict, exchanges: list[dict], since: float) -> list[dict]:
    """The captain's own messages to a home and that home's replies: only the transcript has them."""
    events = []
    for index, exchange in enumerate(exchanges):
        if exchange["at"] is None or exchange["at"] < since:
            continue
        if exchange["source"] == "captain":
            events.append({"kind": "captain", "state": "message", "from": "captain", "to": home["id"], "home": home["id"],
                           "at": exchange["at"], "text": exchange["input"], "ref": index})
        # A reply to another agent session is not addressed to the captain.
        if exchange["reply"] and exchange["source"] != "peer" and (exchange["source"] == "captain" or exchange["verdict"] == "needs-you"):
            lines = exchange["reply"].splitlines()
            events.append({"kind": "reply", "state": exchange["verdict"], "from": home["id"], "to": "captain", "home": home["id"],
                           "at": exchange["reply_at"] or exchange["at"], "text": exchange["reply"], "ref": index,
                           "asks": [lines[n].strip() for n in exchange["ask_lines"] if n < len(lines)][:3],
                           "wake": exchange["source"] == "wake"})
    return events


# ----------------------------------------------------------------- page build

@functools.lru_cache(maxsize=32)
def reply_ids(log: Path, version: tuple[int, int] | None) -> frozenset[str]:
    """The ids of the assistant records of <log>, kept while its <version> (file_version) is the same."""
    return frozenset(record["uuid"] for record in iter_jsonl(log) if record.get("type") == "assistant" and isinstance(record.get("uuid"), str))


def cut_copied_replies(part: list[dict], log: Path, earlier_ids) -> None:
    """Take out of <part>, the turns of <log>, what its continuation turn (is_continuation) copies from the log before it in the chain. A fork
    opens with its parent's records from the last summary on, with the same record ids, and the parent shows those replies under the message they
    answer. The ids of the records decide: the turn can go on past the copy, and then it keeps what the fork wrote itself. <earlier_ids> gives the
    ids of the earlier log's assistant records, and is called only when there is such a turn. <log> is read to the next message that starts a turn
    that stands alone: one sent while the agent was busy is part of the running turn, whose tool results and answer can follow it."""
    at = next((i for i, exchange in enumerate(part) if is_continuation(exchange)), None)
    if at is None:
        return
    try:
        copied = earlier_ids()
        after = next((exchange.get("uid") for exchange in part[at + 1:] if not is_summary_line(exchange) and not exchange["absorbed"]), None) or ""
        records = itertools.takewhile(lambda record: record.get("uuid") != after, iter_jsonl(log))
        own = session_exchanges(record for record in records if record.get("type") != "assistant" or record.get("uuid") not in copied)
    except OSError:
        return
    part[at:at + 1] = [exchange for exchange in own if is_continuation(exchange)]


def cut_copied_turns(part: list[dict], log: Path, shown: dict[str, dict], earlier_ids) -> None:
    """Take out of <part>, the turns of <log>, the ones an earlier log of the chain holds too (<shown>, by turn id): they are shown once, there. The
    last of them can have been running when the session moved. What <log> wrote in it after the copy is in no other log, so it stays, as a
    continuation turn (is_continuation) in that turn's place. <earlier_ids> is as in cut_copied_replies, and the log is read as far, but only when
    the two logs differ in that turn: a word written after the copy changes its reply, and a step its count of steps."""
    at = next((i for i in reversed(range(len(part))) if part[i].get("uid") in shown and not is_summary_line(part[i])), None)
    rest: list[dict] = []
    if at is not None and any(part[at][key] != shown[part[at]["uid"]][key] for key in ("reply", "reply_at", "tools")):
        try:
            copied = earlier_ids()
            after = next((exchange.get("uid") for exchange in part[at + 1:] if not is_summary_line(exchange) and not exchange["absorbed"]), None) or ""
            records = itertools.takewhile(lambda record: record.get("uuid") != after, iter_jsonl(log))
            running = itertools.islice(itertools.dropwhile(lambda record: record.get("uuid") != part[at]["uid"], records), 1, None)
            own = session_exchanges((record for record in running if record.get("type") != "assistant" or record.get("uuid") not in copied),
                                    continues="Continued in the background session")
            rest = [exchange for exchange in own if is_continuation(exchange)]
        except OSError:
            pass
        part[at + 1:at + 1] = rest
    part[:] = [exchange for exchange in part if not exchange.get("uid") or exchange["uid"] not in shown]


def chain_exchanges(chain: list[Path], loaded: dict[Path, dict]) -> list[dict]:
    """The turns of a pane's sessions (each a parsed_log), oldest first, with a divider at
    each session change.

    The pane's newest session no longer holds a reply from an earlier session (marked
    from_session) or from before its own last compaction (marked compacted_away), so a
    message about such a reply has to say what it read.
    """
    path = chain[-1]
    exchanges = []
    shown: dict[str, dict] = {}  # the turns shown so far, by id
    for number, member in enumerate(chain):
        part = loaded[member]["exchanges"]
        if number > 0:
            earlier = chain[number - 1]
            earlier_ids = functools.partial(reply_ids, earlier, file_version(earlier))
            cut_copied_replies(part, member, earlier_ids)
        # A background session's log starts with a copy of the parked session's turns (the same record ids): they are shown once, in the
        # earlier session's part. The list itself is cut, so the turns this session gives and the sessions' turn counts stay as shown.
        moved_in = number > 0 and parked_into([chain[number - 1]]) == member
        if moved_in:
            cut_copied_turns(part, member, shown, earlier_ids)
        shown.update((exchange["uid"], exchange) for exchange in part if exchange.get("uid"))
        place_summary_lines(part)
        if len(chain) > 1:
            ended = member != path
            after = chain[number + 1] if ended else None
            how = ("cleared later" if after and cleared_at(head_records(after)) is not None
                   else "moved to a background session" if after and parked_into([member]) == after else "until Claude restarted")
            label = (f"Session {log_key(member)[:8]}" + (f", {how}" + ("" if how.startswith("moved") else "; replies go to the newest") if ended else
                     (", the background session it moved into, the newest in this pane" if moved_in else ", the newest in this pane")))
            divider = new_exchange("session", "cleared" if ended else "current", label, "", None)
            began = loaded[member]["first_time"]
            if moved_in:
                # Its log opens with the copy, so its first record is older than the session: the divider is dated by its first turn of its own.
                began = min((exchange["at"] for exchange in part if exchange.get("at") is not None), default=began)
            divider["at"] = began
            finish_exchange(divider)
            part.insert(0, divider)
            if ended:
                for exchange in part[1:]:
                    exchange["from_session"] = log_key(member)
        if member == path:
            mark_compacted_away(part)
        exchanges += part
    return exchanges


def pane_owner(labels: dict[str, dict], ids: list[str]) -> str | None:
    """The session whose pane a conversation's tab answers for, when that is not its newest session: a background session a pane's session
    moved into runs in no pane (Herdr still names the parked session), so the tab keeps the pane of the session it moved from, which
    Herdr still lists. None when the newest session's own pane is the one, or no session moved into the newest."""
    newest = ids[-1] if ids else None
    if newest in labels or len(ids) < 2:
        return None
    before, after = find_session_file(ids[-2]), find_session_file(newest)
    if before and after and parked_into([before]) == after:
        return next((sid for sid in reversed(ids[:-1]) if sid in labels), None)
    return None


def tab_pane(labels: dict[str, dict], ids: list[str]) -> dict | None:
    """The pane a conversation's tab is shown with: its newest session's, else the one pane_owner names."""
    return labels.get(pane_owner(labels, ids) or (ids[-1] if ids else None))


def place_summary_lines(exchanges: list[dict]) -> None:
    """Move each summary's line (is_summary_line) to where nothing above it is newer. A log holds the line after the turn that was
    running, and that turn goes on writing: a line that a turn wrote past stands above that turn, not under its newest reply.
    Only for what is shown. session_exchanges keeps the log's order, which the store reads a log on from (store/rstore/ingest.py)."""
    for i in range(1, len(exchanges)):
        turn, line = exchanges[i - 1], exchanges[i]
        if not is_summary_line(line) or is_summary_line(turn) or line["at"] is None:
            continue
        # A step's time is kept in whole seconds, so it is compared as one.
        if (turn["reply_at"] or 0) > line["at"] or any(step["at"] > round(line["at"]) for step in turn.get("steps", [])):
            exchanges[i - 1], exchanges[i] = line, turn


def mark_compacted_away(exchanges: list[dict]) -> None:
    """Mark the replies before a session's last compaction: it holds only a summary of them. Call place_summary_lines first: a reply
    written after the compaction is then below its line, and is not marked."""
    last = max((i for i, exchange in enumerate(exchanges) if exchange["kind"] == "compacted"), default=0)
    for exchange in exchanges[:last]:
        if exchange["reply"]:
            exchange["compacted_away"] = True


def fleet_homes(main_home: str | Path, extra: list[str] | None = None) -> tuple[list[dict], dict[str, Path]]:
    """The homes to read: the main home, then <extra> or every second mate its registry lists;
    and each second mate's parent home, whose state folder may hold the inbox a doorbell names."""
    homes = [{"id": "main", "home": Path(main_home).expanduser()}]
    if extra:
        homes += [{"id": Path(h).expanduser().name if Path(h).name != "firstmate" else Path(h).parent.name, "home": Path(h).expanduser()} for h in extra]
    else:
        homes += registered_secondmates(homes[0]["home"])
    return homes, {mate["id"]: homes[0]["home"] for mate in homes[1:]}


def thread_session(home: dict, chain: list[Path], loaded: dict[Path, dict], parent: Path | None, typed: bool = True, craft: bool = True) -> dict:
    """One conversation as the page shows it: the turns of a pane's sessions (each a parsed_log,
    oldest first), with the steering messages and task instructions they delivered, under the
    newest session's id. <typed> False leaves the typed asks out whatever the reader's flag says: the hosted copy takes none (the hold
    reasons they show are the backlog's text, which the copy never carries). <craft> False leaves Craft Anything alone (the hosted copy
    reads no project folder): with it, a conversation that is a Craft Anything build (craft_anything.project_for) is listed under that home,
    named by its project, and its turns carry the app's own stage lines (`app`)."""
    path = chain[-1]
    exchanges = chain_exchanges(chain, loaded)
    cwd = loaded[path]["cwd"]
    session_id = log_session_id(path)
    ids = [log_session_id(member) for member in chain]
    project = craft_anything.project_for(cwd, ids) if craft else None
    if project:
        home = {"id": craft_anything.HOME_ID, "home": project["folder"]}
    attach_inbox_bodies(exchanges, [h for h in (home["home"], parent) if h])
    where = Path(cwd).relative_to(home["home"]).as_posix() if cwd.startswith(str(home["home"]) + "/") else ""
    if where.startswith("state/.treehouse/"):
        where = "worker copy"  # a worker's isolated copy, not the home's own clone
    if project:
        where = project["name"]  # the page names the conversation by it: "Craft Anything · <project>"
        craft_anything.attach_app_lines(exchanges, craft_anything.app_lines(project))
    session = {"home": home["id"], "id": session_id, "ids": ids, "file": str(path), "where": where,
               "exchanges": exchanges}
    if is_copilot_log(path):
        session["agent"] = "copilot"  # the page turns Send off for it: only Claude and Codex panes can be sent to
    running = runs_on(loaded[path])
    if running:
        session["runs_on"] = running  # the index entry carries it, not the conversation's object (conversation_summary, live_from_payload)
    leader = leader_info(cwd)
    if leader:
        session["leader"] = leader
    mark_asks(exchanges)
    if leader:
        attach_task_tags(exchanges, chain, loaded, leader_home(cwd), leader["tasks"])
    if typed:
        typed_asks.annotate_exchanges(exchanges, typed_asks.Context(typed_asks.record_homes(home["home"], parent), ids, home["id"]))
    for exchange in exchanges:
        exchange.pop("typed_lines", None)  # what the typed-ask code read of the turn; the page never holds it
    return session


# ------------------------------------------------- which asks still wait on you
#
# A reply that asks is open only while nothing from you came after it. Once you wrote anything later
# the ask goes quiet (still drawn, no longer yellow); once you answered it, by a Reply pointer or a
# keyed line (the answer sheet types one), it is settled. A later message that points at nothing and
# answers no key leaves the ask quiet, never settled: quiet is a safe error, a wrong "settled" is not.

# "Re your reply at 09:04", "Re your reply at Mon 3 Nov 09:04" (live.js pointer()), then ` ("opening words"`.
POINTER = re.compile(
    r"Re your reply at (?:(?P<weekday>[A-Z][a-z]{2,3}),? (?P<day>\d{1,2}) (?P<month>[A-Z][a-z]{2,3}) )?(?P<hour>\d{2}):(?P<minute>\d{2})"
    r"(?: \(\"(?P<opening>.*?)\"\))?"
)
KEY_ANSWER = re.compile(r"\b([A-Z][0-9]{1,2})\s*=\s*([^;\n]*)")
KEY_ASKED = re.compile(r"\b([A-Z][0-9]{1,2})\s*=")


def reply_opening(reply: str, limit: int = 60) -> str:
    """The words a Reply pointer quotes for a reply: its first line with markup stripped, clipped (live.js pointer())."""
    first = next((re.sub(r"[*`_]", "", re.sub(r"^[\s#>*\-\d.)|]+", "", line)).strip() for line in reply.splitlines()
                  if re.sub(r"^[\s#>*\-\d.)|]+", "", line).strip()), "")
    first = re.sub(r"\s+", " ", re.sub(r"[`$\\]", "", first)).strip()
    return first if len(first) <= limit else first[: limit - 1].rstrip() + "…"


def pointer_matches(exchange: dict, pointer: re.Match, sent_at: float | None, local: dict | None = None) -> bool:
    """Whether a Reply pointer names this exchange's reply: the same minute (and day, when the pointer says one;
    otherwise the day the message was sent), and the quoted opening words when it quotes any. <local> keeps the local time of each
    reply asked about, for a caller that asks about every reply once for each pointer."""
    at = exchange["reply_at"] or exchange["at"]
    if not exchange["reply"] or not at:
        return False
    if local is None:
        when = time.localtime(at)
    else:
        when = local.get(at)
        if when is None:
            when = local[at] = time.localtime(at)
    if (when.tm_hour, when.tm_min) != (int(pointer["hour"]), int(pointer["minute"])):
        return False
    if pointer["day"]:
        if (when.tm_mday, time.strftime("%b", when)) != (int(pointer["day"]), pointer["month"][:3]):
            return False
    elif sent_at is not None and time.localtime(sent_at)[:3] != when[:3]:
        return False  # no day means the reply was from the day it was sent
    quoted = pointer["opening"]
    return quoted is None or reply_opening(exchange["reply"]).startswith(quoted.rstrip("…").strip()[:40])


def pointed_at(exchanges: list[dict], index: int, pointer: re.Match, local: dict | None = None) -> dict | None:
    """The one earlier reply a pointer names, or None when it names none or cannot tell two apart."""
    sent_at = exchanges[index]["at"]
    found = [e for e in exchanges[:index] if pointer_matches(e, pointer, sent_at, local)]
    return found[0] if len(found) == 1 else None


def asked_keys(reply: str) -> set[str]:
    """The answer keys a reply asks for: its open cards (the answer sheet's) and the keys on its "reply with" line."""
    if str(HERE) not in sys.path:
        sys.path.insert(0, str(HERE))  # python -I leaves the script's folder off the path
    from build_questionnaire import parse_questionnaire  # it imports this module, so only here
    keys: set[str] = set()
    questionnaire = parse_questionnaire(reply)
    if questionnaire:
        keys |= {card["key"] for card in questionnaire["cards"]}
        keys |= set(KEY_ASKED.findall(questionnaire["reply_line"]))
    else:
        for line in reply.splitlines():
            if re.search(r"\breply with\b", line, re.I):
                keys |= set(KEY_ASKED.findall(line))
    return keys


def answered_keys(text: str) -> set[str]:
    """The keys a message of yours answers (`A1=accept;A2=inline`). A key with no value, or the format's own
    placeholder (`A1=...`), answers nothing."""
    return {key for key, value in KEY_ANSWER.findall(text) if value.strip().strip(".…")}


def settle(exchange: dict, how: str, answer: dict) -> None:
    if exchange.get("ask_state") == "quiet":
        exchange.update(ask_state="settled", settled_by=how, answered_at=answer["at"])


def mark_asks(exchanges: list[dict]) -> None:
    """Give each reply that needs you an ask_state: open (nothing from you after it), quiet (you wrote
    something later that did not answer it) or settled (you answered it; settled_by says how). Replies that
    do not need you get none. Recomputed from the turns each time, never cached with the parsed log."""
    mine = [i for i, e in enumerate(exchanges) if e["source"] == "captain"]
    local: dict = {}  # the local time of each reply, which every pointer of every later message is checked against
    for index, exchange in enumerate(exchanges):
        for field in ("ask_state", "settled_by", "answered_at"):
            exchange.pop(field, None)
        if exchange["verdict"] == "needs-you":
            exchange["ask_state"] = "quiet" if any(m > index for m in mine) else "open"
    for later in mine:
        answer = exchanges[later]
        for pointer in POINTER.finditer(answer["input"]):
            target = pointed_at(exchanges, later, pointer, local)
            if target:
                settle(target, "reply", answer)
        remaining = answered_keys(answer["input"])
        asked: dict[int, set[str]] = {}
        # Each key answers the nearest earlier reply that asked it, so a later round that asks the same
        # key again takes the answer and an earlier round is settled only by keys it alone asked.
        for earlier in range(later - 1, -1, -1):
            if not remaining:
                break
            reply = exchanges[earlier]["reply"]
            if not reply or not any(key in reply for key in remaining):
                continue
            keys = asked.setdefault(earlier, asked_keys(reply)) & remaining
            if keys:
                settle(exchanges[earlier], "keyed", answer)
                remaining -= keys


def clip_words(text: str, limit: int) -> str:
    """One line of at most <limit> characters, markdown emphasis dropped; code spans stay (the page draws them) unless the cut left one open."""
    text = re.sub(r"\s+", " ", text.replace("**", "")).strip()
    if len(text) > limit:
        cut = text[: limit - 1]
        text = (cut.rsplit(" ", 1)[0] if " " in cut[limit // 2:] else cut).rstrip(" ,;:-") + "…"
    return text.replace("`", "") if text.count("`") % 2 else text


def sheet_cards(questionnaire: dict) -> list[dict]:
    """The open cards of a reply's answer sheet, as the reply's ask box lists them: key, question, and the
    recommended default when the card names one."""
    cards = []
    typed = questionnaire.get("typed")
    shown = [card for card in questionnaire["cards"] if not typed or card["key"] in typed["open"]]  # a typed ask lists what is still to answer
    for card in shown[:8]:
        recommended = next((o["value"] for o in card["options"] if o["recommended"]), "") or card["recommended"]
        cards.append({"key": card["key"], "q": clip_words(card["question"], 140),
                      **({"rec": clip_words(recommended, 80)} if recommended.strip() else {})})
    return cards


# A key the reader's answer sheet knows (build_questionnaire.KEY: one capital letter and one or two digits) named in a reply as a word of its own: E1, E1=a, E1-E3 (both ends), E1, E2.
KEY_MENTION = re.compile(r"(?<![A-Za-z0-9_])([A-Z][0-9]{1,2})(?![A-Za-z0-9_])")
CODE_FENCE = re.compile(r"^(```|~~~).*?^\1[ \t]*$", re.S | re.M)
CODE_SPAN = re.compile(r"`[^`\n]*`")


def key_mentions(reply: str) -> set[str]:
    """The keys a reply names in its prose: not in a code block or a code span (a command or an example is not a mention)."""
    prose = CODE_SPAN.sub(" ", CODE_FENCE.sub(" ", reply))
    return {found.group(1) for found in KEY_MENTION.finditer(prose)}


def link_key_mentions(exchanges: list[dict], asked: list[list[str]]) -> None:
    """Links for the keys a reply names (the owner, 2026-11-28: this layer makes them, not the model that runs the session). A reply that names a key (`E1`, `E1=a`, `E1-E3`, `E1, E2`) that an earlier reply of the conversation asked as a keyed card gets `key_links`, `{key: uid of the
    reply that asked it}`, and the page makes each such word a link to that reply (template.html linkKeyRefs). Keys are reused across days, so the reply is the most recent one
    that asked the key before this one; and a reply that asks a key itself (<asked> is what each reply asks, by the answer sheet's own reading of it) links nothing to an
    earlier asker of that key: its words are the new question. A key nothing earlier asked has no link."""
    latest: dict[str, str] = {}
    for exchange, keys in zip(exchanges, asked):
        if exchange.get("reply"):
            links = {key: latest[key] for key in sorted(key_mentions(exchange["reply"])) if key in latest and key not in keys}
            if links:
                exchange["key_links"] = links
        uid = exchange.get("uid")
        if uid:
            for key in keys:
                latest[key] = uid


def mark_sheets(sessions: list[dict]) -> None:
    """A reply that asks for keyed answers links to the answer sheet, which opens on it. A reply that names a key an earlier reply asked links to that reply
    (link_key_mentions)."""
    if str(HERE) not in sys.path:
        sys.path.insert(0, str(HERE))  # python -I leaves the script's folder off the path
    from build_questionnaire import reply_questionnaire  # it imports this module, so only here
    for session in sessions:
        asked: list[list[str]] = []
        for exchange in session["exchanges"]:
            questionnaire = reply_questionnaire(exchange)
            asked.append([card["key"] for card in questionnaire["cards"]] if questionnaire else [])
            if questionnaire:
                exchange["sheet"] = f"{session['id'][:8]}:{round(exchange['reply_at'] or exchange['at'] or 0)}"
                exchange["sheet_cards"] = sheet_cards(questionnaire)
                exchange["sheet_count"] = len(questionnaire["typed"]["open"] if questionnaire.get("typed") else questionnaire["cards"])  # sheet_cards stops at 8; the page says how many questions there are
        link_key_mentions(session["exchanges"], asked)


# ------------------------------------------------- which turns are about which task (a leader's conversation)
#
# task_tags.py runs the Tasks board's own rules (board/tagger.py) and reads its reply marks (board/marks.py) over a leader's turns; each turn comes out with
# `tags` ([[task id, why], ...]) or `tag_row` ("upkeep" or "none"). The page's task menu reads them. Recomputed from the turns each time, like the asks.

def reply_pointers(exchanges: list[dict]) -> dict[int, list[int]]:
    """{the index of one of your messages: the indexes of the replies its "Re your reply at 09:04" pointers name} (a pointer that names none, or cannot tell
    two apart, is left out)."""
    index_of = {id(exchange): i for i, exchange in enumerate(exchanges)}
    local: dict = {}
    found: dict[int, list[int]] = {}
    for index, exchange in enumerate(exchanges):
        if exchange.get("source") != "captain" or "Re your reply at" not in (exchange.get("input") or ""):
            continue
        named = [target for pointer in POINTER.finditer(exchange["input"]) for target in [pointed_at(exchanges, index, pointer, local)] if target is not None]
        if named:
            found[index] = [index_of[id(target)] for target in named]
    return found


def attach_task_tags(exchanges: list[dict], chain: list[Path], loaded: dict[Path, dict], home: Path | None, tasks: dict[str, dict]) -> None:
    """Tag the turns of a leader's conversation (task_tags.tag_exchanges): <tasks> is its home's backlog and archive (`leader_tasks`), <home> where its tasks' marks are."""
    sids = [log_session_id(member) for member in chain for _ in loaded[member]["exchanges"]]
    if len(sids) != len(exchanges):  # a turn the chain's logs did not give (none today): tag with the newest session, never mis-key a mark
        sids = [log_session_id(chain[-1])] * len(exchanges)
    task_tags.tag_exchanges(exchanges, sids, tasks, home, reply_pointers(exchanges))


MERGED_CHAIN_LIMIT = 40  # the most sessions one conversation holds once older listed sessions of its pane are read into it


def current_threads(threads: list[tuple]) -> tuple[list[tuple], set[str]]:
    """<threads> (each (home, chain, ...), a chain being a pane's sessions oldest first) with each pane's older listed sessions read into
    its newest one, and the ids of the sessions of the threads that went.

    A chain is cut at 20 sessions, counted back from the session it was asked for. An older session of a long-lived pane that is listed
    too (reopened by hand, starred) therefore ends its own chain at itself and never reaches the newer sessions, while the pane's newest
    session's chain holds it: the same conversation twice, once as a row that says "closed pane". A thread whose newest session is in
    another thread's chain, and whose own chain does not hold that thread's newest, is the older half of that conversation. It goes, and the
    sessions it holds before the newer thread's chain begins are put at the front of that chain (a divider marks each session), so the
    row that stays reads the pane's history back as far as the list reaches (at most MERGED_CHAIN_LIMIT sessions). Two threads that end at
    the same session are one: the one with the longer chain stays (the first, when they are as long), so a conversation asked for by its
    newest session does not hide the same conversation asked for by an older one."""
    lasts = [thread[1][-1] for thread in threads]
    gone = {i for i, thread in enumerate(threads)
            if any(j != i and lasts[j] != lasts[i] and lasts[i] in threads[j][1] and lasts[j] not in thread[1] for j in range(len(threads)))
            or any(j != i and lasts[j] == lasts[i] and (len(threads[j][1]), -j) > (len(threads[i][1]), -i) for j in range(len(threads)))}
    kept = []
    for i, thread in enumerate(threads):
        if i in gone:
            continue
        chain = list(thread[1])
        pending = [j for j in sorted(gone) if lasts[j] != chain[-1]]
        while True:
            held = set(chain)
            joined = next((j for j in pending if lasts[j] in held), None)
            if joined is None:
                break
            pending.remove(joined)
            chain = [member for member in threads[joined][1] if member not in held] + chain
        kept.append((thread[0], chain[-MERGED_CHAIN_LIMIT:], *thread[2:]))
    return kept, {log_session_id(member) for i in gone for member in threads[i][1]}


def build(args) -> dict:
    # The build time is taken before any log is read, so a turn written while this build runs
    # leaves its log newer than the stamp and the server rebuilds again.
    started = time.time()
    homes, parent_of = fleet_homes(args.main_home, args.home)

    # (home, session file, parsed log) for every session to show.
    out_dir = Path(args.out).expanduser().parent
    cache = out_dir / "parsed"
    chosen = []
    listed = bool(args.session or args.listed)
    if listed:
        for name in args.session or []:
            path = find_session_file(name)
            if not path:
                raise SystemExit(f"session not found: {name}")
            log = parsed_log(path, cache)
            chosen.append((session_home(homes, log["cwd"]), path, log))
        starts = [log["first_time"] for _, _, log in chosen if log["first_time"] is not None]
        since = min(starts) if args.since_hours is None and starts else time.time() - (args.since_hours or 72) * 3600
    else:
        since = time.time() - (args.since_hours or 72) * 3600
        chosen = [(home, path, parsed_log(path, cache)) for home in homes for path in home_sessions(home["home"], since)]

    # A pane cleared with /clear, or with Claude restarted in it, goes on in a new session
    # log: read the sessions it ran as one conversation, newest last, under the newest id.
    # The pane each session ran in comes from Herdr now and the pane-label cache before.
    live = herdr_panes()
    pane_labels([], out_dir / "pane-labels.json", live)
    threads: list[tuple[dict, list[Path], dict[Path, dict]]] = []
    for home, path, log in chosen:
        if any(path in chain for _, chain, _ in threads):
            continue
        threads.append((home, session_chain(path), {path: log}))
    threads, held = current_threads(threads)  # a conversation a newer one of its pane holds is not listed again, and its logs are not read for it
    threads = [(home, chain, {member: (known[member] if member in known else parsed_log(member, cache)) for member in chain}) for home, chain, known in threads]
    prune_parsed(cache)

    sessions = []
    timeline = fleet_timeline_on()
    fleet = collect_fleet(homes, since) if timeline else []
    records = supervision.Homes([home["home"] for home in homes])
    for home, chain, loaded in threads:
        session = thread_session(home, chain, loaded, parent_of.get(home["id"]))
        newest = loaded[chain[-1]]
        running = records.with_facts(session.get("runs_on"), session["id"], newest["cwd"], newest.get("model_at"))
        if running:
            session["runs_on"] = running
        sessions.append(session)
        for event in captain_events(home, session["exchanges"], since) if timeline else []:
            event["session"] = session["id"]
            fleet.append(event)
    if not getattr(args, "stats", False):
        write_home_watch(out_dir, records.watch_list())
    link_turns(fleet, sessions)
    fleet.sort(key=lambda event: event["at"])
    mark_sheets(sessions)
    documents = attach_documents(sessions, html=True, images=True)
    attach_task_files(sessions, documents)
    labels = pane_labels([sid for s in sessions for sid in s["ids"]], out_dir / "pane-labels.json", live)
    reopened = set(read_ids(out_dir / "reopened.txt"))
    for session in sessions:
        session["pane"] = tab_pane(labels, session["ids"])
        owner = pane_owner(labels, session["ids"])
        if owner:
            session["pane_session"] = owner  # the page looks the live pane up, and sends, by this id (no pane runs the tab's own)
        session["reopened"] = bool(reopened & set(session["ids"]))
    closed = closed_panes(out_dir / "pane-labels.json", live, {sid for s in sessions for sid in s["ids"]} | held) if listed else []
    if listed:
        # Chosen sessions read newest activity first; the page opens on the first one.
        sessions.sort(key=lambda s: max((e["reply_at"] or e["at"] or 0) for e in s["exchanges"]) if s["exchanges"] else 0, reverse=True)
    summaries = [summary for summary in (home_summary(home) for home in homes) if summary]
    return {"generated": started, "since": since, "homes": [h["id"] for h in homes], "sessions": sessions, "fleet": fleet,
            "summaries": summaries, "chosen": listed, "documents": documents, "closed": closed, "fleet_timeline": timeline}


CLAUDE_SESSIONS = Path.home() / ".claude" / "sessions"
DEFAULT_CLAUDE_SESSIONS = CLAUDE_SESSIONS


def claude_session_dirs() -> list[Path]:
    """The folders of running Claude Code processes' records: ~/.claude/sessions and each other Claude config folder's. A
    CLAUDE_SESSIONS that something else points at (a test) is read alone."""
    if CLAUDE_SESSIONS != DEFAULT_CLAUDE_SESSIONS:
        return [CLAUDE_SESSIONS]
    return [CLAUDE_SESSIONS, *(home / "sessions" for home in other_claude_homes())]


def running_claude_sessions() -> dict[int, str]:
    """pid -> session id of every running Claude Code process, from the record each keeps
    in <its config folder>/sessions (it follows /clear and --resume): ~/.claude's and every other config folder's."""
    found = {}
    for folder in claude_session_dirs():
        for record in sorted(folder.glob("*.json")):
            try:
                data = json.loads(record.read_text(encoding="utf-8"))
                pid, session = int(data["pid"]), str(data["sessionId"])
                os.kill(pid, 0)
            except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError):
                continue
            found[pid] = session
    return found


def pane_session(claimed: str | None, process_info: dict | None, running: dict[int, str]) -> str | None:
    """The Claude session a pane really runs. Herdr keeps the id it was first told even when
    Claude is restarted in the same pane (Firstmate swaps a worker's model that way), so an id
    no running Claude process holds is checked against the pane's foreground process."""
    if not running or claimed in running.values() or process_info is None:
        return claimed
    processes = process_info.get("foreground_processes") or []
    for process in processes:
        if process.get("pid") in running:
            return running[process["pid"]]
    if any(process.get("argv0") == "claude" for process in processes):
        return claimed  # a Claude process without its record: nothing better to go on
    return None  # Claude has exited; the pane holds a shell


def codex_process(process: dict) -> bool:
    """Whether a foreground process is the native Codex CLI."""
    argv0 = str(process.get("argv0") or "")
    command = str(process.get("command") or process.get("cmdline") or "")
    return Path(argv0).name == "codex" or bool(re.search(r"(?:^|[/\\s])codex(?:$|[/\\s])", command))


def codex_pane_session(claimed: str | None, process_info: dict | None) -> str | None:
    """Map a live Codex pane to its native root rollout by foreground cwd."""
    if not process_info:
        return None
    processes = process_info.get("foreground_processes") or []
    for process in processes:
        if not isinstance(process, dict) or not codex_process(process):
            continue
        cwd = process.get("cwd") or process_info.get("cwd")
        if not isinstance(cwd, str) or not cwd:
            continue
        candidates = codex_log_index()[2].get(os.path.realpath(cwd))
        if candidates:
            metadata = codex_metadata(candidates)
            if metadata:
                return metadata["session"]
    return None


def copilot_process(process: dict) -> bool:
    """Whether a foreground process is the Copilot CLI (a process named copilot)."""
    command = str(process.get("command") or process.get("cmdline") or "").split(None, 1)
    return Path(str(process.get("argv0") or "")).name == "copilot" or bool(command and Path(command[0]).name == "copilot")


# A Copilot process writes `<time> [INFO] Registering foreground session: <id>` to its own log when it starts on a session and again at
# each /resume and /new, so the newest such line names the session its pane shows. That log is rotated at 10 MB into
# process-<start>-<pid>.1.log (and fills thousands of lines a minute in a fault of some builds), so the line can end up in the rotated file
# or be gone. The reader therefore reads every file of the process, keeps the newest line any look saw, and writes it to
# COPILOT_PANES_FILE (a process's key is its start time and pid), which the next look, here or in api.js, reads when the logs no longer say.
COPILOT_PROCESS_LOG = re.compile(r"process-(\d+)-(\d+)(?:\.\d+)?\.log")
COPILOT_REGISTERED = re.compile(rb"(\d{4}-\d\d-\d\dT[\d:.]+Z) \[[A-Z]+\] Registering foreground session: ([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})")
COPILOT_LOG_READ_MAX = 64 * 1024 * 1024  # a process log is read up to this much of its end, at the first look
COPILOT_PANES_FILE = DEFAULT_OUT.parent / "copilot-panes.json"
COPILOT_PANES_KEEP_DAYS = 14
_COPILOT_LOG_SCAN: dict[Path, tuple[int, int, tuple[str, str] | None]] = {}  # a process log -> (its inode, bytes read so far, its newest marker)
_COPILOT_SEEN: dict[str, tuple[str, str]] = {}  # "<start>-<pid>" -> the newest (time, session) marker any look saw


def copilot_log_marker(log: Path) -> tuple[str, str] | None:
    """(time, session id) of the newest registering line in one process log. Each look reads only what the log gained since
    the last one (and a line the last look ended in the middle of, whole)."""
    try:
        info = log.stat()
    except OSError:
        return None
    size = info.st_size
    inode, done, found = _COPILOT_LOG_SCAN.get(log, (info.st_ino, 0, None))
    if inode != info.st_ino or size < done:
        done, found = 0, None  # a rotation put another file at this name: read it from its start
    if size > done:
        start = max(0, done - 160, size - COPILOT_LOG_READ_MAX)
        try:
            with log.open("rb") as handle:
                handle.seek(start)
                data = handle.read(size - start)
        except OSError:
            return found
        for match in COPILOT_REGISTERED.finditer(data):
            marker = (match.group(1).decode(), match.group(2).decode())
            if found is None or marker >= found:
                found = marker
        _COPILOT_LOG_SCAN[log] = (info.st_ino, size, found)
    return found


def copilot_panes_read() -> dict:
    try:
        value = json.loads(COPILOT_PANES_FILE.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}
    return value if isinstance(value, dict) else {}


def copilot_panes_remember(key: str, marker: tuple[str, str]) -> None:
    """Keep a process's newest marker, dropping the processes of the last COPILOT_PANES_KEEP_DAYS' older neighbours."""
    stored = copilot_panes_read()
    cutoff = (time.time() - COPILOT_PANES_KEEP_DAYS * 86400) * 1000
    stored = {k: v for k, v in stored.items() if isinstance(v, dict) and k.split("-", 1)[0].isdigit() and int(k.split("-", 1)[0]) >= cutoff}
    stored[key] = {"at": marker[0], "session": marker[1]}
    try:
        private_folder(COPILOT_PANES_FILE.parent)
        write_private(COPILOT_PANES_FILE, json.dumps(stored, indent=1, sort_keys=True))
    except OSError:
        pass


def copilot_pid_session(pid: int) -> str | None:
    """The session the Copilot process <pid> shows: the newest session its logs or an earlier look registered for it, else the session
    folder holding its inuse.<pid>.lock when that has a conversation (the lock names only the session the process started on, so a
    /resume leaves it behind). None when neither says: never guessed from a label or a folder."""
    state = COPILOT_HOME / "session-state"
    files = []
    try:
        for log in (COPILOT_HOME / "logs").iterdir():
            match = COPILOT_PROCESS_LOG.fullmatch(log.name)
            if match and int(match.group(2)) == pid:
                files.append((int(match.group(1)), log))
    except OSError:
        pass
    if files:  # the process that runs now is the latest one to have had this pid
        started = max(start for start, _ in files)
        key = f"{started}-{pid}"
        known = _COPILOT_SEEN.get(key)
        if known is None:
            stored = copilot_panes_read().get(key)
            if isinstance(stored, dict) and isinstance(stored.get("at"), str) and isinstance(stored.get("session"), str):
                known = (stored["at"], stored["session"])
        best = known
        for start, log in files:
            marker = copilot_log_marker(log) if start == started else None
            if marker and (best is None or marker > best):
                best = marker
        if best and best != known:
            copilot_panes_remember(key, best)
        if best:
            _COPILOT_SEEN[key] = best
            if SESSION_ID_RE.fullmatch(best[1]) and (state / best[1]).is_dir():
                return best[1]
    locks = []
    try:
        for lock in state.glob(f"*/inuse.{pid}.lock"):
            if SESSION_ID_RE.fullmatch(lock.parent.name) and (lock.parent / COPILOT_EVENTS).is_file():
                locks.append((lock.stat().st_mtime, lock.parent.name))
    except OSError:
        pass
    return max(locks)[1] if locks else None


def copilot_pane_session(process_info: dict | None) -> str | None:
    """Map a live Copilot pane to the session its foreground Copilot process shows, or None (never guessed from a label or a folder)."""
    if not process_info:
        return None
    for process in process_info.get("foreground_processes") or []:
        if isinstance(process, dict) and copilot_process(process) and isinstance(process.get("pid"), int):
            found = copilot_pid_session(process["pid"])
            if found:
                return found
    return None


def herdr_panes() -> dict[str, dict]:
    """Session id -> the Herdr pane running it, from every running Herdr session (see herdr_inventory)."""
    return herdr_inventory()[0]


# A pane id ("w1:p2") names one pane only within one life of a Herdr session: a session
# deleted and made again under the same name hands out the same low ids to new panes. A
# restart keeps the session's folder, and with it the panes and their ids, so the folder's
# identity marks the life. Name -> life, for every running session the last inventory read.
HERDR_LIVES: dict[str, str] = {}
# Name -> when each running Herdr session's server started (its socket's creation time), for the same sessions. A
# pane back from a Herdr restart shows no agent until Claude is started in it, so panes without one are only
# taken for stopped while the server is older than reader.HERDR_GRACE.
HERDR_STARTS: dict[str, float] = {}


def herdr_life(herdr_session: dict) -> str:
    try:
        return str(os.stat(herdr_session.get("session_dir") or "").st_ino)
    except (OSError, ValueError):
        return ""


def herdr_inventory() -> tuple[dict[str, dict], set[tuple[str, str]] | None]:
    """Session id -> the Herdr pane running it, and every pane Herdr lists, from every running Herdr session.

    The second value holds (Herdr session, pane id) of every pane, with or without an agent
    in it, so a caller can tell a pane that has closed (its id is gone: Herdr never reuses
    one within a session's life, see HERDR_LIVES) from a pane whose agent has not come back yet. It is None when a running Herdr
    session could not be read, since a pane missing from a partial list has not closed.

    Read-only: `herdr session list`, `pane list`, `tab list`, and `pane process-info` for
    Claude, Codex or Copilot panes when their identity needs checking. No Herdr, no labels.
    """
    if _FROZEN is not None and _FROZEN_PANES:
        panes, pane_ids = _FROZEN_PANES[0]
        return dict(panes), None if pane_ids is None else set(pane_ids)
    panes, pane_ids = read_herdr()
    if _FROZEN is not None:
        _FROZEN_PANES[:] = [(dict(panes), None if pane_ids is None else set(pane_ids))]
    return panes, pane_ids


def read_herdr() -> tuple[dict[str, dict], set[tuple[str, str]] | None]:
    """herdr_inventory's reading of Herdr: its commands, asked now."""
    def call(*argv):
        try:
            # The sync's passphrase (sync.py --seal) is for sealing only; a Herdr that starts its server from
            # this call must not hand it to every pane's shell.
            env = {name: value for name, value in os.environ.items() if name != "HOSTED_READER_PASSPHRASE"}
            done = subprocess.run(["herdr", *argv], capture_output=True, text=True, timeout=10, env=env)
            return json.loads(done.stdout) if done.returncode == 0 else None
        except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
            return None

    listing = call("session", "list", "--json") or {}
    running = running_claude_sessions()
    panes = {}
    pane_ids: set[tuple[str, str]] | None = set()
    HERDR_LIVES.clear()
    HERDR_STARTS.clear()
    for herdr_session in listing.get("sessions") or []:
        name = herdr_session.get("name") or ""
        if not herdr_session.get("running") or name.startswith("-"):
            continue
        HERDR_LIVES[name] = life = herdr_life(herdr_session)
        try:
            HERDR_STARTS[name] = os.stat(herdr_session.get("socket_path") or "").st_mtime
        except (OSError, ValueError):
            pass  # unknown: its panes without an agent are kept
        panes_reply = call("--session", name, "pane", "list")
        if panes_reply is None:
            pane_ids = None
            continue
        panes_result = panes_reply.get("result") or {}
        tabs_result = (call("--session", name, "tab", "list") or {}).get("result") or {}
        found = panes_result.get("panes") or []
        if pane_ids is not None:
            pane_ids.update((name, pane["pane_id"]) for pane in found if pane.get("pane_id"))
        for pane in found:
            claimed = (pane.get("agent_session") or {}).get("value")
            if pane.get("agent") == "codex" and pane.get("pane_id"):
                info = ((call("--session", name, "pane", "process-info", "--pane", pane["pane_id"]) or {}).get("result") or {}).get("process_info")
                actual = codex_pane_session(claimed, info)
                pane["agent_session"] = {**(pane.get("agent_session") or {}), "value": actual}
            if pane.get("agent") == "copilot" and pane.get("pane_id"):  # Herdr names no session for a Copilot pane
                info = ((call("--session", name, "pane", "process-info", "--pane", pane["pane_id"]) or {}).get("result") or {}).get("process_info")
                pane["agent_session"] = {**(pane.get("agent_session") or {}), "value": copilot_pane_session(info)}
            # Herdr also keeps the session id of an agent that has exited: the pane then names no agent at all
            # and its state is unknown, while its shell runs in the foreground. So a session id no running
            # Claude holds is checked against the pane's foreground whether or not Herdr still names Claude.
            retained = bool(claimed) and not pane.get("agent")
            if (pane.get("agent") == "claude" or retained) and running and claimed not in running.values() and pane.get("pane_id"):
                info = ((call("--session", name, "pane", "process-info", "--pane", pane["pane_id"]) or {}).get("result") or {}).get("process_info")
                actual = pane_session(claimed, info, running)
                pane["agent_session"] = {**(pane.get("agent_session") or {}), "value": actual}
        panes.update(pane_index(name, found, tabs_result.get("tabs") or [], life))
    return panes, pane_ids


def pane_index(herdr_session: str, panes: list[dict], tabs: list[dict], life: str = "") -> dict[str, dict]:
    """Session id -> {label, title, herdr, pane, life, status} for the agent panes of one Herdr session.

    label is the name Herdr shows for the pane: its own label, else its tab's
    label. title is the terminal title the agent set ("Tidy the shed list").
    status is the agent's state as Herdr reported it then (the hosted copy shows it as of
    its build; the served local page asks Herdr again every few seconds).
    """
    tab_labels = {tab.get("tab_id"): tab.get("label") or "" for tab in tabs}
    found = {}
    for pane in panes:
        raw_session = (pane.get("agent_session") or {}).get("value")
        session = canonical_session_id(raw_session) if isinstance(raw_session, str) else None
        session = session or raw_session
        if not session:
            continue
        title = pane.get("terminal_title_stripped") or ""
        label = pane.get("label") or tab_labels.get(pane.get("tab_id")) or title
        found[session] = {"label": label, "title": title, "herdr": herdr_session, "pane": pane.get("pane_id") or "",
                          "status": pane.get("agent_status") or ""}
        if life:
            found[session]["life"] = life
    return found


def pane_labels(session_ids: list[str], cache_path: Path, live: dict[str, dict] | None = None) -> dict[str, dict]:
    """Live pane labels for these sessions, falling back to the last label seen when a pane has closed."""
    try:
        cache = json.loads(cache_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        cache = {}
    if live is None:
        live = herdr_panes()
    cache.update(live)
    remember_panes(cache, live)
    try:
        write_private(cache_path, json.dumps(cache, indent=1, sort_keys=True))
    except OSError:
        pass
    return {sid: {**cache[sid], "live": sid in live} for sid in session_ids if sid in cache}


def remember_panes(history: dict[str, dict], live: dict[str, dict]) -> None:
    """What session_chain knows of Herdr: every pane a session was seen in, which joins a pane's sessions across a restart, and the
    sessions a live pane runs now, on one of which a chain ends (resumed_tail)."""
    _PANE_HISTORY.clear()
    _PANE_HISTORY.update(history)
    _LIVE_PANES.clear()
    _LIVE_PANES.update(live)


def read_ids(path: Path) -> list[str]:
    try:
        return [line.strip() for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
    except OSError:
        return []


def closed_panes(cache_path: Path, live: dict[str, dict], shown: set[str], days: float = 14, limit: int = 40) -> list[dict]:
    """Sessions whose Herdr pane has closed and that the page does not show, newest first.

    They come from the pane-label cache (every session seen in a pane), so the page can offer
    to reopen one for reading. Only those whose log changed in the last <days> are offered.
    """
    try:
        cache = json.loads(cache_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return []
    if not live:
        return []  # with no live pane at all, Herdr is not running and nothing can be told closed
    since = time.time() - days * 86400
    found = []
    for sid, pane in cache.items():
        if sid in live or sid in shown:
            continue
        path = find_session_file(sid)
        try:
            at = path.stat().st_mtime if path else 0
        except OSError:
            continue
        if at >= since:
            found.append({"id": sid, "label": pane.get("label") or sid[:8], "title": pane.get("title") or "", "herdr": pane.get("herdr") or "", "at": at,
                          "path": path})
    found.sort(key=lambda item: item["at"], reverse=True)
    # A pane cleared with /clear left several sessions, which read as one conversation under the
    # newest. Only sessions sharing a pane label can be one pane, so only those chains are walked.
    offered, joined = [], set()
    for item in found:
        if item["id"] in joined:
            continue
        if sum(other["herdr"] == item["herdr"] and other["label"] == item["label"] for other in found) > 1:
            joined.update(log_key(member) for member in session_chain(item["path"]))
        offered.append({k: v for k, v in item.items() if k != "path"})
    return offered[:limit]


def session_home(homes: list[dict], cwd: str) -> dict:
    """The home whose folder holds the session's working directory (longest match), else main."""
    inside = [h for h in homes if cwd == str(h["home"]) or cwd.startswith(str(h["home"]) + "/")]
    return max(inside, key=lambda h: len(str(h["home"])), default=homes[0])


def first_time(records: list[dict]) -> float | None:
    return next((t for t in (iso_to_epoch(r.get("timestamp")) for r in records) if t is not None), None)


def home_summary(home: dict) -> dict | None:
    """What the home itself records as waiting on the captain (state/home-summary.json)."""
    path = home["home"] / "state" / "home-summary.json"
    try:
        summary = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    keep = ("id", "verb", "summary", "reason", "hold_age_days", "hold_until")
    return {"home": home["id"], "valid": bool(summary.get("valid")), "generated": summary.get("generated"),
            "decisions_open": [{k: d.get(k) for k in keep} for d in summary.get("decisions_open") or []]}


def link_turns(fleet: list[dict], sessions: list[dict], window: float = 1800) -> None:
    """Give each structured event the raw turn that handled it, when one is in a loaded session.

    A status line wakes its parent home with a signal naming the status file; a
    steer reaches a secondmate as a firstmate doorbell shortly after it is written.
    The earliest matching turn within <window> seconds after the event wins (on a tie, the first
    session, then the first turn). Turns are indexed by home and start time, so each event looks
    only at its home's turns inside the window: the hosted copy links every fleet session at once.
    """
    turns: dict[str, list[tuple]] = {}
    for order, session in enumerate(sessions):
        for index, exchange in enumerate(session["exchanges"]):
            if exchange["at"] is None:
                continue
            tasks = [exchange.get("signal_task")] + [notice["signal_task"] for notice in exchange["notices"]]
            turns.setdefault(session["home"], []).append((exchange["at"], order, index, session["id"], tasks, exchange["source"] == "firstmate"))
    for found in turns.values():
        found.sort(key=lambda turn: turn[:3])
    starts = {home: [turn[0] for turn in found] for home, found in turns.items()}
    for event in fleet:
        if event["kind"] not in ("status", "inbox") or "session" in event:
            continue
        home = event["home"] if event["kind"] == "status" else event["to"]
        found = turns.get(home, [])
        for at, _, index, session_id, tasks, firstmate in found[bisect.bisect_left(starts.get(home, []), event["at"]):]:
            if at - event["at"] > window:
                break
            if (event["task"] in tasks) if event["kind"] == "status" else firstmate:
                event["session"], event["ref"] = session_id, index
                break


# ------------------------------------------------- files a reply names (documents)

# A markdown file name or path as written in a message: `requirements.md`, 02-Projects/x/work-log.md,
# /abs/path.md, ~/notes.md. A web URL is left out (it reads as //host/... once its scheme is cut
# off); a file:// URL is read as the path it names. HTML files (.html, .htm) are named the same way.
MD_MENTION = re.compile(r"[\w.~/@+-]*[\w-]\.md(?![\w/-])")
HTML_MENTION = re.compile(r"[\w.~/@+-]*[\w-]\.html?(?![\w/-])")
# Image files are named the same way, in any case (a camera's IMG_1.JPG): the types a browser shows in an <img>.
IMAGE_MENTION = re.compile(r"[\w.~/@+-]*[\w-]\.(?:png|jpe?g|gif|webp|svg)(?![\w/-])", re.I)
NAME_RUN = re.compile(r"[\w.~/@+-]+")  # the characters the mention regexes' names are made of
NAME_END = re.compile(r"[\w-]\.md(?![\w/-])")
HTML_NAME_END = re.compile(r"[\w-]\.html?(?![\w/-])")
IMAGE_SUFFIX = re.compile(r"\.(?:png|jpe?g|gif|webp|svg)", re.I)
IMAGE_NAME_END = re.compile(r"[\w-]\.(?:png|jpe?g|gif|webp|svg)(?![\w/-])", re.I)
IMAGE_TYPES = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp", ".svg": "image/svg+xml"}


def file_mentions(text: str, suffix, name_end: re.Pattern):
    """(start, name) for each match the mention regex (MD_MENTION for ".md", HTML_MENTION for ".htm", IMAGE_MENTION for IMAGE_SUFFIX) gives, in the same order, in linear time.

    A match cannot leave a run of name characters, and within one it runs from the run's
    start to its last place where a name can end, so each run holds one match at most. The
    regex itself backtracks over a long run with no .md in it, and a pasted log or blob
    made one turn take minutes. <suffix> is the text every name ends in, or a pattern for
    the several endings of one kind of file.
    """
    for run in NAME_RUN.finditer(text):
        start, end = run.span()
        if isinstance(suffix, str):
            at = text.rfind(suffix, start, end)
            while at > start:
                found = name_end.match(text, at - 1)
                if found:
                    yield start, text[start:found.end()]
                    break
                at = text.rfind(suffix, start, at + len(suffix) - 1)
        else:
            for at in reversed([m.start() for m in suffix.finditer(text, start, end)]):
                found = name_end.match(text, at - 1) if at > start else None
                if found:
                    yield start, text[start:found.end()]
                    break


# A rebuild scans every reply and message again for the file names it mentions, though almost none changed since the last one.
# What a text mentions depends on the text alone, so it is kept by a digest of the text (never the text itself) for a process
# that builds more than once.
_MENTIONS: dict[tuple[bytes, str], tuple] = {}
MENTIONS_KEPT = 20000


def kept_mentions(text: str, suffix, name_end: re.Pattern):
    key = (hashlib.sha1(text.encode("utf-8", "surrogatepass")).digest(), suffix)
    found = _MENTIONS.get(key)
    if found is None:
        if len(_MENTIONS) >= MENTIONS_KEPT:
            _MENTIONS.clear()
        found = _MENTIONS[key] = tuple(file_mentions(text, suffix, name_end))
    return iter(found)


def md_mentions(text: str):
    return kept_mentions(text, ".md", NAME_END)


def html_mentions(text: str):
    return kept_mentions(text, ".htm", HTML_NAME_END)


def image_mentions(text: str):
    return kept_mentions(text, IMAGE_SUFFIX, IMAGE_NAME_END)


FILE_URL = re.compile(r"\bfile://(?=/)")
CD_LINE = re.compile(r"^\s*cd\s+(\"[^\"\n]+\"|'[^'\n]+'|[^\s;&|]+)", re.M)
MAX_DOCUMENT_BYTES = 512 * 1024
# An HTML file is not embedded, only served on request (api.js), so its limit is about what a browser takes comfortably.
MAX_HTML_BYTES = 8 * 1024 * 1024
# An image is served the same way (api.js), and a full-page screenshot of a long page or a Retina display is several MB of PNG.
MAX_IMAGE_BYTES = 10 * 1024 * 1024
# Besides the home folder, the temp folders agents write reports and scratch notes to. Agents
# quote paths from untrusted material, so a named file anywhere else is never embedded.
TEMP_ROOTS = (Path("/tmp"), Path(tempfile.gettempdir()))


def tool_documents(tool_input, cwd: str) -> list[str]:
    """Markdown, HTML and image files a tool call names, as absolute paths that may not exist.

    A path field (Read, Edit and Write give `file_path`) is taken whole. A shell
    command's file names start from its latest `cd` before them, else from the
    working directory, so `cd ~/copy && cat prds/x/requirements.md` counts.
    """
    if not isinstance(tool_input, dict):
        return []
    found = []
    for key, value in tool_input.items():
        if not isinstance(value, str):
            continue
        if key.endswith("path") and (MD_MENTION.fullmatch(value) or HTML_MENTION.fullmatch(value) or IMAGE_MENTION.fullmatch(value)):
            tokens, cds = [(0, value)], []
        elif key == "command":
            tokens = [(at, token) for at, token in [*md_mentions(value), *html_mentions(value), *image_mentions(value)] if not token.startswith("//")]
            cds = [(m.start(), os.path.expanduser(m.group(1).strip("\"'"))) for m in CD_LINE.finditer(value)]
        else:
            continue
        for at, token in tokens:
            base = next((d for start, d in reversed(cds) if start < at and os.path.isabs(d)), cwd)
            path = os.path.join(base, os.path.expanduser(token))
            if os.path.isabs(path):
                found.append(os.path.normpath(path))
    return found


class Touched:
    """The paths a session's tool calls named so far, oldest first, found again by their last name: a reply that names
    `requirements.md` asks which of thousands of touched paths end that way, once per mention."""

    def __init__(self) -> None:
        self.paths: list[str] = []
        self.by_name: dict[str, list[str]] = {}

    def extend(self, paths) -> None:
        for path in paths:
            self.paths.append(path)
            self.by_name.setdefault(os.path.basename(path), []).append(path)

    def __iter__(self):
        return iter(self.paths)

    def __reversed__(self):
        return reversed(self.paths)

    def __len__(self) -> int:
        return len(self.paths)

    def __bool__(self) -> bool:
        return bool(self.paths)


_ROOTS: dict[tuple, list[Path]] = {}


def mention_roots() -> list[Path]:
    """The home folder and the temp folders, as the file system resolves them (kept: this is asked once per mention)."""
    key = (str(Path.home()), *map(str, TEMP_ROOTS))
    roots = _ROOTS.get(key)
    if roots is None:
        roots = _ROOTS[key] = [root.resolve() for root in (Path.home(), *TEMP_ROOTS)]
    return roots


def resolve_mention(token: str, cd_dirs: list[Path], cwd: str, touched: list[str] = (), limit: int = MAX_DOCUMENT_BYTES) -> Path | None:
    """The existing file (at most <limit> bytes) a reply means by <token>, or None.

    An absolute or ~ path is taken as written. A relative one is tried, in order,
    under each directory an earlier `cd` line in the reply named (latest first),
    then as the end of a path the session's own tool calls named so far (latest
    first, since agents name a file they just edited by its short name), then
    under the turn's working directory and each of its parents below the home
    folder, since agents often name files from their repository's root. The file
    found must lie, once links are followed, under the home folder or a temp folder.
    """
    roots = mention_roots()
    raw = Path(os.path.expanduser(token))
    if raw.is_absolute():
        candidates = [raw]
    else:
        candidates = [base / raw for base in cd_dirs]
        wanted = raw.parts
        if isinstance(touched, Touched):
            named = touched.by_name.get(wanted[-1], ()) if wanted else ()
            candidates += [Path(path) for path in reversed(named) if Path(path).parts[-len(wanted):] == wanted]
        else:
            candidates += [Path(path) for path in reversed(touched) if Path(path).parts[-len(wanted):] == wanted]
        if cwd:
            here = Path(cwd)
            home = Path.home()
            candidates += [base / raw for base in [here] + [parent for parent in here.parents if home in parent.parents]]
    for candidate in candidates:
        try:
            if candidate.is_file() and candidate.stat().st_size <= limit:
                found = candidate.resolve()
                if any(found.is_relative_to(root) for root in roots):
                    return found
        except OSError:
            continue
    return None


def cd_lines(text: str) -> tuple[str, list[tuple[int, Path]]]:
    """A message without its file:// prefixes, and where each `cd` line in it starts and the folder it names: what named_files starts
    from, once for the markdown, HTML and image files a message can name (<prepared> of named_files)."""
    text = FILE_URL.sub("", text)
    return text, [(m.start(), Path(os.path.expanduser(m.group(1).strip("\"'")))) for m in CD_LINE.finditer(text)]


def named_files(text: str, cwd: str, touched: list[str] = (), mentions=md_mentions, limit: int = MAX_DOCUMENT_BYTES,
                prepared: tuple[str, list[tuple[int, Path]]] | None = None) -> list[tuple[int, str, Path]]:
    """(where in the text, as written, file) for each existing file a message names by <mentions>, in order, once each."""
    text, cds = prepared or cd_lines(text)
    found: list[tuple[int, str, Path]] = []
    for start, token in mentions(text):
        if token.startswith("//"):
            continue
        cd_dirs = [d for at, d in reversed(cds) if at < start and d.is_absolute()]
        path = resolve_mention(token, cd_dirs, cwd, touched, limit)
        if path and all(path != known for _, _, known in found):
            found.append((start, token, path))
    return found


def named_documents(text: str, cwd: str, touched: list[str] = ()) -> list[tuple[str, Path]]:
    """(as written, file) for each existing markdown file a message names, in order, once each."""
    return [(token, path) for _, token, path in named_files(text, cwd, touched)]


def named_html(text: str, cwd: str, touched: list[str] = (), prepared=None) -> list[tuple[int, str, Path]]:
    """(where in the text, as written, file) for each existing HTML file a message names, in order, once each."""
    return named_files(text, cwd, touched, html_mentions, MAX_HTML_BYTES, prepared)


def named_images(text: str, cwd: str, touched: list[str] = (), prepared=None) -> list[tuple[int, str, Path]]:
    """(where in the text, as written, file) for each existing image file a message names, in order, once each."""
    return named_files(text, cwd, touched, image_mentions, MAX_IMAGE_BYTES, prepared)


# A markdown document that shows a picture says so with `![alt](path)` or `<img src="path">`, the path from the document's own folder
# (a PRD's `release-1-screens/l2.png`). No reply need name that file, so the document's own text is where it is found.
EMBEDDED_IMAGE = re.compile(r"!\[[^\]\n]*\]\(\s*<?([^)\s>]+)|<img\b[^<>]*?\bsrc\s*=\s*[\"']([^\"']+)", re.I)


def embedded_images(text: str, folder: Path) -> list[tuple[str, Path]]:
    """(as written, file) for each existing image a markdown text shows, in order, once each.

    Addresses (`https:`, `data:`) are not files. A relative path starts at <folder>, the document's own; the file
    must be under the home folder or a temp folder, and within MAX_IMAGE_BYTES, as for any image a reply names.
    """
    found: list[tuple[str, Path]] = []
    for match in EMBEDDED_IMAGE.finditer(text):
        token = urllib.parse.unquote((match.group(1) or match.group(2)).split("#")[0].split("?")[0])
        if token.startswith("//") or re.match(r"[a-z][a-z0-9+.-]*:", token, re.I) or not re.search(r"\.(?:png|jpe?g|gif|webp|svg)$", token, re.I):
            continue
        path = resolve_mention(token, [folder], "", (), MAX_IMAGE_BYTES)
        if path and all(path != known for _, known in found):
            found.append((token, path))
    return found


def doc_key(path: Path) -> str:
    """The id of the document at <path>: the same for every conversation that names it, and for a task folder's listing of it."""
    return hashlib.sha1(str(path).encode("utf-8")).hexdigest()[:10]


def shown_dir(path: Path) -> str:
    """The folder a document is in as the page shows it: under the home folder from ~/, else as it is."""
    home, parent = str(Path.home()), str(path.parent)
    if home == "/":
        return "~/" + path.parent.relative_to(home).as_posix() if Path(home) in path.parents else parent
    if parent == home:
        return "~/."
    return "~/" + parent[len(home) + 1:] if parent.startswith(home + "/") else parent


# Who wrote a turn's input, for the inputs whose named files open as documents. A wake-up's
# notice is the fleet's own record and folds away, and a session event has no author.
DOCUMENT_INPUTS = ("captain", "firstmate", "peer")


def attach_documents(sessions: list[dict], html: bool = False, images: bool = False) -> dict[str, dict]:
    """Give each exchange the ids of the documents its reply names (`documents`) and its message
    names (`input_documents`, for a message from you, Firstmate or another session); return
    the documents.

    Each markdown file is read once, as it is now on disk (the page says when it last changed).
    A short name can match a file the session's tool calls named in this turn or an earlier one.
    With <html>, the HTML files they name are listed too, in the order named, as documents of
    kind "html" with no text: the page shows one from the server (api.js), as the file is when
    opened. With <images>, so are the image files, as documents of kind "image" with no text, shown
    the same way. The hosted copy (sync.py) carries both in its own way.
    """
    documents: dict[str, dict] = {}
    shown: dict[str, list[tuple[str, Path]]] = {}  # markdown id -> the images its text shows, found once per document

    def add(path: Path, token: str, kind: str) -> str | None:
        key = doc_key(path)
        if key not in documents:
            try:
                stat = path.stat()
                # A file that does not answer (see bounded_read.py) is left out as one that cannot be read, not waited for.
                body = bounded_read.read_text(path) if not kind else None
            except OSError:
                return None
            documents[key] = {"id": key, "name": path.name, "path": str(path), "dir": shown_dir(path), "mention": token, "mtime": stat.st_mtime}
            if kind:
                documents[key].update(kind=kind, size=stat.st_size)
            else:
                documents[key]["text"] = body
                shown[key] = embedded_images(body, path.parent) if images else []
        return key

    def ids_for(text: str, cwd: str, touched: Touched) -> list[str]:
        prepared = cd_lines(text)
        found = [(start, token, path, "") for start, token, path in named_files(text, cwd, touched, prepared=prepared)]
        if html:
            found += [(start, token, path, "html") for start, token, path in named_html(text, cwd, touched, prepared)]
        if images:
            found += [(start, token, path, "image") for start, token, path in named_images(text, cwd, touched, prepared)]
        ids = []
        for _, token, path, kind in sorted(found, key=lambda item: item[0]):
            key = add(path, token, kind)
            if key is None or key in ids:
                continue
            ids.append(key)
            # A document's own pictures follow it, as if the reply had named them (a PRD's mock screens).
            for shown_token, shown_path in shown.get(key, ()):
                picture = add(shown_path, shown_token, "image")
                if picture is not None and picture not in ids:
                    ids.append(picture)
        return ids

    for session in sessions:
        touched = Touched()
        for exchange in session["exchanges"]:
            cwd = exchange.pop("cwd", "")
            touched.extend(exchange.pop("touched", []))
            if exchange.get("source") in DOCUMENT_INPUTS:
                # A doorbell names only an inbox; the messages it delivered are what was said.
                said = "\n\n".join([exchange.get("input") or ""] + list(exchange.get("delivered") or []))
                ids = ids_for(said, cwd, touched)
                if ids:
                    exchange["input_documents"] = ids
            ids = ids_for(exchange.get("reply") or "", cwd, touched)
            if ids:
                exchange["documents"] = ids
    return documents


# ------------------------------------------------- a leader's tasks (the Documents view's "By task" grouping)

# A leader is a conversation whose own working folder is a Firstmate home: the folder that holds the home's private `data/`, `state/`
# and `projects/`. A worker's copy of a project, or of Firstmate's code, has none of them (they are never committed), and a home's
# subfolder is not the home, so the test reads the working folder itself and never a session's name.
LEADER_FOLDERS = ("data", "state", "projects")
MAX_BACKLOG_BYTES = 2 * 1024 * 1024
MAX_TASK_FILES = 400  # one task's listed files, the shallowest first (the largest task folder on the owner's machine holds 328)
MAX_TASK_DEPTH = 10
TASK_SKIP = {"node_modules"}
# A backlog row: `- [ ] <id> - <title> (repo: x) (kind: scout) (since 2026-10-26)`, then notes indented below it.
BACKLOG_ROW = re.compile(r"^- \[([ xX])\] (\S+) - (.*)$")
ROW_TAG = re.compile(r"\s*\((?:repo|kind|since|done|reported|hold|hold-kind|hold-until|mode|yolo|until)\b[^()]*\)\s*$")
ROW_REPORT = re.compile(r"\s+data/\S+$")
TITLE_LIMIT = 200
TASK_STATES = {"in flight": "In flight", "queued": "Queued", "done": "Done"}


def leader_home(cwd: str) -> Path | None:
    """The Firstmate home a conversation's working folder is, or None (the conversation is not a leader's)."""
    if not cwd:
        return None
    try:
        home = Path(cwd).resolve()
        return home if all((home / name).is_dir() for name in LEADER_FOLDERS) else None
    except (OSError, RuntimeError):
        return None


def backlog_tasks(text: str, default: str = "") -> dict[str, dict]:
    """id -> { title, state } for each row of a backlog (or its archive) in the markdown format `tasks-axi` writes.

    The state is the section the row is in (In flight, Queued, Done), or Done for a checked row, or <default>. The title is the row's
    words without the trailing (repo: ...) (kind: ...) (since ...) tags and report path; the first row of an id wins.
    """
    tasks: dict[str, dict] = {}
    section = default
    for line in text.splitlines():
        if line.startswith("## "):
            heading = line[3:].strip().lower()
            section = TASK_STATES.get(heading, "Done" if heading.startswith("archived") else default)
            continue
        row = BACKLOG_ROW.match(line)
        if not row:
            continue
        title = row.group(3).strip()
        while True:
            trimmed = ROW_TAG.sub("", title)
            if trimmed == title:
                break
            title = trimmed
        title = ROW_REPORT.sub("", title).strip()
        if len(title) > TITLE_LIMIT:
            title = title[:TITLE_LIMIT - 1].rstrip() + "…"
        tasks.setdefault(row.group(2), {"title": title, "state": "Done" if row.group(1) in "xX" else section})
    return tasks


def read_small(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace") if path.stat().st_size <= MAX_BACKLOG_BYTES else ""
    except OSError:
        return ""


def leader_tasks(home: Path) -> dict[str, dict]:
    """The tasks the home's backlog knows, then those only its archive of finished work knows (the backlog keeps a few recent Done rows)."""
    tasks = backlog_tasks(read_small(home / "data" / "backlog.md"))
    for task, record in backlog_tasks(read_small(home / "data" / "done-archive.md"), "Done").items():
        if task not in tasks:  # only the archive remembers it: Firstmate's reply-mark command refuses a task that is not in the backlog, so the page must not offer it
            tasks[task] = {**record, "archived": True}
    return tasks


def leader_info(cwd: str) -> dict | None:
    """What a leader's conversation carries for the By task view: the home's folder as the page shows a document's (so a document's folder
    says which task it is in) and the tasks' titles and states. None for a conversation that is not a leader's. `board` names the Tasks board that owns the
    home when one does (the session the mark route files a turn's tag under; the turn menu is offered only with it)."""
    home = leader_home(cwd)
    if not home:
        return None
    info = {"dir": shown_dir(home / "data"), "tasks": leader_tasks(home)}
    board = task_tags.board_session(home)
    if board:
        info["board"] = board
    return info


def home_from_shown(shown: str) -> Path:
    return Path.home() / shown[2:] if shown.startswith("~/") else Path(shown)


def task_folders(home: Path) -> list[Path]:
    """The home's task folders: each folder directly in data/, never a hidden one and never a link (a link could lead anywhere)."""
    data = home / "data"
    try:
        names = sorted(os.listdir(data))
    except OSError:
        return []
    return [data / name for name in names if not name.startswith(".") and (data / name).is_dir() and not (data / name).is_symlink()]


def task_kind(name: str) -> tuple[str | None, int]:
    """(kind, byte limit) of a file a task folder lists by its name: ("", MAX_DOCUMENT_BYTES) for markdown, ("html", MAX_HTML_BYTES) for
    HTML, ("image", MAX_IMAGE_BYTES) for a picture, and (None, 0) for any other (a name's suffix as Path.suffix has it, lower-cased)."""
    dot = name.rfind(".")
    suffix = name[dot:].lower() if 0 < dot < len(name) - 1 else ""
    return ("", MAX_DOCUMENT_BYTES) if suffix == ".md" else ("html", MAX_HTML_BYTES) if suffix in (".html", ".htm") \
        else ("image", MAX_IMAGE_BYTES) if IMAGE_SUFFIX.fullmatch(suffix) else (None, 0)


def task_files(folder: Path) -> tuple[list[tuple[Path, str]], int]:
    """(file, kind) for the markdown, HTML and image files in a task folder, the shallowest first, with how many more there were than
    MAX_TASK_FILES. A file counts only as the same kinds, sizes and places a conversation's named file does, and only when it still
    lies inside the folder once links are followed (a link out of it is left out). Hidden files and folders are never read.

    One walk lists each folder once and asks the file system about a file only when its name is one a task folder lists: one lstat, and
    no more for a file that is not a link. A folder the walk goes into is not a link, so its real path is its parent's and its name, and a
    file's real path is its folder's and its name; only a link is followed the careful way (Path.resolve). The task folder's own real path
    and whether it lies under the home folder or a temp folder are worked out once, and a folder inside it is under one when its parent is.
    The file system is asked by path (os.scandir, os.lstat), never through a DirEntry's stat: the page build's recording (build_cache) sees the
    calls made by path, and what it did not see would let an edit in place of a file leave the list as it was."""
    roots = mention_roots()
    prefixes = [(str(root), str(root) if str(root).endswith(os.sep) else str(root) + os.sep) for root in roots]
    base = folder.resolve()
    found: list[tuple[int, str, Path, str]] = []
    stack = [(str(base), 0, False)]  # a folder's real path, its depth below the task folder, and whether it lies under a root already known
    while stack:
        top, depth, under = stack.pop()
        try:
            with os.scandir(top) as listing:
                entries = list(listing)
        except OSError:
            continue
        under = under or any(top == root or top.startswith(prefix) for root, prefix in prefixes)
        subfolders = []
        for entry in entries:
            name = entry.name
            if name.startswith("."):
                continue
            try:
                is_folder = entry.is_dir(follow_symlinks=False)
            except OSError:
                is_folder = False
            if is_folder:
                if depth < MAX_TASK_DEPTH and name not in TASK_SKIP:
                    subfolders.append(name)
                continue
            kind, limit = task_kind(name)
            if kind is None:
                continue
            path = top + os.sep + name
            try:
                info = os.lstat(path)
                if S_ISLNK(info.st_mode):  # a link: followed the careful way
                    real = Path(path).resolve()
                    if real.is_file() and real.is_relative_to(base) and any(real.is_relative_to(root) for root in roots) and real.stat().st_size <= limit:
                        found.append((depth, str(real), real, kind))
                elif under and S_ISREG(info.st_mode) and info.st_size <= limit:
                    found.append((depth, path, Path(path), kind))
            except (OSError, RuntimeError):
                continue
        stack.extend((top + os.sep + name, depth + 1, under) for name in sorted(subfolders, reverse=True))
    found.sort(key=lambda item: (item[0], item[1]))
    return [(path, kind) for _, _, path, kind in found[:MAX_TASK_FILES]], max(0, len(found) - MAX_TASK_FILES)


def attach_task_files(sessions: list[dict], documents: dict[str, dict]) -> None:
    """List, as documents, every file in the task folders of each leader's home (the local page only): the page's By task view shows
    the files a conversation never named beside the ones it did.

    A markdown file is listed without its text (`lazy`): a home's task folders hold megabytes of notes, and the page asks the server
    for the one it opens (md-open, api.js), as it does for an HTML file or a picture. A document some conversation names keeps the text
    it already has. A task folder cut at MAX_TASK_FILES says how many files it left out (`more`, on the task's record in the session).
    """
    homes: dict[str, dict[str, int]] = {}
    for session in sessions:
        leader = session.get("leader")
        if not leader:
            continue
        shown = leader["dir"]
        if shown not in homes:
            homes[shown] = more = {}
            for folder in task_folders(home_from_shown(shown)):
                files, left = task_files(folder)
                if left:
                    more[folder.name] = left
                for path, kind in files:
                    key = doc_key(path)
                    if key in documents:
                        continue
                    try:
                        stat = path.stat()
                    except OSError:
                        continue
                    documents[key] = {"id": key, "name": path.name, "path": str(path), "dir": shown_dir(path), "mention": "", "mtime": stat.st_mtime}
                    if kind:
                        documents[key].update(kind=kind, size=stat.st_size)
                    else:
                        documents[key]["lazy"] = True
        for task, left in homes[shown].items():
            leader["tasks"].setdefault(task, {})["more"] = left


# ----------------------------------------------- sessions continued after /clear

CLEAR_COMMAND = "<command-name>/clear</command-name>"
HEAD_RECORDS = 80

# Walking one chain looks at every log in every project folder, several times over, and a
# build walks one chain per listed session. So a build lists each folder and reads each
# log's head once, and again only after the folder or the log changes.
_LISTINGS: dict[Path, tuple[int, list[Path]]] = {}
_HEADS: dict[Path, tuple[tuple[int, int], list[dict]]] = {}
_BRIDGES: dict[tuple[Path, str], tuple[tuple[int, int], bool]] = {}


def file_version(path: Path) -> tuple[int, int] | None:
    try:
        stat = path.stat()
    except OSError:
        return None
    return stat.st_mtime_ns, stat.st_size


# Claude keeps its logs for the owner alone (0600 files in 0700 folders), and the reader's
# files carry the same text, so they get the same modes whatever the umask.
def private_folder(folder: Path) -> None:
    """Create <folder>, and any missing parent, readable by the owner alone."""
    if not folder.is_dir():
        private_folder(folder.parent)
        folder.mkdir(mode=0o700, exist_ok=True)
        os.chmod(folder, 0o700)


def private_open(path: Path, truncate: bool = True):
    """<path> opened for writing as a file only the owner can read, created so (never
    readable by others for a moment) and narrowed to that if it already existed."""
    private_folder(path.parent)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | (os.O_TRUNC if truncate else 0), 0o600)
    os.fchmod(fd, 0o600)
    return os.fdopen(fd, "w", encoding="utf-8")


def write_private(path: Path, text: str) -> None:
    with private_open(path) as handle:
        handle.write(text)
    count_write(path.stat().st_size, path)


def write_home_watch(folder: Path, files: list[str]) -> None:
    """Say, in <folder>/home-watch.json, which files of the Firstmate homes are due another build when written (supervision.Homes.watch_list):
    the server watches them as it watches the logs. Written only when it changes, and not at all while there has been none to name."""
    path = folder / HOME_WATCH
    if not files and not path.exists():
        return
    body = json.dumps({"version": 1, "files": files}, indent=1) + "\n"
    try:
        if path.read_text(encoding="utf-8") == body:
            return
    except OSError:
        pass
    partial = folder / f".{HOME_WATCH}.{os.getpid()}.partial"
    write_private(partial, body)
    os.replace(partial, path)


# What this process has written under out/ (the three writers below add to it), so a build can say how many bytes it wrote (S4a: "Bytes written per build",
# README "What a build writes"). Counted where the bytes go to disk, so a conversation's object, the index, the glance feed, the tool output and the page itself all count.
_WRITES = {"bytes": 0, "files": 0}
# ... and by what the bytes are, so a build that wrote a lot says where it went: the embedded page, the lite page's objects and the glance feed, the parsed-log cache (parsed/),
# the tool output (steps/) and everything else (the stamp, the lists of files, a Copilot pane list).
WRITE_KINDS = ("page", "live", "parsed", "tool output", "other")
_KIND_BYTES = {kind: 0 for kind in WRITE_KINDS}


def write_kind(path: Path | None) -> str:
    if path is None:
        return "other"
    parts, name = Path(path).parts, Path(path).name.lstrip(".")
    if "parsed" in parts:
        return "parsed"
    if STEP_OUTPUTS in parts:
        return "tool output"
    if LIVE_DIR in parts or name.startswith(GLANCE):
        return "live"
    if name.startswith("prototype.html"):
        return "page"
    return "other"


def count_write(size: int, path: Path | None = None) -> None:
    _WRITES["bytes"] += size
    _WRITES["files"] += 1
    _KIND_BYTES[write_kind(path)] += size


def writes_snapshot() -> tuple[int, int, tuple[int, ...]]:
    return _WRITES["bytes"], _WRITES["files"], tuple(_KIND_BYTES[kind] for kind in WRITE_KINDS)


def writes_line(since: tuple[int, int, tuple[int, ...]] = (0, 0, (0,) * len(WRITE_KINDS))) -> str:
    """The build log's line for what was written since `since` (a writes_snapshot()):
    `Bytes written: <n> in <k> files (embedded page <written|off>; page <n>, live <n>, parsed <n>, tool output <n>, other <n>)`.
    The server (api.js) reads this line into its own log, one for each rebuild."""
    size, files = _WRITES["bytes"] - since[0], _WRITES["files"] - since[1]
    kinds = ", ".join(f"{kind} {_KIND_BYTES[kind] - before}" for kind, before in zip(WRITE_KINDS, since[2]))
    return f"Bytes written: {size} in {files} file{'' if files == 1 else 's'} (embedded page {'written' if embedded_page_enabled() else 'off'}; {kinds})"


# The embedded page (out/prototype.html: every listed conversation in one page, 86 MB on the owner's data) is written by every build unless this is on (1, on, true or yes): S4a,
# for a reader whose pages are all the lite page (Conn's Reader view and the Watch columns, the phone, the browser through the server's alias, README "The live page at the old address").
# The lite page's files, the glance feed, the stamp and the files beside the page are written as ever; only the page is not, and neither is the work of filling its template.
EMBEDDED_PAGE_ENV = "CONN_READER_SKIP_EMBEDDED_PAGE"


def embedded_page_enabled() -> bool:
    return os.environ.get(EMBEDDED_PAGE_ENV, "").strip().lower() not in {"1", "on", "true", "yes"}


def make_private(folder: Path) -> None:
    """Narrow the reader's own <folder> (out/) and everything in it to the owner, for the
    files earlier builds wrote with the default modes."""
    for top, folders, files in os.walk(folder):
        for name, mode in ([(top, 0o700)] + [(os.path.join(top, f), 0o600) for f in files]):
            try:
                info = os.lstat(name)
                if not os.path.islink(name) and info.st_mode & 0o7777 != mode:
                    os.chmod(name, mode)
            except OSError:
                pass


# A rebuild reads every listed log, but between two rebuilds most logs have not changed.
# Each log's turns are kept parsed on disk, under the version of the log and of this file
# (its rules decide the turns), and a log is parsed again only once either changes.
PARSE_RULES = hashlib.sha256(Path(__file__).read_bytes() + Path(tool_steps.__file__).read_bytes() + Path(typed_lines.__file__).read_bytes()).hexdigest()[:16]
PARSED_KEEP_DAYS = 7  # a parsed log no build has used for this long is removed


def parsed_log(path: Path, cache: Path | None) -> dict:
    """A session's turns (session_exchanges), first timestamp and first working directory: parsed_file of its log, or, for a Claude session
    logged in several config folders whose copies went apart (joined_copies), the copies joined. Each call returns new objects, so a caller
    may change the turns it gets. A Claude log in a config folder also carries that "folder" (of several copies, the one of the copy that
    holds the latest reply, else of the copy read), which names the account (runs_on). It is taken here,
    with the logs, so that no list of logs is read where a conversation's inputs are recorded (build_cache.derive)."""
    if is_codex_log(path) or is_copilot_log(path):
        return parsed_file(path, cache)
    copies = log_copies(log_key(path))
    joined = len(copies) >= 2 and path in copies
    source = primary_log(path)
    log, source = joined_copies(source, copies, cache) if joined else (parsed_file(path, cache), source)
    if source.parent.parent.name == "projects":
        log["folder"] = shown_dir(source.parent.parent)
    return log


# A session logged in several config folders (an account switch: see pick_copy) is one conversation. A copy that is the start of another adds
# nothing, but two copies can each go on past what they share: the pane that ran under the old account kept running after the copy was made,
# and turns were typed in both. Each copy then holds turns the other lacks, and reading one (the store's copy, pick_copy) would hide the
# other's. The page reads them all: the turns they share once (Claude copies a record with its id, so a turn is known by its record id, `uid`),
# then each copy's own turns in the order they were written, with a divider each time the conversation goes on under another config folder.
COPY_DIVIDER = "account"  # the divider's kind (its source is "session", like a /clear's divider): the page draws it as a line, as both readers do


ACCOUNT_MAP = Path("~/.config/conn/claude-accounts.json")  # the owner's names for the config folders (setup/herdr/README.md, "Switching accounts")


def account_label(path: Path) -> str:
    """The account a Claude log ran under: its name in the owner's account map (the folder's `config_dir` there), else named by its config folder
    as the store names a session's scope (store/rstore/sources.py home_label): "default" for ~/.claude, "personal" for ~/.claude-personal."""
    folder = path.parent.parent.parent
    try:
        accounts = json.loads(ACCOUNT_MAP.expanduser().read_text(encoding="utf-8")).get("accounts") or {}
        for name, account in accounts.items():
            named = account.get("config_dir") if isinstance(account, dict) else None
            if isinstance(named, str) and Path(named).expanduser() == folder:
                return str(name)
    except (OSError, ValueError, AttributeError):
        pass
    if folder.name == ".claude":
        return "default"
    return folder.name[len(".claude"):].lstrip("-_.") if folder.name.startswith(".claude") else folder.name or "default"


def joined_copies(primary: Path, copies: list[Path], cache: Path | None) -> tuple[dict, Path]:
    """The turns of every copy of one session, joined (see above). <primary> is the copy the store reads: the turns the copies share are read
    from it, its turns come first among those written at the same moment, and its first timestamp and working directory are the session's.
    The model is the one of the latest reply in any copy; returned with the turns is the copy that holds that reply, <primary> on a tie."""
    base = parsed_file(primary, cache)
    others = [(copy, parsed_file(copy, cache)) for copy in copies if copy != primary]
    holder, newest = max([(primary, base), *others], key=lambda each: each[1].get("model_at") or float("-inf"))
    facts = {key: newest[key] for key in REPLY_FACTS if key in newest}
    for key in REPLY_FACTS:
        base.pop(key, None)
    base.update(facts)
    elsewhere = {exchange["uid"] for _, log in others for exchange in log["exchanges"] if exchange.get("uid")}
    # The primary's turns up to its first one no other copy holds are the shared part (a divider or a note among them goes with it).
    mine = base["exchanges"]
    split = next((i for i, exchange in enumerate(mine) if exchange.get("uid") and exchange["uid"] not in elsewhere), len(mine))
    shared = mine[:split]
    shown = {exchange["uid"] for exchange in mine if exchange.get("uid")}
    parts = [(primary, mine[split:])] if split < len(mine) else []
    for copy, log in others:
        own = []
        for exchange in log["exchanges"]:
            if exchange.get("uid") in shown:
                continue  # a turn the copies share (the part made before the switch), shown once
            if not own and not exchange.get("uid"):
                continue  # a divider or a note inside the shared part
            own.append(exchange)
        shown.update(exchange["uid"] for exchange in own if exchange.get("uid"))
        if own:
            parts.append((copy, own))
            if base["first_time"] is None or (log["first_time"] is not None and log["first_time"] < base["first_time"]):
                base["first_time"] = log["first_time"]
    if len(parts) < 2:
        if parts and parts[0][0] != primary:  # only another copy went on: its turns follow the shared part (no account changed in the page's eyes)
            base["exchanges"] = shared + parts[0][1]
        return base, holder
    # Each copy's own turns stay in their own order; between copies the turn written first goes first (a turn with no time keeps the time of the
    # turn before it in its copy), and on a tie the store's copy, then folder order. A divider opens each run of one copy's turns.
    queues = []
    for copy, exchanges in parts:
        at, keyed = float("-inf"), []
        for exchange in exchanges:
            at = exchange["at"] if exchange.get("at") is not None else at
            keyed.append((at, exchange))
        queues.append((copy, keyed))
    heads = [0] * len(queues)
    merged = list(shared)
    current = None
    while True:
        waiting = [rank for rank in range(len(queues)) if heads[rank] < len(queues[rank][1])]
        if not waiting:
            break
        rank = min(waiting, key=lambda rank: (queues[rank][1][heads[rank]][0], rank))
        copy = queues[rank][0]
        at, exchange = queues[rank][1][heads[rank]]
        heads[rank] += 1
        if copy != current:
            divider = new_exchange("session", COPY_DIVIDER, f"Continued under the {account_label(copy)} account", "", None)
            divider["at"] = exchange.get("at") if exchange.get("at") is not None else (at if at != float("-inf") else None)
            finish_exchange(divider)
            merged.append(divider)
            current = copy
        merged.append(exchange)
    base["exchanges"] = merged
    return base, holder


def parsed_cache_name(path: Path) -> str:
    """The file in the parse cache that holds <path>'s turns: the log's name, and for a copy outside the usual folder (an account switch keeps
    the name, see pick_copy) a short hash of its config folder too, so two copies of one session never push each other out."""
    if is_codex_log(path) or is_copilot_log(path):
        return f"{log_key(path)}.json"
    copies = log_copies(log_key(path))
    if len(copies) < 2 or path == copies[0]:
        return f"{log_key(path)}.json"
    return f"{log_key(path)}.{hashlib.sha1(str(path.parent.parent).encode()).hexdigest()[:8]}.json"


def model_id(value) -> str:
    """A model's id as a log names it, or "" for anything else: Claude Code writes "<synthetic>" on the replies it makes itself (an
    interrupt, an API error), which no model wrote."""
    return value[:120] if isinstance(value, str) and value and not value.startswith("<") else ""


def reply_model(record: dict, copilot: bool) -> str:
    """The model that wrote this record's reply, for a Claude or a Copilot log: "" for a record that is no reply of the session's own (a
    helper's reply names the helper's model, not the session's)."""
    if copilot:
        data = record.get("data")
        if record.get("type") != "assistant.message" or not isinstance(data, dict) or record.get("agentId") or data.get("parentToolCallId"):
            return ""
        return model_id(data.get("model"))
    if record.get("type") != "assistant" or record.get("isSidechain") or not isinstance(record.get("message"), dict):
        return ""
    return model_id(record["message"].get("model"))


def effort_name(value) -> str:
    """A reply's effort as a log names it ("high", "xhigh"), or "" for anything else."""
    return value[:16] if isinstance(value, str) else ""


def token_count(value) -> int:
    """A count of tokens from a log: a whole number above zero, else 0."""
    return value if type(value) is int and value > 0 else 0


def context_tokens(record: dict) -> int | None:
    """The tokens of context a Claude reply was made from: its input, cache read and cache creation. None for a reply that says none
    (an API error's line carries no real count)."""
    message = record.get("message")
    usage = message.get("usage") if isinstance(message, dict) else None
    if record.get("isApiErrorMessage") or not isinstance(usage, dict):
        return None
    return sum(token_count(usage.get(key)) for key in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")) or None


# What parsed_file says of the session's latest reply: joined_copies takes them all from the copy that holds it.
REPLY_FACTS = ("model", "model_at", "effort", "tokens", "window", "summaries")


def runs_on(log: dict) -> dict:
    """What a conversation runs on, as its newest log says (parsed_log; the message bar's chip, prototype/sessionchip.js): the model and
    effort of its latest reply, the tokens of context that reply was made from, for a Codex session the model's window, how many times the
    session summarised its own history, and for a Claude session the config folder its log is in. Folder names, model ids and counts
    only; a key is there only when the log says it."""
    said = {key: log[key] for key in ("folder", "model", "effort", "tokens", "window") if log.get(key)}
    if log.get("model") and "summaries" in log:
        said["summaries"] = log["summaries"]
    return said


def parsed_file(path: Path, cache: Path | None) -> dict:
    """One log file's turns (session_exchanges), first timestamp, first working directory and what its latest reply ran on (REPLY_FACTS).

    With <cache>, a folder, the result is read from <cache>/<parsed_cache_name> while the log and
    the rules are unchanged, and saved there after a parse. Each call returns new objects, so
    a caller may change the turns it gets.
    """
    version = file_version(path)
    saved = cache / parsed_cache_name(path) if cache else None
    if saved and version:
        try:
            entry = json.loads(saved.read_text(encoding="utf-8"))
            # A copy of a log in another folder has the same name, so the path must match too.
            if (entry.get("rules"), entry.get("path"), entry.get("version")) == (PARSE_RULES, str(path), list(version)):
                os.utime(saved)  # used by this build, so kept (see prune_parsed)
                return entry["log"]
        except (OSError, json.JSONDecodeError, AttributeError, KeyError):
            pass
    seen = {"first_time": None, "cwd": "", "model": ""}
    codex = is_codex_log(path)
    copilot = is_copilot_log(path)
    asked, asked_effort = "", ""  # what a Codex turn was started with: the reply's only once a reply is written
    boundaries = set()  # the ids of the Claude summaries counted: a record copied within a log is one summary
    if not copilot:
        seen.update(effort="", tokens=None, summaries=0)

    def records():
        nonlocal asked, asked_effort
        for record in iter_jsonl(path):
            if codex:
                payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
                if record.get("type") == "turn_context":
                    asked = model_id(payload.get("model")) or asked
                    asked_effort = effort_name(payload.get("effort"))
                elif record.get("type") == "response_item" and payload.get("type") == "message" and payload.get("role") == "assistant":
                    seen["model"], seen["effort"] = asked, asked_effort
                elif record.get("type") == "event_msg" and payload.get("type") == "token_count" and isinstance(payload.get("info"), dict):
                    last = payload["info"].get("last_token_usage")
                    seen["tokens"] = token_count(last.get("input_tokens")) if isinstance(last, dict) else None  # the input holds the cached part
                    seen["window"] = token_count(payload["info"].get("model_context_window"))
                elif record.get("type") == "compacted":
                    seen["summaries"] += 1
                    seen["tokens"] = None  # what the next reply is made from is not known yet
            elif not copilot and record.get("type") == "system" and record.get("subtype") == "compact_boundary" and not record.get("isSidechain"):
                uid = str(record.get("uuid") or record.get("timestamp"))
                if uid not in boundaries:
                    boundaries.add(uid)
                    seen["summaries"] += 1
                    seen["tokens"] = None
            else:
                model = reply_model(record, copilot)
                if model:
                    seen["model"] = model
                    seen["model_at"] = iso_to_epoch(record.get("timestamp")) or seen.get("model_at")
                    if not copilot:
                        seen["effort"] = effort_name(record.get("effort") or record.get("perTurnEffort"))
                        seen["tokens"] = context_tokens(record)
            if seen["first_time"] is None:
                seen["first_time"] = iso_to_epoch(record.get("timestamp"))
            if not seen["cwd"] and record.get("cwd"):
                seen["cwd"] = record["cwd"]
            if not seen["cwd"] and codex:
                payload = record.get("payload") or {}
                if isinstance(payload, dict) and isinstance(payload.get("cwd"), str):
                    seen["cwd"] = payload["cwd"]
            if not seen["cwd"] and copilot:
                context = (record.get("data") or {}).get("context")
                if isinstance(context, dict) and isinstance(context.get("cwd"), str):
                    seen["cwd"] = context["cwd"]
            yield record

    try:
        parser = copilot_session_exchanges if copilot else codex_session_exchanges if codex else session_exchanges
        log = {"exchanges": parser(records()), **seen}
    except OSError:
        log = {"exchanges": [], "first_time": None, "cwd": "", "model": ""}
    # The version was taken before the read: a log that grew meanwhile is parsed again next time.
    if saved and version:
        text = json.dumps({"rules": PARSE_RULES, "path": str(path), "version": list(version), "log": log}, ensure_ascii=False, separators=(",", ":"))
        partial = saved.with_name(f".{saved.name}.{os.getpid()}.partial")
        write_private(partial, text)
        os.replace(partial, saved)  # whole or not at all, even with two builds at once
        log = json.loads(text)["log"]  # as a saved parse reads back (lists, not tuples)
    return log


def prune_parsed(cache: Path, days: float = PARSED_KEEP_DAYS) -> None:
    """Remove the parsed logs no build has used for <days>, and partial files a crash left."""
    now = time.time()
    for pattern, age in (("*.json", days * 86400), (".*.partial", 3600)):
        for entry in cache.glob(pattern):
            try:
                if entry.stat().st_mtime < now - age:
                    entry.unlink()
            except OSError:
                pass


def listing(folder: Path, pattern: str) -> list[Path]:
    """The entries of <folder> matching <pattern>, listed again only once the folder changes."""
    try:
        stamp = folder.stat().st_mtime_ns
    except OSError:
        return []
    cached = _LISTINGS.get(folder / pattern)
    if cached and cached[0] == stamp:
        return cached[1]
    found = sorted(folder.glob(pattern))
    _LISTINGS[folder / pattern] = (stamp, found)
    return found


def logs_in(folder: Path) -> list[Path]:
    return listing(folder, "*.jsonl")


def all_logs() -> list[Path]:
    """Every session log, in every project folder."""
    return log_index()[0]


# A build walks the chains of every listed session, asking for every log thousands of times
# within a few seconds; even unchanged, listing the folders again each time took seconds.
LOG_LIST_REUSE = 1.0  # seconds a list of every log is reused for
_LOG_INDEX: dict[tuple[Path, ...], tuple[float, list[Path], dict[str, Path], dict[Path, float], dict[Path, tuple[int, int]], tuple]] = {}


def log_index() -> tuple[list[Path], dict[str, Path], dict[Path, float]]:
    """Every session log, each by its session id (of several copies, the one pick_copy names), and
    each one's last write."""
    roots = tuple(project_roots())
    cached = _LOG_INDEX.get(roots)
    if cached and time.monotonic() - cached[0] < LOG_LIST_REUSE:
        return cached[5]  # the tuple kept with the list: a build asks a hundred thousand times, and slicing a new one each time cost a quarter second
    logs = [log for root in roots for folder in listing(root, "*") for log in logs_in(folder)]
    copies: dict[str, list[Path]] = {}
    written: dict[Path, float] = {}
    versions: dict[Path, tuple[int, int]] = {}
    for log in logs:
        copies.setdefault(log.stem, []).append(log)
        try:
            stat = log.stat()
        except OSError:
            continue
        written[log] = stat.st_mtime
        versions[log] = (stat.st_mtime_ns, stat.st_size)
    by_id = {stem: found[0] if len(found) == 1 else pick_copy(found, versions) for stem, found in copies.items()}
    _LOG_INDEX[roots] = cached = (time.monotonic(), logs, by_id, written, versions, (logs, by_id, written), copies)
    return cached[5]


# One session logged in several Claude config folders: an account switch (setup/herdr/claude-account-switch.py) copies a session's log, under
# the same id and project folder, into another account's folder, and the session goes on there. The store (store/rstore/copies.py) reads such
# copies as one session, and the page, the server (api.js) and the organizer pick the log it reads, by the same rule (claude-homes.js
# pickClaudeLog is this rule in JavaScript):
#   - of two files where one is the start of the other (the store's test: the first 4,096 bytes and the 256 bytes before the shorter one's end
#     are the same), the longer holds the session; when they are the same length, the one written last;
#   - two files that differ inside the shorter one's length diverged (the old pane kept writing after the copy was made): the one written last;
#   - an empty file never takes a session from one that holds something, and on a tie the earlier folder (~/.claude first) keeps it.
COPY_HEAD_BYTES = 4096  # store/rstore/fingerprint.py HEAD_BYTES
COPY_TAIL_BYTES = 256  # store/rstore/fingerprint.py TAIL_BYTES
_PICKED: dict[tuple, Path] = {}


def read_window(path: Path, start: int, length: int) -> bytes | None:
    try:
        with path.open("rb") as handle:
            handle.seek(start)
            return handle.read(length)
    except OSError:
        return None


def same_start(first: Path, second: Path, length: int) -> bool:
    """Whether the first <length> bytes of two logs read the same, as far as the store looks (store/rstore/fingerprint.py same_start)."""
    if length <= 0:
        return False
    head = min(COPY_HEAD_BYTES, length)
    tail = max(0, length - COPY_TAIL_BYTES)
    windows = [(read_window(path, 0, head), read_window(path, tail, length - tail)) for path in (first, second)]
    return None not in windows[0] and windows[0] == windows[1]


def pick_copy(paths: list[Path], versions: dict[Path, tuple[int, int]] | None = None) -> Path:
    """Of the logs of one session id (in folder order), the one the store reads: see the rule above."""
    versions = versions or {}
    known = [(path, versions.get(path) or file_version(path) or (0, 0)) for path in paths]
    key = tuple((str(path), version) for path, version in known)
    if key in _PICKED:
        return _PICKED[key]
    best, (best_mtime, best_size) = known[0]
    for path, (mtime, size) in known[1:]:
        if size <= 0:
            continue
        if best_size <= 0:
            better = True
        elif same_start(best, path, min(size, best_size)):
            better = size > best_size or (size == best_size and mtime > best_mtime)
        else:
            better = mtime > best_mtime
        if better:
            best, best_mtime, best_size = path, mtime, size
    if len(_PICKED) > 4096:
        _PICKED.clear()
    _PICKED[key] = best
    return best


def log_copies(session: str) -> list[Path]:
    """Every log of a Claude session id, one per config folder that holds a copy, in folder order (~/.claude first)."""
    log_index()
    return list(_LOG_INDEX[tuple(project_roots())][6].get(session, []))


def read_files(path: Path) -> list[Path]:
    """The files parsed_log reads for <path>'s session: every copy of a Claude log (joined_copies), else <path> alone. A cache of a
    session's turns is fresh while all of them are."""
    if is_codex_log(path) or is_copilot_log(path):
        return [path]
    copies = log_copies(log_key(path))
    return copies if len(copies) > 1 and path in copies else [path]


def primary_log(path: Path) -> Path:
    """The log of <path>'s session the page reads (find_session_file): <path> itself unless it is a copy another config folder's log holds more of,
    or one written before it. A log found by a folder listing or a time (a chain's neighbour, a home's own sessions) is the session's, not a copy's."""
    if is_codex_log(path) or is_copilot_log(path):
        return path
    return log_index()[1].get(path.stem) or path


def listed_version(path: Path) -> tuple[int, int] | None:
    """A log's (modification time, size) as the list of every log found it, while that list is reused: what the caches of a
    log's head, tail and link are checked against, once for every candidate of every chain."""
    log_index()
    known = _LOG_INDEX[tuple(project_roots())][4].get(path)
    return known if known is not None else file_version(path)


def log_mtime(path: Path) -> float | None:
    """When a log was last written, from the list of every log while it is reused."""
    known = log_index()[2].get(path)
    if known is not None:
        return known
    try:
        return path.stat().st_mtime
    except OSError:
        return None


# Every log by the time it was written, to find the few written near a moment (a /clear) without asking all of them.
_TIMELINE: dict[str, object] = {"written": None, "times": [], "logs": []}


def log_timeline() -> tuple[list[float], list[tuple[int, Path]]]:
    """The times logs were last written, ascending, and beside each (its place in the list of every log, the log)."""
    logs, _, written = log_index()
    if _TIMELINE["written"] is not written:
        places = {log: place for place, log in enumerate(logs)}
        ordered = sorted((written[log], places[log], log) for log in written if log in places)
        _TIMELINE.update(written=written, times=[at for at, _, _ in ordered], logs=[(place, log) for _, place, log in ordered])
    return _TIMELINE["times"], _TIMELINE["logs"]


# The logs that began with /clear, by the time of that clear: a chain asks which of them a clear left behind, and only the few
# whose clear came near a write of the chain's last log can be it, so they are found by time instead of asking every log written since.
_CLEARS: dict[str, object] = {"written": None, "times": [], "logs": []}


def clear_timeline() -> tuple[list[float], list[Path]]:
    """The times logs began with /clear, ascending, and beside each the log (every log in the list of every log)."""
    logs, _, written = log_index()
    if _CLEARS["written"] is not written:
        cleared = [(at, log) for log in logs if (at := head_cleared_at(log)) is not None]
        cleared.sort(key=lambda item: item[0])
        _CLEARS.update(written=written, times=[at for at, _ in cleared], logs=[log for _, log in cleared])
    return _CLEARS["times"], _CLEARS["logs"]


TAIL_BYTES = 256 * 1024
_TAILS: dict[Path, tuple[tuple[int, int], float | None]] = {}


def last_record_time(path: Path) -> float | None:
    """When the log's newest dated record was written, from the end of the file.

    A log is appended to long after its last turn: the records that carry the session's remote-control link, cost
    and monitors have no time and come when the process is touched again (a Herdr restart rewrites every one).
    Its modification time then names that late write, not the turn that ended the session.
    """
    version = listed_version(path)
    cached = _TAILS.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    found = None
    try:
        with path.open("rb") as handle:
            size = handle.seek(0, os.SEEK_END)
            handle.seek(max(0, size - TAIL_BYTES))
            lines = handle.read().splitlines()
        for line in reversed(lines):  # the first line may be cut: it fails to parse and is skipped
            try:
                record = json.loads(line)
            except ValueError:
                continue
            at = iso_to_epoch(record.get("timestamp")) if isinstance(record, dict) and isinstance(record.get("timestamp"), str) else None
            if at is not None:
                found = at
                break
    except OSError:
        pass
    if version:
        _TAILS[path] = (version, found)
    return found


def written_at(path: Path) -> list[float]:
    """The times a log can be said to have been last written: its modification time, and when its last dated record is."""
    return [at for at in dict.fromkeys((log_mtime(path), last_record_time(path))) if at is not None]


def head_records(path: Path, limit: int = HEAD_RECORDS) -> list[dict]:
    """The first parseable records of a log, without reading the whole file, cut down to
    what cleared_at, bridge_id and first_time read (see head_fields)."""
    version = listed_version(path) if limit == HEAD_RECORDS else None
    cached = _HEADS.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    records = read_head(path, limit)
    if version:
        _HEADS[path] = (version, records)
    return records


def read_head(path: Path, limit: int) -> list[dict]:
    records = []
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for line in handle:
                try:
                    value = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if isinstance(value, dict):
                    records.append(head_fields(value))
                if len(records) >= limit:
                    break
    except OSError:
        pass
    return records


def head_fields(record: dict) -> dict:
    """A record without its bulk (tool output, replies, snapshots). A build keeps the head of
    every log in every project folder, which held whole would take hundreds of megabytes."""
    kept = {key: record[key] for key in ("type", "timestamp", "isMeta", "bridgeSessionId") if key in record}
    if record.get("type") == "user":
        content = (record.get("message") or {}).get("content")
        if isinstance(content, list):
            content = [{"type": "tool_result"} if isinstance(block, dict) and block.get("type") == "tool_result" else block
                       for block in content if not isinstance(block, dict) or block.get("type") in ("text", "tool_result")]
        kept["message"] = {"content": content}
    return kept


def cleared_at(records: list[dict]) -> float | None:
    """When the session began with /clear, else None.

    /clear starts a new session log in the same folder; its first prompt is the
    /clear command (after a hook or caveat note). Any other first prompt means a
    fresh session.
    """
    for record in records[:HEAD_RECORDS]:
        if record.get("type") != "user" or is_tool_result(record):
            continue
        text = block_text((record.get("message") or {}).get("content")).strip()
        if CLEAR_COMMAND in text:
            return iso_to_epoch(record.get("timestamp"))
        if text and not record.get("isMeta") and not text.startswith("<local-command"):
            return None
    return None


_CLEARED: dict[Path, tuple[tuple[int, int], float | None]] = {}


def head_cleared_at(path: Path) -> float | None:
    """cleared_at of a log's head, kept while the log is as the list of every log found it (a chain asks of every log written since)."""
    version = listed_version(path)
    cached = _CLEARED.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    at = cleared_at(head_records(path))
    if version:
        _CLEARED[path] = (version, at)
    return at


def bridge_id(records: list[dict]) -> str:
    """The remote-control link a log names first, or "". A /clear keeps the process's link."""
    for record in records:
        if record.get("type") == "bridge-session" and record.get("bridgeSessionId"):
            return record["bridgeSessionId"]
    return ""


def names_bridge(path: Path, bridge: str) -> bool:
    """Whether a log's own bridge-session records name this remote-control link. A turn that
    merely quotes the id (a search, a tool result) does not count."""
    version = listed_version(path)
    cached = _BRIDGES.get((path, bridge))
    if version and cached and cached[0] == version:
        return cached[1]
    found = reads_bridge(path, bridge)
    if version:
        _BRIDGES[(path, bridge)] = (version, found)
    return found


def reads_bridge(path: Path, bridge: str) -> bool:
    needle = f'"{bridge}"'
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if needle not in line:
                    continue
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if isinstance(record, dict) and record.get("type") == "bridge-session" and record.get("bridgeSessionId") == bridge:
                    return True
    except OSError:
        pass
    return False


LATE_LINK_WINDOW = 86400  # a log that names the clear's link ended up to this long before it, as people clear when they return


def late_linked(path: Path, clear_time: float, bridge: str) -> Path | None:
    """The log naming <bridge> whose last dated record is nearest before <clear_time>, within LATE_LINK_WINDOW.

    Only the process that wrote the link writes it, so the log it named last before the clear is the one the clear left.
    That log's modification time is no guide when later records without a time touched it (see last_record_time), nor is
    the two minutes cleared_from allows: the clear may come long after the last turn.
    """
    found = []
    written = log_index()[2]
    # The logs written since the window began, by time (a clear that early has no log to be found before it, and the list is then the whole index).
    floor = clear_time - LATE_LINK_WINDOW
    if floor > 0:
        times, logs = log_timeline()
        candidates = (log for _, log in logs[bisect.bisect_left(times, floor):])
    else:
        candidates = all_logs()
    for other in candidates:
        if other == path or (written.get(other) or 0) < floor:
            continue
        at = last_record_time(other)
        if at is not None and -30 <= clear_time - at <= LATE_LINK_WINDOW:
            found.append((abs(clear_time - at), other))
    return next((other for _, other in sorted(found) if names_bridge(other, bridge)), None)


def cleared_from(path: Path, clear_time: float) -> Path | None:
    """cleared_from_log, once for each log and clear inside chains_frozen: every chain asks it of the same few clears (a Herdr restart
    writes to many logs at once, so many chains have the same logs written near their last), and a rebuild asked it a thousand times."""
    if _FROZEN is None:
        return cleared_from_log(path, clear_time)
    key = (path, clear_time)
    if key not in _FROZEN_CLEARED:
        _FROZEN_CLEARED[key] = cleared_from_log(path, clear_time)
    return _FROZEN_CLEARED[key]


def cleared_from_log(path: Path, clear_time: float) -> Path | None:
    """The log a /clear at <clear_time> left behind, last written by the clear itself, so
    within two minutes before it (nearest wins).

    It is the log that names the same remote-control link, in any project folder: a session
    resumed from another directory keeps its old folder, but its /clear starts the new log
    under the current one. Only that process writes the link, so its old log may also get
    its last records up to 30 seconds after the clear. Without a link to match, it is the
    nearest log in the same folder, written at most 5 seconds after the clear, unless the pane's own log is known
    (pane_cleared_from). A linked log's last dated record counts too, when later records without a time moved its
    modification time past the clear.
    """
    def nearest(candidates, late, keep=lambda other: True):
        best = None
        for other in candidates:
            if other == path:
                continue
            at = log_mtime(other)
            if at is None:
                continue
            gap = clear_time - at
            if -late <= gap <= 120 and (best is None or abs(gap) < best[0]) and keep(other):
                best = (abs(gap), other)
        return best[1] if best else None

    def nearest_anywhere(late, keep):
        # The same choice over every log, from the logs written in the window alone (nearest first, the earlier in the list on a tie).
        times, logs = log_timeline()
        low, high = bisect.bisect_left(times, clear_time - 120 - 1e-3), bisect.bisect_right(times, clear_time + late + 1e-3)
        near = sorted((abs(clear_time - times[i]), logs[i][0], logs[i][1]) for i in range(low, high) if -late <= clear_time - times[i] <= 120)
        for _, _, other in near:
            if other != path and keep(other):
                return other
        return None

    bridge = bridge_id(head_records(path))
    names = lambda other: names_bridge(other, bridge)
    linked = nearest_anywhere(30, names) if bridge else None
    # A linked log whose process was touched again long after the clear (see last_record_time) still ended with the clear.
    # It is asked before the nearest log in the folder, which may be another session's that merely ended nearby.
    linked = linked or (late_linked(path, clear_time, bridge) if bridge else None)
    return linked or pane_cleared_from(path, clear_time) or nearest(logs_in(path.parent), 5)


_LAST_CHAINS: dict[tuple[Path, int], list[Path]] = {}  # the chains the last whole rebuild in this process worked out, for a quick one
_FROZEN: dict[tuple[Path, int], list[Path]] | None = None
_FROZEN_PANES: list = []  # inside chains_frozen: what Herdr said the first time it was asked (see herdr_inventory)
_FROZEN_CLEARED: dict[tuple[Path, float], Path | None] = {}  # inside chains_frozen: the log each clear left (see cleared_from)
_FROZEN_PARKED: list = []  # inside chains_frozen: what the running Claude processes said of parked sessions the first time (see parked_records)


@contextlib.contextmanager
def chains_frozen(quick: bool = False):
    """Within the block, each log's chain is worked out once, and Herdr is asked once. A rebuild asks for the same chains several
    times (which panes closed, which session is newest, the page, the answer sheet), each of which must see the same sessions, and
    each of which took about as long as the whole rest of the build; it asked Herdr the same three times (nine commands), and a pane
    that changed between two of them made the page and the sheet disagree.

    A quick block starts from the chains the last whole one in this process worked out (a tab that has just opened changes none of
    them) and works out only what it lacks; what it finds is not kept for the next, so the next whole rebuild walks every chain again."""
    global _FROZEN, _LAST_CHAINS
    outer = _FROZEN
    _FROZEN = {} if outer is None else outer
    if outer is None:
        _FROZEN_PANES.clear()
        _FROZEN_CLEARED.clear()
        _FROZEN_HANDOFFS.clear()
        _FROZEN_PARKED.clear()
        if quick:
            _FROZEN.update(_LAST_CHAINS)
    try:
        yield
    finally:
        if outer is None:
            if not quick:
                _LAST_CHAINS = dict(_FROZEN)
            _FROZEN_PANES.clear()
            _FROZEN_CLEARED.clear()
            _FROZEN_HANDOFFS.clear()
            _FROZEN_PARKED.clear()
        _FROZEN = outer


def session_chain(path: Path, limit: int = 20) -> list[Path]:
    """The sessions one Claude Code pane ran across /clear, or across Claude restarted in the
    same pane (soon after, or from a handoff file the earlier session wrote), oldest first except that a resumed live session ends it (resumed_tail), including <path>."""
    if is_codex_log(path) or is_copilot_log(path):
        return [path]
    if _FROZEN is not None:
        if (path, limit) not in _FROZEN:
            _FROZEN[(path, limit)] = chain_of(path, limit)
        return list(_FROZEN[(path, limit)])
    return chain_of(path, limit)


def chain_of(path: Path, limit: int) -> list[Path]:
    # A neighbour found by a time or a folder may be a copy of its session's log in another config folder (an account switch): the chain
    # holds the session's own log (primary_log), so one session is never two members, and the copy the page reads is the one shown.
    chain = [primary_log(path)]
    while len(chain) < limit:
        at = head_cleared_at(chain[0])
        before = cleared_from(chain[0], at) if at else (restarted_from(chain[0]) or parked_from(chain[0]))
        before = primary_log(before) if before else None
        if not before or before in chain:
            break
        chain.insert(0, before)
    while len(chain) < limit:
        after = cleared_into(chain) or restarted_into(chain)
        after = primary_log(after) if after else None
        if not after or after in chain:
            break
        chain.append(after)
    chain = resumed_tail(chain)
    # A conversation Claude moved into a background session goes on there however long the pane's chain already is (a long-lived pane's
    # chain is full before it reaches its newest session), so the moves are followed past the limit, and the oldest sessions give way.
    while (after := parked_into(chain)) is not None:
        chain.append(after)
    del chain[: max(0, len(chain) - limit)]
    return chain


# Every pane a session was seen in (the pane-label cache), set by remember_panes.
_PANE_HISTORY: dict[str, dict] = {}
# The sessions Herdr names a live pane for now, set by remember_panes (a pane's entry in _PANE_HISTORY may be of a pane that has closed).
_LIVE_PANES: set[str] = set()
def same_life(entry: dict, life: str | None) -> bool:
    """Whether a pane entry belongs to the Herdr session life <life>; unknown on either side
    (an entry cached before lives were recorded, a folder that cannot be read) counts as the same."""
    return not entry.get("life") or not life or entry["life"] == life


RESTART_WINDOW = 600  # seconds from the old session's last write to the new one's first


def same_pane(a: dict, b: dict) -> bool:
    if a.get("herdr") != b.get("herdr") or not same_life(a, b.get("life")):
        return False
    if a.get("pane") and b.get("pane"):
        return a["pane"] == b["pane"]
    return bool(a.get("label")) and a.get("label") == b.get("label")  # entries cached before panes were


def restarted(before: Path, after: Path) -> bool:
    """Whether <after> is Claude started afresh in the pane <before> ran in, right after it."""
    a, b = _PANE_HISTORY.get(before.stem), _PANE_HISTORY.get(after.stem)
    if not a or not b or before == after or not same_pane(a, b):
        return False
    head = head_records(after)
    start = first_time(head)
    ended = written_at(before)
    return cleared_at(head) is None and start is not None and any(-30 <= start - when <= RESTART_WINDOW for when in ended)


def pane_neighbours(path: Path) -> list[Path]:
    """Logs of the other sessions seen in the same pane as <path>."""
    mine = _PANE_HISTORY.get(path.stem)
    if not mine:
        return []
    found = (find_session_file(sid) for sid, entry in _PANE_HISTORY.items() if sid != path.stem and same_pane(mine, entry))
    return [log for log in found if log and not is_copilot_log(log)]  # a Copilot session never joins a Claude chain


def pane_cleared_from(path: Path, clear_time: float) -> Path | None:
    """The log the same Herdr pane ran before a /clear at <clear_time>: of the pane's other logs, the one whose last dated
    record is nearest before the clear, within LATE_LINK_WINDOW, and which was written at the clear or after it.

    Exiting Claude after a /clear (the way to resume the new session) writes records without a time into the old log well past
    the clear, and a session cleared and resumed has no link to name it, so neither the 5 seconds a log of the folder may be
    written after the clear nor a link finds the log. Which pane ran it does, and its last dated record says which of the
    pane's logs the clear came after. A log last written long before the clear is not the one the clear left.
    """
    found = []
    for other in pane_neighbours(path):
        at = last_record_time(other)
        written = log_mtime(other)
        if at is not None and written is not None and -30 <= clear_time - at <= LATE_LINK_WINDOW and written >= clear_time - 30:
            found.append((abs(clear_time - at), other.parts, other))
    return min(found)[2] if found else None


def resumed_tail(chain: list[Path]) -> list[Path]:
    """The chain with its live session last, when the pane runs one that is not its newest log.

    /clear leaves a log behind that no process runs, and Claude started again on the session from before the clear (`claude --resume`)
    goes on in that session's own log, which began earlier: by start time the empty log is the pane's newest, no pane runs it, and the page
    could not send. The pane's live session is the one a running interactive process holds (process_moves) that Herdr names for a live
    pane (_LIVE_PANES) of the same pane as the last log; when it is an earlier link of the chain, it becomes the last, and the log it
    left behind goes before it. Nothing moves while a process holds the last log (the pane's own session), without both proofs, or for a
    session that ran in another pane than the one recorded for the last log. A last log with no recorded pane contradicts neither proof:
    a rebuild may not have read Herdr while the pane ran it (/clear, then a quick quit and resume)."""
    if len(chain) < 2 or is_codex_log(chain[-1]) or is_copilot_log(chain[-1]):
        return chain
    held = process_moves()[1]
    mine = _PANE_HISTORY.get(log_key(chain[-1]))
    if log_key(chain[-1]) in held:
        return chain
    for member in reversed(chain[:-1]):
        key = log_key(member)
        entry = _PANE_HISTORY.get(key)
        if key in held and key in _LIVE_PANES and entry and (not mine or same_pane(entry, mine)):
            return [other for other in chain if other != member] + [member]
    return chain


def restarted_from(path: Path) -> Path | None:
    """The pane's session this one is Claude started again after: within RESTART_WINDOW of its last write, else the one whose handoff
    file this one started from (handoff_from), which may be any time after."""
    return next((other for other in pane_neighbours(path) if restarted(other, path)), None) or handoff_from(path)


def restarted_into(chain: list[Path]) -> Path | None:
    neighbours = pane_neighbours(chain[-1])
    return next((other for other in neighbours if other not in chain and restarted(chain[-1], other)), None) or handed_into(chain, neighbours)


# ------------------------------------------------------ a conversation Claude moved into a background session

# Claude Code can park an interactive session: the conversation goes on in a background session (a process of its own, started with
# --fork-session from the parked session's log), while the interactive process stays in its Herdr pane, still named for the parked session.
# Herdr is told nothing, so the pane keeps naming the parked session and the new one runs in no pane. Claude writes the move down itself:
#   - the parked session's log ends with {"type": "continued-in", "continuedInSessionId": <the background session>};
#   - the parked process's record (<config folder>/sessions/<pid>.json) names "parkedJobId": <job>;
#   - the background process's record names "kind": "bg", "jobId": <job> and its own "sessionId".
# The reader goes by those, never by a time: the log's own record (it stays after the processes end) or the two process records that name
# each other (both processes running). The background session's log starts with a copy of the parked log from its last compaction on, with
# the same record ids, so a turn of that copy is shown once, in the parked session's part of the page (chain_exchanges).
CONTINUED_IN = "continued-in"
_CONTINUED: dict[Path, tuple[tuple[int, int], str | None]] = {}


def continued_in(path: Path) -> str | None:
    """The session <path>'s conversation moved into, by the `continued-in` record Claude wrote near the end of its log, else None.
    Read from the end of the file, kept while the log is as the list of every log found it."""
    version = listed_version(path)
    cached = _CONTINUED.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    found = None
    try:
        with path.open("rb") as handle:
            size = handle.seek(0, os.SEEK_END)
            handle.seek(max(0, size - TAIL_BYTES))
            lines = handle.read().splitlines()
        for line in reversed(lines):  # the first line may be cut: it fails to parse and is skipped
            if CONTINUED_IN.encode() not in line:
                continue
            try:
                record = json.loads(line)
            except ValueError:
                continue
            # A copy of the record in another session's log (a fork of a fork) names that log's own session, not this one's.
            if not isinstance(record, dict) or record.get("type") != CONTINUED_IN or record.get("sessionId", log_key(path)) != log_key(path):
                continue
            target = record.get("continuedInSessionId")
            if isinstance(target, str) and SESSION_ID_RE.match(target):
                found = target
                break
    except OSError:
        pass
    if version:
        _CONTINUED[path] = (version, found)
    return found


def process_moves() -> tuple[dict[str, str], set[str]]:
    """What the Claude processes that run now say of parked sessions: ({parked session id: the background session it moved into},
    the sessions an interactive process holds in the foreground).

    A move is a parked process (it names "parkedJobId") and a background process (kind "bg", "jobId", "sessionId") that name the same job.
    Both must run: a record whose process is gone says nothing (as running_claude_sessions reads them). A job two background processes
    claim, or a parked session two jobs claim, is left out: nothing is guessed. A session is in the foreground when an interactive process
    that has not parked it holds it (the pane's Claude was started on it again after the move, as Herdr does with the session it
    remembers): its own log is the conversation then."""
    if _FROZEN is not None and _FROZEN_PARKED:
        return _FROZEN_PARKED[0]
    parked: dict[str, set[str]] = {}
    background: dict[str, set[str]] = {}
    foreground: set[str] = set()
    for folder in claude_session_dirs():
        for record in sorted(folder.glob("*.json")):
            try:
                data = json.loads(record.read_text(encoding="utf-8"))
                pid, session = int(data["pid"]), str(data["sessionId"])
                os.kill(pid, 0)
            except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError):
                continue
            if not SESSION_ID_RE.match(session):
                continue
            job = data.get("parkedJobId")
            if isinstance(job, str) and job:
                parked.setdefault(job, set()).add(session)
            elif data.get("kind") == "interactive":
                foreground.add(session)
            if data.get("kind") == "bg" and isinstance(data.get("jobId"), str) and data["jobId"]:
                background.setdefault(data["jobId"], set()).add(session)
    moves: dict[str, set[str]] = {}
    for job, parked_ids in parked.items():
        if len(parked_ids) == 1 and len(background.get(job, ())) == 1:
            moves.setdefault(next(iter(parked_ids)), set()).update(background[job])
    found = ({session: next(iter(targets)) for session, targets in moves.items() if len(targets) == 1}, foreground)
    if _FROZEN is not None:
        _FROZEN_PARKED[:] = [found]
    return found


def parked_records() -> dict[str, str]:
    """{parked session id: the background session it moved into}, by the two process records (see process_moves)."""
    return process_moves()[0]


def parked_into(chain: list[Path]) -> Path | None:
    """The background session the chain's last session moved into: named by the `continued-in` record in its log, or by the two process
    records (parked_records) while both processes run. Two different answers join neither, and nothing joins while an interactive process
    holds the last session in the foreground again: that session's own log is the conversation then, and a move it once made is behind it."""
    last = chain[-1]
    if is_codex_log(last) or is_copilot_log(last) or log_key(last) in process_moves()[1]:
        return None
    named, running = continued_in(last), parked_records().get(log_key(last))
    if named and running and named != running:
        return None
    target = find_session_file(named or running) if (named or running) else None
    return target if target and target not in chain and not is_codex_log(target) and not is_copilot_log(target) else None


def parked_from(path: Path) -> Path | None:
    """The session whose conversation moved into <path>, by the two process records (parked_records) while both processes run. A parked log
    that names another session in its `continued-in` record is not it."""
    key = log_key(path)
    parent = next((parked for parked, background in parked_records().items() if background == key), None)
    before = find_session_file(parent) if parent else None
    if not before or before == path or is_codex_log(before) or is_copilot_log(before) or continued_in(before) not in (None, key):
        return None
    return before


# ------------------------------------------------------ Claude started in a pane from a handoff file

# A handoff is the file one session writes for the next to start from (the handoff skill: <home>/data/handoffs/<date>-<topic>-r<N>.md; a
# rollover's pointer document lives in the same folder). A person may start that next session minutes or days later, under another Claude
# account (another config folder), and RESTART_WINDOW says nothing of it. What ties the two is the file: the session before wrote it, and
# the new one began with it: its path typed (or read in its first turn), or its text pasted in. Same pane, and the file written before the
# new session began; and only a handoff, since sessions of a pane on one project write and read the same code and notes all the time.
HANDOFF_SUFFIXES = (".md", ".markdown", ".txt")
HANDOFF_WRITERS = ("Write", "Edit", "MultiEdit")  # the tools whose file_path a session wrote
OPENING_RECORDS = 300  # records read to see how a session began
PASTE_LEAST = 300  # characters a prompt has at least to be a pasted handoff
PASTE_KEY = 400  # characters of a handoff that was written whole (spaces collapsed) that a paste must hold, whole
HANDOFF_LOOK = 12  # the pane's earlier sessions looked in, the nearest to the new one first
HANDOFF_WORD = re.compile(r"handoff", re.I)
NAMED_PATH = re.compile(r"(?<![\w.~/:-])(~?/[^\s\"'`<>()\[\]{}|*?,;]+)")

_OPENINGS: dict[Path, tuple[tuple[int, int], dict]] = {}
_HANDOFFS: dict[Path, tuple[tuple[int, int], dict[str, tuple[float, str]]]] = {}
_FROZEN_HANDOFFS: dict[Path, Path | None] = {}  # inside chains_frozen: the log each session started from (see handoff_from)


def is_handoff_file(target: str) -> bool:
    """Whether <target> is a handoff document: a text file named for one, or in a folder of them (data/handoffs/2026-11-21-plan-r3.md,
    HANDOFF.md). A code file, or a file of a project merely called handoff-something, is not."""
    path = Path(target)
    return path.suffix.lower() in HANDOFF_SUFFIXES and (bool(HANDOFF_WORD.search(path.stem)) or path.parent.name.lower() in ("handoff", "handoffs"))


def tidy_path(name: str) -> str:
    return os.path.normpath(os.path.expanduser(name))


def read_opening(path: Path) -> dict:
    """How a session began: {"files": the handoff files it names, "text": what it was told, spaces collapsed}.

    It names a file when its first typed prompt holds the file's path (typed, or written as ~/...), or when it reads the file before the
    next typed prompt; a prompt that only runs a command (/model) is not one. A file looked at later is no part of how it began."""
    texts: list[str] = []
    named: list[str] = []
    typed = 0
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for number, line in enumerate(handle):
                if number >= OPENING_RECORDS:
                    break
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                message = record.get("message") if isinstance(record, dict) else None
                if not isinstance(message, dict):
                    continue
                if record.get("type") == "user" and not record.get("isMeta") and not is_tool_result(record):
                    text = block_text(message.get("content")).strip()
                    if not text or text.startswith("<local-command"):
                        continue
                    if not text.startswith("<command-name>"):
                        typed += 1
                        if typed > 1:
                            break
                    texts.append(" ".join(text.split()))
                    for token in NAMED_PATH.findall(text):
                        token = token.rstrip(".:!")
                        if token.startswith("~/") or token.count("/") >= 2:
                            named.append(tidy_path(token))
                elif record.get("type") == "assistant" and isinstance(message.get("content"), list):
                    named += [tidy_path(block["input"]["file_path"]) for block in message["content"]
                              if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") == "Read"
                              and isinstance(block.get("input"), dict) and isinstance(block["input"].get("file_path"), str)]
    except OSError:
        pass
    return {"files": sorted({name for name in named if is_handoff_file(name)}), "text": " ".join(texts)}


def opening_of(path: Path) -> dict:
    """read_opening, kept while the log is as the list of every log found it."""
    version = listed_version(path)
    cached = _OPENINGS.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    found = read_opening(path)
    if version:
        _OPENINGS[path] = (version, found)
    return found


def read_handoffs(path: Path) -> dict[str, tuple[float, str]]:
    """The handoff documents a log wrote (a Write, Edit or MultiEdit of one), each by its path: when it was last written, and the start of
    its text if it was written whole (Write), which is what a paste of it is told by. Only the lines that name a handoff are read as JSON."""
    found: dict[str, tuple[float, str]] = {}
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if '"tool_use"' not in line or not HANDOFF_WORD.search(line):
                    continue
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                message = record.get("message") if isinstance(record, dict) else None
                at = iso_to_epoch(record["timestamp"]) if isinstance(message, dict) and isinstance(record.get("timestamp"), str) else None
                if at is None or not isinstance(message.get("content"), list):
                    continue
                for block in message["content"]:
                    given = block.get("input") if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") in HANDOFF_WRITERS else None
                    if not isinstance(given, dict) or not isinstance(given.get("file_path"), str) or not is_handoff_file(given["file_path"]):
                        continue
                    target = tidy_path(given["file_path"])
                    text = " ".join(given["content"].split()) if isinstance(given.get("content"), str) else ""
                    key = text[:PASTE_KEY] if len(text) >= PASTE_LEAST else ""
                    before = found.get(target)
                    found[target] = (max(at, before[0]) if before else at, key or (before[1] if before and block.get("name") != "Write" else ""))
    except OSError:
        pass
    return found


def handoffs_written(path: Path) -> dict[str, tuple[float, str]]:
    """read_handoffs, kept while the log is as the list of every log found it (a finished session is read once, for as long as the reader runs)."""
    version = listed_version(path)
    cached = _HANDOFFS.get(path)
    if version and cached and cached[0] == version:
        return cached[1]
    found = read_handoffs(path)
    if version:
        _HANDOFFS[path] = (version, found)
    return found


def handoff_from(after: Path) -> Path | None:
    """handed_from, once for each log inside chains_frozen (every chain asks it of the same sessions of a pane)."""
    if _FROZEN is None:
        return handed_from(after)
    if after not in _FROZEN_HANDOFFS:
        _FROZEN_HANDOFFS[after] = handed_from(after)
    return _FROZEN_HANDOFFS[after]


def handed_from(after: Path) -> Path | None:
    """The log of the same pane that wrote the handoff file <after> started from, if any: of the pane's earlier sessions (the nearest
    HANDOFF_LOOK), the one that wrote a handoff <after> began with last before <after> began, whatever the time between.

    <after> began with a handoff when its first prompt holds the file's path, or its first turn reads the file, or its first prompt is
    the text the file was written with (a paste, at least PASTE_LEAST characters, holding the first PASTE_KEY of the written text).
    A session that began with /clear goes by its clear (cleared_from) alone. Other panes' sessions, a file only read, a file written
    after <after> began, and a file that is no handoff (is_handoff_file) are not links."""
    if after.stem not in _PANE_HISTORY or head_cleared_at(after) is not None:
        return None
    start = first_time(head_records(after))
    opened = opening_of(after)
    pasted = len(opened["text"]) >= PASTE_LEAST
    if start is None or not (opened["files"] or pasted):
        return None
    earlier = sorted(((when, other) for other in pane_neighbours(after) if other != after
                      and (when := first_time(head_records(other))) is not None and when < start), reverse=True)
    found = []
    for _, other in earlier[:HANDOFF_LOOK]:
        for target, (at, key) in handoffs_written(other).items():
            if at <= start and (target in opened["files"] or (pasted and key and key in opened["text"])):
                found.append((-at, other.parts, other))
    return min(found)[2] if found else None


def handed_into(chain: list[Path], neighbours: list[Path]) -> Path | None:
    """The pane's session that started from a handoff file the chain's last session wrote: of those after it, the first to begin."""
    last = chain[-1]
    began = first_time(head_records(last))
    if began is None:
        return None
    later = sorted((when, other.parts, other) for other in neighbours if other not in chain
                   and (when := first_time(head_records(other))) is not None and when > began)
    return next((other for _, _, other in later if handoff_from(other) == last), None)


def cleared_into(chain: list[Path]) -> Path | None:
    """The log a /clear in the pane started after the chain's last log, if any."""
    written = written_at(chain[-1])
    if not written:
        return None
    recorded = last_record_time(chain[-1])
    # The next log may sit in another project folder (see cleared_from), and was written
    # to since; only those few are sorted and read.
    since = min(written) - 5
    # Only a log written since then, whose own clear came within the windows below, can be the one; the clears are found by time,
    # then taken in the order of their paths, as every log written since was.
    times, cleared = clear_timeline()
    windows = [(when - 30, when + 120) for when in written]
    if recorded is not None:
        windows.append((recorded - 30, recorded + LATE_LINK_WINDOW))
    written_at_all = log_index()[2]
    picked = set()
    for low, high in windows:
        for place in range(bisect.bisect_left(times, low - 1e-3), bisect.bisect_right(times, high + 1e-3)):
            if (written_at_all.get(cleared[place]) or 0) >= since:
                picked.add(cleared[place])
    for other in sorted(picked, key=lambda log: log.parts):
        if other in chain:
            continue
        at = head_cleared_at(other)
        near = any(-30 <= at - when <= 120 for when in written) if at is not None else False
        # cleared_from decides which log a clear left; this only skips the clears no log of the chain could be before.
        if at is not None and (near or (recorded is not None and -30 <= at - recorded <= LATE_LINK_WINDOW)) and cleared_from(other, at) == chain[-1]:
            return other
    return None


def payload_json(payload) -> str:
    """The payload as JSON that cannot close the script element it sits in."""
    data = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    return data.replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")


HOSTED_HEAD = ('<link rel="manifest" href="manifest.webmanifest">\n<link rel="apple-touch-icon" href="icon-180.png">\n'
               '<meta name="theme-color" content="#1f5fd1">\n<meta name="mobile-web-app-capable" content="yes">\n'
               '<meta name="apple-mobile-web-app-capable" content="yes">\n<meta name="apple-mobile-web-app-title" content="Transcripts">')


def fill_template(template: Path, data: str, mode: str = "local") -> tuple[str, str]:
    """The page <template> makes with <data> (payload JSON) in its payload slot, and its template hash.

    The shared live.js goes into the page's script, and pins.js, draftstore.js, replyqueue.js, picker.js, sessionchip.js, machines.js, mention.js, undosend.js, attach.js, commentkey.js, docbatch.js, htmlselect.js, the vendored markdown-it and (local and lite pages only) highlight.js with markdown.js,
    steps.js, applines.js, find.js, tasktags.js, docfiles.js, address.js, turnwindow.js, sessionrefs.js and keyrefs.js into the reader page's (of these the answer sheet has a slot for machines.js only, and gets sendonce.js); mode "hosted" (the hosted copy's shell, sync.py) also pastes seal.js and hosted.js
    there, and the script reads the mode from __MODE__. Mode "live" (the lite page, out/live/index.html) pastes the same two: it loads one
    conversation at a time like the hosted shell and is the served page in every other way (README, "The lite page").
    """
    page = template.read_text(encoding="utf-8").replace("/*__LIVE__*/", LIVE_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__PINS__*/", PINS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__DRAFTSTORE__*/", DRAFTSTORE_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__REPLYQUEUE__*/", REPLYQUEUE_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__PICKER__*/", PICKER_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__SESSIONCHIP__*/", SESSIONCHIP_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__MACHINES__*/", MACHINES_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__MENTION__*/", MENTION_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__ASKS__*/", ASKS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__SENDONCE__*/", SENDONCE_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__UNDOSEND__*/", UNDOSEND_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__ASKCARDS__*/", ASKCARDS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__ATTACH__*/", ATTACH_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__COMMENTKEY__*/", COMMENTKEY_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__DOCBATCH__*/", DOCBATCH_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__HTMLSELECT__*/", HTMLSELECT_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__SELECTCOPY__*/", SELECTCOPY_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__MARKDOWN_IT__*/", MARKDOWN_IT_SCRIPT.read_text(encoding="utf-8"))
    # The colours of a code file open from a folder, which only the pages the reader serves have (the local page and the lite page); the hosted copy has no folder to open a file from.
    page = page.replace("/*__HIGHLIGHT__*/", HIGHLIGHT_SCRIPT.read_text(encoding="utf-8") if mode in ("local", "live") else "const hljs = null;")
    page = page.replace("/*__MARKDOWN__*/", MARKDOWN_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__STEPS__*/", STEPS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__APPLINES__*/", APPLINES_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__FIND__*/", FIND_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__TASKTAGS__*/", TASKTAGS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__DOCFILES__*/", DOCFILES_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__ADDRESS__*/", ADDRESS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__TURNWINDOW__*/", TURNWINDOW_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__SESSIONREFS__*/", SESSIONREFS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__FILEREFS__*/", FILEREFS_SCRIPT.read_text(encoding="utf-8"))
    page = page.replace("/*__KEYREFS__*/", KEYREFS_SCRIPT.read_text(encoding="utf-8"))
    # The hosted copy shows an HTML file from its own text, so it adds the frame script (htmlframe.js) to that text itself, as api.js does to a file it serves.
    hosted_script = HOSTED_SCRIPT.read_text(encoding="utf-8").replace('/*__HTMLFRAME__*/ ""', payload_json(HTMLFRAME_SCRIPT.read_text(encoding="utf-8")))
    hosted = SEAL_SCRIPT.read_text(encoding="utf-8") + hosted_script
    page = page.replace("/*__HOSTED__*/", hosted if mode in ("hosted", "live") else "const hosted = null;")
    page = page.replace("__MODE__", mode)
    # The hosted shell is also installed on a phone (a worker keeps it, a manifest and icon add it to the Home Screen), which its content
    # policy must allow. The reader page also shows an image a reply names in an <img>: from its own server, or in the copy from the image's
    # bytes in the document (a data: address, which loads nothing and runs nothing); the answer sheet shows none.
    reader_page = template.name == TEMPLATE.name
    csp = "worker-src 'self'; manifest-src 'self'; img-src 'self'" + (" data:" if reader_page else "") + "; " if mode == "hosted" else "img-src 'self'; " if reader_page else ""
    page = page.replace("__CSP_HOSTED__", csp)
    page = page.replace("__HEAD_HOSTED__", HOSTED_HEAD if mode == "hosted" else "")
    if page.count("__PAYLOAD__") != 1:
        # A second mention (a comment, say) would carry the whole payload into the page again.
        raise ValueError(f"{template.name} must name __PAYLOAD__ exactly once, in its payload slot")
    # The policy allows only the page's own script, by hash, so injected markup cannot run code.
    script = re.search(r"<script>(.*?)</script>", page, re.S).group(1)
    digest = base64.b64encode(hashlib.sha256(script.encode("utf-8")).digest()).decode("ascii")
    # The template hash lets a served page tell a new build (swap the data) from new code (reload).
    template_hash = hashlib.sha256(page.encode("utf-8")).hexdigest()[:16]
    page = page.replace("__SCRIPT_HASH__", f"sha256-{digest}").replace("__TEMPLATE_HASH__", template_hash).replace("__PAYLOAD__", data)
    return page, template_hash


def write_step_outputs(sessions: list[dict], folder: Path) -> None:
    """Move each conversation's tool output out of its turns (the page never holds it) into <folder>/<conversation id>.json, and
    drop the files of conversations the page no longer lists. The page asks the server for one when a step opens (api.js)."""
    private_folder(folder)
    listed = set()
    for session in sessions:
        outputs = tool_steps.take_outputs(session["exchanges"])
        if outputs:
            listed.add(f"{session['id']}.json")
            write_private(folder / f".{session['id']}.json.{os.getpid()}.partial", json.dumps({"outputs": outputs}, ensure_ascii=False, separators=(",", ":")))
            os.replace(folder / f".{session['id']}.json.{os.getpid()}.partial", folder / f"{session['id']}.json")
    for old in folder.glob("*.json"):
        if old.name not in listed:
            old.unlink(missing_ok=True)


# ------------------------------------------------------------ the lite page's objects and the glance feed (out/live/, out/glance.json)
#
# Every build that writes the reader page also writes, beside it, what a page that shows ONE conversation needs, so that such a page
# neither holds nor parses the 34 MB page:
#
#   live/index.html   the lite page: the reader page's own code in mode "live" (template.html: it loads one conversation at a time, as the
#                     hosted shell does, and sends, follows and refreshes as the served page does)
#   live/index.json   the hosted index's shape (hosted.js reads it): one entry for each listed conversation, newest activity first, with
#                     its Herdr pane as of the build, its counts and the stamp of its object
#   live/s/<id>.json  one conversation, exactly its entry in the page's payload (the same bytes) but for its pane and reopened flag, which
#                     the index carries, plus `documents`: the files it lists, without their text (the ones its messages and replies name
#                     and, for a leader's conversation, every file of its home's task folders: the page's By task view)
#   live/n/<id>.json  the same conversation's newest turns for a phone's first look (see "The newest object" below), written only for a conversation
#                     whose object is long; the index entry names it (`newest`)
#   live/md-files.json  id -> path of those markdown files, which md-open (api.js) reads as they are on disk when one is opened
#   live/sheet.html   the answer sheet of the lite page: questionnaire.html in mode "live" (one conversation's sheet at a time, sends straight
#                     to the pane); the page's "Answer sheet" links open it in the same window, and it links back
#   live/a/<id>.json  one conversation's answer sheet (its questionnaires, as the hosted copy's a/ object has them), written for the
#                     conversations that have one; the index lists them under `sheets`
#   glance.json       one small record for each listed conversation (id, pane, last turn, how many asks are open and the first lines of the
#                     newest one), for a native client that reads a file: Conn's list of open asks
#
# A conversation's object is written only when its bytes changed (its stamp, a hash of them, is in the index), so a rebuild after one
# reply writes one object, the index and the glance, and never parses anything. The files are written before the page's stamp, so a page
# woken by the stamp finds them. Both build paths (build_cache.write and write_page) call write_live with the same pieces.
LIVE_DIR = "live"
GLANCE = "glance.json"
LIVE_MD_FILES = "md-files.json"
LIVE_VERSION = 1
ASK_LINE, ASK_LINES = 200, 3


def gist(text: str, limit: int) -> str:
    """The first words of a message or reply as one line: the markup that only shapes it (heading, quote, list and emphasis marks)
    dropped, the lines joined, clipped with an ellipsis."""
    lines = (re.sub(r"\s+", " ", re.sub(r"[*`]", "", re.sub(r"^[\s#>*\-\d.)|]+", "", line))).strip() for line in (text or "").splitlines())
    joined = " ".join(line for line in lines if line)
    return joined if len(joined) <= limit else joined[: limit - 1].rstrip() + "…"


# Who began an exchange, as the glance feed tells a client that counts replies (Conn's hidden Watch columns): an alert or a wake-up (source "wake": a watcher's
# status, a background task's notice, a Stop-hook's feedback, a hand-back) is not a message, and a person's, Firstmate's or another session's message is. "session" events
# (a command's output, an interrupt, a compacted context) are dividers, neither.
MESSAGE_SOURCES = frozenset({"captain", "firstmate", "peer"})


def turn_starts(exchanges: list[dict]) -> tuple[float | None, float | None]:
    """(wake_at, message_at): when the newest exchange an alert or wake-up began began, and when the newest one a message began began (None for neither seen)."""
    wake = message = None
    for exchange in exchanges:
        at = exchange.get("at")
        if not isinstance(at, (int, float)) or isinstance(at, bool) or at <= 0:
            continue
        if exchange.get("source") == "wake":
            wake = at if wake is None else max(wake, at)
        elif exchange.get("source") in MESSAGE_SOURCES:
            message = at if message is None else max(message, at)
    return wake, message


def conversation_summary(session: dict) -> tuple[dict, dict]:
    """(entry, glance) of one conversation, from its turns alone: the index's entry without its pane and stamp (the hosted
    index's fields: last activity, ask count, turns), and the glance feed's record without its pane (what a list of open asks needs, and when an alert and when a
    message last began an exchange, which a client that counts replies tells an alert's turn from a message's by)."""
    exchanges = session["exchanges"]
    open_asks = [e for e in exchanges if e.get("verdict") == "needs-you" and (e.get("ask_state") or "open") == "open"]
    entry = {key: session[key] for key in ("home", "id", "ids", "file", "where")}
    if session.get("runs_on"):
        entry["runs_on"] = session["runs_on"]
    entry.update(
        last=max((max(e["reply_at"] or 0, e["at"] or 0) for e in exchanges), default=0),
        order=max(((e["reply_at"] or e["at"] or 0) for e in exchanges), default=0),
        turns=len(exchanges),
        needs=len(open_asks),
    )
    asking = open_asks[-1] if open_asks else None
    ask_lines, ask_tags = [], []
    if asking:
        # A reply that opens an answer sheet asks its cards' questions; any other asks in the lines the reply asks them in.
        lines = asking["reply"].splitlines()
        cards = asking.get("sheet_cards") or []
        ask_lines = [gist(card["q"], ASK_LINE) for card in cards] or [gist(lines[n], ASK_LINE) for n in asking.get("ask_lines") or [] if n < len(lines)]
        ask_lines = [line for line in ask_lines if line][:ASK_LINES]
        # What a list says beside the lines, in the words the page's own chips use: an answer sheet's size and the asks left unanswered before this one.
        if cards:
            ask_tags.append(f"Answer sheet · {len(cards)} question{'' if len(cards) == 1 else 's'}")
        if len(open_asks) > 1:
            ask_tags.append(f"+{len(open_asks) - 1} earlier")
    wake_at, message_at = turn_starts(exchanges)
    glance = {
        "id": session["id"], "ids": session["ids"], "home": session["home"], "where": session["where"],
        "last": entry["last"],
        "wake_at": wake_at, "message_at": message_at,
        "open_asks": entry["needs"],
        "ask": {"at": asking["reply_at"] or asking["at"], "uid": asking.get("uid") if isinstance(asking.get("uid"), str) else None, "lines": ask_lines, "tags": ask_tags} if asking else None,
    }
    if session["home"] == craft_anything.HOME_ID and session["where"]:
        glance["title"] = craft_anything.display_name(session["where"])  # the name a list gives a conversation no Herdr pane names (Conn's starred chip, Watch column and Cmd+K)
    return entry, glance


def lite_document(record: dict) -> dict:
    """A document's record as the lite page's conversation object lists it: without its text. A markdown file is `lazy`, which the page
    reads through md-open as it is on disk when it is opened; an HTML file or a picture keeps its kind and size, and the page shows it
    through html-open or image-open as it does anywhere."""
    lite = {key: value for key, value in record.items() if key != "text"}
    if not lite.get("kind"):
        lite["lazy"] = True
    return lite


def lite_documents(documents: dict[str, dict], session: dict) -> dict[str, dict]:
    """The files one conversation lists, by id in id order, as lite_document gives them: the ones its messages and replies name and, for a
    leader's conversation (a run in a Firstmate home), every file of the home's task folders, named or not, as the page's By task view lists
    them (template.html taskDocuments: a document whose folder is under <home>/data/)."""
    named = {doc for exchange in session["exchanges"] for doc in (*exchange.get("documents", ()), *exchange.get("input_documents", ()))}
    leader = session.get("leader")
    if leader:
        root = leader["dir"] + "/data/"
        named |= {doc for doc, record in documents.items() if str(record.get("dir")).startswith(root)}
    return {doc: lite_document(documents[doc]) for doc in sorted(named) if doc in documents}


# ---- The newest object (live/n/<id>.json): what a phone loads first of a long conversation.
#
# The lite page holds the whole conversation, but the phone draws only the newest 150 turns of it, and a phone reads over a relay that moves little (a Tailscale DERP
# relay, 2026-11-28: a pick of a 225-turn conversation, 455 KB compressed, 4.4 s in a browser held to Slow 4G, 15 s for the biggest of 2.3 MB), so the bytes of the
# turns it never draws are what it waits for. A conversation whose object is long has a second, much smaller object beside it: the newest turns in full (as many as fit
# NEWEST_BYTES of JSON, at least NEWEST_MIN_TURNS and at most NEWEST_MAX_TURNS) and, for every older turn, its `skeleton` (the turn without its text, steps and
# documents: who began it, when, whether it needs you, its tags, whether it is folded), so the page still counts, orders and tags every turn and numbers them as it did.
# The page loads it in place of the whole object when it opens the conversation on a phone and asks for the whole one only when something needs the older turns' text.
NEWEST_BYTES = 300_000
NEWEST_MIN_TURNS = 10
NEWEST_MAX_TURNS = 150  # the phone's window (api.js PHONE_TURNS): the object never holds more turns than the page draws first
NEWEST_GAIN = 2  # the object is written only when the whole one is at least this many times its size
SKELETON_DROPS = frozenset({"steps", "input", "reply", "narration", "asks", "ask_lines", "reminder_lines", "sheet_cards", "input_documents", "documents", "notices", "sheet", "uid", "from_session", "label", "delivered", "key_links", "app"})


def skeleton(exchange: dict) -> dict:
    """An older turn as the newest object keeps it: every field but the ones that hold its words, steps, documents and ids."""
    return {key: value for key, value in exchange.items() if key not in SKELETON_DROPS}


class NewestParts:
    """The parts of a conversation's newest object that its turns make: where it starts, the older turns' skeletons and the newest turns as JSON arrays, the documents the
    newest turns name."""

    __slots__ = ("start", "total", "earlier", "turns", "documents")

    def __init__(self, start: int, total: int, earlier: bytes, turns: bytes, documents: set[str]) -> None:
        self.start, self.total, self.earlier, self.turns, self.documents = start, total, earlier, turns, documents


def newest_parts(exchanges: list[dict], pieces: list[bytes], encode) -> "NewestParts | None":
    """The newest object's parts for a conversation of these turns (<pieces> is each one's JSON, <encode> makes JSON of a value), or None when its object is short
    enough that a second one would not be much smaller than the whole."""
    count = len(exchanges)
    if count <= NEWEST_MIN_TURNS:
        return None
    kept = taken = 0
    for piece in reversed(pieces):
        if taken >= NEWEST_MAX_TURNS or (taken >= NEWEST_MIN_TURNS and kept + len(piece) > NEWEST_BYTES):
            break
        kept += len(piece)
        taken += 1
    start = count - taken
    if start <= 0:
        return None
    earlier = encode([skeleton(exchange) for exchange in exchanges[:start]])
    if (kept + len(earlier)) * NEWEST_GAIN > sum(len(piece) for piece in pieces):
        return None
    named = {doc for exchange in exchanges[start:] for doc in (*(exchange.get("documents") or ()), *(exchange.get("input_documents") or ()))}
    return NewestParts(start, count, earlier, b"[" + b",".join(pieces[start:]) + b"]", named)


def newest_pieces(parts: NewestParts, head: bytes, extra: bytes) -> list[bytes]:
    """The newest object as pieces of bytes: <head> is the conversation's object up to where its turns begin (`..."exchanges":`, as the whole one starts), which this
    puts the skeletons before; <extra> what follows the turns (`,"leader":...,"documents":{...}}`)."""
    return [head[: -len(b',"exchanges":')] + b',"earlier":', parts.earlier, b',"from":%d,"total":%d,"exchanges":' % (parts.start, parts.total), parts.turns, extra]


def session_sheet(chain: list[Path], cache: Path | None, session: dict | None = None) -> "LiveSheet | None":
    """The conversation's answer sheet for the lite page (its pane's questionnaires across a /clear chain, as the local sheet and the hosted
    copy's a/ objects collect them), or None when no reply of it asks for keyed answers. <session> is the conversation as the build made it:
    with the typed-ask flag on, its typed asks (annotate_exchanges, read inside the build's recording) are the sheets' typed cards."""
    from build_questionnaire import chain_questionnaires, list_entry, overlay_typed  # it imports this module, so only here
    found = chain_questionnaires(chain, cache, kept=True)
    if session is not None and typed_asks.settings().render:
        found = overlay_typed(found, session["exchanges"], chain[-1].stem if chain else "")
    if not found:
        return None
    piece = payload_json({"questionnaires": found}).encode("utf-8")
    return LiveSheet([list_entry(q) for q in found], piece, pieces_stamp([piece]))


class LiveSheet:
    """One conversation's answer sheet as the lite page keeps it: the picker's line for each questionnaire, the object's bytes and their hash."""

    __slots__ = ("list", "piece", "stamp")

    def __init__(self, entries: list[dict], piece: bytes, stamp: str) -> None:
        self.list, self.piece, self.stamp = entries, piece, stamp


class LiveConversation:
    """One conversation of a build, ready to write: its index entry, its glance record, its object as pieces of bytes with their hash, and its answer sheet (or None)."""

    __slots__ = ("id", "entry", "glance", "pane", "reopened", "pieces", "stamp", "sheet", "newest")

    def __init__(self, entry: dict, glance: dict, pane: dict | None, reopened: bool, pieces: list[bytes], stamp: str, sheet: "LiveSheet | None" = None,
                 newest: "LiveNewest | None" = None) -> None:
        self.id, self.entry, self.glance, self.pane, self.reopened, self.pieces, self.stamp, self.sheet = entry["id"], entry, glance, pane, reopened, pieces, stamp, sheet
        self.newest = newest


class LiveNewest:
    """A conversation's newest object (see "The newest object"): its pieces of bytes, their hash and the first turn it holds in full."""

    __slots__ = ("pieces", "stamp", "start")

    def __init__(self, pieces: list[bytes], start: int) -> None:
        self.pieces, self.stamp, self.start = pieces, pieces_stamp(pieces), start


def pieces_stamp(pieces: list[bytes]) -> str:
    digest = hashlib.sha1()
    for piece in pieces:
        digest.update(piece)
    return digest.hexdigest()[:16]


class LiveBuild:
    """What one build leaves for the lite page and the glance feed."""

    __slots__ = ("generated", "since", "homes", "closed", "conversations", "md_files")

    def __init__(self, generated: float, since: float, homes: list, closed: list, conversations: list[LiveConversation], md_files: dict[str, str]) -> None:
        self.generated, self.since, self.homes, self.closed, self.conversations, self.md_files = generated, since, homes, closed, conversations, md_files


def newest_from_session(session: dict, lite: dict[str, dict]) -> "LiveNewest | None":
    """The newest object of a conversation of the page's payload (<lite> the files it lists, as lite_documents gives them), or None when it has none."""
    exchanges = session["exchanges"]
    if len(exchanges) <= NEWEST_MIN_TURNS:
        return None
    encode = lambda value: payload_json(value).encode("utf-8")
    parts = newest_parts(exchanges, [encode(exchange) for exchange in exchanges], encode)
    if parts is None:
        return None
    head = encode({key: session[key] for key in ("home", "id", "ids", "file", "where")})[:-1] + b',"exchanges":'
    extra = ((b',"agent":' + encode(session["agent"])) if session.get("agent") else b"") + ((b',"leader":' + encode(session["leader"])) if session.get("leader") else b"")
    extra += b',"documents":' + encode({doc: lite[doc] for doc in sorted(parts.documents) if doc in lite}) + b"}"
    return LiveNewest(newest_pieces(parts, head, extra), parts.start)


def live_from_payload(payload: dict, cache: Path | None = None) -> LiveBuild:
    """The LiveBuild of a plain build's payload (build), made the way build_cache makes its own: an object is the session as the page holds it,
    less its pane and reopened flag, plus the files it lists without their text; <cache> is the folder of parsed logs the answer sheets are read through."""
    documents = payload.get("documents") or {}
    found = []
    md_files: dict[str, str] = {}
    for session in payload["sessions"]:
        entry, glance = conversation_summary(session)
        lite = lite_documents(documents, session)
        body = {key: value for key, value in session.items() if key not in ("pane", "reopened", "runs_on")}
        piece = payload_json({**body, "documents": lite}).encode("utf-8")
        md_files.update({doc: record["path"] for doc, record in lite.items() if record.get("lazy") and record.get("path")})
        sheet = session_sheet(session_chain(Path(session["file"])), cache, session)
        newest = newest_from_session(session, lite)
        found.append(LiveConversation(entry, glance, session.get("pane"), bool(session.get("reopened")), [piece], pieces_stamp([piece]), sheet, newest))
    return LiveBuild(payload["generated"], payload.get("since") or 0, payload.get("homes") or [], payload.get("closed") or [], found, md_files)


def write_pieces(target: Path, pieces: list[bytes]) -> None:
    """<target> as an owner-only file of these pieces, in one rename (a reader never sees half of one)."""
    partial = target.with_name(f".{target.name}.{os.getpid()}.partial")
    private_folder(partial.parent)
    fd = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "wb") as handle:
        handle.writelines(pieces)
    os.replace(partial, target)
    count_write(sum(len(piece) for piece in pieces), target)


_SHELL: dict = {"versions": None, "page": "", "hash": ""}


def live_shell() -> tuple[str, str]:
    """The lite page and its template hash, kept until the template or a script that goes into it changes."""
    versions = tuple(file_version(path) for path in (TEMPLATE, MARKDOWN_IT_SCRIPT, HIGHLIGHT_SCRIPT, *sorted(HERE.glob("*.js"))))
    if _SHELL["versions"] != versions:
        page, digest = fill_template(TEMPLATE, "null", "live")
        _SHELL.update(versions=versions, page=page, hash=digest)
    return _SHELL["page"], _SHELL["hash"]


_SHEET_SHELL: dict = {"versions": None, "page": "", "hash": ""}


def live_sheet_shell() -> tuple[str, str]:
    """The lite page's answer sheet (the sheet's page in mode "live") and its template hash, kept the same way."""
    versions = tuple(file_version(path) for path in (SHEET_TEMPLATE, MARKDOWN_IT_SCRIPT, *sorted(HERE.glob("*.js"))))
    if _SHEET_SHELL["versions"] != versions:
        page, digest = fill_template(SHEET_TEMPLATE, "null", "live")
        _SHEET_SHELL.update(versions=versions, page=page, hash=digest)
    return _SHEET_SHELL["page"], _SHEET_SHELL["hash"]


# Per folder, what this process last wrote there: conversation id -> stamp, the glance (as written, but for its build time), and the shell's hash.
_LIVE_WRITTEN: dict[Path, dict] = {}


def live_memory(folder: Path) -> dict:
    """What <folder> held when this process first looked, so a restarted worker does not write every conversation again: the stamps
    in its index for the objects that are there, and its glance."""
    if folder not in _LIVE_WRITTEN:
        memory = {"stamps": {}, "newest": {}, "sheets": {}, "glance": None, "shell": None, "sheet_shell": None}
        try:
            index = json.loads((folder / LIVE_DIR / "index.json").read_text(encoding="utf-8"))
            for entry in index.get("conversations") or []:
                if isinstance(entry, dict) and isinstance(entry.get("id"), str) and (folder / LIVE_DIR / "s" / f"{entry['id']}.json").is_file():
                    memory["stamps"][entry["id"]] = entry.get("stamp")
                    newest = entry.get("newest")
                    if isinstance(newest, dict) and (folder / LIVE_DIR / "n" / f"{entry['id']}.json").is_file():
                        memory["newest"][entry["id"]] = newest.get("stamp")
            for sid, sheet in (index.get("sheets") or {}).items():
                if isinstance(sheet, dict) and (folder / LIVE_DIR / "a" / f"{sid}.json").is_file():
                    memory["sheets"][sid] = sheet.get("stamp")
        except (OSError, ValueError, AttributeError):
            memory["stamps"], memory["newest"], memory["sheets"] = {}, {}, {}
        for name, page in (("shell", "index.html"), ("sheet_shell", "sheet.html")):
            try:
                memory[name] = hashlib.sha1((folder / LIVE_DIR / page).read_text(encoding="utf-8").encode("utf-8")).hexdigest()
            except OSError:
                pass
        try:
            kept = json.loads((folder / GLANCE).read_text(encoding="utf-8"))
            kept.pop("as_of", None)
            memory["glance"] = json.dumps(kept, ensure_ascii=False, separators=(",", ":"))
        except (OSError, ValueError, AttributeError):
            pass
        _LIVE_WRITTEN[folder] = memory
    return _LIVE_WRITTEN[folder]


def write_live(folder: Path, build: LiveBuild) -> int:
    """The lite page's files and the glance feed under <folder> (the folder of the reader page): see the section's text. Returns how many
    conversation objects it wrote. Called with the page's lock held and before the page's stamp is written."""
    memory = live_memory(folder)
    live = folder / LIVE_DIR
    private_folder(live / "s")
    private_folder(live / "n")
    private_folder(live / "a")
    page, template = live_shell()
    shell_hash = hashlib.sha1(page.encode("utf-8")).hexdigest()
    if memory["shell"] != shell_hash or not (live / "index.html").is_file():
        write_pieces(live / "index.html", [page.encode("utf-8")])
        memory["shell"] = shell_hash
    sheet_page, sheet_template = live_sheet_shell()
    sheet_hash = hashlib.sha1(sheet_page.encode("utf-8")).hexdigest()
    if memory["sheet_shell"] != sheet_hash or not (live / "sheet.html").is_file():
        write_pieces(live / "sheet.html", [sheet_page.encode("utf-8")])
        memory["sheet_shell"] = sheet_hash
    wrote = 0
    entries = []
    sheets = {}
    for conv in build.conversations:
        target = live / "s" / f"{conv.id}.json"
        if memory["stamps"].get(conv.id) != conv.stamp or not target.is_file():
            write_pieces(target, conv.pieces)
            memory["stamps"][conv.id] = conv.stamp
            wrote += 1
        entry = {**conv.entry, "pane": conv.pane, "reopened": conv.reopened, "object": f"s/{conv.id}.json", "stamp": conv.stamp}
        newest_target = live / "n" / f"{conv.id}.json"
        if conv.newest:
            if memory["newest"].get(conv.id) != conv.newest.stamp or not newest_target.is_file():
                write_pieces(newest_target, conv.newest.pieces)
                memory["newest"][conv.id] = conv.newest.stamp
            entry["newest"] = {"object": f"n/{conv.id}.json", "stamp": conv.newest.stamp, "from": conv.newest.start}
        entries.append(entry)
        if conv.sheet:
            sheet_target = live / "a" / f"{conv.id}.json"
            if memory["sheets"].get(conv.id) != conv.sheet.stamp or not sheet_target.is_file():
                write_pieces(sheet_target, [conv.sheet.piece])
                memory["sheets"][conv.id] = conv.sheet.stamp
            sheets[conv.id] = {"object": f"a/{conv.id}.json", "stamp": conv.sheet.stamp, "list": conv.sheet.list}
    for folder_name, kept in (("s", {f"{conv.id}.json" for conv in build.conversations}), ("n", {f"{conv.id}.json" for conv in build.conversations if conv.newest}),
                              ("a", {f"{sid}.json" for sid in sheets})):
        for old in (live / folder_name).iterdir():
            if old.name not in kept and (old.suffix == ".json" or old.name.endswith(".partial")):
                old.unlink(missing_ok=True)
    for gone in set(memory["stamps"]) - {conv.id for conv in build.conversations}:
        del memory["stamps"][gone]
    for gone in set(memory["newest"]) - {conv.id for conv in build.conversations if conv.newest}:
        del memory["newest"][gone]
    for gone in set(memory["sheets"]) - set(sheets):
        del memory["sheets"][gone]
    # Newest activity first, as the page lists its chosen sessions (the order of its payload).
    entries.sort(key=lambda entry: entry["order"], reverse=True)
    index = {"version": LIVE_VERSION, "live": True, "as_of": build.generated, "since": build.since, "template": template, "sheet_template": sheet_template, "homes": build.homes,
             "summaries": [], "conversations": entries, "stars": [], "documents": {}, "weeks": {}, "sheets": sheets, "closed": build.closed, "fleet_timeline": False}
    write_pieces(live / LIVE_MD_FILES, [json.dumps(build.md_files).encode("utf-8")])
    write_pieces(live / "index.json", [payload_json(index).encode("utf-8")])
    feed = {"version": LIVE_VERSION, "conversations": [
        {**conv.glance, "pane": {key: conv.pane[key] for key in ("label", "herdr", "live") if key in conv.pane} if conv.pane else None}
        for conv in sorted(build.conversations, key=lambda c: c.entry["order"], reverse=True)]}
    body = json.dumps(feed, ensure_ascii=False, separators=(",", ":"))
    if memory["glance"] != body or not (folder / GLANCE).is_file():
        write_pieces(folder / GLANCE, [json.dumps({"as_of": build.generated, **feed}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")])
        memory["glance"] = body
    return wrote


# A page written by this process, and what it was made of apart from its build time (write_page, only_if_changed).
_UNCHANGED: dict[Path, tuple] = {}


def write_page(template: Path, payload: dict, out: Path, only_if_changed: bool = False) -> None:
    """Fill a template with the payload and the shared live.js, then write the page and its stamp.

    The page is replaced in one rename, so the server never serves half a page. The
    stamp beside it (<page>.stamp) holds the payload's build time; the served page
    compares it with its own to know a newer build exists. With <only_if_changed>, a page this
    process wrote last time that the new payload would only differ from in its build time is left
    as it is, stamp and all: an open page is told of a new build by the stamp, and nothing it shows has changed.
    """
    private_folder(out.parent)
    stamp = out.with_suffix(".stamp")
    # A rebuild started by hand can overlap the server's own. Each writes its own file, and the
    # page and its stamp are replaced together under a lock, never by a build older than the
    # one already there, so the stamp always describes the page beside it.
    with private_open(out.with_name(f".{out.name}.lock"), truncate=False) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            if float(stamp.read_text(encoding="utf-8")) > payload["generated"]:
                return
        except (OSError, ValueError):
            pass
        if "sessions" in payload:
            write_step_outputs(payload["sessions"], out.with_name(STEP_OUTPUTS))  # before the page: no page is served whose outputs are not there
        data = payload_json(payload)  # after the tool output is moved aside: the page never holds it
        same = None
        if only_if_changed:
            # What the page is made of: its payload but for the build time (the first value), and the files that go into the template.
            same = (embedded_page_enabled(), tuple(file_version(path) for path in (template, MARKDOWN_IT_SCRIPT, HIGHLIGHT_SCRIPT, *sorted(HERE.glob("*.js")))), data[data.index(","):])
            if _UNCHANGED.get(out) == same and (out.is_file() or (template == TEMPLATE and not embedded_page_enabled())) and stamp.is_file():
                return
        # The HTML and image files the page offers to open, which the server reads to find a file by the id the page asks for
        # (api.js), written first so no page is served whose files the server does not know. The sheet has no documents.
        listed = lambda kind: json.dumps({doc["id"]: doc["path"] for doc in payload["documents"].values() if doc.get("kind") == kind})
        lazy = json.dumps({doc["id"]: doc["path"] for doc in payload["documents"].values() if doc.get("lazy")}) if "documents" in payload else ""
        files = [(out.with_name(HTML_FILES), listed("html")), (out.with_name(IMAGE_FILES), listed("image")), (out.with_name(MD_FILES), lazy)] if "documents" in payload else []
        # The reader page, with the embedded page off (embedded_page_enabled): not filled, not written. The answer sheet's page is another template and is always written.
        skip_page = template == TEMPLATE and not embedded_page_enabled()
        page = "" if skip_page else fill_template(template, data)[0]
        # The lite page's objects and the glance feed (the section above), before the page and its stamp: a page woken by the stamp finds them.
        if "sessions" in payload and template == TEMPLATE:
            write_live(out.parent, live_from_payload(payload, out.parent / "parsed"))
        for target, text in (*files, *(() if skip_page else ((out, page),)), (stamp, repr(payload["generated"]))):
            partial = target.with_name(f".{target.name}.{os.getpid()}.partial")
            write_private(partial, text)
            os.replace(partial, target)
        if same is not None:
            _UNCHANGED[out] = same


def stats(payload: dict) -> str:
    lines = []
    for session in payload["sessions"]:
        ex = session["exchanges"]
        count = lambda pred: sum(1 for e in ex if pred(e))
        lines.append(
            f"{session['home']:<34} {session['id'][:8]} exchanges={len(ex)} captain={count(lambda e: e['source']=='captain')} "
            f"absorbed={count(lambda e: e['absorbed'] and e['source']=='captain')} firstmate={count(lambda e: e['source']=='firstmate')} "
            f"wake={count(lambda e: e['source']=='wake')} folded={count(lambda e: e['folded'])} "
            f"needs={count(lambda e: e['verdict']=='needs-you')} wake_needs={count(lambda e: e['source']=='wake' and e['verdict']=='needs-you')}"
        )
    fleet = payload["fleet"]
    kinds = {}
    for event in fleet:
        kinds[event["kind"]] = kinds.get(event["kind"], 0) + 1
    lines.append(f"fleet events since window start: {kinds}; open items: {sum(1 for e in fleet if e.get('open'))}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--main-home", default=str(MAIN_HOME))
    parser.add_argument("--home", action="append", help="secondmate home to include (default: the main home's registry)")
    parser.add_argument("--session", action="append", help="session id or path to show (repeatable); only these are read")
    parser.add_argument("--listed", action="store_true", help="show exactly the --session ones, even none (the reader's list)")
    parser.add_argument("--since-hours", type=float, help="fleet window (default 72, or from the earliest --session)")
    parser.add_argument("--out", default=str(DEFAULT_OUT))
    parser.add_argument("--stats", action="store_true", help="print counts only; write no page")
    args = parser.parse_args(argv)

    # The worker builds again and again in one interpreter, and keeps what each conversation made (build_cache.py); a build run by hand
    # is made once, from nothing, and a run as a script has no second build to keep anything for.
    if not args.stats and __name__ != "__main__":
        if str(HERE) not in sys.path:
            sys.path.insert(0, str(HERE))  # python -I leaves the script's folder off the path
        import build_cache
        if build_cache.usable(args):
            built = build_cache.build(args)
            out = Path(args.out).expanduser()
            build_cache.write(built, out)
            print(f"Wrote {out}" + ("" if embedded_page_enabled() else " (not the embedded page: it is off)"))
            print(built.stats)
            return 0
    payload = build(args)
    if args.stats:
        print(stats(payload))
        return 0
    out = Path(args.out).expanduser()
    before = writes_snapshot()
    write_page(TEMPLATE, payload, out)
    print(f"Wrote {out}" + ("" if embedded_page_enabled() else " (not the embedded page: it is off)"))
    print(stats(payload))
    if __name__ == "__main__":  # a worker says it once for both builders (reader.py)
        print(writes_line(before))
    return 0


if __name__ == "__main__":
    sys.exit(main())
