#!/usr/bin/env python3
"""Check 10 of the Herdr client bake-off (ROADMAP N4): direct attach (`herdr agent attach`) in a lab session, from a pty, at three window sizes.

usage: direct-attach-probe.py --helper H --session fm-lab-... --pane w1:p1 --logs DIR

It starts `H run <lab session> agent attach <pane>` (the firstmate lab helper adds the explicit --session; this script never calls herdr itself and never starts or stops a
session) under a pty of 120 by 40, then 100 by 30, then 150 by 45, reads what the client writes, and prints one `lab:` line per fact:
  colour     the stand-in's 24-bit colour sequence reaches the attached terminal
  clipboard  an OSC 52 clipboard set reaches it
  images     a kitty graphics image, and a sixel image, reach it
  link       an OSC 8 hyperlink reaches it
  scrollback how many of the stand-in's 100 numbered scrollback lines the attach shows, and whether a wheel-up report typed into it changes the output
  resize     the stand-in pane's own window size after each resize (per pane) and whether the other stand-ins of the fleet were resized (per fleet)
The stand-in (lab-screen.py --probe --scrollback 100) is not an agent; no key or text is sent to it, only a window size and one wheel report to the attach client itself.
"""
import argparse, fcntl, glob, os, pty, re, select, signal, struct, subprocess, sys, termios, time

ap = argparse.ArgumentParser()
ap.add_argument("--helper", required=True)
ap.add_argument("--session", required=True)
ap.add_argument("--pane", required=True)
ap.add_argument("--logs", required=True)
args = ap.parse_args()
assert args.session.startswith("fm-lab-"), "refusing a session that is not a lab session"

def sizes_in(path):
    out = []
    try:
        for line in open(path):
            p = line.split()
            if len(p) == 4 and p[1] == "size":
                out.append((float(p[0]), int(p[2]), int(p[3])))
    except OSError:
        pass
    return out

def set_size(fd, cols, rows):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

env = {k: v for k, v in os.environ.items() if k not in ("HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "HERDR_ENV", "HERDR_SOCKET_PATH")}
env["TERM"] = "xterm-256color"; env["COLORTERM"] = "truecolor"
master, slave = pty.openpty()
set_size(slave, 120, 40)
proc = subprocess.Popen([args.helper, "run", args.session, "agent", "attach", args.pane], stdin=slave, stdout=slave, stderr=slave, env=env,
                        start_new_session=True, close_fds=True)
os.close(slave)

def drain(seconds):
    buf = b""
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select([master], [], [], 0.2)
        if r:
            try:
                d = os.read(master, 65536)
            except OSError:
                break
            if not d:
                break
            buf += d
    return buf

raw = {}
try:
    raw["120x40"] = drain(4)
    before = len(sizes_in(os.path.join(args.logs, "PROBE.log")))
    t_resize = time.time()
    set_size(master, 100, 30); os.kill(proc.pid, signal.SIGWINCH)
    raw["100x30"] = drain(3)
    set_size(master, 150, 45); os.kill(proc.pid, signal.SIGWINCH)
    raw["150x45"] = drain(3)
    os.write(master, b"\x1b[<64;10;10M")        # one wheel-up report, typed into the attach client itself
    wheel = drain(2)
finally:
    # The client is the only thing started here: end it with the terminal's hang-up (the attach ends when its terminal does), then make sure.
    try:
        os.close(master)
    except OSError:
        pass
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()

all_raw = b"".join(raw.values())
def seen(pattern):
    return bool(re.search(pattern, all_raw))

def verdict(pattern):
    return "passes" if seen(pattern) else "not seen"

print("lab: direct attach 24-bit colour: " + ("passes" if seen(rb"38;2;217;119;87") or seen(rb"38:2:") else "not seen"))
print("lab: direct attach OSC 52 clipboard: " + verdict(rb"\x1b\]52;"))
print("lab: direct attach kitty graphics: " + verdict(rb"\x1b_G") + "; sixel: " + verdict(rb"\x1bP[0-9;]*q"))
print("lab: direct attach OSC 8 link: " + verdict(rb"\x1b\]8;"))
sb = {int(m) for m in re.findall(rb"SB(\d{4}) ", all_raw)}
print(f"lab: direct attach scrollback: {len(sb)} of the 100 numbered lines were written to the attached terminal; a wheel-up report typed into it answered {len(wheel)} bytes")
log = sizes_in(os.path.join(args.logs, "PROBE.log"))
print(f"lab: direct attach per-pane resize: the attached pane's window size changed {max(len(log) - before, 0)} times after the resizes, now {log[-1][1]}x{log[-1][2] if log else 0}")
others = []
for path in sorted(glob.glob(os.path.join(args.logs, "W*.log")))[:60]:
    changes = [s for s in sizes_in(path) if s[0] >= t_resize]
    if changes:
        others.append(os.path.basename(path)[:-4])
print(f"lab: direct attach resize scope: {len(others)} of the other stand-ins were resized by the attach client ({'per fleet' if others else 'per pane only'})")
