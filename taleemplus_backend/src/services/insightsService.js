/**
 * Admin "AI Insights" — pure computations over one academy's records.
 *
 * Inputs are already academy-scoped by the caller (see
 * controllers/insightsController.js). Nothing in this module performs I/O or
 * invents a value:
 *  - every count, average and amount is aggregated from the records passed in;
 *  - every student concern quotes the record-level fact that triggered it;
 *  - model outputs (forecasts / fee-risk bands) are used only when the ML
 *    service reports a validated production model, are labelled as
 *    forecasts, and never replace the underlying facts;
 *  - when there is nothing to aggregate the result is an empty list / null so
 *    the client can render an honest empty state.
 *
 * Technical model metrics are intentionally NOT part of this payload: the
 * admin sees a plain-language reliability statement instead. Raw metrics stay
 * available to developers through GET /admin/ml/metrics and /admin/ml/analytics.
 */

const { round, mean, monthKey, sectionLabel } = require('./mlAnalyticsService');

const RULES = Object.freeze({
  excellent: 80, // performance band: average >= 80
  pass: 50, // below this average a student "needs improvement"
  academicCritical: 40, // average below this is a high-severity concern
  attendanceLow: 75, // attendance below this (last 90 days) is a concern
  attendanceCritical: 60, // ... and below this a high-severity concern
  attendanceMinRecords: 5, // fewer records are too few to judge attendance
  sharpDrop: 15, // points lost between the last two assessments in a subject
  consecutiveDrop: 10, // minimum total fall over 3 strictly decreasing results (noise guard)
  attendanceWindowDays: 90,
});

const RISK_RULE = 'High: average below 40%, attendance below 60%, or both an academic and an attendance concern. '
  + 'Medium: one concern (average below 50%, marks falling across recent assessments, attendance below 75%, '
  + 'or an AI forecast below 50%). Low: none of these. Fee matters are shown separately and do not change the academic risk level.';

const SUGGESTED_QUESTIONS = Object.freeze([
  'Which class has the lowest academic performance?',
  'Which subject needs the most attention?',
  'How many students are at high risk?',
  'Which students have declining academic performance?',
  'What is the current fee collection percentage?',
  'Which students should teachers contact first?',
  'Which students have low attendance?',
  'How much fee is overdue?',
]);

const money = (value) => `Rs ${Math.round(Number(value) || 0).toLocaleString('en-US')}`;
const pct = (value) => (value === null || value === undefined ? 'n/a' : `${round(value)}%`);
const utcDay = (value) => Math.floor(new Date(value).getTime() / 86400000);
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const monthLabel = (key) => {
  const [y, m] = String(key || '').split('-').map(Number);
  return y && m ? `${MONTHS[m - 1]} ${y}` : String(key || '');
};

const groupBy = (rows, key) => {
  const map = new Map();
  for (const row of rows) {
    const k = typeof key === 'function' ? key(row) : row[key];
    if (!map.has(k)) map.set(k, []);
    map.get(k).push(row);
  }
  return map;
};

/** Marks in a stable chronological order (date, then title). */
const chronological = (marks) => [...marks].sort((a, b) =>
  (new Date(a.date) - new Date(b.date)) || String(a.title || '').localeCompare(String(b.title || '')));

const isOpen = (c, now) => c.status !== 'PAID' || !c.paidAt || new Date(c.paidAt) > now;
const isOverdue = (c, now) => isOpen(c, now) && (c.status === 'OVERDUE' || new Date(c.dueDate) < now);

// ---------------------------------------------------------------------------
// Per-student facts
// ---------------------------------------------------------------------------

function subjectHistory(marks) {
  return [...groupBy(chronological(marks), 'subject').entries()].map(([subject, list]) => {
    const values = list.map((m) => m.percentage);
    return {
      subject,
      assessments: values.length,
      average: round(mean(values)),
      latest: values.length ? round(values[values.length - 1]) : null,
      previous: values.length > 1 ? round(values[values.length - 2]) : null,
      values,
    };
  }).sort((a, b) => a.subject.localeCompare(b.subject));
}

/** Subjects where marks fell across consecutive assessments (or dropped sharply). */
function declines(subjects) {
  const out = [];
  for (const s of subjects) {
    const v = s.values;
    if (v.length >= 3) {
      const [a, b, c] = v.slice(-3);
      if (a > b && b > c && a - c >= RULES.consecutiveDrop) {
        out.push({ subject: s.subject, kind: 'consecutive', from: round(a), to: round(c), values: [a, b, c].map((x) => round(x)) });
        continue;
      }
    }
    if (v.length >= 2) {
      const [prev, last] = v.slice(-2);
      if (prev - last >= RULES.sharpDrop) {
        out.push({ subject: s.subject, kind: 'drop', from: round(prev), to: round(last), values: [prev, last].map((x) => round(x)) });
      }
    }
  }
  return out;
}

function attendanceFacts(records) {
  const total = records.length;
  const present = records.filter((r) => r.status === 'PRESENT').length;
  const late = records.filter((r) => r.status === 'LATE').length;
  const absent = total - present - late;
  return {
    total, present, late, absent,
    pct: total ? round((100 * (present + late)) / total) : null,
    judged: total >= RULES.attendanceMinRecords,
  };
}

function feeFacts(challans, now) {
  const open = challans.filter((c) => isOpen(c, now));
  const overdue = open.filter((c) => isOverdue(c, now));
  const paid = challans.filter((c) => c.status === 'PAID' && c.paidAt && new Date(c.paidAt) <= now);
  const delays = paid.map((c) => Math.max(0, utcDay(c.paidAt) - utcDay(c.dueDate)));
  const lateDelays = delays.filter((d) => d > 0);
  return {
    challans: challans.length,
    outstanding: round(open.reduce((s, c) => s + (Number(c.totalAmount) || 0), 0), 2),
    open_challans: open.length,
    overdue_amount: round(overdue.reduce((s, c) => s + (Number(c.totalAmount) || 0), 0), 2),
    overdue_challans: overdue.length,
    paid_challans: paid.length,
    paid_late: lateDelays.length,
    average_days_late: lateDelays.length ? round(mean(lateDelays)) : null,
  };
}

const performanceBand = (average) => {
  if (average === null || average === undefined) return null;
  if (average >= RULES.excellent) return 'excellent';
  if (average >= RULES.pass) return 'average';
  return 'needs_improvement';
};

/**
 * One student's full profile: facts, concerns (each quoting its evidence),
 * the resulting risk level and recommended actions.
 *
 * @param feeRisk     { band: 'High'|'Medium'|'Low' } from a production model, or null
 * @param forecast    { subject, predicted } lowest next-assessment forecast, or null
 */
function studentProfile(student, { marks = [], challans = [], attendance = [], feeRisk = null, forecast = null, now = new Date() }) {
  const ordered = chronological(marks);
  const values = ordered.map((m) => m.percentage);
  const average = round(mean(values));
  const subjects = subjectHistory(ordered);
  const falling = declines(subjects);
  const att = attendanceFacts(attendance);
  const fees = feeFacts(challans, now);
  const latestMark = ordered[ordered.length - 1] || null;
  const concerns = [];

  if (average !== null && average < RULES.pass) {
    concerns.push({ type: 'academic', category: 'academic', severity: average < RULES.academicCritical ? 'high' : 'medium',
      text: `Average ${pct(average)} across ${values.length} assessment${values.length === 1 ? '' : 's'} (below ${RULES.pass}%).` });
  }
  for (const d of falling) {
    concerns.push({ type: 'decline', category: 'academic', severity: 'medium', subject: d.subject,
      text: d.kind === 'consecutive'
        ? `${d.subject} marks fell in consecutive assessments (${d.values.join('% → ')}%).`
        : `${d.subject} marks dropped ${round(d.from - d.to)} points (${d.from}% → ${d.to}%).` });
  }
  if (forecast && forecast.predicted !== null && forecast.predicted < RULES.pass) {
    concerns.push({ type: 'forecast', category: 'academic', severity: 'medium', subject: forecast.subject,
      text: `AI forecast for the next ${forecast.subject} assessment is below ${RULES.pass}% (about ${Math.round(forecast.predicted)}%).` });
  }
  if (att.judged && att.pct < RULES.attendanceLow) {
    concerns.push({ type: 'attendance', category: 'attendance', severity: att.pct < RULES.attendanceCritical ? 'high' : 'medium',
      text: `Attendance ${pct(att.pct)} over the last ${RULES.attendanceWindowDays} days (${att.absent} of ${att.total} sessions missed).` });
  }
  if (fees.overdue_challans > 0) {
    concerns.push({ type: 'fee_overdue', category: 'fees', severity: 'medium',
      text: `${fees.overdue_challans} overdue fee challan${fees.overdue_challans === 1 ? '' : 's'} (${money(fees.overdue_amount)}).` });
  }
  if (feeRisk && feeRisk.band === 'High') {
    const history = fees.paid_challans
      ? `paid ${fees.paid_late} of ${fees.paid_challans} past bills late${fees.average_days_late ? `, ${fees.average_days_late} days late on average` : ''}`
      : 'no completed payment history yet';
    concerns.push({ type: 'fee_risk', category: 'fees', severity: 'medium',
      text: `AI fee forecast: high chance the open bill is paid late (${history}).` });
  }

  const academic = concerns.filter((c) => c.category === 'academic');
  const attendanceConcerns = concerns.filter((c) => c.category === 'attendance');
  const insufficient = values.length === 0 && !att.judged;
  let risk = 'low';
  if (insufficient) risk = 'insufficient_data';
  else if ([...academic, ...attendanceConcerns].some((c) => c.severity === 'high') || (academic.length && attendanceConcerns.length)) risk = 'high';
  else if (academic.length || attendanceConcerns.length) risk = 'medium';

  const weakest = subjects.filter((s) => s.average !== null && s.average < RULES.pass)
    .sort((a, b) => a.average - b.average)[0] || null;
  const actions = [];
  const add = (text) => { if (!actions.includes(text)) actions.push(text); };
  if (attendanceConcerns.length) add(`Contact parents about attendance (${pct(att.pct)} over the last ${RULES.attendanceWindowDays} days).`);
  if (weakest) add(`Arrange additional support in ${weakest.subject} (average ${pct(weakest.average)}).`);
  if (risk === 'high' && average !== null && average < RULES.pass) add('Discuss academic progress with the parents and class teacher.');
  for (const d of falling) add(`Ask the ${d.subject} teacher to review recent results (${d.from}% → ${d.to}%).`);
  if (forecast && forecast.predicted !== null && forecast.predicted < RULES.pass && !weakest) {
    add(`Monitor ${forecast.subject} closely before the next assessment.`);
  }
  if (fees.overdue_challans > 0) add(`Follow up on overdue fees (${money(fees.overdue_amount)}).`);
  else if (feeRisk && feeRisk.band === 'High') add('Send a fee reminder before the due date.');

  const levelWeight = { high: 3, medium: 2, low: 1, insufficient_data: 0 }[risk];
  const priority = round(levelWeight * 1000
    + concerns.filter((c) => c.category !== 'fees').length * 100
    + (average === null ? 0 : (100 - average))
    + (att.pct === null ? 0 : (100 - att.pct) / 2), 1);

  const sections = student.sections || [];
  const classLabel = sections.length ? sections.map((s) => s.label).join(' · ')
    : (latestMark?.classLabel || 'Not assigned');

  return {
    studentId: student.id,
    name: student.fullName,
    is_demo: Boolean(student.isDemo),
    rollNumber: student.rollNumber || sections.find((s) => s.rollNumber)?.rollNumber || null,
    classLabel,
    sectionIds: sections.map((s) => s.id),
    risk,
    priority,
    performance_band: performanceBand(average),
    average,
    assessments: values.length,
    latest: latestMark ? { subject: latestMark.subject, percentage: round(latestMark.percentage), date: latestMark.date } : null,
    trend: falling.length ? 'declining'
      : (values.length >= 2 && values[values.length - 1] - values[values.length - 2] >= 10 ? 'improving' : (values.length >= 2 ? 'stable' : null)),
    subjects: subjects.map(({ values: _v, ...rest }) => rest),
    declines: falling,
    attendance: att,
    fees,
    fee_risk: feeRisk ? feeRisk.band : null,
    forecast: forecast && forecast.predicted !== null ? { subject: forecast.subject, predicted: round(forecast.predicted) } : null,
    concerns,
    actions: actions.length ? actions : ['No action needed — keep monitoring regular results and attendance.'],
  };
}

/** The compact list-row view of a profile. */
const summarize = (p) => ({
  studentId: p.studentId, name: p.name, is_demo: p.is_demo, rollNumber: p.rollNumber, classLabel: p.classLabel, sectionIds: p.sectionIds,
  risk: p.risk, performance_band: p.performance_band, average: p.average, assessments: p.assessments,
  attendance_pct: p.attendance.judged ? p.attendance.pct : null, trend: p.trend,
  overdue_amount: p.fees.overdue_amount, fee_risk: p.fee_risk,
  concerns: p.concerns.map((c) => c.text), primary_action: p.actions[0], priority: p.priority,
});

// ---------------------------------------------------------------------------
// Academy-level aggregates
// ---------------------------------------------------------------------------

function examComparison(marks) {
  // Per subject: each student's latest result vs their previous one, averaged.
  const bySubject = new Map();
  for (const [key, list] of groupBy(marks, (m) => `${m.studentId}\u0000${m.subject}`)) {
    if (list.length < 2) continue;
    const ordered = chronological(list);
    const subject = key.split('\u0000')[1];
    const bucket = bySubject.get(subject) || { subject, previous: [], current: [] };
    bucket.previous.push(ordered[ordered.length - 2].percentage);
    bucket.current.push(ordered[ordered.length - 1].percentage);
    bySubject.set(subject, bucket);
  }
  return [...bySubject.values()].map((b) => {
    const previous = round(mean(b.previous)); const current = round(mean(b.current));
    return { subject: b.subject, previous, current, change: round(current - previous), students: b.current.length };
  }).sort((a, b) => a.subject.localeCompare(b.subject));
}

function monthlyTrend(marks) {
  return [...groupBy(marks.filter((m) => monthKey(m.date)), (m) => monthKey(m.date)).entries()]
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([month, list]) => ({ month, label: monthLabel(month), average: round(mean(list.map((m) => m.percentage))),
      assessments: list.length, students: new Set(list.map((m) => m.studentId)).size }));
}

function classPerformance(marks) {
  return [...groupBy(marks, (m) => m.classKey).values()].map((list) => ({
    key: list[0].classKey, label: list[0].classLabel, sectionId: list[0].sectionId || null,
    average: round(mean(list.map((m) => m.percentage))), assessments: list.length,
    students: new Set(list.map((m) => m.studentId)).size,
  })).sort((a, b) => a.label.localeCompare(b.label, undefined, { numeric: true }));
}

function subjectAnalysis(marks) {
  const list = [...groupBy(marks, 'subject').entries()].map(([subject, rows]) => {
    const perStudent = [...groupBy(rows, 'studentId').values()].map((r) => mean(r.map((m) => m.percentage)));
    const below = perStudent.filter((v) => v < RULES.pass).length;
    const average = round(mean(rows.map((m) => m.percentage)));
    const share = perStudent.length ? below / perStudent.length : 0;
    return { subject, average, assessments: rows.length, students: perStudent.length, below_pass: below,
      share_below_pass: round(share * 100), needs_attention: average < 60 || (perStudent.length >= 3 && share >= 0.25) };
  }).sort((a, b) => b.average - a.average || a.subject.localeCompare(b.subject));
  return {
    strongest: list[0] ? { subject: list[0].subject, average: list[0].average } : null,
    weakest: list.length > 1 ? { subject: list[list.length - 1].subject, average: list[list.length - 1].average } : null,
    list,
    needs_attention: list.filter((s) => s.needs_attention).sort((a, b) => a.average - b.average).map((s) => s.subject),
  };
}

function feeSummary(challans, now) {
  const buckets = new Map();
  let billed = 0; let collected = 0; let pending = 0; let overdue = 0; let overdueCount = 0;
  for (const c of challans) {
    const amount = Number(c.totalAmount) || 0;
    const period = c.billingPeriod || monthKey(c.dueDate);
    const b = buckets.get(period) || { period, label: monthLabel(period), billed: 0, collected: 0, pending: 0, overdue: 0, challans: 0 };
    b.billed += amount; b.challans += 1; billed += amount;
    if (!isOpen(c, now)) { b.collected += amount; collected += amount; }
    else if (isOverdue(c, now)) { b.overdue += amount; overdue += amount; overdueCount += 1; }
    else { b.pending += amount; pending += amount; }
    if (period) buckets.set(period, b);
  }
  const monthly = [...buckets.values()].sort((a, b) => a.period.localeCompare(b.period)).map((b) => ({
    period: b.period, label: b.label, billed: round(b.billed, 2), collected: round(b.collected, 2),
    pending: round(b.pending, 2), overdue: round(b.overdue, 2), challans: b.challans,
    collection_rate: b.billed > 0 ? round((100 * b.collected) / b.billed) : null,
  }));
  return {
    currency: 'PKR', challans: challans.length,
    billed: round(billed, 2), collected: round(collected, 2), pending: round(pending, 2), overdue: round(overdue, 2),
    overdue_challans: overdueCount,
    collection_rate: billed > 0 ? round((100 * collected) / billed) : null,
    monthly,
  };
}

const studentRef = (p, detail) => ({ studentId: p.studentId, name: p.name, classLabel: p.classLabel, risk: p.risk, detail });

/**
 * Every recommendation with the FULL ordered list of students behind it
 * (`members`: [{ p, detail }]). The dashboard shows the first five; the
 * recommendation drill-down (`/insights/students?recommendation=<id>`) lists
 * them all, so both are computed by the same rules and always agree.
 */
function recommendationSpecs(profiles, subjects, models) {
  const out = [];
  const lowAttendance = profiles.filter((p) => p.concerns.some((c) => c.type === 'attendance'))
    .sort((a, b) => a.attendance.pct - b.attendance.pct);
  if (lowAttendance.length) {
    out.push({ id: 'attendance', category: 'attendance',
      priority: lowAttendance.some((p) => p.attendance.pct < RULES.attendanceCritical) ? 'high' : 'medium',
      title: `Contact parents of ${lowAttendance.length} student${lowAttendance.length === 1 ? '' : 's'} with attendance below ${RULES.attendanceLow}%`,
      detail: `Based on attendance marked in the last ${RULES.attendanceWindowDays} days. Lowest: ${lowAttendance[0].name} (${pct(lowAttendance[0].attendance.pct)}).`,
      members: lowAttendance.map((p) => ({ p, detail: `Attendance ${pct(p.attendance.pct)} · ${p.attendance.absent} absences` })) });
  }
  for (const s of subjects.list.filter((x) => x.below_pass > 0).sort((a, b) => b.below_pass - a.below_pass || a.average - b.average).slice(0, 2)) {
    const struggling = profiles.map((p) => ({ p, sub: p.subjects.find((x) => x.subject === s.subject) }))
      .filter(({ sub }) => sub && sub.average !== null && sub.average < RULES.pass)
      .sort((a, b) => a.sub.average - b.sub.average);
    out.push({ id: `subject:${s.subject}`, category: 'academic', subject: s.subject, priority: s.needs_attention ? 'high' : 'medium',
      title: `Arrange additional classes in ${s.subject}`,
      detail: `${struggling.length} student${struggling.length === 1 ? '' : 's'} average below ${RULES.pass}% in ${s.subject} (subject average ${pct(s.average)}).`,
      members: struggling.map(({ p, sub }) => ({ p, detail: `${s.subject} average ${pct(sub.average)}` })) });
  }
  const falling = profiles.filter((p) => p.declines.length)
    .sort((a, b) => Math.max(...b.declines.map((d) => d.from - d.to)) - Math.max(...a.declines.map((d) => d.from - d.to)));
  if (falling.length) {
    out.push({ id: 'declining', category: 'academic', priority: 'medium',
      title: `Review ${falling.length} student${falling.length === 1 ? '' : 's'} whose marks are falling`,
      detail: 'Marks fell in consecutive assessments or dropped sharply in at least one subject.',
      members: falling.map((p) => ({ p, detail: p.concerns.find((c) => c.type === 'decline').text })) });
  }
  const overdue = profiles.filter((p) => p.fees.overdue_challans > 0).sort((a, b) => b.fees.overdue_amount - a.fees.overdue_amount);
  if (overdue.length) {
    const amount = overdue.reduce((s, p) => s + p.fees.overdue_amount, 0);
    out.push({ id: 'fees_overdue', category: 'fees', priority: 'medium',
      title: `Follow up on overdue fees from ${overdue.length} student${overdue.length === 1 ? '' : 's'}`,
      detail: `${money(amount)} is past its due date.`,
      members: overdue.map((p) => ({ p, detail: `${money(p.fees.overdue_amount)} overdue` })) });
  }
  if (models.fee.active) {
    const flagged = profiles.filter((p) => p.fee_risk === 'High' && p.fees.overdue_challans === 0);
    if (flagged.length) {
      out.push({ id: 'fee_risk', category: 'fees', priority: 'medium',
        title: `Send early fee reminders to ${flagged.length} student${flagged.length === 1 ? '' : 's'}`,
        detail: `The AI fee forecast flags a high chance of late payment on their open bill (${models.fee.reliability} reliability).`,
        members: flagged.map((p) => ({ p, detail: `${money(p.fees.outstanding)} open` })) });
    }
  }
  if (models.academic.active) {
    const forecastLow = profiles.filter((p) => p.forecast && p.forecast.predicted < RULES.pass && !(p.average !== null && p.average < RULES.pass));
    if (forecastLow.length) {
      out.push({ id: 'forecast', category: 'academic', priority: 'medium',
        title: `${forecastLow.length} student${forecastLow.length === 1 ? ' is' : 's are'} forecast to fall below ${RULES.pass}%`,
        detail: `Currently passing, but the AI forecast for their next assessment is below ${RULES.pass}% (${models.academic.reliability} reliability).`,
        members: forecastLow.map((p) => ({ p, detail: `${p.forecast.subject}: about ${Math.round(p.forecast.predicted)}%` })) });
    }
  }
  const order = { high: 0, medium: 1 };
  return out.sort((a, b) => order[a.priority] - order[b.priority] || b.members.length - a.members.length);
}

/** Card view of a recommendation (no member list). */
const recommendationHeader = ({ members, ...rec }) => ({ ...rec, count: members.length });

function recommendations(profiles, subjects, models) {
  return recommendationSpecs(profiles, subjects, models).map((spec) => ({
    ...recommendationHeader(spec),
    students: spec.members.slice(0, 5).map(({ p, detail }) => studentRef(p, detail)),
  }));
}

/**
 * The recommendation with this id for the students in scope, with all of its
 * members, or null when the recommendation no longer applies (e.g. the fees
 * were paid since the dashboard loaded). Uses the same marks the dashboard
 * uses, so the drill-down always matches the card.
 */
function recommendationMembers(id, { records, profiles, models }) {
  const ids = new Set(profiles.map((p) => p.studentId));
  const subjects = subjectAnalysis(records.marks.filter((m) => ids.has(m.studentId)));
  return recommendationSpecs(profiles, subjects, models).find((r) => r.id === id) || null;
}

// ---------------------------------------------------------------------------
// Model reliability, in plain language
// ---------------------------------------------------------------------------

const NOT_ACTIVE = {
  INSUFFICIENT_DATA: 'Still learning — not enough history has been recorded yet.',
  READY_TO_TRAIN: 'Enough history is available; the model will be trained in the next scheduled update.',
  TRAINING: 'Being updated with the latest records.',
  VALIDATED: 'A new model was trained but did not pass validation, so it is not used.',
  TRAINING_FAILED: 'The last update failed; insights below use records only.',
};

/** Converts the ML service status entry into an admin-facing description. */
function describeModel(kind, entry, serviceError = null) {
  if (serviceError || !entry) {
    return { active: false, reliability: null,
      summary: 'The AI forecasting service is temporarily unavailable. Insights below are calculated from records only.' };
  }
  if (entry.status !== 'PRODUCTION') {
    return { active: false, reliability: null, summary: NOT_ACTIVE[entry.status] || 'Not available yet. Insights below are calculated from records only.' };
  }
  const meta = entry.metadata || {};
  const metrics = meta.metrics?.metrics || {};
  // Holdout size and demo share, when the model was trained with that metadata.
  const evaluation = meta.metrics?.evaluation || {};
  const context = [
    evaluation.validation_rows ? `Tested on ${evaluation.validation_rows} later records it had not seen.` : '',
    typeof evaluation.demo_share === 'number' && evaluation.demo_share > 0
      ? `${Math.round(evaluation.demo_share * 100)}% of its training data comes from seeded demo students, so real-world reliability is unproven.`
      : '',
  ].filter(Boolean).join(' ');
  const withContext = (text) => (context ? `${text} ${context}` : text);
  if (kind === 'fee') {
    const auc = Number(metrics.roc_auc);
    if (!Number.isFinite(auc)) return { active: true, reliability: 'unverified', summary: 'Active, but its validation results are unavailable — treat it as a hint only.' };
    const reliability = auc >= 0.8 ? 'good' : auc >= 0.7 ? 'moderate' : 'limited';
    return { active: true, reliability, records: meta.records || null,
      summary: withContext(`Tested on past bills, it correctly ranked a late payer above an on-time payer about ${Math.round(auc * 100)} times in 100. `
        + (reliability === 'limited' ? 'Treat its flags as early-warning hints, not verdicts. ' : '')
        + 'Results are shown as risk bands; exact percentages are not shown because they are not calibrated.') };
  }
  const mae = Number(metrics.mae); const r2 = Number(metrics.r2);
  if (!Number.isFinite(mae)) return { active: true, reliability: 'unverified', summary: 'Active, but its validation results are unavailable — treat forecasts as hints only.' };
  const reliability = r2 >= 0.7 ? 'good' : r2 >= 0.4 ? 'moderate' : 'limited';
  return { active: true, reliability, records: meta.records || null,
    summary: withContext(`Tested on past results, forecasts were typically within about ${Math.round(mae)} marks of the actual score. `
      + (reliability === 'limited' ? 'Treat forecasts as hints only.' : 'Forecasts are indicative and never replace actual results.')) };
}

// ---------------------------------------------------------------------------
// Assembly
// ---------------------------------------------------------------------------

/**
 * Builds every student profile for the academy.
 * @param records { students, marks, challans, attendance } (academy-scoped)
 * @param predictions { feeRisk: Map(studentId → band) | null, forecasts: Map(studentId → {subject, predicted}) | null }
 */
function buildProfiles(records, predictions = {}, now = new Date()) {
  const marks = groupBy(records.marks, 'studentId');
  const challans = groupBy(records.challans, 'studentId');
  const attendance = groupBy(records.attendance, 'studentId');
  return records.students.map((student) => studentProfile(student, {
    marks: marks.get(student.id) || [],
    challans: challans.get(student.id) || [],
    attendance: attendance.get(student.id) || [],
    feeRisk: predictions.feeRisk?.get(student.id) || null,
    forecast: predictions.forecasts?.get(student.id) || null,
    now,
  }));
}

/** Dashboard payload for the students in scope (all, or one section). */
function buildDashboard({ records, profiles, models, now = new Date(), scope = {} }) {
  const ids = new Set(profiles.map((p) => p.studentId));
  const marks = records.marks.filter((m) => ids.has(m.studentId));
  const challans = records.challans.filter((c) => ids.has(c.studentId));
  const count = (pred) => profiles.filter(pred).length;
  const subjects = subjectAnalysis(marks);
  const attention = profiles.filter((p) => p.risk === 'high' || p.risk === 'medium').sort((a, b) => b.priority - a.priority);
  const notes = [];
  if (!marks.length) notes.push('No assessment results are recorded for these students yet.');
  if (!challans.length) notes.push('No fee challans are recorded for these students yet.');
  if (!records.attendance.some((a) => ids.has(a.studentId))) notes.push(`No attendance was marked in the last ${RULES.attendanceWindowDays} days.`);
  const demoStudents = profiles.filter((p) => p.is_demo).length;
  if (demoStudents) {
    notes.push(`${demoStudents} of ${profiles.length} students in this view are seeded demo records; `
      + 'their marks, attendance and fees are included in these figures and in the AI models.');
  }

  return {
    generated_at: now.toISOString(),
    scope: { sectionId: scope.sectionId || null, students: profiles.length, sections: scope.sections || [] },
    data_sources: { demo_students: demoStudents, real_students: profiles.length - demoStudents },
    overview: {
      total_students: profiles.length,
      assessed: count((p) => p.assessments > 0),
      excellent: count((p) => p.performance_band === 'excellent'),
      average: count((p) => p.performance_band === 'average'),
      needs_improvement: count((p) => p.performance_band === 'needs_improvement'),
      not_assessed: count((p) => p.assessments === 0),
      academy_average: round(mean(marks.map((m) => m.percentage))),
      total_assessments: marks.length,
      bands: { excellent: `${RULES.excellent}% and above`, average: `${RULES.pass}–${RULES.excellent - 1}%`, needs_improvement: `below ${RULES.pass}%` },
    },
    risk: {
      high: count((p) => p.risk === 'high'), medium: count((p) => p.risk === 'medium'),
      low: count((p) => p.risk === 'low'), insufficient_data: count((p) => p.risk === 'insufficient_data'),
      rule: RISK_RULE,
    },
    trends: { monthly: monthlyTrend(marks), classes: classPerformance(marks), exam_comparison: examComparison(marks) },
    subjects,
    fees: feeSummary(challans, now),
    attention: { count: attention.length, students: attention.slice(0, 6).map(summarize) },
    recommendations: recommendations(profiles, subjects, models),
    ai: { academic_forecast: models.academic, fee_forecast: models.fee },
    suggested_questions: SUGGESTED_QUESTIONS,
    notes,
  };
}

// ---------------------------------------------------------------------------
// Question answering — deterministic, computed from the dashboard + profiles
// ---------------------------------------------------------------------------

const INTENTS = [
  ['declining', /(declin|falling|fall(en)?\b|dropp|getting worse|decreas|deteriorat)/],
  ['contact_first', /(contact|call|reach out|priorit|first|urgent|follow.?up with|intervene)/],
  ['overdue', /(overdue|unpaid|defaulter|outstanding|dues|not paid|pending fee|late fee)/],
  ['fee_collection', /(fee|collect|revenue|payment|paid)/],
  ['high_risk', /(risk|danger|fail)/],
  ['attendance', /(attendance|absent|absence|present)/],
  ['lowest_class', /((class|section|grade).*(lowest|worst|weakest|poorest|least|bottom)|(lowest|worst|weakest|poorest|bottom).*(class|section|grade))/],
  ['highest_class', /((class|section|grade).*(highest|best|strongest|top)|(highest|best|strongest|top).*(class|section|grade))/],
  ['weakest_subject', /((subject|course).*(attention|weak|lowest|worst|struggl|improv|help)|(weak|lowest|worst|hardest).*(subject|course))/],
  ['strongest_subject', /((subject|course).*(strong|best|highest|top)|(strong|best|highest|top).*(subject|course))/],
  ['top_students', /((top|best|excellent|highest|brightest).*(student|performer|learner)|toppers?)/],
  ['overview', /(average|overall|summary|overview|how .*(academy|school|students) .*doing|performance|result)/],
];

const detectIntent = (question) => {
  const q = String(question || '').toLowerCase();
  return INTENTS.find(([, re]) => re.test(q))?.[0] || null;
};

const ref = (p, detail) => ({ studentId: p.studentId, name: p.name, classLabel: p.classLabel, risk: p.risk, detail });
const bar = (unit, points) => ({ kind: 'bar', unit, points });

function answerQuestion(question, { dashboard, profiles, marks = [] }) {
  const intent = detectIntent(question);
  const base = { question, intent, supported: Boolean(intent), source: 'database', figures: [], students: [], chart: null, recommendations: [] };
  const unavailable = (answer) => ({ ...base, answer, available: false });
  const { overview, risk, trends, subjects, fees } = dashboard;

  switch (intent) {
    case 'lowest_class':
    case 'highest_class': {
      const classes = trends.classes.filter((c) => c.average !== null);
      if (!classes.length) return unavailable('No assessment results are recorded yet, so class performance is unavailable.');
      const sorted = [...classes].sort((a, b) => a.average - b.average);
      const pick = intent === 'lowest_class' ? sorted[0] : sorted[sorted.length - 1];
      // Students whose own average in that class is below the pass mark.
      const byId = new Map(profiles.map((p) => [p.studentId, p]));
      const weak = intent === 'lowest_class'
        ? [...groupBy(marks.filter((m) => m.classKey === pick.key), 'studentId').entries()]
          .map(([id, list]) => ({ p: byId.get(id), avg: round(mean(list.map((m) => m.percentage))) }))
          .filter(({ p, avg }) => p && avg < RULES.pass).sort((a, b) => a.avg - b.avg)
        : [];
      return { ...base, available: true,
        answer: `${pick.label} has the ${intent === 'lowest_class' ? 'lowest' : 'highest'} average: ${pct(pick.average)} across ${pick.assessments} results from ${pick.students} students`
          + `${classes.length > 1 ? ` (academy average ${pct(overview.academy_average)})` : ''}.`,
        figures: [{ label: 'Class average', value: pct(pick.average) }, { label: 'Academy average', value: pct(overview.academy_average) }, { label: 'Classes compared', value: String(classes.length) }],
        chart: bar('%', sorted.map((c) => ({ label: c.label, value: c.average }))),
        students: weak.slice(0, 8).map(({ p, avg }) => ref(p, `Average ${pct(avg)} in ${pick.label}`)),
        recommendations: intent === 'lowest_class' && weak.length
          ? [`Review teaching plans for ${pick.label} and arrange support for its ${weak.length} student${weak.length === 1 ? '' : 's'} averaging below ${RULES.pass}%.`] : [] };
    }
    case 'weakest_subject':
    case 'strongest_subject': {
      if (!subjects.list.length) return unavailable('No assessment results are recorded yet, so subject performance is unavailable.');
      const pick = intent === 'weakest_subject' ? subjects.list[subjects.list.length - 1] : subjects.list[0];
      return { ...base, available: true,
        answer: intent === 'weakest_subject'
          ? `${pick.subject} needs the most attention: average ${pct(pick.average)}, with ${pick.below_pass} of ${pick.students} students below ${RULES.pass}%.`
          : `${pick.subject} is the strongest subject: average ${pct(pick.average)} across ${pick.students} students.`,
        figures: [{ label: 'Average', value: pct(pick.average) }, { label: `Students below ${RULES.pass}%`, value: `${pick.below_pass} of ${pick.students}` }, { label: 'Results', value: String(pick.assessments) }],
        chart: bar('%', [...subjects.list].sort((a, b) => a.average - b.average).map((s) => ({ label: s.subject, value: s.average }))),
        students: intent === 'weakest_subject' ? profiles
          .map((p) => ({ p, s: p.subjects.find((x) => x.subject === pick.subject) }))
          .filter(({ s }) => s && s.average < RULES.pass).sort((a, b) => a.s.average - b.s.average)
          .slice(0, 8).map(({ p, s }) => ref(p, `${pick.subject} average ${pct(s.average)}`)) : [],
        recommendations: intent === 'weakest_subject' && pick.below_pass
          ? [`Arrange additional classes in ${pick.subject} for the ${pick.below_pass} students below ${RULES.pass}%.`] : [] };
    }
    case 'high_risk': {
      const assessed = risk.high + risk.medium + risk.low;
      if (!assessed) return unavailable('There are not enough marks or attendance records yet to assess student risk.');
      const high = profiles.filter((p) => p.risk === 'high').sort((a, b) => b.priority - a.priority);
      return { ...base, available: true,
        answer: `${risk.high} student${risk.high === 1 ? ' is' : 's are'} at high risk, ${risk.medium} at medium risk and ${risk.low} at low risk`
          + `${risk.insufficient_data ? ` (${risk.insufficient_data} without enough records to judge)` : ''}.`,
        figures: [{ label: 'High risk', value: String(risk.high) }, { label: 'Medium risk', value: String(risk.medium) }, { label: 'Low risk', value: String(risk.low) }],
        chart: bar('students', [{ label: 'High', value: risk.high }, { label: 'Medium', value: risk.medium }, { label: 'Low', value: risk.low }]),
        students: high.slice(0, 8).map((p) => ref(p, p.concerns.filter((c) => c.category !== 'fees').map((c) => c.text).join(' '))),
        recommendations: high.length ? ['Open the student risk list and start with the high-risk students; each has a recommended action.'] : [] };
    }
    case 'declining': {
      const falling = profiles.filter((p) => p.declines.length);
      if (!overview.total_assessments) return unavailable('No assessment results are recorded yet, so performance changes are unavailable.');
      if (!falling.length) return { ...base, available: true, answer: 'No student has falling marks across their recent assessments.' };
      return { ...base, available: true,
        answer: `${falling.length} student${falling.length === 1 ? ' has' : 's have'} falling marks in at least one subject.`,
        figures: [{ label: 'Students with falling marks', value: String(falling.length) }],
        students: falling.sort((a, b) => b.priority - a.priority).slice(0, 10)
          .map((p) => ref(p, p.concerns.filter((c) => c.type === 'decline').map((c) => c.text).join(' '))),
        recommendations: ['Ask subject teachers to review these results with the students and inform parents where the fall continues.'] };
    }
    case 'contact_first': {
      const list = profiles.filter((p) => p.risk === 'high' || p.risk === 'medium').sort((a, b) => b.priority - a.priority);
      if (!list.length) {
        return (risk.high + risk.medium + risk.low)
          ? { ...base, available: true, answer: 'No student currently needs urgent contact: none has an academic or attendance concern.' }
          : unavailable('There are not enough marks or attendance records yet to decide whom to contact.');
      }
      return { ...base, available: true,
        answer: `Start with these ${Math.min(list.length, 10)} students (${list.length} need attention in total), ordered by risk level and severity.`,
        figures: [{ label: 'Need attention', value: String(list.length) }, { label: 'High risk', value: String(risk.high) }],
        students: list.slice(0, 10).map((p) => ref(p, p.actions[0])),
        recommendations: [...new Set(list.slice(0, 10).map((p) => p.actions[0]))].slice(0, 4) };
    }
    case 'fee_collection': {
      if (!fees.challans) return unavailable('No fee challans are recorded yet, so fee collection is unavailable.');
      return { ...base, available: true,
        answer: `${pct(fees.collection_rate)} of billed fees have been collected: ${money(fees.collected)} of ${money(fees.billed)}. `
          + `${money(fees.pending)} is pending and ${money(fees.overdue)} is overdue.`,
        figures: [{ label: 'Collection', value: pct(fees.collection_rate) }, { label: 'Collected', value: money(fees.collected) },
          { label: 'Pending', value: money(fees.pending) }, { label: 'Overdue', value: money(fees.overdue) }],
        chart: bar('%', fees.monthly.slice(-6).map((m) => ({ label: m.label, value: m.collection_rate ?? 0 }))),
        recommendations: fees.overdue > 0 ? [`Follow up on ${fees.overdue_challans} overdue challans (${money(fees.overdue)}).`] : [] };
    }
    case 'overdue': {
      if (!fees.challans) return unavailable('No fee challans are recorded yet, so overdue fees are unavailable.');
      const owing = profiles.filter((p) => p.fees.overdue_challans > 0).sort((a, b) => b.fees.overdue_amount - a.fees.overdue_amount);
      return { ...base, available: true,
        answer: owing.length
          ? `${money(fees.overdue)} is overdue across ${fees.overdue_challans} challans from ${owing.length} students; a further ${money(fees.pending)} is pending but not yet due.`
          : `No fee is overdue. ${money(fees.pending)} is pending but not yet due.`,
        figures: [{ label: 'Overdue', value: money(fees.overdue) }, { label: 'Overdue challans', value: String(fees.overdue_challans) }, { label: 'Pending (not due)', value: money(fees.pending) }],
        students: owing.slice(0, 10).map((p) => ref(p, `${money(p.fees.overdue_amount)} overdue`)),
        recommendations: owing.length ? ['Send reminders to these families and record payments in the fee ledger as they arrive.'] : [] };
    }
    case 'attendance': {
      const judged = profiles.filter((p) => p.attendance.judged);
      if (!judged.length) return unavailable(`Not enough attendance was marked in the last ${RULES.attendanceWindowDays} days to answer this.`);
      const low = judged.filter((p) => p.attendance.pct < RULES.attendanceLow).sort((a, b) => a.attendance.pct - b.attendance.pct);
      const avg = round(mean(judged.map((p) => p.attendance.pct)));
      return { ...base, available: true,
        answer: low.length
          ? `${low.length} student${low.length === 1 ? ' has' : 's have'} attendance below ${RULES.attendanceLow}% over the last ${RULES.attendanceWindowDays} days (average attendance ${pct(avg)}).`
          : `All ${judged.length} students with recorded attendance are at or above ${RULES.attendanceLow}% (average ${pct(avg)}).`,
        figures: [{ label: 'Average attendance', value: pct(avg) }, { label: `Below ${RULES.attendanceLow}%`, value: String(low.length) }],
        students: low.slice(0, 10).map((p) => ref(p, `Attendance ${pct(p.attendance.pct)} · ${p.attendance.absent} absences`)),
        recommendations: low.length ? ['Contact the parents of these students about attendance.'] : [] };
    }
    case 'top_students': {
      const top = profiles.filter((p) => p.average !== null).sort((a, b) => b.average - a.average).slice(0, 10);
      if (!top.length) return unavailable('No assessment results are recorded yet.');
      return { ...base, available: true,
        answer: `${overview.excellent} student${overview.excellent === 1 ? ' averages' : 's average'} ${RULES.excellent}% or more. The top performer is ${top[0].name} (${pct(top[0].average)}).`,
        figures: [{ label: 'Excellent performers', value: String(overview.excellent) }],
        students: top.map((p) => ref(p, `Average ${pct(p.average)} over ${p.assessments} results`)) };
    }
    case 'overview': {
      if (!overview.total_assessments) return unavailable('No assessment results are recorded yet, so academy performance is unavailable.');
      return { ...base, available: true,
        answer: `The academy average is ${pct(overview.academy_average)} across ${overview.total_assessments} results. `
          + `${overview.excellent} students are excellent, ${overview.average} average and ${overview.needs_improvement} need improvement`
          + `${overview.not_assessed ? `; ${overview.not_assessed} have no results yet` : ''}.`,
        figures: [{ label: 'Academy average', value: pct(overview.academy_average) }, { label: 'Excellent', value: String(overview.excellent) },
          { label: 'Average', value: String(overview.average) }, { label: 'Needs improvement', value: String(overview.needs_improvement) }],
        chart: bar('%', trends.monthly.slice(-6).map((m) => ({ label: m.label, value: m.average }))) };
    }
    default:
      return { ...base, available: false, supported: false,
        answer: 'I can only answer questions about academic performance, student risk, attendance and fees, using this academy\'s records. Try one of the suggested questions.',
        suggestions: SUGGESTED_QUESTIONS };
  }
}

module.exports = {
  RULES, RISK_RULE, SUGGESTED_QUESTIONS,
  studentProfile, buildProfiles, buildDashboard, summarize, describeModel,
  examComparison, monthlyTrend, classPerformance, subjectAnalysis, feeSummary, recommendations, recommendationMembers,
  detectIntent, answerQuestion, monthLabel, sectionLabel,
};
