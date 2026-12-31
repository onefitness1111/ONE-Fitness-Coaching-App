import { test } from "node:test";
import assert from "node:assert/strict";
import { clampRestField, sanitizeDurationField, sanitizeNumericField } from "./workoutSanitize.mjs";
import { sanitizeWaterLiters, normalizeMacroPercents } from "./nutritionSanitize.mjs";

test("shared workout sanitizers match the generation rules", () => {
  assert.equal(sanitizeNumericField("8-10"), "8");
  assert.equal(sanitizeDurationField("45 sec"), "45s");
  assert.equal(clampRestField("3m"), "2m");
  assert.equal(clampRestField("90s"), "90s");
});

test("shared nutrition sanitizers keep liters and macro percents", () => {
  assert.equal(sanitizeWaterLiters("100 oz") !== "", true);
  const macros = normalizeMacroPercents(30, 40, 30);
  assert.equal(macros.protein + macros.carbs + macros.fats, 100);
});
