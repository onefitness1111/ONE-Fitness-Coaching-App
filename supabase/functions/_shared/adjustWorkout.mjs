// Apply structured workout-adjust operations to a program.
//
// The model proposes operations. This file is what actually changes the
// program: untouched days and prescriptions stay identical, existing ids
// stay put, and catalog / safety rules are enforced in code.

import { deriveClientGoal, repMismatchWarning } from "../generate-ai-workout-program/goal_reps.mjs";
import { exercisesForRepCheck } from "../generate-ai-workout-program/suggested_days.mjs";
import {
  assignSupersets,
  catalogEntry,
  clampRestField,
  prescriptionFromCatalog,
  restSeconds,
  sanitizeDurationField,
  sanitizeNumericField,
  sanitizeRepsField,
  uid,
} from "./workoutSanitize.mjs";

const DAY_KINDS = new Set(["committed", "suggested"]);
const LATERALITY = new Set(["bilateral", "unilateral", "alternating"]);

export function cloneJson(value) {
  return JSON.parse(JSON.stringify(value ?? null));
}

export function workoutFingerprint(program) {
  const days = Array.isArray(program?.days) ? program.days : Array.isArray(program?.programDays) ? program.programDays : [];
  return JSON.stringify({
    name: program?.name ?? "",
    days: days.map((day) => ({
      id: day?.id ?? "",
      title: day?.title ?? "",
      kind: day?.kind ?? (day?.suggested ? "suggested" : "committed"),
      minutes: day?.minutes ?? null,
      boxing: day?.boxing ?? null,
      exercises: (day?.exercises || []).map((ex) => ({
        id: ex?.id ?? "",
        exerciseId: ex?.exerciseId ?? "",
        sets: ex?.sets ?? "",
        reps: ex?.reps ?? "",
        weight: ex?.weight ?? "",
        time: ex?.time ?? "",
        distance: ex?.distance ?? "",
        rest: ex?.rest ?? "",
        notes: ex?.notes ?? "",
        notesByCoach: !!ex?.notesByCoach,
        laterality: ex?.laterality ?? "",
        supersetId: ex?.supersetId ?? null,
        rounds: ex?.rounds ?? null,
      })),
    })),
  });
}

function daysOf(program) {
  if (Array.isArray(program?.programDays)) return program.programDays;
  if (Array.isArray(program?.days)) return program.days;
  return [];
}

function asText(value) {
  if (value == null) return "";
  if (Array.isArray(value)) return value.map(asText).join(" ");
  return String(value);
}

function injuryText(intake) {
  const answers = intake?.personalTraining?.answers || intake?.answers || {};
  return [
    answers.currentInjuries,
    answers.pastInjuries,
    answers.limitations,
    answers.anythingElse,
  ].map(asText).join(" ").toLowerCase();
}

const INJURY_BLOCKS = [
  { keys: ["knee", "acl", "meniscus"], banned: ["jump", "lunge", "pistol", "box jump", "depth jump", "sissy"] },
  { keys: ["shoulder", "rotator"], banned: ["overhead press", "behind the neck", "upright row", "snatch", "jerk"] },
  { keys: ["back", "disc", "sciatica", "spine"], banned: ["deadlift", "good morning", "sit-up", "sit up"] },
  { keys: ["wrist"], banned: ["front squat", "clean", "push-up", "push up"] },
];

function injuryConflict(name, injuries) {
  if (!injuries) return null;
  const lower = String(name || "").toLowerCase();
  for (const rule of INJURY_BLOCKS) {
    if (!rule.keys.some((key) => injuries.includes(key))) continue;
    const hit = rule.banned.find((word) => lower.includes(word));
    if (hit) return `This client's intake lists an injury that conflicts with "${name}".`;
  }
  return null;
}

function findDay(days, dayId) {
  return days.find((day) => day && String(day.id) === String(dayId)) || null;
}

function findExercise(day, prescriptionId) {
  return (day?.exercises || []).find((ex) => ex && String(ex.id) === String(prescriptionId)) || null;
}

function cloneDay(day) {
  return cloneJson(day);
}

function keepCoachNotes(existing, nextNotes) {
  if (existing?.notesByCoach) {
    return {
      notes: existing.notes,
      notesByCoach: true,
      notesExerciseId: existing.notesExerciseId ?? existing.exerciseId ?? existing.id,
      notesExerciseName: existing.notesExerciseName ?? existing.name,
    };
  }
  if (typeof nextNotes === "string") {
    return { notes: nextNotes, notesByCoach: false };
  }
  return {
    notes: existing?.notes ?? "",
    notesByCoach: !!existing?.notesByCoach,
    notesExerciseId: existing?.notesExerciseId,
    notesExerciseName: existing?.notesExerciseName,
  };
}

function instructionAsksLongerRest(instruction) {
  return /\b([3-9]|[1-9]\d)\s*(m|min|minute)/i.test(instruction || "") || /\brest\b.{0,24}\b(3|4|5)\b/i.test(instruction || "");
}

function instructionAsksSessionLength(instruction) {
  return /\b\d+\s*(min|minute)/i.test(instruction || "") || /\bshorter\b|\blonger\b|\bduration\b/i.test(instruction || "");
}

/**
 * Apply model operations to the current program.
 *
 * Returns { ok, status, program, warnings, refusals, clarification, review }.
 * The returned program is a full snapshot the editor can show. Nothing here
 * writes to the database.
 */
export function applyWorkoutAdjust({
  program,
  operations,
  exerciseMap,
  intake,
  instruction = "",
  modelStatus,
  clarification,
  modelWarnings = [],
  modelRefusals = [],
}) {
  const warnings = [...(modelWarnings || [])].filter(Boolean);
  const refusals = [...(modelRefusals || [])].filter(Boolean);
  const currentDays = daysOf(program).map(cloneDay);
  const before = cloneJson({ ...program, programDays: currentDays, days: currentDays });

  if (modelStatus === "unclear" || (!Array.isArray(operations) || operations.length === 0) && modelStatus !== "refused") {
    return {
      ok: false,
      status: modelStatus === "refused" ? "refused" : "unclear",
      clarification: clarification || "Say which day, exercise, or session length you want changed.",
      warnings,
      refusals,
      program: before,
      review: emptyReview(before),
    };
  }

  if (modelStatus === "refused" && (!operations || operations.length === 0)) {
    return {
      ok: false,
      status: "refused",
      clarification: clarification || "That change isn't safe to make from the current program and intake.",
      warnings,
      refusals,
      program: before,
      review: emptyReview(before),
    };
  }

  const allowLongerRest = instructionAsksLongerRest(instruction);
  if (allowLongerRest) {
    warnings.push("This request asks for rest longer than the usual 2-minute cap. Review it before applying.");
  }
  if (instructionAsksSessionLength(instruction)) {
    warnings.push("Session length is being changed from the usual programming default. Review the new duration before applying.");
  }

  let days = currentDays;
  const injuries = injuryText(intake);
  let applied = 0;

  for (const raw of operations || []) {
    const op = raw && typeof raw === "object" ? raw : null;
    if (!op || typeof op.op !== "string") {
      warnings.push("One proposed change was incomplete and was skipped.");
      continue;
    }
    const result = applyOne(days, op, { exerciseMap, injuries, allowLongerRest, instruction });
    if (result.refusal) {
      refusals.push(result.refusal);
      continue;
    }
    if (result.warning) warnings.push(result.warning);
    if (result.days) {
      days = result.days;
      applied += 1;
    }
  }

  days = days.map((day) => ({
    ...day,
    exercises: assignSupersets(
      (day.exercises || []).map((ex) => ({
        ...ex,
        _supersetGroup: ex._supersetGroup || ex.supersetGroup || null,
      })),
    ),
  }));

  const goal = deriveClientGoal(intake?.personalTraining?.answers || intake?.answers || {});
  const mismatch = repMismatchWarning(goal, exercisesForRepCheck(days));
  if (mismatch) warnings.push(mismatch);

  const nextProgram = {
    ...cloneJson(program || {}),
    programDays: days,
    days,
  };
  const review = buildWorkoutReview(before, nextProgram);
  const uniqueWarnings = unique(warnings);
  const uniqueRefusals = unique(refusals);

  if (applied === 0) {
    return {
      ok: false,
      status: uniqueRefusals.length ? "refused" : "unclear",
      clarification: clarification || (uniqueRefusals[0] || "Nothing in that request could be applied. Try naming the day and the change."),
      warnings: uniqueWarnings,
      refusals: uniqueRefusals,
      program: before,
      review: emptyReview(before),
    };
  }

  const status = uniqueRefusals.length || modelStatus === "partial" ? "partial" : "ok";
  return {
    ok: true,
    status,
    clarification: clarification || null,
    warnings: uniqueWarnings,
    refusals: uniqueRefusals,
    program: nextProgram,
    review,
    fingerprint: workoutFingerprint(before),
  };
}

function applyOne(days, op, ctx) {
  switch (op.op) {
    case "update_day":
      return updateDay(days, op, ctx);
    case "add_day":
      return addDay(days, op, ctx);
    case "remove_day":
      return removeDay(days, op);
    case "reorder_days":
      return reorderDays(days, op);
    case "update_exercise":
      return updateExercise(days, op, ctx);
    case "swap_exercise":
      return swapExercise(days, op, ctx);
    case "add_exercise":
      return addExercise(days, op, ctx);
    case "remove_exercise":
      return removeExercise(days, op);
    case "reorder_exercises":
      return reorderExercises(days, op);
    case "set_superset":
      return setSuperset(days, op);
    case "clear_superset":
      return clearSuperset(days, op);
    case "update_boxing":
      return updateBoxing(days, op);
    default:
      return { warning: `Unknown change "${op.op}" was skipped.` };
  }
}

function updateDay(days, op, ctx) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const next = days.map((item) => {
    if (String(item.id) !== String(op.dayId)) return item;
    const copy = cloneDay(item);
    if (typeof op.title === "string" && op.title.trim()) copy.title = op.title.trim();
    if (DAY_KINDS.has(op.kind)) copy.kind = op.kind;
    if (op.minutes != null && op.minutes !== "") copy.minutes = Number(sanitizeNumericField(op.minutes)) || copy.minutes;
    if (typeof op.rationale === "string") copy.rationale = op.rationale;
    return copy;
  });
  return { days: next };
}

function addDay(days, op, ctx) {
  const exercises = [];
  const seen = new Set();
  for (const ex of op.exercises || []) {
    const built = prescriptionFromCatalog(ex, ctx.exerciseMap, { allowLongerRest: ctx.allowLongerRest });
    if (!built) {
      return { refusal: "A new day named an exercise that is not in the library." };
    }
    if (seen.has(built.exerciseId)) continue;
    const conflict = injuryConflict(built.name, ctx.injuries);
    if (conflict) return { refusal: conflict };
    seen.add(built.exerciseId);
    exercises.push(built);
  }
  if (!op.boxing && exercises.length === 0) {
    return { warning: "A new day had no library exercises and was skipped." };
  }
  const day = {
    id: uid(),
    title: (typeof op.title === "string" && op.title.trim()) || "Day",
    kind: DAY_KINDS.has(op.kind) ? op.kind : "committed",
    exercises: assignSupersets(exercises),
    rationale: typeof op.rationale === "string" ? op.rationale : null,
    minutes: op.minutes != null ? Number(sanitizeNumericField(op.minutes)) || null : null,
    boxing: op.boxing && typeof op.boxing === "object" ? op.boxing : undefined,
  };
  const next = [...days];
  const after = op.afterDayId ? next.findIndex((item) => String(item.id) === String(op.afterDayId)) : next.length - 1;
  const index = after >= 0 ? after + 1 : next.length;
  next.splice(index, 0, day);
  return { days: next };
}

function removeDay(days, op) {
  if (!findDay(days, op.dayId)) return { warning: "A day to remove is no longer in this program." };
  if (days.length <= 1) return { refusal: "The last remaining day cannot be removed." };
  return { days: days.filter((day) => String(day.id) !== String(op.dayId)) };
}

function reorderDays(days, op) {
  const ids = Array.isArray(op.dayIds) ? op.dayIds.map(String) : [];
  if (ids.length !== days.length || new Set(ids).size !== days.length) {
    return { warning: "The requested day order did not match the current days and was skipped." };
  }
  const byId = new Map(days.map((day) => [String(day.id), day]));
  if (ids.some((id) => !byId.has(id))) {
    return { warning: "The requested day order named a day that is not in this program." };
  }
  return { days: ids.map((id) => byId.get(id)) };
}

function updateExercise(days, op, ctx) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const current = findExercise(day, op.prescriptionId);
  if (!current) return { warning: "An exercise in the request is no longer on that day." };
  const nextDays = days.map((item) => {
    if (String(item.id) !== String(op.dayId)) return item;
    return {
      ...cloneDay(item),
      exercises: item.exercises.map((ex) => {
        if (String(ex.id) !== String(op.prescriptionId)) return ex;
        const next = { ...ex };
        if (op.sets != null) next.sets = sanitizeNumericField(op.sets) || ex.sets;
        if (op.reps != null) next.reps = sanitizeRepsField(op.reps).reps || ex.reps;
        if (op.time != null) next.time = sanitizeDurationField(op.time);
        if (op.distance != null) next.distance = sanitizeNumericField(op.distance);
        if (op.rest != null) {
          const requested = restSeconds(op.rest);
          next.rest = clampRestField(op.rest, { allowLonger: ctx.allowLongerRest });
          if (!ctx.allowLongerRest && requested > 120) {
            ctx._restClamped = true;
          }
        }
        if (LATERALITY.has(op.laterality)) next.laterality = op.laterality;
        if (op.rounds != null) next.rounds = Number(sanitizeNumericField(op.rounds)) || ex.rounds;
        const notes = keepCoachNotes(ex, op.notes);
        next.notes = notes.notes;
        next.notesByCoach = notes.notesByCoach;
        if (notes.notesExerciseId) next.notesExerciseId = notes.notesExerciseId;
        if (notes.notesExerciseName) next.notesExerciseName = notes.notesExerciseName;
        if (!ex.rationaleByCoach && typeof op.rationale === "string") {
          next.rationale = op.rationale;
          next.rationaleExerciseId = ex.exerciseId;
          next.rationaleExerciseName = ex.name;
        }
        // Weights stay canonical pounds and are never rewritten by adjust.
        next.weight = ex.weight ?? "";
        next.id = ex.id;
        next.exerciseId = ex.exerciseId;
        next.name = ex.name;
        return next;
      }),
    };
  });
  const warning = ctx._restClamped
    ? "A rest longer than 2 minutes was capped at 2 minutes."
    : (op.reps != null && sanitizeRepsField(op.reps).ranged ? "A rep range was stored as a single number." : null);
  ctx._restClamped = false;
  return { days: nextDays, warning };
}

function swapExercise(days, op, ctx) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const current = findExercise(day, op.prescriptionId);
  if (!current) return { warning: "An exercise to swap is no longer on that day." };
  const real = catalogEntry(ctx.exerciseMap, op.exerciseId);
  if (!real) return { refusal: "A swapped exercise is not in the library." };
  if ((day.exercises || []).some((ex) => String(ex.id) !== String(op.prescriptionId) && String(ex.exerciseId) === String(op.exerciseId))) {
    return { refusal: `"${real.name}" is already on that day.` };
  }
  const conflict = injuryConflict(real.name, ctx.injuries);
  if (conflict) return { refusal: conflict };
  const nextDays = days.map((item) => {
    if (String(item.id) !== String(op.dayId)) return item;
    return {
      ...cloneDay(item),
      exercises: item.exercises.map((ex) => {
        if (String(ex.id) !== String(op.prescriptionId)) return ex;
        const notes = keepCoachNotes(ex, op.notes || op.rationale || "");
        return {
          ...ex,
          id: ex.id,
          exerciseId: String(op.exerciseId),
          name: real.name,
          group: real.primaryMuscle || ex.group,
          laterality: real.unilateral ? "unilateral" : (LATERALITY.has(op.laterality) ? op.laterality : ex.laterality),
          notes: notes.notes,
          notesByCoach: notes.notesByCoach,
          notesExerciseId: notes.notesByCoach ? (notes.notesExerciseId ?? ex.exerciseId) : undefined,
          notesExerciseName: notes.notesByCoach ? (notes.notesExerciseName ?? ex.name) : undefined,
          rationale: ex.rationaleByCoach ? ex.rationale : (typeof op.rationale === "string" ? op.rationale : (op.notes || "")),
          rationaleByCoach: !!ex.rationaleByCoach,
          rationaleExerciseId: String(op.exerciseId),
          rationaleExerciseName: real.name,
          weight: ex.weight ?? "",
        };
      }),
    };
  });
  return { days: nextDays };
}

function addExercise(days, op, ctx) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const built = prescriptionFromCatalog(op, ctx.exerciseMap, { allowLongerRest: ctx.allowLongerRest });
  if (!built) return { refusal: "An added exercise is not in the library." };
  if ((day.exercises || []).some((ex) => String(ex.exerciseId) === String(built.exerciseId))) {
    return { refusal: `"${built.name}" is already on that day.` };
  }
  const conflict = injuryConflict(built.name, ctx.injuries);
  if (conflict) return { refusal: conflict };
  const nextDays = days.map((item) => {
    if (String(item.id) !== String(op.dayId)) return item;
    const exercises = [...(item.exercises || [])];
    const after = op.afterPrescriptionId
      ? exercises.findIndex((ex) => String(ex.id) === String(op.afterPrescriptionId))
      : exercises.length - 1;
    exercises.splice(after >= 0 ? after + 1 : exercises.length, 0, built);
    return { ...cloneDay(item), exercises };
  });
  return { days: nextDays };
}

function removeExercise(days, op) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  if (!findExercise(day, op.prescriptionId)) return { warning: "An exercise to remove is no longer on that day." };
  return {
    days: days.map((item) => {
      if (String(item.id) !== String(op.dayId)) return item;
      return { ...cloneDay(item), exercises: item.exercises.filter((ex) => String(ex.id) !== String(op.prescriptionId)) };
    }),
  };
}

function reorderExercises(days, op) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const ids = Array.isArray(op.prescriptionIds) ? op.prescriptionIds.map(String) : [];
  const current = (day.exercises || []).map((ex) => String(ex.id));
  if (ids.length !== current.length || new Set(ids).size !== ids.length || ids.some((id) => !current.includes(id))) {
    return { warning: "The requested exercise order did not match that day and was skipped." };
  }
  const byId = new Map(day.exercises.map((ex) => [String(ex.id), ex]));
  return {
    days: days.map((item) => String(item.id) === String(op.dayId) ? { ...cloneDay(item), exercises: ids.map((id) => byId.get(id)) } : item),
  };
}

function setSuperset(days, op) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const ids = Array.isArray(op.prescriptionIds) ? op.prescriptionIds.map(String) : [];
  if (ids.length < 2) return { warning: "A superset needs at least two exercises." };
  const positions = ids.map((id) => day.exercises.findIndex((ex) => String(ex.id) === id));
  if (positions.some((index) => index < 0)) return { warning: "A superset named an exercise that is not on that day." };
  const sorted = [...positions].sort((a, b) => a - b);
  for (let i = 1; i < sorted.length; i++) {
    if (sorted[i] !== sorted[i - 1] + 1) return { warning: "A superset can only join exercises that sit next to each other." };
  }
  const groupId = uid();
  return {
    days: days.map((item) => {
      if (String(item.id) !== String(op.dayId)) return item;
      return {
        ...cloneDay(item),
        exercises: item.exercises.map((ex) => ids.includes(String(ex.id)) ? { ...ex, supersetId: groupId } : ex),
      };
    }),
  };
}

function clearSuperset(days, op) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  const target = op.prescriptionId ? findExercise(day, op.prescriptionId) : null;
  const group = op.supersetId || target?.supersetId;
  if (!group) return { warning: "There was no superset to clear." };
  return {
    days: days.map((item) => {
      if (String(item.id) !== String(op.dayId)) return item;
      return {
        ...cloneDay(item),
        exercises: item.exercises.map((ex) => ex.supersetId === group ? { ...ex, supersetId: null } : ex),
      };
    }),
  };
}

function updateBoxing(days, op) {
  const day = findDay(days, op.dayId);
  if (!day) return { warning: "A day in the request is no longer in this program." };
  if (!op.boxing || typeof op.boxing !== "object") return { warning: "A boxing change was incomplete and was skipped." };
  return {
    days: days.map((item) => String(item.id) === String(op.dayId) ? { ...cloneDay(item), boxing: { ...(item.boxing || {}), ...op.boxing } } : item),
  };
}

function emptyReview(program) {
  return { changed: [], unchanged: daysOf(program).map((day) => day.title || "Day") };
}

export function buildWorkoutReview(before, after) {
  const beforeDays = daysOf(before);
  const afterDays = daysOf(after);
  const beforeById = new Map(beforeDays.map((day) => [String(day.id), day]));
  const afterById = new Map(afterDays.map((day) => [String(day.id), day]));
  const changed = [];
  const unchanged = [];

  for (const day of afterDays) {
    const prev = beforeById.get(String(day.id));
    if (!prev) {
      changed.push({
        dayId: day.id,
        title: day.title,
        badge: "New day",
        before: ["Not in program"],
        after: summarizeDay(day),
      });
      continue;
    }
    if (JSON.stringify(summarizeDay(prev)) === JSON.stringify(summarizeDay(day)) && prev.title === day.title) {
      unchanged.push(day.title || "Day");
      continue;
    }
    changed.push({
      dayId: day.id,
      title: day.title,
      badge: "Edited",
      before: summarizeDay(prev),
      after: summarizeDay(day),
    });
  }
  for (const day of beforeDays) {
    if (!afterById.has(String(day.id))) {
      changed.push({
        dayId: day.id,
        title: day.title,
        badge: "Removed",
        before: summarizeDay(day),
        after: ["Removed"],
      });
    }
  }
  return { changed, unchanged };
}

function summarizeDay(day) {
  const lines = [];
  if (day.minutes) lines.push(`${day.minutes} minutes`);
  if (day.boxing) lines.push("Boxing day");
  for (const ex of day.exercises || []) {
    const bits = [ex.name];
    if (ex.sets) bits.push(`${ex.sets} × ${ex.reps || ex.time || ""}`.trim());
    if (ex.rest) bits.push(`rest ${ex.rest}`);
    lines.push(bits.filter(Boolean).join(" · "));
  }
  return lines.length ? lines : ["Empty day"];
}

function unique(list) {
  return [...new Set(list.filter(Boolean))];
}

export const WORKOUT_ADJUST_SCHEMA = {
  type: "object",
  properties: {
    status: { type: "string", enum: ["ok", "unclear", "partial", "refused"] },
    clarification: { type: "string" },
    warnings: { type: "array", items: { type: "string" } },
    refusals: { type: "array", items: { type: "string" } },
    operations: {
      type: "array",
      items: {
        type: "object",
        properties: {
          op: {
            type: "string",
            enum: [
              "update_day",
              "add_day",
              "remove_day",
              "reorder_days",
              "update_exercise",
              "swap_exercise",
              "add_exercise",
              "remove_exercise",
              "reorder_exercises",
              "set_superset",
              "clear_superset",
              "update_boxing",
            ],
          },
          dayId: { type: "string" },
          afterDayId: { type: "string" },
          dayIds: { type: "array", items: { type: "string" } },
          prescriptionId: { type: "string" },
          afterPrescriptionId: { type: "string" },
          prescriptionIds: { type: "array", items: { type: "string" } },
          exerciseId: { type: "string" },
          title: { type: "string" },
          kind: { type: "string" },
          minutes: { type: "string" },
          rationale: { type: "string" },
          sets: { type: "string" },
          reps: { type: "string" },
          time: { type: "string" },
          distance: { type: "string" },
          rest: { type: "string" },
          notes: { type: "string" },
          laterality: { type: "string" },
          rounds: { type: "string" },
          boxingDrill: { type: "boolean" },
          supersetGroup: { type: "string" },
          supersetId: { type: "string" },
          exercises: { type: "array", items: { type: "object" } },
          boxing: { type: "object" },
        },
        required: ["op"],
        additionalProperties: false,
      },
    },
  },
  required: ["status", "operations"],
  additionalProperties: false,
};

export function workoutAdjustSystemPrompt() {
  return [
    "You adjust an existing workout program. You do not write a new program.",
    "Return only structured operations. Change only what the owner asked to change.",
    "Keep every day id and every prescription id that already exists. Never invent an exerciseId; use only the catalog.",
    "Never prescribe a weight. Weights stay as they are, in pounds.",
    "Coach-written cues stay. When you swap or add an exercise, write a short rationale for the new movement.",
    "Support supersets, unilateral work, timed holds, cardio, and boxing days.",
    "Default programming rules still apply unless the owner explicitly overrides a preference such as session length or rep range. If they override a preference, still make the change and add a warning.",
    "Safety limits and injuries are never silently overridden. If a requested change conflicts with an injury or is unsafe, refuse that part and say why.",
    "If the request is unclear, set status to unclear and ask a short question. Do not guess.",
    "If you can do some of the request but not all, set status to partial, apply what is safe, and list what you refused.",
  ].join(" ");
}
