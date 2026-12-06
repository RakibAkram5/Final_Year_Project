/**
 * AI exam-question generation on the shared provider layer (aiClient).
 *
 * The teacher's settings (class, subject, chapters, difficulty, how many MCQs /
 * short / long questions and their marks) and optionally the text of an
 * uploaded PDF/DOCX/image go in; validated question *items* come out. The app
 * assembles the paper (sections, choices, totals) from them.
 *
 * A long source is first reduced to its key content (verbatim extract), so
 * each request fits the provider's per-minute token budget. The question
 * types are then generated one after another, in batches of at most 10 items
 * (5 long), and the router waits for the rate limit to reset or switches to
 * Gemini. Every item is validated:
 *  - MCQ: exactly four distinct options, a valid correct index (never
 *    defaulted — an item without a trustworthy key is dropped) and an
 *    explanation;
 *  - short/long: a model answer; long questions carry a marking scheme whose
 *    marks add up to the question's marks;
 *  - no duplicates (exact or near-duplicate wording) within the paper;
 *  - with source material, the answer must be supported by the material's
 *    own words, or the item is dropped.
 * A shortfall triggers one top-up request; anything still missing is reported,
 * not invented. Grounding is checked against the full source, not the extract.
 */
const hf = require('./aiClient');
const { contentWords, groundedShare, condense, maxDocumentChars, docTooLarge } = require('./aiTextService');

const isConfigured = () => hf.isConfigured();
const provider = () => hf.provider();

const MAX_SOURCE_CHARS = 120000;
/** A source above this many tokens is reduced to its key content first. */
const SOURCE_PROMPT_TOKENS = 2600;
/** Items per request, so prompt + reply stay inside Groq's per-request budget. */
const BATCH = { mcq: 10, short: 10, long: 5 };
/** Time the whole paper may take (the function limit is 300 s). */
const GENERATION_DEADLINE_MS = 250000;
const TYPES = ['mcq', 'short', 'long'];
const DIFFICULTIES = ['Easy', 'Medium', 'Hard'];
/** Share of an answer's content words that must occur in the source. Long answers explain and connect facts, so they get more room. */
const GROUNDED = { mcq: 0.55, short: 0.55, long: 0.4 };

const norm = (t) => String(t || '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const jaccard = (a, b) => {
  const A = new Set(contentWords(a));
  const B = new Set(contentWords(b));
  if (!A.size || !B.size) return 0;
  let inter = 0;
  for (const w of A) if (B.has(w)) inter += 1;
  return inter / (A.size + B.size - inter);
};
const roundHalf = (v) => Math.round(v * 2) / 2;

/** Makes a long question's marking-scheme marks add up to `marks` (0.5 steps). */
function balanceScheme(scheme, marks) {
  const items = scheme.filter((s) => s.point && Number(s.marks) > 0);
  if (!items.length || !(marks > 0)) return [];
  const sum = items.reduce((s, x) => s + Number(x.marks), 0);
  const scaled = items.map((x) => ({ point: x.point, marks: Math.max(0.5, roundHalf((Number(x.marks) / sum) * marks)) }));
  const diff = roundHalf(marks - scaled.reduce((s, x) => s + x.marks, 0));
  scaled[scaled.length - 1].marks = Math.max(0.5, roundHalf(scaled[scaled.length - 1].marks + diff));
  return scaled.reduce((s, x) => s + x.marks, 0) === marks ? scaled : [];
}

/**
 * Keeps only well-formed items of `type`. Returns { items, dropped } where
 * dropped counts reasons, so the caller can report them.
 */
function sanitizeItems(raw, type, { marks = 0, vocab = null, existing = [] } = {}) {
  const items = [];
  const dropped = {};
  const drop = (reason) => { dropped[reason] = (dropped[reason] || 0) + 1; };
  const seen = [...existing];
  for (const item of Array.isArray(raw) ? raw : []) {
    if (!item || typeof item !== 'object') { drop('malformed'); continue; }
    const itemType = String(item.type || type).toLowerCase();
    const text = String(item.text || item.question || '').trim();
    if (itemType !== type || !text) { drop('malformed'); continue; }
    if (seen.some((t) => norm(t) === norm(text) || jaccard(t, text) >= 0.66)) { drop('duplicate'); continue; }
    const clean = {
      type,
      chapter: String(item.chapter || '').trim(),
      text,
      answer: String(item.answer || '').trim(),
      explanation: String(item.explanation || '').trim(),
      keywords: Array.isArray(item.keywords) ? item.keywords.map((k) => String(k).trim()).filter(Boolean).slice(0, 8) : [],
      difficulty: DIFFICULTIES.includes(item.difficulty) ? item.difficulty : 'Medium',
    };
    if (type === 'mcq') {
      const options = Array.isArray(item.options) ? item.options.map((o) => String(o).trim()) : [];
      const idx = Number(item.correctIndex);
      if (options.length !== 4 || options.some((o) => !o) || new Set(options.map(norm)).size !== 4) { drop('bad_options'); continue; }
      if (!Number.isInteger(idx) || idx < 0 || idx > 3) { drop('no_valid_answer'); continue; }
      clean.options = options;
      clean.correctIndex = idx;
      clean.answer = options[idx];
    } else {
      if (!clean.answer) { drop('no_answer'); continue; }
      if (type === 'long') {
        const scheme = (Array.isArray(item.marking_scheme) ? item.marking_scheme : [])
          .map((s) => ({ point: String(s?.point || '').trim(), marks: Number(s?.marks) }));
        clean.markingScheme = balanceScheme(scheme, marks);
      }
    }
    if (vocab) {
      const evidence = type === 'mcq' ? `${clean.answer} ${clean.explanation}` : clean.answer;
      if (groundedShare(evidence, vocab) < GROUNDED[type]) { drop('not_in_source'); continue; }
    }
    seen.push(text);
    items.push(clean);
  }
  return { items, dropped };
}

const SHAPES = {
  mcq: '{"type":"mcq","chapter":"...","text":"question stem","options":["...","...","...","..."],"correctIndex":0,'
    + '"explanation":"why the correct option is right","keywords":["..."],"difficulty":"Easy|Medium|Hard"}',
  short: '{"type":"short","chapter":"...","text":"question","answer":"concise model answer (2-4 sentences)",'
    + '"keywords":["key concepts a correct answer must contain"],"difficulty":"Easy|Medium|Hard"}',
  long: '{"type":"long","chapter":"...","text":"examination-style question","answer":"full model answer",'
    + '"marking_scheme":[{"point":"what earns marks","marks":2}],"keywords":["..."],"difficulty":"Easy|Medium|Hard"}',
};
const LABEL = { mcq: 'multiple-choice questions', short: 'short-answer questions', long: 'long (descriptive) questions' };

function buildPrompt(type, count, config, avoid = []) {
  const { subject, classLabel, chapters = [], difficulty = 'Medium', language = 'en', marks = {} } = config;
  const source = String(config.sourceText || '').trim().slice(0, MAX_SOURCE_CHARS);
  const level = difficulty === 'Mixed'
    ? 'a balanced mix of Easy, Medium and Hard (label each item)'
    : `${difficulty} (label each item "${difficulty}")`;
  return [
    { role: 'system', content: 'You are an expert examination paper setter for Pakistani boards (9th, 10th, 1st Year, 2nd Year). '
      + 'You write accurate, unambiguous, curriculum-appropriate questions and never state false facts. '
      + 'Reply with one strict JSON object only.' },
    { role: 'user', content: `Subject: ${subject}\nClass: ${classLabel || 'not specified'}\n`
      + `${chapters.length ? `Chapters/topics: ${chapters.join(', ')}.` : 'Cover the main topics.'}\n`
      + `Difficulty: ${level}.\nLanguage: ${language === 'ur' ? 'Urdu' : 'English'}.\n\n`
      + `Write exactly ${count} ${LABEL[type]}${type === 'long' && marks.long ? ` worth ${marks.long} marks each (the marking scheme must add up to ${marks.long})` : ''}`
      + `${type === 'short' && marks.short ? ` worth ${marks.short} marks each` : ''}.\n`
      + `Return {"items":[${SHAPES[type]}]}.\n`
      + (type === 'mcq' ? 'Each MCQ has exactly four different options, one correct answer (correctIndex 0-3, vary its position) and plausible distractors. ' : '')
      + 'Do not repeat or rephrase the same question.'
      + (avoid.length ? `\nDo NOT repeat any of these existing questions:\n${avoid.map((q) => `- ${q}`).join('\n')}` : '')
      + (source ? '\n\nSOURCE MATERIAL (from the teacher\'s uploaded document). Base every question, option, answer and '
        + 'explanation ONLY on this material; use its own terms and wording (model answers and marking points should reuse the sentences of the material and key terms). If it cannot support that many questions, return fewer '
        + `rather than inventing facts.\n<<<\n${source}\n>>>` : '') },
  ];
}

const validateItemsReply = (o) => (Array.isArray(o.items) ? [] : ['The JSON must have an "items" array.']);

async function generateType(type, count, config, vocab, deadline, existing, used = new Set()) {
  const items = [];
  const dropped = {};
  const merge = (d) => { for (const [k, v] of Object.entries(d)) dropped[k] = (dropped[k] || 0) + v; };
  const marks = type === 'long' ? Number(config.marks?.long) || 0 : 0;
  const rounds = Math.ceil(count / BATCH[type]) + 1; // one extra round to top up a shortfall
  for (let round = 0; round < rounds && items.length < count; round += 1) {
    if (round > 0 && deadline - Date.now() < 15000) break; // no time for another request
    const want = Math.min(BATCH[type], count - items.length);
    const meta = {};
    const reply = await hf.chatJson(buildPrompt(type, want, config, [...existing, ...items.map((i) => i.text)].slice(-40)),
      validateItemsReply, { temperature: 0.4, maxTokens: Math.min(6000, 400 + want * (type === 'long' ? 450 : 220)), deadline, meta });
    if (meta.model) used.add(`${meta.provider}:${meta.model}`);
    const result = sanitizeItems(reply.items, type, { marks, vocab, existing: [...existing, ...items.map((i) => i.text)] });
    merge(result.dropped);
    items.push(...result.items.slice(0, want));
  }
  return { items, dropped };
}

/**
 * Validated items for the requested paper.
 * @returns {{items, report:{requested, produced, dropped}}}
 */
async function generateItems(config) {
  const counts = { mcq: Math.max(0, Math.min(60, Number(config.mcqCount) || 0)),
    short: Math.max(0, Math.min(60, Number(config.shortCount) || 0)),
    long: Math.max(0, Math.min(20, Number(config.longCount) || 0)) };
  const full = String(config.sourceText || '').trim();
  if (full.length > Math.min(MAX_SOURCE_CHARS, maxDocumentChars())) throw docTooLarge(full.length);
  const vocab = full.length > 200 ? new Set(contentWords(full)) : null;
  const deadline = Date.now() + GENERATION_DEADLINE_MS;
  // Key content first: a long source would not fit the per-request budget.
  const source = full && hf.estimateTokens(full) > SOURCE_PROMPT_TOKENS
    ? await condense(full, { deadline: deadline - 60000 }) : full;
  const used = new Set();
  // One type after another (not in parallel): parallel requests would hit the
  // free tier's tokens-per-minute limit together.
  const settled = [];
  const asked = [];
  for (const type of TYPES) {
    if (!counts[type]) { settled.push({ status: 'fulfilled', value: { items: [], dropped: {} } }); continue; }
    try {
      const value = await generateType(type, counts[type], { ...config, sourceText: source }, vocab, deadline, asked.slice(-40), used);
      asked.push(...value.items.map((i) => i.text));
      settled.push({ status: 'fulfilled', value });
    } catch (reason) {
      settled.push({ status: 'rejected', reason });
    }
  }
  const failures = settled.filter((s) => s.status === 'rejected');
  if (failures.length === TYPES.length || (failures.length && settled.every((s) => s.status === 'rejected' || !s.value.items.length))) {
    throw failures[0].reason;
  }
  const items = [];
  const dropped = {};
  const produced = {};
  const failedTypes = [];
  settled.forEach((s, i) => {
    const type = TYPES[i];
    if (s.status === 'rejected') { failedTypes.push(type); produced[type] = 0; return; }
    produced[type] = s.value.items.length;
    items.push(...s.value.items);
    for (const [k, v] of Object.entries(s.value.dropped)) dropped[k] = (dropped[k] || 0) + v;
  });
  // Cross-type duplicates (an MCQ stem repeated as a short question).
  const final = [];
  for (const item of items) {
    if (final.some((f) => norm(f.text) === norm(item.text) || jaccard(f.text, item.text) >= 0.85)) {
      dropped.duplicate = (dropped.duplicate || 0) + 1;
      produced[item.type] -= 1;
      continue;
    }
    final.push(item);
  }
  return { items: final, report: { requested: counts, produced, dropped, failed_types: failedTypes, grounded_in_source: Boolean(vocab), source_condensed: source !== full,
    models: [...used] } };
}

module.exports = { isConfigured, provider, generateItems, sanitizeItems, buildPrompt, balanceScheme, MAX_SOURCE_CHARS };
