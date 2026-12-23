'use strict';

// HTTP surface for the transcript reader. server.js (the reader's own server) hands
// every request to this module.
//
//   GET  /setup/transcript-reader/out/<page>.html  the built pages, opened in a browser tab
//                                                   only; each carries the per-start token
//   GET  /setup/transcript-reader/out/hosted/index.html
//                                                   the hosted copy's shell (sync.py), the same way
//   GET  /setup/transcript-reader/out/{hosted,bucket}/{sw.js,manifest.webmanifest,icon-*.png}
//                                                   the offline copy's service worker, web app manifest and icons
//                                                   (no transcript), for the shell that installs them
//   GET  /setup/transcript-reader/out/hosted/{index.json,s/*,d/*,f/*,a/*,t/*,r/*}
//                                                   the objects that shell loads (r/ holds the receipts of
//                                                   its queued sends), to its own token-bearing fetches only
//   GET  /setup/transcript-reader/out/bucket/...    the sealed copy (sync.py --seal):
//                                                   its shell, k/params.json and the
//                                                   *.enc objects, the same ways
//   GET  /setup/transcript-reader/out/live/index.html
//                                                   the lite page: the reader page's code in mode "live", which opens one conversation
//                                                   (#s=<id>) and loads only that one, from the objects below; served and token-filled like
//                                                   any page, and live like the local page (state poll, events wait, Follow, Send)
//   GET  /setup/transcript-reader/out/live/sheet.html
//                                                   the lite page's answer sheet: the sheet's page in mode "live", which shows the sheet of the
//                                                   conversation it is opened on (#q=<session>:<time> or #s=<id>), sends straight to the pane
//                                                   as the local sheet does, and links back to the conversation; served like any page
//   GET  /setup/transcript-reader/out/live/{index.json,s/*,a/*}
//                                                   the objects every build writes for them (build_prototype.write_live): the index of the
//                                                   listed conversations, one conversation's entry (s/) and one conversation's answer sheet
//                                                   (a/), to their own token-bearing fetches only. Read from files: nothing here parses the
//                                                   34 MB page or asks the worker.
//   GET  /setup/transcript-reader/out/prototype.html
//                                                   the embedded page (every listed conversation in one page). With CONN_READER_LIVE_ALIAS=1 (or the
//                                                   build's CONN_READER_SKIP_EMBEDDED_PAGE=1, which implies it) a tab opening it is sent to the lite page
//                                                   above (a 302 that keeps the query and the #fragment), so every old address, link and bookmark
//                                                   (the Tasks board's reply links, message links, address.js) opens the live page (README "The live page at the old address")
//   GET  /api/transcript-reader/page?name=<page>    the built page again, for a page's own refresh
//   GET  /api/transcript-reader/state[?follow=1][&boot=1]  page build stamps, the session Herdr
//                                                   has focused, the listed sessions' live panes. A page that knows machines also gets { machineFocus: { <machine>: focus } },
//                                                   where each linked machine's Herdr is, for its Follow Herdr. boot=1, which a page sends
//                                                   with its first call only, may be answered from a Herdr reading up to
//                                                   BOOT_SCAN_MAX_AGE_MS old (a fresh one is taken meanwhile). It also says { board: { page, boards, write: { marks } } }
//                                                   where the Tasks page is served from the address asked (the board's flag, and on the TLS
//                                                   address its tailnet flag), for the reader page's Tasks link; boards maps a conversation
//                                                   to the board that reads it, from the boards already read
//   GET  /api/transcript-reader/permissions[?session=<id>][&rev=<n>&wait=<ms>]   Claude Code's permission asks (permissions.js; README, "Permission asks from Claude")
//                                                   for one session or all: the open ask(s) and the newest records, with the revision; with rev and wait it answers when
//                                                   something changed after that revision (or after the wait). Reading it is what tells the server a page is open and
//                                                   looking. 404 unless asks are on (CONN_READER_PERMISSIONS=1; a node: `node.sh asks on`). Questions and plans are listed
//                                                   only to a client that sends x-transcript-reader-dialogs (the page does)
//   POST /api/transcript-reader/permission-answer   { id, shown, decision: "allow" | "answer" | "approve" | "deny", answers?, note? } (askanswers.js): answers the ask the hook of that
//                                                   Claude run is holding; refused when what was shown is not the live ask, when the hook is no longer waiting or when no dialog is
//                                                   shown any more. From a phone, all but a deny without a note needs the passcode typed within 15 minutes
//   POST /api/transcript-reader/permission-ask      the hook's own route (hooks/permission-hook.py), not a page's: loopback only, its own key in a header (not the page token),
//                                                   and refused when the request carries an Origin or Fetch-Metadata header. Holds the call until an answer or a limit
//   GET  /api/transcript-reader/conn/<name>        the route made for Conn (connroute.js; README, "The route for Conn"): read only, its own key in x-transcript-reader-conn (published
//                                                   to an owner-only file once the reader listens), loopback only, refused when the request carries an Origin or Fetch-Metadata header.
//                                                   Serves a fixed list of the reads below and the lite page's objects; on for the reader itself unless CONN_READER_CONN_ROUTE=0
//   GET  /api/transcript-reader/open-asks           the conversations that ask you something, one for each live Herdr pane, newest ask
//                                                   first (README, "The open-asks route"); read from the glance feed and Herdr, parses nothing
//   GET  /api/transcript-reader/peer-asks           the open asks of linked machines, and POST /api/transcript-reader/peer-asks-mark { key, state } a read mark on one (README,
//                                                   "Send and files across machines", which also says how a route here is asked about another machine)
//   GET  /api/transcript-reader/registered-sessions  the sessions registered with `fm-session register` (the names `fm-session list` shows), for the
//                                                   message box's @ list: { available, sessions: [{ name, harness, live, pending }], generated_at, reason }. It runs
//                                                   `fm-session list --json` here, on the server (the page runs nothing), gives the tool a minute and never makes a call
//                                                   wait for it once there is a list: the last good list is answered at once, kept 10 s (twice a slow reading's time), and a
//                                                   newer reading runs behind an old one (`reading: true`); with nothing read yet a call waits 2.5 s and then answers
//                                                   `loading: true` (sessions: []); { available: false, reason } (still a 200) when fm-session is missing or fails.
//                                                   The fleet roles `fm-ask` takes (big-boss and every leader-*, which fm-session never lists) are added from the Herdr
//                                                   tabs named by their role, live when an agent runs in the tab, and left out where a registered session has the name.
//                                                   Names and whether they are live only: no working folder, no process id, no inbox text. Read only
//   GET  /api/transcript-reader/events?reader=<stamp>&sheet=<stamp>&wait=<ms>
//                                                   answers with the build stamps as soon as a page build is newer than the
//                                                   stamp(s) given, or after the wait (at most 30 s) with the same stamps: how an
//                                                   open page learns of a new build at once instead of at its next poll
//   GET  /api/transcript-reader/board?session=<id>  the Tasks board of one session (board.js; board/README.md), as JSON; 404 unless the reader is
//                                                   started with CONN_READER_BOARD=1, and not on the tailnet listeners unless CONN_READER_BOARD_TAILNET=1 too (the TLS one only, reads only)
//   GET  /api/transcript-reader/board-sessions      the sessions that have a board (same flag, same limits)
//   POST /api/transcript-reader/board-{mark,answer,review,round,worker}  the board's writes (board.js): a reply mark, an answer and a review outcome, each behind a flag of its own, and a worker's
//                                                   on/off switch; GET /setup/transcript-reader/board/ is its page (loopback only)
//   GET  /api/transcript-reader/board-reply         the whole text of one reply a card shows (board.js), read only
//   POST /api/transcript-reader/board-send          the card view's message box: the board's flag (CONN_READER_BOARD_SEND=1) and a supervisor session its own
//                                                   transcripts name, then the reader's own Send (below), unchanged
//   POST /api/transcript-reader/sync                the Sync button: reads Herdr again at once, lists every live
//                                                   Claude pane's session that is not listed (unless a person closed
//                                                   or removed it) and rebuilds the pages from the session logs and
//                                                   the fleet records, then answers as state does, with the time
//                                                   it finished. A rebuild already running is waited for, and a second
//                                                   one is made only when a log, Herdr or the list changed since it began
//   POST /api/transcript-reader/copy-sync           the hosted and sealed copies' Sync button: { copy: "bucket" | "hosted" } has the laptop
//                                                   build that copy now (copysync.js: sync.py --seal, or --build-only for the plain copy,
//                                                   as the LaunchAgent would), or joins the build already running, and answers { copy,
//                                                   state: "running" | "done" | "failed", startedAt, finishedAt, message }
//   GET  /api/transcript-reader/copy-sync?copy=<c>  the same state, for the page to ask again until the build is over
//   GET  /api/transcript-reader/steps?conv=<id>     the tool output of one conversation of the local page, { outputs: { "<turn>:<n>": text } },
//                                                   read from out/steps/<id>.json, which the page build writes beside the page (the page itself
//                                                   holds none of it); an empty set for a conversation with none. Read only.
//                                                   With &machine=<id>, asked of that machine's node (`do/steps`), for the laptop and the phone alike.
//   GET  /api/transcript-reader/pins                the pinned messages (pinstore.js: a small owner-only file
//                                                   outside the repo) and their revision
//   POST /api/transcript-reader/pins                { op: "pin", key, conv, at[, description] }, { op: "describe", key, description } or { op: "unpin", key }
//   GET  /api/transcript-reader/stars               the starred sessions of the picker (the same store, in a file
//                                                   beside the pins) and their revision
//   POST /api/transcript-reader/stars               { op: "star", conv } or { op: "unstar", conv }
//   GET  /api/transcript-reader/sheet-flags         the replies marked "should be an answer sheet" or "this sheet is wrong" (a third
//                                                   file beside the pins; turn ids only, never a reply's text) and their revision
//   POST /api/transcript-reader/sheet-flags         { op: "flag", key, conv, at, kind: "missing"|"wrong" } or { op: "unflag", key }
//   GET  /api/transcript-reader/hidden              the messages and replies hidden from the reader's view (a fourth file beside the
//                                                   pins; turn ids only, never a message's text; the agent's session log is never touched)
//                                                   and their revision
//   POST /api/transcript-reader/hidden              { op: "hide", key, conv, at } or { op: "unhide", key }
//   GET  /api/transcript-reader/reply-queue         the shared reply queues (reply ids and times only), with its revision
//   POST /api/transcript-reader/reply-queue         add, remove, clear, restore or import reply queue entries
//   POST /api/transcript-reader/add-tab             { session_id }: lists the session of a live Herdr tab the reading list lacks (state's `tabs`) and
//                                                   builds it at once, answering when the page is built (the closed-pane sweep and the chain
//                                                   walk of every other session are left to the next ordinary rebuild)
//   POST /api/transcript-reader/rerender            {}: builds the pages again now (the worker starts from the code on disk), answers when built
//   POST /api/transcript-reader/send                { session_id, text[, images] }: empties the input box
//                                                   of the one live Herdr pane running that
//                                                   session, then sends the text there. images are the ids
//                                                   upload gave: each is added to the text as a line
//                                                   "Attached image: <absolute path>" (the way Claude Code is
//                                                   pointed at a picture), and the answer then carries the text
//                                                   as sent. With images, text may be empty (not a / command). On the phone: 401 step_up_required
//                                                   when the passcode was last typed over 15 minutes ago, 403 phone_read_only when the phone is read only.
//   POST /api/transcript-reader/upload              { data[, name] }: one photo, base64 in the JSON body every
//                                                   route takes, saved owner-only (0600 in a 0700 folder) as
//                                                   out/uploads/<random>.<png|jpg|gif|webp> after its bytes are
//                                                   checked (see "Photos" below): { id, bytes, type }
//   POST /api/transcript-reader/queue               a hosted copy's Send: { copy: "hosted", id, object:
//                                                   { session_id, text, at } } writes out/hosted/q/<id>.json;
//                                                   { copy: "bucket", id, data } writes the sealed bytes the
//                                                   page made (base64) to out/bucket/q/<id>.json.enc, so the
//                                                   server never sees the text. Nothing is sent to Herdr:
//                                                   drain.js (run by the sync agent) delivers it later.
//   POST /api/transcript-reader/unqueue             takes a queued message back: { copy, id }. { state: "cancelled" } when it
//                                                   was waiting (now never sent) or this server never had it (and now refuses
//                                                   it), { state: "too_late" } when the drain has it, which the receipt then
//                                                   says. The rename the drain claims with and this route's are the same
//                                                   atomic step, so exactly one of them has the message.
//   POST /api/transcript-reader/html-open          { id }: an HTML file the page offers (listed beside it in
//                                                   out/html-files.json) is checked now (still there, under the
//                                                   home or a temp folder, not over the size limit) and given an
//                                                   address: { url, name, size, mtime }
//   POST /api/transcript-reader/image-open          { id }: the same for an image file the page offers (listed in
//                                                   out/image-files.json): { url, name, size, mtime }
//   POST /api/transcript-reader/dir-list            { path }: the folder the Documents view's Files > Folder is showing: { path, shown, name, parent, parent_name,
//                                                   entries: [{ name, kind: dir|md|html|image|code|text|binary|secret, size, mtime }], truncated }. A folder under the home or a
//                                                   temp folder (after links are followed); its entries are its folders and every file in it (a file's kind is what its name says: binary is
//                                                   a kind that is never text, secret a file that may hold secrets, listed and never opened: doctypes.js), dot names (.claude, .treehouse)
//                                                   included, folders first. On every listener: the phone, signed in over the tailnet (passcode, session cookie and token as
//                                                   for every route), is answered what the computer is, unless it is held to named folders (see "What a signed-in phone may
//                                                   do" below). Read only.
//   POST /api/transcript-reader/dir-open            { path }: one file in such a folder, checked as the open routes check one and judged (doctypes.judge), and given the id the page's own
//                                                   build would give it (the same ten letters): { id, name, path, dir, size, mtime, kind: md|html|image|code|text|note, lang, label (code),
//                                                   why: secret|binary|big, limit (note) }. A note is a file the view does not show (a secret file is not read at all). html-open,
//                                                   image-open, md-open and text-open then open that id as they open a listed one. On every listener.
//   POST /api/transcript-reader/text-open           { id }: the code or text file dir-open registered, read now and judged again now: { kind: code|text, lang, label, text, name, size, mtime },
//                                                   or { kind: "note", why, limit, name, size, mtime } with no text (secret, binary, over 2 MB). The whole file, never part of it. On every
//                                                   listener. No route returns the contents of a file that may hold secrets (md-open, html-open, image-open and the files beside
//                                                   a page refuse it too: 403 secret).
//   POST /api/transcript-reader/dir-find            { path, q }: the search box of Files > Folder: the folders and files whose NAME has the words of q, under the folder `path` (checked as dir-list
//                                                   checks one), best first: { path, shown, name, q, results: [{ name, kind: dir|md|html|image|code|text|binary|secret, path, where }], truncated,
//                                                   partial }. `where` is the folder a result is in, from `path` ("" for a file directly in it). Bounded in depth, folders read, matches and time
//                                                   (foldersearch.js); links are not followed; dependency and cache folders (node_modules, .git ...) and, from the home folder, the folders macOS asks
//                                                   permission for are not entered. Names only: no file is opened, and a file that may hold secrets is found by its name with the kind `secret`.
//                                                   On every listener (a phone held to named folders enters no dot folder and names no dot file). Read only.
//   GET  /api/transcript-reader/folder-pins         the folders pinned in Files > Folder (folderpins.js: a small owner-only file in out/, so the computer and the phone share the list):
//                                                   { rev, pins: [{ path, name, shown, pinned, state: ok|gone|blocked|slow }] }, in the order they were pinned. `state` is looked at now:
//                                                   gone (not there, or not a folder), blocked (outside the home and temp folders, or the computer does not let the reader in), slow (did not answer).
//   POST /api/transcript-reader/folder-pins         one change: { op: "add", path } pins a folder dir-list could show (checked as it checks one; its real path is kept), { op: "remove", path }
//                                                   unpins one, whether or not it still exists. The same answer as the GET, and { added } or { removed }. At most 20 (409 too_many). On every listener; the phone
//                                                   is told only of the pins it could open, and adds and removes only those.
//   POST /api/transcript-reader/md-open             { id }: the same for a markdown file the page lists without its text (out/md-files.json:
//                                                   the files of a leader's task folders that no conversation named; out/live/md-files.json:
//                                                   the files the lite page's conversations name), checked now and
//                                                   read: { text, name, size, mtime }. Read only.
//   GET  /api/transcript-reader/html/<key>/<file>   that file, and the files beside it and below it that it names, as
//                                                   they are on disk now, for the page to show in a sandboxed frame
//                                                   (see "HTML files" below); the key in the address is the credential.
//                                                   An image's address serves that image and nothing else.
//   POST /api/transcript-reader/reopen              { session_id }: lists a session whose pane
//                                                   has closed, to read again, and rebuilds
//   POST /api/transcript-reader/close               { session_id }: takes a session off the
//                                                   reading list and rebuilds
//                                                   Both take `machine` for a linked machine's session or closed pane: that machine's node does it (README "Closed panes of a linked machine")
//
// The pages embed private transcripts, so they are served here rather than by the
// shared static handler, which sends Access-Control-Allow-Origin: *. Every route
// uses the Herdr organizer's guard (exact Host and Origin, Fetch-Metadata, token)
// and never sends an Access-Control-Allow-* header.
//
// HTML files. A reply that names an HTML file (a throwaway sketch, a report) gets a button; the page
// asks html-open for an address and shows it in an iframe with sandbox="allow-scripts" and no
// allow-same-origin, so the file's scripts run but cannot reach the reader's origin, cookies, token
// or API. That frame, and the files it loads, send no token, and a sandboxed frame is cross-site
// to everything (Fetch-Metadata, SameSite), so the address itself is the credential: a random key
// minted by html-open (token-guarded), held in memory for an hour of disuse and handed to no one
// else. Every answer carries a Content-Security-Policy that sandboxes the response itself and lets
// the file load only what sits beside it (no network, no frames, no forms, no fetch), and the
// guard still checks Host (so DNS rebinding cannot reach it) and Origin. Only files under the home
// and temp folders are served, only those the page offers (or that a person chose in a folder listing: dir-open), and beside one only files below its own
// folder (never a dot file or folder, never a link out of it, and only the types in ASSET_TYPES);
// an HTML file directly in the home or a temp folder gets its own folder's files and no deeper.
//
// Image files (.png .jpg .jpeg .gif .webp .svg) a reply names are offered the same way (image-open, the same kind of address,
// the same folder and link rules), but the page shows one in an <img> of its own, not a frame, so an SVG's scripts never run
// (an image document runs none), and the address serves that one file and nothing beside it. The response is sandboxed by its own
// policy too, so an SVG opened alone in a tab runs no script either.
//
// A request that came in on the Tailscale listener (server.js, opt-in) first goes through
// tailnet.js: a passcode and a session cookie on top of all of this, with that listener's own
// Host and Origin. Loopback requests do not.
//
// What a signed-in phone may do (the security review of 2026-12-08, finding M2; phonescope.js, tailnet.js):
//   - Files: what the laptop may, the home and temp folders, dot names included, so that whatever opens at the computer opens on the phone (the owner's call of 2026-12-23). The owner can hold
//     the phone to named folders (CONN_READER_PHONE_ROOTS, one of serve.sh's kept settings; @default is ~/workspace and the Firstmate data folders, the audit's list): then only those, never a
//     dot file or folder, never the reader's own out/ or the passcode files. That holds for dir-list, dir-open, dir-find, folder-pins, text-open, md-open, html-open, image-open and the HTML viewer.
//   - Secret files: the list in doctypes.js is the same for every listener, and out/, the passcode files and the files that hold the reader's route keys are on it (listed, never opened).
//   - Another machine's sessions (a node with links): the same actions as this machine's. Its files are asked for under that machine's own phone scope (the "phone-" operations of peerlane.js),
//     which that machine's setting narrows or not; a view the laptop opened of them is not served to the phone.
//   - Send (send, and queue, the hosted copy's Send) and the photos that go with it (upload) ask for the passcode again when it was last typed over 15 minutes ago: 401 step_up_required, and
//     the page posts the passcode to /transcript-reader/stepup (tailnet.js) and sends again.
//   - CONN_READER_PHONE_READONLY=1 (kept by serve.sh): every POST but the ones that only read (READ_ONLY_POSTS) is refused on the phone with 403 phone_read_only: no Send, no upload, no change
//     of pins, stars, hidden items, the reading list or the reply queue.
//
// The reader has its own server, but the token is still never handed out by an endpoint.
// It is written into a page only when the browser opens that page as a top-level
// document (Fetch-Metadata navigate/document), and the page refuses framing and
// cuts off its opener. A script on another page of this origin therefore cannot
// fetch, frame or open a page to read the token, the transcripts or send a prompt.
//
// Writes: reader.py rebuilds the pages when a listed session log changes or a listed
// session's pane closes (dropping it from the reading list), and adds the session
// Herdr has focused to the reading list while a page follows focus. While a linked machine reads the peer lane, every live pane's
// session the list lacks is listed too (adopt), since that machine can press nothing here. While a page is open (it polls, or waits on events; a read of the peer lane counts too) the
// server itself watches the folders of the listed logs and starts the rebuild when one changes, rather than at the page's
// next poll; with no page open it watches nothing and rebuilds nothing. The rebuilds run in one reader.py that stays running
// (worker.js), which falls back to a fresh reader.py for a request it cannot take. Each rebuild also leaves the lite page's files in out/live/
// and the glance feed in out/glance.json (build_prototype.write_live); this module serves the first and reads the second only for open-asks. reopen and close
// change the reading list only on a click in the page, and so does sync, which also lists
// every live Claude, Codex or Copilot pane's session not yet listed, except one a person closed or removed. The other changes to the list that are not a click are the peer lane's (above) and a pane that a listed conversation ran in moving on to a new session (a /clear): the new session is listed (adopt) once it has a log. The pins, stars and sheet-flags files are the only things written outside out/, and only on a pin, an unpin, a star, an unstar, a mark or a cleared mark.
// A prompt reaches a pane only through send, which the page calls on a click, or through
// the hosted copy's queue: queue writes the request to a folder and drain.js sends it later
// through this module's own sendPrompt, so both routes check the pane the same way.
// Nothing here starts, stops or closes a Herdr session, tab or pane.
//
// Claude config folders. A Claude run with another CLAUDE_CONFIG_DIR keeps its sessions/ records and projects/ logs in that
// folder, and Herdr's hook names no session for its pane, so every lookup of a Claude log or running process reads ~/.claude and
// each other config folder (otherClaudeHomes: any ~/.claude* folder with projects/ or sessions/, CLAUDE_CONFIG_DIR, and
// CONN_READER_CLAUDE_HOMES). create({ projectsDir, claudeSessionsDir }) reads those two alone, unless claudeHomes adds more.
//
// Photos. The message bar can attach pictures. A page uploads each one first (upload: the same guard as every
// route, so the same Host, Origin, token and, on the tailnet, sign-in), and then names the saved ids in send, which
// adds their paths to the text. What is saved is decided here, from the bytes and never from the name the page gave:
// PNG, JPEG, GIF and WebP by their headers, and HEIC (an iPhone's) converted to JPEG with macOS's sips because Claude
// Code cannot read HEIC; anything else is refused. A photo is at most 12 MB, a message carries at most 6 photos and
// 30 MB, a saved file has a random name and its type's extension, and the folder holds at most 1 GB, files older than 30
// days being removed as new ones arrive. Saved photos are never served: the folder is under out/, which this module
// claims whole (no route lists or serves it), and the page shows its own thumbnails from the file the person picked.
// The hosted copy's queue cannot carry photos (its text is sealed, and a photo is far past its size), so it takes none.

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createGuard } = require('../herdr-organizer/guard');
const tailnetLane = require('./tailnet');
const doctypes = require('./doctypes');
const phonescope = require('./phonescope');
const deltaStore = require('./delta');
const pinstore = require('./pinstore');
const replyQueueStore = require('./replyqueuestore');
const folderPinsStore = require('./folderpins');
const foldersearch = require('./foldersearch');
const workerLib = require('./worker');
const awakeclock = require('./awakeclock');
const copySyncLib = require('./copysync');
const boardLib = require('./board');
const permissionsLib = require('./permissions');
const connRouteLib = require('./connroute');
const peerFindLib = require('./peerfind');
const permLogLib = require('./permlog');
const { otherClaudeHomes, runningClaudeRecords, runningClaudeSessions, claudeLogLookup } = require('./claude-homes');
const sendConfirm = require('./sendconfirm');
const homeAliasLib = require('../node/homealias');
const peerLaneLib = require('./peerlane');
const sendLedgerLib = require('./sendledger');
const peerShapeLib = require('./peershape');
const peerAsksLib = require('./peerasks');
const { PeerError, withoutFiles } = require('./peers');
const { childEnv, defaultRunner, SESSION_NAME_RE } = require('../herdr-organizer/adapter');
// The store API's code (storeapi/) is loaded only when the flag is on, so a copy of the reader without it, or with the flag off, runs none of it.
const WINDOWED_PAGE = '/setup/transcript-reader/windowed/index.html';

const API = '/api/transcript-reader/';
// The lite page, which the old address (the embedded page's) can be sent to (README "The live page at the old address"), and the words of a flag turned on.
const LIVE_PAGE = '/setup/transcript-reader/out/live/index.html';
const FLAG_ON = new Set(['1', 'on', 'true', 'yes']);
// On a phone (a tailnet listener) set to read only (CONN_READER_PHONE_READONLY=1), these are the only POST routes that stay: they read, or only rebuild what is read. Any other POST, a new one
// included, is refused there, so a route added later is closed to a read-only phone until someone lists it here.
const READ_ONLY_POSTS = new Set(['sync', 'dir-list', 'dir-open', 'text-open', 'dir-find', 'html-open', 'image-open', 'md-open', 'peer-find']);
// The routes that put text in front of an agent: send, and queue (the hosted copy's Send, which drain.js sends later); and upload, the photos that go with a message (without the passcode a stolen
// session could fill out/uploads/ to its cap). On the phone they ask for the passcode again when it was last typed too long ago.
const STEP_UP_ROUTES = new Set(['send', 'queue', 'upload']);
// An answer to a permission ask, question or plan: what it may hold, and how big it can be (four questions of 4,000 typed characters, with room to spare).
const ANSWER_KEYS = ['id', 'shown', 'decision', 'answers', 'note'];
const MAX_ANSWER_BODY_BYTES = 64 * 1024;
const PAGES = new Set(['prototype.html', 'questionnaire.html', 'live/index.html', 'live/sheet.html', 'hosted/index.html', 'hosted/sheet.html', 'bucket/index.html', 'bucket/sheet.html']);
// The hosted copy's objects by their path under out/hosted/ (sync.py names them), and the sealed
// copy's under out/bucket/. The manifest, the pane cache and the upload records are never served.
const OBJECTS = {
  // The lite page's (out/live/): the index, and one conversation's entry (s/), its newest turns (n/, only for a long one: a phone's first load) and answer sheet (a/) each.
  // Its markdown listing (md-files.json) is read by md-open, never served. A conversation of another machine, m/<machine>/s/<id>.json (peers.js), is named by PEER_OBJECT_RE and answered before this rule is asked.
  live: { re: /^(?:index|[san]\/[A-Za-z0-9_-]{1,64})\.json$/, type: 'application/json; charset=utf-8' },
  hosted: { re: /^(?:index|[sdfart]\/[A-Za-z0-9_-]{1,64})\.json$/, type: 'application/json; charset=utf-8' },
  bucket: { re: /^(?:(?:index|[sdfart]\/[A-Za-z0-9_-]{1,64})\.json\.enc|k\/params\.json)$/, type: 'application/octet-stream' },
};
// The shell pages of a copy: opened in a tab (and so given the token), or, for the offline copy's cache, fetched by the page itself
// with the token it already holds (see servePage).
// The script policy of a page (the spec's Q12 option B, README "One list"). Every page of the reader carries its own policy in a <meta http-equiv="Content-Security-Policy">, written by the
// build (prototype/template.html, build_prototype.fill_template): script-src is the hash of the page's one inline script, so the browser runs that script and nothing else (no inline
// handler, no javascript: address, no script tag in drawn text), and default-src 'none' leaves connect-src, img-src and frame-src to their own entries. The server sends the same policy as
// a header too, with frame-ancestors (which a meta tag cannot carry): a policy in the response holds from the first byte, whatever the markup before the meta looks like, and the page
// can never be served under a weaker one than the build wrote. Only a plain policy text is taken from the page; anything else leaves the header as it was, frame-ancestors alone.
const POLICY_META = /<meta http-equiv="Content-Security-Policy" content="([A-Za-z0-9 ;'\-:*+\/=._]{1,1500})">/;
function pagePolicy(html) {
  const found = POLICY_META.exec(html);
  return found && !/frame-ancestors/.test(found[1]) ? found[1].trim().replace(/;\s*$/, '') + "; frame-ancestors 'none'" : "frame-ancestors 'none'";
}
const SHELL_PAGES = new Set(['hosted/index.html', 'hosted/sheet.html', 'bucket/index.html', 'bucket/sheet.html']);
// What sits beside a copy's shell pages and holds no transcript: the offline copy's service worker, its manifest and icons (sync.py).
const STATIC_TYPES = {
  'sw.js': 'text/javascript; charset=utf-8', 'manifest.webmanifest': 'application/manifest+json; charset=utf-8',
  'icon-180.png': 'image/png', 'icon-512.png': 'image/png',
};
const TOKEN_HEADER = 'x-transcript-reader-token';
const BOARD_PAGE = '/setup/transcript-reader/board/';
const HTML_ROUTE = API + 'html/';
const HTML_FILES = 'html-files.json';  // beside the page: id -> path (build_prototype.write_page)
const IMAGE_FILES = 'image-files.json';  // the same for the images the page offers
const MD_FILES = 'md-files.json';  // the same for the markdown files the page lists without their text (a leader's task folders)
const LIVE_MD_FILES = 'live/md-files.json';  // and for the markdown files the lite page's conversations name: it lists them without their text too
const HTML_ID_RE = /^[0-9a-f]{10}$/;
const PEER_OBJECT_RE = /^m\/([a-z][a-z0-9-]{0,15})\/s\/([A-Za-z0-9_-]{1,64})\.json$/;  // out/live/m/<machine>/s/<id>.json: a conversation of another machine
const PEER_SHEET_RE = /^m\/([a-z][a-z0-9-]{0,15})\/a\/([A-Za-z0-9_-]{1,64})\.json$/;  // and m/<machine>/a/<id>.json: its answer sheet, for a client that reads `machine`
// What kind of file a name is, which files may hold secrets, text by content and the size limits: doctypes.js (the one place). A file beside an HTML page may be larger than a page (a picture).
const { HTML_PAGE_RE, IMAGE_FILE_RE, MD_FILE_RE, MAX_HTML_BYTES, MAX_IMAGE_BYTES, MAX_DOC_BYTES, TEXT_MAX_BYTES, SNIFF_BYTES } = doctypes;
const MAX_ASSET_BYTES = 32 * 1024 * 1024;
const SECRET_REFUSAL = 'That file may hold secrets, so the reader does not open it. Open it in your editor.';
const VIEW_IDLE_MS = 60 * 60 * 1000;
const MAX_VIEWS = 64;
const TEXT_UTF8 = (type) => type + '; charset=utf-8';
// What a shown file may load from its folder: its pages, styles, scripts and pictures. Fonts, media and
// anything else are not served (a font or a module script is a CORS fetch, which this server never answers).
const ASSET_TYPES = {
  '.html': TEXT_UTF8('text/html'), '.htm': TEXT_UTF8('text/html'), '.css': TEXT_UTF8('text/css'), '.js': TEXT_UTF8('text/javascript'),
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.webp': 'image/webp', '.avif': 'image/avif',
  '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.bmp': 'image/bmp',
};
// The file's own scripts and styles run (inline, or from beside it) and nothing leaves: no network, no frames, no forms.
// "sandbox allow-scripts" makes the response itself a sandboxed page whatever frames it, or opens it alone in a tab.
const VIEW_CSP = ["sandbox allow-scripts", "default-src 'none'", "script-src 'self' 'unsafe-inline'", "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:", "font-src 'self' data:", "media-src 'self' data: blob:", "connect-src 'none'", "frame-src 'none'",
  "object-src 'none'", "form-action 'none'", "base-uri 'self'", "frame-ancestors 'self'"].join('; ');
const ASSET_CSP = "sandbox; default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'self'";
// The reader's own script, added to the end of every HTML page a frame is given (prototype/htmlframe.js). A sandboxed frame is another origin to the reader page, so the page cannot see what is
// selected in it: this script tells the page (a postMessage to the parent with the selected words, the heading above them and their place), so "Comment on this" works in the file as it does in a
// markdown one. It runs under the file's own policy (inline scripts are allowed above), reaches nothing of the reader and does nothing when the file is opened alone. The end of the file is
// where it is put because anything after </html> is read as the end of the body, so no file's structure, doctype or quirks mode changes. Without the file (an install that lacks it) pages are served as they are.
const FRAME_TAIL = (() => {
  try { return Buffer.from('\n<script>' + fs.readFileSync(path.join(__dirname, 'prototype', 'htmlframe.js'), 'utf8') + '</script>\n', 'utf8'); } catch { return Buffer.alloc(0); }
})();
// Names the copy of the repo whose pages this server serves, so reader.py and serve.sh can tell
// their own copy's server from another copy's on the same port (reader.py's copy_id computes the same).
const COPY_HEADER = 'x-transcript-reader-copy';
const copyId = (root) => crypto.createHash('sha256').update(fs.realpathSync(root)).digest('hex').slice(0, 16);
// The templates carry this tag; the server fills it in at serve time, so the built
// file never holds a token and the build-time script hash stays valid. The page's
// payload escapes every "<", so the tag cannot occur in transcript text.
const TOKEN_SLOT = '__READER_TOKEN__';
const TOKEN_META = '<meta name="reader-token" content="' + TOKEN_SLOT + '">';
// The lite page also carries an empty reader-turns tag: on a phone's listener the server writes the number of newest turns the page draws into it (turnwindow.js, README "The lite
// page on a phone"), so the biggest conversations fit a phone's memory. A page opened on the laptop's listener keeps it empty and draws every turn.
const TURNS_META = '<meta name="reader-turns" content="">';
const PHONE_TURNS = 150;
// An empty reader-node tag, filled in by the reader of a shared machine's node alone: only such a page makes an iPhone's HEIC a JPEG itself (attach.js).
const NODE_META = '<meta name="reader-node" content="">';
const SESSION_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const COPILOT_EVENTS = 'events.jsonl';
const COPILOT_SEND_REFUSAL = 'Sending to Copilot is not supported yet.';
// What a running Copilot process writes to its own log each time it shows a session: at its start, and at every /resume and /new.
const COPILOT_REGISTERED_RE = /(\d{4}-\d\d-\d\dT[\d:.]+Z) \[[A-Z]+\] Registering foreground session: ([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/g;
const COPILOT_PANES_KEEP_DAYS = 14;
const COPILOT_LOG_READ_MAX = 64 * 1024 * 1024;
const CODEX_ROLLOUT_RE = /^rollout-.*-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:\.jsonl)?$/;
const PANE_ID_RE = /^w[A-Za-z0-9]{1,10}:p[A-Za-z0-9]{1,10}$/;
// Newline and tab are the only control characters a message may carry, so no escape
// sequence (such as the end of a bracketed paste) can reach the terminal.
const CONTROL_RE = /[\u0000-\u0008\u000b-\u001f\u007f]/;
const MAX_TEXT = 4000;
const SENDABLE = new Set(['idle', 'working', 'done']);
// What a send answers when the agent waits at a question: Herdr reports a permission prompt as `blocked`, and the reader reads the screen for the
// choice prompts and question dialogs it does not report that way (sendconfirm.js).
const BLOCKED_REFUSAL = 'The agent is waiting at a permission prompt or question, so nothing was sent. Answer it in Herdr first.';
// After Herdr has taken a message, the session's log is read for it this many times, this far apart (about 10 s), before it is said not to have arrived.
const DELIVERY_POLLS = 40;
const DELIVERY_POLL_MS = 250;
// Text left unsent in the pane's input box would join the front of a message, so send
// empties the box first. Ctrl+K and Ctrl+U delete to the end and the start of one screen
// line, and at a line's end or start remove the line break, so pairs of them empty the box
// from wherever the cursor is, and neither interrupts a working agent the way Ctrl+C or
// Esc would. Claude Code ignored a burst of 32 pairs in one write (25 went through), so the
// keys go a few pairs per call with a pause between. 25 calls clear 100 screen lines.
const CLEAR_KEYS = ['ctrl+k', 'ctrl+u', 'ctrl+k', 'ctrl+u', 'ctrl+k', 'ctrl+u', 'ctrl+k', 'ctrl+u'];
const CLEAR_CALLS = 25;
const CLEAR_PAUSE_MS = 40;
// Codex opens a skill autocomplete popup for a leading `$`; let it settle before Herdr submits the prompt.
const CODEX_SKILL_SETTLE_MS = 1200;
const MAX_BODY_BYTES = 16 * 1024;
// Photos (see above). prototype/attach.js holds the first three for the page's own checks; a test keeps them equal.
const MAX_PHOTOS = 6;
const MAX_PHOTO_BYTES = 12 * 1024 * 1024;
const MAX_PHOTOS_BYTES = 30 * 1024 * 1024;
// A photo travels as base64 inside a JSON body (the guard takes only application/json), a third larger than the file.
const MAX_UPLOAD_BODY_BYTES = Math.ceil(MAX_PHOTO_BYTES * 4 / 3) + 4096;
// The longest side given to a HEIC that is too big as a JPEG for another machine (the longest side a node's own page draws too, attach.js).
const FAR_PHOTO_SIDE = 4096;
const UPLOADS = 'uploads';
const UPLOAD_NAME_RE = /^[0-9a-f]{32}\.(?:png|jpg|gif|webp)$/;
const UPLOAD_KEEP_MS = 30 * 24 * 60 * 60 * 1000;
const UPLOAD_TEMP_KEEP_MS = 60 * 60 * 1000;
const UPLOADS_FULL_BYTES = 1024 * 1024 * 1024;
const HEIC_BRANDS = new Set(['heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'mif1', 'msf1']);
// A queued send carries up to MAX_TEXT characters, sealed and in base64, so its route takes a larger body.
const MAX_QUEUE_BODY_BYTES = 64 * 1024;
const MAX_QUEUED = 50;
// Messages taken back leave an empty .cancelled-<id> file in q/ for drain.js to forget after two days.
const MAX_TOMBSTONES = 200;
const cancelledName = (id) => '.cancelled-' + id;
const QUEUE_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const SEALED_MAGIC = Buffer.from('HRC1');
const SCAN_TTL_MS = 700;
// A page that has just opened asks for the state once, and its dock cannot name a pane until it comes: a reading this old is answered at once, and a new one is
// taken meanwhile, which the page's next call (two seconds on) sees. Every later call, and Send, wants a fresh one.
const BOOT_SCAN_MAX_AGE_MS = 10000;
// Between two rebuilds, a short pause: a log changed during a rebuild is picked up by the next one at once, and a writer that
// writes without a pause does not start rebuilds faster than a build can finish.
const REBUILD_GAP_MS = 250;
// And between the starts of two rebuilds started because logs changed, at least this. A rebuild costs the worker what changed in the
// logs, which is little, so without a limit a session that writes every second is rebuilt for every second, and the cost is each
// build's page published and read again by every open page. The first write after a quiet spell is rebuilt for at once; the writes that
// follow within this are rebuilt for together, once it is over, so a new reply is on the page within this much of being written (a
// rebuild that took longer than this is followed by the pause above alone).
const REBUILD_EVERY_MS = 2000;
// While a page is open, the logs are looked at this often besides the file system's own notice (which can be missed), and a
// page seen this recently keeps the server watching.
const SWEEP_MS = 500;
const PRESENCE_MS = 20000;
const MAX_WAIT_MS = 30000;
const WARM_MS = 60 * 60 * 1000;  // a page seen this recently keeps the rebuild worker running while it idles
const RETRY_AFTER_FAILURE_MS = 30000;
// A rebuild that has not ended after this long (of the time the machine was awake: a sleep is not counted, see `awake` in create) is given up, its worker replaced, and what waits on it (a Sync, the next rebuild) let go. The worker is judged by its own silence long before
// this (worker.js), so this is the net under that: nothing a hung process or a promise that never settles does can hold every later rebuild and every Sync for good, as one did
// (25 November: pages in Conn, a browser and on the phone stopped for 34 minutes, and a Sync did nothing).
const BUILD_HARD_MS = 15 * 60 * 1000;
const HUNG_CHECK_MS = 30000;
// The reader.py commands that rebuild the whole page as a changed log does (the sweep for closed panes and every chain walk included). `tab`'s is a quick one that leaves those to the next rebuild,
// so a Sync that waited for it still needs its own.
const WHOLE_REBUILDS = new Set(['rebuild', 'adopt', 'follow', 'reopen', 'close']);
// A rebuild run by one reader.py of its own (the worker could not take it) is given this long: a cold run on a busy machine took over the minute it used to get.
const ONE_SHOT_MS = 3 * 60 * 1000;
// A rebuild that takes this long is worth a line in the log even when it works.
const SLOW_REBUILD_MS = 30000;
// The line a build prints for what it wrote (build_prototype.writes_line):
// `Bytes written: <n> in <k> files (embedded page <written|off>; page <n>, live <n>, parsed <n>, tool output <n>, other <n>)`. A rebuild's output holds one (a worker says it once for
// both builders) or two (each builder in its own process): their sum, or null when the output has none (an older reader.py, or a stand-in). `kinds` is the part of the line after the
// semicolon, summed the same way, as `name n` pairs in the order the builder names them.
function bytesWrittenIn(output) {
  let bytes = 0;
  let files = 0;
  let page = null;
  const kinds = new Map();
  for (const match of String(output || '').matchAll(/^Bytes written: (\d+) in (\d+) files? \(embedded page (written|off)(?:; ([^)]*))?\)$/gm)) {
    bytes += Number(match[1]); files += Number(match[2]); page = match[3];
    for (const part of (match[4] || '').split(', ')) {
      const pair = /^(.+) (\d+)$/.exec(part);
      if (pair) kinds.set(pair[1], (kinds.get(pair[1]) || 0) + Number(pair[2]));
    }
  }
  return page ? { bytes, files, page, kinds: [...kinds].map(([name, size]) => `${name} ${size}`).join(', ') } : null;
}
// A markdown file opened on request is read for at most this long, and a folder whose read did not answer is not asked again for the hold: macOS
// holds Downloads and Desktop behind a permission dialog for an app, and until it is answered an open there waits for good (the build side of this is
// prototype/bounded_read.py). The read is asynchronous, so a file that never answers costs a request and a pool thread, never the whole server.
const MD_READ_MS = 5000;
const MD_HOLD_MS = 5 * 60 * 1000;

class RequestError extends Error {
  constructor(message, status = 400, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

function send(res, status, body) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(JSON.stringify(body));
}

function fail(res, status, code, message) {
  send(res, status, { status: 'error', code, message });
}

function readJsonBody(req, limit = MAX_BODY_BYTES, tooLong = { message: 'Message too long.', code: 'error' }) {
  return new Promise((resolve, reject) => {
    let size = 0;
    let done = false;
    const chunks = [];
    req.on('data', (chunk) => {
      if (done) return;
      size += chunk.length;
      if (size > limit) { done = true; reject(new RequestError(tooLong.message, 413, tooLong.code)); return; }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (done) return;
      done = true;
      try {
        const value = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
        if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('not an object');
        resolve(value);
      } catch { reject(new RequestError('Invalid JSON body.')); }
    });
    req.on('error', () => { if (!done) { done = true; reject(new RequestError('Request failed.')); } });
  });
}

// The message exactly as the page showed it, or a RequestError saying why not.
function checkText(value) {
  if (typeof value !== 'string') throw new RequestError('Write a message first.');
  const text = value.replace(/\r\n?/g, '\n').trim();
  if (!text) throw new RequestError('Write a message first.');
  if (text.length > MAX_TEXT) throw new RequestError('The message is over ' + MAX_TEXT + ' characters.', 413, 'too_long');
  if (CONTROL_RE.test(text)) throw new RequestError('The message contains control characters.');
  // Herdr would read a leading dash as an option.
  if (text.startsWith('-')) throw new RequestError('The message cannot start with a dash.');
  return text;
}

function parseJson(text) {
  try { return JSON.parse(text); } catch { return null; }
}

const megabytes = (bytes) => (bytes / 1024 / 1024).toFixed(bytes < 10 * 1024 * 1024 ? 1 : 0) + ' MB';

// What a photo's bytes say it is: { ext, type } for a PNG, JPEG, GIF or WebP, { heic: true } for an iPhone's HEIC, else null.
// The headers are read, not just the first bytes (a PNG must open with its IHDR chunk and a size, a GIF with its screen size,
// a JPEG with a marker a JPEG can start with, a WebP with a size that fits the file), so a text file or a page renamed .png is refused.
function sniffImage(b) {
  const at = (from, to) => b.toString('latin1', from, to);
  if (b.length >= 24 && b.readUInt32BE(0) === 0x89504e47 && b.readUInt32BE(4) === 0x0d0a1a0a && at(12, 16) === 'IHDR'
    && b.readUInt32BE(16) > 0 && b.readUInt32BE(20) > 0) return { ext: '.png', type: 'image/png' };
  if (b.length >= 20 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff
    && ((b[3] >= 0xe0 && b[3] <= 0xef) || [0xc0, 0xc1, 0xc2, 0xc4, 0xdb, 0xfe].includes(b[3]))) return { ext: '.jpg', type: 'image/jpeg' };
  if (b.length >= 13 && /^GIF8[79]a$/.test(at(0, 6)) && b.readUInt16LE(6) > 0 && b.readUInt16LE(8) > 0) return { ext: '.gif', type: 'image/gif' };
  if (b.length >= 20 && at(0, 4) === 'RIFF' && at(8, 12) === 'WEBP' && ['VP8 ', 'VP8L', 'VP8X'].includes(at(12, 16))
    && b.readUInt32LE(4) + 8 <= b.length) return { ext: '.webp', type: 'image/webp' };
  if (b.length >= 16 && at(4, 8) === 'ftyp' && HEIC_BRANDS.has(at(8, 12))) return { heic: true };
  return null;
}

// Where a path really is, as the file system resolves it: the nearest existing
// part goes through realpath (symlinks, and macOS's own case and Unicode folding),
// and the missing rest is appended as spelled.
function realLocation(full) {
  const rest = [];
  let head = full;
  for (;;) {
    try { return path.join(fs.realpathSync.native(head), ...rest); } catch { /* not there: try its parent */ }
    const parent = path.dirname(head);
    if (parent === head) return full;
    rest.unshift(path.basename(head));
    head = parent;
  }
}

// Any request whose path lands in out/ belongs to the reader, however it is spelled (encoded
// slashes, doubled slashes, another letter case or Unicode form, a symlink), so no static
// handler ever serves a page or the reading list with a wildcard CORS header. Both spellings
// are checked: the parsed URL, and the raw one that a static file handler would decode.
function requestsOut(root, outDir, req, url) {
  const realOut = realLocation(outDir);
  for (const spelling of [url.pathname, req.url.split('?')[0]]) {
    let decoded;
    try { decoded = decodeURIComponent(spelling); } catch { return { inside: true, name: '' }; }
    const real = realLocation(path.join(root, decoded));
    if (real === realOut || real.startsWith(realOut + path.sep)) return { inside: true, name: path.relative(realOut, real) };
  }
  return { inside: false };
}

// For a server that serves repo files for other apps (setup/organizer-serve.sh): whether the request
// names the reader's out/ folder, which that server must refuse.
function namesReaderOut(root, req) {
  let url;
  try { url = new URL(req.url, 'http://localhost'); } catch { return true; }
  return requestsOut(root, path.join(root, 'setup', 'transcript-reader', 'out'), req, url).inside;
}

function canonicalSessionId(value) {
  if (typeof value !== 'string') return null;
  if (SESSION_ID_RE.test(value)) return value;
  if (path.basename(value) === COPILOT_EVENTS && SESSION_ID_RE.test(path.basename(path.dirname(value)))) return path.basename(path.dirname(value));
  const match = CODEX_ROLLOUT_RE.exec(path.basename(value));
  return match ? match[1] : null;
}


// A pane's name as Herdr shows it: its own label, else its tab's label, else the terminal title.
function readSnapshot(name, snapshot) {
  const tabLabels = new Map((snapshot.tabs || []).map((tab) => [tab.tab_id, tab.label || '']));
  const panes = [];
  for (const pane of snapshot.panes || []) {
    const sessionId = (pane.agent_session || {}).value;
    if (typeof pane.pane_id !== 'string' || !PANE_ID_RE.test(pane.pane_id)) continue;
    panes.push({
      pane_id: pane.pane_id,
      session_id: canonicalSessionId(sessionId),
      agent: typeof pane.agent === 'string' ? pane.agent : null,
      status: typeof pane.agent_status === 'string' ? pane.agent_status : 'unknown',
      label: String(pane.label || tabLabels.get(pane.tab_id) || pane.terminal_title_stripped || pane.pane_id).slice(0, 120),
    });
  }
  return { name, focused: typeof snapshot.focused_pane_id === 'string' ? snapshot.focused_pane_id : null, panes };
}


// The clock `create` is given unless a test gives its own.
const wallNow = () => Date.now();

function create({
  root, port, runner = defaultRunner, env = process.env, now = wallNow,
  // The clock that ages and silences are counted on (a rebuild's age, a worker's silence): `now` less the time the machine slept. A test that gives its own `now` gets that same clock here, and
  // gives another to show a sleep.
  awake = (now === wallNow ? awakeclock.processClock().now : now),
  pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  herdrBin = 'herdr', pythonBin = 'python3', fmSessionBin, registeredColdWaitMs, projectsDir: projectsOption, claudeSessionsDir: claudeSessionsOption,
  // The config folders of a Claude run with another CLAUDE_CONFIG_DIR, whose projects/ and sessions/ are read like ~/.claude's: left
  // out, they are found (otherClaudeHomes) unless the two folders above are given, which means a test or a lab reading only those.
  claudeHomes,
  codexSessionsDir = path.join(os.homedir(), '.codex', 'sessions'),
  // The Copilot CLI's home: session-state/<session id>/events.jsonl is a conversation, logs/process-<start>-<pid>.log a running process's own log.
  copilotHomeDir = path.join(os.homedir(), '.copilot'),
  outDir = path.join(root, 'setup', 'transcript-reader', 'out'), token,
  pinsFile = pinstore.defaultFile(env),
  starsFile = pinstore.defaultStarsFile(env),
  sheetFlagsFile = pinstore.defaultSheetFlagsFile(env),
  hiddenFile = pinstore.defaultHiddenFile(env),
  replyQueueFile = path.join(outDir, 'reply-queue.json'),
  folderPinsFile = path.join(outDir, 'folder-pins.json'),
  // How many searches of a folder (dir-find) may walk at once: the next is told to wait (429). Each walk is bounded by itself (foldersearch.js).
  maxFinds = 3,
  permissionsFile = permissionsLib.defaultFile(env),
  permissionsHookFile = permissionsLib.defaultHookFile(env),
  // Where an HTML file may be shown from, as in build_prototype.resolve_mention: the home folder and the temp folders.
  homeDir = os.homedir(), tempRoots = ['/tmp', os.tmpdir()],
  // Other spellings of the home folder that name this machine's own (setup/node/homealias.js: on the shared node a link makes /Users/<name> and /home/<name> one folder).
  // A path the page or a listing gives under one of them is read under the home before it is resolved. None on the owner's Mac, so nothing changes there.
  homeAliases = [],
  // False on a node of a shared machine (server.js with --socket): no offline copy is built there, so the passphrase flow of the sealed copy never runs on a machine other people use.
  offlineCopies = true,
  // True for the reader of a shared machine's node (server.js): the pages it serves say so, on every listener. Linux cannot convert HEIC, so those pages do.
  sharedNode = false,
  // The session ids sendPrompt accepts, when not the reading list's: drain.js sends to the
  // conversations of the hosted copy it drains.
  sendable = null,
  // { ip, port, passcodeFile[, https: { host, port }] } when server.js also listens on the Mac's Tailscale address
  // (tailnet.js), and with https on a TLS listener there too under the machine's Tailscale name (host); handle()
  // then takes the listener a request came in on.
  tailnet = null,
  // Where the tailnet listener writes its sign-in record (a line of text each); the server's stderr when left out.
  log = undefined,
  // Rebuilds in one reader.py that stays running (worker.js) instead of a new one each time; server.js turns it on.
  worker = false,
  // Watching the listed logs while a page is open, and answering `events` as a build is published; server.js turns it on.
  watch = false, sweepMs = SWEEP_MS,
  // macOS's converter for an iPhone's HEIC photos (an absolute path, so the server's own PATH does not matter).
  sipsBin = '/usr/bin/sips',
  // The least time between the starts of two rebuilds that changed logs started (REBUILD_EVERY_MS); a test of something else asks for none.
  rebuildEveryMs = REBUILD_EVERY_MS,
  // How long a markdown file opened on request may take to read (MD_READ_MS); a test of that asks for less.
  mdReadMs = MD_READ_MS,
  // The Tasks board's data routes (board.js): true or an options object turns them on (the default follows CONN_READER_BOARD=1).
  board: boardOption,
  // Claude's permission asks answered from the page (permissions.js): true or an options object turns it on (the default follows CONN_READER_PERMISSIONS=1).
  permissions: permissionsOption,
  // The store-backed API (S2, storeapi/): off unless this is set (server.js sets it from CONN_READER_STORE_API). { store, watch, compat }: the
  // store's folder or file, Herdr watch timings, and whether the compatibility writers keep out/pane-labels.json (and glance.json) current.
  // With it on, Herdr is watched through its event stream instead of read on a timer, the routes in storeapi/index.js answer, and the windowed
  // lite page is served. Every old route and page is unchanged.
  storeApi: storeApiOption = null,
  // The old address (out/prototype.html, the embedded page) sends a tab to the lite page (S4a): true or false, or left out to follow the environment:
  // CONN_READER_LIVE_ALIAS on, or the build's CONN_READER_SKIP_EMBEDDED_PAGE on (a build that writes no embedded page has nothing else to answer there).
  liveAlias: liveAliasOption,
  // The route for Conn (connroute.js): true, or an object { file } naming where its key is published ('' for nowhere; else CONN_READER_CONN_FILE, else
  // ~/.config/conn-transcript-reader/conn-route.json). Left out it is off, so a test that makes a server never writes the owner's file: server.js turns it on for the
  // reader itself (main), unless CONN_READER_CONN_ROUTE=0. It needs the fixed port the server is given (the Host check and the record use it), so not port 0. The key is made here and written only by publishConn(), which server.js calls once the reader is listening.
  connRoute: connRouteOption,
  // The links of this node to other machines (peers.js, README "One list"): a supervisor, or none. With links the lite page's index lists the other machines' sessions too and their
  // conversations are served under live/m/<machine>/; without, nothing in this file differs from a node that never heard of them.
  peers = null,
  // The peer lane (peerlane.js): { machine: { id, label, tier }, commit } makes this node answer another machine's node on the listener kind 'peer' (server.js opens it on a unix socket).
  peerLane: peerLaneOption = null,
} = {}) {
  const homeAlias = homeAliasLib.create({ homeDir, aliases: homeAliases });
  const projectsDir = projectsOption || path.join(os.homedir(), '.claude', 'projects');
  const claudeSessionsDir = claudeSessionsOption || path.join(os.homedir(), '.claude', 'sessions');
  // The Claude config folders read besides ~/.claude, looked at again each time: a new account's folder shows up with no restart.
  const otherHomes = () => (claudeHomes !== undefined ? claudeHomes : (!projectsOption && !claudeSessionsOption ? otherClaudeHomes({ env }) : []));
  const claudeProjectDirs = () => [projectsDir, ...otherHomes().map((home) => path.join(home, 'projects'))];
  const claudeLogs = claudeLogLookup(claudeProjectDirs);
  const claudeSessionDirs = () => [claudeSessionsDir, ...otherHomes().map((home) => path.join(home, 'sessions'))];
  // Every request a guard refuses is one line in the server's log (tailnet.js refusalLog), on the loopback listener here and on the tailnet ones in their lanes.
  const guard = createGuard({ port, token, tokenHeader: TOKEN_HEADER, onRefuse: tailnetLane.refusalLog({ listener: 'loopback', log: log || undefined, now }) });
  // tailnet.words: what the sign-in and refusal pages call this machine and its passcode command, when it is not the laptop (a node).
  const phoneSite = tailnet && tailnet.words ? { ...tailnetLane.READER_SITE, ...tailnet.words } : undefined;
  const here = phoneSite ? phoneSite.where : 'laptop';  // what a phone's upload and Send errors call this machine
  const laneOptions = tailnet && { token: guard.token, tokenHeader: TOKEN_HEADER, passcodeFile: tailnet.passcodeFile, now, ...(log ? { log } : {}), ...(phoneSite ? { site: phoneSite } : {}) };
  const lane = tailnet && tailnetLane.create({ ...laneOptions, ip: tailnet.ip, port: tailnet.port || port });
  // The TLS listener's lane: the same passcode file, sessions and token, its own Host and Origin (https://<name>:<port>).
  const httpsLane = tailnet && tailnet.https && tailnetLane.create({ ...laneOptions, ip: tailnet.ip, host: tailnet.https.host, scheme: 'https', port: tailnet.https.port });
  // The guard that holds for a request: the loopback one, or the tailnet listener's (its own
  // Host and Origin, the same token). Set by handle().
  const guards = new WeakMap();
  const lanesOf = new WeakMap();  // the tailnet lane (sign-in, session) a phone's request came through, set by handle()
  const guardFor = (req) => guards.get(req) || guard;
  // The answer to a request the guard refused: the short page for a tab opening the address, otherwise plain(), the route's own answer.
  // On the laptop's listener the page names the full page and no launch address (the phone's listeners have neither the full page nor the laptop's own address to offer).
  const refused = (req, res, verdict, plain) => tailnetLane.refuse(req, res, verdict, guardFor(req).origin, plain, /^tailnet/.test(listeners.get(req) || '') ? phoneSite : tailnetLane.LAPTOP_SITE);
  const listeners = new WeakMap();  // the listener each request came in on, for the phone's scope (W3)
  const readerScript = path.join(root, 'setup', 'transcript-reader', 'reader.py');
  const copy = copyId(root);
  const runEnv = () => childEnv(env);
  const flagValue = (name) => String(env[name] || '').trim().toLowerCase();
  // A phone set to read only (serve.sh keeps CONN_READER_PHONE_READONLY): see READ_ONLY_POSTS.
  const phoneReadOnly = FLAG_ON.has(flagValue('CONN_READER_PHONE_READONLY'));
  const liveAlias = liveAliasOption !== undefined ? Boolean(liveAliasOption) : FLAG_ON.has(flagValue('CONN_READER_LIVE_ALIAS')) || FLAG_ON.has(flagValue('CONN_READER_SKIP_EMBEDDED_PAGE'));
  const logPaths = new Map();  // Codex and Copilot logs found, by session id
  let scanned = null;
  let scanning = null;
  const focusSeen = new Map();
  const focus = { seq: 0, herdr: null };
  const build = { running: null, lastEnd: 0, lastStart: -Infinity, failedAt: 0, error: null, failedAdds: new Map(), paneClosed: false, newest: 0, rebuiltFor: 0, failures: 0, failingSince: 0 };

  // Listed sessions seen running in a pane. One that leaves while Herdr still answers had
  // its pane closed or cleared, so a rebuild runs and reader.py drops it from the list.
  const seenLive = new Set();
  let sending = false;
  const pins = pinstore.create({ file: pinsFile, now });
  pins.normalize();  // a pins file from before is oldest first; the newest pin goes first now, in the file and so on every page
  const stars = pinstore.createStars({ file: starsFile, now });
  stars.normalize();  // a stars file from before is oldest first; Conn's row reads the file as it stands, and the newest star goes first
  const sheetFlags = pinstore.createSheetFlags({ file: sheetFlagsFile, now });
  const hidden = pinstore.createHidden({ file: hiddenFile, now });
  const replyQueue = replyQueueStore.create({ file: replyQueueFile, now });
  const folderPins = folderPinsStore.create({ file: folderPinsFile, now });
  // The store API's own object (routes, stream, compatibility writers), made once the stars store it reads exists.
  const paneWatch = storeApiOption ? require('./storeapi/herdr-watch').createPaneWatch({
    runner, herdrBin, env, readSnapshot, runEnv: () => runEnv(), sessionNameOk: (name) => SESSION_NAME_RE.test(name), ...(storeApiOption.watch || {}),
  }) : null;
  const storeApi = storeApiOption ? require('./storeapi').createStoreApi({
    store: storeApiOption.store || {}, env, now, outDir, watch: paneWatch, stars, send, fail, RequestError, compatWrite: storeApiOption.compat || false,
    pageSource: () => storeApiPage(), pollMs: storeApiOption.pollMs,
  }) : null;
  // The recent builds of the reader page, for answering what changed since the one an open page holds (delta.js).
  const deltas = deltaStore.create();
  // A reader that runs for real (watch: server.js turns it on) remembers each board on disk and reads them all once at start (board.js says why); a test's does not.
  const board = boardLib.create({ root, env, now, pythonBin, persistDir: watch ? boardLib.boardCacheDir(env) : null, warm: watch, ...(boardOption && typeof boardOption === 'object' ? boardOption : {}), ...(boardOption ? { enabled: true } : {}) });
  // Claude Code's permission asks, question dialogs and plan approvals, answered from the page (permissions.js). The hook (hooks/permission-hook.py) posts an ask
  // and waits; the page shows it and answers it. Off unless CONN_READER_PERMISSIONS=1 (a node: `node.sh asks on`). Herdr is asked afresh for the pane at each answer.
  const permLog = permLogLib.create();
  const permissionsOn = permissionsOption === true || (permissionsOption && typeof permissionsOption === 'object') || env.CONN_READER_PERMISSIONS === '1';
  // A helper agent writes its calls in a log of its own, beside its session's.
  const askLog = (record) => {
    const main = claudeLogPath(record.session_id);
    return main && record.agent ? path.join(main.replace(/\.jsonl$/, ''), 'subagents', `agent-${record.agent}.jsonl`) : main;
  };
  // An ask not yet tied to a call is looked up by what it asked (a plan by its name), and only a result written since it was asked is its own.
  const untied = (record) => ({ byName: record.kind === 'plan', since: record.at * 1000 });
  const permissions = permissionsLib.create({
    now, enabled: Boolean(permissionsOn), listed: () => listed(),
    file: permissionsFile, hookFile: permissionsHookFile,
    denyInterrupts: env.CONN_READER_PERMISSIONS_DENY_CONTINUES !== '1',
    // 'blocked' when Herdr says so, or when the pane's screen shows a dialog (Herdr reads a question with several choices as idle).
    paneStatus: async (sessionId, { fresh = false } = {}) => {
      const sessions = await scan(fresh ? { fresh: true } : {});
      const matches = sessions.flatMap((session) => session.panes.filter((pane) => pane.session_id === sessionId).map((pane) => ({ ...pane, herdr: session.name })));
      if (matches.length !== 1) return null;
      if (matches[0].status === 'blocked') return 'blocked';
      const screen = await paneScreen(matches[0]);
      return screen !== null && sendConfirm.choiceOnScreen(screen) ? 'blocked' : matches[0].status;
    },
    // Whether the session log already holds this tool call's result (permlog.js): the log is found by the session id, never by a path the hook sent.
    findCall: async (record) => permLog.find(askLog(record), record.tool, record.input, { byName: record.kind === 'plan' }),
    logState: async (record) => (record.tool_use_id ? permLog.result(askLog(record), record.tool_use_id) : permLog.state(askLog(record), record.tool, record.input, untied(record))),
    logEnding: async (record) => permLog.ending(askLog(record), { id: record.tool_use_id, tool: record.tool, input: record.input, ...untied(record) }),
    // An ask is held for someone who is away only where a phone can reach this reader: its phone address is served, has a passcode and may answer.
    holdAway: () => !phoneReadOnly && [lane, httpsLane].some((each) => each && each.hasPasscode()),
    adopt: (sessionId) => listForAsk(sessionId),
    ...(permissionsOption && typeof permissionsOption === 'object' ? permissionsOption : {}),
  });
  // The Tasks board on the phone's TLS address: its own flag, off by default (CONN_READER_BOARD_TAILNET=1 or board.tailnet). Only its page and its read routes go
  // there, behind the same passcode, token, Host and Origin checks as every page of the reader; its writes (mark, answer, worker switch, send) stay loopback-only.
  const boardTailnet = Boolean(board.enabled && httpsLane && ((boardOption && typeof boardOption === 'object' && boardOption.tailnet) || env.CONN_READER_BOARD_TAILNET === '1'));

  // ------------------------------------------------------------- local records

  function idsIn(name) {
    let text = '';
    try { text = fs.readFileSync(path.join(outDir, name), 'utf8'); } catch { return []; }
    return [...new Set(text.split('\n').map((line) => canonicalSessionId(line.trim())).filter(Boolean))];
  }
  const listed = () => idsIn('sessions.txt');
  // Sessions reader.py dropped because their pane closed, and lists again if one runs in a pane.
  const dropped = () => idsIn('dropped.txt');
  // Sessions a person took off the list (reader.py close and remove), which a Sync does not list again.
  const closedByHand = () => idsIn('closed.txt');

  function stamp(name) {
    try {
      const value = Number(fs.readFileSync(path.join(outDir, name), 'utf8').trim());
      return Number.isFinite(value) ? value : null;
    } catch { return null; }
  }

  // A Claude session's log: every copy of it in the config folders (an account switch copies it into another one), and the one the reader store
  // and the page read of them (claude-homes.js claudeLogLookup).
  const claudeLogCopies = (sessionId) => claudeLogs.copies(canonicalSessionId(sessionId) || sessionId);
  const claudeLogPath = (sessionId) => claudeLogs.path(canonicalSessionId(sessionId) || sessionId);

  // Every file a session's turns are read from: each copy of a Claude log (a turn written under either account rebuilds the page), else logPath's.
  function logFiles(sessionId) {
    const copies = claudeLogCopies(sessionId);
    if (copies.length) return copies;
    const file = logPath(sessionId);
    return file ? [file] : [];
  }

  function logPath(sessionId) {
    sessionId = canonicalSessionId(sessionId) || sessionId;
    const known = logPaths.get(sessionId);  // a Codex or Copilot log found before
    if (known && fs.existsSync(known)) return known;
    const claude = claudeLogPath(sessionId);
    if (claude) return claude;
    const codex = codexRollouts().find((entry) => entry.session === sessionId);
    if (codex) { logPaths.set(sessionId, codex.file); return codex.file; }
    const copilot = copilotLog(sessionId);
    if (copilot) { logPaths.set(sessionId, copilot); return copilot; }
    return null;
  }

  // A Copilot session's events.jsonl, or null: the folder is named for the session, and the file's first record says it is that session's.
  function copilotLog(sessionId) {
    if (!SESSION_ID_RE.test(sessionId || '')) return null;
    const file = path.join(copilotHomeDir, 'session-state', sessionId, COPILOT_EVENTS);
    let first = null;
    try {
      // Only its start: a conversation file is megabytes, and the first record is under a kilobyte.
      const handle = fs.openSync(file, 'r');
      try {
        const buffer = Buffer.alloc(65536);
        const read = fs.readSync(handle, buffer, 0, buffer.length, 0);
        first = parseJson(buffer.subarray(0, read).toString('utf8').split('\n', 1)[0]);
      } finally { fs.closeSync(handle); }
    } catch { return null; }
    return first && first.type === 'session.start' && first.data && first.data.sessionId === sessionId ? file : null;
  }

  // Whether a session's log is a Copilot conversation. Known from its file alone, so no Herdr is asked.
  const isCopilotSession = (sessionId) => { const file = logPath(sessionId); return Boolean(file) && path.basename(file) === COPILOT_EVENTS; };

  // What a Codex rollout's first line says, cached by file path with the file's mtime and size: a rollout is megabytes (a long
  // conversation, 2 GB across the owner's 886 files) and only its first line, a session_meta record of a few kilobytes, is read. A
  // rollout that grows is read again from its start, which is cheap; one that has not changed is not opened. A value is the rollout's
  // entry, or null for a file that is not a CLI session.
  const rolloutHeads = new Map();
  const ROLLOUT_HEAD_CHUNK = 64 * 1024;
  const ROLLOUT_HEAD_MAX = 4 * 1024 * 1024;  // a first line longer than this is not a session_meta record

  // The first line of a file, read from its start in 64 KB pieces until a newline, or null.
  function firstLine(file) {
    const handle = fs.openSync(file, 'r');
    try {
      const chunks = [];
      let total = 0;
      while (total < ROLLOUT_HEAD_MAX) {
        const buffer = Buffer.alloc(ROLLOUT_HEAD_CHUNK);
        const read = fs.readSync(handle, buffer, 0, buffer.length, total);
        if (read <= 0) break;
        chunks.push(buffer.subarray(0, read));
        total += read;
        if (buffer.subarray(0, read).includes(10)) break;
      }
      return Buffer.concat(chunks).toString('utf8').split('\n', 1)[0];
    } finally { fs.closeSync(handle); }
  }

  function rolloutEntry(file, stat) {
    let first;
    try { first = parseJson(firstLine(file)); } catch { first = null; }
    const payload = first && first.payload;
    const session = payload && (payload.id || payload.session_id);
    const cwd = payload && payload.cwd;
    if (!(first && first.type === 'session_meta' && payload && payload.source === 'cli' && SESSION_ID_RE.test(session || '') && typeof cwd === 'string' && cwd)) return null;
    let realCwd;
    try { realCwd = fs.realpathSync.native(cwd); } catch { realCwd = path.resolve(cwd); }
    return { file, session, cwd: realCwd, mtime: stat.mtimeMs };
  }

  function codexRollouts() {
    const found = [];
    const seen = new Set();
    const walk = (folder) => {
      let entries;
      try { entries = fs.readdirSync(folder, { withFileTypes: true }); } catch { return; }
      for (const entry of entries) {
        const file = path.join(folder, entry.name);
        if (entry.isDirectory()) walk(file);
        else if (entry.isFile() && entry.name.startsWith('rollout-') && entry.name.endsWith('.jsonl')) {
          let stat;
          try { stat = fs.statSync(file); } catch { continue; }  // a live rollout may disappear
          seen.add(file);
          let head = rolloutHeads.get(file);
          if (!head || head.mtimeMs !== stat.mtimeMs || head.size !== stat.size) {
            head = { mtimeMs: stat.mtimeMs, size: stat.size, entry: rolloutEntry(file, stat) };
            rolloutHeads.set(file, head);
          }
          if (head.entry) found.push(head.entry);
        }
      }
    };
    walk(codexSessionsDir);
    for (const file of rolloutHeads.keys()) if (!seen.has(file)) rolloutHeads.delete(file);
    return found.sort((a, b) => b.mtime - a.mtime);
  }

  // The rollouts, listed on the first ask and kept for the rest of one pass (a scan, a sync): a list per pane would walk the
  // sessions folder once for each.
  const rolloutsOnce = () => { let list = null; return () => (list || (list = codexRollouts())); };

  function mtimeMs(file) {
    try { return fs.statSync(file).mtimeMs; } catch { return 0; }
  }

  // The files besides the logs whose change a rebuild shows, in lists the builds keep in out/: { version: 1, files: [absolute path, ...] }.
  //  - craft-watch.json (reader.py): a listed Craft Anything project's build-activity.log and craft.json. The app writes its stage lines (the last check,
  //    "Ready") after the builder's own log has gone quiet, so a rebuild that waited for a session log would show them late.
  //  - home-watch.json (build_prototype.write_home_watch): the Firstmate records the message bar's session chip is read from, a session's gauge record
  //    and the audit logs, which the status line and a roll write after the session's log.
  // The files are only looked at (stat), never read or served. A list is read again when it changes; an absent or unreadable one, another version, or a
  // path that is not absolute names none.
  const WATCH_LISTS = ['craft-watch.json', 'home-watch.json'];
  const WATCH_MAX = 1000;  // files of one list
  const watchList = (name) => {
    let seen = { mtime: -1, files: [] };
    return () => {
      let mtime = 0;
      try { mtime = fs.statSync(path.join(outDir, name)).mtimeMs; } catch { seen = { mtime: -1, files: [] }; return seen.files; }
      if (mtime !== seen.mtime) {
        let files = [];
        try {
          const value = JSON.parse(fs.readFileSync(path.join(outDir, name), 'utf8'));
          if (value && value.version === 1 && Array.isArray(value.files)) files = value.files.filter((file) => typeof file === 'string' && path.isAbsolute(file)).slice(0, WATCH_MAX);
        } catch { /* names none */ }
        seen = { mtime, files };
      }
      return seen.files;
    };
  };
  const watchLists = WATCH_LISTS.map(watchList);
  const watchedFiles = () => watchLists.flatMap((list) => list());

  // ------------------------------------------------------------------- Herdr

  // Every running named Herdr session with its focused pane and agent panes.
  // Read-only: `herdr session list --json` and `herdr --session <name> api snapshot`.
  async function scan({ fresh = false, maxAge = 0 } = {}) {
    if (paneWatch) return scanFromWatch(fresh);
    if (!fresh && scanned && now() - scanned.at < SCAN_TTL_MS) return scanned.sessions;
    if (!fresh && maxAge && scanned && now() - scanned.at < maxAge) {
      if (!scanning) scan().catch(() => {});  // the reading the next call sees
      return scanned.sessions;
    }
    if (scanning) return scanning;
    scanning = (async () => {
      const listing = await runner(herdrBin, ['session', 'list', '--json'], { env: runEnv(), timeoutMs: 5000 });
      const names = ((listing.code === 0 && parseJson(listing.stdout)) || {}).sessions || [];
      const sessions = [];
      const rollouts = rolloutsOnce();
      for (const entry of names) {
        // The default session is never addressed, as in the organizer; a name must never read as an option.
        if (!entry || !entry.running || entry.default || typeof entry.name !== 'string' || !SESSION_NAME_RE.test(entry.name)) continue;
        const result = await runner(herdrBin, ['--session', entry.name, 'api', 'snapshot'], { env: runEnv(), timeoutMs: 5000 });
        const snapshot = (((result.code === 0 && parseJson(result.stdout)) || {}).result || {}).snapshot;
        if (snapshot) sessions.push(await checkSessions(readSnapshot(entry.name, snapshot), rollouts));
      }
      scanned = { at: now(), sessions, rollouts };  // the rollouts as listed for this scan, for what state() offers from the same Herdr reading
      return sessions;
    })().finally(() => { scanning = null; });
    return scanning;
  }


  // With the store API on, Herdr is not read on a timer: storeapi/herdr-watch.js holds its panes from events.subscribe (and a reconcile read a
  // minute), and the pane of a session is the store's live binding when there is one (S1's identity: a liveness-checked fact), else what
  // Herdr says. The same checks as always (checkSessions) then run, but only when the panes or the bindings changed, not at each poll.
  let watchStarted = null;
  let watched = null;
  const ensureWatch = () => (watchStarted || (watchStarted = paneWatch.start().catch(() => {})));

  function bindingPanes() {
    const found = new Map();
    if (!storeApi) return found;
    try { for (const binding of storeApi.store.liveBindings()) found.set(binding.herdr_session + '|' + binding.pane_id, binding); } catch { /* no store: Herdr alone says */ }
    return found;
  }

  async function scanFromWatch(fresh) {
    await ensureWatch();
    if (fresh) await paneWatch.reconcile();
    const bindings = bindingPanes();
    const key = paneWatch.version + '|' + [...bindings.values()].map((b) => b.herdr_session + b.pane_id + b.session_id).sort().join(',');
    if (watched && watched.key === key && !fresh) { scanned = { at: now(), sessions: watched.sessions, rollouts: rolloutsOnce() }; return watched.sessions; }
    const rollouts = rolloutsOnce();
    const sessions = [];
    for (const raw of paneWatch.sessions()) {
      const session = { name: raw.name, focused: raw.focused, panes: raw.panes.map((pane) => ({ pane_id: pane.pane_id, session_id: pane.session_id, agent: pane.agent, status: pane.status, label: pane.label })) };
      for (const pane of session.panes) {
        const binding = bindings.get(session.name + '|' + pane.pane_id);
        if (binding && (!raw.life || !binding.life || raw.life === binding.life)) pane.session_id = binding.session_id;
      }
      sessions.push(await checkSessions(session, rollouts));
    }
    watched = { key, sessions };
    scanned = { at: now(), sessions, rollouts };
    return sessions;
  }

  // pid -> session id of every running Claude Code process, from the record each keeps in
  // <its config folder>/sessions (it follows /clear and --resume): ~/.claude's and every other config folder's.
  function runningClaude() {
    return runningClaudeSessions(claudeSessionDirs());
  }

  // The Copilot process in the pane's foreground, or null.
  function copilotProcess(processInfo) {
    const processes = Array.isArray(processInfo && processInfo.foreground_processes) ? processInfo.foreground_processes : [];
    return processes.find((item) => {
      if (!item || !Number.isInteger(item.pid)) return false;
      const command = String(item.command || item.cmdline || '').split(/\s+/)[0];
      return path.basename(String(item.argv0 || '')) === 'copilot' || path.basename(command) === 'copilot';
    }) || null;
  }

  // A Copilot process writes `<time> [INFO] Registering foreground session: <id>` to its own log when it starts on a session and again
  // at each /resume and /new, so the newest such line names the session its pane shows. That log is rotated at 10 MB into
  // process-<start>-<pid>.1.log (and fills thousands of lines a minute in a fault of some builds), so the line can end up in the
  // rotated file or be gone. So every file of the process is read, the newest line any look saw is kept, and it is written to
  // out/copilot-panes.json (a process's key is its start time and pid), which the next look here or in build_prototype.py reads when
  // the logs no longer say. Each look reads only what a log gained since the last one (and a line the last look ended in the middle of, whole).
  const copilotScans = new Map();
  const copilotSeen = new Map();
  const copilotPanesFile = () => path.join(outDir, 'copilot-panes.json');
  function copilotLogMarker(file) {
    let stat;
    try { stat = fs.statSync(file); } catch { return null; }
    const size = stat.size;
    let [inode, done, found] = copilotScans.get(file) || [stat.ino, 0, null];
    if (inode !== stat.ino || size < done) { done = 0; found = null; }  // a rotation put another file at this name: read it from its start
    if (size > done) {
      const start = Math.max(0, done - 160, size - COPILOT_LOG_READ_MAX);
      let text;
      try {
        const handle = fs.openSync(file, 'r');
        try {
          const buffer = Buffer.alloc(size - start);
          const read = fs.readSync(handle, buffer, 0, buffer.length, start);
          text = buffer.subarray(0, read).toString('latin1');
        } finally { fs.closeSync(handle); }
      } catch { return found; }
      for (const match of text.matchAll(COPILOT_REGISTERED_RE)) {
        const marker = [match[1], match[2]];
        if (!found || marker[0] + marker[1] >= found[0] + found[1]) found = marker;
      }
      copilotScans.set(file, [stat.ino, size, found]);
    }
    return found;
  }

  const copilotPanesRead = () => { try { const value = parseJson(fs.readFileSync(copilotPanesFile(), 'utf8')); return value && typeof value === 'object' && !Array.isArray(value) ? value : {}; } catch { return {}; } };

  function copilotPanesRemember(key, marker) {
    const cutoff = now() - COPILOT_PANES_KEEP_DAYS * 86400 * 1000;
    const kept = {};
    for (const [k, v] of Object.entries(copilotPanesRead())) if (v && typeof v === 'object' && Number(k.split('-')[0]) >= cutoff) kept[k] = v;
    kept[key] = { at: marker[0], session: marker[1] };
    try {
      fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });
      const partial = copilotPanesFile() + '.' + process.pid + '.partial';
      fs.writeFileSync(partial, JSON.stringify(kept, null, 1), { mode: 0o600 });
      fs.renameSync(partial, copilotPanesFile());
    } catch { /* the next look writes it again */ }
  }

  // The session the pane's Copilot process shows: the newest session its logs or an earlier look registered for it, else the session
  // folder holding its inuse.<pid>.lock when that has a conversation (the lock names only the session the process started on, so a
  // /resume leaves it behind). Null when neither says: never guessed from a label or a folder.
  function copilotSessionForProcessInfo(processInfo) {
    const proc = copilotProcess(processInfo);
    if (!proc) return null;
    const logsDir = path.join(copilotHomeDir, 'logs');
    const state = path.join(copilotHomeDir, 'session-state');
    let files = [];
    try {
      files = fs.readdirSync(logsDir)
        .map((name) => ({ name, match: /^process-(\d+)-(\d+)(?:\.\d+)?\.log$/.exec(name) }))
        .filter((entry) => entry.match && Number(entry.match[2]) === proc.pid)
        .map((entry) => ({ start: Number(entry.match[1]), file: path.join(logsDir, entry.name) }));
    } catch { /* no logs folder */ }
    if (files.length) {  // the process that runs now is the latest one to have had this pid
      const started = Math.max(...files.map((entry) => entry.start));
      const key = started + '-' + proc.pid;
      let known = copilotSeen.get(key) || null;
      if (!known) {
        const stored = copilotPanesRead()[key];
        if (stored && typeof stored.at === 'string' && typeof stored.session === 'string') known = [stored.at, stored.session];
      }
      let best = known;
      for (const entry of files) {
        const marker = entry.start === started ? copilotLogMarker(entry.file) : null;
        if (marker && (!best || marker[0] + marker[1] > best[0] + best[1])) best = marker;
      }
      if (best && (!known || best[0] !== known[0] || best[1] !== known[1])) copilotPanesRemember(key, best);
      if (best) {
        copilotSeen.set(key, best);
        if (SESSION_ID_RE.test(best[1]) && fs.existsSync(path.join(state, best[1]))) return best[1];
      }
    }
    let locks = [];
    try {
      locks = fs.readdirSync(state)
        .filter((name) => SESSION_ID_RE.test(name) && fs.existsSync(path.join(state, name, COPILOT_EVENTS)) && fs.existsSync(path.join(state, name, 'inuse.' + proc.pid + '.lock')))
        .map((name) => ({ name, at: mtimeMs(path.join(state, name, 'inuse.' + proc.pid + '.lock')) }))
        .sort((a, b) => b.at - a.at);
    } catch { /* no session folder */ }
    return locks.length ? locks[0].name : null;
  }

  function codexProcess(processInfo) {
    const processes = Array.isArray(processInfo && processInfo.foreground_processes) ? processInfo.foreground_processes : [];
    return processes.find((item) => {
      const argv0 = path.basename(String(item && item.argv0 || ''));
      const command = String(item && (item.command || item.cmdline) || '');
      return argv0 === 'codex' || /(?:^|[\s/])codex(?:$|[\s/])/.test(command);
    }) || null;
  }

  function codexSessionForProcessInfo(processInfo, claimed = null, rollouts = codexRollouts) {
    const process = codexProcess(processInfo);
    if (!process) return null;
    const cwd = process.cwd || (processInfo && processInfo.cwd);
    if (typeof cwd !== 'string' || !cwd) return null;
    let realCwd;
    try { realCwd = fs.realpathSync.native(cwd); } catch { realCwd = path.resolve(cwd); }
    const match = rollouts().find((entry) => entry.cwd === realCwd);
    if (match) return match.session;
    return null;
  }

  // The config folder of the process that runs a session, as the page shows a folder (~/.claude-second): the message bar's chip names the account by it. None when processes
  // under two folders run the session (an account switch with the old pane still up): the chip then takes the account and the model from the same log.
  function runningFolder(records, sessionId) {
    const folders = [...new Set(records.filter((record) => record.sessionId === sessionId).map((record) => record.folder))];
    if (folders.length !== 1) return null;
    const [folder] = folders;
    return folder.startsWith(homeDir + path.sep) ? '~/' + folder.slice(homeDir.length + 1) : folder;
  }

  // Herdr keeps the session id it was first told even when Claude is restarted in the same
  // pane (Firstmate swaps a worker's model that way), and it can keep the id of an agent that
  // has exited, the pane then naming no agent at all. A pane with such an id that no running
  // Claude holds takes the session of its foreground Claude process, or none when the pane is
  // back at its shell. Read-only: `herdr pane process-info`, asked only for such panes.
  async function checkSessions(session, rollouts = rolloutsOnce()) {
    const records = runningClaudeRecords(claudeSessionDirs());
    const running = new Map(records.map((record) => [record.pid, record.sessionId]));
    const hasCodex = session.panes.some((pane) => pane.agent === 'codex');
    const hasCopilot = session.panes.some((pane) => pane.agent === 'copilot');
    if (!running.size && !hasCodex && !hasCopilot) return session;
    const held = new Set(running.values());
    for (const pane of session.panes) {
      if (pane.agent === 'codex') {
        const result = await runner(herdrBin, ['--session', session.name, 'pane', 'process-info', '--pane', pane.pane_id], { env: runEnv(), timeoutMs: 5000 });
        const info = ((((result.code === 0 && parseJson(result.stdout)) || {}).result) || {}).process_info;
        pane.session_id = codexSessionForProcessInfo(info, pane.session_id, rollouts);
        continue;
      }
      if (pane.agent === 'copilot') {
        // Herdr names no session for a Copilot pane.
        const result = await runner(herdrBin, ['--session', session.name, 'pane', 'process-info', '--pane', pane.pane_id], { env: runEnv(), timeoutMs: 5000 });
        const info = ((((result.code === 0 && parseJson(result.stdout)) || {}).result) || {}).process_info;
        pane.session_id = copilotSessionForProcessInfo(info);
        continue;
      }
      const retained = !pane.agent && pane.session_id;
      if ((pane.agent !== 'claude' && !retained) || held.has(pane.session_id)) continue;
      const result = await runner(herdrBin, ['--session', session.name, 'pane', 'process-info', '--pane', pane.pane_id], { env: runEnv(), timeoutMs: 5000 });
      const info = ((((result.code === 0 && parseJson(result.stdout)) || {}).result) || {}).process_info;
      if (!info) continue;
      const processes = Array.isArray(info.foreground_processes) ? info.foreground_processes : [];
      const actual = processes.map((process) => running.get(process.pid)).find(Boolean);
      if (actual) pane.session_id = actual;
      else if (!processes.some((process) => process.argv0 === 'claude')) pane.session_id = null;
    }
    for (const pane of session.panes) {
      const folder = pane.session_id && (pane.agent === 'claude' || !pane.agent) ? runningFolder(records, pane.session_id) : null;
      if (folder) pane.folder = folder;
    }
    return session;
  }

  // The pane Herdr focused most recently. focus.seq moves whenever the focused pane,
  // or the agent session running in it, changes in any Herdr session. Before any
  // change is seen, the only running Herdr session's focus is taken.
  function trackFocus(sessions) {
    for (const session of sessions) {
      const pane = session.panes.find((p) => p.pane_id === session.focused);
      const key = session.focused + '|' + (pane ? pane.session_id : '');
      const before = focusSeen.get(session.name);
      focusSeen.set(session.name, key);
      if (before !== undefined && before !== key) { focus.herdr = session.name; focus.seq += 1; }
    }
    if (focus.herdr === null && sessions.length === 1) { focus.herdr = sessions[0].name; focus.seq += 1; }
    const session = sessions.find((s) => s.name === focus.herdr);
    const pane = session && session.panes.find((p) => p.pane_id === session.focused);
    if (!pane) return null;
    return { seq: focus.seq, herdr: session.name, label: pane.label, session_id: pane.session_id };
  }

  // ----------------------------------------------------------------- rebuilds

  // The reader.py that stays running, started on its first request; one that cannot take a request leaves it to a fresh reader.py.
  // It is kept (not ended after its idle ten minutes) while a page has been seen in the last WARM_MS, so a tab picked after a quiet spell does not start a cold one.
  // One line per thing that happens to the rebuild worker or a rebuild that fails or takes long, so the next time a page stops there is a record of why (a server's log is out/server-<port>.log).
  const note = (text) => {
    try { (log || (worker ? (line) => process.stderr.write(line + '\n') : () => {}))(`${new Date(now()).toISOString()} ${text}`); } catch { /* a log that cannot be written never stops a rebuild */ }
  };
  const readerWorker = worker ? workerLib.create({ command: pythonBin, args: ['-I', readerScript, 'worker'], cwd: root, env: runEnv(), now: awake, heartbeat: true, log: (text) => note(text), keepWarm: () => lastSeen > 0 && now() - lastSeen < WARM_MS }) : null;

  // The offline copy's builds, for its page's Sync: sync.py in a process of its own, as the LaunchAgent would run it. CONN_READER_COPY_ARGS
  // gives the build the options a build run by hand would have (--panes open, --no-workspace).
  const copySync = copySyncLib.create({ root, outDir, runner, env: runEnv(), pythonBin, now, args: (env.CONN_READER_COPY_ARGS || '').split(/\s+/).filter(Boolean) });
  const copyNamed = (value) => {
    try { copySync.status(value); } catch { throw new RequestError('Name the copy: bucket or hosted.'); }
    return value;
  };

  // What a rebuild takes from Herdr that shows on the page: which panes there are and the session each runs. Not their labels, titles or states: the page reads those from the state route, and a terminal
  // title that moves every few seconds would make every look a change.
  function herdrPrint(sessions) {
    return JSON.stringify(sessions
      .map((session) => [session.name, session.panes.map((pane) => `${pane.pane_id}|${pane.session_id || ''}|${pane.agent || ''}`).sort()])
      .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0)));
  }

  async function execReader(args) {
    if (readerWorker) {
      const result = await readerWorker.run(args);
      if (!result.crashed) return result;
    }
    return runner(pythonBin, ['-I', readerScript, ...args], { env: runEnv(), cwd: root, timeoutMs: ONE_SHOT_MS, maxBytes: 64 * 1024 });
  }

  function runReader(args, adding = null) {
    const started = now();
    build.lastStart = started;
    const what = args[0] + (adding ? ' ' + String(adding).slice(0, 8) : '');
    // `awakeAt` is where checkHung counts the rebuild's age from. `herdr` is the panes Herdr showed at the last look before it began, which a Sync that waits for it compares with Herdr as it is (see sync).
    const mine = { args: args[0], adding, started, awakeAt: awake(), herdr: scanned ? herdrPrint(scanned.sessions) : null, done: null, abandon: null };
    let settled = false;
    const finish = (result) => {
      if (settled) return result;
      settled = true;
      const took = now() - started;
      if (result.code === 0) {
        if (build.failures) note(`Rebuild: ${what} worked again after ${build.failures} failed ${build.failures === 1 ? 'try' : 'tries'}; the pages were behind for ${Math.round((now() - build.failingSince) / 1000)} s`);
        else if (took >= SLOW_REBUILD_MS) note(`Rebuild: ${what} took ${Math.round(took / 1000)} s`);
        // One line for every rebuild that worked: what it wrote (S4a's gate, "Bytes written per build": at most 16 MB at the 95th percentile and 1 MB at the median).
        const wrote = bytesWrittenIn(result.stdout);
        if (wrote) note(`Rebuild: ${what} wrote ${wrote.bytes} bytes in ${wrote.files} ${wrote.files === 1 ? 'file' : 'files'} in ${Math.round(took / 100) / 10} s (embedded page ${wrote.page}${wrote.kinds ? '; ' + wrote.kinds : ''})`);
        build.failures = 0; build.failingSince = 0;
        build.error = null; build.failedAt = 0;
      } else {
        if (!build.failures) build.failingSince = started;
        build.failures += 1;
        build.failedAt = now();
        build.rebuiltFor = 0;  // a failed rebuild is tried again once its hold is over, whatever the logs do meanwhile
        const lines = (result.stderr || result.stdout || '').trim().split('\n');
        build.error = result.timedOut ? (result.why ? `The rebuild was stopped: ${result.why}.` : 'The rebuild took too long and was stopped.') : (lines[lines.length - 1] || 'The rebuild failed.').slice(0, 200);
        note(`Rebuild: ${what} failed after ${Math.round(took / 1000)} s (try ${build.failures} in a row): ${build.error}`);
        if (adding) build.failedAdds.set(adding, now());
      }
      if (build.running === mine) build.running = null;
      build.lastEnd = now();
      afterBuild();
      return result;
    };
    mine.done = new Promise((resolve) => {
      execReader(args).then(finish, (error) => finish({ code: -1, stdout: '', stderr: String((error && error.message) || error), timedOut: false })).then(resolve);
      // A rebuild that is given up (checkHung) settles here, and the answer of the run that was given up is ignored if it ever comes.
      mine.abandon = (why) => resolve(finish({ code: -1, stdout: '', stderr: '', timedOut: true, why }));
    });
    build.running = mine;
    return mine.done;
  }

  // The net under the worker's own checks: a rebuild still running after BUILD_HARD_MS is given up, whatever holds it.
  function checkHung() {
    const run = build.running;
    const age = run ? awake() - run.awakeAt : 0;  // running time: a laptop that slept under a rebuild does not make it hung (the worker slept too)
    if (!run || age <= BUILD_HARD_MS) return;
    note(`Rebuild: ${run.args} has not ended in ${Math.round(age / 1000)} s; it is given up and the worker replaced`);
    if (readerWorker) readerWorker.replace('a rebuild did not end');
    run.abandon(`it did not end in ${Math.round(BUILD_HARD_MS / 1000)} s`);
  }
  const hungTimer = readerWorker ? setInterval(checkHung, HUNG_CHECK_MS) : null;
  if (hungTimer && hungTimer.unref) hungTimer.unref();

  // Whether a listed log was written after the page was built (the page's stamp is when its build began, so a turn written
  // while it ran counts), and after the write the last rebuild this started was for: a log dated in the future, or one that stays
  // newer than every build for another reason, is rebuilt for once, not in a loop.
  function logsNewer(ids) {
    const built = stamp('prototype.stamp');
    build.newest = Math.max(0, ...ids.flatMap((id) => logFiles(id).map(mtimeMs)), ...watchedFiles().map(mtimeMs));
    return built === null || (build.newest > built * 1000 && build.newest > build.rebuiltFor);
  }

  // List the session a listed pane moved on to (see paneRuns) once it has a log. True when it started the rebuild that lists it.
  function adoptCleared(ids) {
    for (const [id, seen] of cleared) {
      if (ids.includes(id) || now() - seen.at > CLEARED_GIVE_UP_MS) { cleared.delete(id); continue; }
      if (build.running || !logPath(id)) continue;  // no log yet: looked at again with the next look at the panes or the logs
      const failed = build.failedAdds.get(id);
      if (failed && now() - failed <= RETRY_AFTER_FAILURE_MS) continue;
      if (waitForTurn()) return true;
      runReader(['adopt', id], id);
      return true;
    }
    return false;
  }

  // A node's reading list gains a session only by a click on its own page (Sync, reopen, a tab) or a /clear, and a node of a shared
  // machine has no page open, while the peer lane only reads: a linked machine would see the list as it was last left. So while that
  // lane is read, every live pane's session the list lacks is listed, as a press of Sync lists it (one a person closed stays off).
  // True when it started, or is waiting its turn to start, the rebuild that lists them.
  let linkReadAt = -Infinity;
  const linkAsked = new Map();  // session id -> when an adopt for the lane last asked for it: one that did not list it is not repeated at once
  function adoptForLink() {
    if (build.running || !scanned || now() - linkReadAt > PRESENCE_MS) return false;
    const ids = unlistedLive(scanned.sessions).filter((id) => !(now() - linkAsked.get(id) <= RETRY_AFTER_FAILURE_MS));
    if (!ids.length) return false;
    if (waitForTurn()) return true;
    for (const id of ids) linkAsked.set(id, now());
    build.paneClosed = false;
    runReader(['adopt', ...ids]);
    return true;
  }

  // An ask from a live pane's session the reading list lacks puts it on the list, as a press of Sync lists one (a session a person closed stays off).
  // The rebuild that lists it runs behind any under way; the ask does not wait for it.
  async function listForAsk(sessionId) {
    if (!unlistedLive(await scan({ fresh: true })).includes(sessionId)) return false;
    (async () => {
      while (build.running) await build.running.done;
      if (!listed().includes(sessionId) && !closedByHand().includes(sessionId)) await runReader(['adopt', sessionId], sessionId);
    })().catch(() => {});
    return true;
  }

  // Rebuild when a listed session's log is newer than the page or its pane closed, or add the focused session.
  function maybeRebuild(ids, focused, follow) {
    if (build.running || now() - build.lastEnd < REBUILD_GAP_MS) return;
    if (follow && focused && focused.session_id && !ids.includes(focused.session_id) && logPath(focused.session_id)) {
      const failed = build.failedAdds.get(focused.session_id);
      if (!failed || now() - failed > RETRY_AFTER_FAILURE_MS) { runReader(['follow', focused.session_id], focused.session_id); return; }
    }
    if (build.failedAt && now() - build.failedAt < RETRY_AFTER_FAILURE_MS) return;
    if (adoptCleared(ids) || adoptForLink()) return;
    if ((ids.length || build.paneClosed) && (build.paneClosed || logsNewer(ids))) {
      if (waitForTurn()) return;
      build.paneClosed = false; build.rebuiltFor = build.newest; runReader(['rebuild']);
    }
  }

  // Whether the last rebuild started too lately for another (rebuildEveryMs); if so, the sweep is asked to look again when it is over.
  function waitForTurn() {
    const wait = build.lastStart + rebuildEveryMs - now();
    if (wait <= 0) return false;
    if (sweepTimer) lookAgainIn(wait);
    return true;
  }

  // ----------------------------------------------------------------- watching

  // While a page is open (it polled, or waits on `events`) the logs of the listed sessions are watched here, and a change
  // starts the rebuild at once. Nothing is watched, and nothing rebuilt, with no page open. The folders are watched for the
  // file system's notice of a write; the sweep is the check that does not depend on it, and what runs after each build.
  let lastSeen = 0;
  let sweepTimer = null;
  let afterTimer = null;
  let sweepQueued = false;
  const folders = new Map();
  let watchedNames = new Map();  // folder -> the names watched in it, as the last sweep read the lists: a watcher outlives the sweep that made it
  const waiters = new Set();

  // `runningFor` is how long the build that is running has run (ms), counted here, so a page can say that what it shows is older than the logs while a slow
  // build runs, whatever its own clock says.
  const buildInfo = () => ({ running: Boolean(build.running), adding: build.running ? build.running.adding : null, error: build.error, runningFor: build.running ? Math.max(0, now() - build.running.started) : null });
  // The build stamp the page waits on. With links it is the newer of the build and the last change of any link (a machine's list or state changed), so a change on another machine
  // reaches an open page as a build does; the merged index carries the same number as its as_of (peers.merge), so the page never asks again for what it has.
  const readerStamp = () => { const own = stamp('prototype.stamp'); return peers && peers.enabled && own !== null ? Math.max(own, peers.stamp()) : own; };
  const stampsNow = () => ({ reader: readerStamp(), sheet: stamp('questionnaire.stamp') });
  const isNewer = (have, current) => (Number.isFinite(have.reader) && current.reader !== null && current.reader > have.reader)
    || (Number.isFinite(have.sheet) && current.sheet !== null && current.sheet > have.sheet);

  function sweepSoon() {
    if (sweepQueued) return;
    sweepQueued = true;
    setImmediate(() => { sweepQueued = false; sweep(); });
  }

  function syncFolders() {
    const want = new Set([outDir]);
    for (const id of listed()) for (const file of logFiles(id)) want.add(path.dirname(file));  // every copy's folder: a turn under either account is seen
    // The folder of a watched file says something only when one of the files watched in it changes (a Craft Anything app rewrites its feed every two
    // seconds; a home's state/ctx holds the record of every session it supervises).
    watchedNames = new Map();
    for (const file of watchedFiles()) {
      const dir = path.dirname(file);
      want.add(dir);
      if (!watchedNames.has(dir)) watchedNames.set(dir, new Set());
      watchedNames.get(dir).add(path.basename(file));
    }
    for (const [dir, watcher] of folders) if (!want.has(dir)) { watcher.close(); folders.delete(dir); }
    for (const dir of want) {
      if (folders.has(dir)) continue;
      try {
        // In out/ only the stamps and the list say anything (a build writes many other files).
        const watcher = fs.watch(dir, { persistent: false }, (event, name) => {
          if (watchedNames.has(dir) ? watchedNames.get(dir).has(name || '') : (dir !== outDir || /stamp$|^sessions\.txt$/.test(name || ''))) sweepSoon();
        });
        watcher.on('error', () => { watcher.close(); if (folders.get(dir) === watcher) folders.delete(dir); });
        folders.set(dir, watcher);
      } catch { /* the sweep covers a folder that cannot be watched */ }
    }
  }

  function sweep() {
    if (!watch) return;
    checkHung();
    if (now() - lastSeen > PRESENCE_MS && !waiters.size) { stopWatching(); return; }
    syncFolders();
    if (!build.running && now() - build.lastEnd >= REBUILD_GAP_MS && !(build.failedAt && now() - build.failedAt < RETRY_AFTER_FAILURE_MS)) {
      const ids = listed();
      if (adoptCleared(ids) || adoptForLink()) { /* a session a pane runs is being listed */ }
      else if (ids.length && logsNewer(ids) && !waitForTurn()) { build.rebuiltFor = build.newest; runReader(['rebuild']); }
    }
    answerWaiters();
  }

  function startWatching() {
    if (sweepTimer) return;
    sweepTimer = setInterval(sweep, sweepMs);
    if (sweepTimer.unref) sweepTimer.unref();
    sweepSoon();
  }

  function stopWatching() {
    clearInterval(sweepTimer);
    clearTimeout(afterTimer);
    sweepTimer = afterTimer = null;
    for (const watcher of folders.values()) watcher.close();
    folders.clear();
  }

  // A page is there: it polled or it waits.
  function seen() {
    lastSeen = now();
    if (watch) startWatching();
  }

  // After a build: waiting pages learn of the stamp it left, and a log written meanwhile is looked at once the pause is over.
  function afterBuild() {
    answerWaiters();
    if (!sweepTimer) return;
    lookAgainIn(REBUILD_GAP_MS);
  }

  // The sweep once more in <ms>, in place of one that was set for later (a sweep that finds a write to rebuild for, and must wait, sets this).
  function lookAgainIn(ms) {
    clearTimeout(afterTimer);
    afterTimer = setTimeout(sweep, Math.max(ms, 1));
    if (afterTimer.unref) afterTimer.unref();
  }

  function finishWaiter(waiter) {
    if (!waiters.delete(waiter)) return;
    clearTimeout(waiter.timer);
    send(waiter.res, 200, { status: 'ok', stamps: stampsNow(), build: buildInfo() });
  }

  function answerWaiters() {
    if (!waiters.size) return;
    const current = stampsNow();
    for (const waiter of [...waiters]) if (isNewer(waiter.have, current)) finishWaiter(waiter);
  }

  // events: answers at once when a build newer than the page's is there, else when one is published, else after `wait`.
  function events(res, query) {
    const stampOf = (name) => (query.get(name) === null || query.get(name) === '' ? NaN : Number(query.get(name)));
    const have = { reader: stampOf('reader'), sheet: stampOf('sheet') };
    const wait = Math.min(Math.max(Number(query.get('wait')) || 0, 0), MAX_WAIT_MS);
    seen();
    if (!wait || isNewer(have, stampsNow())) { send(res, 200, { status: 'ok', stamps: stampsNow(), build: buildInfo() }); return; }
    const waiter = { have, res, timer: null };
    waiter.timer = setTimeout(() => finishWaiter(waiter), wait);
    waiters.add(waiter);
    res.on('close', () => { if (waiters.delete(waiter)) clearTimeout(waiter.timer); });
    if (watch) sweepSoon();
  }

  // Ends what runs for the server: the waiting pages, the watching and the worker.
  function close() {
    for (const waiter of [...waiters]) finishWaiter(waiter);
    permissions.close();
    if (connRoute) connRoute.unpublish();
    stopWatching();
    clearInterval(hungTimer);
    if (readerWorker) readerWorker.stop();
    if (storeApi) storeApi.close();
    if (paneWatch) paneWatch.stop();
    if (peerLane) peerLane.close();
    if (asksBeat) clearInterval(asksBeat);
    if (asksTimer) clearTimeout(asksTimer);
  }

  // A listed conversation whose pane now runs a session that is not listed (a /clear, a /new, an agent started again in the pane), by the
  // new session's id: when it was first seen, and the session the pane ran before. The new session is listed (reader.py adopt) as soon as its
  // log exists, which can be after the pane already runs it (the first message after a clear writes it), and nothing else may be about to
  // rebuild: a quiet fleet writes no other log. Followed by the look in maybeRebuild and the sweep (adoptCleared).
  const paneRuns = new Map();  // `${Herdr session}|${pane id}` -> the session last seen running there
  const cleared = new Map();
  const CLEARED_GIVE_UP_MS = 30 * 60 * 1000;

  function notePaneChanges(ids, sessions) {
    if (!sessions.length) return;  // Herdr not answering says nothing about panes
    const live = new Set(sessions.flatMap((session) => session.panes.map((pane) => pane.session_id)));
    const byHand = closedByHand();
    for (const session of sessions) {
      for (const pane of session.panes) {
        if (!pane.session_id) continue;  // an agent between sessions keeps what it ran before
        const key = session.name + '|' + pane.pane_id;
        const before = paneRuns.get(key);
        paneRuns.set(key, pane.session_id);
        if (before && before !== pane.session_id && ids.includes(before) && !ids.includes(pane.session_id) && !byHand.includes(pane.session_id)) {
          cleared.set(pane.session_id, { at: now(), from: before });
        }
      }
    }
    for (const id of seenLive) {
      if (live.has(id)) continue;
      seenLive.delete(id);
      if (ids.includes(id)) build.paneClosed = true;
    }
    for (const id of ids) if (live.has(id)) seenLive.add(id);
    // A dropped session that runs in a pane again is listed again by the next rebuild.
    if (dropped().some((id) => live.has(id))) build.paneClosed = true;
  }

  // What every call that a page or a client polls does first: it is there (the logs are watched while it is), Herdr is read (at most once
  // in SCAN_TTL_MS), pane changes and focus are noted, and a rebuild is started when a listed log or pane says one is due.
  async function tend(follow, boot = false) {
    seen();
    checkHung();
    const ids = listed();
    const sessions = await scan({ maxAge: boot ? BOOT_SCAN_MAX_AGE_MS : 0 });
    const focused = trackFocus(sessions);
    notePaneChanges(ids, sessions);
    // A page built after the last failed rebuild (by `reader.py add`, say) ends that failure:
    // its banner and its hold on rebuilds.
    const built = stamp('prototype.stamp');
    if (build.failedAt && built !== null && built * 1000 > build.failedAt) { build.error = null; build.failedAt = 0; }
    maybeRebuild(ids, focused, follow);
    return { ids, sessions, focused };
  }

  // `phone`: the asker is a phone, whose pinned folders of another machine are the phone's own view of them (mergedFolderPins), so its stamp counts that.
  // `dialogs`: whether the open asks counted include questions and plans (a client that cannot show them is not told of them).
  async function state(follow, boot = false, phone = false, dialogs = true) {
    const { ids, sessions, focused } = await tend(follow, boot);
    const panes = {};
    for (const session of sessions) {
      for (const pane of session.panes) {
        if (pane.session_id && ids.includes(pane.session_id)) panes[pane.session_id] = { label: pane.label, status: pane.status, herdr: session.name, ...(pane.folder ? { folder: pane.folder } : {}) };
      }
    }
    return {
      stamps: { reader: readerStamp(), sheet: stamp('questionnaire.stamp'), pins: pins.read().rev + peerRev('pins'), stars: stars.read().rev + peerRev('stars'), flags: sheetFlags.read().rev, hidden: hidden.read().rev + peerRev('hidden'), queue: replyQueue.read().rev, folderpins: folderPins.read().rev + peerRev(phone ? 'phonepins' : 'folderpins') },
      focus: focused && {
        ...focused,
        listed: focused.session_id ? ids.includes(focused.session_id) : false,
        readable: focused.session_id ? Boolean(logPath(focused.session_id)) : false,
      },
      panes,
      ...(permissionsVisible() ? { permissions: { rev: (permissions.enabled ? permissions.rev() : 0) + peerRev('permissions'), open: openPermissions({ dialogs }) } } : {}),
      tabs: unlistedPanes(sessions, ids, (scanned && scanned.sessions === sessions && scanned.rollouts) || rolloutsOnce()),
      build: buildInfo(),
    };
  }

  // ------------------------------------------------------------------- open asks

  // The conversations that ask you something, for a native client's rows (Conn's agents): one entry for each live Herdr pane whose
  // conversation has an open ask, the newest ask of each. Nothing is worked out here. The glance feed (out/glance.json, written by the
  // page build from the same turns, rules and answer sheets the page's "Needs you" chips use: build_prototype.conversation_summary) says
  // which conversations ask and what; Herdr, as the state route reads it, says which pane runs each. The feed is parsed again only when
  // its file changed. `older` is the one thing that depends on the time of the call, so it is not in the feed.
  const OLDER_THAN_MS = 24 * 60 * 60 * 1000;
  const MAX_ASK_LINES = 3;
  let glanceRead = { key: null, feed: null };

  function readGlance() {
    const file = path.join(outDir, 'glance.json');
    let stat;
    try { stat = fs.statSync(file); } catch { return null; }
    const key = stat.mtimeMs + ':' + stat.size + ':' + stat.ino;
    if (glanceRead.key !== key) {
      let feed = null;
      try { feed = parseJson(fs.readFileSync(file, 'utf8')); } catch { feed = null; }
      if (!(feed && feed.version === 1 && Array.isArray(feed.conversations))) return null;  // a format this module does not know is ignored
      glanceRead = { key, feed };
    }
    return glanceRead.feed;
  }

  const strings = (value, limit) => (Array.isArray(value) ? value.filter((item) => typeof item === 'string' && item).slice(0, limit) : []);

  async function openAsks() {
    const { sessions } = await tend(false);
    const feed = readGlance();
    if (!feed) throw new RequestError('Not built yet.', 404, 'not_built');
    // The pane running each session, as Herdr says now: a pane that has closed is no longer a row to put an ask on.
    const running = new Map();
    for (const herdrSession of sessions) {
      for (const pane of herdrSession.panes) if (pane.session_id && !running.has(pane.session_id)) running.set(pane.session_id, { pane_id: pane.pane_id, herdr: herdrSession.name });
    }
    const at = now();
    const asks = [];
    for (const conversation of feed.conversations) {
      const ask = conversation && conversation.ask;
      if (!(ask && Number.isFinite(ask.at) && conversation.open_asks > 0 && typeof conversation.id === 'string')) continue;
      // Herdr names the session its pane runs now, which may be any of the conversation's sessions (a /clear starts a new one).
      const pane = [conversation.id, ...[...(Array.isArray(conversation.ids) ? conversation.ids : [])].reverse()].map((id) => running.get(id)).find(Boolean);
      if (!pane) continue;
      asks.push({
        pane_id: pane.pane_id, herdr: pane.herdr, session: conversation.id, message: typeof ask.uid === 'string' && ask.uid ? ask.uid : null,
        lines: strings(ask.lines, MAX_ASK_LINES), at: new Date(ask.at * 1000).toISOString(), tags: strings(ask.tags, 8), older: at - ask.at * 1000 > OLDER_THAN_MS,
      });
    }
    // Newest first, and one for each pane: a pane that two listed conversations claim (a /clear whose old conversation is still listed) keeps its newest.
    asks.sort((a, b) => (a.at < b.at ? 1 : a.at > b.at ? -1 : 0));
    const taken = new Set();
    const one = asks.filter((ask) => { const key = ask.herdr + '|' + ask.pane_id; if (taken.has(key)) return false; taken.add(key); return true; });
    return { generated_at: new Date(at).toISOString(), as_of: Number.isFinite(feed.as_of) ? new Date(feed.as_of * 1000).toISOString() : null, asks: one };
  }

  // ------------------------------------------------------------------- registered sessions

  // The message box's @ list: the sessions registered with `fm-session register`, the names `fm-session list` shows. It is read here, by the
  // server, with that tool's own `list --json` (which only reads: it keeps the registry's layout to itself); the page never runs anything.
  // The tool forks several processes for each registered session, so on a busy machine with some forty of them a reading takes 20 s and more
  // (2 s on a quiet one). So no call waits for a reading once there is a list to answer with: the call gets the last good list at once and, when that
  // is old, a reading starts behind it (one at a time, however many calls come), which the page asks for again a moment later (`reading: true` in the
  // answer says one is running). The tool is given a minute, not the 10 s a person would wait. A call with nothing read yet (the server just started,
  // or the last reading failed) waits only REGISTERED_COLD_WAIT_MS for the first reading, and then says it is still being read (`loading: true`).
  const REGISTERED_FRESH_MS = 10000;      // a reading is used this long, or twice as long as it took when that is more, so a slow reading is not followed at once by the next
  const REGISTERED_FRESH_MAX_MS = 120000;
  const REGISTERED_TIMEOUT_MS = 60000;
  const REGISTERED_COLD_WAIT_MS = 2500;
  const REGISTERED_NAME_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
  const REGISTERED_MAX = 500;
  const REGISTERED_FAILED = 'fm-session could not list the registered sessions.';
  let registered = { at: 0, goodAt: 0, value: null, flight: null, took: 0 };

  // The command to run: FM_SESSION_BIN, else the tool where `fm-install-agent-tools` puts it (~/.local/bin/fm-session, which a server started
  // by a launcher may not have on its PATH), else `fm-session` from the PATH.
  function fmSessionCommand() {
    if (fmSessionBin) return fmSessionBin;
    if (env.FM_SESSION_BIN) return env.FM_SESSION_BIN;
    const installed = path.join(homeDir, '.local', 'bin', 'fm-session');
    try { if (fs.statSync(installed).isFile()) return installed; } catch { /* not installed there */ }
    return 'fm-session';
  }

  // A harness as a row keeps it: letters, digits, `.`, `_` and `-`, at most 24, else none.
  const harnessOf = (value) => (typeof value === 'string' && /^[A-Za-z0-9._-]{1,24}$/.test(value) ? value : '');

  // Names in the order the list is kept: by name, upper and lower case together, then upper case first.
  const byName = (a, b) => { const x = a.name.toLowerCase(), y = b.name.toLowerCase(); return x < y ? -1 : x > y ? 1 : a.name < b.name ? -1 : 1; };

  // What is kept of each registered session: its name, its harness, whether its process is alive and how many requests wait for it.
  // Nothing else of the tool's answer (working folder, process id, wake state) goes to a page.
  function registeredRows(list) {
    const rows = [];
    const seen = new Set();
    for (const item of Array.isArray(list) ? list : []) {
      if (!item || typeof item.name !== 'string' || !REGISTERED_NAME_RE.test(item.name) || seen.has(item.name)) continue;
      seen.add(item.name);
      const harness = harnessOf(item.harness);
      rows.push({ name: item.name, harness, live: item.live === true, pending: Number.isInteger(item.pending) && item.pending > 0 ? Math.min(item.pending, 9999) : 0 });
    }
    rows.sort(byName);
    return rows.slice(0, REGISTERED_MAX);
  }

  // The fleet roles `fm-ask` takes as a target besides the registered names: `big-boss` and each leader (`leader-demo`). They are Firstmate homes, not
  // sessions registered with `fm-session` (which refuses those names), so `fm-session list` never shows them and the list lacked them. Each one's Herdr
  // tab carries its role as its name (the label `fm-who` and `fm-ask` read the role by), and Herdr is read here anyway for the panes (scan), so the
  // roles are its panes whose label (the pane's own, else its tab's) is such a name. Live is an agent running there: Herdr names an agent in the pane,
  // or says its state is idle, working, blocked or done; a role whose tab is open with no agent in it (big-boss, when Firstmate runs elsewhere) is
  // listed as not live, and a role with no tab is not listed. A role is a name and whether it is live, like a registered session: the same row, no
  // inbox, no folder.
  const FLEET_ROLE_RE = /^(?:big-boss|leader-[A-Za-z0-9][A-Za-z0-9._-]{0,54})$/;
  const AGENT_RUNNING = new Set(['idle', 'working', 'blocked', 'done']);
  const FLEET_MAX_AGE_MS = 60000;  // a Herdr reading this old is answered at once and read again behind the call (the page's own polls keep one fresh)
  let fleet = { roles: [], goodAt: 0 };

  function fleetRoleRows(sessions) {
    const found = new Map();
    const rank = (row) => (row.live ? 2 : 0) + (row.harness ? 1 : 0);  // of two tabs with one name, the one that runs an agent, and names it
    for (const session of sessions || []) {
      for (const pane of session.panes || []) {
        if (typeof pane.label !== 'string' || !FLEET_ROLE_RE.test(pane.label)) continue;
        const harness = harnessOf(pane.agent);
        const row = { name: pane.label, harness, live: Boolean(harness) || AGENT_RUNNING.has(pane.status), pending: 0 };
        const before = found.get(pane.label);
        if (!before || rank(row) > rank(before)) found.set(pane.label, row);
      }
    }
    return [...found.values()];
  }

  // The roles as Herdr last said them. Herdr that says nothing (not running, not answering: no session at all, or an error) leaves the roles last
  // seen for REGISTERED_KEEP_MS, as a failed reading of the registry does, and then none; a Herdr that answers with no role tab is an answer.
  async function fleetRoleList() {
    let sessions = [];
    try { sessions = await scan({ maxAge: FLEET_MAX_AGE_MS }); } catch { /* said nothing */ }
    if (sessions.length) fleet = { roles: fleetRoleRows(sessions), goodAt: now() };
    else if (now() - fleet.goodAt >= REGISTERED_KEEP_MS) fleet = { roles: [], goodAt: fleet.goodAt };
    return fleet.roles;
  }

  async function readRegistered() {
    const unavailable = (reason) => ({ available: false, reason, sessions: [], generated_at: new Date(now()).toISOString() });
    const result = await runner(fmSessionCommand(), ['list', '--json'], { env: runEnv(), timeoutMs: REGISTERED_TIMEOUT_MS, maxBytes: 1024 * 1024 });
    if (result.timedOut) return unavailable('fm-session did not answer in time, so the registered sessions could not be listed.');
    if (result.code === -1 && /ENOENT/.test(String(result.stderr))) return unavailable('fm-session is not installed here, so the registered sessions cannot be listed.');
    if (result.code !== 0 || result.truncated) return unavailable(REGISTERED_FAILED);
    let list;
    try { list = JSON.parse(result.stdout); } catch { return unavailable(REGISTERED_FAILED); }
    if (!Array.isArray(list)) return unavailable(REGISTERED_FAILED);
    return { available: true, sessions: registeredRows(list), generated_at: new Date(now()).toISOString() };
  }

  // A reading that failed after one that worked keeps the earlier list for this long, then says the list is not available.
  const REGISTERED_KEEP_MS = 5 * 60 * 1000;

  // took is how long the reading ran; a good one is kept for twice that (at least REGISTERED_FRESH_MS), a failed one is tried again after REGISTERED_FRESH_MS.
  function keepRegistered(value, took) {
    const at = now();
    if (value.available) registered = { ...registered, at, goodAt: at, value, took };
    else if (registered.value && registered.value.available && at - registered.goodAt < REGISTERED_KEEP_MS) registered = { ...registered, at };   // the earlier list stays, for as long as it was kept (a slow tool is not run back to back because one reading failed)
    else registered = { ...registered, at, value, took: 0 };
    return registered.value;
  }

  // The registered sessions and the fleet roles, one list. A name both have is the registered session's row.
  async function registeredSessions() {
    const list = await registeredList();
    if (!list.available || list.loading) return list;
    const have = new Set(list.sessions.map((row) => row.name));
    const extra = (await fleetRoleList()).filter((row) => !have.has(row.name));
    // At the cap the roles take their places from the end of the registered list, not the other way round.
    return extra.length ? { ...list, sessions: [...list.sessions.slice(0, Math.max(0, REGISTERED_MAX - extra.length)), ...extra].sort(byName) } : list;
  }

  const registeredFresh = () => Boolean(registered.value) && now() - registered.at < (registered.value.available ? Math.min(REGISTERED_FRESH_MAX_MS, Math.max(REGISTERED_FRESH_MS, 2 * registered.took)) : REGISTERED_FRESH_MS);

  function readRegisteredBehind() {
    const began = now();
    const flight = readRegistered()
      .catch(() => ({ available: false, reason: REGISTERED_FAILED, sessions: [], generated_at: new Date(now()).toISOString() }))
      .then((value) => keepRegistered(value, now() - began))
      .catch(() => {})
      .finally(() => { registered = { ...registered, flight: null }; });
    registered = { ...registered, flight };
  }

  async function registeredList() {
    if (!registeredFresh() && !registered.flight) readRegisteredBehind();
    // A list that was read before is answered at once, old or not; a reading that is running (or just started) is what the next call gets.
    // A failure is answered at once too, while it is new (nothing runs then); an old one has a reading running now, and is waited for like no list.
    const answer = () => (registered.flight ? { ...registered.value, reading: true } : registered.value);
    if (registered.value && (registered.value.available || !registered.flight)) return answer();
    // Nothing usable: wait a little for the reading, and say so when it is slower than that. (A timer of its own, not `pause`: a test that makes every pause
    // instant must still be able to hold a reading back.)
    let timer;
    const slow = new Promise((resolve) => { timer = setTimeout(resolve, Number.isFinite(registeredColdWaitMs) ? registeredColdWaitMs : REGISTERED_COLD_WAIT_MS); });
    await Promise.race([registered.flight, slow]);
    clearTimeout(timer);
    if (registered.flight) return { available: true, loading: true, reading: true, sessions: [], generated_at: new Date(now()).toISOString() };
    return registered.value || { available: false, reason: REGISTERED_FAILED, sessions: [], generated_at: new Date(now()).toISOString() };
  }

  // ------------------------------------------------------------------- sync

  // The live Herdr tabs the reading list lacks, for the picker's "Herdr tabs" group: each pane running Claude, Codex or Copilot whose session has a
  // log to read, in the order Herdr lists them. One a person took off the list is offered too: choosing it is a new yes. This runs on every state
  // poll, so it asks of each pane only what its agent's log needs (a Claude log is a look in the project folders; a Codex rollout is in the list the
  // scan already made; a Copilot log is a folder named for the session), and walks no sessions folder of its own.
  function unlistedPanes(sessions, ids, rollouts) {
    const have = new Set(ids);
    const found = [];
    for (const session of sessions) {
      for (const pane of session.panes) {
        const id = pane.session_id;
        if (!id || have.has(id)) continue;
        const readable = pane.agent === 'claude' ? Boolean(claudeLogPath(id))
          : pane.agent === 'codex' || !pane.agent ? rollouts().some((entry) => entry.session === id)
            : pane.agent === 'copilot' ? Boolean(copilotLog(id)) : false;
        if (!readable) continue;
        have.add(id);
        found.push({ session_id: id, label: pane.label, status: pane.status, herdr: session.name, agent: pane.agent });
      }
    }
    return found;
  }

  // The sessions running in a Herdr pane with Claude, Codex or Copilot that the reading list lacks and has a log to read, and that no
  // person took off the list. Only listing them changes the list; the panes are not touched.
  function unlistedLive(sessions) {
    const skip = new Set([...listed(), ...closedByHand()]);
    const found = [];
    const rollouts = rolloutsOnce();
    for (const session of sessions) {
      for (const pane of session.panes) {
        const id = pane.session_id;
        const codex = id && rollouts().some((entry) => entry.session === id);
        if ((pane.agent === 'claude' || pane.agent === 'codex' || pane.agent === 'copilot' || codex) && id && !skip.has(id) && logPath(id)) { skip.add(id); found.push(id); }
      }
    }
    return found;
  }

  // What the Sync button asks for: Herdr is read again now (not from the last scan), every live Claude, Codex or Copilot pane's session
  // not yet listed is listed (reader.py adopt, as follow lists the focused one, so /clear joins and labels work the
  // same), the pages are rebuilt from the session logs and the fleet records whether or not a log looks newer, and
  // the answer is state's, once it is done. That is the same read-only rebuild a changed log starts, so the reading
  // list, each session's live or ended state and every listed session's newest turns are all taken again.
  //
  // A press that finds a rebuild running waits for it, and then rebuilds again only if that one cannot show what the press asks for: a second one would read the same logs and
  // Herdr and make the same page, and the worker is busy for more than half of the busy hours, so a press used to cost the rest of one rebuild and a whole second one (45 to
  // 60 s on a busy day). The running rebuild is enough when it was a whole one that worked, a listed log was not written after it began (the page's stamp is when a build begins,
  // so a turn written while it ran counts as not in it), Herdr's panes are the ones it began with, no listed pane has closed and no live pane is missing from the list. Anything
  // else is a change the press must show and gets its own rebuild. A press that finds nothing running rebuilds as it always did, whether or not a log looks newer. Herdr is read
  // again either way. One thing is not looked at: a fleet record that changed on its own, with no session log written, shows with the next rebuild that runs, as it does on every page.
  async function sync(body, phone = false) {
    for (const key of Object.keys(body)) if (key !== 'follow') throw new RequestError('Unknown field.');
    if (body.follow !== undefined && typeof body.follow !== 'boolean') throw new RequestError('Invalid follow.');
    let waited = null;  // the last rebuild this press waited for, and how it ended
    while (build.running) {
      const run = build.running;
      if (!waited) note(`Sync: waiting for the rebuild under way (it began ${Math.round((awake() - run.awakeAt) / 1000)} s ago)`);
      waited = { run, result: await run.done };
    }
    const sessions = await scan({ fresh: true });
    notePaneChanges(listed(), sessions);
    const adopt = unlistedLive(sessions);
    if (waited) {
      const why = whyRebuildAgain(waited, sessions, adopt);
      if (!why) {
        note('Sync: that rebuild shows all the press asks for, so there is no second one');
        return { synced: now() / 1000, ...(await state(body.follow === true, false, phone)) };
      }
      note(`Sync: rebuilding again after it, because ${why}`);
    }
    const result = await runReader(adopt.length ? ['adopt', ...adopt] : ['rebuild']);
    if (result.code !== 0) throw new RequestError(build.error || 'The rebuild failed.', 502, 'rebuild_failed');
    build.paneClosed = false;
    return { synced: now() / 1000, ...(await state(body.follow === true, false, phone)) };
  }

  // Why a Sync that waited for a rebuild still needs one of its own, or null when that rebuild shows all the press asks for (see sync).
  function whyRebuildAgain({ run, result }, sessions, adopt) {
    if (!WHOLE_REBUILDS.has(run.args)) return `it was a quick one (${run.args})`;
    if (result.code !== 0) return 'it did not work';
    if (adopt.length) return 'a live pane is not on the reading list';
    if (build.paneClosed) return 'a listed pane has closed';
    if (run.herdr === null) return 'Herdr had not been read before it began';
    if (run.herdr !== herdrPrint(sessions)) return 'the panes in Herdr changed since it began';
    if (listed().some((id) => logFiles(id).some((file) => mtimeMs(file) >= run.started))) return 'a listed log was written after it began';
    return null;
  }

  // The Re-render button of a marked reply: a rebuild of every page now, whether or not a log looks newer. It waits for one already running.
  async function rerender(body) {
    if (Object.keys(body).length) throw new RequestError('Unknown field.');
    while (build.running) await build.running.done;
    const result = await runReader(['rebuild']);
    if (result.code !== 0) throw new RequestError(build.error || 'The rebuild failed.', 502, 'rebuild_failed');
    return { rendered: now() / 1000, stamp: stamp('prototype.stamp'), sheet: stamp('questionnaire.stamp') };
  }

  // ------------------------------------------------------------ reopen, close

  // Reopen lists a session to read again, even though its pane has closed; close takes one
  // off the list. Each waits for a running rebuild, runs its own, and answers when the page is built.
  async function changeList(command, body) {
    for (const key of Object.keys(body)) if (key !== 'session_id') throw new RequestError('Unknown field.');
    const sessionId = body.session_id;
    if (typeof sessionId !== 'string' || !SESSION_ID_RE.test(sessionId)) throw new RequestError('Invalid session id.');
    if (command === 'reopen' && !logPath(sessionId)) throw new RequestError('That session has no log to read.', 404, 'no_log');
    if (command === 'close' && !listed().includes(sessionId)) throw new RequestError('That session is not on the reading list.', 409, 'not_listed');
    while (build.running) await build.running.done;
    const result = await runReader([command, sessionId]);
    if (result.code !== 0) throw new RequestError(build.error || 'The rebuild failed.', 502, 'rebuild_failed');
    return { stamp: stamp('prototype.stamp') };
  }

  // A linked machine's reopen or close (peerlane.js). It reopens only what this node offers as a closed pane, lists, or dropped for a closed pane: never any session that merely has a log here.
  async function changeListForPeer(command, body) {
    if (command === 'reopen' && !listed().includes(body.session_id) && !dropped().includes(body.session_id)) {
      let closed = [];
      try { closed = JSON.parse(fs.readFileSync(path.join(outDir, 'live', 'index.json'), 'utf8')).closed || []; } catch { /* nothing is offered */ }
      if (!closed.some((c) => c && c.id === body.session_id)) throw new RequestError('That session is not one of the closed panes here.', 409, 'not_closed');
    }
    return changeList(command, body);
  }

  // The picker's "Herdr tabs": list one live tab's session and build the page with it now. It is a reopen for a pane that runs: the same wait
  // for a running rebuild, then reader.py tab, which leaves the closed-pane sweep and the chain walk of every other listed session to the next
  // ordinary rebuild (they are most of the time a rebuild takes, and a new tab changes neither). Answers when the page is built.
  async function addTab(body) {
    for (const key of Object.keys(body)) if (key !== 'session_id') throw new RequestError('Unknown field.');
    const sessionId = body.session_id;
    if (typeof sessionId !== 'string' || !SESSION_ID_RE.test(sessionId)) throw new RequestError('Invalid session id.');
    if (!logPath(sessionId)) throw new RequestError('That session has no log to read.', 404, 'no_log');
    if (!listed().includes(sessionId)) {
      while (build.running) await build.running.done;
      build.failedAdds.delete(sessionId);
      const result = await runReader(['tab', sessionId], sessionId);
      if (result.code !== 0) throw new RequestError(build.error || 'The rebuild failed.', 502, 'rebuild_failed');
    }
    return { stamp: stamp('prototype.stamp') };
  }

  // -------------------------------------------------------------------- send

  // Herdr's guide: a retained agent identity (even idle or done) does not mean the agent is in
  // the foreground; after Ctrl+Z a shell is, and each line sent would run as a command. So the
  // The pane's foreground must hold the named harness running this very session. Claude is
  // checked by its ~/.claude/sessions record; Codex is checked by its native rollout cwd.
  // Read-only: `herdr pane process-info`.
  async function checkForeground(pane, sessionId) {
    const result = await runner(herdrBin, ['--session', pane.herdr, 'pane', 'process-info', '--pane', pane.pane_id], { env: runEnv(), timeoutMs: 5000 });
    const info = ((((result.code === 0 && parseJson(result.stdout)) || {}).result) || {}).process_info;
    if (!info) throw new RequestError('Herdr could not say what runs in the pane, so nothing was sent. Check the pane first.', 502, 'herdr_failed');
    if (pane.agent === 'codex') {
      const actual = codexSessionForProcessInfo(info, pane.session_id);
      if (actual === sessionId) return;
      if (actual) throw new RequestError('The pane now runs another Codex session, so nothing was sent. Reload the page.', 409, 'other_session');
      throw new RequestError('The Codex agent is not in the foreground of its pane, so nothing was sent. Check the pane first.', 409, 'agent_not_foreground');
    }
    const processes = Array.isArray(info.foreground_processes) ? info.foreground_processes : [];
    const running = runningClaude();
    const held = processes.map((process) => running.get(process.pid)).filter(Boolean);
    if (held.includes(sessionId)) return;
    if (held.length) throw new RequestError('The pane now runs another Claude session, so nothing was sent. Reload the page.', 409, 'other_session');
    if (processes.some((process) => process.argv0 === 'claude')) return;
    throw new RequestError('The agent is not in the foreground of its pane (it may be suspended to a shell), so nothing was sent. Check the pane first.', 409, 'agent_not_foreground');
  }

  // ------------------------------------------------------------------ photos

  // out/uploads/, made owner-only (0700) every time it is used, and its real path (the one a person or an agent can open).
  function uploadsDir() {
    const dir = path.join(outDir, UPLOADS);
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(dir, 0o700);
    return fs.realpathSync(dir);
  }

  // Before a photo is saved or converted: the folder drops what is old (a photo after 30 days, a leftover conversion file after an hour).
  // Returns the bytes that stay; a photo to be saved is refused when they and it would pass 1 GB. A person clears space by deleting files in it.
  function tidyUploads(dir) {
    let total = 0;
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const file = path.join(dir, entry.name);
      let stat;
      try { stat = fs.statSync(file); } catch { continue; }
      if (now() - stat.mtimeMs > (entry.name.startsWith('.') ? UPLOAD_TEMP_KEEP_MS : UPLOAD_KEEP_MS)) {
        try { fs.unlinkSync(file); } catch { /* a person or another request got there first */ }
        continue;
      }
      total += stat.size;
    }
    return total;
  }

  // An iPhone's HEIC as JPEG bytes, converted by sips through two short-lived files in the folder, or null when it could not be. `longest` shrinks it to that many pixels on its longest side.
  async function heicToJpeg(bytes, dir, longest) {
    const stem = path.join(dir, '.convert-' + crypto.randomBytes(8).toString('hex'));
    const input = stem + '.heic';
    const output = stem + '.jpg';
    try {
      fs.writeFileSync(input, bytes, { mode: 0o600, flag: 'wx' });
      const result = await runner(sipsBin, ['-s', 'format', 'jpeg', '-s', 'formatOptions', '90', ...(longest ? ['-Z', String(longest)] : []), input, '--out', output], { env: runEnv(), timeoutMs: 30000 });
      if (result.code !== 0) return null;
      const converted = fs.readFileSync(output);
      const kind = sniffImage(converted);
      return kind && kind.ext === '.jpg' ? converted : null;
    } catch { return null; } finally {
      for (const file of [input, output]) { try { fs.unlinkSync(file); } catch { /* never made */ } }
    }
  }

  // The name a refusal of a photo shows back; it is never used for the file.
  const photoLabel = (body) => (typeof body.name === 'string' ? body.name : '').replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, 60) || 'That file';

  // The bytes an upload carries, when they are base64 and within the size a photo may be.
  function photoBytes(body) {
    const label = photoLabel(body);
    if (typeof body.data !== 'string' || !/^[A-Za-z0-9+/]+={0,2}$/.test(body.data)) throw new RequestError(label + ' arrived empty or damaged, so it was not saved.', 400, 'bad_data');
    const bytes = Buffer.from(body.data, 'base64');
    if (bytes.length > MAX_PHOTO_BYTES) throw new RequestError(label + ' is ' + megabytes(bytes.length) + '; a photo can be at most ' + megabytes(MAX_PHOTO_BYTES) + '.', 413, 'too_big');
    return bytes;
  }

  // An upload for another machine as it crosses the link. A HEIC becomes a JPEG here first, because that machine may have no converter (a Linux one has no sips); anything else crosses as it
  // came, for that machine to check. One too big as a JPEG is made again at the longest side a node's own page uses (attach.js).
  async function uploadForMachine(body) {
    const head = typeof body.data === 'string' ? sniffImage(Buffer.from(body.data.slice(0, 24), 'base64')) : null;
    if (!head || !head.heic) return { body };
    const label = photoLabel(body);
    const bytes = photoBytes(body);
    const dir = uploadsDir();
    tidyUploads(dir);
    let jpeg = await heicToJpeg(bytes, dir);
    if (jpeg && jpeg.length > MAX_PHOTO_BYTES) jpeg = await heicToJpeg(bytes, dir, FAR_PHOTO_SIDE);
    if (!jpeg) throw new RequestError(label + ' is a HEIC photo and the ' + here + ' could not convert it to JPEG (it uses sips), so it was not sent.', 415, 'heic_failed');
    if (jpeg.length > MAX_PHOTO_BYTES) throw new RequestError(label + ' is over ' + megabytes(MAX_PHOTO_BYTES) + ' as a JPEG, even made smaller, so it was not sent.', 413, 'too_big');
    return { body: { ...body, data: jpeg.toString('base64') }, converted: 'heic' };
  }

  // What the page's upload asks: one photo, checked by its bytes and saved under a random name. { id, bytes, type[, converted] }.
  async function uploadPhoto(body) {
    for (const key of Object.keys(body)) if (key !== 'data' && key !== 'name') throw new RequestError('Unknown field.');
    if (typeof body.name !== 'undefined' && typeof body.name !== 'string') throw new RequestError('Invalid name.');
    const label = photoLabel(body);
    let bytes = photoBytes(body);
    let kind = sniffImage(bytes);
    if (!kind) throw new RequestError(label + ' is not a PNG, JPEG, GIF, WebP or HEIC image, so it was not saved.', 415, 'not_image');
    const dir = uploadsDir();
    if (tidyUploads(dir) + bytes.length > UPLOADS_FULL_BYTES) throw new RequestError('The ' + here + '\'s photo folder is full (1 GB). Delete old files in setup/transcript-reader/out/uploads, then try again.', 507, 'folder_full');
    let converted = false;
    if (kind.heic) {
      const jpeg = await heicToJpeg(bytes, dir);
      if (!jpeg) throw new RequestError(label + ' is a HEIC photo and the ' + here + ' could not convert it to JPEG (it uses sips), so it was not saved.', 415, 'heic_failed');
      bytes = jpeg;
      kind = sniffImage(bytes);
      converted = true;
    }
    const name = crypto.randomBytes(16).toString('hex') + kind.ext;
    const file = path.join(dir, name);
    try {
      fs.writeFileSync(file, bytes, { mode: 0o600, flag: 'wx' });
      fs.chmodSync(file, 0o600);
    } catch { throw new RequestError(label + ' could not be saved on the ' + here + '.', 500, 'upload_failed'); }
    return { id: name, bytes: bytes.length, type: kind.type, ...(converted ? { converted: 'heic' } : {}) };
  }

  // The saved photos a send names, as absolute paths, or a RequestError saying why none is typed: each id must be one upload gave
  // (never a path), still a plain file of this folder, and together they stay within the count and the size a message may carry.
  function checkPhotos(value) {
    if (value === undefined) return [];
    if (!Array.isArray(value)) throw new RequestError('Invalid photos.');
    if (value.length > MAX_PHOTOS) throw new RequestError('A message can carry at most ' + MAX_PHOTOS + ' photos.', 413, 'too_many');
    let dir;
    try { dir = fs.realpathSync(path.join(outDir, UPLOADS)); } catch { dir = null; }
    const seen = new Set();
    const files = [];
    let total = 0;
    for (const id of value) {
      if (typeof id !== 'string' || !UPLOAD_NAME_RE.test(id)) throw new RequestError('Invalid photo id.');
      if (seen.has(id)) throw new RequestError('The same photo is listed twice.');
      seen.add(id);
      let stat = null;
      try { stat = dir && fs.lstatSync(path.join(dir, id)); } catch { stat = null; }
      if (!stat || !stat.isFile()) throw new RequestError('A photo is no longer on the ' + here + ', so nothing was sent. Add it again.', 409, 'image_gone');
      total += stat.size;
      files.push(path.join(dir, id));
    }
    if (total > MAX_PHOTOS_BYTES) throw new RequestError('The photos add up to ' + megabytes(total) + '; a message can carry at most ' + megabytes(MAX_PHOTOS_BYTES) + '.', 413, 'too_big');
    return files;
  }

  // The text that goes to the pane: what was typed, then one line for each photo naming its file, as Claude Code is pointed at a picture.
  const withPhotos = (typed, files) => [typed, files.map((file) => 'Attached image: ' + file).join('\n')].filter(Boolean).join('\n\n');

  // The shadow store (S1) records its own live binding for the pane beside this check's result, once per Send, to prove the store against the
  // foreground process. Off unless CONN_READER_STORE_RECORDER names store/reader_store.py. Fire and forget: it never delays, changes or refuses a send.
  function recordSendCheck(pane, sessionId, result) {
    const recorder = env.CONN_READER_STORE_RECORDER;
    if (!recorder) return;
    try {
      Promise.resolve(runner(pythonBin, ['-I', recorder, 'record-send', '--herdr-session', pane.herdr, '--pane', pane.pane_id, '--session', sessionId, '--result', result],
        { env: runEnv(), timeoutMs: 5000 })).catch(() => {});
    } catch { /* a recorder that cannot start is not a reason to refuse a send */ }
  }

  // The pane's screen as Herdr shows it now, or null when Herdr would not show it: a screen that cannot be read never stops a send.
  async function paneScreen(pane) {
    try {
      const result = await runner(herdrBin, ['--session', pane.herdr, 'agent', 'read', pane.pane_id, '--source', 'visible'], { env: runEnv(), timeoutMs: 5000 });
      return result.code === 0 && !result.timedOut ? result.stdout : null;
    } catch { return null; }
  }

  // Whether the session's log took a message Herdr has just typed (sendconfirm.js): 'delivered', 'queued' (the agent was working and keeps it),
  // 'answered_dialog' (it became the typed answer of a question), or 'not_delivered' after about 10 s with nothing in the log, with the pane's screen from before the send.
  // null says nothing (the log cannot be read), and then the page does what it always did.
  async function confirmDelivery(watch, pane, screen) {
    for (let i = 0; i <= DELIVERY_POLLS; i += 1) {
      if (i) await pause(DELIVERY_POLL_MS);
      const state = watch.check();
      if (state === undefined) return null;
      if (state) return { state };
    }
    const kept = screen === null ? [] : sendConfirm.keptScreen(screen);
    note(`send to ${pane.label || pane.pane_id} (${pane.herdr} ${pane.pane_id}): nothing in its log after ${DELIVERY_POLLS * DELIVERY_POLL_MS / 1000} s; the screen before it: ${screen === null ? 'not readable' : JSON.stringify(kept)}`);
    return { state: 'not_delivered', screen: kept };
  }

  // What was typed of a Send's body. With photos the words may be none; a slash command goes alone, so the agent still reads it as a command.
  const typedWords = (body, files) => (files.length && (body.text === undefined || (typeof body.text === 'string' && !body.text.trim())) ? '' : checkText(body.text));

  // options.confirm: the page's own Send asks for the log to be checked (the hosted copy's drain and the board's composer do not, and wait for nothing).
  async function sendPrompt(body, { confirm = false } = {}) {
    for (const key of Object.keys(body)) if (key !== 'session_id' && key !== 'text' && key !== 'images') throw new RequestError('Unknown field.');
    const sessionId = body.session_id;
    if (typeof sessionId !== 'string' || !SESSION_ID_RE.test(sessionId)) throw new RequestError('Invalid session id.');
    const files = checkPhotos(body.images);
    const typed = typedWords(body, files);
    if (files.length && typed.startsWith('/')) throw new RequestError('A command goes on its own, so it cannot carry photos.', 400, 'command_with_photos');
    const text = withPhotos(typed, files);
    if (!(sendable ? sendable() : listed()).includes(sessionId)) throw new RequestError('That session is not on the reading list.', 409, 'not_listed');
    // A Copilot session is read only. This is known from its log, so nothing is asked of Herdr and no key reaches a pane.
    if (isCopilotSession(sessionId)) throw new RequestError(COPILOT_SEND_REFUSAL, 409, 'copilot_send_unsupported');
    const sessions = await scan({ fresh: true });
    const matches = sessions.flatMap((session) => session.panes.filter((p) => p.session_id === sessionId).map((p) => ({ ...p, herdr: session.name })));
    if (!matches.length) throw new RequestError('No live Herdr pane is running that session, so nothing was sent.', 409, 'no_pane');
    if (matches.length > 1) throw new RequestError('Several Herdr panes show that session, so nothing was sent.', 409, 'several_panes');
    const pane = matches[0];
    if (pane.status === 'blocked') throw new RequestError(BLOCKED_REFUSAL, 409, 'agent_blocked');
    // Herdr's own guide: `unknown` (or any other state) does not show the agent is in the
    // foreground, so the text could land in a shell. A working agent queues the message.
    if (!SENDABLE.has(pane.status)) throw new RequestError('Herdr cannot tell what the agent is doing (it may be suspended to a shell), so nothing was sent. Check the pane first.', 409, 'agent_unknown');
    try {
      await checkForeground(pane, sessionId);
      recordSendCheck(pane, sessionId, 'ok');
    } catch (error) {
      if (error && (error.code === 'other_session' || error.code === 'agent_not_foreground')) recordSendCheck(pane, sessionId, error.code);
      throw error;
    }
    if (sending) throw new RequestError('Another message is still being sent.', 409, 'busy');
    sending = true;
    let screen = null;
    let watch = null;
    try {
      if (pane.agent === 'codex' && typed.startsWith('$')) await pause(CODEX_SKILL_SETTLE_MS);
      // A choice prompt or question dialog on the screen takes what is typed (as its answer, or nowhere), and the Enter that sends would choose an option: Herdr does not report all of
      // them as blocked, so the screen is read before any key goes.
      screen = await paneScreen(pane);
      if (screen !== null && sendConfirm.choiceOnScreen(screen)) throw new RequestError(BLOCKED_REFUSAL, 409, 'agent_blocked');
      // The log is watched from its size now. A slash command may be handled by Claude Code itself (a /clear starts another log), so those are not waited for.
      const logFile = confirm && !text.startsWith('/') ? claudeLogPath(sessionId) : null;
      watch = logFile ? sendConfirm.watchLog(logFile, text) : null;
      for (let i = 0; i < CLEAR_CALLS; i += 1) {
        if (i) await pause(CLEAR_PAUSE_MS);
        const cleared = await runner(herdrBin, ['--session', pane.herdr, 'agent', 'send-keys', pane.pane_id, ...CLEAR_KEYS], { env: runEnv(), timeoutMs: 5000 });
        if (cleared.code !== 0) throw new RequestError('Herdr could not empty the pane\'s input box, so nothing was sent. Check the pane before sending again.', 502, 'herdr_failed');
      }
      const result = await runner(herdrBin, ['--session', pane.herdr, 'agent', 'prompt', pane.pane_id, text], { env: runEnv(), timeoutMs: 15000 });
      if (result.code !== 0) {
        if (/agent_blocked/.test(result.stdout + result.stderr)) throw new RequestError(BLOCKED_REFUSAL, 409, 'agent_blocked');
        // The prompt call is where the text goes in: when it fails, whether it went in is not known (a Send forwarded from another machine keeps that in its ledger, sendledger.js).
        throw Object.assign(new RequestError(result.timedOut ? 'Herdr did not answer in time; check the pane before sending again.' : 'Herdr did not accept the message.', 502, 'herdr_failed'), { typed: 'maybe' });
      }
    } finally { sending = false; }
    // Another message may be sent while this one is looked for: only a read of a file waits here.
    const delivery = watch ? await confirmDelivery(watch, pane, screen) : null;
    // With photos, the text as it went (their paths are only known here); the page matches its log line by it.
    return { label: pane.label, herdr: pane.herdr, status: pane.status, ...(files.length ? { text } : {}), ...(delivery ? { delivery } : {}) };
  }

  // ------------------------------------------------------------------- queue

  // The hosted copy's Send, from a page served here: the request is written into the copy's
  // q/ folder, for drain.js to send when the sync agent next runs. Nothing is sent to Herdr, and
  // a request is written once (never replaced), owner-only like every file this reader writes.
  function queueWrite(body) {
    for (const key of Object.keys(body)) if (!['copy', 'id', 'object', 'data'].includes(key)) throw new RequestError('Unknown field.');
    const folder = body.copy;
    if (folder !== 'hosted' && folder !== 'bucket') throw new RequestError('Unknown copy.');
    if (typeof body.id !== 'string' || !QUEUE_ID_RE.test(body.id)) throw new RequestError('Invalid request id.');
    let bytes;
    let name;
    if (folder === 'hosted') {
      const object = body.object;
      if (body.data !== undefined || !object || typeof object !== 'object' || Array.isArray(object)) throw new RequestError('Invalid request.');
      for (const key of Object.keys(object)) if (!['session_id', 'text', 'at'].includes(key)) throw new RequestError('Unknown field.');
      if (typeof object.session_id !== 'string' || !SESSION_ID_RE.test(object.session_id)) throw new RequestError('Invalid session id.');
      if (isCopilotSession(object.session_id)) throw new RequestError(COPILOT_SEND_REFUSAL, 409, 'copilot_send_unsupported');
      if (!Number.isFinite(object.at)) throw new RequestError('Invalid time.');
      bytes = Buffer.from(JSON.stringify({ id: body.id, session_id: object.session_id, text: checkText(object.text), at: object.at }), 'utf8');
      name = body.id + '.json';
    } else {
      // Sealed by the page: only its envelope can be checked here (the bytes open with the passphrase's key, which this server never has).
      if (body.object !== undefined || typeof body.data !== 'string' || !/^[A-Za-z0-9+/]+={0,2}$/.test(body.data)) throw new RequestError('Invalid request.');
      bytes = Buffer.from(body.data, 'base64');
      if (bytes.length < 32 || bytes.length > MAX_QUEUE_BODY_BYTES || !bytes.subarray(0, 4).equals(SEALED_MAGIC)) throw new RequestError('That is not a sealed request.');
      name = body.id + '.json.enc';
    }
    const directory = path.join(outDir, folder, 'q');
    // A request taken back (unqueue) is never queued after that, whenever the post that carries it turns up.
    if (fs.existsSync(path.join(directory, cancelledName(body.id)))) throw new RequestError('That request was taken back, so it was not queued.', 409, 'cancelled');
    let waiting = 0;
    try { waiting = fs.readdirSync(directory).filter((entry) => !entry.startsWith('.')).length; } catch { waiting = 0; }
    if (waiting >= MAX_QUEUED) throw new RequestError('Too many messages are waiting for the ' + here + '. Wait for them to be sent.', 429, 'queue_full');
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
    try { fs.writeFileSync(path.join(directory, name), bytes, { mode: 0o600, flag: 'wx' }); } catch (error) {
      if (error.code === 'EEXIST') throw new RequestError('That request is already queued.', 409, 'exists');
      throw new RequestError('The request could not be queued.', 500, 'queue_failed');
    }
    return { id: body.id, queued: waiting + 1 };
  }

  // Taking a queued message back. The request waits in q/<id>.json (plain) or q/<id>.json.enc (sealed), and the drain
  // takes it by renaming that file to <name>.claimed (drain.js), so a rename is the one atomic step both sides use: whoever
  // renames first has the message, and the other finds the file gone. This route renames it to a tombstone, .cancelled-<id>,
  // and empties that, so:
  //   cancelled  the message was waiting and is now taken back, or this server never had it (a send held on a phone whose
  //              post, or only its answer, was lost) and now refuses it if it still turns up. Either way no drain will send it.
  //   too_late   the drain has it (claimed, or its receipt is written): it is being sent, was sent, or was refused, and the
  //              receipt says which. Nothing is changed.
  // Nothing here can read a sealed request: it is never opened, only renamed.
  function unqueue(body) {
    for (const key of Object.keys(body)) if (key !== 'copy' && key !== 'id') throw new RequestError('Unknown field.');
    const folder = body.copy;
    if (folder !== 'hosted' && folder !== 'bucket') throw new RequestError('Unknown copy.');
    if (typeof body.id !== 'string' || !QUEUE_ID_RE.test(body.id)) throw new RequestError('Invalid request id.');
    const ext = folder === 'bucket' ? '.json.enc' : '.json';
    const directory = path.join(outDir, folder, 'q');
    const waiting = path.join(directory, body.id + ext);
    const tombstone = path.join(directory, cancelledName(body.id));
    const there = (file) => { try { fs.statSync(file); return true; } catch { return false; } };
    let renamed = false;
    try { fs.renameSync(waiting, tombstone); renamed = true; } catch (error) {
      if (error.code !== 'ENOENT') throw new RequestError('The message could not be taken back.', 500, 'unqueue_failed');
    }
    if (renamed) {
      // Taken back already; the tombstone only has to say so, so the request's text is not kept.
      try { fs.writeFileSync(tombstone, '', { mode: 0o600 }); } catch { /* the rename was the cancel */ }
      return { state: 'cancelled' };
    }
    if (there(tombstone)) return { state: 'cancelled' };
    if (there(waiting + '.claimed') || there(path.join(outDir, folder, 'r', body.id + ext))) return { state: 'too_late' };
    // Nothing here has ever had it. A tombstone makes sure a late copy of the same post is refused.
    let tombstones = 0;
    try { tombstones = fs.readdirSync(directory).filter((entry) => entry.startsWith('.cancelled-')).length; } catch { tombstones = 0; }
    if (tombstones >= MAX_TOMBSTONES) throw new RequestError('Too many messages were taken back recently. Try again later.', 429, 'queue_full');
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
    fs.writeFileSync(tombstone, '', { mode: 0o600 });
    return { state: 'cancelled' };
  }

  // -------------------------------------------------------------- HTML files

  // key -> { dir, entry, flat, only, expires } for each file shown: the folder it is in, its name, whether that folder is
  // itself an allowed root (so only its own files may load, nothing below), whether the file is all the key opens (an image),
  // and when the key lapses from disuse.
  const views = new Map();

  const within = (real, base) => real === base || real.startsWith(base + path.sep);
  const roots = () => [homeDir, ...tempRoots].map(realLocation);
  // Who is asking for a file: the laptop (loopback), which may read under the home and temp folders, or the phone (a tailnet listener). `scopeOf(req)`. The phone reads what the laptop reads,
  // unless this computer's owner named folders for it (CONN_READER_PHONE_ROOTS): then it is held to them (phonescope.js), which is what narrowed(scope) says.
  const LAPTOP = { phone: false };
  const PHONE = { phone: true };
  const scopeOf = (req) => (guards.has(req) ? PHONE : LAPTOP);
  // Where the key of the route for Conn is published ('' for nowhere), whether or not this reader serves that route.
  const connRouteFile = connRouteOption && typeof connRouteOption === 'object' && 'file' in connRouteOption ? connRouteOption.file : connRouteLib.defaultFile(env);
  // The paths no listener may read: the reader's own out/ (the passcode hash's default home, the sessions, the uploads, every transcript page), the passcode file with the sessions and the throttle
  // beside it, and the two files it publishes its route keys in (the Claude hook's and Conn's), wherever they are kept. Every listener sees them as secret files (doctypes.secretPath); a narrowed
  // phone does not see them at all (phonescope.js).
  const keptRaw = () => [outDir, permissionsHookFile, connRouteFile, ...(tailnet ? [tailnet.passcodeFile, `${tailnet.passcodeFile}.sessions`, `${tailnet.passcodeFile}.throttle`] : [])].filter(Boolean);
  const keptPaths = () => keptRaw().map(realLocation);
  const phoneScope = phonescope.create({ home: homeDir, env, real: realLocation, denied: keptRaw });
  const narrowed = (scope) => scope.phone && phoneScope.narrowed;
  // The folders a request may read under: the laptop's roots, or the narrowed phone's.
  const rootsFor = (scope) => (narrowed(scope) ? phoneScope.roots() : roots());
  // Whether a real path may be read for this scope: under one of its roots and, for a narrowed phone, not a dot name below the root and not a kept path.
  const reachable = (real, scope) => (narrowed(scope) ? phoneScope.allows(real) : roots().some((root) => within(real, root)));
  const outsideMessage = (what, scope) => (narrowed(scope) ? 'That ' + what + ' is not one the phone may open.' : 'That ' + what + ' is outside the home and temp folders.');

  function pruneViews() {
    for (const [key, view] of views) if (view.expires <= now()) views.delete(key);
    while (views.size > MAX_VIEWS) views.delete(views.keys().next().value);
  }

  // What the Open button of an HTML file or an image asks: the file as the last build listed it, checked now. The listing
  // comes from the page's own build (never from the request), so only a file a listed conversation named, or that sits in a listed
  // leader's task folder, opens.
  const OPENABLE = {
    html: { listing: [HTML_FILES], type: HTML_PAGE_RE, limit: MAX_HTML_BYTES, not: ['That is not an HTML file.', 'not_html'] },
    image: { listing: [IMAGE_FILES], type: IMAGE_FILE_RE, limit: MAX_IMAGE_BYTES, not: ['That is not an image file.', 'not_image'] },
    md: { listing: [MD_FILES, LIVE_MD_FILES], type: MD_FILE_RE, limit: MAX_DOC_BYTES, not: ['That is not a markdown file.', 'not_markdown'] },
  };
  // The file the page asked for by its id, from the listing the last build wrote and checked now: still there, of the kind the listing is
  // for, inside the home or a temp folder, and within the limit.
  function listedFile(body, rules, scope = LAPTOP) {
    for (const key of Object.keys(body)) if (key !== 'id') throw new RequestError('Unknown field.');
    if (typeof body.id !== 'string' || !HTML_ID_RE.test(body.id)) throw new RequestError('Invalid file id.');
    // The first listing that names the id: the page's own, then (for markdown) the lite page's.
    let named = null;
    for (const name of rules.listing) {
      let listing = null;
      try { listing = parseJson(fs.readFileSync(path.join(outDir, name), 'utf8')); } catch { listing = null; }
      if (listing && typeof listing === 'object' && Object.hasOwn(listing, body.id)) { named = listing[body.id]; break; }
    }
    // A file dir-open registered: the person chose it in a folder listing (on this computer or, signed in, from the phone: the same listing for both). Its id is the build's own (a hash of the path).
    if (named === null && browsed.has(body.id)) named = browsed.get(body.id);
    if (typeof named !== 'string' || !path.isAbsolute(named)) throw new RequestError('That file is not on the page. Sync to rebuild it.', 404, 'not_listed');
    named = homeAlias.canonical(named);
    let real;
    let stat;
    try { real = fs.realpathSync.native(named); stat = fs.statSync(real); } catch { throw new RequestError('That file is gone.', 404, 'gone'); }
    if (!stat.isFile()) throw new RequestError('That file is gone.', 404, 'gone');
    if (!rules.type.test(real)) throw new RequestError(rules.not[0], 404, rules.not[1]);
    if (!reachable(real, scope)) throw new RequestError(outsideMessage('file', scope), 403, 'outside');
    if (doctypes.secretPath(real, homeReal(), named, keptPaths())) throw new RequestError(SECRET_REFUSAL, 403, 'secret');
    if (stat.size > rules.limit) throw new RequestError('That file is over ' + (rules.limit >= 1024 * 1024 ? rules.limit / 1024 / 1024 + ' MB' : rules.limit / 1024 + ' KB') + '.', 413, 'too_big');
    return { real, stat };
  }

  function fileOpen(body, kind, scope = LAPTOP) {
    const { real, stat } = listedFile(body, OPENABLE[kind], scope);
    const key = crypto.randomBytes(16).toString('base64url');
    const dir = path.dirname(real);
    views.set(key, { dir, entry: path.basename(real), flat: rootsFor(scope).includes(dir), only: kind === 'image', phone: scope.phone, expires: now() + VIEW_IDLE_MS });
    pruneViews();
    return { url: HTML_ROUTE + key + '/' + encodeURIComponent(path.basename(real)), name: path.basename(real), size: stat.size, mtime: stat.mtimeMs / 1000 };
  }

  // -------------------------------------------------------------- browsing a folder (Files > Folder in the Documents view)

  // id -> real path of the files dir-open registered (what the open routes read besides the build's listing), the newest last. In memory: a restart forgets them, and the page asks again.
  const browsed = new Map();
  const MAX_BROWSED = 500;
  const DIR_MAX_ENTRIES = 400, DIR_MIN_FILES = 100, DIR_SCAN_MAX = 3000;
  const dirHeld = new Map();  // folder -> when a listing of it did not answer
  // The work of every item, a few at a time: a folder of thousands is not read with thousands of files open at once.
  async function inChunks(items, size, work) {
    const out = [];
    for (let at = 0; at < items.length; at += size) out.push(...(await Promise.all(items.slice(at, at + size).map(work))));
    return out;
  }
  const homeReal = () => realLocation(homeDir);
  // The root a real path is under (the longest), or null.
  const rootOf = (real, scope = LAPTOP) => rootsFor(scope).filter((root) => within(real, root)).sort((a, b) => b.length - a.length)[0] || null;
  // The id the page's own build gives a file (build_prototype.doc_key): the first ten letters of the SHA-1 of its path.
  const docId = (real) => crypto.createHash('sha1').update(real).digest('hex').slice(0, 10);
  // How the page shows a file's folder (build_prototype.shown_dir): under the home as ~/..., a file in the home itself as ~/.
  function shownDir(real) {
    const home = homeReal(), parent = path.dirname(real);
    if (parent === home) return '~/.';
    return parent.startsWith(home + path.sep) ? '~/' + parent.slice(home.length + 1) : parent;
  }
  function shownPath(real) {
    const home = homeReal();
    if (real === home) return '~';
    return real.startsWith(home + path.sep) ? '~/' + real.slice(home.length + 1) : real;
  }
  // The real path of a folder or file the page named, checked now: absolute, there, of the kind asked for, under the home or a temp folder (a dot name is a name like any other: the owner, 2026-11-20).
  // For a narrowed phone (scope) the folders are phonescope.js's: its roots, no dot name below one, nothing of the reader's out/ or the passcode files.
  function chosen(body, want, scope = LAPTOP) {
    for (const key of Object.keys(body)) if (key !== 'path') throw new RequestError('Unknown field.');
    // "~" alone is this machine's home folder: where the Folder view of another machine starts (a page does not know that machine's home). A narrowed phone may not open the home folder, so for it
    // "~" is the first of its own folders.
    if (body.path === '~' && want === 'folder') body = { path: (narrowed(scope) && phoneScope.roots()[0]) || homeDir };
    if (typeof body.path !== 'string' || !path.isAbsolute(body.path) || body.path.length > 2048 || body.path.includes('\u0000')) throw new RequestError('Invalid path.');
    // A narrowed phone is told nothing about a place outside its roots, not even whether anything is there: the scope is checked before the disk is (a path that does not exist is judged by the folder it would be in).
    if (narrowed(scope)) {
      const where = realLocation(homeAlias.canonical(body.path));
      if (!rootOf(where, scope) || !reachable(where, scope)) throw new RequestError(outsideMessage(want, scope), 403, 'outside');
    }
    let real;
    let stat;
    try { real = fs.realpathSync.native(homeAlias.canonical(body.path)); stat = fs.statSync(real); } catch { throw new RequestError('That ' + want + ' is gone.', 404, 'gone'); }
    if (want === 'folder' ? !stat.isDirectory() : !stat.isFile()) throw new RequestError('That ' + want + ' is gone.', 404, 'gone');
    const root = rootOf(real, scope);
    if (!root || !reachable(real, scope)) throw new RequestError(outsideMessage(want, scope), 403, 'outside');
    return { real, stat, root };
  }

  // The folder as a list: its folders and every file in it, folders first, each by name, dot names too. A file's kind is what its name says (doctypes.kindOfName: md, html, image, code,
  // text, or binary for a kind that is never text; `secret` for a file that may hold secrets, which is listed and never opened); what it opens as is decided when it is opened. Links that
  // lead out of the allowed folders are left out; at most DIR_MAX_ENTRIES are sent, and `truncated` says when there were more. A folder that does not answer (macOS waiting for a
  // permission, a cloud folder not syncing) is told as the markdown reader tells it, and is not asked again for a while.
  async function dirList(body, scope = LAPTOP) {
    const { real, root } = chosen(body, 'folder', scope);
    const home = homeReal();
    const kept = keptPaths();
    const stuck = new RequestError('That folder is not answering (macOS may be waiting for a permission, or a cloud folder is not syncing). Try again in a few minutes.', 504, 'unresponsive');
    if (dirHeld.has(real) && now() - dirHeld.get(real) < MD_HOLD_MS) throw stuck;
    dirHeld.delete(real);
    let timer;
    const reading = fs.promises.readdir(real, { withFileTypes: true });
    const late = new Promise((resolve) => { timer = setTimeout(resolve, mdReadMs, null); if (timer.unref) timer.unref(); });
    let found;
    try { found = await Promise.race([reading, late]); } catch (error) {
      if (error && (error.code === 'EACCES' || error.code === 'EPERM')) throw new RequestError('This computer does not let the reader into that folder.', 403, 'denied');
      throw new RequestError('That folder is gone.', 404, 'gone');
    } finally { clearTimeout(timer); }
    if (found === null) { dirHeld.set(real, now()); reading.catch(() => {}); throw stuck; }
    // A narrowed phone does not see a dot name, nor the reader's own out/ or the passcode files, in a listing.
    const hide = narrowed(scope) ? phoneScope.hider() : null;
    const seen = hide ? found.filter((entry) => !hide(real, entry.name)) : found;
    const all = seen.slice().sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));   // alphabetical, so a folder too big to scan is cut the same way each time
    const visible = all.slice(0, DIR_SCAN_MAX);
    const looked = await inChunks(visible, 64, async (entry) => {
      const full = path.join(real, entry.name);
      try {
        let target = full;
        if (entry.isSymbolicLink()) {
          target = await fs.promises.realpath(full);
          if (!rootOf(target, scope) || !reachable(target, scope)) return null;
        }
        const stat = await fs.promises.stat(target);
        if (stat.isDirectory()) return { name: entry.name, kind: 'dir', size: 0, mtime: stat.mtimeMs / 1000 };
        if (!stat.isFile()) return null;
        // What a link points at, as dir-open will judge it (a link is secret by its own name or by its target's).
        const kind = doctypes.secretPath(target, home, entry.name, kept) ? 'secret' : doctypes.kindOfName(path.basename(target)).kind;
        return { name: entry.name, kind, size: stat.size, mtime: stat.mtimeMs / 1000 };
      } catch { return null; }
    });
    const entries = looked.filter(Boolean);
    const order = (a, b) => a.name.localeCompare(b.name, 'en', { numeric: true, sensitivity: 'base' }) || (a.name < b.name ? -1 : 1);
    entries.sort((a, b) => (a.kind === 'dir' ? 0 : 1) - (b.kind === 'dir' ? 0 : 1) || order(a, b));
    // Folders first, but a folder of hundreds of folders still shows some files: at most DIR_MAX_DIRS folders, and the rest of the room is for files.
    const dirs = entries.filter((e) => e.kind === 'dir'), files = entries.filter((e) => e.kind !== 'dir');
    const shownDirs = dirs.slice(0, DIR_MAX_ENTRIES - Math.min(files.length, DIR_MIN_FILES));
    const shown = shownDirs.concat(files.slice(0, DIR_MAX_ENTRIES - shownDirs.length));
    const up = path.dirname(real);
    const parent = real !== root && up !== real && rootOf(up, scope) ? up : null;
    return {
      path: real, shown: shownPath(real), name: path.basename(real) || real, parent, parent_name: parent ? (path.basename(parent) || parent) : null,
      entries: shown, truncated: shown.length < entries.length || all.length > DIR_SCAN_MAX,
    };
  }

  // ---- search in the folder (dir-find) and the pinned folders (folder-pins)

  // A folder read for the search: the entries as { name, dir, file, link }, or null (gone, denied, or not answering for FIND_READ_MS, which holds it out of the next searches for a while: a folder
  // macOS keeps behind a permission dialog would otherwise cost every search the wait). Kept apart from dirHeld: a search is in more of a hurry than a listing, so a folder it gave up on is
  // still listed when asked for.
  const FIND_READ_MS = Math.min(mdReadMs, 1500);
  const findHeld = new Map();
  let finding = 0;
  async function findRead(real) {
    if ((findHeld.has(real) && now() - findHeld.get(real) < MD_HOLD_MS) || (dirHeld.has(real) && now() - dirHeld.get(real) < MD_HOLD_MS)) return null;
    findHeld.delete(real);
    if (findHeld.size > 500) for (const [folder, since] of findHeld) if (now() - since >= MD_HOLD_MS) findHeld.delete(folder);   // a hold that ran out is forgotten
    let timer;
    const reading = fs.promises.readdir(real, { withFileTypes: true });
    const late = new Promise((resolve) => { timer = setTimeout(resolve, FIND_READ_MS, null); if (timer.unref) timer.unref(); });
    let found;
    try { found = await Promise.race([reading, late]); } catch { return null; } finally { clearTimeout(timer); }
    if (found === null) { findHeld.set(real, now()); reading.catch(() => {}); return null; }
    return found.map((entry) => ({ name: entry.name, dir: entry.isDirectory(), file: entry.isFile(), link: entry.isSymbolicLink() }));
  }

  // The folders and files whose name has the words typed, under a folder the listing could show (foldersearch.js has the rules). `gone()` says the page gave the request up.
  async function dirFind(body, gone = () => false, scope = LAPTOP) {
    for (const key of Object.keys(body)) if (key !== 'path' && key !== 'q') throw new RequestError('Unknown field.');
    if (typeof body.q !== 'string' || !foldersearch.parseQuery(body.q)) throw new RequestError('Type a name to look for (at most ' + foldersearch.MAX_QUERY + ' letters and ' + foldersearch.MAX_WORDS + ' words).', 400, 'bad_query');
    const { real } = chosen({ path: body.path }, 'folder', scope);
    if (finding >= maxFinds) throw new RequestError('Searches are already running. Try again in a moment.', 429, 'busy');
    finding += 1;
    try {
      // For a narrowed phone the walk skips every dot name, the reader's own out/, the passcode files and the route-key files: it does not enter them and names none of them.
      const found = await foldersearch.find({ start: real, home: homeReal(), query: body.q, readDir: findRead, now, cancelled: gone, denied: keptPaths(), ...(narrowed(scope) ? { hide: phoneScope.hider() } : {}) });
      const { stopped, dirs, ms, ...answer } = found;
      return { path: real, shown: shownPath(real), name: path.basename(real) || real, q: body.q.trim(), ...answer };
    } finally { finding -= 1; }
  }

  // Whether a pinned folder is still there for the pin list, looked at now: ok; gone (not there, or no longer a folder); blocked (outside the home and temp folders, or the computer does not let the
  // reader in); slow (it did not answer: a click is tried and says so).
  async function pinState(pinned, scope = LAPTOP) {
    let timer;
    const late = new Promise((resolve) => { timer = setTimeout(resolve, FIND_READ_MS, 'slow'); if (timer.unref) timer.unref(); });
    const looking = (async () => {
      const real = await fs.promises.realpath(pinned);
      const stat = await fs.promises.stat(real);
      if (!stat.isDirectory()) return 'gone';
      return rootOf(real, scope) && reachable(real, scope) ? 'ok' : 'blocked';
    })().catch((error) => (error && (error.code === 'EACCES' || error.code === 'EPERM') ? 'blocked' : 'gone'));
    try { return await Promise.race([looking, late]); } finally { clearTimeout(timer); }
  }
  // A narrowed phone is told only of the pins it could open: one outside its roots (or in a dot folder, or one of the reader's own) is not named to it.
  async function folderPinsView(saved, extra = {}, scope = LAPTOP) {
    const mine = narrowed(scope) ? saved.pins.filter((pin) => phoneScope.allows(pin.path)) : saved.pins;
    const pins = await inChunks(mine, 10, async (pin) => ({ path: pin.path, name: path.basename(pin.path) || pin.path, shown: shownPath(pin.path), pinned: pin.pinned, state: await pinState(pin.path, scope) }));
    return { rev: saved.rev, pins, ...extra };
  }
  // One change: a folder is pinned only if the listing could show it (the check dir-list makes, the real path after links is what is kept); any pin can be removed, there or not.
  async function folderPinsChange(body, scope = LAPTOP) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new RequestError('Invalid request.');
    for (const key of Object.keys(body)) if (key !== 'op' && key !== 'path') throw new RequestError('Unknown field.');
    if (body.op === 'add') {
      const { real } = chosen({ path: body.path }, 'folder', scope);
      const { added, ...saved } = folderPins.change({ op: 'add', path: real });
      return folderPinsView(saved, added ? { added: { path: added.path } } : {}, scope);
    }
    // A phone removes only a pin it is told of: one it may not open is not its to unpin (nothing changes, and it is not told whether the pin exists).
    if (narrowed(scope) && body.op === 'remove' && !(typeof body.path === 'string' && phoneScope.allows(body.path))) return folderPinsView(folderPins.read(), {}, scope);
    const { removed, ...saved } = folderPins.change(body);
    return folderPinsView(saved, removed ? { removed: { path: removed.path } } : {}, scope);
  }

  const mdHeld = new Map();  // folder -> when a read in it did not answer
  // The first `limit` bytes of a file (all of it when it is shorter), read the way the markdown reader reads: a folder that does not answer (macOS waiting for a permission, a cloud file not
  // downloaded) is told, and is not asked again for a while.
  const stuckFolder = () => new RequestError('That folder is not answering (macOS may be waiting for a permission, or a cloud folder is not syncing). Try again in a few minutes.', 504, 'unresponsive');
  async function readHead(real, limit) {
    const folder = path.dirname(real);
    if (mdHeld.has(folder) && now() - mdHeld.get(folder) < MD_HOLD_MS) throw stuckFolder();
    mdHeld.delete(folder);
    let timer;
    const reading = (async () => {
      const handle = await fs.promises.open(real, 'r');
      try {
        const buffer = Buffer.alloc(limit);
        const { bytesRead } = await handle.read(buffer, 0, limit, 0);
        return buffer.subarray(0, bytesRead);
      } finally { await handle.close(); }
    })();
    const late = new Promise((resolve) => { timer = setTimeout(resolve, mdReadMs, null); if (timer.unref) timer.unref(); });
    let bytes;
    try { bytes = await Promise.race([reading, late]); } catch { throw new RequestError('That file is gone.', 404, 'gone'); } finally { clearTimeout(timer); }
    if (bytes === null) { mdHeld.set(folder, now()); reading.catch(() => {}); throw stuckFolder(); }
    return bytes;
  }

  // A file chosen in a folder: checked as the open routes check one (there, under the allowed folders), judged by doctypes.judge (md, html, image, code, text, or a note saying why it is not shown:
  // secret, binary, big), given the id the page's build would give the same path, and remembered, so html-open, image-open, md-open and text-open open it as they open a listed one. Every file
  // under the home or a temp folder can be chosen; what a note's file holds is never read for the answer (a secret file is not read at all).
  async function dirOpen(body, scope = LAPTOP) {
    const { real, stat } = chosen(body, 'file', scope);
    const verdict = await doctypes.judge({ real, home: homeReal(), shown: path.basename(body.path), denied: keptPaths(), size: stat.size }, (bytes) => readHead(real, bytes));
    const id = docId(real);
    browsed.delete(id);
    browsed.set(id, real);
    while (browsed.size > MAX_BROWSED) browsed.delete(browsed.keys().next().value);
    return { id, name: path.basename(real), path: real, dir: shownDir(real), size: stat.size, mtime: stat.mtimeMs / 1000, ...verdict };
  }

  // The text of a code or text file the person chose in a folder (dir-open registered its id), as it is on disk now and judged again now (the file may have changed since it was chosen): the whole
  // file, up to TEXT_MAX_BYTES, as { kind: code|text, lang, label, text, name, size, mtime }; or { kind: 'note', why, limit } with no text when it is not shown (secret: nothing is read; binary; big).
  // A Markdown, HTML or image file is not this route's: its own routes open it (404 not_text). Read only. On every listener.
  async function textOpen(body, scope = LAPTOP) {
    for (const key of Object.keys(body)) if (key !== 'id') throw new RequestError('Unknown field.');
    if (typeof body.id !== 'string' || !HTML_ID_RE.test(body.id)) throw new RequestError('Invalid file id.');
    const named = browsed.get(body.id);
    if (typeof named !== 'string' || !path.isAbsolute(named)) throw new RequestError('That file is not on the page. Sync to rebuild it.', 404, 'not_listed');
    let real;
    let stat;
    try { real = fs.realpathSync.native(named); stat = fs.statSync(real); } catch { throw new RequestError('That file is gone.', 404, 'gone'); }
    if (!stat.isFile()) throw new RequestError('That file is gone.', 404, 'gone');
    if (!reachable(real, scope)) throw new RequestError(outsideMessage('file', scope), 403, 'outside');
    const info = { name: path.basename(real), size: stat.size, mtime: stat.mtimeMs / 1000 };
    let bytes = Buffer.alloc(0);
    // A file over the limit is only sniffed (a note says it is big); any other is read whole, once, and the same bytes are judged and shown.
    const verdict = await doctypes.judge({ real, home: homeReal(), shown: named, denied: keptPaths(), size: stat.size }, async (head) => {
      bytes = await readHead(real, stat.size > TEXT_MAX_BYTES ? SNIFF_BYTES : TEXT_MAX_BYTES + 1);
      return bytes.subarray(0, head);
    });
    if (verdict.kind === 'note') return { ...info, ...verdict };
    if (verdict.kind !== 'code' && verdict.kind !== 'text') throw new RequestError('That is not a text file.', 404, 'not_text');
    if (bytes.length > TEXT_MAX_BYTES) return { ...info, size: bytes.length, kind: 'note', why: 'big', limit: TEXT_MAX_BYTES };   // grew past the limit since it was chosen
    return { ...info, size: bytes.length, ...verdict, text: bytes.toString('utf8') };
  }

  // What the page asks to open a markdown file it lists without its text (a file in a leader's task folder that no conversation named): the
  // text as it is on disk now, under the same checks as an HTML file or a picture. Read only; the listing is the build's, never the request's.
  async function docOpen(body, scope = LAPTOP) {
    const { real, stat } = listedFile(body, OPENABLE.md, scope);
    const folder = path.dirname(real);
    const stuck = new RequestError('That folder is not answering (macOS may be waiting for a permission, or a cloud folder is not syncing). Try again in a few minutes.', 504, 'unresponsive');
    if (mdHeld.has(folder) && now() - mdHeld.get(folder) < MD_HOLD_MS) throw stuck;
    mdHeld.delete(folder);
    let timer;
    const reading = fs.promises.readFile(real, 'utf8');
    const late = new Promise((resolve) => { timer = setTimeout(resolve, mdReadMs, null); if (timer.unref) timer.unref(); });
    let text;
    try { text = await Promise.race([reading, late]); } catch { throw new RequestError('That file is gone.', 404, 'gone'); } finally { clearTimeout(timer); }
    if (text === null) { mdHeld.set(folder, now()); reading.catch(() => {}); throw stuck; }
    return { text, name: path.basename(real), size: stat.size, mtime: stat.mtimeMs / 1000 };
  }

  // The file a view's address names, checked now: { ok: true, view, parts, type, entry, real?, stat? } (a view of another machine's file has no real or stat here) or { ok: false, status }.
  // A name is one path segment: no empty or dot segment, no encoded slash or backslash, and nothing hidden (a dot file or folder) other than the file itself.
  function lookupView(key, parts, scope) {
    pruneViews();
    const view = views.get(key);
    const valid = parts.length > 0 && parts.every((part) => part && part !== '.' && part !== '..' && !/[\\/\u0000]/.test(part));
    const entry = valid && parts.length === 1 && parts[0] === view?.entry;
    const type = valid && ASSET_TYPES[path.extname(parts[parts.length - 1]).toLowerCase()];
    if (!view || !valid || !type || (!entry && (view.only || parts.some((part) => part.startsWith('.')) || (view.flat && parts.length > 1)))) return { ok: false, status: 404 };
    if (view.remote) return { ok: true, view, parts, type, entry };
    let real;
    let stat;
    try { real = fs.realpathSync.native(path.join(view.dir, ...parts)); stat = fs.statSync(real); } catch { return { ok: false, status: 404 }; }
    if (!stat.isFile() || !within(real, view.dir) || !reachable(real, scope)) return { ok: false, status: 404 };   // the phone loads only what it may open itself, whoever was given the address
    if (doctypes.secretPath(real, homeReal(), '', keptPaths())) return { ok: false, status: 404 };   // a page may not load a file that may hold secrets (a key or a .env beside it)
    if (stat.size > (view.only ? MAX_IMAGE_BYTES : HTML_PAGE_RE.test(real) ? MAX_HTML_BYTES : MAX_ASSET_BYTES)) return { ok: false, status: 413 };
    return { ok: true, view, parts, type, entry, real, stat };
  }

  // A file of a view of another machine (html-open, image-open answered through a link, remoteView below): its bytes come through the link, and everything that decides how a browser treats
  // them is this node's: the type is the name's own extension (ASSET_TYPES), the policy the frame's and the size the limits of this node. Nothing the far node says about them is used.
  function serveRemoteView(res, view, parts, type, headers, text) {
    peers.view(view.remote.machine, view.remote.key, parts).then((bytes) => {
      if (bytes.length > (view.only ? MAX_IMAGE_BYTES : type.startsWith('text/html') ? MAX_HTML_BYTES : MAX_ASSET_BYTES)) { text(413, 'Too big'); return; }
      const body = type.startsWith('text/html') && FRAME_TAIL.length ? Buffer.concat([bytes, FRAME_TAIL]) : bytes;
      res.writeHead(200, { ...headers, 'Content-Length': body.length });
      res.end(body);
    }, (error) => { if (error instanceof PeerError && (error.code === 'down' || error.code === 'needs_update')) text(503, error.message); else text(404, 'Not found'); });
  }

  // The file named by the address, as it is on disk now.
  function serveView(req, res) {
    const text = (status, message) => { res.writeHead(status, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }); res.end(message); };
    const verdict = guardFor(req).check(req, { requireToken: false, crossSite: true });
    if (!verdict.ok) { refused(req, res, verdict, () => text(verdict.status, verdict.message)); return; }
    if (req.method !== 'GET') { text(405, 'GET only'); return; }
    const [key, ...segments] = new URL(req.url, 'http://localhost').pathname.slice(HTML_ROUTE.length).split('/');
    let parts;
    try { parts = segments.map(decodeURIComponent); } catch { parts = []; }
    const found = lookupView(key, parts, scopeOf(req));
    if (!found.ok) { text(found.status, found.status === 413 ? 'Too big' : 'Not found'); return; }
    const { view, real, stat, type } = found;
    view.expires = now() + VIEW_IDLE_MS;
    const headers = {
      'Content-Type': type, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy': type.startsWith('text/html') ? VIEW_CSP : ASSET_CSP, 'X-Frame-Options': 'SAMEORIGIN',
    };
    // A view of another machine's file is read with the far node's scope at the time it was opened: the phone gets only the ones it opened.
    if (view.remote) { if (guards.has(req) && !view.phone) { text(404, 'Not found'); return; } serveRemoteView(res, view, parts, type, headers, text); return; }
    if (type.startsWith('text/html') && FRAME_TAIL.length) {
      // A page is read whole (8 MB at most) so that the answer's length is exact even if the agent saves the file while it is read, and the reader's script follows it.
      fs.readFile(real, (error, bytes) => {
        if (error || bytes.length > MAX_HTML_BYTES) { text(error ? 404 : 413, error ? 'Not found' : 'Too big'); return; }
        const body = Buffer.concat([bytes, FRAME_TAIL]);
        res.writeHead(200, { ...headers, 'Content-Length': body.length });
        res.end(body);
      });
      return;
    }
    const stream = fs.createReadStream(real);
    stream.on('error', () => { if (!res.headersSent) text(404, 'Not found'); else res.end(); });
    // A browser that leaves mid-answer (a tab closed on a large file) must not leave the file open behind a paused read.
    res.on('close', () => stream.destroy());
    stream.on('open', () => {
      res.writeHead(200, { ...headers, 'Content-Length': stat.size });
      stream.pipe(res);
    });
  }

  // ------------------------------------------------------------------- other machines (slice S3: send and files; README "Send and files across machines")
  // A request about another machine's session, file or pane names that machine: a path request in `machine`, a file request in the id's own prefix ("<machine>.<id>", peers.js qualify), a Send
  // in `machine` beside the session. This node asks that machine's node, through its link, to do it with its own sessions and files, and rebuilds the answer (peershape.js) before the page sees it.
  // Nothing falls back to this machine: an id or a path that names another machine is never read here, and a machine that does not answer is told as such, never answered for.
  const MACHINE_ID_RE = /^[a-z][a-z0-9-]{0,15}$/;
  const QUALIFIED_ID_RE = /^([a-z][a-z0-9-]{0,15})\.([0-9a-f]{10})$/;
  const ownMachineId = () => (peers && peers.enabled ? peers.machine.id : peerLaneOption && peerLaneOption.machine ? peerLaneOption.machine.id : null);
  function machineOf(value) {
    if (value === undefined || value === null) return null;
    if (typeof value !== 'string' || !MACHINE_ID_RE.test(value)) throw new RequestError('Invalid machine.');
    if (value === ownMachineId()) return null;
    if (!peers || !peers.enabled || !peers.link(value)) throw new RequestError('No such machine.', 404, 'unknown_machine');
    return value;
  }
  // The machine a request body names (the field is taken out of it), or null for this node's own.
  function takeMachine(body) { const machineId = machineOf(body.machine); delete body.machine; return machineId; }
  // A file id: "<machine>.<ten hex>" is a file of that machine (null machine when it is this node's own), ten hex alone is this node's.
  function splitId(id) {
    const found = typeof id === 'string' ? QUALIFIED_ID_RE.exec(id) : null;
    return found ? { machine: machineOf(found[1]), id: found[2] } : { machine: null, id };
  }
  const labelOf = (machineId) => { const link = peers && peers.link(machineId); return link ? link.spec.label : machineId; };
  // What a failure of the link or of the far node is, as the page is told it. `sendLike`: the action changes something over there (a Send, a permission answer), so a failure after the request
  // was written is "not confirmed" and not a plain failure; `maybe` says what may have happened.
  function peerFailure(machineId, error, { sendLike = false, maybe = 'It may have been sent.' } = {}) {
    if (!(error instanceof PeerError)) return error;
    const name = labelOf(machineId);
    if (error.refused) return new RequestError(error.message, error.status, error.code);
    if (error.sent && sendLike) return new RequestError(`Not confirmed: ${name} did not answer. ${maybe}`, 504, 'peer_unconfirmed');
    if (error.code === 'down') return new RequestError(`${name} is not reachable${sendLike ? ', so nothing was sent. Nothing is queued for a machine that is down' : ''}.`, 503, 'peer_down');
    return new RequestError(error.message, error.status >= 400 ? error.status : 502, 'peer_' + error.code);
  }
  // A phone's file operation is asked for by its own name (peershape.js), which the far node runs under its phone scope. A node that does not know the name is an older copy: it is refused,
  // and nothing wider is ever asked in its place.
  const farOp = (scope, op) => (scope.phone ? 'phone-' + op : op);
  async function toMachine(machineId, op, body, options = {}) {
    try { return await peers.act(machineId, op, body); } catch (error) {
      if (op.startsWith('phone-') && error instanceof PeerError && error.refused && error.status === 404 && error.message === peerLaneLib.UNKNOWN_OP) {
        throw new RequestError(`${labelOf(machineId)}'s copy of the node is older than this one and cannot show its files on the phone: copy it again (setup/node/deploy.sh).`, 502, 'peer_old_node');
      }
      throw peerFailure(machineId, error, options);
    }
  }
  // Another machine's marks and files go only to a caller that says it reads their `machine`: the page does, the native reader does not, and would open a path of theirs here.
  const knowsMachines = (req) => req.headers['x-transcript-reader-machines'] !== undefined;
  // A client that can show a question or a plan says so. One that does not (the Mac app's reader, an older page) is given the permission prompts alone.
  const knowsDialogs = (req) => req.headers['x-transcript-reader-dialogs'] !== undefined;
  const isDialog = (ask) => permissionsLib.kindOf(ask.tool) !== 'permission';
  // Where the linked machines' Herdrs are, for the page's Follow Herdr, beside this machine's own `focus`. Nothing for a client that does not know machines.
  const machineFocus = (req) => (peers && peers.enabled && knowsMachines(req) ? { machineFocus: peers.focus() } : {});

  // What this node keeps of the other machines' pins, stars, pinned folders, hidden messages, permission asks and open asks, read through the link when that machine says (its list's `kept` revisions, or any
  // change) that it changed, so a page's poll costs no call across the link ("watched, not polled"). A machine that goes down keeps what it last said, greyed by the page.
  const peerKept = new Map();
  const peerKeptOf = (machineId) => { let have = peerKept.get(machineId); if (!have) { have = {}; peerKept.set(machineId, have); } return have; };
  const PEER_KEPT = [['pins', 'pins', 'pins'], ['stars', 'stars', 'stars'], ['folder-pins', 'folderpins', 'pins'], ['hidden', 'hidden', 'hidden'], ['permissions', 'permissions', 'asks']];
  const keptRefreshing = new Map();
  const keptAgain = new Map();
  // A far ask's input is cut to what a page can draw (peershape.js), while the far node's digest is of the whole of it: one whose shown input is not that input is marked, and is not allowed from here.
  const wholeAsk = (ask) => (permissionsLib.digestOf(ask.tool, ask.input) === ask.digest ? ask : { ...ask, partial: true });
  // A machine's asks: its permission prompts, and from a node that has them its questions and plans, which come by a reading of their own so that an
  // older node or page is never handed one.
  const knowsFarDialogs = (link) => Boolean(link && link.state.remote && Array.isArray(link.state.remote.caps) && link.state.remote.caps.includes('dialogs'));
  async function readFarAsks(machineId, link) {
    const prompts = await peers.read(machineId, 'permissions');
    if (!knowsFarDialogs(link)) return prompts;
    const dialogs = await peers.read(machineId, 'dialogs');
    return { rev: prompts.rev, asks: [...prompts.asks, ...dialogs.asks] };
  }
  function refreshPeerKept(machineId, { force = [] } = {}) {
    if (!peers || !peers.enabled) return Promise.resolve();
    keptAgain.set(machineId, [...(keptAgain.get(machineId) || []), ...force]);
    if (keptRefreshing.has(machineId)) return keptRefreshing.get(machineId);
    const flight = (async () => {
      do {
        const forced = keptAgain.get(machineId);
        keptAgain.delete(machineId);
        const link = peers.link(machineId);
        if (!link || link.state.status !== 'up' || !link.state.kept) break;
        const have = peerKeptOf(machineId), want = link.state.kept;
        const jobs = [];
        for (const [name, key, field] of PEER_KEPT) {
          if (want[key] === null || want[key] === undefined) { delete have[key]; if (key === 'folderpins') delete have.phonepins; continue; }
          if (have[key] && have[key].rev === want[key] && !forced.includes(key)) continue;
          const reading = key === 'permissions' ? readFarAsks(machineId, link) : peers.read(machineId, name);
          jobs.push(reading.then((value) => { have[key] = { rev: value.rev, items: key === 'permissions' ? value[field].map(wholeAsk) : value[field], at: now() }; }, () => { /* the last it said stands */ }));
        }
        // The pinned folders as a phone may see them, asked of the far node under its phone scope and kept apart from the laptop's list. Only a node with a phone listener asks. Read
        // again after the far node restarted: its phone folders may be fewer, and its pins' revision the same.
        const started = link.state.remote && link.state.remote.started;
        if (tailnet && want.folderpins !== null && want.folderpins !== undefined && (!have.phonepins || have.phonepins.rev !== want.folderpins || have.phonepins.started !== started || forced.includes('folderpins'))) {
          jobs.push(peers.read(machineId, 'phone-folder-pins').then((value) => { have.phonepins = { rev: value.rev, items: value.pins, started, at: now() }; }, () => { /* as above; an older node has none to give */ }));
        }
        jobs.push(peers.read(machineId, 'asks').then((value) => { have.asks = { items: value.asks, at: now() }; }, () => { /* as above */ }));
        await Promise.all(jobs);
      } while (keptAgain.has(machineId));
    })().catch(() => {}).finally(() => { keptRefreshing.delete(machineId); notePeerAsks(); for (const done of [...askWaiters]) done(); });
    keptRefreshing.set(machineId, flight);
    return flight;
  }
  const peerRev = (key) => { let total = 0; for (const have of peerKept.values()) if (have[key]) total += have[key].rev; return total; };
  // The ids of this node's own conversations: what its build lists (read again when it is rewritten) and its reading list.
  let builtIds = { at: null, ids: [] };
  function ownSessionIds() {
    const file = path.join(outDir, 'live', 'index.json');
    let at = null;
    try { at = fs.statSync(file).mtimeMs; } catch { /* not built yet */ }
    if (at !== builtIds.at) {
      let ids = [];
      try { ids = JSON.parse(fs.readFileSync(file, 'utf8')).conversations.flatMap((c) => [c.id, ...(Array.isArray(c.ids) ? c.ids : [])]); } catch { /* the reading list stands */ }
      builtIds = { at, ids };
    }
    return new Set([...builtIds.ids, ...listed()]);
  }
  // What another machine keeps about a session (a star, a pin, a hidden message, an ask) counts only for a session this node's page lists from that machine: never one of this node's own, whatever that machine says.
  function keptFar(key, field) {
    const out = [];
    if (!peerKept.size) return out;   // a node with no links reads nothing more than it did
    const listedFrom = peers.listedFrom(ownSessionIds());
    for (const [machineId, have] of peerKept) if (have[key]) for (const item of have[key].items) if (listedFrom.get(machineId)?.has(item[field])) out.push({ ...item, machine: machineId });
    return out;
  }
  // One list of a kept kind, with `far` the other machines' items in it too, each tagged with its machine. The rev is then the sum of the revisions, so a change of any of them is a change of the whole.
  const keptLists = { pins, stars, hidden };
  function mergedKept(kind, far) {
    const own = keptLists[kind].read();
    return far ? { ...own, rev: own.rev + peerRev(kind), [kind]: own[kind].concat(keptFar(kind, 'conv')) } : own;
  }
  async function changeKept(req, kind, local) {
    const body = await readJsonBody(req);
    const machineId = takeMachine(body);
    if (machineId) {
      const answer = await toMachine(machineId, kind, body);
      peerKeptOf(machineId)[kind] = { rev: answer.rev, items: answer[kind], at: now() };
      return mergedKept(kind, true);
    }
    local(body);
    return mergedKept(kind, knowsMachines(req));
  }
  // A phone is told of another machine's pinned folders only as that machine's own phone scope gives them (phonepins).
  function mergedFolderPins(req, own, { far = knowsMachines(req) } = {}) {
    if (!far) return own;
    const key = guards.has(req) ? 'phonepins' : 'folderpins';
    const pinsList = own.pins.slice();
    for (const [machineId, have] of peerKept) if (have[key]) for (const item of have[key].items) pinsList.push({ ...item, machine: machineId });
    return { ...own, rev: own.rev + peerRev(key), pins: pinsList };
  }
  // The permission asks of this node and of the machines that have them on, one list; each ask of another machine carries `machine`, and is answered through that machine's link.
  // Also while a machine that stopped answering still has asks this node listed: they stay on the page, greyed, and do not just vanish.
  const permissionsVisible = () => permissions.enabled || Boolean(peers && peers.enabled && (peers.permissionsOn() || [...peerKept.values()].some((have) => have.permissions && have.permissions.items.length)));
  function mergedPermissions(session, { dialogs = false } = {}) {
    const own = permissions.enabled ? permissions.list(session, { touch: true, kind: dialogs ? null : 'permission' }) : { rev: 0, enabled: false, asks: [] };
    const asks = own.asks.concat(keptFar('permissions', 'session').filter((ask) => (typeof session !== 'string' || ask.session === session) && (dialogs || !isDialog(ask))));
    return { ...own, enabled: true, rev: own.rev + peerRev('permissions'), asks };
  }
  function openPermissions({ dialogs = true } = {}) {
    const open = permissions.enabled ? permissions.open({ dialogs }) : {};
    // An ask of a machine that does not answer now cannot be answered from here, so it is not counted as needing anyone.
    const up = new Set(peers && peers.enabled ? peers.machines().filter((m) => m.status === 'up').map((m) => m.id) : []);
    for (const ask of keptFar('permissions', 'session')) if (ask.state === 'open' && up.has(ask.machine) && (dialogs || !isDialog(ask))) open[ask.session] = (open[ask.session] || 0) + 1;
    return open;
  }
  // A page that looks at the asks tells the far node a page is looking (it takes an ask only then): the reading is repeated while pages keep asking, at least every PEER_LOOK_MS.
  const PEER_LOOK_MS = 8000;
  // Never awaited by an answer: a machine that stops answering readings must not hold up this node's own list. What a reading changes reaches a waiting page (waitForAsks) or its next one.
  function touchPeerPermissions() {
    if (!peers || !peers.enabled) return;
    for (const link of peers.links()) {
      const have = peerKept.get(link.id);
      if (!have || !have.permissions || now() - Math.max(have.permissions.at, have.lookedAt || 0) <= PEER_LOOK_MS) continue;
      have.lookedAt = now();
      refreshPeerKept(link.id, { force: ['permissions'] });
    }
  }
  // A page's long wait for the asks: until the revision it holds (this node's plus the other machines') is another, the time is up, or the page goes. The wait goes in slices, and each
  // reads the machines that are due, so a far node keeps knowing a page is looking.
  const askWaiters = new Set();
  const askSum = () => (permissions.enabled ? permissions.rev() : 0) + peerRev('permissions');
  async function waitForAsks(have, ms, gone) {
    const until = Date.now() + ms;
    let left = ms, closed = false;
    gone.then(() => { closed = true; });
    while (!closed && left > 0 && askSum() === have) {
      touchPeerPermissions();
      let done, timer;
      const far = new Promise((resolve) => { done = () => resolve(); askWaiters.add(done); timer = setTimeout(done, Math.min(left, PEER_LOOK_MS)); if (timer.unref) timer.unref(); });
      const own = permissions.enabled ? [permissions.wait(have - peerRev('permissions'), Math.min(left, PEER_LOOK_MS))] : [];
      await Promise.race([far, gone, ...own]);
      clearTimeout(timer); askWaiters.delete(done);
      left = until - Date.now();
    }
  }

  // The asks of the other machines, for a client: the route (peer-asks), and a file beside the page's own for a client that holds no page and no token (peerasks.js says why they are not the store's).
  const peerAsksMarks = peerAsksLib.create({ file: path.join(outDir, 'peer-asks-marks.json'), now });
  function peerAsksFeed() {
    const machines = [], asks = [];
    if (peers && peers.enabled) {
      for (const m of peers.machines()) {
        machines.push({ id: m.id, label: m.label, status: m.status, since: m.since || null });
        const have = peerKept.get(m.id);
        if (m.status === 'up' && have && have.asks) for (const ask of have.asks.items) asks.push({ machine: m.id, ...ask });
      }
    }
    return peerAsksLib.feed({ machines, asks, marks: peerAsksMarks.marks(), now });
  }
  let asksWritten = '', asksWrittenAt = 0, asksTimer = null;
  function writePeerAsks({ beat = false } = {}) {
    if (!peers || !peers.enabled) return;
    const feed = peerAsksFeed();
    const { generated_at: _generated, heartbeat_at: _beat, ...content } = feed;
    const text = JSON.stringify(content);
    // Rewritten when it changed, and on every beat (10 s, while a machine is up): a client takes a file older than that for a node that stopped.
    if (!beat && text === asksWritten && now() - asksWrittenAt < 10000) return;
    try { peerAsksLib.writePrivate(path.join(outDir, 'peer-asks.json'), JSON.stringify(feed)); asksWritten = text; asksWrittenAt = now(); } catch { /* the route still answers */ }
  }
  function notePeerAsks() { if (asksTimer) return; asksTimer = setTimeout(() => { asksTimer = null; writePeerAsks(); }, 300); if (asksTimer.unref) asksTimer.unref(); }
  const asksBeat = peers && peers.enabled ? setInterval(() => { if (peers.machines().some((m) => m.status === 'up')) writePeerAsks({ beat: true }); }, 10000) : null;
  if (asksBeat && asksBeat.unref) asksBeat.unref();

  // A Send for another machine: the page's own session list says whose it is, the far node's ledger (sendledger.js) says whether it was already typed.
  async function sendToMachine(machineId, body) {
    for (const key of Object.keys(body)) if (!['session_id', 'text', 'images', 'send_id'].includes(key)) throw new RequestError('Unknown field.');
    if (typeof body.send_id !== 'string' || !sendLedgerLib.ID_RE.test(body.send_id)) throw new RequestError('A message for another machine needs a send id.', 400, 'bad_send_id');
    if (typeof body.session_id !== 'string' || !SESSION_ID_RE.test(body.session_id)) throw new RequestError('Invalid session id.');
    if (!peers.has(machineId, body.session_id)) throw new RequestError(`That session is not on the reading list of ${labelOf(machineId)}.`, 409, 'not_listed');
    return { ...(await toMachine(machineId, 'send', body, { sendLike: true })), machine: machineId };
  }
  // Reopen or close on another machine, by that machine's node. Its list is read again before the answer, so the page finds the change in the build it asks for next.
  async function changeListOn(machineId, command, body) {
    for (const key of Object.keys(body)) if (key !== 'session_id') throw new RequestError('Unknown field.');
    if (typeof body.session_id !== 'string' || !SESSION_ID_RE.test(body.session_id)) throw new RequestError('Invalid session id.');
    await toMachine(machineId, command, { session_id: body.session_id }, { sendLike: true, maybe: 'It may have been done.' });
    try { await peers.relist(machineId); } catch { /* the link's next list carries it */ }
    return { stamp: readerStamp(), machine: machineId };
  }
  // What a view of another machine's file is here: this node's own key and address (the page never sees the far node's), the far key kept beside it.
  const FAR_VIEW_URL_RE = /^\/api\/transcript-reader\/html\/([A-Za-z0-9_-]{8,80})\/([^/?#]{1,765})$/;
  function remoteView(machineId, kind, info, scope) {
    const found = FAR_VIEW_URL_RE.exec(info.url);
    let entry = null;
    try { entry = found ? decodeURIComponent(found[2]) : null; } catch { entry = null; }
    if (!entry || /[\\/\u0000]/.test(entry)) throw new RequestError(`${labelOf(machineId)} gave a view this machine cannot show.`, 502, 'peer_bad_answer');
    const key = crypto.randomBytes(16).toString('base64url');
    views.set(key, { remote: { machine: machineId, key: found[1] }, entry, flat: false, only: kind === 'image', phone: scope.phone, expires: now() + VIEW_IDLE_MS });
    pruneViews();
    return { url: HTML_ROUTE + key + '/' + found[2], name: info.name, size: info.size, mtime: info.mtime };
  }

  // The page's "All conversations" asked of the other machines: each searches its own (peerfind.js) and sends where the words are, never a conversation. As for what a machine keeps (keptFar),
  // a match counts only for a session this node's page lists from that machine. A machine that cannot answer is named with why, so the page can say what was not searched.
  async function findOnMachines(body) {
    for (const key of Object.keys(body)) if (!['q', 'who', 'asker'].includes(key)) throw new RequestError('Unknown field.');
    if (typeof body.q !== 'string' || !body.q.trim() || body.q.length > 200) throw new RequestError('Invalid search.');
    if (body.who !== undefined && typeof body.who !== 'string') throw new RequestError('Invalid filter.');
    const listedFrom = peers.listedFrom(ownSessionIds());
    return Promise.all(peers.machines().map(async ({ id, label }) => {
      try {
        const found = await peers.act(id, 'find', { q: body.q, who: body.who || 'any', asker: body.asker || '' });
        const mine = listedFrom.get(id) || new Set();
        return { id, label, status: 'ok', searched: found.searched || 0, total: found.total || 0, partial: Boolean(found.partial), more: Boolean(found.more), hits: found.hits.filter((hit) => mine.has(hit.conv)) };
      } catch (error) {
        const status = error.code === 'down' ? 'down' : error.code === 'old_node' || error.code === 'needs_update' ? 'old' : 'failed';
        return { id, label, status, hits: [] };
      }
    }));
  }

  // What this node does for another machine's node (peerlane.js do/<op>, read/<name>, view/<key>/...): what the page's own routes do, as the owner. A Send goes through the ledger.
  async function sendForPeer(body) {
    for (const key of Object.keys(body)) if (!['session_id', 'text', 'images', 'send_id'].includes(key)) throw new RequestError('Unknown field.');
    const { send_id: sendId, ...message } = body;
    const answer = await sendLedger.run(sendId, sendLedgerLib.fingerprint([message.session_id, message.text, message.images || []]), async () => {
      // `confirm`: the far pane's screen and session log are read as for a Send of this node's own page, and the answer says what they showed (`delivery`).
      try { return await sendPrompt(message, { confirm: true }); } catch (error) { if (error && !error.typed) error.typed = error instanceof RequestError ? 'no' : 'maybe'; throw error; }
    });
    // A retry of a message with photos is told the text as it was typed, as the first answer was: the page finds it in the log by that. The ledger keeps no words; the retry carries the same ones.
    if (!answer.already || !Array.isArray(message.images) || !message.images.length) return answer;
    let dir;
    try { dir = fs.realpathSync(path.join(outDir, UPLOADS)); } catch { return answer; }   // the photos are gone: the answer stands without it
    const files = message.images.map((id) => path.join(dir, id));
    return { ...answer, text: withPhotos(typedWords(message, files), files) };
  }
  // The tool output of one of this node's own conversations, for a step another machine's page opens: what the page's `steps` route sends, for a session on the list this node gives that
  // machine (peerlane.js opens no other).
  async function stepsForPeer(body) {
    for (const key of Object.keys(body)) if (key !== 'conv') throw new RequestError('Unknown field.');
    const { conv } = body;
    let listedHere = false;
    try { listedHere = JSON.parse(fs.readFileSync(path.join(outDir, 'live', 'index.json'), 'utf8')).conversations.some((c) => c && c.id === conv); } catch { /* not built yet */ }
    if (typeof conv !== 'string' || !SESSION_ID_RE.test(conv) || !listedHere) throw new RequestError('No such session.', 404, 'not_found');
    return { outputs: readSteps(conv) };
  }
  async function peerViewBytes(key, parts) {
    const found = lookupView(key, parts, views.get(key)?.phone ? PHONE : LAPTOP);   // what a phone on the other machine opened stays under the phone scope
    if (!found.ok) return { status: found.status };
    if (found.view.remote) return { status: 404 };   // a view of a file this node reads through a link of its own is not served on to a third machine
    found.view.expires = now() + VIEW_IDLE_MS;
    try { return { status: 200, bytes: await fs.promises.readFile(found.real) }; } catch { return { status: 404 }; }
  }
  const sendLedger = sendLedgerLib.create({ file: path.join(outDir, 'send-ids.json'), now });
  // The file and folder operations of the lane, under the scope of whoever asks on the other machine: its laptop page (the plain names), or a phone on it ("phone-"), which gets this node's own phone scope.
  const peerFileActions = (prefix, scope) => ({
    [prefix + 'dir-list']: { limit: 4096, run: (body) => dirList(body, scope) },
    [prefix + 'dir-open']: { limit: 4096, run: (body) => dirOpen(body, scope) },
    [prefix + 'dir-find']: { limit: 4096, run: (body) => dirFind(body, () => false, scope) },
    [prefix + 'text-open']: { limit: 1024, run: (body) => textOpen(body, scope) },
    [prefix + 'md-open']: { limit: 1024, run: (body) => docOpen(body, scope) },
    [prefix + 'html-open']: { limit: 1024, run: (body) => fileOpen(body, 'html', scope) },
    [prefix + 'image-open']: { limit: 1024, run: (body) => fileOpen(body, 'image', scope) },
    [prefix + 'folder-pins']: { limit: 4096, run: (body) => folderPinsChange(body, scope) },
  });
  const peerFind = peerFindLib.create({ outDir });
  const peerLane = peerLaneOption && peerLaneOption.machine && peerLaneOption.machine.id ? peerLaneLib.create({
    machine: peerLaneOption.machine, commit: peerLaneOption.commit || null, outDir, state: () => { linkReadAt = now(); return state(false, true); }, caps: peerShapeLib.CAPS.slice(),
    kept: () => ({ pins: pins.read().rev, stars: stars.read().rev, folderpins: folderPins.read().rev, hidden: hidden.read().rev, permissions: permissions.enabled ? permissions.rev() : null }),
    actions: {
      send: { limit: 24 * 1024, run: sendForPeer },
      upload: { limit: MAX_UPLOAD_BODY_BYTES, run: (body) => uploadPhoto(body) },
      ...peerFileActions('', LAPTOP),
      ...peerFileActions('phone-', PHONE),
      steps: { limit: 1024, run: stepsForPeer },
      pins: { limit: 4096, run: (body) => pins.change(body) },
      stars: { limit: 4096, run: (body) => stars.change(body) },
      hidden: { limit: 4096, run: (body) => hidden.change(body) },
      find: { limit: 1024, run: (body) => peerFind.search(body) },
      reopen: { limit: 1024, run: (body) => changeListForPeer('reopen', body) },
      close: { limit: 1024, run: (body) => changeListForPeer('close', body) },
      'permission-answer': { limit: MAX_ANSWER_BODY_BYTES, run: async (body) => {
        for (const key of Object.keys(body)) if (![...ANSWER_KEYS, 'by'].includes(key)) throw new RequestError('Unknown field.');
        const { by, ...given } = body;
        return { ask: await permissions.answer(given, { by: by === 'phone' ? 'phone' : 'computer' }) };
      } },
    },
    reads: {
      asks: () => openAsks(),
      permissions: async () => (permissions.enabled ? permissions.list(null, { touch: true, kind: 'permission' }) : { rev: 0, enabled: false, asks: [] }),
      dialogs: async () => (permissions.enabled ? permissions.list(null, { touch: true, kind: 'dialog' }) : { rev: 0, enabled: false, asks: [] }),
      pins: async () => pins.read(),
      stars: async () => stars.read(),
      'folder-pins': () => folderPinsView(folderPins.read(), {}, LAPTOP),
      'phone-folder-pins': () => folderPinsView(folderPins.read(), {}, PHONE),
      hidden: async () => hidden.read(),
    },
    view: peerViewBytes,
    ...(peerLaneOption.pollMs ? { pollMs: peerLaneOption.pollMs } : {}), ...(peerLaneOption.pingMs ? { pingMs: peerLaneOption.pingMs } : {}),
  }) : null;

  // ------------------------------------------------------------------- routes

  function servePage(req, res, name) {
    const text = (status, message) => { res.writeHead(status, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }); res.end(message); };
    const verdict = guardFor(req).check(req, { requireToken: false });
    if (!verdict.ok) { refused(req, res, verdict, () => text(verdict.status, verdict.message)); return; }
    if (req.method !== 'GET') { text(405, 'GET only'); return; }
    // Only a browser tab opening the page gets it (and so the token), never a script's
    // fetch, a frame or an embed. Like the guard, a request without Fetch-Metadata
    // (curl, an old browser) is let through.
    const mode = req.headers['sec-fetch-mode'];
    const dest = req.headers['sec-fetch-dest'];
    if ((mode !== undefined && mode !== 'navigate') || (dest !== undefined && dest !== 'document')) {
      // One exception, for the offline copy: its page keeps the shell pages in a cache for the service worker, and asks for them
      // with the token it holds. Whoever holds the token already has what the page would tell it, so nothing more is given away.
      const own = SHELL_PAGES.has(name) && guardFor(req).check(req, { quiet: true }).ok;
      if (!own) { text(403, 'Open this page in its own browser tab.'); return; }
    }
    if (!PAGES.has(name)) { text(404, 'Not found'); return; }
    // The embedded page's address, with the alias on: the lite page answers there. The Location has no fragment, so the browser keeps the address's own
    // (#s=<session>&m=<turn>), and the query goes along (the lite page reads ?conn and ?watch). The same answer the phone's listener gives (tailnet.js).
    if (name === 'prototype.html' && liveAlias) {
      let search = '';
      try { search = new URL(req.url, 'http://localhost').search; } catch { /* no query */ }
      res.writeHead(302, { Location: LIVE_PAGE + search, 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer', [COPY_HEADER]: copy });
      res.end();
      return;
    }
    fs.readFile(path.join(outDir, name), 'utf8', (error, html) => {
      if (error) { text(404, 'Not built yet: run python3 setup/transcript-reader/' + (name.startsWith('hosted/') ? 'sync.py --build-only' : name.startsWith('bucket/') ? 'sync.py --seal' : 'reader.py')); return; }
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
        'Content-Security-Policy': pagePolicy(html), 'X-Frame-Options': 'DENY', 'Cross-Origin-Opener-Policy': 'same-origin',
        [COPY_HEADER]: copy,
      });
      const phone = name === 'live/index.html' && /^tailnet/.test(listeners.get(req) || '');
      res.end(html.replace(TOKEN_META, () => TOKEN_META.replace(TOKEN_SLOT, guard.token)).replace(TURNS_META, () => (phone ? TURNS_META.replace('content=""', `content="${PHONE_TURNS}"`) : TURNS_META)).replace(NODE_META, () => (sharedNode ? NODE_META.replace('content=""', 'content="1"') : NODE_META)));
      // The build this page holds is what its first update is measured from.
      if (name === 'prototype.html') setImmediate(() => deltas.note(html));
    });
  }

  function serveBoardPage(req, res) {
    const text = (status, message) => { res.writeHead(status, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }); res.end(message); };
    const verdict = guardFor(req).check(req, { requireToken: false });
    if (!verdict.ok) { refused(req, res, verdict, () => text(verdict.status, verdict.message)); return; }
    if (req.method !== 'GET') { text(405, 'GET only'); return; }
    // Only a browser tab opening the page gets the token, as for every page of the reader.
    const mode = req.headers['sec-fetch-mode'];
    const dest = req.headers['sec-fetch-dest'];
    if ((mode !== undefined && mode !== 'navigate') || (dest !== undefined && dest !== 'document')) { text(403, 'Open this page in its own browser tab.'); return; }
    let html;
    try { html = board.page(); } catch { text(404, 'The Tasks page is not in this copy.'); return; }
    res.writeHead(200, {
      'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy': "frame-ancestors 'none'", 'X-Frame-Options': 'DENY', 'Cross-Origin-Opener-Policy': 'same-origin', [COPY_HEADER]: copy,
    });
    res.end(html.replace(TOKEN_META, () => TOKEN_META.replace(TOKEN_SLOT, guard.token)));
  }

  // The windowed lite page (storeapi/page.js), served like any page: only to a browser tab opening it, with the per-start token written in.
  const storeApiPage = () => require('./storeapi/page').build(root);
  function serveWindowedPage(req, res) {
    const text = (status, message) => { res.writeHead(status, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }); res.end(message); };
    const verdict = guardFor(req).check(req, { requireToken: false });
    if (!verdict.ok) { text(verdict.status, verdict.message); return; }
    if (req.method !== 'GET') { text(405, 'GET only'); return; }
    const mode = req.headers['sec-fetch-mode'];
    const dest = req.headers['sec-fetch-dest'];
    if ((mode !== undefined && mode !== 'navigate') || (dest !== undefined && dest !== 'document')) { text(403, 'Open this page in its own browser tab.'); return; }
    let html;
    try { html = storeApi.pageHtml(); } catch { html = null; }
    if (!html) { text(404, 'Not found'); return; }
    res.writeHead(200, {
      'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
      'Content-Security-Policy': "frame-ancestors 'none'", 'X-Frame-Options': 'DENY', 'Cross-Origin-Opener-Policy': 'same-origin', [COPY_HEADER]: copy,
    });
    res.end(html.replace(TOKEN_META, () => TOKEN_META.replace(TOKEN_SLOT, guard.token)));
  }

  // The service worker, manifest and icons beside a copy's shell pages: not secret, but behind the same Host, Origin and (on the tailnet) sign-in checks.
  function serveStatic(req, res, folder, name) {
    const verdict = guardFor(req).check(req, { requireToken: false });
    if (!verdict.ok) { refused(req, res, verdict, () => fail(res, verdict.status, 'refused', verdict.message)); return; }
    if (req.method !== 'GET') { fail(res, 405, 'not_allowed', 'GET only.'); return; }
    fs.readFile(path.join(outDir, folder, name), (error, body) => {
      if (error) { fail(res, 404, 'not_built', 'Not built yet.'); return; }
      res.writeHead(200, { 'Content-Type': STATIC_TYPES[name], 'Cache-Control': 'no-cache', 'X-Content-Type-Options': 'nosniff' });
      res.end(body);
    });
  }

  // An object a hosted shell loads (plain under out/hosted/, sealed under out/bucket/). Like the API
  // it needs the token, which only the shell opened in a tab holds, so another page on this origin
  // cannot read the transcripts here either.
  function serveObject(req, res, folder, name) {
    const verdict = guardFor(req).check(req);
    if (!verdict.ok) { refused(req, res, verdict, () => fail(res, verdict.status, 'refused', verdict.message)); return; }
    if (req.method !== 'GET') { fail(res, 405, 'not_allowed', 'GET only.'); return; }
    const kind = OBJECTS[folder];
    const foreign = folder === 'live' && PEER_OBJECT_RE.exec(name);
    if (foreign) { servePeerObject(req, res, foreign[1], foreign[2]); return; }
    const farSheet = folder === 'live' && knowsMachines(req) && PEER_SHEET_RE.exec(name);
    if (farSheet) { servePeerObject(req, res, farSheet[1], farSheet[2], 'a'); return; }
    if (!kind.re.test(name)) { fail(res, 404, 'not_found', 'Not found.'); return; }
    if (folder === 'live' && name === 'index.json' && peers && peers.enabled) { serveMergedIndex(res, { phone: guards.has(req), machines: knowsMachines(req) }); return; }
    fs.readFile(path.join(outDir, folder, name), (error, body) => {
      if (error) { fail(res, 404, 'not_built', 'Not built yet.'); return; }
      res.writeHead(200, { 'Content-Type': name.endsWith('.json') ? 'application/json; charset=utf-8' : kind.type, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
      res.end(body);
    });
  }

  // One lite-page object (out/live/<name>, the names OBJECTS.live allows, and a far name) as bytes, or null when it is not built: the file read serveObject does, for the route for Conn (connroute.js).
  // A far conversation (m/<machine>/s/<id>.json, PEER_OBJECT_RE) is answered as the page's route answers it, from the peer cache or through the link (peers.js object), and never from a file
  // of this machine's own: null when this node has no links, a refusal the route passes on when the far machine cannot give it now.
  function readLiveObject(name) {
    const far = PEER_OBJECT_RE.exec(`${name}`);
    if (far) return readPeerObject(far[1], far[2]);
    if (!OBJECTS.live.re.test(`${name}`)) return Promise.resolve(null);
    // Conn's index is the page's: the build's own bytes, or with links on the merged list (far sessions and the machines block, as serveMergedIndex sends it). The native reader
    // decodes both (plan X1); a far session's object is the far name above.
    const read = fs.promises.readFile(path.join(outDir, 'live', name)).catch(() => null);
    if (name !== 'index.json' || !peers || !peers.enabled) return read;
    return read.then((bytes) => {
      if (!bytes) return null;
      try { return Buffer.from(JSON.stringify(peers.merge(JSON.parse(bytes.toString('utf8'))))); } catch { return null; }
    });
  }

  // The bytes of one conversation of another machine for the route for Conn ({ bytes, cachedAt } when they are a copy kept from before, so that the route can say so). peers.object says why it cannot be had in a PeerError; the route passes on a 404 as it is and anything else
  // as 503 with the code `peer_<why>` and the sentence, the same words the page's route puts in its body.
  function readPeerObject(machineId, id) {
    if (!peers || !peers.enabled) return Promise.resolve(null);
    return peers.object(machineId, id).then((found) => {
      const bytes = withoutFiles(found.bytes);
      return found.cached ? { bytes, cachedAt: Math.round(found.at) } : bytes;
    }, (error) => {
      const known = error instanceof PeerError;
      const refusal = new Error(known ? error.message : 'That conversation could not be read.');
      refusal.status = known && error.status === 404 ? 404 : 503;
      refusal.code = known ? 'peer_' + String(error.code).replace(/[^a-z_]/g, '_').slice(0, 40) : 'peer_internal';
      throw refusal;
    });
  }

  // The tool output kept for one conversation (out/steps/<id>.json): what the `steps` route sends, for the page and for the route for Conn.
  function readSteps(conv) {
    try { return JSON.parse(fs.readFileSync(path.join(outDir, 'steps', conv + '.json'), 'utf8')).outputs || {}; } catch { return {}; }
  }

  // The `board` part of the `state` answer where the Tasks page is served from the asking address; `loopback` says whether marks can be filed from it.
  function boardState(loopback) {
    return { board: { page: BOARD_PAGE, boards: board.readerBoards(), write: { marks: loopback && Boolean(board.write.marks) } } };
  }

  // The lite page's index with the linked machines' sessions in it (peers.js merge): the same bytes as the build's own when this node has no links.
  // `phone`: the asker is a phone, which is told another machine's display name and never its ssh alias. The reason a machine is not up can quote ssh and its alias, so a phone gets none
  // ("connecting" is the page's own word for a link not tried yet). `machines`: the asker reads `machine`, so it is given the answer sheets too.
  function serveMergedIndex(res, { phone, machines }) {
    fs.readFile(path.join(outDir, 'live', 'index.json'), 'utf8', (error, text) => {
      let merged;
      try { merged = peers.merge(JSON.parse(text), { sheets: machines }); } catch { fail(res, error ? 404 : 500, error ? 'not_built' : 'internal', error ? 'Not built yet.' : 'The index could not be merged.'); return; }
      if (phone && merged.machines) merged = { ...merged, machines: merged.machines.map((m) => (m.reason && m.reason !== 'connecting' ? { ...m, reason: '' } : m)) };
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
      res.end(JSON.stringify(merged));
    });
  }

  // One conversation of another machine (`kind` 's'), or its answer sheet ('a'), from the cache or through the link (peers.js object). When it cannot be had the answer says why in one sentence, in the body and in
  // x-peer-down (the page reads the header: its loader checks the status before it reads a body); a copy kept from before is served with x-peer-cached, the time it was fetched.
  function servePeerObject(req, res, machineId, file, kind = 's') {
    const id = file.replace(/^.*\//, '').replace(/\.json$/, '');
    if (!peers || !peers.enabled) { fail(res, 404, 'not_found', 'Not found.'); return; }
    peers.object(machineId, id, kind).then((found) => (knowsMachines(req) ? found : { ...found, bytes: withoutFiles(found.bytes) })).then(({ bytes, stamp: objectStamp, cached, at }) => {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'X-Peer-Stamp': objectStamp, ...(cached ? { 'X-Peer-Cached': String(Math.round(at)) } : {}) });
      res.end(bytes);
    }, (error) => {
      const known = error instanceof PeerError;
      const message = known ? error.message : 'That conversation could not be read.';
      res.writeHead(known ? error.status : 500, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'X-Peer-Down': encodeURIComponent(message) });
      res.end(JSON.stringify({ status: 'error', code: known ? 'peer_' + error.code : 'internal', message }));
    });
  }

  // The hook's call. It is the one route that is not a page's: Claude Code runs a command that posts the ask here and holds the call until an
  // answer (permissions.js says what is taken and what is not). A web page cannot make this request: it needs a key only the hook's file holds, a
  // Host naming loopback, and no Origin or Fetch-Metadata header (every browser fetch carries at least one of them). The key opens nothing else.
  async function permissionAsk(req, res, listener) {
    const refuse = (status, code, message) => fail(res, status, code, message);
    if (!permissions.enabled) { refuse(404, 'not_found', 'Not found.'); return; }
    if (listener !== 'loopback' || guards.has(req)) { refuse(403, 'refused', 'Not served here.'); return; }
    if (req.method !== 'POST') { refuse(405, 'not_allowed', 'POST only.'); return; }
    const host = String(req.headers.host || '').toLowerCase();
    if (!/^(?:localhost|127\.0\.0\.1|\[::1\]):\d{1,5}$/.test(host)) { refuse(403, 'refused', 'Host not allowed for this endpoint.'); return; }
    if (req.headers.origin !== undefined || Object.keys(req.headers).some((name) => name.startsWith('sec-fetch-'))) { refuse(403, 'refused', 'Not for a page.'); return; }
    if (String(req.headers['content-type'] || '').split(';')[0].trim().toLowerCase() !== 'application/json') { refuse(415, 'refused', 'JSON body required.'); return; }
    if (!permissions.hookKeyMatches(req.headers['x-transcript-reader-hook'])) { refuse(403, 'refused', 'Missing or invalid key.'); return; }
    let payload;
    try { payload = await readJsonBody(req, permissionsLib.MAX_SHOWN_BYTES * 2 + 8192); } catch (error) {
      if (error instanceof RequestError) { refuse(error.status, error.code, error.message); return; }
      throw error;
    }
    const waits = Number(req.headers['x-transcript-reader-hook-wait']);
    const answer = await permissions.ask(payload, { onClose: (fn) => res.on('close', () => { if (!res.writableEnded) fn(); }), ...(Number.isFinite(waits) && waits > 0 ? { waitMs: waits * 1000 } : {}) });
    if (res.destroyed || res.writableEnded) return;
    send(res, 200, { status: 'ok', ...answer });
  }

  async function dispatch(req, res, pathname, query) {
    const verdict = guardFor(req).check(req);
    if (!verdict.ok) { refused(req, res, verdict, () => fail(res, verdict.status, 'refused', verdict.message)); return; }
    // What a phone may not do, checked before the route reads its body: nothing when it is set to read only, and a Send only with the passcode typed within the last 15 minutes.
    if (guards.has(req) && req.method === 'POST') {
      const route = pathname.startsWith(API) ? pathname.slice(API.length) : '';
      if (phoneReadOnly && !READ_ONLY_POSTS.has(route)) { fail(res, 403, 'phone_read_only', 'The phone is set to read only: it can read, but not send, attach a photo or change a setting.'); return; }
      const lane = lanesOf.get(req);
      if (STEP_UP_ROUTES.has(route) && lane && lane.authAge(req) > tailnetLane.STEP_UP_MS) { fail(res, 401, 'step_up_required', 'Sending from the phone needs the passcode again: it was last entered more than 15 minutes ago. Send from the reader page (it asks for it), or sign out and in again.'); return; }
    }
    if (storeApi && storeApi.claims(pathname, API)) {
      const listener = listeners.get(req) || 'loopback';
      await ensureWatch();
      storeApi.handle(req, res, pathname, query, { api: API, remote: listener !== 'loopback' });
      return;
    }
    if (pathname === API + 'page' && req.method === 'GET') {
      const name = query.get('name');
      if (!PAGES.has(name)) { fail(res, 404, 'not_found', 'Not found.'); return; }
      let html;
      try { html = fs.readFileSync(path.join(outDir, name), 'utf8'); } catch { fail(res, 404, 'not_built', 'Not built yet.'); return; }
      send(res, 200, { status: 'ok', html });
      if (name === 'prototype.html') setImmediate(() => deltas.note(html));
      return;
    }
    // What changed since the build the page holds (`have`, its generated time), in place of the whole page: only the reader
    // page has one. { delta: false } sends the page to the full text above.
    if (pathname === API + 'delta' && req.method === 'GET') {
      const have = Number(query.get('have'));
      if (query.get('name') !== 'prototype.html') { fail(res, 404, 'not_found', 'Not found.'); return; }
      if (!Number.isFinite(have)) { fail(res, 400, 'bad_request', 'Invalid build.'); return; }
      let html;
      try { html = fs.readFileSync(path.join(outDir, 'prototype.html'), 'utf8'); } catch { fail(res, 404, 'not_built', 'Not built yet.'); return; }
      send(res, 200, { status: 'ok', ...deltas.since(html, have) });
      return;
    }
    if (pathname === API + 'events' && req.method === 'GET') {
      events(res, query);
      return;
    }
    if (pathname === API + 'state' && req.method === 'GET') {
      // Where the Tasks page is served from this address, the reader page shows its Tasks link (and which board each conversation belongs to, from the boards already read).
      const boardHere = board.enabled && (!guards.has(req) || (boardTailnet && guards.get(req) === httpsLane.guard));
      send(res, 200, { status: 'ok', ...(await state(query.get('follow') === '1', query.get('boot') === '1', guards.has(req), knowsDialogs(req))), ...machineFocus(req), ...(boardHere ? boardState(!guards.has(req)) : {}) });
      return;
    }
    if (pathname === API + 'permissions' && req.method === 'GET') {
      if (!permissionsVisible()) { fail(res, 404, 'not_found', 'Not found.'); return; }
      seen();
      const session = query.get('session');
      if (session !== null && !SESSION_ID_RE.test(session)) { fail(res, 400, 'bad_request', 'Invalid session id.'); return; }
      const have = Number(query.get('rev'));
      const wait = Math.min(Math.max(Number(query.get('wait')) || 0, 0), MAX_WAIT_MS);
      if (permissions.enabled) permissions.list(session, { touch: true });
      touchPeerPermissions();
      if (Number.isFinite(have) && wait > 0) {
        await waitForAsks(have, wait, new Promise((resolve) => res.on('close', resolve)));
        if (res.destroyed) return;
      }
      send(res, 200, { status: 'ok', ...mergedPermissions(session, { dialogs: knowsDialogs(req) }), write: !guards.has(req) || !phoneReadOnly });
      return;
    }
    if (pathname === API + 'permission-answer' && req.method === 'POST') {
      if (!permissionsVisible()) { fail(res, 404, 'not_found', 'Not found.'); return; }
      const phone = guards.has(req);
      const body = await readJsonBody(req, MAX_ANSWER_BODY_BYTES);
      const answerMachine = takeMachine(body);
      for (const key of Object.keys(body)) if (!ANSWER_KEYS.includes(key)) throw new RequestError('Unknown field.');
      // From a phone, anything that lets the agent go on needs the passcode typed within the last 15 minutes, as a Send does: everything but a deny
      // that sends it no words. (A phone set to read only was refused before its body was read.)
      const goesOn = body.decision !== 'deny' || (typeof body.note === 'string' && body.note.trim() !== '');
      if (phone && goesOn && lanesOf.get(req).authAge(req) > tailnetLane.STEP_UP_MS) { fail(res, 401, 'step_up_required', 'Answering from the phone needs the passcode again: it was last entered more than 15 minutes ago.'); return; }
      // One line for each answer a phone gave: which ask and which word, never what was asked or typed.
      const logged = () => { if (phone) note(`permission answer from the phone: ${String(body.id).slice(0, 20)} ${String(body.decision).slice(0, 10)}${answerMachine ? ' on ' + answerMachine : ''}`); };
      if (answerMachine) {
        // The ask is another machine's: it is answered there, by that machine's own checks (the digest of what the card showed, the pane still at its prompt).
        const kept = peerKeptOf(answerMachine).permissions;
        if (body.decision !== 'deny' && kept && kept.items.some((ask) => ask.id === body.id && ask.partial)) throw new RequestError(`Part of this ask cannot be shown here, so it is not answered from here. Answer it in the pane on ${labelOf(answerMachine)}.`, 409, 'not_whole');
        const link = peers && peers.enabled ? peers.link(answerMachine) : null;
        const answered = await toMachine(answerMachine, 'permission-answer', phone && knowsFarDialogs(link) ? { ...body, by: 'phone' } : body, { sendLike: true, maybe: 'The answer may have been taken: look at the pane.' });
        logged();
        await refreshPeerKept(answerMachine, { force: ['permissions'] });
        send(res, 200, { status: 'ok', ask: { ...answered.ask, machine: answerMachine } });
        return;
      }
      if (!permissions.enabled) { fail(res, 404, 'not_found', 'Not found.'); return; }
      try {
        const ask = await permissions.answer(body, { by: phone ? 'phone' : 'computer' });
        logged();
        send(res, 200, { status: 'ok', ask });
      } catch (error) {
        if (error instanceof permissionsLib.PermissionError) { fail(res, error.status, error.code, error.message); return; }
        throw error;
      }
      return;
    }
    // The open asks of the live panes, for a client that lists them: { generated_at, as_of, asks: [{ pane_id, herdr, session, message, lines, at, tags, older }] }.
    if (pathname === API + 'open-asks' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...(await openAsks()) });
      return;
    }
    if (pathname === API + 'registered-sessions' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...(await registeredSessions()) });
      return;
    }
    if (pathname === API + 'sync' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await sync(await readJsonBody(req), guards.has(req))), ...machineFocus(req) });
      return;
    }
    // The hosted and sealed copies' Sync: have the laptop build the copy now (or join the build under way), then ask again until it is over.
    if (pathname === API + 'copy-sync' && !offlineCopies) { fail(res, 403, 'not_on_this_machine', 'The offline copy is not built on a shared machine.'); return; }
    if (pathname === API + 'copy-sync' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...copySync.start(copyNamed((await readJsonBody(req)).copy)) });
      return;
    }
    if (pathname === API + 'copy-sync' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...copySync.status(copyNamed(query.get('copy'))) });
      return;
    }
    // The tool output of one conversation, for a step the local page opens (the page build writes it beside the page, apart from the turns).
    if (pathname === API + 'steps' && req.method === 'GET') {
      const conv = query.get('conv') || '';
      if (!/^[A-Za-z0-9_-]{1,64}$/.test(conv)) { fail(res, 400, 'bad_request', 'Invalid conversation.'); return; }
      // A conversation of another machine: its node has the output, and no copy of it is kept here.
      const target = machineOf(query.get('machine'));
      if (target) { send(res, 200, { status: 'ok', ...(await toMachine(target, 'steps', { conv })) }); return; }
      send(res, 200, { status: 'ok', outputs: readSteps(conv) });
      return;
    }
    // The Tasks board (a flag, off by default; loopback only, and its reads also on the TLS address when boardTailnet is on: the phone's offline copy is a
    // separate decision, with its own sealing). Its writes have a flag each (board.js): a mark on a task's record, an answer to a call, the message box.
    const boardLoopback = !guards.has(req);
    if (pathname.startsWith(API + 'board') && board.enabled && (boardLoopback || (boardTailnet && guards.get(req) === httpsLane.guard))) {
      const boardFail = (error) => { if (error && error.status) { fail(res, error.status, error.code, error.message); return true; } return false; };
      if (pathname === API + 'board-sessions' && req.method === 'GET') {
        send(res, 200, { status: 'ok', ...(await board.sessions()), write: boardLoopback ? board.write : { marks: false, answer: false, send: false, review: false } });
        return;
      }
      if (pathname === API + 'board' && req.method === 'GET') {
        try { send(res, 200, { status: 'ok', ...(await board.board(query.get('session'), { fresh: query.get('fresh') === '1' })), write: boardLoopback ? board.write : { marks: false, answer: false, send: false, review: false } }); } catch (error) { if (!boardFail(error)) throw error; }
        return;
      }
      if (pathname === API + 'board-reply' && req.method === 'GET') {
        try { send(res, 200, { status: 'ok', ...(await board.reply(query.get('session'), query.get('sid'), query.get('uid'))) }); } catch (error) { if (!boardFail(error)) throw error; }
        return;
      }
      // A message to a supervisor's pane, from the Tasks page's composer: the board's own flag and its own session list first (board.sendCheck), then the
      // reader's Send itself, unchanged (the same pane, foreground and Herdr checks as the conversation view's). The body is checked there, not here.
      if (!boardLoopback && req.method !== 'GET') { fail(res, 403, 'not_on_the_phone', 'The board\'s writes are not offered on the phone.'); return; }
      if (pathname === API + 'board-send' && req.method === 'POST') {
        const body = await readJsonBody(req);
        try {
          board.sendCheck(body.session, body.session_id);
          send(res, 200, { status: 'ok', ...(await sendPrompt({ session_id: body.session_id, text: body.text, ...(body.images ? { images: body.images } : {}) })) });
        } catch (error) { if (!boardFail(error)) throw error; }
        return;
      }
      if (req.method === 'POST' && (pathname === API + 'board-mark' || pathname === API + 'board-answer' || pathname === API + 'board-review' || pathname === API + 'board-round' || pathname === API + 'board-worker')) {
        const body = await readJsonBody(req);
        try {
          if (pathname === API + 'board-worker') send(res, 200, { status: 'ok', ...(await board.workerSwitch(body)) });
          else if (pathname === API + 'board-round') send(res, 200, { status: 'ok', ...(await board.round(body.session, { op: body.op, task: body.task })) });
          else if (pathname === API + 'board-review') send(res, 200, { status: 'ok', ...(await board.review(body.session, { task: body.task, action: body.action, note: body.note, until: body.until, title: body.title, due: body.due })) });
          else if (pathname === API + 'board-mark') send(res, 200, { status: 'ok', ...(await board.mark(body.session, { task: body.task, turn: body.turn, mark: body.mark, source: body.source === 'reader' ? 'reader' : 'card' })) });
          else send(res, 200, { status: 'ok', ...(await board.answer(body.session, { task: body.task, call: body.call, src: body.src, option: body.option, text: body.text, later: body.later, calls: body.calls, release: body.release })) });
        } catch (error) { if (!boardFail(error)) throw error; }
        return;
      }
    }
    // The pinned messages and the starred sessions, this node's with the other machines' in them (each of another machine's tagged with its machine, kept on that machine's node and changed there).
    if (pathname === API + 'pins' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...mergedKept('pins', knowsMachines(req)) });
      return;
    }
    if (pathname === API + 'pins' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await changeKept(req, 'pins', (body) => pins.change(body))) });
      return;
    }
    if (pathname === API + 'stars' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...mergedKept('stars', knowsMachines(req)) });
      return;
    }
    if (pathname === API + 'stars' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await changeKept(req, 'stars', (body) => stars.change(body))) });
      return;
    }
    // What the other machines ask for (peerasks.js): their open asks and the read marks on them, apart from the store's and from this node's own.
    if (pathname === API + 'peer-asks' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...peerAsksFeed() });
      return;
    }
    if (pathname === API + 'peer-asks-mark' && req.method === 'POST') {
      try { peerAsksMarks.set(await readJsonBody(req)); } catch (error) { if (error instanceof peerAsksLib.MarkError) { fail(res, error.status, error.code, error.message); return; } throw error; }
      writePeerAsks();
      send(res, 200, { status: 'ok', ...peerAsksFeed() });
      return;
    }
    // The replies marked "should be an answer sheet" or "this sheet is wrong" (reader.py sheet-flags lists them), and one change to them.
    if (pathname === API + 'sheet-flags' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...sheetFlags.read() });
      return;
    }
    if (pathname === API + 'sheet-flags' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...sheetFlags.change(await readJsonBody(req)) });
      return;
    }
    // The messages and replies hidden from the reader's view, and one change to them (a view setting only: nothing of a session log changes).
    if (pathname === API + 'hidden' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...mergedKept('hidden', knowsMachines(req)) });
      return;
    }
    if (pathname === API + 'hidden' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await changeKept(req, 'hidden', (body) => hidden.change(body))) });
      return;
    }
    // The temporary reply queue is shared by the Reader, Watch columns and phone. It keeps only reply ids and times in out/.
    if (pathname === API + 'reply-queue' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...replyQueue.read() });
      return;
    }
    if (pathname === API + 'reply-queue' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...replyQueue.change(await readJsonBody(req)) });
      return;
    }
    // Build the pages again now, with the sheet finder as it is on disk (the worker starts again from changed code), so a reply marked
    // wrong or missing shows what the finder makes of it today. Answers when the pages are built.
    if (pathname === API + 'rerender' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await rerender(await readJsonBody(req))) });
      return;
    }
    if (pathname === API + 'send' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const target = takeMachine(body);
      if (target) { send(res, 200, { status: 'ok', ...(await sendToMachine(target, body)) }); return; }
      delete body.send_id;   // this node's own panes: a Send here has no ledger (the page's Undo window and the one-at-a-time lock are its guard)
      send(res, 200, { status: 'ok', ...(await sendPrompt(body, { confirm: true })) });
      return;
    }
    if (pathname === API + 'upload' && req.method === 'POST') {
      const tooBig = { message: 'That photo is too big: a photo can be at most ' + megabytes(MAX_PHOTO_BYTES) + '.', code: 'too_big' };
      const body = await readJsonBody(req, MAX_UPLOAD_BODY_BYTES, tooBig);
      const target = takeMachine(body);
      // A photo for another machine's pane is saved there (the agent has to be able to read the file); only its id comes back.
      if (target) {
        const far = await uploadForMachine(body);
        send(res, 200, { status: 'ok', ...(await toMachine(target, 'upload', far.body)), ...(far.converted ? { converted: far.converted } : {}), machine: target });
        return;
      }
      send(res, 200, { status: 'ok', ...(await uploadPhoto(body)) });
      return;
    }
    // The routes that read a file or a folder take the scope of the listener the request came in on: the laptop's, or the phone's, which may be narrowed (phonescope.js).
    const scope = scopeOf(req);
    // A file named by an id of another machine ("<machine>.<id>") or a path with a `machine` is that machine's file: asked of that machine's node, never read here (for a phone, by the phone-scoped name).
    for (const kind of ['html', 'image']) {
      if (pathname === API + kind + '-open' && req.method === 'POST') {
        const body = await readJsonBody(req);
        const named = splitId(body.id);
        if (named.machine) { send(res, 200, { status: 'ok', ...remoteView(named.machine, kind, await toMachine(named.machine, farOp(scope, kind + '-open'), { ...body, id: named.id }), scope) }); return; }
        send(res, 200, { status: 'ok', ...fileOpen({ ...body, id: named.id }, kind, scope) });
        return;
      }
    }
    if (pathname === API + 'dir-list' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const target = takeMachine(body);
      if (target) { send(res, 200, { status: 'ok', ...(await toMachine(target, farOp(scope, 'dir-list'), body)), machine: target }); return; }
      send(res, 200, { status: 'ok', ...(await dirList(body, scope)) });
      return;
    }
    if (pathname === API + 'dir-open' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const target = takeMachine(body);
      if (target) {
        const opened = await toMachine(target, farOp(scope, 'dir-open'), body);
        send(res, 200, { status: 'ok', ...opened, id: `${target}.${opened.id}`, machine: target });
        return;
      }
      send(res, 200, { status: 'ok', ...(await dirOpen(body, scope)) });
      return;
    }
    if (pathname === API + 'text-open' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const named = splitId(body.id);
      if (named.machine) { send(res, 200, { status: 'ok', ...(await toMachine(named.machine, farOp(scope, 'text-open'), { ...body, id: named.id })) }); return; }
      send(res, 200, { status: 'ok', ...(await textOpen({ ...body, id: named.id }, scope)) });
      return;
    }
    if (pathname === API + 'peer-find' && req.method === 'POST') {
      if (!peers || !peers.enabled || !knowsMachines(req)) { fail(res, 404, 'not_found', 'Not found.'); return; }
      send(res, 200, { status: 'ok', machines: await findOnMachines(await readJsonBody(req)) });
      return;
    }
    if (pathname === API + 'dir-find' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const target = takeMachine(body);
      if (target) { send(res, 200, { status: 'ok', ...(await toMachine(target, farOp(scope, 'dir-find'), body)), machine: target }); return; }
      let gone = false;
      res.on('close', () => { gone = true; });
      send(res, 200, { status: 'ok', ...(await dirFind(body, () => gone, scope)) });
      return;
    }
    if (pathname === API + 'folder-pins' && req.method === 'GET') {
      send(res, 200, { status: 'ok', ...mergedFolderPins(req, await folderPinsView(folderPins.read(), {}, scope)) });
      return;
    }
    if (pathname === API + 'folder-pins' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const target = takeMachine(body);
      if (target) {
        const answer = await toMachine(target, farOp(scope, 'folder-pins'), body);
        // A phone's answer is the phone's view: it never replaces the list kept for the laptop, which the node's next revision brings up to date.
        peerKeptOf(target)[scope.phone ? 'phonepins' : 'folderpins'] = { rev: answer.rev, items: answer.pins, at: now() };
        send(res, 200, { status: 'ok', ...mergedFolderPins(req, await folderPinsView(folderPins.read(), {}, scope), { far: true }) });
        return;
      }
      send(res, 200, { status: 'ok', ...mergedFolderPins(req, await folderPinsChange(body, scope)) });
      return;
    }
    if (pathname === API + 'md-open' && req.method === 'POST') {
      const body = await readJsonBody(req);
      const named = splitId(body.id);
      if (named.machine) { send(res, 200, { status: 'ok', ...(await toMachine(named.machine, farOp(scope, 'md-open'), { ...body, id: named.id })) }); return; }
      send(res, 200, { status: 'ok', ...(await docOpen({ ...body, id: named.id }, scope)) });
      return;
    }
    if (pathname === API + 'queue' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...queueWrite(await readJsonBody(req, MAX_QUEUE_BODY_BYTES)) });
      return;
    }
    if (pathname === API + 'unqueue' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...unqueue(await readJsonBody(req)) });
      return;
    }
    if (pathname === API + 'add-tab' && req.method === 'POST') {
      send(res, 200, { status: 'ok', ...(await addTab(await readJsonBody(req))) });
      return;
    }
    for (const command of ['reopen', 'close']) {
      if (pathname === API + command && req.method === 'POST') {
        const body = await readJsonBody(req);
        const machineId = takeMachine(body);
        send(res, 200, { status: 'ok', ...(machineId ? await changeListOn(machineId, command, body) : await changeList(command, body)) });
        return;
      }
    }
    fail(res, 404, 'not_found', 'Not found.');
  }

  const insideOut = (req, url) => requestsOut(root, outDir, req, url);

  // The route for Conn (connroute.js): the native reader's own door, answered before the page guard like the hook's. The readers are the functions the page's routes call.
  const connRouteOn = connRouteOption === true || Boolean(connRouteOption && typeof connRouteOption === 'object');
  const connFiles = connRouteLib.makeFileWriters(fs);
  const connRoute = connRouteOn && connRouteLib.makeConnRoute({
    port,
    file: connRouteFile,
    readers: {
      object: readLiveObject, steps: readSteps, openAsks, registeredSessions,
      pins: () => pins.read(), stars: () => stars.read(), hidden: () => hidden.read(), replyQueue: () => replyQueue.read(),
      // The same answer as the page's `state`, with no follow and no boot: Conn never changes what the reader watches.
      state: async () => ({ ...(await state(false, false)), ...(board.enabled ? boardState(true) : {}) }),
    },
    // The seams of a test: another writer, and a key source (a test names a recorder and a key it made itself, and so writes no file).
    publishFile: (connRouteOption && connRouteOption.publishFile) || connFiles.writeOwnerOnly,
    unpublishFile: (connRouteOption && connRouteOption.unpublishFile) || connFiles.blankIfKey,
    ...(connRouteOption && connRouteOption.random ? { random: connRouteOption.random } : {}),
  });

  // Returns true when the request belongs to this module (and is handled here). listener is
  // 'tailnet' (plain HTTP) or 'tailnet-https' for a request that came in on the Tailscale address, which must be signed in
  // first (tailnet.js); anything else is a loopback request, handled as it always was.
  function handle(req, res, listener = 'loopback') {
    // The peer lane (peerlane.js) is a lane of its own: it answers its own routes and nothing of the page's, whatever the request names.
    if (listener === 'peer') {
      if (peerLane) return peerLane.handle(req, res);
      res.writeHead(404, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' });
      res.end('Not served here');
      return true;
    }
    let url;
    // A request URL nothing can parse may still name out/, so it is refused here rather
    // than passed on to the shared static handler.
    try { url = new URL(req.url, 'http://localhost'); } catch {
      res.writeHead(400, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' });
      res.end('Bad request');
      return true;
    }
    // The Tasks page (board/page/): a built-in page of the reader's own, opened in a browser tab like the others; off with the board flag, on the TLS address
    // only with boardTailnet, and never on the plain tailnet one.
    const boardPage = board.enabled && (url.pathname === BOARD_PAGE || url.pathname === BOARD_PAGE + 'index.html');
    if (boardPage && listener === 'loopback') { serveBoardPage(req, res); return true; }
    // The Claude hook's route (hooks/permission-hook.py): a command, not a page, so it carries its own key instead of the page token. Loopback only.
    if (url.pathname === API + 'permission-ask') { permissionAsk(req, res, listener); return true; }
    // The route for Conn (connroute.js): its own key, read only, loopback only. With it off, the path is the page guard's and answers as any unknown route does.
    if (connRoute && connRoute.match(url.pathname)) { connRoute.handle(req, res, listener, url).catch(() => { if (!res.headersSent) fail(res, 500, 'internal', 'Unexpected error.'); else res.end(); }); return true; }
    const page = insideOut(req, url);
    const viewing = !page.inside && url.pathname.startsWith(HTML_ROUTE);
    listeners.set(req, listener);
    const windowed = Boolean(storeApi) && url.pathname === WINDOWED_PAGE;
    if (listener === 'tailnet' || listener === 'tailnet-https') {
      const lanes = listener === 'tailnet' ? lane : httpsLane;
      if (!lanes) { res.writeHead(403, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' }); res.end('Not served here'); return true; }
      const asksForBoard = boardPage && boardTailnet && listener === 'tailnet-https';
      if (lanes.intercept(req, res, url, (page.inside && page.name.endsWith('.html')) || asksForBoard || windowed, viewing)) return true;
      guards.set(req, lanes.guard);
      lanesOf.set(req, lanes);
      if (asksForBoard) { serveBoardPage(req, res); return true; }
    }
    if (viewing) { serveView(req, res); return true; }
    if (windowed) { serveWindowedPage(req, res); return true; }
    if (page.inside) {
      const folder = Object.keys(OBJECTS).find((name) => page.name.startsWith(name + path.sep));
      if (folder && Object.hasOwn(STATIC_TYPES, page.name.slice(folder.length + 1))) serveStatic(req, res, folder, page.name.slice(folder.length + 1));
      else if (folder && !PAGES.has(page.name)) serveObject(req, res, folder, page.name.slice(folder.length + 1));
      else servePage(req, res, page.name);
      return true;
    }
    if (!url.pathname.startsWith(API)) return false;
    dispatch(req, res, url.pathname, url.searchParams).catch((error) => {
      if (res.headersSent) { res.end(); return; }
      if (error instanceof RequestError || error instanceof pinstore.PinError || error instanceof replyQueueStore.ReplyQueueError || error instanceof folderPinsStore.FolderPinError) fail(res, error.status, error.code, error.message);
      else fail(res, 500, 'internal', 'Unexpected error.');
    });
    return true;
  }

  // A change on another machine reaches the pages that wait on `events` as a build does.
  // A change on another machine reaches the pages that wait on `events` as a build does, and what it keeps (pins, stars, asks) is read again when its list says it changed.
  if (peers) peers.onChange((machineId) => { answerWaiters(); if (machineId) refreshPeerKept(machineId); });

  // The compatibility writers need Herdr watched from the start, not from the first page that asks.
  if (storeApi && storeApiOption.compat) ensureWatch();

  return { handle, guard, scan, sendPrompt, close, tailnet: lane, tailnetHttps: httpsLane, permissions, publishHook: (port, where) => permissions.publishHook(port, where), publishConn: () => (connRoute ? connRoute.publish() : false), storeApi };
}

module.exports = { create, readSnapshot, canonicalSessionId, otherClaudeHomes, checkText, copyId, namesReaderOut, sniffImage, RequestError, API, TOKEN_HEADER, TOKEN_META, TURNS_META, PHONE_TURNS, COPY_HEADER, PHOTO_LIMITS: { MAX_PHOTOS, MAX_PHOTO_BYTES, MAX_PHOTOS_BYTES } };
