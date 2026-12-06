#!/usr/bin/env node
/**
 * Live check of the three AI features against the real Hugging Face API.
 *
 *   node scripts/ai-live-check.js [path/to/page.png|.jpg]
 *
 * Reads AI_API_KEY (Groq) and GEMINI_API_KEY (and AI_*/GEMINI_* settings) from the environment or
 * from ../.env.local / .env.local. The token is never printed. Exits non-zero
 * if any check fails, so a passing run is real evidence that the AI works.
 */
const fs = require('fs');
const path = require('path');

function loadEnvFile(file) {
  if (!fs.existsSync(file)) return;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = line.match(/^\s*(HF_[A-Z_]+|AI_[A-Z_]+)\s*=\s*(.*)\s*$/);
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
  }
}
loadEnvFile(path.join(__dirname, '..', '..', '.env.local'));
loadEnvFile(path.join(__dirname, '..', '.env.local'));

const hf = require('../src/services/aiClient');
const text = require('../src/services/aiTextService');
const { generateItems } = require('../src/services/aiQuestionService');

const NOTES = `An operating system (OS) is system software that manages computer hardware and software resources.
It provides common services for computer programs. The operating system acts as an intermediary between users and the computer hardware.
Main functions of an operating system include process management, memory management, file management and device management.
Process management means the OS schedules programs on the CPU and switches between them.
Memory management keeps track of RAM and allocates memory to programs when they need it.
File management organises data into files and folders on storage devices.
Examples of operating systems are Microsoft Windows, macOS, Linux and Android.
The first version of Microsoft Windows was released on 20 November 1985.`;

const results = [];
async function check(name, fn) {
  const t = Date.now();
  try {
    const detail = await fn();
    results.push({ name, ok: true, ms: Date.now() - t, detail });
    console.log(`PASS  ${name} (${Date.now() - t} ms)\n      ${detail}`);
  } catch (e) {
    results.push({ name, ok: false, ms: Date.now() - t, detail: `${e.code || ''} ${e.message}` });
    console.log(`FAIL  ${name} (${Date.now() - t} ms)\n      ${e.code || ''} ${e.message}`);
  }
}
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };

(async () => {
  if (!hf.isConfigured()) {
    console.log('No AI provider key is set (AI_API_KEY / GEMINI_API_KEY in env or .env.local). Nothing was tested.');
    process.exit(2);
  }
  console.log('Models:', JSON.stringify(hf.describe()));

  await check('Summarizer (structured, grounded)', async () => {
    const s = await text.summarize(NOTES, { language: 'en', fileName: 'os-notes.txt' });
    assert(s.short_summary && s.short_summary.length > 20, 'empty short summary');
    assert(s.key_points.length >= 3, `only ${s.key_points.length} key points`);
    assert(s.questions.length >= 1, 'no questions');
    for (const d of s.dates) assert(NOTES.includes(d.date), `date not in source: ${d.date}`);
    return `model=${s.model} title="${s.title}" points=${s.key_points.length} defs=${s.definitions.length} ` +
      `dates=${s.dates.map((d) => d.date).join('|')} questions=${s.questions.length} dropped=${s.dropped}`;
  });

  await check('Smart Grader — OS example must not get zero', async () => {
    const g = await text.gradeAnswer({
      question: 'What is an operating system?',
      answerKey: 'An operating system is system software that manages computer hardware and software resources and provides services to programs.',
      keywords: ['software', 'hardware', 'manages', 'programs'],
      maxMarks: 5,
      studentAnswer: "The OS controls the computer's hardware and manages its programs.",
    });
    assert(g.suggested_marks > 0, `got ${g.suggested_marks}/5`);
    return `marks=${g.suggested_marks}/5 verdict=${g.verdict} confidence=${g.confidence} ` +
      `similarity=${g.similarity} manual=${g.manual_required} missing=${JSON.stringify(g.missing_concepts)}`;
  });

  await check('Smart Grader — wrong answer scores low', async () => {
    const g = await text.gradeAnswer({
      question: 'What is an operating system?',
      answerKey: 'An operating system is system software that manages computer hardware and software resources.',
      keywords: [], maxMarks: 5,
      studentAnswer: 'Photosynthesis is how plants make food using sunlight.',
    });
    assert(g.suggested_marks <= 1, `irrelevant answer got ${g.suggested_marks}/5`);
    return `marks=${g.suggested_marks}/5 verdict=${g.verdict} confidence=${g.confidence}`;
  });

  await check('Test Generator (MCQ/short/long from source)', async () => {
    const { items, report } = await generateItems({
      subject: 'Computer Science', classLabel: '9th', chapters: ['Operating Systems'],
      difficulty: 'Mixed', language: 'en', mcqCount: 3, shortCount: 2, longCount: 1,
      marks: { mcq: 1, short: 2, long: 5 }, sourceText: NOTES,
    });
    const by = (t) => items.filter((i) => i.type === t);
    assert(by('mcq').length >= 2, `mcq ${by('mcq').length}/3`);
    for (const q of by('mcq')) {
      assert(q.options.length === 4 && Number.isInteger(q.correctIndex), 'bad mcq');
    }
    for (const q of by('long')) assert(Array.isArray(q.markingScheme) && q.markingScheme.length, 'no marking scheme');
    return `produced=${JSON.stringify(report.produced)} dropped=${JSON.stringify(report.dropped)} ` +
      `grounded=${report.grounded_in_source} sample="${by('mcq')[0]?.text}"`;
  });

  const img = process.argv[2];
  if (img) {
    await check(`Vision OCR (${path.basename(img)})`, async () => {
      const ext = path.extname(img).toLowerCase() === '.png' ? 'png' : 'jpeg';
      const data = `data:image/${ext};base64,${fs.readFileSync(img).toString('base64')}`;
      const r = await text.ocrImage(data);
      assert(r.readable, 'model reported no readable text');
      return `model=${r.model} chars=${r.text.length} first="${r.text.slice(0, 80).replace(/\n/g, ' / ')}"`;
    });
  } else {
    console.log('SKIP  Vision OCR (pass an image path to test it)');
  }

  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} live checks passed.`);
  process.exit(failed ? 1 : 0);
})();
