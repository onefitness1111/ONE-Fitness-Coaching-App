// Remaining backend checklist rows against local PostgREST and mocked Stripe.
const postgrest = Deno.env.get("POSTGREST_URL") ?? "http://127.0.0.1:54322";
const jwt = Deno.env.get("TEST_JWT") ?? "";
const ownerId = "00000000-0000-0000-0000-0000000000ee";
const db = Deno.env.get("BACKEND_DB") ?? "backend_final";

let actorId = ownerId;
const realFetch = globalThis.fetch;

globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
  const url = String(input instanceof Request ? input.url : input);
  const method = (init?.method ?? (input instanceof Request ? input.method : "GET")).toUpperCase();
  if (url.includes("stripe.com")) {
    if (url.includes("/invoices")) {
      return Response.json({
        data: [{
          id: "in_paid",
          status: "paid",
          paid: true,
          billing_reason: "subscription_cycle",
          period_start: 1767225600,
          period_end: 1769904000,
          lines: { data: [{ type: "subscription", period: { start: 1767225600, end: 1769904000 } }] },
        }],
      });
    }
    if (url.includes("/products/") && method === "GET") {
      return Response.json({ id: url.split("/").pop(), name: "Other", active: true });
    }
    if (url.includes("/subscriptions/") && method === "GET") {
      return Response.json({
        id: url.split("/").pop(),
        status: "active",
        cancel_at_period_end: false,
        current_period_end: 1800000000,
        pause_collection: null,
        billing_cycle_anchor: 1767225600,
        items: { data: [{ id: "si_1", price: { id: "price_1", unit_amount: 10000, currency: "usd", product: "prod_1", recurring: { interval: "month", interval_count: 1 } } }] },
        metadata: {},
      });
    }
    if (url.includes("/subscriptions") && method === "GET") return Response.json({ data: [] });
    if (url.includes("/subscriptions/") && (method === "POST" || method === "DELETE")) {
      return Response.json({
        id: url.split("/").filter(Boolean).pop(),
        status: method === "DELETE" || url.includes("/cancel") ? "canceled" : "active",
        cancel_at_period_end: true,
        pause_collection: { behavior: "void" },
        current_period_end: 1800000000,
        items: { data: [{ id: "si_1", price: { id: "price_new", unit_amount: 9000, currency: "usd", product: "prod_1", recurring: { interval: "month" } } }] },
        metadata: {},
      });
    }
    if (url.includes("/prices") || url.includes("/products") || url.includes("/subscription")) {
      return Response.json({ id: "price_new", product: "prod_1", name: "Other", active: true });
    }
    return Response.json({ id: "stripe_ok", status: "active" });
  }
  if (url.includes("/auth/v1/user")) return Response.json({ id: actorId, role: "authenticated" });
  if (url.includes("oauth2.googleapis.com")) return Response.json({ access_token: "tok", expires_in: 3600 });
  if (url.includes("fcm.googleapis.com")) return Response.json({ name: "ok" });
  if (url.includes("login.microsoftonline.com")) return Response.json({ access_token: "mail", expires_in: 3600 });
  if (url.includes("graph.microsoft.com")) return new Response("{}", { status: 202 });
  const path = url.replace(/^https?:\/\/[^/]+/, "").replace(/^\/rest\/v1/, "");
  const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
  headers.set("Authorization", `Bearer ${jwt}`);
  headers.set("apikey", jwt);
  const body = init?.body ?? (input instanceof Request ? await input.clone().text() : undefined);
  return realFetch(postgrest + path, { method, headers, body });
};

Deno.env.set("SUPABASE_URL", "http://local.test");
Deno.env.set("SUPABASE_ANON_KEY", jwt);
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", jwt);
Deno.env.set("STRIPE_SECRET_KEY", "sk_test_mock");
Deno.env.set("EMAIL_FROM", "noreply@example.test");
Deno.env.set("MS_TENANT_ID", "tenant");
Deno.env.set("MS_CLIENT_ID", "client");
Deno.env.set("MS_CLIENT_SECRET", "secret");
Deno.env.set("FIREBASE_SERVICE_ACCOUNT_JSON", Deno.env.get("TEST_FIREBASE") ?? "");

const { handleFreezeMembership } = await import("../functions/freeze-membership/index.ts");
const { handleUnfreezeMembership } = await import("../functions/unfreeze-membership/index.ts");
const { handleRolloverMembershipSessions } = await import("../functions/rollover-membership-sessions/index.ts");
const { handleChangeMembershipPlan } = await import("../functions/change-membership-plan/index.ts");
const { handleOwnerSubscriptionTerms } = await import("../functions/owner-subscription-terms/index.ts");
const { handleBackfillMembershipBillingPeriod } = await import("../functions/backfill-membership-billing-period/index.ts");
const { handleRecordCashPurchase } = await import("../functions/record-cash-purchase/index.ts");
const { handleAdminCancel } = await import("../functions/admin-cancel-membership/index.ts");
const { handleSessionLowAlerts } = await import("../functions/session-low-alerts/index.ts");
const { handlePackageRenewalAlerts } = await import("../functions/package-renewal-alerts/index.ts");
const { handlePackageExpiryAlerts } = await import("../functions/package-expiry-alerts/index.ts");
const { handlePackageExpiryWarnings } = await import("../functions/package-expiry-warnings/index.ts");

async function sql(query: string) {
  const proc = new Deno.Command("sudo", {
    args: ["-u", "postgres", "psql", "-d", db, "-v", "ON_ERROR_STOP=1", "-Atc", query],
    stdout: "piped",
    stderr: "piped",
  });
  const out = await proc.output();
  if (out.code !== 0) throw new Error(new TextDecoder().decode(out.stderr) || query);
  return new TextDecoder().decode(out.stdout).trim();
}

function assert(cond: unknown, message: string) {
  if (!cond) throw new Error(message);
}

function pacificToday() {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Los_Angeles", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
}

function addDays(iso: string, days: number) {
  const [y, m, d] = iso.split("-").map(Number);
  const next = new Date(Date.UTC(y, m - 1, d + days));
  return next.toISOString().slice(0, 10);
}

async function seed() {
  await sql(`
    insert into public.profiles (id, role, name, email) values
      ('${ownerId}', 'owner', 'Owner', 'owner@example.test')
    on conflict (id) do nothing;
    insert into public.membership_plans (id, data) values
      ('mem', '{"kind":"membership","name":"Membership","priceCents":10000,"maxSessions":4,"billingIntervalMonths":1}'),
      ('mem2', '{"kind":"membership","name":"Other","priceCents":12000,"maxSessions":6,"billingIntervalMonths":1}'),
      ('pkg8', '{"kind":"package","name":"Eight","priceCents":8000,"maxSessions":2}'),
      ('pkg4', '{"kind":"package","name":"Four","priceCents":4000,"maxSessions":4}')
    on conflict (id) do update set data = excluded.data;
  `);
}

async function putClient(id: string, plans: unknown, slot: string | null, sub: string | null) {
  await sql(`
    insert into public.profiles (id, role, name, email)
    values ('${id}', 'client', 'Client', '${id.slice(-4)}@example.test')
    on conflict (id) do nothing;
    insert into public.clients (profile_id, membership_plan_id, stripe_subscription_id, stripe_customer_id, plans, billing_anchor_day)
    values ('${id}', ${slot ? `'${slot}'` : "null"}, ${sub ? `'${sub}'` : "null"}, 'cus_test', '${JSON.stringify(plans).replace(/'/g, "''")}'::jsonb, 1)
    on conflict (profile_id) do update set
      membership_plan_id = excluded.membership_plan_id,
      stripe_subscription_id = excluded.stripe_subscription_id,
      plans = excluded.plans,
      membership_paused = false,
      membership_paused_at = null,
      membership_freeze_ends_at = null;
  `);
}

function userReq(path: string, body: unknown) {
  return new Request(`http://local.test/${path}`, {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

function cronReq(path: string) {
  return new Request(`http://local.test/${path}`, {
    method: "POST",
    headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
    body: "{}",
  });
}

await seed();
const today = pacificToday();

// R-P1-3c: freeze, unfreeze, rollover, plan change, price, billing backfill.
{
  const freezeId = "00000000-0000-0000-0000-00000000c301";
  await putClient(freezeId, [{
    planId: "mem", status: "active", startDate: "2026-12-01", entryId: "frz",
    subscriptionId: "sub_frz", billingPeriodStart: "2026-12-01", billingPeriodEnd: "2027-01-01",
  }], "mem", "sub_frz");
  actorId = ownerId;
  const frozen = await handleFreezeMembership(userReq("freeze", {
    clientId: freezeId, startDate: today, endDate: addDays(today, 10),
  }));
  const frozenBody = await frozen.json();
  assert(frozenBody.ok === true, `freeze failed: ${JSON.stringify(frozenBody)}`);
  assert(await sql(`select membership_paused::text from public.clients where profile_id = '${freezeId}'`) === "true", "freeze did not pause");
  const thawed = await handleUnfreezeMembership(userReq("unfreeze", { clientId: freezeId }));
  const thawedBody = await thawed.json();
  assert(thawedBody.ok === true, `unfreeze failed: ${JSON.stringify(thawedBody)}`);
  assert(await sql(`select membership_paused::text from public.clients where profile_id = '${freezeId}'`) === "false", "unfreeze left the membership paused");

  const rollId = "00000000-0000-0000-0000-00000000c302";
  const monthStart = `${today.slice(0, 7)}-01`;
  const nextMonth = addDays(monthStart, 32).slice(0, 7) + "-01";
  await putClient(rollId, [{
    planId: "mem", status: "active", startDate: monthStart, entryId: "roll",
    billingPeriodStart: monthStart, billingPeriodEnd: nextMonth,
  }], "mem", null);
  const rolled = await handleRolloverMembershipSessions(cronReq("rollover"));
  const rolledBody = await rolled.json();
  assert(rolledBody.ok === true, `rollover failed: ${JSON.stringify(rolledBody)}`);
  const rollMonth = await sql(`select plans->0->>'rolloverMonth' from public.clients where profile_id = '${rollId}'`);
  assert(rollMonth === monthStart, `rollover did not stamp the period: ${rollMonth}`);

  const changeId = "00000000-0000-0000-0000-00000000c303";
  await putClient(changeId, [{
    planId: "mem", status: "active", startDate: "2026-12-01", entryId: "chg", subscriptionId: "sub_chg",
  }], "mem", "sub_chg");
  actorId = changeId;
  const changed = await handleChangeMembershipPlan(userReq("change", { newPlanId: "mem2", timing: "immediate" }));
  const changedBody = await changed.json();
  assert(changedBody.ok === true, `plan change failed: ${JSON.stringify(changedBody)}`);
  const slot = await sql(`select membership_plan_id from public.clients where profile_id = '${changeId}'`);
  assert(slot === "mem2", `plan change left slot ${slot}`);

  const priceId = "00000000-0000-0000-0000-00000000c304";
  await putClient(priceId, [{
    planId: "mem", status: "active", startDate: "2026-12-01", entryId: "prc", subscriptionId: "sub_prc",
  }], "mem", "sub_prc");
  actorId = ownerId;
  const priced = await handleOwnerSubscriptionTerms(userReq("price", {
    clientId: priceId, action: "update", renewalPriceCents: 7500,
  }));
  const pricedBody = await priced.json();
  assert(pricedBody.hasSubscription === true, `price update failed: ${JSON.stringify(pricedBody)}`);
  const stored = await sql(`select plans->0->>'priceCents' from public.clients where profile_id = '${priceId}'`);
  assert(stored === "7500", `agreed price was not stored: ${stored}`);

  const backId = "00000000-0000-0000-0000-00000000c305";
  await putClient(backId, [{
    planId: "mem", status: "active", startDate: "2026-12-01", entryId: "bf", subscriptionId: "sub_bf",
  }], "mem", "sub_bf");
  const filled = await handleBackfillMembershipBillingPeriod(userReq("backfill", { clientId: backId, apply: true }));
  const filledBody = await filled.json();
  assert(filledBody.ok === true && filledBody.written >= 1, `billing backfill failed: ${JSON.stringify(filledBody)}`);
  const period = await sql(`select plans->0->>'billingPeriodStart' from public.clients where profile_id = '${backId}'`);
  assert(period !== "", "billing backfill did not store the period");
  console.log("PASS R-P1-3c");
}

// R-P0-2
{
  const id = "00000000-0000-0000-0000-00000000c201";
  await putClient(id, [{ planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "keep" }], "pkg8", null);
  const added = await sql(`select public.append_plan_entry('${id}', '{"planId":"pkg4","status":"active","startDate":"2026-12-30"}'::jsonb)`);
  assert(added.includes("pkg4"), `append_plan_entry failed: ${added}`);
  const count = await sql(`select jsonb_array_length(plans) from public.clients where profile_id = '${id}'`);
  assert(count === "2", `append did not add a purchase: ${count}`);
  console.log("PASS R-P0-2");
}

// R-P0-4: migration leaves legacy plans alone; deployed cancel key still resolves.
{
  const id = "00000000-0000-0000-0000-00000000c401";
  await putClient(id, [{
    planId: "mem", status: "active", startDate: "2026-12-01", paymentIntentId: "pi_legacy", subscriptionId: "sub_legacy",
  }], "mem", "sub_legacy");
  await sql(`select public.sync_purchase_identities('${id}')`);
  const plans = await sql(`select plans::text from public.clients where profile_id = '${id}'`);
  assert(!plans.includes("entryId"), `legacy plans were rewritten: ${plans}`);
  const idx = await sql(`select public.resolve_client_purchase_index('${id}', 'legacy:mem:2026-12-01:pi_legacy:0')`);
  assert(idx === "0", `legacy cancel key did not resolve: ${idx}`);
  actorId = ownerId;
  const cancelled = await handleAdminCancel(userReq("cancel", {
    clientId: id, mode: "immediate", entryId: "legacy:mem:2026-12-01:pi_legacy:0",
  }));
  const cancelledBody = await cancelled.json();
  assert(cancelledBody.ok === true, `legacy cancel failed: ${JSON.stringify(cancelledBody)}`);
  console.log("PASS R-P0-4");
}

// R-P0-6d: pre-send recheck stops other sessions, bank processing, and inactive purchases.
{
  await sql(`update public.session_feature_flags set session_low_alerts_enabled = true, package_end_removal_enabled = false, alerts_first_run_done = true where id`);
  const otherId = "00000000-0000-0000-0000-00000000c6d1";
  await putClient(otherId, [
    { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "low-a", maxSessionsOverride: 2 },
    { planId: "pkg4", status: "active", startDate: "2026-12-01", entryId: "open-b", maxSessionsOverride: 4 },
  ], "pkg8", null);
  await sql(`select public.scan_session_alerts()`);
  await sql(`
    insert into public.session_alert_outbox (client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind, plan_name, remaining, title, body)
    values ('${otherId}', 'low-a', 'pkg8', '2026-12-01', '2026-12', '2', 'package', 'Eight', 2, 'low', 'low')
    on conflict do nothing;
    update public.session_alert_outbox set processed_at = null where client_id = '${otherId}';
  `);
  const otherRun = await handleSessionLowAlerts(cronReq("alerts"));
  assert((await otherRun.json()).ok === true, "other-session recheck crashed");
  const otherSent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${otherId}' and status = 'sent'`);
  assert(otherSent === "0", `alert sent while another purchase still had sessions: ${otherSent}`);

  const bankId = "00000000-0000-0000-0000-00000000c6d2";
  await putClient(bankId, [{
    planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "bank-a", paymentIntentId: "pi_proc", maxSessionsOverride: 2,
  }], "pkg8", null);
  await sql(`
    insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
    values ('pi_proc', '${bankId}', 'pkg8', 'processing');
    insert into public.session_alert_outbox (client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind, plan_name, remaining, title, body)
    values ('${bankId}', 'bank-a', 'pkg8', '2026-12-01', '2026-12', '2', 'package', 'Eight', 2, 'low', 'low')
    on conflict do nothing;
  `);
  const bankRun = await handleSessionLowAlerts(cronReq("alerts"));
  assert((await bankRun.json()).ok === true, "bank recheck crashed");
  const bankSent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${bankId}' and status = 'sent'`);
  assert(bankSent === "0", `alert sent while the bank payment was processing: ${bankSent}`);

  const deadId = "00000000-0000-0000-0000-00000000c6d3";
  await putClient(deadId, [{
    planId: "pkg8", status: "ended", startDate: "2026-12-01", entryId: "dead-a", maxSessionsOverride: 2,
  }], "pkg8", null);
  await sql(`
    insert into public.session_alert_outbox (client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind, plan_name, remaining, title, body)
    values ('${deadId}', 'dead-a', 'pkg8', '2026-12-01', '2026-12', '2', 'package', 'Eight', 2, 'low', 'low')
    on conflict do nothing;
  `);
  const deadRun = await handleSessionLowAlerts(cronReq("alerts"));
  assert((await deadRun.json()).ok === true, "inactive recheck crashed");
  const deadSent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${deadId}' and status = 'sent'`);
  assert(deadSent === "0", `alert sent for an inactive purchase: ${deadSent}`);
  console.log("PASS R-P0-6d");
}

// A3-b: removal dismisses only the used-up notice for that entry key.
{
  const id = "00000000-0000-0000-0000-00000000a3b1";
  await putClient(id, [
    { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "used-a", maxSessionsOverride: 1 },
    { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "keep-b", maxSessionsOverride: 1 },
  ], "pkg8", null);
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status) values
      ('00000000-0000-0000-0000-00000000a3b2', '${id}', '2026-12-02', 'pkg8', 'checked-in'),
      ('00000000-0000-0000-0000-00000000a3b3', '${id}', '2026-12-03', 'pkg8', 'checked-in');
    update public.package_booking_entries set entry_key = 'used-a' where booking_id = '00000000-0000-0000-0000-00000000a3b2';
    update public.package_booking_entries set entry_key = 'keep-b' where booking_id = '00000000-0000-0000-0000-00000000a3b3';
    insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
    values
      ('${id}', 'package_used_up', 'pkg8', '2026-12-01', 'used-a', 'A', 'A'),
      ('${id}', 'package_used_up', 'pkg8', '2026-12-01', 'keep-b', 'B', 'B')
    on conflict (client_id, kind, plan_id, enrollment_start, entry_key)
    do update set dismissed_at = null;
    insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at, created_at)
    values
      ('${id}', 'used-a', 'pkg8', '2026-12-01', now() - interval '1 hour', now() - interval '49 hours'),
      ('${id}', 'keep-b', 'pkg8', '2026-12-01', now() + interval '24 hours', now());
    update public.session_feature_flags set package_end_removal_enabled = true where id;
    select public.apply_due_package_ends();
  `);
  const dismissed = await sql(`select entry_key || ':' || (dismissed_at is not null)::text from public.client_notices where client_id = '${id}' and kind = 'package_used_up' order by entry_key`);
  assert(dismissed.includes("keep-b:false") && dismissed.includes("used-a:true"), `removal dismissed the wrong notice: ${dismissed}`);
  console.log("PASS A3-b");
}

// A6-b: backfill and a new booking use the same assignment.
{
  const id = "00000000-0000-0000-0000-00000000a6b1";
  await putClient(id, [
    { planId: "pkg8", status: "active", startDate: "2026-12-10", entryId: "late", maxSessionsOverride: 2, primary: true },
    { planId: "pkg8", status: "ended", startDate: "2026-11-01", entryId: "early", maxSessionsOverride: 2 },
  ], "pkg8", null);
  await sql(`alter table public.bookings disable trigger trg_a_assign_package_booking`);
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status) values
      ('00000000-0000-0000-0000-00000000b6b1', '${id}', '2026-11-15', 'pkg8', 'checked-in'),
      ('00000000-0000-0000-0000-00000000b6b2', '${id}', '2026-12-20', 'pkg8', null);
  `);
  await sql(`select public.backfill_package_booking_entries()`);
  const backfilled = await sql(`select booking_id || '=' || entry_key from public.package_booking_entries where client_id = '${id}' order by booking_id`);
  await sql(`delete from public.package_booking_entries where client_id = '${id}'`);
  await sql(`
    select public.assign_package_booking('00000000-0000-0000-0000-00000000b6b1');
    select public.assign_package_booking('00000000-0000-0000-0000-00000000b6b2');
  `);
  const assigned = await sql(`select booking_id || '=' || entry_key from public.package_booking_entries where client_id = '${id}' order by booking_id`);
  await sql(`alter table public.bookings enable trigger trg_a_assign_package_booking`);
  assert(backfilled === assigned && backfilled.includes("early") && backfilled.includes("late"), `backfill and assign disagreed: ${backfilled} vs ${assigned}`);
  console.log("PASS A6-b");
}

// A7-c: staff cash purchase adds a second package beside the first.
{
  const id = "00000000-0000-0000-0000-00000000a7c1";
  await putClient(id, [{ planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "first-pkg" }], "pkg8", null);
  actorId = ownerId;
  const bought = await handleRecordCashPurchase(userReq("cash", {
    clientId: id, planId: "pkg4", amountCents: 4000, idempotencyKey: "cash-second-1",
  }));
  const boughtBody = await bought.json();
  assert(boughtBody.ok === true, `second purchase failed: ${JSON.stringify(boughtBody)}`);
  const plans = JSON.parse(await sql(`select plans::text from public.clients where profile_id = '${id}'`));
  assert(plans.length === 2 && plans.some((e: { entryId?: string }) => e.entryId === "first-pkg"), `second purchase replaced the first: ${JSON.stringify(plans)}`);
  console.log("PASS A7-c");
}

// A9-b: ambiguous legacy dismiss is rejected.
{
  const id = "00000000-0000-0000-0000-00000000a9b1";
  await putClient(id, [
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "same-a" },
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "same-b" },
  ], "pkg8", null);
  await sql(`
    insert into public.client_notices (client_id, kind, plan_id, enrollment_start, entry_key, title, body)
    values
      ('${id}', 'package_full', 'pkg8', '2026-12-30', 'same-a', 'A', 'A'),
      ('${id}', 'package_full', 'pkg8', '2026-12-30', 'same-b', 'B', 'B'),
      ('${id}', 'sessions_low', 'pkg8', '2026-12-30', 'same-a', 'A', 'A'),
      ('${id}', 'sessions_low', 'pkg8', '2026-12-30', 'same-b', 'B', 'B');
  `);
  let renewalRejected = false;
  try {
    await sql(`
      select set_config('request.jwt.claim.sub', '${id}', false);
      select public.dismiss_package_renewal('pkg8', '2026-12-30', 'package_full', null);
    `);
  } catch (e) {
    renewalRejected = String(e).includes("Update the app");
  }
  let sessionRejected = false;
  try {
    await sql(`
      select set_config('request.jwt.claim.sub', '${id}', false);
      select public.dismiss_session_notice('pkg8', '2026-12-30', 'sessions_low', null);
    `);
  } catch (e) {
    sessionRejected = String(e).includes("Update the app");
  }
  const open = await sql(`select count(*) from public.client_notices where client_id = '${id}' and dismissed_at is null`);
  assert(renewalRejected && sessionRejected && open === "4", `ambiguous dismiss was accepted: renewal=${renewalRejected} session=${sessionRejected} open=${open}`);
  console.log("PASS A9-b");
}

// A11-a: a claim database error does not send.
{
  const id = "00000000-0000-0000-0000-00000000a11a";
  await putClient(id, [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "claim-mem", maxSessionsOverride: 2, primary: true }], "mem", null);
  await sql(`
    insert into public.device_tokens (token, profile_id) values ('tok-claim', '${id}') on conflict do nothing;
    update public.session_feature_flags set session_low_alerts_enabled = true where id;
    insert into public.session_alert_outbox (client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind, plan_name, remaining, title, body)
    values ('${id}', 'claim-mem', 'mem', '2026-12-01', '2026-12-01', '2', 'membership', 'Membership', 2, 'low', 'low')
    on conflict do nothing;
    revoke execute on function public.claim_session_alert_delivery(uuid, text, text, text, text, uuid) from service_role;
    notify pgrst, 'reload schema';
  `);
  await new Promise((r) => setTimeout(r, 400));
  const res = await handleSessionLowAlerts(cronReq("alerts"));
  const body = await res.json();
  await sql(`grant execute on function public.claim_session_alert_delivery(uuid, text, text, text, text, uuid) to service_role`);
  const sent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${id}' and status = 'sent'`);
  assert(sent === "0", `claim error still sent: ${JSON.stringify(body)} sent=${sent}`);
  console.log("PASS A11-a");
}

// A12-c: renewal and expiry jobs count one purchase.
{
  const id = "00000000-0000-0000-0000-00000000a12c";
  const ends = addDays(today, 7);
  await putClient(id, [
    { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "exp-a", maxSessionsOverride: 2, endsAt: ends },
    { planId: "pkg8", status: "active", startDate: "2026-12-20", entryId: "exp-b", maxSessionsOverride: 2, endsAt: addDays(today, 20) },
  ], "pkg8", null);
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status)
    values ('00000000-0000-0000-0000-00000000c12c', '${id}', '2026-12-21', 'pkg8', 'checked-in');
    update public.package_booking_entries set entry_key = 'exp-b' where booking_id = '00000000-0000-0000-0000-00000000c12c';
  `);
  const leftA = await sql(`select public.package_expiry_sessions_left('${id}', 'pkg8', '{"planId":"pkg8","entryId":"exp-a","startDate":"2026-12-01","maxSessionsOverride":2}'::jsonb)`);
  const leftB = await sql(`select public.package_expiry_sessions_left('${id}', 'pkg8', '{"planId":"pkg8","entryId":"exp-b","startDate":"2026-12-20","maxSessionsOverride":2}'::jsonb)`);
  assert(leftA === "2" && leftB === "1", `expiry remaining was not purchase-scoped: ${leftA} ${leftB}`);
  const warned = await handlePackageExpiryWarnings(cronReq("warn"));
  const warnedBody = await warned.json();
  assert(warnedBody.ok === true, `expiry warnings failed: ${JSON.stringify(warnedBody)}`);
  const warnLeft = await sql(`select sessions_remaining from public.package_expiry_warning_log where client_id = '${id}' and plan_id = 'pkg8' and enrollment_start = '2026-12-01'`);
  assert(warnLeft === "2", `warning used the other purchase: ${warnLeft}`);

  await sql(`
    update public.clients
       set plans = jsonb_set(plans, '{0,endsAt}', '"2026-12-01"')
     where profile_id = '${id}';
  `);
  const expired = await handlePackageExpiryAlerts(cronReq("expire"));
  const expiredBody = await expired.json();
  assert(expiredBody.ok === true, `expiry alerts failed: ${JSON.stringify(expiredBody)}`);
  const expiredLeft = await sql(`select sessions_remaining from public.package_expiry_outbox where client_id = '${id}' and enrollment_start = '2026-12-01'`);
  assert(expiredLeft === "2", `expiry closed the wrong remaining count: ${expiredLeft}`);
  const still = await sql(`select plans->1->>'status' from public.clients where profile_id = '${id}'`);
  assert(still === "active", "expiry ended the other purchase");

  const renew = await handlePackageRenewalAlerts(cronReq("renew"));
  assert((await renew.json()).ok === true, "renewal worker failed after purchase counts");
  console.log("PASS A12-c");
}

console.log("backend final e2e passed");
