'use strict';

// The few shapes of command text the organizer server builds for a person to copy and run (adapter.js), and the checks of them.
//
// The page copies commands; it never runs them. A command that came from another machine's organizer is the one place a hostile machine could write text a person
// then pastes into a terminal on THIS machine, so boundary.js accepts such a field only when it is exactly one of the shapes below: the organizer tool, run with
// python3 by an absolute path, followed by words made of letters, digits and a few separators, and nothing else. No quote, no `$`, no backtick, no `;`, no `|`, no
// redirect, no parenthesis and no control character can be in one except where a shape itself has it (the one-line `for` loop, the `&& \` chain, and the fixed
// handoff sentence between its single quotes). The page then runs every command for another machine through ssh, in one quoted word, and says where it runs.
// A machine on the same version only ever sends these shapes; anything else is refused whole.

const SAFE_CHARS = 'A-Za-z0-9_@%+=:,./~-';
const SAFE_WORD = new RegExp(`^[${SAFE_CHARS}]+$`);

// One word for a shell: bare when it is plain, else in single quotes with each inner quote written '\''.
const shellWord = (value) => (SAFE_WORD.test(value) ? value : "'" + value.replace(/'/g, "'\\''") + "'");

// The two sentences the handoff command types into a Claude pane. Both machines carry the same text (a machine on another version is not merged at all).
const HANDOFF_REQUEST = '/handoff to restart this session with cleaner context. Persist the handoff doc in your own home folder.';
const HANDOFF_REQUEST_OTHER = '/handoff to restart this session with cleaner context.';

const escapeRegExp = (text) => text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&');

// The tool's own path: absolute, bare or in single quotes.
const SCRIPT = `(?:\\/[${SAFE_CHARS}]*|'\\/(?:[^'\\u0000-\\u001f\\u007f]|'\\\\'')*')`;
const ARGS = `(?: [${SAFE_CHARS}]+)*`;
const ORGANIZER_PREFIX = new RegExp(`^python3 ${SCRIPT}$`);
const ORGANIZER_LINE = new RegExp(`^python3 ${SCRIPT}${ARGS}$`);
// for ws in w1 w2; do python3 <tool> --session s cleanup-empty-tabs --workspace "$ws"; done
const FOR_LOOP = new RegExp(`^for ws in (?:w[A-Za-z0-9]{1,10})(?: w[A-Za-z0-9]{1,10})*; do python3 ${SCRIPT}${ARGS} "\\$ws"; done$`);
const HANDOFF_LINE = new RegExp(`^herdr --session ([A-Za-z0-9][A-Za-z0-9._-]{0,63}) pane send-text (w[A-Za-z0-9]{1,10}:p[A-Za-z0-9]{1,10}) '(?:${escapeRegExp(HANDOFF_REQUEST)}|${escapeRegExp(HANDOFF_REQUEST_OTHER)})' && herdr --session \\1 pane send-keys \\2 Enter$`);
const MAX_COMMAND = 20000;

const oneOrMore = (text, test, separator) => typeof text === 'string' && text.length > 0 && text.length <= MAX_COMMAND && text.split(separator).every(test);

// "python3 <tool>", the start every command begins with (snapshot-data's organizer_command). Empty means the server could not name its tool.
const isOrganizerPrefix = (text) => text === '' || (typeof text === 'string' && text.length <= 1100 && ORGANIZER_PREFIX.test(text));

// One copyable command of the preview answers (their `commands` values): empty, one line, the preview loop, or lines chained with " && \" and a newline.
const isPreviewCommand = (text) => text === '' || (typeof text === 'string' && text.length <= MAX_COMMAND
  && (ORGANIZER_LINE.test(text) || FOR_LOOP.test(text) || (text.includes(' && \\\n') && oneOrMore(text, (part) => ORGANIZER_LINE.test(part), ' && \\\n'))));

// handoff-restart's `command`: one tool line per Herdr session, a newline between. Null means nothing to copy.
const isToolLines = (text) => text === null || oneOrMore(text, (line) => ORGANIZER_LINE.test(line), '\n');

// handoff's `command`: one fixed two-part line per pane, a newline between.
const isHandoffLines = (text) => text === null || oneOrMore(text, (line) => HANDOFF_LINE.test(line), '\n');

module.exports = { SAFE_WORD, shellWord, HANDOFF_REQUEST, HANDOFF_REQUEST_OTHER, isOrganizerPrefix, isPreviewCommand, isToolLines, isHandoffLines, ORGANIZER_LINE };
