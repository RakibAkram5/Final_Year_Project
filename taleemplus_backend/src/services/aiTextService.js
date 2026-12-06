/**
 * Hugging Face-backed text tools: grounded summarization and semantic grading.
 *
 * Both are optional (see hfClient.isConfigured()); the Flutter client falls
 * back to its offline TextRank / TF-IDF algorithms when they are unavailable.
 *
 * Honesty rules enforced here, not left to the model:
 *  - summaries, key points and revision answers must be supported by the
 *    source text: every generated sentence is checked for vocabulary overlap
 *    with the source and dropped when it is not grounded;
 *  - a grade is only a *suggestion*: it carries the similarity it came from,
 *    a confidence level and a needs-review flag, and the client requires the
 *    teacher to approve it before anything is published.
 */
const hf = require('./hfClient');

const MAX_TEXT = 15000;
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

/**
 * Summary, key points and revision questions grounded in `text`.
 * @returns {{summary, key_points, revision_questions, dropped, provider, model}}
 */
async function summarize(text, { language = 'auto' } = {}) {
  const source = String(text || '').trim().slice(0, MAX_TEXT);
  const vocab = new Set(contentWords(source));
  const content = await hf.chat([
    { role: 'system', content: 'You summarise study notes for students. Use ONLY facts stated in the notes. '
      + 'Never add outside knowledge, examples or numbers that are not in the notes. Reply with strict JSON only.' },
    { role: 'user', content: `Notes (${language === 'ur' ? 'Urdu' : language === 'en' ? 'English' : 'detect the language'}):\n<<<\n${source}\n>>>\n\n`
      + 'Return {"summary":"3-5 sentences","key_points":["..."],"revision_questions":[{"question":"...","answer":"..."}]} '
      + 'with 4-8 key points and 3-6 revision questions whose answers are stated in the notes. '
      + 'Write in the same language as the notes.' },
  ], { temperature: 0.1, maxTokens: 1500, json: true });
  const parsed = hf.parseJsonObject(content) || {};
  let dropped = 0;
  const keep = (s) => {
    const ok = typeof s === 'string' && s.trim() && groundedShare(s, vocab) >= GROUNDED;
    if (!ok && typeof s === 'string' && s.trim()) dropped += 1;
    return ok;
  };
  const summary = splitSentences(parsed.summary).filter(keep).join(' ');
  const keyPoints = (Array.isArray(parsed.key_points) ? parsed.key_points : []).map(String).filter(keep).slice(0, 8);
  const questions = (Array.isArray(parsed.revision_questions) ? parsed.revision_questions : [])
    .filter((q) => q && typeof q.question === 'string' && typeof q.answer === 'string')
    .filter((q) => keep(q.answer))
    .map((q) => ({ question: q.question.trim(), answer: q.answer.trim() }))
    .slice(0, 6);
  return { summary, key_points: keyPoints, revision_questions: questions, dropped, provider: 'huggingface', model: hf.chatModel() };
}

// Heuristic mapping from embedding similarity to marks. These thresholds are
// not learned from labelled grades (none exist yet), which is why every grade
// is a suggestion and mid-range similarities are flagged for manual review.
const SIM_FLOOR = 0.25;
const SIM_FULL = 0.8;
const REVIEW_LOW = 0.4;
const REVIEW_HIGH = 0.7;

const roundHalf = (v) => Math.round(v * 2) / 2;

/**
 * Semantic evaluation of one answer against the teacher's answer key.
 * @returns {{suggested_marks, max_marks, similarity, keyword_coverage, matched_keywords,
 *            missing_keywords, confidence, needs_review, review_reasons, feedback, method}}
 */
async function gradeAnswer({ question = '', answerKey = '', keywords = [], maxMarks, studentAnswer = '' }) {
  const max = Number(maxMarks);
  const answer = String(studentAnswer || '').trim();
  const key = String(answerKey || '').trim() || keywords.join(', ');
  const answerWords = new Set(contentWords(answer));
  const kws = keywords.map((k) => String(k).trim()).filter(Boolean);
  const matched = kws.filter((k) => contentWords(k).some((w) => answerWords.has(w)));
  const coverage = kws.length ? matched.length / kws.length : null;
  const reasons = [];

  if (contentWords(answer).length < 3) {
    return { suggested_marks: 0, max_marks: max, similarity: null, keyword_coverage: coverage,
      matched_keywords: matched, missing_keywords: kws.filter((k) => !matched.includes(k)),
      confidence: 'low', needs_review: true, review_reasons: ['The scanned answer is too short or unreadable.'],
      feedback: 'Very little text was read from this answer. Please check the scan.', method: 'semantic' };
  }

  const [similarity] = await hf.similarity(answer, [key]);
  const score = Math.max(0, Math.min(1, (similarity - SIM_FLOOR) / (SIM_FULL - SIM_FLOOR)));
  const suggested = roundHalf(max * score);
  if (similarity >= REVIEW_LOW && similarity <= REVIEW_HIGH) reasons.push('The answer only partly matches the answer key.');
  if (coverage !== null && Math.abs(coverage - score) > 0.5) reasons.push('Keyword coverage and meaning similarity disagree.');
  if (contentWords(answer).length < 8) reasons.push('The answer is very short.');
  const confidence = reasons.length ? 'low' : (similarity >= 0.85 || similarity <= 0.25 ? 'high' : 'medium');

  let feedback = null;
  try {
    const content = await hf.chat([
      { role: 'system', content: 'You are a fair school examiner. Compare the student answer with the answer key only. '
        + 'Do not award marks. Reply in at most 3 short sentences: what is correct, and which key-point is missing.' },
      { role: 'user', content: `Question: ${question}\nAnswer key: ${key}\nStudent answer: ${answer.slice(0, 3000)}` },
    ], { temperature: 0.1, maxTokens: 200 });
    feedback = content.trim().slice(0, 600);
  } catch (_) {
    feedback = null; // marks still come from similarity; feedback falls back below
  }
  if (!feedback) {
    const missing = kws.filter((k) => !matched.includes(k));
    feedback = missing.length ? `Key points not found in the answer: ${missing.join(', ')}.` : 'The answer covers the expected key points.';
  }
  return { suggested_marks: suggested, max_marks: max, similarity: Math.round(similarity * 1000) / 1000,
    keyword_coverage: coverage === null ? null : Math.round(coverage * 100) / 100,
    matched_keywords: matched, missing_keywords: kws.filter((k) => !matched.includes(k)),
    confidence, needs_review: reasons.length > 0, review_reasons: reasons, feedback, method: 'semantic' };
}

module.exports = { summarize, gradeAnswer, contentWords, groundedShare, splitSentences };
