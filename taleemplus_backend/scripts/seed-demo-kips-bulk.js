#!/usr/bin/env node
/* eslint-disable no-console */
/**
 * Bulk demo-data seeder for ONE academy (Kips, TP-0XC0F).
 *
 * Adds 1,000 students, 500 teachers, 500 parents plus sections, subject classes,
 * enrolments, parent links, attendance, fee challans, monthly tests and marks.
 *
 * Safety:
 *   - Dry run by default: everything is inserted inside ONE transaction, counted,
 *     then rolled back. Pass --commit to keep it.
 *   - Inserts only (createMany + skipDuplicates). Never updates or deletes.
 *   - Deterministic: fixed PRNG seed + hash-derived UUIDs, so a re-run inserts 0 rows
 *     (idempotent). Pre-checks abort on any collision with existing data.
 *   - Every demo user has users.extraInfo = MARKER; emails use DEMO_DOMAIN;
 *     challan numbers start with DEMO2-KIPS-; quiz titles start with [DEMO].
 *
 * Usage (from taleemplus_backend):
 *   DATABASE_URL=<unpooled url> node scripts/seed-demo-kips-bulk.js            # dry run
 *   DATABASE_URL=<unpooled url> node scripts/seed-demo-kips-bulk.js --commit   # write
 */
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const bcrypt = require('bcryptjs');
const { PrismaClient } = require('../generated/client');

const ACADEMY_ID = '3c8cbf38-fbaa-46c8-ac82-0e6363f108f1';
const ACADEMY_CODE = 'TP-0XC0F';
const MARKER = 'demo-seed-2026-12';
const DEMO_DOMAIN = 'kips.demo.taleem.edu.pk';
const DEMO_PASSWORD = 'Taleem@2026';
const N_STUDENTS = 1000;
const N_TEACHERS = 500;
const N_PARENTS = 500;
const TODAY = new Date('2026-12-06T00:00:00Z'); // fixed so re-runs are identical
const COMMIT = process.argv.includes('--commit');

const GRADES = [
  { className: '9th Class', program: 'Matric', prefix: '9', fee: 3500 },
  { className: '10th Class', program: 'Matric', prefix: '10', fee: 4000 },
  { className: '1st Year', program: 'Intermediate', prefix: 'FY', fee: 5000 },
  { className: '2nd Year', program: 'Intermediate', prefix: 'SY', fee: 5500 },
];
const SECTIONS = 'CDEFGHIJKLMNOPQR'.split(''); // 16 new sections per grade (A, B exist)
const SUBJECTS = ['Biology', 'Chemistry', 'Computer Science', 'English', 'Islamiat', 'Mathematics', 'Physics', 'Urdu'];
const PERIODS = [
  { period: '2026-09', y: 2026, m: 9, examFee: 0 },
  { period: '2026-10', y: 2026, m: 10, examFee: 500 },
  { period: '2026-11', y: 2026, m: 11, examFee: 0 },
  { period: '2026-12', y: 2026, m: 12, examFee: 0 },
];
const TEST_MONTHS = [
  { name: 'September', y: 2026, m: 9 },
  { name: 'October', y: 2026, m: 10 },
  { name: 'November', y: 2026, m: 11 },
];
const ATT_FROM = '2026-09-01';
const ATT_TO = '2026-12-04';

// ---------- deterministic helpers ----------
function mulberry32(a) {
  return function rnd() {
    a |= 0; a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const rnd = mulberry32(20261206);
const pick = (arr) => arr[Math.floor(rnd() * arr.length)];
const randint = (lo, hi) => lo + Math.floor(rnd() * (hi - lo + 1));
const gauss = () => { const u = 1 - rnd(); const v = rnd(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * v); };
const clamp = (x, lo, hi) => Math.max(lo, Math.min(hi, x));
function uid(key) {
  const h = crypto.createHash('sha1').update(`${MARKER}:${key}`).digest('hex');
  const v = ((parseInt(h[16], 16) & 0x3) | 0x8).toString(16);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-5${h.slice(13, 16)}-${v}${h.slice(17, 20)}-${h.slice(20, 32)}`;
}
const hex16 = (key) => crypto.createHash('sha1').update(`${MARKER}:code:${key}`).digest('hex').slice(0, 16);
const pad = (n, w = 2) => String(n).padStart(w, '0');
const utc = (y, m, d, hh = 0, mm = 0) => new Date(Date.UTC(y, m - 1, d, hh, mm));
const addDays = (date, n) => new Date(date.getTime() + n * 86400000);
const grade = (p) => (p >= 90 ? 'A+' : p >= 80 ? 'A' : p >= 70 ? 'B' : p >= 60 ? 'C' : p >= 50 ? 'D' : 'F');

// ---------- synthetic name pools (fictional combinations) ----------
const MALE = ['Ahmed', 'Ali', 'Hassan', 'Hamza', 'Usman', 'Bilal', 'Zain', 'Faisal', 'Imran', 'Saad', 'Talha', 'Haris', 'Danish', 'Fahad', 'Kashif', 'Waqas', 'Shahzaib', 'Arslan', 'Junaid', 'Noman', 'Owais', 'Rehan', 'Sami', 'Taimoor', 'Umer', 'Waleed', 'Yasir', 'Zeeshan', 'Abdullah', 'Ibrahim', 'Mustafa', 'Hammad', 'Adeel', 'Asad', 'Babar', 'Daniyal', 'Ehsan', 'Farhan', 'Ghulam', 'Haider', 'Irfan', 'Jawad', 'Kamran', 'Luqman', 'Moiz', 'Nabeel', 'Qasim', 'Rizwan', 'Sohail', 'Tariq', 'Uzair', 'Wahab', 'Zubair', 'Aamir', 'Shoaib', 'Raza', 'Salman', 'Shahid', 'Nadeem', 'Muneeb'];
const FEMALE = ['Ayesha', 'Fatima', 'Zainab', 'Maryam', 'Hira', 'Sana', 'Mahnoor', 'Iqra', 'Aiman', 'Areeba', 'Hafsa', 'Khadija', 'Laiba', 'Mehwish', 'Nimra', 'Rabia', 'Saba', 'Tayyaba', 'Umm-e-Hani', 'Warda', 'Yusra', 'Zoya', 'Amna', 'Bushra', 'Dua', 'Eman', 'Farah', 'Ghazal', 'Hareem', 'Javeria', 'Kinza', 'Lubna', 'Momina', 'Noor', 'Rida', 'Sadia', 'Sidra', 'Tooba', 'Uzma', 'Anam', 'Alishba', 'Bisma', 'Erum', 'Fiza', 'Huma', 'Iram', 'Komal', 'Mahira', 'Nida', 'Sehar', 'Shiza', 'Sumaira', 'Rimsha', 'Anum', 'Mariam', 'Sobia', 'Saima', 'Nazia', 'Faiza', 'Asma'];
const SURNAMES = ['Khan', 'Malik', 'Butt', 'Chaudhry', 'Sheikh', 'Qureshi', 'Siddiqui', 'Hashmi', 'Rana', 'Awan', 'Bhatti', 'Mughal', 'Raza', 'Shah', 'Abbasi', 'Javed', 'Iqbal', 'Aslam', 'Ansari', 'Mirza', 'Gill', 'Cheema', 'Bajwa', 'Warraich', 'Tarar', 'Gondal', 'Niazi', 'Afridi', 'Yousafzai', 'Durrani', 'Baig', 'Kazmi', 'Naqvi', 'Rizvi', 'Jaffri', 'Zaidi', 'Farooqi', 'Usmani', 'Lodhi', 'Paracha', 'Sethi', 'Kiyani', 'Janjua', 'Satti', 'Dar', 'Mir', 'Lone', 'Wani', 'Saleem', 'Nawaz'];
const slug = (s) => s.toLowerCase().replace(/[^a-z]/g, '');

// ---------- unique phone numbers ----------
const PHONE_PREFIXES = ['0300', '0301', '0302', '0303', '0304', '0305', '0306', '0307', '0308', '0309', '0311', '0312', '0313', '0314', '0315', '0321', '0322', '0323', '0331', '0332', '0333', '0334', '0335', '0336', '0345', '0346', '0347'];
function makePhoneGen(existing) {
  const used = new Set([...existing].map((p) => String(p).replace(/\D/g, '')));
  return () => {
    for (;;) {
      const p = `${pick(PHONE_PREFIXES)}-${randint(1000000, 9999999)}`;
      const k = p.replace(/\D/g, '');
      if (!used.has(k)) { used.add(k); return p; }
    }
  };
}

function weekdays(from, to) {
  const out = [];
  for (let d = new Date(`${from}T00:00:00Z`); d <= new Date(`${to}T00:00:00Z`); d = addDays(d, 1)) {
    const wd = d.getUTCDay();
    if (wd !== 0 && wd !== 6) out.push(d.toISOString().slice(0, 10));
  }
  return out;
}

// =====================================================================
function build(existingPhones) {
  const phone = makePhoneGen(existingPhones);
  const passwordHash = bcrypt.hashSync(DEMO_PASSWORD, 10); // same algorithm/cost as authController

  // --- families (parents) and how many children each has (1-3, total = N_STUDENTS) ---
  const kidsPer = Array(N_PARENTS).fill(1);
  let extra = N_STUDENTS - N_PARENTS;
  while (extra > 0) {
    const i = randint(0, N_PARENTS - 1);
    if (kidsPer[i] < 3) { kidsPer[i] += 1; extra -= 1; }
  }
  const families = [];
  for (let f = 0; f < N_PARENTS; f++) {
    const surname = pick(SURNAMES);
    const father = `${pick(MALE)} ${surname}`;
    const isMother = rnd() < 0.15;
    const parentName = isMother ? `${pick(FEMALE)} ${surname}` : father;
    const r = rnd();
    const payType = r < 0.68 ? 'reliable' : r < 0.9 ? 'late' : 'defaulter';
    families.push({ f, surname, father, parentName, payType, kids: kidsPer[f] });
  }

  // --- students (siblings share family surname) ---
  const students = [];
  for (const fam of families) {
    for (let k = 0; k < fam.kids; k++) {
      const female = rnd() < 0.5;
      const first = pick(female ? FEMALE : MALE);
      students.push({ fam, first, fullName: `${first} ${fam.surname}`, ability: gauss(), diligence: gauss() });
    }
  }
  // shuffle then place: 250 per grade, 16 sections per grade (10x16 + 6x15)
  for (let i = students.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [students[i], students[j]] = [students[j], students[i]]; }

  const sections = [];
  const classes = [];
  let sIdx = 0;
  for (const g of GRADES) {
    const perGrade = N_STUDENTS / GRADES.length;
    SECTIONS.forEach((sec, si) => {
      const size = si < perGrade - 15 * SECTIONS.length ? 16 : 15;
      const section = { id: uid(`section:${g.className}:${sec}`), g, sec, students: [] };
      for (let r = 1; r <= size; r++) {
        const st = students[sIdx++];
        st.section = section;
        st.roll = `${g.prefix}${sec}-${pad(r)}`;
        section.students.push(st);
      }
      sections.push(section);
      for (const subject of SUBJECTS) {
        classes.push({ id: uid(`class:${g.className}:${sec}:${subject}`), section, subject, label: `${g.className} - ${sec}` });
      }
    });
  }
  if (sIdx !== N_STUDENTS) throw new Error(`placement mismatch ${sIdx}`);

  // --- teachers: 500 across 8 subjects; every teacher gets >=1 class (512 classes) ---
  const teachers = [];
  for (let t = 0; t < N_TEACHERS; t++) {
    const subject = SUBJECTS[t % SUBJECTS.length];
    const female = rnd() < 0.55;
    const first = pick(female ? FEMALE : MALE);
    const surname = pick(SURNAMES);
    teachers.push({ i: t, id: uid(`teacher:${t}`), subject, fullName: `${first} ${surname}`, first, surname, classes: [] });
  }
  for (const subject of SUBJECTS) {
    const pool = teachers.filter((t) => t.subject === subject);
    classes.filter((c) => c.subject === subject).forEach((c, k) => {
      const t = pool[k % pool.length];
      c.teacher = t;
      t.classes.push(c);
    });
  }

  // --- user rows ---
  const users = [];
  const creds = [];
  const addUser = (row) => { users.push(row); creds.push([row.role, row.fullName, row.email, DEMO_PASSWORD, row.rollNumber || '', row.academyClass || '']); };
  let seq = 0;
  const email = (first, last) => `${slug(first)}.${slug(last)}.${pad(++seq, 4)}@${DEMO_DOMAIN}`;

  for (const t of teachers) {
    const y = pick([2022, 2023, 2024, 2025, 2026]);
    addUser({
      id: t.id, email: email(t.first, t.surname), passwordHash, fullName: t.fullName, role: 'TEACHER',
      accountStatus: 'ACTIVE', academyId: ACADEMY_ID, phoneNumber: phone(), subject: t.subject, extraInfo: MARKER,
      joiningDate: utc(y, y === 2026 ? randint(1, 8) : randint(1, 12), randint(1, 28)),
      assignedSections: [...new Set(t.classes.map((c) => `${c.section.g.className}||${c.section.sec}`))],
      academyClass: t.classes.map((c) => `${c.label} ${c.subject}`).join('; '),
    });
  }
  for (const fam of families) {
    fam.id = uid(`parent:${fam.f}`);
    const [first, ...rest] = fam.parentName.split(' ');
    addUser({
      id: fam.id, email: email(first, rest.join(' ')), passwordHash, fullName: fam.parentName, role: 'PARENT',
      accountStatus: 'ACTIVE', academyId: ACADEMY_ID, phoneNumber: phone(), extraInfo: MARKER,
    });
  }
  students.forEach((st, i) => {
    st.id = uid(`student:${i}`);
    addUser({
      id: st.id, email: email(st.first, st.fam.surname), passwordHash, fullName: st.fullName, role: 'STUDENT',
      accountStatus: 'ACTIVE', academyId: ACADEMY_ID, phoneNumber: phone(), extraInfo: MARKER,
      studentCode: hex16(`student:${i}`), rollNumber: st.roll, joiningDate: utc(2026, 8, randint(1, 25)),
      academyClass: `${st.section.g.className} - ${st.section.sec}`,
    });
  });

  // --- structure rows ---
  const classSections = sections.map((s) => ({ id: s.id, academyId: ACADEMY_ID, className: s.g.className, program: s.g.program, section: s.sec }));
  const classRows = classes.map((c) => ({
    id: c.id, academyId: ACADEMY_ID, className: c.section.g.className, section: c.section.sec, subject: c.subject,
    program: c.section.g.program, classSectionId: c.section.id, primaryTeacherId: c.teacher.id,
  }));
  const sectionEnrollments = [];
  const subjectEnrollments = [];
  for (const s of sections) {
    for (const st of s.students) {
      sectionEnrollments.push({ id: uid(`secenr:${st.id}`), sectionId: s.id, studentId: st.id, rollNumber: st.roll });
    }
  }
  for (const c of classes) {
    for (const st of c.section.students) {
      subjectEnrollments.push({ id: uid(`subenr:${c.id}:${st.id}`), classId: c.id, studentId: st.id, rollNumber: st.roll });
    }
  }
  const parentLinks = students.map((st) => ({ id: uid(`link:${st.fam.id}:${st.id}`), parentId: st.fam.id, studentId: st.id }));

  // --- attendance: 2 subject periods per school day, rotating through the 8 subjects ---
  const days = weekdays(ATT_FROM, ATT_TO);
  const attendance = [];
  const attStats = new Map();
  const classBySec = new Map();
  for (const c of classes) {
    if (!classBySec.has(c.section.id)) classBySec.set(c.section.id, []);
    classBySec.get(c.section.id).push(c);
  }
  days.forEach((day, di) => {
    for (const s of sections) {
      const secClasses = classBySec.get(s.id);
      const offset = SECTIONS.indexOf(s.sec);
      for (const slot of [0, 1]) {
        const c = secClasses[(di * 2 + slot + offset) % secClasses.length];
        for (const st of s.students) {
          const pPresent = clamp(0.86 + 0.05 * st.diligence + 0.02 * st.ability, 0.6, 0.98);
          const r = rnd();
          let status = 'PRESENT';
          if (r > pPresent) {
            const q = rnd();
            status = q < 0.62 ? 'ABSENT' : q < 0.92 ? 'LATE' : 'LEAVE';
          }
          attendance.push({
            id: uid(`att:${c.id}:${st.id}:${day}`), academyId: ACADEMY_ID, classId: c.id, studentId: st.id,
            logDate: day, status, markedById: c.teacher.id, recordedAt: new Date(`${day}T${slot ? '06:15' : '04:30'}:00Z`),
          });
          const a = attStats.get(st.id) || { n: 0, p: 0 };
          a.n += 1; if (status === 'PRESENT' || status === 'LATE') a.p += 1;
          attStats.set(st.id, a);
        }
      }
    }
  });

  // --- fee challans: Sep-Dec, behaviour driven by family payment profile ---
  const challans = [];
  let chSeq = 0;
  for (const p of PERIODS) {
    chSeq = 0;
    for (const st of students) {
      chSeq += 1;
      const g = st.section.g;
      const issueDate = utc(p.y, p.m, 1, 4, 0); // 09:00 PKT
      const dueDate = utc(p.y, p.m, 10, 18, 59); // 23:59 PKT
      const pOnTime = { reliable: 0.93, late: 0.35, defaulter: 0.15 }[st.fam.payType];
      const pLate = { reliable: 0.06, late: 0.55, defaulter: 0.35 }[st.fam.payType];
      const r = rnd();
      let paidAt = null;
      let fine = 0;
      if (r < pOnTime) {
        paidAt = utc(p.y, p.m, randint(2, 10), randint(4, 12), randint(0, 59));
      } else if (r < pOnTime + pLate) {
        paidAt = addDays(dueDate, randint(2, 25));
        fine = 200;
      }
      if (paidAt && paidAt >= TODAY) { paidAt = null; fine = 0; } // not yet happened
      let status;
      if (paidAt) status = 'PAID';
      else if (dueDate < TODAY) { status = 'OVERDUE'; fine = 200; } else status = 'PENDING';
      const monthly = g.fee;
      const total = monthly + p.examFee + fine;
      challans.push({
        id: uid(`challan:${p.period}:${st.id}`), academyId: ACADEMY_ID,
        challanNumber: `DEMO2-KIPS-${p.period.replace('-', '')}-${pad(chSeq, 4)}`,
        studentId: st.id, studentName: st.fullName, fatherName: st.fam.father,
        classLabel: `${g.className} - ${st.section.sec}`, rollNumber: st.roll,
        issueDate, dueDate, monthlyFee: monthly, admissionFee: 0, examFee: p.examFee, transportFee: 0,
        fine, totalAmount: total, status, paidAt, billingPeriod: p.period,
      });
    }
  }

  // --- monthly tests (one per subject class per month) and marks ---
  const quizzes = [];
  const marks = [];
  const subjAptitude = new Map();
  const FEEDBACK = { 'A+': 'Outstanding work, keep it up.', A: 'Very good performance.', B: 'Good effort; revise weak topics.', C: 'Satisfactory; needs more practice.', D: 'Below expectations; please attend revision classes.', F: 'Needs serious improvement; parent meeting advised.' };
  TEST_MONTHS.forEach((tm, mi) => {
    for (const c of classes) {
      const day = 14 + ((SUBJECTS.indexOf(c.subject) * 2 + SECTIONS.indexOf(c.section.sec)) % 12);
      const totalMarks = 50;
      const quiz = {
        id: uid(`quiz:${c.id}:${tm.name}`), academyId: ACADEMY_ID, classId: c.id, classLabel: c.label,
        title: `[DEMO] ${c.subject} Monthly Test - ${tm.name}`, subject: c.subject, month: tm.name,
        session: 'Monthly Test', chapter: `Chapter ${mi * 2 + 1}-${mi * 2 + 2}`, difficulty: pick(['Easy', 'Medium', 'Medium', 'Hard']),
        totalMarks, testDate: utc(tm.y, tm.m, day, 5, 0), attemptMode: 'PAPER',
        instructions: 'Demo/test assessment generated for presentation and ML validation. Not a genuine result.',
        createdById: c.teacher.id, createdAt: utc(tm.y, tm.m, day - 3, 6, 0),
      };
      quizzes.push(quiz);
      for (const st of c.section.students) {
        const key = `${st.id}:${c.subject}`;
        if (!subjAptitude.has(key)) subjAptitude.set(key, gauss());
        const att = attStats.get(st.id);
        const attRate = att ? att.p / att.n : 0.9;
        const pct = clamp(60 + 12 * st.ability + 4 * subjAptitude.get(key) + 3 * st.diligence + 40 * (attRate - 0.9) + 1.5 * mi + 6 * gauss(), 8, 100);
        const obtained = Math.round((pct / 100) * totalMarks);
        const percentage = Math.round((obtained / totalMarks) * 10000) / 100;
        const gl = grade(percentage);
        marks.push({
          id: uid(`mark:${quiz.id}:${st.id}`), academyId: ACADEMY_ID, quizId: quiz.id, studentId: st.id, studentName: st.fullName,
          classId: c.id, subject: c.subject, month: tm.name, marksObtained: obtained, totalMarks, percentage, gradeLetter: gl,
          teacherFeedback: FEEDBACK[gl],
        });
      }
    }
  });

  return { users, creds, classSections, classRows, sectionEnrollments, subjectEnrollments, parentLinks, attendance, challans, quizzes, marks };
}

// =====================================================================
async function insertAll(tx, model, rows, batch = 4000) {
  let n = 0;
  for (let i = 0; i < rows.length; i += batch) {
    const r = await tx[model].createMany({ data: rows.slice(i, i + batch), skipDuplicates: true });
    n += r.count;
  }
  return n;
}

async function main() {
  if (!process.env.DATABASE_URL) throw new Error('DATABASE_URL is not set');
  const prisma = new PrismaClient();
  const t0 = Date.now();
  try {
    const academy = await prisma.academy.findUnique({ where: { id: ACADEMY_ID }, select: { id: true, code: true, name: true } });
    if (!academy || academy.code !== ACADEMY_CODE) throw new Error(`Academy ${ACADEMY_ID}/${ACADEMY_CODE} not found`);
    console.log(`Target academy: ${academy.name} (${academy.code}) ${academy.id}`);
    console.log(`Mode: ${COMMIT ? 'COMMIT' : 'DRY RUN (rolls back)'}`);

    const existingPhones = (await prisma.user.findMany({ where: { phoneNumber: { not: null } }, select: { phoneNumber: true } })).map((u) => u.phoneNumber);
    const d = build(existingPhones);
    const { creds, ...rows } = d;
    const planned = Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, v.length]));
    console.log('Planned rows:', planned);

    // ---- pre-checks (read-only) ----
    const already = await prisma.user.count({ where: { academyId: ACADEMY_ID, extraInfo: MARKER } });
    const emailClash = await prisma.user.count({ where: { email: { in: d.users.map((u) => u.email) }, NOT: { id: { in: d.users.map((u) => u.id) } } } });
    const codeClash = await prisma.user.count({ where: { studentCode: { in: d.users.filter((u) => u.studentCode).map((u) => u.studentCode) }, NOT: { id: { in: d.users.map((u) => u.id) } } } });
    const secClash = await prisma.classSection.count({ where: { academyId: ACADEMY_ID, className: { in: GRADES.map((g) => g.className) }, section: { in: SECTIONS }, NOT: { id: { in: d.classSections.map((s) => s.id) } } } });
    const clsClash = await prisma.class.count({ where: { academyId: ACADEMY_ID, className: { in: GRADES.map((g) => g.className) }, section: { in: SECTIONS }, NOT: { id: { in: d.classRows.map((c) => c.id) } } } });
    const chClash = await prisma.feeChallan.count({ where: { challanNumber: { in: d.challans.map((c) => c.challanNumber) }, NOT: { id: { in: d.challans.map((c) => c.id) } } } });
    console.log('Pre-checks:', { alreadySeededUsers: already, emailClash, codeClash, secClash, clsClash, chClash });
    if (emailClash || codeClash || secClash || clsClash || chClash) throw new Error('Collision with existing data; aborting without changes.');
    if (already === d.users.length) console.log('All demo users already present: re-run will insert 0 rows (idempotent).');

    const before = await countAcademy(prisma);

    const DRY = '__DRY_RUN_ROLLBACK__';
    let inserted;
    try {
      await prisma.$transaction(async (tx) => {
        inserted = {};
        inserted.users = await insertAll(tx, 'user', d.users.map(({ academyClass, ...u }) => u), 1000);
        inserted.classSections = await insertAll(tx, 'classSection', d.classSections);
        inserted.classes = await insertAll(tx, 'class', d.classRows);
        inserted.sectionEnrollments = await insertAll(tx, 'classSectionEnrollment', d.sectionEnrollments);
        inserted.subjectEnrollments = await insertAll(tx, 'studentEnrollment', d.subjectEnrollments);
        inserted.parentLinks = await insertAll(tx, 'parentStudent', d.parentLinks);
        inserted.attendance = await insertAll(tx, 'attendanceRecord', d.attendance, 5000);
        inserted.challans = await insertAll(tx, 'feeChallan', d.challans);
        inserted.quizzes = await insertAll(tx, 'quiz', d.quizzes);
        inserted.marks = await insertAll(tx, 'testMark', d.marks, 4000);
        console.log('Inserted in transaction:', inserted);
        const during = await countAcademy(tx);
        console.log('Academy totals inside transaction:', diff(before, during));
        if (!COMMIT) throw new Error(DRY);
      }, { timeout: 20 * 60 * 1000, maxWait: 60 * 1000 });
    } catch (e) {
      if (e.message !== DRY) throw e;
      console.log('DRY RUN: transaction rolled back, nothing written.');
    }

    if (COMMIT) {
      const after = await countAcademy(prisma);
      console.log('Committed. Academy totals before -> after:', diff(before, after));
      const out = path.resolve(__dirname, '../../DEMO_SEED_CREDENTIALS_2026-12.csv');
      const esc = (v) => `"${String(v).replace(/"/g, '""')}"`;
      fs.writeFileSync(out, ['role,full_name,email,password,roll_number,class_or_classes', ...creds.map((r) => r.map(esc).join(','))].join('\n'));
      console.log(`Credentials written to ${out}`);
    }
    console.log(`Done in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
  } finally {
    await prisma.$disconnect();
  }
}

async function countAcademy(db) {
  const A = ACADEMY_ID;
  const [students, teachers, parents, demoUsers, sections, classes, secEnr, subEnr, links, att, ch, quizzes, marks] = await Promise.all([
    db.user.count({ where: { academyId: A, role: 'STUDENT' } }),
    db.user.count({ where: { academyId: A, role: 'TEACHER' } }),
    db.user.count({ where: { academyId: A, role: 'PARENT' } }),
    db.user.count({ where: { academyId: A, extraInfo: MARKER } }),
    db.classSection.count({ where: { academyId: A } }),
    db.class.count({ where: { academyId: A } }),
    db.classSectionEnrollment.count({ where: { section: { academyId: A } } }),
    db.studentEnrollment.count({ where: { class: { academyId: A } } }),
    db.parentStudent.count({ where: { student: { academyId: A } } }),
    db.attendanceRecord.count({ where: { academyId: A } }),
    db.feeChallan.count({ where: { academyId: A } }),
    db.quiz.count({ where: { academyId: A } }),
    db.testMark.count({ where: { academyId: A } }),
  ]);
  return { students, teachers, parents, demoUsers, sections, classes, secEnr, subEnr, links, att, ch, quizzes, marks };
}
const diff = (a, b) => Object.fromEntries(Object.keys(a).map((k) => [k, `${a[k]} -> ${b[k]} (+${b[k] - a[k]})`]));

main().catch((e) => { console.error('FAILED:', e.message); process.exit(1); });
