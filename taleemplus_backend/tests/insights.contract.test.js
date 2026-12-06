/**
 * Admin AI Insights API: authentication, admin-only authorisation, academy
 * isolation, pagination/validation, record-backed answers and graceful
 * degradation when the ML service is unavailable.
 * Runs only with TEST_DATABASE_URL. The ML service is mocked at fetch level.
 */
const request = require('supertest');
const app = require('../src/app');
const prisma = require('../src/config/db');
const insightsController = require('../src/controllers/insightsController');
const { createAcademyTeam, createClass, enrollStudent } = require('./helpers/contractFixtures');

const describeWithDatabase = process.env.TEST_DATABASE_URL ? describe : describe.skip;
const api = (method, url, token) => {
  const r = request(app)[method](`/api/v2${url}`);
  return token ? r.set('Authorization', `Bearer ${token}`) : r;
};
const jsonResponse = (body, status = 200) => ({ ok: status < 400, status, json: async () => body });

describeWithDatabase('Admin AI Insights API', () => {
  jest.setTimeout(120000);
  const originalFetch = global.fetch;
  const originalEnv = { url: process.env.ML_SERVICE_URL, token: process.env.ML_INTERNAL_TOKEN };
  let T; let O; let section; let otherStudentId;

  const day = (offset) => new Date(Date.now() + offset * 86400000);
  const isoDay = (d) => d.toISOString().slice(0, 10);

  beforeAll(async () => {
    T = await createAcademyTeam('Insights');
    O = await createAcademyTeam('InsightsOther');
    otherStudentId = O.student.user.id;
    section = await prisma.classSection.create({ data: { academyId: T.academy.id, className: 'Insights 9', program: 'Science', section: 'A' } });
    await prisma.classSectionEnrollment.create({ data: { sectionId: section.id, studentId: T.student.user.id, rollNumber: '7' } });
    const cls = await createClass(T.tokens.admin, { className: 'Insights 9', section: 'A', subject: 'Physics' });
    await prisma.class.update({ where: { id: cls.id }, data: { classSectionId: section.id } });
    await enrollStudent(T.tokens.admin, cls.id, T.student.user.id);
    // Three falling Physics results: 62 → 50 → 35 (average 49).
    for (const [offset, pct] of [[-60, 62], [-30, 50], [-5, 35]]) {
      const quiz = await prisma.quiz.create({ data: {
        academyId: T.academy.id, classId: cls.id, classLabel: 'Insights 9 - A', title: `Physics ${offset}`, subject: 'Physics',
        totalMarks: 100, testDate: day(offset), createdById: T.teacher.user.id,
      } });
      await prisma.testMark.create({ data: {
        academyId: T.academy.id, quizId: quiz.id, studentId: T.student.user.id, studentName: T.student.user.fullName,
        classId: cls.id, subject: 'Physics', marksObtained: pct, totalMarks: 100, percentage: pct, gradeLetter: pct >= 50 ? 'C' : 'F',
      } });
    }
    // 10 sessions in the last 90 days, 6 absent → 40% attendance.
    await prisma.attendanceRecord.createMany({ data: Array.from({ length: 10 }, (_, i) => ({
      academyId: T.academy.id, classId: cls.id, studentId: T.student.user.id, logDate: isoDay(day(-(i + 2))),
      status: i < 6 ? 'ABSENT' : 'PRESENT', markedById: T.teacher.user.id, recordedAt: day(-(i + 2)),
    })) });
    await prisma.feeChallan.createMany({ data: [
      { academyId: T.academy.id, challanNumber: `INS-${Date.now()}-1`, studentId: T.student.user.id, studentName: T.student.user.fullName,
        classLabel: 'Insights 9 - A', issueDate: day(-70), dueDate: day(-60), monthlyFee: 4000, totalAmount: 4000,
        status: 'PAID', paidAt: day(-61), billingPeriod: isoDay(day(-70)).slice(0, 7) },
      { academyId: T.academy.id, challanNumber: `INS-${Date.now()}-2`, studentId: T.student.user.id, studentName: T.student.user.fullName,
        classLabel: 'Insights 9 - A', issueDate: day(-25), dueDate: day(-15), monthlyFee: 4000, totalAmount: 4000,
        status: 'PENDING', billingPeriod: isoDay(day(-25)).slice(0, 7) },
    ] });
  });

  afterAll(async () => {
    global.fetch = originalFetch;
    process.env.ML_SERVICE_URL = originalEnv.url; process.env.ML_INTERNAL_TOKEN = originalEnv.token;
    for (const t of [T, O]) await prisma.academy.delete({ where: { id: t.academy.id } }).catch(() => {});
  });

  const mockMl = (handler) => {
    process.env.ML_SERVICE_URL = 'http://ml.test';
    process.env.ML_INTERNAL_TOKEN = 'x'.repeat(40);
    insightsController._clearCache();
    global.fetch = jest.fn(async (url, options) => handler(new URL(url).pathname, options ? JSON.parse(options.body || '{}') : {}));
  };
  const notReady = () => mockMl(() => jsonResponse({ fee_risk: { status: 'INSUFFICIENT_DATA' }, performance: { status: 'INSUFFICIENT_DATA' } }));

  it('requires authentication and the ADMIN role', async () => {
    notReady();
    expect((await api('get', '/admin/ml/insights')).statusCode).toBe(401);
    for (const role of ['teacher', 'student', 'parent']) {
      expect((await api('get', '/admin/ml/insights', T.tokens[role])).statusCode).toBe(403);
      expect((await api('post', '/admin/ml/insights/ask', T.tokens[role]).send({ question: 'How many students are at high risk?' })).statusCode).toBe(403);
    }
  });

  it('serves record-backed insights with no technical model metrics', async () => {
    notReady();
    const r = await api('get', '/admin/ml/insights?refresh=1', T.tokens.admin);
    expect(r.statusCode).toBe(200);
    const d = r.body.data;
    expect(d.overview).toMatchObject({ total_students: 1, needs_improvement: 1, total_assessments: 3 });
    expect(d.risk).toMatchObject({ high: 1, medium: 0, low: 0 });
    expect(d.fees).toMatchObject({ billed: 8000, collected: 4000, overdue: 4000, collection_rate: 50 });
    expect(d.trends.exam_comparison).toEqual([expect.objectContaining({ subject: 'Physics', previous: 50, current: 35 })]);
    expect(d.trends.classes[0]).toMatchObject({ label: 'Insights 9 - Science - A', sectionId: section.id });
    expect(d.scope.sections).toEqual([{ id: section.id, label: 'Insights 9 - Science - A', students: 1 }]);
    expect(d.recommendations.map((x) => x.id)).toEqual(expect.arrayContaining(['attendance', 'subject:Physics', 'declining', 'fees_overdue']));
    expect(d.ai.fee_forecast).toMatchObject({ active: false });
    expect(JSON.stringify(d)).not.toMatch(/roc_auc|"rmse"|"mae"|"f1"|confusion|"version"|"probability"/);
  });

  it('isolates academies: no other-academy students, records or details', async () => {
    notReady();
    const other = await api('get', '/admin/ml/insights?refresh=1', O.tokens.admin);
    expect(other.statusCode).toBe(200);
    expect(other.body.data.overview.total_assessments).toBe(0);
    expect(other.body.data.fees.billed).toBe(0);
    const list = await api('get', '/admin/ml/insights/students', O.tokens.admin);
    expect(list.body.data.items.map((i) => i.studentId)).not.toContain(T.student.user.id);
    // Cross-academy detail and section lookups are not found, not leaked.
    expect((await api('get', `/admin/ml/insights/students/${T.student.user.id}`, O.tokens.admin)).statusCode).toBe(404);
    expect((await api('get', `/admin/ml/insights/students/${otherStudentId}`, T.tokens.admin)).statusCode).toBe(404);
    expect((await api('get', `/admin/ml/insights?sectionId=${section.id}`, O.tokens.admin)).statusCode).toBe(404);
  });

  it('lists students with search, risk and section filters, and paginates', async () => {
    notReady();
    const all = await api('get', '/admin/ml/insights/students?refresh=1&pageSize=1', T.tokens.admin);
    expect(all.statusCode).toBe(200);
    expect(all.body.data).toMatchObject({ page: 1, pageSize: 1, total: 1, totalPages: 1, counts: { high: 1 } });
    expect(all.body.data.items[0]).toMatchObject({ studentId: T.student.user.id, risk: 'high', attendance_pct: 40 });
    expect(all.body.data.items[0].rollNumber).toBeTruthy();
    expect(all.body.data.items[0].primary_action).toMatch(/Contact parents about attendance/);
    const first = T.student.user.fullName.split(' ')[0].toLowerCase();
    expect((await api('get', `/admin/ml/insights/students?search=${first}&risk=high&sectionId=${section.id}`, T.tokens.admin)).body.data.total).toBe(1);
    expect((await api('get', '/admin/ml/insights/students?risk=low', T.tokens.admin)).body.data.total).toBe(0);
    expect((await api('get', '/admin/ml/insights/students?search=zzzz-nobody', T.tokens.admin)).body.data.items).toEqual([]);
    expect((await api('get', '/admin/ml/insights/students?page=2&pageSize=1', T.tokens.admin)).body.data.items).toEqual([]);
    for (const bad of ['page=0', 'pageSize=500', 'risk=extreme', 'sort=random']) {
      expect((await api('get', `/admin/ml/insights/students?${bad}`, T.tokens.admin)).statusCode).toBe(400);
    }
  });

  it('lists exactly the students behind each recommended action, with the facts it is based on', async () => {
    notReady();
    await prisma.parentStudent.upsert({
      where: { parentId_studentId: { parentId: T.parent.user.id, studentId: T.student.user.id } },
      create: { parentId: T.parent.user.id, studentId: T.student.user.id }, update: {},
    });
    const dash = (await api('get', '/admin/ml/insights?refresh=1', T.tokens.admin)).body.data;
    const list = (id) => api('get', `/admin/ml/insights/students?recommendation=${encodeURIComponent(id)}`, T.tokens.admin);
    for (const rec of dash.recommendations) {
      const r = await list(rec.id);
      expect(r.statusCode).toBe(200);
      expect(r.body.data.recommendation).toMatchObject({ id: rec.id, title: rec.title, count: rec.count });
      expect(r.body.data.total).toBe(rec.count);
      expect(r.body.data.items.map((i) => i.studentId)).toEqual(rec.students.map((s) => s.studentId));
      expect(r.body.data.items[0].focus.reason).toBe(rec.students[0].detail);
    }
    const att = (await list('attendance')).body.data.items[0].focus;
    expect(att.attendance).toMatchObject({ pct: 40, absent: 6 });
    expect(att.parents).toEqual([expect.objectContaining({ name: T.parent.user.fullName, email: T.parent.user.email })]);
    const fees = (await list('fees_overdue')).body.data.items[0].focus;
    expect(fees.challans).toEqual([expect.objectContaining({ amount: 4000, status: 'OVERDUE' })]);
    expect(fees.fees).toMatchObject({ overdue_amount: 4000 });
    const physics = (await list('subject:Physics')).body.data.items[0].focus;
    expect(physics.subject).toMatchObject({ subject: 'Physics', average: 49 });
    expect(physics.recent_marks.map((m) => m.percentage)).toEqual([62, 50, 35]);
    expect((await list('declining')).body.data.items[0].focus.declines[0]).toMatchObject({ subject: 'Physics', from: 62, to: 35 });
    // A recommendation that does not apply gives an empty list, not an error.
    const none = await list('subject:Chemistry');
    expect(none.statusCode).toBe(200);
    expect(none.body.data).toMatchObject({ total: 0, items: [], recommendation: null, recommendation_id: 'subject:Chemistry' });
    // Another academy cannot see this academy's students through a recommendation.
    expect((await api('get', '/admin/ml/insights/students?recommendation=attendance', O.tokens.admin)).body.data.items
      .map((i) => i.studentId)).not.toContain(T.student.user.id);
    expect((await api('get', '/admin/ml/insights/students?recommendation=../../x', T.tokens.admin)).statusCode).toBe(400);
  });

  it('returns one student\'s academic, attendance and fee history', async () => {
    notReady();
    const r = await api('get', `/admin/ml/insights/students/${T.student.user.id}`, T.tokens.admin);
    expect(r.statusCode).toBe(200);
    const d = r.body.data;
    expect(d.profile).toMatchObject({ risk: 'high', average: 49 });
    expect(d.academic_history.map((h) => h.percentage)).toEqual([62, 50, 35]);
    expect(d.attendance.recent).toMatchObject({ total: 10, absent: 6, pct: 40 });
    expect(d.attendance.recent_absences).toHaveLength(6);
    expect(d.fees.challans.map((c) => c.status)).toEqual(['OVERDUE', 'PAID']);
    expect(d.profile.actions.length).toBeGreaterThan(0);
  });

  it('answers questions from database records and refuses unsupported ones', async () => {
    notReady();
    const ask = (question) => api('post', '/admin/ml/insights/ask', T.tokens.admin).send({ question });
    const risk = await ask('How many students are at high risk?');
    expect(risk.statusCode).toBe(200);
    expect(risk.body.data).toMatchObject({ intent: 'high_risk', available: true, source: 'database' });
    expect(risk.body.data.answer).toMatch(/^1 student is at high risk/);
    expect(risk.body.data.students[0].studentId).toBe(T.student.user.id);
    const fees = await ask('What is the current fee collection percentage?');
    expect(fees.body.data.answer).toMatch(/^50% of billed fees have been collected: Rs 4,000 of Rs 8,000/);
    const unknown = await ask('Tell me a joke about cricket');
    expect(unknown.body.data).toMatchObject({ supported: false, available: false });
    expect((await ask('')).statusCode).toBe(400);
    expect((await api('post', '/admin/ml/insights/ask', T.tokens.admin).send({ question: 'x'.repeat(301) })).statusCode).toBe(400);
  });

  it('keeps serving record-based insights when the ML service is down', async () => {
    mockMl(() => jsonResponse({ detail: 'boom' }, 500));
    const r = await api('get', '/admin/ml/insights?refresh=1', T.tokens.admin);
    expect(r.statusCode).toBe(200);
    expect(r.body.data.ai.academic_forecast).toMatchObject({ active: false });
    expect(r.body.data.ai.academic_forecast.summary).toMatch(/temporarily unavailable/);
    expect(r.body.data.overview.total_assessments).toBe(3);
  });

  it('uses production-model outputs only as labelled bands, scoring only open bills', async () => {
    const calls = [];
    mockMl((path, body) => {
      calls.push({ path, rows: body.rows });
      if (path === '/models/status') {
        return jsonResponse({
          fee_risk: { status: 'PRODUCTION', version: 'v-fee', metadata: { records: 300, metrics: { metrics: { roc_auc: 0.83 } } } },
          performance: { status: 'PRODUCTION', version: 'v-perf', metadata: { records: 900, metrics: { metrics: { mae: 6.2, r2: 0.71 } } } },
        });
      }
      if (path === '/predict/fee-risk/batch') return jsonResponse({ version: 'v-fee', results: body.rows.map(() => ({ probability: 0.91, risk_category: 'High Risk' })) });
      if (path === '/predict/performance/batch') return jsonResponse({ version: 'v-perf', results: body.rows.map(() => ({ predicted_marks: 41 })) });
      return jsonResponse({ detail: 'unknown' }, 404);
    });
    const r = await api('get', '/admin/ml/insights?refresh=1', T.tokens.admin);
    expect(r.statusCode).toBe(200);
    const d = r.body.data;
    expect(d.ai.fee_forecast).toMatchObject({ active: true, reliability: 'good' });
    expect(d.ai.academic_forecast).toMatchObject({ active: true, reliability: 'good' });
    const fee = calls.find((c) => c.path === '/predict/fee-risk/batch');
    expect(fee.rows).toHaveLength(1); // the one student with an open bill
    expect(Object.keys(fee.rows[0]).sort()).toEqual(['attendance_pct', 'consistency', 'delay_avg', 'late_count', 'outstanding']);
    expect(fee.rows[0]).toMatchObject({ late_count: 0, consistency: 1, outstanding: 4000 }); // paid a day early → on time
    const detail = await api('get', `/admin/ml/insights/students/${T.student.user.id}`, T.tokens.admin);
    expect(detail.body.data.profile.fee_risk).toBe('High');
    expect(detail.body.data.profile.forecast).toEqual({ subject: 'Physics', predicted: 41 });
    expect(JSON.stringify(d)).not.toMatch(/0\.91|"probability"|roc_auc/);
  });
});
