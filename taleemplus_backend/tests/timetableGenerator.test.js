const { generateTimetable, findConflicts, toMinutes } = require('../src/services/timetableGenerator');

const DAYS = [1, 2, 3, 4, 5, 6];
const PERIODS = [['13:20', '14:00'], ['14:00', '14:40'], ['14:40', '15:20'], ['15:40', '16:20'], ['16:20', '17:00']]
  .map(([s, e]) => ({ start: toMinutes(s), end: toMinutes(e) }));
const WEEKLY = { Mathematics: 5, Physics: 4, Chemistry: 4, Biology: 4, 'Computer Science': 3, English: 4, Urdu: 4, Islamiat: 2 };
const SUBJECTS = Object.keys(WEEKLY);

const buildSections = (n, teacherFor) => Array.from({ length: n }, (_, i) => ({
  key: `S${i}`,
  room: `Room ${100 + i}`,
  classes: SUBJECTS.map((subject) => ({ id: `S${i}:${subject}`, subject, teacherId: teacherFor(i, subject) }))
}));

describe('timetableGenerator', () => {
  it('fills a full week for every section with zero conflicts when teachers are dedicated', () => {
    const sections = buildSections(10, (i, s) => `T-${s}-${i}`);
    const { slots, unplaced } = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, seed: 7 });
    expect(unplaced).toEqual([]);
    expect(slots).toHaveLength(10 * 30);
    expect(findConflicts(slots)).toEqual([]);
  });

  it('gives each class exactly its weekly periods, at most once per day', () => {
    const sections = buildSections(3, (i, s) => `T-${s}-${i}`);
    const { slots } = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, seed: 3 });
    for (const sec of sections) {
      for (const c of sec.classes) {
        const mine = slots.filter((s) => s.classId === c.id);
        expect(mine).toHaveLength(WEEKLY[c.subject]);
        expect(new Set(mine.map((s) => s.day)).size).toBe(mine.length);
        expect(mine.every((s) => s.teacherId === c.teacherId && s.room === sec.room)).toBe(true);
      }
    }
  });

  it('never double-books a teacher who teaches several sections', () => {
    // one teacher per subject shared by 4 sections: 4 x 5 maths lessons = 20 of 30 periods
    const sections = buildSections(4, (_i, s) => `T-${s}`);
    const { slots, unplaced } = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, seed: 11 });
    expect(unplaced).toEqual([]);
    expect(findConflicts(slots).filter((c) => c.kind === 'teacher')).toEqual([]);
  });

  it('respects existing bookings and only tops up missing lessons', () => {
    const sections = buildSections(1, (_i, s) => `T-${s}`);
    const existing = [
      // Biology already has 4 lessons -> nothing more; Maths has 1 -> 4 more.
      ...[1, 2, 3, 4].map((day) => ({ classId: 'S0:Biology', sectionKey: 'S0', teacherId: 'T-Biology', day, start: PERIODS[0].start, end: PERIODS[0].end })),
      { classId: 'S0:Mathematics', sectionKey: 'S0', teacherId: 'T-Mathematics', day: 5, start: PERIODS[0].start, end: PERIODS[0].end }
    ];
    const { slots } = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, existing, seed: 5 });
    expect(slots.filter((s) => s.classId === 'S0:Biology')).toHaveLength(0);
    expect(slots.filter((s) => s.classId === 'S0:Mathematics')).toHaveLength(4);
    expect(findConflicts([...existing, ...slots])).toEqual([]);
  });

  it('reports what it cannot place instead of creating a conflict', () => {
    // one teacher for every subject of one section: 30 lessons but the teacher is busy all of Monday-Friday
    const sections = buildSections(1, () => 'T-only');
    const existing = [1, 2, 3, 4, 5].flatMap((day) => PERIODS.map((p) => ({ teacherId: 'T-only', day, start: p.start, end: p.end })));
    const { slots, unplaced } = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, existing, seed: 1, attempts: 20 });
    expect(unplaced).toHaveLength(1);
    expect(unplaced[0].missing).toBeGreaterThan(0);
    expect(findConflicts([...existing, ...slots])).toEqual([]);
  });

  it('is deterministic for a seed', () => {
    const sections = buildSections(2, (i, s) => `T-${s}-${i}`);
    const a = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, seed: 42 });
    const b = generateTimetable({ sections, days: DAYS, periods: PERIODS, weeklyPeriods: WEEKLY, seed: 42 });
    expect(a).toEqual(b);
  });
});

describe('findConflicts', () => {
  const base = { day: 1, start: 600, end: 640 };
  it('detects teacher, room, section and student clashes and ignores breaks', () => {
    const slots = [
      { ...base, classId: 'c1', teacherId: 't1', room: 'R1', sectionKey: 'A' },
      { ...base, classId: 'c2', teacherId: 't1', room: 'r1 ', sectionKey: 'A' },
      { ...base, classId: 'c3', teacherId: 't3', room: 'R3', sectionKey: 'B' },
      { ...base, classId: 'c4', teacherId: 't4', room: 'R4', sectionKey: 'C' },
      { ...base, isBreak: true, teacherId: 't1', room: 'R1' }
    ];
    const kinds = findConflicts(slots, { c3: ['s1'], c4: ['s1'] }).map((c) => c.kind).sort();
    expect(kinds).toEqual(['room', 'section', 'student', 'teacher']);
  });

  it('treats back-to-back lessons as no conflict', () => {
    const slots = [
      { day: 1, start: 600, end: 640, classId: 'c1', teacherId: 't1', room: 'R1', sectionKey: 'A' },
      { day: 1, start: 640, end: 680, classId: 'c2', teacherId: 't1', room: 'R1', sectionKey: 'A' },
      { day: 2, start: 600, end: 640, classId: 'c3', teacherId: 't1', room: 'R1', sectionKey: 'A' }
    ];
    expect(findConflicts(slots)).toEqual([]);
  });
});
