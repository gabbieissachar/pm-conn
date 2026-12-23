'use strict';

// Runs the organizer page's whole inline script, unchanged, in a stand-in browser: a recording document (every element keeps the
// HTML the page wrote into it), a fetch that answers the page's own API calls from fixtures, and a clipboard that records what was
// copied. No DOM library and no network. The tests read what the page draws, so they see the commands a user would copy.

const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const PAGE = path.join(__dirname, '..', '..', '..', 'apps', 'wip-herdr-workspace-organizer.html');
const html = fs.readFileSync(PAGE, 'utf8');
const script = html.slice(html.indexOf('<script>') + '<script>'.length, html.lastIndexOf('</script>'));

function makeDocument() {
  const elements = new Map();
  const create = (key) => ({
    key,
    htmlText: '',
    textContent: '',
    hidden: false,
    disabled: false,
    value: '',
    checked: false,
    dataset: {},
    style: {},
    children: [],
    get innerHTML() { return this.htmlText; },
    set innerHTML(value) { this.htmlText = String(value); },
    get childElementCount() { return this.htmlText ? 1 : 0; },
    classList: { add() {}, remove() {}, toggle() {}, contains() { return false; } },
    addEventListener() {}, removeEventListener() {}, setAttribute() {}, getAttribute() { return null; }, focus() {}, blur() {}, scrollIntoView() {},
    closest() { return null; }, contains() { return false; }, matches() { return false; },
    querySelector(selector) { return get(`${key} ${selector}`); },
    querySelectorAll() { return []; },
  });
  const get = (key) => { if (!elements.has(key)) elements.set(key, create(key)); return elements.get(key); };
  const document = {
    querySelector: get, querySelectorAll: () => [], getElementById: (id) => get(`#${id}`), addEventListener() {}, createElement: () => create('created'),
    hidden: false, activeElement: null, body: get('body'), documentElement: get('html'),
  };
  return { document, elements };
}

// routes: { action: data | (params, machine) => data }. The page asks for a token first, then POSTs { action, params } to the run endpoint.
async function bootPage({ routes, storage }) {
  const { document, elements } = makeDocument();
  const copied = [];
  const calls = [];
  const sandbox = {
    document,
    console,
    window: { addEventListener() {}, matchMedia: () => ({ matches: false, addEventListener() {} }), location: { href: 'http://127.0.0.1/', search: '', hash: '' }, innerWidth: 1200 },
    navigator: { clipboard: { writeText: async (text) => { copied.push(text); } } },
    localStorage: storage || { getItem: () => null, setItem() {}, removeItem() {} },
    CSS: { escape: (value) => String(value) },
    setInterval: () => 0, clearInterval() {}, setTimeout: () => 0, clearTimeout() {}, requestAnimationFrame: () => 0,
    URL, URLSearchParams, Intl,
    fetch: async (url, options = {}) => {
      if (String(url).endsWith('/token')) return { ok: true, status: 200, json: async () => ({ token: 'test-token', header: 'X-Herdr-Organizer-Token' }) };
      const { action, params, machine } = options.body ? JSON.parse(options.body) : {};
      calls.push({ action, params, ...(machine ? { machine } : {}) });
      const route = routes[action];
      // A route can be a refusal: { __error: { status, code, message } } (a server that does not know the action answers 400 unknown_action).
      if (route && route.__error) return { ok: false, status: route.__error.status || 400, json: async () => ({ status: 'error', code: route.__error.code, message: route.__error.message }) };
      if (route === undefined) return { ok: false, status: 404, json: async () => ({ status: 'error', message: `no fixture for ${action}` }) };
      const data = typeof route === 'function' ? await route(params, machine) : route;
      // A route may answer with an error the way the server does: { __error: { status, body } }.
      if (data && data.__error) return { ok: false, status: data.__error.status, json: async () => data.__error.body };
      return { ok: true, status: 200, json: async () => ({ status: 'ok', data }) };
    },
  };
  const context = vm.createContext(sandbox);
  // The appended line runs inside the page's own script scope, so it can hand the tests the page's own state and functions.
  vm.runInContext(`${script}\n;globalThis.__page = { state, render, renderRestart, restart, api, runCleanupPreview, runArchiveAllPreview, previewReconcile, loadBundles, loadSessions, machines, remote, remoteBlocked, onMachine, commandAttr, unknownReason, selectMachine, loadMachines, renderMachineBar, organizerCall, copy, context, rollover, runRollover, showToast, applyBlocked, plan, codex, renderContext, refreshAll, contextBusy, contextRows, copySwitch, switchPlan, previewSwitch, startSwitch, fetchSwitch, dismissSwitch, copyResume };`, context, { filename: 'organizer-page-script.js' });
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  await settle();
  await settle();
  const page = sandbox.__page;
  // The command text of every copy control the page has drawn so far, in every section (hidden ones too).
  const unescape = (text) => text.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  const drawn = () => {
    const found = [];
    for (const element of elements.values()) {
      for (const match of element.htmlText.matchAll(/data-(?:command|aa-copy)="([^"]*)"/g)) if (match[1]) found.push(unescape(match[1]));
      for (const match of element.htmlText.matchAll(/<pre class="command-box">([\s\S]*?)<\/pre>/g)) found.push(unescape(match[1]));
    }
    return found;
  };
  const text = () => [...elements.values()].map((element) => element.htmlText).join('\n');
  return { page, document, elements, copied, calls, drawn, text, settle, show: (view) => { page.state.view = view; page.render(); } };
}

module.exports = { bootPage, html, script };
