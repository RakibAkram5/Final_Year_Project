#!/usr/bin/env node
/* eslint-disable no-console */
/**
 * Builds the weekly timetable for every active subject class of ONE academy (Kips, TP-0XC0F).
 *
 *   - Working days Monday-Saturday; afternoon session 13:20-17:00:
 *       P1 13:20-14:00  P2 14:00-14:40  P3 14:40-15:20  BREAK 15:20-15:40  P4 15:40-16:20  P5 16:20-17:00
 *   - 30 periods per section per week:
 *       Mathematics 5, Physics 4, Chemistry 4, Biology 4, English 4, Urdu 4, Computer Science 3, Islamiat 2
 *   - Each lesson is taught by the class's assigned teacher (Class.primaryTeacherId) in the section's homeroom.
 *   - Existing slots are kept unchanged and count towards a class's weekly lessons.
 *   - One academy-wide break per working day.
 *
 * Safety: dry run by default (inserts in a transaction, verifies, rolls back); --commit keeps it.
 * Inserts only; deterministic ids + skipDuplicates make it idempotent. Aborts if ANY conflict
 * (teacher, room, section or enrolled student) exists across existing + new slots.
 * Generated slots carry semester = SEMESTER so they can be found or removed later.
 */
const crypto = require('crypto');
const { PrismaClient } = require('../generated/client');
const { generateTimetable, findConflicts, toMinutes, toHHMM } = require('../src/services/timetableGenerator');

const ACADEMY_ID = '3c8cbf38-fbaa-46c8-ac82-0e6363f108f1';
const ACADEMY_CODE = 'TP-0XC0F';
const SEMESTER = 'Winter 2026';
const EFFECTIVE_FROM = new Date('2026-12-01T00:00:00Z');
const COMMIT = process.argv.includes('--commit');

const DAYS = [1, 2, 3, 4, 5, 6];
const PERIODS = [['13:20', '14:00'], ['14:00', '14:40'], ['14:40', '15:20'], ['15:40', '16:20'], ['16:20', '17:00']]
  .map(([s, e]) => ({ start: toMinutes(s), end: toMinutes(e) }));
const BREAK = { start: toMinutes('15:20'), end: toMinutes('15:40') };
const WEEKLY = { Mathematics: 5, Physics: 4, Chemistry: 4, Biology: 4, English: 4, Urdu: 4, 'Computer Science': 3, Islamiat: 2 };
const DEFAULT_WEEKLY = 3;
const BLOCK = { '9th Class': 'A', '10th Class': 'B', '1st Year': 'C', '2nd Year': 'D' };
// Classes that are not part of a grade section (cross-section groups) meet in the evening.
const EVENING = { days: [2, 4, 6], periods: [{ start: toMinutes('17:30'), end: toMinutes('18:10') }] };

const uid = (key) => {
  const h = crypto.createHash('sha1').update(`timetable-2026-12:${key}`).digest('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-5${h.slice(13, 16)}-${((parseInt(h[16], 16) & 3) | 8).toString(16)}${h.slice(17, 20)}-${h.slice(20, 32)}`;
};

async function main() {
  if (!process.env.DATABASE_URL) throw new Error('DATABASE_URL is not set');
  const prisma = new PrismaClient();
  try {
    const academy = await prisma.academy.findUnique({ where: { id: ACADEMY_ID }, select: { code: true, name: true } });
    if (!academy || academy.code !== ACADEMY_CODE) throw new Error('Target academy not found');
    console.log(`Academy: ${academy.name} (${academy.code}); mode: ${COMMIT ? 'COMMIT' : 'DRY RUN'}`);

    const classes = await prisma.class.findMany({
      where: { academyId: ACADEMY_ID },
      select: {
        id: true, className: true, section: true, subject: true, classSectionId: true, primaryTeacherId: true,
        primaryTeacher: { select: { role: true, accountStatus: true, academyId: true } },
        enrollments: { select: { studentId: true } }
      }
    });
    const existing = await prisma.timetableSlot.findMany({ where: { academyId: ACADEMY_ID } });
    console.log(`Classes: ${classes.length}; existing slots: ${existing.length}`);

    const sectionKeyOf = (c) => c.classSectionId || `${c.className}|${c.section}`;
    const classById = new Map(classes.map((c) => [c.id, c]));

    // ---- validate assignments before scheduling ----
    const inactive = classes.filter((c) => c.enrollments.length === 0);
    const badTeacher = classes.filter((c) => c.enrollments.length && (!c.primaryTeacherId
      || c.primaryTeacher?.role !== 'TEACHER' || c.primaryTeacher?.accountStatus !== 'ACTIVE' || c.primaryTeacher?.academyId !== ACADEMY_ID));
    if (badTeacher.length) throw new Error(`Classes without a valid active teacher: ${badTeacher.map((c) => c.id).join(', ')}`);
    const active = classes.filter((c) => c.enrollments.length > 0);
    console.log(`Active classes (with students): ${active.length}; skipped (no students): ${inactive.length}`);

    // ---- sections ----
    const sections = new Map();
    for (const c of active) {
      const key = sectionKeyOf(c);
      if (!sections.has(key)) {
        const inGrade = Boolean(c.classSectionId) && BLOCK[c.className];
        const secIndex = /^[A-Z]$/.test(c.section) ? c.section.charCodeAt(0) - 64 : 0;
        sections.set(key, {
          key,
          label: `${c.className} - ${c.section}`,
          room: inGrade ? `Block ${BLOCK[c.className]} - Room ${100 + secIndex}` : 'Computer Lab',
          ...(inGrade ? {} : EVENING),
          classes: []
        });
      }
      sections.get(key).classes.push({ id: c.id, subject: c.subject, teacherId: c.primaryTeacherId });
    }
    console.log(`Sections to schedule: ${sections.size}`);

    const existingNorm = existing.map((s) => {
      const c = s.classId ? classById.get(s.classId) : null;
      return {
        id: s.id, classId: s.classId, isBreak: s.isBreak, teacherId: s.teacherId, room: s.room,
        sectionKey: c ? sectionKeyOf(c) : null, day: s.dayOfWeekInt, start: s.startMinutes, end: s.endMinutes
      };
    });

    const weekly = new Proxy(WEEKLY, { get: (t, k) => (k in t ? t[k] : DEFAULT_WEEKLY) });
    const { slots, unplaced } = generateTimetable({
      sections: [...sections.values()], days: DAYS, periods: PERIODS, weeklyPeriods: weekly,
      existing: existingNorm, seed: 20261206
    });

    // ---- verify: no conflicts at all, including per enrolled student ----
    const studentsByClass = new Map(classes.map((c) => [c.id, c.enrollments.map((e) => e.studentId)]));
    const conflicts = findConflicts([...existingNorm, ...slots], studentsByClass);
    const required = active.reduce((sum, c) => sum + weekly[c.subject], 0);
    const perClass = new Map();
    for (const s of [...existingNorm, ...slots]) if (s.classId && !s.isBreak) perClass.set(s.classId, (perClass.get(s.classId) || 0) + 1);
    const satisfied = active.reduce((sum, c) => sum + Math.min(weekly[c.subject], perClass.get(c.id) || 0), 0);
    const classesFull = active.filter((c) => (perClass.get(c.id) || 0) >= weekly[c.subject]).length;
    console.log('Generated lessons:', slots.length, '| unplaced sections:', unplaced.length, '| conflicts:', conflicts.length);
    console.log(`Completion: ${satisfied}/${required} required lessons (${((100 * satisfied) / required).toFixed(2)}%), ${classesFull}/${active.length} classes complete`);
    if (conflicts.length) {
      console.log(conflicts.slice(0, 10).map((c) => `${c.kind} ${c.key}: day ${c.a.day} ${toHHMM(c.a.start)} vs ${toHHMM(c.b.start)}`));
      throw new Error('Conflicts found; aborting without changes.');
    }
    if (unplaced.length) console.log('Unplaced:', unplaced);

    // ---- rows ----
    const rows = slots.map((s) => {
      const c = classById.get(s.classId);
      return {
        id: uid(`${s.classId}:${s.day}:${s.start}`), academyId: ACADEMY_ID, classId: s.classId, section: c.section,
        dayOfWeek: String(s.day), dayOfWeekInt: s.day, startTime: toHHMM(s.start), endTime: toHHMM(s.end),
        startMinutes: s.start, endMinutes: s.end, subject: c.subject, teacherId: s.teacherId, room: s.room,
        semester: SEMESTER, isBreak: false, effectiveFrom: EFFECTIVE_FROM
      };
    });
    const hasBreak = (day) => existing.some((e) => e.isBreak && !e.classId && e.dayOfWeekInt === day && e.startMinutes === BREAK.start);
    const breaks = DAYS.filter((d) => !hasBreak(d)).map((day) => ({
      id: uid(`break:${day}`), academyId: ACADEMY_ID, classId: null, section: '', dayOfWeek: String(day), dayOfWeekInt: day,
      startTime: toHHMM(BREAK.start), endTime: toHHMM(BREAK.end), startMinutes: BREAK.start, endMinutes: BREAK.end,
      subject: 'Break', teacherId: null, room: '', semester: SEMESTER, isBreak: true, effectiveFrom: EFFECTIVE_FROM
    }));

    const DRY = '__DRY__';
    try {
      await prisma.$transaction(async (tx) => {
        let inserted = 0;
        for (let i = 0; i < rows.length; i += 2000) {
          inserted += (await tx.timetableSlot.createMany({ data: rows.slice(i, i + 2000), skipDuplicates: true })).count;
        }
        const insertedBreaks = (await tx.timetableSlot.createMany({ data: breaks, skipDuplicates: true })).count;
        const total = await tx.timetableSlot.count({ where: { academyId: ACADEMY_ID } });
        const untouched = await tx.timetableSlot.count({ where: { id: { in: existing.map((e) => e.id) } } });
        console.log(`Inserted lessons: ${inserted}, breaks: ${insertedBreaks}; academy slots now: ${total}; existing kept: ${untouched}/${existing.length}`);
        if (!COMMIT) throw new Error(DRY);
      }, { timeout: 10 * 60 * 1000, maxWait: 60 * 1000 });
    } catch (e) {
      if (e.message !== DRY) throw e;
      console.log('DRY RUN: rolled back.');
    }
  } finally {
    await prisma.$disconnect();
  }
}

main().catch((e) => { console.error('FAILED:', e.message); process.exit(1); });
