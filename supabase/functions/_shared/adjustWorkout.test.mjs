import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { applyWorkoutAdjust, workoutFingerprint } from "./adjustWorkout.mjs";
import { clampRestField } from "./workoutSanitize.mjs";

const catalog = new Map([
  ["sq", { name: "Barbell back squat", primaryMuscle: "legs" }],
  ["lp", { name: "Leg Press", primaryMuscle: "legs" }],
  ["wl", { name: "Walking lunge", primaryMuscle: "legs" }],
  ["pl", { name: "Front plank", primaryMuscle: "core" }],
  ["bp", { name: "Dumbbell incline bench press", primaryMuscle: "chest" }],
  ["pu", { name: "Push-up", primaryMuscle: "chest" }],
  ["bj", { name: "Box jump", primaryMuscle: "legs" }],
]);

function sampleProgram() {
  return {
    name: "4-Day Strength Program",
    status: "draft",
    source: "ai",
    programDays: [
      {
        id: "d1",
        title: "Day 1 — Upper Body",
        kind: "committed",
        exercises: [
          { id: "e1", exerciseId: "bp", name: "Dumbbell incline bench press", sets: "3", reps: "10", weight: "40", rest: "90s", notes: "Keep the bench at 30 degrees", notesByCoach: true, laterality: "bilateral" },
        ],
      },
      {
        id: "d2",
        title: "Day 2 — Lower Body",
        kind: "committed",
        minutes: 60,
        exercises: [
          { id: "e2", exerciseId: "wl", name: "Walking lunge", sets: "3", reps: "10", weight: "", rest: "60s", notes: "Generated cue", notesByCoach: false, laterality: "alternating" },
          { id: "e3", exerciseId: "sq", name: "Barbell back squat", sets: "4", reps: "8", weight: "135", rest: "2m", notes: "", laterality: "bilateral" },
          { id: "e4", exerciseId: "pl", name: "Front plank", sets: "3", reps: "", time: "45s", weight: "", rest: "45s", notes: "", laterality: "bilateral" },
        ],
      },
      {
        id: "d3",
        title: "Day 3 — Push",
        kind: "committed",
        exercises: [
          { id: "e5", exerciseId: "pu", name: "Push-up", sets: "3", reps: "12", weight: "", rest: "60s", notes: "", laterality: "bilateral" },
        ],
      },
    ],
  };
}

test("owner check stays on the adjust workout function", () => {
  const src = readFileSync(new URL("../adjust-ai-workout-program/index.ts", import.meta.url), "utf8");
  assert.match(src, /callerProfile\?\.role !== "owner"/);
  assert.match(src, /Only the owner can adjust a program/);
  assert.doesNotMatch(src, /saveProgramDraft|save_program_draft|updateClient/);
});

test("targeted swap and duration leave other days and ids unchanged", () => {
  const program = sampleProgram();
  const result = applyWorkoutAdjust({
    program,
    instruction: "Make Day 2 about 45 minutes, swap lunges for leg press, and drop the plank",
    exerciseMap: catalog,
    intake: { personalTraining: { answers: { primaryGoal: ["Strength"] } } },
    operations: [
      { op: "update_day", dayId: "d2", minutes: "45" },
      { op: "swap_exercise", dayId: "d2", prescriptionId: "e2", exerciseId: "lp", rationale: "Easier on the knees while keeping the squat pattern." },
      { op: "remove_exercise", dayId: "d2", prescriptionId: "e4" },
    ],
    modelStatus: "ok",
  });
  assert.equal(result.ok, true);
  const days = result.program.programDays;
  assert.equal(days[0].id, "d1");
  assert.deepEqual(days[0], program.programDays[0]);
  assert.equal(days[2].id, "d3");
  assert.deepEqual(days[2], program.programDays[2]);
  assert.equal(days[1].id, "d2");
  assert.equal(days[1].minutes, 45);
  assert.equal(days[1].exercises[0].id, "e2");
  assert.equal(days[1].exercises[0].exerciseId, "lp");
  assert.equal(days[1].exercises[0].name, "Leg Press");
  assert.equal(days[1].exercises[1].id, "e3");
  assert.equal(days[1].exercises[1].weight, "135");
  assert.equal(days[1].exercises.some((ex) => ex.id === "e4"), false);
  assert.equal(result.review.unchanged.includes("Day 1 — Upper Body"), true);
  assert.equal(result.review.unchanged.includes("Day 3 — Push"), true);
});

test("coach-written cues survive a swap; generated notes are replaced", () => {
  const program = sampleProgram();
  const swappedCoach = applyWorkoutAdjust({
    program,
    instruction: "Swap the incline press",
    exerciseMap: catalog,
    intake: {},
    operations: [{ op: "swap_exercise", dayId: "d1", prescriptionId: "e1", exerciseId: "pu", notes: "New generated line" }],
    modelStatus: "ok",
  });
  assert.equal(swappedCoach.program.programDays[0].exercises[0].notes, "Keep the bench at 30 degrees");
  assert.equal(swappedCoach.program.programDays[0].exercises[0].notesByCoach, true);

  const swappedGenerated = applyWorkoutAdjust({
    program,
    instruction: "Swap lunges",
    exerciseMap: catalog,
    intake: {},
    operations: [{ op: "swap_exercise", dayId: "d2", prescriptionId: "e2", exerciseId: "lp", notes: "Control the descent." }],
    modelStatus: "ok",
  });
  assert.equal(swappedGenerated.program.programDays[1].exercises[0].notes, "Control the descent.");
  assert.equal(swappedGenerated.program.programDays[1].exercises[0].notesByCoach, false);
});

test("unknown catalog ids are refused and a new day gets a new id", () => {
  const program = sampleProgram();
  const refused = applyWorkoutAdjust({
    program,
    instruction: "Swap to a made-up lift",
    exerciseMap: catalog,
    intake: {},
    operations: [{ op: "swap_exercise", dayId: "d2", prescriptionId: "e2", exerciseId: "nope" }],
    modelStatus: "ok",
  });
  assert.equal(refused.ok, false);
  assert.equal(refused.status, "refused");

  const added = applyWorkoutAdjust({
    program,
    instruction: "Add a fifth day for upper body",
    exerciseMap: catalog,
    intake: {},
    operations: [{
      op: "add_day",
      afterDayId: "d3",
      title: "Day 5 — Upper Body",
      exercises: [{ exerciseId: "bp", sets: "3", reps: "10", rest: "90s" }],
    }],
    modelStatus: "ok",
  });
  assert.equal(added.ok, true);
  assert.equal(added.program.programDays.length, 4);
  assert.equal(added.program.programDays[3].title, "Day 5 — Upper Body");
  assert.notEqual(added.program.programDays[3].id, "d1");
  assert.equal(added.program.programDays[0].id, "d1");
  assert.equal(added.review.changed.some((row) => row.badge === "New day"), true);
});

test("injury conflicts are refused rather than applied", () => {
  const result = applyWorkoutAdjust({
    program: sampleProgram(),
    instruction: "Add box jumps to day 2",
    exerciseMap: catalog,
    intake: { personalTraining: { answers: { currentInjuries: "Left knee pain" } } },
    operations: [{ op: "add_exercise", dayId: "d2", exerciseId: "bj", sets: "3", reps: "8" }],
    modelStatus: "ok",
  });
  assert.equal(result.ok, false);
  assert.match(result.refusals.join(" "), /injury/i);
});

test("rest longer than 2 minutes is capped unless the owner asked", () => {
  assert.equal(clampRestField("3m"), "2m");
  const capped = applyWorkoutAdjust({
    program: sampleProgram(),
    instruction: "Give the squat more rest",
    exerciseMap: catalog,
    intake: {},
    operations: [{ op: "update_exercise", dayId: "d2", prescriptionId: "e3", rest: "3m" }],
    modelStatus: "ok",
  });
  assert.equal(capped.program.programDays[1].exercises[1].rest, "2m");
});

test("unclear requests change nothing", () => {
  const program = sampleProgram();
  const result = applyWorkoutAdjust({
    program,
    instruction: "Make it better",
    exerciseMap: catalog,
    intake: {},
    operations: [],
    modelStatus: "unclear",
    clarification: "Which day should change?",
  });
  assert.equal(result.ok, false);
  assert.equal(result.status, "unclear");
  assert.equal(workoutFingerprint(result.program), workoutFingerprint(program));
});

test("supersets join neighboring prescriptions and keep their ids", () => {
  const result = applyWorkoutAdjust({
    program: sampleProgram(),
    instruction: "Superset lunges and squats",
    exerciseMap: catalog,
    intake: {},
    operations: [{ op: "set_superset", dayId: "d2", prescriptionIds: ["e2", "e3"] }],
    modelStatus: "ok",
  });
  assert.equal(result.ok, true);
  const [a, b] = result.program.programDays[1].exercises;
  assert.equal(a.id, "e2");
  assert.equal(b.id, "e3");
  assert.ok(a.supersetId);
  assert.equal(a.supersetId, b.supersetId);
});
