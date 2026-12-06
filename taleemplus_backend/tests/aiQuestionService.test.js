/**
 * AI exam-question generation: validation of model output (the provider is
 * mocked at fetch level).
 */
const ok = (body) => ({ ok: true, status: 200, json: async () => body, headers: { get: () => null } });
const chatReply = (content) => ok({ choices: [{ message: { content } }] });

describe('aiQuestionService', () => {
  const originalFetch = global.fetch;
  const originalEnv = { ...process.env };
  beforeEach(() => {
    delete process.env.AI_API_KEY; delete process.env.AI_GATEWAY_API_KEY; delete process.env.HF_API_TOKEN; delete process.env.GEMINI_API_KEY;
  });
  afterEach(() => {
    global.fetch = originalFetch;
    process.env = { ...originalEnv };
    jest.resetModules();
  });
  const load = () => require('../src/services/aiQuestionService');

  it('is disabled without a provider and enabled by AI_API_KEY (Groq) or GEMINI_API_KEY', () => {
    delete process.env.GEMINI_API_KEY;
    expect(load().isConfigured()).toBe(false);
    process.env.GEMINI_API_KEY = 'gem';
    expect(load().provider()).toBe('gemini');
    process.env.AI_API_KEY = 'gsk';
    expect(load().provider()).toBe('groq');
  });

  describe('sanitizeItems', () => {
    const mcq = (over = {}) => ({ type: 'mcq', text: 'What is the SI unit of force?', options: ['Newton', 'Joule', 'Watt', 'Pascal'],
      correctIndex: 0, explanation: 'Force is measured in newtons.', ...over });

    it('keeps a valid MCQ with its answer text and explanation', () => {
      const { items } = load().sanitizeItems([mcq()], 'mcq');
      expect(items[0]).toMatchObject({ options: ['Newton', 'Joule', 'Watt', 'Pascal'], correctIndex: 0, answer: 'Newton',
        explanation: 'Force is measured in newtons.' });
    });

    it('drops MCQs without a trustworthy answer key instead of guessing one', () => {
      const { items, dropped } = load().sanitizeItems([
        mcq({ correctIndex: 7 }), mcq({ correctIndex: 'b', text: 'Second?' }),
        mcq({ options: ['A', 'B', 'C'], text: 'Third?' }), mcq({ options: ['A', 'a', 'B', 'C'], text: 'Fourth?' }),
      ], 'mcq');
      expect(items).toEqual([]);
      expect(dropped).toEqual({ no_valid_answer: 2, bad_options: 2 });
    });

    it('drops exact and near-duplicate questions', () => {
      const { items, dropped } = load().sanitizeItems([
        mcq(), mcq({ text: 'What is the SI unit of force ?' }), mcq({ text: 'What is the SI unit used for force?' }),
      ], 'mcq');
      expect(items).toHaveLength(1);
      expect(dropped.duplicate).toBe(2);
    });

    it('requires model answers and balances long-question marking schemes to the marks', () => {
      const { items, dropped } = load().sanitizeItems([
        { type: 'long', text: 'Explain Newton\'s laws.', answer: 'First law ... second law ... third law ...',
          marking_scheme: [{ point: 'First law', marks: 2 }, { point: 'Second law', marks: 2 }, { point: 'Third law', marks: 2 }] },
        { type: 'long', text: 'Describe friction.', answer: '' },
      ], 'long', { marks: 8 });
      expect(dropped).toEqual({ no_answer: 1 });
      expect(items[0].markingScheme.reduce((s, x) => s + x.marks, 0)).toBe(8);
    });

    it('drops questions whose answers are not supported by the uploaded material', () => {
      const { contentWords } = require('../src/services/aiTextService');
      const vocab = new Set(contentWords('Force equals mass times acceleration. The unit of force is the newton.'));
      const { items, dropped } = load().sanitizeItems([
        { type: 'short', text: 'State the formula for force.', answer: 'Force equals mass times acceleration.' },
        { type: 'short', text: 'Who was Isaac Newton?', answer: 'An English mathematician born in Woolsthorpe in 1643.' },
      ], 'short', { vocab });
      expect(items.map((i) => i.text)).toEqual(['State the formula for force.']);
      expect(dropped).toEqual({ not_in_source: 1 });
    });
  });

  describe('generateItems', () => {
    const SOURCE = 'Force equals mass times acceleration. The unit of force is the newton. Friction opposes motion between '
      + 'surfaces in contact. Inertia is the tendency of a body to resist a change in its state of motion. '.repeat(2);

    it('generates each section in parallel, grounded in the source, and reports what was produced', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async (url, o) => {
        const prompt = JSON.parse(o.body).messages[1].content;
        if (prompt.includes('multiple-choice')) {
          return chatReply(JSON.stringify({ items: [
            { type: 'mcq', text: 'The unit of force is', options: ['newton', 'joule', 'watt', 'pascal'], correctIndex: 0,
              explanation: 'The unit of force is the newton.' }] }));
        }
        if (prompt.includes('short-answer')) {
          return chatReply(JSON.stringify({ items: [{ type: 'short', text: 'Define inertia.',
            answer: 'Inertia is the tendency of a body to resist a change in its state of motion.' }] }));
        }
        return chatReply(JSON.stringify({ items: [{ type: 'long', text: 'Explain force and friction.',
          answer: 'Force equals mass times acceleration. Friction opposes motion between surfaces in contact.',
          marking_scheme: [{ point: 'Force formula', marks: 3 }, { point: 'Friction', marks: 3 }] }] }));
      });
      const { items, report } = await load().generateItems({ subject: 'Physics', classLabel: '9th', difficulty: 'Mixed',
        mcqCount: 1, shortCount: 1, longCount: 1, marks: { mcq: 1, short: 2, long: 5 }, sourceText: SOURCE });
      expect(items.map((i) => i.type)).toEqual(['mcq', 'short', 'long']);
      expect(items[2].markingScheme.reduce((s, x) => s + x.marks, 0)).toBe(5);
      expect(report).toMatchObject({ requested: { mcq: 1, short: 1, long: 1 }, produced: { mcq: 1, short: 1, long: 1 },
        grounded_in_source: true, failed_types: [] });
      const prompts = global.fetch.mock.calls.map(([, o]) => JSON.parse(o.body).messages[1].content);
      expect(prompts.every((p) => p.includes('Force equals mass times acceleration.'))).toBe(true);
      expect(prompts.some((p) => p.includes('worth 5 marks each'))).toBe(true);
      expect(prompts[0]).toContain('balanced mix of Easy, Medium and Hard');
    });

    it('asks once more for missing questions without repeating existing ones', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      const replies = [
        { items: [{ type: 'short', text: 'Define inertia.', answer: 'Inertia is the tendency of a body to resist a change in its state of motion.' }] },
        { items: [{ type: 'short', text: 'State the unit of force.', answer: 'The unit of force is the newton.' }] },
      ];
      global.fetch = jest.fn(async () => chatReply(JSON.stringify(replies.shift())));
      const { items, report } = await load().generateItems({ subject: 'Physics', shortCount: 2, mcqCount: 0, longCount: 0, sourceText: SOURCE });
      expect(items).toHaveLength(2);
      expect(report.produced.short).toBe(2);
      expect(JSON.parse(global.fetch.mock.calls[1][1].body).messages[1].content).toContain('- Define inertia.');
    });

    it('fails with the provider error when every section fails', async () => {
      process.env.HF_API_TOKEN = 'hf_test';
      global.fetch = jest.fn(async () => ({ ok: false, status: 402, json: async () => ({}), headers: { get: () => null } }));
      await expect(load().generateItems({ subject: 'Physics', mcqCount: 2, shortCount: 0, longCount: 0 }))
        .rejects.toMatchObject({ code: 'AI_QUOTA' });
    });
  });
});
