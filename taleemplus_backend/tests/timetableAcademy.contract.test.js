/**
 * Timetable, teacher-assignment, parent-link and academy-isolation contract tests.
 *
 * Academy A: two sections of one grade with subject classes taught by different
 * teachers; academy B: a separate tenant. Verifies the scheduling rules the
 * API enforces (teacher / class / section / room conflicts), role scoping of
 * the timetable (including academy-wide breaks) and cross-academy rejection.
 * Runs only when TEST_DATABASE_URL is set; creates and deletes its own academies.
 */
const request = require('supertest');
const crypto = require('crypto');
const bcrypt = require('bcryptjs');
const app = require('../src/app');
const prisma = require('../src/config/db');
const { TEST_PASSWORD, createAcademyTeam, createClass, enrollStudent } = require('./helpers/contractFixtures');

const describeWithDatabase = process.env.TEST_DATABASE_URL ? describe : describe.skip;
const api = (method, path, token) => {
  const req = request(app)[method](`/api/v2${path}`);
  return token ? req.set('Authorization', `Bearer ${token}`) : req;
};

const addUser = async (academyId, role, label) => {
  const email = `${role.toLowerCase()}-${label.replace(/\W+/g, '').toLowerCase()}-${crypto.randomBytes(4).toString('hex')}@test.taleemplus`;
  const user = await prisma.user.create({
    data: {
      email, passwordHash: await bcrypt.hash(TEST_PASSWORD, 4), fullName: `[TEST] ${label}`, role,
      accountStatus: 'ACTIVE', academyId,
      studentCode: role === 'STUDENT' ? crypto.randomBytes(8).toString('hex') : null
    }
  });
  const login = await api('post', '/auth/login').send({ email, password: TEST_PASSWORD });
  return { user, token: login.body.data.tokens.accessToken };
};

describeWithDatabase('Timetable scheduling, assignments and isolation', () => {
  jest.setTimeout(180000);
  let A; let B; let T2; let T3; let mathA; let physA; let mathB; let urduB; let classOfB;
  const slot = (cls, extra = {}) => ({ classId: cls.id, dayOfWeek: 1, startTime: '09:00', endTime: '09:40', subject: cls.subject, ...extra });

  beforeAll(async () => {
    A = await createAcademyTeam('TimetableA');
    B = await createAcademyTeam('TimetableB');
    T2 = await addUser(A.academy.id, 'TEACHER', 'Physics Teacher');
    T3 = await addUser(A.academy.id, 'TEACHER', 'Urdu Teacher');
    mathA = await createClass(A.tokens.admin, { className: 'TT Grade', section: 'A', subject: 'Mathematics', primaryTeacherId: A.teacher.user.id });
    physA = await createClass(A.tokens.admin, { className: 'TT Grade', section: 'A', subject: 'Physics', primaryTeacherId: T2.user.id });
    mathB = await createClass(A.tokens.admin, { className: 'TT Grade', section: 'B', subject: 'Mathematics', primaryTeacherId: A.teacher.user.id });
    urduB = await createClass(A.tokens.admin, { className: 'TT Grade', section: 'B', subject: 'Urdu', primaryTeacherId: T3.user.id });
    classOfB = await createClass(B.tokens.admin, { className: 'Other', section: 'A', subject: 'Mathematics', primaryTeacherId: B.teacher.user.id });
    await enrollStudent(A.tokens.admin, mathA.id, A.student.user.id);
    await api('post', `/classes/${physA.id}/enroll`, A.tokens.admin).send({ studentId: A.student.user.id, rollNumber: '01' });
    const link = await api('post', '/users/link-child', A.tokens.admin).send({ parentId: A.parent.user.id, studentId: A.student.user.id });
    expect(link.statusCode).toBe(200);
  });

  afterAll(async () => {
    for (const t of [A, B].filter(Boolean)) await prisma.academy.delete({ where: { id: t.academy.id } }).catch(() => {});
  });

  describe('teacher assignments', () => {
    it('links each class to one section and its assigned teacher', async () => {
      const rows = await prisma.class.findMany({ where: { id: { in: [mathA.id, physA.id, mathB.id] } }, include: { classSection: true } });
      expect(rows.every((c) => c.classSectionId && c.classSection.academyId === A.academy.id)).toBe(true);
      expect(rows.find((c) => c.id === mathA.id).classSectionId).toBe(rows.find((c) => c.id === physA.id).classSectionId);
      expect(rows.find((c) => c.id === mathB.id).primaryTeacherId).toBe(A.teacher.user.id);
    });

    it('rejects a teacher from another academy and a non-teacher', async () => {
      const foreign = await api('post', '/classes', A.tokens.admin).send({ className: 'TT Grade', section: 'C', subject: 'English', primaryTeacherId: B.teacher.user.id });
      expect(foreign.statusCode).toBe(403);
      const student = await api('post', '/classes', A.tokens.admin).send({ className: 'TT Grade', section: 'C', subject: 'English', primaryTeacherId: A.student.user.id });
      expect(student.statusCode).toBe(403);
    });

    it('shows a teacher only their own classes', async () => {
      const mine = (await api('get', '/classes', A.tokens.teacher)).body.data.map((c) => c.id).sort();
      expect(mine).toEqual([mathA.id, mathB.id].sort());
      const t2 = (await api('get', '/classes', T2.token)).body.data.map((c) => c.id);
      expect(t2).toEqual([physA.id]);
    });
  });

  describe('scheduling conflicts', () => {
    let first;
    it('creates a lesson and rejects an exact duplicate', async () => {
      first = await api('post', '/timetable', A.tokens.admin).send(slot(mathA, { room: 'Room 1' }));
      expect(first.statusCode).toBe(201);
      expect(first.body.data.teacher_id).toBe(A.teacher.user.id); // defaults to the class teacher
      const dup = await api('post', '/timetable', A.tokens.admin).send(slot(mathA, { room: 'Room 1' }));
      expect(dup.statusCode).toBe(409);
    });

    it('rejects a second subject for the same section at the same time', async () => {
      const r = await api('post', '/timetable', A.tokens.admin).send(slot(physA, { startTime: '09:20', endTime: '10:00' }));
      expect(r.statusCode).toBe(409);
      expect(r.body.message).toMatch(/section/i);
    });

    it('rejects double-booking a teacher in another section', async () => {
      const r = await api('post', '/timetable', A.tokens.admin).send(slot(mathB));
      expect(r.statusCode).toBe(409);
      expect(r.body.message).toMatch(/teacher/i);
    });

    it('rejects double-booking a room (case-insensitive)', async () => {
      const r = await api('post', '/timetable', A.tokens.admin).send(slot(urduB, { room: ' room 1' }));
      expect(r.statusCode).toBe(409);
      expect(r.body.message).toMatch(/room/i);
    });

    it('allows back-to-back lessons and the same time on another day', async () => {
      const next = await api('post', '/timetable', A.tokens.admin).send(slot(physA, { startTime: '09:40', endTime: '10:20', room: 'Room 1' }));
      expect(next.statusCode).toBe(201);
      const otherDay = await api('post', '/timetable', A.tokens.admin).send(slot(mathB, { dayOfWeek: 2 }));
      expect(otherDay.statusCode).toBe(201);
      const otherSection = await api('post', '/timetable', A.tokens.admin).send(slot(urduB, { room: 'Room 2' }));
      expect(otherSection.statusCode).toBe(201);
    });

    it('rejects an update that moves a lesson into a clash, but allows saving it unchanged', async () => {
      const moved = await api('put', `/timetable/${first.body.data.id}`, A.tokens.admin).send({ startTime: '09:40', endTime: '10:20' });
      expect(moved.statusCode).toBe(409);
      const same = await api('put', `/timetable/${first.body.data.id}`, A.tokens.admin).send({ room: 'Room 1' });
      expect(same.statusCode).toBe(200);
    });

    it('validates input and academy ownership', async () => {
      expect((await api('post', '/timetable', A.tokens.admin).send(slot(mathA, { dayOfWeek: 9 }))).statusCode).toBe(400);
      expect((await api('post', '/timetable', A.tokens.admin).send(slot(mathA, { startTime: '10:00', endTime: '09:00' }))).statusCode).toBe(400);
      expect((await api('post', '/timetable', A.tokens.admin).send({ dayOfWeek: 1, startTime: '11:00', endTime: '11:40', subject: 'X' })).statusCode).toBe(400);
      expect((await api('post', '/timetable', A.tokens.admin).send(slot(classOfB, { dayOfWeek: 3 }))).statusCode).toBe(403);
      expect((await api('post', '/timetable', A.tokens.admin).send(slot(mathA, { dayOfWeek: 4, teacherId: B.teacher.user.id }))).statusCode).toBe(403);
    });

    it('blocks non-admins from writing and anonymous callers from reading', async () => {
      expect((await api('post', '/timetable', A.tokens.teacher).send(slot(mathA, { dayOfWeek: 5 }))).statusCode).toBe(403);
      expect((await api('post', '/timetable', A.tokens.student).send(slot(mathA, { dayOfWeek: 5 }))).statusCode).toBe(403);
      expect((await api('delete', `/timetable/${first.body.data.id}`, A.tokens.parent)).statusCode).toBe(403);
      expect((await api('delete', `/timetable/${first.body.data.id}`, B.tokens.admin)).statusCode).toBe(404);
      expect((await api('get', '/timetable')).statusCode).toBe(401);
    });
  });

  describe('portal views', () => {
    let breakId;
    beforeAll(async () => {
      const br = await api('post', '/timetable', A.tokens.admin).send({ isBreak: true, dayOfWeek: 1, startTime: '10:20', endTime: '10:40', subject: 'Break' });
      expect(br.statusCode).toBe(201);
      breakId = br.body.data.id;
      // a break on a day nobody has lessons must not leak into personal views
      await api('post', '/timetable', A.tokens.admin).send({ isBreak: true, dayOfWeek: 6, startTime: '10:20', endTime: '10:40', subject: 'Break' });
    });

    const ids = async (token, query = '') => (await api('get', `/timetable${query}`, token)).body.data;

    it('student sees only their own classes plus breaks on their days', async () => {
      const rows = await ids(A.tokens.student);
      expect(rows.every((s) => s.is_break || [mathA.id, physA.id].includes(s.class_id))).toBe(true);
      expect(rows.map((s) => s.id)).toContain(breakId);
      expect(rows.filter((s) => s.is_break).every((s) => s.day_of_week === 1)).toBe(true);
      // asking for someone else's class returns nothing extra
      const other = await ids(A.tokens.student, `?classIds=${urduB.id}`);
      expect(other.filter((s) => !s.is_break)).toEqual([]);
    });

    it('parent sees the linked child timetable and nothing else', async () => {
      const rows = await ids(A.tokens.parent);
      const lessons = rows.filter((s) => !s.is_break).map((s) => s.class_id);
      expect(lessons.length).toBeGreaterThan(0);
      expect(lessons.every((id) => [mathA.id, physA.id].includes(id))).toBe(true);
    });

    it('teacher sees only own lessons (plus breaks) and cannot view another teacher', async () => {
      const rows = await ids(A.tokens.teacher);
      expect(rows.filter((s) => !s.is_break).every((s) => s.teacher_id === A.teacher.user.id)).toBe(true);
      expect(rows.map((s) => s.id)).toContain(breakId);
      expect((await api('get', `/timetable?teacherId=${T2.user.id}`, A.tokens.teacher)).statusCode).toBe(403);
    });

    it('returns an empty timetable (no orphan breaks) for users without lessons', async () => {
      const lonely = await addUser(A.academy.id, 'STUDENT', 'No Classes');
      expect(await ids(lonely.token)).toEqual([]);
      const idleTeacher = await addUser(A.academy.id, 'TEACHER', 'Idle');
      expect(await ids(idleTeacher.token)).toEqual([]);
    });

    it('keeps academies isolated', async () => {
      const other = await ids(B.tokens.admin);
      expect(other).toEqual([]);
      const bStudent = await ids(B.tokens.student, `?classIds=${mathA.id}`);
      expect(bStudent).toEqual([]);
    });
  });

  describe('parent-child linking', () => {
    it('rejects linking a parent to a child of another academy', async () => {
      const r = await api('post', '/users/link-child', A.tokens.admin).send({ parentId: A.parent.user.id, studentId: B.student.user.id });
      expect(r.statusCode).toBe(404);
      const links = await prisma.parentStudent.count({ where: { parentId: A.parent.user.id, studentId: B.student.user.id } });
      expect(links).toBe(0);
    });

    it('linking the same pair twice does not duplicate the link', async () => {
      const again = await api('post', '/users/link-child', A.tokens.admin).send({ parentId: A.parent.user.id, studentId: A.student.user.id });
      expect(again.statusCode).toBe(200);
      expect(await prisma.parentStudent.count({ where: { parentId: A.parent.user.id, studentId: A.student.user.id } })).toBe(1);
    });
  });
});
