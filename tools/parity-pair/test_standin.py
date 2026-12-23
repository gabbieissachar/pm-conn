"""What the stand-in promises: made-up data with the fields the page needs, no writes, nothing outside its data folder, never the owner's ports.
Run: python3 -m unittest discover -s tools/parity-pair"""
import json
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

import standin


class Standin(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        root = Path(cls.tmp.name)
        data = root / "data"
        (data / "s").mkdir(parents=True)
        (root / "outside.json").write_text("{}")
        (root / "page.html").write_text('<meta name="reader-token" content="__READER_TOKEN__">')
        (data / "index.json").write_text(json.dumps({"conversations": [{"id": "c1", "object": "s/c1.json", "pane": "Made up"}]}))
        (data / "s" / "c1.json").write_text(json.dumps({"id": "c1", "exchanges": [{"label": "You"}, {"label": "Wake-up"}]}))
        cls.server = standin.serve(root / "page.html", data)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.tmp.cleanup()

    def get(self, path, method="GET"):
        request = urllib.request.Request(self.base + path, method=method, data=b"{}" if method == "POST" else None)
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                return response.status, response.read().decode()
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode()

    def test_page_holds_an_all_zero_token(self):
        self.assertEqual(self.get("/")[1], f'<meta name="reader-token" content="{"0" * 64}">')

    def test_pane_is_working_and_the_persons_turns_are_marked(self):
        entry = json.loads(self.get("/index.json")[1])["conversations"][0]
        self.assertEqual((entry["pane"]["label"], entry["pane"]["status"]), ("Made up", "working"))
        state = json.loads(self.get("/api/transcript-reader/state?boot=1")[1])
        self.assertEqual(state["panes"]["c1"]["status"], "working")
        exchanges = json.loads(self.get("/s/c1.json")[1])["exchanges"]
        self.assertEqual([e.get("source") for e in exchanges], ["captain", None])

    def test_every_write_is_refused(self):
        for route in ("send", "pins", "stars", "stepup"):
            self.assertEqual(self.get("/api/transcript-reader/" + route, "POST")[0], 403, route)

    def test_nothing_outside_the_data_folder(self):
        for path in ("/../outside.json", "/%2e%2e/outside.json", "/s/../../outside.json"):
            self.assertEqual(self.get(path)[0], 404, path)

    def test_never_the_owners_ports(self):
        for port in (8768, 8767, 8443, 4387):
            with self.assertRaises(ValueError):
                standin.serve(Path("page.html"), Path("."), port)  # refused before anything is bound


if __name__ == "__main__":
    unittest.main()
