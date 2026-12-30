import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

const sql = readFileSync(new URL("./20261230120000_package_expiry_warnings.sql", import.meta.url), "utf8");
const held = readFileSync(new URL("./20261230220000_session_low_and_package_end.sql", import.meta.url), "utf8");
const expiry = readFileSync(new URL("./20261228233000_package_calendar_expiry.sql", import.meta.url), "utf8");
const linked = readFileSync(new URL("./20261229201000_package_expiry_plan_linked_sessions.sql", import.meta.url), "utf8");
const body = sql.replace(/^--.*$/gm, "");

test("held and already-applied expiry migrations are left unchanged", () => {
  assert.match(held, /scan_session_alerts/);
  assert.match(expiry, /package-expiry-alerts/);
  assert.match(linked, /package_expiry_sessions_left/);
});

test("the warning log is one row per enrollment per kind, service-role write, client read of own rows", () => {
  assert.match(sql, /create table if not exists public\.package_expiry_warning_log/);
  assert.match(sql, /primary key \(client_id, plan_id, enrollment_start, kind\)/);
  assert.match(sql, /kind in \('7d', '1d', 'day_of'\)/);
  assert.match(body, /revoke all on table public\.package_expiry_warning_log from public, anon, authenticated/i);
  assert.match(body, /grant select on table public\.package_expiry_warning_log to authenticated/i);
  assert.match(sql, /client_id = \(select auth\.uid\(\)\)/);
});

test("warning selection uses Pacific today, skips 0 sessions and missing endsAt, and does not email the owner", () => {
  assert.match(sql, /timezone\('America\/Los_Angeles', now\(\)\)/);
  assert.match(sql, /package_expiry_warning_kind/);
  assert.match(sql, /left_n, 0\) <= 0/);
  assert.match(sql, /endsAt/);
  assert.doesNotMatch(sql, /owner_email/);
  assert.doesNotMatch(body, /stripe/i);
});

test("this file does not clear existing end dates or rewrite expire_due_packages", () => {
  assert.doesNotMatch(sql, /endsAt',\s*null/);
  assert.doesNotMatch(sql, /create or replace function public\.expire_due_packages/);
  assert.doesNotMatch(sql, /update public\.clients set plans/);
});

function postgresAvailable() {
  const result = spawnSync("sudo", ["-u", "postgres", "psql", "-d", "postgres", "-c", "select 1"], { encoding: "utf8" });
  return result.status === 0;
}

test("local Postgres: 7d, 1d, day-of, and skips for 0 sessions or no endsAt", { skip: !postgresAvailable() }, () => {
  const setup = `
    do $$ begin create role anon; exception when duplicate_object then null; end $$;
    do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
    do $$ begin create role service_role; exception when duplicate_object then null; end $$;
    create schema if not exists auth;
    create or replace function auth.uid() returns uuid language sql as $$ select null::uuid $$;
    create table public.profiles (id uuid primary key, name text);
    create table public.clients (profile_id uuid primary key references public.profiles(id), plans jsonb);
    create table public.membership_plans (id text primary key, data jsonb);
    create function public.package_expiry_sessions_left(p_client uuid, p_plan text, p_elem jsonb)
    returns integer language sql stable as $$
      select greatest(
        coalesce(nullif(p_elem->>'maxSessionsOverride', '')::integer, 8)
        - coalesce(nullif(p_elem->>'used', '')::integer, 0),
        0
      );
    $$;
    ${sql.replace(/notify pgrst, 'reload schema';/g, "").replace(/do \$\$[\s\S]*package-expiry-warnings[\s\S]*end \$\$;/, "")}
  `;
  spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", "drop database if exists package_expiry_warnings;"], { encoding: "utf8" });
  spawnSync("sudo", ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "postgres", "-c", "create database package_expiry_warnings;"], { encoding: "utf8" });
  const setupRun = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "package_expiry_warnings"],
    { encoding: "utf8", input: setup },
  );
  if (setupRun.status !== 0) throw new Error(setupRun.stderr || setupRun.stdout || "setup failed");

  const fixtures = `
    insert into public.profiles (id, name) values
      ('11111111-0000-0000-0000-000000000001', 'Seven'),
      ('11111111-0000-0000-0000-000000000002', 'One'),
      ('11111111-0000-0000-0000-000000000003', 'Today'),
      ('11111111-0000-0000-0000-000000000004', 'Zero'),
      ('11111111-0000-0000-0000-000000000005', 'Open'),
      ('11111111-0000-0000-0000-000000000006', 'Member');
    insert into public.membership_plans (id, data) values
      ('pack', '{"kind":"package","maxSessions":8,"name":"8 pack"}'),
      ('mem', '{"kind":"membership","maxSessions":8,"name":"8 membership"}');
    insert into public.clients (profile_id, plans) values
      ('11111111-0000-0000-0000-000000000001', '[{"planId":"pack","status":"active","startDate":"2026-12-01","endsAt":"2027-06-02"}]'),
      ('11111111-0000-0000-0000-000000000002', '[{"planId":"pack","status":"active","startDate":"2026-12-01","endsAt":"2027-06-02"}]'),
      ('11111111-0000-0000-0000-000000000003', '[{"planId":"pack","status":"active","startDate":"2026-12-01","endsAt":"2027-06-02"}]'),
      ('11111111-0000-0000-0000-000000000004', '[{"planId":"pack","status":"active","startDate":"2026-12-01","endsAt":"2027-06-02","used":8}]'),
      ('11111111-0000-0000-0000-000000000005', '[{"planId":"pack","status":"active","startDate":"2026-12-01"}]'),
      ('11111111-0000-0000-0000-000000000006', '[{"planId":"mem","status":"active","startDate":"2026-12-01","endsAt":"2027-06-02"}]');
  `;
  const fixtureRun = spawnSync(
    "sudo",
    ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "package_expiry_warnings"],
    { encoding: "utf8", input: fixtures },
  );
  if (fixtureRun.status !== 0) throw new Error(fixtureRun.stderr || fixtureRun.stdout || "fixtures failed");

  const q = (statement) => {
    const result = spawnSync(
      "sudo",
      ["-u", "postgres", "psql", "-v", "ON_ERROR_STOP=1", "-d", "package_expiry_warnings", "-At", "-c", statement],
      { encoding: "utf8" },
    );
    if (result.status !== 0) throw new Error(result.stderr || result.stdout);
    return (result.stdout || "").trim();
  };

  assert.equal(q("select public.package_expiry_warning_kind('2027-05-26', '2027-06-02')"), "7d");
  assert.equal(q("select public.package_expiry_warning_kind('2027-06-01', '2027-06-02')"), "1d");
  assert.equal(q("select public.package_expiry_warning_kind('2027-06-02', '2027-06-02')"), "day_of");
  assert.equal(q("select coalesce(public.package_expiry_warning_kind('2027-06-03', '2027-06-02'), '')"), "");

  assert.equal(q("select public.queue_package_expiry_warnings('2027-05-26')"), "3");
  assert.equal(q("select kind from public.package_expiry_warning_log where client_id = '11111111-0000-0000-0000-000000000001'"), "7d");
  assert.equal(q("select public.queue_package_expiry_warnings('2027-05-26')"), "0");

  assert.equal(q("select public.queue_package_expiry_warnings('2027-06-01')"), "3");
  assert.equal(q("select public.queue_package_expiry_warnings('2027-06-02')"), "3");
  assert.equal(q("select string_agg(kind, ',' order by kind) from public.package_expiry_warning_log where client_id = '11111111-0000-0000-0000-000000000003'"), "1d,7d,day_of");

  assert.equal(q("select count(*) from public.package_expiry_warning_log where client_id = '11111111-0000-0000-0000-000000000004'"), "0");
  assert.equal(q("select count(*) from public.package_expiry_warning_log where client_id = '11111111-0000-0000-0000-000000000005'"), "0");
  assert.equal(q("select count(*) from public.package_expiry_warning_log where client_id = '11111111-0000-0000-0000-000000000006'"), "0");

  assert.equal(
    q("select (timezone('America/Los_Angeles', '2026-12-03 07:59:00+00'))::date"),
    "2026-12-02",
  );
  assert.equal(
    q("select (timezone('America/Los_Angeles', '2026-12-03 08:00:00+00'))::date"),
    "2026-12-03",
  );
  assert.equal(
    q("select (timezone('America/Los_Angeles', '2026-06-03 06:59:00+00'))::date"),
    "2026-06-02",
  );
  assert.equal(
    q("select (timezone('America/Los_Angeles', '2026-06-03 07:00:00+00'))::date"),
    "2026-06-03",
  );

  assert.equal(q("select body from public.package_expiry_warning_log where kind = 'day_of' limit 1") .includes("ends today"), true);
});
