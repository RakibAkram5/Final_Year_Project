/**
 * Admin AI Insights endpoints (mounted under /api/v2/admin/ml, ADMIN only).
 *
 *   GET  /insights                      dashboard (optionally ?sectionId=)
 *   GET  /insights/students             paginated, searchable student risk list;
 *                                       ?recommendation=<id> lists exactly the
 *                                       students behind one recommended action
 *   GET  /insights/students/:studentId  one student's risk details and history
 *   POST /insights/ask                  answers a question from computed data
 *
 * Every query is filtered by req.academyId (set by authenticateToken from the
 * signed-in admin's own record), so no request can read another academy's
 * data. Model predictions are requested only when the ML service reports a
 * production model; when the service is down the insights are still served
 * from records, and the AI section says so.
 */
const { z } = require('zod');
const prisma = require('../config/db');
const mlClient = require('../services/mlServiceClient');
const { buildFeeFeatures, buildPerformanceFeatures } = require('../services/mlFeatureService');
const insights = require('../services/insightsService');
const { round, mean, monthKey, sectionLabel } = require('../services/mlAnalyticsService');

const DAY = 86400000;
const isoDay = (date) => date.toISOString().slice(0, 10);
const activeStudentsWhere = (academyId) => ({ academyId, role: 'STUDENT', accountStatus: 'ACTIVE' });

// --- Loading ---------------------------------------------------------------

async function loadRecords(academyId, now) {
  const since = isoDay(new Date(now.getTime() - insights.RULES.attendanceWindowDays * DAY));
  const student = activeStudentsWhere(academyId);
  const [students, marks, challans, attendance] = await Promise.all([
    prisma.user.findMany({
      where: student,
      select: { id: true, fullName: true, rollNumber: true, extraInfo: true,
        sectionEnrollments: { select: { rollNumber: true, section: { select: { id: true, academyId: true, className: true, program: true, section: true } } } } },
      orderBy: { fullName: 'asc' },
    }),
    prisma.testMark.findMany({
      where: { academyId, percentage: { gte: 0, lte: 100 }, student, quiz: { academyId } },
      select: { studentId: true, subject: true, percentage: true, updatedAt: true,
        quiz: { select: { title: true, testDate: true, createdAt: true } },
        class: { select: { id: true, className: true, section: true, program: true, classSectionId: true,
          primaryTeacher: { select: { fullName: true } },
          classSection: { select: { className: true, program: true, section: true } } } } },
    }),
    prisma.feeChallan.findMany({
      where: { academyId, student },
      select: { id: true, challanNumber: true, studentId: true, billingPeriod: true, issueDate: true, dueDate: true, paidAt: true,
        status: true, totalAmount: true, fine: true, classLabel: true },
    }),
    prisma.attendanceRecord.findMany({
      where: { academyId, student, logDate: { gte: since, lte: isoDay(now) } },
      select: { studentId: true, status: true, logDate: true, recordedAt: true },
    }),
  ]);
  return {
    students: students.map((s) => ({
      id: s.id, fullName: s.fullName, rollNumber: s.rollNumber,
      // Seeded demo/test accounts carry a `demo-seed-*` marker (same rule as the app).
      isDemo: String(s.extraInfo || '').startsWith('demo-seed'),
      sections: s.sectionEnrollments
        .filter((e) => e.section && e.section.academyId === academyId)
        .map((e) => ({ id: e.section.id, label: sectionLabel(e.section), rollNumber: e.rollNumber }))
        .sort((a, b) => a.label.localeCompare(b.label, undefined, { numeric: true })),
    })),
    marks: marks.map((m) => ({
      studentId: m.studentId, subject: m.subject, percentage: Number(m.percentage),
      date: m.quiz?.testDate || m.quiz?.createdAt || m.updatedAt, title: m.quiz?.title || '',
      classKey: m.class?.classSectionId || m.class?.id || 'unassigned',
      // Label by the class section when linked, so the class chart matches the section filter.
      sectionId: m.class?.classSectionId || null, classLabel: sectionLabel(m.class?.classSection || m.class),
      teacher: m.class?.primaryTeacher?.fullName || null,
    })),
    challans: challans.map((c) => ({ ...c, totalAmount: Number(c.totalAmount), fine: Number(c.fine || 0) })),
    attendance,
  };
}

const BANDS = { 'High Risk': 'High', 'Medium Risk': 'Medium', 'Low Risk': 'Low' };

// The whole insights request must finish inside the backend function's 30 s
// limit even when the ML service is cold: no retries, one status call, and the
// two prediction calls in parallel (worst case ≈ 8 s + 10 s). On timeout the
// insights are served from records only.
const STATUS_BUDGET = { timeoutMs: 8000, retries: 0 };
const PREDICT_BUDGET = { timeoutMs: 10000, retries: 0 };

/** Model outputs, only from validated production models; never assumed. */
async function loadPredictions(academyId, records, now) {
  let status;
  try {
    status = await mlClient.request('/models/status', { academyId, ...STATUS_BUDGET });
  } catch (error) {
    const off = insights.describeModel(null, null, error);
    return { models: { academic: off, fee: off }, feeRisk: null, forecasts: null };
  }
  const models = {
    academic: insights.describeModel('academic', status.performance),
    fee: insights.describeModel('fee', status.fee_risk),
  };
  const today = isoDay(now);
  // Mirrors the training window: attendance strictly before today.
  const history = records.attendance.filter((a) => a.logDate < today && new Date(a.recordedAt) < now);

  const scoreFees = async () => {
    if (!models.fee.active) return null;
    try {
      const ids = records.students.map((s) => s.id);
      const features = buildFeeFeatures(ids, records.challans.filter((c) => new Date(c.issueDate) < now), history, now);
      const scored = ids.filter((id) => features.get(id).has_open_bill);
      const batch = await mlClient.predictBatch(scored.map((id) => features.get(id)), 'fee-risk', academyId, PREDICT_BUDGET);
      return new Map(batch.results.map((r, i) => [scored[i], { band: BANDS[r.risk_category] || null }]));
    } catch (error) {
      models.fee = { ...models.fee, active: false, summary: 'The AI fee forecast could not be calculated just now. Fee insights below use records only.' };
      return null;
    }
  };
  const forecastMarks = async () => {
    if (!models.academic.active) return null;
    try {
      const rows = buildPerformanceFeatures(records.marks.filter((m) => new Date(m.date) < now), history);
      const batch = await mlClient.predictBatch(rows, 'performance', academyId, PREDICT_BUDGET);
      const forecasts = new Map();
      rows.forEach((row, i) => {
        const predicted = batch.results[i]?.predicted_marks;
        if (predicted === undefined || predicted === null) return;
        const current = forecasts.get(row.studentId);
        if (!current || predicted < current.predicted) forecasts.set(row.studentId, { subject: row.subject, predicted });
      });
      return forecasts;
    } catch (error) {
      models.academic = { ...models.academic, active: false, summary: 'AI forecasts could not be calculated just now. Academic insights below use records only.' };
      return null;
    }
  };
  const [feeRisk, forecasts] = await Promise.all([scoreFees(), forecastMarks()]);
  return { models, feeRisk, forecasts };
}

// Short per-academy cache so the dashboard, the student list, the detail view
// and questions asked in the same visit don't recompute (and re-score) the
// whole academy. Keyed strictly by academyId; ?refresh=1 bypasses it.
const CACHE = new Map();
const cacheMs = () => Number(process.env.INSIGHTS_CACHE_MS ?? 30000);

async function academyInsights(academyId, { refresh = false } = {}) {
  const hit = CACHE.get(academyId);
  if (!refresh && hit && Date.now() - hit.at < cacheMs()) return hit.value;
  const promise = (async () => {
    const now = new Date();
    const records = await loadRecords(academyId, now);
    const predictions = await loadPredictions(academyId, records, now);
    const profiles = insights.buildProfiles(records, predictions, now);
    const sections = new Map();
    for (const s of records.students) {
      for (const sec of s.sections) {
        const entry = sections.get(sec.id) || { id: sec.id, label: sec.label, students: 0 };
        entry.students += 1;
        sections.set(sec.id, entry);
      }
    }
    return { now, records, profiles, models: predictions.models,
      sections: [...sections.values()].sort((a, b) => a.label.localeCompare(b.label, undefined, { numeric: true })) };
  })();
  CACHE.set(academyId, { at: Date.now(), value: promise });
  promise.catch(() => CACHE.delete(academyId));
  return promise;
}

const scopeProfiles = (data, sectionId) =>
  (sectionId ? data.profiles.filter((p) => p.sectionIds.includes(sectionId)) : data.profiles);

const badRequest = (res, message) => res.status(400).json({ success: false, message });
const sectionParam = z.string().trim().min(1).max(64).optional();

function requireSection(data, sectionId, res) {
  if (sectionId && !data.sections.some((s) => s.id === sectionId)) {
    res.status(404).json({ success: false, message: 'Class section not found in this academy.' });
    return false;
  }
  return true;
}

// --- Handlers --------------------------------------------------------------

const dashboard = async (req, res, next) => {
  try {
    const sectionId = sectionParam.safeParse(req.query.sectionId || undefined);
    if (!sectionId.success) return badRequest(res, 'sectionId is invalid.');
    const data = await academyInsights(req.academyId, { refresh: req.query.refresh === '1' });
    if (!requireSection(data, sectionId.data, res)) return undefined;
    const body = insights.buildDashboard({
      records: data.records, profiles: scopeProfiles(data, sectionId.data), models: data.models, now: data.now,
      scope: { sectionId: sectionId.data, sections: data.sections },
    });
    return res.json({ success: true, data: body });
  } catch (error) { return next(error); }
};

const RECOMMENDATION_ID = /^(attendance|declining|fees_overdue|fee_risk|forecast|subject:.{1,100})$/;

const listQuery = z.object({
  search: z.string().trim().max(100).optional(),
  risk: z.enum(['high', 'medium', 'low', 'insufficient_data', 'attention']).optional(),
  recommendation: z.string().trim().regex(RECOMMENDATION_ID).optional(),
  sectionId: sectionParam,
  // 'recommendation' keeps the order the recommendation ranks its students in.
  sort: z.enum(['priority', 'name', 'average', 'recommendation']).optional(),
  page: z.coerce.number().int().min(1).max(10000).default(1),
  pageSize: z.coerce.number().int().min(1).max(100).default(20),
});

const challanStatus = (c, now) => {
  const open = c.status !== 'PAID' || !c.paidAt || new Date(c.paidAt) > now;
  if (!open) return 'PAID';
  return c.status === 'OVERDUE' || new Date(c.dueDate) < now ? 'OVERDUE' : 'PENDING';
};

/** Linked parents' contact details (admin-only route, academy-scoped). */
async function parentContacts(academyId, studentIds) {
  if (!studentIds.length) return new Map();
  const links = await prisma.parentStudent.findMany({
    where: { studentId: { in: studentIds }, student: { academyId }, parent: { academyId } },
    select: { studentId: true, parent: { select: { fullName: true, phoneNumber: true, email: true } } },
  });
  const out = new Map();
  for (const l of links) {
    out.set(l.studentId, [...(out.get(l.studentId) || []),
      { name: l.parent.fullName, phone: l.parent.phoneNumber || null, email: l.parent.email || null }]);
  }
  return out;
}

/**
 * The record-level facts a recommendation is based on, for one student, so the
 * drill-down shows why the student is on the list (and nothing invented).
 */
function focusFacts(rec, member, data, parents) {
  const p = member.p;
  const focus = { reason: member.detail, subjects: p.subjects.map((s) => ({ subject: s.subject, average: s.average, latest: s.latest, assessments: s.assessments })) };
  const recentMarks = (subject) => data.records.marks
    .filter((m) => m.studentId === p.studentId && (!subject || m.subject === subject))
    .sort((a, b) => new Date(a.date) - new Date(b.date)).slice(-6)
    .map((m) => ({ date: m.date, title: m.title, subject: m.subject, percentage: round(m.percentage) }));
  if (rec.category === 'attendance') {
    focus.attendance = p.attendance;
    focus.parents = parents.get(p.studentId) || [];
  } else if (rec.category === 'fees') {
    focus.fees = p.fees;
    focus.challans = data.records.challans.filter((c) => c.studentId === p.studentId)
      .map((c) => ({ ...c, state: challanStatus(c, data.now) }))
      .filter((c) => c.state !== 'PAID')
      .sort((a, b) => new Date(a.dueDate) - new Date(b.dueDate))
      .map((c) => ({ number: c.challanNumber || null, period: c.billingPeriod,
        label: insights.monthLabel(c.billingPeriod || monthKey(c.dueDate)),
        amount: round(c.totalAmount, 2), dueDate: c.dueDate, status: c.state }));
    focus.parents = parents.get(p.studentId) || [];
    if (rec.id === 'fee_risk') focus.fee_risk = p.fee_risk;
  } else if (rec.id === 'declining') {
    focus.declines = p.declines;
    focus.recent_marks = recentMarks(null);
  } else if (rec.id === 'forecast') {
    focus.forecast = { ...p.forecast, reliability: data.models.academic.reliability || null };
    focus.recent_marks = recentMarks(p.forecast?.subject);
  } else if (rec.subject) {
    focus.subject = p.subjects.find((s) => s.subject === rec.subject) || null;
    focus.recent_marks = recentMarks(rec.subject);
    // The subject teacher(s) of the classes the student was assessed in.
    focus.teachers = [...new Set(data.records.marks
      .filter((m) => m.studentId === p.studentId && m.subject === rec.subject && m.teacher)
      .map((m) => m.teacher))];
    focus.class_label = p.classLabel;
  }
  return focus;
}

const students = async (req, res, next) => {
  try {
    const parsed = listQuery.safeParse(Object.fromEntries(Object.entries(req.query).filter(([, v]) => v !== '')));
    if (!parsed.success) return badRequest(res, parsed.error.issues.map((i) => `${i.path.join('.')}: ${i.message}`).join('; '));
    const q = parsed.data;
    const data = await academyInsights(req.academyId, { refresh: req.query.refresh === '1' });
    if (!requireSection(data, q.sectionId, res)) return undefined;
    const scoped = scopeProfiles(data, q.sectionId);
    // A recommendation narrows the list to exactly the students behind it
    // (same rules as the dashboard card). If it no longer applies, the list
    // is empty and `recommendation` is null, so the app shows an empty state.
    const rec = q.recommendation
      ? insights.recommendationMembers(q.recommendation, { records: data.records, profiles: scoped, models: data.models })
      : null;
    const pool = q.recommendation ? (rec ? rec.members.map((m) => m.p) : []) : scoped;
    const counts = { high: 0, medium: 0, low: 0, insufficient_data: 0 };
    for (const p of pool) counts[p.risk] += 1;
    const needle = (q.search || '').toLowerCase();
    let rows = pool.filter((p) => (!q.risk || (q.risk === 'attention' ? ['high', 'medium'].includes(p.risk) : p.risk === q.risk))
      && (!needle || p.name.toLowerCase().includes(needle) || String(p.rollNumber || '').toLowerCase().includes(needle)));
    const sort = q.sort || (q.recommendation ? 'recommendation' : 'priority');
    const byName = (a, b) => a.name.localeCompare(b.name);
    if (sort !== 'recommendation' || !q.recommendation) {
      rows = rows.sort(sort === 'name' ? byName
        : sort === 'average' ? (a, b) => (a.average ?? 101) - (b.average ?? 101) || byName(a, b)
          : (a, b) => b.priority - a.priority || byName(a, b));
    }
    const total = rows.length;
    const start = (q.page - 1) * q.pageSize;
    const pageRows = rows.slice(start, start + q.pageSize);
    let items = pageRows.map(insights.summarize);
    if (rec) {
      const byId = new Map(rec.members.map((m) => [m.p.studentId, m]));
      const parents = ['attendance', 'fees'].includes(rec.category)
        ? await parentContacts(req.academyId, pageRows.map((p) => p.studentId)) : new Map();
      items = items.map((item) => ({ ...item, focus: focusFacts(rec, byId.get(item.studentId), data, parents) }));
    }
    const { members: _members, ...header } = rec || {};
    return res.json({ success: true, data: {
      items,
      page: q.page, pageSize: q.pageSize, total, totalPages: Math.max(1, Math.ceil(total / q.pageSize)),
      counts, sections: data.sections, generated_at: data.now.toISOString(),
      ...(q.recommendation ? {
        recommendation_id: q.recommendation,
        recommendation: rec ? { ...header, count: rec.members.length } : null,
        ai: rec && rec.id === 'forecast' ? data.models.academic : (rec && rec.id === 'fee_risk' ? data.models.fee : undefined),
      } : {}),
    } });
  } catch (error) { return next(error); }
};

const student = async (req, res, next) => {
  try {
    const id = z.string().trim().min(1).max(64).safeParse(req.params.studentId);
    if (!id.success) return badRequest(res, 'studentId is invalid.');
    const data = await academyInsights(req.academyId);
    const profile = data.profiles.find((p) => p.studentId === id.data);
    if (!profile) return res.status(404).json({ success: false, message: 'Student not found in this academy.' });

    // Full history for this one student (academy-scoped, beyond the 90-day window).
    const [marks, attendance] = await Promise.all([
      prisma.testMark.findMany({
        where: { academyId: req.academyId, studentId: id.data, percentage: { gte: 0, lte: 100 }, quiz: { academyId: req.academyId } },
        select: { subject: true, percentage: true, marksObtained: true, totalMarks: true, gradeLetter: true, updatedAt: true,
          quiz: { select: { title: true, testDate: true, createdAt: true } } },
      }),
      prisma.attendanceRecord.findMany({
        where: { academyId: req.academyId, studentId: id.data },
        select: { logDate: true, status: true },
        orderBy: { logDate: 'desc' },
      }),
    ]);
    const history = marks.map((m) => ({
      date: m.quiz?.testDate || m.quiz?.createdAt || m.updatedAt, title: m.quiz?.title || 'Assessment', subject: m.subject,
      percentage: round(Number(m.percentage)), marks: `${Number(m.marksObtained)}/${Number(m.totalMarks)}`, grade: m.gradeLetter,
    })).sort((a, b) => new Date(a.date) - new Date(b.date));
    const monthly = new Map();
    for (const h of history) {
      const key = monthKey(h.date); if (!key) continue;
      monthly.set(key, [...(monthly.get(key) || []), h.percentage]);
    }
    const attMonthly = new Map();
    for (const a of attendance) {
      const key = String(a.logDate).slice(0, 7);
      const b = attMonthly.get(key) || { month: key, label: insights.monthLabel(key), present: 0, late: 0, absent: 0, total: 0 };
      b.total += 1;
      if (a.status === 'PRESENT') b.present += 1; else if (a.status === 'LATE') b.late += 1; else b.absent += 1;
      attMonthly.set(key, b);
    }
    const challans = data.records.challans.filter((c) => c.studentId === id.data)
      .sort((a, b) => new Date(b.dueDate) - new Date(a.dueDate))
      .map((c) => {
        const open = c.status !== 'PAID' || !c.paidAt || new Date(c.paidAt) > data.now;
        return { period: c.billingPeriod, label: insights.monthLabel(c.billingPeriod || monthKey(c.dueDate)),
          amount: round(c.totalAmount, 2), dueDate: c.dueDate, paidAt: c.paidAt,
          status: !open ? 'PAID' : (c.status === 'OVERDUE' || new Date(c.dueDate) < data.now ? 'OVERDUE' : 'PENDING') };
      });
    return res.json({ success: true, data: {
      profile,
      academic_history: history.slice(-60),
      monthly_average: [...monthly.entries()].sort(([a], [b]) => a.localeCompare(b))
        .map(([month, values]) => ({ month, label: insights.monthLabel(month), average: round(mean(values)), assessments: values.length })),
      attendance: {
        window_days: insights.RULES.attendanceWindowDays,
        recent: profile.attendance,
        monthly: [...attMonthly.values()].sort((a, b) => a.month.localeCompare(b.month)).slice(-6)
          .map((b) => ({ ...b, pct: round((100 * (b.present + b.late)) / b.total) })),
        recent_absences: attendance.filter((a) => a.status === 'ABSENT').slice(0, 10).map((a) => a.logDate),
      },
      fees: { ...profile.fees, challans: challans.slice(0, 12) },
      ai: { academic_forecast: data.models.academic, fee_forecast: data.models.fee },
      generated_at: data.now.toISOString(),
    } });
  } catch (error) { return next(error); }
};

const askBody = z.object({ question: z.string().trim().min(3).max(300), sectionId: sectionParam });

const ask = async (req, res, next) => {
  try {
    const parsed = askBody.safeParse(req.body || {});
    if (!parsed.success) return badRequest(res, 'Please ask a question of 3 to 300 characters.');
    const { question, sectionId } = parsed.data;
    const data = await academyInsights(req.academyId);
    if (!requireSection(data, sectionId, res)) return undefined;
    const profiles = scopeProfiles(data, sectionId);
    const dash = insights.buildDashboard({ records: data.records, profiles, models: data.models, now: data.now, scope: { sectionId } });
    const ids = new Set(profiles.map((p) => p.studentId));
    const answer = insights.answerQuestion(question, { dashboard: dash, profiles, marks: data.records.marks.filter((m) => ids.has(m.studentId)) });
    return res.json({ success: true, data: { ...answer, generated_at: data.now.toISOString() } });
  } catch (error) { return next(error); }
};

module.exports = { dashboard, students, student, ask, _clearCache: () => CACHE.clear(), _focusFacts: focusFacts };
