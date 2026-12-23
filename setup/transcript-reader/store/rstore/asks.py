"""Open asks in the store (S2b; README, "Open asks in the store").

The reader's builder decides which replies still wait for the captain: `build_prototype.mark_asks` over a conversation's whole chain of sessions (the sessions a
pane ran across /clear or a restart), then the typed-ask overlay (`typed_asks.annotate_exchanges`, behind its own flag) and the glance feed's record of the
result (`build_prototype.conversation_summary`). This module runs those same functions over the turns the store already holds, as `builder.py` runs the builder's
own `derive` for the turns, so an ask the builder calls open is open here for the same reason and a difference the parity job finds (asks_parity.py) is a bug in the
chain or in the ingest, never a second opinion about what an ask is.

What it adds, and what it leaves to the builder:
  * the chain. The builder finds a conversation's sessions from log heads, a pane-label cache and handoff files. The store has the pane's session history
    (`bindings`) and its own links, so a chain here is: the store's `clear` and `pane_successor` links, else the session the same pane ran just before (a restart
    within `RESTART_WINDOW`, the builder's own number). A conversation the store cannot chain stops at the session it can reach; the parity job says so.
  * what the turn rows do not keep. The typed-ask code reads the lines a turn's tool output printed (`typed_lines.scan`); the ingest keeps them in `turn_lines`.
  * the table `ask_state` (one row per conversation, the glance record), `ask_chain` (which sessions a conversation holds), and the feed `open-asks.json`.

A conversation is derived again only when its basis changes (the sessions' turn rows, the builder's rules, the typed flag); the typed overlay reads files, so a
conversation that carries a typed record is also derived again every `TYPED_RECHECK_S`.
"""

from __future__ import annotations

import functools
import hashlib
import json
import os
import time
from pathlib import Path

from . import builder, db

bp = builder.bp
import build_questionnaire  # noqa: E402  (the answer sheet's parser, which mark_sheets reads: loaded here so its bytes are the ones the stamp is made of)
import typed_asks  # noqa: E402  (the reader's typed-ask reading: builder.py has put the prototype folder on the path)
import typed_lines  # noqa: E402

RESTART_WINDOW = bp.RESTART_WINDOW   # seconds from the old session's last write to the new one's first, for a restart in the same pane
CHAIN_LIMIT = 40                     # build_prototype.MERGED_CHAIN_LIMIT: the most sessions one conversation holds
TYPED_RECHECK_S = 30.0
OLDER_THAN_S = 24 * 3600             # api.js OLDER_THAN_MS: an ask over a day old is "older" in the feed
MAX_ASK_LINES = 3
MAX_TAGS = 8
FEED_NAME = "open-asks.json"
PARITY_KEEP_DAYS = 30
FEED_VERSION = 1
KINDS_LINK = ("clear", "pane_successor")
TURN_COLUMNS = "idx, uid, source, kind, label, input, at, absorbed, reply, reply_at, reply_words, tools, verdict, rule, ask_lines"


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


# ------------------------------------------------------------------------------------------------------------------------------- the chain

def _session(conn, session_id: str):
    """This machine's session of that id: another machine's (`machines.py`) is part of no conversation here, as none of its panes can be answered."""
    return conn.execute("SELECT session_id, harness, kind, cwd, first_at, last_at, current_source_id FROM sessions WHERE session_id = ? AND machine = ''", (session_id,)).fetchone()


def _pane_of(conn, session_id: str, *, first: bool):
    """The pane the store bound the session to (the first binding, or the last): (herdr_session, life, pane_id, valid_from, valid_to), or None."""
    return conn.execute(
        "SELECT herdr_session, life, pane_id, valid_from, valid_to FROM bindings WHERE session_id = ? ORDER BY valid_from " + ("ASC" if first else "DESC") + " LIMIT 1",
        (session_id,)).fetchone()


CLEAR_LATE_S = 5      # build_prototype.cleared_from: the log of the folder written at most this long after the clear still ended with it
CLEAR_EARLY_S = 120   # and the one the clear left was written at most this long before it
LATE_LINK_S = bp.LATE_LINK_WINDOW   # a session of the same pane whose last record is up to this long before the clear is the one it left


CLEAR_COMMAND = "<command-name>/clear</command-name>"
HEAD_RECORDS = bp.HEAD_RECORDS


def clear_time(conn, session_id: str) -> float | None:
    """When the session opened with the /clear command, None when it did not open that way. The builder's `cleared_at`: of the first HEAD_RECORDS records, the first
    message of the person's that is not a tool result, a meta note or a local command's output must be the command; a session that opens with anything else did not start
    with a clear, whatever it quotes later."""
    # (of the source the session is read from: two copies of a log that diverged each hold the first records, and read together they are each there twice)
    for row in conn.execute("SELECT role, is_meta, text, at FROM events WHERE session_id = ? AND source_id = (SELECT current_source_id FROM sessions WHERE session_id = ?) "
                            "ORDER BY offset LIMIT ?", (session_id, session_id, HEAD_RECORDS)):
        text = (row["text"] or "").strip()
        if row["role"] != "user" or not text:
            continue
        if CLEAR_COMMAND in text:
            return row["at"]
        if not row["is_meta"] and not text.startswith("<local-command"):
            return None
    return None


def cleared_from(conn, mine) -> str | None:
    """The session a /clear left. The pane's own history first (the builder's `pane_cleared_from`): of the other sessions the same pane ran, the one whose last record
    is nearest before the clear, no more than LATE_LINK_S before it (people clear when they return); then the folder (`nearest(logs_in(path.parent), 5)`): of the
    other sessions of the same folder, the one last written nearest to the clear, no more than CLEAR_EARLY_S before it and CLEAR_LATE_S after."""
    at = clear_time(conn, mine["session_id"])
    if at is None:
        return None
    pane = _pane_of(conn, mine["session_id"], first=True)
    if pane is not None:
        best = None
        for row in conn.execute(
                "SELECT DISTINCT s.session_id, s.last_at FROM bindings b JOIN sessions s ON s.session_id = b.session_id WHERE b.herdr_session = ? AND b.life = ? AND b.pane_id = ? "
                "AND s.machine = '' AND s.session_id <> ? AND s.harness = 'claude' AND s.kind = 'session' AND s.last_at BETWEEN ? AND ?",
                (pane["herdr_session"], pane["life"], pane["pane_id"], mine["session_id"], at - LATE_LINK_S, at + 30)):
            gap = abs(at - row["last_at"])
            if best is None or gap < best[0]:
                best = (gap, row["session_id"])
        if best:
            return best[1]
    if not mine["cwd"]:
        return None
    best = None
    for row in conn.execute("SELECT session_id, last_at FROM sessions WHERE cwd = ? AND machine = '' AND harness = 'claude' AND kind = 'session' AND session_id <> ? AND last_at BETWEEN ? AND ?",
                            (mine["cwd"], mine["session_id"], at - CLEAR_EARLY_S, at + CLEAR_LATE_S)):
        gap = abs(at - row["last_at"])
        if best is None or gap < best[0]:
            best = (gap, row["session_id"])
    return best[1] if best else None


def predecessor(conn, session_id: str) -> str | None:
    """The session this one continues: a `clear` or `pane_successor` link the store made; else, for a session that opened with /clear, the session of the same folder
    the clear left; else the session the same pane ran before it when Claude started again in that pane soon after (the builder's `restarted`: within RESTART_WINDOW
    of the old session's last record)."""
    mine = _session(conn, session_id)
    if mine is None or mine["harness"] != "claude" or mine["kind"] != "session":
        return None
    linked = conn.execute("SELECT l.from_session FROM links l JOIN sessions s ON s.session_id = l.from_session "
                          "WHERE l.to_session = ? AND l.kind IN ('clear', 'pane_successor') AND s.kind = 'session' AND s.machine = '' ORDER BY l.at DESC LIMIT 1", (session_id,)).fetchone()
    if linked:
        return linked[0]
    if clear_time(conn, session_id) is not None:
        return cleared_from(conn, mine)   # a session that opened with /clear continues the one the clear left, or none: it is not a restart
    pane = _pane_of(conn, session_id, first=True)
    if pane is None or mine["first_at"] is None:
        return None
    before = conn.execute(
        "SELECT b.session_id, s.last_at, s.first_at FROM bindings b JOIN sessions s ON s.session_id = b.session_id "
        "WHERE b.herdr_session = ? AND b.life = ? AND b.pane_id = ? AND b.session_id <> ? AND b.valid_from <= ? AND s.machine = '' AND s.harness = 'claude' AND s.kind = 'session' "
        "ORDER BY b.valid_from DESC", (pane["herdr_session"], pane["life"], pane["pane_id"], session_id, pane["valid_from"])).fetchall()
    for row in before:
        if row["last_at"] is not None and -30 <= mine["first_at"] - row["last_at"] <= RESTART_WINDOW:
            return row["session_id"]
        break   # only the session the pane ran just before this one can be what it restarted from
    return None


def successor(conn, session_id: str) -> str | None:
    """The session that continues this one (predecessor's inverse): a link; else a session of the same folder that opened with /clear right after its last record
    and whose predecessor this is; else the session the same pane ran next when it started within RESTART_WINDOW."""
    mine = _session(conn, session_id)
    if mine is None or mine["harness"] != "claude" or mine["kind"] != "session":
        return None
    linked = conn.execute("SELECT l.to_session FROM links l JOIN sessions s ON s.session_id = l.to_session "
                          "WHERE l.from_session = ? AND l.kind IN ('clear', 'pane_successor') AND s.kind = 'session' AND s.machine = '' ORDER BY l.at DESC LIMIT 1", (session_id,)).fetchone()
    if linked:
        return linked[0]
    if mine["last_at"] is not None:
        candidates: list[str] = []
        pane = _pane_of(conn, session_id, first=False)
        if pane is not None:   # the sessions the pane ran after this one's last record that opened with /clear, soonest first
            candidates += [r[0] for r in conn.execute(
                "SELECT s.session_id FROM bindings b JOIN sessions s ON s.session_id = b.session_id WHERE b.herdr_session = ? AND b.life = ? AND b.pane_id = ? AND s.session_id <> ? AND s.machine = '' "
                "AND s.harness = 'claude' AND s.kind = 'session' AND s.first_at BETWEEN ? AND ? GROUP BY s.session_id ORDER BY s.first_at LIMIT 8",
                (pane["herdr_session"], pane["life"], pane["pane_id"], session_id, mine["last_at"] - 30, mine["last_at"] + LATE_LINK_S + 30))]
        if mine["cwd"]:
            candidates += [r[0] for r in conn.execute(
                "SELECT session_id FROM sessions WHERE cwd = ? AND machine = '' AND harness = 'claude' AND kind = 'session' AND session_id <> ? AND first_at BETWEEN ? AND ? ORDER BY first_at LIMIT 8",
                (mine["cwd"], session_id, mine["last_at"] - CLEAR_LATE_S - 30, mine["last_at"] + CLEAR_EARLY_S + 30))]
        for other in dict.fromkeys(candidates):
            if predecessor(conn, other) == session_id:
                return other
    pane = _pane_of(conn, session_id, first=False)
    if pane is None or mine["last_at"] is None:
        return None
    after = conn.execute(
        "SELECT b.session_id, s.first_at FROM bindings b JOIN sessions s ON s.session_id = b.session_id "
        "WHERE b.herdr_session = ? AND b.life = ? AND b.pane_id = ? AND b.session_id <> ? AND b.valid_from >= ? AND s.machine = '' AND s.harness = 'claude' AND s.kind = 'session' "
        "ORDER BY b.valid_from ASC", (pane["herdr_session"], pane["life"], pane["pane_id"], session_id, pane["valid_from"])).fetchall()
    for row in after:
        if row["first_at"] is not None and -30 <= row["first_at"] - mine["last_at"] <= RESTART_WINDOW and predecessor(conn, row["session_id"]) == session_id:
            return row["session_id"]
        break
    return None


def head_of(conn, session_id: str) -> str:
    """The newest session of the conversation <session_id> is in (the glance feed's `id`)."""
    seen = {session_id}
    head = session_id
    while True:
        after = successor(conn, head)
        if after is None or after in seen:
            return head
        seen.add(after)
        head = after


def chain_of(conn, head: str, limit: int = CHAIN_LIMIT) -> list[str]:
    """The sessions of the conversation whose newest is <head>, oldest first."""
    chain = [head]
    while len(chain) < limit:
        before = predecessor(conn, chain[0])
        if before is None or before in chain:
            break
        chain.insert(0, before)
    return chain


# ------------------------------------------------------------------------------------------------------------------------ the derivation

def _loaded_code() -> str:
    """A digest of the bytes of the code these rules run, read once, when this module is loaded: the builder's rules (`builder.RULES`), the typed overlay, the answer sheet's parser, the
    typed lines' reader and this module. A stamp made from the files on disk at each call could name newer rules than the process runs; made here it names the ones it loaded, and
    `daemon.code_stamp` covers the same files, so a landing that changes any of them restarts the daemon."""
    digest = hashlib.sha1(builder.RULES.encode())
    for path in (typed_asks.__file__, build_questionnaire.__file__, typed_lines.__file__, __file__):
        digest.update(Path(path).read_bytes())
    return digest.hexdigest()


LOADED_CODE = _loaded_code()

ASKS_VERSION = "asks_version"   # `meta` row: counts every change of what `v1_open_asks` says (the Node API's stream watches it: the derivation commits after the ingest it follows)

# What the typed overlay is told, apart from the reader's environment (the daemon's own settings; None: the environment, as the reader reads it).
_TYPED: dict = {"render": None, "prose_off": None, "main_home": None}


def configure(*, typed=None, prose_off=None, main_home=None) -> None:
    """Set what the typed overlay reads from the store's settings instead of the environment: whether it is on (`typed`), the homes whose prose-only asks stop counting
    (`prose_off`) and the reader's main Firstmate home (`main_home`, the reader's `--main-home`)."""
    _TYPED.update(render=typed, prose_off=None if prose_off is None else frozenset(prose_off), main_home=main_home)
    _FLEET.clear()


def typed_settings() -> typed_asks.Settings:
    env = typed_asks.settings()
    return typed_asks.Settings(env.render if _TYPED["render"] is None else bool(_TYPED["render"]), env.prose_off if _TYPED["prose_off"] is None else _TYPED["prose_off"])


def rules_stamp() -> str:
    """What decides the answer besides the turns: the code these rules run (read when it was loaded), whether the typed overlay is on, the homes whose prose asks it silences and
    the extra homes the environment adds to where records are looked for."""
    chosen = typed_settings()
    digest = hashlib.sha1(LOADED_CODE.encode())
    digest.update(f"typed={int(chosen.render)};off={','.join(sorted(chosen.prose_off))};homes={os.environ.get(typed_asks.HOMES_ENV, '')};main={_TYPED['main_home'] or ''}".encode())
    return digest.hexdigest()[:16]


def basis_of(conn, chain: list[str], rules: str) -> str:
    """A digest of what the chain's turn rows stand on: for each session its current source, how many turns and the newest turn row's id, and how far the source's ingest has
    read (`cursor_offset`, `last_ingested`). The ingest rewrites the tail turn as the agent writes it, and SQLite gives the rewritten row the id it had when it was the newest row
    of the table, so the ids alone do not move for a reply that ends the turn the person opened; every ingest of the log moves the other two."""
    digest = hashlib.sha1(rules.encode())
    for session_id in chain:
        row = conn.execute("SELECT s.current_source_id AS source_id, COUNT(t.turn_id) AS n, COALESCE(MAX(t.turn_id), 0) AS newest, "
                           "(SELECT cursor_offset FROM sources WHERE source_id = s.current_source_id) AS cursor, (SELECT last_ingested FROM sources WHERE source_id = s.current_source_id) AS ingested "
                           "FROM sessions s LEFT JOIN turns t ON t.source_id = s.current_source_id WHERE s.session_id = ?", (session_id,)).fetchone()
        digest.update(f"{session_id}:{row['source_id']}:{row['n']}:{row['newest']}:{row['cursor']}:{row['ingested']};".encode() if row else f"{session_id}:-;".encode())
    return digest.hexdigest()[:20]


def _turns(conn, session_id: str) -> tuple[list[dict], dict[int, dict]]:
    """The session's current turns as the builder's exchange dicts (the fields the ask rules read), and the typed lines the ingest kept, by turn index."""
    session = _session(conn, session_id)
    if session is None or session["current_source_id"] is None:
        return [], {}
    exchanges = []
    for row in conn.execute(f"SELECT {TURN_COLUMNS} FROM turns WHERE source_id = ? ORDER BY idx", (session["current_source_id"],)):
        exchange = dict(row)
        exchange["absorbed"] = bool(exchange["absorbed"])
        exchange["ask_lines"] = json.loads(exchange["ask_lines"] or "[]")
        exchange["reply"] = exchange["reply"] or ""
        exchange["input"] = exchange["input"] or ""
        exchange["reply_words"] = exchange["reply_words"] or 0
        exchanges.append(exchange)
    lines = {row["idx"]: json.loads(row["lines"]) for row in conn.execute("SELECT idx, lines FROM turn_lines WHERE source_id = ?", (session["current_source_id"],))}
    return exchanges, lines


def _log(conn, session_id: str) -> Path | None:
    """The log file the session's current turns were read from."""
    row = conn.execute("SELECT src.path FROM sessions s JOIN sources src ON src.source_id = s.current_source_id WHERE s.session_id = ?", (session_id,)).fetchone()
    return Path(row["path"]) if row else None


def _reply_ids(conn, session_id: str) -> set[str]:
    """The ids of the assistant records of the session's current source, from the rows the store holds: its log can be gone."""
    return {row["uuid"] for row in conn.execute("SELECT e.uuid FROM sessions s JOIN events e ON e.source_id = s.current_source_id "
                                                "WHERE s.session_id = ? AND e.kind = 'assistant' AND e.uuid IS NOT NULL", (session_id,))}


def conversation_exchanges(conn, chain: list[str]) -> list[dict]:
    """The chain's turns, oldest first, with a divider at each session change (build_prototype.chain_exchanges). A turn a later session repeats (a background
    session opens with a copy of the parked session's turns, the same record ids) is shown once, in the earlier session's part."""
    exchanges: list[dict] = []
    shown: dict[str, dict] = {}
    for number, session_id in enumerate(chain):
        part, lines = _turns(conn, session_id)
        if number > 0:
            log, earlier_ids = _log(conn, session_id), functools.partial(_reply_ids, conn, chain[number - 1])
            if log:
                bp.cut_copied_replies(part, log, earlier_ids)
                bp.cut_copied_turns(part, log, shown, earlier_ids)
        for exchange in part:
            exchange["_session"] = session_id   # which log holds the turn: the open ask says so, for the scope a request is held to
            found = lines.get(exchange.get("idx"))
            if found:
                exchange["typed_lines"] = found
        shown.update((exchange["uid"], exchange) for exchange in part if exchange.get("uid"))
        if len(chain) > 1:
            ended = number < len(chain) - 1
            divider = bp.new_exchange("session", "cleared" if ended else "current", "", "", None)
            divider["at"] = (_session(conn, session_id) or {"first_at": None})["first_at"]
            bp.finish_exchange(divider)
            part.insert(0, divider)
        exchanges += part
    return exchanges


_FLEET: dict = {}


def fleet() -> tuple[list[dict], dict]:
    """The homes the reader reads and each secondmate's parent, as the builder works them out (`build_prototype.fleet_homes`: the main home, then the registry in its
    `data/secondmates.md`), kept until the registry changes."""
    main = Path(_TYPED["main_home"] or bp.MAIN_HOME).expanduser()
    registry = main / "data" / "secondmates.md"
    try:
        stamp = (main, registry.stat().st_mtime_ns)
    except OSError:
        stamp = (main, None)
    if _FLEET.get("stamp") != stamp:
        _FLEET.update(stamp=stamp, homes=bp.fleet_homes(main))
    return _FLEET["homes"]


def typed_context(conn, chain: list[str]):
    """The typed-ask reading's context for a conversation, as the builder makes it (`thread_session`): the fleet home that holds the newest session's folder (the longest
    match, else main), its parent when it is a secondmate's, and the extra homes the environment names (`typed_asks.record_homes`); the home's id is "main" or the registry's name."""
    chosen = typed_settings()
    if not chosen.render:
        return typed_asks.Context([], chain, None, settings_=chosen)   # the overlay does nothing while it is off: no home is looked up
    head = _session(conn, chain[-1])
    homes, parent_of = fleet()
    home = bp.session_home(homes, (head["cwd"] if head else None) or "")
    return typed_asks.Context(typed_asks.record_homes(home["home"], parent_of.get(home["id"])), chain, home["id"], settings_=chosen)


def derive(conn, chain: list[str]) -> dict:
    """The glance feed's record of the conversation whose chain is <chain>, from the stored turns: `{id, ids, last, wake_at, message_at, open_asks, ask}`, and whether
    a turn of it carries a typed ask record."""
    exchanges = conversation_exchanges(conn, chain)
    bp.mark_asks(exchanges)
    typed_asks.annotate_exchanges(exchanges, typed_context(conn, chain))
    session = {"home": "", "id": chain[-1], "ids": list(chain), "file": "", "where": "", "exchanges": exchanges}
    bp.mark_sheets([session])
    record = bp.conversation_summary(session)[1]
    open_asks = [e for e in exchanges if e.get("verdict") == "needs-you" and (e.get("ask_state") or "open") == "open"]   # conversation_summary's own choice of the ask it shows
    record["ask_session"] = open_asks[-1].get("_session") if open_asks else None
    record["typed"] = any((exchange.get("typed_lines") or {}).get("records") for exchange in exchanges)
    record["turns"] = len(exchanges)
    return record


def _row_values(record: dict) -> dict:
    ask = record.get("ask") or {}
    return {
        "chain": jdump(record["ids"]), "last_at": record["last"], "wake_at": record["wake_at"], "message_at": record["message_at"], "open_asks": record["open_asks"],
        "ask_at": ask.get("at"), "ask_uid": ask.get("uid"), "ask_session": record.get("ask_session"), "ask_lines": jdump(ask.get("lines") or []), "ask_tags": jdump(ask.get("tags") or []),
        "turns": record["turns"], "typed": int(record["typed"]),
    }


def store_conversation(conn, record: dict, basis: str, now: float) -> bool:
    """Write the derived conversation (and the sessions it holds); True when what the feed would say changed. Call inside a write transaction."""
    values = _row_values(record)
    conv_id = record["id"]
    before = conn.execute("SELECT * FROM ask_state WHERE conv_id = ?", (conv_id,)).fetchone()
    changed = before is None or any(before[key] != value for key, value in values.items() if key not in ("turns", "typed", "last_at"))
    conn.execute(
        "INSERT INTO ask_state(conv_id, chain, last_at, wake_at, message_at, open_asks, ask_at, ask_uid, ask_session, ask_lines, ask_tags, turns, typed, basis, derived_at) "
        "VALUES (:conv_id, :chain, :last_at, :wake_at, :message_at, :open_asks, :ask_at, :ask_uid, :ask_session, :ask_lines, :ask_tags, :turns, :typed, :basis, :derived_at) "
        "ON CONFLICT(conv_id) DO UPDATE SET chain = excluded.chain, last_at = excluded.last_at, wake_at = excluded.wake_at, message_at = excluded.message_at, "
        "open_asks = excluded.open_asks, ask_at = excluded.ask_at, ask_uid = excluded.ask_uid, ask_session = excluded.ask_session, ask_lines = excluded.ask_lines, ask_tags = excluded.ask_tags, "
        "turns = excluded.turns, typed = excluded.typed, basis = excluded.basis, derived_at = excluded.derived_at",
        {"conv_id": conv_id, **values, "basis": basis, "derived_at": now})
    conn.execute("DELETE FROM ask_chain WHERE conv_id = ?", (conv_id,))
    conn.executemany("INSERT INTO ask_chain(conv_id, session_id, pos) VALUES (?, ?, ?)", [(conv_id, sid, pos) for pos, sid in enumerate(record["ids"])])
    # A conversation whose head is a session of this longer chain is one conversation now: its own row goes (its ask, if any, is read from this row).
    for (other,) in conn.execute("SELECT DISTINCT conv_id FROM ask_chain WHERE session_id IN (%s) AND conv_id <> ?" % ",".join("?" * len(record["ids"])),
                                 (*record["ids"], conv_id)).fetchall():
        if other in record["ids"]:
            conn.execute("DELETE FROM ask_state WHERE conv_id = ?", (other,))
            conn.execute("DELETE FROM ask_chain WHERE conv_id = ?", (other,))
            changed = True
    if changed:
        db.bump_meta(conn, ASKS_VERSION)
    return changed


def derive_one(conn, session_id: str, *, now: float, rules: str, force: bool = False) -> tuple[str, bool]:
    """Derive the conversation <session_id> is in, when its basis changed. Returns (head, whether the feed's content changed)."""
    mine = _session(conn, session_id)
    if mine is None and conn.execute("SELECT 1 FROM ask_state WHERE conv_id = ? AND conv_id IN (SELECT session_id FROM sessions WHERE machine <> '')", (session_id,)).fetchone():
        with db.transaction(conn):   # a session that moved to another machine: its asks go with it
            conn.execute("DELETE FROM ask_state WHERE conv_id = ?", (session_id,))
            conn.execute("DELETE FROM ask_chain WHERE conv_id = ?", (session_id,))
            db.bump_meta(conn, ASKS_VERSION)
        return session_id, True
    if mine is None or mine["kind"] != "session" or mine["harness"] not in ("claude", "codex", "copilot"):
        return session_id, False   # a sub-agent's file is part of its parent's turns; the builder reads no Pi log
    head = head_of(conn, session_id)
    chain = chain_of(conn, head)
    basis = basis_of(conn, chain, rules)
    have = conn.execute("SELECT basis, typed, derived_at FROM ask_state WHERE conv_id = ?", (head,)).fetchone()
    if have is not None and have["basis"] == basis and not force and not (have["typed"] and typed_settings().render and now - have["derived_at"] >= TYPED_RECHECK_S):
        return head, False
    record = derive(conn, chain)
    with db.transaction(conn):
        changed = store_conversation(conn, record, basis, now)
    return head, changed


def count_error(conn, name: str, error: BaseException, now: float) -> None:
    """One failed derivation, counted (`capture_error/<name>:<error>`) where the daemon's other optional sources count theirs; never raises."""
    try:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        with db.transaction(conn):
            db.bump(conn, "capture_error", f"{name}:{type(error).__name__}", now=now)
    except Exception:  # noqa: BLE001
        pass


TICK_BUDGET_S = 0.25   # what the daemon lets one tick's derivations take (checked between conversations, so the one that crosses it finishes): the rest wait for the next tick


def refresh(conn, session_ids, *, clock=time.time, force: bool = False, budget_s: float | None = None) -> dict:
    """Derive the conversations the named sessions are in. One that fails is counted and left for a retry (`errors`, the sessions that failed): it never stops the others of the call.
    With a budget, the call stops after the conversation that crosses it and names the sessions it did not get to (`left`: the daemon derives them on its next tick, which keeps a start
    that binds seventy panes from holding the loop for seconds); the first one is always derived. Returns how many were looked at, whether any open ask changed, the failures and what is left."""
    started = now = clock()
    rules = rules_stamp()
    heads: dict[str, None] = {}
    changed = 0
    errors: list[tuple[str, str]] = []
    left: list[str] = []
    for position, session_id in enumerate(session_ids):
        if budget_s is not None and position > 0 and clock() - started >= budget_s:
            left = list(session_ids[position:])
            break
        try:
            head, did = derive_one(conn, session_id, now=now, rules=rules, force=force)
        except Exception as error:  # noqa: BLE001 - one conversation the rules cannot read is counted; the rest of the call goes on
            count_error(conn, "asks_derive", error, now)
            errors.append((session_id, type(error).__name__))
            continue
        heads[head] = None
        changed += int(did)
    return {"conversations": len(heads), "changed": changed, "errors": errors, "left": left}


def recent_sessions(conn, now: float, window_days: float, limit: int | None = None) -> list[str]:
    """Sessions (Claude, a session's own log) with a turn in the window, newest first: the ones whose conversations are kept."""
    params: tuple = (now - window_days * 86400,) + ((limit,) if limit else ())
    rows = conn.execute("SELECT session_id FROM sessions WHERE kind = 'session' AND machine = '' AND turn_count > 0 AND COALESCE(last_at, 0) >= ? ORDER BY last_at DESC" + (" LIMIT ?" if limit else ""),
                        params).fetchall()
    return [row[0] for row in rows]


class Sweeper:
    """Brings every conversation of the window up to date after a start or an upgrade: a few at a time, newest first, within a time budget a tick. After that the
    ingest names the sessions that changed (`refresh`), so nothing here looks at an up-to-date conversation again."""

    def __init__(self, conn, window_days: float, clock=time.time):
        self.conn, self.clock = conn, clock
        self.pending = recent_sessions(conn, clock(), window_days)
        self.total = len(self.pending)
        self.rules = rules_stamp()
        self.derived = 0
        self.errors = 0

    @property
    def done(self) -> bool:
        return not self.pending

    def step(self, budget_s: float) -> int:
        """Derive conversations until the budget is spent or none is left; returns how many were derived (an up-to-date one costs a few queries and is not counted)."""
        started = self.clock()
        count = 0
        while self.pending and self.clock() - started < budget_s:
            try:
                _, changed = derive_one(self.conn, self.pending.pop(0), now=self.clock(), rules=self.rules)
            except Exception as error:  # noqa: BLE001 - counted, and the sweep goes on with the next
                count_error(self.conn, "asks_sweep", error, self.clock())
                self.errors += 1
                continue
            count += int(changed)
        self.derived += count
        return count


# ------------------------------------------------------------------------------------------------------------------------------- the feed

def iso(seconds) -> str | None:
    if not isinstance(seconds, (int, float)) or isinstance(seconds, bool) or seconds != seconds or seconds <= 0:
        return None
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(seconds)) + f".{int((seconds % 1) * 1000):03d}Z"


def live_panes(conn) -> dict[str, tuple[str, str]]:
    """session id -> (Herdr session, pane id) for every pane the store has a live binding for (the newest binding when a session is in two)."""
    found: dict[str, tuple[str, str, float]] = {}
    for row in conn.execute("SELECT herdr_session, pane_id, session_id, valid_from FROM v1_live_bindings WHERE session_id IS NOT NULL"):
        have = found.get(row["session_id"])
        if have is None or row["valid_from"] > have[2]:
            found[row["session_id"]] = (row["herdr_session"], row["pane_id"], row["valid_from"])
    return {sid: (herdr, pane) for sid, (herdr, pane, _) in found.items()}


LIVE_CONVERSATIONS = ("SELECT s.* FROM (SELECT DISTINCT c.conv_id FROM bindings b CROSS JOIN ask_chain c ON c.session_id = b.session_id WHERE b.valid_to IS NULL AND b.session_id IS NOT NULL) h "
                      "CROSS JOIN ask_state s ON s.conv_id = h.conv_id WHERE s.open_asks > 0 AND s.ask_at IS NOT NULL")


def build_feed(conn, now: float) -> dict:
    """The open-asks feed (Conn's `OpenAsksFeed`, the open-asks route's shape): one entry for each live pane whose conversation has an open ask, newest first."""
    running = live_panes(conn)
    asks = []
    # Only the conversations a live pane reaches (through its newest session or any session of its chain), found from the panes: the cost of a build follows the number of
    # live panes, not the age of the store (`ask_chain` holds each conversation's newest session too).
    for row in conn.execute(LIVE_CONVERSATIONS):
        ids = json.loads(row["chain"])
        # Herdr names the session its pane runs now, which may be any of the conversation's sessions (a /clear starts a new one).
        pane = next((running[sid] for sid in [row["conv_id"], *reversed(ids)] if sid in running), None)
        if pane is None:
            continue
        asks.append({"pane_id": pane[1], "herdr": pane[0], "session": row["conv_id"], "message": row["ask_uid"] or None,
                     "lines": json.loads(row["ask_lines"])[:MAX_ASK_LINES], "at": iso(row["ask_at"]), "tags": json.loads(row["ask_tags"])[:MAX_TAGS],
                     "older": now - row["ask_at"] > OLDER_THAN_S, "_at": row["ask_at"]})
    asks.sort(key=lambda ask: -ask["_at"])
    taken: set[tuple[str, str]] = set()
    one = []
    for ask in asks:
        key = (ask["herdr"], ask["pane_id"])
        if key in taken:
            continue
        taken.add(key)
        one.append({name: value for name, value in ask.items() if name != "_at"})
    beat = conn.execute("SELECT at, status, lag_s FROM ingest_heartbeat WHERE id = 1").fetchone()
    marks = [{"key": row["mark_key"], "state": row["state"], "at": row["at"], "device": row["device"]}
             for row in conn.execute("SELECT mark_key, state, at, device FROM marks WHERE kind = 'ask_read' ORDER BY at DESC LIMIT 400")]
    return {"status": "ok", "source": "store", "version": FEED_VERSION, "generated_at": iso(now), "as_of": iso(beat["at"]) if beat else None,
            "heartbeat_at": beat["at"] if beat else None, "heartbeat_status": beat["status"] if beat else None, "lag_s": beat["lag_s"] if beat else None,
            "level": conn.execute("SELECT value FROM meta WHERE key = 'additive_level'").fetchone()[0], "asks": one, "marks": marks}


def feed_digest(feed: dict) -> str:
    """What the feed says besides its clock: the asks, the marks, and whether ingest is alive and how far behind (a change of any of them is worth a write)."""
    body = {"asks": feed["asks"], "marks": feed["marks"], "status": feed["heartbeat_status"]}
    return hashlib.sha1(jdump(body).encode()).hexdigest()


class FeedWriter:
    """Writes `open-asks.json` beside the database, atomically and owner-only: when what it says changed, and at least every `refresh_s` so a reader can tell a live
    daemon from a dead one by the feed's own `heartbeat_at`."""

    def __init__(self, path: Path, refresh_s: float = 10.0):
        self.path, self.refresh_s = Path(path), refresh_s
        self.digest: str | None = None
        self.written_at = 0.0

    def tick(self, conn, now: float) -> bool:
        feed = build_feed(conn, now)
        digest = feed_digest(feed)
        if digest == self.digest and now - self.written_at < self.refresh_s:
            return False
        partial = self.path.with_name(f".{self.path.name}.{os.getpid()}.partial")
        fd = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(feed, handle, ensure_ascii=False, separators=(",", ":"))
        os.replace(partial, self.path)
        self.digest, self.written_at = digest, now
        return True


# ------------------------------------------------------------------------------------------------------------------------------- upkeep

def prune(conn, now: float, window_days: float) -> dict:
    """Keep the table to what is wanted: a conversation whose newest log is older than the window and that no live pane reaches goes (it is derived again, by the parity job or a
    change, if it is asked about), and the parity job's runs older than PARITY_KEEP_DAYS with their differences. Returns what was removed."""
    floor = now - window_days * 86400
    live = "SELECT session_id FROM v1_live_bindings WHERE session_id IS NOT NULL"
    with db.transaction(conn):
        stale = [r[0] for r in conn.execute(
            "SELECT s.conv_id FROM ask_state s WHERE COALESCE(s.last_at, 0) < ? AND s.conv_id NOT IN (" + live + ") AND NOT EXISTS "
            "(SELECT 1 FROM ask_chain c JOIN v1_live_bindings b ON b.session_id = c.session_id WHERE c.conv_id = s.conv_id)", (floor,))]
        for start in range(0, len(stale), 500):
            part = stale[start:start + 500]
            marks = ",".join("?" * len(part))
            conn.execute(f"DELETE FROM ask_state WHERE conv_id IN ({marks})", part)
            conn.execute(f"DELETE FROM ask_chain WHERE conv_id IN ({marks})", part)
        old = now - PARITY_KEEP_DAYS * 86400
        conn.execute("DELETE FROM ask_parity_mismatches WHERE run_id IN (SELECT run_id FROM ask_parity_runs WHERE at < ?)", (old,))
        runs = conn.execute("DELETE FROM ask_parity_runs WHERE at < ?", (old,)).rowcount
        if stale:
            db.bump_meta(conn, ASKS_VERSION)
    return {"conversations": len(stale), "parity_runs": runs}


def reconcile(conn) -> dict:
    """Take out what a store's older code left behind: the rows of a forgotten session (a forget by code that does not know these tables removed the session and left its
    conversation, its chain, its typed lines and the parity job's stored values), and the conversations whose newest session no longer exists. Run at a daemon's start."""
    forgotten = "SELECT session_id FROM forgotten"
    with db.transaction(conn):
        # The parity rows go by forgotten sessions only: a row about a session the store does not hold is the difference the soak exists to find, not a leftover.
        a = conn.execute(f"DELETE FROM ask_parity_mismatches WHERE conv_id IN (SELECT conv_id FROM ask_chain WHERE session_id IN ({forgotten})) OR conv_id IN ({forgotten}) "
                         f"OR EXISTS (SELECT 1 FROM json_each(ask_parity_mismatches.builder_chain) AS chain WHERE chain.value IN ({forgotten})) "
                         f"OR EXISTS (SELECT 1 FROM json_each(ask_parity_mismatches.store_chain) AS chain WHERE chain.value IN ({forgotten}))").rowcount
        b = conn.execute(f"DELETE FROM ask_state WHERE conv_id IN (SELECT conv_id FROM ask_chain WHERE session_id IN ({forgotten})) OR conv_id IN ({forgotten}) "
                         f"OR conv_id NOT IN (SELECT session_id FROM sessions WHERE machine = '')").rowcount
        conn.execute("DELETE FROM ask_chain WHERE conv_id NOT IN (SELECT conv_id FROM ask_state)")
        c = conn.execute(f"DELETE FROM turn_lines WHERE session_id IN ({forgotten}) OR session_id NOT IN (SELECT session_id FROM sessions)").rowcount
        if b:
            db.bump_meta(conn, ASKS_VERSION)
    return {"parity_rows": a, "conversations": b, "turn_lines": c}
