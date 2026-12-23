  // ---------------------------------------------------------------- live link (live.js, shared by both pages)
  // build_prototype.write_page pastes this file into each page's script before hashing it.
  // Only a page served by the reader's own server (setup/transcript-reader/serve.sh), on localhost
  // or on the Mac's Tailscale address (the phone, serve.sh --tailnet), can reach the server; a
  // file:// page stays read-only.
  const live = (() => {
    const API = "/api/transcript-reader/";
    // The server writes its per-start token into the page as it serves it (api.js);
    // no endpoint hands it out, so other pages on this origin cannot get it.
    const token = (document.querySelector('meta[name="reader-token"]') || {}).content || "";
    // Loopback is the reader's own server. Beyond it, only the addresses the server listens on for the phone count: a Tailscale
    // address (100.64.0.0/10) or the machine's Tailscale name (<machine>.<tailnet>.ts.net, the https address that can keep the
    // offline copy), and only for a page that carries the token: a file copy has none, and a page some other server hands out
    // has no token the reader would accept.
    const loopbackHost = /^(localhost|127\.0\.0\.1|\[::1\])$/.test(location.hostname);
    const tokened = /^[0-9a-f]{64}$/.test(token);
    // Each phone address has its own scheme: the Tailscale address is plain http, the machine's name is https.
    const served = (location.protocol === "http:" || location.protocol === "https:") && (loopbackHost
      || (location.protocol === "http:" && /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}$/.test(location.hostname) && tokened)
      || (location.protocol === "https:" && /^[a-z0-9-]+(\.[a-z0-9-]+)*\.ts\.net$/i.test(location.hostname) && tokened));
    // A restarted server has a new token, which only a fresh load of the page brings:
    // reload once, unless a text box is being typed in or the last try was under a minute ago.
    function reloadForToken() {
      if (document.activeElement && document.activeElement.tagName === "TEXTAREA") return false;
      let last = 0;
      try { last = Number(sessionStorage.getItem("reader-token-reload")) || 0; } catch (e) { last = 0; }
      if (Date.now() - last < 60000) return false;
      try { sessionStorage.setItem("reader-token-reload", String(Date.now())); } catch (e) { /* reload anyway */ }
      location.reload();
      return true;
    }
    // A Send from the phone, or an answer that lets Claude go on, is refused with 401 step_up_required when the passcode was last typed over 15 minutes ago (api.js, tailnet.js): the page asks for the passcode in a small dialog, posts
    // it to /transcript-reader/stepup (the sign-in's neighbour: the session and this page's token go with it) and sends once more. The second try's refusal is an answer like any other, never a loop.
    // The dialog is stepUpDialog below; a test gives its own with setPasscodePrompt. Two calls refused together share one dialog.
    let passcodePrompt = null;
    const setPasscodePrompt = fn => { passcodePrompt = typeof fn === "function" ? fn : null; };
    let asking = null;
    // `answering`: the refused call answers one of Claude's asks, so the dialog says so.
    function askPasscode(answering) {
      if (!asking) asking = Promise.resolve().then(() => (passcodePrompt || stepUpDialog)(answering)).finally(() => { asking = null; });
      return asking;
    }
    const STEP_UP_CSS = `
      .stepup-scrim { position: fixed; inset: 0; z-index: 100; display: flex; align-items: flex-start; justify-content: center; padding: 14vh 16px 16px; background: rgb(0 0 0 / .5); }
      .stepup-box { width: 100%; max-width: 340px; margin: 0; padding: 20px; background: var(--paper, #fff); color: var(--ink, #1d2433); border: 1px solid var(--line, #dfe3ea); border-radius: 14px; box-shadow: 0 12px 40px rgb(0 0 0 / .35); font: 16px/1.45 var(--sans, -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif); }
      .stepup-box h2 { margin: 0 0 6px; font-size: 18px; line-height: 1.3; }
      .stepup-box p { margin: 0 0 14px; color: var(--muted, #5d6779); font-size: 14px; }
      .stepup-box input { display: block; width: 100%; height: 48px; margin: 0; padding: 0 12px; border: 1px solid var(--line, #dfe3ea); border-radius: 10px; background: var(--wash, #f4f5f8); color: inherit; font: inherit; font-size: 16px; }
      .stepup-box input:focus-visible, .stepup-box button:focus-visible { outline: 2px solid var(--you, #1f5fd1); outline-offset: 2px; }
      .stepup-box .stepup-msg { min-height: 20px; margin: 8px 0 0; color: var(--open, #b4232d); font-size: 14px; }
      .stepup-box .stepup-row { display: flex; gap: 10px; margin-top: 10px; }
      .stepup-box button { flex: 1 1 0; min-height: 48px; padding: 0 12px; border-radius: 10px; border: 1px solid var(--line, #dfe3ea); background: var(--paper, #fff); color: inherit; font: inherit; font-weight: 600; cursor: pointer; }
      .stepup-box button[type="submit"] { border-color: var(--you, #1f5fd1); background: var(--you, #1f5fd1); color: var(--paper, #fff); }
      .stepup-box button:disabled { opacity: .6; cursor: default; }
    `;
    // The dialog: resolves true once the server took the passcode, false when it is cancelled (Cancel, Esc). Wrong passcodes, a lock, a signed-out session and a network error are said in the dialog, which stays.
    function stepUpDialog(answering) {
      return new Promise(resolve => {
        if (!document.getElementById("stepup-style")) {
          const style = document.createElement("style"); style.id = "stepup-style"; style.textContent = STEP_UP_CSS; document.head.append(style);
        }
        const before = document.activeElement;
        const scrim = document.createElement("div"); scrim.className = "stepup-scrim";
        const box = document.createElement("form"); box.className = "stepup-box"; box.setAttribute("role", "dialog"); box.setAttribute("aria-modal", "true"); box.setAttribute("aria-labelledby", "stepup-title");
        const verb = answering ? "Answer" : "Send";
        const title = document.createElement("h2"); title.id = "stepup-title"; title.textContent = "Enter the passcode to " + verb.toLowerCase();
        const why = document.createElement("p"); why.textContent = "You last entered it more than 15 minutes ago. " + (answering ? "Your answer stays on the card." : "Your message stays in the box.");
        const input = document.createElement("input");
        input.type = "password"; input.name = "passcode"; input.setAttribute("autocomplete", "current-password"); input.setAttribute("autocapitalize", "off"); input.setAttribute("autocorrect", "off"); input.setAttribute("spellcheck", "false"); input.setAttribute("aria-label", "Passcode"); input.setAttribute("placeholder", "Passcode"); input.required = true;
        const msg = document.createElement("p"); msg.className = "stepup-msg"; msg.setAttribute("role", "alert"); msg.setAttribute("aria-live", "polite");
        const row = document.createElement("div"); row.className = "stepup-row";
        const cancel = document.createElement("button"); cancel.type = "button"; cancel.textContent = "Cancel";
        const go = document.createElement("button"); go.type = "submit"; go.textContent = verb;
        row.append(cancel, go);
        box.append(title, why, input, msg, row);
        scrim.append(box);
        document.body.append(scrim);
        let busy = false, finished = false;
        const finish = result => {
          if (finished) return;
          finished = true;
          scrim.remove();
          if (before && typeof before.focus === "function") { try { before.focus(); } catch (e) { /* the page it came from may be gone */ } }
          resolve(result);
        };
        const say = (text, clear) => { busy = false; input.disabled = false; cancel.disabled = false; go.disabled = false; go.textContent = verb; msg.textContent = text; if (clear) input.value = ""; input.focus(); };
        const reason = (status, j) => {
          const code = j && j.code, wait = Number(j && j.retry_after) || 0;
          if (code === "wrong_passcode") return "Wrong passcode." + (wait ? " Too many wrong tries in a row: it is locked for " + wait + " seconds." : "");
          if (code === "throttled") return "Too many wrong passcodes. Try again in " + wait + " seconds.";
          if (code === "busy") return "The reader is busy checking other tries. Try again in a moment.";
          if (code === "sign_in_required") return "Signed out: reload the page to sign in again.";
          if (code === "no_passcode") return "No passcode is set for the reader.";
          return "The reader could not check the passcode (HTTP " + status + ").";
        };
        box.addEventListener("submit", async event => {
          event.preventDefault();
          if (busy || !input.value) return;
          busy = true; input.disabled = true; cancel.disabled = true; go.disabled = true; go.textContent = "Checking..."; msg.textContent = "";
          const controller = typeof AbortController === "function" ? new AbortController() : null;
          const timer = setTimeout(() => { if (controller) controller.abort(); }, 10000);
          try {
            const r = await fetch("/transcript-reader/stepup", { method: "POST", credentials: "same-origin", cache: "no-store", ...(controller ? { signal: controller.signal } : {}),
              headers: { "Content-Type": "application/json", "x-transcript-reader-token": token }, body: JSON.stringify({ passcode: input.value }) });
            let j = null; try { j = await r.json(); } catch (e) { j = null; }
            if (r.ok && j && j.status === "ok") { clearTimeout(timer); finish(true); return; }
            clearTimeout(timer);
            say(reason(r.status, j), Boolean(j && j.code === "wrong_passcode"));
          } catch (e) {
            clearTimeout(timer);
            say("Could not reach the reader. Check that this phone is on the tailnet and the reader's computer is awake, then try again.", false);
          }
        });
        cancel.addEventListener("click", () => finish(false));
        box.addEventListener("keydown", event => {
          if (event.key === "Escape") { event.preventDefault(); if (!busy) finish(false); return; }
          if (event.key !== "Tab") return;
          const items = [input, cancel, go].filter(item => !item.disabled);
          if (!items.length) return;
          const at = items.indexOf(document.activeElement);
          const next = event.shiftKey ? (at <= 0 ? items.length - 1 : at - 1) : (at < 0 || at === items.length - 1 ? 0 : at + 1);
          event.preventDefault(); items[next].focus();
        });
        input.focus();
      });
    }
    async function request(path, options = {}, again = false) {
      if (!/^[0-9a-f]{64}$/.test(token)) throw new Error("This page has no server token: reload it from the address reader.py prints.");
      const r = await fetch(API + path, { cache: "no-store", ...options, headers: { ...(options.headers || {}), "x-transcript-reader-token": token, "x-transcript-reader-machines": "1", "x-transcript-reader-dialogs": "1" } });
      let j = null; try { j = await r.json(); } catch (e) { j = null; }
      if (r.status === 403 && j && /token/i.test(j.message || "")) {
        throw Object.assign(new Error(reloadForToken() ? "Reconnecting to the restarted server…" : "The server restarted: reload the page to reconnect."), { status: r.status });
      }
      // The tailnet listener signs a phone out when the server restarts or the passcode changes: a fresh load
      // of the page brings the sign-in page, and signing in comes back to this address (drafts survive a reload).
      if (r.status === 401 && j && j.code === "sign_in_required") {
        throw Object.assign(new Error(reloadForToken() ? "Signed out: opening the sign-in page…" : "Signed out: reload the page to sign in again."), { status: r.status });
      }
      // The passcode again before a Send or an answer from the phone (see above): once, then the same request is sent again.
      if (r.status === 401 && j && j.code === "step_up_required" && !again) {
        const answering = path === "permission-answer";
        if (await askPasscode(answering)) return request(path, options, true);
        throw Object.assign(new Error(`${answering ? "Answering" : "Sending"} from the phone needs the passcode, and it was not entered.`), { status: r.status, code: j.code });
      }
      if (!r.ok) { const error = new Error((j && j.message) || `The server answered ${r.status}.`); error.status = r.status; error.code = j && j.code; throw error; }
      return j;
    }
    async function call(path, options = {}) {
      if (!served) throw new Error("Open the served page (reader.py prints its address) to send or follow.");
      return request(path, options);
    }
    // boot: this is the page's first call, which the server may answer from a Herdr reading a few seconds old (api.js, state).
    const state = (follow, boot) => call("state" + (follow || boot ? "?" + [follow ? "follow=1" : "", boot ? "boot=1" : ""].filter(Boolean).join("&") : ""));
    // The built page's current text, for a page that swaps in new turns without reloading.
    const page = name => call("page?name=" + encodeURIComponent(name)).then(j => j.html);
    // What changed since the build the page holds (its `generated` time), in place of the whole page: the turns after the ones it
    // has, the fleet events and documents that differ, and the order of the sessions. { delta: false } means fetch the page.
    const delta = (name, have) => call("delta?name=" + encodeURIComponent(name) + "&have=" + encodeURIComponent(have));
    // images: the ids upload gave for the photos that go with the message; the answer then carries the text as it was sent (their paths added).
    // The session a send is addressed to: the one given, unless the page says another session's pane takes it (setPaneOf: a conversation moved into
    // a background session, which runs in no pane, sends to the pane of the session it moved from).
    let paneOf = id => id;
    const setPaneOf = fn => { paneOf = typeof fn === "function" ? fn : id => id; };
    // `other` ({ machine, sendId }) is for a session of another machine: the server asks that machine's node to type it, and its ledger keeps the send id, so the same message sent again after a
    // cut link is typed once.
    const send = (sessionId, text, images, other) => call("send", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ session_id: paneOf(sessionId), text, ...(images && images.length ? { images } : {}), ...(other ? { machine: other.machine, send_id: other.sendId } : {}) }) });
    // One photo for a message: its bytes as base64 inside the JSON body every route takes. The laptop checks them and saves the file: { id, bytes, type }.
    const readBase64 = file => new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => { const url = String(reader.result); resolve(url.slice(url.indexOf(",") + 1)); };
      reader.onerror = () => reject(new Error("The photo could not be read from this device."));
      reader.readAsDataURL(file);
    });
    const upload = async (file, name = file.name, machine = null) => call("upload", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name, data: await readBase64(file), ...(machine ? { machine } : {}) }) });
    // The Sync button: the server reads Herdr again and rebuilds the pages now, then answers like state, with when it finished.
    const sync = follow => call("sync", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ follow: Boolean(follow) }) });
    // The tool output of one conversation, { outputs: { "<turn id>:<n>": text } }, which the page asks for when a step opens. `machine` names the machine the conversation is on,
    // whose node has its output; left out, this node's own.
    const steps = (conv, machine = null) => call("steps?conv=" + encodeURIComponent(conv) + (machine ? "&machine=" + encodeURIComponent(machine) : ""));
    const peerFind = (q, who, asker) => call("peer-find", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ q, who, asker }) });
    // An HTML file a reply names: the server checks it again and answers with the address to show it from, { url, name, size, mtime }.
    const htmlOpen = id => call("html-open", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ id }) });
    // The same for an image file a reply names.
    const imageOpen = id => call("image-open", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ id }) });
    // The text of a markdown file the page lists without it (a file in a leader's task folder that no conversation named): { text, name, size, mtime }.
    const mdOpen = id => call("md-open", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ id }) });
    // A code or text file chosen in a folder (dir-open): its whole text as it is on disk now, or the note that says why it is not shown (api.js text-open).
    const textOpen = id => call("text-open", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ id }) });
    // The folder the Documents view's Files > Folder shows, and a file chosen in it: { path, shown, name, parent, parent_name, entries: [{ name, kind, size, mtime }], truncated } and
    // { id, name, path, dir, kind, size, mtime, lang, label, why, limit } (the id html-open, image-open, md-open and text-open then take). The same on every listener.
    // `machine` names the machine whose folder it is (another machine's node lists it; "~" alone is that machine's home); left out, this node's own. A file chosen on another machine comes back with an id
    // that names it ("<machine>.<id>"), which every open route then sends to that machine.
    const dirList = (path, machine = null) => call("dir-list", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ path, ...(machine ? { machine } : {}) }) });
    const dirOpen = (path, machine = null) => call("dir-open", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ path, ...(machine ? { machine } : {}) }) });
    // The search box of Files > Folder: the folders and files whose name has the words, under the folder shown, best first: { path, shown, name, q, results: [{ name, kind, path, where }], truncated, partial }.
    // `signal` gives up a search the next keystroke made stale (the server stops walking when the request is dropped).
    const dirFind = (path, q, signal, machine = null) => call("dir-find", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ path, q, ...(machine ? { machine } : {}) }), ...(signal ? { signal } : {}) });
    // The folders pinned in Files > Folder, kept on the server so the computer and the phone share them: { rev, pins: [{ path, name, shown, pinned, state: ok|gone|blocked|slow }] }, and one change
    // ({ op: "add", path } or { op: "remove", path }), which answers the same list.
    const folderPinsList = () => call("folder-pins");
    const folderPinsChange = change => call("folder-pins", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // Claude's permission asks (permissions.js): the list, answered at once or, with a revision and a wait, when something changed after it; and one answer.
    const permissions = (rev, signal, wait = 25000) => call("permissions?rev=" + encodeURIComponent(rev) + (wait ? "&wait=" + wait : ""), signal ? { signal } : {});
    const permissionAnswer = body => call("permission-answer", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
    // The pinned messages the server keeps in its owner-only file (pins.js), and one change to them.
    const pinsList = () => call("pins");
    const pinsChange = change => call("pins", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // The starred sessions of the picker, kept the same way, and one change to them.
    const starsList = () => call("stars");
    const starsChange = change => call("stars", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // The sessions registered with `fm-session register`, for the message box's @ list (mention.js): { available, sessions: [{ name, harness, live, pending }], reason }.
    const registered = () => call("registered-sessions");
    // The replies marked "should be an answer sheet" or "this sheet is wrong", kept the same way (turn ids only), and one change to them.
    const flagsList = () => call("sheet-flags");
    const flagsChange = change => call("sheet-flags", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // The messages and replies hidden from this view (turn ids only), kept the same way, and one change to them.
    const hiddenList = () => call("hidden");
    const hiddenChange = change => call("hidden", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // The temporary reply queue, shared by every served reader page, and one change to it. Hosted pages keep their own browser queue.
    const replyQueueList = () => call("reply-queue");
    const replyQueueChange = change => call("reply-queue", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(change) });
    // List the session of a live Herdr tab the reader lacks and build the page with it now, answering once it is built.
    const addTab = sessionId => call("add-tab", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ session_id: sessionId }) });
    // Build the pages again now (the sheet finder as it is on disk), answering once they are built.
    const rerender = () => call("rerender", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
    // Reopen a session whose pane has closed, to read it again, or close one; both answer once the page is rebuilt.
    // `machine` names the machine a closed pane or a session is on, when it is not this one.
    const changeList = (command, sessionId, machine) => call(command, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(machine ? { session_id: sessionId, machine } : { session_id: sessionId }) });
    // tick runs every 2 seconds while the page is visible, and at once when it is shown again.
    function poll(tick) {
      if (!served) return;
      let busy = false;
      const run = async () => {
        if (busy || document.hidden) return;
        busy = true;
        try { await tick(); } catch (e) { /* the next tick tries again */ } finally { busy = false; }
      };
      setInterval(run, 2000);
      document.addEventListener("visibilitychange", run);
      run();
    }
    // A page waits on the server for a build newer than the one it holds, and takes it the moment the server publishes it instead
    // of at its next tick. have() gives the build stamps the page holds ({ reader } and/or { sheet }, the build's `generated` time);
    // onNewer(stamps) takes the newer one. The server answers at once when one is published, or after 25 seconds with the same
    // stamps, and the wait starts again: one small request in all that time, nothing downloaded. A page that is hidden does not
    // wait, and waits again when shown. A server without the route (404) leaves the page to its tick, which sees every build too.
    function waitForBuilds(have, onNewer) {
      if (!served) return;
      let controller = null, waiting = false, gone = false;
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const behind = (stamps, mine) => stamps.reader > mine.reader || stamps.sheet > mine.sheet;
      async function loop() {
        if (waiting || gone) return;
        waiting = true;
        let failures = 0;
        try {
          while (!document.hidden && !gone) {
            controller = new AbortController();
            const mine = have();
            const query = ["reader", "sheet"].filter(key => Number.isFinite(mine[key])).map(key => key + "=" + encodeURIComponent(mine[key])).join("&");
            try {
              const answer = await call("events?" + query + "&wait=25000", { signal: controller.signal });
              failures = 0;
              const stamps = answer.stamps || {};
              if (behind(stamps, mine)) {
                await onNewer(stamps);
                // A build the page did not take (a passage is being picked, a box is being typed in) is not asked about again at once.
                if (behind(stamps, have())) await pause(1000);
              }
            } catch (e) {
              if (e && e.name === "AbortError") break;
              if (e && e.status === 404) { gone = true; break; }
              failures += 1;
              await pause(Math.min(30000, 1000 * 2 ** failures));
            }
          }
        } finally { waiting = false; controller = null; }
      }
      document.addEventListener("visibilitychange", () => { if (document.hidden) { if (controller) controller.abort(); } else loop(); });
      loop();
    }
    // Quoted words come from an agent's reply. Should the line ever land in a shell, `$`,
    // backticks and backslashes are what could run or escape there, so quotes drop them.
    const clip = (text, max) => { const t = text.replace(/[`$\\]/g, "").replace(/\s+/g, " ").trim(); return t.length > max ? t.slice(0, max - 1).trimEnd() + "…" : t; };
    // The start of a message about one reply. It points at the reply (its time and opening
    // words) instead of copying it, because the session holds the text. A session that no
    // longer holds it (cleared since, or compacted: `unheld`) gets what the reply asked, its
    // asking lines, or else the first few hundred characters in place of the opening words.
    function pointer(at, reply, passage, unheld = false, asks = []) {
      const opening = reply.split("\n").map(l => l.replace(/^[\s#>*\-\d.)|]+/, "").replace(/[*`_]/g, "").trim()).find(Boolean) || "";
      // A reply with no time is named by its words alone.
      let text = "Re your reply";
      if (at) {
        const when = new Date(at * 1000), today = new Date();
        const time = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(when);
        const day = when.toDateString() === today.toDateString() ? "" : new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short" }).format(when) + " ";
        text = `Re your reply at ${day}${time}`;
      }
      if (!unheld) text += ` ("${clip(opening, 60)}")`;
      else if (asks.length) text += ` ("${clip(opening, 60)}"), which asked: "${clip(asks.map(a => a.replace(/[*_]/g, "")).join(" / "), 400)}"`;
      else text += `, which began: "${clip(reply.replace(/[*_#>|]/g, ""), 300)}"`;
      if (passage) text += `, the part "${clip(passage, 100)}"`;
      return text + ": ";
    }
    // A turn's task changed from the conversation: one reply mark of the Tasks board, filed by the server's board-mark route (Firstmate's fm-reply-mark.sh): { session: <the board>, task, turn, mark: "in" | "out" | "clear", source: "reader" }.
    const boardMark = body => call("board-mark", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
    return { served, state, sync, steps, permissions, permissionAnswer, dirList, dirOpen, dirFind, folderPinsList, folderPinsChange, textOpen, boardMark, pinsList, pinsChange, starsList, starsChange, registered, flagsList, flagsChange, hiddenList, hiddenChange, replyQueueList, replyQueueChange, addTab, rerender, page, delta, send, upload, changeList, htmlOpen, imageOpen, mdOpen, poll, waitForBuilds, pointer, clip, setPaneOf, setPasscodePrompt, peerFind };
  })();
