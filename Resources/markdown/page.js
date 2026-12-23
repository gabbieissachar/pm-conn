// The script of the rendered markdown page (README "Markdown files in the Editor"). Conn hands it a document as markup it built itself (`mdPage.show`), and the page does four things:
// scrolls to a heading or a line when asked, tells Conn which heading is at the top (the contents list marks it), carries a click on a link, a Copy button or a remote image's Load
// button to Conn, and swaps a remote image in only after Conn has agreed to fetch that address. It never reads or writes a file or a network address itself.
(() => {
  "use strict";
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mdHost;
  const send = message => { try { return handler ? handler.postMessage(message) : Promise.resolve(null); } catch (e) { return Promise.resolve(null); } };
  const doc = document.querySelector("article.md-doc");
  const OFFSET = 14;                       // how far under the top edge a heading lands when it is jumped to
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  let headings = [];
  let pinned = null;                       // the heading a click on the contents list or an anchor went to: it stays current until the person scrolls
  let last = "";
  let timer = null;

  const collect = () => { headings = Array.from(doc.querySelectorAll("h1, h2, h3, h4, h5, h6")).filter(h => h.id); };
  const byId = id => { for (const h of headings) if (h.id === id) return h; return doc.ownerDocument.getElementById(id); };
  const top = el => el.getBoundingClientRect().top;
  const atBottom = () => window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2;

  // The heading the page is at: the last one whose top has passed a line a little under the top edge; at the very bottom, the last one in view.
  function currentId() {
    if (!headings.length) return null;
    const limit = Math.min(140, window.innerHeight * 0.3);
    let cur = null;
    for (const h of headings) { if (top(h) <= limit) cur = h; else break; }
    if (window.scrollY > 0 && atBottom()) {
      for (const h of headings) if (top(h) < window.innerHeight - 4) cur = h;
    }
    return cur ? cur.id : null;
  }

  // The line (from 0) of the file at the top of the page: the first top-level block still in view, or the last one before it that knows its line.
  function topLine() {
    let line = 0;
    for (const el of doc.children) {
      const n = el.getAttribute("data-line");
      if (n !== null) line = Number(n);
      if (el.getBoundingClientRect().bottom > 6) break;
    }
    return line;
  }

  function report(force) {
    const state = { type: "view", y: Math.round(window.scrollY), line: topLine(), current: pinned || currentId(), bottom: atBottom(), height: Math.round(document.documentElement.scrollHeight) };
    const key = JSON.stringify(state);
    if (!force && key === last) return;
    last = key;
    send(state);
  }
  // At most one report in 50 ms. A timer, not an animation frame: a page that is not on screen draws no frames, and its position still matters to the list the moment it is.
  const schedule = () => { if (timer === null) timer = window.setTimeout(() => { timer = null; report(false); }, 50); };

  function jump(id, smooth) {
    const el = byId(id);
    if (!el) return false;
    pinned = el.id && headings.includes(el) ? el.id : null;
    const y = top(el) + window.scrollY - OFFSET;
    window.scrollTo({ top: Math.max(0, y), behavior: smooth && !reduced.matches ? "smooth" : "auto" });
    report(true);
    return true;
  }

  // The element that starts at or before `line` and nearest to it.
  function toLine(line, smooth) {
    let best = null;
    for (const el of doc.querySelectorAll("[data-line]")) { if (Number(el.getAttribute("data-line")) <= line) best = el; else break; }
    pinned = null;
    window.scrollTo({ top: best ? Math.max(0, top(best) + window.scrollY - OFFSET) : 0, behavior: smooth && !reduced.matches ? "smooth" : "auto" });
    report(true);
  }

  // In-page link: the id as written, else the way GitHub would write it from the words.
  function anchor(frag, smooth) {
    const tries = [frag, frag.toLowerCase().replace(/ /g, "-")];
    for (const t of tries) if (t && jump(t, smooth)) return true;
    return false;
  }

  function show(p) {
    doc.textContent = "";
    if (p.html) doc.insertAdjacentHTML("afterbegin", p.html);
    else doc.insertAdjacentHTML("afterbegin", '<p class="md-empty">This file is empty.</p>');
    if (p.truncated) {
      const note = document.createElement("p");
      note.className = "md-note";
      note.textContent = "Only the start of this file is drawn here. Switch to Source to read all of it.";
      doc.appendChild(note);
    }
    collect();
    pinned = null;
    if (p.anchor && anchor(p.anchor, false)) { /* landed on the heading a link named */ }
    else if (typeof p.line === "number") toLine(p.line, false);
    else window.scrollTo(0, p.scrollTop || 0);
    report(true);
    return state();
  }

  function theme(bg, fg) {
    const root = document.documentElement.style;
    if (bg) root.setProperty("--bg", bg);
    if (fg) root.setProperty("--fg", fg);
  }

  doc.addEventListener("click", e => {
    const t = e.target;
    const a = t.closest("a[data-kind]");
    if (a) {
      e.preventDefault();
      if (a.dataset.kind === "anchor") { anchor(a.dataset.frag || "", true); return; }
      send({ type: "link", kind: a.dataset.kind, href: a.getAttribute("href"), path: a.dataset.path || null, frag: a.dataset.frag || null });
      return;
    }
    const copy = t.closest(".md-copy");
    if (copy) {
      const pre = copy.closest(".md-code").querySelector("pre");
      send({ type: "copy", text: pre.textContent });
      copy.textContent = "Copied";
      window.setTimeout(() => { copy.textContent = "Copy"; }, 1200);
      return;
    }
    const load = t.closest(".md-remote-load");
    if (load) {
      const box = load.closest(".md-remote");
      const text = box.querySelector(".md-remote-text");
      load.disabled = true;
      text.textContent = "Loading " + box.dataset.url.replace(/^https?:\/\//i, "").slice(0, 80) + " ...";
      Promise.resolve(send({ type: "allowRemote", url: box.dataset.url })).then(ok => {
        if (ok !== true) { text.textContent = "Conn did not load this image."; return; }
        const img = document.createElement("img");
        img.className = "md-img";
        img.alt = box.dataset.alt || "";
        if (box.getAttribute("width")) img.setAttribute("width", box.getAttribute("width"));
        img.addEventListener("load", () => { box.replaceWith(img); schedule(); });
        img.addEventListener("error", () => { text.textContent = "This image could not be loaded."; load.hidden = true; });
        img.src = box.dataset.src;
      });
    }
  });
  // A middle click on a link does what a click does.
  doc.addEventListener("auxclick", e => { const a = e.target.closest("a[data-kind]"); if (a) { e.preventDefault(); if (e.button === 1) a.click(); } });
  // A local image that is not there, or not a picture Conn serves, is a note instead of a broken icon.
  doc.addEventListener("error", e => {
    const img = e.target;
    if (!(img instanceof HTMLImageElement) || !img.classList.contains("md-img")) return;
    const note = document.createElement("span");
    note.className = "md-broken";
    note.textContent = img.dataset.path ? "Image not found: " + img.dataset.path : "This image could not be drawn" + (img.alt ? ": " + img.alt : "");
    img.replaceWith(note);
    schedule();
  }, true);
  doc.addEventListener("load", () => schedule(), true);

  // The appearance changed: the colours Conn handed over are for the old one. Drop them and ask for the new ones.
  window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
    document.documentElement.style.removeProperty("--bg");
    document.documentElement.style.removeProperty("--fg");
    send({ type: "theme" });
  });
  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", schedule, { passive: true });
  // The person scrolls (wheel, keys, a drag on the scroll bar): the heading follows the page again instead of the one that was jumped to.
  for (const type of ["wheel", "keydown", "touchstart", "mousedown"]) window.addEventListener(type, () => { pinned = null; }, { passive: true, capture: true });

  const state = () => ({ headings: headings.length, y: window.scrollY, current: pinned || currentId(), line: topLine(), bottom: atBottom(), height: document.documentElement.scrollHeight, width: window.innerWidth });
  window.mdPage = {
    show, theme, state,
    jump: (id, smooth) => jump(id, smooth !== false),
    toLine: (line, smooth) => toLine(line, smooth !== false),
  };
  send({ type: "ready" });
})();
