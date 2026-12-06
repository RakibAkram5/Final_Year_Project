/**
 * Weekly timetable generation and conflict detection.
 *
 * Pure functions (no database access) so they can be unit-tested and reused by
 * scripts. Times are minutes after midnight; days are 1 (Monday) to 7 (Sunday).
 *
 * generateTimetable() fills each section's week with its subject classes:
 *   - each class gets weeklyPeriods[subject] lessons (minus lessons it already has),
 *   - at most one lesson of a subject per day for a section,
 *   - a teacher, a section and a room are never in two places at once,
 *   - existing slots are respected as fixed bookings,
 *   - days are kept balanced.
 * It is deterministic for a given seed.
 */

const overlaps = (a, b) => a.day === b.day && a.start < b.end && b.start < a.end;

function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const shuffle = (arr, rnd) => {
  const out = [...arr];
  for (let i = out.length - 1; i > 0; i -= 1) {
    const j = Math.floor(rnd() * (i + 1));
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
};

/** Index of bookings by resource key, so overlap checks stay cheap. */
class Calendar {
  constructor() { this.byKey = new Map(); }

  add(key, slot) {
    if (!key) return;
    if (!this.byKey.has(key)) this.byKey.set(key, []);
    this.byKey.get(key).push(slot);
  }

  remove(key, slot) {
    const list = this.byKey.get(key);
    if (!list) return;
    const i = list.indexOf(slot);
    if (i >= 0) list.splice(i, 1);
  }

  busy(key, slot) {
    if (!key) return false;
    return (this.byKey.get(key) || []).some((s) => overlaps(s, slot));
  }
}

const roomKey = (room) => (room ? `room:${String(room).trim().toLowerCase()}` : null);

/**
 * @param {object} input
 * @param {Array<{key:string, room?:string, days?:number[], periods?:Array<{start:number,end:number}>,
 *   classes:Array<{id:string, subject:string, teacherId?:string|null}>}>} input.sections
 * @param {number[]} input.days            default working days
 * @param {Array<{start:number,end:number}>} input.periods  default teaching periods
 * @param {Object<string,number>} input.weeklyPeriods  lessons per week by subject
 * @param {Array<{classId?:string, sectionKey?:string, teacherId?:string, room?:string,
 *   day:number, start:number, end:number}>} [input.existing]  fixed bookings
 * @param {number} [input.seed]
 * @param {number} [input.attempts]  restarts per section
 */
function generateTimetable({ sections, days, periods, weeklyPeriods, existing = [], seed = 1, attempts = 300 }) {
  const rnd = mulberry32(seed);
  const teachers = new Calendar();
  const sectionCal = new Calendar();
  const rooms = new Calendar();

  const existingPerClass = new Map();
  for (const e of existing) {
    if (e.isBreak) continue;
    teachers.add(e.teacherId && `t:${e.teacherId}`, e);
    sectionCal.add(e.sectionKey && `s:${e.sectionKey}`, e);
    rooms.add(roomKey(e.room), e);
    if (e.classId) existingPerClass.set(e.classId, (existingPerClass.get(e.classId) || 0) + 1);
  }

  // Load per teacher across all sections: busiest teachers' sections go first.
  const load = new Map();
  for (const sec of sections) {
    for (const c of sec.classes) {
      const n = Math.max(0, (weeklyPeriods[c.subject] || 0) - (existingPerClass.get(c.id) || 0));
      if (c.teacherId) load.set(c.teacherId, (load.get(c.teacherId) || 0) + n);
    }
  }
  const order = [...sections].sort((a, b) => {
    const la = Math.max(0, ...a.classes.map((c) => load.get(c.teacherId) || 0));
    const lb = Math.max(0, ...b.classes.map((c) => load.get(c.teacherId) || 0));
    return lb - la || a.key.localeCompare(b.key);
  });

  const slots = [];
  const unplaced = [];

  for (const sec of order) {
    const secDays = sec.days || days;
    const secPeriods = sec.periods || periods;
    const demand = sec.classes
      .map((c) => ({ c, need: Math.max(0, (weeklyPeriods[c.subject] || 0) - (existingPerClass.get(c.id) || 0)) }))
      .filter((d) => d.need > 0);
    const capacity = secDays.length * secPeriods.length;
    const totalNeed = demand.reduce((s, d) => s + d.need, 0);

    let best = null;
    for (let attempt = 0; attempt < attempts; attempt += 1) {
      const placed = [];
      const subjectDays = new Map(); // subject -> Set(day)
      const dayLoad = new Map(secDays.map((d) => [d, 0]));
      let missing = 0;

      // Most constrained first: busier teacher, then more lessons; random tie-break.
      const queue = shuffle(demand, rnd).sort((x, y) =>
        (load.get(y.c.teacherId) || 0) - (load.get(x.c.teacherId) || 0) || y.need - x.need);

      for (const { c, need } of queue) {
        for (let k = 0; k < need; k += 1) {
          const used = subjectDays.get(c.subject) || new Set();
          const candidates = [];
          for (const day of shuffle(secDays, rnd)) {
            if (used.has(day)) continue;
            for (const p of shuffle(secPeriods, rnd)) {
              const slot = { day, start: p.start, end: p.end };
              if (sectionCal.busy(`s:${sec.key}`, slot)) continue;
              if (c.teacherId && teachers.busy(`t:${c.teacherId}`, slot)) continue;
              if (sec.room && rooms.busy(roomKey(sec.room), slot)) continue;
              candidates.push(slot);
            }
          }
          if (!candidates.length) { missing += 1; continue; }
          candidates.sort((a, b) => dayLoad.get(a.day) - dayLoad.get(b.day));
          const chosen = candidates[0];
          const slot = {
            classId: c.id, subject: c.subject, teacherId: c.teacherId || null,
            sectionKey: sec.key, room: sec.room || '', day: chosen.day, start: chosen.start, end: chosen.end
          };
          placed.push(slot);
          sectionCal.add(`s:${sec.key}`, slot);
          teachers.add(c.teacherId && `t:${c.teacherId}`, slot);
          rooms.add(roomKey(slot.room), slot);
          used.add(chosen.day);
          subjectDays.set(c.subject, used);
          dayLoad.set(chosen.day, dayLoad.get(chosen.day) + 1);
        }
      }

      if (!best || missing < best.missing) best = { placed, missing };
      if (missing === 0) break;
      // undo this attempt before retrying
      for (const s of placed) {
        sectionCal.remove(`s:${sec.key}`, s);
        teachers.remove(s.teacherId && `t:${s.teacherId}`, s);
        rooms.remove(roomKey(s.room), s);
      }
    }

    if (best.missing > 0) {
      // re-apply the best attempt (it was undone above)
      for (const s of best.placed) {
        sectionCal.add(`s:${sec.key}`, s);
        teachers.add(s.teacherId && `t:${s.teacherId}`, s);
        rooms.add(roomKey(s.room), s);
      }
      unplaced.push({ sectionKey: sec.key, missing: best.missing, needed: totalNeed, capacity });
    }
    slots.push(...best.placed);
  }

  return { slots, unplaced };
}

/**
 * Finds every pair of overlapping lessons that share a teacher, a room, a
 * section, or an enrolled student. Breaks are ignored.
 * @param {Array<{id?:string, classId?:string, teacherId?:string, room?:string,
 *   sectionKey?:string, day:number, start:number, end:number, isBreak?:boolean}>} slots
 * @param {Map<string,string[]>|Object<string,string[]>} [studentsByClass] classId -> studentIds
 */
function findConflicts(slots, studentsByClass = new Map()) {
  const lookup = studentsByClass instanceof Map ? studentsByClass : new Map(Object.entries(studentsByClass));
  const lessons = slots.filter((s) => !s.isBreak);
  const conflicts = [];
  const check = (kind, keyOf) => {
    const groups = new Map();
    for (const s of lessons) {
      for (const k of [].concat(keyOf(s) || [])) {
        if (!groups.has(k)) groups.set(k, []);
        groups.get(k).push(s);
      }
    }
    for (const [key, list] of groups) {
      const sorted = [...list].sort((a, b) => a.day - b.day || a.start - b.start);
      for (let i = 0; i < sorted.length; i += 1) {
        for (let j = i + 1; j < sorted.length && sorted[j].day === sorted[i].day && sorted[j].start < sorted[i].end; j += 1) {
          if (overlaps(sorted[i], sorted[j])) conflicts.push({ kind, key, a: sorted[i], b: sorted[j] });
        }
      }
    }
  };
  check('teacher', (s) => s.teacherId);
  check('room', (s) => (s.room ? String(s.room).trim().toLowerCase() : null));
  check('section', (s) => s.sectionKey);
  check('student', (s) => lookup.get(s.classId) || []);
  return conflicts;
}

const toMinutes = (hhmm) => {
  const [h, m] = String(hhmm).split(':').map(Number);
  return h * 60 + m;
};
const toHHMM = (minutes) => `${String(Math.floor(minutes / 60)).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`;

module.exports = { generateTimetable, findConflicts, overlaps, toMinutes, toHHMM };
