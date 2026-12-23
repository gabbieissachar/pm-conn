'use strict';

// What a person may answer to each kind of dialog Claude Code asks a PermissionRequest hook about, and what the hook is then told (permissions.js holds
// the ask, hooks/permission-hook.py prints the decision). Measured on Claude Code 2.1.353 (DESIGN.md, "Questions and plans, and answering from the phone"): a bare
// allow answers a permission prompt and nothing else. A question dialog wants its own input back with `answers` added, and a plan approval wants its
// input back.
//
//   kind        decisions          the hook is told
//   permission  allow, deny        allow | deny. Never an updatedInput, so no answer from here can change what is run.
//   question    answer, deny       allow with the ask's own input plus the answers built here | deny (do not answer)
//   plan        approve, deny      allow with the ask's own input, and the session asks before each edit | deny (keep planning), with the person's note
//
// The client only says which options it picked and what it typed. Everything Claude Code gets is built here from the ask itself.

const KINDS = new Map([['AskUserQuestion', 'question'], ['ExitPlanMode', 'plan']]);
const DECISIONS = { permission: ['allow', 'deny'], question: ['answer', 'deny'], plan: ['approve', 'deny'] };
const ALL_DECISIONS = new Set(Object.values(DECISIONS).flat());
const STATES = { allow: 'allowed', answer: 'answered', approve: 'approved', deny: 'denied' };
const MAX_QUESTIONS = 10;
const MAX_OPTIONS = 20;
const MAX_TEXT = 4000;                                    // a typed answer, or a note on a plan
const CONTROL_RE = /[\u0000-\u001f\u007f]/;               // a typed answer is one line
const NOTE_CONTROL_RE = /[\u0000-\u0008\u000b-\u001f\u007f]/;  // a note may have lines and tabs

class AnswerError extends Error {}

const kindOf = (tool) => KINDS.get(tool) || 'permission';
const isObject = (value) => Boolean(value) && typeof value === 'object' && !Array.isArray(value);

// The questions of a question dialog as far as an answer needs them, or null when a card could not answer this input whole: then the ask is left to the
// dialog in the pane. Claude Code takes the answers keyed by the question's words, so two questions with the same words cannot both be answered.
function questionsOf(input) {
  const list = input && input.questions;
  if (!Array.isArray(list) || !list.length || list.length > MAX_QUESTIONS) return null;
  const seen = new Set();
  const out = [];
  for (const entry of list) {
    if (!isObject(entry) || typeof entry.question !== 'string' || !entry.question || seen.has(entry.question)) return null;
    seen.add(entry.question);
    if (!Array.isArray(entry.options) || !entry.options.length || entry.options.length > MAX_OPTIONS) return null;
    const labels = entry.options.map((option) => (isObject(option) && typeof option.label === 'string' ? option.label : ''));
    if (labels.some((label) => !label) || new Set(labels).size !== labels.length) return null;
    out.push({ question: entry.question, multi: entry.multiSelect === true, labels });
  }
  return out;
}

// One question's answer as Claude Code takes it: the picked labels in the order of the options, then the typed words, joined ", ".
function answerFor(question, given) {
  if (!isObject(given) || Object.keys(given).some((key) => key !== 'picks' && key !== 'other')) throw new AnswerError('That answer cannot be read.');
  const picks = given.picks === undefined ? [] : given.picks;
  if (!Array.isArray(picks) || new Set(picks).size !== picks.length || picks.some((i) => !Number.isInteger(i) || i < 0 || i >= question.labels.length)) throw new AnswerError('Choose from the options shown.');
  if (given.other !== undefined && typeof given.other !== 'string') throw new AnswerError('That answer cannot be read.');
  const other = (given.other || '').trim();
  if (other.length > MAX_TEXT) throw new AnswerError(`A typed answer is at most ${MAX_TEXT} characters.`);
  if (CONTROL_RE.test(other)) throw new AnswerError('A typed answer is one line.');
  const count = picks.length + (other ? 1 : 0);
  if (!count) throw new AnswerError('Answer every question, or use Don\'t answer.');
  if (!question.multi && count !== 1) throw new AnswerError('That question takes one answer.');
  return [...[...picks].sort((a, b) => a - b).map((i) => question.labels[i]), ...(other ? [other] : [])].join(', ');
}

// decide(record { kind, input }, body { decision, answers?, note? }, { denyInterrupts }) -> { state, hook, answers?, note? }. Throws AnswerError.
//   state    what the record reads afterwards
//   hook     what the waiting hook call is told: { decision, message?, interrupt?, updatedInput?, mode? }
function decide(record, { decision, answers, note } = {}, { denyInterrupts = true } = {}) {
  const kind = record.kind || kindOf(record.tool);
  if (!DECISIONS[kind].includes(decision)) throw new AnswerError(kind === 'question' ? 'A question is answered, or not answered.' : kind === 'plan' ? 'A plan is approved, or kept in planning.' : 'Choose Allow once or Deny.');
  if (answers !== undefined && !(kind === 'question' && decision === 'answer')) throw new AnswerError('Only a question takes answers.');
  if (note !== undefined && !(kind === 'plan' && decision === 'deny')) throw new AnswerError('Only Keep planning takes a note.');
  const state = STATES[decision];
  if (decision === 'allow') return { state, hook: { decision: 'allow' } };
  if (decision === 'approve') return { state, hook: { decision: 'allow', updatedInput: record.input, mode: 'default' } };
  if (decision === 'answer') {
    const questions = questionsOf(record.input);
    if (!questions) throw new AnswerError('This question can only be answered in the pane.');
    if (!Array.isArray(answers) || answers.length !== questions.length) throw new AnswerError('Answer every question, or use Don\'t answer.');
    const said = questions.map((question, i) => answerFor(question, answers[i]));
    // fromEntries, not assignment: a question worded "__proto__" must be a key like any other.
    const byQuestion = Object.fromEntries(questions.map((question, i) => [question.question, said[i]]));
    return { state, answers: said, hook: { decision: 'allow', updatedInput: { ...record.input, answers: byQuestion } } };
  }
  if (kind === 'plan') {
    if (note !== undefined && typeof note !== 'string') throw new AnswerError('That note cannot be read.');
    const words = (note || '').trim();
    if (words.length > MAX_TEXT) throw new AnswerError(`A note is at most ${MAX_TEXT} characters.`);
    if (NOTE_CONTROL_RE.test(words)) throw new AnswerError('That note cannot be read.');
    // With a note Claude reads it and plans again; with none the turn stops as Esc does, still in plan mode.
    return words ? { state, note: words, hook: { decision: 'deny', message: words, interrupt: false } }
      : { state, hook: { decision: 'deny', message: 'The person wants to keep planning.', interrupt: denyInterrupts } };
  }
  const message = kind === 'question' ? 'The person chose not to answer this from the transcript reader.' : 'The person denied this from the transcript reader.';
  return { state, hook: { decision: 'deny', message, interrupt: denyInterrupts } };
}

module.exports = { kindOf, questionsOf, decide, AnswerError, ALL_DECISIONS, MAX_TEXT, MAX_QUESTIONS, MAX_OPTIONS };
