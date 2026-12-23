#!/usr/bin/env python3
"""End-to-end checks of `workspace-organizer.py switch-restart`: switch one Claude pane's session to another account and restart it fresh.

A fake `herdr` (a script on PATH, like test-handoff-restart-cli.py's) models Claude panes: it takes the `/handoff` request, takes `/exit` and leaves a
shell prompt, starts a fresh Claude for a typed `CLAUDE_CONFIG_DIR=... claude '...'` line (or resumes one for `claude --resume <id>`, asking its
account question unless that line turns it off), writes pid records into the config folder the line names, opens the draft in an editor on Ctrl+G,
clears the box on Ctrl+C, takes a bracketed paste and draws Claude's grey suggestion in an ANSI read. Every run uses a scratch HOME with made-up
config folders, an account map, a kit file and plain-text logs: no file is shaped like a login, token, key, `.env`, `.claude.json` or policy file.
The real Herdr, panes, accounts and ~/.claude* folders are never touched. Run from this folder:
    python3 test-switch-restart-cli.py
"""
import atexit, fcntl, importlib.util, json, os, re, shlex, stat, subprocess, sys, tempfile, time
from contextlib import contextmanager
from pathlib import Path

# Python, not `sleep`: macOS hides the environment of the programs it protects, and the tool reads FM_HOME from a session's process.
# It has to outlive the whole suite, which takes well over 15 minutes on a loaded Mac; atexit ends it.
IDLE = [sys.executable, "-c", "import time; time.sleep(7200)"]
LIVE = subprocess.Popen(IDLE, env={"PATH": os.environ["PATH"]})  # the pid every made-up pid record names: alive, and with no FM_HOME
atexit.register(LIVE.kill)

FAKE_HERDR = r'''#!/usr/bin/env python3
import fcntl, glob, json, os, shlex, signal, subprocess, sys, time
path = os.environ["FAKE_STATE"]
args = sys.argv[1:]
if args[:1] == ["--session"]: args = args[2:]
lock = open(path + ".lock", "w"); fcntl.flock(lock, fcntl.LOCK_EX)
s = json.load(open(path))
def save():  # replaced in one step: the test reads this file without the lock
    with open(path + ".new", "w") as out: json.dump(s, out)
    os.replace(path + ".new", path)
now = time.time()
RULE = "─" * 119
HEADER = [" ▐▛███▛█   Claude Code v2.1.357", "▝▜██████▀  Opus 5.5 with high effort · Claude Team", " ▝▝   ▝▝   /tmp/x"]
PROMPT = "someone@host work % "
LIVE = int(os.environ["FAKE_LIVE_PID"])

def spawn(code="import time; time.sleep(300)"):  # a real process of its own: a new Claude, or the editor Claude opens
    child = subprocess.Popen([sys.executable, "-c", code], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    s.setdefault("spawned", []).append(child.pid)
    return child.pid

def alive(pid):
    try: os.kill(pid, 0)
    except OSError: return False
    try: return open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError: return True

def account_screen():  # Claude's question when a session is resumed under another account than the one it started under
    return "\n".join([RULE, " This session belongs to another account", "", " > Exit Claude Code", "   Change login", "   Copy to made-up and continue", "", " Enter to confirm · Esc to exit"]) + "\n"

def permission_screen():
    return "\n".join(HEADER + ["", "⏺ Writing the handoff.", "", RULE, " Bash command", "", "   git -C /tmp/x status --short", "   Show the state of the folder", "",
                               " Do you want to proceed?", " ❯ 1. Yes", "   2. Yes, and don't ask again for git commands", "   3. No, and tell Claude what to do differently (esc)", "",
                               " Esc to cancel · Tab to amend"]) + "\n"

def current_sid(pid):  # the session Claude really runs: Herdr's record can be behind it
    return s["internal"][pid].get("real_sid") or s["panes"][pid]["agent_session"]["value"]

def style(code, words, ansi):
    return f"\x1b[0m\x1b[{code}m{words}\x1b[0m" if ansi else words

def screen(p, ansi):
    if p.get("editor"): return "\n".join(["the draft, open in the editor", "~", "~", "claude-prompt.md  1,1  All"]) + "\n"
    if p.get("account_dialog"): return account_screen()
    if p.get("permission"): return permission_screen()
    if p.get("mode", "claude") == "shell":
        body = list(p.get("shell_history", []))
        if p.get("prompt", True): body.append(p.get("prompt_text", PROMPT) + p.get("composer", ""))
        return "\n".join(body) + "\n"
    if p.get("limit_menu"):  # the menu Claude opens at a usage limit: it replaces the input box
        return "\n".join(HEADER + ["", "  ⎿  You've hit your session limit · resets 5pm", "", RULE, "  What do you want to do?", "", "  ❯ 1. Stop and wait for limit to reset", "    2. Upgrade your plan", "", "  Enter to confirm · Esc to cancel"]) + "\n"
    if p.get("dialog"):
        return "\n".join(HEADER + p.get("history", []) + ["", " Do you trust the files in this folder?", " ❯ 1. Yes", "   2. No", " Esc to cancel · Tab to amend"]) + "\n"
    body = HEADER + p.get("history", ["❯ earlier prompt", "", "⏺ earlier reply", "", "✻ Crunched for 4s · done 1:19 AM"])
    composer = p.get("composer", "")
    menu = []
    if composer.startswith("/"):
        menu = ["  ❯ " + composer.ljust(44) + " A made-up slash command", "    /wayfinder                                     Plan a huge chunk of work"]
    parts = composer.split("\n")
    comp = ["❯ " + style("38;2;255;255;255", parts[0], ansi)] + ["  " + x for x in parts[1:]]
    if not composer and p.get("suggestion"):  # grey words Claude offers: the box does not hold them
        words = p["suggestion"]
        comp = ["❯ " + style("7", words[0], ansi) + style("2", words[1:], ansi)]
    top = RULE
    if p.get("title"):  # a named or branched session draws its name into the input box's top border
        top = "─" * (len(RULE) - len(p["title"]) - 3) + " " + p["title"] + " ─"
    return "\n".join(body + menu + [style("38;2;136;136;136", top, ansi)] + comp + [style("38;5;244", RULE, ansi), "  Opus 5.5 | ctx: 6% used", "  " + style("2", "⏵⏵ auto mode on (shift+tab to cycle)", ansi)]) + "\n"

def refresh():
    for pid in list(s["internal"]):
        i = s["internal"][pid]
        pane = s["panes"].get(pid)
        if pane is None: continue
        if i.get("editor") and not alive(i["editor"]["pid"]):
            i["editor"] = None  # an editor that ends unsaved leaves the input box as it was
            if i.get("work_after_editor"): pane["agent_status"] = "working"  # a turn that starts by itself: a background task that finishes
        at = i.get("clear_at")
        if at and now >= at:
            for name in glob.glob(os.path.join(i.get("config_dir", "-"), "sessions", "*.json")):  # Claude's pid record follows the session it runs
                record = json.load(open(name))
                if record.get("sessionId") == current_sid(pid): record["sessionId"] = i["new_sid"]; json.dump(record, open(name, "w"))
            pane["agent_session"]["value"] = i["new_sid"]; i["composer"] = ""; pane["agent_status"] = "idle"; i["clear_at"] = None; i["real_sid"] = None
        elif at:
            pane["agent_status"] = "working"
        at = i.get("exit_at")
        if at and now >= at:
            i["exit_at"] = None
            if i.get("exit_mode") == "closes":
                del s["panes"][pid]; continue
            pane["agent"] = None; pane["agent_status"] = "unknown"; i["mode"] = "shell"; i["composer"] = ""
            if i.get("old_record") and i.get("exit_mode") != "prompt_but_alive":
                try: os.unlink(i["old_record"])  # Claude's own pid record goes with the process
                except OSError: pass
            if i.get("on_exit_write"): open(i["on_exit_write"]["path"], "w").write(i["on_exit_write"]["text"])
            if i.get("focus_after_exit"): pane["focused"] = True
            if i.get("replace_terminal"): pane["terminal_id"] = "term-replaced"
            i["prompt"] = i.get("exit_mode") != "no_prompt"
            i["shell_history"] = ["⏺ earlier reply", "Resume this session with:"]
        at = i.get("resume_at")
        if at and now >= at:
            i["resume_at"] = None; i["mode"] = "claude"; i["composer"] = ""
            pane["agent"] = "claude"
            i["history"] = ["❯ resumed"]
            if i.get("fresh"):
                how = i.get("launch_mode")
                pane["agent_status"] = "blocked" if how == "trust" else "working" if how == "busy" else "idle"
                if i.get("focus_after_launch"): pane["focused"] = True
                i["dialog"] = how == "trust"
                if not i.get("herdr_stale"): pane["agent_session"]["value"] = i["fresh_sid"]
            else:
                pane["agent_status"] = "blocked" if i.get("resume_mode") == "blocked" else "idle"
                i["dialog"] = i.get("resume_mode") == "blocked"
        if i.get("reply_at") and now >= i["reply_at"]:
            i["reply_at"] = None; pane["agent_status"] = "done"; write_reply(pid)

def fail(code):
    print(json.dumps({"id": "cli", "error": {"code": code, "message": code}})); save(); sys.exit(1)

def log_of(pid, sid):
    found = glob.glob(os.path.join(s["internal"][pid]["config_dir"], "projects", "*", sid + ".jsonl"))
    assert found, "the session has no log in its config folder"
    return found[0]

def append(log, entries):
    with open(log, "a") as out:
        out.write("".join(json.dumps(e) + "\n" for e in entries))

def said(text, **extra):
    return {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}, **extra}

def write_reply(pid):
    h = s["internal"][pid]["handoff"]
    append(log_of(pid, current_sid(pid)), [said("All saved.\n\n" + h.get("marker", f"HANDOFF_DOC: {h['doc_path']}"))])

def write_handoff(pid):
    i = s["internal"][pid]; h = i["handoff"]
    log = log_of(pid, current_sid(pid))
    request = {"type": "user", "message": {"role": "user", "content": "<command-name>/handoff</command-name>\n<command-args>" + s["last_request"] + "</command-args>"}}
    if h.pop("api_error_first", False):  # the account cannot answer: Claude writes the API's error as a reply of its own
        append(log, [request, said("Credit balance is too low", isApiErrorMessage=True)])
        return
    doc = h["doc_path"]
    if h.get("write_doc", True):
        os.makedirs(os.path.dirname(doc), exist_ok=True); open(doc, "w").write(h["doc_text"])
    entries = [
        request,
        {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "made-up-1", "name": "Write", "input": {}}]}},
        {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "made-up-1", "content": "x" * h.get("result_bytes", 2)}]}},
    ]
    if h.get("permission"):  # not in auto mode: the turn stops on a prompt for this command
        entries.append({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "made-up-2", "name": "Bash", "input": {"command": "git -C /tmp/x status --short"}}]}})
    if h.get("write_marker", True) and not h.get("permission") and not h.get("reply_after"):
        entries.append(said("All saved.\n\n" + h.get("marker", f"HANDOFF_DOC: {doc}")))
    append(log, entries)

raised = []  # signals the run is sent once this call has done its work
def launch(pid, text):
    i = s["internal"][pid]
    line = text[1:-1] if text.startswith("(") and text.endswith(")") else text
    words = shlex.split(line)
    if "claude" not in words: return
    start = words.index("claude")
    given = dict(w.split("=", 1) for w in words[:start] if "=" in w)
    unset = "unset CLAUDE_CONFIG_DIR" in text
    config = given.get("CLAUDE_CONFIG_DIR") or (None if unset else i.get("shell_config_dir")) or os.path.expanduser("~/.claude")  # a shell that exports it keeps it
    argv = words[start:]
    s.setdefault("launches", []).append({"pane": pid, "argv": argv, "env": given, "config": config})
    if i.get("signal_on_launch"): raised.append(i["signal_on_launch"])
    i["config_dir"] = config
    newpid = spawn()
    i["claude_pid"] = newpid
    record_dir = i.get("record_dir") or config
    os.makedirs(os.path.join(record_dir, "sessions"), exist_ok=True)
    if i.get("record_dir"): os.makedirs(os.path.join(record_dir, "projects"), exist_ok=True)  # an account folder, so the tool looks there
    if "--resume" in argv:
        sid = argv[argv.index("--resume") + 1]
        i["argv"], i["fresh"] = argv, False
        i["account_dialog"] = given.get("CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG") != "1" and i.get("resume_mode") != "blocked"
    else:
        if i.get("launch_mode") == "dies":
            i["shell_history"] = ["made-up launch failure"]; return
        sid = i["fresh_sid"]
        i["argv"], i["fresh"] = argv, True
    json.dump({"pid": newpid, "sessionId": sid}, open(os.path.join(record_dir, "sessions", f"{newpid}.json"), "w"))
    i["resume_at"] = now + i.get("resume_delay", 0.2)

interrupt = False
def paste(pid, body):
    global interrupt
    i = s["internal"][pid]
    if i.get("interrupt_on_paste"): interrupt = True  # the owner presses Ctrl-C while the draft is put back
    if i.get("signal_on_paste"): raised.append(i["signal_on_paste"])
    s.setdefault("pasted", []).append({"pane": pid, "text": body, "sid": current_sid(pid), "fresh": bool(i.get("fresh"))})
    if i.get("swallow_paste"): return
    if body.count("\n") > 3:  # Claude shows a long paste as one placeholder and keeps the text
        i["composer"] = i.get("composer", "") + f"[Pasted text #1 +{body.count(chr(10))} lines]"; i["draft_full"] = body
    else:
        i["composer"] = i.get("composer", "") + body

refresh()
s["log"].append(args)
if args[:2] == ["api", "snapshot"]:
    print(json.dumps({"result": {"snapshot": {"workspaces": s["workspaces"], "tabs": s["tabs"], "panes": list(s["panes"].values()), "focused_pane_id": None}}}))
elif args[:2] == ["pane", "list"]:
    print(json.dumps({"result": {"type": "pane_list", "panes": list(s["panes"].values())}}))
elif args[:2] in (["agent", "read"], ["pane", "read"]):
    pid = args[2]
    if pid not in s["panes"]: fail("pane_not_found")
    if args[0] == "agent" and s["internal"][pid].get("mode") == "shell": fail("agent_not_found")  # as Herdr 0.9.5 answers for a pane with no agent
    ansi = args[-2:] == ["--format", "ansi"]
    out = screen(s["internal"][pid], ansi)
    sys.stdout.write(out.replace("\n", "\r\n") if ansi else out)
elif args[:2] == ["agent", "prompt"]:
    pid, text = args[2], args[3]
    if pid not in s["panes"]: fail("pane_not_found")
    pane, i = s["panes"][pid], s["internal"][pid]
    if i.get("mode") == "shell": fail("agent_not_found")
    if i.get("signal_on_prompt") and not i.get("fresh"): raised.append(i["signal_on_prompt"])
    if text.startswith("/handoff"):
        s["last_request"] = text
        s.setdefault("asked", []).append({"pane": pid, "account": i["config_dir"], "composer": i.get("composer", "")})
        pane["agent_status"] = "working"; save()
        fcntl.flock(lock, fcntl.LOCK_UN); time.sleep(0.1); fcntl.flock(lock, fcntl.LOCK_EX)
        s2 = json.load(open(path)); s.clear(); s.update(s2)
        pane, i = s["panes"][pid], s["internal"][pid]
        if i["handoff"].pop("limit_after_prompt", False):  # the request is what reaches the limit
            append(log_of(pid, current_sid(pid)), [{"type": "user", "message": {"role": "user", "content": "<command-name>/handoff</command-name>\n<command-args>" + text + "</command-args>"}}])
            i["limit_menu"] = True; pane["agent_status"] = "blocked"
        else:
            pane["agent_status"] = "done"
            write_handoff(pid)
            if i.get("on_prompt_write"): open(i["on_prompt_write"]["path"], "w").write(i["on_prompt_write"]["text"])  # something else that happens meanwhile
            if i["handoff"].get("permission"): pane["agent_status"] = "blocked"; i["permission"] = not i["handoff"].get("prompt_undrawn")
            if i["handoff"].get("reply_after"): pane["agent_status"] = "working"; i["reply_at"] = time.time() + i["handoff"]["reply_after"]
    elif i.get("fresh"):  # the first message of a fresh Claude
        if i.get("prompt_fails"): fail("agent_busy")
        s.setdefault("first_messages", []).append({"pane": pid, "text": text, "account": i["config_dir"]})
        how = i.get("launch_mode")
        if i.get("then_runs_under"):  # someone replaces the Claude that did not take the message with one under another account
            os.makedirs(os.path.join(i["then_runs_under"], "sessions"), exist_ok=True); os.makedirs(os.path.join(i["then_runs_under"], "projects"), exist_ok=True)
            json.dump({"pid": i["claude_pid"], "sessionId": i["fresh_sid"]}, open(os.path.join(i["then_runs_under"], "sessions", f"{i['claude_pid']}.json"), "w"))
        if how != "silent":
            project = os.path.join(i["config_dir"], "projects", "-made-up-project-folder")
            os.makedirs(project, exist_ok=True)
            append(os.path.join(project, i["fresh_sid"] + ".jsonl"), [{"type": "user", "message": {"role": "user", "content": text}}])
        pane["agent_status"] = "idle" if how in ("idle", "silent") else "working"
    else:
        s.setdefault("resumes", []).append({"pane": pid, "text": text})
    print(json.dumps({"result": {}}))
elif args[:2] == ["pane", "send-text"]:
    pid, text = args[2], args[3]
    if pid not in s["panes"]: fail("pane_not_found")
    i = s["internal"][pid]
    if i.get("refuse_start") and " claude " in text: fail("send_refused")
    if text.startswith("\x1b[200~") and text.endswith("\x1b[201~"):
        if i.get("mode", "claude") == "claude" and not i.get("editor"): paste(pid, text[6:-6])
    elif "\n" in text:
        s.setdefault("unwrapped_newline", []).append(pid)  # this would have been sent line by line
    elif i.get("refuse_start_line") and "claude " in text:
        fail("send_failed")
    elif not i.get("swallow_text"):
        i["composer"] = i.get("composer", "") + text
    print(json.dumps({"result": {}}))
elif args[:2] == ["pane", "send-keys"]:
    pid, key = args[2], args[3]
    if pid not in s["panes"]: fail("pane_not_found")
    i = s["internal"][pid]; text = i.get("composer", ""); mode = i.get("mode", "claude")
    if i.get("editor"):
        s.setdefault("keys_in_editor", []).append(key)
    elif i.get("permission"):
        s.setdefault("keys_on_permission", []).append(key)
    elif i.get("account_dialog"):
        s.setdefault("keys_on_account", []).append(key)
    elif i.get("limit_menu"):
        if key == "escape" and not i.get("esc_ignored"): i["limit_menu"] = None; s["panes"][pid]["agent_status"] = "idle"
        elif key == "Enter": s.setdefault("enter_on_menu", []).append(pid)
    elif key == "ctrl+g" and mode == "claude":
        kind = i.get("editor_kind", "nvim")
        if kind != "none":
            folder = os.path.join(os.path.dirname(path), "editor-files"); os.makedirs(folder, exist_ok=True)
            name = os.path.join(folder, f"claude-prompt-{pid.replace(':', '-')}-{int(now * 1000)}.md")
            open(name, "w").write(i.get("editor_holds", i.get("draft_full") or text) + "\n")
            quiet = "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)" if i.get("editor_stubborn") else "import time; time.sleep(300)"
            i["editor"] = {"pid": spawn(quiet), "path": name, "kind": kind}
    elif key == "ctrl+c" and mode == "claude":
        if not text: s.setdefault("ctrl_c_on_empty", []).append(pid)  # a second one would end Claude
        elif not i.get("ctrl_c_ignored"): i["composer"] = ""; i["draft_full"] = None
    elif key == "Enter" and mode == "claude" and text == "/exit":
        i["composer"] = ""
        if i.get("exit_mode") != "ignores": i["exit_at"] = now + i.get("exit_delay", 0.2)
        for name, body in i.get("then_write", []): open(name, "w").write(body)  # something else that happens while this pane is switched
    elif key == "Enter" and mode == "claude" and text == "/clear":
        i["composer"] = ""
        if not i.get("clear_ignored"): i["clear_at"] = now + 0.3; s["panes"][pid]["agent_status"] = "working"
    elif key == "Enter" and mode == "shell" and text:
        i["composer"] = ""
        s.setdefault("shell_lines", []).append(text)
        launch(pid, text)
    elif key == "Enter" and mode == "claude":
        s.setdefault("submitted", []).append({"pane": pid, "text": text})
    print(json.dumps({"result": {}}))
elif args[:2] == ["pane", "process-info"]:
    pid = args[args.index("--pane") + 1]
    if pid not in s["panes"]: fail("pane_not_found")
    i = s["internal"][pid]
    if i.get("no_process_info"): fail("unsupported")
    found = []
    if i.get("mode") != "shell":
        argv = i.get("argv") or ["claude"]
        found.append({"pid": i.get("claude_pid") or LIVE, "name": "claude", "argv": argv, "cmdline": " ".join(argv)})
    if i.get("editor"):
        argv = [i["editor"]["kind"], i["editor"]["path"]]
        found.append({"pid": i["editor"]["pid"], "name": argv[0], "argv": argv, "cmdline": " ".join(argv)})
    print(json.dumps({"result": {"process_info": {"foreground_processes": found}}}))
elif args[:2] == ["session", "list"]:
    print(json.dumps({"sessions": [{"name": "e2e", "running": True, "default": False}]}))
else:
    sys.stderr.write("fake herdr: unsupported " + " ".join(args) + "\n"); save(); sys.exit(1)
if args[:2] == ["api", "snapshot"] and s.get("interrupt_on_snapshot"):
    s["interrupt_on_snapshot"] -= 1
    interrupt = interrupt or not s["interrupt_on_snapshot"]  # the owner presses Ctrl-C while the panes are read again
save()
if interrupt: os.kill(os.getppid(), signal.SIGINT)
for name in raised: os.kill(os.getppid(), getattr(signal, "SIG" + name))
'''

HERE = Path(__file__).resolve().parent
SRC = HERE / "workspace-organizer.py"
root = Path(tempfile.mkdtemp(prefix="switch-restart-e2e-")).resolve()  # macOS has the temp folder behind a symlink, and the tool shows real paths
print(f"scratch folder (left in place): {root}")
tool = root / "tool"; tool.mkdir()
for name in ("workspace-organizer.py", "claude_config_dirs.py", "claude_account_kit.py", "claude-account-switch.py", "transfer.py"):
    (tool / name).write_text((HERE / name).read_text())
bin_dir = root / "bin"; bin_dir.mkdir(); (bin_dir / "herdr").write_text(FAKE_HERDR); (bin_dir / "herdr").chmod(0o755)
home = root / "home"; home.mkdir()
fm = home / "fm-homes" / "h1"; (fm / "state").mkdir(parents=True); (fm / "data" / "handoffs").mkdir(parents=True); (fm / "bin").mkdir()
work_dir = root / "work"; work_dir.mkdir()
state_path = root / "state.json"
def reap():  # the fake's stand-ins for new Claudes and editors
    try:
        for pid in json.loads(state_path.read_text()).get("spawned", []):
            try: os.kill(pid, 9)
            except OSError: pass
    except (OSError, ValueError): pass
atexit.register(reap)
KEY = "-made-up-project-folder"
GOOD = "# Handoff\n\n## Restart list\n- not needed: nothing running\n"
# The tool's waits are shortened to a fifth and no further: each look at a pane starts the fake herdr anew, and on a loaded machine
# a shorter exit wait (30 s shortened) runs out before the pane was read twice.
env = {k: v for k, v in os.environ.items() if not k.startswith(("HERDR_", "FM_", "FAKE_", "CLAUDE_"))}
env.update({
    "PATH": f"{bin_dir}:{os.environ['PATH']}", "FAKE_STATE": str(state_path), "FAKE_LIVE_PID": str(LIVE.pid),
    "HOME": str(home), "CLAUDE_CONFIG_DIR": str(home / ".claude"), "HERDR_ORGANIZER_OWNER_STATE_DIRS": str(fm / "state"),
    "HERDR_ORGANIZER_HANDOFF_TIMESCALE": "0.2", "XDG_CONFIG_HOME": str(root / "config"), "PYTHONDONTWRITEBYTECODE": "1",
})
CLI = [sys.executable, str(tool / "workspace-organizer.py"), "--session", "e2e"]
ok = lambda m: print("PASS", m)

# ---------------------------------------------------------------- the accounts, the kit and the sessions
accounts = {}
def write_map():
    path = home / ".config" / "conn" / "claude-accounts.json"; path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists(): path.unlink()
    path.write_text(json.dumps({"accounts": {n: {"config_dir": str(f), "kind": k} for n, (f, k) in accounts.items()}})); path.chmod(0o600)
def account(name, kind="personal", folder=None):
    folder = folder or home / f".claude-{name}"
    (folder / "projects").mkdir(parents=True, exist_ok=True)
    accounts[name] = (folder, kind); write_map(); return folder
old_dir = account("old", folder=home / ".claude")
work_account = account("work", "work")
state_hook = home / "hooks" / "herdr-agent-state.sh"; state_hook.parent.mkdir(); state_hook.write_text("# made-up program\n")
skill_source = home / ".agents" / "skills" / "handoff"; skill_source.mkdir(parents=True); (skill_source / "SKILL.md").write_text("made-up skill\n")
KIT = {"version": 1, "reference": "old", "skills": [{"name": "handoff", "source": "~/.agents/skills/handoff", "work_only": False}],
       "hooks": [{"id": "herdr-state", "event": "SessionStart", "matcher": "^(startup|resume|clear)$", "hook": {"type": "command", "command": f"bash '{state_hook}' session", "timeout": 10}, "work_only": False}]}
kit_path = home / ".config" / "conn" / "claude-kit.json"
def write_kit(kit=KIT):
    if kit_path.exists(): kit_path.unlink()
    kit_path.write_text(json.dumps(kit)); kit_path.chmod(0o600)
write_kit()

def run(*args, check=None, extra_env=None):
    r = subprocess.run([*CLI, *args], env={**env, **(extra_env or {})}, capture_output=True, text=True)
    if check is not None: assert r.returncode == check, (args, r.returncode, r.stdout, r.stderr)
    return r
def state(): return json.loads(state_path.read_text())
def save(s):
    new = state_path.with_name(state_path.name + ".test-new")
    new.write_text(json.dumps(s)); os.replace(new, state_path)
def calls(prefix): return [c for c in state()["log"] if c[:len(prefix)] == prefix]
def sid_for(n): return f"{n:08x}-aaaa-4bbb-8ccc-{n:012d}"
def id8(n): return sid_for(n)[:8]
OLD_LOG = "".join(json.dumps({"type": "user" if k % 2 == 0 else "assistant", "message": {"role": "user" if k % 2 == 0 else "assistant", "content": f"made-up line {k}"}}) + "\n" for k in range(4))
def session_log(n, folder=None):
    folder = folder or old_dir
    project = folder / "projects" / KEY; project.mkdir(parents=True, exist_ok=True)
    (project / f"{sid_for(n)}.jsonl").write_text(OLD_LOG)
    return project / f"{sid_for(n)}.jsonl"

def forget_processes():
    """Every old Claude here has the one pid, so an earlier case's record of it goes: a real pid has one record."""
    for folder, _kind in accounts.values():
        record = folder / "sessions" / f"{LIVE.pid}.json"
        if record.exists(): record.unlink()

def pane(pid, n, status="idle", **internal):
    handoff = {"doc_path": str(fm / "data" / "handoffs" / f"doc-{pid.replace(':', '-')}-{n}.md"), "doc_text": GOOD}
    handoff.update(internal.pop("handoff", {}))
    cwd = internal.pop("cwd", str(work_dir))
    entry = {"pane_id": pid, "workspace_id": "w1", "tab_id": "w1:t1", "agent": internal.pop("agent", "claude"), "agent_status": status,
             "cwd": cwd, "foreground_cwd": cwd, "focused": internal.pop("focused", False), "terminal_id": "term-" + pid,
             "agent_session": {"agent": "claude", "kind": "id", "source": "herdr:claude", "value": sid_for(n)}}
    internal.setdefault("new_sid", sid_for(n + 5000))
    internal.setdefault("fresh_sid", sid_for(n + 7000))
    return entry, {"handoff": handoff, **internal}
def world(*panes):
    if state_path.exists(): reap()
    s = {"panes": {}, "internal": {}, "log": [], "last_request": "", "workspaces": [{"workspace_id": "w1", "label": "Ordinary"}],
         "tabs": [{"workspace_id": "w1", "tab_id": "w1:t1", "label": "work"}]}
    for p, i in panes: s["panes"][p["pane_id"]] = p; s["internal"][p["pane_id"]] = i
    save(s)
def ref(pid, n): return f"{pid}:{id8(n)}"
def preview(pane_ref, to, extra=(), extra_env=None):
    r = run("switch-restart", "--json", "--pane", pane_ref, "--to", to, *extra, check=0, extra_env=extra_env); return json.loads(r.stdout)
def execute(pane_ref, to, extra=(), check=None, confirm=None):
    p = preview(pane_ref, to, extra)
    r = run("switch-restart", "--json", "--pane", pane_ref, "--to", to, "--execute", "--confirm", confirm or p["confirm"], *extra, check=check)
    try: out = json.loads(r.stdout)
    except ValueError: out = None
    return r, out
def record_of(out): return out["panes"][0]
def saved_draft(out): return json.loads(Path(out["record"]).read_text())["panes"]["w1:p1"].get("draft")
def typed(): return [c[3] for c in calls(["pane", "send-text"])]
counter = [100]
def fresh(label, kind="personal", n=None, source_dir=None, **pane_kwargs):
    """A pane whose session lives in the old account, and a target account no earlier case touched."""
    counter[0] += 1; n = n or counter[0]
    forget_processes()
    target = account(f"t{n}", kind)
    session_log(n, source_dir)
    sessions = (source_dir or old_dir) / "sessions"; sessions.mkdir(exist_ok=True)
    record = sessions / f"{LIVE.pid}.json"  # the old agent's own pid record: its process is the sleeping child above
    record.write_text(json.dumps({"pid": LIVE.pid, "sessionId": sid_for(n)}))
    pane_kwargs.setdefault("old_record", str(record))
    pane_kwargs.setdefault("config_dir", str(source_dir or old_dir))
    world(pane("w1:p1", n, **pane_kwargs))
    return n, f"t{n}", target

spec = importlib.util.spec_from_file_location("workspace_organizer_for_switch_restart", str(tool / "workspace-organizer.py"))
wo = importlib.util.module_from_spec(spec); spec.loader.exec_module(wo)

# ---------------------------------------------------------------- the parser and the prompt detector (unit level)
args = wo.parser().parse_args(["--session", "e2e", "switch-restart", "--pane", "w1:p1:0b407c12", "--to", "personal", "--fm-home", "/made/up", "--execute", "--confirm", "x"])
assert (args.command, args.pane, args.to, args.fm_home, args.execute, args.source, args.handoff_timeout) == ("switch-restart", "w1:p1:0b407c12", "personal", "/made/up", True, None, 600.0)
ok("the command line parses through the real parser (to, from, fm-home, confirm, timeout)")
RULE = "─" * 119
for text, want in (("a\nsomeone@host work % \n", True), ("a\n~/work ❯ \n", True), ("a\nroot@box:/# \n", True), ("", False),
                   ("a\n➜  proj git:(main) \n", True), ("a\n➜  proj git:(main) ✗ \n", True), ("a\n➜  ~ \n", True), ("a\nme@host proj %    12:30:11\n", True),
                   ("a\n⏺ a reply Claude printed\n", False), ("a\n✻ Crunched for 4s · done 1:19 AM\n", False),
                   (f"x\n{RULE}\n❯\n{RULE}\n  Opus 5.5 | ctx: 6% used\n", False), (f"x\n{RULE}\n  ⏵⏵ auto mode on (shift+tab to cycle)\n", False),
                   ("Resume this session with:\nclaude --resume 12345678\n", False)):
    assert wo.handoff_shell_prompt(text) is want, text
ok("a shell prompt is a last line that is not Claude's own screen (a rule, the footer, a reply marker, the resume hint), whatever it ends with")

def box(line, above=RULE):
    return f"x\r\n{above}\r\n❯ {line}\r\n\x1b[0m\x1b[38;5;244m{RULE}\x1b[0m\r\n  Opus | ctx: 6% used\r\n"
E = "\x1b[0m"
for line, want in ((f"{E}\x1b[2mcommit this{E}", ("empty", "")), (f"{E}\x1b[7mc{E}\x1b[2mommit this{E}", ("empty", "")), (f"{E}\x1b[2;38;5;246mTry \"fix it\"{E}", ("empty", "")),
                   (f"{E}\x1b[38;2;2;2;2mhalf a sentence{E}", ("typed", "half a sentence")), (f"{E}\x1b[38;5;2mhalf{E}", ("typed", "half")), ("half a sentence", ("typed", "half a sentence")),
                   (f"half{E}\x1b[2m a sentence{E}", ("typed", "half")), (f"{E}\x1b[1m\x1b[2mgrey{E}\x1b[22m", ("empty", "")), (f"/exit{E}\x1b[2m and go{E}", ("typed", "/exit")),
                   (f"hal{E}\x1b[7mf{E}", ("typed", "half"))):
    assert wo.handoff_classify(box(line)) == want, (line, wo.handoff_classify(box(line)))
assert wo.handoff_classify(box(f"{E}\x1b[2mgrey{E}", f"{E}\x1b[2m{RULE}{E}")) == ("empty", ""), "a dim rule still frames the box"
assert wo.handoff_classify(f"x\n{RULE}\n❯ commit this\n{RULE}\n") == ("typed", "commit this"), "without styling the words cannot be told apart"
assert wo.handoff_shell_prompt(f"a\r\n{E}\x1b[32msomeone@host{E} work % \r\n") and wo.handoff_limit_menu(f"  What do you want to do?\r\n  {E}\x1b[2m❯ 1. Stop and wait for limit to reset{E}\r\n  {E}\x1b[2mEnter to confirm · Esc to cancel{E}\r\n")
ok("an ANSI read is judged by what is not dim: a grey suggestion is an empty box, other colours are typed text, and menus and prompts read the same")

# ---------------------------------------------------------------- the launch options that are carried, and the draft the editor holds
argv = ["claude", "an old first prompt", "--model", "opus", "--add-dir", "/a", "/b c", "--resume", "abc", "--dangerously-skip-permissions", "--fork-session", "--settings={\"x\": 1}",
        "--session-id", "x", "-c", "--from-pr", "--verbose", "--made-up", "value", "--permission-mode", "plan", "--append-system-prompt", "a\nb"]
assert wo.switch_launch_options(argv) == (["--model", "opus", "--add-dir", "/a", "/b c", "--dangerously-skip-permissions", "--settings={\"x\": 1}", "--verbose", "--permission-mode", "plan"],
                                          ["--model", "--add-dir", "--dangerously-skip-permissions", "--settings", "--verbose", "--permission-mode"],
                                          ["--made-up", "--append-system-prompt"]), wo.switch_launch_options(argv)
assert wo.switch_launch_options(["claude", "--model", "opus", "--", "--not-an-option"]) == (["--model", "opus"], ["--model"], [])
assert wo.switch_launch_options(["claude", "--append-system-prompt", "- keep it=short"])[1] == ["--append-system-prompt"]  # a value is never a name
# A value that starts with a dash after an option not known here is not told apart from an option, so only words shaped like one are ever named.
assert wo.switch_launch_options(["claude", "--some-new-flag", "- made up words of a value", "-made-up-words", "--model", "opus"]) == (
    ["--model", "opus"], ["--model"], ["--some-new-flag", "a word that is not an option name"])
assert wo.handoff_process_argv({"argv": ["/usr/bin/node", "/x/claude", "--model", "opus"]}) == ["/x/claude", "--model", "opus"]
sly = "echo \x1b]52;c;aGk=\x07\x1b[2K done\u202e"
asked = [{"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "made-up", "name": "Bash\x1b[1m", "input": {"command": sly}}]}}]
assert wo.handoff_pending_tool(asked) == "Bash[1m: echo ]52;c;aGk=[2K done", repr(wo.handoff_pending_tool(asked))
drawn = "─────────────\nBash command \x07\x9b2J\n  made-up\n\n Do you want to proceed?\n ❯ 1. Yes\n"
assert wo.handoff_permission_prompt(drawn) == "Bash command 2J: made-up", repr(wo.handoff_permission_prompt(drawn))
assert wo.handoff_process_argv({"cmdline": "claude --name 'a b'"}) == ["claude", "--name", "a b"]
assert wo.switch_launch_command(home / ".claude-x", None, ["--add-dir", "/b c"]) == f"CLAUDE_CONFIG_DIR={shlex.quote(str(home / '.claude-x'))} claude --add-dir '/b c'"
ok("the fresh Claude gets the old one's launch options, without the first prompt, whatever resumed it, unknown options and control characters")
assert wo.switch_draft_from_file("half a sentence", "half a sentence\n") == "half a sentence"
assert wo.switch_draft_from_file("see [Pasted text #1 +4 lines] and go", "see a\nb\nc\nd\ne and go\n") == "see a\nb\nc\nd\ne and go"
ABOVE = "# ─── Claude's last response (for reference; removed on save) ───"  # the two lines Claude 2.1.357 writes around the reply
BELOW = "# ─── Write your reply below this line " + "─" * 26
assert wo.switch_draft_from_file("fix the bug", f"{ABOVE}\n# Done.\n#\n# Two files.\n{BELOW}\n\nfix the bug\n") == "fix the bug"
assert wo.switch_draft_from_file("fix the bug", f"{ABOVE}\n# Done.\nfix the bug\n") is None  # with no closing line, where the draft starts is not known
NOTE = "# Title of the note\n\n## Part one\nline a\nline b"  # its own `#` lines are the draft's
assert wo.switch_draft_from_file("[Pasted text #1 +4 lines]", NOTE + "\n") == NOTE
assert wo.switch_draft_from_file("see [Pasted text #1 +4 lines]", f"{ABOVE}\n# ok\n{BELOW}\n\nsee {NOTE}\n") == f"see {NOTE}"
assert wo.switch_draft_from_file("# a heading", "# a heading\nand text\n") == "# a heading\nand text"
assert wo.switch_draft_from_file("something else", "half a sentence\n") is None and wo.switch_draft_from_file("x", "") is None
ok("the draft is the editor file's text, pasted blocks and all, without the reply shown above it, and only when the box shows it")

# ---------------------------------------------------------------- the preview
n, to, target = fresh("preview")
before = state()
p = preview(ref("w1:p1", n), to)
assert p["mode"] == "preview" and p["refused"] is None and p["confirm"] == f"switch-restart:e2e:w1:p1:{id8(n)}:{to}", p
assert p["switch"]["from"] == "old" and p["switch"]["state"] == "ready" and p["switch"]["kit"]["missing"] == ["herdr-state", "handoff"] or sorted(p["switch"]["kit"]["missing"]) == ["handoff", "herdr-state"], p["switch"]
assert sid_for(n) not in json.dumps(p), "the full session id is never printed"
assert typed() == [] and calls(["agent", "prompt"]) == [] and not (target / "settings.json").exists() and not (target / "projects" / KEY).exists()
assert {c[0] for c in state()["log"]} <= {"api", "pane", "agent"} and not calls(["pane", "send-keys"])
ok("the preview names the confirm string and the kit, prints no full session id, and types and writes nothing")
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
for words in ("Preview only. Re-run with --execute --confirm", "A handoff is written on account 'old', then a fresh Claude", f"This shares the session's history with account {to!r}.", "Ordinary / work (w1:p1)"):
    assert words in r.stdout, (words, r.stdout)
assert p["path"] == "handoff" and p["label"] == "Ordinary / work" and p["draft"] is False
ok("the text preview names the session by space and tab, says which way it goes, that the history is shared, and how to run it")
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--execute", check=1); assert "requires --confirm" in r.stderr and typed() == []
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", "wrong", check=1); assert typed() == []
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--confirm", p["confirm"], check=1); assert "--confirm only applies" in r.stderr
ok("--execute without the confirm string, with a wrong one, or --confirm alone is refused with nothing typed")

# ---------------------------------------------------------------- refusals the preview and the run share with handoff-restart
for label, kwargs, reason in (("focused", {"focused": True}, "focused"), ("working", {"status": "working"}, "working"), ("not Claude", {"agent": "codex"}, "not_claude"),
                              ("input box holds a slash command", {"composer": "/half"}, "composer_not_empty"), ("dialog open", {"mode": "claude", "dialog": True}, "dialog_open")):
    n, to, target = fresh(label, **kwargs)
    p = preview(ref("w1:p1", n), to)
    assert p["refused"]["reason"] == reason, (label, p["refused"])
    r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1)
    assert typed() == [] and calls(["agent", "prompt"]) == [] and not (target / "projects" / KEY).exists(), label
ok("a focused, working, non-Claude, half-commanded or dialog pane is refused, and --execute types and copies nothing")
n, to, target = fresh("moved"); r = run("switch-restart", "--json", "--pane", f"w1:p1:{id8(n + 1)}", "--to", to, check=0); assert json.loads(r.stdout)["refused"]["reason"] == "session_moved"; ok("a pane that holds another session is refused (session_moved)")

# ---------------------------------------------------------------- the guard covers the whole chain
n, to, target = fresh("guard", kind="personal", source_dir=work_account)
p = preview(ref("w1:p1", n), to)
assert p["refused"]["reason"] == "switch_refused" and "work account" in p["refused"]["detail"] and "cannot be overridden" in p["refused"]["detail"], p["refused"]
r = run("switch-restart", "--json", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1)
out = json.loads(r.stdout)
assert out["panes"] == [] and out["refused"][0]["reason"] == "switch_refused" and typed() == [] and not (target / "projects" / KEY).exists() and not (target / "settings.json").exists()
assert not any(a.startswith("--") and "override" in a for a in run("--help").stdout.split())
ok("a work session switched to a personal account is refused by the switch tool's own guard before /exit is typed: nothing typed, copied or applied")
n, to, target = fresh("work to work", kind="work", source_dir=work_account)
assert preview(ref("w1:p1", n), to)["refused"] is None; ok("a work session may go to another work account")

# ---------------------------------------------------------------- the target must hold what the chain needs
n, to, target = fresh("no kit")
kit_path.unlink()
p = preview(ref("w1:p1", n), to)
assert p["refused"]["reason"] == "chain_not_ready" and "handoff skill" in p["refused"]["detail"] and "init --from" in p["refused"]["detail"], p["refused"]
r = run("switch-restart", "--json", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1); assert typed() == []
ok("with no kit file and a target that lacks the handoff skill and the Herdr state hook, nothing is typed")
(target / "skills").mkdir(); (target / "skills" / "handoff").symlink_to(skill_source)
(target / "settings.json").write_text(json.dumps({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": f"bash '{state_hook}' session"}]}]}}, indent=2) + "\n")
assert preview(ref("w1:p1", n), to)["refused"] is None; ok("a target that already holds both needs no kit file")
write_kit()
n, to, target = fresh("bad kit"); kit_path.chmod(0o666)
p = preview(ref("w1:p1", n), to); assert p["refused"]["reason"] == "chain_not_ready" and "can be written by other users" in p["refused"]["detail"], p["refused"]; kit_path.chmod(0o600)
ok("a kit file the tool cannot use stops the chain at the preview")

# ---------------------------------------------------------------- a settings file that is a link is never rewritten, so the kit cannot add what the chain needs
n, to, target = fresh("settings link")
real_settings = root / f"real-settings-{n}.json"; real_settings.write_text("{}\n"); (target / "settings.json").symlink_to(real_settings)
p = preview(ref("w1:p1", n), to)
assert p["refused"]["reason"] == "chain_not_ready" and "is a link" in p["refused"]["detail"] and "Herdr state hook" in p["refused"]["detail"], p["refused"]
assert p["switch"]["kit"]["blocked"] == ["herdr-state"] and "herdr-state" not in p["switch"]["kit"]["missing"]
r = run("switch-restart", "--json", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert typed() == [] and not (target / "projects" / KEY).exists() and real_settings.read_text() == "{}\n"
ok("a target whose settings.json is a link is refused at the preview, with the reason, before /exit is typed")

# ---------------------------------------------------------------- the whole chain: handoff on the old account, then a fresh Claude on the target
def request_text(doc): return f'Read {doc} and continue. First start every entry under "## Restart list" again.'
def doc_of(pane_id="w1:p1"): return state()["internal"][pane_id]["handoff"]["doc_path"]
def launch_line(target, doc=None, options=(), fm_home=None):
    words = " ".join(["claude", *(shlex.quote(word) for word in options)])
    if fm_home: words = f"FM_HOME={shlex.quote(fm_home)} {words}"
    return f"(unset CLAUDE_CONFIG_DIR; {words})" if target == old_dir else f"CLAUDE_CONFIG_DIR={shlex.quote(str(target))} {words}"
def steps():
    found = [c for c in state()["log"] if c[:2] in (["pane", "send-text"], ["pane", "send-keys"], ["agent", "prompt"])]
    return [c[3] if c[1] in ("send-text", "send-keys") else c[3].split()[0] for c in found]
def untouched(out=None):
    s = state()
    assert not s.get("keys_on_account") and not s.get("keys_on_permission") and not s.get("enter_on_menu") and not s.get("unwrapped_newline") and not s.get("ctrl_c_on_empty")

n, to, target = fresh("happy path", argv=["claude", "--model", "opus", "--add-dir", "/made/up/a", "--dangerously-skip-permissions", "--mystery"])
p = preview(ref("w1:p1", n), to)
assert p["launch_options"] == ["--model", "--add-dir", "--dangerously-skip-permissions"] and p["left_out_options"] == ["--mystery"] and "opus" not in json.dumps(p), p
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert "Launch options carried over: --model, --add-dir, --dangerously-skip-permissions." in r.stdout and "Not carried over, since they are not known here: --mystery." in r.stdout
ok("the preview names the launch options that are carried and the ones that are not, never their values")
r, out = execute(ref("w1:p1", n), to, check=0)
rec = record_of(out)
sid, new = sid_for(n), sid_for(n + 7000)
assert rec["state"] == "sent" and rec["account"] == to and rec["id8_after"] == new[:8] and out["sent"] == 1 and out["resume_lines"] == [] and rec["label"] == "Ordinary / work", rec
command = launch_line(target, options=["--model", "opus", "--add-dir", "/made/up/a", "--dangerously-skip-permissions"])
assert typed() == ["/exit", command], typed()
assert steps() == ["/handoff", "/exit", "Enter", command, "Enter", "Read"], steps()
assert [a["account"] for a in state()["asked"]] == [str(old_dir)] and state()["launches"][0]["config"] == str(target)
assert [c[3].split()[0] for c in calls(["agent", "prompt"])] == ["/handoff", "Read"] and not state().get("submitted")
assert state()["first_messages"] == [{"pane": "w1:p1", "text": request_text(doc_of()), "account": str(target)}], state()["first_messages"]
ok("the handoff is written on the old account, then /exit, then one line that starts a fresh Claude on the target, which is then told to read the document")
log_old = old_dir / "projects" / KEY / f"{sid}.jsonl"
assert log_old.read_text().startswith(OLD_LOG) and not (target / "projects" / KEY / f"{sid}.jsonl").exists() and "copied" not in rec
assert request_text(rec["document"]) in json.loads((target / "projects" / KEY / f"{new}.jsonl").read_text().splitlines()[0])["message"]["content"]
settings = json.loads((target / "settings.json").read_text())
assert list(settings) == ["hooks"] and os.readlink(target / "skills" / "handoff") == str(skill_source)
assert rec["kit_state"] == "applied" and sorted(rec["kit_added"]) == ["handoff", "herdr-state"]
untouched()
ok("nothing is copied or resumed, no question is answered, and the kit is applied to the target before the old session is stopped")
record_path = Path(out["record"]); assert stat.S_IMODE(os.stat(record_path).st_mode) == 0o600
record = json.loads(record_path.read_text())
assert record["kind"] == "switch-restart" and record["to"] == to and record["from"] == "old"
state_text = "".join(f.read_text(errors="replace") for f in (root / "config").rglob("*") if f.is_file()) + "".join(f.read_text(errors="replace") for f in tool.rglob("state/**/*") if f.is_file()) + json.dumps(out)
assert sid not in state_text and new not in state_text and "made-up line" not in state_text and "HANDOFF_DOC" not in state_text.replace(rec["document"], "") and "opus" not in state_text
ok("the run record is private (0600) and holds no full session id, no transcript text and no launch option value")
r2 = run("switch-restart", "--json", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert json.loads(r2.stdout)["refused"] is not None  # the pane holds the new session now
ok("after the chain the same pane reference no longer names the session (it is the new one)")

# ---------------------------------------------------------------- a grey suggestion is not typed text
n, to, target = fresh("suggestion", suggestion="commit this")
assert preview(ref("w1:p1", n), to)["refused"] is None, preview(ref("w1:p1", n), to)["refused"]
r, out = execute(ref("w1:p1", n), to, check=0)
assert record_of(out)["state"] == "sent" and "ctrl+g" not in steps() and not state().get("pasted"), record_of(out)
assert all(c[-2:] == ["--format", "ansi"] for c in calls(["agent", "read"]) + calls(["pane", "read"]))
ok("an empty box that shows Claude's grey suggestion is empty: the pane is switched, and nothing is carried or cleared")

# ---------------------------------------------------------------- a real draft is carried over, not sent
n, to, target = fresh("draft", composer="half a sentence, not yet sent")
p = preview(ref("w1:p1", n), to)
assert p["refused"] is None and p["draft"] is True and "half a sentence" not in json.dumps(p)
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert "The draft in its input box is carried over, not sent." in r.stdout and "half a sentence" not in r.stdout and typed() == [] and not calls(["pane", "send-keys"])
ok("a pane with a draft is accepted, the preview says the draft is carried and not sent, and shows none of it")
r, out = execute(ref("w1:p1", n), to, check=0); rec = record_of(out)
assert "half a sentence" not in r.stdout and json.loads(Path(out["record"]).read_text())["panes"]["w1:p1"]["draft"] == "half a sentence, not yet sent"
assert rec["state"] == "sent" and "draft" not in rec and rec["draft_pasted"] is True, rec
assert rec["draft_read_typed_at"] and rec["draft_clear_typed_at"] and rec["draft_paste_typed_at"], rec  # one field for each thing typed
command, pasted = launch_line(target), "\x1b[200~half a sentence, not yet sent\x1b[201~"
assert steps() == ["ctrl+g", "ctrl+c", "/handoff", "/exit", "Enter", command, "Enter", "Read", pasted], steps()
assert state()["asked"][0]["composer"] == "" and state()["internal"]["w1:p1"]["composer"] == "half a sentence, not yet sent"
assert state()["pasted"][0]["fresh"] is True and not state().get("submitted") and state()["internal"]["w1:p1"]["editor"] is None
assert stat.S_IMODE(os.stat(out["record"]).st_mode) == 0o600 and "half a sentence" not in r.stderr
untouched()
ok("the draft is read through Ctrl+G, saved, the editor ended and the box cleared before the handoff, then pasted into the new session without Enter")
full = "first line\nsecond line\nthird line\nfourth line\nfifth line"
n, to, target = fresh("pasted draft", composer="see [Pasted text #1 +4 lines] please", draft_full=f"see {full} please", editor_stubborn=True)
r, out = execute(ref("w1:p1", n), to, check=0); rec = record_of(out)
assert rec["state"] == "sent" and saved_draft(out) == f"see {full} please" and rec["draft_pasted"] is True, rec
assert state()["pasted"][0]["text"] == f"see {full} please" and not state().get("unwrapped_newline") and state()["internal"]["w1:p1"]["editor"] is None
ok("a draft with a pasted block is carried in full, in one bracketed paste, and an editor that ignores SIGTERM is still ended")
note = "# Title of the note\n\n## Part one\nline a\nline b\nline c"
n, to, target = fresh("pasted note", composer="[Pasted text #1 +5 lines]", draft_full=note)
r, out = execute(ref("w1:p1", n), to, check=0); rec = record_of(out)
assert rec["state"] == "sent" and state()["pasted"][0]["text"] == note and json.loads(Path(out["record"]).read_text())["panes"]["w1:p1"]["draft"] == note, rec
ok("a pasted note keeps its `#` lines: they are the draft's own")
for label, kwargs, reason, keys in (
        ("image", {"composer": "look at [Image #1]"}, "draft_image", []),
        ("image in the file", {"composer": "look at [Pasted text #1 +4 lines]", "draft_full": "look at [Image #2]"}, "draft_image", ["ctrl+g"]),
        ("no editor", {"composer": "a draft", "editor_kind": "none"}, "draft_unreadable", ["ctrl+g"]),
        ("another editor", {"composer": "a draft", "editor_kind": "code"}, "draft_unreadable", ["ctrl+g"]),
        ("another file", {"composer": "a draft", "editor_holds": "something else"}, "draft_unreadable", ["ctrl+g"]),
        ("a turn starts", {"composer": "a draft", "work_after_editor": True}, "working", ["ctrl+g"]),  # Ctrl+C would interrupt the turn
        ("ctrl+c does nothing", {"composer": "a draft", "ctrl_c_ignored": True}, "draft_not_cleared", ["ctrl+g", "ctrl+c"])):
    n, to, target = fresh(label, **kwargs)
    p = preview(ref("w1:p1", n), to)
    if label == "image":
        assert p["refused"]["reason"] == "draft_image" and "cannot be carried" in p["refused"]["detail"], p
    r, out = execute(ref("w1:p1", n), to, check=1)
    assert [c[3] for c in calls(["pane", "send-keys"])] == keys and typed() == [] and not calls(["agent", "prompt"]) and not (target / "settings.json").exists(), (label, steps())
    assert state()["internal"]["w1:p1"]["composer"] == kwargs["composer"], label
    if label != "image": assert record_of(out)["reason"] == reason, (label, record_of(out))
ok("a draft that holds an image, or that cannot be read or cleared, leaves the session alone with the box as it was")
n, to, target = fresh("slash", composer="/half")
assert preview(ref("w1:p1", n), to)["refused"]["reason"] == "composer_not_empty"; ok("a half typed slash command is still refused, not carried")
n, to, target = fresh("draft lost", composer="keep me", swallow_paste=True)
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["state"] == "sent" and rec["draft_pasted"] is False and saved_draft(out) == "keep me" and out["sent"] == 1
assert "was not pasted back" in rec["note"] and out["record"] in rec["note"] and "keep me" not in rec["note"]
ok("a draft the new session does not show is reported with where it is saved, and the exit status is 1")
n, to, target = fresh("draft after a stop", composer="keep me too", exit_mode="ignores")
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "no_shell_prompt" and not state().get("pasted") and rec["draft_pasted"] is False and saved_draft(out) == "keep me too", rec
assert out["record"] in rec["note"] and out["record"] in out["resume_lines"][-1] and "keep me too" not in r.stdout, (rec, out["resume_lines"])
ok("a run that stops after clearing the box says where the draft is saved")
n, to, target = fresh("interrupted paste", composer="keep me still", interrupt_on_paste=True)
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert out["interrupted"] is True and rec["state"] == "sent" and rec["draft_pasted"] is False and saved_draft(out) == "keep me still", (out, r.stderr)
assert "Interrupted while its draft was being put back" in rec["note"] and out["record"] in rec["note"] and "keep me still" not in r.stdout + r.stderr, rec
ok("a Ctrl-C while the draft is put back still ends with the result, which says where the draft is saved")

# ---------------------------------------------------------------- an account that cannot answer: copy, resume with the question turned off, restart
def resume_line(target, n, options=()):
    words = " ".join([f"CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1 claude --resume {sid_for(n)}", *(shlex.quote(word) for word in options)])
    return f"(unset CLAUDE_CONFIG_DIR; {words})" if target == old_dir else f"CLAUDE_CONFIG_DIR={shlex.quote(str(target))} {words}"
for label, kwargs, before_resume, why in (
        ("limit menu at the start", {"limit_menu": True, "status": "blocked"}, ["escape", "/exit", "Enter"], "its usage limit is reached"),
        ("limit reached by the request", {"handoff": {"limit_after_prompt": True}}, ["/handoff", "escape", "/exit", "Enter"], "its usage limit is reached"),
        ("an API error", {"handoff": {"api_error_first": True}}, ["/handoff", "/exit", "Enter"], "its turn ended in an API error")):
    n, to, target = fresh(label, **kwargs)
    r, out = execute(ref("w1:p1", n), to, check=0); rec = record_of(out)
    line = resume_line(target, n)
    assert rec["state"] == "sent" and rec["copied"] is True and rec.get("old_account_cannot_answer") == why, (label, rec)
    assert rec.get("limit_menu_at_start") is (True if label == "limit menu at the start" else None), (label, rec)
    tail = steps()
    assert tail[:len(before_resume) + 2] == before_resume + [line, "Enter"] and tail[len(before_resume) + 2:-1][:3] == ["/handoff", "/clear", "Enter"] and tail[-1].split()[0] == "Read", (label, tail)
    assert state()["asked"][-1]["account"] == str(target) and (target / "projects" / KEY / f"{sid_for(n)}.jsonl").read_text().startswith(OLD_LOG)
    assert not state()["internal"]["w1:p1"].get("account_dialog")
    untouched()
ok("when the old account cannot answer (limit menu, limit on the request, API error) the session is copied, resumed and restarted, and the account question is never shown or answered")
n, to, target = fresh("limit preview", limit_menu=True, status="blocked")
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert "It is on the usage-limit menu, so account 'old' cannot answer" in r.stdout and f"This shares the session's history with account {to!r}." in r.stdout
assert preview(ref("w1:p1", n), to)["path"] == "copy"
ok("the preview says when a session goes the copy way")
flags = ["--model", "opus", "--dangerously-skip-permissions", "--add-dir", "/made/up/a b"]
n, to, target = fresh("options on the copy way", limit_menu=True, status="blocked", argv=["claude", "an old first prompt", *flags])
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert "Launch options carried over: --model, --dangerously-skip-permissions, --add-dir." in r.stdout, r.stdout
assert "launch options: --model, --dangerously-skip-permissions, --add-dir" in run("switch-bulk", "--pane", ref("w1:p1", n), "--to", to, check=0).stdout
r, out = execute(ref("w1:p1", n), to, check=0)
assert record_of(out)["state"] == "sent" and typed()[1] == resume_line(target, n, flags) and state()["launches"][0]["argv"][3:] == flags, (typed(), state()["launches"])
ok("a session that is copied is resumed with the launch options it had")
n, to, target = fresh("draft and limit", handoff={"limit_after_prompt": True}, composer="carry me across")
r, out = execute(ref("w1:p1", n), to, check=0); rec = record_of(out)
assert rec["state"] == "sent" and rec["draft_pasted"] is True and state()["internal"]["w1:p1"]["composer"] == "carry me across" and len(state()["pasted"]) == 1, rec
ok("a draft is carried on the copy way too, into the box of the restarted session")

# ---------------------------------------------------------------- stops, each leaving the pane alone with the line that carries on by hand
def stop_case(label, internal, reason, typed_want, lines_want=None, **kw):
    n, to, target = fresh(label, **internal)
    r, out = execute(ref("w1:p1", n), to, check=1, **kw)
    rec = record_of(out)
    assert rec["state"] == "needs_you" and rec["reason"] == reason, (label, rec)
    assert typed() == typed_want(n, target) if callable(typed_want) else typed() == typed_want, (label, typed())
    assert len(calls(["pane", "send-text"])) == len(typed()) and len(set(typed())) == len(typed()), "nothing is typed twice"
    if lines_want: assert any(lines_want(n, target, to) in line for line in out["resume_lines"]), (label, out["resume_lines"])
    untouched()
    return n, to, target, out, rec
n, to, target, out, rec = stop_case("the old agent ignores /exit", {"exit_mode": "ignores"}, "no_shell_prompt", ["/exit"], lambda n, t, to: "/exit was typed and may have run")
assert rec["step"] == "stop_agent" and len(out["resume_lines"]) == 1 and launch_line(target) in out["resume_lines"][0] and out["resume_lines"][0].startswith("Ordinary / work (w1:p1): ")
ok("an agent that ignores /exit: /exit typed once, no start line, and the hand line names the session by space and tab and holds the start line")
n, to, target, out, rec = stop_case("a prompt on screen while the old agent still runs", {"exit_mode": "prompt_but_alive"}, "no_shell_prompt", ["/exit"]); ok("a prompt on screen is not enough: while the old agent's pid record is still live nothing more is typed")
n, to, target, out, rec = stop_case("a pane replaced after the exit", {"replace_terminal": True}, "session_moved", ["/exit"]); assert rec["step"] == "stop_agent"; ok("a pane whose terminal is not the one the plan saw after /exit is never typed into: session_moved")
n, to, target = fresh("zsh prompt", prompt_text="➜  proj git:(main) ✗ ")
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent"; ok("a prompt that ends in a branch and a symbol is a prompt: the chain goes through")
n, to, target, out, rec = stop_case("the pane closes", {"exit_mode": "closes"}, "pane_closed", ["/exit"]); ok("a pane that closes after /exit stops the run: nothing more typed")
n, to, target, out, rec = stop_case("no prompt", {"exit_mode": "no_prompt"}, "no_shell_prompt", ["/exit"]); ok("a pane that shows no shell prompt after /exit stops the run: nothing more typed")
n, to, target = fresh("kit refused")
s = state(); s["internal"]["w1:p1"]["on_prompt_write"] = {"path": str(target / "settings.json"), "text": "{broken"}; save(s)  # the file turns bad while the handoff is written
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "kit_not_applied" and typed() == [] and (target / "settings.json").read_text() == "{broken"
assert any("nothing was stopped" in line and doc_of() in line for line in out["resume_lines"]), out["resume_lines"]
ok("a target the kit cannot prepare stops the run before /exit: the old session keeps running and the hand line names its handoff")
n, to, target, out, rec = stop_case("started under another account", {"record_dir": str(home / ".claude-elsewhere"), "composer": "a private draft"}, "started_elsewhere",
                                    lambda n, t: ["/exit", launch_line(t)], lambda n, t, to: "runs under another account and was given nothing")
assert not state().get("first_messages") and not state().get("pasted") and rec["draft_pasted"] is False and ".claude-elsewhere" in rec["detail"], (rec, state().get("first_messages"))
ok("a Claude that comes up under another account than the target (an alias can do that) is given neither the handoff nor the draft")
n, to, target, out, rec = stop_case("focus taken at the start", {"focus_after_launch": True}, "focused", lambda n, t: ["/exit", launch_line(t)], lambda n, t, to: "it was not given its handoff. Once Claude is in that pane")
assert not state().get("first_messages") and "prompt_sent_at" not in rec; ok("a fresh session the owner focuses is not sent its handoff: the hand line says what to type")
n, to, target, out, rec = stop_case("the start line fails", {"launch_mode": "dies"}, "start_not_confirmed", lambda n, t: ["/exit", launch_line(t)]); ok("a start line that does not bring Claude up stops the run")
assert not state().get("first_messages")
n, to, target, out, rec = stop_case("the first message is not taken", {"launch_mode": "silent"}, "start_not_confirmed", lambda n, t: ["/exit", launch_line(t)], lambda n, t, to: "may not have arrived"); ok("an idle Claude whose log does not hold the document has not taken its first message")
assert request_text(doc_of()) in out["resume_lines"][0], out["resume_lines"]
n, to, target, out, rec = stop_case("the first message fails to send", {"prompt_fails": True}, "herdr_error", lambda n, t: ["/exit", launch_line(t)], lambda n, t, to: "may not have arrived")
assert request_text(doc_of()) in out["resume_lines"][0] and "was sent its handoff" not in out["resume_lines"][0], out["resume_lines"]
ok("a first message that was not seen to be taken is not reported as given, and the hand line holds the words to type")
n, to, target, out, rec = stop_case("another account's Claude shows up after the send", {"launch_mode": "silent", "then_runs_under": str(home / ".claude-elsewhere")}, "started_elsewhere",
                                    lambda n, t: ["/exit", launch_line(t)], lambda n, t, to: "runs under another account")
assert "may not have arrived" not in out["resume_lines"][0] and "/exit it" in out["resume_lines"][0] and request_text(doc_of()) in out["resume_lines"][0], out["resume_lines"]
ok("a Claude under another account that shows up after the send is named by the hand line, which says to leave it before typing")
def conflicting(n, target):
    (target / "projects" / KEY).mkdir(parents=True)
    (target / "projects" / KEY / f"{sid_for(n)}.jsonl").write_text(json.dumps({"type": "user", "uuid": "made-up", "message": {"role": "user", "content": "other"}}) + "\n")
def put_back(out, r, label):
    rec = record_of(out)
    assert rec["state"] == "needs_you" and "/exit" not in typed() and rec["draft_pasted"] is True, (label, rec, typed())
    assert state()["internal"]["w1:p1"]["composer"] == "keep me here" and [x["fresh"] for x in state()["pasted"]] == [False] and not state().get("submitted"), (label, state().get("pasted"))
    assert "draft" not in rec.get("note", "") and not any("draft" in line for line in out["resume_lines"]) and "keep me here" not in r.stdout + r.stderr, (label, rec, out["resume_lines"])
for label, internal, reason, clash in (
        ("draft, no marker", {"handoff": {"write_marker": False}}, "no_handoff_marker", False),
        ("draft, kit refused", {}, "kit_not_applied", False),
        ("draft, copy refused", {"handoff": {"api_error_first": True}}, "copy_refused", True)):
    n, to, target = fresh(label, composer="keep me here", **internal)
    if clash: conflicting(n, target)
    if reason == "kit_not_applied":
        s = state(); s["internal"]["w1:p1"]["on_prompt_write"] = {"path": str(target / "settings.json"), "text": "{broken"}; save(s)
    r, out = execute(ref("w1:p1", n), to, check=1); assert record_of(out)["reason"] == reason, (label, record_of(out))
    put_back(out, r, label)
ok("a pane that stops before /exit gets its draft back in the old session's box, without Enter")
n, to, target = fresh("draft under a dialog", composer="keep me here", handoff={"permission": True})
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "blocked" and not state().get("pasted") and rec["draft_pasted"] is False and saved_draft(out) == "keep me here", rec
for said in (rec["note"], out["resume_lines"][-1]):
    assert out["record"] in said and "paste it by hand" in said and "resume message" not in said, said
ok("a draft that cannot go back into the old session is reported with where it is saved, with no resume message to wait for")

for label, internal, extra in (
        ("draft, first message fails", {"prompt_fails": True}, None),
        ("draft, never given its handoff", {"launch_mode": "busy"}, None),
        ("draft, copy way, /clear unconfirmed", {"handoff": {"limit_after_prompt": True}, "clear_ignored": True}, "/clear was typed")):
    n, to, target = fresh(label, composer="do not send me yet", **internal)
    r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
    assert rec["state"] != "sent" and not state().get("pasted") and state()["internal"]["w1:p1"]["composer"] == "", (label, rec, state().get("pasted"))
    message = [line for line in out["resume_lines"] if request_text(doc_of()) in line]
    assert message and (extra is None or extra in message[0]), (label, out["resume_lines"])
    for said in (rec["note"], out["resume_lines"][-1]):
        assert out["record"] in said and "paste it after typing the resume message" in said, (label, said)
    assert saved_draft(out) == "do not send me yet" and "do not send me yet" not in r.stdout + r.stderr, label
ok("a pane whose message was not delivered gets no draft in its box: the hand lines say where it is saved and to paste it after the message")
n, to, target = fresh("idle start", launch_mode="idle")
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent"; ok("a fresh Claude that already answered and is idle counts when its log holds the document")
n, to, target = fresh("herdr behind", herdr_stale=True)
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent" and record_of(out)["id8_after"] == id8(n + 7000); ok("the new session is read from the pane's process, so a Herdr id that is behind does not stop the run")
n, to, target = fresh("trust", launch_mode="trust")
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "blocked" and typed() == ["/exit", launch_line(target)] and [c[3] for c in calls(["pane", "send-keys"])] == ["Enter", "Enter"], (rec, steps())
ok("a fresh Claude that asks a question (folder trust) stops the run, and no key answers it")
copy_way = {"limit_menu": True, "status": "blocked"}
n, to, target, out, rec = stop_case("resumed under another account", {**copy_way, "record_dir": str(home / ".claude-elsewhere")}, "resume_not_idle", lambda n, t: ["/exit", resume_line(t, n)])
assert "/clear" not in typed() and not calls(["agent", "prompt"]); ok("a copied session that does not come up under the target account is never handed off: the resume line was typed once and nothing after it")
n, to, target, out, rec = stop_case("resume blocked", {**copy_way, "resume_mode": "blocked"}, "blocked", lambda n, t: ["/exit", resume_line(t, n)]); ok("a resumed session that waits at a dialog stops the run")
n, to, target, out, rec = stop_case("no marker after the resume", {**copy_way, "handoff": {"write_marker": False}}, "no_handoff_marker", lambda n, t: ["/exit", resume_line(t, n)])
assert rec["state"] == "needs_you" and rec["copied"] is True; ok("a handoff that ends with no marker stops after the switch, with /clear never typed")
n, to, target, out, rec = stop_case("no marker on the old account", {"handoff": {"write_marker": False}}, "no_handoff_marker", [])
assert rec["detail"].startswith("read ") and str(old_dir) in rec["detail"] and sid_for(n) not in rec["detail"]; ok("with no marker the old session is left running, and the stop says which account's log was read")
n, to, target, out, rec = stop_case("focus taken after the exit", {"focus_after_exit": True}, "focused", ["/exit"], lambda n, t, to: "run: ")
assert "resume_typed_at" not in rec; assert any("type: Read " in line for line in out["resume_lines"]), out["resume_lines"]
ok("a pane the owner focuses while the old agent exits is never typed into again: the hand line holds the start line and what to type then")
n, to, target, out, rec = stop_case("focus taken after the exit, copy way", {**copy_way, "focus_after_exit": True}, "focused", ["/exit"], lambda n, t, to: f"claude --resume {sid_for(n)}")
assert rec["copied"] is True; ok("on the copy way the hand line holds the resume line")

# ---------------------------------------------------------------- the reply is late, the session asks for permission, the log is large
n, to, target = fresh("late reply", handoff={"reply_after": 1.5})
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent", record_of(out)
ok("a reply that lands after the prompt call returns is waited for while the pane works")
n, to, target = fresh("large turn", handoff={"result_bytes": 1_500_000})
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent", record_of(out)
ok("a handoff turn longer than the first window of the log is still read")
for label, extra in (("permission", {}), ("permission not drawn", {"prompt_undrawn": True})):
    n, to, target = fresh(label, handoff={"permission": True, **extra})
    r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
    assert rec["reason"] == "blocked" and "Bash: git -C /tmp/x status --short" in rec["note"] and "Nothing was answered for you." in rec["note"], rec
    assert typed() == [] and not calls(["pane", "send-keys"]) and "git -C" not in Path(out["record"]).read_text()
    untouched()
ok("a session that stops on a permission prompt is left alone, and the command it waits on is named on the terminal, not in the record")

# ---------------------------------------------------------------- one run at a time
@contextmanager
def another_run():
    path = tool / "state" / "workspace-organizer" / "batch-run.lock"
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        yield
n, to, target = fresh("locked")
p = preview(ref("w1:p1", n), to)
with another_run():
    r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "already in progress" in r.stderr and steps() == [], (r.stderr, steps())
ok("while another run holds the one-run lock, switch-restart --execute refuses and types nothing")

# ---------------------------------------------------------------- a start or resume line Herdr refuses: shown to the person, never recorded
for label, extra, line in (("start line refused", {}, lambda n, target: launch_line(target, options=["--append-system-prompt", "made-up private words"])),
                           ("resume line refused", {"limit_menu": True, "status": "blocked"},
                            lambda n, target: resume_line(target, n, ["--append-system-prompt", "made-up private words"]))):
    n, to, target = fresh(label, refuse_start_line=True, argv=["claude", "--append-system-prompt", "made-up private words"], **extra)
    r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
    assert (rec["state"], rec["reason"]) == ("needs_you", "herdr_error"), (label, rec)
    said = out["resume_lines"][0]
    assert "may not have been typed or submitted" in said and "Only if the pane shows a shell prompt" in said and line(n, target) in said, (label, said)
    assert "made-up private words" not in Path(out["record"]).read_text() and "made-up private words" not in json.dumps(out["panes"]), (label, rec)
ok("when Herdr refuses the start or resume line, the hand line gives it to run at a shell prompt, and the record holds none of its option values")
# ---------------------------------------------------------------- a named session's top border is still an input box
n, to, target = fresh("named session", title="research-merge")
assert preview(ref("w1:p1", n), to)["refused"] is None, preview(ref("w1:p1", n), to)["refused"]
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent", record_of(out)
assert wo.handoff_classify(f"x\n{'─' * 30} a name with spaces ─\n❯\n{RULE}\n  Opus | ctx: 6% used\n") == ("empty", "")
assert wo.handoff_classify(f"x\n{'─' * 6} a-very-long-name-in-a-narrow-pane-{'x' * 30} ─\n❯ half\n{RULE}\n")[0] == "typed"
ok("an idle pane of a named or branched session (its name drawn into the top border) is read as an empty input box, not composer_unknown")

# ---------------------------------------------------------------- a session stopped on the usage-limit menu
def escapes(): return [c for c in calls(["pane", "send-keys"]) if c[3] == "escape"]
for status in ("blocked", "idle", "working"):
    n, to, target = fresh("limit " + status, limit_menu=True, status=status)
    p = preview(ref("w1:p1", n), to)
    assert p["refused"] is None and p["limit_menu"] is True and escapes() == [] and typed() == [], (status, p["refused"])
    r, out = execute(ref("w1:p1", n), to, check=0)
    assert record_of(out)["state"] == "sent" and len(escapes()) == 1 and "enter_on_menu" not in state(), (status, record_of(out))
    assert record_of(out)["limit_menu_dismissed_at"] and typed()[0] == "/exit"
ok("a pane on the usage-limit menu is accepted, gets one Esc (never Enter), and then goes through the whole chain")
n, to, target, out, rec = stop_case("a limit menu that stays", {"limit_menu": True, "status": "blocked", "esc_ignored": True}, "limit_menu_stuck", [])
assert len(escapes()) == 1 and "enter_on_menu" not in state()
ok("a limit menu that Esc does not close stops the pane with nothing typed")
n, to, target = fresh("quoted menu", dialog=True, history=["⏺ The menu reads:", "  What do you want to do?", "  1. Stop and wait for limit to reset"])
p = preview(ref("w1:p1", n), to); assert p["refused"]["reason"] == "dialog_open", p["refused"]
for text, want in (("  What do you want to do?\n  ❯ 1. Stop and wait for limit to reset\n\n  Enter to confirm · Esc to cancel\n", True),
                   ("  What do you want to do?\n    1. Wait here, then continue automatically at 5pm when your usage limit resets\n  ❯ 2. Stop and wait for limit to reset\n  Enter to confirm · Esc to cancel\n", True),
                   ("  What do you want to do?\n  ❯ 1. Stop and wait for limit to reset\n       (resets at 5pm)\n  Enter to confirm · Esc to cancel\n", True),
                   ("  What do you want to do?\n  1. Stop and wait for limit to reset\n\n Do you trust this folder?\n ❯ 1. Yes\n Enter to confirm · Esc to cancel\n", False),
                   (f"  What do you want to do?\n  1. Stop and wait for limit to reset\n  Esc to cancel\n{RULE}\n❯\n{RULE}\n  ctx: 1%\n", False),
                   ("  Do you want to proceed?\n  ❯ 1. Yes\n  Esc to cancel · Tab to amend\n", False), ("", False)):
    assert wo.handoff_limit_menu(text) is want, text
ok("only Claude's own limit menu at the bottom of the screen counts: the same words quoted above a box or another dialog do not")

# ---------------------------------------------------------------- the account the pane runs under, not the one named, is the source
def two_copies(**kwargs):
    """A session with a short copy in the old account and a longer one in another, which is where it runs."""
    n, to, target = fresh("two copies", **kwargs)
    other = account(f"b{n}")
    longer = session_log(n, other); longer.write_text(OLD_LOG + "".join(json.dumps({"type": "user", "message": {"role": "user", "content": f"newer {k}"}}) + "\n" for k in range(3)))
    (old_dir / "sessions" / f"{LIVE.pid}.json").unlink()
    (other / "sessions").mkdir(exist_ok=True); record = other / "sessions" / f"{LIVE.pid}.json"
    record.write_text(json.dumps({"pid": LIVE.pid, "sessionId": sid_for(n)}))
    s = state(); s["internal"]["w1:p1"]["old_record"] = str(record); s["internal"]["w1:p1"]["config_dir"] = str(other); save(s)
    return n, to, target, f"b{n}", longer
n, to, target, other, longer = two_copies()
p = preview(ref("w1:p1", n), to, ["--from", "old"])
assert p["refused"]["reason"] == "other_account" and repr(other) in p["refused"]["detail"], p["refused"]
r = run("switch-restart", "--json", "--pane", ref("w1:p1", n), "--to", to, "--from", "old", "--execute", "--confirm", p["confirm"], check=1)
assert typed() == [] and not (target / "projects" / KEY).exists()
p = preview(ref("w1:p1", n), to)
assert p["refused"] is None and p["switch"]["from"] == other, p
r, out = execute(ref("w1:p1", n), to, check=0)
assert record_of(out)["state"] == "sent" and state()["asked"][0]["account"] == str(home / f".claude-{other}"), (record_of(out), state()["asked"])
assert "HANDOFF_DOC" in longer.read_text() and "HANDOFF_DOC" not in (old_dir / "projects" / KEY / f"{sid_for(n)}.jsonl").read_text()
ok("the source is the account the pane runs under: a different --from is refused, and the handoff is asked for there and read from that account's log")
n, to, target, other, longer = two_copies(limit_menu=True, status="blocked")
r, out = execute(ref("w1:p1", n), to, check=0)
assert (target / "projects" / KEY / f"{sid_for(n)}.jsonl").read_text().startswith(longer.read_text().split('{"type": "user", "message": {"role": "user", "content": "<command')[0]) and "newer 2" in longer.read_text()
ok("on the copy way the copy of the account the pane runs under is the one carried")
n, to, target = fresh("no record"); (old_dir / "sessions" / f"{LIVE.pid}.json").unlink()
p = preview(ref("w1:p1", n), to); assert p["refused"]["reason"] == "account_unknown", p["refused"]
ok("a pane whose running account cannot be proved (no live pid record) is refused")

# ---------------------------------------------------------------- the default folder's resume line beats a CLAUDE_CONFIG_DIR the shell exports
n, to, target = fresh("exported", source_dir=work_account, kind="work")
s = state(); s["internal"]["w1:p1"]["shell_config_dir"] = str(work_account); save(s)
accounts["default"] = (old_dir, "work"); del accounts["old"]; write_map()
r, out = execute(ref("w1:p1", n), "default", check=0)
assert record_of(out)["state"] == "sent" and typed()[1] == launch_line(old_dir) and typed()[1].startswith("(unset CLAUDE_CONFIG_DIR; claude)"), (record_of(out), typed())
accounts["old"] = (old_dir, "personal"); del accounts["default"]; write_map()
assert state()["launches"][0]["config"] == str(old_dir)
ok("a switch to the ~/.claude account unsets an exported CLAUDE_CONFIG_DIR in the start line, so Claude does not come up under the old account")

# ---------------------------------------------------------------- the two stops that gave the wrong words
n, to, target = fresh("the input box never shows /exit", swallow_text=True)
p = preview(ref("w1:p1", n), to)
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "/exit was typed but the input box did not show it" in r.stdout and "/clear" not in r.stdout and typed() == ["/exit"] and not (target / "projects" / KEY).exists(), r.stdout
ok("an unconfirmed /exit says /exit, not /clear")
n, to, target = fresh("changed at copy", limit_menu=True, status="blocked")
(target / "projects" / KEY).mkdir(parents=True)
s = state(); s["internal"]["w1:p1"]["on_exit_write"] = {"path": str(target / "projects" / KEY / f"{sid_for(n)}.jsonl"), "text": json.dumps({"type": "user", "uuid": "made-up", "message": {"role": "user", "content": "other"}}) + "\n"}; save(s)
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "copy_failed" and "not an earlier part" in rec["detail"] and sid_for(n) not in rec["detail"], rec
ok("a refusal at copy time records why the switch tool refused")
n, to, target = fresh("conflict on the copy way", limit_menu=True, status="blocked"); conflicting(n, target)
p = preview(ref("w1:p1", n), to); assert p["refused"]["reason"] == "switch_refused" and "not an earlier part" in p["refused"]["detail"], p["refused"]
n, to, target = fresh("conflict on the usual way"); conflicting(n, target)
p = preview(ref("w1:p1", n), to); assert p["refused"] is None and "not an earlier part" in p["copy_problem"] and sid_for(n) not in json.dumps(p), p
r, out = execute(ref("w1:p1", n), to, check=0); assert record_of(out)["state"] == "sent"
ok("a target that holds another copy of the session refuses only the copy way: a fresh Claude needs no copy")
n, to, target = fresh("conflict, and the old account cannot answer", handoff={"api_error_first": True}); conflicting(n, target)
r = run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0)
assert "cannot be copied" in r.stdout and "not an earlier part" in r.stdout and sid_for(n) not in r.stdout, r.stdout
assert "cannot be copied" in run("switch-bulk", "--pane", ref("w1:p1", n), "--to", to, check=0).stdout
r, out = execute(ref("w1:p1", n), to, check=1); rec = record_of(out)
assert rec["reason"] == "copy_refused" and "not an earlier part" in rec["detail"] and "/exit" not in typed() and state()["panes"]["w1:p1"]["agent"] == "claude" and out["resume_lines"] == [], (rec, steps(), out["resume_lines"])
ok("when the old account cannot answer and the target cannot take a copy, the old session is left running, and the preview had said so")

# ---------------------------------------------------------------- the FM_HOME the running session was started with goes into its start line
child = subprocess.Popen(IDLE, env={"PATH": os.environ["PATH"], "FM_HOME": "/made/up/fm home"})
try:
    n, to, target = fresh("fm home", claude_pid=child.pid, argv=["claude", "--model", "opus"])
    (old_dir / "sessions" / f"{LIVE.pid}.json").write_text(json.dumps({"pid": child.pid, "sessionId": sid_for(n)}))
    r, out = execute(ref("w1:p1", n), to, check=0)
    assert typed()[1] == launch_line(target, options=["--model", "opus"], fm_home="/made/up/fm home"), typed()
    ok("a session started with FM_HOME gets a fresh Claude with it, read from the running process, without --fm-home")
    n, to, target = fresh("fm home named", claude_pid=child.pid)
    (old_dir / "sessions" / f"{LIVE.pid}.json").write_text(json.dumps({"pid": child.pid, "sessionId": sid_for(n)}))
    r, out = execute(ref("w1:p1", n), to, ["--fm-home", "/named/home"], check=0)
    assert typed()[1] == launch_line(target, fm_home="/named/home"), typed()
    ok("--fm-home, when given, wins over the running process's value")
    n, to, target = fresh("no process info", no_process_info=True)
    p = preview(ref("w1:p1", n), to)
    assert p["launch_options_unreadable"] is True and p["launch_options"] == [] and p["refused"] is None, p
    assert "Its launch options could not be read" in run("switch-restart", "--pane", ref("w1:p1", n), "--to", to, check=0).stdout
    ok("when Herdr lists no process the preview says the launch options cannot be read")
finally:
    child.kill(); child.wait()

# ---------------------------------------------------------------- switch-bulk: many panes, one after another
def many(*rows):
    """Several panes at once: rows are (pane id, options). Each pane's session lives in an account (the old one unless `source_dir` says) with a live record there."""
    panes, numbers = [], {}
    forget_processes()
    for pid, options in rows:
        options = dict(options)
        counter[0] += 1; n = counter[0]; numbers[pid] = n
        source = options.pop("source_dir", old_dir)
        session_log(n, source)
        (source / "sessions").mkdir(exist_ok=True)
        record = source / "sessions" / f"{LIVE.pid}-{n}.json"
        record.write_text(json.dumps({"pid": LIVE.pid, "sessionId": sid_for(n)}))
        options.setdefault("old_record", str(record))
        options.setdefault("config_dir", str(source))
        panes.append(pane(pid, n, **options))
    world(*panes)
    return numbers
def bulk(*args, check=None, extra_env=None):
    return run("switch-bulk", *args, check=check, extra_env=extra_env)
def bulk_preview(*args):
    return json.loads(bulk("--json", *args, check=0).stdout)
def rows(out): return {row["pane_id"]: row for row in out["panes"]}
def poked(): return sorted({c[2] for c in state()["log"] if c[:2] in (["pane", "send-text"], ["pane", "send-keys"], ["agent", "prompt"])})

args = wo.parser().parse_args(["--session", "e2e", "switch-bulk", "--all", "--to", "personal"])
assert (args.command, args.all, args.pane, args.to, args.execute, args.source, args.handoff_timeout) == ("switch-bulk", True, [], "personal", False, None, 600.0)
assert wo.parser().parse_args(["--session", "e2e", "switch-bulk", "--pane", "w1:p1:0b407c12", "--pane", "w1:p2:0b407c13", "--to", "x"]).pane == ["w1:p1:0b407c12", "w1:p2:0b407c13"]
for bad in (["--to", "x"], ["--all", "--pane", "w1:p1:0b407c12", "--to", "x"]):
    assert bulk(*bad).returncode != 0, bad
ok("switch-bulk parses through the real parser and needs exactly one of --all and --pane")

target = account("bulk1"); kit_to = "bulk1"
numbers = many(("w1:p1", {}), ("w1:p2", {"exit_mode": "ignores"}), ("w1:p3", {"limit_menu": True, "status": "blocked"}), ("w1:p4", {"title": "research-merge"}),
               ("w1:p5", {"status": "working"}), ("w1:p6", {"cwd": str(fm / "data")}), ("w1:p7", {"agent": "codex"}), ("w1:p8", {"focused": True}), ("w1:p9", {"agent": None}))
planned = ("w1:p1", "w1:p2", "w1:p3", "w1:p4")
p = bulk_preview("--all", "--to", kit_to)
assert p["mode"] == "preview" and sorted(rows(p)) == [f"w1:p{k}" for k in range(1, 9)] and p["without_agent"] == 1, p
assert [rows(p)[k]["action"] for k in planned] == ["switch"] * 4 and rows(p)["w1:p3"]["limit_menu"] is True and rows(p)["w1:p1"]["from"] == "old", p
assert {k: rows(p)[k]["reason"] for k in ("w1:p5", "w1:p6", "w1:p7", "w1:p8")} == {"w1:p5": "working", "w1:p6": "fleet_pane", "w1:p7": "not_claude", "w1:p8": "focused"}
assert all(rows(p)[k]["action"] == "skip" and rows(p)[k]["detail"] for k in ("w1:p5", "w1:p6", "w1:p7", "w1:p8"))
assert p["confirm"] == f"switch-bulk:e2e:{kit_to}:" + ",".join(sorted(id8(numbers[k]) for k in planned)), p["confirm"]
assert poked() == [] and not (target / "projects" / KEY).exists() and all(sid_for(numbers[k]) not in json.dumps(p) for k in numbers)
ok("the preview lists every agent pane with switch or the reason it is skipped, pins the ones it will switch in the confirm string, and touches nothing")
r = bulk("--all", "--to", kit_to, check=0)
for words in ("Ordinary / work (w1:p1)", "switch from 'old': handoff there, then a fresh session", "on the usage-limit menu", "skip  The session is working", "firstmate session",
              "1 pane without an agent", f"This shares the history of each session marked \"switch\" with account {kit_to!r}.", "Preview only", f"--confirm '{p['confirm']}'"):
    assert words in r.stdout, (words, r.stdout)
assert poked() == []
ok("the text preview is a table of the panes and the exact command that runs it")
for extra in ((), ("--confirm", "wrong"), ("--confirm", f"switch-bulk:e2e:other:{id8(numbers['w1:p1'])}"), ("--confirm", p["confirm"] + ",zzz")):
    r = bulk("--all", "--to", kit_to, "--execute", *extra, check=1); assert "--confirm" in r.stderr and poked() == [], (extra, r.stderr)
r = bulk("--all", "--to", kit_to, "--confirm", p["confirm"], check=1); assert "--confirm only applies" in r.stderr
ok("--execute needs the confirm string of this session and account; nothing is typed without it")
out = json.loads(bulk("--json", "--all", "--to", kit_to, "--execute", "--confirm", p["confirm"], check=1).stdout)
assert {k: rows(out)[k]["state"] for k in planned} == {"w1:p1": "sent", "w1:p2": "needs_you", "w1:p3": "sent", "w1:p4": "sent"}, out
assert rows(out)["w1:p2"]["reason"] == "no_shell_prompt" and rows(out)["w1:p2"]["detail"] and (out["switched"], out["failed"], out["skipped"]) == (3, 1, 4), out
assert {k: rows(out)[k]["state"] for k in ("w1:p5", "w1:p6", "w1:p7", "w1:p8")} == {k: "skipped" for k in ("w1:p5", "w1:p6", "w1:p7", "w1:p8")}
assert poked() == list(planned) and "enter_on_menu" not in state() and [c[2] for c in escapes()] == ["w1:p3"]
assert typed().count("/exit") == 4 and typed().count("/clear") == 1 and [l["pane"] for l in state()["launches"]] == ["w1:p1", "w1:p3", "w1:p4"], (typed(), state().get("launches"))
assert any(line.startswith("Ordinary / work (w1:p2): ") for line in out["resume_lines"]) and rows(out)["w1:p2"]["label"] == "Ordinary / work", out["resume_lines"]
for k in ("w1:p1", "w1:p3", "w1:p4"): assert Path(rows(out)[k]["record"]).is_file()
assert [(target / "projects" / KEY / f"{sid_for(numbers[k])}.jsonl").is_file() for k in planned] == [False, False, True, False]
assert [a["account"] for a in state()["asked"]] == [str(old_dir), str(old_dir), str(target), str(old_dir)]
ok("the run switches the panes one after another; the one that fails is reported with its reason and the ones after it still switch")

to = "bulk2"; account(to)
numbers = many(("w1:p1", {}), ("w1:p2", {"status": "working"}), ("w1:p3", {}))
p = bulk_preview("--all", "--to", to)
assert p["confirm"].endswith(",".join(sorted([id8(numbers["w1:p1"]), id8(numbers["w1:p3"])])))
s = state(); s["panes"]["w1:p2"]["agent_status"] = "idle"; s["panes"]["w1:p3"]["agent_status"] = "working"; save(s)
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert poked() == ["w1:p1"], poked()
for words in ("[1/1] Ordinary / work (w1:p1): switched", "switched    Ordinary / work (w1:p1)", "skipped     Ordinary / work (w1:p3)", "not in the preview you confirmed", "The session is working", "Switched 1 of 2"):
    assert words in r.stdout, (words, r.stdout)
ok("a pane that became free after the preview is left out, one that became busy is skipped with its reason, and the summary says so")

to = "bulk3"; there = account(to); other = account("bulk3-other")
numbers = many(("w1:p1", {}), ("w1:p2", {"source_dir": other}), ("w1:p3", {"source_dir": there}))
p = bulk_preview("--all", "--to", to, "--from", "old")
assert [(rows(p)[k]["action"], rows(p)[k].get("reason")) for k in ("w1:p1", "w1:p2", "w1:p3")] == [("switch", None), ("skip", "other_account"), ("skip", "already_there")], p
p = bulk_preview("--all", "--to", to)
assert [(rows(p)[k]["action"], rows(p)[k]["from"]) for k in ("w1:p1", "w1:p2")] == [("switch", "old"), ("switch", "bulk3-other")] and rows(p)["w1:p3"]["reason"] == "already_there", p
ok("each pane's source is the account it runs under; --from keeps to one account and a pane already in the target is skipped")
one = f"w1:p1:{id8(numbers['w1:p1'])}"
p = bulk_preview("--pane", one, "--pane", one, "--to", to)
assert [row["reason"] for row in p["panes"] if row["action"] == "skip"] == ["duplicate"] and sum(row["action"] == "switch" for row in p["panes"]) == 1, p
out = json.loads(bulk("--json", "--pane", one, "--pane", one, "--to", to, "--execute", "--confirm", p["confirm"], check=1).stdout)
assert out["switched"] == 1 and poked() == ["w1:p1"]
ok("--pane takes chosen panes only, a pane named twice goes once, and a named pane that is skipped makes the exit status 1")

to = "bulk4"; account(to)
numbers = many(("w1:p1", {}), ("w1:p2", {}))
p = bulk_preview("--all", "--to", to)
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert "Switched 2 of 2" in r.stdout and "made-up line" not in r.stdout and poked() == ["w1:p1", "w1:p2"]
s = state()
for k in s["panes"]: s["panes"][k]["agent_status"] = "idle"  # the fresh sessions have finished reading their handoffs
save(s)
p = bulk_preview("--all", "--to", to)
assert [rows(p)[k]["action"] for k in ("w1:p1", "w1:p2")] == ["skip", "skip"] and {rows(p)[k]["reason"] for k in rows(p)} == {"already_there"}, p
assert p["confirm"] is None and "Nothing to switch" in bulk("--all", "--to", to, check=0).stdout
ok("a clean run exits 0, and running it again finds nothing left to switch")
numbers = many(("w1:p1", {}))
to = "bulk-locked"; account(to)
p = bulk_preview("--all", "--to", to)
with another_run():
    r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "already in progress" in r.stderr and poked() == [], (r.stderr, poked())
ok("while another run holds the one-run lock, switch-bulk --execute refuses and types nothing")

to = "bulk-unconfirmed"; account(to)
numbers = many(("w1:p1", {"limit_menu": True, "status": "blocked", "clear_ignored": True}))
p = bulk_preview("--all", "--to", to)
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "needs you   Ordinary / work (w1:p1)" in r.stdout and "Switched 0 of 1 confirmed pane. 1 need you, 0 skipped." in r.stdout, r.stdout
ok("a pane left with an unconfirmed /clear is counted and shown as needing the owner")
# ---------------------------------------------------------------- the hook line in its guarded form ("run the script only if it is there")
GUARDED = '[ ! -f "$HOME/hooks/herdr-agent-state.sh" ] || exec bash "$HOME/hooks/herdr-agent-state.sh" session'
to = "guarded"; there = account(to); (there / "skills").mkdir(); (there / "skills" / "handoff").symlink_to(skill_source)
settings = json.dumps({"hooks": {"SessionStart": [{"matcher": "^(startup|resume|clear|compact|fork)$", "hooks": [{"type": "command", "command": GUARDED}]}]}}, indent=2) + "\n"
(there / "settings.json").write_text(settings)
kit_path.unlink()
numbers = many(("w1:p1", {}), ("w1:p2", {}))
p = bulk_preview("--all", "--to", to)
assert [rows(p)[k]["action"] for k in ("w1:p1", "w1:p2")] == ["switch", "switch"], p
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert "Switched 2 of 2" in r.stdout and (there / "settings.json").read_text() == settings, r.stdout
write_kit()
numbers = many(("w1:p1", {}))
p = bulk_preview("--all", "--to", to)
assert rows(p)["w1:p1"]["action"] == "switch", p
bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert (there / "settings.json").read_text() == settings, "a kit that holds the plain form does not add a second state hook"
ok("an account whose Herdr state hook is the guarded line has the hook: switch-bulk switches to it, and the kit adds no second one")
# ---------------------------------------------------------------- switch-bulk and firstmate's own switch (bin/fm-account-switch.sh, a fake here)
fm_log = root / "fm-switch.log"; fm_fail = root / "fm-fail"; fm_script = fm / "bin" / "fm-account-switch.sh"
def fm_calls(): return fm_log.read_text().splitlines() if fm_log.exists() else []
def fm_clear(): fm_log.write_text("")
def write_fm_script(mode=0o755):
    fm_script.write_text(f"""#!/bin/sh
printf '%s|%s|%s|%s\n' "$FM_HOME" "$HERDR_SESSION" "${{FM_LEAK-none}}" "$*" >> '{fm_log}'
case " $* " in *" --execute "*) echo "firstmate switched" ;; *) echo "firstmate would switch 3 sessions" ;; esac
[ -f '{fm_fail}' ] && {{ echo "made-up failure" >&2; exit 3; }}
exit 0
""")
    fm_script.chmod(mode)
fm_real = os.path.realpath(fm)
to = "fleet1"; fleet_target = account(to, "work")
numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")}))
r = bulk("--all", "--to", to, check=0)
assert "No firstmate home here has bin/fm-account-switch.sh" in r.stdout and fm_calls() == [], r.stdout
ok("without firstmate's switch script a firstmate pane is skipped and the preview says why nothing switches it")

write_fm_script(); fm_clear()
p = bulk_preview("--all", "--to", to)
assert [(f["home"], f["args"], f["exit"]) for f in p["firstmate"]] == [("~/fm-homes/h1", ["--to", str(fleet_target), "--all"], 0)], p
assert fm_calls() == [f"{fm_real}|e2e|none|--to {fleet_target} --all --json"] and poked() == [], fm_calls()
assert re.fullmatch(f"switch-bulk:e2e:{to}:{id8(numbers['w1:p1'])}:firstmate=[0-9a-f]{{8}}", p["confirm"]), p["confirm"]
assert rows(p)["w1:p2"]["reason"] == "fleet_pane" and "below" in rows(p)["w1:p2"]["detail"], p
fm_clear(); r = bulk("--all", "--to", to, check=0, extra_env={"FM_LEAK": "x", "FM_HOME": "/made/up"})
assert "Firstmate home ~/fm-homes/h1" in r.stdout and "firstmate would switch 3 sessions" in r.stdout and p["confirm"] in r.stdout, r.stdout
assert fm_calls() == [f"{fm_real}|e2e|none|--to {fleet_target} --all"], fm_calls()
ok("the preview runs firstmate's switch without --execute, with that home's FM_HOME and no other FM_ variable, and shows what it says")

fm_clear()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert "firstmate switched" in r.stdout and "Switched 1 of 1" in r.stdout and "Firstmate homes: 1 of 1 switched by their own script." in r.stdout and poked() == ["w1:p1"], r.stdout
assert fm_calls() == [f"{fm_real}|e2e|none|--to {fleet_target} --all --execute"], fm_calls()
ok("the run switches the plain panes and then firstmate's homes, with --execute, only as the preview confirmed")

numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")})); fm_clear()
p = bulk_preview("--all", "--to", to); fm_clear()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"].split(":firstmate=")[0], check=1)
assert "not in the preview you confirmed" in r.stdout and poked() == ["w1:p1"] and not [c for c in fm_calls() if "--execute" in c], r.stdout
ok("a firstmate home the confirm string does not name is not switched, and the exit status is 1")

numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")})); fm_clear()
p = bulk_preview("--all", "--to", to); fm_fail.write_text(""); fm_clear()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "Switched 1 of 1" in r.stdout and "exit status 3" in r.stdout and "made-up failure" in r.stdout + r.stderr, (r.stdout, r.stderr)
numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")}))
p = bulk_preview("--all", "--to", to)
assert p["firstmate"][0]["exit"] == 3 and p["confirm"] == f"switch-bulk:e2e:{to}:{id8(numbers['w1:p1'])}", p
fm_fail.unlink()
ok("a failing firstmate switch is reported with its exit status; one whose preview fails is not in the confirm string")

def task_record(task, pid):
    (fm / "state" / f"{task}.meta").write_text(
        f"backend=herdr\nherdr_session=e2e\nwindow=e2e:{pid}\nherdr_workspace_id=w1\nherdr_tab_id=w1:t1\nherdr_pane_id={pid}\n")
task_record("made-up-task-a", "w1:p2")
numbers = many(("w1:p1", {}), ("w1:p2", {}), ("w1:p3", {"cwd": str(fm / "data")})); fm_clear()
named = [word for k in ("w1:p1", "w1:p2", "w1:p3") for word in ("--pane", f"{k}:{id8(numbers[k])}")]
p = bulk_preview(*named, "--to", to)
assert [(rows(p)[k]["action"], rows(p)[k].get("reason")) for k in ("w1:p1", "w1:p2", "w1:p3")] == [("switch", None), ("firstmate", None), ("skip", "fleet_pane")], p
assert "--all" in rows(p)["w1:p3"]["detail"] and [f["args"] for f in p["firstmate"]] == [["--to", str(fleet_target), "--task", "made-up-task-a"]], p
r = bulk(*named[:4], "--to", to, check=0)
assert "through firstmate, below (task made-up-task-a)" in r.stdout and "skip  " not in r.stdout, r.stdout
assert "what the firstmate home above lists" in r.stdout, r.stdout
fm_clear()
r = bulk(*named[:4], "--to", to, "--execute", "--confirm", bulk_preview(*named[:4], "--to", to)["confirm"], check=0)
assert fm_calls()[-1] == f"{fm_real}|e2e|none|--to {fleet_target} --task made-up-task-a --execute" and poked() == ["w1:p1"], fm_calls()
fm_clear()
p = bulk_preview("--pane", f"w1:p2:{id8(numbers['w1:p3'])}", "--to", to)
assert rows(p)["w1:p2"]["reason"] == "session_moved" and p["firstmate"] == [] and fm_calls() == [], p
ok("a named pane that is a firstmate task goes to its home's switch with --task; a firstmate pane with no task record needs --all")
(fm / "state" / "made-up-task-a.meta").unlink()

numbers = many(("w1:p1", {}), ("w1:p2", {}))
named = [word for k in ("w1:p1", "w1:p2") for word in ("--pane", f"{k}:{id8(numbers[k])}")]
p = bulk_preview(*named, "--to", to)
task_record("made-up-task-late", "w1:p2")
out = json.loads(bulk("--json", *named, "--to", to, "--execute", "--confirm", p["confirm"], check=1).stdout)
assert (out["switched"], out["failed"], out["skipped"]) == (1, 0, 1) and "after the preview" in rows(out)["w1:p2"]["detail"] and poked() == ["w1:p1"], out
ok("a confirmed pane that firstmate takes after the preview is listed as skipped, with why")
(fm / "state" / "made-up-task-late.meta").unlink()

numbers = many(("w1:p1", {"cwd": str(fm / "data")})); fm_clear()
p = bulk_preview("--all", "--to", to)
assert re.fullmatch(f"switch-bulk:e2e:{to}::firstmate=[0-9a-f]{{8}}", p["confirm"]), p
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert "firstmate switched" in r.stdout and poked() == [], r.stdout
ok("with only firstmate panes the preview still prints a run command and the run calls firstmate's switch")

fm_clear()
p = bulk_preview("--all", "--to", to, "--from", "old")
assert p["firstmate"] == [] and "--from" in p["firstmate_note"] and fm_calls() == [], p
write_fm_script(0o775); p = bulk_preview("--all", "--to", to)
assert p["firstmate"][0]["exit"] is None and "not run" in p["firstmate"][0]["output"] and p["confirm"] is None and fm_calls() == [], p
ok("--from leaves firstmate's homes alone, and a switch script another user could write is never run")

# ---------------------------------------------------------------- firstmate's switch and the work-to-personal guard
write_fm_script(); write_kit()
task_record("made-up-task-p", "w1:p2"); task_record("made-up-task-w", "w1:p3")
to = "guard-personal"; there = account(to)
numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")}), ("w1:p3", {"cwd": str(fm / "data"), "source_dir": work_account}), ("w1:p4", {"cwd": str(fm / "data")}))
fm_clear()
p = bulk_preview("--all", "--to", to)
assert [f["args"] for f in p["firstmate"]] == [["--to", str(there), "--task", "made-up-task-p"]], p["firstmate"]
assert (rows(p)["w1:p2"]["action"], rows(p)["w1:p3"]["action"], rows(p)["w1:p3"]["reason"]) == ("firstmate", "skip", "switch_refused"), p["panes"]
assert "work account" in rows(p)["w1:p3"]["detail"] and "no task record" in rows(p)["w1:p4"]["detail"] and "work account" in p["firstmate_note"], p
assert not [c for c in fm_calls() if "--all" in c], fm_calls()
fm_clear()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert [c.split("|")[-1] for c in fm_calls()] == [f"--to {there} --task made-up-task-p --execute"] and poked() == ["w1:p1"], (fm_calls(), r.stdout)
(fm / "state" / "made-up-task-p.meta").unlink()
numbers = many(("w1:p1", {}), ("w1:p3", {"cwd": str(fm / "data"), "source_dir": work_account})); fm_clear()
p = bulk_preview("--all", "--to", to)
assert p["firstmate"] == [] and fm_calls() == [], (p, fm_calls())
(fm / "state" / "made-up-task-w.meta").unlink()
ok("for a personal target no home is switched with --all while the map holds a work account, and a task pane that runs under a work account is never handed over")

# ---------------------------------------------------------------- Ctrl-C reaches firstmate's switch too, and it is given the time to stop by itself
import signal
write_fm_script(); write_kit()
started, cleaned = root / "fm-started", root / "fm-cleaned"
fm_script.write_text(f"""#!/bin/bash
case " $* " in *" --execute "*) trap "sleep 1; : > '{cleaned}'; exit 1" INT; : > '{started}'; sleep 30 ;; esac
exit 0
""")
to = "ctrlc"; account(to, "work")
numbers = many(("w1:p1", {"cwd": str(fm / "data")}))
p = bulk_preview("--all", "--to", to)
proc = subprocess.Popen([*CLI, "switch-bulk", "--all", "--to", to, "--execute", "--confirm", p["confirm"]], env=env, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True, start_new_session=True)  # its own process group, as a terminal's foreground job has
for _ in range(600):
    if started.exists(): break
    time.sleep(0.05)
assert started.exists()
time.sleep(0.3)
os.killpg(proc.pid, signal.SIGINT)
said, errors = proc.communicate(timeout=60)
assert cleaned.exists(), (said, errors)
assert proc.returncode == 1 and "Firstmate home ~/fm-homes/h1: failed" in said and "Interrupted while firstmate home ~/fm-homes/h1" in said and "pane stopped between steps" not in said, (said, errors)
write_fm_script()
ok("Ctrl-C lets firstmate's switch stop by itself, and the summary says it was interrupted there")

# ---------------------------------------------------------------- only a home that is called is said to decide about its panes
write_fm_script(); write_kit()
second = home / "fm-homes" / "h2"; (second / "state").mkdir(parents=True)
to = "homes"; account(to, "work")
numbers = many(("w1:p1", {"cwd": str(fm / "data")}), ("w1:p2", {"cwd": str(second)}), ("w1:p3", {"cwd": str(home / "fm-homes" / "elsewhere")}))
p = bulk_preview("--all", "--to", to, "--fleet-home", str(second))
assert "below" in rows(p)["w1:p1"]["detail"] and "has no bin/fm-account-switch.sh" in rows(p)["w1:p2"]["detail"] and "cannot tell which home" in rows(p)["w1:p3"]["detail"], p["panes"]
assert "~/fm-homes/h2" in (p["firstmate_note"] or "") and [f["home"] for f in p["firstmate"]] == ["~/fm-homes/h1"], p
ok("a firstmate pane is said to go through a home's switch only when that home is called, and a home without the script is named")

# ---------------------------------------------------------------- what the kit will write into the target account is said, before and after
write_kit()
to = "kit-said"; there = account(to)
numbers = many(("w1:p1", {}), ("w1:p2", {}))
p = bulk_preview("--all", "--to", to)
assert p["kit_adds"] == ["handoff", "herdr-state"], p
r = bulk("--all", "--to", to, check=0)
for words in ("also adds to account 'kit-said' from the kit: the handoff skill, the Herdr state hook", "undo --account kit-said --go"):
    assert words in r.stdout, (words, r.stdout)
assert not (there / "settings.json").exists() and not (there / "skills").exists()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert "Added to account 'kit-said' from the kit: the handoff skill, the Herdr state hook." in r.stdout and "undo --account kit-said --go" in r.stdout, r.stdout
numbers = many(("w1:p1", {}))
r = bulk("--all", "--to", to, check=0)
assert bulk_preview("--all", "--to", to)["kit_adds"] == [] and "from the kit" not in r.stdout, r.stdout
ok("the preview says what the kit will add to the target account and how to undo it, and the summary says what was added")

# ---------------------------------------------------------------- the confirm string covers which of firstmate's scripts runs, and the preview names it
write_fm_script(); write_kit()
to = "which"; account(to, "work")
other = root / "other-code"; (other / "bin").mkdir(parents=True, exist_ok=True)
(other / "bin" / "fm-account-switch.sh").write_text(fm_script.read_text()); (other / "bin" / "fm-account-switch.sh").chmod(0o755)
numbers = many(("w1:p1", {"cwd": str(fm / "data")}))
p = bulk_preview("--all", "--to", to)
assert p["firstmate"][0]["script"] == "~/fm-homes/h1/bin/fm-account-switch.sh", p["firstmate"]
r = bulk("--all", "--to", to, check=0)
assert "~/fm-homes/h1/bin/fm-account-switch.sh --to" in r.stdout and "decides again when it runs" in r.stdout, r.stdout
fm_clear()
r = bulk("--all", "--to", to, "--fleet-home", f"{fm}={other}", "--execute", "--confirm", p["confirm"], check=1)
assert "not in the preview you confirmed" in r.stdout and not [c for c in fm_calls() if "--execute" in c], (r.stdout, fm_calls())
ok("the confirm string covers which script runs: another one than the preview named is not run")

# ---------------------------------------------------------------- a failed context gauge is shown in the text preview, not only when the run refuses
write_kit()
gauge = fm / "bin" / "fm-ctx-gauge.sh"; gauge.write_text("#!/bin/sh\nexit 1\n"); gauge.chmod(0o755)
try:
    to = "gauge"; account(to)
    numbers = many(("w1:p1", {}))
    r = bulk("--all", "--to", to, check=0)
    assert "context gauge failed for firstmate home 1" in r.stdout and "--skip-fleet-gauge" in r.stdout and "the run refuses" in r.stdout, r.stdout
finally:
    gauge.unlink()
assert "context gauge failed" not in bulk("--all", "--to", to, check=0).stdout
ok("the preview says when the context gauge failed, so the printed run command is not a surprise refusal")

# ---------------------------------------------------------------- firstmate's records are read again before each pane
write_kit(); to = "mid-run"; account(to)
late = fm / "state" / "made-up-task-late.meta"
record = "backend=herdr\nherdr_session=e2e\nwindow=e2e:w1:p2\nherdr_workspace_id=w1\nherdr_tab_id=w1:t1\nherdr_pane_id=w1:p2\n"
numbers = many(("w1:p1", {"then_write": [[str(late), record]]}), ("w1:p2", {}))
p = bulk_preview("--all", "--to", to)
try:
    out = json.loads(bulk("--json", "--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1).stdout)
    assert rows(out)["w1:p1"]["state"] == "sent" and (rows(out)["w1:p2"]["state"], rows(out)["w1:p2"]["reason"]) == ("skipped", "fleet_pane"), out["panes"]
    assert poked() == ["w1:p1"], poked()
finally:
    late.unlink(missing_ok=True)
ok("a pane firstmate takes while the run is busy with another one is left alone")

# ---------------------------------------------------------------- a Claude pane Herdr has no session id for says so
write_kit(); to = "no-id"; account(to)
numbers = many(("w1:p1", {}), ("w1:p2", {}))
s = state(); del s["panes"]["w1:p2"]["agent_session"]; save(s)
p = bulk_preview("--all", "--to", to)
assert rows(p)["w1:p1"]["action"] == "switch" and rows(p)["w1:p2"]["reason"] == "no_session_id" and "no session id" in rows(p)["w1:p2"]["detail"], p["panes"]
ok("a Claude pane with no session id is said to have none, not to be gone or to hold another session")

# ---------------------------------------------------------------- the preview shows the FM_HOME that will be typed, and says when it cannot be read
write_kit(); to = "fmhome"; account(to)
other_session = subprocess.Popen(IDLE, env={"PATH": os.environ["PATH"], "FM_HOME": "/made/up/fm home"})
try:
    numbers = many(("w1:p1", {}), ("w1:p2", {}), ("w1:p3", {}))
    for pane_id, pid in (("w1:p1", other_session.pid), ("w1:p2", 1)):  # pid 1: another user's process, whose environment cannot be read
        (old_dir / "sessions" / f"{LIVE.pid}-{numbers[pane_id]}.json").write_text(json.dumps({"pid": pid, "sessionId": sid_for(numbers[pane_id])}))
    p = bulk_preview("--all", "--to", to)
    assert [(rows(p)[k].get("fm_home"), rows(p)[k].get("fm_home_unreadable")) for k in ("w1:p1", "w1:p2", "w1:p3")] == [("/made/up/fm home", False), (None, True), (None, False)], p["panes"]
    r = bulk("--all", "--to", to, check=0)
    assert r.stdout.count("started with FM_HOME=/made/up/fm home") == 1 and r.stdout.count("its FM_HOME could not be read") == 1, r.stdout
finally:
    other_session.kill(); other_session.wait()
ok("the preview shows the FM_HOME a pane is started with, and says when the running session's could not be read")

# ---------------------------------------------------------------- a confirmed firstmate home that is not called is said, not only an exit status
write_fm_script(); write_kit(); to = "vanished"; account(to, "work")
numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")}))
p = bulk_preview("--all", "--to", to)
fm_script.unlink()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "Switched 1 of 1" in r.stdout and "A firstmate home you confirmed was not called" in r.stdout, r.stdout
write_fm_script()
ok("a confirmed firstmate home whose script is gone at run time is named in the summary")

# ---------------------------------------------------------------- the guard on a task pane is checked again right before firstmate's switch
write_fm_script(); write_kit()
to = "late-work"; there = account(to)
task_record("made-up-task-m", "w1:p2")
second = counter[0] + 2  # the number w1:p2's session will get
(work_account / "sessions").mkdir(exist_ok=True)
old_record, moved = old_dir / "sessions" / f"{LIVE.pid}-{second}.json", work_account / "sessions" / f"{LIVE.pid}-{second}.json"
moves = [[str(old_record), "{}"], [str(moved), json.dumps({"pid": LIVE.pid, "sessionId": sid_for(second)})]]  # while w1:p1 is switched, the task moves to a work account
numbers = many(("w1:p1", {"then_write": moves}), ("w1:p2", {"cwd": str(fm / "data")}))
assert numbers["w1:p2"] == second
p = bulk_preview("--all", "--to", to)
assert [f["args"] for f in p["firstmate"]] == [["--to", str(there), "--task", "made-up-task-m"]], p["firstmate"]
fm_clear()
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert not [c for c in fm_calls() if "--execute" in c], (r.stdout, fm_calls())
assert "Switched 1 of 1" in r.stdout and "skipped  Task made-up-task-m in Ordinary / work (w1:p2): " in r.stdout and "work account" in r.stdout, r.stdout
(fm / "state" / "made-up-task-m.meta").unlink(); moved.unlink()
ok("a task pane that moved to a work account while the run was busy is not handed to firstmate for a personal account")
# ---------------------------------------------------------------- a Ctrl-C before a home's script starts is not a failed home
write_fm_script(); write_kit()
to = "early-cut"; account(to)
task_record("made-up-task-c", "w1:p2")
numbers = many(("w1:p2", {"cwd": str(fm / "data")})); fm_clear()
p = bulk_preview("--all", "--to", to); fm_clear()
s = state(); s["interrupt_on_snapshot"] = 2; save(s)  # the run's own read, then the one right before the home's call
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert not [c for c in fm_calls() if "--execute" in c], fm_calls()
assert "Firstmate home ~/fm-homes/h1: skipped  Not started: the run was interrupted." in r.stdout and "Interrupted. No other pane was started." in r.stdout, (r.stdout, r.stderr)
assert "ran its own switch" not in r.stdout and "stopped before it finished" not in r.stdout, r.stdout
(fm / "state" / "made-up-task-c.meta").unlink()
ok("a Ctrl-C before a home's script starts says the home was not started")

# ---------------------------------------------------------------- drafts, labels, prompts and the two ways, many panes at once
write_fm_script(); write_kit()
to = "bulk-new"; there = account(to, "work")
numbers = many(("w1:p1", {"composer": "draft number one"}), ("w1:p2", {"composer": "draft [Image #1]"}), ("w1:p3", {"suggestion": "run the tests"}),
               ("w1:p4", {"limit_menu": True, "status": "blocked", "composer": ""}), ("w1:p5", {"handoff": {"permission": True}}),
               ("w1:p6", {"composer": "draft number six", "swallow_paste": True}))
p = bulk_preview("--all", "--to", to)
assert [(rows(p)[k]["action"], rows(p)[k].get("reason")) for k in ("w1:p1", "w1:p2", "w1:p3")] == [("switch", None), ("skip", "draft_image"), ("switch", None)], p
assert [rows(p)[k]["path"] for k in ("w1:p1", "w1:p4")] == ["handoff", "copy"] and rows(p)["w1:p1"]["draft"] is True and rows(p)["w1:p3"]["draft"] is False
assert "draft number" not in json.dumps(p) and "run the tests" not in json.dumps(p)
r = bulk("--all", "--to", to, check=0)
for words in ("handoff there, then a fresh session; its draft is carried over, not sent", "so the session is copied and resumed: 1 file", "holds an image", f"shares the history of each session marked \"switch\" with account {to!r}"):
    assert words in r.stdout, (words, r.stdout)
assert "draft number" not in r.stdout and poked() == []
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "Switched 4 of 5 confirmed panes. 1 need you, 1 skipped." in r.stdout, r.stdout
assert "Ordinary / work (w1:p5): " in r.stdout and "Bash: git -C /tmp/x status --short" in r.stdout and "draft number" not in r.stdout and "draft number" not in r.stderr, r.stdout
assert [(x["pane"], x["text"]) for x in state()["pasted"]] == [("w1:p1", "\x1b[200~draft number one\x1b[201~"[6:-6]), ("w1:p6", "draft number six")], state().get("pasted")
assert "w1:p2" not in poked() and state()["internal"]["w1:p2"]["composer"] == "draft [Image #1]" and not state().get("keys_on_permission") and not state().get("keys_on_account")
assert "Ordinary / work (w1:p6): switched. Its draft was not pasted back: it is saved in " in r.stdout, r.stdout
ok("in one run a draft is carried, an image draft is left alone, a suggestion is ignored, a limited session is copied, a prompt is named, and a lost draft is said")

to = "bulk-draft-exit"; account(to)
numbers = many(("w1:p1", {"composer": "only draft", "swallow_paste": True}))
p = bulk_preview("--all", "--to", to)
out = json.loads(bulk("--json", "--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1).stdout)
assert out["switched"] == 1 and rows(out)["w1:p1"]["draft_left"] is True and "only draft" not in json.dumps(out), out
ok("a run whose only trouble is a draft left behind still exits 1, and the JSON holds none of the draft")

# ---------------------------------------------------------------- a Ctrl-C while a draft is put back stops the run
to = "bulk-cut-done"; account(to)
numbers = many(("w1:p1", {"composer": "only draft", "interrupt_on_paste": True}), ("w1:p2", {}))
p = bulk_preview("--all", "--to", to)
r = bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
assert "Switched 1 of 2 confirmed panes. 0 need you, 1 skipped." in r.stdout and "Not started: the run was interrupted." in r.stdout and "w1:p2" not in poked(), (r.stdout, r.stderr)
assert "Interrupted while its draft was being put back" in r.stdout and "Interrupted. No other pane was started." in r.stdout and "stopped between steps" not in r.stdout, r.stdout
assert "only draft" not in r.stdout + r.stderr
ok("a Ctrl-C while a draft is put back says where the draft is and starts no other pane")

# ---------------------------------------------------------------- a firstmate home outside the usual folders is known by its layout
write_fm_script(); write_kit()
def make_home(folder, spawn=True, state=True, scripts=()):
    if state: (folder / "state").mkdir(parents=True, exist_ok=True)
    (folder / "bin").mkdir(parents=True, exist_ok=True)
    if spawn: (folder / "bin" / "fm-spawn.sh").write_text("#!/bin/sh\n")
    for name, body in scripts:
        (folder / "bin" / name).write_text(body); (folder / "bin" / name).chmod(0o755)
    return folder
def worker_record(folder, pid):
    (folder / "state" / "made-up-worker.meta").write_text(
        f"backend=herdr\nherdr_session=e2e\nwindow=e2e:{pid}\nherdr_workspace_id=w1\nherdr_tab_id=w1:t1\nherdr_pane_id={pid}\n")
ran = root / "own-ran.log"
own = make_home(home / "code" / "own-firstmate", scripts=[(name, f"#!/bin/sh\necho ran >> '{ran}'\n") for name in ("fm-account-switch.sh", "fm-ctx-gauge.sh")])
(own / "projects" / "thing").mkdir(parents=True)
only_state = make_home(home / "code" / "only-state", spawn=False)
only_spawn = make_home(home / "code" / "only-spawn", state=False)
worker_record(own, "w1:p44")
to = "own-home"; account(to, "work")
numbers = many(("w1:p41", {}), ("w1:p42", {"cwd": str(own)}), ("w1:p43", {}), ("w1:p44", {}), ("w1:p45", {"cwd": str(only_state)}), ("w1:p46", {"cwd": str(only_spawn)}))
s = state(); s["panes"]["w1:p43"]["foreground_cwd"] = str(own / "projects" / "thing"); save(s)
p = bulk_preview("--all", "--to", to)
assert [k for k, row in rows(p).items() if row["action"] == "switch"] == ["w1:p41", "w1:p45", "w1:p46"], p["panes"]
for k in ("w1:p42", "w1:p43", "w1:p44"):
    assert rows(p)[k]["reason"] == "fleet_pane" and "does not run that home's switch" in rows(p)[k]["detail"], (k, rows(p)[k])
assert "--fleet-home '~/code/own-firstmate'" in p["firstmate_note"] and not ran.exists(), (p["firstmate_note"], ran.exists())
assert preview(f"w1:p42:{id8(numbers['w1:p42'])}", to)["refused"]["reason"] == "fleet_pane"
bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=0)
assert poked() == ["w1:p41", "w1:p45", "w1:p46"] and not ran.exists(), poked()
ok("a folder at or under one holding bin/fm-spawn.sh and state/ is a firstmate home: its panes and its workers are left alone, and none of its scripts is run")
numbers = many(("w1:p42", {"cwd": str(own)}))
p = bulk_preview("--all", "--to", to, "--fleet-home", str(own))
assert "~/code/own-firstmate" in [f["home"] for f in p["firstmate"]] and ran.exists(), p["firstmate"]
ok("a home named with --fleet-home is called like any other")

usual = make_home(home / "workspace" / "firstmate", scripts=[("fm-account-switch.sh", fm_script.read_text())])
worker_record(usual, "w1:p52")
numbers = many(("w1:p51", {}), ("w1:p52", {})); fm_clear()
kept = env.pop("HERDR_ORGANIZER_OWNER_STATE_DIRS")  # the usual folders are looked at only without the override
try:
    p = bulk_preview("--all", "--to", to)
finally:
    env["HERDR_ORGANIZER_OWNER_STATE_DIRS"] = kept
assert rows(p)["w1:p51"]["action"] == "switch" and rows(p)["w1:p52"]["reason"] == "fleet_pane", p["panes"]
assert "~/workspace/firstmate" in [f["home"] for f in p["firstmate"]], p["firstmate"]
(usual / "bin" / "fm-spawn.sh").unlink(); numbers = many(("w1:p52", {}))
kept = env.pop("HERDR_ORGANIZER_OWNER_STATE_DIRS")
try:
    p = bulk_preview("--all", "--to", to)
finally:
    env["HERDR_ORGANIZER_OWNER_STATE_DIRS"] = kept
assert rows(p)["w1:p52"]["action"] == "switch" and "~/workspace/firstmate" not in [f["home"] for f in p["firstmate"]], p["panes"]
ok("~/workspace/firstmate laid out as a home is one of the usual homes, with no pane in it: its records count and its switch is called")

# ---------------------------------------------------------------- record keeping never reaches the main home
(usual / "bin" / "fm-spawn.sh").write_text("#!/bin/sh\n")
worker_record(usual, "w1:p98")  # stale: its worker sits in the tab that carries its label
other = fm / "state" / "made-up-other.meta"
other.write_text("backend=herdr\nherdr_session=e2e\nwindow=e2e:w1:p99\nherdr_workspace_id=w1\nherdr_tab_id=w1:t1\nherdr_pane_id=w1:p99\n")
numbers = many(("w1:p52", {}), ("w1:p53", {}), ("w1:p54", {"cwd": str(usual)}))
s = state()
s["tabs"] += [{"workspace_id": "w1", "tab_id": "w1:t2", "label": "fm-made-up-worker"}, {"workspace_id": "w1", "tab_id": "w1:t3", "label": "fm-made-up-other"}]
s["panes"]["w1:p52"]["tab_id"], s["panes"]["w1:p53"]["tab_id"] = "w1:t2", "w1:t3"
save(s)
before = {path.name: path.read_text() for path in (usual / "state").iterdir()}
kept = env.pop("HERDR_ORGANIZER_OWNER_STATE_DIRS")
try:
    r = run("relink-owner-records", "--execute", "--confirm", "e2e", check=0)
    p = bulk_preview("--all", "--to", to)
finally:
    env["HERDR_ORGANIZER_OWNER_STATE_DIRS"] = kept
assert {path.name: path.read_text() for path in (usual / "state").iterdir()} == before, (r.stdout, sorted(path.name for path in (usual / "state").iterdir()))
assert "herdr_pane_id=w1:p53" in other.read_text() and "made-up-other" in r.stdout and "made-up-worker" not in r.stdout, r.stdout
assert rows(p)["w1:p54"]["reason"] == "fleet_pane", p["panes"]
for path in (fm / "state").glob("made-up-other.meta*"):
    path.unlink()
ok("relink-owner-records leaves the records of ~/workspace/firstmate as they are, and switch-bulk --all still skips a pane that works there")
n, main_to, _ = fresh("a handoff saved in the main home", handoff={"doc_path": str(usual / "data" / "handoffs" / "made-up-doc.md")})  # the pane works elsewhere
kept = env.pop("HERDR_ORGANIZER_OWNER_STATE_DIRS")
try:
    r, out = execute(ref("w1:p1", n), main_to, check=0)
finally:
    env["HERDR_ORGANIZER_OWNER_STATE_DIRS"] = kept
assert record_of(out)["state"] == "sent", record_of(out)
(usual / "bin" / "fm-spawn.sh").unlink()
ok("a handoff that a session saves in ~/workspace/firstmate/data/handoffs is accepted")

# ---------------------------------------------------------------- two starts that fail with none working between them stop the run
write_fm_script(); write_kit()
def bulk_run(to, *panes):
    account(to, "work")
    numbers = many(*panes); fm_clear()
    p = bulk_preview("--all", "--to", to); fm_clear()
    return bulk("--all", "--to", to, "--execute", "--confirm", p["confirm"], check=1)
NOT_STARTED = "Not started: two panes had no fresh Claude come up, and none came up between them."
r = bulk_run("dead-1", ("w1:p1", {"launch_mode": "dies"}), ("w1:p2", {"launch_mode": "dies"}), ("w1:p3", {}), ("w1:p4", {}), ("w1:p5", {"cwd": str(fm / "data")}))
assert poked() == ["w1:p1", "w1:p2"] and "Switched 0 of 4 confirmed panes. 2 need you, 3 skipped." in r.stdout and r.stdout.count(NOT_STARTED) == 3, (poked(), r.stdout)
assert "Stopped: two panes had no fresh Claude come up under account 'dead-1', and none came up between them." in r.stdout and not [c for c in fm_calls() if "--execute" in c], (r.stdout, fm_calls())
ok("two panes whose fresh Claude does not come up stop the run: no other pane is touched and no firstmate home is called")
r = bulk_run("dead-2", ("w1:p1", {"launch_mode": "trust"}), ("w1:p2", {"record_dir": str(home / ".claude-elsewhere")}), ("w1:p3", {}))
assert poked() == ["w1:p1", "w1:p2"] and NOT_STARTED in r.stdout, (poked(), r.stdout)
ok("a fresh Claude that waits on a question and one under another account count as not come up")
r = bulk_run("dead-3", ("w1:p1", {**copy_way, "record_dir": str(home / ".claude-elsewhere")}), ("w1:p2", {**copy_way, "record_dir": str(home / ".claude-elsewhere")}), ("w1:p3", {}))
assert poked() == ["w1:p1", "w1:p2"] and NOT_STARTED in r.stdout, (poked(), r.stdout)
ok("a resumed session that does not come up counts the same on the copy way")
r = bulk_run("dead-4", ("w1:p1", {"launch_mode": "dies"}), ("w1:p2", {}), ("w1:p3", {"launch_mode": "dies"}), ("w1:p4", {"launch_mode": "silent"}),
             ("w1:p5", {"launch_mode": "dies"}), ("w1:p6", {**copy_way, "handoff": {"permission": True}}), ("w1:p7", {"launch_mode": "dies"}), ("w1:p8", {}))
assert poked() == [f"w1:p{n}" for n in range(1, 9)] and "Switched 2 of 8" in r.stdout and NOT_STARTED not in r.stdout, (poked(), r.stdout)
ok("a new Claude that comes up starts the count again, also when its pane stops at a later step, on either way")
r = bulk_run("dead-5", ("w1:p1", {"launch_mode": "dies"}), ("w1:p2", {"agent": "codex"}), ("w1:p3", {"handoff": {"permission": True}}),
             ("w1:p4", {"exit_mode": "ignores"}), ("w1:p5", {"launch_mode": "dies"}), ("w1:p6", {}))
assert poked() == ["w1:p1", "w1:p3", "w1:p4", "w1:p5"] and NOT_STARTED in r.stdout, (poked(), r.stdout)
ok("a pane the run leaves alone or one stopped before any start leaves the count as it was")

# ---------------------------------------------------------------- the preview says that sessions are told to stop their background work
numbers = many(("w1:p1", {}))
r = bulk("--all", "--to", to, check=0)
assert "Each session marked \"switch\" is told to stop its background tasks and scheduled jobs" in r.stdout, r.stdout
ok("the preview says sessions are told to stop their background work")

# ---------------------------------------------------------------- SIGTERM and SIGHUP end the run the way Ctrl-C does
write_kit(); to = "signals"; account(to)
def signal_run(*panes):
    numbers = many(*panes)
    p = bulk_preview("--all", "--to", to)
    return [*CLI, "switch-bulk", "--all", "--to", to, "--execute", "--confirm", p["confirm"]]
def records_in(folder, draft):
    found = [json.loads(path.read_text()) for path in folder.glob("*.json")]
    return [record["panes"]["w1:p1"] for record in found if record["panes"].get("w1:p1", {}).get("draft") == draft]
TYPED = "the command that starts the fresh Claude was typed, and it was not given its handoff"
r = subprocess.run(signal_run(("w1:p1", {"composer": "draft for term", "signal_on_launch": "TERM"}), ("w1:p2", {})), env=env, capture_output=True, text=True, timeout=120)
assert r.returncode == 1 and TYPED in r.stdout and "Switched 0 of 2" in r.stdout and "Not started: the run was interrupted." in r.stdout and poked() == ["w1:p1"], (r.returncode, r.stdout, r.stderr)
assert "draft for term" not in r.stdout + r.stderr, r.stdout
runs = Path(r.stdout.split("Run records: ")[1].splitlines()[0])
assert [x["state"] for x in records_in(runs, "draft for term")] == ["interrupted"]
summaries = set(runs.glob("*-summary.txt"))
assert not summaries and "summary is also saved" not in r.stdout, (summaries, r.stdout)
ok("SIGTERM ends the run as Ctrl-C does: the summary, the hand line, the draft and the run record are all there, and no summary file")

proc = subprocess.Popen(signal_run(("w1:p1", {"composer": "draft for hup", "signal_on_launch": "HUP"}), ("w1:p2", {})), env=env,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
proc.stdout.close(); proc.stderr.close()  # the terminal is gone: every write fails from now on
assert proc.wait(timeout=120) == 1, proc.returncode
assert poked() == ["w1:p1"] and [x["state"] for x in records_in(runs, "draft for hup")] == ["interrupted"], poked()
new = set(runs.glob("*-summary.txt")) - summaries
assert len(new) == 1, new
saved = next(iter(new)); said = saved.read_text()
assert TYPED in said and "To finish by hand:" in said and "Switched 0 of 2" in said and "draft for hup" not in said and stat.S_IMODE(saved.stat().st_mode) == 0o600, said
ok("with the terminal closed, SIGHUP still leaves the run record, the saved draft and a private summary file with the hand line")

n, kept_to, _ = fresh("a signal before the exit", composer="draft kept", signal_on_prompt="TERM", signal_on_paste="HUP")  # one pane: its pid record says where its Claude runs
p = bulk_preview("--all", "--to", kept_to)
r = subprocess.run([*CLI, "switch-bulk", "--all", "--to", kept_to, "--execute", "--confirm", p["confirm"]], env=env, capture_output=True, text=True, timeout=120)
assert r.returncode == 1 and "Switched 0 of 1" in r.stdout and "/exit" not in typed(), (r.returncode, r.stdout, r.stderr)
assert state()["internal"]["w1:p1"]["composer"] == "draft kept" and [x["draft_pasted"] for x in records_in(runs, "draft kept")] == [True], state().get("pasted")
later = set(runs.glob("*-summary.txt")) - summaries - {saved}
assert len(later) == 1 and str(next(iter(later))) in r.stdout and "Switched 0 of 1" in next(iter(later)).read_text(), (later, r.stdout)
ok("a signal before /exit puts the draft back, a second signal does not cut that short, and a SIGHUP that is not the first saves the summary")

numbers = many(("w1:p1", {}))
p = bulk_preview("--all", "--to", to)
summaries = set(runs.glob("*-summary.txt"))
proc = subprocess.Popen([*CLI, "switch-bulk", "--all", "--to", to, "--execute", "--confirm", p["confirm"]], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
proc.stdout.close(); proc.stderr.close()
assert proc.wait(timeout=120) == 0, proc.returncode
new = set(runs.glob("*-summary.txt")) - summaries
assert len(new) == 1 and "Switched 1 of 1" in next(iter(new)).read_text(), new
ok("a terminal that refuses a write leaves the summary in a file, with no signal")

r = subprocess.run(signal_run(("w1:p1", {"signal_on_launch": "HUP"}), ("w1:p2", {})), env=env, capture_output=True, text=True, timeout=120,
                   preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_IGN))
assert r.returncode == 0 and "Switched 2 of 2" in r.stdout, (r.returncode, r.stdout, r.stderr)
ok("a run started with SIGHUP ignored (nohup) goes on")

write_fm_script()  # an executable script, whose words the next lines replace
started, cleaned = root / "fm-term-started", root / "fm-term-cleaned"
fm_script.write_text(f"""#!/bin/bash
case " $* " in *" --execute "*) trap "kill \\$!; : > '{cleaned}'; exit 1" TERM; : > '{started}'; sleep 30 & wait $! ;; esac
exit 0
""")
to = "term-home"; account(to, "work")
numbers = many(("w1:p1", {"cwd": str(fm / "data")}))
p = bulk_preview("--all", "--to", to)
proc = subprocess.Popen([*CLI, "switch-bulk", "--all", "--to", to, "--execute", "--confirm", p["confirm"]], env=env, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True, start_new_session=True,
                        preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_IGN))  # as a background job: its script cannot be interrupted
for _ in range(600):
    if started.exists(): break
    time.sleep(0.05)
assert started.exists()
time.sleep(0.3)
proc.send_signal(signal.SIGTERM)  # to the run alone: its script is told by the run
said, errors = proc.communicate(timeout=60)
assert cleaned.exists() and proc.returncode == 1 and "Interrupted while firstmate home ~/fm-homes/h1" in said, (proc.returncode, said, errors)
write_fm_script()
ok("SIGTERM during firstmate's switch tells that script to stop, waits for it and says where the run stopped")

# ---------------------------------------------------------------- the two flags the organizer page uses: --skip-firstmate and --progress-file
write_fm_script(); write_kit(); to = "paged"; account(to, "work")
numbers = many(("w1:p1", {}), ("w1:p2", {"cwd": str(fm / "data")}), ("w1:p3", {"exit_mode": "no_prompt"}))
named = [word for k in ("w1:p1", "w1:p2", "w1:p3") for word in ("--pane", f"{k}:{id8(numbers[k])}")]
fm_clear()
p = bulk_preview(*named, "--to", to, "--skip-firstmate")
assert fm_calls() == [] and p["firstmate"] == [] and p["firstmate_note"] is None and p["confirm"].count(":") == 3, (p, fm_calls())
assert rows(p)["w1:p2"]["action"] == "skip" and rows(p)["w1:p2"]["detail"] == "This pane belongs to firstmate, which switches its own sessions.", p["panes"]
assert "--skip-firstmate" in bulk(*named, "--to", to, "--skip-firstmate", check=0).stdout.split("--execute")[0]
ok("--skip-firstmate runs no firstmate script, lists a firstmate pane as skipped and keeps the flag in the line that runs it")
progress = root / "progress.jsonl"
r = bulk(*named, "--to", to, "--skip-firstmate", "--progress-file", str(progress), check=1); assert "--progress-file only applies" in r.stderr and not progress.exists() and poked() == []
(root / "elsewhere").write_text("kept"); progress.symlink_to(root / "elsewhere")
r = bulk("--json", *named, "--to", to, "--skip-firstmate", "--progress-file", str(progress), "--execute", "--confirm", p["confirm"], check=1)
assert "could not be made as a new file" in r.stderr and (root / "elsewhere").read_text() == "kept" and poked() == [], r.stderr
progress.unlink()
ok("--progress-file is only for a run, and a path that exists, a link included, is refused before anything is typed")
out = json.loads(bulk("--json", *named, "--to", to, "--skip-firstmate", "--progress-file", str(progress), "--execute", "--confirm", p["confirm"], check=1).stdout)
events = [json.loads(line) for line in progress.read_text().splitlines()]
assert stat.S_IMODE(progress.stat().st_mode) == 0o600 and fm_calls() == [], oct(progress.stat().st_mode)
assert [(e["event"], e.get("pane_id") or (e.get("row") or {}).get("pane_id")) for e in events] == [
    ("running", "w1:p1"), ("done", "w1:p1"), ("done", "w1:p2"), ("running", "w1:p3"), ("done", "w1:p3"), ("end", None)], events
assert events[0]["record"] == Path(rows(out)["w1:p1"]["record"]).name and events[1]["row"]["state"] == "sent" and events[1]["row"]["resume"] == []
assert [e["row"] for e in events if e["event"] == "done"] == out["panes"] and events[-1]["interrupted"] is False
ok("--progress-file says when a pane's record exists, each pane's result as it ends, and the end")
failed = events[4]["row"]
assert failed["state"] == "needs_you" and failed["reason"] == "no_shell_prompt" and [step["where"] for step in failed["resume"]] == ["shell", "claude"], failed
step, then = failed["resume"]
assert step["copy"].startswith("CLAUDE_CONFIG_DIR=") and step["copy"].endswith(" claude") and step["say"].startswith("/exit was typed") and "w1:p" not in step["say"], step
assert step["line"] in out["resume_lines"] and step["line"].startswith("Ordinary / work (w1:p3): ") and step["copy"] in step["line"]
assert then["line"] is None and then["say"] == "Then, once Claude is up under account 'paged', type this into it." and then["copy"].startswith("Read ") and then["copy"] in step["line"], then
assert None not in out["resume_lines"], out["resume_lines"]
ok("a stopped pane's resume steps say in words what to do and hold each text to copy, behind the same line the terminal prints")
to = "paged-kit"; there = account(to, "work")
numbers = many(("w1:p1", {"on_prompt_write": {"path": str(there / "settings.json"), "text": "{broken"}}))  # the kit cannot be applied once the handoff is written
p = bulk_preview("--pane", f"w1:p1:{id8(numbers['w1:p1'])}", "--to", to, "--skip-firstmate")
out = json.loads(bulk("--json", "--pane", f"w1:p1:{id8(numbers['w1:p1'])}", "--to", to, "--skip-firstmate", "--execute", "--confirm", p["confirm"], check=1).stdout)
step, = rows(out)["w1:p1"]["resume"]
assert rows(out)["w1:p1"]["reason"] == "kit_not_applied" and typed() == [] and step["where"] == "file" and step["copy"].endswith(".md") and step["copy"] in step["line"], (out["panes"], step)
ok("a session that stops before /exit says nothing was stopped and holds the path of its handoff to copy")
to = "paged-asks"; account(to)
numbers = many(("w1:p1", {"handoff": {"permission": True}}))
named = ["--pane", f"w1:p1:{id8(numbers['w1:p1'])}", "--to", to, "--skip-firstmate"]
p = bulk_preview(*named)
asked = root / "asked.jsonl"
r = bulk("--json", *named, "--progress-file", str(asked), "--execute", "--confirm", p["confirm"], check=1)
assert "git -C /tmp/x status" in rows(json.loads(r.stdout))["w1:p1"]["note"], r.stdout
assert "git -C /tmp/x" not in asked.read_text() + r.stderr, (asked.read_text(), r.stderr)
done, = [json.loads(line)["row"] for line in asked.read_text().splitlines() if json.loads(line)["event"] == "done"]
assert done["reason"] == "blocked" and done["note"] is None and done["detail"] == "The session is waiting for an answer to a dialog.", done
ok("the command a permission prompt waits on goes to the terminal only: neither the progress file nor stderr beside it holds it")
SECRET = "made-up-option-value-that-must-not-leave"
options = ["claude", "--append-system-prompt", f"- {SECRET}", "--dangerously-skip-permissions", "--disallowedTools", "Bash", "--verbose", "--model", "opus"]
to = "paged-values"; there = account(to)
numbers = many(("w1:p1", {"exit_mode": "no_prompt", "argv": options}), ("w1:p2", {"refuse_start": True, "argv": options}),
               ("w1:p3", {"limit_menu": True, "status": "blocked", "resume_mode": "blocked", "argv": options}),  # the copy way: resumed with its options
               ("w1:p4", {"exit_mode": "no_prompt", "argv": ["claude", "--dangerously-skip-permissions", "--verbose"]}))  # flags only
named = [word for k in ("w1:p1", "w1:p2", "w1:p3", "w1:p4") for word in ("--pane", f"{k}:{id8(numbers[k])}")] + ["--to", to, "--skip-firstmate"]
p = bulk_preview(*named)
assert SECRET not in json.dumps(p) and p["panes"][0]["launch_options"] == ["--append-system-prompt", "--dangerously-skip-permissions", "--disallowedTools", "--verbose", "--model"], p
valued = root / "valued.jsonl"
r = bulk("--json", *named, "--progress-file", str(valued), "--execute", "--confirm", p["confirm"], check=1)
out = json.loads(r.stdout); found = rows(out)
assert SECRET not in valued.read_text() + r.stderr, "no file and no log gets an option value"
records = [Path(row["record"]).read_text() for row in out["panes"]]
assert all(SECRET not in text for text in records), "nor does a run record"
done = {row["pane_id"]: row for row in (json.loads(line).get("row") for line in valued.read_text().splitlines()) if row}
step, then = done["w1:p1"]["resume"]
assert step["copy"].endswith(" claude --verbose") and then["copy"].startswith("Read "), (step, then)
assert "also started with --append-system-prompt, --disallowedTools, --model. Their values are not kept here" in step["say"] and "--model" in step["line"], step
assert "--dangerously-skip-permissions" not in step["copy"] and "Left off this line until those are back: --dangerously-skip-permissions." in step["say"], step
assert any(SECRET in line and "--dangerously-skip-permissions" in line for line in out["resume_lines"]), "the terminal still gets the whole line to type"
alone = done["w1:p4"]["resume"][0]
assert alone["copy"].endswith(" claude --dangerously-skip-permissions --verbose") and "Left off" not in alone["say"], alone
assert done["w1:p2"]["reason"] == "herdr_error" and done["w1:p2"]["detail"] == "Herdr refused or failed a call.", done["w1:p2"]
step, then = done["w1:p2"]["resume"]
assert step["where"] == "shell" and "may not have been typed or submitted. Only if the pane shows a shell prompt without it, run this." in step["say"], step
assert step["copy"].endswith(" claude --verbose") and "also started with --append-system-prompt" in step["say"] and then["where"] == "claude" and then["copy"].startswith("Read "), (step, then)
resumed, = done["w1:p3"]["resume"]
assert resumed["copy"].endswith(f"claude --resume {sid_for(numbers['w1:p3'])} --verbose") and "also started with --append-system-prompt, --disallowedTools, --model." in resumed["say"] and "Left off this line" in resumed["say"], resumed
ok("a launch option's value reaches the terminal only: the progress file, the records and stderr hold the flags and the names, a Herdr refusal included")
to = "paged-draft"; account(to)
numbers = many(("w1:p1", {"composer": "a private draft", "exit_mode": "no_prompt"}))
named = ["--pane", f"w1:p1:{id8(numbers['w1:p1'])}", "--to", to, "--skip-firstmate"]
p = bulk_preview(*named)
drafted = root / "drafted.jsonl"
out = json.loads(bulk("--json", *named, "--progress-file", str(drafted), "--execute", "--confirm", p["confirm"], check=1).stdout)
done, = [event["row"] for event in map(json.loads, drafted.read_text().splitlines()) if event["event"] == "done"]
step = done["resume"][-1]
assert done["draft_left"] is True and step["where"] == "file" and step["copy"] == done["record"] and step["line"] == out["resume_lines"][-1], (done, out["resume_lines"])
assert "Its unsent draft was not put back." in step["say"] and "paste it after typing the resume message" in step["say"], step
assert "a private draft" not in drafted.read_text(), "the draft stays in the run record"
ok("a stopped pane whose draft was not put back has a step that says so, when to paste it and which file holds it, and never the draft")
to = "paged-elsewhere"; there = account(to)
numbers = many(("w1:p1", {"launch_mode": "silent", "then_runs_under": str(home / ".claude-elsewhere")}))
named = ["--pane", f"w1:p1:{id8(numbers['w1:p1'])}", "--to", to, "--skip-firstmate"]
p = bulk_preview(*named)
paged = root / "elsewhere.jsonl"
bulk("--json", *named, "--progress-file", str(paged), "--execute", "--confirm", p["confirm"], check=1)
step, = [line["row"] for line in map(json.loads, paged.read_text().splitlines()) if line["event"] == "done"][0]["resume"]
assert step["where"] == "claude" and step["copy"].startswith("Read ") and step["say"].startswith("A Claude in that pane now runs under another account"), step
assert step["say"].endswith("type this into it."), step
ok("the page's step for a Claude under another account after the send names it and offers the words")
fm_script.unlink()
print("ALL SWITCH-RESTART CHECKS PASSED")
