/**
 * AI text pipelines (OCR, summarization, semantic grading) and the shared
 * provider layer. The provider is mocked at fetch level: these tests prove
 * what the backend does with model output — grounding, validation, retries,
 * confidence, error codes, no-token behaviour — not the models' quality
 * (that is covered by the live check in scripts/ai-live-check.js).
 */
const request = require('supertest');
const jwt = require('jsonwebtoken');

const ok = (body) => ({ ok: true, status: 200, json: async () => body, headers: { get: () => null } });
const fail = (status, retryAfter = null) => ({ ok: false, status, json: async () => ({}), headers: { get: () => retryAfter } });
const chatReply = (content) => ok({ choices: [{ message: { content } }] });
const isGemini = (url) => url.startsWith('https://generativelanguage.googleapis.com/');

describe('AI text pipelines', () => {
  const originalFetch = global.fetch;
  const originalEnv = { ...process.env };
  beforeEach(() => {
    delete process.env.AI_API_KEY; delete process.env.AI_GATEWAY_API_KEY; delete process.env.GEMINI_API_KEY;
    process.env.AI_API_KEY = 'gsk_test';
    process.env.AI_RETRIES = '1';
  });
  afterEach(() => {
    global.fetch = originalFetch;
    process.env = { ...originalEnv };
    jest.resetModules();
  });

  const load = () => require('../src/services/aiTextService');
  const hf = () => require('../src/services/aiClient');

  describe('provider layer', () => {
    it('maps a timeout to AI_TIMEOUT with a friendly message (AUD-1)', async () => {
      process.env.AI_TIMEOUT_MS = '20'; process.env.AI_RETRIES = '0';
      global.fetch = jest.fn((url, { signal }) => new Promise((resolve, reject) => {
        signal.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')));
      }));
      await expect(hf().chat([{ role: 'user', content: 'hi' }]))
        .rejects.toMatchObject({ code: 'AI_TIMEOUT', status: 504, message: 'Request timed out, please try again.' });
    });

    it('maps HTTP 413 to DOCUMENT_TOO_LARGE without retrying (AUD-2)', async () => {
      global.fetch = jest.fn(async () => fail(413));
      await expect(hf().chat([{ role: 'user', content: 'hi' }])).rejects.toMatchObject({ code: 'DOCUMENT_TOO_LARGE', status: 413 });
      expect(global.fetch).toHaveBeenCalledTimes(1);
    });

    it('uses served default models and sends the token only as a bearer header', async () => {
      global.fetch = jest.fn(async () => chatReply('hello'));
      expect(await hf().chat([{ role: 'user', content: 'hi' }])).toBe('hello');
      const [url, options] = global.fetch.mock.calls[0];
      expect(url).toBe('https://api.groq.com/openai/v1/chat/completions');
      expect(options.headers.Authorization).toBe('Bearer gsk_test');
      expect(JSON.parse(options.body).model).toBe('openai/gpt-oss-120b');
      // No Hugging Face anywhere; without Gemini there is no server-side vision.
      expect(hf().describe()).toMatchObject({ provider: 'groq', vision_model: null });
      expect(hf().hasVision()).toBe(false);
    });

    it('retries a rate-limited or overloaded request, then succeeds', async () => {
      global.fetch = jest.fn().mockResolvedValueOnce(fail(503, '0')).mockResolvedValueOnce(chatReply('fine'));
      expect(await hf().chat([{ role: 'user', content: 'x' }])).toBe('fine');
      expect(global.fetch).toHaveBeenCalledTimes(2);
    });

    describe('Groq + Gemini routing', () => {
      beforeEach(() => {
        delete process.env.HF_API_TOKEN;
        process.env.AI_API_KEY = 'gsk_test';
        process.env.GEMINI_API_KEY = 'gem_test';
        process.env.GEMINI_MODEL = 'gemini-test-flash';
      });

      it('uses Groq first, with its own key, model and low reasoning effort', async () => {
        global.fetch = jest.fn(async () => chatReply('hi'));
        const meta = {};
        expect(await hf().chat([{ role: 'user', content: 'x' }], { meta })).toBe('hi');
        const [url, o] = global.fetch.mock.calls[0];
        expect(url).toBe('https://api.groq.com/openai/v1/chat/completions');
        expect(o.headers.Authorization).toBe('Bearer gsk_test');
        expect(JSON.parse(o.body)).toMatchObject({ model: 'openai/gpt-oss-120b', reasoning_effort: 'low' });
        expect(meta).toEqual({ provider: 'groq', model: 'openai/gpt-oss-120b' });
        expect(hf().describe().providers).toEqual([{ name: 'groq', model: 'openai/gpt-oss-120b' }, { name: 'gemini', model: 'gemini-test-flash' }]);
      });

      it.each([[429, 'rate limit'], [413, 'too large'], [503, 'outage']])('falls back to Gemini on Groq %s (%s)', async (status) => {
        global.fetch = jest.fn(async (url) => (isGemini(url) ? chatReply('from gemini') : fail(status)));
        const meta = {};
        expect(await hf().chat([{ role: 'user', content: 'x' }], { meta })).toBe('from gemini');
        expect(meta.provider).toBe('gemini');
        const [url, o] = global.fetch.mock.calls.at(-1);
        expect(url).toBe('https://generativelanguage.googleapis.com/v1beta/openai/chat/completions');
        expect(o.headers.Authorization).toBe('Bearer gem_test');
        expect(JSON.parse(o.body).model).toBe('gemini-test-flash');
      });

      it('falls back to Gemini when Groq times out', async () => {
        process.env.AI_TIMEOUT_MS = '30'; process.env.AI_RETRIES = '0';
        global.fetch = jest.fn((url, { signal }) => (isGemini(url) ? Promise.resolve(chatReply('late but here'))
          : new Promise((resolve, reject) => { signal.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError'))); })));
        expect(await hf().chat([{ role: 'user', content: 'x' }])).toBe('late but here');
      });

      it('sends long documents straight to Gemini and rejects what no provider accepts', async () => {
        global.fetch = jest.fn(async () => chatReply('long ok'));
        await hf().chat([{ role: 'user', content: 'word '.repeat(9000) }]);
        expect(isGemini(global.fetch.mock.calls[0][0])).toBe(true);
        expect(global.fetch).toHaveBeenCalledTimes(1);
        delete process.env.GEMINI_API_KEY;
        await expect(hf().chat([{ role: 'user', content: 'word '.repeat(9000) }])).rejects.toMatchObject({ code: 'DOCUMENT_TOO_LARGE', status: 413 });
      });

      it('reads Groq rate-limit headers and sends the next request to Gemini instead of waiting', async () => {
        expect(hf().parseDuration('2m59.56s')).toBe(179560);
        expect(hf().parseDuration('120ms')).toBe(120);
        const limited = { ok: true, status: 200, json: async () => ({ choices: [{ message: { content: 'groq' } }] }),
          headers: { get: (h) => ({ 'x-ratelimit-remaining-tokens': '40', 'x-ratelimit-reset-tokens': '45s' })[h] ?? null } };
        global.fetch = jest.fn(async (url) => (isGemini(url) ? chatReply('gemini') : limited));
        const client = hf();
        expect(await client.chat([{ role: 'user', content: 'x' }])).toBe('groq');
        expect(await client.chat([{ role: 'user', content: 'x' }])).toBe('gemini');
        expect(global.fetch).toHaveBeenCalledTimes(2);
      });

      it('with Groq alone, backs off on 429 using Retry-After and then succeeds', async () => {
        delete process.env.GEMINI_API_KEY;
        global.fetch = jest.fn().mockResolvedValueOnce(fail(429, '0')).mockResolvedValueOnce(chatReply('after wait'));
        expect(await hf().chat([{ role: 'user', content: 'x' }])).toBe('after wait');
        expect(global.fetch).toHaveBeenCalledTimes(2);
      });

      it('reports the last error when every provider fails', async () => {
        global.fetch = jest.fn(async (url) => (isGemini(url) ? fail(429, '0') : fail(503)));
        await expect(hf().chat([{ role: 'user', content: 'x' }])).rejects.toMatchObject({ code: 'AI_RATE_LIMITED' });
      });
    });

    it('does not retry or fall back on auth and quota errors', async () => {
      global.fetch = jest.fn(async () => fail(402));
      await expect(hf().chat([{ role: 'user', content: 'x' }])).rejects.toMatchObject({ code: 'AI_QUOTA', status: 503 });
      expect(global.fetch).toHaveBeenCalledTimes(1);
      global.fetch = jest.fn(async () => fail(401));
      await expect(hf().chat([{ role: 'user', content: 'x' }])).rejects.toMatchObject({ code: 'AI_AUTH' });
      expect(global.fetch).toHaveBeenCalledTimes(1);
    });

    it('repairs one malformed JSON reply and rejects a second one', async () => {
      global.fetch = jest.fn().mockResolvedValueOnce(chatReply('not json')).mockResolvedValueOnce(chatReply('```json\n{"a":1}\n```'));
      expect(await hf().chatJson([{ role: 'user', content: 'x' }], (o) => (o.a === 1 ? [] : ['a must be 1']))).toEqual({ a: 1 });
      global.fetch = jest.fn(async () => chatReply('{"a":2}'));
      await expect(hf().chatJson([{ role: 'user', content: 'x' }], (o) => (o.a === 1 ? [] : ['a must be 1'])))
        .rejects.toMatchObject({ code: 'AI_INVALID' });
    });

    it('turns no-break spaces and hyphens into plain ones so dates match the source', async () => {
      global.fetch = jest.fn(async () => chatReply('On 20 November 1985 First‑Come'));
      expect(await hf().chat([{ role: 'user', content: 'x' }])).toBe('On 20 November 1985 First-Come');
    });

    it('strips reasoning blocks from replies', async () => {
      global.fetch = jest.fn(async () => chatReply('<think>hmm</think>{"a":1}'));
      expect(await hf().chatJson([{ role: 'user', content: 'x' }], () => [])).toEqual({ a: 1 });
    });
  });

  describe('text cleaning and readability', () => {
    it('re-joins hyphenated words, drops symbol noise and running headers, keeps lines apart', () => {
      const { cleanText } = load();
      const raw = 'Govt. College Calendar\nThe exami-\nnation starts on 12 March 2026.\n|| ~~ ._ ,, ||\n'
        + 'Govt. College Calendar\nSpring break: 20–24 March\nGovt. College Calendar\nGovt. College Calendar';
      const out = cleanText(raw);
      expect(out).toContain('The examination starts on 12 March 2026.');
      expect(out).not.toContain('~~');
      expect(out).toContain('Spring break: 20-24 March');
      expect(out.split('\n').filter((l) => l === 'Govt. College Calendar')).toHaveLength(2);
    });

    it('rejects gibberish and near-empty text, accepts real notes', () => {
      const { readability } = load();
      expect(readability('xq zzk ### 0O0 l1l |||').readable).toBe(false);
      expect(readability('Photosynthesis.').readable).toBe(false);
      expect(readability('Photosynthesis happens in chloroplasts. Plants use sunlight, water and carbon dioxide to make glucose '
        + 'and oxygen. Chlorophyll absorbs red and blue light strongly.').readable).toBe(true);
    });
  });

  describe('OCR', () => {
    it('returns the cleaned transcription and reports blank images as unreadable', async () => {
      process.env.GEMINI_API_KEY = 'gem_test'; process.env.GEMINI_MODEL = 'gemini-test-flash';
      global.fetch = jest.fn(async () => chatReply('Annual Calendar 2026\nMid-term exams: 2 March 2026\nResult day: 30 March 2026'));
      const r = await load().ocrImage('data:image/png;base64,AAAA');
      expect(r).toMatchObject({ readable: true, model: 'gemini-test-flash' });
      expect(r.text).toContain('Mid-term exams: 2 March 2026');
      const [url, options] = global.fetch.mock.calls[0];
      expect(url).toBe('https://generativelanguage.googleapis.com/v1beta/openai/chat/completions');
      expect(options.headers.Authorization).toBe('Bearer gem_test');
      const body = JSON.parse(options.body);
      expect(body.model).toBe('gemini-test-flash');
      expect(body.messages[0].content[1]).toEqual({ type: 'image_url', image_url: { url: 'data:image/png;base64,AAAA' } });
      global.fetch = jest.fn(async () => chatReply('NO_READABLE_TEXT'));
      expect(await load().ocrImage('data:image/png;base64,AAAA')).toMatchObject({ text: '', readable: false });
    });
  });

  describe('long documents', () => {
    const para = (i) => `Chapter ${i}. The operating system manages memory, processes and files for program number ${i}. `
      + 'It schedules the processor between programs and keeps track of every file on the disk. ';
    const LONG = Array.from({ length: 140 }, (_, i) => para(i + 1)).join('\n\n'); // ~25k chars
    const summary = JSON.stringify({ title: 'Operating system chapters', short_summary: 'The operating system manages memory, processes and files.',
      detailed_summary: ['The operating system schedules the processor between programs.'], key_points: ['It keeps track of every file on the disk.'] });
    beforeEach(() => { delete process.env.HF_API_TOKEN; process.env.AI_API_KEY = 'gsk_test'; });

    it('with Groq alone, extracts key content chunk by chunk (one at a time), then summarizes', async () => {
      let active = 0; let maxActive = 0;
      global.fetch = jest.fn(async (url, o) => {
        active += 1; maxActive = Math.max(maxActive, active);
        await new Promise((r) => setTimeout(r, 5));
        active -= 1;
        const prompt = JSON.parse(o.body).messages.at(-1).content;
        return chatReply(prompt.startsWith('Part ') ? 'The operating system manages memory, processes and files.' : summary);
      });
      const r = await load().summarize(LONG);
      const prompts = global.fetch.mock.calls.map(([, o]) => JSON.parse(o.body).messages.at(-1).content);
      expect(prompts.filter((p) => p.startsWith('Part ')).length).toBeGreaterThanOrEqual(2);
      expect(prompts.at(-1)).toContain('Return exactly this JSON shape');
      for (const [, o] of global.fetch.mock.calls) expect(hf().estimateTokens(o.body)).toBeLessThan(7500);
      expect(maxActive).toBe(1);
      expect(r).toMatchObject({ condensed: true, truncated: false, key_points: ['It keeps track of every file on the disk.'] });
    });

    it('with Gemini, reads the whole long document in one request', async () => {
      process.env.GEMINI_API_KEY = 'gem_test';
      global.fetch = jest.fn(async () => chatReply(summary));
      const r = await load().summarize(LONG);
      expect(global.fetch).toHaveBeenCalledTimes(1);
      expect(global.fetch.mock.calls[0][0]).toContain('generativelanguage.googleapis.com');
      expect(r).toMatchObject({ condensed: false, provider: 'gemini' });
    });

    it('rejects documents above the size cap with a friendly DOCUMENT_TOO_LARGE message', async () => {
      global.fetch = jest.fn();
      const huge = Array.from({ length: 300 }, (_, i) => para(i)).join('\n\n');
      await expect(load().summarize(huge)).rejects.toMatchObject({ status: 413, code: 'DOCUMENT_TOO_LARGE',
        message: expect.stringMatching(/^Document too large \(.*characters\)\. Please upload at most about 15 pages/) });
      expect(global.fetch).not.toHaveBeenCalled();
    });
  });

  describe('summarize', () => {
    const NOTES = 'Photosynthesis happens in chloroplasts. Plants use sunlight, water and carbon dioxide '
      + 'to make glucose. Oxygen is released as a by-product. Chlorophyll absorbs mostly red and blue light. '
      + 'The light reactions take place in the thylakoid membranes on 21 June every year in the experiment.';
    const reply = {
      title: 'Photosynthesis in chloroplasts',
      short_summary: 'Plants make glucose from sunlight, water and carbon dioxide in chloroplasts. '
        + 'Einstein discovered photosynthesis in Germany during 1905.',
      detailed_summary: ['Photosynthesis happens in chloroplasts. Oxygen is released as a by-product.'],
      key_points: ['Oxygen is released as a by-product.', 'Photosynthesis evolved three billion years ago in cyanobacteria.'],
      exam_notes: ['Chlorophyll absorbs red and blue light.'],
      definitions: [{ term: 'Chlorophyll', definition: 'The pigment that absorbs mostly red and blue light.' },
        { term: 'Mitochondria', definition: 'Powerhouse of the cell producing ATP energy molecules.' }],
      dates: [{ date: '21 June', detail: 'The light reactions experiment takes place.' },
        { date: '4 July 1776', detail: 'Independence declared in America.' }],
      questions: [{ question: 'Where does photosynthesis happen?', answer: 'In chloroplasts.' },
        { question: 'Who discovered it?', answer: 'Albert Einstein in Berlin.' }],
    };

    it('returns every section, keeping only content supported by the document', async () => {
      global.fetch = jest.fn(async () => chatReply(JSON.stringify(reply)));
      const r = await load().summarize(NOTES, { fileName: 'bio.pdf' });
      expect(r.title).toBe('Photosynthesis in chloroplasts');
      expect(r.short_summary).toBe('Plants make glucose from sunlight, water and carbon dioxide in chloroplasts.');
      expect(r.detailed_summary).toHaveLength(1);
      expect(r.key_points).toEqual(['Oxygen is released as a by-product.']);
      expect(r.exam_notes).toEqual(['Chlorophyll absorbs red and blue light.']);
      expect(r.definitions.map((d) => d.term)).toEqual(['Chlorophyll']);
      // Only dates written in the document survive.
      expect(r.dates).toEqual([{ date: '21 June', detail: 'The light reactions experiment takes place.' }]);
      expect(r.questions).toEqual([{ question: 'Where does photosynthesis happen?', answer: 'In chloroplasts.' }]);
      // Old app versions read these.
      expect(r.summary).toBe(r.short_summary);
      expect(r.revision_questions).toEqual(r.questions);
      expect(r.dropped).toBe(5);
      expect(JSON.parse(global.fetch.mock.calls[0][1].body).messages[1].content).toContain('"bio.pdf"');
    });

    it('never calls the model for an unreadable document', async () => {
      global.fetch = jest.fn();
      await expect(load().summarize('xq zzk ### 0O0 l1l ||| ~~~ ._. qq')).rejects.toMatchObject({ code: 'UNREADABLE', status: 422 });
      expect(global.fetch).not.toHaveBeenCalled();
    });

    it('fails clearly when nothing the model wrote is supported', async () => {
      global.fetch = jest.fn(async () => chatReply(JSON.stringify({ short_summary: 'Einstein discovered gravity in 1905 in Berlin.',
        detailed_summary: [], key_points: ['Quantum physics changed the world.'] })));
      await expect(load().summarize(NOTES)).rejects.toMatchObject({ code: 'AI_EMPTY' });
    });

    it('grounds Urdu text by its own script', () => {
      const { groundedShare, contentWords } = load();
      const vocab = new Set(contentWords('پودے سورج کی روشنی سے خوراک بناتے ہیں۔'));
      expect(groundedShare('پودے روشنی سے خوراک بناتے ہیں', vocab)).toBeGreaterThanOrEqual(0.6);
      expect(groundedShare('کمپیوٹر بجلی استعمال کرتا ہے', vocab)).toBeLessThan(0.6);
    });
  });

  describe('gradeAnswer', () => {
    const input = { question: 'Explain the importance of operating systems.',
      answerKey: 'An operating system manages computer hardware and software resources.',
      keywords: ['hardware', 'software', 'resources'], maxMarks: 2 };
    // Groq answers with `evaluation`; Gemini (the optional cross-check) with `second`.
    const mock = (evaluation, second) => {
      global.fetch = jest.fn(async (url) => (isGemini(url)
        ? (second === null ? fail(500) : chatReply(JSON.stringify(second)))
        : chatReply(JSON.stringify(evaluation))));
    };
    const crossCheckOn = () => { process.env.GEMINI_API_KEY = 'gem_test'; process.env.AI_GRADE_CROSSCHECK = 'on'; };
    const full = { awarded_marks: 2, verdict: 'correct', correct_concepts: ['manages hardware', 'manages software/programs'],
      missing_concepts: [], incorrect_points: [], reasoning: 'Same idea in different words.', feedback: 'Good answer.' };

    it('labels a single-model grade honestly: medium confidence, teacher review', async () => {
      mock(full);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'The OS controls the computer\'s hardware and manages its programs.' });
      expect(r).toMatchObject({ suggested_marks: 2, verdict: 'correct', confidence: 'medium', confidence_basis: 'single-model',
        needs_review: true, manual_required: false, cross_check: null });
      expect(r.review_reasons.join(' ')).toContain('one AI model');
      expect(global.fetch).toHaveBeenCalledTimes(1);
      expect(global.fetch.mock.calls.some(([u]) => u.includes('huggingface'))).toBe(false);
    });

    it('gives full marks to the same concept in different words (OS example), confirmed by a second model', async () => {
      crossCheckOn();
      mock(full, { ...full, awarded_marks: 2 });
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'The OS controls the computer\'s hardware and manages its programs.' });
      expect(r).toMatchObject({ suggested_marks: 2, verdict: 'correct', confidence: 'high', confidence_basis: 'two-models', needs_review: false,
        manual_required: false, method: 'semantic', cross_check: { provider: 'gemini', marks: 2 } });
      expect(r.correct_concepts).toHaveLength(2);
      // Keyword coverage is shown but does not decide the marks (only "hardware" literally matches).
      expect(r.matched_keywords).toEqual(['hardware']);
      const prompt = JSON.parse(global.fetch.mock.calls.find(([u]) => u.endsWith('/chat/completions'))[1].body).messages[1].content;
      expect(prompt).toContain('Maximum marks: 2');
    });

    it('marks partial answers as partial and asks for review', async () => {
      mock({ ...full, awarded_marks: 1, verdict: 'partially_correct', missing_concepts: ['software resources'] }, 0.55);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'It controls the hardware parts like the CPU and memory of a computer.' });
      expect(r).toMatchObject({ suggested_marks: 1, verdict: 'partially_correct', confidence: 'medium', needs_review: true });
      expect(r.missing_concepts).toEqual(['software resources']);
    });

    it('requires manual grading when the two models disagree', async () => {
      crossCheckOn();
      mock(full, { ...full, awarded_marks: 0, verdict: 'incorrect' });
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'Windows is a popular product made by a large company in America.' });
      expect(r).toMatchObject({ confidence: 'low', manual_required: true, needs_review: true });
    });

    it('still grades with medium confidence when the cross-check is down', async () => {
      crossCheckOn();
      mock(full, null);
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'The OS controls the computer\'s hardware and manages its programs.' });
      expect(r).toMatchObject({ suggested_marks: 2, cross_check: null, confidence: 'medium', confidence_basis: 'single-model', needs_review: true });
    });

    it('rejects marks above the maximum instead of clamping a bad reply', async () => {
      global.fetch = jest.fn(async (url) => (isGemini(url) ? fail(500) : chatReply(JSON.stringify({ ...full, awarded_marks: 7 }))));
      await expect(load().gradeAnswer({ ...input, studentAnswer: 'The OS controls the computer hardware and programs.' }))
        .rejects.toMatchObject({ code: 'AI_INVALID' });
    });

    it('does not call the model for an unreadable answer', async () => {
      global.fetch = jest.fn();
      const r = await load().gradeAnswer({ ...input, studentAnswer: 'xx' });
      expect(r).toMatchObject({ suggested_marks: 0, manual_required: true, confidence: 'low' });
      expect(global.fetch).not.toHaveBeenCalled();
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
      delete process.env.AI_API_KEY;
      const app = appWith();
      expect((await request(app).post('/api/v2/ai/summarize').send({ text: 'x' })).statusCode).toBe(401);
      const status = await request(app).get('/api/v2/ai/status').set('Authorization', `Bearer ${token('STUDENT')}`);
      expect(status.body.data).toMatchObject({ summarize: false, grade: false, ocr: false, generate: false, provider: null, chat_model: null });
      expect((await request(app).post('/api/v2/ai/grade').set('Authorization', `Bearer ${token('STUDENT')}`)
        .send({ maxMarks: 5, answerKey: 'k', studentAnswer: 'a' })).statusCode).toBe(403);
      for (const [path, body] of [['/api/v2/ai/summarize', { text: 'Long enough notes about photosynthesis in green plants and their leaves.' }],
        ['/api/v2/ai/ocr', { image: 'data:image/png;base64,AAAA' }]]) {
        const r = await request(app).post(path).set('Authorization', `Bearer ${token('STUDENT')}`).send(body);
        expect(r.statusCode).toBe(501);
        expect(r.body.code).toBe('AI_NOT_CONFIGURED');
      }
    });

    it('validates input, passes AI error codes through and never echoes the token', async () => {
      const app = appWith();
      const auth = { Authorization: `Bearer ${token('TEACHER')}` };
      process.env.GEMINI_API_KEY = 'gem_test'; // OCR needs Gemini image input
      expect((await request(app).post('/api/v2/ai/summarize').set(auth).send({ text: 'short' })).statusCode).toBe(400);
      expect((await request(app).post('/api/v2/ai/grade').set(auth).send({ maxMarks: 5, studentAnswer: 'a' })).statusCode).toBe(400);
      expect((await request(app).post('/api/v2/ai/ocr').set(auth).send({ image: 'http://evil/x.png' })).statusCode).toBe(400);

      global.fetch = jest.fn(async () => chatReply(JSON.stringify({ title: 'Plants', short_summary: 'Plants make food in their leaves.',
        detailed_summary: ['Plants make food in their leaves using sunlight.'], key_points: ['The leaves are green because of chlorophyll.'] })));
      const notes = 'Plants make food in their leaves using sunlight. The leaves are green because of chlorophyll. '
        + 'Roots absorb water and minerals from the soil for the whole plant.';
      const r = await request(app).post('/api/v2/ai/summarize').set(auth).send({ text: notes, fileName: 'plants.png' });
      expect(r.statusCode).toBe(200);
      expect(r.body.data).toMatchObject({ short_summary: 'Plants make food in their leaves.', provider: 'groq' });
      expect(JSON.stringify(r.body)).not.toContain('gsk_test');

      const unreadable = await request(app).post('/api/v2/ai/summarize').set(auth).send({ text: 'xq zzk ### 0O0 l1l ||| ~~~ ._. qq ### ~~ zz' });
      expect(unreadable.statusCode).toBe(422);
      expect(unreadable.body.code).toBe('UNREADABLE');

      global.fetch = jest.fn(async () => fail(429, '0'));
      const limited = await request(app).post('/api/v2/ai/summarize').set(auth).send({ text: notes });
      expect(limited.statusCode).toBe(429);
      expect(limited.body.code).toBe('AI_RATE_LIMITED');
    });
  });
});
