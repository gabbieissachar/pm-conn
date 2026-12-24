'use strict';

// The page's Switch button, server side (switch-run.js, switch-job.js): preview, the gate, the detached run and what the status reads of it.
// The organizer tool is a small stand-in script that is really run, by the server's preview and by the real detached runner; no Herdr, account
// or session of this Mac is involved.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { startServer, client, restartFixture, tempTree } = require('./helpers');
const { defaultRunner } = require('../adapter');
const { createSwitchRuns, typedSoFar } = require('../switch-run');

const ID = (n) => `aaaaaaa${n}-bbbb-4ccc-8ddd-00000000000${n}`;
const ok = (value) => ({ code: 0, stdout: JSON.stringify(value), stderr: '', timedOut: false, truncated: false });
const ACCOUNTS = { accounts: [{ name: 'work', kind: 'work' }, { name: 'personal', kind: 'personal' }] };
const P2 = 'project-a|wX:p2|aaaaaaa2';
const P4 = 'project-a|wX:p4|aaaaaaa4';
const Y1 = 'project-b|wY:p1|aaaaaaa6';

// The stand-in for workspace-organizer.py. behave.json: `refuse` {pane: [reason, detail]} for the preview; for the run, `fail` {pane: detail}, `die` (a pane at
// which it stops with a message on stderr), `crash` (a pane at which it stops mid-way, saying nothing), `end` {Herdr session: fields of its end line}, `record` {pane: fields of its run record} and
// `row` {pane: fields of its result}. A run waits at each pane until the file go-<pane number> exists, so a test can look while it runs. Like the tool
// with --json, it prints its progress lines to stderr.
const STAND_IN = `
import json, os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
args = sys.argv[1:]
session, to = args[1], args[args.index("--to") + 1]
refs = [args[i + 1].rsplit(":", 1) for i, a in enumerate(args) if a == "--pane"]
behave = json.load(open(os.path.join(here, "behave.json")))
with open(os.path.join(here, "calls.jsonl"), "a") as out: out.write(json.dumps({"args": args, "herdr": sorted(k for k in os.environ if k.startswith("HERDR_"))}) + "\\n")
if "--execute" not in args:
    rows = []
    for pane, id8 in refs:
        refused = behave.get("refuse", {}).get(pane)
        rows.append({"pane_id": pane, "id8": id8, "label": "x", "action": "skip" if refused else "switch", "reason": refused[0] if refused else None,
                     "detail": refused[1] if refused else None, "from": "work", "files": 3, "bytes": 2048, "limit_menu": pane == "wX:p4", "fm_home": behave.get("fm_home"), "kit_adds": behave.get("kit_adds", []),
                     "path": "copy" if pane == "wX:p4" else "handoff", "draft": pane == "wX:p2", "launch_options": ["--model", "a value; rm"], "left_out_options": ["--unknown-thing", "a word that is not an option name", "-made-up words"], "launch_options_unreadable": False,
                     "copy_problem": "it holds a longer copy, see %s" % pane if pane == "wX:p2" else None})
    ids = sorted(r["id8"] for r in rows if r["action"] == "switch")
    print(json.dumps({"mode": "preview", "panes": rows, "confirm": "switch-bulk:%s:%s:%s" % (session, to, ",".join(ids)) if ids else None, "fleet_gauge": behave.get("fleet_gauge", [])}))
    sys.exit(0)
progress = os.fdopen(os.open(args[args.index("--progress-file") + 1], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w")
def say(event): progress.write(json.dumps(event) + "\\n"); progress.flush()
runs = os.path.join(here, "state", "workspace-organizer", "handoff-runs"); os.makedirs(runs, exist_ok=True)
for pane, id8 in refs:
    number = pane.split(":p")[1]
    if behave.get("die") == pane:
        sys.stderr.write("Error: Another handoff-restart or restart batch holds %s.\\n" % pane); sys.exit(1)
    sys.stderr.write("[1/2] conn / fix button (%s): switching from 'work' to 'personal'...\\n" % pane); sys.stderr.flush()
    name = "handoff-20261223-000000-00000%s.json" % number
    record = {"panes": {pane: {"step": "stop_agent", "state": "pending", "exit_typed_at": "t", **behave.get("record", {}).get(pane, {})}}}
    with open(os.path.join(runs, name), "w") as out: json.dump(record, out)
    say({"event": "running", "pane_id": pane, "id8": id8, "record": name})
    if behave.get("crash") == pane: sys.exit(1)
    while not os.path.exists(os.path.join(here, "go-" + number)): time.sleep(0.02)
    failed = behave.get("fail", {}).get(pane)
    record["panes"][pane].update(state="needs_you" if failed else "sent", step="wait_resumed" if failed else "resume", resume_typed_at="t")
    with open(os.path.join(runs, name), "w") as out: json.dump(record, out)
    say({"event": "done", "row": {"pane_id": pane, "id8": id8, "state": "needs_you" if failed else "sent", "detail": failed,
         "resume": [{"say": "Look at " + pane + " first.", "copy": "claude --resume made-up", "where": "shell"}] if failed else [], **behave.get("row", {}).get(pane, {})}})
say({"event": "end", "kit_added": behave.get("kit_adds", []), "interrupted": False, "no_fresh_claude": False, **behave.get("end", {}).get(session, {})})
`;

const LISTS = {
  workspace: { workspaces: [{ workspace_id: 'wX', label: 'conn' }, { workspace_id: 'wS', label: 'fleet' }, { workspace_id: 'wY', label: 'notes' }] },
  tab: { tabs: [{ tab_id: 'wX:t1', label: 'fix button' }, { tab_id: 'wS:t1', label: 'ship' }, { tab_id: 'wY:t1', label: 'week plan' }] },
};

async function lab(body, { behave = {}, now, seen = [] } = {}) {
  const tools = tempTree('herdr-switch-run-');
  tools.write('workspace-organizer.py', STAND_IN);
  tools.write('behave.json', JSON.stringify(behave));
  const script = tools.abs('workspace-organizer.py');
  const { tree, fake, root } = restartFixture({
    handle: async (file, args, options) => {
      if (file === 'herdr') seen.push(args);
      if (args.includes('--list-accounts')) return ok(ACCOUNTS);
      if (args[0] === script) return defaultRunner(file, args, options);
      if (file === 'herdr' && args[0] === '--session' && args[3] === 'list' && LISTS[args[2]]) return ok({ result: LISTS[args[2]] });
      return undefined;
    },
  });
  const env = { PATH: process.env.PATH, CLAUDE_CONFIG_DIR: root, HERDR_SOCKET_PATH: '/made/up', HERDR_PANE_ID: 'w9:p9' };
  const start = () => startServer({ runner: fake.runner, env, toolRoot: tools.root, ...(now ? { now } : {}) });
  let server = await start();
  const api = {
    tools,
    post: async (action, params) => (await client(server)).post(action, params),
    calls: () => fs.readFileSync(tools.abs('calls.jsonl'), 'utf8').trim().split('\n').map((line) => JSON.parse(line)),
    go: (...numbers) => numbers.forEach((n) => tools.write(`go-${n}`, '')),
    status: async () => (await api.post('account-switch-status')).json.data.job,
    until: async (test_, label) => {
      for (let turn = 0; turn < 500; turn += 1) {
        const job = await api.status();
        if (job && test_(job)) return job;
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      throw new Error(`never ${label}: ${JSON.stringify(await api.status())}`);
    },
    preview: async (panes, to = 'personal') => (await api.post('account-switch-preview', { panes, to })).json.data,
    run: (preview, extra = {}) => api.post('account-switch-run', {
      plan: preview.plan, to: preview.to, sessions: preview.rows.filter((row) => row.action === 'switch').map((row) => `${row.herdr_session}|${row.pane_id}|${row.id}`), ...extra,
    }),
    restart: async () => { await server.close(); server = await start(); },
    jobDir: () => {
      const jobs = tools.abs('state/workspace-organizer/switch-jobs');
      return path.join(jobs, fs.readdirSync(jobs).sort().pop());
    },
    // Ends the runner and the tool it started. The runner writes both ids just after it starts the tool, so on a slow Mac the tool's first
    // progress line can be there before them.
    killRun: async () => {
      const file = path.join(api.jobDir(), 'state.json');
      for (let turn = 0; turn < 500; turn += 1) {
        const runner = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {};
        if (runner.child_pid) {
          process.kill(runner.pid, 'SIGKILL');
          process.kill(runner.child_pid, 'SIGKILL');
          return;
        }
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      throw new Error('the runner never wrote the ids of its processes');
    },
  };
  try {
    await body(api);
  } finally {
    // A run a test left waiting is let go, then its processes end by themselves.
    for (const n of [1, 2, 4]) api.go(n);
    await server.close();
    tree.cleanup();
  }
}

const by = (rows) => Object.fromEntries(rows.map((row) => [row.pane_id, row]));

test('preview: every session by its space / tab, what would happen to it, why one is skipped and what fixes it; nothing is run or written', async () => {
  await lab(async ({ preview, calls, tools }) => {
    const data = await preview([P2, P4, 'project-a|wS:p1|aaaaaaa5', Y1, 'project-a|wX:p9|aaaaaaa9']);
    assert.match(data.plan, /^p[0-9a-f]{24}$/);
    const rows = by(data.rows);
    assert.deepEqual([rows['wX:p2'].label, rows['wX:p4'].label], ['conn / fix button (aaaaaaa2)', 'conn / fix button (aaaaaaa4)'], 'two sessions of one tab are told apart');
    assert.equal(rows['wS:p1'].label, 'fleet / ship');
    assert.equal(rows['wX:p9'].label, 'session aaaaaaa9', 'a pane that is gone has no space or tab, and its address is still not its name');
    assert.equal(data.rows.some((row) => /w[A-Z]:p\d/.test(`${row.label} ${row.why} ${row.fix}`)), false);
    assert.deepEqual([rows['wX:p2'].action, rows['wX:p2'].from, rows['wX:p2'].files, rows['wX:p2'].bytes, rows['wX:p4'].limit_menu], ['switch', 'work', 3, 2048, true]);
    assert.deepEqual([rows['wX:p2'].way, rows['wX:p2'].draft, rows['wX:p4'].way, rows['wX:p4'].draft], ['handoff', true, 'copy', false]);
    assert.deepEqual([rows['wX:p2'].options, rows['wX:p2'].options_left_out, rows['wX:p2'].options_unreadable], [['--model'], ['--unknown-thing', 'a word that is not an option name'], false], 'only option names, and the word for one that is not, reach the page');
    assert.match(rows['wX:p2'].copy_problem, /^it holds a longer copy, see conn \/ fix button$/, 'why a copy would be refused, with the pane by its name');
    assert.deepEqual([rows['wS:p1'].action, rows['wS:p1'].fix], ['skip', 'Firstmate switches its own sessions.']);
    assert.deepEqual([rows['wY:p1'].action, rows['wY:p1'].why, rows['wY:p1'].fix], ['skip', 'notes / week plan has the focus, not another pane. Focus another pane first.', 'Then preview again.']);
    for (const call of calls()) {
      assert.equal(call.args.includes('--execute'), false);
      assert.equal(call.args.includes('--skip-firstmate'), true);
    }
    assert.equal(fs.existsSync(tools.abs('state')), false, 'a preview leaves nothing behind');
  }, { behave: { refuse: { 'wY:p1': ['focused', 'wY:p1 has the focus, not wX:p2. Focus another pane first.'] } } });
});

test('preview: a gauge that failed offers no session of that Herdr session, and a plan with nothing to switch has no id', async () => {
  await lab(async ({ preview }) => {
    const data = await preview([P2]);
    assert.equal(data.plan, null);
    assert.deepEqual([data.rows[0].action, data.rows[0].why], ['skip', 'the firstmate context gauge failed, so it could not be ruled out that firstmate owns this pane']);
  }, { behave: { fleet_gauge: [{ home: 1, rule6: 'failed' }] } });
});

test('run: only the previewed account and sessions, once, within ten minutes', async () => {
  let clock = new Date('2026-10-26T02:00:00Z');
  await lab(async ({ preview, run, post, tools }) => {
    const data = await preview([P2, P4]);
    for (const [params, code] of [
      [{ plan: 'p' + '0'.repeat(24) }, 'stale_preview'],
      [{ to: 'work' }, 'confirm_mismatch'],
      [{ sessions: [P2] }, 'confirm_mismatch'],
      [{ sessions: [P2, P4, Y1] }, 'confirm_mismatch'],
    ]) {
      const refused = await run(data, params);
      assert.deepEqual([refused.status, refused.json.code], [409, code], JSON.stringify(params));
    }
    clock = new Date(clock.getTime() + 11 * 60 * 1000);
    assert.equal((await run(data)).json.code, 'stale_preview');
    assert.equal(fs.existsSync(tools.abs('state')), false, 'a refused press starts nothing');
    assert.equal((await post('account-switch-status')).json.data.job, null);
  }, { now: () => clock });
});

test('run: the tool gets each preview\'s own confirm string, and the status follows each session to its end; the run outlives a server restart', async () => {
  await lab(async ({ preview, run, go, until, calls, restart, jobDir }) => {
    const data = await preview([P2, P4, Y1, 'project-a|wS:p1|aaaaaaa5']);
    assert.deepEqual(data.kit_adds, ['the handoff skill']);
    assert.match(data.kit_undo, /claude-account-kit\.py undo --account personal --go$/);
    const started = await run(data);
    assert.equal(started.status, 200, started.raw);
    let job = await until((found) => by(found.sessions)['wX:p2'].state === 'switching', 'switching');
    let rows = by(job.sessions);
    assert.deepEqual([job.state, job.to, rows['wX:p2'].step, rows['wX:p2'].typed, rows['wX:p4'].state, rows['wY:p1'].state, rows['wS:p1'].state], ['running', 'personal', 'stopping the old agent', ['/exit'], 'waiting', 'waiting', 'skipped']);
    assert.deepEqual(job.sessions.map((row) => row.confirmed), [true, true, true, false]);
    // One run at a time.
    const again = await preview([P2]);
    assert.equal((await run(again)).json.code, 'switch_running');
    await restart();
    go(2, 4);
    job = await until((found) => by(found.sessions)['wY:p1'].state === 'switching', 'on the second Herdr session after a restart');
    rows = by(job.sessions);
    assert.deepEqual([rows['wX:p2'].state, rows['wX:p4'].state, rows['wX:p4'].why], ['switched', 'needs_you', 'It did not come up. See conn / fix button (aaaaaaa4).']);
    assert.deepEqual(rows['wX:p4'].resume, [{ say: 'Look at conn / fix button (aaaaaaa4) first.', copy: 'claude --resume made-up', where: 'shell' }]);
    assert.deepEqual(rows['wX:p4'].typed, ['the handoff request (the old account could not answer it)', '/exit', 'the command that resumes it']);
    go(1);
    job = await until((found) => found.state === 'finished', 'finished');
    assert.equal(by(job.sessions)['wY:p1'].state, 'switched');
    assert.match(by(job.sessions)['wY:p1'].why, /^Its draft was not pasted back\. It is saved under "draft" in state\/workspace-organizer\/handoff-runs\/handoff-20261223-000000-000001\.json\.$/);
    assert.equal(by(job.sessions)['wY:p1'].draft_left, true);
    assert.deepEqual(job.kit_added, ['the handoff skill']);
    assert.ok(job.finished_at);
    const executed = calls().filter((call) => call.args.includes('--execute'));
    const dir = jobDir();
    assert.deepEqual(executed.map((call) => call.args), [
      ['--session', 'project-a', 'switch-bulk', '--to', 'personal', '--pane', 'wX:p2:aaaaaaa2', '--pane', 'wX:p4:aaaaaaa4', '--skip-firstmate', '--json', '--progress-file', path.join(dir, 'progress-0.jsonl'), '--execute', '--confirm', 'switch-bulk:project-a:personal:aaaaaaa2,aaaaaaa4'],
      ['--session', 'project-b', 'switch-bulk', '--to', 'personal', '--pane', 'wY:p1:aaaaaaa6', '--skip-firstmate', '--json', '--progress-file', path.join(dir, 'progress-1.jsonl'), '--execute', '--confirm', 'switch-bulk:project-b:personal:aaaaaaa6'],
    ]);
    assert.deepEqual(executed.flatMap((call) => call.herdr), [], 'the run reaches Herdr as the preview did, with no HERDR_ variable of the server');
    assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
    for (const name of fs.readdirSync(dir)) assert.equal(fs.statSync(path.join(dir, name)).mode & 0o777, 0o600, name);
  }, { behave: { fail: { 'wX:p4': 'It did not come up. See wX:p4.' }, kit_adds: ['handoff'], record: { 'wX:p4': { old_account_cannot_answer: 'its turn ended in an API error' } }, row: { 'wY:p1': { draft_left: true } } } });
});

test('status: a tool that stops before a session says why, and nothing was typed there', async () => {
  await lab(async ({ preview, run, go, until }) => {
    await run(await preview([P2, P4]));
    go(2);
    const job = await until((found) => found.state === 'finished', 'finished');
    const rows = by(job.sessions);
    assert.equal(rows['wX:p2'].state, 'switched');
    assert.deepEqual([rows['wX:p4'].state, rows['wX:p4'].typed, rows['wX:p4'].why], ['not_started', [], 'Another handoff-restart or restart batch holds conn / fix button (aaaaaaa4).']);
  }, { behave: { die: 'wX:p4' } });
});

test('status: a run whose processes are gone is stopped, and a stopped old agent gets the copy command', async () => {
  await lab(async ({ preview, run, until, killRun }) => {
    await run(await preview([P2]));
    await until((found) => found.sessions[0].state === 'switching', 'switching');
    await killRun();
    const job = await until((found) => found.state === 'stopped', 'stopped');
    const [row] = job.sessions;
    assert.equal(row.state, 'stopped');
    assert.equal(row.why, 'The switch tool stopped without finishing this session.');
    assert.equal(row.resume.length, 1);
    assert.match(row.resume[0].copy, new RegExp(`claude-account-switch\\.py ${ID(2)} --to personal --from work --fm-home '/made/up home' --execute$`));
  }, { behave: { fm_home: '/made/up home' } });
});

test('status: a run that died after a handoff was written offers that handoff, not a copy of the whole session', async () => {
  await lab(async ({ preview, run, until, killRun }) => {
    await run(await preview([P2]));
    await until((found) => found.sessions[0].typed.includes('/exit'), 'after /exit');
    await killRun();
    const job = await until((found) => found.state === 'stopped', 'stopped');
    assert.deepEqual(job.sessions[0].resume, [{ say: "Look at the pane. Once the old agent has stopped, start a fresh Claude under account 'personal' there and have it read this handoff.", copy: '/made/up/handoff.md', where: 'file' }]);
  }, { behave: { record: { 'wX:p2': { document: '/made/up/handoff.md' } } } });
});

test('status: a run that died after the fresh Claude was started, before it was told anything, says what to have it read', async () => {
  await lab(async ({ preview, run, until, killRun }) => {
    await run(await preview([P2]));
    await until((found) => found.sessions[0].typed.includes('the command that starts a fresh Claude'), 'after the start line');
    await killRun();
    const job = await until((found) => found.state === 'stopped', 'stopped');
    assert.deepEqual(job.sessions[0].resume, [{ say: "Look at the pane. Once Claude is up under account 'personal' there, have it read this handoff.", copy: '/made/up/handoff.md', where: 'file' }]);
  }, { behave: { record: { 'wX:p2': { document: '/made/up/handoff.md', resume_typed_at: 't' } } } });
});

test('status: a run that died once the handoff message was recorded does not call it delivered, and offers the handoff', async () => {
  await lab(async ({ preview, run, until, killRun }) => {
    await run(await preview([P2]));
    await until((found) => found.sessions[0].typed.includes('the message to read the handoff'), 'after the message is recorded');
    await killRun();
    const job = await until((found) => found.state === 'stopped', 'stopped');
    assert.deepEqual(job.sessions[0].resume, [{ say: "Look at the pane: it should show Claude under account 'personal' reading its handoff. If the conversation does not show the message, have Claude read this handoff.", copy: '/made/up/handoff.md', where: 'file' }]);
  }, { behave: { record: { 'wX:p2': { document: '/made/up/handoff.md', resume_typed_at: 't', prompt_sent_at: 't' } } } });
});

// Each record is one the tool can leave when it is killed (workspace-organizer.py SwitchRun); its own resume_steps gives the same advice.
const RECORD_FILE = 'state/workspace-organizer/handoff-runs/handoff-20261223-000000-000002.json';
const NOT_EXITED = { exit_typed_at: null };
const COPIED = { limit_menu_at_start: true, old_account_cannot_answer: 'its usage limit is reached', resume_typed_at: '2' };
const DEAD = [
  ['the copy way, after /clear', { ...COPIED, document: '/made/up/handoff.md', clear_text_typed_at: '3', clear_typed_at: '4' },
    { state: 'stopped', copy: '/made/up/handoff.md', where: 'file', say: /^\/clear was typed and may have run\. Look at the pane/ }],
  ['the copy way, /clear in the input box', { ...COPIED, document: '/made/up/handoff.md', clear_text_typed_at: '3' },
    { state: 'stopped', copy: '/made/up/handoff.md', where: 'file', say: /^\/clear was typed and may have run\. Look at the pane/ }],
  ['the copy way, resumed and not cleared', { ...COPIED, document: '/made/up/handoff.md' },
    { state: 'stopped', copy: /claude-account-switch\.py .* --to personal --from work --execute$/, where: 'shell', say: /Look at the pane.*Only if it shows a shell prompt/ }],
  ['needs you, on the copy way after /clear', { ...COPIED, state: 'needs_you', reason: 'session_moved', detail: 'text of the transcript', document: '/made/up/handoff.md', clear_text_typed_at: '3', clear_typed_at: '4' },
    { state: 'needs_you', copy: '/made/up/handoff.md', where: 'file', say: /^\/clear was typed/, why: /Its last problem: session moved\.$/ }],
  ['a handoff written, nothing stopped', { ...NOT_EXITED, document: '/made/up/handoff.md' },
    { state: 'stopped', copy: '/made/up/handoff.md', where: 'file', say: /^Nothing was stopped/ }],
  ['a draft set aside', { ...NOT_EXITED, draft_saved_at: '1', draft_clear_typed_at: '1' }, { state: 'stopped', draft: true }],
  ['a draft saved, its clearing not recorded yet', { ...NOT_EXITED, draft_saved_at: '1' }, { state: 'stopped', draft: true }],
  ['a draft pasted back', { ...NOT_EXITED, draft_saved_at: '1', draft_clear_typed_at: '1', draft_paste_typed_at: '2', draft_pasted: true }, { state: 'stopped' }],
  ['switched, the draft not back yet', { state: 'sent', document: '/made/up/handoff.md', resume_typed_at: '2', prompt_sent_at: '3', draft_saved_at: '1', draft_clear_typed_at: '1' }, { state: 'switched', draft: true }],
];
for (const [name, record, expected] of DEAD) {
  test(`status: a run that died says how to finish: ${name}`, async () => {
    await lab(async ({ preview, run, until }) => {
      await run(await preview([P2]));
      const [row] = (await until((found) => found.state !== 'running' && found.sessions[0].state !== 'waiting', 'ended')).sessions;
      assert.equal(row.state, expected.state);
      assert.equal(row.resume.length, expected.copy ? 1 : 0);
      if (expected.copy) {
        const [step] = row.resume;
        assert.equal(step.where, expected.where);
        assert.match(step.say, expected.say);
        if (typeof expected.copy === 'string') assert.equal(step.copy, expected.copy);
        else assert.match(step.copy, expected.copy);
      }
      if (expected.why) assert.match(row.why, expected.why);
      assert.equal(row.draft_left === true, expected.draft === true);
      assert.equal(row.why.includes(`saved under "draft" in ${RECORD_FILE}`), expected.draft === true);
    }, { behave: { crash: 'wX:p2', record: { 'wX:p2': record } } });
  });
}

// A tool that was stopped, that died or that stopped itself must not be followed by the next Herdr session's agents being ended.
for (const [name, behave, first] of [
  ['died mid-session', { crash: 'wX:p2' }, 'stopped'],
  ['ended before it typed anything', { die: 'wX:p2' }, 'not_started'],
  ['was stopped', { end: { 'project-a': { interrupted: true } } }, 'switched'],
  ['saw no fresh Claude come up twice', { end: { 'project-a': { no_fresh_claude: true } } }, 'switched'],
]) {
  test(`run: no further Herdr session is started when the tool ${name}`, async () => {
    await lab(async ({ preview, run, go, until, calls }) => {
      await run(await preview([P2, Y1]));
      go(2, 1);
      const job = await until((found) => found.state === 'finished', 'finished');
      const rows = by(job.sessions);
      assert.deepEqual([rows['wX:p2'].state, rows['wY:p1'].state, rows['wY:p1'].why, rows['wY:p1'].typed], [first, 'not_started', 'The switch tool stopped before this session.', []]);
      assert.equal(rows['wX:p2'].resume.length, first === 'stopped' ? 1 : 0, 'an old agent that was stopped gets the line to finish');
      assert.deepEqual(calls().filter((call) => call.args.includes('--execute')).map((call) => call.args[1]), ['project-a']);
    }, { behave });
  });
}

test('status: a later run still shows what an earlier one of the last day left to finish by hand, until that pane is switched again', async () => {
  let clock = new Date('2026-10-26T02:00:00Z');
  await lab(async ({ preview, run, go, until, tools }) => {
    const press = async (panes, later = 60 * 1000) => {
      clock = new Date(clock.getTime() + later);
      const started = (await run(await preview(panes))).json.data.job;
      return until((job) => job.id === started && job.state === 'finished', 'finished');
    };
    go(2, 4);
    const first = await press([P2]);
    assert.deepEqual(first.sessions.map((row) => [row.state, row.earlier]), [['needs_you', undefined]]);
    const second = await press([P4]);
    assert.deepEqual(second.sessions.map((row) => [row.pane_id, row.state, row.confirmed, row.earlier]), [['wX:p4', 'switched', true, undefined], ['wX:p2', 'needs_you', false, first.id]]);
    assert.equal(second.sessions[1].why, 'Left from an earlier run to personal. It waits at a dialog.');
    assert.equal(second.sessions[1].resume.length, 1, 'with its line to finish by hand');
    tools.write('behave.json', '{}');
    const third = await press([P2]);
    assert.deepEqual(third.sessions.map((row) => [row.pane_id, row.state, row.earlier]), [['wX:p2', 'switched', undefined]]);
  }, { behave: { fail: { 'wX:p2': 'It waits at a dialog.' } }, now: () => clock });
});

// Presses a run a minute after the last one and waits for its end.
const presser = ({ preview, run, until }, tick) => async (panes) => {
  tick();
  const started = (await run(await preview(panes))).json.data.job;
  return until((job) => job.id === started && job.state === 'finished', 'finished');
};
const DRAFT_LEFT = { fail: { 'wX:p2': 'It waits at a dialog.' }, row: { 'wX:p2': { draft_left: true } } };
const DRAFT_WHY = 'Left from an earlier run to personal. It waits at a dialog. Its draft was not pasted back. It is saved under "draft" in state/workspace-organizer/handoff-runs/handoff-20261223-000000-000002.json.';

test('status: where an earlier run saved a draft stays listed after later runs switched that pane, without its old steps', async () => {
  let clock = new Date('2026-10-26T02:00:00Z');
  await lab(async (api) => {
    const press = presser(api, () => { clock = new Date(clock.getTime() + 60 * 1000); });
    api.go(2, 4);
    const first = await press([P2]);
    assert.equal(first.sessions[0].resume.length, 1);
    api.tools.write('behave.json', '{}');
    const kept = ['wX:p2', 'needs_you', first.id, DRAFT_WHY, true, []];
    const rows = (job) => job.sessions.map((row) => [row.pane_id, row.state, row.earlier, row.why, row.draft_left, row.resume]);
    assert.deepEqual(rows(await press([P2])), [['wX:p2', 'switched', undefined, '', undefined, []], kept]);
    assert.deepEqual(rows(await press([P4])), [['wX:p4', 'switched', undefined, '', undefined, []], kept], 'also when the run that took the pane is itself an earlier one');
  }, { behave: DRAFT_LEFT, now: () => clock });
});

test('status: a later run that never started on a pane hides nothing an earlier one left for it', async () => {
  for (const [state, behave] of [['not_started', { die: 'wX:p2' }], ['skipped', { row: { 'wX:p2': { state: 'skipped', detail: 'It is not idle.' } } }]]) {
    let clock = new Date('2026-10-26T02:00:00Z');
    await lab(async (api) => {
      const press = presser(api, () => { clock = new Date(clock.getTime() + 60 * 1000); });
      api.go(2);
      const first = await press([P2]);
      const left = (job) => job.sessions.filter((row) => row.earlier).map((row) => [row.pane_id, row.earlier, row.why, row.resume.length]);
      const whole = [['wX:p2', first.id, 'Left from an earlier run to personal. It waits at a dialog.', 1]];
      api.tools.write('behave.json', JSON.stringify(behave));
      const second = await press([P2]);
      assert.equal(second.sessions[0].state, state);
      assert.deepEqual(left(second), whole, state);
      api.tools.write('behave.json', '{}');
      clock = new Date(clock.getTime() + 60 * 1000);
      await api.run(await api.preview([P4, P2]));
      const going = await api.until((job) => by(job.sessions)['wX:p4']?.state === 'switching', 'switching');
      assert.equal(going.sessions.find((row) => row.pane_id === 'wX:p2' && !row.earlier).state, 'waiting');
      assert.deepEqual(left(going), whole, `waiting, after a run that was ${state}`);
      api.go(4);
      assert.deepEqual(left(await api.until((job) => job.state === 'finished' && job.id !== second.id, 'finished')), [], 'switched now');
    }, { behave: { fail: { 'wX:p2': 'It waits at a dialog.' } }, now: () => clock });
  }
});

test('status: what an earlier run left is not shown a day later', async () => {
  let clock = new Date('2026-10-26T02:00:00Z');
  await lab(async ({ preview, run, go, until }) => {
    const press = async (panes) => {
      const started = (await run(await preview(panes))).json.data.job;
      return until((job) => job.id === started && job.state === 'finished', 'finished');
    };
    go(2, 4);
    await press([P2]);
    clock = new Date(clock.getTime() + 25 * 60 * 60 * 1000);
    assert.deepEqual((await press([P4])).sessions.map((row) => row.pane_id), ['wX:p4']);
  }, { behave: { fail: { 'wX:p2': 'It waits at a dialog.' } }, now: () => clock });
});

test('preview: a session that runs with a firstmate home is marked so, and the folder is not sent', async () => {
  await lab(async ({ preview }) => {
    const data = await preview([P2]);
    assert.equal(data.rows[0].fm_home_set, true);
    assert.doesNotMatch(JSON.stringify(data.rows), /made\/up/);
  }, { behave: { fm_home: '/made/up home' } });
  await lab(async ({ preview }) => {
    assert.equal((await preview([P2])).rows[0].fm_home_set, false);
  });
});

test('status: a ps that does not answer does not turn a live run into a stopped one, and a reused pid does not keep one running', () => {
  const tree = tempTree('herdr-switch-ps-');
  const dir = 'state/workspace-organizer/switch-jobs/switch-20261223T000000Z-abcdef';
  tree.write(`${dir}/job.json`, JSON.stringify({ to: 'personal', created: new Date().toISOString(), sessions: [], groups: [{ session: 'project-a', confirm: 'x', panes: [{ pane_id: 'wX:p2', id: 'aaaaaaa2' }] }] }));
  tree.write(`${dir}/runner.pid`, String(process.pid));
  const state = (processCommand) => createSwitchRuns({ toolRoot: tree.root, adapter: {}, processCommand }).status().job.state;
  assert.equal(state(() => null), 'running');
  assert.equal(state(() => 'node some-other-program'), 'stopped');
  tree.write(`${dir}/runner.pid`, '999999999');
  assert.equal(state(() => null), 'stopped', 'a pid that is not there is not running');
  tree.cleanup();
});

test('typed so far follows the way the tool went: a fresh Claude, or a copy when the old account could not answer', () => {
  const draft = { draft_read_typed_at: 't1', draft_saved_at: 't1', draft_clear_typed_at: 't1', draft_paste_typed_at: 't9', draft_pasted: true };
  assert.deepEqual(typedSoFar({ ...draft, ask_started_at: 't2', exit_typed_at: 't3', resume_typed_at: 't4', prompt_sent_at: 't5', state: 'sent' }),
    ['Ctrl+G and Ctrl+C (set the draft aside)', 'the handoff request', '/exit', 'the command that starts a fresh Claude', 'the message to read the handoff', 'the draft, pasted back without Enter']);
  // On the usage-limit menu from the start: nothing was asked of the old account.
  assert.deepEqual(typedSoFar({ limit_menu_at_start: true, limit_menu_dismissed_at: 't0', old_account_cannot_answer: 'its usage limit is reached', exit_typed_at: 't1', resume_typed_at: '2026-12-23T01:00:10+00:00', account: 'personal', ask_started_at: '2026-12-23T01:00:20+00:00', clear_typed_at: 't4', state: 'sent' }),
    ['Esc (closed the usage-limit menu)', '/exit', 'the command that resumes it', 'the handoff request', '/clear', 'the resume message']);
  // The request is what ran into the limit: the menu is closed after it.
  assert.deepEqual(typedSoFar({ old_account_cannot_answer: 'its usage limit is reached', ask_started_at: '2026-12-23T01:00:00+00:00', limit_menu_dismissed_at: 't1', exit_typed_at: 't2' }),
    ['the handoff request (the old account could not answer it)', 'Esc (closed the usage-limit menu)', '/exit']);
  // A menu that comes up after the handoff is written is closed on the usual way, which stays the usual way.
  assert.deepEqual(typedSoFar({ ask_started_at: 't1', limit_menu_dismissed_at: 't2', exit_typed_at: 't3', resume_typed_at: 't4' }),
    ['the handoff request', 'Esc (closed the usage-limit menu)', '/exit', 'the command that starts a fresh Claude']);
  // Only what was typed: a draft read and saved but not cleared, a draft that was never taken out of its box.
  assert.deepEqual(typedSoFar({ step: 'draft', draft_read_typed_at: 't1', draft_saved_at: 't1', draft_pasted: true }), ['Ctrl+G (to read the draft)']);
  assert.deepEqual(typedSoFar({ step: 'draft' }), []);
  assert.deepEqual(typedSoFar({ ...draft, draft_pasted: false }), ['Ctrl+G and Ctrl+C (set the draft aside)', 'the draft, pasted without Enter (the input box did not show it)']);
  assert.deepEqual(typedSoFar({ exit_text_typed_at: 't' }), ['/exit (in the input box, Enter not pressed)']);
  assert.deepEqual(typedSoFar({}), []);
});

test('preview: a Herdr session that is not running is never asked for its names', async () => {
  const asked = [];
  await lab(async ({ preview }) => {
    const data = await preview(['ghost-session|wX:p2|aaaaaaa2']);
    assert.deepEqual([data.plan, data.rows[0].why, data.rows[0].label], [null, 'session not running', 'session aaaaaaa2']);
  }, { seen: asked });
  assert.equal(asked.some((args) => args.includes('ghost-session')), false, JSON.stringify(asked));
});

test('the three actions answer for this machine only, and only the run is a write', async () => {
  const server = await startServer();
  try {
    for (const [name, tier] of [['account-switch-preview', 0], ['account-switch-run', 1], ['account-switch-status', 0]]) {
      assert.deepEqual([server.api.ACTIONS[name].tier, server.api.ACTIONS[name].local], [tier, true], name);
    }
    const { post } = await client(server);
    assert.equal((await post('account-switch-preview', { panes: [P2], to: 'personal', extra: 1 })).status, 400);
    assert.equal((await post('account-switch-run', { plan: 'x', to: 'personal', sessions: 'all' })).status, 400);
  } finally { await server.close(); }
});
