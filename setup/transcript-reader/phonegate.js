'use strict';

// Who may connect to the phone listener of a shared machine (slice S6 of the multi-machine plan, the planning notes).
// A pure decision, so it can be tested anywhere: this module reads no file, starts no process and opens no socket. The one thing it needs from outside, the answer of
// `tailscale whois --json <address>`, is a function the caller injects (`whois`), so the real call is wired in one line elsewhere and tests pass a fake.
//
// Nothing here is switched on by itself: the listeners exist only when the owner has switched the phone on (setup/node/phoneswitch.js), and phonewire.js puts this gate in front of each.
// This file only answers "may this caller in?"; what a caller who is in may do is the listener's own rules (the passcode, the Host and Origin checks).
//
// The rules of decide():
//   - The caller's address must be a dotted IPv4 address in 100.64.0.0/10, the range of a Tailscale address (the same rule as isTailnetAddress in tailnet.js: the only kind a tailnet
//     listener binds). Anything else is refused without asking Tailscale: IPv6 and ::ffff: spellings are not accepted, loopback is not a private place on a shared machine so it gets
//     no special pass, and a made-up text never reaches the whois call.
//   - The owner's login must be configured. With no owner (empty, or not a plain login) every caller is refused.
//   - This machine's own addresses are refused, without asking Tailscale. A connection a machine opens to its own Tailscale address comes from that address, and whois of it names
//     whoever the machine is signed in as: with the owner's login there, every account on a shared machine would pass. The caller passes the machine's addresses as `own`, and with no
//     list every caller is refused; protect() also refuses a connection whose two ends have the same address.
//   - whois must answer in time (timeoutMs, default 2 s). A slow answer, an error, a throw, text that is not JSON, an answer over 64 KiB, an answer of an unexpected shape and a
//     missing login are all refusals. There is no "allow when in doubt".
//   - A tagged device (Node.Tags, or the login "tagged-devices") belongs to no person and is refused.
//   - The login must equal the owner's, compared without regard to case. Another user's device, a shared-in device of another tailnet user included, is refused.
//   - A verdict that came from an answer (allow, another user, a tagged device) is kept for ttlMs (default 5 s, never more than 60 s), so a busy page does not run whois for each
//     request and a device that left the tailnet loses its way in within seconds. A failure is never kept, so a hiccup does not lock the owner out.
//
// protect(handler) is the piece the wiring puts in front of the sign-in: a refused caller gets one fixed answer (403, no body but "Not available") that names no passcode, no sign-in page and no reason; the reason goes to
// `log` only. The handler, the passcode page included, runs for an allowed caller alone.

const TAILNET_V4 = [100 * 2 ** 24 + 64 * 2 ** 16, 100 * 2 ** 24 + 128 * 2 ** 16];  // 100.64.0.0/10
const DEFAULT_TTL_MS = 5000;
const MAX_TTL_MS = 60 * 1000;
const DEFAULT_TIMEOUT_MS = 2000;
const MAX_ANSWER_CHARS = 64 * 1024;
const MAX_LOGIN_CHARS = 254;
const MAX_TAGS = 64;
const MAX_CACHED = 256;
const MAX_RUNNING = 8;      // whois lookups at once
const TAGGED_LOGIN = 'tagged-devices';
const REFUSAL_BODY = 'Not available\n';

// A dotted IPv4 address (four plain decimal parts, no leading zero) as its number, or null.
function v4Number(text) {
  const parts = text.split('.');
  if (parts.length !== 4 || !parts.every((part) => /^(0|[1-9]\d{0,2})$/.test(part) && Number(part) <= 255)) return null;
  return parts.reduce((sum, part) => sum * 256 + Number(part), 0);
}

// The address as whois should be asked, or null when it is not a dotted IPv4 address in 100.64.0.0/10.
function normalizeAddress(addr) {
  if (typeof addr !== 'string' || addr.length === 0 || addr.length > 15) return null;
  const number = v4Number(addr);
  return number !== null && number >= TAILNET_V4[0] && number < TAILNET_V4[1] ? addr : null;
}

// The owner's login as it is compared, or null when it is not a plain login (empty, spaces, control characters, too long).
function normalizeLogin(login) {
  if (typeof login !== 'string') return null;
  const text = login.trim().toLowerCase();
  return text.length > 0 && text.length <= MAX_LOGIN_CHARS && /^[^\s\u0000-\u001f\u007f]+$/.test(text) ? text : null;
}

// A cache for decide(). Share one between calls; it holds at most MAX_CACHED verdicts.
function makeCache() { return { entries: new Map(), running: new Map() }; }

const refuse = (reason) => ({ allow: false, reason });

// What the answer of `tailscale whois --json` says about the caller. raw is the parsed answer or its text. Answers { allow, reason, login } and never throws.
function judge(raw, { owner }) {
  let answer = raw;
  if (typeof answer === 'string') {
    if (answer.length > MAX_ANSWER_CHARS) return refuse('too-large');
    try { answer = JSON.parse(answer); } catch { return refuse('bad-answer'); }
  }
  if (!answer || typeof answer !== 'object' || Array.isArray(answer)) return refuse('bad-answer');
  const node = answer.Node;
  const profile = answer.UserProfile;
  if (!node || typeof node !== 'object' || !profile || typeof profile !== 'object') return refuse('bad-answer');
  const tags = node.Tags;
  if (tags !== undefined && tags !== null && (!Array.isArray(tags) || tags.length > MAX_TAGS)) return refuse('bad-answer');
  const login = normalizeLogin(profile.LoginName);
  if (login === null) return refuse('bad-answer');
  if ((Array.isArray(tags) && tags.length > 0) || login === TAGGED_LOGIN) return { allow: false, reason: 'tagged-device', login };
  return login === owner ? { allow: true, reason: 'owner', login } : { allow: false, reason: 'other-user', login };
}

// whois is called with the normalized address and answers (a promise of) the parsed JSON, or its text. answer is what it said, raced against the timeout; settled
// is when whois itself is over, which for a slow one is later.
function ask(whois, addr, timeoutMs) {
  let asked;
  try { asked = Promise.resolve(whois(addr)); } catch (error) { asked = Promise.reject(error); }
  const answer = new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ failed: 'whois-timeout' }), timeoutMs);
    asked.then((raw) => { clearTimeout(timer); resolve({ raw }); }, () => { clearTimeout(timer); resolve({ failed: 'whois-error' }); });
  });
  return { answer, settled: asked.then(() => {}, () => {}) };
}

// The answer for one owner and address: the lookup already running for them, or a new one. Each lookup is a process and any tailnet device can knock, so one caller
// has one at a time and at most MAX_RUNNING run at once (null: all busy).
function lookUp(cache, key, whois, address, wait) {
  const running = cache.running.get(key);
  if (running) return running;
  if (cache.running.size >= MAX_RUNNING) return null;
  const { answer, settled } = ask(whois, address, wait);
  cache.running.set(key, answer);
  settled.then(() => cache.running.delete(key));
  return answer;
}

function remember(cache, key, value, until, now) {
  const { entries } = cache;
  if (entries.size >= MAX_CACHED) {
    for (const [name, entry] of entries) if (entry.until <= now) entries.delete(name);
    while (entries.size >= MAX_CACHED) entries.delete(entries.keys().next().value);
  }
  entries.delete(key);
  entries.set(key, { until, value });
}

// May the caller at addr in? Answers { allow, reason, login? } and never throws or rejects.
//   whois    async function (address) -> parsed answer of `tailscale whois --json <address>`, or its text
//   owner    the owner's login (compared without regard to case)
//   own      this machine's own addresses (an array, or a function that answers one), asked at every call
//   now      function -> milliseconds (default Date.now)
//   cache    from makeCache(); share one between calls
async function decide({ addr, whois, owner, own, now = Date.now, cache = makeCache(), ttlMs = DEFAULT_TTL_MS, timeoutMs = DEFAULT_TIMEOUT_MS } = {}) {
  try {
    const wanted = normalizeLogin(owner);
    if (wanted === null) return refuse('owner-not-set');
    const address = normalizeAddress(addr);
    if (address === null) return refuse('bad-address');
    let mine;
    try { mine = typeof own === 'function' ? own() : own; } catch { mine = null; }
    if (!Array.isArray(mine)) return refuse('own-unknown');
    if (mine.includes(address)) return refuse('own-address');
    if (typeof whois !== 'function') return refuse('no-whois');
    const keep = Math.min(Math.max(Number.isFinite(ttlMs) ? ttlMs : DEFAULT_TTL_MS, 0), MAX_TTL_MS);
    const wait = Number.isFinite(timeoutMs) && timeoutMs > 0 ? timeoutMs : DEFAULT_TIMEOUT_MS;
    // The key holds the owner as well as the address, so a changed owner setting never meets an old verdict.
    const key = `${wanted}|${address}`;
    const time = now();
    const cached = cache.entries.get(key);
    if (cached && cached.until > time) return { ...cached.value, cached: true };
    const lookup = lookUp(cache, key, whois, address, wait);
    if (!lookup) return refuse('busy');
    const result = await lookup;
    const verdict = result.failed ? refuse(result.failed) : judge(result.raw, { owner: wanted });
    // Only an answer is kept: a refusal for a failure, a timeout or a garbled answer is asked again next time.
    if (!result.failed && verdict.reason !== 'bad-answer' && verdict.reason !== 'too-large' && keep > 0) remember(cache, key, verdict, now() + keep, now());
    return { ...verdict };
  } catch {
    return refuse('whois-error');
  }
}

// A gate with its own cache and settings. options as decide(), plus log (function (line)) for the reasons of refusals. owner may also be a function, asked at every call,
// so that switching the phone off shuts a running listener at once.
function createGate(options = {}) {
  const cache = options.cache || makeCache();
  const log = typeof options.log === 'function' ? options.log : () => {};
  const ownerNow = () => { try { return typeof options.owner === 'function' ? options.owner() : options.owner; } catch { return null; } };
  const check = (addr) => decide({ ...options, owner: ownerNow(), addr, cache });
  // Wraps a request handler: (req, res) -> the handler for an allowed caller, the fixed refusal for any other. The caller is the socket's remote address.
  const protect = (handler) => async (req, res, ...rest) => {
    const addr = req && req.socket ? req.socket.remoteAddress : undefined;
    const verdict = addr && addr === req.socket.localAddress ? refuse('own-address') : await check(addr);
    if (verdict.allow) return handler(req, res, ...rest);
    try { log(`phone gate refused: ${verdict.reason}${normalizeAddress(addr) ? ` from ${addr}` : ''}`); } catch { /* a log that throws must not open the gate */ }
    res.statusCode = 403;
    res.setHeader('Content-Type', 'text/plain; charset=utf-8');
    res.setHeader('Cache-Control', 'no-store');
    res.end(REFUSAL_BODY);
    return undefined;
  };
  return { decide: check, protect, cache };
}

module.exports = { decide, createGate, makeCache, normalizeLogin, REFUSAL_BODY, MAX_TTL_MS, MAX_ANSWER_CHARS };
