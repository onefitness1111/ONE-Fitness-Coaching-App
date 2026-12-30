// Preview an owner-requested adjustment to a nutrition plan, including
// meals and ingredients. Nothing is saved. Only the owner can call this.
// Not deployed until you deploy this function. If it is missing, the app
// fails gracefully and writes nothing.
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildAttachmentBlocks } from "../_shared/intakeAttachments.ts";
import { intakeForAi } from "../_shared/currentIntake.mjs";
import {
  applyNutritionAdjust,
  NUTRITION_ADJUST_SCHEMA,
  nutritionAdjustSystemPrompt,
} from "../_shared/adjustNutrition.mjs";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

const MODEL_TIMEOUT_MS = 110_000;

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  try {
    const body = await req.json();
    const clientId = typeof body.clientId === "string" ? body.clientId.trim() : "";
    const instruction = typeof body.instruction === "string" ? body.instruction.trim() : "";
    const plan = body.plan && typeof body.plan === "object" ? body.plan : null;
    const catalog = Array.isArray(body.mealCatalog) ? body.mealCatalog : [];
    if (!clientId) throw new Error("clientId is required");
    if (!instruction) {
      return json({ ok: false, status: "unclear", clarification: "Say what you want changed in this nutrition plan." });
    }
    if (!plan) throw new Error("The current nutrition plan is required.");

    const authedClient = createClient(
      Deno.env.get("SUPABASE_URL") ?? "",
      Deno.env.get("SUPABASE_ANON_KEY") ?? "",
      { global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } } },
    );
    const { data: { user }, error: userErr } = await authedClient.auth.getUser();
    if (userErr || !user) throw new Error("Not signed in.");

    const admin = createClient(Deno.env.get("SUPABASE_URL") ?? "", Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "");
    const { data: callerProfile } = await admin.from("profiles").select("role").eq("id", user.id).maybeSingle();
    if (callerProfile?.role !== "owner") {
      throw new Error("Only the owner can adjust a program.");
    }

    const { data: recordRow } = await admin.from("client_records").select("data").eq("profile_id", clientId).maybeSingle();
    const record = recordRow?.data || {};
    const intake = await intakeForAi(admin, clientId, record);

    const { data: customRows } = await admin.from("custom_meals").select("id, data");
    const customMeals = (customRows || []).map((row: any) => ({ id: row.id, ...(row.data || {}) }));
    const mealCatalog = [...catalog, ...customMeals];

    const extraContext: string[] = [];
    if (intake.personalTraining?.completed) {
      extraContext.push(`Personal Training Intake answers:\n${JSON.stringify(intake.personalTraining.answers || {}, null, 2)}`);
    }
    if (intake.physical?.completed) {
      extraContext.push(`Physical Assessment notes: ${JSON.stringify(intake.physical.overall || {})}`);
    }

    const attachments = await buildAttachmentBlocks(admin, record, ["nutritional"]);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), MODEL_TIMEOUT_MS);

    let anthropicRes: Response;
    try {
      anthropicRes = await fetch("https://api.anthropic.com/v1/messages", {
        method: "POST",
        signal: controller.signal,
        headers: {
          "Content-Type": "application/json",
          "x-api-key": (Deno.env.get("ANTHROPIC_API_KEY") ?? "").trim(),
          "anthropic-version": "2023-06-01",
        },
        body: JSON.stringify({
          model: "claude-opus-5",
          max_tokens: 8000,
          thinking: { type: "adaptive" },
          system:
            "You are an expert sports nutrition coach adjusting a client's existing plan. " +
            "Use Mifflin-St Jeor context from the intake when targets change. Never prescribe an extreme deficit or surplus. " +
            "protein, carbs, and fats are percents of calories and must sum to 100. water is liters. " +
            nutritionAdjustSystemPrompt(),
          messages: [{
            role: "user",
            content: [
              ...attachments.blocks,
              {
                type: "text",
                text:
                  `OWNER INSTRUCTION:\n${instruction}\n\n` +
                  `Nutrition Intake answers:\n${JSON.stringify(intake.nutritional?.answers || {}, null, 2)}` +
                  (extraContext.length ? `\n\n${extraContext.join("\n\n")}` : "") +
                  `\n\nCurrent plan (including unsaved edits). Keep every existing meal id unless a meal is removed:\n${JSON.stringify(plan)}` +
                  `\n\nMeal catalog you may use when swapping or adding a meal:\n${JSON.stringify(mealCatalog.slice(0, 160))}`,
              },
            ],
          }],
          output_config: { format: { type: "json_schema", schema: NUTRITION_ADJUST_SCHEMA } },
        }),
      });
    } catch (err) {
      if (err instanceof DOMException && err.name === "AbortError") {
        throw new Error("That adjustment took too long. Nothing was changed. Try again.");
      }
      throw err;
    } finally {
      clearTimeout(timer);
    }

    if (!anthropicRes.ok) {
      const errBody = await anthropicRes.text();
      console.error(`anthropic ${anthropicRes.status}: ${errBody}`);
      if (anthropicRes.status === 401 || anthropicRes.status === 403) {
        throw new Error("AI drafting isn't set up right now — the Anthropic API key is missing or no longer valid. Ask your administrator to update ANTHROPIC_API_KEY.");
      }
      if (anthropicRes.status === 429) throw new Error("The AI service is busy right now. Wait a minute and try again.");
      if (errBody.includes("credit_balance_too_low")) {
        throw new Error("The Anthropic account is out of credit. Ask your administrator to top it up.");
      }
      throw new Error(`Couldn't adjust this plan (${anthropicRes.status}). Please try again.`);
    }

    const message = await anthropicRes.json();
    if (message.stop_reason === "refusal") throw new Error("The model declined to adjust this plan.");
    const textBlock = (message.content || []).find((b: any) => b.type === "text");
    if (!textBlock) throw new Error("The model returned no adjustment.");
    let parsed: any;
    try {
      parsed = JSON.parse(textBlock.text);
    } catch {
      throw new Error("The adjustment came back in a form this app couldn't read. Nothing was changed.");
    }

    const applied = applyNutritionAdjust({
      plan,
      operations: parsed.operations,
      intake,
      catalog: mealCatalog,
      instruction,
      modelStatus: parsed.status,
      clarification: parsed.clarification,
      modelWarnings: parsed.warnings,
      modelRefusals: parsed.refusals,
    });

    return json(applied);
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    console.error("adjust-ai-nutrition-program failed:", message);
    return new Response(JSON.stringify({ error: message }), { status: 400, headers: { ...CORS_HEADERS, "Content-Type": "application/json" } });
  }
});

function json(body: unknown) {
  return new Response(JSON.stringify(body), { headers: { ...CORS_HEADERS, "Content-Type": "application/json" } });
}
