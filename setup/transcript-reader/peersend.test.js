'use strict';

// node --test setup/transcript-reader/peersend.test.js
// Slice S3, Send: a message typed in the page of the Mac's node lands in the pane of a session of another machine exactly once, also after a cut link and a retry (README "Send and files
// across machines"). Whole nodes of the real api.js on unix sockets, two stand-ins for Herdr that record what is typed (never a real Herdr, pane or session), the link between them cuttable
// (peernode.js). No TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, B, C, turn, object, until } = require('./peerkit');

const SEND = '/api/transcript-reader/send';
const UPLOAD = '/api/transcript-reader/upload';
const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]), Buffer.from('IHDR'), Buffer.from([0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0]), Buffer.alloc(16)]);
let counter = 0;
const sendId = () => `send-${String(++counter).padStart(16, '0')}`;

// A far node ("sigma", a shared machine) with one session A running in its fake pane, a near node ("mac", private) linked to it through a relay that can be cut, and the Mac's own session C.
// `far` adds to the far node's options (`log`, `pause`: a session log to read a delivery from).
async function pair(t, far = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, [turn('hello from sigma', 'reply on sigma')]), order: 1796637600 }], ...far });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, own: [{ id: C, object: object(C, [turn('hello from the mac', 'reply on the mac')]), order: 1796637500 }],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  const body = (text, extra = {}) => ({ session_id: A, text, machine: 'sigma', send_id: sendId(), ...extra });
  return { sigma, mac, relay, body };
}

test('a message typed in the Mac\'s page lands in the sigma pane exactly once, and the Mac\'s own pane hears nothing', async (t) => {
  const { sigma, mac, body } = await pair(t);
  const got = await mac.post(SEND, body('hello sigma'));
  assert.equal(got.status, 200, got.raw);
  assert.equal(got.json.label, 'alpha');
  assert.equal(got.json.machine, 'sigma');
  assert.deepEqual(sigma.herdr.prompts, ['hello sigma']);
  assert.equal(sigma.herdr.keys, 25, 'the pane\'s input box was emptied first, as for any Send');
  assert.deepEqual(mac.herdr.prompts, [], 'nothing was typed into a pane of the Mac');
  assert.equal(mac.herdr.calls.some((c) => /agent prompt/.test(c)), false);
});

test('a retry with the same send id after a send that landed types nothing and says it was already sent', async (t) => {
  const { sigma, mac, body } = await pair(t);
  const first = body('once only');
  assert.equal((await mac.post(SEND, first)).status, 200);
  const again = await mac.post(SEND, first);
  assert.equal(again.status, 200, again.raw);
  assert.equal(again.json.already, true);
  assert.ok(again.json.at > 0, 'the time of the first');
  assert.deepEqual(sigma.herdr.prompts, ['once only'], 'typed once');
  // the same id for another message is refused, not typed
  const other = await mac.post(SEND, { ...first, text: 'another message' });
  assert.equal(other.status, 409);
  assert.equal(other.json.code, 'send_id_reused');
  assert.deepEqual(sigma.herdr.prompts, ['once only']);
});

test('a link cut after the request reached sigma leaves the outcome unknown: "not confirmed", and the retry types nothing again', async (t) => {
  const { sigma, mac, relay, body } = await pair(t);
  const message = body('cut after it was written');
  relay.cutAfterRequest();
  const first = await mac.post(SEND, message);
  assert.equal(first.status, 504, first.raw);
  assert.equal(first.json.code, 'peer_unconfirmed');
  assert.match(first.json.message, /^Not confirmed: sigma-1 did not answer\. It may have been sent\./);
  await until(() => sigma.herdr.prompts.length === 1, { what: 'sigma to finish typing what it was sent' });
  // while the link is down nothing is sent, and nothing is queued
  const down = await mac.post(SEND, message);
  assert.equal(down.status, 503, down.raw);
  assert.equal(down.json.code, 'peer_down');
  assert.match(down.json.message, /sigma-1 is not reachable, so nothing was sent\. Nothing is queued/);
  // the link comes back; the retry carries the same id
  relay.mend();
  await until(() => mac.supervisor.machines()[0].status === 'up', { ms: 10000, what: 'the link to come back' });
  const retry = await mac.post(SEND, message);
  assert.equal(retry.status, 200, retry.raw);
  assert.equal(retry.json.already, true);
  assert.deepEqual(sigma.herdr.prompts, ['cut after it was written'], 'exactly once');
});

test('a link cut before the request reached sigma: the retry is a first try, and the message is typed once', async (t) => {
  const { sigma, mac, relay, body } = await pair(t);
  const message = body('cut before it arrived');
  relay.cut();
  const first = await mac.post(SEND, message);
  assert.ok([503, 504].includes(first.status), first.raw);
  assert.deepEqual(sigma.herdr.prompts, []);
  relay.mend();
  await until(() => mac.supervisor.machines()[0].status === 'up', { ms: 10000, what: 'the link to come back' });
  const retry = await mac.post(SEND, message);
  assert.equal(retry.status, 200, retry.raw);
  assert.equal(retry.json.already, undefined, 'nothing had landed');
  assert.deepEqual(sigma.herdr.prompts, ['cut before it arrived']);
});

test('a retry that arrives while the first is still being typed joins it: one typing, an answer for both', async (t) => {
  const { sigma, mac, body } = await pair(t);
  const message = body('slow pane');
  let release;
  sigma.herdr.promptHold = new Promise((resolve) => { release = resolve; });
  const first = mac.post(SEND, message);
  await until(() => sigma.herdr.keys === 25, { what: 'sigma to start typing' });
  const second = mac.post(SEND, message);
  release();
  const [a, b] = await Promise.all([first, second]);
  assert.equal(a.status, 200); assert.equal(b.status, 200);
  assert.deepEqual(sigma.herdr.prompts, ['slow pane']);
});

test('when the pane did not take it for sure, a retry is a first try; when it may have, the retry types nothing and says so', async (t) => {
  const { sigma, mac, body } = await pair(t);
  // a refusal before the pane is touched: the id is free again
  sigma.herdr.status = 'blocked';
  const refused = body('at a prompt');
  const no = await mac.post(SEND, refused);
  assert.equal(no.status, 409); assert.equal(no.json.code, 'agent_blocked');
  sigma.herdr.status = 'idle';
  const yes = await mac.post(SEND, refused);
  assert.equal(yes.status, 200, yes.raw);
  assert.deepEqual(sigma.herdr.prompts, ['at a prompt']);
  // Herdr did not answer the prompt in time: whether it was typed is not known
  sigma.herdr.promptFails = { timedOut: true };
  const uncertain = body('herdr timed out');
  const maybe = await mac.post(SEND, uncertain);
  assert.equal(maybe.status, 502); assert.equal(maybe.json.code, 'herdr_failed');
  sigma.herdr.promptFails = null;
  const retry = await mac.post(SEND, uncertain);
  assert.equal(retry.status, 409, retry.raw);
  assert.equal(retry.json.code, 'maybe_sent');
  assert.match(retry.json.message, /not known whether it reached the pane/);
  assert.deepEqual(sigma.herdr.prompts, ['at a prompt'], 'the uncertain one was not typed again by a retry');
  // a new id is the owner's choice after looking at the pane
  assert.equal((await mac.post(SEND, { ...uncertain, send_id: sendId() })).status, 200);
  assert.deepEqual(sigma.herdr.prompts, ['at a prompt', 'herdr timed out']);
});

test('sigma down: Send says so and queues nothing; an unknown machine, a session sigma does not list, a missing send id are refused before anything is sent', async (t) => {
  const { sigma, mac, relay, body } = await pair(t);
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'the link to show as down' });
  const down = await mac.post(SEND, body('nobody home'));
  assert.equal(down.status, 503);
  assert.equal(down.json.code, 'peer_down');
  relay.mend();
  await until(() => mac.supervisor.machines()[0].status === 'up', { ms: 10000, what: 'up again' });
  assert.deepEqual(sigma.herdr.prompts, [], 'nothing waited to be delivered when it came back');
  assert.equal((await mac.post(SEND, body('x', { machine: 'nowhere' }))).json.code, 'unknown_machine');
  assert.equal((await mac.post(SEND, body('x', { session_id: B }))).json.code, 'not_listed', 'a session sigma does not list is not forwarded');
  assert.equal((await mac.post(SEND, { session_id: A, text: 'x', machine: 'sigma' })).json.code, 'bad_send_id');
  assert.equal((await mac.post(SEND, body('x', { send_id: 'short' }))).json.code, 'bad_send_id');
  assert.equal((await mac.post(SEND, body('x', { extra: 1 }))).status, 400);
  assert.deepEqual(sigma.herdr.prompts, []);
  // the Mac's own session is not reachable by naming the Mac as a machine of itself with sigma's id, either
  const own = await mac.post(SEND, { session_id: C, text: 'to my own pane', machine: 'mac', send_id: sendId() });
  assert.equal(own.status, 200, own.raw);
  assert.deepEqual(mac.herdr.prompts, ['to my own pane']);
  assert.deepEqual(sigma.herdr.prompts, []);
});

test('a message that sigma\'s own checks refuse is refused with sigma\'s words, and nothing is typed', async (t) => {
  const { sigma, mac, body } = await pair(t);
  const long = await mac.post(SEND, body('x'.repeat(4001)));
  assert.equal(long.status, 413, long.raw);
  const dash = await mac.post(SEND, body('-rf'));
  assert.equal(dash.status, 400);
  assert.match(dash.json.message, /cannot start with a dash/);
  assert.deepEqual(sigma.herdr.prompts, []);
});

test('a photo for a sigma pane is saved on sigma, the Send names it, and the Mac keeps no copy', async (t) => {
  const { sigma, mac, body } = await pair(t);
  const up = await mac.post(UPLOAD, { name: 'dot.png', data: PNG.toString('base64'), machine: 'sigma' });
  assert.equal(up.status, 200, up.raw);
  assert.match(up.json.id, /^[0-9a-f]{32}\.png$/);
  assert.equal(up.json.machine, 'sigma');
  assert.ok(fs.existsSync(path.join(sigma.outDir, 'uploads', up.json.id)), 'saved on sigma');
  assert.equal(fs.existsSync(path.join(mac.outDir, 'uploads')), false, 'nothing of it on the Mac');
  const message = body('look at this', { images: [up.json.id] });
  const sent = await mac.post(SEND, message);
  assert.equal(sent.status, 200, sent.raw);
  assert.equal(sigma.herdr.prompts.length, 1);
  assert.match(sigma.herdr.prompts[0], new RegExp(`^look at this Attached image: ${fs.realpathSync(sigma.outDir).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}/uploads/${up.json.id}$`.replace(' Attached', '\\s+Attached')));
  // the same id again is told the text as it was typed: the page takes its faded copy away when the log holds that
  const again = await mac.post(SEND, message);
  assert.equal(again.json.already, true, again.raw);
  assert.equal(again.json.text, sent.json.text);
  assert.equal(sigma.herdr.prompts.length, 1);
  assert.equal(fs.readFileSync(path.join(sigma.outDir, 'send-ids.json'), 'utf8').includes('look at this'), false, 'and the ledger still keeps no words');
  // an id the Mac holds is not a photo of sigma's
  const missing = await mac.post(SEND, body('x', { images: ['0'.repeat(32) + '.png'] }));
  assert.equal(missing.json.code, 'image_gone');
  // a photo that is not an image is refused by sigma's own check
  const bad = await mac.post(UPLOAD, { name: 'x.png', data: Buffer.from('not an image at all').toString('base64'), machine: 'sigma' });
  assert.equal(bad.status, 415);
});

test('what Send was before is unchanged on the Mac itself: no machine, no send id needed', async (t) => {
  const { mac } = await pair(t);
  const own = await mac.post(SEND, { session_id: C, text: 'plain local send' });
  assert.equal(own.status, 200, own.raw);
  assert.deepEqual(mac.herdr.prompts, ['plain local send']);
  const withId = await mac.post(SEND, { session_id: C, text: 'with an id the page left on', send_id: sendId() });
  assert.equal(withId.status, 200, withId.raw);
  assert.equal(mac.herdr.prompts.length, 2);
});

// The far node reads its pane's screen before typing and its session's log after, as for a Send of its own page (sendconfirm.js), and the Mac's page is told what they showed.
const logged = { log: true, pause: async () => {} };
const took = (text) => ({ type: 'user', timestamp: '2026-12-10T05:00:00.000Z', message: { role: 'user', content: text } });
const IDLE_SCREEN = '\n  \u276f \n\n  ? for shortcuts\n';

test('the far pane\'s log says what became of a forwarded message, and a retry is told the same', async (t) => {
  const { sigma, mac, body } = await pair(t, logged);
  sigma.herdr.screen = IDLE_SCREEN;
  const outcomes = [
    ['delivered', 'this one arrives', took],
    ['queued', 'the agent is busy', (text) => ({ type: 'queue-operation', operation: 'enqueue', timestamp: '2026-12-10T05:00:00.000Z', sessionId: A, content: text })],
    ['answered_dialog', 'green please', (text) => ({ type: 'user', timestamp: '2026-12-10T05:00:00.000Z', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'User has answered your questions' }] },
      toolUseResult: { questions: [{ question: 'Pick a colour' }], answers: { 'Pick a colour': text } } })],
  ];
  for (const [state, text, record] of outcomes) {
    sigma.herdr.onPrompt = (typed) => sigma.append(record(typed));
    const message = body(text);
    const first = await mac.post(SEND, message);
    assert.equal(first.status, 200, first.raw);
    assert.deepEqual(first.json.delivery, { state }, state);
    const again = await mac.post(SEND, message);
    assert.equal(again.json.already, true, again.raw);
    assert.deepEqual(again.json.delivery, { state }, 'kept with the id, so the page words a retry as it would the first answer');
  }
  assert.deepEqual(sigma.herdr.prompts, ['this one arrives', 'the agent is busy', 'green please'], 'each typed once');
});

test('a message the far agent never took is not_delivered, and a retry neither types it again nor calls it sent', async (t) => {
  const { sigma, mac, body } = await pair(t, logged);
  sigma.herdr.screen = IDLE_SCREEN;
  const message = body('is anyone there');
  const first = await mac.post(SEND, message);
  assert.equal(first.status, 200, first.raw);
  assert.deepEqual(first.json.delivery, { state: 'not_delivered' }, 'the far pane\'s screen stays in the far node\'s log');
  const retry = await mac.post(SEND, message);
  assert.equal(retry.status, 409, retry.raw);
  assert.equal(retry.json.code, 'maybe_sent');
  assert.deepEqual(sigma.herdr.prompts, ['is anyone there']);
  // sending it again after looking at the pane is a new id
  sigma.herdr.onPrompt = (typed) => sigma.append(took(typed));
  const fresh = await mac.post(SEND, { ...message, send_id: sendId() });
  assert.deepEqual(fresh.json.delivery, { state: 'delivered' }, fresh.raw);
  assert.deepEqual(sigma.herdr.prompts, ['is anyone there', 'is anyone there']);
});

test('a choice prompt on the far pane\'s screen refuses the Send before any key goes, and the same id is a first try after it', async (t) => {
  const { sigma, mac, body } = await pair(t, logged);
  sigma.herdr.screen = '\n  \u2610 Colour\n\n  Which colour?\n\n  \u276f 1. Green\n    2. Blue\n\n  Enter to select \u00b7 \u2191/\u2193 to navigate \u00b7 Esc to cancel\n';
  const message = body('yes, go ahead');
  const refused = await mac.post(SEND, message);
  assert.equal(refused.status, 409, refused.raw);
  assert.equal(refused.json.code, 'agent_blocked');
  assert.equal(sigma.herdr.keys, 0, 'no clearing key');
  assert.deepEqual(sigma.herdr.prompts, []);
  sigma.herdr.screen = IDLE_SCREEN;
  sigma.herdr.onPrompt = (typed) => sigma.append(took(typed));
  const sent = await mac.post(SEND, message);
  assert.equal(sent.status, 200, sent.raw);
  assert.deepEqual(sent.json.delivery, { state: 'delivered' });
  assert.deepEqual(sigma.herdr.prompts, ['yes, go ahead']);
});

// A HEIC for another machine is converted by the sending node: a shared Linux node has no sips. The converter here is a stand-in that writes what a test says (never the real sips).
const HEIC = Buffer.concat([Buffer.from([0, 0, 0, 24]), Buffer.from('ftypheic'), Buffer.alloc(4), Buffer.from('mif1heic')]);
const JPEG = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(20, 7)]);
const OVER = Buffer.concat([JPEG, Buffer.alloc(12 * 1024 * 1024)]);
const DONE = { code: 0, stdout: '', stderr: '', timedOut: false, truncated: false };
const converting = (...answers) => async (args) => { fs.writeFileSync(args.at(-1), answers.length > 1 ? answers.shift() : answers[0]); return DONE; };
const saved = (node) => { try { return fs.readdirSync(path.join(node.outDir, 'uploads')); } catch { return []; } };
const heicUpload = (mac) => mac.post(UPLOAD, { name: 'IMG_0001.HEIC', data: HEIC.toString('base64'), machine: 'sigma' });

test('a HEIC photo for a sigma pane is made a JPEG by the Mac\'s node, saved on sigma and sent with the message', async (t) => {
  const { sigma, mac, body } = await pair(t);
  mac.herdr.sips = converting(JPEG);
  const up = await heicUpload(mac);
  assert.equal(up.status, 200, up.raw);
  assert.match(up.json.id, /^[0-9a-f]{32}\.jpg$/);
  assert.equal(up.json.type, 'image/jpeg');
  assert.equal(up.json.converted, 'heic');
  assert.equal(up.json.machine, 'sigma');
  assert.deepEqual(saved(sigma), [up.json.id]);
  assert.deepEqual(fs.readFileSync(path.join(sigma.outDir, 'uploads', up.json.id)), JPEG);
  assert.deepEqual(saved(mac), [], 'the HEIC and the work files are gone from the Mac');
  assert.equal(mac.herdr.sipsCalls.length, 1);
  assert.equal(mac.herdr.sipsCalls[0].includes('-Z'), false, 'a photo within the size is not shrunk');
  assert.equal(sigma.herdr.sipsCalls.length, 0, 'sigma converts nothing');
  const sent = await mac.post(SEND, body('look', { images: [up.json.id] }));
  assert.equal(sent.status, 200, sent.raw);
  assert.equal(sigma.herdr.prompts.length, 1);
  assert.ok(sigma.herdr.prompts[0].includes(up.json.id), sigma.herdr.prompts[0]);
});

test('forwarding a HEIC sweeps the Mac\'s photo folder, as saving one does: an old work file goes', async (t) => {
  const { mac } = await pair(t);
  mac.herdr.sips = converting(JPEG);
  const left = path.join(mac.outDir, 'uploads', '.convert-left-behind.heic');
  fs.mkdirSync(path.dirname(left), { recursive: true });
  fs.writeFileSync(left, HEIC);
  fs.utimesSync(left, new Date(0), new Date(0));
  assert.equal((await heicUpload(mac)).status, 200);
  assert.deepEqual(saved(mac), []);
});

test('a full photo folder on the Mac refuses a photo saved there, not a HEIC forwarded to sigma, and still drops what is old', async (t) => {
  const { sigma, mac } = await pair(t);
  mac.herdr.sips = converting(JPEG);
  const dir = path.join(mac.outDir, 'uploads');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'holiday.jpg'), '');
  fs.truncateSync(path.join(dir, 'holiday.jpg'), 1024 * 1024 * 1024 + 1);
  fs.writeFileSync(path.join(dir, 'last-year.jpg'), JPEG);
  fs.utimesSync(path.join(dir, 'last-year.jpg'), new Date(0), new Date(0));
  const up = await heicUpload(mac);
  assert.equal(up.status, 200, up.raw);
  assert.deepEqual(fs.readFileSync(path.join(sigma.outDir, 'uploads', up.json.id)), JPEG);
  assert.deepEqual(saved(mac), ['holiday.jpg']);
  for (const [name, bytes] of [['IMG_0001.HEIC', HEIC], ['dot.jpg', JPEG]]) {
    const refused = await mac.post(UPLOAD, { name, data: bytes.toString('base64') });
    assert.equal(refused.status, 507, refused.raw);
    assert.equal(refused.json.code, 'folder_full');
  }
  assert.deepEqual(saved(mac), ['holiday.jpg']);
});

test('a HEIC that is over the limit as a JPEG is converted again, smaller, and that one crosses', async (t) => {
  const { sigma, mac } = await pair(t);
  mac.herdr.sips = converting(OVER, JPEG);
  const up = await heicUpload(mac);
  assert.equal(up.status, 200, up.raw);
  assert.equal(mac.herdr.sipsCalls.length, 2);
  const again = mac.herdr.sipsCalls[1];
  assert.equal(again[again.indexOf('-Z') + 1], '4096');
  assert.deepEqual(fs.readFileSync(path.join(sigma.outDir, 'uploads', up.json.id)), JPEG);
});

test('a HEIC the Mac cannot convert, or cannot make small enough, is refused there and nothing crosses the link', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  const asked = relay.requests;
  const none = await heicUpload(mac);
  assert.equal(none.status, 415, none.raw);
  assert.equal(none.json.code, 'heic_failed');
  assert.match(none.json.message, /^IMG_0001\.HEIC is a HEIC photo and the .* could not convert it to JPEG \(it uses sips\), so it was not sent\.$/);
  mac.herdr.sips = converting(OVER);
  const big = await heicUpload(mac);
  assert.equal(big.status, 413, big.raw);
  assert.equal(big.json.code, 'too_big');
  assert.match(big.json.message, /^IMG_0001\.HEIC is over 12 MB as a JPEG, even made smaller, so it was not sent\.$/);
  assert.equal(relay.requests, asked, 'nothing crossed the link');
  assert.deepEqual(saved(sigma), []);
  assert.deepEqual(saved(mac), []);
});
