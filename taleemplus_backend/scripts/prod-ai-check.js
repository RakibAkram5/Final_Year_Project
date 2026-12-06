/**
 * End-to-end check of the AI features on a deployed TaleemPlus backend,
 * with dummy academic text only (no student or personal data).
 *
 *   node scripts/prod-ai-check.js [image.png]
 *
 * Login: a demo TEACHER or ADMIN account, read from TP_CHECK_EMAIL and
 * TP_CHECK_PASSWORD (environment or ../.env.prodcheck, which .gitignore
 * excludes). TP_CHECK_URL defaults to https://taleemplus.vercel.app/api/v2.
 * The password and tokens are never printed. Exits 1 if any check fails.
 */
const fs = require('fs');
const path = require('path');

for (const file of [path.join(__dirname, '..', '..', '.env.prodcheck'), path.join(__dirname, '..', '.env.prodcheck')]) {
  if (!fs.existsSync(file)) continue;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = line.match(/^\s*(TP_CHECK_[A-Z_]+)\s*=\s*(.*)\s*$/);
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
  }
}
const BASE = (process.env.TP_CHECK_URL || 'https://taleemplus.vercel.app/api/v2').replace(/\/+$/, '');
let token = null;

async function api(method, p, body, timeoutMs = 295000) {
  const res = await fetch(`${BASE}${p}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(timeoutMs),
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, json };
}

const results = [];
async function check(name, fn) {
  const t = Date.now();
  try {
    const detail = await fn();
    results.push(true);
    console.log(`PASS  ${name} (${((Date.now() - t) / 1000).toFixed(1)} s)\n      ${detail}`);
  } catch (e) {
    results.push(false);
    console.log(`FAIL  ${name} (${((Date.now() - t) / 1000).toFixed(1)} s)\n      ${e.message}`);
  }
}
const assert = (cond, msg) => { if (!cond) throw new Error(msg); };
const ok200 = (r, what) => assert(r.status === 200 && r.json.success, `${what}: HTTP ${r.status} ${r.json.code || ''} ${r.json.message || ''}`);

const NOTES = 'An operating system (OS) is system software that manages computer hardware and software resources. '
  + 'It acts as an interface between the user and the hardware. The main functions of an operating system are process '
  + 'management, memory management, file management and device management. The CPU scheduler decides which ready process '
  + 'runs next. Main memory (RAM) holds running programs, and virtual memory keeps some pages on the disk. The first '
  + 'version of Microsoft Windows was released on 20 November 1985. Linux was first released on 17 September 1991.';
const URDU = 'ضیائی تالیف وہ عمل ہے جس میں سبز پودے سورج کی روشنی، پانی اور کاربن ڈائی آکسائیڈ سے گلوکوز بناتے ہیں۔ '
  + 'یہ عمل پتوں کے کلوروپلاسٹ میں ہوتا ہے۔ کلوروفل سورج کی روشنی جذب کرتا ہے۔ اس عمل میں آکسیجن خارج ہوتی ہے۔ '
  + 'جڑیں زمین سے پانی اور معدنیات جذب کرتی ہیں اور تنا انہیں پتوں تک پہنچاتا ہے۔';
const TOPICS = [
  'Process management. A process is a program in execution. The CPU scheduler chooses which ready process runs next using First-Come-First-Served, Shortest Job First or Round Robin. In Round Robin each process gets a fixed time slice called a quantum.',
  'Memory management. The operating system allocates memory to processes and frees it when they finish. Paging divides memory into fixed-size frames. Virtual memory lets a program use more memory than is installed by keeping some pages on the disk.',
  'File management. A file is a named collection of related data on secondary storage. Files are organised into directories in a tree. Permissions such as read, write and execute control access. FAT32 and NTFS are file systems.',
  'Device management. Device drivers let the operating system communicate with printers and keyboards. Buffering stores data temporarily between devices. Spooling places print jobs in a queue.',
  'Types of operating systems. A batch system runs jobs in groups. A time-sharing system lets many users share the computer. A real-time system responds within a strict time limit and is used in medical equipment.',
  'History. The first version of Microsoft Windows was released on 20 November 1985. Linux was first released on 17 September 1991. Android was launched on 23 September 2008.',
  'Security. Authentication checks the identity of a user. Authorisation decides what an authenticated user may do. Firewalls protect against network attacks.',
];
let CHAPTER = 'Chapter 4: Operating Systems (Computer Science, Class 9)\n\n';
for (let part = 1; CHAPTER.length < 13000; part += 1) for (const t of TOPICS) CHAPTER += `${t} (Part ${part})\n\n`;
const urduShare = (s) => (String(s).match(/[؀-ۿ]/g) || []).length / Math.max(1, String(s).replace(/\s/g, '').length);

function checkPaper(items, counts, marks, source) {
  const by = (t) => items.filter((i) => i.type === t);
  for (const q of by('mcq')) {
    assert(Array.isArray(q.options) && q.options.length === 4 && new Set(q.options).size === 4, `bad MCQ options: ${q.text}`);
    assert(Number.isInteger(q.correctIndex) && q.correctIndex >= 0 && q.correctIndex < 4, `bad MCQ key: ${q.text}`);
    assert(q.answer === q.options[q.correctIndex], `MCQ answer does not match key: ${q.text}`);
  }
  for (const q of by('short')) assert(String(q.answer || '').length > 5, `short question without answer: ${q.text}`);
  for (const q of by('long')) {
    const total = (q.markingScheme || []).reduce((a, p) => a + Number(p.marks || 0), 0);
    assert(Math.abs(total - marks.long) < 0.01, `marking scheme adds up to ${total}, not ${marks.long}`);
  }
  const got = { mcq: by('mcq').length, short: by('short').length, long: by('long').length };
  const asked = counts.mcq + counts.short + counts.long;
  assert(got.mcq + got.short + got.long >= Math.ceil(asked * 0.7), `only ${JSON.stringify(got)} of ${JSON.stringify(counts)}`);
  const total = got.mcq * marks.mcq + got.short * marks.short + got.long * marks.long;
  return `${JSON.stringify(got)} of ${JSON.stringify(counts)}, paper total ${total} marks; sample MCQ: "${by('mcq')[0]?.text}"`
    + (source ? '' : '');
}

(async () => {
  if (!process.env.TP_CHECK_EMAIL || !process.env.TP_CHECK_PASSWORD) {
    console.log('Set TP_CHECK_EMAIL and TP_CHECK_PASSWORD (a demo teacher/admin) in .env.prodcheck. Nothing was tested.');
    process.exit(2);
  }
  console.log(`Target: ${BASE}`);
  const login = await api('POST', '/auth/login', { email: process.env.TP_CHECK_EMAIL, password: process.env.TP_CHECK_PASSWORD });
  const d = login.json.data || {};
  token = d.accessToken || d.tokens?.accessToken || d.token || null;
  if (login.status !== 200 || !token) {
    console.log(`Login failed: HTTP ${login.status} ${login.json.message || ''}`);
    process.exit(2);
  }
  console.log(`Logged in as role ${d.user?.role || '?'}`);

  await check('AI status: every feature enabled', async () => {
    const r = await api('GET', '/ai/status');
    ok200(r, 'status');
    const s = r.json.data;
    for (const k of ['summarize', 'grade', 'generate', 'ocr']) assert(s[k] === true, `${k} is not enabled`);
    return `providers=${JSON.stringify(s.providers)} vision=${s.vision_model} max_document_chars=${s.max_document_chars}`;
  });

  await check('Summarizer: English notes, grounded', async () => {
    const r = await api('POST', '/ai/summarize', { text: NOTES, language: 'en', fileName: 'os-notes.txt' });
    ok200(r, 'summarize');
    const s = r.json.data;
    assert(s.short_summary && s.short_summary.length > 20, 'empty short summary');
    assert(s.key_points.length >= 3, `only ${s.key_points.length} key points`);
    for (const x of s.dates || []) assert(NOTES.includes(x.date), `date not in source: ${x.date}`);
    return `${s.provider}/${s.model} title="${s.title}" points=${s.key_points.length} dates=${(s.dates || []).map((x) => x.date).join('|')}`;
  });

  await check('Summarizer: Urdu notes stay in Urdu', async () => {
    const r = await api('POST', '/ai/summarize', { text: URDU, language: 'ur' });
    ok200(r, 'summarize ur');
    const s = r.json.data;
    assert(urduShare(s.short_summary) > 0.7, `not Urdu: "${s.short_summary.slice(0, 60)}"`);
    assert(s.key_points.every((p) => urduShare(p) > 0.6), 'a key point is not in Urdu');
    return `${s.provider}/${s.model} "${s.short_summary.slice(0, 80)}" points=${s.key_points.length}`;
  });

  const gradeInput = { question: 'What is an operating system?', maxMarks: 5,
    answerKey: 'An operating system is system software that manages computer hardware and software resources and provides services to programs.',
    keywords: ['software', 'hardware', 'manages', 'programs'] };
  await check('Grader: paraphrased correct answer earns marks', async () => {
    const r = await api('POST', '/ai/grade', { ...gradeInput, studentAnswer: "The OS controls the computer's hardware and manages its programs." });
    ok200(r, 'grade');
    const g = r.json.data;
    assert(g.suggested_marks >= 2 && g.suggested_marks <= 5, `got ${g.suggested_marks}/5`);
    assert(g.confidence_basis, 'no confidence basis');
    return `${g.suggested_marks}/5 ${g.verdict} confidence=${g.confidence} (${g.confidence_basis}) review=${g.needs_review}`;
  });
  await check('Grader: irrelevant answer scores about zero', async () => {
    const r = await api('POST', '/ai/grade', { ...gradeInput, studentAnswer: 'Photosynthesis is how green plants make food using sunlight.' });
    ok200(r, 'grade');
    const g = r.json.data;
    assert(g.suggested_marks <= 1, `irrelevant answer got ${g.suggested_marks}/5`);
    return `${g.suggested_marks}/5 ${g.verdict} confidence=${g.confidence}`;
  });

  const marks = { mcq: 1, short: 2, long: 5 };
  await check('Test generator: small paper from notes', async () => {
    const counts = { mcq: 3, short: 2, long: 1 };
    const r = await api('POST', '/quizzes/ai-generate', { subject: 'Computer Science', classLabel: '9th', chapters: ['Operating Systems'],
      difficulty: 'Mixed', language: 'en', mcqCount: counts.mcq, shortCount: counts.short, longCount: counts.long,
      marksPerMcq: marks.mcq, marksPerShort: marks.short, marksPerLong: marks.long, sourceText: NOTES });
    ok200(r, 'ai-generate');
    return checkPaper(r.json.data.items, counts, marks);
  });

  await check(`Long chapter (${CHAPTER.length} chars): test paper`, async () => {
    const counts = { mcq: 10, short: 5, long: 2 };
    const r = await api('POST', '/quizzes/ai-generate', { subject: 'Computer Science', classLabel: '9th', chapters: ['Operating Systems'],
      difficulty: 'Mixed', language: 'en', mcqCount: counts.mcq, shortCount: counts.short, longCount: counts.long,
      marksPerMcq: marks.mcq, marksPerShort: marks.short, marksPerLong: marks.long, sourceText: CHAPTER });
    ok200(r, 'ai-generate long');
    const rep = r.json.data.report;
    return `${checkPaper(r.json.data.items, counts, marks)} | models=${JSON.stringify(rep.models)} condensed=${rep.source_condensed}`;
  });

  await check(`Long chapter (${CHAPTER.length * 2} chars): summary`, async () => {
    const r = await api('POST', '/ai/summarize', { text: `${CHAPTER}\n\n${CHAPTER.replace(/Part (\d+)/g, 'Section $1')}`, language: 'en' });
    ok200(r, 'summarize long');
    const s = r.json.data;
    for (const x of s.dates || []) assert(CHAPTER.includes(x.date), `date not in source: ${x.date}`);
    assert(s.key_points.length >= 3, 'too few key points');
    return `${s.provider}/${s.model} condensed=${s.condensed} points=${s.key_points.length} dates=${(s.dates || []).map((x) => x.date).join('|')}`;
  });

  await check('Oversized document: friendly "Document too large"', async () => {
    const huge = `${CHAPTER}\n\n`.repeat(12); // about 160k characters
    const r = await api('POST', '/ai/summarize', { text: huge, language: 'en' });
    assert(r.status === 413 && r.json.code === 'DOCUMENT_TOO_LARGE', `HTTP ${r.status} ${r.json.code}`);
    assert(/^Document too large/.test(r.json.message), `message: ${r.json.message}`);
    return r.json.message;
  });

  const img = process.argv[2];
  if (img && fs.existsSync(img)) {
    await check(`Photo OCR (${path.basename(img)})`, async () => {
      const ext = path.extname(img).toLowerCase() === '.png' ? 'png' : 'jpeg';
      const r = await api('POST', '/ai/ocr', { image: `data:image/${ext};base64,${fs.readFileSync(img).toString('base64')}` });
      ok200(r, 'ocr');
      assert(r.json.data.readable, 'no readable text');
      return `${r.json.data.model}: "${r.json.data.text.slice(0, 80).replace(/\n/g, ' / ')}"`;
    });
  } else {
    console.log('SKIP  Photo OCR (pass an image path)');
  }

  const passed = results.filter(Boolean).length;
  console.log(`\n${passed}/${results.length} production checks passed.`);
  process.exit(passed === results.length ? 0 : 1);
})().catch((e) => { console.log(`Check run failed: ${e.message}`); process.exit(1); });
