#!/usr/bin/env python3
"""A stand-in for the reader's server, for the picture pair (checklist.md, section 2). It serves one built page and a folder of made-up
data in the reader's layout (index.json, s/<id>.json, n/<id>.json) on a free loopback port, and takes no writes. Each load of the page
starts with its localStorage and sessionStorage empty, so no picture inherits another's state.

  python3 -I standin.py <page.html> <data folder>

It prints its address. It holds the page's token, all zeros, in memory and writes no file. It never binds the reader's, the organizer's
or their neighbours' ports."""
import argparse
import json
import posixpath
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

FORBIDDEN_PORTS = {8768, 8767, 8443, 4387}
HOLD = 20  # seconds
API = "/api/transcript-reader/"


def read(data: Path, name: str):
    return json.loads((data / name).read_text(encoding="utf-8"))


def index(data: Path) -> dict:
    """The index with what the page needs and the native fixture leaves out: who a conversation belongs to and its pane, always working."""
    out = read(data, "index.json")
    for entry in out.get("conversations", []):
        pane = entry.get("pane")
        label = pane.get("label") if isinstance(pane, dict) else pane
        entry.setdefault("home", "made-up")
        entry.setdefault("where", "/made/up")
        entry.setdefault("agent", "claude")
        if label:
            entry["pane"] = {"label": label, "title": label, "live": True, "status": "working", "herdr": "made-up"}
    return out


def conversation(data: Path, name: str) -> dict:
    """A conversation whose "You" turns are marked as typed by the person, so the page gives them their own bubble."""
    out = read(data, name)
    for exchange in out.get("exchanges", []):
        if exchange.get("label") == "You":
            exchange.setdefault("source", "captain")
    return out


def api(data: Path, route: str) -> dict:
    if route == "state":
        panes = {e["id"]: e["pane"] for e in index(data).get("conversations", []) if isinstance(e.get("pane"), dict)}
        return {"status": "ok", "panes": panes, "tabs": [], "focus": None, "build": None}
    # Every list the page asks for is empty; it reads only the key it knows.
    return {"status": "ok", "rev": 0, "pins": [], "stars": [], "flags": [], "hidden": [], "queues": [], "asks": []}


def page_text(page: Path) -> str:
    text = page.read_text(encoding="utf-8").replace("__READER_TOKEN__", "0" * 64)
    return text.replace("<head>", "<head><script>localStorage.clear();sessionStorage.clear()</script>", 1)


def handler(page: Path, data: Path):
    class Handler(BaseHTTPRequestHandler):
        def answer(self, status: int, body: bytes, kind: str):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def reply(self, status: int, value: dict):
            self.answer(status, json.dumps(value).encode(), "application/json")

        def do_GET(self):  # noqa: N802
            path = unquote(urlsplit(self.path).path)
            if path == "/":
                return self.answer(200, page_text(page).encode(), "text/html; charset=utf-8")
            if path.startswith(API):
                route = path[len(API):]
                if route == "events":  # a long poll: nothing ever happens here, so hold it rather than be asked again at once
                    time.sleep(HOLD)
                return self.reply(200, api(data, route))
            name = posixpath.normpath(path).lstrip("/")
            if not (name.endswith(".json") and (data / name).resolve().is_relative_to(data) and (data / name).is_file()):
                return self.reply(404, {"status": "not-found"})
            if name == "index.json":
                return self.reply(200, index(data))
            if name.startswith(("s/", "n/")):
                return self.reply(200, conversation(data, name))
            return self.reply(200, read(data, name))

        def do_POST(self):  # noqa: N802
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            self.reply(403, {"status": "refused", "message": "the stand-in takes no writes"})

        def log_message(self, form, *args):
            sys.stderr.write("standin: " + form % args + "\n")

    return Handler


def serve(page: Path, data: Path, port: int = 0) -> ThreadingHTTPServer:
    if port in FORBIDDEN_PORTS:
        raise ValueError(f"port {port} belongs to the owner's own servers")
    server = ThreadingHTTPServer(("127.0.0.1", port), handler(page, data.resolve()))
    if server.server_address[1] in FORBIDDEN_PORTS:  # the system handed out one of them: take another
        other = serve(page, data, 0)
        server.server_close()
        return other
    return server


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("page", type=Path)
    parser.add_argument("data", type=Path)
    args = parser.parse_args()
    server = serve(args.page, args.data)
    print(f"http://127.0.0.1:{server.server_address[1]}/", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
