/**
 * Hugging Face text tools. Hugging Face itself is mocked at fetch level: these
 * tests prove what the backend does with model output (grounding, review
 * flags, provider choice, no-token behaviour), not the model's quality.
 */
const request = require('supertest');
const jwt = require('jsonwebtoken');

const ok = (body) => ({ ok: true, status: 200, json: async () => body });
const chatReply = (content) => ok({ choices: [{ message: { content } }] });

describe('Hugging Face text tools', () => {
  const originalFetch = global.fetch;
  const originalEnv = { ...process.env };
  afterEach(() => {
    global.fetch = originalFetch;
    process.env = { ...originalEnv };
    jest.resetModules();
  });

  const load = () => require('../src/services/aiTextService');

  describe('summarize (grounding)', () => {
    const NOTES = 'Photosynthesis happens in chloroplasts. Plants use sunlight, water and carbon dioxide '
      + 'to make glucose. Oxygen is released as a by-product. Chlorophyll absorbs mostly red and blue light.';

    it('keeps grounded output and drops sentences that are not supported by the notes', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async () => chatReply(JSON.stringify({
        summary: 'Plants make glucose from sunlight, water and carbon dioxide in chloroplasts. '
          + 'Einstein discovered photosynthesis in Germany during 1905.',
        key_points: ['Oxygen is released as a by-product.', 'Photosynthesis evolved three billion years ago in cyanobacteria.'],
        revision_questions: [
          { question: 'Where does photosynthesis happen?', answer: 'In chloroplasts.' },
          { question: 'Who discovered it?', answer: 'Albert Einstein in Berlin.' },
        ],
      })));
      const r = await load().summarize(NOTES);
      expect(r.summary).toBe('Plants make glucose from sunlight, water and carbon dioxide in chloroplasts.');
      expect(r.key_points).toEqual(['Oxygen is released as a by-product.']);
      expect(r.revision_questions).toEqual([{ question: 'Where does photosynthesis happen?', answer: 'In chloroplasts.' }]);
      expect(r.dropped).toBe(3);
      // Token goes only to Hugging Face, as a bearer header.
      const [url, options] = global.fetch.mock.calls[0];
      expect(url).toBe('https://router.huggingface.co/v1/chat/completions');
      expect(options.headers.Authorization).toBe('Bearer hf_test');
      expect(JSON.parse(options.body).messages[1].content).toContain(NOTES);
    });

    it('grounds Urdu text by its own script', () => {
      const { groundedShare, contentWords } = load();
      const vocab = new Set(contentWords('پودے سورج کی روشنی سے خوراک بناتے ہیں۔'));
      expect(groundedShare('پودے روشنی سے خوراک بناتے ہیں', vocab)).toBeGreaterThanOrEqual(0.6);
      expect(groundedShare('کمپیوٹر بجلی استعمال کرتا ہے', vocab)).toBeLessThan(0.6);
    });
  });

  describe('gradeAnswer', () => {
    const mockHf = (similarity, feedback = 'Mentions chloroplasts; misses oxygen.') => {
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async (url) => (url.includes('/hf-inference/models/')
        ? ok([similarity])
        : chatReply(feedback)));
    };
    const input = { question: 'Describe photosynthesis.', answerKey: 'Plants use sunlight to make glucose and release oxygen.',
      keywords: ['sunlight', 'glucose', 'oxygen'], maxMarks: 5 };

    it('maps a strong semantic match to high marks with high confidence', async () => {
      mockHf(0.9);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'Green plants turn sunlight into glucose food and give out oxygen gas.' });
      expect(r).toMatchObject({ suggested_marks: 5, similarity: 0.9, confidence: 'high', needs_review: false, method: 'semantic',
        matched_keywords: ['sunlight', 'glucose', 'oxygen'] });
      expect(r.feedback).toBe('Mentions chloroplasts; misses oxygen.');
    });

    it('flags partial matches for manual review', async () => {
      mockHf(0.55);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'Plants need sunlight and water to grow tall and green leaves.' });
      expect(r.needs_review).toBe(true);
      expect(r.review_reasons).toContain('The answer only partly matches the answer key.');
      expect(r.suggested_marks).toBe(2.5);
      expect(r.missing_keywords).toEqual(['glucose', 'oxygen']);
    });

    it('does not call the model for an unreadable answer', async () => {
      mockHf(0.9);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'xx' });
      expect(r).toMatchObject({ suggested_marks: 0, needs_review: true, confidence: 'low' });
      expect(global.fetch).not.toHaveBeenCalled();
    });

    it('falls back to keyword feedback when the feedback call fails', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async (url) => (url.includes('/hf-inference/')
        ? ok([0.86]) : { ok: false, status: 500, json: async () => ({}) }));
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'Plants use sunlight to make glucose for energy every day.' });
      expect(r.feedback).toBe('Key points not found in the answer: oxygen.');
      expect(r.suggested_marks).toBe(5);
    });
  });

  describe('exam question provider', () => {
    it('uses Hugging Face when only HF_API_TOKEN is set and grounds questions in the source', async () => {
      delete process.env.AI_API_KEY; delete process.env.AI_GATEWAY_API_KEY;
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async () => chatReply(JSON.stringify({ items: [
        { type: 'short', text: 'Define force.', answer: 'Mass times acceleration.' },
      ] })));
      const svc = require('../src/services/aiQuestionService');
      expect(svc.provider()).toBe('huggingface');
      const items = await svc.generateItems({ subject: 'Physics', sourceText: 'Force equals mass times acceleration.' });
      expect(items).toHaveLength(1);
      const body = JSON.parse(global.fetch.mock.calls[0][1].body);
      expect(body.model).toBe('Qwen/Qwen2.5-7B-Instruct');
      expect(body.messages[1].content).toContain('Force equals mass times acceleration.');
    });

    it('keeps the existing gateway when AI_API_KEY is set', () => {
      process.env.AI_API_KEY = 'gw'; process.env.HF_API_TOKEN = 'hf_test';
      expect(require('../src/services/aiQuestionService').provider()).toBe('gateway');
    });
  });

  describe('/api/v2/ai routes', () => {
    const token = (role) => jwt.sign({ userId: `u-${role}`, role, academyId: 'acad' }, process.env.JWT_SECRET, { expiresIn: '5m' });
    const appWith = () => {
      jest.resetModules();
      // Authenticated user lookup is mocked so these route tests need no database.
      jest.doMock('../src/config/db', () => ({ user: { findUnique: async ({ where }) => ({
        id: where.id, role: where.id.slice(2), academyId: 'acad', accountStatus: 'ACTIVE', email: 'x@y.z', fullName: 'X' }) } }));
      return require('../src/app');
    };

    it('requires login, restricts grading to staff and returns 501 without a token', async () => {
      delete process.env.HF_API_TOKEN; delete process.env.AI_API_KEY; delete process.env.AI_GATEWAY_API_KEY;
      const app = appWith();
      expect((await request(app).post('/api/v2/ai/summarize').send({ text: 'x' })).statusCode).toBe(401);
      const status = await request(app).get('/api/v2/ai/status').set('Authorization', `Bearer ${token('STUDENT')}`);
      expect(status.body.data).toEqual({ summarize: false, grade: false, generate: false, provider: null });
      expect((await request(app).post('/api/v2/ai/grade').set('Authorization', `Bearer ${token('STUDENT')}`)
        .send({ maxMarks: 5, answerKey: 'k', studentAnswer: 'a' })).statusCode).toBe(403);
      const r = await request(app).post('/api/v2/ai/summarize').set('Authorization', `Bearer ${token('STUDENT')}`)
        .send({ text: 'Long enough notes about photosynthesis in green plants and their leaves.' });
      expect(r.statusCode).toBe(501);
      expect(r.body.code).toBe('AI_NOT_CONFIGURED');
    });

    it('validates input and serves grounded results when configured', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      const app = appWith();
      global.fetch = jest.fn(async () => chatReply(JSON.stringify({ summary: 'Plants make food in leaves.', key_points: [], revision_questions: [] })));
      const auth = { Authorization: `Bearer ${token('TEACHER')}` };
      expect((await request(app).post('/api/v2/ai/summarize').set(auth).send({ text: 'short' })).statusCode).toBe(400);
      expect((await request(app).post('/api/v2/ai/grade').set(auth).send({ maxMarks: 5, studentAnswer: 'a' })).statusCode).toBe(400);
      const r = await request(app).post('/api/v2/ai/summarize').set(auth)
        .send({ text: 'Plants make food in their leaves using sunlight. The leaves are green because of chlorophyll.' });
      expect(r.statusCode).toBe(200);
      expect(r.body.data).toMatchObject({ summary: 'Plants make food in leaves.', provider: 'huggingface' });
      // The token is never echoed to the client.
      expect(JSON.stringify(r.body)).not.toContain('hf_test');
    });
  });
});
