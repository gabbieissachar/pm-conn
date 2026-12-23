// Conn's Editor draws a markdown file with this (README "Markdown files in the Editor"). `ConnCore.MarkdownRenderer` loads the vendored markdown-it
// (setup/transcript-reader/prototype/vendor/markdown-it.min.js, copied beside this file in the app bundle) and then this file into a JavaScriptCore context,
// so there is no DOM here: a Swift test runs exactly what the app runs, and so does a vm sandbox in node.
//
// What comes out is markup for the page in page.html. It is built so that nothing in a document can reach out on its own:
//   - raw HTML is never passed on: a tag shows as the text it is (only <br> and comments are understood, and an <img> is drawn by the image rule below);
//   - every attribute value is escaped by markdown-it's own escaper, and every address is classified here (the page and Conn act on the class, never on the text);
//   - a link opens only when it is a web address, a mail address, an in-page anchor or a path (a path opens in Conn, a web address in the browser);
//     anything else (javascript:, data:, custom schemes) is plain words with the address on hover;
//   - an image is drawn only when it is a local file (served by Conn's own conn-doc: scheme, never by path), an inline data: image, or a remote one the person asks
//     for with a click: a remote image is a placeholder with its host and a button, and no address is fetched without that click.
(function (global) {
  "use strict";
  const md = global.markdownit({ html: true, linkify: true, breaks: false, typographer: false });
  // Only an address that names its scheme links; a bare "notes.md" or "a.b" is not a web address.
  md.linkify.set({ fuzzyLink: false, fuzzyEmail: false, fuzzyIP: false });
  // Every destination is kept as written: classify() below decides what each one is.
  md.validateLink = () => true;
  md.normalizeLink = href => href;
  md.normalizeLinkText = text => text;
  const escape = md.utils.escapeHtml;

  const SCHEME = /^([a-zA-Z][a-zA-Z0-9+.-]*):/;
  const DATA_IMAGE = /^data:image\/(png|jpe?g|gif|webp|avif|bmp|x-icon);base64,[A-Za-z0-9+\/=\s]*$/i;
  const MAX_FRONT_MATTER_LINES = 200;
  const MAX_ALT = 300;

  const decode = s => { try { return decodeURIComponent(s); } catch (e) { return s; } };

  // What a destination is. kind: anchor (in this page), web, mail, file (a path, relative to the document or absolute), dead (not followed).
  function classify(raw) {
    const s = String(raw).trim();
    if (!s) return { kind: "dead" };
    if (s[0] === "#") return { kind: "anchor", frag: decode(s.slice(1)) };
    if (s.startsWith("//")) return { kind: "dead" };
    const m = SCHEME.exec(s);
    if (m) {
      const scheme = m[1].toLowerCase();
      if (scheme === "http" || scheme === "https") return { kind: /^https?:\/\/[^\s/?#]+/i.test(s) ? "web" : "dead", url: s };
      if (scheme === "mailto") return { kind: "mail", url: s };
      if (scheme === "file") {
        const rest = s.replace(/^file:\/\/(localhost)?/i, "");
        return rest.startsWith("/") ? split(rest) : { kind: "dead" };
      }
      return { kind: "dead" };
    }
    return split(s);
  }
  function split(s) {
    const hash = s.indexOf("#");
    let path = hash < 0 ? s : s.slice(0, hash);
    const frag = hash < 0 ? "" : s.slice(hash + 1);
    const q = path.indexOf("?");
    if (q >= 0) path = path.slice(0, q);
    path = decode(path);
    if (!path || /[\u0000-\u001f\u007f]/.test(path)) return { kind: "dead" };
    return { kind: "file", path, frag: decode(frag) };
  }

  // ---------------------------------------------------------------- headings

  // The id a heading gets, the way GitHub makes it (so a link written for GitHub works): lower case, anything but letters, digits, marks, hyphens, underscores and
  // spaces dropped, each space a hyphen. A repeat gets -1, -2.
  function slugify(text) {
    return text.toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, "").replace(/ /g, "-");
  }
  // What a run of inline tokens reads as: words without markers, code as written, an image as its description, a break as a space.
  function inlineText(children) {
    let out = "";
    for (const c of children || []) {
      if (c.type === "text" || c.type === "code_inline") out += c.content;
      else if (c.type === "image") out += c.content || "";
      else if (c.type === "softbreak" || c.type === "hardbreak") out += " ";
      else if (c.type === "html_inline") out += /^<br\s*\/?>$/i.test(c.content) ? " " : /^<!--[\s\S]*-->$/.test(c.content) ? "" : c.content;
    }
    return out.replace(/\s+/g, " ").trim();
  }

  // ---------------------------------------------------------------- images and links

  function localImageURL(env, path) { return `conn-doc://${env.token}/file?p=${encodeURIComponent(path)}`; }
  function remoteImageURL(env, url) { return `conn-doc://${env.token}/remote?u=${encodeURIComponent(url)}`; }
  function hostOf(url) { const m = /^https?:\/\/([^\s/?#]+)/i.exec(url); return m ? m[1].replace(/^[^@]*@/, "") : ""; }

  // The markup for one image, or null when the address is not one an image is drawn from (the caller then shows the description as words).
  function imageHTML(env, src, alt, title, width) {
    const c = classify(src), s = String(src).trim();
    const a = escape(String(alt || "").slice(0, MAX_ALT)), t = title ? ` title="${escape(title)}"` : "";
    const w = width && /^\d{1,4}$/.test(String(width)) ? ` width="${Number(width)}"` : "";
    if (DATA_IMAGE.test(s)) return `<img class="md-img" src="${escape(s.replace(/\s+/g, ""))}" alt="${a}"${t}${w}>`;
    if (c.kind === "web") {
      // The whole address (without a user name) is the tooltip: the line shows only the host, and a click fetches the address, not the host.
      const shown = c.url.replace(/^(https?:\/\/)[^\/?#@]*@/i, "$1").slice(0, 300);
      return `<span class="md-remote" title="${escape(shown)}" data-src="${escape(remoteImageURL(env, c.url))}" data-url="${escape(c.url)}" data-alt="${a}"${w}>`
        + `<span class="md-remote-text">Remote image from ${escape(hostOf(c.url))}${a ? ": " + a : ""}</span>`
        + `<button type="button" class="md-remote-load">Load image</button></span>`;
    }
    if (c.kind === "file") {
      return `<img class="md-img" loading="lazy" src="${escape(localImageURL(env, c.path))}" data-path="${escape(c.path)}" alt="${a}"${t}${w}>`;
    }
    return null;
  }

  // ---------------------------------------------------------------- the rules

  const token = (state, type, tag, nesting) => new state.Token(type, tag, nesting);
  const rawToken = (state, html) => { const t = token(state, "conn_raw", "", 0); t.content = html; return t; };

  // The html of a raw HTML run, which is never passed on: <br> is a break, a comment is nothing, an <img> goes through the image rule, the rest shows as text.
  const IMG_TAG = /^<img\s+([^>]*?)\/?>$/i;
  const ATTR = /([a-zA-Z-]+)\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+))/g;
  function imgFromTag(env, tag) {
    const m = IMG_TAG.exec(tag);
    if (!m) return null;
    const attrs = {};
    let a;
    ATTR.lastIndex = 0;
    while ((a = ATTR.exec(m[1]))) attrs[a[1].toLowerCase()] = a[3] !== undefined ? a[3] : a[4] !== undefined ? a[4] : a[5];
    if (!attrs.src) return null;
    return imageHTML(env, decodeEntities(attrs.src), decodeEntities(attrs.alt || ""), "", attrs.width);
  }
  function decodeEntities(s) { return md.utils.unescapeAll(s); }
  const PIECE = /<!--[\s\S]*?-->|<br\s*\/?>|<img\s[^>]*>/gi;
  function rawHTML(env, content) {
    let out = "", last = 0, m;
    PIECE.lastIndex = 0;
    while ((m = PIECE.exec(content))) {
      out += escape(content.slice(last, m.index));
      const piece = m[0];
      if (piece.startsWith("<!--")) { /* a comment draws nothing */ }
      else if (/^<br/i.test(piece)) out += "<br>";
      else out += imgFromTag(env, piece) || escape(piece);
      last = m.index + piece.length;
    }
    return out + escape(content.slice(last));
  }

  md.renderer.rules.conn_raw = (tokens, i) => tokens[i].content;
  md.renderer.rules.html_inline = (tokens, i, options, env) => rawHTML(env, tokens[i].content);
  md.renderer.rules.html_block = (tokens, i, options, env) => {
    const body = rawHTML(env, tokens[i].content.replace(/\n$/, ""));
    if (!body.trim()) return "";
    const line = tokens[i].map ? ` data-line="${tokens[i].map[0] + env.offset}"` : "";
    return /^\s*(<br>\s*)+$/.test(body) ? body + "\n" : `<p class="md-rawhtml"${line}>${body}</p>\n`;
  };

  // A code block in a box with a label and a Copy button (the page wires the button). A leading blank line is doubled because an HTML parser drops the first newline of a pre.
  function codeBox(label, code, line) {
    const body = code.replace(/\n$/, "");
    return `<div class="md-code"${line === undefined ? "" : ` data-line="${line}"`}><div class="md-code-bar"><span class="md-code-lang">${escape(label)}</span>`
      + `<button type="button" class="md-copy" title="Copy this code" aria-label="Copy this code">Copy</button></div>`
      + `<pre><code>${body.startsWith("\n") ? "\n" : ""}${escape(body)}</code></pre></div>\n`;
  }
  md.renderer.rules.fence = (tokens, i, options, env) => {
    const t = tokens[i];
    return codeBox((t.info.trim().match(/^[\w+#.-]*/) || [""])[0], t.content, t.map ? t.map[0] + env.offset : undefined);
  };
  md.renderer.rules.code_block = (tokens, i, options, env) => codeBox("", tokens[i].content, tokens[i].map ? tokens[i].map[0] + env.offset : undefined);
  md.renderer.rules.table_open = (tokens, i, options, env) => `<div class="md-table"${tokens[i].map ? ` data-line="${tokens[i].map[0] + env.offset}"` : ""}><table>\n`;
  md.renderer.rules.table_close = () => "</table></div>\n";

  md.core.ruler.push("conn", state => {
    const env = state.env, tokens = state.tokens;
    const taken = new Set(), counts = new Map();
    // GitHub's repeat rule: the second "Notes" is notes-1, the third notes-2; an id a heading really wrote is never handed out twice.
    const uniqueId = base => {
      let id = base, n = counts.get(base) || 0;
      while (taken.has(id)) { n += 1; id = `${base}-${n}`; }
      counts.set(base, n);
      taken.add(id);
      return id;
    };
    env.headings = [];
    tokens.forEach((t, i) => {
      // Where a top-level block starts in the file, so the view can be put at the line the Source view is at (and back).
      if (t.level === 0 && t.map && t.nesting >= 0 && t.type !== "fence" && t.type !== "code_block" && t.type !== "html_block" && t.type !== "table_open") t.attrSet("data-line", String(t.map[0] + env.offset));
      if (t.type === "th_open" || t.type === "td_open") {
        const style = t.attrGet("style"), align = style && /text-align:\s*(left|center|right)/.exec(style);
        t.attrs = (t.attrs || []).filter(a => a[0] !== "style");
        if (align) t.attrJoin("class", "a-" + align[1]);
      }
      if (t.type === "heading_open") {
        const level = Number(t.tag.slice(1)), text = inlineText(tokens[i + 1].children);
        const id = uniqueId(slugify(text) || "section");
        t.attrSet("id", id);
        env.headings.push({ id, level, text, line: t.map ? t.map[0] + env.offset : 0 });
      }
      if (t.type !== "inline" || !t.children) return;
      // A task item: "[ ] text" or "[x] text" as the first words of a list item.
      const item = tokens[i - 1] && tokens[i - 1].type === "paragraph_open" && tokens[i - 2] && tokens[i - 2].type === "list_item_open" ? tokens[i - 2] : null;
      const first = t.children[0], task = item && first && first.type === "text" && /^\[([ xX])\]\s+/.exec(first.content);
      if (task) {
        first.content = first.content.slice(task[0].length);
        item.attrJoin("class", "md-task");
        t.children.unshift(rawToken(state, `<input type="checkbox" class="md-check" disabled${task[1] === " " ? "" : " checked"}> `));
      }
      t.children = inlineTokens(state, env, t.children);
    });
    // A list holding task items is marked, so the page can take the bullets off it.
    for (let i = 0; i < tokens.length; i += 1) {
      if (tokens[i].type === "list_item_open" && /\bmd-task\b/.test(tokens[i].attrGet("class") || "")) {
        for (let j = i - 1; j >= 0; j -= 1) {
          if ((tokens[j].type === "bullet_list_open" || tokens[j].type === "ordered_list_open") && tokens[j].level === tokens[i].level - 1) { if (!/\bmd-tasks\b/.test(tokens[j].attrGet("class") || "")) tokens[j].attrJoin("class", "md-tasks"); break; }
        }
      }
    }
  });

  // Links and images of one inline run.
  function inlineTokens(state, env, children) {
    const out = [];
    const dead = [];
    for (const c of children) {
      if (c.type === "link_open") {
        const href = c.attrGet("href") || "", k = classify(href), title = c.attrGet("title");
        if (k.kind === "dead") {
          const s = token(state, "link_open", "span", 1);
          s.attrs = [["class", "md-dead"], ["title", href]];
          out.push(s); dead.push(true);
        } else {
          const a = token(state, "link_open", "a", 1);
          a.attrs = [["href", href], ["data-kind", k.kind]];
          if (k.kind === "file") { a.attrs.push(["data-path", k.path]); if (k.frag) a.attrs.push(["data-frag", k.frag]); }
          if (k.kind === "anchor") a.attrs.push(["data-frag", k.frag]);
          a.attrs.push(["title", title || href]);
          out.push(a); dead.push(false);
        }
      } else if (c.type === "link_close") {
        const wasDead = dead.pop();
        out.push(token(state, "link_close", wasDead ? "span" : "a", -1));
      } else if (c.type === "image") {
        const html = imageHTML(env, c.attrGet("src") || "", c.content, c.attrGet("title"));
        if (html) out.push(rawToken(state, html));
        else { const s = rawToken(state, `<span class="md-dead" title="${escape(c.attrGet("src") || "")}">${escape(c.content || "image")}</span>`); out.push(s); }
      } else out.push(c);
    }
    return out;
  }

  // ---------------------------------------------------------------- front matter

  // The lines of a YAML front matter block at the very start of the file, or null. The first line is `---`, the block ends at the next `---` (or `...`), and its
  // first non-blank line reads as a key (a file that opens with a rule and has another later is not one).
  function frontMatter(lines) {
    if (!lines.length || lines[0].trim() !== "---") return null;
    const limit = Math.min(lines.length, MAX_FRONT_MATTER_LINES);
    for (let n = 1; n < limit; n += 1) {
      const l = lines[n].trim();
      if (l === "---" || l === "...") {
        const body = lines.slice(1, n);
        const firstLine = body.find(x => x.trim() !== "");
        if (firstLine === undefined || !/^[\w"'.][^:]*:(\s|$)/.test(firstLine)) return null;
        return { text: body.join("\n"), end: n + 1 };
      }
    }
    return null;
  }

  // render(text, { token }) -> { html, headings: [{ id, level, text, line }], frontLines }. `token` names the document's conn-doc: address space (images).
  function render(text, opts) {
    opts = opts || {};
    const source = String(text).replace(/\r\n?/g, "\n");
    const lines = source.split("\n");
    const front = frontMatter(lines);
    const env = { token: String(opts.token || "t"), offset: front ? front.end : 0, headings: [] };
    let head = "";
    if (front) {
      const count = front.text === "" ? 0 : front.text.split("\n").length;
      head = `<details class="md-front"${count <= 20 ? " open" : ""} data-line="0"><summary>Front matter</summary><pre><code>${escape(front.text)}</code></pre></details>\n`;
    }
    const html = head + md.render(front ? lines.slice(front.end).join("\n") : source, env);
    return { html, headings: env.headings, frontLines: front ? front.end : 0 };
  }

  global.connMarkdown = { render: (text, opts) => JSON.stringify(render(text, opts)), renderObject: render, slugify, classify };
})(globalThis);
