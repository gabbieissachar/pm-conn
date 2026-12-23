#!/usr/bin/env python3
"""A stand-in for the reader's server, so the web page can be drawn beside the native reader on made-up data (the parity pictures, ROADMAP N195).

    python3 -I tools/page-standin.py PORT DATA_DIR [MODE]

It builds the reader's lite page from `setup/transcript-reader/prototype/template.html` (the call `lite.test.js` makes: `fill_template(TEMPLATE, "null", "live")`),
serves it at http://127.0.0.1:PORT/live/index.html with the made-up conversation files in DATA_DIR (`index.json`, `s/<id>.json`, `n/<id>.json`: the folder a check
writes with `FakeReaderData.write`, e.g. `q2-data/` beside the pictures of `CONN_UI_CHECK_ONLY=native-reader-q2`), and answers the page's state calls with
made-up state: every conversation has a live pane that is "working", so the message bar says "To <pane> · working". `?clean=1` hides the page's header and message bar, so only the
conversation is drawn (the native pictures of slice Q2 have neither). MODE draws the header's badge in each of its four words (slice Q1): `live` (the default), `readonly` (the
page as a copy opened without the reader's server: it cannot send), `offline` (the state call answers twice, then fails: the badge says so 8 seconds after the first failure) and `connecting` (the state call does not answer).
It adds in memory the fields the page needs to draw that the made-up files leave out (a pane, a home, the fields of a typed ask record). Nothing is written, no
real reader, store, Herdr or conversation is opened, the token it puts in the page is all zeros, it listens on 127.0.0.1 only and refuses the ports the owner's
services use. Stop it with its process id when the pictures are taken.
"""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

RESERVED = (8768, 8767, 8443, 4387)
HERE = Path(__file__).resolve().parent
PROTOTYPE = HERE.parent / "setup" / "transcript-reader" / "prototype"

CLEAN = """<style>
.bar, .dock, #dock, #toast, .undo-toast { display: none !important; }
main { padding-top: 6px !important; padding-bottom: 6px !important; }
</style>"""


def lite_page():
    sys.path.insert(0, str(PROTOTYPE))
    import build_prototype as b
    return b.fill_template(b.TEMPLATE, "null", "live")[0].replace("__READER_TOKEN__", "0" * 64)


def patched_index(raw):
    index = json.loads(raw)
    for entry in index.get("conversations", []):
        entry.setdefault("home", "main")
        entry.setdefault("where", "Your workspace")
        entry.setdefault("agent", "claude")
        if isinstance(entry.get("pane"), str) or entry.get("pane") is None:
            entry["pane"] = {"label": entry.get("pane") or "Made up", "herdr": "fake", "live": True}
    index.setdefault("version", 3)
    index.setdefault("live", True)
    return json.dumps(index).encode()


def patched_object(raw):
    obj = json.loads(raw)
    for ex in obj.get("exchanges", []):
        typed = ex.get("typed")
        if isinstance(typed, dict):
            ex["typed"] = {"sha": "abcd1234", "state": "open", "open": ["E1", "E2"], "chat": [], **typed}
    return json.dumps(obj).encode()


def panes_of(data):
    """A live pane that is working for each conversation of the made-up index, keyed as the page keys them (by session id)."""
    try:
        index = json.loads((data / "index.json").read_text())
    except (OSError, ValueError):
        return {}
    out = {}
    for entry in index.get("conversations", []):
        pane = entry.get("pane")
        label = pane.get("label") if isinstance(pane, dict) else pane
        out[entry["id"]] = {"label": label or "Made up", "title": label or "Made up", "status": "working", "live": True}
    return out


def make_handler(page, data, mode="live"):
    calls = {"state": 0}  # the offline mode answers the page's first state calls, then fails them; serving the page again starts the count over

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            sys.stderr.write("page-standin %s\n" % (fmt % args))

        def send(self, status, body, kind="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            self.send(200, b'{"ok": true}')  # nothing is written: a send, a pin or a star is answered and dropped

        def do_GET(self):
            url = urlparse(self.path)
            path = url.path
            if path in ("/", "/index.html", "/live/", "/live/index.html"):
                calls["state"] = 0
                html = page.replace("</head>", CLEAN + "</head>", 1) if "clean=1" in (url.query or "") else page
                if mode == "readonly":
                    html = html.replace("const served = !embedded && (", "const served = false && !embedded && (", 1)  # as a copy opened as a file is: nothing to refresh, follow or send
                return self.send(200, html.encode("utf-8"), "text/html; charset=utf-8")
            if path.startswith("/api/transcript-reader/"):
                route = path[len("/api/transcript-reader/"):]
                if route == "state":
                    calls["state"] += 1
                    if mode == "offline" and calls["state"] > 2:
                        return self.send(500, b'{"message": "the reader did not answer"}')
                    if mode == "connecting":
                        time.sleep(60)  # the page has had no answer yet: its badge says connecting
                    return self.send(200, json.dumps({"ok": True, "panes": panes_of(data), "focus": None, "build": None, "tabs": [], "stamps": {"reader": 0}, "permissions": None}).encode())
                if route.startswith("events"):
                    time.sleep(20)  # a long poll: answering at once makes the page ask again in a tight loop
                    return self.send(200, json.dumps({"stamps": {"reader": 1797000000, "sheet": 0}}).encode())
                return self.send(200, json.dumps({"rev": 0, "pins": [], "stars": [], "hidden": [], "queue": [], "items": [], "flags": [], "order": [], "folders": [], "entries": []}).encode())
            if path.startswith("/live/"):
                rel = path[len("/live/"):]
                full = (data / rel).resolve()
                if ".." in rel or data.resolve() not in full.parents or not full.is_file():
                    return self.send(404, b'{"message": "not found"}')
                raw = full.read_bytes()
                if rel == "index.json":
                    raw = patched_index(raw)
                elif rel.startswith(("s/", "n/")):
                    raw = patched_object(raw)
                return self.send(200, raw)
            self.send(404, b'{"message": "not found"}')

    return Handler


def main(argv):
    if len(argv) not in (2, 3) or not argv[0].isdigit():
        sys.exit(__doc__)
    port, data = int(argv[0]), Path(argv[1])
    mode = argv[2] if len(argv) == 3 else "live"
    if mode not in ("live", "readonly", "offline", "connecting"):
        sys.exit("page-standin: MODE is live, readonly, offline or connecting")
    if port in RESERVED:
        sys.exit("page-standin: port %d is one of the owner's services" % port)
    if not (data / "index.json").is_file():
        sys.exit("page-standin: %s has no index.json" % data)
    server = ThreadingHTTPServer(("127.0.0.1", port), make_handler(lite_page(), data, mode))
    print("page-standin: http://127.0.0.1:%d/live/index.html?clean=1 (made-up files from %s)" % (port, data), flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main(sys.argv[1:])
