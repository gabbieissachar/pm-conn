// Dictation for the reader page's message box and for the other text boxes the reader's pages show (README "Dictation in the reader's message box"). Conn injects this
// script into the pages it shows (the Reader pane and every Watch column, and the answer sheet and the Tasks board, which open in the same boxes), in a content world of its
// own: it reads and writes the page's DOM and nothing else of the page, and talks to Conn through one message handler.
// Conn owns the engine, the settings, the names and the replacement table; this script is the page's half: a mic button and an EN/VI chip beside the box, the live
// words (settled ones normal, live ones dimmed), the cleanup card and the report of an edit that Conn learns replacements from.
//
// Which boxes: a small registry (`BOXES`) names them: the message box (`#dock-text`), the answer sheet's "Write my own" and correction boxes, and the Tasks board card's message
// box. A press goes into the registered box that has the focus when it starts, else the page's default box (the message box, or the board's message box). The message box has
// its mic from the start; another box gets one when it gets the focus (no observer, no timer). A box the page draws again during a press (the sheet does after each pick) is found
// again by its slot; one that is gone when the words land hands them to the default box with a note, or the words are not kept and the page says so.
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
    landed: null, landedPress: 0, cleaned: false, undo: null, undoNote: false, cards: {}, noteTimer: 0, namesAt: 0,
    target: null, slot: "", pending: null, pendingAt: 0, readyTimer: 0, blocked: null, mirrorBox: null, readyPosted: false, bound: typeof WeakSet === "function" ? new WeakSet() : null, onPageScroll: null
  };
  var els = {};

  // ---------------------------------------------------------------- the boxes this script may dictate into
  // `match` picks a registered box; `send` is what sends its words (a hands-free press ends instead of sending); `fallback` marks the page's own message box, where a press goes when
  // no registered box has the focus; `slot` names a box so it can be found again after the page draws it again. A page lists only what it has: an answer sheet has no fallback.
  var BOXES = [
    { kind: "message", match: "#dock-text", send: "#dock-send, #dock-add", fallback: true, acts: ".dock-acts", copy: "#dock-copy",
      find: function () { return document.getElementById("dock-text"); } },
    { kind: "sheet", match: "textarea.other", send: "#send",
      slot: function (el) { var c = el.closest && el.closest(".card"), k = c && c.querySelector(".key"); return k ? k.textContent.trim() : ""; },
      findSlot: function (slot) {
        var cards = document.querySelectorAll(".card");
        for (var i = 0; i < cards.length; i += 1) {
          var k = cards[i].querySelector(".key");
          if (k && k.textContent.trim() === slot) { var t = cards[i].querySelector("textarea.other"); if (t) return t; }
        }
        return null;
      } },
    { kind: "board", match: ".cmp-row > textarea", send: ".cmp-row button", fallback: true, acts: ".cmp-acts",
      find: function () { return document.querySelector(".cmp-row > textarea"); } }
  ];
  function visible(el) { return !!(el && el.isConnected && el.getClientRects().length); }
  function entryOf(el) {
    if (!el || !el.matches) return null;
    for (var i = 0; i < BOXES.length; i += 1) { if (el.matches(BOXES[i].match)) return BOXES[i]; }
    return null;
  }
  function entryOfKind(kind) { for (var i = 0; i < BOXES.length; i += 1) { if (BOXES[i].kind === kind) return BOXES[i]; } return null; }
  function messageBox() { return document.getElementById("dock-text"); }
  // The page's own box, where a press goes when no registered box has the focus: the message box, else the board's.
  function defaultBox() {
    for (var i = 0; i < BOXES.length; i += 1) {
      if (!BOXES[i].fallback) continue;
      var el = BOXES[i].find();
      if (visible(el)) return el;
    }
    return null;
  }
  // The registered box that has the keyboard focus, if any.
  function focusedBox() { var a = document.activeElement; return a && entryOf(a) && visible(a) ? a : null; }
  function slotOf(el) { var e = entryOf(el); return e ? e.kind + ":" + (e.slot ? e.slot(el) : "") : ""; }
  function findSlot(slot) {
    var at = slot.indexOf(":"), e = at < 0 ? null : entryOfKind(slot.slice(0, at));
    if (!e) return null;
    var found = e.findSlot ? e.findSlot(slot.slice(at + 1)) : (e.find ? e.find() : null);
    return visible(found) ? found : null;
  }
  // The box a press is for: the one it began in (found again when the page drew it again); with no press yet, the page's own box.
  function box() {
    var t = S.target;
    if (t) {
      if (t.isConnected) return t;
      var again = S.slot ? findSlot(S.slot) : null;
      if (again) { S.target = again; return again; }
      return null;
    }
    return defaultBox();
  }
  // Conn is told whether a press could go anywhere on this page, so the chord never opens the microphone for a page that has nowhere to put the words.
  function postReady() {
    // A press that is running counts as having its box even while the keyboard has gone elsewhere (a click on another card of the sheet moves it): Conn keeps the press's keys working.
    var d = defaultBox();
    // The page's own box gets its mic as soon as it is on the page (the board draws its message box with a card), as the reader's message box has had its mic from the load.
    if (d && S.phase === "idle" && !focusedBox() && !mounted(d)) mountAt(d);
    var on = !!(focusedBox() || d || (S.phase !== "idle" && box()));
    if (on === S.readyPosted) return;
    S.readyPosted = on;
    post({ type: "target", on: on });
  }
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
    ".conn-dict-mirror .cd-live { opacity: .45; }",
    // A box that is not the message box gets its mic and chip on a line of their own under it (the sheet's boxes are block-level); the board's sits in the box's own row.
    ".conn-dict.cd-below { display: flex; margin: 4px 0 0; align-items: center; }",
    ".conn-dict.cd-below #conn-dict-lang { height: 36px; min-width: 34px; font-size: 12px; align-self: auto; border-radius: 10px; }",
    ".conn-dict-note button { white-space: nowrap; }",
    // A note for a page whose own note line was drawn away (the answer sheet draws itself again): a small line at the foot of the window.
    "#conn-dict-toast { position: fixed; z-index: 2147483001; left: 12px; right: 12px; bottom: calc(var(--dock-h, 0px) + 8px); max-width: 520px; margin: 0 auto; box-sizing: border-box; padding: 8px 12px; border: 1px solid var(--line, color-mix(in srgb, CanvasText 25%, transparent)); border-radius: 10px; background: var(--paper, Canvas); color: var(--ink, CanvasText); font-size: 13px; line-height: 1.4; box-shadow: 0 2px 10px rgba(0, 0, 0, .15); display: flex; gap: 8px; align-items: baseline; }",
    "#conn-dict-toast[hidden] { display: none; }",
    "#conn-dict-toast.cd-warn { color: var(--open, #c4412e); }",
    "#conn-dict-toast button { font: inherit; font-size: 12px; border: 0; background: none; color: var(--you, #2d68ad); padding: 0 2px; cursor: pointer; }"
  ].join("\n");

  // ---------------------------------------------------------------- mounting

  // The mic goes right after the box. The EN/VI chip goes into the strip above the box (`.dock-acts`, beside Copy; the board's `.cmp-acts`) when the page has one, so the box keeps
  // its width in a narrow column; a page without that strip (the fixture's, the sheet's) gets the chip beside the mic. The note and the cleanup cards go above the box's row
  // (the sheet's boxes have no row: they go under the box). One mount at a time: a box that gets the focus takes the mic from the one before it.
  function mounted(b) {
    return !!(els.at === b && els.wrap && els.wrap.isConnected && els.mic && els.mic.isConnected && els.note && els.note.isConnected && els.cards && els.cards.isConnected);
  }

  function mountAt(b) {
    var e = entryOf(b);
    if (!e || !b.parentNode) return false;
    if (mounted(b)) return true;
    ["conn-dict", "conn-dict-lang", "conn-dict-note", "conn-dict-cards"].forEach(function (id) { var o = document.getElementById(id); if (o && o.parentNode) o.parentNode.removeChild(o); });
    ensureStyle();
    var below = e.kind === "sheet";
    var mic = make("button", { id: "conn-dict-mic", type: "button", "aria-label": "Dictate", "aria-pressed": "false" });
    mic.appendChild(micIcon());
    var lang = make("button", { id: "conn-dict-lang", type: "button", text: S.lang.toUpperCase() });
    els.mic = mic; els.lang = lang; els.at = b;
    els.wrap = make("span", { id: "conn-dict", class: "conn-dict" + (below ? " cd-below" : "") }, [mic]);
    b.parentNode.insertBefore(els.wrap, b.nextSibling);
    var acts = e.acts ? document.querySelector(e.acts) : null;
    if (acts) { lang.className = "cd-inline"; acts.insertBefore(lang, (e.copy ? document.querySelector(e.copy) : acts.lastElementChild) || null); }
    else els.wrap.appendChild(lang);
    els.note = make("div", { id: "conn-dict-note", class: "conn-dict-note", role: "status", "aria-live": "polite", hidden: "" });
    els.cards = make("div", { id: "conn-dict-cards" });
    if (below) {
      b.parentNode.insertBefore(els.cards, els.wrap.nextSibling);
      b.parentNode.insertBefore(els.note, els.cards);
    } else {
      b.parentNode.parentNode.insertBefore(els.cards, b.parentNode);
      b.parentNode.parentNode.insertBefore(els.note, b.parentNode);
    }
    paintChrome();
    wireControls();
    bindBox(b, e);
    return true;
  }

  // The message box's own mount: the page draws it at load, so this runs at load and again when the box is first used.
  function mount() {
    var b = messageBox();
    return !!b && mountAt(b);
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

  function ensureStyle() {
    if (document.getElementById("conn-dict-style")) return;
    var st = make("style", { id: "conn-dict-style" }); st.textContent = CSS; (document.head || document.documentElement).appendChild(st);
  }

  // The page's own note line, or, when the page drew it away (the answer sheet draws itself again after each pick), a small line at the foot of the window.
  function toastNode(create) {
    var t = document.getElementById("conn-dict-toast");
    if (!t && create) {
      ensureStyle();
      t = make("div", { id: "conn-dict-toast", role: "status", "aria-live": "polite", hidden: "" });
      (document.body || document.documentElement).appendChild(t);
    }
    return t;
  }

  // `settings`: the note says the microphone is off for Conn, so it carries a button to the page of System Settings that turns it on. Such a note has no timer: it stays until the
  // access is on (Conn clears it when it comes back to the front) or the next note replaces it.
  function note(text, warn, seconds, settings) {
    var inPage = !!(els.note && els.note.isConnected);
    var other = inPage ? toastNode(false) : els.note;
    if (other) other.hidden = true;
    var n = inPage ? els.note : (text ? toastNode(true) : toastNode(false));
    S.undoNote = false;
    S.handsHint = false;
    clearTimeout(S.noteTimer);
    if (!n) return;
    n.textContent = "";
    n.className = (n === els.note ? "conn-dict-note" : "") + (warn ? " cd-warn" : "");
    if (!text) { n.hidden = true; return; }
    n.appendChild(make("span", { text: text }));
    if (settings) {
      var go = make("button", { type: "button", text: "Open System Settings" });
      go.addEventListener("click", function (ev) { if (trusted(ev)) post({ type: "openSettings" }); });
      n.appendChild(go);
    }
    n.hidden = false;
    // A timed note that ends while hands-free is on gives the hint back: the hint says how to stop, so it stays for as long as the mic is open.
    if (seconds) S.noteTimer = setTimeout(function () { n.hidden = true; if (S.hands) showHint(); }, seconds * 1000);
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
    S.mirror = m; S.mirrorBox = b;
    placeMirror(b);
    // A press may last minutes (hands-free): the mirror follows the box when the window is resized, the box is scrolled by hand, or the page (or a panel the box sits in) scrolls.
    S.onResize = function () { var bb = S.mirrorBox; if (bb && S.mirror) placeMirror(bb); };
    S.onScroll = function () { var bb = S.mirrorBox; if (bb && S.mirror) { S.mirror.scrollTop = bb.scrollTop; S.mirror.scrollLeft = bb.scrollLeft; } };
    S.onPageScroll = function () { var bb = S.mirrorBox; if (bb && S.mirror && bb.isConnected) placeMirror(bb); };
    window.addEventListener("resize", S.onResize);
    window.addEventListener("scroll", S.onPageScroll, true);
    b.addEventListener("scroll", S.onScroll);
    // ... and the light or dark scheme changing under a press that is on for minutes: the mirror and the caret take the box's colour again.
    if (typeof matchMedia === "function") {
      S.scheme = matchMedia("(prefers-color-scheme: dark)");
      S.onScheme = function () {
        var bb = S.mirrorBox;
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
    var b = S.mirrorBox;
    S.mirrorBox = null;
    if (S.onResize) { window.removeEventListener("resize", S.onResize); S.onResize = null; }
    if (S.onPageScroll) { window.removeEventListener("scroll", S.onPageScroll, true); S.onPageScroll = null; }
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
    // The page drew the box again under a press (the sheet does after a pick): the words go into its new copy, which holds what the page saved of them, and the mirror moves over it.
    if (S.mirror && S.mirrorBox !== b) {
      if (S.blocked) S.blocked.removeEventListener("beforeinput", block, true);
      b.addEventListener("beforeinput", block, true); S.blocked = b;
      startMirror(b);
      // The mic, the note and the cards were in the old copy's card: they come back beside the new one, in the state the press is in (the new note is empty, so a hands-free hint that was on show is drawn again).
      mountAt(b);
      if (S.hands && S.handsHint) showHint();
    }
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
    if (S.phase !== "idle") return false;
    // The box this press is for: the one whose mic was pressed, else the registered box that has the focus, else the page's own box.
    var b = S.pending && S.pending.isConnected && Date.now() - S.pendingAt < 5000 ? S.pending : (focusedBox() || defaultBox());
    S.pending = null;
    if (!b) { note("Click in a text box first, then dictate.", true, 4); return false; }
    if (b.readOnly || b.disabled) {
      mountAt(b);
      note(entryOf(b).kind === "message" ? "The message box is busy right now." : "This box cannot take words right now.", true, 4);
      return false;
    }
    settle();
    closeCards();
    S.target = b; S.slot = slotOf(b);
    mountAt(b);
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
    b.addEventListener("beforeinput", block, true); S.blocked = b;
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
    if (S.blocked) { S.blocked.removeEventListener("beforeinput", block, true); S.blocked = null; }
    stopMirror();
    if (cancelled && b) {
      b.value = S.before + S.after;
      try { b.setSelectionRange(S.before.length, S.before.length); } catch (e) { /* no selection */ }
      fire(b);
    }
    S.phase = "idle";
    setHands(false);
    paintChrome();
    postReady();
  }

  function land(text, press) {
    var b = box(), handed = false;
    finishPress(false);
    if (!b) {
      // The box left the page before its words arrived (and the page did not draw it again): the page's own box takes them, with a note; a page with none says so and keeps nothing.
      var d = text ? defaultBox() : null;
      if (!d || d.readOnly || d.disabled) { if (text) note("The box closed before your words arrived, so they were not kept.", true, 8); return; }
      b = d; handed = true;
      S.target = d; S.slot = slotOf(d);
      mountAt(d);
      anchor(d);
    }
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
    if (handed) note("The box closed. Your words went into the message box.", false, 6);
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
    if (e.press !== S.landedPress || !stillThere() || !els.cards || !els.cards.isConnected) return;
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
      // This mic belongs to the box beside it: a press that starts from it goes into that box (a stale choice is dropped after a few seconds).
      if (S.phase === "idle") { S.pending = els.at; S.pendingAt = Date.now(); }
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

  // Hands-free is on for minutes, so the page's own Enter key and its Send and Add buttons can be reached while it is. They would send what the box holds so far, and this script would
  // then write its words back into the emptied box. While hands-free is on they stop the dictation and keep its words instead, and nothing is sent (press them again to send).
  // Registered once, on the window, in the capture phase, so they run before the page's own handlers. Which buttons send is the box's kind (`send` in `BOXES`).
  function wireWindow() {
    if (S.windowWired) return;
    S.windowWired = true;
    window.addEventListener("keydown", function (e) {
      if (S.hands && trusted(e) && e.key === "Enter" && !e.isComposing && e.target === box()) { e.preventDefault(); e.stopPropagation(); post({ type: "finish" }); }
    }, true);
    window.addEventListener("click", function (e) {
      var t = S.target && entryOf(S.target);
      if (S.hands && t && t.send && trusted(e) && e.target && e.target.closest && e.target.closest(t.send)) { e.preventDefault(); e.stopPropagation(); post({ type: "finish" }); }
    }, true);
    // Escape ends a press and throws its words away.
    window.addEventListener("keydown", function (e) {
      if (trusted(e) && e.key === "Escape" && (S.phase === "preparing" || S.phase === "listening")) { e.preventDefault(); e.stopPropagation(); post({ type: "cancel" }); finishPress(true); }
    }, true);
  }

  function once(node) {
    if (!S.bound) return true;
    if (S.bound.has(node)) return false;
    S.bound.add(node);
    return true;
  }

  // What a box needs once: its edit settles on Enter, on leaving the box (with the window still active), on its page's send buttons and at the next press; anything the owner changes
  // while a suggestion is waiting makes the suggestion stale, and a real edit is what the replacement table may learn from.
  function bindBox(b, e) {
    wireWindow();
    if (e.send) document.querySelectorAll(e.send).forEach(function (n) {
      if (once(n)) n.addEventListener("pointerdown", function (ev) { if (trusted(ev)) settle(); }, true);
    });
    if (!once(b)) return;
    b.addEventListener("keydown", function (ev) { if (trusted(ev) && ev.key === "Enter" && !ev.isComposing) settle(); }, true);
    b.addEventListener("focusout", function (ev) { if (trusted(ev) && document.hasFocus()) settle(); });
    b.addEventListener("input", function (ev) {
      if (S.internal) return;
      clearUndo();
      if (trusted(ev)) S.edited = true;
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
          // A press with no box to go into (the page has none, or none has the focus) is cancelled at once, rather than leaving the microphone open behind a page that says nothing about it.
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
            if (e.note) note(e.note, !!e.warn, e.settings === true ? 0 : e.warn ? 8 : 4, e.settings === true);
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

  // The message box is part of the page's own markup, so it is there once the page has loaded; later arrivals (a page that draws it late) are caught when the box is first used. Another
  // registered box gets its mic when it gets the focus. Conn is told whether a press has anywhere to go (`postReady`), on load and as the focus moves.
  mount();
  window.addEventListener("DOMContentLoaded", function () { mount(); postReady(); });
  window.addEventListener("load", function () { mount(); postReady(); });
  document.addEventListener("focusin", function (ev) {
    if (S.phase === "idle") {
      var t = ev.target;
      if (entryOf(t) && visible(t)) mountAt(t); else mount();
    }
    postReady();
  }, true);
  document.addEventListener("focusout", function () { setTimeout(postReady, 0); }, true);
  // A box that appears without the focus (the board opens its message box with a card) is noticed after the click that opened it: two one-shot looks, never a timer while idle.
  document.addEventListener("click", function () { clearTimeout(S.readyTimer); setTimeout(postReady, 0); S.readyTimer = setTimeout(postReady, 400); }, true);
  post({ type: "hello" });
  postReady();
})();
