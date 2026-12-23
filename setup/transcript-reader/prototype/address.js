  // ---------------------------------------------------------------- the page's address (address.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script. Pure functions, so address.test.js runs them without a page.
  // The address names a conversation, and either a document in it or a message in it (fromLink: the address a link in a reply carries):
  //   #s=<session id, or its first characters>                 the conversation
  //   #s=<session>&d=<document id, 10 hex>                     the conversation's Documents view on that file ("<machine>.<10 hex>" for a file of another machine)
  //   #s=<session>&m=<turn id, or its first 6 to 64 characters> the conversation, scrolled to that turn's reply (its message when it has none)
  // The turn id is ex.uid, the session log's own record id for the turn (build_prototype.turn_id): it never changes however the page is
  // rebuilt or the turns move, which a position would. message_link.py writes these addresses; the page also writes #s= (and &d=) itself.
  const address = (() => {
    const FORM = /^#s=([0-9a-f-]+)(?:&d=((?:[a-z][a-z0-9-]{0,15}\.)?[0-9a-f]{10}))?(?:&m=([0-9A-Za-z_-]{6,64}))?$/;
    // { session, doc, message } (the parts the hash has, the rest null), or null when the hash is not an address.
    // A hash naming both a document and a message is not one: the two views are different places.
    const parse = hash => {
      const found = FORM.exec(hash || "");
      if (!found || (found[2] && found[3])) return null;
      return { session: found[1], doc: found[2] || null, message: found[3] || null };
    };
    // The hash for { session, doc, message }; a part left out is left off. The session is cut to 8 characters, as the page always has, unless `whole` asks for all of it
    // (a conversation of another machine).
    const build = ({ session, doc, message, whole }) => "#s=" + (whole ? String(session) : String(session).slice(0, 8)) + (doc ? "&d=" + doc : "") + (message ? "&m=" + message : "");
    // The index of the turn an id names: the turn whose uid is exactly the id, else the first whose uid starts with it, else -1.
    // A turn with no uid (a page built before turns had them) is never named.
    const find = (exchanges, id) => {
      if (!Array.isArray(exchanges) || typeof id !== "string" || !id) return -1;
      const exact = exchanges.findIndex(e => e && e.uid === id);
      return exact >= 0 ? exact : exchanges.findIndex(e => e && typeof e.uid === "string" && e.uid.startsWith(id));
    };
    // The part of a turn an address points at: its reply, or its message when it has no reply.
    const part = ex => ex && ex.reply ? "reply" : "in";
    // Where the reader's server serves this page (tailnet.js HOME, message_link.py PAGE_PATH): the path message_link.py writes (another machine's session: the lite page's on this Mac).
    const PAGE_PATH = "/setup/transcript-reader/out/prototype.html";
    const LITE_PATH = "/setup/transcript-reader/out/live/index.html";
    // Whether a host name is one the reader itself answers on: loopback, a Tailscale address (100.64.0.0/10) or a machine's Tailscale name (*.ts.net).
    // The same three kinds live.js counts as served, so a reply's link can name the reader by any of its addresses.
    const readerHost = host => {
      const name = String(host || "").toLowerCase();
      if (name === "localhost" || name === "127.0.0.1" || name === "[::1]") return true;
      const ip = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(name);
      if (ip) return ip.slice(1).every(n => Number(n) <= 255) && Number(ip[1]) === 100 && Number(ip[2]) >= 64 && Number(ip[2]) <= 127;
      return /^[a-z0-9-]+(\.[a-z0-9-]+)*\.ts\.net$/.test(name);
    };
    // The hash of a link in a reply that names THIS reader's own page by one of its addresses (message_link.py writes the local one and the tailnet one),
    // or null for any other link. Opened as a link it would load the page again from that address, which the page's own server refuses when the address
    // is not the one this page was opened on (another site, to a browser: a Tailscale address and a Tailscale name, localhost and 127.0.0.1); the page
    // takes the hash and switches in place instead, as for an address pasted into the tab. Only http(s), only the reader's page path (on the lite page, the lite page's own path too), only a host the
    // reader answers on, no query, no user name, and only a hash that is an address: anything else is a link like any other.
    const fromLink = (href, base) => {
      let here, url;
      try { here = new URL(base); url = new URL(String(href), here); } catch (e) { return null; }
      if (url.protocol !== "http:" && url.protocol !== "https:") return null;
      const page = url.pathname === PAGE_PATH || (url.pathname === LITE_PATH && here.pathname === LITE_PATH);
      if (!page || url.search || url.username || url.password || !readerHost(url.hostname)) return null;
      return parse(url.hash) ? url.hash : null;
    };
    return { parse, build, find, part, fromLink, readerHost, PAGE_PATH };
  })();
