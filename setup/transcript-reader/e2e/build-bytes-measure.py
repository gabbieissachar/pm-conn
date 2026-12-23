#!/usr/bin/env python3
"""How many bytes a rebuild writes, with and without the embedded page (S4a's gate "Bytes written per build": at most 16 MB at the 95th percentile and 1 MB at the median).

  python3 setup/transcript-reader/e2e/build-bytes-measure.py <lab folder> [--builds 40] [--seed 1]

<lab folder> is one live-page-measure.js made (a lab copy of the reader: HOME for everything it runs, made-up conversations the size of the owner's, a fake Herdr). For each
build it appends one new exchange to a conversation chosen at random from all of them (a fleet that works on one conversation at a time), then asks a reader.py worker (the process
the server keeps, warm, as it builds in production) for a rebuild and reads the line the build prints for what it wrote (`Bytes written: <n> in <k> files (embedded page ...)`).
It does this twice over the same conversations, once with the build as it is (the embedded page written) and once with CONN_READER_SKIP_EMBEDDED_PAGE=1, and prints the median, the
95th percentile and the largest of each, and how much of a build was the embedded page. Nothing real is read: the lab's own folders only, and the worker is the lab copy's.
"""

import json
import os
import random
import re
import statistics
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat().replace("+00:00", "Z")


def exchange(at, n, cwd):
    """One exchange of a working conversation, shaped as live-page-measure.js writes them."""
    para = f"Paragraph {n} of the reply: the retry job follows the refund rule, and the webhook handler checks the signature before it writes. " + "More words of the same kind to give the reply a realistic weight. " * 6
    out = [{"type": "user", "uuid": str(uuid.uuid4()), "timestamp": iso(at), "cwd": cwd, "message": {"role": "user", "content": f"Question {n}: please check the retry job and say what changes. " + "Context of the question. " * 10}}]
    for k in range(5):
        tool = f"t{n}-{k}"
        out.append({"type": "assistant", "timestamp": iso(at + 1 + k * 0.5), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": f"Working note {k} of turn {n}."}, {"type": "tool_use", "id": tool, "name": "Bash", "input": {"command": f"grep -rn retry src/ | head -{k + 3}"}}]}})
        out.append({"type": "user", "timestamp": iso(at + 1.2 + k * 0.5), "cwd": cwd, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tool, "content": "src/retry.js:12: const retry = 3;\n" * 12}]}})
    out.append({"type": "assistant", "timestamp": iso(at + 9), "cwd": cwd, "message": {"role": "assistant", "content": [{"type": "text", "text": "\n\n".join([para, para, "- one\n- two\n- three", para])}]}})
    return out


class Worker:
    """The lab copy's `reader.py worker`, spoken to as the server speaks to it: one JSON line a request, one back."""

    def __init__(self, lab: Path, skip: bool):
        env = {**os.environ, "HOME": str(lab / "home"), "PATH": f"{lab / 'bin'}{os.pathsep}{os.environ['PATH']}", "CONN_READER_SKIP_EMBEDDED_PAGE": "1" if skip else "0"}
        env.pop("CONN_READER_PROJECTS", None)
        self.proc = subprocess.Popen([sys.executable, "-I", str(lab / "repo" / "setup" / "transcript-reader" / "reader.py"), "worker"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     text=True, env=env, cwd=str(lab / "repo"))
        self.next = 1

    def rebuild(self) -> str:
        ident = self.next
        self.next += 1
        self.proc.stdin.write(json.dumps({"id": ident, "args": ["rebuild"]}) + "\n")
        self.proc.stdin.flush()
        while True:
            line = self.proc.stdout.readline()
            if not line:
                raise SystemExit("the worker ended")
            reply = json.loads(line)
            if reply.get("id") == ident:
                if reply.get("code") != 0:
                    raise SystemExit("the rebuild failed: " + reply.get("output", "")[-500:])
                return reply.get("output", "")

    def stop(self):
        self.proc.stdin.close()
        self.proc.wait(timeout=60)


def percentile(values, share):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(share * (len(ordered) - 1))))]


def main(argv):
    lab = Path(argv[1]).resolve()
    builds = int(argv[argv.index("--builds") + 1]) if "--builds" in argv else 40
    seed = int(argv[argv.index("--seed") + 1]) if "--seed" in argv else 1
    logs = sorted((lab / "home" / ".claude" / "projects").glob("*/*.jsonl"))
    if not logs:
        raise SystemExit("no conversation logs under the lab's home")
    sizes = {path: path.stat().st_size for path in logs}
    results, kinds = {}, {}
    for name, skip in (("page written", False), ("page skipped", True)):
        rng = random.Random(seed)   # the same conversations changed in the same order in both runs
        worker = Worker(lab, skip)
        try:
            worker.rebuild()   # whatever the other run left changed is built once, unmeasured
            sizes_written, picked, kinds_written = [], [], []
            for number in range(builds):
                path = rng.choice(logs)
                cwd = "/lab/" + path.parent.name.removeprefix("-lab-").replace("-", "/", 1)
                with path.open("a", encoding="utf-8") as handle:
                    for record in exchange(time.time(), 10_000 + number, cwd):
                        handle.write(json.dumps(record) + "\n")
                output = worker.rebuild()
                line = [l for l in output.splitlines() if l.startswith("Bytes written: ")]
                if not line:
                    raise SystemExit("the build did not say what it wrote: " + output[-400:])
                sizes_written.append(int(line[-1].split()[2]))
                kinds_written.append({name: int(size) for name, size in re.findall(r"(page|live|parsed|tool output|other) (\d+)", line[-1].split(';', 1)[1])})
                picked.append(sizes[path])
            results[name] = sizes_written
            kinds[name] = kinds_written
        finally:
            worker.stop()
    mb = lambda value: f"{value / 1e6:.2f} MB"
    print(f"{builds} rebuilds of {len(logs)} conversations ({mb(statistics.median(sizes.values()))} median log, {mb(max(sizes.values()))} largest log), one conversation gets a new exchange each")
    for name, written in results.items():
        print(f"  {name:13} median {mb(statistics.median(written))}   p95 {mb(percentile(written, 0.95))}   largest {mb(max(written))}   smallest {mb(min(written))}")
    for name, rows in kinds.items():
        for kind in ('page', 'live', 'parsed', 'tool output', 'other'):
            values = [row.get(kind, 0) for row in rows]
            print(f"    {name:13} {kind:12} median {mb(statistics.median(values))}   p95 {mb(percentile(values, 0.95))}")
    both = list(zip(results["page written"], results["page skipped"]))
    print(f"  the embedded page was {mb(statistics.median(a - b for a, b in both))} of a median build")
    print("  gate: at most 16 MB at p95 and 1 MB median with the page skipped:", "met" if percentile(results["page skipped"], 0.95) <= 16e6 and statistics.median(results["page skipped"]) <= 1e6 else "NOT met")
    (lab / "build-bytes.json").write_text(json.dumps({"bytes": results, "kinds": kinds}), encoding="utf-8")


if __name__ == "__main__":
    main(sys.argv)
