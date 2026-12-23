  // ---------------------------------------------------------------- the reply queue (replyqueue.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script, after draftstore.js.
  // Served local pages use the reader server's owner-only reply-queue.json. Hosted and file copies keep their existing browser-only queue.
  // The server file and the browser fallback both hold reply ids and times only, never reply text.
  const makeReplyQueue = ({ storage, remote, now = () => Date.now(), hosted = false, days = 14, max = 200, conversations = 100 } = {}) => {
    const PREFIX = hosted ? "tr-hosted-queue:" : "tr-queue:";
    const lifetime = days * 864e5;
    const held = new Map();   // key -> entry the storage did not take: it lives in this page only
    let serverRev = 0;
    let serverQueues = [];
    const listeners = new Set();
    const notify = () => listeners.forEach(fn => { try { fn(); } catch (e) { /* a listener's own trouble */ } });
    const sound = item => Boolean(item) && typeof item === "object" && typeof item.key === "string" && item.key.length > 0 && item.key.length <= 200
      && Number.isFinite(item.at) && Number.isFinite(item.queued);
    const serverConv = id => typeof id === "string" && /^[0-9A-Za-z_-]{1,64}$/.test(id);
    const serverItem = item => sound(item) && /^[0-9A-Za-z_-]{8,80}:reply$/.test(item.key);
    const alive = item => now() - item.queued < lifetime;
    const localReadEntry = id => {
      const key = PREFIX + id;
      let entry = null, fromStorage = false;
      try { const raw = storage && storage.getItem(key); if (raw !== null && raw !== undefined) { entry = JSON.parse(raw); fromStorage = true; } } catch (e) { entry = null; }
      if (!fromStorage && held.has(key)) entry = held.get(key);
      return entry && typeof entry === "object" && Array.isArray(entry.items) ? entry : null;
    };
    const serverReadEntry = id => serverQueues.find(queue => queue && queue.conv === id) || null;
    const readEntry = id => remote ? serverReadEntry(id) : localReadEntry(id);
    const itemsOf = id => {
      const entry = readEntry(id);
      return entry ? entry.items.filter(item => sound(item) && alive(item)) : [];
    };
    const writeEntry = (id, items) => {
      const key = PREFIX + id;
      if (!items.length) { held.delete(key); try { if (storage) storage.removeItem(key); } catch (e) { /* nothing kept */ } return; }
      const value = { items, at: now() };
      try { storage.setItem(key, JSON.stringify(value)); held.delete(key); } catch (e) { held.set(key, value); }
    };
    const serverAdopt = saved => {
      if (!saved || !Number.isInteger(saved.rev) || !Array.isArray(saved.queues)) throw new Error("The server returned an invalid reply queue.");
      serverRev = saved.rev;
      serverQueues = saved.queues.filter(queue => queue && typeof queue.conv === "string" && Array.isArray(queue.items)).map(queue => ({
        conv: queue.conv, items: queue.items.filter(sound), at: Number.isFinite(queue.at) ? queue.at : 0,
      }));
      return saved;
    };
    const serverChange = async body => serverAdopt(await remote.change(body));
    const legacyQueues = () => {
      if (!storage) return [];
      const ids = [];
      try { for (let i = 0; i < storage.length; i++) { const key = storage.key(i); if (key && key.startsWith(PREFIX)) ids.push(key.slice(PREFIX.length)); } } catch (e) { return []; }
      return ids.map(id => {
        const entry = localReadEntry(id);
        return { conv: id, items: entry ? entry.items.filter(item => serverItem(item) && alive(item)) : [], at: entry && Number.isFinite(entry.at) ? entry.at : now() };
      }).filter(queue => serverConv(queue.conv) && queue.items.length).sort((a, b) => a.at - b.at).slice(-conversations);
    };
    const clearLegacy = () => {
      if (!storage) return;
      const keys = [];
      try { for (let i = 0; i < storage.length; i++) { const key = storage.key(i); if (key && key.startsWith(PREFIX)) keys.push(key); } } catch (e) { return; }
      for (const key of keys) { try { storage.removeItem(key); } catch (e) { /* migration is complete on the server */ } }
    };
    const items = ids => {
      const seen = new Map();
      for (const id of ids || []) for (const item of itemsOf(id)) {
        const have = seen.get(item.key);
        if (!have || item.queued < have.queued) seen.set(item.key, { key: item.key, at: item.at, queued: item.queued });
      }
      return [...seen.values()].sort((a, b) => a.at - b.at || a.queued - b.queued || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
    };
    const settle = (home, ids, list) => { for (const id of ids) if (id !== home) writeEntry(id, []); writeEntry(home, list); };
    const remoteAdd = async (home, ids, item) => {
      const list = items(ids);
      if (list.some(x => x.key === item.key)) return false;
      if (list.length >= max) throw new Error(`The queue holds ${max} replies already: mark some Done first.`);
      const next = { key: item.key, at: item.at, queued: Number.isFinite(item.queued) ? item.queued : now() };
      if (!sound(next)) throw new Error("That reply cannot be queued.");
      const saved = await serverChange({ op: "add", conv: home, ids, key: next.key, at: next.at, queued: next.queued });
      return Boolean(saved.added);
    };
    const remoteRemove = async (home, ids, key) => {
      const before = items(ids).find(item => item.key === key) || null;
      if (!before) return null;
      const saved = await serverChange({ op: "remove", conv: home, ids, key });
      return saved.removed || before;
    };
    const remoteClear = async (home, ids) => {
      const before = items(ids);
      if (!before.length) return [];
      const saved = await serverChange({ op: "clear", conv: home, ids });
      return saved.cleared || before;
    };
    const remoteRestore = async (home, ids, back) => {
      const list = items(ids), have = new Set(list.map(item => item.key));
      const added = back.filter(item => sound(item) && !have.has(item.key));
      if (!added.length) return 0;
      if (list.length + added.length > max) throw new Error(`The queue holds ${max} replies already: mark some Done first.`);
      const saved = await serverChange({ op: "restore", conv: home, ids, items: added });
      return Number.isFinite(saved.restored) ? saved.restored : added.length;
    };
    const api = {
      prefix: PREFIX,
      items,
      has: (ids, key) => items(ids).some(item => item.key === key),
      count: ids => items(ids).length,
      signature: ids => items(ids).map(item => item.key).join("|"),
      async load() {
        if (!remote) return;
        serverAdopt(await remote.list());
        const waiting = legacyQueues();
        if (waiting.length) serverAdopt(await remote.change({ op: "import", queues: waiting }));
        // The server has answered and accepted any live entries. Remove empty, expired and malformed legacy keys too.
        clearLegacy();
        notify();
      },
      async refresh(stamp) {
        if (!remote || (stamp != null && stamp === serverRev)) return;
        serverAdopt(await remote.list());
        notify();
      },
      onChange: fn => listeners.add(fn),
      add(home, ids, item) {
        if (remote) return remoteAdd(home, ids, item);
        const list = items(ids);
        if (list.some(x => x.key === item.key)) return false;
        if (list.length >= max) throw new Error(`The queue holds ${max} replies already: mark some Done first.`);
        const next = { key: item.key, at: item.at, queued: Number.isFinite(item.queued) ? item.queued : now() };
        if (!sound(next)) throw new Error("That reply cannot be queued.");
        settle(home, ids, [...list, next]);
        return true;
      },
      remove(home, ids, key) {
        if (remote) return remoteRemove(home, ids, key);
        const list = items(ids), at = list.findIndex(item => item.key === key);
        if (at < 0) return null;
        const [gone] = list.splice(at, 1);
        settle(home, ids, list);
        return gone;
      },
      clear(home, ids) {
        if (remote) return remoteClear(home, ids);
        const list = items(ids);
        settle(home, ids, []);
        return list;
      },
      restore(home, ids, back) {
        if (remote) return remoteRestore(home, ids, back);
        const list = items(ids), have = new Set(list.map(item => item.key));
        const added = back.filter(item => sound(item) && !have.has(item.key));
        if (added.length) settle(home, ids, [...list, ...added].slice(0, max));
        return added.length;
      },
      prune() {
        if (remote) return;
        const ids = [];
        try { for (let i = 0; i < storage.length; i++) { const key = storage.key(i); if (key && key.startsWith(PREFIX)) ids.push(key.slice(PREFIX.length)); } } catch (e) { return; }
        const kept = [];
        for (const id of ids) {
          const entry = localReadEntry(id), live = entry ? entry.items.filter(item => sound(item) && alive(item)) : [];
          if (!live.length) writeEntry(id, []);
          else { if (live.length !== entry.items.length) writeEntry(id, live); kept.push({ id, at: Number.isFinite(entry.at) ? entry.at : 0 }); }
        }
        kept.sort((a, b) => a.at - b.at);
        while (kept.length > conversations) writeEntry(kept.shift().id, []);
      },
      // The queue as the conversation on screen can show it. exchanges: the conversation's turns, undefined while it is not loaded; hidden(ex): whether
      // the reply is hidden from this view. Each row is { item, ex, index, state }: "here", "hidden", "gone" or "unloaded".
      rows(list, exchanges, hidden = () => false) {
        const place = new Map();
        if (Array.isArray(exchanges)) exchanges.forEach((ex, index) => { if (ex && ex.uid && ex.reply && !place.has(ex.uid + ":reply")) place.set(ex.uid + ":reply", { ex, index }); });
        const made = list.map(item => {
          if (!Array.isArray(exchanges)) return { item, state: "unloaded" };
          const found = place.get(item.key);
          if (!found) return { item, state: "gone" };
          return { item, ex: found.ex, index: found.index, state: hidden(found.ex) ? "hidden" : "here" };
        });
        return [...made.filter(row => row.state !== "gone"), ...made.filter(row => row.state === "gone")];
      },
      next: rows => rows.find(row => row.state === "here" || row.state === "hidden") || null,
      snippet(text, maxLength = 160) {
        const lines = String(text || "").split("\n").map(line => line.replace(/^[\s#>*\-\d.)|]+/, "").replace(/[*`_]/g, "").trim().replace(/\s+/g, " ")).filter(Boolean);
        const joined = lines.slice(0, 2).join(" · ");
        return !joined ? "(no text)" : joined.length > maxLength ? joined.slice(0, maxLength - 1).trimEnd() + "…" : joined;
      },
    };
    return api;
  };
