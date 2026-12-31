import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { applyNutritionAdjust, nutritionFingerprint } from "./adjustNutrition.mjs";

function samplePlan() {
  return {
    targets: {
      training: { calories: "2000", protein: "30", carbs: "43", fats: "27", water: "3" },
      rest: { calories: "1800", protein: "30", carbs: "40", fats: "30", water: "3" },
    },
    mealBudgets: {
      training: { breakfast: "500", lunch: "600", dinner: "600", snacks: "300" },
      rest: { breakfast: "450", lunch: "540", dinner: "540", snacks: "270" },
    },
    breakfast: [{
      id: "m1",
      name: "Greek yogurt and berries",
      calories: 437,
      protein: 30,
      carbs: 66,
      fats: 8,
      ingredients: [
        { item: "Plain Greek yogurt", qty: 1, unit: "cup", category: "dairy", macros: { cals: 130, p: 23, c: 9, f: 1 } },
        { item: "Mixed berries", qty: 0.5, unit: "cup", category: "fruits", macros: { cals: 70, p: 1, c: 17, f: 0.5 } },
      ],
    }],
    lunch: [{
      id: "m2",
      name: "Chicken rice bowl",
      calories: 520,
      protein: 40,
      carbs: 50,
      fats: 12,
      ingredients: [
        { item: "Chicken breast", qty: 6, unit: "oz", category: "proteins", macros: { cals: 47, p: 8.8, c: 0, f: 1 } },
        { item: "Cooked rice", qty: 1, unit: "cup", category: "grains", macros: { cals: 215, p: 5, c: 45, f: 1.8 } },
      ],
    }],
    dinner: [{ id: "m3", name: "Salmon and vegetables", calories: 486, protein: 38, carbs: 11, fats: 35, ingredients: [{ item: "Salmon fillet", qty: 6, unit: "oz" }] }],
    snacks: [{ id: "m4", name: "Apple and almonds", calories: 259, protein: 10, carbs: 31, fats: 14, ingredients: [{ item: "Apple", qty: 1, unit: "medium" }] }],
    smoothies: [],
    guidelines: "Keep dairy at breakfast.",
  };
}

const dairyIntake = { nutritional: { answers: { allergies: ["Dairy"], dietaryStyle: "No Restrictions" } } };

test("owner check stays on the adjust nutrition function", () => {
  const src = readFileSync(new URL("../adjust-ai-nutrition-program/index.ts", import.meta.url), "utf8");
  assert.match(src, /callerProfile\?\.role !== "owner"/);
  assert.match(src, /Only the owner can adjust a program/);
  assert.doesNotMatch(src, /saveProgramDraft|save_program_draft/);
});

test("protein grams and a breakfast swap leave dinner and rest targets unchanged", () => {
  const plan = samplePlan();
  const result = applyNutritionAdjust({
    plan,
    instruction: "Raise protein to 180 g and remove dairy from breakfast",
    intake: { nutritional: { answers: { allergies: [], dietaryStyle: "No Restrictions" } } },
    operations: [
      { op: "update_targets", day: "training", proteinGrams: "180" },
      {
        op: "replace_meal",
        category: "breakfast",
        mealId: "m1",
        name: "Tofu scramble",
        ingredients: [
          { item: "Firm tofu, crumbled", qty: 6, unit: "oz", macros: { cals: 20, p: 2.3, c: 0.5, f: 1.2 } },
          { item: "Spinach", qty: 1, unit: "cup", macros: { cals: 7, p: 0.9, c: 1.1, f: 0.1 } },
        ],
      },
    ],
    modelStatus: "ok",
  });
  assert.equal(result.ok, true);
  assert.equal(result.plan.breakfast[0].id, "m1");
  assert.equal(result.plan.breakfast[0].name, "Tofu scramble");
  assert.equal(result.plan.dinner[0].id, "m3");
  assert.deepEqual(result.plan.dinner[0], plan.dinner[0]);
  assert.deepEqual(result.plan.targets.rest, plan.targets.rest);
  assert.equal(result.plan.targets.training.calories, "2000");
  const proteinPct = Number(result.plan.targets.training.protein);
  assert.ok(proteinPct >= 35 && proteinPct <= 37, `protein percent ${proteinPct}`);
  assert.equal(Number(result.plan.targets.training.protein) + Number(result.plan.targets.training.carbs) + Number(result.plan.targets.training.fats), 100);
});

test("dairy is refused when the intake lists a dairy allergy", () => {
  const result = applyNutritionAdjust({
    plan: samplePlan(),
    instruction: "Add yogurt to the snack",
    intake: dairyIntake,
    operations: [{ op: "add_ingredient", category: "snacks", mealId: "m4", item: "Greek yogurt", qty: 1, unit: "cup" }],
    modelStatus: "ok",
  });
  assert.equal(result.ok, false);
  assert.match(result.refusals.join(" ") + (result.clarification || ""), /dairy|yogurt|allerg/i);
  assert.equal(result.plan.snacks[0].ingredients.length, 1);
});

test("calorie floor refuses an unsafe target and leaves the plan unchanged", () => {
  const plan = samplePlan();
  const result = applyNutritionAdjust({
    plan,
    instruction: "Drop training calories to 900",
    intake: { nutritional: { answers: {} } },
    operations: [{ op: "update_targets", day: "training", calories: "900" }],
    modelStatus: "ok",
  });
  assert.equal(result.ok, false);
  assert.equal(result.status, "refused");
  assert.equal(nutritionFingerprint(result.plan), nutritionFingerprint(plan));
});

test("unclear nutrition requests change nothing", () => {
  const plan = samplePlan();
  const result = applyNutritionAdjust({
    plan,
    instruction: "Fix breakfast",
    intake: {},
    operations: [],
    modelStatus: "unclear",
    clarification: "What should change about breakfast?",
  });
  assert.equal(result.ok, false);
  assert.equal(nutritionFingerprint(result.plan), nutritionFingerprint(plan));
});
