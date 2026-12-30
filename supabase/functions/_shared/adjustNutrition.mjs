// Apply structured nutrition-adjust operations to a live plan.
//
// Targets, meal budgets, meals, and ingredients all live on the existing
// nutrition data model. Untouched meals stay identical, meal ids stay put,
// and allergies / calorie floors are enforced in code.

import {
  calorieFloorError,
  MAX_SAFE_PROTEIN_G,
  MIN_SAFE_PROTEIN_G,
  normalizeMacroPercents,
  proteinGrams,
  sanitizeDayTarget,
  sanitizeNumericField,
  sanitizeWaterLiters,
} from "./nutritionSanitize.mjs";

const CATEGORIES = ["breakfast", "lunch", "dinner", "snacks", "smoothies"];
const DAY_TYPES = ["training", "rest"];

export function cloneJson(value) {
  return JSON.parse(JSON.stringify(value ?? null));
}

export function nutritionFingerprint(plan) {
  return JSON.stringify({
    targets: plan?.targets ?? { training: plan?.trainingTargets, rest: plan?.restTargets },
    mealBudgets: plan?.mealBudgets ?? {},
    breakfast: mealPrint(plan?.breakfast),
    lunch: mealPrint(plan?.lunch),
    dinner: mealPrint(plan?.dinner),
    snacks: mealPrint(plan?.snacks),
    smoothies: mealPrint(plan?.smoothies),
    guidelines: plan?.guidelines ?? "",
  });
}

function mealPrint(list) {
  return (list || []).map((meal) => ({
    id: meal?.id ?? "",
    name: meal?.name ?? "",
    calories: meal?.calories ?? 0,
    protein: meal?.protein ?? 0,
    ingredients: (meal?.ingredients || []).map((ing) => ({ item: ing?.item ?? "", qty: ing?.qty ?? null, unit: ing?.unit ?? "" })),
  }));
}

function asList(value) {
  if (Array.isArray(value)) return value.map((item) => String(item));
  if (value == null || value === "") return [];
  return [String(value)];
}

function intakeAnswers(intake) {
  return intake?.nutritional?.answers || intake?.answers || {};
}

const ALLERGY_ALIASES = {
  dairy: ["dairy", "milk", "cheese", "yogurt", "yoghurt", "butter", "cream", "whey", "casein", "lactose"],
  milk: ["milk", "dairy", "cheese", "yogurt", "butter", "cream", "whey"],
  egg: ["egg", "eggs", "mayonnaise"],
  eggs: ["egg", "eggs"],
  peanut: ["peanut", "peanuts"],
  peanuts: ["peanut", "peanuts"],
  "tree nut": ["almond", "walnut", "cashew", "pecan", "pistachio", "hazelnut", "tree nut"],
  nuts: ["almond", "walnut", "cashew", "pecan", "pistachio", "hazelnut", "peanut", "nut"],
  soy: ["soy", "tofu", "edamame", "tempeh", "miso"],
  gluten: ["gluten", "wheat", "barley", "rye", "bread", "pasta"],
  wheat: ["wheat", "gluten", "bread", "pasta"],
  fish: ["fish", "salmon", "cod", "tuna", "tilapia"],
  shellfish: ["shellfish", "shrimp", "prawn", "crab", "lobster", "clam", "mussel"],
  sesame: ["sesame", "tahini"],
};

function restrictionTokens(intake) {
  const answers = intakeAnswers(intake);
  const raw = [
    ...asList(answers.allergies),
    ...asList(answers.intolerances),
    answers.dietaryStyle,
    answers.dietaryStyleOther,
  ].join(" ").toLowerCase();
  const tokens = new Set();
  for (const [key, aliases] of Object.entries(ALLERGY_ALIASES)) {
    if (raw.includes(key) || aliases.some((alias) => raw.includes(alias))) {
      aliases.forEach((alias) => tokens.add(alias));
      tokens.add(key);
    }
  }
  for (const word of raw.split(/[^a-z]+/).filter((part) => part.length > 2)) tokens.add(word);
  const style = String(answers.dietaryStyle || "").toLowerCase();
  return { tokens: [...tokens], style, raw };
}

const MEAT = ["chicken", "beef", "pork", "turkey", "lamb", "steak", "bacon", "ham", "meat"];
const FISH = ["fish", "salmon", "cod", "tuna", "shrimp", "shellfish"];
const ANIMAL = [...MEAT, ...FISH, "egg", "eggs", "dairy", "milk", "cheese", "yogurt", "honey", "whey"];

function foodConflict(text, restrictions) {
  const lower = String(text || "").toLowerCase();
  for (const token of restrictions.tokens) {
    if (token && lower.includes(token)) {
      return `That change includes "${token}", which conflicts with this client's allergies or restrictions.`;
    }
  }
  if (restrictions.style.includes("vegan") && ANIMAL.some((word) => lower.includes(word))) {
    return "That change includes an animal food, and this client's intake is vegan.";
  }
  if (restrictions.style.includes("vegetarian") && [...MEAT, ...FISH].some((word) => lower.includes(word))) {
    return "That change includes meat or fish, and this client's intake is vegetarian.";
  }
  return null;
}

function mealConflict(meal, restrictions) {
  const bits = [meal?.name, meal?.notes, meal?.instructions, ...(meal?.ingredients || []).map((ing) => ing.item)];
  for (const bit of bits) {
    const hit = foodConflict(bit, restrictions);
    if (hit) return hit;
  }
  return null;
}

function planCategories(plan) {
  const next = cloneJson(plan || {});
  for (const cat of CATEGORIES) {
    if (!Array.isArray(next[cat])) next[cat] = [];
  }
  if (!next.targets) {
    next.targets = {
      training: next.trainingTargets || {},
      rest: next.restTargets || {},
    };
  }
  if (!next.mealBudgets) next.mealBudgets = { training: {}, rest: {} };
  return next;
}

function findMeal(plan, category, mealId) {
  return (plan[category] || []).find((meal) => String(meal.id) === String(mealId)) || null;
}

function macrosFromIngredients(ingredients) {
  let calories = 0;
  let protein = 0;
  let carbs = 0;
  let fats = 0;
  for (const ing of ingredients || []) {
    const qty = Number(ing.qty) || 0;
    const macros = ing.macros || {};
    calories += (Number(macros.cals) || 0) * qty;
    protein += (Number(macros.p) || 0) * qty;
    carbs += (Number(macros.c) || 0) * qty;
    fats += (Number(macros.f) || 0) * qty;
  }
  return {
    calories: Math.round(calories),
    protein: Math.round(protein * 10) / 10,
    carbs: Math.round(carbs * 10) / 10,
    fats: Math.round(fats * 10) / 10,
  };
}

function sanitizeIngredient(raw, fallback) {
  const item = typeof raw?.item === "string" && raw.item.trim() ? raw.item.trim() : fallback?.item;
  if (!item) return null;
  return {
    item,
    qty: raw?.qty == null || raw.qty === "" ? (fallback?.qty ?? null) : Number(raw.qty),
    unit: raw?.unit ?? fallback?.unit ?? "",
    category: raw?.category ?? fallback?.category ?? "pantry",
    macros: raw?.macros || fallback?.macros || null,
  };
}

function sanitizeMeal(raw, { keepId, catalogMeal } = {}) {
  const source = catalogMeal || raw || {};
  const ingredients = (raw?.ingredients || source.ingredients || [])
    .map((ing, index) => sanitizeIngredient(ing, source.ingredients?.[index]))
    .filter(Boolean);
  const computed = ingredients.some((ing) => ing.macros) ? macrosFromIngredients(ingredients) : null;
  return {
    id: keepId || uid(),
    name: (typeof raw?.name === "string" && raw.name.trim()) || source.name || "Meal",
    time: raw?.time ?? source.time ?? "",
    calories: computed?.calories ?? (Number(raw?.calories ?? source.calories) || 0),
    protein: computed?.protein ?? (Number(raw?.protein ?? source.protein) || 0),
    carbs: computed?.carbs ?? (Number(raw?.carbs ?? source.carbs) || 0),
    fats: computed?.fats ?? (Number(raw?.fats ?? source.fats) || 0),
    ingredients,
    instructions: raw?.instructions ?? source.instructions ?? "",
    notes: raw?.notes ?? source.notes ?? "",
    isCustom: catalogMeal ? false : true,
    targetCalories: raw?.targetCalories ?? source.targetCalories ?? null,
    scale: null,
    scaledIngredients: null,
    scaledMacros: null,
    overrides: {},
  };
}

function uid() {
  return Math.random().toString(36).slice(2, 10);
}

function catalogLookup(catalog, mealId, name) {
  const list = Array.isArray(catalog) ? catalog : [];
  if (mealId) {
    const byId = list.find((meal) => String(meal.id) === String(mealId));
    if (byId) return byId;
  }
  if (name) {
    const wanted = String(name).trim().toLowerCase();
    return list.find((meal) => String(meal.name || "").trim().toLowerCase() === wanted) || null;
  }
  return null;
}

function gramTargets(day) {
  const calories = Number(day?.calories) || 0;
  return {
    proteinG: proteinGrams(calories, day?.protein),
    carbsG: Math.round((calories * (Number(day?.carbs) || 0)) / 100 / 4),
    fatsG: Math.round((calories * (Number(day?.fats) || 0)) / 100 / 9),
  };
}

/**
 * Apply model operations to the current nutrition plan.
 * Returns a preview snapshot. Nothing is written.
 */
export function applyNutritionAdjust({
  plan,
  operations,
  intake,
  catalog = [],
  instruction = "",
  modelStatus,
  clarification,
  modelWarnings = [],
  modelRefusals = [],
}) {
  const warnings = [...(modelWarnings || [])].filter(Boolean);
  const refusals = [...(modelRefusals || [])].filter(Boolean);
  const before = planCategories(plan);
  const restrictions = restrictionTokens(intake);

  if (modelStatus === "unclear" || ((!Array.isArray(operations) || operations.length === 0) && modelStatus !== "refused")) {
    return {
      ok: false,
      status: modelStatus === "refused" ? "refused" : "unclear",
      clarification: clarification || "Say which macros, meals, or ingredients you want changed.",
      warnings,
      refusals,
      plan: before,
      review: emptyReview(before),
    };
  }
  if (modelStatus === "refused" && (!operations || operations.length === 0)) {
    return {
      ok: false,
      status: "refused",
      clarification: clarification || "That change isn't safe to make from the current plan and intake.",
      warnings,
      refusals,
      plan: before,
      review: emptyReview(before),
    };
  }

  let next = cloneJson(before);
  let applied = 0;
  for (const raw of operations || []) {
    const op = raw && typeof raw === "object" ? raw : null;
    if (!op || typeof op.op !== "string") {
      warnings.push("One proposed change was incomplete and was skipped.");
      continue;
    }
    const result = applyOne(next, op, { restrictions, catalog });
    if (result.refusal) {
      refusals.push(result.refusal);
      continue;
    }
    if (result.warning) warnings.push(result.warning);
    if (result.plan) {
      next = result.plan;
      applied += 1;
    }
  }

  const training = sanitizeDayTarget({ ...next.targets.training, mealBudgets: next.mealBudgets.training });
  const rest = sanitizeDayTarget({ ...next.targets.rest, mealBudgets: next.mealBudgets.rest });
  next.targets = {
    training: { calories: training.calories, protein: training.protein, carbs: training.carbs, fats: training.fats, water: training.water || sanitizeWaterLiters(next.targets.training?.water) },
    rest: { calories: rest.calories, protein: rest.protein, carbs: rest.carbs, fats: rest.fats, water: rest.water || sanitizeWaterLiters(next.targets.rest?.water) },
  };
  next.mealBudgets = { training: training.mealBudgets, rest: rest.mealBudgets };
  next.trainingTargets = next.targets.training;
  next.restTargets = next.targets.rest;

  const floor = calorieFloorError(next.targets.training.calories, next.targets.rest.calories);
  if (floor && applied > 0 && targetChanged(before, next)) {
    return {
      ok: false,
      status: "refused",
      clarification: floor,
      warnings,
      refusals: [...refusals, floor],
      plan: before,
      review: emptyReview(before),
    };
  }

  for (const day of DAY_TYPES) {
    const grams = gramTargets(next.targets[day]);
    if (grams.proteinG && (grams.proteinG < MIN_SAFE_PROTEIN_G || grams.proteinG > MAX_SAFE_PROTEIN_G)) {
      warnings.push(`${day === "training" ? "Training" : "Rest"} day protein works out to ${grams.proteinG} g. Check that this is intended.`);
    }
    const pct = normalizeMacroPercents(
      Number(next.targets[day].protein) || 0,
      Number(next.targets[day].carbs) || 0,
      Number(next.targets[day].fats) || 0,
    );
    if (pct.protein + pct.carbs + pct.fats !== 100) {
      warnings.push("Macro percents were adjusted so they still add up to 100.");
    }
  }

  if (applied === 0) {
    return {
      ok: false,
      status: refusals.length ? "refused" : "unclear",
      clarification: clarification || refusals[0] || "Nothing in that request could be applied. Try naming the meal or the macro.",
      warnings: unique(warnings),
      refusals: unique(refusals),
      plan: before,
      review: emptyReview(before),
    };
  }

  return {
    ok: true,
    status: refusals.length || modelStatus === "partial" ? "partial" : "ok",
    clarification: clarification || null,
    warnings: unique(warnings),
    refusals: unique(refusals),
    plan: next,
    review: buildNutritionReview(before, next),
    fingerprint: nutritionFingerprint(before),
  };
}

function targetChanged(before, after) {
  return JSON.stringify(before.targets) !== JSON.stringify(after.targets);
}

function applyOne(plan, op, ctx) {
  switch (op.op) {
    case "update_targets":
      return updateTargets(plan, op);
    case "update_meal_budgets":
      return updateBudgets(plan, op);
    case "update_guidelines":
      return { plan: { ...plan, guidelines: typeof op.text === "string" ? op.text : plan.guidelines } };
    case "replace_meal":
    case "update_meal":
      return replaceMeal(plan, op, ctx);
    case "add_meal":
      return addMeal(plan, op, ctx);
    case "remove_meal":
      return removeMeal(plan, op);
    case "update_ingredient":
      return updateIngredient(plan, op, ctx);
    case "add_ingredient":
      return addIngredient(plan, op, ctx);
    case "remove_ingredient":
      return removeIngredient(plan, op);
    default:
      return { warning: `Unknown change "${op.op}" was skipped.` };
  }
}

function updateTargets(plan, op) {
  const day = DAY_TYPES.includes(op.day) ? op.day : null;
  if (!day) return { warning: "A target change did not name training or rest day." };
  const current = { ...(plan.targets[day] || {}) };
  if (op.calories != null) current.calories = sanitizeNumericField(op.calories);
  if (op.protein != null) current.protein = sanitizeNumericField(op.protein);
  if (op.carbs != null) current.carbs = sanitizeNumericField(op.carbs);
  if (op.fats != null) current.fats = sanitizeNumericField(op.fats);
  if (op.proteinGrams != null && current.calories) {
    const grams = Number(sanitizeNumericField(op.proteinGrams));
    if (grams) {
      const protein = Math.max(1, Math.min(80, Math.round((grams * 4 * 100) / Number(current.calories))));
      const rest = 100 - protein;
      const oldRest = (Number(current.carbs) || 0) + (Number(current.fats) || 0);
      current.protein = String(protein);
      if (oldRest > 0) {
        current.carbs = String(Math.round(((Number(current.carbs) || 0) / oldRest) * rest));
        current.fats = String(rest - Number(current.carbs));
      } else {
        current.carbs = String(Math.round(rest / 2));
        current.fats = String(rest - Number(current.carbs));
      }
    }
  }
  if (op.water != null) current.water = sanitizeWaterLiters(op.water);
  const next = cloneJson(plan);
  next.targets[day] = current;
  return { plan: next };
}

function updateBudgets(plan, op) {
  const day = DAY_TYPES.includes(op.day) ? op.day : null;
  if (!day) return { warning: "A meal-budget change did not name training or rest day." };
  const next = cloneJson(plan);
  next.mealBudgets[day] = { ...(next.mealBudgets[day] || {}) };
  for (const key of ["breakfast", "lunch", "dinner", "snacks"]) {
    if (op[key] != null) next.mealBudgets[day][key] = sanitizeNumericField(op[key]);
  }
  return { plan: next };
}

function replaceMeal(plan, op, ctx) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  if (!category) return { warning: "A meal change did not name a meal category." };
  const current = findMeal(plan, category, op.mealId);
  if (!current) return { warning: "A meal in the request is no longer on this plan." };
  const catalogMeal = catalogLookup(ctx.catalog, op.catalogMealId, op.name);
  const meal = sanitizeMeal({ ...current, ...op, ingredients: op.ingredients || catalogMeal?.ingredients || current.ingredients }, { keepId: current.id, catalogMeal });
  const conflict = mealConflict(meal, ctx.restrictions);
  if (conflict) return { refusal: conflict };
  const next = cloneJson(plan);
  next[category] = next[category].map((item) => String(item.id) === String(current.id) ? { ...meal, id: current.id } : item);
  return { plan: next };
}

function addMeal(plan, op, ctx) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  if (!category) return { warning: "A new meal did not name a meal category." };
  const catalogMeal = catalogLookup(ctx.catalog, op.catalogMealId, op.name);
  const meal = sanitizeMeal(op.meal || op, { catalogMeal });
  const conflict = mealConflict(meal, ctx.restrictions);
  if (conflict) return { refusal: conflict };
  const next = cloneJson(plan);
  next[category] = [...next[category], meal];
  return { plan: next };
}

function removeMeal(plan, op) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  if (!category) return { warning: "A meal removal did not name a meal category." };
  if (!findMeal(plan, category, op.mealId)) return { warning: "A meal to remove is no longer on this plan." };
  const next = cloneJson(plan);
  next[category] = next[category].filter((meal) => String(meal.id) !== String(op.mealId));
  return { plan: next };
}

function updateIngredient(plan, op, ctx) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  const meal = category ? findMeal(plan, category, op.mealId) : null;
  if (!meal) return { warning: "An ingredient change named a meal that is no longer on this plan." };
  const index = Number.isInteger(op.index) ? op.index : meal.ingredients.findIndex((ing) => String(ing.item).toLowerCase() === String(op.item || "").toLowerCase());
  if (index < 0 || index >= meal.ingredients.length) return { warning: "An ingredient to change is no longer on that meal." };
  const nextIng = sanitizeIngredient({ ...meal.ingredients[index], ...op, item: op.newItem || op.item || meal.ingredients[index].item }, meal.ingredients[index]);
  const conflict = foodConflict(nextIng.item, ctx.restrictions);
  if (conflict) return { refusal: conflict };
  const ingredients = meal.ingredients.map((ing, i) => i === index ? nextIng : ing);
  const macros = ingredients.some((ing) => ing.macros) ? macrosFromIngredients(ingredients) : {};
  const next = cloneJson(plan);
  next[category] = next[category].map((item) => String(item.id) === String(meal.id) ? { ...item, ingredients, ...macros, scaledIngredients: null, scaledMacros: null, overrides: {} } : item);
  return { plan: next };
}

function addIngredient(plan, op, ctx) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  const meal = category ? findMeal(plan, category, op.mealId) : null;
  if (!meal) return { warning: "An ingredient add named a meal that is no longer on this plan." };
  const nextIng = sanitizeIngredient(op, null);
  if (!nextIng) return { warning: "An ingredient add was missing a name." };
  const conflict = foodConflict(nextIng.item, ctx.restrictions);
  if (conflict) return { refusal: conflict };
  const ingredients = [...meal.ingredients, nextIng];
  const macros = ingredients.some((ing) => ing.macros) ? macrosFromIngredients(ingredients) : {};
  const next = cloneJson(plan);
  next[category] = next[category].map((item) => String(item.id) === String(meal.id) ? { ...item, ingredients, ...macros } : item);
  return { plan: next };
}

function removeIngredient(plan, op) {
  const category = CATEGORIES.includes(op.category) ? op.category : null;
  const meal = category ? findMeal(plan, category, op.mealId) : null;
  if (!meal) return { warning: "An ingredient removal named a meal that is no longer on this plan." };
  const index = Number.isInteger(op.index) ? op.index : meal.ingredients.findIndex((ing) => String(ing.item).toLowerCase() === String(op.item || "").toLowerCase());
  if (index < 0) return { warning: "An ingredient to remove is no longer on that meal." };
  const ingredients = meal.ingredients.filter((_, i) => i !== index);
  const macros = ingredients.some((ing) => ing.macros) ? macrosFromIngredients(ingredients) : {};
  const next = cloneJson(plan);
  next[category] = next[category].map((item) => String(item.id) === String(meal.id) ? { ...item, ingredients, ...macros } : item);
  return { plan: next };
}

function emptyReview(plan) {
  return { changed: [], unchanged: unchangedLabels(plan, plan) };
}

export function buildNutritionReview(before, after) {
  const changed = [];
  const unchanged = [];
  for (const day of DAY_TYPES) {
    const label = day === "training" ? "Training Day Targets" : "Rest Day Targets";
    if (JSON.stringify(before.targets?.[day] || {}) === JSON.stringify(after.targets?.[day] || {})
      && JSON.stringify(before.mealBudgets?.[day] || {}) === JSON.stringify(after.mealBudgets?.[day] || {})) {
      unchanged.push(label);
    } else {
      changed.push({
        title: label,
        badge: "Edited",
        before: summarizeTargets(before.targets?.[day], before.mealBudgets?.[day]),
        after: summarizeTargets(after.targets?.[day], after.mealBudgets?.[day]),
      });
    }
  }
  for (const cat of CATEGORIES) {
    const beforeMeals = before[cat] || [];
    const afterMeals = after[cat] || [];
    const beforeById = new Map(beforeMeals.map((meal) => [String(meal.id), meal]));
    const afterById = new Map(afterMeals.map((meal) => [String(meal.id), meal]));
    let catChanged = false;
    for (const meal of afterMeals) {
      const prev = beforeById.get(String(meal.id));
      if (!prev) {
        catChanged = true;
        changed.push({
          title: titleCase(cat),
          badge: "New meal",
          before: ["Not in plan"],
          after: summarizeMeal(meal),
        });
        continue;
      }
      if (JSON.stringify(summarizeMeal(prev)) !== JSON.stringify(summarizeMeal(meal))) {
        catChanged = true;
        changed.push({
          title: titleCase(cat),
          badge: mealBadge(prev, meal),
          before: summarizeMeal(prev),
          after: summarizeMeal(meal),
        });
      }
    }
    for (const meal of beforeMeals) {
      if (!afterById.has(String(meal.id))) {
        catChanged = true;
        changed.push({
          title: titleCase(cat),
          badge: "Removed",
          before: summarizeMeal(meal),
          after: ["Removed"],
        });
      }
    }
    if (!catChanged) unchanged.push(titleCase(cat));
  }
  if ((before.guidelines || "") === (after.guidelines || "")) unchanged.push("Guidelines");
  else {
    changed.push({
      title: "Guidelines",
      badge: "Edited",
      before: [before.guidelines || "None"],
      after: [after.guidelines || "None"],
    });
  }
  return { changed, unchanged };
}

function mealBadge(before, after) {
  const beforeItems = (before.ingredients || []).map((ing) => ing.item).join(" ").toLowerCase();
  const afterItems = (after.ingredients || []).map((ing) => ing.item).join(" ").toLowerCase();
  if (beforeItems.includes("yogurt") || beforeItems.includes("cheese") || beforeItems.includes("milk") || beforeItems.includes("dairy")) {
    if (!(afterItems.includes("yogurt") || afterItems.includes("cheese") || afterItems.includes("milk") || afterItems.includes("dairy"))) {
      return "Dairy removed";
    }
  }
  return "Edited";
}

function summarizeTargets(day, budgets) {
  if (!day) return ["Not set"];
  const lines = [
    `Protein ${day.protein ?? "—"}%`,
    `Carbs ${day.carbs ?? "—"}%`,
    `Fat ${day.fats ?? "—"}%`,
    `${day.calories ?? "—"} kcal, ${day.water ?? "—"} L water`,
  ];
  if (budgets && Object.keys(budgets).length) {
    lines.push(`Budget ${budgets.breakfast ?? "—"}/${budgets.lunch ?? "—"}/${budgets.dinner ?? "—"}/${budgets.snacks ?? "—"}`);
  }
  return lines;
}

function summarizeMeal(meal) {
  return [
    meal.name,
    `${meal.calories ?? 0} kcal · ${meal.protein ?? 0} g protein`,
    ...(meal.ingredients || []).slice(0, 6).map((ing) => `${ing.qty ?? ""} ${ing.unit ?? ""} ${ing.item}`.trim()),
  ];
}

function unchangedLabels(plan) {
  return ["Training Day Targets", "Rest Day Targets", ...CATEGORIES.map(titleCase)];
}

function titleCase(value) {
  return String(value || "").replace(/^\w/, (c) => c.toUpperCase());
}

function unique(list) {
  return [...new Set(list.filter(Boolean))];
}

export const NUTRITION_ADJUST_SCHEMA = {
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
              "update_targets",
              "update_meal_budgets",
              "update_guidelines",
              "update_meal",
              "replace_meal",
              "add_meal",
              "remove_meal",
              "update_ingredient",
              "add_ingredient",
              "remove_ingredient",
            ],
          },
          day: { type: "string" },
          calories: { type: "string" },
          protein: { type: "string" },
          carbs: { type: "string" },
          fats: { type: "string" },
          proteinGrams: { type: "string" },
          water: { type: "string" },
          breakfast: { type: "string" },
          lunch: { type: "string" },
          dinner: { type: "string" },
          snacks: { type: "string" },
          text: { type: "string" },
          category: { type: "string" },
          mealId: { type: "string" },
          catalogMealId: { type: "string" },
          name: { type: "string" },
          notes: { type: "string" },
          instructions: { type: "string" },
          ingredients: { type: "array", items: { type: "object" } },
          meal: { type: "object" },
          index: { type: "integer" },
          item: { type: "string" },
          newItem: { type: "string" },
          qty: { type: "number" },
          unit: { type: "string" },
        },
        required: ["op"],
        additionalProperties: false,
      },
    },
  },
  required: ["status", "operations"],
  additionalProperties: false,
};

export function nutritionAdjustSystemPrompt() {
  return [
    "You adjust an existing nutrition plan. You do not write a first draft from scratch.",
    "Return only structured operations. Change only what the owner asked to change.",
    "Keep every existing meal id. Meals and ingredients use the plan's current meal model.",
    "Calories and macros must stay consistent. Protein, carbs, and fats are percents that sum to 100.",
    "Respect allergies, intolerances, and dietary style. Never add a restricted food.",
    "If the owner asks for a protein gram target, convert it against the day's calories.",
    "If the request is unclear, set status to unclear and ask a short question. Do not guess.",
    "If part of the request is unsafe, refuse that part, apply the rest, and set status to partial.",
    "Safety limits such as the calorie floor are never silently overridden.",
  ].join(" ");
}
