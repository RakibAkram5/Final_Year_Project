/**
 * /api/v2/ai — AI text tools on the shared provider layer (aiClient).
 *
 *   GET  /ai/status     which AI capabilities and models this server has (no secrets)
 *   POST /ai/ocr        text of one image / scanned page (vision model)
 *   POST /ai/summarize  structured, grounded study summary
 *   POST /ai/grade      semantic grading suggestion (teacher/admin)
 *
 * 501 AI_NOT_CONFIGURED when no token is set: the client then uses its offline
 * algorithms and labels the result as offline. Other failures keep their code
 * (UNREADABLE, AI_RATE_LIMITED, AI_QUOTA, AI_TIMEOUT, AI_INVALID, …) so the app
 * can say what happened instead of showing an invented result.
 */
const { z } = require('zod');
const hf = require('../services/aiClient');
const aiQuestionService = require('../services/aiQuestionService');
const aiText = require('../services/aiTextService');

const notConfigured = (res, what = 'AI processing') => res.status(501).json({
  success: false, code: 'AI_NOT_CONFIGURED', message: `${what} is not enabled on this server.`,
});

/** Sends an AI error with its code; anything without a status is a real server error. */
const sendAiError = (res, next, err) => {
  if (!err.status) return next(err);
  if (err.status === 501) return notConfigured(res);
  return res.status(err.status).json({ success: false, code: err.code || 'AI_ERROR', message: err.message || 'The AI service failed.' });
};

const status = (req, res) => res.json({ success: true, data: {
  summarize: hf.isConfigured(),
  grade: hf.isConfigured(),
  semantic_similarity: false, // removed (needed paid Hugging Face credits); kept for older apps
  grade_cross_check: String(process.env.AI_GRADE_CROSSCHECK || '').toLowerCase() === 'on' && hf.chatProviders().length > 1,
  ocr: hf.hasVision(),
  generate: aiQuestionService.isConfigured(),
  max_document_chars: hf.isConfigured() ? aiText.maxDocumentChars() : null,
  ...hf.describe(),
} });

// ~1.1 MB of base64 ≈ an 800 kB JPEG: a 200-dpi A4 page or a phone photo after the app's re-encode.
const ocrBody = z.object({
  image: z.string().regex(/^data:image\/(png|jpe?g|webp);base64,[A-Za-z0-9+/=]+$/, 'Send the image as a PNG, JPEG or WebP data URL.')
    .max(1_400_000, 'The image is too large; send at most about 1 MB.'),
});

const ocr = async (req, res, next) => {
  try {
    if (!hf.hasVision()) return notConfigured(res, 'AI text recognition');
    const body = ocrBody.safeParse(req.body || {});
    if (!body.success) return res.status(400).json({ success: false, message: body.error.issues[0].message });
    return res.json({ success: true, data: await aiText.ocrImage(body.data.image) });
  } catch (err) {
    return sendAiError(res, next, err);
  }
};

const summarizeBody = z.object({
  text: z.string().trim().min(40, 'Provide at least a few sentences of text.').max(400000),
  language: z.enum(['auto', 'en', 'ur']).default('auto'),
  fileName: z.string().trim().max(200).optional(),
});

const summarize = async (req, res, next) => {
  try {
    if (!hf.isConfigured()) return notConfigured(res, 'AI summarization');
    const body = summarizeBody.safeParse(req.body || {});
    if (!body.success) return res.status(400).json({ success: false, message: body.error.issues[0].message });
    const result = await aiText.summarize(body.data.text, { language: body.data.language, fileName: body.data.fileName });
    return res.json({ success: true, data: result });
  } catch (err) {
    return sendAiError(res, next, err);
  }
};

const gradeBody = z.object({
  question: z.string().max(2000).default(''),
  answerKey: z.string().max(5000).default(''),
  keywords: z.array(z.string().max(100)).max(30).default([]),
  maxMarks: z.number().positive().max(100),
  studentAnswer: z.string().max(10000).default(''),
}).refine((b) => b.answerKey.trim() || b.keywords.length, { message: 'An answer key or grading keywords are required.' });

const grade = async (req, res, next) => {
  try {
    if (!hf.isConfigured()) return notConfigured(res, 'Semantic AI grading');
    const body = gradeBody.safeParse(req.body || {});
    if (!body.success) return res.status(400).json({ success: false, message: body.error.issues[0].message });
    return res.json({ success: true, data: await aiText.gradeAnswer(body.data) });
  } catch (err) {
    return sendAiError(res, next, err);
  }
};

module.exports = { status, ocr, summarize, grade, sendAiError };
