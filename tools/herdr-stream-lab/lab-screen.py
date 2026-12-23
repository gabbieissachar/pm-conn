#!/usr/bin/env python3
"""The screen a lab pane shows for the Herdr stream lab (tools/herdr-stream-lab/run-lab.sh). It is NOT an agent and prints only made-up text.

usage: lab-screen.py flood [--seconds N]
       lab-screen.py script [--go FILE] [--done FILE]

  flood   redraws the whole screen in truecolour again and again, as fast as Herdr takes it, for N seconds (default 120) and then stops by itself, so a lab that
          is lost cannot flood for long. It is the worst case for the pane stream: every frame is a full-screen change (README "The pane stream", ROADMAP L21).
  script  draws a fixed screen of made-up text (colours, styles, box drawing, a link, wide characters), waits for the file --go to exist (the recorder makes it once it
          is watching), updates one progress row in place twelve times, makes the file --done, and then stays as it is. It is what `ConnStreamTest record` records
          (ROADMAP L20): the recording holds a full frame, then the changed-row frames of the update, and a final screen that does not move.
"""
import argparse, os, shutil, sys, time

ap = argparse.ArgumentParser()
ap.add_argument("mode", choices=["flood", "script"])
ap.add_argument("--go", default="go")
ap.add_argument("--done", default="done")
ap.add_argument("--seconds", type=float, default=120)
args = ap.parse_args()

def out(s):
    sys.stdout.write(s); sys.stdout.flush()

def flood(seconds):
    end = time.time() + seconds
    n = 0
    out("\x1b[?25l\x1b[2J")
    while time.time() < end:
        size = shutil.get_terminal_size((66, 59))
        cols, rows = size.columns, size.lines
        n += 1
        buf = ["\x1b[H"]
        for r in range(rows):
            line = []
            for c in range(0, cols, 6):
                v = (n * 7 + r * 13 + c * 5) % 200 + 40
                line.append("\x1b[38;2;%d;%d;%dm%s" % (v, 255 - v, (v * 3) % 256, ("%06d" % ((n + r + c) % 1000000))[:cols - c]))
            buf.append("".join(line) + ("\x1b[0m\r\n" if r < rows - 1 else "\x1b[0m"))
        out("".join(buf))
        time.sleep(0.005)
    out("\x1b[?25h\x1b[0m\r\nflood ended\r\n")


ESC = "\x1b"
def sgr(*codes): return ESC + "[" + ";".join(str(c) for c in codes) + "m"
RESET = sgr(0)

def draw_screen():
    rows = []
    rows.append(sgr(38, 2, 217, 119, 87) + "╭" + "─" * 46 + "╮" + RESET)
    rows.append(sgr(38, 2, 217, 119, 87) + "│" + RESET + sgr(1) + " ✻ Lab agent " + RESET + sgr(2) + "(made-up text, not an agent)" + RESET + " " * 4 + sgr(38, 2, 217, 119, 87) + "│" + RESET)
    rows.append(sgr(38, 2, 217, 119, 87) + "╰" + "─" * 46 + "╯" + RESET)
    rows.append("")
    rows.append(sgr(31) + "red" + RESET + " " + sgr(32) + "green" + RESET + " " + sgr(33) + "yellow" + RESET + " " + sgr(34) + "blue" + RESET + " " + sgr(35) + "magenta" + RESET + " " + sgr(36) + "cyan" + RESET)
    rows.append(sgr(1) + "bold" + RESET + " " + sgr(2) + "dim" + RESET + " " + sgr(3) + "italic" + RESET + " " + sgr(4) + "underline" + RESET + " " + sgr(7) + "reverse" + RESET + " " + sgr(9) + "strike" + RESET)
    rows.append("".join(sgr(48, 2, i * 8, 255 - i * 8, 128) + " " for i in range(32)) + RESET + "  truecolour bar")
    rows.append("".join(sgr(48, 5, 16 + i) + " " for i in range(36)) + RESET + "  256 colours")
    rows.append(ESC + "]8;;https://example.com/lab" + ESC + "\\a link to example.com" + ESC + "]8;;" + ESC + "\\" + "  and plain text after it")
    rows.append("wide: 漢字かな 你好   combining: e\u0301 n\u0303   box: ├─┼─┤ │ ┌┐└┘")
    rows.append("")
    rows.append(sgr(1) + "step" + RESET + "  " + sgr(1) + "state" + RESET)
    rows.append("1     " + sgr(32) + "done" + RESET)
    rows.append("2     " + sgr(33) + "working" + RESET)
    rows.append("3     " + sgr(2) + "waiting" + RESET)
    rows.append("")
    rows.append("AAAA" + ESC + "[2D" + "BB" + "   (cursor back two, overwrite: AABB)")
    rows.append("")
    return rows

PROGRESS_ROW = 20     # one-based screen row of the progress line

def progress(i):
    n = i * 100 // 12
    bar = "#" * (i * 24 // 12) + " " * (24 - i * 24 // 12)
    return ESC + "[%d;1H" % PROGRESS_ROW + ESC + "[2K" + "progress [" + bar + "] " + sgr(1) + ("%3d%%" % n) + RESET

def script(go, done):
    out(ESC + "[?25l" + ESC + "[0m" + ESC + "[2J" + ESC + "[H")
    for r, line in enumerate(draw_screen(), start=1):
        out(ESC + "[%d;1H" % r + line)
    out(progress(0))
    out(ESC + "[%d;1H" % (PROGRESS_ROW + 2) + "ready")
    end = time.time() + 180
    while not os.path.exists(go) and time.time() < end:
        time.sleep(0.1)
    for i in range(1, 13):
        time.sleep(0.2)
        out(progress(i))
    out(ESC + "[%d;1H" % (PROGRESS_ROW + 2) + ESC + "[2K" + "finished")
    open(done, "w").close()
    time.sleep(600)

if args.mode == "flood":
    flood(args.seconds)
else:
    script(args.go, args.done)
