// The reader's own script for an HTML file shown in the Documents view's frame (htmlframe.js). The server (api.js) adds it to the end of every HTML page it serves to a frame, and the hosted
// copy's page adds it to the text it hands its worker; it is no part of the reader page. A sandboxed frame is another origin to the page, which cannot see what is selected in it, so
// this tells the page: the selected words, the heading above them, where they are in the frame and which page of the file the frame shows, in one postMessage to the parent, and nothing else.
// It reads nothing of the reader (the frame has no origin of its own to reach it by) and the file's own scripts can send the same message: that only fills the user's own comment box.
// Shown by itself in a tab (Open alone) there is no parent, and it does nothing. Plain ES5, so that no browser the reader runs in needs a newer one for it.
(function () {
  var reader = window.parent;
  if (!reader || reader === window) return;
  var KIND = "reader-html-selection";
  var MAX_TEXT = 2000, MAX_HEADING = 200, MAX_PAGE = 1000, SETTLE = 120;
  var HEADINGS = "h1,h2,h3,h4,h5,h6,[role=heading]";
  var timer = 0, moving = 0, pressed = false, live = false, last = "";

  var post = function (message) { try { reader.postMessage(message, "*"); } catch (e) { /* nobody to tell */ } };
  // Words cleaned the way the reader cleans a quote: control characters and runs of space become one space.
  var clean = function (text, max) { return String(text).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max); };
  // A text field of the file is the file's own, not words of the page.
  var typing = function (el) { return !!el && (/^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName) || el.isContentEditable === true); };
  var begins = function (heading, node) { return heading === node || (heading.compareDocumentPosition(node) & 4) !== 0; };

  // The nearest heading at or above where the selection starts: the headings in document order, so the last one that begins before the start is found by halving.
  // A heading with no words, or not drawn (display: none), is passed over for the one above it. "" when there is none.
  var sectionAt = function (range) {
    var node = range.startContainer, list = document.querySelectorAll(HEADINGS), low = 0, high = list.length, i, text;
    if (node.nodeType === 1) node = node.childNodes[range.startOffset] || node.lastChild || node;
    while (low < high) { i = (low + high) >> 1; if (begins(list[i], node)) low = i + 1; else high = i; }
    for (i = low - 1; i >= 0; i--) {
      text = clean(list[i].textContent, MAX_HEADING);
      if (text && list[i].getClientRects().length) return text;
    }
    return "";
  };

  // What is selected now, or null: { reader, text, section, page, rect: [left, top, right, bottom] in this frame's own pixels }.
  var read = function () {
    var selection = window.getSelection();
    if (!selection || !selection.rangeCount || selection.isCollapsed || typing(document.activeElement)) return null;
    var text = clean(selection.toString().slice(0, MAX_TEXT * 4), MAX_TEXT);
    if (!text) return null;
    var range = selection.getRangeAt(0), box = range.getBoundingClientRect();
    return { reader: KIND, text: text, section: sectionAt(range), page: String(location.pathname).slice(0, MAX_PAGE), rect: [box.left, box.top, box.right, box.bottom].map(function (n) { return Math.round(n); }) };
  };

  // Tells the reader when the selection, its place or its words changed, and once when it went. Not while the mouse is down: a drag is not settled.
  var report = function () {
    timer = 0;
    var message = read();
    if (message && pressed) return;
    if (!message) { if (live) { live = false; last = ""; post({ reader: KIND, text: "" }); } return; }
    var now = [message.text, message.section, message.page, message.rect.join(",")].join("|");
    if (live && now === last) return;
    live = true; last = now;
    post(message);
  };
  var soon = function (ms) { clearTimeout(timer); timer = setTimeout(report, ms); };
  // A selection that scrolls or resizes with the page moves in the frame: its place is said again, once a frame.
  var follow = function () { if (live && !moving) moving = requestAnimationFrame(function () { moving = 0; report(); }); };

  document.addEventListener("selectionchange", function () { soon(SETTLE); });
  window.addEventListener("mousedown", function (e) { if (e.button === 0) pressed = true; }, true);
  window.addEventListener("mouseup", function () { pressed = false; soon(0); }, true);
  // A button released outside the frame, or a context menu that took the release, leaves "pressed" on: the next move with no button down ends it.
  window.addEventListener("mousemove", function (e) { if (pressed && e.buttons === 0) { pressed = false; soon(0); } }, true);
  window.addEventListener("blur", function () { pressed = false; });
  window.addEventListener("keyup", function (e) { if (e.shiftKey || /^(Arrow|Home$|End$|Page)/.test(e.key)) soon(0); }, true);
  window.addEventListener("scroll", follow, true);
  window.addEventListener("resize", follow);
  // Cmd+Enter (Ctrl+Enter off the Mac) with words selected is "Comment on this", as in a markdown file: the key goes to the frame, not the page, so the frame says it was pressed.
  window.addEventListener("keydown", function (e) {
    if (e.key !== "Enter" || !(e.metaKey || e.ctrlKey) || e.shiftKey || e.altKey || e.isComposing || e.repeat || typing(e.target)) return;
    var message = read();
    if (!message) return;
    message.comment = true;
    e.preventDefault();
    post(message);
  }, true);
})();
