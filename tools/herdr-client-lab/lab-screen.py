#!/usr/bin/env python3
"""A stand-in agent screen for the Herdr client lab (ROADMAP N4, tools/herdr-client-lab/run-lab.sh). It is NOT a real agent: it runs in a pane of a throwaway lab
session and only draws a screen and records what reaches it. Nothing here calls Herdr.

usage: lab-screen.py --session fm-lab-... --label W01-T1 [--mode claude|codex|fleet] [--log FILE] [--scrollback N] [--scrollback-width W] [--mouse] [--focus-events]
                     [--helper H --pane w1:p1]

  claude  a box-drawing prompt, 24-bit colour, ruled lines the width of the pane and a status line that changes once a second (the shape of a Claude Code screen)
  codex   the same with another layout and a plain 256-colour status line (the shape of a Codex screen)
  fleet   one marker line `<label> tick N` every two seconds; the cheap stand-in for the other agents of a 30-agent fleet
Every mode shows the marker `<label> tick N`, so a lab can tell which stand-in a client's screen shows.

Every stand-in writes to --log, one line per fact:
  `<epoch> size <cols> <rows>`   the pane's window size, at start and after every SIGWINCH it receives
  `<epoch> bytes <hex>`          the bytes it received (a key, a mouse report, a paste), capped at 64 per line
--scrollback N first prints N numbered lines of --scrollback-width characters (default 150), the stuff of check 3 (scrollback after a drag).
--mouse asks the terminal for mouse reports (SGR, button and wheel), as a TUI that uses the mouse does, so a lab can see whether a click or a wheel ever reaches an agent.
--focus-events asks for focus-in and focus-out reports.
--probe makes every redraw also emit one each of an OSC 52 clipboard set (the text `lab-clip`), a kitty graphics image (1 by 1 pixel), a sixel image and an OSC 8 link, so a lab can see
which of them a Herdr client passes through (check 10, direct attach).
--helper and --pane make the stand-in report itself to Herdr as a working agent (`pane report-agent`, as an agent's hook does), through the firstmate lab helper's
`run <lab session>` only, so the lab session lists it as an agent (the sidebar, `agent focus` and `agent attach` need one). It is reported once, at start.
"""
import argparse, fcntl, os, select, signal, struct, subprocess, sys, termios, time, tty

ap = argparse.ArgumentParser()
ap.add_argument("--session", required=True)
ap.add_argument("--label", default="lab")
ap.add_argument("--mode", default="fleet", choices=["claude", "codex", "fleet"])
ap.add_argument("--log", default="")
ap.add_argument("--scrollback", type=int, default=0)
ap.add_argument("--scrollback-width", type=int, default=150)
ap.add_argument("--mouse", action="store_true")
ap.add_argument("--focus-events", action="store_true")
ap.add_argument("--probe", action="store_true")
ap.add_argument("--helper", default="")
ap.add_argument("--pane", default="")
args = ap.parse_args()
assert args.session.startswith("fm-lab-"), "refusing a session that is not a lab session"

resized = [True]
signal.signal(signal.SIGWINCH, lambda *_: resized.__setitem__(0, True))

def log(s):
    if args.log:
        with open(args.log, "a") as f:
            f.write(f"{time.time():.3f} {s}\n")

def report_agent():
    if not (args.helper and args.pane):
        return
    label = "codex" if args.mode == "codex" else "claude"
    r = subprocess.run([args.helper, "run", args.session, "pane", "report-agent", "--source", "conn-lab", "--agent", label,
                        "--state", "working", "--seq", str(int(time.time())), args.pane], capture_output=True, text=True)
    log(f"report working rc={r.returncode} {r.stderr.strip()[:120]}")

def size():
    try:
        rows, cols = struct.unpack("hhhh", fcntl.ioctl(1, termios.TIOCGWINSZ, b"\0" * 8))[:2]
        return cols, rows
    except OSError:
        return 80, 24

def out(s):
    os.write(1, s.encode())

def rgb(r, g, b, text):
    return f"\x1b[38;2;{r};{g};{b}m{text}\x1b[0m"

PROBE = ("\x1b]52;c;bGFiLWNsaXA=\x07" "\x1b_Ga=T,f=24,s=1,v=1,t=d;/wAA\x1b\\" "\x1bPq\"1;1;1;1#0;2;100;0;0#0!1~\x1b\\"
         "\x1b]8;;https://example.invalid/lab\x1b\\lab-link\x1b]8;;\x1b\\")

def draw(cols, rows, n):
    out("\x1b[2J\x1b[H")
    if args.probe:
        out(PROBE)
    w = max(cols, 20)
    if args.mode == "claude":
        lines = [
            "\x1b[38;2;217;119;87m" + "╭" + "─" * (w - 2) + "╮" + "\x1b[0m",
            "│ " + rgb(217, 119, 87, "✻ Welcome to Claude Code (a lab stand-in, not an agent)".ljust(w - 4)[:w - 4]) + " │",
            "│ " + f"  label {args.label}   pane {w} columns by {rows} rows".ljust(w - 4)[:w - 4] + " │",
            "\x1b[38;2;217;119;87m" + "╰" + "─" * (w - 2) + "╯" + "\x1b[0m",
            "",
            rgb(120, 200, 120, "● ") + "Read(README.md)  " + rgb(150, 150, 150, "(lines 1 to 120)"),
            rgb(120, 200, 120, "● ") + "Update(Sources/Conn/App.swift)",
            "  " + rgb(255, 120, 120, "- let old = 1") + "   " + rgb(120, 255, 120, "+ let new = 2"),
            "─" * w,
            "> try the lens at this width",
            "─" * w,
            f"  ? for shortcuts   {args.label} tick {n}",
        ]
        for i, l in enumerate(lines[:rows - 1]):
            out(f"\x1b[{i + 1};1H{l}")
    elif args.mode == "codex":
        lines = [
            "\x1b[1m>_ OpenAI Codex (a lab stand-in, not an agent)\x1b[0m",
            "",
            f"model:     lab-model   label: {args.label}   {w} columns by {rows} rows",
            "\x1b[38;5;75mdirectory: ~/lab\x1b[0m",
            "",
            "\x1b[38;5;214m▌\x1b[0m run the checks at this width",
            "\x1b[38;5;240m" + "━" * w + "\x1b[0m",
            f"  context 12% used   {args.label} tick {n}",
        ]
        for i, l in enumerate(lines[:rows - 1]):
            out(f"\x1b[{i + 1};1H{l}")
    else:
        out(f"{args.label} tick {n}")

fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
tty.setraw(fd)
try:
    if args.mouse:
        out("\x1b[?1000h\x1b[?1002h\x1b[?1006h")
    if args.focus_events:
        out("\x1b[?1004h")
    for i in range(1, args.scrollback + 1):
        out(f"SB{i:04d} ".ljust(args.scrollback_width, "x")[:args.scrollback_width] + "\r\n")
    report_agent()
    n = 0
    last = 0.0
    period = 2.0 if args.mode == "fleet" else 1.0
    while True:
        if resized[0]:
            resized[0] = False
            c, r = size()
            log(f"size {c} {r}")
            draw(c, r, n)
        r_, _, _ = select.select([fd], [], [], 0.25)
        if r_:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            log("bytes " + data[:64].hex())
        if time.time() - last >= period:
            last = time.time()
            n += 1
            c, r = size()
            if args.mode == "fleet":
                out(f"\r\n{args.label} tick {n}")
            else:
                draw(c, r, n)
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
