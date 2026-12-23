// Dictation for the reader page's message box (README "Dictation in the reader's message box"). Conn injects this script into the pages it shows (the Reader pane and
// every Watch column), in a content world of its own: it reads and writes the page's DOM and nothing else of the page, and talks to Conn through one message handler.
// Conn owns the engine, the settings, the names and the replacement table; this script is the page's half: a mic button and an EN/VI chip beside the box, the live
// words (settled ones normal, live ones dimmed), the cleanup card and the report of an edit that Conn learns replacements from.
//
// Two ways to talk, decided by Conn's one state machine (`PushToTalk`): hold the mic button and let go (push to talk), or tap it and it keeps listening until the next tap
// (hands-free). This script only reports the button going down and up, with how long it was down (its own clock, `event.timeStamp`), and draws what Conn says the state is.
//
// It never sends the message and never calls the page's own code. It changes the box's text through `value` and the selection, and tells the page with `input`
// events so the page's own autosize, draft and @ list see the words. It keeps no timer and no observer while idle.
(function () {
  "use strict";
  if (window.__connDictation) return;
  var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.connDictation;
  if (!handler) return;
  function post(m) { try { handler.postMessage(m); } catch (e) { /* Conn is gone */ } }

  var S = {
    lang: "en", chord: "", phase: "idle", synthetic: false, edited: false,
    before: "", after: "", lead: "", tail: "", dictated: "",
    start: 0, mirror: null, saved: null, watchdog: 0, internal: false, hands: false, handsHint: false, held: false, downAt: 0, windowWired: false, onResize: null, onScroll: null, scheme: null, onScheme: null,
    landed: null, landedPress: 0, cleaned: false, undo: null, undoNote: false, cards: {}, noteTimer: 0, namesAt: 0
  };
  var els = {};

  function box() { return document.getElementById("dock-text"); }
  // Only a real key or pointer starts the microphone, ends a press or teaches a word. The page's own scripts share this DOM and can dispatch events at it, but an event they
  // make is never `isTrusted`. Conn's checks make their events by script, so Conn tells the page to accept those (`synthetic`), which it never does in a person's launch.
  function trusted(e) { return !!e && (e.isTrusted === true || S.synthetic); }
  function make(tag, props, kids) {
    var n = document.createElement(tag);
    for (var k in props) { if (k === "text") n.textContent = props[k]; else n.setAttribute(k, props[k]); }
    (kids || []).forEach(function (c) { n.appendChild(c); });
    return n;
  }

  // The microphone icon, drawn with DOM calls (no markup string): a capsule, a cradle and a stand, in the page's own icon style (20 px, 1.8 stroke).
  function micIcon() {
    var NS = "http://www.w3.org/2000/svg";
    function n(tag, attrs) { var e = document.createElementNS(NS, tag); for (var k in attrs) e.setAttribute(k, attrs[k]); return e; }
    var svg = n("svg", { viewBox: "0 0 24 24", width: "20", height: "20", "aria-hidden": "true", focusable: "false" });
    var common = { fill: "none", stroke: "currentColor", "stroke-width": "1.8", "stroke-linecap": "round" };
    svg.appendChild(n("rect", { x: "9", y: "3.5", width: "6", height: "11", rx: "3", fill: "none", stroke: "currentColor", "stroke-width": "1.8" }));
    svg.appendChild(n("path", Object.assign({ d: "M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v2.5M9 20.5h6" }, common)));
    return svg;
  }

  var CSS = [
    ".conn-dict { display: inline-flex; gap: 4px; align-items: flex-end; flex: none; }",
    "#conn-dict-mic, #conn-dict-lang { box-sizing: border-box; height: 36px; margin: 0; padding: 0; border: 1px solid var(--you, #2d68ad); border-radius: 10px; background: var(--paper, Canvas); color: var(--you, #2d68ad); font: inherit; font-weight: 600; cursor: pointer; display: inline-grid; place-items: center; -webkit-user-select: none; user-select: none; touch-action: none; }",
    "#conn-dict-mic { width: 38px; }",
    "#conn-dict-mic svg { display: block; pointer-events: none; }",
    "#conn-dict-lang { min-width: 34px; padding: 0 4px; font-size: 12px; }",
    "#conn-dict-lang.cd-inline { height: 20px; min-width: 28px; padding: 0 4px; font-size: 11px; line-height: 1; border-radius: 6px; align-self: center; }",
    "#conn-dict-mic[data-on='1'] { background: var(--open, #c4412e); border-color: var(--open, #c4412e); color: #fff; }",
    "#conn-dict-mic[data-wait='1'] { opacity: .6; }",
    // Hands-free is on: the mic stays lit and wears a ring that pulses (still, with reduced motion), so it is never on unnoticed.
    "#conn-dict-mic[data-hands='1'] { box-shadow: 0 0 0 2px var(--paper, Canvas), 0 0 0 4px var(--open, #c4412e); animation: cd-ring 1.6s ease-in-out infinite; }",
    "@keyframes cd-ring { 0%, 100% { box-shadow: 0 0 0 2px var(--paper, Canvas), 0 0 0 4px var(--open, #c4412e); } 50% { box-shadow: 0 0 0 2px var(--paper, Canvas), 0 0 0 4px color-mix(in srgb, var(--open, #c4412e) 30%, transparent); } }",
    "@media (prefers-reduced-motion: reduce) { #conn-dict-mic[data-hands='1'] { animation: none; } }",
    "#conn-dict-mic:focus-visible, #conn-dict-lang:focus-visible { outline: 2px solid var(--you, Highlight); outline-offset: 2px; }",
    ".conn-dict-note { font-size: 12px; line-height: 1.4; color: var(--muted, GrayText); margin: 4px 0 0; display: flex; gap: 8px; align-items: baseline; }",
    ".conn-dict-note[hidden], .conn-dict-card[hidden] { display: none; }",
    ".conn-dict-note.cd-warn { color: var(--open, #c4412e); }",
    ".conn-dict-note button, .conn-dict-card button { font: inherit; font-size: 12px; border: 0; background: none; color: var(--you, #2d68ad); padding: 0 2px; cursor: pointer; }",
    ".conn-dict-card { border: 1px solid color-mix(in srgb, var(--you, #2d68ad) 35%, transparent); background: var(--you-wash, color-mix(in srgb, var(--you, #2d68ad) 8%, transparent)); border-radius: 8px; padding: 4px 8px; margin: 4px 0; font-size: 13px; color: var(--ink, CanvasText); }",
    ".conn-dict-card .cd-head { display: flex; gap: 8px; align-items: baseline; color: var(--muted, GrayText); font-size: 12px; }",
    ".conn-dict-card .cd-head span { flex: 1; min-width: 0; }",
    ".conn-dict-card .cd-diff { margin: 4px 0; overflow-wrap: anywhere; line-height: 1.45; }",
    ".conn-dict-card del { text-decoration: line-through; color: var(--muted, GrayText); }",
    ".conn-dict-card ins { text-decoration: none; background: color-mix(in srgb, var(--ok, #2e8b57) 24%, transparent); border-radius: 3px; padding: 0 2px; }",
    ".conn-dict-card .cd-acts { display: flex; gap: 12px; }",
    ".conn-dict-card .cd-acts .cd-use { font-weight: 600; }",
    ".conn-dict-mirror { position: fixed; z-index: 2147483000; pointer-events: none; overflow: hidden; margin: 0; background: none; }",
    ".conn-dict-mirror .cd-live { opacity: .45; }"
  ].join("\n");

  // ---------------------------------------------------------------- mounting

  // The mic goes right after the box. The EN/VI chip goes into the strip above the box (`.dock-acts`, beside Copy) when the page has one, so the box keeps its width in a narrow
  // column; a page without that strip (the fixture's) gets the chip beside the mic.
  function mount() {
    var b = box();
    if (!b || !b.parentNode) return false;
    if (document.getElementById("conn-dict-mic") && document.getElementById("conn-dict-lang") && document.getElementById("conn-dict-note")) return true;
    ["conn-dict", "conn-dict-lang", "conn-dict-note", "conn-dict-cards"].forEach(function (id) { var o = document.getElementById(id); if (o && o.parentNode) o.parentNode.removeChild(o); });
    if (!document.getElementById("conn-dict-style")) {
      var st = make("style", { id: "conn-dict-style" }); st.textContent = CSS; (document.head || document.documentElement).appendChild(st);
    }
    var mic = make("button", { id: "conn-dict-mic", type: "button", "aria-label": "Dictate", "aria-pressed": "false" });
    mic.appendChild(micIcon());
    var lang = make("button", { id: "conn-dict-lang", type: "button", text: S.lang.toUpperCase() });
    els.mic = mic; els.lang = lang;
    els.wrap = make("span", { id: "conn-dict", class: "conn-dict" }, [mic]);
    b.parentNode.insertBefore(els.wrap, b.nextSibling);
    var acts = document.querySelector(".dock-acts");
    if (acts) { lang.className = "cd-inline"; acts.insertBefore(lang, document.getElementById("dock-copy") || null); }
    else els.wrap.appendChild(lang);
    els.note = make("div", { id: "conn-dict-note", class: "conn-dict-note", role: "status", "aria-live": "polite", hidden: "" });
    els.cards = make("div", { id: "conn-dict-cards" });
    b.parentNode.parentNode.insertBefore(els.cards, b.parentNode);
    b.parentNode.parentNode.insertBefore(els.note, b.parentNode);
    paintChrome();
    wireControls();
    if (S.wired !== b) { S.wired = b; wireBox(b); }
    return true;
  }

  function paintChrome() {
    if (!els.mic) return;
    if (S.hands) {
      els.mic.title = "Dictating hands-free. Click to stop" + (S.chord ? ", or tap " + S.chord : "") + ". Esc cancels. The words go into the box and are never sent.";
      els.mic.setAttribute("aria-label", "Stop dictation");
    } else {
      els.mic.title = "Hold to dictate and let go to stop, or tap to keep listening and tap again to stop" + (S.chord ? " (" + S.chord + " does the same)" : "") + ". The words go into the box and are never sent.";
      els.mic.setAttribute("aria-label", "Dictate");
    }
    els.mic.setAttribute("data-hands", S.hands ? "1" : "0");
    els.lang.textContent = S.lang.toUpperCase();
    els.lang.title = (S.lang === "en" ? "English" : "Vietnamese") + ": click to switch the language of the next dictation";
    els.lang.setAttribute("aria-label", "Dictation language " + (S.lang === "en" ? "English" : "Vietnamese") + ", switch");
    var busy = S.phase !== "idle";
    els.mic.setAttribute("data-on", S.phase === "listening" ? "1" : "0");
    els.mic.setAttribute("data-wait", S.phase === "preparing" || S.phase === "finishing" || S.phase === "cleaning" ? "1" : "0");
    els.mic.setAttribute("aria-pressed", busy ? "true" : "false");
  }

  // ---------------------------------------------------------------- notes

  function note(text, warn, seconds) {
    if (!els.note) return;
    S.undoNote = false;
    S.handsHint = false;
    clearTimeout(S.noteTimer);
    els.note.textContent = "";
    els.note.className = "conn-dict-note" + (warn ? " cd-warn" : "");
    if (!text) { els.note.hidden = true; return; }
    els.note.appendChild(make("span", { text: text }));
    els.note.hidden = false;
    // A timed note that ends while hands-free is on gives the hint back: the hint says how to stop, so it stays for as long as the mic is open.
    if (seconds) S.noteTimer = setTimeout(function () { els.note.hidden = true; if (S.hands) showHint(); }, seconds * 1000);
  }

  function showHint() {
    note("Listening, hands-free. Click the mic" + (S.chord ? " or tap " + S.chord : "") + " to stop. Esc cancels.", false);
    S.handsHint = true;
  }

  // Hands-free is on or off. While it is on a note under the box says so and how to stop (it has no timer: it stays as long as the mic is open), and it goes with it.
  function setHands(on) {
    if (S.hands === on) return;
    S.hands = on;
    if (on) showHint();
    else if (S.handsHint) note("");
  }

  // ---------------------------------------------------------------- the box: live words, with a mirror that dims the live part

  function fire(b) {
    S.internal = true;
    try { b.dispatchEvent(new Event("input", { bubbles: true })); } finally { S.internal = false; }
  }

  function startMirror(b) {
    stopMirror();
    var cs = getComputedStyle(b);
    var m = make("div", { class: "conn-dict-mirror", "aria-hidden": "true" });
    ["fontFamily", "fontSize", "fontWeight", "fontStyle", "fontVariant", "lineHeight", "letterSpacing", "wordSpacing", "textTransform", "textIndent", "tabSize", "textAlign", "direction",
     "paddingTop", "paddingRight", "paddingBottom", "paddingLeft", "boxSizing"].forEach(function (p) { m.style[p] = cs[p]; });
    ["Top", "Right", "Bottom", "Left"].forEach(function (s) { m.style["border" + s + "Width"] = cs["border" + s + "Width"]; m.style["border" + s + "Style"] = "solid"; m.style["border" + s + "Color"] = "transparent"; });
    var multi = b.tagName === "TEXTAREA";
    m.style.whiteSpace = multi ? "pre-wrap" : "pre";
    m.style.overflowWrap = multi ? "break-word" : "normal";
    m.style.color = cs.color;
    m.style.borderRadius = cs.borderRadius;
    // Inside the message bar, not the body: a hidden Watch column blurs every other child of the body but leaves the bar sharp, and the live words must stay readable there.
    (document.getElementById("dock") || document.body).appendChild(m);
    // The box's own text goes invisible (the caret and the selection stay), the mirror draws it.
    S.saved = { color: b.style.getPropertyValue("color"), prio: b.style.getPropertyPriority("color"), fill: b.style.getPropertyValue("-webkit-text-fill-color"), caret: b.style.getPropertyValue("caret-color") };
    b.style.setProperty("caret-color", cs.color);
    b.style.setProperty("-webkit-text-fill-color", "transparent");
    S.mirror = m;
    placeMirror(b);
    // A press may last minutes (hands-free): the mirror follows the box when the window is resized or the box is scrolled by hand.
    S.onResize = function () { var bb = box(); if (bb && S.mirror) placeMirror(bb); };
    S.onScroll = function () { var bb = box(); if (bb && S.mirror) { S.mirror.scrollTop = bb.scrollTop; S.mirror.scrollLeft = bb.scrollLeft; } };
    window.addEventListener("resize", S.onResize);
    b.addEventListener("scroll", S.onScroll);
    // ... and the light or dark scheme changing under a press that is on for minutes: the mirror and the caret take the box's colour again.
    if (typeof matchMedia === "function") {
      S.scheme = matchMedia("(prefers-color-scheme: dark)");
      S.onScheme = function () {
        var bb = box();
        if (!bb || !S.mirror) return;
        var c = getComputedStyle(bb).color;
        S.mirror.style.color = c;
        bb.style.setProperty("caret-color", c);
      };
      if (S.scheme.addEventListener) S.scheme.addEventListener("change", S.onScheme);
    }
  }

  function placeMirror(b) {
    var m = S.mirror;
    if (!m) return;
    var r = b.getBoundingClientRect();
    m.style.left = r.left + "px"; m.style.top = r.top + "px"; m.style.width = r.width + "px"; m.style.height = r.height + "px";
  }

  function paintMirror(b, settled, live) {
    var m = S.mirror;
    if (!m) return;
    placeMirror(b);
    m.textContent = "";
    m.appendChild(document.createTextNode(S.before + S.lead + settled));
    var l = make("span", { class: "cd-live", text: live });
    m.appendChild(l);
    // A zero-width space only where the text ends in a line break, so that last empty line is drawn as the box draws it.
    var end = S.tail + S.after;
    m.appendChild(document.createTextNode(end + (b.tagName === "TEXTAREA" && /\n$/.test(S.before + S.lead + settled + live + end) ? "\u200b" : "")));
    m.scrollTop = b.scrollTop; m.scrollLeft = b.scrollLeft;
  }

  function stopMirror() {
    if (S.mirror && S.mirror.parentNode) S.mirror.parentNode.removeChild(S.mirror);
    S.mirror = null;
    var b = box();
    if (S.onResize) { window.removeEventListener("resize", S.onResize); S.onResize = null; }
    if (S.onScroll && b) b.removeEventListener("scroll", S.onScroll);
    S.onScroll = null;
    if (S.scheme && S.onScheme && S.scheme.removeEventListener) S.scheme.removeEventListener("change", S.onScheme);
    S.scheme = null; S.onScheme = null;
    if (b && S.saved) {
      ["-webkit-text-fill-color", "caret-color"].forEach(function (p) { b.style.removeProperty(p); });
      if (S.saved.fill) b.style.setProperty("-webkit-text-fill-color", S.saved.fill);
      if (S.saved.caret) b.style.setProperty("caret-color", S.saved.caret);
    }
    S.saved = null;
  }

  // Where the words go: the selection of the box when it has the focus, else the end of what it holds.
  function anchor(b) {
    var v = b.value, focused = document.activeElement === b;
    var s = focused ? b.selectionStart : v.length, e = focused ? b.selectionEnd : v.length;
    S.before = v.slice(0, s); S.after = v.slice(e);
    S.lead = ""; S.tail = ""; S.dictated = ""; S.start = s;
  }

  function render(settled, live) {
    var b = box();
    if (!b) return;
    var text = settled + live;
    S.lead = S.before && text && !/\s$/.test(S.before) && !/^\s/.test(text) ? " " : "";
    S.tail = S.after && text && !/^\s/.test(S.after) && !/\s$/.test(text) ? " " : "";
    S.dictated = text;
    S.start = S.before.length + S.lead.length;
    b.value = S.before + S.lead + text + S.tail + S.after;
    var caret = S.start + text.length + S.tail.length;
    try { b.setSelectionRange(caret, caret); } catch (e) { /* an input type without a selection */ }
    fire(b);
    // The new words are at the end: keep them in view once the box is as tall as the page lets it grow.
    if (!S.after) b.scrollTop = b.scrollHeight;
    paintMirror(b, settled, live);
    // The page may still be resizing the box (it grows upward from the bottom of the window): place the mirror once more after the next frame.
    if (S.mirror && !S.frame) S.frame = requestAnimationFrame(function () { S.frame = 0; if (S.mirror) paintMirror(b, S.shownSettled, S.shownLive); });
    S.shownSettled = settled; S.shownLive = live;
  }

  function block(e) { if (S.phase !== "idle") e.preventDefault(); }

  // ---------------------------------------------------------------- a press

  function begin() {
    var b = box();
    if (!b || S.phase !== "idle") return false;
    if (b.readOnly || b.disabled) { note("The message box is busy right now.", true, 4); return false; }
    settle();
    closeCards();
    S.undo = null; S.cleaned = false; S.landed = null;
    anchor(b);
    S.phase = "preparing";
    clearTimeout(S.watchdog);
    // A press that never ends (Conn gone, a stalled engine) lets go of the box after two minutes. Hands-free keeps its words (Conn's limit does the same): the page asks Conn to
    // finish and only gives up if Conn does not answer.
    S.watchdog = setTimeout(giveUp, 120000);
    note("");
    startMirror(b);
    paintMirror(b, "", "");
    b.addEventListener("beforeinput", block, true);
    paintChrome();
    return true;
  }

  function giveUp() {
    if (S.phase === "idle") return;
    if (S.hands) { post({ type: "finish" }); S.watchdog = setTimeout(function () { if (S.phase !== "idle") { post({ type: "cancel" }); finishPress(true); } }, 15000); return; }
    post({ type: "cancel" });
    finishPress(true);
  }

  function finishPress(cancelled) {
    var b = box();
    clearTimeout(S.watchdog);
    if (b) b.removeEventListener("beforeinput", block, true);
    stopMirror();
    if (cancelled && b) {
      b.value = S.before + S.after;
      try { b.setSelectionRange(S.before.length, S.before.length); } catch (e) { /* no selection */ }
      fire(b);
    }
    S.phase = "idle";
    setHands(false);
    paintChrome();
  }

  function land(text, press) {
    var b = box();
    finishPress(false);
    if (!b) return;
    if (!text) {
      b.value = S.before + S.after;
      try { b.setSelectionRange(S.before.length, S.before.length); } catch (e) { /* no selection */ }
      fire(b);
      note("Nothing heard.", false, 3);
      return;
    }
    render(text, "");
    S.landed = { text: b.value, start: S.start, end: S.start + text.length, raw: text };
    S.landedPress = press;
    S.edited = false;
  }

  // ---------------------------------------------------------------- the cleanup card and its undo

  function closeCards() { for (var k in S.cards) { var c = S.cards[k]; if (c.parentNode) c.parentNode.removeChild(c); } S.cards = {}; }

  function segmentsView(diff) {
    var d = make("div", { class: "cd-diff" });
    diff.forEach(function (s, i) {
      var tag = s.op === "remove" ? "del" : s.op === "add" ? "ins" : "span";
      d.appendChild(make(tag, { text: s.text }));
      if (i < diff.length - 1) d.appendChild(document.createTextNode(" "));
    });
    return d;
  }

  function stillThere() {
    var b = box();
    return !!(b && S.landed && b.value === S.landed.text);
  }

  function propose(e) {
    // An answer for an older press (the next one has landed since) would sit over the new words.
    if (e.press !== S.landedPress || !stillThere() || !els.cards) return;
    var card = make("div", { class: "conn-dict-card", role: "group", "aria-label": "Suggested cleanup" });
    var use = make("button", { type: "button", class: "cd-use", text: "Use it" });
    var keep = make("button", { type: "button", text: "Keep mine" });
    card.appendChild(make("div", { class: "cd-head" }, [make("span", { text: e.title + " suggests:" })]));
    card.appendChild(segmentsView(e.diff || []));
    card.appendChild(make("div", { class: "cd-acts" }, [use, keep]));
    use.addEventListener("click", function (ev) { if (trusted(ev)) accept(e.cleaned); });
    keep.addEventListener("click", function (ev) { if (trusted(ev)) closeCards(); });
    if (S.cards[e.pass] && S.cards[e.pass].parentNode) S.cards[e.pass].parentNode.removeChild(S.cards[e.pass]);
    S.cards[e.pass] = card;
    els.cards.appendChild(card);
  }

  function accept(cleaned) {
    var b = box();
    if (!b || !stillThere()) { closeCards(); return; }
    var L = S.landed;
    S.undo = { value: b.value, landed: { text: L.text, start: L.start, end: L.end, raw: L.raw }, selection: [b.selectionStart, b.selectionEnd] };
    var value = b.value.slice(0, L.start) + cleaned + b.value.slice(L.end);
    b.value = value;
    S.landed = { text: value, start: L.start, end: L.start + cleaned.length, raw: L.raw };
    S.cleaned = true;
    var caret = L.start + cleaned.length;
    try { b.setSelectionRange(caret, caret); } catch (e) { /* no selection */ }
    fire(b);
    closeCards();
    b.focus({ preventScroll: true });
    note("", false);
    els.note.hidden = false;
    els.note.appendChild(make("span", { text: "Cleaned up." }));
    var undo = make("button", { type: "button", text: "Undo" });
    undo.addEventListener("click", function (ev) { if (trusted(ev)) undoCleanup(); });
    els.note.appendChild(undo);
    S.undoNote = true;
  }

  // Undo gives the dictated words back only while the box is as the cleanup left it; after any other change it is off, so it never writes over what was typed or sent since.
  function clearUndo() {
    S.undo = null;
    if (S.undoNote) note("");
  }

  function undoCleanup() {
    var b = box();
    if (!b || !S.undo) return;
    if (!stillThere()) { clearUndo(); note("The box changed, so Undo is off.", false, 4); return; }
    b.value = S.undo.value;
    S.landed = S.undo.landed;
    try { b.setSelectionRange(S.undo.selection[0], S.undo.selection[1]); } catch (e) { /* no selection */ }
    S.undo = null; S.cleaned = false;
    fire(b);
    note("Back to what you said.", false, 3);
    b.focus({ preventScroll: true });
  }

  // ---------------------------------------------------------------- what the owner edited, for Conn's replacement table

  function settle() {
    clearUndo();
    var b = box(), L = S.landed;
    if (!b || !L) return;
    S.landed = null;
    if (b.value === L.text) return;
    post({ type: "settle", landed: L.text, final: b.value, start: L.start, end: L.end, cleaned: S.cleaned, edited: S.edited });
  }

  // ---------------------------------------------------------------- the registered session names, read in the background (never on the press path)

  function names(force) {
    var now = Date.now();
    if (!force && now - S.namesAt < 60000) return;
    var meta = document.querySelector('meta[name="reader-token"]');
    if (!meta || !meta.content || typeof fetch !== "function") return;
    S.namesAt = now;
    fetch("/api/transcript-reader/registered-sessions", { cache: "no-store", headers: { "x-transcript-reader-token": meta.content } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j || j.available === false || !Array.isArray(j.sessions)) return;
        var list = [];
        j.sessions.forEach(function (s) { if (s && typeof s.name === "string") list.push(s.name); });
        post({ type: "names", names: list });
      })
      .catch(function () { /* the list is a nicety */ });
  }

  // ---------------------------------------------------------------- wiring

  function wireControls() {
    var mic = els.mic;
    // A press on the mic keeps the focus (and the caret) where it was.
    mic.addEventListener("mousedown", function (e) { e.preventDefault(); });
    // The button going down starts a press, or stops hands-free when it is on. How long it stays down tells Conn a tap from a hold: this page's own clock, never when Conn reads the message.
    function down(e) {
      S.held = true; S.downAt = e.timeStamp;
      post({ type: "start" });
    }
    mic.addEventListener("pointerdown", function (e) {
      if (!trusted(e) || e.button !== 0 || (S.phase !== "idle" && !S.hands)) return;
      try { mic.setPointerCapture(e.pointerId); } catch (x) { /* no capture */ }
      down(e);
    });
    // `interrupted`: the pointer was taken away (no honest length), which Conn takes as a hold, so the press ends.
    function up(e, interrupted) {
      if (!S.held) return;
      S.held = false;
      var m = { type: "stop" };
      if (!interrupted && e && typeof e.timeStamp === "number" && typeof S.downAt === "number") m.held = Math.max(0, Math.round(e.timeStamp - S.downAt));
      post(m);
    }
    mic.addEventListener("pointerup", function (e) { if (trusted(e)) up(e, false); });
    mic.addEventListener("pointercancel", function (e) { if (trusted(e)) up(e, true); });
    mic.addEventListener("lostpointercapture", function (e) { if (trusted(e)) up(e, true); });
    mic.addEventListener("keydown", function (e) {
      if (trusted(e) && (e.key === " " || e.key === "Enter") && !e.repeat && (S.phase === "idle" || S.hands)) { e.preventDefault(); down(e); }
    });
    mic.addEventListener("keyup", function (e) { if (trusted(e) && (e.key === " " || e.key === "Enter")) { e.preventDefault(); up(e, false); } });
    mic.addEventListener("pointerenter", function () { names(false); });
    els.lang.addEventListener("mousedown", function (e) { e.preventDefault(); });
    els.lang.addEventListener("click", function (e) {
      if (!trusted(e) || S.phase !== "idle") return;
      S.lang = S.lang === "en" ? "vi" : "en";
      paintChrome();
      post({ type: "lang", lang: S.lang });
    });
  }

  // Hands-free is on for minutes, so the reader's own Enter key and its Send and Add buttons can be reached while it is. They would send what the box holds so far, and this script would
  // then write its words back into the emptied box. While hands-free is on they stop the dictation and keep its words instead, and nothing is sent (press them again to send).
  // Registered once, on the window, in the capture phase, so they run before the page's own handlers.
  function wireWindow() {
    if (S.windowWired) return;
    S.windowWired = true;
    window.addEventListener("keydown", function (e) {
      if (S.hands && trusted(e) && e.key === "Enter" && !e.isComposing && e.target === box()) { e.preventDefault(); e.stopPropagation(); post({ type: "finish" }); }
    }, true);
    window.addEventListener("click", function (e) {
      if (S.hands && trusted(e) && e.target && e.target.closest && e.target.closest("#dock-send, #dock-add")) { e.preventDefault(); e.stopPropagation(); post({ type: "finish" }); }
    }, true);
  }

  function wireBox(b) {
    wireWindow();
    // Escape ends a press and throws its words away.
    window.addEventListener("keydown", function (e) {
      if (trusted(e) && e.key === "Escape" && (S.phase === "preparing" || S.phase === "listening")) { e.preventDefault(); e.stopPropagation(); post({ type: "cancel" }); finishPress(true); }
    }, true);
    // The edit of dictated text settles on Send, on Enter, on leaving the box (with the window still active), and at the next press.
    ["dock-send", "dock-add"].forEach(function (id) {
      var n = document.getElementById(id);
      if (n) n.addEventListener("pointerdown", function (e) { if (trusted(e)) settle(); }, true);
    });
    b.addEventListener("keydown", function (e) { if (trusted(e) && e.key === "Enter" && !e.isComposing) settle(); }, true);
    b.addEventListener("focusout", function (e) { if (trusted(e) && document.hasFocus()) settle(); });
    // Anything the owner changes while a suggestion is waiting makes the suggestion stale; a real edit is what the replacement table may learn from.
    b.addEventListener("input", function (e) {
      if (S.internal) return;
      clearUndo();
      if (trusted(e)) S.edited = true;
      if (Object.keys(S.cards).length) closeCards();
    });
    b.addEventListener("focusin", function () { names(false); });
    names(true);
  }

  // ---------------------------------------------------------------- events from Conn

  window.__connDictation = {
    event: function (e) {
      if (!e || typeof e !== "object") return;
      switch (e.e) {
        case "config":
          if (e.lang === "en" || e.lang === "vi") S.lang = e.lang;
          if (typeof e.chord === "string") S.chord = e.chord;
          S.synthetic = e.synthetic === true;
          mount(); paintChrome();
          break;
        case "state":
          // A page that has no message box cannot show a press: Conn is told so at once, rather than leaving the microphone open behind a page that says nothing about it.
          if (!mount()) { if (e.s === "preparing") post({ type: "cancel" }); return; }
          if (e.s === "preparing") {
            if (S.phase === "idle" && !begin()) { post({ type: "cancel" }); return; }
            S.phase = "preparing";
            setHands(e.hands === true);
          } else if (e.s === "listening") { if (S.phase !== "idle") { S.phase = "listening"; setHands(e.hands === true); } }
          else if (e.s === "finishing") { if (S.phase !== "idle") { S.phase = "finishing"; setHands(false); } }
          else if (e.s === "cleaning") { note(e.note || "Cleaning up\u2026", false); }
          else if (e.s === "idle") {
            // The end of everything: a press that never landed its words (cancelled, failed) gives the box back as it was.
            if (S.phase !== "idle") finishPress(true);
            if (e.note) note(e.note, !!e.warn, e.warn ? 8 : 4);
          }
          paintChrome();
          break;
        case "text":
          if (S.phase === "idle") return;
          render(String(e.settled || ""), String(e.live || ""));
          break;
        case "done":
          if (S.phase === "idle") return;
          land(String(e.text || ""), e.press);
          break;
        case "proposal": propose(e); break;
        case "note": note(String(e.text || ""), !!e.warn, e.warn ? 6 : 4); break;
      }
    }
  };

  // The dock is part of the page's own markup, so it is there once the page has loaded; later arrivals (a page that draws it late) are caught when the box is first used.
  mount();
  window.addEventListener("DOMContentLoaded", function () { mount(); });
  window.addEventListener("load", function () { mount(); });
  document.addEventListener("focusin", function () { if (S.phase === "idle") mount(); }, true);
  post({ type: "hello" });
})();
