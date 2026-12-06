const { buildFeeFeatures, buildPerformanceFeatures } = require('../src/services/mlFeatureService');

describe('academy-scoped ML feature engineering', () => {
  it('calculates fee history only from paid records already known at prediction time', () => {
    const now = new Date('2026-10-31T00:00:00Z');
    const rows = buildFeeFeatures(['student-a'], [
      { studentId: 'student-a', status: 'PAID', paidAt: new Date('2026-09-10'), dueDate: new Date('2026-09-01'), totalAmount: 100 },
      { studentId: 'student-a', status: 'PAID', paidAt: new Date('2026-11-10'), dueDate: new Date('2026-11-01'), totalAmount: 200 },
      { studentId: 'student-a', status: 'PENDING', paidAt: null, dueDate: new Date('2026-10-01'), totalAmount: 300 },
    ], [
      { studentId: 'student-a', status: 'PRESENT' },
      { studentId: 'student-a', status: 'ABSENT' },
    ], now);

    expect(rows.get('student-a')).toMatchObject({
      attendance_pct: 50, late_count: 1, delay_avg: 9, consistency: 0, outstanding: 500,
    });
  });

  it('matches the training extractor: whole calendar days, no current-bill fine, open bills only', () => {
    const now = new Date('2026-12-06T00:00:00Z');
    const rows = buildFeeFeatures(['a', 'b'], [
      // Paid at 15:00 on the due date: on time in training (paidAt::date <= dueDate::date).
      { studentId: 'a', status: 'PAID', issueDate: new Date('2026-10-01'), dueDate: new Date('2026-10-10T00:00:00Z'), paidAt: new Date('2026-10-10T15:00:00Z'), totalAmount: 100, fine: 0 },
      // Paid 3 days and some hours late: 3 whole days, not 3.4.
      { studentId: 'a', status: 'PAID', issueDate: new Date('2026-09-01'), dueDate: new Date('2026-09-10T00:00:00Z'), paidAt: new Date('2026-09-13T10:00:00Z'), totalAmount: 100, fine: 0 },
      // Older unpaid bill (with its own fine) + current open bill whose fine encodes lateness.
      { studentId: 'a', status: 'OVERDUE', issueDate: new Date('2026-10-15'), dueDate: new Date('2026-10-25'), paidAt: null, totalAmount: 550, fine: 50 },
      { studentId: 'a', status: 'OVERDUE', issueDate: new Date('2026-11-01'), dueDate: new Date('2026-11-10'), paidAt: null, totalAmount: 520, fine: 20 },
      { studentId: 'b', status: 'PAID', issueDate: new Date('2026-11-01'), dueDate: new Date('2026-11-10'), paidAt: new Date('2026-11-05'), totalAmount: 500, fine: 0 },
    ], [], now);
    expect(rows.get('a')).toMatchObject({ late_count: 1, delay_avg: 1.5, consistency: 0.5, outstanding: 1050 });
    expect(rows.get('a').has_open_bill).toBe(true);
    expect(rows.get('b').has_open_bill).toBe(false);
    // has_open_bill is not a model feature and must not be sent to the ML service.
    expect(Object.keys(rows.get('a')).sort()).toEqual(['attendance_pct', 'consistency', 'delay_avg', 'late_count', 'outstanding']);
    expect(JSON.parse(JSON.stringify(rows.get('a')))).not.toHaveProperty('has_open_bill');
  });

  it('keeps performance features grouped by student and subject without IDs in features', () => {
    const rows = buildPerformanceFeatures([
      { studentId: 'student-a', subject: 'Science', percentage: 80 },
      { studentId: 'student-a', subject: 'Science', percentage: 60 },
      { studentId: 'student-a', subject: 'Math', percentage: 90 },
    ], [{ studentId: 'student-a', status: 'LATE' }, { studentId: 'student-a', status: 'ABSENT' }]);
    const science = rows.find((row) => row.subject === 'Science');
    expect(science.features).toEqual({ prior_avg: 70, prior_count: 2, attendance_pct: 50 });
    expect(science.features).not.toHaveProperty('studentId');
  });
});
