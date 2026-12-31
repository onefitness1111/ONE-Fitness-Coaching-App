// Shared workout prescription sanitizers.
// generate-ai-workout-program and adjust-ai-workout-program both use these
// so a first draft and a later adjustment cannot drift apart.

import { repsFromModel } from "../generate-ai-workout-program/goal_reps.mjs";

export function uid() {
  return Math.random().toString(36).slice(2, 10);
}

/** Keep only the first run of digits. "8-10" -> "8", "60s" -> "60". */
export function sanitizeNumericField(value) {
  if (value == null) return "";
  const match = String(value).match(/\d+/);
  return match ? match[0] : "";
}

/**
 * A range such as "15-30" must not quietly become 15. Keep one whole
 * number — the midpoint — and report that it was collapsed.
 */
export function sanitizeRepsField(value) {
  return repsFromModel(value);
}

/**
 * 'time' and 'rest' keep their unit letter so '30s' and '5m' stay
 * distinguishable. Defaults to seconds if the letter is missing.
 */
export function sanitizeDurationField(value) {
  if (value == null) return "";
  const match = String(value).match(/(\d+)\s*([smSM])/);
  if (match) return `${match[1]}${match[2].toLowerCase()}`;
  const numOnly = String(value).match(/\d+/);
  return numOnly ? `${numOnly[0]}s` : "";
}

/** Rest is capped at 2 minutes unless the caller asks to keep a longer rest. */
export function clampRestField(value, { allowLonger = false } = {}) {
  const sanitized = sanitizeDurationField(value);
  if (!sanitized) return sanitized;
  const match = sanitized.match(/^(\d+)([sm])$/);
  if (!match) return sanitized;
  const seconds = match[2] === "m" ? Number(match[1]) * 60 : Number(match[1]);
  if (!allowLonger && seconds > 120) return "2m";
  return sanitized;
}

export function restSeconds(value) {
  const sanitized = sanitizeDurationField(value);
  const match = sanitized.match(/^(\d+)([sm])$/);
  if (!match) return 0;
  return match[2] === "m" ? Number(match[1]) * 60 : Number(match[1]);
}

/**
 * Only consecutive exercises sharing the same non-empty supersetGroup
 * become a real superset. A lone exercise claiming a group of one is not.
 */
export function assignSupersets(exercises) {
  return exercises
    .map((ex, i) => {
      const group = ex._supersetGroup;
      if (!group) return ex;
      const prevMatches = i > 0 && exercises[i - 1]._supersetGroup === group;
      const nextMatches = i < exercises.length - 1 && exercises[i + 1]._supersetGroup === group;
      if (!prevMatches && !nextMatches) return ex;
      const supersetId = prevMatches ? exercises[i - 1]._supersetId : uid();
      exercises[i]._supersetId = supersetId;
      return { ...ex, supersetId };
    })
    .map(({ _supersetGroup, _supersetId, ...rest }) => rest);
}

export function catalogEntry(exerciseMap, exerciseId) {
  if (!exerciseId) return null;
  return exerciseMap.get(String(exerciseId)) || null;
}

/**
 * Build a new prescription from a catalog exercise. Weight stays empty:
 * loading is decided in session, in pounds, never by the model.
 */
export function prescriptionFromCatalog(ex, exerciseMap, { allowLongerRest = false } = {}) {
  const real = catalogEntry(exerciseMap, ex.exerciseId);
  if (!real) return null;
  const reps = sanitizeRepsField(ex.reps);
  return {
    id: uid(),
    exerciseId: String(ex.exerciseId),
    name: real.name,
    group: real.primaryMuscle || null,
    sets: sanitizeNumericField(ex.sets) || "3",
    reps: reps.reps,
    weight: "",
    time: sanitizeDurationField(ex.time),
    distance: sanitizeNumericField(ex.distance),
    rest: clampRestField(ex.rest, { allowLonger: allowLongerRest }),
    notes: typeof ex.notes === "string" ? ex.notes : "",
    rationale: typeof ex.rationale === "string" && ex.rationale.trim() ? ex.rationale.trim() : (typeof ex.notes === "string" ? ex.notes : ""),
    laterality: ex.laterality === "unilateral" || ex.laterality === "alternating" ? ex.laterality : "bilateral",
    supersetId: null,
    _supersetGroup: ex.supersetGroup || null,
    rounds: ex.rounds == null || ex.rounds === "" ? null : Number(sanitizeNumericField(ex.rounds)) || null,
    boxingDrill: ex.boxingDrill === true,
  };
}
