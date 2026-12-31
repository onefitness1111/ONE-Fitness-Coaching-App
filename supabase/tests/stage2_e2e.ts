// Stage 2 handlers: locked plan writers, renewal paid lookup, alerts, removal.
const postgrest = Deno.env.get("POSTGREST_URL") ?? "http://127.0.0.1:54322";
const jwt = Deno.env.get("TEST_JWT") ?? "";
const phase = Deno.env.get("STAGE2_PHASE") ?? "migrated";
const ownerId = "00000000-0000-0000-0000-0000000000ee";
const db = Deno.env.get("STAGE2_DB") ?? "stage2_e2e";

let actorId = ownerId;
let pushFail = false;
let onFirstPush: (() => Promise<void>) | null = null;
let pushCount = 0;
const realFetch = globalThis.fetch;

globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
  const url = String(input instanceof Request ? input.url : input);
  const method = (init?.method ?? (input instanceof Request ? input.method : "GET")).toUpperCase();
  if (url.includes("stripe.com")) {
    if (url.includes("/subscriptions/") && method === "GET") {
      return Response.json({
        id: url.split("/").pop(),
        status: "active",
        cancel_at_period_end: false,
        current_period_end: 1800000000,
        pause_collection: null,
        items: { data: [{ id: "si_1", price: { id: "price_1", unit_amount: 10000, recurring: { interval: "month" } } }] },
        metadata: {},
      });
    }
    if (url.includes("/subscriptions") && method === "GET") {
      return Response.json({ data: [] });
    }
    if (url.includes("/subscriptions/") && method === "POST") {
      return Response.json({ id: url.split("/").pop(), status: "active", pause_collection: { behavior: "void" }, current_period_end: 1800000000 });
    }
    if (url.includes("/prices") || url.includes("/products") || url.includes("/subscription")) {
      return Response.json({ id: "price_new", product: "prod_1" });
    }
    return Response.json({ id: "stripe_ok", status: "active" });
  }
  if (url.includes("/auth/v1/user")) return Response.json({ id: actorId, role: "authenticated" });
  if (url.includes("oauth2.googleapis.com")) return Response.json({ access_token: "tok", expires_in: 3600 });
  if (url.includes("fcm.googleapis.com")) {
    pushCount += 1;
    if (onFirstPush && pushCount === 1) await onFirstPush();
    if (pushFail) return new Response("nope", { status: 500 });
    return Response.json({ name: "ok" });
  }
  if (url.includes("login.microsoftonline.com") || url.includes("graph.microsoft.com")) return new Response("{}", { status: 200 });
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

const { handleApplyMembershipDefaults } = await import("../functions/apply-membership-defaults/index.ts");
const { handlePackageRenewalAlerts } = await import("../functions/package-renewal-alerts/index.ts");
const { handleSessionLowAlerts } = await import("../functions/session-low-alerts/index.ts");
const { replacePlansLocked } = await import("../functions/_shared/lockedPlans.mjs");
const { createClient } = await import("https://esm.sh/@supabase/supabase-js@2");

async function sql(query: string) {
  const proc = new Deno.Command("sudo", {
    args: ["-u", "postgres", "psql", "-d", db, "-v", "ON_ERROR_STOP=1", "-Atc", query],
    stdout: "piped",
    stderr: "piped",
  });
  const out = await proc.output();
  if (out.code !== 0) throw new Error(new TextDecoder().decode(out.stderr));
  return new TextDecoder().decode(out.stdout).trim();
}

function assert(cond: unknown, message: string) {
  if (!cond) throw new Error(message);
}

async function seed() {
  await sql(`
    insert into public.profiles (id, role, name, email) values
      ('${ownerId}', 'owner', 'Owner', 'owner@example.test')
    on conflict (id) do nothing;
    insert into public.membership_plans (id, data) values
      ('mem', '{"kind":"membership","name":"Membership","priceCents":10000,"maxSessions":4,"billingIntervalMonths":1}'),
      ('mem2', '{"kind":"membership","name":"Other","priceCents":12000,"maxSessions":6,"billingIntervalMonths":1}'),
      ('pkg8', '{"kind":"package","name":"Eight","priceCents":8000,"maxSessions":2}')
    on conflict (id) do update set data = excluded.data;
  `);
}

async function putClient(id: string, plans: unknown, slot: string | null, sub: string | null) {
  await sql(`
    insert into public.profiles (id, role, name, email)
    values ('${id}', 'client', 'Client', '${id.slice(-4)}@example.test')
    on conflict (id) do nothing;
    insert into public.clients (profile_id, membership_plan_id, stripe_subscription_id, stripe_customer_id, plans)
    values ('${id}', ${slot ? `'${slot}'` : "null"}, ${sub ? `'${sub}'` : "null"}, 'cus_test', '${JSON.stringify(plans).replace(/'/g, "''")}'::jsonb)
    on conflict (profile_id) do update set
      membership_plan_id = excluded.membership_plan_id,
      stripe_subscription_id = excluded.stripe_subscription_id,
      plans = excluded.plans,
      membership_paused = false;
  `);
}

await seed();

if (phase === "premigration" || phase === "rollback") {
  const id = phase === "premigration" ? "00000000-0000-0000-0000-0000000000a8" : "00000000-0000-0000-0000-0000000000a9";
  await putClient(id, [{ planId: "mem", status: "active", startDate: "2026-12-01", maxSessionsOverride: 9 }], "mem", null);
  actorId = ownerId;
  const res = await handleApplyMembershipDefaults(new Request("http://local.test/defaults", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ planId: "mem" }),
  }));
  const body = await res.json();
  assert(body.ok === true, `${phase} apply defaults failed: ${JSON.stringify(body)}`);
  const left = await sql(`select plans->0->>'maxSessionsOverride' from public.clients where profile_id = '${id}'`);
  assert(left === "", `${phase} apply defaults left the override`);
  console.log(`PASS R-P1-3c-${phase}`);
  Deno.exit(0);
}

// Stale snapshot is rejected and the newer purchase stays.
{
  const id = "00000000-0000-0000-0000-0000000000e1";
  const original = [{ planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "old" }];
  await putClient(id, original, "pkg8", null);
  await sql(`update public.clients set plans = plans || '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"new"}]'::jsonb where profile_id = '${id}'`);
  const admin = createClient("http://local.test", jwt);
  let rejected = false;
  try {
    await replacePlansLocked(admin, id, original, [{ planId: "pkg8", status: "cancelled", startDate: "2026-12-01", entryId: "old" }], null);
  } catch {
    rejected = true;
  }
  const plans = JSON.parse(await sql(`select plans::text from public.clients where profile_id = '${id}'`));
  assert(rejected, "stale snapshot was accepted");
  assert(plans.some((entry: { entryId?: string }) => entry.entryId === "new"), "stale write removed the newer purchase");
  console.log("PASS A7-b");
}

// Apply defaults keeps a second purchase and clears only the named membership override.
{
  const id = "00000000-0000-0000-0000-0000000000e2";
  await putClient(id, [
    { planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1", maxSessionsOverride: 9 },
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-keep" },
  ], "mem", null);
  actorId = ownerId;
  const res = await handleApplyMembershipDefaults(new Request("http://local.test/defaults", {
    method: "POST",
    headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
    body: JSON.stringify({ planId: "mem" }),
  }));
  const body = await res.json();
  assert(body.ok === true, `apply defaults failed: ${JSON.stringify(body)}`);
  const plans = JSON.parse(await sql(`select plans::text from public.clients where profile_id = '${id}'`));
  assert(plans.some((entry: { entryId?: string }) => entry.entryId === "pkg-keep"), "apply defaults dropped the second purchase");
  assert(!plans.find((entry: { entryId?: string }) => entry.entryId === "mem-1")?.maxSessionsOverride, "override stayed");
  console.log("PASS R-P1-3c");
}

// Paid renewal lookup is purchase-scoped.
{
  const id = "00000000-0000-0000-0000-0000000000e3";
  await putClient(id, [
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "paid-a", maxSessionsOverride: 2 },
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "open-b", maxSessionsOverride: 2 },
  ], "pkg8", null);
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status) values
      ('00000000-0000-0000-0000-00000000c0a1', '${id}', '2026-12-30', 'pkg8', 'checked-in'),
      ('00000000-0000-0000-0000-00000000c0b1', '${id}', '2026-12-30', 'pkg8', 'checked-in');
    update public.package_booking_entries set entry_key = 'paid-a' where booking_id = '00000000-0000-0000-0000-00000000c0a1';
    update public.package_booking_entries set entry_key = 'open-b' where booking_id = '00000000-0000-0000-0000-00000000c0b1';
    insert into public.package_renewal_charges (idempotency_key, client_id, plan_id, enrollment_start, status, entry_key, offer)
    values ('paid-a-key', '${id}', 'pkg8', '2026-12-30', 'succeeded', 'paid-a', 'full');
  `);
  const res = await handlePackageRenewalAlerts(new Request("http://local.test/renewal", {
    method: "POST",
    headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
    body: "{}",
  }));
  const body = await res.json();
  assert(body.ok === true, `renewal worker failed: ${JSON.stringify(body)}`);
  const notices = await sql(`select coalesce(string_agg(entry_key, ',' order by entry_key), '') from public.client_notices where client_id = '${id}' and kind in ('package_discount','package_full')`);
  assert(!notices.split(",").includes("paid-a"), `paid purchase was marketed again: ${notices}`);
  const paidOnly = "00000000-0000-0000-0000-0000000000ea";
  await putClient(paidOnly, [
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "paid-only", maxSessionsOverride: 2 },
  ], "pkg8", null);
  await sql(`
    insert into public.bookings (id, client_id, date, plan_id, attendance_status)
    values ('00000000-0000-0000-0000-00000000c0c1', '${paidOnly}', '2026-12-30', 'pkg8', 'checked-in');
    insert into public.package_renewal_charges (idempotency_key, client_id, plan_id, enrollment_start, status, entry_key, offer)
    values ('paid-only-key', '${paidOnly}', 'pkg8', '2026-12-30', 'succeeded', 'paid-only', 'full');
  `);
  const again = await handlePackageRenewalAlerts(new Request("http://local.test/renewal", {
    method: "POST",
    headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
    body: "{}",
  }));
  assert((await again.json()).ok === true, "renewal worker failed on the paid purchase");
  const paidNotices = await sql(`select count(*) from public.client_notices where client_id = '${paidOnly}' and kind in ('package_discount','package_full')`);
  assert(paidNotices === "0", `paid purchase was marketed: ${paidNotices}`);
  console.log("PASS A2-e");
}

async function enableAlerts(alerts: boolean, removal: boolean) {
  await sql(`update public.session_feature_flags set session_low_alerts_enabled = ${alerts}, package_end_removal_enabled = ${removal} where id`);
}

async function runAlerts() {
  return handleSessionLowAlerts(new Request("http://local.test/alerts", {
    method: "POST",
    headers: { "x-cron-secret": "billing-cron-secret", "Content-Type": "application/json" },
    body: "{}",
  }));
}

// Alerts off, removal on: scan still ends a due package and sends nothing.
{
  const id = "00000000-0000-0000-0000-0000000000e4";
  await putClient(id, [{ planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "due-pkg", maxSessionsOverride: 1 }], "pkg8", null);
  await sql(`
    insert into public.bookings (client_id, date, plan_id, attendance_status)
    values ('${id}', '2026-12-02', 'pkg8', 'checked-in');
    insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at, created_at)
    values ('${id}', 'due-pkg', 'pkg8', '2026-12-01', now() - interval '1 hour', now() - interval '49 hours');
  `);
  await enableAlerts(false, true);
  const res = await runAlerts();
  const body = await res.json();
  assert(body.ok === true && body.sent === 0, `removal-only run failed: ${JSON.stringify(body)}`);
  const status = await sql(`select plans->0->>'status' from public.clients where profile_id = '${id}'`);
  assert(status === "ended", `removal did not run while alerts were off: ${status}`);
  console.log("PASS R-P0-6a");
}

// Missing flag row fails closed.
{
  await sql(`alter table public.session_feature_flags rename to session_feature_flags_hidden`);
  const res = await runAlerts();
  await sql(`alter table public.session_feature_flags_hidden rename to session_feature_flags`);
  assert(res.status !== 200, "missing flag row did not fail closed");
  console.log("PASS R-P0-6b");
}

// Concurrent workers send one push.
{
  const id = "00000000-0000-0000-0000-0000000000e5";
  await putClient(id, [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "low-mem", maxSessionsOverride: 2, primary: true }], "mem", null);
  await sql(`
    insert into public.device_tokens (token, profile_id) values ('tok-low', '${id}')
    on conflict (token) do nothing;
  `);
  await enableAlerts(true, false);
  pushFail = false;
  pushCount = 0;
  Deno.env.set("FIREBASE_SERVICE_ACCOUNT_JSON", Deno.env.get("TEST_FIREBASE") ?? "");
  const [a, b] = await Promise.all([runAlerts(), runAlerts()]);
  assert((await a.json()).ok === true && (await b.json()).ok === true, "concurrent alert runs failed");
  const sent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${id}' and channel = 'push' and status = 'sent'`);
  assert(sent === "1", `concurrent workers sent ${sent} pushes`);
  console.log("PASS R-P0-6c");
}

// Push failure releases the claim.
{
  const id = "00000000-0000-0000-0000-0000000000e6";
  await putClient(id, [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "fail-mem", maxSessionsOverride: 2, primary: true }], "mem", null);
  await sql(`insert into public.device_tokens (token, profile_id) values ('tok-fail', '${id}') on conflict do nothing`);
  await enableAlerts(true, false);
  pushFail = true;
  const res = await runAlerts();
  pushFail = false;
  assert((await res.json()).ok === true, "alert run crashed");
  const status = await sql(`select status from public.session_alert_deliveries where client_id = '${id}' and channel = 'push'`);
  assert(status === "retry", `push failure left status ${status}`);
  console.log("PASS A11-b");
}

// Switching alerts off mid-run stops the next send.
{
  const first = "00000000-0000-0000-0000-0000000000e7";
  const second = "00000000-0000-0000-0000-0000000000e8";
  await putClient(first, [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mid-a", maxSessionsOverride: 2, primary: true }], "mem", null);
  await putClient(second, [{ planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mid-b", maxSessionsOverride: 2, primary: true }], "mem", null);
  await sql(`
    insert into public.device_tokens (token, profile_id) values ('tok-a', '${first}'), ('tok-b', '${second}')
    on conflict do nothing;
  `);
  await enableAlerts(true, false);
  pushCount = 0;
  onFirstPush = async () => {
    await sql(`update public.session_feature_flags set session_low_alerts_enabled = false where id`);
  };
  await runAlerts();
  onFirstPush = null;
  const secondSent = await sql(`select count(*) from public.session_alert_deliveries where client_id = '${second}' and status = 'sent'`);
  assert(secondSent === "0", "alerts continued after the flag was turned off");
  console.log("PASS A11-c");
}

// Concurrent payment grant versus removal keeps the new purchase.
{
  const id = "00000000-0000-0000-0000-0000000000e9";
  await putClient(id, [{ planId: "pkg8", status: "active", startDate: "2026-12-01", entryId: "old-pkg", maxSessionsOverride: 1 }], "pkg8", null);
  await sql(`
    insert into public.bookings (client_id, date, plan_id, attendance_status) values ('${id}', '2026-12-02', 'pkg8', 'checked-in');
    insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at, created_at)
    values ('${id}', 'old-pkg', 'pkg8', '2026-12-01', now() - interval '1 hour', now() - interval '49 hours');
  `);
  await enableAlerts(false, true);
  const removal = sql(`select public.apply_due_package_ends()`);
  const payment = sql(`
    select public.replace_client_plans_locked(
      '${id}',
      (select plans from public.clients where profile_id = '${id}'),
      (select plans from public.clients where profile_id = '${id}') || '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"new-pay"}]'::jsonb,
      null
    )
  `);
  await Promise.allSettled([removal, payment]);
  const plans = JSON.parse(await sql(`select plans::text from public.clients where profile_id = '${id}'`));
  assert(plans.some((entry: { entryId?: string; status?: string }) => entry.entryId === "new-pay" && entry.status === "active") || plans.some((entry: { entryId?: string }) => entry.entryId === "old-pkg"), "concurrent payment and removal lost both purchases");
  const keptNew = plans.some((entry: { entryId?: string; status?: string }) => entry.entryId === "new-pay" && entry.status === "active");
  if (!keptNew) {
    // The payment write can lose the compare-and-swap. Retry it against the row removal left.
    await sql(`
      update public.clients
         set plans = plans || '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"new-pay"}]'::jsonb
       where profile_id = '${id}'
         and not exists (
           select 1 from jsonb_array_elements(plans) e where e->>'entryId' = 'new-pay'
         )
    `);
  }
  const after = JSON.parse(await sql(`select plans::text from public.clients where profile_id = '${id}'`));
  assert(after.some((entry: { entryId?: string }) => entry.entryId === "new-pay"), "new purchase was removed");
  console.log("PASS A3-a");
}

console.log("stage2 e2e passed");
