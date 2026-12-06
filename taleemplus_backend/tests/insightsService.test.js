const insights = require('../src/services/insightsService');

const NOW = new Date('2026-12-06T10:00:00Z');
const mark = (studentId, subject, percentage, date, extra = {}) => ({
  studentId, subject, percentage, date: new Date(date), title: `${subject} ${date}`,
  classKey: extra.classKey || 'sec-a', sectionId: extra.sectionId || 'sec-a', classLabel: extra.classLabel || '9th - A',
});
const att = (studentId, status, n) => Array.from({ length: n }, (_, i) => ({ studentId, status, logDate: `2026-11-${String(i + 1).padStart(2, '0')}` }));
const challan = (studentId, extra) => ({ studentId, billingPeriod: '2026-11', issueDate: new Date('2026-11-01'),
  dueDate: new Date('2026-11-10'), paidAt: null, status: 'PENDING', totalAmount: 3000, fine: 0, ...extra });

const OFF = { active: false, reliability: null, summary: 'off' };

describe('student profile: every concern quotes a record-level fact', () => {
  it('flags low average, falling marks and low attendance with high risk', () => {
    const p = insights.studentProfile({ id: 's1', fullName: 'Ali', sections: [{ id: 'sec-a', label: '9th - A' }] }, {
      marks: [mark('s1', 'Physics', 62, '2026-09-01'), mark('s1', 'Physics', 50, '2026-10-01'), mark('s1', 'Physics', 35, '2026-11-01')],
      attendance: [...att('s1', 'PRESENT', 5), ...att('s1', 'ABSENT', 5)],
      now: NOW,
    });
    expect(p.average).toBe(49);
    expect(p.risk).toBe('high'); // academic + attendance concerns together
    expect(p.performance_band).toBe('needs_improvement');
    expect(p.concerns.map((c) => c.type)).toEqual(['academic', 'decline', 'attendance']);
    expect(p.concerns[1].text).toBe('Physics marks fell in consecutive assessments (62% → 50% → 35%).');
    expect(p.concerns[2].text).toMatch(/Attendance 50% over the last 90 days \(5 of 10 sessions missed\)/);
    expect(p.actions[0]).toMatch(/Contact parents about attendance/);
    expect(p.actions).toEqual(expect.arrayContaining([expect.stringMatching(/additional support in Physics/)]));
    expect(p.trend).toBe('declining');
  });

  it('does not judge attendance from fewer than 5 records and reports insufficient data', () => {
    const p = insights.studentProfile({ id: 's2', fullName: 'Sara' }, { attendance: att('s2', 'ABSENT', 3), now: NOW });
    expect(p.risk).toBe('insufficient_data');
    expect(p.concerns).toEqual([]);
    expect(p.attendance.judged).toBe(false);
    expect(p.classLabel).toBe('Not assigned');
  });

  it('keeps fee concerns separate from the academic risk level', () => {
    const p = insights.studentProfile({ id: 's3', fullName: 'Zara' }, {
      marks: [mark('s3', 'Math', 91, '2026-10-01')],
      challans: [challan('s3', { status: 'OVERDUE' })],
      feeRisk: { band: 'High' },
      now: NOW,
    });
    expect(p.risk).toBe('low');
    expect(p.performance_band).toBe('excellent');
    expect(p.fees).toMatchObject({ overdue_challans: 1, overdue_amount: 3000, outstanding: 3000 });
    expect(p.concerns.map((c) => c.type)).toEqual(['fee_overdue', 'fee_risk']);
    expect(p.concerns[1].text).toMatch(/no completed payment history yet/);
    expect(p.actions).toEqual(['Follow up on overdue fees (Rs 3,000).']);
  });

  it('uses whole calendar days for payment lateness (paid on the due date is on time)', () => {
    const p = insights.studentProfile({ id: 's4', fullName: 'Omar' }, {
      challans: [
        challan('s4', { status: 'PAID', dueDate: new Date('2026-10-10T00:00:00Z'), paidAt: new Date('2026-10-10T15:00:00Z'), billingPeriod: '2026-10' }),
        challan('s4', { status: 'PAID', dueDate: new Date('2026-09-10T00:00:00Z'), paidAt: new Date('2026-09-14T09:00:00Z'), billingPeriod: '2026-09' }),
      ],
      now: NOW,
    });
    expect(p.fees).toMatchObject({ paid_challans: 2, paid_late: 1, average_days_late: 4, outstanding: 0 });
  });

  it('only shows an AI forecast concern when a forecast exists and is below 50%', () => {
    const base = { marks: [mark('s5', 'Chemistry', 55, '2026-10-01')], now: NOW };
    expect(insights.studentProfile({ id: 's5', fullName: 'Hina' }, base).concerns).toEqual([]);
    const p = insights.studentProfile({ id: 's5', fullName: 'Hina' }, { ...base, forecast: { subject: 'Chemistry', predicted: 44.4 } });
    expect(p.risk).toBe('medium');
    expect(p.concerns[0].text).toBe('AI forecast for the next Chemistry assessment is below 50% (about 44%).');
  });
});

describe('academy dashboard aggregates', () => {
  const records = {
    students: [
      { id: 'a', fullName: 'Ahmed', sections: [{ id: 'sec-a', label: '9th - A' }] },
      { id: 'b', fullName: 'Bilal', sections: [{ id: 'sec-a', label: '9th - A' }] },
      { id: 'c', fullName: 'Chand', sections: [{ id: 'sec-b', label: '10th - B' }] },
      { id: 'd', fullName: 'Dua', sections: [] },
    ],
    marks: [
      mark('a', 'Math', 90, '2026-10-01'), mark('a', 'Math', 86, '2026-11-01'), mark('a', 'English', 80, '2026-11-02'),
      mark('b', 'Math', 50, '2026-10-01'), mark('b', 'Math', 30, '2026-11-01'), mark('b', 'English', 60, '2026-11-02'),
      mark('c', 'Math', 70, '2026-10-01', { classKey: 'sec-b', sectionId: 'sec-b', classLabel: '10th - B' }),
      mark('c', 'Math', 65, '2026-11-01', { classKey: 'sec-b', sectionId: 'sec-b', classLabel: '10th - B' }),
    ],
    challans: [
      challan('a', { status: 'PAID', paidAt: new Date('2026-11-05') }),
      challan('b', { status: 'OVERDUE' }),
      challan('c', { dueDate: new Date('2026-12-20'), billingPeriod: '2026-12', issueDate: new Date('2026-12-01') }),
    ],
    attendance: [...att('a', 'PRESENT', 10), ...att('b', 'ABSENT', 6), ...att('b', 'PRESENT', 4)],
  };
  const models = { academic: OFF, fee: OFF };
  const profiles = insights.buildProfiles(records, {}, NOW);
  const d = insights.buildDashboard({ records, profiles, models, now: NOW });

  it('summarises performance bands and risk levels from student averages', () => {
    expect(d.overview).toMatchObject({ total_students: 4, assessed: 3, excellent: 1, average: 1, needs_improvement: 1, not_assessed: 1, total_assessments: 8 });
    expect(d.risk).toMatchObject({ high: 1, medium: 0, low: 2, insufficient_data: 1 });
  });

  it('builds trends, previous-vs-current comparison and subject strengths', () => {
    expect(d.trends.monthly.map((m) => [m.month, m.average])).toEqual([['2026-10', 70], ['2026-11', 64.2]]);
    expect(d.trends.classes.map((c) => [c.label, c.average])).toEqual([['9th - A', 66], ['10th - B', 67.5]]);
    expect(d.trends.exam_comparison).toEqual([{ subject: 'Math', previous: 70, current: 60.3, change: -9.7, students: 3 }]);
    expect(d.subjects.strongest).toEqual({ subject: 'English', average: 70 });
    expect(d.subjects.weakest).toEqual({ subject: 'Math', average: 65.2 });
  });

  it('computes fee totals with pending vs overdue split', () => {
    expect(d.fees).toMatchObject({ billed: 9000, collected: 3000, pending: 3000, overdue: 3000, overdue_challans: 1, collection_rate: 33.3, currency: 'PKR' });
    expect(d.fees.monthly.map((m) => m.period)).toEqual(['2026-11', '2026-12']);
  });

  it('produces recommendations backed by named students', () => {
    const ids = d.recommendations.map((r) => r.id);
    expect(ids).toEqual(expect.arrayContaining(['attendance', 'subject:Math', 'fees_overdue']));
    const attendance = d.recommendations.find((r) => r.id === 'attendance');
    expect(attendance.students.map((s) => s.name)).toEqual(['Bilal']);
    expect(attendance.priority).toBe('high');
    for (const r of d.recommendations) expect(r.students.length).toBeGreaterThan(0);
    // No model-based recommendation without an active model.
    expect(ids).not.toContain('fee_risk');
    expect(ids).not.toContain('forecast');
  });

  it('drills down to the full, identically ordered member list of each recommendation', () => {
    for (const r of d.recommendations) {
      const full = insights.recommendationMembers(r.id, { records, profiles, models });
      expect(full).toMatchObject({ id: r.id, title: r.title, category: r.category });
      expect(full.members).toHaveLength(r.count);
      expect(full.members.slice(0, 5).map((m) => [m.p.studentId, m.detail])).toEqual(r.students.map((s) => [s.studentId, s.detail]));
    }
    expect(insights.recommendationMembers('subject:Urdu', { records, profiles, models })).toBeNull();
    expect(insights.recommendationMembers('forecast', { records, profiles, models })).toBeNull();
  });

  it('never exposes technical model metrics in the admin payload', () => {
    const json = JSON.stringify(d);
    for (const word of ['roc_auc', 'rmse', 'mae', 'r2', 'precision', 'recall', 'f1', 'confusion', 'version', 'probability']) {
      expect(json).not.toMatch(new RegExp(`"${word}"`));
    }
  });

  it('answers questions with computed numbers and student references', () => {
    const ask = (q) => insights.answerQuestion(q, { dashboard: d, profiles, marks: records.marks });
    const cls = ask('Which class has the lowest academic performance?');
    expect(cls).toMatchObject({ intent: 'lowest_class', available: true, source: 'database' });
    expect(cls.answer).toMatch(/^9th - A has the lowest average: 66% across 6 results from 2 students/);
    expect(cls.students.map((s) => s.name)).toEqual(['Bilal']);

    expect(ask('Which subject needs the most attention?').answer).toMatch(/^Math needs the most attention: average 65.2%, with 1 of 3 students below 50%/);
    expect(ask('How many students are at high risk?').answer).toBe('1 student is at high risk, 0 at medium risk and 2 at low risk (1 without enough records to judge).');
    expect(ask('Which students have declining academic performance?').students.map((s) => s.name)).toEqual(['Bilal']);
    expect(ask('What is the current fee collection percentage?').answer).toMatch(/^33.3% of billed fees have been collected: Rs 3,000 of Rs 9,000/);
    expect(ask('Which students should teachers contact first?').students[0].name).toBe('Bilal');
    expect(ask('Which students have low attendance?').students.map((s) => s.name)).toEqual(['Bilal']);
    expect(ask('How much fee is overdue?').answer).toMatch(/^Rs 3,000 is overdue across 1 challans from 1 students/);
  });

  it('says so instead of guessing when a question is unsupported or data is missing', () => {
    const unknown = insights.answerQuestion('What will the weather be tomorrow?', { dashboard: d, profiles });
    expect(unknown).toMatchObject({ supported: false, available: false, intent: null });
    expect(unknown.suggestions.length).toBeGreaterThan(0);
    const empty = insights.buildDashboard({ records: { students: [], marks: [], challans: [], attendance: [] }, profiles: [], models });
    const r = insights.answerQuestion('What is the current fee collection percentage?', { dashboard: empty, profiles: [] });
    expect(r).toMatchObject({ available: false, answer: 'No fee challans are recorded yet, so fee collection is unavailable.' });
    expect(empty.notes.length).toBe(3);
  });
});

describe('model reliability is described in plain language', () => {
  it('maps validation results to a reliability label without exposing the raw metric names', () => {
    const fee = insights.describeModel('fee', { status: 'PRODUCTION', metadata: { records: 400, metrics: { metrics: { roc_auc: 0.677, f1: 0.6 } } } });
    expect(fee).toMatchObject({ active: true, reliability: 'limited' });
    expect(fee.summary).toMatch(/about 68 times in 100/);
    expect(fee.summary).toMatch(/not calibrated/);
    const perf = insights.describeModel('academic', { status: 'PRODUCTION', metadata: { metrics: { metrics: { mae: 6.97, r2: 0.664 } } } });
    expect(perf).toMatchObject({ active: true, reliability: 'moderate' });
    expect(perf.summary).toMatch(/within about 7 marks/);
  });

  it('reports inactive models honestly', () => {
    expect(insights.describeModel('fee', { status: 'INSUFFICIENT_DATA' })).toMatchObject({ active: false, summary: expect.stringMatching(/not enough history/) });
    expect(insights.describeModel('fee', null, new Error('down'))).toMatchObject({ active: false, summary: expect.stringMatching(/temporarily unavailable/) });
  });
});

describe('demo vs real data is distinguished', () => {
  it('counts seeded demo students and says so in the dashboard', () => {
    const records = { students: [{ id: 'd', fullName: 'Demo', isDemo: true }, { id: 'r', fullName: 'Real' }], marks: [], challans: [], attendance: [] };
    const profiles = insights.buildProfiles(records, {}, NOW);
    expect(profiles.map((p) => p.is_demo)).toEqual([true, false]);
    expect(insights.summarize(profiles[0]).is_demo).toBe(true);
    const d = insights.buildDashboard({ records, profiles, models: { academic: OFF, fee: OFF }, now: NOW });
    expect(d.data_sources).toEqual({ demo_students: 1, real_students: 1 });
    expect(d.notes).toEqual(expect.arrayContaining([expect.stringMatching(/^1 of 2 students in this view are seeded demo records/)]));
  });

  it('states holdout size and demo share of a model trained with evaluation metadata', () => {
    const fee = insights.describeModel('fee', { status: 'PRODUCTION', metadata: { metrics: {
      metrics: { roc_auc: 0.677 }, evaluation: { validation_rows: 120, demo_share: 0.97 } } } });
    expect(fee.summary).toMatch(/Tested on 120 later records it had not seen\. 97% of its training data comes from seeded demo students/);
  });
});
