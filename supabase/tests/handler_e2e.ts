// Executes handleAdminCancel against PostgREST and a mocked Stripe.
// Started by scripts/run_purchase_identity_tests.sh.

const postgrest = Deno.env.get("POSTGREST_URL") ?? "http://127.0.0.1:54321";
const jwt = Deno.env.get("TEST_JWT") ?? "";
const clientId = "00000000-0000-0000-0000-0000000000c9";
const ownerId = "00000000-0000-0000-0000-0000000000ee";

const stripeCalls: string[] = [];
const realFetch = globalThis.fetch;
globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
  const url = String(input instanceof Request ? input.url : input);
  if (url.includes("api.stripe.com") || url.includes("stripe.com")) {
    stripeCalls.push(url);
    if (url.includes("/cancel") || (init?.method === "DELETE")) {
      return Response.json({ id: "sub_pkg", status: "canceled", cancel_at_period_end: false });
    }
    if (init?.method === "POST") {
      return Response.json({ id: "sub_mem", status: "active", cancel_at_period_end: true, current_period_end: 1800000000 });
    }
    return Response.json({ id: url.split("/").pop(), status: "active", cancel_at_period_end: false, current_period_end: 1800000000 });
  }
  if (url.includes("/auth/v1/user")) {
    return Response.json({ id: ownerId, role: "authenticated" });
  }
  const path = url.replace(/^https?:\/\/[^/]+/, "").replace(/^\/rest\/v1/, "");
  const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
  headers.set("Authorization", `Bearer ${jwt}`);
  headers.set("apikey", jwt);
  const response = await realFetch(postgrest + path, { method: init?.method ?? (input instanceof Request ? input.method : "GET"), headers, body: init?.body ?? (input instanceof Request ? await input.clone().text() : undefined) });
  if (!response.ok) console.error("postgrest", path, response.status, await response.clone().text());
  return response;
};

Deno.env.set("SUPABASE_URL", "http://local.test");
Deno.env.set("SUPABASE_ANON_KEY", jwt);
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", jwt);
Deno.env.set("STRIPE_SECRET_KEY", "sk_test_mock");

const { handleAdminCancel } = await import("../functions/admin-cancel-membership/index.ts");

const req = new Request("http://local.test/admin-cancel", {
  method: "POST",
  headers: { Authorization: "Bearer user", "Content-Type": "application/json" },
  body: JSON.stringify({
    clientId,
    mode: "immediate",
    entryId: "legacy:pkg8:2026-12-30::1",
  }),
});
const res = await handleAdminCancel(req);
const body = await res.json();
if (!res.ok || body.ok !== true) {
  console.error("handler failed", res.status, body);
  Deno.exit(1);
}
if (stripeCalls.some((url) => url.includes("sub_mem"))) {
  console.error("cancelled the membership subscription", stripeCalls);
  Deno.exit(1);
}
console.log("admin cancel handler left the membership subscription alone");
console.log(JSON.stringify({ status: res.status, body, stripeCalls }));
