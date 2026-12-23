#!/usr/bin/env python3
"""A stand-in for `herdr --remote`, for the client view of another machine (multi-machine slice H4). It never speaks to a network and never starts ssh.

A scripted launch of Conn runs it in the client's pty (`CONN_REMOTE_HERDR_BIN`; a person's own launch ignores that variable). It accepts exactly
`--remote ALIAS --session NAME` and exits 2 on anything else. The far session is the stand-in Herdr at `$FAKE_SSH_FAR_DIR/NAME/herdr.sock`.

It draws a made-up screen on the alternate screen, then takes the keys Conn types: a control byte is the prefix, then `w` and a digit moves the far session's focus
to that space, and a digit alone to that tab of the focused space (`fake.set_focus`, a test control of the stand-in).

`$FAKE_SSH_FAR_DIR/NAME/remote-client.log` gets one JSON line per start (the arguments and the NAMES of the environment variables, never a value) and one per read of
keys. `$FAKE_SSH_FAR_DIR/NAME/remote-client.mode` holding `fail` makes a start print a made-up ssh refusal and exit 1; holding `ask`, it prints a made-up question as
ssh would, stays off the alternate screen and only logs what is typed.
"""
import json
import os
import signal
import socket
import sys
import tty


def call(path, method, params):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5)
        s.connect(path)
        s.sendall((json.dumps({"id": "stand-in", "method": method, "params": params}) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = s.recv(65536)
            if not chunk:
                break
            data += chunk
    return json.loads(data)


def focus(path, digit, picker):
    snap = call(path, "session.snapshot", {})["result"]["snapshot"]
    spaces = sorted(snap["workspaces"], key=lambda w: w["number"])
    space = snap["focused_workspace_id"]
    if picker:
        if digit > len(spaces):
            return
        space = spaces[digit - 1]["workspace_id"]
    tabs = sorted((t for t in snap["tabs"] if t["workspace_id"] == space), key=lambda t: t["number"])
    index = 0 if picker else digit - 1
    if index < len(tabs):
        call(path, "fake.set_focus", {"workspace_id": space, "tab_id": tabs[index]["tab_id"]})


def main():
    argv = sys.argv[1:]
    if len(argv) != 4 or argv[0] != "--remote" or argv[2] != "--session" or argv[1].startswith("-") or argv[3].startswith("-"):
        sys.stderr.write("herdr: unsupported arguments\n")
        return 2
    alias, session = argv[1], argv[3]
    folder = os.path.join(os.environ["FAKE_SSH_FAR_DIR"], session)
    log = open(os.path.join(folder, "remote-client.log"), "a")

    def note(record):
        log.write(json.dumps(record) + "\n")
        log.flush()

    note({"argv": argv, "env": sorted(os.environ)})
    try:
        with open(os.path.join(folder, "remote-client.mode")) as f:
            mode = f.read().strip()
    except OSError:
        mode = ""
    if mode == "fail":
        print("ssh: connect to host %s port 22: Connection refused" % alias)
        return 1

    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    signal.signal(signal.SIGHUP, lambda *_: os._exit(0))
    if mode == "ask":
        sys.stdout.write("standin: sign in to %s before Herdr draws\r\n" % alias)
    else:
        sys.stdout.write("\x1b[?1049h\x1b[2J\x1b[HFAKE REMOTE HERDR  %s  session %s\r\n" % (alias, session))
    sys.stdout.flush()
    if os.isatty(0):
        tty.setraw(0)
    prefix = picker = False
    while True:
        data = os.read(0, 64)
        if not data:
            return 0
        note({"keys": data.hex()})
        for byte in data:
            if byte < 0x20 and byte not in (0x0d, 0x1b):
                prefix, picker = True, False
            elif prefix and byte == ord("w"):
                prefix, picker = False, True
            elif (prefix or picker) and ord("1") <= byte <= ord("9"):
                focus(os.path.join(folder, "herdr.sock"), byte - ord("0"), picker)
                prefix = picker = False
            else:
                prefix = picker = False


if __name__ == "__main__":
    sys.exit(main())
