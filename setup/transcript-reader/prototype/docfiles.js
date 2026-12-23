  // ---------------------------------------------------------------- documents list (docfiles.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script, after find.js.
  // How the Documents tab lists a conversation's files: folder groups (or, for a leader's conversation, task groups), a find box and a type filter. Pure functions of the
  // entries (each { id, at, index }, in the order sessionDocuments gives: the longest unnamed first) and of data.documents, so
  // docfiles.test.js runs them without a page.
  const docfiles = (() => {
    const SINGLE = "·single";  // the key of the group that holds the files that are alone in their folder
    const kindOf = doc => (doc && doc.kind) || "md";
    // The kind an icon is drawn for: a note says why the file is not shown, and a file that may hold secrets keeps its own icon (as it has in the folder list).
    const iconKind = doc => { const k = kindOf(doc); return k === "note" && doc.why === "secret" ? "secret" : k; };
    const segments = dir => String(dir || "").replace(/^~(\/|$)/, "").split("/").filter(s => s && s !== ".");
    // A folder named for what it holds says little by itself (three conversations each have a "context"), so it keeps its parent.
    const GENERIC = /^(context|data|handoffs|docs|src|planning|assets|reviews|prds|prototypes|demo|notes|reports|baseline|firstmate)$/i;
    const generic = segs => segs.length > 1 && GENERIC.test(segs[segs.length - 1]);
    // A task's worktree is deep and says the same thing every time: ~/.treehouse/<home>/<n>/ shows as ~/…/.
    const shorten = dir => dir.replace(/^~\/\.treehouse\/[^/]+\/\d+\//, "~/…/");
    const clipLeft = (text, max) => text.length > max ? "…" + text.slice(text.length - max + 1) : text;
    const root = dir => String(dir || "").startsWith("~") ? "~" : "";
    // The folder's own name: what a group is called.
    function title(dir) {
      const segs = segments(dir);
      if (!segs.length) return root(dir) || "/";
      return generic(segs) ? segs[segs.length - 2] + "/" + segs[segs.length - 1] : segs[segs.length - 1];
    }
    // The folders above the one title names, clipped from the left to <max> characters: what tells two folders with one name apart.
    function above(dir, max = 40) {
      const segs = segments(dir);
      const up = segs.slice(0, Math.max(0, segs.length - (generic(segs) ? 2 : 1)));
      return clipLeft(shorten(root(dir) + "/" + up.join("/")), max);
    }
    // Where a file is, clipped from the left (the end of a path is the part that tells folders apart).
    const tail = (dir, max = 44) => clipLeft(shorten(String(dir || "")), max);

    // The entries' folders, as groups: a folder with two or more of the entries is a group named by the folder, newest group first;
    // a file alone in its folder joins one last group, "Single files", so a long run of folders with one file each is one fold.
    // Within a group the newest-named file is first.
    function groups(entries, docs) {
      const order = new Map(entries.map((e, i) => [e.id, i]));
      const recent = (a, b) => (b.at || 0) - (a.at || 0) || order.get(b.id) - order.get(a.id);
      const byDir = new Map();
      for (const e of entries) {
        const dir = docs[e.id].dir;
        if (!byDir.has(dir)) byDir.set(dir, []);
        byDir.get(dir).push(e);
      }
      const many = [], alone = [];
      for (const [dir, files] of byDir) {
        if (files.length > 1) many.push({ key: dir, dir, single: false, files: files.sort(recent) });
        else alone.push(files[0]);
      }
      many.sort((a, b) => recent(a.files[0], b.files[0]));
      const out = many.map(g => ({ ...g, at: g.files[0].at }));
      if (alone.length) { alone.sort(recent); out.push({ key: SINGLE, dir: null, single: true, files: alone, at: alone[0].at }); }
      return out;
    }
    // ------------------------------------------------------------ by task (a leader's conversation only)
    // A leader is a conversation run in a Firstmate home. Its tasks are the folders of the home's data/: a task's files are the files in
    // data/<task id>/ (any depth), and its title and state come from the home's backlog (session.leader = { dir: the home as a document's
    // folder is shown, tasks: { id: { title, state, more } } }). A file in no task folder is in the group "Other files".
    const OTHER = "·other";
    const isLeader = session => Boolean(session && session.leader && session.leader.dir);
    // The grouping a conversation's list uses, from the choice kept in the browser (null, or anything but "folder", means by task): by task
    // only for a leader's conversation, by folder for every other whatever was chosen.
    const pref = stored => stored === "folder" ? "folder" : "task";
    const mode = (session, stored) => isLeader(session) && pref(stored) === "task" ? "task" : "folder";
    // The task folder a document's folder is in (its id), or null: the first folder under the home's data/.
    function taskOf(dir, leader) {
      if (!leader || !leader.dir) return null;
      const root = leader.dir + "/data/", d = String(dir || "");
      return d.startsWith(root) ? d.slice(root.length).split("/")[0] || null : null;
    }
    // The folders below the task's own, where the file is ("" when it is directly in the task folder).
    function inside(dir, leader) {
      const id = taskOf(dir, leader);
      return id ? String(dir).slice(leader.dir.length + "/data/".length + id.length + 1) : "";
    }
    // The task a file is in. A leader's task folders are on its own machine (<leader.machine>, none for this one's): another machine can hold the same path, and its file is in no task.
    const taskFor = (doc, leader) => (doc.machine || null) === ((leader && leader.machine) || null) ? taskOf(doc.dir, leader) : null;
    function task(id, leader) {
      const t = (leader.tasks && leader.tasks[id]) || {};
      return { id, title: t.title || id, state: t.state || "", known: Boolean(t.title), more: t.more || 0 };
    }
    // What a find matches besides the name and the folder: the task's id and title.
    function taskText(doc, leader) {
      const id = taskFor(doc, leader);
      if (!id) return "";
      const t = task(id, leader);
      return t.id + " " + t.title;
    }
    // The line under a file's name in a list of matches: its task and the folder in it, or its folder when it is in none.
    function where(doc, leader, max = 30) {
      const id = taskFor(doc, leader);
      if (!id) return tail(doc.dir, max);
      const t = task(id, leader), sub = inside(doc.dir, leader);
      return t.id + (t.title !== t.id ? " · " + t.title : "") + (sub ? " · " + sub : "");
    }
    // The entries' tasks, as groups: each task with a file in the entries is a group, the one with the newest file first, whatever its state (a
    // backlog keeps rows In flight that were parked weeks ago, and a task finished today is what a person looks for); the files in no task are
    // one last group. Within a group the newest file is first.
    function taskGroups(entries, docs, leader) {
      const order = new Map(entries.map((e, i) => [e.id, i]));
      const recent = (a, b) => (b.at || 0) - (a.at || 0) || order.get(b.id) - order.get(a.id);
      const byTask = new Map();
      for (const e of entries) {
        const key = taskFor(docs[e.id], leader) || OTHER;
        if (!byTask.has(key)) byTask.set(key, []);
        byTask.get(key).push(e);
      }
      const out = [];
      for (const [key, files] of byTask) {
        files.sort(recent);
        const other = key === OTHER, info = other ? null : task(key, leader);
        out.push({ key, task: info, other, single: false, dir: null, files, at: files[0].at });
      }
      return out.sort((a, b) => (a.other ? 1 : 0) - (b.other ? 1 : 0) || (b.at || 0) - (a.at || 0) || (a.key < b.key ? -1 : 1));
    }

    // Which groups start open: the newest folder's (on a screen with room for the list beside a file), and the one holding <current>
    // when a person has just opened a file from outside the list. On a phone the list starts folded, so the first screen is the whole set.
    function opened(list, current, wide) {
      const open = new Set();
      if (wide && list.length) open.add(list[0].key);
      if (current) { const home = list.find(g => g.files.some(f => f.id === current)); if (home) open.add(home.key); }
      return open;
    }
    const words = query => String(query || "").toLowerCase().split(/\s+/).filter(Boolean);
    // Whether a query or a type is narrowing the list (the page then shows matches as one list, not folders).
    const narrowing = (query, kind) => words(query).length > 0 || (kind || "all") !== "all";
    // How many of the entries each type holds, and all of them. The types: md, html, image, code (a source file, shown with colours), text (any other text file) and note (a file the
    // view does not show: binary, too big, or one that may hold secrets).
    function counts(entries, docs) {
      const n = { all: entries.length, md: 0, html: 0, image: 0, code: 0, text: 0, note: 0 };
      for (const e of entries) { const k = kindOf(docs[e.id]); n[k in n ? k : "md"] += 1; }
      return n;
    }
    // The entries a query and a type leave, newest first: every word must be in the file's name or its folder, in any order.
    // <extra>, when given, is a function of a document that adds words to what is searched (the By task view adds the task's id and title).
    function find(entries, docs, query, kind = "all", extra = null) {
      const ws = words(query);
      const order = new Map(entries.map((e, i) => [e.id, i]));
      return entries.filter(e => {
        const d = docs[e.id];
        if (kind !== "all" && kindOf(d) !== kind) return false;
        const text = (d.name + " " + d.dir + (extra ? " " + extra(d) : "")).toLowerCase();
        return ws.every(w => text.includes(w));
      }).sort((a, b) => (b.at || 0) - (a.at || 0) || order.get(b.id) - order.get(a.id));
    }
    // Where the query's words are in <text>, as [start, end) ranges that do not overlap, in order: the page marks them.
    function marks(text, query) {
      const ws = words(query), low = text.toLowerCase(), hits = [];
      if (!ws.length || low.length !== text.length) return hits;  // a letter that lowers to two characters moves every offset after it: no marks
      for (const w of ws) for (let i = low.indexOf(w); i >= 0; i = low.indexOf(w, i + w.length)) hits.push([i, i + w.length]);
      hits.sort((a, b) => a[0] - b[0] || b[1] - a[1]);
      const out = [];
      for (const [s, e] of hits) {
        const last = out[out.length - 1];
        if (last && s <= last[1]) last[1] = Math.max(last[1], e); else out.push([s, e]);
      }
      return out;
    }
    // A document's contents list above it (a phone, a narrow window) is opened by a tap and closed by one, and the page draws itself again with
    // every build while an agent writes. The list is a new element each time, so what the owner chose is kept here, by document: a list opened
    // stays open through every redraw until it is closed or an item is chosen, and another document starts folded. <beside> is the wide layout,
    // where the list is always open and nothing is learned from it.
    function tocKeeper() {
      let key = null, open = false;
      return {
        opened(k, beside) { if (k !== key) { key = k; open = false; } return Boolean(beside) || open; },
        set(k, value) { if (k === key) open = Boolean(value); },
      };
    }
    // The expanded Documents view (wide windows): the file takes the width and the panel beside it shows the file browser or the contents. Both
    // choices are the owner's and are kept in the browser; the panel shows the contents by default, and only for a file that has a contents list.
    const expandedPref = stored => stored === "1";
    const sidePref = stored => stored === "files" ? "files" : "contents";
    const sideShows = (want, hasContents) => want === "contents" && hasContents ? "contents" : "files";
    // Browsing the open file's folder (Files > Folder): a second way to the files, beside the groups. Which of the two the panel shows is the owner's and is kept in the browser;
    // the groups are the default. The folder shown is the one the open file is in, as the server lists it (dir-list), and the pure parts are here.
    const viewPref = stored => stored === "folder" ? "folder" : "groups";
    // The folder a document is in, from its full path (the page's `dir` is the ~ form, which a server cannot be asked for); "" for a document with no path.
    const folderOf = doc => {
      const p = doc && typeof doc.path === "string" ? doc.path : "";
      const at = p.lastIndexOf("/");
      return p.startsWith("/") && at > 0 ? p.slice(0, at) : "";
    };
    const joinPath = (dir, name) => String(dir).replace(/\/+$/, "") + "/" + name;
    // The rows of a folder, as the server sent them (folders first, then the files): what each is, where it is and what a click does. `current` is the full path of the file on screen.
    function folderRows(listing, current) {
      return ((listing && listing.entries) || []).map(e => {
        const path = joinPath(listing.path, e.name);
        return { key: path, name: e.name, kind: e.kind, path, size: e.size || 0, mtime: e.mtime || 0, dir: e.kind === "dir", current: e.kind !== "dir" && path === current };
      });
    }
    // The row above the entries: a way up to the folder's parent, named for it ("Go up to plan"); none at the top of the home folder or of a temp folder.
    const upRow = listing => listing && listing.parent ? { path: listing.parent, label: "Go up to " + (listing.parent_name || listing.parent) } : null;
    // The folder's path as the line above the rows shows it: the ~ form with a closing slash, as a folder is written.
    const folderLine = listing => !listing ? "" : (listing.shown === "/" || listing.shown === "~" ? listing.shown : String(listing.shown || listing.path).replace(/\/+$/, "")) + (listing.shown === "/" ? "" : "/");
    // What the count line under it says: every file in the folder is counted, whatever its kind.
    function folderCount(listing) {
      const rows = (listing && listing.entries) || [];
      const dirs = rows.filter(e => e.kind === "dir").length, files = rows.length - dirs;
      const part = (n, one, many) => `${n} ${n === 1 ? one : many}`;
      if (!rows.length) return "Nothing in this folder";
      return [dirs ? part(dirs, "folder", "folders") : "", files ? part(files, "file", "files") : ""].filter(Boolean).join(", ") + (listing.truncated ? " shown, there are more" : "");
    }
    // ------------------------------------------------------------ Files > Folder: the search box and the pinned folders
    // The most the server takes of a search (foldersearch.js: MAX_QUERY, MAX_WORDS): a box that holds more says so itself instead of asking.
    const FIND_MAX_LETTERS = 80, FIND_MAX_WORDS = 5;
    // What the search box has to run: { run, text, hint }. Nothing typed (or only spaces) is no search; more than the server takes is a hint and no request.
    function findInput(typed) {
      const text = String(typed == null ? "" : typed).trim();
      if (!text) return { run: false, text: "", hint: "" };
      if (text.length > FIND_MAX_LETTERS || text.split(/\s+/).length > FIND_MAX_WORDS) return { run: false, text, hint: `Use at most ${FIND_MAX_WORDS} words and ${FIND_MAX_LETTERS} letters.` };
      return { run: true, text, hint: "" };
    }
    // The folder a path is in ("" for the root or a path with no slash).
    const parentOf = p => { const s = String(p || ""), at = s.replace(/\/+$/, "").lastIndexOf("/"); return at > 0 ? s.slice(0, at) : at === 0 && s.length > 1 ? "/" : ""; };
    // The rows of the matches the server sent (best first): what each is, where it is and what a click does. A folder is gone into; a file is opened with the folder it is in.
    function foundRows(answer) {
      return ((answer && answer.results) || []).map(r => ({ key: r.path, name: r.name, kind: r.kind, path: r.path, dir: r.kind === "dir", where: r.where || "", parent: parentOf(r.path) }));
    }
    // The line under a match: the folders between the folder searched and the match, or that it is in the folder searched itself.
    const foundWhere = row => row.where || "in this folder";
    // The count line over the matches ("" when there are none: the line that says nothing is named so is the count).
    function findCount(answer) {
      const n = ((answer && answer.results) || []).length;
      if (!n) return "";
      return `${n} ${n === 1 ? "match" : "matches"}` + (answer.truncated ? " shown, there are more" : "");
    }
    // What a search that could not look at everything says, under the count (and nothing when it did).
    const findNote = answer => answer && answer.partial ? "This folder is very big, so only part of it was searched. Add more of the name, or go into a smaller folder." : "";
    // The line of an empty result: what was looked for and where.
    const findEmpty = (text, folderName) => `Nothing is named \u201c${text}\u201d under ${folderName || "this folder"}.`;
    // The box's own words: what it searches.
    const findPlaceholder = name => name ? `Search inside ${name}` : "Search this folder";
    // The pinned folders whose name has every word typed (the search box also finds a folder pinned elsewhere): in the order they were pinned.
    function pinMatches(pins, typed) {
      const ws = String(typed || "").toLowerCase().split(/\s+/).filter(Boolean);
      if (!ws.length) return pins || [];
      return (pins || []).filter(p => { const name = String(p.name || "").toLowerCase(); return ws.every(w => name.includes(w)); });
    }
    // What the pin list says of a pinned folder that is not there as it was (the server looked at it when it sent the list): "" when it is fine (or slow to answer: a tap tries it).
    function pinNote(state) {
      if (state === "gone") return "Not there any more";
      if (state === "blocked") return "The reader cannot open this folder";
      return "";
    }
    // The rows of the pinned folders: what each is and what a tap does. `current` is the folder on screen. A folder that is gone or blocked is not opened by a tap (it can be unpinned).
    function pinRows(pins, current) {
      return (pins || []).map(p => ({ key: p.path, path: p.path, name: p.name || p.path, shown: p.shown || p.path, state: p.state || "ok", note: pinNote(p.state), opens: p.state !== "gone" && p.state !== "blocked", current: p.path === current }));
    }
    // The pin button of the path line: whether the folder on screen is pinned (by its real path, as the server lists it) and what the button says.
    function pinButton(pins, listing) {
      if (!listing || !listing.path) return null;
      const pinned = (pins || []).some(p => p.path === listing.path);
      return { pinned, label: pinned ? "Unpin this folder" : "Pin this folder" };
    }
    // ------------------------------------------------------------ a code or text file, and a file that is not shown
    // A size as a person reads it: bytes under a kilobyte, KB under a megabyte, else MB with a decimal.
    const sizeText = n => n < 1024 ? `${n} ${n === 1 ? "byte" : "bytes"}` : n < 1024 * 1024 ? Math.round(n / 1024) + " KB" : (n / 1024 / 1024).toFixed(1) + " MB";
    // The lines a file is drawn in: carriage returns are line ends like any other (an HTML parser makes them so), so the source is read the same way here and in the box.
    const lines = text => String(text).replace(/\r\n?/g, "\n");
    // How many lines the line numbers count: a closing line end does not start another line. An empty file has none.
    function lineCount(text) {
      const shown = lines(text);
      if (!shown) return 0;
      return shown.split("\n").length - (shown.endsWith("\n") ? 1 : 0);
    }
    // The column of line numbers: 1 to <count>, one per line.
    function gutter(count) {
      const out = new Array(count);
      for (let i = 0; i < count; i += 1) out[i] = i + 1;
      return out.join("\n");
    }
    // The most that is drawn in colours. A highlighter makes six to twenty times the text in markup, and a page of a million tags is slow where it counts (a phone): a bigger file is drawn
    // whole and plain, and the bar says so.
    const COLOUR_MAX = 256 * 1024;
    const coloured = (text, lang) => Boolean(lang) && String(text).length <= COLOUR_MAX;
    // The line numbers a selection covers, as the words a comment names them: "line 12" or "lines 12 to 18". <before> is the source up to the start of the selection and <picked>
    // the selected words, both as drawn (see lines); "" when nothing is selected.
    function lineRange(before, picked) {
      if (!picked) return "";
      const first = String(before).split("\n").length;
      const last = first + (String(picked).replace(/\n$/, "").split("\n").length - 1);
      return first === last ? `line ${first}` : `lines ${first} to ${last}`;
    }
    // What a note says in place of a file the view does not show. <doc> is the document ({ why, size, limit }).
    function noteText(doc) {
      const why = doc && doc.why;
      if (why === "secret") return "This file may hold secrets, so the reader does not show it. Open it in the editor.";
      if (why === "big") {
        const size = sizeText(doc.size || 0), limit = sizeText(doc.limit || 0);
        return size === limit ? `This file is just over the ${limit} the reader shows. Open it in the editor.` : `This file is ${size}, over the ${limit} the reader shows. Open it in the editor.`;
      }
      return "This file is not text, so the reader cannot show it. Open it in the editor.";
    }
    return { viewPref, folderOf, findInput, parentOf, foundRows, foundWhere, findCount, findNote, findEmpty, findPlaceholder, pinMatches, pinNote, pinRows, pinButton, FIND_MAX_LETTERS, FIND_MAX_WORDS, sizeText, lines, lineCount, gutter, COLOUR_MAX, coloured, lineRange, noteText, joinPath, folderRows, upRow, folderLine, folderCount, tocKeeper, expandedPref, sidePref, sideShows, SINGLE, OTHER, kindOf, iconKind, title, above, tail, groups, isLeader, pref, mode, taskOf, inside, task, taskText, where, taskGroups, opened, words, narrowing, counts, find, marks };
  })();
