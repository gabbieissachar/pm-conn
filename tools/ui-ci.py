#!/usr/bin/env python3
"""Runs the checks inside the app on a CI Mac and judges them (.github/workflows/ui.yml).

Some checks fail on GitHub's Macs whatever the code: a slow machine, no trackpad, no key window. So a failed check counts only when none of main's last runs on the same kind of Mac failed it,
and when it fails a second time in the same job. The app ends with 0 also when a check failed, so its own lines are read:

    ui-check: PASS <the check> | <what was measured>
    ui-check: FAIL <the check> | <what was measured>
    ui-check: done

Ends with 0 when nothing new failed, and with 1 when something did, when the checks did not reach their last line twice, or when there is no result of main to measure a branch with (then no check runs)."""
import json, os, re, signal, subprocess, sys, tempfile, time

RUNS = 5            # how many of main's complete runs count
LIMIT = 90 * 60     # seconds for one pass
# The whole check, and the few steps that need the menus of a launch with the Agent view on.
PASSES = {"all": (["--fixture", "--ui-check"], {}), "agent-menus": (["--fixture", "--agent-view", "--ui-check"], {"CONN_UI_CHECK_ONLY": "agent-menus"})}
LINE = re.compile(r"ui-check: (PASS|FAIL) (.*)")


def steps(lines):
    """{check: passed} of the lines of a run. A check that ran several times passed when every one did."""
    found = {}
    for l in lines:
        m = LINE.search(l)
        if m:
            name = m.group(2).split(" | ")[0].strip()
            found[name] = found.get(name, True) and m.group(1) == "PASS"
    return found


def complete(lines, passes=1):
    return sum(1 for l in lines if re.search(r"ui-check: done", l)) >= passes


def failed(lines):
    return {name for name, ok in steps(lines).items() if not ok}


def known(logs, runs=RUNS):
    """The checks that failed in any of main's newest complete runs, and how many runs that is. `logs`: the lines of each run, newest first."""
    whole = []
    for lines in logs:
        if complete(lines, len(PASSES)): whole.append(failed(lines))
        if len(whole) == runs: break
    return set().union(*whole), len(whole)


def no_measure(mac, unread):
    """Why there is nothing to compare with. `unread`: how many runs of main there are whose log GitHub did not give."""
    if unread: return f"main has {unread} runs on {mac}, but GitHub did not give the log of any that is complete"
    return f"main has no complete run on {mac}. Start one: gh workflow run ui.yml --ref main -f mac={mac}"


def verdict(first, second, before, have_main):
    """(what to say, passed). `first` and `second`: {pass name: lines}; `second` holds only the passes that ran again. Without a result of main this is a run of main itself."""
    new = {(p, n) for p, lines in first.items() for n in failed(lines) - before}
    stuck = [p for p, lines in first.items() if not complete(lines) and not (p in second and complete(second[p]))]
    twice = {(p, n) for p, n in new if p not in second or not complete(second[p]) or steps(second[p]).get(n) is not True}
    # A first pass that broke off says little: then the second one is the judge of what the first never reached.
    twice |= {(p, n) for p in second if not complete(first[p]) for n in failed(second[p]) - before}
    said = [f"main fails it too: {n}" for n in sorted({n for lines in first.values() for n in failed(lines)} & before)]
    said += [f"failed once and passed the second time: {n}" for n in sorted({n for _, n in new - twice})]
    if not have_main:
        said += [f"failed: {n}" for n in sorted({n for _, n in twice})]
        return said + [f"NEW FAILURE the checks did not reach their end: {p}" for p in stuck] + ([] if stuck else ["Compared with nothing. From now on a branch is measured with this result."]), not stuck
    said += [f"NEW FAILURE {n}" for n in sorted({n for _, n in twice})] + [f"NEW FAILURE the checks did not reach their end: {p}" for p in stuck]
    return said, not twice and not stuck


def gh(path, *args):
    for wait in (5, 20, 0):  # now and then GitHub does not answer at the first try
        r = subprocess.run(["gh", "api", path, *args], capture_output=True, text=True, errors="replace")
        if r.returncode == 0: return r.stdout
        time.sleep(wait)
    print(f"GitHub did not answer {path}: {r.stderr.strip()[:300]}", flush=True)
    return ""


def main_logs(repo, mac, not_this):
    """The logs of main's runs on this kind of Mac, newest first, one at a time. An empty one is a log that GitHub did not give."""
    for run in gh(f"repos/{repo}/actions/workflows/ui.yml/runs?branch=main&status=completed&per_page=30", "--jq", ".workflow_runs[].id").split():
        if run == not_this: continue
        for job in (json.loads(l) for l in gh(f"repos/{repo}/actions/runs/{run}/jobs", "--jq", ".jobs[]|{id,name}|tojson").splitlines()):
            if job["name"].endswith(" " + mac): yield gh(f"repos/{repo}/actions/jobs/{job['id']}/logs", "--allow-escape-sequences").splitlines()  # a build's log has colours, and gh refuses those without the option


def one_pass(name, number):
    options, env = PASSES[name]; start = time.time()
    with tempfile.TemporaryFile("w+", errors="replace") as out:
        # A settings name of its own for each pass: a name keeps what an earlier run stored in it.
        app = subprocess.Popen(["./run.sh", *options], stdout=out, stderr=subprocess.STDOUT, start_new_session=True, env={**os.environ, **env, "CONN_TEST_DEFAULTS": f"ci-{name}-{number}", "GH_TOKEN": ""})
        try: app.wait(LIMIT)
        except subprocess.TimeoutExpired:
            print(f"ended after {LIMIT} seconds without an answer", flush=True)
            subprocess.run(["pkill", "-x", "Conn"]); time.sleep(5)
            try: os.killpg(app.pid, signal.SIGKILL)
            except ProcessLookupError: pass
            app.wait()
        out.seek(0); lines = out.read().splitlines()
    done = steps(lines)
    print(f"\n== {name}, pass {number}: {int(time.time() - start)} seconds, {len(done)} checks, {sum(1 for ok in done.values() if not ok)} failed", flush=True)
    for l in lines:
        if re.search(r"ui-check: (FAIL|SKIP|done)", l): print(l[:900])
    if not complete(lines): print("the last lines:\n" + "\n".join(l[:400] for l in lines[-25:]))
    sys.stdout.flush()
    return lines


def main():
    repo, mac, is_main = os.environ["GITHUB_REPOSITORY"], os.environ["MAC"], os.environ.get("GITHUB_REF") == "refs/heads/main"
    unread = 0
    def logs():
        nonlocal unread
        for lines in main_logs(repo, mac, os.environ.get("GITHUB_RUN_ID")):
            unread += not lines; yield lines
    before, count = known(logs())
    print(f"main's last {count} complete runs on {mac} failed {len(before)} checks" if count else no_measure(mac, unread), flush=True)
    if not count and not is_main:
        print("UI RESULT FAIL: no check ran, because there is nothing to compare this branch with"); return 1
    first = {name: one_pass(name, 1) for name in PASSES}
    again = [name for name, lines in first.items() if not complete(lines) or (count and failed(lines) - before)]
    if again: print("\nA check failed that main passes, or the checks broke off: once more, " + ", ".join(again), flush=True)
    second = {name: one_pass(name, 2) for name in again}
    said, passed = verdict(first, second, before, count > 0)
    print("\n" + "\n".join(said))
    ran = {n for lines in first.values() for n in steps(lines)}
    print(f"UI RESULT {'pass' if passed else 'FAIL'}: {len(ran)} checks ran, {len({n for lines in first.values() for n in failed(lines)})} failed, {sum(1 for s in said if s.startswith('NEW FAILURE'))} of them new" + ("" if count else ", compared with nothing: " + no_measure(mac, unread).split(". ")[0]))
    return 0 if passed else 1


if __name__ == "__main__": sys.exit(main())
