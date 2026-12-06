function key(studentId, subject = '') {
  return `${studentId}\u0000${subject}`;
}

/** Whole UTC days since the epoch: matches PostgreSQL `timestamp::date` on a UTC session. */
const utcDay = (value) => Math.floor(new Date(value).getTime() / 86400000);

/**
 * Inference-time fee features. They must mirror the training extractor
 * (`ml_service/app/data/extractor.py::extract_fee_rows`) exactly, otherwise
 * the model scores inputs it never saw during training:
 *  - lateness and delay are measured in whole calendar days (`paidAt::date`
 *    vs `dueDate::date`), not fractional days — a bill paid in the afternoon
 *    of its due date is on time in training and must be on time here too;
 *  - `outstanding` is the open balance with the fine of the current (latest
 *    open) bill removed, because a fine is assessed after the due date and
 *    therefore encodes the label in training.
 * `has_open_bill` is not a model feature: every training row is an open bill,
 * so students with nothing outstanding are outside the training distribution
 * and callers must not score them.
 */
function buildFeeFeatures(students, challans, attendance, now = new Date()) {
  const challansByStudent = new Map();
  const attendanceByStudent = new Map();
  for (const row of challans) {
    if (!challansByStudent.has(row.studentId)) challansByStudent.set(row.studentId, []);
    challansByStudent.get(row.studentId).push(row);
  }
  for (const row of attendance) {
    if (!attendanceByStudent.has(row.studentId)) attendanceByStudent.set(row.studentId, []);
    attendanceByStudent.get(row.studentId).push(row);
  }
  const rows = new Map();
  for (const studentId of students) {
    const history = challansByStudent.get(studentId) || [];
    const paid = history.filter((item) => item.status === 'PAID' && item.paidAt && new Date(item.paidAt) < now);
    const delays = paid.map((item) => Math.max(0, utcDay(item.paidAt) - utcDay(item.dueDate)));
    const attended = attendanceByStudent.get(studentId) || [];
    const presentCount = attended.filter((item) => ['PRESENT', 'LATE'].includes(item.status)).length;
    const open = history.filter((item) => item.status !== 'PAID' || !item.paidAt || new Date(item.paidAt) >= now);
    const current = open.reduce((latest, item) =>
      (!latest || new Date(item.issueDate || 0) > new Date(latest.issueDate || 0) ? item : latest), null);
    const openTotal = open.reduce((sum, item) => sum + Number(item.totalAmount), 0);
    rows.set(studentId, {
      attendance_pct: attended.length ? 100 * presentCount / attended.length : null,
      late_count: delays.filter((days) => days > 0).length,
      delay_avg: delays.length ? delays.reduce((sum, value) => sum + value, 0) / delays.length : 0,
      consistency: paid.length ? delays.filter((days) => days === 0).length / paid.length : null,
      outstanding: Math.max(0, openTotal - Number(current?.fine || 0)),
    });
    Object.defineProperty(rows.get(studentId), 'has_open_bill', { value: open.length > 0, enumerable: false });
  }
  return rows;
}

function buildPerformanceFeatures(marks, attendance) {
  const groups = new Map();
  const attendanceByStudent = new Map();
  for (const row of attendance) {
    if (!attendanceByStudent.has(row.studentId)) attendanceByStudent.set(row.studentId, []);
    attendanceByStudent.get(row.studentId).push(row);
  }
  for (const mark of marks) {
    const groupKey = key(mark.studentId, mark.subject);
    if (!groups.has(groupKey)) groups.set(groupKey, { studentId: mark.studentId, subject: mark.subject, values: [] });
    groups.get(groupKey).values.push(Number(mark.percentage));
  }
  return [...groups.values()].map((group) => {
    const attended = attendanceByStudent.get(group.studentId) || [];
    const presentCount = attended.filter((item) => ['PRESENT', 'LATE'].includes(item.status)).length;
    return {
      studentId: group.studentId,
      subject: group.subject,
      features: {
        prior_avg: group.values.reduce((sum, value) => sum + value, 0) / group.values.length,
        prior_count: group.values.length,
        attendance_pct: attended.length ? 100 * presentCount / attended.length : null,
      },
    };
  });
}

module.exports = { buildFeeFeatures, buildPerformanceFeatures };
