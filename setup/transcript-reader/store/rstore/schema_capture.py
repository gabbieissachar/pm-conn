"""The additive levels of the store (README, "Capture: more per agent turn"): plain SQL, one block per capture option, applied in order by
`schema.ensure_additive` and remembered in `meta.additive_level`. Every statement is CREATE ... IF NOT EXISTS; none changes a table or a view
that exists. `PRAGMA user_version` stays 1 (see schema.py)."""

from __future__ import annotations


# ------------------------------------------------------------------------------------------------------ level 1: outcome labels
# Capture option 1 (outcomes.py). Firstmate's own records, read only, joined to sessions. Tables are the store's own; the views are the contract.
ADDITIVE_1_OUTCOMES = """
-- One row per (Firstmate home, task): what the records say, and the label they give the task. `window` is the task's meta value
-- (<herdr session>:<pane id>), kept after the task is torn down so a link can still be made.
CREATE TABLE IF NOT EXISTS outcome_tasks (
  home          TEXT NOT NULL,
  task_id       TEXT NOT NULL,
  kind          TEXT,                              -- ship | scout | captain | secondmate
  repo          TEXT,
  mode          TEXT,                              -- local-only | no-mistakes | direct-PR
  harness       TEXT,
  branch        TEXT,
  worker_label  TEXT,
  window        TEXT,
  herdr_session TEXT,
  pane_id       TEXT,
  worktree      TEXT,
  started_at    REAL,                              -- spawn time (meta spawn_gen), else the first status line, else the backlog's creation date
  ended_at      REAL,                              -- the last record about the task; NULL while the task is live
  status_state  TEXT,                              -- the worker's last substantive status line
  status_at     REAL,
  status_text   TEXT,
  backlog_state TEXT,                              -- in_flight | queued | done | held, as the queue says
  backlog_closed TEXT,                             -- YYYY-MM-DD
  terminal_state TEXT,                             -- done | failed, from state/terminal-outcomes
  label         TEXT NOT NULL DEFAULT 'unknown',   -- delivered | worker_done | failed | blocked | needs_decision | in_flight | unknown | closed
  label_source  TEXT,                              -- backlog | terminal_outcome | status | none
  label_at      REAL,
  label_confidence TEXT NOT NULL DEFAULT 'unknown',  -- high | medium | low | unknown
  first_seen    REAL NOT NULL,
  last_seen     REAL NOT NULL,
  live          INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (home, task_id)
);
CREATE INDEX IF NOT EXISTS outcome_tasks_pane ON outcome_tasks (herdr_session, pane_id);
CREATE INDEX IF NOT EXISTS outcome_tasks_worktree ON outcome_tasks (worktree);

-- Everything the records say happened, one row each: status lines, a landing, a terminal outcome, a backlog close, a captain decision
-- written into a task's note, and the captain's asks (a session event: session_id set, task_id empty). The text is masked and cut.
CREATE TABLE IF NOT EXISTS outcome_events (
  event_id   INTEGER PRIMARY KEY,
  home       TEXT NOT NULL,
  task_id    TEXT NOT NULL DEFAULT '',
  session_id TEXT NOT NULL DEFAULT '',
  source     TEXT NOT NULL,                        -- status | meta | backlog | terminal_outcome | ask
  kind       TEXT NOT NULL,                        -- status:<state> | landing | backlog:done | captain_decision | terminal:<state> | ask:<event>
  at         REAL,
  key        TEXT NOT NULL DEFAULT '',
  text       TEXT NOT NULL DEFAULT '',
  detail     TEXT NOT NULL DEFAULT '{}',
  ekey       TEXT NOT NULL,                        -- a digest of the record: the same record is never taken twice
  seen_at    REAL NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS outcome_events_unique ON outcome_events (home, task_id, session_id, source, ekey);
CREATE INDEX IF NOT EXISTS outcome_events_session ON outcome_events (session_id) WHERE session_id <> '';
CREATE INDEX IF NOT EXISTS outcome_events_task ON outcome_events (home, task_id, at);

-- Session to task, with how the link was made and how sure it is. A weak link keeps `unknown` as its label and the candidate beside it.
CREATE TABLE IF NOT EXISTS session_outcomes (
  session_id      TEXT NOT NULL,
  home            TEXT NOT NULL,
  task_id         TEXT NOT NULL,
  link_basis      TEXT NOT NULL,                   -- launch_brief, status_append, pane_binding (strong); worktree_cwd, title_label (weak)
  link_confidence TEXT NOT NULL,                   -- high | medium | low
  label           TEXT NOT NULL,                   -- the task's label when the link and the label are both at least medium, else unknown
  label_source    TEXT,
  label_at        REAL,
  confidence      TEXT NOT NULL,                   -- the weaker of the link's and the label's
  candidate_label TEXT NOT NULL,
  is_primary      INTEGER NOT NULL DEFAULT 0,      -- the best link of this session
  rival           INTEGER NOT NULL DEFAULT 0,      -- another task claims this session on strong evidence too
  evidence        TEXT NOT NULL DEFAULT '{}',
  updated_at      REAL NOT NULL,
  PRIMARY KEY (session_id, home, task_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS session_outcomes_task ON session_outcomes (home, task_id);

CREATE VIEW IF NOT EXISTS v1_task_outcomes AS
  SELECT home, task_id, kind, repo, mode, harness, branch, worker_label, started_at, ended_at, status_state, status_at, backlog_state,
         backlog_closed, terminal_state, label, label_source, label_at, label_confidence, live
  FROM outcome_tasks;

CREATE VIEW IF NOT EXISTS v1_session_outcomes AS
  SELECT session_id, home, task_id, label, label_source, label_at, confidence, link_confidence, link_basis, candidate_label, is_primary, rival
  FROM session_outcomes;

CREATE VIEW IF NOT EXISTS v1_outcome_events AS
  SELECT home, task_id, session_id, source, kind, at, key, text, detail FROM outcome_events;
"""


# ------------------------------------------------------------------------------------------------------ level 2: instruction versions
# Capture option 2 (instructions.py). Every distinct text once, addressed by the hash of its original bytes.
ADDITIVE_2_INSTRUCTIONS = """
CREATE TABLE IF NOT EXISTS blobs (
  hash       TEXT PRIMARY KEY,                    -- SHA-256 (hex) of the original UTF-8 bytes
  size       INTEGER NOT NULL,                    -- bytes of the original
  kind       TEXT NOT NULL,                       -- claude_md | agents_md | rules | skill | system_prompt | tool_definition | skill_listing | ...
  text       TEXT NOT NULL,                       -- the text, secrets masked (emails kept), cut at instruction_blob_cap
  masked     INTEGER NOT NULL DEFAULT 0,          -- 1: masking changed the text (the hash is still the original's)
  truncated  INTEGER NOT NULL DEFAULT 0,
  first_seen REAL NOT NULL
) WITHOUT ROWID;

-- What a session was given. basis `as_given`: from the session's own log (exact); `disk`: the files on disk when the store first saw the
-- session (session_age_s says how fresh that was).
CREATE TABLE IF NOT EXISTS instruction_items (
  item_id       INTEGER PRIMARY KEY,
  session_id    TEXT NOT NULL,
  basis         TEXT NOT NULL,                    -- as_given | disk
  kind          TEXT NOT NULL,
  path          TEXT NOT NULL DEFAULT '',
  scope         TEXT NOT NULL DEFAULT '',         -- User | Project | Local | Managed (Claude's own words), user | project | local (disk)
  hash          TEXT NOT NULL,
  size          INTEGER NOT NULL,
  observed_at   REAL NOT NULL,
  session_age_s REAL,                             -- disk: observed_at minus the session's first record
  offset        INTEGER,                          -- as_given: the log record's byte offset
  source_id     INTEGER,
  meta          TEXT NOT NULL DEFAULT '{}'
);
CREATE UNIQUE INDEX IF NOT EXISTS instruction_items_unique ON instruction_items (session_id, basis, kind, path, hash);
CREATE INDEX IF NOT EXISTS instruction_items_hash ON instruction_items (hash);

-- The fixed part of a model request (Claude's `shapeHash`): its system blocks and tool definitions, as blob hashes.
CREATE TABLE IF NOT EXISTS request_shapes (
  shape_hash    TEXT PRIMARY KEY,
  system_hashes TEXT NOT NULL,                    -- JSON list of blob hashes
  tools         TEXT NOT NULL,                    -- JSON list of [tool name, blob hash]
  tool_count    INTEGER NOT NULL,
  first_seen    REAL NOT NULL
) WITHOUT ROWID;

-- The request settings in force for a session (per request source), one row when they change.
CREATE TABLE IF NOT EXISTS request_configs (
  config_id    INTEGER PRIMARY KEY,
  session_id   TEXT NOT NULL,
  source_id    INTEGER NOT NULL,
  offset       INTEGER NOT NULL,
  at           REAL,
  shape_hash   TEXT,
  model        TEXT,
  effort       TEXT,
  query_source TEXT NOT NULL DEFAULT '',          -- repl_main_thread, a sub-agent's, the compactor's ...
  version      TEXT,                              -- the harness version
  params       TEXT NOT NULL DEFAULT '{}'         -- max_tokens, thinking, betas (Claude); approval policy, sandbox (Codex)
);
CREATE UNIQUE INDEX IF NOT EXISTS request_configs_unique ON request_configs (session_id, source_id, offset);
CREATE INDEX IF NOT EXISTS request_configs_session ON request_configs (session_id, at);

-- Which logs a capture source has read from their start (the backfill of what the ingest read before the source existed).
CREATE TABLE IF NOT EXISTS capture_progress (
  kind     TEXT NOT NULL,                         -- instructions | tool_io (read), instructions_failed | tool_io_failed (the last failed try: read after the others)
  source_id INTEGER NOT NULL,
  done_at  REAL NOT NULL,                -- the time of the read, or of the failed try
  PRIMARY KEY (kind, source_id)
) WITHOUT ROWID;

CREATE VIEW IF NOT EXISTS v1_instruction_items AS
  SELECT session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s FROM instruction_items;

CREATE VIEW IF NOT EXISTS v1_instruction_text AS
  SELECT hash, size, kind, masked, truncated, text FROM blobs;

CREATE VIEW IF NOT EXISTS v1_request_shapes AS
  SELECT shape_hash, system_hashes, tools, tool_count, first_seen FROM request_shapes;

CREATE VIEW IF NOT EXISTS v1_request_configs AS
  SELECT c.session_id, c.at, c.query_source, c.model, c.effort, c.version, c.shape_hash, s.system_hashes, s.tool_count, c.params
  FROM request_configs c LEFT JOIN request_shapes s ON s.shape_hash = c.shape_hash;
"""


# ------------------------------------------------------------------------------------------------------------------ level 3: telemetry
# Capture option 3 (telemetry.py). OpenTelemetry events from Claude Code and Codex, masked and capped, read from the spool the receiver writes.
ADDITIVE_3_TELEMETRY = """
CREATE TABLE IF NOT EXISTS telemetry_events (
  event_id              INTEGER PRIMARY KEY,
  source                TEXT NOT NULL,            -- claude_code | codex
  session_id            TEXT NOT NULL DEFAULT '', -- the harness's own session (Claude session.id, Codex conversation.id): the store's session_id
  event_name            TEXT NOT NULL,            -- user_prompt | api_request | api_error | tool_decision | tool_result | ... (the harness's prefix removed)
  at                    REAL,
  received_at           REAL NOT NULL,
  sequence              INTEGER,                  -- the harness's own per-process ordering counter (event.sequence)
  prompt_id             TEXT,
  model                 TEXT,
  input_tokens          INTEGER,
  output_tokens         INTEGER,
  cache_read_tokens     INTEGER,
  cache_creation_tokens INTEGER,
  cost_usd              REAL,
  duration_ms           REAL,
  tool_name             TEXT,
  tool_use_id           TEXT,
  success               INTEGER,
  decision              TEXT,
  attrs                 TEXT NOT NULL DEFAULT '{}', -- every other attribute, masked, each cut at 4,000 characters
  resource              TEXT NOT NULL DEFAULT '{}',
  masked                TEXT NOT NULL DEFAULT '{}', -- how many secrets of each kind were masked in this event
  ekey                  TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS telemetry_events_unique ON telemetry_events (source, session_id, ekey);
CREATE INDEX IF NOT EXISTS telemetry_events_session ON telemetry_events (session_id, at);
CREATE INDEX IF NOT EXISTS telemetry_events_at ON telemetry_events (at);

-- Where the daemon has read to in each spool file (telemetry and, later, hook spools).
CREATE TABLE IF NOT EXISTS spool_files (
  kind       TEXT NOT NULL,                       -- otel | hooks
  path       TEXT NOT NULL,
  inode      INTEGER,
  cursor     INTEGER NOT NULL DEFAULT 0,
  size       INTEGER,
  updated_at REAL,
  PRIMARY KEY (kind, path)
) WITHOUT ROWID;

CREATE VIEW IF NOT EXISTS v1_telemetry_events AS
  SELECT source, session_id, event_name, at, sequence, prompt_id, model, input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens, cost_usd,
         duration_ms, tool_name, tool_use_id, success, decision, attrs, resource FROM telemetry_events;

-- One row per session and harness: what the harness itself says the session cost.
CREATE VIEW IF NOT EXISTS v1_telemetry_sessions AS
  SELECT source, session_id,
         COUNT(*) AS events,
         SUM(event_name = 'api_request') AS api_requests,
         SUM(event_name = 'user_prompt') AS prompts,
         SUM(event_name = 'tool_result') AS tool_results,
         SUM(event_name = 'tool_decision') AS tool_decisions,
         SUM(input_tokens) AS input_tokens, SUM(output_tokens) AS output_tokens, SUM(cache_read_tokens) AS cache_read_tokens,
         SUM(cache_creation_tokens) AS cache_creation_tokens, SUM(cost_usd) AS cost_usd, MIN(at) AS first_at, MAX(at) AS last_at
  FROM telemetry_events WHERE session_id <> '' GROUP BY source, session_id;
"""


# ----------------------------------------------------------------------------------------------------------- level 4: tool input and output
# Capture option 4 (toolio.py). The whole arguments and result of each tool call, masked and capped, with the call's true sizes.
ADDITIVE_4_TOOLIO = """
CREATE TABLE IF NOT EXISTS tool_io (
  io_id         INTEGER PRIMARY KEY,
  source_id     INTEGER NOT NULL,
  session_id    TEXT NOT NULL,
  tool_use_id   TEXT NOT NULL,
  tool_name     TEXT,
  call_offset   INTEGER,                          -- the log record that made the call
  result_offset INTEGER,                          -- the log record that answered it
  call_at       REAL,
  result_at     REAL,
  args          TEXT,                             -- the tool's whole input as JSON text, masked, cut at toolio_item_cap; NULL when hidden
  args_len      INTEGER NOT NULL DEFAULT 0,       -- characters before masking and cutting
  args_cut      INTEGER NOT NULL DEFAULT 0,
  result        TEXT,                             -- the tool's whole output text, masked, cut; NULL when hidden or not answered
  result_len    INTEGER NOT NULL DEFAULT 0,
  result_cut    INTEGER NOT NULL DEFAULT 0,
  is_error      INTEGER NOT NULL DEFAULT 0,
  hidden        INTEGER NOT NULL DEFAULT 0,       -- the call touched a dotfile or a credential path: nothing of its text is kept
  masked        TEXT NOT NULL DEFAULT '{}',       -- how many secrets of each kind were masked in this row
  at            REAL NOT NULL                     -- when it happened (the retention clock)
);
CREATE UNIQUE INDEX IF NOT EXISTS tool_io_call ON tool_io (source_id, tool_use_id);
CREATE INDEX IF NOT EXISTS tool_io_session ON tool_io (session_id, at);
CREATE INDEX IF NOT EXISTS tool_io_at ON tool_io (at);

CREATE VIEW IF NOT EXISTS v1_tool_io AS
  SELECT session_id, tool_use_id, tool_name, call_at, result_at, args, args_len, args_cut, result, result_len, result_cut, is_error, hidden, masked
  FROM tool_io;
"""


# --------------------------------------------------------------------------------------------------------------------------- level 5: hooks
# Capture option 5 (hooks.py, hooks/capture_hook.py). Exact tool calls, prompts and loaded instruction files, from the Claude Code hook's spool.
ADDITIVE_5_HOOKS = """
CREATE TABLE IF NOT EXISTS hook_events (
  hook_id         INTEGER PRIMARY KEY,
  session_id      TEXT NOT NULL DEFAULT '',
  event           TEXT NOT NULL,                  -- SessionStart | InstructionsLoaded | UserPromptSubmit | PreToolUse | PostToolUse | PostToolUseFailure | Stop | ...
  at              REAL,
  received_at     REAL NOT NULL,
  tool_name       TEXT,
  tool_use_id     TEXT,
  prompt_id       TEXT,
  agent_id        TEXT,
  cwd             TEXT,
  permission_mode TEXT,
  effort          TEXT,
  source          TEXT,                           -- SessionStart: startup | resume | clear | compact | fork; SessionEnd: the reason
  file_path       TEXT,                           -- InstructionsLoaded
  memory_type     TEXT,                           -- User | Project | Local | Managed
  load_reason     TEXT,                           -- session_start | nested_traversal | path_glob_match | include | compact
  duration_ms     REAL,
  hidden          INTEGER NOT NULL DEFAULT 0,     -- the tool call touched a dotfile or a credential path: no text kept
  payload         TEXT NOT NULL DEFAULT '{}',     -- masked and cut: prompt, tool_input, tool_response, last_assistant_message (each with its true length)
  masked          TEXT NOT NULL DEFAULT '{}',
  ekey            TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS hook_events_unique ON hook_events (session_id, event, ekey);
CREATE INDEX IF NOT EXISTS hook_events_session ON hook_events (session_id, at);
CREATE INDEX IF NOT EXISTS hook_events_tool ON hook_events (session_id, tool_use_id) WHERE tool_use_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS hook_events_at ON hook_events (at);

CREATE VIEW IF NOT EXISTS v1_hook_events AS
  SELECT session_id, event, at, tool_name, tool_use_id, prompt_id, agent_id, cwd, permission_mode, effort, source, file_path, memory_type, load_reason,
         duration_ms, hidden, payload, masked FROM hook_events;

-- How each session began: the start kind the logs never carried.
CREATE VIEW IF NOT EXISTS v1_session_starts AS
  SELECT session_id, at, source, cwd, permission_mode FROM hook_events WHERE event = 'SessionStart';
"""

# Level 6 (the review round): the lookup by (kind, key) that `link_one` makes for a Codex session file scanned the whole of outcome_events.
ADDITIVE_6_INDEXES = """
CREATE INDEX IF NOT EXISTS outcome_events_kind_key ON outcome_events (kind, key);
"""

# ---------------------------------------------------------------------------------------------------------------------- level 12: open asks
# S2b (asks.py, README "Open asks in the store"). The conversations' open asks as the reader's builder reads them (build_prototype.mark_asks over a
# conversation's whole chain, with the typed overlay), derived from the stored turns. The tables are the store's own; `v1_open_asks` is the contract.
# Levels 7 to 11 are functions (schema.py), so this block is applied in its number's place, after them.
ADDITIVE_12_ASKS = """
-- One row per conversation (a chain of sessions: /clear, a restart in the same pane): the glance feed's record of it, from the turns alone. `conv_id` is the
-- chain's newest session (the glance feed's `id`), `chain` its sessions oldest first (the feed's `ids`).
CREATE TABLE IF NOT EXISTS ask_state (
  conv_id    TEXT PRIMARY KEY,
  chain      TEXT NOT NULL,                    -- JSON list of session ids, oldest first
  last_at    REAL,                             -- the newest reply or turn of the chain (the feed's `last`)
  wake_at    REAL,                             -- when the newest alert or wake-up began a turn
  message_at REAL,                             -- when the newest message (the captain's, Firstmate's, a peer's) began a turn
  open_asks  INTEGER NOT NULL DEFAULT 0,       -- replies that need the captain and nothing from them came after
  ask_at     REAL,                             -- the newest open ask: when it was written
  ask_uid    TEXT,                             -- and its turn's id in the log
  ask_session TEXT,                            -- and the session of the chain whose log holds it (a request from the phone reaches the ask only when that session is in its scope)
  ask_lines  TEXT NOT NULL DEFAULT '[]',       -- JSON: up to three plain-text lines of it (an answer sheet's questions, else the lines that ask)
  ask_tags   TEXT NOT NULL DEFAULT '[]',       -- JSON: what a list says beside them ("Answer sheet · 3 questions", "+1 earlier")
  turns      INTEGER NOT NULL DEFAULT 0,
  typed      INTEGER NOT NULL DEFAULT 0,       -- 1: a turn of the chain carries a typed ask record (the overlay reads files, so the row is derived again from time to time)
  basis      TEXT NOT NULL,                    -- what the row was derived from (the sessions' turn rows and the rules): the same basis is never derived twice
  derived_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ask_state_open ON ask_state (open_asks) WHERE open_asks > 0;

-- Which conversations a session is in, so a session that ingested a turn finds its conversations and a forget finds what it must remove.
CREATE TABLE IF NOT EXISTS ask_chain (
  conv_id    TEXT NOT NULL,
  session_id TEXT NOT NULL,
  pos        INTEGER NOT NULL,
  PRIMARY KEY (conv_id, session_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS ask_chain_session ON ask_chain (session_id);

-- What a turn's tool output and reply said to the typed-ask code (typed_lines.scan), kept by the ingest because the output is not stored with the turn:
-- the ASK_RECORD, ASK_ANSWERED and WAKE_ACK lines and the turn's keep-open mark. One row for each turn that has any.
CREATE TABLE IF NOT EXISTS turn_lines (
  source_id  INTEGER NOT NULL,
  idx        INTEGER NOT NULL,
  session_id TEXT NOT NULL,
  lines      TEXT NOT NULL,                    -- JSON, the dict typed_lines.scan makes (no free text: ids, hashes, card keys, counts)
  PRIMARY KEY (source_id, idx)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS turn_lines_session ON turn_lines (session_id);

-- The parity job (asks_parity.py): the store's open asks against the reader's glance feed, one run each, every difference stored with both values.
CREATE TABLE IF NOT EXISTS ask_parity_runs (
  run_id        INTEGER PRIMARY KEY,
  at            REAL NOT NULL,
  trigger       TEXT NOT NULL,
  conversations INTEGER NOT NULL DEFAULT 0,    -- compared
  agree         INTEGER NOT NULL DEFAULT 0,
  differ        INTEGER NOT NULL DEFAULT 0,
  panes         INTEGER NOT NULL DEFAULT 0,    -- the rows of the final feed (one for each pane that has an open ask), compared both ways
  panes_agree   INTEGER NOT NULL DEFAULT 0,
  unexplained   INTEGER NOT NULL DEFAULT 0,
  skipped       INTEGER NOT NULL DEFAULT 0,    -- not compared (the feed or the store moved while it was read; see the note)
  glance_as_of  REAL,
  store_lag_s   REAL,
  cpu_s         REAL,
  wall_s        REAL,
  note          TEXT
);
CREATE INDEX IF NOT EXISTS ask_parity_runs_at ON ask_parity_runs (at);
CREATE TABLE IF NOT EXISTS ask_parity_mismatches (
  mismatch_id   INTEGER PRIMARY KEY,
  run_id        INTEGER NOT NULL,
  conv_id       TEXT NOT NULL,
  field         TEXT NOT NULL,                 -- open_asks | ask_uid | ask_lines | ask_tags | ask_at | ids | missing, and for a pane of the final feed: feed_missing | extra | feed_session | feed_message | feed_lines | feed_tags
  cause         TEXT NOT NULL DEFAULT '',      -- chain (the builder's chain gives the builder's answer) | chain_only (the asks agree, the chain does not) | derivation | not_derived | feed | pane | not_listed
  pane          TEXT NOT NULL DEFAULT '',      -- herdr session and pane, for a difference of the final feed
  builder_chain TEXT NOT NULL DEFAULT '[]',    -- JSON: the session ids of the builder's chain for the conversation, so a forget of any of them takes the row (its values hold that chain's text)
  store_chain   TEXT NOT NULL DEFAULT '[]',    -- JSON: the store's own chain as it was when the row was written (a head moves and a conversation is pruned: `ask_chain` no longer says), so a forget of any of them takes the row too
  store_value   TEXT,
  glance_value  TEXT,
  status        TEXT NOT NULL DEFAULT 'unexplained',   -- unexplained | explained (by a person: `asks explain`; never by the job itself)
  explanation   TEXT
);
CREATE INDEX IF NOT EXISTS ask_parity_mismatches_run ON ask_parity_mismatches (run_id);

-- The contract: one row for each conversation that has an open ask.
CREATE VIEW IF NOT EXISTS v1_open_asks AS
  SELECT conv_id AS session_id, chain AS ids, last_at, wake_at, message_at, open_asks, ask_at, ask_uid, ask_session, ask_lines, ask_tags, turns, derived_at
  FROM ask_state WHERE open_asks > 0;
"""


# ---------------------------------------------------------------------------------------------------------------------------- level 13: marks
# S2b (marks.py). What the person marked, shared between the Mac and the phone: today Conn keeps an ask's read state in its own preferences.
ADDITIVE_13_MARKS = """
CREATE TABLE IF NOT EXISTS marks (
  kind        TEXT NOT NULL,                   -- ask_read: an ask the person read (key: herdr session, pane and the asking turn, as Conn names an ask)
  mark_key    TEXT NOT NULL,
  state       TEXT NOT NULL,                   -- read | unread (an unread mark stays, so a device that is behind cannot bring the read one back)
  at          REAL NOT NULL,                   -- when the person made it, by the writer's clock; the later one wins
  device      TEXT NOT NULL DEFAULT '',        -- mac | phone
  recorded_at REAL NOT NULL,
  PRIMARY KEY (kind, mark_key)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS marks_at ON marks (at);

CREATE VIEW IF NOT EXISTS v1_marks AS
  SELECT kind, mark_key, state, at, device FROM marks;
"""

# (level, name, SQL)
LEVELS: list[tuple[int, str, str]] = [
    (1, "outcomes", ADDITIVE_1_OUTCOMES),
    (2, "instructions", ADDITIVE_2_INSTRUCTIONS),
    (3, "telemetry", ADDITIVE_3_TELEMETRY),
    (4, "toolio", ADDITIVE_4_TOOLIO),
    (5, "hooks", ADDITIVE_5_HOOKS),
    (6, "indexes", ADDITIVE_6_INDEXES),
    (12, "open_asks", ADDITIVE_12_ASKS),
    (13, "marks", ADDITIVE_13_MARKS),
]
