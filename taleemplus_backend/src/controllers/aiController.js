/**
 * /api/v2/ai — optional Hugging Face text tools.
 *
 *   GET  /ai/status     which AI capabilities this server has (no secrets)
 *   POST /ai/summarize  grounded summary, key points, revision questions
 *   POST /ai/grade      semantic grading suggestion (teacher/admin)
 *
 * 501 AI_NOT_CONFIGURED when HF_API_TOKEN is absent: the client then uses its
 * offline algorithms and labels the result as offline.
 */
const { z } = require('zod');
const hf = require('../services/hfClient');
const aiQuestionService = require('../services/aiQuestionService');
const aiText = require('../services/aiTextService');

const notConfigured = (res) => res.status(501).json({
  success: false, code: 'AI_NOT_CONFIGURED', message: 'AI processing is not enabled on this server.',
});
const upstream = (res, err) => res.status(err.status === 503 ? 503 : 502).json({
  success: false, code: 'AI_ERROR', message: err.message || 'The AI service failed.',
});

const status = (req, res) => res.json({ success: true, data: {
  summarize: hf.isConfigured(),
  grade: hf.isConfigured(),
  generate: aiQuestionService.isConfigured(),
  provider: hf.isConfigured() ? 'huggingface' : (aiQuestionService.provider() || null),
} });

const summarizeBody = z.object({
  text: z.string().trim().min(40, 'Provide at least a few sentences of text.').max(20000),
  language: z.enum(['auto', 'en', 'ur']).default('auto'),
});

const summarize = async (req, res, next) => {
  try {
    if (!hf.isConfigured()) return notConfigured(res);
    const body = summarizeBody.safeParse(req.body || {});
    if (!body.success) return res.status(400).json({ success: false, message: body.error.issues[0].message });
    const result = await aiText.summarize(body.data.text, { language: body.data.language });
    if (!result.summary && !result.key_points.length) {
      return res.status(502).json({ success: false, code: 'AI_EMPTY', message: 'The AI produced no grounded summary.' });
    }
    return res.json({ success: true, data: result });
  } catch (err) {
    if (err.status) return upstream(res, err);
    return next(err);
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
    if (!hf.isConfigured()) return notConfigured(res);
    const body = gradeBody.safeParse(req.body || {});
    if (!body.success) return res.status(400).json({ success: false, message: body.error.issues[0].message });
    return res.json({ success: true, data: await aiText.gradeAnswer(body.data) });
  } catch (err) {
    if (err.status) return upstream(res, err);
    return next(err);
  }
};

module.exports = { status, summarize, grade };
