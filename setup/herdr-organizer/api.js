'use strict';

// HTTP surface for the Herdr restart tools. organizer-serve.sh requires this module and
// hands it every /api/herdr-organizer/* request before its shared CORS handling.
//
//   GET  /api/herdr-organizer/token   same-origin only; returns the per-start token
//   POST /api/herdr-organizer/run     { action, params }; the browser names a fixed
//                                     action from ACTIONS and sends validated params
//
// The browser never sends a command, an argument list or free text that reaches
// a shell. Unknown actions and unknown params are refused.
//
// A request that came in on the phone listener (phone.js, opt-in) is handed to handle()
// with listener 'tailnet', after phone.js has checked the Host, Origin, Fetch-Metadata and
// the passcode session. The same routes then run under the tailnet guard instead: the
// Host and Origin must be the one Tailscale address and port, and the token, Fetch-Metadata,
// JSON and one-change-at-a-time rules are the loopback ones. The two listeners share one
// token and one lock.
//
// A request from either listener may also name another machine (S4 of the multi-machine plan): { action, params, machine }. This server then asks that machine's own organizer
// through the owner's SSH forward (peers.js), checks the answer at the boundary (boundary.js) and answers the page in the same shape. The other machine's
// server re-validates everything with its own allowlist, token and lock; the lock here is one per machine, so a seal on one machine never waits for a save
// on another. Without `machine` (or with this machine's own id) nothing changes.

const os = require('os');
const path = require('path');
const { createGuard, TOKEN_HEADER } = require('./guard');
const tailnetLane = require('../transcript-reader/tailnet');
const { createAdapter, AdapterError } = require('./adapter');
const { buildShareReport } = require('./redact');
const { createRollover } = require('./rollover');
const { createSwitches } = require('./rollover-switches');
const { createSwitchRuns } = require('./switch-run');
const { createPreview } = require('./rollover-preview');
const peersModule = require('./peers');
const boundary = require('./boundary');

const PREFIX = '/api/herdr-organizer/';
// The organizer page the phone lands on, and the sign-in routes the phone listener adds. The passcode, the
// cookie and the sessions are the transcript reader's (one sign-in opens both apps on the tailnet address).
const PAGE_PATH = '/apps/wip-herdr-workspace-organizer.html';
const ORGANIZER_SITE = {
  noun: 'organizer', title: 'Herdr organizer', openLabel: 'Open the organizer', passcodeCommand: 'setup/transcript-reader/serve.sh passcode',
  prefix: '/herdr-organizer/', signin: '/herdr-organizer/signin', signout: '/herdr-organizer/signout', home: PAGE_PATH, landing: PAGE_PATH, rootRedirect: false,
};
const MAX_BODY_BYTES = 64 * 1024;
// How long a forwarded action may take before the page is told the machine did not answer. It must outlast the far adapter's own limit for the tool behind the
// action, or a slow answer is taken for a machine that is down while the far machine is still working. Those limits: the identity check and the seal 15 minutes, the
// preflight 10, the reconcile preview 5, the archive-all preview 3, the cleanup preview 2 for each workspace, the context gauge that handoff-restart-command waits for 2,
// and the four calls in a row behind save-manual-identity (the session list 15 seconds, the pane list 20, the store check 60, the registry write 60).
// FORWARD_SLOW_MS is a little over the longest of the 15 minutes. A share report runs one identity check for each session, then a preflight, so it waits for all of them.
// Everything else is a quick read.
const FORWARD_SLOW_MS = 16 * 60 * 1000;
const FORWARD_MS = 120000;
const SLOW_ACTIONS = new Set(['verify', 'verify-apply', 'preflight', 'seal-bundle', 'snapshot', 'context-gauge', 'rollover-preview', 'reconcile-preview', 'archive-all-preview', 'cleanup-preview', 'handoff-restart-command', 'save-manual-identity']);
const forwardTimeoutMs = (name, params) => (name === 'share-report' ? FORWARD_SLOW_MS * (params.sessions.length + 1) : SLOW_ACTIONS.has(name) ? FORWARD_SLOW_MS : FORWARD_MS);

function send(res, status, body) {
  const payload = JSON.stringify(body);
  // Deliberately no Access-Control-Allow-* headers on any response from here.
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(payload);
}

function fail(res, status, code, message, details) {
  send(res, status, { status: 'error', code, message, ...(details ? { details } : {}) });
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    let done = false;
    req.on('data', (chunk) => {
      if (done) return;
      size += chunk.length;
      if (size > MAX_BODY_BYTES) { done = true; reject(new AdapterError('Request body too large.', 413)); return; }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (done) return;
      done = true;
      try {
        const value = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
        if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('not an object');
        resolve(value);
      } catch { reject(new AdapterError('Invalid JSON body.')); }
    });
    req.on('error', () => { if (!done) { done = true; reject(new AdapterError('Request failed.')); } });
  });
}

const TYPE_CHECKS = {
  string: (value) => typeof value === 'string' && value.length <= 200,
  boolean: (value) => typeof value === 'boolean',
  array: (value) => Array.isArray(value) && value.length <= 64,
  object: (value) => value !== null && typeof value === 'object' && !Array.isArray(value),
};

// params spec: { name: { type, optional } }. Unknown keys are refused.
function validateParams(spec, params) {
  const input = params === undefined ? {} : params;
  if (!TYPE_CHECKS.object(input)) throw new AdapterError('Invalid params.');
  for (const key of Object.keys(input)) if (!Object.prototype.hasOwnProperty.call(spec, key)) throw new AdapterError('Unknown param: ' + key.slice(0, 40));
  for (const [key, rule] of Object.entries(spec)) {
    if (input[key] === undefined) {
      if (!rule.optional) throw new AdapterError('Missing param: ' + key);
      continue;
    }
    if (!TYPE_CHECKS[rule.type](input[key])) throw new AdapterError('Invalid param: ' + key);
  }
  return input;
}

// tailnet: { ip, passcodeFile[, port, words] } when phone.js also listens on the Tailscale address (words: what the sign-in pages call this machine, on a node); log takes
// one line of text, the sign-in record (the server's stderr when left out).
// peers: the machines this one can reach (peers.js: fromEnvironment for the server, a stand-in for a test); left out, this is the only machine.
function create({ root, port, toolRoot, adapter, token, now = () => new Date(), env = process.env, rollover, switches, preview, tailnet = null, log, peers = null } = {}) {
  const resolvedToolRoot = toolRoot || env.HERDR_ORGANIZER_TOOL_ROOT || path.join(root, 'setup', 'herdr');
  const guard = createGuard({ port, token });
  const lane = tailnet && tailnetLane.create({ ip: tailnet.ip, ...(tailnet.https ? { scheme: 'https', host: tailnet.https.host.toLowerCase() } : {}), port: tailnet.port || port, token: guard.token, tokenHeader: TOKEN_HEADER, passcodeFile: tailnet.passcodeFile, site: tailnet.words ? { ...ORGANIZER_SITE, ...tailnet.words } : ORGANIZER_SITE, ...(log ? { log } : {}) });
  // The guard that holds for a request: the loopback one, or the tailnet listener's (its own Host and
  // Origin, the same token). Set by handle().
  const guards = new WeakMap();
  const guardFor = (req) => guards.get(req) || guard;
  // The firstmate home and code root the context gauge reads, as organizer-serve.sh names them.
  const fmHome = env.HERDR_ORGANIZER_FM_HOME || path.join(os.homedir(), 'fm-homes', 'main');
  const gaugeScript = env.HERDR_ORGANIZER_GAUGE_SCRIPT || path.join(os.homedir(), 'workspace', 'firstmate', 'bin', 'fm-ctx-gauge.sh');
  const tools = adapter || createAdapter({ toolRoot: resolvedToolRoot, env, fmHome, gaugeScript });
  const rolloverView = rollover || createRollover({ env, now, ledgerPath: path.join(resolvedToolRoot, 'state', 'workspace-organizer', 'rollover-switches', 'ledger.json') });
  const rolloverSwitches = switches || createSwitches({ rollover: rolloverView, toolRoot: resolvedToolRoot, now });
  const rolloverPreview = preview || createPreview({ rollover: rolloverView, env });
  const switchRuns = createSwitchRuns({ toolRoot: resolvedToolRoot, adapter: tools, env, now });
  let tier1Busy = false;
  const busyMachines = new Set();
  const selfMachine = peers ? peers.self : { id: 'local', label: 'This machine', tier: process.platform === 'darwin' ? 'private' : 'shared' };
  // A phone is told a linked machine's display name and never its ssh alias. The alias is in the machine's line, in the reason it is not up (a command to run, `--host <alias>`) and in
  // the refusals that quote that reason, so a phone gets no alias, no reason, and its own words for a refusal. The page then offers no ssh command for that machine.
  const forPhone = (view) => ({ ...view, ssh: null, reason: '' });
  const phonePeer = (peer) => ({
    ...peer,
    ssh: null,
    view: () => forPhone(peer.view()),
    run: async (name, params, options) => {
      // `phone` marks the forwarded request, so the far machine's audit line can tell a phone from the owner's own page.
      try { return await peer.run(name, params, { ...options, phone: true }); } catch (error) {
        if (!(error instanceof peersModule.PeerError)) throw error;
        const why = error.kind === 'needs_update' ? `${peer.label} runs another version of the organizer. Copy the current code there from the Mac.` : `${peer.label} answered something this page cannot read.`;
        throw new peersModule.PeerError(error.kind, why);
      }
    },
  });
  const selfOnlyView = () => ({ self: { id: selfMachine.id, label: selfMachine.label, tier: selfMachine.tier }, machines: [{ id: selfMachine.id, label: selfMachine.label, tier: selfMachine.tier, ssh: null, self: true, status: 'up', since: null, last_ok: null, reason: '', commit: null, local_commit: null, api_version: peersModule.API_VERSION }], problems: [] });

  async function shareReport(params) {
    const sessions = await tools.requireSessions(params.sessions);
    const verifies = [];
    for (const name of sessions) verifies.push(await tools.verifyReport(name));
    const preflight = await tools.preflight(sessions, params.acknowledgements);
    return buildShareReport({
      sessions: sessions.map((name, index) => ({ name, verify: verifies[index], preflight })),
      includeLabels: params.include_labels === true,
      now: now(),
    });
  }

  // The fixed-action allowlist. tier 0 = read-only; tier 1 = private local writes
  // (added with the guarded-action phase). Anything not listed here is refused.
  // `local: true` actions answer for this server only: a request that names another machine for one is refused.
  const ACTIONS = {
    // Who this machine is and what it speaks, for the owner's other machines (peers.js asks it before it forwards anything).
    hello: { tier: 0, local: true, params: {}, run: () => (peers ? peers.hello() : { machine: { id: selfMachine.id, label: selfMachine.label, tier: selfMachine.tier }, api_version: peersModule.API_VERSION, commit: null, tool: 'herdr-organizer' }) },
    // The machines the page may name, this one first, each with whether it answers. The phone's address (ctx.lane) gets them by display name only (forPhone below), and not what is wrong with the
    // links file, which names files of this machine.
    machines: {
      tier: 0, local: true, params: { fresh: { type: 'boolean', optional: true } },
      run: async (p, ctx) => {
        if (!peers) return selfOnlyView();
        const view = await peers.view({ fresh: p.fresh === true });
        return ctx.lane ? { ...view, problems: [], machines: view.machines.map(forPhone) } : view;
      },
    },
    sessions: { tier: 0, params: {}, run: () => tools.listSessionsView() },
    snapshot: { tier: 0, params: { session: { type: 'string' } }, run: (p) => tools.refreshSnapshot(p.session) },
    'snapshot-data': { tier: 0, params: {}, run: () => tools.readSnapshot() },
    bundles: { tier: 0, params: {}, run: () => tools.listBundles() },
    'context-gauge': { tier: 0, params: {}, run: () => tools.contextGauge() },
    'archive-context': { tier: 0, params: { prefixes: { type: 'array' } }, run: (p) => tools.archiveContext(p.prefixes) },
    'plan-usage': { tier: 0, params: { fresh: { type: 'boolean', optional: true } }, run: (p) => tools.planUsage(p.fresh === true) },
    'codex-credits': { tier: 0, params: {}, run: () => tools.codexCredits() },
    // Read only: what firstmate's rollover switches say in each registered home, and whether that home's watcher runs.
    'rollover-state': { tier: 0, params: {}, run: () => rolloverView.state() },
    // Read only: asks the home's own firstmate who would roll for these ids (`fm-rollover.sh check`, run from that home's watcher code).
    'rollover-preview': { tier: 0, params: { home: { type: 'string' }, kind: { type: 'string' }, ids: { type: 'array' } }, run: (p) => rolloverPreview.preview(p) },
    // tier 1: create or remove one firstmate switch file in one registered home. The browser names a home id and ids, never a path.
    // `rollover-stop` never waits behind another change: stopping must always be possible.
    'rollover-arm': { tier: 1, params: { home: { type: 'string' }, kind: { type: 'string' }, ids: { type: 'array' }, confirm: { type: 'string' } }, run: (p, ctx) => rolloverSwitches.arm(p, ctx) },
    'rollover-stop': { tier: 1, lock: false, params: { homes: { type: 'array', optional: true }, scope: { type: 'string', optional: true } }, run: (p, ctx) => rolloverSwitches.stop(p, ctx) },
    // The primary switch (tier 1p, the operator's own session): step 1 writes no switch file and takes no lock, step 2 needs the typed phrase, the challenge and its token.
    'rollover-primary-prepare': { tier: 1, lock: false, params: { home: { type: 'string' } }, run: (p, ctx) => rolloverSwitches.primaryPrepare(p, ctx) },
    'rollover-primary-arm': { tier: 1, params: { home: { type: 'string' }, challenge: { type: 'string' }, phrase: { type: 'string' }, confirm: { type: 'string' } }, run: (p, ctx) => rolloverSwitches.primaryArm(p, ctx) },
    'rollover-undo': { tier: 1, params: { home: { type: 'string' }, file: { type: 'string' }, confirm: { type: 'string', optional: true } }, run: (p, ctx) => rolloverSwitches.undo(p, ctx) },
    'leader-space': { tier: 0, params: {}, run: () => tools.leaderSpace() },
    'handoff-command': { tier: 0, params: { labels: { type: 'array', optional: true }, panes: { type: 'array', optional: true } }, run: (p) => tools.handoffCommand(p.labels, p.panes) },
    // Copy-only: the `handoff-restart` command for ordinary Claude sessions, built from references the server re-checks against the live panes and the gauge. Nothing is sent to a pane.
    'handoff-restart-command': { tier: 0, params: { panes: { type: 'array' } }, run: (p) => tools.handoffRestartCommand(p.panes) },
    // Copy-only: the accounts in the owner's account map, and one `claude-account-switch.py ... --execute` command per ticked session that the tool's own read-only preview says can go on. Nothing is copied or sent to a pane.
    // This machine only: the account map and the session logs it reads are this machine's, so another machine is refused before anything is sent to it.
    'account-switch-accounts': { tier: 0, local: true, params: {}, run: () => tools.accountSwitchAccounts() },
    'account-switch-command': { tier: 0, local: true, params: { panes: { type: 'array' }, to: { type: 'string' } }, run: (p) => tools.accountSwitchCommand(p.panes, p.to) },
    // The one path on the page that types into panes (DESIGN.md "Switching accounts from the page"), this machine only. The preview asks the tool what
    // a run would do and keeps that answer; the run starts exactly it, detached from this server, and only when the press names the account and the
    // sessions the preview showed; the status reads what the run wrote.
    'account-switch-preview': { tier: 0, local: true, params: { panes: { type: 'array' }, to: { type: 'string' } }, run: (p) => switchRuns.preview(p) },
    'account-switch-run': { tier: 1, local: true, params: { plan: { type: 'string' }, to: { type: 'string' }, sessions: { type: 'array' } }, run: (p) => switchRuns.start(p) },
    'account-switch-status': { tier: 0, local: true, params: {}, run: () => switchRuns.status() },
    // View only (no confirm, no input into any pane): shows a session's tab in the attached Herdr window. It takes
    // the tier 1 route's cross-site protections but not its one-at-a-time lock, so opening a tab never waits on a seal.
    'focus-tab': { tier: 1, lock: false, params: { session: { type: 'string' }, pane_id: { type: 'string' }, id: { type: 'string' } }, run: (p) => tools.focusTab(p.session, p.pane_id, p.id) },
    'reconcile-preview': { tier: 0, params: { bundle: { type: 'string' } }, run: (p) => tools.reconcilePreview(p.bundle) },
    // tier 1: private local writes. Each needs a confirm token naming exactly what it changes.
    'verify-apply': { tier: 1, params: { session: { type: 'string' }, confirm: { type: 'string' } }, run: (p) => tools.applyVerified(p.session, p.confirm) },
    'save-manual-identity': {
      tier: 1,
      params: { session: { type: 'string' }, pane_id: { type: 'string' }, client: { type: 'string' }, session_id: { type: 'string' }, folder_override: { type: 'boolean', optional: true }, replace_existing: { type: 'boolean', optional: true }, confirm: { type: 'string' } },
      run: (p) => tools.saveManualIdentity(p),
    },
    'seal-bundle': {
      tier: 1,
      params: { sessions: { type: 'array' }, acknowledgements: { type: 'object', optional: true }, confirm: { type: 'string' } },
      run: (p) => tools.sealBundle(p.sessions, p.acknowledgements, p.confirm),
    },
    'cleanup-preview': { tier: 0, params: { session: { type: 'string' } }, run: (p) => tools.cleanupPreview(p.session) },
    'archive-all-preview': { tier: 0, params: { session: { type: 'string' } }, run: (p) => tools.archiveAllPreview(p.session) },
    verify: { tier: 0, params: { session: { type: 'string' } }, run: (p) => tools.verifyReport(p.session) },
    preflight: {
      tier: 0,
      params: { sessions: { type: 'array' }, acknowledgements: { type: 'object', optional: true } },
      run: (p) => tools.preflight(p.sessions, p.acknowledgements),
    },
    'share-report': {
      tier: 0,
      params: { sessions: { type: 'array' }, include_labels: { type: 'boolean', optional: true }, acknowledgements: { type: 'object', optional: true } },
      run: shareReport,
    },
  };

  function unconfirmedWrite(res, peer, details, why) {
    fail(res, 504, 'unconfirmed', `${why} The change may or may not have been made: check ${peer.label} before trying again.`, details);
  }

  // What a page is told when the machine it named cannot take the request. `since` and `reason` let it say "not reachable since 14:02".
  function refuseMachine(res, peer, error, write) {
    const view = peer.view();
    const details = { machine: peer.id, status: view.status, since: view.since, last_ok: view.last_ok, reason: view.reason };
    if (error.kind === 'needs_update') { fail(res, 503, 'machine_needs_update', error.message, details); return; }
    // An answer that came back unusable (not JSON, over the cap, a shape the boundary refuses) came after the request went out: for a write it is as unknown as a lost answer.
    if (error.kind === 'invalid' && write) { unconfirmedWrite(res, peer, details, `${peer.label} answered something this page cannot read after the request went out.`); return; }
    if (error.kind === 'invalid') { fail(res, 502, 'peer_invalid', error.message, details); return; }
    if (error.kind === 'unconfirmed' && write) { unconfirmedWrite(res, peer, details, `${peer.label} did not answer after the request went out.`); return; }
    if (error.kind === 'unconfirmed') { fail(res, 503, 'machine_down', `${peer.label} did not answer after the request went out. It may still be working on it: wait before asking again.`, details); return; }
    fail(res, 503, 'machine_down', `${peer.label} is not reachable. Nothing was sent to it.`, details);
  }

  // One action on another machine's organizer. `write` actions (tier 1) are never retried and never queued.
  async function forward(res, peer, name, action, params) {
    const write = action.tier >= 1;
    const locks = write && action.lock !== false;
    if (locks) {
      if (busyMachines.has(peer.id)) { fail(res, 409, 'busy', 'Another change is still running on ' + peer.label + '. Wait for it to finish.'); return; }
      busyMachines.add(peer.id);
    }
    try {
      let answer;
      try { answer = await peer.run(name, Object.keys(params).length ? params : undefined, { timeoutMs: forwardTimeoutMs(name, params) }); } catch (error) {
        if (!(error instanceof peersModule.PeerError)) throw error;
        // A machine that is down still shows the last snapshot it had, marked with its time; every other action is refused with the reason.
        const kept = name === 'snapshot-data' && (error.kind === 'down' || error.kind === 'unconfirmed') ? peer.snapshot() : null;
        if (kept) {
          const view = peer.view();
          send(res, 200, { status: 'ok', action: name, machine: peer.id, data: { ...kept.data, machine: { id: peer.id, label: peer.label, ssh: peer.ssh, stale: true, as_of: kept.as_of, since: view.since, reason: view.reason } } });
          return;
        }
        refuseMachine(res, peer, error, write);
        return;
      }
      const { http: code, body } = answer;
      if (code === 200 && body.status === 'ok') {
        let shaped;
        try { shaped = boundary.shapeData(name, body.data); } catch (error) {
          if (!(error instanceof boundary.BoundaryError)) throw error;
          if (write) { unconfirmedWrite(res, peer, { machine: peer.id }, `${peer.label} answered in a shape this page does not accept (${error.message.slice(0, 160)}).`); return; }
          fail(res, 502, 'peer_invalid', `${peer.label} answered in a shape this page does not accept: ${error.message}`, { machine: peer.id });
          return;
        }
        let data = shaped.data;
        if (name === 'snapshot-data') {
          peer.keepSnapshot(data);
          data = { ...data, machine: { id: peer.id, label: peer.label, ssh: peer.ssh, stale: false, as_of: new Date().toISOString(), since: null, reason: '' } };
        }
        send(res, 200, { status: 'ok', action: name, machine: peer.id, data, ...(shaped.dropped ? { dropped: shaped.dropped } : {}) });
        return;
      }
      const refused = boundary.shapeError(code, body);
      fail(res, refused.status, refused.code, refused.message, refused.details);
    } finally {
      if (locks) busyMachines.delete(peer.id);
    }
  }

  async function runAction(req, res) {
    const body = await readJsonBody(req);
    if (typeof body.action !== 'string' || !Object.prototype.hasOwnProperty.call(ACTIONS, body.action)) {
      fail(res, 400, 'unknown_action', 'Unknown action.');
      return;
    }
    const action = ACTIONS[body.action];
    for (const key of Object.keys(body)) if (key !== 'action' && key !== 'params' && key !== 'machine') throw new AdapterError('Unknown field.');
    const params = validateParams(action.params, body.params);
    // Which machine the page means: none or this one's own id runs here; another id is a machine this server was told about, or it is refused.
    let peer = null;
    const onLane = Boolean(lane && guards.get(req) === lane.guard);
    if (body.machine !== undefined) {
      if (typeof body.machine !== 'string' || !peersModule.ID_RE.test(body.machine)) { fail(res, 400, 'bad_machine', 'Invalid machine.'); return; }
      if (body.machine !== selfMachine.id) {
        peer = peers ? peers.get(body.machine) : null;
        if (!peer) { fail(res, 404, 'unknown_machine', 'This page does not know that machine.'); return; }
        if (action.local) { fail(res, 400, 'local_only', 'This action answers for this machine only.'); return; }
      }
    }
    if (peer) { await forward(res, onLane ? phonePeer(peer) : peer, body.action, action, params); return; }
    const locks = action.tier >= 1 && action.lock !== false;
    if (locks) {
      if (tier1Busy) { fail(res, 409, 'busy', 'Another change is still running. Wait for it to finish.'); return; }
      tier1Busy = true;
    }
    try {
      // A request another machine's organizer forwarded says so in its audit lines ("via mac", or "via mac (phone)" when a phone asked that machine); both headers are the sender's own claim and only ever label a record.
      const from = String(req.headers['x-conn-forwarded-from'] || '');
      const via = peersModule.ID_RE.test(from) ? ' via ' + from + (req.headers['x-conn-forwarded-lane'] === 'phone' ? ' (phone)' : '') : '';
      const origin = String(req.headers.origin || '').slice(0, 200) + via;
      const data = await action.run(params, { origin, lane: onLane });
      send(res, 200, { status: 'ok', action: body.action, data });
    } finally {
      if (locks) tier1Busy = false;
    }
  }

  async function dispatch(req, res, pathname) {
    if (pathname === PREFIX + 'token' && req.method === 'GET') {
      const verdict = guardFor(req).check(req, { requireToken: false });
      if (!verdict.ok) { fail(res, verdict.status, 'refused', verdict.message); return; }
      send(res, 200, { status: 'ok', token: guard.token, header: guard.tokenHeader });
      return;
    }
    if (pathname === PREFIX + 'run' && (req.method === 'POST' || req.method === 'OPTIONS' || req.method === 'GET')) {
      const verdict = guardFor(req).check(req);
      if (!verdict.ok) { fail(res, verdict.status, 'refused', verdict.message); return; }
      if (req.method !== 'POST') { fail(res, 405, 'method', 'POST required.'); return; }
      await runAction(req, res);
      return;
    }
    // Unknown route under the prefix: still pass the guard first so probes learn nothing.
    const verdict = guardFor(req).check(req, { requireToken: false });
    if (!verdict.ok) { fail(res, verdict.status, 'refused', verdict.message); return; }
    fail(res, 404, 'not_found', 'Not found.');
  }

  // Returns true when the request belongs to this module (and is handled here). listener is 'tailnet' for a
  // request phone.js has already checked and signed in: it runs under the tailnet listener's guard.
  function handle(req, res, listener = 'loopback') {
    let pathname;
    try { pathname = new URL(req.url, 'http://localhost').pathname; } catch { return false; }
    if (!pathname.startsWith(PREFIX)) return false;
    if (listener === 'tailnet') {
      if (!lane) { fail(res, 403, 'refused', 'Not served here.'); return true; }
      guards.set(req, lane.guard);
    }
    dispatch(req, res, pathname).catch((error) => {
      if (res.headersSent) { res.end(); return; }
      if (error instanceof AdapterError || (error && error.status && error.code)) fail(res, error.status || 400, error.code || 'error', error.message, error.reasons);
      else fail(res, 500, 'internal', 'Unexpected error.');
    });
    return true;
  }

  return { handle, guard, adapter: tools, ACTIONS, tailnet: lane, peers };
}

module.exports = { create, validateParams, PREFIX, PAGE_PATH, ORGANIZER_SITE };
