/**
 * AI pipelines for study notes and answer grading, on the shared provider
 * layer (aiClient). Three pipelines:
 *
 *   OCR        image / scanned page → transcription by Gemini image input
 *   Summarize  cleaned document text → title, short + detailed summary,
 *              key points, exam notes, definitions, dates, questions
 *   Grade      question + expected answer + student answer → rubric-based
 *              marks, concepts found/missing, feedback and a confidence level
 *
 * Honesty rules enforced here, not left to the model:
 *  - unreadable or near-empty input is rejected before any model call, so
 *    nothing is generated from a page the OCR could not read;
 *  - every summary sentence, key point, note, definition and answer must be
 *    supported by the document's own words (vocabulary overlap) and every
 *    date must occur verbatim in the document — unsupported items are dropped
 *    and counted;
 *  - a grade is only a *suggestion*: its confidence says what it rests on (one
 *    AI model, or two independent models that agree), and the client requires
 *    teacher approval (and manual marks on low confidence).
 */
const hf = require('./aiClient');

/**
 * Largest document accepted, in characters (about 40 pages of notes). With
 * Groq alone (8,000 tokens per minute on the free tier) a long document has
 * to be read in sequential chunks, so the cap is lower.
 */
const maxDocumentChars = () => Number(process.env.AI_MAX_DOC_CHARS)
  || (hf.providerByName('gemini') ? 120000 : 45000);
const docTooLarge = (chars) => hf.aiError(
  `Document too large (${chars.toLocaleString('en-US')} characters). Please upload at most about `
  + `${Math.round(maxDocumentChars() / 3000)} pages (${maxDocumentChars().toLocaleString('en-US')} characters) or split it into parts.`,
  413, 'DOCUMENT_TOO_LARGE');
/** Tokens a summary reply may use. */
const SUMMARY_OUTPUT_TOKENS = 3500;
const STOP = new Set(('a an the and or but if of to in on at by for with from as is are was were be been being it its this that these those '
  + 'he she they them his her their we you your i me my our not no do does did can could will would shall should may might must '
  + 'has have had than then so such into about over under also which who whom what when where why how all any each more most other '
  + 'some only own same too very just there here').split(' '));

/** Content words (lower-case, punctuation stripped). Works for Latin and Urdu script. */
const contentWords = (text) => String(text || '').toLowerCase()
  .replace(/[^\p{L}\p{N}\s]/gu, ' ')
  .split(/\s+/)
  .filter((w) => w.length >= 3 && !STOP.has(w));

/** Share of a sentence's content words that appear in the source (0..1); 1 when it has none. */
function groundedShare(sentence, sourceVocab) {
  const words = contentWords(sentence);
  if (!words.length) return 1;
  return words.filter((w) => sourceVocab.has(w)).length / words.length;
}

const GROUNDED = 0.6;

function splitSentences(text) {
  return String(text || '').split(/(?<=[.!?۔؟])\s+|\n+/u).map((s) => s.trim()).filter(Boolean);
}

// ---------------------------------------------------------------------------
// Long documents: key-content extraction in chunks
// ---------------------------------------------------------------------------

/** Time a summary may take (the function limit is 300 s). */
const SUMMARY_DEADLINE_MS = 240000;
/** A chunk sent for key-content extraction stays under this many tokens. */
const CHUNK_TOKENS = 4200;
const EXTRACT_OUTPUT_TOKENS = 1400;

/**
 * True when the text (plus `extraTokens` of prompt and reply) cannot go to the
 * fast provider in one request. With only one provider configured, its own
 * limit is used.
 */
function needsCondensing(text, extraTokens = 0) {
  const fast = hf.providerByName('groq');
  const limit = fast ? fast.maxRequestTokens() : hf.maxRequestTokens();
  return hf.estimateTokens(text) + extraTokens > limit;
}

/** Splits text into pieces of at most `maxTokens`, on paragraph, then line, then sentence boundaries. */
function splitByTokens(text, maxTokens) {
  const parts = [];
  let current = '';
  const push = () => { if (current.trim()) parts.push(current.trim()); current = ''; };
  const units = String(text).split(/\n\s*\n/);
  for (const unit of units) {
    const pieces = hf.estimateTokens(unit) > maxTokens
      ? unit.split(/\n|(?<=[.!?۔؟])\s+/u) : [unit];
    for (const piece of pieces) {
      if (hf.estimateTokens(current) + hf.estimateTokens(piece) > maxTokens) push();
      if (hf.estimateTokens(piece) > maxTokens) {
        // A single enormous line: hard-cut by characters.
        const step = Math.max(500, Math.floor(piece.length * (maxTokens / hf.estimateTokens(piece))));
        for (let i = 0; i < piece.length; i += step) parts.push(piece.slice(i, i + step));
        continue;
      }
      current += (current ? '\n\n' : '') + piece;
    }
  }
  push();
  return parts;
}

const extractPrompt = (part, index, total) => [
  { role: 'system', content: 'You extract the key content of one part of a study document, for a later summary. '
    + 'Copy the important sentences, definitions, dates, names, numbers and list items VERBATIM from the text '
    + '(fix only obvious OCR spelling errors). Do not explain, do not add anything that is not in the text, '
    + 'keep the original language. Output plain text lines only.' },
  { role: 'user', content: `Part ${index + 1} of ${total}:\n<<<\n${part}\n>>>\n\n`
    + 'Return the key content of this part as plain lines (about a third of its length at most).' },
];

/**
 * Reduces a long document to its key content, verbatim. Uses one request
 * when a provider (Gemini) accepts the whole document. Otherwise it reads
 * Groq-sized chunks one after another, and the router waits for the rate
 * limit to reset between chunks. The result is still checked against the
 * full document by the caller.
 */
async function condense(text, { deadline = Date.now() + SUMMARY_DEADLINE_MS, whole: tryWhole = true } = {}) {
  const whole = hf.estimateTokens(text) + EXTRACT_OUTPUT_TOKENS * 3 + 300;
  const big = hf.providerByName('gemini');
  if (big && tryWhole && whole <= big.maxRequestTokens()) {
    try {
      const out = await hf.chat(extractPrompt(text, 0, 1),
        { temperature: 0, maxTokens: EXTRACT_OUTPUT_TOKENS * 3, deadline, only: 'gemini' });
      if (out.trim()) return out.trim();
    } catch (error) {
      if (!['AI_RATE_LIMITED', 'AI_TIMEOUT', 'AI_UNAVAILABLE', 'AI_ERROR', 'AI_EMPTY', 'AI_QUOTA'].includes(error.code)) throw error;
      // Gemini is unavailable: fall through to chunked reading on Groq.
    }
  }
  const parts = splitByTokens(text, CHUNK_TOKENS);
  const extracts = [];
  for (let i = 0; i < parts.length; i += 1) {
    if (deadline - Date.now() < 20000) throw hf.timeoutError();
    extracts.push((await hf.chat(extractPrompt(parts[i], i, parts.length),
      { temperature: 0, maxTokens: EXTRACT_OUTPUT_TOKENS, deadline })).trim());
  }
  const joined = extracts.filter(Boolean).join('\n\n');
  // Still too long for one summary request: reduce the extract once more.
  return needsCondensing(joined, SUMMARY_OUTPUT_TOKENS + 900) && deadline - Date.now() > 60000
    ? condense(joined, { deadline, whole: tryWhole }) : joined;
}

// ---------------------------------------------------------------------------
// Text cleaning and readability
// ---------------------------------------------------------------------------

/**
 * Repairs common OCR damage without changing meaning: unifies quotes and
 * dashes, re-joins words hyphenated across line breaks, drops lines that are
 * mostly symbols (scan noise), collapses repeated blank lines and repeated
 * lines (page headers). Line structure is kept, so table rows and list items
 * are never merged into one sentence.
 */
function cleanText(raw) {
  let text = String(raw || '').normalize('NFKC')
    .replace(/[‘’‚′]/g, "'")
    .replace(/[“”„″]/g, '"')
    .replace(/[–—−]/g, '-')
    .replace(/ /g, ' ')
    .replace(/\r\n?/g, '\n')
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
  // "exami-\nnation" → "examination" (only lower-case continuations: keeps "Pre-\nIndependence" lists intact).
  text = text.replace(/(\p{L})-\n(\p{Ll})/gu, '$1$2');
  const seen = new Map();
  const lines = [];
  for (const rawLine of text.split('\n')) {
    const line = rawLine.replace(/[ \t]+/g, ' ').trim();
    if (!line) { if (lines.length && lines[lines.length - 1] !== '') lines.push(''); continue; }
    const letters = (line.match(/[\p{L}\p{N}]/gu) || []).length;
    if (letters === 0 || (line.length >= 4 && letters / line.length < 0.4)) continue; // "|| ~~ ._ ,"
    const key = line.toLowerCase();
    seen.set(key, (seen.get(key) || 0) + 1);
    if (seen.get(key) > 2 && line.length < 80) continue; // running header/footer
    lines.push(line);
  }
  return lines.join('\n').replace(/\n{3,}/g, '\n\n').trim();
}

/**
 * Whether there is enough real text to work from. Gibberish from a blurred
 * photo has few dictionary-like words; we require a minimum of content words
 * and a reasonable share of letters.
 */
function readability(text) {
  const t = String(text || '');
  const words = contentWords(t);
  const letters = (t.match(/\p{L}/gu) || []).length;
  const visible = t.replace(/\s/g, '').length || 1;
  const wordish = words.filter((w) => /^\p{L}[\p{L}'-]*$/u.test(w) && w.length <= 20).length;
  const readable = words.length >= 12 && letters / visible >= 0.55 && wordish / (words.length || 1) >= 0.6;
  return { readable, words: words.length, letterShare: Math.round((letters / visible) * 100) / 100 };
}

const unreadableError = () => hf.aiError(
  'This document has too little readable text to summarize. Upload a clearer scan or a text-based PDF.', 422, 'UNREADABLE');

// ---------------------------------------------------------------------------
// OCR (vision model)
// ---------------------------------------------------------------------------

const NO_TEXT = 'NO_READABLE_TEXT';
const OCR_PROMPT = 'Transcribe ALL text in this image exactly as written, in reading order. '
  + 'Keep the original language, spelling, numbers, dates, symbols and line breaks. '
  + 'Write each table row on its own line with cells separated by " | ". '
  + 'Do not summarise, translate, correct, explain or add anything. '
  + `If the image contains no legible text, reply with exactly ${NO_TEXT}.`;

/**
 * Text of one image (a photo or one rendered PDF page).
 * @returns {{text, readable, model}}
 */
async function ocrImage(dataUrl) {
  const raw = await hf.vision(dataUrl, OCR_PROMPT, { maxTokens: 3500 });
  const fenced = raw.match(/^```[a-z]*\n([\s\S]*?)\n```$/i);
  const text = cleanText(fenced ? fenced[1] : raw);
  if (!text || text.includes(NO_TEXT)) return { text: '', readable: false, model: hf.visionModel() };
  return { text, readable: contentWords(text).length >= 3, model: hf.visionModel() };
}

// ---------------------------------------------------------------------------
// Summarization
// ---------------------------------------------------------------------------

const strings = (v, max) => (Array.isArray(v) ? v : []).filter((x) => typeof x === 'string' && x.trim()).map((x) => x.trim()).slice(0, max);
const pairs = (v, a, b, max) => (Array.isArray(v) ? v : [])
  .filter((x) => x && typeof x[a] === 'string' && typeof x[b] === 'string' && x[a].trim() && x[b].trim())
  .map((x) => ({ [a]: x[a].trim(), [b]: x[b].trim() })).slice(0, max);

function validateSummary(o) {
  const problems = [];
  if (typeof o.short_summary !== 'string' || !o.short_summary.trim()) problems.push('"short_summary" must be a non-empty string.');
  if (!Array.isArray(o.detailed_summary) && typeof o.detailed_summary !== 'string') problems.push('"detailed_summary" must be an array of paragraphs.');
  if (!Array.isArray(o.key_points)) problems.push('"key_points" must be an array of strings.');
  for (const k of ['exam_notes', 'definitions', 'dates', 'questions']) {
    if (o[k] !== undefined && !Array.isArray(o[k])) problems.push(`"${k}" must be an array.`);
  }
  return problems;
}

const normalizeForMatch = (s) => String(s || '').toLowerCase().replace(/[\s,.-]+/g, ' ').trim();

/**
 * Structured, grounded study summary of `text`.
 * @returns {{title, short_summary, detailed_summary, key_points, exam_notes, definitions,
 *            dates, questions, summary, revision_questions, dropped, provider, model, source_chars, truncated}}
 */
async function summarize(text, { language = 'auto', fileName = '' } = {}) {
  const cleaned = cleanText(text);
  if (!readability(cleaned).readable) throw unreadableError();
  if (cleaned.length > maxDocumentChars()) throw docTooLarge(cleaned.length);
  const deadline = Date.now() + SUMMARY_DEADLINE_MS;
  // Grounding is always checked against the full document.
  const vocab = new Set(contentWords(cleaned));
  const sourceNorm = normalizeForMatch(cleaned);
  const lang = language === 'ur' ? 'Urdu' : language === 'en' ? 'English' : 'the same language as the document';
  const used = {};
  const ask = (src, extra = {}) => hf.chatJson([
    { role: 'system', content: 'You are a careful study assistant for school and college students in Pakistan. '
      + 'You summarise the given document using ONLY information stated in it. Never add outside knowledge, '
      + 'examples, numbers or dates that are not in the document. The text may come from OCR: silently fix obvious '
      + 'OCR spelling errors, but never guess missing words, and skip fragments you cannot understand. '
      + 'Reply with one strict JSON object only.' },
    { role: 'user', content: `Document${fileName ? ` "${fileName}"` : ''}:\n<<<\n${src}\n>>>\n\n`
      + `Write in ${lang}. Return exactly this JSON shape:\n`
      + '{"title":"a short descriptive title of the document",'
      + '"short_summary":"2-3 sentences",'
      + '"detailed_summary":["2-5 paragraphs covering every main section"],'
      + '"key_points":["5-10 important points"],'
      + '"exam_notes":["4-8 concise facts worth memorising for an exam"],'
      + '"definitions":[{"term":"...","definition":"..."}],'
      + '"dates":[{"date":"exactly as written in the document","detail":"what happens on that date"}],'
      + '"questions":[{"question":"a likely exam question","answer":"its answer from the document"}]}\n'
      + 'Use an empty array when the document has no definitions or no dates. Give 3-6 questions. '
      + 'If the document is a schedule, calendar or timetable, list every dated entry in "dates".' },
  ], validateSummary,
  { temperature: 0.1, maxTokens: SUMMARY_OUTPUT_TOKENS, meta: used, deadline, ...extra });

  // Short documents: one request (Groq, Gemini as fallback). Long documents:
  // Gemini reads the whole text in one request when it can; otherwise the key
  // content is extracted in chunks first and the summary is written from it.
  let parsed = null;
  let condensed = null;
  if (!needsCondensing(cleaned, SUMMARY_OUTPUT_TOKENS + 900)) {
    parsed = await ask(cleaned);
  } else {
    const gemini = hf.providerByName('gemini');
    const geminiFits = Boolean(gemini) && hf.estimateTokens(cleaned) + SUMMARY_OUTPUT_TOKENS + 900 <= gemini.maxRequestTokens();
    if (geminiFits) {
      try {
        parsed = await ask(cleaned, { only: 'gemini' });
      } catch (error) {
        if (!['AI_RATE_LIMITED', 'AI_TIMEOUT', 'AI_UNAVAILABLE', 'AI_ERROR', 'AI_EMPTY', 'AI_QUOTA'].includes(error.code)) throw error;
      }
    }
    if (!parsed) {
      condensed = await condense(cleaned, { deadline, whole: !geminiFits });
      parsed = await ask(condensed);
    }
  }

  let dropped = 0;
  const grounded = (s, share = GROUNDED) => {
    const ok = groundedShare(s, vocab) >= share;
    if (!ok) dropped += 1;
    return ok;
  };
  const paragraphs = (Array.isArray(parsed.detailed_summary) ? parsed.detailed_summary : [parsed.detailed_summary])
    .filter((p) => typeof p === 'string')
    .map((p) => splitSentences(p).filter((s) => grounded(s)).join(' '))
    .filter(Boolean).slice(0, 6);
  const shortSummary = splitSentences(parsed.short_summary).filter((s) => grounded(s)).join(' ');
  const keyPoints = strings(parsed.key_points, 10).filter((s) => grounded(s));
  const examNotes = strings(parsed.exam_notes, 8).filter((s) => grounded(s));
  const definitions = pairs(parsed.definitions, 'term', 'definition', 12)
    .filter((d) => (sourceNorm.includes(normalizeForMatch(d.term)) || grounded(d.term, 1)) && grounded(d.definition));
  // A date is kept only if it is written in the document (no invented dates).
  const dates = pairs(parsed.dates, 'date', 'detail', 40).filter((d) => {
    const ok = sourceNorm.includes(normalizeForMatch(d.date)) && groundedShare(d.detail, vocab) >= 0.5;
    if (!ok) dropped += 1;
    return ok;
  });
  const questions = pairs(parsed.questions, 'question', 'answer', 6).filter((q) => grounded(q.answer));
  const title = typeof parsed.title === 'string' && parsed.title.trim() && groundedShare(parsed.title, vocab) >= 0.5
    ? parsed.title.trim().slice(0, 120) : '';

  if (!shortSummary && !keyPoints.length && !dates.length) {
    throw hf.aiError('The AI produced no summary that is supported by the document.', 502, 'AI_EMPTY');
  }
  return {
    title,
    short_summary: shortSummary,
    detailed_summary: paragraphs,
    key_points: keyPoints,
    exam_notes: examNotes,
    definitions,
    dates,
    questions,
    // Fields read by app versions ≤ 1.3 (kept for compatibility).
    summary: shortSummary,
    revision_questions: questions,
    dropped,
    provider: used.provider || hf.provider(),
    model: used.model || hf.chatModel(),
    source_chars: cleaned.length,
    condensed: Boolean(condensed),
    truncated: false,
  };
}

// ---------------------------------------------------------------------------
// Semantic grading
// ---------------------------------------------------------------------------

const VERDICTS = new Set(['correct', 'partially_correct', 'incorrect', 'irrelevant']);

const roundHalf = (v) => Math.round(v * 2) / 2;

/**
 * Independent cross-check by the second provider (a different model family).
 * It is optional because it doubles the requests on free-tier quotas. Turn it
 * on with AI_GRADE_CROSSCHECK=on.
 */
const crossCheckProvider = (primary) => {
  if (String(process.env.AI_GRADE_CROSSCHECK || '').toLowerCase() !== 'on') return null;
  return hf.chatProviders().find((p) => p.name !== primary) || null;
};

function keywordCoverage(answer, keywords) {
  const words = new Set(contentWords(answer));
  const kws = keywords.map((k) => String(k).trim()).filter(Boolean);
  const matched = kws.filter((k) => contentWords(k).some((w) => words.has(w)));
  return { kws, matched, coverage: kws.length ? matched.length / kws.length : null };
}

/**
 * Semantic evaluation of one answer against the expected answer / rubric.
 *
 * Confidence is labelled by what it rests on (`confidence_basis`):
 *  - 'two-models'   the second provider graded the answer independently;
 *                   high when both agree within 20% of the marks, medium
 *                   within 40%, otherwise low (teacher grades manually);
 *  - 'single-model' one AI model only, no independent cross-check: never
 *                   "high", so the teacher reviews every grade.
 * @returns {{suggested_marks, max_marks, verdict, correct_concepts, missing_concepts, incorrect_points,
 *            feedback, reasoning, keyword_coverage, matched_keywords, missing_keywords, cross_check,
 *            confidence, confidence_basis, needs_review, manual_required, review_reasons, method, model}}
 */
async function gradeAnswer({ question = '', answerKey = '', keywords = [], maxMarks, studentAnswer = '' }) {
  const max = Number(maxMarks);
  const answer = cleanText(studentAnswer);
  const key = String(answerKey || '').trim() || keywords.join(', ');
  const { kws, matched, coverage } = keywordCoverage(answer, keywords);
  const base = { max_marks: max, keyword_coverage: coverage === null ? null : Math.round(coverage * 100) / 100,
    matched_keywords: matched, missing_keywords: kws.filter((k) => !matched.includes(k)), method: 'semantic',
    model: hf.chatModel(), similarity: null, cross_check: null };

  if (contentWords(answer).length < 3) {
    return { ...base, suggested_marks: 0, verdict: 'irrelevant', correct_concepts: [], missing_concepts: [], incorrect_points: [],
      confidence: 'low', confidence_basis: 'rule', needs_review: true, manual_required: true,
      review_reasons: ['Very little text was read from this answer — check the scan and grade it manually.'],
      feedback: 'The answer is blank or could not be read.', reasoning: '' };
  }

  const deadline = Date.now() + 45000;
  const validate = (o) => {
    const p = [];
    if (typeof o.awarded_marks !== 'number' || !Number.isFinite(o.awarded_marks) || o.awarded_marks < 0 || o.awarded_marks > max) {
      p.push(`"awarded_marks" must be a number from 0 to ${max}.`);
    }
    if (!VERDICTS.has(o.verdict)) p.push('"verdict" must be one of correct, partially_correct, incorrect, irrelevant.');
    if (typeof o.feedback !== 'string' || !o.feedback.trim()) p.push('"feedback" must be a non-empty string.');
    return p;
  };
  const messages = [
    { role: 'system', content: 'You are a fair, experienced school examiner. Judge the MEANING of the student\'s answer '
      + 'against the expected answer, not the exact words: a correct idea expressed in different words earns the marks; '
      + 'partially correct answers earn partial marks; irrelevant or wrong statements earn none. Ignore spelling and '
      + 'grammar mistakes caused by handwriting or OCR. Reply with one strict JSON object only.' },
    { role: 'user', content: `Question: ${question || '(not given)'}\nMaximum marks: ${max}\n`
      + `Expected answer / marking points: ${key}\n${kws.length ? `Key concepts: ${kws.join(', ')}\n` : ''}`
      + `Student answer:\n<<<\n${answer.slice(0, 4000)}\n>>>\n\n`
      + 'Return {"awarded_marks":number (multiples of 0.5),"verdict":"correct|partially_correct|incorrect|irrelevant",'
      + '"correct_concepts":["concepts from the expected answer the student expressed, in any wording"],'
      + '"missing_concepts":["expected concepts not present"],"incorrect_points":["wrong statements, if any"],'
      + '"reasoning":"one or two sentences on why these marks","feedback":"2-3 sentences of advice to the student"}' },
  ];
  const used = {};
  const evaluation = await hf.chatJson(messages, validate, { temperature: 0, maxTokens: 900, deadline, meta: used });
  const marks = Math.min(max, Math.max(0, roundHalf(evaluation.awarded_marks)));

  const reasons = [];
  let confidence;
  let basis = 'single-model';
  let crossCheck = null;
  const second = crossCheckProvider(used.provider);
  if (second) {
    try {
      const other = {};
      const ev2 = await hf.chatJson(messages, validate, { temperature: 0, maxTokens: 900, deadline, meta: other, only: second.name });
      const marks2 = Math.min(max, Math.max(0, roundHalf(ev2.awarded_marks)));
      crossCheck = { provider: other.provider, model: other.model, marks: marks2, verdict: ev2.verdict };
      basis = 'two-models';
      const gap = max > 0 ? Math.abs(marks - marks2) / max : 0;
      confidence = gap <= 0.2 ? 'high' : gap <= 0.4 ? 'medium' : 'low';
      if (confidence !== 'high') reasons.push(`A second AI model gave ${marks2}/${max} — check this answer carefully.`);
    } catch (_) {
      // The cross-check is optional: without it the grade has one source only.
    }
  }
  if (!confidence) {
    confidence = 'medium';
    reasons.push('Graded by one AI model without an independent cross-check — review before approving.');
  }
  if (evaluation.verdict === 'partially_correct' && confidence === 'high') confidence = 'medium';
  if (evaluation.verdict === 'partially_correct') reasons.push('Partially correct — confirm the partial marks.');
  // Short relative to what was expected (a concise correct answer is fine).
  const keyWords = contentWords(key).length;
  if (contentWords(answer).length < Math.min(4, Math.ceil(keyWords * 0.4))) {
    confidence = 'low';
    reasons.push('The answer is much shorter than the expected answer.');
  }
  return {
    ...base,
    model: used.model || base.model,
    suggested_marks: marks,
    verdict: evaluation.verdict,
    correct_concepts: strings(evaluation.correct_concepts, 10),
    missing_concepts: strings(evaluation.missing_concepts, 10),
    incorrect_points: strings(evaluation.incorrect_points, 6),
    reasoning: typeof evaluation.reasoning === 'string' ? evaluation.reasoning.trim().slice(0, 600) : '',
    feedback: evaluation.feedback.trim().slice(0, 800),
    cross_check: crossCheck,
    confidence,
    confidence_basis: basis,
    needs_review: confidence !== 'high' || reasons.length > 0,
    manual_required: confidence === 'low',
    review_reasons: reasons,
  };
}

module.exports = {
  summarize, gradeAnswer, ocrImage, condense, needsCondensing, maxDocumentChars, docTooLarge, splitByTokens,
  cleanText, readability, contentWords, groundedShare, splitSentences,
};
