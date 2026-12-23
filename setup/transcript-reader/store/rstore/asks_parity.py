"""Asks parity (S2b): the store's open asks against the reader's glance feed (`out/glance.json`), the same shape as the turn parity job (parity.py).

The glance feed is what today's builder says of every conversation it lists: an id, the ids of its sessions, how many asks are open and the newest one (its turn's id,
time, lines and tags). Two comparisons, both recorded in `ask_parity_mismatches` with both values:

  conversations  for each conversation of the feed, the store's row (`ask_state`) field by field, and its chain of sessions. Causes:
                   chain        the store's chain is not the builder's and deriving over the builder's own chain gives the builder's answer: a link the store did not make
                   chain_only   every ask field agrees and the chain does not (a missing or extra session whose asks are quiet or settled today: it can matter tomorrow)
                   derivation   the same chain and a different answer: a bug in the derivation or in the ingest
                   not_derived  the store has no row for the conversation
  panes          the rows Conn would show, both ways, keyed by pane: the store's final feed (`asks.build_feed`: the store's own live bindings) against what the reader's open-asks
                 route would answer from this glance feed and the panes the daemon read from Herdr's own report (`panes.herdr_value`, the way `api.js` maps a session to a
                 pane). `feed_missing` (the route shows a row the store does not), `extra` (the store shows one the route does not: cause `not_listed` when the builder lists no
                 such conversation, `pane` when it does and Herdr names another session), and `feed_session`, `feed_message`, `feed_lines`, `feed_tags`.

Nothing here explains a difference by itself: a difference is `unexplained` until a person adjudicates it (`reader_store.py asks explain`), and an adjudication holds for exactly
the values it was made on (it is carried to a later run only while both values are the same). The soak passes with zero unexplained differences over its last three days, the
chain-only ones included. Each row keeps both chains as they were when it was written (`builder_chain` and `store_chain`), so a forget of any session of either takes the row, with the text in it, whether or not
the store's conversation still has that head (`ask_chain` moves with the head and is pruned). A session that was forgotten is never compared or stored again: not in a conversation, and not
in a pane of the final feed (the builder reads the log from disk and the glance keeps listing it until the log is gone).

A conversation is not compared (and is counted as skipped) when the glance is older than the newest write to any of its logs: the builder takes seconds to a minute to rebuild, the
store a few seconds, so the store is the newer of the two and a difference then is time, not a bug. It is compared by a later run.
"""

from __future__ import annotations

import json
import os
import resource
import time
from pathlib import Path

from . import asks, db

FIELDS = ("open_asks", "ask_uid", "ask_at", "ask_lines", "ask_tags")


def read_glance(path: Path) -> dict | None:
    """The glance feed (version 1), or None when it is missing, unreadable or a format this code does not know."""
    try:
        feed = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not (isinstance(feed, dict) and feed.get("version") == 1 and isinstance(feed.get("conversations"), list)):
        return None
    return feed


def glance_fields(conversation: dict) -> dict:
    ask = conversation.get("ask") or {}
    return {"open_asks": int(conversation.get("open_asks") or 0), "ask_uid": ask.get("uid"), "ask_at": ask.get("at"),
            "ask_lines": list(ask.get("lines") or []), "ask_tags": list(ask.get("tags") or [])}


def record_fields(record: dict) -> dict:
    return glance_fields({"open_asks": record["open_asks"], "ask": record.get("ask")})


def store_fields(row) -> dict:
    return {"open_asks": row["open_asks"], "ask_uid": row["ask_uid"], "ask_at": row["ask_at"], "ask_lines": json.loads(row["ask_lines"]), "ask_tags": json.loads(row["ask_tags"])}


def same(field: str, a, b) -> bool:
    if field == "ask_at":
        return (a is None and b is None) or (a is not None and b is not None and abs(float(a) - float(b)) < 1e-3)
    return a == b


def differences(mine: dict, theirs: dict) -> list[str]:
    return [field for field in FIELDS if not same(field, mine[field], theirs[field])]


def newest_write(conn, chain: list[str]) -> float:
    """When any log of the chain was last written (the ingest's own record of it), 0 when none is known."""
    marks = ",".join("?" * len(chain))
    row = conn.execute(f"SELECT MAX(src.last_change) FROM sources src JOIN sessions s ON s.current_source_id = src.source_id WHERE s.session_id IN ({marks})", chain).fetchone()
    return row[0] or 0.0


def clip(value, limit: int = 600) -> str:
    text = value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)
    return text if len(text) <= limit else text[:limit] + f"...[{len(text)} chars]"


def herdr_panes(conn) -> dict[str, tuple[str, str]]:
    """session id -> (Herdr session, pane id) as Herdr's own report named them when the daemon last read the panes (`panes.herdr_value`), for the panes that are open now: the map
    the reader's open-asks route builds from Herdr (api.js `running`), first pane wins. The store's own identity engine is not asked here: that is the other side of the comparison."""
    running: dict[str, tuple[str, str]] = {}
    for row in conn.execute(
            "SELECT p.herdr_session, p.pane_id, p.herdr_value FROM panes p JOIN herdr_lives l ON l.herdr_session = p.herdr_session AND l.life = p.life "
            "WHERE p.closed_at IS NULL AND l.ended_at IS NULL AND p.herdr_value IS NOT NULL ORDER BY p.herdr_session, p.pane_id"):
        running.setdefault(row["herdr_value"], (row["herdr_session"], row["pane_id"]))
    return running


def forgotten_ids(conn) -> set[str]:
    return {row[0] for row in conn.execute("SELECT session_id FROM forgotten")}


def route_rows(feed: dict, running: dict[str, tuple[str, str]], forgotten: frozenset | set = frozenset()) -> dict[tuple[str, str], dict]:
    """What the reader's open-asks route would answer from this glance feed and these panes (api.js `openAsks`): one row for each pane whose session a conversation with an open ask
    names (its id first, then its earlier sessions newest first), the newest ask first, one for each pane."""
    rows = []
    for conversation in feed["conversations"]:
        ask = conversation.get("ask")
        conv_id = conversation.get("id")
        if not (isinstance(ask, dict) and isinstance(ask.get("at"), (int, float)) and (conversation.get("open_asks") or 0) > 0 and isinstance(conv_id, str)):
            continue
        ids = [i for i in (conversation.get("ids") or []) if isinstance(i, str)]
        if forgotten and forgotten.intersection([conv_id, *ids]):
            continue   # a session of the builder's chain was forgotten: the glance still lists it, and its text is not stored again
        pane = next((running[sid] for sid in [conv_id, *reversed(ids)] if sid in running), None)
        if pane is None:
            continue
        rows.append(((pane[0], pane[1]), {"session": conv_id, "message": ask.get("uid") if isinstance(ask.get("uid"), str) and ask.get("uid") else None,
                                           "lines": [x for x in (ask.get("lines") or []) if isinstance(x, str) and x][:asks.MAX_ASK_LINES],
                                           "tags": [x for x in (ask.get("tags") or []) if isinstance(x, str) and x][:asks.MAX_TAGS], "_at": ask["at"], "_ids": ids}))
    rows.sort(key=lambda item: -item[1]["_at"])
    one: dict[tuple[str, str], dict] = {}
    for key, row in rows:
        one.setdefault(key, row)
    return one


def compare_panes(conn, feed: dict, as_of: float | None, now: float, slack_s: float) -> tuple[list[tuple], int, int, int]:
    """The final feed against the route's answer, both ways, keyed by pane. Returns (differences, panes compared, panes that agree, panes skipped for time)."""
    forgotten = forgotten_ids(conn)
    theirs = route_rows(feed, herdr_panes(conn), forgotten)
    mine = {(ask["herdr"], ask["pane_id"]): ask for ask in asks.build_feed(conn, now)["asks"]}
    chains = {row["conv_id"]: json.loads(row["chain"]) for row in conn.execute("SELECT conv_id, chain FROM ask_state WHERE open_asks > 0")}
    listed = {c.get("id"): [i for i in (c.get("ids") or []) if isinstance(i, str)] for c in feed["conversations"]}
    found: list[tuple] = []
    compared = agree = skipped = 0
    for key in sorted(set(mine) | set(theirs)):
        pane = f"{key[0]}|{key[1]}"
        store_row, route_row = mine.get(key), theirs.get(key)
        sessions = [sid for sid in (store_row and store_row["session"], route_row and route_row["session"]) if sid]
        chain = list(dict.fromkeys(i for sid in sessions for i in [*listed.get(sid, []), *chains.get(sid, []), sid]))
        if forgotten.intersection(chain):
            skipped += 1   # a session of either chain was forgotten: nothing of the pane is compared or stored
            continue
        if as_of is not None and chain and newest_write(conn, chain) > as_of + slack_s:
            skipped += 1   # the logs moved after the glance was built
            continue
        compared += 1
        builder_chain = (route_row or {}).get("_ids") or listed.get(sessions[0] if sessions else None, [])
        store_chain = chains.get(store_row["session"], []) if store_row else []
        if store_row is None:
            found.append((route_row["session"], "feed_missing", "feed", pane, builder_chain, store_chain, None, clip({k: v for k, v in route_row.items() if not k.startswith("_")})))
            continue
        if route_row is None:
            found.append((store_row["session"], "extra", "pane" if store_row["session"] in listed else "not_listed", pane, builder_chain, store_chain,
                          clip({k: store_row[k] for k in ("session", "message", "lines", "tags")}), None))
            continue
        bad = [name for name in ("session", "message", "lines", "tags") if store_row[name] != route_row[name]]
        if not bad:
            agree += 1
        for name in bad:
            found.append((store_row["session"], "feed_" + name, "feed", pane, builder_chain, store_chain, clip(store_row[name]), clip(route_row[name])))
    return found, compared, agree, skipped


def run(conn, glance_path: Path, *, trigger: str = "manual", clock=time.time, slack_s: float = 2.0) -> int | None:
    """One comparison of every conversation of the glance feed, and of the panes of the final feed. Returns the run id, or None when there is no feed to compare with."""
    started, cpu0 = clock(), resource.getrusage(resource.RUSAGE_SELF)
    feed = read_glance(glance_path)
    if feed is None:
        return None
    as_of = feed.get("as_of") if isinstance(feed.get("as_of"), (int, float)) else None
    rules = asks.rules_stamp()
    compared = agree = skipped = 0
    found: list[tuple] = []   # (conv_id, field, cause, pane, builder_chain, store_chain, store_value, glance_value)
    for conversation in feed["conversations"]:
        conv_id = conversation.get("id")
        glance_ids = [i for i in (conversation.get("ids") or [conv_id]) if isinstance(i, str)]
        if not isinstance(conv_id, str):
            continue
        if conn.execute("SELECT 1 FROM sessions WHERE session_id = ? AND machine = ''", (conv_id,)).fetchone() is None:
            skipped += 1   # a conversation whose newest session the store does not hold (outside its scope, or forgotten): nothing to compare
            continue
        if conn.execute(f"SELECT 1 FROM forgotten WHERE session_id IN ({','.join('?' * len(glance_ids))}) LIMIT 1", glance_ids).fetchone():
            skipped += 1   # a session of the builder's chain was forgotten: nothing of it is compared or stored again
            continue
        row = conn.execute("SELECT * FROM ask_state WHERE conv_id = ?", (conv_id,)).fetchone()
        if row is None:   # a conversation the builder lists that the daemon has not derived (older than its window, or not yet): derive it, so what is served covers what is listed
            asks.derive_one(conn, conv_id, now=clock(), rules=rules)
            row = conn.execute("SELECT * FROM ask_state WHERE conv_id = ?", (conv_id,)).fetchone()
        chain = json.loads(row["chain"]) if row else glance_ids
        if as_of is not None and newest_write(conn, list(dict.fromkeys([*chain, *glance_ids]))) > as_of + slack_s:
            skipped += 1   # the logs moved after the glance was built
            continue
        compared += 1
        theirs = glance_fields(conversation)
        if row is None:
            found.append((conv_id, "missing", "not_derived", "", glance_ids, [], None, clip(theirs)))
            continue
        mine = store_fields(row)
        bad = differences(mine, theirs)
        bad_ids = chain != glance_ids
        if not bad and not bad_ids:
            agree += 1
            continue
        if not bad:
            agree += 1   # every ask field agrees; the chain difference is recorded below, and counts until a person has looked at it
        # What the builder's own chain would have given: the difference is the chain's when it then agrees.
        by_glance_chain = differences(record_fields(asks.derive(conn, glance_ids)), theirs) if bad_ids else bad
        cause = "chain" if bad_ids and not by_glance_chain else "derivation"
        if bad_ids:
            found.append((conv_id, "ids", "chain" if bad else "chain_only", "", glance_ids, chain, clip(chain), clip(glance_ids)))
        for field in bad:
            found.append((conv_id, field, cause, "", glance_ids, chain, clip(mine[field]), clip(theirs[field])))
    pane_found, panes, panes_agree, pane_skipped = compare_panes(conn, feed, as_of, clock(), slack_s)
    skipped += pane_skipped
    found += pane_found
    cpu1 = resource.getrusage(resource.RUSAGE_SELF)
    lag = conn.execute("SELECT lag_s FROM ingest_heartbeat WHERE id = 1").fetchone()
    differ = len({(row[0], row[3]) for row in found})
    with db.transaction(conn):
        run_id = conn.execute(
            "INSERT INTO ask_parity_runs(at, trigger, conversations, agree, differ, panes, panes_agree, unexplained, skipped, glance_as_of, store_lag_s, cpu_s, wall_s, note) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (started, trigger, compared, agree, differ, panes, panes_agree, differ, skipped, as_of, lag[0] if lag else None,
             (cpu1.ru_utime - cpu0.ru_utime) + (cpu1.ru_stime - cpu0.ru_stime), clock() - started, f"rules {rules}")).lastrowid
        conn.executemany("INSERT INTO ask_parity_mismatches(run_id, conv_id, field, cause, pane, builder_chain, store_chain, store_value, glance_value) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                         [(run_id, conv, field, cause, pane, json.dumps(chain), json.dumps(mine_chain), store_value, glance_value)
                          for conv, field, cause, pane, chain, mine_chain, store_value, glance_value in found])
        # A difference a person explained and this run sees again, with the same two values, keeps its explanation: an adjudication holds for what it was made on.
        same_row = ("p.conv_id = ask_parity_mismatches.conv_id AND p.field = ask_parity_mismatches.field AND p.cause = ask_parity_mismatches.cause AND p.pane = ask_parity_mismatches.pane "
                    "AND COALESCE(p.store_value, '') = COALESCE(ask_parity_mismatches.store_value, '') AND COALESCE(p.glance_value, '') = COALESCE(ask_parity_mismatches.glance_value, '') "
                    "AND p.run_id < ask_parity_mismatches.run_id AND p.status = 'explained'")
        conn.execute(f"UPDATE ask_parity_mismatches SET status = 'explained', explanation = (SELECT p.explanation FROM ask_parity_mismatches p WHERE {same_row} ORDER BY p.run_id DESC LIMIT 1) "
                     f"WHERE run_id = ? AND EXISTS (SELECT 1 FROM ask_parity_mismatches p WHERE {same_row})", (run_id,))
        # A chain difference a person explained carries forward while the set of sessions that differ is the same, in whichever conversation it is: a conversation that goes on has a new
        # newest session (a new head, so another conversation id) and both chains hold it, and "this session is missing from the store's chain" is one finding; a different session
        # that differs is another, and the exact-value rule above would reopen both.
        for row in conn.execute("SELECT mismatch_id, conv_id, cause, pane, builder_chain, store_chain FROM ask_parity_mismatches WHERE run_id = ? AND field = 'ids' AND status = 'unexplained'", (run_id,)).fetchall():
            differing = set(json.loads(row["builder_chain"])) ^ set(json.loads(row["store_chain"]))
            for before in conn.execute("SELECT explanation, builder_chain, store_chain FROM ask_parity_mismatches WHERE field = 'ids' AND cause = ? AND pane = ? AND status = 'explained' "
                                       "AND run_id < ? ORDER BY run_id DESC LIMIT 200", (row["cause"], row["pane"], run_id)).fetchall():
                if set(json.loads(before["builder_chain"])) ^ set(json.loads(before["store_chain"])) == differing:
                    conn.execute("UPDATE ask_parity_mismatches SET status = 'explained', explanation = ? WHERE mismatch_id = ?", (before["explanation"], row["mismatch_id"]))
                    break
        conn.execute("UPDATE ask_parity_runs SET unexplained = (SELECT COUNT(DISTINCT conv_id || '|' || pane) FROM ask_parity_mismatches WHERE run_id = ? AND status = 'unexplained') WHERE run_id = ?",
                     (run_id, run_id))
        conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, maxrss_kb, note) VALUES (?, 'ask_parity', ?, ?, ?, ?, ?)",
                     (started, cpu1.ru_utime - cpu0.ru_utime, cpu1.ru_stime - cpu0.ru_stime, clock() - started,
                      cpu1.ru_maxrss // 1024 if os.uname().sysname == "Darwin" else cpu1.ru_maxrss, trigger))
    return run_id


def explain(conn, mismatch_id: int, because: str) -> bool:
    """Adjudicate one difference: `explained`, with the reason. True when the row exists."""
    with db.transaction(conn):
        return conn.execute("UPDATE ask_parity_mismatches SET status = 'explained', explanation = ? WHERE mismatch_id = ?", (because, mismatch_id)).rowcount > 0


def explain_where(conn, because: str, *, conv: str | None = None, cause: str | None = None, pane: str | None = None) -> int:
    """Adjudicate the unexplained differences of the newest run that match (a conversation, a cause, a pane): one person's reasoned word for what they have looked at. Returns how many."""
    if not (conv or cause or pane):
        raise ValueError("name a conversation, a cause or a pane: explaining every difference at once is not an adjudication")
    where, params = ["status = 'unexplained'", "run_id = (SELECT MAX(run_id) FROM ask_parity_runs)"], []
    for column, value in (("conv_id", conv), ("cause", cause), ("pane", pane)):
        if value:
            where.append(f"{column} = ?")
            params.append(value)
    with db.transaction(conn):
        return conn.execute(f"UPDATE ask_parity_mismatches SET status = 'explained', explanation = ? WHERE {' AND '.join(where)}", (because, *params)).rowcount


def report(conn, days: float = 3.0, now: float | None = None) -> dict:
    """The soak's own numbers: runs in the window, the conversations and panes compared, and the differences still unexplained (the gate is zero over three days)."""
    since = (now if now is not None else time.time()) - days * 86400
    runs = conn.execute("SELECT COUNT(*), COALESCE(SUM(conversations), 0), COALESCE(SUM(agree), 0), COALESCE(SUM(panes), 0), COALESCE(SUM(panes_agree), 0), COALESCE(SUM(skipped), 0), "
                        "MIN(at), MAX(at) FROM ask_parity_runs WHERE at >= ?", (since,)).fetchone()
    unexplained = conn.execute("SELECT m.mismatch_id, m.run_id, m.conv_id, m.field, m.cause, m.pane FROM ask_parity_mismatches m JOIN ask_parity_runs r ON r.run_id = m.run_id "
                               "WHERE r.at >= ? AND m.status = 'unexplained' ORDER BY m.mismatch_id DESC LIMIT 50", (since,)).fetchall()
    return {"days": days, "runs": runs[0], "compared": runs[1], "agree": runs[2], "panes": runs[3], "panes_agree": runs[4], "skipped": runs[5], "first": runs[6], "last": runs[7],
            "unexplained": [dict(row) for row in unexplained]}
