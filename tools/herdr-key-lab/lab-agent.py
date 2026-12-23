#!/usr/bin/env python3
"""A stand-in agent for the Herdr key lab (README "Stopping an agent", ROADMAP N6). It is NOT a real agent: it runs in a pane of a throwaway lab session, reads the keys
Conn sends with `pane.send_keys`, behaves like an agent that a key interrupts (or ignores the key, or waits at a prompt), and reports its state to Herdr the way an agent's
hook does (`herdr pane report-agent`), always through the firstmate lab helper (`fm-herdr-lab.sh run <lab session> ...`), never through an ambient session.

usage: lab-agent.py --helper H --session fm-lab-... --pane w1:p1 [--label claude] [--mode interrupts|ignores|blocked|devin] [--presses 1|2] [--stop-key esc|ctrl+c]
                    [--delay 0.8] [--log FILE]

  interrupts  reports `working`; the stop key (after `--presses` of them within 1.5 s) prints "Interrupted" and, `--delay` seconds later, reports `idle`
  ignores     reports `working` and never changes (an agent that does not stop)
  devin       Devin's Escape rules as Firstmate verified them (fm_control_interrupt_arm_signal, _press_gap, _hazard_signal): reports `working`; one Escape draws "esc again to
              interrupt" (and stops nothing), a second Escape after that prints "Interrupted" and, `--delay` seconds later, reports `idle`; on an idle agent two Escapes less than
              0.15 s apart draw the revert picker ("Revert to step:" and a revert footer), one Escape closes it and an Enter while it is open prints REVERTED (the harm the armed
              plan exists to avoid). Meant to be reported to Herdr as `--label devin`
  blocked     reports `blocked` and draws a three-answer prompt; 1, 2, y or Enter on a chosen 1 or 2 move it to `working` and then `idle`; 3, n, Esc or Ctrl+C reject it to `idle`;
              up and down only move the selection
"""
import argparse, os, select, subprocess, sys, termios, time, tty

ap = argparse.ArgumentParser()
ap.add_argument("--helper", required=True)
ap.add_argument("--session", required=True)
ap.add_argument("--pane", required=True)
ap.add_argument("--label", default="claude")
ap.add_argument("--mode", default="interrupts")
ap.add_argument("--presses", type=int, default=1)
ap.add_argument("--stop-key", default="esc")          # esc or ctrl+c: what interrupts this stand-in
ap.add_argument("--log", default="")
ap.add_argument("--delay", type=float, default=0.8)   # seconds between the key and the state report
args = ap.parse_args()
assert args.session.startswith("fm-lab-"), "refusing a session that is not a lab session"
seq = int(time.time())

def log(s):
    if args.log:
        with open(args.log, "a") as f: f.write(f"{time.time():.3f} {s}\n")

def report(state):
    global seq
    seq += 1
    r = subprocess.run([args.helper, "run", args.session, "pane", "report-agent", "--source", "conn-lab", "--agent", args.label,
                        "--state", state, "--seq", str(seq), args.pane], capture_output=True, text=True)
    log(f"report {state} rc={r.returncode} {r.stderr.strip()[:120]}")

def say(s):
    sys.stdout.write(s.replace("\n", "\r\n") + "\r\n"); sys.stdout.flush()

def read_key(fd):
    b = os.read(fd, 1)
    if b != b"\x1b": return {b"\r": "enter", b"\n": "enter", b"\x03": "ctrl+c", b"\x15": "ctrl+u", b"\x7f": "backspace"}.get(b, b.decode(errors="replace"))
    r, _, _ = select.select([fd], [], [], 0.05)
    if not r: return "esc"
    rest = os.read(fd, 8)
    return {b"[A": "up", b"[B": "down", b"OA": "up", b"OB": "down", b"[C": "right", b"[D": "left"}.get(rest, "esc+" + rest.decode(errors="replace"))

def screen_prompt(sel):
    say("Do you want to allow this agent to fetch https://example.invalid/?")
    for i, t in enumerate(["Yes", "Yes, and don't ask again", "No"], 1):
        say(f" {'>' if sel == i else ' '} {i}. {t}")

fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)
try:
    say(f"LAB AGENT label={args.label} mode={args.mode} stop={args.stop_key} presses={args.presses} pane={args.pane}")
    state = "blocked" if args.mode == "blocked" else "working"
    sel = 1
    if state == "blocked": screen_prompt(sel)
    else: say("working... (a stand-in: nothing is being done)")
    report(state)
    last_stop = 0.0
    armed_until = 0.0
    last_esc = 0.0
    picker = False
    while True:
        if args.mode == "devin" and armed_until > 0:
            # Devin draws its signal for about three seconds and then takes it away.
            wait = armed_until - time.time()
            if wait <= 0 or not select.select([fd], [], [], wait)[0]:
                armed_until = 0.0
                sys.stdout.write("\r\x1b[2K"); sys.stdout.flush()
                continue
        k = read_key(fd)
        log(f"key {k!r} state={state}")
        if args.mode != "devin": say(f"[lab] key={k}")      # Devin's signal sits on the cursor line: a log line there would bury it
        if args.mode == "ignores":
            say("[lab] ignored"); continue
        if args.mode == "devin":
            now = time.time()
            if state == "working":
                if k == "esc":
                    if armed_until > now:
                        armed_until = 0.0
                        sys.stdout.write("\r\x1b[2K"); sys.stdout.flush()
                        say("[lab] Interrupted"); time.sleep(args.delay); state = "idle"; report(state)
                    else:
                        armed_until = now + 3.0
                        sys.stdout.write("esc again to interrupt"); sys.stdout.flush()
                continue
            if picker:
                if k == "esc":
                    picker = False; say("[lab] picker closed")
                elif k == "enter":
                    say("[lab] REVERTED")
                continue
            if k == "esc":
                if now - last_esc < 0.15:
                    picker = True
                    say("Revert to step: 1"); say("\u21b5 revert")
                last_esc = now
            continue
        if state == "blocked":
            if k in ("up", "down"):
                sel = max(1, min(3, sel + (1 if k == "down" else -1))); screen_prompt(sel)
            elif k in ("1", "y") or (k == "enter" and sel in (1, 2)) or k == "2":
                say("[lab] allowed"); time.sleep(args.delay); state = "working"; report(state)
                time.sleep(args.delay); say("[lab] done"); state = "idle"; report(state)
            elif k in ("3", "n", "esc", "ctrl+c") or (k == "enter" and sel == 3):
                say("[lab] rejected"); time.sleep(args.delay); state = "idle"; report(state)
            continue
        if state == "working" and k == args.stop_key:
            now = time.time()
            if args.presses == 2 and now - last_stop > 1.5:
                last_stop = now; say("[lab] press again to interrupt"); continue
            say("[lab] Interrupted"); time.sleep(args.delay); state = "idle"; report(state)
        elif state == "idle":
            say(f"[lab] (idle) {k}")
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
