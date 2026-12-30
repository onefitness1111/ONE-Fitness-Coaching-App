// Real billing handlers against local PostgREST and mocked Stripe.
// Started by scripts/run_billing_e2e.sh.

const postgrest = Deno.env.get("POSTGREST_URL") ?? "http://127.0.0.1:54322";
const jwt = Deno.env.get("TEST_JWT") ?? "";
const phase = Deno.env.get("BILLING_PHASE") ?? "migrated";
const ownerId = "00000000-0000-0000-0000-0000000000ee";

type StripeMode = {
  retrieveFail?: boolean;
  cancelFail?: boolean;
  unconfirmedPeriodEnd?: boolean;
};

let actorId = ownerId;
let stripeMode: StripeMode = {};
const stripeCalls: { method: string; url: string }[] = [];
const paymentIntents = new Map<string, Record<string, unknown>>();
let piSeq = 0;

const realFetch = globalThis.fetch;
globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
  const url = String(input instanceof Request ? input.url : input);
  const method = (init?.method ?? (input instanceof Request ? input.method : "GET")).toUpperCase();
  if (url.includes("stripe.com")) {
    stripeCalls.push({ method, url });
    if (stripeMode.retrieveFail && method === "GET" && url.includes("/subscriptions/")) {
      return new Response(JSON.stringify({ error: { message: "retrieve failed" } }), { status: 500 });
    }
    if (url.includes("/cancel") || method === "DELETE") {
      if (stripeMode.cancelFail) {
        return new Response(JSON.stringify({ error: { message: "cancel failed" } }), { status: 500 });
      }
      const id = url.split("/").filter(Boolean).pop()?.replace("/cancel", "") ?? "sub";
      return Response.json({ id, status: "canceled", cancel_at_period_end: false, current_period_end: 1800000000 });
    }
    if (url.includes("/subscriptions/") && method === "POST") {
      const id = url.split("/").pop();
      return Response.json({
        id,
        status: "active",
        cancel_at_period_end: stripeMode.unconfirmedPeriodEnd ? false : true,
        current_period_end: 1800000000,
      });
    }
    if (url.includes("/subscriptions/")) {
      const id = url.split("/").pop();
      return Response.json({ id, status: "active", cancel_at_period_end: false, current_period_end: 1800000000 });
    }
    if (url.includes("/customers/") && method === "GET") {
      return Response.json({ id: url.split("/").pop(), deleted: false });
    }
    if (url.includes("/customers") && method === "POST") {
      return Response.json({ id: "cus_test" });
    }
    if (url.includes("/ephemeral_keys")) {
      return Response.json({ id: "eph_test", secret: "ek_test" });
    }
    if (url.includes("/payment_intents/") && method === "GET") {
      const id = url.split("/").pop() ?? "";
      return Response.json(paymentIntents.get(id) ?? { id, status: "succeeded", amount: 1000, amount_received: 1000, metadata: {} });
    }
    if (url.includes("/payment_intents") && method === "POST") {
      piSeq += 1;
      const id = `pi_${piSeq}`;
      const body = String(init?.body ?? "");
      const params = new URLSearchParams(body);
      const metadata: Record<string, string> = {};
      for (const [key, value] of params.entries()) {
        const match = key.match(/^metadata\[(.+)\]$/);
        if (match) metadata[match[1]] = value;
      }
      const intent = {
        id,
        status: "requires_payment_method",
        client_secret: `${id}_secret`,
        amount: Number(params.get("amount") ?? 0),
        amount_received: 0,
        metadata,
      };
      paymentIntents.set(id, intent);
      return Response.json(intent);
    }
    return Response.json({ id: "stripe_ok" });
  }
  if (url.includes("/auth/v1/user")) {
    return Response.json({ id: actorId, role: "authenticated" });
  }
  if (url.includes("login.microsoftonline.com") || url.includes("graph.microsoft.com") || url.includes("googleapis.com") || url.includes("fcm.googleapis.com")) {
    return new Response("{}", { status: 200 });
  }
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
Deno.env.set("STRIPE_WEBHOOK_SECRET", "whsec_billing_test");

const { handleAdminCancel } = await import("../functions/admin-cancel-membership/index.ts");
const { handleCancelMembership } = await import("../functions/cancel-membership/index.ts");
const { handleCreatePaymentIntent } = await import("../functions/create-payment-intent/index.ts");
const { handleConfirmPackageRenewal } = await import("../functions/confirm-package-renewal/index.ts");
const renewalRepo = await import("../functions/package-renewal-alerts/index.ts");
const renewalPatched = await import("../manual/package-renewal-alerts.deployed-v7-patched.ts");
const { handleStripeWebhook } = await import("../functions/stripe-webhook/index.ts");

async function rest(path: string, init: RequestInit = {}) {
  const headers = new Headers(init.headers);
  headers.set("Authorization", `Bearer ${jwt}`);
  headers.set("apikey", jwt);
  headers.set("Content-Type", "application/json");
  if (!headers.has("Prefer")) headers.set("Prefer", "return=representation");
  const response = await realFetch(postgrest + path, { ...init, headers });
  const text = await response.text();
  if (!response.ok) throw new Error(`${path} ${response.status} ${text}`);
  return text ? JSON.parse(text) : null;
}

async function sql(query: string) {
  const proc = new Deno.Command("sudo", {
    args: ["-u", "postgres", "psql", "-d", currentDb(), "-v", "ON_ERROR_STOP=1", "-Atc", query],
    stdout: "piped",
    stderr: "piped",
  });
  const out = await proc.output();
  if (out.code !== 0) throw new Error(new TextDecoder().decode(out.stderr));
  return new TextDecoder().decode(out.stdout).trim();
}

function currentDb() {
  if (phase === "premigration") return "billing_pre";
  if (phase === "rollback") return "billing_rollback";
  return "billing_e2e";
}

function assert(cond: unknown, message: string) {
  if (!cond) throw new Error(message);
}

async function seedCatalog() {
  await sql(`
    insert into public.profiles (id, role, name, email) values
      ('${ownerId}', 'owner', 'Owner', 'owner@example.test')
    on conflict (id) do nothing;
    insert into public.membership_plans (id, data) values
      ('mem', '{"kind":"membership","name":"Membership","priceCents":10000,"maxSessions":12}'),
      ('pkg8', '{"kind":"package","name":"Eight","priceCents":8000,"maxSessions":8}'),
      ('enrich', '{"kind":"membership","name":"Enrich","priceCents":5000,"maxSessions":8}')
    on conflict (id) do nothing;
  `);
}

async function putClient(id: string, row: Record<string, unknown>) {
  await sql(`
    insert into public.profiles (id, role, name, email)
    values ('${id}', 'client', 'Client', '${id}@example.test')
    on conflict (id) do nothing;
    insert into public.clients (profile_id, membership_plan_id, stripe_subscription_id, stripe_customer_id, plans)
    values (
      '${id}',
      ${row.membership_plan_id ? `'${row.membership_plan_id}'` : "null"},
      ${row.stripe_subscription_id ? `'${row.stripe_subscription_id}'` : "null"},
      'cus_test',
      '${JSON.stringify(row.plans).replace(/'/g, "''")}'::jsonb
    )
    on conflict (profile_id) do update set
      membership_plan_id = excluded.membership_plan_id,
      stripe_subscription_id = excluded.stripe_subscription_id,
      plans = excluded.plans,
      membership_cancels_at = null;
  `);
}

async function clientRow(id: string) {
  const rows = await rest(`/clients?profile_id=eq.${id}&select=plans,membership_plan_id,stripe_subscription_id,membership_cancels_at`);
  return rows[0];
}

async function adminCancel(body: Record<string, unknown>) {
  actorId = ownerId;
  stripeCalls.length = 0;
  const res = await handleAdminCancel(new Request("http://local.test/admin-cancel", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  }));
  return { res, body: await res.json(), calls: [...stripeCalls] };
}

async function clientCancel(clientId: string, body: Record<string, unknown>) {
  actorId = clientId;
  stripeCalls.length = 0;
  const res = await handleCancelMembership(new Request("http://local.test/cancel", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  }));
  return { res, body: await res.json(), calls: [...stripeCalls] };
}

async function signWebhook(payload: string) {
  const timestamp = Math.floor(Date.now() / 1000);
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode("whsec_billing_test"),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signed = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${timestamp}.${payload}`));
  const hex = [...new Uint8Array(signed)].map((b) => b.toString(16).padStart(2, "0")).join("");
  return `t=${timestamp},v1=${hex}`;
}

const results: string[] = [];
function pass(name: string) {
  results.push(name);
  console.log(`PASS ${name}`);
}

await seedCatalog();

if (phase === "premigration" || phase === "rollback") {
  const id = phase === "premigration" ? "00000000-0000-0000-0000-0000000000a1" : "00000000-0000-0000-0000-0000000000a2";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_slot_only",
    plans: [{ planId: "mem", status: "active", startDate: "2026-12-01" }],
  });
  const cancelled = await adminCancel({
    clientId: id,
    mode: "immediate",
    entryId: "legacy:mem:2026-12-01:0",
  });
  assert(cancelled.body.ok === true, `${phase} cancel failed: ${JSON.stringify(cancelled.body)}`);
  assert(cancelled.calls.some((call) => call.url.includes("sub_slot_only")), `${phase} did not stop the slot subscription`);
  const after = await clientRow(id);
  assert(after.stripe_subscription_id == null, `${phase} left the slot subscription in place`);
  pass(phase === "premigration" ? "T-premigration" : "T-post-rollback");
  console.log(results.join("\n"));
  Deno.exit(0);
}

// Secondary package cancel leaves the membership subscription.
{
  const id = "00000000-0000-0000-0000-0000000000b1";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_mem",
    plans: [
      { planId: "mem", status: "active", startDate: "2026-12-01", subscriptionId: "sub_mem", entryId: "mem-1" },
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-1" },
    ],
  });
  const cancelled = await adminCancel({ clientId: id, mode: "immediate", entryId: "pkg-1" });
  assert(cancelled.body.ok === true, `secondary package cancel failed: ${JSON.stringify(cancelled.body)}`);
  assert(!cancelled.calls.some((call) => call.url.includes("sub_mem")), "secondary package cancel touched the membership subscription");
  const after = await clientRow(id);
  assert(after.stripe_subscription_id === "sub_mem", "membership subscription was cleared");
  assert(after.plans.find((entry: { entryId?: string }) => entry.entryId === "pkg-1")?.status === "cancelled", "package stayed active");
  pass("T-cancel-secondary");
}

// Membership whose subscription lives only on the slot.
{
  const id = "00000000-0000-0000-0000-0000000000b2";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_slot_only",
    plans: [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-slot" }],
  });
  const cancelled = await adminCancel({ clientId: id, mode: "immediate", entryId: "mem-slot" });
  assert(cancelled.body.ok === true, `slot-only cancel failed: ${JSON.stringify(cancelled.body)}`);
  assert(cancelled.calls.some((call) => call.url.includes("sub_slot_only")), "slot-only subscription was not cancelled");
  pass("T-cancel-slot-only");
}

// Secondary membership holding the slot subscription.
{
  const id = "00000000-0000-0000-0000-0000000000b3";
  await putClient(id, {
    membership_plan_id: "pkg8",
    stripe_subscription_id: "sub_enrich",
    plans: [
      { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "pkg-slot" },
      { planId: "enrich", status: "active", startDate: "2026-12-02", entryId: "enr-1", subscriptionId: "sub_enrich" },
    ],
  });
  const cancelled = await adminCancel({ clientId: id, mode: "immediate", entryId: "enr-1" });
  assert(cancelled.body.ok === true, `secondary membership cancel failed: ${JSON.stringify(cancelled.body)}`);
  assert(cancelled.calls.some((call) => call.url.includes("sub_enrich")), "secondary membership subscription was not cancelled");
  const after = await clientRow(id);
  assert(after.stripe_subscription_id !== "sub_enrich", "slot subscription stayed on the cancelled membership");
  pass("T-cancel-secondary-slot-sub");
}

// Inactive entry and mismatched plan id.
{
  const id = "00000000-0000-0000-0000-0000000000b4";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_mem",
    plans: [
      { planId: "mem", status: "cancelled", startDate: "2026-12-01", entryId: "mem-dead", subscriptionId: "sub_mem" },
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-live" },
    ],
  });
  const inactive = await adminCancel({ clientId: id, mode: "immediate", entryId: "mem-dead" });
  assert(inactive.res.status !== 200 || inactive.body.ok !== true, "inactive entry was cancelled");
  assert(inactive.calls.length === 0, "inactive entry called Stripe");
  pass("T-cancel-inactive");

  const mismatch = await clientCancel(id, { planId: "mem", entryId: "pkg-live" });
  assert(mismatch.body.ok !== true, "mismatched plan id was accepted");
  assert(mismatch.calls.length === 0, "mismatched plan id called Stripe");
  pass("T-cancel-plan-mismatch");
}

// Stripe retrieve / cancel failures and unconfirmed period end.
{
  const id = "00000000-0000-0000-0000-0000000000b5";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_fail",
    plans: [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-fail", subscriptionId: "sub_fail" }],
  });
  stripeMode = { retrieveFail: true };
  const retrieve = await adminCancel({ clientId: id, mode: "period_end", entryId: "mem-fail" });
  stripeMode = {};
  assert(retrieve.body.ok !== true, "retrieve failure was treated as success");
  let after = await clientRow(id);
  assert(after.plans[0].status === "active" && after.membership_cancels_at == null, "retrieve failure changed the membership");
  pass("T-stripe-retrieve-fail");

  stripeMode = { cancelFail: true };
  const cancelFail = await adminCancel({ clientId: id, mode: "immediate", entryId: "mem-fail" });
  stripeMode = {};
  assert(cancelFail.body.ok !== true, "cancel failure was treated as success");
  after = await clientRow(id);
  assert(after.plans[0].status === "active", "cancel failure marked the membership cancelled");
  pass("T-stripe-cancel-fail");

  stripeMode = { unconfirmedPeriodEnd: true };
  const scheduled = await adminCancel({ clientId: id, mode: "period_end", entryId: "mem-fail" });
  stripeMode = {};
  assert(scheduled.body.ok !== true, "unconfirmed cancel_at_period_end was treated as success");
  after = await clientRow(id);
  assert(after.membership_cancels_at == null, "unconfirmed period end wrote a cancel date");
  pass("T-unconfirmed-period-end");

  const secondary = "00000000-0000-0000-0000-0000000000b7";
  await putClient(secondary, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_mem",
    plans: [
      { planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1", subscriptionId: "sub_mem" },
      { planId: "enrich", status: "active", startDate: "2026-12-02", entryId: "enr-2", subscriptionId: "sub_enrich_2" },
    ],
  });
  stripeMode = { unconfirmedPeriodEnd: true };
  const secondaryUnconfirmed = await clientCancel(secondary, { planId: "enrich", entryId: "enr-2" });
  stripeMode = {};
  assert(secondaryUnconfirmed.body.ok !== true, "secondary unconfirmed cancel_at_period_end was treated as success");
  const secondaryAfter = await clientRow(secondary);
  assert(!secondaryAfter.plans.find((entry: { entryId?: string }) => entry.entryId === "enr-2")?.cancelsAt, "secondary unconfirmed cancel wrote cancelsAt");
  pass("R-P0-3g");
}

// Client cancel of a secondary package.
{
  const id = "00000000-0000-0000-0000-0000000000b6";
  await putClient(id, {
    membership_plan_id: "mem",
    stripe_subscription_id: "sub_mem",
    plans: [
      { planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1", subscriptionId: "sub_mem" },
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-1" },
    ],
  });
  const cancelled = await clientCancel(id, { planId: "pkg8", entryId: "pkg-1" });
  assert(cancelled.body.ok === true, `client secondary cancel failed: ${JSON.stringify(cancelled.body)}`);
  assert(!cancelled.calls.some((call) => call.url.includes("sub_mem")), "client secondary cancel touched the membership subscription");
  pass("A1-a");
}

async function useSessions(clientId: string, planId: string, count: number) {
  for (let i = 0; i < count; i++) {
    await sql(`
      insert into public.bookings (client_id, date, plan_id, attendance_status)
      values ('${clientId}', '2026-12-30', '${planId}', 'checked-in');
    `);
  }
}

// Two same-day purchases renew independently.
{
  const id = "00000000-0000-0000-0000-0000000000c1";
  await putClient(id, {
    membership_plan_id: "pkg8",
    plans: [
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "buy-a", maxSessionsOverride: 2 },
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "buy-b", maxSessionsOverride: 2 },
    ],
  });
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status) values
      ('00000000-0000-0000-0000-00000000b0a1', '${id}', '2026-12-30', 'pkg8', 'checked-in'),
      ('00000000-0000-0000-0000-00000000b0b1', '${id}', '2026-12-30', 'pkg8', 'checked-in');
    update public.package_booking_entries set entry_key = 'buy-a' where booking_id = '00000000-0000-0000-0000-00000000b0a1';
    update public.package_booking_entries set entry_key = 'buy-b' where booking_id = '00000000-0000-0000-0000-00000000b0b1';
  `);
  actorId = id;
  const first = await handleCreatePaymentIntent(new Request("http://local.test/pay", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ planId: "pkg8", renewalEnrollmentStart: "2026-12-30", renewalEntryKey: "buy-a" }),
  }));
  const firstBody = await first.json();
  const second = await handleCreatePaymentIntent(new Request("http://local.test/pay", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ planId: "pkg8", renewalEnrollmentStart: "2026-12-30", renewalEntryKey: "buy-b" }),
  }));
  const secondBody = await second.json();
  assert(firstBody.paymentIntentId && secondBody.paymentIntentId, `same-day renewal failed: ${JSON.stringify({ firstBody, secondBody })}`);
  assert(firstBody.paymentIntentId !== secondBody.paymentIntentId, "same-day purchases shared a payment");
  const charges = await rest(`/package_renewal_charges?client_id=eq.${id}&select=entry_key,idempotency_key,payment_intent_id`);
  const keys = new Set(charges.map((row: { entry_key: string }) => row.entry_key));
  assert(keys.has("buy-a") && keys.has("buy-b"), `renewal charges were not purchase-scoped: ${JSON.stringify(charges)}`);
  pass("T-renew-same-day");

  const intent = paymentIntents.get(firstBody.paymentIntentId)!;
  intent.status = "succeeded";
  intent.amount_received = intent.amount;
  await rest(`/package_renewal_charges?payment_intent_id=eq.${firstBody.paymentIntentId}`, {
    method: "PATCH",
    body: JSON.stringify({ status: "started" }),
  });
  const confirmed = await handleConfirmPackageRenewal(new Request("http://local.test/confirm", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ paymentIntentId: firstBody.paymentIntentId }),
  }));
  const confirmedBody = await confirmed.json();
  assert(confirmedBody.ok === true, `confirm failed: ${JSON.stringify(confirmedBody)}`);
  const notices = await rest(`/client_notices?client_id=eq.${id}&kind=eq.package_confirmed&select=entry_key`);
  assert(notices.some((row: { entry_key: string }) => row.entry_key === "buy-a"), `confirmation notice missing entry_key: ${JSON.stringify(notices)}`);
  pass("R-P1-1c");
}

// Ambiguous legacy renewal.
{
  const id = "00000000-0000-0000-0000-0000000000c2";
  await putClient(id, {
    membership_plan_id: "pkg8",
    plans: [
      { planId: "pkg8", status: "active", startDate: "2026-12-30" },
      { planId: "pkg8", status: "active", startDate: "2026-12-30" },
    ],
  });
  actorId = id;
  const ambiguous = await handleCreatePaymentIntent(new Request("http://local.test/pay", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ planId: "pkg8", renewalEnrollmentStart: "2026-12-30" }),
  }));
  const body = await ambiguous.json();
  assert(ambiguous.status !== 200 || !body.paymentIntentId, "ambiguous legacy renewal created a payment");
  pass("T-renew-ambiguous");
}

// Processing bank payment is excluded from renewal marketing.
{
  const id = "00000000-0000-0000-0000-0000000000c3";
  await putClient(id, {
    membership_plan_id: "pkg8",
    plans: [{ planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "buy-bank", paymentIntentId: "pi_bank", maxSessionsOverride: 2 }],
  });
  await useSessions(id, "pkg8", 1);
  await sql(`
    insert into public.plan_payment_grants (payment_intent_id, profile_id, plan_id, status)
    values ('pi_bank', '${id}', 'pkg8', 'processing');
  `);
  actorId = ownerId;
  for (const [name, handler] of [["repo", renewalRepo.handlePackageRenewalAlerts], ["patched", renewalPatched.handlePackageRenewalAlerts]] as const) {
    const res = await handler(new Request("http://local.test/renewal", {
      method: "POST",
      headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
      body: "{}",
    }));
    const body = await res.json();
    assert(body.ok === true, `${name} renewal worker failed: ${JSON.stringify(body)}`);
  }
  const notices = await rest(`/client_notices?client_id=eq.${id}&select=kind,entry_key`);
  assert(notices.length === 0, `processing purchase was marketed: ${JSON.stringify(notices)}`);
  const left = await sql(`select sessions_left from public.session_entry_counts('${id}') where entry_key = 'buy-bank'`);
  assert(left !== "0", "processing purchase was treated as used up by the count");
  pass("T-renew-processing");

  const ready = "00000000-0000-0000-0000-0000000000c5";
  await putClient(ready, {
    membership_plan_id: "pkg8",
    plans: [{ planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "buy-ready", maxSessionsOverride: 2 }],
  });
  await useSessions(ready, "pkg8", 1);
  const marketed = await renewalRepo.handlePackageRenewalAlerts(new Request("http://local.test/renewal", {
    method: "POST",
    headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
    body: "{}",
  }));
  assert((await marketed.json()).ok === true, "repo renewal worker failed on a usable purchase");
  const readyNotices = await rest(`/client_notices?client_id=eq.${ready}&select=kind,entry_key`);
  assert(readyNotices.some((row: { entry_key: string }) => row.entry_key === "buy-ready"), `renewal notice was not purchase-scoped: ${JSON.stringify(readyNotices)}`);
  pass("R-P1-1b");
}

// Other-session helper: paused membership does not hide a usable package,
// and a future package is ignored.
{
  const id = "00000000-0000-0000-0000-0000000000c4";
  await putClient(id, {
    membership_plan_id: "mem",
    plans: [
      { planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1", primary: true },
      { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-now" },
      { planId: "pkg8", status: "active", startDate: "2027-01-15", entryId: "pkg-later" },
    ],
  });
  await sql(`update public.clients set membership_paused = true where profile_id = '${id}'`);
  const paused = await sql(`select public.client_has_other_sessions('${id}', 'mem-1')`);
  assert(paused === "t", "paused membership hid the usable package");
  const future = await sql(`select public.client_has_other_sessions('${id}', 'pkg-now')`);
  assert(future === "f", "future package counted as usable sessions");
  pass("R-P1-5a");
  pass("R-P1-5b");
}

// Webhook ends only the purchase that owns the deleted subscription.
{
  const id = "00000000-0000-0000-0000-0000000000d1";
  await putClient(id, {
    membership_plan_id: "pkg8",
    stripe_subscription_id: "sub_enrich",
    plans: [
      { planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "pkg-slot" },
      { planId: "enrich", status: "active", startDate: "2026-12-02", entryId: "enr-1", subscriptionId: "sub_enrich" },
    ],
  });
  const payload = JSON.stringify({
    id: "evt_end_enrich",
    object: "event",
    type: "customer.subscription.deleted",
    data: { object: { id: "sub_enrich", object: "subscription", status: "canceled" } },
  });
  const res = await handleStripeWebhook(new Request("http://local.test/webhook", {
    method: "POST",
    headers: { "stripe-signature": await signWebhook(payload), "Content-Type": "application/json" },
    body: payload,
  }));
  const body = await res.json();
  assert(res.ok, `webhook failed: ${JSON.stringify(body)}`);
  const after = await clientRow(id);
  assert(after.plans.find((entry: { entryId?: string }) => entry.entryId === "enr-1")?.status === "cancelled", "webhook left the ended membership active");
  assert(after.plans.find((entry: { entryId?: string }) => entry.entryId === "pkg-slot")?.status === "active", "webhook cancelled the package");
  assert(after.stripe_subscription_id !== "sub_enrich", "webhook left the ended subscription on the slot");
  pass("A4-b");
}

console.log(results.join("\n"));
console.log("billing e2e migrated passed");
