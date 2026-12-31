// Shared nutrition target sanitizers.
// generate-ai-nutrition-program and adjust-ai-nutrition-program both use
// these so calorie floors, water liters, and macro percents stay one rule.

export const MIN_SAFE_CALORIES = 1200;
export const MAX_SAFE_CALORIES = 5000;
export const MIN_SAFE_PROTEIN_G = 40;
export const MAX_SAFE_PROTEIN_G = 350;

export function sanitizeNumericField(value) {
  if (value == null) return "";
  const match = String(value).match(/\d+/);
  return match ? match[0] : "";
}

export function formatLiters(liters) {
  if (!Number.isFinite(liters) || liters < 0) return "";
  const scaled = liters * 10;
  const base = Math.floor(scaled);
  const frac = scaled - base;
  const tenths = frac > 0.5 - 1e-9 ? base + 1 : base;
  const whole = Math.floor(tenths / 10);
  const tenth = tenths % 10;
  return tenth === 0 ? String(whole) : `${whole}.${tenth}`;
}

/** Liters, kept to one decimal. A unit that slipped through is converted. */
export function sanitizeWaterLiters(value) {
  if (value == null) return "";
  const text = String(value).trim();
  if (!text) return "";
  const match = text.match(/^(\d+\.?\d*|\.\d+)\s*([a-zA-Z. ]*)$/);
  if (!match) return "";
  const amount = Number(match[1]);
  if (!Number.isFinite(amount) || amount < 0) return "";
  const unit = match[2].toLowerCase().replace(/\./g, "").replace(/\s+/g, " ").trim();
  let liters = amount;
  switch (unit) {
    case "":
    case "l":
    case "liter":
    case "liters":
    case "litre":
    case "litres":
      liters = amount;
      break;
    case "oz":
    case "ounce":
    case "ounces":
    case "fl oz":
    case "floz":
    case "fl ounce":
    case "fl ounces":
    case "fluid oz":
    case "fluid ounce":
    case "fluid ounces":
      liters = amount / 33.814;
      break;
    case "ml":
    case "milliliter":
    case "milliliters":
    case "millilitre":
    case "millilitres":
      liters = amount / 1000;
      break;
    case "gal":
    case "gallon":
    case "gallons":
      liters = amount * 3.785;
      break;
    case "cup":
    case "cups":
      liters = amount * 0.2366;
      break;
    default:
      return "";
  }
  return formatLiters(liters);
}

export function normalizeMacroPercents(p, c, f) {
  const sum = p + c + f;
  if (!sum) return { protein: 34, carbs: 33, fats: 33 };
  const protein = Math.round((p / sum) * 100);
  const carbs = Math.round((c / sum) * 100);
  let fats = 100 - protein - carbs;
  if (fats < 0) fats = 0;
  return { protein, carbs, fats };
}

export function normalizeMealBudgets(calories, b, l, d, s) {
  const keys = ["breakfast", "lunch", "dinner", "snacks"];
  const raw = { breakfast: b, lunch: l, dinner: d, snacks: s };
  const sum = b + l + d + s;
  const out = {};
  if (!calories) return { breakfast: "0", lunch: "0", dinner: "0", snacks: "0" };
  let used = 0;
  keys.forEach((k, i) => {
    const v = i === keys.length - 1
      ? calories - used
      : Math.round(sum ? (raw[k] / sum) * calories : calories * [0.25, 0.3, 0.3, 0.15][i]);
    out[k] = String(v);
    used += v;
  });
  return out;
}

export function sanitizeDayTarget(t) {
  const { protein, carbs, fats } = normalizeMacroPercents(
    Number(sanitizeNumericField(t?.protein)) || 0,
    Number(sanitizeNumericField(t?.carbs)) || 0,
    Number(sanitizeNumericField(t?.fats)) || 0,
  );
  const calories = sanitizeNumericField(t?.calories);
  return {
    calories,
    protein: String(protein),
    carbs: String(carbs),
    fats: String(fats),
    water: sanitizeWaterLiters(t?.water),
    mealBudgets: normalizeMealBudgets(
      Number(calories) || 0,
      Number(sanitizeNumericField(t?.mealBudgets?.breakfast)) || 0,
      Number(sanitizeNumericField(t?.mealBudgets?.lunch)) || 0,
      Number(sanitizeNumericField(t?.mealBudgets?.dinner)) || 0,
      Number(sanitizeNumericField(t?.mealBudgets?.snacks)) || 0,
    ),
  };
}

export function proteinGrams(calories, proteinPercent) {
  const kcal = Number(calories) || 0;
  const pct = Number(proteinPercent) || 0;
  return Math.round((kcal * pct) / 100 / 4);
}

export function calorieFloorError(trainingCalories, restCalories) {
  if (Number(trainingCalories) < MIN_SAFE_CALORIES || Number(restCalories) < MIN_SAFE_CALORIES) {
    return `A calorie target below the ${MIN_SAFE_CALORIES} kcal safety floor is not allowed.`;
  }
  if (Number(trainingCalories) > MAX_SAFE_CALORIES || Number(restCalories) > MAX_SAFE_CALORIES) {
    return `A calorie target above ${MAX_SAFE_CALORIES} kcal is not allowed.`;
  }
  return null;
}
