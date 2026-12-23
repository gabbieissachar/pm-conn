  // ---------------------------------------------------------------- a passage selected inside an HTML file's frame (htmlselect.js, the reader page and its copies)
  // build_prototype.fill_template pastes this file into the reader page's script. Pure functions, so htmlselect.test.js runs them without a page.
  // The file is shown in a sandboxed frame, which the page cannot look into: htmlframe.js, a script the server adds to the file, posts the selection to the page (the words, the heading above them,
  // their place in the frame and the page's path). The file's own scripts can post the same, so every field is untrusted text here: a string is cleaned and cut, a number must be a number, and
  // nothing is ever put into the page as HTML. A forged message can only fill the user's own comment box; nothing is sent until they press Send.
  const htmlSelect = (() => {
    const KIND = "reader-html-selection";
    const MAX_TEXT = 2000, MAX_SECTION = 200, MAX_PAGE = 300, MAX_COORD = 1e6;
    const clean = (value, max) => typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max) : "";
    const number = value => typeof value === "number" && Number.isFinite(value) ? Math.max(-MAX_COORD, Math.min(MAX_COORD, value)) : null;
    // A frame's message as plain facts, or null when it is not this kind of message at all. { text: "" } says the selection is gone; otherwise
    // { text, section, page, rect: [left, top, right, bottom] | null, comment }: comment is true when the keyboard shortcut was pressed in the frame.
    function read(data) {
      if (!data || typeof data !== "object" || data.reader !== KIND) return null;
      const text = clean(data.text, MAX_TEXT);
      if (!text) return { text: "" };
      const box = Array.isArray(data.rect) && data.rect.length === 4 ? data.rect.map(number) : null;
      return { text, section: clean(data.section, MAX_SECTION), page: typeof data.page === "string" ? data.page.slice(0, MAX_PAGE * 3) : "", rect: box && !box.includes(null) ? box : null, comment: data.comment === true };
    }
    // The page the frame shows, as a path below the folder of the file that was opened: "" for the file itself (or anything that is not a plain path below that folder), else
    // "sub/second.html". entry is the address the frame was given, page the path the frame says it is on. A link in a file can lead the frame to another page beside it.
    function relative(entry, page) {
      if (typeof entry !== "string" || !entry) return "";
      let base;
      try { base = new URL(entry, "http://reader.invalid/").pathname; } catch (e) { return ""; }
      const folder = base.slice(0, base.lastIndexOf("/") + 1);
      if (typeof page !== "string" || page === base || !page.startsWith(folder) || page.length === folder.length) return "";
      let names;
      try { names = page.slice(folder.length).split("/").map(decodeURIComponent); } catch (e) { return ""; }
      if (names.some(name => !name || name === "." || name === ".." || /[\u0000-\u001f\u007f\\/]/.test(name))) return "";
      const path = names.join("/");
      return path.length > MAX_PAGE ? "" : path;
    }
    // Where "Comment on this" goes for a selection in the frame, in page coordinates: { hidden: true } when it is not on screen, else { left, top }.
    //   frame   the frame's box on screen (getBoundingClientRect: after any scaling), layout its own size before scaling (offsetWidth, offsetHeight),
    //   rect    the selection in the frame's own pixels, button the button's size, view the window's width and scroll { width, scrollX, scrollY }.
    // Under the end of the selection when it fits inside the frame, else above its start, else along the frame's bottom edge (a selection longer than the frame).
    function place({ frame, layout, rect, button, view }) {
      const scale = layout && layout.width > 0 ? frame.width / layout.width : 1;
      const left = frame.left + rect[0] * scale, top = frame.top + rect[1] * scale, right = frame.left + rect[2] * scale, bottom = frame.top + rect[3] * scale;
      const frameRight = frame.left + frame.width, frameBottom = frame.top + frame.height;
      if (bottom < frame.top || top > frameBottom || right < frame.left || left > frameRight) return { hidden: true };
      const GAP = 6;
      let y = bottom + GAP;
      if (y + button.height > frameBottom - 2) {
        const above = top - GAP - button.height;
        y = above >= frame.top + 2 ? above : Math.max(frame.top + 2, frameBottom - button.height - GAP);
      }
      const x = Math.max(8, Math.min(Math.max(left, frame.left), view.width - button.width - 8));
      return { left: x + view.scrollX, top: y + view.scrollY };
    }
    return { KIND, read, relative, place };
  })();
