// Staff cancelling a CLIENT's membership, with an explicit choice about
// when access actually ends.
//
// cancel-membership is the client cancelling their own, and it always
// schedules the end of the paid-for period — correct there, because the
// client has paid for that time. Staff need both:
//
//   mode: "period_end"  — billing stops now, the client keeps their
//                         sessions until the period they've paid for runs
//                         out. The default, and the fair one.
//   mode: "immediate"   — access ends now. For a refunded cancellation, a
//                         member who has left, or an account being closed.
//
// Kept separate from cancel-membership rather than bolted onto it, because
// that function identifies the client as auth.uid() throughout — the whole
// reason it can't cancel anyone else's. Merging the two would mean
// threading "whose membership is this" through every branch of a function
// whose safety rests on there being no such question.
//
// No cancellation fee is charged here. A fee is something a client agrees
// to when they cancel; staff ending a membership on someone's behalf
// shouldn't silently bill their card. Staff can add a charge explicitly if
// one is owed.
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import Stripe from "https://esm.sh/stripe@17.4.0?target=deno";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { nextSlotHolder } from "../_shared/planEnrollments.ts";
import { cancelOneMembership, legacyOwnedSubscription, membershipEntryKey, resolvePurchaseForClient } from "../_shared/membershipEntries.mjs";
import { purchaseSubscriptionId, replacePlansLocked } from "../_shared/lockedPlans.mjs";
import { requireCoachPermission } from "../_shared/coachPermissions.ts";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

const stripe = new Stripe(Deno.env.get("STRIPE_SECRET_KEY") ?? "", {
  apiVersion: "2024-06-20",
  httpClient: Stripe.createFetchHttpClient(),
});

async function patchOrScheduleEntry(admin: any, clientId: string, plans: any[], located: { entry: any; index: number }, cancelsAt: string | null) {
  const key = membershipEntryKey(located.entry, located.index);
  const next = cancelOneMembership(plans, key, { cancelsAt })?.plans;
  if (!next) return false;
  await replacePlansLocked(admin, clientId, plans, next, null);
  return true;
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
  });

export async function handleAdminCancel(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  try {
    const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
    const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

    const authed = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_ANON_KEY") ?? "", {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: { user }, error: userErr } = await authed.auth.getUser();
    if (userErr || !user) return json({ error: "Not signed in." }, 401);

    const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);
    const { data: caller } = await admin.from("profiles").select("role, name").eq("id", user.id).maybeSingle();
    if (!caller || !["owner", "coach"].includes(caller.role)) {
      return json({ error: "Only a coach or the owner can cancel a client's membership." }, 403);
    }
    try {
      await requireCoachPermission(admin, user.id, caller.role, "edit_plans");
    } catch (e) {
      return json({ error: e instanceof Error ? e.message : String(e) }, 403);
    }

    const { clientId, mode = "period_end", preview = false, entryId = null } = await req.json().catch(() => ({}));
    if (!clientId) return json({ error: "clientId is required" }, 400);
    if (mode !== "period_end" && mode !== "immediate") {
      return json({ error: "mode must be 'period_end' or 'immediate'" }, 400);
    }

    const { data: clientRow } = await admin
      .from("clients")
      .select("profile_id, membership_plan_id, stripe_subscription_id, plans")
      .eq("profile_id", clientId)
      .maybeSingle();
    if (!clientRow) return json({ error: "That client no longer exists." }, 404);
    if (!clientRow.membership_plan_id && !(typeof entryId === "string" && entryId)) {
      return json({ error: "This client has no active membership to cancel." }, 400);
    }
    const located = typeof entryId === "string" && entryId
      ? await resolvePurchaseForClient(admin, clientId, clientRow.plans, entryId)
      : null;
    if (typeof entryId === "string" && entryId && !located) {
      return json({ error: "That membership was not found." }, 400);
    }
    if (typeof entryId === "string" && entryId && (!located || located.entry?.status !== "active")) {
      return json({ error: "That membership was not found." }, 400);
    }
    const slotActives = (Array.isArray(clientRow.plans) ? clientRow.plans : [])
      .filter((entry: { planId?: string; status?: string }) => entry?.planId === clientRow.membership_plan_id && entry?.status === "active");
    if (!located && slotActives.length !== 1) {
      return json({ error: "Name the purchase to cancel." }, 400);
    }
    const target = located ?? { entry: slotActives[0], index: (clientRow.plans as any[]).indexOf(slotActives[0]) };
    const targetPlanId = target.entry?.planId || clientRow.membership_plan_id;
    const resolvedSub = await purchaseSubscriptionId(admin, clientId, membershipEntryKey(target.entry, target.index));
    const { data: targetPlanRow } = await admin
      .from("membership_plans").select("data").eq("id", target.entry?.planId || clientRow.membership_plan_id).maybeSingle();
    const subId = resolvedSub !== undefined
      ? resolvedSub
      : (legacyOwnedSubscription(
        clientRow.plans,
        target.entry,
        clientRow.membership_plan_id,
        clientRow.stripe_subscription_id,
        (targetPlanRow?.data as { kind?: string } | null)?.kind,
      ) || null);

    let periodEndsAt: string | null = null;
    if (subId) {
      const sub = await stripe.subscriptions.retrieve(subId);
      periodEndsAt = new Date(sub.current_period_end * 1000).toISOString().slice(0, 10);
    }
    const canScheduleEnd = !!subId && !!periodEndsAt;
    if (mode === "period_end" && subId && !canScheduleEnd) {
      throw new Error("Stripe did not confirm the paid period.");
    }
    const effectiveMode = mode === "period_end" && !canScheduleEnd ? "immediate" : mode;

    const { data: planRow } = await admin
      .from("membership_plans").select("data").eq("id", targetPlanId).maybeSingle();
    const planName = (planRow?.data as { name?: string } | null)?.name ?? "membership";

    if (preview) {
      return json({
        planName,
        periodEndsAt,
        canScheduleEnd,
        // What the staff member is about to do, after the fallback above.
        effectiveMode,
      });
    }

    if (effectiveMode === "period_end") {
      const scheduled = await stripe.subscriptions.update(subId!, { cancel_at_period_end: true });
      if (scheduled.cancel_at_period_end !== true) {
        throw new Error("Stripe did not confirm that billing will stop.");
      }
      const slotActiveCount = (Array.isArray(clientRow.plans) ? clientRow.plans : [])
        .filter((entry: { planId?: string; status?: string }) => entry?.planId === clientRow.membership_plan_id && entry?.status === "active").length;
      if (located && (targetPlanId !== clientRow.membership_plan_id || slotActiveCount !== 1)) {
        const patched = await patchOrScheduleEntry(admin, clientId, clientRow.plans, located, periodEndsAt);
        if (!patched) throw new Error("Could not record the cancellation.");
      } else {
        const { error } = await admin.from("clients").update({
          membership_cancels_at: periodEndsAt,
          pending_plan_id: null,
          pending_plan_effective_at: null,
          stripe_schedule_id: null,
        }).eq("profile_id", clientId);
        if (error) throw error;
      }

      console.log(`admin-cancel-membership: ${user.id} scheduled ${clientId}'s ${planName} to end ${periodEndsAt}`);
      return json({ ok: true, mode: "period_end", cancelsAt: periodEndsAt, planName });
    }

    // Immediate: stop billing now, mark the enrollment cancelled, and hand
    // the membership slot to whatever the client still holds. Mirrors what
    // cancel-membership does on its immediate path and what the webhook
    // does when a subscription really ends — leaving `plans` untouched is
    // what previously kept a cancelled plan showing as "Current plan".
    if (subId) {
      const cancelledSub = await stripe.subscriptions.cancel(subId);
      if (cancelledSub.status !== "canceled") {
        throw new Error("Stripe did not confirm that billing stopped.");
      }
    }

    const { data: fresh } = await admin.from("clients").select("plans, membership_plan_id, stripe_subscription_id").eq("profile_id", clientId).maybeSingle();
    const enrollments = Array.isArray(fresh?.plans) ? fresh.plans : [];
    const again = typeof entryId === "string" && entryId ? await resolvePurchaseForClient(admin, clientId, enrollments, entryId) : located;
    if (typeof entryId === "string" && entryId && !again) {
      throw new Error("That membership was not found.");
    }
    const slotMatches = enrollments
      .map((entry: { planId?: string; status?: string }, index: number) => ({ entry, index }))
      .filter(({ entry }) => entry?.planId === (fresh?.membership_plan_id || clientRow.membership_plan_id) && entry?.status === "active");
    const chosen = again ?? (slotMatches.length === 1 ? slotMatches[0] : null);
    const cancelKey = chosen ? membershipEntryKey(chosen.entry, chosen.index) : null;
    if (!cancelKey) throw new Error("Name the purchase to cancel.");
    const cancelled = cancelOneMembership(enrollments, cancelKey);
    const nextEnrollments = cancelled?.plans ?? enrollments;
    const endingSlot = (fresh?.membership_plan_id || clientRow.membership_plan_id) === (chosen?.entry?.planId || targetPlanId);
    const clearingSub = !!subId && (fresh?.stripe_subscription_id === subId || clientRow.stripe_subscription_id === subId);
    const next = endingSlot || clearingSub ? await nextSlotHolder(admin, nextEnrollments) : null;
    await replacePlansLocked(admin, clientId, enrollments, nextEnrollments, (endingSlot || clearingSub) ? {
      membership_plan_id: endingSlot ? (next?.planId ?? null) : (fresh?.membership_plan_id ?? null),
      stripe_subscription_id: clearingSub ? (next?.subscriptionId ?? null) : (fresh?.stripe_subscription_id ?? null),
      membership_cancels_at: endingSlot ? (next?.cancelsAt ?? null) : null,
      pending_plan_id: null,
      pending_plan_effective_at: null,
      stripe_schedule_id: null,
    } : null);

    console.log(`admin-cancel-membership: ${user.id} immediately cancelled ${clientId}'s ${planName}`);
    return json({ ok: true, mode: "immediate", cancelsAt: null, planName });
  } catch (e) {
    const message = e instanceof Error ? e.message : (e && typeof e === "object" && "message" in e ? String((e as { message: unknown }).message) : String(e));
    console.error("admin-cancel-membership failed:", message);
    return json({ error: message }, 400);
  }
}

if (import.meta.main) serve(handleAdminCancel);
